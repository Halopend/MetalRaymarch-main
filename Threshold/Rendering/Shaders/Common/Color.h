// =============================================================================
// COLOR SCHEME FUNCTIONS (must be before color functions that use them)
// =============================================================================

// =============================================================================
// GRADIENT COLORING SYSTEM
// Samples a user-defined gradient from up to MAX_GRADIENT_STOPS color stops.
// Each stop packs color (xyz) + position (w) into a float4.
// =============================================================================

// Sample gradient at position t (0-1) using the stop array
// When loopSmooth is true, the gradient wraps seamlessly: after the last stop it blends
// back into the first stop, eliminating the hard cut when gradient cycles.
FORCE_INLINE half3 sampleGradient(float t, constant float4 *stops, int stopCount, float smoothing, bool loopSmooth = false)
{
    if (stopCount <= 0) return half3(1.0h);
    if (stopCount == 1) return half3(bakedGradientStop(stops, 0).xyz);

    // Clamp t to valid range
    t = saturate(t);

    if (loopSmooth) {
        // Smooth looping: treat the gradient as a ring.
        // We remap stops so the virtual last stop (position=1.0) equals the first stop's color,
        // creating a seamless wrap without modifying the user's stop array.

        // Map t into the ring: each stop occupies a segment, plus one extra
        // wrap-around segment from the last stop back to the first.
        float firstPos = bakedGradientStop(stops, 0).w;
        float lastPos = bakedGradientStop(stops, stopCount - 1).w;

        // Compute total span including wrap-around gap
        // The wrap segment goes from lastPos to (1.0 + firstPos) in unwrapped space
        float wrapGap = (1.0f - lastPos) + firstPos;

        // If t is in the wrap-around zone (after last stop or before first stop)
        if (t >= lastPos || t < firstPos) {
            // Distance into wrap zone from lastPos
            float d = (t >= lastPos) ? (t - lastPos) : (t + 1.0f - lastPos);
            float localT = (wrapGap > 0.0f) ? (d / wrapGap) : 0.0f;
            float smoothT = mix(localT, localT * localT * (3.0f - 2.0f * localT), smoothing);
            return mix(half3(bakedGradientStop(stops, stopCount - 1).xyz), half3(bakedGradientStop(stops, 0).xyz), half(smoothT));
        }

        // Otherwise, find surrounding stops normally (between first and last)
        for (int i = 0; i < stopCount - 1; i++) {
            if (t >= bakedGradientStop(stops, i).w && t <= bakedGradientStop(stops, i + 1).w) {
                float range = bakedGradientStop(stops, i + 1).w - bakedGradientStop(stops, i).w;
                float localT = (range > 0.0f) ? (t - bakedGradientStop(stops, i).w) / range : 0.0f;
                float smoothT = mix(localT, localT * localT * (3.0f - 2.0f * localT), smoothing);
                return mix(half3(bakedGradientStop(stops, i).xyz), half3(bakedGradientStop(stops, i + 1).xyz), half(smoothT));
            }
        }

        // Fallback: return last stop
        return half3(bakedGradientStop(stops, stopCount - 1).xyz);
    }

    // Non-looping: original behavior
    // Find surrounding stops
    int lower = 0;
    int upper = stopCount - 1;

    for (int i = 0; i < stopCount - 1; i++) {
        if (t >= bakedGradientStop(stops, i).w && t <= bakedGradientStop(stops, i + 1).w) {
            lower = i;
            upper = i + 1;
            break;
        }
    }

    // Handle edge cases
    if (t <= bakedGradientStop(stops, 0).w) return half3(bakedGradientStop(stops, 0).xyz);
    if (t >= bakedGradientStop(stops, stopCount - 1).w) return half3(bakedGradientStop(stops, stopCount - 1).xyz);

    // Interpolate between surrounding stops
    float range = bakedGradientStop(stops, upper).w - bakedGradientStop(stops, lower).w;
    float localT = (range > 0.0f) ? (t - bakedGradientStop(stops, lower).w) / range : 0.0f;

    // Apply smoothstep for smooth transitions when smoothing > 0
    float smoothT = mix(localT, localT * localT * (3.0f - 2.0f * localT), smoothing);

    return mix(half3(bakedGradientStop(stops, lower).xyz), half3(bakedGradientStop(stops, upper).xyz), half(smoothT));
}

// Compute the mapping value based on the selected color mapping mode
// Returns a value in 0-1 that indexes into the gradient
FORCE_INLINE float computeColorMapping(int mode, float trap, int trapIter, int totalIters,
                                        float3 trapPos, float3 hitPos, float distance,
                                        float3 normal, float gradientRepeat, float gradientOffset,
                                        float colorMix)
{
    float t = 0.0f;

    switch (mode) {
        case 0: // Orbit Trap (default - same as legacy)
            t = sqrt(saturate(trap));
            break;
        case 1: // Iterations - normalized iteration count
            t = float(trapIter) / float(max(totalIters, 1));
            break;
        case 2: // Z-Depth - distance from camera
            t = saturate(distance * 0.1f); // Normalize to reasonable range
            break;
        case 3: // Angle - polar angle of trap position
            t = atan2(trapPos.y, trapPos.x) * 0.15915494f + 0.5f; // Normalize to 0-1
            break;
        case 4: // Normal - surface normal direction
            t = saturate(normal.y * 0.5f + 0.5f); // Map normal.y from [-1,1] to [0,1]
            break;
        case 5: // Blended - mix of orbit trap + iteration
        {
            float trapT = sqrt(saturate(trap));
            float iterT = float(trapIter) / float(max(totalIters, 1));
            t = mix(trapT, iterT, saturate(colorMix));
            break;
        }
        default:
            t = sqrt(saturate(trap));
            break;
    }

    // Apply repeat and offset
    t = fract(t * gradientRepeat + gradientOffset);

    return t;
}

