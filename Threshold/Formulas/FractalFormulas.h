//
//  FractalFormulas.h
//  Threshold
//
//  Master include for all fractal distance estimator (DE) functions + dispatch.
//  Each formula lives in its own header under Formulas/{Name}/{Name}.h.
//
//  Included by Shaders.metal after metal_stdlib and ShaderTypes.h.
//  Each formula has:
//    DE_XXX(..., thread OrbitData& orbit) — full orbit-tracking version
//    DE_XXX_Dist(...)                     — distance-only (no orbit)
//
//  Dispatch:
//    FractalDE_Dispatch(pos, fractalType, fp, iterations) → distance only
//    FractalDE_WithOrbit(pos, fractalType, fp, iterations, colorIterations, orbit) → + orbit
//
//  Requires: metal_stdlib, ShaderTypes.h (FormulaParams, FractalType enum),
//            FORCE_INLINE macro (defined in Shaders.metal)
//

#ifndef FractalFormulas_h
#define FractalFormulas_h

#ifndef FORCE_INLINE
#define FORCE_INLINE inline
#endif

// ---------------------------------------------------------------------------
// Common constants, helpers, OrbitData
// ---------------------------------------------------------------------------
#include "FractalFormulaCommon.h"

// ---------------------------------------------------------------------------
// Individual fractal formula headers (one per formula)
// ---------------------------------------------------------------------------
#include "Mandelbulb/Mandelbulb.h"
#include "Menger/Menger.h"
#include "QuaternionJulia/QuaternionJulia.h"
#include "Octahedron/Octahedron.h"
#include "MengerSphere/MengerSphere.h"
#include "TheliPseudoKleinian/TheliPseudoKleinian.h"
#include "Kleinian/Kleinian.h"

namespace BundledFormulas {
#include "Mandelbox/Mandelbox.h"
}

// ============================================================================
// DISPATCH — distance only
// ============================================================================
// A square pyramid is the intersection of five half-spaces, so its field is
// the largest of their plane distances: never beyond the true distance
// outside, the true distance inside, and zero exactly on the surface.
// (Context/GENERATION_CORE_DERIVATIONS.md, section 3.2.)
FORCE_INLINE float DE_ConstructionPyramid_Dist(float3 p, float height,
                                                float baseHalfWidth) {
    float baseScale = 2.0f * max(baseHalfWidth, 0.001f);
    float h = max(height, 0.001f) / baseScale;
    float3 x = p / baseScale;
    // The canonical pyramid has its base at y=0 and apex at y=h. Shift it so
    // the selected primitive remains centered like every other solid here.
    x.y += 0.5f * h;
    // The four side planes differ only in which horizontal coordinate they use.
    float m = max(abs(x.x), abs(x.z));
    float side = (h * (m - 0.5f) + 0.5f * x.y) / sqrt(h * h + 0.25f);
    return max(side, -x.y) * baseScale;
}

// These three plane-based distances deliberately match safetyBubbleDistance()
// so a construction primitive and the same-shaped Bounding clip share one
// silhouette and radius convention.
FORCE_INLINE float DE_ConstructionTetrahedron_Dist(float3 p, float radius) {
    constexpr float invSqrt3 = 0.5773502691896258f;
    float faceOffset = radius * invSqrt3;
    float d1 = dot(p, float3( invSqrt3,  invSqrt3,  invSqrt3));
    float d2 = dot(p, float3( invSqrt3, -invSqrt3, -invSqrt3));
    float d3 = dot(p, float3(-invSqrt3,  invSqrt3, -invSqrt3));
    float d4 = dot(p, float3(-invSqrt3, -invSqrt3,  invSqrt3));
    return max(max(d1, d2), max(d3, d4)) - faceOffset;
}

FORCE_INLINE float DE_ConstructionIcosahedron_Dist(float3 p, float radius) {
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
    return max(max(d1, d2), max(d3, d4)) - radius * axisScale;
}

