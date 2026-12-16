import Foundation

/// Case names are independent of the displayed language. Declaration
/// order is the reading loop, while related links jump across the loop.
enum SymmetryTopic: CaseIterable {
    case symmetry, conway, building, simplexes, notation, angles, chambers, duals, cross, cells, cellChambers, tilings, coxeter
    case julia, menger, marching, lipschitz, normals

    var title: String {
        switch self {
        case .symmetry: String(localized: "Symmetry groups", table: "Learning")
        case .conway: String(localized: "Conway’s circle", table: "Learning")
        case .building: String(localized: "Building a simplex", table: "Learning")
        case .simplexes: String(localized: "Simplex groups", table: "Learning")
        case .notation: String(localized: "Group notation", table: "Learning")
        case .angles: String(localized: "Mirror angles", table: "Learning")
        case .chambers: String(localized: "Mirror chambers", table: "Learning")
        case .duals: String(localized: "Dual solids", table: "Learning")
        case .cross: String(localized: "Cross-polytopes", table: "Learning")
        case .cells: String(localized: "Cells in 4D and beyond", table: "Learning")
        case .cellChambers: String(localized: "Chambers inside cells", table: "Learning")
        case .tilings: String(localized: "Triangle tilings", table: "Learning")
        case .julia: String(localized: "Mandelbrot and Julia sets", table: "Learning")
        case .menger: String(localized: "Menger cross-sections", table: "Learning")
        case .marching: String(localized: "Ray marching", table: "Learning")
        case .lipschitz: String(localized: "Lipschitz scale", table: "Learning")
        case .normals: String(localized: "Normals and light", table: "Learning")
        case .coxeter: String(localized: "Coxeter folds", table: "Learning")
        }
    }

    var number: Int { Self.allCases.firstIndex(of: self)! + 1 }
    var previous: Self { Self.allCases[(number + Self.allCases.count - 2) % Self.allCases.count] }
    var next: Self { Self.allCases[number % Self.allCases.count] }

    var related: [Self] {
        switch self {
        case .symmetry: [.simplexes, .angles]
        case .conway: [.symmetry, .angles]
        case .building: [.simplexes, .cross]
        case .simplexes: [.cells, .chambers]
        case .notation: [.simplexes, .chambers]
        case .angles: [.symmetry, .tilings]
        case .chambers: [.simplexes, .coxeter]
        case .duals: [.chambers, .cross]
        case .cross: [.cells, .duals]
        case .cells: [.simplexes, .cross]
        case .cellChambers: [.cells, .chambers]
        case .tilings: [.angles, .coxeter]
        case .julia: [.menger, .lipschitz]
        case .menger: [.julia, .marching]
        case .marching: [.lipschitz, .normals]
        case .lipschitz: [.marching, .tilings]
        case .normals: [.marching, .angles]
        case .coxeter: [.chambers, .tilings]
        }
    }
}
