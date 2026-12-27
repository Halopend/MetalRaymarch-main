//
//  AppModel+ExternalImport.swift
//  Threshold
//
//  Open-file flow (.thresh / .threshanim / .threshfx, plus legacy aliases):
//  open -> background decode -> direct load when already in the active store,
//  otherwise a confirmation sheet -> preview (with restore-on-cancel) or
//  import commit. Nothing is saved, installed or compiled before the sheet's
//  Import or Preview is chosen.
//  Kept outside AppModel so the app coordinator remains focused.
//

import Foundation

/// A decoded external document is transferred exactly once from the detached
/// parser to AppModel's main actor. The payloads are value graphs and remain
/// immutable while in transit.
private struct ExternalFileDecodeResult: @unchecked Sendable {
    enum Payload {
        case preset(FractalPreset)
        case animation(AnimationScene)
        case formula(EmbeddedFormulaContainer)
    }

    let payload: Payload?
    let failureDescription: String?

    static func success(_ payload: Payload) -> Self {
        Self(payload: payload, failureDescription: nil)
    }

    static func failure(_ description: String) -> Self {
        Self(payload: nil, failureDescription: description)
    }
}

extension AppModel {

    func openExternalFile(_ url: URL) {
        // Retire an older open request before presenting this one. A generation
        // guard prevents a cancelled parser from clearing the newer request's
        // progress UI if its JSON decode finishes late.
        externalImportDecodeTask?.cancel()
        externalImportDecodeGeneration &+= 1
        let generation = externalImportDecodeGeneration

        clearExternalPreview(restorePreviewedState: true)
        // A confirmed import still compiling carries on.
        externalImportFailure = nil
        pendingExternalImport = nil

        guard let format = ThresholdExportFormat(fileExtension: url.pathExtension) else {
            externalImportLoadingFileName = nil
            errorReporter.report(.preset(.importFailed(String(localized: "Unsupported Threshold file: \(url.lastPathComponent)."))))
            return
        }

        // Security-scoped access intentionally spans the detached read/decode:
        // stopping it immediately after creating the task can make Files/iCloud
        // URLs fail midway through hydration.
        let didStartAccessing = url.startAccessingSecurityScopedResource()
        externalImportLoadingFileName = url.lastPathComponent
        ensureWindowContentVisible()

        externalImportDecodeTask = Task { @MainActor [weak self] in
            guard let self else {
                if didStartAccessing {
                    url.stopAccessingSecurityScopedResource()
                }
                return
            }
            defer {
                if didStartAccessing {
                    url.stopAccessingSecurityScopedResource()
                }
                if externalImportDecodeGeneration == generation {
                    externalImportLoadingFileName = nil
                    externalImportDecodeTask = nil
                }
            }

            // Give SwiftUI enough time to commit and draw the loading overlay
            // before a large document starts consuming CPU and memory bandwidth.
            // This is deliberately short for small files but long enough to span
            // several display frames on every supported refresh rate.
            do {
                try await Task.sleep(for: .milliseconds(120))
            } catch {
                return
            }
            guard externalImportDecodeGeneration == generation else { return }

            let worker = Task.detached(priority: .userInitiated) {
                Self.decodeExternalFile(at: url, format: format)
            }
            let result = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
            guard !Task.isCancelled,
                  externalImportDecodeGeneration == generation else { return }

            let isInActiveStore = await isOpenURLInActiveStore(url)
            guard !Task.isCancelled,
                  externalImportDecodeGeneration == generation else { return }

            finishOpeningExternalFile(
                result,
                fileName: url.lastPathComponent,
                format: format,
                isInActiveStore: isInActiveStore
            )
        }
    }

