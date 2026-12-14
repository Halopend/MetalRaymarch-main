import simd

/// A mirror chamber cuts a regular face in a right triangle. Walking the
/// perimeter alternates vertices and edge midpoints, so consecutive triangles
/// are mirror images sharing one of the lines from the centre.
struct ChamberFace {
    typealias V = SIMD3<Double>
    let centre: V
    let perimeter: [V]

    init(_ corners: [V]) {
        centre = corners.reduce(.zero, +) / Double(corners.count)
        perimeter = corners.indices.flatMap { i in
            let next = corners[(i + 1) % corners.count]
            return [corners[i], (corners[i] + next) / 2]
        }
    }

    func triangle(_ i: Int) -> [V] {
        [centre, perimeter[i], perimeter[(i + 1) % perimeter.count]]
    }
}
