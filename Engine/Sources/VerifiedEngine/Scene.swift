import Foundation
import simd

/// Permanent address of a node. Reordering or deleting other nodes never changes it.
public struct NodeID: Hashable, Codable, Sendable {
    public let raw: UUID
    public init() { raw = UUID() }
}

/// Where a node sits: turned, scaled, then moved.
public struct Placement: Sendable {
    public var position: SIMD3<Float>
    public var scale: Float
    public var rotation: simd_quatf
    public init(position: SIMD3<Float> = .zero, scale: Float = 1, rotation: simd_quatf = simd_quatf(angle: 0, axis: SIMD3(0, 1, 0))) {
        self.position = position; self.scale = scale; self.rotation = rotation
    }
}

/// A ball with smaller balls on it, repeated with the symmetry of the n-cube. Solved, never marched.
/// Levels and dimension are structure. Everything else is a live value.
public struct CubeRepeat: Sendable {
    /// 3 to 5. Above 3 the picture is a flat slice.
    public var dimension: Int
    /// 0 is a single ball.
    public var levels: Int
    /// Size of a child, as a share of its parent.
    public var ratio: Float
    /// Distance of a child's centre from its parent's, in parent radii.
    public var site: Float
    /// Turns of the slice into the extra dimensions: axis, extra axis, angle.
    public var sliceTurns: [(Int, Int, Float)]
    /// Where the slice cuts the extra dimensions.
    public var sliceOffset: [Float]
    public init(dimension: Int = 3, levels: Int, ratio: Float = 0.42, site: Float = 1.3,
                sliceTurns: [(Int, Int, Float)] = [], sliceOffset: [Float] = []) {
        self.dimension = dimension; self.levels = levels; self.ratio = ratio; self.site = site
        self.sliceTurns = sliceTurns; self.sliceOffset = sliceOffset
    }
}

/// How far a distance can be trusted.
public enum Guarantee: Int, Sendable { case exact, safe, estimated }

/// A custom distance formula. Its author chooses the step, so it is estimated unless it names a proof.
public struct Formula: Sendable {
    /// Metal source of `static float <function>(float3 p, constant float* v)`; `v` holds `values`.
    public var function: String
    public var source: String
    public var values: [Float]
    /// A ball around the origin that holds the whole shape.
    public var container: Float
    public var guarantee: Guarantee
    public init(function: String, source: String, values: [Float], container: Float, guarantee: Guarantee = .estimated) {
        self.function = function; self.source = source; self.values = values; self.container = container; self.guarantee = guarantee
    }
}

public enum Content: Sendable {
    case cubeRepeat(CubeRepeat)
    case formula(Formula)
}

public struct Node: Sendable, Identifiable {
    public let id: NodeID
    public var placement: Placement
    public var content: Content
    /// Look only. Never part of the geometry program.
    public var color: SIMD3<Float>
    public init(_ content: Content, placement: Placement = Placement(), color: SIMD3<Float> = SIMD3(0.8, 0.8, 0.8)) {
        id = NodeID(); self.content = content; self.placement = placement; self.color = color
    }
}

public struct Camera: Sendable {
    public var eye: SIMD3<Float>, target: SIMD3<Float>
    /// Vertical field of view, in radians.
    public var fieldOfView: Float
    public init(eye: SIMD3<Float>, target: SIMD3<Float> = .zero, fieldOfView: Float = 0.9) {
        self.eye = eye; self.target = target; self.fieldOfView = fieldOfView
    }
}

/// The scene is the union of its nodes.
public struct Scene: Sendable {
    public var nodes: [Node]
    /// Direction towards the light. Geometry reads it for shadows.
    public var light: SIMD3<Float>
    public var sky: SIMD3<Float>
    public var ambient: Float
    public init(nodes: [Node], light: SIMD3<Float> = SIMD3(0.5, 0.8, 0.45), sky: SIMD3<Float> = SIMD3(0.55, 0.68, 0.85), ambient: Float = 0.25) {
        self.nodes = nodes; self.light = simd_normalize(light); self.sky = sky; self.ambient = ambient
    }
    /// The weakest guarantee of its parts.
    public var guarantee: Guarantee {
        let all = nodes.map { node -> Guarantee in if case .formula(let f) = node.content { f.guarantee } else { .exact } }
        return all.max { $0.rawValue < $1.rawValue } ?? .exact
    }
}

public extension Formula {
    /// The Mandelbox with its usual running-derivative estimate.
    static func mandelbox(scale: Float = 2, innerRadiusSquared: Float = 0.25, iterations: Int = 12) -> Formula {
        // A radius past the shape's furthest corner. For a scale above 1 the corner is at
        // 2 (s + 1) / (s - 1) on each axis.
        let bailout: Float = scale > 1 ? 1.16 * Float(3).squareRoot() * 2 * (scale + 1) / (scale - 1) : 12
        return Formula(function: "mandelbox", source: """
        static float mandelbox(float3 p, constant float* v) {
            // Past this size, more iterations add at most a tenth to the step. (far_stop)
            const float feedback = length(p) / max(abs(v[0]) - 1.0f, 1e-3f), enough = v[2] + 10.0f * (v[2] + feedback);
            float3 x = p; float w = 1.0f, e = length(p) - v[2];
            for (int i = 0; i < int(v[3]); ++i) {
                x = 2.0f * clamp(x, -1.0f, 1.0f) - x;
                float c = max(1.0f, 1.0f / max(dot(x, x), v[1]));
                x = v[0] * c * x + p; w = abs(v[0]) * c * w + 1.0f;
                float r = length(x); e = max(e, (r - v[2]) / w);
                if (r > enough) break;
            }
            return e;
        }
        """, values: [scale, innerRadiusSquared, bailout, Float(iterations)], container: bailout)
    }
}
