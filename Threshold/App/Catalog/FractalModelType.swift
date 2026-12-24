//
//  FractalModelType.swift
//  Threshold
//
//  Fractal type enum matching ShaderTypes.h FractalType enum
//

import Foundation
import simd

/// Selects the base distance estimator. A type may evaluate a single seed
/// or implement a seed and an ordered transform sequence as one optimized
/// formula. Additional editable steps live in the scene’s space-warp stack.
/// See “What is a fractal type?” in README.md for the equivalence rules.
enum FractalModelType: Int32, CaseIterable {
    case mandelbox         = 0
    case mandelbulb        = 1
    case menger            = 2
    case quaternionJulia   = 6
    case octahedron        = 11
    case mengerSphere      = 14
    case theliPseudoKleinian = 15
    case kleinian              = 17
    /// Precompiled analytic seed used by the Transformations primitive menu.
    /// The selected primitive is carried in FormulaParams; saved scenes may also
    /// embed its source/attribution without requiring runtime Metal compilation.
    case constructionPrimitive = 23
    // Note: rawValue 5 was `mandelbulbJulia` and 18 was `boxFoldMandelbulb`. Both
    // decode to `.mandelbulb`; `RetiredMandelbulbVariant` restores what made
    // them different (the Julia toggle, a Box Fold step).
    // Note: rawValue 20 was the removed `boxSphereFolder` type; old scenes that
    // encoded it decode to `.mandelbox` (see the Codable extension below).
    // Note: rawValue 21 is reserved for the legacy `mandelboxSphereProjection`
    // back-compat alias (decodes to `.mandelbox`); see the Codable extension below.
    // rawValue 22 was the removed `bulatovLimitSet` type; old scenes that encoded
    // it decode to `.mandelbox` (see the Codable extension below).
    /// Sentinel for runtime-compiled DE shaders (.threshfx). Mirrors
    /// `FractalTypeCustom` in ShaderTypes.h. The single active embedded formula
    /// is registered with `FormulaCatalog` at load time.
    case custom                  = 1000
    
    /// Descriptor from the registry — all metadata is defined there.
    var descriptor: FractalTypeDescriptor { FormulaCatalog.shared.definition(for: self).metadata }

    /// A built-in formula's name through the catalog. A custom formula's own
    /// name has no entry and is shown as its author wrote it.
    var displayName: String { descriptor.displayName.localizedDisplay }

    /// The Parameters page description. Built-in text comes from the type's
    /// descriptor and is translated through the catalog; a custom formula's
    /// own description has no entry and is shown as its author wrote it.
    var summary: String { descriptor.summary.localizedDisplay }
    
    var supportedCoreGestureActions: [FingerGestureAction] { descriptor.supportedCoreGestureActions }
    var icon: String { descriptor.icon }
    var category: String { descriptor.category }

    /// Analytic primitives evaluate once, even when a transform group repeats.
    /// Custom formulas can use either iteration budget in their shader.
    var usesFormulaIterations: Bool { self != .constructionPrimitive }

    /// Quick check whether a given effect tag is meaningful for this fractal.
    func supports(_ tag: EffectTag) -> Bool { descriptor.supportedEffectTags.contains(tag) }

    /// Quick check whether a given space-domain transform applies to this fractal.
    func supports(_ transform: SpaceTransform) -> Bool { descriptor.supportedSpaceTransforms.contains(transform) }

    func defaultFormulaParams() -> FormulaParams {
        FormulaCatalog.shared.buildParams(for: self)
    }

    /// The parameters of a saved file: its own values, over the defaults files
    /// were drawn with when they left one out. Menger Sphere started with
    /// Spherify (4) off then.
    func savedFormulaParams(_ values: [Float]?) -> FormulaParams {
        var params = defaultFormulaParams()
        if self == .mengerSphere { FormulaCatalog.setParam(&params, index: 4, value: 0) }
        for (index, value) in (values ?? []).prefix(16).enumerated() {
            FormulaCatalog.setParam(&params, index: index, value: value)
        }
        return params
    }

