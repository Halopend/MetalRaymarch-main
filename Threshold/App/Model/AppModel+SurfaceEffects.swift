import Foundation
import Metal

@MainActor
extension AppModel {
    /// Compiles and applies a pick made in the controls, whether or not they
    /// stay open. `kind` is the slot that was picked, for its own progress and
    /// failure message.
    func chooseSurfaceEffect(_ config: SurfaceEffectConfig, for kind: EffectKind) {
        effectSelectionTask?.cancel()
        // Also while it gets ready: the scene may be open already, and the pick must not wait for the other engine then.
        let engine = EngineTrialSwitch.shared
        if engine.enabled, engine.status.isDrawing || engine.status == .preparing && EngineTrial.canRead(activeEmbeddedFormula, config) {
            return applySurfaceEffectNow(config, for: kind)
        }
        let selection = EffectSelection(kind: kind)
        effectSelection = selection
        effectSelectionTask = Task { @MainActor in
            let outcome = await selectSurfaceEffect(config, stage: kind == .atmosphere ? .atmosphere : .surface)
            guard effectSelection?.id == selection.id else { return }
            switch outcome {
            case .ready: effectSelection = nil
            case .invalid(let error), .compileFailed(let error):
                // Superseded by a newer request: nothing went wrong.
                if error is CancellationError { effectSelection = nil }
                else { effectSelection?.failure = error.localizedDescription }
            default:
                effectSelection?.failure = kind == .atmosphere
                    ? String(localized: "Open the renderer to apply this atmosphere.")
                    : String(localized: "Open the renderer to apply this effect.")
            }
        }
    }

    /// The Verified Engine draws, or is about to, and gets the effect ready by itself. The Standard Engine's shader, which can take a
    /// minute, compiles in the background for when it draws again. If that fails, the scene goes back to what it had.
    private func applySurfaceEffectNow(_ config: SurfaceEffectConfig, for kind: EffectKind) {
        func fail(_ error: any Error) {
            var selection = EffectSelection(kind: kind); selection.failure = error.localizedDescription
            effectSelection = selection
        }
        effectSelectionTask = nil
        effectSelection = nil
        if let error = refusal(of: config) { return fail(error) }
        embeddedFormulaActivationGeneration &+= 1
        let previous = renderSettings.surfaceEffect, formula = activeEmbeddedFormula
        apply(config)
        guard let prepare = prepareSurfaceEffectHandler else { return }
        effectSelectionTask = Task { @MainActor in
            await verifiedEngineGoesFirst()
            guard !Task.isCancelled else { return }
            do { try await prepare(formula, config) }
            catch {
                guard !Task.isCancelled, !(error is CancellationError),
                      EngineEffects(renderSettings.surfaceEffect).key == EngineEffects(config).key else { return }
                apply(previous)
                fail(error)
            }
        }
    }

    func cancelEffectSelection() {
        effectSelectionTask?.cancel()
        effectSelectionTask = nil
        effectSelection = nil
    }

    var isCompilingEffectSelection: Bool {
        effectSelection.map { $0.failure == nil } ?? false
    }

    @discardableResult
    func selectSurfaceEffect(_ config: SurfaceEffectConfig, stage: ShaderCompileStage? = nil) async -> LiveEditCompileOutcome {
        if let error = refusal(of: config) { return .invalid(error) }
        embeddedFormulaActivationGeneration &+= 1
        let generation = embeddedFormulaActivationGeneration
        let formula = activeEmbeddedFormula
        // Standard and bundled Simple need no runtime library on a built-in fractal.
        if let prepare = prepareSurfaceEffectHandler {
            do { try await runCancellableCompile(stage ?? .effects(in: config)) { try await prepare(formula, config) } }
            catch { return .compileFailed(error) }
        } else if config.needsCustomLibrary { return .rendererUnavailable }
        guard !Task.isCancelled, generation == embeddedFormulaActivationGeneration else {
            return .compileFailed(CancellationError())
        }
        apply(config)
        return .ready
    }

