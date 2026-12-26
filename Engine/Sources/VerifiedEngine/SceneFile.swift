import Foundation
import simd

/// A scene saved by the app, read for its shape: one fractal, where it sits, the room cleared around the
/// viewer, and the view it opens on. Its colours, lights and music are not read.
public struct SceneFile: Sendable {
    public enum Problem: Error, LocalizedError {
        case unreadable, noFormula(String)
        public var errorDescription: String? {
            switch self {
            case .unreadable: "This is not a Threshold scene."
            case .noFormula(let kind): "The engine has no formula for this scene's fractal (\(kind))."
            }
        }
    }
    public var name: String, scene: Scene, camera: Camera
    /// What shapes this scene and is not drawn. Empty means the shape is all there.
    public var missing: [String]
    /// Whether the app moves it along a rail as it plays. It opens here where it starts.
    public var moves: Bool

    /// The names the app gives its own fractals. Those a scene brings along go by their file's name.
    public static func formulas(_ files: [FormulaFile]) -> [String: FormulaFile] {
        let own = ["Kleinian": "kleinian", "Theli Pseudo Kleinian": "theliPseudoKleinian", "Mandelbulb": "mandelbulb", "Menger Sponge": "menger", "Quaternion Julia": "quaternionJulia", "Octahedron": "octahedron", "Menger Sphere": "mengerSphere"]
        return Dictionary(files.map { (own[$0.name] ?? $0.name, $0) }) { a, _ in a }
    }

