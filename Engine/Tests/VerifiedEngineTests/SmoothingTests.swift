import Metal
import Testing
import simd
@testable import VerifiedEngine

@Suite("Smoothing", .serialized)
struct SmoothingTests {
    let renderer = try! Renderer(device: MTLCreateSystemDefaultDevice()!), plain = try! Renderer(device: MTLCreateSystemDefaultDevice()!)
    let size = (320, 180)
    func level(_ ratio: Float = 0.4, turn: Float = 0.3) -> PolytopeRepeat.Level { .init(group: .cube, corner: 2, distance: 1.3, ratio: ratio, turn: turn, shape: .solid(corner: 2)) }
    func camera(_ angle: Float) -> Camera { Camera(eye: SIMD3(5 * sin(angle), 1.9, 5 * cos(angle))) }

    func pixels(_ r: Renderer, _ w: Int, _ h: Int) -> [Float] { let p = r.picture.contents().assumingMemoryBound(to: UInt8.self); return (0..<w * h * 4).map { Float(p[$0]) } }
    /// Many rays for every pixel: what a smooth picture should look like.
    func truth(_ scene: Scene, _ camera: Camera) throws -> [Float] {
        let n = 6; try plain.render(scene, camera: camera, width: size.0 * n, height: size.1 * n, options: .init(hitSize: 0.5 * Float(n)))   // a hit is as near as with one ray a pixel
        let fine = pixels(plain, size.0 * n, size.1 * n); var all = [Float](repeating: 0, count: size.0 * size.1 * 4)
        for y in 0..<size.1 * n { for x in 0..<size.0 * n { for c in 0..<4 { all[(y / n * size.0 + x / n) * 4 + c] += fine[(y * size.0 * n + x) * 4 + c] / Float(n * n) } } }
        return all
    }
    /// The same from ordinary frames, each through its own part of every pixel.
    func average(_ scene: Scene, _ camera: Camera) throws -> [Float] {
        let n = 6, view = EyeView(camera, width: size.0, height: size.1); var all = [Float](repeating: 0, count: size.0 * size.1 * 4)
        for y in 0..<n { for x in 0..<n {
            try plain.render(scene, views: [view.shifted(by: (SIMD2(Float(x), Float(y)) + 0.5) / Float(n) - 0.5)])
            for (i, v) in pixels(plain, size.0, size.1).enumerated() { all[i] += v / Float(n * n) }
        } }
        return all
    }
    func error(_ a: [Float], _ b: [Float]) -> Float { (zip(a, b).reduce(0) { $0 + ($1.0 - $1.1) * ($1.0 - $1.1) } / Float(a.count)).squareRoot() }

    @Test("A still picture comes near the average of many frames, and is then kept")
    func still() throws {
        let scene = Scene(nodes: [Node(.polytopeRepeat(PolytopeRepeat(shape: .solid(corner: 2), levels: [level(), level(), level()])))]), view = camera(0.4), good = try average(scene, view)
        try plain.render(scene, camera: view, width: size.0, height: size.1); let rough = error(pixels(plain, size.0, size.1), good)
        for _ in 0..<70 { try renderer.render(scene, camera: view, width: size.0, height: size.1, options: .init(smoothsFrames: true)) }
        let smooth = error(pixels(renderer, size.0, size.1), good), frames = renderer.frames
        #expect(smooth < 0.2 * rough, "\(smooth) against \(rough)")
        try renderer.render(scene, camera: view, width: size.0, height: size.1, options: .init(smoothsFrames: true)); #expect(renderer.frames == frames)
        try renderer.render(scene, camera: view, width: size.0, height: size.1); try plain.render(scene, camera: view, width: size.0, height: size.1)
        #expect(pixels(renderer, size.0, size.1) == pixels(plain, size.0, size.1), "switched off, nothing of it is left")
    }

    @Test("While the view moves, the picture is smoother and in its place")
    func moving() throws {
        let scene = Scene(nodes: [Node(.polytopeRepeat(PolytopeRepeat(shape: .solid(corner: 2), levels: [level(), level()])))]); var angle: Float = 0
        for _ in 0..<20 { angle += 0.004; try renderer.render(scene, camera: camera(angle), width: size.0, height: size.1, options: .init(smoothsFrames: true)) }
        let good = try truth(scene, camera(angle)); try plain.render(scene, camera: camera(angle), width: size.0, height: size.1)
        let smooth = error(pixels(renderer, size.0, size.1), good), rough = error(pixels(plain, size.0, size.1), good)
        #expect(smooth < 0.8 * rough, "\(smooth) against \(rough)")
    }

    @Test("What has gone leaves no ghost")
    func ghosts() throws {
        let ball = Scene(nodes: [Node(.solid(Solid(.cube)))]), empty = Scene(nodes: []), options = Renderer.Options(smoothsFrames: true)
        for _ in 0..<10 { try renderer.render(ball, camera: camera(0.4), width: size.0, height: size.1, options: options) }
        for _ in 0..<2 { try renderer.render(empty, camera: camera(0.4), width: size.0, height: size.1, options: options) }
        try plain.render(empty, camera: camera(0.4), width: size.0, height: size.1)
        #expect(zip(pixels(renderer, size.0, size.1), pixels(plain, size.0, size.1)).allSatisfy { abs($0 - $1) <= 3 })
    }

    @Test("Values glide to exactly where they were sent, without compiling, and a new structure is there at once")
    func gliding() throws {
        var node = Node(.polytopeRepeat(PolytopeRepeat(shape: .ball, levels: [level(0.3, turn: 0.2)]))); let from = Scene(nodes: [node])
        node.content = .polytopeRepeat(PolytopeRepeat(shape: .ball, levels: [level(0.5, turn: 0.9)])); node.placement.position.x = 1; let to = Scene(nodes: [node])
        try renderer.render(from, camera: camera(0), width: 64, height: 64); let compiles = renderer.geometryCompiles
        func ratio(_ s: Scene) -> Float { if case .polytopeRepeat(let r) = s.nodes[0].content { r.levels[0].ratio } else { 0 } }
        var now = from, last = ratio(from)
        for i in 0..<200 {
            now = now.moved(toward: to, share: Scene.share(of: 1.0 / 60, duration: 0.35)); #expect(ratio(now) >= last && ratio(now) <= 0.5); last = ratio(now)
            if i % 20 == 0 { try renderer.render(now, camera: camera(0), width: 64, height: 64) }
            if i == 20 { #expect(ratio(now) > 0.48) }   // 0.35 seconds
        }
        #expect(SceneCompiler.pack(now) == SceneCompiler.pack(to)); #expect(renderer.geometryCompiles == compiles)
        node.content = .polytopeRepeat(PolytopeRepeat(shape: .ball, levels: [level(), level()])); let deeper = Scene(nodes: [node])
        #expect(SceneCompiler.pack(now.moved(toward: deeper, share: 0.1)) == SceneCompiler.pack(deeper))
        // A count jumps. A number between glides.
        func formula(_ v: [Float]) -> Scene { node.content = .formula(Formula(function: "f", source: "", values: v, container: 1)); return Scene(nodes: [node]) }
        if case .formula(let f) = formula([4, 0.5]).moved(toward: formula([8, 1.5]), share: 0.5).nodes[0].content { #expect(f.values == [8, 1]) }
    }
}
