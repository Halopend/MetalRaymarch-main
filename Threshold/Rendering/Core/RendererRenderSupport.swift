@preconcurrency import CompositorServices
import Foundation
import Metal

extension Renderer {
    func applyVertexAmplificationIfNeeded(
        to renderEncoder: MTLRenderCommandEncoder,
        viewCount: Int
    ) {
        guard viewCount > 1 else { return }

        if viewCount != cachedViewMappingsCount {
            cachedViewMappings = (0..<viewCount).map {
                MTLVertexAmplificationViewMapping(
                    viewportArrayIndexOffset: UInt32($0),
                    renderTargetArrayIndexOffset: UInt32($0)
                )
            }
            cachedViewMappingsCount = viewCount
        }

        renderEncoder.setVertexAmplificationCount(viewCount, viewMappings: &cachedViewMappings)
    }

    // MARK: - Progressive Immersion Portal (visionOS 26+)

    /// True when the layer was configured with a render-context stencil format
    /// at startup (visionOS 26 + layered layout — see ContentStageConfiguration).
    /// Once configured, the compositor requires the drawable render-context
    /// pass before EVERY present, in every immersion style — skipping it
    /// aborts the frame ("need to use drawable render context when supporting
    /// progressive style"). Style-independent by design.
    var drawableRenderContextRequired: Bool {
        guard layerRenderer.configuration.layout == .layered else { return false }
        return layerRenderer.configuration.drawableRenderContextStencilFormat != .invalid
    }

    /// True when the background should be transparent this frame — miss rays
    /// write alpha 0 and the pass clears transparent, so the compositor shows
    /// passthrough instead of black. Mixed style ONLY: in Immersive the frame
    /// renders opaque, because during fast head turns the compositor's late
    /// reprojection uncovers frame edges — with a transparent background those
    /// edges flash the (usually bright) room against the (usually dark) scene,
    /// which reads as clipping. Opaque frames reproject as black, like the old
    /// full-immersion mode.
    var passthroughBackgroundActive: Bool {
        guard drawableRenderContextRequired else { return false }
        switch appModel.immersionStyleForRenderer {
        case .immersive: return false
        case .mixed: return true
        }
    }

    /// Type-erased handle for `LayerRenderer.Drawable.RenderContext` (a
    /// visionOS 26-only type) so the render loop can thread it through without
    /// availability plumbing. Created by `beginDrawableRenderContext` right
    /// after `frame.startSubmission()`, consumed by
    /// `encodeDrawableRenderContextPass` immediately before `encodePresent`.
    struct DrawableRenderContextHandle {
        fileprivate let context: Any
    }

    /// Adds the compositor's render context to the drawable for this frame's
    /// command buffer. Call it as the FIRST thing after `frame.startSubmission()`:
    /// CompositorServices requires `drawable.deviceAnchor` to be set before
    /// `addRenderContext`, and Apple's reference loop adds the context before
    /// any encoder touches the drawable. Returns nil only when the layer was
    /// not configured with a render-context stencil format, in which case the
    /// compositor requires nothing.
    func beginDrawableRenderContext(commandBuffer: MTLCommandBuffer,
                                    drawable: LayerRenderer.Drawable) -> DrawableRenderContextHandle? {
        guard drawableRenderContextRequired else { return nil }
        return DrawableRenderContextHandle(context: drawable.addRenderContext(commandBuffer: commandBuffer))
    }

    /// Clear both eyes before the portal pass loads the drawable attachments.
    func encodeLoadingFrame(commandBuffer: MTLCommandBuffer, drawable: LayerRenderer.Drawable) -> Bool {
        LoadingFrameRenderer.encode(
            commandBuffer: commandBuffer,
            colors: drawable.colorTextures,
            depths: drawable.depthTextures,
            layeredViewCount: layerRenderer.configuration.layout == .layered ? drawable.views.count : 1,
            transparent: passthroughBackgroundActive
        )
    }

