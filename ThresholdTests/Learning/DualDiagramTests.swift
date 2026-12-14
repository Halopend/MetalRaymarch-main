import simd
import Testing
@testable import Threshold

@Suite("Dual construction")
struct DualDiagramTests {
    @Test("Each new edge joins centres of adjacent faces", arguments: PlatonicSolid.allCases)
    func construction(_ solid: PlatonicSolid) {
        let mesh = solid.mesh
        let dual = DualConstruction(mesh)
        #expect(dual.vertices.count == solid.dual.mesh.vertices.count)
        #expect(dual.faces.count == solid.dual.faceCount)
        for (i, face) in dual.faces.enumerated() {
            #expect(face.count == solid.dual.p)
            #expect(Set(face) == Set(mesh.faces.indices.filter { mesh.faces[$0].contains(i) }))
            for k in face.indices {
                let a = face[k], b = face[(k + 1) % face.count]
                #expect(Set(mesh.faces[a]).intersection(mesh.faces[b]).count == 2)
                #expect(simd_distance(dual.vertices[a], simd_normalize(dual.centres[a])) < 1e-10)
            }
            if solid == .tetrahedron {
                #expect(dual.vertices.contains { simd_length($0 + dual.original[i]) < 1e-10 })
            }
        }
    }
}
