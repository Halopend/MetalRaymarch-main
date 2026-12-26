import Observation
import SwiftUI
import VerifiedEngine
import simd

/// How one level looks. What is not set follows the shape.
struct LevelLook: Equatable {
    var color: Color?, pulse: Color?
    var speed = 0.5, offset = 0.0
    /// Keeps a pulse where it is while its speed is being changed.
    var shift = 0.0
}

@Observable @MainActor
final class ViewerModel {
    /// Seconds since the start, for pulses. Not observed: only the picture follows it.
    @ObservationIgnored var time = 0.0
    var sceneLooks: [Int: LevelLook] = [:]
    static let sceneColor = Color(red: 0.95, green: 0.86, blue: 0.7)
    enum Stage: String, CaseIterable { case overview = "Overview", polytopes = "Polytopes", formulas = "Formulas", scenes = "Scenes" }
    /// `engine-viewer --polytopes`, `--formulas` or `--scenes [name]` starts there.
    var stage = CommandLine.arguments.contains("--polytopes") ? Stage.polytopes : CommandLine.arguments.contains("--formulas") ? .formulas : CommandLine.arguments.contains("--scenes") ? .scenes : .overview
    // A scene of the app
    var sceneFiles: [SceneFile] = []
    var sceneName = "" { didSet { if sceneName != oldValue { resetCamera(); transformAmounts = [:]; offTransforms = []; sceneChanges = .init(); sceneLooks = [:]; if CommandLine.arguments.contains("--pulse") { pulseEvery(&sceneLooks, sceneLevels) } } } }
    var clears = true
    /// The scene's own colours and lights, or the viewer's.
    var paints = true
    /// Changes to the scene's own transforms, by place in its list.
    var transformAmounts: [Int: Float] = [:]
    var offTransforms: Set<Int> = []
    /// Changes to the scene's own formula.
    var sceneChanges = FormulaChanges()
    var sceneProblem: String?
    var sceneFile: SceneFile? { sceneFiles.first { $0.name == sceneName } }
    /// In a scene the viewer stands inside: drag to look around, scroll to move.
    var look = SIMD2<Double>()
    var walked = SIMD3<Double>()
    private var ahead: SIMD3<Double> { SIMD3(cos(look.y) * sin(look.x), sin(look.y), -cos(look.y) * cos(look.x)) }
    // A formula file
    var files: [FormulaFile] = []
    var fileID = "" { didSet { if fileID != oldValue { useDefaults() } } }
    var formulaValues: [Int: Float] = [:]
    var formulaIterations = 8.0
    var formulaRadius = 1.6
    var formulaStep = 1.0
    var formulaColor = Color(red: 0.95, green: 0.8, blue: 0.55)
    var fileProblem: String?
    var file: FormulaFile? { files.first { $0.id == fileID } }
    // Polytope repeat
    /// `--preset title` starts with one.
    var recipe = CommandLine.arguments.firstIndex(of: "--preset").flatMap { i in RepeatRecipe.presets.first { $0.title == CommandLine.arguments.dropFirst(i + 1).first } }?.recipe ?? RepeatRecipe()
    var polyOffset = 0.12
    var polyTurn = 0.5
    var polyColor = Color(red: 0.75, green: 0.6, blue: 0.95)
    var polyLooks: [Int: LevelLook] = [:]
    // Left repeat
    var showsCube = true
    var cubeShape = RepeatShape.ball
    var cubeLevels = 5.0
    var cubeRatio = 0.42
    var cubeSite = 1.3
    var cubeColor = Color(red: 0.95, green: 0.55, blue: 0.25)
    var cubeLooks: [Int: LevelLook] = [:]
    // Right repeat, cut from more dimensions
    var showsSlice = true
    var sliceShape = RepeatShape.ball
    var sliceDimension = 4
    var sliceLevels = 4.0
    var sliceRatio = 0.42
    var sliceOffset = 0.12
    var sliceTurn = 0.5
    var sliceColor = Color(red: 0.3, green: 0.65, blue: 0.95)
    var sliceLooks: [Int: LevelLook] = [:]
    // One solid, instead of the Mandelbox
    var solid: RegularSolid?
    var solidOffset = 0.0
    var solidTurn = 0.4
    var solidColor = Color(red: 0.55, green: 0.8, blue: 0.5)
    // Mandelbox
    var showsBox = true
    var boxScale = 2.0
    var boxInner = 0.25
    var boxIterations = 12.0
    var boxColor = Color(red: 0.85, green: 0.82, blue: 0.75)
    // Light
    var lightAngle = 45.0
    var lightHeight = 50.0
    var ambient = 0.25
    // Engine
    var solves = true
    var isExact = false
    var sharesRays = true
    var sharesShadows = true
    var resolution = 1.0
    var turns = false
    /// Each frame builds on the ones before it.
    var smoothsFrames = true
    /// MetalFX: draws at `resolution` and scales up to the full size, and shows a made-up frame between each two.
    var scalesUp = false
    var interpolates = false
    /// What MetalFX did in the last frames.
    var stageReport: String?
    /// Seconds a changed value takes to arrive. The app's gestures take as long.
    var glide = 0.35
    /// The scene with its values compiled in. While it is, every change of the shape compiles.
    var locks = false
    // Camera
    var orbit = SIMD2<Double>(0.14, 0.3)
    var distance = 9.0

