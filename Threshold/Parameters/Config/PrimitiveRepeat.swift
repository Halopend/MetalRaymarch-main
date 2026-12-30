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
//  Every round of copies is a level. The recipe's own fields describe all of
//  them, and `rules` changes single levels: another polytope, placement, shape,
//  colour, or a different way of combining with the levels before it.
//  Context/GENERATION_CORE_DERIVATIONS.md holds the math this file relies on.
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

    /// How the shader brings any point into the first chamber, as a
    /// kRepeatFold* code (derivations, section 2.1). `PrimitiveRepeatTests`
    /// folds a point from every chamber.
    func foldCode(sides: Int) -> Int32 {
        switch self {
        case .cube, .octahedron: return kRepeatFoldSort
        case .tetrahedron: return kRepeatFoldSortSigned
        case .dodecahedron, .icosahedron: return kRepeatFoldDropsX + 3 * kRepeatFoldRound
        case .polygon:
            return sides % 2 == 0
                ? kRepeatFoldDropsX + kRepeatFoldByFirst + Int32(sides / 4) * kRepeatFoldRound
                : kRepeatFoldByFirst + Int32(sides / 2) * kRepeatFoldRound
        }
    }
}

enum RepeatPosition: String, Codable, CaseIterable, Identifiable, Sendable {
    case corners, edges, faces

    var id: String { rawValue }
    var index: Int { self == .corners ? 0 : self == .edges ? 1 : 2 }
}

/// What a level does with its copies.
enum RepeatLevelMode: String, Codable, CaseIterable, Identifiable, Sendable {
    /// Placed and drawn.
    case draw
    /// Placed, so later levels still grow on it, but not drawn.
    case hidden
    /// Removed: later levels grow on the level before it.
    case skip

    var id: String { rawValue }
}

/// How a level's copies join what the levels before it drew.
enum RepeatCombine: String, Codable, CaseIterable, Identifiable, Sendable {
    case add, subtract, intersect

    var id: String { rawValue }
}

/// A primitive for one level, in place of the scene's.
struct RepeatLevelShape: Codable, Equatable, Sendable {
    var kind: FractalPrimitiveKind
    /// The shader's params[1] and params[2].
    var a: Float
    var b: Float

    init(kind: FractalPrimitiveKind, a: Float, b: Float) {
        self.kind = kind
        self.a = a
        self.b = b
    }

    /// The kind at the dimensions it has when picked as the scene's primitive.
    init(_ kind: FractalPrimitiveKind) {
        let bundled = kind.bundledFormulaParams
        self.init(kind: kind, a: bundled.params.1, b: bundled.params.2)
    }

    private enum CodingKeys: String, CodingKey { case kind, a, b }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        guard let kind = FractalPrimitiveKind(rawValue: try c.decode(String.self, forKey: .kind)) else {
            throw DecodingError.dataCorruptedError(forKey: .kind, in: c, debugDescription: "Unknown primitive")
        }
        self.init(kind)
        if let a = try? c.decodeIfPresent(Float.self, forKey: .a) { self.a = a }
        if let b = try? c.decodeIfPresent(Float.self, forKey: .b) { self.b = b }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(kind.rawValue, forKey: .kind)
        try c.encode(a, forKey: .a)
        try c.encode(b, forKey: .b)
    }

    /// Dimensions finite and inside the kind's own ranges, or nil for a kind
    /// that cannot repeat.
    var sanitized: RepeatLevelShape? {
        guard kind.canRepeat else { return nil }
        let bundled = RepeatLevelShape(kind)
        func fit(_ value: Float, slot: Int, _ fallback: Float) -> Float {
            // A slot the kind does not read keeps the value the shader expects there.
            guard let range = kind.dimensions.first(where: { $0.index == slot })?.range else { return fallback }
            return value.isFinite ? min(max(value, range.lowerBound), range.upperBound) : fallback
        }
        return RepeatLevelShape(kind: kind, a: fit(a, slot: 1, bundled.a), b: fit(b, slot: 2, bundled.b))
    }
}

/// What one level does differently from the recipe. nil takes the recipe's
/// value; a rule with nothing set changes nothing.
struct RepeatLevelRule: Codable, Equatable, Sendable {
    var mode = RepeatLevelMode.draw
    /// nil adds.
    var combine: RepeatCombine?
    var polytope: RepeatPolytope?
    var sides: Int?
    var position: RepeatPosition?
    var size: Float?
    var gap: Float?
    var turn: Float?
    var tilt: Float?
    var blend: Float?
    /// nil is the scene's primitive.
    var shape: RepeatLevelShape?
    /// Place on the scene's gradient, 0 to 1. nil colours by level number.
    var colour: Float?
    /// A color of its own, in place of the gradient's: red, green and blue, 0 to 1.
    var ownColour: SIMD3<Float>?

    static let colourRange: ClosedRange<Float> = 0...1

