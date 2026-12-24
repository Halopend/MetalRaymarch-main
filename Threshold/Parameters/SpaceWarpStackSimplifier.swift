//
//  SpaceWarpStackSimplifier.swift
//  Threshold
//
//  Semi-automatic algebraic collapse of the space-warp stack. Adjacent operators
//  that compose to a SINGLE equivalent operator are fused before the stack reaches
//  the GPU — shortening the count-driven runtime loop (it runs `cSpaceWarpStack`'s
//  packed `count` ops each march step), a real per-march-step saving. Because the
//  loop reads the live per-frame `count`, value-dependent collapses are SAFE here
//  (nothing freezes the op count).
//
//  ── Design contract ─────────────────────────────────────────────────────────
//  • NON-DESTRUCTIVE: runs only on the way to the GPU. The user's editable model
//    (what the Transformations UI shows) is never mutated — they keep both ops;
//    the GPU just runs the fused one.
//  • EXACT ONLY: every index rule (skipping, mirror coalescing) must produce
//    byte-identical GPU output. There is no golden-image test guarding the pixels,
//    so an approximate rule = silent visual corruption. When in doubt, leave it
//    out. Each rule below carries its proof. Similarity fusion
//    (`fusingSimilarityRuns`) is not one of these rules: it is exact as a map of
//    real numbers but differs by float rounding, so it never runs on the way to
//    the GPU. The Transforms page offers it as a confirmed rewrite of the stack
//    (`combiningRuns`), and SpaceWarpFusionTests measures it against the shader.
//  • PURE / DETERMINISTIC / IDEMPOTENT: `simplify` is a pure function of its input
//    and `simplify(simplify(x)) == simplify(x)`.
//  • ORDER-PRESERVING, ADJACENT-ONLY: warps do not commute, so we never reorder.
//    Only neighbours are considered for fusion.
//
//  ── Why so few rules? (the "two mirrors = a rotation" question) ───────────────
//  In the classic group-theory picture two REFLECTIONS compose to a rotation. But
//  this stack's `mirror` is a FOLD (`abs(p)`), not a reflection — folds are
//  idempotent (`abs∘abs = abs`), so two mirrors collapse to ONE mirror, not a
//  rotation. The genuine compose-reflections-into-a-symmetry algebra already lives
//  in the Coxeter op (its fundamental-domain fold IS that, pre-collapsed). What
//  remains here is the exact, provable residue: identity removal and full-strength
//  mirror coalescing. Equivalence must cover BOTH the point and the DE divisor:
//  parallel twists compose geometrically, but their accumulated Jacobian bounds
//  do not equal the bound of one summed twist. Radial folds additionally have
//  floating-point octave/shell boundaries and small-radius guards, so their
//  real-number idempotence is insufficient to remove a shader evaluation.
//

import Foundation
import simd

enum SpaceWarpStackSimplifier {

    /// Collapse a stack into an equivalent, never-longer stack using only exact,
    /// behaviour-preserving rewrites. Pure, deterministic, idempotent.
    static func simplify(_ ops: [SpaceWarpOpValue], fusing: Bool = false) -> [SpaceWarpOpValue] {
        let ops = fusing ? fusingSimilarityRuns(ops) : ops
        var indices: [Int] = []
        collectIndices(in: ops, enabledOnly: false, into: &indices)
        return indices.map { ops[$0] }
    }

    /// Keep authored indices so modulation of one slot can reuse its neighbours'
    /// baked operands even when an identity disappears from the packed stack.
    static func collectIndices(in ops: [SpaceWarpOpValue], enabledOnly: Bool, into indices: inout [Int]) {
        indices.removeAll(keepingCapacity: true)
        for index in ops.indices {
            let op = ops[index]
            if enabledOnly && !op.isEffectivelyEnabled { continue }
            // In a +p₀ recurrence an identity child still carries the group's feedback.
            if isSkipped(op) { continue }
            if let last = indices.last, canDropAfter(ops[last], op) { continue }
            indices.append(index)
        }
    }

    /// The packed stack omits this step at its current values. The card for
    /// the step says so, using the same test that removes it here.
    static func isSkipped(_ op: SpaceWarpOpValue) -> Bool {
        // A type this build doesn't know (a newer file) is never packed. The
        // type mask already omits it, so if it reached the GPU the single-kind
        // fast path would run it as whichever known kind the mask names.
        guard SpaceWarpKind(rawValue: op.type) != nil else { return true }
        let recurrence = op.groupID != nil && op.effectiveGroupMode == .mandelboxRecurrence
        return !recurrence && isIdentity(op)
    }

    /// Transform evaluations per distance sample for the stack the GPU runs:
    /// enabled steps that survive simplification, times their group passes.
    static func stepsPerSample(_ ops: [SpaceWarpOpValue], fusing: Bool = false,
                               pinned: Set<UUID> = []) -> Int {
        let ops = fusing ? fusingSimilarityRuns(ops, pinned: pinned) : ops
        var indices: [Int] = []
        collectIndices(in: ops, enabledOnly: true, into: &indices)
        return indices.reduce(0) { $0 + (ops[$1].groupID == nil ? 1 : ops[$1].effectiveGroupIterations) }
    }

    // ── Similarity fusion ────────────────────────────────────────────────────

    // Steps are never combined behind the user's back. The renderer runs the
    // authored steps; `combiningRuns` is what the Transforms page offers as an
    // explicit, confirmed rewrite of the stack.

    /// The stack with every fusable run replaced by its shorter equivalent,
    /// and how many running steps that takes it from and to. Nil when no run
    /// gets shorter. `rewritten` holds the ids of every step a run replaced or
    /// removed: a music mapping on one of them no longer has its step, so the
    /// caller removes it (and says so before the user confirms).
    static func combiningRuns(_ ops: [SpaceWarpOpValue], pinned: Set<UUID> = [])
        -> (stack: [SpaceWarpOpValue], before: Int, after: Int, rewritten: Set<UUID>)? {
        let fused = fusingSimilarityRuns(ops, pinned: pinned)
        guard fused != ops else { return nil }
        var stack: [SpaceWarpOpValue] = []
        var rewritten: Set<UUID> = []
        var removed = 0
        for index in ops.indices {
            if fused[index] != ops[index] { rewritten.insert(ops[index].id) }
            if ops[index].isEnabled && !fused[index].isEnabled { removed += 1 } else { stack.append(fused[index]) }
        }
        guard removed > 0 else { return nil }
        let before = ops.count { $0.isEffectivelyEnabled && !isSkipped($0) }
        return (stack, before, before - removed, rewritten)
    }

    /// Steps a music mapping drives. They keep their own packed slot, so the
    /// pipeline can leave exactly their operands live.
    static func pinnedIDs(in ops: [SpaceWarpOpValue], mappings: [MusicReactiveMapping]) -> Set<UUID> {
        var ids: Set<UUID> = []
        for mapping in mappings {
            if let slot = mapping.target.spaceWarpSlot, ops.indices.contains(slot) { ids.insert(ops[slot].id) }
        }
        return ids
    }

