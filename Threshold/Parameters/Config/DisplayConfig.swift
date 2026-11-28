import Foundation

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

/// Scene-authored display state. `showMusicShortcuts` is deliberately not here;
/// it is application chrome, not part of a rendered scene.
struct SceneDisplayState: Codable, Equatable, Sendable {
    var spotlightBrightness: Float = 1
    var lightMotionSpeed: Float = 1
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
