//
//  LightingTypes.swift
//  Threshold
//
//  Modular lighting effects that can be toggled on/off independently.
//  Each effect is a card in the UI with its own settings.
//  Presets bundle effects together for quick looks.
//

import Foundation
import simd
import Synchronization

// ═══════════════════════════════════════════════════════════════════════════════
// MARK: - Effect Tags (Fractal-Effect Association)
// ═══════════════════════════════════════════════════════════════════════════════
// Each tag identifies an effect category. Fractal types declare which tags they
// support, allowing the UI to show/hide effect cards based on the active fractal.

/// Identifies a modular lighting/shape effect for fractal-type association.
enum EffectTag: String, Codable, CaseIterable {
    case hueRotation      = "HUE"       // Color cycling — universal
    case pulse            = "PLS"       // Rhythmic brightness — universal
    case glow             = "GLW"       // Ray-step glow — universal
    case bloom            = "BLM"       // Bright-area bleed — universal
    case fog              = "FOG"       // Distance fog — universal
    case gradientCycle    = "GRC"       // Gradient offset animation — universal
    case linearRail       = "LNR"       // Straight-axis position cycling — universal
    case polarRotation    = "POL"       // Polar/spherical rotation animation — Mandelbulb, Quaternion Julia
    case beatFlash        = "BTF"       // Music-driven edge flash — universal (requires audio)
    case juliaDrift       = "JLD"       // Animated Julia C drift — Mandelbulb with Julia on

    var displayName: String {
        switch self {
        case .hueRotation:   return String(localized: "Hue Rotation")
        case .pulse:         return String(localized: "Pulse")
        case .glow:          return String(localized: "Glow")
        case .bloom:         return String(localized: "Bloom")
        case .fog:           return String(localized: "Fog")
        case .gradientCycle: return String(localized: "Gradient Cycle")
        case .linearRail:    return String(localized: "Linear Rail")
        case .polarRotation: return String(localized: "Polar Rotation")
        case .beatFlash:     return String(localized: "Beat Flash")
        case .juliaDrift:    return String(localized: "Julia Drift")
        }
    }
}

// ═══════════════════════════════════════════════════════════════════════════════
// MARK: - LightingEffect Protocol
// ═══════════════════════════════════════════════════════════════════════════════
// All lighting effects share a common toggle + primary-value pattern.
// This protocol enables generic UI controls and batch operations.

/// Common interface for all modular lighting effects.
protocol LightingEffect: Codable, Equatable {
    /// Whether this effect is currently applied.
    var enabled: Bool { get set }
    /// The main intensity / amount / strength knob (0-1 range).
    var primaryValue: Float { get set }
    /// Human-readable label for the primary knob (e.g. "Speed", "Intensity").
    static var primaryLabel: String { get }
    /// A completely disabled instance.
    static var off: Self { get }
}

// ═══════════════════════════════════════════════════════════════════════════════
// MARK: - Concrete Effects
// ═══════════════════════════════════════════════════════════════════════════════

/// Hue rotation effect - rotates colors through YIQ color space
struct HueRotationEffect: LightingEffect {
    var enabled: Bool = false
    var speed: Float = 0.1          // Rotation speed (0-0.5)
    var intensity: Float = 0.5      // Blend amount (0-1), prevents overpowering
    
    var primaryValue: Float {
        get { speed }
        set { speed = newValue }
    }
    static let primaryLabel = "Speed"
    
    static var off: HueRotationEffect {
        HueRotationEffect(enabled: false, speed: 0.0, intensity: 0.0)
    }
    
    static var subtle: HueRotationEffect {
        HueRotationEffect(enabled: true, speed: 0.05, intensity: 0.3)
    }
    
    static var medium: HueRotationEffect {
        HueRotationEffect(enabled: true, speed: 0.1, intensity: 0.5)
    }
    
    static var intense: HueRotationEffect {
        HueRotationEffect(enabled: true, speed: 0.2, intensity: 0.8)
    }
}

/// Pulse effect - rhythmic brightness and saturation variation
struct PulseEffect: LightingEffect {
    var enabled: Bool = false
    var speed: Float = 0.5          // Pulse frequency (0-2)
    var amount: Float = 0.3         // Pulse intensity (0-1)
    
    var primaryValue: Float {
        get { amount }
        set { amount = newValue }
    }
    static let primaryLabel = "Amount"
    
    static var off: PulseEffect {
        PulseEffect(enabled: false, speed: 0.0, amount: 0.0)
    }
    
    static var subtle: PulseEffect {
        PulseEffect(enabled: true, speed: 0.3, amount: 0.15)
    }
    
    static var medium: PulseEffect {
        PulseEffect(enabled: true, speed: 0.5, amount: 0.3)
    }
    
    static var intense: PulseEffect {
        PulseEffect(enabled: true, speed: 1.0, amount: 0.5)
    }
}

/// Glow effect - ray-step based inner glow
struct GlowEffect: LightingEffect {
    var enabled: Bool = false
    var intensity: Float = 0.3      // Glow brightness (0-1)
    var color: SIMD3<Float> = Self.defaultColor
    /// Distant glow fades as the fog hides what it surrounds. Only the Verified Engine draws this.
    var fadesWithFog: Bool = false

    /// Matches the cool-white tint used by the shader before glow became
    /// user-colorable, preserving the appearance of existing scenes.
    static let defaultColor = SIMD3<Float>(0.95, 0.97, 1.0)

    enum CodingKeys: String, CodingKey {
        case enabled, intensity, colorRed, colorGreen, colorBlue, fadesWithFog
    }

    init(enabled: Bool = false,
         intensity: Float = 0.3,
         color: SIMD3<Float> = GlowEffect.defaultColor,
         fadesWithFog: Bool = false) {
        self.enabled = enabled
        self.intensity = intensity
        self.color = color
        self.fadesWithFog = fadesWithFog
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        intensity = try container.decodeIfPresent(Float.self, forKey: .intensity) ?? 0.3
        color = SIMD3<Float>(
            try container.decodeIfPresent(Float.self, forKey: .colorRed) ?? Self.defaultColor.x,
            try container.decodeIfPresent(Float.self, forKey: .colorGreen) ?? Self.defaultColor.y,
            try container.decodeIfPresent(Float.self, forKey: .colorBlue) ?? Self.defaultColor.z
        )
        fadesWithFog = try container.decodeIfPresent(Bool.self, forKey: .fadesWithFog) ?? false
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(enabled, forKey: .enabled)
        try container.encode(intensity, forKey: .intensity)
        try container.encode(color.x, forKey: .colorRed)
        try container.encode(color.y, forKey: .colorGreen)
        try container.encode(color.z, forKey: .colorBlue)
        if fadesWithFog { try container.encode(true, forKey: .fadesWithFog) }
    }

    var primaryValue: Float {
        get { intensity }
        set { intensity = newValue }
    }
    static let primaryLabel = "Intensity"
    
    static var off: GlowEffect {
        GlowEffect(enabled: false, intensity: 0.0)
    }
    
    static var subtle: GlowEffect {
        GlowEffect(enabled: true, intensity: 0.2)
    }
    
    static var medium: GlowEffect {
        GlowEffect(enabled: true, intensity: 0.4)
    }
    
    static var intense: GlowEffect {
        GlowEffect(enabled: true, intensity: 0.7)
    }
}

/// Bloom effect - bright areas bleed
struct BloomEffect: LightingEffect {
    var enabled: Bool = false
    var strength: Float = 0.2       // Bloom intensity (0-1)
    var color: SIMD3<Float> = Self.defaultColor

    /// Matches the warm-white tint used by the shader before bloom became
    /// user-colorable, preserving the appearance of existing scenes.
    static let defaultColor = SIMD3<Float>(1.0, 0.96, 0.88)

    enum CodingKeys: String, CodingKey {
        case enabled, strength, colorRed, colorGreen, colorBlue
    }

    init(enabled: Bool = false,
         strength: Float = 0.2,
         color: SIMD3<Float> = BloomEffect.defaultColor) {
        self.enabled = enabled
        self.strength = strength
        self.color = color
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        strength = try container.decodeIfPresent(Float.self, forKey: .strength) ?? 0.2
        color = SIMD3<Float>(
            try container.decodeIfPresent(Float.self, forKey: .colorRed) ?? Self.defaultColor.x,
            try container.decodeIfPresent(Float.self, forKey: .colorGreen) ?? Self.defaultColor.y,
            try container.decodeIfPresent(Float.self, forKey: .colorBlue) ?? Self.defaultColor.z
        )
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(enabled, forKey: .enabled)
        try container.encode(strength, forKey: .strength)
        try container.encode(color.x, forKey: .colorRed)
        try container.encode(color.y, forKey: .colorGreen)
        try container.encode(color.z, forKey: .colorBlue)
    }

    var primaryValue: Float {
        get { strength }
        set { strength = newValue }
    }
    static let primaryLabel = "Strength"
    
    static var off: BloomEffect {
        BloomEffect(enabled: false, strength: 0.0)
    }
    
    static var subtle: BloomEffect {
        BloomEffect(enabled: true, strength: 0.15)
    }
    
    static var medium: BloomEffect {
        BloomEffect(enabled: true, strength: 0.3)
    }
    
