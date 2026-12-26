import Foundation
import simd

/// The mirror group of a regular polytope. Its walls bound one chamber; folding by them brings every
/// point there (foldAll_iterate_chamber, groups_closed).
public enum MirrorGroup: String, CaseIterable, Sendable {
    case tetrahedron, cube, icosahedron
    case tesseract, demitesseract, cell24, cell120

    public var dimension: Int { switch self { case .tetrahedron, .cube, .icosahedron: 3; default: 4 } }
    public static func all(in dimension: Int) -> [MirrorGroup] { allCases.filter { $0.dimension == dimension } }

    /// Unit normals, pointing into the chamber: the lists of Proofs/ThresholdProofs/FoldLists.lean.
    var walls: [[Double]] {
        let phi = (1 + 5.0.squareRoot()) / 2
        let lists: [[Double]] = switch self {
        case .tetrahedron: [[0, 1, -1], [1, -1, 0], [0, 1, 1]]
        case .cube: [[0, 0, 1], [0, 1, -1], [1, -1, 0]]
        case .icosahedron: [[phi - 1, -phi, 1], [1 - phi, phi, 1], [1, 1 - phi, -phi]]
        case .tesseract: [[0, 0, 0, 1], [0, 0, 1, -1], [0, 1, -1, 0], [1, -1, 0, 0]]
        case .demitesseract: [[0, 0, 1, -1], [0, 0, 1, 1], [0, 1, -1, 0], [1, -1, 0, 0]]
        case .cell24: [[0, 0, 0, 2], [0, 0, 2, -2], [1, -1, -1, -1], [0, 2, -2, 0]]
        case .cell120: [[0, 1 - phi, 1, phi], [phi - 1, -1, 0, -phi], [0, 1, -phi, 1 - phi], [1 - phi, phi, 1, 0]]
        }
        return lists.map { v in let l = v.reduce(0) { $0 + $1 * $1 }.squareRoot(); return v.map { $0 / l } }
    }

    /// Its place in the shaders' lists, from 1. 0 there means that it is read from the level's numbers.
    var number: Int { 1 + Self.allCases.firstIndex(of: self)! }

    /// Another chamber of the group, two of whose walls are at right angles to an axis. Dropping signs is folding there,
    /// so few folds are left. (any_route)
    var uprightWalls: [[Double]]? {
        let phi = (1 + 5.0.squareRoot()) / 2
        switch self {
        case .icosahedron: return [[0, 1, 0], [-phi / 2, -0.5, (phi - 1) / 2], [1, 0, 0]]
        case .cell120: return [[-0.5, -phi / 2, 0, (phi - 1) / 2], [1, 0, 0, 0], [0, 1, 0, 0], [-0.5, 0, (phi - 1) / 2, -phi / 2]]
        default: return nil
        }
    }
    /// The group's own motion, by rows, that brings that chamber to the one of `walls`: it takes wall to wall.
    var fromUpright: [[Double]]? {
        guard let upright = uprightWalls else { return nil }
        func matrix(_ w: [[Double]]) -> simd_double4x4 { simd_double4x4(columns: { let c = (0..<4).map { k in k < w.count ? SIMD4(w[k][0], w[k][1], w[k][2], dimension == 4 ? w[k][3] : 0) : SIMD4<Double>(0, 0, 0, 1) }; return (c[0], c[1], c[2], c[3]) }()) }
        let m = matrix(walls) * matrix(upright).inverse
        return (0..<dimension).map { i in (0..<dimension).map { j in m[j][i] } }
    }

    /// The corners of the chamber, as unit directions: corner `i` is on every wall but `i`. Copies sit
    /// on them, and solids have their faces towards them. In 3D they are what one calls the
    /// corners, edges and faces of the polytope.
    public var corners: [[Double]] {
        let w = walls, n = dimension
        return (0..<n).map { i in
            // The direction at right angles to the other walls: project a start vector off each of them.
            var basis: [[Double]] = []
            for (j, wall) in w.enumerated() where j != i {
                var v = wall
                for b in basis { let k = dot(v, b); v = zip(v, b).map { $0 - k * $1 } }
                let l = dot(v, v).squareRoot(); basis.append(v.map { $0 / l })
            }
            var v = w[i]
            for b in basis { let k = dot(v, b); v = zip(v, b).map { $0 - k * $1 } }
            let l = dot(v, v).squareRoot(); return v.map { $0 / l }
        }
    }

