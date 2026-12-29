import Foundation
import Observation
import Synchronization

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
    var status = Status.unavailable
    /// Whether it draws the scene now.
    @MainActor var draws: Bool { (enabled || FormulaStepsMode.shared.isOn) && status.isDrawing }
    /// The last change of engine, for a banner over the viewport. A headset draws its own in the scene.
    var notice: Notice?
    struct Notice: Equatable { let text: String, id = UUID() }
}

#if os(visionOS)
@preconcurrency import CompositorServices
#endif
import CryptoKit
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
        var body: [String: Any] = ["kind": kind, "id": effect.id, "name": effect.name, "functionStem": effect.functionStem, "source": effect.metalSource,
                                   "dependencies": (effect.shaderContract?.dependencies ?? []).map(\.rawValue)]
        if let march = effect.shaderContract?.marchProfile { body["marchProfile"] = ["startDistance": march.startDistance, "hitThresholdScale": march.hitThresholdScale] }
        return try JSONSerialization.data(withJSONObject: ["threshfx": 2, "effect": body])
    }
}

/// The engine and the files it draws with. Its scene is the app's model space, and the eyes move in it, so the app's own
/// placement, dragging and zoom apply without the engine knowing of them.
/// Made on a background task and then used only by the render actor, but for its renderer, which may build on another thread.
final class EngineTrial: @unchecked Sendable {
    /// A fractal, surface or atmosphere that a scene brings, as the engine read it.
    enum File: Sendable { case formula(FormulaFile), surface(SurfaceFile), atmosphere(AtmosphereFile) }
    struct Wanted: Sendable { let effect: EmbeddedFormula, kind: String; var key: String { kind + ":" + effect.sourceHash } }
    private struct Missing: Error {}
    let renderer: VerifiedEngine.Renderer
    private let formulas: [FractalModelType: FormulaFile], fog: AtmosphereFile, glow: AtmosphereFile, cel: SurfaceFile
    /// The scene's plain solid, kept because only its size moves from frame to frame.
    private var solid: (values: [Float], copies: PrimitiveRepeat?, shape: Result<SolidShape, any Error>)?
    /// Files read so far, or why one could not be.
    private var files: [String: Result<File, any Error>] = [:]
    /// Kept, so that the node is the same one from frame to frame.
    private let node: Node
    /// The last scene that was ready, and the one the next pictures are made of.
    private var last: VerifiedEngine.Scene?, lastFractal: String?, chosen: VerifiedEngine.Renderer.Ready?
    /// Since Bake was pressed: the shape's values then, to compile in, and how far the drawing reaches. The reach has room for
    /// the viewer to move, who would otherwise change it with every step.
    private var baked: (values: [Float]?, far: Float)?, seenBake: UInt64?
    private(set) var shaderStatus = ShaderStatus()
    /// The fractals that were shown step by step, and where one that is looked at from outside stands.
    private var stepped: [FractalModelType: FormulaFile] = [:], outside: FormulaStepping.Outside?

    /// The app's own fractals, by the names of the engine's files.
    private static let names: [FractalModelType: String] = [.mandelbox: "Mandelbox", .mandelbulb: "Mandelbulb", .menger: "Menger Sponge", .quaternionJulia: "Quaternion Julia",
                                                            .octahedron: "Octahedron", .mengerSphere: "Menger Sphere", .theliPseudoKleinian: "Theli Pseudo Kleinian", .kleinian: "Kleinian"]

    init(device: MTLDevice) throws {
        func file(_ name: String) throws -> URL {
            guard let url = Bundle.main.url(forResource: name, withExtension: "threshfx", subdirectory: "VerifiedEngine") else { throw Missing() }
            return url
        }
        formulas = try Self.names.mapValues { try FormulaFile(contentsOf: file($0)) }
        fog = try AtmosphereFile(contentsOf: file("Fog")); glow = try AtmosphereFile(contentsOf: file("Glow")); cel = try SurfaceFile(contentsOf: file("Cel Shading"))
        node = Node(.solid(Solid(.cube))); renderer = try VerifiedEngine.Renderer(device: device) { try? Self.precompiled($0).flatMap { try device.makeLibrary(data: $0) } }
    }