    /// Rotate, Scale, Move and Sphere Inversion are Möbius maps, and Möbius maps
    /// are closed under composition: a run of them is one Möbius map,
    /// p ↦ move + scale · Rot · J(p − centre), which the general Möbius step
    /// runs as one step (two GPU slots). A run with no inversion that amounts
    /// to a single Rotate, Scale or Move becomes that step instead.
    ///
    /// Sphere Inversion is a member only at full strength, where the shader's
    /// blend is gone. Its factor is still clamped to 0.05…20, so it converts
    /// with Limit Stretch on, and then the step is the authored chain exactly:
    /// for a similarity A with scale s, Inv(a, ρ) ∘ A = a + F · s·Rot·(p − c)
    /// with c = A⁻¹a and F = clamp((ρ/|s|)²/|p − c|²), the same number the
    /// authored inversion computes, provided both radii are at least 5e-3
    /// (see `appendInversion` for the shader's floor that this avoids). A run holds one clamped inversion; a second
    /// one closes the run and starts the next. Two inversions merge only when
    /// neither is clamped (general steps with Limit Stretch off).
    ///
    /// The result has the same length as `ops`, so authored slot indices keep
    /// their meaning: the run's first step holds the combined step and the rest
    /// are switched off. Steps between the members that the packed stack omits
    /// do not break a run.
    ///
    /// Inside a repeat group the shape is kept, but colouring by iteration and
    /// fold seams can change: they sample the point after the group's first
    /// step and count its passes. That is accepted; the review mentions it.
    ///
    /// Left alone: pinned steps, steps the user unticked (`keepsSeparate`),
    /// steps of a +p₀ recurrence group, runs across a
    /// group boundary, a Sphere Inversion below full strength, the Shift / Twist
    /// form of Möbius (badly conditioned in this form at small Shift), and any
    /// run whose result leaves the bounds in `MobiusRun.isValid`.
    static func fusingSimilarityRuns(_ ops: [SpaceWarpOpValue], pinned: Set<UUID> = []) -> [SpaceWarpOpValue] {
        var outcomes: [UUID: CombineOutcome] = [:]
        return fusingSimilarityRuns(ops, pinned: pinned, outcomes: &outcomes)
    }

    /// What a run turns into. The Transforms page colours a run by this.
    enum CombineOutcome: Equatable {
        /// One Möbius step.
        case mobius
        /// One plain Rotate, Scale or Move.
        case step(SpaceWarpKind)
        /// Nothing: the steps undo each other.
        case nothing
    }

    /// As above, also reporting what each rewritten step's run becomes, by step id.
    static func fusingSimilarityRuns(_ ops: [SpaceWarpOpValue], pinned: Set<UUID> = [],
                                     outcomes: inout [UUID: CombineOutcome]) -> [SpaceWarpOpValue] {
        guard ops.count(where: isMember) > 1 else { return ops }
        var result = ops
        var run: [Int] = []
        var state = MobiusRun()
        for index in ops.indices {
            let op = ops[index]
            // A switched-off step is not run, so the run passes over it. A step
            // that is only skipped at its current value stays in the stack and
            // could act again (a slider, a music mapping), so it ends the run.
            if !op.isEffectivelyEnabled { continue }
            if isSkipped(op) {
                fuse(run, state, in: &result, outcomes: &outcomes)
                run = []
                state = MobiusRun()
                continue
            }
            let fusable = isMember(op) && !pinned.contains(op.id) && op.keepsSeparate != true
                && !(op.groupID != nil && op.effectiveGroupMode == .mandelboxRecurrence)
            if fusable, let first = run.first, ops[first].groupID == op.groupID {
                var extended = state
                if extended.append(op) {
                    state = extended
                    run.append(index)
                    continue
                }
            }
            fuse(run, state, in: &result, outcomes: &outcomes)
            run = []
            state = MobiusRun()
            if fusable, state.append(op) { run = [index] } else { state = MobiusRun() }
        }
        fuse(run, state, in: &result, outcomes: &outcomes)
        if !outcomes.isEmpty { restoringGroupHeaders(from: ops, in: &result) }
        return result
    }

    // ── Möbius: source and sink form ─────────────────────────────────────────

    /// The packed-form values of the map with these fixed points, or nil when
    /// they describe no usable map (source on sink, flow out of range).
    /// With J the inversion centred on the sink through the source, and N the
    /// scale by `flow` and turn by `twist` about the source, the map is
    /// J ∘ N ∘ J: J sends the sink to infinity and keeps the source, so N's
    /// fixed points 'source' and 'infinity' become source and sink.
    static func mobiusValue(fixedPoints fp: SpaceWarpMobiusFixedPoints) -> SpaceWarpMobiusValue? {
        let a = SIMD3<Double>(fp.source), b = SIMD3<Double>(fp.sink)
        let span = simd_length(a - b)
        let numbers = [a.x, a.y, a.z, b.x, b.y, b.z, Double(fp.flow), Double(fp.twistDegrees)]
        guard numbers.allSatisfy(\.isFinite), span > 1e-4,
              SpaceWarpMobiusFixedPoints.flowRange.contains(fp.flow) else { return nil }
        let turn = simd_quatd(angle: Double(fp.twistDegrees) * .pi / 180, axis: (b - a) / span)
        var run = MobiusRun()
        guard run.appendInversion(b, span, limited: false) else { return nil }
        run.appendSimilarity(Double(fp.flow), turn, a - turn.act(a) * Double(fp.flow))
        guard run.appendInversion(b, span, limited: false), run.isValid else { return nil }
        var value = run.value
        value.limitsStretch = false
        value.fixedPoints = fp
        return value
    }

    /// For display. The source and sink of a general Möbius step, when it has that form:
    /// a true inversion (Limit Stretch off) that keeps orientation and has two
    /// distinct fixed points with the turn about the line between them. Nil
    /// otherwise: a clamped inversion, a mirror image, a pure turn or slide.
    static func mobiusFixedPoints(of value: SpaceWarpMobiusValue) -> SpaceWarpMobiusFixedPoints? {
        if let stored = value.fixedPoints { return stored }
        let strength = Double(value.packedScale) * Double(value.packedRadius) * Double(value.packedRadius)
        guard value.inverts, !value.limitsStretch, strength < 0 else { return nil }
        let c = SIMD3<Double>(value.centre), t = SIMD3<Double>(value.move), q = value.packedRotation
        func forward(_ p: SIMD3<Double>) -> SIMD3<Double> {
            let x = p - c
            return t + q.act(x) * (strength / max(simd_length_squared(x), 1e-300))
        }
        func backward(_ p: SIMD3<Double>) -> SIMD3<Double> {
            let y = q.inverse.act(p - t)
            return c + y * (strength / max(simd_length_squared(y), 1e-300))
        }
        // The sink attracts every other point going forward, the source going back.
        func limit(_ step: (SIMD3<Double>) -> SIMD3<Double>) -> SIMD3<Double>? {
            var p = c + SIMD3<Double>(1, 0.37, 0.21) * Double(value.packedRadius)
            for _ in 0..<2000 {
                let next = step(p)
                guard next.x.isFinite, next.y.isFinite, next.z.isFinite else { return nil }
                if simd_length(next - p) <= 1e-12 * (1 + simd_length(next)) { return next }
                p = next
            }
            return nil
        }
        guard let sink = limit(forward), let source = limit(backward), simd_length(source - sink) > 1e-4 else { return nil }
        let flow = abs(strength) / max(simd_length_squared(source - c), 1e-300)
        guard flow.isFinite, SpaceWarpMobiusFixedPoints.flowRange.contains(Float(flow)) else { return nil }
        // The twist is the one unknown left: take the angle that reproduces the map.
        let probes = [SIMD3<Double>(0.3, 0.2, -0.5), SIMD3<Double>(-0.6, 0.4, 0.1), SIMD3<Double>(0.1, -0.7, 0.3)].map { c + $0 }
        func miss(_ degrees: Double) -> Double {
            let trial = SpaceWarpMobiusFixedPoints(source: SIMD3<Float>(source), sink: SIMD3<Float>(sink),
                                                   flow: Float(flow), twistDegrees: Float(degrees))
            guard let built = mobiusValue(fixedPoints: trial) else { return .infinity }
            return probes.reduce(0) { $0 + simd_length(built.apply($1) - forward($1)) / (1 + simd_length(forward($1))) }
        }
        var best = 0.0, span = 180.0
        for _ in 0..<8 {
            var found = best
            for step in -12...12 {
                let angle = best + span * Double(step) / 12
                if miss(angle) < miss(found) { found = angle }
            }
            best = found
            span /= 6
        }
        // The search only finds numbers to show. It is accepted when those
        // numbers reproduce the map to rounding; the map itself is never
        // replaced by them (see the Show As switch).
        guard miss(best) < 1e-5 else { return nil }
        let wrapped = best - 360 * (best / 360).rounded()
        return SpaceWarpMobiusFixedPoints(source: SIMD3<Float>(source), sink: SIMD3<Float>(sink),
                                          flow: Float(flow), twistDegrees: Float(wrapped))
    }

