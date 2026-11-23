//
//  PresetManager.swift
//  MetalProject
//
//  Created on January 11, 2026.
//

import SwiftUI
import Foundation

/// Carries decoded bundle presets from the utility worker to the main-actor
/// cache. The preset graph is immutable during this transfer.
private struct BundledPresetCollection: Sendable {
    let presets: [FractalPreset]
}

/// Single source of truth for Threshold's shareable file formats. The export
/// writers (PresetManager, AnimationManager, EmbeddedFormulaContainer) and the
/// export-tab format reference both read from here; the UTType declarations in
/// the platform Info.plists must mirror these extensions.
/// Three file types, three schemas, three folders. Music-reactivity and an
/// attached song are *traits inside the file*, not file types — so `.threshmp`
/// and `.threshanimv` are no longer written. They stay readable forever via
/// `legacyExtensions` (see CONTENT_MODEL_PROPOSAL.md §2.3).
enum ThresholdExportFormat: CaseIterable, Sendable {
    case scenePreset
    case animationScene
    case customFormula

    /// Canonical filename extension without the leading dot. This is the ONLY
    /// extension written on export.
    var ext: String {
        switch self {
        case .scenePreset: return "thresh"
        case .animationScene: return "threshanim"
        case .customFormula: return "threshfx"
        }
    }

    /// Extensions from earlier releases that still decode to this format.
    /// Read-compatibility only — never written.
    var legacyExtensions: [String] {
        switch self {
        case .scenePreset: return ["threshscene", "threshmp"]
        case .animationScene: return ["threshanimv"]
        case .customFormula: return []
        }
    }

    /// Canonical extension first, then legacy aliases — for directory scans,
    /// prune, decode, and UTI matching.
    var readableExtensions: [String] { [ext] + legacyExtensions }

    /// One-line description shown in the export tab's format reference.
    var summary: String {
        switch self {
        case .scenePreset: return "Scene (settings + optional audio mappings)"
        case .animationScene: return "Animation scene (keyframe sequence)"
        case .customFormula: return "Custom effect (standalone shader)"
        }
    }

    // MARK: - Routing

    /// Broad kind used to route imports and group extensions by payload.
    enum Category { case preset, animation, formula }

    var category: Category {
        switch self {
        case .scenePreset: return .preset
        case .animationScene: return .animation
        case .customFormula: return .formula
        }
    }

    /// Resolve a format from a filename extension (leading dot optional, any
    /// case). Accepts this build's canonical extensions and every legacy alias.
    /// Returns nil for anything Threshold doesn't recognise.
    init?(fileExtension: String) {
        var e = fileExtension.lowercased()
        if e.hasPrefix(".") { e.removeFirst() }
        guard let match = Self.allCases.first(where: { $0.readableExtensions.contains(e) }) else { return nil }
        self = match
    }

    /// Every extension belonging to a category (canonical + legacy) — for
    /// directory scans, prune, and decode.
    static func extensions(in category: Category) -> [String] {
        allCases.filter { $0.category == category }.flatMap(\.readableExtensions)
    }

    // MARK: - Presentation (import sheet / preset list)

    /// Human-facing name for the format.
    var displayName: String {
        switch self {
        case .scenePreset:     return "Threshold Scene"
        case .animationScene:  return "Animation"
        case .customFormula:   return "Custom Effect"
        }
    }

    /// SF Symbol representing the format.
    var iconName: String {
        switch self {
        case .scenePreset:     return "cube.transparent"
        case .animationScene:  return "film.stack"
        case .customFormula:   return "function"
        }
    }

    /// Accent colour used when presenting the format.
    var accentColor: Color {
        switch self {
        case .scenePreset:     return .purple
        case .animationScene:  return .green
        case .customFormula:   return .purple
        }
    }
}

/// Runs an export (JSON encode + temp-file write, tens of ms for large
/// presets) off the main actor and delivers the URL back on it for sheet
/// presentation — keeps the tap animation from hitching.
func exportOffMain(_ produce: @escaping @Sendable () -> URL?,
                   onReady: @escaping @MainActor (URL) -> Void) {
    Task.detached(priority: .userInitiated) {
        guard let url = produce() else { return }
        await onReady(url)
    }
}

/// Immediate disposition of a user-authored preset save.
enum PresetSaveResult: Equatable {
    case saved
    case queuedForStorage
    case failed(String)
}

/// File Provider-backed iCloud URLs do not always vend
/// `ubiquitousItemDownloadingStatus` on macOS. Treat an explicit downloaded
/// state as readable, and only probe an unknown-status placeholder when it is
/// small (or already has local allocation). Probes run off MainActor.
enum StorePlaceholderReadPolicy {
    static func requiresHydration(
        isUbiquitous: Bool,
        downloadStatus: URLUbiquitousItemDownloadingStatus?
    ) -> Bool {
        guard isUbiquitous else { return false }
        return downloadStatus != .current && downloadStatus != .downloaded
    }

    static func canProbeUnknownStatus(
        downloadStatus: URLUbiquitousItemDownloadingStatus?,
        fileSize: Int?,
        allocatedSize: Int?,
        maximumSize: Int
    ) -> Bool {
        guard downloadStatus == nil else { return false }
        if (allocatedSize ?? 0) > 0 { return true }
        guard let fileSize else { return false }
        return fileSize <= maximumSize
    }
}

/// Manages saving and loading of presets
@MainActor
@Observable
class PresetManager {
    private(set) var presets: [FractalPreset] = []
    private(set) var hiddenBundledSceneIDs: Set<UUID>
    private(set) var bundledCatalogLoaded = false
    private(set) var loadingStatus: LibraryLoadingStatus? = .init(title: "Loading built-in scenes…")
    @ObservationIgnored private var bundledLoadTask: Task<BundledPresetCollection, Never>?
    private static let hiddenBundledSceneIDsDefaultsKey = "Threshold.hiddenBundledSceneIDs"
    /// True only while a detached store scan is enumerating and decoding preset
    /// files. Debounce time and the idle metadata watcher are intentionally not
    /// included, so UI activity reflects work that is actually executing.
    private(set) var isIndexingPresetFiles = false
    private static var bundledPresetsCache: [FractalPreset]?
    nonisolated static let bundledCatalogMarkerFileName = ".seeded-bundled.json"
    /// Older releases wrote incremental catalog snapshots to separate markers.
    /// Discover those files by prefix so their recorded IDs can be folded into
    /// the automatic manifest without carrying a hard-coded catalog ledger.
    private nonisolated static let legacyBundledCatalogMarkerPrefix = ".seeded-official-scenes-"
    /// Existing installs seeded the original `w` asset with a near-max edge
    /// detector. Keep this correction independent from catalog seeding: it must
    /// update that exact bad payload without recreating a scene the user deleted.
    nonisolated static let wSceneEdgeDetectionFixMarkerFileName = ".migrated-w-edge-detection-v1.json"
    nonisolated static let wSceneID = UUID(uuidString: "35AB0B54-3FCB-4CB0-A7D2-D6F7FFDAD1D1")!
    private nonisolated static let legacyWSceneEdgeDetection = EdgeDetectionEffect(
        enabled: true,
        strength: 0.98378974,
        threshold: 0.10392282,
        softness: 0.043115318,
        windowRadius: 3
    )
    private var pendingSaveTask: Task<Void, Never>?
    private let saveDebounceNanoseconds: UInt64 = 250_000_000

