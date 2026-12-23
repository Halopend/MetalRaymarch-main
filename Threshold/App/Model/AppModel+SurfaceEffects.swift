import Foundation
import Metal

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
        } else if config.needsCustomLibrary { return .rendererUnavailable }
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

    /// A Metal Studio edit of an atmosphere: the scene uses the draft (keeping the
    /// values of parameters it still has) and recompiles.
    func installAtmosphereForLiveEdit(_ draft: EmbeddedFormula) async -> LiveEditCompileOutcome {
        var config = renderSettings.surfaceEffect
        config.setAtmosphere(draft)
        return await selectSurfaceEffect(config)
    }

    func importAtmosphereEffect(_ formula: EmbeddedFormula) {
        Task { @MainActor in
            do { _ = try formulaLibrary.save(formula) }
            catch {
                errorReporter.report(.preset(.importFailed(error.localizedDescription)))
                return
            }
            switch await installAtmosphereForLiveEdit(formula) {
            case .ready: saveLastState()
            case .invalid(let error), .compileFailed(let error):
                errorReporter.report(.preset(.importFailed(error.localizedDescription)))
            default:
                errorReporter.report(.preset(.importFailed(String(localized: "Atmosphere saved. Open the renderer to apply it."))))
            }
        }
    }

    func installSurfaceEffectForLiveEdit(_ draft: EmbeddedFormula) async -> LiveEditCompileOutcome {
        var config = renderSettings.surfaceEffect
        if config.effect?.id != draft.id {
            // A new surface keeps the scene's custom atmosphere.
            let (atmosphere, atmosphereValues, fullStepGlow) = (config.atmosphere, config.atmosphereValues, config.fullStepGlow)
            config = SurfaceEffectConfig(effect: draft, useSceneColors: draft.id != BundledSurfaceEffects.simple.id)
            config.atmosphere = atmosphere
            config.atmosphereValues = atmosphereValues
            config.fullStepGlow = fullStepGlow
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

// MARK: - Filters written in Metal

@MainActor
extension AppModel {
    /// Saves a filter `.threshfx` to the library and adds it as the last
    /// Post Processing layer.
    func importFilterEffect(_ formula: EmbeddedFormula) {
        do { _ = try formulaLibrary.save(formula) }
        catch {
            errorReporter.report(.preset(.importFailed(error.localizedDescription)))
            return
        }
        var layers = renderSettings.filterLayers
        guard layers.count < PostFilterLayer.maximumCount else {
            errorReporter.report(.preset(.importFailed(String(localized: "The filter was saved, but Post Processing already holds \(PostFilterLayer.maximumCount) layers."))))
            return
        }
        layers.append(PostFilterLayer(filter: .custom(CustomFilterSettings(effect: formula))))
        renderSettings.filterLayers = layers
        controlStateStore.loadFromSettings()
        saveLastState()
    }

    /// Validates and compiles a filter without touching the scene or the
    /// library: `.ready` means its Metal builds on this device.
    func compileFilterEffect(_ effect: EmbeddedFormula) async -> LiveEditCompileOutcome {
        do { try effect.validate() } catch { return .invalid(error) }
        guard let device = MTLCreateSystemDefaultDevice() else { return .rendererUnavailable }
        #if os(visionOS)
        let layout = CustomFilterPipelines.Layout.stereo
        #else
        let layout = CustomFilterPipelines.Layout.mono
        #endif
        let compile = Task.detached(priority: .userInitiated) {
            try CustomFilterPipelines.build(effect, device: device, format: .bgra8Unorm, layout: layout)
        }
        do { _ = try await compile.value } catch { return .compileFailed(error) }
        return .ready
    }

    /// A Metal Studio edit of a filter: compile it to report errors on the draft's
    /// lines, then swap it into every layer that uses that filter.
    func installFilterEffectForLiveEdit(_ draft: EmbeddedFormula) async -> LiveEditCompileOutcome {
        let outcome = await compileFilterEffect(draft)
        guard case .ready = outcome else { return outcome }
        var layers = renderSettings.filterLayers
        var changed = false
        for index in layers.indices {
            guard var settings = layers[index].custom, settings.effect.id == draft.id else { continue }
            settings.replaceEffect(draft)
            layers[index].filter = .custom(settings)
            changed = true
        }
        if changed {
            renderSettings.filterLayers = layers
            controlStateStore.loadFromSettings()
        }
        return .ready
    }
}

private enum SurfaceEffectError: LocalizedError {
    case wrongKind
    var errorDescription: String? { String(localized: "Expected a surface effect.") }
}
