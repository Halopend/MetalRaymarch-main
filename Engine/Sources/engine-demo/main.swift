// swift run -c release engine-demo [shapes | polytopes | formulas] [folder for pictures]
import CoreGraphics
import Foundation
import ImageIO
import Metal
import UniformTypeIdentifiers
import VerifiedEngine
import simd

let renderer = try Renderer(device: MTLCreateSystemDefaultDevice()!)
let tilt = simd_quatf(angle: 0.5, axis: simd_normalize(SIMD3<Float>(1, 0.4, 0.2)))
let cube = Node(.cubeRepeat(CubeRepeat(levels: 5)), placement: Placement(position: SIMD3(-3.6, -0.2, 1.2), scale: 1.05, rotation: tilt), color: SIMD3(0.95, 0.55, 0.25))
let tesseract = Node(.cubeRepeat(CubeRepeat(dimension: 4, levels: 4, sliceTurns: [(0, 3, 0.5), (1, 3, 0.35)], sliceOffset: [0.12])),
                     placement: Placement(position: SIMD3(3.7, -0.3, 1.0), scale: 1.05, rotation: tilt), color: SIMD3(0.3, 0.65, 0.95))
let box = Node(.formula(.mandelbox()), placement: Placement(position: SIMD3(0, 0, -1.5), scale: 0.3), color: SIMD3(0.85, 0.82, 0.75))
let together = [cube, tesseract, box]
/// `engine-demo shapes [folder]`: every flat-faced shape, solved against marched.
let shapes = CommandLine.arguments.dropFirst().first == "shapes"
let turns: [(Int, Int, Float)] = [(0, 3, 0.5), (1, 3, 0.35), (2, 4, 0.4)]
func repeated(_ shape: RepeatShape, _ n: Int, _ levels: Int) -> Scene {
    // Copies sit on the faces of a cube and on the corners of the others.
    let site: Float = shape == .cube ? (n == 3 ? 0.82 : 0.75) : 1.2
    return Scene(nodes: [Node(.cubeRepeat(CubeRepeat(shape: shape, dimension: n, levels: levels, ratio: 0.42, site: site, sliceTurns: turns, sliceOffset: [0.12, 0.08])),
                              placement: Placement(scale: 1.6, rotation: tilt), color: SIMD3(0.95, 0.6, 0.3))])
}
/// `engine-demo polytopes [folder]`: repeats on other polytopes, turned and mixed.
let polytopes = CommandLine.arguments.dropFirst().first == "polytopes"
typealias Level = PolytopeRepeat.Level
func nested(_ shape: PolytopeRepeat.Shape, _ levels: [Level]) -> Scene {
    Scene(nodes: [Node(.polytopeRepeat(PolytopeRepeat(shape: shape, levels: levels, sliceTurns: turns, sliceOffset: [0.12])), placement: Placement(scale: 1.35, rotation: tilt), color: SIMD3(0.75, 0.6, 0.95))])
}
func same(_ g: MirrorGroup, _ corner: Int, _ solid: Int, _ n: Int, ratio: Float, distance: Float, turn: Float = 0) -> [Level] {
    (0..<n).map { _ in Level(group: g, corner: corner, distance: distance, ratio: ratio, turn: turn, shape: .solid(corner: solid)) }
}
let mixed3 = [Level(group: .icosahedron, corner: 0, distance: 1.25, ratio: 0.38, turn: 0.4, shape: .solid(corner: 2)), Level(group: .cube, corner: 2, distance: 1.2, ratio: 0.42, turn: 0.5, shape: .solid(corner: 0)), Level(group: .tetrahedron, corner: 0, distance: 1.1, ratio: 0.45, shape: .ball)]
let mixed4 = [Level(group: .cell24, corner: 0, distance: 1.2, ratio: 0.4, turn: 0.4, shape: .solid(corner: 1)), Level(group: .tesseract, corner: 3, distance: 1.2, ratio: 0.42, turn: 0.5, shape: .solid(corner: 0)), Level(group: .cell120, corner: 0, distance: 1.15, ratio: 0.4, shape: .ball)]
/// `engine-demo formulas [folder]`: every distance formula in the repository, from its .threshfx file.
let formulas = CommandLine.arguments.dropFirst().first == "formulas"
@MainActor func formulaScenes(step: Float = 1) throws -> [(String, Scene)] {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let kleinian = try FormulaFile(contentsOf: root.appending(path: "Engine/Formulas/Kleinian.threshfx"))
    return try ["Engine/Formulas", "Threshold/Examples/Formulas/DE"].flatMap { try FileManager.default.contentsOfDirectory(at: root.appending(path: $0), includingPropertiesForKeys: nil) }
        .filter { $0.pathExtension == "threshfx" }.sorted { $0.lastPathComponent < $1.lastPathComponent }.map { url in
            let file = try FormulaFile(contentsOf: url, helpers: [kleinian])
            return (file.name, Scene(nodes: [Node(.formula(file.formula(container: 1.6, step: step)), color: SIMD3(0.9, 0.7, 0.45))]))
        }
}
let scenes: [(String, Scene)] = formulas ? try formulaScenes() : polytopes
    ? [("tetrahedra, 4 levels", nested(.solid(corner: 0), same(.tetrahedron, 0, 0, 4, ratio: 0.5, distance: 0.9))),
       ("dodecahedra, 3 levels", nested(.solid(corner: 0), same(.icosahedron, 0, 0, 3, ratio: 0.38, distance: 1.15))),
       ("icosahedra turned 20 degrees, 3 levels", nested(.solid(corner: 2), same(.icosahedron, 0, 2, 3, ratio: 0.38, distance: 1.2, turn: 0.35))),
       ("cubes turned 30 degrees, 4 levels", nested(.solid(corner: 2), same(.cube, 2, 2, 4, ratio: 0.45, distance: 0.85, turn: 0.52))),
       ("mixed 3D, 3 levels", nested(.solid(corner: 1), mixed3)), ("mixed 4D, 3 levels", nested(.solid(corner: 0), mixed4))]
    : shapes
    ? [3, 4].flatMap { n in RepeatShape.allCases.map { ("\(n)D \($0) repeat, 4 levels", repeated($0, n, 4)) } }
        + [RegularSolid.dodecahedron, .icosahedron, .cell24, .cell120].map { ("\($0) alone", Scene(nodes: [Node(.solid(Solid($0, sliceTurns: turns, sliceOffset: [0.12])), placement: Placement(scale: 1.6, rotation: tilt), color: SIMD3(0.35, 0.7, 0.95))])) }
    : [("together", Scene(nodes: together)), ("repeats only", Scene(nodes: [cube, tesseract])), ("mandelbox only", Scene(nodes: [box]))]
