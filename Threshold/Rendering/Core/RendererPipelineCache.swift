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

    @inline(__always)
    fileprivate func cacheSelectedRenderPipeline(
        _ pipeline: MTLRenderPipelineState,
        identity: FragmentPipelineIdentity,
        isSpecialized: Bool
    ) -> MTLRenderPipelineState {
        lastSelectedIdentity = identity
        // Retry throttled/failed builds even if this fallback remains unchanged.
        let exactReady = pipelineCache[identity.cacheKey] != nil
        lastSelectionExpiresAt = exactReady ? .infinity : CFAbsoluteTimeGetCurrent() + 0.25
        lastSelectedVariant = exactReady ? "exact" : (isSpecialized ? "preset" : "generic")
        if exactReady {
            fallbackPipelineSince = nil
        } else if fallbackPipelineSince == nil {
            fallbackPipelineSince = CFAbsoluteTimeGetCurrent()
        }
        lastSelectedPipeline = pipeline
        lastSelectedIsSpecialized = isSpecialized
        appModel.isUsingSpecializedPipeline = isSpecialized
        return pipeline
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
            cacheKey: cacheKey,
            identity: identity
        )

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
        let cacheKey = identity.cacheKey
        if let cached = pipelineCache[cacheKey] { return cached }
        await waitForBackgroundRenderPipelineBuild(
            cacheKey: cacheKey,
            identity: identity
        )
        return pipelineCache[cacheKey] ?? pipelineState
    }

    /// Startup must not dispatch a heavy restored scene through the generic
    /// shader while its optimized variant is compiling. Use the same identity
    /// as the eventual fragment draw; retries and concurrency remain bounded by
    /// the normal background build registry. This never compiles on this actor.
    func prepareStartupFragmentPipeline(for settings: RenderSettingsSnapshot) -> Bool {
        bindFrameShader(settings.shaderBinding)
        if settings.fractalType == .custom, settings.shaderBinding == nil {
            scheduleCustomLibrarySelfHeal()
            return false
        }
        let identity = fragmentIdentity(for: settings)
        let fragmentReady = pipelineCache[identity.cacheKey] != nil
        if !fragmentReady {
            enqueueBackgroundPipelineBuild(cacheKey: identity.cacheKey, identity: identity)
        }
        return fragmentReady
    }

    /// Select the best specialized pipeline for the current render settings.
    /// Uses the unified pipelineCache for all lookups - no separate cache tiers.
    ///
    /// OPTIMIZATION: Fast-path returns cached result when parameters haven't changed,
    /// avoiding String interpolation + Dictionary lookup on every frame.
    ///
    /// Pipeline lookup order:
    /// 1. Fast-path: same params as last frame → return cached result
    /// 2. FT-specific exact match in unified cache
    /// 3. Compatible preset variant with runtime feature gates
    /// 4. Generic pipeline fallback
    func selectFragmentPipeline(for settings: RenderSettingsSnapshot) -> MTLRenderPipelineState? {
        bindFrameShader(settings.shaderBinding)
        let fractalType = settings.fractalType
        let identity = fragmentIdentity(for: settings)
        // Equality covers exactly the inputs that construct constants and keys.
        if identity == lastSelectedIdentity, CFAbsoluteTimeGetCurrent() < lastSelectionExpiresAt,
           let cached = lastSelectedPipeline {
            recordPipelineTelemetry(renderHit: true, renderSource: "fast-path")
            appModel.isUsingSpecializedPipeline = lastSelectedIsSpecialized
            return cached
        }
        let cacheKey = identity.cacheKey

        let result: MTLRenderPipelineState
        var isSpecialized = true

        // 1. Check unified cache (includes both quality presets and saved presets)
        if let pipeline = pipelineCache[cacheKey] {
            recordPipelineTelemetry(renderHit: true, renderSource: "exact")
            if RENDERER_DEBUG && lastLoggedPipelineKey != cacheKey {
                print("🎯 [Pipeline] Using cached pipeline: \(cacheKey)")
                lastLoggedPipelineKey = cacheKey
            }
            if fractalType == .custom, lastLoggedPipelineKey != cacheKey + "_csdiag" {
                customSceneDiagnostic("🔬 [CSDiag] ✅ selectPipeline FT=custom CACHE HIT — key=\(cacheKey)")
                lastLoggedPipelineKey = cacheKey + "_csdiag"
            }
            result = pipeline
        }
        // 2. Cache miss: kick off a background build for the exact config and
        //    serve this frame from the best available fallback below. Prior
        //    revisions compiled the specialized pipeline **synchronously** here,
        //    which could stall the render actor for 50–500 ms the first time a
        //    new preset / fractal type / slider value was seen. Metal pipeline
        //    compilation is thread-safe; we build off-actor and hop back to the
        //    Renderer actor to insert into `pipelineCache` so next frame hits.
        else {
            recordPipelineTelemetry(renderHit: false, renderMissKey: cacheKey)

            enqueueBackgroundPipelineBuild(cacheKey: cacheKey, identity: identity)
            if let generic = frameShaderBinding?.pipeline {
                recordPipelineTelemetry(renderSource: "custom-generic-ready")
                return cacheSelectedRenderPipeline(generic, identity: identity, isSpecialized: false)
            }
            if fractalType == .custom { scheduleCustomLibrarySelfHeal() }

            // A prewarmed variant has identical baked geometry/neon settings,
            // with new feature gates left runtime-controlled. Shared quality
            // pipelines also bake lighting/secondary counts and are not generally
            // equivalent to this exact request; use the fully generic shader otherwise.
            //
            // Before either: a variant that differs only by a superset warp-type
            // mask is the same shader with extra (unused) warp kernels compiled
            // in, so enabling/disabling a warp kind does not drop to generic.
            let prewarmedKey = identity.prewarmed.cacheKey
            if let key = WarpMaskPipelineFallback.supersetKey(of: cacheKey, in: pipelineCache.keys),
               let pipeline = pipelineCache[key] {
                recordPipelineTelemetry(renderSource: "warp-mask-superset")
                result = pipeline
            } else if let pipeline = pipelineCache[prewarmedKey] {
                recordPipelineTelemetry(renderSource: "preset-runtime-features")
                result = pipeline
            } else if let key = WarpMaskPipelineFallback.supersetKey(of: prewarmedKey, in: pipelineCache.keys),
                      let pipeline = pipelineCache[key] {
                recordPipelineTelemetry(renderSource: "preset-warp-mask-superset")
                result = pipeline
            } else {
                recordPipelineTelemetry(renderSource: "generic-fallback")
                isSpecialized = false
                guard let generic = prepareGenericFragmentPipeline() else { return nil }
                result = generic
            }
        }

        // Cache for next frame's fast-path
        return cacheSelectedRenderPipeline(result, identity: identity, isSpecialized: isSpecialized)
    }

    private func fragmentIdentity(for settings: RenderSettingsSnapshot) -> FragmentPipelineIdentity {
        FragmentPipelineIdentity.mainPass(for: settings)
    }

    /// Selection runs after updateGameState has written the acquired ring slot.
    /// Both eyes must agree on every literal in a vertex-amplified draw.
    func literalFragmentPipeline(settings: RenderSettingsSnapshot, sceneGeneration: UInt64? = nil,
                                 eyeCount: Int) -> MTLRenderPipelineState? {
        let bakeRequest = appModel.shaderBakeRequests.load(ordering: .relaxed)
        if bakeRequest != seenBakeRequest {
            // Presses from before this renderer existed are not for it.
            if seenBakeRequest != nil {
                parameterBakeTracker.bakeNow()
                manualBake = true
            }
            seenBakeRequest = bakeRequest
        }
        guard settings.bakeStableShaderParameters || manualBake else {
            appModel.shaderBakeState = .off
            return nil
        }
        let plan = parameterBakeTracker.observe(uniforms.pointee.uniforms.0,
                                                second: eyeCount > 1 ? uniforms.pointee.uniforms.1 : nil,
                                                settings: settings, sceneGeneration: sceneGeneration,
                                                automatic: settings.bakeStableShaderParameters,
                                                at: CACurrentMediaTime())
        // With Bake Parameters off, a pressed bake lasts until a value it holds changes.
        if manualBake, plan == nil, !parameterBakeTracker.isBakeRequested { manualBake = false }
        appModel.shaderBakeState = plan == nil ? .settling : .compiling
        warpStackTrialTag = nil
        guard lastSelectedVariant == "exact", let identity = lastSelectedIdentity, let plan else { return nil }
        let structuralKey = identity.cacheKey
        let fullKey = structuralKey + "_LB" + plan.cacheKey
        // The same plan with the transform stack left as uniforms, when it
        // bakes stack words: the judge times both and keeps the faster
        // (see WarpStackBakeJudge).
        if warpStackLightPlan?.fullKey != fullKey {
            warpStackLightPlan = (fullKey, plan.leavingWarpStackUnbaked())
        }
        let light = warpStackLightPlan?.plan
        let lightKey = light.map { structuralKey + "_LB" + $0.cacheKey }
        let fullPipeline = literalPipelineCache[fullKey]
        let lightPipeline = lightKey.flatMap { literalPipelineCache[$0] }
        let variant: WarpStackBakeJudge.Variant
        if light == nil {
            variant = .full
        } else if let decided = warpStackJudge.decision(for: structuralKey) {
            variant = decided
        } else {
            variant = warpStackJudge.variantToDraw(for: structuralKey, fullReady: fullPipeline != nil,
                                                   unbakedReady: lightPipeline != nil)
            if fullPipeline != nil, lightPipeline != nil {
                warpStackTrialTag = WarpStackTrialTag(key: structuralKey, variant: variant)
            }
        }
        let drawn = variant == .full ? fullPipeline : lightPipeline
        // Build what is drawn first; for an undecided trial, then the other.
        var wanted: (key: String, plan: ShaderParameterBakePlan)?
        if drawn == nil {
            wanted = variant == .full ? (fullKey, plan) : (lightKey.flatMap { k in light.map { (k, $0) } })
        } else if let light, let lightKey, warpStackJudge.decision(for: structuralKey) == nil {
            if fullPipeline == nil { wanted = (fullKey, plan) } else if lightPipeline == nil { wanted = (lightKey, light) }
        }
        if let wanted, pendingPipelineBuildKeys.count == 0 {
            enqueueBackgroundPipelineBuild(cacheKey: wanted.key, identity: identity, bakePlan: wanted.plan)
        }
        if drawn != nil { appModel.shaderBakeState = .baked }
        return drawn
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
        // Nudge the fast-path so the next frame picks the specialized pipeline
        // immediately instead of remembering the previous fallback.
        lastSelectedPipeline = nil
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
        cacheKey: String,
        identity: FragmentPipelineIdentity
    ) async {
        while pipelineCache[cacheKey] == nil, !Task.isCancelled, !hasStopped {
            if let buildTask = enqueueBackgroundPipelineBuild(
                cacheKey: cacheKey,
                identity: identity
            ) {
                await buildTask.value
                return
            }

            // A retry backoff means the previous attempt failed; preserve the
            // old preparation behavior by returning rather than retry-looping.
            guard !shouldDelayRenderPipelineBuild(forKey: cacheKey) else { return }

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
        cacheKey: String,
        identity: FragmentPipelineIdentity,
        bakePlan: ShaderParameterBakePlan? = nil
    ) -> Task<Void, Never>? {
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
        let archiveTask = bakePlan == nil ? pipelineArchiveTask() : nil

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
                    bakePlan: bakePlan
                )
                await self?.insertBuiltRenderPipeline(pipeline, ticket: ticket, parameterLiterals: bakePlan != nil)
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
