struct FractalParams {
    float4 scale;
    float absScalem1;
    float absScalePow;
    float sphereRadiusSq;   // Squared sphere radius for sphere fold
    float foldingLimit;     // Box-fold clamp (per-scene shape parameter). A formula
                             // input like the fields above — marches and DE wrappers
                             // never carry it as a loose argument.
    float3 bubbleCenter;
    float bubbleRadius;
    int bubbleEnabled;
    float bubbleShape;      // 0 = sphere, 1 = cube, intermediate = morph
    int bubbleFadeEnabled;  // Enable smooth fade transition
    float bubbleFadeWidth;  // Width of fade region beyond inner radius
    float bubbleStrength;   // Temporal fade (0=off, 1=fully active)
    float sphereProjBlend;  // 0 = off; >0 blends post-fold radial sphere projection (Mandelbox path)
    float sphereProjRadius; // Target radius for the post-fold sphere projection
    float spaceWarpStrength; // 0 = off; drives the custom space warp (built-in Twist or a loaded .threshfx warp)
    float spaceWarpParam1;   // generic warp params (meaning defined by the active warp); built-in Twist uses them as the origin point
    float spaceWarpParam2;
    float spaceWarpParam3;
    float3 spaceWarpAxis;    // built-in Twist rotation axis (orientation); normalized on use — used by the .threshfx custom-warp path only
    // Composable domain-transform stack (Transformations UI). The op array lives
    // ONCE in the constant Uniforms buffer; FractalParams carries only a constant
    // pointer to it + the active count, so the (per-step, by-value) FractalParams
    // stays small — the 8-op array never inflates the march's register footprint.
    // `spaceWarpOps` is dereferenced only when spaceWarpCount > 0 (so a null/garbage
    // pointer with count 0 is safe). count == 0 = stack off → identity.
    constant SpaceWarpOp* spaceWarpOps;
    int spaceWarpCount;
    // Scene-level SDF objects: the block lives ONCE in the constant Uniforms
    // buffer (pointer, like spaceWarpOps). nullptr or count 0 ⇒ identity.
    constant SceneFieldParams* sceneFields;
    // Hand Attraction (visionOS): per-hand interaction sphere + forearm
    // capsules. The block lives ONCE in the constant Uniforms buffer
    // (uniforms.handField); FractalParams carries only this pointer — the
    // flat copy was 168 B of by-value hot-path state (TECH_DEBT.md #8d).
    // nullptr or enabled == 0 ⇒ identity; dereferenced only behind that guard.
    constant HandFieldParams* handField;
};

// Size gate (TECH_DEBT.md #8d): FractalParams travels BY VALUE through the DE
// hot path, so growth directly inflates the march loop's register footprint —
// an embedded array once pushed it to 272 B and collapsed occupancy, and the
// 2026-07 hand/forearm flat fields pushed it to 320 B before moving behind
// `handField` (harness-verified byte-identical). Currently 160 B: DE scalars
// plus POINTERS for the space-warp stack, scene objects, and the hand
// field (their data lives once in constant/device memory — the indirection
// this rule demands). Do NOT bump this bound without a before/after harness
// measurement (Context/PERF_PUSH.md protocol); prefer packing or pointer indirection.
static_assert(sizeof(FractalParams) <= 160,
              "FractalParams (by-value, hot path) grew — run the perf gate before raising this bound (TECH_DEBT.md #8d)");

// ── Per-type domain transforms ──────────────────────────────────────────────
// One function per warp kind so a generated (codegen) stack can call them
// directly — no runtime switch. Strength is specific to each kind. For
// example, a zero angle still repeats the spiral and helical layers.
//   0 Twist · 1 Bend · 2 Mirror Fold · 3 Box Fold · 4 Sphere Fold
//   5 Spherical Inversion · 6 Kaleidoscope · 7 Ripple
FORCE_INLINE float3 warpAxisNorm(SpaceWarpOp op) {
    // Axis is pre-normalized on the CPU (cSpaceWarpStack), so this is a plain load.
    return float3(op.axisX, op.axisY, op.axisZ);
}
FORCE_INLINE float3 warpTwist(float3 p, SpaceWarpOp op) {       // 0
    float strength = op.strength; if (strength <= 0.0f) return p;
    float3 axis = warpAxisNorm(op);
    float angle = strength * dot(p, axis) * 1.5f;
    float c; float s = sincos(angle, c);   // one transcendental for both
    if (op.p2 < 0.0f) s = -s;   // reverse rotation while preserving forward-angle evaluation
    return p * c + cross(axis, p) * s + axis * dot(axis, p) * (1.0f - c);
}
// Max singular value of the twist Jacobian (exact). A twist by θ = k·(p·axis)
// is a shear-rotation: in the (r̂, φ̂, ẑ) frame JᵀJ = [[1,0,0],[0,ρ²,kρ²],[0,kρ²,1+k²ρ²]]
// with ρ = lever arm off the axis, k = 1.5·s, so
//   σmax = sqrt((2 + x² + x·sqrt(x² + 4)) / 2),  x = k·ρ.
// Returning 1.0 (the old "pure rotation" claim — true only ON the axis)
// under-divided the march by up to ~3× at r ≈ 2 → sliced/holed surfaces
// off-axis at the default strength.
FORCE_INLINE float warpTwistDEScale(float3 p, SpaceWarpOp op) {
    if (op.strength <= 0.0f) return 1.0f;
    float3 axis = warpAxisNorm(op);
    float lever = length(p - axis * dot(p, axis));
    float x = 1.5f * op.strength * lever;
    float x2 = x * x;
    // (2 + x² + x·√(x²+4)) / 2 is the perfect square ((x + √(x²+4)) / 2)², and
    // x ≥ 0, so the outer square root is not needed.
    return max(0.5f * (x + sqrt(x2 + 4.0f)), 1.0f);
}
FORCE_INLINE float3 warpBend(float3 p, SpaceWarpOp op) {        // 1
    float strength = op.strength; if (strength <= 0.0f) return p;
    float3 axis = warpAxisNorm(op);
    float along = dot(p, axis);
    float3 perp = p - along * axis;
    float angle = strength * length(perp) * 1.5f;
    float c; float s = sincos(angle, c);   // one transcendental for both
    float3 perpDir = (length(perp) > 1e-6f) ? normalize(perp) : float3(0.0f);
    return perp + axis * (along * c) + perpDir * (along * s);
}
// Max singular value of the bend Jacobian (exact). With a = along-axis
// coordinate, ρ = |perp|, k = 1.5·s, θ = k·ρ and x = a·k, the Jacobian in the
// local orthonormal frame (axis, e_φ, ψ) is block-diagonal:
//   A = [[cosθ, −x·sinθ], [sinθ, 1 + x·cosθ]] (axial/bend plane)
//   tangential stretch = |1 + x·sinc(θ)| (sinc = sin θ / θ, → x·0/0 = x at ρ→0)
// σmax = max(σ(A), |1 + x·sinc θ|). The old 1.0 under-divided the march the
// same way twist did.
FORCE_INLINE float warpBendDEScale(float3 p, SpaceWarpOp op) {
    if (op.strength <= 0.0f) return 1.0f;
    float3 axis = warpAxisNorm(op);
    float along = dot(p, axis);
    float perp = length(p - along * axis);
    float k = 1.5f * op.strength;
    float theta = k * perp;
    float c; float s = sincos(theta, c);   // matches warpBend's angle
    float x = along * k;
    // 2×2 block σmax: sqrt((T + sqrt(T² − 4·det²)) / 2)
    float trace = 2.0f + 2.0f * x * c + x * x;
    float det = c + x;
    float disc = max(trace * trace - 4.0f * det * det, 0.0f);
    float sigmaPlane = sqrt(0.5f * (trace + sqrt(disc)));
    // Tangential stretch: sin(θ)/θ → 1 as θ→0 (guard θ→0).
    float sinc = (theta > 1e-6f) ? (s / theta) : 1.0f;
    float sigmaTangent = abs(1.0f + x * sinc);
    return max(max(sigmaPlane, sigmaTangent), 1.0f);
}
// The axis fields carry each axis's share of the fold (0...1, clamped on the CPU).
FORCE_INLINE float3 warpMirror(float3 p, SpaceWarpOp op) {      // 2
    float3 share = float3(op.axisX, op.axisY, op.axisZ);
    return mix(p, abs(p), clamp(op.strength, 0.0f, 1.0f) * share);
}
// Hall-of-Mirrors per-axis fold: the CLASSIC two-parallel-mirrors tiling — space
// repeats into infinite IDENTICAL mirrored copies, each cell 2L wide. It's a triangle
// wave of period 4L: identity on [−L, L], and every neighbouring cell a same-size
// mirror image of the last (continuous at every wall). Slope is ±1 everywhere, so the
// fold is ISOMETRIC (no DE divisor needed).
FORCE_INLINE float hallMirrorAxis(float c, float L) {
    float period = 4.0f * L;
    float u = c + L;
    float m = u - period * floor(u / period);   // positive mod → [0, 4L)
    return L - fabs(m - 2.0f * L);
}
FORCE_INLINE float3 warpBoxFold(float3 p, SpaceWarpOp op) {     // 3
    float t = clamp(op.strength, 0.0f, 1.0f);
    float3 L = float3(op.axisX, op.axisY, op.axisZ);   // precomputed per-axis limit, each ≥ 0.01
    float3 folded;
    if (op.p2 > 0.5f) {
        // Hall of Mirrors: infinite identical mirrored copies, cells 2L wide.
        folded = float3(hallMirrorAxis(p.x, L.x), hallMirrorAxis(p.y, L.y), hallMirrorAxis(p.z, L.z));
    } else {
        folded = clamp(p, -L, L) * 2.0f - p;            // single Tglad box fold
    }
    return mix(p, folded, t);   // both branches are isometric → no DE divisor (default arm = 1)
}
FORCE_INLINE float3 warpSphereFold(float3 p, SpaceWarpOp op) {  // 4
    float t = clamp(op.strength, 0.0f, 1.0f);
    float r2 = dot(p, p);
    float minR2 = op.p1, maxR2 = op.p2;   // precomputed minR², maxR²
    // The CPU packs minR² ≥ 1e-4 and maxR² > minR², so the inner core and the
    // shell are one divide by the radius clamped from below.
    float factor = (r2 < maxR2) ? maxR2 / max(r2, max(minR2, 1e-6f)) : 1.0f;
    return p * mix(1.0f, factor, t);   // == mix(p, p * factor, t), one scalar blend
}
FORCE_INLINE float warpSphereFoldDEScale(float3 p, SpaceWarpOp op) {
    if (op.strength <= 0.0f) return 1.0f;
    float t = clamp(op.strength, 0.0f, 1.0f);
    float r2 = dot(p, p);
    float minR2 = op.p1, maxR2 = op.p2;   // precomputed minR², maxR²
    // The CPU packs minR² ≥ 1e-4 and maxR² > minR², so the inner core and the
    // shell are one divide by the radius clamped from below.
    float factor = (r2 < maxR2) ? maxR2 / max(r2, max(minR2, 1e-6f)) : 1.0f;
    return max(mix(1.0f, factor, t), 1e-3f);
}
// The sphere sits at the user's Centre (axis fields, RAW, not normalized);
// a zero centre reproduces the origin-centred inversion exactly.
FORCE_INLINE float3 warpInversion(float3 p, SpaceWarpOp op) {   // 5
    float t = clamp(op.strength, 0.0f, 1.0f);
    float3 center = float3(op.axisX, op.axisY, op.axisZ);
    float3 rel = p - center;
    float r2 = max(dot(rel, rel), 1e-6f);
    float factor = clamp(op.p1 / r2, 0.05f, 20.0f);   // op.p1 = precomputed R²
    return center + rel * mix(1.0f, factor, t);   // p == center + rel
}
FORCE_INLINE float warpInversionDEScale(float3 p, SpaceWarpOp op) {
    if (op.strength <= 0.0f) return 1.0f;
    float t = clamp(op.strength, 0.0f, 1.0f);
    float3 rel = p - float3(op.axisX, op.axisY, op.axisZ);
    float r2 = max(dot(rel, rel), 1e-6f);
    float factor = clamp(op.p1 / r2, 0.05f, 20.0f);   // op.p1 = precomputed R²
    return max(mix(1.0f, factor, t), 1e-3f);
}
// Shortest-arc rotation taking the unit vector n onto +Y (inverse = true takes
// +Y back onto n). Its only singular direction, n = −Y, is nudged away on the CPU.
FORCE_INLINE float3 warpAlignAxisToY(float3 p, float3 n, bool inverse) {
    float3 v = float3(-n.z, 0.0f, n.x);   // n × Y
    if (inverse) v = -v;
    float3 vp = cross(v, p);
    return p + vp + cross(v, vp) / (1.0f + n.y);
}
// On the rotation axis the azimuth is arbitrary. Use zero because
// atan2(0, 0) can produce NaN even when the radius is zero.
FORCE_INLINE float warpAzimuth(float2 v) {
    return all(v == 0.0f) ? 0.0f : atan2(v.y, v.x);
}
// The wedges fold around the op's unit axis (default +Y: the XZ-plane fold) and
// op.p2 spins them about it (radians). The default axis and a zero rotation skip
// their extra work, so an untouched Kaleidoscope costs what it always did.
FORCE_INLINE float3 warpKaleido(float3 p, SpaceWarpOp op) {     // 6
    float t = clamp(op.strength, 0.0f, 1.0f);
    float seg = op.p1;   // precomputed π / max(round(segments), 2)
    float3 n = float3(op.axisX, op.axisY, op.axisZ);
    bool tilted = n.y < 0.999999f;
    float3 q = tilted ? warpAlignAxisToY(p, n, false) : p;
    float rotation = op.p2;
    // Up to 9 segments with no spin: fold by mirroring across the wedge's two
    // edges in turn. It is the same map as the angle form below (each mirror
    // lowers |angle| by 2·seg) without atan2, fmod and a per-sample sincos,
    // which ran on every distance evaluation. Above 9 the mirrors cost more.
    int mirrors = int(ceil(0.5f * (M_PI_F / seg - 1.0f) - 1e-4f));
    if (rotation == 0.0f && mirrors <= 4) {
        float cs; float sn = sincos(seg, cs);
        float2 v = float2(q.x, fabs(q.z));
        float2 edgeHi = float2(-sn, cs);    // normal of the edge at +seg
        float2 edgeLo = float2(-sn, -cs);   // normal of the edge at -seg
        for (int i = 0; i < 4; ++i) {
            if (i >= mirrors) break;
            float2 edge = (i & 1) ? edgeLo : edgeHi;
            v -= 2.0f * max(dot(v, edge), 0.0f) * edge;
        }
        float3 mirrored = float3(v.x, q.y, v.y);
        if (tilted) mirrored = warpAlignAxisToY(mirrored, n, true);
        return mix(p, mirrored, t);
    }
    float ang = warpAzimuth(q.xz);
    if (rotation != 0.0f) {
        // Measure the angle from the rotated wedge, wrapped back into ±π so the
        // mirror seam turns with it.
        ang -= rotation;
        ang -= 2.0f * M_PI_F * round(ang / (2.0f * M_PI_F));
    }
    float len = length(q.xz);
    // Reflect alternate wedges so both sides of each seam meet at the
    // same edge of [-seg, seg]. Wrapping straight from +seg to -seg let
    // a single DE step skip a surface, especially at partial strength.
    float phase = fmod(fabs(ang) + seg, 4.0f * seg);
    float a = seg - fabs(phase - 2.0f * seg) + rotation;
    float ca; float sa = sincos(a, ca);   // one transcendental for both
    float3 folded = float3(ca * len, q.y, sa * len);
    if (tilted) folded = warpAlignAxisToY(folded, n, true);
    return mix(p, folded, t);
}
FORCE_INLINE float3 warpRipple(float3 p, SpaceWarpOp op) {      // 7
    float strength = op.strength; if (strength <= 0.0f) return p;
    float3 axis = warpAxisNorm(op);
    float freq = op.p1;   // precomputed max(freq, 0.01)
    return p + axis * (strength * sin(dot(p, axis) * freq + op.p2));
}
// The ripple stretches distance along its axis by 1 + strength·freq·cos(…), so
// its largest stretch anywhere is 1 + strength·freq. The bound is the global
// one, not the local slope: the slope swings from its minimum to its maximum
// within half a wavelength, so a step sized by a flat spot can land past a crest.
FORCE_INLINE float warpRippleDEScale(float3 p, SpaceWarpOp op) {
    (void)p;
    return op.strength > 0.0f ? 1.0f + op.strength * op.p1 : 1.0f;
}

// ── Radial / nested / self-similar family ───────────────────────────────────
// These operate on a LOWER-dimensional reduction of the point (its radius), so the
// "understanding" they carry is purely geometric: where the point sits in a circle,
// a shell, or a self-similar octave. p1/p2 are radii / spacing / scale-factor.
// The tube runs along the op's unit axis (default +Y: the fold acts in XZ). The
// part of p along the axis is kept; only the perpendicular part is folded.
FORCE_INLINE float3 warpCircle(float3 p, SpaceWarpOp op) {      // 8 — sphere fold confined to the plane across the axis
    float t = clamp(op.strength, 0.0f, 1.0f);
    float3 n = float3(op.axisX, op.axisY, op.axisZ);
    float3 along = n * dot(p, n);
    float3 across = p - along;
    float r2 = dot(across, across);
    float minR2 = op.p1, maxR2 = op.p2;   // precomputed minR², maxR²
    // The CPU packs minR² ≥ 1e-4 and maxR² > minR², so the inner core and the
    // shell are one divide by the radius clamped from below.
    float factor = (r2 < maxR2) ? maxR2 / max(r2, max(minR2, 1e-6f)) : 1.0f;
    return along + across * mix(1.0f, factor, t);   // p == along + across
}
FORCE_INLINE float warpCircleDEScale(float3 p, SpaceWarpOp op) {
    if (op.strength <= 0.0f) return 1.0f;
    float t = clamp(op.strength, 0.0f, 1.0f);
    float3 n = float3(op.axisX, op.axisY, op.axisZ);
    float3 across = p - n * dot(p, n);
    float r2 = dot(across, across);
    float minR2 = op.p1, maxR2 = op.p2;   // precomputed minR², maxR²
    // The CPU packs minR² ≥ 1e-4 and maxR² > minR², so the inner core and the
    // shell are one divide by the radius clamped from below.
    float factor = (r2 < maxR2) ? maxR2 / max(r2, max(minR2, 1e-6f)) : 1.0f;
    return max(mix(1.0f, factor, t), 1e-3f);
}
FORCE_INLINE float3 warpShells(float3 p, SpaceWarpOp op) {      // 9 — concentric radial repetition
    float t = clamp(op.strength, 0.0f, 1.0f);
    float d = op.p1;   // precomputed max(spacing, 0.1)
    float r = length(p);
    if (r < 1e-5f) return p;
    // Fold the radius to the nearest shell: a radial sawtooth in [0, d/2]. The
    // radial derivative is ±1 and the tangential factor is ≤1, so this is an
    // isometric fold (deScale = 1, handled by the default warpOpDEScale arm).
    // op.p2 slides every shell outward by that distance (precomputed, < d).
    float shifted = r - op.p2;
    float rNew = fabs(shifted - d * round(shifted / d));
    return p * mix(1.0f, rNew / r, t);
}
// With an offset the innermost shell no longer sits on the origin, so points
// inside it are pushed OUTWARD (rNew > r) and the tangential stretch rNew / r
// exceeds 1. Without an offset rNew ≤ r everywhere and the divisor stays 1.
FORCE_INLINE float warpShellsDEScale(float3 p, SpaceWarpOp op) {
    if (op.p2 == 0.0f || op.strength <= 0.0f) return 1.0f;
    float t = clamp(op.strength, 0.0f, 1.0f);
    float d = op.p1;
    float r = max(length(p), 1e-5f);
    float shifted = r - op.p2;
    float rNew = fabs(shifted - d * round(shifted / d));
    return mix(1.0f, clamp(rNew / r, 1.0f, 20.0f), t);
}
// Compact positive/negative radial regions at proportional sizes:
//   1 − 1/√2, φ⁻², φ⁻¹, and 1.
// Each region has a flat core with a smooth finite shoulder; unlike a sine
// ripple, space between shells is exactly untouched. Region half-width scales
// with its center, preserving the same shape across sizes. At the CPU-clamped
// width ≤ 0.12 the regions do not overlap. smoothstep across the shoulder has
// maximum normalized slope 1.5 / shoulder width (3 for the default half-flat
// region), so dividing the displacement by that slope bounds radial and
// tangential stretch by 1 + strength.
FORCE_INLINE float3 warpCompressionShells(float3 p, SpaceWarpOp op) { // 19
    float strength = op.strength; if (strength <= 0.0f) return p;
    float r = length(p);
    if (r < 1e-5f) return p;

    constexpr float4 scales = float4(
        0.29289321881f,  // 1 − 1/√2
        0.38196601125f,  // φ⁻²
        0.61803398875f,  // φ⁻¹ — consecutive Fibonacci ratios converge here
        1.0f
    );
    constexpr float4 signs = float4(1.0f, -1.0f, 1.0f, -1.0f);
    float4 centers = op.p1 * scales;
    float4 halfWidths = op.p2 * centers;
    float4 x = abs(float4(r) - centers) / halfWidths;
    // op.axisX = flat share of each region; op.axisY = 1.5 / shoulder width.
    float4 regions = float4(1.0f) - smoothstep(float4(op.axisX), float4(1.0f), x);
    float displacement = strength * dot(signs, halfWidths * regions) / op.axisY;
    float rNew = max(r + displacement, 1e-5f);
    return p * (rNew / r);
}
FORCE_INLINE float warpCompressionShellsDEScale(float3 p, SpaceWarpOp op) {
    (void)p;
    return op.strength > 0.0f ? 1.0f + op.strength : 1.0f;
}
// Keep log(0) out of the warp without punching a visible hole in the
// innermost copies. At 65,536× a 1e-5 model radius spans 0.655 world units.
constant float kRepeatMinRadius = 1e-10f;

