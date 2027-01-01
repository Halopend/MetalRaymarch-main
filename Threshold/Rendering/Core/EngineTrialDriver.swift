import Foundation
import Observation
import Synchronization
#if os(visionOS)
@preconcurrency import CompositorServices
#endif
import Metal
import VerifiedEngine
import simd

/// Verified Engine, a trial on every platform: scenes the engine in `Engine/` can draw whole are drawn by it, in place of the
/// app's own renderer. On at a first launch, and the choice is kept. `THRESHOLD_VERIFIED_ENGINE=1` or `0` decides it for one
/// run. Tests and benchmarks draw with the Standard Engine unless that says otherwise, so their pictures and timings stay
/// what they were. The render thread reads the plain mirror.
@Observable
final class EngineTrialSwitch {
    @MainActor static let shared = EngineTrialSwitch()

    /// What the two renderers are called wherever the app names them.
    static var verifiedName: String { String(localized: "Verified Engine") }
    static var standardName: String { String(localized: "Standard Engine") }

    enum Status: Sendable, Equatable {
        case unavailable, preparing, failed
        /// The pixels it draws for one eye.
        case drawing(width: Int, height: Int)
        var title: String {
            switch self {
            case .unavailable: String(localized: "Something here is not supported yet")
            case .preparing: String(localized: "Preparing…")
            case .drawing(let width, let height): String(localized: "Drawing at \(width) × \(height)")
            case .failed: String(localized: "Could not start")
            }
        }
        var isDrawing: Bool { if case .drawing = self { true } else { false } }
        /// Said in the scene when it changes: which engine draws now, and why.
        var banner: String {
            switch self {
            case .unavailable: String(localized: "Standard Engine · Something here is not supported yet")
            case .preparing: String(localized: "Preparing the Verified Engine…")
            case .drawing: EngineTrialSwitch.verifiedName
            case .failed: String(localized: "Standard Engine · The Verified Engine could not start")
            }
        }
    }

    static let defaultsKey = "verifiedEngineEnabled"
    /// What a launch starts with: what the run was told, else off for a test or a benchmark, else the saved choice, else on.
    static func atLaunch(environment: [String: String] = ProcessInfo.processInfo.environment, saved: Bool? = UserDefaults.standard.object(forKey: defaultsKey) as? Bool) -> Bool {
        if let told = environment["THRESHOLD_VERIFIED_ENGINE"] { return told == "1" }
        if environment["XCTestConfigurationFilePath"] != nil || environment["THRESHOLD_BENCHMARK"] != nil { return false }
        return saved ?? true
    }
    private static let mirror = Mutex(atLaunch())
    /// Also while a formula is shown step by step, which only this engine can.
    static var isEnabled: Bool { mirror.withLock { $0 } || FormulaStepping.current != nil }

