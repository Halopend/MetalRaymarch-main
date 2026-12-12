//
//  CoxeterMirrorTests.swift
//  ThresholdTests
//
//  Pins the third-mirror geometry the Coxeter space warp hands the GPU for
//  each kind of [p,q] group, and checks the hyperbolic (Poincaré-ball) fold
//  actually lands every sample in the fundamental domain. The CPU fold below
//  mirrors `warpCoxeterFold` in FractalCommon.h.
//

import Foundation
import simd
import Testing
@testable import Threshold

@Suite("Coxeter mirrors")
struct CoxeterMirrorTests {

    @Test("Spherical groups keep a plane through the origin")
    func sphericalIsPlane() {
        let m = coxeterMirrors(p: 5, q: 3)
        #expect(m.axisY > 0)
        // n2 is a unit normal at π/2 to n0 and π/q to n1.
        let n1 = SIMD3<Float>(m.p1, m.p2, 0)
        let n2 = SIMD3<Float>(0, m.axisX, m.axisY)
        #expect(abs(simd_length(n2) - 1) < 1e-5)
        #expect(abs(simd_dot(n1, n2) + cosf(.pi / 3)) < 1e-5)
    }

    @Test("Euclidean groups use the offset plane y = 1", arguments: [(4, 4), (3, 6), (6, 3)])
    func euclideanIsOffsetPlane(p: Int, q: Int) {
        let m = coxeterMirrors(p: Float(p), q: Float(q))
        #expect(m.axisY == 0)
        #expect(m.axisX == 1)
    }

    @Test("Hyperbolic groups get a sphere orthogonal to the unit ball at π/q to mirror 1",
          arguments: [(7, 3), (3, 7), (5, 4), (4, 5), (8, 8)])
    func hyperbolicSphere(p: Int, q: Int) {
        let m = coxeterMirrors(p: Float(p), q: Float(q))
        #expect(m.axisY < 0)
        let c = m.axisX
        let r = -m.axisY
        #expect(abs(c * c - (r * r + 1)) < 1e-4, "orthogonal to the unit sphere")
        #expect(abs(c * sinf(.pi / Float(p)) - r * cosf(.pi / Float(q))) < 1e-4, "angle π/q to mirror 1")
        #expect(c > r, "origin lies outside the mirror sphere, inside the fundamental domain")
    }

    @Test("Size scales the flat tile and the hyperbolic ball, not polyhedral groups")
    func sizeScales() {
        #expect(coxeterMirrors(p: 4, q: 4, size: 3).axisX == 3)
        let unit = coxeterMirrors(p: 7, q: 3)
        let big = coxeterMirrors(p: 7, q: 3, size: 2.5)
        #expect(abs(big.axisX - 2.5 * unit.axisX) < 1e-4)
        #expect(abs(big.axisY - 2.5 * unit.axisY) < 1e-4)
        #expect(coxeterMirrors(p: 5, q: 3, size: 4) == coxeterMirrors(p: 5, q: 3))
    }

    @Test("The hyperbolic fold puts points inside the ball into the fundamental domain")
    func hyperbolicFoldConverges() {
        let m = coxeterMirrors(p: 7, q: 3)
        let n0 = SIMD3<Float>(1, 0, 0)
        let n1 = SIMD3<Float>(m.p1, m.p2, 0)
        let centre = SIMD3<Float>(0, m.axisX, 0)
        let radius2 = m.axisY * m.axisY

        var generator = SystemRandomNumberGenerator()
        for _ in 0..<500 {
            // Random point inside a ball of radius 0.9 (well clear of the boundary).
            var p: SIMD3<Float>
            repeat {
                p = SIMD3(Float.random(in: -0.9...0.9, using: &generator),
                          Float.random(in: -0.9...0.9, using: &generator),
                          Float.random(in: -0.9...0.9, using: &generator))
            } while simd_length(p) > 0.9

            var q = p
            for _ in 0..<48 {
                var folded = false
                let d0 = simd_dot(q, n0); if d0 < 0 { q -= 2 * d0 * n0; folded = true }
                let d1 = simd_dot(q, n1); if d1 < 0 { q -= 2 * d1 * n1; folded = true }
                let rel = q - centre
                let dist2 = simd_dot(rel, rel)
                if dist2 < radius2 { q = centre + rel * (radius2 / dist2); folded = true }
                if !folded { break }
            }
            #expect(simd_dot(q, n0) >= -1e-4)
            #expect(simd_dot(q, n1) >= -1e-4)
            #expect(simd_length_squared(q - centre) >= radius2 * (1 - 1e-4))
            // Every mirror preserves the unit ball, so the fold stays inside it.
            #expect(simd_length(q) < 1)
        }
    }

