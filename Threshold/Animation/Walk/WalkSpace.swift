import Foundation
import Metal
import VerifiedEngine
import simd

/// The numbers of a formula that a walk may move, and how they are read from scenes and written to keyframes.
struct WalkSpace: Sendable {
    /// Which fractal it is. Only scenes with the same one have numbers that mean the same.
    struct Kind: Equatable, Sendable {
        let type: FractalModelType, source: String?
        init?(_ type: FractalModelType, _ formula: EmbeddedFormula?) {
            switch type {
            case .constructionPrimitive: return nil   // plain solids: no formula to walk in
            case .custom:
                guard let formula, formula.effectKind == .fractal, !formula.isUnresolved else { return nil }
                source = formula.sourceHash
            default: source = nil
            }
            self.type = type
        }
    }
    /// One that moves: its slot among the formula's 16, and the range its places from 0 to 1 cover.
    struct Number: Equatable, Sendable { var slot: Int, low: Float, high: Float, extent: Float }

    let kind: Kind, bindings: FormulaGeometryBindings?, controls: [FormulaParamDescriptor]
    private(set) var numbers: [Number] = []

    init?(_ type: FractalModelType, _ formula: EmbeddedFormula?) {
        guard let kind = Kind(type, formula) else { return nil }
        self.kind = kind
        controls = type == .custom ? formula?.params ?? [] : FormulaCatalog.shared.descriptor(for: type)?.params ?? []
        var bound = type == .custom ? formula?.shaderContract?.geometryBindings : type.descriptor.geometryBindings
        // A Mandelbox keeps its scale beside its formula's own numbers.
        if type == .mandelbox { bound?.fractalScale = 3 }
        bindings = bound
    }

    /// Settles what moves on a walk through `stops`. A range takes in every stop, also one beyond its control's.
    mutating func cover(_ stops: [[Float]]) {
        var ranges = controls.filter { c in
            c.isContinuous && c.min < c.max && (c.isHidden != true || stops.contains { $0[c.index] != stops[0][c.index] })
        }.map { ($0.index, $0.min, $0.max) }
        if kind.type == .mandelbox {
            let range = ControlCatalog.fractalScale.range; ranges.append((3, range.lowerBound, range.upperBound))
        }
        numbers = ranges.map { slot, min, max in
            let low = stops.reduce(min) { Swift.min($0, $1[slot]) }, high = stops.reduce(max) { Swift.max($0, $1[slot]) }
            return Number(slot: slot, low: low, high: high, extent: (high - low) / (max - min))
        }
    }

    /// Whether a walk can end exactly at `goal`: switches and picks do not move on the way, so they have to agree.
    func reaches(_ goal: [Float], from start: [Float]) -> Bool {
        controls.allSatisfy { $0.isContinuous || $0.settled(goal[$0.index]) == $0.settled(start[$0.index]) }
    }
    func isSame(_ a: [Float], _ b: [Float]) -> Bool {
        var space = self; space.cover([a, b])
        return zip(space.place(a), space.place(b)).allSatisfy { abs($0 - $1) < 1e-5 }
    }

    func place(_ values: [Float]) -> PathWalker.Place { numbers.map { PathWalker.clamp((values[$0.slot] - $0.low) / ($0.high - $0.low)) } }
    func values(_ place: PathWalker.Place, over base: [Float]) -> [Float] {
        var all = base
        for (number, at) in zip(numbers, place) { all[number.slot] = number.low + at * (number.high - number.low) }
        return all
    }

    // MARK: Scenes and keyframes