    @ObservationIgnored private let documents = SceneDocumentStore<FractalPreset>()

    private typealias PresetScanRequest = LibraryScanRequest<FractalPreset>
    private typealias PresetScanResult = LibraryScanResult<FractalPreset>

    /// Bundle-backed display values for seeded files that are present in the
    /// active store but not readable yet. They never participate in persistence
    /// or cross-store merge decisions.
    private var bundledPlaceholderFallbacks: [FractalPreset] = []
    @ObservationIgnored private var presetReloadTask: Task<Void, Never>?
    @ObservationIgnored private var presetReloadGeneration: UInt64 = 0
    @ObservationIgnored private var activeScheduledScan: (root: URL, generation: UInt64)?
    @ObservationIgnored private var needsFollowupPresetScan = false
    @ObservationIgnored private var activePresetScanCount = 0
    @ObservationIgnored private var activeScanProgressToken: UUID?
    @ObservationIgnored private var failedPlaceholderProbeURLs: Set<URL> = []

    /// Saves made while iCloud/root discovery is unresolved. They are flushed
    /// before the first reload from that root so the folder-as-truth scan cannot
    /// discard an in-memory scene the user just created.
    @ObservationIgnored private var pendingRootWrites: [UUID: FractalPreset] = [:]
    /// Deletions queued while the active root is unresolved — without this a
    /// delete was a silent no-op and the next folder scan RESURRECTED the
    /// deleted scene from its still-present file.
    @ObservationIgnored private var pendingRootDeletions: Set<UUID> = []
    private static let presetReloadDebounce: Duration = .milliseconds(350)
    nonisolated static func sanitizedExportFileNameStem(_ name: String) -> String {
        LibraryFileNames.stem(name)
    }
    
    /// URL for the presets directory in the app's documents
    private var presetsDirectory: URL {
        let documentsPath = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let presetsPath = documentsPath.appendingPathComponent("FractalPresets", isDirectory: true)
        
        // Create directory if it doesn't exist
        if !FileManager.default.fileExists(atPath: presetsPath.path) {
            try? FileManager.default.createDirectory(at: presetsPath, withIntermediateDirectories: true)
        }
        
        return presetsPath
    }
    
    /// Legacy single-blob store (pre-folder). Migration SOURCE only.
    private var legacyPresetsFileURL: URL {
        presetsDirectory.appendingPathComponent("presets.json")
    }

    // MARK: - Folder store (source of truth)

    /// Active store root for the current mode (nil while iCloud is resolving).
    private var storeRoot: URL? { StorageLocation.shared.activeRoot }


    init() {
        let storedHiddenIDs = UserDefaults.standard.stringArray(forKey: Self.hiddenBundledSceneIDsDefaultsKey) ?? []
        hiddenBundledSceneIDs = Set(storedHiddenIDs.compactMap(UUID.init(uuidString:)))
        // Bundle enumeration and decoding can touch dozens of resources. Keep
        // it off the main actor so the first window and onboarding controls are
        // interactive while the catalog warms up.
        if storeRoot != nil {
            // Register startup in the same generation as every other reload.
            // An explicit reload can then cancel it before either scan starts.
            loadPresets(immediate: true)
        } else {
            Task { @MainActor [weak self] in
                guard let self else { return }
                await self.ensureBundledPresetsLoaded()
                if self.storeRoot == nil { self.loadingStatus = nil }
            }
        }
        // The folder store is the source of truth: reload whenever the active root
        // resolves (iCloud discovery finishes) or the user switches storage mode,
        // so files added/removed in the folder mirror into the app.
        documents.observeRootChanges { [weak self] in
            self?.flushPendingRootWrites()
            self?.loadPresets()
        }
    }

    // MARK: - Live iCloud watcher

    /// Watch the iCloud Scenes/ + Music Presets/ folders for external changes and
    /// reload on any add/update/remove. Idempotent for the same dirs.
    func startWatchingiCloudPresets(scenesDir: URL, musicDir: URL) {
        if documents.watch(directories: [scenesDir, musicDir], initial: { loadPresets() },
                           reload: { [weak self] in self?.loadPresets() }) {
            print("☁️ Watching iCloud preset folders for changes")
        }
    }

    func stopWatchingiCloudPresets() { documents.stopWatching() }

    private static func bundledPresets(forceRefresh: Bool = false) -> [FractalPreset] {
        if forceRefresh || bundledPresetsCache == nil {
            bundledPresetsCache = loadBundledPresets()
        }
        return bundledPresetsCache ?? []
    }

    private func ensureBundledPresetsLoaded() async {
        if Self.bundledPresetsCache == nil {
            if bundledLoadTask == nil {
                bundledLoadTask = Task.detached(priority: .utility) {
                    BundledPresetCollection(presets: Self.loadBundledPresets())
                }
            }
            if let bundledLoadTask { Self.bundledPresetsCache = await bundledLoadTask.value.presets }
            bundledLoadTask = nil
        }
        bundledCatalogLoaded = true
    }

    func isBundledPreset(_ preset: FractalPreset) -> Bool {
        Self.bundledPresetsCache?.contains(where: { $0.id == preset.id }) == true
    }

    func storedFileURL(for presetID: UUID) -> URL? {
        documents.cache.first { $0.value.record.id == presetID }?.key
    }

