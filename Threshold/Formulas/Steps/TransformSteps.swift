import Foundation
import simd

/// The scene's own transformations as a list of steps, in the order a point goes through them. Groups are written out, round by round.
/// This side follows one point. TransformStepsShader.swift does the same for the picture, with the app's own shader functions.
struct TransformSteps: Sendable, Equatable {
    struct Step: Sendable, Equatable {
        /// Which of `ops`, and in which round of its group.
        let op: Int, round: Int, rounds: Int
        /// Whether a group begins here, and whether the point its group began with is added after it.
        let isFirst: Bool, adds: Bool
    }
    /// One transformation, or a group of them.
    struct Run: Sendable, Equatable { let first: Int, length: Int, rounds: Int, isGroup: Bool, adds: Bool }

    let ops: [SpaceWarpOpValue], steps: [Step], runs: [Run]
    static let none = TransformSteps([])

    /// Leaves out what is switched off or does nothing, as the packed stack does, except for the one asked to stay.
    init(_ stack: [SpaceWarpOpValue], keeping kept: UUID? = nil) {
        var all = stack.filter { SpaceWarpKind(rawValue: $0.type) != nil && ($0.id == kept || $0.isEffectivelyEnabled && !SpaceWarpStackSimplifier.isSkipped($0)) }
        if all.packedSlotTotal > Int(kMaxSpaceWarpOps) { all = spaceWarpOpsFittingGPUCap(all) }
        var steps: [Step] = [], runs: [Run] = [], i = 0
        while i < all.count {
            let group = all[i].groupID; var end = i + 1
            if group != nil { while end < all.count, all[end].groupID == group { end += 1 } }
            let run = Run(first: i, length: end - i, rounds: group == nil ? 1 : all[i].effectiveGroupIterations, isGroup: group != nil, adds: group != nil && all[i].effectiveGroupMode == .mandelboxRecurrence)
            for round in 0..<run.rounds { for k in i..<end { steps.append(Step(op: k, round: round, rounds: run.rounds, isFirst: run.isGroup && round == 0 && k == i, adds: run.adds && k == end - 1)) } }
            runs.append(run); i = end
        }
        ops = all; self.steps = steps; self.runs = runs
    }
    /// The kinds there are, a bit for each.
    var kinds: Int32 { ops.reduce(0) { $0 | 1 << $1.type } }

    /// Takes step `i`, or a share `f` of it.
    func take(_ i: Int, _ f: Double = 1, _ z: inout SteppedFormula.Point) {
        let step = steps[i], op = ops[step.op], start = begun(i, z)
        if step.isFirst { z.begun = start }
        let own = f < 1 ? op.part(f) : op, from = z.place, (to, stretch) = (own ?? op).moved(z.place, z.stretch, start: start)
        z.place = own == nil ? from + (to - from) * f : to; z.stretch = own == nil ? z.stretch + (stretch - z.stretch) * f : stretch
        if step.adds { z.place += f * start.place; z.stretch += f * start.stretch }
    }
    /// The point that step `i` adds, if it adds one: where its group began, or for a step on its own, where all of them did.
    func begun(_ i: Int, _ z: SteppedFormula.Point) -> SteppedFormula.Point.Begun {
        steps[i].isFirst ? .init(place: z.place, stretch: z.stretch) : ops[steps[i].op].groupID == nil ? .init(place: z.from, stretch: 1) : z.begun
    }

    /// Where a point is when it first comes to one transformation of a stack, on or off, and the point that one would add.
    static func arriving(at id: UUID, in stack: [SpaceWarpOpValue], from: SIMD3<Double>) -> (place: SIMD3<Double>, start: SIMD3<Double>) {
        let all = TransformSteps(stack, keeping: id); var z = SteppedFormula.Point(from, near: 1)
        for (i, step) in all.steps.enumerated() {
            if all.ops[step.op].id == id { return (z.place, all.begun(i, z).place) }
            all.take(i, 1, &z)
        }
        return (from, from)
    }
}

extension SpaceWarpOpValue {
    /// The same with only so much of its effect, for those that come from doing nothing by one number. The others have no way
    /// there of their own, and points go straight from before to after.
    func part(_ f: Double) -> SpaceWarpOpValue? {
        switch kind {
        case .scale, .mandelboxStep, .spiralRepeat, .juliaStep, .helicalRepeat, .mandelbulbStep, .ringWrap, .mobius: return nil
        default: var op = self; op.strength *= Float(f); return op
        }
    }

    /// Where it brings a point, and how much the space around that is stretched then.
    fileprivate func moved(_ p: SIMD3<Double>, _ before: Double, start: SteppedFormula.Point.Begun) -> (SIMD3<Double>, Double) {
        let to = moved(p, start: start.place)
        switch kind {
        case .mirror, .boxFold, .kaleidoscope, .planeFold, .mengerFold, .tiling, .offsetFold, .rotate, .translate, .helicalRepeat, .icosahedralCut: return (to, before)
        case .scale: return (to, before * max(abs(Double(strength)), 1e-3))
        default:
            // Measured on both sides of the point, so that a fold or a tear beside it has no say.
            let h = 1e-4 * max(simd_length(p), 1)
            var own = 0.0
            for k in 0..<3 {
                var e = SIMD3<Double>.zero; e[k] = h
                let over: Double = simd_distance(moved(p + e, start: start.place), to), under: Double = simd_distance(moved(p - e, start: start.place), to)
                let one: Double = min(over, under) / h
                own = one.isFinite && own.isFinite ? max(own, one) : .infinity
            }
            let adds = kind == .mandelboxStep || kind == .mandelbulbStep && p2 <= 0.5 && simd_length(p) <= max(Double(p1), 1.5)
            return (to, before * max(own.isFinite ? own : 1, 1e-3) + (adds ? start.stretch : 0))
        }
    }

