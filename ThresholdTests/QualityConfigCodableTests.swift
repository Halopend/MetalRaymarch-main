//
//  QualityConfigCodableTests.swift
//  ThresholdTests
//
//  Guards the Codable round-trip of the cone-coverage AA accel toggle
//  (coneCoverageAAEnabled). QualityConfig is device-local (not scene-persisted),
//  but it IS Codable and persisted to UserDefaults via SettingsPersistence, so a
//  new field must survive encode → decode and default to false when a key is
//  absent (old settings blobs). Mirrors the established smartAdvanceEnabled
//  pattern; see [[preset-persistence-dropped-fields]].
//

import Testing
import Foundation
@testable import Threshold

@Suite("QualityConfig — raymarch accelerator persistence")
struct QualityConfigCodableTests {
    @Test("Render scale sticks to half the displayed budget and releases on either side")
    func resolutionDragSnap() {
        let maximum = QualityConfig.maximumResolutionScale
        for percent in 47...53 {
            let scale = Float(percent) / 100 * maximum
            let expected = (48...52).contains(percent) ? maximum / 2 : scale
            #expect(QualityConfig.snapResolutionDrag(scale) == expected)
        }
    }


    @Test("Stable shader baking defaults on and the device's choice survives restoration")
    func shaderBakingPreference() throws {
        let decoder = JSONDecoder()
        let legacy = try decoder.decode(QualityConfig.self, from: Data("{}".utf8))
        #expect(legacy.bakeStableShaderParameters)
        let settings = RenderSettings()
        let saved = try settings.withPersistenceSuppressed {
            settings.bakeStableShaderParameters = false
            return try JSONEncoder().encode(settings.qualityConfig)
        }
        let restored = try decoder.decode(QualityConfig.self, from: saved)
        settings.qualityConfig = restored
        #expect(!settings.snapshot().deviceQuality.bakeStableShaderParameters)
        let scene = try JSONEncoder().encode(SceneQualityState(restored))
        let object = try #require(JSONSerialization.jsonObject(with: scene) as? [String: Any])
        #expect(object["bakeStableShaderParameters"] == nil)
    }

    @Test("The platform minimum survives quality persistence and live restoration")
    func minimumResolutionRoundTrip() throws {
        #if os(iOS)
        #expect(QualityConfig.minimumResolutionScale == 0.10)
        #expect(QualityConfig.maximumResolutionScale == 0.50)
        #expect(ControlCatalog.resolutionScale.range.upperBound == 0.50)
        #else
        #if os(macOS)
        #expect(QualityConfig.minimumResolutionScale == 0.30)
        #else
        #expect(QualityConfig.minimumResolutionScale == 0.33)
        #endif
        #expect(QualityConfig.maximumResolutionScale == 1.0)
        #expect(ControlCatalog.resolutionScale.range.upperBound == 1.0)
        #endif
        var config = QualityConfig()
        config.resolutionScale = QualityConfig.minimumResolutionScale
        config.clamp()
        let restored = try JSONDecoder().decode(QualityConfig.self, from: JSONEncoder().encode(config))
        let settings = RenderSettings()
        settings.qualityConfig = restored
        #expect(settings.resolutionScale == QualityConfig.minimumResolutionScale)
        settings.resolutionScale = 0
        #expect(settings.resolutionScale == QualityConfig.minimumResolutionScale)
    }