    static var intense: BloomEffect {
        BloomEffect(enabled: true, strength: 0.5)
    }
}

/// Screen-space edge detector. The fragment path uses a local luminance
/// gradient, so this is a lightweight convolution-style outline pass.
struct EdgeDetectionEffect: LightingEffect {
    /// Below this value the output is indistinguishable from the source. Use the
    /// same cutoff for UI state and uniform packing so an apparently-off edge
    /// effect never allocates or dispatches the compute post-process pass.
    static let activationEpsilon: Float = 0.001

    var enabled: Bool = false
    var strength: Float = 0.0
    var threshold: Float = 0.12
    var softness: Float = 0.08
    var windowRadius: Int = 1
    var sampleSpacing: Float = 1
    var smoothing: Float = 0.5
    var antiAliasing: Float = 0.5

    var isActive: Bool {
        enabled && strength > Self.activationEpsilon
    }

    var primaryValue: Float {
        get { strength }
        set { setStrength(newValue) }
    }
    static let primaryLabel = "Strength"

    /// Edge strength is the authoritative on/off control. Dependent tuning is
    /// intentionally preserved while off so raising strength restores the prior
    /// threshold/softness/window settings.
    mutating func setStrength(_ value: Float) {
        strength = ControlCatalog.edgeStrength.clamp(value)
        enabled = strength > Self.activationEpsilon
        if !enabled { strength = 0 }
    }

    /// Clamp data arriving from scenes/UserDefaults. Legacy files could encode
    /// `enabled: false` with a non-zero remembered strength; migrate that state
    /// to the new zero-is-off representation without unexpectedly enabling it.
    mutating func normalize() {
        strength = ControlCatalog.edgeStrength.clamp(strength)
        threshold = ControlCatalog.edgeThreshold.clamp(threshold)
        softness = ControlCatalog.edgeSoftness.clamp(softness)
        let radius = ControlCatalog.edgeWindowRadius.clamp(Float(windowRadius))
        windowRadius = Int(radius.rounded())
        sampleSpacing = ControlCatalog.edgeSampleSpacing.clamp(sampleSpacing)
        smoothing = ControlCatalog.edgeSmoothing.clamp(smoothing)
        antiAliasing = ControlCatalog.edgeAntiAliasing.clamp(antiAliasing)
        if !enabled || strength <= Self.activationEpsilon {
            enabled = false
            strength = 0
        }
    }

    static var off: EdgeDetectionEffect {
        EdgeDetectionEffect(enabled: false, strength: 0.0)
    }

    static var outline: EdgeDetectionEffect {
        EdgeDetectionEffect(enabled: true, strength: 0.8, threshold: 0.10, softness: 0.06, windowRadius: 1)
    }
}

extension EdgeDetectionEffect {
    // Scenes saved before the centered filter use its original tap positions.
    init(from decoder: Decoder) throws {
        self.init()
        let values = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try values.decode(Bool.self, forKey: .enabled)
        strength = try values.decode(Float.self, forKey: .strength)
        threshold = try values.decode(Float.self, forKey: .threshold)
        softness = try values.decode(Float.self, forKey: .softness)
        windowRadius = try values.decode(Int.self, forKey: .windowRadius)
        sampleSpacing = try values.decodeIfPresent(Float.self, forKey: .sampleSpacing) ?? sampleSpacing
        smoothing = try values.decodeIfPresent(Float.self, forKey: .smoothing) ?? smoothing
        antiAliasing = try values.decodeIfPresent(Float.self, forKey: .antiAliasing) ?? antiAliasing
    }
}

/// A bounded output-space convolution filter. The selected size is explicit so
/// editing an incomplete kernel never silently changes its shape. Kernels up to
/// 5×5 that sum their taps use the fixed blit-parameter ABI; larger kernels and
/// the brightest/darkest combines are drawn from a list of the non-zero taps.
struct ConvolutionEffect: LightingEffect {
    static let supportedKernelSizes = [1, 3, 5, 7, 9, 11, 13, 15]
    static let maxKernelDimension = 15
    /// Largest kernel the fixed blit-parameter ABI (ViewportBlitParams) holds.
    static let maxCompactKernelDimension = 5
    static let maxKernelTextLength = 8_192
    static let activationEpsilon: Float = 0.001
    /// The 3×3 sharpen every convolution started from before December 2026.
    /// The memberwise defaults below still hold it (and Smoothing and
    /// Anti-Aliasing at zero) because scene files omit fields left at those
    /// values; new effects start from `off` instead.
    static let legacyDefaultKernelText = "0 -1 0\n-1 5 -1\n0 -1 0"
    /// What a new convolution starts from, on every device: a 5×5 Outline,
    /// with Smoothing at its maximum and Anti-Aliasing at 50%. Off until
    /// Amount is raised.
    static let defaultKernelPreset: KernelPreset = .outline
    static let defaultKernelSize = 5
    static let defaultSmoothing: Float = 1
    static let defaultAntiAliasing: Float = 0.5

    /// Difference of Gaussians defaults. Its two Gaussians are σ = 1 and
    /// `dogRatio` grid units (1.6 approximates a Laplacian of Gaussian); a
    /// grid unit is `dogSize` display pixels, times the upscale factor when
    /// `dogFollowsUpscaling` is on, so the blur spans the upscaled blocks.
    static let dogRatio: Float = 1.6
    static let defaultDogSize: Float = 1
    static let defaultDogLineWidth: Float = 1.5
    static let defaultDogThreshold: Float = 0.01
    static let defaultDogSoftness: Float = 0.02
    static let defaultDogSmoothing: Float = 1
    static let dogSizeRange: ClosedRange<Float> = 0.25...3
    static let dogLineWidthRange: ClosedRange<Float> = 0...4
    static let dogThresholdRange: ClosedRange<Float> = 0.001...0.1
    static let dogSoftnessRange: ClosedRange<Float> = 0.001...0.1

    /// What the output pass draws.
    enum Mode: String, Codable, CaseIterable, Sendable {
        /// The typed kernel (Convolution in the Filter menu).
        case kernel
        /// An outline along the zero-crossings of a Difference of Gaussians,
        /// sized to the upscale (Difference of Gaussians in the Filter menu).
        case differenceOfGaussians
    }

    /// How the Difference of Gaussians outline is drawn.
    enum OutlineStyle: String, Codable, CaseIterable, Sendable {
        /// Colour kept, edges darkened, as the Edge Detection outline does.
        case ink
        /// Black, with the outline drawn in the scene's colours (the look
        /// of the Blackout scene).
        case blackout
    }

    /// How the taps under the kernel become one pixel.
    enum Combine: String, Codable, CaseIterable, Sendable {
        /// Weighted sum: the usual convolution.
        case sum
        /// The brightest weighted tap (dilation): closes dark gaps in a noisy pattern.
        case brightest
        /// The darkest tap (erosion): removes bright specks.
        case darkest
    }

    var enabled: Bool = false
    var strength: Float = 0.0
    var kernelSize: Int = 3
    /// Row-major coefficients. With `symmetric` on this is only the top-left
    /// corner, `(kernelSize + 1) / 2` values a side, ending at the centre.
    var kernelText: String = ConvolutionEffect.legacyDefaultKernelText
    var symmetric: Bool = false
    /// Divide a summed kernel by the total of its weights, so whole numbers
    /// can be typed without changing overall brightness.
    var normalizeWeights: Bool = false
    var combine: Combine = .sum
    var sampleSpacing: Float = 1
    var smoothing: Float = 0
    var antiAliasing: Float = 0
    var mode: Mode = .kernel
    /// Difference of Gaussians: σ of the narrow Gaussian, in display pixels
    /// (times the upscale factor when `dogFollowsUpscaling`).
    var dogSize: Float = ConvolutionEffect.defaultDogSize
    /// Width of the outline in display pixels.
    var dogLineWidth: Float = ConvolutionEffect.defaultDogLineWidth
    /// Edge contrast (slope of the difference, perceptual luma) where the
    /// outline starts, and how far above it the outline reaches full strength.
    var dogThreshold: Float = ConvolutionEffect.defaultDogThreshold
    var dogSoftness: Float = ConvolutionEffect.defaultDogSoftness
    /// Blends the narrow Gaussian in near the outline, softening stair steps.
    var dogSmoothing: Float = ConvolutionEffect.defaultDogSmoothing
    var dogFollowsUpscaling: Bool = true
    var dogStyle: OutlineStyle = .ink

    var primaryValue: Float {
        get { strength }
        set { setStrength(newValue) }
    }
    static let primaryLabel = "Amount"

    /// Values a side that `kernelText` holds for `size`.
    static func entryDimension(size: Int, symmetric: Bool) -> Int {
        symmetric ? (size + 1) / 2 : size
    }
    var entryDimension: Int { Self.entryDimension(size: kernelSize, symmetric: symmetric) }

