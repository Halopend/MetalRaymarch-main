import Foundation
import Testing
@testable import Threshold

/// The bundled example scenes store their look as Post Processing layers.
/// The legacy single-filter fields stay alongside for older app versions,
/// and must describe the same visible filters as the stack.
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

    @Test func legacyFiltersAreCarriedAsLayers() throws {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var checked = 0
        for url in Self.scenes() {
            let preset = try SceneFileCodec.decode(FractalPreset.self, from: Data(contentsOf: url), decoder: decoder)
            guard preset.edgeDetectionEffect != nil || preset.convolutionEffect != nil else { continue }
            let name = url.lastPathComponent
            let layers = try #require(preset.postFilterLayers, "\(name) has legacy filters but no layer stack")
            // Normalized as a load normalizes them (the flat fields are stored raw).
            var legacy = [PostFilterLayer].legacy(edge: preset.edgeDetectionEffect ?? .off,
                                                  convolution: preset.convolutionEffect ?? .off)
            for index in legacy.indices { legacy[index].normalize() }
            #expect(layers.activeLayers.map(\.filter) == legacy.activeLayers.map(\.filter), "\(name): stack and legacy fields differ")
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
}