    /// The compiled shader that came with the app for exactly this source: those of its own formulas and scenes do
    /// (Scripts/precompile_engine_shaders.sh). Others are compiled here.
    static func precompiled(_ source: String) -> DispatchData? {
        guard let place = shaders.places[SHA256.hash(data: Data(source.utf8)).map({ String(format: "%02x", $0) }).joined()] else { return nil }
        return shaders.pack[place].withUnsafeBytes { DispatchData(bytes: $0) }
    }
    /// The file they are in: a line for each with its hash and length, an empty line, then the shaders in the same order.
    private static let shaders: (pack: Data, places: [String: Range<Int>]) = {
        guard let url = Bundle.main.url(forResource: "Shaders", withExtension: "pack", subdirectory: "VerifiedEngine"), let pack = try? Data(contentsOf: url, options: .mappedIfSafe),
              let end = pack.firstRange(of: Data("\n\n".utf8)) else { return (Data(), [:]) }
        var places: [String: Range<Int>] = [:], next = end.upperBound
        for line in String(decoding: pack[..<end.lowerBound], as: UTF8.self).split(separator: "\n") {
            let words = line.split(separator: " "); guard words.count == 2, let length = Int(words[1]), length > 0, next + length <= pack.count else { return (Data(), [:]) }
            places[String(words[0])] = next..<next + length; next += length
        }
        return (pack, places)
    }()

    /// The files this scene brings that were not read yet.
    func unread(_ settings: RenderSettingsSnapshot) -> [Wanted] {
        var all: [Wanted] = []
        if settings.fractalType == .custom, let formula = settings.formulaDefinition { all.append(Wanted(effect: formula, kind: "fractal")) }
        let effects = EngineEffects(settings.surfaceEffect)
        if let surface = effects.surface { all.append(Wanted(effect: surface, kind: "surface")) }
        return (all + effects.atmospheres.map { Wanted(effect: $0, kind: "atmosphere") }).filter { files[$0.key] == nil }
    }
    func read(_ wanted: Wanted) -> Result<File, any Error> {
        Result {
            let data = try EngineEffects.file(wanted.effect, kind: wanted.kind)
            return switch wanted.kind {
            case "fractal": .formula(try FormulaFile(data: data, helpers: Array(formulas.values)))
            case "surface": .surface(try SurfaceFile(data: data))
            default: .atmosphere(try AtmosphereFile(data: data))
            }
        }
    }
    /// Whether it can read a scene's formula and effects, before anything is compiled. Without a formula the fractal is the app's own.
    static func canRead(_ formula: EmbeddedFormula?, _ surface: SurfaceEffectConfig) -> Bool {
        let effects = EngineEffects(surface)
        do {
            if let formula, !formula.isBundledConstructionPrimitive {
                guard formula.effectKind == .fractal else { return false }
                _ = try FormulaFile(data: EngineEffects.file(formula, kind: "fractal"), helpers: helpers)
            }
            if let surface = effects.surface { _ = try SurfaceFile(data: EngineEffects.file(surface, kind: "surface")) }
            for atmosphere in effects.atmospheres { _ = try AtmosphereFile(data: EngineEffects.file(atmosphere, kind: "atmosphere")) }
            return true
        } catch { return false }
    }
    /// The app's own fractals, which a formula may call.
    private static let helpers: [FormulaFile] = names.values.compactMap { name in
        Bundle.main.url(forResource: name, withExtension: "threshfx", subdirectory: "VerifiedEngine").flatMap { try? FormulaFile(contentsOf: $0) }
    }
    func keep(_ read: [String: Result<File, any Error>]) { files.merge(read) { $1 } }
    private func file(_ effect: EmbeddedFormula, _ kind: String) throws -> File {
        guard let read = files[Wanted(effect: effect, kind: kind).key] else { throw Missing() }
        return try read.get()
    }