let cameras: [(String, Camera)] = formulas ? [("whole", Camera(eye: SIMD3(1.0, 1.9, 5.2))), ("filling the view", Camera(eye: SIMD3(0.35, 0.7, 1.95)))]
    : shapes || polytopes ? [("", Camera(eye: SIMD3(1.0, 1.9, 5.2)))] : [("wide", Camera(eye: SIMD3(1.2, 2.6, 8.5), target: SIMD3(0, -0.1, 0))), ("close", Camera(eye: SIMD3(-1.6, 1.0, 4.3), target: SIMD3(-1.6, -0.1, 0)))]
let size = (1920, 1080), folder = CommandLine.arguments.dropFirst(shapes || polytopes || formulas ? 2 : 1).first
typealias Options = Renderer.Options
let ways: [(String, Options)] = [("march everything", Options(strategy: .marched, sharesRays: false, sharesShadows: false))]
    + (formulas ? [("share rays", Options(sharesShadows: false)), ("and share shadows", Options())] : polytopes ? [("march, share all", Options(strategy: .marched)), ("solve", Options())] : [("solve, share rays", Options(sharesShadows: false)), ("and share shadows", Options())])

@MainActor func save(_ name: String) {
    guard let folder else { return }
    let data = Data(bytes: renderer.picture.contents(), count: size.0 * size.1 * 4) as CFData
    let image = CGImage(width: size.0, height: size.1, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: size.0 * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: CGDataProvider(data: data)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    let out = CGImageDestinationCreateWithURL(URL(fileURLWithPath: "\(folder)/\(name).png") as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(out, image, nil); CGImageDestinationFinalize(out)
}
@MainActor func records() -> [Record] { Array(UnsafeBufferPointer(start: renderer.records.contents().bindMemory(to: Record.self, capacity: size.0 * size.1), count: size.0 * size.1)) }

// Compile time: the name of the formula changes on every launch, so no cache can answer.
do {
    var scene = scenes[0].1; var formula = Formula.mandelbox()
    let name = "mandelbox\(UInt32.random(in: 0 ... .max))"
    formula.source = formula.source.replacingOccurrences(of: "float mandelbox(", with: "float \(name)("); formula.function = name
    scene.nodes = together; scene.nodes[2].content = .formula(formula)
    try renderer.render(scene, camera: cameras[0].1, width: 64, height: 36)
    print(String(format: "Compiling the whole scene from source: %.2f s", renderer.lastCompileSeconds))
}
print("GPU ms per \(size.0) x \(size.1) frame with shading and hard shadows, fastest of 8")
for (sceneName, scene) in scenes { for (view, camera) in cameras {
    var line = "\(sceneName), \(view):", base = 0.0, reference: [Record] = []
    for (label, options) in ways {
        var best = try renderer.render(scene, camera: camera, width: size.0, height: size.1, options: options)
        renderer.forgetLight()
        // One frame with the quick map, as while something moves, then the fine one is made.
        let mapTime = try renderer.render(scene, camera: camera, width: size.0, height: size.1, options: options).light
        for _ in 0..<8 { let t = try renderer.render(scene, camera: camera, width: size.0, height: size.1, options: options); if t.total < best.total { best = t } }
        let now = records()
        if reference.isEmpty { reference = now; base = best.total }
        var other = 0, depth = 0, light = 0
        for (a, b) in zip(reference, now) {
            if a.owner != b.owner { other += 1 } else if a.owner != Record.nothing { if abs(a.t - b.t) > 0.01 * a.t { depth += 1 } else if (a.light > 0) != (b.light > 0) { light += 1 } }
        }
        let share = { (n: Int) in String(format: "%.2f%%", 100 * Double(n) / Double(now.count)) }
        line += String(format: "\n    %@ %6.2f ms %5.2fx  light map %.2f ms once, look %.2f ms", label.padding(toLength: 17, withPad: " ", startingAt: 0), best.total, base / best.total, mapTime, best.look)
        if label != "march everything" { line += "  differs: object \(share(other)), depth \(share(depth)), shadow \(share(light))" }
        if label == "march everything" || label == "and share shadows" || label == "solve" { save("\(sceneName) \(view) \(label)") }
    }
    print(line)
} }

// How far each author's distance can be trusted: the same picture with steps a quarter as long.
if formulas {
    print("Against steps a quarter as long, every ray alone:")
    let alone = Options(sharesRays: false, sharesShadows: false)
    for ((name, scene), (_, careful)) in zip(scenes, try formulaScenes(step: 0.25)) {
        try renderer.render(careful, camera: cameras[0].1, width: size.0, height: size.1, options: alone); let truth = records()
        try renderer.render(scene, camera: cameras[0].1, width: size.0, height: size.1, options: alone); let mine = records()
        let hits = truth.count { $0.owner != Record.nothing }, passed = zip(truth, mine).count { $0.owner != Record.nothing && ($1.owner == Record.nothing || $1.t > 1.01 * $0.t) }
        print(String(format: "    %@ goes past %.2f%% of what it should hit", name.padding(toLength: 24, withPad: " ", startingAt: 0), 100 * Double(passed) / Double(max(hits, 1))))
    }
}