    /// Remembered per text, size and symmetry: `isActive` asks on every frame
    /// (several times, from the settings snapshot) and the text only changes
    /// while someone is typing a kernel.
    var parsedKernel: ParsedKernel {
        let key = ParsedKernelKey(text: kernelText, size: kernelSize, symmetric: symmetric)
        if let parsed = Self.parsedKernels.withLock({ $0[key] }) { return parsed }
        let parsed = Self.parse(kernelText, size: kernelSize, symmetric: symmetric)
        Self.parsedKernels.withLock { cache in
            // A scene holds at most a handful of kernels; typing one leaves a
            // trail of drafts behind, dropped here.
            if cache.count >= 16 { cache.removeAll(keepingCapacity: true) }
            cache[key] = parsed
        }
        return parsed
    }

    private struct ParsedKernelKey: Hashable {
        let text: String
        let size: Int
        let symmetric: Bool
    }

    private static let parsedKernels = Mutex<[ParsedKernelKey: ParsedKernel]>([:])

    var isActive: Bool {
        enabled && strength > Self.activationEpsilon && (mode == .differenceOfGaussians || parsedKernel.isValid)
    }

    /// Custom sampling uses the same fractional taps at every kernel size.
    /// Difference of Gaussians is always drawn from its own tap list.
    var usesTapList: Bool {
        mode == .differenceOfGaussians || kernelSize > Self.maxCompactKernelDimension || combine != .sum
            || sampleSpacing != 1 || smoothing != 0 || antiAliasing != 0
    }

    mutating func setStrength(_ value: Float) {
        strength = min(1.0, max(0.0, value.isFinite ? value : 0.0))
        enabled = strength > Self.activationEpsilon
    }

    mutating func normalize() {
        strength = min(1.0, max(0.0, strength.isFinite ? strength : 0.0))
        sampleSpacing = min(2, max(0.5, sampleSpacing.isFinite ? sampleSpacing : 1))
        smoothing = min(1, max(0, smoothing.isFinite ? smoothing : 0))
        antiAliasing = min(1, max(0, antiAliasing.isFinite ? antiAliasing : 0))
        func clamped(_ value: Float, _ range: ClosedRange<Float>, _ fallback: Float) -> Float {
            value.isFinite ? min(range.upperBound, max(range.lowerBound, value)) : fallback
        }
        dogSize = clamped(dogSize, Self.dogSizeRange, Self.defaultDogSize)
        dogLineWidth = clamped(dogLineWidth, Self.dogLineWidthRange, Self.defaultDogLineWidth)
        dogThreshold = clamped(dogThreshold, Self.dogThresholdRange, Self.defaultDogThreshold)
        dogSoftness = clamped(dogSoftness, Self.dogSoftnessRange, Self.defaultDogSoftness)
        dogSmoothing = clamped(dogSmoothing, 0...1, Self.defaultDogSmoothing)
        if !Self.supportedKernelSizes.contains(kernelSize) { kernelSize = 3 }
        if kernelText.count > Self.maxKernelTextLength {
            kernelText = String(kernelText.prefix(Self.maxKernelTextLength))
        }
        if !enabled || strength <= Self.activationEpsilon {
            enabled = false
            strength = 0
        }
    }

    /// A new convolution: off, holding the default kernel and sampling, so
    /// raising Amount starts from them.
    /// Stored once: the render snapshot reads it every frame, and building the
    /// default kernel text each time cost 0.03 ms of main thread per frame.
    static let off = ConvolutionEffect(kernelSize: defaultKernelSize,
                                       kernelText: defaultKernelText(size: defaultKernelSize),
                                       smoothing: defaultSmoothing, antiAliasing: defaultAntiAliasing)

    /// Whether this is the convolution scenes saved before December 2026
    /// carried when nobody had touched it: off, with the old 3×3 sharpen and
    /// no sampling changes. Loading one gives the current default instead;
    /// it draws nothing either way.
    var isUntouchedLegacyDefault: Bool {
        !enabled && mode == .kernel && kernelSize == 3 && kernelText == Self.legacyDefaultKernelText && !symmetric
            && !normalizeWeights && combine == .sum && sampleSpacing == 1 && smoothing == 0 && antiAliasing == 0
    }

    static var sharpen: ConvolutionEffect {
        ConvolutionEffect(
            enabled: true,
            strength: 0.8,
            kernelSize: 3,
            kernelText: legacyDefaultKernelText
        )
    }

    struct ParsedKernel: Equatable, Sendable {
        var size: Int = 0
        /// The full `size`×`size` kernel, row-major, mirrored when symmetric.
        var values: [Float] = []
        var error: String?

        var isValid: Bool { error == nil && size > 0 && values.count == size * size }
    }

    private static func parse(_ text: String, size: Int, symmetric: Bool) -> ParsedKernel {
        guard supportedKernelSizes.contains(size) else {
            return ParsedKernel(error: String(localized: "Choose an odd kernel size from 1×1 to \(maxKernelDimension)×\(maxKernelDimension)."))
        }

        let tokens = text.split { character in
            character.isWhitespace || character == "," || character == ";"
        }
        let values = tokens.compactMap { Float($0) }
        guard values.count == tokens.count else {
            return ParsedKernel(error: String(localized: "Use numbers separated by spaces, commas, or new lines."))
        }

        let entry = entryDimension(size: size, symmetric: symmetric)
        let expectedCount = entry * entry
        guard values.count == expectedCount else {
            let found = values.count
            let message = symmetric && size > 1
                ? String(localized: "A symmetric \(size)×\(size) kernel needs its \(entry)×\(entry) corner: exactly \(expectedCount) values (found \(found)).")
                : String(localized: "A \(size)×\(size) kernel needs exactly \(expectedCount) values (found \(found)).")
            return ParsedKernel(error: message)
        }
        guard values.allSatisfy(\.isFinite) else {
            return ParsedKernel(error: String(localized: "Kernel values must be finite numbers."))
        }
        return ParsedKernel(size: size, values: symmetric ? mirrored(corner: values, size: size) : values, error: nil)
    }
}

extension ConvolutionEffect {
    private enum CodingKeys: String, CodingKey {
        case enabled, strength, kernelSize, kernelText, symmetric, normalizeWeights, combine
        case sampleSpacing, smoothing, antiAliasing
        case mode, dogSize, dogLineWidth, dogThreshold, dogSoftness, dogSmoothing, dogFollowsUpscaling, dogStyle
    }

    /// Scenes saved before a field existed load with its default.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? enabled
        strength = try container.decodeIfPresent(Float.self, forKey: .strength) ?? strength
        kernelSize = try container.decodeIfPresent(Int.self, forKey: .kernelSize) ?? kernelSize
        kernelText = try container.decodeIfPresent(String.self, forKey: .kernelText) ?? kernelText
        symmetric = try container.decodeIfPresent(Bool.self, forKey: .symmetric) ?? symmetric
        normalizeWeights = try container.decodeIfPresent(Bool.self, forKey: .normalizeWeights) ?? normalizeWeights
        sampleSpacing = try container.decodeIfPresent(Float.self, forKey: .sampleSpacing) ?? sampleSpacing
        // Before December 2026 a Smoothing of 0 was left out of the file, so a
        // missing one loads as 0: older scenes keep the look and cost they
        // were saved with (Smoothing adds reads to every tap). Smoothing is
        // always written now; new effects start from `defaultSmoothing`.
        smoothing = try container.decodeIfPresent(Float.self, forKey: .smoothing) ?? 0
        antiAliasing = try container.decodeIfPresent(Float.self, forKey: .antiAliasing) ?? antiAliasing
        // A combine written by a later version reads as the default.
        combine = (try? container.decodeIfPresent(Combine.self, forKey: .combine)) ?? combine
        mode = (try? container.decodeIfPresent(Mode.self, forKey: .mode)) ?? mode
        dogSize = try container.decodeIfPresent(Float.self, forKey: .dogSize) ?? dogSize
        dogLineWidth = try container.decodeIfPresent(Float.self, forKey: .dogLineWidth) ?? dogLineWidth
        dogThreshold = try container.decodeIfPresent(Float.self, forKey: .dogThreshold) ?? dogThreshold
        dogSoftness = try container.decodeIfPresent(Float.self, forKey: .dogSoftness) ?? dogSoftness
        dogSmoothing = try container.decodeIfPresent(Float.self, forKey: .dogSmoothing) ?? Self.defaultDogSmoothing
        dogFollowsUpscaling = try container.decodeIfPresent(Bool.self, forKey: .dogFollowsUpscaling) ?? dogFollowsUpscaling
        dogStyle = (try? container.decodeIfPresent(OutlineStyle.self, forKey: .dogStyle)) ?? dogStyle
        if isUntouchedLegacyDefault {
            self = .off
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(enabled, forKey: .enabled)
        try container.encode(strength, forKey: .strength)
        try container.encode(kernelSize, forKey: .kernelSize)
        try container.encode(kernelText, forKey: .kernelText)
        // Written only when set, so scenes that do not use them keep their bytes.
        if symmetric { try container.encode(symmetric, forKey: .symmetric) }
        if normalizeWeights { try container.encode(normalizeWeights, forKey: .normalizeWeights) }
        if sampleSpacing != 1 { try container.encode(sampleSpacing, forKey: .sampleSpacing) }
        // Always written: a missing value loads as 0 (scenes saved before it was).
        try container.encode(smoothing, forKey: .smoothing)
        if antiAliasing != 0 { try container.encode(antiAliasing, forKey: .antiAliasing) }
        if combine != .sum { try container.encode(combine, forKey: .combine) }
        if mode != .kernel { try container.encode(mode, forKey: .mode) }
        if dogSize != Self.defaultDogSize { try container.encode(dogSize, forKey: .dogSize) }
        if dogLineWidth != Self.defaultDogLineWidth { try container.encode(dogLineWidth, forKey: .dogLineWidth) }
        if dogThreshold != Self.defaultDogThreshold { try container.encode(dogThreshold, forKey: .dogThreshold) }
        if dogSoftness != Self.defaultDogSoftness { try container.encode(dogSoftness, forKey: .dogSoftness) }
        try container.encode(dogSmoothing, forKey: .dogSmoothing)
        if !dogFollowsUpscaling { try container.encode(dogFollowsUpscaling, forKey: .dogFollowsUpscaling) }
        if dogStyle != .ink { try container.encode(dogStyle, forKey: .dogStyle) }
    }
}

