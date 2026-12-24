//
//  FormulaLibraryStore.swift
//  Threshold
//
//  User-authored custom formulas as standalone `.threshfx` files in the
//  store's Formulas/ subfolder — beside Scenes, Music Presets, and Animations
//  in both the local and iCloud roots, and browsable in Files.app. Before
//  this store existed, custom formulas were discoverable only by scanning
//  scene presets for embedded payloads; the live-code editor needs a real
//  create → save → rename → reload lifecycle.
//

import CryptoKit
import Foundation
import Observation

/// One saved formula file: the decoded payload plus the URL it came from.
// Immutable value graph transferred from the filesystem worker to MainActor.
struct FormulaLibraryEntry: Identifiable, Equatable, @unchecked Sendable {
    let url: URL
    let formula: EmbeddedFormula

    var id: String { url.path }

    static func == (lhs: FormulaLibraryEntry, rhs: FormulaLibraryEntry) -> Bool {
        lhs.url == rhs.url && lhs.formula.shortHash == rhs.formula.shortHash
    }
}

// MARK: - Picker provenance (library vs embedded)

extension EmbeddedFormula {
    /// Warps, surfaces and construction primitives have their own controls.
    /// Nor does what stands in for a missing formula: it is not content.
    var canAppearInFractalMenu: Bool {
        effectKind == .fractal && !isBundledConstructionPrimitive && !isUserPrimitive && !isUnresolved
    }
}

/// Listing a scene's DE leaves the definition in the document that owns it.
enum EffectProvenance: Equatable {
    /// Ships with the app as a formula file: managed like a built-in, with
    /// no file of the user's behind it.
    case bundled
    case library(URL)
    /// Carried by the open scene only: usable there, offered nowhere else
    /// until the user imports it to the library.
    case openScene

    var isLibrary: Bool {
        if case .library = self { return true }
        return false
    }
}

/// One row in the effects picker.
struct EffectPickerEntry: Identifiable, Equatable {
    let formula: EmbeddedFormula
    let provenance: EffectProvenance
    /// For the open scene's row: the library's formula of the same identity
    /// when its code differs, which this row stands in for.
    var libraryVersion: EmbeddedFormula? = nil
    /// For the open scene's row: the app ships other code under this
    /// identity, listed beside it.
    var differsFromBuiltIn = false

    /// Where the row comes from, so two files holding the same code stay two
    /// rows and the scene's row is never mistaken for a file's.
    var id: String {
        switch provenance {
        case .bundled: return "bundled|\(formula.id)"
        case .library(let url): return url.path
        case .openScene: return "openScene"
        }
    }
    var isLibrary: Bool { provenance.isLibrary }
    /// Managed content, the app's or the library's, as against a copy only
    /// the open scene carries.
    var isManaged: Bool { provenance != .openScene }

    /// Caption telling the user where this effect comes from.
    var provenanceLabel: String {
        switch provenance {
        case .bundled: return String(localized: "Built-in")
        case .library: return String(localized: "Library")
        case .openScene:
            if differsFromBuiltIn { return String(localized: "This Scene, differs from built-in") }
            return libraryVersion == nil ? String(localized: "This Scene")
                : String(localized: "This Scene, differs from library")
        }
    }

    /// A scene's own formula wears a link, unlike a standalone file.
    var provenanceIcon: String {
        switch provenance {
        case .bundled, .library: return formula.effectKind.icon
        case .openScene: return "link"
        }
    }
}

/// A kind-grouped block of picker entries.
struct EffectPickerSection: Identifiable, Equatable {
    let kind: EffectKind
    let entries: [EffectPickerEntry]

    var id: String { kind.rawValue }
    var title: String { kind.librarySectionTitle }
}

/// Builds the picker from library files, plus the open scene's own formula
/// while it is not in the library.
enum EffectPickerCatalog {

    /// Reusable rows: every library `.threshfx` file.
    static func libraryEntries(_ entries: [FormulaLibraryEntry]) -> [EffectPickerEntry] {
        entries.map { EffectPickerEntry(formula: $0.formula, provenance: .library($0.url)) }
    }

