import Foundation

/// The guides and the encyclopedia share the same translated vocabulary.
/// Keep entire names and count phrases so languages can change the endings.
extension PlatonicSolid {
    var name: String {
        switch self {
        case .tetrahedron: String(localized: "Tetrahedron", table: "Learning")
        case .cube: String(localized: "Cube", table: "Learning")
        case .octahedron: String(localized: "Octahedron", table: "Learning")
        case .dodecahedron: String(localized: "Dodecahedron", table: "Learning")
        case .icosahedron: String(localized: "Icosahedron", table: "Learning")
        }
    }

    /// Greek numerical prefixes, used on their own when explaining a name.
    var numberRoot: String {
        switch self {
        case .tetrahedron: String(localized: "Tetra", table: "Learning")
        case .cube: String(localized: "Hexa", table: "Learning")
        case .octahedron: String(localized: "Octa", table: "Learning")
        case .dodecahedron: String(localized: "Dodeca", table: "Learning")
        case .icosahedron: String(localized: "Icosa", table: "Learning")
        }
    }

    /// This polygon has as many corners as the solid has faces.
    var matchingPolygonName: String {
        switch self {
        case .tetrahedron: String(localized: "Tetragon", table: "Learning")
        case .cube: String(localized: "Hexagon", table: "Learning")
        case .octahedron: String(localized: "Octagon", table: "Learning")
        case .dodecahedron: String(localized: "Dodecagon", table: "Learning")
        case .icosahedron: String(localized: "Icosagon", table: "Learning")
        }
    }

    var faceShape: String {
        switch self {
        case .tetrahedron, .octahedron, .icosahedron: String(localized: "Triangle", table: "Learning")
        case .cube: String(localized: "Square", table: "Learning")
        case .dodecahedron: String(localized: "Pentagon", table: "Learning")
        }
    }

    var faceSummary: String {
        switch self {
        case .tetrahedron, .octahedron, .icosahedron: String(localized: "\(faceCount) triangles", table: "Learning")
        case .cube: String(localized: "\(faceCount) squares", table: "Learning")
        case .dodecahedron: String(localized: "\(faceCount) pentagons", table: "Learning")
        }
    }
}

extension CrossPolytope {
    var name: String {
        switch self {
        case .square: String(localized: "Square", table: "Learning")
        case .octahedron: PlatonicSolid.octahedron.name
        case .sixteenCell: String(localized: "16-cell", table: "Learning")
        }
    }
}

extension CellFigure {
    var name: String {
        switch self {
        case .regular(.fiveCell): RegularSimplex.fiveCell.name
        case .regular(.tesseract): String(localized: "Tesseract (8-cell)", table: "Learning")
        case .regular(.sixteenCell): CrossPolytope.sixteenCell.name
        case .regular(.twentyFourCell): String(localized: "24-cell", table: "Learning")
        case .regular(.oneHundredTwentyCell): String(localized: "120-cell", table: "Learning")
        case .regular(.sixHundredCell): String(localized: "600-cell", table: "Learning")
        case .higher(.simplex, let d): String(localized: "\(d)D simplex", table: "Learning")
        case .higher(.hypercube, let d): String(localized: "\(d)D hypercube", table: "Learning")
        case .higher(.cross, let d): String(localized: "\(d)D cross-polytope", table: "Learning")
        }
    }
}

extension CellPlane {
    private static let axes = ["X", "Y", "Z", "W", "U", "V", "S", "T"]

    var name: String { Self.axes[first] + Self.axes[second] }
}

extension SchlafliReading {
    var title: String {
        switch pattern {
        case .solid(let solid): solid.name
        case .honeycomb(let cell, _):
            switch cell {
            case .tetrahedron: String(localized: "Tetrahedron cell", table: "Learning")
            case .cube: String(localized: "Cube cell", table: "Learning")
            case .octahedron: String(localized: "Octahedron cell", table: "Learning")
            case .dodecahedron: String(localized: "Dodecahedron cell", table: "Learning")
            case .icosahedron: String(localized: "Icosahedron cell", table: "Learning")
            }
        case .dihedral: String(localized: "Dihedral symmetry", table: "Learning")
        case .euclideanTiling: String(localized: "Euclidean tiling", table: "Learning")
        case .hyperbolicTiling: String(localized: "Hyperbolic tiling", table: "Learning")
        }
    }

    var explanation: String {
        switch pattern {
        case .solid(.tetrahedron):
            String(localized: "Join the centres of its faces to make another tetrahedron.", table: "Learning")
        case .solid(let solid):
            String(localized: "Swap the numbers to find the dual, \(solid.dual.name) \(solid.dual.symbol). Both solids share the same mirrors.", table: "Learning")
        case .honeycomb(let cell, let count):
            String(localized: "The first two numbers describe one cell, \(cell.symbol). The last number tells you that \(count) cells meet along each edge.", table: "Learning")
        case .dihedral:
            String(localized: "An order of 2 puts two mirrors at right angles. Here the mirrors give dihedral symmetry around an axis.", table: "Learning")
        case .euclideanTiling:
            String(localized: "Each tile has \(p) sides, and \(q) tiles meet at every corner. The pattern continues across the flat plane.", table: "Learning")
        case .hyperbolicTiling:
            String(localized: "Each tile has \(p) sides, and \(q) tiles meet at every corner. The pattern continues across the hyperbolic plane.", table: "Learning")
        }
    }
}
