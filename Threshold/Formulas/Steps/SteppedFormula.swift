import Foundation
import simd

/// One step of a formula. The raw value is its number in the shader; see FormulaStepsShader.swift.
enum FormulaStepKind: Int, CaseIterable, Sendable {
    case turn, box, ball, mirror, grow, press, shift, power, add
}

/// Another shape for a formula's steps to start from. 0 in the shader is the formula's own.
enum FormulaSeed: Int, CaseIterable, Identifiable, Sendable {
    case own, ball, box, ring, column, octahedron, cross, slab, sponge
    var id: Int { rawValue }
}

/// A scene taken apart: its own transformations, then a built-in fractal's starting shape and the few steps that repeat, or only
/// a plain solid. This side follows one point through the steps,
/// for the graphs and the numbers. The shader in FormulaStepsShader.swift does the same for the picture; keep the two alike.
struct SteppedFormula: Sendable, Equatable {
    static let types: Set<FractalModelType> = [.kleinian, .theliPseudoKleinian, .mandelbox, .menger, .mengerSphere, .octahedron, .mandelbulb, .quaternionJulia]

    let type: FractalModelType
    /// The formula's sixteen numbers, as the engine gets them.
    var p: [Double]
    /// Turned by this in every pass.
    var turn: simd_double3x3?
    var passes: Int
    /// The steps of one pass, in order. A plain solid has none.
    let kinds: [FormulaStepKind]
    /// The scene's own transformations, which come first.
    let before: TransformSteps
    /// How many steps come before the formula's.
    var lead: Int { before.steps.count }
    var count: Int { lead + passes * kinds.count }
    /// Which step of a pass one of all the steps is. Nil for a transformation.
    func inPass(_ i: Int?) -> Int? { i.flatMap { $0 < lead ? nil : ($0 - lead) % kinds.count } }
    func kind(_ i: Int?) -> FormulaStepKind? { inPass(i).map { kinds[$0] } }
    func transformation(_ i: Int?) -> SpaceWarpOpValue? { i.flatMap { $0 < lead ? before.ops[before.steps[$0].op] : nil } }

    init?(type: FractalModelType, values: [Float], turn: simd_float3x3? = nil, passes: Int, before: TransformSteps = .none) {
        // A plain solid is only of interest behind transformations. A hollow one is not drawn here.
        let isSolid = type == .constructionPrimitive
        guard isSolid || Self.types.contains(type), values.count == 16, !isSolid || !before.steps.isEmpty && values[3] <= 0.5 && FractalPrimitiveKind(rawSelector: values[0]) != nil else { return nil }
        self.before = before
        // The shader gets the place among the steps in eleven bits and a fraction.
        self.type = type; p = values.map(Double.init); self.passes = isSolid ? 0 : min(max(passes, 1), 50)
        // The Mandelbox and the Quaternion Julia have no turn in their passes.
        self.turn = type == .mandelbox || type == .quaternionJulia ? nil : turn.map { m in simd_double3x3(SIMD3<Double>(m[0]), SIMD3<Double>(m[1]), SIMD3<Double>(m[2])) }
        let turns: [FormulaStepKind] = self.turn == nil ? [] : [.turn]
        kinds = switch type {
        case .constructionPrimitive: []
        case .kleinian: turns + [.box, .ball]
        case .theliPseudoKleinian: turns + [.box, .ball] + (p[4] != 0 || p[5] != 0 || p[6] != 0 ? [.shift] : [])
        case .mandelbox: [.box, .ball] + (p[4] > 0 ? [.press] : []) + [.grow]
        case .menger, .octahedron: [.mirror, .grow] + turns
        case .mengerSphere: [.mirror, .grow] + (p[4] > 0.5 ? [.ball] : []) + turns
        default: [.power, .add] + turns
        }
    }

    init?(_ settings: RenderSettingsSnapshot) {
        let turns = settings.formulaParams.rotationFlags & UInt32(FormulaRotationFlagRot1NonIdentity) != 0
        if settings.fractalType == .constructionPrimitive, settings.primitiveRepeats.first?.isEnabled == true { return nil }
        self.init(type: settings.fractalType, values: Self.values(settings), turn: turns ? settings.formulaParams.rotMatrix1 : nil, passes: max(settings.fractalIterations, 2), before: TransformSteps(settings.warpSteps))
    }

