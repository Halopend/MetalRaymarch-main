import Foundation
import simd
import Synchronization
import Testing
@testable import Threshold

@MainActor
@Suite("Shared scene evaluation")
struct SceneFrameEvaluatorTests {
    private func audio(at time: Double, bass: Float = 0.6) -> AudioFeatureSnapshot {
        AudioFeatureSnapshot(timestamp: time, contributions: [],
                             mixed: AudioFeatures(bass: bass, overall: 0.5),
                             provenance: .pcm, isActive: true)
    }

    @Test("Audio, animation and shader state are captured after the same evaluation")
    func coherentFrame() {
        let settings = RenderSettings()
        let pipeline = ParameterPipeline()
        let evaluator = SceneFrameEvaluator()
        settings.withPersistenceSuppressed {
            settings.lightingMode = .audioReactive
            settings.fractalAudioReactiveEnabled = false
            settings.bassSensitivity = 1
            let frame = evaluator.evaluate(.init(timestamp: 10), settings: settings,
                                           pipeline: pipeline, audio: audio(at: 10)) { _ in
                #expect(settings.bassLevel == 0.6)
                settings.fractalScale = 3
                settings.targetFractalScale = 3
                settings.isAnimationPlaying = true
            }
            #expect(frame.settings.bassLevel == 0.6)
            #expect(abs(frame.settings.fractalScale - 3) < 0.00001)
            let capturedScale = frame.settings.fractalScale
            #expect(frame.animationPlaying)
            #expect(frame.timestamp == 10)
            settings.fractalScale = 4
            #expect(frame.settings.fractalScale == capturedScale)
        }
    }

    @Test("Transport receives elapsed time once, including slow frames and duplicate view requests")
    func clock() {
        let settings = RenderSettings()
        let pipeline = ParameterPipeline()
        let evaluator = SceneFrameEvaluator()
        var deltas: [Double] = []
        for time in [10.0, 10.5, 10.5, 10.4, 11] {
            _ = evaluator.evaluate(.init(timestamp: time), settings: settings,
                                   pipeline: pipeline, audio: .empty(at: time)) { deltas.append($0) }
        }
        #expect(deltas == [0, 0.5, 0.5])
    }

    @Test("Turning off an audio mode clears levels instead of retaining the last beat")
    func clearsLevels() {
        let settings = RenderSettings()
        let pipeline = ParameterPipeline()
        let evaluator = SceneFrameEvaluator()
        settings.withPersistenceSuppressed {
            settings.lightingMode = .audioReactive
            settings.fractalAudioReactiveEnabled = false
            _ = evaluator.evaluate(.init(timestamp: 10), settings: settings,
                                   pipeline: pipeline, audio: audio(at: 10)) { _ in }
            settings.lightingMode = .staticLight
            let frame = evaluator.evaluate(.init(timestamp: 11), settings: settings,
                                           pipeline: pipeline, audio: audio(at: 11)) { _ in }
            #expect(frame.settings.bassLevel == 0)
            #expect(frame.settings.audioLevel == 0)
        }
    }

    @Test("A new scene discards old modulation history without restoring the outgoing base")
    func sceneReplacement() {
        let settings = RenderSettings()
        let pipeline = ParameterPipeline()
        let evaluator = SceneFrameEvaluator()
        settings.withPersistenceSuppressed {
            settings.fractalAudioReactiveEnabled = false
            _ = evaluator.evaluate(.init(timestamp: 10), settings: settings,
                                   pipeline: pipeline, audio: .empty(at: 10)) { _ in }
            pipeline.dispatchAudio([.init(targetID: ParameterTargetID.Effect.glow, source: .audio,
                                          value: 0.1, timestamp: 10, frameIndex: 0)], settings: settings)
            settings.beginSceneTransitionSnapshot()
            settings.audioModulateGlowIntensity(0.7)
            settings.commitSceneTransition()
            let frame = evaluator.evaluate(.init(timestamp: 11), settings: settings,
                                           pipeline: pipeline, audio: .empty(at: 11)) { _ in }
            #expect(settings.glowEffect.intensity == 0.7)
            #expect(frame.sceneGeneration == settings.sceneLoadGeneration)
            #expect(pipeline.liveValue(for: ParameterTargetID.Effect.glow) == nil)
        }
    }