// Neon orbit trap coloring - uses scheme palette colors for distinct looks
// trapMin: distance to orbit trap (0 = close, 1 = far)
// trapIter: normalized iteration depth
// trapAngle: angle-based variation
// Generates procedural neon colors from hue frequency/offset (no palette needed)
FORCE_INLINE half3 applyNeonColorScheme(half trapMin, half trapIter, half trapAngle, ColorSchemeParams scheme)
{
    half d = saturate(trapMin);
    half it = saturate(trapIter);

    // Brightness: sharp glow falloff from trap surface
    half glow = pow(1.0h - d, half(scheme.glowSharpness));

    // Generate neon colors procedurally from hue cycling
    half colorPhase = fract(it * half(scheme.hueFrequency) * 0.5h + half(scheme.hueOffset));

    // Convert hue phase to RGB via HSV (saturation=1, value=1)
    half3 baseColor = hsv2rgb(colorPhase, 1.0h, 1.0h);

    // Optional soft banding - branchless multiply
    half bandActive = step(0.1h, half(scheme.bandFrequency));
    half band = sin(d * half(scheme.bandFrequency) * 3.14159h);
    half bandEffect = 1.0h - bandActive * 0.2h * (1.0h - band * band);

    // Saturation boost for neon effect
    half sat = pow(0.9h, half(scheme.saturationPower));

    // Final color: base color * glow * banding
    half3 rgb = baseColor * glow * bandEffect;

    // Boost saturation by pushing away from gray
    half luma = dot(rgb, half3(0.299h, 0.587h, 0.114h));
    rgb = mix(half3(luma), rgb, 1.0h + sat);

    return saturate(rgb);
}

// =============================================================================
// ADDITIONAL COLOR SCHEME FUNCTIONS
// =============================================================================

// =============================================================================
// ORBIT CACHE SYSTEM - Dramatic reduction in redundant Map() calls
// =============================================================================
//
// PROBLEM: For each pixel, we call Map() excessively:
//   - Raymarch: ~60-100 calls × 8-15 iterations = 480-1500 inner loops
//   - Normals: 4 calls × 8-15 iterations = 32-60 inner loops
//   - Colors: 1 call × 8-15 iterations = 8-15 inner loops
//   - Shadows: 6+ calls × 6-12 iterations = 36-72 inner loops
//   TOTAL: ~600-1700 inner iteration loops PER PIXEL
//
// SOLUTION: Cache the final orbit state from raymarch and reuse for normals/colors
// This eliminates ~70% of redundant iteration loops by:
//   1. Storing orbit state (p, p0, dr) from final raymarch hit
//   2. Computing normals analytically from cached Jacobian approximation
//   3. Computing colors directly from cached orbit trap values
//
//
// =============================================================================

// Cached orbit state from Mandelbox iteration
// Stores everything needed to compute normals and colors
// without re-iterating the fractal
struct OrbitCache {
    // === BASIC ORBIT STATE ===
    float4 p;           // Final iterated position (xyz) and derivative scale (w)
    float trap;         // Minimum r² encountered (orbit trap for coloring)
    float distance;     // Computed distance estimate
    int iterationsUsed; // How many iterations were actually performed
    bool valid;         // Whether cache contains valid data

    // === EXTENDED: Trap iteration tracking for neon coloring ===
    int trapIteration;     // Which iteration had the minimum trap
    // Reuse the hit's transform divisor when recovering its unscaled center DE
    // for normal probes. Zero means unavailable. This occupies padding before
    // the aligned float3 below.
    float transformDEScale;
    float3 trapPosition;   // Position at minimum trap (for angle-based coloring)

    // === ANALYTIC JACOBIAN for normal computation ===
    // Accumulated derivative of the Mandelbox iteration w.r.t. input position.
    // Avoids 3 extra Map() calls for finite-difference normals.
    float3x3 jacobian;     // dF/dp0 accumulated through iteration chain rule
    bool hasJacobian;      // Whether jacobian was computed

    // === PRIMITIVE REPEAT, for surface effects ===
    // The walked level that owns the hit (0 = parent, -1 = the polytope
    // outline) and how many levels were walked, parent included. Zero levels:
    // the hit is not on a repeated primitive. Both sit in the padding after
    // `hasJacobian`, so the footprint below is unchanged.
    int repeatLevel = 0;
    int repeatLevels = 0;
};
static_assert(sizeof(OrbitCache) <= 128,
              "OrbitCache grew beyond its existing aligned footprint");

// Create empty/invalid cache
FORCE_INLINE OrbitCache makeEmptyOrbitCache() {
    OrbitCache cache;
    cache.valid = false;
    cache.trap = 1.0f;
    cache.distance = kRayMissThreshold;
    cache.trapIteration = 0;
    cache.transformDEScale = 0.0f;
    cache.trapPosition = float3(0.0f);
    cache.jacobian = float3x3(1.0f);
    cache.hasJacobian = false;
    cache.repeatLevel = 0;
    cache.repeatLevels = 0;
    return cache;
}

