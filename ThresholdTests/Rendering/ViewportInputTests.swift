#if os(macOS) || os(iOS)
import Dispatch
import Testing
import simd

@testable import Threshold

@Suite("Universal viewport input")
struct ViewportInputTests {
    @Test("A drain retains held state and clears edge-triggered state")
    func drainSemantics() {
        let input = ViewportInputAccumulator()
        input.setMovementKey(.forward, isPressed: true)
        input.setShiftPressed(true)
        input.addOrbit(delta: SIMD2<Float>(3, -2))
        input.addPan(delta: SIMD2<Float>(1, 4))
        input.addZoom(delta: 0.5)
        input.requestPlaybackToggle()
        input.requestReset()
        input.requestSceneStep(-1)

        let first = input.consumeFrame()
        #expect(first.heldKeys == [.forward])
        #expect(first.isShiftPressed)
        #expect(first.orbitDelta == SIMD2<Float>(3, -2))
        #expect(first.panDelta == SIMD2<Float>(1, 4))
        #expect(first.zoomDelta == 0.5)
        #expect(first.actions == [.togglePlayback, .resetView])
        #expect(first.sceneStep == -1)

        let second = input.consumeFrame()
        #expect(second.heldKeys == [.forward])
        #expect(second.isShiftPressed)
        #expect(second.orbitDelta == .zero)
        #expect(second.panDelta == .zero)
        #expect(second.zoomDelta == 0)
        #expect(second.actions.isEmpty)
        #expect(second.sceneStep == 0)
    }

    @Test("Losing focus atomically clears all input")
    func focusReset() {
        let input = ViewportInputAccumulator()
        input.setMovementKey([.forward, .right], isPressed: true)
        input.setShiftPressed(true)
        input.addOrbit(delta: SIMD2<Float>(1, 1))
        input.requestReset()
        input.setFocus(false)

        let frame = input.consumeFrame()
        #expect(frame.heldKeys.isEmpty)
        #expect(!frame.isShiftPressed)
        #expect(frame.orbitDelta == .zero)
        #expect(frame.actions.isEmpty)
    }

    @Test("Clearing camera deltas preserves discrete scene navigation")
    func clearCameraDeltasPreservesSceneNavigation() {
        let input = ViewportInputAccumulator()
        input.addOrbit(delta: SIMD2<Float>(4, -3))
        input.addPan(delta: SIMD2<Float>(2, 1))
        input.addZoom(delta: 0.5)
        input.requestSceneStep(1)

        input.clearCameraDeltas()

        let frame = input.consumeFrame()
        #expect(frame.orbitDelta == .zero)
        #expect(frame.panDelta == .zero)
        #expect(frame.zoomDelta == 0)
        #expect(frame.sceneStep == 1)
    }

    @Test("Scene swipes require an intentional horizontal translation")
    func sceneSwipePolicy() {
        #expect(SceneSwipeGesturePolicy.sceneStep(for: SIMD2<Float>(-32, 0)) == 1)
        #expect(SceneSwipeGesturePolicy.sceneStep(for: SIMD2<Float>(32, 0)) == -1)
        #expect(SceneSwipeGesturePolicy.sceneStep(for: SIMD2<Float>(31, 0)) == 0)
        #expect(SceneSwipeGesturePolicy.sceneStep(for: SIMD2<Float>(48, 48)) == 0)
        #expect(SceneSwipeGesturePolicy.sceneStep(for: SIMD2<Float>(-.infinity, 0)) == 0)
    }

