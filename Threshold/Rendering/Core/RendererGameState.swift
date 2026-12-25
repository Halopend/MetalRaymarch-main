@preconcurrency import CompositorServices
import Foundation
import Metal
import QuartzCore
import simd

/// Hand Attraction (visionOS only): per-hand interaction sphere state, already
/// converted to model space and scale-corrected for the fragment uniforms.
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

    /// Shader-facing packed form (TECH_DEBT.md #8d): the block Uniforms
    /// carries once, pointed at by FractalParams. Active flags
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

    func updateGameState(drawable: LayerRenderer.Drawable, settingsSnapshot: RenderSettingsSnapshot, evaluationTime: TimeInterval) {
        // A sweep can toggle on another thread. Both eyes must agree on whether
        // this frame writes counters, and encoder setup reads this captured flag.
        let collectIterations = BenchmarkManager.shared.collectIterations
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
        let devicePosition = SIMD3<Float>(deviceTransform.columns.3.x, deviceTransform.columns.3.y, deviceTransform.columns.3.z)
        // Lift the scene so its origin sits at eye height, as it is framed on
        // the desktop, rather than on the floor where ARKit puts the origin.
        // The height is measured once per scene load and then held: the scene
        // stays put in the room when the wearer sits, stands or leans.
        let sceneGeneration = appModel.renderSettings.sceneLoadGeneration
        if hasValidDevicePose, devicePosition.y.isFinite,
           sceneEyeHeight == nil || sceneEyeHeightGeneration != sceneGeneration {
            sceneEyeHeight = min(max(devicePosition.y, 0), 2.5)
            sceneEyeHeightGeneration = sceneGeneration
        }
        let sceneWorldOffset = SIMD3<Float>(0, sceneEyeHeight ?? 0, 0)
        appModel.renderSettings.sceneWorldOffset = sceneWorldOffset
        // The orbit pivots the scene-space position, so hand it the camera in
        // scene space.
        if hasValidDevicePose {
            let back = deviceTransform.columns.2
            appModel.renderSettings.updateViewPose(position: devicePosition - sceneWorldOffset,
                                                   back: SIMD2(back.x, back.z))
        }
        let worldPosition = smoothedPosition + sceneWorldOffset
        let translationMatrix = matrix4x4_translation(worldPosition.x, worldPosition.y, worldPosition.z)
        let safeScale = max(effectiveScale, 1e-4)
        if effectiveScale < traceScaleFloor {
            // Cover camera→model distance too (position offsets eat into the
            // budget), and stay under kRayMissThreshold (900) — hits past it are
            // classified as misses in the shader.
            let camDistWorld = simd_length(devicePosition - worldPosition)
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
        // The platform is a headset floor: iOS and macOS never draw it, whatever
        // the scene says. The scene's own setting is left alone so a scene saved
        // on a flat display still shows its platform on Vision Pro.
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
            simpleAmbientFill: settingsSnapshot.simpleAmbientFill,
            lights: settingsSnapshot.lights,
            // The head, not one eye: both eyes see the same lights.
            cameraToModel: RenderPrecompute.cameraRotation(inverseModelView: modelMatrix.inverse * deviceTransform)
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

        func uniforms(forViewIndex viewIndex: Int) -> Uniforms {
            let view = drawable.views[viewIndex]
            let viewMatrix = (deviceTransform * view.transform).inverse
            let projection = drawable.computeProjection(viewIndex: viewIndex)

            let modelView = viewMatrix * modelMatrix
            let inverseModelView = modelView.inverse

            // Display state, not artistic (same stamping contract as the
            // Mac/iOS draw delegates): float compositor layers get the
            // platform's fixed EDR headroom, 8-bit sRGB stays at SDR's 1.0.
            var colorSchemeParams = settingsSnapshot.colorSchemeParams
            colorSchemeParams.edrHeadroom = displayEDRHeadroom
            if sceneOmitsEdgeDetection { colorSchemeParams = ViewportBlitParams.omittingEdge(colorSchemeParams) }

            // Scale-relative safety bubble in METERS (the shared builder applies the
            // /effectiveScale correction). The retired "Shrink in Mixed" cap is
            // ignored so a persisted value can't silently resize the bubble.
            let bubbleRadiusMeters = settingsSnapshot.safetyBubbleRadius

            let viewportHeight: Float = Float(view.textureMap.viewport.height)

            // Shared assembler (TECH_DEBT.md #2): the ~76-field list + the derived
            // math (bubble scaling, epsilon/LOD, animated color/glow) live
            // once in makeUniforms; only the visionOS-specific inputs are named here.
            let platform = UniformsPlatformInputs(
                projectionMatrix: projection,
                modelViewMatrix: modelView,
                inverseModelViewMatrix: inverseModelView,
                modelToWorldMatrix: modelMatrix,
                boundSpaceWorldToLocalMatrix: resolvedRoomBounds.worldToRoomMatrix,
                maxViewDistance: maxViewDistance,
                coneMarchScale: RenderPrecompute.coneMarchScale(strength: settingsSnapshot.coneMarchStrength, sceneEnabled: settingsSnapshot.coneMarchingEnabled, projection: projection, viewportHeight: viewportHeight),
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
                boundAmbientStrength: settingsSnapshot.boundAmbientStrength)

            return assembleUniforms(settings: settingsSnapshot,
                                    effectiveScale: effectiveScale,
                                    time: frameTime,
                                    platform: platform)
        }

        self.uniforms[0].uniforms.0 = uniforms(forViewIndex: 0)
        if drawable.views.count > 1 {
            self.uniforms[0].uniforms.1 = uniforms(forViewIndex: 1)
        }

        // Kaleidoscope: one fold for both eyes, so they see the same geometry.
        if let kaleidoscope = settingsSnapshot.headKaleidoscope {
            let head = Self.kaleidoscopeHead(kaleidoscope, drawable: drawable,
                                             deviceTransform: deviceTransform, modelMatrix: modelMatrix)
            let ops = HeadKaleidoscopeFold.ops(kaleidoscope, head: head, time: frameTime)
            HeadKaleidoscopeFold.prepend(ops, to: &self.uniforms[0].uniforms.0.spaceWarpStack)
            if drawable.views.count > 1 {
                HeadKaleidoscopeFold.prepend(ops, to: &self.uniforms[0].uniforms.1.spaceWarpStack)
            }
        }
    }

    /// The wearer's head in model space, with the fold's axis aimed where the
    /// layer's Centre X/Y sits in the view: each eye's ray through that point,
    /// averaged.
    private static func kaleidoscopeHead(_ settings: CustomFilterSettings, drawable: LayerRenderer.Drawable,
                                         deviceTransform: simd_float4x4,
                                         modelMatrix: simd_float4x4) -> HeadKaleidoscopeFold.Head {
        let worldToModel = modelMatrix.inverse
        func modelDirection(_ world: SIMD4<Float>) -> SIMD3<Float> {
            let v = worldToModel * SIMD4(world.x, world.y, world.z, 0)
            return SIMD3(v.x, v.y, v.z)
        }
        let ndc = SIMD2<Float>(settings.value(at: 3) * 2 - 1, 1 - settings.value(at: 4) * 2)
        var aim = SIMD3<Float>.zero
        for index in drawable.views.indices {
            let unprojected = drawable.computeProjection(viewIndex: index).inverse * SIMD4(ndc.x, ndc.y, 0.5, 1)
            guard abs(unprojected.w) > 1e-8 else { continue }
            let viewRay = simd_normalize(SIMD3(unprojected.x, unprojected.y, unprojected.z) / unprojected.w)
            let worldRay = deviceTransform * drawable.views[index].transform * SIMD4(viewRay, 0)
            aim += simd_normalize(modelDirection(worldRay))
        }
        let forward = modelDirection(-deviceTransform.columns.2)
        let axis = simd_length(aim) > 1e-6 ? aim : forward
        let centre = worldToModel * deviceTransform.columns.3
        return HeadKaleidoscopeFold.Head(
            centre: SIMD3(centre.x, centre.y, centre.z) / max(centre.w, 1e-8),
            axis: simd_normalize(axis),
            up: modelDirection(deviceTransform.columns.1),
            right: modelDirection(deviceTransform.columns.0))
    }
}