    /// Finds the program for a scene. If it is not built, `build` gets the scene to prepare, and what was drawn before goes on
    /// with this frame's colours: with its old effects, or its old shape too. Nil when nothing of the kind is ready.
    /// Another `bakeRequest` than before compiles the shape's values in, until one of them changes.
    func choose(_ settings: RenderSettingsSnapshot, _ u: Uniforms?, viewer: SIMD3<Float>, head: HeadMirrors.Head = .unknown, bakeRequest: UInt64 = 0, build: (VerifiedEngine.Scene, VerifiedEngine.Renderer.Options) -> Void) throws -> Bool {
        if u != nil {   // presses from before this engine existed are not for it
            if let seenBake, seenBake != bakeRequest { baked = (nil, 1.25 * Self.reach(u, viewer)) }
            seenBake = bakeRequest
        }
        let scene = try scene(settings, u, viewer: viewer, head: head); var options = VerifiedEngine.Renderer.Options(castsShadows: u?.shadowsEnabled != 0)
        options.sharesPassing = EngineTrialSwitch.sharesGlow; options.hitSize = settings.hitDistance; options.countedSteps = Int(u?.maxRaySteps ?? 100)
        chosen = try renderer.ready(scene, options: options)
        if chosen != nil { if u != nil { last = scene; lastFractal = Self.fractal(settings); bake(scene, options, build: build) }; return true }
        build(scene, options)
        shaderStatus = ShaderStatus(level: .compiling, isBuilding: true)
        // Another fractal is another scene, and this one's shape has no place in it.
        guard let last, lastFractal == Self.fractal(settings) else { return false }
        var older = scene; older.surface = last.surface; older.atmospheres = last.atmospheres; chosen = try renderer.ready(older, options: options)
        if chosen == nil { older.nodes = last.nodes; chosen = try renderer.ready(older, options: options) }
        // Mirrors come and go with a program of their own.
        if chosen == nil { older = scene; older.mirrors = last.mirrors; chosen = try renderer.ready(older, options: options) }
        return chosen != nil
    }
    /// Takes the program with the values in it, once Bake was pressed and while they stay the same. Both draw the same picture.
    private func bake(_ scene: VerifiedEngine.Scene, _ options: VerifiedEngine.Renderer.Options, build: (VerifiedEngine.Scene, VerifiedEngine.Renderer.Options) -> Void) {
        shaderStatus = ShaderStatus(level: .ready)
        guard let held = baked else { return }
        let values = SceneCompiler.pack(scene); var options = options; options.isLocked = true
        guard held.values == nil || held.values == values else { baked = nil; return }
        baked?.values = values
        do {
            if let ready = try renderer.ready(scene, options: options) { chosen = ready; shaderStatus.level = .baked } else { build(scene, options); shaderStatus.isBuilding = true }
        } catch { baked = nil }
    }
    private static func reach(_ u: Uniforms?, _ viewer: SIMD3<Float>) -> Float { simd_length(viewer) + (u?.maxViewDistance ?? 100) }
    /// Goes on with the scene as it was, for the few frames in which a new effect's file is read.
    func stays() -> Bool { shaderStatus = ShaderStatus(level: .compiling, isBuilding: true); return chosen != nil }
    /// Which fractal a scene shows, the same whether whole or step by step.
    private static func fractal(_ settings: RenderSettingsSnapshot) -> String { "\(settings.fractalType.rawValue) " + (settings.fractalType == .custom ? settings.formulaDefinition?.sourceHash ?? "" : "") }
    private func stepped(_ type: FractalModelType) throws -> FormulaFile {
        if let file = stepped[type] { return file }
        let file = try FormulaFile(data: FormulaStepsShader.file(type)); stepped[type] = file; return file
    }