    @Test("Scene stepping cannot write the outgoing camera over a newly loaded scene")
    func sceneStepPreservesCameraTargets() {
        let settings = RenderSettings()
        let oldRotation = settings.targetWorldRotation
        let oldScale = settings.targetDetailScale
        let incoming = simd_quatf(angle: 1, axis: SIMD3<Float>(0, 1, 0))
        settings.targetWorldRotation = incoming
        settings.targetDetailScale = 3

        ViewportRenderer.commitCameraTargets(.init(sceneStep: 1), rotation: oldRotation,
                                              detailScale: oldScale, to: settings)
        #expect(settings.targetWorldRotation.vector == incoming.vector)
        #expect(settings.targetDetailScale == 3)

        ViewportRenderer.commitCameraTargets(.init(zoomDelta: 1), rotation: oldRotation,
                                              detailScale: 2, to: settings)
        #expect(settings.targetWorldRotation.vector == incoming.vector)
        #expect(settings.targetDetailScale == 2)

        ViewportRenderer.commitCameraTargets(.init(orbitDelta: SIMD2<Float>(1, 0)), rotation: oldRotation,
                                              detailScale: oldScale, to: settings)
        #expect(settings.targetWorldRotation.vector == oldRotation.vector)
        #expect(settings.targetDetailScale == 2)
    }

    @Test("Concurrent producers are lossless across one drain")
    func concurrentProducers() {
        let input = ViewportInputAccumulator()
        let group = DispatchGroup()
        let queue = DispatchQueue(label: "ViewportInputTests", attributes: .concurrent)
        let eventCount = 1_000

        for _ in 0..<eventCount {
            group.enter()
            queue.async {
                input.addZoom(delta: 1)
                input.requestSceneStep(1)
                group.leave()
            }
        }
        group.wait()

        let frame = input.consumeFrame()
        #expect(frame.zoomDelta == Float(eventCount))
        #expect(frame.sceneStep == eventCount)
    }

    @Test("Mac and iPad hardware-key mappings have semantic parity")
    func keyboardMappingParity() {
        let mac: [ViewportKeyboardKey?] = [
            ViewportKeyboardMap.macOS(keyCode: 0, characters: "w"),
            ViewportKeyboardMap.macOS(keyCode: 0, characters: "s"),
            ViewportKeyboardMap.macOS(keyCode: 0, characters: "a"),
            ViewportKeyboardMap.macOS(keyCode: 0, characters: "d"),
            ViewportKeyboardMap.macOS(keyCode: 123, characters: nil),
            ViewportKeyboardMap.macOS(keyCode: 124, characters: nil),
            ViewportKeyboardMap.macOS(keyCode: 0, characters: " "),
            ViewportKeyboardMap.macOS(keyCode: 0, characters: "r"),
        ]
        let iPad: [ViewportKeyboardKey?] = [26, 22, 4, 7, 80, 79, 44, 21]
            .map(ViewportKeyboardMap.iPadOS(hidUsage:))
        #expect(mac == iPad)
        #expect(ViewportKeyboardMap.iPadOS(hidUsage: 225) == .shift)
        #expect(ViewportKeyboardMap.iPadOS(hidUsage: 229) == .shift)
    }

    @Test("Held keys repeat safely while transient keys remain edge-triggered")
    func keyboardDispatchSemantics() {
        let input = ViewportInputAccumulator()
        input.applyKeyboard(.forward, isPressed: true, isRepeat: false)
        input.applyKeyboard(.forward, isPressed: true, isRepeat: true)
        input.applyKeyboard(.togglePlayback, isPressed: true, isRepeat: false)
        input.applyKeyboard(.togglePlayback, isPressed: true, isRepeat: true)
        input.applyKeyboard(.nextScene, isPressed: true, isRepeat: false)
        input.applyKeyboard(.nextScene, isPressed: true, isRepeat: true)

        let frame = input.consumeFrame()
        #expect(frame.heldKeys == [.forward])
        #expect(frame.actions == [.togglePlayback])
        #expect(frame.sceneStep == 1)
    }
}
#endif

#if os(macOS) || os(iOS)
@Suite("Zoom to Surface")
struct SurfaceZoomTests {
    private let near: Float = 0.01, far: Float = 500

    private func depth(at distance: Float) -> Float {
        let clip = RenderPrecompute.makePerspectiveProjection(fovyRadians: .pi / 3, aspect: 1, nearZ: near, farZ: far)
            * SIMD4<Float>(0, 0, -distance, 1)
        return clip.z / clip.w
    }

