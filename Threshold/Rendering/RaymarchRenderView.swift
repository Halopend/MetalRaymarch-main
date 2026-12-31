#if os(macOS) || os(iOS)
@preconcurrency import Metal
@preconcurrency import MetalKit
import ModelIO
import QuartzCore
import Synchronization
import SwiftUI
import simd
import os
#if os(macOS)
import AppKit
#endif

/// Native shells share construction and handler installation; drawable/input
/// acquisition and platform event handling remain in their coordinators.
@MainActor
private func configureViewport(_ view: MTKView, appModel: AppModel,
                               inputController: ViewportInputAccumulator,
                               ownerID: ObjectIdentifier, renderer: inout ViewportRenderer?) {
    // Take ownership before touching any renderer-facing app state, so
    // the outgoing coordinator's deferred teardown can tell that this
    // state is no longer its to clear.
    appModel.viewportCoordinatorID = ownerID
    appModel.rendererStartupWarmupComplete = false
    guard let device = view.device,
          let metalLayer = view.layer as? CAMetalLayer else { return }
    metalLayer.device = device
    metalLayer.pixelFormat = view.colorPixelFormat
    metalLayer.framebufferOnly = !ViewportRenderer.metalFXDirectOutput
    if view.drawableSize.width > 1, view.drawableSize.height > 1 {
        metalLayer.drawableSize = view.drawableSize
    }
    // Ask the compositor for EDR; actual headroom is read per frame in
    // draw(in:) and fed to the shader's display mapping.
    #if os(iOS)
    metalLayer.colorspace = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)
    #endif
    metalLayer.wantsExtendedDynamicRangeContent = true
    renderer = ViewportRenderer(device: device,
                                appModel: appModel,
                                inputController: inputController,
                                metalLayer: metalLayer,
                                colorPixelFormat: view.colorPixelFormat,
                                depthPixelFormat: view.depthStencilPixelFormat,
                                clearColor: view.clearColor)
    renderer?.drawableSizeDidChange(view.drawableSize)
    // Warmup completes when the generic pipeline has compiled (off the
    // main thread). Until then the root shows a "compiling shaders"
    // state instead of a frozen app.
    renderer?.genericPipelineSlot.setOnReady { [appModel] in
        appModel.markViewportStartupComplete(ownerID: ownerID)
    }
    // Compile + activate runtime `.threshfx` formulas on Mac/iPad (was
    // visionOS-only). Binding here triggers the handler's didSet, which
    // re-activates any formula loaded before the view existed.
    if let renderer {
        appModel.prepareSurfaceEffectHandler = renderer.surfaceEffectPreparer(renderSettings: appModel.renderSettings)
        appModel.activateEmbeddedFormulaHandler = renderer.embeddedFormulaActivator(renderSettings: appModel.renderSettings)
        appModel.forceShaderRecompileHandler = renderer.shaderRecompiler(appModel: appModel)
        // Browse-tab prewarm: compile custom formulas into the SAME
        // compiler cache the activator installs from, so tapping a
        // prewarmed scene skips the ~10–40 s compile.
        appModel.warmCustomFormulaLibraryHandler = renderer.customFormulaPrecompiler(renderSettings: appModel.renderSettings)
    }
    appModel.viewportCommandHandler = { [weak inputController] command in
        switch command {
        case .resetViewport: inputController?.requestReset()
        case .toggleRadialMenu, .dismissRadialMenu, .openAnimationEditor,
             .centerViewport, .toggleAnimationPlayback, .selectRoute: break
        }
    }
}

// MARK: - Native pipeline adapter for shared custom-shader activation

extension CustomShaderSession {
    @discardableResult
    func activate(_ formula: EmbeddedFormula?, surfaceEffect: SurfaceEffectConfig = .standard,
                  device: MTLDevice, builder: ViewportSpecializedPipelineBuilder,
                  force: Bool = false) async throws -> SceneShaderBinding? {
        try await prepare(formula, surfaceEffect: surfaceEffect, device: device, force: force) {
            try await builder.prepareGeneric(library: $0, hash: $1)
        }.binding
    }

    func prewarm(_ formula: EmbeddedFormula, surfaceEffect: SurfaceEffectConfig = .standard,
                 device: MTLDevice, builder: ViewportSpecializedPipelineBuilder) async throws {
        try await prewarm(formula, surfaceEffect: surfaceEffect, device: device) {
            try await builder.prepareGeneric(library: $0, hash: $1)
        }
    }

    func forceRecompile(formula: EmbeddedFormula?,
                        device: MTLDevice,
                        cache: ViewportSpecializedPipelineCache,
                        builder: ViewportSpecializedPipelineBuilder,
                        renderSettings: RenderSettings) async -> String {
        cache.evict(prefix: "")                       // drop ALL specialized pipelines
        builder.literalCache.evict(prefix: "")
        await compiler(for: device).evictAll()  // force a true source recompile

        guard formula != nil || renderSettings.surfaceEffect.needsCustomLibrary else {
            return String(localized: "Cleared the pipeline cache — rebuilding on next frames.")
        }
        do {
            if let prepared = try await activate(formula, surfaceEffect: renderSettings.surfaceEffect, device: device, builder: builder, force: true) {
                renderSettings.registerPreparedShader(prepared, for: formula)
            }
            let recompiledName = formula?.name ?? renderSettings.surfaceEffect.effect?.name ?? String(localized: "Surface")
            return String(localized: "Recompiled '\(recompiledName)' and cleared the pipeline cache.")
        } catch {
            let failedName = formula?.name ?? String(localized: "Surface")
            return "⚠️ " + String(localized: "Recompile of '\(failedName)' failed: \(error.localizedDescription)")
        }
    }
}


#if os(macOS)

struct ThresholdMacRenderView: NSViewRepresentable {
    let appModel: AppModel
    let allowsPointerRadialPassthrough: Bool

    func makeCoordinator() -> Coordinator {
        Coordinator(appModel: appModel)
    }

    func makeNSView(context: Context) -> MTKView {
        let device = MTLCreateSystemDefaultDevice()
        let view = ThresholdMacInteractiveView(frame: .zero, device: device)
        // Extended-range surface: float pixels + extended linear sRGB keep the
        // shader's working space (linear, sRGB primaries) but remove the [0,1]
        // encode clamp, so graded highlights above SDR white reach the display's
        // EDR headroom. SDR displays simply show values clamped at headroom 1.
        view.colorPixelFormat = .rgba16Float
        view.colorspace = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)
        view.depthStencilPixelFormat = .depth32Float
        view.clearColor = MTLClearColor(red: 0.005, green: 0.006, blue: 0.008, alpha: 1.0)
        view.clearDepth = 1.0
        view.preferredFramesPerSecond = 120  // allow ProMotion; also gives finer vsync steps under load instead of the 60→30 cliff
        view.enableSetNeedsDisplay = false
        view.isPaused = false
        view.framebufferOnly = !ViewportRenderer.metalFXDirectOutput
        view.autoResizeDrawable = true
        view.inputSink = context.coordinator.inputAccumulator
        view.shouldAcceptViewportInput = { [weak appModel] in
            appModel?.inputOwnershipStore.canConsumeViewportInput(
                allowsPointerRadialPassthrough: allowsPointerRadialPassthrough
            ) ?? false
        }
        view.delegate = context.coordinator
        context.coordinator.configure(view)
        return view
    }

    func updateNSView(_ nsView: MTKView, context: Context) {
        context.coordinator.appModel = appModel
        (nsView as? ThresholdMacInteractiveView)?.inputSink = context.coordinator.inputAccumulator
        (nsView as? ThresholdMacInteractiveView)?.shouldAcceptViewportInput = { [weak appModel] in
            appModel?.inputOwnershipStore.canConsumeViewportInput(
                allowsPointerRadialPassthrough: allowsPointerRadialPassthrough
            ) ?? false
        }
    }

    static func dismantleNSView(_ nsView: MTKView, coordinator: Coordinator) {
        nsView.delegate = nil
        (nsView as? ThresholdMacInteractiveView)?.inputSink = nil
        coordinator.tearDown()
    }

    final class Coordinator: NSObject, MTKViewDelegate {
        var appModel: AppModel
        let inputAccumulator = ViewportInputAccumulator()
        private var renderer: ViewportRenderer?

        init(appModel: AppModel) {
            self.appModel = appModel
            super.init()
        }

        @MainActor
        func configure(_ view: MTKView) {
            configureViewport(view, appModel: appModel, inputController: inputAccumulator,
                              ownerID: ObjectIdentifier(self), renderer: &renderer)
        }

        func tearDown() {
            inputAccumulator.setFocus(false)
            renderer = nil
            Task { @MainActor [appModel, ownerID = ObjectIdentifier(self)] in
                appModel.clearViewportRendererHandlers(ownerID: ownerID)
            }
        }

        func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
            renderer?.drawableSizeDidChange(size)
        }

        func draw(in view: MTKView) {
            // Nothing of the scene shows behind the step by step page.
            if FormulaStepsMode.shared.isOn, !FormulaStepsMode.shared.isInScene { return }
            // EDR headroom is a live display property (it ramps with screen
            // brightness and ambient conditions) — sample it every frame so the
            // shader's display mapping tracks what the compositor can show.
            renderer?.displayEDRHeadroom = Float(
                (view.window?.screen ?? NSScreen.main)?
                    .maximumExtendedDynamicRangeColorComponentValue ?? 1.0)
            let refreshRate = (view.window?.screen ?? NSScreen.main)?.maximumFramesPerSecond ?? 60
            renderer?.displayRefreshInterval = 1.0 / Double(max(refreshRate, 1))
            renderer?.isLiveResizing = view.inLiveResize
            renderer?.draw(appModel: appModel)
        }

    }
}
#endif


#if os(iOS) || os(macOS)
/// Keeps `CAMetalLayer.nextDrawable()` off the UI thread.
///
/// MetalKit invokes the view delegate from the main run loop. Even with an
/// in-flight command-buffer gate, `nextDrawable()` can wait for the compositor
/// to recycle a presented surface. Doing that wait inline prevents SwiftUI from
/// processing control touches. This provider keeps at most one drawable ready
/// on a private queue; the render callback either takes it immediately or skips
/// the frame while a request is pending.
private final class NonBlockingDrawableProvider: @unchecked Sendable {
    private weak var layer: CAMetalLayer?
    private let requestQueue = DispatchQueue(
        label: "com.puppypower.Threshold.drawable-provider",
        qos: .userInteractive,
        autoreleaseFrequency: .workItem
    )
    private let lock = NSLock()
    private var readyDrawable: CAMetalDrawable?
    private var wantsDrawable = true
    private var requestInFlight = false

    init(layer: CAMetalLayer) {
        self.layer = layer
    }

    /// Drop the prefetched drawable, returning it to the layer's pool.
    func discardReady() {
        lock.lock()
        readyDrawable = nil
        // The caller is about to ask the layer itself: a drawable still being
        // fetched goes back to the pool too.
        wantsDrawable = false
        lock.unlock()
    }

    /// A prefetched drawable of another size (the layer was resized after it
    /// was acquired) is dropped, and its replacement requested at once.
    func takeOrRequest(width: Int, height: Int) -> CAMetalDrawable? {
        lock.lock()
        if let ready = readyDrawable, ready.texture.width != width || ready.texture.height != height {
            readyDrawable = nil
        }
        wantsDrawable = true
        let taken = readyDrawable
        readyDrawable = nil
        let shouldRequest = !requestInFlight
        requestInFlight = true
        lock.unlock()

        if shouldRequest {
            requestQueue.async { [weak self] in
                guard let self else { return }
                let drawable = self.layer?.nextDrawable()
                self.lock.lock()
                if self.wantsDrawable { self.readyDrawable = drawable }
                self.requestInFlight = false
                self.lock.unlock()
            }
        }

        return taken
    }
}
#endif

/// Owns the asynchronously compiled generic (unspecialized) `fragmentShaderMono`
/// pipeline. On a cold GPU shader cache that single compile takes several
/// seconds on iPad; building it inside `ViewportRenderer.init` — which runs on
/// the main thread from `makeUIView`/`makeNSView` — froze the entire UI on first
/// launch with no feedback. The slot is `@unchecked Sendable` (all state behind
/// `lock`) so the background build closure can capture it without dragging the
/// non-Sendable renderer along. `current` is `nil` until the build lands; the
/// renderer skips frames until then and `onReady` flips the app's warmup flag.
final class ViewportGenericPipelineSlot: @unchecked Sendable {
    private let lock = NSLock()
    private var pipeline: MTLRenderPipelineState?
    private var blitPipeline: MTLRenderPipelineState?
    private var motionPipeline: MTLRenderPipelineState?
    private var onReady: (@MainActor () -> Void)?

    var current: MTLRenderPipelineState? {
        lock.lock(); defer { lock.unlock() }
        return pipeline
    }

    var blit: MTLRenderPipelineState? {
        lock.lock(); defer { lock.unlock() }
        return blitPipeline
    }

    var motion: MTLRenderPipelineState? {
        lock.lock(); defer { lock.unlock() }
        return motionPipeline
    }

    /// Install the readiness callback. Fires immediately (on the main actor)
    /// when the pipeline already exists, so there is no set-after-publish race.
    func setOnReady(_ handler: (@MainActor () -> Void)?) {
        lock.lock()
        onReady = handler
        let ready = pipeline != nil
        lock.unlock()
        if ready, let handler { Task { @MainActor in handler() } }
    }

    func publish(_ built: MTLRenderPipelineState,
                 blit: MTLRenderPipelineState? = nil,
                 motion: MTLRenderPipelineState? = nil) {
        lock.lock()
        pipeline = built
        blitPipeline = blit
        motionPipeline = motion
        let handler = onReady
        lock.unlock()
        if let handler { Task { @MainActor in handler() } }
    }

    /// Blocking wait for headless/benchmark callers that render synchronously
    /// right after construction. Never used on the interactive draw path.
    func waitForPipeline(timeout: TimeInterval) -> MTLRenderPipelineState? {
        let deadline = CACurrentMediaTime() + timeout
        while CACurrentMediaTime() < deadline {
            if let ready = current { return ready }
            Thread.sleep(forTimeInterval: 0.01)
        }
        return current
    }
}

final class ViewportRenderer {
    private enum SetupError: Error {
        case badVertexDescriptor
        case metalLibraryUnavailable
    }

    private struct CachedMeshBinding {
        let bufferIndex: Int
        let buffer: MTLBuffer
        let offset: Int
    }

    /// Mirrors MacMotionParams in MotionVectors.h.
    struct ViewportMotionParams {
        var currentInvViewProj = matrix_identity_float4x4
        var currentViewProjNoJitter = matrix_identity_float4x4
        var previousViewProjNoJitter = matrix_identity_float4x4
    }

    /// The first radial repeat moves its contents even when the eye is still.
    /// Use the packed phase, including any audio offsets, just as Metal does.
    enum RepeatMotion {
        case inactive
        case active(SpaceWarpOp, canReproject: Bool)

        init(_ settings: RenderSettingsSnapshot) {
            let drivers = settings.shaderParameterDrivers
            guard let slot = drivers.animatedRepeatSlot,
                  drivers.packedWarpSlots[slot]?.index == 0, settings.spaceWarpStack.count > 0
            else { self = .inactive; return }
            let op = settings.spaceWarpStack.ops.0
            let fullRepeat = op.type == SpaceWarpKind.spiralRepeat.rawValue ||
                (op.type == SpaceWarpKind.scaleRepeat.rawValue && op.strength >= 1)
            let canReproject = fullRepeat && op.groupControl == 0 &&
                settings.sphericalInversionMode == .off &&
                (!settings.sphereProjectionEnabled || settings.sphereProjectionBlend <= 0) &&
                settings.shaderBinding == nil && !settings.hasScenePrimitives
            self = .active(op, canReproject: canReproject)
        }

        /// Map a current point to the same folded coordinates last frame.
        /// Advancing the phase grows the copy and turns it by the negative
        /// angle in warpSpiralRepeat, so reprojection applies the inverse.
        func previousFromCurrent(_ previous: Self) -> simd_double4x4? {
            if case .inactive = self, case .inactive = previous { return matrix_identity_double4x4 }
            guard case let .active(now, canReproject) = self,
                  case let .active(old, couldReproject) = previous, canReproject == couldReproject,
                  now.type == old.type, now.p1 == old.p1, now.strength == old.strength,
                  now.axisX == old.axisX, now.axisY == old.axisY, now.axisZ == old.axisZ
            else { return nil }
            // A paused repeat needs only ordinary camera motion, even for
            // nonlinear warps whose phase changes would invalidate history.
            if now.p2 == old.p2 { return matrix_identity_double4x4 }
            guard canReproject else { return nil }
            let delta = Double(now.p2) - Double(old.p2)
            let cycles = delta - delta.rounded()
            let scale = exp(-cycles * Double(now.p1))
            let size = simd_double4x4(diagonal: SIMD4(scale, scale, scale, 1))
            guard now.type == SpaceWarpKind.spiralRepeat.rawValue else { return size }
            // The packed length is the initial radius.
            let axis = simd_normalize(SIMD3<Double>(Double(now.axisX), Double(now.axisY), Double(now.axisZ)))
            let turn = cycles * Double(now.strength) * .pi / 180
            return simd_double4x4(simd_quatd(angle: turn, axis: axis)) * size
        }
    }

    /// Reconstruct depth in the current eye frame. Inverting P·MV in Float
    /// loses the near-plane offset when zoom and translation are large.
    /// Cancel those transforms in Double once per frame, leaving the GPU
    /// only the relative motion between frames.
    struct MotionProjection {
        private var previousViewProjection: simd_double4x4?
        private var previousRepeat: RepeatMotion = .inactive
        private(set) var params = ViewportMotionParams()

        mutating func reset() {
            previousViewProjection = nil
        }

        /// True when the warp changed in a way a single matrix cannot track.
        @discardableResult
        mutating func update(projection: simd_float4x4, jitteredProjection: simd_float4x4,
                             modelView: simd_float4x4, repeatMotion: RepeatMotion = .inactive) -> Bool {
            func double(_ m: simd_float4x4) -> simd_double4x4 {
                simd_double4x4(SIMD4<Double>(m.columns.0), SIMD4<Double>(m.columns.1),
                               SIMD4<Double>(m.columns.2), SIMD4<Double>(m.columns.3))
            }
            let view = double(modelView)
            params.currentInvViewProj = jitteredProjection.inverse
            params.currentViewProjNoJitter = projection
            let transform = repeatMotion.previousFromCurrent(previousRepeat)
            let resetHistory = previousViewProjection != nil && transform == nil
            if let previousViewProjection, let transform {
                let relative = previousViewProjection * transform * view.inverse
                params.previousViewProjNoJitter = simd_float4x4(
                    SIMD4<Float>(relative.columns.0), SIMD4<Float>(relative.columns.1),
                    SIMD4<Float>(relative.columns.2), SIMD4<Float>(relative.columns.3))
            } else {
                params.previousViewProjNoJitter = projection
            }
            previousViewProjection = double(projection) * view
            previousRepeat = repeatMotion
            return resetHistory
        }
    }

    private struct TemporalInvalidationKey: Equatable {
        let fractalType: Int32
        let fractalIterations: Int
        let maxRaySteps: Int
        let minDistance: Int32
        let fractalScale: Int32
        let foldingLimit: Int32
        let sphereRadius: Int32
        let colorIterations: Int32
        let sphericalInversionMode: Int32
        let sphericalInversionRadius: Int32
        let sphereProjectionEnabled: Bool
        let sphereProjectionBlend: Int32
        let sphereProjectionRadius: Int32
        let safetyBubbleEnabled: Bool
        let safetyBubbleRadius: Int32
        let safetyBubbleShape: Int32
        let safetyBubbleFadeEnabled: Bool
        let safetyBubbleFadeWidth: Int32
        let safetyBubbleStrength: Int32
        let formulaParams: SIMD16<Int32>

        init(settings: RenderSettingsSnapshot) {
            fractalType = settings.fractalType.rawValue
            fractalIterations = settings.fractalIterations
            maxRaySteps = settings.maxRaySteps
            minDistance = Self.quantize(settings.minDistance)
            fractalScale = Self.quantize(settings.fractalScale)
            foldingLimit = Self.quantize(settings.foldingLimit)
            sphereRadius = Self.quantize(settings.sphereRadius)
            colorIterations = Self.quantize(settings.colorIterations)
            sphericalInversionMode = settings.sphericalInversionMode.rawValue
            sphericalInversionRadius = Self.quantize(settings.sphericalInversionRadius)
            sphereProjectionEnabled = settings.sphereProjectionEnabled
            sphereProjectionBlend = Self.quantize(settings.sphereProjectionBlend)
            sphereProjectionRadius = Self.quantize(settings.sphereProjectionRadius)
            safetyBubbleEnabled = settings.safetyBubbleEnabled
            safetyBubbleRadius = Self.quantize(settings.safetyBubbleRadius)
            safetyBubbleShape = Self.quantize(settings.safetyBubbleShape)
            safetyBubbleFadeEnabled = settings.safetyBubbleFadeEnabled
            safetyBubbleFadeWidth = Self.quantize(settings.safetyBubbleFadeWidth)
            safetyBubbleStrength = Self.quantize(settings.safetyBubbleStrength)
            formulaParams = SIMD16<Int32>(
                Self.quantize(FormulaCatalog.getParam(settings.formulaParams, index: 0)),
                Self.quantize(FormulaCatalog.getParam(settings.formulaParams, index: 1)),
                Self.quantize(FormulaCatalog.getParam(settings.formulaParams, index: 2)),
                Self.quantize(FormulaCatalog.getParam(settings.formulaParams, index: 3)),
                Self.quantize(FormulaCatalog.getParam(settings.formulaParams, index: 4)),
                Self.quantize(FormulaCatalog.getParam(settings.formulaParams, index: 5)),
                Self.quantize(FormulaCatalog.getParam(settings.formulaParams, index: 6)),
                Self.quantize(FormulaCatalog.getParam(settings.formulaParams, index: 7)),
                Self.quantize(FormulaCatalog.getParam(settings.formulaParams, index: 8)),
                Self.quantize(FormulaCatalog.getParam(settings.formulaParams, index: 9)),
                Self.quantize(FormulaCatalog.getParam(settings.formulaParams, index: 10)),
                Self.quantize(FormulaCatalog.getParam(settings.formulaParams, index: 11)),
                Self.quantize(FormulaCatalog.getParam(settings.formulaParams, index: 12)),
                Self.quantize(FormulaCatalog.getParam(settings.formulaParams, index: 13)),
                Self.quantize(FormulaCatalog.getParam(settings.formulaParams, index: 14)),
                Self.quantize(FormulaCatalog.getParam(settings.formulaParams, index: 15))
            )
        }

        /// Same formula, iteration budget and on/off switches: the history can
        /// carry across a change of the continuous values alone.
        func sameStructure(as other: Self) -> Bool {
            fractalType == other.fractalType && fractalIterations == other.fractalIterations
                && maxRaySteps == other.maxRaySteps
                && sphericalInversionMode == other.sphericalInversionMode
                && sphereProjectionEnabled == other.sphereProjectionEnabled
                && safetyBubbleEnabled == other.safetyBubbleEnabled
                && safetyBubbleFadeEnabled == other.safetyBubbleFadeEnabled
        }

        /// The largest change of any continuous value from `other`, relative to
        /// that value's size (and to 1 for values smaller than 1).
        func drift(from other: Self) -> Float {
            var continuous: [(Int32, Int32)] = [
                (minDistance, other.minDistance), (fractalScale, other.fractalScale),
                (foldingLimit, other.foldingLimit), (sphereRadius, other.sphereRadius),
                (colorIterations, other.colorIterations),
                (sphericalInversionRadius, other.sphericalInversionRadius),
                (sphereProjectionBlend, other.sphereProjectionBlend),
                (sphereProjectionRadius, other.sphereProjectionRadius),
                (safetyBubbleRadius, other.safetyBubbleRadius), (safetyBubbleShape, other.safetyBubbleShape),
                (safetyBubbleFadeWidth, other.safetyBubbleFadeWidth),
                (safetyBubbleStrength, other.safetyBubbleStrength),
            ]
            for i in 0..<16 { continuous.append((formulaParams[i], other.formulaParams[i])) }
            var largest: Float = 0
            for (now, then) in continuous where now != then {
                let change = Float(abs(Int64(now) - Int64(then)))
                largest = max(largest, change / max(Float(abs(then)), 1_000))
            }
            return largest
        }

        // 1000x (0.001 precision) matches `RenderSettings.geometrySettleThreshold`
        // — the app's own definition of "close enough to be visually stable".
        // The previous 10_000x (0.0001) was 10x finer than that, so a value
        // asymptotically easing/spring-damping toward its target kept registering
        // as "changed" for many frames after the app itself considered it settled,
        // forcing a full MetalFX temporal-history reset every one of those frames
        // and keeping the upscaled image soft far longer than necessary.
        private static func quantize(_ value: Float) -> Int32 {
            Int32(clamping: Int((value * 1_000).rounded()))
        }
    }

    /// Benchmark-only shading-ablation mode routed into `uniforms.benchAblate`
    /// (>=10 activates fragmentMain's benchAblate branches). Always 0 outside a
    /// THRESHOLD_BENCHMARK run, so shipping behavior is untouched. The env value
    /// is the launch default; plan-mode benchmark jobs may retarget it between
    /// jobs (MacBenchmarkHarness) — a racy-by-design gate like the other
    /// benchmark toggles (main-actor write, render-thread read, measurement-only).
    static let benchAblateModeEnvDefault: UInt32 = {
        guard BenchmarkMode.isActive,
              let v = ProcessInfo.processInfo.environment["THRESHOLD_BENCHMARK_ABLATE"],
              let n = UInt32(v), n >= 10 else { return 0 }
        return n
    }()
    nonisolated(unsafe) static var benchAblateMode: UInt32 = benchAblateModeEnvDefault

