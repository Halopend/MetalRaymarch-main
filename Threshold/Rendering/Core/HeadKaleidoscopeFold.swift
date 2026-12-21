import Foundation
import simd

/// The Kaleidoscope Post Processing layer on Vision Pro, done in 3D.
///
/// Folding each eye's finished image cannot work in stereo. Rotating a wedge
/// turns the horizontal offset between the eyes partly vertical, which the
/// eyes cannot fuse, and mirroring a wedge flips that offset, so near and far
/// swap. Vision Pro therefore folds space instead: mirror planes meet along an
/// axis through the middle of the wearer's head, aimed where the layer's
/// centre points, and the distance field is read at the folded point. Both
/// eyes march the same mirrored geometry, so depth stays right, and lighting,
/// shadows and the depth handed to the compositor need nothing extra.
///
/// The fold travels as four transform-stack ops put in front of the scene's
/// own: move the head to the origin, fold around the axis (two passes of the
/// Kaleidoscope transform), move back. The
/// shader needs no new code. The layer's sliders keep their 2D meaning:
/// Segments, Rotation (relative to the head's up), Spin, Centre X/Y (where
/// the axis points in the view) and Amount (the fold's strength).
enum HeadKaleidoscopeFold {
    /// Stack slots the fold takes.
    static let opCount = 4

    /// FC_WARP_TYPE_MASK bits the fold needs compiled in.
    static let typeMask: Int32 = (1 << SpaceWarpKind.kaleidoscope.rawValue)
        | (1 << SpaceWarpKind.translate.rawValue)

    static func isKaleidoscope(_ layer: PostFilterLayer) -> Bool {
        layer.custom?.effect.id == LightingConfig.kaleidoscopeEffectID
    }

    /// The first Kaleidoscope layer among the frame's active layers, when the
    /// transform stack has room for the fold beside `warpCount` ops of its own.
    static func layer(in layers: [PostFilterLayer], warpCount: Int) -> CustomFilterSettings? {
        guard warpCount + opCount <= Int(kMaxSpaceWarpOps) else { return nil }
        return layers.first(where: isKaleidoscope)?.custom
    }

    /// The wearer's head in the march's model space.
    struct Head {
        /// Midpoint between the eyes.
        var centre: SIMD3<Float>
        /// Where the layer's centre points (unit length).
        var axis: SIMD3<Float>
        /// The head's up and right (any length, not parallel to `axis`).
        var up: SIMD3<Float>
        var right: SIMD3<Float>
    }

    /// Segments as the 2D filter rounds them.
    static func segments(_ settings: CustomFilterSettings) -> Float {
        min(max((settings.value(at: 0) + 0.5).rounded(.down), 3), 12)
    }

    /// The four ops, in stack order. `time` drives Spin (degrees per second).
    static func ops(_ settings: CustomFilterSettings, head: Head, time: Float) -> [SpaceWarpOp] {
        var axis = simd_normalize(head.axis)
        // The shader aligns the axis to +Y with a rotation that is undefined
        // at -Y. Folding around -axis is the same fold; the wedge angle below
        // is measured in whichever frame the shader will use.
        if axis.y < 0 { axis = -axis }
        // The 2D filter keeps the half wedge [turn, turn + π/N], measured from
        // screen right toward screen down, and mirrors it into every other
        // one. warpKaleido with seg = π/N folds the angle around its rotation
        // into [rotation - seg, rotation + seg], mirrored at every odd
        // multiple of seg but not at the rotation itself; a second pass with
        // seg = π/2 adds that mirror, leaving [rotation, rotation + seg].
        let seg = Float.pi / segments(settings)
        let turn = (settings.value(at: 1) + settings.value(at: 2) * time) * (.pi / 180)
        let (right, down) = screenBasis(head, axis: axis)
        let rightAngle = azimuth(right, axis: axis)
        let downAngle = azimuth(down, axis: axis)
        let towardDown: Float = wrapped(downAngle - rightAngle) >= 0 ? 1 : -1
        // Where the shader's angle runs toward screen up, the kept wedge
        // starts at its far edge.
        let rotation = wrapped(rightAngle + towardDown * turn - (towardDown < 0 ? seg : 0))
        let strength = min(max(settings.amount, 0), 1)
        func fold(_ seg: Float) -> SpaceWarpOp {
            SpaceWarpOp(type: SpaceWarpKind.kaleidoscope.rawValue, strength: strength,
                        p1: seg, p2: rotation,
                        axisX: axis.x, axisY: axis.y, axisZ: axis.z, groupControl: 0)
        }
        return [translate(-head.centre), fold(seg), fold(.pi / 2), translate(head.centre)]
    }

