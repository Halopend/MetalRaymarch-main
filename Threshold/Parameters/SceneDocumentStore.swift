import Foundation

/// Format policy stays with the document. The repository owns filesystem
/// mechanics, never playback, bundle overlays, seeding, or merge clocks.
protocol StoredSceneDocument: Codable, Identifiable, Sendable where ID == UUID {
    var name: String { get set }
    var createdAt: Date { get }
    var categoryPath: [String]? { get set }
    static var storeFormat: ThresholdExportFormat { get }
    mutating func prepareForExport()
}

extension FractalPreset: StoredSceneDocument {
    static var storeFormat: ThresholdExportFormat { .scenePreset }
    func prepareForExport() {} // Its codec already emits the legacy visibility tag.
}

extension AnimationScene: StoredSceneDocument {
    static var storeFormat: ThresholdExportFormat { .animationScene }
    mutating func prepareForExport() {
        if let tag = platformVisibility?.legacyTag,
           !tags.contains(where: { $0.caseInsensitiveCompare(tag) == .orderedSame }) {
            tags.insert(tag, at: 0)
        }
    }
}

enum LibraryFileNames {
    static func stem(_ name: String) -> String {
        let invalid = CharacterSet(charactersIn: "/\\?%*|\"<>:\n\r")
        let cleaned = name.components(separatedBy: invalid).joined()
            .replacingOccurrences(of: " ", with: "_")
            .trimmingCharacters(in: CharacterSet(charactersIn: "._- "))
        return cleaned.isEmpty ? "Untitled" : String(cleaned.prefix(64))
    }
}

/// Cache-derived locations, atomic replacement, attributed deletion, codecs,
/// export, and local recovery snapshots for both scene libraries. Managers
/// retain publication/root-generation policy and their observable collections.
@MainActor
final class SceneDocumentStore<Document: StoredSceneDocument> {
    var cache: [URL: CachedLibraryFile<Document>] = [:]
    var lastWriteError: String?
    var lastBackupAt: Date?
    let encoder = makeEncoder()
    let decoder = makeDecoder()
    private let backupRootOverride: URL?

    init(backupRoot: URL? = nil) { backupRootOverride = backupRoot }

    private struct Mutation: Hashable { let root: URL; let id: UUID }
    private var mutations: [Mutation: UUID] = [:]
    private var cleanups: [UUID: Task<Void, Never>] = [:]
    private var rootObservers: [NSObjectProtocol] = []
    private var queryObservers: [NSObjectProtocol] = []
    /// The query and directory scope share the repository's lifetime.
    /// Each format keeps its own metadata predicate.
    private var query: NSMetadataQuery?
    private var watchedDirectories: [URL] = []
    private static var isPreset: Bool { Document.storeFormat == .scenePreset }

    isolated deinit {
        query?.stop()
        for observer in rootObservers + queryObservers { NotificationCenter.default.removeObserver(observer) }
    }

