import Foundation
#if os(macOS)
import AppKit
#endif

/// The library scene whose edits are being tracked.
struct EditingSceneContext {
    /// The scene as it was in the library when it was opened.
    var source: FractalPreset
    /// What counts as unedited: the scene as loaded, or a reset point set since.
    var baseline: FractalPreset
    /// Set when the scene was opened in its saved form while edits kept from
    /// an earlier session exist for it. Those stay as they are until the
    /// scene is edited again in Edit Mode.
    var setAsideKeptEdits = false
}

/// A scene being reopened with its kept edits. `applyLoadedScene` consumes it.
struct PendingSceneRestore {
    var source: FractalPreset
    var baseline: FractalPreset
}

/// Pending scene edits: kept in memory while the app runs, backed up now and
/// then in case it ends unexpectedly, and offered for saving or discarding.
///
/// Edits are kept for the scene in Edit Mode and, on the Mac, for every other
/// scene in the background (see `SceneEditMode`). Otherwise a change to a
/// scene is temporary: opening the scene again, or relaunching, shows it as
/// saved.
extension AppModel {

    /// How often the open scene is checked for edits and the backup refreshed.
    static let pendingSceneEditsBackupInterval: Duration = .seconds(60)

    // MARK: Tracking the open scene

    /// The library's current copy of a scene, if it is in the library.
    func libraryScene(_ id: UUID) -> FractalPreset? {
        presetManager.sceneCatalogPresets.first { $0.id == id }
    }

    func snapshotForSceneEdits(_ source: FractalPreset) -> FractalPreset {
        FractalPreset.fromState(parameterPipeline.settledSceneState(in: renderSettings),
                                name: source.name, id: source.id, createdAt: source.createdAt,
                                embeddedFormula: activeEmbeddedFormula)
    }

    /// Records the open scene's edits, or forgets them once it matches its
    /// saved state again. Only library scenes are tracked, and nothing while
    /// an animation plays, since it owns the displayed values.
    @discardableResult
    func captureCurrentSceneEdits() -> FractalPreset? {
        // A value let go of but still easing is recorded where it will land.
        DragSmoothingClock.shared.settleReleased()
        guard !BenchmarkMode.isActive,
              let context = editingScene,
              !renderSettings.isAnimationPlaying,
              libraryScene(context.source.id) != nil else { return nil }
        // The live view shows the saved state for comparison: the edits are
        // what the scene really holds, so keep them as they are.
        if isShowingSceneEditOriginal {
            return pendingSceneEdits.entry(for: context.source.id)?.edited
        }
        let current = snapshotForSceneEdits(context.source)
        // Outside Edit Mode nothing is kept. Edits kept earlier stay untouched.
        guard keepsSceneEdits(for: context.source.id) else { return current }
        if PendingSceneEdits.differs(current, from: context.baseline) {
            if pendingSceneEdits.entry(for: context.source.id) == nil {
                // Names the parts that changed, to trace a scene that is
                // listed as edited without having been touched.
                let parts = PendingSceneEdits.differingParts(current, from: context.baseline)
                print("📝 [SceneEdits] '\(context.source.name)' counts as edited: \(parts.joined(separator: ", "))")
            }
            pendingSceneEdits.record(PendingSceneEdit(
                source: context.source,
                baseline: context.baseline,
                edited: current,
                updatedAt: Date()
            ))
            editingScene?.setAsideKeptEdits = false
        } else if !context.setAsideKeptEdits {
            pendingSceneEdits.discard(context.source.id)
        }
        return current
    }

    /// Keeps the open scene's edits and stops tracking it.
    func leaveCurrentScene() {
        captureCurrentSceneEdits()
        // A comparison ends with the scene; the next one loads over it.
        isShowingSceneEditOriginal = false
        editingScene = nil
    }

    /// Called by `loadStaticScene` before anything else. Keeps the outgoing
    /// scene's edits, and returns what to load: the scene's kept edits when it
    /// has some, otherwise the scene itself.
    func prepareSceneOpen(_ preset: FractalPreset, options: StaticSceneLoadOptions) -> FractalPreset {
        leaveCurrentScene()
        // Where changes are kept in the background, moving to another scene
        // ends Edit Mode quietly: the changes just captured stay kept.
        if keepsSceneEditsInBackground, let editing = sceneEditModeID, editing != preset.id,
           !options.contains(.externalPreview) {
            sceneEditModeID = nil
        }
        sceneOpeningSource = preset
        pendingSceneRestore = nil
        if BenchmarkMode.isActive || options.contains(.externalPreview) { return preset }
        // An imported file replaces the library copy outright.
        if options.contains(.saveToLibrary) {
            pendingSceneEdits.discard(preset.id)
            return preset
        }
        // Outside Edit Mode a scene always opens as saved.
        guard keepsSceneEdits(for: preset.id),
              let edit = pendingSceneEdits.entry(for: preset.id) else { return preset }
        pendingSceneRestore = PendingSceneRestore(source: preset, baseline: edit.baseline)
        return edit.edited.carryingMetadata(from: preset)
    }

