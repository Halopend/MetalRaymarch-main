//
//  AnimationTypes.swift
//  Threshold
//
//  Data structures for scene-based parameter animation.
//  Similar to CSS keyframe animations - keyframes represent parameter states,
//  and we tween between them over specified durations.
//

import Foundation
import simd

// MARK: - Bezier Handle

/// Control point for a cubic Bezier easing curve.
/// The curve goes from (0,0) to (1,1), with two control points defining the shape.
/// This is the same model as CSS cubic-bezier() — e.g. ease-in-out = (0.42, 0, 0.58, 1).
struct BezierHandle: Codable, Equatable {
    var cp1x: Float  // Control point 1 x (time axis, 0-1)
    var cp1y: Float  // Control point 1 y (value axis, can overshoot)
    var cp2x: Float  // Control point 2 x (time axis, 0-1)
    var cp2y: Float  // Control point 2 y (value axis, can overshoot)
    
    /// Linear (no easing)
    static let linear = BezierHandle(cp1x: 0.0, cp1y: 0.0, cp2x: 1.0, cp2y: 1.0)
    
    /// Ease in (slow start)
    static let easeIn = BezierHandle(cp1x: 0.42, cp1y: 0.0, cp2x: 1.0, cp2y: 1.0)
    
    /// Ease out (slow end)
    static let easeOut = BezierHandle(cp1x: 0.0, cp1y: 0.0, cp2x: 0.58, cp2y: 1.0)
    
    /// Ease in-out (slow start and end)
    static let easeInOut = BezierHandle(cp1x: 0.42, cp1y: 0.0, cp2x: 0.58, cp2y: 1.0)
    
    /// Overshoot (bouncy feel)
    static let overshoot = BezierHandle(cp1x: 0.34, cp1y: 1.56, cp2x: 0.64, cp2y: 1.0)
    
    /// Anticipate (pull back then go)
    static let anticipate = BezierHandle(cp1x: 0.36, cp1y: -0.2, cp2x: 0.66, cp2y: 1.0)
    
    /// Snappy (fast start, slow end)
    static let snappy = BezierHandle(cp1x: 0.1, cp1y: 0.9, cp2x: 0.2, cp2y: 1.0)
}

// MARK: - Cubic Bezier Evaluator

/// Evaluates a cubic Bezier curve for animation easing.
/// Uses Newton-Raphson iteration (same approach as GMT-fractals' BezierMath.ts)
/// to solve for the y-value at a given t (time progress 0-1).
struct CubicBezier {
    
    /// Evaluate the Bezier easing curve at time t (0-1).
    /// Returns the eased value (0-1, can overshoot if control points allow).
    /// - Parameters:
    ///   - t: Linear time progress 0-1
    ///   - handle: The Bezier control points
    /// - Returns: Eased progress value
    static func evaluate(_ t: Float, handle: BezierHandle) -> Float {
        // Early out for endpoints and near-linear
        if t <= 0.0 { return 0.0 }
        if t >= 1.0 { return 1.0 }
        
        // Check if essentially linear
        let isLinear = abs(handle.cp1x) < 0.001 && abs(handle.cp1y) < 0.001 &&
                       abs(handle.cp2x - 1.0) < 0.001 && abs(handle.cp2y - 1.0) < 0.001
        if isLinear { return t }
        
        // Newton-Raphson: solve for the Bezier parameter u where x(u) = t
        let u = solveCurveX(t, cp1x: handle.cp1x, cp2x: handle.cp2x)
        
        // Evaluate y at that parameter
        return bezierY(u, cp1y: handle.cp1y, cp2y: handle.cp2y)
    }
    
    // Bezier x(u) = 3*(1-u)²*u*cp1x + 3*(1-u)*u²*cp2x + u³
    private static func bezierX(_ u: Float, cp1x: Float, cp2x: Float) -> Float {
        let u1 = 1.0 - u
        return 3.0 * u1 * u1 * u * cp1x + 3.0 * u1 * u * u * cp2x + u * u * u
    }
    
    // Bezier y(u) = 3*(1-u)²*u*cp1y + 3*(1-u)*u²*cp2y + u³
    private static func bezierY(_ u: Float, cp1y: Float, cp2y: Float) -> Float {
        let u1 = 1.0 - u
        return 3.0 * u1 * u1 * u * cp1y + 3.0 * u1 * u * u * cp2y + u * u * u
    }
    
    // Derivative dx/du for Newton-Raphson
    private static func bezierDX(_ u: Float, cp1x: Float, cp2x: Float) -> Float {
        let u1 = 1.0 - u
        return 3.0 * u1 * u1 * cp1x + 6.0 * u1 * u * (cp2x - cp1x) + 3.0 * u * u * (1.0 - cp2x)
    }
    
    /// Newton-Raphson iteration to find u where x(u) = t
    private static func solveCurveX(_ t: Float, cp1x: Float, cp2x: Float) -> Float {
        var u = t  // Initial guess
        
        // 8 iterations of Newton-Raphson (converges very fast)
        for _ in 0..<8 {
            let x = bezierX(u, cp1x: cp1x, cp2x: cp2x) - t
            let dx = bezierDX(u, cp1x: cp1x, cp2x: cp2x)
            
            if abs(x) < 1e-7 { break }  // Converged
            if abs(dx) < 1e-7 { break }  // Degenerate
            
            u -= x / dx
        }
        
        return simd_clamp(u, 0.0, 1.0)
    }
}

// MARK: - Animation Keyframe

/// A single keyframe capturing shape parameters at a point in time.
/// Duration represents how long to animate FROM the previous keyframe TO this one.
struct AnimationKeyframe: Codable, Identifiable, Equatable, Sendable {
    var id: UUID = UUID()
    var name: String
    var duration: TimeInterval  // Seconds to reach this keyframe from previous (0 for first keyframe)
    
    // ═══════════════════════════════════════════════════════════════════════════
    // EASING - Per-keyframe Bezier curve control
    // ═══════════════════════════════════════════════════════════════════════════
    
    /// Per-keyframe easing function. Overrides the global easing when set.
    var easingType: EasingFunction = .bezier
    
    /// Bezier control points for this keyframe's transition (used when easingType == .bezier)
    var bezierHandle: BezierHandle = .easeInOut
    
    // ═══════════════════════════════════════════════════════════════════════════
    // SHAPE PARAMETERS - These affect the fractal geometry
    // ═══════════════════════════════════════════════════════════════════════════
    
    var minDistance: Float
    var foldingLimit: Float
    var sphereRadius: Float
    var fractalScale: Float
    
    // Quality parameters (don't vary over time in splines)
    var baseFractalIterations: Int
    var baseMaxRaySteps: Int
    
    // Base scale factor
    var scale: Float
    
    // Position in 3D space
    var positionX: Float
    var positionY: Float
    var positionZ: Float

    // Detail transform (two-point grab): extra scale + world rotation
    var detailScale: Float
    var worldRotationX: Float
    var worldRotationY: Float
    var worldRotationZ: Float
    var worldRotationW: Float
    
    var position: SIMD3<Float> {
        get { SIMD3<Float>(positionX, positionY, positionZ) }
        set {
            positionX = newValue.x
            positionY = newValue.y
            positionZ = newValue.z
        }
    }

    var worldRotation: simd_quatf {
        get {
            simd_quatf(ix: worldRotationX, iy: worldRotationY, iz: worldRotationZ, r: worldRotationW).normalized
        }
        set {
            let q = newValue.normalized
            worldRotationX = q.imag.x
            worldRotationY = q.imag.y
            worldRotationZ = q.imag.z
            worldRotationW = q.real
        }
    }
    
    // ═══════════════════════════════════════════════════════════════════════════
    // OPTIONAL: Visual parameters (can be animated too)
    // ═══════════════════════════════════════════════════════════════════════════
    
    var lightingMode: LightingMode?
    var lightingPreset: LightingPreset?
    var hueRotationEffect: HueRotationEffect?
    var pulseEffect: PulseEffect?
    var glowEffect: GlowEffect?
    var bloomEffect: BloomEffect?
    var fogEffect: FogEffect?
    var gradientCycleEffect: GradientCycleEffect?
    
    // ═══════════════════════════════════════════════════════════════════════════
    // OPTIONAL: Per-keyframe color overrides (nil = use scene-level default)
    // ═══════════════════════════════════════════════════════════════════════════
    
    var colorMappingMode: ColorMappingMode?
    var gradientRepeat: Float?
    var gradientOffset: Float?
    var gradientSmoothing: Float?
    var colorSchemeSaturation: Float?
    var colorSchemeContrast: Float?
    var colorSchemeGamma: Float?
    var colorSchemeVibrance: Float?
    var colorSchemeCurve: Float?
    var colorSchemeShadows: Float?
    var colorSchemeHighlights: Float?
    var lightingSoftness: Float?
    var gradientPreset: GradientPreset?
    /// The gradient's own colors: for one that is no preset, and between two keyframes whose gradients differ.
    var gradientStops: [GradientStop]?
    var colorMix: Float?
    var aoStrength: Float?

