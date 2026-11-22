// Typed scene-module declarations and capability-filtered application.

import Foundation

// MARK: - A single routed param

/// One typed parameter a module owns: its scene key, an optional capability gate,
/// and the writer that applies a `ParamValue` to live `RenderSettings`. The
/// writer coerces the loosely-typed value itself.
struct ModuleParam: Sendable {
    let name: String
    /// nil = universal (always applies). Otherwise the param is gated on the
    /// active fractal advertising the relevant capability (e.g. sphere projection,
    /// polar rotation).
    let requires: (@Sendable (FractalModelType) -> Bool)?
    let apply: @Sendable (RenderSettings, ParamValue) -> Void

    init(_ name: String,
         requires: (@Sendable (FractalModelType) -> Bool)? = nil,
         apply: @escaping @Sendable (RenderSettings, ParamValue) -> Void) {
        self.name = name
        self.requires = requires
        self.apply = apply
    }

    init(_ name: String,
         float keyPath: ReferenceWritableKeyPath<RenderSettings, Float> & Sendable,
         requires: (@Sendable (FractalModelType) -> Bool)? = nil) {
        self.init(name, requires: requires) { settings, value in
            if let scalar = value.floatValue { settings[keyPath: keyPath] = scalar }
        }
    }

    init(_ name: String,
         bool keyPath: ReferenceWritableKeyPath<RenderSettings, Bool> & Sendable,
         requires: (@Sendable (FractalModelType) -> Bool)? = nil) {
        self.init(name, requires: requires) { settings, value in
            if let flag = value.boolValue { settings[keyPath: keyPath] = flag }
        }
    }
}

/// Immutable module metadata shared by scene loading and compatibility checks.
struct Module: Sendable {
    let key: ModuleKey
    let params: [ModuleParam]
    private let index: [String: ModuleParam]

    init(key: ModuleKey,
         params: [ModuleParam]) {
        self.key = key
        self.params = params
        var idx: [String: ModuleParam] = [:]
        for p in params { idx[p.name] = p }
        self.index = idx
    }

    /// Whether a specific param applies to the active fractal. Unknown params
    /// (not owned by this module) are not applicable; universal params always
    /// pass; gated params defer to their `requires` capability check.
    func capability(param: String, for fractal: FractalModelType) -> Bool {
        guard let p = index[param] else { return false }
        guard let requires = p.requires else { return true }
        return requires(fractal)
    }

    /// Apply a scene's param block to live settings, capability-filtering each
    /// param against the current fractal type.
    func apply(_ block: ModuleParamBlock, to settings: RenderSettings) {
        let fractal = settings.fractalType
        for (name, value) in block.params {
            guard let p = index[name], capability(param: name, for: fractal) else { continue }
            p.apply(settings, value)
        }
    }
}

// MARK: - Loose value coercion helpers

@inline(__always) private func setString(_ v: ParamValue, _ body: (String) -> Void) {
    if let s = v.stringValue { body(s) }
}

// MARK: - Space module

/// Cross-fractal "Space" transforms: global spherical inversion (universal),
/// sphere projection (gated on the fractal advertising `.sphereProjection`), and
/// the custom space warp (universal, incl. Mandelbox).
extension Module {
    static let space = Module(key: .space, params: [
        ModuleParam("sphericalInversionMode", apply: { s, v in
            // Matches SphericalInversionMode.codableString, with int fallback.
            if let str = v.stringValue {
                if str == "outwardIn" { s.sphericalInversionMode = .outwardIn }
                else if str == "off" { s.sphericalInversionMode = .off }
            } else if let i = v.intValue, let mode = SphericalInversionMode(rawValue: Int32(i)) {
                s.sphericalInversionMode = mode
            }
        }),
        ModuleParam("sphericalInversionRadius", float: \.sphericalInversionRadius),
        ModuleParam("sphereProjectionEnabled", bool: \.sphereProjectionEnabled, requires: { $0.supports(.sphereProjection) }),
        ModuleParam("sphereProjectionBlend", float: \.sphereProjectionBlend, requires: { $0.supports(.sphereProjection) }),
        ModuleParam("sphereProjectionRadius", float: \.sphereProjectionRadius, requires: { $0.supports(.sphereProjection) }),
        ModuleParam("spaceWarpStrength", float: \.spaceWarpStrength),
        ModuleParam("spaceWarpParam1", float: \.spaceWarpParam1),
        ModuleParam("spaceWarpParam2", float: \.spaceWarpParam2),
        ModuleParam("spaceWarpParam3", float: \.spaceWarpParam3),
    ])
}

// MARK: - Lighting module

