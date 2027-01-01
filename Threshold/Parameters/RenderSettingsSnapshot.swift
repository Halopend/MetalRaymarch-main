import Foundation
import simd
@preconcurrency import Metal

/// Optional quality/projection channels carried by the most recent keyframe.
struct ShaderKeyframeChannels: OptionSet, Sendable {
    let rawValue: UInt8
    static let iterations = Self(rawValue: 1)
    static let maxRaySteps = Self(rawValue: 2)
    static let projection = Self(rawValue: 4)
}

/// Driver assignments captured in the same settings transaction as the values.
/// The collections share their backing storage with the authored configuration.
struct ShaderParameterDrivers: Equatable, Sendable {
    var mappings: [MusicReactiveMapping] = []
    var isolatedMapping: UUID?
    var gestures: [String: GestureActionBinding] = [:]
    var playing = false
    var animatedFormulaCount = 0
    var keyframeChannels: ShaderKeyframeChannels = []
    var packedWarpSlots = PackedWarpSlots()
    var animatedRepeatSlot: Int?
    var animatesGlow = false
    var animatesBloom = false
    var animatesFog = false
    var animatesSaturation = false
    var animatesHue = false
    var animatesPulse = false
    var animatesGradient = false
    var animatesFogColor = false
    var animatesPalette = false
    var animatesSpotlight = false
    /// The sun follows the camera, so its direction changes with every turn.
    var animatesSun = false
    var animatesRail = false
    var polarRotation: FormulaPolarRotation?
    var juliaDrift = false
    var lightingPlay = false
    var fractalType = FractalModelType.mandelbox
    var formulaBinding: UUID?
    var geometryBindings: FormulaGeometryBindings?

    /// The mappings music plays, whether or not their channel makes a sound now.
    var activeMappings: some Sequence<MusicReactiveMapping> {
        let isolated = isolatedMapping
        return mappings.lazy.filter { mapping in isolated == nil ? mapping.isEnabled : mapping.id == isolated }
    }
}

/// Values every pipeline of a scene builds in, or nil for one that music drives.
/// Those stay uniforms: built in, each new value was a compile of its own, with
/// the generic shader drawing meanwhile.
extension RenderSettingsSnapshot {
    /// Nil bakes FC_LIVE_ITERATIONS instead.
    var bakedIterations: Int32? {
        shaderParameterDrivers.activeMappings.contains { $0.target == .iterations } ? nil : Int32(self.fractalIterations)
    }

    var bakedMandelbulbPower: Int32? {
        let power = FormulaCatalog.specializedMandelbulbPower(fractalType: self.fractalType, formulaParams: self.formulaParams)
        guard power != nil else { return nil }
        let driven = shaderParameterDrivers.activeMappings.contains {
            $0.target.formulaDescriptor(for: self.fractalType)?.index == 0
        }
        return driven ? nil : power
    }

    /// Whether the sphere projection is compiled in. Its blend resting at zero
    /// compiles it out, unless music will move it.
    var compilesSphereProjection: Bool {
        self.sphereProjectionEnabled && (self.sphereProjectionBlend > 0
            || shaderParameterDrivers.activeMappings.contains { $0.target == .sphereProjectionBlend })
    }
}

/// Immutable GPU resources retained by the scene snapshot that selected them.
final class SceneShaderBinding: @unchecked Sendable {
    let id = UUID()
    let library: MTLLibrary
    let hash: String
    let pipeline: MTLRenderPipelineState
    let formula: EmbeddedFormula?
    let surfaceEffect: SurfaceEffectConfig
    /// A custom space warp takes the place of the transform stack. Every other
    /// custom shader (a formula, a surface effect, an atmosphere) runs under
    /// the stack, which can then be compiled for its own steps as usual.
    var replacesTransformStack: Bool { formula?.effectKind == .spaceWarp }

    init(library: MTLLibrary, hash: String, pipeline: MTLRenderPipelineState, formula: EmbeddedFormula?, surfaceEffect: SurfaceEffectConfig = .standard) {
        self.library = library; self.hash = hash; self.pipeline = pipeline; self.formula = formula
        self.surfaceEffect = surfaceEffect
    }
}




