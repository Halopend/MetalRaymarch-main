import Foundation
import Testing
@testable import Threshold

@MainActor
@Suite("Shared scene-document persistence", .serialized)
struct SceneDocumentStoreTests {
    @Test("A cached category from the old root cannot redirect current-root single or batch saves")
    func rootChangeBoundaries() async throws {
        try await exerciseRootChange(FractalPreset(name: "Root boundary"))
        try await exerciseRootChange(AnimationScene(name: "Root boundary"))
    }

    private func exerciseRootChange<Document: StoredSceneDocument>(_ document: Document) async throws {
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: temporary) }
        let oldRoot = temporary.appendingPathComponent("old")
        let newRoot = temporary.appendingPathComponent("new")
        let category = SceneDocumentStore<Document>.directories(oldRoot)[0].appendingPathComponent("Category")
        let oldURL = try SceneDocumentStore<Document>.write(document, root: oldRoot, directory: category)
        let original = try Data(contentsOf: oldURL)
        let store = SceneDocumentStore<Document>()
        store.cache[oldURL] = CachedLibraryFile(signature: .init(fileSize: nil, modificationDate: nil), record: document)
        #expect(store.save(document, root: newRoot))
        await store.waitForPendingOperations()
        #expect(try Data(contentsOf: oldURL) == original)
        let newDirectory = SceneDocumentStore<Document>.directories(newRoot)[0]
        let first = newDirectory.appendingPathComponent(SceneDocumentStore<Document>.fileName(
            document.name, id: document.id, ext: Document.storeFormat.ext))
        #expect(try store.decode(from: first).id == document.id)
        var updated = document
        updated.name += " Batch"
        #expect(store.saveAll([updated], root: newRoot) == [document.id])
        await store.waitForPendingOperations()
        let latest = newDirectory.appendingPathComponent(SceneDocumentStore<Document>.fileName(
            updated.name, id: updated.id, ext: Document.storeFormat.ext))
        #expect(try store.decode(from: latest).name == updated.name)
        #expect(try Data(contentsOf: oldURL) == original)
    }

    @Test("Both formats preserve categories, failed replacements, unknown files, and export compatibility")
    func documentContracts() async throws {
        try await exerciseDocuments { name in
            var preset = FractalPreset(name: name)
            preset.platformVisibility = .flat
            return preset
        }
        try await exerciseDocuments { name in
            var animation = AnimationScene(name: name)
            animation.platformVisibility = .flat
            return animation
        }
    }

    private func exerciseDocuments<Document: StoredSceneDocument>(_ make: (String) -> Document) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let nested = SceneDocumentStore<Document>.directories(root)[0].appendingPathComponent("Nested")
        let original = make("Repository \(UUID().uuidString)")
        let firstURL = try SceneDocumentStore<Document>.write(original, root: root, directory: nested)
        let other = make("Other document")
        let otherURL = try SceneDocumentStore<Document>.write(other, root: root, directory: nested)
        let unknown = nested.appendingPathComponent("unknown.future-format")
        let corrupt = nested.appendingPathComponent("corrupt.\(Document.storeFormat.ext)")
        try Data("unrecognized".utf8).write(to: unknown)
        try Data("corrupt".utf8).write(to: corrupt)
        let store = SceneDocumentStore<Document>()
        let stored = try store.decode(from: firstURL)
        #expect(stored.categoryPath == ["Nested"])
        store.cache[firstURL] = CachedLibraryFile(signature: .init(fileSize: nil, modificationDate: nil), record: stored)
        #expect(store.categoryPaths(root: nil).isEmpty)

        var renamed = original
        renamed.name += " Renamed"
        #expect(store.save(renamed, root: root))
        await store.waitForPendingOperations()
        let savedURL = nested.appendingPathComponent(SceneDocumentStore<Document>.fileName(
            renamed.name, id: renamed.id, ext: Document.storeFormat.ext))
        #expect(!FileManager.default.fileExists(atPath: firstURL.path))
        let saved = try store.decode(from: savedURL)
        #expect(saved.id == original.id && saved.categoryPath == ["Nested"])
        let savedData = try Data(contentsOf: savedURL)
        var failed = renamed
        failed.name += " Failed"
        let blockedURL = nested.appendingPathComponent(SceneDocumentStore<Document>.fileName(
            failed.name, id: failed.id, ext: Document.storeFormat.ext))
        try FileManager.default.createDirectory(at: blockedURL, withIntermediateDirectories: true)
        #expect(!store.save(failed, root: root))
        await store.waitForPendingOperations()
        #expect(try Data(contentsOf: savedURL) == savedData)
        #expect(FileManager.default.fileExists(atPath: otherURL.path))
        #expect(try Data(contentsOf: unknown) == Data("unrecognized".utf8))
        #expect(try Data(contentsOf: corrupt) == Data("corrupt".utf8))
        let scanned = SceneDocumentStore<Document>.scan(.init(root: root))
        #expect(Set(scanned.records.map(\.id)) == Set([original.id, other.id]))

        let exported = try #require(SceneDocumentStore<Document>.export(saved))
        defer { try? FileManager.default.removeItem(at: exported) }
        let decoded = try store.decode(from: exported)
        #expect(decoded.id == saved.id && decoded.categoryPath == ["Nested"])
        let json = try SceneFileCodec.jsonData(from: Data(contentsOf: exported))
        let object = try #require(JSONSerialization.jsonObject(with: json) as? [String: Any])
        let tags = object["tags"] as? [String] ?? []
        #expect(tags.contains(PlatformVisibility.flatLegacyTag))
    }

    @Test("Both local backup policies keep their retention limits and throttle")
    func backupContracts() throws {
        try exerciseBackups(FractalPreset.self, directory: "Presets", limit: 24)
        try exerciseBackups(AnimationScene.self, directory: "Scenes", limit: 20)
    }

    private func exerciseBackups<Document: StoredSceneDocument>(_ type: Document.Type,
                                                               directory: String, limit: Int) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let backups = root.appendingPathComponent(directory)
        try FileManager.default.createDirectory(at: backups, withIntermediateDirectories: true)
        for i in 0..<30 {
            let url = backups.appendingPathComponent("archive-\(i).json")
            try Data("archive".utf8).write(to: url)
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: Double(i))], ofItemAtPath: url.path)
        }
        let store = SceneDocumentStore<Document>(backupRoot: root)
        store.backup(data: Data("latest".utf8))
        store.backup(data: Data("throttled".utf8))
        let urls = try FileManager.default.contentsOfDirectory(at: backups, includingPropertiesForKeys: nil)
        #expect(urls.count == limit)
        let payloads = try urls.map { try Data(contentsOf: $0) }
        #expect(payloads.contains(Data("latest".utf8)))
        #expect(!payloads.contains(Data("throttled".utf8)))
        #expect(!FileManager.default.fileExists(atPath: backups.appendingPathComponent("archive-0.json").path))
    }
}
