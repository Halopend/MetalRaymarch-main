import Foundation
import simd

/// One graph of a transformation, with the point as it goes in, and which of its values the graph's numbers are.
struct TransformMath: Identifiable {
    let card: StepCard, point: SteppedFormula.Point, fields: [Int: SpaceWarpField]
    var id: String { card.id }
    static let own: [Int: SpaceWarpField] = [0: .strength, 1: .param1, 2: .param2, 3: .axisX, 4: .axisY, 5: .axisZ]
}

extension SpaceWarpOpValue {
    /// What the shader in FractalCommon.h does to one point, for those transformations that fit a small graph. Empty for the others.
    /// - Parameter start: what some of them add, where that is another point: see TransformSteps.begun.
    func mathCards(_ arriving: SIMD3<Double>, start: SIMD3<Double>? = nil) -> [TransformMath] {
        typealias Known = StepSums.Known
        typealias Knob = StepCard.Knob
        let begun = start ?? arriving
        guard !isGeneralMobius else { return [] }
        let s = Double(strength), t = min(max(s, 0), 1), a = Double(p1), b = Double(p2), v = SIMD3(Double(axis.x), Double(axis.y), Double(axis.z)), r = simd_length(arriving)
        let amount = Known("Amount", t), alike = v.x == v.y && v.y == v.z, title = kind.displayName
        let across = alike ? "" : String(localized: "This is X. Y and Z have their own.")
        func at(_ p: SIMD3<Double>) -> SteppedFormula.Point { var z = SteppedFormula.Point(begun, near: 1); z.place = p; return z }
        func wide(_ x: Double...) -> Double { max(2.6, 1.35 * (x.map(abs).max() ?? 0)) }
        func mix(_ x: Double, _ y: Double) -> Double { x + (y - x) * t }
        func middle(_ p: SIMD2<Double>) -> Double { (p.x + p.y) / 2 }
        func card(id: String = "", name: String? = nil, _ kind: FormulaStepKind, _ graph: StepCard.Graph, _ note: String, _ numbers: [Known], also: [String: StepMath.Value] = [:], _ rows: [(String, String)], point: SIMD3<Double>? = nil) -> TransformMath {
            .init(card: StepCard(id: id, title: name.map { "\(title): \($0)" } ?? title, kind: kind, graph: graph, note: note.isEmpty ? nil : note, sums: StepSums(numbers: numbers, also: also, rows: rows)), point: at(point ?? arriving), fields: TransformMath.own)
        }
        func line(_ range: Double, _ input: Double, isHalf: Bool = false, _ knobs: [Knob], _ to: @escaping (Double) -> Double) -> StepCard.Graph { .curve(range: range, isHalf: isHalf, input: input, knobs: knobs, to: to) }
        /// Part of the way to `f`, where the transformation has an Amount below 1.
        func partly(_ f: String) -> [(String, String)] { t < 1 ? [("f", f), ("p'", "p+Amount*(f-p)")] : [("p'", f)] }

        switch kind {
        case .mirror:
            let share = simd_clamp(v, .zero, .one)
            return [card(.mirror, line(2.6, arriving.x, []) { $0 + (abs($0) - $0) * t * share.x }, across, [amount, Known("Fold", [share.x, share.y, share.z])], [("p'", "p+Amount*Fold*(abs(p)-p)")])]
        case .boxFold:
            let limit = max(a, 0.01), wall = max(limit * v.x, 0.01), isHall = b > 0.5
            func fold(_ x: Double) -> Double {
                guard isHall else { return 2 * min(max(x, -wall), wall) - x }
                let u = x + wall; return wall - abs(u - 4 * wall * (u / (4 * wall)).rounded(.down) - 2 * wall)
            }
            let knob = v.x > 0.05 ? [Knob(at: SIMD2(wall, mix(wall, fold(wall))), name: "Limit") { [1: $0.x / v.x] }] : []
            let rows = isHall ? [("u", "p+L"), ("m", "u-4*L*floor(u/(4*L))")] + partly("L-abs(m-2*L)") : partly("2*clamp(p,-L,L)-p")
            return [card(.box, line(wide(wall), arriving.x, knob) { mix($0, fold($0)) }, across, [amount, Known("Fold_Limit", limit), Known("Limit", [v.x, v.y, v.z])], [("L", "max(Fold_Limit*Limit,0.01)")] + rows)]
        case .planeFold:
            let n = SIMD3<Double>(spaceWarpUnitAxis(axis, for: kind)), along = simd_dot(arriving, n)
            return [card(.mirror, line(wide(a), along, [Knob(at: SIMD2(a, a), name: "Distance") { [1: middle($0)] }]) { $0 < a ? $0 - 2 * ($0 - a) * t : $0 }, String(localized: "Seen along the axis. What is behind the plane is mirrored to the front."),
                         [amount, Known("Distance", a)], also: ["n": .init(n)], [("s", "dot(p,n)"), ("k", "when(s,Distance,2*Amount*(s-Distance),0)"), ("p'", "p-k*n")])]
        case .mengerFold:
            return [card(.mirror, line(2.6, arriving.x, []) { mix($0, abs($0)) }, String(localized: "X, Y and Z all lose their minus sign. Then the three are put in order, largest first, which is a mirror along each diagonal."), [amount], partly("sort(abs(p))"))]
        case .offsetFold:
            return [card(.mirror, line(wide(v.x), arriving.x, [Knob(at: SIMD2(-v.x, mix(-v.x, 0)), name: "Offset") { [3: -$0.x] }]) { mix($0, abs($0 + v.x)) }, across, [amount, Known("Offset", [v.x, v.y, v.z])], partly("abs(p+Offset)"))]
        case .sphereFold:
            let low = max(a, 0.01), high = max(b, low + 0.01)
            func size(_ x: Double) -> Double { x < high ? high * high / max(x * x, low * low) : 1 }
            let to: (Double) -> Double = { $0 * mix(1, size($0)) }
            return [card(.ball, line(wide(high, high * high / low), r, isHalf: true, [Knob(at: SIMD2(low, to(low)), name: "Min") { [1: $0.x] }, Knob(at: SIMD2(high, high), name: "Max") { [2: middle($0)] }], to), String(localized: "Between Min and Max it is turned inside out. Nearer the middle than Min, it only grows."),
                         [amount, Known("Min_Radius", low), Known("Max_Radius", high)], [("r", "len(p)"), ("k", "when(r,Max_Radius,Max_Radius^2/max(r,Min_Radius)^2,1)"), ("p'", t < 1 ? "(1+Amount*(k-1))*p" : "k*p")])]
        case .inversion:
            let radius = max(a, 0.05), far = simd_length(arriving - v)
            return [card(.ball, line(wide(radius), far, isHalf: true, [Knob(at: SIMD2(radius, radius), name: "Radius") { [1: middle($0)] }]) { $0 * mix(1, min(max(radius * radius / max($0 * $0, 1e-6), 0.05), 20)) }, String(localized: "Seen from Centre: near goes far, and far comes near. At Radius nothing moves."),
                         [amount, Known("Radius", radius), Known("Centre", [v.x, v.y, v.z])], [("q", "p-Centre"), ("r", "len(q)"), ("k", "clamp(Radius^2/r^2,0.05,20)"), ("p'", t < 1 ? "Centre+(1+Amount*(k-1))*q" : "Centre+k*q")])]
        case .scale:
            return [card(.grow, line(2.6, arriving.x, [Knob(at: SIMD2(0.8, 0.8 * s), name: "Scale") { [0: $0.y / 0.8] }]) { $0 * s }, String(localized: "Everything grows away from the middle."), [Known("Scale", s)], [("p'", "Scale*p")])]
        case .translate:
            let by = SIMD2(v.x, v.y) * t
            return [card(.shift, .arrow(range: 2.6, from: SIMD2(arriving.x, arriving.y), by: by, knob: t > 0.05 ? Knob(at: by) { [3: $0.x / t, 4: $0.y / t] } : nil), String(localized: "Everything moves by the same arrow. This is X and Y."), [amount, Known("Offset", [v.x, v.y, v.z])], [("p'", "p+Amount*Offset")])]
        case .rotate:
            let n = SIMD3<Double>(spaceWarpUnitAxis(axis, for: kind)), u = simd_normalize(simd_cross(abs(n.y) < 0.9 ? SIMD3(0, 1, 0) : SIMD3(1, 0, 0), n)), before = atan2(simd_dot(arriving, simd_cross(n, u)), simd_dot(arriving, u))
            return [card(.turn, .dial(before: before, after: before + s * .pi / 180), String(localized: "Seen along the axis, in degrees. Everything turns by the same angle."), [Known("Angle", s)], also: ["α": .number(before * 180 / .pi)], [("α'", "α+Angle")])]
        case .tiling:
            // The first direction that repeats.
            guard let k = (0..<3).first(where: { v[$0] >= 0.05 }) else { return [] }
            let cell = max(max(a, 0.05) * v[k], 0.05), flips = b > 0.5, letter = ["x", "y", "z"][k]
            func fold(_ x: Double) -> Double { let i = (x / cell).rounded(), q = x - cell * i; return flips && abs(i).truncatingRemainder(dividingBy: 2) > 0.5 ? -q : q }
            let rows = [("k", "round(\(letter)/Size)")] + (flips ? [("t", "\(letter)-Size*k"), ("m", "abs(k)-2*floor(abs(k)/2)"), ("f", "when(m,0.5,t,-t)")] : [("f", "\(letter)-Size*k")]) + [("\(letter)'", t < 1 ? "\(letter)+Amount*(f-\(letter))" : "f")]
            return [card(.shift, line(wide(1.5 * cell), arriving[k], [Knob(at: SIMD2(cell / 2, cell / 2), name: "Cell") { [1: 2 * $0.x / v[k]] }]) { mix($0, fold($0)) }, String(localized: "This is \(letter.uppercased()). Every cell gets the same piece of space."), [amount, Known("Size", cell)], rows)]
        case .mandelboxStep:
            let limit = max(a, 0.01), high = max(v.x, 0.05), low = min(max(b, 0.01), 0.99 * high)
            let folded = 2 * simd_clamp(arriving, SIMD3(repeating: -limit), SIMD3(repeating: limit)) - arriving, far = simd_length(folded)
            func size(_ x: Double) -> Double { let c = min(max(x, low), high); return high * high / (c * c) }
            let thrown = folded * size(far)
            return [card(id: "box", name: String(localized: "Box Fold"), .box, line(wide(limit), arriving.x, [Knob(at: SIMD2(limit, limit), name: "Limit") { [1: middle($0)] }]) { 2 * min(max($0, -limit), limit) - $0 }, String(localized: "Mirrored back past the wall on either side."), [Known("Fold_Limit", limit)], [("p'", "2*clamp(p,-Fold_Limit,Fold_Limit)-p")]),
                    card(id: "ball", name: String(localized: "Sphere Fold"), .ball, line(wide(high, high * high / low), far, isHalf: true, [Knob(at: SIMD2(low, low * size(low)), name: "Min") { [2: $0.x] }, Knob(at: SIMD2(high, high), name: "Max") { [3: middle($0)] }]) { $0 * size($0) }, String(localized: "Between Min and Max it is turned inside out. Nearer the middle than Min, it only grows."),
                         [Known("Min_Radius", low), Known("Fixed_Radius", high)], [("r", "len(p)"), ("k", "Fixed_Radius^2/clamp(r,Min_Radius,Fixed_Radius)^2"), ("p'", "k*p")], point: folded),
                    card(id: "grow", name: String(localized: "Grow and Add the Start"), .grow, line(max(4.4, 1.15 * (abs(0.7 * s) + abs(begun.x))), thrown.x, [Knob(at: SIMD2(0.7, 0.7 * s + begun.x), name: "Scale") { [0: ($0.y - begun.x) / 0.7] }]) { $0 * s + begun.x }, String(localized: "Grows by Scale, then moves by where the point began. This is X."), [Known("Scale", s)], [("p'", "Scale*p+p₀")], point: thrown)]
        case .mandelbulbStep:
            // The same as in the Mandelbulb itself. Past Bailout nothing is done.
            var values = [Float](repeating: 0, count: 16); values[0] = strength; values[8] = p2; values[9] = axis.x; values[10] = axis.y; values[11] = axis.z
            guard r <= max(a, 1.5), let steps = SteppedFormula(type: .mandelbulb, values: values, passes: 1) else { return [] }
            var after = at(arriving); steps.take(0, 1, &after)
            let fields: [Int: SpaceWarpField] = [0: .strength, 9: .axisX, 10: .axisY, 11: .axisZ]
            return steps.cards(.power, before: at(arriving)).map { .init(card: $0, point: at(arriving), fields: fields) } + steps.cards(.add, before: after).map { .init(card: $0, point: after, fields: fields) }
        default: return []
        }
    }
}