    init(mode: RepeatLevelMode = .draw, combine: RepeatCombine? = nil, polytope: RepeatPolytope? = nil,
         sides: Int? = nil, position: RepeatPosition? = nil, size: Float? = nil, gap: Float? = nil,
         turn: Float? = nil, tilt: Float? = nil, blend: Float? = nil, shape: RepeatLevelShape? = nil,
         colour: Float? = nil, ownColour: SIMD3<Float>? = nil) {
        self.mode = mode
        self.combine = combine
        self.polytope = polytope
        self.sides = sides
        self.position = position
        self.size = size
        self.gap = gap
        self.turn = turn
        self.tilt = tilt
        self.blend = blend
        self.shape = shape
        self.colour = colour
        self.ownColour = ownColour
    }

    /// What the shader gets: a place on the gradient below 1, or from 2 up a color of its own, a byte for each channel.
    var packedColour: Float? {
        guard let own = ownColour else { return colour }
        let c = (simd_clamp(own, .zero, .one) * 255).rounded(.toNearestOrAwayFromZero)
        return 2 + c.x * 65536 + c.y * 256 + c.z
    }

    var isDefault: Bool { self == RepeatLevelRule() }

    private enum CodingKeys: String, CodingKey {
        case mode, combine, polytope, sides, position, size, gap, turn, tilt, blend, shape, colour, ownColour
    }

    /// Never throws: a rule this build cannot read in full keeps what it can
    /// read, and the rest behaves as if it had not been set.
    init(from decoder: Decoder) {
        guard let c = try? decoder.container(keyedBy: CodingKeys.self) else { return }
        func choice<T: RawRepresentable>(_ key: CodingKeys) -> T? where T.RawValue == String {
            (try? c.decodeIfPresent(String.self, forKey: key)).flatMap { T(rawValue: $0) }
        }
        func number(_ key: CodingKeys) -> Float? {
            (try? c.decodeIfPresent(Float.self, forKey: key)).flatMap { $0.isFinite ? $0 : nil }
        }
        mode = choice(.mode) ?? .draw
        combine = choice(.combine)
        polytope = choice(.polytope)
        sides = try? c.decodeIfPresent(Int.self, forKey: .sides)
        position = choice(.position)
        size = number(.size)
        gap = number(.gap)
        turn = number(.turn)
        tilt = number(.tilt)
        blend = number(.blend)
        shape = try? c.decodeIfPresent(RepeatLevelShape.self, forKey: .shape)
        colour = number(.colour)
        ownColour = (try? c.decodeIfPresent([Float].self, forKey: .ownColour)).flatMap { $0.count == 3 ? SIMD3($0[0], $0[1], $0[2]) : nil }
        self = sanitized
    }

    /// Only what differs from the default rule is written.
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        if mode != .draw { try c.encode(mode, forKey: .mode) }
        try c.encodeIfPresent(combine, forKey: .combine)
        try c.encodeIfPresent(polytope, forKey: .polytope)
        try c.encodeIfPresent(sides, forKey: .sides)
        try c.encodeIfPresent(position, forKey: .position)
        try c.encodeIfPresent(size, forKey: .size)
        try c.encodeIfPresent(gap, forKey: .gap)
        try c.encodeIfPresent(turn, forKey: .turn)
        try c.encodeIfPresent(tilt, forKey: .tilt)
        try c.encodeIfPresent(blend, forKey: .blend)
        try c.encodeIfPresent(shape, forKey: .shape)
        try c.encodeIfPresent(colour, forKey: .colour)
        try c.encodeIfPresent(ownColour.map { [$0.x, $0.y, $0.z] }, forKey: .ownColour)
    }

    /// Every value that is set is finite and inside the recipe's range for it.
    /// A value that is not a number goes back to the recipe's.
    var sanitized: RepeatLevelRule {
        func fit(_ value: Float?, _ range: ClosedRange<Float>) -> Float? {
            guard let value, value.isFinite else { return nil }
            return min(max(value, range.lowerBound), range.upperBound)
        }
        var r = self
        r.sides = sides.map { min(max($0, PrimitiveRepeat.sidesRange.lowerBound), PrimitiveRepeat.sidesRange.upperBound) }
        r.size = fit(size, PrimitiveRepeat.sizeRange)
        r.gap = fit(gap, PrimitiveRepeat.gapRange)
        r.turn = fit(turn, PrimitiveRepeat.turnRange)
        r.tilt = fit(tilt, PrimitiveRepeat.tiltRange)
        r.blend = fit(blend, PrimitiveRepeat.blendRange)
        r.shape = shape?.sanitized
        r.colour = fit(colour, Self.colourRange)
        r.ownColour = ownColour.flatMap { ($0.x + $0.y + $0.z).isFinite ? simd_clamp($0, .zero, .one) : nil }
        return r
    }
}