    // ── Simplifications: the general review ──────────────────────────────────
    // Every way the stack can be made cheaper is a proposal the user reviews.
    // Each kind has its own rule here; none of them ever runs unasked.

    enum SimplificationKind: Equatable, CaseIterable {
        /// A run of Rotate, Scale, Move and Sphere Inversion is one Möbius map.
        case closure
        /// A repeat group whose passes are all the same similarity is one map.
        case closedForm
        /// A fold right after the same fold changes nothing.
        case repeated
        /// A step that leaves every point in place at its current value.
        case doesNothing
        /// A step whose work a neighbouring fold already does, or can take over.
        case absorbed
        /// A Scale that trades places with the fold beside it, restating the
        /// fold, so that it meets a step it can combine with.
        case movesPast
    }

    /// What the review shows for one step.
    struct StepReview: Equatable {
        let kind: SimplificationKind
        let outcome: CombineOutcome
        /// Identifies the proposal this step belongs to, for deselecting it.
        let proposal: String
        let selected: Bool
        /// Deselected one step at a time (`keepsSeparate`), not as a whole.
        let perStep: Bool
    }

    /// A repeat group that is one similarity repeated: every running step is a
    /// Rotate, Scale or Move, in a group that repeats its output. N passes of
    /// a similarity are a similarity, so the group becomes one step. Iteration
    /// colouring and fold seams count the group's passes, which then go away;
    /// the review says so.
    private static func closedFormGroups(_ ops: [SpaceWarpOpValue])
        -> [(proposal: String, members: [Int], replacement: SpaceWarpOpValue?, outcome: CombineOutcome)] {
        var found: [(proposal: String, members: [Int], replacement: SpaceWarpOpValue?, outcome: CombineOutcome)] = []
        var index = 0
        while index < ops.count {
            guard let groupID = ops[index].groupID else { index += 1; continue }
            var end = index
            while end < ops.count, ops[end].groupID == groupID { end += 1 }
            defer { index = end }
            let live = (index..<end).filter { ops[$0].isEffectivelyEnabled && !isSkipped(ops[$0]) }
            // A member that only does nothing at its current value stays in
            // the stack and could act again: the group waits until it is gone.
            guard !(index..<end).contains(where: { ops[$0].isEffectivelyEnabled && isSkipped(ops[$0]) }) else { continue }
            guard let first = live.first, ops[first].effectiveGroupMode == .repeatOutput,
                  ops[first].effectiveGroupIterations > 1,
                  live.allSatisfy({ [.rotate, .scale, .translate].contains(ops[$0].kind) && isMember(ops[$0])
                      && ops[$0].keepsSeparate != true }) else { continue }
            var state = MobiusRun()
            var valid = true
            for _ in 0..<ops[first].effectiveGroupIterations where valid {
                for member in live where valid { valid = state.append(ops[member]) }
            }
            guard valid, state.isValid else { continue }
            var replacement: SpaceWarpOpValue?
            var outcome = CombineOutcome.nothing
            if let plain = state.plainSteps {
                if let step = plain.first {
                    var op = SpaceWarpOpValue(kind: step.kind)
                    op.strength = step.strength
                    op.axis = step.axis
                    replacement = op
                    outcome = .step(step.kind)
                }
            } else {
                replacement = .generalMobius(state.value)
                outcome = .mobius
            }
            replacement?.id = ops[first].id
            found.append(("closedForm-\(ops[first].id)", live, replacement, outcome))
        }
        return found
    }

    /// A rewrite of two neighbouring steps. `apply` works by step id, so it
    /// holds whatever else has changed in the stack.
    private struct LocalRewrite {
        let proposal: String
        let kind: SimplificationKind
        let members: [UUID]
        let outcome: CombineOutcome
        let apply: ([SpaceWarpOpValue]) -> [SpaceWarpOpValue]
    }

    private static func isFullMirror(_ op: SpaceWarpOpValue) -> Bool {
        // The packer clamps each share to 0…1, so 1 or more folds that axis fully.
        op.kind == .mirror && op.strength >= 1 && op.axis.x >= 1 && op.axis.y >= 1 && op.axis.z >= 1
    }

