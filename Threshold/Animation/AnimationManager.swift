//
//  AnimationManager.swift
//  Threshold
//
//  Manages scene playback, storage, and parameter interpolation.
//  Handles saving/loading scenes to disk and driving real-time animation.
//

import Foundation
import simd
import QuartzCore
#if canImport(UIKit)
import UIKit
#endif

/// Immutable value graph transferred from the bundle worker to MainActor.
struct BundledAnimationCollection: @unchecked Sendable {
    let scenes: [AnimationScene]
}

@MainActor
@Observable
final class AnimationManager {
    private static let defaultSegmentDuration: TimeInterval = 2.0
    @ObservationIgnored private let sceneDecoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
    @ObservationIgnored private let sceneEncoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()
    @ObservationIgnored private let prettySceneEncoder: JSONEncoder = AnimationManager.makePrettySceneEncoder()

    /// Observers that reload user scenes when the active store root resolves or the
    /// mode changes. `nonisolated(unsafe)` so the nonisolated deinit can unregister
    /// them (removal only; NotificationCenter is thread-safe).
    @ObservationIgnored nonisolated(unsafe) private var storageObservers: [NSObjectProtocol] = []

    private struct SceneFileSignature: Equatable, Sendable {
        let fileSize: Int?
        let modificationDate: Date?
    }

    /// AnimationScene is a value graph. It is immutable while the detached scan
    /// owns it and is transferred to MainActor exactly once when the scan ends.
    private struct CachedSceneFile: @unchecked Sendable {
        let signature: SceneFileSignature
        let scene: AnimationScene
    }

    private struct SceneScanRequest: @unchecked Sendable {
        let root: URL
        let cachedFiles: [URL: CachedSceneFile]
        let allowsPlaceholderProbe: Bool
        let failedPlaceholderProbeURLs: Set<URL>
    }

    private struct SceneScanResult: @unchecked Sendable {
        let scenes: [AnimationScene]
        let cachedFiles: [URL: CachedSceneFile]
        let fileCount: Int
        let decodedCount: Int
        let reusedCount: Int
        let pendingDownloadCount: Int
        let retryablePlaceholderCount: Int
        let failedPlaceholderProbeURLs: Set<URL>
        let cancelled: Bool
    }

    @ObservationIgnored private var sceneFileCache: [URL: CachedSceneFile] = [:]
    @ObservationIgnored private var userSceneReloadTask: Task<Void, Never>?
    @ObservationIgnored private var userSceneReloadGeneration: UInt64 = 0
    @ObservationIgnored private var failedPlaceholderProbeURLs: Set<URL> = []
    @ObservationIgnored private var pendingRootWrites: [UUID: AnimationScene] = [:]
    private(set) var loadingStatus: LibraryLoadingStatus? = .init(title: "Loading animations…")
    @ObservationIgnored private var bundledScenes: [AnimationScene] = []
    @ObservationIgnored private var bundledSceneIDs: Set<UUID> = []
    @ObservationIgnored private var libraryLoadTask: Task<Void, Never>?
    @ObservationIgnored private var libraryLoadGeneration: UInt64 = 0
    private let loadBundledScenes: @Sendable () async -> BundledAnimationCollection
    private static let sceneReloadDebounce: Duration = .milliseconds(350)

    // MARK: - Folder store (user scenes are files under <root>/Animations)

    /// Active store root for the current mode (nil while iCloud is resolving).
    private var storeRoot: URL? { StorageLocation.shared.activeRoot }

    /// Folder category for every animation file in the store, keyed by scene id.
    /// Mirrors `PresetManager.categoryPathsByPresetID`; derived from the scan
    /// cache so it can never drift from where the file actually is.
    var categoryPathsBySceneID: [UUID: [String]] {
        guard let root = storeRoot else { return [:] }
        var result: [UUID: [String]] = [:]
        result.reserveCapacity(sceneFileCache.count)
        for (url, cached) in sceneFileCache {
            result[cached.scene.id] = LibraryIndex.categoryPath(for: url, root: root) ?? []
        }
        return result
    }

    private nonisolated static func sanitizedSceneFileName(_ name: String, id: UUID, ext: String) -> String {
        let invalid = CharacterSet(charactersIn: "/\\?%*|\"<>:\n\r")
        let cleaned = name.components(separatedBy: invalid).joined()
            .replacingOccurrences(of: " ", with: "_")
            .trimmingCharacters(in: CharacterSet(charactersIn: "._- "))
        let stem = cleaned.isEmpty ? "Untitled" : String(cleaned.prefix(64))
        return "\(stem)_\(id.uuidString.prefix(8)).\(ext)"
    }

    /// Decode user scenes (non-default ids) from the store's Animations/ folder.
    /// Default scenes are handled by the built-in overlay, so any default files
    /// present in the folder (e.g. written by a prior sync) are ignored here.
    private nonisolated static func scanUserScenes(_ request: SceneScanRequest) -> SceneScanResult {
        let dir = StorageLocation.animationsDir(request.root)
        let exts = ThresholdExportFormat.extensions(in: .animation)
        let resourceKeys: Set<URLResourceKey> = [
            .contentModificationDateKey,
            .fileSizeKey,
            .fileAllocatedSizeKey,
            .isUbiquitousItemKey,
            .ubiquitousItemDownloadingStatusKey
        ]
        // Recursive: every folder below Animations/ is a user category.
        guard let enumerator = FileManager.default.enumerator(
            at: dir,
            includingPropertiesForKeys: Array(resourceKeys),
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else {
            return SceneScanResult(
                scenes: [], cachedFiles: [:], fileCount: 0, decodedCount: 0,
                reusedCount: 0, pendingDownloadCount: 0,
                retryablePlaceholderCount: 0,
                failedPlaceholderProbeURLs: request.failedPlaceholderProbeURLs,
                cancelled: false
            )
        }
        let files = enumerator.compactMap { $0 as? URL }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var byID: [UUID: AnimationScene] = [:]
        var newCache: [URL: CachedSceneFile] = [:]
        var decodedCount = 0
        var reusedCount = 0
        var pendingDownloadCount = 0
        var retryablePlaceholderCount = 0
        var didProbePlaceholder = false
        var failedPlaceholderProbeURLs = request.failedPlaceholderProbeURLs
        let sceneURLs = files
            .filter { exts.contains($0.pathExtension.lowercased()) }
            .sorted { $0.path < $1.path }

        for rawURL in sceneURLs {
            if Task.isCancelled {
                return SceneScanResult(
                    scenes: [], cachedFiles: request.cachedFiles, fileCount: sceneURLs.count,
                    decodedCount: decodedCount, reusedCount: reusedCount,
                    pendingDownloadCount: pendingDownloadCount,
                    retryablePlaceholderCount: retryablePlaceholderCount,
                    failedPlaceholderProbeURLs: failedPlaceholderProbeURLs,
                    cancelled: true
                )
            }

            let url = rawURL.standardizedFileURL
            let values = try? url.resourceValues(forKeys: resourceKeys)
            let signature = SceneFileSignature(
                fileSize: values?.fileSize,
                modificationDate: values?.contentModificationDate
            )
            let cached = request.cachedFiles[url]

            if let cached, cached.signature == signature {
                newCache[url] = cached
                byID[cached.scene.id] = cached.scene
                reusedCount += 1
                continue
            }

            let downloadStatus = values?.ubiquitousItemDownloadingStatus
            let requiresHydration = StorePlaceholderReadPolicy.requiresHydration(
                isUbiquitous: values?.isUbiquitousItem == true,
                downloadStatus: downloadStatus
            )
            var isPlaceholderProbe = false

            // Unknown File Provider status is common on macOS. Probe at most one
            // small scene per detached pass; large recordings are only read after
            // File Provider reports them downloaded or gives them local allocation.
            if requiresHydration {
                try? FileManager.default.startDownloadingUbiquitousItem(at: url)
                pendingDownloadCount += 1

                let canProbe = request.allowsPlaceholderProbe &&
                    !didProbePlaceholder &&
                    !failedPlaceholderProbeURLs.contains(url) &&
                    StorePlaceholderReadPolicy.canProbeUnknownStatus(
                        downloadStatus: downloadStatus,
                        fileSize: values?.fileSize,
                        allocatedSize: values?.fileAllocatedSize,
                        maximumSize: 1 * 1_024 * 1_024
                    )
                if canProbe {
                    didProbePlaceholder = true
                    isPlaceholderProbe = true
                } else {
                    if let cached {
                        newCache[url] = cached
                        byID[cached.scene.id] = cached.scene
                        reusedCount += 1
                    }
                    if downloadStatus == nil,
                       !failedPlaceholderProbeURLs.contains(url),
                       StorePlaceholderReadPolicy.canProbeUnknownStatus(
                           downloadStatus: downloadStatus,
                           fileSize: values?.fileSize,
                           allocatedSize: values?.fileAllocatedSize,
                           maximumSize: 1 * 1_024 * 1_024
                       ) {
                        retryablePlaceholderCount += 1
                    }
                    continue
                }
            }

            guard let data = try? Data(contentsOf: url, options: [.mappedIfSafe]),
                  var scene = try? SceneFileCodec.decode(AnimationScene.self, from: data, decoder: decoder),
                  !DefaultScenes.isDefault(scene.id) else {
                if isPlaceholderProbe {
                    failedPlaceholderProbeURLs.insert(url)
                }
                // Keep the last known-good value if a coordinated external write
                // was observed between directory enumeration and the read.
                if let cached {
                    newCache[url] = cached
                    byID[cached.scene.id] = cached.scene
                    reusedCount += 1
                }
                continue
            }

            // Stamp the folder this file actually lives in, so exports carry an
            // accurate category hint.
            scene.categoryPath = LibraryIndex.categoryPath(for: url, root: request.root)

            decodedCount += 1
            let entry = CachedSceneFile(signature: signature, scene: scene)
            newCache[url] = entry
            guard !DefaultScenes.isDefault(scene.id) else { continue }
            byID[scene.id] = scene
        }

        let scenes = byID.values.sorted {
            if $0.name != $1.name {
                return $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }
            return $0.id.uuidString < $1.id.uuidString
        }
        return SceneScanResult(
            scenes: scenes,
            cachedFiles: newCache,
            fileCount: sceneURLs.count,
            decodedCount: decodedCount,
            reusedCount: reusedCount,
            pendingDownloadCount: pendingDownloadCount,
            retryablePlaceholderCount: retryablePlaceholderCount,
            failedPlaceholderProbeURLs: failedPlaceholderProbeURLs,
            cancelled: false
        )
    }

    /// Write one user scene as its own file. The replacement is written first;
    /// old names/extensions are removed only after that succeeds, so a failed
    /// encode/write cannot destroy the user's only copy.
    @discardableResult
    private func writeUserSceneFile(_ scene: AnimationScene) -> Bool {
        writeUserSceneFiles([scene]).contains(scene.id)
    }

    /// Batch form used by whole-library saves. Every replacement is written
    /// first, followed by one cleanup scan for all successful IDs; this keeps a
    /// routine save O(scene + files) instead of decoding the folder once per
    /// scene on the main actor.
    @discardableResult
    private func writeUserSceneFiles(_ scenes: [AnimationScene]) -> Set<UUID> {
        guard let root = storeRoot else { return [] }
        let defaultDir = StorageLocation.animationsDir(root)
        invalidateUserSceneReloadForLocalMutation()
        var successfulIDs: Set<UUID> = []
        var writtenURLs: Set<URL> = []
        do {
            try FileManager.default.createDirectory(at: defaultDir, withIntermediateDirectories: true)
        } catch {
            print("❌ Failed to create animation directory: \(error)")
            return []
        }

        for scene in scenes {
            do {
                let ext = ThresholdExportFormat.animationScene.ext
                // Save back into the folder the scene already lives in, so an
                // edit never relocates it out of its category.
                let dir = storedDirectory(forSceneID: scene.id) ?? defaultDir
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                let url = dir.appendingPathComponent(Self.sanitizedSceneFileName(scene.name, id: scene.id, ext: ext))
                // Record where the file lives, and re-emit the legacy reserved
                // visibility tag for one release (see PlatformVisibility).
                var stored = scene
                stored.categoryPath = LibraryIndex.categoryPath(for: url, root: root)
                if let legacyTag = stored.platformVisibility?.legacyTag,
                   !stored.tags.contains(where: { $0.caseInsensitiveCompare(legacyTag) == .orderedSame }) {
                    stored.tags.insert(legacyTag, at: 0)
                }
                let data = try SceneFileCodec.encode(stored, encoder: prettySceneEncoder)
                try data.write(to: url, options: .atomic)
                successfulIDs.insert(scene.id)
                writtenURLs.insert(url)
            } catch {
                print("❌ Failed to write scene file '\(scene.name)': \(error)")
            }
        }

        removeUserSceneFiles(ids: successfulIDs, excluding: writtenURLs)
        return successfulIDs
    }

    /// Directory currently holding `scene`'s store file, so an edit saves back
    /// into the same folder category. nil when the scene has no store file yet.
    private func storedDirectory(forSceneID id: UUID) -> URL? {
        sceneFileCache.first { $0.value.scene.id == id }?.key.deletingLastPathComponent()
    }

    private func invalidateUserSceneReloadForLocalMutation() {
        userSceneReloadGeneration &+= 1
        userSceneReloadTask?.cancel()
        userSceneReloadTask = nil
        if libraryLoadTask == nil { loadingStatus = nil }
    }

    /// Delete every store file whose decoded id matches `id`.
    private func removeUserSceneFile(id: UUID) {
        invalidateUserSceneReloadForLocalMutation()
        removeUserSceneFiles(ids: [id])
    }

    /// Delete every store file whose decoded id is in `ids`, in a single directory
    /// scan (vs one scan per id). Used by the delete site and `replaceUserScenes`.
    private func removeUserSceneFiles(ids: Set<UUID>, excluding: Set<URL> = []) {
        guard !ids.isEmpty, let root = storeRoot else { return }
        let dir = StorageLocation.animationsDir(root)
        let excluded = Set(excluding.map(\.standardizedFileURL))
        let exts = ThresholdExportFormat.extensions(in: .animation)
        guard let enumerator = FileManager.default.enumerator(
            at: dir, includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return }
        for case let url as URL in enumerator where exts.contains(url.pathExtension.lowercased()) {
            guard !excluded.contains(url.standardizedFileURL) else { continue }
            if let data = try? Data(contentsOf: url),
               let scene = try? SceneFileCodec.decode(AnimationScene.self, from: data, decoder: sceneDecoder), ids.contains(scene.id) {
                try? FileManager.default.removeItem(at: url)
            }
        }
    }

    /// Reload user scenes from the store folder (the source of truth) — reflects
    /// files added or removed in the folder, including external deletes.
    func reloadUserScenesFromStore() {
        scheduleUserSceneReload(reason: "explicit")
    }

    /// An immediate off-main reload for workflows that need the new snapshot
    /// before continuing (notably storage-mode merge). Regular watcher and
    /// foreground notifications should use the debounced method above.
    func reloadUserScenesFromStoreNow() async {
        await libraryLoadTask?.value
        userSceneReloadGeneration &+= 1
        let generation = userSceneReloadGeneration
        userSceneReloadTask?.cancel()
        guard let request = makeSceneScanRequest() else {
            applySceneScanResult(.init(
                scenes: [], cachedFiles: [:], fileCount: 0, decodedCount: 0,
                reusedCount: 0, pendingDownloadCount: 0,
                retryablePlaceholderCount: 0,
                failedPlaceholderProbeURLs: [],
                cancelled: false
            ), reason: "immediate")
            return
        }
        let result = await performSceneScan(request)
        guard !result.cancelled, generation == userSceneReloadGeneration,
              request.root == storeRoot else { return }
        applySceneScanResult(result, reason: "immediate")
    }

    private func scheduleUserSceneReload(
        reason: String,
        immediate: Bool = false,
        allowsPlaceholderProbe: Bool = false
    ) {
        if !allowsPlaceholderProbe {
            failedPlaceholderProbeURLs = []
        }
        userSceneReloadGeneration &+= 1
        let generation = userSceneReloadGeneration
        userSceneReloadTask?.cancel()
        loadingStatus = .init(title: "Loading animations…")

        userSceneReloadTask = Task { [weak self] in
            if !immediate {
                do {
                    try await Task.sleep(for: Self.sceneReloadDebounce)
                } catch {
                    return
                }
            }
            guard !Task.isCancelled, let self else { return }
            await self.libraryLoadTask?.value
            guard !Task.isCancelled, generation == self.userSceneReloadGeneration else { return }
            guard let request = self.makeSceneScanRequest(
                    allowsPlaceholderProbe: allowsPlaceholderProbe
                  ) else { self.loadingStatus = nil; return }
            let result = await self.performSceneScan(request)
            guard !Task.isCancelled, !result.cancelled,
                  generation == self.userSceneReloadGeneration,
                  request.root == self.storeRoot else { return }
            self.applySceneScanResult(result, reason: reason)
        }
    }

    private func makeSceneScanRequest(
        allowsPlaceholderProbe: Bool = false
    ) -> SceneScanRequest? {
        guard let root = storeRoot else { return nil }
        return SceneScanRequest(
            root: root,
            cachedFiles: sceneFileCache,
            allowsPlaceholderProbe: allowsPlaceholderProbe,
            failedPlaceholderProbeURLs: failedPlaceholderProbeURLs
        )
    }

    private func performSceneScan(_ request: SceneScanRequest) async -> SceneScanResult {
        let worker = Task.detached(priority: .utility) {
            Self.scanUserScenes(request)
        }
        return await withTaskCancellationHandler {
            await worker.value
        } onCancel: {
            worker.cancel()
        }
    }

    private func applySceneScanResult(_ result: SceneScanResult, reason: String) {
        sceneFileCache = result.cachedFiles
        failedPlaceholderProbeURLs = result.failedPlaceholderProbeURLs
        if userScenes != result.scenes {
            withSceneRebuildBatch { userScenes = result.scenes }
        }
        print(
            "📂 Scene scan [\(reason)]: files=\(result.fileCount), " +
            "decoded=\(result.decodedCount), reused=\(result.reusedCount), " +
            "pending=\(result.pendingDownloadCount), " +
            "retryable=\(result.retryablePlaceholderCount)"
        )
        if result.retryablePlaceholderCount > 0 {
            scheduleUserSceneReload(
                reason: "placeholder-probe",
                allowsPlaceholderProbe: true
            )
        } else {
            loadingStatus = nil
        }
    }

    /// One-time migration of the legacy single-blob animation_scenes.json into the
    /// per-file store layout. Deferred until a store root exists so nothing is lost.
    private nonisolated static func migrateLegacyUserScenes(root: URL, legacyURL: URL, defaultIDs: Set<UUID>) {
        let key = "Scene.legacyMigrated"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        let fm = FileManager.default
        guard fm.fileExists(atPath: legacyURL.path) else {
            UserDefaults.standard.set(true, forKey: key)
            return
        }
        do {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let legacy = try decoder.decode([AnimationScene].self, from: Data(contentsOf: legacyURL))
            let existing = scanUserScenes(.init(root: root, cachedFiles: [:], allowsPlaceholderProbe: false,
                                               failedPlaceholderProbeURLs: []))
            let present = Set(existing.scenes.map(\.id)).union(defaultIDs)
            let dir = StorageLocation.animationsDir(root)
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            for scene in legacy where !present.contains(scene.id) {
                let url = dir.appendingPathComponent(sanitizedSceneFileName(
                    scene.name, id: scene.id, ext: ThresholdExportFormat.animationScene.ext))
                try SceneFileCodec.encode(scene, encoder: makePrettySceneEncoder()).write(to: url, options: .atomic)
            }
            UserDefaults.standard.set(true, forKey: key)
        } catch {
            print("❌ Legacy animation migration deferred: \(error)")
        }
    }

    /// Shared encoder config for scene persistence and (off-main) export.
    nonisolated static func makePrettySceneEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }
    
