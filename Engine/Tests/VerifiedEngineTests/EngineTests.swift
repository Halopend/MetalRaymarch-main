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
        let solid = Solid(kind, sliceTurns: [(0, 3, 0.6), (1, 3, 0.3)], sliceOffset: [0.15])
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

    /// Every chamber of a group: the walls, carried there by a motion found by reflecting outwards.
    func chambers(_ g: MirrorGroup) -> [[[Double]]] {
        let w = g.walls, n = g.dimension, one = (0..<n).map { i in (0..<n).map { $0 == i ? 1.0 : 0.0 } }
        func key(_ m: [[Double]]) -> [Int] { m.flatMap { $0.map { Int(($0 * 1e4).rounded()) } } }
        var seen: Set<[Int]> = [key(one)], all = [one], next = 0
        while next < all.count { let m = all[next]; next += 1
            for v in w {   // m times the mirror of v
                let image = m.map { row in let k = dot(row, v); return zip(row, v).map { $0 - 2 * k * $1 } }
                if seen.insert(key(image)).inserted { all.append(image) }
            }
        }
        return all   // each carries the first chamber to its own
    }

    @Test("Turned, mixed polytope repeats match every chamber listed", arguments: [
        (MirrorGroup.icosahedron, 1, Float(0.3), Float(0)), (.icosahedron, 0, 0, 0), (.tetrahedron, 2, 0.9, 0), (.cube, 1, 0.2, 0), (.cube, 0, 0.6, 0.5), (.icosahedron, 2, 0, -0.7)])
    func everyChamber(group: MirrorGroup, corner: Int, turn: Float, tilt: Float) throws {
        let faces = group.corners.count - 1
        let shape = PolytopeRepeat(shape: .solid(corner: faces), levels: [.init(group: group, corner: corner, distance: 1.15, ratio: 0.45, turn: turn, tilt: tilt, shape: .solid(corner: 0))])
        let drawn = try draw(Scene(nodes: [Node(.polytopeRepeat(shape))]), .init(isExact: true)), all = chambers(group)
        #expect(all.count == [MirrorGroup.tetrahedron: 24, .cube: 48, .icosahedron: 120][group]!)
        // The child is a solid of the same group: a plane for each of its chambers. The parent likewise.
        func planes(_ k: Int) -> [([Double], Double)] {
            let p = shape.plane(ofFrame: k); var seen: Set<[Int]> = []
            return all.compactMap { m in let n = m.map { dot($0, p.normal) }; return seen.insert(n.map { Int(($0 * 1e4).rounded()) }).inserted ? (n, p.height) : nil }
        }
        let parent = planes(0), child = planes(1), back = shape.turnBack(0), site = group.corners[corner].map { $0 * 1.15 }, ratio = 0.45
        func clip(_ faces: [([Double], Double)], _ o: [Double], _ d: [Double], _ lo: inout Double, _ hi: inout Double) {
            for (n, h) in faces { let gap = h - dot(o, n), slope = dot(d, n); if slope > 1e-14 { hi = min(hi, gap / slope) } else if slope < -1e-14 { lo = max(lo, gap / slope) } else if gap < 0 { hi = -.infinity } }
        }
        let forward = simd_normalize(SIMD3<Double>(camera.target - camera.eye)), right = simd_normalize(simd_cross(forward, SIMD3(0, 1, 0))), up = simd_cross(right, forward)
        let eye = [Double(camera.eye.x), Double(camera.eye.y), Double(camera.eye.z)], pixel = 2 * tan(Double(camera.fieldOfView) / 2) / Double(size.1)
        let every = all.count < 48 ? 4 : 8   // the tetrahedron is small and quick to check
        var hits = 0, wrong = 0
        for y in stride(from: 2, to: size.1, by: every) { for x in stride(from: 1, to: size.0, by: every) {
            let v = simd_normalize(forward + (Double(x) + 0.5 - Double(size.0) / 2) * pixel * right - (Double(y) + 0.5 - Double(size.1) / 2) * pixel * up), d = [v.x, v.y, v.z]
            var t = Double.infinity, lo = 0.0, hi = Double.infinity
            clip(parent, eye, d, &lo, &hi); if lo <= hi { t = lo }
            for m in all {   // bring the ray into this chamber's own frame: m transposed
                let o = (0..<3).map { j in (0..<3).reduce(0) { $0 + m[$1][j] * eye[$1] } }, e = (0..<3).map { j in (0..<3).reduce(0) { $0 + m[$1][j] * d[$1] } }
                var lo = 0.0, hi = Double.infinity
                clip(group.walls.map { ($0.map { -$0 }, 0) }, o, e, &lo, &hi)
                let q = back.map { dot($0, zip(o, site).map { $0 - $1 }) }, f = back.map { dot($0, e) }
                clip(child.map { ($0.0, $0.1 * ratio) }, q, f, &lo, &hi)
                if lo <= hi { t = min(t, lo) }
            }
            let mine = drawn[y * size.0 + x]
            if t.isFinite { hits += 1 }
            if t.isFinite != (mine.owner != Record.nothing) || (t.isFinite && abs(Double(mine.t) - t) > 3e-4 * t) { wrong += 1 }
        } }
        #expect(hits > 40)
        #expect(wrong <= 1 + hits / 200, "\(wrong) of \(hits)")
    }

    /// Marching cannot judge shapes this full of edges: its hit threshold adds a pixel to every outline.
    /// So walk along each ray in small steps, in double precision, and ask whether the point is inside.
    @Test("Three mixed, turned levels: nothing solid before a hit, and solid just after it", arguments: [3, 4], [true, false])
    func mixedLevels(n: Int, balls: Bool) throws {
        let g = n == 3 ? [MirrorGroup.icosahedron, .cube, .tetrahedron] : [.cell24, .tesseract, .demitesseract]
        let levels = (0..<3).map { PolytopeRepeat.Level(group: g[$0], corner: $0, distance: 1.2, ratio: 0.4, turn: 0.35 * Float($0 + 1), shape: balls ? .ball : .solid(corner: ($0 + 1) % n)) }
        let shape = PolytopeRepeat(shape: balls ? .ball : .solid(corner: 0), levels: levels, sliceTurns: [(0, 3, 0.5)], sliceOffset: [0.1])
        let scene = Scene(nodes: [Node(.polytopeRepeat(shape))]), solved = try draw(scene, .init(isExact: true))
        let walls = (0...3).map { shape.group(ofFrame: $0).walls }, planes = (0...3).map { shape.plane(ofFrame: $0) }
        let sites = levels.map { l in l.group.corners[l.corner].map { $0 * Double(l.distance) } }, back = (0..<3).map { shape.turnBack($0) }
        /// Below zero inside.
        func depth(_ v: SIMD3<Double>) -> Double {
            var q = [v.x, v.y, v.z], s = 1.0, best = Double.infinity
            if n == 4 { q = [cos(0.5) * v.x, v.y, v.z, sin(0.5) * v.x + 0.1] }
            for k in 0...3 {
                var moved = true
                while moved { moved = false; for w in walls[k] { let a = dot(q, w); if a < -1e-13 { for i in 0..<n { q[i] -= 2 * a * w[i] }; moved = true } } }
                best = min(best, planes[k].height > 0 ? dot(q, planes[k].normal) - planes[k].height * s : dot(q, q).squareRoot() - s)
                if k == 3 { break }
                let x = (0..<n).map { q[$0] - s * sites[k][$0] }
                q = back[k].map { dot($0, x) }; s *= Double(levels[k].ratio)
            }
            return best
        }
        let forward = simd_normalize(SIMD3<Double>(camera.target - camera.eye)), right = simd_normalize(simd_cross(forward, SIMD3(0, 1, 0))), up = simd_cross(right, forward)
        let eye = SIMD3<Double>(camera.eye), pixel = 2 * tan(Double(camera.fieldOfView) / 2) / Double(size.1)
        var hits = 0, early = 0, hollow = 0
        for y in stride(from: 40, to: 140, by: 7) { for x in stride(from: 110, to: 210, by: 7) {
            let d = simd_normalize(forward + (Double(x) + 0.5 - Double(size.0) / 2) * pixel * right - (Double(y) + 0.5 - Double(size.1) / 2) * pixel * up)
            let mine = solved[y * size.0 + x], hit = mine.owner != Record.nothing, stop = hit ? Double(mine.t) - 1e-3 : 8
            // `depth` never changes faster than distance, so half its size cannot step over anything of note.
            var t = 2.0
            while t < stop { let e = depth(eye + t * d); if e < -5e-4 { early += 1; break }; t += max(0.5 * e, 1e-3) }
            if hit { hits += 1; if depth(eye + (Double(mine.t) + 1e-4) * d) > 1e-4 { hollow += 1 } }
        } }
        #expect(hits > 60)
        #expect(early == 0 && hollow == 0, "\(early) early, \(hollow) hollow, of \(hits)")
        // Marching may add to an outline. It may not miss what the solver finds.
        let marched = try draw(scene, .init(strategy: .marched, sharesRays: false, sharesShadows: false))
        #expect(zip(solved, marched).filter { $0.owner == 0 && $1.owner != 0 }.count < 5)
    }

    @Test("Copies touch what they sit on: balls, cubes face to face and corner to corner, and a tilt keeps lengths")
    func touching() {
        func distance(_ corner: Int, _ shape: PolytopeRepeat.Shape, tilt: Float = 0) -> Float { PolytopeRepeat(shape: shape, levels: [.init(group: .cube, corner: corner, ratio: 0.5, tilt: tilt, shape: shape)]).touching(0) }
        let face = Float(1 / 3.0.squareRoot())
        #expect(abs(distance(2, .ball, tilt: 0.4) - 1.5) < 1e-6)
        #expect(abs(distance(2, .solid(corner: 2)) - 1.5 * face) < 1e-6)
        #expect(abs(distance(0, .solid(corner: 2)) - 1.5) < 1e-6)
        // Half a right angle brings an edge of the copy to the face.
        #expect(abs(distance(2, .solid(corner: 2), tilt: .pi / 4) - face * (1 + 0.5 * Float(2).squareRoot())) < 1e-6)
        for g in MirrorGroup.allCases { for c in 0..<g.dimension {
            let m = PolytopeRepeat(levels: [.init(group: g, corner: c, turn: 0.7, tilt: 0.4)]).turnBack(0)
            for i in m.indices { for j in m.indices { #expect(abs(dot(m[i], m[j]) - (i == j ? 1 : 0)) < 1e-9) } }
        } }
    }

    @Test("Copies and faces of every polytope")
    func counts() {
        #expect(Set((0..<3).map(MirrorGroup.tetrahedron.count)) == [4, 6]); #expect(Set((0..<3).map(MirrorGroup.cube.count)) == [6, 8, 12]); #expect(Set((0..<3).map(MirrorGroup.icosahedron.count)) == [12, 20, 30])
        #expect(Set((0..<4).map(MirrorGroup.tesseract.count)) == [8, 16, 24, 32]); #expect(Set((0..<4).map(MirrorGroup.cell24.count)) == [24, 96]); #expect(Set((0..<4).map(MirrorGroup.cell120.count)) == [120, 600, 720, 1200])
    }

    @Test("Every polytope folds by its short way: one point of each chamber lands where folding by the walls brings it", arguments: MirrorGroup.allCases)
    func shortFolds(group: MirrorGroup) throws {
        let n = group.dimension, corners = group.corners
        // Off centre, so that no mirror goes through it, and carried to every chamber.
        let inside = (0..<n).map { i in corners.enumerated().reduce(0) { $0 + $1.element[i] * [1.0, 1.3, 0.8, 1.1][$1.offset] } }, all = chambers(group)
        #expect(all.count == [.tetrahedron: 24, .cube: 48, .icosahedron: 120, .tesseract: 384, .demitesseract: 192, .cell24: 1152, .cell120: 14400][group]!)
        let points = all.flatMap { m in m.map { Float(dot($0, inside)) } }
        let library = try renderer.device.makeLibrary(source: [ShaderLibrary.common, ShaderLibrary.cubeRepeat, ShaderLibrary.polytopeRepeat].joined(separator: "\n") + """

        kernel void folded(device float* v [[buffer(0)]], uint id [[thread_position_in_grid]]) {
            Vec<\(n)> q; for (int i = 0; i < \(n); ++i) q.v[i] = v[id * \(n) + i];
            foldPoint(q, \(group.number)); for (int i = 0; i < \(n); ++i) v[id * \(n) + i] = q.v[i];
        }
        """, options: nil)
        let pipeline = try renderer.device.makeComputePipelineState(function: library.makeFunction(name: "folded")!), buffer = renderer.device.makeBuffer(bytes: points, length: points.count * 4, options: .storageModeShared)!
        let command = renderer.device.makeCommandQueue()!.makeCommandBuffer()!, encoder = command.makeComputeCommandEncoder()!
        encoder.setComputePipelineState(pipeline); encoder.setBuffer(buffer, offset: 0, index: 0)
        encoder.dispatchThreads(MTLSize(width: all.count, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 32, height: 1, depth: 1)); encoder.endEncoding(); command.commit(); command.waitUntilCompleted()
        let folded = buffer.contents().bindMemory(to: Float.self, capacity: points.count)
        #expect(all.indices.allSatisfy { k in (0..<n).allSatisfy { abs(Double(folded[k * n + $0]) - inside[$0]) < 1e-5 } })
    }

    @Test("Repeats are marched unless exact edges are asked for, and the two agree", arguments: MirrorGroup.allCases, [0, 0.5] as [Float])
    func marchedRepeats(group: MirrorGroup, turn: Float) throws {
        let n = group.dimension, scene = Scene(nodes: [Node(.polytopeRepeat(PolytopeRepeat(shape: .solid(corner: 0), levels: (0..<2).map { .init(group: group, corner: $0, distance: 1.2, ratio: 0.4, turn: turn, shape: .solid(corner: n - 1)) }, sliceTurns: [(0, 3, 0.5)], sliceOffset: [0.1])))])
        let exact = try draw(scene, .init(isExact: true)), marched = try draw(scene, .init(hitSize: 0.05)), hits = exact.count { $0.owner == 0 }
        #expect(!SceneCompiler.compile(scene, isExact: true).hasMarchedNodes && SceneCompiler.compile(scene).hasMarchedNodes)
        let missed = zip(exact, marched).count { $0.owner == 0 && $1.owner != 0 }, late = zip(exact, marched).count { $0.owner == 0 && $1.owner == 0 && $1.t > 1.0005 * $0.t }
        let early = zip(exact, marched).count { $1.owner == 0 && ($0.owner != 0 || $1.t < 0.998 * $0.t) }
        // Marching stops within a twentieth of a pixel, so it may be early at an outline. It may not miss or go past.
        #expect(hits > 2500 && missed == 0 && late == 0 && Double(early) < 0.06 * Double(hits), "\(missed) missed, \(late) late, \(early) early, of \(hits)")
    }

    @Test("Turning further, resizing and reshaping a level of mixed polytopes does not compile. Another polytope does, unless drawn exactly, and so does a first turn")
    func polytopeValues() throws {
        // Which levels turn at all is compiled in: undoing a turn that is none is work for every step.
        var levels = [PolytopeRepeat.Level(group: .cube, corner: 0, turn: 0.2), .init(group: .icosahedron, corner: 1)]
        _ = try draw(Scene(nodes: [Node(.polytopeRepeat(PolytopeRepeat(levels: levels)))])); #expect(renderer.geometryCompiles == 1)
        levels[0].turn = 1; levels[1].ratio = 0.3; levels[1].shape = .solid(corner: 2)
        let exact = Renderer.Options(isExact: true)
        levels[0].group = .cube; _ = try draw(Scene(nodes: [Node(.polytopeRepeat(PolytopeRepeat(shape: .solid(corner: 1), levels: levels)))])); #expect(renderer.geometryCompiles == 1)
        levels[0].group = .tetrahedron; _ = try draw(Scene(nodes: [Node(.polytopeRepeat(PolytopeRepeat(levels: levels)))])); #expect(renderer.geometryCompiles == 2)
        _ = try draw(Scene(nodes: [Node(.polytopeRepeat(PolytopeRepeat(levels: levels)))]), exact); #expect(renderer.geometryCompiles == 3)
        levels[0].group = .cube; _ = try draw(Scene(nodes: [Node(.polytopeRepeat(PolytopeRepeat(levels: levels)))]), exact); #expect(renderer.geometryCompiles == 3)
        levels[1].tilt = 0.3; _ = try draw(Scene(nodes: [Node(.polytopeRepeat(PolytopeRepeat(levels: levels)))])); #expect(renderer.geometryCompiles == 4)
        levels[1].tilt = 0.5; levels[1].turn = -1; _ = try draw(Scene(nodes: [Node(.polytopeRepeat(PolytopeRepeat(levels: levels)))])); #expect(renderer.geometryCompiles == 4)
    }

    static let repository = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    /// Every distance formula in the repository, by file name.
    static let formulas: [String: FormulaFile] = {
        func files(_ folder: String) -> [URL] { try! FileManager.default.contentsOfDirectory(at: repository.appending(path: folder), includingPropertiesForKeys: nil).filter { $0.pathExtension == "threshfx" } }
        func name(_ url: URL) -> String { url.deletingPathExtension().lastPathComponent }
        let kleinian = try! FormulaFile(contentsOf: repository.appending(path: "Engine/Formulas/Kleinian.threshfx"))
        return Dictionary(uniqueKeysWithValues: (files("Engine/Formulas") + files("Threshold/Examples/Formulas/DE")).map { (name($0), try! FormulaFile(contentsOf: $0, helpers: [kleinian])) })
    }()
    /// The rays of `camera`, in double precision.
    func ray(_ x: Int, _ y: Int) -> SIMD3<Double> {
        let forward = simd_normalize(SIMD3<Double>(camera.target - camera.eye)), right = simd_normalize(simd_cross(forward, SIMD3(0, 1, 0))), up = simd_cross(right, forward)
        let pixel = 2 * tan(Double(camera.fieldOfView) / 2) / Double(size.1), px = (Double(x) + 0.5 - Double(size.0) / 2) * pixel, py = (Double(y) + 0.5 - Double(size.1) / 2) * pixel
        return simd_normalize(forward + px * right - py * up)
    }

    /// Marching may stop up to half a pixel short of a surface, and must never pass one.
    func agrees(_ mine: Record, _ truth: Double, slack: Double = 1, _ distance: (Double) -> Double) -> Bool {
        guard mine.owner != Record.nothing else { return truth == .infinity }
        let t = Double(mine.t), half = tan(Double(camera.fieldOfView) / 2) / Double(size.1)
        return t < truth + 1e-4 * t && distance(t) < slack * half * t + 1e-4
    }

    @Test("A formula file draws the sphere and ring it describes, with its own values")
    func sphereAndRing() throws {
        let file = try FormulaFile(contentsOf: Self.repository.appending(path: "ThresholdTests/Fixtures/test-distance-estimator.threshfx"))
        #expect(file.parameters.map(\.name) == ["Sphere Radius", "Ring Radius", "Ring Thickness", "Tilt"] && file.parameters[3].initial == 0.3)
        for (radius, ring, thick, tilt) in [(0.45, 0.85, 0.11, 0.3), (0.6, 1.2, 0.2, -0.7)] {
            let drawn = try draw(Scene(nodes: [Node(.formula(file.formula([0: Float(radius), 1: Float(ring), 2: Float(thick), 3: Float(tilt)])))]))
            func distance(_ q: SIMD3<Double>) -> Double {
                let p = SIMD3(q.x, cos(tilt) * q.y - sin(tilt) * q.z, sin(tilt) * q.y + cos(tilt) * q.z)
                return min(simd_length(p) - radius, simd_length(SIMD2(simd_length(SIMD2(p.x, p.z)) - ring, p.y)) - thick)
            }
            let eye = SIMD3<Double>(camera.eye); var hits = 0, wrong = 0
            for y in 0..<size.1 { for x in 0..<size.0 {
                let d = ray(x, y); var t = 0.0, e = 1.0
                while t < 12, e > 1e-9 { e = distance(eye + t * d); t += e }
                if t < 12 { hits += 1 }
                if !agrees(drawn[y * size.0 + x], t < 12 ? t : .infinity, { distance(eye + $0 * d) }) { wrong += 1 }
            } }
            #expect(hits > 1000); #expect(wrong == 0, "\(wrong) of \(hits)")
        }
    }

    /// The app's sponge ends in balls: one inside every small cube that is left.
    @Test("The Menger file matches the sponge listed ball by ball", arguments: 1...2)
    func sponge(levels: Int) throws {
        let drawn = try draw(Scene(nodes: [Node(.formula(Self.formulas["Menger Sponge"]!.formula(iterations: levels)))]))
        var centres = [SIMD3<Double>.zero], half = 1.0
        for _ in 0..<levels {
            half /= 3
            centres = centres.flatMap { c in (0..<27).compactMap { i -> SIMD3<Double>? in
                let k = SIMD3(Double(i % 3 - 1), Double(i / 3 % 3 - 1), Double(i / 9 - 1)); return abs(k.x) + abs(k.y) + abs(k.z) < 2 ? nil : c + 2 * half * k
            } }
        }
        #expect(centres.count == [20, 400][levels - 1])
        let eye = SIMD3<Double>(camera.eye); var hits = 0, wrong = 0
        for y in stride(from: 0, to: size.1, by: 2) { for x in stride(from: 0, to: size.0, by: 2) {
            let d = ray(x, y); var t = Double.infinity
            for c in centres { let b = simd_dot(c - eye, d), h = half * half - simd_length_squared(c - eye - b * d); if h >= 0 { t = min(t, b - sqrt(h)) } }
            if t.isFinite { hits += 1 }
            // Its distance is a little short, 13/9 at two levels, so it stops that much earlier.
            if !agrees(drawn[y * size.0 + x], t, slack: 1.5, { s in centres.reduce(.infinity) { min($0, simd_length(eye + s * d - $1) - half) } }) { wrong += 1 }
        } }
        #expect(hits > 700); #expect(wrong == 0, "\(wrong) of \(hits)")
    }

    @Test("Every formula file loads, draws inside its container, and shares rays without changing the picture", arguments: formulas.keys.sorted())
    func everyFormula(name: String) throws {
        let file = Self.formulas[name]!, scene = Scene(nodes: [Node(.formula(file.formula(container: 1.5)))])
        #expect(!file.parameters.isEmpty && file.parameters.allSatisfy { $0.range.contains($0.initial) })
        let alone = try draw(scene, .init(sharesRays: false, sharesShadows: false)), shared = try draw(scene)
        let hits = alone.filter { $0.owner == 0 }.count
        #expect(hits > 500, "\(hits)")
        for (i, r) in shared.enumerated() where r.owner == 0 {
            #expect(r.t.isFinite); if simd_length(SIMD3<Double>(camera.eye) + Double(r.t) * ray(i % size.0, i / size.0)) > 1.52 { Issue.record("a hit outside the container"); break }
        }
        // Where a distance jumps, the depth found depends on where the steps happen to land, shared or not.
        let apart = zip(alone, shared).filter { $0.owner != $1.owner || (file.sharesRays && $0.owner != Record.nothing && abs($0.t - $1.t) > 0.01 * $0.t) }.count
        #expect(file.sharesRays == (name != "Clowning Around"))
        #expect(Double(apart) < 0.02 * Double(hits), "\(apart) of \(hits)")
    }

    @Test("Formulas live side by side, and only a new file compiles")
    func formulasTogether() throws {
        let files = Self.formulas.sorted { $0.key < $1.key }.map(\.value)
        var scene = Scene(nodes: (files + files.prefix(2)).enumerated().map { i, f in Node(.formula(f.formula(container: 1)), placement: Placement(position: SIMD3(Float(i % 4) - 1.5, Float(i / 4) - 1, 0), scale: 0.4)) })
        let drawn = try draw(scene); #expect(renderer.geometryCompiles == 1)
        for i in scene.nodes.indices { #expect(drawn.contains { $0.owner == UInt32(i) }, "\(i)") }
        for (i, f) in files.enumerated() { scene.nodes[i].content = .formula(f.formula([0: 0.5], iterations: 3, turn: simd_quatf(angle: 0.3, axis: SIMD3(1, 0, 0)), container: 0.7, step: 0.8)) }
        _ = try draw(scene); #expect(renderer.geometryCompiles == 1)
    }

    @Test("Files that are not a distance formula are refused, with the reason")
    func refusals() throws {
        func load(_ source: String, _ more: String = "") throws { _ = try FormulaFile(data: Data(#"{"threshfx":2,"effect":{"kind":"fractal","id":"x","name":"X","entry":"DE_X"\#(more),"source":\#(String(decoding: try JSONEncoder().encode(source), as: UTF8.self))}}"#.utf8)) }
        let good = "FORCE_INLINE float DE_X_Dist(float3 p, FormulaParams fp, float3x3 rot, int n) { return length(p) - 1; }"
        try load(good); try load("// a kernel of truth\n" + good)
        #expect(throws: FormulaFile.Problem.self) { try load("#include \"/etc/passwd\"\n" + good) }
        #expect(throws: FormulaFile.Problem.self) { try load(good + "kernel void k() {}") }
        #expect(throws: FormulaFile.Problem.self) { try load("float DE_Y_Dist(float3 p) { return 0; }") }
        #expect(throws: FormulaFile.Problem.self) { try load(good, #","abi":2"#) }
        #expect(throws: FormulaFile.Problem.self) { try load(good, #","dependencies":["kleinian"]"#) }
        #expect(throws: FormulaFile.Problem.self) { try FormulaFile(contentsOf: Self.repository.appending(path: "Threshold/Examples/Formulas/Surface/Simple Surface.threshfx")) }
        #expect(throws: FormulaFile.Problem.self) { try FormulaFile(data: Data("hello".utf8)) }
    }

    @Test("A formula that does not compile says so, once, and the next scene still draws")
    func broken() throws {
        let bad = try FormulaFile(data: Data(#"{"threshfx":2,"effect":{"kind":"fractal","id":"x","name":"X","entry":"DE_X","source":"float DE_X_Dist(float3 p, FormulaParams fp, float3x3 rot, int n) { return nonsense; }"}}"#.utf8))
        for _ in 0..<2 { #expect(throws: (any Error).self) { try draw(Scene(nodes: [Node(.formula(bad.formula()))])) } }
        #expect(try draw(Scene(nodes: [Node(.cubeRepeat(CubeRepeat(levels: 1)))])).contains { $0.owner == 0 })
    }

    @Test("Room cleared around the viewer is empty, and the rest is as it was", arguments: [0, 1] as [Float])
    func clearing(squareness: Float) throws {
        let file = Self.formulas["Menger Sponge"]!, eye = SIMD3<Double>(camera.eye)
        var scene = Scene(nodes: [Node(.formula(file.formula(iterations: 3)), placement: Placement(scale: 1.5))])
        let whole = try draw(scene)
        scene.clearing = Clearing(radius: 4.4, squareness: squareness, fade: 0)
        let cut = try draw(scene); var emptied = 0, kept = 0, moved = 0, insideFace = 0
        for i in cut.indices where cut[i].owner == 0 || whole[i].owner == 0 {
            let d = ray(i % size.0, i / size.0), far = { (r: Record) -> Double in let v = Double(r.t) * d; return squareness == 0 ? simd_length(v) : simd_reduce_max(simd_abs(v)) }
            if cut[i].owner == 0 { #expect(far(cut[i]) > 4.4 - 0.02) }          // nothing left inside
            if whole[i].owner == 0, far(whole[i]) < 4.38 { emptied += 1 }
            // Beyond it nothing moves, but for rays that graze an edge: they may stop there or slip past.
            if whole[i].owner == 0, far(whole[i]) > 4.42 {
                kept += 1
                if cut[i].owner != 0 || abs(cut[i].t - whole[i].t) > 0.01 * whole[i].t {
                    moved += 1
                    let x = i % size.0, y = i / size.0, around = [(x - 1, y), (x + 1, y), (x, y - 1), (x, y + 1)].filter { (0..<size.0).contains($0.0) && (0..<size.1).contains($0.1) }.map { whole[$0.1 * size.0 + $0.0] }
                    if !around.contains(where: { $0.owner != 0 || abs($0.t - whole[i].t) > 0.01 * whole[i].t }) { insideFace += 1 }
                }
            }
        }
        #expect(insideFace == 0 && Double(moved) < 0.01 * Double(kept), "\(moved), \(insideFace) away from an edge, of \(kept)")
        #expect(emptied > 500 && kept > 500, "\(emptied) \(kept)"); #expect(eye != .zero)
        // The light's map leaves the clearing out, so walking about keeps it, and shadows are the same.
        let maps = renderer.lightMaps, alone = try draw(scene, .init(sharesShadows: false)), shared = try draw(scene)
        let apart = zip(alone, shared).filter { ($0.light > 0) != ($1.light > 0) }.count
        #expect(Double(apart) < 0.002 * Double(alone.count), "\(apart)")
        _ = try draw(scene); let settled = renderer.lightMaps
        try renderer.render(scene, camera: Camera(eye: SIMD3(2, 2, 4)), width: 64, height: 36); #expect(renderer.lightMaps == settled && settled > 0 && maps >= 0)
        scene.clearing!.radius = 1; let compiles = renderer.geometryCompiles; _ = try draw(scene); #expect(renderer.geometryCompiles == compiles)
    }

    /// The numbers are what the app's own code packs for the same files.
    @Test("Scenes open where the app opens them, and say what is not drawn")
    func scenes() throws {
        func open(_ name: String) throws -> SceneFile { try SceneFile(data: Data(contentsOf: Self.repository.appending(path: "Threshold/Examples/Scenes/\(name).thresh")), formulas: SceneFile.formulas(Self.formulas.values.filter { $0.name != "Menger Sponge" })) }
        let palace = try open("Crystal Palace"), node = palace.scene.nodes[0], turn = simd_float3x3(node.placement.rotation) * node.placement.scale
        #expect(simd_distance(turn.columns.2, -SIMD3(1.6304601, -0.04794254, -0.16536044)) < 1e-4 && simd_distance(turn.columns.0, SIMD3(-0.1080629, 0.9409125, -1.3383008)) < 1e-4)
        let p = try #require(palace.scene.palette); #expect(p.mapping == .iterations && p.stops.count == 5 && abs(p.repeats - 0.4702508) < 1e-6 && p.passes == 8 && p.unit == node.placement.scale && p.fogAmount > 0)
        #expect(node.placement.position == SIMD3(0.10291105, -4.620385, 2.089306) && palace.missing.isEmpty)
        #expect(abs(palace.camera.far / node.placement.scale - 24) < 1e-3)
        let c = try #require(palace.scene.clearing), size = node.placement.scale
        #expect(abs(c.radius / size - 1.0061697) < 1e-5 && abs(c.fade / size - 0.060993265) < 1e-5 && c.strength == 0.097609855 && c.squareness == 0.5)
        #expect(abs(try open("Ladybug two").camera.far / 0.8150382 - 29.447723) < 0.01)
        #expect(try open("Noise_Series_E16ED7E1").missing.isEmpty && open("Noise_Series_E16ED7E1").moves)
        #expect(try open("Pseudo_Knightyan_F2F53E77").missing.isEmpty)
        #expect(throws: SceneFile.Problem.self) { try open("Menger_Sponge_74E75FBE") }
        #expect(throws: SceneFile.Problem.self) { try SceneFile(data: Data([0x1f, 0x8b, 1, 2]), formulas: [:]) }
        #expect(throws: SceneFile.Problem.self) { try SceneFile(data: Data([0x1f, 0x8b, 8, 4] + [UInt8](repeating: 0xff, count: 40)), formulas: [:]) }
    }

    /// Every transform worked out again on the CPU, in double precision, from what it is meant to do.
    func moved(_ p0: SIMD3<Double>, _ maps: [Transform]) -> SIMD3<Double> {
        func d(_ v: SIMD3<Float>) -> SIMD3<Double> { SIMD3<Double>(v) }
        func each(_ p: SIMD3<Double>, _ f: (Double, Int) -> Double) -> SIMD3<Double> { SIMD3(f(p.x, 0), f(p.y, 1), f(p.z, 2)) }
        func about(_ p: SIMD3<Double>, _ axis: SIMD3<Double>, _ angle: Double) -> SIMD3<Double> { simd_quatd(angle: angle, axis: simd_normalize(axis)).act(p) }
        var p = p0
        for t in maps {
            let amount = min(max(Double(t.amount), 0), 1); var q = p
            switch t.map {
            case .inversion(let c, let r): let v = p - d(c); q = d(c) + v * min(max(Double(r * r) / simd_length_squared(v), 0.05), 20)
            case .sphereFold(let i, let o): let r = simd_length(p); q = r < Double(o) ? p * pow(Double(o) / max(r, Double(i)), 2) : p
            case .boxFold(let l, let repeats):
                q = each(p) { x, k in
                    var x = x; let l = Double(l[k])
                    repeat { if x > l { x = 2 * l - x } else if x < -l { x = -2 * l - x } } while repeats && abs(x) > l
                    return x
                }
            case .mengerFold: let a = [abs(p.x), abs(p.y), abs(p.z)].sorted(by: >); q = SIMD3(a[0], a[1], a[2])
            case .offsetFold(let c): q = simd_abs(p + d(c))
            case .kaleidoscope(let n, let turn, let axis):
                // Upright, then mirrored in the wedge's two edges until it is in it.
                let up = simd_quatd(from: simd_normalize(d(axis)), to: SIMD3(0, 1, 0)), wedge = Double.pi / Double(n); q = up.act(p)
                var a = atan2(q.z, q.x) - Double(turn); let r = hypot(q.x, q.z); a = abs(atan2(sin(a), cos(a)))
                while abs(a) > wedge + 1e-12 { a = a > 0 ? 2 * wedge - a : -2 * wedge - a }
                q = up.inverse.act(SIMD3(r * cos(a + Double(turn)), q.y, r * sin(a + Double(turn))))
            case .shells(let s): let r = simd_length(p), s = Double(s); q = p / r * abs(r - s * (r / s).rounded())
            case .scaleRepeat(let s, let phase), .spiralRepeat(let s, let phase, _, _):
                let s = Double(s); var k = pow(s, Double(phase)), n = Double(phase)
                while simd_length(p) < k { k /= s; n -= 1 }; while simd_length(p) >= k * s { k *= s; n += 1 }
                q = p / k; if case .spiralRepeat(_, _, let axis, let turn) = t.map { p = about(q, d(axis), n * Double(turn)); continue }
            case .mirrors(let a, let b, let turn), .honeycomb(let a, let b, _, _, let turn):
                q = about(p, SIMD3(0, 1, 0), -Double(turn))
                let wedge = Double.pi / Double(a), n1 = SIMD3<Double>(-cos(wedge), sin(wedge), 0), y: Double = -cos(Double.pi / Double(b)) / n1.y, n2 = SIMD3<Double>(0, y, (1 - y * y).squareRoot())
                let walls = [SIMD3<Double>(1, 0, 0), n1, n2]
                var ball: (SIMD3<Double>, Double)?
                if case .honeycomb(_, _, let c, let size, _) = t.map {
                    // Square to the ball of this size, and at the angle of `c` to the third wall.
                    let h: Double = cos(.pi / Double(c)) / n2.z; let r: Double = Double(size) / (h * h - 1).squareRoot(); ball = (SIMD3(0, 0, r * h), r)
                }
                for _ in 0..<2000 {
                    let before = q
                    for n in walls { let d = simd_dot(q, n); if d < 0 { q -= 2 * d * n } }
                    if let (c, r) = ball, simd_distance(q, c) < r { let v = q - c; q = c + v * (r * r / simd_length_squared(v)) }
                    if simd_distance(q, before) < 1e-13 { break }
                }
                q = about(q, SIMD3(0, 1, 0), Double(turn))
            case .tiling(let cell, let mirrored): q = each(p) { x, k in let c = Double(cell[k]); if c == 0 { return x }; let n = (x / c).rounded(), y = x - n * c; return mirrored && Int(n) % 2 != 0 ? -y : y }
            case .scale(let k): p *= Double(k); continue
            case .similarity(let k, let turn, let move): p = simd_quatd(ix: Double(turn.imag.x), iy: Double(turn.imag.y), iz: Double(turn.imag.z), r: Double(turn.real)).act(p) * Double(k) + d(move); continue
            case .planeFold(let n, let away): let n = simd_normalize(d(n)), behind = simd_dot(p, n) - Double(away); q = behind < 0 ? p - 2 * behind * n : p
            case .mandelboxStep(let l, let i, let o, let k):
                let b = moved(p, [Transform(.boxFold(limit: SIMD3(repeating: l), repeats: false)), Transform(.sphereFold(inner: i, outer: o))]); p = b * Double(k) + p0; continue
            }
            p += amount * (q - p)
        }
        return p
    }

    static let maps: [(String, [Transform])] = [
        ("inversion", [.init(.inversion(centre: SIMD3(0.4, 0.2, -0.1), radius: 1.3), amount: 0.7)]),
        ("sphere fold", [.init(.sphereFold(inner: 0.5, outer: 1.4))]), ("box fold", [.init(.boxFold(limit: SIMD3(0.7, 0.5, 0.9), repeats: false), amount: 0.8)]),
        ("mirror hall", [.init(.boxFold(limit: SIMD3(0.7, 0.5, 0.9), repeats: true))]), ("menger", [.init(.mengerFold)]), ("offset", [.init(.offsetFold(SIMD3(-0.4, 0.3, -0.2)), amount: 0.9)]),
        ("kaleidoscope", [.init(.kaleidoscope(segments: 5, rotation: 0.3, axis: SIMD3(0.3, 1, 0.2)))]), ("shells", [.init(.shells(spacing: 0.9), amount: 0.8)]),
        ("scale repeat", [.init(.scaleRepeat(ratio: 1.8, phase: 0.3), amount: 0.6)]),
        ("scale repeat from 0.6", [.init(.scale(1 / 0.6)), .init(.scaleRepeat(ratio: 1.8, phase: 0.3), amount: 0.6), .init(.scale(0.6))]), ("spiral", [.init(.spiralRepeat(ratio: 1.7, phase: 0.2, axis: SIMD3(0, 1, 1), turn: 0.7))]),
        ("icosahedron", [.init(.mirrors(p: 5, q: 3, turn: 0.4))]), ("prism", [.init(.mirrors(p: 2, q: 7, turn: 0))]), ("honeycomb", [.init(.honeycomb(p: 5, q: 3, r: 4, size: 3.2, turn: 0.5), amount: 0.7)]),
        ("tiling", [.init(.tiling(cell: SIMD3(1.1, 0, 1.4), mirrored: false))]), ("mirrored tiling", [.init(.tiling(cell: SIMD3(1.1, 0.9, 1.4), mirrored: true), amount: 0.8)]),
        ("mandelbox steps", [.init(.mandelboxStep(limit: 1, inner: 0.5, outer: 1, scale: 1.8)), .init(.mandelboxStep(limit: 1, inner: 0.5, outer: 1, scale: 1.8))]),
        ("plane fold", [.init(.planeFold(normal: SIMD3(1, 0.4, -0.3), distance: 0.2))]),
        ("fold and scale, three times", (0..<3).flatMap { _ in [Transform(.mengerFold), .init(.planeFold(normal: SIMD3(0, 0, 1), distance: 0.3)), .init(.similarity(scale: 1.5, rotation: simd_quatf(angle: 0.3, axis: SIMD3(0, 1, 0)), move: SIMD3(-0.7, -0.5, -0.4))), .init(.scale(0.9))] }),
        // Scales and moves that pass every fold with fixed axes, and a turn that passes only the planes.
        ("moves through folds", [.init(.similarity(scale: 1.3, rotation: simd_quatf(ix: 0, iy: 0, iz: 0, r: 1), move: SIMD3(0.3, -0.2, 0.1))), .init(.mengerFold, amount: 0.8), .init(.planeFold(normal: SIMD3(1, 0.4, -0.3), distance: 0.2), amount: 0.9),
                                 .init(.scale(0.8)), .init(.offsetFold(SIMD3(-0.4, 0.3, -0.2)), amount: 0.9), .init(.similarity(scale: 1.2, rotation: simd_quatf(ix: 0, iy: 0, iz: 0, r: 1), move: SIMD3(-0.2, 0.1, 0.3))), .init(.boxFold(limit: SIMD3(0.7, 0.5, 0.9), repeats: false), amount: 0.8),
                                 .init(.kaleidoscope(segments: 5, rotation: 0.3, axis: SIMD3(0.3, 1, 0.2))), .init(.scale(1.1)), .init(.tiling(cell: SIMD3(1.1, 0.9, 1.4), mirrored: true), amount: 0.8), .init(.mirrors(p: 4, q: 3, turn: 0.2)),
                                 .init(.similarity(scale: 0.9, rotation: simd_quatf(angle: 0.4, axis: SIMD3(0, 0, 1)), move: SIMD3(0.1, 0.2, -0.1))), .init(.planeFold(normal: SIMD3(0, 1, 1), distance: -0.1)), .init(.boxFold(limit: SIMD3(0.8, 0.8, 0.8), repeats: true)), .init(.scale(-1.1)), .init(.mengerFold)]),
        ("a chain", [.init(.sphereFold(inner: 0.6, outer: 1.5), amount: 0.7), .init(.mirrors(p: 4, q: 3, turn: 0.2)), .init(.scale(1.6)), .init(.tiling(cell: SIMD3(1.5, 1.5, 1.5), mirrored: false)), .init(.inversion(centre: SIMD3(0.2, 0, 0), radius: 0.8), amount: 0.6)]),
    ]
    /// Points a little way in front of every hit, and all along the ray before it, are outside the shape;
    /// the hit is on it. The shape is a ball off centre, seen through the transforms.
    @Test("Transformed shapes: nothing passed, nothing invented", arguments: maps.map(\.0))
    func transforms(name: String) throws { try check(name, Self.maps.first { $0.0 == name }!.1, solved: false) }

    /// Chains of mirrors and similarities, whole and in part.
    static let folds: [(String, [Transform])] = maps.filter { $0.1.allSatisfy(\.map.keepsRaysStraight) } + [
        ("half a menger", [.init(.mengerFold, amount: 0.5)]), ("part of a solid's mirrors", [.init(.mirrors(p: 3, q: 4, turn: 0.6), amount: 0.7)]),
        ("whole box and offset", [.init(.boxFold(limit: SIMD3(0.6, 0.5, 0.7), repeats: false)), .init(.offsetFold(SIMD3(-0.2, 0.1, -0.3)))]),
        ("part of a hall", [.init(.boxFold(limit: SIMD3(0.5, 0.6, 0.7), repeats: true), amount: 0.8)]), ("whole mirrored tiling", [.init(.tiling(cell: SIMD3(1.1, 0, 1.3), mirrored: true))]),
        ("part of a kaleidoscope", [.init(.kaleidoscope(segments: 6, rotation: -0.5, axis: SIMD3(0, 1, 0)), amount: 0.75)]), ("kaleidoscope on its side", [.init(.kaleidoscope(segments: 3, rotation: 0.8, axis: SIMD3(1, 0, 0)))]),
        ("many", [.init(.similarity(scale: 1.3, rotation: simd_quatf(angle: 0.5, axis: SIMD3(0, 0, 1)), move: SIMD3(0.2, 0.1, 0))), .init(.kaleidoscope(segments: 4, rotation: 0.2, axis: SIMD3(0, 1, 0.5))), .init(.boxFold(limit: SIMD3(0.8, 0.8, 0.8), repeats: false)), .init(.planeFold(normal: SIMD3(1, 1, 0), distance: -0.1), amount: 0.6)]),
    ]
    @Test("Shapes solved through folds: nothing passed, nothing invented", arguments: folds.map(\.0))
    func solvedThroughFolds(name: String) throws { try check(name, Self.folds.first { $0.0 == name }!.1, solved: true) }

    @Test("Solving through folds draws what careful marching draws, with levels, turns, faces and cleared room")
    func foldedRepeats() throws {
        let cubes = PolytopeRepeat(shape: .solid(corner: MirrorGroup.cube.corners.indices.first { MirrorGroup.cube.count(corner: $0) == 6 }!), levels: (0..<3).map { k in .init(group: .cube, corner: MirrorGroup.cube.corners.indices.first { MirrorGroup.cube.count(corner: $0) == 8 }!, distance: 1.1, ratio: 0.55, shape: k == 1 ? .none : .solid(corner: MirrorGroup.cube.corners.indices.first { MirrorGroup.cube.count(corner: $0) == 6 }!)) })
        let solids = PolytopeRepeat(shape: .solid(corner: 0), levels: [.init(group: .icosahedron, corner: 0, turn: 0.4, shape: .solid(corner: 2)), .init(group: .cube, corner: 2, turn: 0.3)])
        #expect(cubes.isCornerCubes && !solids.isCornerCubes)
        let chain = [Transform(.mengerFold), .init(.planeFold(normal: SIMD3(0, 0, 1), distance: 0.3)), .init(.similarity(scale: 1.6, rotation: simd_quatf(angle: 0.2, axis: SIMD3(0, 1, 0)), move: SIMD3(-1, -0.7, -0.6))), .init(.kaleidoscope(segments: 5, rotation: 0.1, axis: SIMD3(0, 0, 1)), amount: 0.9)]
        for content in [cubes, solids] { for clearing in [nil, Clearing(radius: 3.9, fade: 0.2, strength: 0.8)] {
            let scene = Scene(nodes: [Node(.polytopeRepeat(content), placement: Placement(position: SIMD3(0.1, 0, 0), scale: 0.9, rotation: simd_quatf(angle: 0.4, axis: SIMD3(1, 0, 0))), transforms: chain, reach: 3)], clearing: clearing)
            let truth = try draw(scene, .init(strategy: .marched, sharesRays: false, hitSize: 0.02, steps: 8000)), hits = truth.count { $0.owner == 0 }
            for options in [Renderer.Options(isExact: true, hitSize: 0.02, steps: 8000), .init(isExact: true, sharesRays: false, hitSize: 0.02, steps: 8000, isLocked: true)] {
                let mine = try draw(scene, options); var apart = 0, tilted = 0, level = 0, flat = 0
                for i in mine.indices where truth[i].owner == 0 || mine[i].owner == 0 {
                    let a = truth[i], b = mine[i]
                    if a.owner != b.owner || abs(a.t - b.t) > 0.005 * a.t { apart += 1; continue }
                    if a.level != b.level { level += 1 }
                    // The direction, against the plane through the neighbours' hits. (A march's own is blurred by edges.)
                    let x = i % size.0, y = i / size.0; guard x > 0, y > 0, x < size.0 - 1, y < size.1 - 1, [i - 1, i + 1, i - size.0, i + size.0].allSatisfy({ mine[$0].normal == b.normal }) else { continue }
                    func at(_ dx: Int, _ dy: Int) -> SIMD3<Double> { ray(x + dx, y + dy) * Double(mine[i + dx + dy * size.0].t) }
                    let n = simd_normalize(simd_cross(at(1, 0) - at(-1, 0), at(0, -1) - at(0, 1)))
                    if abs(simd_dot(at(1, 0) - at(0, 0), n)) + abs(simd_dot(at(0, 1) - at(0, 0), n)) < 1e-4 { flat += 1; if abs(simd_dot(n, SIMD3<Double>(unpacked(b.normal)))) < 0.999 { tilted += 1 } }
                }
                // What is left are edges, which a march meets a little early.
                #expect(hits > 5000 && Double(apart) < 0.02 * Double(hits) && flat > 100 && tilted == 0 && Double(level) < 0.01 * Double(hits), "\(apart) apart, \(tilted) tilted of \(flat), \(level) of another level, of \(hits)")
            }
        } }
    }
    func unpacked(_ u: UInt32) -> SIMD3<Float> {
        func part(_ v: UInt32) -> Float { max(Float(Int16(truncatingIfNeeded: v)) / 32767, -1) }
        let x = part(u), y = part(u >> 16), z = 1 - abs(x) - abs(y)
        return simd_normalize(z >= 0 ? SIMD3(x, y, z) : SIMD3((1 - abs(y)) * (x >= 0 ? 1 : -1), (1 - abs(x)) * (y >= 0 ? 1 : -1), z))
    }

    /// A turn too small to see sends the same shape through the general walk.
    @Test("The short walk for cubes on corners matches the general one", arguments: [MirrorGroup.cube, .tesseract], [0.45, 0.7] as [Float])
    func cornerCubes(group: MirrorGroup, ratio: Float) throws {
        let n = group.dimension, face = group.corners.indices.first { group.count(corner: $0) == 2 * n }!, corner = group.corners.indices.first { group.count(corner: $0) == 1 << n }!
        func shape(_ turn: Float) -> PolytopeRepeat {
            PolytopeRepeat(shape: .solid(corner: face), levels: (0..<4).map { .init(group: group, corner: corner, distance: 1 + ratio, ratio: ratio, turn: turn, shape: $0 == 1 ? .none : .solid(corner: face)) }, sliceTurns: [(0, 3, 0.5), (1, 3, 0.35)], sliceOffset: [0.12])
        }
        #expect(shape(0).isCornerCubes && !shape(1e-7).isCornerCubes)
        for strategy in [Strategy.solved, .marched] {
            let short = try draw(Scene(nodes: [Node(.polytopeRepeat(shape(0)))]), .init(strategy: strategy, isExact: true, hitSize: 0.05)), long = try draw(Scene(nodes: [Node(.polytopeRepeat(shape(1e-7)))]), .init(strategy: strategy, isExact: true, hitSize: 0.05))
            let hits = long.count { $0.owner == 0 }; var apart = 0
            for (a, b) in zip(short, long) where a.owner != b.owner || (a.owner == 0 && abs(a.t - b.t) > 1e-3 * a.t) { apart += 1 }   // levels can share a face, so either may answer
            #expect(hits > 3000 && Double(apart) < 0.001 * Double(hits), "\(apart) of \(hits)")
        }
    }

    @Test("Cubes on corners match a list of every one, cut where they are too large", arguments: [0.45, 0.7])
    func everyCornerCube(ratio: Double) throws {
        let g = MirrorGroup.cube, face = g.corners.indices.first { g.count(corner: $0) == 6 }!, corner = g.corners.indices.first { g.count(corner: $0) == 8 }!
        let drawn = try draw(Scene(nodes: [Node(.polytopeRepeat(PolytopeRepeat(shape: .solid(corner: face), levels: (1...4).map { .init(group: g, corner: corner, distance: Float(1 + ratio), ratio: Float(ratio), shape: $0 == 2 ? .none : .solid(corner: face)) })))]))
        func first(_ p: SIMD3<Double>, _ d: SIMD3<Double>, _ lo: Double, _ hi: Double, _ h: Double, _ k: Int, _ best: inout Double) {
            if k != 2 { let a = (-h - p) / d, b = (h - p) / d, x = max(simd_reduce_max(simd_min(a, b)), lo), y = min(simd_reduce_min(simd_max(a, b)), hi); if x < y { best = min(best, x) } }
            if k == 4 { return }
            for i in 0..<8 {
                let side = SIMD3<Double>(i & 1 == 0 ? 1 : -1, i & 2 == 0 ? 1 : -1, i & 4 == 0 ? 1 : -1); var from = lo, to = hi
                for j in 0..<3 { if side[j] * d[j] > 0 { from = max(from, -p[j] / d[j]) } else { to = min(to, -p[j] / d[j]) } }
                if from < to && from < best { first(p - side * h * (1 + ratio), d, from, to, h * ratio, k + 1, &best) }
            }
        }
        var hits = 0, wrong = 0
        for i in drawn.indices {
            var t = Double.infinity; first(SIMD3<Double>(camera.eye), ray(i % size.0, i / size.0), 0, .infinity, 1 / 3.0.squareRoot(), 0, &t); if t.isFinite { hits += 1 }
            if t.isFinite != (drawn[i].owner == 0) || (t.isFinite && abs(Double(drawn[i].t) - t) > 1e-3 * t) { wrong += 1 }
        }
        #expect(hits > 10000 && wrong <= 3, "\(wrong) of \(hits)")
    }

    func check(_ name: String, _ maps: [Transform], solved: Bool) throws {
        let isFar = ["inversion", "sphere fold", "scale repeat", "spiral"].contains(name)
        // Further out and larger where the transform would leave only a speck of it.
        let centre = isFar ? SIMD3(1.0, 0.5, 0.4) : SIMD3(0.35, 0.3, 0.25), size = isFar ? 0.55 : 0.3
        let ball = Formula(function: "offBall", source: "static float offBall(float3 p, constant float* v) { return length(p - float3(v[0], v[1], v[2])) - v[3]; }", values: [centre.x, centre.y, centre.z, size].map(Float.init), container: 2.2)
        // Hits within a tenth of a pixel, so that the search below can be tight.
        // To be solved, the ball is a unit ball behind one more similarity.
        let toUnit = Transform(.similarity(scale: 1 / Float(size), rotation: simd_quatf(angle: 0, axis: SIMD3(0, 1, 0)), move: SIMD3<Float>(-centre / size)))
        let node = solved ? Node(.polytopeRepeat(PolytopeRepeat(shape: .ball, levels: [])), transforms: maps + [toUnit], reach: 2.2) : Node(.formula(ball), transforms: maps)
        let drawn = try draw(Scene(nodes: [node]), .init(isExact: solved, hitSize: 0.1)), marked = drawn.count { $0.owner == 0 }
        // How far outside, in the ball's own space.
        func outside(_ p: SIMD3<Double>) -> Double { max(simd_length(moved(p, maps) - centre) - size, simd_length(p) - 2.2) }
        let eye = SIMD3<Double>(camera.eye); var passed = 0, invented = 0, checked = 0
        for y in stride(from: 3, to: self.size.1, by: 9) { for x in stride(from: 3, to: self.size.0, by: 9) {
            let r = drawn[y * self.size.0 + x], d = ray(x, y), hit = r.owner == 0, end = hit ? Double(r.t) : 7.6; checked += 1
            // The hit is on the surface: within a pixel of it there is a point inside.
            if hit {
                let p = eye + end * d; var near = outside(p) < 1e-3
                for i in 0..<4000 where !near {
                    let a = Double(i) * 2.399963, z: Double = 1 - 2 * (Double(i) + 0.5) / 4000, w = (1 - z * z).squareRoot(), reach = 0.004 * Double(1 + i % 3)
                    let away = SIMD3<Double>(w * cos(a), w * sin(a), z)
                    near = outside(p + reach * away) < 0
                }
                if !near { invented += 1 }
            }
            // Deeper than a thin graze: three samples in a row inside.
            var t = 2.7, run = 0; while t < end - 0.012 { run = outside(eye + t * d) < -2e-3 ? run + 1 : 0; if run > 2 { passed += 1; break }; t += 0.004 }
        } }
        #expect(marked > 150, "\(marked)"); #expect(passed == 0 && invented == 0, "passed \(passed), invented \(invented), of \(checked)")
    }

    @Test("Transforms work on every kind of shape, share rays, and only a new kind of transform compiles")
    func transformedShapes() throws {
        let maps = [Transform(.mirrors(p: 4, q: 3, turn: 0.2)), Transform(.tiling(cell: SIMD3(1.6, 1.6, 1.6), mirrored: false), amount: 0.9)]
        for content in [Content.cubeRepeat(CubeRepeat(levels: 2)), .solid(Solid(.dodecahedron)), .polytopeRepeat(PolytopeRepeat(levels: [.init(group: .icosahedron, corner: 0)])), .formula(Self.formulas["Menger Sponge"]!.formula(iterations: 3))] {
            let scene = Scene(nodes: [Node(content, placement: Placement(scale: 0.7), transforms: maps, reach: 2)])
            let alone = try draw(scene, .init(sharesRays: false, sharesShadows: false)), shared = try draw(scene), hits = alone.count { $0.owner == 0 }
            var apart = 0
            for (a, b) in zip(alone, shared) { if a.owner != b.owner { apart += 1 } else if a.owner == 0, abs(a.t - b.t) > 0.01 * a.t { apart += 1 } }
            #expect(hits > 1000); #expect(Double(apart) < 0.03 * Double(hits), "\(apart) of \(hits)")
        }
        let before = renderer.geometryCompiles; var node = Node(.solid(Solid(.cube)), transforms: maps, reach: 2)
        _ = try draw(Scene(nodes: [node])); #expect(renderer.geometryCompiles == before + 1)
        node.transforms = [Transform(.mirrors(p: 3, q: 4, turn: 1), amount: 0.5), Transform(.tiling(cell: SIMD3(1, 2, 0), mirrored: false), amount: 0.3)]; node.reach = 1
        _ = try draw(Scene(nodes: [node])); #expect(renderer.geometryCompiles == before + 1)
        // Mirrors that take another number of rounds are another program.
        node.transforms[0].map = .mirrors(p: 5, q: 3, turn: 1); _ = try draw(Scene(nodes: [node])); #expect(renderer.geometryCompiles == before + 2)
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

    @Test("Every hit knows its level", arguments: [Renderer.Options(), .init(strategy: .marched)])
    func levels(options: Renderer.Options) throws {
        // Copies too small to overlap, so the ball a hit lies on is certain.
        let shape = CubeRepeat(levels: 3, ratio: 0.35, site: 1.3), list = balls(shape), counts = [1, 7, 43, 259]
        let drawn = try draw(Scene(nodes: [Node(.formula(.mandelbox()), placement: Placement(position: SIMD3(50, 0, 0), scale: 0.1)), Node(.cubeRepeat(shape))]), options); var seen = [0, 0, 0, 0], wrong = 0
        for (i, r) in drawn.enumerated() where r.owner == 1 {
            let p = SIMD3<Double>(camera.eye) + Double(r.t) * ray(i % size.0, i / size.0)
            let nearest = list.indices.min { abs(simd_distance(p, list[$0].0) - list[$0].1) < abs(simd_distance(p, list[$1].0) - list[$1].1) }!
            let level = counts.firstIndex { nearest < $0 }!; seen[level] += 1; if level != r.level { wrong += 1 }
        }
        #expect(seen.allSatisfy { $0 > 30 }, "\(seen)"); #expect(Double(wrong) < 0.01 * Double(seen.reduce(0, +)), "\(wrong) of \(seen)")   // where two balls touch
    }

    @Test("A level's colour touches that level only, and neither compiles nor redraws the shape")
    func levelColors() throws {
        let levels = [PolytopeRepeat.Level(group: .icosahedron, corner: 0, ratio: 0.4, turn: 0.3), .init(group: .cube, corner: 1, ratio: 0.45, shape: .solid(corner: 0)), .init(group: .cube, corner: 0, ratio: 0.4)]
        for transforms in [[], [Transform(.tiling(cell: SIMD3(6, 6, 6), mirrored: false))]] {
            var scene = Scene(nodes: [Node(.polytopeRepeat(PolytopeRepeat(levels: levels)), transforms: transforms), Node(.solid(Solid(.cube)), placement: Placement(position: SIMD3(2, 0, 0), scale: 0.4))])
            #expect(scene.nodes[0].levels == 3 && scene.nodes[1].levels == 0)
            func picture() -> [SIMD4<UInt8>] { Array(UnsafeBufferPointer(start: renderer.picture.contents().bindMemory(to: SIMD4<UInt8>.self, capacity: size.0 * size.1), count: size.0 * size.1)) }
            let records = try draw(scene), plain = picture(), compiles = renderer.geometryCompiles, frames = renderer.frames
            for level in 0...3 {
                scene.nodes[0].levelColors = [level: SIMD3(1, 0, 0)]; _ = try draw(scene); let now = picture(); var own = 0, wrong = 0
                for i in records.indices { let isOwn = records[i].owner == 0 && records[i].level == level; if isOwn { own += 1 }; if (now[i] != plain[i]) != isOwn || (isOwn && now[i].y != 0) { wrong += 1 } }
                #expect(own > 20 && wrong == 0, "level \(level): \(wrong) wrong, \(own) its own")
            }
            // Several at once, one too many, and the second node keeps its own colour.
            scene.nodes[0].levelColors = [0: SIMD3(0, 1, 0), 2: SIMD3(0, 0, 1), 9: SIMD3(1, 1, 1)]; _ = try draw(scene); let now = picture()
            for i in records.indices where records[i].owner == 1 || (records[i].owner == 0 && records[i].level % 2 == 1) { #expect(now[i] == plain[i]) }
            #expect(renderer.geometryCompiles == compiles && renderer.frames == frames)
        }
        // Enough of them that they no longer fit beside the command.
        var many = Scene(nodes: (0..<70).map { i in Node(.cubeRepeat(CubeRepeat(levels: 3)), placement: Placement(position: SIMD3(0.32 * (Float(i % 10) - 4.5), 0.32 * (Float(i / 10) - 3), 0), scale: 0.09)) })
        many.nodes[69].levelColors = [0: SIMD3(1, 0, 0)]; many.nodes[0].levelColors = [3: SIMD3(0, 1, 0)]; for i in 1..<69 { many.nodes[i].levelColors = [1: SIMD3(0, 0, 1)] }
        let records = try draw(many), picture = renderer.picture.contents().bindMemory(to: SIMD4<UInt8>.self, capacity: size.0 * size.1)
        let last = records.indices.filter { records[$0].owner == 69 && records[$0].level == 0 }
        #expect(!last.isEmpty && last.allSatisfy { picture[$0].x > 0 && picture[$0].y == 0 })
    }

    /// A made-up scene like the app writes: a cube on a cube's corners, a level hidden, a group of steps run twice.
    @Test("A plain solid with its copies opens as the app places it, solved or marched, locked or not")
    func plainSolid() throws {
        func scene(_ rules: String, _ warps: String = "", _ more: String = "") throws -> SceneFile {
            try SceneFile(data: Data("""
            {"name":"S","fractalType":"constructionPrimitive","fractalIterations":8,"formulaParamValues":[1,0.4,0,0,0],"position":[0,0,0],"scale":0.5\(more),"spaceWarpOps":[\(warps)],
             "sceneState":{"geometry":{"scenePrimitives":[],"primitiveRepeats":[{"polytope":"cube","position":"corners","size":0.5,"gap":0.1,"levels":2,"rules":[\(rules)]}]}}}
            """.utf8), formulas: [:])
        }
        // Every cube, listed: half as large each time, corner to corner and a tenth further.
        func cubes(_ hidden: Set<Int>) -> [(SIMD3<Double>, Double)] {
            var all: [(SIMD3<Double>, Double)] = [], last = [(SIMD3<Double>.zero, 0.4)]
            for level in 0...2 {
                if !hidden.contains(level) { all += last }
                last = last.flatMap { c, h in (0..<8).map { i in (c + SIMD3(i & 1 == 0 ? 1 : -1, i & 2 == 0 ? 1 : -1, i & 4 == 0 ? 1 : -1) * h * 1.5 * 1.1, h / 2) } }
            }
            return all
        }
        for (rules, hidden) in [("", []), (#"{},{"mode":"hidden"}"#, [1]), (#"{"mode":"hidden"},{},{}"#, [0])] as [(String, Set<Int>)] {
            let file = try scene(rules); #expect(file.missing.isEmpty && file.scene.nodes[0].transforms.isEmpty)   // so it is solved
            let list = cubes(hidden), eye = SIMD3<Double>(0.9, 0.7, 2.6)
            for options in [Renderer.Options(hitSize: 0.05), .init(strategy: .marched, hitSize: 0.05), .init(strategy: .marched, hitSize: 0.05, isLocked: true)] {
                try renderer.render(file.scene, camera: Camera(eye: SIMD3<Float>(eye), fieldOfView: 0.6), width: 160, height: 160, options: options)
                let drawn = UnsafeBufferPointer(start: renderer.records.contents().bindMemory(to: Record.self, capacity: 25600), count: 25600), f = -simd_normalize(eye), r = simd_normalize(simd_cross(f, SIMD3(0, 1, 0))), u = simd_cross(r, f), px = 2 * tan(0.3) / 160
                var hits = 0, wrong = 0
                for i in 0..<25600 {
                    let d = simd_normalize(f + (Double(i % 160) - 79.5) * px * r - (Double(i / 160) - 79.5) * px * u); var t = Double.infinity
                    for (c, h) in list {   // in the solid's units, twice as fine as the scene's
                        let a = (c * 0.5 - h * 0.5 - eye) / d, b = (c * 0.5 + h * 0.5 - eye) / d, enter = simd_reduce_max(simd_min(a, b)), leave = simd_reduce_min(simd_max(a, b)); if enter < leave { t = min(t, enter) }
                    }
                    if t.isFinite { hits += 1 }
                    if t.isFinite != (drawn[i].owner == 0) || (t.isFinite && abs(Double(drawn[i].t) - t) > 0.004 * t) { wrong += 1 }
                }
                #expect(hits > 1500 && Double(wrong) < 0.02 * Double(hits), "\(wrong) of \(hits)")   // corners and edges, each within a pixel
            }
        }
        let group = #""groupID":"g","groupIterations":2"#
        let file = try scene("", #"{"type":13,"strength":1,"p1":0,"p2":0,\#(group)},{"type":12,"axis":[0,0,1],"strength":1,"p1":0.5,"p2":0,\#(group)},{"type":30,"strength":0,"p1":1,"p2":0,"mobius":{"inverts":false,"scale":2,"move":[-1,-1,-1]},\#(group)}"#)
        #expect(file.missing.isEmpty && file.scene.nodes[0].transforms.count == 7)
        #expect(try scene(#"{},{"combine":"subtract"}"#).missing == ["a level that subtracts"])
        #expect(try scene("", #"{"type":13,"strength":1,"p1":0,"p2":0,\#(group),"groupMode":"mandelbox"}"#).missing == ["1 space transform"])
        #expect(try scene("", #"{"type":0,"strength":1,"p1":0,"p2":0}"#).missing == ["1 space transform"])
    }

    @Test("Locking changes the program and not the picture, and an unlocked scene still changes freely")
    func locking() throws {
        var scene = Scene(nodes: [Node(.formula(Self.formulas["Kleinian"]!.formula(container: 1.5)), transforms: [Transform(.kaleidoscope(segments: 5, rotation: 0, axis: SIMD3(0, 1, 0)), amount: 0.8)]), Node(.polytopeRepeat(PolytopeRepeat(levels: [.init(group: .icosahedron, corner: 0)])), placement: Placement(position: SIMD3(1.8, 0, 0), scale: 0.4))])
        let live = try draw(scene), locked = try draw(scene, .init(isLocked: true)), compiles = renderer.geometryCompiles; #expect(compiles == 2)
        var apart = 0; for (a, b) in zip(live, locked) where a.owner != b.owner || (a.owner != Record.nothing && abs(a.t - b.t) > 0.01 * a.t) { apart += 1 }
        #expect(Double(apart) < 0.01 * Double(live.count { $0.owner != Record.nothing }), "\(apart)")
        scene.nodes[0].placement.scale = 1.1; _ = try draw(scene); #expect(renderer.geometryCompiles == compiles)
        _ = try draw(scene, .init(isLocked: true)); #expect(renderer.geometryCompiles == compiles + 1)
    }

    @Test("A pulse goes to its colour and back, on its own level, over a kept frame")
    func pulses() throws {
        var node = Node(.cubeRepeat(CubeRepeat(levels: 2)), color: SIMD3(1, 0, 0)); node.levelColors = [2: SIMD3(0, 1, 0)]
        node.levelPulses = [1: Pulse(to: SIMD3(0, 0, 1), speed: 0.5), 2: Pulse(to: SIMD3(1, 1, 1), speed: 0.25, offset: 0.5)]
        func near(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> Bool { simd_distance(a, b) < 1e-4 }
        #expect(near(node.color(ofLevel: 0, at: 7.3), SIMD3(1, 0, 0)))
        #expect(near(node.color(ofLevel: 1, at: 0), SIMD3(1, 0, 0)) && near(node.color(ofLevel: 1, at: 0.5), SIMD3(0.5, 0, 0.5)) && near(node.color(ofLevel: 1, at: 1), SIMD3(0, 0, 1)) && near(node.color(ofLevel: 1, at: 2), SIMD3(1, 0, 0)))
        #expect(near(node.color(ofLevel: 2, at: 0), SIMD3(1, 1, 1)) && near(node.color(ofLevel: 2, at: 2), SIMD3(0, 1, 0)))
        #expect(near(node.color(ofLevel: 1, at: 1e6 + 1), SIMD3(0, 0, 1)))   // days later it still keeps time
        var scene = Scene(nodes: [node]); let records = try draw(scene), frames = renderer.frames, compiles = renderer.geometryCompiles
        func picture() -> [SIMD4<UInt8>] { Array(UnsafeBufferPointer(start: renderer.picture.contents().bindMemory(to: SIMD4<UInt8>.self, capacity: size.0 * size.1), count: size.0 * size.1)) }
        let start = picture(); scene.time = 1; _ = try draw(scene); let middle = picture(); scene.time = 4; _ = try draw(scene); let end = picture()
        var moved = [0, 0, 0], wrong = 0
        for i in records.indices {
            if start[i] != end[i] { wrong += 1 }                                        // both are back where they began
            guard records[i].owner == 0 else { if start[i] != middle[i] { wrong += 1 }; continue }   // the sky stands still
            if start[i] != middle[i] { moved[records[i].level] += 1 }
        }
        #expect(wrong == 0 && moved[0] == 0 && moved[1] > 100 && moved[2] > 50, "\(wrong) \(moved)")
        #expect(renderer.frames == frames && renderer.geometryCompiles == compiles)
    }

    @Test("A still scene keeps its frame, any change makes a new one, and the kept one is right")
    func keptFrames() throws {
        var scene = Scene(nodes: [Node(.formula(Self.formulas["Menger Sponge"]!.formula(iterations: 3)), transforms: [Transform(.mengerFold, amount: 0.5)]), Node(.cubeRepeat(CubeRepeat(levels: 1)), placement: Placement(position: SIMD3(1, 0, 0), scale: 0.3))], clearing: Clearing(radius: 1))
        var camera = camera, options = Renderer.Options(), size = (160, 90), made = 0
        func picture() -> [UInt8] { Array(UnsafeRawBufferPointer(start: renderer.picture.contents(), count: size.0 * size.1 * 4)) }
        /// Draws, says whether a frame was made, and compares it with one drawn afresh.
        func isNew() throws -> Bool {
            let before = renderer.frames; try renderer.render(scene, camera: camera, width: size.0, height: size.1, options: options); let after = renderer.frames, kept = picture()
            renderer.keepsFrames = false; try renderer.render(scene, camera: camera, width: size.0, height: size.1, options: options); renderer.keepsFrames = true
            let differ = zip(kept, picture()).count { $0 != $1 }; #expect(differ < 60, "\(differ)"); made += after - before; return after > before
        }
        #expect(try isNew()); #expect(try !isNew()); #expect(try !isNew())
        // Looks are drawn over the kept frame.
        scene.nodes[0].color = SIMD3(1, 0, 0); scene.sky = .zero; scene.ambient = 0.6; #expect(try !isNew())
        let changes: [(String, () -> Void)] = [
            ("eye", { camera.eye.x += 1e-4 }), ("turn", { camera.target.y += 1e-3 }), ("zoom", { camera.fieldOfView = 0.8 }), ("far", { camera.far = 5 }), ("light", { scene.light = simd_normalize(SIMD3(0.2, 1, 0.1)) }),
            ("place", { scene.nodes[1].placement.position.y += 0.01 }), ("amount", { scene.nodes[0].transforms[0].amount = 0.6 }), ("clearing", { scene.clearing!.radius = 1.1 }), ("no clearing", { scene.clearing = nil }),
            ("order", { scene.nodes.swapAt(0, 1) }), ("fewer", { scene.nodes.removeLast() }), ("size", { size = (200, 90) }), ("shadows", { options.castsShadows = false }), ("sharing", { options.sharesRays = false }), ("hit size", { options.hitSize = 0.2 }), ("steps", { options.steps = 500 })]
        for (name, change) in changes { change(); #expect(try isNew(), "\(name)"); #expect(try !isNew(), "\(name), again") }
        #expect(made == 1 + changes.count)
    }

    @Test("Sharing shadow rays leaves the shadows alone, and the camera does not remake the map")
    func sharedShadows() throws {
        renderer.keepsFrames = false   // so that the second frame makes the finer map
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

    /// Two eyes 6 cm apart, off centre as in a headset, whose pixels grow up to four times away from a point left of the middle.
    func headset(scale: Float = 1, head: simd_float4x4 = simd_float4x4(SIMD4(0.8, 0, -0.6, 0), SIMD4(0, 1, 0, 0), SIMD4(0.6, 0, 0.8, 0), SIMD4(2.6, 0.4, 3.4, 1))) -> (views: [EyeView], map: MTLRasterizationRateMap, projections: [simd_float4x4], eyes: [simd_float4x4]) {
        let layer = MTLRasterizationRateLayerDescriptor(sampleCount: MTLSize(width: 16, height: 16, depth: 0))
        for i in 0..<16 { layer.horizontal[i] = max(0.25, 1 - 0.12 * abs(Float(i) - 5)); layer.vertical[i] = max(0.25, 1 - 0.1 * abs(Float(i) - 8)) }
        let about = MTLRasterizationRateMapDescriptor(); about.screenSize = MTLSize(width: 640, height: 512, depth: 0); about.setLayer(layer, at: 0)
        let map = renderer.device.makeRasterizationRateMap(descriptor: about)!, size = map.physicalSize(layer: 0)
        var projections: [simd_float4x4] = [], eyes: [simd_float4x4] = []
        for side in [-1, 1] as [Float] {
            var p = simd_float4x4(); p[0].x = 0.85; p[1].y = 1.05; p[2] = SIMD4(0.2 * side, -0.08, 0, -1); p[3].z = 0.1
            var place = matrix_identity_float4x4; place[3].x = side * 0.03
            projections.append(p); eyes.append(head * place * simd_float4x4(diagonal: SIMD4(scale, scale, scale, 1)))
        }
        return (zip(projections, eyes).map { EyeView(sceneFromEye: $1, projection: $0, width: size.width, height: size.height, rates: map) }, map, projections, eyes)
    }
    func records(_ eye: Int, _ view: EyeView) -> [Record] { Array(UnsafeBufferPointer(start: renderer.records(eye: eye).contents().bindMemory(to: Record.self, capacity: view.width * view.height), count: view.width * view.height)) }

    @Test("Both eyes match a list of every ball, where a headset puts them and spaces their pixels")
    func eyesAndUnevenPixels() throws {
        let shape = CubeRepeat(levels: 2, ratio: 0.35, site: 1.3), list = balls(shape), h = headset()
        #expect(h.views[0].width < 500 && h.views[0].height < 420)   // fewer than the 640 x 512 they cover
        try renderer.render(Scene(nodes: [Node(.cubeRepeat(shape))]), views: h.views)
        for k in 0...1 {
            let view = h.views[k], drawn = records(k, view), inverse = h.projections[k].double.inverse, place = h.eyes[k].double, eye = SIMD3(place[3].x, place[3].y, place[3].z)
            var hits = 0, wrong = 0
            for y in 0..<view.height { for x in 0..<view.width {
                // Through the display's own map and the projection run backwards: none of the engine's math.
                let s = h.map.screenCoordinates(physicalCoordinates: MTLCoordinate2D(x: Float(x) + 0.5, y: Float(y) + 0.5), layer: 0)
                let q = inverse * SIMD4(Double(s.x) / 320 - 1, 1 - Double(s.y) / 256, 0.05, 1), w = place * SIMD4(q.x / q.w, q.y / q.w, q.z / q.w, 0), d = simd_normalize(SIMD3(w.x, w.y, w.z))
                var t = Double.infinity
                for (c, radius) in list { let b = simd_dot(c - eye, d), h = radius * radius - simd_length_squared(c - eye - b * d); if h >= 0, b - sqrt(h) > 0 { t = min(t, b - sqrt(h)) } }
                let mine = drawn[y * view.width + x]; if t.isFinite { hits += 1 }
                if t.isFinite != (mine.owner != Record.nothing) || (t.isFinite && abs(Double(mine.t) - t) > 2e-3 * t) { wrong += 1 }
            } }
            #expect(hits > 8000); #expect(Double(wrong) < 0.005 * Double(hits), "eye \(k): \(wrong) of \(hits)")
        }
    }

    @Test("With uneven pixels, sharing rays leaves the picture alone, and two eyes together are each eye alone")
    func unevenSharing() throws {
        renderer.keepsFrames = false
        let scene = Scene(nodes: [Node(.formula(.mandelbox()), placement: Placement(scale: 0.25)), Node(.cubeRepeat(CubeRepeat(levels: 2)), placement: Placement(position: SIMD3(-2, 0.5, 0.5), scale: 0.5))], clearing: Clearing(radius: 1.2)), h = headset()
        try renderer.render(scene, views: h.views); let both = (0...1).map { records($0, h.views[$0]) }
        #expect(renderer.lightMaps == 1)   // one for the two
        func apart(_ a: [Record], _ b: [Record]) -> Double { Double(zip(a, b).count { $0.owner != $1.owner || ($0.owner != Record.nothing && abs($0.t - $1.t) > 0.01 * $0.t) }) / Double(a.count) }
        try renderer.render(scene, views: h.views, options: .init(sharesRays: false))
        for k in 0...1 { let alone = records(k, h.views[k]); #expect(alone.count { $0.owner == 0 } > 8000); #expect(apart(alone, both[k]) < 0.002, "\(apart(alone, both[k]))") }
        #expect(apart(both[0], both[1]) > 0.05)   // they do see it from two places
        for k in 0...1 { try renderer.render(scene, views: [h.views[k]]); #expect(apart(records(0, h.views[k]), both[k]) == 0) }
    }

    @Test("Room cleared around the head is the same room for both eyes, marched or solved through folds", arguments: [false, true])
    func clearedForBoth(solves: Bool) throws {
        var h = headset(); let head = h.views[0].eye + 0.5 * (h.views[1].eye - h.views[0].eye); for k in 0...1 { h.views[k].viewer = head }
        let scene = Scene(nodes: [Node(.polytopeRepeat(PolytopeRepeat(shape: .solid(corner: 0), levels: [])), placement: Placement(scale: 2), transforms: [Transform(.mengerFold, amount: 0.3)])], clearing: Clearing(radius: 3.2, fade: 0))
        try renderer.render(scene, views: h.views, options: .init(isExact: solves))
        for (k, view) in h.views.enumerated() {
            var edge = 0, inside = 0
            for (i, r) in records(k, view).enumerated() where r.owner != Record.nothing {
                let x = i % view.width, y = i / view.width, d = simd_normalize(view.forward + 0.5 * (view.columns[x] + view.columns[x + 1]) * view.right + 0.5 * (view.rows[y] + view.rows[y + 1]) * view.up)
                let far = simd_distance(view.eye + r.t * d, head); if far < 3.19 { inside += 1 } else if far < 3.21 { edge += 1 }
            }
            #expect(inside == 0 && edge > 500, "eye \(k): \(inside) inside, \(edge) on the edge")
        }
    }

    @Test("Fewer pixels away from the gaze: the middle is untouched, every display pixel has its place, and the picture is the same shape")
    func foveation() throws {
        let h = headset(), full = h.views[0], fewer = full.foveated(sharp: 0.15, growth: 6)
        #expect(fewer.width * fewer.height < full.width * full.height * 3 / 4, "\(fewer.width) x \(fewer.height) of \(full.width) x \(full.height)")
        #expect(full.foveated(growth: 0) == full && fewer.columns.first == full.columns.first && fewer.columns.last == full.columns.last && Set(fewer.columns).isSubset(of: full.columns))
        for (edges, own, shown) in [(fewer.columns, full.columns, fewer.shownColumns), (fewer.rows, full.rows, fewer.shownRows)] {
            #expect(shown.count == own.count - 1)
            for i in shown.indices { let k = Int(shown[i]), m = 0.5 * (own[i] + own[i + 1]); #expect((m - edges[k]) * (m - edges[k + 1]) < 0) }
            // Sizes only grow away from the finest, but for the last one, which takes what is left.
            let finest = zip(own, own.dropFirst()).map { abs($1 - $0) }.min()!; #expect(zip(edges, edges.dropFirst()).contains { abs(abs($1 - $0) - finest) < 1e-6 })
        }
        // Drawn in full and with fewer pixels, then shown at the display's size.
        let scene = Scene(nodes: [Node(.cubeRepeat(CubeRepeat(levels: 1)), color: SIMD3(1, 0.5, 0.2))])
        func shown(_ view: EyeView) throws -> [SIMD4<UInt8>] {
            func texture(_ f: MTLPixelFormat) -> MTLTexture { let about = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: f, width: full.width, height: full.height, mipmapped: false); about.usage = .renderTarget; about.storageMode = .shared; return renderer.device.makeTexture(descriptor: about)! }
            let color = texture(.rgba8Unorm), depth = texture(.depth32Float), command = renderer.device.makeCommandQueue()!.makeCommandBuffer()!, pass = MTLRenderPassDescriptor()
            try renderer.render(scene, views: [view])
            pass.colorAttachments[0].texture = color; pass.colorAttachments[0].loadAction = .clear; pass.colorAttachments[0].storeAction = .store; pass.depthAttachment.texture = depth; pass.renderTargetArrayLength = 1
            let encoder = command.makeRenderCommandEncoder(descriptor: pass)!; try renderer.show(eye: 0, view: view, color: .rgba8Unorm, depth: .depth32Float, in: encoder); encoder.endEncoding(); command.commit(); command.waitUntilCompleted()
            var all = [SIMD4<UInt8>](repeating: .zero, count: full.width * full.height); color.getBytes(&all, bytesPerRow: full.width * 4, from: MTLRegionMake2D(0, 0, full.width, full.height), mipmapLevel: 0); return all
        }
        let a = try shown(full), b = try shown(fewer), apart = zip(a, b).count { p, q in (0..<3).contains { abs(Int(p[$0]) - Int(q[$0])) > 24 } }
        #expect(Double(apart) < 0.06 * Double(a.count), "\(apart) of \(a.count)"); #expect(a != b)
    }

    @Test("Frames a second and frame time come out right at any rate, with frames overlapping, and after a pause", arguments: [30.0, 60, 90, 120])
    func meter(rate: Double) {
        var m = FrameMeter(); #expect(m.framesPerSecond == 0)
        for i in 0..<Int(rate) { let end = 100 + Double(i) / rate; m.add(start: end - 1.5 / rate, end: end) }   // each begins before the last one ends
        #expect(abs(m.framesPerSecond - rate) < 0.01 && abs(m.gpu - m.frame) < 1e-9 && m.windows >= 1)
        var paused = FrameMeter(); for i in 0..<200 { let end = Double(i) / rate + (i > 100 ? 30 : 0); paused.add(start: end - 0.004, end: end) }
        #expect(abs(paused.framesPerSecond - rate) < 0.01 && abs(paused.gpu - 0.004) < 1e-9 && paused.slowest < 1.01 / rate)
        var late = FrameMeter(window: 10 / rate); var end = 0.0; for i in 0..<12 { end += i == 5 ? 3 / rate : 1 / rate; late.add(start: end - 0.001, end: end) }
        #expect(abs(late.slowest - 3 / rate) < 1e-9 && late.frame > 1 / rate)
    }

    @Test("The scene stays under the hands that hold it, and grows between them")
    func holding() {
        var s = Standing(scale: 2, offset: SIMD3(1, -1, 0.5)); let hand = SIMD3<Float>(0.2, 1.1, -0.4), other = SIMD3<Float>(-0.3, 1.0, -0.5)
        let under = s.scene(hand), to = SIMD3<Float>(0.35, 1.3, -0.2); s.drag(from: hand, to: to); #expect(simd_distance(s.scene(to), under) < 1e-5 && s.scale == 2)
        // Straight apart to twice the distance: both points stay under their hands, at half the scale.
        let middle = 0.5 * (hand + other), wide = (middle + 2 * (hand - middle), middle + 2 * (other - middle)), held = (s.scene(hand), s.scene(other))
        s.pinch(from: (hand, other), to: wide); #expect(abs(s.scale - 1) < 1e-5 && simd_distance(s.scene(wide.0), held.0) < 1e-5 && simd_distance(s.scene(wide.1), held.1) < 1e-5)
        #expect(simd_distance(SIMD3(s.matrix * SIMD4(hand, 1), 0), s.scene(hand)) < 1e-5)
        let before = s; s.pinch(from: (hand, hand), to: (hand, other)); #expect(s.scale == before.scale)   // hands that touched
        for _ in 0..<40 { s.pinch(from: (hand, other), to: (wide.0, wide.1)) }; #expect(s.scale == Standing.scales.lowerBound)
    }

    @Test("A palette gives each level of a repeat its share of the gradient, solved, marched and moved, and stays look only", arguments: [Renderer.Options(), .init(strategy: .marched)])
    func palette(options: Renderer.Options) throws {
        // Ambient light only, no corners and no grade, so a colour is the gradient's times one number.
        var p = Palette(); p.stops = [SIMD4(1, 0, 0, 0), SIMD4(0, 1, 0, 0.5), SIMD4(0, 0, 1, 1)]; p.smoothing = 0; p.mapping = .iterations; p.sunStrength = 0; p.spotStrength = 0; p.corners = 0
        var scene = Scene(nodes: [Node(.cubeRepeat(CubeRepeat(levels: 2)), transforms: options.strategy == .marched ? [Transform(.mengerFold, amount: 0.2)] : [])]); scene.palette = p
        func check(_ gradient: (Float) -> SIMD3<Float>) throws -> Set<Int> {
            let drawn = try draw(scene, options), picture = renderer.picture.contents().bindMemory(to: SIMD4<UInt8>.self, capacity: drawn.count); var levels: Set<Int> = [], wrong = 0
            for (i, r) in drawn.enumerated() where r.owner == 0 {
                func linear(_ v: UInt8) -> Float { let c = Float(v) / 255; return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
                let c = SIMD3(linear(picture[i].x), linear(picture[i].y), linear(picture[i].z)), g = gradient((Float(r.level) + 0.5) / 3); levels.insert(r.level)
                if simd_distance(c / simd_reduce_add(c), g / simd_reduce_add(g)) > 0.03 { wrong += 1 }
            }
            #expect(wrong == 0, "\(wrong)"); return levels
        }
        #expect(try check { t in t < 0.5 ? SIMD3(1 - 2 * t, 2 * t, 0) : SIMD3(0, 2 - 2 * t, 2 * t - 1) } == [0, 1, 2])
        let compiles = renderer.geometryCompiles, frames = renderer.frames
        scene.palette!.stops = [SIMD4(0.2, 0.5, 0.9, 0)]; _ = try check { _ in SIMD3(0.2, 0.5, 0.9) }
        scene.palette!.cycling = 1; scene.time = 0.3; scene.palette!.gamma = 0.8; _ = try draw(scene, options); #expect(renderer.geometryCompiles == compiles && renderer.frames == frames)
        scene.palette!.corners = 1; _ = try draw(scene, options); #expect(renderer.geometryCompiles == compiles && renderer.frames == frames + 1)   // gathered with the hit
    }

    @Test("What a formula reports is what the palette reads", arguments: ["Kleinian", "Mandelbulb"])
    func gathered(name: String) throws {
        var scene = Scene(nodes: [Node(.formula(Self.formulas[name]!.formula(container: 1.5)))]), p = Palette(); p.stops = [SIMD4(0, 0, 0, 0), SIMD4(1, 1, 1, 1)]; p.smoothing = 0; p.mapping = .iterations
        scene.palette = p; let drawn = try draw(scene); func picture() -> [UInt8] { (0..<drawn.count).map { renderer.picture.contents().load(fromByteOffset: 4 * $0, as: UInt8.self) } }
        let one = picture(); #expect(Set(drawn.indices.filter { drawn[$0].owner == 0 }.map { one[$0] }).count > 3)
        scene.palette!.mapping = .trap; _ = try draw(scene); #expect(picture() != one)
        #expect(try draw(scene, .init(sharesRays: false)).count { $0.owner == 0 } > 1000)
    }

    @Test("Only the eye that moved is drawn again, and turning the pixels' spacing counts as moving")
    func eyesKept() throws {
        let scene = Scene(nodes: [Node(.cubeRepeat(CubeRepeat(levels: 1)))]); var views = headset().views
        func made() throws -> Int { let before = renderer.frames; try renderer.render(scene, views: views); return renderer.frames - before }
        #expect(try made() == 2); #expect(try made() == 0)
        views[1].eye.x += 0.01; #expect(try made() == 1)
        views[0].columns[7] += 1e-4; #expect(try made() == 1)
        views[0].depths.y = 0.2; #expect(try made() == 0)
    }

    @Test("A headset's display gets each eye's colours and depths, in place, without waiting", arguments: [1, 4] as [Float])
    func onDisplay(scale: Float) throws {
        let h = headset(scale: scale), w = h.views[0].width, tall = h.views[0].height
        let scene = Scene(nodes: [Node(.cubeRepeat(CubeRepeat(levels: 1)), color: SIMD3(1, 0.2, 0))])
        func texture(_ f: MTLPixelFormat) -> MTLTexture {
            let about = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: f, width: w, height: tall, mipmapped: false); about.textureType = .type2DArray; about.arrayLength = 2
            about.usage = .renderTarget; about.storageMode = .shared; return renderer.device.makeTexture(descriptor: about)!
        }
        let color = texture(.bgra8Unorm_srgb), depth = texture(.depth32Float), queue = renderer.device.makeCommandQueue()!, command = queue.makeCommandBuffer()!
        try renderer.encode(scene, views: h.views, to: command)
        let pass = MTLRenderPassDescriptor(); pass.colorAttachments[0].texture = color; pass.colorAttachments[0].loadAction = .clear; pass.colorAttachments[0].storeAction = .store
        pass.depthAttachment.texture = depth; pass.depthAttachment.loadAction = .clear; pass.depthAttachment.storeAction = .store; pass.renderTargetArrayLength = 2
        let encoder = command.makeRenderCommandEncoder(descriptor: pass)!
        for k in 0...1 { try renderer.show(eye: k, view: h.views[k], layer: k, color: .bgra8Unorm_srgb, depth: .depth32Float, in: encoder) }
        encoder.endEncoding(); command.commit(); command.waitUntilCompleted(); #expect(command.status == .completed)
        for k in 0...1 {
            var shown = [SIMD4<UInt8>](repeating: .zero, count: w * tall), depths = [Float](repeating: -1, count: w * tall); let whole = MTLRegionMake2D(0, 0, w, tall)
            color.getBytes(&shown, bytesPerRow: w * 4, bytesPerImage: 0, from: whole, mipmapLevel: 0, slice: k); depth.getBytes(&depths, bytesPerRow: w * 4, bytesPerImage: 0, from: whole, mipmapLevel: 0, slice: k)
            let picture = renderer.picture(eye: k).contents().bindMemory(to: SIMD4<UInt8>.self, capacity: w * tall), drawn = records(k, h.views[k]), inverse = h.projections[k].double.inverse
            var wrong = 0, colors = 0, hits = 0
            for y in 0..<tall { for x in 0..<w {
                let i = y * w + x; if abs(Int(shown[i].z) - Int(picture[i].x)) > 6 || abs(Int(shown[i].x) - Int(picture[i].z)) > 6 { colors += 1 }   // 2.2 there, the sRGB curve here
                guard drawn[i].owner != Record.nothing else { if depths[i] != 0 { wrong += 1 }; continue }
                hits += 1
                // Where the display thinks the point is, against where the ray ended.
                let s = h.map.screenCoordinates(physicalCoordinates: MTLCoordinate2D(x: Float(x) + 0.5, y: Float(y) + 0.5), layer: 0)
                let q = inverse * SIMD4(Double(s.x) / 320 - 1, 1 - Double(s.y) / 256, Double(depths[i]), 1), far = simd_length(SIMD3(q.x, q.y, q.z) / q.w) * Double(scale)
                if abs(far - Double(drawn[i].t)) > 2e-3 * far { wrong += 1 }
            } }
            #expect(hits > 4000); #expect(wrong == 0, "\(wrong)"); #expect(colors < 20, "\(colors)")
        }
    }
}
private extension SIMD3 where Scalar == Float { init(_ v: SIMD4<Float>, _: Int) { self.init(v.x, v.y, v.z) } }
private extension simd_float4x4 { var double: simd_double4x4 { simd_double4x4(SIMD4<Double>(columns.0), SIMD4<Double>(columns.1), SIMD4<Double>(columns.2), SIMD4<Double>(columns.3)) } }