// Unified colour function. Shades from the orbit state the hit evaluation
// cached (MapWithOrbitCacheUnified): every caller runs after a hit or an
// edge-AA sample, both of which fill the cache.
// Supports all color modes including neon
__attribute__((noinline))
half3 ColourWithScheme(float3 pos, float colorMix, constant ColorSchemeParams& liveScheme,
                       float trap, int trapIter, float3 trapPos, int steps, float3 mappingNormal)
{
    ColorSchemeParams scheme = bakedUniform_colorScheme(liveScheme);
    // === NEON MODE CHECK ===
    // Use function constant when defined to eliminate neon code path entirely
    const bool neonEnabled = is_function_constant_defined(FC_NEON_MODE_ENABLED)
        ? FC_NEON_MODE_ENABLED
        : (scheme.neonIntensity > 0.01f);

    // === GRADIENT COLORING SYSTEM ===
    if (scheme.gradientStopCount > 0) {
        // Compute the gradient mapping value based on the selected mode
        float mappingT = computeColorMapping(
            scheme.colorMappingMode,
            trap, trapIter, steps,
            trapPos, pos, 0.0f,
            mappingNormal,
            scheme.gradientRepeat,
            scheme.gradientOffset,
            colorMix
        );

        half3 gradColor = sampleGradient(mappingT, liveScheme.gradientStops, scheme.gradientStopCount, scheme.gradientSmoothing, scheme.gradientLoopSmooth != 0);

        // If neon mode is also active, blend gradient with neon
        if (neonEnabled && scheme.neonIntensity > 0.01f) {
            half trapMin = half(sqrt(trap));
            half trapIterNorm = half(float(trapIter) / float(steps));
            half trapAngle = half(atan2(trapPos.y, trapPos.x) * 0.15915494f + 0.5f);
            half3 neonColor = applyNeonColorScheme(trapMin, trapIterNorm, trapAngle, scheme);
            return mix(gradColor, neonColor, half(scheme.neonIntensity));
        }

        return gradColor;
    }

    // Fallback: no gradient stops available — return white
    return half3(1.0h);
}

// === MapWithOrbitCache ===
//
// Lean orbit tracking: Jacobian + trap values (normals + colors).
FORCE_INLINE float MapWithOrbitCache(float3 pos, FractalParams params,
    int iterations, int colorIterations, thread OrbitCache& cache, bool applyWorldFields = true) {
    OrbitData orbit;
    int count = is_function_constant_defined(FC_FRACTAL_ITERATIONS) ? FC_FRACTAL_ITERATIONS : iterations;
    float d = BundledFormulas::MandelboxOrbit(pos, formulaContext(params), count, colorIterations, orbit);
    if (applyWorldFields) d = applyHandAttraction(applySafetyBubble(d, pos, params), pos, params);
    cache.p = float4(orbit.finalP, orbit.derivativeW);
    cache.trap = orbit.trap; cache.trapIteration = orbit.trapIteration;
    cache.trapPosition = orbit.trapPosition; cache.iterationsUsed = orbit.iterationsUsed;
    cache.jacobian = orbit.jacobian; cache.hasJacobian = orbit.hasJacobian;
    cache.repeatLevel = 0; cache.repeatLevels = 0;
    cache.distance = d; cache.valid = true;
    cache.transformDEScale = 0.0f;
    return d;
}

// A construction primitive's recurrence lives in the transform stack's repeat
// groups, so the primitive's own orbit data is a single constant sample
// (trapIteration 0 of 1): Iterations mapping, and the iteration half of Blended,
// came out as one flat colour. Walk the groups once more at the hit point and
// record, as the Mandelbox recurrence does, which pass brought the point
// closest to the origin after the pass's first step, out of how many passes.
// Only the two iteration values are written: the trap distance and position
// stay the primitive's, so Orbit Trap and Angle mapping are unchanged.
// `p` is the point the stack receives. Returns false when no group ran.
FORCE_INLINE bool spaceWarpStackOrbitIterations(float3 p, FractalParams params, int colorIterations,
                                                thread OrbitCache& cache) {
#ifdef THRESHOLD_CUSTOM_SPACE_WARP
    return false;
#else
    if (!FC_HAS_SPACEWARP_ON || !WARP_HAS_GROUPS) { return false; }
    float trap = 1.0f;
    int trapPass = 0;
    int passes = 0;
    float3 stackOrigin = p;
    int n = min(params.spaceWarpCount, kMaxSpaceWarpOps);
    for (int i = 0; i < n; ) {
        SpaceWarpOp first = bakedWarpOp(params.spaceWarpOps, i);
        int groupLength = first.groupControl & kSpaceWarpGroupLengthMask;
        int iterations = min(
            (first.groupControl >> kSpaceWarpGroupIterationShift) & kSpaceWarpGroupIterationMask,
            kMaxSpaceWarpGroupIterations);
        bool addOriginFeedback =
            (first.groupControl & kSpaceWarpGroupMandelboxFeedback) != 0;
        if (groupLength > 0 && iterations > 0) {
            groupLength = min(groupLength, n - i);
            float3 groupOrigin = p;
            for (int iteration = 0; iteration < iterations; ++iteration) {
                for (int j = 0; j < groupLength; ++j) {
                    SpaceWarpOp op = bakedWarpOp(params.spaceWarpOps, i + j);
                    p = applyWarpOp(p, groupOrigin, op,
                                    warpOpTail(params.spaceWarpOps, i + j, i + groupLength, op));
                    if (j == 0 && passes < colorIterations) {
                        float r2 = dot(p, p);
                        if (r2 < trap) { trap = r2; trapPass = passes; }
                    }
                }
                if (addOriginFeedback) p += groupOrigin;
                ++passes;
            }
            i += groupLength;
        } else {
            p = applyWarpOp(p, stackOrigin, first, warpOpTail(params.spaceWarpOps, i, n, first));
            i += warpOpSlots(first);
        }
    }
    if (passes == 0) { return false; }
    cache.trapIteration = trapPass;
    cache.iterationsUsed = passes;
    return true;
#endif
}

