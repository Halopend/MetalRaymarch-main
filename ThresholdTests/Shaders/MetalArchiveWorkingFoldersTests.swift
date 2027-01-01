import Foundation
import Testing
@testable import Threshold

@Suite struct MetalArchiveWorkingFoldersTests {
    private func makeFolder(_ name: String, in root: URL, lastWrite: Date, childWrite: Date? = nil) throws -> URL {
        let folder = root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let child = folder.appendingPathComponent("PersistentState")
        try Data("x".utf8).write(to: child)
        try FileManager.default.setAttributes([.modificationDate: childWrite ?? lastWrite], ofItemAtPath: child.path)
        try FileManager.default.setAttributes([.modificationDate: lastWrite], ofItemAtPath: folder.path)
        return folder
    }

    @Test func removesOnlyFoldersThatCannotBeInUse() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("archive-prune-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let now = Date()
        let boot = now.addingTimeInterval(-24 * 60 * 60)
        let hour: TimeInterval = 60 * 60
        let beforeBoot = try makeFolder("gpuarchiver-aaaaaa", in: root, lastWrite: boot.addingTimeInterval(-hour))
        let sinceBoot = try makeFolder("gpuarchiver-bbbbbb", in: root, lastWrite: now.addingTimeInterval(-hour))
        // Old folder date, but Metal rewrote a file in it after boot.
        let rewritten = try makeFolder("gpuarchiver-cccccc", in: root, lastWrite: boot.addingTimeInterval(-hour),
                                       childWrite: now.addingTimeInterval(-hour))
        let other = try makeFolder("something-else", in: root, lastWrite: boot.addingTimeInterval(-hour))

        let removed = MetalArchiveWorkingFolders.prune(directory: root, now: now, bootTime: boot)

        #expect(removed == 1)
        #expect(!FileManager.default.fileExists(atPath: beforeBoot.path))
        #expect(FileManager.default.fileExists(atPath: sinceBoot.path))
        #expect(FileManager.default.fileExists(atPath: rewritten.path))
        #expect(FileManager.default.fileExists(atPath: other.path))
    }

    @Test func removesFoldersIdlePastTheLimitWithoutABootTime() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("archive-prune-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let now = Date()
        let limit = MetalArchiveWorkingFolders.idleLimit
        let idle = try makeFolder("gpuarchiver-dddddd", in: root, lastWrite: now.addingTimeInterval(-limit - 60))
        let recent = try makeFolder("gpuarchiver-eeeeee", in: root, lastWrite: now.addingTimeInterval(-limit + 60))

        let removed = MetalArchiveWorkingFolders.prune(directory: root, now: now, bootTime: nil)

        #expect(removed == 1)
        #expect(!FileManager.default.fileExists(atPath: idle.path))
        #expect(FileManager.default.fileExists(atPath: recent.path))
    }
}
