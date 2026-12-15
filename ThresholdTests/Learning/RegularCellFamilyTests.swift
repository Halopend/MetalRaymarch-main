import Testing
@testable import Threshold

@Suite("Regular cell families")
struct RegularCellFamilyTests {
    @Test("The original vertices have unit radius, full dimension and the expected edge lengths",
          arguments: RegularCellFamily.allCases, CellFigure.dimensions)
    func geometry(_ family: RegularCellFamily, _ d: Int) {
        let mesh = family.makeMesh(dimension: d)
        let (vertexCount, edgeCount, lengthSquared): (Int, Int, Double) = switch family {
        case .simplex: (d + 1, d * (d + 1) / 2, 2 + 2 / Double(d))
        case .hypercube: (1 << d, d * (1 << (d - 1)), 4 / Double(d))
        case .cross: (2 * d, 2 * d * (d - 1), 2)
        }

        let points = mesh.vertices
        #expect(points.count == vertexCount && Set(points).count == vertexCount)
        #expect(points.allSatisfy { $0.count == d && abs(dot($0, $0) - 1) < 1e-10 })
        // The unprojected corners span every axis equally.
        for i in 0..<d {
            for j in 0..<d {
                let sum = points.reduce(0.0) { $0 + $1[i] * $1[j] }
                let expected = i == j ? Double(vertexCount) / Double(d) : 0
                #expect(abs(sum - expected) < 1e-10)
            }
        }
        #expect(mesh.edges.count == edgeCount)
        #expect(Set(mesh.edges.map { [$0.0, $0.1] }).count == edgeCount)
        #expect(mesh.edges.allSatisfy { a, b in
            a >= 0 && a < b && b < points.count && abs(2 - 2 * dot(points[a], points[b]) - lengthSquared) < 1e-10
        })
    }

    @Test("Every 3-face appears once and spans exactly three dimensions",
          arguments: RegularCellFamily.allCases, CellFigure.dimensions)
    func cells(_ family: RegularCellFamily, _ d: Int) {
        let mesh = family.makeMesh(dimension: d)
        let count: Int = switch family {
        case .simplex: (d + 1) * d * (d - 1) * (d - 2) / 24
        case .hypercube: d * (d - 1) * (d - 2) / 6 * (1 << (d - 3))
        case .cross: 16 * d * (d - 1) * (d - 2) * (d - 3) / 24
        }
        #expect(mesh.cells.count == count && Set(mesh.cells).count == count)
        #expect(family.solid == (family == .hypercube ? .cube : .tetrahedron))
        #expect(mesh.cells.allSatisfy { cell in
            guard cell == cell.sorted(), Set(cell).count == cell.count,
                  cell.allSatisfy(mesh.vertices.indices.contains) else { return false }
            if family == .hypercube {
                let varying = cell.reduce(0) { $0 | ($1 ^ cell[0]) }
                return cell.count == 8 && varying.nonzeroBitCount == 3
            }
            // Four simplex corners, or four distinct antipodal pairs,
            // give a regular tetrahedron.
            return cell.count == 4 && (family == .simplex || Set(cell.map { $0 / 2 }).count == 4)
        })
    }

    private func dot(_ a: [Double], _ b: [Double]) -> Double {
        a.indices.reduce(0.0) { $0 + a[$1] * b[$1] }
    }
}