FORCE_INLINE float3 warpScaleRepeat(float3 p, SpaceWarpOp op) { // 10 — log-radial Droste (growing scales)
    float t = clamp(op.strength, 0.0f, 1.0f);
    float logS = op.p1;   // precomputed log(max(scale, 1.1))
    float r = length(p);
    if (r < kRepeatMinRadius) return p;
    // op.p2 = zoom phase, a fraction of one octave: the octave boundaries and the
    // output shrink together, so the result is periodic in the phase.
    // op.axisX = log(R), the initial radius. It moves the boundaries only.
    float octave = floor((log(r) - op.axisX) / logS - op.p2);
    float scale = exp(-(octave + op.p2) * logS);   // map r into the base octave [R, R·s) (uniform scale within an octave)
    return mix(p, p * scale, t);
}
FORCE_INLINE float warpScaleRepeatDEScale(float3 p, SpaceWarpOp op) {
    if (op.strength <= 0.0f) return 1.0f;
    float t = clamp(op.strength, 0.0f, 1.0f);
    float logS = op.p1;   // precomputed log(max(scale, 1.1))
    float r = max(length(p), kRepeatMinRadius);
    float octave = floor((log(r) - op.axisX) / logS - op.p2);
    float scale = exp(-(octave + op.p2) * logS);   // within an octave the map is a uniform scale → Lipschitz = scale
    return max(mix(1.0f, scale, t), 1e-3f);
}

// ── Reflection group (Coxeter) ──────────────────────────────────────────────
// Knighty-style fold: reflect into the fundamental domain mirror by mirror until
// no mirror is behind the point — no matrices, no inverses. Mirrors 0 and 1 are
// planes through the origin at π/p. The third mirror depends on the geometry,
// precomputed on the CPU (cSpaceWarpStack) and signalled by the sign of axisY:
//   axisY > 0  spherical  1/p+1/q > 1/2  plane through the origin, n2 = (0, axisX, axisY)
//   axisY = 0  Euclidean  1/p+1/q = 1/2  offset plane y = axisX (domain y ≤ axisX)
//   axisY < 0  hyperbolic 1/p+1/q < 1/2  sphere centred (0, axisX, 0), radius −axisY,
//              orthogonal to the ball of radius Size: the Poincaré-ball model. Folding into it
//              is a sphere inversion (conformal, not isometric), so it scales the DE.
// p2 < 0 instead marks a rank-4 {p,q,r} honeycomb (see coxeterHoneycombMirrors):
// p1 = n1.x, p2 = n2.y, and a fourth mirror facing +z — the plane z = axisX when
// axisY = 0 (Euclidean), else a sphere centred (0, 0, axisX) with radius axisY.
// `deScale` receives the accumulated stretch of the fold (1 unless hyperbolic).
// Passes of the three-mirror fold (n0, n1, n2 in that order) that reach the
// chamber of a spherical [p,q] group from ANY start point. The count depends
// only on the starting chamber, so it was found by folding samples from every
// chamber of every group the editor allows (p, q in 2…8), in float32 with this
// mirror order; SpaceWarpStackModel's `coxeterSphericalPasses` and its test
// pin the same table:
//   polyhedral {3,3} {3,4} {4,3} → 3, {3,5} {5,3} → 5
//   dihedral {2,m} {m,2}         → ⌈m / 2⌉  (m = 2…8)
// cp = cos(π/p) and cq = cos(π/q) come straight from the packed mirrors, so no
// acos is needed: cos(π/2) = 0, cos(π/3) = 0.5, cos(π/4) ≈ 0.707,
// cos(π/5) ≈ 0.809, cos(π/6) ≈ 0.866, cos(π/7) ≈ 0.901, cos(π/8) ≈ 0.924.
FORCE_INLINE int coxeterSphericalPasses(float cp, float cq) {
    if (min(cp, cq) < 0.25f) {                 // a right angle: dihedral × mirror
        float c = max(cp, cq);                 // the other order m
        return c < 0.25f ? 1 : c < 0.76f ? 2 : c < 0.88f ? 3 : 4;
    }
    return max(cp, cq) > 0.76f ? 5 : 3;        // order 5 present → icosahedral
}

FORCE_INLINE float3 warpCoxeterFold(float3 p, SpaceWarpOp op, thread float &deScale) {
    deScale = 1.0f;
    float t = clamp(op.strength, 0.0f, 1.0f);
    if (t <= 0.0f) return p;
    const float3 n0 = float3(1.0f, 0.0f, 0.0f);
    float3 n1 = float3(op.p1, op.p2, 0.0f);     // (−cos π/p, sin π/p, 0)

    // Move the sample into the mirror arrangement's local orientation. Keep the
    // zero-angle path free of trigonometry for legacy Coxeter scenes and the fixed
    // Icosahedral Space Cut, whose packed angle is always zero.
    float sourceAngle = op.axisZ;
    float c = 1.0f;
    float s = 0.0f;
    float3 localP = p;
    if (fabs(sourceAngle) > 1e-6f) {
        s = sincos(sourceAngle, c);
        localP = float3(c * p.x - s * p.z, p.y, s * p.x + c * p.z);
    }

    float3 q = localP;
    if (op.p2 < 0.0f) {
        // Rank-4 {p,q,r} honeycomb (p2 = n2.y < 0 marks it): the [p,q] planes
        // through the origin hold one cell; the fourth mirror faces its face
        // centre along z. Each pass steps one cell inwards, and 3D cells
        // multiply quickly, hence the larger pass budget.
        n1 = float3(op.p1, sqrt(max(1.0f - op.p1 * op.p1, 0.0f)), 0.0f);
        float3 n2 = float3(0.0f, op.p2, sqrt(max(1.0f - op.p2 * op.p2, 0.0f)));
        if (op.axisY > 0.0f) {
            // Hyperbolic: sphere mirror centred (0, 0, axisX), radius axisY.
            float3 centre = float3(0.0f, 0.0f, op.axisX);
            float radius2 = op.axisY * op.axisY;
            float stretch = 1.0f;
            for (int i = 0; i < 64; ++i) {
                bool folded = false;
                float d0 = dot(q, n0); if (d0 < 0.0f) { q -= 2.0f * d0 * n0; folded = true; }
                float d1 = dot(q, n1); if (d1 < 0.0f) { q -= 2.0f * d1 * n1; folded = true; }
                float d2 = dot(q, n2); if (d2 < 0.0f) { q -= 2.0f * d2 * n2; folded = true; }
                float3 rel = q - centre;
                float dist2 = dot(rel, rel);
                if (dist2 < radius2) {
                    float k = radius2 / max(dist2, 1e-12f);
                    q = centre + rel * k;
                    stretch *= k;
                    folded = true;
                }
                if (!folded) break;
            }
            deScale = max(mix(1.0f, stretch, t), 1e-3f);
        } else {
            // Euclidean ({4,3,4}): the plane z = axisX. Isometric.
            float height = op.axisX;
            for (int i = 0; i < 64; ++i) {
                bool folded = false;
                float d0 = dot(q, n0); if (d0 < 0.0f) { q -= 2.0f * d0 * n0; folded = true; }
                float d1 = dot(q, n1); if (d1 < 0.0f) { q -= 2.0f * d1 * n1; folded = true; }
                float d2 = dot(q, n2); if (d2 < 0.0f) { q -= 2.0f * d2 * n2; folded = true; }
                if (q.z > height) { q.z = 2.0f * height - q.z; folded = true; }
                if (!folded) break;
            }
        }
    } else if (op.axisY > 0.0f) {
        // Spherical: a finite group, so a fixed number of passes always reaches
        // the chamber (see coxeterSphericalPasses). No early exit: every lane
        // does the same work, and with baked operands the loop fully unrolls.
        // Reflections are isometries → deScale stays 1.
        float3 n2 = float3(0.0f, op.axisX, op.axisY);  // (0, −cos(π/q)/sin(π/p), √…)
        int passes = coxeterSphericalPasses(-op.p1, -op.axisX * op.p2);
        for (int i = 0; i < passes; ++i) {
            q -= 2.0f * min(dot(q, n0), 0.0f) * n0;
            q -= 2.0f * min(dot(q, n1), 0.0f) * n1;
            q -= 2.0f * min(dot(q, n2), 0.0f) * n2;
        }
    } else if (op.axisY == 0.0f) {
        // Euclidean: the third mirror is the plane y = axisX. Each pass walks one
        // tile towards the origin, so far points need more passes. Isometric.
        float offset = op.axisX;
        for (int i = 0; i < 64; ++i) {
            bool folded = false;
            float d0 = dot(q, n0); if (d0 < 0.0f) { q -= 2.0f * d0 * n0; folded = true; }
            float d1 = dot(q, n1); if (d1 < 0.0f) { q -= 2.0f * d1 * n1; folded = true; }
            if (q.y > offset) { q.y = 2.0f * offset - q.y; folded = true; }
            if (!folded) break;
        }
    } else {
        // Hyperbolic: invert in the mirror sphere whenever the point is inside it.
        // Points near the ball's boundary sit many tiles deep, hence more passes.
        float3 centre = float3(0.0f, op.axisX, 0.0f);
        float radius2 = op.axisY * op.axisY;
        float stretch = 1.0f;
        for (int i = 0; i < 48; ++i) {
            bool folded = false;
            float d0 = dot(q, n0); if (d0 < 0.0f) { q -= 2.0f * d0 * n0; folded = true; }
            float d1 = dot(q, n1); if (d1 < 0.0f) { q -= 2.0f * d1 * n1; folded = true; }
            float3 rel = q - centre;
            float dist2 = dot(rel, rel);
            if (dist2 < radius2) {
                // |dq'| = (r²/|q−c|²)|dq|: inversion magnifies inside the sphere.
                float k = radius2 / max(dist2, 1e-12f);
                q = centre + rel * k;
                stretch *= k;
                folded = true;
            }
            if (!folded) break;
        }
        deScale = max(mix(1.0f, stretch, t), 1e-3f);
    }

    // Return the folded point to world orientation before applying the amount blend.
    if (fabs(sourceAngle) > 1e-6f) {
        q = float3(c * q.x + s * q.z, q.y, -s * q.x + c * q.z);
    }
    return mix(p, q, t);
}

FORCE_INLINE float3 warpCoxeter(float3 p, SpaceWarpOp op) {    // 11 — [p,q] mirror group fold
    float unusedScale;
    return warpCoxeterFold(p, op, unusedScale);
}

/// DE divisor of the Coxeter fold: 1 for spherical / Euclidean groups (pure
/// reflections); the accumulated inversion stretch for hyperbolic ones,
/// tilings and honeycombs alike.
FORCE_INLINE float warpCoxeterDEScale(float3 p, SpaceWarpOp op) {
    // Only sphere mirrors stretch: rank 3 packs them with axisY < 0, the rank-4
    // honeycomb (p2 < 0) with axisY > 0.
    bool inverts = op.p2 < 0.0f ? op.axisY > 0.0f : op.axisY < 0.0f;
    if (!inverts) return 1.0f;
    float deScale;
    (void)warpCoxeterFold(p, op, deScale);
    return deScale;
}

// ── Plane fold (Mandelbulber kaleidoscopic IFS) ──────────────────────────────
// One conditional plane reflection — the kIFS inner fold: reflect p across the
// plane {dot(p,n)=d} ONLY when it sits behind the plane (dot < d). n is the unit
// normal (a VECTOR the user aims, precomputed on CPU); d = op.p1 (signed distance);
// strength = Mandelbulber's per-plane INTENSITY (0..1 blend; 1 = a true reflection
// → isometric, deScale 1). Matches kaleidoscopic_ifs.cl:
//   length = dot(z, direction); if (length < distance) z -= direction*2*(length-distance)*intensity;
// Stack several (each a mirror plane) to build the kaleidoscopic / Sierpinski set.
FORCE_INLINE float3 warpPlaneFold(float3 p, SpaceWarpOp op) {  // 12
    float intensity = clamp(op.strength, 0.0f, 1.0f);
    if (intensity <= 0.0f) return p;
    float3 n = warpAxisNorm(op);   // unit plane normal
    float d = op.p1;               // signed plane distance from origin
    float len = dot(p, n);
    if (len < d) {
        p -= n * (2.0f * (len - d) * intensity);
    }
    return p;
}

// ── Menger fold (abs + descending sort) ──────────────────────────────────────
// Fold into the positive octant, then sort the components so the largest is on X.
// abs() and the coordinate swaps are both isometries (|slope|=1, permutation) →
// deScale stays 1. This is the Mandelbulber `transf_abs_sym3` / Menger-sponge prep:
// stacked with a Scale + Offset it builds the sponge's octahedral self-similarity.
FORCE_INLINE float3 warpMengerFold(float3 p, SpaceWarpOp op) {  // 13
    float t = clamp(op.strength, 0.0f, 1.0f);
    float3 a = abs(p);
    // Descending sort as a min/max network: the same values as the three
    // conditional swaps, without branches. With the strength baked as a
    // parameter literal the compiler turned the swaps into divergent branches
    // inside the warp loop (Menger Sponge went from 16 ms to 19.5 ms baked).
    float hi = max(a.x, a.y), lo = min(a.x, a.y);
    a.x = hi; a.y = lo;
    hi = max(a.x, a.z); lo = min(a.x, a.z);
    a.x = hi; a.z = lo;
    hi = max(a.y, a.z); lo = min(a.y, a.z);
    a.y = hi; a.z = lo;
    return mix(p, a, t);
}
// ── Tiling (domain repeat) ───────────────────────────────────────────────────
// Wrap space into an infinite lattice of identical cells of edge `size` centred on
// the origin: p -= size·round(p/size). A translation per cell → isometric (the
// `round` term is piecewise-constant, contributes 0 to the derivative), deScale 1.
// The axis fields carry the precomputed cell edge PER AXIS (size × proportion);
// a zero edge means that axis does not repeat.
FORCE_INLINE float3 warpTiling(float3 p, SpaceWarpOp op) {      // 14
    float t = clamp(op.strength, 0.0f, 1.0f);
    float3 s = max(float3(op.axisX, op.axisY, op.axisZ), 0.0f);
    float3 cell = round(p / max(s, 1e-6f));
    float3 q = p - s * cell;
    if (op.p2 > 0.5f) {
        // Mirror Cells: flip every odd cell, so neighbours meet as reflections
        // (still an isometry, continuous across each wall).
        q = select(q, -q, (fmod(fabs(cell), 2.0f) > 0.5f) && (s > 0.0f));
    }
    return mix(p, q, t);
}
// ── Uniform scale (IFS glue) ─────────────────────────────────────────────────
// Straight uniform scale of the domain by `strength` (the master slider IS the
// factor here — no 0..1 blend). |∇ f(p·s)| = s, so the DE must be divided by s to
// stay Lipschitz-1: warpScaleDEScale returns exactly s. Between two folds this is
// the classic fold→scale IFS step that grows Sierpinski / Menger structure.
FORCE_INLINE float3 warpScale(float3 p, SpaceWarpOp op) {       // 15
    return p * op.strength;   // strength = scale factor (not clamped to 0..1)
}
FORCE_INLINE float warpScaleDEScale(float3 p, SpaceWarpOp op) {
    return max(abs(op.strength), 1e-3f);
}
// ── Offset fold (abs about an off-origin centre) ─────────────────────────────
// p ↦ |p + c|: a mirror fold whose crease is shifted by the offset vector c (the
// Axis/Offset sliders, used RAW — not normalized). Breaks the origin-symmetry of
// Mirror Fold, giving asymmetric Mandelbox-like structure. Fold+translate → the
// blended map is Lipschitz ≤ 1, so deScale 1 (default arm).
FORCE_INLINE float3 warpOffsetFold(float3 p, SpaceWarpOp op) {  // 16
    float t = clamp(op.strength, 0.0f, 1.0f);
    float3 c = float3(op.axisX, op.axisY, op.axisZ);   // raw offset (not normalized)
    return mix(p, abs(p + c), t);
}

// ── Mandelbox recurrence step ────────────────────────────────────────────────
// Unlike an ordinary domain warp, this op needs the ORIGINAL stack input p0:
//   z' = scale * sphereFold(boxFold(z)) + p0
// Repeating the op therefore reconstructs the actual Mandelbox recurrence instead
// of merely applying its three component transforms once. p1 = fold limit,
// p2 = min radius squared, axisX = fixed radius squared, strength = signed scale.
FORCE_INLINE float mandelboxStepSphereScale(float3 folded, SpaceWarpOp op) {
    // The CPU packs 1e-4 ≤ minR² < fixedR², so the three regions (inner ball,
    // shell, outside the fixed sphere) are one clamp and one divide.
    return op.axisX / clamp(dot(folded, folded), max(op.p2, 1e-6f), op.axisX);
}
FORCE_INLINE float3 warpMandelboxStep(float3 p, float3 p0, SpaceWarpOp op) { // 17
    float3 folded = fma(clamp(p, -op.p1, op.p1), float3(2.0f), -p);
    float sphereScale = mandelboxStepSphereScale(folded, op);
    return fma(folded, sphereScale * op.strength, p0);
}
// Mandelbox derivative recurrence is affine, not purely multiplicative. originDE
// is 1 for a legacy standalone step and the captured group-input derivative when
// the step is iterated inside a repeat group.
FORCE_INLINE float warpMandelboxDEUpdate(float3 p, float currentDE, float originDE, SpaceWarpOp op) {
    float3 folded = fma(clamp(p, -op.p1, op.p1), float3(2.0f), -p);
    float localScale = abs(op.strength) * mandelboxStepSphereScale(folded, op);
    return fma(currentDE, localScale, originDE);
}

// ── Rigid motions (IFS glue) ─────────────────────────────────────────────────
// Rotate: Rodrigues' rotation about the op's unit axis. The CPU packs
// p1 = cos θ and p2 = sin θ from the angle, so a march step runs no
// trigonometry. Move: p + offset · amount (offset RAW, in the axis fields).
// Both are isometries → deScale stays 1 (default arm).
FORCE_INLINE float3 warpRotate(float3 p, SpaceWarpOp op) {      // 20
    float3 axis = warpAxisNorm(op);
    return p * op.p1 + cross(axis, p) * op.p2 + axis * (dot(axis, p) * (1.0f - op.p1));
}
FORCE_INLINE float3 warpTranslate(float3 p, SpaceWarpOp op) {   // 21
    return p + float3(op.axisX, op.axisY, op.axisZ) * clamp(op.strength, 0.0f, 1.0f);
}

