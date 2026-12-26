// swift run -c release engine-demo [shapes | polytopes | formulas | levels | scenes] [folder for pictures]
import CoreGraphics
import Foundation
import ImageIO
import Metal
import UniformTypeIdentifiers
import VerifiedEngine
import simd

let renderer = try Renderer(device: MTLCreateSystemDefaultDevice()!)
renderer.keepsFrames = false   // every frame is timed as if something had moved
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
/// `engine-demo levels folder`: repeats with a colour for each level.
let leveled = CommandLine.arguments.dropFirst().first == "levels"
func spread(_ scene: Scene) -> Scene {
    var scene = scene; let palette: [SIMD3<Float>] = [SIMD3(0.95, 0.45, 0.2), SIMD3(0.2, 0.55, 0.95), SIMD3(0.95, 0.8, 0.25), SIMD3(0.6, 0.3, 0.85), SIMD3(0.3, 0.8, 0.5)]
    for i in scene.nodes.indices { scene.nodes[i].levelColors = Dictionary(uniqueKeysWithValues: (0...scene.nodes[i].levels).map { ($0, palette[$0 % 5]) }) }
    return scene
}
let scenes: [(String, Scene)] = leveled ? [("mixed", spread(nested(.solid(corner: 1), mixed3))), ("dodecahedra", spread(nested(.solid(corner: 0), same(.icosahedron, 0, 0, 3, ratio: 0.38, distance: 1.15)))), ("balls", spread(repeated(.ball, 3, 4)))]
    : formulas ? try formulaScenes() : polytopes
    ? [("tetrahedra, 4 levels", nested(.solid(corner: 0), same(.tetrahedron, 0, 0, 4, ratio: 0.5, distance: 0.9))),
       ("dodecahedra, 3 levels", nested(.solid(corner: 0), same(.icosahedron, 0, 0, 3, ratio: 0.38, distance: 1.15))),
       ("icosahedra turned 20 degrees, 3 levels", nested(.solid(corner: 2), same(.icosahedron, 0, 2, 3, ratio: 0.38, distance: 1.2, turn: 0.35))),
       ("cubes turned 30 degrees, 4 levels", nested(.solid(corner: 2), same(.cube, 2, 2, 4, ratio: 0.45, distance: 0.85, turn: 0.52))),
       ("mixed 3D, 3 levels", nested(.solid(corner: 1), mixed3)), ("mixed 4D, 3 levels", nested(.solid(corner: 0), mixed4))]
    : shapes
    ? [3, 4].flatMap { n in RepeatShape.allCases.map { ("\(n)D \($0) repeat, 4 levels", repeated($0, n, 4)) } }
        + [RegularSolid.dodecahedron, .icosahedron, .cell24, .cell120].map { ("\($0) alone", Scene(nodes: [Node(.solid(Solid($0, sliceTurns: turns, sliceOffset: [0.12])), placement: Placement(scale: 1.6, rotation: tilt), color: SIMD3(0.35, 0.7, 0.95))])) }
    : [("together", Scene(nodes: together)), ("repeats only", Scene(nodes: [cube, tesseract])), ("mandelbox only", Scene(nodes: [box]))]