    @Test("A manual edit after replacement survives the evaluator's generation reset")
    func preservesNewSceneInput() {
        let settings = RenderSettings()
        let pipeline = ParameterPipeline()
        let evaluator = SceneFrameEvaluator()
        _ = evaluator.evaluate(.init(timestamp: 10), settings: settings,
                               pipeline: pipeline, audio: .empty(at: 10)) { _ in }
        settings.withSceneReplacement { settings.audioModulateGlowIntensity(0.2) }
        pipeline.dispatch([.init(targetID: ParameterTargetID.Effect.glow, source: .slider,
                                 value: 0.6, timestamp: 11, frameIndex: 1)], settings: settings)
        _ = evaluator.evaluate(.init(timestamp: 11), settings: settings,
                               pipeline: pipeline, audio: .empty(at: 11)) { _ in }
        #expect(pipeline.liveValue(for: ParameterTargetID.Effect.glow)?.base == 0.6)
    }

    @Test("Render-thread evaluation applies this frame's audio and publishes the frame")
    func liveEvaluation() {
        let settings = RenderSettings()
        let pipeline = ParameterPipeline()
        let evaluator = SceneFrameEvaluator()
        settings.withPersistenceSuppressed {
            settings.lightingMode = .audioReactive
            settings.fractalAudioReactiveEnabled = false
            settings.bassSensitivity = 1
            let frame = evaluator.evaluate(.init(timestamp: 10), settings: settings,
                                               pipeline: pipeline, audio: audio(at: 10))
            #expect(frame.settings.bassLevel == 0.6)
            #expect(!frame.animationPlaying)
            #expect(evaluator.latestCompletedFrame()?.timestamp == 10)
        }
    }

    @Test("Views requesting the same instant share one render-thread evaluation")
    func liveEvaluationSharesDuplicateRequests() {
        let settings = RenderSettings()
        let pipeline = ParameterPipeline()
        let evaluator = SceneFrameEvaluator()
        let first = evaluator.evaluate(.init(timestamp: 10), settings: settings,
                                           pipeline: pipeline, audio: .empty(at: 10))
        let duplicate = evaluator.evaluate(.init(timestamp: 10.0002), settings: settings,
                                               pipeline: pipeline, audio: .empty(at: 10.0002))
        let next = evaluator.evaluate(.init(timestamp: 10.5), settings: settings,
                                          pipeline: pipeline, audio: .empty(at: 10.5))
        #expect(first.timestamp == 10)
        #expect(duplicate.timestamp == 10)
        #expect(next.timestamp == 10.5)
        #expect(next.deltaTime == 0.5)
    }

    @Test("A clock reset is applied by the next evaluation")
    func liveEvaluationHonoursClockReset() {
        let settings = RenderSettings()
        let pipeline = ParameterPipeline()
        let evaluator = SceneFrameEvaluator()
        _ = evaluator.evaluate(.init(timestamp: 10), settings: settings,
                                   pipeline: pipeline, audio: .empty(at: 10))
        evaluator.resetClock()
        let resumed = evaluator.evaluate(.init(timestamp: 500), settings: settings,
                                             pipeline: pipeline, audio: .empty(at: 500))
        #expect(resumed.timestamp == 500)
        #expect(resumed.deltaTime == 0)
    }
}

@Suite("Atomic scene state")
struct AtomicSceneStateTests {
    @Test("Snapshot readers cannot observe the middle of a multi-property scene commit")
    func snapshotsAreAtomic() {
        let settings = RenderSettings()
        settings.withSceneTransaction {
            settings.minDistance = 1
            settings.foldingLimit = 1
        }
        let failures = Mutex(0)
        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global().async {
            for i in 1...4000 {
                settings.withSceneTransaction {
                    settings.minDistance = Float(i)
                    settings.foldingLimit = Float(i)
                }
            }
            group.leave()
        }
        group.enter()
        DispatchQueue.global().async {
            for _ in 0..<4000 {
                let state = settings.snapshot()
                if state.minDistance != state.foldingLimit { failures.withLock { $0 += 1 } }
            }
            group.leave()
        }
        #expect(group.wait(timeout: .now() + 10) == .success)
        #expect(failures.withLock { $0 } == 0)
    }
}