    /// The scene with the values of this frame, as the app's own shader gets them: sliders, music and lights are in them.
    /// What it compiles to does not depend on the uniforms, so without them it is good enough to get ready for.
    func scene(_ settings: RenderSettingsSnapshot, _ u: Uniforms?, viewer: SIMD3<Float>, head: HeadMirrors.Head) throws -> VerifiedEngine.Scene {
        let stepping = FormulaStepping.current
        func numbers(_ p: FormulaParams) -> [Int: Float] { Dictionary(uniqueKeysWithValues: (0..<16).map { ($0, FormulaCatalog.getParam(p, index: $0)) }) }
        var node = node; let near = Self.reach(u, viewer), far = baked.map { $0.far > near ? $0.far : near } ?? near, toBall = settings.sphereProjectionEnabled ? settings.sphereProjectionBlend : 0
        var chain = TransformStep.chain(Self.steps(settings)).transforms
        // A Mandelbox is drawn towards the ball in every pass. Other shapes are once, before their transforms.
        if settings.sphereProjectionEnabled, settings.fractalType != .mandelbox { chain.insert(Transform(.projection(radius: settings.sphereProjectionRadius), amount: toBall), at: 0) }
        let turn = settings.formulaParams.rotationFlags & UInt32(FormulaRotationFlagRot1NonIdentity) != 0 ? simd_quatf(settings.formulaParams.rotMatrix1) : nil
        if settings.fractalType == .constructionPrimitive {
            let solid = try solid(settings); node.content = solid.content; node.reach = far
            node.set(chain, then: (turn.map { [Transform(.similarity(scale: 1, rotation: $0, move: .zero))] } ?? []) + solid.transforms)
        } else {
            var formula = formulas[settings.fractalType], values = numbers(settings.formulaParams)
            if settings.fractalType == .custom, let own = settings.formulaDefinition, case .formula(let file) = try file(own, "fractal") { formula = file }
            guard var formula else { throw Missing() }
            // The app keeps a Mandelbox's numbers apart from other fractals'.
            if settings.fractalType == .mandelbox { values = [0: settings.minDistance, 1: settings.foldingLimit, 2: settings.sphereRadius, 3: settings.fractalScale, 4: toBall, 5: settings.sphereProjectionRadius] }
            var iterations = max(settings.fractalIterations, 2), container = far, step: Float = 1
            if let stepping, let steps = SteppedFormula(settings) {
                let position = stepping.position(of: steps)
                formula = try stepped(steps.type); iterations = steps.code(at: position, seed: stepping.seed)
                // Between two steps, and from another shape, the distance is only nearly one.
                if position != position.rounded(.down) || stepping.seed != .own { step = 0.6 }
                if stepping.isOutside {
                    if outside?.id != stepping.outsideID || outside?.type != steps.type || outside?.seed != stepping.seed { outside = .init(steps, stepping, u) }
                    // A piece of the formula alone, without the scene's transforms.
                    chain = []; if let outside { container = Float(outside.room); node.placement = outside.placement(u); node.reach = container }
                }
            }
            var shape = formula.formula(values, iterations: iterations, turn: turn, container: container, step: step)
            // A formula that says how its rays step gets the app's own steps, which its look was made with.
            if let u, var steps = shape.steps {
                steps.start *= min(max(u.marchEpsilonScale, 1e-12), 1); steps.floor *= u.marchEpsilonScale; steps.cone = u.coneMarchScale; steps.count = Int(u.maxRaySteps); shape.steps = steps
            }
            node.content = .formula(shape); node.transforms = chain
        }
        var scene = VerifiedEngine.Scene(nodes: [node], clearing: Clearing(radius: 1))
        let isOutside = stepping?.isOutside == true && SteppedFormula.types.contains(settings.fractalType)
        if !isOutside { scene.mirrors = settings.headMirrors.map { HeadMirrors.mirrors($0, head: head, time: u?.time ?? 0) } }
        if !isOutside, settings.estimatedBoundingSphereRadius > 0 { scene.bounds = Bounds(radius: settings.estimatedBoundingSphereRadius) }
        let c = u?.colorScheme ?? settings.colorSchemeParams, config = settings.surfaceEffect
        func color(_ packed: UInt32) -> SIMD3<Float> { SIMD3(Float(packed & 1023), Float(packed >> 10 & 1023), Float(packed >> 20 & 1023)) / 1023 }
        var p = Palette()
        p.stops = withUnsafeBytes(of: c.gradientStops) { Array($0.bindMemory(to: SIMD4<Float>.self).prefix(Int(c.gradientStopCount))) }
        if p.stops.isEmpty { p.stops = [SIMD4(1, 1, 1, 0)] }
        let tint = u?.precomputedFog.color ?? .zero
        scene.atmospheres = [fog.atmosphere([0: u?.precomputedFog.fog.x ?? 0, 1: tint.x, 2: tint.y, 3: tint.z])]
        if c.glowEnabled != 0, c.glowIntensity > 0 { let halo = color(c.glowColorRGB10); scene.atmospheres.append(glow.atmosphere([0: c.glowIntensity, 1: halo.x, 2: halo.y, 3: halo.z])) }
        for (k, layer) in EngineEffects.drawn(config).enumerated() {
            guard case .atmosphere(let file) = try file(layer.effect, "atmosphere") else { continue }
            // Music moves a value of the first one, which only the uniforms have.
            let live = k == 0 && layer.id == SurfaceEffectConfig.firstID ? u?.atmosphereEffect.parameters : nil
            scene.atmospheres.append(file.atmosphere(live.map(numbers) ?? Dictionary(uniqueKeysWithValues: (0..<16).map { ($0, layer.value(at: $0)) })))
        }
        if let effect = config.effect, case .surface(let file) = try file(effect, "surface") {
            scene.surface = file.surface(u.map { numbers($0.surfaceEffect.parameters) } ?? [:], usesSceneColors: u?.surfaceEffect.useSceneColors != 0)
        } else if c.cellShadingEnabled != 0 { scene.surface = cel.surface([0: c.cellShadingLevels]) }
        scene.palette = p
        guard let u else { return scene }
        scene.nearnessFade = settings.glowFadesWithFog ? u.precomputedFog.fog.x : 0

        // The room kept clear. Off is a strength of 0: leaving it out would compile another program.
        let clears = u.safetyBubbleEnabled != 0 && u.safetyBubbleRadius > 0
        scene.clearing = Clearing(radius: max(u.safetyBubbleRadius, 1e-4), squareness: u.safetyBubbleShape, fade: u.safetyBubbleFadeEnabled != 0 ? u.safetyBubbleFadeWidth : 0,
                                  strength: clears ? u.safetyBubbleStrength : 0)
        if scene.bounds != nil {
            // 0 is a clean cut, 1 fades out over a third of the shape, 2 darkens as far in as the scene says.
            let mode = u.boundingFogEnabled, depth = mode == 2 ? min(max(u.boundingShadowDepth, 0.02), 0.95) : mode == 1 ? 0.35 : 0
            scene.bounds = Bounds(centre: u.boundingShapeCenter, radius: u.boundingSphereRadius, shape: u.boundingShapeType, fade: depth * u.boundingSphereRadius, fadesOut: mode == 1)
        }
        scene.showsRoom = u.passthroughBackground != 0
        let light = u.precomputedLighting
        p.mapping = Palette.Mapping(rawValue: Int(c.colorMappingMode)) ?? .blended
        p.repeats = c.gradientRepeat; p.smoothing = c.gradientSmoothing; p.loops = c.gradientLoopSmooth != 0
        p.mix = u.colorMix; p.passes = max(Int(u.colorIterations), 1)
        // The app has already moved the colours, so the engine is told a speed that brings it to the same place.
        scene.time = Double(max(u.time, 0.001))
        p.offset = c.gradientOffset; p.cycling = 0
        p.hueSpeed = Float(Double(c.hueCyclePhase) / (2 * .pi) / scene.time); p.hueAmount = c.hueRotationEnabled != 0 ? c.hueRotationIntensity : 0
        p.sun = light.sunDir; p.sunStrength = light.sunDiffuseScale; if simd_length(p.sun) > 1e-4 { scene.light = simd_normalize(p.sun) }
        p.spot = light.spotLightPosition; p.spotStrength = light.lightIntensity; p.spotWarmth = light.spotWarmth; p.shininess = light.specPower
        p.spotSize = light.spotSize; p.sunLevel = light.sunStrength
        p.corners = c.aoStrength
        p.bloom = color(c.bloomColorRGB10); p.bloomStrength = c.bloomEnabled != 0 ? c.bloomStrength : 0; p.bloomPassing = c.glowEnabled != 0 ? c.glowIntensity : 0
        // The pulse is a saturation that swells, further on a beat.
        let swell = c.pulseEnabled != 0 ? c.pulseAmount * 0.5 * sin(c.pulseCyclePhase) * (1 + 0.35 * u.precomputedAudio.energy.y + 0.25 * u.precomputedAudio.bands.w) : 0
        p.saturation = c.saturation * (1 + swell) * (1 + 0.35 * u.precomputedAudio.bands.x)
        p.contrast = c.contrast; p.gamma = c.gamma; p.vibrance = c.vibrance
        p.shadows = c.shadows; p.highlights = c.highlights; p.curve = c.colorCurve; p.tonemap = c.tonemapStrength; p.vignette = c.vignetteStrength
        scene.palette = p
        return scene
    }