// =============================================================================
// GLOWING FOLD SEAMS
// =============================================================================
// Distance from a hit point to the nearest crease a fold left in the surface:
// each fold op measures how far its input lies from the fold's boundary (the
// mirror plane, the box wall, the sphere shell) before it folds, divided by the
// transform's running DE divisor so the result is in model units. The first
// `depth` passes of the stack (each repeat-group iteration is one pass; ops
// outside groups count with the pass they precede) and then the Mandelbox
// formula's own folds are measured. Runs once per shaded pixel, only in
// pipelines that bake FC_FOLD_SEAMS true; the march never sees it.
FORCE_INLINE float foldSeamBoundary(float3 p, SpaceWarpOp op, int opType) {
    const float far = 1e9f;
    switch (opType) {
        case 2: {   // Mirror: the coordinate planes it folds across.
            float3 share = float3(op.axisX, op.axisY, op.axisZ);
            float3 d = select(float3(far), abs(p), share > 0.0f);
            return min(d.x, min(d.y, d.z));
        }
        case 3: {   // Box Fold: the box walls; Hall of Mirrors: the nearest cell wall.
            float3 L = float3(op.axisX, op.axisY, op.axisZ);
            float3 d;
            if (op.p2 > 0.5f) {
                d = L - abs(float3(hallMirrorAxis(p.x, L.x), hallMirrorAxis(p.y, L.y), hallMirrorAxis(p.z, L.z)));
            } else {
                d = abs(abs(p) - L);
            }
            return min(d.x, min(d.y, d.z));
        }
        case 4: case 8: {   // Sphere Fold / Tube Fold: the inner and outer shells.
            float3 rel = p;
            if (opType == 8) {
                float3 n = float3(op.axisX, op.axisY, op.axisZ);
                rel = p - n * dot(p, n);
            }
            float r = length(rel);
            return min(abs(r - sqrt(max(op.p1, 0.0f))), abs(r - sqrt(max(op.p2, 0.0f))));
        }
        case 6: {   // Kaleidoscope: the nearest wedge mirror.
            float seg = op.p1;
            float3 n = float3(op.axisX, op.axisY, op.axisZ);
            float3 q = n.y < 0.999999f ? warpAlignAxisToY(p, n, false) : p;
            float ang = warpAzimuth(q.xz) - op.p2;
            ang -= 2.0f * M_PI_F * round(ang / (2.0f * M_PI_F));
            float phase = fmod(fabs(ang) + seg, 4.0f * seg);
            float local = seg - fabs(phase - 2.0f * seg);
            float apart = min(seg - fabs(local), 0.5f * M_PI_F);
            return length(q.xz) * sin(apart);
        }
        case 11: case 18: {   // Coxeter: the walls of the chamber the point folds into.
            float unusedScale;
            float3 q = warpCoxeterFold(p, op, unusedScale);
            if (fabs(op.axisZ) > 1e-6f) {
                float c; float s = sincos(op.axisZ, c);
                q = float3(c * q.x - s * q.z, q.y, s * q.x + c * q.z);
            }
            float d = abs(q.x);
            if (op.p2 < 0.0f) {
                float3 n1 = float3(op.p1, sqrt(max(1.0f - op.p1 * op.p1, 0.0f)), 0.0f);
                float3 n2 = float3(0.0f, op.p2, sqrt(max(1.0f - op.p2 * op.p2, 0.0f)));
                d = min(d, min(abs(dot(q, n1)), abs(dot(q, n2))));
                d = min(d, op.axisY > 0.0f ? abs(length(q - float3(0.0f, 0.0f, op.axisX)) - op.axisY)
                                           : abs(q.z - op.axisX));
            } else {
                d = min(d, abs(dot(q, float3(op.p1, op.p2, 0.0f))));
                if (op.axisY > 0.0f) {
                    d = min(d, abs(dot(q, float3(0.0f, op.axisX, op.axisY))));
                } else if (op.axisY == 0.0f) {
                    d = min(d, abs(q.y - op.axisX));
                } else {
                    d = min(d, abs(length(q - float3(0.0f, op.axisX, 0.0f)) + op.axisY));
                }
            }
            return d;
        }
        case 12:    // Plane Fold: its plane.
            return abs(dot(p, warpAxisNorm(op)) - op.p1);
        case 13: {  // Menger Fold: the coordinate planes and the sorting diagonals.
            float3 a = abs(p);
            float d = min(a.x, min(a.y, a.z));
            float3 diagonals = abs(float3(a.x - a.y, a.y - a.z, a.x - a.z)) * 0.70710678f;
            return min(d, min(diagonals.x, min(diagonals.y, diagonals.z)));
        }
        case 16: {  // Offset Fold: the shifted coordinate planes.
            float3 a = abs(p + float3(op.axisX, op.axisY, op.axisZ));
            return min(a.x, min(a.y, a.z));
        }
        case 17: {  // Mandelbox Step: its box walls, then its inner and fixed shells.
            float3 L = float3(op.p1);
            float3 box = abs(abs(p) - L);
            float3 folded = fma(clamp(p, -L, L), float3(2.0f), -p);
            float r = length(folded);
            float shells = min(abs(r - sqrt(max(op.p2, 0.0f))), abs(r - sqrt(max(op.axisX, 0.0f))));
            return min(min(box.x, min(box.y, box.z)), shells);
        }
        default:
            return far;
    }
}

