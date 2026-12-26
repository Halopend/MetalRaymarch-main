import Foundation
import Observation
import Synchronization

/// Verified Engine, a trial on Vision Pro: scenes the engine in `Engine/` can draw whole are drawn by it, in place of the
/// app's own renderer. Never saved, and off at launch unless `THRESHOLD_VERIFIED_ENGINE=1`. The render thread reads the
/// plain mirror.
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

    private static let mirror = Mutex(ProcessInfo.processInfo.environment["THRESHOLD_VERIFIED_ENGINE"] == "1")
    static var isEnabled: Bool { mirror.withLock { $0 } }

    var enabled = EngineTrialSwitch.isEnabled {
        didSet { let enabled = enabled; Self.mirror.withLock { $0 = enabled } }
    }
    var status = Status.unavailable
}

#if os(visionOS)
@preconcurrency import CompositorServices
import Metal
import VerifiedEngine
import simd

/// The effect files a scene brings: its surface effect, and its own atmosphere besides fog and glow.
struct EngineEffects: Sendable {
    var surface: EmbeddedFormula?, atmosphere: EmbeddedFormula?
    /// Other files need another engine, which gets ready in the background like the first.
    var key: String { (surface?.sourceHash ?? "") + "+" + (atmosphere?.sourceHash ?? "") }
    var isEmpty: Bool { surface == nil && atmosphere == nil }

    init(_ config: SurfaceEffectConfig) { surface = config.effect; atmosphere = config.atmosphere }

    /// An app effect as the file the engine reads.
    static func file(_ effect: EmbeddedFormula, kind: String) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["threshfx": 2, "effect": [
            "kind": kind, "id": effect.id, "name": effect.name, "functionStem": effect.functionStem, "source": effect.metalSource]])
    }
}

/// The engine and the files it draws with. Its scene is the app's model space, and the eyes move in it, so the app's own
/// placement, dragging and zoom apply without the engine knowing of them.
/// Made on a background task and then used only by the render actor.
final class EngineTrial: @unchecked Sendable {
    private struct Missing: Error {}
    private let renderer: VerifiedEngine.Renderer, kleinian: FormulaFile, fog: AtmosphereFile, glow: AtmosphereFile
    private let surface: SurfaceFile?, atmosphere: AtmosphereFile?
    /// Kept, so that the node is the same one from frame to frame.
    private let node: Node

    /// Reads the files and compiles them with the scene's own effects, with glow and without, which takes too long for the render thread.
    init(device: MTLDevice, effects: EngineEffects) throws {
        func file(_ name: String) throws -> URL {
            guard let url = Bundle.main.url(forResource: name, withExtension: "threshfx", subdirectory: "VerifiedEngine") else { throw Missing() }
            return url
        }
        kleinian = try FormulaFile(contentsOf: file("Kleinian")); fog = try AtmosphereFile(contentsOf: file("Fog")); glow = try AtmosphereFile(contentsOf: file("Glow"))
        surface = try effects.surface.map { try SurfaceFile(data: EngineEffects.file($0, kind: "surface")) }
        atmosphere = try effects.atmosphere.map { try AtmosphereFile(data: EngineEffects.file($0, kind: "atmosphere")) }
        node = Node(.formula(kleinian.formula()))
        renderer = try VerifiedEngine.Renderer(device: device)
        var scene = VerifiedEngine.Scene(nodes: [node], clearing: Clearing(radius: 1)); scene.palette = Palette(); scene.palette?.stops = [SIMD4(1, 1, 1, 0)]
        scene.surface = surface?.surface(); let own = atmosphere.map { [$0.atmosphere()] } ?? []
        for atmospheres in [[fog.atmosphere()], [fog.atmosphere(), glow.atmosphere()]] {
            scene.atmospheres = atmospheres + own; try renderer.render(scene, camera: Camera(eye: SIMD3(0, 0, 3)), width: 64, height: 64)
        }
    }

