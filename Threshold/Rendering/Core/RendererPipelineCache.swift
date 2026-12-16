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

    private func cacheSelection(_ pipeline: MTLRenderPipelineState,
                                identity: FragmentPipelineIdentity,
                                requested: CompositorShaderStage,
                                selected: CompositorShaderStage? = nil,
                                fallback: String = "generic") -> MTLRenderPipelineState {
        lastSelectedIdentity = identity
        lastRequestedStage = requested
        lastSelectedVariant = selected?.rawValue ?? fallback
        // A completed build invalidates the fast path. Don't walk the cache
        // every quarter second when a compatible shader is already resident.
        lastSelectionExpiresAt = selected != nil ? .infinity : CACurrentMediaTime() + 0.25
        // Live variants represent the real cost during a drag. Only suppress
        // governor feedback for temporary generic / preset fallbacks.
        if selected != nil { fallbackPipelineSince = nil }
        else if fallbackPipelineSince == nil { fallbackPipelineSince = CFAbsoluteTimeGetCurrent() }
        lastSelectedPipeline = pipeline
        lastSelectedIsSpecialized = selected != nil || fallback != "generic"
        appModel.isUsingSpecializedPipeline = lastSelectedIsSpecialized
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

    /// A saved scene may already have a compatible live variant. Let that
    /// scene draw immediately instead of making its exact bake a prerequisite.
    func prepareStartupFragmentPipeline(for settings: RenderSettingsSnapshot) -> Bool {
        bindFrameShader(settings.shaderBinding)
        if !hasSubmittedScene {
            for (key, pipeline) in CompositorPipelinePrewarm.takePreparedPipelines(for: layerRenderer) {
                pipelineCache[key] = pipeline
            }
        }
        if settings.fractalType == .custom, settings.shaderBinding == nil {
            if ShaderCompilationGate.canCompile { scheduleCustomLibrarySelfHeal() }
            return false
        }
        let identity = FragmentPipelineIdentity.mainPass(for: settings)
        if pipelineCache[identity.cacheKey] != nil ||
            pipelineCache[identity.interactive.cacheKey] != nil ||
            pipelineCache[identity.variant(.balanced).cacheKey] != nil { return true }
        // Reuse a compatible library-bound fallback even if the user opens a
        // never-before-seen scene. Custom formulas cannot use the built-in PSO.
        if frameShaderBinding?.pipeline != nil || pipelineState != nil { return true }
        guard ShaderCompilationGate.canCompile else { return false }
        // Opening a window is input too. It must not defeat the launch
        // prewarm of the saved scene's exact shader.
        let initial = settings.shaderParameterDrivers.drivesSpecialization ? identity.variant(.balanced) : identity
        if shouldDelayRenderPipelineBuild(forKey: initial.cacheKey) {
            // A failed specialization must not strand a scene behind its
            // loading indicator. Custom scenes have their own binding above.
            _ = prepareGenericFragmentPipeline()
        } else {
            enqueueBackgroundPipelineBuild(cacheKey: initial.cacheKey, identity: initial)
        }
        return false
    }

    /// Build the shader the scene needs. Keep one live fallback available
    /// even on slow scenes so a drag never has to wait for an idle compile.
    private func prepareVariants(_ identity: FragmentPipelineIdentity, stage: CompositorShaderStage) {
        guard let required = stage.buildStage, ShaderCompilationGate.canCompile,
              pendingPipelineBuildKeys.count == 0 else { return }
        let candidate = identity.variant(required)
        let key = candidate.cacheKey
        if pipelineCache[key] == nil {
            enqueueBackgroundPipelineBuild(cacheKey: key, identity: candidate)
            return
        }
        guard required == .settled, frameShaderBinding == nil, pipelineState == nil else { return }
        let fallback = identity.interactive
        if pipelineCache[fallback.cacheKey] == nil {
            enqueueBackgroundPipelineBuild(cacheKey: fallback.cacheKey, identity: fallback)
        }
    }

    func selectFragmentPipeline(for settings: RenderSettingsSnapshot) -> MTLRenderPipelineState? {
        bindFrameShader(settings.shaderBinding)
        let identity = FragmentPipelineIdentity.mainPass(for: settings)
        let now = CACurrentMediaTime()
        let requested = shaderActivity.stage(for: identity, previous: lastSelectedIdentity,
            interacting: ShaderCompilationGate.isInteracting,
            driven: settings.shaderParameterDrivers.drivesSpecialization, now: now)
        let unchanged = identity == lastSelectedIdentity && requested == lastRequestedStage
        if !unchanged || now >= nextVariantCheck {
            prepareVariants(identity, stage: requested)
            nextVariantCheck = now + 0.5
        }

        if unchanged, now < lastSelectionExpiresAt, let cached = lastSelectedPipeline {
            recordPipelineTelemetry(renderHit: true, renderSource: "fast-path")
            appModel.isUsingSpecializedPipeline = lastSelectedIsSpecialized
            return cached
        }
        for stage in CompositorShaderStage.preference {
            if let pipeline = pipelineCache[identity.variant(stage).cacheKey] {
                recordPipelineTelemetry(renderHit: true, renderSource: stage.rawValue)
                return cacheSelection(pipeline, identity: identity, requested: requested, selected: stage)
            }
        }

        let cacheKey = identity.cacheKey
        recordPipelineTelemetry(renderHit: false, renderMissKey: cacheKey)
        if let generic = frameShaderBinding?.pipeline {
            recordPipelineTelemetry(renderSource: "custom-generic-ready")
            return cacheSelection(generic, identity: identity, requested: requested)
        }
        if settings.fractalType == .custom {
            if ShaderCompilationGate.canCompile { scheduleCustomLibrarySelfHeal() }
            return nil
        }

        // A superset mask includes all active warps, and every other baked
        // constant must still match. Presets leave device feature gates live.
        let prewarmedKey = identity.prewarmed.cacheKey
        let fallback: MTLRenderPipelineState?
        if let key = WarpMaskPipelineFallback.supersetKey(of: cacheKey, in: pipelineCache.keys) {
            fallback = pipelineCache[key]
        } else if let pipeline = pipelineCache[prewarmedKey] {
            fallback = pipeline
        } else if let key = WarpMaskPipelineFallback.supersetKey(of: prewarmedKey, in: pipelineCache.keys) {
            fallback = pipelineCache[key]
        } else {
            fallback = nil
        }
        if let fallback {
            recordPipelineTelemetry(renderSource: "preset")
            return cacheSelection(fallback, identity: identity, requested: requested, fallback: "preset")
        }
        recordPipelineTelemetry(renderSource: "generic-fallback")
        // Don't start a competing cross-formula compilation while the
        // required specialization is already in flight.
        guard let generic = pipelineState ?? (pendingPipelineBuildKeys.count == 0 ? prepareGenericFragmentPipeline() : nil)
        else { return nil }
        return cacheSelection(generic, identity: identity, requested: requested)
    }

    /// Selection runs after updateGameState has written the acquired ring slot.
    /// Both eyes must agree on every literal in a vertex-amplified draw.
    func literalFragmentPipeline(settings: RenderSettingsSnapshot, eyeCount: Int) -> MTLRenderPipelineState? {
        guard settings.bakeStableShaderParameters else {
            appModel.shaderBakeState = .off
            return nil
        }
        switch lastSelectedVariant {
        case CompositorShaderStage.interactive.rawValue: appModel.shaderBakeState = .interactive
        case CompositorShaderStage.balanced.rawValue: appModel.shaderBakeState = .balanced
        default: appModel.shaderBakeState = .settling
        }
        guard lastSelectedVariant == CompositorShaderStage.settled.rawValue,
              let identity = lastSelectedIdentity else { return nil }
        let now = CACurrentMediaTime()
        let first = uniforms.pointee.uniforms.0
        let second = eyeCount > 1 ? uniforms.pointee.uniforms.1 : nil
        let plan = parameterBakeTracker.observe(first, second: second, settings: settings, at: now)
        if let plan {
            let key = identity.cacheKey + "_LB" + plan.cacheKey
            if let ready = literalPipelineCache[key] {
                appModel.shaderBakeState = .baked
                return ready.pipeline
            }
            if pendingPipelineBuildKeys.contains(key) {
                appModel.shaderBakeState = .compiling
            } else if lastRequestedStage == .settled, ShaderCompilationGate.canCompile,
                      !settings.deferLiteralBuild, now >= nextLiteralBuildTime,
                      pendingPipelineBuildKeys.count == 0,
                      enqueueBackgroundPipelineBuild(cacheKey: key, identity: identity, bakePlan: plan) != nil {
                nextLiteralBuildTime = now + 6
                appModel.shaderBakeState = .compiling
            }
        }
        // Only compiled variants occupy these slots. A drag can produce many
        // transient plans without evicting a reusable stereo pipeline.
        let tracker = parameterBakeTracker
        if let ready = literalPipelineCache.mostRecent(where: {
            $0.identity == identity && tracker.canReuse($0.plan, first, second: second)
        }) {
            appModel.shaderBakeState = .standIn
            return ready.pipeline
        }
        return nil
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
                                   identity: FragmentPipelineIdentity, bakePlan: ShaderParameterBakePlan?) {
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
        if let bakePlan {
            literalPipelineCache[key] = LiteralVariant(identity: identity, plan: bakePlan, pipeline: pipeline)
            return
        }
        pipelineCache[key] = pipeline
        // Nudge the fast-path so the next frame picks the specialized pipeline
        // immediately instead of remembering the previous fallback.
        lastSelectedPipeline = nil
        nextVariantCheck = 0
        if RENDERER_DEBUG { print("✅ [Pipeline] Async-built and cached: \(key)") }
        // The render PSO was captured into the archive inside buildSpecializedPipeline;
        // persist it once this burst of interaction-driven builds settles.
        scheduleArchiveSerialize()
    }

    /// Input arrived after enqueue. Drop the obsolete request without
    /// penalizing the key. A later frame requests only the current settings.
    private func deferPipelineBuild(_ ticket: PipelineBuildRegistry.Ticket) {
        guard pendingPipelineBuildKeys.complete(ticket) != .unknown else { return }
        backgroundRenderPipelineBuildTasks.removeValue(forKey: ticket.key)
        nextVariantCheck = 0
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
            do { try await ShaderCompilationGate.waitUntilIdle() } catch { return }
            archive?.serializeIfDirty()
        }
    }

    /// Waits for an existing single-flight build, or for capacity to enqueue one,
    /// without holding the Renderer actor while Metal compiles.
    fileprivate func waitForBackgroundRenderPipelineBuild(
        cacheKey: String,
        identity: FragmentPipelineIdentity
    ) async {
        while pipelineCache[cacheKey] == nil, !Task.isCancelled, !hasStopped, ShaderCompilationGate.canCompile {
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
        guard ShaderCompilationGate.canCompile else { return nil }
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

        let buildTask = Task.detached(priority: bakePlan == nil ? .utility : .background) { [weak self] in
            let archive = await archiveTask?.value
            guard !Task.isCancelled, ShaderCompilationGate.canCompile else {
                await self?.deferPipelineBuild(ticket)
                return
            }
            do {
                let pipeline = try Renderer.buildSpecializedPipeline(
                    device: device,
                    layerRenderer: layerRenderer,
                    rasterSampleCount: rasterSampleCount,
                    mtlVertexDescriptor: vertexDescriptor,
                    identity: identity,
                    fragmentFunctionName: fragmentName,
                    library: customLibrary,
                    archive: archive,
                    bakePlan: bakePlan
                )
                await self?.insertBuiltRenderPipeline(pipeline, ticket: ticket, identity: identity, bakePlan: bakePlan)
            } catch is ShaderCompilationGate.Deferred {
                await self?.deferPipelineBuild(ticket)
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
