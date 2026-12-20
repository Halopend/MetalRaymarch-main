import Foundation

/// Edit Mode decides whether unsaved scene changes are offered for saving.
/// Changes are tracked and kept on every platform either way. On the Mac the
/// offer is always on. On iPhone, iPad and Vision Pro, which are mostly for
/// play, it is off until Edit Mode is turned on in Settings.
enum SceneEditMode {
    static let defaultsKey = "SceneEdits.editMode"

    /// Whether this platform has an Edit Mode setting at all.
    #if os(macOS)
    static let isSetting = false
    #else
    static let isSetting = true
    #endif

    /// Whether to show edited scenes and offer to save them.
    static var offersSaving: Bool {
        isSetting ? UserDefaults.standard.bool(forKey: defaultsKey) : true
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

    // MARK: Leaving an edited scene

    /// Opens a scene picked in the scene library. In Edit Mode on iPhone, iPad
    /// and Vision Pro, leaving a scene with unsaved changes first asks whether
    /// to save them; this then returns false and the answer opens the scene.
    @discardableResult
    func openLibraryScene(_ preset: FractalPreset) -> Bool {
        if SceneEditMode.isSetting, SceneEditMode.offersSaving, sceneEditsReviewHosts > 0,
           let openID = editingScene?.source.id, openID != preset.id {
            captureCurrentSceneEdits()
            if let edit = pendingSceneEdits.entry(for: openID) {
                sceneLeavePrompt = SceneLeavePrompt(edit: edit, destination: preset)
                return false
            }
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
