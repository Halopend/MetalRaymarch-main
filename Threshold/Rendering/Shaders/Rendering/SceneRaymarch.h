// Cached scene result - stores orbit state for reuse in normals/colors
struct SceneResult {
    float2 distGlow;    // .x = distance, .y = glow
    OrbitCache cache;   // Cached orbit state from final hit position
    int steps;          // Benchmark metric. Hit: loop index of the converging step. Miss: distance evaluations made (0 = never marched)
    float evaluations = 0.0f; // `steps` for shading: with continuousSteps, a count that varies smoothly between neighbouring rays
    // === CONE-COVERAGE AA (CTSS-lite) ===
    // Set only on a grazed miss when coneCoverageAA is on: the ray missed but its
    // pixel footprint clipped a surface. edgeCoverage is that silhouette's coverage
    // of the pixel (0 = no edge), edgePos/edgeT the closest-approach sample the
    // caller shades and composites over the background. Defaults keep every other
    // SceneResult producer a no-op.
    float  edgeCoverage = 0.0f;
    float3 edgePos = float3(0.0f);
    float  edgeT = 0.0f;
    // === MARCH GUIDE (frame-to-frame warm start) ===
    // Ray distance up to which this march found only open space: the first
    // sample that came within the near band of a surface, else where the march
    // ended. 0 = the ray was not marched (nothing learned). Recorded for the
    // next frame by the entry point; see Temporal/MarchGuide.h.
    float  clearT = 0.0f;
};

// Scale Repeat and Spiral Repeat change copies discontinuously at concentric
// spheres. The DE of one copy only bounds steps *within* its octave. When the
// repeat is the first transform its boundaries can be intersected exactly in
// model space, independently of the formula and any subsequent transforms.
FORCE_INLINE float2 marchRadialRepeat(FractalParams params, int type)
{
#ifndef THRESHOLD_CUSTOM_SPACE_WARP
#ifdef THRESHOLD_CUSTOM_RADIAL_REPEAT
    // A DE can bake in its own leading repeat. Its (log scale, phase)
    // describes model-space spheres only when nothing warps the input first.
    if (type == FractalTypeCustom && params.spaceWarpCount == 0
        && !(FC_SPHERE_PROJECTION_ON && params.sphereProjBlend > 0.0f))
        return THRESHOLD_CUSTOM_RADIAL_REPEAT;
#endif
    if (FC_HAS_SPACEWARP_ON && (WARP_HAS(10) || WARP_HAS(23)) && params.spaceWarpCount > 0
        && !(FC_SPHERE_PROJECTION_ON && params.sphereProjBlend > 0.0f && !formulaUsesContext(type))) {
        SpaceWarpOp op = bakedWarpOp(params.spaceWarpOps, 0);
        int kind = warpOpType(op);
        // log(scale), phase. The initial radius moves the edges like a shift of the phase.
        if (kind == 23) {
            float3 axis;
            return float2(op.p1, op.p2 + warpSpiralAxis(op, axis) / op.p1);
        }
        if (kind == 10 && op.strength > 0.0f)
            return float2(op.p1, op.p2 + op.axisX / op.p1);
    }
#endif
    return float2(0.0f);
}

// Find the first crossing, even if a large step would enter AND leave the
// inner sphere. Recompute only on entry to a new octave, not at every sample.
FORCE_INLINE float nextRepeatCrossing(float3 p, float3 rd, float t, float2 repeatParams)
{
    float radius = length(p);
    float octave = floor(log(max(radius, kRepeatMinRadius)) / repeatParams.x - repeatParams.y) + repeatParams.y;
    float inner = max(exp(octave * repeatParams.x), kRepeatMinRadius);
    float outer = radius < kRepeatMinRadius ? kRepeatMinRadius : exp((octave + 1.0f) * repeatParams.x);
    float b = dot(p, rd);
    float3 perpendicular = cross(p, rd);
    float impactSq = dot(perpendicular, perpendicular);
    float disc = inner * inner - impactSq;
    bool inward = radius >= kRepeatMinRadius && b < 0.0f && disc > 0.0f;
    float root = sqrt(max(inward ? disc : outer * outer - impactSq, 0.0f));
    return t + max((inward ? -root : root) - b, 0.0f);
}

