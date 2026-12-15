import Foundation
import simd
import Testing
@testable import Threshold

@Suite("Pending scene edits: what counts as an edit, what Save keeps, and the temporary backup")
@MainActor
struct PendingSceneEditsTests {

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

        // A real edit moves the target and still counts.
        settings.withPersistenceSuppressed { settings.targetPosition = SIMD3<Float>(1, 2, 3) }
        let moved = FractalPreset.fromSettings(settings, name: "Incoming", settled: true)
        #expect(PendingSceneEdits.differs(moved, from: baseline))
        #expect(PendingSceneEdits.differingParts(moved, from: baseline) == ["geometry"])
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
