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

    /// - Parameter formulas: by the name the app gives each fractal, such as `kleinian`.
    public init(data: Data, formulas: [String: FormulaFile]) throws {
        struct Bubble { var on = false, radius: Float = 1.8, shape: Float = 0, fades = true, fade: Float = 0.1, strength: Float = 0.5 }
        struct Body: Decodable {
            struct Warp: Decodable { var enabled: Bool?, isEnabled: Bool? }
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
        name = body.name
        scene = Scene(nodes: [Node(.formula(formula), placement: Placement(position: position, scale: size, rotation: simd_normalize(turn)), color: SIMD3(0.9, 0.7, 0.45))], clearing: clearing)
        camera = Camera(eye: eye, target: eye - SIMD3(0, 0, 1), fieldOfView: .pi / 3, far: far * size)
        let warps = (body.spaceWarpOps ?? []).filter { $0.enabled ?? $0.isEnabled ?? true }.count
        missing = [warps > 0 ? "\(warps) space transforms" : nil, body.boundingShapeEnabled == true ? "Bounding Shape" : nil, body.sphereProjectionEnabled == true ? "Sphere Projection" : nil,
                   (body.sphericalInversionMode ?? "off") != "off" ? "Spherical Inversion" : nil, body.boundToSpaceEnabled == true ? "Bound to Space" : nil,
                   body.linearRailEffect?.enabled == true ? "Linear Rail" : nil, (body.safetyBubbleEnabled == true && (body.safetyBubbleShape ?? 0) > 1) ? "Safety Bubble's shape" : nil].compactMap { $0 }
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
