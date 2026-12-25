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

    /// The faces of a repeat's shape in 3D, as normals (any length) and heights. None for the ball.
    func faces(_ shape: RepeatShape) -> [(SIMD3<Double>, Double)] {
        var all: [(SIMD3<Double>, Double)] = []
        switch shape {
        case .ball: break
        case .cube: for k in 0..<3 { for s in [1.0, -1] { var n = SIMD3<Double>.zero; n[k] = s; all.append((n, 1 / 3.0.squareRoot())) } }
        case .octahedron: for a in [1.0, -1] { for b in [1.0, -1] { for c in [1.0, -1] { all.append((SIMD3(a, b, c), 1)) } } }
        case .rhombic: for k in 0..<3 { for a in [1.0, -1] { for b in [1.0, -1] { var n = SIMD3(a, a, a); n[k] = 0; n[(k + 1) % 3] = b; all.append((n, 1)) } } }
        }
        return all
    }

    /// Large copies are cut by the mirrors between them (Proofs/ThresholdProofs/Cut.lean). Here every
    /// copy is listed with the stretch of the ray that its own and its ancestors' regions leave it.
    @Test("Repeats match a list of every copy, cut or not", arguments: RepeatShape.allCases, [0.35, 0.55] as [Float])
    func everyCopy(kind: RepeatShape, ratio: Float) throws {
        let shape = CubeRepeat(shape: kind, levels: 2, ratio: ratio, site: 1.3), drawn = try draw(Scene(nodes: [Node(.cubeRepeat(shape))])), faces = faces(kind)
        let forward = simd_normalize(SIMD3<Double>(camera.target - camera.eye)), right = simd_normalize(simd_cross(forward, SIMD3(0, 1, 0))), up = simd_cross(right, forward)
        let eye = SIMD3<Double>(camera.eye), pixel = 2 * tan(Double(camera.fieldOfView) / 2) / Double(size.1)
        /// The ray behind every plane `x . n <= h`.
        func clip(_ planes: [(SIMD3<Double>, Double)], _ p: SIMD3<Double>, _ d: SIMD3<Double>, _ lo: inout Double, _ hi: inout Double) {
            for (n, h) in planes {
                let gap = h - simd_dot(p, n), slope = simd_dot(d, n)
                if abs(slope) < 1e-14 { if gap < 0 { hi = -.infinity } } else if slope > 0 { hi = min(hi, gap / slope) } else { lo = max(lo, gap / slope) }
            }
        }
        func first(_ c: SIMD3<Double>, _ s: Double, _ d: SIMD3<Double>, _ lo: Double, _ hi: Double, _ levels: Int, _ best: inout Double) {
            let p = eye - c; var enter = lo, leave = hi
            if kind == .ball {
                let b = simd_dot(p, d), h = s * s - simd_length_squared(p - b * d)
                if h >= 0 { enter = max(lo, -b - sqrt(h)); leave = min(hi, -b + sqrt(h)) } else { leave = -.infinity }
            } else { clip(faces.map { ($0.0, $0.1 * s) }, p, d, &enter, &leave) }
            if enter <= leave { best = min(best, enter) }
            guard levels > 0 else { return }
            for k in 0..<6 {
                var axis = SIMD3<Double>.zero; axis[k / 2] = k % 2 == 0 ? 1 : -1
                var from = lo, to = hi   // the region of this copy: x . axis >= |x_j| for the other axes
                clip((0..<3).filter { $0 != k / 2 }.flatMap { j in [1.0, -1.0].map { side in var n = -axis; n[j] = side; return (n, 0) } }, p, d, &from, &to)
                if from <= to { first(c + axis * s * Double(shape.site), s * Double(ratio), d, from, to, levels - 1, &best) }
            }
        }
        var hits = 0, wrong = 0
        for y in stride(from: 0, to: size.1, by: 3) { for x in stride(from: 1, to: size.0, by: 3) {
            let px = (Double(x) + 0.5 - Double(size.0) / 2) * pixel, py = (Double(y) + 0.5 - Double(size.1) / 2) * pixel
            var t = Double.infinity
            first(.zero, 1, simd_normalize(forward + px * right - py * up), 0, .infinity, shape.levels, &t)
            let mine = drawn[y * size.0 + x]
            if t.isFinite { hits += 1 }
            if t.isFinite != (mine.owner != Record.nothing) || (t.isFinite && abs(Double(mine.t) - t) > 2e-4 * t) { wrong += 1 }
        } }
        #expect(hits > 400)
        #expect(wrong <= hits / 500, "\(wrong) of \(hits)")   // a ray along an edge may round either way
    }

    @Test("Solids match their faces, in their own dimension", arguments: RegularSolid.allCases)
    func solids(kind: RegularSolid) throws {
        let count: [RegularSolid: Int] = [.tetrahedron: 4, .cube: 6, .octahedron: 8, .dodecahedron: 12, .icosahedron: 20, .cell5: 5, .cell8: 8, .cell16: 16, .cell24: 24, .cell120: 120]
        #expect(Set(kind.normals.map { $0.map { ($0 * 1e6).rounded() } }).count == count[kind]!)
        let solid = Solid(normals: kind.normals, sliceTurns: [(0, 3, 0.6), (1, 3, 0.3)], sliceOffset: [0.15])
        let place = Placement(position: SIMD3(0.2, -0.1, 0.1), scale: 0.9, rotation: simd_quatf(angle: 0.7, axis: simd_normalize(SIMD3(1, 2, 0.5))))
        let scene = Scene(nodes: [Node(.solid(solid), placement: place)]), drawn = try draw(scene), n = solid.dimension
        /// World to the solid's own space, one step at a time.
        func own(_ v: SIMD3<Float>, point: Bool) -> [Double] {
            let q = place.rotation.inverse.act(point ? v - place.position : v) / place.scale
            var x = [Double(q.x), Double(q.y), Double(q.z)] + [Double](repeating: 0, count: n - 3)
            for (i, j, angle) in solid.sliceTurns where i < n && j < n { let (a, b) = (x[i], x[j]), (c, s) = (cos(Double(angle)), sin(Double(angle))); x[i] = c * a - s * b; x[j] = s * a + c * b }
            if point { for (k, o) in solid.sliceOffset.enumerated() where 3 + k < n { x[3 + k] += Double(o) } }
            return x
        }
        let forward = simd_normalize(camera.target - camera.eye), right = simd_normalize(simd_cross(forward, SIMD3(0, 1, 0))), up = simd_cross(right, forward)
        let pixel = 2 * tan(camera.fieldOfView / 2) / Float(size.1), o = own(camera.eye, point: true)
        var hits = 0, wrong = 0
        for y in stride(from: 0, to: size.1, by: 2) { for x in stride(from: 0, to: size.0, by: 2) {
            let d = own(simd_normalize(forward + (Float(x) + 0.5 - Float(size.0) / 2) * pixel * right - (Float(y) + 0.5 - Float(size.1) / 2) * pixel * up), point: false)
            var enter = 0.0, leave = Double.infinity
            for f in solid.normals {
                let gap = 1 - zip(f, o).reduce(0) { $0 + $1.0 * $1.1 }, slope = zip(f, d).reduce(0) { $0 + $1.0 * $1.1 }
                if slope > 0 { leave = min(leave, gap / slope) } else if slope < 0 { enter = max(enter, gap / slope) } else if gap < 0 { leave = -1 }
            }
            let mine = drawn[y * size.0 + x], hit = enter <= leave
            if hit { hits += 1 }
            if hit != (mine.owner != Record.nothing) || (hit && abs(Double(mine.t) - enter) > 2e-4 * enter) { wrong += 1 }
        } }
        #expect(hits > 500)
        #expect(wrong <= hits / 300, "\(kind): \(wrong) of \(hits)")
        let marched = try draw(scene, .init(strategy: .marched, sharesRays: false))
        #expect(zip(drawn, marched).filter { $0.owner != $1.owner }.count < drawn.count / 50)
    }

    @Test("Solving and marching draw the same thing in 3D, 4D and 5D", arguments: 3...5, RepeatShape.allCases)
    func dimensions(n: Int, kind: RepeatShape) throws {
        let shape = CubeRepeat(shape: kind, dimension: n, levels: 3, sliceTurns: [(0, 3, 0.5), (2, 4, 0.4)], sliceOffset: [0.1, 0.1])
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
