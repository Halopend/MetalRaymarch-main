//
//  AppModel+EmbeddedFormula.swift
//  Threshold
//
//  Helpers for installing/uninstalling `.threshfx` embedded formulas and
//  bridging them into the FractalPreset import flow.
//

import Foundation
import simd

#if os(macOS) || os(iOS)
private let RENDERER_DEBUG = false
#endif

@inline(__always)
func customSceneDiagnostic(_ message: @autoclosure () -> String) {
    guard RENDERER_DEBUG else { return }
    print(message())
}

/// Result of `installEmbeddedFormulaIfNeededAndWait`. Callers that need to
/// know whether the renderer has *actually* compiled the formula (vs. just
/// having it registered in the catalogs for later activation) check for
/// `.ready` before applying presets that depend on it.
/// Result of `installEmbeddedFormulaForLiveEdit` — the editor's compile loop.
enum LiveEditCompileOutcome {
    /// Draft compiled and is rendering.
    case ready
    /// Reserved for compatibility with older editor state; custom scenes are now always available.
    case disabled
    /// The renderer's activation handler isn't bound yet; retry on next edit.
    case rendererUnavailable
    /// `EmbeddedFormula.validate()` rejected the draft (size cap, forbidden
    /// tokens, missing DE functions). Pre-flight normally catches this first.
    case invalid(Error)
    /// Metal compilation failed; the error's description carries the full
    /// compiler log for line mapping. The previous library keeps rendering.
    case compileFailed(Error)
}

enum EmbeddedFormulaInstallResult: Equatable {
    /// Formula is activated and compiled in the renderer, OR no formula was
    /// requested. Safe to apply presets that reference this formula.
    case ready
    /// Formula is registered in the catalogs but the renderer's activation
    /// handler isn't bound yet (renderer hasn't started, or has been torn
    /// down). Callers MUST wait for `rendererStartupWarmupComplete` and re-run
    /// activation before applying a preset, or the first frame will fall
    /// through to the default `case .custom:` (returns 1e10) and render fog
    /// / sky only.
    case deferred
    /// Validation, registration, or compilation failed. The caller should
    /// surface the error and not apply the preset.
    case failed
}

@MainActor
extension AppModel {
    /// Custom-scenes support is part of the core app workflow.
    static var allowCustomScenes: Bool {
        true
    }

