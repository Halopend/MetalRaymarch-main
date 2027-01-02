import Foundation
import Metal
import Testing
import simd
@testable import Threshold

@Suite("Walk between scenes", .usesSharedStore, .serialized)
@MainActor
struct SceneWalkTests {
    private static func scenes() throws -> [FractalPreset] {
        let folder = try #require(Bundle.main.resourceURL), all = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? []
        return all.filter { ["thresh", "threshx"].contains($0.pathExtension) }.sorted { $0.path < $1.path }.compactMap { ThresholdPreviewRender.openScene(at: $0)?.scene }
    }
    /// A scene as an animation of one keyframe, as the app captures it.
    private static func captured(_ preset: FractalPreset) throws -> (scene: AnimationScene, space: WalkSpace, values: [Float]) {
        let settings = RenderSettings(); preset.apply(to: settings)
        let keyframe = AnimationKeyframe(from: settings, name: "Start", duration: 0)
        var scene = AnimationScene(name: preset.name, initialKeyframe: keyframe, fractalType: settings.fractalType)
        scene.baseline = SceneState(capturing: settings); scene.embeddedFormula = preset.fractalType == .custom ? preset.embeddedFormula : nil
        let space = try #require(WalkSpace(settings.fractalType, scene.embeddedFormula))
        return (scene, space, try #require(space.values(of: keyframe)))
    }

    /// A picture that is calm but for a round patch in the middle, where every step shows something else.
    nonisolated private static func rough(_ places: [[Float]]) -> [[Float]] {
        places.map { p in
            let inside = max(0, 1 - simd_length(SIMD2(p[0] - 0.5, p[1] - 0.5)) / 0.3)
            return (0..<96).map { i in 0.5 + 0.1 * p[0] + 0.35 * min(3 * inside, 1) * sin(Float(i) * 1.7 + 90 * p[0] + 70 * p[1]) }
        }
    }

    @Test("It goes around a place where the picture changes wildly, ends exactly where it should, and finds the same path again")
    func goesAround() async throws {
        func found() async throws -> PathWalker.Result {
            var walker = PathWalker(extent: [1, 1], unlike: 0.3) { Self.rough($0) }; walker.time = .seconds(60); walker.rounds = 80
            return try await walker.walk(from: [0.1, 0.5], to: [0.9, 0.52])
        }
        let result = try await found(), walked = result.walked
        #expect(!result.isStraight); #expect(walked.changes < 0.5 * result.straight.changes, "\(walked.changes) against \(result.straight.changes)")
        #expect(walked.places.count == 65 && walked.places.first == [0.1, 0.5] && walked.places.last == [0.9, 0.52])
        #expect(walked.places.allSatisfy { $0.allSatisfy { (0...1).contains($0) } })
        #expect(try await found() == result)
    }

    @Test("Where nothing is in the way, or there is nowhere to go, the straight line stays")
    func straight() async throws {
        var walker = PathWalker(extent: [1, 1], unlike: 0.3) { $0.map { p in [Float](repeating: 0.2 + 0.5 * p[0], count: 96) } }; walker.rounds = 10
        let result = try await walker.walk(from: [0.1, 0.5], to: [0.9, 0.5])
        #expect(abs(result.walked.changes - result.straight.changes) < 0.02); #expect(abs(result.straight.changes - 0.4 / 0.3) < 0.02)
        let still = try await walker.walk(from: [0.1, 0.5], to: [0.1, 0.5]); #expect(still.isStraight && still.walked.changes == 0)
    }

    @Test("The numbers read from a scene's file are those it opens with")
    func numbers() throws {
        var read = 0
        for preset in try Self.scenes() {
            guard WalkSpace(preset.fractalType, preset.embeddedFormula) != nil else { continue }
            let (_, space, opened) = try Self.captured(preset); var covered = space; covered.cover([opened])
            let values = space.values(of: preset); read += 1
            for number in covered.numbers { #expect(abs(values[number.slot] - opened[number.slot]) < 1e-5, "\(preset.name), number \(number.slot)") }
            #expect(space.isSame(values, opened) && space.reaches(values, from: opened))
        }
        #expect(read > 30)
    }

    @Test("From A Space Ring Odyssey to Blinky it changes the picture far less than going straight")
    func realScenes() async throws {
        guard MTLCreateSystemDefaultDevice() != nil else { return }
        let all = try Self.scenes(), start = try #require(all.first { $0.name.contains("Space Ring") }), goal = try #require(all.first { $0.name.contains("Blinky") })
        let (scene, found, from) = try Self.captured(start); var space = found
        let to = space.values(of: goal); space.cover([from, to])
        let pictures = try await WalkPictures(SceneWalker.settings(of: scene, at: scene.keyframes[0]), eye: SIMD3(0, 0, 3), space: space, base: from)
        var walker = PathWalker(extent: space.numbers.map(\.extent), unlike: pictures.unlike) { try await pictures.look($0) }; walker.time = .seconds(8)
        let result = try await walker.walk(from: space.place(from), to: space.place(to))
        print("Walked \(result.walked.changes) jump \(result.walked.jump) blank \(result.walked.blank), straight \(result.straight.changes) jump \(result.straight.jump) blank \(result.straight.blank)")
        #expect(result.walked.changes < 0.6 * result.straight.changes)
        #expect(zip(space.values(result.walked.places.last!, over: from), to).enumerated().allSatisfy { i, pair in !space.numbers.contains { $0.slot == i } || abs(pair.0 - pair.1) < 1e-4 })
    }

    @Test("The animation follows the path, starts and ends exactly at its keyframes, and takes as long as asked")
    func animation() throws {
        let all = try Self.scenes(), box = all.filter { $0.fractalType == .mandelbox }
        let first = try #require(box.first), other = try #require(box.first { $0.fractalScale != first.fractalScale })
        var (scene, space, from) = try Self.captured(first); let to = space.values(of: other); space.cover([from, to])
        var end = scene.keyframes[0]; end.duration = 3; end.name = "End"; space.write(to, to: &end); scene.keyframes.append(end)
        let line = (0..<65).map { PathWalker.mix(space.place(from), space.place(to), Float($0) / 64) }
        var around = line; for i in 1..<64 { around[i][0] = PathWalker.clamp(around[i][0] + 0.1) }
        func path(_ places: [[Float]], _ changes: Float) -> PathWalker.Path { .init(places: places, changes: changes, jump: 0, blank: 0) }
        let outcome = SceneWalker.Outcome(legs: [.init(walked: path(around, 1), straight: path(line, 2))])
        let made = SceneWalker.animation(scene, space: space, stops: [from, to], outcome: outcome, walked: true, seconds: 20)
        #expect(made.id != scene.id && made.keyframes.count == 33); #expect(abs(made.totalDuration - 20) < 1e-6)
        #expect(Set(made.keyframes.map(\.id)).count == 33 && made.keyframes.dropFirst().allSatisfy { $0.easingType == .linear })
        #expect(made.keyframes.last?.fractalScale == other.fractalScale && made.keyframes.last?.minDistance == other.minDistance && made.keyframes.last?.name == "End")
        let middle = made.keyframes[16], expected = space.values(around[32], over: from)
        #expect(abs(middle.minDistance - expected[0]) < 1e-5 && abs(middle.fractalScale - expected[3]) < 1e-5 && abs(middle.formulaParamValues![0] - expected[0]) < 1e-5)
        // As long as its own keyframes say when nothing else is asked for, and the same after it was a file.
        let own = SceneWalker.animation(scene, space: space, stops: [from, to], outcome: outcome, walked: false, seconds: nil); #expect(abs(own.totalDuration - 3) < 1e-6)
        let back = try JSONDecoder().decode(AnimationScene.self, from: JSONEncoder().encode(made))
        #expect(back.keyframes.map(\.fractalScale) == made.keyframes.map(\.fractalScale) && back.baseline == made.baseline)
    }

    /// Tearing an AppModel down while its launch work is still running can crash the test host, so this one lives as long as it does.
    private static var apps: [AppModel] = []

    @Test("A walk in the app plays at once, is saved only when asked, and begins again where it began")
    func inTheApp() async throws {
        guard MTLCreateSystemDefaultDevice() != nil else { return }
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString); try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        StorageLocation.shared.testRootOverride = root
        defer { StorageLocation.shared.testRootOverride = nil; try? FileManager.default.removeItem(at: root) }
        let app = AppModel(); Self.apps.append(app); app.pendingSceneEditsBackupTask?.cancel()
        let manager = try #require(app.animationManager), walker = app.sceneWalker
        for _ in 0..<200 where app.presetManager.sceneCatalogPresets.count < 30 { try await Task.sleep(for: .milliseconds(50)) }
        let boxes = app.presetManager.sceneCatalogPresets.filter { $0.fractalType == .mandelbox }, start = try #require(boxes.first { !$0.resolved(in: app.effectCatalog).scene.resolvedSurfaceEffect.needsCustomLibrary })   // without a renderer no surface shader gets ready
        app.renderSettings.withPersistenceSuppressed { start.resolved(in: app.effectCatalog).scene.apply(to: app.renderSettings) }
        walker.refreshGoals()
        #expect(walker.goals.count > 1 && app.renderSettings.surfaceEffect.needsCustomLibrary == false && !walker.goals.contains { $0.id == start.id })
        let goal = try #require(walker.goals.last), target = try #require(boxes.first { $0.id == goal.id }); walker.goalID = goal.id
        let scale = app.renderSettings.fractalScale, saved = manager.userScenes.count

        // Stopping leaves everything as it was.
        walker.walk(); #expect(walker.phase.isBusy); walker.stop(); #expect(walker.phase == .idle && walker.outcome == nil && !manager.isPlaying)
        walker.walk()
        for _ in 0..<600 where walker.phase.isBusy { try await Task.sleep(for: .milliseconds(100)) }
        #expect(walker.phase == .done); let shown = try #require(manager.currentScene)
        #expect(manager.isPlaying && manager.userScenes.count == saved && shown.name.contains(goal.name))
        #expect(shown.keyframes.first?.fractalScale == scale && shown.keyframes.last?.fractalScale == target.fractalScale)
        #expect(shown.keyframes.allSatisfy { $0.position == shown.keyframes[0].position && $0.detailScale == shown.keyframes[0].detailScale })
        walker.seconds = 40; #expect(abs((manager.currentScene?.totalDuration ?? 0) - 40) < 1e-6 && manager.isPlaying)
        walker.save(); #expect(walker.isSaved && manager.userScenes.count == saved + 1)
        // Once something else is selected the walk is forgotten.
        manager.stop(); manager.currentScene = nil; walker.forgetIfGone(); #expect(walker.phase == .idle && walker.outcome == nil)
    }
}
