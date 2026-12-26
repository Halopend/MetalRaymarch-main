import Foundation
import Observation
import Synchronization

/// Verified Engine, a trial on Vision Pro: one scene drawn by the engine in `Engine/` in place of the app's
/// own renderer. Never saved, and off at launch unless `THRESHOLD_VERIFIED_ENGINE=1`. The render thread reads the plain mirrors.
@Observable
final class EngineTrialSwitch {
    @MainActor static let shared = EngineTrialSwitch()

    /// What the two renderers are called wherever the app names them.
    static var verifiedName: String { String(localized: "Verified Engine") }
    static var standardName: String { String(localized: "Standard Engine") }

    /// A Space Ring Odyssey: a plain Kleinian, without the glow and surface effects the engine does not draw.
    static let sceneID = UUID(uuidString: "43F8F97E-592A-4511-A12E-4EDACFAA5BD4")!

    enum Status: Sendable, Equatable {
        case otherScene, unavailable, preparing, failed
        /// The pixels it draws for one eye.
        case drawing(width: Int, height: Int)
        var title: String {
            switch self {
            case .otherScene: String(localized: "Open A Space Ring Odyssey")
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
            case .otherScene: String(localized: "Standard Engine · This scene is not in the trial")
            case .unavailable: String(localized: "Standard Engine · Something here is not supported yet")
            case .preparing: String(localized: "Preparing the Verified Engine…")
            case .drawing: EngineTrialSwitch.verifiedName
            case .failed: String(localized: "Standard Engine · The Verified Engine could not start")
            }
        }
    }

    private static let mirror = Mutex((isEnabled: ProcessInfo.processInfo.environment["THRESHOLD_VERIFIED_ENGINE"] == "1", isSceneOpen: false))
    static var isEnabled: Bool { mirror.withLock { $0.isEnabled } }
    static var isSceneOpen: Bool { mirror.withLock { $0.isSceneOpen } }
    static func sceneChanged(to id: UUID?) { mirror.withLock { $0.isSceneOpen = id == sceneID } }

    var enabled = EngineTrialSwitch.isEnabled {
        didSet { let enabled = enabled; Self.mirror.withLock { $0.isEnabled = enabled } }
    }
    var status = Status.otherScene
}

#if os(visionOS)
@preconcurrency import CompositorServices
import Metal
import VerifiedEngine
import simd

/// The engine with the trial's scene. The scene stays where its file puts it, and the eyes move instead, so the
/// app's own placement, dragging and zoom apply without the engine knowing of them.
/// Made on a background task and then used only by the render actor.
final class EngineTrial: @unchecked Sendable {
    private struct Missing: Error {}
    private let renderer: VerifiedEngine.Renderer, file: SceneFile
    /// The app's model space to the engine's scene.
    private let sceneFromModel: simd_float4x4

    /// Reads the scene and compiles it, which takes too long for the render thread.
    init(device: MTLDevice) throws {
        guard let formula = Bundle.main.url(forResource: "Kleinian", withExtension: "threshfx", subdirectory: "VerifiedEngine"),
              let scene = Bundle.main.url(forResource: "A_Space_Ring_Odyssey_43F8F97E", withExtension: "thresh") else { throw Missing() }
        file = try SceneFile(data: Data(contentsOf: scene), formulas: SceneFile.formulas([FormulaFile(contentsOf: formula)]))
        let place = file.scene.nodes[0].placement
        var turned = simd_float4x4(place.rotation); for i in 0..<3 { turned[i] *= place.scale }
        turned[3] = SIMD4(place.position, 1); sceneFromModel = turned
        renderer = try VerifiedEngine.Renderer(device: device)
        try renderer.render(file.scene, camera: file.camera, width: 64, height: 64)
    }

