import Foundation
import simd

/// Persistent display preferences keep application chrome separate from the
/// scene-authored value. The wire format stays flat for existing installations.
@dynamicMemberLookup
struct DisplayConfig: Codable, Equatable, Sendable {
    var showMusicShortcuts: Bool = false
    var scene = SceneDisplayState()

    subscript<Value>(dynamicMember path: WritableKeyPath<SceneDisplayState, Value> & Sendable) -> Value {
        get { scene[keyPath: path] }
        set { scene[keyPath: path] = newValue }
    }

    private enum CodingKeys: String, CodingKey { case showMusicShortcuts }
    init() {}
    init(scene: SceneDisplayState, showMusicShortcuts: Bool) {
        self.scene = scene
        self.showMusicShortcuts = showMusicShortcuts
    }

    init(from decoder: Decoder) throws {
        scene = try SceneDisplayState(from: decoder)
        let c = try decoder.container(keyedBy: CodingKeys.self)
        showMusicShortcuts = try c.decodeIfPresent(Bool.self, forKey: .showMusicShortcuts) ?? false
        scene.deIterationMismatch = ControlCatalog.deIterationMismatch.clamp(scene.deIterationMismatch)
        scene.platformRadius = ControlCatalog.platformRadius.clamp(scene.platformRadius)
    }

    func encode(to encoder: Encoder) throws {
        try scene.encode(to: encoder)
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(showMusicShortcuts, forKey: .showMusicShortcuts)
    }
}

/// Where the scene's two lights are and how they look. Angles are degrees:
/// `azimuth` turns a light around the vertical axis and `elevation` raises
/// it. A light either stays with the scene (it turns when the fractal does)
/// or follows the camera, where azimuth 0 is behind the viewer.
struct SceneLights: Codable, Equatable, Sendable {
    /// The Static spotlight's place before it could be moved: (2, 1.5, 2).
    static let defaultSpotAzimuth: Float = 45
    static let defaultSpotElevation: Float = 27.938
    /// The sun's direction before it could be moved.
    static let defaultSunAzimuth: Float = 49.399
    static let defaultSunElevation: Float = 12.234

    var spotAzimuth = SceneLights.defaultSpotAzimuth
    var spotElevation = SceneLights.defaultSpotElevation
    var spotWarmth: Float = 0
    /// How large surface effects draw the spotlight's reflection. Standard shading ignores it.
    var spotSize: Float = 0.35
    var spotFollowsCamera = false
    var sunAzimuth = SceneLights.defaultSunAzimuth
    var sunElevation = SceneLights.defaultSunElevation
    var sunStrength: Float = 1
    var sunFollowsCamera = false

    init() {}

    private enum CodingKeys: String, CodingKey {
        case spotAzimuth, spotElevation, spotWarmth, spotSize, spotFollowsCamera
        case sunAzimuth, sunElevation, sunStrength, sunFollowsCamera
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = SceneLights()
        spotAzimuth = try c.decodeIfPresent(Float.self, forKey: .spotAzimuth) ?? d.spotAzimuth
        spotElevation = try c.decodeIfPresent(Float.self, forKey: .spotElevation) ?? d.spotElevation
        spotWarmth = try c.decodeIfPresent(Float.self, forKey: .spotWarmth) ?? d.spotWarmth
        spotSize = try c.decodeIfPresent(Float.self, forKey: .spotSize) ?? d.spotSize
        spotFollowsCamera = try c.decodeIfPresent(Bool.self, forKey: .spotFollowsCamera) ?? false
        sunAzimuth = try c.decodeIfPresent(Float.self, forKey: .sunAzimuth) ?? d.sunAzimuth
        sunElevation = try c.decodeIfPresent(Float.self, forKey: .sunElevation) ?? d.sunElevation
        sunStrength = try c.decodeIfPresent(Float.self, forKey: .sunStrength) ?? d.sunStrength
        sunFollowsCamera = try c.decodeIfPresent(Bool.self, forKey: .sunFollowsCamera) ?? false
        self = clamped
    }

    /// Every value finite and inside its slider's range.
    var clamped: SceneLights {
        func fit(_ value: Float, _ range: ClosedRange<Float>, _ fallback: Float) -> Float {
            value.isFinite ? min(max(value, range.lowerBound), range.upperBound) : fallback
        }
        let d = SceneLights()
        var lights = self
        lights.spotAzimuth = fit(spotAzimuth, -180...180, d.spotAzimuth)
        lights.spotElevation = fit(spotElevation, -90...90, d.spotElevation)
        lights.spotWarmth = fit(spotWarmth, -1...1, 0)
        lights.spotSize = fit(spotSize, 0...1, d.spotSize)
        lights.sunAzimuth = fit(sunAzimuth, -180...180, d.sunAzimuth)
        lights.sunElevation = fit(sunElevation, -90...90, d.sunElevation)
        lights.sunStrength = fit(sunStrength, 0...3, 1)
        return lights
    }

