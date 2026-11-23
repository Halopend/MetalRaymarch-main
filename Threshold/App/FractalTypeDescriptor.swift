import Foundation
import simd

// MARK: - Gesture Parameter Ranges

/// Clamping ranges for gesture-driven parameter changes.
struct GestureParamRanges: Sendable {
    let minDistance: ClosedRange<Float>
    let foldingLimit: ClosedRange<Float>
    let sphereRadius: ClosedRange<Float>
    let fractalScale: ClosedRange<Float>

    static let standard = GestureParamRanges(
        minDistance: -2.0...8.0,
        foldingLimit: -5.0...20.0,
        sphereRadius: -3.0...4.0,
        fractalScale: -3.0...5.0
    )

    static let extended = GestureParamRanges(
        minDistance: -5.0...15.0,
        foldingLimit: -10.0...30.0,
        sphereRadius: -5.0...8.0,
        fractalScale: -5.0...8.0
    )
}

/// Default camera/view state when switching to a fractal type.
struct FractalViewDefaults: Sendable {
    var position: SIMD3<Float> = .zero
    var rotation: simd_quatf = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)
    var detailScale: Float = 1.0
    var safetyBubbleEnabled: Bool? = nil
}

/// Default shape/scale parameter values when switching to a fractal type.
/// Only meaningful for Mandelbox (which exposes minDistance/foldingLimit/sphereRadius
/// as user-facing gesture-controllable parameters). Other types use neutral defaults.
struct FractalShapeDefaults: Sendable {
    var minDistance: Float = 0.8
    var foldingLimit: Float = 1.0
    var sphereRadius: Float = 0.5
    var fractalScale: Float = 2.8
}

// MARK: - Space Transforms (capability key)

/// Space-domain transforms a fractal can carry. These are "modules" in the
/// space domain: a scene declares them with a type key (see `ModuleKey.space`)
/// and the renderer applies them around the formula DE rather than inside it.
///
/// Mirrors `EffectTag` exactly — a fractal advertises which transforms are
/// meaningful via `supportedSpaceTransforms`, gated in the UI with
/// `FractalModelType.supports(_:SpaceTransform)`.
enum SpaceTransform: String, Codable, CaseIterable, Sendable {
    /// Radial sphere projection. On Mandelbox this is the native per-fold
    /// projection inside `Map()`; on every other fractal it is applied as a
    /// domain-space warp at the dispatch boundary (`applySphereProjectionDomain`).
    case sphereProjection
}

/// Immutable metadata used by rendering, gestures, quality presets, and editors.
/// Built-in definitions are values; a custom definition is published together
/// with its parameter catalog by FormulaCatalog.
struct FractalTypeDescriptor: Sendable {
    let rawValue: Int32
    let displayName: String
    let icon: String
    let category: String
    let codableString: String
    var isSelectableInUI = true
    var parameterDefaults: [Float] = []
    var qualityPolicy: QualityPolicy = .preset
    var equation: String?
    var geometryBindings: FormulaGeometryBindings?
    var declaredMarchProfile: DEMarchProfile?
    var polarRotation: FormulaPolarRotation?
    var additionalEffectTags: Set<EffectTag> = []
    var grabScaleClamp: ClosedRange<Float> = 0.001...500
    var defaultViewState = FractalViewDefaults()
    var defaultTripletBindings: [(slot: GestureSlot, groupName: String)] = []
    var defaultScalarBindings: [(slot: GestureSlot, paramName: String)] = []
    var defaultColorScheme: ColorScheme?

    enum QualityPolicy: Sendable {
        case preset, minimumRaySteps(Int), bulb
    }

    /// Effects supported by all fractal types.
    static var universalEffectTags: Set<EffectTag> {
        [.hueRotation, .pulse, .glow, .bloom, .fog, .gradientCycle, .linearRail]
    }

    /// Space transforms enabled for every fractal by default. Sphere projection
    /// works across all types because it is applied as a domain warp at the
    /// dispatch boundary (non-Mandelbox) or natively inside `Map()` (Mandelbox).
    /// The same capability applies to every current built-in and custom formula.
    static var universalSpaceTransforms: Set<SpaceTransform> { [.sphereProjection] }

    /// Default core gesture actions for non-Mandelbox types.
    static var standardCoreGestureActions: [FingerGestureAction] {
        [.none, .grab, .translate]
    }

    /// Base FormulaParams with identity rotation matrices and zeroed params.
    static func baseFormulaParams() -> FormulaParams {
        var fp = FormulaParams()
        fp.rotMatrix1 = matrix_identity_float3x3
        fp.rotMatrix2 = matrix_identity_float3x3
        fp.params = (0,0,0,0, 0,0,0,0, 0,0,0,0, 0,0,0,0)
        return fp
    }

