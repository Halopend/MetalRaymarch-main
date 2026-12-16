import simd

/// Every family spans a full square of parallel lines. The offset on the
/// two transverse axes distinguishes depth changes from a deformation of
/// a single sheet. Keep sampling independent from the viewing angle.
enum SpatialLattice {
    static let linesPerSide = 5
    static let linesPerFamily = linesPerSide * linesPerSide
    static let samples = 49

    static func points(radius: Float) -> [SIMD3<Float>] {
        var result: [SIMD3<Float>] = []
        result.reserveCapacity(3 * linesPerFamily * samples)
        for axis in 0..<3 {
            for j in 0..<linesPerSide {
                for i in 0..<linesPerSide {
                    var p = SIMD3<Float>.zero
                    p[(axis+1)%3] = radius * (2 * Float(i) / Float(linesPerSide-1) - 1)
                    p[(axis+2)%3] = radius * (2 * Float(j) / Float(linesPerSide-1) - 1)
                    for sample in 0..<samples {
                        p[axis] = radius * (2 * Float(sample) / Float(samples-1) - 1)
                        result.append(p)
                    }
                }
            }
        }
        return result
    }

    static func family(at index: Int) -> Int { index / (samples * linesPerFamily) }
}
