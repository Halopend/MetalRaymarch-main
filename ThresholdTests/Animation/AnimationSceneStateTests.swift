//
//  AnimationSceneStateTests.swift
//  ThresholdTests
//
//  Regression coverage for canonical animation baselines and keyframe scale.
//

import Foundation
import Testing
import simd
@testable import Threshold

@Suite("Animation scenes — canonical baseline and scale compatibility")
struct AnimationSceneStateTests {

    private func keyframe(name: String, scale: Float, duration: TimeInterval = 1) -> AnimationKeyframe {
        AnimationKeyframe(
            name: name,
            duration: duration,
            minDistance: 0.8,
            foldingLimit: 1.0,
            sphereRadius: 0.5,
            fractalScale: 2.8,
            scale: scale,
            position: .zero
        )
    }

    private func scene(fractalType: FractalModelType = .mandelbox) -> AnimationScene {
        var scene = AnimationScene(
            name: "Scale",
            initialKeyframe: keyframe(name: "Start", scale: 2, duration: 0),
            fractalType: fractalType
        )
        scene.keyframes.append(keyframe(name: "End", scale: 4))
        return scene
    }

    @Test("Base scale interpolates in linear and Catmull-Rom paths")
    func scaleInterpolation() {
        let start = keyframe(name: "Start", scale: 2)
        let end = keyframe(name: "End", scale: 4)
        #expect(abs(start.interpolated(to: end, t: 0.25).scale - 2.5) < 0.0001)

        let points = [
            keyframe(name: "P0", scale: 1),
            keyframe(name: "P1", scale: 2),
            keyframe(name: "P2", scale: 3),
            keyframe(name: "P3", scale: 4),
        ]
        let spline = CatmullRomSpline.interpolateKeyframes(
            points,
            fromIndex: 1,
            toIndex: 2,
            t: 0.5,
            isLooping: false
        )
        #expect(abs(spline.scale - 2.5) < 0.0001)
    }

    @Test("Channels retain spline geometry, linear effects, midpoint nil policy, and rotations")
    func channelPolicies() throws {
        var a = keyframe(name: "A", scale: 2)
        var b = keyframe(name: "B", scale: 6)
        a.easingType = .linear
        a.bezierHandle = .overshoot
        a.baseFractalIterations = 9
        b.baseFractalIterations = 18
        a.gradientRepeat = nil
        b.gradientRepeat = 4
        a.colorSchemeSaturation = 1
        b.colorSchemeSaturation = 3
        a.formulaParamValues = [1, 2]
        b.formulaParamValues = [3, 8]
        a.glowEffect = GlowEffect(enabled: false, intensity: 1, color: SIMD3<Float>(1, 0, 0))
        b.glowEffect = GlowEffect(enabled: true, intensity: 3, color: SIMD3<Float>(0, 1, 0))
        a.worldRotation = simd_quatf(angle: 0, axis: SIMD3<Float>(0, 1, 0))
        b.worldRotation = simd_quatf(angle: .pi / 2, axis: SIMD3<Float>(0, 1, 0))
        var before = a
        var after = b
        before.scale = 10
        after.scale = 3
        for t: Float in [0, 0.25, 0.5, 0.75, 1] {
            let linear = a.interpolated(to: b, t: t)
            let spline = CatmullRomSpline.interpolateKeyframes(
                [before, a, b, after], fromIndex: 1, toIndex: 2, t: t, isLooping: false)
            #expect(abs(linear.scale - (2 + 4 * t)) < 0.00001)
            #expect(abs(spline.scale - CatmullRomSpline.interpolate(10, 2, 6, 3, t: t)) < 0.00001)
            for sampled in [linear, spline] {
                #expect(sampled.id == a.id && sampled.name == a.name && sampled.duration == a.duration)
                #expect(sampled.easingType == .bezier && sampled.bezierHandle == .easeInOut)
                #expect(sampled.gradientRepeat == (t < 0.5 ? nil : 4))
                #expect(sampled.baseFractalIterations == (t < 0.5 ? 9 : 18))
                #expect(sampled.colorSchemeSaturation == 1 + 2 * t)
                #expect(sampled.formulaParamValues == [1 + 2 * t, 2 + 6 * t])
                // Off at the start, so it fades in from nothing instead of switching on halfway.
                #expect(sampled.glowEffect?.enabled == (t > 0))
                #expect(sampled.glowEffect?.intensity == (t > 0 ? 3 * t : 1))
                let expected = simd_quatf(angle: .pi / 2 * t, axis: SIMD3<Float>(0, 1, 0))
                #expect(abs(simd_dot(sampled.worldRotation.vector, expected.vector)) > 0.99999)
            }
        }
        b.formulaParamValues = [9]
        #expect(a.interpolated(to: b, t: 0.49).formulaParamValues == a.formulaParamValues)
        #expect(a.interpolated(to: b, t: 0.5).formulaParamValues == b.formulaParamValues)
        #expect(a.interpolated(to: b, t: -1).scale == a.scale)
        #expect(a.interpolated(to: b, t: 2).scale == b.scale)
    }

