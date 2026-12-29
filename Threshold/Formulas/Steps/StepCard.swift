import Foundation
import simd

/// What the page shows of one step: a graph or two, the numbers it reads, and its math.
struct StepCard: Identifiable {
    /// A handle on a graph. `write` turns where it was dragged into values, by number.
    struct Knob { let at: SIMD2<Double>; var name: String?; let write: (SIMD2<Double>) -> [Int: Double] }
    enum Graph {
        /// Where a place along the bottom goes. `isHalf` for distances, which have no left side. `input` is the followed point's.
        case curve(range: Double, isHalf: Bool, input: Double, knobs: [Knob], to: (Double) -> Double)
        /// Everything moves by one arrow, seen along Z.
        case arrow(range: Double, from: SIMD2<Double>, by: SIMD2<Double>, knob: Knob?)
        /// An angle before and after.
        case dial(before: Double, after: Double)
        /// A cut through the starting shape. `distance` is negative inside.
        case cut(range: Double, at: SIMD2<Double>, knob: Knob?, distance: (SIMD2<Double>) -> Double)
    }
    let id: String, title: String
    /// Nil is the starting shape.
    let kind: FormulaStepKind?
    var graph: Graph
    /// Which of the formula's numbers it reads, for sliders.
    var numbers: [Int] = []
    var note: String?
    var sums: StepSums
}

extension SteppedFormula {
    /// Whatever is past a wall comes back.
    private static func folded(_ a: Double, _ b: Double, _ x: Double) -> Double { 2 * min(max(x, a), b) - x }
    private static func wide(_ v: Double...) -> Double { max(2.6, 1.35 * (v.map(abs).max() ?? 0)) }

