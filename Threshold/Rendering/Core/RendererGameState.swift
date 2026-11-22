@preconcurrency import CompositorServices
import Foundation
import Metal
import QuartzCore
import simd

struct RendererPreparedEyeState {
    var modelView: matrix_float4x4 = matrix_identity_float4x4
    var inverseModelView: matrix_float4x4 = matrix_identity_float4x4
    var projection: matrix_float4x4 = matrix_identity_float4x4
    var floorPlane: SIMD4<Float> = SIMD4<Float>(0, 1, 0, 0)
    var floorCenterRadius: SIMD4<Float> = SIMD4<Float>(0, 0, 0, 0)
}

struct RendererFramePreparation {
    var frameTime: Float
    var precomputedFractal: PrecomputedFractalParams
    var precomputedLighting: PrecomputedLighting
    var precomputedAudio: PrecomputedAudio
    var precomputedFog: PrecomputedFog
    var modelMatrix: matrix_float4x4
    var maxViewDistance: Float
    var effectiveScale: Float
    var animatedColorMix: Float
    var animatedGlow: Float
    var boundSpaceSize: SIMD3<Float>
    var boundSpaceWorldToLocalMatrix: matrix_float4x4
    var perEye: [RendererPreparedEyeState]
    var handAttraction: HandAttractionUniforms
    var envScrunch: EnvScrunchParams
    /// The exact grid whose GPU address is stored in `envScrunch`. A scene-
    /// reconstruction rebake can publish a replacement at any time, so every
    /// encoder in this frame must declare and retain this same buffer rather
    /// than looking the grid up again.
    var environmentGrid: EnvironmentSDFGrid?
    var benchyBuffer: MTLBuffer?
}

/// Hand Attraction (visionOS only): per-hand interaction sphere state, already
/// converted to MODEL space and scale-corrected — ready to drop straight into
/// either the fragment (Uniforms) or compute (TileUniforms) uniform builders.
struct HandAttractionUniforms {
    var enabled: Int32 = 0
    var radius: Float = 0
    var strength: Float = 0
    var pocketEnabled: Int32 = 0
    // x = ball size (×radius), y = blend softness, z = pocket size (×ball), w = pocket softness
    var shape: SIMD4<Float> = HandFieldParams.defaultShape
    var leftPosition: SIMD3<Float> = .zero
    var leftActive: Int32 = 0
    var rightPosition: SIMD3<Float> = .zero
    var rightActive: Int32 = 0
    // Forearm capsules (model space): A = wrist (w: 1 tracked / 0),
    // B = elbow (w: capsule radius, model units; 0 = forearms off).
    var leftForearmA: SIMD4<Float> = .zero
    var leftForearmB: SIMD4<Float> = .zero
    var rightForearmA: SIMD4<Float> = .zero
    var rightForearmB: SIMD4<Float> = .zero

    /// Shader-facing packed form (TECH_DEBT.md #8d): the block Uniforms /
    /// TileUniforms carry once, pointed at by FractalParams. Active flags
    /// ride the position .w lanes (1 = tracked / 0).
    var asHandFieldParams: HandFieldParams {
        var p = HandFieldParams()
        p.enabled = enabled
        p.radius = radius
        p.strength = strength
        p.pocketEnabled = pocketEnabled
        p.shape = shape
        p.leftHand = SIMD4<Float>(leftPosition, leftActive != 0 ? 1.0 : 0.0)
        p.rightHand = SIMD4<Float>(rightPosition, rightActive != 0 ? 1.0 : 0.0)
        p.leftForearmA = leftForearmA
        p.leftForearmB = leftForearmB
        p.rightForearmA = rightForearmA
        p.rightForearmB = rightForearmB
        return p
    }
}

private enum FloorCircleGeometry {
    static let fallbackEyeHeightMeters: Float = 1.55
}

