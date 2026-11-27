import Foundation
import simd
@preconcurrency import Metal

/// Immutable GPU resources retained by the scene snapshot that selected them.
final class SceneShaderBinding: @unchecked Sendable {
    let id = UUID()
    let library: MTLLibrary
    let hash: String
    let pipeline: MTLRenderPipelineState
    let formula: EmbeddedFormula?
    let surfaceEffect: SurfaceEffectConfig

    init(library: MTLLibrary, hash: String, pipeline: MTLRenderPipelineState, formula: EmbeddedFormula?, surfaceEffect: SurfaceEffectConfig = .standard) {
        self.library = library; self.hash = hash; self.pipeline = pipeline; self.formula = formula
        self.surfaceEffect = surfaceEffect
    }
}




/// Immutable render input captured at a completed scene transaction.
@dynamicMemberLookup
struct RenderSettingsSnapshot: Sendable {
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
    // World-space translation the Linear Rail animation added on top of the base
    // position this frame (position already includes it). Kept separately so the
    // Bounding Shape can be pinned in place while the rail slides content past it
    // — see boundingShapeCenterModel(modelMatrix:). Zero when the rail is off.
    let linearRailWorldOffset: SIMD3<Float>
    let fractalIterations: Int
    let maxRaySteps: Int
    let convolutionEffect: ConvolutionEffect
    let spaceWarpStack: SpaceWarpStack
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

    // Spring blob navigation
    let springDisplacement: SIMD3<Float>
    let springActive: Bool
    let leftHandedMode: Bool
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
    var shaderHash: String?
    var fractalType: Int32
    var iterations: Int32
    var raySteps: Int32
    var shadowIterations: Int32
    var qualityMode: Int32
    var neon: Bool
    var colorIterations: Int32
    var power: Int32?
    var bubble: Bool
    var spaceWarp: Bool
    var hands: Bool?
    var sphereProjection: Bool?
    var shadows: Bool?

    init(settings: RenderSettingsSnapshot, iterations: Int,
         raySteps: Int, neon: Bool) {
        shaderHash = settings.shaderBinding?.hash
        fractalType = settings.fractalType.rawValue
        self.iterations = Int32(iterations)
        self.raySteps = Int32(raySteps)
        shadowIterations = reducedSecondaryIterationsForShader(iterations: iterations,
            fractalType: settings.fractalType, forShadow: true)
        qualityMode = iterations <= 7 ? 2 : (iterations <= 9 ? 1 : 0)
        self.neon = neon
        colorIterations = Int32(settings.colorIterations)
        power = FormulaCatalog.specializedMandelbulbPower(fractalType: settings.fractalType,
                                                         formulaParams: settings.formulaParams)
        bubble = settings.safetyBubbleEnabled
        spaceWarp = settings.spaceWarpStack.count > 0 || settings.shaderBinding != nil
        #if os(macOS)
        hands = false
        #else
        hands = settings.handAttractionEnabled
        #endif
        // Specialize authored toggles, never transient tracking/grid availability
        // or animated blend/strength values.
        sphereProjection = settings.sphereProjectionEnabled
        shadows = settings.shadowsEnabled
    }

    init(preset: FractalPreset) {
        let fc = preset.deriveFunctionConstants()
        fractalType = preset.fractalType.rawValue
        iterations = fc.fractalIterations
        raySteps = fc.maxRaySteps
        shadowIterations = fc.shadowIterations
        qualityMode = fc.qualityMode
        neon = fc.neonModeEnabled
        colorIterations = fc.colorIterations
        power = fc.mandelbulbPower
        bubble = preset.effectiveSafetyBubbleEnabled
        spaceWarp = preset.effectiveHasSpaceWarp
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
        return copy
    }

    private var suffix: String {
        "_Q\(qualityMode)_CI\(colorIterations)_SI\(shadowIterations)" + (power.map { "_P\($0)" } ?? "")
    }

    var cacheKey: String {
        var features = "_B\(bubble ? 1 : 0)_SW\(spaceWarp ? 1 : 0)"
        if let hands { features += "_HF\(hands ? 1 : 0)" }
        if let sphereProjection { features += "_SP\(sphereProjection ? 1 : 0)" }
        if let shadows { features += "_SH\(shadows ? 1 : 0)" }
        // Secondary iteration count is derived from type and primary count.
        let prefix = shaderHash.map { "CX\($0)_" } ?? ""
        return prefix + "FT\(fractalType)_FI\(iterations)_RS\(raySteps)" + features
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
        integer(iterations, .FCIndexFractalIterations)
        integer(shadowIterations, .FCIndexShadowIterations)
        integer(raySteps, .FCIndexMaxRaySteps)
        integer(fractalType, .FCIndexFractalType)
        integer(qualityMode, .FCIndexQualityMode)
        integer(colorIterations, .FCIndexColorIterations)
        if let power { integer(power, .FCIndexMandelbulbPower) }
        boolean(neon, .FCIndexNeonModeEnabled)
        boolean(bubble, .FCIndexSafetyBubbleEnabled)
        boolean(spaceWarp, .FCIndexHasSpaceWarp)
        boolean(hands, .FCIndexHasHandField)
        boolean(sphereProjection, .FCIndexSphereProjection)
        boolean(shadows, .FCIndexShadowsEnabled)
        boolean(false, .FCIndexDebugHierarchical)
        return constants
    }
}
