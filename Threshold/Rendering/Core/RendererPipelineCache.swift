import Synchronization
@preconcurrency import CompositorServices
import Foundation
import Metal

private let maxPendingRenderPipelineBuilds = 3
private let initialPipelineBuildRetryDelay: TimeInterval = 0.25
private let maxPipelineBuildRetryDelay: TimeInterval = 4.0

struct PipelineBuildRetryState {
    let failures: Int
    let retryAfter: TimeInterval
}

extension Renderer {
    private func recordPipelineTelemetry(renderHit: Bool? = nil,
                                         renderMissKey: String? = nil,
                                         renderSource: String? = nil) {
        guard RENDERER_DEBUG else { return }
        if let renderHit {
            if renderHit { renderPipelineCacheHits += 1 } else { renderPipelineCacheMisses += 1 }
        }
        if let renderMissKey { renderPipelineMissKeyCounts[renderMissKey, default: 0] += 1 }
        if let renderSource { renderPipelineSelectionCounts[renderSource, default: 0] += 1 }
        let now = CFAbsoluteTimeGetCurrent()
        if now - lastPipelineTelemetryLogTime >= 5 {
            lastPipelineTelemetryLogTime = now
            print("📊 [PipelineTelemetry] hits=\(renderPipelineCacheHits) misses=\(renderPipelineCacheMisses) sources=\(renderPipelineSelectionCounts)")
        }
        if now - lastPipelineMissHistogramLogTime >= 10 {
            lastPipelineMissHistogramLogTime = now
            let top = renderPipelineMissKeyCounts.sorted { $0.value > $1.value }.prefix(5)
            print("🧪 [PipelineMissTop] \(top)")
        }
    }

    // MARK: - Unified Pipeline Management

    /// Gets or asynchronously builds a specialized pipeline for a given preset.
    /// Metal compilation runs in the existing detached single-flight builder so
    /// awaiting this method never monopolizes the Renderer actor.
    func getPipeline(forPreset preset: FractalPreset) async -> MTLRenderPipelineState? {
        let prefix = customCacheKeyPrefix()
        let cacheKey = prefix + preset.pipelineCacheKey
        let library = renderingLibrary()

        if preset.fractalType == .custom {
            customSceneDiagnostic("🔬 [CSDiag] getPipeline(forPreset) FT=custom name='\(preset.name)' libraryPresent=\(library != nil) hash=\(frameShaderBinding?.hash ?? "nil") key=\(cacheKey) cacheHit=\(pipelineCache[cacheKey] != nil)")
        }

        if preset.fractalType == .custom, library == nil {
            customSceneDiagnostic("🔬 [CSDiag] ⚠️ getPipeline(forPreset) returning DEFAULT pipelineState — custom library missing — key=\(cacheKey)")
            return pipelineState
        }

        // Check unified cache first
        if let cached = pipelineCache[cacheKey] {
            return cached
        }

        let identity = FragmentPipelineIdentity(preset: preset)
        if RENDERER_DEBUG { print("🔧 [ShaderCompilation] Queueing NEW pipeline for: \(preset.name) [\(cacheKey)]") }

        await waitForBackgroundRenderPipelineBuild(
            ScenePipelineVariant(kind: .plain, key: cacheKey), identity: identity)

        if let pipeline = pipelineCache[cacheKey] {
            if RENDERER_DEBUG { print("✅ [ShaderCompilation] SUCCESS: Built pipeline [\(cacheKey)]") }
            return pipeline
        }

        if RENDERER_DEBUG { print("❌ [ShaderCompilation] FAILED to build preset pipeline [\(cacheKey)]") }
        return pipelineState
    }