// MARK: Kernel editing

extension ConvolutionEffect {
    /// Ready-made kernels, generated at the selected size.
    enum KernelPreset: String, CaseIterable, Identifiable, Sendable {
        case sharpen = "Sharpen"
        case box = "Box Blur"
        case gaussian = "Gaussian Blur"
        case disc = "Disc"
        case outline = "Outline"
        case emboss = "Emboss"
        case speckle = "Random Speckle"
        case unsharp = "Unsharp Mask"
        case motion = "Motion Blur"
        case ring = "Ring"
        case star = "Star"
        case horizontalEdges = "Horizontal Edges"
        case verticalEdges = "Vertical Edges"

        var id: String { rawValue }
        /// Emboss and the edge kernels depend on direction, which a mirrored
        /// kernel cannot hold.
        var isMirrorSymmetric: Bool {
            switch self {
            case .emboss, .speckle, .horizontalEdges, .verticalEdges: false
            default: true
            }
        }
        /// Every weight is zero or positive: the kernel also works as the
        /// neighbourhood of the brightest and darkest combines.
        var isBlur: Bool {
            switch self {
            case .box, .gaussian, .disc, .speckle, .motion, .ring, .star: true
            default: false
            }
        }
        /// Written as whole numbers and divided by their total.
        var normalizes: Bool { isBlur || self == .unsharp }
    }

    /// The kernel a new effect starts from, at `size`: the default preset
    /// (Outline: -1 at the rim of a diamond, growing by one toward the
    /// centre, which balances the total to zero).
    static func defaultKernel(size: Int) -> [Float] { presetKernel(defaultKernelPreset, size: size) }

    /// The preset `values` were generated from at `size`, if any. Random
    /// Speckle is left out: its values depend on a seed.
    static func preset(matching values: [Float], size: Int) -> KernelPreset? {
        KernelPreset.allCases.first { $0 != .speckle && presetKernel($0, size: size) == values }
    }

    static func defaultKernelText(size: Int, symmetric: Bool = false) -> String {
        text(for: defaultKernel(size: size), size: size, symmetric: symmetric)
    }

    static func presetKernel(_ preset: KernelPreset, size: Int, seed: UInt64 = 1) -> [Float] {
        let radius = (size - 1) / 2
        var generator = SplitMix64(state: seed)
        var values = [Float](repeating: 0, count: size * size)
        for y in 0..<size {
            for x in 0..<size {
                let dx = x - radius, dy = y - radius
                let value: Float
                switch preset {
                case .sharpen, .outline:
                    let distance = abs(dx) + abs(dy)
                    value = distance >= 1 && distance <= radius ? -Float(radius + 1 - distance) : 0
                case .box:
                    value = 1
                case .gaussian, .unsharp:
                    value = Float(binomial(size - 1, x) * binomial(size - 1, y))
                case .motion:
                    value = dy == 0 ? 1 : 0
                case .ring:
                    let distance = Float(dx * dx + dy * dy).squareRoot()
                    value = abs(distance - Float(radius)) <= 0.5 ? 1 : 0
                case .star:
                    let onArm = dx == 0 || dy == 0 || abs(dx) == abs(dy)
                    value = onArm ? Float(radius + 1 - max(abs(dx), abs(dy))) : 0
                case .horizontalEdges, .verticalEdges:
                    // Sobel: a difference along one axis, smoothed along both.
                    let along = preset == .horizontalEdges ? dy : dx
                    value = Float(along.signum() * (radius + 1 - abs(dx)) * (radius + 1 - abs(dy)))
                case .disc:
                    let reach = Float(radius) + 0.5
                    value = Float(dx * dx + dy * dy) <= reach * reach ? 1 : 0
                case .emboss:
                    let side = dx + dy
                    value = side == 0 ? 0 : (side < 0 ? -1 : 1) * Float(max(1, radius + 1 - max(abs(dx), abs(dy))))
                case .speckle:
                    value = generator.next() % 3 == 0 ? 1 : 0
                }
                values[y * size + x] = value
            }
        }
        let centre = radius * size + radius
        switch preset {
        case .sharpen: values[centre] = 1 - values.reduce(0, +)
        case .outline: values[centre] = -values.reduce(0, +)
        case .emboss, .speckle: values[centre] = 1
        case .gaussian:
            // Large binomials are scaled down so every cell stays short; the
            // kernel is divided by its total anyway.
            let peak = values[centre]
            if peak > 999 { values = values.map { ($0 * 999 / peak).rounded() } }
        case .unsharp:
            // Twice the image minus its blur. The blur is scaled so the
            // centre, which holds nearly twice its total, stays short.
            let peak = values[centre], total = values.reduce(0, +)
            let scale = min(1, 9_000 / (2 * total - peak))
            values = values.map { -($0 * scale).rounded() }
            values[centre] -= 2 * values.reduce(0, +)
        case .box, .disc, .motion, .ring, .star, .horizontalEdges, .verticalEdges: break
        }
        return values
    }

    private static func binomial(_ n: Int, _ k: Int) -> Int {
        guard k >= 0, k <= n else { return 0 }
        return (0..<min(k, n - k)).reduce(1) { $0 * (n - $1) / ($1 + 1) }
    }

    private struct SplitMix64 {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    /// Builds the full kernel from its top-left corner, mirrored left to right
    /// and top to bottom about the centre row and column.
    static func mirrored(corner: [Float], size: Int) -> [Float] {
        let entry = (size + 1) / 2
        return (0..<size * size).map { index in
            let y = index / size, x = index % size
            return corner[min(y, size - 1 - y) * entry + min(x, size - 1 - x)]
        }
    }

    /// The top-left corner of a full kernel, each value averaged with its three
    /// mirror images: a mirrored kernel is returned unchanged.
    static func corner(of values: [Float], size: Int) -> [Float] {
        let entry = (size + 1) / 2
        return (0..<entry * entry).map { index in
            let y = index / entry, x = index % entry
            let fy = size - 1 - y, fx = size - 1 - x
            // Divided first: the sum of four large values would overflow.
            return values[y * size + x] / 4 + values[y * size + fx] / 4 + values[fy * size + x] / 4 + values[fy * size + fx] / 4
        }
    }

    /// A kernel placed at the centre of another size: grown with zeros, which
    /// filters identically, or cropped to its middle.
    static func resized(_ values: [Float], from oldSize: Int, to newSize: Int) -> [Float] {
        let shift = (newSize - oldSize) / 2
        return (0..<newSize * newSize).map { index in
            let y = index / newSize - shift, x = index % newSize - shift
            return y >= 0 && y < oldSize && x >= 0 && x < oldSize ? values[y * oldSize + x] : 0
        }
    }

    static func text(for values: [Float], size: Int, symmetric: Bool) -> String {
        let entry = entryDimension(size: size, symmetric: symmetric)
        let cells = (symmetric ? corner(of: values, size: size) : values).map(format)
        let width = cells.map(\.count).max() ?? 1
        return (0..<entry).map { row in
            cells[row * entry..<(row + 1) * entry]
                .map { String(repeating: " ", count: width - $0.count) + $0 }
                .joined(separator: " ")
        }.joined(separator: "\n")
    }

    private static func format(_ value: Float) -> String {
        // Whole numbers a Float holds exactly are written as integers; the
        // rest as the shortest text that parses back to the same Float.
        if value == value.rounded(), abs(value) < 16_777_216 { return String(Int(value)) }
        return "\(value)"
    }

    /// Changes the size and gives the editor a kernel of that size: a preset
    /// stays that preset at the new size, a kernel that does not parse becomes
    /// the new size's default, and a typed kernel is padded or cropped about
    /// its centre. Text already written for the new size is kept as typed.
    mutating func setKernelSize(_ size: Int) {
        guard Self.supportedKernelSizes.contains(size), size != kernelSize else { return }
        let current = parsedKernel
        if !current.isValid, Self.parse(kernelText, size: size, symmetric: symmetric).isValid {
            kernelSize = size
            return
        }
        let values: [Float]
        if !current.isValid {
            values = Self.defaultKernel(size: size)
        } else if let preset = Self.preset(matching: current.values, size: current.size) {
            values = Self.presetKernel(preset, size: size)
        } else {
            values = Self.resized(current.values, from: current.size, to: size)
        }
        kernelSize = size
        kernelText = Self.text(for: values, size: size, symmetric: symmetric)
    }

