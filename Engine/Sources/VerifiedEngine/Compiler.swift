import Foundation
import simd

/// What a scene compiles to: the source for exactly the nodes it has, and where each node's numbers go.
public struct CompiledScene: Sendable {
    /// Source of the geometry passes. It is its own key: equal source, same pipelines.
    public let geometrySource: String
    /// Words of the field arena, by node.
    public let layout: [NodeID: Range<Int>]
    public let wordCount: Int
    public let hasMarchedNodes: Bool
    /// Whether room cleared around the viewer has to be marched before shapes behind folds are solved.
    public let marchesNearby: Bool
    /// Whether a palette asks for more about each hit than the record holds.
    public let gathers: Bool
}

/// How nodes with an equation are drawn. `marched` exists to compare against.
public enum Strategy: Sendable { case solved, marched }

public enum SceneCompiler {
    /// - Parameter isLocked: compile the values in as well. Faster to draw, but any change of a value compiles.
    /// - Parameter isExact: solve every repeat that can be, for exact edges. Marching is two to four times faster for repeats on
    ///   polytopes, but for cubes on the corners of cubes, and for solid repeats behind mirrors and similarities.
    public static func compile(_ scene: Scene, strategy: Strategy = .solved, isExact: Bool = false, isLocked: Bool = false) -> CompiledScene {
        let numbers = isLocked ? "kLocked" : "a.v"
        var layout: [NodeID: Range<Int>] = [:], next = 0
        var functions: [String: String] = [:], preludes: [String] = [], solve = "", occlude = "", march = "", blocks = "", rest = "", bent = "", bentHits = "", hasMarched = false, tears = false, orbits = "", alongside = ""
        for (index, node) in scene.nodes.enumerated() {
            let words = pack(node).count
            layout[node.id] = next..<(next + words)
            let v = "\(numbers) + \(next)", isSolved = isExact && strategy == .solved && node.canBeSolvedThroughFolds, strategy = node.transforms.isEmpty ? best(strategy, for: node.content, isExact: isExact) : .marched
            let before = march; if scene.palette != nil { orbits += orbit(node, index, words: "\(numbers) + ", at: next) }
            if !node.transforms.isEmpty {
                // Words: a placement as for a formula, each transform's own, then the shape's, unplaced.
                hasMarched = true; tears = tears || node.transforms.contains { $0.map.tears }
                var at = next + placedWords, maps = "", bends = "", rest: String?
                for t in node.transforms.merged { let m = t.map.packed(amount: t.amount)
                    if isSolved { bends += "m = \(m.function.replacingOccurrences(of: "map", with: "bend"))(m, \(numbers) + \(at)); " }
                    // The first tear is looked across. Any after it only stop the step.
                    let isFirst = t.map.tears && rest == nil, name = isFirst ? m.function.replacingOccurrences(of: "<false>", with: "") : m.function
                    let call = "m = \(name)(m, \(numbers) + \(at)\(isFirst ? ", x" : m.function == "mapStep" ? ", from" : "")); "
                    if let r = rest { rest = r + call } else { maps += call; if isFirst { rest = "" } }
                    at += m.words.count
                }
                let shape: String
                switch node.content {
                case .cubeRepeat(let r): shape = "cubeDistance<\(r.dimension), \(r.levels), \(r.shape.rawValue)>(m.p, \(numbers) + \(at), level)"
                case .polytopeRepeat(let r):
                    shape = "\(distance(r))(m.p, \(numbers) + \(at), level)"
                    if isSolved {
                        bent += "FOLDED(folded\(index), \(bends), \(outside(r)), \(v), \(numbers) + \(at), \(walk(r)))\n"
                        bentHits += "    { SolvedHit h = folded\(index)(o, d, from, min(limit, best.t), a); if (h.t < best.t) { best = h; owner = \(index) | h.level << 24; } }\n"
                    }
                case .solid(let s): shape = "solidDistance<\(s.normals.count)>(m.p, \(numbers) + \(at))"
                case .formula(let f):
                    functions[f.function] = f.source; shape = "\(f.function)(m.p, \(numbers) + \(at))"
                    if !f.prelude.isEmpty, !preludes.contains(f.prelude) { preludes.append(f.prelude) }
                }
                march += "    { int level = 0; \(rest.map { "TORN(\(v), \(maps), \($0), \(shape))" } ?? "WARPED(\(v), \(maps), \(shape))") if (e < best) { best = e; owner = \(index) | level << 24; } }\n"
            } else { switch node.content {
            case .cubeRepeat(let r):
                let shape = "<\(r.dimension), \(r.levels), \(r.shape.rawValue)>"
                if strategy == .solved {
                    solve += "    { SolvedHit h = walk\(shape)(o, d, best.t, \(v)); if (h.t < best.t) { best = h; owner = \(index) | h.level << 24; } }\n"
                    occlude += "    if (walk\(shape)(o, d, 1e9f, \(v)).t < 1e9f) return true;\n"
                    alongside += "    best = min(best, cubeDistance\(shape)(p, \(v), level));\n"
                } else {
                    march += "    { int level = 0; float e = cubeDistance\(shape)(p, \(v), level); if (e < best) { best = e; owner = \(index) | level << 24; } }\n"; hasMarched = true
                }
            case .polytopeRepeat(let r):
                if strategy == .solved {
                    solve += "    { SolvedHit h = \(walk(r))(o, d, best.t, \(v)); if (h.t < best.t) { best = h; owner = \(index) | h.level << 24; } }\n"
                    occlude += "    if (\(walk(r, normal: "false"))(o, d, 1e9f, \(v)).t < 1e9f) return true;\n"
                    alongside += "    best = min(best, \(distance(r))(p, \(v), level));\n"
                } else {
                    march += "    { int level = 0; float e = \(distance(r))(p, \(v), level); if (e < best) { best = e; owner = \(index) | level << 24; } }\n"; hasMarched = true
                }
            case .solid(let s):
                let faces = "<\(s.normals.count)>"
                if strategy == .solved {
                    solve += "    { SolvedHit h = solidHit\(faces)(o, d, \(v)); if (h.t < best.t) { best = h; owner = \(index) | h.level << 24; } }\n"
                    occlude += "    if (solidHit\(faces)(o, d, \(v)).t < 1e9f) return true;\n"
                    alongside += "    best = min(best, solidDistance\(faces)(p, \(v)));\n"
                } else {
                    march += "    { const int level = 0; float e = solidDistance\(faces)(p, \(v)); if (e < best) { best = e; owner = \(index) | level << 24; } }\n"; hasMarched = true
                }
            case .formula(let f):
                functions[f.function] = f.source; hasMarched = true
                if !f.prelude.isEmpty, !preludes.contains(f.prelude) { preludes.append(f.prelude) }
                march += "    { const int level = 0; FORMULA(\(f.function), \(v), \(f.isCut)) if (e < best) { best = e; owner = \(index) | level << 24; } }\n"
            } }
            if case .formula(let f) = node.content, !f.sharesRays { blocks += "    best = min(best, CONTAINER(\(v)));\n" } else { blocks += march.dropFirst(before.count) }
            if !isSolved { rest += march.dropFirst(before.count) }
            next += words
        }
        let count = max(next, 1)
        let source = """
        \(ShaderLibrary.common)
        struct Arena { float v[\(count)]; };
        \(isLocked ? "constant float kLocked[] = { \(pack(scene).map { $0.isFinite ? "\($0)f" : "0.0f" }.joined(separator: ", ")) };" : "")
        \(ShaderLibrary.cubeRepeat)
        \(ShaderLibrary.polytopeRepeat)
        \(ShaderLibrary.cornerCubes)
        \(scene.nodes.contains { !$0.transforms.isEmpty } ? ShaderLibrary.transforms : "")
        \(bent.isEmpty ? "" : ShaderLibrary.folds + "\n" + bent)
        \(preludes.joined(separator: "\n"))
        \(functions.sorted { $0.key < $1.key }.map(\.value).joined(separator: "\n"))
        static SolvedHit solveAll(float3 o, float3 d, constant Arena& a, thread int& owner) {
            SolvedHit best = { 1e9f, float3(0) }; owner = -1;
        \(solve)    return best;
        }
        static bool occludedBySolved(float3 o, float3 d, constant Arena& a) {
        \(occlude)    return false;
        }
        constant bool kClears = \(scene.clearing != nil);
        constant bool kTears = \(tears);
        static float marchAll(float3 p, constant Frame& f, constant Arena& a, thread int& owner, thread float& tear) {
            const bool clearing = kClears;
            float best = 1e9f; owner = -1;
        \(march)    return best;
        }
        // The same for a block of rays: a formula that is not good for its neighbours is only its container.
        static float marchBlocks(float3 p, constant Frame& f, constant Arena& a, bool clearing) {
            float best = 1e9f, tear = 1e9f; int owner;
        \(blocks)    return min(best, tear);
        }
        // Only the nodes that cannot be solved.
        static float marchRest(float3 p, constant Frame& f, constant Arena& a, thread int& owner, thread float& tear) {
        \(bent.isEmpty ? "    return marchAll(p, f, a, owner, tear);" : "    const bool clearing = kClears; float best = 1e9f; owner = -1;\n\(rest)    return best;")
        }
        constant bool kMarches = \(!rest.isEmpty), kFolds = \(!bent.isEmpty);
        static void solveFolded(float3 o, float3 d, float from, float limit, constant Arena& a, thread SolvedHit& best, thread int& owner) {
        \(bentHits)}
        \(ShaderLibrary.geometryPasses)
        \(scene.palette == nil ? "" : ShaderLibrary.orbits(orbits, alongside))
        """
        return CompiledScene(geometrySource: source, layout: layout, wordCount: count, hasMarchedNodes: hasMarched, marchesNearby: scene.clearing != nil && !bent.isEmpty, gathers: scene.palette != nil)
    }

