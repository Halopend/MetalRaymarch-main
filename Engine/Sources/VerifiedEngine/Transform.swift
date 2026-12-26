import Foundation
import simd

/// A change of space, applied to a node's own space before its shape. The kind is structure, and its
/// numbers are values. Each keeps the step rule proven for it, named here.
public enum SpaceMap: Sendable {
    /// Turns space inside out through a sphere. The stretch stays between 1/20 and 20. (limited_inversion)
    case inversion(centre: SIMD3<Float>, radius: Float)
    /// Leaves the outside alone, turns the shell inside out, magnifies the core. (sphereFold_isRadial)
    case sphereFold(inner: Float, outer: Float)
    /// Folds each axis back past its limit, once, or for ever. (per_axis, mirror_wave)
    case boxFold(limit: SIMD3<Float>, repeats: Bool)
    /// To the positive side of every axis, then largest coordinate first: nine mirrors. (foldAll_dist_le)
    case mengerFold
    /// Every coordinate positive, after a move.
    case offsetFold(SIMD3<Float>)
    /// Mirrored wedges around an axis. (across_axis)
    case kaleidoscope(segments: Float, rotation: Float, axis: SIMD3<Float>)
    /// Onion layers. (mirror_wave, radial_core)
    case shells(spacing: Float)
    /// Smaller and larger copies for ever. Tears at every ring. (same_ring)
    case scaleRepeat(ratio: Float, phase: Float)
    /// The same, each copy turned a little further.
    case spiralRepeat(ratio: Float, phase: Float, axis: SIMD3<Float>, turn: Float)
    /// The mirrors of the solid {p, q}, turned about the vertical axis. (foldAll_reaches_chamber)
    case mirrors(p: Int, q: Int, turn: Float)
    /// The mirrors of a honeycomb {p, q, r} of curved space, in a ball of this size. The last one is a sphere.
    case honeycomb(p: Int, q: Int, r: Int, size: Float, turn: Float)
    /// The same cell for ever; an axis with no length does not repeat. Tears at every wall, unless mirrored. (same_cell)
    case tiling(cell: SIMD3<Float>, mirrored: Bool)
    case scale(Float)
    /// Turned about the origin, scaled, then moved.
    case similarity(scale: Float, rotation: simd_quatf, move: SIMD3<Float>)
    /// A mirror anywhere: what lies behind it is folded in front. (offset_mirror)
    case planeFold(normal: SIMD3<Float>, distance: Float)
    /// One turn of the Mandelbox: box fold, sphere fold, scale, and the point the transforms started from. (carried_feedback)
    case mandelboxStep(limit: Float, inner: Float, outer: Float, scale: Float)

    var tears: Bool { switch self { case .scaleRepeat, .spiralRepeat, .tiling(_, false): true; default: false } }

    /// Whether it is made of mirrors and similarities only, so that a ray stays straight between them. (folded_piece)
    var keepsRaysStraight: Bool {
        switch self {
        case .boxFold, .mengerFold, .offsetFold, .kaleidoscope, .mirrors, .tiling(_, true), .scale, .similarity, .planeFold: true
        default: false
        }
    }

    /// A ball around the origin with everything that this brings into a ball of radius `r`, or nil when copies
    /// go on for ever. (fold_container, similarity_container)
    func container(before r: Float, amount: Float) -> Float? {
        switch self {
        case .scale(let s): return r / max(abs(s), 1e-6)
        case .similarity(let s, _, let move): return (r + simd_length(move)) / max(abs(s), 1e-6)
        default: break
        }
        // Half a fold flattens space, so only whole ones, and none at all.
        guard amount > 0 else { return r }; guard amount >= 1 else { return nil }
        switch self {
        case .mengerFold, .mirrors, .kaleidoscope: return r
        case .offsetFold(let c): return r + simd_length(c)
        case .planeFold(_, let d): return r + 2 * abs(d)
        case .boxFold(let l, false): return r + 2 * simd_length(simd_max(l, SIMD3(repeating: 0.01)))
        default: return nil
        }
    }