// The march needs point and distance divisor together. The two-argument
// overloads below let point-only and divisor-only paths discard unused work.
// `curve` is the second term of the safe step. A step with a constant stretch
// only needs the divisor: step = d / deScale. A Möbius step stretches more the
// closer a point is to the one it sends to infinity, so its safe step depends
// on the distance d itself: step = d / (deScale + d · curve). See warpMobius
// and warpedDistance. Sphere Inversion carries one too. It is zero for every
// other step.
// The last three fields are for steps that cut space (see "Steps that cut
// space" below). `cut` describes the cut nearest the sample: x = distance to
// the nearer edge of its ring, y = to the farther edge, z = thickness of the
// ring across the nearer edge, all in the cutting step's input space, and
// w = how much the steps before it stretch lengths. `cutSide` is -1 when the
// nearer edge is the inner one, +1 the outer one, 0 with no cut. `probe`
// asks a walk for the point just across that edge instead of the sample.
// `foldBend` and `freeReach` belong to Sphere Fold and Tube Fold (see "Safe
// step through Sphere Fold and Tube Fold"). `foldBend` adds to the curve term
// but stays apart from it, because Scale Repeat's cut only looks at `curve`.
// A step no longer than `freeReach` needs neither.
struct SpaceTransform {
    float3 point; float deScale; float curve = 0.0f;
    float4 cut = float4(0.0f); int cutSide = 0; int probe = 0;
    float foldBend = 0.0f; float freeReach = 3.4e38f;
};
// The steps that carry a curve term: Sphere Inversion (5) and Möbius (30).
#define WARP_HAS_CURVE (WARP_HAS(5) || WARP_HAS(30))
// The steps that carry a fold bend: Sphere Fold (4) and Tube Fold (8).
#define WARP_HAS_FOLD_BEND (WARP_HAS(4) || WARP_HAS(8))

FORCE_INLINE SpaceTransform warpVortex(float3 p, SpaceWarpOp op, float deScale) { // 22
    float t = length(p) / op.p1;
    if (t >= 1.0f) return {p, deScale};
    float3 axis = warpAxisNorm(op);
    float turn = op.strength * (M_PI_F / 180.0f);
    float angle = turn * (1.0f - smoothstep(0.0f, 1.0f, t));
    float c; float s = sincos(angle, c);
    float3 tangent = cross(axis, p);
    float3 rotated = p * c + tangent * s + axis * (dot(axis, p) * (1.0f - c));
    // Rotation followed by a shear. Its magnitude is the angular slope
    // times the distance to the axis, even when p is outside the equator.
    float k = 6.0f * abs(turn) * t * (1.0f - t) * length(tangent) / op.p1;
    float stretch = 0.5f * (k + sqrt(k * k + 4.0f));
    return {rotated, deScale * stretch};
}
FORCE_INLINE float3 warpVortex(float3 p, SpaceWarpOp op) {
    return warpVortex(p, op, 1.0f).point;
}
FORCE_INLINE float warpVortexDEScale(float3 p, SpaceWarpOp op) {
    return warpVortex(p, op, 1.0f).deScale;
}

// The packed axis is the unit axis times the initial radius R. Returns log(R)
// and leaves the unit axis. At R = 1 the packed axis is used untouched.
FORCE_INLINE float warpSpiralAxis(SpaceWarpOp op, thread float3& axis) {
    axis = warpAxisNorm(op);
    float size2 = dot(axis, axis);
    if (abs(size2 - 1.0f) < 1e-4f) return 0.0f;
    axis *= rsqrt(size2);
    return 0.5f * log(size2);
}
FORCE_INLINE SpaceTransform warpSpiralRepeat(float3 p, SpaceWarpOp op, float deScale) { // 23
    float radius = length(p);
    if (radius < kRepeatMinRadius) return {p, deScale};
    // Fold into the base octave as in Scale Repeat. Each octave has its
    // own constant rotation, so only the uniform scale stretches distances.
    // The initial radius moves the octave edges only.
    float3 axis;
    float edge = warpSpiralAxis(op, axis);
    float octave = floor((log(radius) - edge) / op.p1 - op.p2) + op.p2;
    float scale = exp(-octave * op.p1);
    float angle = octave * (op.strength * (M_PI_F / 180.0f));
    float c; float s = sincos(angle, c);
    float3 rotated = p * c + cross(axis, p) * s + axis * (dot(axis, p) * (1.0f - c));
    return {rotated * scale, deScale * max(scale, 1e-3f)};
}
FORCE_INLINE float3 warpSpiralRepeat(float3 p, SpaceWarpOp op) {
    return warpSpiralRepeat(p, op, 1.0f).point;
}
FORCE_INLINE float warpSpiralRepeatDEScale(float3 p, SpaceWarpOp op) {
    return warpSpiralRepeat(p, op, 1.0f).deScale;
}

FORCE_INLINE SpaceTransform warpJuliaStep(float3 p, SpaceWarpOp op, float deScale) { // 24
    // The limit matches the Iterations slider and the guide's juliaMaxSteps.
    int count = int(clamp(floor(op.strength + 0.5f), 0.0f, 16.0f));
    float2 z = p.xy;
    float2 offset = float2(op.p1, op.p2);
    float stretch2 = 1.0f;
    for (int i = 0; i < count; ++i) {
        float radius2 = dot(z, z);
        if (radius2 > 16.0f) break;   // Stop before squaring an escaped point.
        // Each complex square stretches both planar directions by 2|z|.
        stretch2 *= 4.0f * radius2;
        z = float2(z.x * z.x - z.y * z.y, 2.0f * z.x * z.y) + offset;
    }
    // The untouched depth direction always has unit stretch.
    return {float3(z, p.z), deScale * max(1.0f, sqrt(stretch2))};
}
FORCE_INLINE float3 warpJuliaStep(float3 p, SpaceWarpOp op) {
    return warpJuliaStep(p, op, 1.0f).point;
}
FORCE_INLINE float warpJuliaStepDEScale(float3 p, SpaceWarpOp op) {
    return warpJuliaStep(p, op, 1.0f).deScale;
}

// ── Mandelbulb Step (27) ────────────────────────────────────────────────────
// One pass of the Mandelbulb recurrence, z' = zⁿ + c, in the White/Nylander
// triplex form with the latitude measured from the XY plane (the convention of
// Formulas/Mandelbulb/Mandelbulb.h). c is the ORIGINAL point p0, so like the
// Mandelbox Step this op needs the stack or group input; in Julia mode c is the
// constant in the axis fields instead.
// strength = power n, p1 = bailout², p2 > 0.5 = Julia, axis = Julia constant.
// A point past the bailout is left alone: a repeat group runs every pass, and
// raising an escaped point to the power again overflows within a few passes.
// The derivative follows dr' = n·rⁿ⁻¹·dr + dr₀ (no + dr₀ in Julia mode).
// Over the Bulb Seed primitive (0.5·r·ln r) the stack's seed / dr is then the
// Mandelbulb's own distance estimate. A point that was already outside the
// bailout when it arrived still has dr = dr₀, where 0.5·r·ln r overestimates
// the distance to the bulb; its divisor is raised so the result is at most
// r − 0.9·bailout, the far-field cap the formula applies.
FORCE_INLINE SpaceTransform warpMandelbulbStep(float3 p, float3 p0, float deScale, float originDE,
                                               SpaceWarpOp op) {
    SpaceTransform r;
    r.point = p;
    r.deScale = deScale;
    float r2 = dot(p, p);
    if (r2 > op.p1) {
        if (deScale <= originDE) {
            float radius = sqrt(r2);
            float seed = 0.5f * radius * log(radius);
            r.deScale = deScale * max(1.0f, seed / max(radius - 0.9f * sqrt(op.p1), 1e-4f));
        }
        return r;
    }
    float power = op.strength;
    float radius = sqrt(r2);
    float rn1 = pow(radius, power - 1.0f);
    float cosTheta, cosPhi;
    float sinTheta = sincos(asin(clamp(p.z / max(radius, 1e-12f), -1.0f, 1.0f)) * power, cosTheta);
    float sinPhi = sincos(warpAzimuth(p.xy) * power, cosPhi);
    bool julia = op.p2 > 0.5f;
    float3 c = julia ? float3(op.axisX, op.axisY, op.axisZ) : p0;
    r.point = (rn1 * radius) * float3(cosTheta * cosPhi, cosTheta * sinPhi, sinTheta) + c;
    r.deScale = max(fma(deScale, power * rn1, julia ? 0.0f : originDE), 1e-3f);
    return r;
}

FORCE_INLINE SpaceTransform warpPinchBulge(float3 p, SpaceWarpOp op, float deScale) { // 25
    float3 q = p - float3(op.axisX, op.axisY, op.axisZ);
    float t = max(0.0f, 1.0f - length(q) / op.p1);
    float pull = op.strength * t * t;
    // The tangential scale is f(r), the radial scale f(r) + r f'(r).
    float tangent = 1.0f - pull;
    float radial = tangent + 2.0f * op.strength * t * (1.0f - t);
    float stretch = max(1.0f, max(abs(tangent), abs(radial)));
    return {p - q * pull, deScale * stretch};
}
FORCE_INLINE float3 warpPinchBulge(float3 p, SpaceWarpOp op) {
    return warpPinchBulge(p, op, 1.0f).point;
}
FORCE_INLINE float warpPinchBulgeDEScale(float3 p, SpaceWarpOp op) {
    return warpPinchBulge(p, op, 1.0f).deScale;
}

// Map the nearest layer back to its seed by undoing its rise, rotation
// about +Y and orbit offset. These rigid motions preserve distance.
FORCE_INLINE float3 warpHelicalRepeat(float3 p, SpaceWarpOp op) { // 26
    float layer = floor(p.y / op.p1 + 0.5f);
    float angle = -layer * (op.strength * (M_PI_F / 180.0f));
    float c; float s = sincos(angle, c);
    return float3(c * p.x + s * p.z - op.p2, p.y - layer * op.p1, c * p.z - s * p.x);
}

// ── Ring Wrap (28) ──────────────────────────────────────────────────────────
// Bend a straight row along Z into a ring around the op's axis. The point's
// place on the ring becomes (distance outside the ring, height, arc length),
// and the arc folds into one of N equal cells.
// strength = ring radius R, p1 = cell angle 2π/N, p2 = 2/σ² where σ is the
// chord-to-arc ratio across a cell (both packed on the CPU), axis = unit axis.
// The arc stretches by R/ρ at distance ρ from the axis. That is only the local
// stretch: a ray heading inward meets a larger one, and a chord is shorter than
// its arc. √(2R / (σ²ρ)) covers both for any surface at least R/2 from the axis.
// Nothing sits near the axis then, and there 8 is already safe for every N.
FORCE_INLINE SpaceTransform warpRingWrap(float3 p, SpaceWarpOp op, float deScale) { // 28
    float radius = op.strength;
    if (radius <= 0.0f) return {p, deScale};
    float3 n = warpAxisNorm(op);
    bool tilted = n.y < 0.999999f;
    float3 q = tilted ? warpAlignAxisToY(p, n, false) : p;
    float rho = length(q.xz);
    float angle = warpAzimuth(q.xz);
    angle -= op.p1 * floor(angle / op.p1 + 0.5f);
    float3 bent = float3(rho - radius, q.y, radius * angle);
    if (tilted) bent = warpAlignAxisToY(bent, n, true);
    float t = radius / max(rho, 1e-6f * radius);
    return {bent, deScale * clamp(max(t, sqrt(t * op.p2)), 1.0f, 8.0f)};
}
FORCE_INLINE float3 warpRingWrap(float3 p, SpaceWarpOp op) {
    return warpRingWrap(p, op, 1.0f).point;
}
FORCE_INLINE float warpRingWrapDEScale(float3 p, SpaceWarpOp op) {
    return warpRingWrap(p, op, 1.0f).deScale;
}

// ── 4D Rotate (29) ──────────────────────────────────────────────────────────
// Lift space onto a hypersphere of radius R by stereographic projection, turn
// it by θ in the plane of the op's axis and the fourth dimension, and project
// back. With y = p/R, h = y·axis, c = cos(θ/2), s = sin(θ/2) that reduces to
//   y' = (y − axis·(2hs² + (|y|² − 1)·s·c)) / |c·axis − s·y|².
// p1 = R, p2 = s, packed on the CPU with the sign that makes c ≥ 0.
// The map is conformal, so its local stretch is exactly λ = 1/|c·axis − s·y|².
// λ grows toward the point that is sent to infinity, so a step of d/λ can jump
// across a surface. The largest safe step for a distance d (in units of R) is
// d / (λ + d·|s|·√λ). d itself is not known here, but it is at most |y'| + 1
// for any shape that comes within R of the centre.
// In a repeat group that margin is weighted by the group's starting scale, not
// the accumulated one. Compounding it every pass shrank the steps until rays
// stopped short and drew false surfaces; leaving it out made them miss surfaces.
// Near the point sent to infinity those steps shrink to nothing, which drew a
// small ball in empty space. Anything within kRotate4DContent·R of the centre
// after the turn started at least 1/(|s|(|s|·kRotate4DContent + c)) from that
// point, so a ray closer than that can step out to it. Copies farther away than
// that (an endless Tiling) are dropped inside this small region.
// Points within 1e-4·R of the one sent to infinity all land at a far point.
// Returning them to the centre would draw a speck there, and at a half turn it
// would map the centre to itself and overflow the divisor in a repeat group.
constant float kRotate4DContent = 12.0f;
FORCE_INLINE SpaceTransform warpRotate4D(float3 p, float deScale, float originDE, SpaceWarpOp op) { // 29
    float s = op.p2;
    if (s == 0.0f) return {p, deScale};
    float c = sqrt(max(1.0f - s * s, 0.0f));
    float3 axis = warpAxisNorm(op);
    float3 y = p / op.p1;
    float3 pole = c * axis - s * y;
    float pole2 = dot(pole, pole);
    float stretch = 1.0f / max(pole2, 1e-8f);
    float along = 2.0f * dot(y, axis) * s * s + (dot(y, y) - 1.0f) * s * c;
    float3 turned = pole2 < 1e-8f ? axis * 1e4f : (y - axis * along) * stretch;
    float size = length(turned) + 1.0f;   // the most the remaining distance can be
    float reach = size * fabs(s) * sqrt(stretch);
    float divisor = deScale * stretch + min(deScale, originDE) * reach;
    float clear = (1.0f / (fabs(s) * kRotate4DContent + c) - sqrt(pole2)) / fabs(s);
    if (clear > 0.0f) divisor = min(divisor, deScale * size / clear);
    return {turned * op.p1, divisor};
}

// ── Möbius (30) ─────────────────────────────────────────────────────────────
// The loxodromic Möbius map that keeps the sphere of radius R: a turn about the
// op's axis n, then a slide along it. With y = p/R and a = k·n (|k| < 1),
//   y' = ((1 + 2a·y + |y|²)·a + (1 − k²)·y) / |n + k·y|².
// It fixes the poles ±R·n and moves everything else from −n toward +n.
// strength = k, p1 = R, p2 = sin(twist/2) packed with a cosine ≥ 0.
// The map is conformal, so its local stretch is exactly λ = (1 − k²)/|n + k·y|².
// For any Möbius map |f(x) − f(z)| = √(λ(x)·λ(z))·|x − z|, and |n + k·z| falls by
// at most |k|·ρ over a step of ρ, so the largest safe step for a distance d is
// exactly d / (λ + d·c) with c = |k| / (R·|n + k·y|). Nothing is assumed about
// the scene: the stack carries c beside the divisor (SpaceTransform.curve) and
// the distance is applied where it is known (warpedDistance).
// Through a chain the two terms compose as S' = S·λ and C' = C + S·c, where S
// is the divisor accumulated before this step; a later step with stretch L
// multiplies S and leaves C alone.
// The axis is packed with length 1 + Step Safety. Safety scales c: 1 is the
// exact bound, 0 ignores it (stretch only), above 1 steps shorter than needed.
FORCE_INLINE SpaceTransform warpMobius(float3 p, float deScale, float curve, SpaceWarpOp op) { // 30
    float k = clamp(op.strength, -0.95f, 0.95f);
    float s = op.p2;
    if (k == 0.0f && s == 0.0f) return {p, deScale, curve};
    float3 packed = float3(op.axisX, op.axisY, op.axisZ);
    float packedLength = length(packed);
    float3 n = packed / packedLength;
    float3 y = p / op.p1;
    if (s != 0.0f) {
        float3 side = cross(n, y);
        y += side * (2.0f * s * sqrt(max(1.0f - s * s, 0.0f))) + cross(n, side) * (2.0f * s * s);
    }
    if (k == 0.0f) return {y * op.p1, deScale, curve};
    float along = dot(n, y), y2 = dot(y, y);
    float3 pole = n + k * y;
    float pole2 = max(dot(pole, pole), 1e-12f);   // as a square it cannot round below zero
    float keep = 1.0f - k * k;
    float3 moved = (n * (k * (1.0f + 2.0f * k * along + y2)) + y * keep) / pole2;
    float bend = (packedLength - 1.0f) * fabs(k) / (op.p1 * sqrt(pole2));
    return {moved * op.p1, deScale * keep / pole2, curve + deScale * bend};
}

// ── General Möbius (30, two slots) ──────────────────────────────────────────
// Every Möbius map of space is p ↦ t + s·Rot·J(p − c), with J the identity or
// the inversion x ↦ R²·x/|x|². Twelve numbers, so the step spans two slots:
// see SpaceWarpOp in ShaderTypes.h. Q carries the rotation and √|s| together,
// and Q x Q* = |Q|²·x + 2·q × (w·x + q × x) needs no square root.
// With r = |p − c| the stretch is λ = |s|·R²/r². A step of ρ takes r down to at
// least r − ρ, so the image moves at most λ·ρ·r/(r − ρ) and the largest safe
// step for a distance d is d / (λ + d/r): the curve term is 1/r, scaled by Step
// Safety. It composes as in warpMobius.
// Limit Stretch keeps Sphere Inversion's clamp on the factor (0.05…20) and
// its curve term, so a converted Sphere Inversion steps as it did.
FORCE_INLINE SpaceTransform warpMobiusGeneral(float3 p, float deScale, float curve,
                                              SpaceWarpOp a, SpaceWarpOp b) {
    float3 x = p - float3(a.axisX, a.axisY, a.axisZ);
    float g = a.strength;   // not inverting: ±1
    float bend = 0.0f;
    if ((a.groupControl & kSpaceWarpMobiusInvert) != 0) {
        float radius2 = fabs(a.strength);
        float r2 = dot(x, x);
        if ((a.groupControl & kSpaceWarpMobiusLimit) != 0) {
            g = clamp(radius2 / max(r2, 1e-6f), 0.05f, 20.0f);   // as warpInversion
            // And its curve term (see transformRadialWarpOp), not scaled by
            // Step Safety: a converted Sphere Inversion steps as it did.
            if (g < 20.0f) bend = rsqrt(max(r2, 1e-6f));
        } else {
            // Points at the centre go far away, in a fixed direction when r = 0.
            float floor2 = max(1e-8f * radius2, 1e-12f);
            if (r2 < floor2) {
                x = r2 > 0.0f ? x * sqrt(floor2 / r2) : float3(sqrt(floor2), 0.0f, 0.0f);
                r2 = floor2;
            }
            g = radius2 / r2;
            bend = a.p1 * rsqrt(r2);
        }
        g = copysign(g, a.strength);
    }
    float3 q = float3(b.strength, b.p1, b.p2);
    float w = a.p2;
    float scale = dot(q, q) + w * w;
    float3 turned = scale * x + 2.0f * cross(q, w * x + cross(q, x));
    return {float3(b.axisX, b.axisY, b.axisZ) + g * turned,
            deScale * max(fabs(g) * scale, 1e-6f), curve + deScale * bend};
}
// One slot is the loxodromic form, a head with its tail the general one. A
// head without its tail, or a tail met on its own, does nothing.
FORCE_INLINE SpaceTransform warpMobiusStep(float3 p, float deScale, float curve,
                                           SpaceWarpOp op, SpaceWarpOp tail) {
    const int wide = op.groupControl & (kSpaceWarpWideHead | kSpaceWarpWideTail);
    if (wide == 0) return warpMobius(p, deScale, curve, op);
    if (wide != kSpaceWarpWideHead || (tail.groupControl & kSpaceWarpWideTail) == 0) return {p, deScale, curve};
    return warpMobiusGeneral(p, deScale, curve, op, tail);
}

// Dispatch discriminator. When the baked mask names exactly one warp kind, every
// packed op is of that kind (the mask is a superset of the packed stack's
// types), so the kind is a compile-time constant and the switches below fold to
// their single live case with no per-op load or compare chain.
FORCE_INLINE int warpOpType(SpaceWarpOp op) {
    const int kinds = FC_WARP_TYPE_MASK_V & 0x7fffffff;   // every bit below kWarpTypeMaskGroupBit
    const bool sole = is_function_constant_defined(FC_WARP_TYPE_MASK) && popcount(kinds) == 1;
    return sole ? int(ctz(kinds)) : op.type;
}