    /// The scene with the values of this frame, as the app's own shader gets them: sliders, music and lights are in them.
    /// None of them makes the engine compile again.
    private func scene(_ u: Uniforms) -> VerifiedEngine.Scene {
        let values = (0..<16).map { FormulaCatalog.getParam(u.formulaParams, index: $0) }
        var scene = file.scene(with: Dictionary(uniqueKeysWithValues: values.enumerated().map { ($0.offset, $0.element) }), iterations: max(Int(u.fractalIterations), 2))
        let size = scene.nodes[0].placement.scale, c = u.colorScheme, light = u.precomputedLighting
        // The room kept clear. Off is a strength of 0: leaving it out would compile another program.
        let clears = u.safetyBubbleEnabled != 0 && u.safetyBubbleRadius > 0
        scene.clearing = Clearing(radius: max(u.safetyBubbleRadius, 1e-4) * size, squareness: u.safetyBubbleShape,
                                  fade: u.safetyBubbleFadeEnabled != 0 ? u.safetyBubbleFadeWidth * size : 0, strength: clears ? u.safetyBubbleStrength : 0)
        func color(_ packed: UInt32) -> SIMD3<Float> { SIMD3(Float(packed & 1023), Float(packed >> 10 & 1023), Float(packed >> 20 & 1023)) / 1023 }
        func place(_ p: SIMD3<Float>, _ w: Float) -> SIMD3<Float> { let q = sceneFromModel * SIMD4(p, w); return SIMD3(q.x, q.y, q.z) }
        var p = scene.palette ?? Palette()
        p.stops = withUnsafeBytes(of: c.gradientStops) { Array($0.bindMemory(to: SIMD4<Float>.self).prefix(Int(c.gradientStopCount))) }
        if p.stops.isEmpty { p.stops = [SIMD4(1, 1, 1, 0)] }
        p.mapping = Palette.Mapping(rawValue: Int(c.colorMappingMode)) ?? .blended
        p.repeats = c.gradientRepeat; p.smoothing = c.gradientSmoothing; p.loops = c.gradientLoopSmooth != 0
        p.mix = u.colorMix; p.passes = max(Int(u.colorIterations), 1)
        // The app has already moved what moves, so the engine's own clock stands at 1.
        p.offset = c.gradientOffset; p.cycling = 0
        p.hueSpeed = c.hueCyclePhase / (2 * .pi); p.hueAmount = c.hueRotationEnabled != 0 ? c.hueRotationIntensity : 0; scene.time = 1
        p.sun = place(light.sunDir, 0) / size; p.sunStrength = light.sunDiffuseScale; if simd_length(p.sun) > 1e-4 { scene.light = simd_normalize(p.sun) }
        p.spot = place(light.spotLightPosition, 1); p.spotStrength = light.lightIntensity; p.spotWarmth = light.spotWarmth; p.shininess = light.specPower
        p.unit = size; p.corners = c.aoStrength
        p.fog = SIMD3(u.precomputedFog.color.x, u.precomputedFog.color.y, u.precomputedFog.color.z); p.fogAmount = u.precomputedFog.fog.x
        p.bloom = color(c.bloomColorRGB10); p.bloomStrength = c.bloomEnabled != 0 ? c.bloomStrength : 0
        p.saturation = c.saturation; p.contrast = c.contrast; p.gamma = c.gamma; p.vibrance = c.vibrance
        p.shadows = c.shadows; p.highlights = c.highlights; p.curve = c.colorCurve; p.tonemap = c.tonemapStrength
        scene.palette = p
        return scene
    }

    /// Whether the frame uses nothing the engine lacks. The glass floor and hand attraction do not count: they are left out.
    static func canDraw(_ settings: RenderSettingsSnapshot, _ u: Uniforms) -> Bool {
        let c = u.colorScheme
        let shape = settings.fractalType == .kleinian && settings.shaderBinding == nil && u.spaceWarpStack.count == 0
            && settings.scenePrimitives.isEmpty && u.boundingSphereRadius == 0 && u.boundToSpaceMode == 0
            && u.sphericalInversionMode == 0 && u.sphereProjectionBlend == 0 && u.safetyBubbleShape <= 1
        let look = u.surfaceEffect.mode == 0 && u.precomputedLighting.surfaceLighting.x == 0 && !settings.foldSeams.enabled
            && c.cellShadingEnabled == 0 && c.pulseEnabled == 0 && c.edgeDetectionEnabled == 0 && c.beatFlashEnabled == 0
            && (c.glowEnabled == 0 || c.glowIntensity <= 0) && c.neonIntensity == 0
        return shape && look
    }