    // Optional per-keyframe music reactive settings (live audio reaction controls)
    var musicReactiveConfig: AudioReactiveConfig?
    
    // Formula parameters for non-Mandelbox types (16 float slots)
    var formulaParamValues: [Float]?
    
    /// Create a keyframe from current render settings
    init(from settings: RenderSettings, name: String = String(localized: "Keyframe"), duration: TimeInterval = 2.0) {
        self.init(name: name, duration: duration, minDistance: 0.8, foldingLimit: 1,
                  sphereRadius: 0.5, fractalScale: 2.8, position: .zero)
        let state = settings.captureSceneState()
        for channel in KeyframeChannel.all { channel.capture(&self, state) }
        synchronizeGeometryParameters(settings.geometryBindings)
    }

    /// Store one captured geometry value under both aliases. Runtime playback
    /// uses the formula slot whenever it is explicitly present.
    mutating func synchronizeGeometryParameters(_ bindings: FormulaGeometryBindings?) {
        guard let bindings, var values = formulaParamValues else { return }
        for (index, value) in [(bindings.minDistance, minDistance),
                               (bindings.foldingLimit, foldingLimit),
                               (bindings.sphereRadius, sphereRadius),
                               (bindings.fractalScale, fractalScale)] {
            if let index, values.indices.contains(index) { values[index] = value }
        }
        formulaParamValues = values
    }
    
    /// Create with explicit values
    init(id: UUID = UUID(), name: String, duration: TimeInterval,
         minDistance: Float, foldingLimit: Float, sphereRadius: Float, fractalScale: Float,
         baseFractalIterations: Int = 9, baseMaxRaySteps: Int = 64,
            scale: Float = 1.0,
            position: SIMD3<Float>,
            detailScale: Float = 1.0,
            worldRotation: simd_quatf = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1),
            lightingMode: LightingMode? = nil,
            lightingPreset: LightingPreset? = nil,
            hueRotationEffect: HueRotationEffect? = nil,
            pulseEffect: PulseEffect? = nil,
            glowEffect: GlowEffect? = nil,
            bloomEffect: BloomEffect? = nil,
            fogEffect: FogEffect? = nil,
            gradientCycleEffect: GradientCycleEffect? = nil,
            musicReactiveConfig: AudioReactiveConfig? = nil,
         easingType: EasingFunction = .bezier, bezierHandle: BezierHandle = .easeInOut,
         formulaParamValues: [Float]? = nil) {
        self.id = id
        self.name = name
        self.duration = duration
        self.minDistance = minDistance
        self.foldingLimit = foldingLimit
        self.sphereRadius = sphereRadius
        self.fractalScale = fractalScale
        self.baseFractalIterations = baseFractalIterations
        self.baseMaxRaySteps = baseMaxRaySteps
        self.scale = scale
        self.positionX = position.x
        self.positionY = position.y
        self.positionZ = position.z
        self.detailScale = detailScale
        self.worldRotationX = worldRotation.imag.x
        self.worldRotationY = worldRotation.imag.y
        self.worldRotationZ = worldRotation.imag.z
        self.worldRotationW = worldRotation.real
        self.lightingMode = lightingMode
        self.lightingPreset = lightingPreset
        self.hueRotationEffect = hueRotationEffect
        self.pulseEffect = pulseEffect
        self.glowEffect = glowEffect
        self.bloomEffect = bloomEffect
        self.fogEffect = fogEffect
        self.gradientCycleEffect = gradientCycleEffect
        self.musicReactiveConfig = musicReactiveConfig
        self.easingType = easingType
        self.bezierHandle = bezierHandle
        self.formulaParamValues = formulaParamValues
    }
    
    /// Interpolate between two keyframes
    /// - Parameters:
    ///   - other: Target keyframe
    ///   - t: Progress 0...1
    /// - Returns: Interpolated keyframe (with this keyframe's id/name/duration)
    func interpolated(to other: AnimationKeyframe, t: Float) -> AnimationKeyframe {
        Self.sample(self, other, t: simd_clamp(t, 0, 1))
    }

    /// Shared channel evaluation; spline geometry uses its neighbors, while
    /// effects and optional overrides keep their historical two-point policy.
    fileprivate static func sample(_ a: Self, _ b: Self, t: Float,
                                   neighbors: (Self, Self)? = nil) -> Self {
        var result = a
        result.easingType = .bezier
        result.bezierHandle = .easeInOut
        for channel in KeyframeChannel.all {
            channel.sample(&result, a, b, t)
            if let path = channel.splinePath, let (before, after) = neighbors {
                result[keyPath: path] = CatmullRomSpline.interpolate(
                    before[keyPath: path], a[keyPath: path], b[keyPath: path], after[keyPath: path], t: t)
            }
        }
        result.worldRotation = simd_slerp(a.worldRotation, b.worldRotation, simd_clamp(t, 0, 1)).normalized
        return result
    }

    /// Apply optional presentation lanes before the batched geometry/audio writes.
    /// Raw-keyframe gates must compare the previous input, never music-modulated
    /// settings. A nil lane clears that comparison when this frame is retained.
    func applyVisualOverrides(to settings: RenderSettings, previous: Self?) {
        for channel in KeyframeChannel.all { channel.apply(self, settings, previous) }
        let music = musicReactiveConfig ?? AudioReactiveConfig()
        if settings.audioReactiveConfig != music { settings.audioReactiveConfig = music }
    }

    fileprivate var shownGradientStops: [GradientStop]? { gradientPreset.map { $0.makeGradient().stops } ?? gradientStops }

    /// Where this keyframe's coloring sits between the orbit trap (0) and the iterations (1), for the mappings that lie there.
    fileprivate var trapToIterations: Float? {
        switch colorMappingMode {
        case .orbitTrap: 0
        case .iterations: 1
        case .blended: colorMix
        default: nil
        }
    }

    // Backward-compatible coding support: old scenes may not contain detail transform keys.
    enum CodingKeys: String, CodingKey {
        case id, name, duration
        case minDistance, foldingLimit, sphereRadius, fractalScale
        case baseFractalIterations, baseMaxRaySteps
        case scale
        case positionX, positionY, positionZ
        case detailScale
        case worldRotationX, worldRotationY, worldRotationZ, worldRotationW
        case lightingMode, lightingPreset
        case hueRotationEffect, pulseEffect, glowEffect, bloomEffect, fogEffect, gradientCycleEffect
        case colorMappingMode = "colorMappingMode"
        case gradientRepeat = "gradientRepeat"
        case gradientOffset = "gradientOffset"
        case gradientSmoothing = "gradientSmoothing"
        case colorSchemeSaturation, colorSchemeContrast, colorSchemeGamma
        case colorSchemeVibrance, colorSchemeCurve, colorSchemeShadows, colorSchemeHighlights
        case lightingSoftness
        case gradientPreset = "gradientPreset"
        case gradientStops, colorMix, aoStrength
        case musicReactiveConfig
        case formulaParamValues
        case easingType, bezierHandle
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(UUID.self, forKey: .id)
        self.name = try c.decode(String.self, forKey: .name)
        self.duration = try c.decode(TimeInterval.self, forKey: .duration)
        // The shape/quality fields were required (`decode`): a `.threshanim`
        // missing ANY one key rejected the whole scene — the exact bug class
        // the one-level-up AnimationScene decoder already fixed. Fall back to
        // the engine defaults and clamp the budget fields to their specs.
        self.minDistance = try c.decodeIfPresent(Float.self, forKey: .minDistance) ?? 0.8
        self.foldingLimit = try c.decodeIfPresent(Float.self, forKey: .foldingLimit) ?? 1.0
        self.sphereRadius = try c.decodeIfPresent(Float.self, forKey: .sphereRadius) ?? 0.5
        self.fractalScale = try c.decodeIfPresent(Float.self, forKey: .fractalScale) ?? 2.8
        self.baseFractalIterations = try c.decodeIfPresent(Int.self, forKey: .baseFractalIterations)
            .map { max(ControlCatalog.iterations.allowedIntegerRange.lowerBound,
                       min(ControlCatalog.iterations.allowedIntegerRange.upperBound, $0)) } ?? 9
        self.baseMaxRaySteps = try c.decodeIfPresent(Int.self, forKey: .baseMaxRaySteps)
            .map { max(ControlCatalog.maxRaySteps.allowedIntegerRange.lowerBound,
                       min(ControlCatalog.maxRaySteps.allowedIntegerRange.upperBound, $0)) } ?? 64
        self.scale = try c.decodeIfPresent(Float.self, forKey: .scale) ?? 1.0
        self.positionX = try c.decodeIfPresent(Float.self, forKey: .positionX) ?? 0.0
        self.positionY = try c.decodeIfPresent(Float.self, forKey: .positionY) ?? 0.0
        self.positionZ = try c.decodeIfPresent(Float.self, forKey: .positionZ) ?? 0.0

        self.detailScale = try c.decodeIfPresent(Float.self, forKey: .detailScale) ?? 1.0
        self.worldRotationX = try c.decodeIfPresent(Float.self, forKey: .worldRotationX) ?? 0.0
        self.worldRotationY = try c.decodeIfPresent(Float.self, forKey: .worldRotationY) ?? 0.0
        self.worldRotationZ = try c.decodeIfPresent(Float.self, forKey: .worldRotationZ) ?? 0.0
        self.worldRotationW = try c.decodeIfPresent(Float.self, forKey: .worldRotationW) ?? 1.0

        self.lightingMode = try c.decodeIfPresent(LightingMode.self, forKey: .lightingMode)
        self.lightingPreset = try c.decodeIfPresent(LightingPreset.self, forKey: .lightingPreset)
        self.hueRotationEffect = try c.decodeIfPresent(HueRotationEffect.self, forKey: .hueRotationEffect)
        self.pulseEffect = try c.decodeIfPresent(PulseEffect.self, forKey: .pulseEffect)
        self.glowEffect = try c.decodeIfPresent(GlowEffect.self, forKey: .glowEffect)
        self.bloomEffect = try c.decodeIfPresent(BloomEffect.self, forKey: .bloomEffect)
        self.fogEffect = try c.decodeIfPresent(FogEffect.self, forKey: .fogEffect)
        self.gradientCycleEffect = try c.decodeIfPresent(GradientCycleEffect.self, forKey: .gradientCycleEffect)
        self.colorMappingMode = try c.decodeIfPresent(ColorMappingMode.self, forKey: .colorMappingMode)
        self.gradientRepeat = try c.decodeIfPresent(Float.self, forKey: .gradientRepeat)
        self.gradientOffset = try c.decodeIfPresent(Float.self, forKey: .gradientOffset)
        self.gradientSmoothing = try c.decodeIfPresent(Float.self, forKey: .gradientSmoothing)
        self.colorSchemeSaturation = try c.decodeIfPresent(Float.self, forKey: .colorSchemeSaturation)
        self.colorSchemeContrast = try c.decodeIfPresent(Float.self, forKey: .colorSchemeContrast)
        self.colorSchemeGamma = try c.decodeIfPresent(Float.self, forKey: .colorSchemeGamma)
        self.colorSchemeVibrance = try c.decodeIfPresent(Float.self, forKey: .colorSchemeVibrance)
        self.colorSchemeCurve = try c.decodeIfPresent(Float.self, forKey: .colorSchemeCurve)
        self.colorSchemeShadows = try c.decodeIfPresent(Float.self, forKey: .colorSchemeShadows)
        self.colorSchemeHighlights = try c.decodeIfPresent(Float.self, forKey: .colorSchemeHighlights)
        self.lightingSoftness = try c.decodeIfPresent(Float.self, forKey: .lightingSoftness)
        self.gradientPreset = try c.decodeIfPresent(GradientPreset.self, forKey: .gradientPreset)
        self.gradientStops = try c.decodeIfPresent([GradientStop].self, forKey: .gradientStops)
        self.colorMix = try c.decodeIfPresent(Float.self, forKey: .colorMix)
        self.aoStrength = try c.decodeIfPresent(Float.self, forKey: .aoStrength)
        self.musicReactiveConfig = try c.decodeIfPresent(AudioReactiveConfig.self, forKey: .musicReactiveConfig)
        self.formulaParamValues = try c.decodeIfPresent([Float].self, forKey: .formulaParamValues)

        self.easingType = try c.decodeIfPresent(EasingFunction.self, forKey: .easingType) ?? .bezier
        self.bezierHandle = try c.decodeIfPresent(BezierHandle.self, forKey: .bezierHandle) ?? .easeInOut
    }


}

