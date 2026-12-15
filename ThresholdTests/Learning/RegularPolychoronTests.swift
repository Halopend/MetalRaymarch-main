import simd
import Testing
@testable import Threshold

@Suite("Regular 4D polytopes")
struct RegularPolychoronTests {
    @Test("Regular cells, vertices and edges have the expected incidence", arguments: RegularPolychoron.allCases)
    func topology(_ shape: RegularPolychoron) throws {
        let (vertexCount, edgeCount, faceCount, aroundEdge): (Int, Int, Int, Int) = switch shape {
        case .fiveCell: (5, 10, 10, 3)
        case .tesseract: (16, 32, 24, 3)
        case .sixteenCell: (8, 24, 32, 4)
        case .twentyFourCell: (24, 96, 96, 3)
        case .oneHundredTwentyCell: (600, 1200, 720, 3)
        case .sixHundredCell: (120, 720, 1200, 5)
        }
        let mesh = shape.mesh
        let points = mesh.vertices.map { SIMD4<Double>($0) }
        let solid = shape.cellShape
        #expect(shape.symbol == "{\(solid.p),\(solid.q),\(aroundEdge)}")
        #expect(mesh.vertices.count == vertexCount)
        #expect(mesh.edges.count == edgeCount)
        #expect(mesh.cells.count == shape.rawValue)
        #expect(mesh.cells.count * solid.faceCount == 2 * faceCount)
        #expect(Set(mesh.vertices).count == vertexCount)
        #expect(Set(mesh.cells).count == shape.rawValue)
        #expect(points.allSatisfy { abs(simd_length($0) - 1) < 1e-10 })

        let first = try #require(mesh.edges.first)
        let length = simd_distance(points[first.0], points[first.1])
        let edges = Set(mesh.edges.map { $0.0...$0.1 })
        #expect(edges.count == edgeCount)
        #expect(mesh.edges.allSatisfy { a, b in
            a < b && abs(simd_distance(points[a], points[b]) - length) < 1e-10
        })

        var vertexUses = Array(repeating: 0, count: vertexCount)
        var edgeUses: [ClosedRange<Int>: Int] = [:]
        for cell in mesh.cells {
            #expect(cell.count == solid.mesh.vertices.count)
            for i in cell {
                vertexUses[i] += 1
                let neighbours = cell.filter { j in edges.contains(min(i, j)...max(i, j)) }
                #expect(neighbours.count == solid.q)
                for j in neighbours where i < j { edgeUses[i...j, default: 0] += 1 }
            }
        }
        #expect(vertexUses.allSatisfy { $0 * vertexCount == shape.rawValue * solid.mesh.vertices.count })
        #expect(edgeUses.count == edgeCount)
        #expect(edgeUses.values.allSatisfy { $0 == aroundEdge })
    }

    @Test("Each 3D cell spans a supporting hyperplane and contains exactly its boundary vertices",
          arguments: RegularPolychoron.allCases)
    func boundary(_ shape: RegularPolychoron) throws {
        let mesh = shape.mesh
        let points = mesh.vertices.map { SIMD4<Double>($0) }
        let first = try #require(mesh.edges.first)
        let length = simd_distance(points[first.0], points[first.1])
        for cell in mesh.cells {
            let centre = cell.reduce(SIMD4<Double>.zero) { $0 + points[$1] } / Double(cell.count)
            let height = simd_length_squared(centre)
            let support = points.indices.filter { simd_dot(points[$0], centre) >= height - 1e-10 }
            #expect(support == cell)
            #expect(cell.allSatisfy { abs(simd_dot(points[$0], centre) - height) < 1e-10 })

            // Three incident edge directions must span 3D within the cell.
            let origin = points[cell[0]]
            let directions = cell.map { points[$0] - origin }.filter { abs(simd_length($0) - length) < 1e-10 }
            try #require(directions.count >= 3)
            let basis = simd_double4x4(columns: (directions[0], directions[1], directions[2], centre))
            #expect(abs(simd_determinant(basis)) > 1e-10)
        }
    }
}