    /// Adds the whole scene, colour and depth, to a frame. When it throws, the app's renderer can still draw the
    /// frame: that clears what is there.
    /// Returns the pixels drawn for one eye.
    func encode(_ uniforms: UniformsArray, drawable: LayerRenderer.Drawable, to command: MTLCommandBuffer) throws -> SIMD2<Int> {
        let u = uniforms.uniforms.0, modelFromEyes = [u.inverseModelViewMatrix, uniforms.uniforms.1.inverseModelViewMatrix]
        let sceneFromHead = sceneFromModel * modelFromEyes[0] * drawable.views[0].transform.inverse
        let viewer = SIMD3(sceneFromHead[3].x, sceneFromHead[3].y, sceneFromHead[3].z)
        // The scene's units in one metre of the room.
        let scale = simd_length(sceneFromHead[2])
        let maps = drawable.rasterizationRateMaps
        let views = drawable.views.indices.map { k -> EyeView in
            let place = drawable.views[k].textureMap
            let map = maps.indices.contains(place.textureIndex) ? maps[place.textureIndex] : maps.first
            let layer = map.map { min(place.sliceIndex, $0.layerCount - 1) } ?? 0
            let size = map?.physicalSize(layer: layer) ?? MTLSize(width: Int(place.viewport.width), height: Int(place.viewport.height), depth: 1)
            return EyeView(sceneFromEye: sceneFromModel * modelFromEyes[k], projection: drawable.computeProjection(viewIndex: k),
                           width: size.width, height: size.height, viewer: viewer, rates: map, layer: layer,
                           far: file.camera.far * max(scale, 1) + simd_distance(viewer, file.camera.eye))
        }
        try renderer.encode(scene(u), views: views, options: .init(castsShadows: u.shadowsEnabled != 0), to: command)
        for (k, view) in drawable.views.enumerated() {
            let place = view.textureMap, pass = MTLRenderPassDescriptor()
            let color = drawable.colorTextures[place.textureIndex], depth = drawable.depthTextures[place.textureIndex]
            // Eyes side by side in one texture: only the first clears it.
            let isShared = drawable.views[..<k].contains { $0.textureMap.textureIndex == place.textureIndex && $0.textureMap.sliceIndex == place.sliceIndex }
            pass.colorAttachments[0].texture = color; pass.colorAttachments[0].slice = place.sliceIndex
            pass.colorAttachments[0].loadAction = isShared ? .load : .clear; pass.colorAttachments[0].storeAction = .store
            pass.depthAttachment.texture = depth; pass.depthAttachment.slice = place.sliceIndex
            pass.depthAttachment.loadAction = isShared ? .load : .clear; pass.depthAttachment.clearDepth = 0; pass.depthAttachment.storeAction = .store
            // The engine's vertex shader names a layer. Metal's validation, on when run from Xcode, stops the app if the pass has none.
            pass.renderTargetArrayLength = 1
            guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { throw Missing() }
            defer { encoder.endEncoding() }
            encoder.label = "Verified Engine"
            let corner = maps.isEmpty ? SIMD2(Float(place.viewport.originX), Float(place.viewport.originY)) : .zero
            try renderer.show(eye: k, view: views[k], corner: corner, color: color.pixelFormat, depth: depth.pixelFormat, in: encoder)
        }
        return SIMD2(views[0].width, views[0].height)
    }
}

/// What the render actor keeps of the trial.
struct EngineTrialState {
    enum Engine { case none, preparing, ready(EngineTrial), failed }
    var engine = Engine.none
    /// Whether it drew the last frame.
    var isDrawing = false
    /// The GPU's time for a frame, smoothed, whichever renderer drew it.
    var gpuMs = 0.0
    var published: EngineTrialSwitch.Status?
    var banner = EngineBanner()
}

extension Renderer {
    /// Draws the frame with the trial's engine when it is switched on and can. False leaves the frame to the app's
    /// renderer, which is also what draws while the engine gets ready. `isPlain` is a frame without filters.
    func encodeEngineTrial(isPlain: Bool, settings: RenderSettingsSnapshot, drawable: LayerRenderer.Drawable, commandBuffer: MTLCommandBuffer) -> Bool {
        guard EngineTrialSwitch.isEnabled else {
            if engineTrial.published != nil {
                engineTrial.published = nil; engineTrial.engine = .none   // gives its memory back
                engineTrial.banner.show(EngineTrialSwitch.standardName)
            }
            return false
        }
        guard EngineTrialSwitch.isSceneOpen else { publishEngineTrial(.otherScene); return false }
        guard isPlain, !passthroughBackgroundActive, !MarchHeatmapSwitch.isEnabled, !FoveationViewSwitch.isEnabled,
              EngineTrial.canDraw(settings, uniforms[0].uniforms.0) else {
            publishEngineTrial(.unavailable); return false
        }
        switch engineTrial.engine {
        case .none:
            engineTrial.engine = .preparing; publishEngineTrial(.preparing)
            let device = device
            Task.detached(priority: .userInitiated) { [weak self] in
                let made = Result { try EngineTrial(device: device) }
                await self?.installEngineTrial(made)
            }
            return false
        case .preparing: publishEngineTrial(.preparing); return false
        case .failed: publishEngineTrial(.failed); return false
        case .ready(let trial):
            do {
                let drawn = try trial.encode(uniforms[0], drawable: drawable, to: commandBuffer)
                publishEngineTrial(.drawing(width: drawn.x, height: drawn.y))
            } catch { engineTrialFailed(error); return false }
            return true
        }
    }

    private func installEngineTrial(_ made: Result<EngineTrial, any Error>) {
        // Switched off, or stopped, in the meantime.
        guard !hasStopped, case .preparing = engineTrial.engine else { return }
        switch made {
        case .success(let trial): engineTrial.engine = .ready(trial)
        case .failure(let error): engineTrialFailed(error)
        }
    }

    private func engineTrialFailed(_ error: any Error) {
        print("⚠️ Verified Engine: \(error.localizedDescription)")
        engineTrial.engine = .failed; publishEngineTrial(.failed)
    }

    private func publishEngineTrial(_ status: EngineTrialSwitch.Status) {
        guard engineTrial.published != status else { return }
        // Another size is no news.
        if case .drawing = status, case .drawing = engineTrial.published {} else { engineTrial.banner.show(status.banner) }
        engineTrial.published = status
        Task { @MainActor in EngineTrialSwitch.shared.status = status }
    }
}
#endif