@Suite("Scene transition and cycling motion")
struct SceneMotionTests {
    @Test("The point grabbed on the View sphere tracks horizontal and vertical drags")
    func sphereDrag() {
        let front = SIMD3<Float>(0, 0, 1)
        var horizontal = ViewRotationDrag(start: .zero)
        let turn = horizontal.delta(to: SIMD2(0.5, 0))
        #expect(simd_distance(turn.act(front), SIMD3(0.5, 0, sqrt(0.75))) < 1e-5)
        #expect(simd_distance(ViewRotationDrag.degrees(turn), SIMD3(0, 30, 0)) < 1e-4)
        let beyondRim = horizontal.delta(to: SIMD2(1.5, 0)) * turn
        #expect(!horizontal.rolling)
        #expect(simd_distance(beyondRim.act(front), SIMD3(1, 0, 0)) < 1e-5)
        var vertical = ViewRotationDrag(start: .zero)
        let up = vertical.delta(to: SIMD2(0, 1))
        #expect(simd_distance(up.act(front), SIMD3(0, 1, 0)) < 1e-5)
        #expect(simd_distance(ViewRotationDrag.degrees(up), SIMD3(-90, 0, 0)) < 1e-4)
    }

    @Test("The outer ring rolls through the angle seam without changing pitch or yaw")
    func ringDrag() {
        var drag = ViewRotationDrag(start: SIMD2(0, 1.2))
        let quarter = drag.delta(to: SIMD2(-1.2, 0))
        #expect(simd_distance(ViewRotationDrag.degrees(quarter), SIMD3(0, 0, 90)) < 1e-4)
        let crossing = drag.delta(to: SIMD2(-0.8, -0.01))
        #expect(drag.rolling)
        #expect(crossing.angle > 0 && crossing.angle < 0.02)
        #expect(drag.delta(to: .zero).angle == 0)
        #expect(drag.delta(to: SIMD2(0.9, 0)).angle == 0)
    }

    @Test("The sphere turns the live pose and pauses automatic orbit until release")
    func sphereAndOrbit() {
        let settings = RenderSettings()
        let yaw = simd_quatf(angle: 0.6, axis: SIMD3(0, 1, 0))
        let roll = simd_quatf(angle: 0.4, axis: SIMD3(0, 0, 1))
        settings.worldRotation = yaw
        settings.orbitEnabled = true
        let rotated = settings.rotateView(by: roll)
        #expect(simd_distance(rotated.vector, (roll * yaw).vector) < 1e-5)
        settings.interpolateToTargets(deltaTime: 0.1)
        #expect(simd_distance(settings.worldRotation.vector, rotated.vector) < 1e-5)
        #expect(simd_distance(settings.targetWorldRotation.vector, rotated.vector) < 1e-5)
        settings.endViewRotation()
        settings.interpolateToTargets(deltaTime: 0.1)
        #expect(simd_distance(settings.worldRotation.vector, rotated.vector) > 1e-5)
    }

    @Test("In-place sphere and ring turns preserve the viewing point until Option is released")
    func sphereInPlace() {
        let settings = RenderSettings()
        let eye = SIMD3<Float>(0, 0, 3)
        let start = SIMD3<Float>(0.7, -0.4, 1.2)
        settings.position = start
        settings.targetPosition = start
        settings.worldRotation = simd_quatf(angle: 0.35, axis: SIMD3(1, 0, 0))
        let originalEye = settings.worldRotation.inverse.act(eye - start)
        var sphere = ViewRotationDrag(start: .zero)
        var ring = ViewRotationDrag(start: SIMD2(1.2, 0))
        for delta in [sphere.delta(to: SIMD2(0.45, -0.3)), ring.delta(to: SIMD2(0, 1.2))] {
            let rotation = settings.rotateView(by: delta, mode: .inPlace)
            settings.interpolateToTargets(deltaTime: 1.0 / 60)
            #expect(simd_distance(rotation.inverse.act(eye - settings.position), originalEye) < 1e-5)
            #expect(settings.targetPosition == settings.position)
            #expect(settings.orbitMode == .origin)
        }
        let after = settings.position
        #expect(simd_distance(after, start) > 0.1)
        _ = settings.rotateView(by: sphere.delta(to: SIMD2(0.6, -0.3)))
        #expect(settings.position == after)
        settings.endViewRotation()
        settings.interpolateToTargets(deltaTime: 0.1)
        #expect(settings.position == after)
    }

