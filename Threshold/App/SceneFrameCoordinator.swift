import Foundation

/// Application adapter for the shared engine. All scene-affecting frame work
/// finishes together before a renderer is allowed to observe the result.
final class SceneFrameCoordinator: Sendable {
    private let settings: RenderSettings
    private let evaluator: SceneFrameEvaluator
    private let pipeline: ParameterPipeline
    private let audioHub: AudioHub
    private let isActive: @Sendable () -> Bool
    private let evaluate: @MainActor @Sendable (SceneFrameInput) -> EvaluatedSceneFrame
    private let service: @MainActor @Sendable () -> Void

    /// `THRESHOLD_MAIN_ACTOR_EVALUATION=1` restores main-actor evaluation for
    /// every frame (A/B against render-thread evaluation).
    private static let liveEvaluationEnabled =
        ProcessInfo.processInfo.environment["THRESHOLD_MAIN_ACTOR_EVALUATION"] != "1"

    nonisolated init(appModel: AppModel) {
        settings = appModel.renderSettings
        evaluator = appModel.sceneFrameEvaluator
        pipeline = appModel.parameterPipeline
        audioHub = appModel.audioHub
        isActive = { [weak appModel] in appModel?.isAppActive ?? false }
        service = { [weak appModel] in
            guard let appModel, appModel.isAppActive else { return }
            appModel.audioHub.updateFrame()
        }
        evaluate = { [weak appModel, settings = appModel.renderSettings] input in
            guard let appModel else { return EvaluatedSceneFrame.capture(settings, at: input.timestamp) }
            guard appModel.isAppActive else {
                return EvaluatedSceneFrame.capture(settings, at: input.timestamp)
            }
            // Capture callbacks may select another scene. Finish those before
            // entering the settings transaction, then evaluate that scene.
            appModel.audioHub.updateFrame()
            let audio = appModel.audioHub.latestSnapshot()
            return appModel.sceneFrameEvaluator.evaluate(
                input, settings: appModel.renderSettings,
                pipeline: appModel.parameterPipeline, audio: audio
            ) { delta in
                appModel.animationManager?.update(deltaTime: delta)
            }
        }
    }

    /// Keyframe playback keeps the main-actor path: its transport must run
    /// between music deposit and smoothing. Every other frame is evaluated here,
    /// on the render thread, from this frame's own inputs.
    func frame(_ input: SceneFrameInput) -> EvaluatedSceneFrame {
        guard Self.liveEvaluationEnabled, !settings.isAnimationPlaying else {
            return evaluator.request(input, settings: settings, evaluate: evaluate)
        }
        guard isActive() else {
            return EvaluatedSceneFrame.capture(settings, at: input.timestamp)
        }
        evaluator.scheduleService(service)
        return evaluator.evaluateLive(input, settings: settings, pipeline: pipeline,
                                      audio: audioHub.latestSnapshot())
    }
}
