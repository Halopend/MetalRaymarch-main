import Foundation
import Testing
@testable import Threshold

@Suite("Shared folder scanner — last-good records")
struct LibraryFileScannerTests {
    private struct Record: Codable, Identifiable, Equatable, Sendable {
        let id: UUID
        let name: String
    }

    @Test("Unreadable replacements retain cached records and never remove unknown files")
    func unreadableReplacementPreservesLastGood() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let directory = root.appendingPathComponent("Scenes/Nested", isDirectory: true)
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("Scene.THRESHSCENE")
        let unknown = directory.appendingPathComponent("Untouched.future-format")
        let record = Record(id: UUID(), name: "Last good")
        try JSONEncoder().encode(record).write(to: file, options: .atomic)
        try Data("keep me".utf8).write(to: unknown)

        func scan(_ cached: [URL: CachedLibraryFile<Record>]) -> LibraryScanResult<Record> {
            LibraryFileScanner.scan(
                LibraryScanRequest<Record>(root: root, cachedFiles: cached),
                directories: [root.appendingPathComponent("Scenes")],
                extensions: ThresholdExportFormat.scenePreset.readableExtensions,
                maximumProbeSize: 2 * 1_024 * 1_024,
                sortedBy: { $0.name < $1.name }
            ) { data, _ in try JSONDecoder().decode(Record.self, from: data) }
        }

        let initial = scan([:])
        #expect(initial.records == [record])
        #expect(initial.fileCount == 1)
        let unchanged = scan(initial.cachedFiles)
        #expect(unchanged.records == [record])
        #expect(unchanged.reusedCount == 1)
        try Data("partial external replacement".utf8).write(to: file, options: .atomic)
        let unreadable = scan(unchanged.cachedFiles)
        #expect(unreadable.records == [record])
        #expect(unreadable.cachedFiles[file.standardizedFileURL]?.record == record)
        #expect(unreadable.reusedCount == 1)
        #expect(try Data(contentsOf: unknown) == Data("keep me".utf8))
        #expect(try Data(contentsOf: file) == Data("partial external replacement".utf8))
    }
}
