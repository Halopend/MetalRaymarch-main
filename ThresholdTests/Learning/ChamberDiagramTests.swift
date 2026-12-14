import simd
import Testing
@testable import Threshold

@Suite("Mirror chamber diagrams")
struct ChamberDiagramTests {
    @Test("Each face is covered once by congruent right triangles", arguments: PlatonicSolid.allCases)
    func footprints(_ solid: PlatonicSolid) {
        let mesh = solid.mesh
        var count = 0
        for indices in mesh.faces {
            let vertices = indices.map { mesh.vertices[$0] }
            let face = ChamberFace(vertices)
            let radius = simd_distance(face.centre, vertices[0])
            let side = simd_distance(vertices[0], vertices[1])
            let area = Double(solid.p) * side * side / (4 * tan(.pi / Double(solid.p)))
            #expect(face.perimeter.count == 2 * solid.p)
            for i in face.perimeter.indices {
                let triangle = face.triangle(i)
                let corner = triangle[i.isMultiple(of: 2) ? 1 : 2]
                let middle = triangle[i.isMultiple(of: 2) ? 2 : 1]
                let a = triangle[0] - middle
                let b = corner - middle
                #expect(abs(simd_length(corner - triangle[0]) - radius) < 1e-10)
                #expect(abs(simd_length(b) - side / 2) < 1e-10)
                #expect(abs(simd_dot(a, b)) < 1e-10)
                #expect(abs(simd_length(simd_cross(a, b)) * Double(solid.p) - area) < 1e-10)
                #expect(triangle[2] == face.triangle((i + 1) % face.perimeter.count)[1])
                count += 1
            }
        }
        switch solid {
        case .tetrahedron: #expect(count == 24)
        case .cube, .octahedron: #expect(count == 48)
        case .dodecahedron, .icosahedron: #expect(count == 120)
        }
    }
}
