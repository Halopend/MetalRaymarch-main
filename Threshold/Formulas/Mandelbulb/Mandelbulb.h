//
//  Mandelbulb.h
//  Threshold
//
//  Distance estimator for the Mandelbulb fractal.
//
//  License: N/A (method attribution; no external code license asserted here)
//  Authors: Daniel White and Paul Nylander
//  Found: http://www.skytopia.com/project/fractal/mandelbulb.html
//  params[0]=Power, [1]=Bailout, [2]=DerivBias (DE multiplier for resolution),
//  [4]=PolarRotation (azimuth around the Z polar axis),
//  [5]=CosineForm(bool): measure latitude from the Z axis instead of the XY
//  plane. The pole axis then maps to itself, where the sine form can send it
//  to the equator. Only the shape changes; the derivative is the same.
//  [8]=Julia(bool), [9-11]=JuliaC
//
//  The orbit variant also tracks the 3×3 orbit Jacobian, so the hit normal is
//  Jᵀ·ẑ with no extra distance evaluations. Marching uses the scalar
//  derivative only (the _Dist variant).
//
//  Requires: FractalFormulaCommon.h
//

#ifndef DE_Mandelbulb_h
#define DE_Mandelbulb_h

// When FC_MANDELBULB_POWER is baked via function constants, the compiler
// constant-folds all power multiplications and dead-code-eliminates unused
// branches in fastPowR — giving compile-time-optimized code for each integer power.
#ifdef __METAL_VERSION__
  // Declared in Shaders.metal; available to all included headers.
  // is_function_constant_defined checks at compile time.
  #define MB_POWER_CONST (is_function_constant_defined(FC_MANDELBULB_POWER) ? float(FC_MANDELBULB_POWER) : fp.params[0])
#else
  #define MB_POWER_CONST fp.params[0]
#endif

