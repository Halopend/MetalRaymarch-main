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

enum ShaderControl: Equatable, Sendable {
    case parameter(String)
    case warp(UUID, SpaceWarpField)
}

struct RecentShaderControls {
    private var edits: [(control: ShaderControl, time: TimeInterval)] = []

    mutating func touch(_ control: ShaderControl, at time: TimeInterval) {
        edits.removeAll { $0.control == control }
        edits.append((control, time))
        if edits.count > 5 { edits.removeFirst() }
    }

    func isInteracting(at time: TimeInterval) -> Bool {
        guard let last = edits.last else { return false }
        return time - last.time < 2
    }

    mutating func active(at time: TimeInterval, lifetime: TimeInterval = 5) -> [ShaderControl] {
        edits.removeAll { time - $0.time >= lifetime }
        return edits.map(\.control)
    }
}

/// Driver assignments captured in the same settings transaction as the values.
/// The collections share their backing storage with the authored configuration.
struct ShaderParameterDrivers: Equatable, Sendable {
    var recentControls: [ShaderControl] = []
    var recentWarpSlots: [UUID: Int] = [:]
    var mappings: [MusicReactiveMapping] = []
    var isolatedMapping: UUID?
    var gestures: [String: GestureActionBinding] = [:]
    var playing = false
    var cycleSlots: [Int] = []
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
    var animatesZoom = false
    var animatesRail = false
    var polarRotation: FormulaPolarRotation?
    var juliaDrift = false
    var lightingPlay = false
    var fractalType = FractalModelType.mandelbox
    var formulaBinding: UUID?
    var geometryBindings: FormulaGeometryBindings?

    /// These numeric values are function constants only on a settled shader.
    /// A keyframe or music driver must not spawn a new specialization per tick.
    var drivesSpecialization: Bool {
        let bulb = FormulaCatalog.bakesMandelbulbPower(fractalType)
        if playing && (keyframeChannels.contains(.iterations) || (bulb && animatedFormulaCount > 0)) { return true }
        if bulb && cycleSlots.contains(0) { return true }
        return mappings.contains { mapping in
            guard isolatedMapping.map({ $0 == mapping.id }) ?? mapping.isEnabled else { return false }
            return mapping.target == .iterations || (bulb && mapping.target == .formulaParam0)
        }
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

    init(library: MTLLibrary, hash: String, pipeline: MTLRenderPipelineState, formula: EmbeddedFormula?, surfaceEffect: SurfaceEffectConfig = .standard) {
        self.library = library; self.hash = hash; self.pipeline = pipeline; self.formula = formula
        self.surfaceEffect = surfaceEffect
    }
}




/// Immutable render input captured at a completed scene transaction.
@dynamicMemberLookup
struct RenderSettingsSnapshot: Sendable {
    var deferLiteralBuild = false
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
    // World-space translation the Linear Rail animation added on top of the base
    // position this frame (position already includes it). Kept separately so the
    // Bounding Shape can be pinned in place while the rail slides content past it
    // — see boundingShapeCenterModel(modelMatrix:). Zero when the rail is off.
    let linearRailWorldOffset: SIMD3<Float>
    let fractalIterations: Int
    let maxRaySteps: Int
    let edgeDetectionEffect: EdgeDetectionEffect
    let convolutionEffect: ConvolutionEffect
    let spaceWarpStack: SpaceWarpStack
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
}

extension RenderSettingsSnapshot {
    var geometryIterations: Int {
        max(0, fractalIterations + Int(self.deIterationMismatch.rounded()))
    }

    /// The settled Mandelbulb pipeline snaps near-integer powers. Its live
    /// counterparts and the march guide must see precisely the same geometry.
    func applyCompositorGeometry(to eye: inout Uniforms) {
        eye.fractalIterations = Int32(geometryIterations)
        if let power = FormulaCatalog.specializedMandelbulbPower(fractalType: self.fractalType,
                                                                formulaParams: self.formulaParams) {
            eye.formulaParams.params.0 = Float(power)
        }
    }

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

/// Shader compatibility and permission to compile are independent. Input
/// alone never makes an already-built specialization more expensive to use.
enum CompositorShaderStage: String, Sendable {
    case interactive, balanced, settled

    static func requested(interacting: Bool, recentEdits: Bool) -> Self {
        if interacting { return .interactive }
        return recentEdits ? .balanced : .settled
    }

    static let preference: [Self] = [.settled, .balanced, .interactive]

    /// One demanded build. A stationary scene doesn't need a run of three
    /// extra compiles before it can bake its stable parameters.
    var buildStage: Self? { self == .interactive ? nil : self }
}

/// A silent music mapping, looking at the menu, or moving the view should
/// not hold a stationary scene on a runtime-iteration shader.
struct CompositorShaderActivity {
    private var lastChange: TimeInterval?