    // ── DE MARCH PROFILE ──────────────────────────────────────────────────────
    // Numerical tuning for this formula's distance estimator. The march
    // shaders contain ZERO fractal-type logic — they clamp and scale with these
    // three floats like they consume any other formula-declared uniform. This
    // is deliberately a flat, visible data table per formula (the DE's own
    // properties, like its parameter ranges), not hidden policy in shader code:
    //   • omegaCap — over-relaxation is hit-identical only when the DE is a
    //     true lower bound. Box/sphere-fold estimators use 1.6; the log-DE
    //     bulb family can locally overestimate, where the overstep-failure
    //     retreat cannot fire, so it stays near 1 (1.1); the fudge-factored
    //     Kleinian family sits between (1.2).
    //   • hitThresholdScale — the bulb family's DE reports ~4× smaller values
    //     near the surface, so it declares a 4× finer acceptance floor.
    //   • startDistance — likewise, tiny-DE formulas start the march closer to
    //     the camera so thin near-surface detail is not skipped.
    // These caps do not prove that an estimator is a lower bound.
    // Custom .threshfx DEs are arbitrary user code and get the heuristic
    // default, identical for every user formula — no per-formula favoritism.
    var deMarchProfile: DEMarchProfile {
        switch self {
        case .mandelbox, .menger, .octahedron, .mengerSphere:
            return DEMarchProfile(omegaCap: 1.6, hitThresholdScale: 1.0, startDistance: 0.05)
        case .mandelbulb:
            return DEMarchProfile(omegaCap: 1.1, hitThresholdScale: 0.25, startDistance: 0.005)
        case .quaternionJulia:
            return DEMarchProfile(omegaCap: 1.1, hitThresholdScale: 1.0, startDistance: 0.05)
        case .custom:
            return descriptor.declaredMarchProfile ?? DEMarchProfile(omegaCap: 1.2, hitThresholdScale: 1.0, startDistance: 0.05)
        case .theliPseudoKleinian, .kleinian, .constructionPrimitive:
            return DEMarchProfile(omegaCap: 1.2, hitThresholdScale: 1.0, startDistance: 0.05)
        }
    }
}

/// Formula-specific numerical tuning consumed by the march via
/// `PrecomputedFractalParams` (deOmegaCap / deHitThresholdScale /
/// deStartDistance). See `FractalModelType.deMarchProfile`.
struct DEMarchProfile: Codable, Equatable, Sendable {
    let omegaCap: Float
    let hitThresholdScale: Float
    let startDistance: Float
}

extension FractalModelType {
    /// Types shown in the UI picker (descriptor.isSelectableInUI == true).
    static let selectableCases: [FractalModelType] = allCases.filter { $0.descriptor.isSelectableInUI }
}

// MARK: - Human-Readable Codable

extension FractalModelType: Codable {
    private var codableString: String { descriptor.codableString }

