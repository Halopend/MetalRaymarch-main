//
//  PrimitiveRepeat.swift
//  Threshold
//
//  A self-similar repeat of the base primitive: smaller copies are placed on
//  the corners, edges or faces of a polytope, then smaller copies on those.
//
//  One value describes one repeat completely, and a scene stores a list of
//  them. The renderer draws the first today; the list, the stable `id` and the
//  tolerant decoder leave room for stacking repeats and for further rules.
//

import Foundation
import simd

/// Where copies go: a regular polyhedron, or a flat regular polygon.
enum RepeatPolytope: String, Codable, CaseIterable, Identifiable, Sendable {
    case tetrahedron, cube, octahedron, dodecahedron, icosahedron, polygon

    var id: String { rawValue }

    /// Schläfli symbol {p, q}. A polygon is the flat {sides, 2}.
    func schlafli(sides: Int) -> (p: Int, q: Int) {
        switch self {
        case .tetrahedron: return (3, 3)
        case .cube: return (4, 3)
        case .octahedron: return (3, 4)
        case .dodecahedron: return (5, 3)
        case .icosahedron: return (3, 5)
        case .polygon: return (sides, 2)
        }
    }

    /// Passes over the three mirrors that bring any point into the first
    /// chamber. `PrimitiveRepeatTests` folds points from every chamber.
    func foldPasses(sides: Int) -> Int {
        switch self {
        case .tetrahedron, .cube, .octahedron: return 3
        case .dodecahedron, .icosahedron: return 5
        case .polygon: return (sides + 1) / 2
        }
    }
}

enum RepeatPosition: String, Codable, CaseIterable, Identifiable, Sendable {
    case corners, edges, faces

    var id: String { rawValue }
    var index: Int { self == .corners ? 0 : self == .edges ? 1 : 2 }
}

struct PrimitiveRepeat: Codable, Equatable, Identifiable, Sendable {
    static let maximumCount = Int(kMaxPrimitiveRepeats)

    static let sidesRange = 3...8
    static let sizeRange: ClosedRange<Float> = 0.1...0.7
    static let gapRange: ClosedRange<Float> = -0.6...0.6
    static let levelsRange: ClosedRange<Float> = 0...8
    static let turnRange: ClosedRange<Float> = -180...180
    static let tiltRange: ClosedRange<Float> = -90...90
    static let blendRange: ClosedRange<Float> = 0...0.5

    var id = UUID()
    var isEnabled = true
    var polytope = RepeatPolytope.cube
    /// Used by `.polygon`, and kept while another polytope is selected.
    var sides = 6
    var position = RepeatPosition.faces
    /// Each copy's size as a fraction of the shape it grows from.
    var size: Float = 0.45
    /// 0 touches; below 0 overlaps. A fraction of the touching distance.
    var gap: Float = 0
    /// Degrees, around the direction a copy grows in.
    var turn: Float = 0
    /// Degrees, away from that direction.
    var tilt: Float = 0
    /// Rounds of copies. Between whole numbers the newest copies are part grown.
    var levels: Float = 5
    /// First level drawn: 0 is the parent.
    var showFrom = 0
    /// Softens joins, as a fraction of each copy's scale.
    var blend: Float = 0

    init(id: UUID = UUID(), polytope: RepeatPolytope = .cube, sides: Int = 6,
         position: RepeatPosition = .faces, size: Float = 0.45, gap: Float = 0,
         turn: Float = 0, tilt: Float = 0, levels: Float = 5, showFrom: Int = 0, blend: Float = 0) {
        self.id = id
        self.polytope = polytope
        self.sides = sides
        self.position = position
        self.size = size
        self.gap = gap
        self.turn = turn
        self.tilt = tilt
        self.levels = levels
        self.showFrom = showFrom
        self.blend = blend
    }