    /// The app keeps a Mandelbox's numbers apart from other fractals'.
    static func values(_ settings: RenderSettingsSnapshot) -> [Float] {
        guard settings.fractalType == .mandelbox else { return (0..<16).map { FormulaCatalog.getParam(settings.formulaParams, index: $0) } }
        return [settings.minDistance, settings.foldingLimit, settings.sphereRadius, settings.fractalScale,
                settings.sphereProjectionEnabled ? settings.sphereProjectionBlend : 0, settings.sphereProjectionRadius] + [Float](repeating: 0, count: 10)
    }

    // MARK: - One point

    /// A point on its way: where it is, how much the space around it was magnified, and what some formulas also keep.
    struct Point: Sendable {
        var q: SIMD4<Double>, w = 1.0, near: Double, inverse = 1.0, isDone = false
        /// Where it began, and behind the scene's own transformations, where it came into the formula.
        var from: SIMD3<Double>
        struct Begun: Sendable { var place: SIMD3<Double>, stretch = 1.0 }
        /// How much the transformations stretched the space around it, and where the group of them it is in began.
        var stretch = 1.0, begun = Begun(place: .zero)
        var magnified: Double { w * stretch }
        var place: SIMD3<Double> { get { SIMD3(q.x, q.y, q.z) } set { q = SIMD4(newValue, q.w) } }
        init(_ from: SIMD3<Double>, near: Double) { self.from = from; q = SIMD4(from, 0); self.near = near }
        mutating func grow(_ k: Double) { place *= k; w *= k }
    }

    /// Whether Kleinian keeps rays out of the empty middle of its spheres, as it does when a Min is above its Max.
    var guardsMiddle: Bool { type == .kleinian && p[13] < 0.5 && p[3] > 0 && (0..<3).contains { p[$0] > p[$0 + 4] } }
    /// The two walls of the box fold along each axis.
    var walls: (SIMD3<Double>, SIMD3<Double>) {
        switch type {
        case .kleinian: return (SIMD3(p[0], p[1], p[2]), SIMD3(p[4], p[5], p[6]))
        case .mandelbox: return (SIMD3(repeating: -p[1]), SIMD3(repeating: p[1]))
        default: let b = simd_max(SIMD3(p[1], p[2], p[3]), SIMD3(repeating: 1e-4)); return (-b, b)
        }
    }

    static func sorted(_ v: SIMD3<Double>) -> SIMD3<Double> {
        let a = simd_abs(v), high = a.max(), low = a.min(); return SIMD3(high, a.sum() - high - low, low)
    }