FORCE_INLINE float DE_ConstructionDodecahedron_Dist(float3 p, float radius) {
    constexpr float phi = 1.618033988749895f;
    constexpr float invPhiLen = 0.5257311121191336f;
    constexpr float axisScale = 0.85065080835204f;
    float3 q = abs(p);
    float d1 = dot(q, float3(phi, 1.0f, 0.0f) * invPhiLen);
    float d2 = dot(q, float3(1.0f, 0.0f, phi) * invPhiLen);
    float d3 = dot(q, float3(0.0f, phi, 1.0f) * invPhiLen);
    return max(d1, max(d2, d3)) - radius * axisScale;
}

// Seeds added 2026-12-15. Each mirrors the helper embedded in the primitive's
// portable formula (EmbeddedFormula.swift); a = params[1], b = params[2].
FORCE_INLINE float DE_ConstructionBoxFrame_Dist(float3 p, float a, float b) {
    float size = a;
    float edge = min(b, size);
    float3 o = abs(p) - float3(size);
    float3 q = abs(o + edge) - edge;
    float dx = length(max(float3(o.x, q.y, q.z), 0.0f)) + min(max(o.x, max(q.y, q.z)), 0.0f);
    float dy = length(max(float3(q.x, o.y, q.z), 0.0f)) + min(max(q.x, max(o.y, q.z)), 0.0f);
    float dz = length(max(float3(q.x, q.y, o.z), 0.0f)) + min(max(q.x, max(q.y, o.z)), 0.0f);
    return min(dx, min(dy, dz));
}

FORCE_INLINE float DE_ConstructionInfiniteCross_Dist(float3 p, float a, float b) {
    (void)b;
    float w = a;
    float3 q = abs(p) - float3(w);
    float bx = length(max(q.yz, 0.0f)) + min(max(q.y, q.z), 0.0f);
    float by = length(max(q.zx, 0.0f)) + min(max(q.z, q.x), 0.0f);
    float bz = length(max(q.xy, 0.0f)) + min(max(q.x, q.y), 0.0f);
    return min(bx, min(by, bz));
}

FORCE_INLINE float DE_ConstructionSlab_Dist(float3 p, float a, float b) {
    (void)b;
    return abs(p.y) - a;
}

FORCE_INLINE float DE_ConstructionEllipsoid_Dist(float3 p, float a, float b) {
    float3 radii = float3(a, max(b, 0.001f), a);
    // Scaling by the shortest radius keeps this a lower bound everywhere,
    // inside included, so folded interior points cannot overstep.
    return (length(p / radii) - 1.0f) * min(radii.x, radii.y);
}

FORCE_INLINE float DE_ConstructionSuperquadric_Dist(float3 p, float a, float b) {
    float n = clamp(b, 1.0f, 8.0f);
    float3 q = abs(p) / a;
    float m = max(q.x, max(q.y, q.z));
    float norm = m > 0.0f ? m * pow(pow(q.x / m, n) + pow(q.y / m, n) + pow(q.z / m, n), 1.0f / n) : 0.0f;
    // The n-norm stretches distances by at most 3^(1/n − 1/2) below n = 2.
    return (norm - 1.0f) * a / max(1.0f, pow(3.0f, 1.0f / n - 0.5f));
}

FORCE_INLINE float DE_ConstructionChainLink_Dist(float3 p, float a, float b) {
    float ring = a;
    float3 q = float3(p.x, max(abs(p.y) - ring, 0.0f), p.z);
    return length(float2(length(q.xy) - ring, q.z)) - max(b, 0.001f);
}

FORCE_INLINE float DE_ConstructionGyroid_Dist(float3 p, float a, float b) {
    float k = 6.28318530718f / a;
    float3 s = p * k;
    float g = dot(sin(s), cos(s.yzx));
    // |∇g| is at most √3·k, so |g| / (√3·k) never passes the sheet.
    return abs(g) / (1.73205080757f * k) - max(b, 0.0f);
}

FORCE_INLINE float DE_ConstructionSchwarzP_Dist(float3 p, float a, float b) {
    float k = 6.28318530718f / a;
    float3 c = cos(p * k);
    return abs(c.x + c.y + c.z) / (1.73205080757f * k) - max(b, 0.0f);
}