    /// The shader function, and its numbers in the order it reads them.
    func packed(amount: Float) -> (function: String, words: [Float]) {
        let t = min(max(amount, 0), 1)
        func list(_ v: SIMD3<Float>) -> [Float] { [v.x, v.y, v.z] }
        func unit(_ v: SIMD3<Float>) -> SIMD3<Float> { simd_length(v) > 1e-6 ? simd_normalize(v) : SIMD3(0, 1, 0) }
        /// The three mirrors of {p, q} that pass through the centre: x = 0, then these two.
        func walls(_ p: Int, _ q: Int) -> [Float] {
            let sp = sin(Double.pi / Double(p)), cp = cos(Double.pi / Double(p)), a = -cos(Double.pi / Double(q)) / sp
            return [-cp, sp, a, max(1 - a * a, 0).squareRoot()].map(Float.init)
        }
        /// The same mirrors for the shader's short way of folding: turned so that two of them stand on axes, where dropping
        /// signs is folding, and one is left. How many rounds of that one reach the chamber from any other, by trying
        /// them all, and whether the third axis has a mirror too. (any_route)
        func upright(_ w: [Float], _ p: Int, _ q: Int) -> (kind: Int, wall: SIMD3<Double>) {
            let c = -Double(w[0]), s = Double(w[1]), a = Double(w[2]), b = Double(w[3]), n = SIMD3(-c, a * s, b * s)
            func inside(_ v: SIMD3<Double>) -> Bool { v.x > -1e-9 && v.y > -1e-9 && simd_dot(v, n) > -1e-9 }
            func key(_ v: SIMD3<Double>) -> SIMD3<Int> { SIMD3<Int>((v * 1e5).rounded(.toNearestOrAwayFromZero)) }
            // One point of each chamber.
            let start = simd_normalize(SIMD3(1, 1.3, 1.7 + (c + 1.3 * abs(a) * s) / max(b * s, 1e-3)))
            var seen: Set<SIMD3<Int>> = [key(start)], all = [start], next = 0
            while next < all.count { let v = all[next]; next += 1
                for image in [SIMD3(-v.x, v.y, v.z), SIMD3(v.x, -v.y, v.z), v - 2 * simd_dot(v, n) * n] where seen.insert(key(image)).inserted { all.append(image) }
            }
            let third = seen.contains(key(SIMD3(start.x, start.y, -start.z)))
            func signless(_ v: SIMD3<Double>) -> SIMD3<Double> { SIMD3(abs(v.x), abs(v.y), third ? abs(v.z) : v.z) }
            let rounds = all.map { v in var v = signless(v), k = 0; while !inside(v) && k < 64 { v = signless(v - 2 * min(simd_dot(v, n), 0) * n); k += 1 }; return k }.max()!
            return (4 * rounds + (third ? 2 : 0), n)
        }
        switch self {
        case .inversion(let c, let r): return ("mapInversion", list(c) + [r * r, t])
        case .sphereFold(let a, let b): return ("mapSphereFold", [a * a, b * b, t])
        case .boxFold(let l, let repeats): return ("mapBox<\(repeats)>", list(simd_max(l, SIMD3(repeating: 0.01))) + [t])
        case .mengerFold: return ("mapMenger", [t])
        case .offsetFold(let c): return ("mapOffset", list(c) + [t])
        case .kaleidoscope(let n, let turn, let axis):
            // Straight down is the one direction the shader's turn cannot start from.
            var n1 = unit(axis); if n1.y < -0.999999 { n1 = simd_normalize(SIMD3(1e-3, n1.y, 0)) }
            return ("mapKaleido", [.pi / max(n.rounded(), 2), turn] + list(n1) + [t])
        case .shells(let d): return ("mapShells", [max(d, 0.1), t])
        case .scaleRepeat(let s, let phase): return ("mapScaleRepeat", [log(max(s, 1.1)), phase - phase.rounded(.down), t])
        case .spiralRepeat(let s, let phase, let axis, let turn): return ("mapSpiral", [log(max(s, 1.1)), phase - phase.rounded(.down)] + list(unit(axis)) + [turn])
        case .mirrors(let p, let q, let turn):
            // As many passes as the group has mirrors always reach the chamber (foldAll_iterate_chamber), and
            // it has no more than the solid has edges, and one. The shader stops as soon as it is there.
            let mirrors = 1 + 2 * p * q / max(4 - (p - 2) * (q - 2), 1)
            let w = walls(p, q), short = upright(w, p, q)
            return ("mapMirrors<\(short.kind)>", [cos(turn), sin(turn)] + w + [0, 0, Float(mirrors), t] + list(SIMD3<Float>(short.wall)))
        case .honeycomb(let p, let q, let r, let size, let turn):
            // The sphere meets the ball's edge squarely, and the third wall at the angle of `r`.
            let w = walls(p, q), z = Double(w[3]), c = cos(Double.pi / Double(r)), radius = Double(size) * z / max(c * c - z * z, 1e-9).squareRoot()
            let short = upright(w, p, q)
            return ("mapMirrors<\(short.kind + 1)>", [cos(turn), sin(turn)] + w + [Float(radius * c / z), Float(radius), 64, t] + list(SIMD3<Float>(short.wall)))
        case .tiling(let cell, let mirrored): return ("mapTiling<\(mirrored)>", list(simd_max(cell, .zero)) + [t])
        case .scale(let s): return ("mapScale", [s])
        case .similarity(let s, let turn, let move):
            // Only moved: what `merged` leaves of a similarity when a fold lets its scale through.
            if s == 1, turn.imag == .zero, turn.real == 1 { return ("mapMove", list(move)) }
            let m = simd_float3x3(turn) * s
            return ("mapSimilarity", (0..<3).flatMap { r in [m[0][r], m[1][r], m[2][r], move[r]] } + [max(abs(s), 1e-6)])
        case .planeFold(let n, let d): return ("mapPlane", list(unit(n)) + [d, t])
        case .mandelboxStep(let l, let a, let b, let s): return ("mapStep", [l, a * a, b * b, s])
        }
    }
}

