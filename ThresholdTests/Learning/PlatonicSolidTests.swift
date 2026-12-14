import simd
import Testing
@testable import Threshold

@Suite("Regular solid guides")
struct PlatonicSolidTests {
    @Test("Ordered Schläfli pairs select the solid, including both members of each dual pair")
    func names() {
        let cases: [(PlatonicSolid, FractalPrimitiveKind, Int, Int, Int)] = [
            (.tetrahedron, .tetrahedron, 3, 3, 4),
            (.cube, .box, 4, 3, 6),
            (.octahedron, .octahedron, 3, 4, 8),
            (.dodecahedron, .dodecahedron, 5, 3, 12),
            (.icosahedron, .icosahedron, 3, 5, 20)
        ]
        for (solid, primitive, p, q, count) in cases {
            #expect(PlatonicSolid(primitive: primitive) == solid)
            #expect(PlatonicSolid(p: p, q: q) == solid)
            #expect(solid.faceCount == count)
        }
        #expect(PlatonicSolid(primitive: .sphere) == nil)
        #expect(PlatonicSolid(primitive: .hexagonalPrism) == nil)
        #expect(PlatonicSolid(p: 2, q: 5) == nil)
        #expect(PlatonicSolid(p: 4, q: 4) == nil)
        #expect(PlatonicSolid(p: 5, q: 4) == nil)
    }

    @Test("Unit meshes have regular, outward-facing polygons with no holes", arguments: PlatonicSolid.allCases)
    func topology(_ solid: PlatonicSolid) {
        let vertices = solid.mesh.vertices, faces = solid.mesh.faces
        let tolerance = 1e-10
        #expect(faces[0].contains(0))
        for i in vertices.indices {
            #expect(abs(simd_length(vertices[i]) - 1) < tolerance)
            #expect(faces.filter { $0.contains(i) }.count == solid.q)
        }

        let edgeLength = simd_distance(vertices[faces[0][0]], vertices[faces[0][1]])
        var edges: [ClosedRange<Int>: Int] = [:]
        for face in faces {
            #expect(face.count == solid.p)
            #expect(Set(face).count == face.count)
            let a = vertices[face[0]], b = vertices[face[1]], c = vertices[face[2]]
            let normal = simd_normalize(simd_cross(b - a, c - a))
            #expect(simd_dot(a, normal) > 0)
            for i in vertices.indices {
                let distance = simd_dot(vertices[i] - a, normal)
                if face.contains(i) {
                    #expect(abs(distance) < tolerance)
                } else {
                    #expect(distance < -tolerance)
                }
            }
            for i in face.indices {
                let u = face[i], v = face[(i + 1) % face.count]
                #expect(abs(simd_distance(vertices[u], vertices[v]) - edgeLength) < tolerance)
                edges[min(u, v)...max(u, v), default: 0] += 1
            }
        }
        #expect(edges.values.allSatisfy { $0 == 2 })
        #expect(vertices.count - edges.count + faces.count == 2)
    }
}
