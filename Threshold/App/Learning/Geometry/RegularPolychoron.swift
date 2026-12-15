import simd

/// The six convex regular 4-polytopes. The last Schläfli number counts
/// the cells meeting at an edge.
enum RegularPolychoron: Int, CaseIterable, Sendable {
    case fiveCell = 5, tesseract = 8, sixteenCell = 16, twentyFourCell = 24
    case oneHundredTwentyCell = 120, sixHundredCell = 600

    var cellShape: PlatonicSolid {
        switch self {
        case .fiveCell, .sixteenCell, .sixHundredCell: .tetrahedron
        case .tesseract: .cube
        case .twentyFourCell: .octahedron
        case .oneHundredTwentyCell: .dodecahedron
        }
    }

    var symbol: String {
        switch self {
        case .fiveCell: "{3,3,3}"
        case .tesseract: "{4,3,3}"
        case .sixteenCell: "{3,3,4}"
        case .twentyFourCell: "{3,4,3}"
        case .oneHundredTwentyCell: "{5,3,3}"
        case .sixHundredCell: "{3,3,5}"
        }
    }

    var family: RegularCellFamily? {
        switch self {
        case .fiveCell: .simplex
        case .tesseract: .hypercube
        case .sixteenCell: .cross
        case .twentyFourCell, .oneHundredTwentyCell, .sixHundredCell: nil
        }
    }

    var mesh: CellMesh {
        switch self {
        case .fiveCell: Self.simplex
        case .tesseract: Self.hypercube
        case .sixteenCell: Self.cross
        case .twentyFourCell: Self.twentyFour
        case .oneHundredTwentyCell: Self.oneHundredTwenty
        case .sixHundredCell: Self.sixHundred
        }
    }

    private typealias V = SIMD4<Double>

    private static let simplex = RegularCellFamily.simplex.makeMesh(dimension: 4)
    private static let hypercube = RegularCellFamily.hypercube.makeMesh(dimension: 4)
    private static let cross = RegularCellFamily.cross.makeMesh(dimension: 4)
    private static let poles = cross.vertices.map { V($0) }
    private static let corners = hypercube.vertices.map { V($0) }

    private static let twentyFour: CellMesh = {
        // The midpoints of the 16-cell's edges form a 24-cell. Its dual
        // combines the 16-cell's poles with the tesseract's corners.
        let points = cross.edges.map { simd_normalize(poles[$0.0] + poles[$0.1]) }
        return CellMesh(vertices: points, normals: poles + corners)
    }()

    private static let sixHundred: CellMesh = {
        // The 24 poles and corners plus the 96 signed even permutations
        // of (0, 1, φ, 1/φ) / 2. A cyclic permutation followed by a double
        // swap gives all twelve even arrangements exactly once.
        let phi = (1 + 5.0.squareRoot()) / 2
        var points = poles + corners
        for (x, y, z) in [(1.0, phi, 1 / phi), (phi, 1 / phi, 1.0), (1 / phi, 1.0, phi)] {
            for a in [x / 2, -x / 2] {
                for b in [y / 2, -y / 2] {
                    for c in [z / 2, -z / 2] {
                        points += [V(0, a, b, c), V(a, 0, c, b), V(b, c, 0, a), V(c, b, a, 0)]
                    }
                }
            }
        }
        return CellMesh(tetrahedraOn: points)
    }()

    private static let oneHundredTwenty = CellMesh(dualOfTetrahedra: sixHundred)
}

/// Only the three exceptional 4D shapes need these constructions.
private extension CellMesh {
    init(vertices: [SIMD4<Double>], normals: [SIMD4<Double>]) {
        let cells = normals.map { normal in
            // The cell is precisely the set of points in this supporting hyperplane.
            let heights = vertices.map { simd_dot($0, normal) }
            let limit = heights.max()! - 1e-10
            return vertices.indices.filter { heights[$0] >= limit }
        }
        self.init(vertices: vertices.map { [$0.x, $0.y, $0.z, $0.w] },
                  edges: Self.nearestPairs(vertices), cells: cells)
    }

    init(tetrahedraOn points: [SIMD4<Double>]) {
        let edges = Self.nearestPairs(points)
        self.init(vertices: points.map { [$0.x, $0.y, $0.z, $0.w] }, edges: edges,
                  cells: Self.tetrahedra(vertexCount: points.count, edges: edges))
    }

    init(dualOfTetrahedra mesh: CellMesh) {
        // One new vertex per old cell, one new cell per old vertex.
        var incident = Array(repeating: [Int](), count: mesh.vertices.count)
        var owner: [[Int]: Int] = [:]
        var pairs: [(Int, Int)] = []
        let vertices = mesh.cells.enumerated().map { index, cell in
            var centre = SIMD4<Double>.zero
            for corner in cell.indices {
                let vertex = cell[corner]
                incident[vertex].append(index)
                centre += SIMD4<Double>(mesh.vertices[vertex])

                // Two tetrahedra sharing a triangle give one dual edge.
                // Each cell's indices are already in ascending order.
                var face = cell
                face.remove(at: corner)
                if let other = owner.removeValue(forKey: face) {
                    pairs.append((other, index))
                } else {
                    owner[face] = index
                }
            }
            let v = simd_normalize(centre)
            return [v.x, v.y, v.z, v.w]
        }
        self.init(vertices: vertices, edges: pairs.sorted(by: <), cells: incident)
    }

    private static func nearestPairs(_ vertices: [SIMD4<Double>]) -> [(Int, Int)] {
        // Every vertex has the same neighbours up to a rigid rotation.
        let first = vertices[0]
        let limit = vertices.dropFirst().map { simd_distance_squared(first, $0) }.min()! + 1e-10
        var pairs: [(Int, Int)] = []
        for i in vertices.indices {
            for j in (i + 1)..<vertices.count where simd_distance_squared(vertices[i], vertices[j]) < limit {
                pairs.append((i, j))
            }
        }
        return pairs
    }
}