    /// `ops` in front of the ops already in `stack`. Leaves the stack alone
    /// when they do not fit.
    static func prepend(_ ops: [SpaceWarpOp], to stack: inout SpaceWarpStack) {
        let capacity = Int(kMaxSpaceWarpOps)
        let count = min(max(Int(stack.count), 0), capacity)
        guard count + ops.count <= capacity else { return }
        withUnsafeMutablePointer(to: &stack.ops) { tuple in
            tuple.withMemoryRebound(to: SpaceWarpOp.self, capacity: capacity) { base in
                for index in stride(from: count - 1, through: 0, by: -1) {
                    base[index + ops.count] = base[index]
                }
                for (index, op) in ops.enumerated() { base[index] = op }
            }
        }
        stack.count = Int32(count + ops.count)
    }

    private static func translate(_ offset: SIMD3<Float>) -> SpaceWarpOp {
        SpaceWarpOp(type: SpaceWarpKind.translate.rawValue, strength: 1, p1: 0, p2: 0,
                    axisX: offset.x, axisY: offset.y, axisZ: offset.z, groupControl: 0)
    }

    /// Screen right and screen down across `axis`, a quarter turn apart.
    /// Off-centre, the axis is not square to the head's right and up.
    static func screenBasis(_ head: Head, axis: SIMD3<Float>) -> (right: SIMD3<Float>, down: SIMD3<Float>) {
        var right = head.right - simd_dot(head.right, axis) * axis
        if simd_length(right) < 1e-6 { right = simd_cross(-head.up, axis) }
        right = simd_normalize(right)
        var down = simd_cross(axis, right)
        if simd_dot(down, head.up) > 0 { down = -down }
        return (right, down)
    }

    /// The angle warpKaleido measures for `v` around `axis` (axis.y >= 0).
    static func azimuth(_ v: SIMD3<Float>, axis: SIMD3<Float>) -> Float {
        let q = alignAxisToY(v, axis)
        return atan2(q.z, q.x)
    }

    /// warpAlignAxisToY(p, n, false) in FractalCommon.h.
    static func alignAxisToY(_ p: SIMD3<Float>, _ n: SIMD3<Float>) -> SIMD3<Float> {
        guard n.y < 0.999999 else { return p }
        let v = SIMD3<Float>(-n.z, 0, n.x)
        let vp = simd_cross(v, p)
        return p + vp + simd_cross(v, vp) / (1 + n.y)
    }

    private static func wrapped(_ angle: Float) -> Float {
        angle - 2 * .pi * (angle / (2 * .pi)).rounded()
    }
}

extension RenderSettingsSnapshot {
    /// Vision Pro: moves the Kaleidoscope layer out of Post Processing and
    /// into the march as a head-anchored fold (see HeadKaleidoscopeFold). The
    /// renderer adds the fold's ops once it knows the head's pose.
    mutating func foldKaleidoscopeIntoSpace() {
        guard let kaleidoscope = HeadKaleidoscopeFold.layer(
            in: filterLayers, warpCount: Int(spaceWarpStack.count)) else { return }
        headKaleidoscope = kaleidoscope
        filterLayers.removeAll(where: HeadKaleidoscopeFold.isKaleidoscope)
        spaceWarpTypeMask |= HeadKaleidoscopeFold.typeMask
        // The scene's own ops move down the stack, and with them the words
        // the parameter baker must leave to music and gestures.
        shaderParameterDrivers.packedWarpSlots =
            shaderParameterDrivers.packedWarpSlots.shifted(by: HeadKaleidoscopeFold.opCount)
    }
}

extension PackedWarpSlots {
    /// The same slots with every GPU index `offset` further down the stack.
    func shifted(by offset: Int) -> PackedWarpSlots {
        var shifted = PackedWarpSlots()
        for source in 0..<8 {
            guard let slot = self[source], slot.index + offset < Int(kMaxSpaceWarpOps) else { continue }
            shifted.record(slot.kind, source: source, packed: slot.index + offset)
        }
        return shifted
    }
}
