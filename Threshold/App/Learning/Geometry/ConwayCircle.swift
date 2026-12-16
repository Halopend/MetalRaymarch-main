import Foundation
import simd

struct ConwayCircle {
    typealias Point = SIMD2<Double>
    static let initial = [Point(148, 115), Point(119, 182), Point(201, 182)]
    static let regular = [Point(160, 110), Point(160 - 25 * sqrt(3.0), 185), Point(160 + 25 * sqrt(3.0), 185)]

    let vertices: [Point]
    let lengths: [Double]
    let center: Point
    let inradius: Double
    let radius: Double

    // Keep the handles distinct and the entire construction in the 320-unit square.
    init?(_ points: [Point]) {
        guard points.count == 3 else { return nil }
        let sides = (0..<3).map { simd_distance(points[($0 + 1) % 3], points[($0 + 2) % 3]) }
        let perimeter = sides.reduce(0, +)
        let u = points[1] - points[0], v = points[2] - points[0]
        let area2 = abs(u.x * v.y - u.y * v.x)
        guard sides.allSatisfy({ $0 >= 46 }), area2 >= 30 * sides.max()! else { return nil }
        let i = (points[0] * sides[0] + points[1] * sides[1] + points[2] * sides[2]) / perimeter
        let r = area2 / perimeter
        let outer = hypot(r, perimeter / 2)
        guard max(abs(i.x - 160), abs(i.y - 160)) + outer <= 153 else { return nil }
        vertices = points
        lengths = sides
        center = i
        inradius = r
        radius = outer
    }

    func endpoints(at index: Int) -> [Point] {
        let vertex = vertices[index]
        return [1, 2].map { offset in
            let direction = simd_normalize(vertex - vertices[(index + offset) % 3])
            return vertex + lengths[index] * direction
        }
    }
}