    /// iCloud root discovery is asynchronous at launch. Give it a short chance
    /// to resolve before classifying an opened iCloud document as external, so a
    /// Finder open during app startup cannot produce a redundant import prompt.
    private func isOpenURLInActiveStore(_ url: URL) async -> Bool {
        let storage = StorageLocation.shared
        if storage.containsInActiveStore(url) { return true }
        guard storage.mode == .iCloud, storage.activeRoot == nil else { return false }

        for _ in 0..<40 {
            do {
                try await Task.sleep(for: .milliseconds(50))
            } catch {
                return false
            }
            if storage.containsInActiveStore(url) { return true }
            if storage.activeRoot != nil { return false }
        }
        return false
    }

    private nonisolated static func decodeExternalFile(
        at url: URL,
        format: ThresholdExportFormat
    ) -> ExternalFileDecodeResult {
        do {
            switch format.category {
            case .preset:
                let data = try Data(contentsOf: url, options: [.mappedIfSafe])
                let decoder = JSONDecoder()
                decoder.dateDecodingStrategy = .iso8601
                var preset = try SceneFileCodec.decode(FractalPreset.self, from: data, decoder: decoder)
                preset.adoptFileExtension(url.pathExtension)
                return .success(.preset(preset))

            case .animation:
                let data = try Data(contentsOf: url, options: [.mappedIfSafe])
                let decoder = JSONDecoder()
                decoder.dateDecodingStrategy = .iso8601
                return .success(.animation(try SceneFileCodec.decode(AnimationScene.self, from: data, decoder: decoder)))

            case .formula:
                return .success(.formula(try EmbeddedFormulaContainer.decode(fromContainerAt: url)))
            }
        } catch {
            return .failure(error.localizedDescription)
        }
    }

    private func finishOpeningExternalFile(
        _ result: ExternalFileDecodeResult,
        fileName: String,
        format: ThresholdExportFormat,
        isInActiveStore: Bool
    ) {
        guard let payload = result.payload else {
            let detail = result.failureDescription.map { ": \($0)" } ?? ""
            switch format.category {
            case .animation:
                errorReporter.report(.animation(.importFailed(String(localized: "Could not read \(fileName)\(detail)"))))
            case .preset, .formula:
                errorReporter.report(.preset(.importFailed(String(localized: "Could not read \(fileName)\(detail)"))))
            }
            return
        }

        if isInActiveStore {
            openManagedStoreFile(payload)
            return
        }

        switch payload {
        case .preset(let preset):
            pendingExternalImport = ExternalFileImportRequest(
                fileName: fileName,
                // The extension the library will give it, which follows what
                // the scene holds and not the name of the file it came in.
                fileExtension: presetManager.stored(preset).storeExtension,
                payload: .preset(preset)
            )
            ensureWindowContentVisible()

        case .animation(let scene):
            guard animationManager != nil else {
                errorReporter.report(.animation(.importFailed(String(localized: "Animation manager is unavailable."))))
                return
            }
            pendingExternalImport = ExternalFileImportRequest(
                fileName: fileName,
                fileExtension: format.ext,
                payload: .animation(scene)
            )
            ensureWindowContentVisible()

        case .formula(let container):
            // Every kind is confirmed first: the sheet says what the file is
            // and what it replaces. A fractal opens as a scene built around
            // it, so it keeps the preset path and its live preview; the other
            // kinds change one part of the current scene.
            let payload: ExternalFileImportPayload = container.formula.effectKind == .fractal
                ? .preset(AppModel.makeCustomPreset(from: container.formula))
                : .effect(container.formula)
            pendingExternalImport = ExternalFileImportRequest(
                fileName: fileName,
                fileExtension: format.ext,
                payload: payload
            )
            ensureWindowContentVisible()
        }
    }

