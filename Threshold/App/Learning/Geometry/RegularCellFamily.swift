/// The regular families that extend to every dimension. Keep the native
/// coordinates so any pair of axes can rotate before projection.
enum RegularCellFamily: CaseIterable, Hashable, Sendable {
    case simplex, hypercube, cross

    var solid: PlatonicSolid {
        switch self {
        case .simplex, .cross: .tetrahedron
        case .hypercube: .cube
        }
    }

    func makeMesh(dimension: Int) -> CellMesh {
        precondition(CellFigure.dimensions.contains(dimension))
        let vertices: [[Double]]
        switch self {
        case .simplex: vertices = simplexVertices(dimension)
        case .hypercube: return cubeMesh(dimension)
        case .cross: vertices = crossVertices(dimension)
        }

        // A simplex joins every pair. A cross-polytope skips the edge
        // between opposite poles of each axis. Every four-clique is a 3-face.
        var edges: [(Int, Int)] = []
        for i in vertices.indices {
            for j in (i + 1)..<vertices.count where self == .simplex || i / 2 != j / 2 {
                edges.append((i, j))
            }
        }
        let cells = CellMesh.tetrahedra(vertexCount: vertices.count, edges: edges)
        return CellMesh(vertices: vertices, edges: edges, cells: cells)
    }

    private func simplexVertices(_ dimension: Int) -> [[Double]] {
        // Lift a regular tetrahedron one dimension at a time. At each
        // step every pair of distinct unit vertices has dot product −1/d.
        let a = 1 / Double(3).squareRoot()
        var points = [[a, a, a], [a, -a, -a], [-a, a, -a], [-a, -a, a]]
        for d in 4...dimension {
            let height = -1 / Double(d)
            let radius = (1 - height * height).squareRoot()
            points = points.map { point in point.map { $0 * radius } + [height] }
            points.append(Array(repeating: 0, count: d - 1) + [1])
        }
        return points
    }

    private func crossVertices(_ dimension: Int) -> [[Double]] {
        // Start with the newest axis, as in the 16-cell's W, X, Y, Z order.
        var points: [[Double]] = []
        for axis in [dimension - 1] + Array(0..<(dimension - 1)) {
            var pole = Array(repeating: 0.0, count: dimension)
            pole[axis] = 1
            points.append(pole)
            pole[axis] = -1
            points.append(pole)
        }
        return points
    }

    private func cubeMesh(_ dimension: Int) -> CellMesh {
        // Bit i selects the sign of coordinate i. Flipping one follows an edge.
        let indices = 0..<(1 << dimension)
        let magnitude = 1 / Double(dimension).squareRoot()
        var vertices: [[Double]] = []
        var edges: [(Int, Int)] = []
        for index in indices {
            var point = Array(repeating: magnitude, count: dimension)
            for axis in point.indices {
                let bit = 1 << axis
                if index & bit == 0 { edges.append((index, index | bit)) }
                else { point[axis] = -magnitude }
            }
            vertices.append(point)
        }

        // Vary exactly three coordinates, keeping every other sign fixed.
        // This visits each of C(d, 3) × 2^(d−3) cubic faces exactly once.
        var cells: [[Int]] = []
        for free in indices where free.nonzeroBitCount == 3 {
            let corners = indices.filter { $0 & free == $0 }
            for fixed in indices where fixed & free == 0 {
                cells.append(corners.map { fixed | $0 })
            }
        }
        return CellMesh(vertices: vertices, edges: edges, cells: cells)
    }
}