    /// Switches between typing the whole kernel and typing its corner,
    /// rewriting the text so the kernel stays the same where it can. A kernel
    /// that is not mirror-symmetric is averaged into one that is. Text that
    /// does not parse is left as typed: it may be what the other mode expects.
    mutating func setSymmetric(_ on: Bool) {
        guard on != symmetric else { return }
        let current = parsedKernel
        symmetric = on
        guard current.isValid else { return }
        kernelText = Self.text(for: current.values, size: kernelSize, symmetric: on)
    }

    /// Whether turning Symmetric on would keep the kernel as it is.
    var isMirrorSymmetric: Bool {
        let kernel = parsedKernel
        guard kernel.isValid else { return true }
        return Self.mirrored(corner: Self.corner(of: kernel.values, size: kernel.size), size: kernel.size) == kernel.values
    }

    mutating func applyPreset(_ preset: KernelPreset, seed: UInt64 = 1) {
        if symmetric && !preset.isMirrorSymmetric { symmetric = false }
        kernelText = Self.text(for: Self.presetKernel(preset, size: kernelSize, seed: seed),
                               size: kernelSize, symmetric: symmetric)
        normalizeWeights = preset.normalizes
        if combine != .sum && !preset.isBlur { combine = .sum }
    }
}

// MARK: Renderer input

extension ConvolutionEffect {
    /// One sample of the kernel: where it reads, in pixels from the centre,
    /// and what it is multiplied by.
    struct Tap: Equatable, Sendable {
        var x: Int
        var y: Int
        var weight: Float
    }

    /// Sharpen and outline can have a positive center surrounded entirely
    /// by negative weights. Ignoring those neighbors would return the input.
    static func usesFlatFootprint(_ kernel: ParsedKernel) -> Bool {
        guard kernel.isValid, kernel.values[kernel.values.count / 2] > 0 else { return false }
        return kernel.values.contains { $0 < 0 }
            && !kernel.values.enumerated().contains { $0.offset != kernel.values.count / 2 && $0.element > 0 }
    }

    /// The weights the renderer applies. A summed kernel is divided by its
    /// total when normalizing (unless the total is zero). A brightest/darkest
    /// kernel is scaled so its largest weight is 1: there the weights only
    /// say how much each neighbour counts, whatever numbers were typed.
    static func resolvedWeights(_ kernel: ParsedKernel, normalize: Bool, combine: Combine) -> [Float] {
        guard kernel.isValid else { return [] }
        let divisor: Float
        if combine == .sum {
            divisor = normalize ? kernel.values.reduce(0, +) : 1
            guard abs(divisor) > 1e-6 else { return kernel.values }
        } else {
            if usesFlatFootprint(kernel) { return kernel.values.map { $0 == 0 ? 0 : 1 } }
            // Only a positive largest weight can be scaled to 1; with none,
            // no tap contributes.
            divisor = kernel.values.max() ?? 0
            guard divisor > 1e-6 else { return kernel.values }
        }
        guard divisor != 1 else { return kernel.values }
        return kernel.values.map { $0 / divisor }
    }

    var resolvedWeights: [Float] {
        Self.resolvedWeights(parsedKernel, normalize: normalizeWeights, combine: combine)
    }

    /// The taps that contribute: non-zero weights when summing, positive ones
    /// for brightest/darkest (the weight shapes the neighbourhood).
    var taps: [Tap] {
        let kernel = parsedKernel
        guard kernel.isValid else { return [] }
        let radius = (kernel.size - 1) / 2
        return Self.resolvedWeights(kernel, normalize: normalizeWeights, combine: combine).enumerated().compactMap { index, weight in
            guard combine == .sum ? weight != 0 : weight > 0 else { return nil }
            return Tap(x: index % kernel.size - radius, y: index / kernel.size - radius, weight: weight)
        }
    }
}

/// Fog effect - distance-based atmospheric fog
struct FogEffect: LightingEffect {
    var enabled: Bool = true
    var intensity: Float = 0.32     // Fog density (0-1)
    var color: SIMD3<Float> = Self.defaultColor
    /// When true, the fog tint cycles its hue over time on its own timer,
    /// independent of the global Hue Rotation effect.
    var hueRotateEnabled: Bool = false
    /// Fog-tint hue cycle speed (0–0.5), independent of the global hue rotation.
    var hueRotateSpeed: Float = 0.1
    /// Where the fog begins and where it hides everything, in distance times
    /// density, so a denser fog brings both closer. The defaults are the fog
    /// every scene had before there was a range.
    var rangeStart: Float = Self.defaultRange.lowerBound
    var rangeEnd: Float = Self.defaultRange.upperBound

    static let defaultRange: ClosedRange<Float> = 0.75...3
    static let rangeBounds: ClosedRange<Float> = 0...10
    /// How fast the fog thickens past its start: about 1% of a surface is left at the end.
    static func rate(from start: Float, to end: Float) -> Float { 4.5 / max(end - start, 0.05) }

    /// Both ends within bounds, and the end never before the start.
    mutating func clampRange() {
        func bounded(_ value: Float, _ fallback: Float) -> Float {
            value.isFinite ? min(max(value, Self.rangeBounds.lowerBound), Self.rangeBounds.upperBound) : fallback
        }
        rangeStart = bounded(rangeStart, Self.defaultRange.lowerBound)
        rangeEnd = max(bounded(rangeEnd, Self.defaultRange.upperBound), rangeStart)
    }

    static let defaultColor = SIMD3<Float>(0.01, 0.015, 0.02)

    enum CodingKeys: String, CodingKey {
        case enabled, intensity, colorRed, colorGreen, colorBlue
        case hueRotateEnabled, hueRotateSpeed, rangeStart, rangeEnd
    }

    init(enabled: Bool = true,
         intensity: Float = 0.32,
         color: SIMD3<Float> = FogEffect.defaultColor,
         hueRotateEnabled: Bool = false,
         hueRotateSpeed: Float = 0.1,
         rangeStart: Float = FogEffect.defaultRange.lowerBound,
         rangeEnd: Float = FogEffect.defaultRange.upperBound) {
        self.enabled = enabled
        self.intensity = intensity
        self.color = color
        self.hueRotateEnabled = hueRotateEnabled
        self.hueRotateSpeed = hueRotateSpeed
        self.rangeStart = rangeStart
        self.rangeEnd = rangeEnd
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        intensity = try container.decodeIfPresent(Float.self, forKey: .intensity) ?? 0.32
        color = SIMD3<Float>(
            try container.decodeIfPresent(Float.self, forKey: .colorRed) ?? Self.defaultColor.x,
            try container.decodeIfPresent(Float.self, forKey: .colorGreen) ?? Self.defaultColor.y,
            try container.decodeIfPresent(Float.self, forKey: .colorBlue) ?? Self.defaultColor.z
        )
        hueRotateEnabled = try container.decodeIfPresent(Bool.self, forKey: .hueRotateEnabled) ?? false
        hueRotateSpeed = try container.decodeIfPresent(Float.self, forKey: .hueRotateSpeed) ?? 0.1
        rangeStart = try container.decodeIfPresent(Float.self, forKey: .rangeStart) ?? Self.defaultRange.lowerBound
        rangeEnd = try container.decodeIfPresent(Float.self, forKey: .rangeEnd) ?? Self.defaultRange.upperBound
        clampRange()
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(enabled, forKey: .enabled)
        try container.encode(intensity, forKey: .intensity)
        try container.encode(color.x, forKey: .colorRed)
        try container.encode(color.y, forKey: .colorGreen)
        try container.encode(color.z, forKey: .colorBlue)
        try container.encode(hueRotateEnabled, forKey: .hueRotateEnabled)
        try container.encode(hueRotateSpeed, forKey: .hueRotateSpeed)
        // Only a range someone set, so other scenes are saved as before.
        if rangeStart != Self.defaultRange.lowerBound || rangeEnd != Self.defaultRange.upperBound {
            try container.encode(rangeStart, forKey: .rangeStart)
            try container.encode(rangeEnd, forKey: .rangeEnd)
        }
    }
    
    var primaryValue: Float {
        get { intensity }
        set { intensity = newValue }
    }
    static let primaryLabel = "Intensity"
    
    static var off: FogEffect {
        FogEffect(enabled: false, intensity: 0.0)
    }
    
    static var subtle: FogEffect {
        FogEffect(enabled: true, intensity: 0.2)
    }
    
    static var medium: FogEffect {
        FogEffect(enabled: true, intensity: 0.35)
    }
    
    static var dense: FogEffect {
        FogEffect(enabled: true, intensity: 0.6)
    }
}

/// Gradient cycle effect - animates the gradient offset over time.
/// `mirrorLoop` ping-pongs the offset 0→1→0 instead of wrapping 0→1→0 discontinuously.
struct GradientCycleEffect: LightingEffect {
    var enabled: Bool = false
    var speed: Float = 0.1          // Cycle speed (0-1), how fast the gradient animates
    var mirrorLoop: Bool = true     // When true, offset runs forward then backward (ping-pong)