FORCE_INLINE float foldSeamDistance(float3 pos, int fractalType, FractalParams params, int depth) {
    float seam = 1e9f;
    if (!FC_FOLD_SEAMS_ON) { return seam; }
    int type = is_function_constant_defined(FC_FRACTAL_TYPE) ? FC_FRACTAL_TYPE : fractalType;
    depth = clamp(depth, 1, 8);
    float3 p = pos;
    float deScale = 1.0f;
    if (!formulaUsesContext(type) && FC_SPHERE_PROJECTION_ON) {
        SpaceTransform sp = sphereProjectionTransform(pos, params.sphereProjBlend, params.sphereProjRadius);
        p = sp.point;
        deScale = sp.deScale;
    }
    int passes = 0;
#ifndef THRESHOLD_CUSTOM_SPACE_WARP
    if (FC_HAS_SPACEWARP_ON) {
        float3 stackOrigin = p;
        int n = min(params.spaceWarpCount, kMaxSpaceWarpOps);
        for (int i = 0; i < n && passes < depth; ) {
            SpaceWarpOp first = bakedWarpOp(params.spaceWarpOps, i);
            int groupLength = first.groupControl & kSpaceWarpGroupLengthMask;
            int iterations = min(
                (first.groupControl >> kSpaceWarpGroupIterationShift) & kSpaceWarpGroupIterationMask,
                kMaxSpaceWarpGroupIterations);
            bool addOriginFeedback = (first.groupControl & kSpaceWarpGroupMandelboxFeedback) != 0;
            if (WARP_HAS_GROUPS && groupLength > 0 && iterations > 0) {
                groupLength = min(groupLength, n - i);
                float3 groupOrigin = p;
                float groupOriginScale = deScale;
                for (int iteration = 0; iteration < iterations && passes < depth; ++iteration) {
                    for (int j = 0; j < groupLength; ++j) {
                        SpaceWarpOp op = bakedWarpOp(params.spaceWarpOps, i + j);
                        if (op.strength > 0.0f) {
                            seam = min(seam, foldSeamBoundary(p, op, warpOpType(op)) / deScale);
                        }
                        SpaceTransform r = transformWarpOp(SpaceTransform{p, deScale}, groupOrigin, groupOriginScale, op,
                                                           warpOpTail(params.spaceWarpOps, i + j, i + groupLength, op));
                        p = r.point;
                        deScale = r.deScale;
                    }
                    if (addOriginFeedback) {
                        p += groupOrigin;
                        deScale += groupOriginScale;
                    }
                    ++passes;
                }
                i += groupLength;
            } else {
                if (first.strength > 0.0f) {
                    seam = min(seam, foldSeamBoundary(p, first, warpOpType(first)) / deScale);
                }
                SpaceTransform r = transformWarpOp(SpaceTransform{p, deScale}, stackOrigin, 1.0f, first,
                                                   warpOpTail(params.spaceWarpOps, i, n, first));
                p = r.point;
                deScale = r.deScale;
                i += warpOpSlots(first);
            }
        }
    }
#endif
    if (type == FractalTypeMandelbox) {
        // The formula's own box and sphere folds (MandelboxOrbit without the
        // trap and the Jacobian), for the passes the stack left over.
        FormulaEvaluationContext context = formulaContext(params);
        float L = context.foldingLimit;
        float minRadius = sqrt(max(context.sphereRadiusSq, 0.0f));
        float invSphereRadiusSq = 1.0f / context.sphereRadiusSq;
        float4 z = float4(p, 1.0f);
        float4 z0 = z;
        int remaining = depth - passes;
        for (int i = 0; i < remaining; ++i) {
            float scale = deScale * z.w;
            float3 box = abs(abs(z.xyz) - L);
            seam = min(seam, min(box.x, min(box.y, box.z)) / scale);
            z.xyz = fma(min(max(z.xyz, -L), L), float3(2.0f), -z.xyz);
            float r2 = dot(z.xyz, z.xyz);
            float r = sqrt(r2);
            seam = min(seam, min(abs(r - minRadius), abs(r - 1.0f)) / scale);
            z *= min(max(1.0f / max(r2, context.sphereRadiusSq), 1.0f), invSphereRadiusSq);
            z = fma(z, context.scale, z0);
        }
    }
    return seam;
}