    /// What a palette colours by, at a point of node `index`. A repeat's level is in the hit record already.
    private static func orbit(_ node: Node, _ index: Int, words: String, at start: Int) -> String {
        guard case .formula(let f) = node.content, let name = f.orbit else { return "" }
        var at = start + placedWords, maps = ""
        for t in node.transforms.merged { let m = t.map.packed(amount: t.amount); maps += "m = \(m.function)(m, \(words)\(at)\(m.function == "mapStep" ? ", from" : "")); "; at += m.words.count }
        let start = "constant float* w = \(words)\(start); "
        return "    case \(index): { \(start)" + (maps.isEmpty ? "const float3 q = placed(float4(p, 1), w); return \(name)(q, \(words)\(at), passes); }\n"
            : "Warp m = { placed(float4(p, 1), w), 1.0f, 0.0f, 1e9f, 1e9f }; const float3 from = m.p; (void)from; \(maps)return \(name)(m.p, \(words)\(at), passes); }\n")
    }

    /// Solved, where that is wanted and either faster or asked for.
    private static func best(_ wanted: Strategy, for content: Content, isExact: Bool) -> Strategy {
        if case .polytopeRepeat(let r) = content, !isExact, !r.levels.isEmpty, !r.isCornerCubes { return .marched }
        return wanted
    }

