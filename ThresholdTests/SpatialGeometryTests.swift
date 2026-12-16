import simd
import Testing
@testable import Threshold

@Suite("Spatial diagram geometry")
struct SpatialGeometryTests {
    @Test("The transform lattice covers a volume with lines in every direction")
    func lattice() {
        let points = SpatialLattice.points(radius: 1)
        let stride = SpatialLattice.samples
        #expect(points.count == 3 * SpatialLattice.linesPerFamily * stride)
        for i in Swift.stride(from: 0, to: points.count, by: stride) {
            let axis = SpatialLattice.family(at: i)
            var displacement = SIMD3<Float>.zero
            displacement[axis] = 2
            #expect(points[i + stride - 1] - points[i] == displacement)
            #expect(points[i][axis] == -1)
        }
        let unique = Set(points)
        for x: Float in [-1,1] {
            for y: Float in [-1,1] {
                for z: Float in [-1,1] { #expect(unique.contains([x,y,z])) }
            }
        }
        #expect(points.filter { $0 == .zero }.count == 3)
    }

    @Test("A projected cell keeps all its faces and each edge belongs to two", arguments: CellFigure.allCases)
    func polyhedra(_ figure: CellFigure) {
        let projection = CellProjection(mesh: figure.mesh, cell: 0, turns: [])
        let faces = SpatialCellFaces.faces(vertices: projection.cellVertices, edges: projection.cellEdges)
        #expect(faces.count == figure.solid.faceCount)
        #expect(faces.allSatisfy { $0.count == figure.solid.p && Set($0).count == $0.count })
        for (a,b) in projection.cellEdges {
            #expect(faces.filter { $0.contains(a) && $0.contains(b) }.count == 2)
        }
    }
}
