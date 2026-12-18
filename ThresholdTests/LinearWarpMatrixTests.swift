//
//  LinearWarpMatrixTests.swift
//  ThresholdTests
//
//  Parallelepiped, RGB Matrix and Tensor: the typed 3×3 matrix, how it is
//  packed for the GPU, how it is saved, and the type-mask bits.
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

    @Test("Each linear-map kind starts from its default matrix and packs it with Amount")
    func defaults() {
        for kind in [SpaceWarpKind.parallelepiped, .rgbMatrix, .tensor] {
            let spec = kind.descriptor.matrix!
            let op = SpaceWarpOpValue(kind: kind)
            #expect(op.matrix == spec.defaultValue)
            let packed = firstPacked(op)
            #expect(packed.strength == op.strength)
            #expect(close(packed.matrix, LinearWarpMatrix.gpuMatrix(kind, typed: spec.defaultValue)))
        }
        #expect(SpaceWarpOpValue(kind: .twist).matrix == matrix_identity_float3x3)
        #expect(firstPacked(warpOp(.twist)).matrix == simd_float3x3())
    }

    @Test("Parallelepiped packs the inverse of its typed edges, and a flat cell packs identity")
    func parallelepiped() {
        var op = SpaceWarpOpValue(kind: .parallelepiped)
        let edges = simd_float3x3(rows: [SIMD3(2, 0.5, 0), SIMD3(0, 1, -0.4), SIMD3(0.3, 0, 1)])
        op.matrix = edges
        op.p1 = 1.5
        let packed = firstPacked(op)
        #expect(close(edges * packed.matrix, matrix_identity_float3x3))
        #expect(packed.p1 == 1.5)
        op.matrix = simd_float3x3(rows: [SIMD3(1, 1, 0), SIMD3(1, 1, 0), SIMD3(0, 0, 1)])
        #expect(firstPacked(op).matrix == matrix_identity_float3x3)
    }

    @Test("RGB Matrix packs the typed matrix; Tensor packs its symmetric part")
    func rgbAndTensor() {
        let typed = simd_float3x3(rows: [SIMD3(0.2, 1, 0), SIMD3(0, 0.5, 2), SIMD3(1, 0, 0.1)])
        var rgb = SpaceWarpOpValue(kind: .rgbMatrix)
        rgb.matrix = typed
        #expect(firstPacked(rgb).matrix == typed)
        var tensor = SpaceWarpOpValue(kind: .tensor)
        tensor.matrix = typed
        let packed = firstPacked(tensor).matrix
        #expect(close(packed, 0.5 * (typed + typed.transpose)))
        #expect(close(packed, packed.transpose))
    }

    @Test("Only an edited matrix is saved, and it round-trips")
    func codable() throws {
        var op = SpaceWarpOpValue(kind: .rgbMatrix)
        let untouched = try JSONSerialization.jsonObject(with: JSONEncoder().encode(op)) as? [String: Any]
        #expect(untouched?["matrix"] == nil)
        let row = SIMD3<Float>(0.3, 0.59, 0.11)
        op.matrix = simd_float3x3(rows: [row, row, row])
        let decoded = try JSONDecoder().decode(SpaceWarpOpValue.self, from: JSONEncoder().encode(op))
        #expect(decoded.matrix == op.matrix)
        #expect(decoded == op)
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