// Runtime dispatch (default path): a coherent switch over op.type. Unknown
// discriminators FAIL CLOSED to identity: they previously fell into the twist
// arm, so a newer build's stack rendered an unplanned Twist on an older install.
// `tail` is the next slot, for a step that spans two. Callers with one slot
// pass the op itself (the three-argument overload below).
FORCE_INLINE float3 applyWarpOp(float3 p, float3 stackOrigin, SpaceWarpOp op, SpaceWarpOp tail) {
    switch (warpOpType(op)) {
        default: return p;
        case 0: return WARP_HAS(0) ? warpTwist(p, op) : p;
        case 1: return WARP_HAS(1) ? warpBend(p, op) : p;
        case 2: return WARP_HAS(2) ? warpMirror(p, op) : p;
        case 3: return WARP_HAS(3) ? warpBoxFold(p, op) : p;
        case 4: return WARP_HAS(4) ? warpSphereFold(p, op) : p;
        case 5: return WARP_HAS(5) ? warpInversion(p, op) : p;
        case 6: return WARP_HAS(6) ? warpKaleido(p, op) : p;
        case 7: return WARP_HAS(7) ? warpRipple(p, op) : p;
        case 8: return WARP_HAS(8) ? warpCircle(p, op) : p;
        case 9: return WARP_HAS(9) ? warpShells(p, op) : p;
        case 10: return WARP_HAS(10) ? warpScaleRepeat(p, op) : p;
        case 11: return WARP_HAS(11) ? warpCoxeter(p, op) : p;
        case 12: return WARP_HAS(12) ? warpPlaneFold(p, op) : p;
        case 13: return WARP_HAS(13) ? warpMengerFold(p, op) : p;
        case 14: return WARP_HAS(14) ? warpTiling(p, op) : p;
        case 15: return WARP_HAS(15) ? warpScale(p, op) : p;
        case 16: return WARP_HAS(16) ? warpOffsetFold(p, op) : p;
        case 17: return WARP_HAS(17) ? warpMandelboxStep(p, stackOrigin, op) : p;
        case 18: return WARP_HAS(18) ? warpCoxeter(p, op) : p;
        case 19: return WARP_HAS(19) ? warpCompressionShells(p, op) : p;
        case 20: return WARP_HAS(20) ? warpRotate(p, op) : p;
        case 21: return WARP_HAS(21) ? warpTranslate(p, op) : p;
        case 22: return WARP_HAS(22) ? warpVortex(p, op) : p;
        case 23: return WARP_HAS(23) ? warpSpiralRepeat(p, op) : p;
        case 24: return WARP_HAS(24) ? warpJuliaStep(p, op) : p;
        case 25: return WARP_HAS(25) ? warpPinchBulge(p, op) : p;
        case 26: return WARP_HAS(26) ? warpHelicalRepeat(p, op) : p;
        case 27: return WARP_HAS(27) ? warpMandelbulbStep(p, stackOrigin, 1.0f, 1.0f, op).point : p;
        case 28: return WARP_HAS(28) ? warpRingWrap(p, op) : p;
        case 29: return WARP_HAS(29) ? warpRotate4D(p, 1.0f, 1.0f, op).point : p;
        case 30: return WARP_HAS(30) ? warpMobiusStep(p, 1.0f, 0.0f, op, tail).point : p;
    }
}
FORCE_INLINE float3 applyWarpOp(float3 p, float3 stackOrigin, SpaceWarpOp op) {
    return applyWarpOp(p, stackOrigin, op, op);
}
// Conservative DE divisor for one op (radial / scaling warps stretch distance;
// twist/bend shears stretch it too — see warpTwistDEScale/warpBendDEScale).
FORCE_INLINE float warpOpDEScale(float3 p, SpaceWarpOp op) {
    switch (warpOpType(op)) {
        case 0:  return WARP_HAS(0) ? warpTwistDEScale(p, op) : 1.0f;
        case 1:  return WARP_HAS(1) ? warpBendDEScale(p, op) : 1.0f;
        case 4:  return WARP_HAS(4) ? warpSphereFoldDEScale(p, op) : 1.0f;
        case 5:  return WARP_HAS(5) ? warpInversionDEScale(p, op) : 1.0f;
        case 7:  return WARP_HAS(7) ? warpRippleDEScale(p, op) : 1.0f;
        case 8:  return WARP_HAS(8) ? warpCircleDEScale(p, op) : 1.0f;
        case 9:  return WARP_HAS(9) ? warpShellsDEScale(p, op) : 1.0f;
        case 10: return WARP_HAS(10) ? warpScaleRepeatDEScale(p, op) : 1.0f;
        case 15: return WARP_HAS(15) ? warpScaleDEScale(p, op) : 1.0f;
        case 19: return WARP_HAS(19) ? warpCompressionShellsDEScale(p, op) : 1.0f;
        case 22: return WARP_HAS(22) ? warpVortexDEScale(p, op) : 1.0f;
        case 23: return WARP_HAS(23) ? warpSpiralRepeatDEScale(p, op) : 1.0f;
        case 24: return WARP_HAS(24) ? warpJuliaStepDEScale(p, op) : 1.0f;
        case 25: return WARP_HAS(25) ? warpPinchBulgeDEScale(p, op) : 1.0f;
        case 28: return WARP_HAS(28) ? warpRingWrapDEScale(p, op) : 1.0f;
        case 11: case 18: return (WARP_HAS(11) || WARP_HAS(18)) ? warpCoxeterDEScale(p, op) : 1.0f;
        default: return 1.0f;
    }
}
// Update the accumulated DE divisor. Most transforms are multiplicative; the
// Mandelbox recurrence has the standard derivative +1 term and is special-cased.
FORCE_INLINE float warpOpDEUpdate(float3 p, float currentDE, float originDE, SpaceWarpOp op, SpaceWarpOp tail) {
    if (WARP_HAS(17) && warpOpType(op) == 17) return warpMandelboxDEUpdate(p, currentDE, originDE, op);
    // The divisor does not depend on the origin point, only on its derivative.
    if (WARP_HAS(27) && warpOpType(op) == 27) return warpMandelbulbStep(p, p, currentDE, originDE, op).deScale;
    if (WARP_HAS(29) && warpOpType(op) == 29) return warpRotate4D(p, currentDE, originDE, op).deScale;
    // Divisor only. The curve term travels with SpaceTransform (transformWarpOp).
    if (WARP_HAS(30) && warpOpType(op) == 30) return warpMobiusStep(p, currentDE, 0.0f, op, tail).deScale;
    return currentDE * warpOpDEScale(p, op);
}

// Explicit kind allows known group sequences to bypass runtime dispatch entirely.
// ── Safe step through Sphere Inversion ──────────────────────────────────────
// The step is T(p) = c + rel·B with rel = p − c, r = |rel|,
//   B = (1 − t) + t·f(r),  f(r) = clamp(R²/r², 0.05, 20).
// Dividing the distance by B alone is not safe: B is the stretch AT p, and it
// grows toward the centre, so a step that moves inward lands where space is
// stretched more. The exact rule is  step = d / (B + d/r):  a curve term 1/r.
//
// Proof. Write G(p) = c + rel·f(r), so T = (1 − t)·Id + t·G, and take any q
// with |p − q| ≤ ρ < r. Put g(r) = r·f(r), the radius G sends radius r to.
// With θ the angle between the two points as seen from c,
//   |G(p) − G(q)|² = (g(r_p) − g(r_q))² + 2·g(r_p)·g(r_q)·(1 − cos θ),
//   |p − q|²       = (r_p − r_q)²       + 2·r_p·r_q·(1 − cos θ),
// so the ratio is at most the larger of the radial slope |Δg|/|Δr| and the
// angular factor √(f(r_p)·f(r_q)). Two facts about f bound both:
//   (i)  f is non-increasing;
//   (ii) r²·f(r) = clamp(R², 0.05·r², 20·r²) is non-decreasing,
//        so f(r′) ≤ f(r)·r²/r′² for r′ ≤ r.
// Angular: r_q ≥ r − ρ, so f(r_q) ≤ f(r − ρ) ≤ f(r)·r²/(r − ρ)² by (i), (ii),
// and √(f(r)·f(r_q)) ≤ f(r)·r/(r − ρ).
// Radial: |g′| = f in every zone, so |Δg| ≤ ∫ f. Inward (r_q < r), (ii) gives
// ∫ f ≤ f(r)·r²·(1/r_q − 1/r) = f(r)·(r/r_q)·|Δr| ≤ f(r)·r/(r − ρ)·|Δr|.
// Outward, f ≤ f(r) by (i).
// Hence |G(p) − G(q)| ≤ ρ·f(r)·r/(r − ρ), and
//   |T(p) − T(q)| ≤ ρ·[(1 − t) + t·f(r)·r/(r − ρ)] ≤ ρ·B·r/(r − ρ).
// Setting ρ = d/(B + d/r) makes the right side exactly d. ∎
// It holds in all three zones of the clamp. In the inner zone f(r) = 20 is
// the largest f anywhere, so |G(p) − G(q)| ≤ 20·ρ outright and no curve term
// is needed there; it is added only where the factor is below 20.
// Through a chain it composes as in warpMobius: C′ = C + S/r, S′ = S·B.
//
// ── Safe step through Sphere Fold and Tube Fold ─────────────────────────────
// Their factor is f(r) = R²/r² in the shell, its largest value in the core and
// 1 outside, so (i) and (ii) hold and the curve term 1/r is again enough. In
// the core f is the largest anywhere and no curve term is needed.
// Outside, a ball that does not reach the fold is not stretched at all, so
// there the plain step stands up to `freeReach`, the distance to the fold
// divided by the stretch S before it. Beyond that the larger of the two safe
// steps applies: freeReach itself, or the one with the curve term.
// Machine-checked in Engine/Proofs/ThresholdProofs: grows_radial (the growth),
// carried_radial (S′ = S·B, C′ = C + S/r) and radial_free (freeReach).
// Mandelbox feedback groups do not use this: their distance is the formula's
// own running-derivative estimate, and they keep its step.
FORCE_INLINE SpaceTransform transformRadialWarpOp(SpaceTransform input,
                                                  SpaceWarpOp op, int kind) {
    float3 p = input.point;
    SpaceTransform r = input;
    float t = clamp(op.strength, 0.0f, 1.0f);
    // `kept` is the part of p the fold leaves alone, `rel` the part it scales:
    // Sphere Fold scales all of p, Sphere Inversion scales p about its centre,
    // Tube Fold scales only the part across its axis.
    float3 kept = float3(0.0f);
    float3 rel = p;
    if (kind == 5) {
        kept = float3(op.axisX, op.axisY, op.axisZ);
        rel = p - kept;
    } else if (kind == 8) {
        float3 n = float3(op.axisX, op.axisY, op.axisZ);
        kept = n * dot(p, n);
        rel = p - kept;
    }
    float radius2 = dot(rel, rel);
    float factor = 1.0f;
    if (kind == 5) {
        factor = clamp(op.p1 / max(radius2, 1e-6f), 0.05f, 20.0f);
    } else if (radius2 < op.p2) {
        // Core and shell share one divide (see warpSphereFold).
        factor = op.p2 / max(radius2, max(op.p1, 1e-6f));
    }
    // p == kept + rel, so mix(p, kept + rel * factor, t) == kept + rel * blend:
    // one scalar blend scales the point and is the DE divisor.
    float blend = mix(1.0f, factor, t);
    r.point = kind == 4 ? p * blend : kept + rel * blend;
    if (op.strength > 0.0f) {
        if (kind == 5 && factor < 20.0f) r.curve = input.curve + input.deScale * rsqrt(max(radius2, 1e-6f));
        if (kind != 5 && radius2 > op.p1) {
            float radius = sqrt(radius2);
            r.foldBend = input.foldBend + input.deScale / radius;
            r.freeReach = radius2 < op.p2 ? 0.0f : min(input.freeReach, (radius - sqrt(op.p2)) / input.deScale);
        }
        r.deScale *= max(blend, 1e-3f);
    }
    return r;
}

// Combined evaluation contract: consume the incoming point/divisor and return
// both outputs. Scratch values belong only to this sample and operation; never
// carry geometry caches across arbitrary transforms. New operations can retain
// the legacy pair of functions through the default adapter below, then opt into
// a fused implementation when they have shared work worth eliminating.
FORCE_INLINE float warpOpDEUpdate(float3 p, float currentDE, float originDE, SpaceWarpOp op) {
    return warpOpDEUpdate(p, currentDE, originDE, op, op);
}
FORCE_INLINE SpaceTransform transformWarpOpCore(SpaceTransform input,
                                            float3 origin, float originDE,
                                            SpaceWarpOp op, SpaceWarpOp tail) {
    float3 p = input.point;
    SpaceTransform r = input;
    const int opType = warpOpType(op);
    switch (opType) {
        case 0: {
            if (!WARP_HAS(0)) return r;
            if (op.strength <= 0.0f) return r;
            float3 axis = warpAxisNorm(op);
            float along = dot(p, axis);
            float lever = length(p - axis * along);
            float angle = op.strength * along * 1.5f;
            float c; float s = sincos(angle, c);
            if (op.p2 < 0.0f) s = -s;
            r.point = p * c + cross(axis, p) * s + axis * along * (1.0f - c);
            float x = 1.5f * op.strength * lever;
            float x2 = x * x;
            r.deScale *= max(0.5f * (x + sqrt(x2 + 4.0f)), 1.0f);   // see warpTwistDEScale
            return r;
        }
        case 1:
            if (!WARP_HAS(1)) return r;
            // Keep these separate: sharing intermediates changes Metal's floating-
            // point contraction and amplified DE rounding in repeated bend groups.
            r.deScale *= warpBendDEScale(p, op);
            r.point = warpBend(p, op);
            return r;
        case 2: if (WARP_HAS(2)) r.point = warpMirror(p, op); return r;
        case 3: if (WARP_HAS(3)) r.point = warpBoxFold(p, op); return r;
        case 6: if (WARP_HAS(6)) r.point = warpKaleido(p, op); return r;
        case 7:
            if (!WARP_HAS(7)) return r;
            r.deScale *= warpRippleDEScale(p, op);
            r.point = warpRipple(p, op);
            return r;
        case 9: {
            if (!WARP_HAS(9)) return r;
            // The point and the divisor share the radius and the folded radius.
            float t = clamp(op.strength, 0.0f, 1.0f);
            float radius = length(p);
            float safeRadius = max(radius, 1e-5f);
            float shifted = safeRadius - op.p2;
            float folded = fabs(shifted - op.p1 * round(shifted / op.p1));
            // One ratio serves the divisor and the point.
            float ratio = folded / safeRadius;
            if (op.p2 != 0.0f && op.strength > 0.0f)
                r.deScale *= mix(1.0f, clamp(ratio, 1.0f, 20.0f), t);
            if (radius < 1e-5f) return r;
            r.point = p * mix(1.0f, ratio, t);
            return r;
        }
        case 10: {
            if (!WARP_HAS(10)) return r;
            // The point and derivative share the log-radial octave. Preserve
            // the point-only and derivative-only paths' behavior at the origin.
            float radius = length(p);
            float t = clamp(op.strength, 0.0f, 1.0f);
            float octave = floor((log(max(radius, kRepeatMinRadius)) - op.axisX) / op.p1 - op.p2);
            float scale = exp(-(octave + op.p2) * op.p1);
            if (op.strength > 0.0f)
                r.deScale *= max(mix(1.0f, scale, t), 1e-3f);
            if (radius < kRepeatMinRadius) return r;
            r.point = mix(p, p * scale, t);
            return r;
        }
        case 11: case 18: {
            if (!(WARP_HAS(11) || WARP_HAS(18))) return r;
            float foldScale;
            r.point = warpCoxeterFold(p, op, foldScale);
            r.deScale *= foldScale;   // 1 unless a hyperbolic sphere mirror inverted
            return r;
        }
        case 12: if (WARP_HAS(12)) r.point = warpPlaneFold(p, op); return r;
        case 13: if (WARP_HAS(13)) r.point = warpMengerFold(p, op); return r;
        case 14: if (WARP_HAS(14)) r.point = warpTiling(p, op); return r;
        case 15:
            if (!WARP_HAS(15)) return r;
            r.deScale *= warpScaleDEScale(p, op);
            r.point = warpScale(p, op);
            return r;
        case 16: if (WARP_HAS(16)) r.point = warpOffsetFold(p, op); return r;
        case 20: if (WARP_HAS(20)) r.point = warpRotate(p, op); return r;
        case 21: if (WARP_HAS(21)) r.point = warpTranslate(p, op); return r;
        case 22: return WARP_HAS(22) ? warpVortex(p, op, r.deScale) : r;
        case 23: return WARP_HAS(23) ? warpSpiralRepeat(p, op, r.deScale) : r;
        case 24: return WARP_HAS(24) ? warpJuliaStep(p, op, r.deScale) : r;
        case 25: return WARP_HAS(25) ? warpPinchBulge(p, op, r.deScale) : r;
        case 26: if (WARP_HAS(26)) r.point = warpHelicalRepeat(p, op); return r;
        case 27: return WARP_HAS(27) ? warpMandelbulbStep(p, origin, input.deScale, originDE, op) : r;
        case 28: return WARP_HAS(28) ? warpRingWrap(p, op, r.deScale) : r;
        case 29: return WARP_HAS(29) ? warpRotate4D(p, input.deScale, originDE, op) : r;
        case 30: return WARP_HAS(30) ? warpMobiusStep(p, input.deScale, input.curve, op, tail) : r;
        case 19:
            if (!WARP_HAS(19)) return r;
            r.deScale *= warpCompressionShellsDEScale(p, op);
            r.point = warpCompressionShells(p, op);
            return r;
        case 4: case 5: case 8:
            if (!(WARP_HAS(4) || WARP_HAS(5) || WARP_HAS(8))) return r;
            return transformRadialWarpOp(input, op, opType);
        case 17: { // Affine derivative recurrence must preserve origin feedback.
            if (!WARP_HAS(17)) return r;
            float3 folded = fma(clamp(p, -op.p1, op.p1), float3(2.0f), -p);
            float factor = mandelboxStepSphereScale(folded, op);
            r.point = fma(folded, factor * op.strength, origin);
            r.deScale = fma(input.deScale, abs(op.strength) * factor, originDE);
            return r;
        }
        default:
            r.deScale = warpOpDEUpdate(p, input.deScale, originDE, op, tail);
            r.point = applyWarpOp(p, origin, op, tail);
            return r;
    }
}

