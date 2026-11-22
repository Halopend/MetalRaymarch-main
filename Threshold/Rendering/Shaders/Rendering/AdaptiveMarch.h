FORCE_INLINE SceneResult marchAdaptiveRay(AdaptiveRayContext ray,
    constant TileUniforms& uniforms, FractalParams fractalParams) {
    float3 marchOrigin = ray.origin;
    float3 marchDir = ray.marchDirection;
    float2 pixelCenter = ray.pixelCenter;
    int lodIterations = ray.iterations;
    int maxSteps = ray.maxSteps;
    int fractalType = uniforms.fractalType;
    // Each ray starts at its own near bound and marches the current scene.
    SceneResult sceneResult;
    // Bound to Space: clip the march to the room's interval along this ray
    // (start raised to room entry, budget capped at room exit). Rays that
    // never cross the room volume skip the march entirely. A no-op while
    // boundToSpaceMode == 0.
    float marchStartT = -1.0f;
    float marchEndT = uniforms.maxViewDistance;
    if (!clampMarchToSpaceBounds(marchOrigin, marchDir, uniforms.modelToBoundSpaceMatrix,
                                 uniforms.boundSpaceSize, uniforms.boundToSpaceMode,
                                 marchStartT, marchEndT)) {
        sceneResult.distGlow = float2(kRayMissThreshold + 100.0, 0.0);
        sceneResult.cache = makeEmptyOrbitCache();
        sceneResult.steps = 0;
    } else {
        sceneResult = SceneWithCache(marchOrigin, marchDir, pixelCenter, 1.0, maxSteps,
                         uniforms.glowIntensity, fractalParams, lodIterations, uniforms.time, fractalType, uniforms.formulaParams, int(uniforms.colorIterations), boundingCullSphereRadius(uniforms.boundingSphereRadius, uniforms.boundingShapeType), uniforms.boundingShapeCenter, uniforms.stepMultiplier, marchEndT, uniforms.smartAdvanceEnabled != 0, uniforms.marchEpsilonScale, uniforms.precomputedFractal.deOmegaCap, uniforms.precomputedFractal.deHitThresholdScale, uniforms.precomputedFractal.deStartDistance, uniforms.coneMarchScale, uniforms.distanceLODFalloff, marchStartT);
    }

    // Reclassify any overshoot beyond the room as a miss. The 1 cm tolerance
    // keeps clipped surfaces from breaking up along the boundary.
    if (uniforms.boundToSpaceMode != 0 && sceneResult.distGlow.x < kRayMissThreshold) {
        float3 hitModel = marchOrigin + sceneResult.distGlow.x * marchDir;
        if (spaceBoundsDistance(hitModel, uniforms.modelToBoundSpaceMatrix,
                                uniforms.boundSpaceSize, uniforms.boundToSpaceMode) > 0.01f) {
            sceneResult.distGlow.x = kRayMissThreshold + 100.0f;
        }
    }

    // Bounding Shape: reclassify hits outside the selected shape as misses (hard
    // clip). The compute tile path has no per-hit edge fade like the fragment
    // path, so this reclassify IS the shape's silhouette on visionOS — without it
    // only the sphere-shaped ray-skip above was ever visible. The cull sphere is
    // inflated to enclose the shape, so real shape hits survive the march to here.
    if (uniforms.boundingSphereRadius > 0.0f && sceneResult.distGlow.x < kRayMissThreshold) {
        float3 hitModel = marchOrigin + sceneResult.distGlow.x * marchDir;
        float shapeDist = safetyBubbleDistance(hitModel, uniforms.boundingShapeCenter, uniforms.boundingSphereRadius, uniforms.boundingShapeType);
        if (shapeDist > 0.0f) {
            sceneResult.distGlow.x = kRayMissThreshold + 100.0f;
        }
    }

    return sceneResult;
}