    // ═══════════════════════════════════════════════════════════════════════════
    // SCENE STORAGE
    // ═══════════════════════════════════════════════════════════════════════════
    
    // Coalesced persistence — avoids redundant UserDefaults writes during rapid edits
    @ObservationIgnored private var hiddenDefaultsRevision: UInt64 = 0
    @ObservationIgnored private var defaultOverridesRevision: UInt64 = 0
    @ObservationIgnored private var pendingSaveHidden = false
    @ObservationIgnored private var pendingSaveOverrides = false
    @ObservationIgnored private var saveCoalesceTask: Task<Void, Never>?
    @ObservationIgnored private var sceneRebuildBatchDepth = 0
    @ObservationIgnored private var pendingSceneRebuild = false
    
    /// User-created scenes (persisted to disk)
    private(set) var userScenes: [AnimationScene] = [] {
        didSet { sceneInputsDidChange() }
    }
    
    /// Default scene IDs the user has hidden (persisted via UserDefaults)
    private(set) var hiddenDefaultSceneIDs: Set<UUID> = [] {
        didSet { hiddenDefaultsRevision &+= 1; pendingSaveHidden = true; scheduleSaveFlush(); sceneInputsDidChange() }
    }
    
    /// User-edited copies of default scenes (persisted alongside user scenes).
    /// Key = default scene ID → Value = the user's edited version.
    /// When present, this overlay replaces the built-in original in the list.
    private(set) var editedDefaultOverrides: [UUID: AnimationScene] = [:] {
        didSet { defaultOverridesRevision &+= 1; pendingSaveOverrides = true; scheduleSaveFlush(); sceneInputsDidChange() }
    }
    
    /// The merged list exposed to the UI: visible defaults (possibly overridden) + user scenes.
    /// Cached — rebuilt automatically when underlying data changes.
    private(set) var scenes: [AnimationScene] = []

    private func sceneInputsDidChange() {
        guard sceneRebuildBatchDepth == 0 else {
            pendingSceneRebuild = true
            return
        }
        rebuildScenes()
    }

    private func withSceneRebuildBatch(flushAfter updates: () -> Void) {
        sceneRebuildBatchDepth += 1
        defer {
            sceneRebuildBatchDepth -= 1
            if sceneRebuildBatchDepth == 0, pendingSceneRebuild {
                pendingSceneRebuild = false
                rebuildScenes()
            }
        }
        updates()
    }
    
    /// Re-runs the visibility filters after the Settings → Display
    /// Mixed-reality opt-in flips, so the library, browse tabs, and the cue
    /// scene switcher pool reflect the new gate immediately instead of
    /// waiting for the next scene-input change.
    func refreshSceneVisibility() {
        rebuildScenes()
    }

    private func rebuildScenes() {
        var result: [AnimationScene] = []
        for defaultScene in bundledScenes {
            guard !hiddenDefaultSceneIDs.contains(defaultScene.id) else { continue }
            if let override = editedDefaultOverrides[defaultScene.id] {
                result.append(override)
            } else {
                result.append(defaultScene)
            }
        }
        result.append(contentsOf: userScenes)
        scenes = result.filter {
            PlatformVisibility.resolved($0.platformVisibility)
                .isVisible(
                    includesScreenOnly: Self.includesScreenOnlyScenes,
                    includesMacOnly: Self.includesMacOnlyScenes
                )
                // Mixed-reality scenes are authored for Vision Pro Mixed
                // immersion; flat-display hosts hide them from the scene
                // list unless the user opts in via Settings → Display.
                && (Self.includesMixedRealityScenes || $0.mixedModeScene != true)
        }
    }

    private static var includesScreenOnlyScenes: Bool {
#if os(visionOS)
        false
#else
        true
#endif
    }

    private static var includesMacOnlyScenes: Bool {
#if os(macOS)
        true
#else
        false
#endif
    }

    /// Live read so toggling Settings → Display rebuilds the list on the
    /// next scene-input change without a relaunch.
    private static var includesMixedRealityScenes: Bool {
        MixedRealitySceneCatalogSettings.includesScenes
    }
    
    /// Check whether a scene is a built-in default (original or edited overlay)
    func isDefaultScene(_ scene: AnimationScene) -> Bool {
        bundledSceneIDs.contains(scene.id)
    }
    
    /// Check whether a default scene has been edited by the user
    func isEditedDefault(_ scene: AnimationScene) -> Bool {
        editedDefaultOverrides[scene.id] != nil
    }
    
    /// Any default scenes that are currently hidden
    var hiddenDefaultScenes: [AnimationScene] {
        bundledScenes.filter { hiddenDefaultSceneIDs.contains($0.id) }
    }
    
    private var surfacePreparationTask: Task<Void, Never>?

    /// Currently selected scene for editing/playback
    var currentScene: AnimationScene? {
        didSet {
            // Reset playhead when scene changes
            if currentScene?.id != oldValue?.id {
                surfacePreparationTask?.cancel()
                surfacePreparationTask = nil
                let wasPlaying = playhead.state == .playing
                playhead.reset()
                playhead.sceneID = currentScene?.id
                uiPlayhead = playhead

                // A new scene starts with the saved iteration budget restored.
                // The user's manual override only takes effect after they touch
                // the slider during this scene's playback.
                userIterationBudgetOverride = false
                
                // Precompile pipelines for all keyframes in this scene
                precompilePipelinesForCurrentScene()
                
                // If playback was active, re-start on the new scene so
                // fractal type, gradient, safety-bubble, and other scene-level
                // settings are applied (they are only set inside play()).
                if wasPlaying && currentScene != nil {
                    play()
                }
            }
        }
    }

    /// When `true`, `applyKeyframe` skips writing the iteration budget
    /// (`baseFractalIterations` / `baseMaxRaySteps`) so the user's manual slider
    /// adjustment wins for the rest of this scene's playback. Reset to `false`
    /// each time the user switches to a different scene, so the scene's saved
    /// budget is restored on the first run.
    @ObservationIgnored var userIterationBudgetOverride: Bool = false

    /// Mark the iteration budget as user-overridden so animation playback
    /// stops clobbering it. Call from any UI control that mutates
    /// `baseFractalIterations` or `baseMaxRaySteps`.
    func markIterationBudgetUserOverridden() {
        userIterationBudgetOverride = true
    }

    // ═══════════════════════════════════════════════════════════════════════════
    // SCENE TRANSITION (smoothed scene switching)
    // ═══════════════════════════════════════════════════════════════════════════

    @ObservationIgnored private static let sceneTransitionDurationKey = "AnimationManager.sceneTransitionDuration"
    @ObservationIgnored private static let musicCueSceneSwitchEnabledKey = "AnimationManager.musicCueSceneSwitchEnabled"
    @ObservationIgnored private static let musicCueSceneGroupIDsKey = "AnimationManager.musicCueSceneGroupIDs"
    @ObservationIgnored private static let musicCueSceneSourcesKey = "AnimationManager.musicCueSceneSources"
    @ObservationIgnored private static let musicCueSceneTraversalModeKey = "AnimationManager.musicCueSceneTraversalMode"
    @ObservationIgnored private static let musicCueThresholdKey = "AnimationManager.musicCueThreshold"
    @ObservationIgnored private static let musicCueMinimumIntervalKey = "AnimationManager.musicCueMinimumInterval"
    @ObservationIgnored private static let defaultMusicCueThreshold: Float = 0.25
    @ObservationIgnored private static let defaultMusicCueMinimumInterval: TimeInterval = 2

    /// Seconds to ease live parameters toward a newly selected scene's starting
    /// point ("Same Scene Transition Time"). `0` = instant switch (legacy
    /// behavior). The actual easing is performed by `RenderSettings` when a new
    /// scene/preset is loaded; this property is the persisted slider value and
    /// is forwarded to the render settings so the smoothing knows the duration.
    var sceneTransitionStyle: SceneTransitionStyle = SceneTransitionStyle(rawValue: UserDefaults.standard.string(forKey: "AnimationManager.sceneTransitionStyle") ?? "") ?? .smooth {
        didSet {
            UserDefaults.standard.set(sceneTransitionStyle.rawValue, forKey: "AnimationManager.sceneTransitionStyle")
            renderSettings?.sceneTransitionStyle = sceneTransitionStyle
        }
    }