// ── Steps that cut space ────────────────────────────────────────────────────
// Scale Repeat maps each ring R s^k <= |p| < R s^(k+1) onto the kept band with a
// uniform scale of its own. The scene is cut at every ring edge: content that
// crosses the band's edge stops there and the next ring shows another part of
// it. A distance measured through one ring's scale says nothing about what
// lies across an edge, so a march that trusts it steps over the cut faces of
// the neighbouring ring and draws them as stripes.
//
// Work in the cutting step's input space. Let g be the distance from the
// sample to the nearer edge of its ring, G to the farther edge, and W the
// thickness of the ring across the nearer edge. Let e be the point of that
// edge nearest the sample, and v the scene's safe distance at e measured
// through the neighbouring ring's scale. That ring's field, read with its one
// scale everywhere, never changes faster than distance, so every solid point
// x of the neighbouring ring has |x - e| >= v, and it is across the edge, so
//     |x - sample| >= max(g, v - g).
// Whatever lies past the neighbouring ring is at least g + W away, and
// whatever lies past the farther edge at least G. A step of
//     min(own distance, max(g, min(v - g, g + W)), G)
// therefore reaches no surface it has not measured. Dividing by the stretch
// of the steps before the cut turns it into a march step, as for any distance.
//
// Where the neighbouring ring is solid at the edge (v <= 0) the step shrinks
// to g, and the ray lands on the cut face as on any surface. Where it is
// empty there, v is positive and the ray crosses in one step.
//
// Only the first Scale Repeat of a stack is treated, and not after a step
// that carries a curve term (Sphere Inversion, Möbius); those keep the
// distance they had.
constant float kWarpCutEdgeNudge = 1e-4f;
FORCE_INLINE SpaceTransform transformWarpCut(SpaceTransform input, SpaceTransform r, SpaceWarpOp op) {
    r.cut = input.cut;
    r.cutSide = input.cutSide;
    r.probe = input.probe;
    if (warpOpType(op) != 10 || op.strength <= 0.0f || input.cutSide != 0 || input.curve != 0.0f) return r;
    const float radius = max(length(input.point), kRepeatMinRadius);
    const float octave = floor((log(radius) - op.axisX) / op.p1 - op.p2);
    const float inner = exp((octave + op.p2) * op.p1 + op.axisX);
    const float outer = inner * exp(op.p1);
    if (input.probe != 0) {
        // The edge point, a hair into the neighbouring ring, through that ring's scale.
        const float side = float(input.probe);
        const float edge = input.probe < 0 ? inner * (1.0f - kWarpCutEdgeNudge) : outer * (1.0f + kWarpCutEdgeNudge);
        const float3 e = input.point * (edge / radius);
        const float scale = exp(-(octave + side + op.p2) * op.p1);
        const float t = clamp(op.strength, 0.0f, 1.0f);
        r.point = mix(e, e * scale, t);
        r.deScale = input.deScale * max(mix(1.0f, scale, t), 1e-3f);
        r.probe = 0;
        r.cutSide = input.probe;   // later Scale Repeats are left alone, as in the first walk
        return r;
    }
    const float toInner = radius - inner, toOuter = outer - radius;
    const bool inward = toInner <= toOuter;
    r.cut = float4(min(toInner, toOuter), max(toInner, toOuter),
                   inward ? inner * (1.0f - exp(-op.p1)) : outer * (exp(op.p1) - 1.0f), input.deScale);
    r.cutSide = inward ? -1 : 1;
    return r;
}
// True when the distance `d` would carry the march across the nearer edge.
FORCE_INLINE bool warpCutNeedsProbe(float d, SpaceTransform w) {
    return WARP_HAS(10) && w.cutSide != 0 && d * w.cut.w > w.cut.x;
}
// `d` limited by what lies across the edge: `neighbour` is the scene's raw
// distance at the probe point, `probe` the transforms that led there.
FORCE_INLINE float warpCutDistance(float d, float neighbour, SpaceTransform w, SpaceTransform probe) {
    const float v = neighbour / probe.deScale * w.cut.w;
    const float reach = min(max(w.cut.x, min(v - w.cut.x, w.cut.x + w.cut.z)), w.cut.y);
    return min(d, reach / w.cut.w);
}

// Every step but Möbius leaves the curve term as it found it. Most of them
// build a fresh result, so restore it here, once, for all of them. The cut
// record is carried the same way.
FORCE_INLINE SpaceTransform transformWarpOp(SpaceTransform input, float3 origin, float originDE,
                                            SpaceWarpOp op, SpaceWarpOp tail) {
    SpaceTransform r = transformWarpOpCore(input, origin, originDE, op, tail);
    if (WARP_HAS_CURVE && warpOpType(op) != 30 && warpOpType(op) != 5) r.curve = input.curve;
    if (WARP_HAS_FOLD_BEND && warpOpType(op) != 4 && warpOpType(op) != 8) {
        r.foldBend = input.foldBend;
        // A step whose stretch grows from the first moment leaves no free reach.
        r.freeReach = r.curve > input.curve ? 0.0f : input.freeReach;
    }
    if (WARP_HAS(10)) r = transformWarpCut(input, r, op);
    return r;
}
FORCE_INLINE SpaceTransform transformWarpOp(SpaceTransform input,
                                            float3 origin, float originDE, SpaceWarpOp op) {
    return transformWarpOp(input, origin, originDE, op, op);
}

// A step may span two slots. `warpOpSlots` is the stride past a lone step.
// Inside a repeat group the stride stays one slot, so the baked walk unrolls
// as before, and the tail slot runs as a step that does nothing.
FORCE_INLINE int warpOpSlots(SpaceWarpOp op) {
    return (WARP_HAS(30) && (op.groupControl & kSpaceWarpWideHead) != 0) ? 2 : 1;
}
FORCE_INLINE SpaceWarpOp warpOpTail(constant SpaceWarpOp* ops, int slot, int n, SpaceWarpOp head) {
    if (!WARP_HAS(30) || (head.groupControl & kSpaceWarpWideHead) == 0 || slot + 1 >= n) return head;
    return bakedWarpOp(ops, min(slot + 1, kMaxSpaceWarpOps - 1));
}

// The safe step for a distance `d` measured after the transforms in `w`.
FORCE_INLINE float warpedDistance(float d, SpaceTransform w) {
    if (WARP_HAS_FOLD_BEND) {
        const float plain = d / w.deScale;
        if (plain <= w.freeReach) return plain;
        return max(w.freeReach, d / (w.deScale + max(d, 0.0f) * (w.curve + w.foldBend)));
    }
    return WARP_HAS_CURVE ? d / (w.deScale + max(d, 0.0f) * w.curve) : d / w.deScale;
}

// raw ÷ warpedDistance(raw): what the whole chain divided this distance by.
FORCE_INLINE float warpedDivisor(float raw, SpaceTransform w) {
    if (WARP_HAS_FOLD_BEND) return raw > 0.0f ? raw / warpedDistance(raw, w) : w.deScale;
    return w.deScale + max(raw, 0.0f) * w.curve;
}
// Undo what a fold inside a Mandelbox feedback group added (see
// transformRadialWarpOp): such a group keeps its own estimate.
FORCE_INLINE void keepFeedbackEstimate(thread SpaceTransform& r, float foldBend, float freeReach) {
    r.foldBend = foldBend;
    r.freeReach = freeReach;
}

// The deconstructed Mandelbox is the overwhelmingly common repeated group. Keep
// its three editable uniform ops, but execute their fixed type sequence directly:
// one coherent group branch and no inner-loop switches. This preserves live child
// parameters while avoiding 2 dynamic dispatches per child, per distance sample.
FORCE_INLINE bool isBoxSphereScaleGroup(constant SpaceWarpOp* ops,
                                        int start, int groupLength) {
    return groupLength == 3
        && bakedWarpOp(ops, start).type == 3
        && bakedWarpOp(ops, start + 1).type == 4
        && bakedWarpOp(ops, start + 2).type == 15;
}

FORCE_INLINE float3 applyBoxSphereScaleGroupFast(float3 point, float3 origin,
                                                  constant SpaceWarpOp* ops,
                                                  int start, int passes,
                                                  bool addOriginFeedback) {
    SpaceWarpOp boxOp = bakedWarpOp(ops, start);
    SpaceWarpOp sphereOp = bakedWarpOp(ops, start + 1);
    SpaceWarpOp scaleOp = bakedWarpOp(ops, start + 2);
    for (int pass = 0; pass < passes; ++pass) {
        point = warpBoxFold(point, boxOp);
        point = warpSphereFold(point, sphereOp);
        point = warpScale(point, scaleOp);
        if (addOriginFeedback) point += origin;
    }
    return point;
}

FORCE_INLINE SpaceTransform transformBoxSphereScaleGroupFast(
    float3 point, float deScale, float3 origin, float originDE,
    constant SpaceWarpOp* ops, int start, int passes,
    bool addOriginFeedback, float foldBend = 0.0f, float freeReach = 3.4e38f
) {
    SpaceTransform r;
    r.point = point;
    r.deScale = deScale;
    r.foldBend = foldBend;
    r.freeReach = freeReach;
    SpaceWarpOp boxOp = bakedWarpOp(ops, start);
    SpaceWarpOp sphereOp = bakedWarpOp(ops, start + 1);
    SpaceWarpOp scaleOp = bakedWarpOp(ops, start + 2);
    float scaleStretch = warpScaleDEScale(point, scaleOp);
    for (int pass = 0; pass < passes; ++pass) {
        r.point = warpBoxFold(r.point, boxOp);
        r = transformRadialWarpOp(r, sphereOp, 4);
        r.deScale *= scaleStretch;
        r.point = warpScale(r.point, scaleOp);
        if (addOriginFeedback) {
            r.point += origin;
            r.deScale += originDE;
        }
    }
    return r;
}

// ── Composable domain-transform STACK ───────────────────────────────────────
// Apply the user-ordered stack to the sample point before the fractal DE.
//
// `spaceWarpStackTransform` is the HOT entry: it sweeps the op chain ONCE, carrying
// the point and its accumulated DE divisor together (forward-mode dual). The march
// path uses only this. `spaceWarpStackApply` / `spaceWarpStackDEScale` are the
// point-only / divisor-only forms the normal probes still need.
//
// ── Walking the stack one entry at a time ───────────────────────────────────
// An entry is a lone op or a whole group. Each walker below has a `...Entry`
// function that runs the entry starting at op `i` and returns the index of the
// next one, and two ways to walk:
//
//   * the dynamic loop, `for (i = 0; i < n; ) i = entry(i)`;
//   * a `...Baked` function that names every possible start index, 0 to 7, as
//     a literal, used when the pipeline bakes the stack's structure.
//
// A pipeline that bakes the stack's words as literals needs every op index to
// be a compile-time constant: only then does bakedWarpOp's switch fold to the
// op's literals, the type switch to its one live case, and each group loop to
// a fixed count. The dynamic loop's stride is read from the table, so the
// compiler cannot count its trips and does not unroll it; only the first
// entry, at the known index 0, is specialised. A Menger group followed by any
// second entry measured 9x slower than the group alone (15.5 ms against
// 1.77 ms at 1080p, same picture, same march steps), and 1.77 ms with the
// literal indices.
//
// The `...Baked` functions are NOT inlined, on purpose. Their eight copies of
// the entry are dead weight until a pipeline is specialised, and inlined into
// every distance evaluation they took the offline shader compile from 17 s to
// 336 s. As functions they exist once. They read everything they fold on from
// function constants, not from their arguments, so they specialise all the
// same. Unbaked pipelines never call them, nor do stacks of one entry
// (warpStackUsesBakedWalk).
FORCE_INLINE bool warpStackStructureBaked() {
    // Op 0's group word and the op count: the words that shape the walk.
    return is_function_constant_defined(FC_UNIFORM_WORD_251)
        && is_function_constant_defined(FC_UNIFORM_WORD_308);
}
// The op count as the baked walkers see it: the literal, whatever was passed.
FORCE_INLINE int warpStackBakedCount(int count) {
    return min(bakedWarpCount(count), kMaxSpaceWarpOps);
}
// Whether the baked walk is worth its call: true when the structure is baked
// and the stack goes on past its first entry. A stack of one entry is already
// specialised by the dynamic loop, inline, and the call measured 0.6 ms a
// frame slower there (1.77 ms to 2.37 ms). Every term is a literal once the
// structure is baked, so this folds to a constant.
FORCE_INLINE bool warpStackUsesBakedWalk(constant SpaceWarpOp* ops, int count) {
    if (!warpStackStructureBaked()) return false;
    SpaceWarpOp first = bakedWarpOp(ops, 0);
    int groupLength = first.groupControl & kSpaceWarpGroupLengthMask;
    int iterations = (first.groupControl >> kSpaceWarpGroupIterationShift) & kSpaceWarpGroupIterationMask;
    int firstEntryLength = (WARP_HAS_GROUPS && groupLength > 0 && iterations > 0) ? groupLength : warpOpSlots(first);
    return firstEntryLength < warpStackBakedCount(count);
}
static_assert(kMaxSpaceWarpOps == 8, "WARP_STACK_WALK_BAKED lists one step per op slot");
#define WARP_STACK_WALK_STEP(k, n, ENTRY) if (next == (k) && (k) < (n)) next = ENTRY(k);
#define WARP_STACK_WALK_BAKED(n, ENTRY)                                        \
    {                                                                          \
        int next = 0;                                                          \
        WARP_STACK_WALK_STEP(0, n, ENTRY) WARP_STACK_WALK_STEP(1, n, ENTRY)    \
        WARP_STACK_WALK_STEP(2, n, ENTRY) WARP_STACK_WALK_STEP(3, n, ENTRY)    \
        WARP_STACK_WALK_STEP(4, n, ENTRY) WARP_STACK_WALK_STEP(5, n, ENTRY)    \
        WARP_STACK_WALK_STEP(6, n, ENTRY) WARP_STACK_WALK_STEP(7, n, ENTRY)    \
    }

FORCE_INLINE int spaceWarpStackApplyEntry(const int i, const int n, float3 stackOrigin,
                                          constant SpaceWarpOp* ops, thread float3& p) {
    SpaceWarpOp first = bakedWarpOp(ops, i);
    int groupLength = first.groupControl & kSpaceWarpGroupLengthMask;
    int iterations = min(
        (first.groupControl >> kSpaceWarpGroupIterationShift) & kSpaceWarpGroupIterationMask,
        kMaxSpaceWarpGroupIterations);
    bool addOriginFeedback =
        (first.groupControl & kSpaceWarpGroupMandelboxFeedback) != 0;
    if (WARP_HAS_GROUPS && groupLength > 0 && iterations > 0) {
        groupLength = min(groupLength, n - i);
        float3 groupOrigin = p;
        if (isBoxSphereScaleGroup(ops, i, groupLength)) {
            p = applyBoxSphereScaleGroupFast(
                p, groupOrigin, ops, i, iterations,
                addOriginFeedback);
        } else {
            for (int iteration = 0; iteration < iterations; ++iteration) {
                for (int j = 0; j < groupLength; ++j) {
                    SpaceWarpOp op = bakedWarpOp(ops, i + j);
                    p = applyWarpOp(p, groupOrigin, op, warpOpTail(ops, i + j, i + groupLength, op));
                }
                if (addOriginFeedback) p += groupOrigin;
            }
        }
        return i + groupLength;
    }
    p = applyWarpOp(p, stackOrigin, first, warpOpTail(ops, i, n, first));
    return i + warpOpSlots(first);
}
__attribute__((noinline))
float3 spaceWarpStackApplyBaked(float3 p, constant SpaceWarpOp* ops, int count) {
    float3 stackOrigin = p;
    int n = warpStackBakedCount(count);
#define WARP_STACK_ENTRY(k) spaceWarpStackApplyEntry(k, n, stackOrigin, ops, p)
    WARP_STACK_WALK_BAKED(n, WARP_STACK_ENTRY)
#undef WARP_STACK_ENTRY
    return p;
}
FORCE_INLINE float3 spaceWarpStackApply(float3 p, FractalParams params) {
    if (warpStackUsesBakedWalk(params.spaceWarpOps, params.spaceWarpCount))
        return spaceWarpStackApplyBaked(p, params.spaceWarpOps, params.spaceWarpCount);
    float3 stackOrigin = p;
    int n = min(params.spaceWarpCount, kMaxSpaceWarpOps);
    for (int i = 0; i < n; )
        i = spaceWarpStackApplyEntry(i, n, stackOrigin, params.spaceWarpOps, p);
    return p;
}
FORCE_INLINE int spaceWarpStackDEScaleEntry(const int i, const int n, float3 stackOrigin,
                                            constant SpaceWarpOp* ops, thread float3& pt,
                                            thread float& scale) {
    SpaceWarpOp first = bakedWarpOp(ops, i);
    int groupLength = first.groupControl & kSpaceWarpGroupLengthMask;
    int iterations = min(
        (first.groupControl >> kSpaceWarpGroupIterationShift) & kSpaceWarpGroupIterationMask,
        kMaxSpaceWarpGroupIterations);
    bool addOriginFeedback =
        (first.groupControl & kSpaceWarpGroupMandelboxFeedback) != 0;
    if (WARP_HAS_GROUPS && groupLength > 0 && iterations > 0) {
        groupLength = min(groupLength, n - i);
        float3 groupOrigin = pt;
        float groupOriginScale = scale;
        if (isBoxSphereScaleGroup(ops, i, groupLength)) {
            SpaceTransform fast = transformBoxSphereScaleGroupFast(
                pt, scale, groupOrigin, groupOriginScale,
                ops, i, iterations, addOriginFeedback);
            pt = fast.point;
            scale = fast.deScale;
        } else {
            for (int iteration = 0; iteration < iterations; ++iteration) {
                for (int j = 0; j < groupLength; ++j) {
                    SpaceWarpOp op = bakedWarpOp(ops, i + j);
                    SpaceTransform sample = { pt, scale };
                    sample = transformWarpOp(sample, groupOrigin, groupOriginScale, op,
                                             warpOpTail(ops, i + j, i + groupLength, op));
                    pt = sample.point;
                    scale = sample.deScale;
                }
                if (addOriginFeedback) {
                    pt += groupOrigin;
                    scale += groupOriginScale;
                }
            }
        }
        return i + groupLength;
    }
    SpaceTransform sample = { pt, scale };
    sample = transformWarpOp(sample, stackOrigin, 1.0f, first, warpOpTail(ops, i, n, first));
    pt = sample.point;
    scale = sample.deScale;
    return i + warpOpSlots(first);
}
__attribute__((noinline))
float spaceWarpStackDEScaleBaked(float3 p, constant SpaceWarpOp* ops, int count) {
    float scale = 1.0f;
    float3 stackOrigin = p;
    float3 pt = p;
    int n = warpStackBakedCount(count);
#define WARP_STACK_ENTRY(k) spaceWarpStackDEScaleEntry(k, n, stackOrigin, ops, pt, scale)
    WARP_STACK_WALK_BAKED(n, WARP_STACK_ENTRY)
#undef WARP_STACK_ENTRY
    return scale;
}
FORCE_INLINE float spaceWarpStackDEScale(float3 p, FractalParams params) {
    if (warpStackUsesBakedWalk(params.spaceWarpOps, params.spaceWarpCount))
        return spaceWarpStackDEScaleBaked(p, params.spaceWarpOps, params.spaceWarpCount);
    float scale = 1.0f;
    float3 stackOrigin = p;
    float3 pt = p;
    int n = min(params.spaceWarpCount, kMaxSpaceWarpOps);
    for (int i = 0; i < n; )
        i = spaceWarpStackDEScaleEntry(i, n, stackOrigin, params.spaceWarpOps, pt, scale);
    return scale;
}
// Fused sweep: ONE walk of the op chain producing the warped point AND the DE
// divisor in lockstep — replaces a separate DEScale-walk + point-walk (which ran
// applyWarpOp over the whole chain twice per DE evaluation).
FORCE_INLINE int spaceWarpStackTransformEntry(const int i, const int n, float3 stackOrigin,
                                              constant SpaceWarpOp* ops, thread SpaceTransform& r) {
    SpaceWarpOp first = bakedWarpOp(ops, i);
    int groupLength = first.groupControl & kSpaceWarpGroupLengthMask;
    int iterations = min(
        (first.groupControl >> kSpaceWarpGroupIterationShift) & kSpaceWarpGroupIterationMask,
        kMaxSpaceWarpGroupIterations);
    bool addOriginFeedback =
        (first.groupControl & kSpaceWarpGroupMandelboxFeedback) != 0;
    if (WARP_HAS_GROUPS && groupLength > 0 && iterations > 0) {
        groupLength = min(groupLength, n - i);
        float3 groupOrigin = r.point;
        float groupOriginScale = r.deScale;
        if (isBoxSphereScaleGroup(ops, i, groupLength)) {
            const SpaceTransform before = r;
            r = transformBoxSphereScaleGroupFast(
                r.point, r.deScale, groupOrigin, groupOriginScale,
                ops, i, iterations, addOriginFeedback, before.foldBend, before.freeReach);
            if (addOriginFeedback) keepFeedbackEstimate(r, before.foldBend, before.freeReach);
            r.curve = before.curve;
            r.cut = before.cut;
            r.cutSide = before.cutSide;
            r.probe = before.probe;
        } else {
            for (int iteration = 0; iteration < iterations; ++iteration) {
                for (int j = 0; j < groupLength; ++j) {
                    SpaceWarpOp op = bakedWarpOp(ops, i + j);
                    const float foldBend = r.foldBend, freeReach = r.freeReach;
                    r = transformWarpOp(r, groupOrigin, groupOriginScale, op,
                                        warpOpTail(ops, i + j, i + groupLength, op));
                    if (WARP_HAS_FOLD_BEND && addOriginFeedback
                        && (warpOpType(op) == 4 || warpOpType(op) == 8)) keepFeedbackEstimate(r, foldBend, freeReach);
                }
                if (addOriginFeedback) {
                    r.point += groupOrigin;
                    r.deScale += groupOriginScale;
                }
            }
        }
        return i + groupLength;
    }
    r = transformWarpOp(r, stackOrigin, 1.0f, first, warpOpTail(ops, i, n, first));
    return i + warpOpSlots(first);
}
__attribute__((noinline))
SpaceTransform spaceWarpStackTransformBaked(float3 p, constant SpaceWarpOp* ops, int count, int probe) {
    SpaceTransform r;
    r.point = p;
    r.deScale = 1.0f;
    r.probe = probe;
    float3 stackOrigin = p;
    int n = warpStackBakedCount(count);
#define WARP_STACK_ENTRY(k) spaceWarpStackTransformEntry(k, n, stackOrigin, ops, r)
    WARP_STACK_WALK_BAKED(n, WARP_STACK_ENTRY)
#undef WARP_STACK_ENTRY
    return r;
}
FORCE_INLINE SpaceTransform spaceWarpStackTransform(float3 p, FractalParams params, int probe = 0) {
    if (warpStackUsesBakedWalk(params.spaceWarpOps, params.spaceWarpCount))
        return spaceWarpStackTransformBaked(p, params.spaceWarpOps, params.spaceWarpCount, probe);
    SpaceTransform r;
    r.point = p;
    r.deScale = 1.0f;
    r.probe = probe;
    float3 stackOrigin = p;
    int n = min(params.spaceWarpCount, kMaxSpaceWarpOps);
    for (int i = 0; i < n; )
        i = spaceWarpStackTransformEntry(i, n, stackOrigin, params.spaceWarpOps, r);
    return r;
}