// Unified orbit-tracking dispatch: Mandelbox uses MapWithOrbitCache (with Jacobian),
// non-Mandelbox uses FractalDE_WithOrbit and populates the OrbitCache from OrbitData.
FORCE_INLINE float MapWithOrbitCacheUnified(float3 pos, FractalParams params,
                                             int iterations, int fractalType, FormulaParams fp,
                                             int colorIterations, thread OrbitCache& cache) {
    int type = is_function_constant_defined(FC_FRACTAL_TYPE) ? FC_FRACTAL_TYPE : fractalType;
    // Space transforms applied uniformly; the orbit trap (coloring) and the cached
    // center distance (used by GetNormal) are evaluated in the same warped space
    // as the marching DE. No-op when off.
    SpaceTransform w = applySpaceTransforms(pos, type, params);
    if (type == FractalTypeMandelbox) {
        float raw = MapWithOrbitCache(w.point, params, iterations, colorIterations, cache, false);
        float d = warpedDistance(raw, w);
        d = applySafetyBubble(d, pos, params);
        d = applyHandAttraction(d, pos, params);
        // The Jacobian in `cache` is in warped space. Carry it back through the
        // transform stack, or let GetNormal probe when a step has no derivative
        // or a world field shapes the surface here. The world-fields check is
        // position-aware: this Map is only called at hit points, and GetNormal
        // re-evaluates the same predicate at the same pos, so the two agree.
        cache.hasJacobian = cache.hasJacobian && !worldFieldsMayAlterDistance(pos, params)
            && composeSpaceWarpJacobian(pos, params, cache.jacobian);
        // The base evaluator cached its raw, pre-scale distance. Downstream
        // normal probes must compare against the final composed model-space DE.
        cache.distance = d;
        cache.transformDEScale = warpedDivisor(raw, w);
        return d;
    }

    // Non-Mandelbox: use formula orbit tracking.
    OrbitData orbit;
    float raw = FractalDE_WithOrbit(w.point, type, fp,
        is_function_constant_defined(FC_FRACTAL_ITERATIONS) ? FC_FRACTAL_ITERATIONS : iterations,
        colorIterations, orbit, formulaContext(params));
    const float shellHalf = primitiveShellHalf(type, fp, w.deScale);
    const bool repeated = primitiveRepeatActive(type, params);
    cache.repeatLevel = 0;
    cache.repeatLevels = 0;
    if (!repeated) {
        raw = applyPrimitiveShell(raw, shellHalf);
    } else {
        // The level a copy belongs to is what the Iterations mapping reads, as
        // the middle of that level's share of the gradient. Level / count would
        // put the parent on the gradient's very first color, often black.
        PrimitiveRepeatSample copy = primitiveRepeatDistance(w.point,
            params.sceneFields->primitiveRepeats, fp, iterations, shellHalf,
            bakedPrimitiveRepeatShape(params.sceneFields->primitiveRepeatShape),
            bakedPrimitiveRepeatTraits(params.sceneFields->primitiveRepeatTraits));
        raw = copy.distance;
        // For surface effects: which level was hit, and where on its own copy.
        // The copy's frame has the copy's centre at its origin, so this point
        // is also the hit's direction from that centre.
        cache.repeatLevel = copy.level;
        cache.repeatLevels = copy.levels;
        orbit.finalP = copy.point;
        orbit.trapIteration = copy.level == kPrimitiveRepeatOutlineLevel ? copy.level : 2 * copy.level + 1;
        orbit.iterationsUsed = 2 * copy.levels;
        if (copy.level != kPrimitiveRepeatOutlineLevel && copy.colour >= 2.0f) {
            // A color in place of the gradient's, packed in a whole number. No
            // orbit has a negative count, which tells the shading.
            orbit.iterationsUsed = -1;
            orbit.trapIteration = int(copy.colour) - 2;
        } else if (copy.level != kPrimitiveRepeatOutlineLevel && copy.colour >= 0.0f) {
            // A level with its own color: the same ratio, as a fraction of a
            // fixed count. It stops one step short of 1, which the mapping
            // would wrap to the gradient's start.
            orbit.iterationsUsed = kPrimitiveRepeatColourSteps;
            orbit.trapIteration = min(int(round(copy.colour * float(kPrimitiveRepeatColourSteps))),
                                      kPrimitiveRepeatColourSteps - 1);
        }
    }
    float d = warpedDistance(raw, w);
    float transformScale = warpedDivisor(raw, w);

    // Apply safety bubble to non-Mandelbox fractals
    d = applySafetyBubble(d, pos, params);
    d = applyHandAttraction(d, pos, params);

    // Populate OrbitCache from OrbitData for compatibility with coloring/normals
    cache.p = float4(orbit.finalP, orbit.derivativeW);
    cache.trap = orbit.trap;
    cache.distance = d;
    cache.transformDEScale = transformScale;
    cache.iterationsUsed = orbit.iterationsUsed;
    cache.valid = true;
    cache.trapIteration = orbit.trapIteration;
    cache.trapPosition = orbit.trapPosition;
    cache.jacobian = orbit.jacobian;
    // A formula's Jacobian describes its own DE at w.point. It gives the normal
    // once carried back through the transform stack, unless a step there has no
    // derivative, the hit is on a cut face, sphere projection moved the point,
    // or a world field reshapes the result.
    cache.hasJacobian = orbit.hasJacobian && !worldFieldsMayAlterDistance(pos, params)
        && !(FC_SPHERE_PROJECTION_ON && params.sphereProjBlend > 0.0f)
        && !warpCutNeedsProbe(warpedDistance(raw, w), w)
        // Nothing vouches for how exact a custom formula's Jacobian is, so
        // under a stack those keep the probes they had.
        && (type != FractalTypeCustom || params.spaceWarpCount <= 0)
        && composeSpaceWarpJacobian(pos, params, cache.jacobian);

    if (isAnalyticPrimitiveType(type) && params.spaceWarpCount > 0 && !repeated) {
        // Same input the stack saw in applySpaceTransforms above.
        float3 stackInput = pos;
        if (FC_SPHERE_PROJECTION_ON) {
            stackInput = sphereProjectionTransform(pos, params.sphereProjBlend, params.sphereProjRadius).point;
        }
        spaceWarpStackOrbitIterations(stackInput, params, colorIterations, cache);
    }

    return d;
}

FORCE_INLINE int ReducedSecondaryIterations(int iterations, int fractalType, bool forShadow = false)
{
    int type = is_function_constant_defined(FC_FRACTAL_TYPE) ? FC_FRACTAL_TYPE : fractalType;
    if (type == FractalTypeMandelbulb) {
        return max(forShadow ? ((iterations + 2) / 3) : ((iterations + 1) / 3), 2);
    }
    return max((iterations * 2) / 5, 3);
}

// Iteration count for the normal probes of a formula that differences them
// against the hit's cached, full-iteration centre distance.
// A shallower Menger or Mandelbulb can have a different surface. Its
// distance offset would bias all three components of the normal equally.
FORCE_INLINE int NormalProbeIterations(int iterations, int type)
{
    if (type == FractalTypeMandelbulb || type == FractalTypeMenger) {
        return is_function_constant_defined(FC_FRACTAL_ITERATIONS) ? FC_FRACTAL_ITERATIONS : iterations;
    }
    return ReducedSecondaryIterations(iterations, type, false);
}