    @Test("Different gradients and mappings blend, and both ends keep their own")
    func gradientsBlend() throws {
        var a = keyframe(name: "A", scale: 1), b = keyframe(name: "B", scale: 1)
        a.gradientPreset = .rainbow; a.colorMappingMode = .iterations; a.colorMix = 0.2
        b.gradientPreset = .classic; b.colorMappingMode = .blended; b.colorMix = 0.6
        for (t, end) in [(Float(0), a), (1, b)] {
            let sampled = a.interpolated(to: b, t: t)
            #expect(sampled.gradientPreset == end.gradientPreset && sampled.gradientStops == nil)
            #expect(sampled.colorMappingMode == end.colorMappingMode && sampled.colorMix == end.colorMix)
        }
        let half = a.interpolated(to: b, t: 0.5)
        #expect(half.gradientPreset == nil && half.colorMappingMode == .blended)
        #expect(abs((half.colorMix ?? 0) - 0.8) < 1e-5)
        // Close to an end, the colors are nearly that end's.
        for (t, preset) in [(Float(1e-4), GradientPreset.rainbow), (1 - 1e-4, .classic)] {
            let stops = try #require(a.interpolated(to: b, t: t).gradientStops), own = preset.makeGradient().stops
            #expect(stops.count == 7)
            for stop in stops {
                #expect(own.contains { abs($0.position - stop.position) < 1e-3 && simd_length($0.color - stop.color) < 1e-3 })
            }
        }
        let settings = RenderSettings()
        settings.withPersistenceSuppressed {
            half.applyVisualOverrides(to: settings, previous: nil)
            #expect(settings.gradientPreset == nil && settings.gradientColorMap.stops == half.gradientStops)
            b.applyVisualOverrides(to: settings, previous: half)
            #expect(settings.gradientPreset == .classic)
        }
        b.gradientPreset = .rainbow
        #expect(a.interpolated(to: b, t: 0.5).gradientPreset == .rainbow)
    }