    /// Shared "look down the Julia-like view" camera (was cloned verbatim across
    /// Mandelbulb / MandelbulbJulia / QuaternionJulia — only the position differs).
    static func juliaLikeView(position: SIMD3<Float>) -> FractalViewDefaults {
        let qx = simd_quatf(angle: .pi, axis: SIMD3<Float>(1, 0, 0))
        let qy = simd_quatf(angle: 75.0 * .pi / 180.0, axis: SIMD3<Float>(0, 1, 0))
        let qz = simd_quatf(angle: .pi, axis: SIMD3<Float>(0, 0, 1))
        return FractalViewDefaults(
            position: position,
            rotation: simd_normalize(qz * qy * qx),
            detailScale: 0.25,
            safetyBubbleEnabled: false
        )
    }

    var gestureRanges: GestureParamRanges { .standard }
    var gestureRangesExtended: GestureParamRanges { .extended }
    var defaultShapeParams: FractalShapeDefaults { FractalShapeDefaults() }
    var supportedSpaceTransforms: Set<SpaceTransform> { Self.universalSpaceTransforms }
    var supportedCoreGestureActions: [FingerGestureAction] {
        guard let geometryBindings else { return Self.standardCoreGestureActions }
        let shape: [FingerGestureAction] = [.minDistance, .foldingLimit, .sphereRadius]
        return [.none, .grab] + shape.filter { geometryBindings.index(for: $0) != nil } + [.fractalScale, .translate]
    }
    var supportedEffectTags: Set<EffectTag> { Self.universalEffectTags.union(additionalEffectTags) }

    func defaultFormulaParams() -> FormulaParams {
        var params = Self.baseFormulaParams()
        for (index, value) in parameterDefaults.enumerated() {
            FormulaCatalog.setParam(&params, index: index, value: value)
        }
        FormulaCatalog.normalizeRotationFlags(&params)
        return params
    }

    func primaryEquation() -> String? { equation }
    func applyPolarRotation(into params: inout FormulaParams, accum: Float) {
        polarRotation?.apply(to: &params, angle: accum)
    }
    func qualityValues(for preset: QualityPreset) -> (fractalIterations: Int, raySteps: Int)? {
        switch qualityPolicy {
        case .preset: return nil
        case .minimumRaySteps(let minimum): return (preset.fractalIterations, max(minimum, preset.raySteps))
        case .bulb:
            switch preset {
            case .low: return (4, 68)
            case .medium: return (6, 88)
            case .high: return (8, 97)
            case .ultra: return (10, 102)
            }
        }
    }

    static let customPlaceholder = Self(rawValue: 1000, displayName: "Custom Formula", icon: "scroll",
                                        category: "Custom", codableString: "custom", isSelectableInUI: false)

    /// Preserves sparse slots, normalized rotation flags, and custom ABI gates.
    static func custom(_ formula: EmbeddedFormula) -> Self {
        var result = Self(rawValue: 1000, displayName: formula.name, icon: "scroll",
                          category: formula.category ?? "Custom", codableString: "custom")
        result.geometryBindings = formula.shaderContract?.geometryBindings
        result.declaredMarchProfile = formula.shaderContract?.marchProfile
        result.polarRotation = formula.shaderContract?.polarRotation
        result.additionalEffectTags = Set((formula.supportedEffectTagsRaw ?? []).compactMap(EffectTag.init(rawValue:)))
        if result.polarRotation != nil { result.additionalEffectTags.insert(.polarRotation) }
        else { result.additionalEffectTags.remove(.polarRotation) }
        var params = Self.baseFormulaParams()
        for param in formula.params { FormulaCatalog.setParam(&params, index: param.index, value: param.default) }
        result.parameterDefaults = (0..<16).map { FormulaCatalog.getParam(params, index: $0) }
        return result
    }