    /// How a fold is restated when a Scale by `s` crosses it. `outward` is true
    /// when the Scale moves from before the fold to after it. Nil when this
    /// fold cannot be crossed exactly. Each case is derived from the fold's
    /// shader function (FractalCommon.h); write F for the fold, w for its
    /// blend weight clamp(strength, 0, 1), and note mix(s·a, s·b, w) = s·mix(a, b, w).
    ///
    /// • Mirror Fold, mix(p, |p|, w·share): |s·p| = s·|p| for s > 0, so
    ///   F(s·p) = s·F(p). Unchanged.
    /// • Menger Fold, mix(p, sort(|p|), w): |·| and the min/max sort both
    ///   commute with a positive factor. Unchanged.
    /// • Offset Fold, mix(p, |p + c|, w): |s·p + c| = s·|p + c/s| for s > 0, so
    ///   F_c(s·p) = s·F_{c/s}(p).
    /// • Plane Fold, "if p·n < d: p −= 2(p·n − d)·w·n": for s > 0 the test
    ///   s·p·n < d is p·n < d/s, and the correction is s times that of d/s, so
    ///   F_d(s·p) = s·F_{d/s}(p).
    /// • Box Fold, mix(p, 2·clamp(p, −L, L) − p, w): the clamp is odd and
    ///   clamp(s·p, −L, L) = s·clamp(p, −L/|s|, L/|s|) for either sign of s, so
    ///   F_L(s·p) = s·F_{L/|s|}(p). Hall of Mirrors is the triangle wave of
    ///   period 4L, odd and scaled the same way. The packed per-axis limit is
    ///   max(max(Limit, 0.01)·share, 0.01), so the identity needs every limit
    ///   above that floor before and after.
    /// None of these folds has a DE divisor, and Scale's divisor |s| is the same
    /// on either side. Going the other way (Scale from after to before) is the
    /// same identity read right to left: the parameter is multiplied by |s|
    /// (by s where the list above divides by s).
    private static func restated(_ fold: SpaceWarpOpValue, crossedBy s: Float, outward: Bool) -> SpaceWarpOpValue? {
        guard s.isFinite, (1e-2...1e2).contains(abs(s)) else { return nil }
        let size = abs(s)
        var result = fold
        switch fold.kind {
        case .mirror, .mengerFold:
            return s > 0 ? fold : nil
        case .offsetFold:
            guard s > 0 else { return nil }
            result.axis = outward ? fold.axis / s : fold.axis * s
        case .planeFold:
            guard s > 0 else { return nil }
            result.p1 = outward ? fold.p1 / s : fold.p1 * s
        case .boxFold:
            let limit = outward ? fold.p1 / size : fold.p1 * size
            for value in [fold.p1, limit] {
                guard value >= 0.01, value * fold.axis.x >= 0.01, value * fold.axis.y >= 0.01,
                      value * fold.axis.z >= 0.01 else { return nil }
            }
            result.p1 = limit
        default:
            return nil
        }
        let numbers = [result.p1, result.axis.x, result.axis.y, result.axis.z]
        return numbers.allSatisfy(\.isFinite) ? result : nil
    }

    /// Rewrites of two neighbouring running steps of one group.
    ///
    /// Absorbed:
    /// • Move, then a full Mirror Fold on every axis: the pair is
    ///   p ↦ |p + t|, which is Offset Fold with offset t at full strength
    ///   (warpOffsetFold is mix(p, |p + c|, 1) = |p + c|). t is the offset the
    ///   Move applies, offset · clamp(amount, 0, 1).
    /// • Move, then a full Offset Fold with offset c: |(p + t) + c| = |p + (c + t)|.
    /// • A Mirror Fold right after a full Menger Fold, a full Offset Fold or a
    ///   full all-axis Mirror Fold: those leave every coordinate ≥ 0 (an
    ///   absolute value, or a sort of absolute values), where |q| = q, so the
    ///   Mirror Fold returns its input whatever its strength and shares.
    /// Moves past: see `restated`. Offered only when the Scale has nothing to
    /// combine with where it is and meets a combinable step after the move.
    ///
    /// The two steps must sit next to each other in the stack, with nothing
    /// between them, not even a step that is switched off or idle: the rewrite
    /// would change which side of them that step is on. A music-driven Scale
    /// is never moved, since the fold is restated for one value of it.
    private static func localRewrites(_ ops: [SpaceWarpOpValue], pinned: Set<UUID> = []) -> [LocalRewrite] {
        var rewrites: [LocalRewrite] = []
        var claimed: Set<UUID> = []
        func runs(_ index: Int) -> Bool {
            ops.indices.contains(index) && ops[index].isEffectivelyEnabled && !isSkipped(ops[index])
        }
        func combinable(_ index: Int, with other: SpaceWarpOpValue) -> Bool {
            guard runs(index) else { return false }
            let op = ops[index]
            return op.groupID == other.groupID && isMember(op) && op.keepsSeparate != true
                && !(op.groupID != nil && op.effectiveGroupMode == .mandelboxRecurrence)
        }
        func add(_ rewrite: LocalRewrite) {
            guard !rewrite.members.contains(where: claimed.contains) else { return }
            claimed.formUnion(rewrite.members)
            rewrites.append(rewrite)
        }
        for index in ops.indices where runs(index) && runs(index + 1) {
            let first = ops[index], second = ops[index + 1]
            guard first.groupID == second.groupID else { continue }
            let fullFold = first.strength >= 1
                && (first.kind == .mengerFold || first.kind == .offsetFold || isFullMirror(first))
            // The first fold stays as it is, so it must stay full: not music-driven.
            if second.kind == .mirror, fullFold, !pinned.contains(first.id), !canDropAfter(first, second) {
                add(LocalRewrite(proposal: "absorbed-\(second.id)", kind: .absorbed, members: [second.id],
                                 outcome: .nothing) { stack in stack.filter { $0.id != second.id } })
                continue
            }
            if first.kind == .translate, first.keepsSeparate != true,
               isFullMirror(second) || (second.kind == .offsetFold && second.strength >= 1) {
                let shift = first.axis * min(max(first.strength, 0), 1)
                var fold = second
                if second.kind == .mirror {
                    fold = SpaceWarpOpValue(kind: .offsetFold)
                    fold.id = second.id
                    fold.strength = 1
                    fold.axis = shift
                    fold.groupID = second.groupID
                    fold.groupEnabled = second.groupEnabled
                    fold.groupIterations = second.groupIterations
                    fold.groupMode = second.groupMode
                    fold.groupName = second.groupName
                } else {
                    fold.axis = second.axis + shift
                }
                guard fold.axis.x.isFinite, fold.axis.y.isFinite, fold.axis.z.isFinite else { continue }
                add(LocalRewrite(proposal: "absorbed-\(first.id)", kind: .absorbed, members: [first.id, second.id],
                                 outcome: .step(.offsetFold)) { stack in
                    stack.compactMap { $0.id == first.id ? nil : ($0.id == second.id ? fold : $0) }
                })
                continue
            }
            // A lone Scale before a fold, with a combinable step right after the fold.
            if first.kind == .scale, first.keepsSeparate != true, !pinned.contains(first.id),
               !combinable(index - 1, with: first), combinable(index + 2, with: first),
               let fold = restated(second, crossedBy: first.strength, outward: true) {
                add(LocalRewrite(proposal: "movesPast-\(first.id)", kind: .movesPast, members: [first.id, second.id],
                                 outcome: .step(second.kind)) { stack in
                    guard let from = stack.firstIndex(where: { $0.id == first.id }),
                          stack.indices.contains(from + 1), stack[from + 1].id == second.id else { return stack }
                    var moved = stack
                    moved[from] = fold
                    moved[from + 1] = first
                    return moved
                })
                continue
            }
            // A lone Scale after a fold, with a combinable step right before the fold.
            if second.kind == .scale, second.keepsSeparate != true, !pinned.contains(second.id),
               !combinable(index + 2, with: second), combinable(index - 1, with: second),
               let fold = restated(first, crossedBy: second.strength, outward: false) {
                add(LocalRewrite(proposal: "movesPast-\(second.id)", kind: .movesPast, members: [first.id, second.id],
                                 outcome: .step(first.kind)) { stack in
                    guard let from = stack.firstIndex(where: { $0.id == first.id }),
                          stack.indices.contains(from + 1), stack[from + 1].id == second.id else { return stack }
                    var moved = stack
                    moved[from] = second
                    moved[from + 1] = fold
                    return moved
                })
            }
        }
        return rewrites
    }

