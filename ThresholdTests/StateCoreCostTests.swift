import Foundation
import Testing
@testable import Threshold

/// Prints what one frame of state evaluation costs on this machine. Not a
/// gate: numbers go to the test log (`STATE_CORE_COST …`) so a change to the
/// state core can be compared before/after.
@Suite("State core cost")
struct StateCoreCostTests {
    private func nanoseconds(_ iterations: Int, _ body: () -> Void) -> Double {
        for _ in 0..<(iterations / 10) { body() }
        let start = DispatchTime.now().uptimeNanoseconds
        for _ in 0..<iterations { body() }
        return Double(DispatchTime.now().uptimeNanoseconds - start) / Double(iterations)
    }

    @Test func frameCosts() {
        let settings = RenderSettings()
        let pipeline = ParameterPipeline()
        let evaluator = SceneFrameEvaluator()
        var sink: Float = 0
        let read = nanoseconds(200_000) { sink += settings.minDistance }
        let snapshot = nanoseconds(50_000) { sink += settings.snapshot().minDistance }
        var time = 100.0
        let idle = nanoseconds(20_000) {
            time += 1.0 / 90
            sink += evaluator.evaluate(.init(timestamp: time), settings: settings, pipeline: pipeline,
                                       audio: .empty(at: time)).settings.minDistance
        }
        let smoothing = nanoseconds(50_000) { settings.interpolateToTargets(deltaTime: 1.0 / 90) }
        let phases = nanoseconds(50_000) { settings.updateColorSchemeTransition(deltaTime: 1.0 / 90) }
        let transaction = nanoseconds(200_000) { settings.withSceneTransaction { sink += 1 } }
        print(String(format: "STATE_CORE_PARTS smoothing=%.0fns phases=%.0fns transaction=%.0fns",
                     smoothing, phases, transaction))
        settings.withPersistenceSuppressed {
            settings.fractalAudioReactiveEnabled = true
            settings.lightingMode = .audioReactive
        }
        let reactive = nanoseconds(20_000) {
            time += 1.0 / 90
            let audio = AudioFeatureSnapshot(timestamp: time, contributions: [],
                                             mixed: AudioFeatures(bass: Float(abs(sin(time))), overall: 0.5),
                                             provenance: .pcm, isActive: true)
            settings.targetFractalScale = 2.8 + Float(sin(time)) * 0.1
            sink += evaluator.evaluate(.init(timestamp: time), settings: settings, pipeline: pipeline,
                                       audio: audio).settings.minDistance
        }
        print(String(format: "STATE_CORE_COST read=%.0fns snapshot=%.0fns frameIdle=%.0fns frameReactive=%.0fns (%f)",
                     read, snapshot, idle, reactive, sink))
    }
}