    var enabled = mirror.withLock { $0 } {
        didSet {
            let enabled = enabled; Self.mirror.withLock { $0 = enabled }
            // A test that flips it must not leave its choice behind.
            if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil { UserDefaults.standard.set(enabled, forKey: Self.defaultsKey) }
        }
    }
    /// A trial inside the trial: rays that start together in scenes with a glow. Off at launch, like the engine.
    private static let sharing = Mutex(false)
    static var sharesGlow: Bool { sharing.withLock { $0 } }
    var sharesGlow = false {
        didSet { let shares = sharesGlow; Self.sharing.withLock { $0 = shares } }
    }
    /// Adaptive Sampling: traces every second pixel each way, then the rest only where neighbours differ. Off until switched on, then kept on this device.
    static let samplingKey = "adaptiveSamplingEnabled"
    /// Off for a test or a benchmark, else the saved choice.
    static func samplesAtLaunch(_ key: String = samplingKey, environment: [String: String] = ProcessInfo.processInfo.environment, store: UserDefaults = .standard) -> Bool {
        environment["XCTestConfigurationFilePath"] == nil && environment["THRESHOLD_BENCHMARK"] == nil && store.bool(forKey: key)
    }
    /// A test or a benchmark that flips it must not leave its choice behind.
    static func keepSampling(_ isOn: Bool, _ key: String = samplingKey, environment: [String: String] = ProcessInfo.processInfo.environment, store: UserDefaults = .standard) {
        if environment["XCTestConfigurationFilePath"] == nil, environment["THRESHOLD_BENCHMARK"] == nil { store.set(isOn, forKey: key) }
    }
    private static let sampling = Mutex(samplesAtLaunch())
    static var adaptiveSampling: Bool { sampling.withLock { $0 } }
    var adaptiveSampling = sampling.withLock { $0 } {
        didSet { let isOn = adaptiveSampling; Self.sampling.withLock { $0 = isOn }; Self.keepSampling(isOn) }
    }
    /// Wavefront Rendering: all rays of an eye wait in one line, and lanes that are done take the next. With Adaptive Sampling the first pass is every
    /// fourth pixel. Off until switched on, then kept on this device.
    static let wavefrontKey = "wavefrontRenderingEnabled"
    private static let waves = Mutex(samplesAtLaunch(wavefrontKey))
    static var wavefront: Bool { waves.withLock { $0 } }
    var wavefront = waves.withLock { $0 } { didSet { let isOn = wavefront; Self.waves.withLock { $0 = isOn }; Self.keepSampling(isOn, Self.wavefrontKey) } }
    /// With Upscaling on Vision Pro, the engine traces edges with rays of their own. Off is Upscaling as it was: fewer pixels with one
    /// ray each, enlarged by Apple's scaler. For comparing the two; it has no control and is not kept.
    private static let edges = Mutex(true)
    static var tracesEdges: Bool { get { edges.withLock { $0 } } set { edges.withLock { $0 = newValue } } }
    var status = Status.unavailable
    /// Whether it draws the scene now.
    @MainActor var draws: Bool { (enabled || FormulaStepsMode.shared.isInScene) && status.isDrawing }
    /// The last change of engine, for a banner over the viewport. A headset draws its own in the scene.
    var notice: Notice?
    struct Notice: Equatable { let text: String, id = UUID() }
}

extension EngineTrial {
    /// What one eye sees in the small picture of an upscaled frame, with the little margin its upscaler reads.
    static func view(_ upscale: FoveatedUpscaleDriver.Frame, eye k: Int, sceneFromEye: simd_float4x4, projection: simd_float4x4, viewer: SIMD3<Float>, far: Float) -> EyeView {
        let size = upscale.plan.eyes[k].shadedSize, eye = upscale.inputs.eyes[k]
        return EyeView(sceneFromEye: sceneFromEye, projection: projection, width: size.width, height: size.height, viewer: viewer,
                       rates: eye.rateMap, layer: eye.layer, pixel: SIMD2<Float>(upscale.plan.factor), far: far)
    }

    /// Puts an eye's last picture in the small textures of an upscaled frame. `FoveatedUpscaleDriver.land` enlarges it.
    static func show(eye k: Int, _ view: EyeView, in upscale: FoveatedUpscaleDriver.Frame, clear: MTLClearColor, with renderer: VerifiedEngine.Renderer, to command: MTLCommandBuffer) throws {
        let targets = upscale.entry.sceneTargets, encoding = FoveatedUpscale.colorEncoding(for: targets.color.pixelFormat), pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = targets.color; pass.colorAttachments[0].slice = k
        pass.colorAttachments[0].loadAction = .clear; pass.colorAttachments[0].storeAction = .store; pass.colorAttachments[0].clearColor = FoveatedUpscale.encoded(clear, encoding)
        pass.depthAttachment.texture = targets.depth; pass.depthAttachment.slice = k
        pass.depthAttachment.loadAction = .clear; pass.depthAttachment.clearDepth = 0; pass.depthAttachment.storeAction = .store
        try show(eye: k, view, in: pass, storesRoots: encoding == .squareRoot, with: renderer, to: command)
    }