    /// What the shader functions in FractalCommon.h do to a point. FormulaStepsTests compares the two.
    func moved(_ p: SIMD3<Double>, start: SIMD3<Double>) -> SIMD3<Double> {
        typealias V = SIMD3<Double>
        let s = Double(strength), t = min(max(s, 0), 1), a = Double(p1), b = Double(p2), v = V(Double(axis.x), Double(axis.y), Double(axis.z)), n = V(spaceWarpUnitAxis(axis, for: kind)), along = simd_dot(p, n)
        func turned(_ angle: Double) -> V {
            let c: Double = cos(angle), w: Double = sin(angle), kept: V = n * (along * (1 - c))
            return p * c + simd_cross(n, p) * w + kept
        }
        func grown(_ q: V, _ inner: Double, _ outer: Double) -> V { 
            let r2: Double = simd_length_squared(q), far: Double = outer * outer
            guard r2 < far else { return q }
            let by: Double = far / max(r2, inner * inner)
            return q * (1 + (by - 1) * t)
        }
        switch kind {
        case .twist: return s > 0 ? turned((b > 0.5 ? -1.5 : 1.5) * s * along) : p
        case .bend:
            guard s > 0 else { return p }
            let across = p - along * n, r = simd_length(across), angle = 1.5 * s * r
            let up: V = n * (along * cos(angle)), out: V = r > 1e-6 ? across * (along * sin(angle) / r) : .zero
            return across + up + out
        case .mirror, .mengerFold, .offsetFold: return TransformGuideArt.coordinateFold(p, op: self)
        case .boxFold:
            let wall = simd_max(max(a, 0.01) * v, V(repeating: 0.01)), u = p + wall
            let cell: V = wall * 4, cells: V = (u / cell).rounded(.down), inCell: V = u - cell * cells - wall * 2
            let repeated: V = wall - simd_abs(inCell), once: V = simd_clamp(p, -wall, wall) * 2 - p, to: V = b > 0.5 ? repeated : once
            return p + (to - p) * t
        case .sphereFold: let inner = max(a, 0.01); return grown(p, inner, max(b, inner + 0.01))
        case .circle: let inner = max(a, 0.05); return along * n + grown(p - along * n, inner, max(b, inner + 0.05))
        case .inversion: return TransformGuideArt.inversion(p, op: self)
        case .kaleidoscope: return TransformGuideArt.kaleidoscope(p, op: self)
        case .ripple: return s > 0 ? p + n * (s * sin(along * max(a, 0.01) + b * .pi / 180)) : p
        case .shells, .scaleRepeat: let r = simd_length(p); return r < 1e-10 ? p : p * (TransformGuideArt.repeatRadius(r, op: self) / r)
        case .coxeter, .icosahedralCut:
            let orders = TransformGuideArt.coxeterOrders(self), size = Float(TransformGuideArt.coxeterSize(self)), third = kind == .coxeter ? max(axis.x.rounded(), 0) : 0
            let mirrors = coxeterHoneycombMirrors(p: Float(orders.p), q: Float(orders.q), r: third, size: size) ?? coxeterMirrors(p: Float(orders.p), q: Float(orders.q), size: size)
            let c = cos(v.z), w = sin(v.z), upright = V(c * p.x - w * p.z, p.y, w * p.x + c * p.z), from = SIMD3<Float>(upright); var to = from
            _ = TransformGuideArt.CoxeterFold(mirrors).trace(from) { to = $0 }
            let x = Double(to.x), z = Double(to.z), back = V(c * x + w * z, Double(to.y), c * z - w * x)
            return p + (back - p) * t
        case .planeFold: return along < a ? p - n * (2 * (along - a) * t) : p
        case .tiling:
            var to = p
            for k in 0..<3 where v[k] >= 0.05 {
                let cell = max(max(a, 0.05) * v[k], 0.05), i = (p[k] / cell).rounded(), q = p[k] - cell * i; to[k] = b > 0.5 && abs(i).truncatingRemainder(dividingBy: 2) > 0.5 ? -q : q
            }
            return p + (to - p) * t
        case .scale: return p * s
        case .mandelboxStep: return TransformGuideArt.MandelboxMap(self).stages(p).scaled + start
        case .compressionShells: return TransformGuideArt.compressionShells(p, op: self)
        case .rotate: return turned(s * .pi / 180)
        case .translate: return p + v * t
        case .vortex: return TransformGuideArt.vortex(p, op: self)
        case .spiralRepeat: return TransformGuideArt.spiralRepeat(p, op: self)
        case .juliaStep: return TransformGuideArt.juliaStep(p, op: self)
        case .pinchBulge: return TransformGuideArt.pinchBulge(p, op: self)
        case .helicalRepeat: return TransformGuideArt.helicalRepeat(p, op: self)
        case .mandelbulbStep: return TransformGuideArt.mandelbulbStep(p, origin: start, op: self)
        case .ringWrap: return TransformGuideArt.ringWrap(p, op: self)
        case .rotate4D: return TransformGuideArt.rotate4D(p, op: self)
        case .mobius: return TransformGuideArt.mobius(p, op: self)
        }
    }
}
