import Foundation
import QuartzCore
import Synchronization
import VerifiedEngine
import simd

/// A formula shown step by step, as the render thread reads it. While it plays, the place comes from the clock, so that every
/// frame has its own.
struct FormulaStepping: Sendable {
    /// Steps done, with a share of the next one. More than there are means all of them.
    var place = Double.infinity, startedAt: TimeInterval?, secondsPerStep = 1.6
    var seed = FormulaSeed.own
    var isOutside = false
    /// Another number places the shape in front of the viewer again.
    var outsideID = 0

    func position(at now: TimeInterval = CACurrentMediaTime()) -> Double { startedAt.map { place + max(now - $0, 0) / secondsPerStep } ?? place }
    func position(of steps: SteppedFormula) -> Double { min(max(position(), 0), Double(steps.count)) }

    private static let mirror = Mutex<FormulaStepping?>(nil)
    /// Nil while the mode is off.
    static var current: FormulaStepping? { mirror.withLock { $0 } }
    static func publish(_ stepping: FormulaStepping?) { mirror.withLock { $0 = stepping } }

    /// Where the shape stands when it is looked at from outside: in front of the viewer, as large as a ball held at arm's length.
    struct Outside {
        let id: Int, type: FractalModelType, seed: FormulaSeed, room: Double
        private let placement: Placement, unit: Float
        private static let away: Float = 1.2, radius: Float = 0.36

        init?(_ steps: SteppedFormula, _ stepping: FormulaStepping, _ u: Uniforms?) {
            // Until there is a viewer, any place is good enough to get ready for.
            guard let u else { return nil }
            id = stepping.outsideID; type = steps.type; seed = stepping.seed; room = steps.room(seed: stepping.seed)
            let m = u.inverseModelViewMatrix
            func axis(_ k: Int) -> SIMD3<Float> { SIMD3(m[k].x, m[k].y, m[k].z) }
            // The scene's own length of a metre. The formula's Z is up, and it is seen a little from above and from the side.
            unit = simd_length(axis(0))
            let stands = simd_float3x3(simd_normalize(axis(0)), -simd_normalize(axis(2)), simd_normalize(axis(1)))
            let turn = simd_quatf(stands) * simd_quatf(angle: 0.38, axis: SIMD3(1, 0, 0)) * simd_quatf(angle: -0.7, axis: SIMD3(0, 0, 1))
            placement = Placement(position: axis(3) - Self.away * axis(2), scale: Self.radius * unit / Float(room), rotation: turn)
        }

        /// In a headset it stays where it was put. On a flat screen it stays in the middle, so dragging turns it and zooming
        /// brings it nearer.
        func placement(_ u: Uniforms?) -> Placement {
            #if os(visionOS)
            return placement
            #else
            guard let m = u?.inverseModelViewMatrix else { return placement }
            var held = placement; let from = m[3] - Self.away * m[2]; held.position = SIMD3(from.x, from.y, from.z); return held
            #endif
        }
    }
}