    /// Unit vector for two angles: azimuth 0 is +Z, 90 is +X; elevation 90 is +Y.
    static func direction(azimuth: Float, elevation: Float) -> SIMD3<Float> {
        let a = azimuth * .pi / 180, e = elevation * .pi / 180
        return SIMD3<Float>(sin(a) * cos(e), sin(e), cos(a) * cos(e))
    }
}

/// Scene-authored display state. `showMusicShortcuts` is deliberately not here;
/// it is application chrome, not part of a rendered scene.
struct SceneDisplayState: Codable, Equatable, Sendable {
    var spotlightBrightness: Float = 1
    var lightMotionSpeed: Float = 1
    var lights = SceneLights()
    var surfaceEffect: SurfaceEffectConfig?
    var simpleAmbientFill: Float = 0.16
    var lightingPlay: Bool = false
    var lightingMode: LightingMode = .animated
    var sphericalInversionMode: SphericalInversionMode = .off
    var sphericalInversionRadius: Float = 2.0
    /// Optional post-sphere-fold radial projection layered on the standard
    /// Mandelbox ("Accidental Sphere Projection" look) as a togglable option.
    var sphereProjectionEnabled: Bool = false
    var sphereProjectionBlend: Float = 1.0
    var sphereProjectionRadius: Float = 1.0
    /// DE iteration mismatch (legacy "Accidental Sphere Projection" recreation):
    /// computes the Mandelbox DE's absScalePow term as if for `iterations + δ`
    /// while the fold loop runs the real count — the deterministic form of the
    /// old compute-cache pipeline-mismatch artifact. 0 = off (correct DE).
    var deIterationMismatch: Float = ControlCatalog.deIterationMismatch.defaultValue
    var platformRadius: Float = ControlCatalog.platformRadius.defaultValue
    /// When `false`, the renderer skips building the glass-floor field in
    /// the immersive space. The radius value is preserved so toggling back
    /// on restores the previous size. Defaults to `true` for parity with
    /// the always-on behavior the app shipped with.
    var platformEnabled: Bool = true

    init() {}

    var resolvedSurfaceEffect: SurfaceEffectConfig {
        surfaceEffect ?? (lightingMode == .simple ? .simple(ambient: simpleAmbientFill) : .standard)
    }

    private enum CodingKeys: String, CodingKey {
        case spotlightBrightness
        case lightMotionSpeed
        case lights
        case surfaceEffect
        case simpleAmbientFill
        case lightingPlay, lightingMode, sphericalInversionMode, sphericalInversionRadius
        case sphereProjectionEnabled, sphereProjectionBlend, sphereProjectionRadius
        case deIterationMismatch, platformRadius, platformEnabled
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        lightingPlay = try c.decodeIfPresent(Bool.self, forKey: .lightingPlay) ?? false
        spotlightBrightness = try c.decodeIfPresent(Float.self, forKey: .spotlightBrightness) ?? 1
        lightMotionSpeed = try c.decodeIfPresent(Float.self, forKey: .lightMotionSpeed) ?? 1
        lights = try c.decodeIfPresent(SceneLights.self, forKey: .lights) ?? SceneLights()
        surfaceEffect = try c.decodeIfPresent(SurfaceEffectConfig.self, forKey: .surfaceEffect)
        simpleAmbientFill = try c.decodeIfPresent(Float.self, forKey: .simpleAmbientFill) ?? 0.16
        lightingMode = try c.decodeIfPresent(LightingMode.self, forKey: .lightingMode) ?? .animated
        sphericalInversionMode = try c.decodeIfPresent(SphericalInversionMode.self, forKey: .sphericalInversionMode) ?? .off
        sphericalInversionRadius = try c.decodeIfPresent(Float.self, forKey: .sphericalInversionRadius) ?? 2.0
        sphereProjectionEnabled = try c.decodeIfPresent(Bool.self, forKey: .sphereProjectionEnabled) ?? false
        sphereProjectionBlend = try c.decodeIfPresent(Float.self, forKey: .sphereProjectionBlend) ?? 1.0
        sphereProjectionRadius = try c.decodeIfPresent(Float.self, forKey: .sphereProjectionRadius) ?? 1.0
        deIterationMismatch = try c.decodeIfPresent(Float.self, forKey: .deIterationMismatch)
            ?? ControlCatalog.deIterationMismatch.defaultValue
        platformRadius = try c.decodeIfPresent(Float.self, forKey: .platformRadius)
            ?? ControlCatalog.platformRadius.defaultValue
        platformEnabled = try c.decodeIfPresent(Bool.self, forKey: .platformEnabled) ?? true
    }
}