    @Test("Honeycomb orders: {4,3,4} flat, {4,3,5} and friends hyperbolic, polytopes excluded")
    func honeycombOrders() {
        #expect(coxeterHoneycombOrders(p: 4, q: 3).first == 4)          // {4,3,3} is the tesseract
        #expect(coxeterHoneycombName(p: 4, q: 3, r: 4) == "Euclidean Honeycomb")
        #expect(coxeterHoneycombName(p: 4, q: 3, r: 5) == "Hyperbolic Honeycomb")
        #expect(coxeterHoneycombOrders(p: 5, q: 3).first == 4)          // {5,3,3} is the 120-cell
        #expect(coxeterHoneycombOrders(p: 3, q: 5).first == 3)          // {3,5,3}
        #expect(coxeterHoneycombOrders(p: 7, q: 3).isEmpty)             // cells must be polyhedra
        #expect(coxeterHoneycombMirrors(p: 4, q: 3, r: 0) == nil)
        // Rank 4 marks itself with a negative p2; rank 3 packs sin π/p > 0.
        #expect(coxeterHoneycombMirrors(p: 4, q: 3, r: 5)!.p2 < 0)
        #expect(coxeterMirrors(p: 4, q: 3).p2 > 0)
    }

    @Test("{4,3,5}: the sphere mirror is orthogonal to the ball, at π/5 to mirror 2, and folds into the domain")
    func honeycomb435() {
        let size: Float = 2
        let m = coxeterHoneycombMirrors(p: 4, q: 3, r: 5, size: size)!
        let n0 = SIMD3<Float>(1, 0, 0)
        let n1 = SIMD3<Float>(m.p1, sqrtf(1 - m.p1 * m.p1), 0)
        let n2 = SIMD3<Float>(0, m.p2, sqrtf(1 - m.p2 * m.p2))
        let centre = SIMD3<Float>(0, 0, m.axisX)
        let radius = m.axisY
        #expect(abs(simd_dot(n0, n1) + cosf(.pi / 4)) < 1e-5)
        #expect(abs(simd_dot(n1, n2) + cosf(.pi / 3)) < 1e-5)
        #expect(abs(simd_dot(n0, n2)) < 1e-6)
        #expect(abs(m.axisX * m.axisX - (radius * radius + size * size)) < 1e-3, "orthogonal to the ball")
        #expect(abs(simd_dot(n2, centre) - radius * cosf(.pi / 5)) < 1e-4, "angle π/5 to mirror 2")

        var generator = SystemRandomNumberGenerator()
        for _ in 0..<500 {
            var p: SIMD3<Float>
            repeat {
                p = SIMD3(Float.random(in: -1.6...1.6, using: &generator),
                          Float.random(in: -1.6...1.6, using: &generator),
                          Float.random(in: -1.6...1.6, using: &generator))
            } while simd_length(p) > 1.6
            var q = p
            for _ in 0..<64 {
                var folded = false
                let d0 = simd_dot(q, n0); if d0 < 0 { q -= 2 * d0 * n0; folded = true }
                let d1 = simd_dot(q, n1); if d1 < 0 { q -= 2 * d1 * n1; folded = true }
                let d2 = simd_dot(q, n2); if d2 < 0 { q -= 2 * d2 * n2; folded = true }
                let rel = q - centre
                let dist2 = simd_dot(rel, rel)
                if dist2 < radius * radius { q = centre + rel * (radius * radius / dist2); folded = true }
                if !folded { break }
            }
            #expect(simd_dot(q, n0) >= -1e-4)
            #expect(simd_dot(q, n1) >= -1e-4)
            #expect(simd_dot(q, n2) >= -1e-4)
            #expect(simd_length_squared(q - centre) >= radius * radius * (1 - 1e-3))
            #expect(simd_length(q) < size)
        }
    }
}