    var hiddenBundledPresets: [FractalPreset] {
        _ = bundledCatalogLoaded
        return (Self.bundledPresetsCache ?? []).filter { hiddenBundledSceneIDs.contains($0.id) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func hideBundledPreset(_ preset: FractalPreset) {
        guard isBundledPreset(preset) else { return }
        hiddenBundledSceneIDs.insert(preset.id)
        persistHiddenBundledSceneIDs()
    }

    func restoreBundledPreset(id: UUID) {
        hiddenBundledSceneIDs.remove(id)
        persistHiddenBundledSceneIDs()
    }

    func restoreAllBundledPresets() {
        hiddenBundledSceneIDs.removeAll()
        persistHiddenBundledSceneIDs()
    }

    private func persistHiddenBundledSceneIDs() {
        UserDefaults.standard.set(hiddenBundledSceneIDs.map(\.uuidString).sorted(), forKey: Self.hiddenBundledSceneIDsDefaultsKey)
    }

    /// Stable, process-local bundled catalog for deterministic headless runs.
    /// Benchmarking must not depend on whether File Provider has hydrated the
    /// seeded copies in the active store; user/store entries are overlaid by ID
    /// in `MacBenchmarkHarness` so edited presets still take precedence.
    static func bundledPresetsForBenchmark() -> [FractalPreset] {
        bundledPresets()
    }

    /// Presets suitable for the user-facing scene catalog on this platform.
    ///
    /// `presets` deliberately remains the unfiltered source of truth so bundled
    /// seeding, iCloud sync, export, and diagnostics retain every scene. Catalog
    /// filtering keys off bundled source IDs, which also catches copies already
    /// seeded into the preset store without hiding user-authored environment scenes.
    /// Mixed-reality scenes additionally respect the live Settings → Display
    /// opt-in (`MixedRealitySceneCatalogSettings`) on flat-display hosts.
    var sceneCatalogPresets: [FractalPreset] {
        var catalogByID = Dictionary(uniqueKeysWithValues: bundledPlaceholderFallbacks.map { ($0.id, $0) })
        for preset in presets {
            catalogByID[preset.id] = preset
        }
        return Self.filterSceneCatalogPresets(
            Array(catalogByID.values).filter { !hiddenBundledSceneIDs.contains($0.id) }.sorted { $0.createdAt > $1.createdAt },
            // If a view asks before the background bundle load completes, show
            // store results now; the load's following scan publishes the full
            // catalog. A UI read must never decode every bundled asset.
            bundledPresets: Self.bundledPresetsCache ?? [],
            supportsEnvironmentReconstruction: Self.supportsEnvironmentReconstructionInSceneCatalog,
            includesScreenOnlyScenes: Self.includesScreenOnlyScenesInSceneCatalog,
            includesMacOnlyScenes: Self.includesMacOnlyScenesInSceneCatalog,
            includesMixedRealityScenes: Self.includesMixedRealityScenesInSceneCatalog
        )
    }

    /// Folder category for every scene file currently known to the store, keyed
    /// by preset id. Folders are the taxonomy: a file in `Scenes/Caverns/Ice/`
    /// maps to `["Caverns", "Ice"]`, one directly in `Scenes/` to `[]`, and one
    /// in the legacy `Music Presets/` root to `["Music Presets", …]`. Presets
    /// with no store file (bundle placeholders) map to the root category.
    ///
    /// Derived from the scan cache rather than persisted, so it can never drift
    /// from where the file actually is. Callers should read it once per render
    /// pass — it is O(files).
    var categoryPathsByPresetID: [UUID: [String]] {
        guard let root = storeRoot else { return [:] }
        var result = documents.categoryPaths(root: root)
        for fallback in bundledPlaceholderFallbacks {
            result[fallback.id] = result[fallback.id] ?? []
        }
        return result
    }

    private static var includesScreenOnlyScenesInSceneCatalog: Bool {
#if os(visionOS)
        false
#else
        true
#endif
    }

    private static var includesMacOnlyScenesInSceneCatalog: Bool {
#if os(macOS)
        true
#else
        false
#endif
    }

    /// Mixed-reality scenes are authored for Vision Pro Mixed immersion.
    /// Flat-display hosts hide them from the catalog unless the user opts in
    /// via Settings → Display; the read is live so toggling updates the
    /// catalog without a relaunch.
    private static var includesMixedRealityScenesInSceneCatalog: Bool {
        MixedRealitySceneCatalogSettings.includesScenes
    }

    private static var supportsEnvironmentReconstructionInSceneCatalog: Bool {
#if os(visionOS)
        true
#else
        false
#endif
    }

    nonisolated static func filterSceneCatalogPresets(
        _ presets: [FractalPreset],
        bundledPresets: [FractalPreset],
        supportsEnvironmentReconstruction: Bool,
        includesScreenOnlyScenes: Bool = true,
        includesMacOnlyScenes: Bool = true,
        includesMixedRealityScenes: Bool = true
    ) -> [FractalPreset] {
        // Platform classification travels inside the bundled file and is
        // authoritative for every copy carrying that identity — including
        // copies seeded into the store by an older release, whose re-encoded
        // `platformVisibility` field can be stale in EITHER direction: a
        // preset tightened to Mac-only must hide on non-Mac hosts, and one
        // loosened to unrestricted must resurface there. The seed marker
        // prevents re-writing those copies, so the bundled file's CURRENT
        // classification is the only thing that can reclassify them.
        // User-authored scenes (unique ids) keep their own field.
        let bundledVisibilityByID: [UUID: PlatformVisibility] = Dictionary(
            bundledPresets.map { ($0.id, PlatformVisibility.resolved($0.platformVisibility)) },
            uniquingKeysWith: { first, _ in first }
        )
        // Mixed-immersion classification travels inside the scene file
        // (`mixedModeScene`), so a stored copy usually classifies itself; the
        // bundled-ID cross-reference also catches copies seeded before the
        // field existed but whose bundled source was later marked Mixed.
        let mixedRealityBundledIDs = Set(bundledPresets.compactMap {
            $0.mixedModeScene == true ? $0.id : nil
        })
        let platformVisiblePresets = presets.filter {
            let visibility = bundledVisibilityByID[$0.id]
                ?? PlatformVisibility.resolved($0.platformVisibility)
            guard includesMacOnlyScenes || visibility != .mac else {
                return false
            }
            guard includesScreenOnlyScenes || (visibility != .flat && visibility != .mac) else {
                return false
            }
            guard includesMixedRealityScenes
                    || ($0.mixedModeScene != true && !mixedRealityBundledIDs.contains($0.id)) else {
                return false
            }
            return true
        }

        guard !supportsEnvironmentReconstruction else { return platformVisiblePresets }

        let environmentBundledIDs = Set(bundledPresets.compactMap { preset -> UUID? in
            let requiresEnvironment = preset.envScrunchEnabled == true
                || preset.sceneState?.quality.envScrunchEnabled == true
            return requiresEnvironment ? preset.id : nil
        })

        guard !environmentBundledIDs.isEmpty else { return platformVisiblePresets }
        return platformVisiblePresets.filter { !environmentBundledIDs.contains($0.id) }
    }

    // MARK: - Folder store: scan / migrate / seed



    /// Migrate the legacy blob and merge newly bundled presets into this store.
    /// The seed marker is a monotonic, automatically generated manifest of bundle
    /// IDs the store has already seen. A set difference discovers new assets while
    /// preserving deletions of older bundled presets.
    @discardableResult
    private nonisolated static func migrateAndSeedIfNeeded(root: URL, presentPresetIDs: Set<UUID>,
                                                          bundled: [FractalPreset], legacyPresetsFileURL: URL) -> Bool {
        let marker = root.appendingPathComponent(Self.bundledCatalogMarkerFileName)

        // The off-main scan supplies the IDs actually present in this root. Do not
        // use the currently displayed array here: during a storage-mode switch it
        // still belongs to the previous root.
        var present = presentPresetIDs
        var wroteFiles = false

        // Legacy migration runs once, globally (the blob only exists in the old
        // sandbox location and migrates into whichever store is first active).
        let legacyMigratedKey = "Preset.legacyMigrated"
        if !UserDefaults.standard.bool(forKey: legacyMigratedKey) {
            var migrationSucceeded = true
            if FileManager.default.fileExists(atPath: legacyPresetsFileURL.path) {
                let decoder = JSONDecoder()
                decoder.dateDecodingStrategy = .iso8601
                guard let data = try? Data(contentsOf: legacyPresetsFileURL),
                      let legacy = try? decoder.decode([FractalPreset].self, from: data) else {
                    print("❌ Legacy preset migration deferred: presets.json could not be decoded")
                    return wroteFiles
                }
                for preset in legacy where !present.contains(preset.id) {
                    if (try? SceneDocumentStore<FractalPreset>.write(preset, root: root)) != nil {
                        present.insert(preset.id)
                        wroteFiles = true
                    } else {
                        migrationSucceeded = false
                    }
                }
                print("📦 Migrated \(legacy.count) preset(s) from legacy presets.json")
            }
            if migrationSucceeded {
                UserDefaults.standard.set(true, forKey: legacyMigratedKey)
            }
        }

        let catalogMarkerURLs = bundledCatalogMarkerURLs(root: root, primary: marker)
        guard let seenIDs = readSeenBundledPresetIDs(from: catalogMarkerURLs) else {
            // A dataless iCloud marker must never be mistaken for an empty
            // manifest: that would resurrect every bundled preset the user deleted.
            for url in catalogMarkerURLs {
                try? FileManager.default.startDownloadingUbiquitousItem(at: url)
            }
            print("☁️ Bundled preset manifest is not readable yet; deferring catalog update")
            return wroteFiles
        }

        let additions = bundled.filter { !seenIDs.contains($0.id) }
        var seedSucceeded = true
        for preset in additions where !present.contains(preset.id) {
            if (try? SceneDocumentStore<FractalPreset>.write(preset, root: root)) != nil {
                present.insert(preset.id)
                wroteFiles = true
            } else {
                seedSucceeded = false
            }
        }

        guard seedSucceeded else { return wroteFiles }
        let updatedSeenIDs = seenIDs.union(bundled.map(\.id))
        guard updatedSeenIDs != seenIDs || !FileManager.default.fileExists(atPath: marker.path) else {
            return wroteFiles
        }
        guard writeSeenBundledPresetIDs(updatedSeenIDs, to: marker) else {
            return wroteFiles
        }
        if !additions.isEmpty {
            print("🌱 Discovered \(additions.count) new bundled preset(s)")
        }
        return wroteFiles
    }

    private nonisolated static func bundledCatalogMarkerURLs(root: URL, primary: URL) -> [URL] {
        var urls: [URL] = []
        if FileManager.default.fileExists(atPath: primary.path) {
            urls.append(primary)
        }
        let legacyURLs = (try? FileManager.default.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: nil
        ))?.filter {
            $0.lastPathComponent.hasPrefix(Self.legacyBundledCatalogMarkerPrefix)
        } ?? []
        urls.append(contentsOf: legacyURLs)
        return Array(Set(urls))
    }

    private nonisolated static func readSeenBundledPresetIDs(from markerURLs: [URL]) -> Set<UUID>? {
        var result = Set<UUID>()
        for url in markerURLs {
            guard let data = try? Data(contentsOf: url),
                  let ids = try? JSONDecoder().decode([UUID].self, from: data)
            else { return nil }
            result.formUnion(ids)
        }
        return result
    }

    private nonisolated static func writeSeenBundledPresetIDs(_ seenIDs: Set<UUID>, to marker: URL) -> Bool {
        let ids = seenIDs.sorted { $0.uuidString < $1.uuidString }
        guard let data = try? JSONEncoder().encode(ids) else { return false }
        do {
            try data.write(to: marker, options: .atomic)
            return true
        } catch {
            print("❌ Failed to write bundled-preset manifest: \(error)")
            return false
        }
    }

    /// Correct the exact `w` scene payload shipped before the edge-contour fix.
    ///
    /// This is intentionally not another catalog seed: a user may have deleted
    /// `w`, or tuned its edge detector themselves. Only the original dual
    /// representation is changed, and a missing scene remains missing.
    @discardableResult
    private nonisolated static func migrateLegacyWSceneEdgeDetectionIfNeeded(
        root: URL,
        placeholderPresetIDs: Set<UUID>,
        presets: [FractalPreset],
        storedURLs: [URL]
    ) -> Bool {
        let marker = root.appendingPathComponent(Self.wSceneEdgeDetectionFixMarkerFileName)
        guard !FileManager.default.fileExists(atPath: marker.path) else { return false }

        // A bundled fallback represents an existing but unhydrated iCloud file.
        // Wait for the real file rather than treating it as a missing/deleted scene.
        guard !placeholderPresetIDs.contains(Self.wSceneID) else { return false }

        guard let index = presets.firstIndex(where: { $0.id == Self.wSceneID }) else {
            _ = markLegacyWSceneEdgeDetectionFixApplied(at: marker)
            return false
        }

        var preset = presets[index]
        guard let flatEffect = preset.edgeDetectionEffect,
              flatEffect == Self.legacyWSceneEdgeDetection,
              var sceneState = preset.sceneState,
              sceneState.lighting.edgeDetectionEffect == Self.legacyWSceneEdgeDetection
        else {
            // The scene is either user-authored or has already been corrected.
            _ = markLegacyWSceneEdgeDetectionFixApplied(at: marker)
            return false
        }

        // Keep the authored threshold, softness, and radius so the user can turn
        // the effect back on later without losing its original tuning.
        var correctedFlatEffect = flatEffect
        correctedFlatEffect.enabled = false
        correctedFlatEffect.strength = 0
        preset.edgeDetectionEffect = correctedFlatEffect

        var correctedCanonicalEffect = sceneState.lighting.edgeDetectionEffect
        correctedCanonicalEffect.enabled = false
        correctedCanonicalEffect.strength = 0
        sceneState.lighting.edgeDetectionEffect = correctedCanonicalEffect
        preset.sceneState = sceneState

        guard let writtenURL = try? SceneDocumentStore<FractalPreset>.write(
            preset, root: root, directory: storedURLs.first?.deletingLastPathComponent()
        ) else { return false }
        for url in storedURLs where url != writtenURL {
            try? FileManager.default.removeItem(at: url)
        }
        _ = markLegacyWSceneEdgeDetectionFixApplied(at: marker)
        return true
    }

    private nonisolated static func markLegacyWSceneEdgeDetectionFixApplied(at marker: URL) -> Bool {
        guard let data = try? JSONEncoder().encode([Self.wSceneID]) else { return false }
        do {
            try data.write(to: marker, options: .atomic)
            return true
        } catch {
            print("❌ Failed to write w edge-detection migration marker: \(error)")
            return false
        }
    }


    // MARK: - Folder store: per-file write / remove

    /// Await outstanding filesystem mutations before an explicit reconciliation.
    func waitForPendingFileOperations() async { await documents.waitForPendingOperations() }

    /// Persist a single preset, queueing it while the active root resolves.
    private func persist(_ preset: FractalPreset) -> PresetSaveResult {
        guard let root = storeRoot else {
            pendingRootWrites[preset.id] = preset
            // iCloud discovery can transiently leave the active root nil. Keep a
            // recoverable local snapshot and retry discovery instead of claiming
            // the scene was written to a store that does not exist yet.
            backupCurrentPresetsNow()
            StorageLocation.shared.resolveICloud()
            return .queuedForStorage
        }
        invalidatePresetReloadForLocalMutation()
        documents.lastWriteError = nil
        if documents.save(preset, root: root) {
            pendingRootWrites.removeValue(forKey: preset.id)
            return .saved
        }
        return .failed(documents.lastWriteError ?? "The scene store could not be written.")
    }

    private func flushPendingRootWrites() {
        guard let root = storeRoot, !pendingRootWrites.isEmpty || !pendingRootDeletions.isEmpty else { return }
        if !pendingRootWrites.isEmpty {
            invalidatePresetReloadForLocalMutation()
            let pending = pendingRootWrites
            for (id, preset) in pending {
                if documents.save(preset, root: root) {
                    pendingRootWrites.removeValue(forKey: id)
                }
            }
        }
        if !pendingRootDeletions.isEmpty {
            invalidatePresetReloadForLocalMutation()
            let deletions = pendingRootDeletions
            pendingRootDeletions.removeAll()
            for id in deletions {
                documents.remove(ids: [id], root: root)
            }
        }
    }

    private func invalidatePresetReloadForLocalMutation() {
        presetReloadGeneration &+= 1
        presetReloadTask?.cancel()
        presetReloadTask = nil
        loadingStatus = nil
    }

    /// Schedule a folder mirror. Watcher, foreground, and startup bursts are
    /// debounced into a single detached scan.
    func loadPresets(forceRefreshBundled: Bool = false, immediate: Bool = false) {
        if forceRefreshBundled { Self.bundledPresetsCache = nil; bundledLoadTask = nil }
        guard let root = storeRoot else {
            // iCloud chosen but not resolved yet. Keep saves queued during
            // discovery visible; rootResolved flushes them before the disk scan.
            presetReloadGeneration &+= 1
            presetReloadTask?.cancel()
            documents.cache = [:]
            bundledPlaceholderFallbacks = []
            failedPlaceholderProbeURLs = []
            presets = pendingRootWrites.values
                .filter { !pendingRootDeletions.contains($0.id) }
                .sorted { $0.createdAt > $1.createdAt }
            loadingStatus = nil
            return
        }
        schedulePresetReload(
            root: root,
            reason: immediate ? "initial" : "coalesced",
            immediate: immediate,
            allowsPlaceholderProbe: false
        )
    }

    /// Immediate off-main reload for storage-mode merges, where the merge must
    /// consume the newly selected store before writing the union back.
    func loadPresetsNow(forceRefreshBundled: Bool = false) async {
        if forceRefreshBundled { Self.bundledPresetsCache = nil; bundledLoadTask = nil }
        await ensureBundledPresetsLoaded()
        await waitForPendingFileOperations()
        presetReloadGeneration &+= 1
        let generation = presetReloadGeneration
        presetReloadTask?.cancel()
        guard let root = storeRoot else {
            documents.cache = [:]
            bundledPlaceholderFallbacks = []
            failedPlaceholderProbeURLs = []
            presets = []
            loadingStatus = nil
            return
        }
        let result = await performPresetScan(makePresetScanRequest(
            root: root,
            allowsPlaceholderProbe: false
        ))
        guard !result.cancelled, generation == presetReloadGeneration, storeRoot == root else { return }
        await applyPresetScanResult(result, root: root, reason: "immediate")
    }

    private func makePresetScanRequest(
        root: URL,
        allowsPlaceholderProbe: Bool
    ) -> PresetScanRequest {
        // Bundled presets may already be seeded on disk under any readable
        // scene extension (`.thresh`, `.threshscene`, `.threshmp`), so index
        // every alias to keep the iCloud placeholder fallback working.
        var bundledByName: [String: FractalPreset] = [:]
        for preset in Self.bundledPresetsCache ?? [] {
            for ext in ThresholdExportFormat.scenePreset.readableExtensions {
                bundledByName[SceneDocumentStore<FractalPreset>.fileName(preset.name, id: preset.id, ext: ext)] = preset
            }
        }
        return PresetScanRequest(
            root: root,
            cachedFiles: documents.cache,
            placeholderFallbacksByFileName: bundledByName,
            allowsPlaceholderProbe: allowsPlaceholderProbe,
            failedPlaceholderProbeURLs: failedPlaceholderProbeURLs
        )
    }

    private func schedulePresetReload(
        root: URL,
        reason: String,
        immediate: Bool,
        allowsPlaceholderProbe: Bool
    ) {
        // Let a scan publish its decoded cache before reacting to another
        // watcher event. Cancelling here repeatedly discarded useful work
        // during iCloud hydration bursts and could starve the visible library.
        if reason == "coalesced",
           let active = activeScheduledScan,
           active.root == root, active.generation == presetReloadGeneration {
            needsFollowupPresetScan = true
            return
        }
        if !allowsPlaceholderProbe {
            failedPlaceholderProbeURLs = []
        }
        needsFollowupPresetScan = false
        presetReloadGeneration &+= 1
        let generation = presetReloadGeneration
        loadingStatus = .init(title: "Opening scene library…")
        presetReloadTask?.cancel()
        presetReloadTask = Task { [weak self] in
            if !immediate {
                do {
                    try await Task.sleep(for: Self.presetReloadDebounce)
                } catch {
                    return
                }
            }
            guard !Task.isCancelled, let self else { return }
            await self.ensureBundledPresetsLoaded()
            await self.waitForPendingFileOperations()
            guard !Task.isCancelled, generation == self.presetReloadGeneration,
                  self.storeRoot == root else { return }
            let request = self.makePresetScanRequest(root: root, allowsPlaceholderProbe: allowsPlaceholderProbe)
            self.activeScheduledScan = (root, generation)
            let result = await self.performPresetScan(request)
            defer {
                if self.activeScheduledScan?.generation == generation {
                    self.activeScheduledScan = nil
                }
            }
            guard !Task.isCancelled, !result.cancelled,
                  generation == self.presetReloadGeneration, self.storeRoot == root else { return }
            await self.applyPresetScanResult(result, root: root, reason: reason)
            let needsFollowup = self.needsFollowupPresetScan
            self.needsFollowupPresetScan = false
            if self.activeScheduledScan?.generation == generation {
                self.activeScheduledScan = nil
            }
            // Migration or placeholder recovery can already have scheduled a
            // newer pass. Otherwise reconcile the coalesced filesystem changes
            // against the cache just published by this pass.
            if needsFollowup, generation == self.presetReloadGeneration {
                self.schedulePresetReload(root: root, reason: "coalesced",
                                          immediate: false, allowsPlaceholderProbe: false)
            }
        }
    }

    private func performPresetScan(_ request: PresetScanRequest) async -> PresetScanResult {
        activePresetScanCount += 1
        isIndexingPresetFiles = true
        loadingStatus = .init(title: "Finding scenes…")
        let generation = presetReloadGeneration
        let progressToken = UUID()
        activeScanProgressToken = progressToken
        defer {
            activePresetScanCount -= 1
            isIndexingPresetFiles = activePresetScanCount > 0
            if activeScanProgressToken == progressToken { activeScanProgressToken = nil }
        }

        let worker = Task.detached(priority: .utility) {
            let started = ContinuousClock.now
            let result = SceneDocumentStore<FractalPreset>.scan(request) { [weak self] completed, total in
                Task { @MainActor in
                    guard let self, generation == self.presetReloadGeneration,
                          self.activeScanProgressToken == progressToken,
                          self.storeRoot == request.root else { return }
                    self.loadingStatus = .init(title: "Loading scenes…", completed: completed, total: total)
                }
            }
            if !Task.isCancelled { FractalPreset.prewarmThumbnailCache(for: result.records) }
            print("📂 Preset filesystem scan: files=\(result.fileCount), decoded=\(result.decodedCount), reused=\(result.reusedCount), elapsed=\(started.duration(to: .now)), cancelled=\(result.cancelled)")
            return result
        }
        return await withTaskCancellationHandler {
            await worker.value
        } onCancel: {
            worker.cancel()
        }
    }

    private func applyPresetScanResult(_ result: PresetScanResult, root: URL, reason: String) async {
        let generation = presetReloadGeneration
        // Keep the activity indicator true through first-install migration and
        // seeding. All filesystem work stays on utility workers.
        activePresetScanCount += 1
        isIndexingPresetFiles = true
        defer {
            activePresetScanCount -= 1
            isIndexingPresetFiles = activePresetScanCount > 0
        }
        let cacheChanged = documents.cache.count != result.cachedFiles.count ||
            result.cachedFiles.contains { url, entry in
                documents.cache[url]?.signature != entry.signature
            }
        documents.cache = result.cachedFiles
        failedPlaceholderProbeURLs = result.failedPlaceholderProbeURLs
        bundledPlaceholderFallbacks = result.placeholderFallbacks
        if cacheChanged || presets.map(\.id) != result.records.map(\.id) {
            presets = result.records
        }
        print(
            "📂 Preset scan [\(reason)]: files=\(result.fileCount), " +
            "decoded=\(result.decodedCount), reused=\(result.reusedCount), " +
            "pending=\(result.pendingDownloadCount), " +
            "retryable=\(result.retryablePlaceholderCount)"
        )

        // Migration/seeding is evaluated only after the detached scan, so its
        // presence checks never perform a second synchronous directory decode.
        // Never synchronously decode the bundle if a watcher beats startup.
        await ensureBundledPresetsLoaded()
        guard !Task.isCancelled, generation == presetReloadGeneration, storeRoot == root else { return }
        let bundled = Self.bundledPresetsCache ?? []
        // Resolving this path must not create/read a directory on MainActor.
        let legacyURL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("FractalPresets/presets.json")
        let wSceneURLs = result.cachedFiles.compactMap { url, entry in
            entry.record.id == Self.wSceneID ? url : nil
        }
        loadingStatus = .init(title: "Preparing scene library…")
        let worker = Task.detached(priority: .utility) {
            let wroteSeeds = Self.migrateAndSeedIfNeeded(
                root: root,
                presentPresetIDs: Set((result.records + result.placeholderFallbacks).map(\.id)),
                bundled: bundled, legacyPresetsFileURL: legacyURL)
            if wroteSeeds { return true }
            return Self.migrateLegacyWSceneEdgeDetectionIfNeeded(
                root: root,
                placeholderPresetIDs: Set(result.placeholderFallbacks.map(\.id)),
                presets: result.records, storedURLs: wSceneURLs)
        }
        let wroteFiles = await worker.value
        // A root switch or local mutation while disk work was running must not
        // schedule an old-root scan over the user's current library.
        guard !Task.isCancelled, storeRoot == root, generation == presetReloadGeneration else { return }
        if wroteFiles {
            // Signatures invalidate only files that migration actually changed.
            // Keep the other decoded scenes warm for the reconciliation pass.
            schedulePresetReload(
                root: root,
                reason: "post-migration",
                immediate: true,
                allowsPlaceholderProbe: false
            )
        } else if result.retryablePlaceholderCount > 0 {
            schedulePresetReload(
                root: root,
                reason: "placeholder-probe",
                immediate: false,
                allowsPlaceholderProbe: true
            )
        } else {
            loadingStatus = nil
            presetReloadTask = nil
        }
    }

    /// Bundled defaults are seeded once per store; there's nothing to "re-merge"
    /// anymore, so this just reloads the folder (picking up any external changes).
    func refreshBundledPresets() {
        // Bundle resources are immutable for the lifetime of this process. Keep
        // the decoded overlay hot across foreground and view-appearance events;
        // forcing 94 resource reads here caused its own avoidable UI hitch.
        // The initial load is already running on a utility task. If it has not
        // completed, that task will schedule the first store scan when ready.
        guard Self.bundledPresetsCache != nil else { return }
        loadPresets()
    }
    
    /// Snapshot the CURRENT preset set as one timestamped backup blob — the safety
    /// net. Debounced so a burst of edits produces a single snapshot.
    private func scheduleBackup() {
        pendingSaveTask?.cancel()
        pendingSaveTask = Task { [weak self] in
            guard let self else { return }
            try? await Task.sleep(nanoseconds: self.saveDebounceNanoseconds)
            guard !Task.isCancelled else { return }
            self.snapshotBackup()
        }
    }

    private func snapshotBackup() {
        guard !presets.isEmpty else { return }
        // Off-main encode: the whole-set pretty-JSON encode costs tens of ms
        // for realistic libraries and previously ran on the main actor after
        // every debounced edit. FractalPreset is a value graph, so the copy
        // into the detached task is the transfer.
        let presets = self.presets
        Task.detached(priority: .utility) { [weak self] in
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            guard let data = try? encoder.encode(presets) else { return }
            await self?.documents.backup(data: data)
        }
    }

    /// Force an immediate timestamped backup of the CURRENT presets, bypassing
    /// the throttle. Call this before any destructive replace so data is always
    /// recoverable from the Backups folder.
    func backupCurrentPresetsNow() {
        guard !presets.isEmpty else { return }
        documents.lastBackupAt = nil // defeat the throttle for this safety snapshot
        snapshotBackup()
    }

    /// Replace all presets and mirror the array into the store folder: write each
    /// preset's file, and remove files for ids the app is dropping.
    ///
    /// Removals are attributed to ids that were in the current in-memory set but
    /// are absent from `newPresets` — we do NOT infer them by diffing the folder
    /// scan. A not-yet-downloaded iCloud preset from another device is absent from
    /// the scan yet must not be deleted, or the delete propagates to every device.
    /// Mirrors `AnimationManager.replaceUserScenes`.
    func replaceAll(with newPresets: [FractalPreset]) {
        let droppedIDs = Set(presets.map(\.id)).subtracting(newPresets.map(\.id))
        invalidatePresetReloadForLocalMutation()
        presets = newPresets
        if let root = storeRoot {
            documents.remove(ids: droppedIDs, root: root)
            for preset in newPresets { documents.save(preset, root: root) }
            documents.cache = [:]
        }
        scheduleBackup()
    }

    /// Save current settings as a new preset.
    @discardableResult
    func savePreset(name: String, settings: RenderSettings, thumbnailData: Data? = nil,
                    embeddedFormula: EmbeddedFormula? = nil) -> PresetSaveResult {
        let preset = FractalPreset.fromSettings(settings, name: name, thumbnailData: thumbnailData, embeddedFormula: embeddedFormula)
        presets.insert(preset, at: 0) // Add to beginning (newest first)
        let result = persist(preset)
        if case .failed = result {
            // Do not leave an in-memory ghost that looks saved but disappears on
            // the next folder reload.
            presets.removeAll { $0.id == preset.id }
            return result
        }
        scheduleBackup()

        // Track for analytics with full preset data
        UsageAnalytics.shared.trackPresetSaved(preset: preset)
        return result
    }

    /// Persist metadata edited from a scene card (for example its explicit
    /// visionOS Mixed-immersion opt-in). If the catalog item is currently only
    /// a bundle/placeholder value, this creates the user's editable store copy.
    @discardableResult
    func updatePreset(_ preset: FractalPreset) -> PresetSaveResult {
        var updated = preset
        updated.tags = SceneTagging.normalized(updated.tags)
        updated.updatedAt = Date()

        let existingIndex = presets.firstIndex { $0.id == updated.id }
        let previous = existingIndex.map { presets[$0] }
        if let existingIndex {
            presets[existingIndex] = updated
        } else {
            presets.insert(updated, at: 0)
        }

        let result = persist(updated)
        if case .failed = result {
            if let existingIndex, let previous {
                presets[existingIndex] = previous
            } else {
                presets.removeAll { $0.id == updated.id }
            }
            return result
        }

        FractalPreset.clearThumbnailCache(for: updated.id)
        scheduleBackup()
        let priorRating = previous?.rating ?? Self.bundledPresetsCache?.first(where: { $0.id == updated.id })?.rating
        if priorRating != updated.rating {
            UsageAnalytics.shared.trackSceneRating(sceneID: updated.id, rating: updated.rating, isBundled: isBundledPreset(updated))
        }
        return result
    }

    /// Delete a preset. Removing its file IS the deletion — under folder-as-truth
    /// that removal is what propagates (iCloud syncs the delete to other devices).
    func deletePreset(_ preset: FractalPreset) {
        presets.removeAll { $0.id == preset.id }
        pendingRootWrites.removeValue(forKey: preset.id)
        FractalPreset.clearThumbnailCache(for: preset.id)
        if let root = storeRoot {
            invalidatePresetReloadForLocalMutation()
            documents.remove(ids: [preset.id], root: root)
        } else {
            // Root unresolved: the removal must be queued or the next scan
            // resurrects the deleted scene from its still-present file.
            pendingRootDeletions.insert(preset.id)
            backupCurrentPresetsNow()
            StorageLocation.shared.resolveICloud()
        }
        scheduleBackup()
    }

    /// Delete preset at index
    func deletePreset(at offsets: IndexSet) {
        let removed = offsets.compactMap { index in
            presets.indices.contains(index) ? presets[index] : nil
        }
        presets.remove(atOffsets: offsets)
        if !removed.isEmpty { invalidatePresetReloadForLocalMutation() }
        for preset in removed {
            pendingRootWrites.removeValue(forKey: preset.id)
            FractalPreset.clearThumbnailCache(for: preset.id)
            if let root = storeRoot {
                documents.remove(ids: [preset.id], root: root)
            } else {
                pendingRootDeletions.insert(preset.id)
            }
        }
        if !removed.isEmpty && storeRoot == nil {
            backupCurrentPresetsNow()
            StorageLocation.shared.resolveICloud()
        }
        scheduleBackup()
    }
    
    /// Load a preset's settings
    func loadPreset(_ preset: FractalPreset,
                    into settings: RenderSettings,
                    includePerformance: Bool = true,
                    resetEnvironment: Bool = false) {
        preset.apply(to: settings,
                     includePerformance: includePerformance,
                     resetEnvironment: resetEnvironment)
        // Track for analytics
        UsageAnalytics.shared.trackPresetLoaded(name: preset.name)
    }
    
    /// Export a preset to a `.thresh` file URL. Music-reactivity is a trait
    /// inside the file, so it no longer changes the extension.
    /// Nonisolated: encoding + the temp-file write can take tens of ms for
    /// large presets — call it off the main actor (see `exportOffMain`).
    nonisolated static func exportPresetFile(_ preset: FractalPreset) -> URL? {
        SceneDocumentStore<FractalPreset>.export(preset)
    }

    func decodePreset(from url: URL) throws -> FractalPreset { try documents.decode(from: url) }

    @discardableResult
    func importPreset(_ preset: FractalPreset) -> PresetSaveResult {
        let existingIndex = presets.firstIndex(where: { $0.id == preset.id })
        let previous = existingIndex.map { presets[$0] }
        if let existingIndex {
            // Keep the file's own merge clock instead of stamping `now`:
            // stamping let an OLDER re-imported export win the newest-wins
            // iCloud reconcile and propagate stale content cross-device. The
            // file's updatedAt is the honest recency signal — if it is
            // genuinely older than the local edit, the local edit wins the
            // merge (and this device's reconcile), so no regression spreads.
            presets[existingIndex] = preset
        } else {
            presets.insert(preset, at: 0)
        }
        let result = persist(preset)
        if case .failed = result {
            // Do not leave an in-memory ghost that looks saved but disappears
            // on the next folder-truth scan (same rollback as savePreset /
            // updatePreset).
            if let existingIndex, let previous {
                presets[existingIndex] = previous
            } else {
                presets.removeAll { $0.id == preset.id }
            }
            return result
        }
        scheduleBackup()
        FractalPreset.clearThumbnailCache(for: preset.id)
        UsageAnalytics.shared.trackPresetSaved(preset: preset)
        return result
    }

    @discardableResult
    func importPreset(from url: URL) -> FractalPreset? {
        do {
            let preset = try decodePreset(from: url)
            guard case .failed = importPreset(preset) else { return preset }
            return nil
        } catch {
            print("Failed to import preset from \(url.lastPathComponent): \(error)")
            return nil
        }
    }
    
}

// MARK: - Default Presets (loaded from bundled preset JSON files)
extension PresetManager {
    