public struct Transform: Sendable {
    public var map: SpaceMap
    /// From 0, not there, to 1. Scale, Similarity, Spiral Repeat and the Mandelbox step have no use for it.
    public var amount: Float
    public init(_ map: SpaceMap, amount: Float = 1) { self.map = map; self.amount = amount }
}

extension [Transform] {
    /// The same chain with its scales, turns and moves gathered towards the end, worked out once for all pixels.
    /// Two similarities in a row are one (similarity_comp). A mirror after a similarity is another mirror before it
    /// (planeFold_similarity), at any amount, since a similarity keeps a blend of two points a blend. So a chain of
    /// plane folds and similarities ends as folds of the point itself and one similarity (normal_form).
    /// Menger, Offset and Box Fold, Kaleidoscope, the mirrors of a solid and mirrored Tiling are plane folds too, so the
    /// same law holds for each of their mirrors. The shader has them as one step about fixed axes, though, not as a list
    /// of planes. With x = s p + b and no turn, the law moves every mirror of F to where F stands about -b / s:
    /// F(s p + b) = s F'(p + b / s), with F' the same fold for lengths divided by s. So the scale passes, the move
    /// stays before the fold as one addition, and a turn stops the similarity where it stood.
    var merged: [Transform] {
        var all: [Transform] = []
        // What is still to come before the next step: x = scale * turn(p) + move, with scale > 0.
        var scale: Float = 1, turn = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1), move = SIMD3<Float>()
        var isTurned: Bool { turn.imag != .zero || turn.real != 1 }
        func flush() {
            if isTurned || (move != .zero && scale != 1) { all.append(Transform(.similarity(scale: scale, rotation: turn, move: move))) }
            else if move != .zero { all.append(Transform(.similarity(scale: 1, rotation: turn, move: move))) } else if scale != 1 { all.append(Transform(.scale(scale))) }
            scale = 1; turn = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1); move = .zero
        }
        /// Leaves only the scale waiting: the move goes before the fold, in the fold's own units.
        func settle() { if move != .zero { all.append(Transform(.similarity(scale: 1, rotation: turn, move: move / scale))); move = .zero } }
        for next in self {
            switch next.map {
            case .scale(let s) where s > 0: scale *= s; move *= s
            case .similarity(let s, let q, let v) where s > 0: scale *= s; turn = q * turn; move = s * q.act(move) + v
            case .planeFold(let n, let d):
                let unit = simd_length(n) > 1e-6 ? simd_normalize(n) : SIMD3<Float>(0, 1, 0)
                all.append(Transform(.planeFold(normal: turn.inverse.act(unit), distance: (d - simd_dot(unit, move)) / scale), amount: next.amount))
            case .offsetFold(let c) where !isTurned: all.append(Transform(.offsetFold((move + c) / scale), amount: next.amount)); move = .zero
            case .mengerFold where !isTurned, .kaleidoscope where !isTurned, .mirrors where !isTurned: settle(); all.append(next)
            case .boxFold(let l, let repeats) where !isTurned && simd_reduce_min(simd_max(l, SIMD3(repeating: 0.01)) / scale) >= 0.01:
                settle(); all.append(Transform(.boxFold(limit: simd_max(l, SIMD3(repeating: 0.01)) / scale, repeats: repeats), amount: next.amount))
            case .tiling(let cell, true) where !isTurned: settle(); all.append(Transform(.tiling(cell: simd_max(cell, .zero) / scale, mirrored: true), amount: next.amount))
            default: flush(); all.append(next)
            }
        }
        flush(); return all
    }
}