    /// `pinned` holds music-driven steps: a fold that music can take below
    /// full strength no longer makes the fold after it redundant.
    private static func removableSteps(_ ops: [SpaceWarpOpValue], pinned: Set<UUID> = [])
        -> [(index: Int, kind: SimplificationKind)] {
        var found: [(index: Int, kind: SimplificationKind)] = []
        var last: Int?
        for index in ops.indices where ops[index].isEffectivelyEnabled {
            let op = ops[index]
            if isSkipped(op) {
                // A step that is idle now could act again, so nothing is
                // paired across it. One that music drives is not offered
                // for removal either: it does something when the music plays.
                last = nil
                if SpaceWarpKind(rawValue: op.type) != nil, !pinned.contains(op.id) { found.append((index, .doesNothing)) }
                continue
            }
            if let last, canDropAfter(ops[last], op), !pinned.contains(ops[last].id) {
                found.append((index, .repeated))
            } else {
                last = index
            }
        }
        return found
    }

    /// The stack partway through a review: after the selected groups and
    /// neighbouring pairs, and with the selected removals done, ready for the
    /// run pass. `simplifying` and `review` both start here, so what the
    /// review shows is what gets done.
    private struct Staged {
        var stack: [SpaceWarpOpValue]
        var settled: Set<UUID>
        var groups: [(proposal: String, members: [Int], replacement: SpaceWarpOpValue?, outcome: CombineOutcome)]
        var locals: [LocalRewrite]
        var removable: [(index: Int, kind: SimplificationKind)]
    }