/// Post-process + animated lighting effects. Most are universal; polar rotation
/// and Julia drift are gated on the fractal advertising the matching capability.
/// Each effect is a value-typed struct on RenderSettings, so params read-modify-
/// write the whole effect (correct even when a scene sets several fields).
extension Module {
    static let lighting = Module(key: .lighting, params: [
        // ── Master ──
        ModuleParam("lightVariationRate", float: \.lightVariationRate),
        ModuleParam("lightingMode", apply: { s, v in
            setString(v) { if let m = lightingMode(from: $0) { s.lightingMode = m } }
        }),

        // ── Hue Rotation ──
        ModuleParam("hueRotationEnabled", bool: \.hueRotationEffect.enabled),
        ModuleParam("hueRotationSpeed", float: \.hueRotationEffect.speed),
        ModuleParam("hueRotationIntensity", float: \.hueRotationEffect.intensity),

        // ── Pulse ──
        ModuleParam("pulseEnabled", bool: \.pulseEffect.enabled),
        ModuleParam("pulseSpeed", float: \.pulseEffect.speed),
        ModuleParam("pulseAmount", float: \.pulseEffect.amount),

        // ── Glow ──
        ModuleParam("glowEnabled", bool: \.glowEffect.enabled),
        ModuleParam("glowIntensity", float: \.glowEffect.intensity),
        ModuleParam("glowColorR", float: \.glowEffect.color.x),
        ModuleParam("glowColorG", float: \.glowEffect.color.y),
        ModuleParam("glowColorB", float: \.glowEffect.color.z),

        // ── Bloom ──
        ModuleParam("bloomEnabled", bool: \.bloomEffect.enabled),
        ModuleParam("bloomStrength", float: \.bloomEffect.strength),
        ModuleParam("bloomColorR", float: \.bloomEffect.color.x),
        ModuleParam("bloomColorG", float: \.bloomEffect.color.y),
        ModuleParam("bloomColorB", float: \.bloomEffect.color.z),

        // ── Fog ──
        ModuleParam("fogEnabled", bool: \.fogEffect.enabled),
        ModuleParam("fogIntensity", float: \.fogEffect.intensity),
        ModuleParam("fogHueRotateEnabled", bool: \.fogEffect.hueRotateEnabled),
        ModuleParam("fogHueRotateSpeed", float: \.fogEffect.hueRotateSpeed),
        ModuleParam("fogColorR", float: \.fogEffect.color.x),
        ModuleParam("fogColorG", float: \.fogEffect.color.y),
        ModuleParam("fogColorB", float: \.fogEffect.color.z),

        // ── Gradient Cycle ──
        ModuleParam("gradientCycleEnabled", bool: \.gradientCycleEffect.enabled),
        ModuleParam("gradientCycleSpeed", float: \.gradientCycleEffect.speed),
        ModuleParam("gradientCycleMirrorLoop", bool: \.gradientCycleEffect.mirrorLoop),

        // ── Linear Rail ──
        ModuleParam("linearRailEnabled", bool: \.linearRailEffect.enabled),
        ModuleParam("linearRailAxis", apply: { s, v in setString(v) { str in if let axis = LinearRailAxis(rawValue: str) { var e = s.linearRailEffect; e.axis = axis; s.linearRailEffect = e } } }),
        ModuleParam("linearRailSpeed", float: \.linearRailEffect.speed),
        ModuleParam("linearRailAmplitude", float: \.linearRailEffect.amplitude),
        ModuleParam("linearRailMultiplier", float: \.linearRailEffect.multiplier),
        ModuleParam("linearRailOrbitAmount", float: \.linearRailEffect.orbitAmount),
        ModuleParam("linearRailOrbitSpeed", float: \.linearRailEffect.orbitSpeed),

        // ── Beat Flash ──
        ModuleParam("beatFlashEnabled", bool: \.beatFlashEffect.enabled),
        ModuleParam("beatFlashIntensity", float: \.beatFlashEffect.intensity),

        // ── Polar Rotation (fractal-gated) ──
        ModuleParam("polarRotationDirection", requires: { $0.supports(.polarRotation) }, apply: { s, v in setString(v) { str in if let d = PolarRotationDirection(rawValue: str) { var e = s.polarRotationEffect; e.direction = d; s.polarRotationEffect = e } } }),
        ModuleParam("polarRotationSpeed", float: \.polarRotationEffect.speed, requires: { $0.supports(.polarRotation) }),

        // ── Julia Drift (fractal-gated) ──
        ModuleParam("juliaDriftEnabled", bool: \.juliaDriftEffect.enabled, requires: { $0.supports(.juliaDrift) }),
        ModuleParam("juliaDriftSpeed", float: \.juliaDriftEffect.speed, requires: { $0.supports(.juliaDrift) }),
    ])
}

/// Maps a scene's lighting-mode string to the enum (mirrors
/// LightingMode.codableString, with the legacy "static" alias).
private func lightingMode(from s: String) -> LightingMode? {
    switch s {
    case "staticLight", "static": return .staticLight
    case "animated":              return .animated
    case "audioReactive":         return .audioReactive
    case "visualizer":            return .visualizer
    case "simple":                return .simple
    default:                      return nil
    }
}
