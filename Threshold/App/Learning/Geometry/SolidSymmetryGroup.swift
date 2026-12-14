/// Full reflection groups of the regular solids, including all flips.
/// The rank counts the walls of a single chamber. Other mirrors are
/// obtained by reflecting those walls, so the two counts differ.
enum SolidSymmetryGroup: String, CaseIterable {
    case tetrahedral = "A₃", octahedral = "B₃", icosahedral = "H₃"

    var symbol: String { rawValue }
    var mirrorPlanes: Int {
        switch self {
        case .tetrahedral: RegularSimplex.tetrahedron.mirrorPlanes
        case .octahedral: 9
        case .icosahedral: 15
        }
    }
}

extension PlatonicSolid {
    var group: SolidSymmetryGroup {
        switch self {
        case .tetrahedron: .tetrahedral
        case .cube, .octahedron: .octahedral
        case .icosahedron, .dodecahedron: .icosahedral
        }
    }

    var reflectionGroup: String { group.symbol }
    var symbol: String { "{\(p),\(q)}" }
    var chamberCount: Int { faceCount * 2 * p }
}