struct PrimitiveRepeat: Codable, Equatable, Identifiable, Sendable {
    static let maximumCount = Int(kMaxPrimitiveRepeats)
    /// Levels the shader walks after the parent.
    static let maximumLevels = Int(kMaxRepeatLevels)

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
    /// Copies go on Kepler's five nested solids in place of `polytope`, one
    /// solid per level, and the solids' edges are drawn.
    var isKepler = false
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
    /// What single levels do differently, by level number: 0 is the parent,
    /// where only `mode` and `colour` apply. A missing entry changes nothing.
    var rules: [RepeatLevelRule] = []

    init(id: UUID = UUID(), polytope: RepeatPolytope = .cube, sides: Int = 6,
         position: RepeatPosition = .faces, isKepler: Bool = false, size: Float = 0.45, gap: Float = 0,
         turn: Float = 0, tilt: Float = 0, levels: Float = 5, showFrom: Int = 0, blend: Float = 0,
         rules: [RepeatLevelRule] = []) {
        self.id = id
        self.polytope = polytope
        self.sides = sides
        self.position = position
        self.isKepler = isKepler
        self.size = size
        self.gap = gap
        self.turn = turn
        self.tilt = tilt
        self.levels = levels
        self.showFrom = showFrom
        self.blend = blend
        self.rules = rules
    }

    private enum CodingKeys: String, CodingKey {
        case id, isEnabled, polytope, sides, position, isKepler, size, gap, turn, tilt, levels, showFrom, blend, rules
    }

    /// The rule for a level, default where the recipe has none.
    func rule(_ level: Int) -> RepeatLevelRule {
        rules.indices.contains(level) ? rules[level] : RepeatLevelRule()
    }

    /// Edits one level's rule, adding default rules up to it first.
    mutating func updateRule(_ level: Int, _ mutate: (inout RepeatLevelRule) -> Void) {
        guard (0...Self.maximumLevels).contains(level) else { return }
        while rules.count <= level { rules.append(RepeatLevelRule()) }
        mutate(&rules[level])
    }

    /// Rules without the default ones after the last that changes something.
    private var trimmedRules: [RepeatLevelRule] {
        Array(rules.prefix((rules.lastIndex { !$0.isDefault } ?? -1) + 1))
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
        isKepler = try c.decodeIfPresent(Bool.self, forKey: .isKepler) ?? false
        size = try c.decodeIfPresent(Float.self, forKey: .size) ?? base.size
        gap = try c.decodeIfPresent(Float.self, forKey: .gap) ?? base.gap
        turn = try c.decodeIfPresent(Float.self, forKey: .turn) ?? base.turn
        tilt = try c.decodeIfPresent(Float.self, forKey: .tilt) ?? base.tilt
        levels = try c.decodeIfPresent(Float.self, forKey: .levels) ?? base.levels
        showFrom = try c.decodeIfPresent(Int.self, forKey: .showFrom) ?? base.showFrom
        blend = try c.decodeIfPresent(Float.self, forKey: .blend) ?? base.blend
        rules = Self.decodeRules(from: c)
        self = sanitized
    }

    /// Never throws, so no rule can cost a scene its repeat. An entry that is
    /// not a rule still holds its level's place, as the default rule.
    private static func decodeRules(from c: KeyedDecodingContainer<CodingKeys>) -> [RepeatLevelRule] {
        guard var list = try? c.nestedUnkeyedContainer(forKey: .rules) else { return [] }
        var rules: [RepeatLevelRule] = []
        while !list.isAtEnd, rules.count <= maximumLevels {
            do { rules.append(try list.decode(RepeatLevelRule?.self) ?? RepeatLevelRule()) } catch { break }
        }
        return rules
    }