    enum CodingKeys: String, CodingKey {
        case enabled, speed, mirrorLoop, smoothLoop
    }

    init(enabled: Bool = false, speed: Float = 0.1, mirrorLoop: Bool = true) {
        self.enabled = enabled
        self.speed = speed
        self.mirrorLoop = mirrorLoop
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        speed = try container.decodeIfPresent(Float.self, forKey: .speed) ?? 0.1
        mirrorLoop = try container.decodeIfPresent(Bool.self, forKey: .mirrorLoop)
            ?? (try container.decodeIfPresent(Bool.self, forKey: .smoothLoop) ?? true)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(enabled, forKey: .enabled)
        try container.encode(speed, forKey: .speed)
        try container.encode(mirrorLoop, forKey: .mirrorLoop)
    }
    
    var primaryValue: Float {
        get { speed }
        set { speed = newValue }
    }
    static let primaryLabel = "Speed"
    
    static var off: GradientCycleEffect {
        GradientCycleEffect(enabled: false, speed: 0.0, mirrorLoop: true)
    }
    
    static var slow: GradientCycleEffect {
        GradientCycleEffect(enabled: true, speed: 0.05, mirrorLoop: true)
    }
    
    static var medium: GradientCycleEffect {
        GradientCycleEffect(enabled: true, speed: 0.15, mirrorLoop: true)
    }
    
    static var fast: GradientCycleEffect {
        GradientCycleEffect(enabled: true, speed: 0.4, mirrorLoop: true)
    }
}

/// Polar rotation effect — animates the polar angle offset for spherical-coordinate fractals
/// (Mandelbulb) and rotates the quaternion C-constant plane (Quaternion Julia).
/// Only meaningful for fractal types that declare `.polarRotation` in their supported tags.
struct PolarRotationEffect: LightingEffect {
    /// Direction of rotation (off / clockwise / counterclockwise).
    var direction: PolarRotationDirection = .off
    var speed: Float = 0.15         // Rotation speed (0–1)

    var enabled: Bool {
        get { direction != .off }
        set { direction = newValue ? .clockwise : .off }
    }

    var primaryValue: Float {
        get { speed }
        set { speed = newValue }
    }
    static let primaryLabel = "Speed"

    static var off: PolarRotationEffect {
        PolarRotationEffect(direction: .off, speed: 0.0)
    }

    static var slow: PolarRotationEffect {
        PolarRotationEffect(direction: .clockwise, speed: 0.08)
    }

    static var medium: PolarRotationEffect {
        PolarRotationEffect(direction: .clockwise, speed: 0.15)
    }

    static var fast: PolarRotationEffect {
        PolarRotationEffect(direction: .clockwise, speed: 0.4)
    }

    init(direction: PolarRotationDirection = .off, speed: Float = 0.15) {
        self.direction = direction
        self.speed = speed
    }
}

/// Rotation direction for `PolarRotationEffect`.

enum PolarRotationDirection: String, Codable, CaseIterable, Equatable {
    case off              = "off"
    case clockwise        = "clockwise"
    case counterclockwise = "counterclockwise"

    /// Multiplier applied to the rotation accumulator.
    var sign: Float {
        switch self {
        case .off:              return 0
        case .clockwise:        return 1
        case .counterclockwise: return -1
        }
    }

    var icon: String {
        switch self {
        case .off:              return "stop.fill"
        case .clockwise:        return "arrow.clockwise"
        case .counterclockwise: return "arrow.counterclockwise"
        }
    }

    var label: String {
        switch self {
        case .off:              return String(localized: "Off")
        case .clockwise:        return String(localized: "CW")
        case .counterclockwise: return String(localized: "CCW")
        }
    }
}

/// Julia C drift effect — slowly orbits the Julia C vector (params 9-11) around
/// the diagonal axis (1,1,1)/√3, causing the fractal shape to morph continuously.
/// Only meaningful for the Mandelbulb with its Julia toggle on.
struct JuliaDriftEffect: LightingEffect {
    var enabled: Bool = false
    var speed: Float = 0.1          // Orbit speed (0–1)

    var primaryValue: Float {
        get { speed }
        set { speed = newValue }
    }
    static let primaryLabel = "Speed"

    static var off: JuliaDriftEffect {
        JuliaDriftEffect(enabled: false, speed: 0.0)
    }

    static var slow: JuliaDriftEffect {
        JuliaDriftEffect(enabled: true, speed: 0.05)
    }

    static var medium: JuliaDriftEffect {
        JuliaDriftEffect(enabled: true, speed: 0.1)
    }

    static var fast: JuliaDriftEffect {
        JuliaDriftEffect(enabled: true, speed: 0.25)
    }
}

enum LinearRailAxis: String, Codable, CaseIterable, Equatable {
    case x
    case y
    case z
    case diagonal

    var vector: SIMD3<Float> {
        switch self {
        case .x:
            return SIMD3<Float>(1, 0, 0)
        case .y:
            return SIMD3<Float>(0, 1, 0)
        case .z:
            return SIMD3<Float>(0, 0, 1)
        case .diagonal:
            let component: Float = 1.0 / sqrt(3.0)
            return SIMD3<Float>(component, component, component)
        }
    }

    var label: String {
        switch self {
        case .x: return "X"
        case .y: return "Y"
        case .z: return String(localized: "Depth")
        case .diagonal: return String(localized: "Diag")
        }
    }
}

struct LinearRailEffect: LightingEffect {
    /// The rail slides the whole scene past the viewer, which is too much
    /// motion in Vision Pro's immersive view, so it is off there. Saved scenes
    /// keep their rail settings for the Mac, iPhone and iPad.
    #if os(visionOS)
    static let isSupportedOnThisPlatform = false
    #else
    static let isSupportedOnThisPlatform = true
    #endif

    var enabled: Bool = false
    var axis: LinearRailAxis = .z
    var speed: Float = 0.12
    var amplitude: Float = 0.7
    var multiplier: Float = 1.0
    var orbitAmount: Float = 0.0
    var orbitSpeed: Float = 0.18

    enum CodingKeys: String, CodingKey {
        case enabled, axis, speed, amplitude, multiplier, orbitAmount, orbitSpeed
    }

    init(enabled: Bool = false,
         axis: LinearRailAxis = .z,
         speed: Float = 0.12,
         amplitude: Float = 0.7,
         multiplier: Float = 1.0,
         orbitAmount: Float = 0.0,
         orbitSpeed: Float = 0.18) {
        self.enabled = enabled
        self.axis = axis
        self.speed = speed
        self.amplitude = amplitude
        self.multiplier = multiplier
        self.orbitAmount = orbitAmount
        self.orbitSpeed = orbitSpeed
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        axis = try container.decodeIfPresent(LinearRailAxis.self, forKey: .axis) ?? .z
        speed = try container.decodeIfPresent(Float.self, forKey: .speed) ?? 0.12
        amplitude = try container.decodeIfPresent(Float.self, forKey: .amplitude) ?? 0.7
        multiplier = try container.decodeIfPresent(Float.self, forKey: .multiplier) ?? 1.0
        orbitAmount = try container.decodeIfPresent(Float.self, forKey: .orbitAmount) ?? 0.0
        orbitSpeed = try container.decodeIfPresent(Float.self, forKey: .orbitSpeed) ?? 0.18
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(enabled, forKey: .enabled)
        try container.encode(axis, forKey: .axis)
        try container.encode(speed, forKey: .speed)
        try container.encode(amplitude, forKey: .amplitude)
        try container.encode(multiplier, forKey: .multiplier)
        try container.encode(orbitAmount, forKey: .orbitAmount)
        try container.encode(orbitSpeed, forKey: .orbitSpeed)
    }

    var primaryValue: Float {
        get { speed }
        set { speed = newValue }
    }
    static let primaryLabel = "Speed"

    static var off: LinearRailEffect {
        LinearRailEffect(enabled: false, axis: .z, speed: 0.0, amplitude: 0.0)
    }

    static var slow: LinearRailEffect {
        LinearRailEffect(enabled: true, axis: .z, speed: 0.08, amplitude: 0.45)
    }

    static var medium: LinearRailEffect {
        LinearRailEffect(enabled: true, axis: .z, speed: 0.14, amplitude: 0.7)
    }

    static var fast: LinearRailEffect {
        LinearRailEffect(enabled: true, axis: .z, speed: 0.24, amplitude: 1.0)
    }
}

/// Beat flash effect — music-driven orange-red edge glow that fires on beat detection.
/// Intensity controls how strongly the flash drives the edge glow (shader mixes beat × intensity).
struct BeatFlashEffect: LightingEffect {
    var enabled: Bool = false
    var intensity: Float = 0.4      // Flash strength (0-1), multiplied by beat level

    var primaryValue: Float {
        get { intensity }
        set { intensity = newValue }
    }
    static let primaryLabel = "Intensity"

    static var off: BeatFlashEffect {
        BeatFlashEffect(enabled: false, intensity: 0.0)
    }

    static var subtle: BeatFlashEffect {
        BeatFlashEffect(enabled: true, intensity: 0.2)
    }

    static var medium: BeatFlashEffect {
        BeatFlashEffect(enabled: true, intensity: 0.4)
    }

