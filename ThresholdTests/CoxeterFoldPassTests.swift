//
//  CoxeterFoldPassTests.swift
//  ThresholdTests
//
//  The spherical Coxeter fold runs a fixed number of three-mirror passes with
//  no early exit (`coxeterSphericalPasses` in FractalCommon.h). Too few passes
//  would leave points outside the chamber and break the symmetry. The count
//  depends only on the starting chamber, so folding enough random points
//  reaches every chamber and gives the true worst case.
//

import Foundation
import Testing
import simd
@testable import Threshold

@Suite("Coxeter fold pass counts")
struct CoxeterFoldPassTests {

    /// The shader's mirrors for a spherical group: n0 = x, n1 = (p1, p2, 0),
    /// n2 = (0, axisX, axisY).
    private func normals(_ m: CoxeterMirrorData) -> [SIMD3<Float>] {
        [SIMD3(1, 0, 0), SIMD3(m.p1, m.p2, 0), SIMD3(0, m.axisX, m.axisY)]
    }

    /// Passes that still move the point, folding until nothing moves.
    private func passesNeeded(_ start: SIMD3<Float>, _ n: [SIMD3<Float>]) -> Int {
        var q = start
        for pass in 0..<64 {
            var moved = false
            for mirror in n {
                let d = simd_dot(q, mirror)
                if d < 0 { q -= 2 * d * mirror; moved = true }
            }
            if !moved { return pass }
        }
        return 64
    }

    private var sphericalGroups: [(Int, Int)] {
        (2...8).flatMap { p in (2...8).map { q in (p, q) } }
            .filter { (group: (Int, Int)) -> Bool in
                let inverseP: Float = 1 / Float(group.0)
                let inverseQ: Float = 1 / Float(group.1)
                return inverseP + inverseQ > 0.5 + 1e-4
            }
    }

    @Test func fixedCountReachesTheChamberForEveryGroup() {
        var generator = SystemRandomNumberGenerator()
        for (p, q) in sphericalGroups {
            let mirrors = coxeterMirrors(p: Float(p), q: Float(q))
            let n = normals(mirrors)
            var worst = 0
            for _ in 0..<20_000 {
                let point = SIMD3<Float>(
                    Float.random(in: -1...1, using: &generator),
                    Float.random(in: -1...1, using: &generator),
                    Float.random(in: -1...1, using: &generator))
                worst = max(worst, passesNeeded(point, n))
            }
            #expect(coxeterSphericalPasses(mirrors) >= worst, "{\(p),\(q)} needs \(worst) passes")
        }
    }

    @Test func knownGroups() {
        #expect(coxeterSphericalPasses(coxeterMirrors(p: 3, q: 3)) == 3)
        #expect(coxeterSphericalPasses(coxeterMirrors(p: 4, q: 3)) == 3)
        #expect(coxeterSphericalPasses(coxeterMirrors(p: 5, q: 3)) == 5)
        #expect(coxeterSphericalPasses(coxeterMirrors(p: 3, q: 5)) == 5)
        // Dihedral × mirror: ⌈m / 2⌉.
        #expect(coxeterSphericalPasses(coxeterMirrors(p: 2, q: 2)) == 1)
        #expect(coxeterSphericalPasses(coxeterMirrors(p: 6, q: 2)) == 3)
        #expect(coxeterSphericalPasses(coxeterMirrors(p: 2, q: 8)) == 4)
    }
}
