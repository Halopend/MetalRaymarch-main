import Foundation

/// Edit Mode decides whether changes to a scene are kept and offered for
/// saving. On the Mac every scene is always in it. On iPhone, iPad and Vision
/// Pro, which are mostly for play, one scene at a time is put in Edit Mode
/// with its Edit button in the scene library: until then a change is
/// temporary, and the scene opens as saved the next time.
enum SceneEditMode {
    static let sceneIDKey = "SceneEdits.editingSceneID"

    /// Whether Edit Mode is something a scene is put in. False where every
    /// scene is always in it.
    #if os(macOS)
    static let isPerScene = false
    #else
    static let isPerScene = true
    #endif

    static func storedSceneID() -> UUID? {
        guard isPerScene, !BenchmarkMode.isActive else { return nil }
        return UserDefaults.standard.string(forKey: sceneIDKey).flatMap(UUID.init(uuidString:))
    }

    static func store(_ id: UUID?) {
        guard isPerScene, !BenchmarkMode.isActive else { return }
        UserDefaults.standard.set(id?.uuidString, forKey: sceneIDKey)
    }
}

/// Asked in Edit Mode when another scene is opened while the open one has
/// unsaved changes.
struct SceneLeavePrompt: Identifiable {
    var id: UUID { edit.id }
    let edit: PendingSceneEdit
    /// The scene to open once the question is answered.
    let destination: FractalPreset
}

/// A scene's changes shown next to its saved state.
struct SceneEditPreviewRequest: Identifiable {
    /// The edited scene.
    let id: UUID
    /// Set when opened from the leave prompt: saving or discarding then goes
    /// on to open this scene.
    let destination: FractalPreset?
}

extension AppModel {

    // MARK: Edit Mode

    /// Whether changes to this scene are kept for it. Outside Edit Mode they
    /// last only until the scene is opened again.
    func keepsSceneEdits(for id: UUID) -> Bool {
        keepsSceneEditsOverride ?? (!SceneEditMode.isPerScene || sceneEditModeID == id)
    }

    /// Whether this scene shows as being edited, with Save and Discard.
    func isInSceneEditMode(_ id: UUID) -> Bool {
        SceneEditMode.isPerScene && sceneEditModeID == id
    }

    /// Whether a library scene can be put in Edit Mode. Reads only observed
    /// state, so the Edit button follows it; the caller passes the open scene.
    func canBeginSceneEditMode(_ id: UUID) -> Bool {
        // A scene that has since left the library no longer holds the mode.
        let isFree = sceneEditModeID.flatMap(libraryScene) == nil
        return SceneEditMode.isPerScene && isFree && libraryScene(id) != nil
    }

    /// Puts the open scene in Edit Mode. What has been changed in view since
    /// it was opened becomes its first edit. A scene with edits kept from an
    /// earlier session picks those up again instead.
    func beginSceneEditMode(_ id: UUID) {
        // Not while the scene is still loading: there is nothing to track yet.
        guard canBeginSceneEditMode(id), editingScene?.source.id == id else { return }
        sceneEditModeID = id
        if pendingSceneEdits.entry(for: id) != nil, let library = libraryScene(id) {
            // Stop tracking first, so reopening takes nothing from the live view.
            editingScene = nil
            loadStaticScene(library)
        } else {
            captureCurrentSceneEdits()
        }
    }

    /// Saves or discards the edited scene's changes and leaves Edit Mode.
    /// A failed save stays in Edit Mode; the error has been reported.
    func endSceneEditMode(saving: Bool) {
        guard let id = sceneEditModeID else { return }
        if saving {
            saveSceneEdits(id)
        } else {
            discardSceneEdits(id)
        }
    }

    // MARK: Leaving an edited scene