    var sceneTransitionDuration: TimeInterval = {
        if UserDefaults.standard.object(forKey: AnimationManager.sceneTransitionDurationKey) == nil {
            return 0.5
        }
        return UserDefaults.standard.double(forKey: AnimationManager.sceneTransitionDurationKey)
    }() {
        didSet {
            UserDefaults.standard.set(sceneTransitionDuration, forKey: Self.sceneTransitionDurationKey)
            renderSettings?.sceneTransitionStyle = sceneTransitionStyle
            renderSettings?.sceneTransitionDuration = Float(sceneTransitionDuration)
        }
    }

    /// When enabled, a qualifying audio onset advances to the next selected
    /// scene target. This is intentionally opt-in: live music commonly has
    /// more transient events than a scene transition should consume.
    var musicCueSceneSwitchEnabled: Bool =
        UserDefaults.standard.bool(forKey: AnimationManager.musicCueSceneSwitchEnabledKey) {
        didSet {
            UserDefaults.standard.set(musicCueSceneSwitchEnabled, forKey: Self.musicCueSceneSwitchEnabledKey)
            musicCueSceneSwitchGate.reset()
        }
    }

    /// The broader static-scene catalog and the production loading path live in
    /// `AppModel`; these seams let the animation-owned switcher include them
    /// without duplicating embedded-formula preparation or preset application.
    @ObservationIgnored var musicCueStaticSceneProvider: (() -> [FractalPreset])?
    @ObservationIgnored var musicCueStaticSceneLoadHandler: ((FractalPreset) -> Void)?
    @ObservationIgnored var musicCueCurrentStaticSceneIDProvider: (() -> UUID?)?

    /// The user-configured sequence for music cues and quick scene stepping.
    /// Membership is stored as source-qualified ids rather than scene values so
    /// it survives renames, edits, and an iCloud scene temporarily not being
    /// available. UUID-only values from the initial animation-only version are
    /// read as animation targets for backward compatibility.
    private(set) var musicCueSceneGroupTargetIDs: Set<String> = {
        let identifiers = UserDefaults.standard.stringArray(
            forKey: AnimationManager.musicCueSceneGroupIDsKey
        ) ?? []
        return Set(identifiers.compactMap(MusicCueSceneTarget.normalizedStorageID))
    }() {
        didSet {
            let identifiers = musicCueSceneGroupTargetIDs
                .sorted()
            UserDefaults.standard.set(identifiers, forKey: Self.musicCueSceneGroupIDsKey)
            musicCueSceneSwitchGate.reset()
            resetMusicCueSceneNavigation()
        }
    }

    /// The sources combined into the active scene pool. The original manual
    /// group remains the default, while library sources can be layered on top
    /// of it to create broader combinations without duplicating scene entries.
    var musicCueSceneSources: Set<MusicCueSceneSource> = {
        guard let rawValues = UserDefaults.standard.stringArray(
            forKey: AnimationManager.musicCueSceneSourcesKey
        ) else {
            return [.configuredGroup]
        }
        return Set(rawValues.compactMap(MusicCueSceneSource.init(rawValue:)))
    }() {
        didSet {
            UserDefaults.standard.set(
                musicCueSceneSources.map(\.rawValue).sorted(),
                forKey: Self.musicCueSceneSourcesKey
            )
            musicCueSceneSwitchGate.reset()
            resetMusicCueSceneNavigation()
        }
    }

    /// Ordered, shuffle-bag, and random traversal all operate on the same
    /// selected pool. The bag/history are reset whenever this choice changes.
    var musicCueSceneTraversalMode: MusicCueSceneTraversalMode = {
        guard let rawValue = UserDefaults.standard.string(
            forKey: AnimationManager.musicCueSceneTraversalModeKey
        ), let mode = MusicCueSceneTraversalMode(rawValue: rawValue) else {
            return .ordered
        }
        return mode
    }() {
        didSet {
            UserDefaults.standard.set(
                musicCueSceneTraversalMode.rawValue,
                forKey: Self.musicCueSceneTraversalModeKey
            )
            resetMusicCueSceneNavigation()
        }
    }

    /// Minimum normalized onset strength required to count as a scene cue.
    var musicCueThreshold: Float = {
        guard UserDefaults.standard.object(forKey: AnimationManager.musicCueThresholdKey) != nil else {
            return AnimationManager.defaultMusicCueThreshold
        }
        let stored = UserDefaults.standard.float(forKey: AnimationManager.musicCueThresholdKey)
        return stored.isFinite
            ? stored.clamped(to: 0.05...1)
            : AnimationManager.defaultMusicCueThreshold
    }() {
        didSet {
            let normalized = musicCueThreshold.isFinite
                ? musicCueThreshold.clamped(to: 0.05...1)
                : Self.defaultMusicCueThreshold
            guard normalized == musicCueThreshold else {
                musicCueThreshold = normalized
                return
            }
            UserDefaults.standard.set(normalized, forKey: Self.musicCueThresholdKey)
            musicCueSceneSwitchGate.reset()
        }
    }

    /// Cooldown between cue-driven changes. A real music track can emit many
    /// onsets per bar, so this keeps the scene progression intentional.
    var musicCueMinimumInterval: TimeInterval = {
        guard UserDefaults.standard.object(forKey: AnimationManager.musicCueMinimumIntervalKey) != nil else {
            return AnimationManager.defaultMusicCueMinimumInterval
        }
        let stored = UserDefaults.standard.double(forKey: AnimationManager.musicCueMinimumIntervalKey)
        return stored.isFinite
            ? stored.clamped(to: 0...30)
            : AnimationManager.defaultMusicCueMinimumInterval
    }() {
        didSet {
            let normalized = musicCueMinimumInterval.isFinite
                ? musicCueMinimumInterval.clamped(to: 0...30)
                : Self.defaultMusicCueMinimumInterval
            guard normalized == musicCueMinimumInterval else {
                musicCueMinimumInterval = normalized
                return
            }
            UserDefaults.standard.set(normalized, forKey: Self.musicCueMinimumIntervalKey)
            musicCueSceneSwitchGate.reset()
        }
    }

    @ObservationIgnored private var musicCueSceneSwitchGate = MusicCueSceneSwitchGate()

    /// A one-keyframe animation cannot play through a transition, so it stays
    /// available elsewhere in the library but is skipped by the cue switcher.
    /// Mixed-reality scenes are also excluded here (read live) so the canvas
    /// arrow-key switch and the Transitions tab pool follow the Settings →
    /// Display opt-in without waiting for the next scene rebuild.
    private var musicCueGroupAvailableAnimationScenes: [AnimationScene] {
        scenes.filter {
            $0.keyframes.count >= 2
                && (Self.includesMixedRealityScenes || $0.mixedModeScene != true)
        }
    }

    /// Both animation sequences and the static preset catalog can feed the
    /// switcher. This is the complete catalog; the source toggles below derive
    /// the active pool from it without constructing duplicate scene objects.
    /// Mixed-reality scenes are excluded here (read live) so the Transitions
    /// tab and the canvas arrow-key switch honor the Settings → Display
    /// opt-in regardless of how a provider assembles its list.
    var musicCueGroupAvailableTargets: [MusicCueSceneTarget] {
        let animations = musicCueGroupAvailableAnimationScenes.map { scene in
            MusicCueSceneTarget(
                kind: .animation,
                sourceID: scene.id,
                name: scene.name,
                detail: "\(scene.keyframes.count) keyframes",
                tags: scene.tags
            )
        }
        let staticScenes = (musicCueStaticSceneProvider?() ?? [])
            .filter { $0.name != "__lastState__" }
            .filter { Self.includesMixedRealityScenes || $0.mixedModeScene != true }
            .map { preset in
                MusicCueSceneTarget(
                    kind: .staticScene,
                sourceID: preset.id,
                name: preset.name,
                detail: preset.fractalType.displayName,
                tags: preset.tags
                )
            }
        return animations + staticScenes
    }

    /// Targets eligible for cue progression in stable source order. The manual
    /// group is laid down first, followed by any enabled libraries; an id is
    /// retained only once so overlapping selections never duplicate a scene.
    private var musicCueEligibleTargets: [MusicCueSceneTarget] {
        MusicCueSceneGroupSequence.eligibleTargets(
            sources: musicCueSceneSources,
            availableTargets: musicCueGroupAvailableTargets,
            configuredGroupTargetIDs: musicCueSceneGroupTargetIDs
        )
    }

    var musicCueSceneGroupSummary: String {
        let count = musicCueEligibleTargets.count
        return count == 1 ? "1 scene" : "\(count) scenes"
    }

    var musicCueSceneSourceSummary: String {
        let names = MusicCueSceneSource.allCases
            .filter { musicCueSceneSources.contains($0) }
            .map(\.shortDisplayName)
        return names.isEmpty ? "No sources" : names.joined(separator: " + ")
    }

    var musicCueSceneSelectionWarning: String? {
        guard !musicCueSceneSources.isEmpty else {
            return "Choose at least one scene source."
        }
        guard musicCueEligibleTargets.count > 1 else {
            if musicCueSceneSources == Set([.configuredGroup]) {
                return "Choose at least two scenes in the configured group."
            }
            return "This source combination needs at least two available scenes."
        }
        return nil
    }

    func isMusicCueSceneSourceEnabled(_ source: MusicCueSceneSource) -> Bool {
        musicCueSceneSources.contains(source)
    }

    func setMusicCueSceneSource(_ source: MusicCueSceneSource, isEnabled: Bool) {
        var sources = musicCueSceneSources
        if isEnabled {
            sources.insert(source)
        } else {
            sources.remove(source)
        }
        musicCueSceneSources = sources
    }

    func isMusicCueTargetSelected(_ target: MusicCueSceneTarget) -> Bool {
        musicCueSceneGroupTargetIDs.contains(target.id)
    }

    func setMusicCueTarget(_ target: MusicCueSceneTarget, isSelected: Bool) {
        var identifiers = musicCueSceneGroupTargetIDs
        if isSelected {
            identifiers.insert(target.id)
        } else {
            identifiers.remove(target.id)
        }
        musicCueSceneGroupTargetIDs = identifiers
    }

    func selectMusicCueTargets(_ targets: [MusicCueSceneTarget]) {
        guard !targets.isEmpty else { return }
        var identifiers = musicCueSceneGroupTargetIDs
        identifiers.formUnion(targets.map(\.id))
        musicCueSceneGroupTargetIDs = identifiers
    }

    func clearMusicCueTargets(_ targets: [MusicCueSceneTarget]) {
        guard !targets.isEmpty else { return }
        var identifiers = musicCueSceneGroupTargetIDs
        identifiers.subtract(targets.map(\.id))
        musicCueSceneGroupTargetIDs = identifiers
    }

    func selectAllMusicCueTargets() {
        var identifiers = musicCueSceneGroupTargetIDs
        identifiers.formUnion(musicCueGroupAvailableTargets.map(\.id))
        musicCueSceneGroupTargetIDs = identifiers
    }

    func clearMusicCueSceneGroup() {
        musicCueSceneGroupTargetIDs = []
        lastMusicCueSceneTargetID = nil
    }

    @ObservationIgnored private var lastMusicCueSceneTargetID: String?
    @ObservationIgnored private var musicCueShuffleBag: [String] = []
    @ObservationIgnored private var musicCueSceneHistory: [String] = []
    @ObservationIgnored private var musicCueSceneHistoryIndex: Int = -1

    private func resetMusicCueSceneNavigation() {
        musicCueShuffleBag.removeAll(keepingCapacity: true)
        musicCueSceneHistory.removeAll(keepingCapacity: true)
        musicCueSceneHistoryIndex = -1
    }

    private var currentMusicCueSceneTargetID: String? {
        if let animationID = currentScene?.id {
            return MusicCueSceneTarget.storageID(kind: .animation, sourceID: animationID)
        }
        if let staticSceneID = musicCueCurrentStaticSceneIDProvider?() {
            return MusicCueSceneTarget.storageID(kind: .staticScene, sourceID: staticSceneID)
        }
        return lastMusicCueSceneTargetID
    }

    private var forwardHistoryMusicCueTargetID: String? {
        guard musicCueSceneTraversalMode != .ordered,
              let currentID = currentMusicCueSceneTargetID,
              musicCueSceneHistory.indices.contains(musicCueSceneHistoryIndex),
              musicCueSceneHistory[musicCueSceneHistoryIndex] == currentID else {
            return nil
        }
        let forwardIndex = musicCueSceneHistoryIndex + 1
        guard musicCueSceneHistory.indices.contains(forwardIndex) else { return nil }
        return musicCueSceneHistory[forwardIndex]
    }

    var nextMusicCueSceneName: String? {
        let candidates = musicCueEligibleTargets
        guard candidates.count > 1 else { return nil }

        switch musicCueSceneTraversalMode {
        case .ordered:
            guard let currentID = currentMusicCueSceneTargetID,
                  let currentIndex = candidates.firstIndex(where: { $0.id == currentID }) else {
                return candidates.first?.name
            }
            return candidates[(currentIndex + 1) % candidates.count].name

        case .shuffleBag:
            if let historyID = forwardHistoryMusicCueTargetID,
               let historyTarget = candidates.first(where: { $0.id == historyID }) {
                return historyTarget.name
            }
            if let shuffledID = musicCueShuffleBag.last,
               let shuffledTarget = candidates.first(where: { $0.id == shuffledID }) {
                return shuffledTarget.name
            }
            return "Shuffled scene"

        case .random:
            if let historyID = forwardHistoryMusicCueTargetID,
               let historyTarget = candidates.first(where: { $0.id == historyID }) {
                return historyTarget.name
            }
            return "Random scene"
        }
    }

    var canStepMusicCueSceneGroup: Bool {
        musicCueEligibleTargets.count > 1 && !isRecording
    }

    var canStepMusicCueSceneGroupBackward: Bool {
        guard canStepMusicCueSceneGroup else { return false }
        guard musicCueSceneTraversalMode != .ordered else { return true }
        guard let currentID = currentMusicCueSceneTargetID,
              musicCueSceneHistory.indices.contains(musicCueSceneHistoryIndex),
              musicCueSceneHistory[musicCueSceneHistoryIndex] == currentID else {
            return false
        }
        return musicCueSceneHistoryIndex > 0
    }

    var canAdvanceScenesOnMusicCue: Bool {
        musicCueSceneSwitchEnabled && canStepMusicCueSceneGroup
    }