    static let builtins: [FractalModelType: Self] = [
        .mandelbox: Self(
            rawValue: 0, displayName: "Mandelbox", icon: "cube.transparent",
            category: "Box Folds", codableString: "mandelbox",
            parameterDefaults: [0.8, 1, 0.5],
            qualityPolicy: .minimumRaySteps(88),
            equation: "p_{n+1} = scale * sphereFold(boxFold(p_n)) + c",
            geometryBindings: .init(minDistance: 0, foldingLimit: 1, sphereRadius: 2),
            defaultColorScheme: .rainbow),
        .mandelbulb: Self(
            rawValue: 1, displayName: "Mandelbulb", icon: "globe",
            category: "Power / Quaternion", codableString: "mandelbulb",
            parameterDefaults: [8, 4, 1],
            qualityPolicy: .bulb,
            equation: "z_{n+1} = z_n^p + c",
            polarRotation: .angle(index: 4),
            additionalEffectTags: [.polarRotation],
            grabScaleClamp: 0.0005...2000.0,
            defaultViewState: juliaLikeView(position: SIMD3<Float>(0.1, 0.1, -0.9)),
            defaultScalarBindings: [
                (GestureSlot(hand: .left, finger: .middle), "PolarRotation"),
                (GestureSlot(hand: .left, finger: .index), "Power")
            ]),
        .menger: Self(
            rawValue: 2, displayName: "Menger Sponge", icon: "square.grid.3x3",
            category: "Kaleidoscopic IFS", codableString: "menger",
            parameterDefaults: [3, 1, 1, 1],
            equation: "p_{n+1} = scale * fold_menger(p_n) + c"),
        .mandelbulbJulia: Self(
            rawValue: 5, displayName: "Mandelbulb Julia", icon: "globe.badge.chevron.backward",
            category: "Power / Quaternion", codableString: "mandelbulbJulia",
            parameterDefaults: [8, 4, 1, 0, 0, 0, 0, 0, 1, 0.2, -0.15, 0.35],
            qualityPolicy: .bulb,
            equation: "z_{n+1} = z_n^p + c_{julia}",
            polarRotation: .angle(index: 4),
            additionalEffectTags: [.polarRotation, .juliaDrift],
            grabScaleClamp: 0.0005...2000.0,
            defaultViewState: juliaLikeView(position: SIMD3<Float>(0.1, 0.1, -1.45)),
            defaultTripletBindings: [
                (GestureSlot(hand: .right, finger: .middle), "JuliaC")
            ],
            defaultScalarBindings: [
                (GestureSlot(hand: .left, finger: .middle), "PolarRotation"),
                (GestureSlot(hand: .left, finger: .index), "Power")
            ]),
        .quaternionJulia: Self(
            rawValue: 6, displayName: "Quaternion Julia", icon: "atom",
            category: "Power / Quaternion", codableString: "quaternionJulia",
            parameterDefaults: [-0.2, 0.8, 0, 0, 10],
            equation: "q_{n+1} = q_n^2 + c",
            polarRotation: .plane(x: 0, y: 1),
            additionalEffectTags: [.polarRotation],
            defaultViewState: juliaLikeView(position: SIMD3<Float>(0.1, 0.1, -1.45)),
            defaultTripletBindings: [
                (GestureSlot(hand: .right, finger: .middle), "C")
            ]),
        .octahedron: Self(
            rawValue: 11, displayName: "Octahedron", icon: "diamond",
            category: "Kaleidoscopic IFS", codableString: "octahedron",
            parameterDefaults: [2, 1],
            equation: "p_{n+1} = scale * fold_octahedral(p_n) + c"),
        .mengerSphere: Self(
            rawValue: 14, displayName: "Menger Sphere", icon: "circle.grid.cross",
            category: "Kaleidoscopic IFS", codableString: "mengerSphere",
            parameterDefaults: [3, 1, 1, 1],
            equation: "p_{n+1} = scale * blend_menger_sphere(p_n) + c"),
        .theliPseudoKleinian: Self(
            rawValue: 15, displayName: "Theli Pseudo Kleinian", icon: "cube",
            category: "Hybrid Folds", codableString: "theliPseudoKleinian",
            parameterDefaults: [1, 1, 1, 1, 0, 0, 0, 0, 0, 0, 0, 2, 3, 1, 1, 1],
            equation: "p_{n+1} = fold(p_n) + c"),
        .kleinian: Self(
            rawValue: 17, displayName: "Kleinian", icon: "wand.and.stars",
            category: "Hybrid Folds", codableString: "kleinian",
            parameterDefaults: [-0.3252, -0.7862, -0.0948, 0.69, 0.35, 1, 1.22, 0.84],
            qualityPolicy: .minimumRaySteps(88),
            equation: "z_{n+1} = fold(z_n) + c",
            defaultTripletBindings: [
                (GestureSlot(hand: .left, finger: .middle), "Mins"),
                (GestureSlot(hand: .right, finger: .middle), "Maxs")
            ]),
        .boxFoldMandelbulb: Self(
            rawValue: 18, displayName: "Box-Fold Mandelbulb", icon: "shippingbox.and.arrow.backward",
            category: "Hybrid Folds", codableString: "boxFoldMandelbulb",
            parameterDefaults: [8, 4, 1, 0.75],
            qualityPolicy: .bulb,
            equation: "d(p) = DE_bulb(boxFold(p))",
            polarRotation: .angle(index: 4),
            additionalEffectTags: [.polarRotation],
            grabScaleClamp: 0.0005...2000.0,
            defaultViewState: juliaLikeView(position: SIMD3<Float>(0.1, 0.1, -0.9)),
            defaultScalarBindings: [
                (GestureSlot(hand: .left, finger: .middle), "PolarRotation"),
                (GestureSlot(hand: .left, finger: .index), "Power")
            ]),
        .constructionPrimitive: Self(
            rawValue: 23, displayName: "Construction Primitive", icon: "cube.fill",
            category: "Primitives", codableString: "constructionPrimitive", isSelectableInUI: false,
            parameterDefaults: [0, 1, 0.25]),
        .custom: customPlaceholder,
    ]
}
