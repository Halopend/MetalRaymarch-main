import Foundation
import VerifiedEngine
import simd

/// The room's standing as hands move it: it follows them closely but not jerkily, and slides on a little when let go.
struct Momentum: Sendable {
    /// Where the hands put it, and what is drawn.
    private(set) var goal: Standing, shown: Standing
    /// How fast the last hand carried the scene, in the scene's units a second.
    private var speed = SIMD3<Float>(), last: SIMD3<Float>
    private var hands = 0

    init(_ standing: Standing = Standing()) { goal = standing; shown = standing; last = standing.offset }

    /// How many hands hold it now. One that has just taken hold stops it.
    mutating func hold(_ count: Int) { if count > 0, hands != count { speed = .zero; last = goal.offset }; if count == 0, hands > 1 { speed = .zero }; hands = count }
    mutating func move(_ body: (inout Standing) -> Void) { body(&goal) }

    /// Once a frame.
    mutating func step(_ seconds: Float) {
        guard seconds > 0 else { return }
        if hands == 1 {   // only one hand throws; two resize
            speed += (1 - exp(-seconds / 0.06)) * ((goal.offset - last) / seconds - speed)
        } else if hands == 0 {
            goal.offset += speed * seconds; speed *= exp(-seconds / 0.2)
            if simd_length(speed) < 1e-3 * goal.scale { speed = .zero }
        }
        last = goal.offset
        // Both together, so what is between two hands stays there.
        let share = 1 - exp(-seconds / 0.045)
        shown.scale += share * (goal.scale - shown.scale); shown.offset += share * (goal.offset - shown.offset)
    }
}
