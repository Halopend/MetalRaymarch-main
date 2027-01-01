import CoreGraphics
import Foundation
import Metal
import Testing
@testable import Threshold

/// What Finder and Quick Look show. The extensions compile these same files, and read the same files of the app.
@Suite("Quick Look", .usesSharedStore, .serialized)
@MainActor
struct QuickLookTests {
    private static func scenes() throws -> [URL] {
        let folder = try #require(Bundle.main.resourceURL), all = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? []
        // The extensions inside the app bring none.
        return all.filter { ["thresh", "threshx"].contains($0.pathExtension) }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }
    /// The brightest channel of each pixel.
    private static func light(_ image: CGImage) throws -> [UInt8] {
        let data = try #require(image.dataProvider?.data as Data?)
        return stride(from: 0, to: data.count, by: 4).map { max(data[$0], data[$0 + 1], data[$0 + 2]) }
    }

    @Test("Every scene of the app that the Verified Engine can draw is drawn, and any other has a card")
    func scenesAreDrawn() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { return }
        let renderer = try HeadlessRenderer(), scenes = try Self.scenes(), size = CGSize(width: 256, height: 256); var empty: [String] = [], drawn = 0
        for url in scenes {
            let name = url.deletingPathExtension().lastPathComponent
            let settings = try #require(ThresholdPreviewRender.settings(at: url), "\(name) does not open").snapshot()
            guard EngineTrial.mayDraw(settings) else { #expect(ThresholdPreviewRender.image(for: url, pixelSize: size) != nil); continue }
            let image = try #require(renderer.render(snapshot: settings, pixelSize: size), "\(name) is not drawn"); drawn += 1
            if try Set(Self.light(image)).count < 8 { empty.append(name) }
        }
        // A scene may start in the dark, waiting for the viewer to move. Most do not.
        #expect(drawn > 40); #expect(empty.count * 4 < scenes.count, "\(empty.count) of \(scenes.count) are empty: \(empty.joined(separator: ", "))")
    }

    @Test("A document that cannot be drawn shows a card")
    func cards() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString), size = CGSize(width: 200, height: 200)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true); defer { try? FileManager.default.removeItem(at: folder) }
        for name in ["Broken.thresh", "Broken.threshanim", "Broken.threshfx", "Broken.other"] {
            let url = folder.appending(path: name); try Data("no".utf8).write(to: url)
            #expect(ThresholdPreviewRender.settings(at: url) == nil)
            let card = try #require(ThresholdPreviewRender.image(for: url, pixelSize: size)); #expect(card.width == 200 && card.height == 200)
        }
    }

    @Test("Post Processing is drawn over the scene")
    func filters() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { return }
        let renderer = try HeadlessRenderer(), size = CGSize(width: 200, height: 200)
        let settings = try #require(Self.scenes().lazy.compactMap { ThresholdPreviewRender.settings(at: $0) }.first { EngineTrial.mayDraw($0.snapshot()) })
        let plain = try Self.light(#require(renderer.render(snapshot: settings.snapshot(), pixelSize: size)))
        settings.edgeDetectionEffect = EdgeDetectionEffect(enabled: true, strength: 1, threshold: 0.02)
        let outlined = try Self.light(#require(renderer.render(snapshot: settings.snapshot(), pixelSize: size)))
        #expect(Set(plain).count > 20); #expect(zip(plain, outlined).contains { Int($0) > Int($1) + 20 })
    }
}