FORCE_INLINE float DE_Mandelbulb(float3 pos, FormulaParams fp, float3x3 rot,
                                 int iterations, int colorIterations,
                                 thread OrbitData& orbit) {
    float power   = MB_POWER_CONST;
    float bailout = fp.params[1];
    float dBias   = max(fp.params[2], 0.01f);  // Clamp minimum for safety
    float polarRot  = fp.params[4];
    bool  cosine    = fp.params[5] > 0.5f;
    bool  julia     = fp.params[8] > 0.5f;
    float3 juliaC   = float3(fp.params[9], fp.params[10], fp.params[11]);
    // CPU precomputes identity flag — skip the 3x3 matmul when rotation is identity.
    bool applyRot = hasRot1Precomputed(fp);

    float3 z = pos;
    float3 c = julia ? juliaC : pos;
    float dr = 1.0f;
    float r2 = dot(z, z);

    float trap = 1e20f;
    int trapIter = 0;
    float3 trapPos = z;
    int i = 0;
    // Orbit Jacobian dz/dpos for the analytic normal, stored as J / jScale.
    // GetNormal reads only its direction, so it is rescaled to stay in range.
    float3x3 J = float3x3(1.0f);
    float jScale = 1.0f;

    // Precompute bailout² once outside the loop.
    float bailout2 = bailout * bailout;
    // Folds to a constant when FC_MANDELBULB_POWER is baked.
    bool algebraic = isFastIntegerPower(power);
    float polarC;
    float polarS = sincos(polarRot, polarC);
    // Min-distance early exit: once r is tiny we're on/inside the surface.
    // Skipping remaining trig-heavy iterations saves significant ALU at deep zoom.
    const float minR2Exit = 1e-12f;

    for (; i < iterations && r2 < bailout2 && r2 > minR2Exit; ) {
        float invR  = fast::rsqrt(r2 + 1e-6f); // shared 1/r (avoids div-by-zero)

        // Keep the latitude profile centered on both poles. Polar rotation is
        // an azimuthal phase around the Z axis; adding it to theta would bias
        // the recurrence toward one pole and destroy axial symmetry.
        float rn    = fastPowFromR2(r2, power);
        dr = fma(rn * power * invR, dr, 1.0f);
        float sinTheta = clamp11(z.z * invR);
        float2 tn, pn;   // (cos, sin) of the image latitude and of power*phi + polarRot
        if (algebraic) {
            // Integer power: de Moivre on the unit (cos, sin) pairs, no trig.
            // theta = asin(sinTheta) lies in [-pi/2, pi/2], so cos(theta) >= 0.
            float2 th = float2(fast::sqrt(max(1.0f - sinTheta * sinTheta, 0.0f)), sinTheta);
            float xy2 = dot(z.xy, z.xy);
            // atan2(0, 0) == 0, so the exact pole axis maps to (1, 0).
            float2 ph = xy2 > 1e-30f ? z.xy * fast::rsqrt(xy2) : float2(1.0f, 0.0f);
            // Cosine form: the angle from the Z axis is pi/2 - theta, so its
            // (cos, sin) pair is the swapped one, both before and after.
            tn = unitComplexPow(cosine ? th.yx : th, power);
            if (cosine) tn = tn.yx;
            pn = unitComplexMul(unitComplexPow(ph, power), float2(polarC, polarS));
        } else {
            float theta = fast::asin(sinTheta);
            if (cosine) theta = 0.5f * M_PI_F - theta;
            float phi   = fast::atan2(z.y, z.x);
            float cTheta, cPhi;
            float sTheta = sincos(theta * power, cTheta);
            float sPhi   = sincos(fma(phi, power, polarRot), cPhi);
            tn = cosine ? float2(sTheta, cTheta) : float2(cTheta, sTheta);
            pn = float2(cPhi, sPhi);
        }
        // Derivative of the power map in the spherical frame of z (zHat,
        // eTheta, ePhi) and of its image (uR, uTheta, uPhi):
        //   n·rⁿ⁻¹ · (uR zHatᵀ + uTheta eThetaᵀ + (cos nθ / cos θ) · uPhi ePhiᵀ)
        // The last factor is the sideways stretch the scalar `dr` leaves out;
        // it is unbounded at the poles, so cos θ is floored.
        {
            float cosTheta = fast::sqrt(max(1.0f - sinTheta * sinTheta, 0.0f));
            float xy2J = dot(z.xy, z.xy);
            float2 phJ = xy2J > 1e-30f ? z.xy * fast::rsqrt(xy2J) : float2(1.0f, 0.0f);
            float3 zHat = float3(cosTheta * phJ, sinTheta);
            float3 eTheta = float3(-sinTheta * phJ, cosTheta);
            float3 ePhi = float3(-phJ.y, phJ.x, 0.0f);
            float3 uR = float3(tn.x * pn, tn.y);
            float3 uTheta = float3(-tn.y * pn, tn.x);
            float3 uPhi = float3(-pn.y, pn.x, 0.0f) * (tn.x / max(cosTheta, 1e-4f));
            // Row vectors: component j is the dot product with column j of J.
            float3 rowR = zHat * J;
            float3 rowTheta = eTheta * J;
            float3 rowPhi = ePhi * J;
            float stretch = rn * power * invR;
            // + identity (scaled like J) because c is the start point; a Julia
            // constant does not depend on it.
            float own = julia ? 0.0f : jScale;
            J = float3x3(
                stretch * (uR * rowR.x + uTheta * rowTheta.x + uPhi * rowPhi.x) + float3(own, 0.0f, 0.0f),
                stretch * (uR * rowR.y + uTheta * rowTheta.y + uPhi * rowPhi.y) + float3(0.0f, own, 0.0f),
                stretch * (uR * rowR.z + uTheta * rowTheta.z + uPhi * rowPhi.z) + float3(0.0f, 0.0f, own));
            if (applyRot) J = rot * J;
            float jNorm = length(J[0]) + length(J[1]) + length(J[2]);
            if (jNorm > 1e12f) {
                float shrink = 1.0f / jNorm;
                J = shrink * J;
                jScale *= shrink;
            }
        }
        z = rn * float3(tn.x * pn, tn.y) + c;
        if (applyRot) z = rot * z;

        r2 = dot(z, z);

        UpdateTrapMinR2(trap, trapIter, trapPos, r2, i, colorIterations, z);
        ++i;
    }

    orbit.trap = trap;
    orbit.trapIteration = trapIter;
    orbit.trapPosition = trapPos;
    orbit.finalP = z;
    orbit.iterationsUsed = i;
    orbit.jacobian = J;
    // Extreme Power × Bailout can overflow one step; then GetNormal falls back
    // to its distance probes.
    float jCheck = length(J[0]) + length(J[1]) + length(J[2]);
    orbit.hasJacobian = jCheck > 0.0f && jCheck < 1e30f;

    // dBias acts as a DE multiplier: <1 = shorter, safer steps, >1 = longer steps that can skip detail.
    // The additive bias in the loop is fixed at 1.0 for numerical stability;
    // dBias scales the final result for user-controllable resolution.
    float r = fast::sqrt(r2);
    float safeR = max(r, 1e-6f);  // Prevent log2(~0) → -∞
    float de = dBias * 0.5f * safeR * fast::log2(safeR) / max(dr, kEpsLen) * kLn2;
    // Cap far-field step to distance-to-inner-bailout-sphere.
    // Using 90% of bailout keeps a minimum cap of bailout*0.1 at the boundary,
    // preventing the false surface that `r - bailout → 0` would create.
    // Thin Julia features near the boundary are preserved because when a surface
    // IS nearby, the computed DE is already smaller than the cap (min is a no-op).
    if (r > bailout) {
        de = min(de, r - bailout * 0.9f);
    }
    return de;
}