    #if os(visionOS)
    /// Adds the whole scene, colour and depth, to a frame. When it throws, the app's renderer can still draw the
    /// frame: that clears what is there.
    /// With `upscale`, the scene goes into its small textures instead, for the caller to enlarge into the drawable.
    /// Returns the pixels drawn for one eye.
    func encode(_ uniforms: UniformsArray, drawable: LayerRenderer.Drawable, upscale: FoveatedUpscaleDriver.Frame? = nil, colorOverride: MTLTexture? = nil, to command: MTLCommandBuffer) throws -> SIMD2<Int> {
        let u = uniforms.uniforms.0, modelFromEyes = [u.inverseModelViewMatrix, uniforms.uniforms.1.inverseModelViewMatrix]
        let head = modelFromEyes[0] * drawable.views[0].transform.inverse, viewer = SIMD3(head[3].x, head[3].y, head[3].z)
        let maps = drawable.rasterizationRateMaps
        let views = drawable.views.indices.map { k -> EyeView in
            if let upscale { return Self.view(upscale, eye: k, sceneFromEye: modelFromEyes[k], projection: drawable.computeProjection(viewIndex: k), viewer: viewer, far: u.maxViewDistance) }
            let place = drawable.views[k].textureMap
            let map = maps.indices.contains(place.textureIndex) ? maps[place.textureIndex] : maps.first
            let layer = map.map { min(place.sliceIndex, $0.layerCount - 1) } ?? 0
            let size = map?.physicalSize(layer: layer) ?? MTLSize(width: Int(place.viewport.width), height: Int(place.viewport.height), depth: 1)
            return EyeView(sceneFromEye: modelFromEyes[k], projection: drawable.computeProjection(viewIndex: k),
                           width: size.width, height: size.height, viewer: viewer, rates: map, layer: layer,
                           far: u.maxViewDistance)
        }
        try encode(views, to: command)
        let clear = MTLClearColor(red: 0, green: 0, blue: 0, alpha: u.passthroughBackground != 0 ? 0 : 1)
        if let upscale {
            for k in views.indices { try Self.show(eye: k, views[k], in: upscale, clear: clear, with: renderer, to: command) }
            return SIMD2(views[0].width, views[0].height)
        }
        for (k, view) in drawable.views.enumerated() {
            let place = view.textureMap, pass = MTLRenderPassDescriptor()
            let color = drawable.colorTextures[place.textureIndex], depth = drawable.depthTextures[place.textureIndex]
            // Eyes side by side in one texture: only the first clears it.
            let isShared = drawable.views[..<k].contains { $0.textureMap.textureIndex == place.textureIndex && $0.textureMap.sliceIndex == place.sliceIndex }
            pass.colorAttachments[0].texture = colorOverride ?? color; pass.colorAttachments[0].slice = colorOverride == nil ? place.sliceIndex : k
            pass.colorAttachments[0].loadAction = isShared && colorOverride == nil ? .load : .clear; pass.colorAttachments[0].storeAction = .store
            pass.depthAttachment.texture = depth; pass.depthAttachment.slice = place.sliceIndex
            pass.depthAttachment.loadAction = isShared ? .load : .clear; pass.depthAttachment.clearDepth = 0; pass.depthAttachment.storeAction = .store
            pass.colorAttachments[0].clearColor = clear
            let corner = maps.isEmpty ? SIMD2(Float(place.viewport.originX), Float(place.viewport.originY)) : .zero
            try Self.show(eye: k, views[k], in: pass, corner: corner, with: renderer, to: command)
        }
        return SIMD2(views[0].width, views[0].height)
    }
    #endif
}

/// Decides, frame by frame, whether the engine draws, and gets it ready in the background. Used only by one renderer's thread.
final class EngineTrialDriver {
    /// Work on a background task. The next frame takes in what it made.
    private final class Making: Sendable {
        let done = Mutex<(@Sendable (EngineTrialDriver) -> Void)?>(nil)
    }
    private var trial: EngineTrial?, making: Making?, hasFailed = false
    private var published: EngineTrialSwitch.Status?
    /// Set before each frame of a headset with Upscaling, see EngineTrial. False everywhere else.
    var tracesEdges = false, drawnShare: Float = 1
    /// Whether the last frame the engine was asked for is drawn that way.
    var tracedEdges: Bool { trial?.tracedEdges ?? false }
    /// Of the engine, for the frames that it draws.
    var shaderStatus: ShaderStatus { trial?.shaderStatus ?? ShaderStatus() }
    /// Told each time another engine takes over, or gets ready to.
    var announce: (String) -> Void = { text in Task { @MainActor in EngineTrialSwitch.shared.notice = .init(text: text) } }

