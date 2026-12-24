// One implementation used by native dispatch and portable context-ABI formulas.
#ifndef DE_Mandelbox_h
#define DE_Mandelbox_h
FORCE_INLINE float MandelboxDistance(float3 pos, FormulaEvaluationContext params, int iterations)
{
    float4 p = float4(pos, 1.0);
    float4 p0 = p;

    float invSphereRadiusSq = 1.0f / params.sphereRadiusSq;
    const float foldingLimit = params.foldingLimit;

    // When FC_FRACTAL_ITERATIONS is defined, this becomes a compile-time constant
    // and the compiler will automatically unroll the loop.
    const int loopCount = iterations;

    if (FC_SPHERE_PROJECTION_ON && params.sphereProjBlend > 0.0f) {
        for (int i = 0; i < loopCount; i++) {
            MAP_ITERATION_PROJ(p, p0, foldingLimit, params, invSphereRadiusSq, params.sphereProjBlend, params.sphereProjRadius);
        }
    } else {
        for (int i = 0; i < loopCount; i++) {
            MAP_ITERATION_BASIC(p, p0, foldingLimit, params, invSphereRadiusSq);
        }
    }

    // Final distance estimate
    float d = (length(p.xyz) - params.absScalem1) / p.w - params.absScalePow;


    return d;
}

FORCE_INLINE float MandelboxContinuous(float3 pos, FormulaEvaluationContext params, float fractionalIterations)
{
    int itersFloor = int(fractionalIterations);
    float frac = fractionalIterations - float(itersFloor);
    itersFloor = max(itersFloor, 1);

    half4 p = half4(half3(pos), 1.0h);
    half4 p0 = p;

    half hFold = half(params.foldingLimit);
    half4 hScale = half4(params.scale);
    half hSphRSq = half(params.sphereRadiusSq);
    half hInvSphRSq = 1.0h / hSphRSq;
    // Coarse pass must mirror the fine Map's sphere projection, else the
    // over-relaxed marcher seeds startT from the un-projected (box) silhouette
    // and tunnels through the projected surface.
    bool useProj = FC_SPHERE_PROJECTION_ON && params.sphereProjBlend > 0.0f;
    half hProjBlend = half(params.sphereProjBlend);
    half hProjRadius = half(params.sphereProjRadius);

    // Run floor(N) iterations
    if (useProj) {
        for (int i = 0; i < itersFloor; i++) {
            MAP_ITERATION_HALF_PROJ(p, p0, hFold, hScale, hSphRSq, hInvSphRSq, hProjBlend, hProjRadius);
        }
    } else {
        for (int i = 0; i < itersFloor; i++) {
            MAP_ITERATION_HALF(p, p0, hFold, hScale, hSphRSq, hInvSphRSq);
        }
    }

    // Distance after floor(N) iterations
    float dFloor = (length(float3(p.xyz)) - params.absScalem1) / float(p.w) - params.absScalePow;

    // If fractional part is negligible, skip the extra iteration
    if (frac < 0.01f) {

        return dFloor;
    }

    // Run one more iteration for ceil(N)
    if (useProj) {
        MAP_ITERATION_HALF_PROJ(p, p0, hFold, hScale, hSphRSq, hInvSphRSq, hProjBlend, hProjRadius);
    } else {
        MAP_ITERATION_HALF(p, p0, hFold, hScale, hSphRSq, hInvSphRSq);
    }
    float dCeil = (length(float3(p.xyz)) - params.absScalem1) / float(p.w) - params.absScalePow;

    // Smooth interpolation between floor and ceil distance estimates
    float d = mix(dFloor, dCeil, frac);


    return d;
}