// Compute normal using cached orbit state. `cache` must come from
// MapWithOrbitCacheUnified at `pos` (true for every hit and edge-AA sample).
// Paths, in priority order:
//   1. Analytic Jacobian (cache.hasJacobian) — ZERO extra Map() calls
//      Normal = normalize(J^T * normalize(p.xyz))
//      where J = dF/dp0 accumulated during MapWithOrbitCache iteration
//   2. Three finite-difference probes. Reuse the cached center when its
//      distance matches the field and iteration depth of the probes.
//
// The safety bubble's cut wall is where the carve's smooth maximum just touches
// zero inside solid fractal. Neither field has a slope there, so probes return
// almost nothing and the wall would shade black. The slope that is missing comes
// from the wall itself: its normal faces back into the bubble.
FORCE_INLINE float3 bubbleWallNormal(float3 gradient, float3 pos, float e, FractalParams params) {
    const bool bubbleEnabled = is_function_constant_defined(FC_SAFETY_BUBBLE_ENABLED)
        ? FC_SAFETY_BUBBLE_ENABLED : (params.bubbleEnabled != 0);
    if (!bubbleEnabled || params.bubbleStrength < 0.001f) return float3(0.0f);
    float fade = (params.bubbleFadeEnabled != 0 && params.bubbleFadeWidth > 0.001f) ? params.bubbleFadeWidth : 0.0f;
    float b0 = safetyBubbleFieldDistance(pos, params);
    // 1 on the wall and inside it, 0 where the carve ends, so surfaces outside keep their normals.
    float onWall = saturate((fade - b0) / max(0.2f * fade, 4.0f * e));
    float missing = 1.0f - saturate(length(gradient));
    if (onWall * missing <= 0.0f) return float3(0.0f);
    float3 inward = b0 - float3(safetyBubbleFieldDistance(pos + float3(e, 0, 0), params),
                                safetyBubbleFieldDistance(pos + float3(0, e, 0), params),
                                safetyBubbleFieldDistance(pos + float3(0, 0, e), params));
    return inward * rsqrt(dot(inward, inward) + 1e-20f) * (onWall * missing);
}

