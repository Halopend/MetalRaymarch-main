import Foundation
import Testing
@testable import Threshold

@Suite("Infinite Zoom on radial repeats")
struct InfiniteZoomRepeatTests {
    @Test("Zoom wraps in both directions and keeps the camera scale and authored phase fixed")
    func continuousZoom() {
        for kind in [SpaceWarpKind.spiralRepeat, .scaleRepeat] {
            let settings = RenderSettings()
            let factor: Float = 3.1270566
            let op = warpOp(kind, strength: kind == .spiralRepeat ? 25 : 1, p1: factor, p2: 0.95)
            settings.spaceWarpStack = [op]
            settings.detailScale = 0.5594914
            settings.targetDetailScale = settings.detailScale
            settings.infiniteZoomRate = logf(factor) // one cycle per second
            settings.infiniteZoomEnabled = true
            let saved = SceneState(capturing: settings, settled: true)
            settings.interpolateToTargets(deltaTime: 0.1)
            let frame = settings.snapshot()
            #expect(abs(frame.spaceWarpStack.ops.0.p2 - 0.05) < 1e-6)
            #expect(frame.spaceWarpStack.ops.0.strength == op.strength)
            #expect(frame.detailScale == saved.geometry.detailScale)
            #expect(settings.snapshot().spaceWarpStack.ops.0.p2 == frame.spaceWarpStack.ops.0.p2)
            for _ in 0..<100 { settings.interpolateToTargets(deltaTime: 0.1) }
            #expect(abs(settings.snapshot().spaceWarpStack.ops.0.p2 - 0.05) < 1e-5)
            #expect(settings.targetDetailScale == saved.geometry.detailScale)
            #expect(SceneState(capturing: settings, settled: true) == saved)
            settings.infiniteZoomRate = -logf(factor)
            settings.interpolateToTargets(deltaTime: 0.1)
            #expect(abs(settings.snapshot().spaceWarpStack.ops.0.p2 - op.p2) < 1e-5)
        }
    }

    @Test("Toggling and playback freeze the view. Reloading the same scene resets the clock.")
    func pauseAndReload() {
        let settings = RenderSettings()
        settings.spaceWarpStack = [warpOp(.spiralRepeat, strength: 0, p1: 2, p2: 0.2)]
        settings.infiniteZoomEnabled = true
        settings.infiniteZoomRate = logf(2)
        settings.interpolateToTargets(deltaTime: 0.1)
        let paused = settings.snapshot().spaceWarpStack.ops.0.p2
        #expect(abs(paused - 0.3) < 1e-6)
        settings.infiniteZoomEnabled = false
        settings.interpolateToTargets(deltaTime: 0.1)
        #expect(settings.snapshot().spaceWarpStack.ops.0.p2 == paused)
        settings.infiniteZoomEnabled = true
        settings.isAnimationPlaying = true
        settings.interpolateToTargets(deltaTime: 0.1)
        #expect(settings.snapshot().spaceWarpStack.ops.0.p2 == paused)
        settings.isAnimationPlaying = false
        settings.interpolateToTargets(deltaTime: 0.1)
        #expect(abs(settings.snapshot().spaceWarpStack.ops.0.p2 - 0.4) < 1e-6)
        let saved = FractalPreset.fromSettings(settings, name: "Loop")
        saved.apply(to: settings, scope: .session)
        #expect(settings.snapshot().spaceWarpStack.ops.0.p2 == 0.2)
        #expect(settings.infiniteZoomEnabled)
    }

    @Test("Audio, manual edits and disabled slots leave the correct phase live")
    func editsAndPacking() throws {
        let settings = RenderSettings()
        var skipped = warpOp(.mirror)
        skipped.isEnabled = false
        settings.spaceWarpStack = [skipped, warpOp(.scaleRepeat, strength: 1, p1: 2, p2: 0.2)]
        settings.infiniteZoomEnabled = true
        settings.infiniteZoomRate = logf(2)
        settings.interpolateToTargets(deltaTime: 0.1)
        settings.spaceWarpStack[1].p1 = 3
        settings.setSpaceWarpAudioOffsets([SpaceWarpFieldKey(slot: 1, field: .param2): 0.25])
        let frame = settings.snapshot()
        #expect(abs(frame.spaceWarpStack.ops.0.p2 - 0.55) < 1e-6)
        #expect(frame.shaderParameterDrivers.animatedRepeatSlot == 1)
        var uniforms = Uniforms()
        uniforms.spaceWarpStack = frame.spaceWarpStack
        var tracker = ShaderParameterBakeTracker()
        _ = tracker.observe(uniforms, settings: frame, at: 0)
        let result = tracker.observe(uniforms, settings: frame, at: 1)
        let plan = try #require(result)
        let base = try #require(MemoryLayout<Uniforms>.offset(of: \.spaceWarpStack.ops)) / 4
        let phase = try #require(MemoryLayout<SpaceWarpOp>.offset(of: \.p2)) / 4
        #expect(plan.words[base + phase] == nil)
        settings.setSpaceWarpAudioOffsets([:])
        settings.spaceWarpStack[1].p2 = 0.8
        #expect(settings.snapshot().spaceWarpStack.ops.0.p2 == 0.8)
        settings.interpolateToTargets(deltaTime: 0.1)
        #expect(settings.snapshot().spaceWarpStack.ops.0.p2 > 0.8)
        settings.resetDetailTransform()
        #expect(settings.snapshot().spaceWarpStack.ops.0.p2 == 0.8)
    }

    @Test("Ordinary scenes and a repeat after another transform retain camera zoom")
    func cameraZoom() {
        let op = warpOp(.spiralRepeat, p2: 0.3)
        for stack in [[], [warpOp(.scale, strength: 2), op]] {
            let settings = RenderSettings()
            settings.spaceWarpStack = stack
            settings.infiniteZoomEnabled = true
            settings.infiniteZoomRate = 1
            settings.interpolateToTargets(deltaTime: 0.1)
            #expect(abs(settings.targetDetailScale - expf(0.1)) < 1e-6)
            #expect(settings.snapshot().shaderParameterDrivers.animatedRepeatSlot == nil)
        }
    }
}