    /// Opens a scene picked in the scene library. Leaving a scene that is in
    /// Edit Mode with unsaved changes first asks whether to save them; this
    /// then returns false and the answer opens the scene.
    @discardableResult
    func openLibraryScene(_ preset: FractalPreset) -> Bool {
        if let openID = editingScene?.source.id, openID != preset.id, isInSceneEditMode(openID) {
            captureCurrentSceneEdits()
            if sceneEditsReviewHosts > 0, let edit = pendingSceneEdits.entry(for: openID) {
                sceneLeavePrompt = SceneLeavePrompt(edit: edit, destination: preset)
                return false
            }
            // Nothing was changed, so there is nothing to ask about.
            if pendingSceneEdits.entry(for: openID) == nil { sceneEditModeID = nil }
        }
        loadStaticScene(preset)
        return true
    }

    /// Save or discard the open scene's changes, then open `destination`.
    /// A failed save stays on the scene; the error has been reported.
    func leaveEditedScene(_ id: UUID, saving: Bool, to destination: FractalPreset) {
        sceneLeavePrompt = nil
        if saving {
            guard saveSceneEdits(id) else { return }
        } else {
            // Stop tracking first, so opening the next scene keeps nothing.
            isShowingSceneEditOriginal = false
            if editingScene?.source.id == id { editingScene = nil }
            pendingSceneEdits.discard(id)
            pendingSceneEdits.backupIfNeeded()
            if sceneEditModeID == id { sceneEditModeID = nil }
        }
        loadStaticScene(destination)
        dismissMenuWindowForSceneLoad()
    }

    // MARK: Comparing with the saved state

    /// Whether the live view can switch between a scene's saved state and its
    /// changes. Only for the open scene, with the same formula on both sides,
    /// since switching formulas means recompiling shaders.
    func canCompareSceneEditsLive(_ id: UUID) -> Bool {
        guard editingScene?.source.id == id, !renderSettings.isAnimationPlaying,
              let edit = pendingSceneEdits.entry(for: id),
              edit.edited.sceneState != nil, edit.baseline.sceneState != nil else { return false }
        return edit.edited.embeddedFormula?.shortHash == edit.baseline.embeddedFormula?.shortHash
    }

    /// Shows the open scene with its changes, or as saved, easing between the
    /// two. The camera stays where it is so only the settings differ.
    func showSceneEdits(changed: Bool, for id: UUID) {
        guard isShowingSceneEditOriginal == changed else { return }
        guard canCompareSceneEditsLive(id) else {
            isShowingSceneEditOriginal = false
            return
        }
        // Take the latest changes before the view stops reflecting them.
        if !changed { captureCurrentSceneEdits() }
        guard let edit = pendingSceneEdits.entry(for: id) else {
            isShowingSceneEditOriginal = false
            return
        }
        let target = changed ? edit.edited : edit.baseline
        guard var state = target.sceneState else { return }
        let live = parameterPipeline.settledSceneState(in: renderSettings)
        state.geometry.position = live.geometry.position
        state.geometry.worldRotation = live.geometry.worldRotation
        state.geometry.detailScale = live.geometry.detailScale
        let shown = FractalPreset.fromState(state, name: target.name, id: target.id,
                                            createdAt: target.createdAt,
                                            embeddedFormula: target.embeddedFormula)
        isShowingSceneEditOriginal = !changed
        renderSettings.withSceneTransaction {
            renderSettings.beginSceneTransitionSnapshot()
            // Session scope restores the snapshot's values exactly.
            shown.apply(to: renderSettings, includePerformance: false,
                        resetEnvironment: true, scope: .session)
            parameterPipeline.resetForSceneLoad()
            renderSettings.commitSceneTransition()
        }
        syncGestureProcessor()
        controlStateStore.loadFromSettings()
    }

    /// Puts the changes back in view when a comparison closes.
    func endSceneEditComparison() {
        guard isShowingSceneEditOriginal, let id = editingScene?.source.id else {
            isShowingSceneEditOriginal = false
            return
        }
        showSceneEdits(changed: true, for: id)
    }
}
