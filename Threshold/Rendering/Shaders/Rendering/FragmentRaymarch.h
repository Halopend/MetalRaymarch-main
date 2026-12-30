// Shared fragment body for Mandelbox rendering

// Raymarch Heatmap colour for a ray that used `fraction` of its step budget:
// dark blue (few steps) through green and yellow to red (most of the budget).
// Polynomial fit of the Turbo colour map (Mikhailov, Google AI, 2019).
FORCE_INLINE float3 marchHeatmapColor(float fraction)
{
    const float x = saturate(fraction);
    const float4 v4 = float4(1.0f, x, x * x, x * x * x);
    const float2 v2 = v4.zw * v4.z;
    return saturate(float3(
        dot(v4, float4(0.13572138f, 4.61539260f, -42.66032258f, 132.13108234f)) + dot(v2, float2(-152.94239396f, 59.28637943f)),
        dot(v4, float4(0.09140261f, 2.19418839f, 4.84296658f, -14.18503333f)) + dot(v2, float2(4.27729857f, 2.82956604f)),
        dot(v4, float4(0.10667330f, 12.64194608f, -60.58204836f, 110.36276771f)) + dot(v2, float2(-89.90310912f, 27.34824973f))));
}

inline FragmentOutput fragmentMain(ColorInOut in,
                                   constant Uniforms& uniforms,
                                   float2 fragCoord,
                                   float time,
                                   device atomic_uint* benchCounters = nullptr,
                                   bool reversedDepth = true,
                                   float warmStartT = -1.0f,
                                   thread MarchGuideSample* guideSample = nullptr,
                                   float guideFootprintPerDist = -1.0f)
{
    FragmentOutput output;

    float3 cameraPos = (uniforms.inverseModelViewMatrix * float4(0,0,0,1)).xyz;
    float3 rd = normalize(in.modelPos - cameraPos);

    // === Get fractal type and parameters ===
    int fractalType = SCENE_PARAM(uniforms, fractalType);
    float quality = 1.0;
    int lodIterations = max(int(SCENE_PARAM(uniforms, fractalIterations)), 2);
    int maxSteps = SCENE_PARAM(uniforms, maxRaySteps);
    // Frame-uniform march toggles, baked per scene pipeline when defined.
    const bool smartAdvance = is_function_constant_defined(FC_SMART_ADVANCE)
        ? FC_SMART_ADVANCE : (SCENE_PARAM(uniforms, smartAdvanceEnabled) != 0);
    const bool coneCoverageAA = is_function_constant_defined(FC_CONE_COVERAGE_AA)
        ? FC_CONE_COVERAGE_AA : (uniforms.coneCoverageAAEnabled != 0);

    // Shading that draws the march's samples: atmospheres that read the step
    // count (Iteration Glow), and glow, which adds a term at every sample.
    const bool continuousSteps = SCENE_PARAM(uniforms, atmosphereEffect).readsSteps != 0
        || SCENE_PARAM(uniforms, glowIntensity) > 0.0f;

    float3 marchOrigin = cameraPos;
    float3 marchDir = rd;
    applySphericalInversionRay(marchOrigin, marchDir, SCENE_PARAM(uniforms, sphericalInversionMode), SCENE_PARAM(uniforms, sphericalInversionRadius));

    // Use precomputed fractal params (powr() and divisions done on CPU)
    FractalParams fractalParams = makeFractalParamsFromPrecomputed(
        SCENE_PARAM(uniforms, precomputedFractal),
        SCENE_PARAM(uniforms, minDistance),
        marchOrigin, SCENE_PARAM(uniforms, safetyBubbleRadius), SCENE_PARAM(uniforms, safetyBubbleEnabled), SCENE_PARAM(uniforms, safetyBubbleShape), SCENE_PARAM(uniforms, safetyBubbleFadeEnabled), SCENE_PARAM(uniforms, safetyBubbleFadeWidth), SCENE_PARAM(uniforms, safetyBubbleStrength), SCENE_PARAM(uniforms, sphereProjectionBlend), SCENE_PARAM(uniforms, sphereProjectionRadius), SCENE_PARAM(uniforms, spaceWarpStrength), SCENE_PARAM(uniforms, spaceWarpParam1), SCENE_PARAM(uniforms, spaceWarpParam2), SCENE_PARAM(uniforms, spaceWarpParam3), SCENE_PARAM(uniforms, spaceWarpAxis), uniforms.spaceWarpStack.ops, bakedWarpCount(uniforms.spaceWarpStack.count),
        &uniforms.sceneFields,
        &uniforms.handField);

    const bool warpedPrimitive = isAnalyticPrimitiveType(fractalType)
        && (fractalParams.spaceWarpCount > 0 || primitiveRepeatActive(fractalType, fractalParams));
    half3 col = half3(0.0h);
    float2 ret;
    OrbitCache hitCache = makeEmptyOrbitCache();
    // Bounding Fog: 1 = untouched; falls toward 0 as the hit point approaches
    // the bounding-shape boundary (soft fade instead of the hard sphere clip).
    half boundFade = 1.0h;

    SceneResult sceneResult;
    {
        // Bound to Space: clip the march to the room's interval along this ray
        // (start raised to room entry, budget capped at room exit). Rays that
        // never cross the room volume skip the march entirely. A no-op while
        // boundToSpaceMode == 0.
        float marchStartT = -1.0f;
        float marchEndT = SCENE_PARAM(uniforms, maxViewDistance);
        if (!clampMarchToSpaceBounds(marchOrigin, marchDir, uniforms.modelToBoundSpaceMatrix,
                                     SCENE_PARAM(uniforms, boundSpaceSize), SCENE_PARAM(uniforms, boundToSpaceMode),
                                     marchStartT, marchEndT)
            // Bounding Shape: same clip against the flat-faced shapes, so the
            // march starts on the shape's face instead of the cull sphere.
            || !clampMarchToBoundingShape(marchOrigin, marchDir, SCENE_PARAM(uniforms, boundingShapeCenter),
                                          SCENE_PARAM(uniforms, boundingSphereRadius), SCENE_PARAM(uniforms, boundingShapeType),
                                          marchStartT, marchEndT)) {
            sceneResult.distGlow = float2(kRayMissThreshold + 100.0, 0.0);
            sceneResult.cache = makeEmptyOrbitCache();
            sceneResult.steps = 0;
        } else {
            // Live fragment rendering keeps the authored iteration count at all
            // distances. A literal zero folds out the legacy LOD in this inline march.
            sceneResult = SceneWithCache(marchOrigin, marchDir, fragCoord, quality, maxSteps, SCENE_PARAM(uniforms, glowIntensity), fractalParams, lodIterations, time, fractalType, SCENE_PARAM(uniforms, formulaParams), int(SCENE_PARAM(uniforms, colorIterations)), boundingCullSphereRadius(SCENE_PARAM(uniforms, boundingSphereRadius), SCENE_PARAM(uniforms, boundingShapeType)), SCENE_PARAM(uniforms, boundingShapeCenter), SCENE_PARAM(uniforms, stepMultiplier), marchEndT, smartAdvance, SCENE_PARAM(uniforms, marchEpsilonScale), SCENE_PARAM(uniforms, precomputedFractal).deOmegaCap, SCENE_PARAM(uniforms, precomputedFractal).deHitThresholdScale, SCENE_PARAM(uniforms, precomputedFractal).deStartDistance, SCENE_PARAM(uniforms, coneMarchScale), marchStartT, coneCoverageAA ? 1 : 0, uniforms.pixelFootprintPerDist, warmStartT, guideFootprintPerDist, warpedPrimitive, continuousSteps);
        }
    }
    if (guideSample != nullptr) {
        guideSample->clearT = sceneResult.clearT;
        // Distance field at the camera: everything within it is open.
        if (guideSample->sampleCameraClearance) {
            guideSample->cameraClearance = MapUnified(marchOrigin, fractalParams, lodIterations, fractalType, SCENE_PARAM(uniforms, formulaParams));
        }
    }
    ret = sceneResult.distGlow;
    hitCache = sceneResult.cache;

    // Bound to Space: reclassify hits outside the room as misses. The clamped
    // march can overshoot a boundary by a step. The 1cm tolerance keeps hits
    // sliced open right at a wall from speckling into misses.
    if (SCENE_PARAM(uniforms, boundToSpaceMode) != 0 && ret.x < kRayMissThreshold) {
        float3 hitModel = marchOrigin + ret.x * marchDir;
        if (spaceBoundsDistance(hitModel, uniforms.modelToBoundSpaceMatrix,
                                SCENE_PARAM(uniforms, boundSpaceSize), SCENE_PARAM(uniforms, boundToSpaceMode)) > 0.01f) {
            ret.x = kRayMissThreshold + 100.0;
        }
    }

    // Benchmark: accumulate fine-march iterations for converged (hit) rays so the
    // CPU can read back an average steps-to-converge. No-op unless a sweep armed
    // the counter (benchCollectSteps) and bound the buffer.
    if (SCENE_PARAM(uniforms, benchCollectSteps) != 0 && benchCounters != nullptr && ret.x < kRayMissThreshold) {
        atomic_fetch_add_explicit(&benchCounters[0], (uint)max(sceneResult.steps, 0), memory_order_relaxed);
        atomic_fetch_add_explicit(&benchCounters[1], 1u, memory_order_relaxed);
    }
    // Mode 2 (Mac harness, THRESHOLD_BENCHMARK_ALL_STEPS): also every ray's
    // steps, hit or not, into words 2 and 3, and the rays that marched and
    // missed into 4 and 5. Needs the six-word buffer.
    if (SCENE_PARAM(uniforms, benchCollectSteps) >= 2 && benchCounters != nullptr) {
        // Primary-march distance evaluations: a hit's loop index is one short.
        uint steps = (uint)max(sceneResult.steps, 0) + (ret.x < kRayMissThreshold ? 1u : 0u);
        atomic_fetch_add_explicit(&benchCounters[2], steps, memory_order_relaxed);
        atomic_fetch_add_explicit(&benchCounters[3], 1u, memory_order_relaxed);
        if (ret.x >= kRayMissThreshold && steps > 0u) {
            atomic_fetch_add_explicit(&benchCounters[4], steps, memory_order_relaxed);
            atomic_fetch_add_explicit(&benchCounters[5], 1u, memory_order_relaxed);
        }
    }

    // Cone-coverage AA: a ray that missed but whose footprint grazed a surface
    // shades the recorded edge sample and composites it over the background by its
    // coverage (see the fog step below). edgeAA is frame-uniform-gated so it stays
    // coherent; sceneResult.edgeCoverage is 0 unless the feature actually ran.
    bool edgeAA = coneCoverageAA && (ret.x >= kRayMissThreshold)
                  && (sceneResult.edgeCoverage > 0.0f);
    float hitDist = edgeAA ? sceneResult.edgeT : ret.x;

    if (ret.x < kRayMissThreshold || edgeAA)
    {
        // Compute hit position and clip-space depth once (used for depth output and debug visualization)
        float3 p = edgeAA ? sceneResult.edgePos : fma(marchDir, float3(ret.x), marchOrigin);
        // Ordinary rays start at the eye. Project their camera-relative
        // displacement directly to avoid cancellation against the translation
        // at high magnification. Inverted rays can have a different origin.
        float nearScale = marchNearScale(SCENE_PARAM(uniforms, marchEpsilonScale));
        float4 eyePos;
        if (nearScale < 1.0f && SCENE_PARAM(uniforms, sphericalInversionMode) == 0) {
            eyePos = float4((uniforms.modelViewMatrix * float4(rd * hitDist, 0.0f)).xyz, 1.0f);
        } else {
            eyePos = uniforms.modelViewMatrix * float4(p, 1.0f);
        }
        float4 clipPos = uniforms.projectionMatrix * eyePos;
        float depth = encodeDepthFromClip(clipPos);
        output.depth = depth;

        // Benchmark-only shading ablation for perf dissection. The harness sets
        // uniforms.benchAblate >= 10 via THRESHOLD_BENCHMARK_ABLATE; it is
        // 0 in normal use and the branch is frame-uniform (no divergence):
        //   10 = flat hits (skip normals + shadows + colour + shade)
        //   11 = skip ColourWithScheme    12 = skip Shadow marches
        //   13 = skip GetNormal (view-facing fake normal)
        const uint benchAblate = SCENE_PARAM(uniforms, benchAblate) >= 10 ? SCENE_PARAM(uniforms, benchAblate) : 0;
        if (benchAblate == 10) {
            col = half3(0.6h, 0.6h, 0.6h);
        } else {
        float3 nor = (benchAblate == 13) ? -marchDir
                   : GetNormal(p, hitDist, fractalParams, lodIterations, fractalType,
                               SCENE_PARAM(uniforms, formulaParams), hitCache, uniforms.pixelFootprintPerDist, nearScale);

        // Scheme colour of the hit, evaluated once for whichever shading path
        // consumes it (a surface effect only when it asks for scene colours).
        const bool surfaceEffectActive = SCENE_PARAM(uniforms, surfaceEffect).mode != 0;
        half3 baseColor = half3(0.0h);
        if (surfaceEffectActive ? (SCENE_PARAM(uniforms, surfaceEffect).useSceneColors != 0) : (benchAblate != 11)) {
            // A folded orbit point can jump between neighboring pixels.
            // Normal coloring follows the visible face for both sponge paths.
            const bool useSurfaceNormal = warpedPrimitive || fractalType == FractalTypeMenger;
            if (hitCache.iterationsUsed < 0) {
                // A repeat's level with a color of its own (MapWithOrbitCacheUnified).
                const int own = hitCache.trapIteration;
                baseColor = half3(half(own >> 16 & 255), half(own >> 8 & 255), half(own & 255)) / 255.0h;
            } else {
            baseColor = ColourWithScheme(p, SCENE_PARAM(uniforms, colorMix), uniforms.colorScheme,
                hitCache.trap, hitCache.trapIteration, hitCache.trapPosition, hitCache.iterationsUsed,
                useSurfaceNormal ? nor : normalize(hitCache.trapPosition));
            }
        }

        if (surfaceEffectActive) {
            SurfaceEffectUniforms effect = SCENE_PARAM(uniforms, surfaceEffect);
            float4 spotData = computeSpotlight(p, SCENE_PARAM(uniforms, precomputedLighting).spotLightPosition);
            float3 sunDirection = all(effect.sunDirection == float3(0.0f))
                ? SCENE_PARAM(uniforms, precomputedLighting).sunDir : effect.sunDirection;
            half shaSpot = 1.0h;
            half shaSun = 1.0h;
            if (effect.shadows != 0 && benchAblate != 12) {
                // `// @shadows`: the same spot and sun marches standard shading uses.
                int shadowIterations = ReducedSecondaryIterations(lodIterations, fractalType, true);
                bool shadowsOn = SCENE_PARAM(uniforms, shadowsEnabled) != 0;
                if (needsLightShadow(spotData.xyz, nor, SCENE_PARAM(uniforms, precomputedLighting).lightIntensity)) {
                    shaSpot = half(Shadow(p, spotData.xyz, quality, fractalParams, shadowIterations, fractalType, SCENE_PARAM(uniforms, formulaParams), shadowsOn));
                }
                if (needsLightShadow(sunDirection, nor, 1.0f)) {
                    shaSun = half(Shadow(p, sunDirection, quality, fractalParams, shadowIterations, fractalType, SCENE_PARAM(uniforms, formulaParams), shadowsOn));
                }
            }
            col = ShadeSurfaceEffect(p, nor, -marchDir, baseColor,
                SCENE_PARAM(uniforms, precomputedLighting), uniforms.time, effect,
                spotData, shaSpot, shaSun, sunDirection, hitCache.trap, hitCache.p.xyz, SCENE_PARAM(uniforms, colorMix),
                normalize(uniforms.inverseModelViewMatrix[0].xyz), normalize(uniforms.inverseModelViewMatrix[1].xyz),
                normalize(uniforms.inverseModelViewMatrix[2].xyz),
                float(hitCache.repeatLevel), float(hitCache.repeatLevels));
        } else {
            // Use precomputed spotlight position and intensity from CPU
            float4 spotData = computeSpotlight(p, SCENE_PARAM(uniforms, precomputedLighting).spotLightPosition);
            float3 spot = spotData.xyz;
            float atten = spotData.w;

            // Blended lighting (precomputed on CPU — frame-uniform)
            float3 sunDir = SCENE_PARAM(uniforms, precomputedLighting).sunDir;
            float sunDiffuseScale = SCENE_PARAM(uniforms, precomputedLighting).sunDiffuseScale;
            float lightIntensity = SCENE_PARAM(uniforms, precomputedLighting).lightIntensity;

            int shadowIterations = ReducedSecondaryIterations(lodIterations, fractalType, true);
            // Shadow marches are skipped when their result is multiplied by an
            // EXACT zero in ShadeSurface: shaSpot only ever scales terms
            // proportional to bri = quantizeCelLight(max(dot(spot,nor),0)/attenPow
            // * 0.25 * lightIntensity) and shaSun to briSun =
            // quantizeCelLight(max(dot(sunDir,nor),0) * sunDiffuseScale), and
            // quantizeCelLight(0) == 0 in both cel modes — so dot(L,n) <= 0 (or a
            // zero light scale) makes the marched value unreachable and the skip
            // is byte-identical, not an approximation. Terminator regions are
            // spatially coherent, so whole waves drop the 2×3-step march.
            bool needSpotShadow = needsLightShadow(spot, nor, SCENE_PARAM(uniforms, precomputedLighting).lightIntensity);
            bool needSunShadow = needsLightShadow(sunDir, nor, SCENE_PARAM(uniforms, precomputedLighting).sunDiffuseScale);
            half shaSpot = (benchAblate == 12 || !needSpotShadow) ? half(1.0h) : half(Shadow(p, spot, quality, fractalParams, shadowIterations, fractalType, SCENE_PARAM(uniforms, formulaParams), SCENE_PARAM(uniforms, shadowsEnabled) != 0));
            half shaSun = (benchAblate == 12 || !needSunShadow) ? half(1.0h) : half(Shadow(p, sunDir, quality, fractalParams, shadowIterations, fractalType, SCENE_PARAM(uniforms, formulaParams), SCENE_PARAM(uniforms, shadowsEnabled) != 0));

            col = (benchAblate == 11) ? half3(0.6h, 0.6h, 0.6h) : baseColor;

            float3 V = -marchDir;
            half roomAmb = 1.0h;
            if (SCENE_PARAM(uniforms, boundToSpaceMode) != 0 && SCENE_PARAM(uniforms, boundAmbientStrength) > 0.001f) {
                roomAmb = roomAmbientOcclusion(p, nor, uniforms.modelToBoundSpaceMatrix,
                                               SCENE_PARAM(uniforms, boundSpaceSize),
                                               SCENE_PARAM(uniforms, boundToSpaceMode), SCENE_PARAM(uniforms, boundAmbientStrength));
            }
            col = ShadeSurface(p, nor, V, spot, atten, sunDir, sunDiffuseScale, lightIntensity,
                                SCENE_PARAM(uniforms, precomputedLighting).specPower, shaSpot, shaSun, col,
                                SCENE_PARAM(uniforms, colorScheme), fractalParams,
                                lodIterations, fractalType, SCENE_PARAM(uniforms, formulaParams), roomAmb,
                                SCENE_PARAM(uniforms, precomputedLighting).spotWarmth);
        }
        // Glowing fold seams: emission along the creases the first folds
        // leave, measured against the hit distance so a seam keeps its
        // on-screen width at any zoom. Compiled in only by the seam toggle.
        if (FC_FOLD_SEAMS_ON) {
            FoldSeamUniforms seams = SCENE_PARAM(uniforms, foldSeams);
            if (seams.intensity > 0.0f) {
                float seam = foldSeamDistance(p, fractalType, fractalParams, seams.depth);
                float glow = exp(-seams.sharpness * seam / max(hitDist, 1e-6f));
                col += half3(seams.color * (seams.intensity * glow));
            }
        }
        // Show Polytope: the guide lines keep one color under any lighting.
        if (primitiveRepeatActive(fractalType, fractalParams)
            && hitCache.trapIteration == kPrimitiveRepeatOutlineLevel) {
            col = half3(1.0h, 0.72h, 0.2h) * half(0.55f + 0.45f * abs(dot(nor, marchDir)));
        }
        // Depth already written at start of this block via clipPos
        }

        // Bounding: clip/fade hits against the selected Bounding Shape (sphere,
        // cube, or a platonic solid — same shape family as the Safety Bubble,
        // reusing its distance function). shapeDist is 0 at the shape's surface,
        // negative inside, positive outside.
        // Mode 0 (Off) hard-clips at the surface. Mode 1 (Ghost Fade) keeps the
        // original fixed outer-third band — translucent, composited via outAlpha
        // below. Mode 2 (Inner Shadow) uses an adjustable band
        // (boundingShadowDepth) and stays opaque.
        if (SCENE_PARAM(uniforms, boundingSphereRadius) > 0.0f) {
            float shapeDist = safetyBubbleDistance(p, SCENE_PARAM(uniforms, boundingShapeCenter), SCENE_PARAM(uniforms, boundingSphereRadius), SCENE_PARAM(uniforms, boundingShapeType));
            if (SCENE_PARAM(uniforms, boundingFogEnabled) == 2) {
                float depth = clamp(SCENE_PARAM(uniforms, boundingShadowDepth), 0.02f, 0.95f);
                boundFade = half(1.0f - smoothstep(-SCENE_PARAM(uniforms, boundingSphereRadius) * depth, 0.0f, shapeDist));
            } else if (SCENE_PARAM(uniforms, boundingFogEnabled) == 1) {
                boundFade = half(1.0f - smoothstep(-SCENE_PARAM(uniforms, boundingSphereRadius) * 0.35f, 0.0f, shapeDist));
            } else {
                // A march clipped to a flat-faced shape lands hits exactly on
                // its faces; the slack keeps rounding from speckling the cut.
                // The sphere keeps its exact test.
                float clipSlack = SCENE_PARAM(uniforms, boundingShapeType) > 0.001f ? 2e-4f * SCENE_PARAM(uniforms, boundingSphereRadius) : 0.0f;
                boundFade = shapeDist > clipSlack ? 0.0h : 1.0h;
            }
        }

        // Bound to Space: same edge treatment against the room's walls, in
        // WORLD meters (bands: Ghost Fade 0.35 m, Inner Shadow depth × 2 m).
        // The march is already clipped to the room, so this only softens the
        // slice at the boundary; composes with the shape fade via min().
        if (SCENE_PARAM(uniforms, boundToSpaceMode) != 0) {
            float spaceDist = spaceBoundsDistance(p, uniforms.modelToBoundSpaceMatrix,
                                                  SCENE_PARAM(uniforms, boundSpaceSize), SCENE_PARAM(uniforms, boundToSpaceMode));
            half spaceFade;
            if (SCENE_PARAM(uniforms, boundingFogEnabled) == 2) {
                float depth = clamp(SCENE_PARAM(uniforms, boundingShadowDepth), 0.02f, 0.95f);
                spaceFade = half(1.0f - smoothstep(-2.0f * depth, 0.0f, spaceDist));
            } else if (SCENE_PARAM(uniforms, boundingFogEnabled) == 1) {
                spaceFade = half(1.0f - smoothstep(-0.35f, 0.0f, spaceDist));
            } else {
                spaceFade = spaceDist > 0.0f ? 0.0h : 1.0h;
            }
            boundFade = min(boundFade, spaceFade);
        }
    }
    else
    {
        // A miss must use the active projection's far convention. Keep a small
        // epsilon from the clear value so the `.less` depth test still stores
        // Mac/iPad background color and depth.
        output.depth = reversedDepth ? 1e-7f : (1.0f - 1e-6f);
    }

    // Apply fog, glow, and clamp using helper functions
    half glow = half(ret.y);
    if (edgeAA) {
        // Cone-coverage AA composite: the shaded edge surface (fogged at its own
        // depth) over the background sky (fog at infinity), weighted by coverage.
        // Blending already-fogged colors keeps a distant edge correctly hazed
        // while the uncovered fraction stays pure sky. The plain fog below is
        // skipped for this pixel (edgeAA rays keep ret.x at the miss distance).
        half3 surfCol = applyFog(col, sceneResult.edgeT, SCENE_PARAM(uniforms, precomputedFog));
        half3 skyCol  = applyFog(half3(0.0h), kRayMissThreshold, SCENE_PARAM(uniforms, precomputedFog));
        col = mix(skyCol, surfCol, half(sceneResult.edgeCoverage));
    } else {
        col = applyFog(col, ret.x, SCENE_PARAM(uniforms, precomputedFog));
    }
    col = applyGlow(col, glow);
    if (SCENE_PARAM(uniforms, atmosphereEffect).mode != 0) {
        PrecomputedFog fogParams = SCENE_PARAM(uniforms, precomputedFog);
        AtmosphereInput atmosphere = {
            float3(col), marchOrigin, marchDir, edgeAA ? sceneResult.edgeT : ret.x,
            ret.x < kRayMissThreshold || edgeAA, float(glow), uniforms.time,
            fogParams.color.xyz, fogParams.fog.x,
            saturate(sceneResult.evaluations / float(max(maxSteps, 1))) };
        FormulaParams atmosphereParams = SCENE_PARAM(uniforms, atmosphereEffect).parameters;
        float3 atmosphereColor = SCENE_PARAM(uniforms, atmosphereEffect).mode == 1
            ? BundledAtmosphere_IterationGlow(atmosphere, atmosphereParams)
            : customAtmosphereEffect(atmosphere, atmosphereParams);
        col = half3(max(atmosphereColor, float3(0.0f)));
    }
    col = clampColor(col);

    // Screen position of this ray for the vignette and edge flash, 0..1 across
    // the view and centred on its forward axis. The proxy mesh's own texCoord
    // is a model-space longitude/latitude: its wrap meridian and poles drew a
    // dark vignette seam across the scene. The projection's off-centre terms
    // (per-eye asymmetry, sub-pixel jitter) are left out so both eyes darken
    // the same directions.
    float3 viewDir = (uniforms.modelViewMatrix * float4(rd, 0.0f)).xyz;
    float viewW = (uniforms.projectionMatrix * float4(viewDir, 0.0f)).w;
    float2 screenTangent = float2(uniforms.projectionMatrix[0][0] * viewDir.x,
                                  uniforms.projectionMatrix[1][1] * viewDir.y) / max(viewW, 1e-6f);
    float2 screenUV = saturate(fma(screenTangent, float2(0.5f), float2(0.5f)));

    col = PostEffectsWithScheme(col, half2(screenUV), SCENE_PARAM(uniforms, colorScheme), uniforms.precomputedAudio, half(uniforms.limitFlash), glow,
                                ret.x < kRayMissThreshold || edgeAA);

    // Bounding Fog: applied before the floor circle composite so
    // that overlay stays at full strength. Fades to black in Full immersion;
    // combined with the alpha fade below it fades to passthrough in
    // Partial/Mixed.
    col *= boundFade;

    FloorCircleHit floorHit = evaluateFloorCircle(cameraPos, rd, ret.x, uniforms.floorPlane, SCENE_PARAM(uniforms, floorCenterRadius));
    col = compositeFloorCircle(col, floorHit);
    if (floorHit.alpha > 0.0f) {
        float3 floorOffset = (uniforms.modelViewMatrix * float4(rd * floorHit.distance, 0.0f)).xyz;
        float4 floorClipPos = uniforms.projectionMatrix * float4(floorOffset, 1.0f);
        output.depth = encodeDepthFromClip(floorClipPos);
    }

    // Final-color edge post effect. Mac/iPad MetalFX frames patch this flag off
    // and apply the same operation after upscale in macBlitFragment, keeping a
    // one-input-pixel outline from expanding into a blocky output line. Placing
    // the native version here keeps ordering consistent across both paths.
    if (SCENE_PARAM(uniforms, colorScheme).edgeDetectionEnabled != 0) {
        half luma = dot(col, half3(0.2126h, 0.7152h, 0.0722h));
        half gradient = length(half2(dfdx(luma), dfdy(luma)));
        half threshold = half(SCENE_PARAM(uniforms, colorScheme).edgeDetectionThreshold);
        half softness = max(half(SCENE_PARAM(uniforms, colorScheme).edgeDetectionSoftness), 0.001h);
        half edge = smoothstep(threshold, threshold + softness, gradient);
        col = mix(col, half3(0.0h), edge * half(SCENE_PARAM(uniforms, colorScheme).edgeDetectionStrength));
    }

    // Partial immersion (visionOS): miss rays go transparent so the compositor
    // shows passthrough instead of the black background. RGB keeps the fog/glow
    // contribution — under premultiplied alpha it composites additively over
    // passthrough, preserving the glow halo around the fractal. Floor-circle
    // pixels count as hits.
    float outAlpha = 1.0f;
    if (SCENE_PARAM(uniforms, passthroughBackground) != 0) {
        if (edgeAA && floorHit.alpha <= 0.0f) {
            // Silhouette edge over passthrough: present at its coverage.
            outAlpha = float(sceneResult.edgeCoverage);
        } else if (ret.x >= kRayMissThreshold && floorHit.alpha <= 0.0f) {
            outAlpha = 0.0f;
        } else {
            // Ghost Fade: hits near the boundary fade to transparent (boundFade
            // is 1 when the fog mode is off/Inner Shadow or the ray missed).
            // Inner Shadow stays opaque — it only darkens RGB above.
            outAlpha = (SCENE_PARAM(uniforms, boundingFogEnabled) == 2) ? 1.0f : float(boundFade);
        }
    }
    // Raymarch Heatmap (diagnostic view): replace the shaded image with the
    // primary march's distance-evaluation count. Rays clipped before marching
    // are black; rays that spent the whole budget without converging are white.
    if (uniforms.marchHeatmapEnabled == 1) {
        const bool converged = sceneResult.distGlow.x < kRayMissThreshold;
        // A hit's loop index is one short of its evaluation count.
        const int evals = max(sceneResult.steps, 0) + (converged ? 1 : 0);
        const int budget = max(maxSteps, 4);
        float3 heat = evals == 0 ? float3(0.0f)
            : (!converged && evals >= budget) ? float3(1.0f)
            : marchHeatmapColor(float(evals) / float(budget));
        // The colour map is display-referred; the target expects linear light.
        output.color = float4(pow(heat, float3(2.2f)), 1.0f);
        return output;
    }
    output.color = float4(float3(col), outAlpha);
    return output;
}
