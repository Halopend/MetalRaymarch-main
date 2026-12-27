import Foundation
import VerifiedEngine
import simd

/// The Kaleidoscope layer on Vision Pro while the Verified Engine draws: mirrors in space, not a fold of each eye's finished
/// picture. Folding pictures turns and flips the offset between the eyes, which they cannot fuse. Here the mirrors meet on a line
/// through the middle of the head, so both eyes see one mirrored place, with its own depth. The engine bends each ray where it
/// crosses a mirror. The layer's controls keep their meaning.
enum HeadMirrors {
    /// The wearer's head in the scene's space. `right` need not be square to `axis`, nor either of unit length.
    struct Head {
        var centre: SIMD3<Float>
        /// Where the layer's centre points.
        var axis: SIMD3<Float>
        var right: SIMD3<Float>
        /// For getting ready before a pose is known. The mirrors' values never compile.
        static let unknown = Head(centre: .zero, axis: SIMD3(0, 0, -1), right: SIMD3(1, 0, 0))
    }

    /// `time` drives Spin, in degrees a second. The filter keeps the half wedge that begins at Rotation, from the right downwards.
    static func mirrors(_ settings: CustomFilterSettings, head: Head, time: Float) -> Mirrors {
        let count = min(max((settings.value(at: 0) + 0.5).rounded(.down), 3), 12)
        let turn = (settings.value(at: 1) + settings.value(at: 2) * time) * .pi / 180
        let axis = simd_normalize(head.axis), right = simd_normalize(head.right - simd_dot(head.right, axis) * axis)
        return Mirrors(centre: head.centre, axis: axis, start: cos(turn) * right + sin(turn) * simd_cross(axis, right),
                       count: Int(count), strength: min(max(settings.amount, 0), 1))
    }
}

extension RenderSettingsSnapshot {
    /// Takes the first Kaleidoscope layer out of Post Processing, for the engine to draw as mirrors in space.
    mutating func moveKaleidoscopeIntoSpace() {
        guard let index = filterLayers.firstIndex(where: { $0.custom?.effect.id == LightingConfig.kaleidoscopeEffectID }) else { return }
        headMirrors = filterLayers.remove(at: index).custom
    }
}