    /// Open a document that already belongs to the active local/iCloud library.
    /// Nothing is persisted here: the folder is already the source of truth.
    private func openManagedStoreFile(_ payload: ExternalFileDecodeResult.Payload) {
        switch payload {
        case .preset(let preset):
            loadStaticScene(preset)

        case .animation(let scene):
            guard animationManager != nil else {
                errorReporter.report(.animation(.importFailed(String(localized: "Animation manager is unavailable."))))
                return
            }
            openManagedAnimationScene(scene)

        case .formula(let container):
            if container.formula.effectKind == .surface {
                importSurfaceEffect(container.formula)
                ensureWindowContentVisible()
                return
            }
            if container.formula.effectKind == .filter {
                importFilterEffect(container.formula)
                ensureWindowContentVisible()
                return
            }
            if container.formula.effectKind == .atmosphere {
                importAtmosphereEffect(container.formula)
                ensureWindowContentVisible()
                return
            }
            if container.formula.effectKind == .spaceWarp {
                installSpaceWarp(container.formula)
                saveLastState()
            } else {
                loadStaticScene(AppModel.makeCustomPreset(from: container.formula))
            }
        }

        ensureWindowContentVisible()
    }

    private func openManagedAnimationScene(_ scene: AnimationScene) {
        guard let formula = scene.embeddedFormula else {
            uninstallEmbeddedFormula(selectForRendering: false)
            animationManager?.currentScene = scene
            return
        }


        Task { @MainActor [self] in
            let installResult = await activateEmbeddedFormulaForSceneLoad(formula)
            let ready: Bool
            switch installResult {
            case .ready:
                ready = true
            case .deferred:
                ready = await waitForRendererAndActivate(formula)
                if !ready {
                    queueSceneApplyAfterFormulaActivation(formulaHash: formula.shortHash) { [self] in
                        animationManager?.currentScene = scene
                        ensureWindowContentVisible()
                    }
                    return
                }
            case .failed:
                ready = false
            }
            guard ready else { return }
            animationManager?.currentScene = scene
            ensureWindowContentVisible()
        }
    }

    func previewExternalImport(_ request: ExternalFileImportRequest) {
        customSceneDiagnostic("🔬 [CSDiag] previewExternalImport id=\(request.id) payload=\(request.payload)")
        if activeExternalPreviewID != request.id {
            clearExternalPreview(restorePreviewedState: true)
            activeExternalPreviewID = request.id
        }

        switch request.payload {
        case .preset(let preset):
            customSceneDiagnostic("🔬 [CSDiag] previewExternalImport .preset name='\(preset.name)' ft=\(preset.fractalType.rawValue) embeddedFormula=\(preset.embeddedFormula?.name ?? "nil")")
            if externalPreviewRestorePreset == nil {
                externalPreviewEditingScene = editingScene
                externalPreviewRestorePreset = FractalPreset.fromSettings(
                    renderSettings,
                    name: "__externalPreviewRestore__",
                    embeddedFormula: activeEmbeddedFormula
                )
            }
            if !externalPreviewCapturedEmbeddedFormula {
                externalPreviewRestoreEmbeddedFormula = activeEmbeddedFormula
                externalPreviewRestoreShader = renderSettings.snapshot().shaderBinding
                externalPreviewCapturedEmbeddedFormula = true
            }
            // Defer to the shared scene-load helper so external previews get
            // the same eased transition + gesture overrides as keyboard loads.
            // Guard against stale previews being applied if the user has already
            // moved on to a different import request.
            Task { @MainActor [self] in
                guard activeExternalPreviewID == request.id else { return }
                loadStaticScene(preset, options: [.externalPreview])
            }

        case .animation(let scene):
            if !externalPreviewCapturedScene {
                externalPreviewRestoreScene = animationManager?.currentScene
                externalPreviewCapturedScene = true
            }
            if !externalPreviewCapturedEmbeddedFormula {
                externalPreviewRestoreEmbeddedFormula = activeEmbeddedFormula
                externalPreviewRestoreShader = renderSettings.snapshot().shaderBinding
                externalPreviewCapturedEmbeddedFormula = true
            }
            guard let formula = scene.embeddedFormula else {
                // PREVIEW ≠ COMMIT: the commit path (see the matching branch in
                // `importExternalFile`) detaches the custom slot with
                // `uninstallEmbeddedFormula`. The preview used to call
                // `installEmbeddedFormulaIfNeeded(nil)` — a no-op — so the
                // previous custom formula kept rendering through the preview
                // and the scene visibly jumped at commit.
                uninstallEmbeddedFormula(selectForRendering: false)
                animationManager?.currentScene = scene
                return
            }

            Task { @MainActor in
                // Guard BEFORE installing: a superseded preview must not
                // compile/activate its formula at all (the old check only
                // ran after the install had already started).
                guard activeExternalPreviewID == request.id else { return }
                let installResult = await activateEmbeddedFormulaForSceneLoad(formula)
                let ready: Bool
                switch installResult {
                case .ready:
                    ready = true
                case .deferred:
                    ready = await waitForRendererAndActivate(formula)
                    if !ready {
                        // Renderer never came up within the wait: queue the
                        // apply behind the activation handler instead of
                        // silently dropping the preview.
                        queueSceneApplyAfterFormulaActivation(formulaHash: formula.shortHash) { [self] in
                            guard activeExternalPreviewID == request.id else { return }
                            animationManager?.currentScene = scene
                        }
                        return
                    }
                case .failed:
                    ready = false
                }
                guard ready, activeExternalPreviewID == request.id else { return }
                animationManager?.currentScene = scene
            }

        case .effect:
            // No live preview: applying an effect means compiling it into the
            // scene, which is the import itself.
            break
        }
    }