    /// Encodes the compositor's drawable render-context pass — REQUIRED before
    /// every present once the layer declares a render-context stencil format,
    /// in every immersion style. The context stamps the visible-pixel mask
    /// (the portal in Partial; the full texture in Full/Mixed) into an
    /// app-owned stencil texture, then draws the compositor's own effects
    /// (portal rim/fade) over the drawable. Runs as its own encoder after the
    /// scene pass so none of the cached scene pipelines need a stencil format —
    /// pixels hidden by the portal are shaded and then cropped by the
    /// compositor, which is correct-first; stencil-testing the scene pass is a
    /// later perf follow-up.
    ///
    /// Must be the last encoding before `drawable.encodePresent` — the render
    /// context takes ownership of the encoder and calls `endEncoding` itself.
    /// A nil handle means the layer has no render context configured.
    func encodeDrawableRenderContextPass(_ handle: DrawableRenderContextHandle?,
                                         commandBuffer: MTLCommandBuffer,
                                         drawable: LayerRenderer.Drawable) -> Bool {
        guard let handle else { return !drawableRenderContextRequired }
        guard let renderContext = handle.context as? LayerRenderer.Drawable.RenderContext else { return false }
        let stencilFormat = layerRenderer.configuration.drawableRenderContextStencilFormat
        guard stencilFormat != .invalid,
              let stencil = ensurePortalStencilTexture(matching: drawable, format: stencilFormat) else {
            // The context was already added to the drawable; nothing can end
            // it without an encoder. Never fail silently — the compositor will
            // reject the present and this line is the only clue why.
            print("❌ Progressive immersion portal pass skipped: no stencil texture (format \(stencilFormat.rawValue)); discarding frame")
            return false
        }

        let descriptor = MTLRenderPassDescriptor()
        descriptor.colorAttachments[0].texture = drawable.colorTextures[0]
        descriptor.colorAttachments[0].loadAction = .load
        descriptor.colorAttachments[0].storeAction = .store
        descriptor.depthAttachment.texture = drawable.depthTextures[0]
        descriptor.depthAttachment.loadAction = .load
        descriptor.depthAttachment.storeAction = .store
        descriptor.stencilAttachment.texture = stencil
        descriptor.stencilAttachment.loadAction = .clear
        descriptor.stencilAttachment.clearStencil = 0
        descriptor.stencilAttachment.storeAction = .dontCare
        descriptor.rasterizationRateMap = drawable.rasterizationRateMaps.first
        descriptor.renderTargetArrayLength = drawable.views.count

        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: descriptor) else {
            print("❌ Progressive immersion portal pass skipped: could not create render encoder; discarding frame")
            return false
        }
        encoder.label = "Progressive Immersion Portal"
        renderContext.drawMaskOnStencilAttachment(commandEncoder: encoder, value: 0xFF)
        renderContext.endEncoding(commandEncoder: encoder)

