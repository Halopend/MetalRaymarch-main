import Foundation
import Testing
@testable import Threshold

@Suite("Vision Pro library and startup defaults")
struct VisionProDefaultsTests {
    @Test("Ambient Blur is bundled and tagged Traditional, so the Traditional filter keeps it")
    func ambientBlurIsTraditional() throws {
        let scene = try #require(DefaultScenes.all().first { $0.id == UUID(uuidString: "57C9BF90-9C33-44FB-A81F-6811FDE1746A") })
        #expect(scene.name == "Ambient blur")
        #expect(SceneTagging.contains(scene.tags, tag: SceneTagging.traditionalTag))
        #expect(scene.keyframes.count >= 2, "the library only lists animations with two or more keyframes")
    }

    @Test("The startup scene resolves from the bundle and is tagged Traditional")
    @MainActor
    func startupSceneResolves() throws {
        let settings = RenderSettings()
        let preset = try #require(PresetManager().applyVisionStartupScene(to: settings))
        #expect(preset.id == PresetManager.visionStartupSceneID)
        #expect(SceneTagging.contains(preset.tags, tag: SceneTagging.traditionalTag))
        #expect(preset.embeddedFormula == nil)
    }
}