// MARK: - Animation Scene

// MARK: - Song Attachment

/// A song linked to a scene so it auto-plays when the animation starts.
///
/// `other` deliberately carries the provider's machine-readable ID verbatim.
/// Scenes can therefore survive a provider being unavailable in this build (or
/// added by a later build) without being silently rewritten as Apple Music.
enum SongSource: Codable, Equatable, Hashable, RawRepresentable {
    case appleMusic
    case spotify
    case other(String)

    /// The corresponding `MusicServiceProvider.serviceID`.
    var serviceID: String {
        switch self {
        case .appleMusic: return "appleMusic"
        case .spotify: return "spotify"
        case .other(let serviceID): return serviceID
        }
    }

    /// Retains the raw-string API the previous string-backed enum exposed.
    var rawValue: String { serviceID }

    /// Map from a `MusicServiceProvider.serviceID`.
    ///
    /// Known IDs get stable enum cases; every non-empty future ID is preserved
    /// as an opaque value for lossless scene persistence.
    init?(serviceID: String) {
        self.init(rawValue: serviceID)
    }

    init?(rawValue: String) {
        guard !rawValue.isEmpty else { return nil }

        switch rawValue {
        case "appleMusic": self = .appleMusic
        case "spotify": self = .spotify
        default: self = .other(rawValue)
        }
    }

    /// Alias that makes intent clear at call sites which only need to retain
    /// an as-yet unsupported provider ID.
    static func unknown(_ serviceID: String) -> SongSource {
        .other(serviceID)
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let serviceID = try container.decode(String.self)
        guard let source = SongSource(serviceID: serviceID) else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "SongSource service ID must not be empty"
            )
        }
        self = source
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(serviceID)
    }
}

/// Persistable song reference attached to an animation scene.
///
/// Stores `trackIDs` — an **ordered** list of `UnifiedTrackID`s, one per
/// service where the song was found. The first element is the original
/// capture service; the rest are cross-matched alternatives. On playback
/// the system walks this list (reordered by the user's service priority)
/// until one succeeds.
struct SongAttachment: Codable, Equatable {
    var source: SongSource
    var title: String
    var artist: String

    // ── Multi-service IDs (canonical) ─────────────────────────────────────
    /// Ordered list of service-specific identifiers for this song.
    /// The first entry is the original capture source. Additional entries
    /// are cross-matched alternatives for fallback playback.
    var trackIDs: [UnifiedTrackID]

    /// Convenience: the primary (first) track ID.
    var trackID: UnifiedTrackID { trackIDs[0] }

    // ── Legacy fields (backward compat) ──────────────────────────────────
    var appleMusicID: String?
    var spotifyURI: String?

    // ── Primary initializer (multi-service) ──────────────────────────────
    init(trackIDs: [UnifiedTrackID], title: String, artist: String) {
        precondition(!trackIDs.isEmpty, "SongAttachment requires at least one trackID")
        self.trackIDs = trackIDs
        self.source = SongSource(serviceID: trackIDs[0].serviceID) ?? .appleMusic
        self.title = title
        self.artist = artist
        // Populate legacy fields for round-trip safety.
        for tid in trackIDs {
            switch tid.serviceID {
            case "appleMusic": self.appleMusicID = tid.nativeID
            case "spotify": self.spotifyURI = tid.nativeID
            default: break
            }
        }
    }

    /// Convenience: single-ID initializer (delegates to multi-ID).
    init(trackID: UnifiedTrackID, title: String, artist: String) {
        self.init(trackIDs: [trackID], title: title, artist: artist)
    }

    // ── Custom Codable for backward compatibility ──────────────────────
    enum CodingKeys: String, CodingKey {
        case source, title, artist, trackID, trackIDs
        case appleMusicID, spotifyURI
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        title  = try c.decode(String.self, forKey: .title)
        artist = try c.decode(String.self, forKey: .artist)
        appleMusicID = try c.decodeIfPresent(String.self, forKey: .appleMusicID)
        spotifyURI = try c.decodeIfPresent(String.self, forKey: .spotifyURI)

        // A missing or malformed source was possible in earlier scene files.
        // Keep a valid source exactly as saved; otherwise derive it from the
        // primary generic ID once that has been decoded below.
        let persistedSource = try? c.decode(SongSource.self, forKey: .source)

