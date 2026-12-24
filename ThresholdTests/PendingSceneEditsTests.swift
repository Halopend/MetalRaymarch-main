import Foundation
import simd
import Testing
@testable import Threshold

@Suite("Pending scene edits: what counts as an edit, what Save keeps, and the temporary backup", .usesSharedStore)
@MainActor
struct PendingSceneEditsTests {

    @Test("Browsing the bundled scenes while the renderer runs does not edit them", arguments: [false, true])
    func cyclingBundledScenes(withAudio: Bool) {
        let settings = RenderSettings()
        let pipeline = ParameterPipeline()
        let evaluator = SceneFrameEvaluator()
        let scenes = PresetManager.bundledPresetsForBenchmark()
        #expect(!scenes.isEmpty)
        var time = 0.0
        for preset in scenes {
            settings.beginSceneTransitionSnapshot()
            preset.apply(to: settings, includePerformance: false, resetEnvironment: true)
            pipeline.resetForSceneLoad()
            settings.commitSceneTransition()
            let baseline = FractalPreset.fromState(pipeline.settledSceneState(in: settings), name: preset.name)
            for _ in 0..<80 {
                time += 0.05
                let audio = withAudio ? AudioFeatureSnapshot(timestamp: time, contributions: [],
                    mixed: AudioFeatures(bass: 0.8, overall: 0.5), provenance: .pcm, isActive: true) : .empty(at: time)
                _ = evaluator.evaluate(.init(timestamp: time), settings: settings, pipeline: pipeline, audio: audio)
            }
            let latest = FractalPreset.fromState(pipeline.settledSceneState(in: settings), name: preset.name)
            #expect(!PendingSceneEdits.differs(latest, from: baseline),
                    "\(preset.name) \(PendingSceneEdits.differingParts(latest, from: baseline))")
        }
    }

    @Test("Live modulation is excluded while manual edits to the same and other controls survive")
    func manualEditsDuringMusic() {
        let settings = RenderSettings()
        let pipeline = ParameterPipeline()
        let mix = ParameterTargetID.Core.colorMix
        let shape = ParameterTargetID.formula(fractalType: .mandelbox, formulaIndex: 0, name: "MinDistance")
        let baseline = pipeline.settledSceneState(in: settings)
        pipeline.dispatchAudio([
            .init(targetID: mix, source: .audio, value: 0.1, frameIndex: 1),
            .init(targetID: shape, source: .audio, value: 0.1, frameIndex: 1)
        ], settings: settings)
        #expect(pipeline.settledSceneState(in: settings) == baseline)
        #expect(settings.colorMix != baseline.color.colorMix)
        #expect(FormulaCatalog.getParam(settings.formulaParams, index: 0) != baseline.geometry.minDistance)

        pipeline.dispatch([.init(targetID: mix, source: .slider, value: 0.7, frameIndex: 2,
                                 smoothing: .init(smoothingTime: 0))], settings: settings)
        settings.scenePrimitives = [ScenePrimitive(kind: .box)]
        let edited = pipeline.settledSceneState(in: settings)
        #expect(edited.color.colorMix == 0.7)
        #expect(edited.geometry.scenePrimitives == settings.scenePrimitives)
        #expect(edited.geometry.minDistance == baseline.geometry.minDistance)
        settings.withPersistenceSuppressed { settings.colorMix = 0.3 }
        #expect(pipeline.settledSceneState(in: settings).color.colorMix == 0.3)
    }

    private func scene(_ name: String = "Kettle", colorMix: Float = 0.5) -> FractalPreset {
        var preset = FractalPreset(name: name)
        var state = SceneState()
        state.color.colorMix = colorMix
        preset.sceneState = state
        return preset
    }

    private func edit(of source: FractalPreset, colorMix: Float, at date: Date = Date()) -> PendingSceneEdit {
        var edited = source
        edited.sceneState?.color.colorMix = colorMix
        return PendingSceneEdit(source: source, baseline: source, edited: edited, updatedAt: date)
    }

    @Test("Saving current tweaks clears an older pending capture and resets the baseline")
    func saveCurrentTweaks() throws {
        let app = AppModel()
        Self.apps.append(app)
        app.pendingSceneEditsBackupTask?.cancel()
        let source = scene()
        app.editingScene = EditingSceneContext(source: source, baseline: source)
        let saved = app.snapshotForSceneEdits(source).carryingMetadata(from: source)
        let otherMix: Float = saved.sceneState?.color.colorMix == 0.25 ? 0.75 : 0.25
        app.pendingSceneEdits.record(edit(of: source, colorMix: otherMix))
        app.sceneWasSaved(saved)

        #expect(app.pendingSceneEdits.entry(for: source.id) == nil)
        let baseline = try #require(app.editingScene?.baseline)
        #expect(!PendingSceneEdits.differs(saved, from: baseline))
        var later = saved
        later.sceneState?.color.colorMix = otherMix
        #expect(PendingSceneEdits.differs(later, from: baseline))
    }

    /// Tearing an AppModel down while its launch work is still running can
    /// crash the test host, so the ones made here live as long as it does.
    private static var apps: [AppModel] = []

    /// An app standing in for Edit Mode on or off, with a scene from its
    /// library as that scene reads in the live view.
    private func appWithLibraryScene(keepsEdits: Bool) async throws -> (AppModel, FractalPreset) {
        let app = AppModel()
        Self.apps.append(app)
        // Nothing here may reach the backup the next app in this suite reads.
        app.pendingSceneEditsBackupTask?.cancel()
        app.keepsSceneEditsOverride = keepsEdits
        for _ in 0..<200 where app.presetManager.sceneCatalogPresets.isEmpty {
            try await Task.sleep(for: .milliseconds(50))
        }
        let library = try #require(app.presetManager.sceneCatalogPresets.first)
        return (app, app.snapshotForSceneEdits(library))
    }

    /// The same, showing the scene with one colour setting changed.
    private func appShowingTweaked(keepsEdits: Bool) async throws -> (AppModel, FractalPreset) {
        let (app, source) = try await appWithLibraryScene(keepsEdits: keepsEdits)
        app.restoreActiveResetPreset(source)
        app.editingScene = EditingSceneContext(source: source, baseline: source)
        app.renderSettings.withPersistenceSuppressed {
            app.renderSettings.colorMix = source.sceneState?.color.colorMix == 0.25 ? 0.75 : 0.25
        }
        return (app, source)
    }

    @Test("Outside Edit Mode a changed scene keeps nothing and opens as saved")
    func tweaksAreTemporaryOutsideEditMode() async throws {
        let (app, source) = try await appShowingTweaked(keepsEdits: false)
        let current = try #require(app.captureCurrentSceneEdits())
        #expect(PendingSceneEdits.differs(current, from: source))
        #expect(app.pendingSceneEdits.isEmpty)

        // Picking the scene again, or another one, loads the library copy.
        let reopened = app.prepareSceneOpen(source, options: [])
        #expect(!PendingSceneEdits.differs(reopened, from: source, includingView: true))
        #expect(app.pendingSceneRestore == nil)
        #expect(app.pendingSceneEdits.isEmpty)
    }

    @Test("In Edit Mode a changed scene is kept and reopens as it was left")
    func tweaksAreKeptInEditMode() async throws {
        let (app, source) = try await appShowingTweaked(keepsEdits: true)
        let current = try #require(app.captureCurrentSceneEdits())
        #expect(app.pendingSceneEdits.entry(for: source.id) != nil)

        let reopened = app.prepareSceneOpen(source, options: [])
        #expect(!PendingSceneEdits.differs(reopened, from: current))
        #expect(app.pendingSceneRestore?.source.id == source.id)
    }

    @Test("Outside Edit Mode, edits kept earlier are neither shown nor dropped")
    func earlierEditsSurviveOutsideEditMode() async throws {
        let (app, source) = try await appWithLibraryScene(keepsEdits: false)
        let otherMix: Float = source.sceneState?.color.colorMix == 0.25 ? 0.75 : 0.25
        let kept = edit(of: source, colorMix: otherMix)
        app.pendingSceneEdits.record(kept)

        // The scene opens as saved, and tracks from there.
        let opened = app.prepareSceneOpen(source, options: [])
        #expect(!PendingSceneEdits.differs(opened, from: source, includingView: true))
        app.restoreActiveResetPreset(source)
        app.finishSceneOpen(source, options: [])
        #expect(app.editingScene?.setAsideKeptEdits == true)
        app.captureCurrentSceneEdits()
        app.leaveCurrentScene()
        #expect(try !PendingSceneEdits.differs(#require(app.pendingSceneEdits.entry(for: source.id)).edited,
                                               from: kept.edited, includingView: true))

        // Turning Edit Mode on with the scene unchanged still keeps them.
        app.editingScene = EditingSceneContext(source: source, baseline: source, setAsideKeptEdits: true)
        app.keepsSceneEditsOverride = true
        app.captureCurrentSceneEdits()
        #expect(try !PendingSceneEdits.differs(#require(app.pendingSceneEdits.entry(for: source.id)).edited,
                                               from: kept.edited, includingView: true))
        let reopened = app.prepareSceneOpen(source, options: [])
        #expect(!PendingSceneEdits.differs(reopened, from: kept.edited))
    }

    @Test("Relaunching outside Edit Mode puts a changed scene back; in Edit Mode it stays as left")
    func relaunchRevertsOutsideEditMode() async throws {
        // The last session's state is in view and the reset target is the scene as saved.
        let (app, source) = try await appShowingTweaked(keepsEdits: false)
        app.editingScene = nil
        #expect(PendingSceneEdits.differs(app.snapshotForSceneEdits(source), from: source))
        app.resumeSceneTrackingAtLaunch()
        #expect(!PendingSceneEdits.differs(app.snapshotForSceneEdits(source), from: source))
        #expect(app.editingScene?.source.id == source.id)
        #expect(app.pendingSceneEdits.isEmpty)

        let (editing, edited) = try await appShowingTweaked(keepsEdits: true)
        editing.editingScene = nil
        editing.resumeSceneTrackingAtLaunch()
        #expect(PendingSceneEdits.differs(editing.snapshotForSceneEdits(edited), from: edited))
    }

    @Test("Relaunching outside Edit Mode keeps where the camera was left in an unchanged scene")
    func relaunchKeepsCameraOutsideEditMode() async throws {
        let (app, source) = try await appWithLibraryScene(keepsEdits: false)
        app.restoreActiveResetPreset(source)
        let moved = SIMD3<Float>(0.4, -0.2, -3)
        app.renderSettings.withPersistenceSuppressed {
            app.renderSettings.position = moved
            app.renderSettings.targetPosition = moved
        }
        let before = app.snapshotForSceneEdits(source)
        #expect(PendingSceneEdits.differs(before, from: source, includingView: true))
        app.resumeSceneTrackingAtLaunch()
        #expect(!PendingSceneEdits.differs(app.snapshotForSceneEdits(source), from: before, includingView: true))
    }

    // MARK: Edit Mode beside background keeping

    /// The same app with the real rule in force: a device that keeps changes
    /// in the background (the Mac) or one that does not, and no scene in Edit Mode.
    private func appShowingTweaked(background: Bool) async throws -> (AppModel, FractalPreset) {
        let (app, source) = try await appShowingTweaked(keepsEdits: false)
        app.keepsSceneEditsOverride = nil
        app.keepsSceneEditsInBackground = background
        app.sceneEditModeID = nil
        return (app, source)
    }

    @Test("Background keeping tracks every scene; without it only the scene in Edit Mode is kept")
    func backgroundKeepingAndEditMode() async throws {
        let (mac, source) = try await appShowingTweaked(background: true)
        #expect(mac.keepsSceneEdits(for: source.id))
        #expect(!mac.isInSceneEditMode(source.id))
        #expect(!mac.marksSceneAsEdited(source.id))
        mac.captureCurrentSceneEdits()
        // Tracked and marked without any mode, and the Edit button is still on offer.
        #expect(mac.pendingSceneEdits.entry(for: source.id) != nil)
        #expect(mac.marksSceneAsEdited(source.id))
        #expect(mac.canBeginSceneEditMode(source.id))

        let (phone, played) = try await appShowingTweaked(background: false)
        #expect(!phone.keepsSceneEdits(for: played.id))
        phone.captureCurrentSceneEdits()
        #expect(phone.pendingSceneEdits.isEmpty)
        #expect(!phone.marksSceneAsEdited(played.id))
        // Edits set aside from an earlier session are not marked outside Edit Mode.
        phone.pendingSceneEdits.record(edit(of: played, colorMix: 0.9))
        #expect(!phone.marksSceneAsEdited(played.id))
        phone.sceneEditModeID = played.id
        #expect(phone.keepsSceneEdits(for: played.id))
        #expect(phone.marksSceneAsEdited(played.id))
    }

    @Test("Edit Mode on a scene already tracked in the background carries on from what is in view")
    func editModeBeginsOverBackgroundEdits() async throws {
        let (app, source) = try await appShowingTweaked(background: true)
        let tracked = try #require(app.captureCurrentSceneEdits())
        app.beginSceneEditMode(source.id)

        #expect(app.isInSceneEditMode(source.id))
        // Still the same open scene, not reloaded, with the same changes.
        #expect(app.editingScene?.source.id == source.id)
        #expect(app.pendingSceneRestore == nil)
        let kept = try #require(app.pendingSceneEdits.entry(for: source.id))
        #expect(!PendingSceneEdits.differs(kept.edited, from: tracked, includingView: true))
        // One scene at a time: no other scene can be put in Edit Mode meanwhile.
        let other = try #require(app.presetManager.sceneCatalogPresets.first { $0.id != source.id })
        #expect(!app.canBeginSceneEditMode(other.id))
    }

    @Test("Edit Mode on an unchanged scene keeps nothing until something changes")
    func editModeBeginsUnchanged() async throws {
        let (app, source) = try await appWithLibraryScene(keepsEdits: false)
        app.keepsSceneEditsOverride = nil
        app.keepsSceneEditsInBackground = true
        app.sceneEditModeID = nil
        app.restoreActiveResetPreset(source)
        app.editingScene = EditingSceneContext(source: source, baseline: source)
        app.beginSceneEditMode(source.id)
        #expect(app.isInSceneEditMode(source.id))
        #expect(app.marksSceneAsEdited(source.id))
        #expect(app.pendingSceneEdits.isEmpty)
        // Saving with nothing changed just ends the edit.
        app.endSceneEditMode(saving: true)
        #expect(app.sceneEditModeID == nil)
    }

    @Test("With background keeping, opening another scene ends Edit Mode and keeps the changes")
    func leavingEditModeKeepsEditsSilently() async throws {
        let (app, source) = try await appShowingTweaked(background: true)
        app.sceneEditsReviewHosts = 1
        let other = try #require(app.presetManager.sceneCatalogPresets.first { $0.id != source.id })
        app.beginSceneEditMode(source.id)
        #expect(app.isInSceneEditMode(source.id))

        // A preview of a file leaves Edit Mode alone.
        _ = app.prepareSceneOpen(other, options: [.externalPreview])
        #expect(app.isInSceneEditMode(source.id))

        app.editingScene = EditingSceneContext(source: source, baseline: source)
        _ = app.prepareSceneOpen(other, options: [])
        #expect(app.sceneLeavePrompt == nil)
        #expect(app.sceneEditModeID == nil)
        #expect(app.pendingSceneEdits.entry(for: source.id) != nil)
        #expect(app.marksSceneAsEdited(source.id))
    }

    @Test("Without background keeping, a scene in Edit Mode asks before another is opened")
    func leavingAsksInEditMode() async throws {
        let (app, source) = try await appShowingTweaked(background: false)
        app.sceneEditsReviewHosts = 1
        let other = try #require(app.presetManager.sceneCatalogPresets.first { $0.id != source.id })
        app.beginSceneEditMode(source.id)
        #expect(!app.openLibraryScene(other))
        #expect(app.sceneLeavePrompt?.id == source.id)
        #expect(app.sceneLeavePrompt?.destination.id == other.id)
        #expect(app.editingScene?.source.id == source.id)
        #expect(app.isInSceneEditMode(source.id))
        app.sceneLeavePrompt = nil
    }

    private func temporaryBackupURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("PendingSceneEditsTests-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("backup.json")
    }

    @Test("A changed scene value is an edit")
    func changedValueDiffers() {
        let base = scene()
        var changed = base
        changed.sceneState?.color.colorMix = 0.9
        #expect(PendingSceneEdits.differs(changed, from: base))
        #expect(!PendingSceneEdits.differs(base, from: base))
    }

    @Test("A scene still easing in after a switch is not edited")
    func easingAfterASwitchIsNotAnEdit() {
        let settings = RenderSettings()
        let turned = simd_quatf(angle: 1, axis: SIMD3<Float>(0, 1, 0))
        settings.withPersistenceSuppressed {
            settings.sceneTransitionStyle = .linear
            settings.sceneTransitionDuration = 2
            // The outgoing scene is turned; the incoming one is not.
            settings.worldRotation = turned
            settings.targetWorldRotation = turned
            settings.beginSceneTransitionSnapshot()
            SceneState().apply(to: settings, includePerformance: false, scope: .scene)
            settings.commitSceneTransition()
        }
        // The load has only started: the view still shows the old rotation.
        #expect(settings.worldRotation.vector == turned.vector)
        let baseline = FractalPreset.fromSettings(settings, name: "Incoming", settled: true)
        #expect(baseline.sceneState?.geometry.worldRotation.vector == SceneState().geometry.worldRotation.vector)

        for _ in 0..<10 { settings.interpolateToTargets(deltaTime: 0.05) }
        let midEase = FractalPreset.fromSettings(settings, name: "Incoming", settled: true)
        #expect(!PendingSceneEdits.differs(midEase, from: baseline))

        for _ in 0..<60 { settings.interpolateToTargets(deltaTime: 0.05) }
        let arrived = FractalPreset.fromSettings(settings, name: "Incoming", settled: true)
        #expect(!PendingSceneEdits.differs(arrived, from: baseline))
        #expect(PendingSceneEdits.differingParts(arrived, from: baseline).isEmpty)

        settings.scenePrimitives = [ScenePrimitive(kind: .box)]
        let changed = FractalPreset.fromSettings(settings, name: "Incoming", settled: true)
        #expect(PendingSceneEdits.differs(changed, from: baseline))
        #expect(PendingSceneEdits.differingParts(changed, from: baseline) == ["geometry"])
    }

    @Test("Panning, orbiting and zooming do not request a save, but moving an object does")
    func cameraNavigation() {
        let settings = RenderSettings()
        settings.scenePrimitives = [ScenePrimitive(kind: .sphere)]
        func capture() -> FractalPreset {
            FractalPreset.fromSettings(settings, name: "View", settled: true)
        }
        let baseline = capture()
        settings.targetPosition = SIMD3<Float>(1, 2, 3)
        #expect(!PendingSceneEdits.differs(capture(), from: baseline))
        settings.targetDetailScale = 3
        #expect(!PendingSceneEdits.differs(capture(), from: baseline))
        settings.targetWorldRotation = simd_quatf(angle: 1, axis: SIMD3<Float>(0, 1, 0))
        let moved = capture()
        #expect(!PendingSceneEdits.differs(moved, from: baseline))
        #expect(PendingSceneEdits.differingParts(moved, from: baseline).isEmpty)
        #expect(PendingSceneEdits.differs(moved, from: baseline, includingView: true))
        #expect(moved.sceneState?.geometry.position == SIMD3<Float>(1, 2, 3))
        #expect(moved.sceneState?.geometry.detailScale == 3)

        var edited = moved
        edited.sceneState?.geometry.scenePrimitives[0].position.x = 1
        #expect(PendingSceneEdits.differs(edited, from: baseline))
        #expect(PendingSceneEdits.differingParts(edited, from: baseline) == ["geometry"])
        var scaled = moved
        scaled.sceneState?.geometry.fractalScale = 4
        #expect(PendingSceneEdits.differs(scaled, from: baseline))
    }

    @Test("Restoring a backup skips old camera-only entries and keeps the latest framing of real edits")
    func cameraBackup() throws {
        let url = temporaryBackupURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let store = PendingSceneEdits(backupURL: url)
        let old = scene("Navigation only")
        var viewOnly = edit(of: old, colorMix: 0.5)
        viewOnly.edited.sceneState?.geometry.detailScale = 2
        store.record(viewOnly)

        let source = scene()
        var changed = edit(of: source, colorMix: 0.7)
        store.record(changed)
        changed.edited.sceneState?.geometry.position.x = 5
        changed.edited.sceneState?.geometry.detailScale = 4
        store.record(changed)
        store.backupIfNeeded()

        let restored = PendingSceneEdits(backupURL: url)
        #expect(restored.restoreBackup() == 1)
        #expect(restored.entry(for: old.id) == nil)
        let latest = try #require(restored.entry(for: source.id)?.edited.sceneState)
        #expect(latest.color.colorMix == 0.7)
        #expect(latest.geometry.position.x == 5)
        #expect(latest.geometry.detailScale == 4)
    }

    @Test("Automatic zoom and palette cycling leave edits at the user's last settings")
    func automaticMotionKeepsAuthoredValues() {
        let settings = RenderSettings()
        settings.withPersistenceSuppressed {
            settings.infiniteZoomEnabled = true
            settings.colorSchemeAutoTransition = true
            settings.colorSchemeAutoInterval = 5
            let baseline = SceneState(capturing: settings, settled: true)
            settings.interpolateToTargets(deltaTime: 0.05)
            settings.updateColorSchemeTransition(deltaTime: 6)
            #expect(settings.targetDetailScale != baseline.geometry.detailScale)
            #expect(settings.gradientPreset != baseline.color.gradientState.gradientPreset)
            #expect(SceneState(capturing: settings, settled: true) == baseline)

            settings.targetDetailScale = 2
            settings.gradientRepeat = 3
            settings.transitionToColorScheme(.fire)
            settings.interpolateToTargets(deltaTime: 0.05)
            settings.updateColorSchemeTransition(deltaTime: 6)
            let edited = SceneState(capturing: settings, settled: true)
            #expect(edited.geometry.detailScale == 2)
            #expect(edited.color.colorScheme == .fire)
            #expect(edited.color.gradientState.gradient.repeatCount == 3)
        }
    }

    @Test("Preview lists each changed setting with its saved and edited values, and leaves out the camera")
    func previewListsChangedSettings() {
        let baseline = scene(colorMix: 0.5)
        var edited = baseline
        edited.sceneState?.color.colorMix = 0.75
        edited.sceneState?.geometry.fractalScale = 4
        edited.sceneState?.geometry.position = SIMD3<Float>(9, 9, 9)
        let changes = PendingSceneEdits.changedSettings(edited, from: baseline)
        #expect(changes.count == 2, "\(changes)")
        let mix = changes.first { $0.name == String(localized: "Color Mix") }
        #expect(mix?.section == String(localized: "Color"), "\(changes)")
        #expect(mix?.original == "0.5")
        #expect(mix?.changed == "0.75")
        #expect(changes.first?.section == String(localized: "Shape"))
        #expect(changes.first?.changed == "4")
        #expect(PendingSceneEdits.changedSettings(baseline, from: baseline).isEmpty)
    }

    @Test("Device quality and presentation are not scene edits")
    func deviceSettingsIgnored() {
        let base = scene()
        var device = base
        device.sceneState?.quality.resolutionScale = 0.5
        device.sceneState?.quality.tileSize = 8
        device.sceneState?.quality.coneMarchStrength = 0.3
        device.sceneState?.presentation.immersionStyle = "full"
        #expect(!PendingSceneEdits.differs(device, from: base))
    }

    @Test("Without snapshots to compare, edits are kept rather than dropped")
    func missingSnapshotKeepsEdits() {
        let base = scene()
        var bare = base
        bare.sceneState = nil
        #expect(PendingSceneEdits.differs(bare, from: base))
    }

    @Test("Saving edits keeps the library's name, tags, folder and rating")
    func carryingMetadata() {
        var library = scene("Kettle")
        library.tags = ["warm"]
        library.categoryPath = ["Caverns"]
        library.rating = 4
        library.jumpingOff = true
        var edited = FractalPreset.init(id: library.id, name: "snapshot")
        edited.sceneState = scene(colorMix: 0.9).sceneState
        let saved = edited.carryingMetadata(from: library)
        #expect(saved.id == library.id)
        #expect(saved.name == "Kettle")
        #expect(saved.tags == ["warm"])
        #expect(saved.categoryPath == ["Caverns"])
        #expect(saved.rating == 4)
        #expect(saved.jumpingOff == true)
        #expect(saved.sceneState?.color.colorMix == 0.9)
    }

    @Test("Entries are recorded, listed by name and discarded")
    func recordAndDiscard() {
        let store = PendingSceneEdits(backupURL: nil)
        let b = scene("Beta"), a = scene("Alpha")
        store.record(edit(of: b, colorMix: 0.9))
        store.record(edit(of: a, colorMix: 0.1))
        #expect(store.count == 2)
        #expect(store.sorted.map(\.source.name) == ["Alpha", "Beta"])
        store.discard(a.id)
        #expect(store.entry(for: a.id) == nil)
        store.discardAll()
        #expect(store.isEmpty)
    }

    @Test("The backup brings edits back after a crash, then goes once nothing is pending")
    func backupRoundTrip() throws {
        let url = temporaryBackupURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let source = scene()
        let first = PendingSceneEdits(backupURL: url)
        first.record(edit(of: source, colorMix: 0.9))
        first.backupIfNeeded()
        #expect(FileManager.default.fileExists(atPath: url.path))

        let relaunched = PendingSceneEdits(backupURL: url)
        #expect(relaunched.restoreBackup() == 1)
        #expect(relaunched.entry(for: source.id)?.edited.sceneState?.color.colorMix == 0.9)
        #expect(relaunched.recoveredSceneIDs.contains(source.id))

        relaunched.discardAll()
        relaunched.backupIfNeeded()
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    #if os(macOS)
    @Test("All scenes start checked and each checkbox controls one scene, even with duplicate names")
    func quitChecklist() throws {
        let edits = (0..<9).map { _ in edit(of: scene("Kettle"), colorMix: 0.2) }
        let prompt = SceneQuitPrompt(edits: edits, openID: edits[0].id, selectAll: true)
        let alert = prompt.makeAlert(canReview: false)
        let save = try #require(alert.buttons.first)
        let accessory = try #require(alert.accessoryView)
        #expect(accessory.frame.width > 0 && accessory.frame.height > 0)
        #expect(prompt.selectedIDs == Set(edits.map(\.id)))
        prompt.select(edits[0].id, false)
        #expect(!prompt.selectedIDs.contains(edits[0].id))
        #expect(prompt.selectedIDs.contains(edits[1].id))
        #expect(save.isEnabled)
        prompt.selectAll(false)
        #expect(!save.isEnabled)
        prompt.select(edits[8].id, true)
        #expect(prompt.selectedIDs == [edits[8].id])
        #expect(save.isEnabled)
        prompt.selectAll(true)
        #expect(prompt.selectedIDs.count == 9)

        let remaining = SceneQuitPrompt(edits: [edits[0]], openID: nil, selectAll: false)
        #expect(remaining.makeAlert(canReview: true).accessoryView == nil)
        #expect(remaining.selectedIDs == [edits[0].id])
    }

    @Test("Saving one scene at a time leaves unchecked changes pending until explicitly discarded")
    func quitInBatches() {
        let store = PendingSceneEdits(backupURL: nil)
        let a = scene("Alpha"), b = scene("Beta"), c = scene("Gamma")
        for source in [a, b, c] { store.record(edit(of: source, colorMix: 0.2)) }
        var saved: [UUID] = []
        let result = store.resolveQuit(openID: b.id, choose: { shown in
            let ids = shown.map(\.id)
            switch saved.count {
            case 0:
                #expect(ids == [a.id, b.id, c.id])
                return .save([c.id])
            case 1:
                #expect(ids == [a.id, b.id])
                return .save([a.id])
            default:
                #expect(ids == [b.id])
                return .discardAll
            }
        }, save: { id in
            saved.append(id)
            store.discard(id)
            return true
        })
        guard case .quit(let baseline) = result else { Issue.record("Quit was cancelled"); return }
        #expect(saved == [c.id, a.id])
        #expect(store.isEmpty)
        #expect(baseline?.id == b.id)
        #expect(baseline?.sceneState?.color.colorMix == 0.5)
    }

    @Test("Failed and unchecked edits survive a partial save and relaunch")
    func failedQuitSave() {
        let url = temporaryBackupURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let store = PendingSceneEdits(backupURL: url)
        let a = scene("Alpha"), b = scene("Beta"), c = scene("Gamma")
        for source in [a, b, c] { store.record(edit(of: source, colorMix: 0.3)) }
        store.backupIfNeeded()
        let result = store.resolveQuit(openID: nil, choose: { _ in .save([a.id, b.id]) }, save: { id in
            guard id != a.id else { return false }
            store.discard(id)
            return true
        })
        guard case .cancel = result else { Issue.record("A failed save must stop quitting"); return }
        let restored = PendingSceneEdits(backupURL: url)
        #expect(restored.restoreBackup() == 2)
        #expect(restored.sceneIDs == [a.id, c.id])
    }

    @Test("Discard covers only edits visible in the prompt")
    func discardAfterNewEdit() {
        let store = PendingSceneEdits(backupURL: nil)
        let a = scene("Alpha"), b = scene("Beta")
        store.record(edit(of: a, colorMix: 0.2))
        let result = store.resolveQuit(openID: nil, choose: { shown in
            if shown.count == 1 {
                store.record(edit(of: b, colorMix: 0.4))
                return .discardAll
            }
            return .cancel
        }, save: { _ in false })
        guard case .cancel = result else { Issue.record("New changes need review"); return }
        #expect(store.sceneIDs == [a.id, b.id])
    }
    #endif

    @Test("A backup older than its lifetime is ignored and deleted")
    func staleBackupDropped() {
        let url = temporaryBackupURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let store = PendingSceneEdits(backupURL: url)
        store.record(edit(of: scene(), colorMix: 0.9))
        let written = Date(timeIntervalSince1970: 1_000_000)
        store.backupIfNeeded(now: written)

        let later = written.addingTimeInterval(PendingSceneEdits.backupLifetime + 60)
        let relaunched = PendingSceneEdits(backupURL: url)
        #expect(relaunched.restoreBackup(now: later) == 0)
        #expect(relaunched.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }
}