        if RENDERER_DEBUG && !hasLoggedProgressivePortal {
            hasLoggedProgressivePortal = true
            print("✓ Progressive immersion portal pass active (stencil format \(stencilFormat.rawValue))")
        }
        return true
    }

    /// Drawable-matched stencil texture for the portal mask. Memoryless — the
    /// mask is written and consumed within the single portal pass.
    private func ensurePortalStencilTexture(matching drawable: LayerRenderer.Drawable, format: MTLPixelFormat) -> MTLTexture? {
        let color = drawable.colorTextures[0]
        let arrayLength = max(1, drawable.views.count)
        if let existing = portalStencilTexture,
           existing.width == color.width,
           existing.height == color.height,
           existing.arrayLength == arrayLength,
           existing.pixelFormat == format {
            return existing
        }
        let descriptor = MTLTextureDescriptor()
        descriptor.textureType = arrayLength > 1 ? .type2DArray : .type2D
        descriptor.pixelFormat = format
        descriptor.width = color.width
        descriptor.height = color.height
        descriptor.arrayLength = arrayLength
        descriptor.usage = .renderTarget
        descriptor.storageMode = .memoryless
        var texture = device.makeTexture(descriptor: descriptor)
        if texture == nil {
            // Memoryless is an optimisation, not a requirement: a missing
            // stencil target would leave the frame without the render-context
            // pass the compositor insists on. Fall back to a private texture.
            descriptor.storageMode = .private
            texture = device.makeTexture(descriptor: descriptor)
        }
        portalStencilTexture = texture
        return portalStencilTexture
    }

    /// visionOS 26+ runtime render-quality control. The compositor sizes the
    /// drawable's color texture from `layerRenderer.renderQuality` (clamped to
    /// the configuration's `maxRenderQuality`). If the app never sets it, it
    /// stays at `capabilities.defaultRenderQuality` — well below native — so the
    /// whole image is soft until the configured quality is applied.
    /// Driven by the dedicated Render Quality setting (exposed in the Performance
    /// section): 1.0 = native (sharpest), lower = the compositor renders a
    /// smaller drawable and upscales it natively (foveation-aware, with a
    /// smoothed transition). Render-quality only takes effect when foveation is
    /// enabled.
    func applyRenderQualityIfNeeded(renderQuality: Float) {
        guard layerRenderer.configuration.isFoveationEnabled else { return }
        // CompositorServices treats a value above the configured ceiling as
        // a client error. Keep this final GPU-boundary clamp even though the
        // settings model also validates the value: restored state and future
        // controller changes must never be able to violate the layer contract.
        let target = QualityConfig.clampedVisionRenderQuality(renderQuality)
        guard abs(target - lastAppliedRenderQuality) > 0.001 else { return }
        lastAppliedRenderQuality = target
        layerRenderer.renderQuality = LayerRenderer.RenderQuality(target)
        if RENDERER_DEBUG {
            print("🎯 renderQuality → \(String(format: "%.2f", target)) (drawable resizes over a smoothed ramp)")
        }
    }

    /// Format diagnostics only when the drawable geometry or quality changes.
    func publishRenderDiagnostics(drawable: LayerRenderer.Drawable) {
        let rateMaps = drawable.rasterizationRateMaps
        let physical = rateMaps.first.map { $0.physicalSize(layer: 0) }
        let screen = rateMaps.first?.screenSize
        let viewport = drawable.views.first?.textureMap.viewport
        let diagnostics = DrawableDiagnostics(
            texture: SIMD2(drawable.colorTextures[0].width, drawable.colorTextures[0].height),
            physical: SIMD2(physical?.width ?? 0, physical?.height ?? 0),
            screen: SIMD2(screen?.width ?? 0, screen?.height ?? 0),
            viewport: SIMD4(Int((viewport?.width ?? 0).rounded()), Int((viewport?.height ?? 0).rounded()),
                            Int((viewport?.originX ?? 0).rounded()), Int((viewport?.originY ?? 0).rounded())),
            rateMapCount: rateMaps.count,
            renderQuality: lastAppliedRenderQuality,
            foveationEnabled: layerRenderer.configuration.isFoveationEnabled
        )
        guard diagnostics != lastPublishedDiagnostics else { return }
        lastPublishedDiagnostics = diagnostics
        let drawnByEngine = engineTrial.isDrawing

        Task { @MainActor [weak appModel] in
            guard let metrics = appModel?.renderMetrics else { return }
            metrics.drawableWidth = diagnostics.texture.x
            metrics.drawableHeight = diagnostics.texture.y
            metrics.renderQuality = diagnostics.renderQuality
            metrics.foveationEnabled = diagnostics.foveationEnabled
            metrics.renderPath = drawnByEngine ? "Verified Engine" : "fragment"
            metrics.foveationDecode = diagnostics.rateMapDescription
        }
    }

    /// Actor-isolated throttle gate for slow-frame logging.
    /// Evaluate on the render loop thread before command buffer commit.
    func consumeSlowFrameLogPermit(nowTime: TimeInterval, frameTimeSeconds: Double) -> Bool {
        let frameMs = frameTimeSeconds * 1000.0
        guard frameMs >= perfLogFrameMsThreshold else { return false }
        guard nowTime - lastPerfLogTime >= 0.5 else { return false }
        lastPerfLogTime = nowTime
        return true
    }

    func configureDirectRenderTargets(
        renderPassDescriptor: MTLRenderPassDescriptor,
        drawable: LayerRenderer.Drawable,
        colorOverride: MTLTexture? = nil
    ) {
        // While an output filter is active the composed image is
        // rendered into an offscreen array (same format/size as the drawable;
        // drawable depth is still attached for the compositor's reprojection),
        // then the post-processing chain presents it. The
        // drawable's rate map stays attached so the offscreen holds the same
        // physical-space pixels a direct render would have produced.
        renderPassDescriptor.colorAttachments[0].texture = colorOverride ?? drawable.colorTextures[0]
        renderPassDescriptor.depthAttachment.texture = drawable.depthTextures[0]
        // Leave renderTargetWidth/Height unset. With a rate map attached Metal
        // reads them in screen space, so the compact (physical-size) override
        // would clip the scene to the top-left screen region. Unset, the pass
        // covers the attachments' intersection, which holds every physical pixel.

        renderPassDescriptor.colorAttachments[0].storeAction = .store
        renderPassDescriptor.depthAttachment.storeAction = .store

        renderPassDescriptor.colorAttachments[0].loadAction = .clear
        // Partial/Mixed immersion: clear transparent so pixels the proxy mesh
        // never covers show passthrough rather than opaque black (miss rays
        // inside the mesh go transparent in fragmentMain via
        // passthroughBackground).
        let clearAlpha: Double = passthroughBackgroundActive ? 0.0 : 1.0
        renderPassDescriptor.colorAttachments[0].clearColor = MTLClearColor(red: 0.0, green: 0.0, blue: 0.0, alpha: clearAlpha)
        renderPassDescriptor.depthAttachment.loadAction = .clear
        renderPassDescriptor.depthAttachment.clearDepth = 1.0

        if let systemMap = drawable.rasterizationRateMaps.first {
            renderPassDescriptor.rasterizationRateMap = systemMap
            if RENDERER_DEBUG && !hasLoggedFoveationAvailability {
                print("✓ Using system gaze-tracked rasterization rate map")
                hasLoggedFoveationAvailability = true
            }
        } else {
            renderPassDescriptor.rasterizationRateMap = nil
        }
        if layerRenderer.configuration.layout == .layered {
            renderPassDescriptor.renderTargetArrayLength = drawable.views.count
        }
    }

    // MARK: - Foveated upscale

    /// Translates the drawable into the upscale's inputs and plans the frame.
    ///
    /// Nil means the frame is drawn by the direct pass. With the setting off
    /// (the default) nothing but the scale is looked at. Otherwise sizes come
    /// from each eye's rate map layer, never from the texture, and colour
    /// lands in `colorOverride` (the convolution source, indexed by eye) when
    /// an output filter is active, depth always in the drawable.
    func prepareUpscaleFrame(drawable: LayerRenderer.Drawable, slot: Int,
                             colorOverride: MTLTexture?) -> FoveatedUpscaleDriver.Frame? {
        // Auto Upscaling's gear while it runs; otherwise the stored setting,
        // or THRESHOLD_VISION_UPSCALE when it is set; off, whatever either
        // says, while a benchmark sweep runs.
        let scale = upscaleScaleForFrame()
        guard FoveatedUpscale.engages(scale),
              let color = drawable.colorTextures.first, let depth = drawable.depthTextures.first else {
            foveatedUpscale.turnOff()
            return nil
        }
        let views = drawable.views.map { view in
            FoveatedUpscale.ViewTarget(viewport: view.textureMap.viewport,
                                       textureIndex: view.textureMap.textureIndex,
                                       sliceIndex: view.textureMap.sliceIndex)
        }
        let inputs = FoveatedUpscale.inputs(
            textureSize: .init(width: color.width, height: color.height),
            colorFormat: color.pixelFormat, depthFormat: depth.pixelFormat,
            layered: layerRenderer.configuration.layout == .layered,
            views: views, rateMaps: drawable.rasterizationRateMaps, scale: scale,
            qualityPinned: !appModel.renderSettings.adaptiveRenderQualityEnabled)
        if FoveatedUpscale.ineligibility(inputs) == nil {
            prepareUpscaleLandingIfNeeded(colorFormat: inputs.colorFormat, depthFormat: inputs.depthFormat)
        }
        let destinations = FoveatedUpscale.landingDestinations(
            inputs: inputs, colorTextures: drawable.colorTextures, depthTextures: drawable.depthTextures,
            colorOverride: colorOverride)
        // The same per-eye matrices the scene uniforms carry this frame.
        let eyes = uniforms[0].uniforms
        let matrices = [(projection: eyes.0.projectionMatrix, modelView: eyes.0.modelViewMatrix),
                        (projection: eyes.1.projectionMatrix, modelView: eyes.1.modelViewMatrix)]
        return foveatedUpscale.prepare(inputs: inputs, slot: slot,
                                       matrices: Array(matrices.prefix(inputs.viewCount)),
                                       destinations: destinations)
    }

    /// Auto Upscaling may pick the stop: Auto Quality and Auto Upscaling are
    /// on, the upscale exists on this device, and neither a benchmark sweep
    /// nor THRESHOLD_VISION_UPSCALE has fixed the scale.
    var autoUpscaleAllowed: Bool {
        #if targetEnvironment(simulator)
        return false
        #else
        let settings = appModel.renderSettings
        return settings.adaptiveRenderQualityEnabled && settings.adaptiveUpscaleEnabled
            && !settings.visionUpscaleForcedOff && QualityConfig.visionUpscaleOverrideScale() == nil
            && layerRenderer.configuration.layout == .layered
        #endif
    }

    /// The Upscaling step in effect: Auto Upscaling's stop while it runs
    /// (`autoUpscale.update` runs first in the frame), otherwise
    /// `resolvedVisionUpscaleScale()`.
    func upscaleStepForFrame() -> Float {
        autoUpscale.stop ?? appModel.renderSettings.resolvedVisionUpscaleScale()
    }

    /// The fraction of the display's rows and columns this frame is drawn
    /// with. The finer grid is only for an engine that fills in between its
    /// rays: one that did so in the last frame. While it gets ready, every
    /// pixel is traced and the step is taken as it is.
    func upscaleScaleForFrame() -> Float {
        let step = upscaleStepForFrame()
        return engineTrial.tracesEdges && EngineTrialSwitch.tracesEdges ? FoveatedUpscale.engineGrid(step) : step
    }

    /// The live Auto Upscaling stop for the Quality page (0 while it is off);
    /// only hops to the main actor on a change.
    func publishAutoUpscaleStop(_ stop: Float?) {
        let value = stop ?? 0
        guard publishedAutoUpscaleStop != value else { return }
        publishedAutoUpscaleStop = value
        Task { @MainActor [weak appModel] in
            appModel?.renderMetrics.upscaleScale = value
        }
    }

    /// "Spatial", "Basic" or "Direct" in the render diagnostics, as the Mac
    /// viewport publishes its own path; only hops to the main actor on a change.
    func publishUpscalerPath(_ path: String) {
        guard publishedUpscalerPath != path else { return }
        publishedUpscalerPath = path
        Task { @MainActor [weak appModel] in
            appModel?.renderMetrics.upscalerPath = path
        }
    }

    func recordFramePerf(
        nowTime: TimeInterval,
        frameTimeSeconds: Double,
        cpuEncodeMs: Double,
        gpuMs: Double?,
        iterationsAvg: Double? = nil,
        frameBreakdown: FramePhaseBreakdown = .zero,
        viewCount: Int,
        drawableWidth: Int,
        drawableHeight: Int
    ) {
        let shouldLogSlowFrame = consumeSlowFrameLogPermit(nowTime: nowTime, frameTimeSeconds: frameTimeSeconds)
        // Frames complete in order: everything recorded before this one was
        // drawn by the previous upscale path or scale, so it goes with the
        // model that was reset when this frame was encoded.
        if frameBreakdown.upscaleCostModelReset { adaptiveRenderQuality.resetCostModel() }
        if let gpuMs { engineTrial.gpuMs += (gpuMs - engineTrial.gpuMs) * (engineTrial.gpuMs == 0 ? 1 : 0.1) }
        if let trial = frameBreakdown.warpStackTrial {
            pipelineSelector.judge.record(key: trial.key, variant: trial.variant, gpuMs: gpuMs)
        }
        adaptiveRenderQuality.recordGPUFrame(
            ms: gpuMs,
            renderQuality: frameBreakdown.renderQuality,
            now: CACurrentMediaTime(),
            transient: frameBreakdown.governorTransient
        )
        Self.recordFramePerf(
            frameTimeSeconds: frameTimeSeconds,
            cpuEncodeMs: cpuEncodeMs,
            gpuMs: gpuMs,
            iterationsAvg: iterationsAvg,
            frameBreakdown: frameBreakdown,
            shouldLogSlowFrame: shouldLogSlowFrame,
            viewCount: viewCount,
            drawableWidth: drawableWidth,
            drawableHeight: drawableHeight
        )
    }

    // MARK: - visionOS 26+ Drawable Selection

    /// Select the headset drawable from `frame.queryDrawables()`.
    ///
    /// visionOS 26 returns drawables for different *targets* (built-in display and
    /// capture/AirPlay), not a menu of quality levels. Always prioritize `.builtIn`
    /// as required by CompositorServices. The old largest-texture heuristic could
    /// accidentally render the capture target while leaving the headset target
    /// untouched, and allocated a candidate array on every multi-target frame.
    func selectDrawable(from drawables: [LayerRenderer.Drawable]) -> LayerRenderer.Drawable? {
        guard let selected = drawables.first(where: { $0.target == .builtIn }) ?? drawables.first else {
            return nil
        }

        if RENDERER_DEBUG && !hasLoggedDrawableQualityOptions {
            hasLoggedDrawableQualityOptions = true
            print("🔍 queryDrawables() returned \(drawables.count) target(s)")
            for (index, drawable) in drawables.enumerated() {
                let texture = drawable.colorTextures.first
                print("   [\(index)] target=\(drawable.target) tex=\(texture?.width ?? 0)x\(texture?.height ?? 0)")
            }
            print("   → selected target=\(selected.target)")
        }

        return selected
    }


    nonisolated static func recordFramePerf(
        frameTimeSeconds: Double,
        cpuEncodeMs: Double,
        gpuMs: Double?,
        iterationsAvg: Double? = nil,
        frameBreakdown: FramePhaseBreakdown,
        shouldLogSlowFrame: Bool,
        viewCount: Int,
        drawableWidth: Int,
        drawableHeight: Int
    ) {
        let frameMs = frameTimeSeconds * 1000.0

        // Feed the benchmark sweep when one is running. The `isCapturing` gate is
        // a lock-free bool read, so a normal frame pays almost nothing here.
        if BenchmarkManager.shared.isCapturing {
            BenchmarkManager.shared.recordSample(
                gpuMs: gpuMs,
                cpuMs: cpuEncodeMs,
                frameTimeMs: frameMs,
                iterationsAvg: iterationsAvg,
                renderPath: "fragment",
                drawableWidth: drawableWidth,
                drawableHeight: drawableHeight,
                tileSize: frameBreakdown.tileSize,
                iters: frameBreakdown.fractalIterations,
                raySteps: frameBreakdown.maxRaySteps,
                views: viewCount,
                sceneGeneration: frameBreakdown.sceneGeneration,
                renderQuality: frameBreakdown.renderQuality,
                physicalWidth: frameBreakdown.physicalWidth,
                physicalHeight: frameBreakdown.physicalHeight,
                snapshotAgeMs: frameBreakdown.snapshotAgeMs,
                inFlightWaitMs: frameBreakdown.inFlightWaitMs,
                iterationCollection: frameBreakdown.iterationCollection,
                gpuAllocatedBytes: frameBreakdown.gpuAllocatedBytes,
                fragmentSpecializationKey: frameBreakdown.fragmentSpecializationKey,
                pipelineVariant: frameBreakdown.pipelineVariant
            )
        }

        guard shouldLogSlowFrame else { return }

        let gpuText = gpuMs.map { String(format: "%.2f", $0) } ?? "n/a"
        let clockWaitText = String(format: "%.2f", frameBreakdown.clockWaitMs)
        let inFlightWaitText = String(format: "%.2f", frameBreakdown.inFlightWaitMs)
        let handTrackingText = String(format: "%.2f", frameBreakdown.handTrackingMs)
        let settingsUpdateText = String(format: "%.2f", frameBreakdown.settingsUpdateMs)
        let snapshotText = String(format: "%.2f", frameBreakdown.snapshotMs)
        let gameStateText = String(format: "%.2f", frameBreakdown.updateGameStateMs)
        let renderEncodeText = String(format: "%.2f", frameBreakdown.renderPathEncodeMs)

        let fps = frameTimeSeconds > 0 ? (1.0 / frameTimeSeconds) : 0
        print("⚠️ Slow frame: ft=\(String(format: "%.2f", frameMs))ms fps=\(String(format: "%.1f", fps)) gpu=\(gpuText)ms cpu=\(String(format: "%.2f", cpuEncodeMs))ms wait=\(clockWaitText)ms inflight=\(inFlightWaitText)ms hand=\(handTrackingText)ms settings=\(settingsUpdateText)ms snap=\(snapshotText)ms game=\(gameStateText)ms encode=\(renderEncodeText)ms path=fragment upscale=\(frameBreakdown.upscaleDescription) rt=\(drawableWidth)x\(drawableHeight) tile=\(frameBreakdown.tileSize) iters=\(frameBreakdown.fractalIterations) steps=\(frameBreakdown.maxRaySteps) views=\(viewCount)")
    }
}

struct DrawableDiagnostics: Equatable, Sendable {
    let texture: SIMD2<Int>
    let physical: SIMD2<Int>
    let screen: SIMD2<Int>
    let viewport: SIMD4<Int>
    let rateMapCount: Int
    let renderQuality: Float
    let foveationEnabled: Bool

    var rateMapDescription: String {
        let geometry = "vp \(viewport.x)×\(viewport.y)@\(viewport.z),\(viewport.w)  tex \(texture.x)×\(texture.y)"
        guard rateMapCount > 0 else { return "no rate map  " + geometry }
        return "maps \(rateMapCount)  phys \(physical.x)×\(physical.y)  screen \(screen.x)×\(screen.y)  " + geometry
    }
}