    /// The restore waiting for `preset`, if it is the scene being reopened.
    func pendingRestore(for preset: FractalPreset) -> PendingSceneRestore? {
        guard let restore = pendingSceneRestore, restore.source.id == preset.id else { return nil }
        return restore
    }

    /// Called by `applyLoadedScene` once the scene is in place and Reset has
    /// been pointed at it. A reopened scene's Reset goes to its saved state,
    /// not to the edits it was reopened with.
    func finishSceneOpen(_ loaded: FractalPreset, options: StaticSceneLoadOptions) {
        if options.contains(.externalPreview) {
            sceneOpeningSource = nil
            return
        }
        if let restore = pendingRestore(for: loaded) {
            restoreActiveResetPreset(restore.baseline)
            editingScene = EditingSceneContext(source: restore.source, baseline: restore.baseline)
            pendingSceneRestore = nil
        } else {
            let source = sceneOpeningSource?.id == loaded.id ? sceneOpeningSource ?? loaded : loaded
            editingScene = EditingSceneContext(
                source: source, baseline: activeResetPreset ?? loaded,
                setAsideKeptEdits: pendingSceneEdits.entry(for: loaded.id) != nil)
        }
        sceneOpeningSource = nil
    }

    // MARK: Acting on edits

    /// Writes a scene's kept edits to its file. Returns false if the save
    /// failed; the edits are then kept.
    @discardableResult
    func saveSceneEdits(_ id: UUID) -> Bool {
        // Save shows what it writes: the edits, not the saved state being compared.
        if editingScene?.source.id == id { showSceneEdits(changed: true, for: id) }
        if editingScene?.source.id == id { captureCurrentSceneEdits() }
        guard let edit = pendingSceneEdits.entry(for: id) else {
            // Nothing was changed: the edit just ends.
            if sceneEditModeID == id { sceneEditModeID = nil }
            return true
        }
        let library = libraryScene(id) ?? edit.source
        // On a device with its own view, the edited camera updates that view.
        let saved = library.storing(edit.edited, from: .current)
        // The open scene is saved as the view shows it, so a formula or effect
        // edited in Metal Studio is kept. Edits kept from earlier are a
        // snapshot, and follow what is managed as they would on reopening.
        switch presetManager.updatePreset(saved, asShown: editingScene?.source.id == id) {
        case .saved, .queuedForStorage:
            pendingSceneEdits.discard(id)
            // Saving ends the edit; the scene is then as saved again.
            if sceneEditModeID == id { sceneEditModeID = nil }
            if editingScene?.source.id == id {
                // The saved state is now what Reset returns to.
                editingScene = EditingSceneContext(source: saved, baseline: edit.edited)
                restoreActiveResetPreset(edit.edited)
            }
            pendingSceneEdits.backupIfNeeded()
            return true
        case .failed(let detail):
            errorReporter.report(.preset(.saveFailed(String(localized: "Could not save \(edit.source.name): \(detail)"))))
            return false
        }
    }

    /// Drops a scene's kept edits. The open scene goes back to its saved state.
    func discardSceneEdits(_ id: UUID) {
        let isOpen = editingScene?.source.id == id
        if isOpen { isShowingSceneEditOriginal = false }
        pendingSceneEdits.discard(id)
        pendingSceneEdits.backupIfNeeded()
        if sceneEditModeID == id { sceneEditModeID = nil }
        guard isOpen else { return }
        // Stop tracking first, so reopening keeps nothing from the live view.
        editingScene = nil
        if let library = libraryScene(id) {
            loadStaticScene(library)
        }
    }

    /// A scene saved elsewhere (Edit Scene, a rating) may now match its kept
    /// edits, or the live view. Only identical content clears anything.
    func sceneWasSaved(_ stored: FractalPreset) {
        // The library holds a scene as references; snapshots hold what those
        // resolve to. Compare like with like.
        let preset = stored.resolved(in: effectCatalog).scene
        // Snapshots are in this device's view, so compare against that view.
        let shown = preset.resolved(for: .current)
        if let edit = pendingSceneEdits.entry(for: preset.id),
           !PendingSceneEdits.differs(edit.edited, from: shown, includingView: true) {
            pendingSceneEdits.discard(preset.id)
        }
        guard var context = editingScene, context.source.id == preset.id else { return }
        context.source = preset
        let current = snapshotForSceneEdits(preset)
        if !PendingSceneEdits.differs(current, from: shown, includingView: true) {
            // The last periodic capture can predate the tweaks just saved.
            pendingSceneEdits.discard(preset.id)
            context.baseline = current
            restoreActiveResetPreset(current)
        }
        editingScene = context
    }

