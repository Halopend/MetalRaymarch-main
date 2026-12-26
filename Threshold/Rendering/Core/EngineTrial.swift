import Foundation
import Observation
import Synchronization

/// Verified Engine, a trial on every platform: scenes the engine in `Engine/` can draw whole are drawn by it, in place of the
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
    /// The last change of engine, for a banner over the viewport. A headset draws its own in the scene.
    var notice: Notice?
    struct Notice: Equatable { let text: String, id = UUID() }
}

#if os(visionOS)
@preconcurrency import CompositorServices
#endif
import Metal
import VerifiedEngine
import simd

/// The effect files a scene brings: its surface effect, and its own atmospheres besides fog and glow.
struct EngineEffects: Sendable {
    var surface: EmbeddedFormula?, atmospheres: [EmbeddedFormula]
    /// Other files need another engine, which gets ready in the background like the first.
    var key: String { ([surface?.sourceHash ?? ""] + atmospheres.map(\.sourceHash)).joined(separator: "+") }
    var isEmpty: Bool { surface == nil && atmospheres.isEmpty }

    init(_ config: SurfaceEffectConfig) { surface = config.effect; atmospheres = Self.drawn(config).map(\.effect) }
    /// Those this device has.
    static func drawn(_ config: SurfaceEffectConfig) -> [AtmosphereLayer] { config.atmospheres.filter { !$0.effect.isReference } }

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
    private let surface: SurfaceFile?, atmospheres: [AtmosphereFile]
    /// The key of the effects it was made for.
    let effects: String
    /// Whether the scene still has those effects. If not, they keep the last values they had.
    var isCurrent = true
    private struct Values { var surface: [Int: Float] = [:], usesSceneColors = true, atmospheres: [[Int: Float]] = [] }
    private var values = Values()
    /// Kept, so that the node is the same one from frame to frame.
    private let node: Node

    /// Reads the files and compiles them with the scene's own effects, with glow and without, which takes too long for the render thread.
    init(device: MTLDevice, effects: EngineEffects) throws {
        func file(_ name: String) throws -> URL {
            guard let url = Bundle.main.url(forResource: name, withExtension: "threshfx", subdirectory: "VerifiedEngine") else { throw Missing() }
            return url
        }
        self.effects = effects.key
        kleinian = try FormulaFile(contentsOf: file("Kleinian")); fog = try AtmosphereFile(contentsOf: file("Fog")); glow = try AtmosphereFile(contentsOf: file("Glow"))
        surface = try effects.surface.map { try SurfaceFile(data: EngineEffects.file($0, kind: "surface")) }
        atmospheres = try effects.atmospheres.map { try AtmosphereFile(data: EngineEffects.file($0, kind: "atmosphere")) }
        node = Node(.formula(kleinian.formula()))
        renderer = try VerifiedEngine.Renderer(device: device)
        var scene = VerifiedEngine.Scene(nodes: [node], clearing: Clearing(radius: 1)); scene.palette = Palette(); scene.palette?.stops = [SIMD4(1, 1, 1, 0)]
        scene.surface = surface?.surface(); let own = atmospheres.map { $0.atmosphere() }
        for usual in [[fog.atmosphere()], [fog.atmosphere(), glow.atmosphere()]] {
            scene.atmospheres = usual + own; try renderer.render(scene, camera: Camera(eye: SIMD3(0, 0, 3)), width: 64, height: 64)
        }
    }

    /// The scene with the values of this frame, as the app's own shader gets them: sliders, music and lights are in them.
    /// None of them makes the engine compile again.
    private func scene(_ u: Uniforms, _ config: SurfaceEffectConfig, viewer: SIMD3<Float>) -> VerifiedEngine.Scene {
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
        p.shadows = c.shadows; p.highlights = c.highlights; p.curve = c.colorCurve; p.tonemap = c.tonemapStrength; p.vignette = c.vignetteStrength
        scene.palette = p
        let tint = u.precomputedFog.color
        scene.atmospheres = [fog.atmosphere([0: u.precomputedFog.fog.x, 1: tint.x, 2: tint.y, 3: tint.z])]
        if c.glowEnabled != 0, c.glowIntensity > 0 { let halo = color(c.glowColorRGB10); scene.atmospheres.append(glow.atmosphere([0: c.glowIntensity, 1: halo.x, 2: halo.y, 3: halo.z])) }
        if isCurrent {
            values.surface = numbers(u.surfaceEffect.parameters); values.usesSceneColors = u.surfaceEffect.useSceneColors != 0
            values.atmospheres = EngineEffects.drawn(config).enumerated().map { k, layer in
                // Music moves a value of the first one, which only the uniforms have.
                k == 0 && layer.id == SurfaceEffectConfig.firstID ? numbers(u.atmosphereEffect.parameters)
                    : Dictionary(uniqueKeysWithValues: (0..<16).map { ($0, layer.value(at: $0)) })
            }
        }
        for (k, file) in atmospheres.enumerated() { scene.atmospheres.append(file.atmosphere(values.atmospheres.indices.contains(k) ? values.atmospheres[k] : [:])) }
        if let surface { scene.surface = surface.surface(values.surface, usesSceneColors: values.usesSceneColors) }
        return scene
    }

