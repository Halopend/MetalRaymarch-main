import Foundation
import simd
import Testing
@testable import Threshold

@Suite("Vision Pro head-anchored Kaleidoscope")
struct HeadKaleidoscopeFoldTests {
    // CPU copies of warpTranslate / warpKaleido (FractalCommon.h).
    private static func apply(_ op: SpaceWarpOp, _ p: SIMD3<Float>) -> SIMD3<Float> {
        let t = min(max(op.strength, 0), 1)
        let axis = SIMD3(op.axisX, op.axisY, op.axisZ)
        switch op.type {
        case SpaceWarpKind.translate.rawValue:
            return p + axis * t
        case SpaceWarpKind.kaleidoscope.rawValue:
            let seg = op.p1
            let tilted = axis.y < 0.999999
            func align(_ p: SIMD3<Float>, inverse: Bool) -> SIMD3<Float> {
                var v = SIMD3<Float>(-axis.z, 0, axis.x)
                if inverse { v = -v }
                let vp = simd_cross(v, p)
                return p + vp + simd_cross(v, vp) / (1 + axis.y)
            }
            let q = tilted ? align(p, inverse: false) : p
            var ang = (q.x == 0 && q.z == 0) ? 0 : atan2(q.z, q.x)
            let rotation = op.p2
            if rotation != 0 {
                ang -= rotation
                ang -= 2 * .pi * (ang / (2 * .pi)).rounded()
            }
            let len = simd_length(SIMD2(q.x, q.z))
            let phase = fmodf(abs(ang) + seg, 4 * seg)
            let a = seg - abs(phase - 2 * seg) + rotation
            var folded = SIMD3(cos(a) * len, q.y, sin(a) * len)
            if tilted { folded = align(folded, inverse: true) }
            return p + (folded - p) * t
        default:
            Issue.record("unexpected op \(op.type)")
            return p
        }
    }

    private static func fold(_ ops: [SpaceWarpOp], _ p: SIMD3<Float>) -> SIMD3<Float> {
        ops.reduce(p) { apply($1, $0) }
    }

    private static func settings(segments: Float = 6, rotation: Float = 0, amount: Float = 1) -> CustomFilterSettings {
        var settings = CustomFilterSettings(effect: BundledFilterEffects.kaleidoscope, amount: amount)
        settings.setValue(segments, at: 0)
        settings.setValue(rotation, at: 1)
        return settings
    }

    /// A point `distance` along the axis and `radius` off it, at `degrees`
    /// measured from the head's right toward its down, as the 2D filter does.
    private static func point(_ head: HeadKaleidoscopeFold.Head, degrees: Float,
                              radius: Float = 0.7, distance: Float = 2) -> SIMD3<Float> {
        let axis = simd_normalize(head.axis)
        let (right, down) = HeadKaleidoscopeFold.screenBasis(head, axis: axis)
        let angle = degrees * .pi / 180
        return head.centre + axis * distance + radius * (cos(angle) * right + sin(angle) * down)
    }

    private static let heads: [HeadKaleidoscopeFold.Head] = [
        .init(centre: SIMD3(1, 2, 3), axis: SIMD3(0, 0, -1), up: SIMD3(0, 1, 0), right: SIMD3(1, 0, 0)),
        // Looking down and to the side: the axis is flipped for the shader.
        .init(centre: SIMD3(-0.5, 0.2, 4), axis: simd_normalize(SIMD3(0.3, -0.7, -0.6)),
              up: SIMD3(0, 1, 0), right: simd_normalize(SIMD3(1, 0, -0.5))),
        // Looking straight up.
        .init(centre: SIMD3(0, 0, 0), axis: SIMD3(0, 1, 0), up: SIMD3(0, 0, 1), right: SIMD3(1, 0, 0)),
    ]

    @Test("Keeps the 2D filter's half wedge and mirrors the rest into it", arguments: 0..<3)
    func mirrorsLikeTheFilter(headIndex: Int) {
        let head = Self.heads[headIndex]
        let ops = HeadKaleidoscopeFold.ops(Self.settings(), head: head, time: 0)
        // Six segments: the kept half wedge is 0°...30° from right toward down.
        for (degrees, expected) in [(10, 10), (25, 25), (-10, 10), (50, 10), (70, 10), (190, 10), (-100, 20)] as [(Float, Float)] {
            let folded = Self.fold(ops, Self.point(head, degrees: Float(degrees)))
            let want = Self.point(head, degrees: expected)
            #expect(simd_distance(folded, want) < 1e-3, "head \(headIndex): \(degrees)° → expected \(expected)°")
        }
    }