    /// One row per formula: the library, plus the formula the open scene
    /// carries when the library does not hold the same code. Code is compared
    /// without comments or spacing, so a copy that only reads differently is
    /// the library's row. A scene copy whose code really differs from the
    /// library formula of the same identity takes that row's place; what the
    /// app ships is always offered, so there the copy is a second row. Other
    /// scenes' formulas are never listed: a formula reaches other scenes only
    /// by being imported to the library.
    ///
    /// Formulas that ship with the app come first and are rows like the
    /// library's. A library file is still listed under an id the app ships,
    /// after the app's row: the app's version is the one scenes resolve to.
    ///
    /// `active` is the open scene's formula, in use or not.
    static func menuEntries(bundled: [EmbeddedFormula] = [], library: [FormulaLibraryEntry],
                            active: EmbeddedFormula?) -> [EffectPickerEntry] {
        var entries = bundled.filter(\.canAppearInFractalMenu)
            .map { EffectPickerEntry(formula: $0, provenance: .bundled) } + libraryEntries(library)
        guard let active, active.canAppearInFractalMenu else { return entries }
        guard !entries.contains(where: { $0.formula.isSameCode(as: active) }) else { return entries }
        if let index = entries.firstIndex(where: { $0.isLibrary && $0.formula.id == active.id }) {
            entries[index] = EffectPickerEntry(formula: active, provenance: .openScene,
                                               libraryVersion: entries[index].formula)
        } else {
            entries.append(EffectPickerEntry(formula: active, provenance: .openScene,
                                             differsFromBuiltIn: entries.contains { $0.formula.id == active.id }))
        }
        return entries
    }

    /// The one row that stands for the formula in use: of those with its code,
    /// the scene's own, else the one of the same identity, else the first.
    static func selectedEntryID(in entries: [EffectPickerEntry], active: EmbeddedFormula?) -> String? {
        guard let active else { return nil }
        let matching = entries.filter { $0.formula.isSameCode(as: active) }
        return (matching.first { !$0.isManaged }
            ?? matching.first { $0.formula.id == active.id }
            ?? matching.first)?.id
    }

    /// Kinds present, in a stable display order, each with its entries sorted
    /// by name.
    static func sections(_ entries: [EffectPickerEntry]) -> [EffectPickerSection] {
        var byKind: [EffectKind: [EffectPickerEntry]] = [:]
        for entry in entries {
            byKind[entry.formula.effectKind, default: []].append(entry)
        }
        let orderedKinds = EffectKind.libraryOrder
            + byKind.keys.filter { !EffectKind.libraryOrder.contains($0) }
        return orderedKinds.compactMap { kind in
            guard let items = byKind[kind], !items.isEmpty else { return nil }
            return EffectPickerSection(
                kind: kind,
                entries: items.sorted {
                    $0.formula.name.localizedStandardCompare($1.formula.name) == .orderedAscending
                }
            )
        }
    }
}

@MainActor
@Observable
final class FormulaLibraryStore {

    /// Library entries sorted by formula name, deduplicated by formula id
    /// (one file per formula identity — a duplicate with unchanged source is
    /// still a distinct library entry, unlike the shortHash dedupe used for
    /// scene-embedded discovery). Corrupt or non-decoding files are skipped,
    /// never fatal.
    private(set) var entries: [FormulaLibraryEntry] = [] { didSet { entriesRevision &+= 1 } }
    /// Counts changes to `entries`, for whatever is built from them once.
    @ObservationIgnored private(set) var entriesRevision = 0

    // nonisolated(unsafe): only written once during MainActor init and read
    // in deinit for removal — no concurrent access is possible.
    @ObservationIgnored nonisolated(unsafe) private var observers: [any NSObjectProtocol] = []
    private let storage: StorageLocation