    private static func removing(_ stack: [SpaceWarpOpValue], from ops: [SpaceWarpOpValue],
                                 _ removable: [(index: Int, kind: SimplificationKind)],
                                 excluding: Set<String>) -> [SpaceWarpOpValue] {
        let removed = Set(removable.filter { !excluding.contains("\($0.kind)-\(ops[$0.index].id)") }
            .map { ops[$0.index].id })
        // Only a step still as authored is removed; one a rule rewrote stays.
        let authored = Dictionary(ops.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return stack.filter { !(removed.contains($0.id) && authored[$0.id] == $0) }
    }

    private static func staged(_ ops: [SpaceWarpOpValue], excluding: Set<String>, pinned: Set<UUID>) -> Staged {
        // 1. Repeat groups in closed form. A group offered this way is
        // settled for this review either way: replaced, or left whole. Its
        // steps do not also join runs.
        var stack = ops
        let groups = closedFormGroups(ops)
        var settled = Set(groups.flatMap { $0.members.map { ops[$0].id } })
        for group in groups where !excluding.contains(group.proposal) {
            let groupID = ops[group.members[0]].groupID
            let ids = Set(group.members.map { ops[$0].id })
            stack = stack.compactMap { op in
                if op.id == ops[group.members[0]].id { return group.replacement }
                if ids.contains(op.id) { return nil }
                guard op.groupID == groupID else { return op }
                // A switched-off member is kept, out of the group that is gone.
                var loose = op
                loose.groupID = nil
                loose.groupEnabled = nil
                loose.groupIterations = nil
                loose.groupMode = nil
                loose.groupName = nil
                return loose
            }
            if let replacement = group.replacement { settled.insert(replacement.id) }
        }
        let removable = removableSteps(ops, pinned: pinned)
        // 2. Neighbouring pairs. A Scale trading places with a fold is kept
        // only if a trial shows the moved Scale then combines: the conditions
        // that offer it are weaker than what the run pass accepts.
        var locals: [LocalRewrite] = []
        for rewrite in localRewrites(ops, pinned: pinned) where !rewrite.members.contains(where: settled.contains) {
            if rewrite.kind == .movesPast {
                let trial = removing(rewrite.apply(stack), from: ops, removable, excluding: excluding)
                var outcomes: [UUID: CombineOutcome] = [:]
                _ = fusingSimilarityRuns(trial, pinned: settled, outcomes: &outcomes)
                guard rewrite.members.contains(where: { outcomes[$0] != nil }) else { continue }
            }
            locals.append(rewrite)
        }
        for rewrite in locals where !excluding.contains(rewrite.proposal) { stack = rewrite.apply(stack) }
        // 3. Steps to remove. Before runs: a step that does nothing ends a
        // run while it stays, and no longer does once it is gone.
        stack = removing(stack, from: ops, removable, excluding: excluding)
        return Staged(stack: stack, settled: settled, groups: groups, locals: locals, removable: removable)
    }

    /// The packer reads a group's passes and mode from its first running step.
    /// In a well-formed stack every member agrees, but a foreign file may not,
    /// and a rewrite can change which step comes first. Give the group's new
    /// first running step the header the group had. Nothing else is touched.
    private static func restoringGroupHeaders(from ops: [SpaceWarpOpValue], in result: inout [SpaceWarpOpValue]) {
        func runs(_ op: SpaceWarpOpValue) -> Bool { op.isEffectivelyEnabled && !isSkipped(op) }
        for groupID in Set(ops.compactMap(\.groupID)) {
            guard let header = ops.first(where: { $0.groupID == groupID && runs($0) }),
                  let target = result.firstIndex(where: { $0.groupID == groupID && runs($0) }) else { continue }
            if result[target].groupIterations != header.groupIterations { result[target].groupIterations = header.groupIterations }
            if result[target].groupMode != header.groupMode { result[target].groupMode = header.groupMode }
        }
    }

    /// One pass of every selected simplification. `excluding` holds the
    /// proposals the user deselected; `pinned` the music-driven steps.
    /// Nil when nothing would change.
    static func simplifying(_ ops: [SpaceWarpOpValue], excluding: Set<String> = [], pinned: Set<UUID> = [])
        -> (stack: [SpaceWarpOpValue], before: Int, after: Int, rewritten: Set<UUID>)? {
        let stage = staged(ops, excluding: excluding, pinned: pinned)
        // 4. Runs. A step just made from a group waits for the next review.
        var stack = stage.stack
        let fused = fusingSimilarityRuns(stack, pinned: stage.settled)
        stack = zip(stack, fused).compactMap { $0.isEnabled && !$1.isEnabled ? nil : $1 }
        restoringGroupHeaders(from: ops, in: &stack)
        guard stack != ops else { return nil }
        let kept = Dictionary(stack.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let rewritten = Set(ops.filter { kept[$0.id] != $0 }.map(\.id))
        return (stack, stepsPerSample(ops), stepsPerSample(stack), rewritten)
    }

    /// What the review shows for each step it concerns, by step id.
    static func review(_ ops: [SpaceWarpOpValue], excluding: Set<String> = [], pinned: Set<UUID> = [])
        -> [UUID: StepReview] {
        var marks: [UUID: StepReview] = [:]
        let stage = staged(ops, excluding: excluding, pinned: pinned)
        let stack = stage.stack
        var outcomes: [UUID: CombineOutcome] = [:]
        _ = fusingSimilarityRuns(stack, pinned: stage.settled, outcomes: &outcomes)
        for (id, outcome) in outcomes {
            marks[id] = StepReview(kind: .closure, outcome: outcome, proposal: "closure", selected: true, perStep: true)
        }
        for index in stack.indices where stack[index].keepsSeparate == true {
            var ticked = stack
            ticked[index].keepsSeparate = nil
            if fusingSimilarityRuns(ticked, pinned: stage.settled)[index] != ticked[index] {
                marks[stack[index].id] = StepReview(kind: .closure, outcome: .nothing, proposal: "closure",
                                                    selected: false, perStep: true)
            }
        }
        for step in stage.removable {
            let id = ops[step.index].id
            let proposal = "\(step.kind)-\(id)"
            marks[id] = StepReview(kind: step.kind, outcome: .nothing, proposal: proposal,
                                   selected: !excluding.contains(proposal), perStep: false)
        }
        // A pair shows as its own kind, even where a moved Scale then joins a run.
        for rewrite in stage.locals {
            for member in rewrite.members {
                marks[member] = StepReview(kind: rewrite.kind, outcome: rewrite.outcome, proposal: rewrite.proposal,
                                           selected: !excluding.contains(rewrite.proposal), perStep: false)
            }
        }
        for group in stage.groups {
            for member in group.members {
                marks[ops[member].id] = StepReview(kind: .closedForm, outcome: group.outcome, proposal: group.proposal,
                                                   selected: !excluding.contains(group.proposal), perStep: false)
            }
        }
        return marks
    }

    // ── Potential simplifications: "only when these numbers align" ───────────
    // A step that nearly qualifies gets a hint naming the value at which it
    // would. Acting on a hint changes a value, and so the picture: it is the
    // user's edit to make, never part of the review.

    /// What would have to change on a step for the stack to simplify further.
    enum PotentialHint: Equatable {
        /// A fold or inversion below full strength.
        case fullStrength
        /// A Mirror Fold that does not fold every axis fully.
        case everyAxis
        /// A negative Scale beside a fold it cannot cross.
        case positiveScale
        /// A Scale that nearly undoes the Scale before it: the value that does.
        case cancellingScale(Float)
        /// A Rotate that nearly undoes the Rotate before it: the angle that does.
        case cancellingAngle(Float)
        /// A Move that nearly undoes the Move before it: the offset that does.
        case oppositeMove(SIMD3<Float>)

        /// The edit the hint describes, with the exact value.
        func apply(to op: inout SpaceWarpOpValue) {
            switch self {
            case .fullStrength: op.strength = 1
            case .everyAxis: op.strength = 1; op.axis = .one
            case .positiveScale: op.strength = abs(op.strength)
            case .cancellingScale(let value), .cancellingAngle(let value): op.strength = value
            case .oppositeMove(let offset): op.strength = 1; op.axis = offset
            }
        }
    }

    /// A hint is worth showing only when following it saves at least this many
    /// transform steps per distance sample. Saving one plain step is trivial.
    static let potentialMinimumSaving = 2

    /// The steps per sample left after one review, for comparing a stack with a variant.
    private static func cost(_ ops: [SpaceWarpOpValue], pinned: Set<UUID>) -> Int {
        stepsPerSample(simplifying(ops, pinned: pinned)?.stack ?? ops)
    }

    /// Hints by step id. Each one is tried, not guessed: the edit is made on a
    /// copy of the stack, and the hint is kept only if a review of that copy
    /// saves at least `potentialMinimumSaving` steps per sample over a review
    /// of the stack as it is. An edit that merely turns the step itself into
    /// one that does nothing is not a hint, and a music-driven step gets none.
    static func potentials(_ ops: [SpaceWarpOpValue], pinned: Set<UUID> = []) -> [UUID: PotentialHint] {
        let baseline = cost(ops, pinned: pinned)
        var hints: [UUID: PotentialHint] = [:]
        func offer(_ index: Int, _ hint: PotentialHint) {
            guard hints[ops[index].id] == nil else { return }
            var variant = ops
            hint.apply(to: &variant[index])
            guard variant[index] != ops[index], !isSkipped(variant[index]) else { return }
            if baseline - cost(variant, pinned: pinned) >= potentialMinimumSaving { hints[ops[index].id] = hint }
        }
        func runs(_ index: Int) -> Bool {
            ops.indices.contains(index) && ops[index].isEffectivelyEnabled && !isSkipped(ops[index])
        }
        let crossable: Set<SpaceWarpKind> = [.mirror, .mengerFold, .offsetFold, .planeFold]
        for index in ops.indices where runs(index) {
            let op = ops[index]
            guard op.keepsSeparate != true, !pinned.contains(op.id) else { continue }
            switch op.kind {
            case .inversion, .mengerFold, .offsetFold:
                if op.strength > 0, op.strength < 1 { offer(index, .fullStrength) }
            case .mirror:
                if op.axis.x < 1 || op.axis.y < 1 || op.axis.z < 1 {
                    offer(index, .everyAxis)
                } else if op.strength < 1 {
                    offer(index, .fullStrength)
                }
            case .scale:
                // Only beside a fold that a negative Scale cannot cross.
                if op.strength < 0, [index - 1, index + 1].contains(where: { runs($0) && crossable.contains(ops[$0].kind) }) {
                    offer(index, .positiveScale)
                }
            default:
                break
            }
            // Pairs: this step against the step right before it, in one group.
            guard runs(index - 1) else { continue }
            let before = ops[index - 1]
            guard before.kind == op.kind, before.groupID == op.groupID else { continue }
            switch op.kind {
            case .scale:
                // Within a tenth of undoing it, and not already there.
                let target = 1 / before.strength
                if target.isFinite, op.strength != target, abs(op.strength * before.strength - 1) < 0.1 {
                    offer(index, .cancellingScale(target))
                }
            case .translate:
                let first = before.axis * min(max(before.strength, 0), 1)
                let second = op.axis * min(max(op.strength, 0), 1)
                if simd_length(first + second) < 0.1 * simd_length(first), first + second != .zero {
                    offer(index, .oppositeMove(-first))
                }
            case .rotate:
                let a = spaceWarpUnitAxis(before.axis, for: .rotate), b = spaceWarpUnitAxis(op.axis, for: .rotate)
                let aligned = simd_dot(a, b)
                // Two Rotates are always one Rotate, whatever their axes, so the
                // only alignment that gains anything is one that leaves no turn.
                if abs(aligned) > 0.999_999 {
                    let target = aligned > 0 ? -before.strength : before.strength
                    if op.strength != target, abs(op.strength - target) < 5 { offer(index, .cancellingAngle(target)) }
                }
            default:
                break
            }
        }
        return hints
    }

    /// How the Transforms page marks a step for Combine.
    enum CombineMark: Equatable {
        /// Part of a run that Combine would replace, and what the run becomes.
        case combines(CombineOutcome)
        /// Could combine, but the user unticked it.
        case keptSeparate
    }

    /// The mark of every step that Combine concerns, by step id. A step the
    /// user unticked is marked only while ticking it again would change what
    /// Combine does, so a stray flag on a step with no partner shows nothing.
    static func combineMarks(_ ops: [SpaceWarpOpValue]) -> [UUID: CombineMark] {
        var marks: [UUID: CombineMark] = [:]
        var outcomes: [UUID: CombineOutcome] = [:]
        _ = fusingSimilarityRuns(ops, outcomes: &outcomes)
        for (id, outcome) in outcomes { marks[id] = .combines(outcome) }
        for index in ops.indices where ops[index].keepsSeparate == true {
            var ticked = ops
            ticked[index].keepsSeparate = nil
            if fusingSimilarityRuns(ticked)[index] != ticked[index] { marks[ops[index].id] = .keptSeparate }
        }
        return marks
    }

    private static func isMember(_ op: SpaceWarpOpValue) -> Bool {
        let finite = op.strength.isFinite && op.axis.x.isFinite && op.axis.y.isFinite && op.axis.z.isFinite
        switch SpaceWarpKind(rawValue: op.type) {
        case .rotate, .translate: return finite
        case .inversion: return finite && op.p1.isFinite && op.strength >= 1
        case .scale: return finite && (1e-2...1e2).contains(abs(op.strength))
        case .mobius: return op.general != nil
        default: return false
        }
    }

    /// A run composed in Double: p ↦ t + S · f · Q·(p − c), where f is 1, or
    /// R²/|p − c|² when `inverts` (clamped to 0.05…20 when `limited`).
    private struct MobiusRun {
        var c = SIMD3<Double>.zero
        var inverts = false
        var R = 1.0
        var limited = true
        var S = 1.0
        var Q = simd_quatd(ix: 0, iy: 0, iz: 0, r: 1)
        var t = SIMD3<Double>.zero
        /// Step Safety of the true inversion in the run, to carry onto the result.
        var safety: Float = 1

        /// Follow the map with u ↦ τ + σ · Q₂·u.
        mutating func appendSimilarity(_ sigma: Double, _ turn: simd_quatd, _ tau: SIMD3<Double>) {
            S *= sigma
            Q = turn * Q
            t = tau + turn.act(t) * sigma
        }

        /// Follow the map with the inversion in the sphere (a, ρ).
        mutating func appendInversion(_ a: SIMD3<Double>, _ rho: Double, limited newLimited: Bool,
                                      safety newSafety: Float = 1) -> Bool {
            if !inverts {
                // The shader floors |x|² at 1e-6 before it divides, and that
                // floor does not scale with S: the authored step floors
                // S²·|p − c′|², the combined one |p − c′|². Both then clamp
                // the factor at 20, so they agree everywhere as long as the
                // floored value already exceeds 20 on both sides, that is
                // ρ² ≥ 2e-5 and (ρ/|S|)² ≥ 2e-5. 5e-3 leaves room for rounding.
                if newLimited { guard rho >= 5e-3, rho / abs(S) >= 5e-3 else { return false } }
                // With a similarity of scale S before it, a true inversion's
                // curve term is D·|S|·σ/(|S|·|p − c′|) = D·σ/|p − c′|: the
                // same Step Safety σ on the combined step gives the same term.
                safety = newLimited ? 1 : newSafety
                // Inv ∘ A = a + F · S·Q·(p − c′) with c′ = A⁻¹a and radius ρ/|S|.
                c += Q.inverse.act(a - t) / S
                R = rho / abs(S)
                inverts = true
                limited = newLimited
                t = a
                return true
            }
            guard !limited, !newLimited else { return false }
            // The combined step's curve term is the exact bound for the
            // composite, never larger than the sum the two steps carried
            // (r₁ ≤ r′ + |c − c′|). That is a safe change, not an identity,
            // so it is made only at the exact setting, Step Safety 1.
            guard safety == 1, newSafety == 1 else { return false }
            // Two true inversions are one inversion, or none. Proof, with the
            // map so far M(p) = t + s·v/|v|², v = Q·(p − c), s = S·R², and
            // the new inversion I(y) = a + ρ²·(y − a)/|y − a|²; d = t − a.
            //   M − a = d + s·v/|v|² = (d·|v|² + s·v)/|v|².
            // Put e = s·d/|d|² and w = v + e. Expanding |w|² shows
            //   |M − a|² = |d|²·|w|²/|v|²,
            // and substituting v = w − e in the numerator gives
            //   d·|v|² + s·v = d·|w|² + s·H(w),  H(w) = w − 2·(w·d̂)·d̂,
            // the mirror image of w in the plane across d. So
            //   I(M(p)) = a + ρ²·d/|d|² + (ρ²·s/|d|²)·H(w)/|w|².
            // Since w = Q·(p − c′) with c′ = c − s·Q⁻¹d/|d|², and H is minus
            // the half turn about d̂, this is the same form again with
            //   t′ = a + ρ²·d/|d|²,  Q′ = HalfTurn(d̂)·Q,  s′ = −ρ²·s/|d|².
            // When d = 0 (the second inversion is centred where the first
            // sends infinity) M − a = s·v/|v|², so I(M(p)) = a + (ρ²/s)·Q·(p − c):
            // no inversion is left. Taking a small d for zero is wrong by
            // |p − c|·|d|/|s| relative, so d counts as zero only below
            // 1e-11·|s|. Anything larger goes through the general formula,
            // which puts c′ at |s|/|d| from c and t′ at ρ²/|d| from a. The
            // shader then subtracts numbers of that size to get a result of
            // order 1, losing that many digits, so both distances are held
            // to 32 times the sizes already in the run.
            let d = t - a
            let s = S * R * R
            let d2 = simd_length_squared(d)
            if d2 == 0 || d2.squareRoot() <= 1e-11 * abs(s) {
                // Concentric: a + (ρ²/s) · Q·(p − c), no inversion left.
                inverts = false
                S = rho * rho / s
                R = 1
                limited = true
                t = a
                return true
            }
            guard abs(s) / d2.squareRoot() <= 32 * (1 + simd_length(c)),
                  rho * rho / d2.squareRoot() <= 32 * (1 + simd_length(a)) else { return false }
            c -= Q.inverse.act(d) * (s / d2)
            let next = -rho * rho * s / d2
            Q = simd_quatd(angle: .pi, axis: d / d2.squareRoot()) * Q
            t = a + d * (rho * rho / d2)
            R = abs(next).squareRoot()
            S = next < 0 ? -1 : 1
            return true
        }

        mutating func append(_ op: SpaceWarpOpValue) -> Bool {
            switch op.kind {
            case .rotate:
                let axis = simd_normalize(SIMD3<Double>(spaceWarpUnitAxis(op.axis, for: .rotate)))
                appendSimilarity(1, simd_quatd(angle: Double(op.strength) * .pi / 180, axis: axis), .zero)
            case .scale:
                appendSimilarity(Double(op.strength), simd_quatd(ix: 0, iy: 0, iz: 0, r: 1), .zero)
            case .translate:
                // A Move below full amount applies that share of its offset.
                appendSimilarity(1, simd_quatd(ix: 0, iy: 0, iz: 0, r: 1),
                                 SIMD3<Double>(op.axis) * Double(min(max(op.strength, 0), 1)))
            case .inversion:
                guard appendInversion(SIMD3<Double>(op.axis), Double(max(op.p1, 0.05)), limited: true) else { return false }
            case .mobius:
                guard let general = op.general else { return false }
                let centre = SIMD3<Double>(general.centre), scale = Double(general.packedScale)
                let turn = general.packedRotation
                // The centre belongs to the inversion; without one the step
                // is move + scale·Rot·p (see SpaceWarpMobiusValue.apply).
                guard general.inverts else {
                    appendSimilarity(scale, turn, SIMD3<Double>(general.move))
                    break
                }
                // A true inversion's point floor is max(1e-8·R², 1e-12), which
                // scales with the run only while the first term is the larger:
                // R and R/|S| at least 1e-2. Its divisor floor, max(stretch, 1e-6),
                // is applied to one step's stretch before and to the product
                // after; where the stretch is that small both are above the
                // true value, so both step sizes are safe, but they differ.
                if !general.limitsStretch {
                    let radius = Double(general.packedRadius)
                    guard radius >= 1e-2, radius / abs(S) >= 1e-2 else { return false }
                }
                guard appendInversion(centre, Double(general.packedRadius), limited: general.limitsStretch,
                                      safety: op.effectiveStepSafety) else { return false }
                appendSimilarity(scale, turn, SIMD3<Double>(general.move) - turn.act(centre) * scale)
            default:
                return false
            }
            return isValid
        }

        /// Inside the range the packed step holds without losing the picture.
        var isValid: Bool {
            let numbers = [c.x, c.y, c.z, t.x, t.y, t.z, R, S, Q.real, Q.imag.x, Q.imag.y, Q.imag.z]
            guard numbers.allSatisfy(\.isFinite), simd_length(c) <= 1e3, simd_length(t) <= 1e3,
                  (1e-2...1e2).contains(abs(S)) else { return false }
            return !inverts || (1e-3...1e3).contains(R)
        }

        /// Rotation as a unit axis and an angle in 0…180°.
        var turn: (axis: SIMD3<Float>, degrees: Float) {
            var q = Q.normalized
            if q.real < 0 { q = simd_quatd(vector: -q.vector) }
            let sine = simd_length(q.imag)
            let degrees = Float(2 * atan2(sine, q.real) * 180 / .pi)
            guard sine > 1e-12, degrees != 0 else { return (SIMD3(0, 1, 0), 0) }
            return (SIMD3<Float>(q.imag / sine), degrees)
        }

        var value: SpaceWarpMobiusValue {
            var value = SpaceWarpMobiusValue()
            let turn = self.turn
            value.scale = Float(S)
            value.rotationAxis = turn.axis
            value.rotationDegrees = turn.degrees
            if inverts {
                value.centre = SIMD3<Float>(c)
                value.inverts = true
                value.radius = Float(R)
                value.limitsStretch = limited
                value.move = SIMD3<Float>(t)
            } else {
                // A similarity needs no centre: fold it into the move.
                value.move = SIMD3<Float>(t - Q.act(c) * S)
            }
            return value
        }

        /// The one plain step this run equals, when it is a single Rotate,
        /// Scale or Move; an empty array when it is the identity.
        var plainSteps: [(kind: SpaceWarpKind, strength: Float, axis: SIMD3<Float>)]? {
            guard !inverts else { return nil }
            let value = self.value
            var steps: [(kind: SpaceWarpKind, strength: Float, axis: SIMD3<Float>)] = []
            if value.rotationDegrees != 0 { steps.append((.rotate, value.rotationDegrees, value.rotationAxis)) }
            if value.scale != 1 { steps.append((.scale, value.scale, SpaceWarpKind.scale.descriptor.defaultAxis)) }
            if value.move != .zero { steps.append((.translate, 1, value.move)) }
            return steps.count <= 1 ? steps : nil
        }
    }

    private static func fuse(_ run: [Int], _ state: MobiusRun, in ops: inout [SpaceWarpOpValue],
                             outcomes: inout [UUID: CombineOutcome]) {
        guard run.count > 1, state.isValid else { return }
        let slot = ops[run[0]]
        var combined: SpaceWarpOpValue?
        var outcome = CombineOutcome.nothing
        if let plain = state.plainSteps {
            if let step = plain.first {
                var op = SpaceWarpOpValue(kind: step.kind)
                op.strength = step.strength
                op.axis = step.axis
                combined = op
                outcome = .step(step.kind)
            }
        } else {
            combined = .generalMobius(state.value)
            if state.inverts, !state.limited, state.safety != 1 { combined?.stepSafety = state.safety }
            outcome = .mobius
        }
        for index in run { outcomes[ops[index].id] = outcome }
        if var op = combined {
            op.id = slot.id
            op.groupID = slot.groupID
            op.groupEnabled = slot.groupEnabled
            op.groupIterations = slot.groupIterations
            op.groupMode = slot.groupMode
            op.groupName = slot.groupName
            ops[run[0]] = op
        } else {
            ops[run[0]].isEnabled = false
        }
        for index in run.dropFirst() { ops[index].isEnabled = false }
    }

    /// A full mirror fold is idempotent, abs(abs(p)) == abs(p), with unit DE.
    /// Only adjacent folds in the same group (or both ungrouped) can coalesce,
    /// and only when both fold every axis completely.
    private static func canDropAfter(_ a: SpaceWarpOpValue, _ b: SpaceWarpOpValue) -> Bool {
        a.type == SpaceWarpKind.mirror.rawValue && a.type == b.type
            && a.groupID == b.groupID && a.strength >= 1 && b.strength >= 1
            && a.axis == .one && b.axis == .one
    }

    // ── helpers ──────────────────────────────────────────────────────────────

    private static func isIdentity(_ op: SpaceWarpOpValue) -> Bool {
        switch SpaceWarpKind(rawValue: op.type) {
        case .scale:
            return op.strength == 1
        case .mobius:
            if let general = op.general {
                return !general.inverts && general.scale == 1 && general.rotationDegrees == 0 && general.move == .zero
            }
            return op.strength == 0 && op.p2 == 0
        case .spiralRepeat, .helicalRepeat:
            return false // At zero turn, the copies still repeat.
        case .mandelboxStep, .mandelbulbStep, nil:
            // Mandelbulb Step's strength is its power, never an amount. Unknown
            // types are dropped earlier, by `isSkipped`.
            return false
        case .rotate, .vortex, .pinchBulge, .rotate4D:
            return op.strength == 0
        case .juliaStep:
            return op.strength < 0.5 // Metal rounds to a whole number of iterations.
        default:
            return op.strength <= 0.0
        }
    }
}

// ── Endless repetition ──────────────────────────────────────────────────────
extension SpaceWarpOpValue {
    /// The step fills all of space with copies, so a ray that misses the shape
    /// marches all the way to the view distance unless a bound stops it. The
    /// raymarcher's March Bounds group uses this to suggest one.
    var repeatsWithoutEnd: Bool {
        guard isEffectivelyEnabled, !SpaceWarpStackSimplifier.isSkipped(self) else { return false }
        switch kind {
        case .tiling:
            return axis.x > 0 || axis.y > 0 || axis.z > 0   // a 0 cell stops that axis
        case .boxFold:
            return p2 > 0.5                                  // Hall of Mirrors
        case .coxeter:
            // Flat and hyperbolic tilings, and every honeycomb the shader
            // builds. An invalid {p,q,r} makes `coxeterHoneycombMirrors`
            // return nil, and the shader then folds the finite rank-3 group.
            let p = max(p1.rounded(), 2), q = max(p2.rounded(), 2), r = max(axis.x.rounded(), 0)
            if r >= 3, coxeterHoneycombMirrors(p: p, q: q, r: r) != nil { return true }
            return 1 / p + 1 / q <= 0.5 + 1e-4
        case .shells, .scaleRepeat, .spiralRepeat, .helicalRepeat:
            return true
        default:
            return false
        }
    }
}