        // 1) Prefer trackIDs array if present (new format)
        if let ids = try? c.decode([UnifiedTrackID].self, forKey: .trackIDs), !ids.isEmpty {
            trackIDs = ids
        }
        // 2) Fall back to single trackID (previous format)
        else if let tid = try? c.decode(UnifiedTrackID.self, forKey: .trackID) {
            trackIDs = [tid]
        }
        // 3) Synthesize from legacy fields (oldest format)
        else {
            var legacyIDs: [UnifiedTrackID] = []

            // Keep the capture source first, matching the canonical
            // `trackIDs` ordering used for playback preference.
            if persistedSource == .spotify {
                if let spotifyURI, !spotifyURI.isEmpty {
                    legacyIDs.append(UnifiedTrackID(serviceID: "spotify", nativeID: spotifyURI))
                }
                if let appleMusicID, !appleMusicID.isEmpty {
                    legacyIDs.append(UnifiedTrackID(serviceID: "appleMusic", nativeID: appleMusicID))
                }
            } else {
                if let appleMusicID, !appleMusicID.isEmpty {
                    legacyIDs.append(UnifiedTrackID(serviceID: "appleMusic", nativeID: appleMusicID))
                }
                if let spotifyURI, !spotifyURI.isEmpty {
                    legacyIDs.append(UnifiedTrackID(serviceID: "spotify", nativeID: spotifyURI))
                }
            }

            // Historical Apple Music attachments always carried
            // `appleMusicID`. Preserve the former empty-ID fallback for a
            // corrupt/incomplete legacy attachment, while retaining its source
            // rather than converting a future provider to Apple Music.
            if legacyIDs.isEmpty {
                let fallbackSource = persistedSource ?? .appleMusic
                legacyIDs = [UnifiedTrackID(serviceID: fallbackSource.serviceID, nativeID: "")]
            }

            trackIDs = legacyIDs
        }

        source = persistedSource
            ?? SongSource(serviceID: trackIDs[0].serviceID)
            ?? .appleMusic
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(source, forKey: .source)
        try c.encode(title, forKey: .title)
        try c.encode(artist, forKey: .artist)
        try c.encode(trackIDs, forKey: .trackIDs)
        // Also write single trackID for forward compat with older builds
        try c.encode(trackID, forKey: .trackID)
        try c.encodeIfPresent(appleMusicID, forKey: .appleMusicID)
        try c.encodeIfPresent(spotifyURI, forKey: .spotifyURI)
    }
}

/// A scene is a sequence of keyframes that play in order.
/// Think of it like a CSS @keyframes animation.
struct AnimationScene: Codable, Identifiable, Equatable, Sendable {
    /// Version 1 uses explicit formula slots as the canonical bound geometry
    /// values. Older built-in animations used the dedicated geometry fields.
    var geometryParameterVersion: Int = 1
    private(set) var id: UUID
    var name: String
    /// User-authored labels used to build flexible collections in Explore.
    /// Empty for scenes written before tagging was introduced.
    var tags: [String]
    /// Platform gate — see `PlatformVisibility`. Optional so files written
    /// before the field existed decode to `nil` after the legacy-tag shim.
    var platformVisibility: PlatformVisibility?
    /// Folder category this file was last saved into, relative to `Animations/`.
    var categoryPath: [String]?
    var keyframes: [AnimationKeyframe]
    var isLooping: Bool
    /// Playback direction/mode for this scene — forward, reverse, or ping-pong.
    /// Defaults to `.forward` for backward compatibility with existing saved scenes.
    var playbackMode: AnimationPlaybackMode
    var createdAt: Date
    var modifiedAt: Date
    
    /// The fractal type this scene was authored for.
    /// Restored on playback so the scene always renders with the correct fractal.
    var fractalType: FractalModelType?

    /// Canonical scene-owned state captured when the animation is authored.
    /// Keyframes animate their focused lanes over this baseline. Optional so
    /// every existing `.threshanim` continues to decode through the legacy
    /// scene-level fields below.
    var baseline: SceneState?
    
    // ═══════════════════════════════════════════════════════════════════════════
    // COLOR / GRADIENT — scene-level defaults (applied once at start)
    // Per-keyframe overrides can override these for individual segments.
    // ═══════════════════════════════════════════════════════════════════════════
    var gradientPreset: GradientPreset?
    var colorMappingMode: ColorMappingMode?
    var gradientRepeat: Float?
    var gradientOffset: Float?
    var gradientSmoothing: Float?
    var colorSchemeSaturation: Float?
    var colorSchemeContrast: Float?
    var colorSchemeGamma: Float?
    var colorSchemeVibrance: Float?
    var colorSchemeCurve: Float?
    var colorSchemeShadows: Float?
    var colorSchemeHighlights: Float?
    var lightingSoftness: Float?

    // ═══════════════════════════════════════════════════════════════════════════
    // SAFETY BUBBLE / BLEND WINDOW — scene-level settings
    // These are applied once when the scene starts playing, not interpolated.
    // ═══════════════════════════════════════════════════════════════════════════
    var safetyBubbleEnabled: Bool?
    var safetyBubbleRadius: Float?
    var safetyBubbleShape: Float?
    var safetyBubbleBlend: Float?

    /// Scene-level domain transforms. Missing/nil means "no transforms" so
    /// animation playback does not inherit the previous scene's transform stack.
    var spaceWarpOps: [SpaceWarpOpValue]?

    /// Explicit visionOS presentation override. `true` makes this scene open in
    /// Mixed; nil/false preserves the user's selected Immersive/Window/Mixed mode.
    var mixedModeScene: Bool?
    
    /// Optional song that auto-plays when this scene starts
    var attachedSong: SongAttachment?

    /// Optional playback speed override applied when starting this scene from the beginning.
    var playbackSpeedOverride: Double?

    /// Pre-end damping controls for attached-song scenes.
    /// `songFadeOutOffset`: hold a near-stopped state this many seconds before the end.
    /// `songFadeOutDuration`: ramp down shape-stream velocity before reaching the offset window.
    var songFadeOutDuration: TimeInterval?
    var songFadeOutOffset: TimeInterval?

    /// Optional embedded distance estimator + parameter metadata.
    /// When present, the scene is self-contained: the renderer compiles the embedded
    /// Metal source at load time and renders via `FractalModelType.custom` instead of
    /// a built-in formula. Older app versions ignore this field.
    var embeddedFormula: EmbeddedFormula?

    /// Transient back-compat flag (NOT persisted — omitted from CodingKeys). True
    /// when this scene was authored as the folded-away "mandelboxSphereProjection"
    /// type. On playback, the renderer enables the Space-tab "Sphere Projection"
    /// and drives its blend/radius from each keyframe's formula params[4]/[5] so the
    /// legacy look reproduces under base `.mandelbox`.
    var legacyMandelboxSphereProjection: Bool = false

    /// Persisted keys. Declared explicitly so the transient
    /// `legacyMandelboxSphereProjection` flag stays out of the on-disk format
    /// (the synthesized init/encode reference these only).
    private enum CodingKeys: String, CodingKey {
        case geometryParameterVersion
        case id, name, tags, platformVisibility, categoryPath, keyframes, isLooping, playbackMode, createdAt, modifiedAt
        case fractalType, baseline, gradientPreset, colorMappingMode, gradientRepeat
        case gradientOffset, gradientSmoothing
        case colorSchemeSaturation, colorSchemeContrast, colorSchemeGamma
        case colorSchemeVibrance, colorSchemeCurve, colorSchemeShadows, colorSchemeHighlights
        case lightingSoftness
        case safetyBubbleEnabled, safetyBubbleRadius, safetyBubbleShape, safetyBubbleBlend
        case spaceWarpOps, mixedModeScene
        case attachedSong, playbackSpeedOverride, songFadeOutDuration, songFadeOutOffset
        case embeddedFormula
    }

    /// Total duration of the scene (sum of all keyframe durations)
    var totalDuration: TimeInterval {
        keyframes.reduce(0) { $0 + $1.duration }
    }
    
    /// Create a new empty scene
    init(name: String = "New Scene") {
        self.id = UUID()
        self.name = name
        self.tags = []
        self.keyframes = []
        self.isLooping = true
        self.playbackMode = .forward
        self.createdAt = Date()
        self.modifiedAt = Date()
        self.baseline = nil
        self.spaceWarpOps = nil
        self.mixedModeScene = nil
    }
    
    /// Create scene with initial keyframe from current settings
    init(name: String, initialKeyframe: AnimationKeyframe, fractalType: FractalModelType? = nil) {
        self.id = UUID()
        self.name = name
        self.tags = []
        self.keyframes = [initialKeyframe]
        self.isLooping = true
        self.playbackMode = .forward
        self.createdAt = Date()
        self.modifiedAt = Date()
        self.fractalType = fractalType
        self.baseline = nil
        self.spaceWarpOps = nil
        self.mixedModeScene = nil
    }

    /// A new animation with everything of this one but its keyframes, and no folder yet.
    func copied(with keyframes: [AnimationKeyframe]) -> AnimationScene {
        var copy = self
        copy.id = UUID(); copy.keyframes = keyframes; copy.categoryPath = nil
        copy.createdAt = Date(); copy.modifiedAt = copy.createdAt
        return copy
    }