FORCE_INLINE float DE_ConstructionCuboctahedron_Dist(float3 p, float a, float b) {
    (void)b;
    float s = a * 0.70710678118f;
    float3 q = abs(p);
    float square = max(q.x, max(q.y, q.z)) - s;
    float triangle = (q.x + q.y + q.z) * 0.57735026919f - s * 1.15470053838f;
    return max(square, triangle);
}

FORCE_INLINE float DE_ConstructionRhombicDodecahedron_Dist(float3 p, float a, float b) {
    (void)b;
    float3 q = abs(p);
    return (max(q.x + q.y, max(q.y + q.z, q.z + q.x)) - a) * 0.70710678118f;
}

FORCE_INLINE float DE_ConstructionStellaOctangula_Dist(float3 p, float a, float b) {
    (void)b;
    float faceOffset = a * 0.57735026919f;
    float i3 = 0.5773502691896258f;
    float t1 = max(max(dot(p, float3( i3,  i3,  i3)), dot(p, float3( i3, -i3, -i3))),
                   max(dot(p, float3(-i3,  i3, -i3)), dot(p, float3(-i3, -i3,  i3))));
    float t2 = max(max(dot(p, float3(-i3, -i3, -i3)), dot(p, float3(-i3,  i3,  i3))),
                   max(dot(p, float3( i3, -i3,  i3)), dot(p, float3( i3,  i3, -i3))));
    return min(t1, t2) - faceOffset;
}

// One shape at a point already in the shape's own frame. Takes the three
// values it reads and not a FormulaParams, so a caller that draws several
// shapes (the primitive repeat) copies no parameter block per shape.
FORCE_INLINE float DE_ConstructionPrimitive_Shape(float3 p, float selector, float a, float b) {
    int kind = clamp(int(round(selector)), 0, 24);
    float primary = max(a, 0.001f);
    float secondary = max(b, 0.0f);

    if (kind == 1) { // rounded box
        float radius = min(secondary, primary);
        float3 q = abs(p) - float3(primary - radius);
        return length(max(q, 0.0f)) + min(max(q.x, max(q.y, q.z)), 0.0f) - radius;
    }
    if (kind == 2) { // torus
        float2 q = float2(length(p.xz) - primary, p.y);
        return length(q) - max(secondary, 0.001f);
    }
    if (kind == 3) { // octahedron
        return (abs(p.x) + abs(p.y) + abs(p.z) - primary) * 0.57735026919f;
    }
    if (kind == 5) { // vertical capsule
        p.y -= clamp(p.y, -primary, primary);
        return length(p) - max(secondary, 0.001f);
    }
    if (kind == 6) { // capped cylinder
        float2 d = abs(float2(length(p.xz), p.y))
                 - float2(max(secondary, 0.001f), primary);
        return min(max(d.x, d.y), 0.0f) + length(max(d, 0.0f));
    }
    if (kind == 7) { // centered capped cone
        float radius = max(secondary, 0.001f);
        float2 q = float2(length(p.xz), p.y);
        float2 k1 = float2(0.0f, primary);
        float2 k2 = float2(-radius, 2.0f * primary);
        float2 ca = float2(q.x - min(q.x, q.y < 0.0f ? radius : 0.0f),
                           abs(q.y) - primary);
        float2 cb = q - k1 + k2 * clamp(dot(k1 - q, k2) / dot(k2, k2), 0.0f, 1.0f);
        float signValue = (cb.x < 0.0f && ca.y < 0.0f) ? -1.0f : 1.0f;
        return signValue * sqrt(min(dot(ca, ca), dot(cb, cb)));
    }
    if (kind == 8) { // hexagonal prism
        float3 q = abs(p);
        float side = max(q.x * 0.86602540378f + q.z * 0.5f, q.z)
                   - max(secondary, 0.001f);
        return max(q.y - primary, side);
    }
    if (kind == 9) { // centered square pyramid
        return DE_ConstructionPyramid_Dist(p, primary, secondary);
    }
    if (kind == 10) { // tetrahedron, Bounding-compatible radius
        return DE_ConstructionTetrahedron_Dist(p, primary);
    }
    if (kind == 11) { // icosahedron, Bounding-compatible radius
        return DE_ConstructionIcosahedron_Dist(p, primary);
    }
    if (kind == 12) { // dodecahedron, Bounding-compatible radius
        return DE_ConstructionDodecahedron_Dist(p, primary);
    }
    if (kind == 13) { // Bulb Seed: the Mandelbulb's escape potential, 0.5·r·ln(r / R)
        // Not a distance on its own: divided by the derivative that repeated
        // Mandelbulb Steps accumulate, it is the Mandelbulb distance estimate.
        // Negative inside radius R, like the formula for an orbit that stayed in.
        float r = max(length(p), 1e-6f);
        return 0.5f * r * log(r / primary);
    }
    switch (kind) {
        case 14: return DE_ConstructionBoxFrame_Dist(p, primary, secondary);
        case 15: return DE_ConstructionInfiniteCross_Dist(p, primary, secondary);
        case 16: return DE_ConstructionSlab_Dist(p, primary, secondary);
        case 17: return DE_ConstructionEllipsoid_Dist(p, primary, secondary);
        case 18: return DE_ConstructionSuperquadric_Dist(p, primary, secondary);
        case 19: return DE_ConstructionChainLink_Dist(p, primary, secondary);
        case 20: return DE_ConstructionGyroid_Dist(p, primary, secondary);
        case 21: return DE_ConstructionSchwarzP_Dist(p, primary, secondary);
        case 22: return DE_ConstructionCuboctahedron_Dist(p, primary, secondary);
        case 23: return DE_ConstructionRhombicDodecahedron_Dist(p, primary, secondary);
        case 24: return DE_ConstructionStellaOctangula_Dist(p, primary, secondary);
        default: break;
    }
    // Sphere and the larger Mandelbox terminal sphere share the same SDF.
    return length(p) - primary;
}