    /// Fields absent from a file keep their defaults, so rules added later do
    /// not break scenes saved now.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let base = PrimitiveRepeat()
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? base.id
        isEnabled = try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        polytope = try c.decodeIfPresent(RepeatPolytope.self, forKey: .polytope) ?? base.polytope
        sides = try c.decodeIfPresent(Int.self, forKey: .sides) ?? base.sides
        position = try c.decodeIfPresent(RepeatPosition.self, forKey: .position) ?? base.position
        size = try c.decodeIfPresent(Float.self, forKey: .size) ?? base.size
        gap = try c.decodeIfPresent(Float.self, forKey: .gap) ?? base.gap
        turn = try c.decodeIfPresent(Float.self, forKey: .turn) ?? base.turn
        tilt = try c.decodeIfPresent(Float.self, forKey: .tilt) ?? base.tilt
        levels = try c.decodeIfPresent(Float.self, forKey: .levels) ?? base.levels
        showFrom = try c.decodeIfPresent(Int.self, forKey: .showFrom) ?? base.showFrom
        blend = try c.decodeIfPresent(Float.self, forKey: .blend) ?? base.blend
        self = sanitized
    }

    /// Every value finite and inside its range.
    var sanitized: PrimitiveRepeat {
        func fit(_ value: Float, _ range: ClosedRange<Float>, _ fallback: Float) -> Float {
            value.isFinite ? min(max(value, range.lowerBound), range.upperBound) : fallback
        }
        var r = self
        r.sides = min(max(sides, Self.sidesRange.lowerBound), Self.sidesRange.upperBound)
        r.size = fit(size, Self.sizeRange, 0.45)
        r.gap = fit(gap, Self.gapRange, 0)
        r.turn = fit(turn, Self.turnRange, 0)
        r.tilt = fit(tilt, Self.tiltRange, 0)
        r.levels = fit(levels, Self.levelsRange, 5)
        r.showFrom = min(max(showFrom, 0), Int(Self.levelsRange.upperBound))
        r.blend = fit(blend, Self.blendRange, 0)
        return r
    }

    /// The same recipe, whichever repeat holds it.
    func hasSameRecipe(as other: PrimitiveRepeat) -> Bool {
        var copy = other
        copy.id = id
        copy.isEnabled = isEnabled
        return copy == self
    }

    /// Shapes drawn, counting copies that are hidden inside others.
    var shapeCount: Double {
        let copies = Double(PolytopeFrame(self).directions(position).count)
        let last = Int(levels.rounded(.up))
        return (min(showFrom, last)...last).reduce(0) { $0 + pow(copies, Double($1)) }
    }
}

/// Array element that decodes to nil when this build cannot read it.
struct LossyPrimitiveRepeat: Decodable {
    let value: PrimitiveRepeat?
    init(from decoder: Decoder) throws { value = try? PrimitiveRepeat(from: decoder) }
}

// MARK: - Polytope

/// One corner, edge middle and face centre that meet, as unit directions. The
/// three planes through the origin that contain two of them each are mirrors,
/// and reflecting in those generates every other corner, edge and face.
/// Solids are oriented like the primitives of the same name.
struct PolytopeFrame: Sendable {
    /// Corner, edge middle, face centre.
    let points: [SIMD3<Float>]
    /// Mirror i faces `points[i]` and contains the other two.
    let mirrors: [SIMD3<Float>]
    let isFlat: Bool

    init(_ r: PrimitiveRepeat) { self.init(r.polytope, sides: r.sides) }

    init(_ polytope: RepeatPolytope, sides: Int) {
        typealias V = SIMD3<Double>
        let phi = (1 + 5.0.squareRoot()) / 2
        let flag: [V]
        switch polytope {
        case .tetrahedron: flag = [V(1, 1, -1), V(1, 0, 0), V(1, 1, 1)]
        case .cube: flag = [V(1, 1, 1), V(1, 1, 0), V(1, 0, 0)]
        case .octahedron: flag = [V(1, 0, 0), V(1, 1, 0), V(1, 1, 1)]
        case .icosahedron: flag = [V(1, 0, phi), V(0, 0, 1), V(0, phi, 2 * phi + 1)]
        case .dodecahedron: flag = [V(0, phi, 2 * phi + 1), V(0, 0, 1), V(1, 0, phi)]
        case .polygon:
            let half = Double.pi / Double(max(sides, 3))
            flag = [V(1, 0, 0), V(cos(half), 0, sin(half)), V(0, 1, 0)]
        }
        let w = flag.map { simd_normalize($0) }
        points = w.map { SIMD3<Float>($0) }
        mirrors = (0..<3).map { i in
            let n = simd_normalize(simd_cross(w[(i + 1) % 3], w[(i + 2) % 3]))
            return SIMD3<Float>(simd_dot(n, w[i]) < 0 ? -n : n)
        }
        isFlat = polytope == .polygon
    }