@MainActor func save(_ name: String, width: Int, height: Int, in folder: String) {
    let data = Data(bytes: renderer.picture.contents(), count: width * height * 4) as CFData
    let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: CGDataProvider(data: data)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    let out = CGImageDestinationCreateWithURL(URL(fileURLWithPath: "\(folder)/\(name).png") as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(out, image, nil); CGImageDestinationFinalize(out)
}
/// `engine-demo scenes folder [part of a name]`: every scene of the app that the engine can draw whole.
/// With `<scene>.depth` files in the folder (1024 x 1024 floats, the app's own depth), compares every pixel.
if CommandLine.arguments.dropFirst().first == "scenes", let folder = CommandLine.arguments.dropFirst(2).first {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let kleinian = try FormulaFile(contentsOf: root.appending(path: "Engine/Formulas/Kleinian.threshfx")), side = 1024
    func contents(_ path: String) throws -> [URL] { try FileManager.default.contentsOfDirectory(at: root.appending(path: path), includingPropertiesForKeys: nil) }
    let formulas = SceneFile.formulas(try (contents("Engine/Formulas") + contents("Threshold/Examples/Formulas/DE")).map { try FormulaFile(contentsOf: $0, helpers: [kleinian]) })
    let only = CommandLine.arguments.dropFirst(3).first
    try FileManager.default.createDirectory(atPath: folder + "/engine", withIntermediateDirectories: true)
    print("Scene: GPU ms at \(side) x \(side) without shadows, every ray alone / rays shared, then the same with shadows")
    for url in try (["Scenes", "Mixed", "Music Presets"].flatMap({ try contents("Threshold/Examples/\($0)") }) + contents("SampleScenes/PORT")).filter({ $0.pathExtension.hasPrefix("thresh") }).sorted(by: { $0.path < $1.path }) {
        if let only, !url.lastPathComponent.localizedCaseInsensitiveContains(only) { continue }
        var file: SceneFile
        do { file = try SceneFile(data: Data(contentsOf: url), formulas: formulas) } catch { print("\(url.lastPathComponent): \(error.localizedDescription)"); continue }
        if let s = ProcessInfo.processInfo.environment["STEP"].flatMap(Float.init), case .formula(var f) = file.scene.nodes[0].content { f.step = s; file.scene.nodes[0].content = .formula(f) }
        // `PINNED=1`: the moving colours where the app's benchmark pictures hold them.
        if ProcessInfo.processInfo.environment["PINNED"] != nil, var p = file.scene.palette { p.offset = 0.25; p.cycling = 0; p.hueSpeed = 1 / (2 * .pi); file.scene.palette = p; file.scene.time = 1 }
        guard file.missing.isEmpty else { print("\(file.name): not whole, without \(file.missing.joined(separator: ", "))"); continue }
        // `TRUTH=1`: what each engine steps past, against very careful steps in this one.
        if ProcessInfo.processInfo.environment["TRUTH"] != nil {
            let name = url.deletingPathExtension().lastPathComponent
            guard let data = try? Data(contentsOf: URL(fileURLWithPath: "\(folder)/\(name).depth")) else { continue }
            func ts(_ o: Renderer.Options, step: Float) throws -> [Float] {
                var scene = file.scene; if case .formula(var f) = scene.nodes[0].content { f.step = step; scene.nodes[0].content = .formula(f) }
                try renderer.render(scene, camera: file.camera, width: side, height: side, options: o)
                return UnsafeBufferPointer(start: renderer.records.contents().bindMemory(to: Record.self, capacity: side * side), count: side * side).map { $0.owner == Record.nothing ? .infinity : $0.t }
            }
            let alone = Renderer.Options(sharesRays: false, castsShadows: false, hitSize: 0.1, steps: 6000), truth = try ts(alone, step: 0.1)
            let mine = try ts(.init(castsShadows: false, hitSize: 0.1), step: 1), depth = data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }, half = tan(Double(file.camera.fieldOfView) / 2)
            var hits = 0, past = 0, theirs = 0, short = 0
            for i in truth.indices where truth[i].isFinite {
                hits += 1; if mine[i] > 1.02 * truth[i] { past += 1 }; if mine[i] < 0.98 * truth[i] { short += 1 }
                let d = Double(depth[i]), x = (Double(i % side) - 511.5) / 512 * half, y = (Double(i / side) - 511.5) / 512 * half
                if d >= 0.99999 || 0.0100002 / (1.00002 - d) * (1 + x * x + y * y).squareRoot() > 1.02 * Double(truth[i]) { theirs += 1 }
            }
            let share = { (n: Int) in String(format: "%5.1f%%", 100 * Double(n) / Double(max(hits, 1))) }
            print("\(file.name.padding(toLength: 22, withPad: " ", startingAt: 0)) goes past: the app \(share(theirs)), here \(share(past)); stops short here \(share(short))"); continue
        }
        let near = ProcessInfo.processInfo.environment["NEAR"].flatMap(Float.init) ?? 0.5
        // `PULSE=1`: the scene with every level pulsing, as a moving picture, and what a frame of it costs.
        if ProcessInfo.processInfo.environment["PULSE"] != nil {
            let side = 540, frames = 48, out = URL(fileURLWithPath: "\(folder)/\(file.name).gif"); var scene = spread(file.scene), looks: [Double] = []
            for k in 0...scene.nodes[0].levels { scene.nodes[0].levelPulses[k] = Pulse(to: [SIMD3(0.1, 0.5, 0.9), SIMD3(0.95, 0.2, 0.45), SIMD3(0.1, 0.8, 0.75), SIMD3(1, 0.6, 0.1), SIMD3(0.75, 0.2, 0.95)][k % 5], speed: 0.5, offset: 0.2 * Float(k)) }
            renderer.keepsFrames = true; let made = renderer.frames, gif = CGImageDestinationCreateWithURL(out as CFURL, UTType.gif.identifier as CFString, frames, nil)!
            CGImageDestinationSetProperties(gif, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
            for i in 0..<frames {
                scene.time = 2 * Double(i) / Double(frames); let t = try renderer.render(scene, camera: file.camera, width: side, height: side); if i > 0 { looks.append(t.total) }
                let data = Data(bytes: renderer.picture.contents(), count: side * side * 4) as CFData
                let image = CGImage(width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: side * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: CGDataProvider(data: data)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
                CGImageDestinationAddImage(gif, image, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 2.0 / Double(frames)]] as CFDictionary)
            }
            CGImageDestinationFinalize(gif); print("\(file.name): \(frames) frames, shape drawn \(renderer.frames - made) time, a later frame \(String(format: "%.2f", looks.sorted()[looks.count / 2])) ms"); renderer.keepsFrames = false; continue
        }
        func fastest(_ o: Renderer.Options) throws -> Double {
            if ProcessInfo.processInfo.environment["NEAR"] != nil { return 0 }
            _ = try renderer.render(file.scene, camera: file.camera, width: side, height: side, options: o)
            return try (0..<12).map { _ in let t = try renderer.render(file.scene, camera: file.camera, width: side, height: side, options: o); return t.geometry + t.look }.min()!
        }
        let lockedTimes = try [fastest(.init(castsShadows: false, isLocked: true)), fastest(.init(isLocked: true))], lockSeconds = renderer.lastCompileSeconds
        let times = try [fastest(.init(sharesRays: false, castsShadows: false)), fastest(.init(castsShadows: false)), fastest(.init(sharesRays: false, sharesShadows: false)), fastest(.init())]
        var line = file.name.padding(toLength: 22, withPad: " ", startingAt: 0) + String(format: "%6.2f /%6.2f   %6.2f /%6.2f", times[0], times[1], times[2], times[3]) + String(format: "   locked %6.2f %6.2f (%.1f s)", lockedTimes[0], lockedTimes[1], lockSeconds)
        let name = url.deletingPathExtension().lastPathComponent
        try renderer.render(file.scene, camera: file.camera, width: side, height: side, options: .init(hitSize: near))
        let mine = Array(UnsafeBufferPointer(start: renderer.records.contents().bindMemory(to: Record.self, capacity: side * side), count: side * side))
        // Distances along each ray, -1 for none, for other tools.
        try mine.map { $0.owner == Record.nothing ? -1 : $0.t }.withUnsafeBytes { Data($0) }.write(to: URL(fileURLWithPath: "\(folder)/engine/\(name).t"))
        if let data = try? Data(contentsOf: URL(fileURLWithPath: "\(folder)/\(name).depth")), data.count == side * side * 4 {
            let depth = data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }, half = tan(Double(file.camera.fieldOfView) / 2)
            var both = 0, same = 0, close = 0, nearer = 0, onlyApp = 0, onlyMine = 0
            for y in 0..<side { for x in 0..<side {
                // The app's depth: 1.00002 - 0.0100002 / z, with z straight ahead.
                let d = Double(depth[y * side + x]), r = mine[y * side + x], hit = r.owner != Record.nothing
                let px = (Double(x) + 0.5 - 512) / 512 * half, py = (Double(y) + 0.5 - 512) / 512 * half
                let theirs = 0.0100002 / (1.00002 - d) * (1 + px * px + py * py).squareRoot(), found = d < 0.99999 
                if found, hit { both += 1; let off = Double(r.t) / theirs - 1; if abs(off) < 0.003 { same += 1 }; if abs(off) < 0.02 { close += 1 } else if off < 0 { nearer += 1 } } else if found { onlyApp += 1 } else if hit { onlyMine += 1 }
            } }
            let share = { (n: Int, of: Int) in String(format: "%.1f%%", 100 * Double(n) / Double(max(of, 1))) }
            line += "   both hit \(share(both, side * side)): depth within 0.3% \(share(same, both)), 2% \(share(close, both)), nearer here \(share(nearer, both)); only the app \(share(onlyApp, side * side)), only here \(share(onlyMine, side * side))"
        }
        save(name, width: side, height: side, in: folder + "/engine"); print(line)
    }
    exit(0)
}
/// `engine-demo editing`: what a frame costs while a repeat is still, while the camera moves, and while a value is edited.
if CommandLine.arguments.dropFirst().first == "editing" {
    func touching(_ shape: PolytopeRepeat.Shape, _ levels: [Level]) -> PolytopeRepeat {
        var r = PolytopeRepeat(shape: shape, levels: levels); for i in r.levels.indices { r.levels[i].distance = r.touching(i) }; return r
    }
    let made: [(String, (Float) -> PolytopeRepeat)] = [
        ("Starburst: balls on a cube's faces, 5 levels", { s in touching(.ball, (0..<5).map { _ in Level(group: .cube, corner: 2, ratio: s) }) }),
        ("Corner Blocks: cubes on a cube's corners, 5 levels", { s in touching(.solid(corner: 2), (0..<5).map { _ in Level(group: .cube, corner: 0, ratio: s, shape: .solid(corner: 2)) }) }),
        ("Corner Blocks turned by nothing to see",  { s in touching(.solid(corner: 2), (0..<5).map { _ in Level(group: .cube, corner: 0, ratio: s, turn: 1e-5, shape: .solid(corner: 2)) }) }),
        ("Corner Blocks turned 10 degrees", { s in touching(.solid(corner: 2), (0..<5).map { _ in Level(group: .cube, corner: 0, ratio: s, turn: 0.17, shape: .solid(corner: 2)) }) }),
        ("Icosahedral Bloom: balls on 12 corners, 4 levels", { s in touching(.ball, (0..<4).map { _ in Level(group: .icosahedron, corner: 0, ratio: s * 0.3 / 0.45) }) }),
        ("Dodecahedra on 12 corners, 4 levels", { s in touching(.solid(corner: 0), (0..<4).map { _ in Level(group: .icosahedron, corner: 0, ratio: s * 0.3 / 0.45, shape: .solid(corner: 0)) }) })]
    let w = 2560, h = 1600, frames = 30; renderer.keepsFrames = true
    print("Milliseconds a frame at \(w) x \(h), with hard shadows, median of \(frames): GPU, and the CPU's own work beside it")
    for (name, make) in made {
        func scene(_ s: Float) -> Scene { Scene(nodes: [Node(.polytopeRepeat(make(s)), placement: Placement(scale: 1.9, rotation: tilt), color: SIMD3(0.75, 0.6, 0.95))]) }
        func run(_ label: String, _ frame: (Int) -> (Scene, Camera)) throws -> String {
            var gpu: [Double] = [], cpu: [Double] = [], light: [Double] = []
            for i in 0..<frames {
                let start = ContinuousClock.now; let (s, c) = frame(i); let t = try renderer.render(s, camera: c, width: w, height: h)
                let wall = (ContinuousClock.now - start) / .milliseconds(1)
                if i > 1 { gpu.append(t.total); cpu.append(wall - t.total); light.append(t.light) }
            }
            func mid(_ v: [Double]) -> Double { v.sorted()[v.count / 2] }
            return String(format: "    %@ GPU %6.2f (light's map %5.2f)   CPU %5.2f", label.padding(toLength: 22, withPad: " ", startingAt: 0), mid(gpu), mid(light), mid(cpu))
        }
        let still = Camera(eye: SIMD3(1.0, 1.9, 7.5)); _ = try renderer.render(scene(0.45), camera: still, width: w, height: h)
        print(name)
        print(try run("still") { _ in (scene(0.45), still) })
        print(try run("camera turning") { i in (scene(0.45), Camera(eye: SIMD3(1.0 + 0.02 * Float(i), 1.9, 7.5))) })
        print(try run("size being dragged") { i in (scene(0.45 - 0.002 * Float(i)), still) })
        // Where a redrawn frame goes: the same turning camera with parts left out.
        func turning(_ label: String, _ o: Options) throws -> String {
            var gpu: [Double] = []; for i in 0..<12 { let t = try renderer.render(scene(0.45), camera: Camera(eye: SIMD3(1.0 + 0.02 * Float(i), 1.9, 7.5)), width: w, height: h, options: o); if i > 1 { gpu.append(t.total) } }
            return String(format: "%@ %.2f", label, gpu.sorted()[gpu.count / 2])
        }
        print("    turning, no shadows, by the most steps a ray may take: " + (try [4, 8, 16, 32, 64, 1000].map { try turning("\($0):", .init(castsShadows: false, steps: $0)) }).joined(separator: ", "))
        print("    turning, GPU: " + (try [turning("no shadows", .init(castsShadows: false)), turning("no shared rays", .init(sharesRays: false)), turning("neither", .init(sharesRays: false, castsShadows: false)), turning("exact edges", .init(isExact: true)), turning("exact, no shadows", .init(isExact: true, castsShadows: false)), turning("all marched", .init(strategy: .marched)), turning("all marched, no shadows", .init(strategy: .marched, castsShadows: false))]).joined(separator: ", "))
        let before = renderer.geometryCompiles
        var hitch = 0.0; for (i, turn) in [Float(0), 0.01, 0, 0.3].enumerated() {
            var r = make(0.45); for k in r.levels.indices { r.levels[k].turn += turn }
            let start = ContinuousClock.now; _ = try renderer.render(Scene(nodes: [Node(.polytopeRepeat(r), placement: Placement(scale: 1.9, rotation: tilt))]), camera: still, width: w, height: h)
            if i == 1 { hitch = (ContinuousClock.now - start) / .milliseconds(1) }
        }
        print(String(format: "    turning from 0: %d new program%@, first frame %.0f ms", renderer.geometryCompiles - before, renderer.geometryCompiles - before == 1 ? "" : "s", hitch))
    }
    exit(0)
}
let cameras: [(String, Camera)] = formulas ? [("whole", Camera(eye: SIMD3(1.0, 1.9, 5.2))), ("filling the view", Camera(eye: SIMD3(0.35, 0.7, 1.95)))]
    : shapes || polytopes || leveled ? [("", Camera(eye: SIMD3(1.0, 1.9, 5.2)))] : [("wide", Camera(eye: SIMD3(1.2, 2.6, 8.5), target: SIMD3(0, -0.1, 0))), ("close", Camera(eye: SIMD3(-1.6, 1.0, 4.3), target: SIMD3(-1.6, -0.1, 0)))]
let size = (1920, 1080), folder = CommandLine.arguments.dropFirst(shapes || polytopes || formulas || leveled ? 2 : 1).first
typealias Options = Renderer.Options
let ways: [(String, Options)] = [("march everything", Options(strategy: .marched, sharesRays: false, sharesShadows: false))]
    + (formulas ? [("share rays", Options(sharesShadows: false)), ("and share shadows", Options())] : polytopes ? [("march, share all", Options(strategy: .marched)), ("solve", Options(isExact: true))] : [("solve, share rays", Options(sharesShadows: false)), ("and share shadows", Options())])

@MainActor func save(_ name: String) { if let folder { save(name, width: size.0, height: size.1, in: folder) } }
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