    /// Gets or asynchronously builds a specialized pipeline for a specific
    /// iteration count. Call this when sliders change to pre-compile the needed
    /// pipeline without blocking compositor frame submission.
    func getPipeline(forIterations iterations: Int) async -> MTLRenderPipelineState? {
        let settings = appModel.renderSettings.snapshot()
        bindFrameShader(settings.shaderBinding)
        guard settings.fractalType != .custom || renderingLibrary() != nil else { return pipelineState }
        let identity = FragmentPipelineIdentity(settings: settings,
            iterations: iterations, neon: settings.colorSchemeParams.neonIntensity > 0)
        // A selector of its own: this only names the scene's first compile, and
        // must not count as a frame of the one being drawn.
        var selector = ScenePipelineSelector()
        let structural = selector.structural(key: identity.cacheKey, settings: settings, platform: switchInputs,
                                             at: CACurrentMediaTime(), lookup: builtPipeline)
        if let ready = structural.pipeline { return ready }
        await waitForBackgroundRenderPipelineBuild(structural.firstCompile, identity: identity)
        return builtPipeline(structural.firstCompile) ?? pipelineState
    }

    /// Startup must not dispatch a heavy restored scene through the generic
    /// shader while its optimized variant is compiling. Use the same identity
    /// as the eventual fragment draw; retries and concurrency remain bounded by
    /// the normal background build registry. This never compiles on this actor.
    func prepareStartupFragmentPipeline(for frame: EvaluatedSceneFrame) -> Bool {
        let settings = frame.settings
        bindFrameShader(settings.shaderBinding)
        if settings.lacksShader {
            scheduleCustomLibrarySelfHeal()
            appModel.shaderStatus = ShaderStatus(level: .compiling, isBuilding: true)
            return false
        }
        let (identity, structural) = structuralPipelines(for: frame)
        if structural.pipeline == nil {
            let building = build(structural.builds, identity: identity, urgent: true)
            appModel.shaderStatus = ShaderStatus(level: .compiling, isBuilding: building != nil)
        }
        return structural.pipeline != nil
    }

    /// The pipeline `frame` can be drawn with before its uniforms are written:
    /// its first compile, or a fallback while that builds. `selectScenePipeline`
    /// settles on the pipeline actually drawn. Nil: nothing can draw it yet.
    func selectFragmentPipeline(for frame: EvaluatedSceneFrame) -> MTLRenderPipelineState? {
        bindFrameShader(frame.settings.shaderBinding)
        if frame.settings.lacksShader {
            // The Verified Engine draws the scene without this pipeline. Nothing else can, until the shader is there.
            if engineTrial.driver.takes(frame.settings) { resetPipelineFastPaths(); return prepareGenericFragmentPipeline() }
            scheduleCustomLibrarySelfHeal()
            appModel.shaderStatus = ShaderStatus(level: .compiling, isBuilding: true)
            return nil
        }
        let (identity, structural) = structuralPipelines(for: frame)
        selectedIdentity = identity
        selectedStructural = structural
        if let pipeline = structural.pipeline {
            recordPipelineTelemetry(renderHit: true, renderSource: "exact")
            fallbackPipelineSince = nil
            fallbackVariant = nil
            appModel.isUsingSpecializedPipeline = true
            return pipeline
        }
        // Metal compilation never runs on this actor: it would stall the
        // render loop for 50 to 500 ms the first time a configuration is seen.
        recordPipelineTelemetry(renderHit: false, renderMissKey: identity.cacheKey)
        build(structural.builds, identity: identity, urgent: true)
        if fallbackPipelineSince == nil { fallbackPipelineSince = CFAbsoluteTimeGetCurrent() }
        let (pipeline, variant) = fallbackPipeline(for: identity)
        recordPipelineTelemetry(renderSource: variant)
        fallbackVariant = variant
        appModel.isUsingSpecializedPipeline = variant.hasPrefix("preset") || variant == "warp-mask-superset"
        return pipeline
    }