    /// The cards of one kind of step, with the followed point as it is before that step.
    func cards(_ kind: FormulaStepKind, before z: Point) -> [StepCard] {
        let r = simd_length(z.place), axes = ["X", "Y", "Z"], letters = ["x", "y", "z"]
        typealias Known = StepSums.Known
        switch kind {
        case .turn:
            let to = (turn ?? matrix_identity_double3x3) * z.place
            return [StepCard(id: "turn", title: String(localized: "Turn"), kind: kind, graph: .dial(before: atan2(z.q.y, z.q.x), after: atan2(to.y, to.x)),
                             note: String(localized: "Seen from above. Everything turns by the same angle."), sums: StepSums(rows: []))]
        case .box:
            if type == .mandelbox {
                let limit = p[1], knob = StepCard.Knob(at: SIMD2(limit, limit), name: "Limit") { [1: max(($0.x + $0.y) / 2, 0.05)] }
                return [StepCard(id: "box", title: String(localized: "Box Fold, X, Y and Z"), kind: kind, graph: .curve(range: Self.wide(limit), isHalf: false, input: z.q.x, knobs: [knob]) { Self.folded(-limit, limit, $0) },
                                 numbers: [1], note: String(localized: "Mirrored back past the wall on either side."), sums: StepSums(numbers: [Known("Limit", limit)], rows: [("p'", "2*clamp(p,-Limit,Limit)-p")]))]
            }
            let (low, high) = walls
            return (0..<3).map { k in
                let a = low[k], b = high[k], title = String(localized: "Box Fold, \(axes[k])"), x = letters[k]
                if type == .kleinian {
                    let knobs = (a < b ? [StepCard.Knob(at: SIMD2(a, a), name: "Min") { [k: ($0.x + $0.y) / 2] }] : []) + [StepCard.Knob(at: SIMD2(b, b), name: "Max") { [k + 4: ($0.x + $0.y) / 2] }]
                    return StepCard(id: "box\(k)", title: title, kind: kind, graph: .curve(range: 2.6, isHalf: false, input: z.q[k], knobs: knobs) { Self.folded(a, b, $0) }, numbers: [k, k + 4],
                                    note: a < b ? String(localized: "Mirrored back past Min and Max.") : String(localized: "Min is not below Max, so everything is mirrored at Max."),
                                    sums: StepSums(numbers: [Known("Min", a), Known("Max", b)], rows: [("\(x)'", "2*min(max(\(x),Min),Max)-\(x)")]))
                }
                return StepCard(id: "box\(k)", title: title, kind: kind, graph: .curve(range: Self.wide(b), isHalf: false, input: z.q[k], knobs: [.init(at: SIMD2(b, b), name: "Size") { [1 + k: max(($0.x + $0.y) / 2, 0)] }]) { Self.folded(a, b, $0) },
                                numbers: [1 + k], note: String(localized: "Mirrored back past the wall on either side."), sums: StepSums(numbers: [Known("Size", b)], rows: [("\(x)'", "2*clamp(\(x),-Size,Size)-\(x)")]))
            }
        case .ball:
            let title = String(localized: "Sphere Fold")
            if type == .mandelbox {
                let s = max(p[2], 1e-4), inner = s * s
                return [StepCard(id: "ball", title: title, kind: kind, graph: .curve(range: Self.wide(s, s > 0.38 ? 1 / s : 1), isHalf: true, input: r, knobs: [.init(at: SIMD2(s, s * min(max(1 / inner, 1), 1 / inner)), name: "Sphere") { [2: max($0.x, 0.01)] }]) { $0 * min(max(1 / max($0 * $0, inner), 1), 1 / inner) },
                                 numbers: [2], note: s < 1 ? String(localized: "Turned inside out between Sphere and 1. Nearer the middle than Sphere, it only grows.") : String(localized: "Sphere is above 1, so everything only shrinks by the same amount."),
                                 sums: StepSums(numbers: [Known("Sphere", s)], rows: [("r", "len(p)"), ("k", "min(max(1/max(r^2,Sphere^2),1),1/Sphere^2)"), ("p'", "k*p"), ("w'", "k*w")]))]
            }
            if type == .mengerSphere {
                return [StepCard(id: "ball", title: title, kind: kind, graph: .curve(range: 2.6, isHalf: true, input: r, knobs: []) { $0 < 1 && $0 > 1e-3 ? 1 / $0 : $0 }, note: String(localized: "Inside the ball of size 1, near goes far. Outside, nothing changes."),
                                 sums: StepSums(rows: [("r", "len(p)"), ("k", "when(r,1,1/r^2,1)"), ("p'", "k*p"), ("w'", "k*w+1")]))]
            }
            let i = type == .kleinian ? 3 : 0, size = max(p[i], 0), edge = size.squareRoot()
            return [StepCard(id: "ball", title: title, kind: kind, graph: .curve(range: Self.wide(edge), isHalf: true, input: r, knobs: [.init(at: SIMD2(edge, edge), name: "Sphere") { let e = max(($0.x + $0.y) / 2, 0.1); return [i: e * e] }]) { $0 * max(size / max($0 * $0, 1e-6), 1) },
                             numbers: [i], note: String(localized: "Near the middle goes far out. Outside, nothing changes."),
                             sums: StepSums(numbers: [Known("Sphere", size)], rows: [("r", "len(p)"), ("k", "max(Sphere/r^2,1)"), ("p'", "k*p"), ("w'", "k*w")]))]
        case .mirror:
            return [StepCard(id: "mirror", title: String(localized: "Mirrors"), kind: kind, graph: .curve(range: 2.6, isHalf: false, input: z.q.x, knobs: []) { abs($0) },
                             note: String(localized: "X, Y and Z all lose their minus sign. Then the three are put in order, largest first, which is a mirror along each diagonal."), sums: StepSums(rows: [("p'", "sort((abs(x),abs(y),abs(z)))")]))]
        case .grow where type == .mandelbox:
            let s = p[3] / max(p[0], 1e-4), from = z.from.x, d = max(p[0], 1e-4)
            return [StepCard(id: "grow", title: String(localized: "Grow and Add the Start"), kind: kind, graph: .curve(range: max(4.4, 1.15 * (abs(0.7 * s) + abs(from))), isHalf: false, input: z.q.x, knobs: [.init(at: SIMD2(0.7, 0.7 * s + from), name: "Scale") { [3: ($0.y - from) / 0.7 * d] }]) { $0 * s + from },
                             numbers: [3, 0], note: String(localized: "Grows by Scale over Min Distance, then moves by where the point began. This is X."),
                             sums: StepSums(numbers: [Known("Scale", p[3]), Known("Min_Distance", d)], rows: [("s", "Scale/Min_Distance"), ("p'", "s*p+p₀"), ("w'", "abs(s)*w+1")]))]
        case .grow:
            let s = p[0]
            return (0..<3).map { k in
                let o = p[1 + k], c = o * (s - 1), jumps = type != .octahedron && k == 2, x = letters[k]
                let knobs = [StepCard.Knob(at: SIMD2(o, o), name: "Offset") { [1 + k: max(($0.x + $0.y) / 2, 0)] }] + (k == 0 ? [StepCard.Knob(at: SIMD2(o + 0.8, o + 0.8 * s), name: "Scale") { [0: max(($0.y - o) / 0.8, 1.05)] }] : [])
                let rows = jumps ? [("c", "Offset*(Scale-1)"), ("t", "Scale*\(x)-c"), ("\(x)'", "when(t,-c/2,t+c,t)")] : [("c", "Offset*(Scale-1)"), ("\(x)'", "Scale*\(x)-c")]
                return StepCard(id: "grow\(k)", title: String(localized: "Grow, \(axes[k])"), kind: kind, graph: .curve(range: max(3.6, 1.5 * o), isHalf: false, input: z.q[k], knobs: knobs) { let y = $0 * s - c; return jumps && y < -0.5 * c ? y + c : y },
                                numbers: k == 0 ? [0, 1] : [1 + k], note: jumps ? String(localized: "Grows away from Offset. The jump is what cuts the holes.") : String(localized: "Everything grows away from Offset, which stays put."),
                                sums: StepSums(numbers: [Known("Scale", s), Known("Offset", o)], rows: rows + (k == 0 ? [("w'", kinds.contains(.ball) ? "abs(Scale)*w" : "abs(Scale)*w+1")] : [])))
            }
        case .press:
            let share = p[4], ball = p[5]
            return [StepCard(id: "press", title: String(localized: "Press onto a Ball"), kind: kind, graph: .curve(range: Self.wide(ball), isHalf: true, input: r, knobs: []) { $0 * (1 - share) + ball * share },
                             note: String(localized: "Every point is drawn towards one ball."), sums: StepSums(numbers: [Known("Projection", share), Known("Radius", ball)], rows: [("r", "len(p)"), ("k", "1+Projection*(Radius/r-1)"), ("p'", "k*p")]))]
        case .shift:
            return [StepCard(id: "shift", title: String(localized: "Shift"), kind: kind, graph: .arrow(range: 2.6, from: SIMD2(z.q.x, z.q.y), by: SIMD2(p[4], p[5]), knob: .init(at: SIMD2(p[4], p[5])) { [4: $0.x, 5: $0.y] }),
                             numbers: [4, 5, 6], note: String(localized: "Everything moves by the same arrow. This is X and Y."), sums: StepSums(numbers: [Known("Julia", [p[4], p[5], p[6]])], rows: [("p'", "p+Julia")]))]
        case .power where type == .quaternionJulia:
            let side = simd_length(SIMD3(z.q.y, z.q.z, z.q.w)), angle = atan2(side, z.q.x)
            return [StepCard(id: "power", title: String(localized: "Distance Squared"), kind: kind, graph: .curve(range: 2.2, isHalf: true, input: simd_length(z.q), knobs: []) { $0 * $0 },
                             note: String(localized: "Inside 1 it shrinks, outside 1 it runs away. That is why the ball has size 1."), sums: StepSums(rows: [("r", "len(q)"), ("q'", "(a^2-len(v)^2,2*a*v)"), ("w'", "2*r*w")], note: String(localized: "q is (a, v): a is the real part, v the three imaginary ones."))),
                    StepCard(id: "angle", title: String(localized: "Angle Doubled"), kind: kind, graph: .dial(before: angle, after: 2 * angle),
                             note: String(localized: "The angle away from the real axis is doubled, so the space folds over itself once."), sums: StepSums(rows: [("α", "angle(a,len(v))"), ("α'", "2*α")]))]
        case .power:
            let n = p[0], steep = 1.08, around = atan2(z.q.y, z.q.x), up = asin(min(max(z.q.z / max(r, 1e-9), -1), 1)), cosine = p[5] > 0.5
            let times = n.formatted(.number.precision(.fractionLength(0...1)))
            return [StepCard(id: "power", title: String(localized: "Distance to a Power"), kind: kind, graph: .curve(range: 2.2, isHalf: true, input: r, knobs: [.init(at: SIMD2(steep, pow(steep, n)), name: "Power") { [0: min(max(log(max($0.y, 1.01)) / log(steep), 2), 32)] }]) { pow($0, n) },
                             numbers: [0], note: String(localized: "Inside 1 it shrinks, outside 1 it runs away. That is why the ball has size 1."), sums: StepSums(numbers: [Known("Power", n)], rows: [("r", "len(p)"), ("r'", "r^Power"), ("w'", "Power*r^(Power-1)*w")])),
                    StepCard(id: "around", title: String(localized: "Angle around Z"), kind: kind, graph: .dial(before: around, after: around * n + p[4]), numbers: [4],
                             note: String(localized: "Seen from above. The angle is taken \(times) times, so \(times) parts of the space land on top of each other."), sums: StepSums(numbers: [Known("Power", n), Known("Rotation", p[4])], rows: [("φ", "angle(x,y)"), ("φ'", "Power*φ+Rotation")])),
                    StepCard(id: "up", title: String(localized: "Angle Up and Down"), kind: kind, graph: .dial(before: up, after: cosine ? .pi / 2 - (.pi / 2 - up) * n : up * n),
                             note: String(localized: "Seen from the side. The same is done to the angle above the ground."), sums: StepSums(numbers: [Known("Power", n)], rows: [("θ", cosine ? "acos(z/len(p))" : "asin(z/len(p))"), ("θ'", "Power*θ")]))]
        case .add where type == .quaternionJulia:
            return [StepCard(id: "add", title: String(localized: "Add C"), kind: kind, graph: .arrow(range: 2.2, from: SIMD2(z.q.x, z.q.y), by: SIMD2(p[0], p[1]), knob: .init(at: SIMD2(p[0], p[1])) { [0: $0.x, 1: $0.y] }),
                             numbers: [0, 1, 2, 3], note: String(localized: "Every point moves by the same arrow, C. Real is across, Imaginary I is up."), sums: StepSums(numbers: [Known("C", [p[0], p[1], p[2], p[3]])], rows: [("q'", "q+C")]))]
        case .add:
            if p[8] > 0.5 {
                return [StepCard(id: "add", title: String(localized: "Add a Constant"), kind: kind, graph: .arrow(range: 2.2, from: SIMD2(z.q.x, z.q.y), by: SIMD2(p[9], p[10]), knob: .init(at: SIMD2(p[9], p[10])) { [9: $0.x, 10: $0.y] }),
                                 numbers: [9, 10, 11], note: String(localized: "Everything moves by the same arrow. This is X and Y."), sums: StepSums(numbers: [Known("C", [p[9], p[10], p[11]])], rows: [("p'", "p+C"), ("w'", "w+1")]))]
            }
            return [StepCard(id: "add", title: String(localized: "Add the Start"), kind: kind, graph: .arrow(range: 2.2, from: SIMD2(z.q.x, z.q.y), by: SIMD2(z.from.x, z.from.y), knob: nil),
                             note: String(localized: "Each point moves by the place where it began. This is X and Y."), sums: StepSums(rows: [("p'", "p+p₀"), ("w'", "w+1")]))]
        }
    }

