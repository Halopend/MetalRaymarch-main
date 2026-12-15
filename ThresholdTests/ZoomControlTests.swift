import Foundation
import Testing
@testable import Threshold

@MainActor
@Suite("In-app zoom controls")
struct ZoomControlTests {
    @Test("One action starts a repeat and undo restores grouping, order and music",
          arguments: [SpaceWarpKind.scaleRepeat, .spiralRepeat])
    func setupAndUndo(_ kind: SpaceWarpKind) throws {
        let settings = RenderSettings()
        let group = warpGroup([warpOp(.scaleRepeat), warpOp(.bend)], iterations: 3)
        let mapping = MusicReactiveMapping(target: .spaceWarp0, source: .bass, amount: 1, isEnabled: true)
        settings.spaceWarpStack = group
        settings.musicReactiveMappings = [mapping]
        settings.infiniteZoomRate = 0
        let cache = ControlStateStore(renderSettings: settings)
        let original = cache.zoomControls
        #expect(original.setup(for: kind) == .add)
        try #require(cache.startZoomLoop(kind, in: original))
        let running = cache.zoomControls
        #expect(running.leadingRepeat?.kind == kind)
        #expect(Array(settings.spaceWarpStack.dropFirst()) == group)
        #expect(settings.infiniteZoomEnabled && settings.infiniteZoomRate > 0)
        #expect(settings.musicReactiveMappings.first?.target == .spaceWarp1)
        #expect(cache.audioReactive.musicReactiveMappings == settings.musicReactiveMappings)
        #expect(!cache.startZoomLoop(kind, in: original))
        settings.interpolateToTargets(deltaTime: 0.1)
        #expect(settings.snapshot().spaceWarpStack.ops.0.p2 > 0)
        cache.undoZoomSetup(in: running)
        #expect(cache.zoomControls == original)
        #expect(settings.spaceWarpStack == group)
        #expect(settings.musicReactiveMappings == [mapping])
        #expect(cache.zoomSetupUndo == nil)
    }

    @Test("A saved scene with Spiral Repeat needs only the switch, with direction and speed restored")
    func existingRepeat() throws {
        let settings = RenderSettings()
        let op = warpOp(.spiralRepeat, strength: 25, p1: 3.1270566, p2: 0.78385174)
        settings.spaceWarpStack = [op]
        let cache = ControlStateStore(renderSettings: settings)
        cache.setZoomEnabled(true, in: cache.zoomControls)
        cache.setZoomRate(-0.3, in: cache.zoomControls)
        let seconds = try #require(cache.zoomControls.loopSeconds)
        #expect(abs(seconds - 3.8) < 0.001)
        #expect(cache.zoomControls.setup(for: .spiralRepeat) == nil)
        settings.interpolateToTargets(deltaTime: 0.1)
        let phase = settings.snapshot().spaceWarpStack.ops.0.p2
        #expect(phase < op.p2)
        let saved = FractalPreset.fromSettings(settings, name: "Loop")
        cache.setZoomEnabled(false, in: cache.zoomControls)
        settings.interpolateToTargets(deltaTime: 0.1)
        #expect(settings.snapshot().spaceWarpStack.ops.0.p2 == phase)
        #expect(settings.spaceWarpStack == [op])
        saved.apply(to: settings, scope: .session)
        cache.loadFromSettings()
        #expect(cache.zoomControls.motion.infiniteZoomEnabled)
        #expect(cache.zoomControls.motion.infiniteZoomRate == -0.3)
        #expect(cache.zoomControls.stack == [op])
        #expect(settings.snapshot().spaceWarpStack.ops.0.p2 == op.p2)
    }

    @Test("Full stacks reuse a disabled standalone repeat and keep every operation")
    func fullStack() {
        let settings = RenderSettings()
        var op = warpOp(.scaleRepeat, strength: 0, p1: 2.5, p2: 0.3)
        op.isEnabled = false
        let prefix = (1..<Int(kMaxSpaceWarpOps)).map { _ in warpOp(.mirror) }
        settings.spaceWarpStack = prefix + [op]
        let cache = ControlStateStore(renderSettings: settings)
        #expect(!cache.startZoomLoop(.spiralRepeat, in: cache.zoomControls))
        #expect(settings.spaceWarpStack == prefix + [op])
        #expect(cache.startZoomLoop(.scaleRepeat, in: cache.zoomControls))
        #expect(cache.zoomControls.leadingRepeat?.id == op.id)
        #expect(cache.zoomControls.leadingRepeat?.p2 == op.p2)
        #expect(Array(settings.spaceWarpStack.dropFirst()) == prefix)
        cache.undoZoomSetup(in: cache.zoomControls)
        #expect(settings.spaceWarpStack == prefix + [op])
    }

    @Test("Stale setup, undo, playback and restricted operations cannot overwrite scene edits")
    func editGuards() {
        let settings = RenderSettings()
        let cache = ControlStateStore(renderSettings: settings)
        let stale = cache.zoomControls
        settings.withSceneReplacement { settings.spaceWarpStack = [] }
        #expect(!cache.startZoomLoop(.scaleRepeat, in: stale))
        settings.isAnimationPlaying = true
        #expect(!cache.startZoomLoop(.spiralRepeat, in: cache.zoomControls))
        settings.isAnimationPlaying = false
        settings.setSpaceWarpInteractionAccess(allowsUnmapped: false, mappedKindIDs: [SpaceWarpKind.scaleRepeat.rawValue])
        cache.loadFromSettings()
        #expect(!cache.startZoomLoop(.spiralRepeat, in: cache.zoomControls))
        #expect(cache.startZoomLoop(.scaleRepeat, in: cache.zoomControls))
        let running = cache.zoomControls
        settings.spaceWarpStack[0].p1 = 3
        cache.undoZoomSetup(in: running)
        #expect(settings.spaceWarpStack.first?.p1 == 3)
        #expect(cache.zoomSetupUndo == nil)
    }

    @Test("Auto Camera Zoom keeps a non-repeating scene intact")
    func autoCamera() {
        let settings = RenderSettings()
        let cache = ControlStateStore(renderSettings: settings)
        cache.setZoomEnabled(true, in: cache.zoomControls)
        cache.setZoomRate(-0.4, in: cache.zoomControls)
        settings.interpolateToTargets(deltaTime: 0.1)
        #expect(settings.targetDetailScale < 1)
        #expect(settings.spaceWarpStack.isEmpty)
        #expect(cache.zoomControls.loopSeconds == nil)
    }
}