    /// `rules` is written only when a level differs, so a recipe without them
    /// is saved exactly as it was before levels had rules.
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(isEnabled, forKey: .isEnabled)
        try c.encode(polytope, forKey: .polytope)
        try c.encode(sides, forKey: .sides)
        try c.encode(position, forKey: .position)
        if isKepler { try c.encode(isKepler, forKey: .isKepler) }
        try c.encode(size, forKey: .size)
        try c.encode(gap, forKey: .gap)
        try c.encode(turn, forKey: .turn)
        try c.encode(tilt, forKey: .tilt)
        try c.encode(levels, forKey: .levels)
        try c.encode(showFrom, forKey: .showFrom)
        try c.encode(blend, forKey: .blend)
        let kept = trimmedRules
        if !kept.isEmpty { try c.encode(kept, forKey: .rules) }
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
        r.levels = fit(levels, r.levelsLimits, 5)
        r.showFrom = min(max(showFrom, 0), Int(Self.levelsRange.upperBound))
        r.blend = fit(blend, Self.blendRange, 0)
        r.rules = Array(trimmedRules.prefix(Self.maximumLevels + 1)).map(\.sanitized)
        // Nothing comes before the parent, so it cannot be skipped, only hidden.
        if r.rules.first?.mode == .skip { r.rules[0].mode = .hidden }
        r.rules = r.trimmedRules
        return r
    }

    /// The same recipe, whichever repeat holds it.
    func hasSameRecipe(as other: PrimitiveRepeat) -> Bool {
        var copy = other
        copy.id = id
        copy.isEnabled = isEnabled
        copy.rules = copy.trimmedRules
        var mine = self
        mine.rules = trimmedRules
        return copy == mine
    }

    /// Shapes drawn, counting copies that are hidden inside others.
    var shapeCount: Double {
        let r = sanitized
        let last = Int(r.levels.rounded(.up))
        let first = min(r.showFrom, last)
        var total: Double = first == 0 && r.rule(0).mode == .draw ? 1 : 0
        var copies: Double = 1
        for number in stride(from: 1, through: last, by: 1) {
            let rule = r.rule(number)
            if r.isKepler {
                // Solids share one centre, so their counts add.
                let sites = PolytopeFrame(Self.keplerSolids[number - 1], sides: 6).directions(rule.position ?? r.position)
                if number >= first && rule.mode == .draw { total += Double(sites.count) }
                continue
            }
            // A hidden level still multiplies the levels after it; a skipped one does not.
            guard rule.mode != .skip else { continue }
            let frame = PolytopeFrame(rule.polytope ?? r.polytope, sides: rule.sides ?? r.sides)
            copies *= Double(frame.directions(rule.position ?? r.position).count)
            if number >= first && rule.mode == .draw { total += copies }
        }
        return total
    }
}

// MARK: - Kepler's nested solids

extension PrimitiveRepeat {
    /// Kepler's Mysterium Cosmographicum (1596), from the outside in. Saturn's
    /// sphere holds the cube, and Mercury's fits inside the octahedron.
    static let keplerSolids: [RepeatPolytope] = [.cube, .tetrahedron, .dodecahedron, .icosahedron, .octahedron]

    /// The six planet spheres, with Saturn's at 1. Solid i has its corners on
    /// sphere i and its faces touch sphere i + 1, so each step in is that
    /// solid's inner radius over its outer one.
    static let keplerSpheres: [Float] = keplerSolids.reduce(into: [1]) { spheres, solid in
        spheres.append(spheres[spheres.count - 1] * PolytopeFrame(solid, sides: 6).radius(.faces))
    }

