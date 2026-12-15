import Foundation

/// Application adapter for the shared engine. Every frame is evaluated on the
/// calling (render) thread from that frame's own inputs; the main actor only
/// services audio sources and transport follow-up through a coalesced task.
final class SceneFrameCoordinator: Sendable {
    private let settings: RenderSettings
    private let evaluator: SceneFrameEvaluator
    private let pipeline: ParameterPipeline
    private let audioHub: AudioHub
    private let transport: AnimationTransport
    private let isActive: @Sendable () -> Bool
    private let service: @MainActor @Sendable () -> Void

    nonisolated init(appModel: AppModel) {
        settings = appModel.renderSettings
        evaluator = appModel.sceneFrameEvaluator
        pipeline = appModel.parameterPipeline
        audioHub = appModel.audioHub
        transport = appModel.animationTransport
        isActive = { [weak appModel] in appModel?.isAppActive ?? false }
        service = { [weak appModel] in
            guard let appModel, appModel.isAppActive else { return }
            // Capture callbacks may select another scene; the next frame evaluates it.
            appModel.audioHub.updateFrame()
            appModel.animationManager?.serviceTransport()
        }
    }

    func frame(_ input: SceneFrameInput) -> EvaluatedSceneFrame {
        guard isActive() else {
            return EvaluatedSceneFrame.capture(settings, at: input.timestamp)
        }
        evaluator.scheduleService(service)
        return evaluator.evaluate(input, settings: settings, pipeline: pipeline,
                                  audio: audioHub.latestSnapshot()) { [transport, settings] elapsed in
            transport.advance(by: elapsed, settings: settings)
        }
    }
}