    /// The engine, if it is switched on, ready, and can draw all of this frame. Until then nil leaves the frame to the app's
    /// own renderer. `isPlain` is false for a frame with something around the scene that the engine would lose.
    func engine(for settings: RenderSettingsSnapshot, _ u: Uniforms, head: HeadMirrors.Head = .unknown, isPlain: Bool = true, bakeRequest: UInt64 = 0, device: MTLDevice) -> EngineTrial? {
        guard EngineTrialSwitch.isEnabled else {
            if published != nil { published = nil; trial = nil; making = nil; hasFailed = false; announce(EngineTrialSwitch.standardName) }   // gives its memory back
            return nil
        }
        guard isPlain, !MarchHeatmapSwitch.isEnabled, EngineTrial.canDraw(settings, u) else { publish(.unavailable); return nil }
        return prepare(for: settings, u, head: head, bakeRequest: bakeRequest, device: device)
    }

    /// Whether the engine draws this scene, or gets ready to. Not once it is known that the other renderer draws. Then a Kaleidoscope
    /// layer is left to it, and the other renderer's shader is not missed.
    func takes(_ settings: RenderSettingsSnapshot) -> Bool {
        EngineTrialSwitch.isEnabled && published != .unavailable && published != .failed && EngineTrial.mayDraw(settings)
    }

    /// Gets the engine ready for a scene. The engine that can draw it now, if there is one. Without uniforms it only asks.
    func prepare(for settings: RenderSettingsSnapshot, _ u: Uniforms? = nil, head: HeadMirrors.Head = .unknown, bakeRequest: UInt64 = 0, device: MTLDevice) -> EngineTrial? {
        if let done = making?.done.withLock({ $0 }) { making = nil; done(self) }
        if hasFailed { publish(.failed); return nil }
        guard let trial else {
            inBackground {
                let made = Result { let trial = try EngineTrial(device: device); trial.stepped = FormulaStepping.stepper(); return trial }
                return { driver in switch made { case .success(let trial): driver.trial = trial; case .failure(let error): driver.fail(error) } }
            }
            publish(.preparing); return nil
        }
        trial.sharesGlow = EngineTrialSwitch.sharesGlow; trial.adaptiveSampling = EngineTrialSwitch.adaptiveSampling; trial.wavefront = EngineTrialSwitch.wavefront
        trial.tracesEdges = tracesEdges; trial.drawnShare = drawnShare
        let unread = trial.unread(settings)
        if !unread.isEmpty {
            inBackground {
                let read = Dictionary(uniqueKeysWithValues: Dictionary(grouping: unread, by: \.key).map { ($0.key, trial.read($0.value[0])) })
                return { $0.trial?.keep(read) }
            }
        }
        let eye = u?.inverseModelViewMatrix[3] ?? .zero
        do {
            let isReady = unread.isEmpty ? try trial.choose(settings, u, viewer: SIMD3(eye.x, eye.y, eye.z), head: head, bakeRequest: bakeRequest) { scene, options in
                // What does not compile is kept by the engine, and thrown at the next frame.
                inBackground { _ = try? trial.renderer.prepare(scene, options: options); return { _ in } }
            } : trial.stays()
            if isReady { return trial }
            publish(.preparing); return nil
        } catch {   // the scene brings something the engine cannot read or compile
            if published != .unavailable { print("⚠️ Verified Engine: \(error.localizedDescription)") }
            publish(.unavailable); return nil
        }
    }

    /// One piece of work at a time. A frame that still needs something else asks again.
    private func inBackground(_ work: @escaping @Sendable () -> @Sendable (EngineTrialDriver) -> Void) {
        guard making == nil else { return }
        let making = Making(); self.making = making
        Task.detached(priority: .userInitiated) { let done = work(); making.done.withLock { $0 = done } }
    }

    func drew(width: Int, height: Int) { publish(.drawing(width: width, height: height)) }

    /// Something is wrong with the engine itself, so the app's own renderer draws until the switch is used again.
    func fail(_ error: any Error) {
        print("⚠️ Verified Engine: \(error.localizedDescription)")
        trial = nil; hasFailed = true
    }

    private func publish(_ status: EngineTrialSwitch.Status) {
        guard published != status else { return }
        // Another size is no news.
        if status.isDrawing, published?.isDrawing == true {} else { announce(status.banner) }
        published = status
        Task { @MainActor in EngineTrialSwitch.shared.status = status }
    }
}

#if os(visionOS)
/// What the render actor keeps of the trial.
struct EngineTrialState {
    let driver = EngineTrialDriver()
    /// Whether it drew the last frame.
    var isDrawing = false
    /// Whether the last frame was upscaled by tracing its edges.
    var tracesEdges = false
    /// The GPU's time for a frame, smoothed, whichever renderer drew it.
    var gpuMs = 0.0
    var banner = EngineBanner()
    /// Where a Kaleidoscope's mirrors stay, when they do not follow the head.
    var heldMirrors: HeadMirrors.Held?
}