    /// Benchmark-only device-parity anchor (THRESHOLD_BENCHMARK_DEVICE_PARITY=1):
    /// bake FC_QUALITY_MODE, FC_SHADOW_ITERATIONS and FC_HAS_HANDFIELD into the
    /// Mac specialized pipeline with the visionOS rule (`FragmentPipelineIdentity`),
    /// so a Mac launch measures the shadow/AO tier and DE tail Vision Pro actually
    /// compiles. The harness also applies the visionOS safety-bubble default.
    /// Always false outside a THRESHOLD_BENCHMARK run, so no shipped image changes.
    /// Benchmark-only A/B lever: THRESHOLD_BENCHMARK_FC_SKIP=warpMask,scenePrimitives,bubbleSphere,smartAdvance
    /// leaves the named function constants undefined (their runtime path) so each
    /// specialization can be measured alone on one binary. Empty outside a benchmark.
    private static let benchSkippedConstants: Set<String> = BenchmarkMode.isActive
        ? Set((ProcessInfo.processInfo.environment["THRESHOLD_BENCHMARK_FC_SKIP"] ?? "")
            .split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) })
        : []
    static func benchSkipsConstant(_ name: String) -> Bool { benchSkippedConstants.contains(name) }
    static let benchBakesConeCoverageAA: Bool = BenchmarkMode.isActive
        && ProcessInfo.processInfo.environment["THRESHOLD_BENCHMARK_FC_BAKE"] == "coneCoverageAA"

    /// Benchmark-only (THRESHOLD_BENCHMARK_HAND=1, with device parity): one
    /// synthetic tracked palm 0.45 m in front of the camera, so the hand-field
    /// DE tail and its normal-path gate can be measured without ARKit.
    static let benchSyntheticHand: Bool = BenchmarkMode.isActive
        && ProcessInfo.processInfo.environment["THRESHOLD_BENCHMARK_HAND"] == "1"

    private static func benchHandField(settings: RenderSettingsSnapshot,
                                       inverseModelView: matrix_float4x4,
                                       effectiveScale: Float) -> HandFieldParams {
        var hand = HandFieldParams.off
        guard settings.handAttractionEnabled else { return hand }
        hand.enabled = 1
        hand.radius = settings.handAttractionRadius / max(effectiveScale, 0.001)
        hand.strength = settings.handAttractionStrength
        hand.pocketEnabled = settings.handAttractionPocketEnabled ? 1 : 0
        hand.shape = SIMD4<Float>(settings.handAttractionBallScale, settings.handAttractionSoftness,
                                  settings.handAttractionPocketSize, settings.handAttractionPocketSoftness)
        let palm = inverseModelView * SIMD4<Float>(0.15, -0.2, -0.45, 1)
        hand.leftHand = SIMD4<Float>(palm.x, palm.y, palm.z, 1)
        return hand
    }

    static let benchDeviceParity: Bool = BenchmarkMode.isActive
        && ProcessInfo.processInfo.environment["THRESHOLD_BENCHMARK_DEVICE_PARITY"] == "1"

    private static let alignedUniformsSize = (MemoryLayout<UniformsArray>.size + 0xFF) & -0x100
    private static let maxBuffersInFlight = 2
    /// Harness switch for frame interpolation: `THRESHOLD_FI_LOG=1` prints a
    /// line of counts each second.
    private static let fiLog = ProcessInfo.processInfo.environment["THRESHOLD_FI_LOG"] == "1"
    /// On iPhone and iPad the governor pauses interpolation where it would
    /// show too few more frames; on a 60 Hz screen it would halve the real
    /// ones. On the Mac that is off for now, so it can be judged on any
    /// scene. `THRESHOLD_FI_GOVERNOR=1` or `=0` picks either. Its pacing (how
    /// many refreshes a pair spans) is used both ways.
    private static let fiGovernorStandsDown: Bool = {
        if let choice = ProcessInfo.processInfo.environment["THRESHOLD_FI_GOVERNOR"] { return choice == "1" }
        #if os(iOS)
        return true
        #else
        return false
        #endif
    }()
    // The viewport camera's projection; frame interpolation is told the same.
    private static let projectionFovY: Float = .pi / 3
    private static let projectionNearZ: Float = 0.01
    private static let projectionFarZ: Float = 500.0
    private static let defaultTargetPosition = SIMD3<Float>(0.1, 0.1, 0.1)
    private static let minDetailScale: Float = 0.05
    /// Experiment (`THRESHOLD_MFX_DIRECT=1`, macOS): the temporal scaler writes
    /// the drawable itself when nothing filters the image afterwards, saving
    /// the full-resolution copy. Needs a drawable that is not framebuffer-only.
    static let metalFXDirectOutput: Bool = {
        #if os(macOS)
        ProcessInfo.processInfo.environment["THRESHOLD_MFX_DIRECT"] == "1"
        #else
        false
        #endif
    }()
    private var loggedMetalFXDirect: Bool?
    /// Temporal upscaling runs on the Mac, iPhone and iPad alike. iPads once
    /// failed the scaler's history allocation (`mach_vm_allocate` error 0x4)
    /// with four configurations pooled; iOS now keeps one and checks free
    /// memory first (ViewportTemporalUpscaler), taking the spatial scaler
    /// when there is too little. `-ThresholdDisableTemporalUpscaling YES`
    /// forces the spatial path.
    private static let temporalUpscalingEnabled =
        !UserDefaults.standard.bool(forKey: "ThresholdDisableTemporalUpscaling")
    /// Depth clamp (`MTLDepthClipMode.clamp`) is unsupported by the Simulator's
    /// Metal implementation, and Metal has no runtime query for it — so calling
    /// `setDepthClipMode(.clamp)` there trips
    /// `MTLValidateFeatureSupport: 'Depth Clip Mode is not supported on this
    /// device'` and aborts the process the moment API validation is on, which is
    /// Xcode's Debug default. screenshotVertexShader clamps the proxy's far
    /// depth before rasterization so zoomed-in scenes still cover the screen
    /// without this API. Real devices also keep the hardware clamp.
    private static let supportsDepthClamp: Bool = {
        #if targetEnvironment(simulator)
        false
        #else
        true
        #endif
    }()
    private static let maxDetailScale = RenderSettings.infiniteZoomMaxScale
    private static let mouseRotationSpeed: Float = 0.006
    private static let mousePanSpeed: Float = 0.003
    private static let scrollZoomSpeed: Float = 0.035
    /// How fast a zoom toward a surface catches up with the fingers, per second.
    private static let surfaceZoomRate: Float = 10
    /// The share of a zoom toward a surface that is left to coast once the fingers stop, and how fast the coast
    /// dies away, per second: about a second of slowing travel.
    private static let surfaceZoomCoast: Float = 0.35
    private static let surfaceZoomCoastRate: Float = 3
    /// A zoom inward faster than this, in natural-log units a second, pushes through the surface instead of
    /// stopping in front of it. The view then travels this many times the distance to the surface a second.
    private static let surfacePushRate: Float = 5
    private static let surfacePushSpeed: Float = 3

    private let device: MTLDevice
    private let metalLayer: CAMetalLayer
    #if os(iOS)
    var isViewportCovered = false
    private var startupThrottleEnded = false
    private var startupThrottleStart: CFTimeInterval?
    /// Latest frame's completion time and unsmoothed GPU duration.
    private let startupGPU = OSAllocatedUnfairLock<(completed: CFTimeInterval, seconds: Double)>(initialState: (0, 0))
    #endif
    /// True while the window is being drag-resized; set by the Mac view.
    var isLiveResizing = false
    /// The loading screen is waiting for pipelines.
    var isLoadingScreenVisible = false
    #if os(iOS) || os(macOS)
    private let drawableProvider: NonBlockingDrawableProvider
    #endif
    private let commandQueue: MTLCommandQueue
    /// Generic pipeline, compiled off the main thread after init (see
    /// `ViewportGenericPipelineSlot`). Specialized variants layer on top once
    /// this exists; until then `draw` skips frames.
    let genericPipelineSlot = ViewportGenericPipelineSlot()
    private static let genericPipelineQueue = DispatchQueue(
        label: "com.puppypower.Threshold.viewport-generic-pipeline",
        qos: .userInitiated
    )
    private let depthState: MTLDepthStencilState
    private let depthPixelFormat: MTLPixelFormat
    private let colorPixelFormat: MTLPixelFormat
    private let engineTrial = EngineTrialDriver()
    /// The verified engine, while it draws this frame's scene pass.
    private var trialEngine: EngineTrial?

    /// Display EDR headroom in SDR-white units, stamped by the view delegate
    /// each frame (NSScreen/UIScreen current value; 1 = SDR). Forwarded to the
    /// shader's display mapping only when this renderer targets a float
    /// extended-range surface — SDR (8-bit) and benchmark renderers stay
    /// pinned at 1 so captures remain display-independent.
    var displayEDRHeadroom: Float = 1.0
    /// The display's refresh period, stamped by the view delegate; frame
    /// interpolation paces its frames on it.
    var displayRefreshInterval: CFTimeInterval = 1.0 / 60.0
    private let vertexDescriptor: MTLVertexDescriptor
    private let specializedPipelineCache = ViewportSpecializedPipelineCache()
    private let specializedPipelineBuilder: ViewportSpecializedPipelineBuilder
    /// Holds the active runtime-compiled custom (`.threshfx`) library + hash.
    /// Read on the render thread, written by the activation handler; guarded.
    private let customShaderBox = CustomShaderSession()
    private let spatialUpscaler: ViewportSpatialUpscaler
    private let temporalUpscaler: ViewportTemporalUpscaler
    private let frameInterpolator: ViewportFrameInterpolator
    /// A finished image waiting for a drawable; see `flushPendingPresent`.
    private struct PendingPresent {
        let image: MTLTexture
        let generated: Bool
        /// Shown beside a generated one: an unpaired frame is not held back.
        let isPaired: Bool
        /// How long the image before this one stays up first.
        let hold: CFTimeInterval
        /// Set once the GPU has finished the image.
        let isReady: OSAllocatedUnfairLock<Bool>
    }
    private var pendingPresents: [PendingPresent] = []
    /// Rendered frames with an image still waiting.
    private var pendingFrames: Int { pendingPresents.count { !$0.generated } }
    /// Motion vectors on the paths without the temporal upscaler, which owns its own.
    private var interpolationMotionTexture: MTLTexture?
    /// The next frame shows something else than the last one (another formula,
    /// a view reset): nothing lies between them.
    private var interpolationCut = false
    /// The system asked for memory back while interpolating. Stays off until
    /// the person turns the feature off and on again.
    private var interpolationMemoryDenied = false
    /// GPU time per command buffer, without the time it queued behind the one
    /// before it. `gpuEndTime - gpuStartTime` includes that wait whenever two
    /// buffers are in flight, and read 55 ms for 24 ms of work.
    private struct GPUBusyTimes {
        var lastEnd: CFTimeInterval = 0
        /// The frame itself: raymarch, upscale and resolve. Smoothed.
        var sceneMs = 0.0
        /// Generating the in-between frame, and copying the pair to drawables.
        var interpolateMs = 0.0
        var presentMs = 0.0
        /// The display pixels those two were measured at: the cost follows them.
        var measuredPixels = 0

        mutating func busyMs(_ buffer: MTLCommandBuffer) -> Double? {
            let end = buffer.gpuEndTime
            let start = max(buffer.gpuStartTime, lastEnd)
            guard buffer.status == .completed, end > 0 else { return nil }
            lastEnd = max(lastEnd, end)
            return end > start ? (end - start) * 1000 : nil
        }

        /// What interpolation adds to a frame at this display size: the
        /// measurement scaled by pixels, or `fallbackNsPerPixel` before the
        /// first one this run.
        func interpolationCostMs(pixels: Int, fallbackNsPerPixel: Double) -> Double {
            guard interpolateMs > 0, measuredPixels > 0 else { return Double(pixels) * fallbackNsPerPixel * 1e-6 }
            return (interpolateMs + presentMs) * Double(pixels) / Double(measuredPixels)
        }

        /// A measurement taken at another display size starts over.
        mutating func measuring(at pixels: Int) {
            guard measuredPixels != pixels else { return }
            if measuredPixels > 0 {
                let scale = Double(pixels) / Double(measuredPixels)
                interpolateMs *= scale
                presentMs *= scale
            }
            measuredPixels = pixels
        }

        static func smooth(_ value: inout Double, _ sample: Double) {
            value = value <= 0 ? sample : value + (sample - value) * 0.1
        }
    }
    private let gpuBusy = OSAllocatedUnfairLock(initialState: GPUBusyTimes())
    private var interpolationGovernor = FrameInterpolationGovernor()
    private var interpolationRendersAhead = false
    /// The shortest time between frames without interpolation. iPhone is held
    /// to 60 a second then, and iPad gets little more (three drawables).
    #if os(iOS)
    private static let plainFrameFloorMs = 1000.0 / 60
    #else
    private static let plainFrameFloorMs = 0.0
    #endif
    /// Recent share of rendered frames that got a generated one. Cuts (the
    /// temporal history resetting, as on music-driven shapes) show theirs alone.
    private var interpolatedPairShare = 1.0
    /// What interpolation cost per display pixel the last time it ran on this
    /// Mac, kept across launches, per engine. Before any run it is assumed
    /// cheap (0.2 ns, about an M1 Pro's reprojection pass), so the first
    /// scene gets to engage and be measured rather than stand down on a guess.
    private static let interpolationCostKey = "frameInterpolationNsPerPixel.\(ViewportFrameInterpolator.engine)"
    private var storedInterpolationNsPerPixel: Double = {
        let stored = UserDefaults.standard.double(forKey: interpolationCostKey)
        return stored > 0 ? stored : 0.2
    }()
    private var publishedInterpolationStatus: FrameInterpolationStatus?
    // Harness counts (THRESHOLD_FI_LOG): per-second totals.
    private var fiStats = (start: CACurrentMediaTime(), pairs: 0, singles: 0, blockedTicks: 0, ticks: 0, noSlot: 0)
    private let fiPresented = OSAllocatedUnfairLock<[(time: CFTimeInterval, generated: Bool)]>(initialState: [])
    /// Frame interpolation needs this device's GPU to support it.
    let supportsFrameInterpolation: Bool
    /// Frame-to-frame march warm start; see MarchGuide.swift.
    private let marchGuide: MarchGuide
    private var blitPipelineState: MTLRenderPipelineState? { genericPipelineSlot.blit }
    private var motionPipelineState: MTLRenderPipelineState? { genericPipelineSlot.motion }
    private let clearColor: MTLClearColor
    private let inputController: ViewportInputAccumulator
    private let uiUpdateCoordinator: UIUpdateCoordinator
    private let sceneFrameCoordinator: SceneFrameCoordinator
    private let mesh: MTKMesh
    private let meshBindings: [CachedMeshBinding]
    private let uniformBuffers: [MTLBuffer]
    private let blitSpecializer = BlitParameterSpecializer(.mono)
    private let tapConvolutionFilter = ConvolutionTapFilter(.mono)
    /// One tap filter per Post Processing layer, so layers with different
    /// kernels don't rebuild each other's tap lists every frame.
    private var stackTapFilters: [ConvolutionTapFilter] = []
    /// Ping-pong targets between Post Processing layers.
    private var stackTextures: [MTLTexture] = []
    /// Pipelines of Post Processing layers written in Metal.
    private let customFilters = CustomFilterPipelines(layout: .mono)
    private let edgeAntialiasPipeline = PostPassPipeline(fragment: "edgeAntialiasFragment")
    /// Where the scene is drawn when the low-resolution image is antialiased
    /// before the scaler reads it.
    private let preUpscaleTarget = ViewportScaledRenderTarget()
    private var resolvedConvolutionCache: ResolvedConvolution?
    private var pipelineSelector = ScenePipelineSelector()
    private(set) var usingParameterLiterals = false
    /// What this frame drew while a WarpStackBakeJudge trial runs, for its GPU time.
    private var warpStackTrial: WarpStackTrialTag?
    /// Every input of the structural pipeline cache key, compared per frame in
    /// place of rebuilding the key string.
    private struct PipelineKeyInputs: Equatable {
        var customHash: String?
        var fractalType: Int32
        var iterations: Int32?
        var power: Int32?
        var safetyBubbleEnabled: Bool
        var shadowsEnabled: Bool
        var sphereProjectionEnabled: Bool
        var hasSpaceWarp: Bool
        var hasHandField: Bool
        var warpTypeMask: Int32?
        var hasScenePrimitives: Bool?
        var bubbleSphere: Bool
        var smartAdvance: Bool?
        var coneCoverageAA: Bool?
        var foldSeams: Bool
        var deviceQualityMode: Int32?
        var deviceShadowIterations: Int32?
    }
    private var cachedPipelineKey: (inputs: PipelineKeyInputs, key: String)?
    /// Names the structural constants of the last frame, for benchmark logs.
    var scenePipelineKey: String? { cachedPipelineKey?.key }
    var parameterLiteralStatistics: ViewportSpecializedPipelineCache.Statistics {
        specializedPipelineBuilder.literalCache.statistics
    }
    /// Per-frame GPU atomic counters
    /// [stepSum, hitCount] for live step profiling,
    /// ringed alongside `uniformBuffers` so the completion handler can read a slot
    /// the GPU has finished with. Bound every frame; only written by the shader
    /// when profiling is armed (see fragmentShaderMono / benchCollectSteps).
    private let benchCounterBuffers: [MTLBuffer]
    /// {stepSum, hitCount, allRayStepSum, rayCount, missStepSum,
    /// marchedMissCount}; the last four only fill when `benchCountsAllRays`.
    private static let benchCounterWords = 6
    /// Harness switch, `THRESHOLD_BENCHMARK_ALL_STEPS=1`: also count the march
    /// steps of rays that miss (one more atomic per pixel, so not on by default).
    private static let benchCountsAllRays = ProcessInfo.processInfo.environment["THRESHOLD_BENCHMARK_ALL_STEPS"] == "1"
    private static var benchCollectSteps: Int32 {
        BenchmarkManager.shared.shouldCollectSteps ? (benchCountsAllRays ? 2 : 1) : 0
    }
    private let inFlightSemaphore = DispatchSemaphore(value: maxBuffersInFlight)
    private let baseRotationMatrix = matrix4x4_rotation(radians: -.pi / 2, axis: [0, 1, 0])
    private let startTime = CACurrentMediaTime()
    private let renderLogger = Logger(subsystem: "com.puppypower.Threshold", category: "MacRenderer")

    private var uniformBufferIndex = 0
    private var lastFrameTime = CACurrentMediaTime()
    /// When the previous frame reached its submission point, for sweep samples.
    private var sweepLastDrawTime = CACurrentMediaTime()
    /// Updated only by drawable presentation callbacks, so it measures what the
    /// user actually saw rather than how often MTKView attempted to draw.
    private let framePacingTracker = OSAllocatedUnfairLock(initialState: FramePacingTracker())
    // GPU time per frame, smoothed. Written on the command-buffer completion
    // thread, read on the render thread — hence the lock. Surfaces the real,
    // vsync-independent render cost to the perf HUD.
    private let gpuFrameMsHolder = OSAllocatedUnfairLock<Double>(initialState: 0)
    // Latest measured average march steps to converge (per hit pixel). Written on
    // the completion thread when step profiling is armed, read on the render
    // thread to feed the perf dashboard. 0 = not measuring.
    private let avgStepsHolder = OSAllocatedUnfairLock<Double>(initialState: 0)
    private var smoothedScale: Float = 1.0
    private var smoothedMaxViewDistance: Float = RenderSettings.maxViewDistance
    private var drawableSize: CGSize = .zero
    private var depthTexture: MTLTexture?
    /// Zoom to Surface: the distance to the surface in the middle of the last
    /// finished frame, written by its completion handler. Nil with none there.
    private let surfaceDistance = OSAllocatedUnfairLock<Float?>(initialState: nil)
    /// For tests: the distance Zoom to Surface last found.
    var surfaceDistanceAhead: Float? { surfaceDistance.withLock { $0 } }
    private var surfaceProbeBuffers: [MTLBuffer?] = Array(repeating: nil, count: maxBuffersInFlight)
    /// Zoom still to be applied, so a wheel's notches arrive as a glide.
    private var pendingSurfaceZoom: Float = 0
    /// The part of it that coasts: the momentum of the gesture.
    private var coastingSurfaceZoom: Float = 0
    /// How far the view has travelled while pushing through a surface, as a share of the distance it was at.
    /// Nil while it is not pushing.
    private var surfacePush: Float?
    /// The distance one zoom gesture pivots on, taken when it starts and kept
    /// to its end, and how long since it last moved. A distance read again at
    /// each frame shifts as detail comes in, and the view would shake with it.
    private var surfacePivot: (distance: Float, idle: Float)?
    private var nativePostProcessTexture: MTLTexture?
    private let basicUpscaleTarget = ViewportScaledRenderTarget()

    /// Counts down after a GPU command buffer error. While non-zero, draws are
    /// skipped to let the GPU recover before new submissions are attempted.
    /// Reference type so it can be safely captured in the completion handler closure.
    private let gpuErrorRecovery = OSAllocatedUnfairLock<Int>(initialState: 0)
    private static let gpuErrorRecoveryFrameCount = 4

    // Stage B temporal-upscaling state.
    private var motionProjection = MotionProjection()
    private var haltonIndex: UInt32 = 0
    private var wasTemporalActive = false
    /// Last value published to the UI; avoids scheduling a MainActor task every
    /// frame when the presentation path is unchanged.
    private var publishedUpscalerPath: String?
    private var publishedSmoothsEdges = false
    /// The shape the temporal history was started on (see
    /// updateTemporalInvalidationState).
    private var temporalInvalidationKey: TemporalInvalidationKey?

    // Shared music-reactive engine — same type used by the visionOS `Renderer`,
    // so the response-curve / LFO / dispatch math lives in exactly one place.
    private var evaluatedFrame: EvaluatedSceneFrame?

    // Tilt-to-orbit sensor. On macOS this is the Intel-MacBook Sudden Motion
    // Sensor (IOKit); on iPad it is the CoreMotion gyroscope/attitude reader.
    // Both expose the same `TiltMotionSensor` interface so `applyTiltControl`
    // is platform-agnostic.
    private let motionSensor: any TiltMotionSensor = PlatformTiltSensor()
    private var wasTiltControlEnabled = false

    init?(device: MTLDevice,
                    appModel: AppModel,
                    inputController: ViewportInputAccumulator,
          metalLayer: CAMetalLayer,
          colorPixelFormat: MTLPixelFormat,
          depthPixelFormat: MTLPixelFormat,
          clearColor: MTLClearColor) {
        self.device = device
        self.metalLayer = metalLayer
        #if os(iOS) || os(macOS)
        self.drawableProvider = NonBlockingDrawableProvider(layer: metalLayer)
        #endif
        self.depthPixelFormat = depthPixelFormat
        self.colorPixelFormat = colorPixelFormat
        self.clearColor = clearColor
                self.inputController = inputController
                self.uiUpdateCoordinator = UIUpdateCoordinator(appModel: appModel)
                self.sceneFrameCoordinator = SceneFrameCoordinator(appModel: appModel)

        guard let commandQueue = device.makeCommandQueue() else { return nil }
        self.commandQueue = commandQueue

        let builtMesh: MTKMesh
        let builtVertexDescriptor = Self.buildMetalVertexDescriptor()
        do {
            builtMesh = try Self.buildMesh(device: device, vertexDescriptor: builtVertexDescriptor)
        } catch {
            print("ThresholdMac renderer setup failed: \(error)")
            return nil
        }
        vertexDescriptor = builtVertexDescriptor

        // The generic raymarch pipeline is the one unavoidable cold-cache compile
        // at launch. Build it off the main thread; `draw` renders nothing until
        // it is published and the UI stays responsive (onboarding, controls).
        let slot = genericPipelineSlot
        Self.genericPipelineQueue.async { [device, colorPixelFormat, depthPixelFormat] in
            do {
                let pipeline = try Self.buildRenderPipeline(
                    device: device,
                    colorPixelFormat: colorPixelFormat,
                    depthPixelFormat: depthPixelFormat,
                    vertexDescriptor: Self.buildMetalVertexDescriptor()
                )
                // These also invoke synchronous Metal compilation. Publishing
                // them together keeps makeUIView responsive and ensures the
                // first frame can use the requested reduced-resolution path.
                let blit = Self.buildBlitPipeline(device: device, colorPixelFormat: colorPixelFormat)
                let motion = Self.buildMotionPipeline(device: device)
                slot.publish(pipeline, blit: blit, motion: motion)
            } catch {
                print("Threshold viewport generic pipeline build failed: \(error)")
            }
        }
        specializedPipelineBuilder = ViewportSpecializedPipelineBuilder(
            device: device,
            colorPixelFormat: colorPixelFormat,
            depthPixelFormat: depthPixelFormat,
            vertexDescriptor: builtVertexDescriptor,
            cache: specializedPipelineCache
        )
        mesh = builtMesh

        spatialUpscaler = ViewportSpatialUpscaler(device: device,
                                             colorFormat: colorPixelFormat,
                                             depthFormat: depthPixelFormat)
        temporalUpscaler = ViewportTemporalUpscaler(device: device,
                                               colorFormat: colorPixelFormat,
                                               depthFormat: depthPixelFormat)
        frameInterpolator = ViewportFrameInterpolator(device: device,
                                                      colorFormat: colorPixelFormat,
                                                      depthFormat: depthPixelFormat)
        supportsFrameInterpolation = ViewportFrameInterpolator.isSupported(device)

        marchGuide = MarchGuide(device: device)

        let depthDescriptor = MTLDepthStencilDescriptor()
        depthDescriptor.depthCompareFunction = .less
        depthDescriptor.isDepthWriteEnabled = true
        guard let depthState = device.makeDepthStencilState(descriptor: depthDescriptor) else { return nil }
        self.depthState = depthState

        var buffers: [MTLBuffer] = []
        var benchBuffers: [MTLBuffer] = []
        for index in 0..<Self.maxBuffersInFlight {
            guard let buffer = device.makeBuffer(length: Self.alignedUniformsSize, options: .storageModeShared) else { return nil }
            buffer.label = "ThresholdMac Uniforms \(index)"
            buffers.append(buffer)
            guard let benchBuffer = device.makeBuffer(length: MemoryLayout<UInt32>.stride * Self.benchCounterWords, options: .storageModeShared) else { return nil }
            benchBuffer.label = "ThresholdMac BenchCounters \(index)"
            benchBuffers.append(benchBuffer)
        }
        uniformBuffers = buffers
        benchCounterBuffers = benchBuffers

        meshBindings = builtMesh.vertexDescriptor.layouts.enumerated().compactMap { index, layout in
            guard let layout = layout as? MDLVertexBufferLayout, layout.stride != 0 else { return nil }
            let vertexBuffer = builtMesh.vertexBuffers[index]
            return CachedMeshBinding(bufferIndex: index, buffer: vertexBuffer.buffer, offset: vertexBuffer.offset)
        }
    }

    func drawableSizeDidChange(_ size: CGSize) {
        guard size.width > 1, size.height > 1 else { return }
        drawableSize = size
        metalLayer.drawableSize = size
    }

    // MARK: - Headless benchmark support (BenchmarkMode / MacBenchmarkHarness)

    private var benchColorTexture: MTLTexture?
    private var benchDepthTexture: MTLTexture?
    /// When set, animation time is pinned to this value for the next frame(s) —
    /// used by `captureBenchmarkBytes` so PNG regression captures are
    /// phase-deterministic. Always nil outside the harness.
    var benchFixedTime: Float?
    private var benchUpscaleOutput: MTLTexture?

    /// During a pinned-time capture, also pin the CPU-accumulated color-cycle
    /// phases (they integrate ∫speed·dt across the run, so they land at a
    /// run-dependent value that `time` pinning alone can't fix). Identity when
    /// `benchFixedTime` is nil, i.e. on every normal frame.
    private func benchStableColorScheme(_ scheme: ColorSchemeParams) -> ColorSchemeParams {
        guard benchFixedTime != nil else { return scheme }
        var s = scheme
        s.hueCyclePhase = 1.0
        s.pulseCyclePhase = 1.0
        s.animTime = 5.0
        s.gradientOffset = 0.25
        return s
    }

    /// Shared offscreen raymarch encode used by the headless benchmark harness.
    /// Renders one native-resolution frame into the given targets and blocks until
    /// the GPU finishes, returning measured cost. Faithful to the shipping raymarch
    /// GPU cost: same specialized pipeline, uniforms, distance-estimator, and
    /// in-kernel step counter as `draw(appModel:)`'s native path — it just bypasses
    /// the CAMetalLayer drawable / MTKView display link / MetalFX so a benchmark
    /// can run continuously with no on-screen window.
    private func encodeBenchmarkPass(color: MTLTexture, depth: MTLTexture, appModel: AppModel)
        -> (gpuMs: Double, cpuEncodeMs: Double, avgSteps: Double, allRaySteps: Double, missSteps: Double, marchedMisses: Double)? {
        let cpuStart = CACurrentMediaTime()
        let frameSlot = uniformBufferIndex
        let uniformBuffer = uniformBuffers[frameSlot]
        uniformBufferIndex = (uniformBufferIndex + 1) % uniformBuffers.count
        let sceneFrame = prepareSceneFrame(appModel: appModel, benchmark: true)
        writeUniforms(to: uniformBuffer, appModel: appModel, frame: sceneFrame)
        // `THRESHOLD_VERIFIED_ENGINE=1` measures and pictures the verified engine, once it is ready.
        trialEngine = engineTrial.engine(for: sceneFrame.settings, uniformBuffer.contents().bindMemory(to: UniformsArray.self, capacity: 1).pointee.uniforms.0, device: device)
        defer { trialEngine = nil }

        let benchBuffer = benchCounterBuffers[frameSlot]
        let collectSteps = BenchmarkManager.shared.shouldCollectSteps
        if collectSteps { memset(benchBuffer.contents(), 0, MemoryLayout<UInt32>.stride * Self.benchCounterWords) }

        // Benchmarks render synchronously right after construction; give the
        // background generic-pipeline build a chance to land first.
        guard genericPipelineSlot.waitForPipeline(timeout: 60) != nil else { return nil }
        guard let commandBuffer = commandQueue.makeCommandBuffer() else { return nil }
        guard let pipeline = resolveActivePipeline(appModel: appModel, uniformBuffer: uniformBuffer) else { return nil }
        attachWarpStackJudgeSample(commandBuffer)
        let descriptor = makeOffscreenRenderPassDescriptor(color: color, depth: depth)
        guard encodeRaymarchPass(commandBuffer: commandBuffer, descriptor: descriptor, pipeline: pipeline,
                                 uniformBuffer: uniformBuffer, benchBuffer: benchBuffer) else { return nil }
        let cpuEncodeMs = (CACurrentMediaTime() - cpuStart) * 1000.0

        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()

        let gpuMs = max(0.0, (commandBuffer.gpuEndTime - commandBuffer.gpuStartTime) * 1000.0)
        var avgSteps = 0.0
        var allRaySteps = 0.0
        var missSteps = 0.0
        var marchedMisses = 0.0
        if collectSteps {
            let counters = benchBuffer.contents().bindMemory(to: UInt32.self, capacity: Self.benchCounterWords)
            let hit = counters[1]
            avgSteps = hit > 0 ? Double(counters[0]) / Double(hit) : 0
            allRaySteps = counters[3] > 0 ? Double(counters[2]) / Double(counters[3]) : 0
            marchedMisses = Double(counters[5])
            missSteps = counters[5] > 0 ? Double(counters[4]) / Double(counters[5]) : 0
        }
        return (gpuMs, cpuEncodeMs, avgSteps, allRaySteps, missSteps, marchedMisses)
    }

    /// Perf-measurement path: renders into cached `.private` targets (no CPU
    /// readback overhead) and returns cost.
    func renderBenchmarkFrame(appModel: AppModel, width: Int, height: Int)
        -> (gpuMs: Double, cpuEncodeMs: Double, avgSteps: Double, allRaySteps: Double, missSteps: Double, marchedMisses: Double)? {
        guard width > 0, height > 0 else { return nil }
        drawableSize = CGSize(width: width, height: height)

        if benchColorTexture?.width != width || benchColorTexture?.height != height {
            let cd = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: colorPixelFormat, width: width, height: height, mipmapped: false)
            cd.usage = [.renderTarget, .shaderRead]
            cd.storageMode = .private
            let dd = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: depthPixelFormat, width: width, height: height, mipmapped: false)
            dd.usage = [.renderTarget]
            dd.storageMode = .private
            benchColorTexture = device.makeTexture(descriptor: cd)
            benchDepthTexture = device.makeTexture(descriptor: dd)
        }
        guard let color = benchColorTexture, let depth = benchDepthTexture else { return nil }
        return encodeBenchmarkPass(color: color, depth: depth, appModel: appModel)
    }

    /// Harness timing for the shipping upscale chain: raymarch at `scale` of
    /// `width`x`height`, the selected MetalFX scaler (plus the motion pass for
    /// temporal), then the resolve blit into a full-size target. Blocks until
    /// the GPU finishes. `path` reports what actually ran, since a scaler that
    /// is still building falls back exactly as `draw(appModel:)` does; callers
    /// retry until it matches. Uses the generic resolve pipeline.
    /// With `capture`, the frame lands in that CPU-readable target instead
    /// (see captureUpscaleBenchmarkBytes), and a full-resolution frame also
    /// goes through the resolve so its output filter is in the image.
    func renderUpscaleBenchmarkFrame(appModel: AppModel, width: Int, height: Int,
                                     mode: MetalFXModeSetting.Mode, scale: Float,
                                     capture: MTLTexture? = nil,
                                     passWaitDeadline: CFTimeInterval? = nil,
                                     throughResolve: Bool = false)
        -> (gpuMs: Double, path: String, inputWidth: Int, inputHeight: Int)? {
        guard width > 0, height > 0, let blitPipelineState else { return nil }
        // Temporal at full scale is native-resolution temporal antialiasing,
        // not a direct frame.
        let direct = mode == .off || (scale >= 0.985 && mode != .temporal)
        if direct, capture == nil, !throughResolve {
            return renderBenchmarkFrame(appModel: appModel, width: width, height: height)
                .map { ($0.gpuMs, "Direct", width, height) }
        }
        drawableSize = CGSize(width: width, height: height)
        if capture == nil, benchUpscaleOutput?.width != width || benchUpscaleOutput?.height != height {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: colorPixelFormat, width: width, height: height, mipmapped: false)
            descriptor.usage = [.renderTarget]
            descriptor.storageMode = .private
            benchUpscaleOutput = device.makeTexture(descriptor: descriptor)
        }
        guard let destination = capture ?? benchUpscaleOutput else { return nil }

        // Same sizing rules as draw(appModel:).
        let inputWidth = max(1, Int((Float(width) * scale).rounded()))
        let inputHeight = max(1, Int((Float(height) * scale).rounded()))
        let shortEdge = max(1, min(width, height))
        let temporalScale = min(1.0, max(scale, max(
            Float(1.0 / ViewportTemporalUpscaler.maxScaleFactor),
            Float(ViewportTemporalUpscaler.minimumInputShortEdge) / Float(shortEdge))))
        let temporalWidth = min(width, max(1, Int((Float(width) * temporalScale).rounded(.up))))
        let temporalHeight = min(height, max(1, Int((Float(height) * temporalScale).rounded(.up))))

        var temporal: (color: MTLTexture, depth: MTLTexture, motion: MTLTexture, output: MTLTexture)?
        var spatial: (color: MTLTexture, depth: MTLTexture, output: MTLTexture)?
        var path = "Spatial"
        if direct {
            guard basicUpscaleTarget.prepare(device: device, width: width, height: height,
                                             colorFormat: colorPixelFormat, depthFormat: depthPixelFormat),
                  let color = basicUpscaleTarget.color, let depth = basicUpscaleTarget.depth else { return nil }
            spatial = (color, depth, color)
            path = "Direct"
        } else if mode == .temporal, Self.temporalUpscalingEnabled, motionPipelineState != nil,
           temporalUpscaler.prepare(inputWidth: temporalWidth, inputHeight: temporalHeight,
                                    outputWidth: width, outputHeight: height),
           let color = temporalUpscaler.colorTexture, let depth = temporalUpscaler.depthTexture,
           let motion = temporalUpscaler.motionTexture, let output = temporalUpscaler.outputTexture {
            temporal = (color, depth, motion, output)
            path = "Temporal"
        } else if spatialUpscaler.prepare(inputWidth: inputWidth, inputHeight: inputHeight,
                                          outputWidth: width, outputHeight: height),
                  let color = spatialUpscaler.colorTexture, let depth = spatialUpscaler.depthTexture,
                  let output = spatialUpscaler.outputTexture {
            spatial = (color, depth, output)
        } else if basicUpscaleTarget.prepare(device: device, width: inputWidth, height: inputHeight,
                                             colorFormat: colorPixelFormat, depthFormat: depthPixelFormat),
                  let color = basicUpscaleTarget.color, let depth = basicUpscaleTarget.depth {
            spatial = (color, depth, color)
            path = "Basic"
        } else {
            return nil
        }

        let frameSlot = uniformBufferIndex
        let uniformBuffer = uniformBuffers[frameSlot]
        uniformBufferIndex = (uniformBufferIndex + 1) % uniformBuffers.count
        let sceneFrame = prepareSceneFrame(appModel: appModel, benchmark: true)
        let convolutionEffect = sceneFrame.settings.convolutionEffect
        // Captures wait for the tap-list pipeline; timing runs take what is ready.
        var tapConvolution: ConvolutionTapFilter.Prepared?
        let tapDeadline = passWaitDeadline ?? 0
        repeat {
            tapConvolution = tapConvolutionFilter.prepare(convolutionEffect, device: device,
                                                          format: destination.pixelFormat)
            if tapConvolution != nil || !resolved(convolutionEffect).usesTaps { break }
            usleep(20_000)
        } while CACurrentMediaTime() < tapDeadline
        // Captures wait for the antialiasing pipeline; timing runs take what is ready.
        // A full-resolution frame is antialiased on its way to the resolve,
        // as draw(appModel:) does with no scaler.
        var preUpscale: PreUpscalePlan?
        if let spatial {
            let deadline = passWaitDeadline ?? 0
            repeat {
                preUpscale = planPreUpscale(scalerInput: spatial.color)
                if preUpscale != nil || !Self.antialiasesUpscale { break }
                usleep(20_000)
            } while CACurrentMediaTime() < deadline
        }
        // A pass still compiling is named in the path, so a timing run waits
        // for it (or reports that it measured without it).
        var reportedPath = path
        if resolved(convolutionEffect).usesTaps, tapConvolution == nil { reportedPath += " (no tap convolution)" }
        if spatial != nil, Self.antialiasesUpscale, preUpscale == nil {
            reportedPath += " (no antialias)"
        }
        let jitterPixels = temporal != nil ? nextTemporalJitter() : .zero
        benchJitterPixels = jitterPixels
        var blitParams = writeUniforms(to: uniformBuffer, appModel: appModel,
                                       frame: sceneFrame, jitterPixels: jitterPixels,
                                       deferEdgeDetection: true,
                                       resolveUsesTaps: tapConvolution != nil)
        let benchBuffer = benchCounterBuffers[frameSlot]
        trialEngine = engineTrial.engine(for: sceneFrame.settings, uniformBuffer.contents().bindMemory(to: UniformsArray.self, capacity: 1).pointee.uniforms.0, device: device)
        defer { trialEngine = nil }
        guard genericPipelineSlot.waitForPipeline(timeout: 60) != nil,
              let commandBuffer = commandQueue.makeCommandBuffer(),
              let pipeline = resolveActivePipeline(appModel: appModel, uniformBuffer: uniformBuffer) else { return nil }
        attachWarpStackJudgeSample(commandBuffer)

        let source: MTLTexture
        if let temporal, let motionPipelineState {
            let offscreen = makeOffscreenRenderPassDescriptor(color: temporal.color, depth: temporal.depth,
                                                              storeDepth: true)
            guard encodeRaymarchPass(commandBuffer: commandBuffer, descriptor: offscreen, pipeline: pipeline,
                                     uniformBuffer: uniformBuffer, benchBuffer: benchBuffer) else { return nil }
            let motionDescriptor = MTLRenderPassDescriptor()
            motionDescriptor.colorAttachments[0].texture = temporal.motion
            motionDescriptor.colorAttachments[0].loadAction = .dontCare
            motionDescriptor.colorAttachments[0].storeAction = .store
            guard let motionEncoder = commandBuffer.makeRenderCommandEncoder(descriptor: motionDescriptor) else { return nil }
            motionEncoder.setRenderPipelineState(motionPipelineState)
            motionEncoder.setFragmentTexture(temporal.depth, index: 0)
            var motionParams = motionProjection.params
            motionEncoder.setFragmentBytes(&motionParams, length: MemoryLayout<ViewportMotionParams>.stride, index: 0)
            motionEncoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            motionEncoder.endEncoding()
            temporalUpscaler.encode(commandBuffer: commandBuffer, jitterPixels: jitterPixels,
                                    forceReset: !wasTemporalActive)
            wasTemporalActive = true
            source = temporal.output
        } else if let spatial {
            let offscreen = makeOffscreenRenderPassDescriptor(color: preUpscale?.sceneColor ?? spatial.color,
                                                              depth: spatial.depth)
            guard encodeRaymarchPass(commandBuffer: commandBuffer, descriptor: offscreen, pipeline: pipeline,
                                     uniformBuffer: uniformBuffer, benchBuffer: benchBuffer),
                  encodePreUpscale(preUpscale, commandBuffer: commandBuffer,
                                   scalerInput: spatial.color) else { return nil }
            if path == "Spatial" { spatialUpscaler.encode(commandBuffer: commandBuffer) }
            wasTemporalActive = false
            source = spatial.output
        } else {
            return nil
        }

        let blitDescriptor = MTLRenderPassDescriptor()
        blitDescriptor.colorAttachments[0].texture = destination
        blitDescriptor.colorAttachments[0].loadAction = .dontCare
        blitDescriptor.colorAttachments[0].storeAction = .store
        guard let blitEncoder = commandBuffer.makeRenderCommandEncoder(descriptor: blitDescriptor) else { return nil }
        bindResolve(blitEncoder, source: source, target: destination,
                    selected: BlitParameterSpecializer.Selection(pipeline: blitPipelineState, readsParameters: true),
                    params: &blitParams, taps: tapConvolution)
        blitEncoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        blitEncoder.endEncoding()

        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
        guard commandBuffer.status == .completed else { return nil }
        let rendered = temporal?.color ?? spatial?.color
        return (max(0.0, (commandBuffer.gpuEndTime - commandBuffer.gpuStartTime) * 1000.0), reportedPath,
                rendered?.width ?? width, rendered?.height ?? height)
    }

    private var benchJitterPixels: SIMD2<Float> = .zero

    #if canImport(MetalFX)
    /// For the interpolation quality test: generates the frame between two
    /// images renderUpscaleBenchmarkFrame just captured on Temporal, from the
    /// motion and depth of the second.
    func interpolateBenchmarkFrame(previous: MTLTexture, current: MTLTexture, output: MTLTexture) -> Bool {
        guard let motion = temporalUpscaler.motionTexture, let depth = temporalUpscaler.depthTexture,
              let tiles = ViewportFrameInterpolator.makeTileTexture(device: device, motionWidth: motion.width,
                                                                    motionHeight: motion.height),
              let tile = try? PostPassPipeline.build(device: device, format: ViewportFrameInterpolator.Engine.tileFormat,
                                                     fragment: "frameWarpTileFragment"),
              let warp = try? PostPassPipeline.build(device: device, format: output.pixelFormat,
                                                     fragment: "frameWarpFragment"),
              let buffer = commandQueue.makeCommandBuffer(),
              ViewportFrameInterpolator.encodeReprojection(
                commandBuffer: buffer, tilePipeline: tile, warpPipeline: warp, current: current, previous: previous,
                motion: motion, depth: depth, tiles: tiles, output: output, jitterPixels: benchJitterPixels)
        else { return false }
        buffer.commit()
        buffer.waitUntilCompleted()
        return buffer.status == .completed
    }
    #endif

    /// Visual check of the shipping upscale chain: the image
    /// renderUpscaleBenchmarkFrame produces for `mode`@`scale` after `frames`
    /// frames (temporal history needs several), output filter included, as
    /// BGRA8 bytes. Animation time is pinned as in captureBenchmarkBytes.
    @MainActor
    func captureUpscaleBenchmarkBytes(appModel: AppModel, width: Int, height: Int,
                                      mode: MetalFXModeSetting.Mode, scale: Float, frames: Int,
                                      beforeFrame: () -> Void = {})
        -> (bytes: Data, bytesPerRow: Int, path: String)? {
        guard width > 0, height > 0 else { return nil }
        benchFixedTime = 5.0
        defer { benchFixedTime = nil }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: colorPixelFormat, width: width, height: height, mipmapped: false)
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = .shared
        guard let color = device.makeTexture(descriptor: descriptor) else { return nil }
        var path = ""
        // One wait for passes still compiling, shared by every frame of the capture.
        let passWaitDeadline = CACurrentMediaTime() + 30
        for _ in 0..<max(1, frames) {
            beforeFrame()
            if !MarchGuide.warmCaptures { marchGuide.invalidate() }
            guard let frame = renderUpscaleBenchmarkFrame(appModel: appModel, width: width, height: height,
                                                          mode: mode, scale: scale, capture: color,
                                                          passWaitDeadline: passWaitDeadline) else { return nil }
            path = frame.path
        }
        return (Self.benchReadBGRA8(color), width * 4, path)
    }

    /// A capture target's pixels as sRGB BGRA8 rows, whatever its format, so
    /// the harness writes the same kind of PNG for the 8-bit target and for
    /// the float target the shipping view draws into (values above display
    /// white clip, as an SDR screenshot would).
    private static func benchReadBGRA8(_ texture: MTLTexture) -> Data {
        let width = texture.width, height = texture.height
        let region = MTLRegionMake2D(0, 0, width, height)
        var data = Data(count: width * 4 * height)
        guard texture.pixelFormat == .rgba16Float else {
            data.withUnsafeMutableBytes { raw in
                texture.getBytes(raw.baseAddress!, bytesPerRow: width * 4, from: region, mipmapLevel: 0)
            }
            return data
        }
        // Half-float bit pattern -> sRGB-encoded byte.
        let encoded = [UInt8](unsafeUninitializedCapacity: 65536) { table, count in
            for bits in 0..<65536 {
                // Decoded by hand: `Float16` does not exist on Intel Macs, and
                // the Mac archive builds that slice too.
                let exponent = (bits >> 10) & 0x1F, mantissa = Float(bits & 0x3FF)
                let magnitude: Float = exponent == 0 ? mantissa * 0x1p-24
                    : exponent == 31 ? (mantissa == 0 ? .infinity : .nan)
                    : (1 + mantissa * 0x1p-10) * powf(2, Float(exponent - 15))
                let linear = bits & 0x8000 != 0 ? -magnitude : magnitude
                let clamped = linear.isNaN ? 0 : min(max(linear, 0), 1)
                let srgb = clamped <= 0.0031308 ? clamped * 12.92 : 1.055 * powf(clamped, 1 / 2.4) - 0.055
                table[bits] = UInt8((srgb * 255).rounded())
            }
            count = 65536
        }
        var halves = [UInt16](repeating: 0, count: width * 4 * height)
        halves.withUnsafeMutableBytes { raw in
            texture.getBytes(raw.baseAddress!, bytesPerRow: width * 8, from: region, mipmapLevel: 0)
        }
        data.withUnsafeMutableBytes { raw in
            let out = raw.bindMemory(to: UInt8.self)
            halves.withUnsafeBufferPointer { source in
                for pixel in 0..<(width * height) {
                    let i = pixel * 4
                    out[i] = encoded[Int(source[i + 2])]
                    out[i + 1] = encoded[Int(source[i + 1])]
                    out[i + 2] = encoded[Int(source[i])]
                    out[i + 3] = 255
                }
            }
        }
        return data
    }

    /// Visual-verification path: renders one frame into a CPU-readable `.shared`
    /// color target and returns the raw BGRA8 bytes so the harness can write a PNG
    /// (used to confirm an optimization didn't change the image). Animation time is
    /// pinned to a fixed value for this frame so captures are phase-deterministic
    /// (color cycling otherwise lands at a run-dependent phase → bogus diffs). Not
    /// on the perf hot path — allocates per call.
    @MainActor
    func captureBenchmarkBytes(appModel: AppModel, width: Int, height: Int, waitForLiterals: Bool)
        async -> (bytes: Data, bytesPerRow: Int)? {
        guard width > 0, height > 0 else { return nil }
        benchFixedTime = 5.0
        defer { benchFixedTime = nil }
        drawableSize = CGSize(width: width, height: height)
        let cd = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: colorPixelFormat, width: width, height: height, mipmapped: false)
        cd.usage = [.renderTarget, .shaderRead]
        cd.storageMode = .shared
        let dd = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: depthPixelFormat, width: width, height: height, mipmapped: false)
        dd.usage = [.renderTarget]
        dd.storageMode = .private
        guard let color = device.makeTexture(descriptor: cd),
              let depth = device.makeTexture(descriptor: dd) else { return nil }
        // Pinning the capture phases can invalidate the timed run's literals.
        // Only return a baked reference image once its own values are compiled.
        let deadline = CACurrentMediaTime() + 120
        while true {
            if !MarchGuide.warmCaptures { marchGuide.invalidate() }
            guard encodeBenchmarkPass(color: color, depth: depth, appModel: appModel) != nil else { return nil }
            if !waitForLiterals || usingParameterLiterals { break }
            guard CACurrentMediaTime() < deadline, !Task.isCancelled else { return nil }
            try? await Task.sleep(for: .milliseconds(50))
        }

        return (Self.benchReadBGRA8(color), width * 4)
    }

    func draw(appModel: AppModel) {
        let drawStartTime = CACurrentMediaTime()
        guard appModel.isAppActive,
              drawableSize.width > 1,
              drawableSize.height > 1,
              // Generic pipeline still compiling (first launch): nothing to
              // draw with yet, and acquiring drawables would only add pressure.
              genericPipelineSlot.current != nil else {
            return
        }

        #if os(iOS)
        // The loading screen or setup covers the viewport: request the scene's
        // specialized pipeline, but submit nothing. One slow generic frame
        // cannot be preempted and would stall the UI above.
        if isViewportCovered {
            // Evaluate the frame so the pipeline key matches what will be drawn.
            evaluatedFrame = prepareSceneFrame(appModel: appModel)
            _ = resolveActivePipeline(appModel: appModel)
            return
        }
        // The unspecialized pipeline can saturate a phone GPU, and the system
        // compositor needs that GPU to show UI changes. Until the first
        // specialized pipeline lands, idle the GPU at least as long as each
        // frame took. Bounded in time so a failing build cannot throttle a session.
        if !startupThrottleEnded {
            let now = CACurrentMediaTime()
            let started = startupThrottleStart ?? now
            startupThrottleStart = started
            if appModel.isUsingSpecializedPipeline || now - started > 30 {
                startupThrottleEnded = true
            } else {
                // One frame in flight: proceed only when every slot is free.
                var freeSlots = 0
                while freeSlots < Self.maxBuffersInFlight,
                      inFlightSemaphore.wait(timeout: .now()) == .success { freeSlots += 1 }
                for _ in 0..<freeSlots { inFlightSemaphore.signal() }
                let last = startupGPU.withLock { $0 }
                guard freeSlots == Self.maxBuffersInFlight,
                      now - last.completed >= max(1.0 / 30.0, last.seconds) else { return }
            }
        }
        #endif

        // Images of interpolated frames still wait for a drawable. The
        // interpolator keeps two frames' images, so one may wait while the
        // next is rendered: that keeps the GPU busy on a scene slower than a
        // refresh. A faster one waits its turn, for less delay.
        fiStats.ticks += 1
        flushPendingPresent()
        if pendingFrames > (interpolationRendersAhead ? 1 : 0) { fiStats.blockedTicks += 1; return }

        // Skip rendering while recovering from a GPU command buffer error to
        // prevent `kIOGPUCommandBufferCallbackErrorSubmissionsIgnored` cascades.
        let recovering = gpuErrorRecovery.withLock { count -> Bool in
            guard count > 0 else { return false }
            count -= 1
            return true
        }
        if recovering {
            // The failed command buffer may not have finished the guide pyramid.
            marchGuide.invalidate()
            return
        }

        // Brackets the whole frame (every return path below) as one Instruments
        // signpost interval; see RenderSignposts.swift.
        let frameTraceState = RenderTrace.begin("Frame")
        defer { RenderTrace.end("Frame", frameTraceState) }

        // The drawable is acquired later (after the in-flight gate) so a busy
        // drawable pool can't block the render thread during CPU prep. The
        // resolution math uses the view's known drawable size instead; this
        // equals the drawable's texture dimensions except for a brief window
        // during a live resize, which the post-acquisition size guard below
        // catches (that frame is skipped rather than blit at the wrong scale).
        let drawableWidth = Int(drawableSize.width)
        let drawableHeight = Int(drawableSize.height)

        // Decide whether to render at reduced resolution and MetalFX-upscale to
        // the drawable. The offscreen target stays in the drawable's sRGB color
        // format so the raymarch pipeline needs no changes; only sub-native
        // scales engage a scaler. Temporal upscaling is preferred when supported
        // (better stability/detail); the spatial scaler is the fallback.
        let sceneFrame = prepareSceneFrame(appModel: appModel)
        let resolutionScale = sceneFrame.settings.resolutionScale
        var temporalPass: (color: MTLTexture, depth: MTLTexture, motion: MTLTexture, output: MTLTexture)?
        var spatialPass: (color: MTLTexture, depth: MTLTexture, output: MTLTexture)?
        var usesBasicUpscale = false
        // A Convolution effect runs after the scaler, on the image Temporal
        // has already softened: its thin outlines came out about half as
        // bright. Those scenes take the single-frame path with Edge AA.
        let metalFXMode: MetalFXModeSetting.Mode = MetalFXModeSetting.renderMode == .temporal
            && resolved(sceneFrame.settings.convolutionEffect).isActive ? .spatial : MetalFXModeSetting.renderMode
        if metalFXMode != .off, resolutionScale < 0.985, blitPipelineState != nil {
            // Definition is a manual, exact render scale. It must not silently
            // collapse below the value shown in the UI: doing so made a displayed
            // 75% setting render at 34%, while lowering the slider could produce no
            // additional speedup because the hidden controller was already at its
            // floor. An automatic governor can return behind an explicit Auto UI
            // that also reports the actual scale.
            let inputWidth = max(1, Int((Float(drawableWidth) * resolutionScale).rounded()))
            let inputHeight = max(1, Int((Float(drawableHeight) * resolutionScale).rounded()))
            // MetalFX temporal supports at most 3× and rejects a short edge
            // below its minimum. Raise one shared scale factor instead of clamping
            // width/height independently, which distorted the input aspect ratio
            // for small or unusually wide windows.
            let drawableShortEdge = max(1, min(drawableWidth, drawableHeight))
            let minimumTemporalScale = max(
                Float(1.0 / ViewportTemporalUpscaler.maxScaleFactor),
                Float(ViewportTemporalUpscaler.minimumInputShortEdge) / Float(drawableShortEdge)
            )
            let temporalScale = min(1.0, max(resolutionScale, minimumTemporalScale))
            let temporalInputWidth = min(
                drawableWidth,
                max(1, Int((Float(drawableWidth) * temporalScale).rounded(.up)))
            )
            let temporalInputHeight = min(
                drawableHeight,
                max(1, Int((Float(drawableHeight) * temporalScale).rounded(.up)))
            )
            if Self.temporalUpscalingEnabled,
               metalFXMode == .temporal,
               // Below a third, temporal would render more pixels than asked
               // for: up to 11 times as many at the 10% iOS allows.
               MetalFXModeSetting.temporalFits(scale: resolutionScale),
               motionPipelineState != nil,
               temporalUpscaler.prepare(inputWidth: temporalInputWidth,
                                        inputHeight: temporalInputHeight,
                                        outputWidth: drawableWidth,
                                        outputHeight: drawableHeight),
               let color = temporalUpscaler.colorTexture,
               let depth = temporalUpscaler.depthTexture,
               let motion = temporalUpscaler.motionTexture,
               let output = temporalUpscaler.outputTexture {
                temporalPass = (color, depth, motion, output)
            } else if spatialUpscaler.prepare(inputWidth: inputWidth,
                                              inputHeight: inputHeight,
                                              outputWidth: drawableWidth,
                                              outputHeight: drawableHeight),
                      let color = spatialUpscaler.colorTexture,
                      let depth = spatialUpscaler.depthTexture,
                      let output = spatialUpscaler.outputTexture {
                spatialPass = (color, depth, output)
            }
            if temporalPass == nil, spatialPass == nil,
               basicUpscaleTarget.prepare(device: device, width: inputWidth, height: inputHeight,
                                          colorFormat: colorPixelFormat, depthFormat: depthPixelFormat),
               let color = basicUpscaleTarget.color, let depth = basicUpscaleTarget.depth {
                // Preserve the requested raymarch budget below MetalFX's size
                // limits and while a new scaler is being built asynchronously.
                spatialPass = (color, depth, color)
                usesBasicUpscale = true
            }
        }

        // Frame interpolation works on every path: it reads the scene's depth
        // and the motion vectors made from it. The frame then lands in the
        // interpolator's target and reaches the display from
        // flushPendingPresent, so it takes no drawable here.
        var interpolationTarget: MTLTexture?
        var interpolationStatus = FrameInterpolationStatus.off
        if supportsFrameInterpolation, MetalFXModeSetting.renderFrameInterpolation,
           !BenchmarkManager.shared.isCapturing {
            // Compiling the passes starts with the toggle, not with the first
            // frame that needs them.
            let passesReady = frameInterpolator.warmUp()
            if sceneFrame.settings.usesFilterStack, sceneFrame.settings.filterLayers.contains(where: { $0.custom != nil }) {
                // A custom filter layer may move the picture (Kaleidoscope's
                // mirrored wedges turn the other way); the scene's motion
                // vectors would slide it wrongly.
                interpolationStatus = .filterLayers
                interpolationGovernor.reset()
            } else if interpolationMemoryDenied {
                interpolationStatus = .lowMemory
                interpolationGovernor.reset()
            } else if !passesReady || motionPipelineState == nil || isLiveResizing {
                interpolationStatus = .standby
            } else {
                // It runs only where it shows more frames than rendering
                // without it; see FrameInterpolationGovernor.
                let scenePass = temporalPass?.depth ?? spatialPass?.depth
                let pixels = drawableWidth * drawableHeight
                let times = gpuBusy.withLock { $0 }
                interpolationStatus = interpolationGovernor.update(
                    sceneMs: times.sceneMs,
                    interpolationMs: times.interpolationCostMs(pixels: pixels,
                                                               fallbackNsPerPixel: storedInterpolationNsPerPixel),
                    refreshMs: displayRefreshInterval * 1000, plainFrameFloorMs: Self.plainFrameFloorMs,
                    pairShare: interpolatedPairShare, now: drawStartTime)
                interpolationRendersAhead = times.sceneMs + times.interpolateMs > displayRefreshInterval * 800
                if interpolationStatus == .active || !Self.fiGovernorStandsDown {
                    interpolationTarget = frameInterpolator.prepare(
                        inputWidth: scenePass?.width ?? drawableWidth, inputHeight: scenePass?.height ?? drawableHeight,
                        outputWidth: drawableWidth, outputHeight: drawableHeight)
                    // The status says what this frame does, not what was decided.
                    interpolationStatus = interpolationTarget != nil ? .active
                        : (frameInterpolator.buildFailed ? .unavailable : .standby)
                }
            }
        } else {
            interpolationGovernor.reset()
            interpolationMemoryDenied = false
        }
        if interpolationTarget == nil { frameInterpolator.invalidate() }
        if interpolationStatus == .off || interpolationStatus == .lowMemory, pendingPresents.isEmpty {
            frameInterpolator.release()
            interpolationMotionTexture = nil
        }
        // Decided afresh where it cannot run at all; a stand-down keeps what
        // it learned about cuts, or it would re-engage only to relearn it.
        if interpolationStatus == .off || interpolationStatus == .filterLayers {
            interpolatedPairShare = 1
        }
        let learnsCuts = interpolationStatus != .off
        if interpolationTarget == nil {
            interpolationRendersAhead = false
            // This frame goes straight to a drawable: the images still
            // waiting for one come first.
            guard pendingPresents.isEmpty else { return }
        }
        publishInterpolationStatus(interpolationStatus, appModel: appModel)

        let inFlightWaitTraceState = RenderTrace.begin("InFlight Wait")
        let inFlightWaitResult = inFlightSemaphore.wait(timeout: .now())
        RenderTrace.end("InFlight Wait", inFlightWaitTraceState)
        guard inFlightWaitResult == .success else { fiStats.noSlot += 1; return }

        let nextDrawable: CAMetalDrawable?
        if interpolationTarget != nil {
            nextDrawable = nil
        } else {
        #if os(iOS) || os(macOS)
        // MetalKit calls the delegate on the main run loop, so perform the
        // potentially blocking CAMetalLayer wait away from the UI thread. A
        // prefetched drawable is always a size behind during a window drag, so
        // acquire inline there to keep content tracking the window.
        if isLiveResizing {
            drawableProvider.discardReady()
            nextDrawable = metalLayer.nextDrawable()
        } else {
            nextDrawable = drawableProvider.takeOrRequest(width: drawableWidth, height: drawableHeight)
        }
        #else
        nextDrawable = metalLayer.nextDrawable()
        #endif
        }
        let drawable = nextDrawable
        // If no drawable is prefetched yet, skip this display-link tick
        // instead of blocking touch delivery.
        //
        // This frame's upscaler targets and output size were computed from
        // `drawableSize`. During a live resize the layer can briefly hand back a
        // drawable whose texture lags that size; skip the rare mismatched frame
        // rather than blit at the wrong scale — the next frame re-syncs.
        guard let blitDestination = interpolationTarget ?? drawable?.texture,
              blitDestination.width == drawableWidth,
              blitDestination.height == drawableHeight else {
            inFlightSemaphore.signal()
            return
        }
        guard let commandBuffer = commandQueue.makeCommandBuffer() else {
            inFlightSemaphore.signal()
            return
        }
        // Traces this command buffer's commit→completion latency regardless of
        // which of the frame's several `commandBuffer.commit()` call sites ends
        // up firing.
        RenderTrace.traceGPU("GPU Frame", commandBuffer: commandBuffer)

        // Convolution and centered edge samples need a readable source; other native frames draw directly.
        let convolutionEffect = sceneFrame.settings.convolutionEffect
        // Two or more Post Processing layers: one pass each, after the scene.
        let filterStack = sceneFrame.settings.usesFilterStack ? sceneFrame.settings.filterLayers : []
        let needsOutputFilter = blitPipelineState != nil
            && (!filterStack.isEmpty || resolved(convolutionEffect).isActive
                || sceneFrame.settings.colorSchemeParams.edgeDetectionEnabled != 0)
        // A `// @sky` layer (God Rays) reads the scene's depth after the scene pass.
        let stackReadsDepth = filterStack.contains { $0.custom.map { CustomFilterPipelines.readsSceneDepth($0.effect) } ?? false }

        // With no scaler the scene is one point-sampled ray per pixel, so every
        // edge is a stair-step. Unless Antialiasing is off it is drawn into a
        // side target and antialiased on its way to the drawable (or to the
        // output filters): the pass the single-frame upscales already run.
        let nativeAntialias = temporalPass == nil && spatialPass == nil
            ? planEdgeAntialias(width: drawableWidth, height: drawableHeight,
                                format: blitDestination.pixelFormat)
            : nil

        // A native-resolution frame needs its depth afterwards for a layer
        // that reads it, or for the motion vectors of a generated frame.
        let probesSurface = appModel.renderSettings.zoomToSurfaceEnabled
        if !probesSurface { surfaceDistance.withLock { $0 = nil } }
        let keepsNativeDepth = stackReadsDepth || interpolationTarget != nil || probesSurface

        // The direct (native-resolution) path renders straight into the drawable
        // and needs the drawable-sized depth target.
        let directPassDescriptor: MTLRenderPassDescriptor?
        if temporalPass == nil, spatialPass == nil, !needsOutputFilter, nativeAntialias == nil {
            guard let depth = depthTexture(width: drawableWidth, height: drawableHeight,
                                           readable: keepsNativeDepth) else {
                inFlightSemaphore.signal()
                return
            }
            directPassDescriptor = makeOffscreenRenderPassDescriptor(color: blitDestination, depth: depth,
                                                                     storeDepth: keepsNativeDepth)
        } else {
            directPassDescriptor = nil
        }

        #if os(iOS)
        if !startupThrottleEnded {
            commandBuffer.addCompletedHandler { [startupGPU] buffer in
                let seconds = max(0, buffer.gpuEndTime - buffer.gpuStartTime)
                startupGPU.withLock { $0 = (CACurrentMediaTime(), seconds) }
            }
        }
        #endif

        // One handler for the in-flight gate, GPU time and error recovery: it is
        // the only one that signals the semaphore.
        commandBuffer.addCompletedHandler { [inFlightSemaphore, gpuFrameMsHolder, gpuBusy, renderLogger, gpuErrorRecovery] buffer in
            inFlightSemaphore.signal()
            let busyMs = gpuBusy.withLock { times -> Double? in
                guard let ms = times.busyMs(buffer) else { return nil }
                GPUBusyTimes.smooth(&times.sceneMs, ms)
                return ms
            }
            if let ms = busyMs {
                // Smooth on every frame (not just upscaled ones) so the HUD has a
                // GPU-cost reading at native resolution too.
                gpuFrameMsHolder.withLock { smoothed in
                    smoothed = smoothed <= 0 ? ms : smoothed + (ms - smoothed) * 0.1
                }
            }
            // On a command-buffer error, log and arm the recovery skip so
            // submission-ignored cascades can drain.
            if buffer.status == .error {
                renderLogger.error("Command buffer error: \(buffer.error?.localizedDescription ?? "unknown", privacy: .public)")
                gpuErrorRecovery.withLock { $0 = Self.gpuErrorRecoveryFrameCount }
            }
        }

        let frameSlot = uniformBufferIndex
        let uniformBuffer = uniformBuffers[frameSlot]
        uniformBufferIndex = (uniformBufferIndex + 1) % uniformBuffers.count
        // Difference of Gaussians sizes its blur to the upscale the frame
        // went through (display pixels per rendered pixel). The Basic
        // upscale hands over the rendered image itself, whose pixels the
        // filter's offsets are already measured in.
        let outputUpscaleFactor: Float = (temporalPass != nil || spatialPass != nil)
            ? 1 / max(resolutionScale, 0.01) : 1
        let tapConvolution = needsOutputFilter && filterStack.isEmpty
            ? tapConvolutionFilter.prepare(convolutionEffect, device: device,
                                           format: blitDestination.pixelFormat,
                                           upscaleFactor: outputUpscaleFactor)
            : nil
        // Single-frame upscales may antialias the rendered image before the
        // scaler reads it.
        let preUpscale = spatialPass.flatMap { planPreUpscale(scalerInput: $0.color) }
        publishUpscalerPath(
            temporalPass != nil ? "Temporal" : (usesBasicUpscale ? "Basic" : (spatialPass != nil ? "Spatial" : "Direct")),
            smoothsEdges: preUpscale != nil || nativeAntialias != nil,
            appModel: appModel
        )
        let jitterPixels = temporalPass != nil ? nextTemporalJitter() : .zero
        var blitParams = writeUniforms(
            to: uniformBuffer,
            appModel: appModel,
            frame: sceneFrame,
            jitterPixels: jitterPixels,
            deferEdgeDetection: directPassDescriptor == nil,
            resolveUsesTaps: tapConvolution != nil,
            omitsSceneEdge: !filterStack.isEmpty
        )

        let selectedBlit = (temporalPass != nil || spatialPass != nil || needsOutputFilter)
            ? blitPipelineState.map {
                blitSpecializer.select(params: blitParams, fallback: $0,
                                       format: blitDestination.pixelFormat,
                                       now: ProcessInfo.processInfo.systemUptime,
                                       bakingEnabled: sceneFrame.settings.bakeStableShaderParameters)
            } : nil

        // Step profiling: zero this slot's counters before the GPU accumulates
        // into them, then read back the converged-ray average once the frame
        // completes. When off we still bind the buffer (the shader argument is
        // declared) but pay only one bool read, and push 0 so the HUD clears.
        let benchBuffer = benchCounterBuffers[frameSlot]
        let collectSteps = BenchmarkManager.shared.shouldCollectSteps
        if collectSteps {
            memset(benchBuffer.contents(), 0, MemoryLayout<UInt32>.stride * Self.benchCounterWords)
        }
        commandBuffer.addCompletedHandler { [avgStepsHolder, benchBuffer, collectSteps] _ in
            guard collectSteps else { avgStepsHolder.withLock { $0 = 0 }; return }
            let counters = benchBuffer.contents().bindMemory(to: UInt32.self, capacity: 2)
            let hitCount = counters[1]
            let avg = hitCount > 0 ? Double(counters[0]) / Double(hitCount) : 0
            avgStepsHolder.withLock { $0 = avg }
        }

        // Feed the in-app benchmark sweep (Settings, Run Benchmark Sweep). Only
        // the visionOS renderer did, so on iPhone, iPad and Mac a sweep ended
        // with no frames. A sample is the frame as shipped: the path names the
        // upscaler, the physical size is what the scene pass rendered.
        let sweepDrawTime = CACurrentMediaTime()
        let sweepFrameMs = (sweepDrawTime - sweepLastDrawTime) * 1000.0
        sweepLastDrawTime = sweepDrawTime
        if BenchmarkManager.shared.isCapturing {
            let rendered = temporalPass?.color ?? spatialPass?.color
            let sample = (
                path: "viewport-" + (temporalPass != nil ? "temporal" : (usesBasicUpscale ? "basic"
                    : (spatialPass != nil ? "spatial" : "direct"))) + (preUpscale != nil || nativeAntialias != nil ? "+aa" : ""),
                renderWidth: rendered?.width ?? drawableWidth,
                renderHeight: rendered?.height ?? drawableHeight,
                // Up to here: the scene frame, uniforms and pass selection.
                cpuMs: (sweepDrawTime - drawStartTime) * 1000.0,
                // A gap this long is a pause between frames, not a frame.
                frameMs: sweepFrameMs < 250 ? sweepFrameMs : 0,
                iterations: sceneFrame.settings.fractalIterations,
                raySteps: sceneFrame.settings.maxRaySteps,
                generation: sceneFrame.sceneGeneration)
            commandBuffer.addCompletedHandler { [benchBuffer, collectSteps] buffer in
                let gpuMs = (buffer.gpuEndTime - buffer.gpuStartTime) * 1000.0
                var steps: Double?
                if collectSteps {
                    let counters = benchBuffer.contents().bindMemory(to: UInt32.self, capacity: 2)
                    steps = counters[1] > 0 ? Double(counters[0]) / Double(counters[1]) : nil
                }
                BenchmarkManager.shared.recordSample(
                    gpuMs: gpuMs > 0 ? gpuMs : nil, cpuMs: sample.cpuMs, frameTimeMs: sample.frameMs,
                    iterationsAvg: steps, renderPath: sample.path,
                    drawableWidth: drawableWidth, drawableHeight: drawableHeight,
                    tileSize: 0, iters: sample.iterations, raySteps: sample.raySteps, views: 1,
                    sceneGeneration: sample.generation,
                    physicalWidth: sample.renderWidth, physicalHeight: sample.renderHeight,
                    iterationCollection: collectSteps)
            }
        }

        let framePacingTracker = self.framePacingTracker
        // Only count successfully rendered frames submitted for display.
        // Other buffers may be committed to release an in-flight slot. Measure
        // intervals between GPU completions, including idle time, rather than
        // inverse GPU cost.
        func presentFrame() {
            commandBuffer.addCompletedHandler { buffer in
                guard buffer.status == .completed else { return }
                let end = buffer.gpuEndTime
                let time = end.isFinite && end > 0 ? end : CACurrentMediaTime()
                framePacingTracker.withLock { $0.recordRenderCompletion(at: time) }
            }
            if let drawable { commandBuffer.present(drawable) }
        }

        #if !targetEnvironment(simulator)
        // The iPad Simulator SDK has no presentation callbacks.
        let submittedSceneGeneration = sceneFrame.sceneGeneration
        drawable?.addPresentedHandler { drawable in
            let event = framePacingTracker.withLock { tracker in
                tracker.recordPresentation(at: drawable.presentedTime)
            }
            // Xcode's main-thread hang detector cannot see pauses caused by a
            // blocked render/compiler thread. Emit presentation truth instead:
            // this measures the gap between frames the user actually saw.
            if event.didRecordHitch, event.lastFrameGapMs >= 100 {
                print(
                    "⚠️ Presented-frame pause: " +
                    "\(Int(event.lastFrameGapMs.rounded()))ms, " +
                    "sceneGeneration=\(submittedSceneGeneration)"
                )
            }
        }
        #endif

        // The Verified Engine trial draws the scene pass. Choosing this renderer's own pipeline would also build new shaders
        // for it, so that waits until it draws again.
        trialEngine = engineTrial.engine(for: sceneFrame.settings, uniformBuffer.contents().bindMemory(to: UniformsArray.self, capacity: 1).pointee.uniforms.0, bakeRequest: appModel.shaderBakeRequests.load(ordering: .relaxed), device: device)
        if trialEngine != nil { appModel.shaderStatus = engineTrial.shaderStatus }
        defer { trialEngine = nil }
        // The Standard Engine would leave the scene's formula or effect out. The last picture stays until it can draw them.
        if trialEngine == nil, sceneFrame.settings.lacksShader, !appModel.lacksStandardShaderForGood {
            if !appModel.awaitsStandardShader { Task { @MainActor in appModel.compileMissingStandardShader() } }
            appModel.shaderStatus = ShaderStatus(level: .compiling, isBuilding: true)
            commandBuffer.commit()
            return
        }
        guard let activePipeline = trialEngine != nil ? genericPipelineSlot.current : resolveActivePipeline(appModel: appModel, uniformBuffer: uniformBuffer) else {
            // Cannot happen after the top-of-frame guard, but keep the in-flight
            // gate balanced: the completed handler above signals on commit.
            commandBuffer.commit()
            return
        }
        attachWarpStackJudgeSample(commandBuffer)
        if let temporalPass, let selectedBlit, let motionPipelineState {
            // 1. Raymarch into the low-resolution offscreen target. Depth is
            //    stored (not discarded) so the motion pass + scaler can read it.
            let offscreenDescriptor = makeOffscreenRenderPassDescriptor(color: temporalPass.color,
                                                                        depth: temporalPass.depth,
                                                                        storeDepth: true)
            guard encodeRaymarchPass(commandBuffer: commandBuffer, descriptor: offscreenDescriptor, pipeline: activePipeline,
                                     uniformBuffer: uniformBuffer, benchBuffer: benchBuffer) else {
                commandBuffer.commit()
                return
            }

            // 2. Motion-vector pass: reconstruct world position from depth and
            //    reproject through the previous frame's view-projection.
            guard encodeMotionPass(commandBuffer: commandBuffer, pipeline: motionPipelineState,
                                   depth: temporalPass.depth, motion: temporalPass.motion) else {
                commandBuffer.commit()
                return
            }

            // 3. MetalFX temporal upscale → full-resolution output. Reset history
            //    when temporal scaling has just (re)engaged.
            let wantsDirect = Self.metalFXDirectOutput && !needsOutputFilter && tapConvolution == nil
                && interpolationTarget == nil
            let wroteDrawable = temporalUpscaler.encode(commandBuffer: commandBuffer,
                                                        jitterPixels: jitterPixels,
                                                        forceReset: !wasTemporalActive,
                                                        outputOverride: wantsDirect ? blitDestination : nil)
            if Self.metalFXDirectOutput, loggedMetalFXDirect != wroteDrawable {
                loggedMetalFXDirect = wroteDrawable
                print("🧪 MetalFX direct output: \(wroteDrawable ? "on" : "off") wanted=\(wantsDirect) drawableUsage=\(blitDestination.usage.rawValue) format=\(blitDestination.pixelFormat.rawValue)")
            }

            // 4. Blit the upscaled output to the drawable.
            guard wroteDrawable || encodeResolve(commandBuffer: commandBuffer, source: temporalPass.output, destination: blitDestination,
                                selected: selectedBlit, params: &blitParams, taps: tapConvolution,
                                filterStack: filterStack, upscaleFactor: outputUpscaleFactor,
                                filterFrame: filterFrame(uniformBuffer, depth: temporalPass.depth, stack: filterStack)) else {
                commandBuffer.commit()
                return
            }

            wasTemporalActive = true
        } else if let spatialPass, let selectedBlit {
            // 1. Raymarch into the low-resolution offscreen target.
            let offscreenDescriptor = makeOffscreenRenderPassDescriptor(color: preUpscale?.sceneColor ?? spatialPass.color,
                                                                        depth: spatialPass.depth,
                                                                        storeDepth: keepsNativeDepth)
            guard encodeRaymarchPass(commandBuffer: commandBuffer, descriptor: offscreenDescriptor, pipeline: activePipeline,
                                     uniformBuffer: uniformBuffer, benchBuffer: benchBuffer),
                  encodePreUpscale(preUpscale, commandBuffer: commandBuffer,
                                   scalerInput: spatialPass.color) else {
                commandBuffer.commit()
                return
            }

            // 2. MetalFX spatial upscale → full-resolution output.
            if !usesBasicUpscale {
                spatialUpscaler.encode(commandBuffer: commandBuffer)
            }

            // 3. Blit the upscaled output to the drawable.
            guard encodeResolve(commandBuffer: commandBuffer, source: spatialPass.output, destination: blitDestination,
                                selected: selectedBlit, params: &blitParams, taps: tapConvolution,
                                filterStack: filterStack, upscaleFactor: outputUpscaleFactor,
                                filterFrame: filterFrame(uniformBuffer, depth: spatialPass.depth, stack: filterStack)) else {
                commandBuffer.commit()
                return
            }

            wasTemporalActive = false
        } else if needsOutputFilter, let selectedBlit,
                  let sourceTexture = ensureNativePostProcessTexture(for: blitDestination),
                  let depth = depthTexture(width: drawableWidth, height: drawableHeight,
                                           readable: keepsNativeDepth) {
            let offscreenDescriptor = makeOffscreenRenderPassDescriptor(color: nativeAntialias?.sceneColor ?? sourceTexture,
                                                                        depth: depth,
                                                                        storeDepth: keepsNativeDepth)
            guard encodeRaymarchPass(commandBuffer: commandBuffer, descriptor: offscreenDescriptor, pipeline: activePipeline,
                                     uniformBuffer: uniformBuffer, benchBuffer: benchBuffer),
                  encodePreUpscale(nativeAntialias, commandBuffer: commandBuffer, scalerInput: sourceTexture) else {
                commandBuffer.commit()
                return
            }

            // Blit the raymarch output through the output filters to the drawable.
            guard encodeResolve(commandBuffer: commandBuffer, source: sourceTexture, destination: blitDestination,
                                selected: selectedBlit, params: &blitParams, taps: tapConvolution,
                                filterStack: filterStack, upscaleFactor: outputUpscaleFactor,
                                filterFrame: filterFrame(uniformBuffer, depth: depth, stack: filterStack)) else {
                commandBuffer.commit()
                return
            }

            wasTemporalActive = false
        } else if let nativeAntialias,
                  let depth = depthTexture(width: drawableWidth, height: drawableHeight,
                                           readable: keepsNativeDepth) {
            // Native resolution, antialiased straight into the drawable.
            let offscreenDescriptor = makeOffscreenRenderPassDescriptor(color: nativeAntialias.sceneColor, depth: depth,
                                                                        storeDepth: keepsNativeDepth)
            guard encodeRaymarchPass(commandBuffer: commandBuffer, descriptor: offscreenDescriptor, pipeline: activePipeline,
                                     uniformBuffer: uniformBuffer, benchBuffer: benchBuffer),
                  encodePreUpscale(nativeAntialias, commandBuffer: commandBuffer, scalerInput: blitDestination) else {
                commandBuffer.commit()
                return
            }

            wasTemporalActive = false
        } else if let directPassDescriptor {
            guard encodeRaymarchPass(commandBuffer: commandBuffer, descriptor: directPassDescriptor, pipeline: activePipeline,
                                     uniformBuffer: uniformBuffer, benchBuffer: benchBuffer) else {
                commandBuffer.commit()
                return
            }

            wasTemporalActive = false
        }

        if probesSurface {
            encodeSurfaceProbe(commandBuffer: commandBuffer, slot: frameSlot,
                               depth: temporalPass?.depth ?? spatialPass?.depth ?? depthTexture)
        }

        // Generate the frame between the last one and this one.
        let interpolationBuffer = encodeInterpolation(
            sceneBuffer: commandBuffer, target: interpolationTarget,
            depth: temporalPass?.depth ?? spatialPass?.depth ?? depthTexture, temporalMotion: temporalPass?.motion,
            jitterPixels: jitterPixels, frameMs: sweepFrameMs, learnsCuts: learnsCuts)

        presentFrame()
        if Self.fiLog, drawable != nil {
            fiStats.singles += 1
            logInterpolationCounts(hold: 0)
        }
        commandBuffer.commit()
        interpolationBuffer?.commit()
    }

    /// Zoom to Surface: copies the depths in the middle of the frame, drawn
    /// by either engine, and turns them into a distance when the frame is done.
    private func encodeSurfaceProbe(commandBuffer: MTLCommandBuffer, slot: Int, depth: MTLTexture?) {
        let side = SurfaceZoom.side, bytes = side * side * MemoryLayout<Float>.stride
        guard let depth, depth.pixelFormat == .depth32Float, depth.storageMode != .memoryless,
              depth.width >= side, depth.height >= side else { return }
        if surfaceProbeBuffers[slot] == nil {
            surfaceProbeBuffers[slot] = device.makeBuffer(length: bytes, options: .storageModeShared)
        }
        guard let buffer = surfaceProbeBuffers[slot], let blit = commandBuffer.makeBlitCommandEncoder() else { return }
        blit.copy(from: depth, sourceSlice: 0, sourceLevel: 0,
                  sourceOrigin: MTLOrigin(x: (depth.width - side) / 2, y: (depth.height - side) / 2, z: 0),
                  sourceSize: MTLSize(width: side, height: side, depth: 1),
                  to: buffer, destinationOffset: 0,
                  destinationBytesPerRow: side * MemoryLayout<Float>.stride, destinationBytesPerImage: bytes)
        blit.endEncoding()
        let contents = UnsafeSendableBuffer(buffer)
        commandBuffer.addCompletedHandler { [surfaceDistance] finished in
            guard finished.status == .completed else { return }
            let depths = UnsafeBufferPointer(start: contents.buffer.contents().assumingMemoryBound(to: Float.self),
                                             count: side * side)
            let distance = SurfaceZoom.distance(depths: depths, near: Self.projectionNearZ, far: Self.projectionFarZ)
            surfaceDistance.withLock { $0 = distance }
        }
    }

    private struct UnsafeSendableBuffer: @unchecked Sendable {
        let buffer: MTLBuffer
        init(_ buffer: MTLBuffer) { self.buffer = buffer }
    }

    /// Screen-space motion from depth: each pixel's position, reprojected
    /// through the previous frame's view-projection.
    private func encodeMotionPass(commandBuffer: MTLCommandBuffer, pipeline: MTLRenderPipelineState,
                                  depth: MTLTexture, motion: MTLTexture) -> Bool {
        encodePostPass(commandBuffer: commandBuffer, destination: motion) { encoder in
            encoder.setRenderPipelineState(pipeline)
            encoder.setFragmentTexture(depth, index: 0)
            var params = motionProjection.params
            encoder.setFragmentBytes(&params, length: MemoryLayout<ViewportMotionParams>.stride, index: 0)
        }
    }

    /// Generates the frame between the last one and the one just landed in
    /// `target`, and queues both for flushPendingPresent. In a command buffer
    /// of its own, which the caller commits after the scene's, so its GPU
    /// time is measured apart from the scene's: the governor compares the
    /// two. Without a `target` it only learns how often frames are cut.
    /// Motion vectors the temporal upscaler has not already made go into
    /// `sceneBuffer`.
    private func encodeInterpolation(sceneBuffer: MTLCommandBuffer, target: MTLTexture?,
                                     depth: MTLTexture?, temporalMotion: MTLTexture?,
                                     jitterPixels: SIMD2<Float>, frameMs: Double,
                                     learnsCuts: Bool) -> MTLCommandBuffer? {
        let interval = min(max(frameMs / 1000.0, 1.0 / 240.0), 1.0)
        // A pause is not motion to fill in.
        let cut = interpolationCut || interval > 0.25
        interpolationCut = false
        guard let target else {
            if learnsCuts { interpolatedPairShare += ((cut ? 0 : 1) - interpolatedPairShare) * 0.05 }
            return nil
        }
        guard let depth,
              let motion = temporalMotion ?? encodeInterpolationMotion(commandBuffer: sceneBuffer, depth: depth),
              let buffer = commandQueue.makeCommandBuffer(),
              let frame = frameInterpolator.encode(
                commandBuffer: buffer, depth: depth, motion: motion,
                jitterPixels: jitterPixels,
                back: Float(FrameInterpolationGovernor.generatedLead(pairRefreshes: interpolationGovernor.pairRefreshes)),
                deltaTime: Float(interval),
                fieldOfViewDegrees: Self.projectionFovY * 180 / .pi,
                nearPlane: Self.projectionNearZ, farPlane: Self.projectionFarZ, reset: cut) else { return nil }
        // Every buffer is timed, so its GPU time is not booked to the scene
        // buffer behind it; only one that produced a frame to show counts as
        // the cost of interpolating.
        let generated = frame.interpolated != nil
        let pixels = target.width * target.height
        interpolatedPairShare += ((generated ? 1 : 0) - interpolatedPairShare) * 0.05
        buffer.addCompletedHandler { [gpuBusy] buffer in
            gpuBusy.withLock { times in
                guard let ms = times.busyMs(buffer), generated else { return }
                times.measuring(at: pixels)
                GPUBusyTimes.smooth(&times.interpolateMs, ms)
            }
        }
        if generated { rememberInterpolationCost(pixels: pixels) }
        // The pair's refreshes are shared between its two frames. The pair
        // length comes from GPU time, never from the time between draws: that
        // time includes these very holds, so one hitch used to lengthen them
        // for seconds and leave the GPU idle. A millisecond short, so a
        // refresh is not missed by a hair.
        let holds = FrameInterpolationGovernor.holds(pairRefreshes: interpolationGovernor.pairRefreshes)
        let isReady = OSAllocatedUnfairLock(initialState: false)
        buffer.addCompletedHandler { _ in isReady.withLock { $0 = true } }
        if let image = frame.interpolated {
            // It waits out the last rendered frame's share of the pair, and
            // the rendered one waits out its share.
            pendingPresents.append(PendingPresent(
                image: image, generated: true, isPaired: true,
                hold: Double(holds.rendered) * displayRefreshInterval - 0.001, isReady: isReady))
        }
        pendingPresents.append(PendingPresent(
            image: frame.color, generated: false, isPaired: generated,
            hold: Double(holds.generated) * displayRefreshInterval - 0.001, isReady: isReady))
        return buffer
    }

    private func encodeInterpolationMotion(commandBuffer: MTLCommandBuffer, depth: MTLTexture) -> MTLTexture? {
        if interpolationMotionTexture?.width != depth.width || interpolationMotionTexture?.height != depth.height {
            interpolationMotionTexture = MetalFXTextureSupport.makeTexture(
                device: device, width: depth.width, height: depth.height, format: ViewportTemporalUpscaler.motionFormat,
                usage: [.renderTarget, .shaderRead], depthFormat: depthPixelFormat, label: "frame-interpolation-motion")
        }
        guard let motion = interpolationMotionTexture, let motionPipelineState,
              encodeMotionPass(commandBuffer: commandBuffer, pipeline: motionPipelineState,
                               depth: depth, motion: motion) else { return nil }
        return motion
    }

    /// For tests: whether interpolation's display-size textures exist.
    var interpolationHoldsTextures: Bool { frameInterpolator.holdsTextures }

    /// The system asked for memory back: stop interpolating. The next frame
    /// frees its textures.
    func handleMemoryWarning() {
        if frameInterpolator.holdsTextures { interpolationMemoryDenied = true }
    }

    /// THRESHOLD_FI_LOG: one line a second of what was rendered and shown.
    private func logInterpolationCounts(hold: CFTimeInterval) {
        let now = CACurrentMediaTime()
        guard now - fiStats.start >= 1 else { return }
        let shown = fiPresented.withLock { t in defer { t = [] }; return t }.sorted { $0.time < $1.time }
        // Each gap is how long the frame before it stayed up: g generated, r rendered.
        let holds = zip(shown, shown.dropFirst()).map {
            "\($0.generated ? "g" : "r")\(Int((($1.time - $0.time) * 1000).rounded()))"
        }
        let times = gpuBusy.withLock { $0 }
        let cost = times.interpolationCostMs(pixels: Int(drawableSize.width * drawableSize.height),
                                             fallbackNsPerPixel: storedInterpolationNsPerPixel)
        let gain = FrameInterpolationGovernor.gain(sceneMs: times.sceneMs, interpolationMs: cost,
                                                   refreshMs: displayRefreshInterval * 1000,
                                                   plainFrameFloorMs: Self.plainFrameFloorMs,
                                                   pairShare: interpolatedPairShare)
        print("🧪 FI \(publishedInterpolationStatus?.rawValue ?? "-") path=\(publishedUpscalerPath ?? "-")"
              + " pairs=\(fiStats.pairs) singles=\(fiStats.singles) shown=\(shown.count)"
              + " ticks=\(fiStats.ticks) blocked=\(fiStats.blockedTicks) noSlot=\(fiStats.noSlot)"
              + String(format: " sceneMs=%.1f interpMs=%.1f copyMs=%.1f gain=%.2f", times.sceneMs, times.interpolateMs, times.presentMs, gain)
              + " refreshes=\(interpolationGovernor.pairRefreshes) holdMs=\(Int(hold * 1000))"
              + " holds=\(holds.prefix(24).joined(separator: " "))")
        fiStats = (now, 0, 0, 0, 0, 0)
    }

    /// Keeps the measured cost per pixel for the next launch, once it has
    /// settled away from the stored figure.
    private func rememberInterpolationCost(pixels: Int) {
        let times = gpuBusy.withLock { $0 }
        guard times.interpolateMs > 0, times.presentMs > 0, times.measuredPixels == pixels, pixels > 0 else { return }
        let nsPerPixel = (times.interpolateMs + times.presentMs) * 1e6 / Double(pixels)
        guard abs(nsPerPixel - storedInterpolationNsPerPixel) > 0.2 * storedInterpolationNsPerPixel else { return }
        storedInterpolationNsPerPixel = nsPerPixel
        UserDefaults.standard.set(nsPerPixel, forKey: Self.interpolationCostKey)
    }

    private func publishInterpolationStatus(_ status: FrameInterpolationStatus, appModel: AppModel) {
        guard publishedInterpolationStatus != status else { return }
        publishedInterpolationStatus = status
        Task { @MainActor [weak appModel] in
            appModel?.renderMetrics.frameInterpolationStatus = status
        }
    }

    /// Shows the next image of a frame-interpolated pair: the generated
    /// in-between one, then the rendered one, sharing the pair's refreshes.
    /// Each is copied into a drawable in a command buffer of its own, and
    /// takes that drawable only once the GPU has finished the image, one a
    /// tick. A layer has three drawables. Taking a pair's two at once, or
    /// holding one through a raymarch, left none free: on an iPhone 18 Pro Max
    /// a pair due every 2 refreshes then took 4, one image up for 8 ms and
    /// the next for 25 (Dec 2026).
    private func flushPendingPresent() {
        guard let pending = pendingPresents.first else { return }
        guard pending.image.width == Int(drawableSize.width), pending.image.height == Int(drawableSize.height),
              let copyPipeline = blitPipelineState else {
            // The view was resized since: nothing of that size can be shown.
            pendingPresents = []
            frameInterpolator.invalidate()
            return
        }
        guard pending.isReady.withLock({ $0 }),
              let drawable = drawableProvider.takeOrRequest(width: pending.image.width,
                                                            height: pending.image.height) else { return }
        pendingPresents.removeFirst()
        var copyParams = ViewportBlitParams()
        guard let commandBuffer = commandQueue.makeCommandBuffer(),
              // A drawable nothing was drawn into is not shown.
              encodePostPass(commandBuffer: commandBuffer, destination: drawable.texture, bind: { encoder in
                  encoder.setRenderPipelineState(copyPipeline)
                  encoder.setFragmentTexture(pending.image, index: 0)
                  encoder.setFragmentBytes(&copyParams, length: MemoryLayout<ViewportBlitParams>.stride, index: 0)
              }) else { return }
        let generated = pending.generated
        let isPaired = pending.isPaired
        #if targetEnvironment(simulator)
        commandBuffer.present(drawable)
        #else
        let logs = Self.fiLog
        drawable.addPresentedHandler { [framePacingTracker, fiPresented] drawable in
            _ = framePacingTracker.withLock {
                $0.recordPresentation(at: drawable.presentedTime, generated: generated)
            }
            if logs { fiPresented.withLock { $0.append((drawable.presentedTime, generated)) } }
        }
        if isPaired {
            commandBuffer.present(drawable, afterMinimumDuration: pending.hold)
        } else {
            commandBuffer.present(drawable)
        }
        #endif
        commandBuffer.addCompletedHandler { [gpuBusy] buffer in
            gpuBusy.withLock { times in
                // Two copies to a pair.
                if let ms = times.busyMs(buffer), isPaired { GPUBusyTimes.smooth(&times.presentMs, ms * 2) }
            }
        }
        if Self.fiLog, !generated {
            if isPaired { fiStats.pairs += 1 } else { fiStats.singles += 1 }
            logInterpolationCounts(hold: pending.hold)
        }
        commandBuffer.commit()
    }

    private func publishUpscalerPath(_ path: String, smoothsEdges: Bool, appModel: AppModel) {
        guard publishedUpscalerPath != path || publishedSmoothsEdges != smoothsEdges else { return }
        publishedUpscalerPath = path
        publishedSmoothsEdges = smoothsEdges
        Task { @MainActor [weak appModel] in
            appModel?.renderMetrics.upscalerPath = path
            appModel?.renderMetrics.smoothsEdges = smoothsEdges
        }
    }

    /// Encodes one complete raymarch render pass plus the march-guide work
    /// around it: clear this frame's guide cells, draw, then reduce them into
    /// the pyramid the next frame reads. Shared by every viewport path (direct,
    /// upscaled, filtered, benchmark). Returns false when the render encoder
    /// could not be created; nothing was drawn.
    private func encodeRaymarchPass(commandBuffer: MTLCommandBuffer,
                                    descriptor: MTLRenderPassDescriptor,
                                    pipeline: MTLRenderPipelineState,
                                    uniformBuffer: MTLBuffer,
                                    benchBuffer: MTLBuffer) -> Bool {
        let target = descriptor.colorAttachments[0].texture
        let uniforms = uniformBuffer.contents().bindMemory(to: UniformsArray.self, capacity: 1).pointee.uniforms.0
        if let trialEngine {
            do {
                try trialEngine.encode(uniforms, into: descriptor, to: commandBuffer)
                engineTrial.drew(width: target?.width ?? 0, height: target?.height ?? 0)
                marchGuide.invalidate()
                return true
            } catch { engineTrial.fail(error) }
        }
        let guideParams = marchGuide.beginFrame(uniforms: uniforms,
                                                width: target?.width ?? 1,
                                                height: target?.height ?? 1)
        marchGuide.encodeClear(commandBuffer: commandBuffer)
        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: descriptor) else {
            marchGuide.invalidate()
            return false
        }
        marchGuide.bind(to: encoder, params: guideParams)
        encodeRaymarch(into: encoder, pipeline: pipeline, uniformBuffer: uniformBuffer, benchBuffer: benchBuffer)
        encoder.endEncoding()
        marchGuide.encodeReduce(commandBuffer: commandBuffer)
        return true
    }

    /// Encodes the raymarch draw into an active render encoder.
    private func encodeRaymarch(into encoder: MTLRenderCommandEncoder,
                                pipeline: MTLRenderPipelineState,
                                uniformBuffer: MTLBuffer,
                                benchBuffer: MTLBuffer) {
        encoder.setRenderPipelineState(pipeline)
        encoder.setDepthStencilState(depthState)
        // The raymarch proxy is a radius-100 ellipsoid drawn from the inside; the
        // camera sits at its center and we shade the far wall it points at. "Zoom"
        // scales that proxy by effectiveScale (detailScale up to 40), so when zoomed
        // in the far wall recedes past the fixed projection far plane (farZ = 500)
        // and the rasterizer clips the very center triangles the forward rays need —
        // punching a background hole that widens as you zoom. Clamp depth instead of
        // clipping so the proxy always covers the screen; the fragment shader writes
        // its own per-pixel hit depth anyway, so clamped proxy z is inert.
        // The mono vertex shader also clamps far depth, preserving proxy coverage
        // on Simulator, where this API aborts under validation.
        if Self.supportsDepthClamp {
            encoder.setDepthClipMode(.clamp)
        }
        for binding in meshBindings {
            encoder.setVertexBuffer(binding.buffer, offset: binding.offset, index: binding.bufferIndex)
        }
        encoder.setVertexBuffer(uniformBuffer, offset: 0, index: BufferIndex.uniforms.rawValue)
        encoder.setFragmentBuffer(uniformBuffer, offset: 0, index: BufferIndex.uniforms.rawValue)
        // fragmentShaderMono declares benchCounters at this index; bind every
        // frame so the argument is satisfied even when profiling is off.
        encoder.setFragmentBuffer(benchBuffer, offset: 0, index: BufferIndex.benchCounters.rawValue)

        for submesh in mesh.submeshes {
            encoder.drawIndexedPrimitives(type: submesh.primitiveType,
                                          indexCount: submesh.indexCount,
                                          indexType: submesh.indexType,
                                          indexBuffer: submesh.indexBuffer.buffer,
                                          indexBufferOffset: submesh.indexBuffer.offset)
        }
    }

    private func makeOffscreenRenderPassDescriptor(color: MTLTexture, depth: MTLTexture, storeDepth: Bool = false) -> MTLRenderPassDescriptor {
        let descriptor = MTLRenderPassDescriptor()
        descriptor.colorAttachments[0].texture = color
        descriptor.colorAttachments[0].loadAction = .clear
        descriptor.colorAttachments[0].storeAction = .store
        descriptor.colorAttachments[0].clearColor = clearColor
        descriptor.depthAttachment.texture = depth
        descriptor.depthAttachment.loadAction = .clear
        descriptor.depthAttachment.storeAction = storeDepth ? .store : .dontCare
        descriptor.depthAttachment.clearDepth = 1.0
        return descriptor
    }

    /// Picks the function-constant–specialized `fragmentShaderMono` pipeline for
    /// the current settings when available, otherwise the generic pipeline.
    /// Kicks off an async build the first time a configuration is seen so future
    /// frames get the fully-unrolled fast path without hitching the render thread.
    /// Updates `appModel.isUsingSpecializedPipeline` (startup waits for it).
    /// While a WarpStackBakeJudge trial runs, report this frame's GPU time to it.
    private func attachWarpStackJudgeSample(_ commandBuffer: MTLCommandBuffer) {
        guard let tag = warpStackTrial else { return }
        commandBuffer.addCompletedHandler { [warpStackJudge = pipelineSelector.judge] buffer in
            let seconds = buffer.gpuEndTime - buffer.gpuStartTime
            warpStackJudge.record(key: tag.key, variant: tag.variant,
                                  gpuMs: buffer.status == .completed && seconds > 0 ? seconds * 1000 : nil)
        }
    }

    private func resolveActivePipeline(appModel: AppModel, uniformBuffer: MTLBuffer? = nil) -> MTLRenderPipelineState? {
        usingParameterLiterals = false
        warpStackTrial = nil
        // No generic pipeline yet: don't queue specialized builds either, so the
        // first-launch compile isn't competing with itself for the GPU compiler.
        guard let genericPipeline = genericPipelineSlot.current else { return nil }
        let settings = evaluatedFrame?.settings ?? appModel.renderSettings.snapshot()
        // Nil for a value music drives: it is read per frame instead.
        let iterations = Self.benchSkipsConstant("iterations") ? nil : settings.bakedIterations
        let fractalType = settings.fractalType.rawValue
        let power = Self.benchSkipsConstant("power") ? nil : settings.bakedMandelbulbPower
        // Match the values written to the per-frame uniforms so feature-off
        // variants can dead-code-eliminate their hot-path branches. Mandelbulb
        // uses the same scene-authored bubble state as external formulas.
        let safetyBubbleEnabled = settings.safetyBubbleEnabled
        let shadowsEnabled = settings.shadowsEnabled
        let sphereProjectionEnabled = settings.compilesSphereProjection
            || (settings.sphereProjectionEnabled && Self.benchSkipsConstant("sphereProjection"))

        // Atomic (library, hash) read so the cache-key hash and the build library
        // always come from the SAME activation. Namespace custom-formula pipelines
        // by source hash so library-A's FT1000 pipeline is never reused for
        // library-B (matches visionOS `CX{hash}_`), and so deactivation can evict
        // exactly one formula's set.
        let custom = (library: settings.shaderBinding?.library, hash: settings.shaderBinding?.hash, pipeline: settings.shaderBinding?.pipeline)
        // A scene with NO transforms bakes FC_HAS_SPACEWARP=false, so the whole
        // space-warp seam (applyWarpOp switch, per-op loop, deScale threading) is
        // dead-code-eliminated from the hot DE path. Conservative: any non-empty
        // stack OR any active custom library (which may carry a `.threshfx` warp)
        // keeps it ON. Derived from the SAME `settings` snapshot the constant is set
        // from and folded into the cache key, so the key and the baked FC can never
        // desync (no stale-pipeline "transforms silently vanish" bug). Toggling the
        // first transform flips the key → cache miss → the generic pipeline (FC unset
        // → defaults ON) renders correctly while the new variant compiles.
        let hasSpaceWarp = settings.hasSpaceWarp
        // The hand field adds a tail to EVERY DE. Hand tracking is a
        // visionOS-only renderer input, so the desktop variants always compile
        // the tail out.
        // The benchmark device-parity anchor compiles the tail in with the
        // visionOS rule (it stays runtime-idle: no hand is ever tracked here).
        let hasHandField = Self.benchDeviceParity && settings.handAttractionEnabled
        // Authored op types only (never slider values), so the key is stable under
        // live edits. A custom space warp keeps every kernel (it bypasses the stack).
        let warpTypeMask: Int32? = settings.shaderBinding?.replacesTransformStack != true && !Self.benchSkipsConstant("warpMask")
            ? settings.spaceWarpTypeMask : nil
        let hasScenePrimitives: Bool? = Self.benchSkipsConstant("scenePrimitives")
            ? nil : settings.hasScenePrimitives
        let bubbleSphere = settings.bakesSphereBubble && !Self.benchSkipsConstant("bubbleSphere")
        let smartAdvance: Bool? = Self.benchSkipsConstant("smartAdvance") ? nil : settings.smartAdvanceEnabled
        // Not baked in shipped pipelines: compiling the silhouette-AA bookkeeping
        // out of the march loop is semantically exact but shifts float rounding
        // (124 of 2M pixels on the Bulatov capture), so it stays a benchmark
        // opt-in (THRESHOLD_BENCHMARK_FC_BAKE=coneCoverageAA) until signed off.
        let coneCoverageAA: Bool? = Self.benchBakesConeCoverageAA ? settings.coneCoverageAAEnabled : nil
        // The seam toggle alone, never its sliders: dragging one must not recompile.
        let foldSeams = settings.foldSeams.enabled
        let tierIterations = iterations == nil ? settings.baseFractalIterations : settings.fractalIterations
        let deviceTier: (shadowIterations: Int32, qualityMode: Int32)? = Self.benchDeviceParity
            ? (reducedSecondaryIterationsForShader(iterations: tierIterations,
                                                   fractalType: settings.fractalType, forShadow: true),
               FragmentPipelineIdentity.qualityMode(forIterations: tierIterations))
            : nil
        // The key only changes when a structural input does, so the string is
        // rebuilt on a change instead of on every frame.
        let keyInputs = PipelineKeyInputs(
            customHash: custom.hash, fractalType: fractalType, iterations: iterations, power: power,
            safetyBubbleEnabled: safetyBubbleEnabled, shadowsEnabled: shadowsEnabled,
            sphereProjectionEnabled: sphereProjectionEnabled, hasSpaceWarp: hasSpaceWarp,
            hasHandField: hasHandField, warpTypeMask: warpTypeMask,
            hasScenePrimitives: hasScenePrimitives, bubbleSphere: bubbleSphere,
            smartAdvance: smartAdvance, coneCoverageAA: coneCoverageAA, foldSeams: foldSeams,
            deviceQualityMode: deviceTier?.qualityMode, deviceShadowIterations: deviceTier?.shadowIterations)
        let key: String
        if let cached = cachedPipelineKey, cached.inputs == keyInputs {
            key = cached.key
        } else {
            // Namespace whenever ANY custom library is active (custom fractal OR a
            // space warp riding a built-in), not only fractalType == .custom.
            let customPrefix = custom.hash.map { "CX\($0)_" } ?? ""
            let powerKey = power.map { "_P\($0)" } ?? ""
            key = customPrefix + "FT\(fractalType)_FI\(iterations.map(String.init) ?? "L")\(powerKey)_B\(safetyBubbleEnabled ? 1 : 0)_SH\(shadowsEnabled ? 1 : 0)_SP\(sphereProjectionEnabled ? 1 : 0)_SW\(hasSpaceWarp ? 1 : 0)_HF\(hasHandField ? 1 : 0)"
                + (warpTypeMask.map { "_WM\(String($0, radix: 16))" } ?? "")
                + (hasScenePrimitives.map { "_PR\($0 ? 1 : 0)" } ?? "") + (bubbleSphere ? "_BS1" : "")
                + (smartAdvance.map { "_SA\($0 ? 1 : 0)" } ?? "") + (coneCoverageAA.map { "_CA\($0 ? 1 : 0)" } ?? "")
                + (foldSeams ? "_FS1" : "")
                + (deviceTier.map { "_Q\($0.qualityMode)_SI\($0.shadowIterations)" } ?? "")
            cachedPipelineKey = (keyInputs, key)
        }

        let literalCache = specializedPipelineBuilder.literalCache
        func lookup(_ variant: ScenePipelineVariant) -> MTLRenderPipelineState? {
            (variant.kind == .parameters ? literalCache : specializedPipelineCache).pipeline(for: variant.key)
        }
        // The builder keeps only the latest request, so nothing is asked for
        // behind a build still in flight; one that failed lets the next have its turn.
        // Returns what is being built.
        @discardableResult func build(_ variants: [ScenePipelineVariant]) -> ScenePipelineVariant.Kind? {
            for variant in variants where lookup(variant) == nil {
                let cache = variant.kind == .parameters ? literalCache : specializedPipelineCache
                if let ticket = cache.beginBuildIfNeeded(variant.key) {
                    specializedPipelineBuilder.request(.init(
                        ticket: ticket, iterations: iterations, fractalType: fractalType, power: power,
                        safetyBubbleEnabled: safetyBubbleEnabled, shadowsEnabled: shadowsEnabled,
                        sphereProjectionEnabled: sphereProjectionEnabled, hasSpaceWarp: hasSpaceWarp,
                        hasHandField: hasHandField, warpTypeMask: warpTypeMask,
                        hasScenePrimitives: hasScenePrimitives, bubbleSphere: bubbleSphere,
                        smartAdvance: smartAdvance, coneCoverageAA: coneCoverageAA, foldSeams: foldSeams,
                        deviceShadowIterations: deviceTier?.shadowIterations,
                        deviceQualityMode: deviceTier?.qualityMode,
                        customLibrary: custom.library, variant: variant
                    ), urgent: isLoadingScreenVisible)
                    return variant.kind
                }
                if cache.isBuilding(variant.key) { return variant.kind }
            }
            return nil
        }
        let options = ScenePipelineSelector.Options(
            bakesSwitches: !Self.benchSkipsConstant("switches"),
            bakesParameters: !Self.benchSkipsConstant("parameterLiterals"))
        let structural = pipelineSelector.structural(
            key: key, settings: settings,
            platform: .init(benchCollectSteps: Self.benchCollectSteps, benchAblate: Self.benchAblateMode),
            sceneGeneration: evaluatedFrame?.sceneGeneration, options: options,
            at: CACurrentMediaTime(), lookup: lookup)
        var resolved = structural.pipeline
        if let uniformBuffer {
            let uniforms = uniformBuffer.contents().assumingMemoryBound(to: UniformsArray.self)
            let selection = pipelineSelector.select(
                structural, first: uniforms.pointee.uniforms.0, settings: settings,
                sceneGeneration: evaluatedFrame?.sceneGeneration,
                bakeRequest: appModel.shaderBakeRequests.load(ordering: .relaxed), options: options,
                at: CACurrentMediaTime(), lookup: lookup)
            resolved = selection.pipeline
            // Benchmark captures wait for the pipeline of their own values.
            usingParameterLiterals = selection.source == .parameters
            warpStackTrial = selection.trial
            appModel.shaderStatus = selection.status(building: build(selection.builds))
        } else {
            // Nothing is drawn (the viewport is covered): only prepare.
            build(structural.builds)
        }
        // Same shader with extra warp kernels compiled in: draws identically
        // and far faster than generic while the exact mask variant compiles.
        if resolved == nil, custom.hash == nil { resolved = specializedPipelineCache.warpMaskSuperset(for: key) }
        appModel.isUsingSpecializedPipeline = resolved != nil
        return resolved ?? custom.pipeline ?? genericPipeline
    }

    /// A `@Sendable` activation closure for `AppModel.activateEmbeddedFormulaHandler`,
    /// bound to this renderer's custom-shader box + pipeline cache. Lets Mac/iPad
    /// load runtime-compiled `.threshfx` formulas exactly as visionOS does — the
    /// compiled library is a drop-in for `default.metallib`, so the existing
    /// function-constant specialization renders the custom DE. Captures only
    /// Sendable values (box, cache, device), never the renderer itself.
    func embeddedFormulaActivator(renderSettings: RenderSettings) -> @Sendable (EmbeddedFormula?) async throws -> Void {
        let box = customShaderBox
        let builder = specializedPipelineBuilder
        let device = self.device
        // RenderSettings is @unchecked Sendable; it carries the composable
        return { formula in
            let prepared = try await box.activate(formula,
                                   surfaceEffect: renderSettings.surfaceEffect,
                                   device: device, builder: builder)
            if let prepared {
                renderSettings.registerPreparedShader(prepared, for: formula)
            }
        }
    }

    func surfaceEffectPreparer(renderSettings: RenderSettings) -> @Sendable (EmbeddedFormula?, SurfaceEffectConfig) async throws -> Void {
        let box = customShaderBox
        let builder = specializedPipelineBuilder
        let device = self.device
        return { formula, surface in
            let prepared = try await box.activate(formula?.isBundledConstructionPrimitive == true ? nil : formula,
                surfaceEffect: surface, device: device, builder: builder)
            if let prepared { renderSettings.registerPreparedShader(prepared, for: formula) }
        }
    }

    /// A `@Sendable` recompile closure for `AppModel.forceShaderRecompileHandler`,
    /// bound to this renderer's custom-shader box + pipeline cache (the debug
    /// "Force Recompile" button). Reads the active formula from `appModel` on the
    /// main actor, then clears caches and recompiles. Captures only Sendable
    /// values (box, cache, device, appModel), never the renderer itself.
    func shaderRecompiler(appModel: AppModel) -> @Sendable () async -> String {
        let box = customShaderBox
        let cache = specializedPipelineCache
        let builder = specializedPipelineBuilder
        let device = self.device
        return {
            let formula = await MainActor.run { appModel.activeEmbeddedFormula }
            return await box.forceRecompile(formula: formula, device: device, cache: cache, builder: builder, renderSettings: appModel.renderSettings)
        }
    }

    /// A `@Sendable` prewarm closure for `AppModel.warmCustomFormulaLibraryHandler`,
    /// bound to the SAME custom-shader box the activator installs from, so a
    /// prewarmed library is an activation cache hit. Captures only Sendable
    /// values (box, device, settings), never the renderer itself.
    func customFormulaPrecompiler(renderSettings: RenderSettings) -> @Sendable (EmbeddedFormula) async throws -> Void {
        let box = customShaderBox
        let device = self.device
        let builder = specializedPipelineBuilder
        return { formula in
            try await box.prewarm(formula,
                                  surfaceEffect: renderSettings.surfaceEffect,
                                  device: device,
                                  builder: builder)
        }
    }

    private func depthTexture(width: Int, height: Int, readable: Bool = false) -> MTLTexture? {
        if let depthTexture, depthTexture.width == width, depthTexture.height == height,
           depthTexture.usage.contains(.shaderRead) == readable {
            return depthTexture
        }

        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: depthPixelFormat,
                                                                  width: max(width, 1),
                                                                  height: max(height, 1),
                                                                  mipmapped: false)
        descriptor.usage = readable ? [.renderTarget, .shaderRead] : .renderTarget
        #if os(iOS)
        // Tile memory unless a filter layer reads it after the pass.
        descriptor.storageMode = readable ? .private : .memoryless
        #else
        descriptor.storageMode = .private
        #endif
        depthTexture = device.makeTexture(descriptor: descriptor)
        depthTexture?.label = "ThresholdMac Depth"
        return depthTexture
    }

    private func ensureNativePostProcessTexture(for destination: MTLTexture) -> MTLTexture? {
        let width = max(1, destination.width)
        let height = max(1, destination.height)
        if let nativePostProcessTexture,
           nativePostProcessTexture.width == width,
           nativePostProcessTexture.height == height,
           nativePostProcessTexture.pixelFormat == destination.pixelFormat {
            return nativePostProcessTexture
        }

        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: destination.pixelFormat,
            width: width,
            height: height,
            mipmapped: false
        )
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = .private
        nativePostProcessTexture = device.makeTexture(descriptor: descriptor)
        nativePostProcessTexture?.label = "Threshold Native Convolution Source"
        return nativePostProcessTexture
    }

    /// Antialias the rendered image before a single-frame upscale, and a
    /// native-resolution frame on its way to the drawable (Anti-aliasing
    /// Edge AA, and Temporal where it takes those paths). Temporal
    /// upscaling antialiases through its jitter and measured slightly worse
    /// with this pass in front of it.
    static var antialiasesUpscale: Bool { benchForcedAntialias ?? MetalFXModeSetting.antialiasesUpscale }
    /// Pins the pass for harness A/Bs (THRESHOLD_BENCHMARK_PREAA=0|1, or a
    /// plan job's `preAA`). Always nil outside the harness.
    nonisolated(unsafe) static var benchForcedAntialias: Bool?

    /// What happens to the low-resolution image between the scene pass and a
    /// single-frame scaler: the scene is drawn into `sceneColor` instead of
    /// the scaler's input, then antialiased into it.
    private struct PreUpscalePlan {
        let sceneColor: MTLTexture
        let antialias: MTLRenderPipelineState
    }

    /// What the frame needs to know about a kernel. Parsing the text is not
    /// free, and a frame asks several times: the answer is kept per effect.
    private struct ResolvedConvolution {
        var effect: ConvolutionEffect
        var isActive: Bool
        var usesTaps: Bool
        /// The weights of a kernel the fixed blit parameters hold.
        var compactWeights: [Float]
    }

    private func resolved(_ effect: ConvolutionEffect) -> ResolvedConvolution {
        if let cached = resolvedConvolutionCache, cached.effect == effect { return cached }
        let isActive = effect.isActive
        let usesTaps = isActive && effect.usesTapList
        let entry = ResolvedConvolution(effect: effect, isActive: isActive, usesTaps: usesTaps,
                                        compactWeights: isActive && !usesTaps ? effect.resolvedWeights : [])
        resolvedConvolutionCache = entry
        return entry
    }

    /// Nil when the scene should be drawn straight into the scaler's input.
    /// The antialiasing pipeline compiles in the background; frames before it
    /// is ready skip that pass.
    private func planPreUpscale(scalerInput: MTLTexture) -> PreUpscalePlan? {
        planEdgeAntialias(width: scalerInput.width, height: scalerInput.height, format: scalerInput.pixelFormat)
    }

    /// The same pass for any image of this size and format: a scaler's input,
    /// or a native-resolution frame on its way to the drawable.
    private func planEdgeAntialias(width: Int, height: Int, format: MTLPixelFormat) -> PreUpscalePlan? {
        guard Self.antialiasesUpscale,
              let antialias = edgeAntialiasPipeline.pipeline(device: device, format: format),
              preUpscaleTarget.prepare(device: device, width: width, height: height,
                                       colorFormat: format, depthFormat: depthPixelFormat),
              let sceneColor = preUpscaleTarget.color else { return nil }
        return PreUpscalePlan(sceneColor: sceneColor, antialias: antialias)
    }

    /// Encodes the plan's antialiasing pass, ending in `scalerInput`.
    private func encodePreUpscale(_ plan: PreUpscalePlan?, commandBuffer: MTLCommandBuffer,
                                  scalerInput: MTLTexture) -> Bool {
        guard let plan else { return true }
        var antialiasParams = EdgeAntialiasParams()
        return encodePostPass(commandBuffer: commandBuffer, destination: scalerInput, bind: {
            $0.setRenderPipelineState(plan.antialias)
            $0.setFragmentBytes(&antialiasParams, length: MemoryLayout<EdgeAntialiasParams>.stride, index: 0)
            $0.setFragmentTexture(plan.sceneColor, index: 0)
        })
    }

    /// One full-screen pass into `destination`; `bind` sets the pipeline, its
    /// parameters and the textures it reads.
    private func encodePostPass(commandBuffer: MTLCommandBuffer, destination: MTLTexture,
                                bind: (MTLRenderCommandEncoder) -> Void) -> Bool {
        let descriptor = MTLRenderPassDescriptor()
        descriptor.colorAttachments[0].texture = destination
        descriptor.colorAttachments[0].loadAction = .dontCare
        descriptor.colorAttachments[0].storeAction = .store
        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: descriptor) else { return false }
        bind(encoder)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        return true
    }

    /// Lands `source` in `destination`. With no layer stack this is one pass:
    /// the blit (upscale landing, edge and compact kernel) or the tap-list
    /// convolution. With a stack each layer is its own pass, reading the last
    /// one's result; the first also lands the upscale.
    private func encodeResolve(commandBuffer: MTLCommandBuffer, source: MTLTexture,
                               destination: MTLTexture,
                               selected: BlitParameterSpecializer.Selection,
                               params: inout ViewportBlitParams,
                               taps: ConvolutionTapFilter.Prepared?,
                               filterStack: [PostFilterLayer],
                               upscaleFactor: Float,
                               filterFrame: CustomFilterPipelines.Frame = .none) -> Bool {
        func pass(to target: MTLTexture, _ bind: (MTLRenderCommandEncoder) -> Void) -> Bool {
            encodePostPass(commandBuffer: commandBuffer, destination: target, bind: bind)
        }
        guard !filterStack.isEmpty, let generic = blitPipelineState,
              let temporaries = filterStackTextures(matching: destination) else {
            return pass(to: destination) { encoder in
                bindResolve(encoder, source: source, target: destination, selected: selected,
                            params: &params, taps: taps)
            }
        }
        while stackTapFilters.count < filterStack.count { stackTapFilters.append(ConvolutionTapFilter(.mono)) }
        let time = Float((CACurrentMediaTime() - startTime).truncatingRemainder(dividingBy: 3600))
        var input = source
        for (index, layer) in filterStack.enumerated() {
            let target = index == filterStack.count - 1 ? destination : temporaries[index % 2]
            var layerParams = ViewportBlitParams.layer(layer)
            var layerTaps: ConvolutionTapFilter.Prepared?
            if let convolution = layer.convolution, convolution.usesTapList {
                // Nil while the tap pipeline compiles: that frame passes the
                // image through unchanged for this layer.
                layerTaps = stackTapFilters[index].prepare(convolution, device: device,
                                                           format: destination.pixelFormat,
                                                           upscaleFactor: upscaleFactor)
                if layerTaps == nil { layerParams = ViewportBlitParams() }
            }
            let layerInput = input
            if let custom = layer.custom,
               let pipeline = customFilters.pipeline(for: custom.effect, device: device, format: destination.pixelFormat) {
                guard pass(to: target, { encoder in
                    encoder.setFragmentTexture(layerInput, index: 0)
                    CustomFilterPipelines.bind(pipeline, settings: custom, time: time, frame: filterFrame,
                                               placeholderDepth: customFilters.placeholderDepth(device: device),
                                               to: encoder)
                }) else { return false }
                input = target
                continue
            }
            // A custom filter still compiling (or that failed to) passes the
            // image through: its blit parameters are empty.
            guard pass(to: target, { encoder in
                bindResolve(encoder, source: layerInput, target: target,
                            selected: .init(pipeline: generic, readsParameters: true),
                            params: &layerParams, taps: layerTaps)
            }) else { return false }
            input = target
        }
        return true
    }

    /// What this frame's filter layers know of the scene: the spot light on
    /// screen and, for a `// @sky` layer, the scene's depth.
    private func filterFrame(_ uniformBuffer: MTLBuffer, depth: MTLTexture?,
                             stack: [PostFilterLayer]) -> CustomFilterPipelines.Frame {
        guard !stack.isEmpty else { return .none }
        let uniforms = uniformBuffer.contents().assumingMemoryBound(to: UniformsArray.self).pointee.uniforms.0
        var frame = CustomFilterPipelines.Frame()
        frame.light = CustomFilterPipelines.Frame.light(
            uniforms.precomputedLighting.spotLightPosition,
            viewProjection: uniforms.projectionMatrix * uniforms.modelViewMatrix)
        frame.depth = depth.flatMap { $0.usage.contains(.shaderRead) && $0.storageMode != .memoryless ? $0 : nil }
        // fragmentShaderMono writes misses at the forward far value (1 - 1e-6);
        // only the compositor's entry point uses reversed depth.
        frame.reversedDepth = false
        return frame
    }

    /// Two drawable-sized targets the layer stack alternates between.
    private func filterStackTextures(matching destination: MTLTexture) -> [MTLTexture]? {
        if stackTextures.count == 2, stackTextures.allSatisfy({
            $0.width == destination.width && $0.height == destination.height
                && $0.pixelFormat == destination.pixelFormat
        }) {
            return stackTextures
        }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: destination.pixelFormat, width: destination.width,
            height: destination.height, mipmapped: false)
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = .private
        let textures = (0..<2).compactMap { index -> MTLTexture? in
            let texture = device.makeTexture(descriptor: descriptor)
            texture?.label = "Threshold Filter Layer \(index)"
            return texture
        }
        guard textures.count == 2 else { return nil }
        stackTextures = textures
        return textures
    }

    /// Binds the resolve that lands `source` in the drawable: the tap-list
    /// convolution when the kernel needs it, otherwise the blit and its
    /// parameters.
    private func bindResolve(_ encoder: MTLRenderCommandEncoder, source: MTLTexture, target: MTLTexture,
                             selected: BlitParameterSpecializer.Selection,
                             params: inout ViewportBlitParams,
                             taps: ConvolutionTapFilter.Prepared?) {
        encoder.setFragmentTexture(source, index: 0)
        if let taps {
            // Same size (native, or after a MetalFX scaler): each target
            // pixel sits on a source texel. Not under the Basic upscale.
            let aligned = source.width == target.width && source.height == target.height
            ConvolutionTapFilter.bind(taps, to: encoder, aligned: aligned)
            return
        }
        encoder.setRenderPipelineState(selected.pipeline)
        if selected.readsParameters {
            encoder.setFragmentBytes(&params, length: MemoryLayout<ViewportBlitParams>.stride, index: 0)
        }
    }

    private func prepareSceneFrame(appModel: AppModel, benchmark: Bool = false) -> EvaluatedSceneFrame {
        let now = CACurrentMediaTime()
        let deltaTime = max(1.0 / 240.0, min(now - lastFrameTime, 1.0 / 15.0))
        lastFrameTime = now

        let settings = appModel.renderSettings
        applyViewportInput(appModel: appModel, settings: settings, deltaTime: deltaTime)
        let frame: EvaluatedSceneFrame
        if benchmark {
            // Headless benchmark callers intentionally render immediately after
            // setting a scene, without servicing the application's main run loop.
            frame = EvaluatedSceneFrame.capture(settings, at: now, deltaTime: deltaTime)
        } else {
            frame = sceneFrameCoordinator.frame(SceneFrameInput(
                timestamp: now,
                mixedImmersion: appModel.immersionStyleForRenderer == .mixed
            ))
        }
        evaluatedFrame = frame
        return frame
    }

    private func nextTemporalJitter() -> SIMD2<Float> {
        haltonIndex &+= 1
        return SIMD2(haltonSample(haltonIndex, base: 2) - 0.5,
                     haltonSample(haltonIndex, base: 3) - 0.5)
    }

    @discardableResult
    private func writeUniforms(to buffer: MTLBuffer,
                               appModel: AppModel,
                               frame: EvaluatedSceneFrame,
                               jitterPixels: SIMD2<Float> = .zero,
                               deferEdgeDetection: Bool = false,
                               resolveUsesTaps: Bool = false,
                               omitsSceneEdge: Bool = false) -> ViewportBlitParams {
        let now = CACurrentMediaTime()
        let framePacing = framePacingTracker.withLock { $0.snapshot(at: now) }
        uiUpdateCoordinator.scheduleUIUpdate(fps: framePacing.fps,
                                             fpsIsRenderRate: framePacing.fpsIsRenderRate,
                                             gpuMs: gpuFrameMsHolder.withLock { $0 },
                                             avgStepsPerPixel: avgStepsHolder.withLock { $0 },
                                             frameGapP95Ms: framePacing.frameGapP95Ms,
                                             frameGapP99Ms: framePacing.frameGapP99Ms,
                                             maximumFrameGapMs: framePacing.maximumFrameGapMs,
                                             hitchCount: framePacing.hitchCount,
                                             currentTime: now)

        let snapshot = frame.settings
        updateTemporalInvalidationState(settings: snapshot)
        // benchFixedTime pins animation time for the harness's PNG-capture frame so
        // visual-regression diffs are deterministic (color cycles/warps otherwise
        // land at a run-dependent phase). nil in normal use and for perf frames.
        let effectiveElapsed = benchFixedTime ?? Float(max(0, frame.timestamp - startTime))
        var uniforms = makeUniforms(settings: snapshot,
                                    jitterPixels: jitterPixels,
                                    elapsedTime: effectiveElapsed,
                                    deltaTime: Float(min(frame.deltaTime, 1.0 / 15.0)))
        let convolution = snapshot.convolutionEffect
        let resolvedConvolution = resolved(convolution)
        // The tap-list resolve has no edge pass: the outline stays in the scene.
        let edgeEnabled = deferEdgeDetection && !resolveUsesTaps
            && uniforms.colorScheme.edgeDetectionEnabled != 0
        var blitParams = ViewportBlitParams()
        blitParams.edge = ViewportBlitParams.edge(uniforms.colorScheme, enabled: edgeEnabled)
        if resolvedConvolution.isActive, !resolvedConvolution.usesTaps {
            blitParams.convolution = SIMD4<Float>(
                1.0,
                convolution.strength,
                Float(convolution.kernelSize),
                0
            )
            blitParams.setKernel(resolvedConvolution.compactWeights)
        }
        if edgeEnabled {
            blitParams.edge.x *= snapshot.edgeDetectionEffect.sampleSpacing
            blitParams.convolution.w = snapshot.edgeDetectionEffect.smoothing
            blitParams.edgeAA = snapshot.edgeDetectionEffect.antiAliasing
            // Do not burn the synthetic outline into MetalFX color/history.
            // The existing full-resolution blit pass applies it after upscale.
            uniforms.colorScheme = ViewportBlitParams.omittingEdge(uniforms.colorScheme)
        }
        if omitsSceneEdge {
            // A layer stack draws its outlines in its own passes.
            uniforms.colorScheme = ViewportBlitParams.omittingEdge(uniforms.colorScheme)
        }
        let pointer = buffer.contents().bindMemory(to: UniformsArray.self, capacity: 1)
        // The mono entry points read view 0 only; the second slot stays unwritten.
        pointer.pointee.uniforms.0 = uniforms
        return blitParams
    }

    /// How far the shape may drift from the one the temporal history started
    /// on before the history is dropped: 2% of any continuous value (of 1 for
    /// smaller values). Below that, MetalFX's own rejection of stale history
    /// follows the change. Resetting on every change flickered whenever music
    /// moved the shape: the image fell back to one low-resolution frame on a
    /// third of the frames. THRESHOLD_TEMPORAL_DRIFT overrides it for tuning.
    static let temporalHistoryDriftLimit: Float =
        ProcessInfo.processInfo.environment["THRESHOLD_TEMPORAL_DRIFT"].flatMap(Float.init) ?? 0.02

    /// A change this large in one frame is another shape, not one in motion.
    /// Music moves values far less from frame to frame.
    static let interpolationCutDrift: Float = 0.25

    private func updateTemporalInvalidationState(settings: RenderSettingsSnapshot) {
        let newKey = TemporalInvalidationKey(settings: settings)
        if let anchor = temporalInvalidationKey {
            let isAnotherShape = !newKey.sameStructure(as: anchor)
                || newKey.drift(from: anchor) > Self.interpolationCutDrift
            if isAnotherShape {
                interpolationCut = true
                motionProjection.reset()
            }
            if isAnotherShape || newKey.drift(from: anchor) > Self.temporalHistoryDriftLimit {
                temporalUpscaler.requestReset()
                temporalInvalidationKey = newKey
            }
        } else {
            temporalInvalidationKey = newKey
        }

        // A hand on the shape: its edits are large and the user watches them.
        if settings.isGeometryGestureActive {
            temporalUpscaler.requestReset()
            temporalInvalidationKey = newKey
        }
    }

    private func applyViewportInput(appModel: AppModel, settings: RenderSettings, deltaTime: TimeInterval) {
        applyTiltControl(settings: settings, deltaTime: deltaTime)

        var input = inputController.consumeFrame()

        if input.shouldResetView {
            resetViewport(settings: settings)
        }

        if input.sceneStep != 0 {
            let forward = input.sceneStep > 0
            Task { @MainActor [weak appModel] in
                appModel?.cycleConfiguredSceneGroupOrStaticScene(forward: forward)
            }
        }

        if input.shouldTogglePlayback {
            Task { @MainActor [weak appModel] in
                guard let appModel,
                      let animationManager = appModel.animationManager else { return }

                if animationManager.isPlaying {
                    animationManager.stop()
                    return
                }

                if animationManager.currentScene?.keyframes.count ?? 0 < 2 {
                    animationManager.currentScene = animationManager.scenes.first { $0.keyframes.count >= 2 }
                }
                animationManager.play()
            }
        }

        var targetRotation = settings.targetWorldRotation
        var targetDetailScale = settings.targetDetailScale
        var positionDelta = SIMD3<Float>.zero

        let gestureSensitivity = max(GestureDefaults.gestureSensitivity / 10.0, 0.1)

        if simd_length_squared(input.orbitDelta) > 0 {
            // Near a surface with Zoom to Surface, a turn is cut down to what the surface can take.
            let turn = settings.surfaceTurnScale(distance: surfacePivot?.distance ?? surfaceDistance.withLock { $0 })
            let yawAngle = -input.orbitDelta.x * Self.mouseRotationSpeed * gestureSensitivity * turn
            let pitchAngle = -input.orbitDelta.y * Self.mouseRotationSpeed * gestureSensitivity * turn
            let yawRotation = simd_quatf(angle: yawAngle, axis: SIMD3<Float>(0, 1, 0))
            let pitchRotation = simd_quatf(angle: pitchAngle, axis: SIMD3<Float>(1, 0, 0))
            let rotated = yawRotation * targetRotation * pitchRotation
            targetRotation = abs(simd_length_squared(rotated.vector) - 1.0) > 1e-4 ? rotated.normalized : rotated
        }

        if input.zoomDelta != 0 {
            let logStep = -input.zoomDelta * Self.scrollZoomSpeed * gestureSensitivity
            if settings.scrollRepeatZoom(logStep: logStep) {
                // The loop took the zoom: the camera stays where it is.
                input.zoomDelta = 0
            } else if settings.zoomToSurfaceEnabled, !settings.isAnimationPlaying,
                      surfacePivot != nil || surfaceDistance.withLock({ $0 }) != nil {
                // Zoom to Surface takes it, a little each frame, below.
                // A zoom the other way stops the coast at once.
                if coastingSurfaceZoom * logStep < 0 { coastingSurfaceZoom = 0 }
                pendingSurfaceZoom += logStep * (1 - Self.surfaceZoomCoast)
                coastingSurfaceZoom += logStep * Self.surfaceZoomCoast
                input.zoomDelta = 0
            } else {
                targetDetailScale = min(Self.maxDetailScale, max(Self.minDetailScale, targetDetailScale * exp(logStep)))
            }
        }

        // Turning or sliding the view ends the gesture: the next zoom finds its own surface.
        if simd_length_squared(input.orbitDelta) > 0 || simd_length_squared(input.panDelta) > 0 {
            surfacePivot = nil
            surfacePush = nil
        }
        if pendingSurfaceZoom != 0 || coastingSurfaceZoom != 0 || surfacePush != nil {
            let quick = abs(pendingSurfaceZoom) < 1e-4 ? pendingSurfaceZoom
                : pendingSurfaceZoom * (1 - exp(-Self.surfaceZoomRate * Float(deltaTime)))
            let coast = abs(coastingSurfaceZoom) < 1e-4 ? coastingSurfaceZoom
                : coastingSurfaceZoom * (1 - exp(-Self.surfaceZoomCoastRate * Float(deltaTime)))
            pendingSurfaceZoom -= quick
            coastingSurfaceZoom -= coast
            let step = quick + coast
            let found = surfaceDistance.withLock { $0 }
            let distance = surfacePivot?.distance ?? found
            // A closer look finds the surface thinner, so further back. It is brought back to the distance it had,
            // gently, and no faster than twice that distance a second: the middle may be looking through a gap.
            var approach: Float = 0
            if let held = distance, let found {
                let most = 2 * held * Float(deltaTime)
                approach = simd_clamp((found - held) * (1 - exp(-4 * Float(deltaTime))), -most, most)
            }
            // Slow, the surface holds its distance and the view never reaches it. Fast enough once, the view
            // travels on through it, with nothing pushing it back, until it has gone at least that distance and
            // sees open space ahead again. Six times the distance without finding any, and it gives up.
            if surfacePush == nil, step / max(Float(deltaTime), 1e-4) > Self.surfacePushRate { surfacePush = 0 }
            if let travelled = surfacePush, let held = distance {
                let more = Self.surfacePushSpeed * Float(deltaTime)
                approach = more * held
                let out = travelled + more >= 1 && (found ?? held) >= held * 0.9
                surfacePush = out || travelled + more > 6 ? nil : travelled + more
            }
            // With no surface in the middle when it starts, the rest is dropped.
            if let distance, settings.zoomTowardSurface(distance: distance, logStep: step, approach: approach,
                                                        zoomLimits: Self.minDetailScale...Self.maxDetailScale) {
                surfacePivot = (distance, 0)
                targetDetailScale = settings.targetDetailScale
            } else {
                pendingSurfaceZoom = 0
                coastingSurfaceZoom = 0
                surfacePivot = nil
                surfacePush = nil
            }
        } else if let pivot = surfacePivot {
            let idle = pivot.idle + Float(deltaTime)
            surfacePivot = idle < 0.4 ? (pivot.distance, idle) : nil
        }

        let translationScale = ViewMovement.translationScale(detailScale: targetDetailScale)

        if simd_length_squared(input.panDelta) > 0 {
            let panScale = Self.mousePanSpeed * translationScale
            positionDelta += SIMD3<Float>(input.panDelta.x * panScale, -input.panDelta.y * panScale, 0)
        }

        let moveStep = Float(deltaTime) * ViewMovement.baseSpeed * translationScale
        if input.isShiftPressed {
            if input.heldKeys.contains(.forward) {
                positionDelta.y += moveStep
            }
            if input.heldKeys.contains(.backward) {
                positionDelta.y -= moveStep
            }
        } else {
            if input.heldKeys.contains(.forward) {
                positionDelta.z += moveStep
            }
            if input.heldKeys.contains(.backward) {
                positionDelta.z -= moveStep
            }
        }
        if input.heldKeys.contains(.left) {
            positionDelta.x -= moveStep
        }
        if input.heldKeys.contains(.right) {
            positionDelta.x += moveStep
        }

        if positionDelta != .zero {
            if settings.isAnimationPlaying {
                settings.manualOffsetPosition = settings.manualOffsetPosition + positionDelta
            } else {
                settings.targetPosition = settings.targetPosition + positionDelta
            }
        }

        Self.commitCameraTargets(input, rotation: targetRotation, detailScale: targetDetailScale, to: settings)
    }

    /// A scene may have loaded since the frame read the camera. Only write
    /// channels the user moved, so scene stepping cannot restore the old pose.
    static func commitCameraTargets(_ input: ViewportInputFrame, rotation: simd_quatf,
                                    detailScale: Float, to settings: RenderSettings) {
        // During playback, keep offsets relative to the animated base just
        // like the grab gesture, and let idle channels decay back to it.
        if simd_length_squared(input.orbitDelta) > 0 {
            if settings.isAnimationPlaying {
                settings.manualRotationOffset = rotation * settings.animationBaseWorldRotation.inverse
                settings.worldRotation = rotation
            }
            settings.targetWorldRotation = rotation
        }
        if input.zoomDelta != 0 {
            if settings.isAnimationPlaying {
                settings.manualOffsetDetailScale = detailScale - settings.animationBaseDetailScale
                settings.detailScale = detailScale
            }
            settings.targetDetailScale = detailScale
        }
    }

    /// Reads the Sudden Motion Sensor and injects tilt as orbit input when
    /// tilt-control is enabled. Sustained tilt produces continuous orbit (tilt
    /// the laptop to spin the fractal; return it level to stop). No-op when the
    /// sensor is unavailable (Apple Silicon / desktops) or the setting is off.
    private func applyTiltControl(settings: RenderSettings, deltaTime: TimeInterval) {
        let enabled = settings.viewportTiltControlEnabled
        // No-op on macOS (the SMS samples on demand); on iOS this starts/stops
        // CoreMotion so it doesn't run while tilt control is off.
        motionSensor.setActive(enabled)
        guard enabled, motionSensor.isAvailable else {
            wasTiltControlEnabled = enabled
            return
        }

        // Recenter on the enable edge so the current pose reads as level.
        if !wasTiltControlEnabled {
            motionSensor.calibrate()
        }
        wasTiltControlEnabled = enabled

        guard let tilt = motionSensor.read() else { return }

        // Ignore small tilts so a resting laptop doesn't drift.
        let deadzone: Float = 0.04
        func shaped(_ v: Float) -> Float {
            let m = abs(v)
            guard m > deadzone else { return 0 }
            return (m - deadzone) * (v < 0 ? -1 : 1)
        }

        let roll = shaped(tilt.roll)
        let pitch = shaped(tilt.pitch)
        guard roll != 0 || pitch != 0 else { return }

        // Map tilt (g-relative) to an equivalent per-frame mouse-orbit delta so
        // it flows through the same sensitivity pipeline as drag orbiting.
        // Normalized to 60 fps so the spin rate is frame-rate independent.
        let frameScale = Float(deltaTime) * 60.0
        let tiltOrbitGain: Float = 26.0
        let orbit = SIMD2<Float>(roll * tiltOrbitGain * frameScale,
                                 pitch * tiltOrbitGain * frameScale)
        inputController.addOrbit(delta: orbit)
    }

    private func resetViewport(settings: RenderSettings) {
        if settings.isAnimationPlaying {
            settings.clearAnimationManualOffsets()
        } else {
            settings.position = Self.defaultTargetPosition
            settings.targetPosition = Self.defaultTargetPosition
        }
        settings.resetDetailTransform()
        pendingSurfaceZoom = 0
        coastingSurfaceZoom = 0
        surfacePivot = nil
        surfacePush = nil
        // Discard temporal history so the camera jump doesn't smear.
        temporalUpscaler.requestReset()
        interpolationCut = true
    }

    private func makeUniforms(settings: RenderSettingsSnapshot,
                              jitterPixels: SIMD2<Float>,
                              elapsedTime: Float,
                              deltaTime: Float) -> Uniforms {
        let smoothFactor = 1.0 - exp(-15.0 * deltaTime)
        smoothedScale += (settings.scale - smoothedScale) * smoothFactor

        let userRotationMatrix = matrix4x4_from_quaternion(settings.worldRotation)
        let combinedRotationMatrix = userRotationMatrix * baseRotationMatrix
        let effectiveScale = smoothedScale * settings.detailScale
        let translationMatrix = matrix4x4_translation(settings.position.x, settings.position.y, settings.position.z)
        let scaleMatrix = matrix4x4_scale(effectiveScale, effectiveScale, effectiveScale)
        let modelMatrix = translationMatrix * combinedRotationMatrix * scaleMatrix

        let isKleinianFamily = settings.fractalType == .kleinian || settings.fractalType == .theliPseudoKleinian
        let traceScaleFloor: Float = isKleinianFamily ? 0.02 : 0.15
        // Family cap + base horizon stay below the projection far plane (farZ 500)
        // so raymarch depth stays valid. (The old render-distance multiplier was
        // measured to have almost no perf effect and was hardcoded to 1×.)
        let maxViewDistanceCap: Float = isKleinianFamily ? 420.0 : 80.0
        let baseViewDistance: Float = isKleinianFamily ? RenderSettings.maxViewDistance * 2.0 : RenderSettings.maxViewDistance
        // The march runs in MODEL space, where the fractal is a fixed size and
        // detail-scale "zoom" only moves the camera toward the origin. Dividing the
        // view distance by the zoomed scale is correct for zooming OUT (camera
        // recedes, needs more range) but WRONG for zooming IN: it collapses the
        // ray range below the fractal's own extent, clipping the long center rays
        // and punching a growing hole in the view center. Cap the divisor at the
        // base scale so zooming in never shrinks the range below the base.
        let viewDistanceScale = max(min(effectiveScale, smoothedScale), traceScaleFloor)
        var targetMaxViewDistance = min(maxViewDistanceCap, baseViewDistance / viewDistanceScale)
        // Zoom-out: once the divisor floors, the WORLD horizon (maxViewDistance ×
        // scale) shrinks with the model and the fractal dissolves at a
        // camera-centered sphere. Lift the horizon so the world-space range never
        // drops below baseViewDistance. No-op while effectiveScale >= the floor.
        let safeScale = max(effectiveScale, 1e-4)
        if effectiveScale < traceScaleFloor {
            // Cover camera→model distance too (position offsets eat into the
            // budget), and stay under kRayMissThreshold (900) — hits past it are
            // classified as misses in the shader.
            let camDistWorld = simd_length(SIMD3<Float>(0, 0, 3) - settings.position)
            targetMaxViewDistance = max(targetMaxViewDistance,
                                        min(880.0, (camDistWorld + baseViewDistance) / safeScale))
        }
        let maxViewDistanceSpeed: Float = targetMaxViewDistance > smoothedMaxViewDistance ? 30.0 : 10.0
        let maxViewDistanceBlend = 1.0 - exp(-maxViewDistanceSpeed * deltaTime)
        smoothedMaxViewDistance += (targetMaxViewDistance - smoothedMaxViewDistance) * maxViewDistanceBlend
        let horizonCap = max(maxViewDistanceCap, 880.0)
        let maxViewDistance = max(4.0, min(horizonCap, smoothedMaxViewDistance))

        let aspect = Float(max(drawableSize.width, 1) / max(drawableSize.height, 1))
        let projection = RenderPrecompute.makePerspectiveProjection(fovyRadians: Self.projectionFovY, aspect: aspect,
                                                                    nearZ: Self.projectionNearZ, farZ: Self.projectionFarZ)
        let viewMatrix = matrix4x4_translation(0, 0, -3.0)
        let modelView = viewMatrix * modelMatrix
        let inverseModelView = modelView.inverse

        // Stage B: bake the sub-pixel jitter into the projection (zero when the
        // temporal path is inactive, so this is a no-op for the other paths) and
        // cache the matrices the motion-vector pass needs. Only depth
        // reconstruction uses the jittered projection.
        let jitteredProjection = RenderPrecompute.temporalProjection(
            projection, jitterPixels: jitterPixels,
            inputWidth: temporalUpscaler.inputSize.width, inputHeight: temporalUpscaler.inputSize.height)
        if motionProjection.update(projection: projection, jitteredProjection: jitteredProjection,
                                   modelView: modelView, repeatMotion: RepeatMotion(settings)) {
            temporalUpscaler.requestReset()
            interpolationCut = true
        }

        let precomputedFractal = RenderPrecompute.makePrecomputedFractal(from: settings)
        // Sanitize audio levels before building the lighting and audio precomputes
        // so non-finite values never reach the GPU uniform buffer. This is the
        // last defence: the analyzer, RenderSettings setters, and updateAudioLevels
        // should already have prevented non-finite values from reaching here.
        let safeAudioLevel   = settings.audioLevel.isFinite   ? settings.audioLevel   : 0
        let safeBassLevel    = settings.bassLevel.isFinite    ? settings.bassLevel    : 0
        let safeMidLevel     = settings.midLevel.isFinite     ? settings.midLevel     : 0
        let safeTrebleLevel  = settings.trebleLevel.isFinite  ? settings.trebleLevel  : 0
        let safeBeatIntensity = settings.beatIntensity.isFinite ? settings.beatIntensity : 0
        let precomputedLighting = RenderPrecompute.makePrecomputedLighting(time: elapsedTime,
                                                               lightingMode: settings.lightingMode,
                                                               audioLevel: safeAudioLevel,
                                                               bassLevel: safeBassLevel,
                                                               midLevel: safeMidLevel,
                                                               trebleLevel: safeTrebleLevel,
                                                               beatIntensity: safeBeatIntensity,
                                                               vibrance: settings.colorSchemeParams.vibrance,
                                                               lightingSoftness: settings.lightingSoftness,
            spotlightBrightness: settings.spotlightBrightness,
            lightMotionSpeed: settings.lightMotionSpeed,
            simpleAmbientFill: settings.simpleAmbientFill,
            lights: settings.lights,
            cameraToModel: RenderPrecompute.cameraRotation(inverseModelView: inverseModelView))
        let precomputedAudio = RenderPrecompute.makePrecomputedAudio(from: settings)
        var precomputedFog = RenderPrecompute.makePrecomputedFog(from: settings)
        // Honor the scene's choice of fog range when zooming out.
        precomputedFog = RenderPrecompute.applyZoomFogCompensation(
            precomputedFog,
            enabled: settings.zoomFogCompensationEnabled,
            effectiveScale: effectiveScale)
        // Stamp the per-frame display headroom into the color scheme (display
        // state, not artistic — see ColorSchemeParams.edrHeadroom). Non-float
        // targets (benchmark harness renderers) stay pinned at SDR.
        var colorScheme = benchStableColorScheme(settings.colorSchemeParams)
        colorScheme.edrHeadroom =
            colorPixelFormat == .rgba16Float ? max(displayEDRHeadroom, 1.0) : 1.0

        // Shared assembler (TECH_DEBT.md #2): the ~76-field list + the derived math
        // (bubble scaling, epsilon/LOD, animated color/glow) live once in
        // makeUniforms; only the Mac-specific inputs are named here.
        let platform = UniformsPlatformInputs(
            projectionMatrix: jitteredProjection,
            modelViewMatrix: modelView,
            inverseModelViewMatrix: inverseModelView,
            modelToWorldMatrix: modelMatrix,
            boundSpaceWorldToLocalMatrix: manualBoundSpaceWorldToLocalMatrix(size: settings.boundSpaceSize),
            maxViewDistance: maxViewDistance,
            // Native drawable height by design (see the long note previously here):
            // strictly conservative under MetalFX dynamic resolution.
            coneMarchScale: RenderPrecompute.coneMarchScale(
                strength: settings.coneMarchStrength,
                sceneEnabled: settings.coneMarchingEnabled,
                projection: projection,
                viewportHeight: Float(drawableSize.height)),
            pixelFootprintPerDist: RenderPrecompute.pixelFootprintPerDist(
                projection: projection,
                viewportHeight: Float(drawableSize.height)),
            safetyBubbleRadiusMeters: settings.safetyBubbleRadius,
            // Hand Attraction needs ARKit hand tracking — visionOS only.
            handField: Self.benchSyntheticHand
                ? Self.benchHandField(settings: settings, inverseModelView: inverseModelView,
                                      effectiveScale: effectiveScale)
                : .off,
            precomputedFractal: precomputedFractal,
            precomputedLighting: precomputedLighting,
            precomputedAudio: precomputedAudio,
            precomputedFog: precomputedFog,
            colorScheme: colorScheme,
            floorPlane: SIMD4<Float>(0, 1, 0, 0),
            floorCenterRadius: SIMD4<Float>(0, 0, 0, 0),
            benchCollectSteps: Self.benchCollectSteps,
            benchAblate: Self.benchAblateMode,
            passthroughBackground: 0,
            boundingFogEnabled: Int32(settings.boundingShapeFogMode),
            boundingShadowDepth: settings.boundingShapeShadowDepth,
            boundingShapeType: settings.boundingShapeType,
            // Pin the Bounding Shape while the Linear Rail slides content through it.
            boundingShapeCenter: settings.boundingShapeCenterModel(modelMatrix: modelMatrix),
            boundToSpaceMode: settings.resolvedBoundToSpaceMode,
            boundSpaceSize: settings.boundSpaceSize,
            boundAmbientStrength: settings.boundAmbientStrength,
            showsRepeatOutline: PrimitiveRepeatOutlineSwitch.isEnabled)

        return assembleUniforms(settings: settings,
                                effectiveScale: effectiveScale,
                                time: elapsedTime,
                                platform: platform)
    }

    private static func buildRenderPipeline(device: MTLDevice,
                                            colorPixelFormat: MTLPixelFormat,
                                            depthPixelFormat: MTLPixelFormat,
                                            vertexDescriptor: MTLVertexDescriptor) throws -> MTLRenderPipelineState {
        guard let library = MetalLibraryCache.bundledDefaultLibrary(device: device),
              let vertexFunction = library.makeFunction(name: "screenshotVertexShader") else {
                        throw SetupError.metalLibraryUnavailable
        }

        let constants = MTLFunctionConstantValues()
        // Tracked-hand fields belong to the visionOS compositor renderer.
        // Compile the tail out of the desktop/iPad fallback from its very
        // first (generic) pipeline, not only after an asynchronous scene
        // specialization arrives.
        var hasHandField = false
        constants.setConstantValue(&hasHandField, type: .bool, index: FunctionConstantIndex.hasHandField.rawValue)
        MarchGuide.bake(into: constants)
        let fragmentFunction = try library.makeFunction(name: "fragmentShaderMono", constantValues: constants)

        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.label = "ThresholdMac Raymarch Pipeline"
        descriptor.vertexFunction = vertexFunction
        descriptor.fragmentFunction = fragmentFunction
        descriptor.vertexDescriptor = vertexDescriptor
        descriptor.rasterSampleCount = 1
        descriptor.colorAttachments[0].pixelFormat = colorPixelFormat
        descriptor.depthAttachmentPixelFormat = depthPixelFormat

        return try device.makeRenderPipelineState(descriptor: descriptor)
    }

    /// Full-screen blit pipeline that copies the MetalFX upscaled output to the
    /// drawable. Single-view, no vertex/depth attachments — the vertex shader
    /// generates an oversized triangle from `vertex_id`.
    private static func buildBlitPipeline(device: MTLDevice, colorPixelFormat: MTLPixelFormat) -> MTLRenderPipelineState? {
        try? BlitParameterSpecializer.build(device: device, format: colorPixelFormat, pass: .mono)
    }

    /// Full-screen motion-vector pipeline (Stage B). Reads the offscreen depth
    /// and writes screen-space motion into an `rg16Float` target for the
    /// temporal scaler. No depth attachment.
    private static func buildMotionPipeline(device: MTLDevice) -> MTLRenderPipelineState? {
        guard let library = MetalLibraryCache.bundledDefaultLibrary(device: device),
              let vertexFunction = library.makeFunction(name: "macBlitVertex"),
              let fragmentFunction = library.makeFunction(name: "macMotionFragment") else {
            return nil
        }

        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.label = "ThresholdMac Motion Pipeline"
        descriptor.vertexFunction = vertexFunction
        descriptor.fragmentFunction = fragmentFunction
        descriptor.rasterSampleCount = 1
        descriptor.colorAttachments[0].pixelFormat = ViewportTemporalUpscaler.motionFormat
        return try? device.makeRenderPipelineState(descriptor: descriptor)
    }

    private static func buildMetalVertexDescriptor() -> MTLVertexDescriptor {
        let descriptor = MTLVertexDescriptor()

        descriptor.attributes[VertexAttribute.position.rawValue].format = .float3
        descriptor.attributes[VertexAttribute.position.rawValue].offset = 0
        descriptor.attributes[VertexAttribute.position.rawValue].bufferIndex = BufferIndex.meshPositions.rawValue

        descriptor.attributes[VertexAttribute.texcoord.rawValue].format = .float2
        descriptor.attributes[VertexAttribute.texcoord.rawValue].offset = 0
        descriptor.attributes[VertexAttribute.texcoord.rawValue].bufferIndex = BufferIndex.meshGenerics.rawValue

        descriptor.layouts[BufferIndex.meshPositions.rawValue].stride = 12
        descriptor.layouts[BufferIndex.meshPositions.rawValue].stepRate = 1
        descriptor.layouts[BufferIndex.meshPositions.rawValue].stepFunction = .perVertex

        descriptor.layouts[BufferIndex.meshGenerics.rawValue].stride = 8
        descriptor.layouts[BufferIndex.meshGenerics.rawValue].stepRate = 1
        descriptor.layouts[BufferIndex.meshGenerics.rawValue].stepFunction = .perVertex

        return descriptor
    }

    private static func buildMesh(device: MTLDevice, vertexDescriptor: MTLVertexDescriptor) throws -> MTKMesh {
        let allocator = MTKMeshBufferAllocator(device: device)
        let mesh = MDLMesh.newEllipsoid(withRadii: SIMD3<Float>(repeating: 100),
                                        radialSegments: 64,
                                        verticalSegments: 32,
                                        geometryType: .triangles,
                                        inwardNormals: false,
                                        hemisphere: false,
                                        allocator: allocator)

        let modelIODescriptor = MTKModelIOVertexDescriptorFromMetal(vertexDescriptor)
        guard let attributes = modelIODescriptor.attributes as? [MDLVertexAttribute] else {
            throw SetupError.badVertexDescriptor
        }
        attributes[VertexAttribute.position.rawValue].name = MDLVertexAttributePosition
        attributes[VertexAttribute.texcoord.rawValue].name = MDLVertexAttributeTextureCoordinate
        mesh.vertexDescriptor = modelIODescriptor

        return try MTKMesh(mesh: mesh, device: device)
    }
}