    // Scan generation: bumped on every reload; a detached scan applies only
    // while its generation is still current, so a root change mid-scan can
    // never install a stale snapshot. `scanTask` lets tests await the flight.
    @ObservationIgnored private var scanGeneration: UInt64 = 0
    @ObservationIgnored private(set) var scanTask: Task<Void, Never>?
    @ObservationIgnored private var entriesRoot: URL?
    private let scan: @Sendable (URL) async -> [FormulaLibraryEntry]
    /// True once any scan (sync or async) has applied. Guards the mutation
    /// fast path: before the first apply, `entries` is not yet disk truth, so
    /// `save` falls back to a synchronous rescan to locate overwrite targets.
    @ObservationIgnored private var initialScanApplied = false
    /// Files a scan found but could not read because iCloud has not brought
    /// them down yet. Their download is requested and the scan repeats.
    @ObservationIgnored private var pendingDownloads = 0
    @ObservationIgnored private var downloadRetries = 0
    @ObservationIgnored private var downloadRetryTask: Task<Void, Never>?
    /// Called after `entries` changes, so an open scene that names a formula
    /// that was missing can take it up.
    @ObservationIgnored var onEntriesChanged: (@MainActor () -> Void)?

    /// A scan of the active store has applied, so `entries` is what was on
    /// disk then.
    var hasScanned: Bool { initialScanApplied && entriesRoot == formulasDirectory }

    /// Whether `entries` is the whole library of the active store: false
    /// while the store is unresolved, its first scan has not applied, or a
    /// formula is still downloading. A formula absent meanwhile is not known
    /// to be missing.
    var isComplete: Bool {
        formulasDirectory != nil && initialScanApplied && entriesRoot == formulasDirectory && pendingDownloads == 0
    }