    mutating func stage(for identity: FragmentPipelineIdentity, previous: FragmentPipelineIdentity?,
                        interacting: Bool, driven: Bool, now: TimeInterval) -> CompositorShaderStage {
        if let previous, identity.fractalType == previous.fractalType,
           identity.shaderHash == previous.shaderHash {
            if identity.iterations != previous.iterations || identity.power != previous.power {
                lastChange = now
            }
        } else {
            lastChange = nil
        }
        let lifetime = driven ? ShaderCompilationGate.editLifetime : 2
        let changing = lastChange.map { now - $0 < lifetime } ?? false
        return .requested(interacting: interacting, recentEdits: changing)
    }
}

/// One value owns every fragment specialization decision: cache identity,
/// fast-path equality, prewarm fallback, and Metal constants cannot drift apart.
struct FragmentPipelineIdentity: Equatable, Sendable {
    /// The identity the compositor renderer draws a frame with. Shared with
    /// the visionOS launch prewarm so both build the same cache key.
    static func mainPass(for settings: RenderSettingsSnapshot) -> FragmentPipelineIdentity {
        FragmentPipelineIdentity(settings: settings, iterations: settings.geometryIterations,
                                        neon: settings.colorSchemeParams.neonIntensity > 0)
    }

    private(set) var stage: CompositorShaderStage = .settled
    var shaderHash: String?
    var fractalType: Int32
    var iterations: Int32
    var shadowIterations: Int32
    var qualityMode: Int32
    var neon: Bool
    var power: Int32?
    var bubble: Bool
    var spaceWarp: Bool
    /// FC_WARP_TYPE_MASK. nil leaves the constant undefined (every warp kernel
    /// compiled in): custom libraries, whose warp bypasses the built-in stack.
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

    /// The march step budget is deliberately NOT part of the identity: the
    /// loop bound is scaled by a per-ray quality factor at run time, so baking
    /// it bought no unrolling and only forced a recompile (and a slow generic
    /// fallback window) on every Max Ray Steps slider tick or preset click.
    init(settings: RenderSettingsSnapshot, iterations: Int, neon: Bool) {
        shaderHash = settings.shaderBinding?.hash
        fractalType = settings.fractalType.rawValue
        self.iterations = Int32(iterations)
        shadowIterations = reducedSecondaryIterationsForShader(iterations: iterations,
            fractalType: settings.fractalType, forShadow: true)
        qualityMode = Self.qualityMode(forIterations: iterations)
        self.neon = neon
        power = FormulaCatalog.specializedMandelbulbPower(fractalType: settings.fractalType,
                                                         formulaParams: settings.formulaParams)
        bubble = settings.safetyBubbleEnabled
        spaceWarp = settings.hasSpaceWarp
        warpTypeMask = settings.shaderBinding == nil ? settings.spaceWarpTypeMask : nil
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
        let mask = spaceWarpTypeMask(preset.sceneState?.space.warpStack ?? preset.spaceWarpOps ?? [])
        spaceWarp = custom || mask != 0
        warpTypeMask = custom ? nil : mask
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

    /// Canonicalize omitted constants too, so identity equality, cache keys
    /// and the actual Metal function all agree about what remains live.
    func variant(_ stage: CompositorShaderStage) -> Self {
        guard stage != .settled else { return self }
        var result = self
        result.stage = stage
        result.iterations = 0
        result.shadowIterations = 0
        result.qualityMode = 0
        result.power = nil
        if stage == .interactive {
            result.neon = false
            result.bubble = false
            result.spaceWarp = false
            result.warpTypeMask = nil
            result.scenePrimitives = nil
            result.bubbleSphere = nil
            result.smartAdvance = nil
            result.hands = nil
            result.sphereProjection = nil
            result.shadows = nil
        }
        return result
    }

    var interactive: Self { variant(.interactive) }

    private var suffix: String {
        "_Q\(qualityMode)_SI\(shadowIterations)" + (power.map { "_P\($0)" } ?? "")
            + (warpTypeMask.map { "_WM\(String($0, radix: 16))" } ?? "")
    }

    var cacheKey: String {
        let prefix = shaderHash.map { "CX\($0)_" } ?? ""
        if stage == .interactive { return prefix + "FT\(fractalType)_interactive" }
        var features = "_B\(bubble ? 1 : 0)_SW\(spaceWarp ? 1 : 0)"
        if let hands { features += "_HF\(hands ? 1 : 0)" }
        if let sphereProjection { features += "_SP\(sphereProjection ? 1 : 0)" }
        if let shadows { features += "_SH\(shadows ? 1 : 0)" }
        if let scenePrimitives { features += "_PR\(scenePrimitives ? 1 : 0)" }
        if bubbleSphere == true { features += "_BS1" }
        if let smartAdvance { features += "_SA\(smartAdvance ? 1 : 0)" }
        if stage == .balanced {
            let mask = warpTypeMask.map { "_WM\(String($0, radix: 16))" } ?? ""
            return prefix + "FT\(fractalType)_balanced" + features + "_N\(neon ? 1 : 0)" + mask
        }
        // Secondary iteration count is derived from type and primary count.
        return prefix + "FT\(fractalType)_FI\(iterations)" + features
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
        integer(fractalType, .FCIndexFractalType)
        if stage == .settled {
            integer(iterations, .FCIndexFractalIterations)
            integer(shadowIterations, .FCIndexShadowIterations)
            integer(qualityMode, .FCIndexQualityMode)
            if let power { integer(power, .FCIndexMandelbulbPower) }
        } else {
            boolean(true, .FCIndexLiveIterations)
            if stage == .interactive { return constants }
        }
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
        return constants
    }
}