    /// - Parameter formulas: by the name the app gives each fractal, such as `kleinian`.
    public init(data: Data, formulas: [String: FormulaFile]) throws {
        struct Bubble { var on = false, radius: Float = 1.8, shape: Float = 0, fades = true, fade: Float = 0.1, strength: Float = 0.5 }
        struct Body: Decodable {
            struct Warp: Decodable {
                var type: Int, isEnabled: Bool?, strength: Float, p1: Float, p2: Float, axis: [Float]?, controlAxis: [Float]?, control2: Float?, initialRadius: Float?
                var kaleidoscopeRotationDegrees: Float?, shellOffset: Float?
                var groupID: String?, groupEnabled: Bool?, groupIterations: Int?, groupMode: String?, mobius: Mobius?
            }
            struct Mobius: Decodable { var inverts: Bool?, limitsStretch: Bool?, scale: Float?, radius: Float?, centre: [Float]?, move: [Float]?, rotationAxis: [Float]?, rotationDegrees: Float? }
            struct Switch: Decodable { var enabled: Bool? }
            struct Reference: Decodable { var name: String? }
            struct State: Decodable { var geometry: Geometry? }
            struct Geometry: Decodable { var primitiveRepeats: [SceneCopies]?, scenePrimitives: [Anything]? }
            var name: String, fractalType: String, fractalIterations: Float, formulaParamValues: [Float]?, embeddedFormula: Reference?
            var position: [Float], scale: Float, detailScale: Float?
            var worldRotationX: Float?, worldRotationY: Float?, worldRotationZ: Float?, worldRotationW: Float?
            var safetyBubbleEnabled: Bool?, safetyBubbleRadius: Float?, safetyBubbleShape: Float?, safetyBubbleBlend: Float?, safetyBubbleFadeEnabled: Bool?, safetyBubbleFadeWidth: Float?
            var spaceWarpOps: [Warp]?, boundingShapeEnabled: Bool?, sphereProjectionEnabled: Bool?, sphericalInversionMode: String?, boundToSpaceEnabled: Bool?, linearRailEffect: Switch?, sceneState: State?
        }
        guard let body = try? JSONDecoder().decode(Body.self, from: try Self.unpacked(data)), body.position.count == 3 else { throw Problem.unreadable }
        let kind = body.fractalType == "custom" ? body.embeddedFormula?.name ?? "custom" : body.fractalType
        // The app draws from 3 in front of the origin, looking down -z, 60 degrees high.
        let position = SIMD3(body.position[0], body.position[1], body.position[2]), eye = SIMD3<Float>(0, 0, 3), size = body.scale * (body.detailScale ?? 1)
        let turn = simd_quatf(ix: body.worldRotationX ?? 0, iy: body.worldRotationY ?? 0, iz: body.worldRotationZ ?? 0, r: body.worldRotationW ?? 1)
        // How far the app looks, in the fractal's own units, and further for one drawn small.
        let isEndless = kind == "kleinian" || kind == "theliPseudoKleinian", floor: Float = isEndless ? 0.02 : 0.15, near: Float = isEndless ? 24 : 12
        var far = min(isEndless ? 420 : 80, near / max(min(size, body.scale), floor))
        if size < floor { far = max(far, min(880, (simd_length(eye - position) + near) / max(size, 1e-4))) }
        far = max(far, 4)
        let around = simd_length(eye - position) / size + far, given = body.formulaParamValues ?? []
        var content: Content, last: [Transform] = [], lost: [String] = []
        if let file = formulas[kind] {
            content = .formula(file.formula(Dictionary(uniqueKeysWithValues: given.prefix(16).enumerated().map { ($0.offset, $0.element) }), iterations: max(Int(body.fractalIterations), 2), container: around))
        } else if kind == "constructionPrimitive", given.count > 4 {
            (content, last, lost) = try Self.solid(given, copies: (body.sceneState?.geometry?.primitiveRepeats ?? []).first { $0.isEnabled ?? true })
            if body.sceneState?.geometry?.scenePrimitives?.isEmpty == false { lost.append("added objects") }
        } else { throw Problem.noFormula(kind) }
        var clearing: Clearing?
        if body.safetyBubbleEnabled == true {
            let radius = body.safetyBubbleRadius ?? 1.8, fades = body.safetyBubbleFadeEnabled ?? true
            clearing = Clearing(radius: radius, squareness: body.safetyBubbleShape ?? 0, fade: fades ? (body.safetyBubbleFadeWidth ?? 0.1) * min(radius / 0.5, 1) : 0, strength: body.safetyBubbleBlend ?? 0.5)
            if clearing!.radius <= 0 { clearing = nil }
        }
        name = body.name; moves = body.linearRailEffect?.enabled == true
        scene = Scene(nodes: [Node(content, placement: Placement(position: position, scale: size, rotation: simd_normalize(turn)), color: SIMD3(0.9, 0.7, 0.45), reach: around)], clearing: clearing)
        camera = Camera(eye: eye, target: eye - SIMD3(0, 0, 1), fieldOfView: .pi / 3, far: far * size)
        func read(_ o: Body.Warp) -> [Transform]? {
            func v(_ a: [Float]?, _ standard: SIMD3<Float>) -> SIMD3<Float> { a.map { $0.count == 3 ? SIMD3($0[0], $0[1], $0[2]) : standard } ?? standard }
            // For some kinds `axis` was saved long before it meant anything, and what counts is `controlAxis`.
            let axis = v(o.axis, SIMD3(0, 1, 0)), p = Int(o.p1.rounded()), q = Int(o.p2.rounded())
            func made(_ map: SpaceMap) -> [Transform] { [Transform(map, amount: o.strength)] }
            // Rings that begin at R are rings that begin at 1, seen through a scale by R.
            // The scale passes through the blend and the turn, so this holds at every amount.
            func begun(at radius: Float, _ rings: [Transform]) -> [Transform] {
                let start = max(radius, 0.05)
                return start == 1 ? rings : [Transform(.scale(1 / start))] + rings + [Transform(.scale(start))]
            }
            switch o.type {
            case 3: return made(.boxFold(limit: max(o.p1, 0.01) * v(o.controlAxis, SIMD3(1, 1, 1)), repeats: o.p2 > 0.5))
            case 4: let inner = max(o.p1, 0.01); return made(.sphereFold(inner: inner, outer: max(o.p2, inner + 0.01)))
            case 5: return made(.inversion(centre: v(o.controlAxis, .zero), radius: max(o.p1, 0.05)))
            case 6: return made(.kaleidoscope(segments: o.p1, rotation: (o.kaleidoscopeRotationDegrees ?? 0) * .pi / 180, axis: v(o.controlAxis, SIMD3(0, 1, 0))))
            case 9: return (o.shellOffset ?? 0) == 0 ? made(.shells(spacing: o.p1)) : nil
            case 10:
                return begun(at: v(o.controlAxis, SIMD3(1, 1, 0)).x, made(.scaleRepeat(ratio: o.p1, phase: o.control2 ?? 0)))
            case 11:
                // Curved honeycombs and round solids. Flat ones and other curved tilings are not here yet.
                guard p >= 2, q >= 2, Float(p) == o.p1, Float(q) == o.p2, 2 * (p + q) > p * q else { return nil }
                let r = Int(axis.x.rounded()), size = axis.y > 0 ? axis.y : 1
                guard axis.x >= 3, p >= 3, q >= 3 else { return made(.mirrors(p: p, q: q, turn: axis.z)) }
                let a = cos(Double.pi / Double(q)) / sin(Double.pi / Double(p)), c = cos(Double.pi / Double(r))
                if Float(r) == axis.x, c * c > 1 - a * a + 1e-6 { return made(.honeycomb(p: p, q: q, r: r, size: size, turn: axis.z)) }
                return c * c < 1 - a * a - 1e-6 ? made(.mirrors(p: p, q: q, turn: axis.z)) : nil
            case 12: return made(.planeFold(normal: axis, distance: o.p1))
            case 13: return made(.mengerFold)
            case 14:
                let size = max(o.p1, 0.05), share = v(o.controlAxis, SIMD3(1, 1, 1))
                func edge(_ s: Float) -> Float { s < 0.05 ? 0 : max(size * s, 0.05) }
                return made(.tiling(cell: SIMD3(edge(share.x), edge(share.y), edge(share.z)), mirrored: (o.control2 ?? 0) > 0.5))
            case 15: return made(.scale(o.strength))
            case 16: return made(.offsetFold(axis))
            case 17:
                let outer = max(v(o.controlAxis, SIMD3(1, 1, 1)).x, 0.05)
                return made(.mandelboxStep(limit: max(o.p1, 0.01), inner: min(max(o.p2, 0.01), 0.99 * outer), outer: outer, scale: o.strength))
            case 23: return begun(at: o.initialRadius ?? 1, made(.spiralRepeat(ratio: o.p1, phase: o.p2, axis: axis, turn: o.strength * .pi / 180)))
            case 30:
                // The general Möbius step: an inversion, if it has one, and a similarity. The app's own limits.
                guard let g = o.mobius, let s = g.scale, s != 0, s.isFinite else { return nil }
                let centre = g.inverts == true ? v(g.centre, .zero) : .zero, turn = simd_quatf(angle: (g.rotationDegrees ?? 0) * .pi / 180, axis: simd_normalize(v(g.rotationAxis, SIMD3(0, 1, 0))))
                let place = Transform(.similarity(scale: s, rotation: turn, move: v(g.move, .zero) - s * turn.act(centre)))
                guard g.inverts == true else { return [place] }
                return g.limitsStretch == true ? [Transform(.inversion(centre: centre, radius: g.radius ?? 1)), place] : nil
            default: return nil
            }
        }
        // Steps in a group run together, over and over.
        var all: [Transform] = [], left = 0; let steps = (body.spaceWarpOps ?? []).filter { ($0.isEnabled ?? true) && ($0.groupEnabled ?? true) }; var i = 0
        while i < steps.count {
            var j = i + 1; if let group = steps[i].groupID { while j < steps.count, steps[j].groupID == group { j += 1 } }
            let passes = steps[i].groupID == nil ? 1 : max(steps[i].groupIterations ?? 1, 1), read = steps[i..<j].map(read)
            if read.contains(where: { $0 == nil }) || (steps[i].groupID != nil && (steps[i].groupMode ?? "repeatOutput") != "repeatOutput") || passes * (j - i) > 96 { left += j - i }
            else { for _ in 0..<passes { all += read.flatMap { $0! } } }
            i = j
        }
        scene.nodes[0].transforms = all + last
        if all.isEmpty, case .scale(let s)? = last.first?.map {   // only a size: part of the placement, so it can be solved
            scene.nodes[0].transforms = []; scene.nodes[0].placement.scale /= s
        }
        missing = lost + [left > 0 ? "\(left) space transform\(left == 1 ? "" : "s")" : nil, body.boundingShapeEnabled == true ? "Bounding Shape" : nil, body.sphereProjectionEnabled == true ? "Sphere Projection" : nil,
                   (body.sphericalInversionMode ?? "off") != "off" ? "Spherical Inversion" : nil, body.boundToSpaceEnabled == true ? "Bound to Space" : nil,
                   (body.safetyBubbleEnabled == true && (body.safetyBubbleShape ?? 0) > 1) ? "Safety Bubble's shape" : nil].compactMap { $0 }
    }

