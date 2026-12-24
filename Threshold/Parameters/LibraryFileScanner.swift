import Foundation

struct LibraryFileSignature: Equatable, Sendable {
    let fileSize: Int?
    let modificationDate: Date?
}

struct CachedLibraryFile<Record: Sendable>: Sendable {
    let signature: LibraryFileSignature
    let record: Record
}

/// Immutable input transferred to a detached scan. Root/generation ownership
/// remains with the manager that requested it; results never publish themselves.
struct LibraryScanRequest<Record: Sendable>: Sendable {
    let root: URL
    var cachedFiles: [URL: CachedLibraryFile<Record>] = [:]
    var placeholderFallbacksByFileName: [String: Record] = [:]
    var allowsPlaceholderProbe = false
    var failedPlaceholderProbeURLs: Set<URL> = []
}

struct LibraryScanResult<Record: Sendable>: Sendable {
    var records: [Record] = []
    /// Display-only bundle values for present but unreadable seeded files.
    /// These never enter the cache or participate in writes/deletion decisions.
    var placeholderFallbacks: [Record] = []
    var cachedFiles: [URL: CachedLibraryFile<Record>] = [:]
    var fileCount = 0
    var decodedCount = 0
    var reusedCount = 0
    var pendingDownloadCount = 0
    var retryablePlaceholderCount = 0
    var failedPlaceholderProbeURLs: Set<URL> = []
    var cancelled = false
}

/// Shared read-only scan policy for folder-backed value records. Format adapters
/// own decoding, acceptance, category stamping, sort order, and probe size. The
/// scanner owns enumeration, signatures, hydration, cache reuse, and cancellation.
enum LibraryFileScanner {
    private static let resourceKeys: Set<URLResourceKey> = [
        .contentModificationDateKey, .fileSizeKey, .fileAllocatedSizeKey,
        .isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey
    ]

    static func scan<Record: Identifiable & Sendable>(
        _ request: LibraryScanRequest<Record>,
        directories: [URL],
        extensions: [String],
        maximumProbeSize: Int,
        metadataUsesRawURL: Bool = false,
        sortedBy order: (Record, Record) -> Bool,
        supersedes: ((Record, Record) -> Bool)? = nil,
        progress: @Sendable (Int, Int) -> Void = { _, _ in },
        decode: (Data, URL) throws -> Record?
    ) -> LibraryScanResult<Record> where Record.ID == UUID {
        var urls: [URL] = []
        for directory in directories {
            guard let enumerator = FileManager.default.enumerator(
                at: directory, includingPropertiesForKeys: Array(resourceKeys),
                options: [.skipsHiddenFiles, .skipsPackageDescendants]
            ) else { continue }
            for case let url as URL in enumerator where extensions.contains(url.pathExtension.lowercased()) {
                urls.append(url)
            }
        }
        urls.sort { $0.path < $1.path }
        var result = LibraryScanResult<Record>(
            fileCount: urls.count,
            failedPlaceholderProbeURLs: request.failedPlaceholderProbeURLs
        )
        var records: [UUID: Record] = [:]
        // Two files can hold one id (the same scene under both written
        // extensions, when another build re-created one beside the other).
        // `supersedes(candidate, kept)` then picks, instead of file order.
        func keep(_ record: Record) {
            if let kept = records[record.id], let supersedes, !supersedes(record, kept) { return }
            records[record.id] = record
        }
        var fallbacks: [UUID: Record] = [:]
        var didProbePlaceholder = false
        var lastProgress = ContinuousClock.now
        progress(0, urls.count)

        for (index, rawURL) in urls.enumerated() {
            defer {
                if index == urls.count - 1 || lastProgress.duration(to: .now) >= .milliseconds(150) {
                    progress(index + 1, urls.count)
                    lastProgress = .now
                }
            }
            if Task.isCancelled {
                result.cachedFiles = request.cachedFiles
                result.cancelled = true
                return result
            }
            let url = rawURL.standardizedFileURL
            // Preserve each format adapter's existing metadata-cache behavior.
            let metadataURL = metadataUsesRawURL ? rawURL : url
            let values = try? metadataURL.resourceValues(forKeys: resourceKeys)
            let signature = LibraryFileSignature(fileSize: values?.fileSize, modificationDate: values?.contentModificationDate)
            let cached = request.cachedFiles[url]
            if let cached, cached.signature == signature {
                result.cachedFiles[url] = cached
                keep(cached.record)
                result.reusedCount += 1
                continue
            }

            let status = values?.ubiquitousItemDownloadingStatus
            var isPlaceholderProbe = false
            if StorePlaceholderReadPolicy.requiresHydration(
                isUbiquitous: values?.isUbiquitousItem == true, downloadStatus: status
            ) {
                try? FileManager.default.startDownloadingUbiquitousItem(at: url)
                result.pendingDownloadCount += 1
                if let fallback = request.placeholderFallbacksByFileName[url.lastPathComponent] {
                    fallbacks[fallback.id] = fallback
                }
                let mayProbe = !result.failedPlaceholderProbeURLs.contains(url)
                    && StorePlaceholderReadPolicy.canProbeUnknownStatus(
                        downloadStatus: status, fileSize: values?.fileSize,
                        allocatedSize: values?.fileAllocatedSize, maximumSize: maximumProbeSize
                    )
                if request.allowsPlaceholderProbe, !didProbePlaceholder, mayProbe {
                    didProbePlaceholder = true
                    isPlaceholderProbe = true
                } else {
                    if let cached {
                        result.cachedFiles[url] = cached
                        keep(cached.record)
                        result.reusedCount += 1
                    }
                    if status == nil, mayProbe { result.retryablePlaceholderCount += 1 }
                    continue
                }
            }

            guard let data = try? Data(contentsOf: url, options: [.mappedIfSafe]),
                  let record = try? decode(data, url) else {
                if isPlaceholderProbe { result.failedPlaceholderProbeURLs.insert(url) }
                // External atomic replacement can race a read. Keep the last
                // good record until a subsequent successful scan, never infer
                // deletion from an unreadable or unknown payload.
                if let cached {
                    result.cachedFiles[url] = cached
                    keep(cached.record)
                    result.reusedCount += 1
                }
                continue
            }
            result.decodedCount += 1
            result.cachedFiles[url] = CachedLibraryFile(signature: signature, record: record)
            keep(record)
        }
        result.records = records.values.sorted(by: order)
        result.placeholderFallbacks = fallbacks.values.sorted(by: order)
        return result
    }
}