// A loaded .threshfx warp overrides the whole built-in path via
// THRESHOLD_CUSTOM_SPACE_WARP, exactly as before.
FORCE_INLINE float3 applySpaceWarp(float3 p, FractalParams params) {
    if (!FC_HAS_SPACEWARP_ON) { return p; }   // no-transform variant: seam compiled out
#ifdef THRESHOLD_CUSTOM_SPACE_WARP
    float strength = params.spaceWarpStrength;
    if (strength <= 0.0f) { return p; }
    return customSpaceWarp(p, strength, params.spaceWarpParam1, params.spaceWarpParam2, params.spaceWarpParam3);
#else
    return spaceWarpStackApply(p, params);
#endif
}
FORCE_INLINE float applySpaceWarpDEScale(float3 p, FractalParams params) {
    if (!FC_HAS_SPACEWARP_ON) { return 1.0f; }   // no-transform variant: DE divisor is a compile-time 1
#ifdef THRESHOLD_CUSTOM_SPACE_WARP
    return customSpaceWarpDEScale(p, params.spaceWarpStrength, params.spaceWarpParam1, params.spaceWarpParam2, params.spaceWarpParam3);
#else
    return spaceWarpStackDEScale(p, params);
#endif
}
// Fused point + DE-divisor for the hot march path. The built-in stack does it in a
// single sweep. Custom sources may opt into a combined hook; old files retain
// their two-function ABI without requiring metadata or source rewriting.
FORCE_INLINE SpaceTransform applySpaceWarpTransform(float3 p, FractalParams params, int probe = 0) {
    if (!FC_HAS_SPACEWARP_ON) {   // no-transform variant: identity point, unit divisor
        SpaceTransform r; r.point = p; r.deScale = 1.0f; return r;
    }
#ifdef THRESHOLD_CUSTOM_SPACE_WARP
    SpaceTransform r;
    r.point = p;
    r.deScale = 1.0f;
    float strength = params.spaceWarpStrength;
    if (strength <= 0.0f) { return r; }
#ifdef THRESHOLD_CUSTOM_SPACE_WARP_COMBINED
    r.point = customSpaceWarpCombined(p, strength, params.spaceWarpParam1,
                                     params.spaceWarpParam2, params.spaceWarpParam3,
                                     r.deScale);
#else
    r.deScale = customSpaceWarpDEScale(p, strength, params.spaceWarpParam1, params.spaceWarpParam2, params.spaceWarpParam3);
    r.point   = customSpaceWarp(p, strength, params.spaceWarpParam1, params.spaceWarpParam2, params.spaceWarpParam3);
#endif
    return r;
#else
    return spaceWarpStackTransform(p, params, probe);
#endif
}

FORCE_INLINE float safetyBubbleCubeDistance(float3 p, float bubbleRadius) {
    float3 d = abs(p) - float3(bubbleRadius);
    return length(max(d, 0.0)) + min(max(d.x, max(d.y, d.z)), 0.0);
}

FORCE_INLINE float safetyBubbleTetrahedralDistance(float3 p, float bubbleRadius) {
    constexpr float invSqrt3 = 0.5773502691896258f;
    // Keep axis extent aligned with bubbleRadius, matching sphere/cube behavior.
    float faceOffset = bubbleRadius * invSqrt3;
    float d1 = dot(p, float3( invSqrt3,  invSqrt3,  invSqrt3));
    float d2 = dot(p, float3( invSqrt3, -invSqrt3, -invSqrt3));
    float d3 = dot(p, float3(-invSqrt3,  invSqrt3, -invSqrt3));
    float d4 = dot(p, float3(-invSqrt3, -invSqrt3,  invSqrt3));
    return max(max(d1, d2), max(d3, d4)) - faceOffset;
}

FORCE_INLINE float safetyBubbleNegativeCubeDistance(float3 p, float bubbleRadius) {
    constexpr float exponent = 0.65f;
    float3 q = abs(p) / max(bubbleRadius, 1e-4f);
    float superDistance = pow(pow(q.x, exponent) + pow(q.y, exponent) + pow(q.z, exponent), 1.0f / exponent);
    return (superDistance - 1.0f) * bubbleRadius;
}

FORCE_INLINE float safetyBubbleOctahedronDistance(float3 p, float bubbleRadius) {
    float3 q = abs(p);
    return (q.x + q.y + q.z - bubbleRadius) * 0.5773502691896258f;
}

FORCE_INLINE float safetyBubbleIcosahedronDistance(float3 p, float bubbleRadius) {
    // The 20 face normals: (1, 1, 1) and the cyclic (0, 1, phi^2), at unit length.
    constexpr float invTriLen = 0.5773502691896258f;
    constexpr float minorN = 0.3568220897730899f;
    constexpr float majorN = 0.9341723589627157f;
    constexpr float axisScale = 0.85065080835204f;
    float3 q = abs(p);
    float d1 = dot(q, float3(1.0f, 1.0f, 1.0f) * invTriLen);
    float d2 = dot(q, float3(0.0f, minorN, majorN));
    float d3 = dot(q, float3(minorN, majorN, 0.0f));
    float d4 = dot(q, float3(majorN, 0.0f, minorN));
    return max(max(d1, d2), max(d3, d4)) - bubbleRadius * axisScale;
}

FORCE_INLINE float safetyBubbleDodecahedronDistance(float3 p, float bubbleRadius) {
    constexpr float phi = 1.618033988749895f;
    constexpr float invPhiLen = 0.5257311121191336f;
    constexpr float axisScale = 0.85065080835204f;
    float3 q = abs(p);
    // Dodecahedron: 12 planes from icosahedral normal families.
    float d1 = dot(q, float3(phi, 1.0f, 0.0f) * invPhiLen);
    float d2 = dot(q, float3(1.0f, 0.0f, phi) * invPhiLen);
    float d3 = dot(q, float3(0.0f, phi, 1.0f) * invPhiLen);
    return max(d1, max(d2, d3)) - bubbleRadius * axisScale;
}

// === SAFETY BUBBLE DISTANCE FUNCTION ===
// Uses the legacy sphere/cube morph for values in 0...1 and discrete solids above that.
// The bubble stays axis-aligned and only translates with the viewer position.
FORCE_INLINE float safetyBubbleDistance(float3 pos, float3 bubbleCenter, float bubbleRadius, float bubbleShape) {
    float3 p = pos - bubbleCenter;

    // Sphere distance (signed, negative inside)
    float sphereDist = length(p) - bubbleRadius;

    // Axis-aligned cube distance (Chebyshev distance - max of absolute components)
    // No rotation - cube stays aligned with world axes for stable visual reference
    float cubeDist = safetyBubbleCubeDistance(p, bubbleRadius);

    if (bubbleShape <= 1.0f) {
        return mix(sphereDist, cubeDist, clamp(bubbleShape, 0.0f, 1.0f));
    }

    int discreteShape = int(clamp(bubbleShape + 0.5f, 2.0f, 6.0f));
    switch (discreteShape) {
        case 2:
            return safetyBubbleTetrahedralDistance(p, bubbleRadius);
        case 3:
            return safetyBubbleNegativeCubeDistance(p, bubbleRadius);
        case 4:
            return safetyBubbleOctahedronDistance(p, bubbleRadius);
        case 5:
            return safetyBubbleIcosahedronDistance(p, bubbleRadius);
        case 6:
            return safetyBubbleDodecahedronDistance(p, bubbleRadius);
        default:
            return cubeDist;
    }
}

// The Bounding ray-skip / tile cull uses a cheap enclosing SPHERE. For any
// non-sphere Bounding shape (the sphere→cube morph, or a platonic solid) the
// shape circumscribes a LARGER sphere than its `radius` param — a cube's corners
// reach radius·√3 — so a same-radius cull sphere clips inside the shape and masks
// it, making every shape read as a sphere. Inflate the cull sphere to safely
// enclose every supported shape (√3 ≈ 1.73 is the worst case; 1.8 adds margin);
// the shape SDF (boundFade) then defines the actual silhouette. Pure sphere
// (shapeType 0) is left exact so its tight cull still culls maximum background.
FORCE_INLINE float boundingCullSphereRadius(float radius, float shapeType) {
    return (shapeType <= 0.001f) ? radius : radius * 1.8f;
}

// === BOUNDING SHAPE MARCH INTERVAL ===
// The cull sphere above only skips background. On its own it leaves the march
// starting OUTSIDE a non-sphere shape, so the first surface a ray meets is
// usually outside the shape too and the hit is discarded: the fractal behind
// it, inside the shape, never shows and the shape reads as holes instead of a
// clean cut. Every flat-faced shape is an intersection of half-spaces, so the
// ray's interval inside it is exact: start the march at entry, stop at exit.
// Planes mirror safetyBubbleDistance() — keep the two in sync.

// Clips [t0, t1] to the half-space dot(n, p) <= h. False: ray stays outside.
FORCE_INLINE bool boundingPlaneClip(float3 o, float3 d, float3 n, float h,
                                    thread float& t0, thread float& t1) {
    float denom = dot(n, d);
    float dist = dot(n, o) - h;
    if (abs(denom) < 1e-9f) return dist <= 0.0f;
    float tHit = -dist / denom;
    if (denom < 0.0f) t0 = max(t0, tHit); else t1 = min(t1, tHit);
    return true;
}

// dot(n, abs(p)) <= h for n >= 0 is the half-space under every sign flip of n.
FORCE_INLINE bool boundingMirroredPlaneClip(float3 o, float3 d, float3 n, float h,
                                            thread float& t0, thread float& t1) {
    for (int i = 0; i < 8; ++i) {
        float3 s = float3((i & 1) ? -1.0f : 1.0f, (i & 2) ? -1.0f : 1.0f, (i & 4) ? -1.0f : 1.0f);
        if (!boundingPlaneClip(o, d, n * s, h, t0, t1)) return false;
    }
    return true;
}

// Clamps a model-space march interval to the Bounding Shape. Returns false when
// the ray never crosses it. The sphere (exact cull sphere already), the legacy
// fractional sphere/cube morph and the non-convex negative cube are left to the
// cull sphere and return true untouched.
FORCE_INLINE bool clampMarchToBoundingShape(float3 rO, float3 rD, float3 center,
                                            float radius, float shapeType,
                                            thread float& startT, thread float& endT) {
    if (radius <= 0.0f || shapeType < 0.999f) return true;
    int shape = shapeType <= 1.0f ? 1 : int(clamp(shapeType + 0.5f, 2.0f, 6.0f));
    if (shape == 3) return true;

    constexpr float invSqrt3 = 0.5773502691896258f;
    constexpr float phi = 1.618033988749895f;
    constexpr float invPhiLen = 0.5257311121191336f;
    constexpr float axisScale = 0.85065080835204f;
    // Icosahedron face normal (0, 1, phi^2), at unit length.
    constexpr float icoMinor = 0.3568220897730899f;
    constexpr float icoMajor = 0.9341723589627157f;
    float3 o = rO - center;
    float t0 = 0.0f, t1 = 1e8f;
    bool inside = true;
    switch (shape) {
        case 1:
            inside = boundingMirroredPlaneClip(o, rD, float3(1.0f, 0.0f, 0.0f), radius, t0, t1)
                  && boundingMirroredPlaneClip(o, rD, float3(0.0f, 1.0f, 0.0f), radius, t0, t1)
                  && boundingMirroredPlaneClip(o, rD, float3(0.0f, 0.0f, 1.0f), radius, t0, t1);
            break;
        case 2:
            inside = boundingPlaneClip(o, rD, float3( invSqrt3,  invSqrt3,  invSqrt3), radius * invSqrt3, t0, t1)
                  && boundingPlaneClip(o, rD, float3( invSqrt3, -invSqrt3, -invSqrt3), radius * invSqrt3, t0, t1)
                  && boundingPlaneClip(o, rD, float3(-invSqrt3,  invSqrt3, -invSqrt3), radius * invSqrt3, t0, t1)
                  && boundingPlaneClip(o, rD, float3(-invSqrt3, -invSqrt3,  invSqrt3), radius * invSqrt3, t0, t1);
            break;
        case 4:
            inside = boundingMirroredPlaneClip(o, rD, float3(invSqrt3), radius * invSqrt3, t0, t1);
            break;
        case 5:
            inside = boundingMirroredPlaneClip(o, rD, float3(invSqrt3), radius * axisScale, t0, t1)
                  && boundingMirroredPlaneClip(o, rD, float3(0.0f, icoMinor, icoMajor), radius * axisScale, t0, t1)
                  && boundingMirroredPlaneClip(o, rD, float3(icoMinor, icoMajor, 0.0f), radius * axisScale, t0, t1)
                  && boundingMirroredPlaneClip(o, rD, float3(icoMajor, 0.0f, icoMinor), radius * axisScale, t0, t1);
            break;
        default:
            inside = boundingMirroredPlaneClip(o, rD, float3(phi, 1.0f, 0.0f) * invPhiLen, radius * axisScale, t0, t1)
                  && boundingMirroredPlaneClip(o, rD, float3(1.0f, 0.0f, phi) * invPhiLen, radius * axisScale, t0, t1)
                  && boundingMirroredPlaneClip(o, rD, float3(0.0f, phi, 1.0f) * invPhiLen, radius * axisScale, t0, t1);
            break;
    }
    if (!inside || t1 <= t0) return false;
    startT = max(startT, t0);
    endT = min(endT, t1);
    return endT > startT;
}

// === SCENE-LEVEL SDF UNION ===
FORCE_INLINE float scenePrimitiveLocalDistance(
    float3 p,
    int kind,
    float3 dimensions
) {
    float primary = max(dimensions.x, 0.001f);
    float secondary = max(dimensions.y, 0.001f);
    if (kind == 0) return length(p) - primary;
    if (kind == 1) {
        float3 q = abs(p) - max(dimensions, float3(0.001f));
        return length(max(q, 0.0f)) + min(max(q.x, max(q.y, q.z)), 0.0f);
    }
    if (kind == 2) {
        return length(float2(length(p.xz) - primary, p.y)) - secondary;
    }
    if (kind == 3) {
        return (abs(p.x) + abs(p.y) + abs(p.z) - primary) * 0.57735026919f;
    }
    if (kind == 4) {
        p.y -= clamp(p.y, -primary, primary);
        return length(p) - secondary;
    }
    if (kind == 5) {
        float2 q = abs(float2(length(p.xz), p.y)) - float2(secondary, primary);
        return min(max(q.x, q.y), 0.0f) + length(max(q, 0.0f));
    }
    if (kind == 6) {
        float2 q = float2(length(p.xz), p.y);
        float2 k1 = float2(0.0f, primary);
        float2 k2 = float2(-secondary, 2.0f * primary);
        float2 ca = float2(q.x - min(q.x, q.y < 0.0f ? secondary : 0.0f),
                           abs(q.y) - primary);
        float2 cb = q - k1
                  + k2 * clamp(dot(k1 - q, k2) / dot(k2, k2), 0.0f, 1.0f);
        float signValue = (cb.x < 0.0f && ca.y < 0.0f) ? -1.0f : 1.0f;
        return signValue * sqrt(min(dot(ca, ca), dot(cb, cb)));
    }
    if (kind == 7) {
        float3 q = abs(p);
        float side = max(q.x * 0.86602540378f + q.z * 0.5f, q.z) - secondary;
        return max(q.y - primary, side);
    }
    if (kind == 8) return DE_ConstructionPyramid_Dist(p, primary, secondary);
    if (kind == 9) return DE_ConstructionTetrahedron_Dist(p, primary);
    if (kind == 10) return DE_ConstructionIcosahedron_Dist(p, primary);
    if (kind == 11) return DE_ConstructionDodecahedron_Dist(p, primary);
    return kRayMissThreshold;
}

FORCE_INLINE float scenePrimitivesDistance(float3 pos, FractalParams params) {
    constant SceneFieldParams* fields = params.sceneFields;
    if (fields == nullptr || bakedPrimitiveCount(fields->scenePrimitiveCount) <= 0) {
        return kRayMissThreshold;
    }
    float distance = kRayMissThreshold;
    int count = min(bakedPrimitiveCount(fields->scenePrimitiveCount), kMaxScenePrimitives);
    for (int index = 0; index < count; ++index) {
        ScenePrimitiveGPU object = bakedScenePrimitive(fields->scenePrimitives, index);
        float scale = max(object.positionScale.w, 0.01f);
        float3 local = (pos - object.positionScale.xyz) / scale;
        int kind = int(round(object.dimensionsKind.w));
        float objectDistance = scenePrimitiveLocalDistance(
            local,
            kind,
            object.dimensionsKind.xyz
        ) * scale;
        distance = min(distance, objectDistance);
    }
    return distance;
}

FORCE_INLINE float applyScenePrimitives(float d, float3 pos, FractalParams params) {
    return min(d, scenePrimitivesDistance(pos, params));
}

// === PRIMITIVE REPEAT ===
// Smaller copies of a primitive on a polytope's corners, edges or faces, then
// smaller copies on those. Reflecting a point into the first chamber of a
// level's mirrors brings the nearest site to `centre`, so a level costs one
// fold and one primitive whatever the number of copies. Each level has its own
// polytope, placement, shape and way of combining with the levels before it.
//
// Safe to march (Context/GENERATION_CORE_DERIVATIONS.md, section 3): the fold
// never stretches a distance, `(p - centre) / size` followed by `* scale`
// cancels, and min, max and the polynomial blend keep a 1-Lipschitz field
// 1-Lipschitz. Section 4 says when the result is also the true distance.
constant int kPrimitiveRepeatOutlineLevel = -1;
// A level's own color reaches the Iterations mapping as a count out of this.
constant int kPrimitiveRepeatColourSteps = 65536;

struct PrimitiveRepeatSample {
    float distance;
    float3 point;  // position in the owning copy's own space
    int level;     // walked level that owns the surface: 0 = parent, kPrimitiveRepeatOutlineLevel = the polytope outline
    int levels;    // walked levels, parent included
    float colour;  // the owning level's place on the gradient, negative = by level
};

FORCE_INLINE bool primitiveRepeatActive(int type, FractalParams params) {
#ifdef THRESHOLD_SELECTED_FORMULA
    // A library built for one custom formula has no construction primitive
    // (see FractalDE_Dispatch), so it does not carry the level walk either.
    return false;
#else
    return type == FractalTypeConstructionPrimitive && params.sceneFields != nullptr
        && bakedPrimitiveRepeatCount(params.sceneFields->primitiveRepeatCount) > 0;
#endif
}