// Hollow: params[3] switches it on and params[4] is the thickness of the shell,
// in scene units after the transforms, so copies of every size have equal walls.
// Returns half that thickness in the units of a distance measured before the
// divide by `deScale`, or a negative number for a solid shape.
// |d| - t is safe to march wherever d is: it changes no faster than d does.
// The Bulb Seed (13) stays solid. Its value is also zero at its centre, where
// a shell would draw a ball that is not there.
FORCE_INLINE float primitiveShellHalf(int type, FormulaParams fp, float deScale) {
    return type == FractalTypeConstructionPrimitive && fp.params[3] > 0.5f && int(round(fp.params[0])) != 13
        ? 0.5f * max(fp.params[4], 0.0f) * deScale : -1.0f;
}
FORCE_INLINE float applyPrimitiveShell(float d, float shellHalf) {
    return shellHalf >= 0.0f ? abs(d) - shellHalf : d;
}

FORCE_INLINE float DE_ConstructionPrimitive_Dist(float3 pos, FormulaParams fp,
                                                  float3x3 rot, int iterations) {
    (void)iterations;
    float3 p = hasRot1Precomputed(fp) ? (rot * pos) : pos;
    return DE_ConstructionPrimitive_Shape(p, fp.params[0], fp.params[1], fp.params[2]);
}

FORCE_INLINE float DE_ConstructionPrimitive(float3 pos, FormulaParams fp,
                                             float3x3 rot, int iterations,
                                             int colorIterations,
                                             thread OrbitData& orbit) {
    (void)colorIterations;
    float3 p = hasRot1Precomputed(fp) ? (rot * pos) : pos;
    float d = DE_ConstructionPrimitive_Dist(pos, fp, rot, iterations);
    orbit.trap = dot(p, p);
    orbit.trapIteration = 0;
    orbit.trapPosition = p;
    orbit.finalP = p;
    orbit.iterationsUsed = 1;
    return d;
}

