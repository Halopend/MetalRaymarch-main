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
//  • EXACT ONLY: every rule must produce byte-identical GPU output. There is no
//    golden-image test guarding the pixels, so an approximate rule = silent visual
//    corruption. When in doubt, leave it out. Each rule below carries its proof.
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
    static func simplify(_ ops: [SpaceWarpOpValue]) -> [SpaceWarpOpValue] {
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
    static func stepsPerSample(_ ops: [SpaceWarpOpValue]) -> Int {
        var indices: [Int] = []
        collectIndices(in: ops, enabledOnly: true, into: &indices)
        return indices.reduce(0) { $0 + (ops[$1].groupID == nil ? 1 : ops[$1].effectiveGroupIterations) }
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