    /// One of the app's plain solids, alone or repeated, at the engine's size: it fits a ball of radius 1, and
    /// a scale at the end of the transforms brings it to its own.
    private static func solid(_ values: [Float], copies: SceneCopies?) throws -> (Content, [Transform], [String]) {
        let group = MirrorGroup.cube, size = max(values[1], 0.001), kind = Int(values[0].rounded())
        func corner(_ count: Int) -> Int { (0..<3).first { group.count(corner: $0) == count }! }
        let shape: PolytopeRepeat.Shape, radius: Float, extent: ([Float]) -> Float   // extent: how far out it reaches
        switch kind {
        case 0, 4: (shape, radius, extent) = (.ball, size, { _ in size })
        case 1 where values[2] <= 0: (shape, radius, extent) = (.solid(corner: corner(6)), size * Float(3).squareRoot(), { size / $0.map(abs).max()! })
        case 3: (shape, radius, extent) = (.solid(corner: corner(8)), size, { size / $0.map(abs).reduce(0, +) })
        default: throw Problem.noFormula("plain solid \(kind)")
        }
        let own = [Transform(.scale(1 / radius))]; var lost = values[3] > 0.5 ? ["Hollow"] : []
        guard let c = copies else { return (.polytopeRepeat(PolytopeRepeat(shape: shape, levels: [])), own, lost) }
        let rules = c.rules ?? [], last = Int(c.levels.rounded(.up)), first = c.showFrom ?? 0
        func rule(_ k: Int) -> SceneCopies.Rule { k < rules.count ? rules[k] : .init() }
        func isDrawn(_ k: Int) -> Bool { k >= first && (rule(k).mode ?? "draw") == "draw" }
        var levels: [PolytopeRepeat.Level] = []
        if c.isKepler == true { lost.append("Kepler's solids") }
        if c.levels != Float(last) { lost.append("a part-grown level") }
        for k in stride(from: 1, through: last, by: 1) where rule(k).mode != "skip" {
            let r = rule(k), places = ["cube corners": 8, "cube faces": 6, "cube edges": 12, "octahedron corners": 6, "octahedron faces": 8, "octahedron edges": 12]
            guard let count = places["\(r.polytope ?? c.polytope) \(r.position ?? c.position)"] else { lost.append("copies on a \(r.polytope ?? c.polytope)"); break }
            for (name, value) in [("turned copies", r.turn ?? c.turn), ("tilted copies", r.tilt ?? c.tilt), ("blended copies", r.blend ?? c.blend)] where (value ?? 0) != 0 && !lost.contains(name) { lost.append(name) }
            if r.shape != nil { lost.append("a level's own shape") }
            if let how = r.combine, how != "add" { lost.append("a level that \(how)s") }
            // Two touching shapes, then the gap.
            let site = corner(count), ratio = r.size ?? c.size, away = extent(group.corners[site].map(Float.init)) * (1 + ratio) * (1 + (r.gap ?? c.gap ?? 0))
            levels.append(.init(group: group, corner: site, distance: away / radius, ratio: ratio, shape: isDrawn(k) ? shape : .none))
        }
        return (.polytopeRepeat(PolytopeRepeat(shape: isDrawn(0) ? shape : .none, levels: levels)), own, lost)
    }