extension Renderer {
    private static func makeFloorCircleUniforms(
        modelMatrix: matrix_float4x4,
        effectiveScale: Float,
        deviceTransform: matrix_float4x4,
        platformRadius: Float
    ) -> (plane: SIMD4<Float>, centerRadius: SIMD4<Float>) {
        guard platformRadius > 0 else {
            // Disabled: zero radius makes evaluateFloorCircle bail immediately.
            return (SIMD4<Float>(0, 1, 0, 0), SIMD4<Float>(0, 0, 0, 0))
        }
        let headWorldPosition = SIMD3<Float>(
            deviceTransform.columns.3.x,
            deviceTransform.columns.3.y,
            deviceTransform.columns.3.z
        )
        let hasTrackedFloorHeight = headWorldPosition.y > 0.25
        let eyeHeightMeters = hasTrackedFloorHeight ? headWorldPosition.y : FloorCircleGeometry.fallbackEyeHeightMeters
        let floorY = hasTrackedFloorHeight ? Float(0.0) : headWorldPosition.y - eyeHeightMeters
        let floorCenterWorld = SIMD3<Float>(headWorldPosition.x, floorY, headWorldPosition.z)

        let inverseModelMatrix = modelMatrix.inverse
        let centerHomogeneous = inverseModelMatrix * SIMD4<Float>(floorCenterWorld.x, floorCenterWorld.y, floorCenterWorld.z, 1.0)
        let centerHomogeneousW = abs(centerHomogeneous.w) > 1e-6 ? centerHomogeneous.w : 1.0
        let floorCenterModel = SIMD3<Float>(centerHomogeneous.x, centerHomogeneous.y, centerHomogeneous.z) / centerHomogeneousW

        let rawNormal = modelMatrix.transpose * SIMD4<Float>(0.0, 1.0, 0.0, 0.0)
        let rawNormalModel = SIMD3<Float>(rawNormal.x, rawNormal.y, rawNormal.z)
        let normalLength = simd_length(rawNormalModel)
        let floorNormalModel = normalLength > 1e-6 ? rawNormalModel / normalLength : SIMD3<Float>(0.0, 1.0, 0.0)
        let floorPlane = SIMD4<Float>(
            floorNormalModel.x,
            floorNormalModel.y,
            floorNormalModel.z,
            -simd_dot(floorNormalModel, floorCenterModel)
        )

        let floorRadiusMeters = max(0.5, platformRadius)
        let floorRadiusModel = floorRadiusMeters / max(effectiveScale, 0.001)
        let floorCenterRadius = SIMD4<Float>(floorCenterModel.x, floorCenterModel.y, floorCenterModel.z, floorRadiusModel)

        return (floorPlane, floorCenterRadius)
    }

    /// Transforms a world-space point into the MODEL space the raymarcher runs
    /// in (same math as the floor-circle center above, factored out for reuse).
    private static func worldToModel(_ worldPoint: SIMD3<Float>, inverseModelMatrix: matrix_float4x4) -> SIMD3<Float> {
        let homogeneous = inverseModelMatrix * SIMD4<Float>(worldPoint.x, worldPoint.y, worldPoint.z, 1.0)
        let w = abs(homogeneous.w) > 1e-6 ? homogeneous.w : 1.0
        return SIMD3<Float>(homogeneous.x, homogeneous.y, homogeneous.z) / w
    }