FORCE_INLINE void advanceMarch(float3 ro, float3 rd, float2 repeatParams, float modelUnit,
                               thread float& crossing, thread float& t,
                               thread float& stepLen, thread float& prevClearance)
{
    if (repeatParams.x > 0.0f && stepLen > 0.0f && t + stepLen >= crossing) {
        // A boosted step still needs its overlap check on this side. Only
        // cross once the unboosted distance itself reaches the boundary.
        if (t + prevClearance < crossing) {
            stepLen = prevClearance;
        } else {
            // Move a few float ulps into the next copy. Never count the
            // crossing itself as a hit or interpolate across a field jump.
            float boundary = crossing * modelUnit;
            float modelT = boundary + 2e-6f * max(boundary, length(ro));
            t = modelT / modelUnit;
            stepLen = prevClearance = 0.0f;
            crossing = nextRepeatCrossing(fma(rd, float3(modelT), ro), rd, modelT, repeatParams) / modelUnit;
            return;
        }
    }
    t += stepLen;
}

// One step of relaxed sphere tracing (Keinert et al.). Returns true when the
// previous over-relaxed step overshot (consecutive unbounding spheres no
// longer overlap): stepLen turns negative to retreat inside the last safe
// sphere and omega drops to 1 for the rest of the ray. On a normal step,
// advances stepLen to h·omega. The caller must skip hit registration on a
// failed step — the sample sits past a possibly-skipped gap.
FORCE_INLINE bool relaxedStepUpdate(float h,
                                    thread float& omega,
                                    thread float& prevH,
                                    thread float& stepLen)
{
    bool sorFail = omega > 1.0f && (h + prevH) < stepLen;
    if (UNLIKELY(sorFail)) {
        stepLen -= omega * stepLen;
        omega = 1.0f;
    } else {
        stepLen = h * omega;
    }
    prevH = h;
    return sorFail;
}

// ── DE MARCH PROFILE (type-blind march) ─────────────────────────────────────
// This march contains NO fractal-type logic. Every per-formula tuning value
// it needs arrives as data via the march parameters deOmegaCap /
// deHitThresholdScale / deStartDistance, populated once per frame from
// FractalModelType.deMarchProfile into PrecomputedFractalParams. The values:
//   • deOmegaCap — over-stepping is only provably safe when the DE is a true
//     lower bound. Box/sphere-fold estimators use 1.6; log-DE types can
//     locally OVERESTIMATE, where the overstep-failure test cannot fire and
//     rays would tunnel through thin features (1.1); the fudge-factored
//     Kleinian family sits between (1.2). Custom .threshfx DEs are arbitrary
//     user code and get the heuristic 1.2 default. These caps do not prove
//     that an estimator is a lower bound.
//   • deHitThresholdScale — DEs that report ~4× smaller near-surface values
//     (the log-DE bulb family) declare a 4× finer acceptance floor (0.25).
//   • deStartDistance — tiny-DE formulas declare a smaller near-camera start.
// Smart advance derives its grazing ceiling from the same declared cap:
//   smartCap = 1 + (deOmegaCap − 1) × 3  →  box→2.2, bulb→1.3, default→1.6.

// === SMART ADVANCE (grazing-aware lead-ahead sphere tracing) ===
// Smart advance reads the gradient of the march itself — the change in the DE
// per unit advance, (h - prevH)/stepLen — to decide when to step further than
// plain sphere tracing would. That ratio is the directional derivative of the
// SDF along the ray: ~ -1 when the ray heads straight at the surface (the DE
// shrinks as fast as we move, so plain tracing is already optimal), ~0 when the
// ray skims almost parallel to the surface (the DE barely changes, so plain
// tracing creeps forward in many tiny steps), and >0 when the surface is
// receding. We "lead ahead" by raising the over-relaxation factor as the ray
// flattens out, escaping the slow grazing creep, while leaving head-on
// convergence untouched. Its ceiling is derived from the formula-declared
// deOmegaCap (see the DE MARCH PROFILE note above).
//