    private struct Lacking: LocalizedError { let what: [String]; var errorDescription: String? { "The engine has no \(what.joined(separator: ", "))." } }
    private func solid(_ settings: RenderSettingsSnapshot) throws -> SolidShape {
        let values = (0..<4).map { FormulaCatalog.getParam(settings.formulaParams, index: $0) }, copies = settings.primitiveRepeats.first
        if let solid, solid.values == values, solid.copies == copies { return try solid.shape.get() }
        let made = Result {
            let shape = try SolidShape(values: values, copies: copies.map { try SolidCopies(json: JSONEncoder().encode($0)) })
            if !shape.missing.isEmpty { throw Lacking(what: shape.missing) }
            return shape
        }
        solid = (values, copies, made); return try made.get()
    }

    /// The scene's transforms with this frame's music in them. All that are switched on, also those that do nothing at the
    /// moment: leaving one out would compile another program.
    private static func steps(_ settings: RenderSettingsSnapshot) -> [TransformStep] {
        settings.warpSteps.filter { $0.isEffectivelyEnabled && SpaceWarpKind(rawValue: $0.type) != nil }.map { op in
            var step = TransformStep(kind: Int(op.type), strength: op.strength, p1: op.p1, p2: op.p2, p3: op.p3, axis: op.axis)
            if op.isGeneralMobius, let g = op.general {
                var m = TransformStep.Mobius(); m.inverts = g.inverts; m.limitsStretch = g.limitsStretch; m.scale = g.packedScale; m.radius = g.packedRadius
                m.centre = g.packedCentre; m.move = g.move; m.axis = g.rotationAxis; m.degrees = g.rotationDegrees; step.mobius = m
            }
            step.group = op.groupID?.uuidString; step.passes = op.effectiveGroupIterations; step.addsStart = op.effectiveGroupMode == .mandelboxRecurrence
            return step
        }
    }