    // ─── Bundle-loaded default scenes ────────────────────────────────────
    // Built-in presets are stored as preset JSON files under `Examples/`
    // (bundled as app resources). This keeps the preset data in the same format
    // as user exports and avoids hardcoding parameter values in Swift.

    nonisolated private static func loadBundledPresets() -> [FractalPreset] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        // ONE deterministic recursive scan of the bundle's resources. Xcode's
        // synchronized resource folders flatten `Examples/` into the bundle
        // root, so per-directory `subdirectory:` lookups silently found nothing
        // and the old "deep scan safety net" was the only mechanism that
        // actually worked — this names that mechanism directly instead of
        // guessing at folder names.
        //
        // Classification lives inside each file (`mixedModeScene`,
        // `platformVisibility`), never in the folder name, so there is nothing
        // to sniff for here. Legacy `.threshscene` / `.threshmp` and the
        // canonical `.thresh` are all recognised.
        var urls: [URL] = []
        if let resourcePath = Bundle.main.resourcePath {
            let enumerator = FileManager.default.enumerator(atPath: resourcePath)
            while let file = enumerator?.nextObject() as? String {
                let isPreset = file.hasSuffix(".threshscene")
                    || file.hasSuffix(".threshscene.json")
                    || file.hasSuffix(".threshmp")
                    || file.hasSuffix(".threshmp.json")
                    || file.hasSuffix(".thresh")
                guard isPreset else { continue }
                urls.append(URL(fileURLWithPath: resourcePath).appendingPathComponent(file))
            }
        }