    @Test("An in-place turn accounts for the rail and preserves a pending pan")
    func sphereWithRail() {
        let settings = RenderSettings()
        settings.withPersistenceSuppressed {
            settings.linearRailEffect = LinearRailEffect(enabled: true, orbitAmount: 1)
            let eye = SIMD3<Float>(1, 2, -0.5)
            settings.updateViewPose(position: eye, back: SIMD2(0, 1))
            let pending = SIMD3<Float>(0.6, -0.1, 0.2)
            settings.targetPosition = settings.position + pending
            let before = settings.snapshot()
            #expect(simd_distance(before.position, settings.position) > 0.1)
            let delta = simd_quatf(angle: 0.7, axis: SIMD3(0, 1, 0))
            _ = settings.rotateView(by: delta, mode: .inPlace)
            let after = settings.snapshot()
            #expect(simd_distance(eye - after.position, delta.act(eye - before.position)) < 1e-5)
            #expect(simd_distance(settings.targetPosition - settings.position, delta.act(pending)) < 1e-5)
            settings.endViewRotation()
        }
    }

    @Test("View travel follows stick distance and caps diagonal speed at the rim")
    func movementPadResponse() {
        let back = SIMD2<Float>(0, 1)
        func delta(_ x: Float, _ y: Float) -> SIMD3<Float> {
            ViewMovement(SIMD2(x, y)).sceneDelta(back: back, detailScale: 1, deltaTime: 1)
        }
        #expect(delta(0, 0) == .zero)
        #expect(delta(0.01, -0.01) == .zero)
        #expect(delta(.infinity, 0) == .zero)
        // The scene moves left relative to a viewer strafing right.
        #expect(delta(1, 0) == SIMD3(-4 * ViewMovement.baseSpeed, 0, 0))
        #expect(delta(0, -1) == SIMD3(0, 0, 4 * ViewMovement.baseSpeed))
        #expect(delta(-1, 0) == -delta(1, 0))
        #expect(delta(0, 1) == -delta(0, -1))
        #expect(simd_length(delta(0, -0.25)) < simd_length(delta(0, -0.75)))
        #expect(simd_length(delta(0, -0.75)) < simd_length(delta(0, -1)))
        #expect(abs(simd_length(delta(2, 2)) - 4 * ViewMovement.baseSpeed) < 0.00001)
        #expect(delta(2, 2).x == delta(2, 2).z)
    }

    @Test("Top speed changes travel at the rim while preserving small movements")
    func movementTopSpeed() {
        let back = SIMD2<Float>(0, 1)
        let fine = ViewMovement(SIMD2(0.2, 0), topSpeed: 1)
        for limit in ViewMovement.speedOptions {
            #expect(ViewMovement(SIMD2(0.2, 0), topSpeed: limit) == fine)
            let rim = ViewMovement(SIMD2(3, 4), topSpeed: limit)
            let delta = rim.sceneDelta(back: back, detailScale: 1, deltaTime: 1)
            #expect(abs(simd_length(delta) - Float(limit) * ViewMovement.baseSpeed) < 1e-5)
            #expect(abs(rim.speedMultiplier - Float(limit)) < 1e-5)
            var previous: Float = 0
            for step in 1...100 {
                let input = ViewMovement(SIMD2(0, -Float(step) / 100), topSpeed: limit)
                #expect(input.speedMultiplier >= previous)
                previous = input.speedMultiplier
            }
        }
        #expect(ViewMovement(SIMD2(0, -1), topSpeed: 1).speedMultiplier == 1)
        #expect(ViewMovement(SIMD2(0, -1)).speedMultiplier == 4)
        #expect(ViewMovement(SIMD2(0, -1), topSpeed: 16).speedMultiplier == 16)
    }

    @Test("Holding the View pad travels at a steady rate and release has no coast")
    func movementPadTravel() {
        for fps in [30, 60, 120] {
            let settings = RenderSettings()
            let start = settings.position
            settings.setViewMovement(ViewMovement(SIMD2(0, -1)))
            for _ in 0..<fps { settings.interpolateToTargets(deltaTime: 1 / Float(fps)) }
            let arrival = settings.position
            #expect(simd_distance(arrival - start, SIMD3(0, 0, 4 * ViewMovement.baseSpeed)) < 0.00001)
            settings.setViewMovement(.centered)
            for _ in 0..<20 { settings.interpolateToTargets(deltaTime: 1 / Float(fps)) }
            #expect(settings.position == arrival)
            #expect(settings.targetPosition == arrival)
        }
    }