    /// Whether the engine probably draws this scene, known before the frame's uniforms are.
    static func mayDraw(_ settings: RenderSettingsSnapshot) -> Bool {
        let isOwn = settings.fractalType == .custom ? settings.formulaDefinition?.effectKind == .fractal
            : (names[settings.fractalType] != nil || settings.fractalType == .constructionPrimitive) && (settings.shaderBinding == nil || settings.surfaceEffect.needsCustomLibrary && settings.formulaDefinition == nil)
        return isOwn && settings.scenePrimitives.isEmpty && TransformStep.chain(steps(settings)).missing == 0
    }

    /// Whether the frame uses nothing the engine lacks. The glass floor and hand attraction do not count: they are left out.
    static func canDraw(_ settings: RenderSettingsSnapshot, _ u: Uniforms) -> Bool {
        let c = u.colorScheme
        // The one solid with hollow faces, 3, has no distance that a ray could trust.
        func isKnown(_ solid: Float) -> Bool { solid <= 1 || Int(min(max(solid + 0.5, 2), 6)) != 3 }
        let shape = (u.boundingSphereRadius == 0 || isKnown(u.boundingShapeType)) && u.boundToSpaceMode == 0
            && u.sphericalInversionMode == 0 && isKnown(u.safetyBubbleShape)
        let look = (u.surfaceEffect.mode != 0 || u.precomputedLighting.surfaceLighting.x == 0) && !settings.foldSeams.enabled
            && c.edgeDetectionEnabled == 0 && c.beatFlashEnabled == 0
            && c.neonIntensity == 0
        return shape && look && mayDraw(settings)
    }

