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
@Suite(.serialized)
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
        // Skip legacy-blob migration so the temp store starts clean and
        // deterministic regardless of the host machine's real Documents.
        UserDefaults.standard.set(true, forKey: "Scene.legacyMigrated")
        UserDefaults.standard.set(true, forKey: "Preset.legacyMigrated")
        return root
    }

    private func teardown(_ root: URL) {
        StorageLocation.shared.testRootOverride = nil
        try? FileManager.default.removeItem(at: root)
    }

    /// Mark a harness store as having received every built-in catalog update so
    /// tests that are unrelated to catalog seeding stay small and deterministic.
    private func markPresetStoreAsSeeded(_ root: URL) throws {
        try markPresetStoreAsSeededBeforeWSceneEdgeDetectionFix(root)
        try Data("[]".utf8).write(
            to: root.appendingPathComponent(PresetManager.wSceneEdgeDetectionFixMarkerFileName)
        )
    }

    /// Simulate a store seeded by the release immediately before the targeted
    /// `w` edge-contour correction.
    private func markPresetStoreAsSeededBeforeWSceneEdgeDetectionFix(_ root: URL) throws {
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

    private func legacyWScene() -> FractalPreset {
        let edge = EdgeDetectionEffect(
            enabled: true,
            strength: 0.98378974,
            threshold: 0.10392282,
            softness: 0.043115318,
            windowRadius: 3
        )
        var preset = FractalPreset(id: PresetManager.wSceneID, name: "w")
        preset.edgeDetectionEffect = edge
        var sceneState = SceneState()
        sceneState.lighting.edgeDetectionEffect = edge
        preset.sceneState = sceneState
        return preset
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

    @Test("PresetManager.replaceAll drops only known ids, never an unknown store file")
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
        mgr.replaceAll(with: remaining)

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
        let mountain = try #require(bundled.first { $0.name == "Mountain" })
        let previouslySeenIDs = bundled.lazy.map(\.id).filter { $0 != mountain.id }
        try isoEncoder.encode(Array(previouslySeenIDs)).write(
            to: root.appendingPathComponent(PresetManager.bundledCatalogMarkerFileName)
        )
        defer { teardown(root) }

        let manager = PresetManager()
        await manager.loadPresetsNow()

        #expect(presetFileExists(id: mountain.id, in: root))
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
                    return preset.id == mountain.id
                }
        )
        try FileManager.default.removeItem(at: deletedURL)

        await manager.loadPresetsNow()
        #expect(!presetFileExists(id: mountain.id, in: root),
                "an automatically discovered preset must not resurrect after deletion")
    }

    @Test("Legacy w scene disables only its shipped synthetic edge contour")
    func legacyWSceneEdgeDetectionMigrates() async throws {
        let root = makeStoreRoot()
        try markPresetStoreAsSeededBeforeWSceneEdgeDetectionFix(root)
        defer { teardown(root) }

        try plantPreset(legacyWScene(), in: root)
        let manager = PresetManager()
        await manager.loadPresetsNow()

        let migrated = try #require(storedPreset(id: PresetManager.wSceneID, in: root))
        let flat = try #require(migrated.edgeDetectionEffect)
        #expect(!flat.enabled)
        #expect(flat.strength == 0)
        #expect(flat.threshold == 0.10392282)
        #expect(flat.softness == 0.043115318)
        #expect(flat.windowRadius == 3)

        let canonical = migrated.sceneState?.lighting.edgeDetectionEffect
        #expect(canonical?.isActive == false)
        #expect(canonical?.threshold == 0.10392282)
        #expect(canonical?.softness == 0.043115318)
        #expect(canonical?.windowRadius == 3)
        #expect(FileManager.default.fileExists(atPath: root
            .appendingPathComponent(PresetManager.wSceneEdgeDetectionFixMarkerFileName).path))
    }

    @Test("Custom w edge settings are never overwritten by the contour migration")
    func customWSceneEdgeDetectionRemainsUntouched() async throws {
        let root = makeStoreRoot()
        try markPresetStoreAsSeededBeforeWSceneEdgeDetectionFix(root)
        defer { teardown(root) }

        var custom = legacyWScene()
        var edge = try #require(custom.edgeDetectionEffect)
        edge.strength = 0.6
        custom.edgeDetectionEffect = edge
        var sceneState = try #require(custom.sceneState)
        sceneState.lighting.edgeDetectionEffect = edge
        custom.sceneState = sceneState
        try plantPreset(custom, in: root)

        let manager = PresetManager()
        await manager.loadPresetsNow()

        let stored = try #require(storedPreset(id: PresetManager.wSceneID, in: root))
        #expect(stored.edgeDetectionEffect == edge)
        #expect(stored.sceneState?.lighting.edgeDetectionEffect == edge)
        #expect(FileManager.default.fileExists(atPath: root
            .appendingPathComponent(PresetManager.wSceneEdgeDetectionFixMarkerFileName).path))
    }

    @Test("Deleted w scene stays deleted during the contour migration")
    func missingWSceneIsNotReseededByContourMigration() async throws {
        let root = makeStoreRoot()
        try markPresetStoreAsSeededBeforeWSceneEdgeDetectionFix(root)
        defer { teardown(root) }

        let manager = PresetManager()
        await manager.loadPresetsNow()

        #expect(!presetFileExists(id: PresetManager.wSceneID, in: root))
        #expect(FileManager.default.fileExists(atPath: root
            .appendingPathComponent(PresetManager.wSceneEdgeDetectionFixMarkerFileName).path))
    }
}