    // Custom Codable for backward compatibility: old saved scenes without
    // "playbackMode" default to .forward so they decode without error.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id             = try c.decode(UUID.self, forKey: .id)
        name           = try c.decode(String.self, forKey: .name)
        let rawTags    = try c.decodeIfPresent([String].self, forKey: .tags) ?? []
        // Same legacy-tag shim as FractalPreset: reserved tags encoded platform
        // visibility, so hide them from the user tag list and derive the field.
        tags           = rawTags.filter { !PlatformVisibility.isReservedTag($0) }
        platformVisibility = try c.decodeIfPresent(PlatformVisibility.self, forKey: .platformVisibility)
            ?? PlatformVisibility.fromLegacyTags(rawTags)
        categoryPath   = try c.decodeIfPresent([String].self, forKey: .categoryPath)
        keyframes      = try c.decode([AnimationKeyframe].self, forKey: .keyframes)
        isLooping      = try c.decode(Bool.self, forKey: .isLooping)
        playbackMode   = (try? c.decode(AnimationPlaybackMode.self, forKey: .playbackMode)) ?? .forward
        // Decode the timestamps resiliently: `modifiedAt` postdates the original
        // format, and some older exports (e.g. Ambient_Blur.threshanim) omit it
        // entirely. Requiring it here threw `keyNotFound` on the EXTERNAL open
        // path (AppModel.openExternalFile -> AnimationManager.decodeScene), so a
        // user opening such a file from Finder/Files saw "Could not read …".
        // The bundled-default loader already patches this inline before decoding
        // (see AnimationScene.cachedScenes); doing it at the model level fixes
        // every decode path at once. Fall back across the two dates, then to now.
        let decodedCreatedAt  = try c.decodeIfPresent(Date.self, forKey: .createdAt)
        let decodedModifiedAt = try c.decodeIfPresent(Date.self, forKey: .modifiedAt)
        createdAt      = decodedCreatedAt ?? decodedModifiedAt ?? Date()
        modifiedAt     = decodedModifiedAt ?? decodedCreatedAt ?? Date()
        // Peek the raw fractalType marker before it maps through the back-compat
        // alias, so a legacy "mandelboxSphereProjection" animation can re-enable the
        // Space-tab Sphere Projection on playback (the type itself decodes to
        // `.mandelbox`).
        if let str = try? c.decode(String.self, forKey: .fractalType) {
            legacyMandelboxSphereProjection = (str == "mandelboxSphereProjection")
        } else if let raw = try? c.decode(Int32.self, forKey: .fractalType) {
            legacyMandelboxSphereProjection = (raw == 21)
        }
        // The dedicated MSP type drove its Mandelbox SHAPE from each keyframe's
        // formula params[0..3] (MinDistance/FoldingLimit/SphereRadius/Scale); the
        // keyframe's top-level shape fields stayed at catalog defaults. Base
        // Mandelbox reads shape from those top-level fields, so copy params[0..3]
        // across here — otherwise the animation plays back a default box with
        // projection instead of the authored form. Done at decode time so keyframe
        // interpolation and applyKeyframe use the corrected shape automatically.
        // (See FractalPreset.init for the matching still-scene migration.)
        if legacyMandelboxSphereProjection {
            for i in keyframes.indices {
                guard let v = keyframes[i].formulaParamValues, v.count > 3 else { continue }
                keyframes[i].minDistance = v[0]
                keyframes[i].foldingLimit = v[1]
                keyframes[i].sphereRadius = v[2]
                keyframes[i].fractalScale = v[3]
            }
        }
        fractalType    = try c.decodeIfPresent(FractalModelType.self, forKey: .fractalType)
        baseline       = try c.decodeIfPresent(SceneState.self, forKey: .baseline)
        gradientPreset = try c.decodeIfPresent(GradientPreset.self, forKey: .gradientPreset)
        colorMappingMode = try c.decodeIfPresent(ColorMappingMode.self, forKey: .colorMappingMode)
        gradientRepeat   = try c.decodeIfPresent(Float.self, forKey: .gradientRepeat)
        gradientOffset   = try c.decodeIfPresent(Float.self, forKey: .gradientOffset)
        gradientSmoothing = try c.decodeIfPresent(Float.self, forKey: .gradientSmoothing)
        colorSchemeSaturation = try c.decodeIfPresent(Float.self, forKey: .colorSchemeSaturation)
        colorSchemeContrast   = try c.decodeIfPresent(Float.self, forKey: .colorSchemeContrast)
        colorSchemeGamma      = try c.decodeIfPresent(Float.self, forKey: .colorSchemeGamma)
        colorSchemeVibrance   = try c.decodeIfPresent(Float.self, forKey: .colorSchemeVibrance)
        colorSchemeCurve      = try c.decodeIfPresent(Float.self, forKey: .colorSchemeCurve)
        colorSchemeShadows    = try c.decodeIfPresent(Float.self, forKey: .colorSchemeShadows)
        colorSchemeHighlights = try c.decodeIfPresent(Float.self, forKey: .colorSchemeHighlights)
        lightingSoftness      = try c.decodeIfPresent(Float.self, forKey: .lightingSoftness)
        safetyBubbleEnabled   = try c.decodeIfPresent(Bool.self,  forKey: .safetyBubbleEnabled)
        safetyBubbleRadius    = try c.decodeIfPresent(Float.self, forKey: .safetyBubbleRadius)
        safetyBubbleShape     = try c.decodeIfPresent(Float.self, forKey: .safetyBubbleShape)
        safetyBubbleBlend     = try c.decodeIfPresent(Float.self, forKey: .safetyBubbleBlend)
        // Animation documents are an external input lane like scene files: a
        // hand-edited/corrupt file may split a repeat group's contiguous run,
        // which the editor and GPU packer are only trusted to receive healed
        // (see `normalizingGroupContiguity`).
        spaceWarpOps          = try c.decodeIfPresent([SpaceWarpOpValue].self, forKey: .spaceWarpOps)?
            .normalizingGroupContiguity()
        mixedModeScene        = try c.decodeIfPresent(Bool.self, forKey: .mixedModeScene)
        attachedSong          = try c.decodeIfPresent(SongAttachment.self, forKey: .attachedSong)
        playbackSpeedOverride = try c.decodeIfPresent(Double.self, forKey: .playbackSpeedOverride)
        songFadeOutDuration   = try c.decodeIfPresent(TimeInterval.self, forKey: .songFadeOutDuration)
        songFadeOutOffset     = try c.decodeIfPresent(TimeInterval.self, forKey: .songFadeOutOffset)
        if let formula = try c.decodeIfPresent(EmbeddedFormula.self, forKey: .embeddedFormula) {
            // An animation always embeds, so a reference here is a damaged
            // file: `validate` refuses it by name.
            try formula.validate()
            // A custom space warp rides the scene's existing fractal. Only a
            // distance-estimator payload selects the `.custom` fractal model.
            if let primitive = formula.bundledConstructionPrimitiveKind {
                let params = primitive.bundledFormulaParams
                let values = (0..<16).map {
                    FormulaCatalog.getParam(params, index: $0)
                }
                // Files that already use the primitive's own slots keep the
                // sizes and shell they were saved with.
                let isCurrent = fractalType == .constructionPrimitive
                fractalType = .constructionPrimitive
                if !isCurrent || baseline?.geometry.fractalType != .constructionPrimitive {
                    baseline?.geometry.fractalType = .constructionPrimitive
                    baseline?.geometry.formulaParams = params
                }
                for index in keyframes.indices where !isCurrent || keyframes[index].formulaParamValues == nil {
                    keyframes[index].formulaParamValues = values
                }
            } else if formula.effectKind == .fractal {
                fractalType = .custom
            }
            embeddedFormula = formula
        } else {
            embeddedFormula = nil
        }
        // Normalize the old storage convention once at the file boundary;
        // playback then uses the same parameter contract for every formula.
        if (try c.decodeIfPresent(Int.self, forKey: .geometryParameterVersion) ?? 0) < 1,
           embeddedFormula?.effectKind != .fractal,
           let type = fractalType ?? baseline?.geometry.fractalType, type != .custom,
           let bindings = type.descriptor.geometryBindings {
            for index in keyframes.indices {
                keyframes[index].synchronizeGeometryParameters(bindings)
            }
        }
    }
    
    /// Remove keyframe at index
    mutating func removeKeyframe(at index: Int) {
        guard keyframes.indices.contains(index) else { return }
        keyframes.remove(at: index)
        modifiedAt = Date()
    }
    
    /// Move keyframe from one index to another
    mutating func moveKeyframe(from source: IndexSet, to destination: Int) {
        keyframes.move(fromOffsets: source, toOffset: destination)
        modifiedAt = Date()
    }
}

// MARK: - Animation Playback State

/// Current state of animation playback
enum AnimationPlaybackState: Equatable {
    case stopped
    case playing
    case paused
}

