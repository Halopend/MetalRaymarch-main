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
                var type: Int, isEnabled: Bool?, strength: Float, p1: Float, p2: Float, axis: [Float]?, controlAxis: [Float]?, control2: Float?
                var kaleidoscopeRotationDegrees: Float?, shellOffset: Float?, groupID: String?
            }
            struct Switch: Decodable { var enabled: Bool? }
            struct Reference: Decodable { var name: String? }
            var name: String, fractalType: String, fractalIterations: Float, formulaParamValues: [Float]?, embeddedFormula: Reference?
            var position: [Float], scale: Float, detailScale: Float?
            var worldRotationX: Float?, worldRotationY: Float?, worldRotationZ: Float?, worldRotationW: Float?
            var safetyBubbleEnabled: Bool?, safetyBubbleRadius: Float?, safetyBubbleShape: Float?, safetyBubbleBlend: Float?, safetyBubbleFadeEnabled: Bool?, safetyBubbleFadeWidth: Float?
            var spaceWarpOps: [Warp]?, boundingShapeEnabled: Bool?, sphereProjectionEnabled: Bool?, sphericalInversionMode: String?, boundToSpaceEnabled: Bool?, linearRailEffect: Switch?
        }
        guard let body = try? JSONDecoder().decode(Body.self, from: try Self.unpacked(data)), body.position.count == 3 else { throw Problem.unreadable }
        let kind = body.fractalType == "custom" ? body.embeddedFormula?.name ?? "custom" : body.fractalType
        guard let file = formulas[kind] else { throw Problem.noFormula(kind) }
        // The app draws from 3 in front of the origin, looking down -z, 60 degrees high.
        let position = SIMD3(body.position[0], body.position[1], body.position[2]), eye = SIMD3<Float>(0, 0, 3), size = body.scale * (body.detailScale ?? 1)
        let turn = simd_quatf(ix: body.worldRotationX ?? 0, iy: body.worldRotationY ?? 0, iz: body.worldRotationZ ?? 0, r: body.worldRotationW ?? 1)
        // How far the app looks, in the fractal's own units, and further for one drawn small.
        let far = max(4, min(420, 24 / max(min(size, body.scale), 0.02)))
        let values = Dictionary(uniqueKeysWithValues: (body.formulaParamValues ?? []).prefix(16).enumerated().map { ($0.offset, $0.element) })
        let formula = file.formula(values, iterations: max(Int(body.fractalIterations), 2), container: simd_length(eye - position) / size + far)
        var clearing: Clearing?
        if body.safetyBubbleEnabled == true {
            let radius = body.safetyBubbleRadius ?? 1.8, fades = body.safetyBubbleFadeEnabled ?? true
            clearing = Clearing(radius: radius, squareness: body.safetyBubbleShape ?? 0, fade: fades ? (body.safetyBubbleFadeWidth ?? 0.1) * min(radius / 0.5, 1) : 0, strength: body.safetyBubbleBlend ?? 0.5)
            if clearing!.radius <= 0 { clearing = nil }
        }
        name = body.name; moves = body.linearRailEffect?.enabled == true
        scene = Scene(nodes: [Node(.formula(formula), placement: Placement(position: position, scale: size, rotation: simd_normalize(turn)), color: SIMD3(0.9, 0.7, 0.45))], clearing: clearing)
        camera = Camera(eye: eye, target: eye - SIMD3(0, 0, 1), fieldOfView: .pi / 3, far: far * size)
        let list: [Transform?] = (body.spaceWarpOps ?? []).filter { $0.isEnabled ?? true }.map { o in
            guard o.groupID == nil else { return nil }
            func v(_ a: [Float]?, _ standard: SIMD3<Float>) -> SIMD3<Float> { a.map { $0.count == 3 ? SIMD3($0[0], $0[1], $0[2]) : standard } ?? standard }
            // For some kinds `axis` was saved long before it meant anything, and what counts is `controlAxis`.
            let axis = v(o.axis, SIMD3(0, 1, 0)), p = Int(o.p1.rounded()), q = Int(o.p2.rounded())
            func made(_ map: SpaceMap) -> Transform { Transform(map, amount: o.strength) }
            switch o.type {
            case 3: return made(.boxFold(limit: max(o.p1, 0.01) * v(o.controlAxis, SIMD3(1, 1, 1)), repeats: o.p2 > 0.5))
            case 4: let inner = max(o.p1, 0.01); return made(.sphereFold(inner: inner, outer: max(o.p2, inner + 0.01)))
            case 5: return made(.inversion(centre: v(o.controlAxis, .zero), radius: max(o.p1, 0.05)))
            case 6: return made(.kaleidoscope(segments: o.p1, rotation: (o.kaleidoscopeRotationDegrees ?? 0) * .pi / 180, axis: v(o.controlAxis, SIMD3(0, 1, 0))))
            case 9: return (o.shellOffset ?? 0) == 0 ? made(.shells(spacing: o.p1)) : nil
            case 10: return made(.scaleRepeat(ratio: o.p1, phase: o.control2 ?? 0))
            case 11:
                // Curved honeycombs and round solids. Flat ones and other curved tilings are not here yet.
                guard p >= 2, q >= 2, Float(p) == o.p1, Float(q) == o.p2, 2 * (p + q) > p * q else { return nil }
                let r = Int(axis.x.rounded()), size = axis.y > 0 ? axis.y : 1
                guard axis.x >= 3, p >= 3, q >= 3 else { return made(.mirrors(p: p, q: q, turn: axis.z)) }
                let a = cos(Double.pi / Double(q)) / sin(Double.pi / Double(p)), c = cos(Double.pi / Double(r))
                if Float(r) == axis.x, c * c > 1 - a * a + 1e-6 { return made(.honeycomb(p: p, q: q, r: r, size: size, turn: axis.z)) }
                return c * c < 1 - a * a - 1e-6 ? made(.mirrors(p: p, q: q, turn: axis.z)) : nil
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
            case 23: return made(.spiralRepeat(ratio: o.p1, phase: o.p2, axis: axis, turn: o.strength * .pi / 180))
            default: return nil
            }
        }
        let left = list.count { $0 == nil }
        scene.nodes[0].transforms = list.compactMap { $0 }
        missing = [left > 0 ? "\(left) space transform\(left == 1 ? "" : "s")" : nil, body.boundingShapeEnabled == true ? "Bounding Shape" : nil, body.sphereProjectionEnabled == true ? "Sphere Projection" : nil,
                   (body.sphericalInversionMode ?? "off") != "off" ? "Spherical Inversion" : nil, body.boundToSpaceEnabled == true ? "Bound to Space" : nil,
                   (body.safetyBubbleEnabled == true && (body.safetyBubbleShape ?? 0) > 1) ? "Safety Bubble's shape" : nil].compactMap { $0 }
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