    /// What can draw `identity`'s scene while none of its own pipelines is ready.
    private func fallbackPipeline(for identity: FragmentPipelineIdentity) -> (MTLRenderPipelineState?, String) {
        if let generic = frameShaderBinding?.pipeline { return (generic, "custom-generic") }
        if identity.fractalType == FractalModelType.custom.rawValue { scheduleCustomLibrarySelfHeal() }
        // A prewarmed variant has identical baked geometry/neon settings, with
        // new feature gates left runtime-controlled. Shared quality pipelines
        // also bake lighting/secondary counts and are not generally equivalent
        // to this exact request; use the fully generic shader otherwise.
        //
        // Before either: a variant that differs only by a superset warp-type
        // mask is the same shader with extra (unused) warp kernels compiled
        // in, so enabling/disabling a warp kind does not drop to generic.
        let key = identity.cacheKey, prewarmed = identity.prewarmed.cacheKey
        if let superset = WarpMaskPipelineFallback.supersetKey(of: key, in: pipelineCache.keys),
           let pipeline = pipelineCache[superset] { return (pipeline, "warp-mask-superset") }
        if let pipeline = pipelineCache[prewarmed] { return (pipeline, "preset-runtime-features") }
        if let superset = WarpMaskPipelineFallback.supersetKey(of: prewarmed, in: pipelineCache.keys),
           let pipeline = pipelineCache[superset] { return (pipeline, "preset-warp-mask-superset") }
        return (prepareGenericFragmentPipeline(), "generic")
    }

    private func fragmentIdentity(for settings: RenderSettingsSnapshot) -> FragmentPipelineIdentity {
        FragmentPipelineIdentity.mainPass(for: settings)
    }

    private var switchInputs: FirstCompileSwitches.PlatformInputs {
        .init(benchCollectSteps: BenchmarkManager.shared.collectIterations ? 1 : 0,
              passthroughBackground: passthroughBackgroundActive)
    }

    private func structuralPipelines(for frame: EvaluatedSceneFrame)
        -> (FragmentPipelineIdentity, ScenePipelineSelector.Structural<MTLRenderPipelineState>) {
        let identity = fragmentIdentity(for: frame.settings)
        // Equality covers exactly the inputs that construct constants and keys.
        let key = identity == selectedIdentity ? selectedStructural?.key : nil
        return (identity, pipelineSelector.structural(
            key: key ?? identity.cacheKey, settings: frame.settings, platform: switchInputs,
            sceneGeneration: frame.sceneGeneration, at: CACurrentMediaTime(), lookup: builtPipeline))
    }

    private func builtPipeline(_ variant: ScenePipelineVariant) -> MTLRenderPipelineState? {
        variant.kind == .parameters ? literalPipelineCache[variant.key] : pipelineCache[variant.key]
    }

    /// Builds the first variant that is missing and not waiting to retry.
    /// `urgent`: the scene has nothing of its own to draw, so do not queue
    /// behind another build. Returns what is being built, or waits its turn.
    @discardableResult
    private func build(_ variants: [ScenePipelineVariant], identity: FragmentPipelineIdentity, urgent: Bool) -> ScenePipelineVariant.Kind? {
        for variant in variants where builtPipeline(variant) == nil {
            if pendingPipelineBuildKeys.contains(variant.key) { return variant.kind }
            if shouldDelayRenderPipelineBuild(forKey: variant.key) { continue }
            guard urgent || pendingPipelineBuildKeys.count == 0 else { return variant.kind }
            enqueueBackgroundPipelineBuild(variant, identity: identity)
            return variant.kind
        }
        return nil
    }

    /// The pipeline of the frame `selectFragmentPipeline` prepared, once its
    /// uniforms are in the acquired ring slot. Both eyes must agree on every
    /// baked value in a vertex-amplified draw.
    func selectScenePipeline(settings: RenderSettingsSnapshot, sceneGeneration: UInt64? = nil,
                             eyeCount: Int) -> ScenePipelineSelector.Selection<MTLRenderPipelineState>? {
        guard let structural = selectedStructural, let identity = selectedIdentity else { return nil }
        var selection = pipelineSelector.select(
            structural, first: uniforms.pointee.uniforms.0,
            second: eyeCount > 1 ? uniforms.pointee.uniforms.1 : nil,
            settings: settings, sceneGeneration: sceneGeneration,
            bakeRequest: appModel.shaderBakeRequests.load(ordering: .relaxed),
            at: CACurrentMediaTime(), lookup: builtPipeline)
        let building = build(selection.builds, identity: identity, urgent: structural.pipeline == nil)
        appModel.shaderStatus = selection.status(building: building)
        // Prepared with switches that no longer hold, and nothing else of the
        // scene's own is built: draw the fallback, not the stale switches.
        if selection.pipeline == nil, structural.pipeline != nil {
            selection.pipeline = fallbackPipeline(for: identity).0
        }
        return selection
    }