    @Test("Folds like the filter for every segment count", arguments: 3...12)
    func everySegmentCount(segments: Int) {
        let half = 180 / Float(segments)
        for (index, head) in Self.heads.enumerated() {
            let ops = HeadKaleidoscopeFold.ops(Self.settings(segments: Float(segments)), head: head, time: 0)
            for degrees in stride(from: Float(-179), through: 179, by: 7) {
                var expected = (degrees + 360).truncatingRemainder(dividingBy: 2 * half)
                if expected > half { expected = 2 * half - expected }
                let folded = Self.fold(ops, Self.point(head, degrees: degrees))
                #expect(simd_distance(folded, Self.point(head, degrees: expected)) < 2e-3,
                        "\(segments) segments, head \(index): \(degrees)°")
            }
        }
    }

    @Test("Rotation turns the kept wedge toward screen down")
    func rotationFollowsTheFilter() {
        let head = Self.heads[1]
        let ops = HeadKaleidoscopeFold.ops(Self.settings(rotation: 40), head: head, time: 0)
        let kept = Self.point(head, degrees: 55)
        #expect(simd_distance(Self.fold(ops, kept), kept) < 1e-3)
        let mirrored = Self.fold(ops, Self.point(head, degrees: 35))
        #expect(simd_distance(mirrored, Self.point(head, degrees: 45)) < 1e-3)
    }

    @Test("The head's own axis stays put and Amount 0 changes nothing")
    func identityCases() {
        let head = Self.heads[0]
        let ops = HeadKaleidoscopeFold.ops(Self.settings(), head: head, time: 0)
        let onAxis = head.centre + head.axis * 3
        #expect(simd_distance(Self.fold(ops, onAxis), onAxis) < 1e-4)
        let off = HeadKaleidoscopeFold.ops(Self.settings(amount: 0), head: head, time: 0)
        let p = Self.point(head, degrees: 100)
        #expect(simd_distance(Self.fold(off, p), p) < 1e-4)
    }

    @Test("The fold goes in front of the scene's own transforms")
    func prependsToTheStack() {
        var stack = SpaceWarpStack()
        stack.ops.0 = SpaceWarpOp(type: SpaceWarpKind.twist.rawValue, strength: 0.5, p1: 0, p2: 1,
                                  axisX: 0, axisY: 1, axisZ: 0, groupControl: 0)
        stack.ops.1 = SpaceWarpOp(type: SpaceWarpKind.boxFold.rawValue, strength: 1, p1: 1, p2: 0,
                                  axisX: 1, axisY: 1, axisZ: 1, groupControl: 0)
        stack.count = 2
        let ops = HeadKaleidoscopeFold.ops(Self.settings(), head: Self.heads[0], time: 0)
        HeadKaleidoscopeFold.prepend(ops, to: &stack)
        #expect(stack.count == 6)
        #expect(stack.ops.0.type == SpaceWarpKind.translate.rawValue)
        #expect(stack.ops.1.type == SpaceWarpKind.kaleidoscope.rawValue)
        #expect(stack.ops.2.type == SpaceWarpKind.kaleidoscope.rawValue)
        #expect(stack.ops.3.type == SpaceWarpKind.translate.rawValue)
        #expect(stack.ops.4.type == SpaceWarpKind.twist.rawValue)
        #expect(stack.ops.5.type == SpaceWarpKind.boxFold.rawValue)

        stack.count = 5
        HeadKaleidoscopeFold.prepend(ops, to: &stack)
        #expect(stack.count == 5, "a stack without room is left alone")
    }

    @Test("Only a Kaleidoscope layer becomes the fold, and only with room in the stack")
    func picksTheLayer() {
        let kaleidoscope = PostFilterLayer(filter: .custom(Self.settings()))
        let grain = PostFilterLayer(filter: .custom(CustomFilterSettings(effect: BundledFilterEffects.filmGrain)))
        #expect(HeadKaleidoscopeFold.layer(in: [grain], warpCount: 0) == nil)
        #expect(HeadKaleidoscopeFold.layer(in: [grain, kaleidoscope], warpCount: 4) != nil)
        #expect(HeadKaleidoscopeFold.layer(in: [kaleidoscope], warpCount: 5) == nil)
    }
}
