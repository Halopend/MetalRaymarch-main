import Foundation
import simd

/// The order of a Schläfli pair matters. Duals such as the cube and
/// octahedron share the same mirrors, but exchange faces and vertices.
enum PlatonicSolid: CaseIterable, Hashable, Sendable {
    case tetrahedron, cube, octahedron, dodecahedron, icosahedron

    var faceCount: Int { mesh.faces.count }
    var p: Int { mesh.faces[0].count }
    /// Counting every corner of every face gives q copies of each vertex.
    var q: Int { faceCount * p / mesh.vertices.count }

    var dual: PlatonicSolid {
        switch self {
        case .tetrahedron: .tetrahedron
        case .cube: .octahedron
        case .octahedron: .cube
        case .dodecahedron: .icosahedron
        case .icosahedron: .dodecahedron
        }
    }

    init?(p: Int, q: Int) {
        guard let solid = Self.allCases.first(where: { $0.p == p && $0.q == q }) else { return nil }
        self = solid
    }

    init?(primitive: FractalPrimitiveKind) {
        switch primitive {
        case .tetrahedron: self = .tetrahedron
        case .box: self = .cube
        case .octahedron: self = .octahedron
        case .dodecahedron: self = .dodecahedron
        case .icosahedron: self = .icosahedron
        default: return nil
        }
    }

    var mesh: Mesh {
        switch self {
        case .tetrahedron: Self.tetra
        case .cube: Self.hexa
        case .octahedron: Self.octa
        case .dodecahedron: Self.dodeca
        case .icosahedron: Self.icosa
        }
    }

    private typealias V = SIMD3<Double>
    private static let tetraNormals = [V(1, 1, 1), V(-1, -1, 1), V(1, -1, -1), V(-1, 1, -1)]
    private static let axes = [V(0, 0, 1), V(1, 0, 0), V(0, 1, 0)]
    private static let corners = tetraNormals + tetraNormals.map { -$0 }
    private static let poles = axes + axes.map { -$0 }
    private static let phi = (1 + sqrt(5.0)) / 2
    private static let icosaVertices = cyclicPairs(1, phi)
    private static let dodecaVertices = corners + cyclicPairs(phi, 1 / phi)

    private static func cyclicPairs(_ a: Double, _ b: Double) -> [V] {
        var points: [V] = []
        for x in [a, -a] {
            for z in [b, -b] {
                points += [V(x, 0, z), V(z, x, 0), V(0, z, x)]
            }
        }
        return points
    }

    // The vertices of each dual are the other solid's outward face normals.
    // Reverse the tetrahedron's vertex order so vertex zero lies on face
    // zero, just as it does in the other four meshes.
    private static let tetra = Mesh(vertices: tetraNormals.map { -$0 }.reversed(), normals: tetraNormals)
    private static let hexa = Mesh(vertices: corners, normals: poles)
    private static let octa = Mesh(vertices: poles, normals: corners)
    private static let dodeca = Mesh(vertices: dodecaVertices, normals: icosaVertices)
    private static let icosa = Mesh(vertices: icosaVertices, normals: dodecaVertices)

    struct Mesh: Sendable {
        let vertices: [SIMD3<Double>]
        let faces: [[Int]]

        fileprivate init(vertices: [SIMD3<Double>], normals: [SIMD3<Double>]) {
            let points = vertices.map { simd_normalize($0) }
            self.vertices = points
            self.faces = normals.map { normal in
                // A supporting plane contains every point tied at the greatest
                // distance along its normal. Sort in a right-handed face basis.
                let heights = points.map { simd_dot($0, normal) }
                let limit = heights.max()! - 1e-10
                let indices = points.indices.filter { heights[$0] >= limit }
                let v = simd_normalize(simd_cross(normal, points[indices[0]]))
                let u = simd_normalize(simd_cross(v, normal))
                func angle(_ i: Int) -> Double {
                    atan2(simd_dot(points[i], v), simd_dot(points[i], u))
                }
                return indices.sorted { angle($0) < angle($1) }
            }
        }
    }
}

extension PlatonicSolid.Mesh {
    /// Face zero starts towards the viewer. Tip it down around a horizontal
    /// axis until every vertex of the same face touches the ground plane.
    func posed(rest: Double) -> [SIMD3<Double>] {
        let centre = faces[0].reduce(SIMD3<Double>.zero) { $0 + vertices[$1] } / Double(faces[0].count)
        let z = simd_normalize(centre)
        let y = simd_normalize(vertices[0] - centre)
        let x = simd_cross(y, z)
        // Begin with a vertex straight up so the octahedron shows both
        // pyramids, and the tetrahedron shows the top of its base.
        let initial = -asin(simd_length(centre))
        let tip = simd_quatd(angle: initial + (.pi / 2 - initial) * rest, axis: [1, 0, 0])
        return vertices.map { tip.act([simd_dot(x, $0), simd_dot(y, $0), simd_dot(z, $0)]) }
    }
}