    // MARK: Lifecycle

    /// At launch: bring back edits a previous session left, resume tracking
    /// the scene it was showing, and start the occasional backup.
    func startPendingSceneEdits() {
        if BenchmarkMode.isActive { return }
        pendingSceneEdits.restoreBackup()
        resumeSceneTrackingAtLaunch()
        pendingSceneEditsObserver = NotificationCenter.default.addObserver(
            forName: PresetManager.presetDidUpdateNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard let preset = note.userInfo?[PresetManager.updatedPresetKey] as? FractalPreset else { return }
            MainActor.assumeIsolated { self?.sceneWasSaved(preset) }
        }
        pendingSceneEditsBackupTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.pendingSceneEditsBackupInterval)
                guard let self, !Task.isCancelled else { return }
                self.captureCurrentSceneEdits()
                self.pendingSceneEdits.backupIfNeeded()
            }
        }
    }

    /// Resumes tracking the scene the last session was showing. In Edit Mode
    /// the scene is shown as it was left, and its edits are measured against
    /// the backup's baseline when there is one, otherwise against the reset
    /// target saved with the session. Outside Edit Mode a scene that was left
    /// changed goes back to its saved state; edits kept for it stay kept.
    func resumeSceneTrackingAtLaunch() {
        guard let reset = activeResetPreset, reset.name != "__typeDefault__" else { return }
        let edit = pendingSceneEdits.entry(for: reset.id)
        let baseline = edit?.baseline ?? reset
        let source = libraryScene(reset.id) ?? edit?.source ?? reset
        if keepsSceneEdits(for: reset.id) {
            editingScene = EditingSceneContext(source: source, baseline: baseline)
            if edit != nil { restoreActiveResetPreset(baseline) }
            return
        }
        // Moving around a scene is not a change, so the view is kept unless
        // the scene itself is being put back.
        if PendingSceneEdits.differs(snapshotForSceneEdits(reset), from: baseline) {
            renderSettings.withSceneTransaction {
                baseline.apply(to: renderSettings, scope: .session)
                parameterPipeline.resetForSceneLoad()
                // A drag still easing was heading for a value in the scene just replaced.
                DragSmoothingClock.shared.cancelAll()
            }
            syncGestureProcessor()
            controlStateStore.loadFromSettings()
        }
        restoreActiveResetPreset(baseline)
        editingScene = EditingSceneContext(source: source, baseline: baseline,
                                           setAsideKeptEdits: edit != nil)
    }

    /// With the app going to the background or quitting.
    @discardableResult
    func checkpointPendingSceneEdits() -> FractalPreset? {
        let current = captureCurrentSceneEdits()
        pendingSceneEdits.backupIfNeeded()
        return current
    }

    #if os(macOS)
    func terminationReply() -> NSApplication.TerminateReply {
        if BenchmarkMode.isActive { return .terminateNow }
        checkpointPendingSceneEdits()
        let openID = editingScene?.source.id
        var firstPrompt = true
        let result = pendingSceneEdits.resolveQuit(openID: openID, choose: { edits in
            let prompt = SceneQuitPrompt(edits: edits, openID: openID, selectAll: firstPrompt)
            firstPrompt = false
            let choice = prompt.run(canReview: sceneEditsReviewHosts > 0)
            // An in-memory storage queue cannot finish writing after we quit.
            if case .save = choice, StorageLocation.shared.activeRoot == nil {
                StorageLocation.shared.resolveICloud()
                let alert = NSAlert()
                alert.messageText = String(localized: "Scene storage is still connecting.")
                alert.informativeText = String(localized: "Your changes are still open. Try saving again when storage is ready.")
                alert.runModal()
                return .cancel
            }
            return choice
        }, save: { saveSceneEdits($0) })
        switch result {
        case .quit(let baseline):
            // Edit Mode ends with the changes, as Save and Discard end it.
            if let id = sceneEditModeID, pendingSceneEdits.entry(for: id) == nil { sceneEditModeID = nil }
            if let baseline {
                // Inactive/background notifications may checkpoint again after
                // this reply. Never restore a discarded draft on next launch.
                editingScene = nil
                discardedSceneAtQuit = baseline
                saveLastState()
            }
            return .terminateNow
        case .review:
            isSceneEditsReviewPresented = true
            return .terminateCancel
        case .cancel:
            return .terminateCancel
        }
    }
    #endif
}