    /// Preview chosen from the import sheet: load the file live, then dismiss
    /// the sheet so the viewport is free to interact with. The preview stays
    /// pending (with its restore snapshot) until the scene switcher's preview
    /// card commits or discards it.
    func beginInteractiveExternalPreview(_ request: ExternalFileImportRequest) {
        previewExternalImport(request)
        externalPreviewSession = request
        if pendingExternalImport?.id == request.id {
            pendingExternalImport = nil
        }
        ensureWindowContentVisible()
    }

    /// "Import" from the preview card. A static scene whose preview has already
    /// landed is saved to the library as-is without being re-applied, so any
    /// exploring done during the preview is kept on screen instead of easing
    /// back to the file's starting values. Previews still loading (or queued
    /// behind a custom-shader compile) and animation scenes go through the
    /// regular import path.
    func commitExternalPreview() {
        guard let request = externalPreviewSession else { return }
        customSceneDiagnostic("🔬 [CSDiag] commitExternalPreview id=\(request.id)")
        switch request.payload {
        case .preset(let preset):
            let previewHasLanded = staticSceneLoadTask == nil && pendingPresetForActivation == nil
            if previewHasLanded {
                commitPreviewedStaticScene(preset)
            } else {
                importExternalFile(request)
            }
        case .animation, .effect:
            importExternalFile(request)
        }
        // No unconditional reset here: each commit path ends the session via
        // `clearExternalPreview` once it succeeds, so a failed save leaves the
        // preview card up for a retry or Discard.
    }

    /// "Discard Preview" from the preview card: restore what was on screen
    /// before Preview was chosen.
    func discardExternalPreview() {
        guard let session = externalPreviewSession else { return }
        if backgroundExternalImport?.id == session.id { backgroundExternalImport = nil }
        // A preview that is still loading (e.g. waiting on a shader compile)
        // must not land on top of the restored scene afterwards.
        staticSceneLoadTask?.cancel()
        staticSceneLoadGeneration &+= 1
        clearExternalPreview(restorePreviewedState: true)
        ensureWindowContentVisible()
    }