    /// Rounds of copies the recipe can have: one per solid for Kepler's.
    var levelsLimits: ClosedRange<Float> {
        isKepler ? 0...Float(Self.keplerSolids.count) : Self.levelsRange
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
            // The icosahedron's unit face normal (0, 1, phi^2).
            let minor: Float = 0.3568220897730899, major: Float = 0.9341723589627157
            let gauge = self == .icosahedron
                ? max(sum * 0.5773502691896258, max(minor * q.y + major * q.z, max(minor * q.x + major * q.y, major * q.x + minor * q.z)))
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

    /// Whether the shader value is the true distance everywhere outside the
    /// shape. The others never exceed it (derivations, section 3.1).
    var isExactOutside: Bool {
        switch self {
        case .sphere, .mandelboxSeed, .box, .torus, .capsule, .cylinder, .cone, .link, .boxFrame: return true
        default: return false
        }
    }

    /// Whether the shader measures the shape in a few operations.
    var isCheapToMeasure: Bool {
        switch self {
        case .sphere, .mandelboxSeed, .box, .octahedron: return true
        default: return false
        }
    }

    /// A share of the way to the bounding ball that the shader value always
    /// reaches: value(p) >= share * (|p| - boundingRadius) for p outside that
    /// ball. The level walk uses it to leave out levels that are too far away
    /// to matter. 0 for a shape that cannot repeat.
    ///
    /// A true distance is at least the way to a ball around the shape, so the
    /// share is 1. A convex shape measured as the largest of its plane
    /// distances grows along a ray from the centre at least as fast as the
    /// plane the ray leaves through, which is (that plane's distance from the
    /// centre) / (where the ray leaves), so the share is the nearest plane's
    /// distance over the bounding radius. The stretched norms compare with the
    /// plain length directly.
    func farFieldFactor(_ rawA: Float, _ rawB: Float) -> Float {
        let a = max(rawA, 0.001)
        let b = max(rawB, 0.001)
        let reach = boundingRadius(rawA, rawB)
        switch self {
        case .sphere, .mandelboxSeed, .box, .torus, .capsule, .cylinder, .cone, .link, .boxFrame: return 1
        // |x| + |y| + |z| is never less than the length.
        case .octahedron: return 0.5773502
        case .hexagonalPrism: return min(a, b) / reach
        // The slanted sides are nearer the centre than the base is.
        case .pyramid: return 0.5 * a * b / ((a * a + b * b).squareRoot() * reach)
        case .tetrahedron, .stellatedOctahedron: return a * 0.5773502 / reach
        case .icosahedron, .dodecahedron: return a * 0.8506508 / reach
        case .cuboctahedron, .rhombicDodecahedron: return a * 0.7071067 / reach
        // |p / r| is at least |p| / (longest radius), times the shortest radius.
        case .ellipsoid: return min(a, b) / max(a, b)
        // An n-norm is within 3^|1/n - 1/2| of the length, on the side its divisor does not cover.
        case .superquadric: return powf(3, -abs(1 / min(max(rawB, 1), 8) - 0.5))
        case .slab, .infiniteCross, .gyroid, .schwarzP, .mandelbulbSeed: return 0
        }
    }

    /// Whether reflecting in the plane through the centre with this normal
    /// leaves the shader's shape unchanged, for any dimensions. Each answer is
    /// read off that kind's field in FractalFormulas.h.
    func isMirror(_ normal: SIMD3<Float>) -> Bool {
        let length = simd_length(normal)
        guard length.isFinite, length > 1e-6 else { return false }
        let n = normal / length
        let q = simd_abs(n)
        let tolerance: Float = 1e-4
        func isAlong(_ direction: SIMD3<Float>) -> Bool {
            simd_length(simd_cross(n, simd_normalize(direction))) < tolerance
        }
        // One of x = 0, y = 0, z = 0.
        let isAxis = q.sum() - q.max() < tolerance
        // One of the six planes that swap two axes, such as x = y or x = -y.
        let isDiagonal = q.min() < tolerance && abs(q.sum() - 2 * q.max()) < tolerance
        let holdsYAxis = q.y < tolerance
        let isLevel = q.x < tolerance && q.z < tolerance
        switch self {
        case .sphere, .mandelboxSeed:
            return true
        case .box, .boxFrame, .octahedron, .cuboctahedron, .rhombicDodecahedron, .stellatedOctahedron, .superquadric:
            return isAxis || isDiagonal
        // Its faces look along (1, 1, 1), (1, -1, -1), (-1, 1, -1), (-1, -1, 1).
        case .tetrahedron:
            return isDiagonal
        case .torus, .capsule, .cylinder, .ellipsoid:
            return holdsYAxis || isLevel
        case .cone:
            return holdsYAxis
        // Side faces look along z and 60 degrees either side of it.
        case .hexagonalPrism:
            return isLevel || (0..<6).contains { step in
                let angle = Float(step) * .pi / 6
                return isAlong(SIMD3(cos(angle), 0, sin(angle)))
            }
        case .pyramid:
            return holdsYAxis && (isAxis || isDiagonal)
        case .link:
            return isAxis
        case .icosahedron, .dodecahedron:
            return Self.icosahedralMirrors.contains(where: isAlong)
        case .slab, .infiniteCross, .gyroid, .schwarzP, .mandelbulbSeed:
            return false
        }
    }

    /// The 15 mirror planes of the icosahedron and dodecahedron, as normals.
    private static let icosahedralMirrors: [SIMD3<Float>] = {
        let generators = PolytopeFrame(.icosahedron, sides: 5).mirrors
        var found = generators
        var next = 0
        while next < found.count {
            for mirror in generators {
                let image = found[next] - 2 * simd_dot(found[next], mirror) * mirror
                if !found.contains(where: { simd_length(simd_cross($0, image)) < 1e-3 }) { found.append(image) }
            }
            next += 1
        }
        return found
    }()
}

// MARK: - Levels

/// One walked level with every value it takes from the recipe filled in.
struct ResolvedRepeatLevel: Sendable {
    /// The level's number in the recipe. Skipped levels leave gaps.
    let number: Int
    let polytope: RepeatPolytope
    let sides: Int
    let position: RepeatPosition
    let frame: PolytopeFrame
    /// A kRepeatFold* code.
    let fold: Int32
    let turn: Float
    let tilt: Float
    /// Turn and tilt together: a direction of the level this one grows on, as
    /// the copy sees it.
    let rotation: simd_quatf
    /// Copy size as a fraction of the level it grows on.
    let ratio: Float
    /// Where the copy in the first chamber sits, and how far out that is.
    let centre: SIMD3<Float>
    let distance: Float
    let shape: RepeatLevelShape
    /// False when a rule gives this level a shape of its own.
    let usesSceneShape: Bool
    let isDrawn: Bool
    let combine: RepeatCombine
    let blend: Float
    let colour: Float?
    /// One of Kepler's solids: it shares the parent's centre, and its edges are drawn.
    let isNested: Bool

    // Filled in from the last level back (derivations, section 5).
    /// Radius about the previous frame's origin holding this level and all after it.
    fileprivate(set) var tailReach: Float = 0
    /// Widest blend of this and later drawn levels, per unit of the scale before this level.
    fileprivate(set) var tailBand: Float = 0
    /// The least `farFieldFactor` of this and later drawn levels, or 0 when
    /// one of them intersects and so matters at any distance.
    fileprivate(set) var farField: Float = 0
    /// Whether the walk looks for a chance to stop before this level. Finding
    /// one takes a length and a branch, which cost more than they save when
    /// every shape still to come is as cheap to measure as that.
    fileprivate(set) var mayStopHere = false