    /// How many places corner `i` is carried to: the copies of a level, or the faces of a solid.
    public func count(corner i: Int) -> Int { Self.counts[self]![i] }
    private static let counts: [MirrorGroup: [Int]] = Dictionary(uniqueKeysWithValues: allCases.map { g in
        (g, g.corners.map { start in
            func key(_ v: [Double]) -> [Int] { v.map { Int(($0 * 1e5).rounded()) } }
            var seen: Set<[Int]> = [key(start)], todo = [start]
            while let v = todo.popLast() {
                for w in g.walls { let k = dot(v, w), image = zip(v, w).map { $0 - 2 * k * $1 }; if seen.insert(key(image)).inserted { todo.append(image) } }
            }
            return seen.count
        })
    })
}

func dot(_ a: [Double], _ b: [Double]) -> Double { zip(a, b).reduce(0) { $0 + $1.0 * $1.1 } }

/// Shapes nested on the sites of polytopes, a polytope of its own for every level, turned as it likes.
/// Solved by walking from chamber to chamber (Turn.lean). Only the dimension and the number of levels
/// are structure; polytopes, sites, turns and shapes are values.
public struct PolytopeRepeat: Sendable {
    /// A ball, the solid whose faces look at one corner of the chamber, or nothing: later levels still
    /// grow on a level that is not drawn.
    public enum Shape: Hashable, Sendable { case ball, solid(corner: Int), none }
    public struct Level: Sendable {
        public var group: MirrorGroup
        /// Which corner of the chamber the copies sit on.
        public var corner: Int
        /// From the parent's centre, in parent sizes.
        public var distance: Float
        public var ratio: Float
        /// About the line to the site, in radians.
        public var turn: Float
        /// Then away from that line, towards the next corner of the chamber, in radians.
        public var tilt: Float
        /// The shape of the copies.
        public var shape: Shape
        public init(group: MirrorGroup, corner: Int, distance: Float = 1.2, ratio: Float = 0.4, turn: Float = 0, tilt: Float = 0, shape: Shape = .ball) {
            self.group = group; self.corner = corner; self.distance = distance; self.ratio = ratio; self.turn = turn; self.tilt = tilt; self.shape = shape
        }
    }
    /// The shape in the middle. A solid takes its faces from the first level's polytope.
    public var shape: Shape
    public var levels: [Level]
    public var sliceTurns: [(Int, Int, Float)]
    public var sliceOffset: [Float]
    public var dimension: Int { levels.first?.group.dimension ?? 3 }
    public init(shape: Shape = .ball, levels: [Level], sliceTurns: [(Int, Int, Float)] = [], sliceOffset: [Float] = []) {
        precondition(Set(levels.map(\.group.dimension)).count <= 1, "every level has the same dimension")
        self.shape = shape; self.levels = levels; self.sliceTurns = sliceTurns; self.sliceOffset = sliceOffset
    }

    /// The frame of level `k` folds by the polytope of the copies that sit on it; the last by its own.
    func group(ofFrame k: Int) -> MirrorGroup { levels.isEmpty ? .cube : levels[min(k, levels.count - 1)].group }
    func shape(ofFrame k: Int) -> Shape { k == 0 ? shape : levels[k - 1].shape }