#if os(iOS)
import UIKit

/// UIKit's tap recognizer does not expose a configurable movement threshold.
/// This adapter applies the same semantic policy used by the Mac pointer path
/// and fails before a dragged touch can become a radial-menu activation.
private final class LowMovementTapGestureRecognizer: UITapGestureRecognizer {
    private let maximumMovementSquared: CGFloat
    private var initialLocation: CGPoint?

    init(
        maximumMovement: CGFloat,
        target: Any?,
        action: Selector?
    ) {
        maximumMovementSquared = maximumMovement * maximumMovement
        super.init(target: target, action: action)
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        if initialLocation == nil, let touch = touches.first {
            initialLocation = touch.location(in: view)
        }
        super.touchesBegan(touches, with: event)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        if let initialLocation, let touch = touches.first {
            let location = touch.location(in: view)
            let dx = location.x - initialLocation.x
            let dy = location.y - initialLocation.y
            if dx * dx + dy * dy > maximumMovementSquared {
                state = .failed
            }
        }
        super.touchesMoved(touches, with: event)
    }

    override func reset() {
        initialLocation = nil
        super.reset()
    }
}

/// iPad host for the shared `ViewportRenderer`. Wraps an `MTKView` in a
/// `UIViewRepresentable` and translates touch gestures into the same
/// orbit / pan / zoom input the macOS trackpad path feeds, so the renderer is
/// byte-identical across platforms:
///   • one-finger drag  → orbit
///   • two-finger drag  → pan
///   • pinch            → zoom (mirrors the macOS `magnify` convention)
///
/// The orbit/pan/zoom sign and gain match the validated macOS conventions;
/// if motion feels inverted on device, flip the `dy`/`dx` sign in the gesture
/// handlers — the renderer math is unchanged.
struct ThresholdiOSRenderView: UIViewRepresentable {
    let appModel: AppModel
    /// Loading or setup hides the viewport, so nothing is drawn. Slow ticks
    /// only request the scene's specialized pipeline.
    let isViewportCovered: Bool
    let isLoadingScreenVisible: Bool
    /// MetalKit drives iPad delegate callbacks on the main run loop. While a
    /// control surface is visible, 60 Hz leaves alternating ProMotion ticks for
    /// SwiftUI state publication and layout instead of letting 120 Hz command
    /// encoding monopolize the UI thread.
    let prioritizesControlUpdates: Bool
    let onRadialMenuRequest: (CGPoint) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(appModel: appModel)
    }

    func makeUIView(context: Context) -> MTKView {
        let device = MTLCreateSystemDefaultDevice()
        let view = TouchVisualizingMTKView(frame: .zero, device: device)
        let renderConfiguration = IOSViewportRenderConfiguration.rendering(
            for: UIDevice.current.userInterfaceIdiom == .phone ? .iPhone : .iPad
        )
        // Extended-range surface — same rationale as the macOS view: float
        // pixels + extended linear sRGB let graded highlights above SDR white
        // reach the display's EDR headroom (XDR iPhone/iPad panels). The
        // colorspace is set on the CAMetalLayer in configure() —
        // MTKView.colorspace is macOS-only.
        view.colorPixelFormat = renderConfiguration.colorPixelFormat
        view.depthStencilPixelFormat = renderConfiguration.depthStencilPixelFormat
        view.clearColor = renderConfiguration.clearColor
        view.clearDepth = renderConfiguration.clearDepth
        view.enableSetNeedsDisplay = false
        view.isPaused = false
        view.framebufferOnly = renderConfiguration.framebufferOnly
        view.autoResizeDrawable = renderConfiguration.automaticallyResizesDrawable
        view.isMultipleTouchEnabled = true
        view.inputSink = context.coordinator.inputController
        view.shouldAcceptViewportInput = { [weak appModel] in
            appModel?.inputOwnershipStore.canConsume(.viewport) ?? false
        }
        view.onRadialMenuRequest = onRadialMenuRequest
        view.delegate = context.coordinator
        context.coordinator.isViewportCovered = isViewportCovered
        context.coordinator.isLoadingScreenVisible = isLoadingScreenVisible
        context.coordinator.prioritizesControlUpdates = prioritizesControlUpdates
        context.coordinator.attachGestures(to: view)
        context.coordinator.configure(view)
        return view
    }

    func updateUIView(_ uiView: MTKView, context: Context) {
        context.coordinator.appModel = appModel
        context.coordinator.isViewportCovered = isViewportCovered
        context.coordinator.isLoadingScreenVisible = isLoadingScreenVisible
        context.coordinator.prioritizesControlUpdates = prioritizesControlUpdates
        guard let view = uiView as? TouchVisualizingMTKView else { return }
        view.inputSink = context.coordinator.inputController
        view.shouldAcceptViewportInput = { [weak appModel] in
            appModel?.inputOwnershipStore.canConsume(.viewport) ?? false
        }
        view.onRadialMenuRequest = onRadialMenuRequest
    }

    static func dismantleUIView(_ uiView: MTKView, coordinator: Coordinator) {
        uiView.delegate = nil
        if let view = uiView as? TouchVisualizingMTKView {
            view.clearTouchVisualizations()
            view.inputSink = nil
            view.onRadialMenuRequest = nil
        }
        coordinator.tearDown()
    }

    final class Coordinator: NSObject, MTKViewDelegate, UIGestureRecognizerDelegate {
        var appModel: AppModel
        let inputController = ViewportInputAccumulator()
        var isViewportCovered = false
        var isLoadingScreenVisible = false
        var prioritizesControlUpdates = false
        private var renderer: ViewportRenderer?

        // Incremental gesture tracking. UIPanGestureRecognizer reports cumulative
        // translation; we feed per-callback deltas (points) to match the macOS
        // per-event delta convention.
        private var lastOrbitTranslation: CGPoint = .zero
        private var lastPanTranslation: CGPoint = .zero
        private var lastPinchScale: CGFloat = 1.0
        private var orbitOwnsInput = false
        private var panOwnsInput = false
        private var pinchOwnsInput = false
        private var scenePanOwnsInput = false
        private var didTriggerSceneStepForCurrentPan = false
        private var cameraRecognizersSuspendedForScenePan = false
        private var activatedControlsEdgePans = Set<ObjectIdentifier>()
        private weak var oneFingerOrbit: UIPanGestureRecognizer?
        private weak var twoFingerPan: UIPanGestureRecognizer?
        private weak var threeFingerScenePan: UIPanGestureRecognizer?
        private weak var pinch: UIPinchGestureRecognizer?

        init(appModel: AppModel) {
            self.appModel = appModel
            super.init()
        }

        @MainActor
        func configure(_ view: MTKView) {
            configureViewport(view, appModel: appModel, inputController: inputController,
                              ownerID: ObjectIdentifier(self), renderer: &renderer)
            NotificationCenter.default.addObserver(
                self, selector: #selector(handleMemoryWarning),
                name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
        }

        @objc private func handleMemoryWarning() {
            renderer?.handleMemoryWarning()
        }

        /// Read each frame: the toggle, Low Power Mode and heat all change it.
        private func updateFrameRate(of view: MTKView) {
            let preferred = ViewportFrameRate.preferred(
                isPhone: UIDevice.current.userInterfaceIdiom == .phone, isCovered: isViewportCovered,
                prioritizesControls: prioritizesControlUpdates,
                interpolates: MetalFXModeSetting.renderFrameInterpolation)
            if view.preferredFramesPerSecond != preferred { view.preferredFramesPerSecond = preferred }
            let process = ProcessInfo.processInfo
            let rate = ViewportFrameRate.reachable(
                panelMaximum: view.window?.screen.maximumFramesPerSecond ?? 60, preferred: preferred,
                lowPower: process.isLowPowerModeEnabled,
                hot: process.thermalState == .serious || process.thermalState == .critical)
            renderer?.displayRefreshInterval = 1.0 / Double(rate)
        }

        func attachGestures(to view: UIView) {
            let orbit = UIPanGestureRecognizer(target: self, action: #selector(handleOrbit(_:)))
            orbit.minimumNumberOfTouches = 1
            orbit.maximumNumberOfTouches = 1
            orbit.delegate = self
            // Keep raw touches flowing to the view so the touch
            // visualization overlay can track fingers through the gesture.
            orbit.cancelsTouchesInView = false
            orbit.delaysTouchesBegan = false
            orbit.delaysTouchesEnded = false
            oneFingerOrbit = orbit

            let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
            pan.minimumNumberOfTouches = 2
            pan.maximumNumberOfTouches = 2
            pan.delegate = self
            pan.cancelsTouchesInView = false
            pan.delaysTouchesBegan = false
            pan.delaysTouchesEnded = false
            twoFingerPan = pan

            // Exact three-finger swipes browse scenes without competing with
            // the one-finger orbit or two-finger camera gestures.
            let scenePan = UIPanGestureRecognizer(
                target: self,
                action: #selector(handleScenePan(_:))
            )
            scenePan.minimumNumberOfTouches = 3
            scenePan.maximumNumberOfTouches = 3
            scenePan.delegate = self
            scenePan.cancelsTouchesInView = false
            scenePan.delaysTouchesBegan = false
            scenePan.delaysTouchesEnded = false
            scenePan.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
            threeFingerScenePan = scenePan

            let pinchGesture = UIPinchGestureRecognizer(target: self, action: #selector(handlePinch(_:)))
            pinchGesture.delegate = self
            pinchGesture.cancelsTouchesInView = false
            pinchGesture.delaysTouchesBegan = false
            pinchGesture.delaysTouchesEnded = false
            pinch = pinchGesture

            view.addGestureRecognizer(orbit)
            view.addGestureRecognizer(pan)
            view.addGestureRecognizer(scenePan)
            view.addGestureRecognizer(pinchGesture)

            // Reserve only edge-originating drags for phone quick controls.
            // Interior drags rotate immediately; canvas taps have no action.
            if UIDevice.current.userInterfaceIdiom == .phone {
                for edge in [UIRectEdge.left, .right] {
                    let edgePan = UIPanGestureRecognizer(
                        target: self,
                        action: #selector(handleControlsEdgePan(_:))
                    )
                    edgePan.minimumNumberOfTouches = 1
                    edgePan.maximumNumberOfTouches = 1
                    edgePan.delegate = self
                    edgePan.cancelsTouchesInView = false
                    edgePan.delaysTouchesBegan = false
                    edgePan.delaysTouchesEnded = false
                    edgePan.name = edge == .left ? "controlsEdgeLeft" : "controlsEdgeRight"
                    view.addGestureRecognizer(edgePan)
                    orbit.require(toFail: edgePan)
                }
            } else {
                let doubleTap = LowMovementTapGestureRecognizer(
                    maximumMovement: RadialActivationPolicy.maximumMovement(for: .touch),
                    target: self,
                    action: #selector(handleDoubleTap(_:))
                )
                doubleTap.numberOfTapsRequired = 2
                doubleTap.cancelsTouchesInView = false
                doubleTap.delaysTouchesBegan = false
                doubleTap.delaysTouchesEnded = false
                doubleTap.delegate = self
                view.addGestureRecognizer(doubleTap)
            }
        }

        func tearDown() {
            // Dismantling a view can bypass recognizer terminal callbacks.
            // Balance every successful claim so a stale viewport owner cannot
            // block the radial menu in the replacement scene/view.
            if orbitOwnsInput {
                orbitOwnsInput = false
                appModel.inputOwnershipStore.release(.viewport)
            }
            if panOwnsInput {
                panOwnsInput = false
                appModel.inputOwnershipStore.release(.viewport)
            }
            if pinchOwnsInput {
                pinchOwnsInput = false
                appModel.inputOwnershipStore.release(.viewport)
            }
            if scenePanOwnsInput {
                scenePanOwnsInput = false
                appModel.inputOwnershipStore.release(.viewport)
            }
            cameraRecognizersSuspendedForScenePan = false
            inputController.setFocus(false)
            renderer = nil
            Task { @MainActor [appModel, ownerID = ObjectIdentifier(self)] in
                appModel.clearViewportRendererHandlers(ownerID: ownerID)
            }
        }

        func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
            renderer?.drawableSizeDidChange(size)
        }

        func draw(in view: MTKView) {
            // EDR headroom is a live display property (it ramps with screen
            // brightness) — sample it every frame so the shader's display
            // mapping tracks what the panel can currently show.
            renderer?.displayEDRHeadroom = Float(view.window?.screen.currentEDRHeadroom ?? 1.0)
            updateFrameRate(of: view)
            renderer?.isViewportCovered = isViewportCovered
            renderer?.isLoadingScreenVisible = isLoadingScreenVisible
            renderer?.draw(appModel: appModel)
        }

        @objc private func handleOrbit(_ gesture: UIPanGestureRecognizer) {
            // UIKit includes movement in both the began and ended callbacks.
            // A short swipe may have no changed callback at all.
            let translation = gesture.translation(in: gesture.view)
            switch gesture.state {
            case .began:
                guard !orbitOwnsInput,
                      appModel.inputOwnershipStore.claim(.viewport) else { return }
                orbitOwnsInput = true
                lastOrbitTranslation = .zero
                inputController.setFocus(true)
                fallthrough
            case .changed, .ended:
                guard orbitOwnsInput, !scenePanOwnsInput else { return }
                let delta = SIMD2<Float>(Float(translation.x - lastOrbitTranslation.x),
                                         Float(translation.y - lastOrbitTranslation.y))
                lastOrbitTranslation = translation
                if simd_length_squared(delta) > 0 {
                    inputController.addOrbit(delta: delta)
                }
                if gesture.state == .ended {
                    lastOrbitTranslation = .zero
                    orbitOwnsInput = false
                    appModel.inputOwnershipStore.release(.viewport)
                }
            default:
                lastOrbitTranslation = .zero
                if orbitOwnsInput {
                    orbitOwnsInput = false
                    appModel.inputOwnershipStore.release(.viewport)
                }
            }
        }

        @objc private func handlePan(_ gesture: UIPanGestureRecognizer) {
            let translation = gesture.translation(in: gesture.view)
            switch gesture.state {
            case .began:
                guard !panOwnsInput,
                      appModel.inputOwnershipStore.claim(.viewport) else { return }
                panOwnsInput = true
                lastPanTranslation = .zero
                inputController.setFocus(true)
                fallthrough
            case .changed, .ended:
                guard panOwnsInput, !scenePanOwnsInput else { return }
                let delta = SIMD2<Float>(Float(translation.x - lastPanTranslation.x),
                                         Float(translation.y - lastPanTranslation.y))
                lastPanTranslation = translation
                if simd_length_squared(delta) > 0 {
                    inputController.addPan(delta: delta)
                }
                if gesture.state == .ended {
                    lastPanTranslation = .zero
                    panOwnsInput = false
                    appModel.inputOwnershipStore.release(.viewport)
                }
            default:
                lastPanTranslation = .zero
                if panOwnsInput {
                    panOwnsInput = false
                    appModel.inputOwnershipStore.release(.viewport)
                }
            }
        }

        @objc private func handlePinch(_ gesture: UIPinchGestureRecognizer) {
            switch gesture.state {
            case .began:
                guard gesture.numberOfTouches == 2,
                      !pinchOwnsInput,
                      appModel.inputOwnershipStore.claim(.viewport) else { return }
                pinchOwnsInput = true
                lastPinchScale = gesture.scale
                inputController.setFocus(true)
            case .changed:
                // UIPinchGestureRecognizer accepts more than two fingers. Once
                // a third arrives, hand ownership to scene navigation instead
                // of also changing the camera.
                guard gesture.numberOfTouches == 2, !scenePanOwnsInput else {
                    finishPinchInteraction()
                    return
                }
                guard pinchOwnsInput else { return }
                // Mirror the macOS `magnify` convention: pinch-out (scale > 1)
                // feeds a negative zoom delta, which the renderer maps to a
                // larger detail scale (zoom in).
                let delta = Float(gesture.scale - lastPinchScale)
                lastPinchScale = gesture.scale
                if delta != 0 {
                    inputController.addZoom(delta: -delta * 18.0)
                }
            default:
                finishPinchInteraction()
            }
        }

        private func finishPinchInteraction() {
            lastPinchScale = 1.0
            if pinchOwnsInput {
                pinchOwnsInput = false
                appModel.inputOwnershipStore.release(.viewport)
            }
        }

        @objc private func handleScenePan(_ gesture: UIPanGestureRecognizer) {
            switch gesture.state {
            case .began:
                guard !scenePanOwnsInput,
                      appModel.inputOwnershipStore.claim(.viewport) else { return }
                scenePanOwnsInput = true
                didTriggerSceneStepForCurrentPan = false
                inputController.clearCameraDeltas()
                suspendCameraRecognizersForScenePan()
            case .changed:
                triggerSceneStepIfNeeded(from: gesture)
            case .ended:
                triggerSceneStepIfNeeded(from: gesture)
                finishScenePanInteraction()
            default:
                finishScenePanInteraction()
            }
        }

        private func triggerSceneStepIfNeeded(from gesture: UIPanGestureRecognizer) {
            guard scenePanOwnsInput, !didTriggerSceneStepForCurrentPan else { return }
            let translation = gesture.translation(in: gesture.view)
            let step = SceneSwipeGesturePolicy.sceneStep(
                for: SIMD2(Float(translation.x), Float(translation.y))
            )
            guard step != 0 else { return }

            didTriggerSceneStepForCurrentPan = true
            inputController.requestSceneStep(step)
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        }

        private func finishScenePanInteraction() {
            didTriggerSceneStepForCurrentPan = false
            if scenePanOwnsInput {
                scenePanOwnsInput = false
                appModel.inputOwnershipStore.release(.viewport)
            }
            resumeCameraRecognizersAfterScenePan()
        }

        private func suspendCameraRecognizersForScenePan() {
            guard !cameraRecognizersSuspendedForScenePan else { return }
            cameraRecognizersSuspendedForScenePan = true

            oneFingerOrbit?.isEnabled = false
            twoFingerPan?.isEnabled = false
            pinch?.isEnabled = false

            // Disabling a recognizer normally produces a cancellation callback;
            // balance defensively in case teardown or routing skips one.
            lastOrbitTranslation = .zero
            if orbitOwnsInput {
                orbitOwnsInput = false
                appModel.inputOwnershipStore.release(.viewport)
            }
            lastPanTranslation = .zero
            if panOwnsInput {
                panOwnsInput = false
                appModel.inputOwnershipStore.release(.viewport)
            }
            finishPinchInteraction()
        }

        private func resumeCameraRecognizersAfterScenePan() {
            guard cameraRecognizersSuspendedForScenePan else { return }
            cameraRecognizersSuspendedForScenePan = false
            oneFingerOrbit?.isEnabled = true
            twoFingerPan?.isEnabled = true
            pinch?.isEnabled = true
        }

        @objc private func handleControlsEdgePan(_ gesture: UIPanGestureRecognizer) {
            let gestureID = ObjectIdentifier(gesture)

            switch gesture.state {
            case .began, .changed:
                guard !activatedControlsEdgePans.contains(gestureID),
                      let view = gesture.view as? TouchVisualizingMTKView else { return }

                // A pan can begin on vertical movement before the finger has
                // committed to a horizontal edge swipe. Decide only after a
                // clear horizontal displacement, so slow diagonal swipes are
                // not lost in the recognizer's initial threshold crossing.
                let translation = gesture.translation(in: view)
                let horizontalCommitDistance: CGFloat = 16
                guard abs(translation.x) >= horizontalCommitDistance else { return }
                activatedControlsEdgePans.insert(gestureID)

                let isInwardSwipe = gesture.name == "controlsEdgeLeft"
                    ? translation.x > 0
                    : translation.x < 0
                guard isInwardSwipe,
                      appModel.inputOwnershipStore.canConsume(.viewport) else { return }

                // Anchor at the side being touched so the phone quick controls
                // open beside the inward swipe.
                let anchor = CGPoint(
                    x: gesture.name == "controlsEdgeLeft" ? 0 : view.bounds.width,
                    y: gesture.location(in: view).y
                )
                view.onRadialMenuRequest?(anchor)

            case .ended, .cancelled, .failed:
                activatedControlsEdgePans.remove(gestureID)
            default:
                break
            }
        }

        @objc private func handleDoubleTap(_ gesture: UITapGestureRecognizer) {
            guard gesture.state == .ended,
                  UIDevice.current.userInterfaceIdiom != .phone,
                  appModel.inputOwnershipStore.canConsume(.viewport),
                  let view = gesture.view as? TouchVisualizingMTKView else { return }
            view.onRadialMenuRequest?(gesture.location(in: view))
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard appModel.inputOwnershipStore.canConsume(.viewport) else { return false }
            if gestureRecognizer.name == "controlsEdgeLeft" || gestureRecognizer.name == "controlsEdgeRight" {
                guard let pan = gestureRecognizer as? UIPanGestureRecognizer,
                      let view = pan.view else { return false }
                let start = pan.location(in: view)
                if gestureRecognizer.name == "controlsEdgeLeft" {
                    return start.x <= 28
                }
                return start.x >= view.bounds.width - 28
            }
            if gestureRecognizer === threeFingerScenePan,
               UIAccessibility.isVoiceOverRunning {
                return false
            }
            if gestureRecognizer === pinch {
                return gestureRecognizer.numberOfTouches == 2
            }
            return true
        }

        // Allow natural two-finger pan + zoom. Camera recognizers may be active
        // while a third finger lands, so allow scene-pan recognition long enough
        // to suspend them cleanly once it takes ownership.
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            let pair: Set<ObjectIdentifier> = [ObjectIdentifier(gestureRecognizer), ObjectIdentifier(other)]
            if let twoFingerPan, let pinch,
               pair == [ObjectIdentifier(twoFingerPan), ObjectIdentifier(pinch)] {
                return true
            }
            if let threeFingerScenePan {
                let scenePanID = ObjectIdentifier(threeFingerScenePan)
                let cameraRecognizers: [UIGestureRecognizer?] = [oneFingerOrbit, twoFingerPan, pinch]
                for cameraRecognizer in cameraRecognizers.compactMap({ $0 }) {
                    if pair == [scenePanID, ObjectIdentifier(cameraRecognizer)] {
                        return true
                    }
                }
            }
            return false
        }
    }
}
#endif
#endif
