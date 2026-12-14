import Foundation

/// Case names are independent of the displayed language. Declaration
/// order is the reading loop, while related links jump across the loop.
enum SymmetryTopic: CaseIterable {
    case symmetry, building, simplexes, notation, angles, chambers, duals, cross, tilings, coxeter

    var title: String {
        switch self {
        case .symmetry: String(localized: "Symmetry groups", table: "Learning")
        case .building: String(localized: "Building a simplex", table: "Learning")
        case .simplexes: String(localized: "Simplex groups", table: "Learning")
        case .notation: String(localized: "Group notation", table: "Learning")
        case .angles: String(localized: "Mirror angles", table: "Learning")
        case .chambers: String(localized: "Mirror chambers", table: "Learning")
        case .duals: String(localized: "Dual solids", table: "Learning")
        case .cross: String(localized: "Cross-polytopes", table: "Learning")
        case .tilings: String(localized: "Triangle tilings", table: "Learning")
        case .coxeter: String(localized: "Coxeter folds", table: "Learning")
        }
    }

    var number: Int { Self.allCases.firstIndex(of: self)! + 1 }
    var previous: Self { Self.allCases[(number + Self.allCases.count - 2) % Self.allCases.count] }
    var next: Self { Self.allCases[number % Self.allCases.count] }

    var related: [Self] {
        switch self {
        case .symmetry: [.simplexes, .angles]
        case .building: [.simplexes, .cross]
        case .simplexes: [.symmetry, .chambers]
        case .notation: [.simplexes, .chambers]
        case .angles: [.symmetry, .tilings]
        case .chambers: [.simplexes, .coxeter]
        case .duals: [.chambers, .cross]
        case .cross: [.building, .duals]
        case .tilings: [.angles, .coxeter]
        case .coxeter: [.chambers, .tilings]
        }
    }
}
