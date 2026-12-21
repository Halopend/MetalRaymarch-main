import Testing
import simd
@testable import Threshold

/// Moving the camera must never change what is baked, or every zoom recompiles.
@Suite("Bake survives camera moves")
struct ZoomBakeStabilityTests {
    private static func frame(fogOn: Bool) -> RenderSettingsSnapshot {
        let settings = RenderSettings()
        settings.withPersistenceSuppressed {
            settings.safetyBubbleEnabled = true
            settings.fogEffect.enabled = fogOn
            settings.fogEffect.intensity = 0.4
        }
        var frame = settings.snapshot()
        frame.shaderParameterDrivers = ShaderParameterDrivers()
        return frame
    }

    /// One drawn frame at a zoom and rotation, with the hand and floor lengths
    /// Vision Pro adds.
    private static func uniforms(_ settings: RenderSettingsSnapshot, zoom: Float, angle: Float) -> Uniforms {
        let model = matrix_float4x4(simd_quatf(angle: angle, axis: normalize(SIMD3(1, 2, 0.5))))
            * matrix_float4x4(diagonal: SIMD4(zoom, zoom, zoom, 1))
        var view = matrix_identity_float4x4
        view.columns.3 = SIMD4(0, 0, -3, 1)
        let modelView = view * model
        var hand = HandFieldParams.off
        hand.radius = 0.4 / zoom
        let fog = RenderPrecompute.applyZoomFogCompensation(
            RenderPrecompute.makePrecomputedFog(from: settings), enabled: true, effectiveScale: zoom)
        let platform = UniformsPlatformInputs(
            projectionMatrix: matrix_identity_float4x4, modelViewMatrix: modelView,
            inverseModelViewMatrix: modelView.inverse, modelToWorldMatrix: model,
            boundSpaceWorldToLocalMatrix: matrix_identity_float4x4,
            maxViewDistance: 40 / min(zoom, 1), coneMarchScale: 0.001, pixelFootprintPerDist: 0.001,
            safetyBubbleRadiusMeters: settings.safetyBubbleRadius, handField: hand,
            precomputedFractal: RenderPrecompute.makePrecomputedFractal(from: settings),
            precomputedLighting: RenderPrecompute.makePrecomputedLighting(
                time: 1, lightingMode: .simple, audioLevel: 0, bassLevel: 0, midLevel: 0, trebleLevel: 0,
                beatIntensity: 0, vibrance: settings.colorSchemeParams.vibrance,
                lightingSoftness: settings.lightingSoftness),
            precomputedAudio: RenderPrecompute.makePrecomputedAudio(from: settings),
            precomputedFog: fog, colorScheme: settings.colorSchemeParams,
            floorPlane: SIMD4(0, 1, 0, 0), floorCenterRadius: SIMD4(0, 0, 0, 1.5 / zoom),
            benchCollectSteps: 0, benchAblate: 0, passthroughBackground: 0,
            boundingFogEnabled: 0, boundingShadowDepth: 0, boundingShapeType: 0,
            boundingShapeCenter: settings.boundingShapeCenterModel(modelMatrix: model),
            boundToSpaceMode: 0, boundSpaceSize: SIMD3(4, 4, 4), boundAmbientStrength: 0)
        return assembleUniforms(settings: settings, effectiveScale: zoom, time: 1, platform: platform)
    }

    @Test("Rotating and zooming, in or out, keep the same bake", arguments: [true, false])
    func cameraMovesKeepThePlan(fogOn: Bool) throws {
        let frame = Self.frame(fogOn: fogOn)
        var tracker = ShaderParameterBakeTracker(settleTime: 0.25, rebuildInterval: 0)
        _ = tracker.observe(Self.uniforms(frame, zoom: 1, angle: 0), settings: frame, at: 0)
        let settled = tracker.observe(Self.uniforms(frame, zoom: 1, angle: 0), settings: frame, at: 1)
        let plan = try #require(settled)
        var time = 1.0
        for (zoom, angle) in [(Float(1), Float(0.4)), (1.3, 0.8), (3.7, 1.2), (0.6, 1.6), (0.08, 2)] {
            let moved = Self.uniforms(frame, zoom: zoom, angle: angle)
            // While moving, then after holding still past the settle time.
            for step in [0.01, 2.0] {
                time += step
                let current = tracker.observe(moved, settings: frame, at: time)
                #expect(current?.cacheKey == plan.cacheKey, "zoom \(zoom), angle \(angle)")
            }
        }
    }

    @Test("Fog that is off stays a literal, so its code still compiles out")
    func absentFogStaysBaked() throws {
        let word = try #require(MemoryLayout<Uniforms>.offset(of: \.precomputedFog.fog)) / 4
        for fogOn in [true, false] {
            let frame = Self.frame(fogOn: fogOn)
            let uniforms = Self.uniforms(frame, zoom: 1, angle: 0)
            var tracker = ShaderParameterBakeTracker(settleTime: 0.25, rebuildInterval: 0)
            _ = tracker.observe(uniforms, settings: frame, at: 0)
            let settled = tracker.observe(uniforms, settings: frame, at: 1)
            #expect(try #require(settled).words[word] == (fogOn ? nil : 0))
        }
    }
}