    @Test("Legacy acceleration settings cannot restore retired render paths or distance LOD")
    func retiredAccelerationRestoration() throws {
        let legacy = try JSONDecoder().decode(
            QualityConfig.self,
            from: Data(#"{"tileSize":8,"distanceLODStrength":1.0,"smartAdvanceEnabled":true,"coneMarchStrength":0.4,"shadowsEnabled":false}"#.utf8)
        )
        let settings = RenderSettings()
        settings.qualityConfig = legacy
        for spec in [ControlCatalog.distanceLODStrength, ControlCatalog.overRelaxationMax] {
            let descriptor = try #require(ParameterCatalog.allDescriptors.first { $0.id == spec.id })
            #expect(descriptor.placement == .internalOnly)
            #expect(descriptor.placement.route == nil)
            #expect(descriptor.placement.presentations.isEmpty)
        }
        #expect(settings.tileSize == 0)
        #expect(settings.distanceLODStrength == 0)
        #expect(settings.snapshot().distanceLODStrength == 0)
        #expect(settings.qualityConfig.tileSize == 0)
        #expect(settings.qualityConfig.distanceLODStrength == 0)
        #expect(settings.smartAdvanceEnabled)
        #expect(abs(settings.coneMarchStrength - 0.4) < 0.0001)
        #expect(!settings.shadowsEnabled)

        settings.tileSize = 8
        settings.distanceLODStrength = 0.75
        #expect(settings.tileSize == 0)
        #expect(settings.snapshot().distanceLODStrength == 0)
    }

    @Test("Legacy ray history flags are ignored and omitted on re-encode")
    func ignoresLegacyRayHistoryFlags() throws {
        let retiredKeys = ["coarsePrepassWarmStartEnabled", "warmStartEnabled",
                           "computeTemporalReprojectionEnabled", "coherentPacketEnabled"]
        var object: [String: Any] = ["tileSize": 8, "coneMarchStrength": 0.4, "smartAdvanceEnabled": true]
        for key in retiredKeys { object[key] = true }
        let data = try JSONSerialization.data(withJSONObject: object)
        let config = try JSONDecoder().decode(QualityConfig.self, from: data)
        #expect(config.tileSize == 8)
        #expect(config.coneMarchStrength == 0.4)
        #expect(config.smartAdvanceEnabled)
        let encoded = try JSONEncoder().encode(config)
        let saved = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        for key in retiredKeys { #expect(saved[key] == nil) }
        #expect(try JSONDecoder().decode(QualityConfig.self, from: encoded) == config)
    }

    @Test("default resolution matches the platform's Low preset")
    func resolutionDefaults() {
#if os(iOS)
        #expect(QualityConfig().resolutionScale == 0.25)
        #expect(ControlCatalog.resolutionScale.defaultValue == 0.25)
        #expect(QualityConfig.minimumResolutionScale == 0.10)
#else
        #expect(QualityConfig().resolutionScale == 0.33)
        #expect(ControlCatalog.resolutionScale.defaultValue == 0.33)
        #if os(macOS)
        #expect(QualityConfig.minimumResolutionScale == 0.30)
        #else
        #expect(QualityConfig.minimumResolutionScale == 0.33)
        #endif
#endif

        #if os(macOS) || os(iOS)
        #expect(RenderSettings().resolutionScale == QualityConfig.defaultResolutionScale)
        #endif
    }

    @Test("detail budget presets scale from the platform ceiling")
    func detailBudgetPresetsUsePlatformCeiling() {
        #if os(iOS)
        #expect(DetailBudgetPreset.visiblePresets.count == 6)
        #expect(DetailBudgetPreset.minimum.scale == 0.10)
        #expect(DetailBudgetPreset.veryLow.scale == 0.20)
        #expect(DetailBudgetPreset.low.scale == 0.25)
        #expect(abs(DetailBudgetPreset.medium.scale - (1.0 / 3.0)) < 0.0001)
        #expect(abs(DetailBudgetPreset.high.scale - (5.0 / 12.0)) < 0.0001)
        #expect(DetailBudgetPreset.full.scale == 0.50)
        #expect(QualityConfig.displayedResolutionPercent(DetailBudgetPreset.minimum.scale) == 20)
        #expect(QualityConfig.displayedResolutionPercent(DetailBudgetPreset.veryLow.scale) == 40)
        #expect(QualityConfig.displayedResolutionPercent(DetailBudgetPreset.low.scale) == 50)
        #expect(QualityConfig.displayedResolutionPercent(DetailBudgetPreset.medium.scale) == 67)
        #expect(QualityConfig.displayedResolutionPercent(DetailBudgetPreset.high.scale) == 83)
        #expect(QualityConfig.displayedResolutionPercent(DetailBudgetPreset.full.scale) == 100)
        #else
        #expect(DetailBudgetPreset.visiblePresets.count == 4)
        #expect(DetailBudgetPreset.low.scale == 0.33)
        #expect(DetailBudgetPreset.medium.scale == 0.50)
        #expect(DetailBudgetPreset.high.scale == 0.75)
        #expect(DetailBudgetPreset.full.scale == 1.0)
        #expect(QualityConfig.displayedResolutionPercent(DetailBudgetPreset.low.scale) == 33)
        #expect(QualityConfig.displayedResolutionPercent(DetailBudgetPreset.full.scale) == 100)
        #endif
    }

    @Test("quality restoration clamps old resolution values to platform maximum")
    func restoredResolutionRespectsPlatformMaximum() throws {
        var config = try JSONDecoder().decode(
            QualityConfig.self,
            from: Data(#"{"resolutionScale":1.0}"#.utf8)
        )
        config.clamp()
        #expect(config.resolutionScale == QualityConfig.maximumResolutionScale)

        let settings = RenderSettings()
        settings.qualityConfig = config
        #expect(settings.resolutionScale == QualityConfig.maximumResolutionScale)
        settings.resolutionScale = 1.0
        #expect(settings.resolutionScale == QualityConfig.maximumResolutionScale)
    }

    @Test("Vision Pro starts with fixed scaling and preserves explicit Auto Quality choices")
    func visionRenderQualityDefaults() throws {
        #expect(QualityConfig.visionDefaultRenderQuality == 0.8)
        #expect(QualityConfig().renderQuality == 0.8)
        #expect(!QualityConfig().adaptiveRenderQualityEnabled)
        let automatic = try JSONDecoder().decode(QualityConfig.self,
            from: Data(#"{"adaptiveRenderQualityEnabled":true,"renderQuality":0.6}"#.utf8))
        #expect(automatic.adaptiveRenderQualityEnabled && automatic.renderQuality == 0.6)
        let manual = try JSONDecoder().decode(QualityConfig.self,
            from: Data(#"{"adaptiveRenderQualityEnabled":false,"visionUpscaleScale":0.75}"#.utf8))
        #expect(!manual.adaptiveRenderQualityEnabled && manual.visionUpscaleScale == 0.75)
        #expect(QualityConfig().visionUpscaleScale == 0.5)

        // The live settings and the Codable fallback agree, so a settings blob
        // missing the renderQuality key decodes to the same default.
        #expect(RenderSettings().renderQuality == 0.8)
        let legacy = try JSONDecoder().decode(QualityConfig.self, from: Data("{}".utf8))
        #expect(legacy.renderQuality == 0.8)

        // The governor seeds from the ceiling, so a fresh install's first
        // frame targets the 80% ceiling.
        var controller = AdaptiveRenderQualityController()
        let seeded = controller.update(
            smoothedFPS: 90,
            ceiling: QualityConfig().renderQuality,
            sceneFloor: QualityConfig.visionMinRenderQuality,
            now: 1.0,
            enabled: true
        )
        #expect(abs(seeded - 0.8) < 0.0001)
    }

    @Test("first launch quality is the Low preset")
    func firstLaunchQualityIsLowPreset() {
        // Fresh-install budgets must sit exactly on the Low preset so the UI's
        // preset chips highlight Low on first launch (see QualityPreset.detect).
        #expect(QualityConfig().baseFractalIterations == QualityPreset.low.fractalIterations)
        #expect(QualityConfig().baseMaxRaySteps == QualityPreset.low.raySteps)
        #expect(QualityPreset.detect(
            fractalIterations: QualityConfig().baseFractalIterations,
            raySteps: QualityConfig().baseMaxRaySteps
        ) == .low)

        #if os(macOS) || os(iOS)
        #expect(RenderSettings().baseFractalIterations == QualityPreset.low.fractalIterations)
        #expect(RenderSettings().baseMaxRaySteps == QualityPreset.low.raySteps)
        #endif

        // Slider reset defaults agree with the first-launch state.
        #expect(ControlCatalog.iterations.defaultValue == Float(QualityPreset.low.fractalIterations))
        #expect(ControlCatalog.maxRaySteps.defaultValue == Float(QualityPreset.low.raySteps))

        // A settings blob missing the quality keys decodes to the same default.
        let legacy = try? JSONDecoder().decode(QualityConfig.self, from: Data("{}".utf8))
        #expect(legacy?.baseFractalIterations == QualityPreset.low.fractalIterations)
        #expect(legacy?.baseMaxRaySteps == QualityPreset.low.raySteps)
    }

    @Test("first-launch opening scene does not stomp the Low preset")
    @MainActor
    func openingSceneKeepsLowPreset() {
        // On a fresh install restoreLastState finds no saved last state and
        // applies mandelboxDefaultPreset(). That preset must carry the Low
        // budget, and applying it must leave the device at Low.
        let opening = PresetManager.mandelboxDefaultPreset()
        #expect(opening.fractalIterations == QualityPreset.low.fractalIterations)
        #expect(opening.maxRaySteps == 88)

        let fresh = RenderSettings()
        #expect(fresh.baseFractalIterations == QualityPreset.low.fractalIterations)
        opening.apply(to: fresh, scope: .session)
        #expect(fresh.baseFractalIterations == QualityPreset.low.fractalIterations)
        #expect(fresh.baseMaxRaySteps == 88)

        // A preset created without explicit quality carries the same Low budget
        // (FractalPreset's placeholder defaults), so scene captures from a fresh
        // install and legacy keyless scene files stay Low too.
        let blank = FractalPreset(name: "Blank")
        #expect(blank.fractalIterations == QualityPreset.low.fractalIterations)
        #expect(blank.maxRaySteps == QualityPreset.low.raySteps)
    }

    @Test("legacy quality without resolution preserves native fallback")
    func legacyResolutionFallback() throws {
        let legacy = try JSONDecoder().decode(QualityConfig.self, from: Data("{}".utf8))
        #expect(legacy.resolutionScale == 1.0)
    }

    @Test("cone marching defaults to 84 percent")
    func coneMarchingDefaults() throws {
        #expect(QualityConfig().coneMarchStrength == 0.84)
        #expect(ControlCatalog.coneMarchStrength.defaultValue == 0.84)

        let legacy = try JSONDecoder().decode(QualityConfig.self, from: Data("{}".utf8))
        #expect(legacy.coneMarchStrength == 0.84)
    }

    @Test("cone marching supports the extended 200 percent range")
    func coneMarchingExtendedRange() {
        #expect(ControlCatalog.coneMarchStrength.range == 0.0...2.0)

        var config = QualityConfig()
        config.coneMarchStrength = 1.5
        config.clamp()
        #expect(config.coneMarchStrength == 1.5)

        config.coneMarchStrength = 3.0
        config.clamp()
        #expect(config.coneMarchStrength == 2.0)

        let projection = RenderPrecompute.makePerspectiveProjection(
            fovyRadians: .pi / 2,
            aspect: 1,
            nearZ: 0.1,
            farZ: 500
        )
        let formerMaximum = RenderPrecompute.coneMarchScale(
            strength: 1,
            sceneEnabled: true,
            projection: projection,
            viewportHeight: 1_000
        )
        let extendedMaximum = RenderPrecompute.coneMarchScale(
            strength: 2,
            sceneEnabled: true,
            projection: projection,
            viewportHeight: 1_000
        )
        #expect(abs(extendedMaximum - formerMaximum * 2) < 1e-8)
        let sceneDisabled = RenderPrecompute.coneMarchScale(
            strength: 2,
            sceneEnabled: false,
            projection: projection,
            viewportHeight: 1_000
        )
        #expect(sceneDisabled == 0)
    }

    @Test("render quality rejects non-finite values")
    func renderQualitySanitization() {
        #expect(QualityConfig.clampedVisionRenderQuality(.nan) == QualityConfig.visionDefaultRenderQuality)
        #expect(QualityConfig.clampedVisionRenderQuality(.infinity) == QualityConfig.visionDefaultRenderQuality)
        #expect(QualityConfig.clampedVisionRenderQuality(-.infinity) == QualityConfig.visionDefaultRenderQuality)

        var config = QualityConfig()
        config.renderQuality = .nan
        config.clamp()
        #expect(config.renderQuality == QualityConfig.visionDefaultRenderQuality)
    }

    @Test("smart advance: on by default, explicit choice kept")
    func smartAdvanceDefaultsAndExplicitChoice() throws {
        let defaults = QualityConfig()
        #expect(defaults.smartAdvanceEnabled == true)

        let legacy = try JSONDecoder().decode(QualityConfig.self, from: Data("{}".utf8))
        #expect(legacy.smartAdvanceEnabled == QualityConfig.defaultSmartAdvanceEnabled)

        var explicitChoices = defaults
        explicitChoices.smartAdvanceEnabled = !defaults.smartAdvanceEnabled
        let decoded = try JSONDecoder().decode(
            QualityConfig.self,
            from: JSONEncoder().encode(explicitChoices)
        )
        #expect(decoded.smartAdvanceEnabled == !defaults.smartAdvanceEnabled)
    }

    @Test("coneCoverageAAEnabled survives encode → decode")
    func coneCoverageAARoundTrips() throws {
        var config = QualityConfig()
        #expect(config.coneCoverageAAEnabled == false)   // default off

        config.coneCoverageAAEnabled = true
        let data = try JSONEncoder().encode(config)
        let decoded = try JSONDecoder().decode(QualityConfig.self, from: data)
        #expect(decoded.coneCoverageAAEnabled == true)
    }

    @Test("coneCoverageAAEnabled defaults to false when the key is absent")
    func coneCoverageAADefaultsWhenMissing() throws {
        // An old settings blob with no coneCoverageAAEnabled key must decode to the
        // safe default rather than throwing.
        let json = Data("{}".utf8)
        let decoded = try JSONDecoder().decode(QualityConfig.self, from: json)
        #expect(decoded.coneCoverageAAEnabled == false)
    }

    @Test("Vision upscale scale: old blobs decode to the 50% default, resolutionScale never drives it, values round-trip")
    func visionUpscaleScaleCodable() throws {
        #expect(QualityConfig.visionDefaultUpscaleScale == 0.5)
        #expect(QualityConfig().visionUpscaleScale == 0.5)
        #expect(DeviceQualityValues().visionUpscaleScale == 0.5)

        // A blob from before the field existed.
        let old = try JSONDecoder().decode(
            QualityConfig.self,
            from: Data(#"{"renderQuality":0.5,"coneMarchStrength":0.4,"adaptiveRenderQualityEnabled":false}"#.utf8))
        #expect(old.visionUpscaleScale == 0.5)
        #expect(old.renderQuality == 0.5)

        // The Mac/iOS input scale is a different setting.
        let halfResolution = try JSONDecoder().decode(
            QualityConfig.self, from: Data(#"{"resolutionScale":0.75,"renderQuality":0.4}"#.utf8))
        #expect(halfResolution.resolutionScale == 0.75)
        #expect(halfResolution.visionUpscaleScale == 0.5)
        let restoredSettings = RenderSettings()
        restoredSettings.withPersistenceSuppressed {
            restoredSettings.qualityConfig = halfResolution
            #expect(restoredSettings.visionUpscaleScale == 0.5)
        }

        for scale in QualityConfig.visionUpscaleScaleOptions {
            var config = QualityConfig()
            config.visionUpscaleScale = scale
            let data = try JSONEncoder().encode(config)
            let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
            #expect((object["visionUpscaleScale"] as? NSNumber)?.floatValue == scale)
            let restored = try JSONDecoder().decode(QualityConfig.self, from: data)
            #expect(restored.visionUpscaleScale == scale)
            #expect(restored == config)
        }

        // Out-of-range stored values are brought into range on decode.
        let tooSmall = try JSONDecoder().decode(QualityConfig.self, from: Data(#"{"visionUpscaleScale":0.1}"#.utf8))
        #expect(tooSmall.visionUpscaleScale == 0.33)
        let tooLarge = try JSONDecoder().decode(QualityConfig.self, from: Data(#"{"visionUpscaleScale":3}"#.utf8))
        #expect(tooLarge.visionUpscaleScale == 1)

        // Device preference: never written into a scene.
        var config = QualityConfig()
        config.visionUpscaleScale = 0.5
        let scene = try JSONEncoder().encode(SceneQualityState(config))
        let sceneObject = try #require(JSONSerialization.jsonObject(with: scene) as? [String: Any])
        #expect(sceneObject["visionUpscaleScale"] == nil)
    }

    @Test("Vision upscale scale: clamp, options, live setting and the control-store key path")
    func visionUpscaleScaleClamp() {
        #expect(QualityConfig.visionUpscaleScaleOptions == [1.0, 0.75, 0.67, 0.5, 0.4, 0.33])
        #expect(QualityConfig.visionUpscaleScaleOff == 1)
        #expect(QualityConfig.clampedVisionUpscaleScale(0.75) == 0.75)
        #expect(QualityConfig.clampedVisionUpscaleScale(0.2) == 0.33)
        #expect(QualityConfig.clampedVisionUpscaleScale(-1) == 0.33)
        #expect(QualityConfig.clampedVisionUpscaleScale(1.5) == 1)
        for value in [Float.nan, .infinity, -.infinity] {
            #expect(QualityConfig.clampedVisionUpscaleScale(value) == 1)
        }
        // A picker always has a selection, whatever is stored.
        #expect(QualityConfig.nearestVisionUpscaleScaleOption(2.0 / 3.0) == 0.67)
        #expect(QualityConfig.nearestVisionUpscaleScaleOption(0.7) == 0.67)
        #expect(QualityConfig.nearestVisionUpscaleScaleOption(0.72) == 0.75)
        #expect(QualityConfig.nearestVisionUpscaleScaleOption(0.9) == 1)
        #expect(QualityConfig.nearestVisionUpscaleScaleOption(0.3) == 0.33)
        #expect(QualityConfig.nearestVisionUpscaleScaleOption(0.45) == 0.4)
        #expect(QualityConfig.nearestVisionUpscaleScaleOption(.nan) == 1)
        for option in QualityConfig.visionUpscaleScaleOptions {
            #expect(QualityConfig.nearestVisionUpscaleScaleOption(option) == option)
        }

        var config = QualityConfig()
        config.visionUpscaleScale = .nan
        config.clamp()
        #expect(config.visionUpscaleScale == 1)
        config.visionUpscaleScale = 0.25
        config.clamp()
        #expect(config.visionUpscaleScale == 0.33)

        let settings = RenderSettings()
        settings.withPersistenceSuppressed {
            #expect(settings.visionUpscaleScale == 0.5)
            settings.visionUpscaleScale = 0.67
            #expect(settings.visionUpscaleScale == 0.67)
            #expect(settings.qualityConfig.visionUpscaleScale == 0.67)
            settings.visionUpscaleScale = 0.1
            #expect(settings.visionUpscaleScale == 0.33)
            settings.visionUpscaleScale = .nan
            #expect(settings.visionUpscaleScale == 1)
            // The form `ControlStateStore.push` writes through.
            let keyPath: ReferenceWritableKeyPath<RenderSettings, Float> = \.visionUpscaleScale
            settings[keyPath: keyPath] = 0.75
            #expect(settings.visionUpscaleScale == 0.75)
            var restored = settings.qualityConfig
            restored.visionUpscaleScale = 7
            settings.qualityConfig = restored
            #expect(settings.visionUpscaleScale == 1)
            // The Mac/iOS scale is untouched by it and does not touch it.
            let resolution = settings.resolutionScale
            settings.visionUpscaleScale = 0.5
            #expect(settings.resolutionScale == resolution)
            settings.resolutionScale = QualityConfig.minimumResolutionScale
            #expect(settings.visionUpscaleScale == 0.5)
        }
    }

    @Test("A stored scale between options is snapped to one, so the picker and the renderer agree on whether the upscale is on")
    func visionUpscaleScaleSnapsToAnOption() throws {
        // 0.9 used to be kept: the picker showed Off (nearest option) while the
        // renderer, whose threshold is 0.985, upscaled every frame.
        #expect(FoveatedUpscale.engages(0.9))
        let settings = RenderSettings()
        try settings.withPersistenceSuppressed {
            var value: Float = 0.3
            while value <= 1.2 {
                let option = QualityConfig.nearestVisionUpscaleScaleOption(value)
                #expect(QualityConfig.visionUpscaleScaleOptions.contains(option))
                // Every way a value reaches the stored setting.
                settings.visionUpscaleScale = value
                #expect(settings.visionUpscaleScale == option, "setter, \(value)")
                var config = settings.qualityConfig
                config.visionUpscaleScale = value
                settings.qualityConfig = config
                #expect(settings.visionUpscaleScale == option, "config, \(value)")
                var clamped = QualityConfig()
                clamped.visionUpscaleScale = value
                clamped.clamp()
                #expect(clamped.visionUpscaleScale == option, "clamp, \(value)")
                let decoded = try JSONDecoder().decode(QualityConfig.self,
                                                       from: Data("{\"visionUpscaleScale\":\(value)}".utf8))
                #expect(decoded.visionUpscaleScale == option, "decode, \(value)")
                // What the picker shows as Off is what the renderer leaves off.
                let rendered = settings.resolvedVisionUpscaleScale(override: nil)
                #expect(rendered == option)
                #expect(FoveatedUpscale.engages(rendered) == (option != QualityConfig.visionUpscaleScaleOff),
                        "stored \(value) shows \(option) but engages \(FoveatedUpscale.engages(rendered))")
                #expect(QualityConfig.resolvedVisionUpscaleScale(value, override: nil) == option)
                value += 0.004
            }
        }
    }

    @Test("THRESHOLD_VISION_UPSCALE overrides the stored scale for the run and never trips on bad input")
    func visionUpscaleScaleOverride() {
        func resolved(_ stored: Float, _ override: String?) -> Float {
            QualityConfig.resolvedVisionUpscaleScale(stored, override: override)
        }
        #expect(resolved(0.75, nil) == 0.75)
        #expect(resolved(0.75, "") == 0.75)
        #expect(resolved(0.75, "off") == 1)
        #expect(resolved(0.75, " OFF\n") == 1)
        #expect(resolved(1, "0.5") == 0.5)
        #expect(resolved(1, " 0.67 ") == 0.67)
        #expect(resolved(0.5, "1") == 1)
        #expect(resolved(1, "0.1") == 0.33)
        #expect(resolved(0.75, "4") == 1)
        // Not a usable number: the stored value stands.
        for junk in ["nan", "inf", "-inf", "half", "0,5", "on"] {
            #expect(resolved(0.75, junk) == 0.75, "override \(junk)")
        }
        // The stored value is sanitised too.
        #expect(resolved(.nan, nil) == 1)
        #expect(resolved(0.2, "junk") == 0.33)

        // A benchmark sweep's forced-off wins over the override and the setting.
        #expect(QualityConfig.resolvedVisionUpscaleScale(0.5, override: "0.67", forcedOff: true) == 1)
        #expect(QualityConfig.resolvedVisionUpscaleScale(0.5, override: nil, forcedOff: true) == 1)
        #expect(QualityConfig.resolvedVisionUpscaleScale(0.5, override: "0.67", forcedOff: false) == 0.67)
        // The override is clamped, not snapped: any scale can be tried.
        #expect(resolved(1, "0.6") == 0.6)
        #expect(QualityConfig.visionUpscaleOverrideScale("0.6") == 0.6)
        #expect(QualityConfig.visionUpscaleOverrideScale("off") == 1)
        #expect(QualityConfig.visionUpscaleOverrideScale(nil) == nil)
        #expect(QualityConfig.visionUpscaleOverrideScale("junk") == nil)

        // Resolving reads the setting; it never writes it.
        let settings = RenderSettings()
        settings.withPersistenceSuppressed {
            settings.visionUpscaleScale = 0.75
            #expect(QualityConfig.resolvedVisionUpscaleScale(settings.visionUpscaleScale, override: "0.5") == 0.5)
            #expect(settings.visionUpscaleScale == 0.75)
        }
    }
}

@Suite("Mandelbox and Kleinian scene ray-step floors")
struct MandelboxRayStepFloorTests {
    @Test(arguments: [FractalModelType.mandelbox, .kleinian]) func tiers(fractalType: FractalModelType) {
        #expect(QualityPreset.allCases.map { $0.values(for: fractalType).raySteps } == [88, 97, 107, 150])
        #expect(QualityPreset.low.values(for: .mandelbulb).raySteps == 68)
    }

    @Test(arguments: [FractalModelType.mandelbox, .kleinian]) @MainActor
    func sceneFloorAndManualOverride(fractalType: FractalModelType) {
        let settings = RenderSettings()
        settings.withPersistenceSuppressed {
            var preset = FractalPreset(name: "Low-budget scene")
            preset.fractalType = fractalType
            preset.maxRaySteps = 64
            settings.baseMaxRaySteps = 68
            preset.apply(to: settings)
            #expect(settings.baseMaxRaySteps == 88)
            settings.baseMaxRaySteps = 150
            preset.apply(to: settings)
            #expect(settings.baseMaxRaySteps == 150)
            settings.baseMaxRaySteps = 64
            #expect(settings.baseMaxRaySteps == 64)
            preset.apply(to: settings, scope: .session)
            #expect(settings.baseMaxRaySteps == 64)
        }
    }
}