    /// The functions that draw a repeat.
    private static func walk(_ r: PolytopeRepeat, normal: String = "true") -> String {
        r.isCornerCubes ? "cornerWalk<\(r.dimension), \(r.levels.count), \(normal)>" : "chamberWalk\(chamberShape(r).dropLast()), \(normal)>"
    }
    private static func distance(_ r: PolytopeRepeat) -> String {
        r.isCornerCubes ? "cornerDistance<\(r.dimension), \(r.levels.count)>" : "chamberDistance<\(r.dimension), \(r.levels.count), \(groupsShape(r)), \(r.levels.indices.reduce(UInt64(0)) { $0 | (r.levels[$1].turn != 0 || r.levels[$1].tilt != 0 ? 1 << UInt64($1) : 0) })ul>"
    }
    /// How far `q` is from its container, at least. Only for a repeat without a placement of its own.
    private static func outside(_ r: PolytopeRepeat) -> String {
        let n = r.dimension, scale = "v[0]"
        if !r.isCornerCubes { return "length(q) - \(scale) * v[\(2 + 5 * n + n * n)]" }
        return n == 3 ? "max(abs(q.x), max(abs(q.y), abs(q.z))) - \(scale) * v[\(2 + 4 * n)]" : "length(q) - \(scale) * \(Float(n).squareRoot())f * v[\(2 + 4 * n)]"
    }

    /// When every level folds by one polytope, its mirrors are compiled in: most of their numbers are 0
    /// or 1. Otherwise they are read as values.
    private static func chamberShape(_ r: PolytopeRepeat) -> String {
        let groups = Set((0...r.levels.count).map(r.group(ofFrame:)))
        return "<\(r.dimension), \(r.levels.count), \(groups.count == 1 ? groups.first!.number : 0)>"
    }

