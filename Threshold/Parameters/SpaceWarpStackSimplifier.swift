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
        // R1 — drop identities according to the shader's point AND DE semantics.
        // Scale uses a signed factor (identity at 1, collapse at 0); a Mandelbox
        // Step always includes origin feedback, including at zero signed scale.
        let live = ops.filter { op in
            // In a +p₀ recurrence the complete group is affine: even an identity
            // child participates in a pass whose final feedback is not identity.
            // Preserve those editable slots so the recurrence marker and exact
            // child sequence survive live strength edits (including zero).
            if op.groupID != nil && op.effectiveGroupMode == .mandelboxRecurrence {
                return true
            }
            return !isIdentity(op)
        }
        guard live.count > 1 else { return live }

        // R2 — left-to-right adjacent fusion. A successful fuse leaves the merged
        // op as the new `last`, so a run of N identical ops collapses to one.
        var result: [SpaceWarpOpValue] = []
        result.reserveCapacity(live.count)
        for op in live {
            if let prev = result.last, let merged = fuse(prev, op) {
                result[result.count - 1] = merged
            } else {
                result.append(op)
            }
        }
        return result
    }

    /// If applying `a` then `b` is EXACTLY a single op, return it; else `nil`.
    /// Extension point: add a `case` only with a closed-form proof of exactness.
    private static func fuse(_ a: SpaceWarpOpValue, _ b: SpaceWarpOpValue) -> SpaceWarpOpValue? {
        // A group boundary changes execution (the left/right side may repeat), so
        // algebraic fusion is legal only inside the same group or between two
        // ordinary ungrouped neighbours.
        guard a.type == b.type, a.groupID == b.groupID else { return nil }

        switch SpaceWarpKind(rawValue: a.type) {
        // ── R2: a full-strength mirror is idempotent (f∘f = f) ────────────────
        // mirror:      abs(abs(p)) == abs(p).
        // No parameters or axis affect this operation, and its DE divisor is 1.
        // The shader clamps strength to 1; do not round a nearby live value up.
        case .mirror:
            guard a.strength >= 1, b.strength >= 1 else { return nil }
            return a   // keep exactly one

        default:
            return nil
        }
    }

    // ── helpers ──────────────────────────────────────────────────────────────

    private static func isIdentity(_ op: SpaceWarpOpValue) -> Bool {
        switch SpaceWarpKind(rawValue: op.type) {
        case .scale:
            return op.strength == 1
        case .mandelboxStep, nil:
            return false
        default:
            return op.strength <= 0.0
        }
    }
}