    /// Hand Attraction (visionOS only): converts each tracked palm's world-space
    /// position into the MODEL-space point the shader's interaction sphere uses,
    /// and scale-corrects the radius so it reads as a constant real-world size
    /// regardless of the fractal's current detail zoom (mirrors the safety bubble).
    private func makeHandAttractionUniforms(
        settingsSnapshot: RenderSettingsSnapshot,
        modelMatrix: matrix_float4x4,
        effectiveScale: Float,
        deviceTransform: matrix_float4x4
    ) -> HandAttractionUniforms {
        var state = HandAttractionUniforms()
        guard settingsSnapshot.handAttractionEnabled else { return state }
        guard lastLeftHandTrackedForAttraction || lastRightHandTrackedForAttraction else { return state }

        let inverseModelMatrix = modelMatrix.inverse
        state.enabled = 1
        state.radius = settingsSnapshot.handAttractionRadius / max(effectiveScale, 0.001)
        state.strength = settingsSnapshot.handAttractionStrength
        state.pocketEnabled = settingsSnapshot.handAttractionPocketEnabled ? 1 : 0
        state.shape = SIMD4<Float>(settingsSnapshot.handAttractionBallScale,
                                   settingsSnapshot.handAttractionSoftness,
                                   settingsSnapshot.handAttractionPocketSize,
                                   settingsSnapshot.handAttractionPocketSoftness)

        // Reach offset: project the ball outward along the body-center→hand
        // direction, in WORLD space (meters), so the ball floats in front of
        // the palm instead of sitting on it. Body center ≈ head dropped to
        // chest height, so reaching up/down/sideways all project outward.
        let headWorld = SIMD3<Float>(deviceTransform.columns.3.x,
                                     deviceTransform.columns.3.y,
                                     deviceTransform.columns.3.z)
        let bodyCenterWorld = headWorld - SIMD3<Float>(0, 0.25, 0)
        let reach = settingsSnapshot.handAttractionProjectionDistance
        func projected(_ handWorld: SIMD3<Float>) -> SIMD3<Float> {
            guard reach > 0.001 else { return handWorld }
            let offset = handWorld - bodyCenterWorld
            let length = simd_length(offset)
            guard length > 1e-4 else { return handWorld }
            return handWorld + (offset / length) * reach
        }

        if lastLeftHandTrackedForAttraction {
            state.leftPosition = Self.worldToModel(projected(lastLeftHandPalmPosition), inverseModelMatrix: inverseModelMatrix)
            state.leftActive = 1
        }
        if lastRightHandTrackedForAttraction {
            state.rightPosition = Self.worldToModel(projected(lastRightHandPalmPosition), inverseModelMatrix: inverseModelMatrix)
            state.rightActive = 1
        }

        // Forearm capsules: anchored at the REAL wrist/elbow (never reach-
        // projected — the arm is where the arm is). Radius scale-corrected
        // like the ball so it reads as a constant real-world thickness.
        if settingsSnapshot.handAttractionForearmEnabled {
            let forearmRadiusModel = settingsSnapshot.handAttractionForearmRadius / max(effectiveScale, 0.001)
            if lastLeftForearmTracked {
                let a = Self.worldToModel(lastLeftForearmWrist, inverseModelMatrix: inverseModelMatrix)
                let b = Self.worldToModel(lastLeftForearmElbow, inverseModelMatrix: inverseModelMatrix)
                state.leftForearmA = SIMD4<Float>(a, 1)
                state.leftForearmB = SIMD4<Float>(b, forearmRadiusModel)
            }
            if lastRightForearmTracked {
                let a = Self.worldToModel(lastRightForearmWrist, inverseModelMatrix: inverseModelMatrix)
                let b = Self.worldToModel(lastRightForearmElbow, inverseModelMatrix: inverseModelMatrix)
                state.rightForearmA = SIMD4<Float>(a, 1)
                state.rightForearmB = SIMD4<Float>(b, forearmRadiusModel)
            }
        }
        return state
    }