    /// Takes step `i`, or a share `f` of it. At 1 it is the engine's own step. In between is only for watching.
    func take(_ i: Int, _ f: Double = 1, _ z: inout Point) {
        if i < lead { before.take(i, f, &z); return }
        let i = i - lead, kind = kinds[i % kinds.count]; if i == 0 { z.from = z.place }
        func mix(_ a: Double, _ b: Double) -> Double { a + (b - a) * f }
        // Some formulas let go of a point that got away, always at the start of a pass.
        if i % kinds.count == 0 {
            let r2 = simd_length_squared(z.q)
            switch type {
            case .theliPseudoKleinian: if simd_abs(z.place).max() >= 60 { z.isDone = true }
            case .mandelbulb: if r2 >= p[1] * p[1] || r2 <= 1e-12 { z.isDone = true }
            case .quaternionJulia: if i > 0, r2 > p[4] { z.isDone = true }
            default: break
            }
        }
        if z.isDone { return }
        let r2 = simd_length_squared(z.place)
        switch kind {
        case .turn:
            guard let turn else { return }
            let to = turn * z.place, middle = z.place + (to - z.place) * f, l = simd_length(middle)
            z.place = f == 1 ? to : middle * (r2.squareRoot() / max(l, 1e-9))
        case .box:
            let (a, b) = walls, held: SIMD3<Double> = simd_min(simd_max(z.place, a), b), way: SIMD3<Double> = 2 * held - 2 * z.place
            z.place += way * f
        case .ball:
            switch type {
            case .mandelbox:
                let inner = max(p[2] * p[2], 1e-8), k = mix(1, min(max(1 / max(r2, inner), 1), 1 / inner)); z.grow(k); z.near *= k
            case .mengerSphere:
                if r2 > 1e-6, r2 < 1 { z.grow(mix(1, 1 / r2)) }
                z.w += f
            default:
                let size = max(type == .kleinian ? p[3] : p[0], 0)
                if type == .kleinian {
                    z.near = min(z.near, r2 * z.inverse * z.inverse / (f * f)); z.inverse *= mix(1, min(max(r2, 1e-6) / max(size, 1e-6), 1))
                }
                z.grow(mix(1, max(size / max(r2, 1e-6), 1)))
            }
        case .mirror: z.place += (Self.sorted(z.place) - z.place) * f
        case .grow:
            if type == .mandelbox {
                let s = p[3] / max(p[0], 1e-4)
                z.place = z.place * mix(1, s) + f * z.from; z.w = z.w * mix(1, abs(s)) + f; z.near = z.near * mix(1, abs(s)) + f
            } else {
                let o = SIMD3(p[1], p[2], p[3]) * (p[0] - 1); var a = z.place * p[0] - o
                if type != .octahedron, a.z < -0.5 * o.z { a.z += o.z }
                z.place += (a - z.place) * f; z.w *= mix(1, abs(p[0]))
                if !kinds.contains(.ball) { z.w += f }
            }
        case .press:
            let k = 1 + (p[5] / max(r2.squareRoot(), 1e-6) - 1) * p[4] * f
            z.place *= k; z.near *= max(k, 1 - p[4] * f)
        case .shift: z.place += f * SIMD3(p[4], p[5], p[6])
        case .power:
            if type == .quaternionJulia {
                let m = 1 + f, r = max(simd_length_squared(z.q), 1e-30).squareRoot(), v = SIMD3(z.q.y, z.q.z, z.q.w), b = simd_length(v), a = atan2(b, z.q.x) * m, rn = pow(r, m)
                z.w = min(z.w * m * pow(r, f), 1e15)
                let side = b > 1e-20 ? sin(a) * v / b : .zero; z.q = rn * SIMD4(cos(a), side.x, side.y, side.z)
            } else {
                let m = mix(1, p[0]), back = 1 / (r2 + 1e-6).squareRoot(), rn = pow(r2, 0.5 * m), cosine = p[5] > 0.5
                var a = asin(min(max(z.q.z * back, -1), 1)); if cosine { a = .pi / 2 - a }
                a *= m; let b = atan2(z.q.y, z.q.x) * m + p[4] * f, t = cosine ? (sin(a), cos(a)) : (cos(a), sin(a))
                z.w *= rn * m * back; z.place = rn * SIMD3(t.0 * cos(b), t.0 * sin(b), t.1)
            }
        case .add:
            if type == .quaternionJulia { z.q += f * SIMD4(p[0], p[1], p[2], p[3]) } else { z.place += f * (p[8] > 0.5 ? SIMD3(p[9], p[10], p[11]) : z.from); z.w += f }
        }
    }

    /// How far into a step the picture is. Each step moves, then rests, so that it can be looked at.
    static func ease(_ part: Double) -> Double { let t = min(max(part / 0.7, 0), 1); return t * t * (3 - 2 * t) }

    /// Where a point is after so many steps.
    func point(_ from: SIMD3<Double>, after position: Double) -> Point {
        var z = Point(from, near: type == .mandelbox ? 1 : 1e20); let whole = min(Int(max(position, 0)), count), part = Self.ease(position - Double(whole))
        for i in 0..<whole { take(i, 1, &z) }
        if part > 0, whole < count { take(whole, part, &z) }
        return z
    }

    /// How many passes the picture is through at a place, the step under way counted as far as it has moved.
    func passed(_ position: Double) -> Double { let position = max(position - Double(lead), 0), whole = position.rounded(.down); return (whole + Self.ease(position - whole)) / Double(max(kinds.count, 1)) }

