//
//  LinearWarpMatrixTests.swift
//  ThresholdTests
//
//  Parallelepiped, RGB Matrix and Tensor: the CPU matrices behind the GPU
//  operands, the Tensor's Amount fold in the packer, and the type-mask bits.
//

import Foundation
import simd
import Testing
@testable import Threshold

@Suite("Matrices & Tensors transforms")
struct LinearWarpMatrixTests {
    private func close(_ a: simd_float3x3, _ b: simd_float3x3, _ tolerance: Float = 1e-5) -> Bool {
        (0..<3).allSatisfy { simd_distance(a[$0], b[$0]) < tolerance }
    }

    private func firstPacked(_ op: SpaceWarpOpValue) -> SpaceWarpOp {
        let stack = cSpaceWarpStack(from: [op])
        return withUnsafePointer(to: stack.ops) { tuplePtr in
            tuplePtr.withMemoryRebound(to: SpaceWarpOp.self, capacity: Int(kMaxSpaceWarpOps)) { $0[0] }
        }
    }

    @Test("Parallelepiped packs the inverse of its shear")
    func parallelepipedInverse() throws {
        let op = warpOp(.parallelepiped, axis: SIMD3(25, -10, 15))
        let inverse = try #require(LinearWarpMatrix.matrix(for: op))
        let t = SIMD3<Float>(tanf(op.axis.x * .pi / 180), tanf(op.axis.y * .pi / 180), tanf(op.axis.z * .pi / 180))
        let shear = simd_float3x3(rows: [SIMD3(1, t.x, t.y), SIMD3(0, 1, t.z), SIMD3(0, 0, 1)])
        #expect(close(shear * inverse, matrix_identity_float3x3))
        let packed = firstPacked(op)
        #expect(packed.p1 == 0) // Cell Size 0 leaves the repeat off.
        #expect(abs(packed.axisX - inverse[1][0]) < 1e-6)
        #expect(abs(packed.axisY - inverse[2][0]) < 1e-6)
        #expect(abs(packed.axisZ - inverse[2][1]) < 1e-6)
    }

    @Test("RGB Matrix turns about the grey diagonal and scales by its gains")
    func rgbMatrix() throws {
        var op = warpOp(.rgbMatrix, p1: 0, p2: 1, axis: SIMD3(1, 1, 1))
        #expect(close(try #require(LinearWarpMatrix.matrix(for: op)), matrix_identity_float3x3))
        op.p1 = 120 // A third of a turn cycles X → Y → Z.
        let turn = try #require(LinearWarpMatrix.matrix(for: op))
        #expect(simd_distance(turn * SIMD3(1, 0, 0), SIMD3(0, 1, 0)) < 1e-5)
        let grey = SIMD3<Float>(1, 1, 1)
        op.axis = SIMD3(2, 1, 0.5)
        op.p2 = 0 // Zero saturation keeps only the grey part, then applies the gains.
        let flat = try #require(LinearWarpMatrix.matrix(for: op))
        #expect(simd_distance(flat * SIMD3(3, 0, 0), grey * SIMD3(2, 1, 0.5)) < 1e-5)
    }

    @Test("Tensor is symmetric with the chosen principal stretches, and Amount blends it with identity")
    func tensor() throws {
        let op = warpOp(.tensor, strength: 0.25, p1: 30, p2: 20, axis: SIMD3(1.6, 1, 0.6))
        let m = try #require(LinearWarpMatrix.matrix(for: op))
        #expect(close(m, m.transpose))
        #expect(abs(m.determinant - 1.6 * 0.6) < 1e-4)
        #expect(abs((m[0][0] + m[1][1] + m[2][2]) - 3.2) < 1e-4)
        let packed = firstPacked(op)
        let blended = 0.75 * matrix_identity_float3x3 + 0.25 * m
        #expect(abs(packed.axisX - blended[0][0]) < 1e-5)
        #expect(abs(packed.axisY - blended[1][1]) < 1e-5)
        #expect(abs(packed.axisZ - blended[2][2]) < 1e-5)
        #expect(abs(packed.strength - blended[1][0]) < 1e-5)
        #expect(abs(packed.p1 - blended[2][0]) < 1e-5)
        #expect(abs(packed.p2 - blended[2][1]) < 1e-5)
    }

    @Test("Every kind has its own type-mask bit, below the group bit")
    func typeMaskBits() {
        for kind in SpaceWarpKind.allCases {
            #expect(kind.rawValue >= 0 && kind.rawValue < kSpaceWarpTypeMaskGroupBit)
        }
        var grouped = warpGroup([warpOp(.tensor), warpOp(.rgbMatrix)], iterations: 2)
        grouped.append(warpOp(.parallelepiped))
        let mask = spaceWarpTypeMask(grouped)
        // Int32, not Int: the group bit is the sign bit, so an Int literal would be +2³¹.
        let expected: Int32 = (1 << 30) | (1 << 29) | (1 << 28) | (1 << kSpaceWarpTypeMaskGroupBit)
        #expect(mask == expected)
        #expect(spaceWarpTypeMask(packed: cSpaceWarpStack(from: grouped)) == mask)
    }
}
