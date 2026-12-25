import Foundation
import Metal
import Testing
import simd
@testable import VerifiedEngine

@Suite("Verified engine", .serialized)
struct EngineTests {
    let renderer = try! Renderer(device: MTLCreateSystemDefaultDevice()!)
    let camera = Camera(eye: SIMD3(2.4, 1.9, 4.2))
    let size = (320, 180)

    func draw(_ scene: Scene, _ options: Renderer.Options = .init()) throws -> [Record] {
        try renderer.render(scene, camera: camera, width: size.0, height: size.1, options: options)
        return Array(UnsafeBufferPointer(start: renderer.records.contents().bindMemory(to: Record.self, capacity: size.0 * size.1), count: size.0 * size.1))
    }

    /// Every ball, listed. Uses none of the engine's math.
    func balls(_ r: CubeRepeat) -> [(SIMD3<Double>, Double)] {
        var all = [(SIMD3<Double>.zero, 1.0)], last = all
        for _ in 0..<r.levels {
            last = last.flatMap { c, radius in (0..<6).map { k in
                var axis = SIMD3<Double>.zero; axis[k / 2] = k % 2 == 0 ? 1 : -1
                return (c + axis * radius * Double(r.site), radius * Double(r.ratio))
            } }
            all += last
        }
        return all
    }

    @Test("Solved hits match a list of every ball", arguments: 0...3)
    func bruteForce(levels: Int) throws {
        // Small enough that no copy crosses into its neighbour's region.
        let shape = CubeRepeat(levels: levels, ratio: 0.35, site: 1.3), list = balls(shape)
        let drawn = try draw(Scene(nodes: [Node(.cubeRepeat(shape))]))
        let forward = simd_normalize(SIMD3<Double>(camera.target - camera.eye)), right = simd_normalize(simd_cross(forward, SIMD3(0, 1, 0))), up = simd_cross(right, forward)
        let eye = SIMD3<Double>(camera.eye), pixel = 2 * tan(Double(camera.fieldOfView) / 2) / Double(size.1)
        var hits = 0, wrong = 0
        for y in 0..<size.1 { for x in 0..<size.0 {
            let px = (Double(x) + 0.5 - Double(size.0) / 2) * pixel, py = (Double(y) + 0.5 - Double(size.1) / 2) * pixel
            let d = simd_normalize(forward + px * right - py * up)
            var t = Double.infinity
            for (c, radius) in list { let b = simd_dot(c - eye, d), h = radius * radius - simd_length_squared(c - eye - b * d); if h >= 0, b - sqrt(h) > 0 { t = min(t, b - sqrt(h)) } }
            let mine = drawn[y * size.0 + x]
            if t.isFinite { hits += 1 }
            if t.isFinite != (mine.owner != Record.nothing) || (t.isFinite && abs(Double(mine.t) - t) > 2e-4 * t) { wrong += 1 }
        } }
        #expect(hits > 4000)
        #expect(Double(wrong) < 0.001 * Double(hits), "\(wrong) of \(hits)")   // a grazing ray may round either way
    }

    /// Large copies are cut by the mirrors between them (Proofs/ThresholdProofs/Cut.lean). Here every
    /// ball is listed with the stretch of the ray that its own and its ancestors' regions leave it.
    @Test("Copies too large to fit are cut at the mirrors", arguments: [0.42, 0.5, 0.55] as [Float])
    func cutCopies(ratio: Float) throws {
        let shape = CubeRepeat(levels: 3, ratio: ratio, site: 1.3), drawn = try draw(Scene(nodes: [Node(.cubeRepeat(shape))]))
        let forward = simd_normalize(SIMD3<Double>(camera.target - camera.eye)), right = simd_normalize(simd_cross(forward, SIMD3(0, 1, 0))), up = simd_cross(right, forward)
        let eye = SIMD3<Double>(camera.eye), pixel = 2 * tan(Double(camera.fieldOfView) / 2) / Double(size.1)
        func first(_ c: SIMD3<Double>, _ radius: Double, _ d: SIMD3<Double>, _ lo: Double, _ hi: Double, _ levels: Int, _ best: inout Double) {
            let p = eye - c, b = simd_dot(p, d), h = radius * radius - simd_length_squared(p - b * d)
            if h >= 0 { let enter = max(lo, -b - sqrt(h)), leave = min(hi, -b + sqrt(h)); if enter <= leave { best = min(best, enter) } }
            guard levels > 0 else { return }
            for k in 0..<6 {
                var axis = SIMD3<Double>.zero; axis[k / 2] = k % 2 == 0 ? 1 : -1
                var from = lo, to = hi   // the region of this copy: x · axis >= |x_j| for the other axes
                for j in 0..<3 where j != k / 2 { for side in [1.0, -1.0] {
                    var n = axis; n[j] = side
                    let at = simd_dot(p, n), slope = simd_dot(d, n)
                    if abs(slope) < 1e-14 { if at < 0 { to = -.infinity } } else if slope > 0 { from = max(from, -at / slope) } else { to = min(to, -at / slope) }
                } }
                if from <= to { first(c + axis * radius * Double(shape.site), radius * Double(ratio), d, from, to, levels - 1, &best) }
            }
        }
        var hits = 0, wrong = 0
        for y in stride(from: 0, to: size.1, by: 2) { for x in stride(from: 1, to: size.0, by: 2) {
            let px = (Double(x) + 0.5 - Double(size.0) / 2) * pixel, py = (Double(y) + 0.5 - Double(size.1) / 2) * pixel
            var t = Double.infinity
            first(.zero, 1, simd_normalize(forward + px * right - py * up), 0, .infinity, shape.levels, &t)
            let mine = drawn[y * size.0 + x]
            if t.isFinite { hits += 1 }
            if t.isFinite != (mine.owner != Record.nothing) || (t.isFinite && abs(Double(mine.t) - t) > 2e-4 * t) { wrong += 1 }
        } }
        #expect(hits > 2000)
        #expect(Double(wrong) < 0.001 * Double(hits), "\(wrong) of \(hits)")
    }