/// Direction/mode for scene playback. Saved per-scene.
enum AnimationPlaybackMode: String, Codable, CaseIterable, Equatable, Sendable {
    case forward   // default: KF 0 → 1 → 2 → … → N → 0 (loop)
    case reverse   // KF N → N-1 → … → 0 → N (loop)
    case pingPong  // KF 0 → N → 0 → N … (bounces at each end)

    var displayName: String {
        switch self {
        case .forward:  return String(localized: "Forward")
        case .reverse:  return String(localized: "Reverse")
        case .pingPong: return String(localized: "Ping-Pong")
        }
    }

    var icon: String {
        switch self {
        case .forward:  return "play.fill"
        case .reverse:  return "backward.fill"
        case .pingPong: return "arrow.left.arrow.right"
        }
    }
}

/// Represents the current position in an animation
struct AnimationPlayhead {
    var sceneID: UUID?
    var currentKeyframeIndex: Int = 0
    var elapsedInSegment: TimeInterval = 0  // Time elapsed in current segment
    var state: AnimationPlaybackState = .stopped
    /// Ping-pong direction: true = moving toward higher indices, false = moving toward lower.
    /// Also used for .reverse init (starts false) and .forward (always true, ignored).
    var isGoingForward: Bool = true

    /// Reset to beginning
    mutating func reset() {
        currentKeyframeIndex = 0
        elapsedInSegment = 0
    }
}

// MARK: - Easing Functions

/// Easing functions for smooth interpolation
enum EasingFunction: String, Codable, CaseIterable {
    case linear
    case easeIn
    case easeOut
    case easeInOut
    case smooth  // Catmull-Rom spline - maintains velocity through keyframes
    case bezier  // Cubic Bezier - per-keyframe custom curves
    
    var displayName: String {
        switch self {
        case .linear: return String(localized: "Linear")
        case .easeIn: return String(localized: "Ease In")
        case .easeOut: return String(localized: "Ease Out")
        case .easeInOut: return String(localized: "Ease In/Out")
        case .smooth: return String(localized: "Smooth (Spline)")
        case .bezier: return String(localized: "Bezier Curve")
        }
    }
    
    var icon: String {
        switch self {
        case .linear: return "line.diagonal"
        case .easeIn: return "arrow.right"
        case .easeOut: return "arrow.down.right"
        case .easeInOut: return "arrow.left.and.right"
        case .smooth: return "waveform.path"
        case .bezier: return "point.topleft.down.to.point.bottomright.curvepath"
        }
    }
    
    /// Whether this easing uses spline interpolation (needs multiple keyframes)
    var usesSplineInterpolation: Bool {
        self == .smooth
    }
    
    /// Whether this easing uses per-keyframe Bezier handles
    var usesBezierHandles: Bool {
        self == .bezier
    }
    
    /// Apply the easing function to a linear t (0-1).
    /// For .bezier, use CubicBezier.evaluate() with the keyframe's handle instead.
    func apply(_ t: Float) -> Float {
        switch self {
        case .linear:
            return t
        case .easeIn:
            return t * t
        case .easeOut:
            return 1 - (1 - t) * (1 - t)
        case .easeInOut:
            return t < 0.5 ? 2 * t * t : 1 - pow(-2 * t + 2, 2) / 2
        case .smooth:
            // For smooth mode, t is used directly in Catmull-Rom interpolation
            // This case shouldn't be called directly - see spline interpolation
            return t
        case .bezier:
            // Bezier needs a handle; fallback to easeInOut when called without one
            return CubicBezier.evaluate(t, handle: .easeInOut)
        }
    }
}

// MARK: - Catmull-Rom Spline Interpolation

/// Captured lanes and their interpolation policy. Quaternion components are
/// captured verbatim; sampling uses the normalized quaternion as one channel.
private struct KeyframeChannel: Sendable {
    private enum WritePolicy { case always, liveValue, keyframeValue }
    var apply: @Sendable (AnimationKeyframe, RenderSettings, AnimationKeyframe?) -> Void = { _, _, _ in }
    let capture: @Sendable (inout AnimationKeyframe, SceneState) -> Void
    let sample: @Sendable (inout AnimationKeyframe, AnimationKeyframe, AnimationKeyframe, Float) -> Void
    var splinePath: (WritableKeyPath<AnimationKeyframe, Float> & Sendable)?

    private init<Value: Sendable>(
        _ path: WritableKeyPath<AnimationKeyframe, Value> & Sendable,
        from source: KeyPath<SceneState, Value> & Sendable,
        blend: @escaping @Sendable (Value, Value, Float) -> Value = { $2 < 0.5 ? $0 : $1 },
        write: @escaping @Sendable (Value, RenderSettings) -> Void = { _, _ in }
    ) {
        apply = { frame, settings, _ in write(frame[keyPath: path], settings) }
        capture = { $0[keyPath: path] = $1[keyPath: source] }
        sample = { $0[keyPath: path] = blend($1[keyPath: path], $2[keyPath: path], $3) }
    }

    private static func continuous(
        _ path: WritableKeyPath<AnimationKeyframe, Float> & Sendable,
        from source: KeyPath<SceneState, Float> & Sendable
    ) -> Self {
        var channel = Self(path, from: source, blend: { $0 + ($1 - $0) * $2 })
        channel.splinePath = path
        return channel
    }

    private static func optional<Value: Equatable & Sendable>(
        _ path: WritableKeyPath<AnimationKeyframe, Value?> & Sendable,
        from source: KeyPath<SceneState, Value> & Sendable,
        blend: @escaping @Sendable (Value?, Value?, Float) -> Value? = { $2 < 0.5 ? $0 : $1 },
        writingTo setting: (ReferenceWritableKeyPath<RenderSettings, Value> & Sendable)? = nil,
        policy: WritePolicy = .always,
        normalize: @escaping @Sendable (Value) -> Value = { $0 }
    ) -> Self {
        var channel = Self(capture: { $0[keyPath: path] = $1[keyPath: source] },
                           sample: { $0[keyPath: path] = blend($1[keyPath: path], $2[keyPath: path], $3) })
        if let setting {
            channel.apply = { frame, settings, previous in
                guard let value = frame[keyPath: path] else { return }
                switch policy {
                case .always: break
                case .liveValue: guard settings[keyPath: setting] != value else { return }
                case .keyframeValue: guard previous?[keyPath: path] != value else { return }
                }
                settings[keyPath: setting] = normalize(value)
            }
        }
        return channel
    }

    private init(capture: @escaping @Sendable (inout AnimationKeyframe, SceneState) -> Void,
                 sample: @escaping @Sendable (inout AnimationKeyframe, AnimationKeyframe, AnimationKeyframe, Float) -> Void,
                 apply: @escaping @Sendable (AnimationKeyframe, RenderSettings, AnimationKeyframe?) -> Void = { _, _, _ in }) {
        self.capture = capture
        self.sample = sample
        self.apply = apply
    }