    /// The polytope of every level, three bits each.
    private static func groupsShape(_ r: PolytopeRepeat) -> String { "\((0...r.levels.count).reduce(UInt64(0)) { $0 | UInt64(r.group(ofFrame: $1).number) << (3 * UInt64($1)) })ul" }

    /// A ball that holds every marched node: centre, then radius. Nothing outside it can cast a marched shadow.
    static func marchedBounds(_ scene: Scene, strategy wanted: Strategy, isExact: Bool = false) -> SIMD4<Float> {
        let balls = scene.nodes.compactMap { node -> SIMD4<Float>? in
            if !node.transforms.isEmpty { return SIMD4(node.placement.position, node.ball * node.placement.scale) }
            let strategy = best(wanted, for: node.content, isExact: isExact)
            switch node.content {
            case .formula(let f): return SIMD4(node.placement.position, f.container * node.placement.scale)
            case .cubeRepeat(let c) where strategy == .marched: return SIMD4(node.placement.position, Float(containers(c)[0]) * node.placement.scale)
            case .solid(let s) where strategy == .marched:
                return SIMD4(node.placement.position, Float(s.reach) * node.placement.scale)
            case .polytopeRepeat(let r) where strategy == .marched: return SIMD4(node.placement.position, Float(r.containers[0]) * node.placement.scale)
            case .cubeRepeat, .solid, .polytopeRepeat: return nil
            }
        }
        guard let first = balls.first else { return .zero }
        return balls.dropFirst().reduce(first) { a, b in
            let gap = SIMD3(b.x - a.x, b.y - a.y, b.z - a.z), distance = simd_length(gap)
            if distance + b.w <= a.w { return a }
            if distance + a.w <= b.w { return b }
            let radius = (distance + a.w + b.w) / 2
            return SIMD4(SIMD3(a.x, a.y, a.z) + gap * ((radius - a.w) / distance), radius)
        }
    }

    /// From the last level back: entry k holds level k and everything deeper. (level_subset)
    fileprivate static func containers(_ c: CubeRepeat) -> [Double] {
        var around = [Double](repeating: 1, count: c.levels + 1)
        for k in stride(from: c.levels - 1, through: 0, by: -1) { around[k] = max(1, Double(c.site) + Double(c.ratio) * around[k + 1]) }
        return around
    }

    /// The whole arena. Written every frame: it is a few hundred bytes.
    public static func pack(_ scene: Scene) -> [Float] {
        let words = scene.nodes.flatMap(pack)
        return words.isEmpty ? [0] : words
    }

    /// The slice and the placement in one: 4 words for each of the `n` coordinates.
    private static func rows(_ n: Int, _ columns: [[Double]], _ offsets: [Float], _ turn: simd_double3x3, _ shift: SIMD3<Double>) -> [Double] {
        (0..<n).flatMap { axis -> [Double] in
            let row = SIMD3(columns[0][axis], columns[1][axis], columns[2][axis])
            let offset = axis >= 3 && axis - 3 < offsets.count ? Double(offsets[axis - 3]) : 0
            return [simd_dot(row, turn[0]), simd_dot(row, turn[1]), simd_dot(row, turn[2]), simd_dot(row, shift) + offset]
        }
    }

    /// Where the three directions of the picture point in `n` dimensions, after the slice's turns.
    private static func slice(_ n: Int, _ turns: [(Int, Int, Float)]) -> [[Double]] {
        var columns = (0..<3).map { i in (0..<n).map { $0 == i ? 1.0 : 0.0 } }
        for (i, j, angle) in turns where i < n && j < n {
            let cs = cos(Double(angle)), sn = sin(Double(angle))
            for k in 0..<3 { let x = columns[k][i], y = columns[k][j]; columns[k][i] = cs * x - sn * y; columns[k][j] = sn * x + cs * y }
        }
        return columns
    }

    /// The way into a marched node: 3 rows of 4, scale, container, step.
    private static let placedWords = 15
    private static func placed(_ p: Placement, container: Float, step: Float) -> [Float] {
        let turn = simd_double3x3(simd_quatd(p.rotation).inverse) * (1 / Double(p.scale)), shift = -(turn * SIMD3<Double>(p.position))
        return (0..<3).flatMap { r in [turn[0][r], turn[1][r], turn[2][r], shift[r]].map(Float.init) } + [p.scale, container, step]
    }