// One step of smart-advance sphere tracing. Like relaxedStepUpdate (Keinert),
// but the over-relaxation factor is derived per step from the along-ray DE
// gradient instead of a fixed omega: it ramps from 1 (no boost, while clearly
// converging) up to maxOmega (full lead-ahead, while grazing or receding). The
// same overstep-failure test guards it — when the two unbounding spheres of
// radii prevH and h no longer overlap across the step we just took, geometry
// may hide in the gap, so we retreat to the far edge of the last provably-safe
// sphere and set the sticky `gaveUp` flag, dropping the ray to plain tracing for
// the rest of its life (prevents retreat/boost thrash). The caller must skip hit
// registration on a failed step. Returns true on an overstep failure.
FORCE_INLINE bool smartStepUpdate(float h,
                                  float maxOmega,
                                  thread bool& gaveUp,
                                  thread float& prevH,
                                  thread float& stepLen)
{
    // Unlike relaxedStepUpdate (which only tests when omega>1), smart advance
    // tests every step: the boost is adaptive per step and can exceed 1 from the
    // first grazing sample onward, so the overshoot guard must always be armed.
    bool sorFail = (!gaveUp) && (h + prevH) < stepLen;
    if (UNLIKELY(sorFail)) {
        // Retreat. stepLen here still holds the (overshooting) step we just took,
        // from t_prev to the current t. We reassign it to the SIGNED delta
        // (prevH - stepLen), which is negative, so the caller's `t += stepLen`
        // moves the ray back from t to t_prev + prevH — the far edge of the last
        // provably-safe sphere. Never advances forward on a fail.
        stepLen = prevH - stepLen;
        gaveUp = true;
    } else if (gaveUp || stepLen <= 1e-5f) {
        // Plain sphere tracing: after a retreat, and on the cold-start step
        // where prevH/stepLen aren't yet seeded (no valid gradient).
        stepLen = h;
    } else {
        // Along-ray DE gradient: ~ -1 head-on, ~0 grazing, >0 receding.
        float grad = (h - prevH) / stepLen;
        // Ramp 0→1 across grad ∈ [-0.5, 0]: no boost while clearly converging,
        // full lead-ahead once the surface stops rushing toward us.
        float graze = saturate((grad + 0.5f) * 2.0f);
        stepLen = h * mix(1.0f, maxOmega, graze);
    }
    prevH = h;
    return sorFail;
}

// === MARCH GUIDE BAND ===
// A ray's open stretch ends at the first sample closer than the band to a
// surface. A ray that warm-starts next frame lies within two footprints of a
// ray that recorded, so at any point it skips the field is at least the band
// less two footprints. What is left has to cover:
//  - the glow floor while glow is on: a skipped sample then never carried glow
//    (with glow off no sample carries any, and the floor is zero);
//  - kMarchGuideThresholdMargin hit thresholds: the warm start does not open
//    on a surface. The threshold already contains the cone-march term, so that
//    term is not added a second time.
constant float kMarchGuideThresholdMargin = 1.25f;

FORCE_INLINE float marchGuideGlowFloor(float glowIntensity)
{
    return glowIntensity > 0.0f ? kGlowNearMissFloor : 0.0f;
}

// The band at a sample at ray distance t whose hit threshold is hitThreshold.
FORCE_INLINE float marchGuideBandAt(float t, float hitThreshold, float glowFloor, float footprintPerDist)
{
    return fma(t, 2.0f * footprintPerDist, max(glowFloor, kMarchGuideThresholdMargin * hitThreshold));
}

// Where the pixel cone widens the hit threshold, a full h step can enter
// and leave that band between samples along a foreground silhouette.
// Preserve the original step budget at the ordinary DE tolerance.
// On approach, taper from the full step at 1.8 thresholds down to 0.2 at
// contact. The nonzero floor keeps progress on grazes. Restore full steps
// when moving away, and keep the raw DE for hit tests and interpolation.
FORCE_INLINE float marchStepClearance(float h, float threshold, float previousDistance, float incomingStep)
{
    if (h < threshold || (incomingStep > 0.0f && h >= previousDistance)) return max(h, 0.0f);
    return min(h, 2.0f * h - 1.8f * threshold);
}

// The constant part of the hit threshold, in model units.
//
// A sample p = origin + t·dir is rounded to Float, so the distance measured
// there is uncertain by about the spacing of floats at p, however fine the
// zoom asks the threshold to be. Below that spacing a hit is rounding noise:
// the ray stalls or slips through. Two units in the last place of the largest
// origin coordinate bound it for the whole ray, because the slope term
// (0.0008·t) already exceeds two ulps of whatever t adds. The same floor sizes
// the normal probes (GetNormal). It first exceeds the zoom's own floor near
// 2000× for a surface one unit from the origin, and never at ordinary zoom.
FORCE_INLINE float marchThresholdFloor(float3 origin, float quality, float epsilonScale, float deHitThresholdScale)
{
    float3 magnitude = abs(origin);
    float ulps = 2.0f * FLT_EPSILON * max(max(magnitude.x, magnitude.y), magnitude.z);
    return max(fma(1.0f - quality, 0.003f, 0.0005f * epsilonScale), ulps) * deHitThresholdScale;
}