    /// Every corner, edge middle or face centre, as unit directions.
    func directions(_ position: RepeatPosition) -> [SIMD3<Float>] {
        var found = [points[position.index]]
        var next = 0
        while next < found.count {
            for mirror in mirrors {
                let image = found[next] - 2 * simd_dot(found[next], mirror) * mirror
                if !found.contains(where: { simd_distance($0, image) < 1e-3 }) { found.append(image) }
            }
            next += 1
        }
        return found
    }

    /// How far a position lies from the centre when corners are at 1. A flat
    /// polygon has no solid face there; 0 says so.
    func radius(_ position: RepeatPosition) -> Float {
        position == .faces && isFlat ? 0 : simd_dot(points[0], points[position.index])
    }

    /// Pairs of indices into `directions(.corners)`.
    func edges(corners: [SIMD3<Float>]) -> [(Int, Int)] {
        // An edge middle is as close to its two corners as any corner gets.
        let reach = simd_distance(points[0], points[1] * radius(.edges)) * 2.02
        var pairs: [(Int, Int)] = []
        for a in corners.indices {
            for b in corners.indices where b > a && simd_distance(corners[a], corners[b]) < reach {
                pairs.append((a, b))
            }
        }
        return pairs
    }
}

// MARK: - Primitive extents

extension FractalPrimitiveKind {
    /// Repeating needs a shape that ends somewhere and whose shader value is a
    /// real distance. Slab, cross, gyroid and Schwarz P go on forever; the
    /// Bulb Seed's value is a distance only after Mandelbulb Steps.
    var canRepeat: Bool {
        switch self {
        case .slab, .infiniteCross, .gyroid, .schwarzP, .mandelbulbSeed: return false
        default: return true
        }
    }

    /// Distance from the centre at which a copy touches this shape along the
    /// unit direction `u`: where the surface is, or for the shapes with a hole
    /// how far they reach, since the hole has no surface to touch.
    /// `a` and `b` are the shader's params[1] and params[2].
    func contactExtent(along u: SIMD3<Float>, _ rawA: Float, _ rawB: Float) -> Float {
        let a = max(rawA, 0.001)
        let b = max(rawB, 0.001)
        let q = simd_abs(u)
        let largest = q.max()
        let sum = q.sum()
        let flat = (u.x * u.x + u.z * u.z).squareRoot()
        func ratio(_ top: Float, _ bottom: Float) -> Float { bottom > 1e-6 ? top / bottom : .infinity }

        switch self {
        case .box:
            // Rounded box: convex, so the crossing between the inscribed ball
            // and the sharp corner is unique.
            let radius = min(max(rawB, 0), a)
            guard radius > 0 else { return a / largest }
            var inside = a, outside = a / largest
            for _ in 0..<24 {
                let t = 0.5 * (inside + outside)
                let d = simd_length(simd_max(q * t - (a - radius), .zero)) - radius
                if d < 0 { inside = t } else { outside = t }
            }
            return inside
        case .torus: return a * flat + b
        case .boxFrame: return a * sum
        case .link: return a * ((u.x * u.x + u.y * u.y).squareRoot() + q.y) + b
        case .octahedron: return a / sum
        case .capsule:
            let side = ratio(b, flat)
            return q.y * side <= a ? side : a * q.y + max(b * b - a * a * flat * flat, 0).squareRoot()
        case .cylinder: return min(ratio(a, q.y), ratio(b, flat))
        case .cone:
            return min(ratio(a * b, 2 * a * flat + b * u.y), ratio(a, -u.y))
        case .hexagonalPrism:
            return min(ratio(a, q.y), ratio(b, max(q.x * 0.86602540378 + q.z * 0.5, q.z)))
        case .pyramid:
            return min(ratio(0.5 * a * b, a * max(q.x, q.z) + b * u.y), ratio(0.5 * a, -u.y))
        case .tetrahedron: return a / Self.tetrahedronGauge(u)
        case .stellatedOctahedron:
            return a / min(Self.tetrahedronGauge(u), Self.tetrahedronGauge(-u))
        case .icosahedron, .dodecahedron:
            let phi: Float = 1.618033988749895, unit: Float = 0.5257311121191336
            let gauge = self == .icosahedron
                ? max(sum * 0.5773502691896258, max(q.y + phi * q.z, max(q.x + phi * q.y, phi * q.x + q.z)) * unit)
                : max(phi * q.x + q.y, max(q.x + phi * q.z, phi * q.y + q.z)) * unit
            return a * 0.85065080835204 / gauge
        case .ellipsoid: return 1 / simd_length(u / SIMD3(a, b, a))
        case .superquadric:
            let n = min(max(b, 1), 8)
            let scaled = q / largest
            let total = powf(scaled.x, n) + powf(scaled.y, n) + powf(scaled.z, n)
            return a / (largest * powf(total, 1 / n))
        case .cuboctahedron: return min(a * 0.70710678118 / largest, a * 1.41421356237 / sum)
        case .rhombicDodecahedron: return a / (sum - q.min())
        case .sphere, .mandelboxSeed: return a
        case .slab, .infiniteCross, .gyroid, .schwarzP, .mandelbulbSeed: return a
        }
    }

