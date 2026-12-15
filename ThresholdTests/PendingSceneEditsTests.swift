import Foundation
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
