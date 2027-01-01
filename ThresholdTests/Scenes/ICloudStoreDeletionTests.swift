//
//  ICloudStoreDeletionTests.swift
//  ThresholdTests
//
//  Regression guard for the cross-device iCloud data-loss bug fixed in
//  "fix(icloud): stop routine edits from deleting other devices' scenes".
//
//  Under folder-as-truth the store folder (which may be the shared iCloud
//  Drive folder) is the source of truth. saveScenes()/replaceAll() used to
//  infer deletions by diffing that folder against the IN-MEMORY list — but
//  scanUserScenes()/scanStorePresets() skip not-yet-downloaded iCloud files,
//  so a scene another device just added (a dataless placeholder at reload,
//  materialized moments later) was absent from memory and got deleted on the
//  next routine edit, propagating the delete to every device.
//
//  These tests plant a store file the manager doesn't know about (standing in
//  for another device's item) and assert a routine edit / replace never
//  deletes it. They run against a temp root via StorageLocation.testRootOverride
//  so nothing touches the real app sandbox.
//

import Testing
import Foundation
@testable import Threshold

@MainActor
@Suite(.serialized, .usesSharedStore)
struct ICloudStoreDeletionTests {

    @Test("Preset scans and deletion accept mixed-case canonical and legacy extensions")
    func mixedCasePresetFiles() async throws {
        let root = makeStoreRoot()
        defer { teardown(root) }
        try markPresetStoreAsSeeded(root)
        let manager = PresetManager()

        for ext in ["THRESH", "ThreshScene", "THRESHMP"] {
            let preset = FractalPreset(name: "Mixed-case \(ext)")
            let url = StorageLocation.scenesDir(root).appendingPathComponent("\(preset.id).\(ext)")
            try SceneFileCodec.encode(preset, encoder: isoEncoder).write(to: url)
            await manager.loadPresetsNow()
            #expect(manager.presets.contains { $0.id == preset.id })

            manager.deletePreset(preset)
            let deadline = ContinuousClock.now.advanced(by: .seconds(2))
            while FileManager.default.fileExists(atPath: url.path), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(5))
            }
            #expect(!FileManager.default.fileExists(atPath: url.path))
        }
    }

    @Test("Animation scans and deletion accept mixed-case canonical and legacy extensions")
    func mixedCaseAnimationFiles() async throws {
        let root = makeStoreRoot()
        defer { teardown(root) }
        let manager = AnimationManager()

        for ext in ["THRESHANIM", "ThreshAnimV"] {
            let scene = AnimationScene(name: "Mixed-case \(ext)")
            let url = StorageLocation.animationsDir(root).appendingPathComponent("\(scene.id).\(ext)")
            try SceneFileCodec.encode(scene, encoder: isoEncoder).write(to: url)
            await manager.reloadUserScenesFromStoreNow()
            #expect(manager.userScenes.contains { $0.id == scene.id })

            manager.deleteScene(scene)
            #expect(!FileManager.default.fileExists(atPath: url.path))
        }
    }

    @Test("Unknown File Provider status is hydrated without blocking on large placeholders")
    func unknownFileProviderStatusPolicy() {
        #expect(StorePlaceholderReadPolicy.requiresHydration(
            isUbiquitous: true,
            downloadStatus: nil
        ))
        #expect(!StorePlaceholderReadPolicy.requiresHydration(
            isUbiquitous: true,
            downloadStatus: .downloaded
        ))
        #expect(!StorePlaceholderReadPolicy.requiresHydration(
            isUbiquitous: true,
            downloadStatus: .current
        ))

        #expect(StorePlaceholderReadPolicy.canProbeUnknownStatus(
            downloadStatus: nil,
            fileSize: 32_000,
            allocatedSize: 0,
            maximumSize: 1_000_000
        ))
        #expect(!StorePlaceholderReadPolicy.canProbeUnknownStatus(
            downloadStatus: nil,
            fileSize: 32_000_000,
            allocatedSize: 0,
            maximumSize: 1_000_000
        ))
        #expect(StorePlaceholderReadPolicy.canProbeUnknownStatus(
            downloadStatus: nil,
            fileSize: 32_000_000,
            allocatedSize: 4_096,
            maximumSize: 1_000_000
        ))
        #expect(!StorePlaceholderReadPolicy.canProbeUnknownStatus(
            downloadStatus: .notDownloaded,
            fileSize: 32_000,
            allocatedSize: 0,
            maximumSize: 1_000_000
        ))
    }

    // MARK: - Harness

    /// Make a unique temp store root and point StorageLocation at it. The caller
    /// must `defer teardown(root)`.
    private func makeStoreRoot() -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ThresholdStoreTest-\(UUID().uuidString)", isDirectory: true)
        StorageLocation.shared.ensureLayout(at: root)
        StorageLocation.shared.testRootOverride = root
        return root
    }

    private func teardown(_ root: URL) {
        StorageLocation.shared.testRootOverride = nil
        try? FileManager.default.removeItem(at: root)
    }

    /// Mark a harness store as having received every built-in catalog update so
    /// tests that are unrelated to catalog seeding stay small and deterministic.
    private func markPresetStoreAsSeeded(_ root: URL) throws {
        let seenIDs = PresetManager.bundledPresetsForBenchmark().map(\.id)
        try isoEncoder.encode(seenIDs).write(
            to: root.appendingPathComponent(PresetManager.bundledCatalogMarkerFileName)
        )
    }

    private var isoEncoder: JSONEncoder {
        let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; return e
    }
    private var isoDecoder: JSONDecoder {
        let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d
    }

    /// Write a scene file directly into the store's Animations/ folder, standing
    /// in for a file another device synced in that this manager never loaded.
    private func plantScene(_ scene: AnimationScene, in root: URL) throws {
        let dir = StorageLocation.animationsDir(root)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("Planted_\(scene.id.uuidString.prefix(8)).threshanim")
        try isoEncoder.encode(scene).write(to: url)
    }

    /// True if some file under Animations/ decodes to a scene with `id`.
    private func sceneFileExists(id: UUID, in root: URL) -> Bool {
        let dir = StorageLocation.animationsDir(root)
        guard let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return false }
        let exts = ThresholdExportFormat.extensions(in: .animation)
        for url in files where exts.contains(url.pathExtension) {
            if let data = try? Data(contentsOf: url),
               let s = try? SceneFileCodec.decode(AnimationScene.self, from: data, decoder: isoDecoder),
               s.id == id {
                return true
            }
        }
        return false
    }

    private func plantPreset(_ preset: FractalPreset, in root: URL) throws {
        let dir = StorageLocation.scenesDir(root)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("Planted_\(preset.id.uuidString.prefix(8)).threshscene")
        try isoEncoder.encode(preset).write(to: url)
    }

    private func presetFileExists(id: UUID, in root: URL) -> Bool {
        storedPreset(id: id, in: root) != nil
    }

    private func storedPreset(id: UUID, in root: URL) -> FractalPreset? {
        let exts = ThresholdExportFormat.extensions(in: .preset)
        for dir in [StorageLocation.scenesDir(root), StorageLocation.musicPresetsDir(root)] {
            guard let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { continue }
            for url in files where exts.contains(url.pathExtension) {
                if let data = try? Data(contentsOf: url),
                   let p = try? SceneFileCodec.decode(FractalPreset.self, from: data, decoder: isoDecoder),
                   p.id == id {
                    return p
                }
            }
        }
        return nil
    }

    // MARK: - Scenes

    @Test("A routine scene edit does NOT delete an unknown store file (the bug)")
    func routineEditKeepsUnknownStoreFile() throws {
        let root = makeStoreRoot()
        defer { teardown(root) }

        let mgr = AnimationManager()
        let a = mgr.createScene(name: "A")            // this device's scene → written
        #expect(sceneFileExists(id: a.id, in: root))

        // Another device's scene lands in the shared folder; this manager never
        // loaded it (it isn't in userScenes).
        let foreign = AnimationScene(name: "FromOtherDevice")
        try plantScene(foreign, in: root)
        #expect(!mgr.userScenes.contains { $0.id == foreign.id })

        // A routine edit persists via saveScenes(). Pre-fix this pruned every
        // store file whose id wasn't in userScenes — deleting `foreign`.
        var edited = a
        edited.name = "A renamed"
        mgr.updateScene(edited)

        #expect(sceneFileExists(id: foreign.id, in: root),
                "routine edit must NOT delete another device's scene file")
        #expect(sceneFileExists(id: a.id, in: root))
    }

    @Test("replaceUserScenes removes only ids the app is dropping, not unknown files")
    func replaceUserScenesAttributedDeletion() throws {
        let root = makeStoreRoot()
        defer { teardown(root) }

        let mgr = AnimationManager()
        let a = mgr.createScene(name: "A")
        let c = mgr.createScene(name: "C")
        let foreign = AnimationScene(name: "FromOtherDevice")
        try plantScene(foreign, in: root)

        // Drop C (a known scene). A stays; C's file goes; the unknown planted
        // file is untouched because it was never in the in-memory set.
        mgr.replaceUserScenes(with: [a])

        #expect(sceneFileExists(id: a.id, in: root))
        #expect(!sceneFileExists(id: c.id, in: root), "an explicitly dropped scene's file is removed")
        #expect(sceneFileExists(id: foreign.id, in: root), "an unknown store file is never removed by a replace")
    }

    @Test("Deleting a scene removes its own file")
    func deleteSceneRemovesItsFile() throws {
        let root = makeStoreRoot()
        defer { teardown(root) }

        let mgr = AnimationManager()
        let a = mgr.createScene(name: "A")
        #expect(sceneFileExists(id: a.id, in: root))

        mgr.deleteScene(a)
        #expect(!sceneFileExists(id: a.id, in: root))
    }

    @Test("Animation startup yields while the bundle is loading and clears its status")
    func animationStartupIsAsynchronous() async throws {
        let root = makeStoreRoot()
        defer { teardown(root) }
        let gate = LibraryTestGate<BundledAnimationCollection>()
        let manager = AnimationManager(loadBundledScenes: { await gate.wait() })
        #expect(manager.loadingStatus != nil)
        await gate.waitUntilRequested()
        // This main-actor work runs while loading is suspended, just like UI input.
        let authored = manager.createScene(name: "Created during loading")
        #expect(manager.userScenes.contains { $0.id == authored.id })
        await gate.release(BundledAnimationCollection(scenes: []))
        await manager.waitForLibraryLoad()
        await manager.reloadUserScenesFromStoreNow()
        #expect(manager.loadingStatus == nil)
        #expect(manager.userScenes.contains { $0.id == authored.id })
    }

    // MARK: - Presets

    @Test("A successful preset save reports durable storage")
    func presetSaveReportsSuccess() throws {
        let root = makeStoreRoot()
        try markPresetStoreAsSeeded(root)
        defer { teardown(root) }

        let manager = PresetManager()
        let result = manager.savePreset(name: "Durable", settings: RenderSettings())

        #expect(result == .saved)
        let saved = try #require(manager.presets.first { $0.name == "Durable" })
        #expect(presetFileExists(id: saved.id, in: root))
    }

    @Test("A failed preset write is reported and does not leave a saved-looking ghost")
    func presetSaveFailureIsVisible() throws {
        let blocker = FileManager.default.temporaryDirectory
            .appendingPathComponent("ThresholdStoreBlocker-\(UUID().uuidString)")
        try Data("not a directory".utf8).write(to: blocker)
        StorageLocation.shared.testRootOverride = blocker
        defer {
            StorageLocation.shared.testRootOverride = nil
            try? FileManager.default.removeItem(at: blocker)
        }

        let manager = PresetManager()
        let result = manager.savePreset(name: "Cannot Persist", settings: RenderSettings())

        guard case .failed(let detail) = result else {
            Issue.record("Expected a failed save, got \(result)")
            return
        }
        #expect(!detail.isEmpty)
        #expect(!manager.presets.contains { $0.name == "Cannot Persist" })
    }

    @Test("PresetManager.replaceAllIncrementally drops only known ids, never an unknown store file")
    func presetReplaceAllAttributedDeletion() async throws {
        let root = makeStoreRoot()
        // Mark the store already-seeded so init doesn't write bundled defaults —
        // keeps the store deterministic for id-specific assertions.
        try markPresetStoreAsSeeded(root)
        defer { teardown(root) }

        let mgr = PresetManager()
        let keep = FractalPreset(name: "Keep")
        let drop = FractalPreset(name: "Drop")
        #expect(mgr.importPreset(keep) == .saved)
        #expect(mgr.importPreset(drop) == .saved)
        let foreign = FractalPreset(name: "FromOtherDevice")
        try plantPreset(foreign, in: root)

        // Replace with the set minus `drop`; `foreign` was never in memory.
        let remaining = mgr.presets.filter { $0.id != drop.id }
        await mgr.replaceAllIncrementally(with: remaining)

        // File removal runs on a detached utility task. Keep the temporary
        // store alive and await the observable result before asserting it.
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while presetFileExists(id: drop.id, in: root), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(presetFileExists(id: keep.id, in: root))
        #expect(!presetFileExists(id: drop.id, in: root), "an explicitly dropped preset's file is removed")
        #expect(presetFileExists(id: foreign.id, in: root), "an unknown store file is never removed by replaceAll")
    }

    @Test("An incremental replace survives a concurrent reload and delete")
    func incrementalReplaceConcurrentMutations() async throws {
        let root = makeStoreRoot()
        try markPresetStoreAsSeeded(root)
        defer { teardown(root) }
        let manager = PresetManager()
        await manager.loadPresetsNow()
        let incoming = (0..<20).map { FractalPreset(name: "Merge \($0)") }
        let replace = Task { await manager.replaceAllIncrementally(with: incoming) }
        while !presetFileExists(id: incoming[0].id, in: root) { await Task.yield() }

        let deleted = incoming[19]
        manager.loadPresets(immediate: true)
        manager.deletePreset(deleted)
        await replace.value
        await manager.waitForPendingFileOperations()
        await manager.loadPresetsNow()

        #expect(!presetFileExists(id: deleted.id, in: root))
        #expect(incoming.dropLast().allSatisfy { presetFileExists(id: $0.id, in: root) })
        #expect(Set(incoming.dropLast().map(\.id)).isSubset(of: Set(manager.presets.map(\.id))))
    }

    @Test("Overlapping rename cleanups keep the newest file, including a reused name")
    func latestPresetWriteSurvivesCleanup() async throws {
        let root = makeStoreRoot()
        try markPresetStoreAsSeeded(root)
        defer { teardown(root) }
        let manager = PresetManager()
        await manager.loadPresetsNow()
        var preset = FractalPreset(name: "Original")
        #expect(manager.importPreset(preset) == .saved)
        let foreign = FractalPreset(name: "Other device")
        try plantPreset(foreign, in: root)
        for index in 0..<30 {
            preset.name = index.isMultiple(of: 2) ? "Renamed" : "Original"
            #expect(manager.updatePreset(preset) == .saved)
        }
        await manager.waitForPendingFileOperations()
        await manager.loadPresetsNow()
        #expect(manager.presets.first { $0.id == preset.id }?.name == "Original")
        #expect(presetFileExists(id: preset.id, in: root))
        #expect(presetFileExists(id: foreign.id, in: root))

        manager.deletePreset(preset)
        preset.name = "Restored"
        #expect(manager.importPreset(preset) == .saved)
        await manager.waitForPendingFileOperations()
        await manager.loadPresetsNow()
        #expect(manager.presets.first { $0.id == preset.id }?.name == "Restored")
        #expect(presetFileExists(id: preset.id, in: root))
        #expect(manager.loadingStatus == nil)
    }

    @Test("Import failure is reported without a saved-looking preset")
    func presetImportFailureIsVisible() throws {
        let blocker = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data("not a directory".utf8).write(to: blocker)
        StorageLocation.shared.testRootOverride = blocker
        defer {
            StorageLocation.shared.testRootOverride = nil
            try? FileManager.default.removeItem(at: blocker)
        }
        let manager = PresetManager()
        let preset = FractalPreset(name: "Cannot import")
        guard case .failed(let detail) = manager.importPreset(preset) else {
            Issue.record("Expected import to report the failed write")
            return
        }
        #expect(!detail.isEmpty)
        #expect(!manager.presets.contains { $0.id == preset.id })
    }

    @Test("Failed external imports keep their sheet open on direct and deferred paths")
    func failedExternalImportKeepsSheetOpen() async throws {
        let blocker = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data("not a directory".utf8).write(to: blocker)
        StorageLocation.shared.testRootOverride = blocker
        defer {
            StorageLocation.shared.testRootOverride = nil
            try? FileManager.default.removeItem(at: blocker)
        }
        let app = AppModel()
        let preset = FractalPreset(name: "Cannot import")
        let request = ExternalFileImportRequest(fileName: "test.thresh", fileExtension: "thresh", payload: .preset(preset))
        let options: AppModel.StaticSceneLoadOptions = [.saveToLibrary, .closeExternalSheet]
        app.pendingExternalImport = request
        let previousScale = app.renderSettings.scale
        await app.applyLoadedScene(preset, options: options)
        #expect(app.pendingExternalImport?.id == request.id)
        #expect(app.errorReporter.currentError != nil)
        #expect(app.renderSettings.scale == previousScale)
        app.queuePresetApplyAfterFormulaActivation(preset, options: options)
        #expect(app.pendingExternalImport?.id == request.id)
        #expect(app.pendingPresetForActivation == nil)
        #expect(!app.presetManager.presets.contains { $0.id == preset.id })
    }

    @Test("New bundled presets are discovered automatically and seed only once")
    func automaticBundledCatalogUpdateSeedsOnce() async throws {
        let root = makeStoreRoot()
        let bundled = PresetManager.bundledPresetsForBenchmark()
        // Any bundled preset will do; treat the last one as newly added.
        let newPreset = try #require(bundled.last)
        let previouslySeenIDs = bundled.lazy.map(\.id).filter { $0 != newPreset.id }
        try isoEncoder.encode(Array(previouslySeenIDs)).write(
            to: root.appendingPathComponent(PresetManager.bundledCatalogMarkerFileName)
        )
        defer { teardown(root) }

        let manager = PresetManager()
        await manager.loadPresetsNow()

        #expect(presetFileExists(id: newPreset.id, in: root))
        let marker = root.appendingPathComponent(PresetManager.bundledCatalogMarkerFileName)
        let recordedIDs = try isoDecoder.decode([UUID].self, from: Data(contentsOf: marker))
        #expect(Set(recordedIDs) == Set(bundled.map(\.id)))

        // Seeds now land in Scenes/ as `.thresh`; legacy roots are still read,
        // so search both with every readable preset extension.
        let seededDirs = [StorageLocation.scenesDir(root), StorageLocation.musicPresetsDir(root)]
        let presetExts = ThresholdExportFormat.extensions(in: .preset)
        let deletedURL = try #require(
            seededDirs
                .flatMap { (try? FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil)) ?? [] }
                .first { url in
                    guard presetExts.contains(url.pathExtension),
                          let data = try? Data(contentsOf: url),
                          let preset = try? SceneFileCodec.decode(FractalPreset.self, from: data, decoder: isoDecoder)
                    else { return false }
                    return preset.id == newPreset.id
                }
        )
        try FileManager.default.removeItem(at: deletedURL)

        await manager.loadPresetsNow()
        #expect(!presetFileExists(id: newPreset.id, in: root),
                "an automatically discovered preset must not resurrect after deletion")

        // It stays gone until asked for, but Settings lists it and brings it back.
        #expect(manager.hiddenBundledPresets.contains { $0.id == newPreset.id })
        manager.restoreBundledPreset(id: newPreset.id)
        #expect(manager.presets.filter { $0.id == newPreset.id }.count == 1)
        await manager.loadPresetsNow()
        #expect(presetFileExists(id: newPreset.id, in: root))
        #expect(!manager.hiddenBundledPresets.contains { $0.id == newPreset.id })
    }
}