// Linear upper bound of the band, .x + .y·t, for code that needs it before
// the march (quality 1 outside SceneWithCache).
FORCE_INLINE float2 marchGuideBand(float3 origin, float deHitThresholdScale, float quality, float epsilonScale,
                                   float coneMarchScale, float footprintPerDist, float glowIntensity)
{
    return float2(max(marchGuideGlowFloor(glowIntensity),
                      kMarchGuideThresholdMargin * marchThresholdFloor(origin, quality, epsilonScale, deHitThresholdScale)),
                  kMarchGuideThresholdMargin * max(0.0008f * deHitThresholdScale, coneMarchScale)
                      + 2.0f * footprintPerDist);
}

// Shade the crossing of h(t) - tolerance(t), instead of whichever point
// happened to land below tolerance first. This keeps the depth and cached
// orbit together as the guide or the camera changes the sampling phase.
FORCE_INLINE float interpolateMarchHit(float t, float h, float threshold,
                                      float incomingStep, float previousH,
                                      float slope, float floorTerm, float coneScale)
{
    // The first sample and a retreat after a rejected overstep have no bracket.
    if (incomingStep <= 0.0f) return t;
    float previousT = t - incomingStep;
    float previousThreshold = max(fma(previousT, slope, floorTerm), coneScale * previousT);
    float outside = previousH - previousThreshold;
    if (outside < 0.0f) return t;
    float inside = threshold - h;  // strictly positive on an accepted hit
    // A discontinuous fold can jump far into the object. Keep the correction local.
    return t - min(incomingStep * (inside / (outside + inside)), 2.0f * threshold);
}

// The share of its last step a hitting ray needed: 0 where the previous sample
// was already on the tolerance, 1 where this one only just reached it. Where
// one more evaluation starts to be needed the share restarts from 0, so
// (whole steps + share) has no jump along that contour. Same bracket as
// interpolateMarchHit; `t` is the sample's own distance, before refinement.
FORCE_INLINE float marchHitStepShare(float t, float h, float threshold,
                                     float incomingStep, float previousH,
                                     float slope, float floorTerm, float coneScale)
{
    if (incomingStep <= 0.0f) return 1.0f;
    float previousT = t - incomingStep;
    float outside = previousH - max(fma(previousT, slope, floorTerm), coneScale * previousT);
    return outside < 0.0f ? 1.0f : outside / (outside + (threshold - h));
}

// The zoom-in epsilon scale is inverse magnification. Values above one
// loosen the zoom-out tolerance and must never advance the first sample.
FORCE_INLINE float marchNearScale(float epsilonScale)
{
    return clamp(epsilonScale, 1e-12f, 1.0f);
}

