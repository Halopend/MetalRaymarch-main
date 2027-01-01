import Foundation
import Testing
@testable import Threshold

@Suite("SceneState — canonical capture and restore")
struct SceneStatePersistenceTests {

    @Test("Composed runtime domains retain the historical flat persistence format")
    func composedDomainWireCompatibility() throws {
        var quality = QualityConfig()
        quality.boundingSphereSkipEnabled = true
        quality.boundSpaceWidth = 7
        quality.coneMarchStrength = 0.31
        quality.renderQuality = 0.27
        let qualityData = try JSONEncoder().encode(quality)
        let flatQuality = try #require(JSONSerialization.jsonObject(with: qualityData) as? [String: Any])
        #expect(flatQuality["scene"] == nil)
        #expect(flatQuality["device"] == nil)
        #expect(flatQuality["boundingSphereSkipEnabled"] as? Bool == true)
        #expect(flatQuality["boundingShapeEnabled"] == nil)
        #expect(try JSONDecoder().decode(QualityConfig.self, from: qualityData) == quality)

        let sceneQuality = SceneQualityState(quality)
        let sceneData = try JSONEncoder().encode(sceneQuality)
        let flatScene = try #require(JSONSerialization.jsonObject(with: sceneData) as? [String: Any])
        #expect(flatScene["values"] == nil)
        #expect(flatScene["boundingShapeEnabled"] as? Bool == true)
        #expect(flatScene["boundingSphereSkipEnabled"] == nil)
        #expect(flatScene["renderQuality"] == nil)
        #expect(try JSONDecoder().decode(SceneQualityState.self, from: sceneData) == sceneQuality)

        var display = DisplayConfig()
        display.showMusicShortcuts = true
        display.platformEnabled = false
        display.spotlightBrightness = 2.3
        display.surfaceEffect = .standard
        let displayData = try JSONEncoder().encode(display)
        let flatDisplay = try #require(JSONSerialization.jsonObject(with: displayData) as? [String: Any])
        #expect(flatDisplay["scene"] == nil)
        #expect(flatDisplay["showMusicShortcuts"] as? Bool == true)
        #expect(flatDisplay["platformEnabled"] as? Bool == false)
        #expect(try JSONDecoder().decode(DisplayConfig.self, from: displayData) == display)
    }

    @Test("Scene and render snapshots stay independent of later live edits")
    func domainSnapshotIsolation() {
        let settings = RenderSettings()
        settings.withPersistenceSuppressed {
            settings.position = SIMD3(1, 2, 3)
            settings.platformEnabled = false
            settings.boundSpaceWidth = 7
            settings.spaceWarpStack = [SpaceWarpOpValue(kind: .mirror)]
            settings.manualOffsetMinDistance = 0.41
            settings.audioOffsetMinDistance = 0.17
        }
        let scene = SceneState(capturing: settings)
        let frame = settings.snapshot()
        settings.withPersistenceSuppressed {
            settings.position = .zero
            settings.platformEnabled = true
            settings.boundSpaceWidth = 4
            settings.spaceWarpStack = []
        }
        #expect(scene.geometry.position == SIMD3(1, 2, 3))
        #expect(frame.position == SIMD3(1, 2, 3))
        #expect(!scene.display.platformEnabled)
        #expect(!frame.platformEnabled)
        #expect(scene.quality.boundSpaceWidth == 7)
        #expect(frame.boundSpaceSize.x == 7)
        #expect(scene.space.warpStack.count == 1)
        #expect(frame.spaceWarpStack.count == 1)
        #expect(settings.manualOffsetMinDistance == 0.41)
        #expect(settings.audioOffsetMinDistance == 0.17)
    }