    // What the last frames measured
    var meter = FrameMeter()
    var compiles = 0
    var compileSeconds = 0.0
    var size = SIMD2<Int>()
    var message: String?

    private let cubeID = Node(.cubeRepeat(CubeRepeat(levels: 0)))
    private let sliceID = Node(.cubeRepeat(CubeRepeat(levels: 0)))
    private let boxID = Node(.formula(.mandelbox()))
    private let formulaID = Node(.formula(.mandelbox()))

    /// The repository's own formulas, found next to this source file: this is a tool for development.
    init() {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        for folder in ["Engine/Formulas", "Threshold/Examples/Formulas/DE"] {
            // Kleinian first: another file calls it.
            let urls = (try? FileManager.default.contentsOfDirectory(at: root.appending(path: folder), includingPropertiesForKeys: nil)) ?? []
            for url in urls.filter({ $0.pathExtension == "threshfx" }).sorted(by: { ($0.lastPathComponent != "Kleinian.threshfx" ? 1 : 0, $0.path) < ($1.lastPathComponent != "Kleinian.threshfx" ? 1 : 0, $1.path) }) { open(url) }
        }
        fileProblem = files.isEmpty ? "No formulas were found next to the engine's source. Open one instead." : fileProblem
        let scenes = ["Threshold/Examples/Scenes", "Threshold/Examples/Mixed", "Threshold/Examples/Music Presets", "SampleScenes/PORT"].flatMap { (try? FileManager.default.contentsOfDirectory(at: root.appending(path: $0), includingPropertiesForKeys: nil)) ?? [] }
        for url in scenes {
            if let file = try? read(url), file.missing.isEmpty { sceneFiles.append(file) }
        }
        sceneFiles.sort { $0.name < $1.name }; let asked = CommandLine.arguments.firstIndex(of: "--scenes").flatMap { CommandLine.arguments.dropFirst($0 + 1).first }
        sceneName = (sceneFiles.first { $0.name == asked } ?? sceneFiles.first { $0.name == "Crystal Palace" } ?? sceneFiles.first)?.name ?? ""
        fileID = (files.first { $0.name == "Kleinian" } ?? files.first)?.id ?? ""
        useDefaults()
        if CommandLine.arguments.contains("--pulse") { pulseEvery(&sceneLooks, sceneLevels) }
    }
    private func read(_ url: URL) throws -> SceneFile { try SceneFile(data: Data(contentsOf: url), formulas: SceneFile.formulas(files)) }
    func openScene(_ url: URL) {
        do {
            let file = try read(url)
            sceneFiles.removeAll { $0.name == file.name }; sceneFiles.append(file); sceneFiles.sort { $0.name < $1.name }
            sceneProblem = nil; sceneName = file.name
        } catch { sceneProblem = "\(url.lastPathComponent): \(error.localizedDescription)" }
    }
    func open(_ url: URL) {
        do {
            let file = try FormulaFile(contentsOf: url, helpers: files)
            files.removeAll { $0.id == file.id }; files.append(file); files.sort { $0.name < $1.name }
            fileProblem = nil
            if fileID == file.id { useDefaults() } else { fileID = file.id }
        } catch { fileProblem = "\(url.lastPathComponent): \(error.localizedDescription)" }
    }
    func useDefaults() {
        formulaValues = [:]; formulaStep = 1
        if let file { formulaIterations = Double(min(max(file.iterations, 1), 30)) }
    }

