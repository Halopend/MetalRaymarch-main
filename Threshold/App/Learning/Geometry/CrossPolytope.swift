import Foundation
import simd

/// Place vertices in pairs along perpendicular axes, +X, −X, +Y, −Y, …
/// A boundary facet takes exactly one vertex from every pair.
enum CrossPolytope: Int, CaseIterable {
    case square = 2, octahedron, sixteenCell

    var symbol: String {
        switch self {
        case .square: "{4}"
        case .octahedron: "{3,4}"
        case .sixteenCell: "{3,3,4}"
        }
    }

    var vertexCount: Int { 2 * rawValue }
    var facetCount: Int { 1 << rawValue }

    static let axes = ["X", "Y", "Z", "W"]

    static func endpoint(_ i: Int) -> String {
        (i.isMultiple(of: 2) ? "+" : "−") + axes[i / 2]
    }

    func facet(_ index: Int) -> [Int] {
        (0..<rawValue).map { 2 * $0 + ((index >> $0) & 1) }
    }

    var edges: [(Int, Int)] {
        var result: [(Int, Int)] = []
        for a in 0..<vertexCount {
            for b in (a + 1)..<vertexCount where a / 2 != b / 2 {
                result.append((a, b))
            }
        }
        return result
    }

    /// Orthographic projections. Each pair of screen coordinates is a
    /// column of a matrix with two orthonormal rows. In 4D the axes project
    /// at 45° intervals to keep all eight vertices distinct.
    var projectedVertices: [SIMD2<Double>] {
        let axes: [SIMD2<Double>]
        switch self {
        case .square:
            axes = [[1, 0], [0, 1]]
        case .octahedron:
            let turn = 0.59, tilt = 0.54
            axes = [[cos(turn), -sin(turn) * sin(tilt)], [0, cos(tilt)],
                    [-sin(turn), -cos(turn) * sin(tilt)]]
        case .sixteenCell:
            let s = sqrt(0.5)
            axes = [[s, 0], [0, s], [-0.5, -0.5], [-0.5, 0.5]]
        }
        return axes.flatMap { [$0, -$0] }
    }
}
