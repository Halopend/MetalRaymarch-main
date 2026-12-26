import Foundation
import simd

/// A scene's own colours, as the app draws them: a gradient that some property of the surface picks from, a sun and a
/// spotlight, fog, and a grade over the finished picture. All of it is look, but for the few numbers
/// the geometry pass has to gather (`gathers`).
public struct Palette: Sendable, Equatable {
    /// What picks the place in the gradient.
    public enum Mapping: Int, Sendable { case trap = 0, iterations, depth, angle, normal, blended }
    /// Colour, then where it sits, from 0 to 1.
    public var stops: [SIMD4<Float>] = []
    public var mapping = Mapping.blended
    public var repeats: Float = 1, offset: Float = 0, smoothing: Float = 1
    /// Joins the gradient's end to its start.
    public var loops = false
    /// How much of the iteration there is in a blended mapping.
    public var mix: Float = 1
    /// How many passes of a formula may set the colour.
    public var passes = 8

    /// Towards the sun, in the scene. Its length softens it, as in the app.
    public var sun = SIMD3<Float>(0.3235, 0.0924, 0.2773), sunStrength: Float = 0.2
    /// Where the spotlight is, in the scene.
    public var spot = SIMD3<Float>(2, 1.5, 2), spotStrength: Float = 1, spotWarmth: Float = 0
    public var shininess: Float = 20
    /// How dark corners are where only ambient light reaches. 0 leaves them out, and saves five distances a pixel.
    public var corners: Float = 1
    /// The app's quick, soft shadows, from three distances for each light. Otherwise the sun casts exact ones and the spotlight none,
    /// which costs far more.
    public var softShadows = true
    /// The scene's units in one of the shape's own, which the app's lights and fog are measured in.
    public var unit: Float = 1

    public var fog = SIMD3<Float>(), fogAmount: Float = 0
    public var bloom = SIMD3<Float>(1, 1, 1), bloomStrength: Float = 0
    public var saturation: Float = 1, contrast: Float = 1, gamma: Float = 1, highlights: Float = 0, vibrance: Float = 0, shadows: Float = 0, curve: Float = 0, tonemap: Float = 0
    /// Turns of the gradient, and of the colour wheel, each second.
    public var cycling: Float = 0, hueSpeed: Float = 0, hueAmount: Float = 0
    public init() {}

    /// Whether the colour depends on what a formula did at the surface.
    var gathers: Bool { [.trap, .iterations, .angle, .blended].contains(mapping) }

    /// What the look pass reads: 4 numbers at a time.
    func packed(at time: Double) -> [SIMD4<Float>] {
        func v(_ x: SIMD3<Float>, _ w: Float) -> SIMD4<Float> { SIMD4(x, w) }
        let turned = Float((Double(offset) + Double(cycling) * time).truncatingRemainder(dividingBy: 1)), hue = Float((Double(hueSpeed) * time).truncatingRemainder(dividingBy: 1)) * 2 * .pi
        return [SIMD4(Float(stops.count), Float(mapping.rawValue), repeats, turned), SIMD4(smoothing, loops ? 1 : 0, mix, corners),
                v(sun, sunStrength), v(spot, spotStrength), SIMD4(spotWarmth, shininess, 1 / max(unit, 1e-9), hueAmount), v(fog, fogAmount), v(bloom, bloomStrength),
                SIMD4(saturation, contrast, gamma, highlights), SIMD4(vibrance, shadows, curve, tonemap), SIMD4(cos(hue), sin(hue), 0, 0)] + stops
    }
}