// The one point of the first chamber that mirrors bring `p` to. Each branch is
// a chain of the level's own mirrors that ends in the chamber, and only one
// point of it can be reached (derivations, section 2.1).
FORCE_INLINE float3 primitiveRepeatFold(float3 p, PrimitiveRepeatLevelGPU r, int traits = 0) {
    const int shared = traits / kRepeatSharedFold;
    const int fold = shared != 0 ? shared : int(r.mirror1.w);
    if ((fold & (kRepeatFoldSort | kRepeatFoldSortSigned)) != 0) {
        const float3 a = abs(p);
        const float low = min(a.x, a.y), high = max(a.x, a.y);
        const float least = min(low, a.z);
        const bool isTurned = (fold & kRepeatFoldSortSigned) != 0
            && ((p.x < 0.0f) != (p.y < 0.0f)) != (p.z < 0.0f);
        return float3(max(high, a.z), max(low, min(high, a.z)), isTurned ? -least : least);
    }
    const float3 slanted = (fold & kRepeatFoldByFirst) != 0 ? r.mirror0.xyz : r.mirror1.xyz;
    const bool dropsX = (fold & kRepeatFoldDropsX) != 0;
    p = float3(dropsX ? abs(p.x) : p.x, abs(p.yz));
    for (int i = fold / kRepeatFoldRound; i > 0; --i) {
        p -= 2.0f * min(dot(p, slanted), 0.0f) * slanted;
        p = float3(dropsX ? abs(p.x) : p.x, abs(p.yz));
    }
    return p;
}

// A polytope corner and the middle of an edge that ends there, both in the
// first chamber, for corners at distance 1.
FORCE_INLINE void primitiveRepeatHalfEdge(PrimitiveRepeatLevelGPU r, thread float3& corner, thread float3& middle) {
    corner = normalize(cross(r.mirror1.xyz, r.mirror2.xyz));
    corner *= sign(dot(corner, r.mirror0.xyz));
    middle = normalize(cross(r.mirror2.xyz, r.mirror0.xyz));
    middle *= dot(middle, corner);
}

// Every edge folds onto that half edge, so the whole wireframe is one segment.
// `q` is folded; the result is the distance to the edges' centre lines.
FORCE_INLINE float primitiveRepeatEdgeDistance(float3 q, float3 corner, float3 middle, float radius) {
    float3 edge = middle - corner;
    float3 along = q - corner * radius;
    float t = saturate(dot(along, edge) / (dot(edge, edge) * radius));
    return length(along - edge * (t * radius));
}

// The wireframe and one ball for every site. `r` is the first level: the guide
// shows the polytope the first copies sit on.
FORCE_INLINE float primitiveRepeatOutlineDistance(float3 p, PrimitiveRepeatLevelGPU r, float radius) {
    float3 corner, middle;
    primitiveRepeatHalfEdge(r, corner, middle);
    float3 q = primitiveRepeatFold(p, r);
    float line = primitiveRepeatEdgeDistance(q, corner, middle, radius) - 0.002f * radius;
    return min(line, length(q - r.centre.xyz) - 0.015f * radius);
}

// One level: fold, move into the copy, measure its shape and combine. Returns
// false when no level from this one on can change the result.
FORCE_INLINE bool primitiveRepeatLevel(thread PrimitiveRepeatSample& best, thread float3& q, thread float& scale,
                                       PrimitiveRepeatLevelGPU r, int level, float levels,
                                       FormulaParams fp, int iterations, int shape, int traits) {
    // Everything still to come lies inside a ball of radius `reach` about
    // this frame's origin, and a shape measures at least `farField` of the
    // way to that ball. Past the value held and the widest blend, adding or
    // subtracting those levels returns the value held, so the walk can stop.
    // An intersection changes the result from any distance: `farField` is 0.
    // It is 0 as well where looking for the stop costs more than it saves.
    const float farField = r.extra.w;
    if (farField > 0.0f
        && (length(q) - r.step0.w) * scale * farField >= abs(best.distance) + r.extra.z * scale) {
        return false;
    }
    const int flags = int(r.mirror2.w);
    const bool nested = (traits & kRepeatNoNested) == 0 && (flags & kRepeatLevelNested) != 0;
    const float outerScale = scale;
    const float3 folded = primitiveRepeatFold(q, r, traits);
    const float3 copyPoint = float3x3(r.step0.xyz, r.step1.xyz, r.step2.xyz) * (folded - r.centre.xyz);
    const float copyScale = scale * r.mirror0.w;
    // Later levels grow on this one, except on nested solids: those all stay
    // around the parent's centre.
    if (!nested) {
        q = copyPoint;
        scale = copyScale;
    }

    // The newest level grows in while Levels is between whole numbers.
    const float grown = saturate(levels - float(level) + 1.0f);
    // A hidden level is folded like any other and left out of the result.
    if ((flags & kRepeatLevelDrawn) == 0 || grown <= 0.0f) return true;

    // A level with a shape of its own names it; the rest draw the scene's.
    const bool own = shape == 0 && r.step1.w >= 0.0f;
    float3 local = copyPoint / grown;
    if (hasRot1Precomputed(fp)) local = fp.rotMatrix1 * local;
    float d = DE_ConstructionPrimitive_Shape(local, own ? r.step1.w : fp.params[0],
                                             own ? r.extra.x : fp.params[1],
                                             own ? r.extra.y : fp.params[2]) * grown * copyScale;
    if (nested) {
        // The site is the corner radius times the cosine of its angle from
        // the corner away from the centre, which gives the radius back.
        float3 corner, middle;
        primitiveRepeatHalfEdge(r, corner, middle);
        const float radius = dot(r.centre.xyz, r.centre.xyz) / dot(r.centre.xyz, corner);
        d = min(d, (primitiveRepeatEdgeDistance(folded, corner, middle, radius)
                    - kRepeatEdgeThickness * radius * grown) * outerScale);
    }

    // Subtracting is uniting with the complement of what is held, and
    // intersecting is uniting two complements, so one blended union serves
    // all three: max(a, -d) = -min(-a, d) and max(a, d) = -min(-a, -d).
    const bool onlyAdds = (traits & kRepeatOnlyAdds) != 0;
    const bool add = onlyAdds || (flags & (kRepeatLevelSubtract | kRepeatLevelIntersect)) == 0;
    const float held = add ? best.distance : -best.distance;
    const float term = !onlyAdds && (flags & kRepeatLevelIntersect) != 0 ? -d : d;
    const float width = (traits & kRepeatNoBlend) != 0 ? 0.0f : r.centre.w * copyScale;
    float blended = min(held, term);
    if (width > 0.0f) {
        float h = max(width - abs(held - term), 0.0f) / width;
        blended -= h * h * width * 0.25f;
    }
    // The surface belongs to the smaller value when adding, and to the larger
    // term when subtracting or intersecting.
    if (term < held) { best.point = copyPoint; best.level = level; best.colour = r.step2.w; }
    best.distance = add ? blended : -blended;
    return true;
}

// `r` stays in constant memory: each level record is read by a literal index,
// so a pipeline that bakes the recipe folds every level to its own literals.
static_assert(kMaxRepeatLevels == 8, "primitiveRepeatDistance lists one step per level");
#define PRIMITIVE_REPEAT_STEP(k)                                                                    \
    if ((k) > last || !primitiveRepeatLevel(best, q, scale,                                         \
            bakedPrimitiveRepeatLevel(r->levels, (k) - 1), (k), levels, fp, iterations, shape, traits)) break;
FORCE_INLINE PrimitiveRepeatSample primitiveRepeatDistance(float3 p, constant PrimitiveRepeatGPU* r,
                                                           FormulaParams fp, int iterations,
                                                           float shellHalf = -1.0f, int shape = 0, int traits = 0) {
    // `shape` and `traits` repeat what the recipe says, as literals from a
    // scene's first compile on. With them the looped walk below leaves out the
    // other shapes and operators, which draws it about three times faster.
    if (shape > 0) fp.params[0] = float(shape - 1);
    const float4 header = bakedPrimitiveRepeatHeader(r->header);
    const float levels = header.x;
    const int last = min(int(ceil(levels)), kMaxRepeatLevels);

    PrimitiveRepeatSample best = { kRayMissThreshold * 4.0f, p, 0, last + 1, header.w };
    float3 q = p;
    float scale = 1.0f;
    if (header.y > 0.0f) {
        best.point = p / header.y;
        best.distance = min(best.distance, DE_ConstructionPrimitive_Dist(best.point, fp, fp.rotMatrix1, iterations) * header.y);
    }
    if (bakedPrimitiveRepeatIsWhole()) {
        // Baked recipe: one step per level, each folded to its own literals.
        do {
            PRIMITIVE_REPEAT_STEP(1) PRIMITIVE_REPEAT_STEP(2) PRIMITIVE_REPEAT_STEP(3) PRIMITIVE_REPEAT_STEP(4)
            PRIMITIVE_REPEAT_STEP(5) PRIMITIVE_REPEAT_STEP(6) PRIMITIVE_REPEAT_STEP(7) PRIMITIVE_REPEAT_STEP(8)
        } while (false);
    } else {
        // Recipe read from uniforms, as while it is being edited or driven:
        // one copy of the step in a loop. Eight copies made every scene with
        // a primitive two to ten times slower to draw until it was baked.
        for (int k = 1; k <= last; ++k) {
            if (!primitiveRepeatLevel(best, q, scale, r->levels[k - 1], k, levels, fp, iterations, shape, traits)) break;
        }
    }

    // The whole repeat is one shape with one shell. The outline is a guide and
    // keeps its own thickness.
    best.distance = applyPrimitiveShell(best.distance, shellHalf);
    if (header.z > 0.0f) {
        float outline = primitiveRepeatOutlineDistance(p, bakedPrimitiveRepeatLevel(r->levels, 0), header.z);
        if (outline < best.distance) {
            best.distance = outline;
            best.point = p;
            best.level = kPrimitiveRepeatOutlineLevel;
        }
    }
    return best;
}
#undef PRIMITIVE_REPEAT_STEP

// === SAFETY BUBBLE CSG APPLICATION ===
// Applies safety bubble as CSG subtraction with optional smooth fade.
// Hard mode:  d = max(d, -bubbleDist)  — sharp edge at bubble boundary
// Faded mode: smooth polynomial max for gradual geometry transition
//   Inner radius: geometry fully carved out (safe zone)
//   Outer radius (inner + fadeWidth): geometry fully visible
//   Between: smooth blend using polynomial smooth-max
// The safety bubble's own distance. With FC_BUBBLE_SPHERE baked the shape is
// known to be 0, where safetyBubbleDistance returns mix(sphere, cube, 0), i.e.
// exactly the sphere term. applySafetyBubble and worldFieldsMayAlterDistance
// must both use this wrapper (the normal-band predicate relies on the same
// distance). The shared safetyBubbleDistance stays unspecialized: the Bounding
// Shape calls it with its own, independent shape.
FORCE_INLINE float safetyBubbleFieldDistance(float3 pos, FractalParams params) {
    if (FC_BUBBLE_SPHERE_ON) {
        return length(pos - params.bubbleCenter) - params.bubbleRadius;
    }
    return safetyBubbleDistance(pos, params.bubbleCenter, params.bubbleRadius, params.bubbleShape);
}

FORCE_INLINE float applySafetyBubble(float d, float3 pos, FractalParams params) {
    if (FC_HAS_SCENE_PRIMITIVES_ON) d = applyScenePrimitives(d, pos, params);
    const bool bubbleEnabled = is_function_constant_defined(FC_SAFETY_BUBBLE_ENABLED)
        ? FC_SAFETY_BUBBLE_ENABLED : (params.bubbleEnabled != 0);
    if (!bubbleEnabled) return d;
    // Temporal fade: skip work when strength is near zero
    if (params.bubbleStrength < 0.001f) return d;

    float bubbleDist = safetyBubbleFieldDistance(pos, params);

    float dBubbled;
    if (params.bubbleFadeEnabled != 0 && params.bubbleFadeWidth > 0.001f) {
        // Smooth polynomial max: smax(d, -bubbleDist, k)
        // k = fadeWidth controls transition zone width
        float a = d;
        float b = -bubbleDist;
        float k = params.bubbleFadeWidth;
        float h = saturate(0.5f + 0.5f * (b - a) / k);
        dBubbled = mix(a, b, h) + k * h * (1.0f - h);
    } else {
        // Hard edge: standard CSG subtraction
        dBubbled = max(d, -bubbleDist);
    }
    // OPTIMIZATION: When strength is at full (blend slider = 100%), skip the temporal
    // blend entirely. Since bubbleStrength comes from a uniform buffer, ALL GPU threads
    // take the same branch — no divergence cost. Saves the mix in the hottest path
    // (Map is called 50-100+ times per pixel per eye at 90Hz).
    if (params.bubbleStrength >= 1.0f) return dBubbled;
    // Temporal blend: lerp between original and bubble-applied distance
    // When strength < 1, the bubble partially fades in via the configured fade strength
    return mix(d, dBubbled, params.bubbleStrength);
}

// === HAND ATTRACTION CSG APPLICATION ===
// A per-hand interaction sphere at each tracked palm, with a SIGNED strength:
//   strength > 0 (Attract) — smooth UNION of a small blob into the surface
//     (polynomial smooth-min), so geometry near the hand reaches out to meet it.
//   strength < 0 (Repel)   — smooth SUBTRACTION of the same blob (polynomial
//     smooth-max, same shape as the Safety Bubble's fade), so geometry recoils
//     from the hand instead.
// handAttractionRadius sets both the blob's own size and the smooth blend
// width, so a bigger radius reads as a wider, gentler effect; |strength|
// scales how far that blend reaches (0 = no effect, 1 = full-width blend).
// When pocketEnabled is set alongside Attract, an additional small repel
// carve is applied right at the hand — the surrounding surface still pulls
// toward the hand, but a pocket is hollowed out where the hand actually is.
FORCE_INLINE float applyHandAttractionOne(float d, float3 pos, float3 handPos, float radius, float strength, int pocketEnabled, float4 shape) {
    // Cheap reject (iquilezles.org/maths/hiddenintersections-style discriminant
    // check, reduced to a squared-distance compare since we only need hit/miss,
    // not the entry point): the smooth blend below always resolves to `d` once
    // pos is well beyond the ball/pocket's combined reach, so skip the sqrt and
    // saturate/mix math for the common case of a march step nowhere near a hand.
    // shape.x<=1, shape.y<=2, shape.z<=1.5, shape.w<=1.5 (HandAttractionConfig
    // clamps) cap the worst-case reach at ~3.75x radius; 4x leaves margin.
    // handFieldMayAlterDistance mirrors this cull (the 4.0 reach); change both together.
    float distSq = dot(pos - handPos, pos - handPos);
    float cullReach = radius * 4.0f;
    if (distSq > cullReach * cullReach) return d;

    float dist = sqrt(distSq);
    // shape.x — ball size as a fraction of the influence radius.
    float ballRadius = max(radius * shape.x, 1e-3f);
    // |strength| scales the DEPTH of the effect: how much of the ball actually
    // engages the surface. Light strengths make a shallow bump/dent instead of
    // a full-radius hard carve — a blend-style transition.
    float effectRadius = ballRadius * saturate(fabs(strength));
    float blobDist = dist - effectRadius;
    // shape.y — blend softness, decoupled from strength so the transition
    // width is independently tunable.
    float k = max(ballRadius * shape.y, 1e-4f);

    float result;
    if (strength >= 0.0f) {
        // Attract: smooth union pulls surface toward the hand.
        float h = saturate(0.5f + 0.5f * (blobDist - d) / k);
        result = mix(blobDist, d, h) - k * h * (1.0f - h);

        if (pocketEnabled != 0) {
            // Pocket: carve a hollow right at the hand (smooth-max subtraction)
            // so it still reads as a place for the hand to sit even while the
            // wider surface reaches for it. Pocket size is NOT scaled by
            // strength — it's a physical hollow for the hand.
            float pocketRadius = max(ballRadius * shape.z, 1e-3f);
            float pocketDist = dist - pocketRadius;
            float pk = max(pocketRadius * shape.w, 1e-4f);
            float a = result;
            float b = -pocketDist;
            float ph = saturate(0.5f + 0.5f * (b - a) / pk);
            result = mix(a, b, ph) + pk * ph * (1.0f - ph);
        }
    } else {
        // Repel: smooth subtraction pushes surface away from the hand.
        float a = d;
        float b = -blobDist;
        float h = saturate(0.5f + 0.5f * (b - a) / k);
        result = mix(a, b, h) + k * h * (1.0f - h);
    }
    return result;
}

// Forearm capsule: always CARVES empty space along the wrist→elbow segment
// (smooth-max subtraction), regardless of the hand ball's signed strength.
// The point of the forearm is limb visibility: the compositor draws the real
// passthrough arm only where the submitted scene depth is farther than the
// limb, so the capsule keeps geometry from ever sitting in front of the arm.
// A.w = tracked flag, B.w = capsule radius; softness shares the hand ball's
// blend control (shape.y).
FORCE_INLINE float applyForearmOne(float d, float3 pos, float4 A, float4 B, float softness) {
    float radius = B.w;
    float3 pa = pos - A.xyz;
    float3 ba = B.xyz - A.xyz;
    float t = saturate(dot(pa, ba) / max(dot(ba, ba), 1e-6f));
    float3 closest = pa - ba * t;
    float k = max(radius * softness, 1e-4f);
    // Cheap reject, same reasoning as applyHandAttractionOne: beyond the
    // capsule's blend reach (radius + softness width) the smooth subtraction
    // always resolves to `d` — skip the sqrt + saturate/mix math. t/closest
    // are sqrt-free, so this check is nearly free even when it doesn't fire.
    // handFieldMayAlterDistance mirrors this cull (the 1.5 reach); change both together.
    float cullReach = (radius + k) * 1.5f;
    float distSq = dot(closest, closest);
    if (distSq > cullReach * cullReach) return d;

    float dist = sqrt(distSq);
    float capDist = dist - radius;
    float a = d;
    float b = -capDist;
    float h = saturate(0.5f + 0.5f * (b - a) / k);
    return mix(a, b, h) + k * h * (1.0f - h);
}

// Hand field sculpting. Every DE tail calls this, so all fractal types and Map
// variants get it.
FORCE_INLINE float applyHandAttraction(float d, float3 pos, FractalParams params) {
    if (!FC_HAS_HANDFIELD_ON) { return d; }   // no-hands variant: tail compiled out
    // Hand block lives behind a constant pointer (TECH_DEBT.md #8d) — nullptr
    // or disabled is the common case and returns before any field loads.
    if (params.handField == nullptr) return d;
    HandFieldParams hand = bakedUniform_handField(*params.handField);
    if (hand.enabled == 0) return d;
    // The hand ball needs a non-zero signed strength; the forearm carve below
    // is strength-independent (it exists for limb visibility, not sculpting).
    const bool ballActive = fabs(hand.strength) >= 0.001f;
    if (ballActive && hand.leftHand.w > 0.5f) {
        d = applyHandAttractionOne(d, pos, hand.leftHand.xyz, hand.radius, hand.strength, hand.pocketEnabled, hand.shape);
    }
    if (ballActive && hand.rightHand.w > 0.5f) {
        d = applyHandAttractionOne(d, pos, hand.rightHand.xyz, hand.radius, hand.strength, hand.pocketEnabled, hand.shape);
    }
    if (hand.leftForearmA.w > 0.5f && hand.leftForearmB.w > 0.0f) {
        d = applyForearmOne(d, pos, hand.leftForearmA, hand.leftForearmB, hand.shape.y);
    }
    if (hand.rightForearmA.w > 0.5f && hand.rightForearmB.w > 0.0f) {
        d = applyForearmOne(d, pos, hand.rightForearmA, hand.rightForearmB, hand.shape.y);
    }
    return d;
}