    /// Why the scene cannot use this surface effect, if so.
    private func refusal(of config: SurfaceEffectConfig) -> (any Error)? {
        guard let effect = config.effect else { return nil }
        do { try effect.validate() } catch { return error }
        return effect.effectKind == .surface ? nil : SurfaceEffectError.wrongKind
    }

    private func apply(_ config: SurfaceEffectConfig) {
        renderSettings.withSceneReplacement {
            renderSettings.surfaceEffect = config
            // Legacy Simple encoded two choices in one value. Once edited, the
            // light animation is a separate, ordinary static light selection.
            if renderSettings.lightingMode == .simple { renderSettings.lightingMode = .staticLight }
        }
        controlStateStore.loadFromSettings()
        refreshMissingContent()
    }

    /// A Metal Studio edit of an atmosphere: the scene uses the draft (keeping the
    /// values of parameters it still has) and recompiles.
    func installAtmosphereForLiveEdit(_ draft: EmbeddedFormula) async -> LiveEditCompileOutcome {
        var config = renderSettings.surfaceEffect
        config.use(draft)
        // Only the first is compiled into the scene's shader. Another is tried in its place, so its errors show too.
        if config.atmosphereSlot?.id != draft.id, let prepare = prepareSurfaceEffectHandler {
            let formula = activeEmbeddedFormula
            var alone = config
            alone.atmospheres = [AtmosphereLayer(effect: draft)]
            let tried = alone
            do { try await runCancellableCompile(.atmosphere) { try await prepare(formula, tried) } }
            catch { return .compileFailed(error) }
        }
        return await selectSurfaceEffect(config, stage: .atmosphere)
    }

