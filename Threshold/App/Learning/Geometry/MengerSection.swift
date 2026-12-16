import simd

/// The classical finite construction, in a unit bounding sphere. Both views
/// share the polygons where the section plane cuts the retained cubes.
struct MengerSection: Sendable {
    typealias V = SIMD3<Float>

    enum Plane: Sendable {
        case diagonal, horizontal

        var normal: V { self == .horizontal ? [0, 1, 0] : simd_normalize(V(repeating: 1)) }
        var right: V { self == .horizontal ? [1, 0, 0] : simd_normalize(V(1, 0, -1)) }
    }

    struct Face: Sendable {
        let vertices: [V]
        let normal: V
        let center: V  // Parent cube, for back-to-front drawing on flat screens.
        let isCut: Bool
    }

    let cubeCount: Int
    let faces: [Face]
    let plane: Plane
    let distance: Float

    private static let halfWidth: Float = 1 / sqrt(3)
    private static let axes: [V] = [[1, 0, 0], [0, 1, 0], [0, 0, 1]]
    // Vertex bits encode the positive X, Y, Z ends of a cube edge.
    private static let sides = [[0, 4, 6, 2], [1, 3, 7, 5], [0, 1, 5, 4],
                                [2, 6, 7, 3], [0, 2, 3, 1], [4, 5, 7, 6]]

    /// Five-percent detents avoid coincident faces. A grid boundary in
    /// these coordinates has an odd denominator (a power of three).
    init(level: Int, plane: Plane, offset: Int) {
        precondition((1...3).contains(level) && (-90...90).contains(offset) && offset.isMultiple(of: 5))
        self.plane = plane
        let normal = plane.normal
        let right = plane.right, up = simd_cross(normal, right)
        let distance = Float(offset) / 100 * (plane == .diagonal ? 1 : Self.halfWidth)
        self.distance = distance
        let grid = Self.grids[level - 1]
        cubeCount = grid.count
        var faces = [Face]()
        for cube in grid {
            let points = cube.points
            // Both normal choices have nonnegative coordinates, so these
            // corners give the minimum and maximum over the whole cube.
            if simd_dot(points[0], normal) > distance { continue }
            let crosses = simd_dot(points[7], normal) > distance
            let center = (points[0] + points[7]) * 0.5
            let heights = crosses ? points.map { simd_dot($0, normal) - distance } : []
            var cap = [V]()
            for (side, corners) in Self.sides.enumerated() {
                let exposed = cube.exposed & (1 << side) != 0
                if !crosses && !exposed { continue }
                var polygon = [V]()
                if crosses {
                    // Each edge occurs twice in opposite directions. Collect
                    // the exiting intersection once, even on internal faces.
                    var a = corners[3]
                    for b in corners {
                        if (heights[a] < 0) != (heights[b] < 0) {
                            let t = heights[a] / (heights[a] - heights[b])
                            let p = points[a] + (points[b] - points[a]) * t
                            if heights[a] < 0 { cap.append(p) }
                            if exposed { polygon.append(p) }
                        }
                        if exposed && heights[b] < 0 { polygon.append(points[b]) }
                        a = b
                    }
                } else {
                    polygon = corners.map { points[$0] }
                }
                if polygon.count >= 3 {
                    let axis = Self.axes[side / 2]
                    faces.append(Face(vertices: polygon, normal: side.isMultiple(of: 2) ? -axis : axis,
                                      center: center, isCut: false))
                }
            }
            if cap.count >= 3 {
                let middle = cap.reduce(V.zero, +) / Float(cap.count)
                func angle(_ p: V) -> Float {
                    atan2(simd_dot(p - middle, up), simd_dot(p - middle, right))
                }
                cap.sort { angle($0) < angle($1) }
                faces.append(Face(vertices: cap, normal: normal, center: center, isCut: true))
            }
        }
        self.faces = faces
    }

    private struct Cube: Sendable {
        let points: [V]
        let exposed: UInt8
    }

    /// Cache the lattice and suppress internal walls before any plane moves.
    private static let grids: [[Cube]] = [3, 9, 27].map { n in
        let stride = n + 2
        let steps = [-1, 1, -stride, stride, -stride * stride, stride * stride]
        var filled = Array(repeating: false, count: stride * stride * stride)
        func fill(_ x: Int, _ y: Int, _ z: Int, _ size: Int) {
            if size == 1 {
                filled[x + stride * (y + stride * z)] = true
                return
            }
            let child = size / 3
            for i in 0..<3 {
                for j in 0..<3 {
                    for k in 0..<3 {
                        // Keep the eight corners and twelve edge centers.
                        let centers = (i == 1 ? 1 : 0) + (j == 1 ? 1 : 0) + (k == 1 ? 1 : 0)
                        if centers < 2 { fill(x + i * child, y + j * child, z + k * child, child) }
                    }
                }
            }
        }
        fill(1, 1, 1, n)
        let ticks = (0...n).map { (Float($0) * 2 / Float(n) - 1) * halfWidth }
        var cubes = [Cube]()
        for i in filled.indices where filled[i] {
            var mask: UInt8 = 0
            for j in steps.indices where !filled[i + steps[j]] { mask |= 1 << j }
            let x = i % stride - 1, y = (i / stride) % stride - 1, z = i / (stride * stride) - 1
            var points = [V]()
            for k in 0..<8 {
                points.append(V(ticks[x + (k & 1)], ticks[y + ((k >> 1) & 1)], ticks[z + (k >> 2)]))
            }
            cubes.append(Cube(points: points, exposed: mask))
        }
        return cubes
    }
}