    @Test("Normalized scene edits honor post-decode edits and final-formula module gates")
    func normalizedLegacyAndModulePrecedence() throws {
        let source = RenderSettings()
        let preset = FractalPreset.fromSettings(source, name: "Editable compatibility projection")
        var decoded = try JSONDecoder().decode(FractalPreset.self, from: JSONEncoder().encode(preset))
        decoded.fractalType = .mandelbulb
        decoded.position = SIMD3(3, 2, 1)
        decoded.colorMix = 0.73
        decoded.glowEffect = .off
        decoded.modules = ["lighting": ModuleParamBlock(params: [
            "polarRotationDirection": .string("clockwise"),
            "polarRotationSpeed": .double(0.3),
            "glowEnabled": .bool(true),
            "glowIntensity": .double(0.62),
            "unrecognizedFutureField": .double(5)
        ])]
        let destination = RenderSettings()
        destination.withPersistenceSuppressed {
            destination.fractalType = .kleinian
            destination.manualOffsetMinDistance = 0.41
            destination.audioOffsetMinDistance = 0.17
        }
        let generation = destination.sceneLoadGeneration
        decoded.apply(to: destination, scope: .session)
        #expect(destination.fractalType == .mandelbulb)
        #expect(destination.position == SIMD3(3, 2, 1))
        #expect(destination.colorMix == 0.73)
        #expect(destination.glowEffect.enabled)
        #expect(destination.glowEffect.intensity == 0.62)
        #expect(destination.polarRotationEffect.direction == .clockwise)
        #expect(destination.polarRotationEffect.speed == 0.3)
        #expect(destination.manualOffsetMinDistance == 0)
        #expect(destination.audioOffsetMinDistance == 0)
        #expect(destination.sceneLoadGeneration == generation + 1)
    }

