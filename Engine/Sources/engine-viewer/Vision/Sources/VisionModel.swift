import Foundation
import Metal
import Observation
import Synchronization
import VerifiedEngine
import simd

/// What the window and the frame loop tell each other.
final class Shared: Sendable {
    struct Wanted: Sendable { var scene = VerifiedEngine.Scene(nodes: []), eye = SIMD3<Float>(), far: Float = 200, options = Renderer.Options(), place = 0, name = "", foveation: Float = 0 }
    struct Readout: Sendable { var meter = FrameMeter(), drawn = SIMD2<Int>(), covers = SIMD2<Int>(), problem: String? }
    private let state = Mutex((Wanted(), Readout(), Standing()))
    /// How the room stands in the scene. Hands change it, and so does choosing a scene.
    func hold<T: Sendable>(_ body: @Sendable (inout Standing) -> T) -> T { state.withLock { body(&$0.2) } }
    var wanted: Wanted { get { state.withLock { $0.0 } } set { state.withLock { $0.0 = newValue } } }
    var readout: Readout { state.withLock { $0.1 } }
    func report(_ body: @Sendable (inout Readout) -> Void) { state.withLock { body(&$0.1) } }
}

@Observable @MainActor
final class VisionModel {
    @ObservationIgnored let shared = Shared()
    let scenes: [SceneFile]
    var name = "" { didSet { if name != oldValue { place += 1; changes = .init() }; send() } }
    var file: SceneFile? { scenes.first { $0.name == name } }
    /// Changes to the scene's own formula.
    var changes = FormulaChanges() { didSet { send() } }
    var castsShadows = true { didSet { send() } }
    var sharesRays = true { didSet { send() } }
    var locks = false { didSet { send() } }
    /// Each frame builds on the ones before it. Off until its cost on the headset is known.
    var smoothsFrames = false { didSet { send() } }
    /// The scene's own colours, or plain ones.
    var paints = true { didSet { send() } }
    /// How fast pixels may grow away from the gaze. 0 leaves the display's own spacing.
    var foveation = 4.0 { didSet { send() } }
    func goBack() { place += 1; send() }
    var isInside = false
    /// The speed test's results so far, and whether it is running.
    var timings: [SpeedTest.Row] = []
    var isTiming = false
    func time() {
        guard !isTiming, let device = MTLCreateSystemDefaultDevice() else { return }
        isTiming = true; timings = []; let scenes = scenes
        Task.detached(priority: .userInitiated) {
            SpeedTest.run(scenes, device: device) { row in print(SpeedTest.line(row)); fflush(stdout); Task { @MainActor in self.timings.append(row) } }
            await MainActor.run { self.isTiming = false }
        }
    }
    private var place = 0

    init() {
        let root = Bundle.main.bundleURL
        func files(_ folder: String, _ kind: String) -> [URL] { ((try? FileManager.default.contentsOfDirectory(at: root.appending(path: folder), includingPropertiesForKeys: nil)) ?? []).filter { $0.pathExtension.hasPrefix(kind) } }
        let kleinian = try? FormulaFile(contentsOf: root.appending(path: "Formulas/Kleinian.threshfx"))
        let formulas = SceneFile.formulas((files("Formulas", "threshfx") + files("Examples/Formulas/DE", "threshfx")).compactMap { try? FormulaFile(contentsOf: $0, helpers: kleinian.map { [$0] } ?? []) })
        scenes = ["Examples/Scenes", "Examples/Mixed", "Examples/Music Presets", "Scenes"].flatMap { files($0, "thresh") }.compactMap { try? SceneFile(data: Data(contentsOf: $0), formulas: formulas) }
            .filter { $0.missing.isEmpty }.sorted { $0.name < $1.name }
        // `--scene name` starts there.
        let asked = CommandLine.arguments.firstIndex(of: "--scene").flatMap { CommandLine.arguments.dropFirst($0 + 1).first }
        name = (scenes.first { $0.name == asked } ?? scenes.first { $0.name == "Syncope" } ?? scenes.first)?.name ?? ""
        send()
    }

    private func send() {
        guard let file else { return }
        var scene = file.scene(with: changes.values, iterations: changes.iterations); if !paints { scene.palette = nil }
        shared.wanted = .init(scene: scene, eye: file.camera.eye, far: file.camera.far, options: .init(sharesRays: sharesRays, castsShadows: castsShadows, isLocked: locks, smoothsFrames: smoothsFrames), place: place, name: name, foveation: Float(foveation))
    }
}