    /// The scene with the values of this frame, as the app's own shader gets them: sliders, music and lights are in them.
    /// None of them makes the engine compile again.
    private func scene(_ u: Uniforms, viewer: SIMD3<Float>) -> VerifiedEngine.Scene {
        func numbers(_ p: FormulaParams) -> [Int: Float] { Dictionary(uniqueKeysWithValues: (0..<16).map { ($0, FormulaCatalog.getParam(p, index: $0)) }) }
        var node = node; node.content = .formula(kleinian.formula(numbers(u.formulaParams), iterations: max(Int(u.fractalIterations), 2), container: simd_length(viewer) + u.maxViewDistance))
        // The room kept clear. Off is a strength of 0: leaving it out would compile another program.
        let clears = u.safetyBubbleEnabled != 0 && u.safetyBubbleRadius > 0
        var scene = VerifiedEngine.Scene(nodes: [node], clearing: Clearing(
            radius: max(u.safetyBubbleRadius, 1e-4), squareness: u.safetyBubbleShape, fade: u.safetyBubbleFadeEnabled != 0 ? u.safetyBubbleFadeWidth : 0,
            strength: clears ? u.safetyBubbleStrength : 0))
        let c = u.colorScheme, light = u.precomputedLighting
        func color(_ packed: UInt32) -> SIMD3<Float> { SIMD3(Float(packed & 1023), Float(packed >> 10 & 1023), Float(packed >> 20 & 1023)) / 1023 }
        var p = Palette()
        p.stops = withUnsafeBytes(of: c.gradientStops) { Array($0.bindMemory(to: SIMD4<Float>.self).prefix(Int(c.gradientStopCount))) }
        if p.stops.isEmpty { p.stops = [SIMD4(1, 1, 1, 0)] }
        p.mapping = Palette.Mapping(rawValue: Int(c.colorMappingMode)) ?? .blended
        p.repeats = c.gradientRepeat; p.smoothing = c.gradientSmoothing; p.loops = c.gradientLoopSmooth != 0
        p.mix = u.colorMix; p.passes = max(Int(u.colorIterations), 1)
        // The app has already moved the colours, so the engine is told a speed that brings it to the same place.
        scene.time = Double(max(u.time, 0.001))
        p.offset = c.gradientOffset; p.cycling = 0
        p.hueSpeed = Float(Double(c.hueCyclePhase) / (2 * .pi) / scene.time); p.hueAmount = c.hueRotationEnabled != 0 ? c.hueRotationIntensity : 0;
        p.sun = light.sunDir; p.sunStrength = light.sunDiffuseScale; if simd_length(p.sun) > 1e-4 { scene.light = simd_normalize(p.sun) }
        p.spot = light.spotLightPosition; p.spotStrength = light.lightIntensity; p.spotWarmth = light.spotWarmth; p.shininess = light.specPower
        p.spotSize = light.spotSize; p.sunLevel = light.sunStrength
        p.corners = c.aoStrength
        p.bloom = color(c.bloomColorRGB10); p.bloomStrength = c.bloomEnabled != 0 ? c.bloomStrength : 0
        p.saturation = c.saturation * (1 + 0.35 * u.precomputedAudio.bands.x); p.contrast = c.contrast; p.gamma = c.gamma; p.vibrance = c.vibrance
        p.shadows = c.shadows; p.highlights = c.highlights; p.curve = c.colorCurve; p.tonemap = c.tonemapStrength
        scene.palette = p
        let tint = u.precomputedFog.color
        scene.atmospheres = [fog.atmosphere([0: u.precomputedFog.fog.x, 1: tint.x, 2: tint.y, 3: tint.z])]
        if c.glowEnabled != 0, c.glowIntensity > 0 { let halo = color(c.glowColorRGB10); scene.atmospheres.append(glow.atmosphere([0: c.glowIntensity, 1: halo.x, 2: halo.y, 3: halo.z])) }
        if let atmosphere { scene.atmospheres.append(atmosphere.atmosphere(numbers(u.atmosphereEffect.parameters))) }
        if let surface { scene.surface = surface.surface(numbers(u.surfaceEffect.parameters), usesSceneColors: u.surfaceEffect.useSceneColors != 0) }
        return scene
    }

