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
    /// Physical (shaded) pixels summed over every eye/layer of the frame's
    /// rasterization rate maps — the governor's cost-model input.
    var physicalPixels: Int?
    /// `queryNextFrame()` returned nil this many times before this frame.
    var emptyFrameQueries = 0
    /// Per-pass GPU time (benchmark sweeps only; see GPUPassTimer). Filled in
    /// the completion handler.
    var passTimings: [GPUPassTiming] = []
    var iterationCollection: Bool?
    var gpuAllocatedBytes: UInt64?
    var fragmentSpecializationKey: String?
    var pipelineVariant: String?
    /// Drawn by a fallback pipeline while the exact specialization compiles.
    var fallbackPipeline = false

    static let zero = FramePhaseBreakdown()
}