    @Test("Movement follows horizontal headset heading and clears when the scene changes")
    func movementPadHeading() {
        let settings = RenderSettings()
        let start = settings.position
        settings.updateViewPose(position: .zero, back: SIMD2(0.5, 0))
        settings.updateViewPose(position: .zero, back: .zero)
        settings.setViewMovement(ViewMovement(SIMD2(0, -1)))
        settings.interpolateToTargets(deltaTime: 0.05)
        #expect(settings.position.x > start.x)
        #expect(settings.position.y == start.y && settings.position.z == start.z)
        let arrival = settings.position
        settings.withSceneReplacement {}
        settings.interpolateToTargets(deltaTime: 0.05)
        #expect(settings.position == arrival)
    }

    @Test func curvesReachEndpoints() {
        for style in SceneTransitionStyle.allCases where style != .instant {
            #expect(style.progress(0) == 0)
            #expect(style.progress(1) == 1)
            #expect(style.progress(-1) == 0)
            #expect(style.progress(2) == 1)
        }
        #expect(SceneTransitionStyle.easeIn.progress(0.5) < 0.5)
        #expect(SceneTransitionStyle.easeOut.progress(0.5) > 0.5)
    }

    @Test func instantTransitionKeepsLoadedRotation() {
        let settings = RenderSettings()
        settings.sceneTransitionDuration = 3
        settings.sceneTransitionStyle = .instant
        settings.beginSceneTransitionSnapshot()
        let destination = simd_quatf(angle: 1, axis: SIMD3<Float>(0, 1, 0))
        settings.worldRotation = destination
        settings.targetWorldRotation = destination
        settings.commitSceneTransition()
        #expect(abs(settings.worldRotation.angle - 1) < 0.001)
        settings.interpolateToTargets(deltaTime: 0.1)
        #expect(abs(settings.worldRotation.angle - 1) < 0.001)
    }

    @Test func rotationOnlyTransitionHonoursDuration() {
        let settings = RenderSettings()
        settings.sceneTransitionDuration = 1
        settings.sceneTransitionStyle = .linear
        settings.worldRotation = simd_quatf(angle: 0, axis: SIMD3<Float>(0, 1, 0))
        settings.beginSceneTransitionSnapshot()
        let destination = simd_quatf(angle: 1, axis: SIMD3<Float>(0, 1, 0))
        settings.worldRotation = destination
        settings.targetWorldRotation = destination
        settings.commitSceneTransition()
        for _ in 0..<5 { settings.interpolateToTargets(deltaTime: 0.1) }
        #expect(abs(settings.worldRotation.angle - 0.5) < 0.001)
        for _ in 0..<6 { settings.interpolateToTargets(deltaTime: 0.1) }
        #expect(abs(settings.worldRotation.angle - 1) < 0.001)
    }

    @Test func orbitMovesWithoutChangingFramingAndStopsWhenDisabled() {
        let settings = RenderSettings()
        let position = settings.position
        settings.orbitWander = 0
        settings.orbitEnabled = true
        for _ in 0..<60 { settings.interpolateToTargets(deltaTime: 1.0 / 60) }
        #expect(settings.worldRotation.angle > 0.01)
        #expect(abs(simd_length(settings.worldRotation.vector) - 1) < 0.0001)
        #expect(settings.position == position)
        settings.orbitEnabled = false
        let rotation = settings.worldRotation
        for _ in 0..<60 { settings.interpolateToTargets(deltaTime: 1.0 / 60) }
        #expect(abs(simd_dot(rotation.vector, settings.worldRotation.vector)) > 0.99999)
    }

    @Test func orbitBeatReversesOncePerOnset() {
        let settings = RenderSettings()
        settings.orbitEnabled = true
        settings.orbitBeatReactive = true
        settings.orbitDamping = 0.1
        settings.orbitSpeed = 1
        for _ in 0..<20 { settings.interpolateToTargets(deltaTime: 0.05) }
        let beforeBeat = settings.worldRotation.imag.y
        settings.beatIntensity = 1
        for _ in 0..<20 { settings.interpolateToTargets(deltaTime: 0.05) }
        let afterBeat = settings.worldRotation.imag.y
        #expect(afterBeat < beforeBeat)
        for _ in 0..<10 { settings.interpolateToTargets(deltaTime: 0.05) }
        #expect(settings.worldRotation.imag.y < afterBeat)
        settings.beatIntensity = 0
        settings.interpolateToTargets(deltaTime: 0.05)
        settings.beatIntensity = 1
        let beforeSecondBeat = settings.worldRotation.imag.y
        for _ in 0..<20 { settings.interpolateToTargets(deltaTime: 0.05) }
        #expect(settings.worldRotation.imag.y > beforeSecondBeat)
    }
}
