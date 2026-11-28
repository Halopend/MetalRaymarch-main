struct FramePhaseBreakdown {
    var clockWaitMs: Double = 0
    var inFlightWaitMs: Double = 0
    var handTrackingMs: Double = 0
    var settingsUpdateMs: Double = 0
    var snapshotMs: Double = 0
    var updateGameStateMs: Double = 0
    var renderPathEncodeMs: Double = 0
    var snapshotAgeMs: Double = 0
    var sceneGeneration: UInt64?
    var renderQuality: Float?
    var physicalWidth: Int?
    var physicalHeight: Int?
    var iterationCollection: Bool?
    var gpuAllocatedBytes: UInt64?
    var fragmentSpecializationKey: String?
    var pipelineVariant: String?
    /// Drawn by a fallback pipeline while the exact specialization compiles.
    var fallbackPipeline = false

    static let zero = FramePhaseBreakdown()
}
