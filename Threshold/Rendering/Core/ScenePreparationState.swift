/// Holds one coherent startup request while its pipelines compile. Audio and
/// animation may keep changing specialization constants during preparation;
/// chasing those values each frame could otherwise prevent startup completing.
struct ScenePreparationState {
    private var pendingFrame: EvaluatedSceneFrame?
    private(set) var lastReadyFrame: EvaluatedSceneFrame?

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

    mutating func resolve(_ frame: EvaluatedSceneFrame, ready: Bool) -> EvaluatedSceneFrame? {
        if ready {
            lastReadyFrame = frame
            pendingFrame = nil
            return frame
        }
        // Keep an already visible scene complete when enabling an effect. A
        // newly loaded scene gets a neutral loading frame, never stale geometry.
        return lastReadyFrame?.sceneGeneration == frame.sceneGeneration ? lastReadyFrame : nil
    }
}