    init(storage: StorageLocation = .shared,
         scan: @escaping @Sendable (URL) async -> [FormulaLibraryEntry] = FormulaLibraryStore.scanOffMain) {
        self.storage = storage
        self.scan = scan
        reload()
        for name in [StorageLocation.rootResolvedNotification, StorageLocation.modeChangedNotification] {
            observers.append(NotificationCenter.default.addObserver(
                forName: name, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.reload() }
            })
        }
    }

    deinit {
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    // MARK: - Paths

    private var formulasDirectory: URL? {
        storage.activeRoot.map(StorageLocation.formulasDir)
    }

    // MARK: - Loading

    /// Rescan the library off the main actor. Directory I/O, iCloud hydration
    /// checks, reads, and JSON decoding all run detached; only the resulting
    /// `entries` assignment hops back to MainActor. Previously this decoded
    /// every `.threshfx` file synchronously at init and on every root/mode
    /// notification — a multi-second main-actor stall that hitched the render
    /// loop (and the music-reactive visuals) while the library was indexing.
    /// A stale scan is discarded by generation.
    func reload() {
        invalidateScan()
        if entriesRoot != formulasDirectory {
            entries = []
            initialScanApplied = false
            entriesRoot = formulasDirectory
        }
        guard let dir = formulasDirectory else {
            initialScanApplied = true
            entries = []
            return
        }
        let generation = scanGeneration
        let scan = self.scan
        scanTask = Task { [weak self] in
            let scanned = await scan(dir)
            let pending = await Task.detached(priority: .utility) { Self.requestDownloads(in: dir) }.value
            guard !Task.isCancelled else { return }
            self?.apply(scanned, generation: generation, directory: dir, pendingDownloads: pending)
        }
    }

    /// Asks iCloud for every formula file that is not on this device yet and
    /// returns how many there are. The scan skips such files rather than
    /// block on them, so without this a formula made on another device would
    /// never arrive here.
    private nonisolated static func requestDownloads(in dir: URL) -> Int {
        let keys: [URLResourceKey] = [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey]
        guard let enumerator = FileManager.default.enumerator(
            at: dir, includingPropertiesForKeys: keys, options: [.skipsPackageDescendants]) else { return 0 }
        var count = 0
        for case let url as URL in enumerator {
            let name = url.lastPathComponent.lowercased()
            // A file not yet downloaded can be listed as `.Name.threshfx.icloud`.
            guard name.hasSuffix(".threshfx") || name.hasSuffix(".threshfx.icloud") else { continue }
            let values = try? url.resourceValues(forKeys: Set(keys))
            guard values?.isUbiquitousItem == true else { continue }
            let status = values?.ubiquitousItemDownloadingStatus
            if status == .current || status == .downloaded { continue }
            try? FileManager.default.startDownloadingUbiquitousItem(at: url)
            count += 1
        }
        return count
    }

    /// Returns once a scan of the active store has applied, or there is no
    /// scan left to wait for. A scan replaced by a later one is not the end
    /// of the wait.
    func waitUntilScanned() async {
        while !(initialScanApplied && entriesRoot == formulasDirectory), let task = scanTask {
            await task.value
            if scanTask == nil { break }
        }
    }

    private func invalidateScan() {
        scanGeneration &+= 1
        scanTask?.cancel()
        scanTask = nil
    }

    nonisolated private static func scanOffMain(_ directory: URL) async -> [FormulaLibraryEntry] {
        await Task.detached(priority: .utility) { scanFormulaLibrary(directory: directory) }.value
    }

    /// Synchronous rescan — for tests and callers that need the snapshot now.
    /// Same trade-off as `PresetManager.loadPresetsNow`: does the full decode
    /// on the calling actor, so reserve it for tooling and one-shot flows.
    func reloadNow() {
        invalidateScan()
        entriesRoot = formulasDirectory
        guard let dir = formulasDirectory else {
            initialScanApplied = true
            entries = []
            return
        }
        entries = Self.scanFormulaLibrary(directory: dir)
        pendingDownloads = Self.requestDownloads(in: dir)
        initialScanApplied = true
        onEntriesChanged?()
    }

    /// Awaits the most recently scheduled async scan (no-op when none is
    /// in flight) — deterministic hook for tests observing the detached path.
    func waitForScan() async {
        await scanTask?.value
    }

    private func apply(_ scanned: [FormulaLibraryEntry], generation: UInt64, directory: URL,
                       pendingDownloads pending: Int = 0) {
        guard generation == scanGeneration, directory == formulasDirectory else { return }
        entries = scanned
        entriesRoot = directory
        initialScanApplied = true
        pendingDownloads = pending
        onEntriesChanged?()
        // Look again while downloads are on their way: a few times here, and
        // after that whenever the stores are reloaded.
        downloadRetryTask?.cancel()
        if pending == 0 { downloadRetries = 0; return }
        guard downloadRetries < 24 else { return }
        downloadRetries += 1
        downloadRetryTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled else { return }
            self?.reload()
        }
    }

    /// Full scan of `dir`: enumerate `.threshfx` files, skip un-hydrated
    /// iCloud placeholders, decode, dedupe by formula id (newest modified
    /// wins), sort by name. Non-throwing: unreadable or corrupt files are
    /// skipped, never fatal. `nonisolated` so `reload` can run it detached.
    private nonisolated static func scanFormulaLibrary(directory dir: URL) -> [FormulaLibraryEntry] {
        let fm = FileManager.default
        // Recursive: every folder below Formulas/ is a user category.
        let urls = (fm.enumerator(at: dir, includingPropertiesForKeys: [
            .isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey,
            .contentModificationDateKey
        ], options: [.skipsHiddenFiles, .skipsPackageDescendants])?
            .compactMap { $0 as? URL } ?? [])
            .filter { $0.pathExtension.lowercased() == "threshfx" }

        var bestByID: [String: (url: URL, modified: Date)] = [:]
        var loaded: [FormulaLibraryEntry] = []
        for url in urls.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            // iCloud placeholder policy (ported from PresetManager): reading an
            // un-hydrated placeholder synchronously materializes it — a
            // MainActor-blocked multi-second stall that also made the entry
            // "vanish" (so `save()` would then write a duplicate-id file).
            // Skip placeholders until the system hydrates them.
            let values = try? url.resourceValues(forKeys: [
                .isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey
            ])
            if values?.isUbiquitousItem == true {
                let status = values?.ubiquitousItemDownloadingStatus
                guard status == .current || status == .downloaded else { continue }
            }
            guard let formula = (try? EmbeddedFormulaContainer.decode(fromContainerAt: url))?.formula else {
                continue
            }
            // One file per formula id — post-hydration duplicates (the same id
            // saved to a second file while a placeholder was skipped) keep the
            // NEWEST content instead of the alphabetically-first file.
            let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?
                .contentModificationDate ?? .distantPast
            if let existing = bestByID[formula.id] {
                if existing.modified >= modified { continue }
                loaded.removeAll { $0.url == existing.url }
            }
            bestByID[formula.id] = (url, modified)
            loaded.append(FormulaLibraryEntry(url: url, formula: formula))
        }
        return loaded.sorted {
            $0.formula.name.localizedCaseInsensitiveCompare($1.formula.name) == .orderedAscending
        }
    }

    /// The library entry currently persisted for `shortHash`, if any.
    func entry(withHash shortHash: String) -> FormulaLibraryEntry? {
        entries.first { $0.formula.shortHash == shortHash }
    }

    // MARK: - Lifecycle

    /// Persist `formula` as a new library file (or overwrite the file already
    /// holding this formula id). Returns the saved entry.
    ///
    /// What stands in for a missing formula is never saved. A formula under
    /// an id the app ships whose code or controls differ is saved as the
    /// user's own, under another id (`libraryForm(of:)`). The entry returned
    /// holds the formula as saved: a caller that goes on using the formula
    /// (the editor, the open scene) uses that one, so the scene names the
    /// library's file and the next save lands on it.
    @discardableResult
    func save(_ original: EmbeddedFormula) throws -> FormulaLibraryEntry {
        guard !original.isUnresolved else {
            throw EmbeddedFormula.ValidationError.unresolvedReference(original.name)
        }
        let formula = Self.libraryForm(of: original)
        guard let dir = formulasDirectory else {
            throw CocoaError(.fileNoSuchFile)
        }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        // One file per formula id: an in-place edit (same id, new source)
        // replaces its own file rather than accumulating stale versions.
        // Until the first scan applies, `entries` is not disk truth, so fall
        // back to a synchronous rescan (first save after launch only — the
        // case where an async init scan is still in flight).
        if !initialScanApplied || entriesRoot != dir { reloadNow() }
        let existing = entries.first { $0.formula.id == formula.id }?.url
        let url = existing ?? uniqueURL(for: formula.name, in: dir)

        let data = try EmbeddedFormulaContainer(formula: formula).encode()
        try data.write(to: url, options: .atomic)
        upsert(FormulaLibraryEntry(url: url, formula: formula))
        return entries.first { $0.formula.id == formula.id }
            ?? FormulaLibraryEntry(url: url, formula: formula)
    }

    /// `formula` under the id the library files it under. That is its own id,
    /// except for one under an id the app ships whose code or controls
    /// differ: the app's version is what every scene resolves that id to, so
    /// a file under it would be hidden by it. Such a formula becomes the
    /// user's own under an id made from the shipped id and its code, so the
    /// same code always lands on the same file (a second import, a storage
    /// switch) instead of adding a copy each time.
    nonisolated static func libraryForm(of original: EmbeddedFormula,
                                        shipped: EffectCatalog = .shipped) -> EmbeddedFormula {
        guard !original.isUnresolved,
              let managed = shipped.managed(original.effectKind, id: original.id),
              !managed.isSameVersion(as: original) else { return original }
        var formula = original
        formula.id = variantID(of: original)
        return formula
    }

    /// The identity of the user's own variant of `original`, the same for the
    /// same code.
    nonisolated static func variantID(of original: EmbeddedFormula) -> String {
        let seed = "\(original.effectKind.rawValue)|\(original.id)|\(original.codeFingerprint)"
        let digest = SHA256.hash(data: Data(seed.utf8)).map { String(format: "%02x", $0) }.joined()
        return "user.\(digest.prefix(32))"
    }

    /// Rename the entry's display name; the file moves to match.
    func rename(_ entry: FormulaLibraryEntry, to newName: String) throws {
        try requireActiveEntry(entry)
        var formula = entry.formula
        formula.name = newName
        let dir = entry.url.deletingLastPathComponent()
        let destination = uniqueURL(for: newName, in: dir, excluding: entry.url)

        let data = try EmbeddedFormulaContainer(formula: formula).encode()
        try data.write(to: destination, options: .atomic)
        if destination != entry.url {
            try? FileManager.default.removeItem(at: entry.url)
        }
        if !initialScanApplied { reloadNow() } else {
            upsert(FormulaLibraryEntry(url: destination, formula: formula))
        }
    }

    /// Duplicate as a new formula identity (fresh id, " Copy" suffix).
    @discardableResult
    func duplicate(_ entry: FormulaLibraryEntry) throws -> FormulaLibraryEntry {
        var copy = entry.formula
        copy.id = "user.\(UUID().uuidString.lowercased())"
        copy.name = "\(entry.formula.name) Copy"
        return try save(copy)
    }

    func delete(_ entry: FormulaLibraryEntry) throws {
        try requireActiveEntry(entry)
        // Scenes may reference this formula and hold no copy of it, so it
        // goes to the Trash where the system has one, to be put back if a
        // scene turns out to need it.
        do { try FileManager.default.trashItem(at: entry.url, resultingItemURL: nil) }
        catch { try FileManager.default.removeItem(at: entry.url) }
        if !initialScanApplied { reloadNow(); return }
        entries.removeAll { $0.url == entry.url }
        onEntriesChanged?()
        // If a same-id duplicate file survives elsewhere (post-hydration
        // dupes), it must now surface as the id's representative — let the
        // off-main scan reconcile it instead of decoding synchronously.
        reload()
    }

    /// In-place entry update after a targeted write: one file per formula id,
    /// newest content wins — exactly what a full scan would conclude, without
    /// rescanning (and re-decoding) the whole library on the main actor.
    private func upsert(_ entry: FormulaLibraryEntry) {
        invalidateScan()
        entries.removeAll { $0.formula.id == entry.formula.id || $0.url == entry.url }
        entries.append(entry)
        entries.sort { $0.formula.name.localizedCaseInsensitiveCompare($1.formula.name) == .orderedAscending }
        onEntriesChanged?()
    }

    /// Brings formulas from another store into this one when the stores are
    /// switched: scenes that move over name their formulas by id, and would
    /// find nothing here otherwise. A formula this store already has is kept,
    /// under the id it would be filed under, so switching back and forth
    /// adds nothing twice.
    func adopt(_ formulas: [EmbeddedFormula]) {
        if !initialScanApplied || entriesRoot != formulasDirectory { reloadNow() }
        for formula in formulas.map({ Self.libraryForm(of: $0) }) where !entries.contains(where: {
            $0.formula.id == formula.id && $0.formula.effectKind == formula.effectKind
        }) {
            _ = try? save(formula)
        }
    }

    // MARK: - Helpers

    private func requireActiveEntry(_ entry: FormulaLibraryEntry) throws {
        guard let dir = formulasDirectory, StorageLocation.contains(entry.url, in: dir) else {
            throw CocoaError(.fileNoSuchFile)
        }
    }

    private func uniqueURL(for name: String, in dir: URL, excluding: URL? = nil) -> URL {
        let stem = PresetManager.sanitizedExportFileNameStem(name)
        var candidate = dir.appendingPathComponent("\(stem).threshfx")
        var counter = 2
        while candidate != excluding, FileManager.default.fileExists(atPath: candidate.path) {
            candidate = dir.appendingPathComponent("\(stem)-\(counter).threshfx")
            counter += 1
        }
        return candidate
    }
}
