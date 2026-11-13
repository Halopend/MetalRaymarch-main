//
//  DisplayConfig.swift
//  Threshold
//
//  Domain config: HUD, display toggles, and lighting play/mode.
//  Part of the RenderSettings decomposition (Phase 1).
//

import Foundation

struct DisplayConfig: Codable, Equatable, Sendable {
    var showMusicShortcuts: Bool = false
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

    enum CodingKeys: String, CodingKey {
        case spotlightBrightness
        case lightMotionSpeed
        case surfaceEffect
        case simpleAmbientFill
        case showMusicShortcuts, lightingPlay, lightingMode
        case sphericalInversionMode, sphericalInversionRadius, platformRadius
        case sphereProjectionEnabled, sphereProjectionBlend, sphereProjectionRadius
        case deIterationMismatch
        case platformEnabled
    }

    init() {}

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        showMusicShortcuts = try container.decodeIfPresent(Bool.self, forKey: .showMusicShortcuts) ?? false
        spotlightBrightness = try container.decodeIfPresent(Float.self, forKey: .spotlightBrightness) ?? 1
        lightMotionSpeed = try container.decodeIfPresent(Float.self, forKey: .lightMotionSpeed) ?? 1
        surfaceEffect = try container.decodeIfPresent(SurfaceEffectConfig.self, forKey: .surfaceEffect)
        simpleAmbientFill = try container.decodeIfPresent(Float.self, forKey: .simpleAmbientFill) ?? 0.16
        lightingPlay = try container.decodeIfPresent(Bool.self, forKey: .lightingPlay) ?? false
        lightingMode = try container.decodeIfPresent(LightingMode.self, forKey: .lightingMode) ?? .animated
        sphericalInversionMode = try container.decodeIfPresent(SphericalInversionMode.self, forKey: .sphericalInversionMode) ?? .off
        sphericalInversionRadius = try container.decodeIfPresent(Float.self, forKey: .sphericalInversionRadius) ?? 2.0
        sphereProjectionEnabled = try container.decodeIfPresent(Bool.self, forKey: .sphereProjectionEnabled) ?? false
        sphereProjectionBlend = try container.decodeIfPresent(Float.self, forKey: .sphereProjectionBlend) ?? 1.0
        sphereProjectionRadius = try container.decodeIfPresent(Float.self, forKey: .sphereProjectionRadius) ?? 1.0
        deIterationMismatch = (try container.decodeIfPresent(Float.self, forKey: .deIterationMismatch)
            ?? ControlCatalog.deIterationMismatch.defaultValue)
            .clamped(to: ControlCatalog.deIterationMismatch)
        // Clamp on decode so previously-saved larger radii (old max was 3.0) snap into
        // the new 0.5…2.5 m range and stay consistent with the slider bounds.
        platformRadius = (try container.decodeIfPresent(Float.self, forKey: .platformRadius)
            ?? ControlCatalog.platformRadius.defaultValue)
            .clamped(to: ControlCatalog.platformRadius)
        platformEnabled = try container.decodeIfPresent(Bool.self, forKey: .platformEnabled) ?? true
    }
}