    /// Scenes are gzipped, or plain JSON. Foundation unpacks what is between gzip's header and its 8-byte end.
    private static func unpacked(_ data: Data) throws -> Data {
        let bytes = [UInt8](data)
        guard bytes.count > 18, bytes[0] == 0x1f, bytes[1] == 0x8b else { return data }
        var at = 10; let flags = bytes[3]
        if flags & 4 != 0 { at += 2 + Int(bytes[at]) + Int(bytes[at + 1]) << 8 }
        for flag in [8, 16] as [UInt8] where flags & flag != 0 { while at < bytes.count, bytes[at] != 0 { at += 1 }; at += 1 }
        if flags & 2 != 0 { at += 2 }
        guard at < bytes.count - 8 else { throw Problem.unreadable }
        guard let plain = try? (Data(bytes[at..<(bytes.count - 8)]) as NSData).decompressed(using: .zlib) else { throw Problem.unreadable }
        return plain as Data
    }
}

private struct Anything: Decodable {}
/// The app's repeat of a plain solid.
private struct SceneCopies: Decodable {
    struct Rule: Decodable { var mode: String?, combine: String?, polytope: String?, sides: Int?, position: String?, size: Float?, gap: Float?, turn: Float?, tilt: Float?, blend: Float?, shape: Anything? }
    var isEnabled: Bool?, isKepler: Bool?, polytope: String, position: String, size: Float, gap: Float?, turn: Float?, tilt: Float?, blend: Float?, levels: Float, showFrom: Int?, rules: [Rule]?
}