    func updateGameState(drawable: LayerRenderer.Drawable, settingsSnapshot: RenderSettingsSnapshot, evaluationTime: TimeInterval) -> RendererFramePreparation {
        // A sweep can toggle on another thread. Both eyes must agree on whether
        // this frame writes counters, and encoder setup reads this captured flag.
        let collectIterations = BenchmarkManager.shared.collectIterations
        // Match the shader's primitive limit: objects beyond it are not rendered.
        let usesBenchy = settingsSnapshot.scenePrimitives
            .prefix(Int(kMaxScenePrimitives)).contains { $0.kind == .benchy }
        if usesBenchy && benchySDFAsset == nil {
            benchySDFAsset = BenchySDFGPUAsset(device: device)
        }
        let benchyBuffer = usesBenchy ? benchySDFAsset?.buffer : nil
        /// Update any game state before rendering

        // Use already-smoothed position from settings (interpolated above)
        // Scale gets its own smoothing since it's not gesture-controlled
        let smoothSpeed: Float = 15.0
        let smoothFactor = 1.0 - exp(-smoothSpeed * cachedDeltaTime)
        let smoothedPosition = settingsSnapshot.position  // Already smoothed by interpolateToTargets
        smoothedScale = smoothedScale + (settingsSnapshot.scale - smoothedScale) * smoothFactor

        // Use cached base rotation matrix (constant −90° Y) combined with user world rotation
        let userRotationMatrix = matrix4x4_from_quaternion(settingsSnapshot.worldRotation)
        let combinedRotationMatrix = userRotationMatrix * cachedRotationMatrix
        
        let translationMatrix = matrix4x4_translation(smoothedPosition.x, smoothedPosition.y, smoothedPosition.z)
        // Combine base scale with detail scale factor (from grab gesture)
        let effectiveScale = smoothedScale * settingsSnapshot.detailScale
        let isKleinianFamily =
            settingsSnapshot.fractalType == .kleinian ||
            settingsSnapshot.fractalType == .theliPseudoKleinian

        // Kleinian formulas benefit from a larger trace horizon when zooming out;
        // otherwise they look artificially bounded and fade away too early.
        let traceScaleFloor: Float = isKleinianFamily ? 0.02 : 0.15
        // Cap the divisor at the base (un-detail-zoomed) scale: dividing by the
        // zoomed scale is correct for zooming OUT but on zoom-IN (detailScale > 1)
        // it collapses the ray range below the fractal's own extent, punching a
        // growing hole in the view center. Mirrors the Mac guard in
        // RaymarchRenderView.makeUniforms (see its comment there). (TECH_DEBT #1)
        let traceScale = max(min(effectiveScale, smoothedScale), traceScaleFloor)
        // Family cap + base horizon stay below the projection far plane (farZ 500)
        // so raymarch depth stays valid for compositing. (The old render-distance
        // multiplier was measured to have almost no perf effect; hardcoded to 1×.)
        let maxViewDistanceCap: Float = isKleinianFamily ? 420.0 : 80.0
        let baseViewDistance: Float = isKleinianFamily
            ? (RenderSettings.maxViewDistance * 2.0)
            : RenderSettings.maxViewDistance
        var targetMaxViewDistance = min(maxViewDistanceCap, baseViewDistance / traceScale)
        // Zoom-out: once traceScale floors, the WORLD horizon (maxViewDistance ×
        // scale) shrinks with the model and the fractal dissolves at a
        // camera-centered sphere. Lift the horizon so the world-space range never
        // drops below baseViewDistance. No-op while effectiveScale >= the floor.
        // Use raw device anchor transform (no smoothing) to ensure compositor-predicted pose is used
        let deviceTransform = drawable.deviceAnchor?.originFromAnchorTransform ?? matrix_identity_float4x4
        appModel.renderSettings.orbitCameraPosition = SIMD3<Float>(deviceTransform.columns.3.x, deviceTransform.columns.3.y, deviceTransform.columns.3.z)
        let safeScale = max(effectiveScale, 1e-4)
        if effectiveScale < traceScaleFloor {
            // Cover camera→model distance too (position offsets eat into the
            // budget), and stay under kRayMissThreshold (900) — hits past it are
            // classified as misses in the shader.
            let devicePos = SIMD3<Float>(deviceTransform.columns.3.x,
                                         deviceTransform.columns.3.y,
                                         deviceTransform.columns.3.z)
            let camDistWorld = simd_length(devicePos - smoothedPosition)
            targetMaxViewDistance = max(targetMaxViewDistance,
                                        min(880.0, (camDistWorld + baseViewDistance) / safeScale))
        }
        let maxViewDistanceSpeed: Float = (targetMaxViewDistance > smoothedMaxViewDistance) ? 30.0 : 10.0
        let maxViewDistanceBlend = 1.0 - exp(-maxViewDistanceSpeed * cachedDeltaTime)
        smoothedMaxViewDistance += (targetMaxViewDistance - smoothedMaxViewDistance) * maxViewDistanceBlend
        let horizonCap = max(maxViewDistanceCap, 880.0)
        let maxViewDistance = max(4.0, min(horizonCap, smoothedMaxViewDistance))
        let scaleMatrix = matrix4x4_scale(effectiveScale, effectiveScale, effectiveScale)

        let modelMatrix = translationMatrix * combinedRotationMatrix * scaleMatrix
        // Glass-floor platform: honor the user toggle, and force it off in
        // Mixed immersion — the real floor is visible there, so a virtual
        // platform floating over passthrough is just clutter. Radius <= 0
        // disables the circle in makeFloorCircleUniforms/the shader.
        let platformVisible = settingsSnapshot.platformEnabled
            && appModel.immersionStyleForRenderer != .mixed
        let floorCircle = Self.makeFloorCircleUniforms(
            modelMatrix: modelMatrix,
            effectiveScale: effectiveScale,
            deviceTransform: deviceTransform,
            platformRadius: platformVisible ? settingsSnapshot.platformRadius : 0
        )
        let handAttraction = makeHandAttractionUniforms(
            settingsSnapshot: settingsSnapshot,
            modelMatrix: modelMatrix,
            effectiveScale: effectiveScale,
            deviceTransform: deviceTransform
        )
        // Snapshot the published grid exactly once for this frame. Keeping the
        // object beside the derived bindless address prevents a rebake from
        // pairing grid A's address with grid B's residency declaration.
        let environmentGrid = settingsSnapshot.envScrunchEnabled
            ? environmentSDF.withLock { $0 }
            : nil
        let envScrunchParams = makeEnvScrunchParams(
            settingsSnapshot: settingsSnapshot,
            modelMatrix: modelMatrix,
            deviceTransform: deviceTransform,
            grid: environmentGrid
        )
        // Prefer ARKit's current-room anchor, then the broader scene mesh, and
        // retain authored dimensions as the deterministic fallback until a
        // complete rectangular room fit is available.
        let sensedRoomBounds = trackedRoomBounds.withLock { $0?.bounds }
            ?? meshRoomBounds.withLock { $0 }
        let resolvedRoomBounds = sensedRoomBounds
            ?? EnvironmentRoomBounds.manual(sizeWorld: settingsSnapshot.boundSpaceSize)

        // One-time logging of device anchor to verify position tracking is working
        if !hasLoggedDeviceAnchorInfo, let anchor = drawable.deviceAnchor {
            hasLoggedDeviceAnchorInfo = true
            let transform = anchor.originFromAnchorTransform
            let position = SIMD3<Float>(transform.columns.3.x, transform.columns.3.y, transform.columns.3.z)
            if RENDERER_DEBUG {
                print("📍 Device anchor first frame:")
                print("   Position: (\(position.x), \(position.y), \(position.z))")
                print("   isTracked: \(anchor.isTracked)")
                // If position is exactly (0,0,0), world sensing permission may not be granted
                if position.x == 0 && position.y == 0 && position.z == 0 {
                    print("   ⚠️ Position is origin - world sensing may not be authorized!")
                }
            }
        }

        // === PRECOMPUTE FRAME-UNIFORM VALUES ===
        // These are computed once per frame on CPU, shared by all pixels
        // Eliminates expensive per-pixel calculations like powr() and CameraPath()
        // Live elapsed-time clock (replaces the removed frozen AppClock) so the
        // visionOS path animates ambient time-motion — dither, spring vibration,
        // light-orbit drift — matching the Mac/iOS path (RaymarchRenderView).
        let frameTime = Float(max(0, evaluationTime - renderStartTime))
        let precomputedFractal = RenderPrecompute.makePrecomputedFractal(from: settingsSnapshot)
        let precomputedLighting = RenderPrecompute.makePrecomputedLighting(
            time: frameTime,
            lightingMode: settingsSnapshot.lightingMode,
            audioLevel: settingsSnapshot.audioLevel,
            bassLevel: settingsSnapshot.bassLevel,
            midLevel: settingsSnapshot.midLevel,
            trebleLevel: settingsSnapshot.trebleLevel,
            beatIntensity: settingsSnapshot.beatIntensity,
            vibrance: settingsSnapshot.colorSchemeParams.vibrance,
            lightingSoftness: settingsSnapshot.lightingSoftness,
            spotlightBrightness: settingsSnapshot.spotlightBrightness,
            lightMotionSpeed: settingsSnapshot.lightMotionSpeed,
            simpleAmbientFill: settingsSnapshot.simpleAmbientFill
        )
        let precomputedAudio = RenderPrecompute.makePrecomputedAudio(from: settingsSnapshot)
        var precomputedFog = RenderPrecompute.makePrecomputedFog(from: settingsSnapshot)
        // Fog is evaluated in model space, so zooming the model out increases
        // the ray distance through the fog. Keep its apparent world-space range
        // stable on Vision Pro to prevent scenes washing into the dark fog tint.
        // The compensation is a no-op at scale >= 1, so zoom-in keeps its look.
        precomputedFog = RenderPrecompute.applyZoomFogCompensation(
            precomputedFog,
            enabled: true,
            effectiveScale: effectiveScale)

        // Hoist lightingWave out of per-eye loop — sin() is identical for both eyes
        let baseColorMix = settingsSnapshot.colorMix
        let baseGlow = settingsSnapshot.colorSchemeParams.glowIntensity
        let lightingWave = sin(frameTime * 1.2)
        let animatedColorMix = settingsSnapshot.lightingPlay ? min(max(baseColorMix + lightingWave * 0.08, 0.0), 1.0) : baseColorMix
        let animatedGlow = settingsSnapshot.lightingPlay ? min(max(baseGlow + max(0, lightingWave) * 0.25, 0.0), 2.0) : baseGlow

        var preparedEyeStates = Array(repeating: RendererPreparedEyeState(), count: drawable.views.count)

        func uniforms(forViewIndex viewIndex: Int) -> Uniforms {
            let view = drawable.views[viewIndex]
            let viewMatrix = (deviceTransform * view.transform).inverse
            let projection = drawable.computeProjection(viewIndex: viewIndex)

            let modelView = viewMatrix * modelMatrix
            let inverseModelView = modelView.inverse

            preparedEyeStates[viewIndex] = RendererPreparedEyeState(
                modelView: modelView,
                inverseModelView: inverseModelView,
                projection: projection,
                floorPlane: floorCircle.plane,
                floorCenterRadius: floorCircle.centerRadius
            )

            // Display state, not artistic (same stamping contract as the
            // Mac/iOS draw delegates): float compositor layers get the
            // platform's fixed EDR headroom, 8-bit sRGB stays at SDR's 1.0.
            var colorSchemeParams = settingsSnapshot.colorSchemeParams
            colorSchemeParams.edrHeadroom = displayEDRHeadroom

            // Scale-relative safety bubble in METERS (the shared builder applies the
            // /effectiveScale correction). Mixed immersion: cap the comfort bubble to
            // the mixed radius — you're "outside" the fractal there, a big bubble just
            // hollows it.
            let bubbleRadiusMeters = (appModel.immersionStyleForRenderer == .mixed && settingsSnapshot.safetyBubbleMixedAutoShrink)
                ? min(settingsSnapshot.safetyBubbleRadius, settingsSnapshot.safetyBubbleMixedRadius)
                : settingsSnapshot.safetyBubbleRadius

            // Previous frame's view-proj (model → prev clip) for the temporal
            // depth warm-start. updateGameState runs before finishFragmentPass
            // rotates these, so they still hold last frame's matrices here.
            let prevViewProj = viewIndex < previousViewProjMatrices.count
                ? previousViewProjMatrices[viewIndex]
                : matrix_identity_float4x4

            let viewportHeight: Float = Float(view.textureMap.viewport.height)

            // Shared assembler (TECH_DEBT.md #2): the ~76-field list + the derived
            // math (bubble scaling, epsilon/LOD, spring, animated color/glow) live
            // once in makeUniforms; only the visionOS-specific inputs are named here.
            let platform = UniformsPlatformInputs(
                projectionMatrix: projection,
                modelViewMatrix: modelView,
                inverseModelViewMatrix: inverseModelView,
                modelToWorldMatrix: modelMatrix,
                boundSpaceWorldToLocalMatrix: resolvedRoomBounds.worldToRoomMatrix,
                previousViewProjMatrix: prevViewProj,
                previousInvViewProjMatrix: prevViewProj.inverse,
                maxViewDistance: maxViewDistance,
                coneMarchScale: RenderPrecompute.coneMarchScale(strength: settingsSnapshot.coneMarchStrength, projection: projection, viewportHeight: viewportHeight),
                pixelFootprintPerDist: RenderPrecompute.pixelFootprintPerDist(projection: projection, viewportHeight: viewportHeight),
                safetyBubbleRadiusMeters: bubbleRadiusMeters,
                handField: handAttraction.asHandFieldParams,
                precomputedFractal: precomputedFractal,
                precomputedLighting: precomputedLighting,
                precomputedAudio: precomputedAudio,
                precomputedFog: precomputedFog,
                colorScheme: colorSchemeParams,
                floorPlane: floorCircle.plane,
                floorCenterRadius: floorCircle.centerRadius,
                renderResolution: [1, 1],
                benchCollectSteps: collectIterations ? 1 : 0,
                benchAblate: 0,
                passthroughBackground: passthroughBackgroundActive ? 1 : 0,
                boundingFogEnabled: Int32(settingsSnapshot.boundingShapeFogMode),
                boundingShadowDepth: settingsSnapshot.boundingShapeShadowDepth,
                boundingShapeType: settingsSnapshot.boundingShapeType,
                // Pin the Bounding Shape while the Linear Rail slides content through it.
                boundingShapeCenter: settingsSnapshot.boundingShapeCenterModel(modelMatrix: modelMatrix),
                boundToSpaceMode: settingsSnapshot.resolvedBoundToSpaceMode,
                boundSpaceSize: resolvedRoomBounds.sizeWorld,
                boundAmbientStrength: settingsSnapshot.boundAmbientStrength,
                envScrunch: envScrunchParams,
                // Fractal distance cache is a Mac fragment-path prototype; inert here.
                distCache: DistanceCacheParams(),
                benchySDFAddress: benchyBuffer?.gpuAddress ?? 0)

            return assembleUniforms(settings: settingsSnapshot,
                                    effectiveScale: effectiveScale,
                                    time: frameTime,
                                    platform: platform)
        }

        self.uniforms[0].uniforms.0 = uniforms(forViewIndex: 0)
        if drawable.views.count > 1 {
            self.uniforms[0].uniforms.1 = uniforms(forViewIndex: 1)
        }

        return RendererFramePreparation(
            frameTime: frameTime,
            precomputedFractal: precomputedFractal,
            precomputedLighting: precomputedLighting,
            precomputedAudio: precomputedAudio,
            precomputedFog: precomputedFog,
            modelMatrix: modelMatrix,
            maxViewDistance: maxViewDistance,
            effectiveScale: effectiveScale,
            animatedColorMix: animatedColorMix,
            animatedGlow: animatedGlow,
            boundSpaceSize: resolvedRoomBounds.sizeWorld,
            boundSpaceWorldToLocalMatrix: resolvedRoomBounds.worldToRoomMatrix,
            perEye: preparedEyeStates,
            handAttraction: handAttraction,
            envScrunch: envScrunchParams,
            environmentGrid: environmentGrid,
            benchyBuffer: benchyBuffer
        )
    }

    /// Environment Scrunch: fuse the latest published environment-SDF grid
    /// (scene-reconstruction bake) with this frame's model matrix and the
    /// user's knobs. Default (enabled 0) whenever the feature is off or no
    /// bake has been published yet.
    private func makeEnvScrunchParams(
        settingsSnapshot: RenderSettingsSnapshot,
        modelMatrix: matrix_float4x4,
        deviceTransform: matrix_float4x4,
        grid: EnvironmentSDFGrid?
    ) -> EnvScrunchParams {
        guard settingsSnapshot.envScrunchEnabled,
              let grid else { return EnvScrunchParams() }
        let viewerWorld = SIMD3<Float>(
            deviceTransform.columns.3.x,
            deviceTransform.columns.3.y,
            deviceTransform.columns.3.z
        )
        return settingsSnapshot.makeEnvScrunchParams(
            modelToWorld: modelMatrix,
            viewerWorld: viewerWorld,
            gridOrigin: grid.originWorld,
            gridCell: grid.cellSize,
            gridAddress: grid.gpuAddress,
            surfaceMinWorld: grid.surfaceMinWorld,
            surfaceMaxWorld: grid.surfaceMaxWorld,
            farClampMeters: EnvironmentSDFGrid.clampFar)
    }
}
