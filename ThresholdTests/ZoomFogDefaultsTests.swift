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