FORCE_INLINE float FractalDE_Dispatch(float3 pos, int fractalType, FormulaParams fp, int iterations, FormulaEvaluationContext context = {}) {
    switch (fractalType) {
#ifndef THRESHOLD_SELECTED_FORMULA
        case FractalTypeMandelbulb:
            return DE_Mandelbulb_Dist(pos, fp, fp.rotMatrix1, iterations);
        case FractalTypeMenger:
            return DE_Menger_Dist(pos, fp, fp.rotMatrix1, iterations);
        case FractalTypeQuaternionJulia:
            return DE_QuaternionJulia_Dist(pos, fp, fp.rotMatrix1, iterations);
        case FractalTypeOctahedron:
            return DE_Octahedron_Dist(pos, fp, fp.rotMatrix1, iterations);
        case FractalTypeMengerSphere:
            return DE_MengerSphere_Dist(pos, fp, fp.rotMatrix1, iterations);
        case FractalTypeTheliPseudoKleinian:
            return DE_TheliPseudoKleinian_Dist(pos, fp, fp.rotMatrix1, iterations);
        case FractalTypeKleinian:
            return DE_Kleinian_Dist(pos, fp, fp.rotMatrix1, iterations);
        case FractalTypeConstructionPrimitive:
            return DE_ConstructionPrimitive_Dist(pos, fp, fp.rotMatrix1, iterations);
#endif
        // __CUSTOM_DISPATCH_DIST__
        default:
            return 1e10f; // Unknown type — far away
    }
}

// ============================================================================
// DISPATCH — with orbit tracking
// ============================================================================
FORCE_INLINE float FractalDE_WithOrbit(float3 pos, int fractalType, FormulaParams fp,
                                       int iterations, int colorIterations,
                                      thread OrbitData& orbit, FormulaEvaluationContext context = {}) {
    switch (fractalType) {
#ifndef THRESHOLD_SELECTED_FORMULA
        case FractalTypeMandelbulb:
            return DE_Mandelbulb(pos, fp, fp.rotMatrix1, iterations, colorIterations, orbit);
        case FractalTypeMenger:
            return DE_Menger(pos, fp, fp.rotMatrix1, iterations, colorIterations, orbit);
        case FractalTypeQuaternionJulia:
            return DE_QuaternionJulia(pos, fp, fp.rotMatrix1, iterations, colorIterations, orbit);
        case FractalTypeOctahedron:
            return DE_Octahedron(pos, fp, fp.rotMatrix1, iterations, colorIterations, orbit);
        case FractalTypeMengerSphere:
            return DE_MengerSphere(pos, fp, fp.rotMatrix1, iterations, colorIterations, orbit);
        case FractalTypeTheliPseudoKleinian:
            return DE_TheliPseudoKleinian(pos, fp, fp.rotMatrix1, iterations, colorIterations, orbit);
        case FractalTypeKleinian:
            return DE_Kleinian(pos, fp, fp.rotMatrix1, iterations, colorIterations, orbit);
        case FractalTypeConstructionPrimitive:
            return DE_ConstructionPrimitive(pos, fp, fp.rotMatrix1, iterations, colorIterations, orbit);
#endif
        // __CUSTOM_DISPATCH_ORBIT__
        default:
            orbit.trap = 1e20f;
            orbit.trapIteration = 0;
            orbit.trapPosition = pos;
            orbit.finalP = pos;
            orbit.iterationsUsed = 0;
            return 1e10f;
    }
}

// A primitive is a distance to one solid, evaluated once after the transform
// stack: the built-in seeds, and a custom formula written as a primitive in
// Metal Studio (`// @primitive`, which makes the compiler define
// THRESHOLD_CUSTOM_PRIMITIVE). Normals, iteration colouring and the warped
// march treat both the same.
FORCE_INLINE bool isAnalyticPrimitiveType(int type) {
#ifdef THRESHOLD_CUSTOM_PRIMITIVE
    if (type == FractalTypeCustom) return true;
#endif
    return type == FractalTypeConstructionPrimitive;
}

#endif /* FractalFormulas_h */