    @Test("Solving and marching draw the same thing in 3D, 4D and 5D", arguments: 3...5)
    func dimensions(n: Int) throws {
        let shape = CubeRepeat(dimension: n, levels: 3, sliceTurns: [(0, 3, 0.5), (2, 4, 0.4)], sliceOffset: [0.1, 0.1])
        let scene = Scene(nodes: [Node(.cubeRepeat(shape), placement: Placement(position: SIMD3(0.2, -0.1, 0), scale: 0.9, rotation: simd_quatf(angle: 0.7, axis: simd_normalize(SIMD3(1, 2, 0.5)))))])
        let solved = try draw(scene), marched = try draw(scene, .init(strategy: .marched, sharesRays: false))
        let apart = zip(solved, marched).filter { $0.owner != $1.owner || ($0.owner != Record.nothing && abs($0.t - $1.t) > 0.02 * $0.t) }.count
        #expect(solved.contains { $0.owner == 0 })
        #expect(Double(apart) < 0.02 * Double(solved.count), "\(apart)")
    }

    @Test("Only structure compiles: values, colours, light and camera do not")
    func compiles() throws {
        var scene = Scene(nodes: [Node(.cubeRepeat(CubeRepeat(levels: 2))), Node(.formula(.mandelbox()), placement: Placement(position: SIMD3(3, 0, 0), scale: 0.2))])
        _ = try draw(scene); #expect(renderer.geometryCompiles == 1)
        scene.nodes[0].placement.position.x = -1; scene.nodes[0].placement.scale = 0.7
        scene.nodes[0].content = .cubeRepeat(CubeRepeat(levels: 2, ratio: 0.5, site: 1.4))
        scene.nodes[1].content = .formula(.mandelbox(scale: 3, innerRadiusSquared: 0.1, iterations: 6))
        scene.nodes[0].color = SIMD3(1, 0, 0); scene.light = SIMD3(0, 1, 0); scene.sky = .zero
        _ = try draw(scene); #expect(renderer.geometryCompiles == 1)
        scene.nodes[0].content = .cubeRepeat(CubeRepeat(levels: 3))
        _ = try draw(scene); #expect(renderer.geometryCompiles == 2)
        scene.nodes[0].content = .cubeRepeat(CubeRepeat(levels: 2))   // undo: already built
        _ = try draw(scene); #expect(renderer.geometryCompiles == 2)
    }

    @Test("A node keeps its address when others move or leave")
    func addresses() {
        var scene = Scene(nodes: (0..<12).map { Node(.cubeRepeat(CubeRepeat(levels: $0 % 4)), placement: Placement(scale: Float($0 + 1))) })
        let id = scene.nodes[7].id
        scene.nodes.swapAt(7, 2); scene.nodes.remove(at: 0)
        let compiled = SceneCompiler.compile(scene), words = SceneCompiler.pack(scene)
        #expect(words.count == compiled.wordCount)
        #expect(words[compiled.layout[id]!.lowerBound] == 8)   // the first word is the node's scale
    }

    @Test("Sharing rays leaves the picture alone")
    func sharing() throws {
        let scene = Scene(nodes: [Node(.formula(.mandelbox()), placement: Placement(scale: 0.2))])
        let alone = try draw(scene, .init(sharesRays: false)), shared = try draw(scene)
        let apart = zip(alone, shared).filter { $0.owner != $1.owner || ($0.owner != Record.nothing && abs($0.t - $1.t) > 0.01 * $0.t) }.count
        #expect(alone.contains { $0.owner == 0 })
        #expect(Double(apart) < 0.005 * Double(alone.count), "\(apart)")
    }

