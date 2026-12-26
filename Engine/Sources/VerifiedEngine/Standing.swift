import simd

/// How a room stands in a scene: a point of the room is at `scale` times itself, plus `offset`.
/// Hands that hold the scene change it.
public struct Standing: Sendable, Equatable {
    /// The scene's units for one metre of the room. Larger makes the scene smaller.
    public var scale: Float
    public var offset: SIMD3<Float>
    public init(scale: Float = 1, offset: SIMD3<Float> = .zero) { self.scale = scale; self.offset = offset }

    public static let scales: ClosedRange<Float> = 1e-3...1e3
    public func scene(_ room: SIMD3<Float>) -> SIMD3<Float> { scale * room + offset }
    public var matrix: simd_float4x4 { simd_float4x4(SIMD4(scale, 0, 0, 0), SIMD4(0, scale, 0, 0), SIMD4(0, 0, scale, 0), SIMD4(offset, 1)) }

    /// One hand moved. The scene comes along, `reach` times as far as the hand.
    public mutating func drag(from old: SIMD3<Float>, to new: SIMD3<Float>, reach: Float = 1) { offset -= reach * scale * (new - old) }

    /// Two hands moved. What was between them stays between them, and grows as they part.
    public mutating func pinch(from old: (SIMD3<Float>, SIMD3<Float>), to new: (SIMD3<Float>, SIMD3<Float>)) {
        let held = scene(0.5 * (old.0 + old.1)), was = simd_distance(old.0, old.1), now = simd_distance(new.0, new.1)
        // Hands that touch say nothing about size.
        if min(was, now) > 0.02 { scale = min(max(scale * was / now, Self.scales.lowerBound), Self.scales.upperBound) }
        offset = held - 0.5 * scale * (new.0 + new.1)
    }
}
