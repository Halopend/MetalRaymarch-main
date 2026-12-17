import Foundation

@MainActor
extension AppModel {
    @discardableResult
    func selectSurfaceEffect(_ config: SurfaceEffectConfig) async -> LiveEditCompileOutcome {
        if let effect = config.effect {
            do { try effect.validate() }
            catch { return .invalid(error) }
            guard effect.effectKind == .surface else { return .invalid(SurfaceEffectError.wrongKind) }
        }
        embeddedFormulaActivationGeneration &+= 1
        let generation = embeddedFormulaActivationGeneration
        let formula = activeEmbeddedFormula
        // Standard and bundled Simple need no runtime library on a built-in fractal.
        if let prepare = prepareSurfaceEffectHandler {
            do { try await prepare(formula, config) }
            catch { return .compileFailed(error) }
        } else if config.customEffect != nil { return .rendererUnavailable }
        guard !Task.isCancelled, generation == embeddedFormulaActivationGeneration else {
            return .compileFailed(CancellationError())
        }
        renderSettings.withSceneReplacement {
            renderSettings.surfaceEffect = config
            // Legacy Simple encoded two choices in one value. Once edited, the
            // light animation is a separate, ordinary static light selection.
            if renderSettings.lightingMode == .simple { renderSettings.lightingMode = .staticLight }
        }
        controlStateStore.loadFromSettings()
        return .ready
    }

    func installSurfaceEffectForLiveEdit(_ draft: EmbeddedFormula) async -> LiveEditCompileOutcome {
        var config = renderSettings.surfaceEffect
        if config.effect?.id != draft.id {
            config = SurfaceEffectConfig(effect: draft, useSceneColors: draft.id != BundledSurfaceEffects.simple.id)
        } else { config.effect = draft }
        return await selectSurfaceEffect(config)
    }

    func importSurfaceEffect(_ formula: EmbeddedFormula) {
        Task { @MainActor in
            do { _ = try formulaLibrary.save(formula) }
            catch {
                errorReporter.report(.preset(.importFailed(error.localizedDescription)))
                return
            }
            let outcome = await installSurfaceEffectForLiveEdit(formula)
            switch outcome {
            case .ready: saveLastState()
            case .invalid(let error), .compileFailed(let error):
                errorReporter.report(.preset(.importFailed(error.localizedDescription)))
            default:
                errorReporter.report(.preset(.importFailed(String(localized: "Surface effect saved. Open the renderer to apply it."))))
            }
        }
    }
}

private enum SurfaceEffectError: LocalizedError {
    case wrongKind
    var errorDescription: String? { String(localized: "Expected a surface effect.") }
}