    /// Whether the engine probably draws this scene, known before the frame's uniforms are.
    static func mayDraw(_ settings: RenderSettingsSnapshot) -> Bool {
        EngineTrialSwitch.isEnabled && settings.fractalType == .kleinian && settings.spaceWarpTypeMask == 0 && settings.scenePrimitives.isEmpty
    }

    /// Whether the frame uses nothing the engine lacks. The glass floor and hand attraction do not count: they are left out.
    static func canDraw(_ settings: RenderSettingsSnapshot, _ u: Uniforms) -> Bool {
        let c = u.colorScheme
        let shape = settings.fractalType == .kleinian && (settings.shaderBinding == nil || settings.surfaceEffect.needsCustomLibrary && settings.formulaDefinition == nil) && u.spaceWarpStack.count == 0
            && settings.scenePrimitives.isEmpty && u.boundingSphereRadius == 0 && u.boundToSpaceMode == 0
            && u.sphericalInversionMode == 0 && u.sphereProjectionBlend == 0 && u.safetyBubbleShape <= 1
        let look = (u.surfaceEffect.mode != 0 || u.precomputedLighting.surfaceLighting.x == 0) && !settings.foldSeams.enabled
            && c.cellShadingEnabled == 0 && c.pulseEnabled == 0 && c.edgeDetectionEnabled == 0 && c.beatFlashEnabled == 0
            && c.neonIntensity == 0
        return shape && look
    }

    /// Makes the pictures, for one eye or two.
    private func encode(_ u: Uniforms, _ config: SurfaceEffectConfig, viewer: SIMD3<Float>, views: [EyeView], to command: MTLCommandBuffer) throws {
        try renderer.encode(scene(u, config, viewer: viewer), views: views, options: .init(castsShadows: u.shadowsEnabled != 0), to: command)
    }

    private func show(eye k: Int, _ view: EyeView, in pass: MTLRenderPassDescriptor, corner: SIMD2<Float> = .zero, to command: MTLCommandBuffer) throws {
        guard let color = pass.colorAttachments[0].texture, let depth = pass.depthAttachment.texture else { throw Missing() }
        // The engine's vertex shader names a layer. Metal's validation, on when run from Xcode, stops the app if the pass has none.
        pass.renderTargetArrayLength = 1
        guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { throw Missing() }
        defer { encoder.endEncoding() }
        encoder.label = "Verified Engine"
        try renderer.show(eye: k, view: view, corner: corner, color: color.pixelFormat, depth: depth.pixelFormat, in: encoder)
    }

    /// Adds the whole scene, colour and depth, to a window's frame, in the pass the app's renderer would have used. So
    /// upscaling, antialiasing and filters go on from there as usual. When it throws, that renderer can still draw the frame.
    func encode(_ u: Uniforms, _ config: SurfaceEffectConfig, into pass: MTLRenderPassDescriptor, to command: MTLCommandBuffer) throws {
        guard let target = pass.colorAttachments[0].texture else { throw Missing() }
        let eye = u.inverseModelViewMatrix, viewer = SIMD3(eye[3].x, eye[3].y, eye[3].z)
        let view = EyeView(sceneFromEye: eye, projection: u.projectionMatrix, width: target.width, height: target.height, far: u.maxViewDistance)
        try encode(u, config, viewer: viewer, views: [view], to: command)
        try show(eye: 0, view, in: pass, to: command)
    }

    #if os(visionOS)
    /// Adds the whole scene, colour and depth, to a frame. When it throws, the app's renderer can still draw the
    /// frame: that clears what is there.
    /// Returns the pixels drawn for one eye.
    func encode(_ uniforms: UniformsArray, _ config: SurfaceEffectConfig, drawable: LayerRenderer.Drawable, to command: MTLCommandBuffer) throws -> SIMD2<Int> {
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
        try encode(u, config, viewer: viewer, views: views, to: command)
        for (k, view) in drawable.views.enumerated() {
            let place = view.textureMap, pass = MTLRenderPassDescriptor()
            let color = drawable.colorTextures[place.textureIndex], depth = drawable.depthTextures[place.textureIndex]
            // Eyes side by side in one texture: only the first clears it.
            let isShared = drawable.views[..<k].contains { $0.textureMap.textureIndex == place.textureIndex && $0.textureMap.sliceIndex == place.sliceIndex }
            pass.colorAttachments[0].texture = color; pass.colorAttachments[0].slice = place.sliceIndex
            pass.colorAttachments[0].loadAction = isShared ? .load : .clear; pass.colorAttachments[0].storeAction = .store
            pass.depthAttachment.texture = depth; pass.depthAttachment.slice = place.sliceIndex
            pass.depthAttachment.loadAction = isShared ? .load : .clear; pass.depthAttachment.clearDepth = 0; pass.depthAttachment.storeAction = .store
            let corner = maps.isEmpty ? SIMD2(Float(place.viewport.originX), Float(place.viewport.originY)) : .zero
            try show(eye: k, views[k], in: pass, corner: corner, to: command)
        }
        return SIMD2(views[0].width, views[0].height)
    }
    #endif
}