    /// The mirror that does not pass through this level's site.
    var farWall: SIMD3<Float> { frame.mirrors[position.index] }
    /// The two mirrors that do.
    var siteMirrors: [SIMD3<Float>] { (0..<3).filter { $0 != position.index }.map { frame.mirrors[$0] } }
}

/// A recipe worked out for one primitive.
struct ResolvedRepeat: Sendable {
    let parentShape: RepeatLevelShape
    let parentIsDrawn: Bool
    /// Size of the parent as drawn. It shrinks to fit inside Kepler's solids.
    let parentScale: Float
    let parentColour: Float?
    /// The scene's primitive has a rotation of its own, which every shape shares.
    let primitiveIsRotated: Bool
    /// Walked levels in order. A skipped level is not here.
    let levels: [ResolvedRepeatLevel]
    /// Level 1 as the polytope guide shows it, when no level is walked.
    let guide: ResolvedRepeatLevel
    /// Walked levels as the shader counts them: the last one is part grown
    /// when the recipe's newest level is, unless that level is skipped.
    let walkedLevels: Float
}

extension PrimitiveRepeat {
    /// The levels the shader walks, or nil when the repeat draws nothing
    /// different: switched off, or a shape that cannot repeat.
    func resolved(for formula: FormulaParams) -> ResolvedRepeat? {
        guard isEnabled,
              let kind = FractalPrimitiveKind(rawSelector: FormulaCatalog.getParam(formula, index: 0)),
              kind.canRepeat else { return nil }
        let r = sanitized
        let a = FormulaCatalog.getParam(formula, index: 1)
        let b = FormulaCatalog.getParam(formula, index: 2)
        guard a.isFinite, b.isFinite else { return nil }
        let scene = RepeatLevelShape(kind: kind, a: a, b: b)
        let last = Int(r.levels.rounded(.up))
        let first = min(r.showFrom, last)

        /// Level `number` grown on a level of shape `parent`.
        func level(_ number: Int, on parent: RepeatLevelShape) -> ResolvedRepeatLevel {
            let rule = r.rule(number)
            // Radius of the sphere this solid's corners lie on, Saturn's being 1.
            let sphere = r.isKepler ? Self.keplerSpheres[number - 1] : 1
            let polytope = r.isKepler ? Self.keplerSolids[number - 1] : rule.polytope ?? r.polytope
            let sides = rule.sides ?? r.sides
            let position = rule.position ?? r.position
            let size = (rule.size ?? r.size) * sphere
            let gap = rule.gap ?? r.gap
            let turn = rule.turn ?? r.turn
            let tilt = rule.tilt ?? r.tilt
            let shape = rule.shape ?? scene
            let frame = PolytopeFrame(polytope, sides: sides)
            let u = frame.points[position.index]
            // Tilt leans toward a mirror's side, about that mirror's normal.
            let tiltAxis = frame.mirrors[position == .corners ? 1 : 0]
            let rotation = simd_quatf(angle: tilt * .pi / 180, axis: tiltAxis)
                * simd_quatf(angle: turn * .pi / 180, axis: u)
            // The side of the turned copy that faces the level it grows on.
            let contact = parent.kind.contactExtent(along: u, parent.a, parent.b)
                + size * shape.kind.contactExtent(along: rotation.act(-u), shape.a, shape.b)
            // Kepler's spacing is fixed by the solids. Saturn's sphere is twice
            // as wide as the ball around the primitive.
            let distance = r.isKepler
                ? 2 * scene.kind.boundingRadius(a, b) * sphere * frame.radius(position)
                : contact * (1 + gap)
            return ResolvedRepeatLevel(
                number: number, polytope: polytope, sides: sides, position: position, frame: frame,
                fold: polytope.foldCode(sides: sides), turn: turn, tilt: tilt, rotation: rotation,
                ratio: size, centre: u * distance, distance: distance, shape: shape,
                usesSceneShape: rule.shape == nil, isDrawn: rule.mode == .draw && number >= first,
                combine: rule.combine ?? .add, blend: rule.blend ?? r.blend, colour: rule.packedColour,
                isNested: r.isKepler)
        }

        var levels: [ResolvedRepeatLevel] = []
        for number in stride(from: 1, through: last, by: 1) where r.rule(number).mode != .skip {
            levels.append(level(number, on: levels.last?.shape ?? scene))
        }
        let guide = levels.first ?? level(1, on: scene)
        guard levels.allSatisfy({ $0.distance.isFinite }), guide.distance.isFinite else { return nil }

        // From the last level back: the ball that holds a copy and everything
        // grown on it, then what the walk may leave out before each level.
        var reach: Float = 0, band: Float = 0, farField: Float = 1, mayStop = true, isCostly = false
        for index in levels.indices.reversed() {
            let current = levels[index]
            if current.isDrawn && !current.shape.kind.isCheapToMeasure { isCostly = true }
            levels[index].mayStopHere = isCostly
            let own = current.shape.kind.boundingRadius(current.shape.a, current.shape.b)
            if current.isNested {
                // Nothing grows on a nested solid, so the levels after it stay
                // in the same frame and at the same scale.
                let corner = current.distance / current.frame.radius(current.position)
                reach = max(reach, current.distance + current.ratio * own, corner * (1 + kRepeatEdgeThickness))
                if current.isDrawn {
                    band = max(band, current.blend * current.ratio)
                    farField = min(farField, current.shape.kind.farFieldFactor(current.shape.a, current.shape.b))
                    if current.combine == .intersect { mayStop = false }
                }
                levels[index].tailReach = reach
                levels[index].tailBand = band
                levels[index].farField = mayStop ? farField : 0
                continue
            }
            reach = index == levels.count - 1 ? own : max(own, levels[index + 1].distance + levels[index + 1].ratio * reach)
            if current.isDrawn {
                band = max(band, current.blend)
                farField = min(farField, current.shape.kind.farFieldFactor(current.shape.a, current.shape.b))
                if current.combine == .intersect { mayStop = false }
            }
            band *= current.ratio
            levels[index].tailReach = current.distance + current.ratio * reach
            levels[index].tailBand = band
            levels[index].farField = mayStop ? farField : 0
        }

        // The recipe's newest level is the part-grown one. With it skipped,
        // every walked level is whole.
        let newestIsWalked = levels.last?.number == last
        let skipped = last - levels.count
        return ResolvedRepeat(
            parentShape: scene, parentIsDrawn: r.rule(0).mode == .draw && first == 0,
            parentScale: r.isKepler ? r.size * Self.keplerSpheres[Self.keplerSolids.count] : 1,
            parentColour: r.rule(0).packedColour,
            primitiveIsRotated: formula.rotationFlags & UInt32(FormulaRotationFlagRot1NonIdentity) != 0,
            levels: levels, guide: guide,
            walkedLevels: newestIsWalked ? r.levels - Float(skipped) : Float(levels.count))
    }
}

// MARK: - Exactness

/// Why a repeat's distance is a safe bound and not the true distance to its
/// copies. Each case is one condition of derivations section 4 that fails.
enum RepeatSafeReason: String, CaseIterable, Sendable {
    /// A level has a turn or a tilt.
    case turned
    /// A level uses another polytope than the level before it.
    case mixedPolytopes
    /// A drawn shape is changed by a mirror through its own site.
    case shapeLacksSymmetry
    /// A copy, with all that grows on it, reaches across its far wall.
    case crossesWall
    /// A drawn shape's own value is only a bound.
    case shapeIsBound
    /// A drawn level blends.
    case blended
    /// A drawn level subtracts or intersects.
    case carved
    /// The scene's primitive is rotated, and every shape with it.
    case rotatedPrimitive
}

enum RepeatExactness: Equatable, Sendable {
    /// Outside the shape, the value is the distance to the nearest copy.
    case exact
    /// The value never exceeds that distance, for these reasons.
    case safe(Set<RepeatSafeReason>)
}

extension PrimitiveRepeat {
    /// Whether the repeat's value is the true distance to all its copies
    /// placed one by one: Theorem 7 and Corollary 8 of the derivations, with
    /// the clearance test of section 4.1. Describes the recipe as drawn when
    /// switched on; a primitive that cannot repeat reports `shapeIsBound`.
    func exactness(for formula: FormulaParams) -> RepeatExactness {
        var recipe = self
        recipe.isEnabled = true
        guard let plan = recipe.resolved(for: formula) else { return .safe([.shapeIsBound]) }
        var reasons: Set<RepeatSafeReason> = []
        if plan.primitiveIsRotated { reasons.insert(.rotatedPrimitive) }
        if plan.parentIsDrawn, !plan.parentShape.kind.isExactOutside { reasons.insert(.shapeIsBound) }
        for (index, level) in plan.levels.enumerated() {
            if level.turn != 0 || level.tilt != 0 { reasons.insert(.turned) }
            if index > 0, !level.isNested {
                let before = plan.levels[index - 1]
                // Sides only shape a polygon.
                if before.polytope != level.polytope || (level.polytope == .polygon && before.sides != level.sides) {
                    reasons.insert(.mixedPolytopes)
                }
            }
            guard level.isDrawn else { continue }
            if !level.shape.kind.isExactOutside { reasons.insert(.shapeIsBound) }
            if level.blend > 0 { reasons.insert(.blended) }
            if level.combine != .add { reasons.insert(.carved) }
            if !level.siteMirrors.allSatisfy(level.shape.kind.isMirror) { reasons.insert(.shapeLacksSymmetry) }
        }
        if !Self.clearsFarWalls(plan.levels) { reasons.insert(.crossesWall) }
        return reasons.isEmpty ? .exact : .safe(reasons)
    }

