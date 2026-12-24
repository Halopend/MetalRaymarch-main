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
    /// authored inversion computes. A run holds one clamped inversion; a second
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
            if !op.isEffectivelyEnabled || isSkipped(op) { continue }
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

    /// Steps the review offers to remove: a full Mirror Fold right after
    /// another (the renderer already runs the pair as one), and a step that
    /// does nothing at its current value. Neither changes the work per sample;
    /// they tidy the stack.
    private static func removableSteps(_ ops: [SpaceWarpOpValue]) -> [(index: Int, kind: SimplificationKind)] {
        var found: [(index: Int, kind: SimplificationKind)] = []
        var last: Int?
        for index in ops.indices where ops[index].isEffectivelyEnabled {
            let op = ops[index]
            if SpaceWarpKind(rawValue: op.type) != nil, isSkipped(op) {
                found.append((index, .doesNothing))
                continue
            }
            if isSkipped(op) { continue }
            if let last, canDropAfter(ops[last], op) { found.append((index, .repeated)) } else { last = index }
        }
        return found
    }

    /// One pass of every selected simplification. `excluding` holds the
    /// proposals the user deselected. Nil when nothing would change.
    static func simplifying(_ ops: [SpaceWarpOpValue], excluding: Set<String> = [])
        -> (stack: [SpaceWarpOpValue], before: Int, after: Int, rewritten: Set<UUID>)? {
        // 1. Repeat groups in closed form.
        var stack = ops
        // A group offered in closed form is settled for this review either
        // way: replaced, or left whole. Its steps do not also join runs.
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
        // 2. Runs. A step just made from a group waits for the next review.
        let fused = fusingSimilarityRuns(stack, pinned: settled)
        stack = zip(stack, fused).compactMap { $0.isEnabled && !$1.isEnabled ? nil : $1 }
        // 3. Steps to remove.
        let removed = Set(removableSteps(ops).filter {
            !excluding.contains("\($0.kind)-\(ops[$0.index].id)")
        }.map { ops[$0.index].id })
        // Only a step still as authored is removed; one a rule above rewrote stays.
        let authored = Dictionary(ops.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        stack.removeAll { removed.contains($0.id) && authored[$0.id] == $0 }
        guard stack != ops else { return nil }
        let kept = Dictionary(stack.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let rewritten = Set(ops.filter { kept[$0.id] != $0 }.map(\.id))
        return (stack, stepsPerSample(ops), stepsPerSample(stack), rewritten)
    }

    /// What the review shows for each step it concerns, by step id.
    static func review(_ ops: [SpaceWarpOpValue], excluding: Set<String> = []) -> [UUID: StepReview] {
        var marks: [UUID: StepReview] = [:]
        // Runs are found on the stack as it is after the selected groups collapse.
        var stack = ops
        let groups = closedFormGroups(ops)
        var settled = Set(groups.flatMap { $0.members.map { ops[$0].id } })
        for group in groups where !excluding.contains(group.proposal) {
            let ids = Set(group.members.map { ops[$0].id })
            stack = stack.compactMap { op in
                if op.id == ops[group.members[0]].id { return group.replacement }
                return ids.contains(op.id) ? nil : op
            }
            if let replacement = group.replacement { settled.insert(replacement.id) }
        }
        var outcomes: [UUID: CombineOutcome] = [:]
        _ = fusingSimilarityRuns(stack, pinned: settled, outcomes: &outcomes)
        for (id, outcome) in outcomes {
            marks[id] = StepReview(kind: .closure, outcome: outcome, proposal: "closure", selected: true, perStep: true)
        }
        for index in stack.indices where stack[index].keepsSeparate == true {
            var ticked = stack
            ticked[index].keepsSeparate = nil
            if fusingSimilarityRuns(ticked, pinned: settled)[index] != ticked[index] {
                marks[stack[index].id] = StepReview(kind: .closure, outcome: .nothing, proposal: "closure",
                                                    selected: false, perStep: true)
            }
        }
        for step in removableSteps(ops) {
            let id = ops[step.index].id
            let proposal = "\(step.kind)-\(id)"
            marks[id] = StepReview(kind: step.kind, outcome: .nothing, proposal: proposal,
                                   selected: !excluding.contains(proposal), perStep: false)
        }
        for group in groups {
            for member in group.members {
                marks[ops[member].id] = StepReview(kind: .closedForm, outcome: group.outcome, proposal: group.proposal,
                                                   selected: !excluding.contains(group.proposal), perStep: false)
            }
        }
        return marks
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

        /// Follow the map with u ↦ τ + σ · Q₂·u.
        mutating func appendSimilarity(_ sigma: Double, _ turn: simd_quatd, _ tau: SIMD3<Double>) {
            S *= sigma
            Q = turn * Q
            t = tau + turn.act(t) * sigma
        }

        /// Follow the map with the inversion in the sphere (a, ρ).
        mutating func appendInversion(_ a: SIMD3<Double>, _ rho: Double, limited newLimited: Bool) -> Bool {
            if !inverts {
                // Inv ∘ A = a + F · S·Q·(p − c′) with c′ = A⁻¹a and radius ρ/|S|.
                c += Q.inverse.act(a - t) / S
                R = rho / abs(S)
                inverts = true
                limited = newLimited
                t = a
                return true
            }
            guard !limited, !newLimited else { return false }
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
            // no inversion is left. d is treated as zero below 1e-9 of the
            // sizes involved; anything larger but still tiny puts c′ far
            // away, and `isValid` then refuses the run.
            let d = t - a
            let s = S * R * R
            let d2 = simd_length_squared(d)
            if d2.squareRoot() <= 1e-9 * (1 + simd_length(t) + simd_length(a)) {
                // Concentric: a + (ρ²/s) · Q·(p − c), no inversion left.
                inverts = false
                S = rho * rho / s
                R = 1
                limited = true
                t = a
                return true
            }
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
                if general.inverts {
                    guard appendInversion(centre, Double(general.packedRadius), limited: general.limitsStretch) else { return false }
                }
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
