extension CellFigure {
    /// A tetrahedral piece fixes a vertex, edge, face and 3-cell. Each way
    /// to extend that chain through the remaining dimensions gives one chamber.
    var chamberChoices: [Int] {
        switch self {
        case .regular:
            return []
        case .higher(.simplex, let d), .higher(.hypercube, let d):
            // Order the remaining vertices of a simplex or fixed axes of a cube.
            return Array(stride(from: d - 3, through: 2, by: -1))
        case .higher(.cross, let d):
            // Each unused axis also offers a choice of two opposite tips.
            return stride(from: d - 4, through: 1, by: -1).map { 2 * $0 }
        }
    }

    var chambersPerPiece: Int { chamberChoices.reduce(1, *) }

    var chamberCount: Int {
        mesh.cells.count * solid.chamberCount * chambersPerPiece
    }
}

/// A directed edge selects both a corner and an edge on the chosen face.
/// Keep their indices so the same piece follows the cell as it turns.
struct CellPiece: Hashable, Sendable {
    enum Mirror: Int, CaseIterable, Sendable { case vertex, edge, face }

    let solid: PlatonicSolid
    private(set) var vertex = 0
    private(set) var otherVertex: Int
    private(set) var face = 0

    init(solid: PlatonicSolid) {
        self.solid = solid
        let corners = solid.mesh.faces[0]
        // Every mesh starts with vertex zero on face zero.
        otherVertex = corners[(corners.firstIndex(of: 0)! + 1) % corners.count]
    }

    func points(in vertices: [SIMD3<Double>]) -> [SIMD3<Double>] {
        let corners = solid.mesh.faces[face]
        let centre = corners.reduce(SIMD3<Double>.zero) { $0 + vertices[$1] } / Double(corners.count)
        let midpoint = (vertices[vertex] + vertices[otherVertex]) / 2
        return [vertices[vertex], midpoint, centre, .zero]
    }

    func reflected(across mirror: Mirror) -> Self {
        var next = self
        let faces = solid.mesh.faces
        switch mirror {
        case .vertex:
            next.vertex = otherVertex
            next.otherVertex = vertex
        case .edge:
            let corners = faces[face]
            let i = corners.firstIndex(of: vertex)!
            let after = corners[(i + 1) % corners.count]
            let before = corners[(i + corners.count - 1) % corners.count]
            next.otherVertex = after == otherVertex ? before : after
        case .face:
            // Exactly two faces meet along this edge.
            next.face = faces.indices.first {
                $0 != face && faces[$0].contains(vertex) && faces[$0].contains(otherVertex)
            }!
        }
        return next
    }
}
