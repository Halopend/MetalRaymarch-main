//
//  MengerSphere.h
//  Threshold
//
//  Distance estimator for the Menger Sphere fractal.
//
//  License: N/A (method attribution; no external code license asserted here)
//  Authors: Threshold hybrid; based on Knighty's Menger KIFS formulation
//  Found: https://github.com/buddhi1980/mandelbulber2/blob/master/mandelbulber2/formula/definition/fractal_menger_sponge.cpp
//  params[0]=Scale, [1-3]=Offset, [4]=Spherify(bool)
//
//  Requires: FractalFormulaCommon.h
//

#ifndef DE_MengerSphere_h
#define DE_MengerSphere_h

FORCE_INLINE float DE_MengerSphere(float3 pos, FormulaParams fp, float3x3 rot,
                                   int iterations, int colorIterations,
                                  thread OrbitData& orbit) {
    float scale  = fp.params[0];
    float3 offset = float3(fp.params[1], fp.params[2], fp.params[3]);
    bool spherify = fp.params[4] > 0.5f;
    // Loop-invariant: hoisted out of the iteration.
    float3 offsetScaled = offset * (scale - 1.0f);
    float3 negOffsetScaled = -offsetScaled;
    float halfOffsetZn = -0.5f * offsetScaled.z;
    float absScale = abs(scale);

    float3 z = pos;
    float dr = 1.0f;
    float trap = 1e20f;
    int trapIter = 0;
    float3 trapPos = z;
    int i = 0;

    // rot is the identity unless the CPU-computed flag says otherwise (same
    // gate as Kleinian / Mandelbulb): skip the per-iteration matrix multiply.
    const bool hasRotation = hasRot1Precomputed(fp);
    for (; i < iterations; ++i) {
        z = abs(z);
        // Branchless descending sort (x=max, y=mid, z=min).
        float sum = z.x + z.y + z.z;
        float mx = max(max(z.x, z.y), z.z);
        float mn = min(min(z.x, z.y), z.z);
        z = float3(mx, sum - mx - mn, mn);

        z = fma(z, scale, negOffsetScaled);
        if (z.z < halfOffsetZn)
            z.z += offsetScaled.z;

        // Optional sphere mapping (guard near-zero r²)
        if (spherify) {
            float r2 = dot(z, z);
            if (r2 > 1e-6f && r2 < 1.0f) {
                float invR2 = 1.0f / r2;
                z *= invR2;
                dr *= invR2;
            }
        }

        if (hasRotation) { z = rot * z; }
        dr = fma(dr, absScale, 1.0f);

        float r2 = dot(z, z);
        UpdateTrapMinR2(trap, trapIter, trapPos, r2, i, colorIterations, z);
    }

    orbit.trap = trap;
    orbit.trapIteration = trapIter;
    orbit.trapPosition = trapPos;
    orbit.finalP = z;
    orbit.iterationsUsed = i;

    float r = fast::length(z);
    return (r - 1.0f) / dr;
}

// Lean distance-only: no orbit tracking, no struct writes.
FORCE_INLINE float DE_MengerSphere_Dist(float3 pos, FormulaParams fp, float3x3 rot, int iterations) {
    float scale  = fp.params[0];
    float3 offset = float3(fp.params[1], fp.params[2], fp.params[3]);
    bool spherify = fp.params[4] > 0.5f;
    float3 offsetScaled = offset * (scale - 1.0f);
    float3 negOffsetScaled = -offsetScaled;
    float halfOffsetZn = -0.5f * offsetScaled.z;
    float absScale = abs(scale);

    float3 z = pos;
    float dr = 1.0f;

    // rot is the identity unless the CPU-computed flag says otherwise (same
    // gate as Kleinian / Mandelbulb): skip the per-iteration matrix multiply.
    const bool hasRotation = hasRot1Precomputed(fp);
    for (int i = 0; i < iterations; ++i) {
        z = abs(z);
        float sum = z.x + z.y + z.z;
        float mx = max(max(z.x, z.y), z.z);
        float mn = min(min(z.x, z.y), z.z);
        z = float3(mx, sum - mx - mn, mn);

        z = fma(z, scale, negOffsetScaled);
        if (z.z < halfOffsetZn)
            z.z += offsetScaled.z;

        if (spherify) {
            float r2 = dot(z, z);
            if (r2 > 1e-6f && r2 < 1.0f) {
                float invR2 = 1.0f / r2;
                z *= invR2;
                dr *= invR2;
            }
        }

        if (hasRotation) { z = rot * z; }
        dr = fma(dr, absScale, 1.0f);
    }

    return (fast::length(z) - 1.0f) / dr;
}

#endif /* DE_MengerSphere_h */
