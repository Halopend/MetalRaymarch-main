import Foundation
import Testing
@testable import Threshold

/// The bundled example scenes store their look as Post Processing layers.
/// The legacy single-filter fields stay alongside for older app versions,
/// and must describe the same visible filters as the stack. A scene without a
/// stack is one saved before layers: opening it builds them from those fields.
@Suite("Bundled scenes use the layer stack")
struct BundledSceneLayersTests {
    static let examples = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Threshold/Examples")

    static func scenes() -> [URL] {
        let enumerator = FileManager.default.enumerator(at: examples, includingPropertiesForKeys: nil)
        return (enumerator?.compactMap { $0 as? URL } ?? [])
            .filter { ["thresh", "threshx"].contains($0.pathExtension) }
            // Crash_Course has unexplained local edits; left out of the port.
            .filter { !$0.lastPathComponent.hasPrefix("Crash_Course") }
            .sorted { $0.path < $1.path }
    }

    private struct SingleFilterFields: Decodable {
        var edgeDetectionEffect: EdgeDetectionEffect?
        var convolutionEffect: ConvolutionEffect?
    }

    @Test func legacyFiltersAreCarriedAsLayers() throws {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var checked = 0
        for url in Self.scenes() {
            let data = try Data(contentsOf: url)
            let preset = try SceneFileCodec.decode(FractalPreset.self, from: data, decoder: decoder)
            // Straight from the file, as an older version reads them.
            let flat = try SceneFileCodec.decode(SingleFilterFields.self, from: data, decoder: decoder)
            guard flat.edgeDetectionEffect != nil || flat.convolutionEffect != nil else { continue }
            let name = url.lastPathComponent
            // Normalized as a load normalizes them (the flat fields are stored raw).
            var legacy = [PostFilterLayer].legacy(edge: flat.edgeDetectionEffect ?? .off,
                                                  convolution: flat.convolutionEffect ?? .off)
            for index in legacy.indices { legacy[index].normalize() }
            let layers = preset.postFilterLayers ?? legacy
            // Older versions have no field for a filter written in Metal.
            let builtIn = layers.activeLayers.filter { $0.kind != .custom }
            #expect(builtIn.map(\.filter) == legacy.activeLayers.map(\.filter), "\(name): stack and legacy fields differ")
            if let state = preset.sceneState {
                #expect(state.lighting.filterLayers == layers, "\(name): scene state and top-level stack differ")
            }
            // Loading draws the stored stack.
            let settings = RenderSettings()
            settings.withPersistenceSuppressed { preset.apply(to: settings) }
            #expect(settings.filterLayers.activeLayers.map(\.filter) == layers.activeLayers.map(\.filter), "\(name): loads a different stack")
            checked += 1
        }
        #expect(checked >= 30)
    }

    @Test("A hidden filter is saved as off for older versions and keeps its settings")
    func hiddenFilterRoundTrip() throws {
        var convolution = ConvolutionEffect.off
        convolution.setStrength(0.7)
        var layer = PostFilterLayer(filter: .convolution(convolution))
        layer.isVisible = false
        var state = SceneState()
        state.lighting.filterLayers = [layer]
        let preset = FractalPreset.fromState(state, name: "Hidden filter")
        let data = try JSONEncoder().encode(preset)

        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let flat = try #require(json["convolutionEffect"] as? [String: Any])
        #expect(flat["enabled"] as? Bool == false)
        let lighting = try #require((json["sceneState"] as? [String: Any])?["lighting"] as? [String: Any])
        #expect((lighting["convolutionEffect"] as? [String: Any])?["enabled"] as? Bool == false)

        let settings = RenderSettings()
        let reread = try JSONDecoder().decode(FractalPreset.self, from: data)
        settings.withPersistenceSuppressed { reread.apply(to: settings) }
        #expect(settings.filterLayers == [layer])
    }
}
