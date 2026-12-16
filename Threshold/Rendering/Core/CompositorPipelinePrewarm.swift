//
//  CompositorPipelinePrewarm.swift
//  Threshold
//
//  Compiles the opening scene's compositor pipeline at app launch, before the
//  ImmersiveSpace (and therefore the Renderer) exists.
//
//  WHY
//  ---
//  The visionOS renderer is created only when the immersive space opens, and
//  its first visible frame waits for a compatible pipeline of the
//  restored scene (prepareStartupFragmentPipeline). After an install or a
//  build bump the pipeline archive key changes, so that is a full cold Metal
//  back-end compile. The march-guide constants baked into every main-pass
//  pipeline since the compositor port make that compile noticeably longer.
//  Without this, all of it sits behind the loading clear. With it, the work
//  happens while the user reads the launch window or onboarding.
//
//  HOW
//  ---
//  A detached `.utility` task builds the same descriptor the renderer will
//  build — same `FragmentPipelineIdentity.mainPass(for:)`, same
//  `mainPassConstants`, same vertex descriptor and sample count, and the
//  layer's color/depth formats and view count (recorded from the last real
//  LayerRenderer, else predicted from ContentStageConfiguration) — through
//  the process-wide shared `PipelineBinaryArchive`. The renderer adopts matching
//  pipeline objects directly, even while compilation is paused for input.
//  The archive covers later launches. A mismatch (scene
//  changed in the launch window, or a wrong first-install format guess) costs
//  the wasted background compile, plus a wait if the renderer starts while it
//  is still in flight; the renderer then compiles as before.
//
//  Custom-formula scenes (later launches only) warm the runtime library and
//  its generic pipeline through the shared CustomShaderSession instead.
//
//  The prewarm never starts a new compile once a Renderer exists, so it can
//  delay the renderer by at most the one compile already in flight.
//

#if os(visionOS)
@preconcurrency import CompositorServices
import Foundation
@preconcurrency import Metal
import Synchronization

enum CompositorPipelinePrewarm {
    private static let didStart = Atomic<Bool>(false)
    private static let rendererStarted = Atomic<Bool>(false)

    // Only the opening scene and its live variant. Retain the finished
    // objects so a tap to enter immersion never needs to recreate a PSO.
    private struct Prepared: Sendable {
        let target: CompositorRenderTarget
        let pipeline: MTLRenderPipelineState
    }
    private static let prepared = Mutex<[String: Prepared]>([:])

    static func takePreparedPipelines(for layer: LayerRenderer) -> [String: MTLRenderPipelineState] {
        let target = CompositorRenderTarget(layerRenderer: layer)
        let device = layer.device
        return prepared.withLock { entries in
            defer { entries.removeAll() }
            return entries.compactMapValues {
                $0.target == target && $0.pipeline.device === device ? $0.pipeline : nil
            }
        }
    }

    private enum DefaultsKey {
        static let renderTarget = "compositorPrewarm.renderTarget"
        static let layerDeviceIsSystemDefault = "compositorPrewarm.layerDeviceIsSystemDefault"
    }

    // MARK: - Renderer handshake

    /// Called from `Renderer.init`. Stops further prewarm compiles and records
    /// the real layer target for the next launch's descriptors.
    static func rendererDidStart(layerRenderer: LayerRenderer) {
        rendererStarted.store(true, ordering: .releasing)
        let target = CompositorRenderTarget(layerRenderer: layerRenderer)
        if target != predictedTarget {
            print("🔥 [Prewarm] Layer target \(target) differs from the prediction \(predictedTarget); recorded for next launch.")
        }
        let defaults = UserDefaults.standard
        defaults.set([Int(target.colorFormat.rawValue), Int(target.depthFormat.rawValue), target.viewCount],
                     forKey: DefaultsKey.renderTarget)
        defaults.set(layerRenderer.device === MTLCreateSystemDefaultDevice(),
                     forKey: DefaultsKey.layerDeviceIsSystemDefault)
    }

    private static var shouldContinue: Bool {
        !rendererStarted.load(ordering: .acquiring) && !Task.isCancelled && ShaderCompilationGate.canCompile
    }

    /// The layer target the renderer will most likely get: the last one a real
    /// LayerRenderer reported, else what ContentStageConfiguration requests on
    /// Apple Vision Pro (layered stereo, HDR float color, 32-bit depth).
    static var predictedTarget: CompositorRenderTarget {
        if let values = UserDefaults.standard.array(forKey: DefaultsKey.renderTarget) as? [Int],
           values.count == 3, values[2] > 0,
           let color = MTLPixelFormat(rawValue: UInt(values[0])),
           let depth = MTLPixelFormat(rawValue: UInt(values[1])) {
            return CompositorRenderTarget(colorFormat: color, depthFormat: depth, viewCount: values[2])
        }
        return CompositorRenderTarget(
            colorFormat: QualityConfig.visionHDRColorEnabled ? .rgba16Float : .bgra8Unorm_srgb,
            depthFormat: .depth32Float,
            viewCount: 2)
    }

    // MARK: - Launch