    static var intense: BeatFlashEffect {
        BeatFlashEffect(enabled: true, intensity: 0.7)
    }
}

/// Glowing fold seams: emission along the creases the first fold iterations
/// leave in the surface (Coloring > Mapping). `enabled` alone picks the shader
/// variant (FC_FOLD_SEAMS); the sliders are uniforms and never recompile.
struct FoldSeamEffect: Codable, Equatable, Sendable {
    var enabled: Bool = false
    /// Linear RGB.
    var color: SIMD3<Float> = SIMD3(1.0, 0.62, 0.25)
    /// Emission strength; 0 draws nothing.
    var intensity: Float = 1.0
    /// How tightly the glow hugs a seam. The falloff is measured in angle
    /// from the camera, so a seam keeps its on-screen width at any zoom.
    var sharpness: Float = 1500
    /// Fold iterations measured (repeat-group passes, then the Mandelbox
    /// formula's own folds). Deeper iterations add finer seams.
    var depth: Int = 2

    static let intensityRange: ClosedRange<Float> = 0...4
    static let sharpnessRange: ClosedRange<Float> = 100...6000
    static let depthRange: ClosedRange<Int> = 1...8

    static var off: FoldSeamEffect { FoldSeamEffect() }

    var isActive: Bool { enabled && intensity > 0.0001 }

    mutating func normalize() {
        if !intensity.isFinite { intensity = 0 }
        intensity = min(max(intensity, Self.intensityRange.lowerBound), Self.intensityRange.upperBound)
        if !sharpness.isFinite { sharpness = 1500 }
        sharpness = min(max(sharpness, Self.sharpnessRange.lowerBound), Self.sharpnessRange.upperBound)
        depth = min(max(depth, Self.depthRange.lowerBound), Self.depthRange.upperBound)
        color = SIMD3(color.x.isFinite ? max(color.x, 0) : 1,
                      color.y.isFinite ? max(color.y, 0) : 1,
                      color.z.isFinite ? max(color.z, 0) : 1)
    }

    enum CodingKeys: String, CodingKey { case enabled, color, intensity, sharpness, depth }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        color = try c.decodeIfPresent(SIMD3<Float>.self, forKey: .color) ?? SIMD3(1.0, 0.62, 0.25)
        intensity = try c.decodeIfPresent(Float.self, forKey: .intensity) ?? 1.0
        sharpness = try c.decodeIfPresent(Float.self, forKey: .sharpness) ?? 1500
        depth = try c.decodeIfPresent(Int.self, forKey: .depth) ?? 2
        normalize()
    }

    /// The shader's parameter block; zero intensity when off.
    var uniforms: FoldSeamUniforms {
        var value = FoldSeamUniforms()
        value.color = color
        value.intensity = isActive ? intensity : 0
        value.sharpness = sharpness
        value.depth = Int32(depth)
        return value
    }
}

// ═══════════════════════════════════════════════════════════════════════════════
// MARK: - Lighting Presets
// ═══════════════════════════════════════════════════════════════════════════════

/// Lighting preset packages - bundles of effects that work well together
enum LightingPreset: String, CaseIterable, Codable {
    case off = "Off"
    case subtle = "Subtle"
    case dynamic = "Dynamic"
    case psychedelic = "Psychedelic"
    case atmospheric = "Atmospheric"
    case edgeDetection = "Edge Detection"
    case custom = "Custom"
    
    var displayName: String {
        switch self {
        case .off: return String(localized: "Off")
        case .subtle: return String(localized: "Subtle")
        case .dynamic: return String(localized: "Dynamic")
        case .psychedelic: return String(localized: "Psychedelic")
        case .atmospheric: return String(localized: "Atmospheric")
        case .edgeDetection: return String(localized: "Edge Detection (Canny-style)")
        case .custom: return String(localized: "Custom")
        }
    }
    
    var icon: String {
        switch self {
        case .off: return "moon.zzz"
        case .subtle: return "sun.min"
        case .dynamic: return "sparkle"
        case .psychedelic: return "wand.and.rays"
        case .atmospheric: return "cloud.fog"
        case .edgeDetection: return "lines.measurement.horizontal"
        case .custom: return "slider.horizontal.3"
        }
    }
    
    var description: String {
        switch self {
        case .off: return String(localized: "No lighting effects")
        case .subtle: return String(localized: "Gentle ambient effects")
        case .dynamic: return String(localized: "Moderate animation")
        case .psychedelic: return String(localized: "Maximum visual intensity")
        case .atmospheric: return String(localized: "Moody fog and glow")
        case .edgeDetection: return String(localized: "Outline surfaces with a Canny-inspired luminance edge detector")
        case .custom: return String(localized: "Manual control")
        }
    }
    
    /// Get the effect bundle for this preset
    func effects() -> (hue: HueRotationEffect, pulse: PulseEffect, glow: GlowEffect, bloom: BloomEffect, edge: EdgeDetectionEffect, fog: FogEffect, gradientCycle: GradientCycleEffect, linearRail: LinearRailEffect) {
        switch self {
        case .off:
            return (.off, .off, .off, .off, .off, .off, .off, .off)
            
        case .subtle:
            return (.subtle, .off, .subtle, .subtle, .off, .subtle, .off, .off)
            
        case .dynamic:
            return (.medium, .medium, .medium, .medium, .off, .medium, .slow, .slow)
            
        case .psychedelic:
            return (.intense, .intense, .intense, .intense, .off, .medium, .medium, .medium)
            
        case .atmospheric:
            return (.off, .subtle, .medium, .subtle, .off, .dense, .off, .off)

        case .edgeDetection:
            return (.off, .off, .subtle, .off, .outline, .off, .off, .off)
            
        case .custom:
            // Return current settings unchanged
            return (.off, .off, .off, .off, .off, .off, .off, .off)
        }
    }
}

// MARK: - Effect modulators


/// A time modulator: swings one effect value back and forth around where its
/// slider sits. This is the general form of "cycling" — the older colour
/// cycles (hue rotation, gradient cycle, pulse, fog hue) are fixed-purpose
/// versions of it — so any effect amount can cycle without a page of its own.
/// Music mappings are the audio-driven counterpart and use the same targets.
struct EffectModulator: Codable, Hashable, Sendable, Identifiable {
    /// The values a modulator can drive. Raw values are stored in scenes.
    enum Target: String, Codable, CaseIterable, Sendable {
        case glow, bloom, fog

        var displayName: String {
            switch self {
            case .glow: String(localized: "Glow")
            case .bloom: String(localized: "Bloom")
            case .fog: String(localized: "Fog")
            }
        }

        var range: ClosedRange<Float> {
            switch self {
            case .glow: ControlCatalog.glow.range
            case .bloom: ControlCatalog.bloom.range
            case .fog: ControlCatalog.fog.range
            }
        }
    }

    static let speedRange: ClosedRange<Float> = 0.01...2
    static let depthRange: ClosedRange<Float> = 0...1

    var target: Target
    var enabled: Bool = true
    var shape: LFOShape = .sine
    /// Cycles per second.
    var speed: Float = 0.25
    /// How far the value swings, as a fraction of its own setting: 0.5 moves
    /// a value of 0.4 between 0.2 and 0.6. A value of zero stays at zero, so a
    /// modulator never turns an effect on by itself.
    var depth: Float = 0.5
    /// Scale the speed by Cycle Speed (the master colour-cycle rate), like
    /// every other colour cycle.
    var followsCycleSpeed: Bool = true

    var id: Target { target }

    init(target: Target, enabled: Bool = true, shape: LFOShape = .sine,
         speed: Float = 0.25, depth: Float = 0.5, followsCycleSpeed: Bool = true) {
        self.target = target
        self.enabled = enabled
        self.shape = shape
        self.speed = speed
        self.depth = depth
        self.followsCycleSpeed = followsCycleSpeed
        sanitize()
    }

    enum CodingKeys: String, CodingKey {
        case target, enabled, shape, speed, depth, followsCycleSpeed
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        target = try c.decode(Target.self, forKey: .target)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        shape = try c.decodeIfPresent(LFOShape.self, forKey: .shape) ?? .sine
        speed = try c.decodeIfPresent(Float.self, forKey: .speed) ?? 0.25
        depth = try c.decodeIfPresent(Float.self, forKey: .depth) ?? 0.5
        followsCycleSpeed = try c.decodeIfPresent(Bool.self, forKey: .followsCycleSpeed) ?? true
        sanitize()
    }

    mutating func sanitize() {
        speed = speed.isFinite ? speed.clamped(to: Self.speedRange) : 0.25
        depth = depth.isFinite ? depth.clamped(to: Self.depthRange) : 0.5
    }

    var isActive: Bool { enabled && depth > 0.0001 }

    /// The modulated value at `phase` (in cycles) for an authored `base`.
    func apply(to base: Float, phase: Float) -> Float {
        guard isActive else { return base }
        let swing = shape.evaluate(phase: phase) * depth * base
        return (base + swing).clamped(to: target.range)
    }
}

extension Array where Element == EffectModulator {
    /// The active modulator for a target, if any. A scene holds at most one per target.
    func active(for target: EffectModulator.Target) -> EffectModulator? {
        first { $0.target == target && $0.isActive }
    }

