/// Which literal pipeline a frame drew while a WarpStackBakeJudge trial runs.
struct WarpStackTrialTag: Sendable {
    var key: String
    var variant: WarpStackBakeJudge.Variant
}

struct FramePhaseBreakdown {
    /// Set while a WarpStackBakeJudge trial runs: the GPU time goes to it.
    var warpStackTrial: WarpStackTrialTag?
    var clockWaitMs: Double = 0
    var inFlightWaitMs: Double = 0
    var handTrackingMs: Double = 0
    var settingsUpdateMs: Double = 0
    var snapshotMs: Double = 0
    var updateGameStateMs: Double = 0
    var renderPathEncodeMs: Double = 0
    var snapshotAgeMs: Double = 0
    var sceneGeneration: UInt64?
    /// The scene's budget, for the benchmark stream and the slow-frame log.
    var tileSize = 0
    var fractalIterations = 0
    var maxRaySteps = 0
    var renderQuality: Float?
    var physicalWidth: Int?
    var physicalHeight: Int?
    var iterationCollection: Bool?
    var gpuAllocatedBytes: UInt64?
    var fragmentSpecializationKey: String?
    var pipelineVariant: String?
    /// Drawn by a fallback pipeline while the exact specialization compiles.
    var fallbackPipeline = false
    /// visionOS foveated upscale: the path that drew the frame ("Spatial",
    /// "Basic" or "Direct") and, off the direct path, eye 0's low-resolution
    /// content size.
    var upscalePath: String?
    var upscaleInputWidth: Int?
    var upscaleInputHeight: Int?
    /// The frame stands in for the steady upscale path, or is the first of a
    /// new one: not steady-state cost.
    var upscaleTransient = false
    /// The upscale path or scale changed with this frame: what frames cost
    /// at a given Render Quality is no longer what the governor measured.
    var upscaleCostModelReset = false

    /// What the frame-budget governor's `transient:` takes. A bake-judge trial
    /// frame may be the slow variant under test (up to twice the steady cost),
    /// so it is not steady-state cost either.
    var governorTransient: Bool { fallbackPipeline || upscaleTransient || warpStackTrial != nil }

    /// For the slow-frame log: "Direct", or the path and its input size.
    var upscaleDescription: String {
        guard let upscalePath else { return "n/a" }
        guard let upscaleInputWidth, let upscaleInputHeight else { return upscalePath }
        return "\(upscalePath)(\(upscaleInputWidth)x\(upscaleInputHeight))"
    }

    static let zero = FramePhaseBreakdown()
}
