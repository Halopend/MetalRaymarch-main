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

    @Test("The platform minimum survives quality persistence and live restoration")
    func minimumResolutionRoundTrip() throws {
        #if os(iOS)
        #expect(QualityConfig.minimumResolutionScale == 0.10)
        #expect(QualityConfig.maximumResolutionScale == 0.50)
        #expect(ControlCatalog.resolutionScale.range.upperBound == 0.50)
        #else
        #expect(QualityConfig.minimumResolutionScale == 0.33)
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
        #expect(QualityConfig.minimumResolutionScale == 0.33)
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

    @Test("sharpen strength defaults to 0.5, keeps saved values, round-trips, and clamps to 0...1")
    func sharpenStrengthCodable() throws {
        let legacy = try JSONDecoder().decode(QualityConfig.self, from: Data(#"{"resolutionScale":1.0}"#.utf8))
        #expect(legacy.sharpenStrength == 0.5)
        #expect(ControlCatalog.sharpenStrength.defaultValue == 0.5)
        #expect(QualityConfig().sharpenStrength == ControlCatalog.sharpenStrength.defaultValue)
        let savedOff = try JSONDecoder().decode(QualityConfig.self,
                                                from: Data(#"{"resolutionScale":1.0,"sharpenStrength":0}"#.utf8))
        #expect(savedOff.sharpenStrength == 0)

        var config = QualityConfig()
        config.sharpenStrength = 0.6
        let decoded = try JSONDecoder().decode(QualityConfig.self, from: JSONEncoder().encode(config))
        #expect(decoded.sharpenStrength == 0.6)

        config.sharpenStrength = 3
        config.clamp()
        #expect(config.sharpenStrength == 1)

        let settings = RenderSettings()
        settings.sharpenStrength = -1
        #expect(settings.sharpenStrength == 0)
    }

    @Test("upscaler mode defaults to automatic, round-trips, and tolerates unknown values")
    func upscalerModeCodable() throws {
        let legacy = try JSONDecoder().decode(QualityConfig.self, from: Data(#"{"resolutionScale":1.0}"#.utf8))
        #expect(legacy.upscalerMode == .automatic)

        var config = QualityConfig()
        config.upscalerMode = .threshold
        let decoded = try JSONDecoder().decode(QualityConfig.self, from: JSONEncoder().encode(config))
        #expect(decoded.upscalerMode == .threshold)

        let future = try JSONDecoder().decode(QualityConfig.self,
                                              from: Data(#"{"resolutionScale":1.0,"upscalerMode":"someFutureMode"}"#.utf8))
        #expect(future.upscalerMode == .automatic)

        let settings = RenderSettings()
        settings.upscalerMode = .basic
        #expect(settings.upscalerMode == .basic)
        #expect(settings.snapshot().upscalerMode == .basic)
    }

    @Test("Vision Pro default render quality matches the desktop Low detail budget")
    func visionRenderQualityDefaultsToLow() throws {
        // Vision Pro is the most thermally constrained target, so a fresh
        // install opens at the same 33% budget as the Mac/iOS Low preset and
        // the adaptive governor recovers sharpness headroom-first from there.
        #expect(QualityConfig.visionDefaultRenderQuality == 0.33)
        #expect(QualityConfig().renderQuality == 0.33)

        // The live settings and the Codable fallback agree, so a settings blob
        // missing the renderQuality key decodes to the same Low default.
        #expect(RenderSettings().renderQuality == 0.33)
        let legacy = try JSONDecoder().decode(QualityConfig.self, from: Data("{}".utf8))
        #expect(legacy.renderQuality == 0.33)

        // The governor seeds from the ceiling, so a fresh install's first
        // frame targets 33% rather than the former 0.5.
        var controller = AdaptiveRenderQualityController()
        let seeded = controller.update(
            smoothedFPS: 90,
            ceiling: QualityConfig().renderQuality,
            now: 1.0,
            enabled: true
        )
        #expect(abs(seeded - 0.33) < 0.0001)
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

        // A settings blob missing the quality keys decodes to the same Low default.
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
            projection: projection,
            viewportHeight: 1_000
        )
        let extendedMaximum = RenderPrecompute.coneMarchScale(
            strength: 2,
            projection: projection,
            viewportHeight: 1_000
        )
        #expect(abs(extendedMaximum - formerMaximum * 2) < 1e-8)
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

    @Test("smart advance remains opt-in")
    func smartAdvanceDefaultsAndExplicitChoice() throws {
        let defaults = QualityConfig()
        #expect(defaults.smartAdvanceEnabled == false)

        let legacy = try JSONDecoder().decode(QualityConfig.self, from: Data("{}".utf8))
        #expect(legacy.smartAdvanceEnabled == false)

        var explicitChoices = defaults
        explicitChoices.smartAdvanceEnabled = true
        let decoded = try JSONDecoder().decode(
            QualityConfig.self,
            from: JSONEncoder().encode(explicitChoices)
        )
        #expect(decoded.smartAdvanceEnabled == true)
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