// Lean distance-only: no orbit tracking, no struct writes.
FORCE_INLINE float DE_Mandelbulb_Dist(float3 pos, FormulaParams fp, float3x3 rot, int iterations) {
    float power   = MB_POWER_CONST;
    float bailout = fp.params[1];
    float bailout2 = bailout * bailout;
    float dBias   = max(fp.params[2], 0.01f);  // Clamp minimum for safety
    float polarRot  = fp.params[4];
    bool  cosine    = fp.params[5] > 0.5f;
    bool  julia     = fp.params[8] > 0.5f;
    float3 juliaC   = float3(fp.params[9], fp.params[10], fp.params[11]);
    bool applyRot = hasRot1Precomputed(fp);

    float3 z = pos;
    float3 c = julia ? juliaC : pos;
    float dr = 1.0f;
    float r2 = dot(z, z);

    // Folds to a constant when FC_MANDELBULB_POWER is baked.
    bool algebraic = isFastIntegerPower(power);
    float polarC;
    float polarS = sincos(polarRot, polarC);
    // Min-distance early exit: once r is tiny we're on/inside the surface.
    const float minR2Exit = 1e-12f;

    for (int i = 0; i < iterations && r2 < bailout2 && r2 > minR2Exit; ++i) {
        float invR  = fast::rsqrt(r2 + 1e-6f);
        float rn    = fastPowFromR2(r2, power);
        dr = fma(rn * power * invR, dr, 1.0f);
        float sinTheta = clamp11(z.z * invR);
        float2 tn, pn;   // (cos, sin) of the image latitude and of power*phi + polarRot
        if (algebraic) {
            // Integer power: de Moivre on the unit (cos, sin) pairs, no trig.
            // theta = asin(sinTheta) lies in [-pi/2, pi/2], so cos(theta) >= 0.
            float2 th = float2(fast::sqrt(max(1.0f - sinTheta * sinTheta, 0.0f)), sinTheta);
            float xy2 = dot(z.xy, z.xy);
            // atan2(0, 0) == 0, so the exact pole axis maps to (1, 0).
            float2 ph = xy2 > 1e-30f ? z.xy * fast::rsqrt(xy2) : float2(1.0f, 0.0f);
            // Cosine form: the angle from the Z axis is pi/2 - theta, so its
            // (cos, sin) pair is the swapped one, both before and after.
            tn = unitComplexPow(cosine ? th.yx : th, power);
            if (cosine) tn = tn.yx;
            pn = unitComplexMul(unitComplexPow(ph, power), float2(polarC, polarS));
        } else {
            float theta = fast::asin(sinTheta);
            if (cosine) theta = 0.5f * M_PI_F - theta;
            float phi   = fast::atan2(z.y, z.x);
            float cTheta, cPhi;
            float sTheta = sincos(theta * power, cTheta);
            float sPhi   = sincos(fma(phi, power, polarRot), cPhi);
            tn = cosine ? float2(sTheta, cTheta) : float2(cTheta, sTheta);
            pn = float2(cPhi, sPhi);
        }
        z = rn * float3(tn.x * pn, tn.y) + c;
        if (applyRot) z = rot * z;
        r2 = dot(z, z);
    }

    float r = fast::sqrt(r2);
    float safeR = max(r, 1e-6f);  // Prevent log2(~0) → -∞
    float de = dBias * 0.5f * safeR * fast::log2(safeR) / max(dr, kEpsLen) * kLn2;
    // Cap far-field step to distance-to-inner-bailout-sphere (see full DE above).
    if (r > bailout) {
        de = min(de, r - bailout * 0.9f);
    }
    return de;
}

#endif /* DE_Mandelbulb_h */