    /// In the chamber a solid is one plane: its direction, and a height that makes the solid fit a ball
    /// of radius 1. Height 0 stands for the ball, and -1 for nothing.
    func plane(ofFrame k: Int) -> (normal: [Double], height: Double) {
        let corners = group(ofFrame: k).corners
        guard case .solid(let c) = shape(ofFrame: k) else { return (corners[0], shape(ofFrame: k) == .none ? -1 : 0) }
        let u = corners[min(c, corners.count - 1)]
        return (u, corners.map { dot($0, u) }.min()!)
    }
    /// From the last level back. (level_subset, turned_subset_ball)
    var containers: [Double] {
        var around = [Double](repeating: 1, count: levels.count + 1)
        for k in stride(from: levels.count - 1, through: 0, by: -1) { around[k] = max(1, Double(levels[k].distance) + Double(levels[k].ratio) * around[k + 1]) }
        return around
    }
    /// The turn of level `k` and then its tilt, undone, by rows. Any rotation will do for the walk. (turned_ray_mem)
    func turnBack(_ k: Int) -> [[Double]] {
        let n = dimension, level = levels[k], corners = level.group.corners, site = corners[level.corner % n]
        /// `v` at right angles to `others`, with length 1, or nil if little of it is left.
        func across(_ v: [Double], _ others: [[Double]]) -> [Double]? {
            var v = v; for b in others { let m = dot(v, b); v = zip(v, b).map { $0 - m * $1 } }
            let l = dot(v, v).squareRoot(); return l > 0.1 ? v.map { $0 / l } : nil
        }
        /// Turns from `b` towards `a`, by rows.
        func rotation(_ a: [Double], _ b: [Double], _ angle: Float) -> [[Double]] {
            let c = cos(Double(angle)), s = sin(Double(angle))
            return (0..<n).map { i in (0..<n).map { j in (i == j ? 1 : 0) + (c - 1) * (a[i] * a[j] + b[i] * b[j]) + s * (a[i] * b[j] - b[i] * a[j]) } }
        }
        var plane: [[Double]] = []   // the first at right angles to the site
        for i in 0..<n where plane.count < 2 { if let v = across((0..<n).map { $0 == i ? 1 : 0 }, [site] + plane) { plane.append(v) } }
        let turned = rotation(plane[0], plane[1], level.turn)
        guard level.tilt != 0, let lean = across(corners[(level.corner + 1) % n], [site]) else { return turned }
        let tilted = rotation(site, lean, level.tilt)
        return turned.map { row in (0..<n).map { j in (0..<n).reduce(0) { $0 + row[$1] * tilted[$1][j] } } }
    }
    /// How far out the copies of level `k` just touch what they sit on, in parent sizes. A shape not drawn counts as a ball.
    public func touching(_ k: Int) -> Float {
        func reach(_ frame: Int, _ direction: [Double]) -> Double {
            let plane = plane(ofFrame: frame), walls = group(ofFrame: frame).walls; guard plane.height > 0 else { return 1 }
            var u = direction, moved = true   // its face there is the one of the chamber `direction` folds to
            while moved { moved = false; for w in walls { let a = dot(u, w); if a < -1e-12 { u = zip(u, w).map { $0 - 2 * a * $1 }; moved = true } } }
            return plane.height / dot(u, plane.normal)
        }
        let site = levels[k].group.corners[levels[k].corner % dimension]
        return Float(reach(k, site) + Double(levels[k].ratio) * reach(k + 1, turnBack(k).map { -dot($0, site) }))
    }

    /// Whether it is unturned cubes on the corners of cubes, all the way down: a much shorter walk, with its own words.
    var isCornerCubes: Bool {
        guard let g = levels.first?.group, g == .cube || g == .tesseract else { return false }
        func isCube(_ s: Shape) -> Bool { if case .solid(let c) = s { g.count(corner: c % dimension) == 2 * dimension } else { s == .none } }
        return isCube(shape) && levels.allSatisfy { $0.group == g && $0.turn == 0 && $0.tilt == 0 && isCube($0.shape) && g.count(corner: $0.corner % dimension) == 1 << dimension }
    }
    /// For each level half its cube's edge, half its container's, and where its copies sit along each axis.
    func cornerWords() -> [Double] {
        let half = 1 / Double(dimension).squareRoot()   // it fits a ball of radius 1
        var sizes = [1.0]; for l in levels { sizes.append(sizes.last! * Double(l.ratio)) }
        var around = [half * sizes.last!]   // from the last level back (level_subset_seminorm)
        for k in levels.indices.reversed() { around.insert(max(half * sizes[k], half * Double(levels[k].distance) * sizes[k] + around[0]), at: 0) }
        return sizes.indices.flatMap { k in [shape(ofFrame: k) == .none ? -1 : half * sizes[k], around[k], k < levels.count ? half * Double(levels[k].distance) * sizes[k] : 0] }
    }

    /// Words after the slice's rows. For each frame: its walls, its plane and its container. Then for each
    /// level: its site, its turn undone, and its ratio.
    func words() -> [Double] {
        let around = containers
        var words: [Double] = []
        for k in 0...levels.count {
            let plane = plane(ofFrame: k)
            words += group(ofFrame: k).walls.flatMap { $0 } + plane.normal + [plane.height, around[k]]
        }
        for (k, level) in levels.enumerated() {
            words += level.group.corners[level.corner % dimension].map { $0 * Double(level.distance) } + turnBack(k).flatMap { $0 } + [Double(level.ratio)]
        }
        return words
    }
}
