import simd

/// Keep each face index as the index of its new vertex, even for the
/// tetrahedron, whose dual points in the opposite direction.
struct DualConstruction {
    let original: [SIMD3<Double>]
    let centres: [SIMD3<Double>]
    let vertices: [SIMD3<Double>]
    let faces: [[Int]]

    init(_ mesh: PlatonicSolid.Mesh) {
        let points = mesh.posed(rest: 0)
        let centres = mesh.faces.map { face in
            face.reduce(SIMD3<Double>.zero) { $0 + points[$1] } / Double(face.count)
        }
        original = points
        self.centres = centres
        vertices = centres.map { simd_normalize($0) }
        // Walk around each original corner. Consecutive faces share the
        // edge between them and therefore give one edge of the dual.
        faces = points.indices.map { index in
            let incident = mesh.faces.indices.filter { mesh.faces[$0].contains(index) }
            let axis = points[index]
            let y = simd_normalize(simd_cross(axis, centres[incident[0]]))
            let x = simd_cross(y, axis)
            func angle(_ i: Int) -> Double {
                atan2(simd_dot(centres[i], y), simd_dot(centres[i], x))
            }
            return incident.sorted { angle($0) < angle($1) }
        }
    }
}