    /// Imports a confirmed file. Its sheet closes at once: compiling can take
    /// tens of seconds, and goes on in the background behind the viewport's
    /// compile status. If it fails, the sheet comes back.
    func importExternalFile(_ request: ExternalFileImportRequest) {
        externalImportFailure = nil
        backgroundExternalImport = request
        if pendingExternalImport?.id == request.id { pendingExternalImport = nil }
        customSceneDiagnostic("🔬 [CSDiag] importExternalFile id=\(request.id)")
        switch request.payload {
        case .preset(let preset):
            customSceneDiagnostic("🔬 [CSDiag] importExternalFile .preset name='\(preset.name)' ft=\(preset.fractalType.rawValue) embeddedFormula=\(preset.embeddedFormula?.name ?? "nil")")
            // External imports are the only path that needs to (a) persist the
            // preset to the user's library, (b) write the new state to
            // lastState.json, and (c) close the import sheet. The shared helper
            // handles all of those when asked, otherwise behaves like the
            // in-app scene load.
            loadStaticScene(preset, options: [.saveToLibrary, .persistLastState, .closeExternalSheet])
            let load = staticSceneLoadTask
            Task { @MainActor [self] in
                await load?.value
                // Already reported in the error banner.
                externalImportDidFail(request, message: nil)
            }
            return

        case .animation(let scene):
            guard let formula = scene.embeddedFormula else {
                uninstallEmbeddedFormula(selectForRendering: false)
                let importedScene = animationManager?.importScene(scene)
                animationManager?.currentScene = importedScene
                finishExternalImport()
                return
            }

            Task { @MainActor [self] in
                let installResult = await activateEmbeddedFormulaForSceneLoad(formula)
                let ready: Bool
                switch installResult {
                case .ready:
                    ready = true
                case .deferred:
                    ready = await waitForRendererAndActivate(formula)
                    if !ready {
                        // Renderer never came up within the wait. Persist the
                        // import + close the sheet now (the user's intent is
                        // committed), and queue the scene apply behind the
                        // activation handler so it loads when they enter the
                        // immersive space instead of being silently dropped.
                        let importedScene = self.animationManager?.importScene(scene)
                        self.finishExternalImport()
                        queueSceneApplyAfterFormulaActivation(formulaHash: formula.shortHash) { [self] in
                            animationManager?.currentScene = importedScene
                        }
                        return
                    }
                case .failed:
                    ready = false
                }
                guard ready else {
                    externalImportDidFail(request, message: nil)
                    return
                }
                // Cancelled or replaced by a newer import while compiling.
                guard backgroundExternalImport?.id == request.id else { return }
                let importedScene = animationManager?.importScene(scene)
                animationManager?.currentScene = importedScene
                finishExternalImport()
            }
            return

        case .effect(let formula):
            externalEffectImportTask = Task { @MainActor [self] in
                let failure = await importConfirmedEffect(formula)
                guard !Task.isCancelled else { return }
                guard backgroundExternalImport?.id == request.id else {
                    // A newer import took over; its sheet or compile stays.
                    if let failure { errorReporter.report(.preset(.importFailed(failure))) }
                    return
                }
                externalEffectImportTask = nil
                if let failure {
                    externalImportDidFail(request, message: failure)
                } else {
                    backgroundExternalImport = nil
                }
            }
            return
        }
    }

    /// An import landed: end its preview, and its sheet if that is still open.
    /// A sheet opened meanwhile for another file is left alone.
    func finishExternalImport() {
        let finished = backgroundExternalImport?.id
        backgroundExternalImport = nil
        if finished == nil || activeExternalPreviewID == nil || activeExternalPreviewID == finished {
            clearExternalPreview(restorePreviewedState: false)
        }
        if finished == nil || pendingExternalImport?.id == finished { pendingExternalImport = nil }
        ensureWindowContentVisible()
    }

    /// Brings the sheet of a failed import back to try again or cancel. Does
    /// nothing when the import landed, was cancelled or was replaced.
    private func externalImportDidFail(_ request: ExternalFileImportRequest, message: String?) {
        guard backgroundExternalImport?.id == request.id else { return }
        backgroundExternalImport = nil
        // The preview card is still up for a retry; or another file is waiting.
        guard externalPreviewSession?.id != request.id, pendingExternalImport == nil else {
            if let message { errorReporter.report(.preset(.importFailed(message))) }
            return
        }
        externalImportFailure = message.map { ExternalImportFailure(requestID: request.id, message: $0) }
        pendingExternalImport = request
        ensureWindowContentVisible()
    }

