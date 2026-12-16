import simd

/// Surface nets for the library's bounded distance field. Each mixed cell gets
/// one vertex at the mean of its edge crossings. Each crossing joins the four
/// neighbouring cells, including those on the inside of a hollow shape.
struct SpatialSurface {
    typealias V = SIMD3<Float>
    enum Part: Int { case rear, front, section }
    struct Face {
        let indices: SIMD4<Int32>
        let part: Part
    }
    private(set) var vertices: [V] = []
    private(set) var faces: [Face] = []
    private(set) var radius: Float = 0

    /// Both halves share the same vertices. A second version of just the
    /// middle slab closes the rear half at Z=0 when the front is hidden.
    init(samples: [Float], side: Int, level: Float, faceBudget: Int = 48_000) throws {
        guard side >= 3, side <= 129, side % 2 == 1, samples.count == side * side * side,
              level.isFinite, faceBudget > 0 else { return }
        var step = 1
        while true {
            let n = (side - 1) / step
            guard n >= 2, n % 2 == 0 else { return }
            if try extract(samples, side: side, step: step, level: level, faceBudget: faceBudget) {
                radius = sqrt(vertices.reduce(Float.zero) { max($0, simd_length_squared($1)) })
                return
            }
            // A dense repeat can exceed the mesh budget. Resample the entire
            // grid more coarsely rather than leaving half a model missing.
            vertices.removeAll(keepingCapacity: true)
            faces.removeAll(keepingCapacity: true)
            step *= 2
        }
    }

    private mutating func extract(_ field: [Float], side: Int, step: Int,
                                  level: Float, faceBudget: Int) throws -> Bool {
        let n = (side - 1) / step
        let half = n / 2
        let dx = step, dy = side * step, dz = side * side * step
        // Bits 0, 1 and 2 of a corner index indicate positive X, Y and Z.
        let offsets = [0,dx,dy,dx+dy,dz,dz+dx,dz+dy,dz+dx+dy]
        let corners: [V] = (0..<8).map { V(Float($0 & 1), Float(($0 >> 1) & 1), Float($0 >> 2)) }
        let strides = [1, n, n*n]
        var nodes = [Int32](repeating: -1, count: n*n*n)
        for slab in 0...n {
            try Task.checkCancellation()
            // Visit the central slab twice. The cut version shares its back
            // neighbours with the full surface. The uncut pass then replaces
            // those temporary indices before continuing to the front.
            let section = slab == half
            let z = slab > half ? slab - 1 : slab
            let part: Part = section ? .section : (z < half ? .rear : .front)
            for y in 0..<n {
                for x in 0..<n {
                    let sample = x*dx + y*dy + z*dz
                    let cell = x + n*(y + n*z)
                    var mask = 0
                    nodes[cell] = -1
                    for i in 0..<(section ? 4 : 8) {
                        let value = field[sample + offsets[i]]
                        if !value.isFinite { mask = 0; break }
                        if value < level { mask |= 1 << i }
                    }
                    guard mask != 0, mask != 255 else { continue }

                    var sum = V.zero
                    var count: Float = 0
                    for axis in 0..<3 {
                        let bit = 1 << axis
                        for i in 0..<8 where i & bit == 0 {
                            let j = i | bit
                            guard (mask >> i) & 1 != (mask >> j) & 1 else { continue }
                            var p = corners[i]
                            if !(section && axis == 2) {
                                let a = field[sample + offsets[i]], b = field[sample + offsets[j]]
                                p[axis] = (level - a) / (b - a)
                            }
                            sum += p
                            count += 1
                        }
                    }
                    nodes[cell] = Int32(vertices.count)
                    vertices.append(V(Float(x-half), Float(y-half), Float(z-half)) + sum/count)

                    // Emit once at each edge's lowest lattice coordinate.
                    // Cyclic axis order gives outward winding on both walls.
                    let xyz = SIMD3(x, y, z)
                    for axis in 0..<3 where mask & 1 != (mask >> (1 << axis)) & 1 {
                        let u = (axis+1)%3, v = (axis+2)%3
                        guard xyz[u] > 0, xyz[v] > 0 else { continue }
                        let a = nodes[cell], b = nodes[cell - strides[u]]
                        let c = nodes[cell - strides[u] - strides[v]], d = nodes[cell - strides[v]]
                        guard b >= 0, c >= 0, d >= 0 else { continue }
                        let indices = mask & 1 == 1 ? SIMD4(a,b,c,d) : SIMD4(a,d,c,b)
                        guard faces.count < faceBudget else { return false }
                        faces.append(Face(indices: indices, part: part))
                    }
                }
            }
        }
        return true
    }
}