/// Immutable render input captured at a completed scene transaction.
@dynamicMemberLookup
struct RenderSettingsSnapshot: Sendable {
    var shaderParameterDrivers = ShaderParameterDrivers()
    let geometry: GeometryConfig
    let color: ColorConfig
    let display: SceneDisplayState
    let safetyBubble: SafetyBubbleConfig
    let handAttraction: HandAttractionConfig
    let space: SceneSpaceState
    let quality: SceneQualityValues
    let deviceQuality: DeviceQualityValues

    subscript<Value>(dynamicMember path: KeyPath<GeometryConfig, Value>) -> Value {
        geometry[keyPath: path]
    }

    subscript<Value>(dynamicMember path: KeyPath<ColorConfig, Value>) -> Value {
        color[keyPath: path]
    }

    subscript<Value>(dynamicMember path: KeyPath<SceneDisplayState, Value>) -> Value {
        display[keyPath: path]
    }

    subscript<Value>(dynamicMember path: KeyPath<SceneQualityValues, Value>) -> Value {
        quality[keyPath: path]
    }

    subscript<Value>(dynamicMember path: KeyPath<DeviceQualityValues, Value>) -> Value {
        deviceQuality[keyPath: path]
    }

    var spaceWarpStrength: Float { space.warpStrength }
    var spaceWarpAxis: SIMD3<Float> { space.warpAxis }
    var boundingSphereSkipEnabled: Bool { quality.boundingShapeEnabled }
    var safetyBubbleEnabled: Bool { safetyBubble.enabled }
    var safetyBubbleRadius: Float { safetyBubble.radius }
    var safetyBubbleShape: Float { safetyBubble.shape }
    /// The uniform builders upload `prefix(kMaxScenePrimitives)` with no enabled
    /// filter, so "any authored primitive" is exactly "count > 0" on the GPU.
    var hasScenePrimitives: Bool { !geometry.scenePrimitives.isEmpty }
    /// FC_BUBBLE_SPHERE may be baked: an enabled bubble authored as the exact
    /// sphere. Any other shape (morph, solid, a shape mid-animation) keeps the
    /// runtime dispatch, so the constant can never disagree with the uniform.
    var bakesSphereBubble: Bool { safetyBubbleEnabled && safetyBubbleShape == 0 }
    var safetyBubbleFadeEnabled: Bool { safetyBubble.fadeEnabled }
    var safetyBubbleFadeWidth: Float { safetyBubble.fadeWidth }
    var safetyBubbleStrength: Float { safetyBubble.strength }
    var safetyBubbleMixedAutoShrink: Bool { safetyBubble.mixedAutoShrinkEnabled }
    var safetyBubbleMixedRadius: Float { safetyBubble.mixedRadius }
    var handAttractionEnabled: Bool { handAttraction.enabled }
    var handAttractionRadius: Float { handAttraction.radius }
    var handAttractionStrength: Float { handAttraction.strength }
    var handAttractionPocketEnabled: Bool { handAttraction.pocketEnabled }
    var handAttractionBallScale: Float { handAttraction.ballScale }
    var handAttractionSoftness: Float { handAttraction.softness }
    var handAttractionPocketSize: Float { handAttraction.pocketSize }
    var handAttractionPocketSoftness: Float { handAttraction.pocketSoftness }
    var handAttractionProjectionDistance: Float { handAttraction.projectionDistance }
    var handAttractionForearmEnabled: Bool { handAttraction.forearmEnabled }
    var handAttractionForearmRadius: Float { handAttraction.forearmRadius }
    var spaceWarpParam1: Float { space.warpOrigin.x }
    var spaceWarpParam2: Float { space.warpOrigin.y }
    var spaceWarpParam3: Float { space.warpOrigin.z }
    var boundSpaceSize: SIMD3<Float> { SIMD3(quality.boundSpaceWidth, quality.boundSpaceHeight, quality.boundSpaceDepth) }