    /// Receives the coherent audio snapshot published by `AudioHub`. The gate
    /// only opens for a threshold crossing, and `stepMusicCueSceneGroup(by:)`
    /// applies the selected source and traversal mechanisms for automatic and
    /// manual scene changes alike.
    func consumeMusicCue(_ snapshot: AudioFeatureSnapshot) {
        guard canStepMusicCueSceneGroup else {
            musicCueSceneSwitchGate.reset()
            return
        }
        guard musicCueSceneSwitchGate.consume(
            onset: snapshot.mixed.onset,
            isEnabled: musicCueSceneSwitchEnabled,
            isAudioActive: snapshot.isActive,
            threshold: musicCueThreshold,
            minimumInterval: musicCueMinimumInterval,
            at: snapshot.timestamp
        ) else {
            return
        }

        _ = stepMusicCueSceneGroup(by: 1)
    }

    /// Step through the active pool. This is shared by automatic music cues and
    /// the canvas left/right-arrow quick controls on macOS and iPadOS.
    @discardableResult
    func stepMusicCueSceneGroup(by step: Int) -> MusicCueSceneTarget? {
        guard !isRecording, step != 0 else { return nil }
        let candidates = musicCueEligibleTargets
        guard candidates.count > 1 else { return nil }

        let resolution: (target: MusicCueSceneTarget, historyIndex: Int?)?
        if musicCueSceneTraversalMode != .ordered,
           let historyResolution = musicCueHistoryResolution(
               for: step,
               candidates: candidates
           ) {
            resolution = historyResolution
        } else {
            guard step > 0 || musicCueSceneTraversalMode == .ordered,
                  let target = newMusicCueTarget(
                      for: step,
                      candidates: candidates
                  ) else {
                return nil
            }
            resolution = (target, nil)
        }

        guard let resolution,
              activateMusicCueSceneTarget(resolution.target) else {
            return nil
        }

        if let historyIndex = resolution.historyIndex {
            musicCueSceneHistoryIndex = historyIndex
        } else if musicCueSceneTraversalMode != .ordered {
            recordMusicCueSceneHistory(resolution.target.id)
        }
        lastMusicCueSceneTargetID = resolution.target.id
        return resolution.target
    }

    private func musicCueHistoryResolution(
        for step: Int,
        candidates: [MusicCueSceneTarget]
    ) -> (target: MusicCueSceneTarget, historyIndex: Int)? {
        guard let currentID = currentMusicCueSceneTargetID,
              musicCueSceneHistory.indices.contains(musicCueSceneHistoryIndex),
              musicCueSceneHistory[musicCueSceneHistoryIndex] == currentID else {
            return nil
        }

        let nextHistoryIndex = musicCueSceneHistoryIndex + (step > 0 ? 1 : -1)
        guard musicCueSceneHistory.indices.contains(nextHistoryIndex) else { return nil }
        let targetID = musicCueSceneHistory[nextHistoryIndex]
        guard let target = candidates.first(where: { $0.id == targetID }) else { return nil }
        return (target, nextHistoryIndex)
    }

    private func newMusicCueTarget(
        for step: Int,
        candidates: [MusicCueSceneTarget]
    ) -> MusicCueSceneTarget? {
        switch musicCueSceneTraversalMode {
        case .ordered:
            guard let nextIndex = MusicCueSceneGroupSequence.nextIndex(
                currentID: currentMusicCueSceneTargetID,
                candidateIDs: candidates.map(\.id),
                step: step
            ) else {
                return nil
            }
            return candidates[nextIndex]

        case .shuffleBag:
            return nextShuffledMusicCueTarget(from: candidates)

        case .random:
            let currentID = currentMusicCueSceneTargetID
            let candidateIDs = MusicCueSceneGroupSequence.nonRepeatingCandidateIDs(
                currentID: currentID,
                candidateIDs: candidates.map(\.id)
            )
            return candidates
                .filter { candidateIDs.contains($0.id) }
                .randomElement()
        }
    }

    private func nextShuffledMusicCueTarget(
        from candidates: [MusicCueSceneTarget]
    ) -> MusicCueSceneTarget? {
        let currentID = currentMusicCueSceneTargetID
        let validIDs = Set(candidates.map(\.id))
        musicCueShuffleBag.removeAll { identifier in
            !validIDs.contains(identifier) || identifier == currentID
        }

        if musicCueShuffleBag.isEmpty {
            musicCueShuffleBag = MusicCueSceneGroupSequence.nonRepeatingCandidateIDs(
                currentID: currentID,
                candidateIDs: candidates.map(\.id)
            ).shuffled()
        }

        guard let targetID = musicCueShuffleBag.popLast() else { return nil }
        return candidates.first(where: { $0.id == targetID })
    }

    private func recordMusicCueSceneHistory(_ targetID: String) {
        if musicCueSceneHistoryIndex >= 0,
           musicCueSceneHistoryIndex < musicCueSceneHistory.count - 1 {
            musicCueSceneHistory.removeSubrange((musicCueSceneHistoryIndex + 1)..<musicCueSceneHistory.count)
        }
        musicCueSceneHistory.append(targetID)
        musicCueSceneHistoryIndex = musicCueSceneHistory.count - 1
    }

    private func activateMusicCueSceneTarget(_ target: MusicCueSceneTarget) -> Bool {
        switch target.kind {
        case .animation:
            guard let nextScene = scenes.first(where: { $0.id == target.sourceID }) else { return false }
            let wasPlaying = playhead.state == .playing

            // Reuse the same RenderSettings transition used for static scene loads.
            // `currentScene` restarts active playback in its observer; when stopped,
            // start the newly selected scene explicitly after it is installed.
            renderSettings?.beginSceneTransitionSnapshot()
            currentScene = nextScene
            if !wasPlaying {
                play()
            }
            renderSettings?.commitSceneTransition()
            return true

        case .staticScene:
            guard let preset = musicCueStaticSceneProvider?().first(where: { $0.id == target.sourceID }),
                  let loadStaticScene = musicCueStaticSceneLoadHandler else {
                return false
            }
            // AppModel owns static-preset loading so custom formulas, gesture
            // overrides, and the existing eased scene-transition path stay intact.
            loadStaticScene(preset)
            return true
        }
    }

    /// Convenience entry point for an explicit forward cue or UI action.
    @discardableResult
    func advanceToNextSceneForMusicCue() -> MusicCueSceneTarget? {
        stepMusicCueSceneGroup(by: 1)
    }
    
    // ═══════════════════════════════════════════════════════════════════════════
    // PLAYBACK STATE
    // ═══════════════════════════════════════════════════════════════════════════
    
    /// Internal playhead — drives precise per-frame animation timing.
    /// Marked @ObservationIgnored so 90Hz writes don't trigger SwiftUI invalidation.
    @ObservationIgnored var playhead = AnimationPlayhead()
    
    /// Throttled snapshot of playhead for SwiftUI views (updated ~15Hz).
    /// Views should read this instead of `playhead` to avoid per-frame re-renders.
    var uiPlayhead = AnimationPlayhead()
    @ObservationIgnored private var uiThrottleCounter: Int = 0
    private static let uiThrottleInterval: Int = 6   // update every ~6 frames ≈ 15Hz at 90fps
    
    /// Global easing function for all transitions
    /// Default to .smooth for continuous motion through keyframes (no stopping)
    var easingFunction: EasingFunction = .smooth
    
    /// Playback speed multiplier (1.0 = normal, 2.0 = double speed, 0.5 = half speed)
    var playbackSpeed: Double = 1.0

    /// True when current playback should auto-stop once an attached song finishes.
    @ObservationIgnored private var stopWhenAttachedSongEnds = false
    @ObservationIgnored private var attachedSongFadeVelocityScale: Double = 1.0
    private let minimumAttachedSongFadeVelocityScale: Double = 0.05
    
    /// Whether animation is currently playing.
    /// Reads from observed `uiPlayhead` so SwiftUI correctly tracks state changes.
    var isPlaying: Bool {
        uiPlayhead.state == .playing
    }
    
    // ═══════════════════════════════════════════════════════════════════════════
    // LIVE SESSION RECORDING
    // ═══════════════════════════════════════════════════════════════════════════
    
    /// Whether a live session recording is currently capturing render settings.
    var isRecording: Bool = false
    
    /// Accumulated timestamped samples during recording.
    @ObservationIgnored private var recordingSamples: [(time: TimeInterval, keyframe: AnimationKeyframe)] = []
    
    /// When recording started (monotonic clock)
    @ObservationIgnored private var recordingStartTime: TimeInterval = 0
    
    /// Background task driving the sampling loop
    @ObservationIgnored private var recordingTask: Task<Void, Never>?

    @ObservationIgnored private var recordingFractalType: FractalModelType?

    /// Non-animated scene state is captured at record-start, not record-stop,
    /// so changing an animated lane during the take cannot accidentally become
    /// the baseline for the finished scene.
    @ObservationIgnored private var recordingBaseline: SceneState?
    @ObservationIgnored private var recordingEmbeddedFormula: EmbeddedFormula?
    
    /// Sample rate for live recording (samples per second).
    private static let recordingSampleRate: Double = 10.0

    // ═══════════════════════════════════════════════════════════════════════════
    // RENDER SETTINGS REFERENCE
    // ═══════════════════════════════════════════════════════════════════════════
    
    private weak var renderSettings: RenderSettings?

    @inline(__always)
    private func segmentDuration(for keyframes: [AnimationKeyframe], toIndex: Int) -> TimeInterval {
        let duration = toIndex == 0 ? keyframes[0].duration : keyframes[toIndex].duration
        return duration > 0 ? duration : Self.defaultSegmentDuration
    }
    
    /// Callback to prepare shader pipeline for specific iteration/step values
    /// Set this from AppModel to enable precompilation for animation keyframes
    var preparePipelineHandler: ((Int, Int) -> Void)?
    
    /// Callback to start playing the scene's attached song.
    /// Set from AppModel — receives the SongAttachment to play.
    var playSongHandler: ((SongAttachment) -> Void)?

    /// Callback to stop any scene-driven song playback.
    /// Set from AppModel.
    var stopSongHandler: (() -> Void)?
    
    // ═══════════════════════════════════════════════════════════════════════════
    // iCLOUD DROP-IN WATCHER
    // ═══════════════════════════════════════════════════════════════════════════

    /// Metadata query watching the iCloud Animations/ folder for new scene files.
    @ObservationIgnored private var iCloudQuery: NSMetadataQuery?
    /// The Animations/ folder URL currently being watched.
    @ObservationIgnored private var iCloudAnimDir: URL?
    @ObservationIgnored private var iCloudQueryObservers: [NSObjectProtocol] = []

    /// Start watching `animDir` (the iCloud Drive Animations/ subfolder) for new
    /// `.threshanim` / `.threshanimv` files. Idempotent — calling again with the
    /// same URL is a no-op; calling with a new URL restarts the query.
    func startWatchingiCloudAnimations(animDir: URL) {
        guard iCloudAnimDir != animDir else { return }
        stopWatchingiCloudAnimations()
        iCloudAnimDir = animDir

        // Do an immediate import pass for files already sitting in the folder.
        importScenesFromiCloud(animDir: animDir)

        // Then set up an NSMetadataQuery to catch files added later (including
        // those that are still downloading from the cloud).
        let query = NSMetadataQuery()
        // Scope Spotlight to the resolved Animations folder itself; using the
        // broad ubiquitous-documents scope can trigger sandboxed file-provider
        // permission noise for unrelated iCloud content on macOS.
        query.searchScopes = [animDir]
        // Restrict to files inside our Animations subfolder.
        query.predicate = NSPredicate(
            format: "%K BEGINSWITH %@ AND (%K ENDSWITH[c] '.threshanim' OR %K ENDSWITH[c] '.threshanimv')",
            NSMetadataItemPathKey, animDir.path,
            NSMetadataItemFSNameKey,
            NSMetadataItemFSNameKey
        )
        // File Provider can emit a burst of metadata events while iCloud is
        // hydrating the folder. Keep query gathering/notification delivery off
        // the main actor; only the debounced reload hop below touches observable
        // scene state.
        let queryQueue = OperationQueue()
        queryQueue.maxConcurrentOperationCount = 1
        queryQueue.qualityOfService = .utility
        query.operationQueue = queryQueue

        let finishObserver = NotificationCenter.default.addObserver(
            forName: .NSMetadataQueryDidFinishGathering,
            object: query,
            queue: .main
        ) { [weak self] _ in
                Task { @MainActor in
                    self?.handleiCloudQueryUpdate()
                }
        }
        let updateObserver = NotificationCenter.default.addObserver(
            forName: .NSMetadataQueryDidUpdate,
            object: query,
            queue: .main
        ) { [weak self] _ in
                Task { @MainActor in
                    self?.handleiCloudQueryUpdate()
                }
        }
        iCloudQueryObservers = [finishObserver, updateObserver]

        query.start()
        iCloudQuery = query
        print("☁️ Watching iCloud Animations folder: \(animDir.lastPathComponent)")
    }

    func stopWatchingiCloudAnimations() {
        if let query = iCloudQuery {
            query.stop()
            iCloudQuery = nil
        }
        for observer in iCloudQueryObservers {
            NotificationCenter.default.removeObserver(observer)
        }
        iCloudQueryObservers.removeAll()
        iCloudAnimDir = nil
    }

    private func handleiCloudQueryUpdate() {
        // The Animations/ folder is the source of truth — re-mirror it so files
        // added OR removed in iCloud Drive both reflect (the old additive import
        // could never reflect a delete).
        scheduleUserSceneReload(reason: "iCloud metadata")
    }

    /// Re-mirror the store's Animations/ folder into `userScenes`. Kept for the
    /// watcher's immediate first pass; delegates to `reloadUserScenesFromStore`.
    func importScenesFromiCloud(animDir: URL) {
        scheduleUserSceneReload(reason: "iCloud watcher start")
    }

    @discardableResult
    func importScene(from url: URL) -> AnimationScene? {
        do {
            return importScene(try decodeScene(from: url))
        } catch {
            print("❌ Failed to import scene from \(url.lastPathComponent): \(error)")
            return nil
        }
    }

