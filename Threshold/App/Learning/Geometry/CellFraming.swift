import Foundation
import simd

/// Pick one camera for the opening cell, then keep it fixed as the figure turns.
struct CellFraming: Sendable {
    let yaw: Double
    let tilt: Double

    init(points: [SIMD3<Double>], cell: [Int], edges: [(Int, Int)]) {
        let centre = cell.reduce(SIMD3<Double>.zero) { $0 + points[$1] } / Double(cell.count)
        var gaps: [SIMD3<Double>] = []
        var spans: [SIMD3<Double>] = []
        for (i, a) in cell.enumerated() {
            for b in cell.prefix(i) {
                gaps.append(points[a] - points[b])
                spans.append(simd_cross(points[a] - centre, points[b] - centre))
            }
        }
        let directions = edges.compactMap { a, b -> SIMD3<Double>? in
            let edge = points[a] - points[b]
            return simd_length_squared(edge) > 1e-12 ? simd_normalize(edge) : nil
        }

        // A Fibonacci spiral samples the hemisphere without favouring either
        // pole. Looking along the opposite direction gives the same spacing.
        var best = -1.0
        var angles = (0.0, 0.0)
        let samples = 96
        let goldenAngle = .pi * (3 - sqrt(5.0))
        for i in 0..<samples {
            let yaw = (Double(i) + 0.5) * goldenAngle
            let tilt = asin((Double(i) + 0.5) / Double(samples))
            let view = SIMD3(-sin(yaw) * cos(tilt), sin(tilt), cos(yaw) * cos(tilt))

            // |view × gap| is the distance between two projected markers.
            // Also reward the area spanned by the cell, so oblique cells
            // don't turn into lines, and avoid sighting along a mesh edge.
            var spacing = 4.0
            for gap in gaps {
                spacing = min(spacing, simd_length_squared(simd_cross(view, gap)))
            }
            let area = spans.reduce(0.0) { $0 + abs(simd_dot(view, $1)) }
            // The edge visibility factor is at most two. Skip the full mesh
            // when even that would leave this view behind the best so far.
            guard spacing * area * 2 > best else { continue }
            let alignment = directions.reduce(0.0) { max($0, abs(simd_dot(view, $1))) }
            let score = spacing * area * (2 - alignment)
            if score > best {
                best = score
                angles = (yaw, tilt)
            }
        }
        (yaw, tilt) = angles
    }
}