FORCE_INLINE float MandelboxOrbit(float3 pos, FormulaEvaluationContext params,
                                     int iterations, int colorIterations, thread OrbitData& cache)
{
    float4 p = float4(pos, 1.0);
    float4 p0 = p;

    float invSphereRadiusSq = 1.0f / params.sphereRadiusSq;

    const float foldingLimit = params.foldingLimit;
    float trap = 1.0f;
    int trapIter = 0;
    float3 trapPos = pos;

    // Analytic Jacobian for zero-cost normals
    float3x3 J = float3x3(1.0f);

    // min(max()) rather than clamp: see ShaderConfig.h on reversed limits.
    const int loopCount = iterations;
    // Limit trap sampling independently of the geometry/Jacobian evaluation.
    const int trapIterations = clamp(colorIterations, 0, loopCount);

    // Sphere projection alters the fold result, so the analytic Jacobian below no
    // longer matches the (projected) distance field. When it's active we run a
    // projection-aware loop without Jacobian accumulation and flag the cache so
    // GetNormal falls back to finite differences over THIS now-projected map —
    // keeping normals/colors consistent with the rendered silhouette. The
    // no-projection path is byte-for-byte unchanged (same Jacobian, zero cost).
    bool useProj = FC_SPHERE_PROJECTION_ON && params.sphereProjBlend > 0.0f;
    if (useProj) {
        float projBlend = params.sphereProjBlend;
        float projRadius = params.sphereProjRadius;
        for (int i = 0; i < loopCount; i++) {
            p.xyz = fma(min(max(p.xyz, -foldingLimit), foldingLimit), float3(2.0), -p.xyz);
            float r2 = dot(p.xyz, p.xyz);
            if (i < trapIterations && r2 < trap) { trap = r2; trapIter = i; trapPos = p.xyz; }
            float t = min(max(1.0f / max(r2, params.sphereRadiusSq), 1.0f), invSphereRadiusSq);
            p *= t;
            p.xyz = mix(p.xyz, mapProjectToSphere(p.xyz, projRadius), projBlend);
            p = fma(p, params.scale, p0);
        }
    } else {
        for (int i = 0; i < loopCount; i++) {
            // --- Box fold with Jacobian ---
            float3 pOld = p.xyz;
            p.xyz = fma(min(max(p.xyz, -foldingLimit), foldingLimit), float3(2.0), -p.xyz);

            float3 boxDiag = select(float3(-1.0f), float3(1.0f),
                                   abs(pOld.xyz) < float3(foldingLimit));
            J[0] *= boxDiag;
            J[1] *= boxDiag;
            J[2] *= boxDiag;

            // --- Sphere fold with Jacobian ---
            float r2 = dot(p.xyz, p.xyz);
            if (i < trapIterations && r2 < trap) { trap = r2; trapIter = i; trapPos = p.xyz; }

            float t = min(max(1.0f / max(r2, params.sphereRadiusSq), 1.0f), invSphereRadiusSq);

            J *= t;

            // --- Scale + translate with Jacobian (t folded into the scale) ---
            float s = params.scale.x;
            float2 ts = t * params.scale.xw;
            p = fma(p, ts.xxxy, p0);
            J = s * J;
            J[0][0] += 1.0f;
            J[1][1] += 1.0f;
            J[2][2] += 1.0f;
        }
    }

    float d = (length(p.xyz) - params.absScalem1) / p.w - params.absScalePow;



    cache.finalP = p.xyz;
    cache.derivativeW = p.w;
    cache.trap = trap;
    cache.iterationsUsed = loopCount;
    cache.trapIteration = trapIter;
    cache.trapPosition = trapPos;
    cache.jacobian = J;
    cache.hasJacobian = !useProj;

    return d;
}

FORCE_INLINE float DE_Mandelbox_Dist(float3 pos, FormulaParams fp, float3x3 rot,
                                    int iterations, FormulaEvaluationContext context) {
    return context.fractional
        ? MandelboxContinuous(pos, context, context.fractionalIterations)
        : MandelboxDistance(pos, context, iterations);
}
FORCE_INLINE float DE_Mandelbox(float3 pos, FormulaParams fp, float3x3 rot,
                               int iterations, int colorIterations, thread OrbitData& orbit,
                               FormulaEvaluationContext context) {
    return MandelboxOrbit(pos, context, iterations, colorIterations, orbit);
}
#endif /* DE_Mandelbox_h */