    /// Start once per process, after AppModel has restored the last scene.
    @MainActor
    static func start(appModel: AppModel) {
        guard !didStart.exchange(true, ordering: .acquiringAndReleasing) else { return }
        #if targetEnvironment(simulator)
        // Simulator builds skip pipeline archives (see PipelineBinaryArchive),
        // so a pre-open compile would only be thrown away.
        return
        #else
        // nil until a renderer has run once; false means the compositor hands
        // the renderer a different MTLDevice object, whose pipelines could not
        // use anything built here — skip the prewarm entirely then.
        let recordedDeviceMatch = UserDefaults.standard.object(forKey: DefaultsKey.layerDeviceIsSystemDefault) as? Bool
        guard recordedDeviceMatch != false, let device = MTLCreateSystemDefaultDevice() else { return }
        let target = predictedTarget
        let deviceKnownToMatch = recordedDeviceMatch == true
        Task.detached(priority: .utility) {
            await run(appModel: appModel, device: device, target: target,
                      deviceKnownToMatch: deviceKnownToMatch)
        }
        #endif
    }

    private static func run(appModel: AppModel, device: MTLDevice,
                            target: CompositorRenderTarget, deviceKnownToMatch: Bool) async {
        // Opening the archive reads it from disk; keep that off the main thread.
        let archive = PipelineBinaryArchive.shared(device: device, purpose: Renderer.pipelineArchivePurpose)
        guard shouldContinue else { return }

        // Read the scene as late as possible: AppModel.init has restored it and
        // published any deferred custom formula by the time this hop runs.
        let (settings, formula, surfaceEffect) = await MainActor.run {
            (appModel.renderSettings.snapshot(),
             appModel.activeEmbeddedFormula,
             appModel.renderSettings.surfaceEffect)
        }
        guard shouldContinue else { return }

        nonisolated(unsafe) let vertexDescriptor = Renderer.buildMetalVertexDescriptor()
        let sampleCount = Renderer.compositorRasterSampleCount

        if settings.shaderBinding == nil, settings.fractalType != .custom {
            let identity = FragmentPipelineIdentity.mainPass(for: settings)
            func warm(_ variant: FragmentPipelineIdentity) {
                let key = variant.cacheKey
                timed("scene pipeline \(key)") {
                    let pipeline = try Renderer.buildSpecializedPipeline(
                        device: device, target: target, rasterSampleCount: sampleCount,
                        mtlVertexDescriptor: vertexDescriptor, identity: variant, archive: archive)
                    prepared.withLock { $0[key] = Prepared(target: target, pipeline: pipeline) }
                    return pipeline
                }
            }
            warm(identity)
            // Persist now: a kill during onboarding should not lose the compile.
            serializeIfStillAlone(archive)

            let convolution = settings.convolutionEffect
            if shouldContinue, convolution.enabled,
               convolution.strength > ConvolutionEffect.activationEpsilon,
               convolution.parsedKernel.isValid {
                if convolution.usesTapList {
                    timed("stereo tap convolution pipeline") {
                        try ConvolutionTapFilter.buildPipeline(device: device, format: target.colorFormat,
                                                               layout: .stereo, archive: archive)
                    }
                } else {
                    timed("stereo convolution pipeline") {
                        try StereoConvolutionFilter.buildPipeline(device: device, format: target.colorFormat,
                                                                  archive: archive)
                    }
                }
                serializeIfStillAlone(archive)
            }
            // Startup still takes priority. Use any remaining quiet launch
            // time to make the first drag a binary archive hit as well.
            if shouldContinue {
                warm(identity.interactive)
                serializeIfStillAlone(archive)
            }
        } else if deviceKnownToMatch, let formula,
                  formula.effectKind == .fractal, !formula.isBundledConstructionPrimitive {
            // CustomShaderSession keeps the first device it sees; warm it only
            // once a previous launch confirmed the compositor uses this device.
            let clock = ContinuousClock()
            let began = clock.now
            do {
                try await Renderer.customShaderSession.prewarm(
                    formula, surfaceEffect: surfaceEffect, device: device
                ) { library, _ in
                    guard shouldContinue else { throw CancellationError() }
                    return try Renderer.buildSpecializedPipeline(
                        device: device, target: target, rasterSampleCount: sampleCount,
                        mtlVertexDescriptor: vertexDescriptor, identity: nil,
                        library: library, archive: archive)
                }
                print("🔥 [Prewarm] Custom formula '\(formula.name)' ready in \(began.duration(to: clock.now))")
            } catch {
                print("🔥 [Prewarm] Custom formula '\(formula.name)' not prewarmed: \(error)")
            }
            serializeIfStillAlone(archive)
        }
    }

    /// Once a renderer exists, its own delayed serialize flushes the same
    /// shared archive; a write here would only hold the archive lock (disk I/O)
    /// while the renderer's first pipeline waits on it.
    private static func serializeIfStillAlone(_ archive: PipelineBinaryArchive?) {
        guard shouldContinue else { return }
        archive?.serializeIfDirty()
    }

    private static func timed(_ what: String, _ build: () throws -> MTLRenderPipelineState) {
        guard shouldContinue else { return }
        let clock = ContinuousClock()
        let began = clock.now
        do {
            _ = try build()
            print("🔥 [Prewarm] Compiled \(what) in \(began.duration(to: clock.now))")
        } catch is ShaderCompilationGate.Deferred {
            // The active renderer prepares this on demand once idle.
            return
        } catch {
            print("🔥 [Prewarm] Failed to compile \(what): \(error)")
        }
    }
}
#endif