// Position-aware hand-field term for worldFieldsMayAlterDistance. Every hand
// and forearm compose in applyHandAttraction starts with a squared-distance
// cull that returns `d` untouched, so beyond those reaches the composed field
// IS the raw field bit-exactly and the analytic / 2-probe / lean normal paths
// stay valid. This mirrors the SAME cull predicates (4x radius for a palm,
// 1.5x (radius + blend) for a forearm) widened by a margin, because the
// identity must also hold at the finite-difference probe points: probes reach
// e <= 0.001 * hitT, a few millimetres at arm's length, against a margin of
// half the influence radius (>= 0.025 m at the 0.05 m minimum) with a 2e-3
// floor for the probe-epsilon floor at extreme zoom. Without this, a tracked
// hand forced the finite-difference path onto every hit pixel of the frame.
FORCE_INLINE bool handFieldMayAlterDistance(float3 pos, FractalParams params) {
    if (!FC_HAS_HANDFIELD_ON) { return false; }
    if (params.handField == nullptr) return false;
    HandFieldParams hand = bakedUniform_handField(*params.handField);
    if (hand.enabled == 0) return false;
    bool active = false;
    if (fabs(hand.strength) >= 0.001f) {
        float reach = hand.radius * 4.0f + max(hand.radius * 0.5f, 2e-3f);
        float reachSq = reach * reach;
        float3 toLeft = pos - hand.leftHand.xyz;
        float3 toRight = pos - hand.rightHand.xyz;
        active = (hand.leftHand.w > 0.5f && dot(toLeft, toLeft) <= reachSq)
              || (hand.rightHand.w > 0.5f && dot(toRight, toRight) <= reachSq);
    }
    if (hand.leftForearmA.w > 0.5f && hand.leftForearmB.w > 0.0f) {
        float radius = hand.leftForearmB.w;
        float3 pa = pos - hand.leftForearmA.xyz;
        float3 ba = hand.leftForearmB.xyz - hand.leftForearmA.xyz;
        float3 closest = pa - ba * saturate(dot(pa, ba) / max(dot(ba, ba), 1e-6f));
        float reach = (radius + max(radius * hand.shape.y, 1e-4f)) * 1.5f + max(radius * 0.5f, 2e-3f);
        active = active || dot(closest, closest) <= reach * reach;
    }
    if (hand.rightForearmA.w > 0.5f && hand.rightForearmB.w > 0.0f) {
        float radius = hand.rightForearmB.w;
        float3 pa = pos - hand.rightForearmA.xyz;
        float3 ba = hand.rightForearmB.xyz - hand.rightForearmA.xyz;
        float3 closest = pa - ba * saturate(dot(pa, ba) / max(dot(ba, ba), 1e-6f));
        float reach = (radius + max(radius * hand.shape.y, 1e-4f)) * 1.5f + max(radius * 0.5f, 2e-3f);
        active = active || dot(closest, closest) <= reach * reach;
    }
    return active;
}

// The Mandelbox analytic Jacobian describes only its raw fractal DE. Any active
// model/world-space CSG field changes the final gradient and therefore requires
// the finite-difference normal path.
//
// The safety-bubble term is POSITION-AWARE. applySafetyBubble's smooth-max
// weight h = saturate(0.5 + 0.5*(-bubbleDist - d)/k) saturates to 0 whenever
// bubbleDist + d >= k (hard mode is the k→0 case), and then dBubbled == d
// bit-exactly — including through the temporal mix, since mix(d, d, s) == d.
// So outside a thin shell hugging the bubble wall the composed field IS the
// raw fractal field and the analytic/2-probe fast normal paths stay exact.
// The bubble is camera-centered and ON by default on visionOS (comfort), so
// gating on "enabled" alone would force 2-4 full DE probes onto every hit
// pixel per eye per frame even with the bubble meters away from the surface.
//
// Margin: the identity condition must hold at the finite-difference PROBE
// points, not just the hit point, and the hit itself sits at d ≈ 0 (it may
// penetrate by up to the march hit threshold, ~0.02·epsilonScale). Probes
// reach e ≤ 0.001·hitT, and hits near the band have hitT ≤ ~1.8·radius + band
// (camera-centered bubble, max radius 2.5) → e ≤ ~5e-3. Most bubble shapes
// are Lipschitz-1 in this pseudo-distance, but the Negative Cube
// superellipsoid's gradient spikes near the coordinate planes (worst drop
// ≈ 12·e over a probe step). 0.15 covers penetration + probe reach for every
// shape with headroom; the only cost of generosity is a slightly wider
// finite-difference shell around the wall, where FD is cheap relative to the
// carved-wall pixels that genuinely need it.
constant float kSafetyBubbleNormalBandMargin = 0.15f;

FORCE_INLINE bool worldFieldsMayAlterDistance(float3 pos, FractalParams params) {
    const bool bubbleEnabled = is_function_constant_defined(FC_SAFETY_BUBBLE_ENABLED)
        ? FC_SAFETY_BUBBLE_ENABLED : (params.bubbleEnabled != 0);
    bool bubbleActive = bubbleEnabled && params.bubbleStrength >= 0.001f;
    if (bubbleActive) {
        // Same predicate applySafetyBubble saturates on: outside
        // band(+margin) the CSG compose is a bit-exact identity.
        float band = ((params.bubbleFadeEnabled != 0) ? params.bubbleFadeWidth : 0.0f)
                   + kSafetyBubbleNormalBandMargin;
        // safetyBubbleDistance(pos, ...) through the same wrapper applySafetyBubble uses.
        bubbleActive = safetyBubbleFieldDistance(pos, params) < band;
    }
    bool scenePrimitiveActive = FC_HAS_SCENE_PRIMITIVES_ON && params.sceneFields != nullptr
        && bakedPrimitiveCount(params.sceneFields->scenePrimitiveCount) > 0
        && scenePrimitivesDistance(pos, params) < kSafetyBubbleNormalBandMargin;
    bool handActive = handFieldMayAlterDistance(pos, params);
    return bubbleActive || scenePrimitiveActive || handActive;
}

// OPTIMIZED: Use precomputed values from CPU to avoid per-pixel powr() and division
// This version is preferred when PrecomputedFractalParams is available in uniforms
FORCE_INLINE FractalParams makeFractalParamsFromPrecomputed(
    PrecomputedFractalParams precomputed,
    float minRad2Val,
    float3 bubbleCenter, float bubbleRadius, int bubbleEnabled, float bubbleShape,
    int bubbleFadeEnabled, float bubbleFadeWidth, float bubbleStrength,
    float sphereProjBlend = 0.0f, float sphereProjRadius = 1.0f,
    float spaceWarpStrength = 0.0f, float spaceWarpParam1 = 0.0f,
    float spaceWarpParam2 = 0.0f, float spaceWarpParam3 = 0.0f,
    float3 spaceWarpAxis = float3(0.0f, 1.0f, 0.0f),
    constant SpaceWarpOp* spaceWarpOps = nullptr, int spaceWarpCount = 0,
    constant SceneFieldParams* sceneFields = nullptr,
    constant HandFieldParams* handField = nullptr)
{
    FractalParams params;
    // Use precomputed values (expensive powr() and divisions done on CPU)
    params.scale = precomputed.scale;
    params.absScalem1 = precomputed.absScalem1;
    params.absScalePow = precomputed.absScalePow;
    params.sphereRadiusSq = precomputed.sphereRadiusSq;
    params.foldingLimit = precomputed.foldingLimit;
    params.bubbleCenter = bubbleCenter;
    params.bubbleRadius = bubbleRadius;
    params.bubbleEnabled = bubbleEnabled;
    params.bubbleShape = bubbleShape;
    params.bubbleFadeEnabled = bubbleFadeEnabled;
    params.bubbleFadeWidth = bubbleFadeWidth;
    params.bubbleStrength = bubbleStrength;
    params.sceneFields = sceneFields;
    // No copy: retain the constant-buffer pointer (same rule as spaceWarpOps).
    params.handField = handField;
    params.sphereProjBlend = sphereProjBlend;
    params.sphereProjRadius = sphereProjRadius;
    params.spaceWarpStrength = spaceWarpStrength;
    params.spaceWarpParam1 = spaceWarpParam1;
    params.spaceWarpParam2 = spaceWarpParam2;
    params.spaceWarpParam3 = spaceWarpParam3;
    params.spaceWarpAxis = spaceWarpAxis;
    // No copy: just retain the constant-buffer pointer + count. The ops stay in the
    // Uniforms constant buffer; nothing is duplicated into the per-step FractalParams.
    params.spaceWarpOps = spaceWarpOps;
    params.spaceWarpCount = min(spaceWarpCount, kMaxSpaceWarpOps);
    return params;
}

// Optimized branchless Map function - THE HOTTEST PATH IN THE ENTIRE SHADER
// Called potentially 50-100+ times per pixel (raymarch + shadows + normals)
// Every cycle here matters!
//
// When FC_FRACTAL_ITERATIONS is defined (via function constants), loopCount becomes
// a compile-time constant and the Metal compiler automatically fully unrolls the loop.
// No pragma hints needed - the compiler is smart enough to optimize constant-bound loops.
FORCE_INLINE FormulaEvaluationContext formulaContext(FractalParams p) {
    return {p.scale, p.absScalem1, p.absScalePow, p.sphereRadiusSq,
            p.foldingLimit, p.sphereProjBlend, p.sphereProjRadius, 0.0f, false,
            FC_HAS_SPACEWARP_ON && p.spaceWarpCount > 0};
}
FORCE_INLINE bool formulaUsesContext(int type) {
#ifdef THRESHOLD_CONTEXT_FORMULA
    if (type == FractalTypeCustom) return true;
#endif
    return type == FractalTypeMandelbox;
}

FORCE_INLINE float Map(float3 pos, FractalParams params, int iterations, bool applyWorldFields = true) {
    float d = BundledFormulas::MandelboxDistance(pos, formulaContext(params), (is_function_constant_defined(FC_FRACTAL_ITERATIONS) ? FC_FRACTAL_ITERATIONS : iterations));
    if (applyWorldFields) {
        d = applySafetyBubble(d, pos, params);
        d = applyHandAttraction(d, pos, params);
    }
    return d;
}
// =============================================================================
// GEOMETRY-ONLY DISTANCE ESTIMATOR (Inspired by GMT-fractals DE_Dist())
// =============================================================================
// Stripped-down Map variant for shadows, AO, and normal fallback paths.
// Removes ALL tracking: no trap, no trapIter, no trapPos, no Jacobian.
// Just pure box fold → sphere fold → scale, returning distance.
// This saves ~6 extra ops per iteration vs the full tracking variant.
FORCE_INLINE float MapDistOnly(float3 pos, FractalParams params, int iterations, bool applyWorldFields = true) {
    float d = BundledFormulas::MandelboxDistance(pos, formulaContext(params), (is_function_constant_defined(FC_SHADOW_ITERATIONS) ? FC_SHADOW_ITERATIONS : iterations));
    if (applyWorldFields) {
        d = applySafetyBubble(d, pos, params);
        d = applyHandAttraction(d, pos, params);
    }
    return d;
}

// =============================================================================
// CONTINUOUS (FRACTIONAL) ITERATION MAP
// =============================================================================
//
// The standard Map() takes integer iterations. When the coarse pass uses
// iterations/2, it jumps from e.g. 10→5, creating a different distance field
// that can miss thin features. MapContinuous() smoothly interpolates:
//
//   d(N_frac) = lerp(d_floor, d_ceil, fract(N_frac))
//
// where d_floor is the distance after floor(N_frac) iterations and d_ceil
// is the distance after one more iteration. This produces a smooth distance
// field with no discontinuities — thin features are never "jumped over."
//
// The extra cost is just ONE additional iteration body (box fold + sphere fold)
// per call, but the coarse pass can now use 0.6× iterations instead of 0.5×
// with better accuracy, meaning fewer total ray steps to converge.
//
// Runs the fold iteration in half precision since this is only used in
// coarse passes where distance thresholds are large.

FORCE_INLINE float MapContinuous(float3 pos, FractalParams params, float fractionalIterations, bool applyWorldFields = true) {
    float d = BundledFormulas::MandelboxContinuous(pos, formulaContext(params), fractionalIterations);
    if (applyWorldFields) {
        d = applySafetyBubble(d, pos, params);
        d = applyHandAttraction(d, pos, params);
    }
    return d;
}

// =============================================================================
// UNIFIED FRACTAL DISPATCH — routes to Mandelbox or formula DE
// =============================================================================
// The branching strategy is zero-overhead for Mandelbox:
//   fractalType == 0 compiles to a perfectly-predicted branch (Mandelbox fast path)
//   fractalType != 0 dispatches through FractalDE_Dispatch (Formulas/FractalFormulas.h)
// Safety bubble is now applied to ALL fractal types via applySafetyBubble().

// Space-domain transforms applied to the sample point BEFORE the DE, uniformly
// for every fractal — so the fractal-type branch below only selects the DE
// evaluator (Map vs FractalDE_Dispatch), never the warp. `deScale` is the
// combined DE divisor (max Jacobian stretch) that keeps the raymarch valid.
// No-op (returns pos, deScale = 1) when nothing is active.
//
// Sphere projection stays cross-fractal-only because Mandelbox has its OWN
// native per-fold projection inside Map(); the custom space warp is universal.
// (SpaceTransform is declared above, near the warp-stack functions.)

// The base field at a point the space transforms in `w` have already moved.
FORCE_INLINE float baseFormulaDistance(SpaceTransform w, FractalParams params, int type,
                                       FormulaParams fp, int iterations) {
    const float shellHalf = primitiveShellHalf(type, fp, w.deScale);
    if (primitiveRepeatActive(type, params)) {
        return primitiveRepeatDistance(w.point, params.sceneFields->primitiveRepeats, fp, iterations, shellHalf,
            bakedPrimitiveRepeatShape(params.sceneFields->primitiveRepeatShape),
            bakedPrimitiveRepeatTraits(params.sceneFields->primitiveRepeatTraits)).distance;
    }
    return applyPrimitiveShell(FractalDE_Dispatch(w.point, type, fp, iterations, formulaContext(params)), shellHalf);
}

// Fused sphere projection: the domain map and its DE divisor shared ALL their math
// (length, clamp, the scale s) — compute s once and return both, instead of the
// two-call applySphereProjectionDomain()+sphereProjectionDEScale().
FORCE_INLINE SpaceTransform sphereProjectionTransform(float3 p, float blend, float radius) {
    SpaceTransform r;
    r.point = p;
    r.deScale = 1.0f;
    if (blend <= 0.0f) { return r; }
    float len = length(p);
    if (len <= 1e-5f) { return r; }
    float b = clamp(blend, 0.0f, 0.98f);
    float s = (1.0f - b) + b * radius / len;
    r.point   = p * s;
    r.deScale = max(s, 1e-3f);
    return r;
}

FORCE_INLINE SpaceTransform applySpaceTransforms(float3 pos, int type, FractalParams params, int probe = 0) {
    SpaceTransform r;
    r.point = pos;
    r.deScale = 1.0f;
    if (!formulaUsesContext(type)) {
        // One fused sphere-projection eval (point + DE divisor) instead of two calls.
        if (FC_SPHERE_PROJECTION_ON) {
            SpaceTransform sp = sphereProjectionTransform(pos, params.sphereProjBlend, params.sphereProjRadius);
            r.deScale *= sp.deScale;
            r.point    = sp.point;
        }
    }
    // ONE fused warp sweep (point + DE divisor together) instead of a divisor-walk
    // followed by an identical point-walk — halves applyWarpOp on the hot path.
    SpaceTransform warp = applySpaceWarpTransform(r.point, params, probe);
    r.cut      = float4(warp.cut.xyz, warp.cut.w * r.deScale);
    r.cutSide  = warp.cutSide;
    r.curve    = r.deScale * warp.curve;   // the projection's stretch comes first
    r.foldBend  = r.deScale * warp.foldBend;
    r.freeReach = warp.freeReach / r.deScale;
    r.deScale *= warp.deScale;
    r.point    = warp.point;
    return r;
}

// Distance along a ray from `origin` (model units) past which the safety
// bubble can no longer change a distance sample: there its own field exceeds
// the fade width, so applySafetyBubble returns its input unchanged. The march
// loops stop composing it from there on (MapUnified's applyBubble). The
// sphere/cube morph is bounded through max|p_i| >= |p| / sqrt(3); the discrete
// solids (shape > 1) are never skipped.
FORCE_INLINE float safetyBubbleReach(float3 origin, FractalParams params) {
    if (!(params.bubbleShape <= 1.0f)) return 3.4e38f;
    float fade = (params.bubbleFadeEnabled != 0 && params.bubbleFadeWidth > 0.001f) ? params.bubbleFadeWidth : 0.0f;
    float reach = (params.bubbleRadius + fade) / (1.0f - clamp(params.bubbleShape, 0.0f, 1.0f) * 0.42265f);
    return reach * 1.05f + length(origin - params.bubbleCenter);
}

// applySafetyBubble without the bubble: what remains of it past the reach.
FORCE_INLINE float applyWorldFields(float d, float3 pos, FractalParams params, bool applyBubble) {
    if (applyBubble) return applySafetyBubble(d, pos, params);
    if (FC_HAS_SCENE_PRIMITIVES_ON) d = applyScenePrimitives(d, pos, params);
    return d;
}

// The scene measured just across the nearer ring edge, and `d` limited by it
// (see "Steps that cut space"). One copy for every march loop: inlined at
// each of them it tripled the scene's distance code in the shader, and the
// runtime compile of a custom formula did not finish.
__attribute__((noinline))
float warpCutProbe(float d, SpaceTransform w, float3 pos, FractalParams params, int type,
                   FormulaParams fp, int loopCount) {
    SpaceTransform across = applySpaceTransforms(pos, type, params, w.cutSide);
    return warpCutDistance(d, baseFormulaDistance(across, params, type, fp, loopCount), w, across);
}

FORCE_INLINE float MapUnified(float3 pos, FractalParams params,
                               int iterations, int fractalType, FormulaParams fp,
                               bool applyBubble = true) {
    int type = is_function_constant_defined(FC_FRACTAL_TYPE) ? FC_FRACTAL_TYPE : fractalType;
    SpaceTransform w = applySpaceTransforms(pos, type, params);
    if (type == FractalTypeMandelbox) {
        float d = warpedDistance(Map(w.point, params, iterations, false), w);
        d = applyWorldFields(d, pos, params, applyBubble);
        return applyHandAttraction(d, pos, params);
    }
    int loopCount = is_function_constant_defined(FC_FRACTAL_ITERATIONS) ? FC_FRACTAL_ITERATIONS : iterations;
    float d = warpedDistance(baseFormulaDistance(w, params, type, fp, loopCount), w);
    if (warpCutNeedsProbe(d, w)) d = warpCutProbe(d, w, pos, params, type, fp, loopCount);
    d = applyWorldFields(d, pos, params, applyBubble);
    return applyHandAttraction(d, pos, params);
}

FORCE_INLINE float MapDistOnlyUnified(float3 pos, FractalParams params,
                                      int iterations, int fractalType, FormulaParams fp) {\
    int type = is_function_constant_defined(FC_FRACTAL_TYPE) ? FC_FRACTAL_TYPE : fractalType;
    SpaceTransform w = applySpaceTransforms(pos, type, params);
    if (type == FractalTypeMandelbox) {
        float d = warpedDistance(MapDistOnly(w.point, params, iterations, false), w);
        d = applySafetyBubble(d, pos, params);
        return applyHandAttraction(d, pos, params);
    }
    int loopCount = is_function_constant_defined(FC_SHADOW_ITERATIONS) ? FC_SHADOW_ITERATIONS : iterations;
    float d = warpedDistance(baseFormulaDistance(w, params, type, fp, loopCount), w);
    if (warpCutNeedsProbe(d, w)) d = warpCutProbe(d, w, pos, params, type, fp, loopCount);
    d = applySafetyBubble(d, pos, params);
    return applyHandAttraction(d, pos, params);
}

FORCE_INLINE float MapContinuousUnified(float3 pos, FractalParams params,
                                         float fractionalIterations, int fractalType, FormulaParams fp) {
    int type = is_function_constant_defined(FC_FRACTAL_TYPE) ? FC_FRACTAL_TYPE : fractalType;
    SpaceTransform w = applySpaceTransforms(pos, type, params);
    if (type == FractalTypeMandelbox) {
        float d = warpedDistance(MapContinuous(w.point, params, fractionalIterations, false), w);
        d = applySafetyBubble(d, pos, params);
        return applyHandAttraction(d, pos, params);
    }
#ifdef THRESHOLD_CONTEXT_FORMULA
    if (type == FractalTypeCustom) {
        FormulaEvaluationContext context = formulaContext(params);
        context.fractional = true;
        context.fractionalIterations = fractionalIterations;
        float d = warpedDistance(FractalDE_Dispatch(w.point, type, fp, max(int(fractionalIterations), 1), context), w);
        return applyHandAttraction(applySafetyBubble(d, pos, params), pos, params);
    }
#endif
    // Formula DEs do not support Mandelbox-style fractional interpolation yet.
    // For the Mandelbulb, rounding up keeps the coarse pass
    // conservative and avoids underestimating surface complexity near the front shell.
    bool isMB = type == FractalTypeMandelbulb;
    int loopCount = max(isMB
                        ? int(ceil(fractionalIterations))
                        : int(fractionalIterations), 1);
    float d = warpedDistance(baseFormulaDistance(w, params, type, fp, loopCount), w);
    if (warpCutNeedsProbe(d, w)) d = warpCutProbe(d, w, pos, params, type, fp, loopCount);
    d = applySafetyBubble(d, pos, params);
    return applyHandAttraction(d, pos, params);
}