    /// The distance to the starting shape, back where the point began.
    func distance(_ z: Point, after position: Double, seed: FormulaSeed = .own) -> Double { reckoned(z, after: position, seed: seed) / z.stretch }
    /// The same as the formula reckons it, which knows nothing of the transformations before it.
    private func reckoned(_ z: Point, after position: Double, seed: FormulaSeed) -> Double {
        let passed = passed(position)
        if seed != .own {
            let d = 0.6 * Self.distance(to: seed, z.place, size: seedSize) / max(z.w, 1e-16)
            return guardsMiddle ? min(d, 0.5 * z.near.squareRoot()) : d
        }
        let r = simd_length(z.place)
        switch type {
        case .kleinian:
            let flat = simd_length(SIMD2(z.q.x, z.q.y)), d = 0.7 * max(flat - p[7], flat * z.q.z / max(r, 1e-6)) / max(z.w, 1e-6)
            return guardsMiddle ? min(d, 0.5 * z.near.squareRoot()) : d
        case .theliPseudoKleinian:
            let (a, rounds) = sponge(z.place)
            return abs((a - p[13]) / pow(max(abs(p[12]), 1e-4), Double(rounds)) * 0.5 / max(z.w, 1e-6) - p[7])
        case .mandelbox:
            let inside = pow(max(abs(p[3]), 1e-6), 1 - passed), d = r - abs(p[3] - 1)
            return p[4] > 0 ? (d - z.w * inside) / max(z.near, z.w) : d / z.w - inside
        case .mandelbulb:
            let safe = max(r, 1e-6), d = max(p[2], 0.01) * 0.5 * safe * log(safe) / max(z.w, 1e-16)
            return r > p[1] ? min(d, r - p[1] * 0.9) : d
        case .quaternionJulia:
            let r2 = max(simd_length_squared(z.q), 1e-12); return 0.25 * r2.squareRoot() * log(r2) / max(z.w, 1e-16)
        case .constructionPrimitive: return Self.solid(Int(p[0].rounded()), p[1], p[2], (turn ?? matrix_identity_double3x3) * z.place)
        default: return (r - 1) / z.w
        }
    }

    /// The Menger sponge Theli starts from: what is left of a point after its own rounds, and how many there were.
    func sponge(_ v: SIMD3<Double>) -> (Double, Int) {
        let o = SIMD3(p[13], p[14], p[15]), s = p[12]; var a = Self.sorted(v - SIMD3(p[8], p[9], p[10])), n = 0
        a.z = 1.0 / 3 + abs(a.z - 1.0 / 3)
        while n < min(max(Int(p[11]), 0), 20), simd_length_squared(a) < 100 { a = Self.sorted(a * s + o - s * o); a.z = o.z / 3 + abs(a.z - o.z / 3); n += 1 }
        return (a.x, n)
    }

    /// Folded space keeps out of its own sphere, so another shape has to reach past that to be seen.
    var seedSize: Double {
        switch type {
        case .kleinian: 1.25 * max(max(p[3], 0).squareRoot(), 0.4)
        case .theliPseudoKleinian: 1.25 * max(max(p[0], 0).squareRoot(), 0.4)
        case .mandelbox: max(abs(p[3] - 1), 0.05)
        case .constructionPrimitive: max(p[1], 0.05)
        default: 1
        }
    }
    static func distance(to seed: FormulaSeed, _ v: SIMD3<Double>, size s: Double) -> Double {
        let a = simd_abs(v)
        switch seed {
        case .own, .ball: return simd_length(v) - s
        case .box: let q = a - s; return simd_length(simd_max(q, .zero)) + min(q.max(), 0)
        case .ring: return simd_length(SIMD2(simd_length(SIMD2(v.x, v.y)) - s, v.z)) - 0.35 * s
        case .column: return simd_length(SIMD2(v.x, v.y)) - 0.6 * s
        case .octahedron: return (a.sum() - 1.4 * s) * 0.57735
        case .cross: return min(max(a.x, a.y), max(a.y, a.z), max(a.z, a.x)) - 0.35 * s
        case .slab: return a.z - 0.12 * s
        case .sponge:
            let q = v / s; var d = simd_abs(q).max() - 1, k = 1.0
            for _ in 0..<3 {
                func side(_ x: Double) -> Double { let t = x * k / 2; return abs(1 - 3 * abs((t - t.rounded(.down)) * 2 - 1)) }
                let r = SIMD3(side(q.x), side(q.y), side(q.z)); k *= 3
                d = max(d, (min(max(r.x, r.y), max(r.y, r.z), max(r.z, r.x)) - 1) / k)
            }
            return d * s
        }
    }