    private func acceptsCompletedCustomPipelineBuild(forKey key: String) -> Bool {
        guard key.hasPrefix("CX") else { return true }
        guard let activeHash = frameShaderBinding?.hash else { return false }
        return key.hasPrefix("CX\(activeHash)_")
    }

    private func shouldDelayRenderPipelineBuild(forKey key: String, now: TimeInterval = Date.timeIntervalSinceReferenceDate) -> Bool {
        guard let retryState = renderPipelineBuildRetryStates[key] else { return false }
        return now < retryState.retryAfter
    }

    // MARK: - Background Pipeline Builds

    /// Inserts a built render pipeline into the cache. Callable from the
    /// Renderer actor only; the background-build helper hops back here once
    /// compilation finishes.
    func insertBuiltRenderPipeline(_ pipeline: MTLRenderPipelineState, ticket: PipelineBuildRegistry.Ticket,
                                   parameterLiterals: Bool = false) {
        let key = ticket.key
        let completion = pendingPipelineBuildKeys.complete(ticket)
        guard completion != .unknown else { return }
        backgroundRenderPipelineBuildTasks.removeValue(forKey: key)
        guard completion == .accepted else { return }
        renderPipelineBuildRetryStates.removeValue(forKey: key)
        guard acceptsCompletedCustomPipelineBuild(forKey: key) else {
            if RENDERER_DEBUG { print("⏭️ [Pipeline] Dropped stale async custom render pipeline: \(key)") }
            return
        }
        if parameterLiterals {
            literalPipelineCache[key] = pipeline
            return
        }
        pipelineCache[key] = pipeline
        if RENDERER_DEBUG { print("✅ [Pipeline] Async-built and cached: \(key)") }
        // The render PSO was captured into the archive inside buildSpecializedPipeline;
        // persist it once this burst of interaction-driven builds settles.
        scheduleArchiveSerialize()
    }

    /// Marks a background build as failed so the pending set doesn't leak.
    func markPipelineBuildFailed(ticket: PipelineBuildRegistry.Ticket) {
        let key = ticket.key
        let completion = pendingPipelineBuildKeys.complete(ticket)
        guard completion != .unknown else { return }
        backgroundRenderPipelineBuildTasks.removeValue(forKey: key)
        guard completion == .accepted else { return }
        let nextFailureCount = (renderPipelineBuildRetryStates[key]?.failures ?? 0) + 1
        let delay = min(maxPipelineBuildRetryDelay, initialPipelineBuildRetryDelay * pow(2.0, Double(nextFailureCount - 1)))
        renderPipelineBuildRetryStates[key] = PipelineBuildRetryState(
            failures: nextFailureCount,
            retryAfter: Date.timeIntervalSinceReferenceDate + delay
        )
    }

    /// Coalesce archive writes: reschedule a single background serialize a few
    /// seconds after the most recent lazy build, so a burst of pipeline builds
    /// during interaction produces one disk write, off the render loop.
    func scheduleArchiveSerialize() {
        guard !hasStopped else { return }
        guard let render = renderArchiveTask else { return }
        archiveSerializeTask?.cancel()
        archiveSerializeTask = Task.detached(priority: .background) {
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            // A cancelled sleep throws, which `try?` swallows — so without this
            // guard a superseded (cancelled) task would still serialize, firing a
            // disk write per build instead of one after the burst settles. Skip
            // when cancelled; only the final, un-cancelled task persists.
            guard !Task.isCancelled else { return }
            let archive = await render.value
            guard !Task.isCancelled else { return }
            archive?.serializeIfDirty()
        }
    }