    /// One node's numbers, in the order its shader reads them. Anything that is the same for every
    /// pixel is worked out here, in double precision.
    static func pack(_ node: Node) -> [Float] {
        guard node.transforms.isEmpty else {
            var plain = node; plain.transforms = []; plain.placement = Placement()
            var step: Float = 1, inner = pack(plain)
            if case .formula(let f) = node.content { step = f.step; inner = f.values }
            return placed(node.placement, container: node.ball, step: step) + node.transforms.merged.flatMap { $0.map.packed(amount: $0.amount).words } + inner
        }
        let scale = Double(node.placement.scale), back = simd_double3x3(simd_quatd(node.placement.rotation).inverse)
        let position = SIMD3<Double>(node.placement.position)
        // World to node: q = R⁻¹ (p - position) / scale.
        let turn = back * (1 / scale), shift = -(turn * position)
        switch node.content {
        case .solid(let s):
            // Each face goes through the slice and the placement, and arrives as a plane in the scene:
            // a unit normal and a height. A face the slice runs along keeps its sign as a height.
            let columns = slice(s.dimension, s.sliceTurns)
            // First, the ball around it: where the slice comes nearest to its centre, and how much of the ball
            // is left there. A negative square means the slice passes it by.
            let offset = (0..<s.dimension).map { $0 >= 3 && $0 - 3 < s.sliceOffset.count ? Double(s.sliceOffset[$0 - 3]) : 0 }
            let near = -SIMD3((0..<3).map { k in zip(columns[k], offset).reduce(0) { $0 + $1.0 * $1.1 } })
            let left = s.reach * s.reach - offset.reduce(0) { $0 + $1 * $1 } + simd_length_squared(near)
            let centre = position + simd_double3x3(simd_quatd(node.placement.rotation)) * near * scale
            let ball = [centre.x, centre.y, centre.z, left * scale * scale * 1.0001].map(Float.init)
            return ball + s.normals.flatMap { n -> [Float] in
                let across = SIMD3((0..<3).map { k in zip(columns[k], n).reduce(0) { $0 + $1.0 * $1.1 } })
                let extra = zip(s.sliceOffset, n.dropFirst(3)).reduce(0) { $0 + Double($1.0) * $1.1 }
                let l = SIMD3(simd_dot(across, turn[0]), simd_dot(across, turn[1]), simd_dot(across, turn[2]))
                let height = 1 - extra - simd_dot(across, shift), size = simd_length(l)
                return size > 1e-9 ? [l.x / size, l.y / size, l.z / size, height / size].map(Float.init) : [0, 0, 0, height >= 0 ? 1 : -1]
            }
        case .formula(let f):
            return placed(node.placement, container: f.container, step: f.step) + f.values
        case .polytopeRepeat(let r):
            return ([scale] + rows(r.dimension, slice(r.dimension, r.sliceTurns), r.sliceOffset, turn, shift) + (r.isCornerCubes ? r.cornerWords() : r.words())).map(Float.init)
        case .cubeRepeat(let c):
            // The slice, with the placement already merged into it (law: ray_affine).
            let columns = slice(c.dimension, c.sliceTurns)
            let words = [scale, Double(c.site), Double(c.ratio)] + rows(c.dimension, columns, c.sliceOffset, turn, shift)
            return (words + containers(c)).map(Float.init)
        }
    }
}

private extension Node {
    /// A solid repeat behind mirrors and similarities can be solved piece by piece. (folded_solve)
    var canBeSolvedThroughFolds: Bool { if case .polytopeRepeat = content { !transforms.isEmpty && transforms.allSatisfy(\.map.keepsRaysStraight) } else { false } }
    /// What a node with transforms is cut to.
    var ball: Float {
        let own: Double
        switch content {
        case .formula(let f): return f.container
        case .solid(let s): own = s.reach
        case .cubeRepeat(let c): own = SceneCompiler.containers(c)[0]
        case .polytopeRepeat(let r): own = r.containers[0]
        }
        // The shape's own container, seen back through the transforms. A little more, for rounding.
        let whole = transforms.reversed().reduce(Optional(Float(own))) { r, t in r.flatMap { t.map.container(before: $0, amount: t.amount) } }
        return min(reach, whole.map { 1.001 * $0 } ?? reach)
    }
}

private extension simd_quatd {
    init(_ q: simd_quatf) { self.init(ix: Double(q.imag.x), iy: Double(q.imag.y), iz: Double(q.imag.z), r: Double(q.real)) }
}