    @Test("Depths in the middle of the picture give the distance to the surface")
    func distanceFromDepths() throws {
        let found = try #require(SurfaceZoom.distance(depths: [Float](repeating: depth(at: 2.5), count: 64), near: near, far: far))
        #expect(abs(found - 2.5) < 0.001)
        // A few pixels through a gap, or on a speck in front, do not move it.
        var mixed = [Float](repeating: depth(at: 4), count: 64)
        mixed.replaceSubrange(0..<10, with: repeatElement(1 - 1e-6, count: 10))
        mixed.replaceSubrange(10..<15, with: repeatElement(depth(at: 0.3), count: 5))
        let robust = try #require(SurfaceZoom.distance(depths: mixed, near: near, far: far))
        #expect(abs(robust - 4) < 0.01)
    }

    @Test("Open sky has no surface", arguments: [1, 1 - 1e-6] as [Float])
    func misses(depth: Float) {
        #expect(SurfaceZoom.distance(depths: [Float](repeating: depth, count: 64), near: near, far: far) == nil)
    }

    @Test("The point ahead stays where it is while everything grows around it")
    func pivotStays() {
        let settings = RenderSettings()
        let eye = SIMD3<Float>(0, 0, 3), limits: ClosedRange<Float> = 0.05...65_536
        #expect(!settings.zoomTowardSurface(distance: 2, logStep: 0.5, zoomLimits: limits))
        settings.zoomToSurfaceEnabled = true
        let pivot = eye - SIMD3<Float>(0, 0, 2)
        // The pivot in the shape's own space, before and after.
        func inShape() -> SIMD3<Float> { (pivot - settings.position) / settings.detailScale }
        func goalInShape() -> SIMD3<Float> { (pivot - settings.targetPosition) / settings.targetDetailScale }
        let before = inShape(), scale = settings.targetDetailScale
        #expect(settings.zoomTowardSurface(distance: 2, logStep: 0.5, zoomLimits: limits))
        #expect(abs(settings.targetDetailScale / scale - exp(0.5)) < 1e-4)
        #expect(simd_length(inShape() - before) < 1e-5)
        #expect(simd_length(goalInShape() - before) < 1e-5)
        // No surface to aim at leaves the view alone.
        #expect(!settings.zoomTowardSurface(distance: .nan, logStep: 0.5, zoomLimits: limits))
        // A long zoom goes all the way to the limit of the zoom, about the same point, and stops there.
        #expect(settings.zoomTowardSurface(distance: 2, logStep: 12, zoomLimits: limits))
        #expect(settings.targetDetailScale == limits.upperBound)
        #expect(simd_length(goalInShape() - before) < 1e-4)
        let position = settings.targetPosition
        #expect(settings.zoomTowardSurface(distance: 2, logStep: 1, zoomLimits: limits))
        #expect(settings.targetPosition == position)
    }

    @Test("A turn near a surface is cut by how much nearer the eye is than the shape's centre")
    func turnsSlower() {
        let settings = RenderSettings()
        let limits: ClosedRange<Float> = 0.05...65_536
        #expect(settings.surfaceTurnScale(distance: 0.5) == 1)
        settings.zoomToSurfaceEnabled = true
        // The opening view, and one with no surface ahead, turn as before.
        #expect(settings.surfaceTurnScale(distance: 0.5) == 1)
        #expect(settings.surfaceTurnScale(distance: nil) == 1)
        // A hundred times closer, the centre is a hundred times further from the surface, and the surface crosses
        // the view no faster for the same drag.
        let far = simd_length(SIMD3<Float>(0, 0, 3 - 0.5) - settings.targetPosition)
        #expect(settings.zoomTowardSurface(distance: 0.5, logStep: log(100), zoomLimits: limits))
        let scale = settings.surfaceTurnScale(distance: 0.5)
        #expect(abs(scale - RenderSettings.surfaceTurnSweep * 0.5 / (100 * far)) < 1e-5)
        #expect(settings.zoomTowardSurface(distance: 0.5, logStep: log(10), zoomLimits: limits))
        #expect(abs(settings.surfaceTurnScale(distance: 0.5) - scale / 10) < 1e-5)
    }
}
#endif