    func decodeScene(from url: URL) throws -> AnimationScene {
        let data = try Data(contentsOf: url)
        return try SceneFileCodec.decode(AnimationScene.self, from: data, decoder: sceneDecoder)
    }

    @discardableResult
    func importScene(_ scene: AnimationScene) -> AnimationScene {
        if let existingUserIndex = userScenes.firstIndex(where: { $0.id == scene.id }) {
            userScenes[existingUserIndex] = scene
            saveScenes()
            return scene
        }

        if let existingScene = scenes.first(where: { $0.id == scene.id }) {
            return existingScene
        }

        userScenes.append(scene)
        saveScenes()
        return scene
    }

    // ═══════════════════════════════════════════════════════════════════════════
    // FILE STORAGE
    // ═══════════════════════════════════════════════════════════════════════════
    
    private let scenesFileName = "animation_scenes.json"
    
    private var scenesFileURL: URL {
        let documentsPath = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return documentsPath.appendingPathComponent(scenesFileName)
    }

    /// Timestamped backups of user scenes — always local, mode-independent safety
    /// net (mirrors PresetManager, under the shared Backups root).
    private var scenesBackupsDirectory: URL {
        let dir = StorageLocation.shared.backupsRoot.appendingPathComponent("Scenes", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private var lastSceneBackupAt: Date?
    private let sceneBackupInterval: TimeInterval = 60
    private let maxSceneBackupCount = 20

    private static let sceneBackupTimestampFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()

    /// Write a timestamped backup of the given scene data (throttled).
    private func writeSceneBackup(data: Data) {
        let now = Date()
        if let lastSceneBackupAt, now.timeIntervalSince(lastSceneBackupAt) < sceneBackupInterval {
            return
        }
        lastSceneBackupAt = now
        let stamp = Self.sceneBackupTimestampFormatter.string(from: now)
        let url = scenesBackupsDirectory.appendingPathComponent("scenes-\(stamp).json")
        do {
            try data.write(to: url, options: .atomic)
            pruneSceneBackups(keeping: maxSceneBackupCount)
        } catch {
            print("❌ Failed to write scenes backup: \(error)")
        }
    }

    /// Force an immediate backup of the CURRENT user scenes, bypassing the
    /// throttle. Call before any destructive replace (e.g. iCloud restore).
    func backupCurrentScenesNow() {
        guard !userScenes.isEmpty else { return }
        do {
            let data = try prettySceneEncoder.encode(userScenes)
            lastSceneBackupAt = nil // defeat the throttle for this safety snapshot
            writeSceneBackup(data: data)
        } catch {
            print("❌ Failed to write pre-restore scenes backup: \(error)")
        }
    }

    private func pruneSceneBackups(keeping count: Int) {
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: scenesBackupsDirectory,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: .skipsHiddenFiles
        ) else { return }
        let sorted = files.sorted { a, b in
            let da = (try? a.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let db = (try? b.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return da > db
        }
        for url in sorted.dropFirst(count) {
            try? FileManager.default.removeItem(at: url)
        }
    }


    // ═══════════════════════════════════════════════════════════════════════════
    // INITIALIZATION
    // ═══════════════════════════════════════════════════════════════════════════
    
    init(renderSettings: RenderSettings? = nil,
         loadBundledScenes: @escaping @Sendable () async -> BundledAnimationCollection = AnimationManager.loadBundledScenesOffMain) {
        self.renderSettings = renderSettings
        self.loadBundledScenes = loadBundledScenes
        renderSettings?.sceneTransitionStyle = sceneTransitionStyle
        renderSettings?.sceneTransitionDuration = Float(sceneTransitionDuration)
        loadScenes()
        rebuildScenes()
        // The store folder is the source of truth: reload user scenes when the
        // active root resolves (iCloud discovery) or the user switches storage mode.
        for name in [StorageLocation.rootResolvedNotification, StorageLocation.modeChangedNotification] {
            let observer = NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    self?.flushPendingRootWrites()
                    self?.loadScenes()
                }
            }
            storageObservers.append(observer)
        }
    }

    deinit {
        libraryLoadTask?.cancel()
        userSceneReloadTask?.cancel()
        storageObservers.forEach { NotificationCenter.default.removeObserver($0) }
    }

    nonisolated private static func loadBundledScenesOffMain() async -> BundledAnimationCollection {
        await Task.detached(priority: .utility) {
            BundledAnimationCollection(scenes: DefaultScenes.all())
        }.value
    }

    func waitForLibraryLoad() async { await libraryLoadTask?.value }

    // ═══════════════════════════════════════════════════════════════════════════
    // SCENE MANAGEMENT
    // ═══════════════════════════════════════════════════════════════════════════

    /// Capture the full scene-owned baseline. Presentation is user-owned and is
    /// intentionally excluded; Mixed is an explicit editor opt-in on the scene.
    private func captureSceneBaseline(from settings: RenderSettings) -> SceneState {
        SceneState(capturing: settings)
    }

    /// Mirror the baseline into the old flat animation fields. Current builds
    /// restore from `baseline`; populating these keeps new exports useful in
    /// older builds that do not know about SceneState yet.
    private func populateLegacySceneFields(_ scene: inout AnimationScene,
                                           from baseline: SceneState) {
        let gradient = baseline.color.gradientState
        scene.gradientPreset = gradient.gradientPreset
        scene.colorMappingMode = gradient.gradient.mappingMode
        scene.gradientRepeat = gradient.gradient.repeatCount
        scene.gradientOffset = gradient.gradient.offset
        scene.gradientSmoothing = gradient.gradient.smoothing
        scene.colorSchemeSaturation = baseline.color.colorSchemeSaturation
        scene.colorSchemeContrast = baseline.color.colorSchemeContrast
        scene.colorSchemeGamma = baseline.color.colorSchemeGamma
        scene.colorSchemeVibrance = baseline.color.colorSchemeVibrance
        scene.colorSchemeCurve = baseline.color.colorSchemeCurve
        scene.colorSchemeShadows = baseline.color.colorSchemeShadows
        scene.colorSchemeHighlights = baseline.color.colorSchemeHighlights
        scene.lightingSoftness = baseline.color.lightingSoftness
        scene.safetyBubbleEnabled = baseline.safetyBubble.enabled
        scene.safetyBubbleRadius = baseline.safetyBubble.radius
        scene.safetyBubbleShape = baseline.safetyBubble.shape
        scene.safetyBubbleBlend = baseline.safetyBubble.strength
        scene.spaceWarpOps = baseline.space.warpStack.isEmpty ? nil : baseline.space.warpStack
    }
    
    /// Create a new scene and add current settings as first keyframe
    func createScene(name: String) -> AnimationScene {
        guard let settings = renderSettings else {
            let scene = AnimationScene(name: name)
            userScenes.append(scene)
            saveScenes()
            return scene
        }
        
        var initialKeyframe = AnimationKeyframe(from: settings, name: "Start", duration: 0)
        initialKeyframe.duration = 0  // First keyframe is the starting point
        
        var scene = AnimationScene(name: name, initialKeyframe: initialKeyframe, fractalType: settings.fractalType)
        let baseline = captureSceneBaseline(from: settings)
        scene.baseline = baseline
        scene.embeddedFormula = AppModel.shared?.activeEmbeddedFormula
        populateLegacySceneFields(&scene, from: baseline)
        userScenes.append(scene)
        saveScenes()
        
        print("🎬 Created scene '\(name)' with initial keyframe")
        return scene
    }
    
    /// Delete a scene.
    /// Default scenes are hidden (not destroyed) — they can be restored.
    /// User scenes are permanently removed.
    func deleteScene(_ scene: AnimationScene) {
        if bundledSceneIDs.contains(scene.id) {
            // Hide the default; also discard any edited overlay
            withSceneRebuildBatch {
                hiddenDefaultSceneIDs.insert(scene.id)
                editedDefaultOverrides.removeValue(forKey: scene.id)
            }
            print("👁️‍🗨️ Hid default scene '\(scene.name)'")
        } else {
            userScenes.removeAll { $0.id == scene.id }
            pendingRootWrites.removeValue(forKey: scene.id)
            // Removing the file IS the deletion — under folder-as-truth that
            // removal is what propagates (iCloud syncs the delete to other devices).
            removeUserSceneFile(id: scene.id)
            saveScenes()
            print("🗑️ Deleted scene '\(scene.name)'")
        }
        
        if currentScene?.id == scene.id {
            currentScene = nil
            stop()
        }
    }
    
    /// Restore a previously hidden default scene
    func restoreDefaultScene(_ id: UUID) {
        hiddenDefaultSceneIDs.remove(id)
        print("♻️ Restored default scene")
    }
    
    /// Reset an edited default back to the built-in original
    func resetDefaultScene(_ id: UUID) {
        editedDefaultOverrides.removeValue(forKey: id)
        // If this scene is currently selected, update it to the original
        if currentScene?.id == id {
            currentScene = bundledScenes.first { $0.id == id }
        }
        print("🔄 Reset default scene to original")
    }
    
    /// Update a scene (after editing keyframes).
    /// For default scenes, saves an edited overlay that preserves the original underneath.
    func updateScene(_ scene: AnimationScene) {
        var updated = scene
        updated.tags = SceneTagging.normalized(updated.tags)
        updated.modifiedAt = Date()
        
        if bundledSceneIDs.contains(scene.id) {
            // Store as an edited overlay — the original stays intact
            editedDefaultOverrides[scene.id] = updated
            print("💾 Saved edited overlay for default scene '\(scene.name)'")
        } else if let index = userScenes.firstIndex(where: { $0.id == scene.id }) {
            userScenes[index] = updated
            saveScenes()
            print("💾 Updated scene '\(scene.name)'")
        }
        
        // Also update currentScene if it's the same
        if currentScene?.id == scene.id {
            currentScene = updated
            revalidatePlayheadAfterKeyframeMutation()
        }
    }
    
    /// Remove a keyframe from scene
    func removeKeyframe(at keyframeIndex: Int, from sceneID: UUID) {
        if bundledSceneIDs.contains(sceneID) {
            var overlay = editedDefaultOverrides[sceneID]
                ?? bundledScenes.first { $0.id == sceneID }
                ?? AnimationScene(name: "Unknown")
            overlay.removeKeyframe(at: keyframeIndex)
            editedDefaultOverrides[sceneID] = overlay
            if currentScene?.id == sceneID { currentScene = overlay }
        } else if let index = userScenes.firstIndex(where: { $0.id == sceneID }) {
            userScenes[index].removeKeyframe(at: keyframeIndex)
            if currentScene?.id == sceneID { currentScene = userScenes[index] }
            saveScenes()
        }
        revalidatePlayheadAfterKeyframeMutation()
    }

    /// Re-validate the playhead against the current scene's keyframe list
    /// after any keyframe mutation (delete/reorder/replace) on the playing
    /// scene: the stored segment index can fall out of bounds (crash on the
    /// next `update()` subscript) and `elapsedInSegment` may exceed the new
    /// segment duration. Clamp both.
    private func revalidatePlayheadAfterKeyframeMutation() {
        guard let scene = currentScene else { return }
        let count = scene.keyframes.count
        guard count >= 1 else {
            // No keyframes left to play.
            if playhead.state == .playing || playhead.state == .paused { stop() }
            return
        }
        if playhead.currentKeyframeIndex >= count || playhead.currentKeyframeIndex < 0 {
            playhead.currentKeyframeIndex = min(max(playhead.currentKeyframeIndex, 0), count - 1)
            // The segment we were interpolating through no longer exists.
            playhead.elapsedInSegment = 0
        }
    }
    
    // ═══════════════════════════════════════════════════════════════════════════
    // PLAYBACK CONTROLS
    // ═══════════════════════════════════════════════════════════════════════════
    
    /// Start playing the current scene
    func play() {
        guard !isRecording else {
            print("⚠️ Stop live recording before playback")
            return
        }

        guard currentScene != nil else {
            print("⚠️ No scene selected for playback")
            return
        }
        guard (currentScene?.keyframes.count ?? 0) >= 2 else {
            print("⚠️ Scene needs at least 2 keyframes to play")
            return
        }

        if let scene = currentScene, let settings = renderSettings,
           let surface = scene.baseline?.display.surfaceEffect,
           surface.customEffect != nil,
           !settings.hasPreparedShader(for: scene.embeddedFormula, surface: surface) {
            guard surfacePreparationTask == nil,
                  let appModel = AppModel.shared,
                  let prepare = appModel.prepareSurfaceEffectHandler else { return }
            surfacePreparationTask = Task { @MainActor [weak self] in
                guard let self else { return }
                defer { self.surfacePreparationTask = nil }
                do {
                    try await prepare(scene.embeddedFormula, surface)
                    guard !Task.isCancelled, self.currentScene?.id == scene.id,
                          self.currentScene?.baseline?.display.surfaceEffect == surface else { return }
                    self.play()
                } catch is CancellationError {} catch {
                    appModel.errorReporter.report(.preset(.importFailed("Failed to compile surface effect: \(error.localizedDescription)")))
                }
            }
            return
        }

        // Force the first keyframe to re-assert every effect (the caches gate the
        // persisting effect setters, so a stale cache would skip the initial write).
        resetKeyframeEffectCaches()

        let isResuming = playhead.state == .paused
        let isStartingFromBeginning = playhead.state == .stopped ||
            (playhead.currentKeyframeIndex == 0 && playhead.elapsedInSegment <= 0.0001)

        // Establish the initial direction before evaluating the first frame.
        // A pause preserves the entire segment, including a ping-pong return leg.
        if !isResuming {
            switch currentScene?.playbackMode ?? .forward {
            case .forward, .pingPong:
                playhead.isGoingForward = true
            case .reverse:
                playhead.currentKeyframeIndex = (currentScene?.keyframes.count ?? 2) - 1
                playhead.elapsedInSegment = 0
                playhead.isGoingForward = false
            }
        }
        
        if let settings = renderSettings {
            settings.withSceneReplacement {
                // Restore the complete scene baseline before pipeline precompilation:
                // fractal type is part of GeometryConfig and is baked into function
                // constants. The legacy flat fields remain compatibility overrides.
                if let settings = renderSettings, let scene = currentScene {
                    settings.withPersistenceSuppressed {
                        settings.selectFormulaShader(scene.embeddedFormula)
                        settings.clearAnimationManualOffsets()
                        settings.clearAudioPlaybackOffsets()
                        settings.setSpaceWarpAudioOffsets([:])
                        if isStartingFromBeginning {
                            settings.resetSceneAnimationPhases()
                        }

                        if let baseline = scene.baseline {
                            baseline.apply(to: settings, includePerformance: false, scope: .scene)
                            if let legacyWarpStack = scene.spaceWarpOps {
                                settings.spaceWarpStack = legacyWarpStack
                            }
                        } else {
                            // Backward-compatible authoritative baseline for animations
                            // authored before SceneState existed. Preserve destination
                            // comfort/hand settings unless the legacy animation explicitly
                            // opts into them below, while clearing every visual lane that
                            // otherwise could leak from the previously loaded scene.
                            let legacyFractalType = scene.fractalType ?? .mandelbox
                            var legacyBaseline = SceneState()
                            legacyBaseline.geometry.fractalType = legacyFractalType
                            legacyBaseline.geometry.formulaParams = legacyFractalType.defaultFormulaParams()
                            legacyBaseline.safetyBubble.enabled = false
                            legacyBaseline.handAttraction = settings.handAttractionConfig
                            legacyBaseline.apply(to: settings, includePerformance: false, scope: .scene)
                            settings.spaceWarpStack = scene.spaceWarpOps ?? []
                        }

                        let sceneFractalType: FractalModelType
                        if scene.embeddedFormula?.effectKind == .fractal {
                            sceneFractalType = .custom
                        } else {
                            sceneFractalType = scene.fractalType
                                ?? scene.baseline?.geometry.fractalType
                                ?? .mandelbox
                        }
                        if settings.fractalType != sceneFractalType {
                            settings.fractalType = sceneFractalType
                            print("🎬 Switched fractal type to \(sceneFractalType) for scene playback")
                        }
                    }
                }

                // Apply scene-level safety bubble / blend window settings
                if let settings = renderSettings, let scene = currentScene {
                    settings.withPersistenceSuppressed {
                        if isStartingFromBeginning,
                           let speedOverride = scene.playbackSpeedOverride {
                            playbackSpeed = max(0.1, min(4.0, speedOverride))
                        }

                        #if os(visionOS)
                        if let app = AppModel.shared {
                            app.applySceneImmersionPreference(isMixedScene: scene.mixedModeScene == true)
                        }
                        #endif

                        // Shared animations follow the same comfort contract as static
                        // scenes: they may opt the bubble on and author its shape, but a
                        // downloaded animation may not disable the user's active bubble.
                        if scene.safetyBubbleEnabled == true {
                            settings.safetyBubbleEnabled = true
                            if let radius = scene.safetyBubbleRadius {
                                settings.safetyBubbleRadius = radius
                            }
                            if let shape = scene.safetyBubbleShape {
                                settings.safetyBubbleShape = shape
                            }
                            if let blend = scene.safetyBubbleBlend {
                                settings.safetyBubbleBlend = blend
                            }
                        }

                        // ── Apply scene-level gradient / color settings ──────────
                        if let preset = scene.gradientPreset {
                            settings.applyGradientPreset(preset)
                            print("🎬 Restored gradient preset to \(preset) for scene playback")
                        }
                        if let mode = scene.colorMappingMode {
                            settings.colorMappingMode = mode
                        }
                        if let rep = scene.gradientRepeat {
                            settings.gradientRepeat = rep
                        }
                        if let off = scene.gradientOffset {
                            settings.gradientOffset = off
                        }
                        if let sm = scene.gradientSmoothing {
                            settings.gradientSmoothing = sm
                        }
                        if let sat = scene.colorSchemeSaturation {
                            settings.colorSchemeSaturation = sat
                        }
                        if let con = scene.colorSchemeContrast {
                            settings.colorSchemeContrast = con
                        }
                        if let gam = scene.colorSchemeGamma {
                            settings.colorSchemeGamma = gam
                        }
                        if let vib = scene.colorSchemeVibrance {
                            settings.colorSchemeVibrance = vib
                        }
                        if let cur = scene.colorSchemeCurve {
                            settings.colorSchemeCurve = cur
                        }
                        if let shd = scene.colorSchemeShadows {
                            settings.colorSchemeShadows = shd
                        }
                        if let hlt = scene.colorSchemeHighlights {
                            settings.colorSchemeHighlights = hlt
                        }
                        if let soft = scene.lightingSoftness {
                            settings.lightingSoftness = soft
                        }

                        // Apply the current playhead state immediately so first rendered
                        // frame does not momentarily show values from prior interaction.
                        if let keyframe = interpolatedKeyframeAtCurrentPlayhead(in: scene) {
                            applyKeyframe(keyframe)
                        }
                    }
                }

                // Publish the playback flag with its complete initial scene state.
                renderSettings?.isAnimationPlaying = true
            }
        }
        precompilePipelinesForCurrentScene()

        playhead.state = .playing
        uiPlayhead = playhead
        uiThrottleCounter = 0
        UsageAnalytics.shared.trackAnimationUsed()

        let hadAttachedSceneSong = stopWhenAttachedSongEnds
        stopWhenAttachedSongEnds = (currentScene?.attachedSong != nil)
        attachedSongFadeVelocityScale = 1.0
        
        // Auto-play attached song when scene starts
        if let song = currentScene?.attachedSong {
            playSongHandler?(song)
        } else if hadAttachedSceneSong {
            // Prevent audio carry-over from a previously selected music scene.
            stopSongHandler?()
        }
    }

    /// Fully clears active scene playback/selection and any scene-driven song.
    func clearCurrentSceneSelection() {
        let shouldStopSceneSong = stopWhenAttachedSongEnds || (currentScene?.attachedSong != nil)
        stop()
        currentScene = nil
        if shouldStopSceneSong {
            stopSongHandler?()
        }
    }

    /// Pause playback
    func pause() {
        playhead.state = .paused
        uiPlayhead = playhead
        attachedSongFadeVelocityScale = 1.0
        renderSettings?.isAnimationPlaying = false
        renderSettings?.commitAnimationOffsetsToTargets()
    }
    
    /// Stop playback and reset to beginning
    func stop() {
        surfacePreparationTask?.cancel()
        surfacePreparationTask = nil
        playhead.state = .stopped
        playhead.reset()
        uiPlayhead = playhead
        stopWhenAttachedSongEnds = false
        attachedSongFadeVelocityScale = 1.0
        renderSettings?.isAnimationPlaying = false
        renderSettings?.commitAnimationOffsetsToTargets()
    }

    /// Stop playback only when we are actively playing a song-attached scene.
    /// Returns true when a stop was performed.
    @discardableResult
    func stopIfAttachedSongFinished() -> Bool {
        guard playhead.state == .playing,
              stopWhenAttachedSongEnds,
              currentScene?.attachedSong != nil else {
            return false
        }

        stop()
        print("🎬 Stopped looping scene because attached song finished")
        return true
    }

    /// Adjust the animation's shape-stream velocity based on attached-song tail settings.
    /// Called from AppModel using live playback progress from the music subsystem.
    func updateAttachedSongFade(currentTime: TimeInterval,
                                duration: TimeInterval,
                                isSongPlaying: Bool) {
        guard playhead.state == .playing,
              stopWhenAttachedSongEnds,
              currentScene?.attachedSong != nil,
              isSongPlaying,
              duration > 0 else {
            attachedSongFadeVelocityScale = 1.0
            return
        }

        guard let scene = currentScene else {
            attachedSongFadeVelocityScale = 1.0
            return
        }

        let fadeDuration = max(0.0, scene.songFadeOutDuration ?? 0.0)
        let fadeOffset = max(0.0, scene.songFadeOutOffset ?? 0.0)

        if fadeDuration <= 0.0 && fadeOffset <= 0.0 {
            attachedSongFadeVelocityScale = 1.0
            return
        }

        let remaining = max(0.0, duration - max(0.0, currentTime))
        let fadeStartRemaining = fadeOffset + fadeDuration

        if remaining > fadeStartRemaining {
            attachedSongFadeVelocityScale = 1.0
            return
        }

        if remaining <= fadeOffset {
            attachedSongFadeVelocityScale = minimumAttachedSongFadeVelocityScale
            return
        }

        let normalized = (fadeStartRemaining - remaining) / max(0.001, fadeDuration)
        let clamped = normalized.clamped(to: 0.0...1.0)
        let eased = clamped * clamped * (3.0 - 2.0 * clamped) // smoothstep
        attachedSongFadeVelocityScale = 1.0 - (1.0 - minimumAttachedSongFadeVelocityScale) * eased
    }
    
    /// Toggle play/pause
    func togglePlayPause() {
        if isPlaying {
            pause()
        } else {
            play()
        }
    }
    
    /// Jump to a specific keyframe
    func jumpToKeyframe(_ index: Int) {
        guard let scene = currentScene,
              scene.keyframes.indices.contains(index) else { return }
        
        playhead.currentKeyframeIndex = index
        playhead.elapsedInSegment = 0
        uiPlayhead = playhead
        
        // Apply the keyframe immediately
        applyKeyframe(scene.keyframes[index])
    }
    
    /// Precompile shader pipelines for all keyframes in the current scene.
    /// This ensures smooth playback by compiling all needed pipelines ahead of time.
    private func precompilePipelinesForCurrentScene() {
        guard let scene = currentScene,
              let handler = preparePipelineHandler else { return }
        
        // Collect unique iteration/step combinations from all keyframes
        var compiledConfigs = Set<String>()
        
        for keyframe in scene.keyframes {
            let configKey = "\(keyframe.baseFractalIterations)_\(keyframe.baseMaxRaySteps)"
            
            // Skip if already compiled in this batch
            guard !compiledConfigs.contains(configKey) else { continue }
            compiledConfigs.insert(configKey)
            
            // Trigger pipeline compilation via the handler
            handler(keyframe.baseFractalIterations, keyframe.baseMaxRaySteps)
        }
        
        if !compiledConfigs.isEmpty {
            print("🔧 [Animation] Precompiled pipelines for \(compiledConfigs.count) unique configs in scene '\(scene.name)'")
        }
    }
    
    // ═══════════════════════════════════════════════════════════════════════════
    // ANIMATION UPDATE (called every frame)
    // ═══════════════════════════════════════════════════════════════════════════

    /// Outcome of advancing the playhead from one keyframe segment to the next.
    private enum SegmentAdvance {
        case next(toIndex: Int, goingForward: Bool)
        case stop
    }

    /// Pure direction/boundary logic shared by the initial segment resolve and the
    /// carry-over loop in `update(deltaTime:)`: given the current segment origin and
    /// direction it returns the next target keyframe (handling loop / ping-pong
    /// bounce) or `.stop` when a non-looping animation runs off the end. Extracted so
    /// the two call sites can never drift apart.
    private enum SegmentAdvancer {
        static func advance(fromIndex: Int,
                            goingForward: Bool,
                            mode: AnimationPlaybackMode,
                            isLooping: Bool,
                            keyframeCount: Int) -> SegmentAdvance {
            if goingForward {
                var toIndex = fromIndex + 1
                if toIndex >= keyframeCount {
                    switch mode {
                    case .forward:
                        if isLooping { toIndex = 0 } else { return .stop }
                    case .pingPong:
                        // Bounce: reverse direction, go back one step.
                        toIndex = fromIndex - 1
                        if toIndex < 0 { return .stop }   // only the 2-keyframe edge case
                        return .next(toIndex: toIndex, goingForward: false)
                    case .reverse:
                        break  // unreachable: reverse mode never goes forward
                    }
                }
                return .next(toIndex: toIndex, goingForward: true)
            } else {
                var toIndex = fromIndex - 1
                if toIndex < 0 {
                    switch mode {
                    case .reverse:
                        if isLooping { toIndex = keyframeCount - 1 } else { return .stop }
                    case .pingPong:
                        // Bounce: forward again.
                        toIndex = fromIndex + 1
                        if toIndex >= keyframeCount { return .stop }
                        return .next(toIndex: toIndex, goingForward: true)
                    case .forward:
                        break  // unreachable: forward mode never goes backward
                    }
                }
                return .next(toIndex: toIndex, goingForward: false)
            }
        }
    }

    /// Update animation state. Call this every frame with delta time.
    /// - Parameter deltaTime: Time since last frame in seconds
    func update(deltaTime: TimeInterval) {
        guard playhead.state == .playing,
              let scene = currentScene,
              scene.keyframes.count >= 2 else { return }
        let keyframes = scene.keyframes
        let keyframeCount = keyframes.count
        let mode = scene.playbackMode

        // Advance time. Attached-song fade can temporarily damp velocity near track end.
        let activityFactor = Double(renderSettings?.animationActivityFactor ?? 1.0)
        let effectivePlaybackVelocity = playbackSpeed * attachedSongFadeVelocityScale * activityFactor
        playhead.elapsedInSegment += deltaTime * effectivePlaybackVelocity

        // Resolve the current segment (from → to) based on playback mode.
        // `fromIndex` is the keyframe we started the segment at.
        // `toIndex`   = the keyframe we are interpolating toward.
        // The stored playhead index can point past the end of the list after a
        // keyframe delete/reorder while playing (e.g. the keyframe list is
        // edited during looping playback) — clamp it instead of crashing on
        // the subscript below.
        var fromIndex = min(max(playhead.currentKeyframeIndex, 0), keyframeCount - 1)
        if fromIndex != playhead.currentKeyframeIndex {
            // The segment we were in no longer exists: restart it at the
            // clamped keyframe rather than carrying a stale elapsed time.
            playhead.currentKeyframeIndex = fromIndex
            playhead.elapsedInSegment = 0
        }
        var toIndex: Int
        var goingForward = mode == .forward ? true : (mode == .reverse ? false : playhead.isGoingForward)

        switch SegmentAdvancer.advance(fromIndex: fromIndex, goingForward: goingForward,
                                       mode: mode, isLooping: scene.isLooping, keyframeCount: keyframeCount) {
        case .stop:
            stop(); return
        case .next(let nextTo, let nextForward):
            toIndex = nextTo
            goingForward = nextForward
            playhead.isGoingForward = nextForward
        }

        // The segment duration is keyed to the destination keyframe (same as forward mode).
        // For reverse segments we use the from-index's duration so timing is symmetric.
        var fromKeyframe = keyframes[fromIndex]
        var toKeyframe   = keyframes[toIndex]
        // Use the later keyframe's duration for the segment regardless of direction.
        let durationIndex = max(fromIndex, toIndex)
        var actualDuration = segmentDuration(for: keyframes, toIndex: durationIndex)

        // Check if current segment is complete — advance and carry over excess time
        while playhead.elapsedInSegment >= actualDuration {
            playhead.elapsedInSegment -= actualDuration
            playhead.currentKeyframeIndex = toIndex
            fromIndex = toIndex

            switch SegmentAdvancer.advance(fromIndex: fromIndex, goingForward: goingForward,
                                           mode: mode, isLooping: scene.isLooping, keyframeCount: keyframeCount) {
            case .stop:
                stop(); return
            case .next(let nextTo, let nextForward):
                toIndex = nextTo
                goingForward = nextForward
                playhead.isGoingForward = nextForward
            }

            fromKeyframe  = keyframes[fromIndex]
            toKeyframe    = keyframes[toIndex]
            let durIdx    = max(fromIndex, toIndex)
            actualDuration = segmentDuration(for: keyframes, toIndex: durIdx)
        }

        // Calculate progress through current segment (0 to 1)
        let rawProgress = Float(playhead.elapsedInSegment / actualDuration)

        // Interpolate using the appropriate method
        let interpolated: AnimationKeyframe

        // Easing is always the per-keyframe easingType; the global easingFunction
        // only feeds the spline-gate OR condition below (it can promote a .bezier
        // keyframe to spline interpolation), never replacing effectiveEasing.
        let effectiveEasing = toKeyframe.easingType

        if effectiveEasing.usesSplineInterpolation || (easingFunction.usesSplineInterpolation && effectiveEasing == .bezier) {
            interpolated = CatmullRomSpline.interpolateKeyframes(
                keyframes,
                fromIndex: fromIndex,
                toIndex: toIndex,
                t: rawProgress,
                isLooping: scene.isLooping
            )
        } else if effectiveEasing.usesBezierHandles {
            let easedProgress = CubicBezier.evaluate(rawProgress, handle: toKeyframe.bezierHandle)
            interpolated = fromKeyframe.interpolated(to: toKeyframe, t: easedProgress)
        } else {
            let easedProgress = effectiveEasing.apply(rawProgress)
            interpolated = fromKeyframe.interpolated(to: toKeyframe, t: easedProgress)
        }

        applyKeyframe(interpolated)

        // Throttle UI playhead updates to ~15Hz to avoid per-frame SwiftUI invalidation
        uiThrottleCounter += 1
        if uiThrottleCounter >= Self.uiThrottleInterval {
            uiThrottleCounter = 0
            uiPlayhead = playhead
        }
    }

    // Last scene-keyframe effect structs actually written through the persisting setters.
    // The effect setters flip the lighting preset to .custom and persist to disk, so we
    // only call them when the scene's keyframe value changes — NOT every frame. Music
    // modulation is layered on afterwards via the non-persisting audioModulate* setters,
    // so these caches must compare the raw keyframe value, not the live (modulated) value.
    private var lastKeyframeGlow: GlowEffect?
    private var lastKeyframeBloom: BloomEffect?
    private var lastKeyframeFog: FogEffect?
    private var lastKeyframeHue: HueRotationEffect?
    private var lastKeyframeSaturation: Float?

    /// Reset the per-effect keyframe caches so the next `applyKeyframe` re-asserts the
    /// scene's effect values (call when playback starts/stops or the scene changes).
    private func resetKeyframeEffectCaches() {
        lastKeyframeGlow = nil
        lastKeyframeBloom = nil
        lastKeyframeFog = nil
        lastKeyframeHue = nil
        lastKeyframeSaturation = nil
    }

    /// Apply a keyframe's values to render settings
    /// During playback, we set IMMEDIATE values (bypassing smoothing) for responsive animation.
    /// Targets are also updated so hand gestures can blend in when animation stops.
    private func applyKeyframe(_ keyframe: AnimationKeyframe) {
        guard let settings = renderSettings else { return }
        settings.withPersistenceSuppressed {
            applyKeyframeWithoutPersistence(keyframe, to: settings)
        }
    }

    /// Inner hot path. The caller establishes the scene-mutation boundary once
    /// so effect setters cannot rewrite device/user preference blobs.
    ///
    /// Split into two halves:
    /// 1. Change-gated writes stay ordinary setters — they fire once per
    ///    keyframe change (guarded by the lastKeyframe* caches / != checks)
    ///    and carry persistence and preset side effects.
    /// 2. The ~45 unconditional per-frame writes go through one batched
    ///    settings lock (`applyAnimationKeyframeBatch`) instead of ~45
    ///    individual acquisitions at 90 Hz. The gated struct writes run
    ///    FIRST so the batch's per-frame modulated values land on top,
    ///    matching the original statement order.
    private func applyKeyframeWithoutPersistence(_ keyframe: AnimationKeyframe,
                                                 to settings: RenderSettings) {
          if let lightingMode = keyframe.lightingMode,
              settings.lightingMode != lightingMode {
            settings.lightingMode = lightingMode
        }
          if let lightingPreset = keyframe.lightingPreset,
              settings.lightingPreset != lightingPreset {
            settings.lightingPreset = lightingPreset
        }
        // Hue / Glow / Bloom / Fog / Saturation: write the full effect struct
        // (which persists + flips the lighting preset to .custom) only when
        // the scene's keyframe changes; the batch below layers gesture +
        // music offsets onto the live value every frame without persisting.
        // Comparing against the cached raw keyframe (not the live, modulated
        // value) keeps the expensive persisting write from firing once music
        // is active.
        if let hueRotationEffect = keyframe.hueRotationEffect {
            if lastKeyframeHue != hueRotationEffect {
                lastKeyframeHue = hueRotationEffect
                settings.hueRotationEffect = hueRotationEffect
            }
        } else {
            lastKeyframeHue = nil
        }
          if let pulseEffect = keyframe.pulseEffect,
              settings.pulseEffect != pulseEffect {
            settings.pulseEffect = pulseEffect
        }
        if let glowEffect = keyframe.glowEffect {
            if lastKeyframeGlow != glowEffect {
                lastKeyframeGlow = glowEffect
                settings.glowEffect = glowEffect
            }
        } else {
            lastKeyframeGlow = nil
        }
        if let bloomEffect = keyframe.bloomEffect {
            if lastKeyframeBloom != bloomEffect {
                lastKeyframeBloom = bloomEffect
                settings.bloomEffect = bloomEffect
            }
        } else {
            lastKeyframeBloom = nil
        }
        if let fogEffect = keyframe.fogEffect {
            if lastKeyframeFog != fogEffect {
                lastKeyframeFog = fogEffect
                settings.fogEffect = fogEffect
            }
        } else {
            lastKeyframeFog = nil
        }
          if let gradientCycleEffect = keyframe.gradientCycleEffect,
              settings.gradientCycleEffect != gradientCycleEffect {
            settings.gradientCycleEffect = gradientCycleEffect
        }

        // ── Per-keyframe color overrides ─────────────────────────────────
        if let preset = keyframe.gradientPreset,
           settings.gradientPreset != preset {
            settings.applyGradientPreset(preset)
        }
        if let mode = keyframe.colorMappingMode {
            settings.colorMappingMode = mode
        }
        if let rep = keyframe.gradientRepeat {
            settings.gradientRepeat = rep
        }
        if let off = keyframe.gradientOffset {
            settings.gradientOffset = off
        }
        if let sm = keyframe.gradientSmoothing {
            settings.gradientSmoothing = sm
        }
        if let sat = keyframe.colorSchemeSaturation {
            if lastKeyframeSaturation != sat {
                lastKeyframeSaturation = sat
                settings.colorSchemeSaturation = max(0.0, min(3.0, sat))
            }
        } else {
            lastKeyframeSaturation = nil
        }
        if let con = keyframe.colorSchemeContrast {
            settings.colorSchemeContrast = con
        }
        if let gam = keyframe.colorSchemeGamma {
            settings.colorSchemeGamma = gam
        }
        if let vib = keyframe.colorSchemeVibrance {
            settings.colorSchemeVibrance = vib
        }
        if let cur = keyframe.colorSchemeCurve {
            settings.colorSchemeCurve = cur
        }
        if let shd = keyframe.colorSchemeShadows {
            settings.colorSchemeShadows = shd
        }
        if let hlt = keyframe.colorSchemeHighlights {
            settings.colorSchemeHighlights = hlt
        }
        if let soft = keyframe.lightingSoftness {
            settings.lightingSoftness = soft
        }

        let resolvedMusicConfig = keyframe.musicReactiveConfig ?? AudioReactiveConfig()
        if settings.audioReactiveConfig != resolvedMusicConfig {
            settings.audioReactiveConfig = resolvedMusicConfig
        }

        // Legacy "mandelboxSphereProjection" scenes fold into base `.mandelbox` +
        // the Space-tab Sphere Projection. The old MSP type read projection
        // blend/radius from formula params[4]/[5] and always projected; reproduce
        // that every frame so animated projection radius/blend tracks the
        // interpolated keyframe (e.g. Kaleidoscope animates params[5]).
        let legacyMSP = currentScene?.legacyMandelboxSphereProjection == true
        let mspParams: (blend: Float, radius: Float)? = {
            guard legacyMSP, let vals = keyframe.formulaParamValues, vals.count > 5 else { return nil }
            return (vals[4], vals[5])
        }()

        settings.applyAnimationKeyframeBatch(.init(
            minDistance: keyframe.minDistance,
            foldingLimit: keyframe.foldingLimit,
            sphereRadius: keyframe.sphereRadius,
            fractalScale: keyframe.fractalScale,
            scale: keyframe.scale,
            position: keyframe.position,
            detailScale: keyframe.detailScale,
            worldRotation: keyframe.worldRotation,
            // Iteration budget: skip when the user has manually overridden it
            // for this scene. The override is cleared on every scene switch so
            // the scene's saved budget restores on first run.
            baseFractalIterations: userIterationBudgetOverride ? nil : keyframe.baseFractalIterations,
            baseMaxRaySteps: userIterationBudgetOverride ? nil : keyframe.baseMaxRaySteps,
            formulaParamValues: keyframe.formulaParamValues,
            legacyProjectionBlend: mspParams?.blend,
            legacyProjectionRadius: mspParams?.radius,
            hueSpeedBase: keyframe.hueRotationEffect?.speed,
            glowIntensityBase: keyframe.glowEffect?.intensity,
            bloomStrengthBase: keyframe.bloomEffect?.strength,
            fogIntensityBase: keyframe.fogEffect?.intensity,
            saturationBase: keyframe.colorSchemeSaturation
        ))
    }

    /// Returns the keyframe state corresponding to the current playhead time.
    /// Does not mutate playhead time/index.
    private func interpolatedKeyframeAtCurrentPlayhead(in scene: AnimationScene) -> AnimationKeyframe? {
        let keyframes = scene.keyframes
        guard keyframes.count >= 1 else { return nil }
        guard keyframes.count >= 2 else { return keyframes[0] }

        let keyframeCount = keyframes.count
        let fromIndex = min(max(playhead.currentKeyframeIndex, 0), keyframeCount - 1)
        let goingForward = scene.playbackMode == .forward ? true
            : (scene.playbackMode == .reverse ? false : playhead.isGoingForward)
        let toIndex: Int
        switch SegmentAdvancer.advance(fromIndex: fromIndex, goingForward: goingForward,
                                       mode: scene.playbackMode, isLooping: scene.isLooping,
                                       keyframeCount: keyframeCount) {
        case .stop: return keyframes[fromIndex]
        case .next(let next, _): toIndex = next
        }

        let segmentDuration = segmentDuration(for: keyframes, toIndex: max(fromIndex, toIndex))
        let rawProgress: Float
        if segmentDuration > 0 {
            rawProgress = Float(min(max(playhead.elapsedInSegment / segmentDuration, 0.0), 1.0))
        } else {
            rawProgress = 1.0
        }

        let fromKeyframe = keyframes[fromIndex]
        let toKeyframe = keyframes[toIndex]

        // Easing is always the per-keyframe easingType; the global easingFunction
        // only feeds the spline-gate OR condition below (it can promote a .bezier
        // keyframe to spline interpolation), never replacing effectiveEasing.
        let effectiveEasing = toKeyframe.easingType
        if effectiveEasing.usesSplineInterpolation || (easingFunction.usesSplineInterpolation && effectiveEasing == .bezier) {
            return CatmullRomSpline.interpolateKeyframes(
                keyframes,
                fromIndex: fromIndex,
                toIndex: toIndex,
                t: rawProgress,
                isLooping: scene.isLooping
            )
        }

        if effectiveEasing.usesBezierHandles {
            let easedProgress = CubicBezier.evaluate(rawProgress, handle: toKeyframe.bezierHandle)
            return fromKeyframe.interpolated(to: toKeyframe, t: easedProgress)
        }

        let easedProgress = effectiveEasing.apply(rawProgress)
        return fromKeyframe.interpolated(to: toKeyframe, t: easedProgress)
    }
    
    // ═══════════════════════════════════════════════════════════════════════════
    // PERSISTENCE
    // ═══════════════════════════════════════════════════════════════════════════
    
    private struct StoredAnimationOverrides: @unchecked Sendable {
        let hiddenIDs: Set<UUID>
        let overrides: [UUID: AnimationScene]
    }

    private func loadScenes() {
        userSceneReloadGeneration &+= 1
        userSceneReloadTask?.cancel()
        libraryLoadGeneration &+= 1
        let generation = libraryLoadGeneration
        libraryLoadTask?.cancel()
        loadingStatus = .init(title: "Loading animations…")
        let loader = loadBundledScenes
        let root = storeRoot
        let legacyURL = scenesFileURL
        let hiddenRevision = hiddenDefaultsRevision
        let overridesRevision = defaultOverridesRevision
        let hadPendingHiddenSave = pendingSaveHidden
        let hadPendingOverridesSave = pendingSaveOverrides
        libraryLoadTask = Task { [weak self] in
            let bundled = await loader()
            let stored = await Task.detached(priority: .utility) {
                let decoder = JSONDecoder()
                decoder.dateDecodingStrategy = .iso8601
                let ids = UserDefaults.standard.stringArray(forKey: "hiddenDefaultSceneIDs") ?? []
                let overrides = UserDefaults.standard.data(forKey: "editedDefaultOverrides")
                    .flatMap { try? decoder.decode([AnimationScene].self, from: $0) } ?? []
                if let root {
                    Self.migrateLegacyUserScenes(root: root, legacyURL: legacyURL,
                                                defaultIDs: Set(bundled.scenes.map(\.id)))
                }
                return StoredAnimationOverrides(
                    hiddenIDs: Set(ids.compactMap(UUID.init(uuidString:))),
                    overrides: Dictionary(overrides.map { ($0.id, $0) }, uniquingKeysWith: { _, new in new })
                )
            }.value
            guard !Task.isCancelled, let self, generation == libraryLoadGeneration,
                  root == storeRoot else { return }
            bundledScenes = bundled.scenes
            bundledSceneIDs = Set(bundled.scenes.map(\.id))
            withSceneRebuildBatch {
                // A user may edit defaults while a root-switch load is running.
                // Never replace those newer changes with the disk snapshot.
                if hiddenDefaultsRevision == hiddenRevision, !hadPendingHiddenSave {
                    hiddenDefaultSceneIDs = stored.hiddenIDs
                }
                if defaultOverridesRevision == overridesRevision, !hadPendingOverridesSave {
                    editedDefaultOverrides = stored.overrides
                }
                sceneInputsDidChange()
            }
            libraryLoadTask = nil
            scheduleUserSceneReload(reason: "manager load", immediate: true)
        }
    }

    /// Mirror `userScenes` into the store's Animations/ folder in a single pass:
    /// one directory scan, remove stale renamed copies, write each current scene.
    /// Also drops a throttled whole-set backup snapshot (the safety net). Default
    /// files in the folder are left untouched.
    ///
    /// Deletions are NOT inferred here by diffing the folder against `userScenes`.
    /// That was a cross-device data-loss trap: `scanUserScenes` skips not-yet-
    /// downloaded iCloud files, so a scene another device just added (still a
    /// dataless placeholder at reload, then materialized moments later) would be
    /// absent from the in-memory list and get deleted from the shared folder on
    /// the next routine edit — propagating the delete to every device. A real
    /// deletion removes its file at the delete site (`removeUserSceneFile`) or via
    /// `replaceUserScenes`, both of which only ever drop ids the app already knew.
    private func saveScenes() {
        if storeRoot == nil {
            for scene in userScenes { pendingRootWrites[scene.id] = scene }
        } else {
            let written = writeUserSceneFiles(userScenes)
            for id in written {
                pendingRootWrites.removeValue(forKey: id)
            }
        }
        if let data = try? prettySceneEncoder.encode(userScenes) { writeSceneBackup(data: data) }
        print("💾 Saved \(userScenes.count) user scenes")
    }

    private func flushPendingRootWrites() {
        guard storeRoot != nil, !pendingRootWrites.isEmpty else { return }
        let written = writeUserSceneFiles(Array(pendingRootWrites.values))
        for id in written {
            pendingRootWrites.removeValue(forKey: id)
        }
    }

    /// Replace all user scenes with the given array and mirror into the folder.
    /// Files for ids the app is dropping (present in the current in-memory set,
    /// absent from the new one) are removed explicitly. We never infer deletions
    /// by diffing the folder — a not-yet-downloaded iCloud scene from another
    /// device is absent from memory yet must NOT be deleted, or the delete would
    /// propagate to every device.
    func replaceUserScenes(with scenes: [AnimationScene]) {
        let droppedIDs = Set(userScenes.map(\.id)).subtracting(scenes.map(\.id))
        invalidateUserSceneReloadForLocalMutation()
        removeUserSceneFiles(ids: droppedIDs)
        for id in droppedIDs { pendingRootWrites.removeValue(forKey: id) }
        userScenes = scenes
        saveScenes()
    }
    
    private func saveHiddenDefaults() {
        let ids = hiddenDefaultSceneIDs.map { $0.uuidString }
        UserDefaults.standard.set(ids, forKey: "hiddenDefaultSceneIDs")
    }
    
    private func saveOverrides() {
        do {
            let overrides = Array(editedDefaultOverrides.values)
            let data = try sceneEncoder.encode(overrides)
            UserDefaults.standard.set(data, forKey: "editedDefaultOverrides")
        } catch {
            print("❌ Failed to save default overrides: \(error)")
        }
    }
    
    /// Debounced flush — coalesces rapid didSet writes into a single save
    private func scheduleSaveFlush() {
        saveCoalesceTask?.cancel()
        saveCoalesceTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(100))
            guard !Task.isCancelled, let self else { return }
            self.flushPendingSavesNow()
        }
    }

    /// Immediate flush of any pending coalesced hidden-defaults/override
    /// writes. Called by the debounce AND at lifecycle checkpoints
    /// (`AppModel.saveLastState`) — a quit/kill inside the 100 ms coalesce
    /// window (or a visionOS SIGKILL teardown that never runs the `.inactive`
    /// scene phase) otherwise loses the edit.
    func flushPendingSavesNow() {
        saveCoalesceTask?.cancel()
        saveCoalesceTask = nil
        if pendingSaveHidden {
            pendingSaveHidden = false
            saveHiddenDefaults()
        }
        if pendingSaveOverrides {
            pendingSaveOverrides = false
            saveOverrides()
        }
    }
    
    /// Export a scene to a shareable file URL.
    /// Nonisolated: encode + write can take tens of ms — call it off the main
    /// actor (see `exportOffMain`).
    nonisolated static func exportSceneFile(_ scene: AnimationScene) -> URL? {
        let sanitizedName = PresetManager.sanitizedExportFileNameStem(scene.name)
        // One animation format regardless of an attached song (a trait, not a type).
        let format: ThresholdExportFormat = .animationScene
        let fileName = "\(sanitizedName).\(format.ext)"
        let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent(fileName)

        do {
            // `AnimationScene`'s encoder is synthesized, so the legacy reserved
            // visibility tag is re-emitted here for one-release back-compat.
            var exported = scene
            if let legacyTag = exported.platformVisibility?.legacyTag,
               !exported.tags.contains(where: { $0.caseInsensitiveCompare(legacyTag) == .orderedSame }) {
                exported.tags.insert(legacyTag, at: 0)
            }
            let data = try SceneFileCodec.encode(exported, encoder: makePrettySceneEncoder())
            try data.write(to: tempURL)
            return tempURL
        } catch {
            print("❌ Failed to export scene file: \(error)")
            return nil
        }
    }
    
    // ═══════════════════════════════════════════════════════════════════════════
    // LIVE SESSION RECORDING
    // ═══════════════════════════════════════════════════════════════════════════
    
    /// Start recording the live session. Samples RenderSettings until stopped.
    func startRecording() {
        guard renderSettings != nil else {
            print("⚠️ Cannot record — no render settings")
            return
        }

        guard !isRecording else { return }
        
        // Stop any playback
        if isPlaying { stop() }
        
        guard let settings = renderSettings else { return }

        recordingSamples = []
        recordingStartTime = CACurrentMediaTime()
        recordingFractalType = settings.fractalType
        recordingBaseline = captureSceneBaseline(from: settings)
        recordingEmbeddedFormula = AppModel.shared?.activeEmbeddedFormula
        isRecording = true
        UsageAnalytics.shared.trackRecordingUsed()
        
        print("🔴 Live session recording started")
        
        let interval = 1.0 / Self.recordingSampleRate
        recordingTask = Task { [weak self] in
            var nextSampleTime = CACurrentMediaTime()
            while !Task.isCancelled {
                guard let self, let settings = self.renderSettings else { return }
                
                let elapsed = CACurrentMediaTime() - self.recordingStartTime
                var sample = AnimationKeyframe(from: settings, name: "", duration: 0)
                sample.easingType = .linear
                sample.bezierHandle = .linear
                self.recordingSamples.append((time: elapsed, keyframe: sample))
                
                // Schedule next sample at fixed intervals to avoid drift
                nextSampleTime += interval
                let delay = max(0, nextSampleTime - CACurrentMediaTime())
                try? await Task.sleep(for: .milliseconds(Int(delay * 1000)))
            }
        }
    }
    
    /// Stop recording and convert samples into a new scene.
    /// Returns the created scene, or nil if recording was too short.
    @discardableResult
    func stopRecording() -> AnimationScene? {
        guard isRecording else { return nil }

        recordingTask?.cancel()
        recordingTask = nil
        isRecording = false
        
        let samples = recordingSamples
        recordingSamples = []
        let recordedFractalType = recordingFractalType
        recordingFractalType = nil
        let recordedBaseline = recordingBaseline
        recordingBaseline = nil
        let recordedEmbeddedFormula = recordingEmbeddedFormula
        recordingEmbeddedFormula = nil
        
        guard samples.count >= 2, let lastSample = samples.last else {
            print("⚠️ Live recording too short — need at least 2 samples")
            return nil
        }
        
        print("🔴 Live session recording stopped — \(samples.count) samples over \(String(format: "%.1f", lastSample.time))s")
        
        // Simplify: remove samples where nothing changed significantly
        let simplified = simplifySamples(samples)
        print("🔴 Simplified to \(simplified.count) keyframes")
        
        // Build keyframes with proper durations
        var keyframes: [AnimationKeyframe] = []
        for (i, sample) in simplified.enumerated() {
            var kf = sample.keyframe
            kf.name = i == 0 ? "Start" : "KF \(i + 1)"
            
            if i == 0 {
                kf.duration = 0
            } else {
                kf.duration = sample.time - simplified[i - 1].time
            }
            
            keyframes.append(kf)
        }
        
        // Create the scene
        var scene = AnimationScene(name: "Live Recording \(formattedTimestamp())")
        scene.keyframes = keyframes
        scene.isLooping = true
        scene.fractalType = recordedFractalType ?? renderSettings?.fractalType
        scene.baseline = recordedBaseline
        scene.embeddedFormula = recordedEmbeddedFormula
        if let recordedBaseline {
            populateLegacySceneFields(&scene, from: recordedBaseline)
        }
        
        // Legacy fallback for a recording begun before a baseline was available.
        if recordedBaseline == nil, let settings = renderSettings {
            scene.colorSchemeSaturation = settings.colorSchemeSaturation
            scene.colorSchemeContrast = settings.colorSchemeContrast
            scene.colorSchemeGamma = settings.colorSchemeGamma
            scene.colorSchemeVibrance = settings.colorSchemeVibrance
            scene.colorSchemeCurve = settings.colorSchemeCurve
            scene.colorSchemeShadows = settings.colorSchemeShadows
            scene.colorSchemeHighlights = settings.colorSchemeHighlights
            scene.lightingSoftness = settings.lightingSoftness
            scene.gradientPreset = settings.gradientPreset
            scene.colorMappingMode = settings.colorMappingMode
            scene.gradientRepeat = settings.gradientRepeat
            scene.gradientOffset = settings.gradientOffset
            scene.gradientSmoothing = settings.gradientSmoothing
        }
        
        userScenes.append(scene)
        saveScenes()
        currentScene = scene
        
        print("🎬 Created live recording '\(scene.name)' with \(keyframes.count) keyframes, duration \(String(format: "%.1f", scene.totalDuration))s")
        return scene
    }

    @discardableResult
    func toggleRecording() -> AnimationScene? {
        if isRecording {
            return stopRecording()
        }

        startRecording()
        return nil
    }
    
    /// Elapsed recording time for UI display
    var recordingElapsed: TimeInterval {
        guard isRecording else { return 0 }
        return CACurrentMediaTime() - recordingStartTime
    }
    
    /// Remove samples where parameters haven't changed enough to matter.
    /// Always keeps first and last sample.
    private func simplifySamples(_ samples: [(time: TimeInterval, keyframe: AnimationKeyframe)]) -> [(time: TimeInterval, keyframe: AnimationKeyframe)] {
        guard samples.count > 2 else { return samples }
        
        var result: [(time: TimeInterval, keyframe: AnimationKeyframe)] = [samples[0]]
        
        for i in 1..<(samples.count - 1) {
            let prev = result.last!.keyframe
            let curr = samples[i].keyframe
            
            // Check if any parameter changed significantly
            let positionDelta = simd_length(curr.position - prev.position)
            let baseScaleDelta = abs(curr.scale - prev.scale)
            let detailScaleDelta = abs(curr.detailScale - prev.detailScale)
            let rotDelta = abs(1.0 - abs(simd_dot(curr.worldRotation, prev.worldRotation)))
            let minDistDelta = abs(curr.minDistance - prev.minDistance)
            let foldDelta = abs(curr.foldingLimit - prev.foldingLimit)
            let sphereDelta = abs(curr.sphereRadius - prev.sphereRadius)
            let fracScaleDelta = abs(curr.fractalScale - prev.fractalScale)
            
            // Check formula params
            var formulaChanged = false
            if let pVals = prev.formulaParamValues, let cVals = curr.formulaParamValues, pVals.count == cVals.count {
                for j in 0..<pVals.count where abs(pVals[j] - cVals[j]) > 0.001 {
                    formulaChanged = true
                    break
                }
            } else if (prev.formulaParamValues == nil) != (curr.formulaParamValues == nil) {
                formulaChanged = true
            }
            
            let changed = positionDelta > 0.001
                || baseScaleDelta > 0.001
                || detailScaleDelta > 0.01
                || rotDelta > 0.0001
                || minDistDelta > 0.001
                || foldDelta > 0.001
                || sphereDelta > 0.001
                || fracScaleDelta > 0.001
                || formulaChanged
            
            if changed {
                result.append(samples[i])
            }
        }
        
        result.append(samples.last!)
        return result
    }
    
    private static let timestampFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.dateFormat = "HH-mm-ss"
        return f
    }()

    private func formattedTimestamp() -> String {
        return Self.timestampFormatter.string(from: Date())
    }
}