    func importAtmosphereEffect(_ imported: EmbeddedFormula) {
        // As the library files it, so the scene names the library's file.
        let formula = FormulaLibraryStore.libraryForm(of: imported)
        Task { @MainActor in
            do { _ = try formulaLibrary.save(formula) }
            catch {
                errorReporter.report(.preset(.importFailed(error.localizedDescription)))
                return
            }
            switch await installAtmosphereForLiveEdit(formula) {
            case .ready: saveLastState()
            case .compileFailed(let error) where error is CancellationError: break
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
            // A new surface keeps the scene's custom atmosphere, and the
            // name of one this device is missing.
            let (atmospheres, fullStepGlow) = (config.atmospheres, config.fullStepGlow)
            config = SurfaceEffectConfig(effect: draft, useSceneColors: draft.id != BundledSurfaceEffects.simple.id)
            config.atmospheres = atmospheres
            config.fullStepGlow = fullStepGlow
        } else { config.effect = draft }
        return await selectSurfaceEffect(config)
    }

    func importSurfaceEffect(_ imported: EmbeddedFormula) {
        let formula = FormulaLibraryStore.libraryForm(of: imported)
        Task { @MainActor in
            do { _ = try formulaLibrary.save(formula) }
            catch {
                errorReporter.report(.preset(.importFailed(error.localizedDescription)))
                return
            }
            let outcome = await installSurfaceEffectForLiveEdit(formula)
            switch outcome {
            case .ready: saveLastState()
            case .compileFailed(let error) where error is CancellationError: break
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
    func importFilterEffect(_ imported: EmbeddedFormula) {
        let formula = FormulaLibraryStore.libraryForm(of: imported)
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

    /// Everything this device manages that a scene can name: what ships with
    /// the app, then the library. Marked incomplete while the library cannot
    /// be read in full. Built once per state of the library: views read it
    /// in their bodies.
    var effectCatalog: EffectCatalog {
        let library = formulaLibrary
        // Read every time, so a view that reads the catalog is redrawn when
        // the library changes.
        let entries = library.entries
        let key = EffectCatalogCache.Key(revision: library.entriesRevision, isComplete: library.isComplete)
        if let cached = effectCatalogCache, cached.key == key { return cached.catalog }
        let catalog = EffectCatalog.current(library: entries.map(\.formula), isComplete: key.isComplete)
        effectCatalogCache = EffectCatalogCache(key: key, catalog: catalog)
        return catalog
    }

    /// The catalog for deciding how a scene is stored. A save must not take
    /// a library formula for unmanaged only because the library has not been
    /// read yet, so this reads it first (once, on the first save of a launch).
    var storageEffectCatalog: EffectCatalog {
        if !formulaLibrary.hasScanned { formulaLibrary.reloadNow() }
        return effectCatalog
    }

    /// Whether the user chose to embed the open scene's formula and effects.
    var openSceneEmbedsEffects: Bool {
        editingScene?.source.embedsEffects ?? sceneOpeningSource?.embedsEffects ?? false
    }

    /// Whether the open scene came from a self-contained file, whose copies
    /// are used as they are.
    var openSceneIsSelfContained: Bool {
        editingScene?.source.fileIsSelfContained ?? sceneOpeningSource?.fileIsSelfContained ?? false
    }

    /// `preset` with everything it uses in full, ready to export, or nil
    /// after reporting what it names that this device does not have.
    /// `asShown` is for a scene built from what the view shows now, which is
    /// exported as it is, a formula edited in Metal Studio included.
    func sceneReadyForExport(_ preset: FractalPreset, asShown: Bool = false) -> FractalPreset? {
        do { return try preset.selfContained(in: storageEffectCatalog, asShown: asShown) }
        catch SceneExportError.missing(let references) {
            errorReporter.report(.preset(.exportMissingContent(scene: preset.name, missing: references.map(\.name.localizedDisplay))))
            return nil
        } catch {
            errorReporter.report(.preset(.exportFailed(error.localizedDescription)))
            return nil
        }
    }

    /// Exports `preset` as a self-contained `.threshx` off the main actor.
    /// A scene that names something missing, or a file that cannot be
    /// written, is reported; `deliver` then does not run.
    func exportSceneFile(_ preset: FractalPreset, asShown: Bool = false,
                         then deliver: @escaping @MainActor (URL) -> Void) {
        guard let ready = sceneReadyForExport(preset, asShown: asShown) else { return }
        Task { @MainActor [weak self] in
            let result = await Task.detached(priority: .userInitiated) {
                Result { try PresetManager.writeExportFile(ready) }
            }.value
            switch result {
            case .success(let url): deliver(url)
            case .failure(let error):
                self?.errorReporter.report(.preset(.exportFailed(error.localizedDescription)))
            }
        }
    }

    // MARK: Missing content

    /// What the view shows a stand-in for: each formula or effect the scene
    /// names that this device does not have, read from the live scene. A
    /// slot the user has since given something else is no longer in it, and
    /// neither is anything while an animation plays its own.
    var liveMissingContent: [FormulaReference] {
        var found: [FormulaReference] = []
        func note(_ item: EmbeddedFormula?) {
            guard let item, item.isUnresolved, let reference = item.reference,
                  !found.contains(where: { $0.kind == reference.kind && $0.id == reference.id }) else { return }
            found.append(reference)
        }
        if let active = activeEmbeddedFormula,
           active.effectKind != .fractal || renderSettings.fractalType == .custom { note(active) }
        let surface = renderSettings.surfaceEffect
        note(surface.effectSlot)
        surface.atmospheres.forEach { note($0.effect) }
        renderSettings.filterLayers.forEach { note($0.custom?.effect) }
        return found
    }

    /// Records what the scene being opened names that this device lacks, and
    /// says so once. The scene shows stand-ins meanwhile and keeps its
    /// references (`FractalPreset.resolved(in:)`).
    func noteMissingContent(_ missing: [FormulaReference], announce: Bool = true) {
        let changed = missing != openSceneMissing
        openSceneMissing = missing
        guard announce, changed, !missing.isEmpty else { return }
        errorReporter.report(.preset(.missingContent(missing.map(\.name.localizedDisplay))))
    }

    /// Brings `openSceneMissing` back in line with the live scene, once the
    /// scene is in place: call it wherever a formula or effect slot is given
    /// something else. While a scene is still loading the list is what that
    /// scene named, and is left alone.
    /// `force` is for the load itself, once it has put the scene in place.
    func refreshMissingContent(force: Bool = false) {
        guard force || staticSceneLoadTask == nil else { return }
        let live = liveMissingContent
        if live != openSceneMissing { openSceneMissing = live }
    }

    /// What a notice lists: the live scene's, so it is right whenever it is
    /// drawn; while a scene is loading, what that scene named.
    var missingContentShown: [FormulaReference] {
        let noted = openSceneMissing
        return staticSceneLoadTask == nil ? liveMissingContent : noted
    }

    /// The library changed: if the open scene was waiting for something it
    /// names, and it is there now, reopen the scene so it takes its place
    /// everywhere at once (the view, Reset, kept edits).
    func retryUnresolvedReferences() {
        refreshMissingContent()
        guard !openSceneMissing.isEmpty else { return }
        let catalog = effectCatalog
        guard openSceneMissing.contains(where: { catalog.managed($0) != nil }),
              let id = editingScene?.source.id ?? sceneOpeningSource?.id,
              let library = presetManager.presets.first(where: { $0.id == id }) else { return }
        loadStaticScene(library)
    }

    /// A save to the library filed a formula or effect under another id than
    /// the open scene holds it under (the user's own version of one the app
    /// ships). The scene's copy takes that id, values in place, so the scene
    /// names the library's file from here on.
    func adoptLibraryIdentity(of saved: EmbeddedFormula, replacing oldID: String) {
        guard saved.id != oldID else { return }
        switch saved.effectKind {
        case .fractal, .spaceWarp:
            guard var active = activeEmbeddedFormula, active.effectKind == saved.effectKind, active.id == oldID,
                  saved.effectKind == .spaceWarp || renderSettings.fractalType == .custom else { return }
            active.id = saved.id
            Task { @MainActor in
                guard case .ready = await installEmbeddedFormulaForLiveEdit(active) else { return }
                controlStateStore.loadFromSettings()
                saveLastState()
            }
        case .surface, .atmosphere:
            var config = renderSettings.surfaceEffect
            if saved.effectKind == .surface, var effect = config.effect, effect.id == oldID {
                effect.id = saved.id
                config.effect = effect
            } else if saved.effectKind == .atmosphere, config.atmospheres.contains(where: { $0.effect.id == oldID }) {
                for index in config.atmospheres.indices where config.atmospheres[index].effect.id == oldID { config.atmospheres[index].effect.id = saved.id }
            } else { return }
            Task { @MainActor in
                guard case .ready = await selectSurfaceEffect(config) else { return }
                saveLastState()
            }
        case .filter:
            var layers = renderSettings.filterLayers
            var changed = false
            for index in layers.indices {
                guard var settings = layers[index].custom, settings.effect.id == oldID else { continue }
                settings.effect.id = saved.id
                layers[index].filter = .custom(settings)
                changed = true
            }
            guard changed else { return }
            renderSettings.filterLayers = layers
            controlStateStore.loadFromSettings()
            saveLastState()
        }
    }

    /// Swaps the catalog's version of `effect` into the open scene wherever it
    /// is used, keeping values by control name. For a scene that embeds its
    /// effects, which never takes a new version on its own.
    @discardableResult
    func useLatestVersion(of effect: EmbeddedFormula) async -> LiveEditCompileOutcome {
        guard let latest = effectCatalog.newerVersion(of: effect) else { return .ready }
        let only = EffectCatalog([latest])
        var config = renderSettings.surfaceEffect
        if config.link(to: only) {
            let outcome = await selectSurfaceEffect(config)
            guard case .ready = outcome else { return outcome }
        }
        var layers = renderSettings.filterLayers
        if layers.link(to: only) {
            let outcome = await compileFilterEffect(latest)
            guard case .ready = outcome else { return outcome }
            renderSettings.filterLayers = layers
            controlStateStore.loadFromSettings()
        }
        saveLastState()
        return .ready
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

/// The catalog built for one state of the library.
struct EffectCatalogCache {
    struct Key: Equatable {
        var revision: Int
        var isComplete: Bool
    }
    var key: Key
    var catalog: EffectCatalog
}