    private let polyID = Node(.cubeRepeat(CubeRepeat(levels: 0)))
    private let solidID = Node(.cubeRepeat(CubeRepeat(levels: 0)))
    private static let tilt = simd_quatf(angle: 0.5, axis: simd_normalize(SIMD3<Float>(1, 0.4, 0.2)))

    var scene: VerifiedEngine.Scene {
        var nodes: [Node] = []
        if stage == .polytopes {
            var node = polyID
            node.content = .polytopeRepeat(recipe.made(sliceTurns: [(0, 3, Float(polyTurn)), (1, 3, 0.7 * Float(polyTurn))], sliceOffset: [Float(polyOffset)]))
            node.placement = Placement(scale: 1.9, rotation: Self.tilt); node.color = linear(polyColor); dress(&node, Dictionary(uniqueKeysWithValues: recipe.present.enumerated().compactMap { i, k in polyLooks[k].map { (i, $0) } })); nodes.append(node)
        }
        if stage == .formulas, let file {
            var node = formulaID
            node.content = .formula(file.formula(formulaValues, iterations: Int(formulaIterations), container: Float(formulaRadius), step: Float(formulaStep)))
            node.placement = Placement(scale: 1.8, rotation: Self.tilt); node.color = linear(formulaColor); nodes.append(node)
        }
        let showsCube = showsCube && stage == .overview, showsSlice = showsSlice && stage == .overview, showsBox = showsBox && stage == .overview, solid = stage == .overview ? solid : nil
        if showsCube {
            var node = cubeID
            node.content = .cubeRepeat(CubeRepeat(shape: cubeShape, levels: Int(cubeLevels), ratio: Float(cubeRatio), site: Float(cubeSite)))
            node.placement = Placement(position: SIMD3(-3.6, -0.2, 1.2), scale: 1.05, rotation: Self.tilt); node.color = linear(cubeColor); dress(&node, cubeLooks); nodes.append(node)
        }
        if showsSlice {
            var node = sliceID
            node.content = .cubeRepeat(CubeRepeat(shape: sliceShape, dimension: sliceDimension, levels: Int(sliceLevels), ratio: Float(sliceRatio),
                                                  sliceTurns: [(0, 3, Float(sliceTurn)), (1, 3, 0.7 * Float(sliceTurn)), (2, 4, Float(sliceTurn))], sliceOffset: [Float(sliceOffset), Float(sliceOffset)]))
            node.placement = Placement(position: SIMD3(3.7, -0.3, 1.0), scale: 1.05, rotation: Self.tilt); node.color = linear(sliceColor); dress(&node, sliceLooks); nodes.append(node)
        }
        if let solid {
            var node = solidID
            node.content = .solid(Solid(solid, sliceTurns: [(0, 3, Float(solidTurn)), (1, 3, 0.6 * Float(solidTurn))], sliceOffset: [Float(solidOffset)]))
            node.placement = Placement(position: SIMD3(0, 0.1, 2.4), scale: 0.9, rotation: Self.tilt); node.color = linear(solidColor); nodes.append(node)
        }
        if showsBox {
            var node = boxID
            node.content = .formula(.mandelbox(scale: Float(boxScale), innerRadiusSquared: Float(boxInner), iterations: Int(boxIterations)))
            node.placement = Placement(position: SIMD3(0, 0, -1.5), scale: 0.3); node.color = linear(boxColor); nodes.append(node)
        }
        if stage == .scenes, let file = sceneFile {
            nodes = file.scene(with: sceneChanges.values, iterations: sceneChanges.iterations).nodes
            for i in nodes.indices { dress(&nodes[i], sceneLooks); nodes[i].transforms = nodes[i].transforms.enumerated().compactMap { k, t in
                guard !offTransforms.contains(k) else { return nil }
                return Transform(t.map, amount: transformAmounts[k] ?? t.amount)
            } }
        }
        let a = lightAngle * .pi / 180, h = lightHeight * .pi / 180
        var scene = VerifiedEngine.Scene(nodes: nodes, light: SIMD3(Float(cos(h) * sin(a)), Float(sin(h)), Float(cos(h) * cos(a))), ambient: Float(ambient), clearing: stage == .scenes && clears ? sceneFile?.scene.clearing : nil)
        if stage == .scenes, paints, let own = sceneFile?.scene, own.palette != nil { scene.palette = own.palette; scene.light = own.light }
        scene.time = time
        return scene
    }

