//
//  QuaternionJulia.h
//  Threshold
//
//  Distance estimator for the Quaternion Julia set fractal.
//
//  License: N/A (paper/method attribution; no external code license asserted here)
//  Authors: Alan Norton (quaternion Julia sets); John Hart, Daniel Sandin,
//           and Louis Kauffman (distance-estimated rendering)
//  Found: https://www.evl.uic.edu/hypercomplex/html/book/rtqjs.pdf
//  params[0-3]=C(x,y,z,w), [4]=Threshold
//
//  Requires: FractalFormulaCommon.h
//

#ifndef DE_QuaternionJulia_h
#define DE_QuaternionJulia_h

FORCE_INLINE float DE_QuaternionJulia(float3 pos, FormulaParams fp, float3x3 rot,
                                      int iterations, int colorIterations,
                                     thread OrbitData& orbit) {
    float4 c = float4(fp.params[0], fp.params[1], fp.params[2], fp.params[3]);
    float threshold = fp.params[4];

    // q = quaternion (x,y,z,w), start at (pos, 0)
    float4 q = float4(pos, 0.0f);
    float r2 = dot(q, q);
    // Only |dq| is ever used and the quaternion norm is multiplicative, so the
    // derivative is tracked as the scalar |dq|^2: |2 q dq|^2 = 4 |q|^2 |dq|^2.
    float dr2 = 1.0f;
    float trap = 1e20f;
    int trapIter = 0;
    float3 trapPos = pos;
    int i = 0;

    for (; i < iterations; ++i) {
        dr2 = min(dr2 * (4.0f * r2), 1e30f);

        // q = q*q + c (quaternion squaring)
        // q² = (x² - |yzw|², 2x·yzw): share the 2x factor across three lanes.
        float x2 = q.x + q.x;
        q = float4(q.x*q.x - dot(q.yzw, q.yzw), x2 * q.yzw) + c;

        r2 = dot(q, q);
        UpdateTrapMinR2(trap, trapIter, trapPos, r2, i, colorIterations, q.xyz);

        if (r2 > threshold) break;
    }

    orbit.trap = trap;
    orbit.trapIteration = trapIter;
    orbit.trapPosition = trapPos;
    orbit.finalP = q.xyz;
    orbit.iterationsUsed = i;

    float safeR2 = max(r2, 1e-12f);  // (1e-6)^2, prevents log(~0)
    // 0.5 r log(r) / |dq| == 0.25 sqrt(r2) log(r2) rsqrt(|dq|^2)
    return 0.25f * fast::sqrt(safeR2) * fast::log(safeR2)
         * fast::rsqrt(max(dr2, kEpsLen * kEpsLen));
}

// Lean distance-only: no orbit tracking, no struct writes.
FORCE_INLINE float DE_QuaternionJulia_Dist(float3 pos, FormulaParams fp, float3x3 rot, int iterations) {
    float4 c = float4(fp.params[0], fp.params[1], fp.params[2], fp.params[3]);
    float threshold = fp.params[4];

    float4 q = float4(pos, 0.0f);
    float r2 = dot(q, q);
    // Only |dq| is ever used and the quaternion norm is multiplicative, so the
    // derivative is tracked as the scalar |dq|^2: |2 q dq|^2 = 4 |q|^2 |dq|^2.
    float dr2 = 1.0f;

    for (int i = 0; i < iterations; ++i) {
        dr2 = min(dr2 * (4.0f * r2), 1e30f);

        // q² = (x² - |yzw|², 2x·yzw): share the 2x factor across three lanes.
        float x2 = q.x + q.x;
        q = float4(q.x*q.x - dot(q.yzw, q.yzw), x2 * q.yzw) + c;

        r2 = dot(q, q);
        if (r2 > threshold) break;
    }

    float safeR2 = max(r2, 1e-12f);  // (1e-6)^2, prevents log(~0)
    // 0.5 r log(r) / |dq| == 0.25 sqrt(r2) log(r2) rsqrt(|dq|^2)
    return 0.25f * fast::sqrt(safeR2) * fast::log(safeR2)
         * fast::rsqrt(max(dr2, kEpsLen * kEpsLen));
}

#endif /* DE_QuaternionJulia_h */