    /// The formula's 16 numbers in a saved scene.
    func values(of preset: FractalPreset) -> [Float] {
        if kind.type == .mandelbox { return [preset.minDistance, preset.foldingLimit, preset.sphereRadius, preset.fractalScale] + [Float](repeating: 0, count: 12) }
        let params = kind.type.savedFormulaParams(preset.formulaParamValues)
        return (0..<16).map { FormulaCatalog.getParam(params, index: $0) }
    }
    func values(of keyframe: AnimationKeyframe) -> [Float]? {
        guard var values = keyframe.formulaParamValues, values.count == 16 else { return nil }
        if kind.type == .mandelbox { values[3] = keyframe.fractalScale }
        return values
    }
    func write(_ values: [Float], to keyframe: inout AnimationKeyframe) {
        // Only what moves: a Mandelbox has no use for the other slots, and they stay as they were.
        for number in numbers { keyframe.formulaParamValues?[number.slot] = values[number.slot] }
        if let i = bindings?.minDistance { keyframe.minDistance = values[i] }
        if let i = bindings?.foldingLimit { keyframe.foldingLimit = values[i] }
        if let i = bindings?.sphereRadius { keyframe.sphereRadius = values[i] }
        if let i = bindings?.fractalScale { keyframe.fractalScale = values[i] }
    }
}

/// The tiny pictures a walk goes by: an animation's shape as the viewer would see it from where they stand, for any numbers.
final class WalkPictures: Sendable {
    enum Problem: Error { case noDevice, cannotDraw }
    private let space: WalkSpace, base: [Float], scene: VerifiedEngine.Scene
    private let glimpses: Glimpses
    private let view: Glimpses.View
    /// How far apart the pictures of two unrelated settings are.
    let unlike: Float

