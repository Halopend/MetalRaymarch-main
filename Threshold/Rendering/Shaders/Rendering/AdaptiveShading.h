// Called by lane 0 only. Publication and the following barrier stay in the kernel.
FORCE_INLINE half2 evaluateAdaptiveSharedShadow(bool didHit, float3 p, float3 spot,
    float3 sunDir, FractalParams params, int shadowIterations,
    constant TileUniforms& uniforms) {
    if (!didHit || uniforms.surfaceEffect.mode != 0) return half2(1.0h);
    return half2(
        half(Shadow(p, spot, 0.8, params, shadowIterations,
                    uniforms.fractalType, uniforms.formulaParams, uniforms.shadowsEnabled != 0)),
        half(Shadow(p, sunDir, 0.8, params, shadowIterations,
                    uniforms.fractalType, uniforms.formulaParams, uniforms.shadowsEnabled != 0)));
}

FORCE_INLINE half3 shadeAdaptiveHit(float3 p, float3 nor, float3 marchOrigin,
    float3 marchDir, OrbitCache hitCache, FractalParams fractalParams,
    int lodIterations, constant TileUniforms& uniforms, float3 spot, float atten,
    bool shareShadows, half sharedSpot, half sharedSun, bool sharedShadowAvailable) {
    if (uniforms.surfaceEffect.mode != 0) {
        return ShadeSurfaceEffect(p, nor, -marchDir,
                uniforms.surfaceEffect.useSceneColors != 0 ? ColourWithScheme(p, 1.0, uniforms.minDistance,
                    uniforms.fractalScale, uniforms.foldingLimit, uniforms.sphereRadius,
                    int(uniforms.colorIterations), uniforms.colorMix, uniforms.colorScheme, hitCache) : half3(0),
                uniforms.precomputedLighting, uniforms.time, uniforms.surfaceEffect);
    }
    half3 col;
    int fractalType = uniforms.fractalType;
    float3 sunDir = uniforms.precomputedLighting.sunDir;
    float sunDiffuseScale = uniforms.precomputedLighting.sunDiffuseScale;
    float lightIntensity = uniforms.precomputedLighting.lightIntensity;
    int shadowIterations = ReducedSecondaryIterations(lodIterations, fractalType, true);
    half shaSpot = 1.0h;
    half shaSun = 1.0h;
    if (shareShadows && sharedShadowAvailable) {
        // Accept thread 0's broadcast shadow for the tile.
        shaSpot = sharedSpot;
        shaSun = sharedSun;
    } else {
        // Shadows not shared (soft lighting), OR this tile's thread 0 missed →
        // pay the per-lane Shadow so silhouette tiles aren't flatly lit.
        FractalParams shadowParams = makeAdaptiveFractalParams(uniforms, marchOrigin);
        shaSpot = needsLightShadow(spot, nor, lightIntensity)
                    ? half(Shadow(p, spot, 0.8, shadowParams, shadowIterations, fractalType, uniforms.formulaParams, uniforms.shadowsEnabled != 0)) : 1.0h;
        shaSun = needsLightShadow(sunDir, nor, sunDiffuseScale)
                    ? half(Shadow(p, sunDir, 0.8, shadowParams, shadowIterations, fractalType, uniforms.formulaParams, uniforms.shadowsEnabled != 0)) : 1.0h;
    }

    col = ColourWithScheme(p, 1.0, uniforms.minDistance, uniforms.fractalScale,
                uniforms.foldingLimit, uniforms.sphereRadius, int(uniforms.colorIterations),
                uniforms.colorMix, uniforms.colorScheme, hitCache);

    float3 V = -marchDir;
    half roomAmb = 1.0h;
    if (uniforms.boundToSpaceMode != 0 && uniforms.boundAmbientStrength > 0.001f) {
        roomAmb = roomAmbientOcclusion(p, nor, uniforms.modelToBoundSpaceMatrix,
                                       uniforms.boundSpaceSize,
                                       uniforms.boundToSpaceMode, uniforms.boundAmbientStrength);
    }
    col = ShadeSurface(p, nor, V, spot, atten, sunDir, sunDiffuseScale, lightIntensity,
                        uniforms.precomputedLighting.specPower, shaSpot, shaSun, col,
                        uniforms.colorScheme, fractalParams,
                        lodIterations, fractalType, uniforms.formulaParams, roomAmb);
    return col;
}
