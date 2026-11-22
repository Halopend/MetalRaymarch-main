// Typed scene-module declarations and capability-filtered application.

import Foundation

// MARK: - A single routed param

/// A normalized setting edit. Loose wire values and capability checks are
/// resolved before the scene transaction; the commit only invokes typed setters.
struct SceneSettingPatch: Sendable {
    let apply: @Sendable (RenderSettings) -> Void

    init(_ apply: @escaping @Sendable (RenderSettings) -> Void) { self.apply = apply }

    init<Value: Sendable>(_ path: ReferenceWritableKeyPath<RenderSettings, Value> & Sendable, value: Value) {
        apply = { $0[keyPath: path] = value }
    }
}

struct ModuleParam: Sendable {
    let name: String
    let requires: (@Sendable (FractalModelType) -> Bool)?
    let resolve: @Sendable (ParamValue) -> SceneSettingPatch?

    init<Value: Sendable>(_ name: String,
         target: ReferenceWritableKeyPath<RenderSettings, Value> & Sendable,
         requires: (@Sendable (FractalModelType) -> Bool)? = nil,
         decode: @escaping @Sendable (ParamValue) -> Value?) {
        self.name = name
        self.requires = requires
        resolve = { value in decode(value).map { SceneSettingPatch(target, value: $0) } }
    }

    init(_ name: String,
         float keyPath: ReferenceWritableKeyPath<RenderSettings, Float> & Sendable,
         requires: (@Sendable (FractalModelType) -> Bool)? = nil) {
        self.init(name, target: keyPath, requires: requires, decode: { $0.floatValue })
    }

    init(_ name: String,
         bool keyPath: ReferenceWritableKeyPath<RenderSettings, Bool> & Sendable,
         requires: (@Sendable (FractalModelType) -> Bool)? = nil) {
        self.init(name, target: keyPath, requires: requires, decode: { $0.boolValue })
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

    func resolve(_ block: ModuleParamBlock, for fractal: FractalModelType) -> [SceneSettingPatch] {
        block.params.compactMap { name, value in
            guard let param = index[name], capability(param: name, for: fractal) else { return nil }
            return param.resolve(value)
        }
    }

    /// Retained for direct module edits; scene restores resolve the entire patch
    /// at the document boundary before committing any settings.
    func apply(_ block: ModuleParamBlock, to settings: RenderSettings) {
        for edit in resolve(block, for: settings.fractalType) { edit.apply(settings) }
    }
}

// MARK: - Space module

/// Cross-fractal "Space" transforms: global spherical inversion (universal),
/// sphere projection (gated on the fractal advertising `.sphereProjection`), and
/// the custom space warp (universal, incl. Mandelbox).
extension Module {
    static let space = Module(key: .space, params: [
        ModuleParam("sphericalInversionMode", target: \.sphericalInversionMode, decode: { value in
            if let text = value.stringValue {
                switch text {
                case "outwardIn": return .outwardIn
                case "off": return .off
                default: return nil
                }
            }
            return value.intValue.flatMap { SphericalInversionMode(rawValue: Int32($0)) }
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
        ModuleParam("lightingMode", target: \.lightingMode, decode: { $0.stringValue.flatMap(lightingMode(from:)) }),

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
        ModuleParam("linearRailAxis", target: \.linearRailEffect.axis, decode: { $0.stringValue.flatMap(LinearRailAxis.init(rawValue:)) }),
        ModuleParam("linearRailSpeed", float: \.linearRailEffect.speed),
        ModuleParam("linearRailAmplitude", float: \.linearRailEffect.amplitude),
        ModuleParam("linearRailMultiplier", float: \.linearRailEffect.multiplier),
        ModuleParam("linearRailOrbitAmount", float: \.linearRailEffect.orbitAmount),
        ModuleParam("linearRailOrbitSpeed", float: \.linearRailEffect.orbitSpeed),

        // ── Beat Flash ──
        ModuleParam("beatFlashEnabled", bool: \.beatFlashEffect.enabled),
        ModuleParam("beatFlashIntensity", float: \.beatFlashEffect.intensity),

        // ── Polar Rotation (fractal-gated) ──
        ModuleParam("polarRotationDirection", target: \.polarRotationEffect.direction, requires: { $0.supports(.polarRotation) }, decode: { $0.stringValue.flatMap(PolarRotationDirection.init(rawValue:)) }),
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