        let allURLs = Array(Set(urls))
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }

        guard !allURLs.isEmpty else {
            print("⚠️ DefaultPresets: no bundled preset files found in the bundle")
            return []
        }
        print("ℹ️ DefaultPresets: found \(allURLs.count) bundled preset file(s)")

        var presets: [FractalPreset] = []
        for url in allURLs {
            do {
                let data = try Data(contentsOf: url)
                presets.append(try SceneFileCodec.decode(FractalPreset.self, from: data, decoder: decoder))
            } catch {
                print("⚠️ DefaultPresets: failed to decode \(url.lastPathComponent) — \(error)")
            }
        }

        // Dedupe by id — a bundle can legitimately hold two copies (e.g. a
        // flattened duplicate). First in sorted order wins.
        var seenIDs = Set<UUID>()
        let uniquePresets = presets.filter { seenIDs.insert($0.id).inserted }
        print("ℹ️ DefaultPresets: successfully decoded \(uniquePresets.count) unique preset(s)")
        return uniquePresets
    }
    
    /// Clean Mandelbox at the default/reset position, used as the first-launch
    /// default when no `__lastState__` has been saved yet.
    static func mandelboxDefaultPreset() -> FractalPreset {
        var preset = FractalPreset(name: "Mandelbox")
        preset.fractalType = .mandelbox
        preset.fractalScale = 2.8
        preset.foldingLimit = 1.0
        preset.sphereRadius = 0.5
        preset.minDistance = 0.18
        preset.position = SIMD3<Float>(0, 0, -1.15)
        preset.scale = 1.0
        // The opening scene on a fresh install must open at the Low quality
        // preset: this preset is applied on first launch by restoreLastState
        // (no saved last state), and its DE budget would otherwise stomp the
        // device's Low first-launch defaults back up to a heavier budget.
        preset.fractalIterations = QualityPreset.low.fractalIterations
        preset.maxRaySteps = QualityPreset.low.values(for: .mandelbox).raySteps
        return preset
    }
    
    /// Merge built-in presets with local presets.
    func addBuiltInPresetsIfNeeded() {
        refreshBundledPresets()
    }
    
    // MARK: - Last State Auto-Save/Restore
    
    /// URL for the last state file
    private var lastStateFileURL: URL {
        presetsDirectory.appendingPathComponent("lastState.json")
    }
    
    /// Save current settings as "last state" for restore on next launch
    func saveLastState(from settings: RenderSettings, embeddedFormula: EmbeddedFormula? = nil) {
        let preset = FractalPreset.fromSettings(settings, name: "__lastState__", embeddedFormula: embeddedFormula)
        
        do {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(preset)
            try data.write(to: lastStateFileURL, options: .atomic)
            print("💾 Last state saved")
        } catch {
            print("Failed to save last state: \(error)")
        }
    }
    
    /// Restore last state to settings if available.
    /// Returns the applied preset so callers can restore auxiliary state
    /// (for example embedded custom formulas) alongside render settings.
    /// When no saved state exists, loads and returns the default Mandelbox preset.
    @discardableResult
    func restoreLastState(to settings: RenderSettings) -> FractalPreset? {
        guard FileManager.default.fileExists(atPath: lastStateFileURL.path) else {
            print("ℹ️ No last state found - loading Mandelbox default")
            let defaultPreset = PresetManager.mandelboxDefaultPreset()
            defaultPreset.apply(to: settings, scope: .session)
            return defaultPreset
        }
        
        do {
            let data = try Data(contentsOf: lastStateFileURL)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let preset = try SceneFileCodec.decode(FractalPreset.self, from: data, decoder: decoder)
            preset.apply(to: settings, scope: .session)
            print("✅ Last state restored")
            return preset
        } catch {
            print("Failed to restore last state: \(error)")
            return nil
        }
    }
}