    /// Install a custom formula and wait for renderer activation to complete.
    /// Returns `.ready` when the formula is compiled in the renderer,
    /// `.deferred` when the renderer isn't up yet (caller must wait and retry),
    /// or `.failed` on validation / compile errors.
    @discardableResult
    func installEmbeddedFormulaIfNeededAndWait(_ formula: EmbeddedFormula?, selectForRendering: Bool = false, surfaceEffect: SurfaceEffectConfig? = nil, isCancellable: Bool = true, mayOpenEarly: Bool = false) async -> EmbeddedFormulaInstallResult {
        customSceneDiagnostic("🔬 [CSDiag] installEmbeddedFormulaIfNeededAndWait ENTRY formula=\(formula?.name ?? "nil") hash=\(formula?.shortHash ?? "nil") activeHash=\(activeEmbeddedFormulaHash ?? "nil") handlerReady=\(activateEmbeddedFormulaHandler != nil)")
        guard let formula else { return .ready }
        if formula.effectKind == .surface {
            let outcome = await installSurfaceEffectForLiveEdit(formula)
            if case .ready = outcome { return .ready }
            return .failed
        }
        if formula.effectKind == .atmosphere {
            let outcome = await installAtmosphereForLiveEdit(formula)
            if case .ready = outcome { return .ready }
            return .failed
        }
        if formula.effectKind == .filter {
            let outcome = await installFilterEffectForLiveEdit(formula)
            if case .ready = outcome { return .ready }
            return .failed
        }

        do {
            try formula.validate()
        } catch {
            customSceneDiagnostic("🔬 [CSDiag] ❌ installEmbeddedFormula validation failed: \(error)")
            errorReporter.report(.preset(.importFailed(
                String(localized: "Failed to validate custom shader: \(error.localizedDescription)")
            )))
            return .failed
        }

        embeddedFormulaActivationGeneration &+= 1
        let generation = embeddedFormulaActivationGeneration
        let rendererFormula = formula.isBundledConstructionPrimitive ? nil : formula
        guard let handler = activateEmbeddedFormulaHandler else {
            // No renderer exists yet. Retain the requested payload for startup;
            // callers defer applying its scene until preparation succeeds.
            publishEmbeddedFormula(formula)
            return formula.isBundledConstructionPrimitive ? .ready : .deferred
        }
        // A new file waits for the compile, which tells whether it works.
        let shownSurface = surfaceEffect ?? renderSettings.surfaceEffect
        if mayOpenEarly, opensWithoutStandardShader(formula, shownSurface) {
            compileStandardShaderLater(formula, shownSurface)
            publishEmbeddedFormula(formula)
            if selectForRendering { renderSettings.withSceneReplacement { renderSettings.selectFormulaShader(formula) } }
            return .ready
        }
        cancelStandardShader()
        // The compile of the synthesized ~400 KB source runs for tens of
        // seconds on current Apple Silicon, and the scene-load path awaits it
        // — surface that so the tap doesn't read as dead (see
        // `customFormulaCompileStatus`).
        let prepare = prepareSurfaceEffectHandler
        let compile: @MainActor () async throws -> Void = {
            if let surfaceEffect, let prepare {
                // Validate the whole incoming effect set before publishing the
                // new formula. A bad surface must not replace its saved metadata.
                try await prepare(rendererFormula, surfaceEffect)
            } else {
                try await handler(rendererFormula)
            }
        }
        do {
            // A bundled primitive's type is already selected when it gets here,
            // so stopping would leave the scene half switched.
            if isCancellable, !formula.isBundledConstructionPrimitive {
                try await runCancellableCompile(.formula(name: formula.name), compile)
            } else {
                let compileStatusID = UUID()
                customFormulaCompileStatus = .init(id: compileStatusID, stage: .formula(name: formula.name))
                defer { if customFormulaCompileStatus?.id == compileStatusID { customFormulaCompileStatus = nil } }
                try await compile()
            }
            try Task.checkCancellation()
            guard generation == embeddedFormulaActivationGeneration else { return .failed }
            publishEmbeddedFormula(formula)
            if selectForRendering {
                renderSettings.withSceneReplacement { renderSettings.selectFormulaShader(formula) }
            }
            customSceneDiagnostic("🔬 [CSDiag] installEmbeddedFormula handler completed")
            return .ready
        } catch is CancellationError {
            // The activation was superseded by a newer one (or its task was
            // cancelled): the renderer keeps whatever is current. Uninstalling
            // here would tear down the registration that WON the race, and the
            // error banner would blame a formula that didn't fail.
            customSceneDiagnostic("🔬 [CSDiag] installEmbeddedFormula activation superseded/cancelled — keeping current registration")
            return .failed
        } catch {
            guard generation == embeddedFormulaActivationGeneration else { return .failed }
            customSceneDiagnostic("🔬 [CSDiag] ❌ installEmbeddedFormula handler THREW: \(error)")
            errorReporter.report(.preset(.importFailed(
                String(localized: "Failed to compile custom shader: \(error.localizedDescription)")
            )))
            // Preparation failed: retain the previous working registration and shader.
            return .failed
        }
    }

    func publishEmbeddedFormula(_ formula: EmbeddedFormula) {
        if formula.isBundledConstructionPrimitive || formula.effectKind == .spaceWarp {
            FormulaCatalog.shared.unregisterEphemeral()
        } else {
            FormulaCatalog.shared.registerEphemeral(formula)
        }
        activeEmbeddedFormula = formula
        activeEmbeddedFormulaHash = formula.shortHash
        refreshMissingContent()
    }