    /// What importing `formula` would displace right now, for the sheet.
    func effectImportContext(for formula: EmbeddedFormula) -> EffectImportContext {
        var context = EffectImportContext()
        if let active = activeEmbeddedFormula, !active.isBundledConstructionPrimitive {
            switch active.effectKind {
            case .spaceWarp: context.spaceWarpName = active.name
            case .fractal where renderSettings.fractalType == .custom: context.customFractalName = active.name
            default: break
            }
        }
        let surface = renderSettings.surfaceEffect
        context.surfaceName = surface.effect?.name
        context.atmosphereName = surface.atmosphere?.name
        context.replacedAtmosphereName = surface.atmospheres.first { $0.effect.id == formula.id }?.effect.name
        context.filterLayerCount = renderSettings.filterLayers.count
        if let existing = formulaLibrary.entries.first(where: { $0.formula.id == formula.id })?.formula {
            // Same source with other presets still replaces the library's file.
            context.libraryMatch = existing.sourceHash == formula.sourceHash
                && (formula.presets == nil || formula.presets == existing.presets)
                ? .identical
                : .differentSource(name: existing.name)
        }
        return context
    }

    /// Import a surface effect, atmosphere, filter or space warp the sheet
    /// confirmed. The Metal is compiled first and the library file is written
    /// only once it builds, so a file that does not compile leaves nothing
    /// behind. Returns the message to show in the sheet, or nil on success.
    private func importConfirmedEffect(_ imported: EmbeddedFormula) async -> String? {
        // Under the id the library files it under, so the scene names the
        // library's file and not a copy of its own.
        var formula = FormulaLibraryStore.libraryForm(of: imported)
        // A file without presets (an older export) keeps the ones the library holds for the same source.
        if formula.presets == nil,
           let existing = formulaLibrary.entries.first(where: { $0.formula.id == formula.id })?.formula,
           existing.sourceHash == formula.sourceHash {
            formula.presets = existing.presets
        }
        do { try formula.validate() } catch { return error.localizedDescription }

        switch formula.effectKind {
        case .surface, .atmosphere:
            let outcome = formula.effectKind == .surface
                ? await installSurfaceEffectForLiveEdit(formula)
                : await installAtmosphereForLiveEdit(formula)
            switch outcome {
            case .ready:
                do { _ = try formulaLibrary.save(formula) }
                catch {
                    // Applied but not filed: the scene still carries it.
                    errorReporter.report(.preset(.importFailed(String(localized: "“\(formula.name)” is applied to this scene, but could not be saved to your library: \(error.localizedDescription)"))))
                }
                saveLastState()
                return nil
            case .compileFailed(let error) where error is CancellationError:
                // Another shader compile started first; the file is not at fault.
                return Task.isCancelled ? nil : String(localized: "Another shader compile interrupted this import. Choose Import again.")
            case .invalid(let error), .compileFailed(let error):
                return error.localizedDescription
            case .rendererUnavailable, .disabled:
                // Without a renderer there is nothing to compile against (on
                // Vision Pro, before the immersive space opens). Keep the file
                // so it can be chosen once the renderer is up.
                do { _ = try formulaLibrary.save(formula) } catch { return error.localizedDescription }
                errorReporter.report(.preset(.importFailed(String(localized: "“\(formula.name)” was saved without being checked. Open the renderer, then choose it to apply it."))))
                return nil
            }

        case .filter:
            var outcome = LiveEditCompileOutcome.compileFailed(CancellationError())
            do { outcome = try await runCancellableCompile(.filter) { [self] in await compileFilterEffect(formula) } }
            catch { return nil }
            switch outcome {
            case .ready: break
            case .invalid(let error), .compileFailed(let error): return error.localizedDescription
            case .rendererUnavailable, .disabled:
                return String(localized: "This device has no Metal renderer to check the filter with.")
            }
            guard !Task.isCancelled else { return nil }
            do { _ = try formulaLibrary.save(formula) } catch { return error.localizedDescription }
            var layers = renderSettings.filterLayers
            // A full stack keeps the saved filter out of the scene; the sheet
            // said so before Import was chosen.
            if layers.count < PostFilterLayer.maximumCount {
                layers.append(PostFilterLayer(filter: .custom(CustomFilterSettings(effect: formula))))
                renderSettings.filterLayers = layers
                controlStateStore.loadFromSettings()
                saveLastState()
            }
            return nil

        case .spaceWarp:
            // The install reports a compile error through the error banner.
            guard await applySpaceWarp(formula) else {
                return Task.isCancelled ? nil : String(localized: "The space warp could not be applied. Nothing was changed.")
            }
            saveLastState()
            return nil

        case .fractal:
            // Fractal files are confirmed as scenes (`.preset`), never here.
            return nil
        }
    }