    func observeRootChanges(_ reload: @escaping @MainActor @Sendable () -> Void) {
        for name in [StorageLocation.rootResolvedNotification, StorageLocation.modeChangedNotification] {
            rootObservers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
                Task { @MainActor in reload() }
            })
        }
    }

    /// Only query gathering runs on the utility queue. Owners retain their
    /// debounce/reload policy and receive events on MainActor.
    @discardableResult
    func watch(directories: [URL], initial: () -> Void,
               reload: @escaping @MainActor @Sendable () -> Void) -> Bool {
        guard watchedDirectories != directories else { return false }
        stopWatching()
        watchedDirectories = directories
        initial()
        let query = NSMetadataQuery()
        query.searchScopes = directories
        if Self.isPreset {
            query.predicate = NSCompoundPredicate(orPredicateWithSubpredicates:
                ThresholdExportFormat.extensions(in: .preset).map {
                    NSPredicate(format: "%K ENDSWITH[c] %@", NSMetadataItemFSNameKey, ".\($0)")
                })
        } else {
            query.predicate = NSPredicate(
                format: "%K BEGINSWITH %@ AND (%K ENDSWITH[c] '.threshanim' OR %K ENDSWITH[c] '.threshanimv')",
                NSMetadataItemPathKey, directories[0].path, NSMetadataItemFSNameKey, NSMetadataItemFSNameKey)
        }
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .utility
        query.operationQueue = queue
        for name in [Notification.Name.NSMetadataQueryDidFinishGathering, .NSMetadataQueryDidUpdate] {
            queryObservers.append(NotificationCenter.default.addObserver(forName: name, object: query, queue: .main) { _ in
                Task { @MainActor in reload() }
            })
        }
        query.start()
        self.query = query
        return true
    }

    func stopWatching() {
        query?.stop()
        query = nil
        for observer in queryObservers { NotificationCenter.default.removeObserver(observer) }
        queryObservers.removeAll()
        watchedDirectories = []
    }

    nonisolated static func makeEncoder(pretty: Bool = true) -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        if pretty { encoder.outputFormatting = [.prettyPrinted, .sortedKeys] }
        return encoder
    }

    nonisolated static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    nonisolated static func directories(_ root: URL) -> [URL] {
        Document.storeFormat == .scenePreset
            ? [StorageLocation.scenesDir(root), StorageLocation.musicPresetsDir(root)]
            : [StorageLocation.animationsDir(root)]
    }

    /// Decode changed library files; directory I/O, hydration checks, reads,
    /// and JSON decoding run off MainActor.
    nonisolated static func scan(_ request: LibraryScanRequest<Document>,
                                progress: @Sendable (Int, Int) -> Void = { _, _ in }) -> LibraryScanResult<Document> {
        let preset = Document.storeFormat == .scenePreset
        if preset { StorageLocation.ensureStoreLayout(at: request.root) }
        let decoder = makeDecoder()
        return LibraryFileScanner.scan(request, directories: directories(request.root),
            extensions: ThresholdExportFormat.extensions(in: Document.storeFormat.category),
            maximumProbeSize: (preset ? 2 : 1) * 1_024 * 1_024, metadataUsesRawURL: preset,
            sortedBy: { a, b in
                if preset { return a.createdAt > b.createdAt }
                if a.name != b.name { return a.name.localizedStandardCompare(b.name) == .orderedAscending }
                return a.id.uuidString < b.id.uuidString
            }, progress: progress
        ) { data, url in
            var document = try SceneFileCodec.decode(Document.self, from: data, decoder: decoder)
            if !preset, DefaultScenes.isDefault(document.id) { return nil }
            document.categoryPath = LibraryIndex.categoryPath(for: url, root: request.root)
            return document
        }
    }

    /// Build `Sanitized_Name_<short-id>.<ext>` so a rename can't collide with
    /// another item sharing the same display name.
    nonisolated static func fileName(_ name: String, id: UUID, ext: String) -> String {
        "\(LibraryFileNames.stem(name))_\(id.uuidString.prefix(8)).\(ext)"
    }

    func directory(for id: UUID, root: URL) -> URL? {
        cache.first { $0.value.record.id == id && StorageLocation.contains($0.key, in: root) }?
            .key.deletingLastPathComponent()
    }

    func categoryPaths(root: URL?) -> [UUID: [String]] {
        guard let root else { return [:] }
        return cache.reduce(into: [:]) { result, entry in
            result[entry.value.record.id] = LibraryIndex.categoryPath(for: entry.key, root: root) ?? []
        }
    }

    /// Static form also serves detached migration/seeding without an owner.
    /// Migration workers own their codecs and never touch observable UI state.
    nonisolated static func write(_ document: Document, root: URL, directory: URL? = nil,
                                 encoder: JSONEncoder = makeEncoder()) throws -> URL {
        let directory = directory ?? directories(root)[0]
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent(fileName(document.name, id: document.id, ext: Document.storeFormat.ext))
        var stored = document
        stored.categoryPath = LibraryIndex.categoryPath(for: url, root: root)
        stored.prepareForExport()
        try SceneFileCodec.encode(stored, encoder: encoder).write(to: url, options: .atomic)
        return url
    }

    func writeNew(_ document: Document, root: URL, directory: URL? = nil) -> URL? {
        do { return try Self.write(document, root: root, directory: directory, encoder: encoder) }
        catch {
            lastWriteError = error.localizedDescription
            print("Failed to write \(Document.storeFormat.ext): \(error.localizedDescription)")
            return nil
        }
    }

    @discardableResult
    func save(_ document: Document, root: URL) -> Bool {
        guard let url = writeNew(document, root: root, directory: directory(for: document.id, root: root)) else { return false }
        remove(ids: [document.id], root: root, excluding: [url])
        return true
    }

    /// Every replacement succeeds or fails independently. Cleanup only sees
    /// successful IDs and excludes every new file, including renamed siblings.
    func saveAll(_ documents: [Document], root: URL) -> Set<UUID> {
        do { try FileManager.default.createDirectory(at: Self.directories(root)[0], withIntermediateDirectories: true) }
        catch { lastWriteError = error.localizedDescription; return [] }
        var saved: Set<UUID> = []
        var urls: Set<URL> = []
        for document in documents {
            if let url = writeNew(document, root: root, directory: directory(for: document.id, root: root)) {
                saved.insert(document.id)
                urls.insert(url)
            }
        }
        remove(ids: saved, root: root, excluding: urls)
        return saved
    }

    /// Preset deletion keeps its off-main decode/main-actor commit boundary.
    /// Animation deletion remains synchronous for its existing callers.
    func remove(ids: Set<UUID>, root: URL, excluding: Set<URL> = []) {
        guard !ids.isEmpty else { return }
        let excluded = Set(excluding.map(\.standardizedFileURL))
        if !Self.isPreset {
            Self.findDeletionCandidates(ids: ids, root: root, excluding: excluded) { _, url in
                try? FileManager.default.removeItem(at: url)
            }
            return
        }
        let token = UUID()
        for id in ids { mutations[Mutation(root: root, id: id)] = token }
        // Utility: awaiting the worker raises it to this task's priority.
        cleanups[token] = Task(priority: .utility) { [weak self] in
            let candidates = await Task.detached(priority: .utility) {
                var found: [UUID: [URL]] = [:]
                Self.findDeletionCandidates(ids: ids, root: root, excluding: excluded) { id, url in
                    found[id, default: []].append(url)
                }
                return found
            }.value
            guard let self else { return }
            // A later save/delete of an ID invalidates that ID's older sweep.
            for (id, urls) in candidates where mutations[Mutation(root: root, id: id)] == token {
                for url in urls { try? FileManager.default.removeItem(at: url) }
            }
            for id in ids where mutations[Mutation(root: root, id: id)] == token {
                mutations.removeValue(forKey: Mutation(root: root, id: id))
            }
            cleanups.removeValue(forKey: token)
        }
    }

    func waitForPendingOperations() async {
        while let task = cleanups.values.first { await task.value }
    }

    private nonisolated static func findDeletionCandidates(ids: Set<UUID>, root: URL,
                                                           excluding: Set<URL>, found: (UUID, URL) -> Void) {
        let decoder = makeDecoder()
        let isPreset = Document.storeFormat == .scenePreset
        let extensions = ThresholdExportFormat.extensions(in: Document.storeFormat.category)
        let keys: Set<URLResourceKey> = [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey,
                                        .fileSizeKey, .totalFileAllocatedSizeKey]
        for directory in directories(root) {
            guard let enumerator = FileManager.default.enumerator(at: directory,
                includingPropertiesForKeys: isPreset ? Array(keys) : nil,
                options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
            while let item = enumerator.nextObject() {
                guard let url = item as? URL, extensions.contains(url.pathExtension.lowercased()),
                      !excluding.contains(url.standardizedFileURL) else { continue }
                if isPreset, let values = try? url.resourceValues(forKeys: keys),
                   StorePlaceholderReadPolicy.requiresHydration(
                    isUbiquitous: values.isUbiquitousItem == true, downloadStatus: values.ubiquitousItemDownloadingStatus) {
                    continue
                }
                if let data = try? Data(contentsOf: url),
                   let document = try? SceneFileCodec.decode(Document.self, from: data, decoder: decoder),
                   ids.contains(document.id) { found(document.id, url) }
            }
        }
    }

    func decode(from url: URL) throws -> Document {
        try SceneFileCodec.decode(Document.self, from: Data(contentsOf: url), decoder: decoder)
    }

    nonisolated static func export(_ document: Document) -> URL? {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(LibraryFileNames.stem(document.name)).\(Document.storeFormat.ext)")
        do {
            var exported = document
            exported.prepareForExport()
            try SceneFileCodec.encode(exported, encoder: makeEncoder()).write(to: url)
            return url
        } catch { print("Failed to export \(Document.storeFormat.ext): \(error)"); return nil }
    }

    /// False while the last snapshot is recent enough that `backup` would
    /// discard its input: lets a caller skip encoding the whole library.
    var isBackupDue: Bool {
        guard let lastBackupAt else { return true }
        return Date().timeIntervalSince(lastBackupAt) >= (Self.isPreset ? 30 : 60)
    }

    func backup(data: Data) {
        let now = Date()
        if let lastBackupAt, now.timeIntervalSince(lastBackupAt) < (Self.isPreset ? 30 : 60) { return }
        lastBackupAt = now
        let directory = (backupRootOverride ?? StorageLocation.shared.backupsRoot)
            .appendingPathComponent(Self.isPreset ? "Presets" : "Scenes", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let stamp = LibraryBackupNames.stamp(now, preset: Self.isPreset)
        let name = "\(Self.isPreset ? "presets" : "scenes")-\(stamp).json"
        do {
            try data.write(to: directory.appendingPathComponent(name), options: .atomic)
            let files = try FileManager.default.contentsOfDirectory(at: directory,
                includingPropertiesForKeys: [.contentModificationDateKey], options: .skipsHiddenFiles)
            let sorted = files.sorted {
                ((try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast)
                    > ((try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast)
            }
            for url in sorted.dropFirst(Self.isPreset ? 24 : 20) { try? FileManager.default.removeItem(at: url) }
        } catch { print("Failed to write/prune \(Document.storeFormat.ext) backup: \(error)") }
    }
}

@MainActor
private enum LibraryBackupNames {
    static let presets: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
    static let animations: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return formatter
    }()
    static func stamp(_ date: Date, preset: Bool) -> String {
        preset ? presets.string(from: date) : animations.string(from: date)
    }
}