    var surfaceEffect: SurfaceEffectConfig = .standard
    var formulaDefinition: EmbeddedFormula? = nil
    var shaderBinding: SceneShaderBinding? = nil
    /// The scene's files need a shader of the Standard Engine's own that is not compiled yet. The Verified Engine has no use for it.
    var lacksShader = false
    // World-space translation the Linear Rail animation added on top of the base
    // position this frame (position already includes it). Kept separately so the
    // Bounding Shape can be pinned in place while the rail slides content past it
    // — see boundingShapeCenterModel(modelMatrix:). Zero when the rail is off.
    let linearRailWorldOffset: SIMD3<Float>
    let fractalIterations: Int
    let maxRaySteps: Int
    let edgeDetectionEffect: EdgeDetectionEffect
    let convolutionEffect: ConvolutionEffect
    /// The Post Processing layers that change the image, in order. With one
    /// or none the renderers use the single-filter fields above; with more they
    /// draw one pass per layer.
    var filterLayers: [PostFilterLayer] = []
    /// A Kaleidoscope layer that the Verified Engine draws as mirrors in space (see HeadMirrors). Only on Vision Pro.
    var headMirrors: CustomFilterSettings?
    /// More than one layer changes the image, so each needs its own pass.
    var usesFilterStack: Bool { filterLayers.count > 1 || filterLayers.contains { $0.kind == .custom } }
    /// Distant glow fades with the fog. Read by the Verified Engine.
    var glowFadesWithFog = false
    /// Glowing fold seams. `enabled` picks the shader variant (FC_FOLD_SEAMS).
    var foldSeams: FoldSeamEffect = FoldSeamEffect()
    let spaceWarpStack: SpaceWarpStack
    /// The same transforms before packing, with music and an endless zoom applied.
    var warpSteps: [SpaceWarpOpValue] = []
    /// `spaceWarpTypeMask` of the authored stack (FC_WARP_TYPE_MASK); always a
    /// superset of the types in the packed `spaceWarpStack` of the same snapshot.
    let spaceWarpTypeMask: Int32
    /// A slider or audio offset can bring an enabled transform out of identity on the next frame.
    var hasSpaceWarp: Bool { spaceWarpTypeMask != 0 || shaderBinding != nil }
    let audioLevel: Float
    let bassLevel: Float
    let midLevel: Float
    let trebleLevel: Float
    let beatIntensity: Float
    let limitFlash: Float
    let activeGestureIndex: Int
    let colorSchemeParams: ColorSchemeParams
    
    // Fog for CPU precomputation (not sent to GPU in ColorSchemeParams)
    let fogEnabled: Bool
    let fogIntensity: Float
    let fogColor: SIMD3<Float>
    /// Where fog begins and where it hides everything, in distance times density.
    let fogStart: Float
    let fogEnd: Float
    var fogRate: Float { FogEffect.rate(from: fogStart, to: fogEnd) }
    
    // ═══════════════════════════════════════════════════════════════════════════
    // GEOMETRY STABILITY STATE
    // When geometry parameters settle, enables the stable-geometry heuristics
    // ═══════════════════════════════════════════════════════════════════════════
    let geometryState: GeometryState
    let isGeometryGestureActive: Bool

    // ═══════════════════════════════════════════════════════════════════════════
    // GMT-FRACTALS OPTIMIZATIONS
    // Step over-relaxation factor for raymarch convergence acceleration
    // ═══════════════════════════════════════════════════════════════════════════
    let stepMultiplier: Float

    let leftHandedMode: Bool
    /// Zoom to Surface is on and no animation plays: the surface may gain iterations as the zoom deepens.
    var refinesSurface = false
}

/// Zoom to Surface: more iterations for what is nearer the eye, so a surface keeps its detail as the zoom deepens.
///
/// The Verified Engine counts a hit in pixels (`e < hitSize · pixel · t`), and it marches in the shape's own space, where a
/// zoom only brings the eye nearer. So a hit is smaller there in proportion, and the hit distance needs nothing. What runs
/// out is the formula. For one that expands by `A` or more at each iteration, the ceiling on every later estimate is at most
/// `(M + K) / Aᵏ` after `k` (`pow_le_orbitSlope`, `near_stop` in the engine's Proofs/ThresholdProofs/Iterations.lean). At a
/// distance `t` the hit is `reach / t` times smaller than at `reach`, and `j` more iterations with `reach / t ≤ c · Aʲ`
/// bring that ceiling down as much (`zoom_iterations`, `ceiling_le_of_zoom`). The engine takes `j` as
/// `log(reach / t) / log A` rounded to the nearest whole number, at every point, which keeps `c` at `√A` (`zoom_rounded`).
/// Assumed, not proven: that the scene's own iterations are right at `reach`, and that orbits stay within one size `M`.
enum SurfaceRefinement {
    /// Nearer than this, in the shape's own units, iterations are added. A choice, not a result: one unit is the size of
    /// the folds these shapes are made of, and about where an unzoomed view has its nearest surface.
    static let reach: Float = 1
    /// The most iterations added. Past it the proven margin no longer holds, and the surface smooths as before.
    static let most = 12
}

