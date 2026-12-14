import Foundation
import simd
import Testing
@testable import Threshold

@Suite("Shape names and cross-polytopes")
struct ShapeNameGuideTests {
    @Test("A count in a solid name counts faces, independent of the polygon used")
    func polygonFaces() {
        #expect(PlatonicSolid.tetrahedron.faceSummary == String(localized: "\(4) triangles", table: "Learning"))
        #expect(PlatonicSolid.cube.faceSummary == String(localized: "\(6) squares", table: "Learning"))
        #expect(PlatonicSolid.octahedron.faceSummary == String(localized: "\(8) triangles", table: "Learning"))
        #expect(PlatonicSolid.dodecahedron.faceSummary == String(localized: "\(12) pentagons", table: "Learning"))
        #expect(PlatonicSolid.icosahedron.faceSummary == String(localized: "\(20) triangles", table: "Learning"))
        #expect(PlatonicSolid.cube.matchingPolygonName == String(localized: "Hexagon", table: "Learning"))
        #expect(PlatonicSolid.cube.faceShape == CrossPolytope.square.name)
        #expect(PlatonicSolid.icosahedron.matchingPolygonName == String(localized: "Icosagon", table: "Learning"))
        #expect(PlatonicSolid.icosahedron.faceShape == RegularSimplex.triangle.name)
        let solids = PlatonicSolid.allCases
        #expect(Set(solids.map(\.numberRoot)).count == solids.count)
        #expect(Set(solids.map(\.matchingPolygonName)).count == solids.count)
    }

    @Test("The same highlighted face becomes the base of every regular solid")
    func restingFace() {
        for solid in PlatonicSolid.allCases {
            let mesh = solid.mesh
            let face = mesh.faces[0]
            let down = mesh.posed(rest: 1)
            let ground = down[face[0]].y
            #expect(ground < 0)
            for i in down.indices {
                if face.contains(i) {
                    #expect(abs(down[i].y - ground) < 1e-10)
                } else {
                    #expect(down[i].y > ground)
                }
            }
            #expect(solid.dual == PlatonicSolid(p: solid.q, q: solid.p))
            #expect(solid.dual.faceCount == mesh.vertices.count)
        }
    }

    @Test("Only an active honeycomb names a cell, even with a stale saved r")
    func symbols() {
        let cut = SchlafliReading(warpOp(.icosahedralCut, p1: 3, p2: 5, axis: [5, 1, 0]))
        #expect(cut.solid == .dodecahedron)
        #expect(cut.pattern == .solid(.dodecahedron))
        #expect(cut.symbol == "{5,3}")
        #expect(cut.explanation.contains(PlatonicSolid.icosahedron.symbol))
        let cell = SchlafliReading(warpOp(.coxeter, p1: 4, p2: 3, axis: [4, 1, 0]))
        #expect(cell.pattern == .honeycomb(cell: .cube, aroundEdge: 4))
        #expect(cell.title == String(localized: "Cube cell", table: "Learning"))
        #expect(cell.symbol == "{4,3,4}")
        #expect(cell.explanation.contains(PlatonicSolid.cube.symbol))
        let finite4D = SchlafliReading(warpOp(.coxeter, p1: 3, p2: 3, axis: [4, 1, 0]))
        #expect(finite4D.symbol == "{3,3}")
        #expect(finite4D.solid == .tetrahedron)
        #expect(finite4D.pattern == .solid(.tetrahedron))
        #expect(SchlafliReading(warpOp(.coxeter, p1: 4, p2: 4)).pattern == .euclideanTiling)
        #expect(SchlafliReading(warpOp(.coxeter, p1: 5, p2: 4)).pattern == .hyperbolicTiling)
        #expect(SchlafliReading(warpOp(.coxeter, p1: 2, p2: 4)).pattern == .dihedral)
    }

    @Test("Each sign choice selects a unique edge, triangle or tetrahedron")
    func crossPolytopes() {
        let cases: [(CrossPolytope, Int, Int, Int)] = [
            (.square, 4, 4, 4), (.octahedron, 6, 12, 8), (.sixteenCell, 8, 24, 16)
        ]
        for (shape, vertexCount, edgeCount, facetCount) in cases {
            let points = shape.projectedVertices
            #expect(Set(points).count == vertexCount)
            #expect(shape.edges.count == edgeCount)
            #expect(shape.facetCount == facetCount)
            for axis in 0..<shape.rawValue {
                #expect(points[2 * axis] == -points[2 * axis + 1])
            }
            let facets = (0..<facetCount).map(shape.facet)
            #expect(Set(facets).count == facetCount)
            for facet in facets {
                #expect(facet.map { $0 / 2 } == Array(0..<shape.rawValue))
                let edges = shape.edges.filter { facet.contains($0.0) && facet.contains($0.1) }
                #expect(edges.count == shape.rawValue * (shape.rawValue - 1) / 2)
            }
        }
    }
}