    private static func tetrahedronGauge(_ u: SIMD3<Float>) -> Float {
        max(max(u.x + u.y + u.z, u.x - u.y - u.z), max(-u.x + u.y - u.z, -u.x - u.y + u.z))
    }

    /// Radius of a centred ball that holds the whole shape. An overestimate
    /// only makes the shader look at a level it could have skipped.
    func boundingRadius(_ rawA: Float, _ rawB: Float) -> Float {
        let a = max(rawA, 0.001)
        let b = max(rawB, 0.001)
        switch self {
        case .box, .boxFrame, .superquadric, .stellatedOctahedron, .tetrahedron: return a * 1.7320509
        case .torus, .capsule: return a + b
        case .link: return 2 * a + b
        case .cylinder, .cone: return (a * a + b * b).squareRoot()
        case .hexagonalPrism: return (a * a + b * b * 1.3333334).squareRoot()
        case .pyramid: return (0.25 * a * a + 2 * b * b).squareRoot()
        case .icosahedron, .dodecahedron: return a * 1.1
        case .ellipsoid: return max(a, b)
        default: return a
        }
    }
}

// MARK: - GPU record

extension PrimitiveRepeat {
    /// The recipe worked out for one primitive, or nil when it draws nothing
    /// different: switched off, or a shape that cannot repeat.
    ///
    /// Copies sit at `centre` in the first chamber. The shader folds a point
    /// there, applies `p = turn · (p − centre) / size`, and measures the same
    /// primitive again, once per level. The fold never stretches a distance,
    /// so no measurement can step past a surface.
    func gpuRecord(for formula: FormulaParams, showOutline: Bool = false) -> Primitive3DRepeatGPU? {
        guard isEnabled,
              let kind = FractalPrimitiveKind(rawSelector: FormulaCatalog.getParam(formula, index: 0)),
              kind.canRepeat else { return nil }
        let r = sanitized
        let a = FormulaCatalog.getParam(formula, index: 1)
        let b = FormulaCatalog.getParam(formula, index: 2)
        guard a.isFinite, b.isFinite else { return nil }

        let frame = PolytopeFrame(r)
        let u = frame.points[r.position.index]
        // Tilt leans toward a mirror's side, about that mirror's normal.
        let tiltAxis = frame.mirrors[r.position == .corners ? 1 : 0]
        let turn = simd_quatf(angle: r.tilt * .pi / 180, axis: tiltAxis)
            * simd_quatf(angle: r.turn * .pi / 180, axis: u)
        // The side of the turned copy that faces its parent.
        let contact = kind.contactExtent(along: u, a, b)
            + r.size * kind.contactExtent(along: turn.act(-u), a, b)
        let distance = contact * (1 + r.gap)
        let centre = u * distance
        // The furthest point after k levels is a weighted mean of these two.
        let reach = max(kind.boundingRadius(a, b), distance / (1 - r.size))
        let step = simd_float3x3(turn) * (1 / r.size)
        let radius = frame.radius(r.position)
        let outline = showOutline ? distance / (radius > 0 ? radius : 0.45) : 0

        var gpu = Primitive3DRepeatGPU()
        gpu.mirror0 = SIMD4(frame.mirrors[0], r.size)
        gpu.mirror1 = SIMD4(frame.mirrors[1], r.levels)
        gpu.mirror2 = SIMD4(frame.mirrors[2], Float(min(r.showFrom, Int(r.levels.rounded(.up)))))
        gpu.centre = SIMD4(centre, r.blend)
        gpu.step0 = SIMD4(step.columns.0, reach)
        gpu.step1 = SIMD4(step.columns.1, Float(r.polytope.foldPasses(sides: r.sides)))
        gpu.step2 = SIMD4(step.columns.2, outline)
        return gpu
    }
}
