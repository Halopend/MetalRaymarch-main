import Foundation
import QuartzCore
import Synchronization
import VerifiedEngine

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

    /// For the engine: the formula of a scene as far as it is shown now. Keeps the files it made.
    static func stepper() -> (RenderSettingsSnapshot) throws -> EngineTrial.Stepped? {
        var files: [FractalModelType: FormulaFile] = [:]
        return { settings in
            guard let now = current, let steps = SteppedFormula(settings) else { return nil }
            let file = try files[steps.type] ?? FormulaFile(data: FormulaStepsShader.file(steps.type)), position = now.position(of: steps); files[steps.type] = file
            // Between two steps, and from another shape, the distance is only nearly one.
            return .init(formula: file, iterations: steps.code(at: position, seed: now.seed), step: steps.isExact(at: position, seed: now.seed) ? 1 : 0.6,
                         wrap: steps.lead == 0 ? nil : { TransformStepsShader.wrapped($0, steps.before, at: position) })
        }
    }
}
