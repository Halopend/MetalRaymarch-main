import simd
import Foundation

enum StereographicProjection {
    /// Project from +1 onto the pure imaginary quaternions.
    static func project(_ q: simd_quatd) -> SIMD3<Double>? {
        guard q.real < 1 else { return nil }
        return q.imag / (1 - q.real)
    }

    /// Right multiplication by exp(i t) traces a Hopf fiber through the seed.
    static func fiber(angle: Double, longitude: Double, phase: Double) -> simd_quatd {
        let seed = simd_quatd(real: cos(angle), imag: sin(angle) * SIMD3(0, cos(longitude), sin(longitude)))
        return seed * simd_quatd(real: cos(phase), imag: SIMD3(sin(phase), 0, 0))
    }
}