/// Decides, frame by frame, whether the engine draws, and gets it ready in the background. Used only by one renderer's thread.
final class EngineTrialDriver {
    /// Filled by a background task and read by the next frame.
    private final class Making: Sendable {
        let made = Mutex<Result<EngineTrial, any Error>?>(nil)
    }
    private var ready: EngineTrial?, making: Making?, hasFailed = false
    /// The effects the scene has now.
    private var effects = ""
    private var published: EngineTrialSwitch.Status?
    /// Told each time another engine takes over, or gets ready to.
    var announce: (String) -> Void = { text in Task { @MainActor in EngineTrialSwitch.shared.notice = .init(text: text) } }

    /// The engine, if it is switched on, ready, and can draw all of this frame. Until then nil leaves the frame to the app's
    /// own renderer. `isPlain` is false for a frame with something around the scene that the engine would lose.
    func engine(for settings: RenderSettingsSnapshot, _ u: Uniforms, isPlain: Bool = true, device: MTLDevice) -> EngineTrial? {
        guard EngineTrialSwitch.isEnabled else {
            if published != nil { published = nil; ready = nil; making = nil; hasFailed = false; announce(EngineTrialSwitch.standardName) }   // gives its memory back
            return nil
        }
        guard isPlain, !MarchHeatmapSwitch.isEnabled, EngineTrial.canDraw(settings, u) else { publish(.unavailable); return nil }
        return prepare(for: settings, device: device)
    }

    /// Gets the engine ready for the scene's effects. The engine that can draw it now, if there is one.
    func prepare(for settings: RenderSettingsSnapshot, device: MTLDevice) -> EngineTrial? {
        let wanted = EngineEffects(settings.surfaceEffect)
        if effects != wanted.key { effects = wanted.key; making = nil; hasFailed = false }
        if let made = making?.made.withLock({ $0 }) {
            making = nil
            switch made {
            case .success(let trial): ready = trial
            case .failure(let error): report(error)
            }
        }
        // An effect of the scene's that the engine cannot compile is one it does not support.
        if hasFailed { publish(wanted.isEmpty ? .failed : .unavailable); return nil }
        if let ready, ready.effects == effects { ready.isCurrent = true; return ready }
        if making == nil {
            let making = Making(); self.making = making
            Task.detached(priority: .userInitiated) {
                let made = Result { try EngineTrial(device: device, effects: wanted) }
                making.made.withLock { $0 = made }
            }
        }
        // The scene keeps the effects it had until its new ones are ready.
        if let ready { ready.isCurrent = false; return ready }
        publish(.preparing); return nil
    }

    func drew(width: Int, height: Int) { publish(.drawing(width: width, height: height)) }

    /// Drawing went wrong, so the app's own renderer draws until the effects change.
    func fail(_ error: any Error) { ready = nil; report(error) }

    private func report(_ error: any Error) {
        print("⚠️ Verified Engine: \(error.localizedDescription)")
        hasFailed = true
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
    /// The GPU's time for a frame, smoothed, whichever renderer drew it.
    var gpuMs = 0.0
    var banner = EngineBanner()
}

extension Renderer {
    /// Whether the engine is ready for a scene it probably draws. Starts getting it ready if not, so that the scene does
    /// not have to wait for the app's own shader first.
    func isEngineReady(for settings: RenderSettingsSnapshot) -> Bool {
        guard EngineTrial.mayDraw(settings) else { return false }
        let driver = engineTrial.driver; var said: String?
        driver.announce = { said = $0 }
        defer { if let said { engineTrial.banner.show(said) } }
        return driver.prepare(for: settings, device: device) != nil
    }

    /// Draws the frame with the trial's engine when it is switched on and can. False leaves the frame to the app's
    /// renderer. `isPlain` is a frame without filters.
    func encodeEngineTrial(isPlain: Bool, settings: RenderSettingsSnapshot, drawable: LayerRenderer.Drawable, commandBuffer: MTLCommandBuffer) -> Bool {
        let driver = engineTrial.driver; var said: String?
        driver.announce = { said = $0 }
        defer { if let said { engineTrial.banner.show(said) } }
        guard let trial = driver.engine(for: settings, uniforms[0].uniforms.0, isPlain: isPlain && !passthroughBackgroundActive && !FoveationViewSwitch.isEnabled, device: device) else { return false }
        do {
            let drawn = try trial.encode(uniforms[0], settings.surfaceEffect, drawable: drawable, to: commandBuffer)
            driver.drew(width: drawn.x, height: drawn.y)
            return true
        } catch { driver.fail(error); return false }
    }
}
#endif