    /// Whether the frame uses nothing the engine lacks. The glass floor and hand attraction do not count: they are left out.
    static func canDraw(_ settings: RenderSettingsSnapshot, _ u: Uniforms) -> Bool {
        let c = u.colorScheme
        let shape = settings.fractalType == .kleinian && (settings.shaderBinding == nil || settings.surfaceEffect.needsCustomLibrary && settings.formulaDefinition == nil) && u.spaceWarpStack.count == 0
            && settings.scenePrimitives.isEmpty && u.boundingSphereRadius == 0 && u.boundToSpaceMode == 0
            && u.sphericalInversionMode == 0 && u.sphereProjectionBlend == 0 && u.safetyBubbleShape <= 1
        // Fog is an atmosphere like any other in the engine, so one that asks for the fog's color finds none.
        let asksForFog = settings.surfaceEffect.atmosphere?.metalSource.contains(".fog") == true
        let look = !asksForFog && (u.surfaceEffect.mode != 0 || u.precomputedLighting.surfaceLighting.x == 0) && !settings.foldSeams.enabled
            && c.cellShadingEnabled == 0 && c.pulseEnabled == 0 && c.edgeDetectionEnabled == 0 && c.beatFlashEnabled == 0
            && c.neonIntensity == 0
        return shape && look
    }

    /// Adds the whole scene, colour and depth, to a frame. When it throws, the app's renderer can still draw the
    /// frame: that clears what is there.
    /// Returns the pixels drawn for one eye.
    func encode(_ uniforms: UniformsArray, drawable: LayerRenderer.Drawable, to command: MTLCommandBuffer) throws -> SIMD2<Int> {
        let u = uniforms.uniforms.0, modelFromEyes = [u.inverseModelViewMatrix, uniforms.uniforms.1.inverseModelViewMatrix]
        let head = modelFromEyes[0] * drawable.views[0].transform.inverse, viewer = SIMD3(head[3].x, head[3].y, head[3].z)
        let maps = drawable.rasterizationRateMaps
        let views = drawable.views.indices.map { k -> EyeView in
            let place = drawable.views[k].textureMap
            let map = maps.indices.contains(place.textureIndex) ? maps[place.textureIndex] : maps.first
            let layer = map.map { min(place.sliceIndex, $0.layerCount - 1) } ?? 0
            let size = map?.physicalSize(layer: layer) ?? MTLSize(width: Int(place.viewport.width), height: Int(place.viewport.height), depth: 1)
            return EyeView(sceneFromEye: modelFromEyes[k], projection: drawable.computeProjection(viewIndex: k),
                           width: size.width, height: size.height, viewer: viewer, rates: map, layer: layer,
                           far: u.maxViewDistance)
        }
        try renderer.encode(scene(u, viewer: viewer), views: views, options: .init(castsShadows: u.shadowsEnabled != 0), to: command)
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
    /// The effects it was made for.
    var effects = ""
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
        guard isPlain, !passthroughBackgroundActive, !MarchHeatmapSwitch.isEnabled, !FoveationViewSwitch.isEnabled,
              EngineTrial.canDraw(settings, uniforms[0].uniforms.0) else {
            publishEngineTrial(.unavailable); return false
        }
        let effects = EngineEffects(settings.surfaceEffect)
        if engineTrial.effects != effects.key { engineTrial.effects = effects.key; engineTrial.engine = .none }
        switch engineTrial.engine {
        case .none:
            engineTrial.engine = .preparing; publishEngineTrial(.preparing)
            let device = device
            Task.detached(priority: .userInitiated) { [weak self] in
                let made = Result { try EngineTrial(device: device, effects: effects) }
                await self?.installEngineTrial(made, for: effects.key)
            }
            return false
        case .preparing: publishEngineTrial(.preparing); return false
        // An effect of the scene's that the engine cannot compile is one it does not support.
        case .failed: publishEngineTrial(effects.isEmpty ? .failed : .unavailable); return false
        case .ready(let trial):
            do {
                let drawn = try trial.encode(uniforms[0], drawable: drawable, to: commandBuffer)
                publishEngineTrial(.drawing(width: drawn.x, height: drawn.y))
            } catch { engineTrialFailed(error); return false }
            return true
        }
    }

    private func installEngineTrial(_ made: Result<EngineTrial, any Error>, for effects: String) {
        // Switched off, stopped, or given other effects in the meantime.
        guard !hasStopped, engineTrial.effects == effects, case .preparing = engineTrial.engine else { return }
        switch made {
        case .success(let trial): engineTrial.engine = .ready(trial)
        case .failure(let error): engineTrialFailed(error)
        }
    }

    private func engineTrialFailed(_ error: any Error) {
        print("⚠️ Verified Engine: \(error.localizedDescription)")
        engineTrial.engine = .failed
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