    /// Compiles the shape's program, which may take seconds, and finds out what there is to see from here.
    init(_ settings: RenderSettingsSnapshot, eye: SIMD3<Float>, space: WalkSpace, base: [Float]) async throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw Problem.noDevice }
        self.space = space; self.base = base
        var settings = settings; settings.surfaceEffect = .standard; settings.refinesSurface = false; settings.headMirrors = nil
        guard EngineTrial.mayDraw(settings) else { throw Problem.cannotDraw }

        let scale = max(settings.scale * settings.detailScale, 1e-4)
        let model = matrix4x4_translation(settings.position.x, settings.position.y, settings.position.z) * matrix4x4_from_quaternion(settings.worldRotation) * matrix4x4_scale(scale, scale, scale)
        let sceneFromEye = model.inverse * matrix4x4_translation(eye.x, eye.y, eye.z), at = sceneFromEye.columns.3
        let engine = try EngineTrial(device: device)
        engine.keep(Dictionary(engine.unread(settings).map { ($0.key, engine.read($0)) }) { first, _ in first })
        var scene = try engine.scene(settings, nil, viewer: SIMD3(at.x, at.y, at.z), head: .unknown)
        // The room kept clear has one size for the viewer, however large the scene is.
        let clears = settings.safetyBubbleEnabled && settings.safetyBubbleRadius > 0, radius = clears ? settings.safetyBubbleRadius : 0
        let fade = settings.safetyBubbleFadeEnabled ? settings.safetyBubbleFadeWidth * min(radius / 0.5, 1) : 0
        scene.clearing = Clearing(radius: max(radius / scale, 1e-4), squareness: settings.safetyBubbleShape, fade: fade / scale, strength: clears ? settings.safetyBubbleStrength : 0)
        if scene.bounds != nil { scene.bounds = Bounds(centre: settings.boundingShapeCenterModel(modelMatrix: model), radius: settings.estimatedBoundingSphereRadius, shape: settings.boundingShapeType) }
        let glimpses = try Glimpses(device: device, scene: scene), shape = scene
        self.scene = scene; self.glimpses = glimpses

        let goesOn = settings.fractalType == .kleinian || settings.fractalType == .theliPseudoKleinian
        let far = min(60, 2 * RenderSettings.maxViewDistance / max(scale, goesOn ? 0.02 : 0.15))
        var view = Glimpses.View(sceneFromEye: sceneFromEye, first: max(radius, 0.02) / scale, far: far * max(1 / scale, 1))

        // Places all over the ranges, to know how different unrelated settings look, and whether the shape is around the viewer or ahead.
        let here = space.place(base), some = [here] + (1...63).map { k in here.indices.map { Self.spread(k, $0) } }
        func look(_ places: [PathWalker.Place], side: Int = 8) async throws -> [PathWalker.Picture] {
            try await glimpses.pictures(places.map { Self.scene(shape, space.values($0, over: base)) }, from: view, side: side)
        }
        /// What counts as near: the cleared room where there is one, or else the nearest eighth of what is in view.
        func range() async throws {
            view.near = 0.02
            let seen = try await look([here], side: 32)[0].filter { $0 > 0 }.sorted(by: >)
            view.near = radius > 0.05 ? radius : seen.isEmpty ? 1.2 : 0.02 / seen[seen.count >> 3]
        }
        try await range()
        var pictures = try await look(some)
        let (ahead, all) = Self.ahead(pictures, side: 8), (mine, seen) = Self.ahead(try await look([here], side: 32), side: 32)
        if all == 0 || Float(ahead) > 0.85 * Float(all) || Float(mine) > 0.97 * Float(seen) {
            let wide = SIMD4<Float>(0, 0, 0.866, 0.577); view.ahead = wide
            let close = [here] + (1...3).map { k in here.indices.map { PathWalker.clamp(here[$0] + (Self.spread(k, $0) - 0.5) * 0.3) } }
            view.ahead = Self.window(try await look(close, side: 32), side: 32) ?? wide
            try await range()
            pictures = try await look(some)
        }
        var sum: Float = 0, pairs: Float = 0
        for i in stride(from: 0, to: pictures.count - 1, by: 2) where PathWalker.seen(pictures[i]).hit > 0.02 || PathWalker.seen(pictures[i + 1]).hit > 0.02 {
            sum += PathWalker.apart(pictures[i], pictures[i + 1]); pairs += 1
        }
        unlike = max(pairs > 0 ? sum / pairs : 0, 0.004)
        self.view = view
    }

    func look(_ places: [PathWalker.Place]) async throws -> [PathWalker.Picture] {
        try await glimpses.pictures(places.map { Self.scene(scene, space.values($0, over: base)) }, from: view)
    }

    /// The same scene with other numbers in its formula.
    private static func scene(_ scene: VerifiedEngine.Scene, _ values: [Float]) -> VerifiedEngine.Scene {
        var scene = scene
        if case .formula(var shape) = scene.nodes[0].content {
            // The number of passes comes first, then the formula's 16.
            shape.values.replaceSubrange(1...16, with: values); scene.nodes[0].content = .formula(shape)
        }
        return scene
    }
    /// How much of the pictures is hit straight ahead, and in all.
    private static func ahead(_ pictures: [PathWalker.Picture], side: Int) -> (Int, Int) {
        var ahead = 0, all = 0
        for picture in pictures { for (i, v) in picture.enumerated() where v > 0 {
            all += 1; if i % (3 * side) < side, i / (3 * side) < side { ahead += 1 }
        } }
        return (ahead, all)
    }
    /// Where a shape that stands ahead is, with some room around it, so that a small one fills the pictures.
    private static func window(_ pictures: [PathWalker.Picture], side: Int) -> SIMD4<Float>? {
        var low = SIMD2<Float>(9, 9), high = SIMD2<Float>(-9, -9)
        for picture in pictures { for (i, v) in picture.enumerated() where v > 0 {
            let p = SIMD2((Float(i % (3 * side)) + 0.5) / Float(3 * side) * 2 - 1, 1 - (Float(i / (3 * side)) + 0.5) / Float(2 * side) * 2)
            low = simd_min(low, p); high = simd_max(high, p)
        } }
        guard low.x <= high.x else { return nil }
        let half = max(0.5 * (high.x - low.x), 0.5 * (high.y - low.y), 0.02) * 1.35, middle = 0.5 * (low + high)
        return half < 0.7 ? SIMD4(middle.x * 0.866, middle.y * 0.577, half * 0.866, half * 0.577) : nil
    }
    /// The `k`th of places that fill the ranges evenly, for its number `i`.
    private static func spread(_ k: Int, _ i: Int) -> Float {
        let base = [2, 3, 5, 7, 11, 13, 17, 19, 23, 29, 31, 37, 41, 43, 47, 53][i]
        var at: Float = 0, share: Float = 1, left = k
        while left > 0 { share /= Float(base); at += share * Float(left % base); left /= base }
        return at
    }
}