    func cancelExternalImport(_ request: ExternalFileImportRequest) {
        if externalImportFailure?.requestID == request.id { externalImportFailure = nil }
        if activeExternalPreviewID == request.id {
            clearExternalPreview(restorePreviewedState: true)
        }
        if pendingExternalImport?.id == request.id {
            pendingExternalImport = nil
        }
    }

    func clearExternalPreview(restorePreviewedState: Bool) {
        if restorePreviewedState {
            if let binding = externalPreviewRestoreShader {
                renderSettings.registerPreparedShader(binding, for: externalPreviewRestoreEmbeddedFormula)
            }
            if externalPreviewCapturedEmbeddedFormula {
                if let formula = externalPreviewRestoreEmbeddedFormula {
                    installEmbeddedFormulaIfNeeded(formula)
                } else {
                    uninstallEmbeddedFormula(selectForRendering: false)
                }
            }
            if let preset = externalPreviewRestorePreset {
                preset.apply(
                    to: renderSettings,
                    resetEnvironment: true,
                    scope: .session
                )
                syncGestureProcessor()
                // The scene shown before the preview is back, edits included,
                // so resume tracking it.
                if let context = externalPreviewEditingScene {
                    editingScene = context
                }
                controlStateStore.loadFromSettings()
            }
            if externalPreviewCapturedScene {
                animationManager?.currentScene = externalPreviewRestoreScene
            }
        }

        externalPreviewRestorePreset = nil
        externalPreviewEditingScene = nil
        externalPreviewRestoreShader = nil
        externalPreviewRestoreScene = nil
        externalPreviewRestoreEmbeddedFormula = nil
        externalPreviewCapturedScene = false
        externalPreviewCapturedEmbeddedFormula = false
        activeExternalPreviewID = nil
        externalPreviewSession = nil
        // Drop any animation-scene apply queued behind a deferred formula
        // activation. Without this, a queued closure from an abandoned preview
        // (cancel) or a superseded import (opening a new file) could fire later
        // when an unrelated formula with a colliding shortHash activates,
        // applying the wrong scene. Every code path that queues a scene does so
        // *after* its clearExternalPreview call, so this never drops a live queue.
        pendingSceneApplyAfterActivation = nil
        // Same treatment for the queued-preset slot and its structured poll:
        // stop the poll so an abandoned deferred import can't keep running to
        // its timeout (double compile + bogus banner), and clear the slot so a
        // cancelled scene can't apply on the next handler bind. Callers that
        // queue a preset do so *after* their clearExternalPreview call, so
        // this never drops a live queue (same invariant as the scene slot).
        pendingPresetActivationTask?.cancel()
        pendingPresetActivationGeneration &+= 1
        pendingPresetForActivation = nil
        pendingPresetSceneNavigationRequest = nil
    }
}