    /// Section 4.1, as stated there for levels without a turn that share one
    /// polytope; a recipe that breaks either is labelled for that already.
    /// `support(k, u)` is H_k(u): how far a level's copy and everything grown
    /// on it reach along `u`, from the copy's centre and in its own scale.
    private static func clearsFarWalls(_ levels: [ResolvedRepeatLevel]) -> Bool {
        let radii = levels.map { $0.shape.kind.boundingRadius($0.shape.a, $0.shape.b) }
        let sites = levels.map { $0.frame.directions($0.position) }
        func support(_ index: Int, _ u: SIMD3<Float>) -> Float {
            guard index + 1 < levels.count, !levels[index].isNested else { return radii[index] }
            let child = levels[index + 1]
            let furthest = (sites[index + 1].map { simd_dot($0, u) }.max() ?? 0) * child.distance
            return max(radii[index], furthest + child.ratio * support(index + 1, u))
        }
        return levels.indices.allSatisfy { index in
            let level = levels[index]
            return simd_dot(level.centre, level.farWall) - level.ratio * support(index, -level.farWall) >= 0
        }
    }
}

// MARK: - GPU record

extension PrimitiveRepeatGPU {
    /// The record of walked level `index + 1`.
    subscript(level index: Int) -> PrimitiveRepeatLevelGPU {
        get {
            precondition((0..<Int(kMaxRepeatLevels)).contains(index))
            return withUnsafeBytes(of: levels) {
                $0.load(fromByteOffset: index * MemoryLayout<PrimitiveRepeatLevelGPU>.stride,
                        as: PrimitiveRepeatLevelGPU.self)
            }
        }
        set {
            precondition((0..<Int(kMaxRepeatLevels)).contains(index))
            withUnsafeMutableBytes(of: &levels) {
                $0.storeBytes(of: newValue, toByteOffset: index * MemoryLayout<PrimitiveRepeatLevelGPU>.stride,
                              as: PrimitiveRepeatLevelGPU.self)
            }
        }
    }
}

extension PrimitiveRepeat {
    /// The recipe worked out for one primitive, or nil when it draws nothing
    /// different: switched off, or a shape that cannot repeat.
    ///
    /// Each level's copies sit at `centre` in the first chamber of its
    /// mirrors. The shader folds a point there, applies
    /// `p = turn · (p − centre) / size`, and measures that level's primitive,
    /// once per level. The fold never stretches a distance, so no measurement
    /// can step past a surface.
    func gpuRecord(for formula: FormulaParams, showOutline: Bool = false) -> PrimitiveRepeatGPU? {
        guard let plan = resolved(for: formula) else { return nil }

        func record(_ level: ResolvedRepeatLevel) -> PrimitiveRepeatLevelGPU {
            let step = simd_float3x3(level.rotation) * (1 / level.ratio)
            var flags = level.isDrawn ? kRepeatLevelDrawn : 0
            if level.combine == .subtract { flags |= kRepeatLevelSubtract }
            if level.combine == .intersect { flags |= kRepeatLevelIntersect }
            if level.isNested { flags |= kRepeatLevelNested }
            let selector = Float(level.shape.kind.selector)
            var gpu = PrimitiveRepeatLevelGPU()
            gpu.mirror0 = SIMD4(level.frame.mirrors[0], level.ratio)
            gpu.mirror1 = SIMD4(level.frame.mirrors[1], Float(level.fold))
            gpu.mirror2 = SIMD4(level.frame.mirrors[2], Float(flags))
            gpu.centre = SIMD4(level.centre, level.blend)
            gpu.step0 = SIMD4(step.columns.0, level.tailReach)
            gpu.step1 = SIMD4(step.columns.1, level.usesSceneShape ? -1 - selector : selector)
            gpu.step2 = SIMD4(step.columns.2, level.colour ?? -1)
            gpu.extra = SIMD4(level.shape.a, level.shape.b, level.tailBand, level.mayStopHere ? level.farField : 0)
            return gpu
        }

        let radius = plan.guide.frame.radius(plan.guide.position)
        let outline = showOutline && !isKepler ? plan.guide.distance / (radius > 0 ? radius : 0.45) : 0
        var gpu = PrimitiveRepeatGPU()
        gpu.header = SIMD4(plan.walkedLevels, plan.parentIsDrawn ? plan.parentScale : 0, outline, plan.parentColour ?? -1)
        // The guide reads the first record, walked or not.
        gpu[level: 0] = record(plan.guide)
        for (index, level) in plan.levels.enumerated() { gpu[level: index] = record(level) }
        return gpu
    }
}