extension Renderer {
    /// Whether the engine is ready for a scene it probably draws. Starts getting it ready if not, so that the scene does
    /// not have to wait for the app's own shader first.
    func isEngineReady(for settings: RenderSettingsSnapshot) -> Bool {
        guard EngineTrial.mayDraw(settings) else { return false }
        let driver = engineTrial.driver; var said: String?
        driver.announce = { said = $0 }
        defer { if let said { engineTrial.banner.show(said) } }
        driver.tracesEdges = EngineTrialSwitch.tracesEdges && FoveatedUpscale.engages(upscaleStepForFrame()); driver.drawnShare = 1
        return driver.prepare(for: settings, device: device) != nil
    }

    /// The head in the scene's space, or where it was when the mirrors were told to stay, and where the layer's Centre points: each eye's ray through that place in its view, averaged.
    private func mirrorsHead(_ settings: CustomFilterSettings, scene: UInt64, _ drawable: LayerRenderer.Drawable) -> HeadMirrors.Head {
        var modelFromHead = uniforms[0].uniforms.0.inverseModelViewMatrix * drawable.views[0].transform.inverse
        if let now = drawable.deviceAnchor?.originFromAnchorTransform {   // without tracking there is no room to stay in
            modelFromHead = modelFromHead * now.inverse * HeadMirrors.pose(settings, now: now, scene: scene, held: &engineTrial.heldMirrors)
        }
        func direction(_ v: SIMD3<Float>) -> SIMD3<Float> { let d = modelFromHead * SIMD4(v, 0); return SIMD3(d.x, d.y, d.z) }
        let place = SIMD4(settings.value(at: 3) * 2 - 1, 1 - settings.value(at: 4) * 2, 0.5, 1); var aim = SIMD3<Float>.zero
        for (k, view) in drawable.views.enumerated() {
            let p = drawable.computeProjection(viewIndex: k).inverse * place; guard abs(p.w) > 1e-8 else { continue }
            let d = view.transform * SIMD4(simd_normalize(SIMD3(p.x, p.y, p.z) / p.w), 0); aim += SIMD3(d.x, d.y, d.z)
        }
        let centre = modelFromHead[3]
        return .init(centre: SIMD3(centre.x, centre.y, centre.z), axis: direction(simd_length(aim) > 1e-6 ? aim : SIMD3(0, 0, -1)), right: direction(SIMD3(1, 0, 0)))
    }

    /// Draws the frame with the trial's engine when it is switched on and can. False leaves the frame to the app's
    /// renderer. With `upscale`, a frame it draws still has to be enlarged into the drawable. `colorOverride` is where a filter reads the scene from, one slice for each eye.
    func encodeEngineTrial(settings: RenderSettingsSnapshot, sceneGeneration: UInt64, drawable: LayerRenderer.Drawable, upscale: FoveatedUpscaleDriver.Frame?, colorOverride: MTLTexture?, commandBuffer: MTLCommandBuffer) -> Bool {
        let driver = engineTrial.driver; var said: String?
        driver.announce = { said = $0 }
        defer { if let said { engineTrial.banner.show(said) } }
        if settings.headMirrors == nil { engineTrial.heldMirrors = nil }
        driver.tracesEdges = EngineTrialSwitch.tracesEdges && upscale != nil
        driver.drawnShare = upscale.map { Float(1 / max($0.plan.factor.x, $0.plan.factor.y, 1)) } ?? 1
        guard let trial = driver.engine(for: settings, uniforms[0].uniforms.0, head: settings.headMirrors.map { mirrorsHead($0, scene: sceneGeneration, drawable) } ?? .unknown, isPlain: !FoveationViewSwitch.isEnabled, bakeRequest: appModel.shaderBakeRequests.load(ordering: .relaxed), device: device) else { return false }
        do {
            let drawn = try trial.encode(uniforms[0], drawable: drawable, upscale: upscale, colorOverride: colorOverride, to: commandBuffer)
            driver.drew(width: drawn.x, height: drawn.y)
            return true
        } catch { driver.fail(error); return false }
    }
}
#endif