// Raymarch that caches orbit state on hit for reuse in normals/colors.
// deOmegaCap / deHitThresholdScale / deStartDistance are the formula-declared
// march profile (see the DE MARCH PROFILE note) — the march is type-blind.
// The defaults are the conservative profile for DEs that declare nothing.
// warmStartT > 0 is a distance the march guide vouches is open along this ray.
// guideFootprintPerDist > 0 replaces pixelFootprintPerDist in the guide band
// where the rays that record are spaced wider than a pixel (foveated periphery).
// continuousSteps is for shading that draws the march's samples (Iteration Glow, glow).
// Over-relaxed rays retreat at a different sample from their neighbours, which
// jumps the count along contour lines: flat faces came out banded like wood
// grain. The march then takes plain steps, and the last one counts in part.
FORCE_INLINE SceneResult SceneWithCache(float3 rO, float3 rD, float2 fragCoord, float quality, int maxStepsParam, float glowIntensity, FractalParams params, int iterations, float time, int fractalType = 0, FormulaParams fp = {}, int colorIterations = 0, float boundingSphereRadius = 0.0, float3 boundingCenter = float3(0.0), float stepMultiplier = 1.0, float maxRayDistance = kMaxRayDistanceDefault, bool smartAdvance = false, float epsilonScale = 1.0f, float deOmegaCap = 1.2f, float deHitThresholdScale = 1.0f, float deStartDistance = 0.05f, float coneMarchScale = 0.0f, float minimumRayDistance = -1.0f, int coneCoverageAA = 0, float pixelFootprintPerDist = 0.0f, float warmStartT = -1.0f, float guideFootprintPerDist = -1.0f, bool refineHit = false, bool continuousSteps = false)
{
    SceneResult result;
    result.cache = makeEmptyOrbitCache();
    result.steps = 0;
    int type = is_function_constant_defined(FC_FRACTAL_TYPE) ? FC_FRACTAL_TYPE : fractalType;

    const float guideFootprint = guideFootprintPerDist > 0.0f ? guideFootprintPerDist : pixelFootprintPerDist;

    float dither = interleavedGradientNoise(fragCoord, time) * 0.015;
    // Formula-declared near-camera start (tiny-DE formulas start closer so
    // thin surface detail is not skipped).
    const float nearScale = marchNearScale(epsilonScale);
    float t = (deStartDistance + dither) * nearScale;

    // Keep the formula's near limit and honor any proven room-entry distance.
    if (minimumRayDistance > t) t = minimumRayDistance;

    // === BOUNDING SPHERE PRE-TEST (GMT-fractals technique) ===
    // Skip empty space before the fractal's bounding volume.
    // When boundingSphereRadius > 0, ray-sphere intersect jumps t to the
    // sphere entry point, saving dozens of wasted Map() evaluations in void.
    if (boundingSphereRadius > 0.0) {
        float sphereT = rayIntersectBoundingSphere(rO, rD, boundingCenter, boundingSphereRadius);
        if (sphereT < 0.0) {
            // Ray misses bounding sphere entirely — no fractal geometry possible
            result.distGlow = float2(kRayMissThreshold + 100.0, 0.0);
            // March guide: the ray is open along its whole length, but it only
            // vouches for its neighbours up to where it comes within the guide
            // band of the sphere (the band a marched ray would have kept clear).
            float reach = length(rO - boundingCenter) + boundingSphereRadius;
            float band = max(marchGuideGlowFloor(glowIntensity), 2.0f * guideFootprint * reach);
            float bandT = rayIntersectBoundingSphere(rO, rD, boundingCenter, boundingSphereRadius + band);
            result.clearT = bandT < 0.0f ? kMarchGuideOpen : bandT;
            return result;
        }
        t = max(t, sphereT);
    }

    // A guide made from a different ray (including its camera clearance)
    // cannot certify open space in the next copy. Visit that copy ourselves.
    const float2 repeatParams = marchRadialRepeat(params, type);
    float crossing = 0.0f;
    if (repeatParams.x > 0.0f) {
        crossing = nextRepeatCrossing(fma(rD, float3(t), rO), rD, t, repeatParams);
        warmStartT = min(warmStartT, crossing);
    }

    // March guide: skip the stretch the previous frame found open. No dither
    // here: this close to the surface a per-frame offset would re-roll which
    // marginal rays hit on every frame, and without it a still view settles on
    // one start per ray (each frame's start is never before the last one's).
    const bool warmStarted = warmStartT > t;
    t = max(t, warmStartT);
    // The previous frame found this ray open all the way to the far limit:
    // nothing to march. (The loop would evaluate the field once past the limit
    // and leave.)
    if (warmStarted && t > maxRayDistance) {
        result.distGlow = float2(kRayMissThreshold + 100.0, 0.0);
        result.clearT = t;
        return result;
    }

    // March in a camera-relative frame. Rebase the ray's unit of length
    // by powers of two so steps, grazing tests and footprints stay in a
    // stable numeric range. Changing units is exact for normal floats.
    // The DE, clipping, cached orbit, glow and guide always use model units.
    // Clearing the mantissa rounds down to the nearest binary power.
    const float modelUnit = as_type<float>(as_type<uint>(nearScale) & 0x7f800000u);
    const float localUnits = 1.0f / modelUnit;
    const float3 localRay = rD * modelUnit;
    t *= localUnits;
    crossing *= localUnits;
    maxRayDistance *= localUnits;
    float glow = 0.0;

    // The step budget is a uniform, scaled by the per-ray quality factor. It
    // is not a function constant: the bound was never unrollable, and keying
    // pipelines on it recompiled every variant on each slider tick.
    int maxSteps = max(int(float(maxStepsParam) * quality), 4);

    // === RELAXED SPHERE TRACING (Keinert et al., "Enhanced Sphere Tracing") ===
    // Take omega× over-relaxed steps; relaxedStepUpdate() retreats inside the
    // last safe sphere when consecutive unbounding spheres stop overlapping.
    // The ceiling is the formula-declared deOmegaCap — see the DE MARCH
    // PROFILE note for why overestimating estimators must stay closer to 1.
    //
    // When smartAdvance is set (a frame-uniform toggle) the march instead reads
    // the along-ray DE gradient each step and leads ahead through grazing/
    // receding regions — see smartStepUpdate(). The branch is uniform across the
    // dispatch so it stays coherent and near-free.
    smartAdvance = smartAdvance && !continuousSteps;
    float omega = continuousSteps ? 1.0f : clamp(stepMultiplier, 1.0f, deOmegaCap);
    // Only meaningful (and only computed) on the smart-advance path. Derived
    // from the same declared cap so overestimating DEs stay proportionally
    // restrained while grazing.
    float smartCap = smartAdvance ? (1.0f + (deOmegaCap - 1.0f) * 3.0f) : 1.0f;

    // CTSS-lite cone-coverage AA: track the closest lateral approach of the
    // surface, measured as the DE value normalized by this ray's pixel footprint
    // radius (coneR = pixelFootprintPerDist·t). A ray that never crosses the tight
    // threshold but whose minConeRatio drops below 1 grazed a surface inside its
    // pixel — a silhouette edge we anti-alias below.
    // The loop is written twice, unswitched on the frame-uniform coneCoverageAA
    // toggle, so the common (off) march carries no edge-tracking state. Keep the
    // two bodies in sync: they differ only in the edge bookkeeping. (One shared
    // inlined helper for both measured 2% slower on Bulatov.)
    // A hit only records its step and leaves the loop: the orbit-cache
    // evaluation sits after the march so the loop body stays small (measured
    // -7% on Bulatov against evaluating it inside the loop).
    //
    // March guide: openT is the ray's open stretch — the last sample before the
    // first one that came within the guide band of a surface (the next frame may
    // start there). See MARCH GUIDE BAND above.
    const float glowFloor = marchGuideGlowFloor(glowIntensity) * localUnits;
    const float2 guideBand = marchGuideBand(rO, deHitThresholdScale, quality, epsilonScale, coneMarchScale,
                                            guideFootprint, glowIntensity);
    float openT = t;
    bool inBand = false;
    bool gaveUp = false;
    float prevClearance = 0.0;
    float previousDistance = 0.0f;
    float stepLen = 0.0;
    bool hit = false;
    int hitStep = 0;
    // Distance evaluations a ray that never hits made (benchmark metric); set
    // where the loop is left.
    int missEvals = maxSteps;
    float evaluations = float(maxSteps);
    // Hit threshold = (0.0008 t + 0.0005 epsilonScale + 0.003 (1 - quality))
    // * deHitThresholdScale, split into its per-ray constant slope and floor.
    // The floor never drops below float spacing (see marchThresholdFloor).
    const float thresholdSlope = 0.0008f * deHitThresholdScale;
    const float thresholdFloor = marchThresholdFloor(rO, quality, epsilonScale, deHitThresholdScale) * localUnits;
    // Past this t the safety bubble cannot change a sample (see
    // safetyBubbleReach); a sample deeper inside a surface than the margin is
    // a hit with or without it.
    const float bubbleExitT = safetyBubbleReach(rO, params) * localUnits + 4.0f * thresholdFloor;
    if (coneCoverageAA == 0)
    {
        for(int j = 0; j < maxSteps; j++)
        {
            // Acceptance floor. The fixed additive floor is scaled by epsilonScale
            // (=1/effectiveScale) so it shrinks with the marched region on deep
            // zoom — without it the floor dominates once the hit distance falls
            // below ~0.6 and fine detail stops resolving. deHitThresholdScale is
            // the formula-declared floor scale: DEs that report ~4× smaller
            // near-surface values declare 0.25 so their thin detail resolves.
            // Slope and floor are loop-invariant and hoisted (thresholdSlope /
            // thresholdFloor), leaving one fma per step.
            // Cone marching: accept once the DE is within this ray's projected pixel
            // footprint. coneMarchScale is 0 when off (a no-op floor).
            float coneRadius = coneMarchScale * t;
            float threshold = max(fma(t, thresholdSlope, thresholdFloor), coneRadius);

            float3 p = fma(localRay, float3(t), rO);
            // Use unified dispatch for the march loop (no Jacobian overhead)
            float modelH = MapUnified(p, params, iterations, type, fp, t < bubbleExitT);
            float h = modelH * localUnits;

            const float incomingStep = stepLen;
            float clearance = coneRadius >= threshold
                ? marchStepClearance(h, threshold, previousDistance, incomingStep) : h;
            bool sorFail = smartAdvance
                ? smartStepUpdate(clearance, smartCap, gaveUp, prevClearance, stepLen)
                : relaxedStepUpdate(clearance, omega, prevClearance, stepLen);

            // A rejected overstep has not verified the gap behind it. Keep
            // the previous guide distance until the retreat is evaluated.
            inBand = inBand || (h < marchGuideBandAt(t, threshold, glowFloor, guideFootprint));
            openT = (sorFail || inBand) ? openT : t;

            if(UNLIKELY(h < threshold) && !sorFail)
            {
                if (continuousSteps) {
                    float share = marchHitStepShare(t, h, threshold, incomingStep, previousDistance,
                                                    thresholdSlope, thresholdFloor, coneMarchScale);
                    evaluations = float(j) + share;
                    // The sample before the hit fades out of the glow the same way.
                    if (incomingStep > 0.0f)
                        glow -= (1.0f - share) * accumulateGlow(0.0f, previousDistance * modelUnit, glowIntensity);
                }
                if (refineHit)
                    t = interpolateMarchHit(t, h, threshold, incomingStep, previousDistance,
                                            thresholdSlope, thresholdFloor, coneMarchScale);
                hit = true;
                hitStep = j;
                break;
            }

            if (UNLIKELY(t > maxRayDistance))
            {
                missEvals = j + 1;
                // Only the part of the last step inside the limit counts.
                evaluations = float(j) + (incomingStep > 0.0f
                    ? saturate((maxRayDistance - (t - incomingStep)) / incomingStep) : 1.0f);
                break;
            }

            glow = accumulateGlow(glow, modelH, glowIntensity);
            previousDistance = h;
            advanceMarch(rO, rD, repeatParams, modelUnit, crossing, t, stepLen, prevClearance);
        }

        if (hit)
        {
            // Re-iterate with full orbit cache + Jacobian for normals/colors.
            t *= modelUnit;
            float3 p = fma(rD, float3(t), rO);
            OrbitCache hitCache;
            MapWithOrbitCacheUnified(p, params, iterations, type, fp, colorIterations, hitCache);
            result.cache = hitCache;
            result.distGlow = float2(t, finalizeGlow(glow));
            result.steps = hitStep;
            result.evaluations = evaluations;
            // A warm start that registers a hit on its first sample opened on a
            // surface: a ray that grazes within the hit threshold between two
            // samples of the march that vouched for it, or a guide that is wrong
            // (the geometry check missed a change, the estimator overestimates).
            // The hit stands, and the recorded stretch steps back two bands so the
            // next frame approaches the spot with real samples: a graze settles
            // there, a wrong guide keeps retreating a frame at a time until it is right.
            result.clearT = (hitStep == 0 && warmStarted)
                ? max(t - 2.0f * fma(t, guideBand.y, guideBand.x), 0.0f) : openT * modelUnit;
            return result;
        }
    }
    else
    {
        float minConeRatio = 1e9f;
        float3 edgeP = float3(0.0f);
        float edgeTLocal = 0.0f;

        for(int j = 0; j < maxSteps; j++)
        {
            // Acceptance floor. The fixed additive floor is scaled by epsilonScale
            // (=1/effectiveScale) so it shrinks with the marched region on deep
            // zoom — without it the floor dominates once the hit distance falls
            // below ~0.6 and fine detail stops resolving. deHitThresholdScale is
            // the formula-declared floor scale: DEs that report ~4× smaller
            // near-surface values declare 0.25 so their thin detail resolves.
            // Slope and floor are loop-invariant and hoisted (thresholdSlope /
            // thresholdFloor), leaving one fma per step.
            // Cone marching: accept once the DE is within this ray's projected pixel
            // footprint. coneMarchScale is 0 when off (a no-op floor).
            float coneRadius = coneMarchScale * t;
            float threshold = max(fma(t, thresholdSlope, thresholdFloor), coneRadius);

            float3 p = fma(localRay, float3(t), rO);
            // Use unified dispatch for the march loop (no Jacobian overhead)
            float modelH = MapUnified(p, params, iterations, type, fp, t < bubbleExitT);
            float h = modelH * localUnits;

            const float incomingStep = stepLen;
            float clearance = coneRadius >= threshold
                ? marchStepClearance(h, threshold, previousDistance, incomingStep) : h;
            bool sorFail = smartAdvance
                ? smartStepUpdate(clearance, smartCap, gaveUp, prevClearance, stepLen)
                : relaxedStepUpdate(clearance, omega, prevClearance, stepLen);

            // A rejected overstep has not verified the gap behind it. Keep
            // the previous guide distance until the retreat is evaluated.
            inBand = inBand || (h < marchGuideBandAt(t, threshold, glowFloor, guideFootprint));
            openT = (sorFail || inBand) ? openT : t;

            if(UNLIKELY(h < threshold) && !sorFail)
            {
                if (continuousSteps) {
                    float share = marchHitStepShare(t, h, threshold, incomingStep, previousDistance,
                                                    thresholdSlope, thresholdFloor, coneMarchScale);
                    evaluations = float(j) + share;
                    // The sample before the hit fades out of the glow the same way.
                    if (incomingStep > 0.0f)
                        glow -= (1.0f - share) * accumulateGlow(0.0f, previousDistance * modelUnit, glowIntensity);
                }
                if (refineHit)
                    t = interpolateMarchHit(t, h, threshold, incomingStep, previousDistance,
                                            thresholdSlope, thresholdFloor, coneMarchScale);
                hit = true;
                hitStep = j;
                break;
            }

            // Cone-coverage AA: remember the tightest normalized approach on a valid
            // (non-overshoot) step.
            if (!sorFail)
            {
                float coneR = pixelFootprintPerDist * t;
                float ratio = (coneR > 1e-6f) ? (h / coneR) : 1e9f;
                if (ratio < minConeRatio) { minConeRatio = ratio; edgeP = p; edgeTLocal = t; }
            }

            if (UNLIKELY(t > maxRayDistance))
            {
                missEvals = j + 1;
                // Only the part of the last step inside the limit counts.
                evaluations = float(j) + (incomingStep > 0.0f
                    ? saturate((maxRayDistance - (t - incomingStep)) / incomingStep) : 1.0f);
                break;
            }

            glow = accumulateGlow(glow, modelH, glowIntensity);
            previousDistance = h;
            advanceMarch(rO, rD, repeatParams, modelUnit, crossing, t, stepLen, prevClearance);
        }

        if (hit)
        {
            // Re-iterate with full orbit cache + Jacobian for normals/colors.
            t *= modelUnit;
            float3 p = fma(rD, float3(t), rO);
            OrbitCache hitCache;
            MapWithOrbitCacheUnified(p, params, iterations, type, fp, colorIterations, hitCache);
            result.cache = hitCache;
            result.distGlow = float2(t, finalizeGlow(glow));
            result.steps = hitStep;
            result.evaluations = evaluations;
            // A warm start that registers a hit on its first sample opened on a
            // surface: a ray that grazes within the hit threshold between two
            // samples of the march that vouched for it, or a guide that is wrong
            // (the geometry check missed a change, the estimator overestimates).
            // The hit stands, and the recorded stretch steps back two bands so the
            // next frame approaches the spot with real samples: a graze settles
            // there, a wrong guide keeps retreating a frame at a time until it is right.
            result.clearT = (hitStep == 0 && warmStarted)
                ? max(t - 2.0f * fma(t, guideBand.y, guideBand.x), 0.0f) : openT * modelUnit;
            return result;
        }

        // Cone-coverage AA: the march missed, but if its footprint grazed a surface
        // (minConeRatio < 1) record a silhouette edge sample for the caller to shade
        // and composite over the background. Coverage ramps 1 (surface nearly filled
        // the pixel) → 0 (surface just touched the footprint edge). One extra orbit-
        // cache eval, paid only by grazed-miss pixels.
        if (minConeRatio < 1.0f)
        {
            float cov = 1.0f - smoothstep(0.0f, 1.0f, minConeRatio);
            if (cov > (1.0f / 255.0f))
            {
                OrbitCache edgeCache;
                MapWithOrbitCacheUnified(edgeP, params, iterations, type, fp, colorIterations, edgeCache);
                result.cache = edgeCache;
                result.edgeCoverage = cov;
                result.edgePos = edgeP;
                result.edgeT = edgeTLocal * modelUnit;
            }
        }
    }

    // The last proposed step at budget exhaustion has no confirming sample.
    result.clearT = openT * modelUnit;
    result.steps = missEvals;
    result.evaluations = evaluations;
    result.distGlow = float2(kRayMissThreshold + 100.0, finalizeGlow(glow));
    return result;
}