FORCE_INLINE float3 GetNormal(float3 pos, float distance, FractalParams params, int iterations,
                              int fractalType, FormulaParams fp, OrbitCache cache,
                              float pixelFootprintPerDist = 0.0f, float nearScale = 1.0f)
{
    int type = is_function_constant_defined(FC_FRACTAL_TYPE) ? FC_FRACTAL_TYPE : fractalType;
    const bool worldFieldsActive = worldFieldsMayAlterDistance(pos, params);

    if (cache.hasJacobian && !worldFieldsActive) {
        // === ANALYTIC JACOBIAN PATH — no extra Map() calls ===
        float3 pDir = cache.p.xyz * rsqrt(dot(cache.p.xyz, cache.p.xyz) + kPowEpsilon);
        float3 gradient = float3(
            dot(cache.jacobian[0], pDir),
            dot(cache.jacobian[1], pDir),
            dot(cache.jacobian[2], pDir)
        );
        return gradient * rsqrt(dot(gradient, gradient) + kPowEpsilon);
    }

    // A fixed probe spans many pixels on a magnified surface. Shrink it
    // with the view, keeping at least two float ulps at the sample point.
    // Non-analytic gradients are differences, so their squared length and
    // the normalization guard must shrink together or the surface goes dark.
    float3 magnitude = abs(pos);
    float ulps = 2.0f * FLT_EPSILON * max(max(magnitude.x, magnitude.y), magnitude.z);
    float e = max(distance * 0.0005f, max(0.0001f * nearScale, ulps));
    float normalScale = max(nearScale, min(1.0f, distance * 0.5f));
    float gradientGuard = kPowEpsilon * normalScale * normalScale;
    if (formulaUsesContext(type)) {
        // Fallback: use cached center distance, reduced iterations.
        int normalIters = FC_LIVE_ITERATIONS_ON ? iterations : ReducedSecondaryIterations(iterations, type, false);
        // Probe the same final composed field as the primary march. In
        // particular, the hand field stays anchored in original model/world
        // space instead of being sampled at the warped Mandelbox coordinates.
        // Centre and probes must run at the same iteration count: comparing
        // reduced probes against a full-iteration centre injects a constant
        // offset into every gradient component. On a specialized pipeline
        // MapUnified ignores `normalIters` and runs FC_FRACTAL_ITERATIONS, the
        // count the hit evaluation used, so the cached centre distance (the
        // same composed field at the same point) IS the matching centre and a
        // fourth full DE evaluation is redundant. Generic pipelines (reduced
        // probes) and Custom formulas (orbit and distance variants are not
        // guaranteed equal) keep the evaluated centre.
        const bool reuseCenter = FC_FULL_DEPTH_PROBES && type != FractalTypeCustom;
        float d0 = reuseCenter ? cache.distance : MapUnified(pos, params, normalIters, type, fp);
        float dx = MapUnified(pos + float3(e, 0, 0), params,
                              normalIters, type, fp);
        float dy = MapUnified(pos + float3(0, e, 0), params,
                              normalIters, type, fp);
        float dz = MapUnified(pos + float3(0, 0, e), params,
                              normalIters, type, fp);

        float3 gradient = float3(dx - d0, dy - d0, dz - d0);
        if (worldFieldsActive) gradient += e * bubbleWallNormal(gradient / e, pos, e, params);
        return gradient * rsqrt(dot(gradient, gradient) + gradientGuard);
    } else {
        // Non-Mandelbox with cached center distance: 3 lean _Dist calls
        // using the depth from NormalProbeIterations. The cache already holds
        // the center DE from the hit evaluation — reuse it.
        // The Mandelbulb used to take a shortcut here that started from the
        // escaped orbit point's direction. That direction is not the surface
        // gradient (the gradient is the orbit Jacobian's transpose applied to
        // it, which this DE does not track), so lighting followed the orbit
        // instead of the surface.
        int normalIters = NormalProbeIterations(iterations, type);
        // Space module: warp the probe points (sphere projection then custom warp)
        // to match the marching DE. The cached center distance is post-scale;
        // recover the unscaled warped center (d0 × combined scale) so the
        // finite-difference gradient is consistent. Reduces to the original code
        // when both warps are off.
        float blend = params.sphereProjBlend;
        float prad = params.sphereProjRadius;
        // Folds can change the stretch at every probe. At a finite ray hit,
        // differentiating the raw primitive instead of its scaled distance
        // can even reverse the normal. Use each probe's own stretch.
        const bool repeated = primitiveRepeatActive(type, params);
        // A shell's field folds back in the middle of its wall. A probe that
        // crosses a thin wall reads the far side and turns the normal around,
        // so probe the solid shape: a shell faces the same way outside it and
        // the opposite way inside.
        const bool shell = primitiveShellHalf(type, fp, 1.0f) >= 0.0f;
        const bool solidProbes = shell && !worldFieldsActive;
        if (solidProbes) fp.params[3] = 0.0f;
        const bool warpedPrimitive = isAnalyticPrimitiveType(type)
            && (params.spaceWarpCount > 0 || params.spaceWarpStrength > 0.0f || blend > 0.0f || repeated || shell);
        // Use the same surface gradient for the native sponge and a folded seed.
        const bool menger = type == FractalTypeMenger;
        const bool useSurfaceGradient = menger || warpedPrimitive;
        // A fixed angular probe can resolve folds much smaller than a pixel.
        // Span most of one output pixel to keep lighting stable in motion.
        if (menger || (warpedPrimitive && (params.spaceWarpCount > 0 || repeated)))
            e = max(e, 0.85f * pixelFootprintPerDist * distance);
        if (worldFieldsActive || useSurfaceGradient) {
            // Environment, hand, and safety fields are composed outside the raw
            // formula DE. Probe MapUnified so normals follow their clipped or
            // generated surfaces instead of the underlying fractal alone.
            // Menger probes use the full hit depth. Analytic primitives
            // ignore iteration count. Both can reuse the cached distance.
            // Other formulas follow the specialized pipeline rule above.
            const bool reuseCenter = !solidProbes && (useSurfaceGradient ||
                (FC_FULL_DEPTH_PROBES && type != FractalTypeCustom));
            const int probeIters = FC_LIVE_ITERATIONS_ON ? iterations : normalIters;
            float d0 = reuseCenter ? cache.distance : MapUnified(pos, params, probeIters, type, fp);
            float3 gradient = float3(
                MapUnified(pos + float3(e,0,0), params, probeIters, type, fp) - d0,
                MapUnified(pos + float3(0,e,0), params, probeIters, type, fp) - d0,
                MapUnified(pos + float3(0,0,e), params, probeIters, type, fp) - d0
            );
            // Normalize a derivative in model units, independent of probe size.
            if (useSurfaceGradient) gradient /= e;
            if (solidProbes && d0 < 0.0f) gradient = -gradient;
            if (worldFieldsActive) {
                float unit = useSurfaceGradient ? 1.0f : e;
                gradient += unit * bubbleWallNormal(gradient / unit, pos, e, params);
            }
            return gradient * rsqrt(dot(gradient, gradient) + (useSurfaceGradient ? kPowEpsilon : gradientGuard));
        }
#ifdef THRESHOLD_CUSTOM_NORMAL_GRADIENT
        // A formula with baked transforms can reproduce its original normal
        // probes in the unscaled domain. External warps need composed probes.
        if (type == FractalTypeCustom && params.spaceWarpCount == 0
            && params.spaceWarpStrength <= 0.0f && blend <= 0.0f) {
            float3 gradient = THRESHOLD_CUSTOM_NORMAL_GRADIENT(pos, fp, normalIters, e, cache.distance);
            return gradient * rsqrt(dot(gradient, gradient) + gradientGuard);
        }
#endif
        float d0;
        if (type == FractalTypeCustom) {
            // Custom embedded DEs often run at low iteration counts (e.g. ported
            // Fragmentarium fractals) and may not have converged at `normalIters`.
            // Using the FULL-iteration cached center (cache.distance) as d0 while
            // the probes run at the reduced count injects a roughly
            // position-constant offset Δ = DE(reduced) − DE(full) into all three
            // finite-difference components equally, collapsing the normal toward a
            // constant direction → flat / "plastic" shading with no depth.
            // Evaluate the center at the SAME reduced count as the probes so Δ
            // cancels and the gradient reflects the true surface normal. (Built-in
            // formulas converge by `normalIters`, so they keep the cheaper cached
            // d0 path below — no behavior change and no extra DE eval for them.)
            d0 = FractalDE_Dispatch(applySpaceWarp(applySphereProjectionDomain(pos, blend, prad), params), type, fp, normalIters);
        }
#ifndef THRESHOLD_CUSTOM_SPACE_WARP
        else if (blend <= 0.0f && cache.transformDEScale > 0.0f) {
            // The hit evaluation already walked the built-in transform stack.
            // With sphere projection off, its divisor is exactly the center
            // scale needed here; avoid walking that same stack again. Custom
            // warp hooks retain their independent legacy DEScale contract.
            d0 = cache.distance * cache.transformDEScale;
        }
#endif
        else {
            d0 = cache.distance * sphereProjectionDEScale(pos, blend, prad)
                 * applySpaceWarpDEScale(applySphereProjectionDomain(pos, blend, prad), params);
        }
        float3 gradient = float3(
            FractalDE_Dispatch(applySpaceWarp(applySphereProjectionDomain(pos + float3(e,0,0), blend, prad), params), type, fp, normalIters) - d0,
            FractalDE_Dispatch(applySpaceWarp(applySphereProjectionDomain(pos + float3(0,e,0), blend, prad), params), type, fp, normalIters) - d0,
            FractalDE_Dispatch(applySpaceWarp(applySphereProjectionDomain(pos + float3(0,0,e), blend, prad), params), type, fp, normalIters) - d0
        );
        return gradient * rsqrt(dot(gradient, gradient) + gradientGuard);
    }
}