    /// Compile-and-activate for the LIVE FORMULA EDITOR. Differs from
    /// `installEmbeddedFormulaIfNeededAndWait` in exactly the ways live
    /// editing needs:
    ///  - no error banner — compile errors return to the editor, which maps
    ///    them to source lines and shows them inline;
    ///  - on failure the previous library keeps rendering (no
    ///    `uninstallEmbeddedFormula`) — keep-last-good;
    ///  - `activeEmbeddedFormula` advances only AFTER the handler succeeds,
    ///    so the renderer's self-heal can never hot-loop a broken draft;
    ///  - successful publication refreshes metadata even when shader code is unchanged.
    func installEmbeddedFormulaForLiveEdit(_ draft: EmbeddedFormula) async -> LiveEditCompileOutcome {
        if draft.effectKind == .surface { return await installSurfaceEffectForLiveEdit(draft) }
        if draft.effectKind == .filter { return await installFilterEffectForLiveEdit(draft) }
        if draft.effectKind == .atmosphere { return await installAtmosphereForLiveEdit(draft) }
        do {
            try draft.validate()
        } catch {
            return .invalid(error)
        }
        guard let handler = activateEmbeddedFormulaHandler else { return .rendererUnavailable }
        cancelStandardShader()
        embeddedFormulaActivationGeneration &+= 1
        let generation = embeddedFormulaActivationGeneration
        do {
            try await handler(draft)
            try Task.checkCancellation()
            guard generation == embeddedFormulaActivationGeneration else { throw CancellationError() }
            renderSettings.withSceneReplacement {
                publishEmbeddedFormula(draft)
                if draft.effectKind == .fractal, renderSettings.fractalType != .custom {
                    renderSettings.fractalType = .custom
                }
                renderSettings.selectFormulaShader(draft)
            }
            return .ready
        } catch {
            return .compileFailed(error)
        }
    }

    /// Install a custom formula at runtime: register with FormulaCatalog +
    /// FormulaCatalog, then ask the renderer to compile and swap in the
    /// MTLLibrary. No-op when `formula` is nil or already active.
    func installEmbeddedFormulaIfNeeded(_ formula: EmbeddedFormula?, isCancellable: Bool = true) {
        Task { @MainActor in
            _ = await self.installEmbeddedFormulaIfNeededAndWait(formula, isCancellable: isCancellable)
        }
    }

    @discardableResult
    func activateEmbeddedFormulaForSceneLoad(_ formula: EmbeddedFormula?) async -> EmbeddedFormulaInstallResult {
        if let formula {
            return await installEmbeddedFormulaIfNeededAndWait(formula, selectForRendering: false)
        }

        uninstallEmbeddedFormula(selectForRendering: false)
        return .ready
    }

    /// Detach the active custom formula and restore default rendering paths.
    func uninstallEmbeddedFormula(selectForRendering: Bool = true) {
        embeddedFormulaActivationGeneration &+= 1
        let generation = embeddedFormulaActivationGeneration
        // A space warp leaves fractalType untouched and drives spaceWarpStrength;
        // reset it on detach so the built-in Twist default doesn't linger at the
        // strength the warp set. (Harmless no-op for custom fractals.)
        let wasWarp = (activeEmbeddedFormula?.effectKind == .spaceWarp)
        FormulaCatalog.shared.unregisterEphemeral()
        cancelStandardShader()
        activeEmbeddedFormula = nil
        activeEmbeddedFormulaHash = nil
        refreshMissingContent()
        if selectForRendering {
            renderSettings.withSceneReplacement {
                renderSettings.selectFormulaShader(nil)
                if wasWarp { renderSettings.spaceWarpStrength = 0 }
            }
        }
        guard selectForRendering else { return }
        let handler = activateEmbeddedFormulaHandler
        Task { @MainActor in
            guard generation == embeddedFormulaActivationGeneration else { return }
            try? await handler?(nil)
        }
    }

    /// Build a default `FractalPreset` for a freshly imported `.threshfx` so the
    /// existing import-preview flow can render it without mutating live formula
    /// registration before the user previews or imports it.
    static func makeCustomPreset(from formula: EmbeddedFormula) -> FractalPreset {
        var preset = FractalPreset(name: formula.name)
        preset.fractalType = .custom
        preset.embeddedFormula = formula
        preset.fractalIterations = formula.defaultIterations ?? 9
        preset.colorIterations = Float(formula.defaultColorIterations ?? 8)

        var fp = FormulaParams()
        fp.rotMatrix1 = matrix_identity_float3x3
        fp.rotMatrix2 = matrix_identity_float3x3
        fp.params = (0,0,0,0, 0,0,0,0, 0,0,0,0, 0,0,0,0)
        for descriptor in formula.params {
            FormulaCatalog.setParam(&fp, index: descriptor.index, value: descriptor.default)
        }
        var values = [Float](repeating: 0, count: 16)
        for i in 0..<16 {
            values[i] = FormulaCatalog.getParam(fp, index: i)
        }
        preset.formulaParamValues = values
        return preset
    }
}
