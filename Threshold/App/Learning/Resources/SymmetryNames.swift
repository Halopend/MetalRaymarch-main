import Foundation

extension SolidSymmetryGroup {
    var familyName: String {
        switch self {
        case .tetrahedral: String(localized: "Tetrahedral group", table: "Learning")
        case .octahedral: String(localized: "Octahedral group", table: "Learning")
        case .icosahedral: String(localized: "Icosahedral group", table: "Learning")
        }
    }
}

extension RegularSimplex {
    var name: String {
        switch self {
        case .point: String(localized: "Point", table: "Learning")
        case .segment: String(localized: "Segment", table: "Learning", comment: "A line segment with two ends.")
        case .triangle: String(localized: "Triangle", table: "Learning")
        case .tetrahedron: PlatonicSolid.tetrahedron.name
        case .fiveCell: String(localized: "5-cell", table: "Learning", comment: "The regular simplex in four dimensions.")
        }
    }
}

extension TriangleMotion {
    var title: String {
        switch self {
        case .identity: String(localized: "Start", table: "Learning", comment: "Show the triangle before any move.")
        case .turn: "120°"
        case .twice: "240°"
        case .flipA: String(localized: "Flip A", table: "Learning", comment: "Reflect the triangle through the axis containing corner A.")
        case .flipB: String(localized: "Flip B", table: "Learning")
        case .flipC: String(localized: "Flip C", table: "Learning")
        }
    }
}