    /// Waits for an existing single-flight build, or for capacity to enqueue one,
    /// without holding the Renderer actor while Metal compiles.
    fileprivate func waitForBackgroundRenderPipelineBuild(
        _ variant: ScenePipelineVariant,
        identity: FragmentPipelineIdentity
    ) async {
        while builtPipeline(variant) == nil, !Task.isCancelled, !hasStopped {
            if let buildTask = enqueueBackgroundPipelineBuild(variant, identity: identity) {
                await buildTask.value
                return
            }

            // A retry backoff means the previous attempt failed; preserve the
            // old preparation behavior by returning rather than retry-looping.
            guard !shouldDelayRenderPipelineBuild(forKey: variant.key) else { return }

            // All background slots are busy with other keys. Suspend briefly so
            // their completion callbacks and the render loop can run on this
            // actor, then claim the next available slot. This matters for the
            // first custom PSO: silently dropping it would send frame selection
            // back through its synchronous first-build fallback.
            do {
                try await Task.sleep(nanoseconds: 10_000_000)
            } catch {
                return
            }
        }
    }

    /// Enqueues a detached task to build a specialized render pipeline off-actor,
    /// then hops back to insert it into `pipelineCache`. Duplicate requests for a
    /// key already in flight return the existing task. Runs at low priority so
    /// it never preempts the render loop.
    @discardableResult
    fileprivate func enqueueBackgroundPipelineBuild(
        _ variant: ScenePipelineVariant,
        identity: FragmentPipelineIdentity
    ) -> Task<Void, Never>? {
        let cacheKey = variant.key
        let isParameterBake = variant.kind == .parameters
        guard !hasStopped else { return nil }
        if pendingPipelineBuildKeys.contains(cacheKey) {
            return backgroundRenderPipelineBuildTasks[cacheKey]
        }
        if shouldDelayRenderPipelineBuild(forKey: cacheKey) { return nil }
        if pendingPipelineBuildKeys.count >= maxPendingRenderPipelineBuilds { return nil }
        let ticket = pendingPipelineBuildKeys.begin(cacheKey)

        // Capture only Sendable values / references we know are Metal-thread-safe.
        // MTLVertexDescriptor and LayerRenderer are not marked Sendable by the SDK,
        // but Metal pipeline construction is thread-safe and we never mutate these
        // descriptors after renderer init — so we escape via nonisolated(unsafe).
        let device = self.device
        nonisolated(unsafe) let layerRenderer = self.layerRenderer
        let rasterSampleCount = self.rasterSampleCount
        nonisolated(unsafe) let vertexDescriptor = self.mtlVertexDescriptor
        let fragmentName = "fragmentShader"
        // Snapshot the active custom library at enqueue time so the eventual
        // build matches the cache key prefix. `MTLLibrary` is thread-safe.
        let customLibrary: MTLLibrary? =
            cacheKey.hasPrefix("CX") ? frameShaderBinding?.library : nil
        // PipelineBinaryArchive is Sendable + internally locked, so it crosses
        // safely into the detached build.
        let archiveTask = isParameterBake ? nil : pipelineArchiveTask()

        let buildTask = Task.detached(priority: .utility) { [weak self] in
            guard !Task.isCancelled else { return }
            do {
                let pipeline = try Renderer.buildSpecializedPipeline(
                    device: device,
                    layerRenderer: layerRenderer,
                    rasterSampleCount: rasterSampleCount,
                    mtlVertexDescriptor: vertexDescriptor,
                    identity: identity,
                    fragmentFunctionName: fragmentName,
                    library: customLibrary,
                    archive: await archiveTask?.value,
                    bakePlan: variant.plan
                )
                await self?.insertBuiltRenderPipeline(pipeline, ticket: ticket, parameterLiterals: isParameterBake)
            } catch {
                if RENDERER_DEBUG {
                    print("❌ [Pipeline] Background build failed for \(cacheKey): \(error)")
                }
                await self?.markPipelineBuildFailed(ticket: ticket)
            }
        }
        backgroundRenderPipelineBuildTasks[cacheKey] = buildTask
        return buildTask
    }
}