    static let all: [Self] = [
        .continuous(\.minDistance, from: \.geometry.minDistance),
        .continuous(\.foldingLimit, from: \.geometry.foldingLimit),
        .continuous(\.sphereRadius, from: \.geometry.sphereRadius),
        .continuous(\.fractalScale, from: \.geometry.fractalScale),
        .continuous(\.scale, from: \.geometry.scale),
        .continuous(\.detailScale, from: \.geometry.detailScale),
        .continuous(\.positionX, from: \.geometry.position.x),
        .continuous(\.positionY, from: \.geometry.position.y),
        .continuous(\.positionZ, from: \.geometry.position.z),
        Self(\.worldRotationX, from: \.geometry.worldRotation.imag.x),
        Self(\.worldRotationY, from: \.geometry.worldRotation.imag.y),
        Self(\.worldRotationZ, from: \.geometry.worldRotation.imag.z),
        Self(\.worldRotationW, from: \.geometry.worldRotation.real),
        Self(\.baseFractalIterations, from: \.quality.baseFractalIterations),
        Self(\.baseMaxRaySteps, from: \.quality.baseMaxRaySteps),
        .optional(\.lightingMode, from: \.display.lightingMode,
                  writingTo: \RenderSettings.lightingMode, policy: .liveValue),
        .optional(\.lightingPreset, from: \.lighting.lightingPreset,
                  writingTo: \RenderSettings.lightingPreset, policy: .liveValue),
        .optional(\.hueRotationEffect, from: \.lighting.hueRotationEffect, blend: KeyframeLerp.lerpHue,
                  writingTo: \RenderSettings.hueRotationEffect, policy: .keyframeValue),
        .optional(\.pulseEffect, from: \.lighting.pulseEffect, blend: KeyframeLerp.lerpPulse,
                  writingTo: \RenderSettings.pulseEffect, policy: .liveValue),
        .optional(\.glowEffect, from: \.lighting.glowEffect, blend: KeyframeLerp.lerpGlow,
                  writingTo: \RenderSettings.glowEffect, policy: .keyframeValue),
        .optional(\.bloomEffect, from: \.lighting.bloomEffect, blend: KeyframeLerp.lerpBloom,
                  writingTo: \RenderSettings.bloomEffect, policy: .keyframeValue),
        .optional(\.fogEffect, from: \.lighting.fogEffect, blend: KeyframeLerp.lerpFog,
                  writingTo: \RenderSettings.fogEffect, policy: .keyframeValue),
        .optional(\.gradientCycleEffect, from: \.lighting.gradientCycleEffect, blend: KeyframeLerp.lerpGradientCycle,
                  writingTo: \RenderSettings.gradientCycleEffect, policy: .liveValue),
        Self(\.gradientPreset, from: \.color.gradientState.gradientPreset, write: { preset, settings in
            if let preset, settings.gradientPreset != preset { settings.applyGradientPreset(preset) }
        }),
        // After the preset, which it takes the place of while two gradients blend.
        Self(capture: { keyframe, state in
            let gradient = state.color.gradientState
            keyframe.gradientStops = gradient.gradientPreset == nil ? gradient.gradient.stops : nil
        }, sample: { result, a, b, t in
            guard t > 0, t < 1, a.gradientPreset == nil || a.gradientPreset != b.gradientPreset,
                  let from = a.shownGradientStops, let to = b.shownGradientStops else {
                result.gradientStops = t < 0.5 ? a.gradientStops : b.gradientStops
                return
            }
            result.gradientPreset = nil
            result.gradientStops = KeyframeLerp.lerpStops(from, to, t: t)
        }, apply: { frame, settings, _ in
            if frame.gradientPreset == nil, let stops = frame.gradientStops { settings.setAnimatedGradientStops(stops) }
        }),
        .optional(\.colorMix, from: \.color.colorMix, blend: KeyframeLerp.lerpOpt,
                  writingTo: \RenderSettings.colorMix),
        .optional(\.aoStrength, from: \.color.aoStrength, blend: KeyframeLerp.lerpOpt,
                  writingTo: \RenderSettings.aoStrength),
        // Orbit trap and iterations are the two ends of the blended mapping, so between two of the three only the mix moves.
        Self(capture: { $0.colorMappingMode = $1.color.gradientState.gradient.mappingMode }, sample: { result, a, b, t in
            guard t > 0, t < 1, a.colorMappingMode != b.colorMappingMode,
                  let from = a.trapToIterations, let to = b.trapToIterations else {
                result.colorMappingMode = t < 0.5 ? a.colorMappingMode : b.colorMappingMode
                return
            }
            result.colorMappingMode = .blended
            result.colorMix = from + (to - from) * t
        }, apply: { frame, settings, _ in
            if let mode = frame.colorMappingMode { settings.colorMappingMode = mode }
        }),
        .optional(\.gradientRepeat, from: \.color.gradientState.gradient.repeatCount, blend: KeyframeLerp.lerpOpt,
                  writingTo: \RenderSettings.gradientRepeat),
        .optional(\.gradientOffset, from: \.color.gradientState.gradient.offset, blend: KeyframeLerp.lerpOpt,
                  writingTo: \RenderSettings.gradientOffset),
        .optional(\.gradientSmoothing, from: \.color.gradientState.gradient.smoothing, blend: KeyframeLerp.lerpOpt,
                  writingTo: \RenderSettings.gradientSmoothing),
        .optional(\.colorSchemeSaturation, from: \.color.colorSchemeSaturation, blend: KeyframeLerp.lerpOpt,
                  writingTo: \RenderSettings.colorSchemeSaturation, policy: .keyframeValue, normalize: { ControlCatalog.saturation.clamp($0) }),
        .optional(\.colorSchemeContrast, from: \.color.colorSchemeContrast, blend: KeyframeLerp.lerpOpt,
                  writingTo: \RenderSettings.colorSchemeContrast),
        .optional(\.colorSchemeGamma, from: \.color.colorSchemeGamma, blend: KeyframeLerp.lerpOpt,
                  writingTo: \RenderSettings.colorSchemeGamma),
        .optional(\.colorSchemeVibrance, from: \.color.colorSchemeVibrance, blend: KeyframeLerp.lerpOpt,
                  writingTo: \RenderSettings.colorSchemeVibrance),
        .optional(\.colorSchemeCurve, from: \.color.colorSchemeCurve, blend: KeyframeLerp.lerpOpt,
                  writingTo: \RenderSettings.colorSchemeCurve),
        .optional(\.colorSchemeShadows, from: \.color.colorSchemeShadows, blend: KeyframeLerp.lerpOpt,
                  writingTo: \RenderSettings.colorSchemeShadows),
        .optional(\.colorSchemeHighlights, from: \.color.colorSchemeHighlights, blend: KeyframeLerp.lerpOpt,
                  writingTo: \RenderSettings.colorSchemeHighlights),
        .optional(\.lightingSoftness, from: \.color.lightingSoftness, blend: KeyframeLerp.lerpOpt,
                  writingTo: \RenderSettings.lightingSoftness),
        .optional(\.musicReactiveConfig, from: \.audioReactive),
        Self(capture: { keyframe, state in
            keyframe.formulaParamValues = (0..<16).map { FormulaCatalog.getParam(state.geometry.formulaParams, index: $0) }
        }, sample: { result, a, b, t in
            result.formulaParamValues = KeyframeLerp.lerpFormulaParams(a.formulaParamValues, b.formulaParamValues, t: t)
        })
    ]
}

/// Effect and optional lanes remain linear in both interpolation modes.
private enum KeyframeLerp {
    static func lerpOpt(_ a: Float?, _ b: Float?, t: Float) -> Float? {
        guard let a, let b else { return t < 0.5 ? a : b }
        return a + (b - a) * t
    }

    static func lerpFormulaParams(_ a: [Float]?, _ b: [Float]?, t: Float) -> [Float]? {
        guard let a, let b, a.count == b.count else { return t < 0.5 ? a : b }
        return zip(a, b).map { $0 + ($1 - $0) * t }
    }

    /// Pairs the stops in order. The shorter gradient repeats some of its own, so both ends keep their exact colors.
    static func lerpStops(_ a: [GradientStop], _ b: [GradientStop], t: Float) -> [GradientStop] {
        let count = max(a.count, b.count)
        guard !a.isEmpty, !b.isEmpty, count > 1 else { return t < 0.5 ? a : b }
        func stop(_ stops: [GradientStop], _ index: Int) -> GradientStop {
            stops[Int((Float(index) * Float(stops.count - 1) / Float(count - 1)).rounded())]
        }
        return (0..<count).map { index in
            let from = stop(a, index), to = stop(b, index)
            return GradientStop(position: from.position + (to.position - from.position) * t,
                                color: from.color + (to.color - from.color) * t)
        }
    }

    /// An effect that only one side has fades in from nothing with that side's own settings, instead of switching on halfway.
    private static func fade<Effect>(_ a: Effect?, _ b: Effect?, t: Float, enabled: WritableKeyPath<Effect, Bool>,
                                     amount: WritableKeyPath<Effect, Float>, blend: (Effect, Effect) -> Effect) -> Effect? {
        guard let a, let b else { return t < 0.5 ? a : b }
        if t <= 0 { return a }
        if t >= 1 { return b }
        guard a[keyPath: enabled] != b[keyPath: enabled] else { return blend(a, b) }
        var shown = a[keyPath: enabled] ? a : b
        shown[keyPath: amount] *= a[keyPath: enabled] ? 1 - t : t
        return shown
    }

    static func lerpHue(_ a: HueRotationEffect?, _ b: HueRotationEffect?, t: Float) -> HueRotationEffect? {
        fade(a, b, t: t, enabled: \.enabled, amount: \.intensity) { a, b in
            HueRotationEffect(enabled: a.enabled,
                              speed: a.speed + (b.speed - a.speed) * t,
                              intensity: a.intensity + (b.intensity - a.intensity) * t)
        }
    }

    static func lerpPulse(_ a: PulseEffect?, _ b: PulseEffect?, t: Float) -> PulseEffect? {
        fade(a, b, t: t, enabled: \.enabled, amount: \.amount) { a, b in
            PulseEffect(enabled: a.enabled,
                        speed: a.speed + (b.speed - a.speed) * t,
                        amount: a.amount + (b.amount - a.amount) * t)
        }
    }

    static func lerpGlow(_ a: GlowEffect?, _ b: GlowEffect?, t: Float) -> GlowEffect? {
        fade(a, b, t: t, enabled: \.enabled, amount: \.intensity) { a, b in
            GlowEffect(enabled: a.enabled,
                       intensity: a.intensity + (b.intensity - a.intensity) * t,
                       color: a.color + (b.color - a.color) * t,
                       fadesWithFog: t < 0.5 ? a.fadesWithFog : b.fadesWithFog)
        }
    }