    /// One modulator per target, in target order, each sanitized.
    func normalized() -> [EffectModulator] {
        EffectModulator.Target.allCases.compactMap { target in
            guard var modulator = last(where: { $0.target == target }) else { return nil }
            modulator.sanitize()
            return modulator
        }
    }
}

// MARK: - Post Processing layers

/// One layer of the Post Processing stack. Layers run top to bottom on the
/// finished image, in display pixels after upscaling, each reading the
/// previous layer's result — the image-space counterpart of the transform
/// stack. A layer's own Amount (its effect's strength) is its opacity.
struct PostFilterLayer: Codable, Equatable, Sendable, Identifiable {
    enum Filter: Equatable, Sendable {
        case edgeDetection(EdgeDetectionEffect)
        /// Kernel convolution, or Difference of Gaussians (`ConvolutionEffect.mode`).
        case convolution(ConvolutionEffect)
        /// A filter written in Metal (a `.threshfx` of kind `filter`).
        case custom(CustomFilterSettings)
    }

    enum Kind: String, Codable, CaseIterable, Sendable {
        case edgeDetection, convolution, custom
    }

    /// Stable ids for layers migrated from scenes saved before the stack, so
    /// decoding the same file twice yields equal settings.
    static let legacyEdgeID = UUID(uuidString: "00000000-0000-0000-0000-0000000E0001")!
    static let legacyConvolutionID = UUID(uuidString: "00000000-0000-0000-0000-0000000C0001")!
    /// The most layers a scene may hold; each visible one costs a full-screen pass.
    static let maximumCount = 6

    var id: UUID
    /// The eye button. A hidden layer keeps its settings and costs nothing.
    var isVisible: Bool
    var filter: Filter

    init(id: UUID = UUID(), isVisible: Bool = true, filter: Filter) {
        self.id = id
        self.isVisible = isVisible
        self.filter = filter
    }

    var kind: Kind {
        switch filter {
        case .edgeDetection: .edgeDetection
        case .convolution: .convolution
        case .custom: .custom
        }
    }

    var edgeDetection: EdgeDetectionEffect? {
        if case .edgeDetection(let effect) = filter { return effect }
        return nil
    }

    var convolution: ConvolutionEffect? {
        if case .convolution(let effect) = filter { return effect }
        return nil
    }

    var custom: CustomFilterSettings? {
        if case .custom(let settings) = filter { return settings }
        return nil
    }

    /// Visible and strong enough to change the image.
    var isActive: Bool {
        guard isVisible else { return false }
        switch filter {
        case .edgeDetection(let effect): return effect.isActive
        case .convolution(let effect): return effect.isActive
        case .custom(let settings): return settings.isActive
        }
    }

    var displayName: String {
        switch filter {
        case .edgeDetection: return String(localized: "Edge Detection")
        case .convolution(let effect):
            return effect.mode == .differenceOfGaussians
                ? String(localized: "Difference of Gaussians")
                : String(localized: "Convolution")
        case .custom(let settings): return settings.effect.name.localizedDisplay
        }
    }

    mutating func normalize() {
        switch filter {
        case .edgeDetection(var effect):
            effect.normalize()
            filter = .edgeDetection(effect)
        case .convolution(var effect):
            effect.normalize()
            filter = .convolution(effect)
        case .custom(var settings):
            settings.normalize()
            filter = .custom(settings)
        }
    }

    private enum CodingKeys: String, CodingKey {
        case id, visible, kind, edgeDetection, convolution, custom
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        isVisible = try c.decodeIfPresent(Bool.self, forKey: .visible) ?? true
        switch try c.decode(Kind.self, forKey: .kind) {
        case .edgeDetection:
            filter = .edgeDetection(try c.decode(EdgeDetectionEffect.self, forKey: .edgeDetection))
        case .convolution:
            filter = .convolution(try c.decode(ConvolutionEffect.self, forKey: .convolution))
        case .custom:
            filter = .custom(try c.decode(CustomFilterSettings.self, forKey: .custom))
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(isVisible, forKey: .visible)
        try c.encode(kind, forKey: .kind)
        switch filter {
        case .edgeDetection(let effect): try c.encode(effect, forKey: .edgeDetection)
        case .convolution(let effect): try c.encode(effect, forKey: .convolution)
        case .custom(let settings): try c.encode(settings, forKey: .custom)
        }
    }
}

extension Array where Element == PostFilterLayer {
    /// The stack with layer `id` moved into `targetID`'s place: after it when
    /// moving down, before it when moving up. nil when either is missing or
    /// they are the same layer.
    func movingLayer(_ id: UUID, onto targetID: UUID) -> [PostFilterLayer]? {
        guard id != targetID,
              let source = firstIndex(where: { $0.id == id }),
              let target = firstIndex(where: { $0.id == targetID }) else { return nil }
        var layers = self
        let moving = layers.remove(at: source)
        layers.insert(moving, at: target)
        return layers
    }

    /// The layers that change the image, in order.
    var activeLayers: [PostFilterLayer] { filter(\.isActive) }

    /// The layer the single-filter API (`edgeDetectionEffect`,
    /// `convolutionEffect`, presets, keyframes) reads and writes: the first
    /// active one of that kind, else the first of that kind.
    func primaryIndex(of kind: PostFilterLayer.Kind) -> Int? {
        firstIndex { $0.kind == kind && $0.isActive } ?? firstIndex { $0.kind == kind }
    }

    /// The primary layer of `kind` is hidden. The single-filter fields have no
    /// notion of hidden, so files write that filter as switched off for app
    /// versions that read only those fields.
    func hidesPrimary(_ kind: PostFilterLayer.Kind) -> Bool {
        primaryIndex(of: kind).map { !self[$0].isVisible } ?? false
    }

    /// The stack a scene saved before layers existed describes.
    static func legacy(edge: EdgeDetectionEffect, convolution: ConvolutionEffect) -> [PostFilterLayer] {
        var layers: [PostFilterLayer] = []
        if edge != .off {
            layers.append(PostFilterLayer(id: PostFilterLayer.legacyEdgeID, filter: .edgeDetection(edge)))
        }
        if convolution != .off {
            layers.append(PostFilterLayer(id: PostFilterLayer.legacyConvolutionID, filter: .convolution(convolution)))
        }
        return layers
    }
}

/// A Post Processing layer drawn by a filter written in Metal: the effect's
/// definition travels with the scene, like a surface effect's.
struct CustomFilterSettings: Codable, Equatable, Sendable {
    static let activationEpsilon: Float = 0.001
    /// The formula parameter slots a filter can declare (`// @param 0…15`).
    static let parameterCount = 16

    var effect: EmbeddedFormula
    /// The sixteen parameter slots, defaulted from the effect's params.
    var values: [Float]
    /// 0 leaves the image as it was, 1 shows the filter's result alone.
    var amount: Float = 1

    init(effect: EmbeddedFormula, amount: Float = 1) {
        self.effect = effect
        self.amount = amount
        values = Self.defaults(for: effect)
    }

    static func defaults(for effect: EmbeddedFormula) -> [Float] {
        var values = [Float](repeating: 0, count: Self.parameterCount)
        for param in effect.params where values.indices.contains(param.index) {
            values[param.index] = param.default
        }
        return values
    }

    /// A bare reference has nothing to draw until it is resolved.
    var isActive: Bool { amount > Self.activationEpsilon && !effect.isReference }

    func value(at index: Int) -> Float { values.indices.contains(index) ? values[index] : 0 }

    mutating func setValue(_ value: Float, at index: Int) {
        guard values.indices.contains(index), value.isFinite else { return }
        values[index] = value
    }

    /// Puts the given parameters back to the effect's defaults.
    mutating func resetValues(at indices: [Int]) {
        let defaults = Self.defaults(for: effect)
        for index in indices where values.indices.contains(index) { values[index] = defaults[index] }
    }

    func isAtDefault(_ indices: [Int]) -> Bool {
        let defaults = Self.defaults(for: effect)
        return indices.allSatisfy { !values.indices.contains($0) || values[$0] == defaults[$0] }
    }

    /// Swaps in an edited definition, keeping values of parameters that remain.
    mutating func replaceEffect(_ next: EmbeddedFormula) {
        let kept = values
        effect = next
        values = Self.defaults(for: next)
        for param in next.params where kept.indices.contains(param.index) {
            values[param.index] = kept[param.index]
        }
    }

    mutating func normalize() {
        amount = amount.isFinite ? min(1, max(0, amount)) : 1
        if values.count != Self.parameterCount {
            values = Array((values + Array(repeating: 0, count: Self.parameterCount)).prefix(Self.parameterCount))
        }
    }

    private enum CodingKeys: String, CodingKey { case effect, values, amount }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        effect = try c.decode(EmbeddedFormula.self, forKey: .effect)
        values = try c.decodeIfPresent([Float].self, forKey: .values) ?? Self.defaults(for: effect)
        amount = try c.decodeIfPresent(Float.self, forKey: .amount) ?? 1
        normalize()
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.effect == rhs.effect && lhs.values == rhs.values && lhs.amount == rhs.amount
    }
}
