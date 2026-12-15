import simd

/// Vertices retain all of their original coordinates. Cells and edges are
/// indexed in this space even when their screen projections overlap.
struct CellMesh: Sendable {
    let vertices: [[Double]]
    let edges: [(Int, Int)]
    let cells: [[Int]]
    let basis: [SIMD4<Double>]
    let framing: CellFraming

    var dimension: Int { basis.count }

    init(vertices: [[Double]], edges: [(Int, Int)], cells: [[Int]]) {
        self.vertices = vertices
        self.edges = edges
        self.cells = cells
        basis = CellProjection.basis(dimension: vertices[0].count)
        let points = CellProjection.project(vertices, onto: basis)
        framing = CellFraming(points: points, cell: cells[0], edges: edges)
    }

    static func tetrahedra(vertexCount: Int, edges: [(Int, Int)]) -> [[Int]] {
        // Each four-clique is one tetrahedral cell.
        // Following increasing indices visits each tetrahedron once.
        var next = Array(repeating: [Int](), count: vertexCount)
        for (a, b) in edges { next[a].append(b) }
        var tetrahedra: [[Int]] = []
        for (a, b) in edges {
            let common = next[b].filter { next[a].contains($0) }
            for c in common {
                for d in next[c] where common.contains(d) {
                    tetrahedra.append([a, b, c, d])
                }
            }
        }
        return tetrahedra
    }
}
