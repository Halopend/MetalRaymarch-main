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

/// The shape a repeat is made of. Each fits a ball of radius 1 and has the symmetry of the n-cube, so
/// its copies need no turning (faces_symmetric).
public enum RepeatShape: Int, CaseIterable, Sendable {
    case ball
    /// Cube, tesseract, 5-cube.
    case cube
    /// Octahedron, 16-cell, and its relative in 5D.
    case octahedron
    /// Rhombic dodecahedron, 24-cell, and their relative in 5D.
    case rhombic
}

/// A shape with smaller copies on it, repeated with the symmetry of the n-cube. Solved, never marched.
/// Shape, levels and dimension are structure. Everything else is a live value.
public struct CubeRepeat: Sendable {
    public var shape: RepeatShape
    /// 3 to 5. Above 3 the picture is a flat slice.
    public var dimension: Int
    /// 0 is the shape alone.
    public var levels: Int
    /// Size of a child, as a share of its parent.
    public var ratio: Float
    /// Distance of a child's centre from its parent's, in parent radii.
    public var site: Float
    /// Turns of the slice into the extra dimensions: axis, extra axis, angle.
    public var sliceTurns: [(Int, Int, Float)]
    /// Where the slice cuts the extra dimensions.
    public var sliceOffset: [Float]
    public init(shape: RepeatShape = .ball, dimension: Int = 3, levels: Int, ratio: Float = 0.42, site: Float = 1.3,
                sliceTurns: [(Int, Int, Float)] = [], sliceOffset: [Float] = []) {
        self.shape = shape; self.dimension = dimension; self.levels = levels; self.ratio = ratio; self.site = site
        self.sliceTurns = sliceTurns; self.sliceOffset = sliceOffset
    }
}

/// A convex solid with flat faces, all at distance 1 from its centre, in 3 or more dimensions.
/// The slice is taken on the CPU, so the GPU sees flat faces in 3D whatever the dimension (plane_pullback).
/// The number of faces is structure.
public struct Solid: Sendable {
    /// Unit normals, all of one length: the dimension.
    public var normals: [[Double]]
    public var sliceTurns: [(Int, Int, Float)]
    public var sliceOffset: [Float]
    public var dimension: Int { normals.first?.count ?? 3 }
    /// How far its furthest corner is from its centre.
    public var reach: Double
    /// For a regular solid.
    public init(_ regular: RegularSolid, sliceTurns: [(Int, Int, Float)] = [], sliceOffset: [Float] = []) {
        self.init(normals: regular.normals, reach: regular.reach, sliceTurns: sliceTurns, sliceOffset: sliceOffset)
    }
    public init(normals: [[Double]], reach: Double, sliceTurns: [(Int, Int, Float)] = [], sliceOffset: [Float] = []) {
        self.reach = reach
        self.normals = normals.map { n in let l = n.reduce(0) { $0 + $1 * $1 }.squareRoot(); return n.map { $0 / l } }
        self.sliceTurns = sliceTurns; self.sliceOffset = sliceOffset
    }
}

/// The regular solids, by the directions their faces look in.
public enum RegularSolid: String, CaseIterable, Sendable {
    case tetrahedron, cube, octahedron, dodecahedron, icosahedron
    case cell5, cell8, cell16, cell24, cell120
    public var dimension: Int { switch self { case .tetrahedron, .cube, .octahedron, .dodecahedron, .icosahedron: 3; default: 4 } }

    /// Corner distance over face distance.
    public var reach: Double {
        switch self {
        case .tetrahedron: 3
        case .cube, .octahedron: 3.0.squareRoot()
        case .dodecahedron, .icosahedron: (15 - 6 * 5.0.squareRoot()).squareRoot()
        case .cell5: 4
        case .cell8, .cell16: 2
        case .cell24: 2.0.squareRoot()
        case .cell120: (28 - 12 * 5.0.squareRoot()).squareRoot()
        }
    }