    var camera: Camera {
        if stage == .scenes, var seen = sceneFile?.camera {
            seen.eye += SIMD3<Float>(walked); seen.target = seen.eye + SIMD3<Float>(ahead); return seen
        }
        let c = cos(orbit.y)
        return Camera(eye: SIMD3(Float(distance * c * sin(orbit.x)), Float(distance * sin(orbit.y)), Float(distance * c * cos(orbit.x))))
    }

    func drag(_ dx: Double, _ dy: Double) {
        if stage == .scenes { look.x -= dx * 0.003; look.y = min(max(look.y + dy * 0.003, -1.5), 1.5); return }
        orbit.x -= dx * 0.006
        orbit.y = min(max(orbit.y + dy * 0.006, -1.5), 1.5)
    }
    func zoom(_ amount: Double) {
        if stage == .scenes { walked += ahead * (amount * 0.01); return }
        distance = min(max(distance * exp(-amount * 0.01), 2.2), 40)
    }
    func resetCamera() { orbit = SIMD2(0.14, 0.3); distance = 9; look = .zero; walked = .zero }

    var sceneLevels: Int { sceneFile?.scene.nodes.first?.levels ?? 0 }
    /// A colour for every level and another to pulse to, each level starting a little after the one before.
    func pulseEvery(_ looks: inout [Int: LevelLook], _ levels: Int) {
        for k in 0...levels {
            let hue = (0.08 + 0.61803 * Double(k)).truncatingRemainder(dividingBy: 1); var look = looks[k] ?? LevelLook()
            look.color = look.color ?? Color(hue: hue, saturation: 0.75, brightness: 0.95); look.pulse = Color(hue: (hue + 0.45).truncatingRemainder(dividingBy: 1), saturation: 0.85, brightness: 0.9)
            look.offset = (0.8 * Double(k) / Double(levels + 1)); looks[k] = look
        }
    }
    private func dress(_ node: inout Node, _ looks: [Int: LevelLook]) {
        node.levelColors = looks.compactMapValues { $0.color.map(linear) }
        node.levelPulses = looks.compactMapValues { look in look.pulse.map { Pulse(to: linear($0), speed: Float(look.speed), offset: Float((look.offset + look.shift).truncatingRemainder(dividingBy: 1))) } }
    }
    private func linear(_ color: Color) -> SIMD3<Float> {
        let c = color.resolve(in: EnvironmentValues())
        return SIMD3(c.linearRed, c.linearGreen, c.linearBlue)
    }
}
