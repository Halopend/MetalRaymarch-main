import CryptoKit
import Foundation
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
    /// See EngineTrialSwitch.
    var sharesGlow = false, adaptiveSampling = false, wavefront = false
    /// With Upscaling on a headset: traces edges with rays of their own and interpolates between the others. `drawnShare` is the fraction
    /// of the display's rows and columns that the frame has.
    var tracesEdges = false, drawnShare: Float = 1
    /// Whether the chosen program does that. Until it is built, one that traces every pixel draws. So does one for a shape that follows the eye.
    var tracedEdges: Bool { tracesEdges && chosen?.isWavefront == true }
    /// Whether a second program is made with the number of passes in it. Not worth its compile for a single picture.
    var fixesPasses = true
    /// A scene's formula stopped partway, in place of the whole one. Set by whoever shows one, see FormulaStepping.
    struct Stepped {
        let formula: FormulaFile, iterations: Int, step: Float
        /// Puts the scene's own transformations before the formula, as far as they have come. They then take the place of the engine's.
        var wrap: ((Formula) -> Formula)?
    }
    var stepped: ((RenderSettingsSnapshot) throws -> Stepped?)?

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
        // Zoom to Surface puts the eye among the shape's values, and a Bake holds only while they stay the same: it is not taken.
        if case .formula(let shape) = scene.nodes.first?.content, shape.eyeValues != nil { baked = nil }
        options.sharesPassing = sharesGlow; options.adaptiveSampling = adaptiveSampling; options.sharesQueue = wavefront; options.startsCoarse = wavefront; options.hitSize = settings.hitDistance; options.countedSteps = Int(u?.maxRaySteps ?? 100)
        // Thin shapes are looked for with Upscaling only: Adaptive Sampling by itself keeps its picture and its speed.
        options.seeksThinShapes = tracesEdges
        if tracesEdges {
            options.adaptiveSampling = true; options.sharesQueue = true; options.overlaps = true; options.agreesWithin = 48
            // Hit Distance stays a distance in the display's pixels. In the larger ones of a small picture every surface would swell.
            options.hitSize *= drawnShare
        }
        // The number of passes is written into the program, which is faster. Music or an animation that moves it would compile at every change.
        // So would Zoom to Surface, which adds to it nearer the eye: the engine then never writes it in.
        options.fixesPasses = fixesPasses && settings.bakedIterations != nil && !(settings.shaderParameterDrivers.playing && settings.shaderParameterDrivers.keyframeChannels.contains(.iterations))
        chosen = try renderer.ready(scene, options: options)
        // Until that program is built, the one that reads the number draws: it comes with the app, so it is got ready first.
        if chosen == nil, options.fixesPasses {
            var live = options; live.fixesPasses = false
            if let ready = try renderer.ready(scene, options: live) { build(scene, options); chosen = ready } else { options = live }
        }
        if chosen != nil { if u != nil { last = scene; lastFractal = Self.fractal(settings); bake(scene, options, build: build) }; return true }
        build(scene, options)
        shaderStatus = ShaderStatus(level: .compiling, isBuilding: true)
        if tracesEdges {   // the one that draws every pixel comes with the app
            var whole = options; whole.adaptiveSampling = false; whole.sharesQueue = false; whole.startsCoarse = false; whole.overlaps = false; chosen = try renderer.ready(scene, options: whole)
            if chosen != nil { if u != nil { last = scene; lastFractal = Self.fractal(settings) }; return true }
        }
        // Until the program for Adaptive Sampling is built, the one that draws every pixel goes on.
        if options.adaptiveSampling {
            var whole = options; whole.adaptiveSampling = false; chosen = try renderer.ready(scene, options: whole)
            if chosen != nil { if u != nil { last = scene; lastFractal = Self.fractal(settings) }; return true }
        }
        if options.sharesQueue {   // nor for Wavefront Rendering
            var plainer = options; plainer.sharesQueue = false; plainer.startsCoarse = false; chosen = try renderer.ready(scene, options: plainer)
            if chosen != nil { if u != nil { last = scene; lastFractal = Self.fractal(settings) }; return true }
        }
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

    /// The scene with the values of this frame, as the app's own shader gets them: sliders, music and lights are in them.
    /// What it compiles to does not depend on the uniforms, so without them it is good enough to get ready for.
    func scene(_ settings: RenderSettingsSnapshot, _ u: Uniforms?, viewer: SIMD3<Float>, head: HeadMirrors.Head) throws -> VerifiedEngine.Scene {
        func numbers(_ p: FormulaParams) -> [Int: Float] { Dictionary(uniqueKeysWithValues: (0..<16).map { ($0, FormulaCatalog.getParam(p, index: $0)) }) }
        var node = node; let near = Self.reach(u, viewer), far = baked.map { $0.far > near ? $0.far : near } ?? near, toBall = settings.sphereProjectionEnabled ? settings.sphereProjectionBlend : 0
        let partway = try stepped?(settings); var chain = partway?.wrap == nil ? TransformStep.chain(Self.steps(settings)).transforms : []
        // A Mandelbox is drawn towards the ball in every pass. Other shapes are once, before their transforms.
        if settings.sphereProjectionEnabled, settings.fractalType != .mandelbox { chain.insert(Transform(.projection(radius: settings.sphereProjectionRadius), amount: toBall), at: 0) }
        let turn = settings.formulaParams.rotationFlags & UInt32(FormulaRotationFlagRot1NonIdentity) != 0 ? simd_quatf(settings.formulaParams.rotMatrix1) : nil
        if settings.fractalType == .constructionPrimitive, partway == nil {
            let solid = try solid(settings); node.content = solid.content; node.levelColors = solid.levelColors; node.reach = far
            node.set(chain, then: (turn.map { [Transform(.similarity(scale: 1, rotation: $0, move: .zero))] } ?? []) + solid.transforms)
        } else {
            var formula = formulas[settings.fractalType], values = numbers(settings.formulaParams)
            if settings.fractalType == .custom, let own = settings.formulaDefinition, case .formula(let file) = try file(own, "fractal") { formula = file }
            guard var formula = partway?.formula ?? formula else { throw Missing() }
            // The app keeps a Mandelbox's numbers apart from other fractals'.
            if settings.fractalType == .mandelbox { values = [0: settings.minDistance, 1: settings.foldingLimit, 2: settings.sphereRadius, 3: settings.fractalScale, 4: toBall, 5: settings.sphereProjectionRadius] }
            var iterations = max(settings.fractalIterations, 2), step: Float = 1
            if let partway { formula = partway.formula; iterations = partway.iterations; step = partway.step }
            // Zoom to Surface: more iterations nearer the eye. Only where the eye and the shape share a space, with no transform or mirror between them.
            let finer = partway == nil && chain.isEmpty && settings.headMirrors == nil ? settings.surfaceRefinement.map { FormulaFile.Finer(eye: viewer, reach: SurfaceRefinement.reach, rate: $0.rate, most: $0.most) } : nil
            var shape = formula.formula(values, iterations: iterations, finer: finer, turn: turn, container: far, step: step)
            // The Mandelbulb has its own way to stay sharp, by the size of a pixel. It needs the eye in the shape's space, as above.
            if settings.refinesSurface, settings.fractalType == .mandelbulb, partway == nil, chain.isEmpty, settings.headMirrors == nil {
                shape = .mandelbulb(values, iterations: iterations, turn: turn, container: far)
            }
            // A formula that says how its rays step gets the app's own steps, which its look was made with.
            if let u, var steps = shape.steps {
                steps.start *= min(max(u.marchEpsilonScale, 1e-12), 1); steps.floor *= u.marchEpsilonScale; steps.cone = u.coneMarchScale; steps.count = Int(u.maxRaySteps); shape.steps = steps
            }
            node.content = .formula(partway?.wrap?(shape) ?? shape); node.transforms = chain
        }
        var scene = VerifiedEngine.Scene(nodes: [node], clearing: Clearing(radius: 1))
        scene.mirrors = settings.headMirrors.map { HeadMirrors.mirrors($0, head: head, time: u?.time ?? 0) }
        if settings.estimatedBoundingSphereRadius > 0 { scene.bounds = Bounds(radius: settings.estimatedBoundingSphereRadius) }
        let c = u?.colorScheme ?? settings.colorSchemeParams, config = settings.surfaceEffect
        func color(_ packed: UInt32) -> SIMD3<Float> { SIMD3(Float(packed & 1023), Float(packed >> 10 & 1023), Float(packed >> 20 & 1023)) / 1023 }
        var p = Palette()
        p.stops = withUnsafeBytes(of: c.gradientStops) { Array($0.bindMemory(to: SIMD4<Float>.self).prefix(Int(c.gradientStopCount))) }
        if p.stops.isEmpty { p.stops = [SIMD4(1, 1, 1, 0)] }
        let tint = u?.precomputedFog.color ?? .zero
        scene.atmospheres = [fog.atmosphere([0: u?.precomputedFog.fog.x ?? 0, 1: tint.x, 2: tint.y, 3: tint.z, 4: settings.fogStart, 5: settings.fogEnd])]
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
        scene.nearnessFade = settings.glowFadesWithFog ? u.precomputedFog.fog.x * settings.fogRate / 2 : 0
        scene.nearnessClear = settings.fogStart * settings.fogRate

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
        let look = (u.surfaceEffect.mode != 0 || u.precomputedLighting.surfaceLighting.x == 0) && !settings.foldSeams.enabled
            && c.edgeDetectionEnabled == 0 && c.beatFlashEnabled == 0
            && c.neonIntensity == 0
        return look && hasShape(of: settings, u)
    }
    /// Whether it can draw the frame's whole shape, if not everything about its look.
    static func hasShape(of settings: RenderSettingsSnapshot, _ u: Uniforms) -> Bool {
        // The one solid with hollow faces, 3, has no distance that a ray could trust.
        func isKnown(_ solid: Float) -> Bool { solid <= 1 || Int(min(max(solid + 0.5, 2), 6)) != 3 }
        return (u.boundingSphereRadius == 0 || isKnown(u.boundingShapeType)) && u.boundToSpaceMode == 0
            && u.sphericalInversionMode == 0 && isKnown(u.safetyBubbleShape) && mayDraw(settings)
    }

    /// Makes the pictures of the chosen scene, for one eye or two.
    func encode(_ views: [EyeView], to command: MTLCommandBuffer) throws {
        guard let chosen else { throw Missing() }
        renderer.encode(chosen, views: views, to: command)
    }

    static func show(eye k: Int, _ view: EyeView, in pass: MTLRenderPassDescriptor, corner: SIMD2<Float> = .zero, storesRoots: Bool = false, with renderer: VerifiedEngine.Renderer, to command: MTLCommandBuffer) throws {
        guard let color = pass.colorAttachments[0].texture, let depth = pass.depthAttachment.texture else { throw Missing() }
        // The engine's vertex shader names a layer. Metal's validation, on when run from Xcode, stops the app if the pass has none.
        pass.renderTargetArrayLength = 1
        guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { throw Missing() }
        defer { encoder.endEncoding() }
        encoder.label = "Verified Engine"
        try renderer.show(eye: k, view: view, corner: corner, storesRoots: storesRoots, color: color.pixelFormat, depth: depth.pixelFormat, in: encoder)
    }

    /// Adds the whole scene, colour and depth, to a window's frame, in the pass the app's renderer would have used. So
    /// upscaling, antialiasing and filters go on from there as usual. When it throws, that renderer can still draw the frame.
    func encode(_ u: Uniforms, into pass: MTLRenderPassDescriptor, to command: MTLCommandBuffer) throws {
        guard let target = pass.colorAttachments[0].texture else { throw Missing() }
        let view = EyeView(sceneFromEye: u.inverseModelViewMatrix, projection: u.projectionMatrix, width: target.width, height: target.height, far: u.maxViewDistance)
        try encode([view], to: command)
        try Self.show(eye: 0, view, in: pass, with: renderer, to: command)
    }
}
