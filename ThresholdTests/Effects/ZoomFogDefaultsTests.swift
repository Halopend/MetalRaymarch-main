import Foundation
import Testing
@testable import Threshold

@Suite("Zoom fog compensation")
struct ZoomFogDefaultsTests {
    @Test("New scenes and fresh quality settings keep fog stable on zoom-out")
    func freshDefaults() {
        #expect(SceneState().quality.zoomFogCompensationEnabled)
        #expect(QualityConfig().zoomFogCompensationEnabled)
        if UserDefaults.standard.object(forKey: "zoomFogCompensationEnabled") == nil {
            #expect(RenderSettings().snapshot().zoomFogCompensationEnabled)
        }
    }

    @Test("Fog thins with a shrunken scene only while compensation is on")
    func compensation() {
        let fog = PrecomputedFog(fog: SIMD4(0.8, 1.25, 0, 0), color: SIMD4(0.1, 0.2, 0.3, 0))
        func amount(_ enabled: Bool, _ scale: Float) -> Float {
            RenderPrecompute.applyZoomFogCompensation(fog, enabled: enabled, effectiveScale: scale).fog.x
        }
        #expect(amount(true, 0.25) == 0.2)
        #expect(amount(false, 0.25) == 0.8)
        #expect(amount(true, 2) == 0.8)
    }

    @Test("The depth range is saved only once set, and without one fog is what it always was")
    func depthRange() throws {
        let encoder = JSONEncoder(), decoder = JSONDecoder()
        let untouched = FogEffect(enabled: true, intensity: 0.5)
        #expect(!String(decoding: try encoder.encode(untouched), as: UTF8.self).contains("range"))
        #expect(try decoder.decode(FogEffect.self, from: encoder.encode(untouched)) == untouched)
        var set = untouched; set.rangeStart = 2; set.rangeEnd = 4
        #expect(try decoder.decode(FogEffect.self, from: encoder.encode(set)) == set)
        let wrong = try decoder.decode(FogEffect.self, from: Data(#"{"rangeStart": 5, "rangeEnd": 1}"#.utf8))
        #expect(wrong.rangeStart == 5 && wrong.rangeEnd == 5)

        // The law was exp(1.5 - 2 * distance * density).
        let settings = RenderSettings()
        settings.withPersistenceSuppressed { settings.fogEffect = untouched }
        var fog = RenderPrecompute.makePrecomputedFog(from: settings.snapshot()).fog
        #expect(fog.w == 2 && fog.z * fog.w == 1.5)
        settings.withPersistenceSuppressed { settings.fogEffect = set }
        let packed = RenderPrecompute.makePrecomputedFog(from: settings.snapshot())
        fog = RenderPrecompute.applyZoomFogCompensation(packed, enabled: true, effectiveScale: 0.5).fog
        #expect(fog.x == 0.25 && fog.z == 2 && fog.w == 2.25, "zooming out moves both ends, by way of the density")
    }

    @Test("Older quality settings and scenes without a fog choice keep model-space fog")
    func legacyDefaults() throws {
        let decoder = JSONDecoder()
        let settings = try decoder.decode(QualityConfig.self, from: Data("{}".utf8))
        #expect(!settings.zoomFogCompensationEnabled)
        for document in ["{}", #"{"quality":{}}"#] {
            let scene = try decoder.decode(SceneState.self, from: Data(document.utf8))
            #expect(!scene.quality.zoomFogCompensationEnabled)
        }
    }

    @Test("Both saved fog choices survive settings and scene restoration", arguments: [false, true])
    func explicitChoices(enabled: Bool) throws {
        let encoder = JSONEncoder(), decoder = JSONDecoder()
        var config = QualityConfig()
        config.zoomFogCompensationEnabled = enabled
        let restored = try decoder.decode(QualityConfig.self, from: encoder.encode(config))
        #expect(restored.zoomFogCompensationEnabled == enabled)

        var scene = SceneState()
        scene.quality.zoomFogCompensationEnabled = enabled
        let decoded = try decoder.decode(SceneState.self, from: encoder.encode(scene))
        let destination = RenderSettings()
        destination.withPersistenceSuppressed {
            destination.zoomFogCompensationEnabled = !enabled
            decoded.apply(to: destination, includePerformance: false, scope: .scene)
        }
        #expect(destination.snapshot().zoomFogCompensationEnabled == enabled)
    }
}