    @Test("Sparse legacy projection retains field-specific canonical fallback rules")
    func sparseLegacyProjectionFallbacks() throws {
        let source = RenderSettings()
        source.withPersistenceSuppressed {
            source.aoStrength = 0.6
            source.tonemapStrength = 0.7
            source.colorSchemeVibrance = 0.63
        }
        let preset = FractalPreset.fromSettings(source, name: "Sparse projection")
        var json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(preset)) as? [String: Any])
        for key in ["aoStrength", "tonemapStrength", "colorSchemeVibrance"] { json.removeValue(forKey: key) }
        let decoded = try JSONDecoder().decode(FractalPreset.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(decoded.sceneState?.color.aoStrength == 0.6)
        #expect(decoded.aoStrength == 0)
        #expect(decoded.tonemapStrength == 0)
        #expect(decoded.colorSchemeVibrance == 0.63)
        let restored = RenderSettings()
        decoded.apply(to: restored, scope: .session)
        #expect(restored.aoStrength == 0)
        #expect(restored.tonemapStrength == 0)
        #expect(restored.colorSchemeVibrance == 0.63)
    }

    private struct CanonicalOnlyPreset: Encodable {
        let id: UUID
        let name: String
        let createdAt: Date
        let schemaVersion: Int
        let sceneState: SceneState
    }

    @Test("Legacy scenes leave cone marching unchanged")
    func legacyConeMarching() throws {
        let quality = try JSONDecoder().decode(SceneQualityState.self, from: Data("{}".utf8))
        #expect(quality.coneMarchStrength == nil)
        let settings = RenderSettings()
        settings.withPersistenceSuppressed { settings.coneMarchStrength = 0.42 }
        var state = SceneState()
        state.quality = quality
        state.apply(to: settings, includePerformance: false, scope: .session)
        #expect(abs(settings.coneMarchStrength - 0.42) < 1e-5)
    }

    @Test("Scene transitions never restore geometry from another formula")
    func crossFormulaSceneTransitionUsesAuthoredFraming() {
        let settings = RenderSettings()
        settings.sceneTransitionDuration = 1
        settings.fractalType = .mandelbox
        settings.position = SIMD3<Float>(1, 2, 3)
        settings.targetPosition = settings.position

        settings.beginSceneTransitionSnapshot()
        settings.fractalType = .mandelbulb
        settings.position = SIMD3<Float>(9, 8, 7)
        settings.targetPosition = settings.position
        settings.commitSceneTransition()

        #expect(settings.position == SIMD3<Float>(9, 8, 7))
    }

    @Test("Same-formula transitions retain authored framing while easing shape")
    func sameFormulaSceneTransitionKeepsAuthoredFraming() {
        let settings = RenderSettings()
        settings.sceneTransitionDuration = 1
        settings.fractalType = .mandelbox
        settings.position = SIMD3<Float>(1, 2, 3)
        settings.targetPosition = settings.position
        settings.minDistance = 0.5
        settings.targetMinDistance = 0.5

        settings.beginSceneTransitionSnapshot()
        settings.position = SIMD3<Float>(9, 8, 7)
        settings.targetPosition = settings.position
        settings.minDistance = 1.5
        settings.targetMinDistance = 1.5
        settings.commitSceneTransition()

        #expect(settings.position == SIMD3<Float>(9, 8, 7))
        #expect(settings.targetPosition == SIMD3<Float>(9, 8, 7))
        #expect(settings.minDistance == 0.5)
        #expect(settings.targetMinDistance == 1.5)
    }

    @Test("v3 captures omitted scene lanes and preserves device preferences")
    func capturesCompleteSceneOwnedState() throws {
        let source = RenderSettings()
        source.withPersistenceSuppressed {
            source.coneMarchStrength = 0.27
            source.fractalType = .mandelbulb
            source.spaceWarpStrength = 1.25
            source.spaceWarpOrigin = SIMD3<Float>(0.4, -0.3, 0.8)
            source.spaceWarpAxis = SIMD3<Float>(1, 2, 3)
            source.infiniteZoomEnabled = true
            source.infiniteZoomRate = -0.42
            source.lightingPlay = true
            source.shadowsEnabled = false
            source.zoomFogCompensationEnabled = true
            source.coneMarchingEnabled = false
            source.hitDistance = 2

            var bubble = source.safetyBubbleConfig
            bubble.enabled = false
            bubble.mixedAutoShrinkEnabled = false
            bubble.mixedRadius = 0.72
            source.safetyBubbleConfig = bubble
        }

        let captured = FractalPreset.fromSettings(source, name: "Complete")
        #expect(captured.schemaVersion == FractalPreset.currentSchemaVersion)
        #expect(captured.sceneState?.schemaVersion == SceneState.currentSchemaVersion)

        let decoded = try JSONDecoder().decode(
            FractalPreset.self,
            from: try JSONEncoder().encode(captured)
        )

        let destination = RenderSettings()
        destination.withPersistenceSuppressed {
            // These are device/user preferences and must survive a shared scene.
            destination.showMusicShortcuts = true
            destination.coneMarchStrength = 0.61
            destination.adaptiveRenderQualityEnabled = false

            destination.spaceWarpStrength = 0
            destination.spaceWarpOrigin = .zero
            destination.infiniteZoomEnabled = false
            destination.lightingPlay = false
            destination.shadowsEnabled = true
            destination.zoomFogCompensationEnabled = false
            destination.coneMarchingEnabled = true
            destination.safetyBubbleEnabled = true
        }

        decoded.apply(to: destination, includePerformance: false, scope: .session)

        #expect(abs(destination.spaceWarpStrength - 1.25) < 1e-5)
        #expect(destination.spaceWarpOrigin == SIMD3<Float>(0.4, -0.3, 0.8))
        #expect(destination.spaceWarpAxis == SIMD3<Float>(1, 2, 3))
        #expect(destination.infiniteZoomEnabled)
        #expect(abs(destination.infiniteZoomRate - (-0.42)) < 1e-5)
        #expect(destination.lightingPlay)
        #expect(destination.shadowsEnabled == false)
        #expect(destination.zoomFogCompensationEnabled)
        #expect(destination.coneMarchingEnabled == false)
        #expect(destination.hitDistance == 2)
        #expect(destination.safetyBubbleEnabled == false)
        #expect(destination.safetyBubbleMixedAutoShrink == false)
        #expect(abs(destination.safetyBubbleMixedRadius - 0.72) < 1e-5)

        #expect(destination.showMusicShortcuts)
        #expect(abs(destination.coneMarchStrength - 0.27) < 1e-5)
        #expect(destination.adaptiveRenderQualityEnabled == false)
    }

    @Test("shared scene cannot disable comfort bubble; session rollback can")
    func safetyRestoreScope() {
        let source = RenderSettings()
        source.withPersistenceSuppressed { source.safetyBubbleEnabled = false }
        let preset = FractalPreset.fromSettings(source, name: "Bubble off")

        let sharedDestination = RenderSettings()
        sharedDestination.withPersistenceSuppressed { sharedDestination.safetyBubbleEnabled = true }
        preset.apply(to: sharedDestination, scope: .scene)
        #expect(sharedDestination.safetyBubbleEnabled)

        let sessionDestination = RenderSettings()
        sessionDestination.withPersistenceSuppressed { sessionDestination.safetyBubbleEnabled = true }
        preset.apply(to: sessionDestination, scope: .session)
        #expect(sessionDestination.safetyBubbleEnabled == false)
    }

    @MainActor
    @Test("New Scene makes an independent draft from the current edits and camera targets")
    func newSceneFromGrid() {
        let settings = RenderSettings()
        let pipeline = ParameterPipeline()
        let formula = FractalPrimitiveKind.sphere.formula
        let objects = [ScenePrimitive(kind: .box)]
        let stack = warpGroup([warpOp(.mengerFold)], iterations: 6)
        settings.withPersistenceSuppressed {
            settings.fractalType = .constructionPrimitive
            settings.formulaParams = FractalPrimitiveKind.sphere.bundledFormulaParams
            settings.scenePrimitives = objects
            settings.spaceWarpStack = stack
            settings.colorMix = 0.73
            settings.targetDetailScale = 3.5
            settings.targetPosition = SIMD3(1, 2, 3)
        }
        let draft = FractalGridView.newScenePreset(from: settings, pipeline: pipeline, embeddedFormula: formula)
        settings.withPersistenceSuppressed {
            settings.colorMix = 0.2
            settings.spaceWarpStack = []
        }
        let second = FractalGridView.newScenePreset(from: settings, pipeline: pipeline, embeddedFormula: formula)
        #expect(draft.id != second.id)
        #expect(second.colorMix == 0.2)
        #expect(draft.embeddedFormula == formula)

        let restored = RenderSettings()
        draft.apply(to: restored, includePerformance: false, resetEnvironment: true,
                    scope: AppModel.StaticSceneLoadOptions.currentSceneDraft.restoreScope)
        #expect(restored.fractalType == .constructionPrimitive)
        #expect(restored.scenePrimitives == objects)
        #expect(restored.spaceWarpStack == stack)
        #expect(restored.colorMix == 0.73)
        #expect(restored.detailScale == 3.5)
        #expect(restored.position == SIMD3(1, 2, 3))
    }

    @MainActor
    @Test("New Scene preserves manual ray steps without changing library load defaults")
    func newSceneKeepsManualQuality() {
        let settings = RenderSettings()
        settings.withPersistenceSuppressed {
            settings.fractalType = .mandelbox
            settings.baseMaxRaySteps = 64
        }
        let draft = FractalGridView.newScenePreset(from: settings, pipeline: ParameterPipeline(), embeddedFormula: nil)
        #expect(draft.embeddedFormula == nil)
        draft.apply(to: settings, scope: AppModel.StaticSceneLoadOptions.currentSceneDraft.restoreScope)
        #expect(settings.baseMaxRaySteps == 64)
        draft.apply(to: settings, scope: AppModel.StaticSceneLoadOptions().restoreScope)
        #expect(settings.baseMaxRaySteps == 88)
    }

    @Test("legacy scenes clear state lanes they could not encode")
    func legacySceneClearsNewLanes() throws {
        let json = """
        {
          "id": "00000000-0000-0000-0000-000000000321",
          "name": "Legacy",
          "createdAt": 0,
          "fractalIterations": 9,
          "maxRaySteps": 64,
          "colorMix": 0.5,
          "colorIterations": 8,
          "position": [0, 0, -1.2],
          "scale": 1,
          "fractalType": "mandelbox",
          "minDistance": 0.8,
          "fractalScale": 2.8,
          "foldingLimit": 1,
          "sphereRadius": 0.5
        }
        """
        let legacy = try JSONDecoder().decode(FractalPreset.self, from: Data(json.utf8))
        #expect(legacy.sceneState == nil)

        let destination = RenderSettings()
        destination.withPersistenceSuppressed {
            destination.scenePrimitives = [ScenePrimitive(kind: .box)]
            destination.spaceWarpStrength = 1.8
            destination.spaceWarpOrigin = SIMD3<Float>(1, 2, 3)
            destination.spaceWarpAxis = SIMD3<Float>(1, 0, 0)
            destination.infiniteZoomEnabled = true
            destination.infiniteZoomRate = -1
            destination.lightingPlay = true
            destination.shadowsEnabled = false
            destination.zoomFogCompensationEnabled = true
            destination.coneMarchingEnabled = false
            destination.vignetteStrength = 0
        }

        legacy.apply(to: destination)
        #expect(destination.scenePrimitives.isEmpty)
        #expect(destination.spaceWarpStrength == 0)
        #expect(destination.spaceWarpOrigin == .zero)
        #expect(destination.spaceWarpAxis == SIMD3<Float>(0, 1, 0))
        #expect(destination.infiniteZoomEnabled == false)
        #expect(abs(destination.infiniteZoomRate - 0.15) < 1e-5)
        #expect(destination.lightingPlay == false)
        #expect(destination.shadowsEnabled)
        #expect(destination.zoomFogCompensationEnabled == false)
        #expect(destination.coneMarchingEnabled)
        #expect(abs(destination.vignetteStrength - 1.0) < 1e-5)
    }

    @Test("flat-format scenes can turn cone marching off, and the flag round-trips")
    func flatSceneDisablesConeMarching() throws {
        let json = """
        {
          "id": "00000000-0000-0000-0000-000000000322",
          "name": "Flat cone off",
          "createdAt": 0,
          "fractalIterations": 9,
          "maxRaySteps": 64,
          "colorMix": 0.5,
          "colorIterations": 8,
          "position": [0, 0, -1.2],
          "scale": 1,
          "fractalType": "mandelbox",
          "minDistance": 0.8,
          "fractalScale": 2.8,
          "foldingLimit": 1,
          "sphereRadius": 0.5,
          "coneMarchingEnabled": false
        }
        """
        let flat = try JSONDecoder().decode(FractalPreset.self, from: Data(json.utf8))
        #expect(flat.sceneState == nil)
        let reencoded = try JSONDecoder().decode(FractalPreset.self, from: try JSONEncoder().encode(flat))
        #expect(reencoded.coneMarchingEnabled == false)

        let destination = RenderSettings()
        destination.withPersistenceSuppressed { destination.coneMarchingEnabled = true }
        reencoded.apply(to: destination)
        #expect(destination.coneMarchingEnabled == false)
    }

    @Test("seeded copies of bundled scenes inherit a later cone-marching opt-out")
    func seededCopyInheritsBundledConeOptOut() {
        let source = RenderSettings()
        let seeded = FractalPreset.fromSettings(source, name: "Seeded")
        var untouched = seeded
        untouched.coneMarchingEnabled = nil   // written before the flag existed
        var userChoice = seeded
        userChoice.coneMarchingEnabled = true  // the user turned it back on
        var bundled = seeded
        bundled.coneMarchingEnabled = false
        bundled.sceneState?.quality.coneMarchingEnabled = false
        let other = FractalPreset.fromSettings(source, name: "Unrelated")
        var otherUntouched = other
        otherUntouched.coneMarchingEnabled = nil

        let inherited = PresetManager.inheritingBundledConeMarchingDefaults(
            [untouched, otherUntouched], bundled: [bundled])
        #expect(inherited.changed)
        #expect(inherited.presets[0].coneMarchingEnabled == false)
        #expect(inherited.presets[0].sceneState?.quality.coneMarchingEnabled == false)
        #expect(inherited.presets[1].coneMarchingEnabled == nil)

        let kept = PresetManager.inheritingBundledConeMarchingDefaults([userChoice], bundled: [bundled])
        #expect(!kept.changed)
        #expect(kept.presets[0].coneMarchingEnabled == true)

        let destination = RenderSettings()
        destination.withPersistenceSuppressed { destination.coneMarchingEnabled = true }
        inherited.presets[0].apply(to: destination)
        #expect(destination.coneMarchingEnabled == false)
    }

    @Test("copies saved before a bundled scene got its Verified Engine look inherit it, later ones keep theirs")
    func seededCopyInheritsBundledEngineLook() throws {
        func hazy(_ intensity: Float, glow: Float) -> FractalPreset {
            var preset = FractalPreset.fromSettings(RenderSettings(), name: "Seeded")
            var config = SurfaceEffectConfig.standard; config.atmospheres = [AtmosphereLayer(effect: BundledAtmosphereEffects.surfaceHaze, values: [intensity])]
            preset.sceneState?.display.surfaceEffect = config
            preset.sceneState?.lighting.glowEffect = GlowEffect(enabled: false, intensity: glow)
            return preset
        }
        let old = hazy(3, glow: 3.2), other = FractalPreset.fromSettings(RenderSettings(), name: "Unrelated")
        var bundled = old, saved = old
        bundled.updatedAt = old.updatedAt + 10; bundled.sceneState = hazy(10, glow: 1).sceneState
        bundled.sceneState?.quality.hitDistance = 2; bundled.sceneState?.lighting.glowEffect.fadesWithFog = true
        saved.updatedAt = old.updatedAt + 20
        let result = PresetManager.inheritingBundledEngineLook([old, saved, other], bundled: [bundled])
        #expect(result.changed)
        #expect(result.presets.map { $0.sceneState?.quality.hitDistance } == [2, 0.5, 0.5])
        #expect(result.presets.map { $0.sceneState?.lighting.glowEffect.fadesWithFog } == [true, false, false])
        #expect(result.presets.map { $0.sceneState?.lighting.glowEffect.intensity }.prefix(2) == [1, 3.2])
        #expect(result.presets.map { $0.sceneState?.display.surfaceEffect?.atmosphereValue(at: 0) }.prefix(2) == [10, 3])
        #expect(!PresetManager.inheritingBundledEngineLook(result.presets, bundled: [bundled]).changed)
    }

    @Test("glow that fades with the fog is saved, and older scenes load without it")
    func glowFadeRoundTrip() throws {
        let on = GlowEffect(enabled: true, intensity: 0.4, fadesWithFog: true)
        #expect(try JSONDecoder().decode(GlowEffect.self, from: JSONEncoder().encode(on)).fadesWithFog)
        #expect(try !JSONDecoder().decode(GlowEffect.self, from: Data("{\"enabled\":true}".utf8)).fadesWithFog)
        let settings = RenderSettings(); settings.glowEffect = on
        #expect(settings.snapshot().glowFadesWithFog)
    }

    @Test("domain configs tolerate older empty payloads")
    func domainConfigsTolerateMissingKeys() throws {
        let geometry = try JSONDecoder().decode(GeometryConfig.self, from: Data("{}".utf8))
        let color = try JSONDecoder().decode(ColorConfig.self, from: Data("{}".utf8))

        #expect(geometry.fractalType == .mandelbox)
        #expect(geometry.worldRotation.real == 1)
        #expect(abs(geometry.fractalScale - 2.8) < 1e-5)
        #expect(color.colorScheme == .classic)
        #expect(abs(color.lightingSoftness - 0.35) < 1e-5)
        #expect(abs(color.vignetteStrength - 1.0) < 1e-5)
    }

    @Test("tinted effects preserve custom colors and default legacy payloads")
    func tintedEffectColorPersistence() throws {
        let legacyGlow = try JSONDecoder().decode(
            GlowEffect.self,
            from: Data(#"{"enabled":true,"intensity":0.4}"#.utf8)
        )
        let legacyBloom = try JSONDecoder().decode(
            BloomEffect.self,
            from: Data(#"{"enabled":true,"strength":0.25}"#.utf8)
        )

        #expect(legacyGlow.color == GlowEffect.defaultColor)
        #expect(legacyBloom.color == BloomEffect.defaultColor)

        let glow = GlowEffect(
            enabled: true,
            intensity: 0.7,
            color: SIMD3<Float>(0.2, 0.4, 0.8)
        )
        let bloom = BloomEffect(
            enabled: true,
            strength: 0.6,
            color: SIMD3<Float>(0.9, 0.3, 0.1)
        )

        let decodedGlow = try JSONDecoder().decode(
            GlowEffect.self,
            from: JSONEncoder().encode(glow)
        )
        let decodedBloom = try JSONDecoder().decode(
            BloomEffect.self,
            from: JSONEncoder().encode(bloom)
        )

        #expect(decodedGlow == glow)
        #expect(decodedBloom == bloom)
    }

    @Test("canonical audio mappings determine music-preset classification")
    func canonicalMusicClassification() {
        var preset = FractalPreset(name: "Music")
        var state = SceneState()
        state.audioReactive.musicReactiveMappings = [
            MusicReactiveTarget.glow.defaultMapping(enabled: true)
        ]
        preset.sceneState = state
        preset.musicReactiveMappings = nil
        preset.audioReactiveConfig = nil
        #expect(preset.hasMusicReactiveMappings)
    }

    @Test("schema-3 canonical-only documents decode, apply, and re-encode without flat defaults stomping state")
    func canonicalOnlyDocument() throws {
        var state = SceneState()
        state.geometry.fractalType = .mandelbulb
        state.geometry.formulaParams = FractalModelType.mandelbulb.defaultFormulaParams()
        state.geometry.position = SIMD3<Float>(1, -2, 3)
        state.geometry.scale = 2.25
        state.color.cellShadingEnabled = true
        state.color.cellShadingLevels = 7
        state.lighting.glowEffect = GlowEffect(
            enabled: true,
            intensity: 0.81,
            color: SIMD3<Float>(0.12, 0.34, 0.56)
        )
        state.display.platformEnabled = false
        state.quality.boundingShapeEnabled = true
        state.quality.boundingShapeType = SafetyBubbleShapePreset.icosahedron.storedValue
        state.space.warpStrength = 0.93
        state.motion.infiniteZoomEnabled = true

        let document = CanonicalOnlyPreset(
            id: UUID(),
            name: "Canonical only",
            createdAt: Date(timeIntervalSinceReferenceDate: 123),
            schemaVersion: FractalPreset.currentSchemaVersion,
            sceneState: state
        )
        let decoded = try JSONDecoder().decode(
            FractalPreset.self,
            from: JSONEncoder().encode(document)
        )
        let redecoded = try JSONDecoder().decode(
            FractalPreset.self,
            from: JSONEncoder().encode(decoded)
        )

        let destination = RenderSettings()
        redecoded.apply(to: destination, includePerformance: false, scope: .session)

        #expect(destination.fractalType == .mandelbulb)
        #expect(destination.position == SIMD3<Float>(1, -2, 3))
        #expect(abs(destination.scale - 2.25) < 1e-5)
        #expect(destination.cellShadingEnabled)
        #expect(abs(destination.cellShadingLevels - 7) < 1e-5)
        #expect(destination.glowEffect.enabled)
        #expect(abs(destination.glowEffect.intensity - 0.81) < 1e-5)
        #expect(destination.glowEffect.color == SIMD3<Float>(0.12, 0.34, 0.56))
        #expect(destination.platformEnabled == false)
        #expect(destination.boundingSphereSkipEnabled)
        #expect(destination.boundingShapeType == SafetyBubbleShapePreset.icosahedron.storedValue)
        #expect(abs(destination.spaceWarpStrength - 0.93) < 1e-5)
        #expect(destination.infiniteZoomEnabled)
    }

    @Test("scene primitive instances preserve kind, identity, dimensions, and exact placement")
    func scenePrimitiveRoundTrip() throws {
        let sphereID = UUID()
        let torusID = UUID()
        let source = RenderSettings()
        source.scenePrimitives = [
            ScenePrimitive(
                id: sphereID,
                kind: .sphere,
                position: SIMD3<Float>(1.125, -2.25, 3.5),
                scale: 0.75,
                dimensions: SIMD3<Float>(1.4, 0, 0)
            ),
            ScenePrimitive(
                id: torusID,
                kind: .torus,
                position: SIMD3<Float>(-4, -0.8, 2),
                scale: 1.25
            )
        ]

        let preset = FractalPreset.fromSettings(source, name: "Assembly")
        let decoded = try JSONDecoder().decode(
            FractalPreset.self,
            from: JSONEncoder().encode(preset)
        )
        let destination = RenderSettings()
        decoded.apply(to: destination, includePerformance: false, scope: .session)

        #expect(destination.scenePrimitives.count == 2)
        #expect(destination.scenePrimitives[0].id == sphereID)
        #expect(destination.scenePrimitives[0].kind == .sphere)
        #expect(destination.scenePrimitives[0].position == SIMD3<Float>(1.125, -2.25, 3.5))
        #expect(destination.scenePrimitives[0].scale == 0.75)
        #expect(destination.scenePrimitives[0].dimensions == SIMD3<Float>(1.4, 0, 0))
        #expect(destination.scenePrimitives[1].id == torusID)
        #expect(destination.scenePrimitives[1].kind == .torus)
        #expect(destination.scenePrimitives[1].position == SIMD3<Float>(-4, -0.8, 2))
    }

    @Test("a scene referencing a removed primitive kind still decodes without it")
    func removedPrimitiveKindIsDropped() throws {
        var geometry = GeometryConfig()
        geometry.scenePrimitives = [
            ScenePrimitive(kind: .sphere, position: SIMD3<Float>(1, 2, 3)),
            ScenePrimitive(kind: .torus)
        ]
        let json = try #require(String(data: JSONEncoder().encode(geometry), encoding: .utf8))
        let legacy = json.replacingOccurrences(of: "\"torus\"", with: "\"benchy\"")
        #expect(legacy != json)

        let decoded = try JSONDecoder().decode(GeometryConfig.self, from: Data(legacy.utf8))
        #expect(decoded.scenePrimitives.count == 1)
        #expect(decoded.scenePrimitives[0].kind == .sphere)
        #expect(decoded.scenePrimitives[0].position == SIMD3<Float>(1, 2, 3))
    }

    @Test("scene primitive array is capped at the GPU ABI limit")
    func scenePrimitiveLimit() {
        let settings = RenderSettings()
        settings.scenePrimitives = (0..<(ScenePrimitive.maximumCount + 3)).map {
            ScenePrimitive(kind: .box, position: SIMD3<Float>(Float($0), 0, 0))
        }
        #expect(settings.scenePrimitives.count == ScenePrimitive.maximumCount)
        #expect(settings.snapshot().scenePrimitives.count == ScenePrimitive.maximumCount)
    }

    @Test("lifecycle flush commits the pending user-origin snapshot, not later scene mutations")
    func persistenceOriginBoundary() {
        let defaults = UserDefaults.standard
        let key = SettingsPersistence.Domain.quality.rawValue
        let original = defaults.data(forKey: key)
        defer {
            if let original {
                defaults.set(original, forKey: key)
            } else {
                defaults.removeObject(forKey: key)
            }
        }

        let settings = RenderSettings()
        settings.withPersistenceSuppressed {
            settings.shadowsEnabled = true
            settings.overRelaxationMax = 1.1
        }

        // Explicit user edit captures this complete quality-domain instant.
        settings.overRelaxationMax = 1.53
        // A subsequent scene apply changes the live renderer but is not a new
        // preference write and therefore must not alter the pending payload.
        settings.withPersistenceSuppressed {
            settings.shadowsEnabled = false
        }
        SettingsPersistence.flushPendingSaves()

        let persisted = SettingsPersistence.load(QualityConfig.self, domain: .quality)
        #expect(abs((persisted?.overRelaxationMax ?? -1) - 1.53) < 1e-5)
        #expect(persisted?.shadowsEnabled == true)
        #expect(settings.shadowsEnabled == false)
    }
}