    public var normals: [[Double]] {
        let phi = (1 + 5.0.squareRoot()) / 2
        // Every choice of signs for the entries that are not zero.
        func signs(_ v: [Double]) -> [[Double]] {
            var all: [[Double]] = [[]]
            for x in v { all = x == 0 ? all.map { $0 + [x] } : all.map { $0 + [x] } + all.map { $0 + [-x] } }
            return all
        }
        func axes(_ n: Int) -> [[Double]] {
            var all: [[Double]] = []
            for i in 0..<n { for side in [1.0, -1.0] { var v = [Double](repeating: 0, count: n); v[i] = side; all.append(v) } }
            return all
        }
        func turned(_ v: [Double]) -> [[Double]] { signs(v) + signs([v[1], v[2], v[0]]) + signs([v[2], v[0], v[1]]) }
        func even(_ v: [Double]) -> [[Double]] {
            var all: [[Double]] = []
            for a in 0..<4 { for b in 0..<4 where b != a { for c in 0..<4 where c != a && c != b {
                let p = [a, b, c, 6 - a - b - c]; var odd = 0
                for i in 0..<4 { for j in (i + 1)..<4 where p[i] > p[j] { odd += 1 } }
                if odd % 2 == 0 { all += signs(p.map { v[$0] }) }
            } } }
            return all
        }
        switch self {
        case .tetrahedron: return [[1, 1, 1], [1, -1, -1], [-1, 1, -1], [-1, -1, 1]]
        case .cube: return axes(3)
        case .octahedron: return signs([1, 1, 1])
        case .dodecahedron: return turned([0, 1, phi])
        case .icosahedron: return signs([1, 1, 1]) + turned([0, 1 / phi, phi])
        case .cell5: let r = 5.0.squareRoot(); return [[1, 1, 1, -1 / r], [1, -1, -1, -1 / r], [-1, 1, -1, -1 / r], [-1, -1, 1, -1 / r], [0, 0, 0, 4 / r]]
        case .cell8: return axes(4)
        case .cell16: return signs([1, 1, 1, 1])
        case .cell24:
            var all: [[Double]] = []
            for i in 0..<4 { for j in (i + 1)..<4 { var v = [0.0, 0, 0, 0]; v[i] = 1; v[j] = 1; all += signs(v) } }
            return all
        case .cell120: return axes(4) + signs([0.5, 0.5, 0.5, 0.5]) + even([phi / 2, 0.5, 0.5 / phi, 0])
        }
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
    /// Whether the container cuts the shape, for one that goes on past it. (Clear.inter)
    public var isCut: Bool
    /// How much of each distance to move.
    public var step: Float
    /// Whether its distance holds for a ray's neighbours too. If not, shared rays stop at its container.
    public var sharesRays: Bool
    /// Source shared by every formula that names the same.
    public var prelude: String
    /// `static float3 <orbit>(float3 p, constant float* v, int passes)`: what a palette colours by. The root of the orbit's trap, the
    /// share of the passes it took, and its angle, each from 0 to 1.
    public var orbit: String?
    public init(function: String, source: String, values: [Float], container: Float, guarantee: Guarantee = .estimated, isCut: Bool = false, step: Float = 1, sharesRays: Bool = true, prelude: String = "", orbit: String? = nil) {
        self.orbit = orbit
        self.function = function; self.source = source; self.values = values; self.container = container; self.guarantee = guarantee
        self.isCut = isCut; self.step = step; self.sharesRays = sharesRays; self.prelude = prelude
    }
}

public enum Content: Sendable {
    case cubeRepeat(CubeRepeat)
    case solid(Solid)
    case polytopeRepeat(PolytopeRepeat)
    case formula(Formula)
}

/// A colour that comes and goes smoothly.
public struct Pulse: Sendable {
    public var color: SIMD3<Float>
    /// Pulses a second.
    public var speed: Float
    /// How far into a pulse it starts, 0 to 1. Steps between levels make a wave.
    public var offset: Float
    public init(to color: SIMD3<Float>, speed: Float = 0.5, offset: Float = 0) { self.color = color; self.speed = speed; self.offset = offset }
    /// 0 at the start of a pulse, 1 halfway.
    func strength(at time: Double) -> Float {
        let turn = time * Double(speed) + Double(offset)
        return Float(0.5 - 0.5 * cos(2 * .pi * (turn - turn.rounded(.down))))
    }
}

public struct Node: Sendable, Identifiable {
    public let id: NodeID
    public var placement: Placement
    /// Applied in order to the node's own space. A node with any is marched, or solved if asked for and it can be, and cut to a ball of `reach`.
    public var transforms: [Transform]
    /// That ball, for shapes that bring no container of their own.
    public var reach: Float
    public var content: Content
    /// Look only. Never part of the geometry program.
    public var color: SIMD3<Float>
    /// A colour of its own for any level of a repeat: 0 is the shape it starts from, 1 its first copies.
    /// The levels left out take `color`. Look only.
    public var levelColors: [Int: SIMD3<Float>] = [:]
    /// A second colour any level swells to and back, over and over. Look only, so a still frame is kept.
    public var levelPulses: [Int: Pulse] = [:]
    /// The colour of a level at a time in seconds.
    public func color(ofLevel k: Int, at time: Double) -> SIMD3<Float> {
        let own = levelColors[k] ?? color; guard let pulse = levelPulses[k] else { return own }
        return own + (pulse.color - own) * pulse.strength(at: time)
    }
    /// The last level of its repeat. 0 for a shape without levels.
    public var levels: Int { switch content { case .cubeRepeat(let r): r.levels; case .polytopeRepeat(let r): r.levels.count; case .solid, .formula: 0 } }
    public init(_ content: Content, placement: Placement = Placement(), color: SIMD3<Float> = SIMD3(0.8, 0.8, 0.8), transforms: [Transform] = [], reach: Float = 10) {
        self.transforms = transforms; self.reach = reach; id = NodeID(); self.content = content; self.placement = placement; self.color = color
    }
}

public struct Camera: Sendable {
    public var eye: SIMD3<Float>, target: SIMD3<Float>
    /// Vertical field of view, in radians.
    public var fieldOfView: Float
    /// Nothing further than this is drawn.
    public var far: Float
    public init(eye: SIMD3<Float>, target: SIMD3<Float> = .zero, fieldOfView: Float = 0.9, far: Float = 200) {
        self.eye = eye; self.target = target; self.fieldOfView = fieldOfView; self.far = far
    }
}

/// Space kept clear around the viewer. It cuts marched nodes only: a solved one would need its own rule.
/// Whether there is one is structure. The rest are values.
public struct Clearing: Sendable {
    public var radius: Float
    /// 0 is a ball, 1 a cube, along each node's own axes.
    public var squareness: Float
    /// Width of the soft edge.
    public var fade: Float
    /// 1 clears it fully. Less leaves some of the shape. (clearing_safe)
    public var strength: Float
    public init(radius: Float, squareness: Float = 0, fade: Float = 0.1, strength: Float = 1) {
        self.radius = radius; self.squareness = squareness; self.fade = fade; self.strength = strength
    }
}

/// The scene is the union of its nodes.
public struct Scene: Sendable {
    public var nodes: [Node]
    /// Direction towards the light. Geometry reads it for shadows.
    public var light: SIMD3<Float>
    public var sky: SIMD3<Float>
    public var ambient: Float
    public var clearing: Clearing?
    /// The app's way of colouring. Without one, each node has its own colour under one light.
    public var palette: Palette?
    /// In seconds. Only colours that pulse read it.
    public var time = 0.0
    public init(nodes: [Node], light: SIMD3<Float> = SIMD3(0.5, 0.8, 0.45), sky: SIMD3<Float> = SIMD3(0.55, 0.68, 0.85), ambient: Float = 0.25, clearing: Clearing? = nil) {
        self.clearing = clearing; self.nodes = nodes; self.light = simd_normalize(light); self.sky = sky; self.ambient = ambient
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