    /// The starting shape's card, for the point as it is after `position` steps.
    func startCard(_ z: Point, after position: Double, seed: FormulaSeed) -> StepCard {
        typealias Known = StepSums.Known
        // Round shapes are cut along the axis they are round about, the others across it.
        let isRound = seed == .own ? type != .theliPseudoKleinian && type != .constructionPrimitive : [.ball, .ring, .column, .slab].contains(seed)
        let isJulia = type == .quaternionJulia && seed == .own
        let at = isJulia ? SIMD2(z.q.x, simd_length(SIMD3(z.q.y, z.q.z, z.q.w))) : isRound ? SIMD2(simd_length(SIMD2(z.q.x, z.q.y)), z.q.z) : SIMD2(z.q.x, z.q.z)
        let distance: (SIMD2<Double>) -> Double = { v in
            // Only the shape: a point that did not go through any step.
            var plain = self; plain.p[13] = type == .kleinian ? 1 : p[13]
            var place = Point(SIMD3(v.x, isRound ? 0 : z.q.y, v.y), near: type == .mandelbox ? 1 : 1e20); if isJulia { place.q = SIMD4(v.x, v.y, 0, 0) }
            if type == .theliPseudoKleinian, seed == .own { let (a, n) = sponge(place.place); return (a - p[13]) / pow(max(abs(p[12]), 1e-4), Double(n)) }
            // Later the Mandelbox's ball is a little larger, which its own distance knows.
            if type == .mandelbox, seed == .own { return simd_length(place.place) - abs(p[3] - 1) - z.w * pow(max(abs(p[3]), 1e-6), 1 - passed(position)) }
            return plain.distance(place, after: 0, seed: seed)
        }
        /// The formula reckons as if nothing came before it.
        func done(_ card: StepCard) -> StepCard {
            guard abs(z.stretch - 1) > 1e-6 else { return card }
            var card = card; let more = String(localized: "Your transformations stretched the space around the point ×\(z.stretch.formatted(.number.precision(.significantDigits(1...3)))) before that, so in the scene the distance is that much smaller.")
            if card.note == nil { card.note = more } else { card.sums.note = card.sums.note.map { $0 + " " + more } ?? more }; return card
        }
        var card = StepCard(id: "start", title: String(localized: "The Starting Shape"), kind: nil, graph: .cut(range: 2.6, at: at, knob: nil, distance: distance), sums: StepSums(rows: []))
        if seed != .own {
            card.sums.rows = [("d", "0.6*s/w")]; card.sums.also = ["s": .number(Self.distance(to: seed, z.place, size: seedSize))]
            card.note = String(localized: "s is how far the point is from this shape now. Divided by w, that is how far it was where it began.")
            return done(card)
        }
        func cut(_ range: Double, _ knob: StepCard.Knob? = nil) -> StepCard.Graph { .cut(range: range, at: at, knob: knob, distance: distance) }
        switch type {
        case .kleinian:
            card.graph = cut(max(2.6, 1.3 * p[7]), .init(at: SIMD2(p[7], -1.6), name: "Radius") { [7: max(abs($0.x), 0.01)] }); card.numbers = [7]
            card.sums = StepSums(numbers: [Known("Radius", p[7])], rows: [("R", "sqrt(x^2+y^2)"), ("d", "0.7*max(R-Radius,R*z/len(p))/w")] + (guardsMiddle ? [("d'", "min(d,0.5*sqrt(n))")] : []))
            if guardsMiddle { card.note = String(localized: "n is the nearest the point came to the middle of a sphere, squared. It keeps you out of the empty middle when a Min is above its Max.") }
        case .theliPseudoKleinian:
            let (a, n) = sponge(z.place)
            card.graph = cut(Self.wide(1.4 * p[13]), .init(at: SIMD2(p[8] + p[13], p[10])) { [13: max($0.x - p[8], 0)] }); card.numbers = [11, 12, 13]
            card.sums = StepSums(numbers: [Known("Scale", p[12]), Known("Offset", p[13]), Known("Skin", p[7])], also: ["m": .number(a), "j": .number(Double(n))], rows: [("d", "abs(0.5*(m-Offset)/(Scale^j*w)-Skin)")],
                                 note: String(localized: "m is what is left of the point after j rounds of the sponge’s own mirrors and growth."))
        case .mandelbox:
            card.graph = cut(1.25 * (abs(p[3] - 1) + min(z.w * pow(max(abs(p[3]), 1e-6), 1 - passed(position)), 40)))
            card.sums = StepSums(numbers: [Known("Scale", p[3])], also: ["j": .number(passed(position))], rows: [("r", "len(p)"), ("d", p[4] > 0 ? "(r-abs(Scale-1)-w*abs(Scale)^(1-j))/max(n,w)" : "(r-abs(Scale-1))/w-abs(Scale)^(1-j)")], note: String(localized: "j is the number of rounds so far."))
        case .mandelbulb:
            card.graph = cut(2.2); card.sums = StepSums(numbers: [Known("Step", max(p[2], 0.01)), Known("Limit", p[1])], rows: [("r", "len(p)"), ("d", "0.5*Step*r*ln(r)/w")] + (simd_length(z.place) > p[1] ? [("d'", "min(d,r-0.9*Limit)")] : []))
        case .constructionPrimitive: card.graph = cut(max(2.6, 1.6 * p[1])); card.sums = StepSums(also: ["s": .number(distance(at))], rows: [("d", "s")], note: String(localized: "s is how far the point is from this shape now."))
        case .quaternionJulia: card.graph = cut(2.2); card.sums = StepSums(rows: [("r", "len(q)"), ("d", "0.25*r*ln(r^2)/w")])
        default: card.graph = cut(2.2); card.sums = StepSums(rows: [("r", "len(p)"), ("d", "(r-1)/w")])
        }
        return done(card)
    }