extension RenderSettingsSnapshot {
    /// The least a scene's formula multiplies sizes by at each iteration, where that is proven. Nil elsewhere.
    ///
    /// Only the Mandelbox is (`mandelbox_expands`: box fold, sphere fold, scale `s` beyond ±1, folding limit not below 0).
    /// Its file's loop is that map: `k = clamp(1 / max(r², inner), 1, 1 / inner)` is the sphere fold's factor for
    /// `inner ≤ 1`, and with `s = Fractal Scale / Min Distance` it expands by `|s|`. For `inner > 1` the clamp leaves
    /// `k = 1 / inner` everywhere: the same map with scale `s / inner` and no sphere fold.
    /// The file then takes a shell off the distance, `|Fractal Scale|^(1 − iterations)`, which thins by `|Fractal Scale|`
    /// alone at each iteration. A shell that thins more slowly than the hit shrinks would thicken on screen, so the rate
    /// is the lesser of the two: any `A` below the proven one is proven too. A Fractal Scale within ±1 has no rate.
    /// Drawn towards a ball in each pass, it is another map, with no proof.
    var provenExpansion: Float? {
        guard self.fractalType == .mandelbox, self.foldingLimit >= 0,
              !(self.sphereProjectionEnabled && self.sphereProjectionBlend > 0) else { return nil }
        let inner = max(self.sphereRadius * self.sphereRadius, 1e-8)
        let expansion = min(abs(self.fractalScale / max(self.minDistance, 1e-4)) / max(inner, 1), abs(self.fractalScale))
        return expansion.isFinite && expansion >= 1.1 ? expansion : nil
    }

    /// What the engine needs to add iterations near the eye: the proven factor, and how many the control still allows.
    /// Nil with the switch off, and for a formula with no proof.
    var surfaceRefinement: (rate: Float, most: Int)? {
        guard refinesSurface, let rate = provenExpansion else { return nil }
        let most = min(SurfaceRefinement.most, ControlCatalog.iterations.integerRange.upperBound - max(fractalIterations, 2))
        return most > 0 ? (rate, most) : nil
    }
}

extension RenderSettingsSnapshot {
    /// Bounding shape (sphere, model space) used by the march. 0 disables it.
    /// When enabled, rays that miss the sphere skip the march — bounding the
    /// visible fractal to the shape. The radius is user-set (Bounding Shape
    /// control); the 6.0 default is generous for box/bulb families, tighter
    /// values deliberately clip the fractal (e.g. for Mixed-immersion scenes).
    var estimatedBoundingSphereRadius: Float {
        boundingSphereSkipEnabled ? self.boundingShapeRadius : 0.0
    }

    /// Model-space center for the Bounding Shape's clip test. The shape is a
    /// fixed "vitrine": the Linear Rail translates the whole model (camera +
    /// fractal + shape all move together via the model matrix), so to keep the
    /// shape visually anchored while only the CONTENT drifts, we shift the clip
    /// center by the rail's translation expressed in model space. Cancels exactly
    /// the rail's world offset (direction transform through the model matrix
    /// inverse = (1/scale)·Rᵀ·offset), leaving the shape where it sat before the
    /// rail moved. Returns .zero when the rail is off → byte-identical to before.
    func boundingShapeCenterModel(modelMatrix: matrix_float4x4) -> SIMD3<Float> {
        let o = linearRailWorldOffset
        if o == .zero { return .zero }
        let v = modelMatrix.inverse * SIMD4<Float>(o.x, o.y, o.z, 0)
        return SIMD3<Float>(-v.x, -v.y, -v.z)
    }

