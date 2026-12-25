// swift run -c release engine-demo [shapes] [folder for pictures]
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
let scenes: [(String, Scene)] = shapes
    ? [3, 4].flatMap { n in RepeatShape.allCases.map { ("\(n)D \($0) repeat, 4 levels", repeated($0, n, 4)) } }
        + [RegularSolid.dodecahedron, .icosahedron, .cell24, .cell120].map { ("\($0) alone", Scene(nodes: [Node(.solid(Solid($0, sliceTurns: turns, sliceOffset: [0.12])), placement: Placement(scale: 1.6, rotation: tilt), color: SIMD3(0.35, 0.7, 0.95))])) }
    : [("together", Scene(nodes: together)), ("repeats only", Scene(nodes: [cube, tesseract])), ("mandelbox only", Scene(nodes: [box]))]
let cameras: [(String, Camera)] = shapes ? [("", Camera(eye: SIMD3(1.0, 1.9, 5.2)))] : [("wide", Camera(eye: SIMD3(1.2, 2.6, 8.5), target: SIMD3(0, -0.1, 0))), ("close", Camera(eye: SIMD3(-1.6, 1.0, 4.3), target: SIMD3(-1.6, -0.1, 0)))]
let size = (1920, 1080), folder = CommandLine.arguments.dropFirst(shapes ? 2 : 1).first
typealias Options = Renderer.Options
let ways: [(String, Options)] = [("march everything", Options(strategy: .marched, sharesRays: false, sharesShadows: false)), ("solve, share rays", Options(sharesShadows: false)), ("and share shadows", Options())]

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
        if label == "march everything" || label == "and share shadows" { save("\(sceneName) \(view) \(label)") }
    }
    print(line)
} }
