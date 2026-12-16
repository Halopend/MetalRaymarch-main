/// Holds one coherent startup request while its pipelines compile. Audio and
/// animation may keep changing specialization constants during preparation;
/// chasing those values each frame could otherwise prevent startup completing.
struct ScenePreparationState {
    private var pendingFrame: EvaluatedSceneFrame?
    private(set) var lastReadyFrame: EvaluatedSceneFrame?

    // Once visible, never replace a stereo scene with a transparent clear
    // just because a pipeline or an attachment is temporarily unavailable.
    var canPresentLoadingClear: Bool { lastReadyFrame == nil }

    func needsStartupPipeline(for frame: EvaluatedSceneFrame) -> Bool {
        lastReadyFrame?.sceneGeneration != frame.sceneGeneration
    }

    mutating func frameToPrepare(_ latest: EvaluatedSceneFrame) -> EvaluatedSceneFrame {
        guard needsStartupPipeline(for: latest) else { return latest }
        // A newly installed custom shader must replace an unbound request, even
        // if the scene generation did not change while compilation was running.
        if pendingFrame?.sceneGeneration != latest.sceneGeneration
            || pendingFrame?.settings.shaderBinding?.id != latest.settings.shaderBinding?.id {
            pendingFrame = latest
        }
        return pendingFrame ?? latest
    }

    func frameIfReady(_ frame: EvaluatedSceneFrame, ready: Bool) -> EvaluatedSceneFrame? {
        if ready { return frame }
        // Keep an already visible scene complete when enabling an effect.
        return lastReadyFrame?.sceneGeneration == frame.sceneGeneration ? lastReadyFrame : nil
    }

    mutating func didSubmit(_ frame: EvaluatedSceneFrame) {
        lastReadyFrame = frame
        pendingFrame = nil
    }
}