    /// Makes the pictures of the chosen scene, for one eye or two.
    private func encode(_ views: [EyeView], to command: MTLCommandBuffer) throws {
        guard let chosen else { throw Missing() }
        renderer.encode(chosen, views: views, to: command)
    }

    private static func show(eye k: Int, _ view: EyeView, in pass: MTLRenderPassDescriptor, corner: SIMD2<Float> = .zero, storesRoots: Bool = false, with renderer: VerifiedEngine.Renderer, to command: MTLCommandBuffer) throws {
        guard let color = pass.colorAttachments[0].texture, let depth = pass.depthAttachment.texture else { throw Missing() }
        // The engine's vertex shader names a layer. Metal's validation, on when run from Xcode, stops the app if the pass has none.
        pass.renderTargetArrayLength = 1
        guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { throw Missing() }
        defer { encoder.endEncoding() }
        encoder.label = "Verified Engine"
        try renderer.show(eye: k, view: view, corner: corner, storesRoots: storesRoots, color: color.pixelFormat, depth: depth.pixelFormat, in: encoder)
    }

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

    /// Adds the whole scene, colour and depth, to a window's frame, in the pass the app's renderer would have used. So
    /// upscaling, antialiasing and filters go on from there as usual. When it throws, that renderer can still draw the frame.
    func encode(_ u: Uniforms, into pass: MTLRenderPassDescriptor, to command: MTLCommandBuffer) throws {
        guard let target = pass.colorAttachments[0].texture else { throw Missing() }
        let view = EyeView(sceneFromEye: u.inverseModelViewMatrix, projection: u.projectionMatrix, width: target.width, height: target.height, far: u.maxViewDistance)
        try encode([view], to: command)
        try Self.show(eye: 0, view, in: pass, with: renderer, to: command)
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
                let made = Result { try EngineTrial(device: device) }
                return { driver in switch made { case .success(let trial): driver.trial = trial; case .failure(let error): driver.fail(error) } }
            }
            publish(.preparing); return nil
        }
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
        guard let trial = driver.engine(for: settings, uniforms[0].uniforms.0, head: settings.headMirrors.map { mirrorsHead($0, scene: sceneGeneration, drawable) } ?? .unknown, isPlain: !FoveationViewSwitch.isEnabled, bakeRequest: appModel.shaderBakeRequests.load(ordering: .relaxed), device: device) else { return false }
        do {
            let drawn = try trial.encode(uniforms[0], drawable: drawable, upscale: upscale, colorOverride: colorOverride, to: commandBuffer)
            driver.drew(width: drawn.x, height: drawn.y)
            return true
        } catch { driver.fail(error); return false }
    }
}
#endif