    @Test("Sharing shadow rays leaves the shadows alone, and the camera does not remake the map")
    func sharedShadows() throws {
        var scene = Scene(nodes: [Node(.formula(.mandelbox()), placement: Placement(position: SIMD3(0.3, 0, 0), scale: 0.2)), Node(.cubeRepeat(CubeRepeat(levels: 2)), placement: Placement(position: SIMD3(-2, 0.5, 0.5), scale: 0.5))])
        for light in [SIMD3<Float>(0.5, 0.8, 0.45), SIMD3(0, 1, 0), SIMD3(-1, 0.1, 0.2)] {
            scene.light = simd_normalize(light)
            let alone = try draw(scene, .init(sharesShadows: false))
            for map in ["quick", "fine"] {
                let shared = try draw(scene)
                #expect(alone.contains { $0.owner == 0 && $0.light > 0 })
                let apart = zip(alone, shared).filter { ($0.light > 0) != ($1.light > 0) }.count
                #expect(Double(apart) < 0.001 * Double(alone.count), "\(map): \(apart)")
            }
        }
        #expect(renderer.lightMaps == 6)
        try renderer.render(scene, camera: Camera(eye: SIMD3(-3, 1, 3)), width: 64, height: 36); #expect(renderer.lightMaps == 6)
        scene.nodes[0].color = SIMD3(1, 0, 0); _ = try draw(scene); #expect(renderer.lightMaps == 6)
        scene.nodes[0].placement.scale = 0.21; _ = try draw(scene); #expect(renderer.lightMaps == 7)
    }

    @Test("The ends of every slider draw, and so does an empty scene")
    func extremes() throws {
        #expect(try draw(Scene(nodes: [])).allSatisfy { $0.owner == Record.nothing })
        for (n, levels, ratio, site) in [(3, 7, 0.55, 1.0), (5, 7, 0.55, 1.8), (4, 7, 0.2, 1.8), (5, 0, 0.2, 1.0)] as [(Int, Int, Float, Float)] {
            for offset in [-1, 0, 1] as [Float] {
                let shape = CubeRepeat(dimension: n, levels: levels, ratio: ratio, site: site, sliceTurns: [(0, 3, 1.57), (2, 4, 1.57)], sliceOffset: [offset, offset])
                let drawn = try draw(Scene(nodes: [Node(.cubeRepeat(shape))]))
                #expect(drawn.allSatisfy { $0.owner == Record.nothing || ($0.t.isFinite && $0.t > 0) })
                if offset == 0 { #expect(drawn.contains { $0.owner == 0 }) }
            }
        }
        for (scale, inner, iterations) in [(1.7, 0.02, 16), (3.2, 0.9, 1), (2.5, 0.25, 12)] as [(Float, Float, Int)] {
            let drawn = try draw(Scene(nodes: [Node(.formula(.mandelbox(scale: scale, innerRadiusSquared: inner, iterations: iterations)), placement: Placement(scale: 0.2))]))
            #expect(drawn.contains { $0.owner == 0 } && drawn.allSatisfy { $0.owner == Record.nothing || $0.t.isFinite })
        }
    }

    @Test("The picture reaches a window's texture, colours in order")
    func showing() throws {
        var scene = Scene(nodes: [Node(.cubeRepeat(CubeRepeat(levels: 1)), color: SIMD3(1, 0.2, 0))]); scene.sky = SIMD3(0, 0, 1)
        _ = try draw(scene)
        let about = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: size.0, height: size.1, mipmapped: false)
        about.usage = .shaderWrite; about.storageMode = .shared
        let screen = renderer.device.makeTexture(descriptor: about)!
        renderer.show(on: nil, texture: screen)!.waitUntilCompleted()
        let count = size.0 * size.1, picture = renderer.picture.contents().bindMemory(to: SIMD4<UInt8>.self, capacity: count)
        var shown = [SIMD4<UInt8>](repeating: .zero, count: count)
        screen.getBytes(&shown, bytesPerRow: size.0 * 4, from: MTLRegionMake2D(0, 0, size.0, size.1), mipmapLevel: 0)
        #expect((0..<count).allSatisfy { shown[$0].z == picture[$0].x && shown[$0].y == picture[$0].y && shown[$0].x == picture[$0].z })
        #expect(shown[0].x > 200 && shown[0].z == 0)   // blue sky, stored blue first
        #expect(shown[count / 2 + size.0 / 2].z > 100) // red ball in the middle
    }
}
