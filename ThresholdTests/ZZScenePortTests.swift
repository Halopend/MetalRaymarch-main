import Foundation
import Testing
@testable import Threshold

// Temporary: computes each bundled scene's Post Processing stack with the app's
// decoder, then proves a re-saved scene loads exactly like the original.
@Suite("Scene port to layers", .serialized)
struct ZZScenePortTests {
    static let root = "/private/tmp/claude-501/s/794509469346/scratchpad/port"
    static let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Threshold/Examples")

    static func decode(_ url: URL) throws -> FractalPreset {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try SceneFileCodec.decode(FractalPreset.self, from: Data(contentsOf: url), decoder: decoder)
    }

    static func oldFiles() -> [URL] {
        let base = URL(fileURLWithPath: Self.root + "/old")
        let e = FileManager.default.enumerator(at: base, includingPropertiesForKeys: nil)!
        return e.compactMap { $0 as? URL }.filter { $0.pathExtension == "thresh" }.sorted { $0.path < $1.path }
    }

    @Test func layersFromTheAppsDecoder() throws {
        guard ProcessInfo.processInfo.environment["PORT_PHASE"] != "2", !FileManager.default.fileExists(atPath: Self.root + "/phase2") else { return }
        var out: [String: Any] = [:]
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        for url in Self.oldFiles() {
            let preset = try Self.decode(url)
            let settings = RenderSettings()
            settings.withPersistenceSuppressed { preset.apply(to: settings) }
            let layers = settings.filterLayers
            let rel = String(url.path.dropFirst((Self.root + "/old/").count))
            let hasLegacy = preset.edgeDetectionEffect != nil || preset.convolutionEffect != nil
                || preset.sceneState != nil
            guard hasLegacy, preset.postFilterLayers == nil else { continue }
            if let state = preset.sceneState, state.lighting.filterLayers != layers {
                print("PORTDIFF \(rel)\n canonical: \(String(data: try encoder.encode(state.lighting.filterLayers), encoding: .utf8)!)\n applied:   \(String(data: try encoder.encode(layers), encoding: .utf8)!)")
            }
            // The canonical stack: stable legacy ids, edge before convolution.
            let canonical = preset.sceneState?.lighting.filterLayers
                ?? .legacy(edge: preset.edgeDetectionEffect ?? .off, convolution: preset.convolutionEffect ?? .off)
            #expect(canonical.activeLayers.map(\.filter) == layers.activeLayers.map(\.filter), "\(rel): active layers differ")
            out[rel] = try JSONSerialization.jsonObject(with: encoder.encode(canonical))
        }
        let data = try JSONSerialization.data(withJSONObject: out, options: [.sortedKeys, .prettyPrinted])
        try data.write(to: URL(fileURLWithPath: Self.root + "/layers.json"))
    }

    @Test func resavedScenesLoadLikeTheOriginals() throws {
        guard FileManager.default.fileExists(atPath: Self.root + "/phase2") else { return }
        var checked = 0
        for url in Self.oldFiles() {
            let rel = String(url.path.dropFirst((Self.root + "/old/").count))
            let old = try Self.decode(url)
            let new = try Self.decode(Self.repo.appendingPathComponent(rel))
            let a = RenderSettings(), b = RenderSettings()
            a.withPersistenceSuppressed { old.apply(to: a) }
            b.withPersistenceSuppressed { new.apply(to: b) }
            // Old flat-field loads rebuilt the stack with fresh ids (and, for
            // two legacy filters, convolution first); the port writes the
            // canonical stack. What draws is the visible, active layers in order.
            var stateA = a.captureSceneState(settled: true), stateB = b.captureSceneState(settled: true)
            #expect(stateA.lighting.filterLayers.activeLayers.map(\.filter) == stateB.lighting.filterLayers.activeLayers.map(\.filter), "\(rel): active layers differ")
            stateA.lighting.filterLayers = []
            stateB.lighting.filterLayers = []
            #expect(stateA == stateB, "\(rel): scene state differs")
            #expect(b.filterLayers == (new.sceneState?.lighting.filterLayers ?? b.filterLayers), "\(rel): new file does not load its canonical stack")
            let sa = a.snapshot(), sb = b.snapshot()
            #expect(sa.filterLayers.map(\.filter) == sb.filterLayers.map(\.filter) && sa.edgeDetectionEffect == sb.edgeDetectionEffect
                    && sa.convolutionEffect == sb.convolutionEffect
                    && sa.colorSchemeParams.edgeDetectionEnabled == sb.colorSchemeParams.edgeDetectionEnabled,
                    "\(rel): render inputs differ")
            if new.postFilterLayers != nil || new.sceneState?.lighting.filterLayers.isEmpty == false { checked += 1 }
        }
        print("PORT checked \(checked) ported scenes")
    }
}