    static func lerpBloom(_ a: BloomEffect?, _ b: BloomEffect?, t: Float) -> BloomEffect? {
        fade(a, b, t: t, enabled: \.enabled, amount: \.strength) { a, b in
            BloomEffect(enabled: a.enabled,
                        strength: a.strength + (b.strength - a.strength) * t,
                        color: a.color + (b.color - a.color) * t)
        }
    }

    static func lerpFog(_ a: FogEffect?, _ b: FogEffect?, t: Float) -> FogEffect? {
        fade(a, b, t: t, enabled: \.enabled, amount: \.intensity) { a, b in
            FogEffect(enabled: a.enabled,
                      intensity: a.intensity + (b.intensity - a.intensity) * t,
                      color: a.color + (b.color - a.color) * t,
                      hueRotateEnabled: t < 0.5 ? a.hueRotateEnabled : b.hueRotateEnabled,
                      hueRotateSpeed: a.hueRotateSpeed + (b.hueRotateSpeed - a.hueRotateSpeed) * t,
                      rangeStart: a.rangeStart + (b.rangeStart - a.rangeStart) * t,
                      rangeEnd: a.rangeEnd + (b.rangeEnd - a.rangeEnd) * t)
        }
    }

    static func lerpGradientCycle(_ a: GradientCycleEffect?, _ b: GradientCycleEffect?, t: Float) -> GradientCycleEffect? {
        fade(a, b, t: t, enabled: \.enabled, amount: \.speed) { a, b in
            GradientCycleEffect(enabled: a.enabled,
                                speed: a.speed + (b.speed - a.speed) * t,
                                mirrorLoop: t < 0.5 ? a.mirrorLoop : b.mirrorLoop)
        }
    }
}

/// Catmull-Rom geometry interpolation preserves velocity through keyframes.
struct CatmullRomSpline {

    /// Interpolate a single float value using Catmull-Rom spline
    /// - Parameters:
    ///   - p0: Value before the start point
    ///   - p1: Start point value
    ///   - p2: End point value
    ///   - p3: Value after the end point
    ///   - t: Progress 0...1 between p1 and p2
    /// - Returns: Interpolated value that smoothly passes through p1 and p2
    static func interpolate(_ p0: Float, _ p1: Float, _ p2: Float, _ p3: Float, t: Float) -> Float {
        let t2 = t * t
        let t3 = t2 * t
        
        // Catmull-Rom basis functions
        let a = -0.5 * p0 + 1.5 * p1 - 1.5 * p2 + 0.5 * p3
        let b = p0 - 2.5 * p1 + 2.0 * p2 - 0.5 * p3
        let c = -0.5 * p0 + 0.5 * p2
        let d = p1
        
        return a * t3 + b * t2 + c * t + d
    }
    
    /// Interpolate SIMD3 values using Catmull-Rom
    static func interpolate(_ p0: SIMD3<Float>, _ p1: SIMD3<Float>, 
                            _ p2: SIMD3<Float>, _ p3: SIMD3<Float>, t: Float) -> SIMD3<Float> {
        return SIMD3<Float>(
            interpolate(p0.x, p1.x, p2.x, p3.x, t: t),
            interpolate(p0.y, p1.y, p2.y, p3.y, t: t),
            interpolate(p0.z, p1.z, p2.z, p3.z, t: t)
        )
    }
    
    /// Interpolate between keyframes using surrounding keyframes for smooth motion
    /// - Parameters:
    ///   - keyframes: Array of all keyframes
    ///   - fromIndex: Current keyframe index (p1)
    ///   - toIndex: Next keyframe index (p2)
    ///   - t: Progress 0...1
    ///   - isLooping: Whether the animation loops
    /// - Returns: Smoothly interpolated keyframe
    static func interpolateKeyframes(_ keyframes: [AnimationKeyframe],
                                     fromIndex: Int,
                                     toIndex: Int,
                                     t: Float,
                                     isLooping: Bool) -> AnimationKeyframe {
        let count = keyframes.count
        guard count >= 2 else { 
            return keyframes.first ?? keyframes[fromIndex]
        }
        
        // Get the four keyframes for Catmull-Rom interpolation
        let p1 = keyframes[fromIndex]
        let p2 = keyframes[toIndex]
        
        // p0: point before p1
        let p0: AnimationKeyframe
        if fromIndex > 0 {
            p0 = keyframes[fromIndex - 1]
        } else if isLooping {
            p0 = keyframes[count - 1]  // Wrap to last keyframe
        } else {
            // Extrapolate: reflect p2 around p1
            p0 = extrapolateKeyframe(p1, away: p2)
        }
        
        // p3: point after p2
        let p3: AnimationKeyframe
        if toIndex < count - 1 {
            p3 = keyframes[toIndex + 1]
        } else if isLooping {
            p3 = keyframes[0]  // Wrap to first keyframe
        } else {
            // Extrapolate: reflect p1 around p2
            p3 = extrapolateKeyframe(p2, away: p1)
        }
        
        return AnimationKeyframe.sample(p1, p2, t: t, neighbors: (p0, p3))
    }

    /// Create an extrapolated keyframe for smooth endpoints
    /// Reflects `away` keyframe around `anchor` to create a phantom point
    private static func extrapolateKeyframe(_ anchor: AnimationKeyframe, away: AnimationKeyframe) -> AnimationKeyframe {
        // A phantom only lends its spline channels to the neighbour lookup, so
        // it keeps the anchor's identity: this runs per frame at a path's ends.
        var result = anchor
        result.easingType = .bezier
        result.bezierHandle = .easeInOut
        result.worldRotation = anchor.worldRotation
        for channel in KeyframeChannel.all {
            if let path = channel.splinePath {
                result[keyPath: path] = 2 * anchor[keyPath: path] - away[keyPath: path]
            }
        }
        return result
    }
}

// MARK: - Default Scenes

/// Built-in scenes that ship with the app.
/// These can be hidden by the user but never truly deleted — only tucked away.
/// If a user edits one, their edited copy overlays the original.
enum DefaultScenes {
    
    /// Stable UUID so we can always identify the built-in scene across launches.
    /// All default scene IDs for easy lookup.
    /// Built from the bundled scene files so new defaults don't get dropped.
    static let allIDs: Set<UUID> = Set(cachedScenes.map(\.id))
    
    /// Check whether a scene ID belongs to a built-in default
    static func isDefault(_ id: UUID) -> Bool {
        allIDs.contains(id)
    }
    
    // ─── Bundle-loaded default animations ────────────────────────────────
    // Default scenes are stored as .threshanim JSON files in
    // Examples/Animations (bundled as app resources). This keeps the
    // animation data in the same format as user exports and avoids
    // hardcoding hundreds of lines of keyframe construction in Swift.
    
    /// All built-in scenes, decoded once from bundled .threshanim files.
    private static let cachedScenes: [AnimationScene] = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        // Try subdirectory first, then bundle root, then deep-scan as final fallback.
        var urls = Bundle.main.urls(forResourcesWithExtension: "threshanim", subdirectory: "Examples/Animations")
                   ?? Bundle.main.urls(forResourcesWithExtension: "threshanim", subdirectory: nil)
                   ?? []

        // Deep-scan fallback: enumerate the entire bundle for .threshanim files
        if urls.isEmpty, let resourcePath = Bundle.main.resourcePath {
            let enumerator = FileManager.default.enumerator(atPath: resourcePath)
            while let file = enumerator?.nextObject() as? String {
                if file.hasSuffix(".threshanim") {
                    urls.append(URL(fileURLWithPath: resourcePath).appendingPathComponent(file))
                }
            }
        }

        urls.sort { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }

        guard !urls.isEmpty else {
            print("⚠️ DefaultScenes: no bundled .threshanim files found anywhere in bundle")
            return []
        }
        print("ℹ️ DefaultScenes: found \(urls.count) bundled .threshanim file(s): \(urls.map(\.lastPathComponent))")

        let isoFormatter = ISO8601DateFormatter()
        var scenes: [AnimationScene] = []
        for url in urls {
            do {
                var data = try SceneFileCodec.jsonData(from: Data(contentsOf: url))

                // Patch missing "modifiedAt" for older exports that predate the field.
                if var json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   json["modifiedAt"] == nil {
                    json["modifiedAt"] = json["createdAt"] ?? isoFormatter.string(from: Date())
                    data = try JSONSerialization.data(withJSONObject: json)
                }

                var scene = try decoder.decode(AnimationScene.self, from: data)
                // Default missing fractalType to .mandelbox so playback always switches correctly
                if scene.fractalType == nil {
                    scene.fractalType = .mandelbox
                }
                scenes.append(scene)
            } catch {
                print("⚠️ DefaultScenes: failed to decode \(url.lastPathComponent) — \(error)")
            }
        }
        print("ℹ️ DefaultScenes: successfully decoded \(scenes.count) scene(s)")
        return scenes
    }()

    static func all() -> [AnimationScene] {
        cachedScenes
    }
}