    private static let stringMap: [String: FractalModelType] = {
        var map: [String: FractalModelType] = [:]
        for c in FractalModelType.allCases { map[c.codableString] = c }
        return map
    }()

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let str = try? container.decode(String.self) {
            if let value = Self.stringMap[str] {
                self = value
                return
            }
        }
        if let raw = try? container.decode(Int32.self) {
            if let value = FractalModelType(rawValue: raw) {
                self = value
                return
            }
        }
        // Back-compat alias: the dedicated "mandelboxSphereProjection" type
        // (rawValue 21) was folded into base `.mandelbox` + the Space-tab
        // "Sphere Projection" control. Old scenes/animations/presets that encoded
        // it (by string or by Int32 21) must still decode — map both to
        // `.mandelbox`. FractalPreset/AnimationScene additionally turn the
        // sphere-projection fields on when they see this legacy marker so the
        // saved look reproduces (params[4]/[5] → projection blend/radius).
        if let str = try? container.decode(String.self), str == "mandelboxSphereProjection" {
            self = .mandelbox
            return
        }
        if let raw = try? container.decode(Int32.self), raw == 21 {
            self = .mandelbox
            return
        }
        // Back-compat: the `bulatovLimitSet` (rawValue 22) and `boxSphereFolder`
        // (rawValue 20) types were removed. Old scenes/animations/presets that
        // encoded either (by string or Int32) fall back to `.mandelbox` so they
        // still load.
        if let str = try? container.decode(String.self),
           str == "bulatovLimitSet" || str == "boxSphereFolder" {
            self = .mandelbox
            return
        }
        if let raw = try? container.decode(Int32.self), raw == 22 || raw == 20 {
            self = .mandelbox
            return
        }
        // Back-compat: Mandelbulb Julia and Box-Fold Mandelbulb are the
        // Mandelbulb with its Julia toggle on and with a Box Fold step. The
        // scene decoders that own the parameters and the transform stack apply
        // that difference (see `RetiredMandelbulbVariant`).
        if RetiredMandelbulbVariant(container) != nil {
            self = .mandelbulb
            return
        }
        throw DecodingError.dataCorruptedError(
            in: container, debugDescription: "Invalid FractalModelType value")
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(codableString)
    }
}

// MARK: - Retired Mandelbulb variants

/// Two former fractal types that were the Mandelbulb with one setting changed.
/// Their saved type decodes to `.mandelbulb`; a decoder that also owns the
/// formula parameters or the transform stack reads the original marker with
/// this and restores the difference, so old scenes look the same.
enum RetiredMandelbulbVariant: Equatable {
    /// "mandelbulbJulia" (rawValue 5): Mandelbulb with params[8] (Julia) on.
    case julia
    /// "boxFoldMandelbulb" (rawValue 18): Mandelbulb evaluated behind one box
    /// fold whose limit was params[3].
    case boxFold

    static let juliaParamIndex = 8
    static let boxFoldLimitParamIndex = 3

    init?(_ container: SingleValueDecodingContainer) {
        if let name = try? container.decode(String.self) {
            switch name {
            case "mandelbulbJulia": self = .julia
            case "boxFoldMandelbulb": self = .boxFold
            default: return nil
            }
        } else if let raw = try? container.decode(Int32.self) {
            switch raw {
            case 5: self = .julia
            case 18: self = .boxFold
            default: return nil
            }
        } else {
            return nil
        }
    }

    /// Reads the marker under `key` without consuming the type itself.
    init?<Key: CodingKey>(peeking container: KeyedDecodingContainer<Key>, forKey key: Key) {
        guard container.contains(key),
              let decoder = try? container.superDecoder(forKey: key),
              let value = try? decoder.singleValueContainer(),
              let variant = RetiredMandelbulbVariant(value)
        else { return nil }
        self = variant
    }

    /// Mandelbulb scenes saved before the Julia toggle existed carry a zero
    /// constant, and Julia with C = 0 is a plain ball. While Julia is off and
    /// C is untouched, give the scene the default constant so the toggle shows
    /// a Julia bulb. The image does not change: C is unused until Julia is on.
    static func seedJuliaConstantIfUnset(_ values: inout [Float], type: FractalModelType) {
        guard type == .mandelbulb, values.count > 11,
              values[juliaParamIndex] <= 0.5,
              values[9] == 0, values[10] == 0, values[11] == 0
        else { return }
        values[9] = 0.2
        values[10] = -0.15
        values[11] = 0.35
    }

    /// The step that reproduces the retired type's fold. It goes last in the
    /// stack: the old formula folded the point immediately before the bulb.
    static func boxFoldStep(limit: Float) -> SpaceWarpOpValue {
        var step = SpaceWarpOpValue(kind: .boxFold)
        step.strength = 1
        step.p1 = max(abs(limit), 0.01)
        step.p2 = 0
        step.axis = SIMD3<Float>(1, 1, 1)
        return step
    }
}