    // MARK: - Words

    /// What a step is called, and what it does the first time and after that.
    func words(_ kind: FormulaStepKind, again: Bool) -> (title: String, text: String) {
        switch kind {
        case .turn: return (String(localized: "Turn"), String(localized: "Everything turns by the same angle around the middle."))
        case .box: return (String(localized: "Box Fold"), again ? String(localized: "The same mirrors again, now acting on what is already folded.") : String(localized: "Whatever is past a wall of the box is mirrored back."))
        case .ball:
            if type == .mandelbox { return (String(localized: "Sphere Fold"), again ? String(localized: "Thrown outwards again.") : String(localized: "Whatever is near the middle is thrown outwards.")) }
            return (String(localized: "Sphere Fold"), again ? String(localized: "Inside out again, so finer copies appear.") : String(localized: "Whatever is inside the sphere is turned inside out."))
        case .mirror: return (String(localized: "Mirrors"), again ? String(localized: "The same mirrors again.") : String(localized: "The space is folded along six mirrors, so eight corners times six become one."))
        case .grow:
            if type == .mandelbox { return (String(localized: "Grow and Add the Start"), again ? String(localized: "Grown and moved again, so the next folds cut finer.") : String(localized: "Everything grows, then each point is moved by the place it began.")) }
            return (String(localized: "Grow"), again ? String(localized: "Growing once more, so the next mirrors cut finer.") : type == .octahedron ? String(localized: "Everything grows away from one fixed place.") : String(localized: "Everything grows away from one fixed place, and a jump along Z makes the holes."))
        case .press: return (String(localized: "Press onto a Ball"), again ? String(localized: "Onto the shell again.") : String(localized: "Every point is drawn towards one round shell."))
        case .shift: return (String(localized: "Shift"), again ? String(localized: "The same shift again.") : String(localized: "Everything moves a little to one side, which breaks the symmetry."))
        case .power:
            if type == .quaternionJulia { return (String(localized: "Square"), again ? String(localized: "Squared again.") : String(localized: "Each point is multiplied by itself, in four dimensions: distance squared, angle doubled.")) }
            return (String(localized: "Raise to a Power"), again ? String(localized: "Wrapped around itself again.") : String(localized: "The distance is raised to a power and both angles are multiplied, which wraps the space around itself."))
        case .add:
            if type == .quaternionJulia { return (String(localized: "Add C"), again ? String(localized: "Moved by C again. Points that got away are left alone.") : String(localized: "The whole space moves by one arrow, C. What still stays inside the ball is solid.")) }
            if p[8] > 0.5 { return (String(localized: "Add a Constant"), String(localized: "Everything moves by the same arrow. What still stays inside the ball is solid.")) }
            return (String(localized: "Add the Start"), again ? String(localized: "Moved by the start again. Points that got away are left alone.") : String(localized: "Each point moves by the place where it began. What still stays inside the ball is solid."))
        }
    }
    /// What the formula starts from.
    var start: String {
        switch type {
        case .kleinian: String(localized: "A solid column with a flat top. Every copy in the scene comes from folding it.")
        case .theliPseudoKleinian: String(localized: "A Menger sponge, a cube with square tunnels. Only its skin is drawn.")
        case .mandelbox: String(localized: "A big ball, its size set by Scale. Each round eats more of it away.")
        case .mandelbulb: String(localized: "A ball of size 1. There are no mirrors here: the bulbs come from wrapping the space around itself.")
        case .quaternionJulia: String(localized: "A ball of size 1. Only two things are ever done to it: square, and add C.")
        case .constructionPrimitive: FractalPrimitiveKind(rawSelector: Float(p[0]))?.summary ?? ""
        default: String(localized: "A plain ball. The edges and holes all come from the mirrors.")
        }
    }
}

extension FormulaSeed {
    var name: String {
        switch self {
        case .own: String(localized: "Its Own Shape")
        case .ball: String(localized: "Ball")
        case .box: String(localized: "Box")
        case .ring: String(localized: "Ring")
        case .column: String(localized: "Column")
        case .octahedron: String(localized: "Octahedron")
        case .cross: String(localized: "Crossing Bars")
        case .slab: String(localized: "Flat Slab")
        case .sponge: String(localized: "Menger Sponge")
        }
    }
}
