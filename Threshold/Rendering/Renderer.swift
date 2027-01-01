//
//  Renderer.swift
//  MetalProject
//
//  Created by MU on 18/11/24.
//

@preconcurrency import CompositorServices
@preconcurrency import Metal
import MetalKit
import simd
import ARKit
import QuartzCore
import Synchronization

// Debug logging toggle - set to false for release builds
let RENDERER_DEBUG = false

actor Renderer {
    let renderLoopID: UUID
    private(set) var hasStopped = false
    let device: MTLDevice
    let commandQueue: MTLCommandQueue
    /// Wall-clock anchor for ambient time-motion (light-orbit drift, dither, spring
    /// vibration). Replaces the removed AppClock; mirrors the Mac/iOS path's
    /// `CACurrentMediaTime`-based elapsed clock in RaymarchRenderView so visionOS
    /// animates identically.
    let renderStartTime: CFTimeInterval = CACurrentMediaTime()
    var dynamicUniformBuffer: MTLBuffer
    var pipelineState: MTLRenderPipelineState?
    var depthState: MTLDepthStencilState

    // === UNIFIED PIPELINE CACHE ===
    // All specialized pipelines stored in a single cache with consistent key format.
    // Key format: "FT{type}_FI{iterations}..._N{0|1}_Q{0|1|2}" (FragmentPipelineIdentity.cacheKey)
    // This allows preset pipelines and quality preset pipelines to be looked up uniformly.
    //
    // Pipeline specialization strategy:
    // - Quality presets (iter6-iter16): Compiled with neon=false for speed
    // - Saved presets: Fully specialized with all known function constants
    // - On-demand: Built lazily when requested config not found in cache
    
    /// Unified pipeline cache - all specialized pipelines keyed by function constant signature
    var pipelineCache = BoundedPipelineCache<MTLRenderPipelineState>()
    /// Shared with the Mac/iPhone/iPad renderer: which pipeline draws, and
    /// which to build next.
    var pipelineSelector = ScenePipelineSelector()
    var literalPipelineCache = BoundedPipelineCache<MTLRenderPipelineState>(capacity: 2)

    /// Cache keys currently being built asynchronously by `enqueueBackgroundPipelineBuild`.
    /// Used to suppress duplicate background builds while a cache miss is being served
    /// by a quality-preset fallback on-frame. Actor-isolated — only touched from the
    /// Renderer actor.
    var pendingPipelineBuildKeys = PipelineBuildRegistry()
    var renderPipelineBuildRetryStates = BoundedPipelineCache<PipelineBuildRetryState>()

    // === UI UPDATE COORDINATION ===
    /// Coordinates UI updates without blocking MainActor during heavy rendering
    private(set) var uiUpdateCoordinator: UIUpdateCoordinator?

    /// Coordinates parameter smoothing and animation updates without blocking MainActor
    private(set) var sceneFrameCoordinator: SceneFrameCoordinator?

    // Cached constant matrices (computed once, reused every frame)
    let cachedRotationMatrix: matrix_float4x4

    // Smoothed render distance persists across frames and is folded into the
    // explicit frame preparation returned by updateGameState().
    var smoothedMaxViewDistance: Float = RenderSettings.maxViewDistance
    
    nonisolated(unsafe) private var genericFragmentTask: Task<Void, Never>?
    var screenshotSetupInProgress = false
    private var genericFragmentRetryAfter: TimeInterval = 0

    // Convolution pipeline preparation and offscreen source ownership.
    private var scenePreparation = ScenePreparationState()
    /// This frame did not wait for the renderer's own pipeline, because the Verified Engine is ready.
    private var skipsPipelineWait = false
    /// The scene the engine turned down all the same, which then waits like any other.
    private var generationEngineDeclined: UInt64?
    var postProcessRetryAfter: TimeInterval = 0
    nonisolated(unsafe) var postProcessPreparationTask: Task<Void, Never>?
    private var postProcessFragmentSourceTexture: MTLTexture?
    private let convolutionFilter = StereoConvolutionFilter()
    /// Post Processing layer stack: a tap filter per layer and two
    /// targets shaped like the convolution source to alternate between.
    private var stackTapFilters: [ConvolutionTapFilter] = []
    private var stackTextures: [MTLTexture] = []
    private let customFilters = CustomFilterPipelines(layout: .stereo)
    /// This frame's edge outline is drawn by the physical-pixel pass, so the
    /// scene's uniforms turn it off (see prepareFrameResources).
    var sceneOmitsEdgeDetection = false
    private weak var retiringConvolutionSource: MTLTexture?
    private var convolutionAllocationRetryAfter: TimeInterval = 0
    nonisolated(unsafe) private var convolutionAllocationTask: Task<Void, Never>?
    // Foveated spatial upscale (off unless the Upscaling setting is below
    // 100%): the entry pool, planner memory and per-slot parameter buffers.
    // See FoveatedUpscaleFrame.swift; the frame itself is in renderFrame.
    let foveatedUpscale: FoveatedUpscaleDriver
    nonisolated(unsafe) private var upscaleLandingTask: Task<Void, Never>?
    private var upscaleLandingRetryAfter: TimeInterval = 0
    var publishedUpscalerPath: String?
    // Custom-formula self-heal bookkeeping (see scheduleCustomLibrarySelfHeal
    // in RendererCustomShader.swift): set while a recovery activation is in
    // flight, with a minimum spacing between attempts so a formula that fails
    // to compile can't hot-loop the compiler.
    var customLibrarySelfHealInFlight = false
    var lastCustomLibrarySelfHealAttempt: TimeInterval = 0
    /// Invalidates an older async formula compile when a newer scene/formula
    /// activation starts before it finishes.
    var frameShaderBinding: SceneShaderBinding?
    var customShaderActivationGeneration: UInt64 = 0

    // MRU list of custom-formula hashes whose specialized pipelines stay
    // cached (see retainCustomShaderPipelines). Front = most recent.
    var recentCustomFormulaHashes: [String] = []
    
    // Cached view amplification mappings — avoids per-frame array allocation
    var cachedViewMappings: [MTLVertexAmplificationViewMapping] = []
    var cachedViewMappingsCount: Int = 0
    
    // Screenshot capture
    var screenshotTexture: MTLTexture?
    var screenshotPipeline: MTLRenderPipelineState?
    var screenshotDepthTexture: MTLTexture?
    var screenshotUniformBuffer: MTLBuffer?
    var pendingScreenshotContinuation: CheckedContinuation<Data?, Never>?
    var shouldCaptureScreenshot: Bool = false
    
    let frameSlots = FrameSlotPool(count: maxBuffersInFlight)

    /// One scene drawn by the engine in `Engine/`, while its switch is on; see EngineTrial.swift.
    var engineTrial = EngineTrialState()

    var uniformBufferOffset = 0

    var uniformBufferIndex = 0

    /// Per-in-flight counter buffers (2 × UInt32 = {stepSum, hitCount}) bound at
    /// BufferIndexBenchCounters for the benchmark iteration counter. One per slot
    /// so a frame's GPU writes never collide with the next frame's CPU zero.
    var benchCounterBuffers: [MTLBuffer] = []

    var uniforms: UnsafeMutablePointer<UniformsArray>

    /// Frame-to-frame march warm start, one pyramid per eye; see MarchGuide.swift.
    let marchGuide: MarchGuide

    nonisolated static let compositorRasterSampleCount = 1
    let rasterSampleCount: Int = Renderer.compositorRasterSampleCount
    let mtlVertexDescriptor: MTLVertexDescriptor  // Stored for pipeline building
    var hasLoggedFoveationAvailability = false
    var hasLoggedWorldTrackingWarning = false
    var hasLoggedDeviceAnchorInfo = false
    var hasLoggedMissingDeviceAnchor = false

    // === RESIDENCY SET (visionOS 2.0+) ===
    // Pre-validates GPU resource residency to reduce per-frame validation overhead
    var residencySet: MTLResidencySet?

    // Device pose smoothing removed — use raw device anchor from drawable for async timewarp
    
    // FPS tracking
    var lastPresentationTime: LayerRenderer.Clock.Instant?
    var smoothedFPS: Double = 0

    // Frame-budget governor: lowers the applied compositor Render Quality when
    // GPU frame time exceeds the display's frame budget and recovers toward the
    // user's slider (the ceiling) when it has headroom. Updated once per frame;
    // GPU times arrive from `recordFramePerf`, FPS is a secondary signal.
    var adaptiveRenderQuality = AdaptiveRenderQualityController()
    // Auto Upscaling: the Upscaling stop as a gear under the governor's
    // Render Quality throttle. Its `stop` is nil while it is off.
    var autoUpscale = AutoUpscaleController()
    // Last Auto Upscaling stop published to the Quality page (0 = off).
    var publishedAutoUpscaleStop: Float = -1
    // Display frame interval, estimated from presentation-time deltas (the
    // compositor reports no refresh rate). Sets the governor's GPU budget.
    var displayFrameInterval = DisplayFrameIntervalEstimator()
    /// `THRESHOLD_VISION_HALF_RATE=1`: scenes too slow for the display ask the
    /// compositor for an even half rate instead of missing refreshes. Off
    /// until it has been judged on a headset; see StereoFrameCadence.
    static let halfRateWhenSlow = ProcessInfo.processInfo.environment["THRESHOLD_VISION_HALF_RATE"] == "1"
    var frameCadence = StereoFrameCadence()

    // Last render-quality target pushed to layerRenderer.renderQuality. The
    // compositor smooths transitions, so we only re-set it when the target
    // actually changes (re-setting every frame would restart the ramp).
    var lastAppliedRenderQuality: Float = -1
    // Change-detection for the in-headset render diagnostics readout so we only
    // hop to MainActor when something the user can see has actually changed.
    var lastPublishedDiagnostics: DrawableDiagnostics?

    // One-shot log guard for visionOS 26+ queryDrawables() candidate sizes.
    var hasLoggedDrawableQualityOptions: Bool = false

    // Progressive-immersion portal pass (visionOS 26+): app-owned stencil
    // texture the compositor's drawable render context draws its portal mask
    // into. Memoryless (clear → dontCare, consumed within the pass); rebuilt
    // when the drawable geometry changes. See encodeDrawableRenderContextPass.
    var portalStencilTexture: MTLTexture?
    var hasLoggedProgressivePortal: Bool = false

    var lastHandTrackingUpdateTime: TimeInterval = 0  // Throttle hand UI updates
    var lastHandDiagnosticsPublishTime: TimeInterval = 0
    // Hand Attraction: last-known palm positions, written synchronously in
    // updateHandTracking (Renderer actor) and read back the same frame in
    // updateGameState — no actor hop needed since GestureProcessor's state
    // of this data is @MainActor-isolated and would require one.
    var lastLeftHandPalmPosition: SIMD3<Float> = .zero
    var lastLeftHandTrackedForAttraction: Bool = false
    var lastRightHandPalmPosition: SIMD3<Float> = .zero
    var lastRightHandTrackedForAttraction: Bool = false
    // Forearm capsule endpoints (world space) for the Hand Attraction forearm
    // extension — wrist + elbow per arm, captured alongside the palms.
    var lastLeftForearmWrist: SIMD3<Float> = .zero
    var lastLeftForearmElbow: SIMD3<Float> = .zero
    var lastLeftForearmTracked: Bool = false
    var lastRightForearmWrist: SIMD3<Float> = .zero
    var lastRightForearmElbow: SIMD3<Float> = .zero
    var lastRightForearmTracked: Bool = false
    // Hand-tracking dispatch coordination between the render loop (Renderer actor)
    // and the serial off-main GestureProcessor. A single Mutex
    // replaces the previous pair of `nonisolated(unsafe)` flags: the render loop
    // is synchronous, but `finishHandTrackingDispatch()` runs off-actor from a
    // Task continuation, so we need real synchronization on the state they share
    // (in-flight flag + accumulated delta).
    struct HandTrackingDispatchState {
        var inFlight: Bool = false
        var pendingDelta: Float = 0
    }
    let handTrackingDispatchState = Mutex(HandTrackingDispatchState())
    var hasLoggedHandTrackingNil: Bool = false          // One-shot guard for nil provider log
    var lastHandTrackingStateLogTime: TimeInterval = 0  // Throttle non-running state logs
    var lastHandAnchorLatencyLogTime: TimeInterval = 0  // Throttle anchor-latency diagnostic
    var cachedDeltaTime: Float = 1.0 / 90.0  // Cached for use in updateGameState
    var lastPerfLogTime: TimeInterval = 0
    let perfLogFrameMsThreshold: Double = 30.0  // ~33 FPS
    private var lastFPSConsoleLogTime: TimeInterval = 0  // For periodic FPS console logging

    // Shared music-reactive engine. Owns all per-target oscillator/envelope state,
    // damped source levels, the triplet-gain cache, and the reusable operation
    // buffer. The same engine type backs the macOS render path so the
    // response-curve / LFO / dispatch math lives in exactly one place.


    // Lifetime is bounded to init/deinit; the task body still hops back onto the actor.
    nonisolated(unsafe) private var setupTask: Task<Void, Never>?
    // Track detached background builds so they can be cancelled during teardown.
    // `internal` (not `fileprivate`) because the Renderer is split across extension
    // files under Rendering/Core/ that mutate these task maps.
    nonisolated(unsafe) var backgroundRenderPipelineBuildTasks: [String: Task<Void, Never>] = [:]
    // At most one hand-tracking dispatch task is in flight due to handTrackingDispatchState.
    // Mutex-protected (was `nonisolated(unsafe)`): the detached dispatch's
    // `defer` cleared the slot concurrently with the actor's teardown cancel —
    // a data race that could lose a teardown cancel.
    private let handTrackingDispatchTaskLock = Mutex<Task<Void, Never>?>(nil)
    nonisolated var handTrackingDispatchTask: Task<Void, Never>? {
        get { handTrackingDispatchTaskLock.withLock { $0 } }
        set { handTrackingDispatchTaskLock.withLock { $0 = newValue } }
    }

    // Open the render archive on a worker.
    nonisolated(unsafe) var renderArchiveTask: Task<PipelineBinaryArchive?, Never>?
    /// Coalesces archive serialization after bursts of lazy render-pipeline
    /// builds — rescheduled on each build, fires once the burst settles.
    nonisolated(unsafe) var archiveSerializeTask: Task<Void, Never>?

    var smoothedScale: Float = 1.0
    
    var lastImmersiveSpaceState: AppModel.ImmersiveSpaceState?

    var mesh: MTKMesh
    
    // Cached mesh vertex layout — avoids per-frame enumeration + type-casting of MDLVertexBufferLayout
    struct CachedMeshBinding {
        let bufferIndex: Int
        let buffer: MTLBuffer
        let offset: Int
    }
    var cachedMeshBindings: [CachedMeshBinding] = []

    let arSession: ARKitSession
    let worldTracking: WorldTrackingProvider
    var handTracking: HandTrackingProvider?

    // === PLANTED SPATIAL RADIAL MENU ===
    // Navigation is the same canonical hierarchy consumed by the Mac host.
    // Only the renderer and direct-hand reducer are visionOS-specific.
    let spatialRadialHierarchy: NavigationHierarchy
    var spatialRadialInteraction = SpatialRadialInteractionState()
    var latestSpatialHandPose: HandPoseSnapshot?
    var pendingSpatialActivationPose: HandPoseSnapshot?
    var pendingSpatialActivationHand: SpatialRadialHand?
    var spatialHandTrackingIsRunning = false
    var lastSpatialHandTrackingLossTime: TimeInterval = -.infinity
    var spatialRadialPresentationGeneration: UInt64 = 0
    var latestDevicePosition = SIMD3<Float>.zero
    var hasValidDevicePose = false
    /// Eye height the scene is lifted by, and the scene load it was measured
    /// for (see `RenderSettings.sceneWorldOffset`).
    var sceneEyeHeight: Float?
    var sceneEyeHeightGeneration: UInt64 = 0
    var spatialRadialPipeline: MTLRenderPipelineState?
    var spatialRadialDepthState: MTLDepthStencilState?
    var spatialRadialInstanceBuffer: MTLBuffer?
    var spatialRadialLabelAtlas: SpatialRadialLabelAtlas?

    // === ENVIRONMENT UNDERSTANDING ===
    // Room tracking supplies a current-room mesh whose oriented rectangular fit
    // drives Bound to Space. Scene reconstruction provides a lower-confidence
    // bounds fallback until Room Tracking identifies the current room.
    var roomTracking: RoomTrackingProvider?
    // The scanned surroundings as world-space triangle soup per mesh anchor.
    // The anchorUpdates stream task writes the cache and flags it dirty; a
    // throttled task periodically refits `meshRoomBounds` from all anchors.
    var sceneReconstruction: SceneReconstructionProvider?
    let environmentMeshes = Mutex<[UUID: [SIMD3<Float>]]>([:])  // world tri soup (v0,v1,v2 triples)
    let environmentMeshesDirty = Mutex<Bool>(false)
    struct TrackedRoomBoundsState: Sendable {
        var anchorID: UUID
        var bounds: EnvironmentRoomBounds
    }
    let trackedRoomBounds = Mutex<TrackedRoomBoundsState?>(nil)
    let meshRoomBounds = Mutex<EnvironmentRoomBounds?>(nil)
    nonisolated(unsafe) var roomUpdatesTask: Task<Void, Never>?
    nonisolated(unsafe) var meshUpdatesTask: Task<Void, Never>?
    nonisolated(unsafe) var envBakeTask: Task<Void, Never>?
    let layerRenderer: LayerRenderer
    let appModel: AppModel

    /// Display state stamped into `ColorSchemeParams.edrHeadroom` each frame
    /// (see RendererGameState). Vision Pro composites float-format layers with
    /// a fixed 2.0x SDR-white EDR headroom; an 8-bit sRGB layer stays at the
    /// neutral 1.0 so the display mapping remains pure SDR. Unlike Mac/iOS
    /// there is no per-frame headroom query, so this is decided once from the
    /// layer's color format.
    let displayEDRHeadroom: Float

    init?(
        _ layerRenderer: LayerRenderer,
        appModel: AppModel,
        renderLoopID: UUID,
        spatialRadialHierarchy: NavigationHierarchy
    ) {
        self.renderLoopID = renderLoopID
        self.layerRenderer = layerRenderer
        self.device = layerRenderer.device
        // Stop the launch prewarm from starting new compiles, and remember the
        // real layer formats so the next launch's prewarm builds descriptors
        // that hit this renderer's archive lookups exactly.
        CompositorPipelinePrewarm.rendererDidStart(layerRenderer: layerRenderer)
        self.displayEDRHeadroom = layerRenderer.configuration.colorFormat == .rgba16Float
            ? QualityConfig.visionEDRHeadroom
            : 1.0
        guard let queue = self.device.makeCommandQueue() else {
            if RENDERER_DEBUG { print("❌ Failed to create command queue") }
            return nil
        }
        self.commandQueue = queue
        self.appModel = appModel
        self.spatialRadialHierarchy = spatialRadialHierarchy
        
        // Initialize UI update coordinator to prevent UI blocking during heavy rendering
        self.uiUpdateCoordinator = UIUpdateCoordinator(appModel: appModel)

        // Initialize parameter update coordinator to batch smoothing/animation updates
        self.sceneFrameCoordinator = SceneFrameCoordinator(appModel: appModel)

        // Pre-compute constant rotation matrix (never changes)
        self.cachedRotationMatrix = matrix4x4_rotation(radians: -.pi/2, axis: [0, 1, 0])

        let device = self.device

        let uniformBufferSize = alignedUniformsSize * maxBuffersInFlight

        guard let uniformBuffer = self.device.makeBuffer(length: uniformBufferSize,
                                                          options: [MTLResourceOptions.storageModeShared]) else {
            if RENDERER_DEBUG { print("❌ Failed to create uniform buffer") }
            return nil
        }
        self.dynamicUniformBuffer = uniformBuffer

        self.dynamicUniformBuffer.label = "UniformBuffer"
        self.marchGuide = MarchGuide(device: device, eyeCount: 2)
        // One parameter buffer per in-flight frame slot, like the uniforms.
        self.foveatedUpscale = FoveatedUpscaleDriver(device: device, slotCount: maxBuffersInFlight)

        for slot in 0..<maxBuffersInFlight {
            guard let buffer = device.makeBuffer(length: MemoryLayout<UInt32>.stride * 2,
                                                options: .storageModeShared) else {
                return nil
            }
            buffer.label = "BenchCounters[\(slot)]"
            self.benchCounterBuffers.append(buffer)
        }

        uniforms = UnsafeMutableRawPointer(dynamicUniformBuffer.contents()).bindMemory(to:UniformsArray.self, capacity:1)

        let mtlVertexDescriptor = Renderer.buildMetalVertexDescriptor()
        self.mtlVertexDescriptor = mtlVertexDescriptor

        let depthStateDescriptor = MTLDepthStencilDescriptor()
        depthStateDescriptor.depthCompareFunction = MTLCompareFunction.less
        depthStateDescriptor.isDepthWriteEnabled = true
        guard let depthState = device.makeDepthStencilState(descriptor: depthStateDescriptor) else {
            if RENDERER_DEBUG { print("❌ Failed to create depth stencil state") }
            return nil
        }
        self.depthState = depthState

        do {
            mesh = try Renderer.buildMesh(device: device, mtlVertexDescriptor: mtlVertexDescriptor)
        } catch {
            if RENDERER_DEBUG { print("❌ Unable to build MetalKit Mesh: \(error)") }
            return nil
        }

        // Pre-compute mesh vertex layout bindings (avoids per-frame enumeration + type-cast)
        for (index, element) in mesh.vertexDescriptor.layouts.enumerated() {
            guard let layout = element as? MDLVertexBufferLayout, layout.stride != 0 else { continue }
            let buf = mesh.vertexBuffers[index]
            cachedMeshBindings.append(CachedMeshBinding(bufferIndex: index, buffer: buf.buffer, offset: buf.offset))
        }

        worldTracking = WorldTrackingProvider()
        handTracking = HandTrackingProvider()
        arSession = ARKitSession()
        
        // Nonessential setup is deliberately started only after the first frame
        // has been committed. Scheduling it here can let this task win the actor
        // executor immediately after init and delay the compositor's first frame.
    }

    /// Starts nonessential renderer warm-up after CompositorServices has received
    /// its first submitted scene frame. Loading clears leave compiler capacity
    /// available for that scene. This is actor-isolated and idempotent.
    var hasSubmittedScene: Bool { setupTask != nil }

    private func startPostFirstFrameSetupIfNeeded() {
        guard setupTask == nil else { return }

        setupTask = Task { [weak self] in
            guard let self else { return }

            await self.setupResidencySet()
            guard !Task.isCancelled else { return }
            await self.scheduleArchiveSerialize()

            await MainActor.run {
                self.appModel.markRendererStartupComplete(renderLoopID: self.renderLoopID)
            }
        }
    }

    /// Stop owned work when the loop exits, not when ARC eventually destroys
    /// the renderer. Long-lived AR tasks retain self across suspension and can
    /// otherwise prevent deinit (and therefore their own cancellation) forever.
    func stopRendering() {
        guard !hasStopped else { return }
        hasStopped = true
        setupTask?.cancel()
        postProcessPreparationTask?.cancel()
        convolutionAllocationTask?.cancel()
        upscaleLandingTask?.cancel()
        // Frames in flight keep their entry; everything else is freed now
        // rather than when ARC gets round to the renderer.
        foveatedUpscale.reset()
        genericFragmentTask?.cancel()
        renderArchiveTask?.cancel()
        archiveSerializeTask?.cancel()
        handTrackingDispatchTask?.cancel()
        roomUpdatesTask?.cancel()
        meshUpdatesTask?.cancel()
        envBakeTask?.cancel()
        pendingPipelineBuildKeys.invalidate()
        for task in backgroundRenderPipelineBuildTasks.values { task.cancel() }
        pendingScreenshotContinuation?.resume(returning: nil)
        pendingScreenshotContinuation = nil
        shouldCaptureScreenshot = false
        arSession.stop()
    }

    deinit {
        setupTask?.cancel()
        postProcessPreparationTask?.cancel()
        convolutionAllocationTask?.cancel()
        upscaleLandingTask?.cancel()
        genericFragmentTask?.cancel()
        renderArchiveTask?.cancel()
        archiveSerializeTask?.cancel()
        handTrackingDispatchTask?.cancel()
        roomUpdatesTask?.cancel()
        meshUpdatesTask?.cancel()
        envBakeTask?.cancel()
        for task in backgroundRenderPipelineBuildTasks.values {
            task.cancel()
        }
        backgroundRenderPipelineBuildTasks.removeAll(keepingCapacity: false)
    }
    
    @MainActor
    static func startRenderLoop(_ layerRenderer: LayerRenderer, appModel: AppModel) {
        guard let renderLoopID = appModel.beginRenderLoopRegistration(
            layerIdentity: ObjectIdentifier(layerRenderer)
        ) else { return }
        let spatialRadialHierarchy = NavigationHierarchy.application(
            availability: .resolve(
                profile: appModel.platformProfile,
                allowsCustomScenes: AppModel.allowCustomScenes,
                includesGestureEditing: true,
                includesMixedRealityScenes: MixedRealitySceneCatalogSettings.includesScenes
            )
        )
        let renderLoopTask = Task(
            executorPreference: RendererTaskExecutor.shared
        ) { [appModel, layerRenderer, spatialRadialHierarchy] in
            guard let renderer = Renderer(
                layerRenderer,
                appModel: appModel,
                renderLoopID: renderLoopID,
                spatialRadialHierarchy: spatialRadialHierarchy
            ) else {
                await MainActor.run {
                    guard appModel.activeRenderLoopID == renderLoopID else {
                        return
                    }
                    appModel.immersiveSpaceState = .closed
                    appModel.clearRendererHandlers(renderLoopID: renderLoopID)
                }
                return
            }
            
            // Renderer construction performs synchronous driver work. A newer
            // compositor registration may replace this one while that happens,
            // so stale tasks must not overwrite the new renderer's handlers.
            let installedHandlers = await MainActor.run { () -> Bool in
                guard appModel.activeRenderLoopID == renderLoopID,
                      !Task.isCancelled else {
                    return false
                }

                // Setup screenshot capture handler
                appModel.captureScreenshotHandler = {
                    await renderer.captureScreenshot()
                }
                
                // Setup pipeline preparation handler. Queue specialization
                // off-actor so an on-demand Metal compile can never starve the
                // serial executor that also submits compositor frames.
                appModel.preparePipelineHandler = { preset in
                    _ = await renderer.getPipeline(forPreset: preset)
                }
                
                // Setup pipeline preparation for specific iteration/ray step values
                // Called when sliders change to pre-compile the needed pipeline
                appModel.preparePipelineForValuesHandler = { iterations, _ in
                    // Build the render PSO detached, awaiting it without holding
                    // the renderer actor's serial executor. The ray-step budget
                    // is a uniform, not part of the pipeline identity.
                    _ = await renderer.getPipeline(forIterations: iterations)
                }

                // Setup force-recompile handler (debug "Force Recompile" button).
                appModel.forceShaderRecompileHandler = {
                    await renderer.forceRecompileShaders()
                }

                appModel.prepareSurfaceEffectHandler = { [renderSettings = appModel.renderSettings] formula, surface in
                    let prepared = try await renderer.activateEmbeddedFormula(formula?.isBundledConstructionPrimitive == true ? nil : formula, surfaceEffect: surface)
                    if let prepared { renderSettings.registerPreparedShader(prepared, for: formula) }
                }
                appModel.activateEmbeddedFormulaHandler = { [renderSettings = appModel.renderSettings] formula in
                    let prepared = try await renderer.activateEmbeddedFormula(
                        formula,
                        surfaceEffect: renderSettings.surfaceEffect)
                    if let prepared { renderSettings.registerPreparedShader(prepared, for: formula) }
                }

                // Browse-tab prewarm: compile a formula's library into the
                // compiler cache WITHOUT installing it, so tapping a prewarmed
                // custom scene skips the ~10–40 s compile.
                appModel.warmCustomFormulaLibraryHandler = { [renderSettings = appModel.renderSettings] formula in
                    try await renderer.prewarmCustomFormula(
                        formula,
                        surfaceEffect: renderSettings.surfaceEffect)
                }

                // The spatial menu renders inside this compositor layer. Its
                // presentation closure captures the latest tracked palm once;
                // later samples move only the cursor through the planted frame.
                // While the feature gate is off, the handlers stay nil and every
                // menu gesture routes to the conventional controls window.
                if AppModel.spatialRadialMenuEnabled {
                    appModel.presentSpatialMenuHandler = {
                        [weak appModel = appModel, weak renderer] nodeID in
                        guard let appModel, let renderer else { return }
                        let generation = appModel.beginSpatialMenuPresentationRequest()
                        appModel.setSpatialMenuVisible(true)
                        guard appModel.isSpatialMenuVisible else {
                            Task { [weak renderer] in
                                await renderer?.dismissSpatialRadialMenu(
                                    generation: generation
                                )
                            }
                            return
                        }

                        Task { [weak appModel, weak renderer] in
                            guard let renderer else { return }
                            let result = await renderer.presentSpatialRadialMenu(
                                focusing: nodeID,
                                generation: generation
                            )
                            guard result == .unavailable else { return }
                            await MainActor.run {
                                guard let appModel,
                                      appModel.isCurrentSpatialMenuPresentationRequest(generation)
                                else { return }
                                appModel.setSpatialMenuVisible(false)
                                appModel.revealMenuWindowForSpatialNavigation()
                            }
                        }
                    }
                    appModel.dismissSpatialMenuHandler = {
                        [weak appModel = appModel, weak renderer] in
                        guard let appModel else { return }
                        let generation = appModel.beginSpatialMenuPresentationRequest()
                        appModel.setSpatialMenuVisible(false)
                        Task { [weak renderer] in
                            await renderer?.dismissSpatialRadialMenu(
                                generation: generation
                            )
                        }
                    }
                }
                return true
            }
            guard installedHandlers, !Task.isCancelled else {
                await renderer.stopRendering()
                return
            }


            // If an embedded formula was already registered (e.g. opening a
            // custom .thresh/.threshfx from Finder, which opens the
            // immersive space with `activeEmbeddedFormula` already set), activate
            // it so the renderer compiles the custom MTLLibrary instead of
            // rendering fog/sky only.
            //
            // CRITICAL: this must NOT be awaited before `renderLoop()`. A cold
            // custom-shader compile takes tens of seconds (the synthesized
            // source is ~400 KB: ~26–33 s on an M1 Pro, measured 2026-09), and
            // on visionOS the compositor
            // kills the app (no Swift trace) if the first frame doesn't arrive
            // shortly after the immersive space opens. Awaiting the compile here
            // delayed first-frame past that deadline — which is exactly why every
            // custom scene opened externally crashed EXCEPT the active/default one
            // (a `libraryCache` hit that returns instantly). Activate
            // concurrently instead: the render loop starts immediately and
            // submits frames (the frame path renders a safe fallback and
            // `scheduleCustomLibrarySelfHeal` swaps the custom DE in once the
            // library is ready). The compile itself is also off-thread now
            // (CustomShaderCompiler.library uses the async makeLibrary API).
            // The handler didSet owns startup preparation and deferred scene commits.

            guard !Task.isCancelled else {
                await renderer.stopRendering()
                await MainActor.run {
                    appModel.clearRendererHandlers(renderLoopID: renderLoopID)
                }
                return
            }
            
            // Authorization and ARKit provider startup can take long enough for
            // CompositorServices to kill a non-debug launch that has not produced
            // its first frame yet. Start them concurrently and render immediately;
            // renderFrame uses the documented nil device-anchor path (identity
            // pose, no late reprojection) until world tracking becomes available.
            let arSessionStartupTask = Task {
                await renderer.startARSession()
            }
            defer { arSessionStartupTask.cancel() }

            await renderer.renderLoop()

            await MainActor.run {
                // Complete the current registration atomically; a queued state
                // callback may otherwise arrive after its ID has been cleared.
                appModel.updateImmersiveSpaceState(.closed, renderLoopID: renderLoopID)
                appModel.clearRendererHandlers(renderLoopID: renderLoopID)
            }
        }

        appModel.setActiveRenderLoopTask(renderLoopTask, id: renderLoopID)
    }
    
    static func buildMetalVertexDescriptor() -> MTLVertexDescriptor {
        // Create a Metal vertex descriptor specifying how vertices will by laid out for input into our render
        //   pipeline and how we'll layout our Model IO vertices

        let mtlVertexDescriptor = MTLVertexDescriptor()

        mtlVertexDescriptor.attributes[VertexAttribute.position.rawValue].format = MTLVertexFormat.float3
        mtlVertexDescriptor.attributes[VertexAttribute.position.rawValue].offset = 0
        mtlVertexDescriptor.attributes[VertexAttribute.position.rawValue].bufferIndex = BufferIndex.meshPositions.rawValue

        mtlVertexDescriptor.attributes[VertexAttribute.texcoord.rawValue].format = MTLVertexFormat.float2
        mtlVertexDescriptor.attributes[VertexAttribute.texcoord.rawValue].offset = 0
        mtlVertexDescriptor.attributes[VertexAttribute.texcoord.rawValue].bufferIndex = BufferIndex.meshGenerics.rawValue

        mtlVertexDescriptor.layouts[BufferIndex.meshPositions.rawValue].stride = 12
        mtlVertexDescriptor.layouts[BufferIndex.meshPositions.rawValue].stepRate = 1
        mtlVertexDescriptor.layouts[BufferIndex.meshPositions.rawValue].stepFunction = MTLVertexStepFunction.perVertex

        mtlVertexDescriptor.layouts[BufferIndex.meshGenerics.rawValue].stride = 8
        mtlVertexDescriptor.layouts[BufferIndex.meshGenerics.rawValue].stepRate = 1
        mtlVertexDescriptor.layouts[BufferIndex.meshGenerics.rawValue].stepFunction = MTLVertexStepFunction.perVertex

        return mtlVertexDescriptor
    }

    // Pipeline cache telemetry (debug-only logging in selection paths)
    var renderPipelineCacheHits: Int = 0
    var renderPipelineCacheMisses: Int = 0
    var lastPipelineTelemetryLogTime: TimeInterval = 0
    var lastPipelineMissHistogramLogTime: TimeInterval = 0
    var renderPipelineMissKeyCounts: [String: Int] = [:]
    var renderPipelineSelectionCounts: [String: Int] = [:]
    
    // Track last logged pipeline to avoid spam
    var lastLoggedPipelineKey: String = ""
    
    /// The frame being prepared: its structural constants and the pipelines
    /// built for them. `selectScenePipeline` picks among them.
    var selectedIdentity: FragmentPipelineIdentity?
    var selectedStructural: ScenePipelineSelector.Structural<MTLRenderPipelineState>?
    /// What stands in for the scene's own pipelines; nil once one is built.
    var fallbackVariant: String?
    /// When the current selection started being served by a fallback (generic
    /// or runtime-gated) pipeline; nil while one of the scene's own is bound.
    var fallbackPipelineSince: TimeInterval?
    static let fallbackPipelineGovernorHold: TimeInterval = 8

    static func buildMesh(device: MTLDevice,
                          mtlVertexDescriptor: MTLVertexDescriptor) throws -> MTKMesh {
        /// Create and condition mesh data to feed into a pipeline using the given vertex descriptor

        let metalAllocator = MTKMeshBufferAllocator(device: device)

        let mdlMesh = MDLMesh.newEllipsoid(withRadii: .init(repeating: 100),
                                           radialSegments: 64,
                                           verticalSegments: 32,
                                           geometryType: .triangles,
                                           inwardNormals: false,
                                           hemisphere: false,
                                           allocator: metalAllocator)

        let mdlVertexDescriptor = MTKModelIOVertexDescriptorFromMetal(mtlVertexDescriptor)

        guard let attributes = mdlVertexDescriptor.attributes as? [MDLVertexAttribute] else {
            throw RendererError.badVertexDescriptor
        }
        attributes[VertexAttribute.position.rawValue].name = MDLVertexAttributePosition
        attributes[VertexAttribute.texcoord.rawValue].name = MDLVertexAttributeTextureCoordinate

        mdlMesh.vertexDescriptor = mdlVertexDescriptor

        return try MTKMesh(mesh:mdlMesh, device:device)
    }

    func renderFrame() {
        /// Per frame updates hare

        var frameBreakdown = FramePhaseBreakdown()

        // Apply GPU backpressure before requesting a compositor frame or its
        // drawable. A timeout owns no frame and must not present untouched
        // textures. Two slots still allow CPU encoding to overlap GPU work.
        let inFlightWaitStart = CACurrentMediaTime()
        let inFlightWaitTraceState = RenderTrace.begin("InFlight Wait")
        let frameSlot = frameSlots.acquire(timeout: .now() + .milliseconds(100))
        RenderTrace.end("InFlight Wait", inFlightWaitTraceState)
        frameBreakdown.inFlightWaitMs = (CACurrentMediaTime() - inFlightWaitStart) * 1000.0
        guard let frameSlot else {
            RenderTrace.event("GPU Stall", "Frame slot acquisition timed out before requesting a frame (100ms)")
            return
        }
        var shouldReleaseFrameSlot = true
        defer {
            if shouldReleaseFrameSlot { frameSlots.release(frameSlot) }
        }
        guard !hasStopped, !Task.isCancelled else { return }

        guard let frame = layerRenderer.queryNextFrame() else {
            // The async render loop yields before each iteration; return here
            // instead of blocking the Renderer actor when the compositor has no
            // frame ready yet.
            return
        }

        // Brackets the whole frame (every return path below) as one Instruments
        // signpost interval; see RenderSignposts.swift.
        let frameTraceState = RenderTrace.begin("Frame")
        defer { RenderTrace.end("Frame", frameTraceState) }

        frame.startUpdate()

        // Perform frame independent work

        frame.endUpdate()

        // Drive the compositor's runtime render quality before querying the
        // drawable, so the drawable is sized for the requested quality. This is the
        // visionOS-native (and foveation-aware) resolution control — see
        // applyRenderQualityIfNeeded. The user's Render Quality slider is the
        // ceiling; the adaptive governor lowers the applied value to keep GPU time
        // inside the display's frame budget and recovers toward the ceiling when
        // there's headroom (no-op when disabled). smoothedFPS is the prior frame's
        // value here (updated later this frame); GPU times lag a few frames.
        // Auto Quality has no user ceiling: the governor may climb to the
        // platform maximum. Manual mode renders exactly the slider value.
        let renderQualityCeiling = appModel.renderSettings.adaptiveRenderQualityEnabled
            ? QualityConfig.visionMaxRenderQuality
            : appModel.renderSettings.renderQuality
        let governorNow = CACurrentMediaTime()
        // Resolution goes first: while Auto Upscaling has a lower stop left,
        // Render Quality may not drop; the governor's wish to shed shifts the
        // gearbox down instead (see AutoUpscaleController).
        let upscaleAuto = autoUpscaleAllowed
        let gearStop = autoUpscale.stop
            ?? QualityConfig.nearestVisionUpscaleScaleOption(appModel.renderSettings.visionUpscaleScale)
        var effectiveRenderQuality = adaptiveRenderQuality.update(
            smoothedFPS: smoothedFPS,
            ceiling: renderQualityCeiling,
            // No per-scene floor: every scene renders under the same adaptive
            // policy, so the governor floor is the constant Auto minimum.
            sceneFloor: QualityConfig.visionAutoMinRenderQuality,
            now: governorNow,
            enabled: appModel.renderSettings.adaptiveRenderQualityEnabled,
            frameInterval: displayFrameInterval.interval,
            shedLocked: upscaleAuto && gearStop > QualityConfig.visionMinUpscaleScale
        )
        // A shift hands the governor the Render Quality to continue from.
        // Settled before any upscale work reads the scale.
        if let shift = autoUpscale.update(
            enabled: upscaleAuto,
            manualStop: appModel.renderSettings.visionUpscaleScale,
            quality: effectiveRenderQuality,
            ceiling: renderQualityCeiling,
            pressureFor: adaptiveRenderQuality.shedPressureDuration(now: governorNow),
            allowUpshift: !adaptiveRenderQuality.isAtFallbackRate,
            gpuMs: adaptiveRenderQuality.filteredGPUMs,
            budgetMs: AdaptiveRenderQualityLaw.gpuBudgetMs(
                frameInterval: displayFrameInterval.interval ?? adaptiveRenderQuality.tuning.fallbackFrameInterval,
                tuning: adaptiveRenderQuality.activeTuning),
            now: governorNow
        ) {
            effectiveRenderQuality = adaptiveRenderQuality.rebase(
                quality: shift.quality, ceiling: renderQualityCeiling, now: governorNow)
            if RENDERER_DEBUG {
                print("⚙️ Auto Upscaling → \(Int((shift.stop * 100).rounded()))%, Render Quality \(String(format: "%.2f", effectiveRenderQuality))")
            }
        }
        publishAutoUpscaleStop(autoUpscale.stop)
        applyRenderQualityIfNeeded(renderQuality: effectiveRenderQuality)
        frameBreakdown.renderQuality = effectiveRenderQuality

        if Self.halfRateWhenSlow {
            let repeats = Int32(frameCadence.update(gpuMs: adaptiveRenderQuality.filteredGPUMs,
                                                    refreshInterval: displayFrameInterval.interval, now: governorNow))
            if layerRenderer.minimumFrameRepeatCount != repeats {
                layerRenderer.minimumFrameRepeatCount = repeats
                print("🧪 Vision frame rate → \(repeats == 0 ? "full" : "half")")
            }
        }

        guard let timing = frame.predictTiming() else {
            return
        }
        let clockWaitStart = CACurrentMediaTime()
        let clockWaitTraceState = RenderTrace.begin("Clock Wait")
        LayerRenderer.Clock().wait(until: timing.optimalInputTime)
        RenderTrace.end("Clock Wait", clockWaitTraceState)
        frameBreakdown.clockWaitMs = (CACurrentMediaTime() - clockWaitStart) * 1000.0

        let presentationTime = timing.presentationTime
        let time = LayerRenderer.Clock.Instant.epoch.duration(to: presentationTime).timeInterval
        // Trackable anchors (hands) predict to `trackableAnchorTime`, NOT
        // presentation time — CompositorServices documents the offset between the
        // two as variable and recommends querying it per-frame
        // (CompositorServices/frame_timing.h, `cp_frame_timing_get_trackable_anchor_time`).
        // The device anchor is the documented exception and keeps presentation
        // time, as ARKit's note says. Before visionOS 2.0 there is no trackable
        // anchor time, so hands fall back to presentation time.
        let handQueryTime: TimeInterval
        handQueryTime = LayerRenderer.Clock.Instant.epoch
            .duration(to: timing.trackableAnchorTime).timeInterval
        let deviceAnchor = worldTracking.state == .running
            ? worldTracking.queryDeviceAnchor(atTimestamp: time)
            : nil
        if let deviceAnchor, deviceAnchor.isTracked {
            let transform = deviceAnchor.originFromAnchorTransform
            latestDevicePosition = SIMD3<Float>(
                transform.columns.3.x,
                transform.columns.3.y,
                transform.columns.3.z
            )
            hasValidDevicePose = true
        } else {
            hasValidDevicePose = false
        }
        if deviceAnchor == nil, !hasLoggedMissingDeviceAnchor {
            hasLoggedMissingDeviceAnchor = true
            print("⚠️ Device anchor unavailable; rendering with identity pose until world tracking is ready")
        }

        guard let commandBuffer = commandQueue.makeCommandBuffer() else {
            if RENDERER_DEBUG { print("⚠️ Failed to create command buffer; skipping frame") }
            return
        }
        // Traces this command buffer's commit→completion latency regardless of
        // which of the frame's several `commandBuffer.commit()` call sites ends
        // up firing.
        RenderTrace.traceGPU("GPU Frame", commandBuffer: commandBuffer)

        // Use residency set to ensure all resources stay GPU-resident during this frame
        if let set = residencySet {
            commandBuffer.useResidencySet(set)
        }

        // Begin submission before acquiring drawable textures, matching the
        // compositor frame lifecycle. Acquisition can itself wait on the
        // compositor; delaying this notification until after CPU preparation
        // leaves that wait outside the submission phase.
        frame.startSubmission()

        // Query drawable using the appropriate API for the OS version
        // visionOS 26+ uses queryDrawables() which supports renderQuality and fovea
        let drawable: LayerRenderer.Drawable
        let drawables = frame.queryDrawables()
        guard let selectedDrawable = selectDrawable(from: drawables) else {
            // CompositorServices documents a zero-count result as a cancelled,
            // invalid frame. Do not call endSubmission (or access the frame
            // in any other way) after this point.
            return
        }
        drawable = selectedDrawable
        // Install cleanup only after acquisition succeeds: an empty query
        // invalidates the frame, including the right to end its submission.
        defer { frame.endSubmission() }

        // Publish the actual drawable resolution + quality to the control window
        // so the user can confirm native render resolution in-headset.
        publishRenderDiagnostics(drawable: drawable)
        let physicalSize = drawable.rasterizationRateMaps.first?.physicalSize(layer: 0)
        frameBreakdown.physicalWidth = physicalSize?.width ?? Int(drawable.views[0].textureMap.viewport.width)
        frameBreakdown.physicalHeight = physicalSize?.height ?? Int(drawable.views[0].textureMap.viewport.height)

        // CPU work timing excludes the explicit clock wait + in-flight wait.
        let cpuEncodeStart = CACurrentMediaTime()

        drawable.deviceAnchor = deviceAnchor

        let settings = appModel.renderSettings

        let frameResources = frameSlots

        // Update hand tracking and process gestures
        let handTrackingStart = CACurrentMediaTime()
        self.updateHandTracking(atTime: time, anchorQueryTime: handQueryTime)
        frameBreakdown.handTrackingMs = (CACurrentMediaTime() - handTrackingStart) * 1000.0

        let settingsUpdateStart = CACurrentMediaTime()
        let left = latestSpatialHandPose?.leftHand
        let right = latestSpatialHandPose?.rightHand
        func pinch(_ value: Float?) -> Float {
            guard let value, value.isFinite else { return 0 }
            return min(1, max(0, value))
        }
        let input = SceneFrameInput(
            timestamp: CACurrentMediaTime(),
            mixedImmersion: appModel.immersionStyleForRenderer == .mixed,
            fingers: BandLevels(
                leftIndexPinch: pinch(left?.indexPinch),
                leftMiddlePinch: pinch(left?.middlePinch),
                leftRingPinch: pinch(left?.ringPinch),
                rightIndexPinch: pinch(right?.indexPinch),
                rightMiddlePinch: pinch(right?.middlePinch),
                rightRingPinch: pinch(right?.ringPinch)
            )
        )
        var candidateFrame = sceneFrameCoordinator?.frame(input)
            ?? EvaluatedSceneFrame.capture(settings, at: input.timestamp)
        // Before the filters are prepared: the engine draws a Kaleidoscope itself.
        if engineTrial.driver.takes(candidateFrame.settings) { candidateFrame.settings.moveKaleidoscopeIntoSpace() }
        let drawableRenderContext = beginDrawableRenderContext(commandBuffer: commandBuffer, drawable: drawable)
        func presentLoadingFrame() {
            // Also reached after the scene pass was encoded; whatever it wrote
            // to the march guide is not worth tracking through this path.
            marchGuide.invalidate()
            lastPresentationTime = nil
            adaptiveRenderQuality.holdForNonSceneFrame(now: CACurrentMediaTime())
            guard encodeLoadingFrame(commandBuffer: commandBuffer, drawable: drawable),
                  encodeDrawableRenderContextPass(drawableRenderContext, commandBuffer: commandBuffer, drawable: drawable) else { return }
            drawable.encodePresent(commandBuffer: commandBuffer)
            commandBuffer.addFrameCompletionHandler(releasing: frameResources, slot: frameSlot)
            shouldReleaseFrameSlot = false
            commandBuffer.commit()
        }
        guard let prepared = prepareFrame(candidateFrame, drawable: drawable) else {
            presentLoadingFrame()
            return
        }
        // Loading clears are not scene FPS samples. Keep them out of the UI,
        // benchmark stream, and adaptive-quality feedback.
        // Calculate deltaTime (clamped only on the fast side for FPS tracking; pose smoothing removed)
        let rawDelta = lastPresentationTime.map { $0.duration(to: presentationTime).timeInterval } ?? (1.0 / 90.0)
        if lastPresentationTime != nil { displayFrameInterval.observe(delta: rawDelta) }
        let deltaTime = max(1.0 / 240.0, rawDelta)  // Allow slow frames to surface instead of capping at 30 FPS
        cachedDeltaTime = Float(deltaTime)  // Cache for use in updateGameState and other methods

        // FPS tracking using frame-rate independent exponential decay (Freya Holmér technique)
        // factor = 1 - e^(-speed * dt), speed=10 gives ~63% convergence in 100ms
        if deltaTime > 0 {
            let instantFPS = 1.0 / deltaTime
            let fpsSmoothFactor = 1.0 - exp(-10.0 * deltaTime)  // speed=10 for responsive but smooth FPS display
            let updatedFPS = smoothedFPS + (instantFPS - smoothedFPS) * fpsSmoothFactor
            smoothedFPS = updatedFPS

            // === UI UPDATE COORDINATION ===
            // Use UIUpdateCoordinator to prevent UI blocking during heavy fractal rendering.
            uiUpdateCoordinator?.scheduleUIUpdate(fps: updatedFPS, gpuMs: engineTrial.gpuMs > 0 ? engineTrial.gpuMs : nil, currentTime: time)

            // Periodic FPS console logging (every 2 seconds)
            if RENDERER_DEBUG && time - lastFPSConsoleLogTime > 2.0 {
                lastFPSConsoleLogTime = time
                print("[FPS] \(String(format: "%.1f", updatedFPS)) fps | frame time: \(String(format: "%.2f", deltaTime * 1000))ms")
            }

        }
        lastPresentationTime = presentationTime

        updateDynamicBufferState(slot: frameSlot)
        let evaluatedFrame = prepared.frame
        let settingsSnapshot = evaluatedFrame.settings
        frameBreakdown.sceneGeneration = evaluatedFrame.sceneGeneration
        frameBreakdown.tileSize = settingsSnapshot.tileSize
        frameBreakdown.fractalIterations = settingsSnapshot.fractalIterations
        frameBreakdown.maxRaySteps = settingsSnapshot.maxRaySteps
        frameBreakdown.snapshotAgeMs = max(0, CACurrentMediaTime() - evaluatedFrame.timestamp) * 1000
        frameBreakdown.settingsUpdateMs = (CACurrentMediaTime() - settingsUpdateStart) * 1000.0

        let updateGameStateStart = CACurrentMediaTime()
        let updateGameStateTraceState = RenderTrace.begin("Update Game State")
        sceneOmitsEdgeDetection = prepared.defersEdgeDetection
        self.updateGameState(drawable: drawable, settingsSnapshot: settingsSnapshot, evaluationTime: evaluatedFrame.timestamp)
        RenderTrace.end("Update Game State", updateGameStateTraceState)
        frameBreakdown.updateGameStateMs = (CACurrentMediaTime() - updateGameStateStart) * 1000.0

        let renderEncodeStart = CACurrentMediaTime()
        let renderEncodeTraceState = RenderTrace.begin("Render Encode")
        defer { RenderTrace.end("Render Encode", renderEncodeTraceState) }

        // With a filter the scene goes into the filter's source.
        let convolutionSource = prepared.convolution?.source

        // Foveated upscale (Upscaling setting below 100%): raymarch into a
        // low-resolution entry with no rate map, reconstruct, and land colour
        // and depth on the physical pixels the direct pass would have filled.
        // With the setting off this is one comparison and `upscaleFrame` is
        // nil. Whenever the upscale cannot be drawn in full, the direct pass
        // below draws the frame in this same command buffer instead.
        let upscaleFrame = prepareUpscaleFrame(drawable: drawable, slot: frameSlot, colorOverride: convolutionSource)
        // The Verified Engine trial draws the whole scene, into the same
        // low-resolution entry when there is one, so the scene passes below
        // are left out. The menu and the portal still follow.
        let drawnByEngine = encodeEngineTrial(settings: settingsSnapshot, sceneGeneration: evaluatedFrame.sceneGeneration, drawable: drawable, upscale: upscaleFrame,
                                              colorOverride: convolutionSource, commandBuffer: commandBuffer)
        let tracesEdges = drawnByEngine && engineTrial.driver.tracedEdges
        engineTrial.tracesEdges = tracesEdges
        // The landing draws the edge outline on the display's pixels unless
        // the physical-pixel pass has it. The scene then leaves it out, which
        // is settled here, before the uniforms are read for baking.
        let sceneEdgeEnabled = uniforms[0].uniforms.0.colorScheme.edgeDetectionEnabled
        let landingEdge = ViewportBlitParams.edge(
            settingsSnapshot.colorSchemeParams, enabled: upscaleFrame != nil && sceneEdgeEnabled != 0)
        let sceneColorSchemes = (uniforms[0].uniforms.0.colorScheme, uniforms[0].uniforms.1.colorScheme)
        if landingEdge.x > 0 {
            uniforms[0].uniforms.0.colorScheme = ViewportBlitParams.omittingEdge(sceneColorSchemes.0)
            uniforms[0].uniforms.1.colorScheme = ViewportBlitParams.omittingEdge(sceneColorSchemes.1)
        }

        let renderPass = MTLRenderPassDescriptor()
        configureDirectRenderTargets(renderPassDescriptor: renderPass, drawable: drawable,
                                     colorOverride: convolutionSource)

        // What the scene draw binds whichever target it renders into: the
        // direct pass below and the upscale's low-resolution pass share the
        // pipeline, uniforms, bench counters and proxy mesh.
        // Not asked for while the verified engine draws: choosing one also
        // builds a new shader whenever a value has settled.
        let selection = drawnByEngine ? nil
            : selectScenePipeline(settings: settingsSnapshot, sceneGeneration: evaluatedFrame.sceneGeneration,
                                  eyeCount: drawable.views.count)
        if drawnByEngine { appModel.shaderStatus = engineTrial.driver.shaderStatus }
        frameBreakdown.warpStackTrial = selection?.trial
        var scenePipeline = selection?.pipeline ?? prepared.pipeline
        // Fallback-pipeline frames are not steady-state cost for the governor.
        // Bounded, so a build that keeps failing does not blind it for good.
        frameBreakdown.fallbackPipeline = fallbackPipelineSince.map {
            CFAbsoluteTimeGetCurrent() - $0 < Self.fallbackPipelineGovernorHold
        } ?? false
        if BenchmarkManager.shared.isCapturing {
            frameBreakdown.fragmentSpecializationKey = selectedIdentity?.cacheKey
            frameBreakdown.pipelineVariant = drawnByEngine ? "verifiedEngine" : selection?.source?.rawValue ?? fallbackVariant ?? "generic"
        }
        // Benchmark iteration counter (BufferIndexBenchCounters). Always bound —
        // the fragmentShader pipeline declares the buffer; it's only zeroed (and
        // later read) while a sweep is collecting. The selected buffer is read in
        // the completion handler once the GPU has finished writing this slot.
        // Use the flag actually submitted in this frame, even if the sweep
        // toggles collection between uniform assembly and encoder creation.
        let benchCollecting = uniforms[0].uniforms.0.benchCollectSteps != 0
        frameBreakdown.iterationCollection = benchCollecting
        if BenchmarkManager.shared.isCapturing {
            frameBreakdown.gpuAllocatedBytes = UInt64(device.currentAllocatedSize)
        }
        let benchBuf: MTLBuffer? = benchCounterBuffers[uniformBufferIndex]
        if let benchBuf, benchCollecting { memset(benchBuf.contents(), 0, MemoryLayout<UInt32>.stride * 2) }
        // Retain the Metal buffer through GPU completion. Avoid carrying a raw
        // pointer across the @Sendable completion callback; deriving it only after
        // completion also makes the resource lifetime explicit to Swift's checker.
        let completedBenchBuffer: MTLBuffer? = benchCollecting ? benchBuf : nil
        let sceneUniformBuffer = dynamicUniformBuffer
        let sceneUniformOffset = uniformBufferOffset
        let meshBindings = cachedMeshBindings
        func bindSceneResources(_ encoder: MTLRenderCommandEncoder) {
            encoder.setRenderPipelineState(scenePipeline)
            encoder.setVertexBuffer(sceneUniformBuffer, offset: sceneUniformOffset, index: BufferIndex.uniforms.rawValue)
            // Also bind uniforms buffer for fragment shader since it now needs access to uniforms
            encoder.setFragmentBuffer(sceneUniformBuffer, offset: sceneUniformOffset, index: BufferIndex.uniforms.rawValue)
            if let benchBuf {
                encoder.setFragmentBuffer(benchBuf, offset: 0, index: BufferIndex.benchCounters.rawValue)
            }
            for binding in meshBindings {
                encoder.setVertexBuffer(binding.buffer, offset: binding.offset, index: binding.bufferIndex)
            }
        }

        let guideViewport = drawable.views[0].textureMap.viewport

        var drawnPath = FoveatedUpscale.Path.direct
        if drawnByEngine {
            if let upscaleFrame, foveatedUpscale.land(upscaleFrame, commandBuffer: commandBuffer,
                                                      clearColor: renderPass.colorAttachments[0].clearColor,
                                                      clearDepth: 0, tracedEdges: tracesEdges) == .landed {
                drawnPath = upscaleFrame.plan.path
            }
        } else if let upscaleFrame {
            let encoded = foveatedUpscale.encode(
                upscaleFrame, commandBuffer: commandBuffer,
                clearColor: renderPass.colorAttachments[0].clearColor, sceneDepthState: depthState,
                marchGuide: MarchGuide.compositorEnabled ? marchGuide : nil, eyeUniforms: uniforms[0],
                guideWidth: Int(guideViewport.width), guideHeight: Int(guideViewport.height),
                edge: landingEdge, bindScene: bindSceneResources)
            if encoded == .landed {
                drawnPath = upscaleFrame.plan.path
            } else if landingEdge.x > 0 {
                // No landing after all (an encoder was refused): the direct
                // pass draws the outline. The buffer is read when the frame
                // runs, and a pipeline with the flag baked off cannot.
                uniforms[0].uniforms.0.colorScheme = sceneColorSchemes.0
                uniforms[0].uniforms.1.colorScheme = sceneColorSchemes.1
                scenePipeline = prepared.pipeline
            }
        }

        if drawnByEngine {
            marchGuide.invalidate()
        } else if drawnPath == .direct {
            if let source = convolutionSource, renderPass.rasterizationRateMap != nil {
                let color = renderPass.colorAttachments[0].clearColor
                guard StereoConvolutionFilter.initializeSource(commandBuffer: commandBuffer, source: source, color: color) else {
                    presentLoadingFrame()
                    return
                }
                renderPass.colorAttachments[0].loadAction = .load
            }
            // March guide: clear this frame's cells before the pass, reduce them
            // after it. Every main-pass pipeline bakes the guide (mainPassConstants).
            let guideParams = MarchGuide.compositorEnabled
                ? marchGuide.beginStereoFrame(eyes: uniforms[0], eyeCount: drawable.views.count,
                                              viewportWidth: Int(guideViewport.width),
                                              viewportHeight: Int(guideViewport.height))
                : nil
            if guideParams != nil { marchGuide.encodeClear(commandBuffer: commandBuffer) }
            guard let renderEncoder = commandBuffer.makeRenderCommandEncoder(descriptor: renderPass) else {
                presentLoadingFrame()
                return
            }
            renderEncoder.label = "Primary Render Encoder"
            if let guideParams { marchGuide.bind(to: renderEncoder, params: guideParams) }

            renderEncoder.pushDebugGroup("Draw Box")

            renderEncoder.setCullMode(.front)

            renderEncoder.setFrontFacing(.counterClockwise)

            renderEncoder.setDepthStencilState(depthState)

            bindSceneResources(renderEncoder)
            // The stereo shaders declare the upscale's parameter and table
            // buffers unconditionally; a direct draw takes their usual route.
            FoveatedUpscale.bindDisabled(to: renderEncoder)

            let viewports = drawable.views.map { $0.textureMap.viewport }
            renderEncoder.setViewports(viewports)
            applyVertexAmplificationIfNeeded(to: renderEncoder, viewCount: viewports.count)

            for submesh in mesh.submeshes {
                renderEncoder.drawIndexedPrimitives(type: submesh.primitiveType,
                                                    indexCount: submesh.indexCount,
                                                    indexType: submesh.indexType,
                                                    indexBuffer: submesh.indexBuffer.buffer,
                                                    indexBufferOffset: submesh.indexBuffer.offset)
            }

            renderEncoder.popDebugGroup()

            renderEncoder.endEncoding()
            if guideParams != nil { marchGuide.encodeReduce(commandBuffer: commandBuffer) }
        }

        // Tell the governor and the diagnostics which path drew the frame.
        // The cost model is reset here, so nothing is decided from the old
        // path's costs, and again when this frame's GPU time arrives (see
        // recordFramePerf), which drops the old path's frames still in flight.
        let upscaleReport = foveatedUpscale.finishFrame(drawn: drawnPath)
        let upscalePath = tracesEdges && upscaleReport.path != .direct ? "Traced Edges" : upscaleReport.path.rawValue
        frameBreakdown.upscalePath = upscalePath
        frameBreakdown.upscaleInputWidth = upscaleReport.inputSize?.width
        frameBreakdown.upscaleInputHeight = upscaleReport.inputSize?.height
        frameBreakdown.upscaleTransient = upscaleReport.transient
        frameBreakdown.upscaleCostModelReset = upscaleReport.resetCostModel
        if upscaleReport.resetCostModel { adaptiveRenderQuality.resetCostModel() }
        if engineTrial.isDrawing != drawnByEngine {
            engineTrial.isDrawing = drawnByEngine
            engineTrial.gpuMs = 0
            Task { @MainActor [weak appModel] in
                appModel?.renderMetrics.renderPath = drawnByEngine ? "Verified Engine" : "fragment"
            }
            frameBreakdown.upscaleCostModelReset = true
            adaptiveRenderQuality.resetCostModel()
        }
        publishUpscalerPath(upscalePath)

        if !prepared.stack.isEmpty {
            if !encodeFilterStack(commandBuffer: commandBuffer, drawable: drawable,
                                  passes: prepared.stack, temporaries: prepared.stackTextures) {
                presentLoadingFrame()
                return
            }
        } else if let convolution = prepared.convolution,
           !encodeConvolutionToDrawable(commandBuffer: commandBuffer, drawable: drawable,
                                        convolution: convolution) {
            presentLoadingFrame()
            return
        }

        encodeSpatialRadialMenuPass(
            commandBuffer: commandBuffer,
            drawable: drawable,
            preserveSceneDepth: true
        )
        encodeEngineBanner(commandBuffer: commandBuffer, drawable: drawable)
        
        frameBreakdown.renderPathEncodeMs = (CACurrentMediaTime() - renderEncodeStart) * 1000.0

        let cpuEncodeMs = (CACurrentMediaTime() - cpuEncodeStart) * 1000.0
        let frameTimeSeconds = Double(cachedDeltaTime)
        let logTime = time
        let viewCount = drawable.views.count
        let drawableWidth = drawable.colorTextures[0].width
        let drawableHeight = drawable.colorTextures[0].height
        let frameBreakdownSnapshot = frameBreakdown
        commandBuffer.addFrameCompletionHandler(releasing: frameResources, slot: frameSlot) { [weak self, completedBenchBuffer] cb in
            guard cb.status == .completed else { return }
            let gpuMs: Double?
            if cb.gpuEndTime > cb.gpuStartTime {
                gpuMs = (cb.gpuEndTime - cb.gpuStartTime) * 1000.0
            } else {
                gpuMs = nil
            }
            // Average march iterations to converge over this frame's hit rays.
            var iterationsAvg: Double? = nil
            if let completedBenchBuffer {
                let p = completedBenchBuffer.contents().bindMemory(to: UInt32.self, capacity: 2)
                let hitCount = p[1]
                if hitCount > 0 { iterationsAvg = Double(p[0]) / Double(hitCount) }
            }
            guard let self else { return }
            Task {
                await self.recordFramePerf(
                    nowTime: logTime,
                    frameTimeSeconds: frameTimeSeconds,
                    cpuEncodeMs: cpuEncodeMs,
                    gpuMs: gpuMs,
                    iterationsAvg: iterationsAvg,
                    frameBreakdown: frameBreakdownSnapshot,
                    viewCount: viewCount,
                    drawableWidth: drawableWidth,
                    drawableHeight: drawableHeight
                )
            }
        }

        guard encodeDrawableRenderContextPass(drawableRenderContext, commandBuffer: commandBuffer, drawable: drawable) else {
            // The command buffer is dropped, so the guide pass never runs.
            marchGuide.invalidate()
            return
        }

        drawable.encodePresent(commandBuffer: commandBuffer)

        shouldReleaseFrameSlot = false
        commandBuffer.commit()
        if skipsPipelineWait, !drawnByEngine { generationEngineDeclined = evaluatedFrame.sceneGeneration }
        else { scenePreparation.didSubmit(evaluatedFrame) }
        startPostFirstFrameSetupIfNeeded()
    }

    // MARK: - Scene pipeline preparation

    private struct PreparedConvolution {
        let effect: StereoConvolutionFilter.PreparedEffect
        let pipeline: MTLRenderPipelineState
        let readsParameters: Bool
        let source: MTLTexture
    }

    private struct PreparedFrame {
        let frame: EvaluatedSceneFrame
        let pipeline: MTLRenderPipelineState
        /// The physical-pixel pass: a convolution, the scene's edge outline,
        /// or both.
        let convolution: PreparedConvolution?
        /// The outline is drawn by `convolution`, not by the scene.
        let defersEdgeDetection: Bool
        /// Two or more Post Processing layers, one physical-pixel pass each.
        /// `convolution` is then the first of them.
        var stack: [PreparedConvolution] = []
        var stackTextures: [MTLTexture] = []
    }

    /// A newly loaded scene waits for its exact pipeline and active effects.
    /// While that work runs, reuse the last complete frame of the same scene.
    private func prepareFrame(_ latest: EvaluatedSceneFrame, drawable: LayerRenderer.Drawable) -> PreparedFrame? {
        // Nothing to wait for once the Verified Engine is ready: it has no use for this renderer's pipeline.
        skipsPipelineWait = scenePreparation.needsStartupPipeline(for: latest)
            && generationEngineDeclined != latest.sceneGeneration && isEngineReady(for: latest.settings)
        let frame = skipsPipelineWait ? latest : scenePreparation.frameToPrepare(latest)
        if let prepared = prepareFrameResources(frame, drawable: drawable) { return prepared }
        guard let previous = scenePreparation.frameIfReady(frame, ready: false) else { return nil }
        return prepareFrameResources(previous, drawable: drawable)
    }

    private func prepareFrameResources(_ frame: EvaluatedSceneFrame, drawable: LayerRenderer.Drawable) -> PreparedFrame? {
        guard skipsPipelineWait || !scenePreparation.needsStartupPipeline(for: frame)
                || prepareStartupFragmentPipeline(for: frame) else { return nil }
        guard let pipeline = selectFragmentPipeline(for: frame) else { return nil }
        if frame.settings.usesFilterStack {
            return prepareFilterStack(frame, pipeline: pipeline, drawable: drawable)
        }
        let convolution: PreparedConvolution?
        let convolutionEffect = frame.settings.convolutionEffect
        let upscale = upscaleScaleForFrame()
        // With Upscaling below 100% the edge outline moves out of the scene,
        // so it is measured in display pixels instead of being enlarged with
        // the rendered image. The upscale's landing draws it for free (see
        // the frame's `landingEdge`); this pass takes it only when it runs a
        // kernel the outline has to follow. At 100% the scene draws it, but
        // for the Verified Engine, which has no outline of its own.
        let scheme = frame.settings.colorSchemeParams
        let usesTaps = convolutionEffect.isActive && convolutionEffect.usesTapList
        let edgeInPass = scheme.edgeDetectionEnabled != 0 && !usesTaps
            && (FoveatedUpscale.engages(upscale) && convolutionEffect.isActive || EngineTrial.mayDraw(frame.settings))
        let edge = ViewportBlitParams.edge(scheme, enabled: edgeInPass)
        var defersEdgeDetection = false
        if convolutionEffect.isActive, convolutionEffect.usesTapList {
            let format = drawable.colorTextures[0].pixelFormat
            // Difference of Gaussians sizes its blur to the upscale: the
            // pass reads the landed image, 1 / scale display pixels per
            // raymarched one.
            let upscaleFactor: Float = FoveatedUpscale.engages(upscale) ? 1 / upscale : 1
            guard let effect = convolutionFilter.prepareTaps(convolutionEffect, device: device, format: format,
                                                             archive: pipelineArchiveTask(),
                                                             upscaleFactor: upscaleFactor),
                  let taps = effect.taps,
                  let source = prepareConvolutionSource(for: drawable) else { return nil }
            convolution = PreparedConvolution(effect: effect, pipeline: taps.pipeline,
                                              readsParameters: false, source: source)
        } else if let effect = convolutionFilter.prepare(convolutionEffect, edge: edge) {
            let format = drawable.colorTextures[0].pixelFormat
            let convolves = effect.params.convolution.x > 0
            let effectPipeline = convolutionFilter.selection(for: effect, format: format,
                bakingEnabled: frame.settings.bakeStableShaderParameters)
            if effectPipeline == nil { preparePostProcessing(format: format) }
            if let effectPipeline, let source = prepareConvolutionSource(for: drawable) {
                convolution = PreparedConvolution(effect: effect, pipeline: effectPipeline.pipeline,
                                                  readsParameters: effectPipeline.readsParameters, source: source)
                defersEdgeDetection = edge.x > 0
            } else if convolves {
                return nil
            } else {
                convolution = nil
            }
        } else {
            retireConvolutionSource()
            convolution = nil
        }
        return PreparedFrame(frame: frame, pipeline: pipeline, convolution: convolution,
                             defersEdgeDetection: defersEdgeDetection)
    }

    nonisolated static let pipelineArchivePurpose = "render"

    func pipelineArchiveTask() -> Task<PipelineBinaryArchive?, Never> {
        if let renderArchiveTask { return renderArchiveTask }
        let device = device
        let task = Task.detached(priority: .utility) {
            guard !Task.isCancelled else { return nil as PipelineBinaryArchive? }
            // Shared with the launch prewarm (CompositorPipelinePrewarm) and
            // any earlier renderer, so their captures land in one archive.
            guard let archive = PipelineBinaryArchive.shared(device: device, purpose: Self.pipelineArchivePurpose) else {
                return nil
            }
            // The prewarm opens the archive on the system-default device. If
            // the compositor ever hands us a different MTLDevice object, those
            // binaries are unusable here: take over the shared slot with an
            // instance on our device (the prewarm stopped when this renderer
            // was created, so the file keeps a single writer).
            guard archive.device === device else {
                print("⚠️ [PipelineArchive] LayerRenderer.device is not the system-default device object; reopening the shared archive on the layer's device.")
                return PipelineBinaryArchive.replaceShared(device: device, purpose: Self.pipelineArchivePurpose)
            }
            return archive
        }
        renderArchiveTask = task
        return task
    }

    func prepareGenericFragmentPipeline() -> MTLRenderPipelineState? {
        if let pipelineState { return pipelineState }
        guard !hasStopped, genericFragmentTask == nil, CACurrentMediaTime() >= genericFragmentRetryAfter else { return nil }
        let device = device
        nonisolated(unsafe) let layer = layerRenderer
        nonisolated(unsafe) let vertexDescriptor = mtlVertexDescriptor
        let samples = rasterSampleCount
        let archive = pipelineArchiveTask()
        genericFragmentTask = Task.detached(priority: .utility) { [weak self] in
            let archive = await archive.value
            guard !Task.isCancelled else { return }
            let pipeline = try? Renderer.buildSpecializedPipeline(
                device: device, layerRenderer: layer, rasterSampleCount: samples,
                mtlVertexDescriptor: vertexDescriptor, identity: nil, archive: archive
            )
            await self?.installGenericFragmentPipeline(pipeline)
        }
        return nil
    }

    private func installGenericFragmentPipeline(_ pipeline: MTLRenderPipelineState?) {
        genericFragmentTask = nil
        guard !hasStopped else { return }
        pipelineState = pipeline
        if pipeline == nil {
            genericFragmentRetryAfter = CACurrentMediaTime() + 4
        } else {
            scheduleArchiveSerialize()
        }
    }

    private func preparePostProcessing(format: MTLPixelFormat) {
        if postProcessPreparationTask == nil, CACurrentMediaTime() >= postProcessRetryAfter {
            let device = device
            let archive = pipelineArchiveTask()
            postProcessPreparationTask = Task.detached(priority: .utility) { [weak self] in
                do {
                    let convolution = try StereoConvolutionFilter.buildPipeline(device: device, format: format, archive: await archive.value)
                    guard !Task.isCancelled else { return }
                    await self?.installPostProcessing(convolution: convolution, format: format)
                } catch {
                    await self?.postProcessingPreparationFailed(error.localizedDescription)
                }
            }
        }
    }

    private func installPostProcessing(convolution: MTLRenderPipelineState, format: MTLPixelFormat) {
        guard !hasStopped else { return }
        convolutionFilter.installPipeline(convolution, for: format)
        postProcessPreparationTask = nil
        postProcessRetryAfter = 0
        scheduleArchiveSerialize()
    }

    // MARK: - Foveated upscale landing pipeline

    /// Builds the pass that lands an upscale frame in the drawable, off the
    /// render actor and through the render archive, like the convolution
    /// pipeline. Frames are drawn direct until it is installed.
    func prepareUpscaleLandingIfNeeded(colorFormat: MTLPixelFormat, depthFormat: MTLPixelFormat) {
        guard !hasStopped, !foveatedUpscale.hasLanding(colorFormat: colorFormat, depthFormat: depthFormat),
              upscaleLandingTask == nil, CACurrentMediaTime() >= upscaleLandingRetryAfter else { return }
        let device = device
        let archive = pipelineArchiveTask()
        upscaleLandingTask = Task.detached(priority: .utility) { [weak self] in
            do {
                let pipeline = try FoveatedUpscaleLanding.buildPipeline(
                    device: device, colorFormat: colorFormat, depthFormat: depthFormat, archive: await archive.value)
                guard !Task.isCancelled else { return }
                await self?.installUpscaleLanding(pipeline, colorFormat: colorFormat, depthFormat: depthFormat)
            } catch {
                await self?.upscaleLandingFailed(error.localizedDescription)
            }
        }
    }

    private func installUpscaleLanding(_ pipeline: MTLRenderPipelineState, colorFormat: MTLPixelFormat,
                                       depthFormat: MTLPixelFormat) {
        upscaleLandingTask = nil
        guard !hasStopped else { return }
        guard let depthState = FoveatedUpscaleLanding.makeDepthState(device: device) else {
            upscaleLandingFailed("no depth state")
            return
        }
        foveatedUpscale.installLanding(.init(pipeline: pipeline, depthState: depthState,
                                             colorFormat: colorFormat, depthFormat: depthFormat))
        upscaleLandingRetryAfter = 0
        scheduleArchiveSerialize()
    }

    private func upscaleLandingFailed(_ detail: String) {
        upscaleLandingTask = nil
        guard !hasStopped else { return }
        // Nothing can land until a later attempt succeeds: free the entries.
        foveatedUpscale.landingFailed()
        upscaleLandingRetryAfter = CACurrentMediaTime() + 4
        print("⚠️ Foveated upscale landing pipeline failed; frames stay direct: \(detail)")
    }

    private func postProcessingPreparationFailed(_ detail: String) {
        guard !hasStopped else { return }
        postProcessPreparationTask = nil
        postProcessRetryAfter = CACurrentMediaTime() + 4
        print("⚠️ Effect preparation failed; retaining loading/previous complete frame: \(detail)")
    }
    
    // MARK: - Convolution output

    private func retireConvolutionSource() {
        if let source = postProcessFragmentSourceTexture {
            retiringConvolutionSource = source
            postProcessFragmentSourceTexture = nil
        }
    }

    /// Reuse one private color target in queue order. Size it for the largest
    /// physical eye region in the current rate map, with no change to sampling.
    /// The queue retains replaced textures until their last GPU use finishes.
    private func prepareConvolutionSource(for drawable: LayerRenderer.Drawable) -> MTLTexture? {
        let color = drawable.colorTextures[0]
        let viewCount = drawable.views.count
        let rateMaps = drawable.rasterizationRateMaps
        let extents = drawable.views.indices.compactMap { eye -> MTLSize? in
            guard !rateMaps.isEmpty else { return nil }
            let perEye = rateMaps.count == viewCount
            let map = perEye ? rateMaps[eye] : rateMaps[0]
            let layer = perEye ? 0 : eye
            return layer < map.layerCount ? map.physicalSize(layer: layer) : nil
        }
        let layered = layerRenderer.configuration.layout == .layered
        // Grow in small increments to avoid reallocating on every foveation
        // change. A dedicated drawable retains the existing full-size target.
        func extent(_ minimum: Int, limit: Int) -> Int { min(limit, (minimum + 63) / 64 * 64) }
        let width = layered && extents.count == viewCount
            ? extent(extents.map(\.width).max() ?? color.width, limit: color.width) : color.width
        let height = layered && extents.count == viewCount
            ? extent(extents.map(\.height).max() ?? color.height, limit: color.height) : color.height
        guard width > 0, height > 0, viewCount > 0 else { return nil }
        if let existing = postProcessFragmentSourceTexture,
           existing.width >= width, existing.height >= height,
           existing.width <= color.width, existing.height <= color.height,
           existing.arrayLength == viewCount, existing.pixelFormat == color.pixelFormat {
            return existing
        }
        retireConvolutionSource()
        guard retiringConvolutionSource == nil, convolutionAllocationTask == nil,
              CACurrentMediaTime() >= convolutionAllocationRetryAfter else { return nil }
        let device = device
        let format = color.pixelFormat
        convolutionAllocationTask = Task.detached(priority: .utility) { [weak self] in
            guard !Task.isCancelled else { return }
            let descriptor = MTLTextureDescriptor()
            descriptor.textureType = .type2DArray
            descriptor.pixelFormat = format
            descriptor.width = width
            descriptor.height = height
            descriptor.arrayLength = viewCount
            descriptor.storageMode = .private
            descriptor.usage = [.shaderRead, .renderTarget]
            let before = device.currentAllocatedSize
            let texture = device.makeTexture(descriptor: descriptor)
            texture?.label = "Post Processing Fragment Source"
            await self?.completeConvolutionAllocation(texture, allocatedBefore: before)
        }
        return nil
    }

    private func completeConvolutionAllocation(_ texture: MTLTexture?, allocatedBefore: Int) {
        convolutionAllocationTask = nil
        guard !hasStopped else { return }
        if let texture {
            postProcessFragmentSourceTexture = texture
            RenderTrace.event("Convolution Allocation", "before=\(allocatedBefore) texture=\(texture.allocatedSize) after=\(device.currentAllocatedSize)")
        } else {
            convolutionAllocationRetryAfter = CACurrentMediaTime() + 1
            print("⚠️ Vision Pro convolution texture unavailable (Metal bytes before allocation: \(allocatedBefore)); retaining loading frame")
        }
    }

    /// Applies convolution in physical pixel space, without changing scene depth.
    /// The caller presents only after every eye has been encoded.
    /// Two or more Post Processing layers: each pass reads the last one's
    /// result. The first reads the scene; the last lands in the drawable.
    private func prepareFilterStack(_ frame: EvaluatedSceneFrame, pipeline: MTLRenderPipelineState,
                                    drawable: LayerRenderer.Drawable) -> PreparedFrame? {
        let format = drawable.colorTextures[0].pixelFormat
        guard let generic = convolutionFilter.preparedPipeline(for: format) else {
            preparePostProcessing(format: format)
            return nil
        }
        guard let source = prepareConvolutionSource(for: drawable),
              let temporaries = filterStackTextures(matching: source) else { return nil }
        let upscale = upscaleScaleForFrame()
        let upscaleFactor: Float = FoveatedUpscale.engages(upscale) ? 1 / upscale : 1
        let layers = frame.settings.filterLayers
        while stackTapFilters.count < layers.count { stackTapFilters.append(ConvolutionTapFilter(.stereo)) }
        let time = Float(CACurrentMediaTime().truncatingRemainder(dividingBy: 3600))
        let passes = layers.enumerated().map { index, layer -> PreparedConvolution in
            if let custom = layer.custom,
               let filter = customFilters.pipeline(for: custom.effect, device: device, format: format) {
                return PreparedConvolution(
                    effect: .init(params: ViewportBlitParams(), custom: .init(custom, time: time)),
                    pipeline: filter, readsParameters: false, source: source)
            }
            if let effect = layer.convolution, effect.usesTapList,
               let taps = stackTapFilters[index].prepare(effect, device: device, format: format,
                                                         archive: pipelineArchiveTask(),
                                                         upscaleFactor: upscaleFactor) {
                return PreparedConvolution(effect: .init(params: ViewportBlitParams(), taps: taps),
                                           pipeline: taps.pipeline, readsParameters: false, source: source)
            }
            // A tap layer whose pipeline is still compiling passes the image
            // through unchanged (empty parameters) until it is ready.
            let params = layer.convolution?.usesTapList == true ? ViewportBlitParams() : .layer(layer)
            return PreparedConvolution(effect: .init(params: params), pipeline: generic,
                                       readsParameters: true, source: source)
        }
        return PreparedFrame(frame: frame, pipeline: pipeline, convolution: passes.first,
                             defersEdgeDetection: true, stack: passes, stackTextures: temporaries)
    }

    /// Two targets shaped like the convolution source. Allocated once per
    /// size; a stack of two layers only ever uses the first.
    private func filterStackTextures(matching source: MTLTexture) -> [MTLTexture]? {
        if stackTextures.count == 2, stackTextures.allSatisfy({
            $0.width == source.width && $0.height == source.height
                && $0.arrayLength == source.arrayLength && $0.pixelFormat == source.pixelFormat
        }) {
            return stackTextures
        }
        let descriptor = MTLTextureDescriptor()
        descriptor.textureType = source.textureType
        descriptor.pixelFormat = source.pixelFormat
        descriptor.width = source.width
        descriptor.height = source.height
        descriptor.arrayLength = source.arrayLength
        descriptor.storageMode = .private
        descriptor.usage = [.shaderRead, .renderTarget]
        let textures = (0..<2).compactMap { index -> MTLTexture? in
            let texture = device.makeTexture(descriptor: descriptor)
            texture?.label = "Post Processing Layer \(index)"
            return texture
        }
        guard textures.count == 2 else { return nil }
        stackTextures = textures
        return textures
    }

    private func encodeFilterStack(commandBuffer: MTLCommandBuffer, drawable: LayerRenderer.Drawable,
                                   passes: [PreparedConvolution], temporaries: [MTLTexture]) -> Bool {
        guard var input = passes.first?.source else { return false }
        for (index, pass) in passes.enumerated() {
            let target = index == passes.count - 1 ? nil : temporaries[index % 2]
            let layer = PreparedConvolution(effect: pass.effect, pipeline: pass.pipeline,
                                            readsParameters: pass.readsParameters, source: input)
            guard encodeConvolutionToDrawable(commandBuffer: commandBuffer, drawable: drawable,
                                              convolution: layer, intermediate: target) else { return false }
            if let target { input = target }
        }
        return true
    }

    /// `intermediate`: draw into this array texture (one slice per eye)
    /// instead of the drawable, for a layer the next one reads.
    private func encodeConvolutionToDrawable(
        commandBuffer: MTLCommandBuffer,
        drawable: LayerRenderer.Drawable,
        convolution: PreparedConvolution,
        intermediate: MTLTexture? = nil
    ) -> Bool {
        let source = convolution.source
        let clearAlpha: Double = passthroughBackgroundActive ? 0 : 1
        let rateMaps = drawable.rasterizationRateMaps
        let perEye = rateMaps.count == drawable.views.count
        for (eye, view) in drawable.views.enumerated() {
            let mapping = view.textureMap
            let destination = intermediate ?? drawable.colorTextures[mapping.textureIndex]
            var originX = max(0, Int(mapping.viewport.originX))
            var originY = max(0, Int(mapping.viewport.originY))
            var width = min(source.width, destination.width) - originX
            var height = min(source.height, destination.height) - originY
            if !rateMaps.isEmpty {
                let map = perEye ? rateMaps[eye] : rateMaps[0]
                let physical = map.physicalSize(layer: perEye ? 0 : eye)
                originX = 0
                originY = 0
                width = min(source.width, destination.width, physical.width)
                height = min(source.height, destination.height, physical.height)
            } else {
                width = min(width, Int(mapping.viewport.width))
                height = min(height, Int(mapping.viewport.height))
            }
            guard StereoConvolutionFilter.encode(
                commandBuffer: commandBuffer,
                source: source,
                sourceSlice: eye,
                destination: destination,
                destinationSlice: intermediate == nil ? mapping.sliceIndex : eye,
                region: MTLRegionMake2D(originX, originY, width, height),
                effect: convolution.effect,
                pipeline: convolution.pipeline, readsParameters: convolution.readsParameters,
                clearAlpha: clearAlpha
            ) else { return false }
        }
        return true
    }
}