    // MARK: - The box and the sphere, by hand

    /// Which of its numbers holds a wall of the box, where a formula has a box that can be changed.
    func wallNumber(_ axis: Int, _ isHigh: Bool) -> Int? {
        switch type { case .kleinian: axis + (isHigh ? 4 : 0); case .theliPseudoKleinian: 1 + axis; case .mandelbox: 1; default: nil }
    }
    /// Where a wall stands, also when Min is past Max and has no say.
    func wall(_ axis: Int, _ isHigh: Bool) -> Double { wallNumber(axis, isHigh).map { type == .kleinian ? p[$0] : (isHigh ? 1 : -1) * abs(p[$0]) } ?? 0 }
    func moved(wall axis: Int, _ isHigh: Bool, to x: Double) -> [Int: Double] { wallNumber(axis, isHigh).map { [$0: type == .kleinian ? x : max(isHigh ? x : -x, 0)] } ?? [:] }
    /// The radius of the sphere fold that can be changed.
    var ball: Double? { switch type { case .kleinian: max(p[3], 0).squareRoot(); case .theliPseudoKleinian: max(p[0], 0).squareRoot(); case .mandelbox: p[2]; default: nil } }
    func moved(ball r: Double) -> [Int: Double] { let r = max(r, 0.02); return switch type { case .kleinian: [3: r * r]; case .theliPseudoKleinian: [0: r * r]; case .mandelbox: [2: r]; default: [:] } }
    /// What can be drawn over the shape: behind transformations the box and the sphere are not where they look to be.
    var ballInSight: Double? { lead == 0 ? ball : nil }
    var ballsInSight: [Double] { lead == 0 ? balls : [] }
    /// The radii of every sphere its steps read.
    var balls: [Double] {
        switch type {
        case .mandelbox: p[2] < 1 ? [1, p[2]] : [p[2]]
        case .mengerSphere: kinds.contains(.ball) ? [1] : []
        case .mandelbulb, .quaternionJulia: [1]
        default: ball.map { [$0] } ?? []
        }
    }

    // MARK: - The view from outside

    /// Half the side of the block that is looked at from outside. The Kleinian ones go on for ever, so theirs is a piece. The others end somewhere,
    /// and are measured from outside along many lines.
    func room(seed: FormulaSeed) -> Double {
        if type == .kleinian || type == .theliPseudoKleinian { return 2.8 }
        var far = 0.0; let turns = Double(kinds.count), first = Double(lead)
        for position in lead > 0 ? Set([0, first, Double(count)]) : Set([0, turns, 2 * turns, Double(count)]) where position <= Double(count) {
            for k in 0..<48 {
                let y = 1 - 2 * (Double(k) + 0.5) / 48, r = (1 - y * y).squareRoot(), a = Double(k) * 2.399723, d = SIMD3(r * cos(a), y, r * sin(a)); var x = 40.0
                for _ in 0..<80 where x > 0.05 {
                    let e = distance(point(x * d, after: position), after: position, seed: seed)
                    if e < 0.004 * x { far = max(far, simd_abs(x * d).max()); break }
                    x -= min(0.8 * e, 0.3 * x)
                }
            }
        }
        // Transformations can fill all of space, so that every line ends where it sets out. Then a piece of it has to do.
        return lead > 0 && far > 30 ? 8 : min(max(1.08 * far, 1.1), 30)
    }

    /// Whether a ray may move by the whole distance. Between two steps, from another shape and behind transformations, some of which
    /// tear space, it is only nearly one.
    func isExact(at position: Double, seed: FormulaSeed) -> Bool { position == position.rounded() && seed == .own && lead == 0 }

    /// The place among the formula's steps, and the starting shape, in the one whole number the engine hands a formula beside its own sixteen.
    /// It stays below 2²⁴, up to which a Float holds every whole number.
    static let placesInStep = 2048, seedUnit = 1 << 20
    func code(at position: Double, seed: FormulaSeed) -> Int {
        let own = count - lead, held = min(max(position - Double(lead), 0), Double(own)), whole = Int(held)
        return seed.rawValue * Self.seedUnit + min(whole * Self.placesInStep + Int((Self.ease(held - Double(whole)) * Double(Self.placesInStep)).rounded()), own * Self.placesInStep)
    }
}