    @Test("Captured channel values retain the flat keyframe wire contract")
    func capturedChannelRoundTrip() throws {
        let settings = RenderSettings()
        settings.withPersistenceSuppressed {
            settings.scale = 2.5
            settings.position = SIMD3<Float>(1, 2, 3)
            settings.colorSchemeGamma = 0.9
            settings.gradientRepeat = 2
            settings.baseMaxRaySteps = 120
        }
        let captured = AnimationKeyframe(from: settings)
        #expect(captured.scale == 2.5 && captured.position == SIMD3<Float>(1, 2, 3))
        #expect(captured.colorSchemeGamma == 0.9 && captured.gradientRepeat == 2)
        #expect(captured.baseMaxRaySteps == 120)
        let data = try JSONEncoder().encode(captured)
        #expect(try JSONDecoder().decode(AnimationKeyframe.self, from: data) == captured)
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["positionX"] as? Float == 1)
        #expect(object["geometry"] == nil)
        let sparse = keyframe(name: "Sparse", scale: 1)
        let sparseObject = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(sparse)) as? [String: Any])
        #expect(sparseObject["glowEffect"] == nil && sparseObject["musicReactiveConfig"] == nil)
    }

    @Test("Channel writes preserve raw-input gates, live gates, nil reset, and gradient override order")
    func playbackWritePolicies() {
        let settings = RenderSettings()
        settings.withPersistenceSuppressed {
            var frame = keyframe(name: "Overrides", scale: 1)
            frame.glowEffect = GlowEffect(enabled: true, intensity: 0.4, color: SIMD3<Float>(1, 0, 0))
            frame.pulseEffect = PulseEffect(enabled: true, speed: 1, amount: 0.2)
            frame.colorSchemeSaturation = 1.2
            frame.gradientPreset = .ocean
            frame.gradientRepeat = 2
            frame.gradientOffset = 0.35
            frame.applyVisualOverrides(to: settings, previous: nil)
            #expect(settings.glowEffect == frame.glowEffect)
            #expect(settings.pulseEffect == frame.pulseEffect)
            #expect(settings.colorSchemeSaturation == 1.2)
            #expect(settings.gradientRepeat == 2 && settings.gradientOffset == 0.35)

            // Live modulation must survive unchanged raw keyframe values. Pulse
            // intentionally follows the live-value gate instead of that cache.
            var modulatedGlow = settings.glowEffect
            modulatedGlow.color = SIMD3<Float>(0, 1, 0)
            settings.glowEffect = modulatedGlow
            settings.colorSchemeSaturation = 0.7
            settings.pulseEffect = PulseEffect(enabled: false, speed: 2, amount: 0.6)
            frame.applyVisualOverrides(to: settings, previous: frame)
            #expect(settings.glowEffect.color == modulatedGlow.color)
            #expect(settings.colorSchemeSaturation == 0.7)
            #expect(settings.pulseEffect == frame.pulseEffect)

            var empty = frame
            empty.glowEffect = nil
            empty.colorSchemeSaturation = nil
            empty.applyVisualOverrides(to: settings, previous: frame)
            frame.applyVisualOverrides(to: settings, previous: empty)
            #expect(settings.glowEffect == frame.glowEffect)
            #expect(settings.colorSchemeSaturation == 1.2)

            settings.audioReactiveConfig.fractalAudioReactiveEnabled = true
            empty.musicReactiveConfig = nil
            empty.applyVisualOverrides(to: settings, previous: frame)
            #expect(settings.audioReactiveConfig == AudioReactiveConfig())
        }
    }

    @Test("Canonical animation baseline survives Codable")
    func baselineRoundTrip() throws {
        let settings = RenderSettings()
        settings.withPersistenceSuppressed {
            settings.fractalType = .mandelbox
            settings.spaceWarpStrength = 0.72
            settings.spaceWarpOrigin = SIMD3<Float>(1, 2, 3)
            settings.infiniteZoomEnabled = true
            settings.infiniteZoomRate = -0.4
            settings.lightingPlay = true
            settings.scale = 2
        }

        var original = scene()
        original.baseline = SceneState(capturing: settings, immersionStyle: "window")

        let decoded = try JSONDecoder().decode(
            AnimationScene.self,
            from: JSONEncoder().encode(original)
        )

        #expect(decoded.baseline == original.baseline)
        #expect(decoded.baseline?.presentation.immersionStyle == "window")
        #expect(decoded.baseline?.motion.infiniteZoomEnabled == true)
        #expect(abs((decoded.baseline?.space.warpStrength ?? -1) - 0.72) < 0.0001)
    }

    @Test("Only an explicitly Mixed scene overrides the user's immersion choice")
    func sceneImmersionResolution() {
        let preference = AppModel.ImmersionStylePreference.self

        #expect(preference.resolvedForScene(userPreference: .mixed, isMixedScene: false) == .mixed)
        #expect(preference.resolvedForScene(userPreference: .immersive, isMixedScene: false) == .immersive)
        #expect(preference.resolvedForScene(userPreference: .immersive, isMixedScene: true) == .mixed)
        // The retired Window mode (and any unknown value) restores as Immersive.
        #expect(preference.fromPersisted("window") == .immersive)
        #expect(preference.fromPersisted("mixed") == .mixed)
    }

    @Test("Explicit Mixed animation setting survives Codable")
    func mixedSettingRoundTrip() throws {
        var original = scene()
        original.mixedModeScene = true

        let decoded = try JSONDecoder().decode(
            AnimationScene.self,
            from: JSONEncoder().encode(original)
        )

        #expect(decoded.mixedModeScene == true)
    }

    @Test("User animation tags survive Codable")
    func tagsRoundTrip() throws {
        var original = scene()
        original.tags = ["live", "favorites"]

        let decoded = try JSONDecoder().decode(
            AnimationScene.self,
            from: JSONEncoder().encode(original)
        )

        #expect(decoded.tags == ["live", "favorites"])
    }

    @MainActor
    @Test("Playback applies baseline first, then the keyframe scale")
    func baselinePlayback() {
        let authored = RenderSettings()
        authored.withPersistenceSuppressed {
            authored.fractalType = .mandelbox
            authored.lightingPlay = true
            authored.spaceWarpStrength = 0.67
            authored.spaceWarpOrigin = SIMD3<Float>(3, 2, 1)
            authored.infiniteZoomEnabled = true
            authored.infiniteZoomRate = 0.33
            authored.safetyBubbleEnabled = false
        }

        var animation = scene()
        animation.baseline = SceneState(capturing: authored, immersionStyle: "window")

        let destination = RenderSettings()
        destination.withPersistenceSuppressed {
            destination.lightingPlay = false
            destination.spaceWarpStrength = 0
            destination.infiniteZoomEnabled = false
            destination.scale = 9
            destination.safetyBubbleEnabled = true
        }

        let manager = AnimationManager(renderSettings: destination)
        manager.currentScene = animation
        manager.play()

        #expect(destination.lightingPlay == true)
        #expect(abs(destination.spaceWarpStrength - 0.67) < 0.0001)
        #expect(destination.spaceWarpOrigin == SIMD3<Float>(3, 2, 1))
        #expect(destination.infiniteZoomEnabled == true)
        #expect(abs(destination.infiniteZoomRate - 0.33) < 0.0001)
        #expect(abs(destination.scale - 2) < 0.0001)
        #expect(destination.safetyBubbleEnabled)

        manager.stop()
    }

    @MainActor
    @Test("Legacy playback clears unrelated prior-scene lanes and preserves comfort")
    func legacyPlaybackHasAuthoritativeDefaults() {
        var animation = scene(fractalType: .mandelbox)
        animation.baseline = nil
        animation.safetyBubbleEnabled = false

        let destination = RenderSettings()
        destination.withPersistenceSuppressed {
            destination.spaceWarpStrength = 1.4
            destination.spaceWarpOrigin = SIMD3<Float>(1, 2, 3)
            destination.spaceWarpAxis = SIMD3<Float>(1, 0, 0)
            destination.infiniteZoomEnabled = true
            destination.lightingPlay = true
            destination.shadowsEnabled = false
            destination.zoomFogCompensationEnabled = true
            destination.sphericalInversionMode = .outwardIn
            destination.sphereProjectionEnabled = true
            destination.platformEnabled = false
            destination.boundingSphereSkipEnabled = true
            destination.safetyBubbleEnabled = true
        }

        let manager = AnimationManager(renderSettings: destination)
        manager.currentScene = animation
        manager.play()

        #expect(destination.spaceWarpStrength == 0)
        #expect(destination.spaceWarpOrigin == .zero)
        #expect(destination.spaceWarpAxis == SIMD3<Float>(0, 1, 0))
        #expect(destination.infiniteZoomEnabled == false)
        #expect(destination.lightingPlay == false)
        #expect(destination.shadowsEnabled)
        #expect(destination.zoomFogCompensationEnabled == false)
        #expect(destination.sphericalInversionMode == .off)
        #expect(destination.sphereProjectionEnabled == false)
        #expect(destination.platformEnabled)
        #expect(destination.boundingSphereSkipEnabled == false)
        #expect(destination.safetyBubbleEnabled)

        manager.stop()
    }

    @MainActor
    @Test("Reverse and returning ping-pong playback resume without a position jump", arguments: [AnimationPlaybackMode.reverse, .pingPong])
    func resumePreservesDirectionAndPosition(mode: AnimationPlaybackMode) {
        let settings = RenderSettings()
        let manager = AnimationManager(renderSettings: settings)
        var animation = scene()
        animation.playbackMode = mode
        animation.isLooping = true
        for index in animation.keyframes.indices { animation.keyframes[index].easingType = .linear }
        manager.currentScene = animation
        manager.playbackSpeed = 1
        manager.play()
        if mode == .reverse { #expect(abs(settings.scale - 4) < 0.0001) }
        manager.update(deltaTime: mode == .pingPong ? 1.25 : 0.25)
        manager.pause()
        let index = manager.playhead.currentKeyframeIndex
        let elapsed = manager.playhead.elapsedInSegment
        let direction = manager.playhead.isGoingForward
        let scale = settings.scale
        #expect(!direction)
        manager.play()
        #expect(manager.playhead.currentKeyframeIndex == index)
        #expect(manager.playhead.elapsedInSegment == elapsed)
        #expect(manager.playhead.isGoingForward == direction)
        #expect(abs(settings.scale - scale) < 0.0001)
        manager.update(deltaTime: 0.1)
        #expect(settings.scale < scale)
        manager.stop()
    }

    @MainActor
    @Test("Embedded effects preserve the correct base shape through playback")
    func embeddedEffectKindControlsFractalType() throws {
        var warpScene = scene(fractalType: .mandelbox)
        warpScene.embeddedFormula = EmbeddedFormula(
            kind: .spaceWarp,
            id: "test.warp",
            name: "Warp",
            functionStem: "TestWarp",
            metalSource: """
            float3 customSpaceWarp(float3 p) { return p; }
            float customSpaceWarpDEScale(float3 p) { return 1.0; }
            """,
            params: []
        )
        let decodedWarp = try JSONDecoder().decode(
            AnimationScene.self,
            from: JSONEncoder().encode(warpScene)
        )
        #expect(decodedWarp.fractalType == .mandelbox)

        var fractalScene = scene(fractalType: .mandelbox)
        fractalScene.embeddedFormula = EmbeddedFormula(
            kind: .fractal,
            id: "test.fractal",
            name: "Fractal",
            functionStem: "TestFractal",
            metalSource: """
            float DE_TestFractal(float3 p) { return length(p); }
            float DE_TestFractal_Dist(float3 p) { return length(p); }
            """,
            params: []
        )
        let decodedFractal = try JSONDecoder().decode(
            AnimationScene.self,
            from: JSONEncoder().encode(fractalScene)
        )
        #expect(decodedFractal.fractalType == .custom)

        var primitiveScene = scene(fractalType: .constructionPrimitive)
        primitiveScene.embeddedFormula = FractalPrimitiveKind.mandelboxSeed.formula
        let primitiveData = try JSONEncoder().encode(primitiveScene)
        let primitiveJSON = try #require(String(data: primitiveData, encoding: .utf8))
            .replacingOccurrences(of: "constructionPrimitive", with: "custom")
        let decodedPrimitive = try JSONDecoder().decode(
            AnimationScene.self,
            from: try #require(primitiveJSON.data(using: .utf8))
        )
        #expect(decodedPrimitive.fractalType == .constructionPrimitive)
        #expect(decodedPrimitive.keyframes.allSatisfy {
            $0.formulaParamValues?[0] == 4 && $0.formulaParamValues?[1] == 2.5
        })
        // A file already in the primitive's own slots keeps its sizes and shell.
        var values = [Float](repeating: 0, count: 16)
        values[0] = 4; values[1] = 1.25
        values[FractalPrimitiveKind.hollowIndex] = 1
        values[FractalPrimitiveKind.shellThicknessIndex] = 0.05
        for index in primitiveScene.keyframes.indices { primitiveScene.keyframes[index].formulaParamValues = values }
        let reopened = try JSONDecoder().decode(AnimationScene.self, from: JSONEncoder().encode(primitiveScene))
        #expect(!reopened.keyframes.isEmpty)
        #expect(reopened.keyframes.allSatisfy { $0.formulaParamValues == values })
        let settings = RenderSettings()
        let manager = AnimationManager(renderSettings: settings)
        manager.currentScene = decodedPrimitive
        manager.play()
        let controls = ControlStateStore(renderSettings: settings)
        #expect(controls.hasActivePrimitives)
        #expect(controls.selectedPrimitive == .mandelboxSeed)
        manager.stop()
    }
}
