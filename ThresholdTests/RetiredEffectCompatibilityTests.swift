import Foundation
import Testing
@testable import Threshold

@Suite("Retired effect compatibility")
struct RetiredEffectCompatibilityTests {
    @Test("Old scene and lighting data ignore the removed fluid effect and preserve other filters")
    func ignoresRemovedEffect() throws {
        let convolution = ConvolutionEffect(enabled: true, strength: 0.5, kernelSize: 1, kernelText: "1")
        var preset = FractalPreset(name: "Legacy scene")
        preset.convolutionEffect = convolution
        var lighting = LightingConfig()
        lighting.convolutionEffect = convolution
        // Exercise enabled legacy data and malformed payloads. Neither should
        // need a decoder or runtime type for the retired feature.
        for retiredPayload: Any in [["enabled": true, "strength": 0.8], "obsolete payload"] {
            var sceneJSON = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(preset)) as? [String: Any])
            sceneJSON["navierStrokesEffect"] = retiredPayload
            let decoded = try JSONDecoder().decode(FractalPreset.self, from: JSONSerialization.data(withJSONObject: sceneJSON))
            #expect(decoded.name == preset.name)
            #expect(decoded.convolutionEffect == convolution)
            let settings = RenderSettings()
            settings.withPersistenceSuppressed { decoded.apply(to: settings) }
            #expect(settings.convolutionEffect == convolution)
            let saved = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(decoded)) as? [String: Any])
            #expect(saved["navierStrokesEffect"] == nil)

            var lightingJSON = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(lighting)) as? [String: Any])
            lightingJSON["navierStrokesEffect"] = retiredPayload
            let decodedLighting = try JSONDecoder().decode(LightingConfig.self, from: JSONSerialization.data(withJSONObject: lightingJSON))
            #expect(decodedLighting == lighting)
            let savedLighting = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(decodedLighting)) as? [String: Any])
            #expect(savedLighting["navierStrokesEffect"] == nil)
        }
        #expect(!ControlCatalog.everySpec.contains { $0.id.hasPrefix("post.strokes.") })
    }
}