    /// Shader-facing Bound to Space mode: 0 = off; otherwise the user mode
    /// shifted up by one (1 = Match Space, 2 = Ceiling Open, 3 = Walls Open).
    var resolvedBoundToSpaceMode: Int32 {
        self.boundToSpaceEnabled ? Int32(self.boundToSpaceMode + 1) : 0
    }
}

/// One value owns every fragment specialization decision: cache identity,
/// fast-path equality, prewarm fallback, and Metal constants cannot drift apart.
struct FragmentPipelineIdentity: Equatable, Sendable {
    /// The identity the compositor renderer draws a frame with. Shared with
    /// the visionOS launch prewarm so both build the same cache key.
    static func mainPass(for settings: RenderSettingsSnapshot) -> FragmentPipelineIdentity {
        let iterations = settings.fractalIterations
        return FragmentPipelineIdentity(settings: settings, iterations: iterations,
                                        neon: settings.colorSchemeParams.neonIntensity > 0)
    }

    var shaderHash: String?
    var fractalType: Int32
    /// Nil: music drives the count, so it is a uniform (FC_LIVE_ITERATIONS).
    var iterations: Int32?
    var shadowIterations: Int32
    var qualityMode: Int32
    var neon: Bool
    var power: Int32?
    var bubble: Bool
    var spaceWarp: Bool
    /// FC_WARP_TYPE_MASK. nil leaves the constant undefined (every warp kernel
    /// compiled in): a custom space warp, which bypasses the built-in stack.
    var warpTypeMask: Int32?
    /// FC_HAS_SCENE_PRIMITIVES. nil (preset prewarm) keeps the runtime count check.
    var scenePrimitives: Bool?
    /// FC_BUBBLE_SPHERE: true only for an enabled, pure-sphere bubble; never false.
    var bubbleSphere: Bool?
    /// FC_SMART_ADVANCE: the frame's smart-advance march toggle. nil (preset
    /// prewarm: it is a device setting) keeps the uniform read.
    var smartAdvance: Bool?
    var hands: Bool?
    var sphereProjection: Bool?
    var shadows: Bool?
    /// FC_FOLD_SEAMS: baked true only for a scene with seams switched on; nil
    /// otherwise (the shader then compiles them out, as before they existed).
    var foldSeams: Bool?

    /// The march step budget is deliberately NOT part of the identity: the
    /// loop bound is scaled by a per-ray quality factor at run time, so baking
    /// it bought no unrolling and only forced a recompile (and a slow generic
    /// fallback window) on every Max Ray Steps slider tick or preset click.
    init(settings: RenderSettingsSnapshot, iterations: Int, neon: Bool) {
        shaderHash = settings.shaderBinding?.hash
        fractalType = settings.fractalType.rawValue
        let live = settings.bakedIterations == nil
        self.iterations = live ? nil : Int32(iterations)
        // The shadow and occlusion tier follows the count the scene was authored
        // with, so music does not switch tiers mid-song.
        let tier = live ? settings.baseFractalIterations : iterations
        shadowIterations = reducedSecondaryIterationsForShader(iterations: tier,
            fractalType: settings.fractalType, forShadow: true)
        qualityMode = Self.qualityMode(forIterations: tier)
        self.neon = neon
        power = settings.bakedMandelbulbPower
        bubble = settings.safetyBubbleEnabled
        spaceWarp = settings.hasSpaceWarp
        warpTypeMask = settings.shaderBinding?.replacesTransformStack == true ? nil : settings.spaceWarpTypeMask
        scenePrimitives = settings.hasScenePrimitives
        bubbleSphere = settings.bakesSphereBubble ? true : nil
        smartAdvance = settings.smartAdvanceEnabled
        #if os(macOS)
        hands = false
        #else
        hands = settings.handAttractionEnabled
        #endif
        // Specialize authored toggles, never transient tracking/grid availability
        // or animated blend/strength values.
        sphereProjection = settings.sphereProjectionEnabled
        shadows = settings.shadowsEnabled
        foldSeams = settings.foldSeams.enabled ? true : nil
    }

    /// visionOS shadow/AO tier rule: 2 = no shadow or AO march, 1 = 2-step
    /// short-range shadows, 0 = full.
    static func qualityMode(forIterations iterations: Int) -> Int32 {
        iterations <= 7 ? 2 : (iterations <= 9 ? 1 : 0)
    }

