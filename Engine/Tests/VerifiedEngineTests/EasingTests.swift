import Metal
import Testing
import simd
@testable import VerifiedEngine

@Suite("Easing", .serialized)
struct EasingTests {
    let renderer = try! Renderer(device: MTLCreateSystemDefaultDevice()!)
    func level(_ ratio: Float = 0.4, turn: Float = 0.3) -> PolytopeRepeat.Level { .init(group: .cube, corner: 2, distance: 1.3, ratio: ratio, turn: turn, shape: .solid(corner: 2)) }
    func camera(_ angle: Float) -> Camera { Camera(eye: SIMD3(5 * sin(angle), 1.9, 5 * cos(angle))) }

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
