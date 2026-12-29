import Foundation
import QuartzCore
import Synchronization

/// A formula shown step by step, as the render thread reads it. While it plays, the place comes from the clock, so that every
/// frame has its own.
struct FormulaStepping: Sendable {
    /// Steps done, with a share of the next one. More than there are means all of them.
    var place = Double.infinity, startedAt: TimeInterval?, secondsPerStep = 1.6
    var seed = FormulaSeed.own

    func position(at now: TimeInterval = CACurrentMediaTime()) -> Double { startedAt.map { place + max(now - $0, 0) / secondsPerStep } ?? place }
    func position(of steps: SteppedFormula) -> Double { min(max(position(), 0), Double(steps.count)) }

    private static let mirror = Mutex<FormulaStepping?>(nil)
    /// Nil while the mode is off.
    static var current: FormulaStepping? { mirror.withLock { $0 } }
    static func publish(_ stepping: FormulaStepping?) { mirror.withLock { $0 = stepping } }
}
