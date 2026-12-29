import Foundation
import simd

extension SteppedFormula {
    /// The app's plain solids, as DE_ConstructionPrimitive_Shape in FractalFormulas.h has them. FormulaStepsTests compares the two.
    static func solid(_ kind: Int, _ a: Double, _ b: Double, _ p: SIMD3<Double>) -> Double {
        typealias V = SIMD3<Double>
        let a = max(a, 0.001), b = max(b, 0), thin = max(b, 0.001), q = simd_abs(p), flat = simd_length(SIMD2(p.x, p.z)), third = 1 / 3.0.squareRoot(), golden = (1 + 5.0.squareRoot()) / 2
        func boxed(_ v: V) -> Double { simd_length(simd_max(v, .zero)) + min(v.max(), 0) }
        func faces(_ all: [V], _ v: V) -> Double { all.map { simd_dot(v, $0) }.max()! }
        let corners = [V(1, 1, 1), V(1, -1, -1), V(-1, 1, -1), V(-1, -1, 1)].map { $0 * third }
        switch kind {
        case 1: let r = min(b, a); return boxed(q - (a - r)) - r
        case 2: return simd_length(SIMD2(flat - a, p.y)) - thin
        case 3: return (q.sum() - a) * third
        case 5: return simd_length(V(p.x, p.y - min(max(p.y, -a), a), p.z)) - thin
        case 6: let d = SIMD2(flat - thin, q.y - a); return min(d.max(), 0) + simd_length(simd_max(d, .zero))
        case 7:
            let v = SIMD2(flat, p.y), top = SIMD2(0, a), side = SIMD2(-thin, 2 * a), low = SIMD2(v.x - min(v.x, v.y < 0 ? thin : 0), abs(v.y) - a)
            let slope = v - top + side * min(max(simd_dot(top - v, side) / simd_length_squared(side), 0), 1)
            return (slope.x < 0 && low.y < 0 ? -1 : 1) * min(simd_length(low), simd_length(slope))
        case 8: return max(q.y - a, max(q.x * 0.75.squareRoot() + q.z * 0.5, q.z) - thin)
        case 9: let base = 2 * thin, h = a / base, x = p / base, y = x.y + h / 2; let out: Double = max(abs(x.x), abs(x.z)) - 0.5, slope: Double = (h * out + y / 2) / (h * h + 0.25).squareRoot(); return max(slope, -y) * base
        case 10: return faces(corners, p) - a * third
        case 11: let n = simd_normalize(V(0, 1, golden * golden)); return faces([V(repeating: third), n, V(n.y, n.z, 0), V(n.z, 0, n.y)], q) - a * 0.85065080835204
        case 12: let n = simd_normalize(V(golden, 1, 0)); return faces([n, V(n.y, 0, n.x), V(0, n.x, n.y)], q) - a * 0.85065080835204
        case 13: let r = max(simd_length(p), 1e-6); return 0.5 * r * log(r / a)
        case 14: let edge = min(b, a), o = q - a, e = simd_abs(o + edge) - edge; return min(boxed(V(o.x, e.y, e.z)), boxed(V(e.x, o.y, e.z)), boxed(V(e.x, e.y, o.z)))
        case 15:
            func bar(_ x: Double, _ y: Double) -> Double { let d = SIMD2(x - a, y - a); return simd_length(simd_max(d, .zero)) + min(d.max(), 0) }
            return min(bar(q.y, q.z), bar(q.z, q.x), bar(q.x, q.y))
        case 16: return q.y - a
        case 17: return (simd_length(p / V(a, thin, a)) - 1) * min(a, thin)
        case 18: let n = min(max(b, 1), 8), v = q / a; let sum: Double = pow(v.x, n) + pow(v.y, n) + pow(v.z, n), most: Double = max(1, pow(3, 1 / n - 0.5)); return (pow(sum, 1 / n) - 1) * a / most
        case 19: return simd_length(SIMD2(simd_length(SIMD2(p.x, max(q.y - a, 0))) - a, p.z)) - thin
        case 20: let k = 2 * .pi / a, s = p * k; let x: Double = sin(s.x) * cos(s.y), y: Double = sin(s.y) * cos(s.z), z: Double = sin(s.z) * cos(s.x); return abs(x + y + z) * third / k - b
        case 21: let k = 2 * .pi / a, s = p * k; let sum: Double = cos(s.x) + cos(s.y) + cos(s.z); return abs(sum) * third / k - b
        case 22: let s = a * 0.5.squareRoot(); return max(q.max() - s, (q.sum() - 2 * s) * third)
        case 23: return (max(q.x + q.y, q.y + q.z, q.z + q.x) - a) * 0.5.squareRoot()
        case 24: return min(faces(corners, p), faces(corners, -p)) - a * third
        default: return simd_length(p) - a
        }
    }
}