    init(preset: FractalPreset) {
        let fc = preset.deriveFunctionConstants()
        fractalType = preset.fractalType.rawValue
        iterations = fc.fractalIterations
        shadowIterations = fc.shadowIterations
        qualityMode = fc.qualityMode
        neon = fc.neonModeEnabled
        power = fc.mandelbulbPower
        bubble = preset.effectiveSafetyBubbleEnabled
        let custom = preset.fractalType == .custom || preset.embeddedFormula != nil
        let replacesStack = preset.embeddedFormula?.effectKind == .spaceWarp
        let mask = spaceWarpTypeMask(preset.sceneState?.space.warpStack ?? preset.spaceWarpOps ?? [])
        spaceWarp = custom || mask != 0
        warpTypeMask = replacesStack ? nil : mask
        #if os(macOS)
        hands = false
        #endif
        // Presets do not own all device toggles. Prewarm a runtime-controlled
        // feature variant, also probed by live selection while the exact one builds.
    }

    var prewarmed: Self {
        var copy = self
        #if !os(macOS)
        copy.hands = nil
        #endif
        copy.sphereProjection = nil
        copy.shadows = nil
        copy.scenePrimitives = nil
        copy.bubbleSphere = nil
        copy.smartAdvance = nil
        return copy
    }

    private var suffix: String {
        "_Q\(qualityMode)_SI\(shadowIterations)" + (power.map { "_P\($0)" } ?? "")
            + (warpTypeMask.map { "_WM\(String($0, radix: 16))" } ?? "")
    }

    var cacheKey: String {
        var features = "_B\(bubble ? 1 : 0)_SW\(spaceWarp ? 1 : 0)"
        if let hands { features += "_HF\(hands ? 1 : 0)" }
        if let sphereProjection { features += "_SP\(sphereProjection ? 1 : 0)" }
        if let shadows { features += "_SH\(shadows ? 1 : 0)" }
        if let scenePrimitives { features += "_PR\(scenePrimitives ? 1 : 0)" }
        if bubbleSphere == true { features += "_BS1" }
        if let smartAdvance { features += "_SA\(smartAdvance ? 1 : 0)" }
        if foldSeams == true { features += "_FS1" }
        // Secondary iteration count is derived from type and primary count.
        let prefix = shaderHash.map { "CX\($0)_" } ?? ""
        return prefix + "FT\(fractalType)_FI\(iterations.map(String.init) ?? "L")" + features
            + "_N\(neon ? 1 : 0)" + suffix
    }

    func makeConstants() -> MTLFunctionConstantValues {
        let constants = MTLFunctionConstantValues()
        func integer(_ value: Int32, _ index: FunctionConstantIndex) {
            var value = value
            constants.setConstantValue(&value, type: .int, index: index.rawValue)
        }
        func boolean(_ value: Bool?, _ index: FunctionConstantIndex) {
            guard var value else { return }
            constants.setConstantValue(&value, type: .bool, index: index.rawValue)
        }
        if let iterations { integer(iterations, .FCIndexFractalIterations) } else { boolean(true, .FCIndexLiveIterations) }
        integer(shadowIterations, .FCIndexShadowIterations)
        integer(fractalType, .FCIndexFractalType)
        integer(qualityMode, .FCIndexQualityMode)
        if let power { integer(power, .FCIndexMandelbulbPower) }
        if let warpTypeMask { integer(warpTypeMask, .FCIndexWarpTypeMask) }
        boolean(neon, .FCIndexNeonModeEnabled)
        boolean(bubble, .FCIndexSafetyBubbleEnabled)
        boolean(spaceWarp, .FCIndexHasSpaceWarp)
        boolean(hands, .FCIndexHasHandField)
        boolean(sphereProjection, .FCIndexSphereProjection)
        boolean(shadows, .FCIndexShadowsEnabled)
        boolean(scenePrimitives, .FCIndexHasScenePrimitives)
        boolean(bubbleSphere == true ? true : nil, .FCIndexBubbleSphere)
        boolean(smartAdvance, .FCIndexSmartAdvance)
        boolean(foldSeams == true ? true : nil, .FCIndexFoldSeams)
        return constants
    }
}
