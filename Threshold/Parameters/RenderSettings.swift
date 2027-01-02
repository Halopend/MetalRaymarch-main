 import Foundation
import os
import simd
import Synchronization

/// Recursive lock built on `os_unfair_lock`: a few nanoseconds uncontended, and
/// a waiting render thread donates its priority to the holder (NSRecursiveLock
/// does neither). Frame evaluation nests hundreds of acquisitions per frame.
final class RecursiveUnfairLock: @unchecked Sendable {
    private let unfair: os_unfair_lock_t
    private let owner = Atomic<UInt>(0)
    private var depth = 0

    init() {
        unfair = .allocate(capacity: 1)
        unfair.initialize(to: os_unfair_lock())
    }
    deinit {
        unfair.deinitialize(count: 1)
        unfair.deallocate()
    }

    @inline(__always)
    func lock() {
        let current = UInt(bitPattern: pthread_self())
        if owner.load(ordering: .relaxed) == current {
            depth += 1
            return
        }
        os_unfair_lock_lock(unfair)
        owner.store(current, ordering: .relaxed)
        depth = 1
    }

    @inline(__always)
    func unlock() {
        depth -= 1
        if depth == 0 {
            owner.store(0, ordering: .relaxed)
            os_unfair_lock_unlock(unfair)
        }
    }
}

enum SceneTransitionStyle: String, CaseIterable, Identifiable {
    case instant = "Instant", smooth = "Smooth", linear = "Linear", easeIn = "Ease In", easeOut = "Ease Out"
    var id: String { rawValue }
    func progress(_ value: Float) -> Float {
        let t = max(0, min(1, value))
        switch self {
        case .instant: return 1
        case .smooth: return t * t * (3 - 2 * t)
        case .linear: return t
        case .easeIn: return t * t * t
        case .easeOut: return 1 - pow(1 - t, 3)
        }
    }
}

struct GestureConfigurationSnapshot: Sendable {
    let version: UInt64
    let menuToggleEnabled: Bool
    let menuToggleMode: MenuToggleGestureMode
    let perFingerTapEnabled: Bool
    let leftTapActions: [PerFingerTapAction]
    let rightTapActions: [PerFingerTapAction]
    let tapActivateThreshold: Float
    let tapReleaseThreshold: Float
    let tapHoldDuration: Float
    let tapCooldown: Float

    static let initial = GestureConfigurationSnapshot(
        version: 0,
        menuToggleEnabled: GestureDefaults.menuToggleGestureEnabled,
        menuToggleMode: GestureDefaults.menuToggleGestureMode,
        perFingerTapEnabled: GestureDefaults.perFingerTapLayerAvailable && GestureDefaults.perFingerTapGestureEnabled,
        leftTapActions: GestureDefaults.perFingerTapLeftActions.map { $0 == .toggleMenu ? .none : $0 },
        rightTapActions: GestureDefaults.perFingerTapRightActions.map { $0 == .toggleMenu ? .none : $0 },
        tapActivateThreshold: GestureDefaults.perFingerTapActivateThreshold,
        tapReleaseThreshold: GestureDefaults.perFingerTapReleaseThreshold,
        tapHoldDuration: GestureDefaults.perFingerTapHoldDuration,
        tapCooldown: GestureDefaults.perFingerTapCooldown
    )
}

/// Playback, gesture, and music composition are evaluation state. They are
/// deliberately outside SceneState and never serialized into a shared scene.
struct RenderPlaybackState: Sendable {
    // Animation-override model for rotation (quaternion) and zoom (detailScale).
    // These mirror the animationBase + manualOffset model used by position/shape so a
    // grab gesture overrides rotation/zoom even while the playing scene animates them.
    // applyKeyframe writes the scene value into the *base*; the grab writes the manual
    // override; the effective target is base ∘ override (quaternion compose for rotation,
    // additive for detailScale). identity/zero override == "no override".

    // === ANIMATION BASE + MANUAL OFFSETS ===
    // Animation drives base values. Manual gestures apply offsets when animation is playing.

    // === ANIMATION AUDIO (MUSIC) OFFSETS ===
    // Parallel to the gesture `_manualOffset*` layer above. During animation playback
    // applyKeyframe / the formula rebuild own the backing vars every frame, so a music
    // write that sets the absolute value is overwritten and "music stops working".
    // Instead, the dispatcher deposits the pure music delta here while playing, and the
    // same composers that add `manualOffset` also add `audioOffset` — so music modulates
    // *around* the live animated value. Centered at zero; the music engine refreshes them
    // every frame (≈0 when silent), so unlike `manualOffset` they are NOT decayed.
    // Which effect channels the *current* scene keyframe drives. When false the channel
    // is user-owned and the dispatcher's plain absolute music write already survives, so
    // the playback-relative offset path (which only applyKeyframe consumes) is skipped.

    var isAnimationPlaying: Bool = false
    var animationBaseMinDistance: Float = 0.8
    var animationBaseFoldingLimit: Float = 1.0
    var animationBaseSphereRadius: Float = 0.5
    var animationBaseFractalScale: Float = 2.8
    var animationBasePosition: SIMD3<Float> = SIMD3<Float>(0.1, 0.1, 0.1)
    var animationBaseWorldRotation: simd_quatf = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)
    var animationBaseDetailScale: Float = 1.0
    var animationBaseGlowIntensity: Float = 0.0
    var animationBaseBloomStrength: Float = 0.0
    var animationBaseFogIntensity: Float = 0.32
    var animationBaseSaturation: Float = 1.5
    var manualOffsetMinDistance: Float = 0.0
    var manualOffsetFoldingLimit: Float = 0.0
    var manualOffsetSphereRadius: Float = 0.0
    var manualOffsetFractalScale: Float = 0.0
    var manualOffsetPosition: SIMD3<Float> = .zero
    /// Pad travel is integrated directly. Other position gestures still use the spring.
    var viewTravel = SIMD3<Float>.zero
    /// Gesture override of zoom during animation, added to the scene's animated base:
    /// effective = animationBaseDetailScale + manualOffsetDetailScale. 0 == no override.
    var manualOffsetDetailScale: Float = 0.0
    var manualOffsetGlowIntensity: Float = 0.0
    var manualOffsetBloomStrength: Float = 0.0
    var manualOffsetFogIntensity: Float = 0.0
    var manualOffsetSaturation: Float = 0.0
    var manualOffsetHueSpeed: Float = 0.0
    var animationBaseHueSpeed: Float = 0.0
    // === ANIMATION AUDIO (MUSIC) OFFSET ACCESSORS ===
    // Set by the parameter dispatcher (music delta) while playing; read by applyKeyframe
    // when it composes the live value on top of the animation base.
    var audioOffsetMinDistance: Float = 0.0
    var audioOffsetFoldingLimit: Float = 0.0
    var audioOffsetSphereRadius: Float = 0.0
    var audioOffsetFractalScale: Float = 0.0
    var audioOffsetGlowIntensity: Float = 0.0
    var audioOffsetBloomStrength: Float = 0.0
    var audioOffsetFogIntensity: Float = 0.0
    var audioOffsetSaturation: Float = 0.0
    var audioOffsetHueSpeed: Float = 0.0
    var sceneDrivesGlow: Bool = false
    var sceneDrivesBloom: Bool = false
    var sceneDrivesFog: Bool = false
    var sceneDrivesSaturation: Bool = false
    var sceneDrivesHueSpeed: Bool = false
    var animatedFormulaCount = 0
    var shaderKeyframeChannels: ShaderKeyframeChannels = []
    var manualRotationOffset: simd_quatf = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)  // identity = none
    var animationBaseFormulaParams: [Float] = {
        let defaults = FractalModelType.mandelbox.defaultFormulaParams()
        return (0..<16).map { FormulaCatalog.getParam(defaults, index: $0) }
    }()
    var manualOffsetFormulaParams: [Float] = Array(repeating: 0.0, count: 16)
    var audioOffsetFormulaParams: [Float] = Array(repeating: 0.0, count: 16)
}

/// Pad displacement uses screen coordinates. Hold the thumb at its drawn
/// position while the outer part of the travel progressively adds speed.
struct ViewMovement: Equatable, Sendable {
    static let centered = ViewMovement(.zero)
    static let baseSpeed: Float = 1.6
    static let speedOptions = [1, 2, 4, 8, 16]
    static let defaultMultiplier = 4

    let offset: SIMD2<Float>
    private let gain: Float
    var speedMultiplier: Float { min(1, simd_length(offset)) * gain }

    init(_ displacement: SIMD2<Float>, topSpeed: Int = Self.defaultMultiplier) {
        let radius = simd_length(displacement)
        let deadZone: Float = 0.055
        guard radius.isFinite, radius > deadZone else {
            offset = .zero
            gain = 1
            return
        }
        let travel = (min(1, radius) - deadZone) / (1 - deadZone)
        offset = displacement * (travel / radius)

        // Keep the first quarter identical at every setting for fine positioning.
        let ramp = max(0, (travel - 0.25) / 0.75)
        let limit = Self.speedOptions.contains(topSpeed) ? topSpeed : Self.defaultMultiplier
        gain = 1 + Float(limit - 1) * ramp * ramp
    }

    /// Mouse, keyboard and pad travel use the same zoom compensation.
    static func translationScale(detailScale: Float) -> Float {
        GestureDefaults.translationSensitivity * simd_clamp(1 / pow(max(detailScale, 0.01), 0.3), 0.5, 2)
    }

    func sceneDelta(back: SIMD2<Float>, detailScale: Float, deltaTime: Float) -> SIMD3<Float> {
        // The camera stays fixed. Translate the scene opposite the requested
        // travel, independent of the fractal's own rotation.
        let right = SIMD2(back.y, -back.x)
        let delta = -(offset.x * right + offset.y * back)
        return SIMD3(delta.x, 0, delta.y) * (Self.baseSpeed * gain * Self.translationScale(detailScale: detailScale) * deltaTime)
    }
}

/// Transient per-frame evaluation state: smoothing targets and velocities,
/// cycle phases, orbit motion, scene-transition easing, audio levels. None of
/// it is authored or persisted; it is advanced once per frame by the evaluator
/// inside the scene transaction.
struct FrameDynamics {
    var audioLevel: Float = 0.0
    var bassLevel: Float = 0.0
    var midLevel: Float = 0.0
    var trebleLevel: Float = 0.0
    var beatIntensity: Float = 0.0
    var limitFlash: Float = 0.0
    var colorSchemeTransitionProgress: Float = 1.0
    var colorSchemeAutoTimer: Float = 0.0
    var colorSchemeCycleIndex: Int = 0
    var paletteBeforeCycling: (scheme: ColorScheme, gradient: GradientState)?
    var colorAnimTime: Float = 0.0
    var lightAnimTime: Float = 0.0
    var huePhase: Float = 0.0
    var pulsePhase: Float = 0.0
    var fogHuePhase: Float = 0.0
    var gradientPhase: Float = 0.0
    /// Phase, in cycles, of each effect modulator (see `EffectModulator`).
    var modulatorPhases: [EffectModulator.Target: Float] = [:]
    var animationActivityFactor: Float = 1.0
    var mixedFogMultiplier: Float = 1.0
    var mixedFogMultiplierPrimed = false
    var polarRotationAccum: Float = 0.0
    var juliaDriftAccum: Float = 0.0
    var geometryState: GeometryState = .dynamic
    var isGeometryGestureActive: Bool = false
    var geometryStableFrameCount: Int = 0
    var stepMultiplier: Float = 1.0
    var targetMinDistance: Float = 0.8
    var targetFoldingLimit: Float = 1.0
    var targetSphereRadius: Float = 0.5
    var targetFractalScale: Float = 2.8
    var targetPosition: SIMD3<Float> = SIMD3<Float>(0.1, 0.1, 0.1)
    var viewMovement = ViewMovement.centered
    var isViewRotating = false
    var viewBack = SIMD2<Float>(0, 1)
    var targetWorldRotation: simd_quatf = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)
    // A manual zoom or a scene load establishes a new starting point. Only
    // the automatic descent advances the live target independently of it.
    private(set) var manualDetailScale: Float = 1.0
    var autoZoomScale: Float?
    // Offset in cycles, independent of the authored Zoom Phase and manual zoom.
    var repeatZoomPhase: Double = 0
    var targetDetailScale: Float {
        get { autoZoomScale ?? manualDetailScale }
        set {
            manualDetailScale = newValue
            autoZoomScale = nil
        }
    }
    var velocityMinDistance: Float = 0.0
    var velocityFoldingLimit: Float = 0.0
    var velocitySphereRadius: Float = 0.0
    var velocityFractalScale: Float = 0.0
    var velocityPosition: SIMD3<Float> = .zero
    var orbitBeatLatched = false
    var orbitVelocity = SIMD3<Float>.zero
    var orbitDirection = SIMD3<Float>(0, 1, 0)
    var orbitCountdown: Float = 0
    var stRotation = simd_quatf(angle: 0, axis: SIMD3<Float>(0, 1, 0))
    var sceneTransitionArmed = false
    var sceneTransitionActive = false
    var sceneTransitionElapsed: Float = 0
    var stMinDistance: Float = 0
    var stFoldingLimit: Float = 0
    var stSphereRadius: Float = 0
    var stFractalType: FractalModelType = .mandelbox

    /// Formula slots are authored targets. Resolve them identically for
    /// smoothing and for settled snapshots taken before the first frame.
    mutating func syncBoundGeometryTargets(_ params: FormulaParams, bindings: FormulaGeometryBindings?) {
        guard let bindings else { return }
        if let index = bindings.minDistance { targetMinDistance = FormulaCatalog.getParam(params, index: index) }
        if let index = bindings.foldingLimit { targetFoldingLimit = FormulaCatalog.getParam(params, index: index) }
        if let index = bindings.sphereRadius { targetSphereRadius = FormulaCatalog.getParam(params, index: index) }
        if let index = bindings.fractalScale { targetFractalScale = FormulaCatalog.getParam(params, index: index) }
    }
}

@dynamicMemberLookup
final class RenderSettings: @unchecked Sendable {
    // Shared depth pipeline settings (raymarch + depth output + MetalFX input)
    static let maxViewDistance: Float = 12.0

    // Infinite Zoom cycles a leading radial repeat or advances detailScale
    // within the normal camera limits. Both use signed log-units per second.
    static let infiniteZoomMaxRate: Float = 1.5    // cap on |log-units/sec|
    static let infiniteZoomMinScale: Float = 0.02  // deepest zoom-out (detailScale)
    // The local ray frame supports four more doublings. Absolute coordinates
    // inside arbitrary formula code still use Float, so keep camera zoom finite.
    static let infiniteZoomMaxScale: Float = 65_536
    /// A test or a benchmark, as for `EngineTrialSwitch.atLaunch`.
    fileprivate static let isUnderTest = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        || ProcessInfo.processInfo.environment["THRESHOLD_BENCHMARK"] != nil
    /// How far the shape may be moved from the origin, along each axis, at a zoom of 1 or less.
    static let positionLimit: Float = 100
    /// The same at any zoom. A zoom toward a surface moves the shape's centre away in step with the zoom, so the
    /// limit grows with it: the point looked at stays as near the shape as it was.
    static func positionLimit(detailScale: Float) -> Float { positionLimit * max(1, detailScale) }
    // A scene transaction nests existing property accessors. One recursive lock
    // protects both individual accesses and complete scene/evaluation commits;
    // readers cannot capture the middle of a preset or keyframe application.
    private var preparedShaders: [String: SceneShaderBinding] = [:]
    private var preparedShaderOrder: [String] = []
    private var requestedShaderHash: String?
    private var selectedShader: SceneShaderBinding?
    var surfaceEffect: SurfaceEffectConfig {
        get { withLock { authored.display.surfaceEffect ?? (authored.display.lightingMode == .simple ? .simple(ambient: authored.display.simpleAmbientFill) : .standard) } }
        set { withSceneTransaction {
            authored.display.surfaceEffect = newValue
            selectFormulaShader(selectedFormula)
        } }
    }
    private func shaderSelectionKey(_ formula: EmbeddedFormula?, surface: SurfaceEffectConfig) -> String? {
        let formulaHash = formula?.isBundledConstructionPrimitive == true ? nil : formula?.sourceHash
        guard formulaHash != nil || surface.needsCustomLibrary else { return nil }
        return (formulaHash ?? "0") + ":" + surface.shaderKey
    }
    private var selectedFormula: EmbeddedFormula?
    private var selectedFormulaDescriptor = FractalTypeDescriptor.customPlaceholder

    /// Preparation cannot change the visible scene. Rebinding the same formula
    /// after renderer startup is safe: its settings already request that formula.
    func registerPreparedShader(_ binding: SceneShaderBinding, for formula: EmbeddedFormula?) {
        withSceneTransaction {
            guard let key = shaderSelectionKey(formula, surface: binding.surfaceEffect) else { return }
            preparedShaders[key] = binding
            preparedShaderOrder.removeAll { $0 == key }
            preparedShaderOrder.append(key)
            while preparedShaderOrder.count > 8 {
                preparedShaders.removeValue(forKey: preparedShaderOrder.removeFirst())
            }
            if requestedShaderHash == key,
               selectedShader?.library !== binding.library || selectedShader?.pipeline !== binding.pipeline {
                selectedShader = binding
                _sceneLoadGeneration &+= 1
            }
        }
    }

    func hasPreparedShader(for formula: EmbeddedFormula?, surface: SurfaceEffectConfig) -> Bool {
        withLock {
            guard let key = shaderSelectionKey(formula, surface: surface) else { return true }
            return preparedShaders[key] != nil
        }
    }

    /// Call within the transaction that applies this formula's parameters.
    func selectFormulaShader(_ formula: EmbeddedFormula?) {
        withSceneTransaction {
            selectedFormula = formula
            selectedFormulaDescriptor = formula.map { FractalTypeDescriptor.custom($0) } ?? .customPlaceholder
            requestedShaderHash = shaderSelectionKey(formula, surface: surfaceEffect)
            selectedShader = requestedShaderHash.flatMap { preparedShaders[$0] }
            if authored.geometry.fractalType == .custom, let bindings = geometryBindingsLocked {
                if let index = bindings.minDistance { authored.geometry.minDistance = FormulaCatalog.getParam(authored.geometry.formulaParams, index: index); dynamics.targetMinDistance = authored.geometry.minDistance }
                if let index = bindings.foldingLimit { authored.geometry.foldingLimit = FormulaCatalog.getParam(authored.geometry.formulaParams, index: index); dynamics.targetFoldingLimit = authored.geometry.foldingLimit }
                if let index = bindings.sphereRadius { authored.geometry.sphereRadius = FormulaCatalog.getParam(authored.geometry.formulaParams, index: index); dynamics.targetSphereRadius = authored.geometry.sphereRadius }
                if let index = bindings.fractalScale { authored.geometry.fractalScale = FormulaCatalog.getParam(authored.geometry.formulaParams, index: index); dynamics.targetFractalScale = authored.geometry.fractalScale }
            }
        }
    }

    private var geometryBindingsLocked: FormulaGeometryBindings? {
        (authored.geometry.fractalType == .custom ? selectedFormulaDescriptor : authored.geometry.fractalType.descriptor).geometryBindings
    }

    var geometryBindings: FormulaGeometryBindings? { withLock { geometryBindingsLocked } }

    private func writeBoundGeometryParamLocked(_ index: Int?, _ value: Float) {
        guard let index else { return }
        FormulaCatalog.setParam(&authored.geometry.formulaParams, index: index, value: value)
        if !playback.isAnimationPlaying { playback.animationBaseFormulaParams[index] = value }
    }

    private let _lock = RecursiveUnfairLock()
    private var _persistenceSuppressionDepth: Int = 0
    private var _sceneReplacementDepth = 0

    @inline(__always)
    private func withLock<T>(_ body: () -> T) -> T {
        _lock.lock()
        defer { _lock.unlock() }
        return body()
    }

    /// Synchronous only: never await, perform IO, or acquire a renderer lock in
    /// this scope. ParameterPipeline locks are always acquired AFTER this lock.
    @discardableResult
    func withSceneTransaction<T>(_ body: () throws -> T) rethrows -> T {
        _lock.lock()
        defer { _lock.unlock() }
        return try body()
    }

    /// Applies a change that would move the camera, such as a type's defaults,
    /// and puts the view back before a frame can be drawn. A view still easing
    /// somewhere keeps its goal.
    func keepingView(_ body: () -> Void) {
        withSceneTransaction {
            let live = (position, worldRotation, scale, detailScale)
            let goal = (targetPosition, targetWorldRotation, targetDetailScale)
            body()
            (position, worldRotation, scale, detailScale) = live
            (targetPosition, targetWorldRotation, targetDetailScale) = goal
        }
    }

    /// Replacing authored scene state invalidates frame/modulation history once
    /// at the outermost commit, including direct preset and preview restores.
    @discardableResult
    func withSceneReplacement<T>(_ body: () throws -> T) rethrows -> T {
        try withPersistenceSuppressed {
            _sceneReplacementDepth += 1
            defer {
                _sceneReplacementDepth -= 1
                if _sceneReplacementDepth == 0 {
                    _sceneLoadGeneration &+= 1
                    dynamics.repeatZoomPhase = 0
                    _orbitEnabled = false
                    dynamics.orbitVelocity = .zero
                    dynamics.viewMovement = .centered
                    dynamics.isViewRotating = false
                    playback.viewTravel = .zero
                }
            }
            return try body()
        }
    }

    /// Run mutations without feeding their intermediate values back into
    /// SettingsPersistence. This is the mutation-origin boundary between
    /// scene/session state and device/user preferences.
    @discardableResult
    func withPersistenceSuppressed<T>(_ body: () throws -> T) rethrows -> T {
        try withSceneTransaction {
            _persistenceSuppressionDepth += 1
            defer { _persistenceSuppressionDepth -= 1 }
            return try body()
        }
    }

    private var persistenceIsSuppressed: Bool {
        withLock { _persistenceSuppressionDepth > 0 }
    }
    
    // ── UserDefaults init helpers ──────────────────────────────────────────
    // Collapse the repetitive 4-line closure pattern into one-liners.
    
    /// Load a persisted Bool, returning `fallback` if the key has never been set.
    /// (All four loaders return the code default under
    /// `SettingsPersistence.benchmarkHermetic` — see that flag for why.)
    private static func loadBool(_ key: String, default fallback: Bool) -> Bool {
        guard !SettingsPersistence.benchmarkHermetic,
              UserDefaults.standard.object(forKey: key) != nil else { return fallback }
        return UserDefaults.standard.bool(forKey: key)
    }

    /// Load a persisted Float, returning `fallback` when the key has never been written.
    private static func loadFloat(_ key: String, default fallback: Float) -> Float {
        guard !SettingsPersistence.benchmarkHermetic,
              UserDefaults.standard.object(forKey: key) != nil else { return fallback }
        return UserDefaults.standard.float(forKey: key)
    }

    /// Load a persisted Int, returning `fallback` when the key has never been written.
    private static func loadInt(_ key: String, default fallback: Int) -> Int {
        guard !SettingsPersistence.benchmarkHermetic,
              UserDefaults.standard.object(forKey: key) != nil else { return fallback }
        return UserDefaults.standard.integer(forKey: key)
    }

    private static func loadGestureBinding(_ key: String,
                                           default fallback: GestureActionBinding) -> GestureActionBinding {
        guard !SettingsPersistence.benchmarkHermetic else { return fallback }
        let defaults = UserDefaults.standard
        if let data = defaults.data(forKey: key),
           let decoded = try? JSONDecoder().decode(GestureActionBinding.self, from: data) {
            return decoded
        }
        return fallback
    }

    private static func loadMusicReactiveMappings(_ key: String) -> [MusicReactiveMapping] {
        let defaults = UserDefaults.standard
        if !SettingsPersistence.benchmarkHermetic,
           let data = defaults.data(forKey: key),
           let decoded = try? JSONDecoder().decode([MusicReactiveMapping].self, from: data) {
            return sanitizeMusicReactiveMappings(decoded)
        }
        let defaultsList: [MusicReactiveMapping] = [
            MusicReactiveTarget.fractalScale.defaultMapping(enabled: true),
            MusicReactiveTarget.glow.defaultMapping(enabled: true),
            MusicReactiveTarget.fog.defaultMapping(enabled: true),
        ]
        if !SettingsPersistence.benchmarkHermetic,
           let data = try? JSONEncoder().encode(defaultsList) {
            defaults.set(data, forKey: key)
        }
        return defaultsList
    }

    private static func sanitizeMusicReactiveMappings(_ input: [MusicReactiveMapping]) -> [MusicReactiveMapping] {
        var uniqueMappings = Set<MusicReactiveMappingKey>()
        var cleaned: [MusicReactiveMapping] = []
        for var mapping in input {
            mapping.sanitizeInPlace()
            // Core/formula targets remain unique by target. Transform stack slots
            // deliberately retain one mapping per exposed field, so a transform's
            // amount and its own parameters can react to audio independently.
            guard uniqueMappings.insert(mapping.identityKey).inserted else { continue }
            cleaned.append(mapping)
        }
        return cleaned
    }

    private var playback = RenderPlaybackState()
    private var dynamics = FrameDynamics()

    subscript<Value>(dynamicMember path: WritableKeyPath<RenderPlaybackState, Value> & Sendable) -> Value {
        get { withLock { playback[keyPath: path] } }
        set { withLock { playback[keyPath: path] = newValue } }
    }

    /// Canonical scene values are the sole backing store for scene domains.
    /// Preferences, smoothing, and modulation history stay outside this value.
    private var authored = SceneState()
    private struct DevicePreferences {
        var quality = DeviceQualityValues()
        var gestures = GestureConfig()
        var showMusicShortcuts = false
        var leftHandedMode = UserDefaults.standard.bool(forKey: "leftHandedMode")
        var viewportTiltControlEnabled = UserDefaults.standard.bool(forKey: "macTiltControlEnabled")
        // Off unless turned on: scroll and pinch move the camera, as in
        // every other scene, until the repeat is attached to them.
        var scrollRepeatZoomEnabled = UserDefaults.standard.bool(forKey: "View.scrollRepeatZoom")
        // A test or a benchmark draws scenes as they are saved, whatever was last chosen in the app, and leaves that choice alone.
        var zoomToSurfaceEnabled = !RenderSettings.isUnderTest && UserDefaults.standard.bool(forKey: "View.zoomToSurface")
    }
    private var device = DevicePreferences()

    // Compatibility projections for typed UI keypaths and persisted domains.
    // Internal frame evaluation reads the authored/device stores directly.
    private var qualityValues: QualityConfig {
        get { QualityConfig(scene: authored.quality.values, device: device.quality) }
        set { authored.quality.values = newValue.scene; device.quality = newValue.device }
    }
    private var displayValues: DisplayConfig {
        get { DisplayConfig(scene: authored.display, showMusicShortcuts: device.showMusicShortcuts) }
        set { authored.display = newValue.scene; device.showMusicShortcuts = newValue.showMusicShortcuts }
    }

    /// `settled` reports eased geometry at the value it is heading for instead
    /// of where it is this frame. A scene transition, a reset or gesture
    /// smoothing moves `authored.geometry` toward the targets over many
    /// frames; a snapshot taken mid-ease describes neither the scene that was
    /// loaded nor an edit. Comparisons and reset targets must use it.
    func captureSceneState(immersionStyle: String? = nil, settled: Bool = false) -> SceneState {
        withLock {
            var state = authored
            // During playback the animation owns the displayed values and the
            // targets are not where the scene is heading.
            if settled && !playback.isAnimationPlaying {
                // Some files store an in-flight shape alongside the final
                // formula values. Resolve on a copy without advancing the view.
                var targets = dynamics
                targets.syncBoundGeometryTargets(state.geometry.formulaParams, bindings: geometryBindingsLocked)
                state.geometry.minDistance = targets.targetMinDistance
                state.geometry.foldingLimit = targets.targetFoldingLimit
                state.geometry.sphereRadius = targets.targetSphereRadius
                state.geometry.fractalScale = targets.targetFractalScale
                state.geometry.position = dynamics.targetPosition
                state.geometry.worldRotation = dynamics.targetWorldRotation
                state.geometry.detailScale = dynamics.manualDetailScale
                if let palette = dynamics.paletteBeforeCycling {
                    // Cycling replaces just the preset and its stops. Mapping,
                    // repeat, offset and smoothing remain independently editable.
                    state.color.colorScheme = palette.scheme
                    state.color.gradientState.applyPalette(palette.gradient)
                }
            }
            state.quality.resolutionScale = device.quality.resolutionScale
            state.quality.tileSize = device.quality.tileSize
            state.quality.coneMarchStrength = device.quality.coneMarchStrength
            state.presentation.immersionStyle = immersionStyle
            return state
        }
    }

    init() {
        let quality = Self.initialQualityConfig()
        authored.quality.values = quality.scene
        device.quality = quality.device
        authored.geometry.position = SIMD3<Float>(0.1, 0.1, 0.1)
        authored.audioReactive = Self.initialAudioReactiveConfig()
        authored.lighting = Self.initialLightingConfig()
        device.gestures = Self.initialGestureConfig()
        device.showMusicShortcuts = Self.loadBool("showMusicShortcuts", default: false)
        // One-time migration: existing installs persisted quality values under bare UserDefaults keys (still read at declaration
        // above). The QualityConfig domain was never written, so seed it once from
        // the already-initialized quality fields. New installs (domain present) and
        // subsequent launches skip this.
        if SettingsPersistence.load(QualityConfig.self, domain: .quality) == nil {
            SettingsPersistence.save(qualityConfig, domain: .quality)
        }
        withLock { _recomputeFingerMappingFlag_locked() }
    }

    private var _fractalIterations: Int = QualityConfig.defaultFractalIterations   // Low preset default on first launch
    private var _maxRaySteps: Int = QualityConfig.defaultMaxRaySteps               // Low preset default on first launch
    private static func initialQualityConfig() -> QualityConfig {
        var value = QualityConfig()
        #if os(visionOS)
        value.resolutionScale = 1.0
        #endif
        value.smartAdvanceEnabled = loadBool("smartAdvanceEnabled", default: QualityConfig.defaultSmartAdvanceEnabled)
        value.adaptiveRenderQualityEnabled = loadBool("adaptiveRenderQualityEnabled", default: QualityConfig.defaultAdaptiveRenderQualityEnabled)
        value.adaptiveUpscaleEnabled = loadBool("adaptiveUpscaleEnabled", default: QualityConfig.defaultAdaptiveUpscaleEnabled)
        value.coneMarchStrength = ControlCatalog.coneMarchStrength.clamp(
            loadFloat("coneMarchStrength", default: QualityConfig.defaultConeMarchStrength)
        )  // 0 = off; defaults to 84%, with an extended range up to 200%
        // Edge Coverage AA left the controls (Dec 2026): it changed 0.2% of
        // the picture or less for up to 1.4 ms and only with Cone Marching on.
        // A stored "on" is ignored; the benchmark harness can still enable it.
        value.coneCoverageAAEnabled = false
        value.overRelaxationMax = loadFloat("overRelaxationMax", default: 1.4)
        value.distanceLODStrength = 0
        value.shadowsEnabled = loadBool("shadowsEnabled", default: true)
        value.boundingSphereSkipEnabled = loadBool("boundingSphereSkipEnabled", default: false)
        value.boundingShapeRadius = loadFloat("boundingShapeRadius", default: ControlCatalog.boundingShapeRadius.defaultValue)
        value.boundingShapeFogMode = loadInt("boundingShapeFogMode", default: 0)
        value.boundingShapeShadowDepth = loadFloat("boundingShapeShadowDepth", default: 0.35)
        value.boundingShapeType = loadFloat("boundingShapeType", default: 0.0)
        value.boundToSpaceEnabled = loadBool("boundToSpaceEnabled", default: false)
        value.boundToSpaceMode = loadInt("boundToSpaceMode", default: 0)
        value.boundSpaceWidth = loadFloat("boundSpaceWidth", default: 4.0)
        value.boundSpaceDepth = loadFloat("boundSpaceDepth", default: 4.0)
        value.boundSpaceHeight = loadFloat("boundSpaceHeight", default: 2.5)
        value.boundAmbientStrength = loadFloat("boundAmbientStrength", default: 0.5)
        value.hitDistance = loadFloat("hitDistance", default: value.hitDistance)
        value.zoomFogCompensationEnabled = loadBool("zoomFogCompensationEnabled", default: value.zoomFogCompensationEnabled)
        return value
    }
    // Transient music offsets keyed by (slot, field) → additive delta, written by the
    // music engine each frame and folded into each op's chosen field at snapshot time.
    // NOT persisted (it's live modulation, not authored state); empty = no modulation.
    private var _spaceWarpAudioOffsets: [SpaceWarpFieldKey: Float] = [:]
    // Runtime-only education access boundary. RenderSettings defaults to permissive
    // for lower-level render/test callers; AppModel applies the persisted user mode
    // before a renderer starts, and the Transformations UI updates it immediately
    // whenever mode or mapped progress changes.
    private var _spaceWarpAllowsUnmappedInteraction = true
    private var _spaceWarpMappedKindIDs: Set<Int32> = []
    // Unchanged snapshots reuse the whole buffer. After a slider or audio update
    // the packer can still reuse each slot's unchanged derived operands.
    private var _cachedPackedSpaceWarpStack: SpaceWarpStack?
    private var _spaceWarpPacker = SpaceWarpStackPacker()
    // Authored slot, fixed across audio frames so a modulation temporarily
    // hiding the repeat cannot switch the driver to physical camera zoom.
    private var repeatZoomSlot: Int?
    // Specialization follows the authored kinds and groups across audio frames.
    private var _authoredWarpTypeMask: Int32 = 0
    /// A stack shown in place of the authored one while a simplification is
    /// previewed. Render only: never saved, and dropped by any stack edit.
    private var _spaceWarpPreviewStack: [SpaceWarpOpValue]?
    private var _previewWarpTypeMask: Int32?
    private var _previewRepeatZoomSlot: Int?
    /// The leading repeat of the stack being rendered: the previewed one while
    /// a preview is up. Indexes that stack, as the packed slot map does.
    private var renderedRepeatZoomSlot: Int? {
        _spaceWarpPreviewStack != nil ? _previewRepeatZoomSlot : repeatZoomSlot
    }
    private static func initialAudioReactiveConfig() -> AudioReactiveConfig {
        var value = AudioReactiveConfig()
        value.fractalAudioReactiveEnabled = loadBool("fractalAudioReactiveEnabled", default: true)
        value.fractalAudioAmount = loadFloat("fractalAudioAmount", default: 0.6)
        value.fractalBeatPunch = loadFloat("fractalBeatPunch", default: 0.7)
        value.fractalAudioDamping = loadFloat("fractalAudioDamping", default: 0.0)
        value.musicReactiveMappings = loadMusicReactiveMappings("musicReactiveMappings")
        return value
    }
    /// Runtime-only audition state. The persisted mapping array remains untouched
    /// so ending isolation restores every prior enabled flag exactly.
    private var _isolatedMusicReactiveMappingID: UUID?
    /// Derived from `authored.audioReactive.musicReactiveMappings`; recomputed by
    /// `_recomputeFingerMappingFlag_locked()` at every mutation site (init,
    /// setter, audio-reactive config restore).
    private var _hasEnabledFingerInputMapping: Bool = false

    // NOTE: the per-scene performance overrides that used to live here
    // (cone-march compatibility gate, recommended-quality governor floor) were
    // removed: scenes must render through exactly the same pipeline and the
    // same user settings as every other scene — a scene-level override creates
    // a silent disparity between curated scenes and user-authored ones.
    // Bounding-edge treatment: 0 = off, 1 = Ghost Fade (translucent, the original
    // combined RGB+alpha fade), 2 = Inner Shadow (opaque RGB-only darken).
    // Bounding Shape family/preset — same encoding as safetyBubbleShape (0...1 =
    // sphere/cube morph, 2...6 = discrete platonic solids).
    // Bound to Space: clip the fractal to an assumed rectangular room in WORLD
    // meters (floor at y = 0, centered on the user's starting position). Mode:
    // 0 = Match Space (closed box), 1 = Ceiling Open, 2 = Walls Open.
    // Object Cutouts: projected see-through windows around nearby real objects
    // (visionOS plane detection). Device-local comfort setting — not scene state.
    
    // HUD display
    private var _isMenuInteractionActive: Bool = false // True while interacting with menu UI (hover/drag)
    private var _activeGestureIndex: Int = 0         // Currently active gesture (0=none, 1=index, 2=middle, 3=ring)

    // ── Per-hand × per-finger × direction gesture binding slots ──────────
    private static func initialGestureConfig() -> GestureConfig {
        var value = GestureConfig()
        value.gestureBindings = {
            var bindings: [String: GestureActionBinding] = [:]
            let defaults = GestureDefaults.defaultBindings

            func handMode(for key: String) -> GestureHandMode {
                if key.hasPrefix("left")  { return .left }
                if key.hasPrefix("right") { return .right }
                return .both
            }

            for (key, fallback) in defaults {
                let loaded = loadGestureBinding(key, default: fallback)
                bindings[key] = RenderSettings.validated(loaded, forHandMode: handMode(for: key))
            }

            return bindings
        }()
        value.useRelativeGestures = loadBool("useRelativeGestures", default: GestureDefaults.useRelativeGestures)
        value.menuToggleGestureEnabled = loadBool("menuToggleGestureEnabled", default: GestureDefaults.menuToggleGestureEnabled)
        value.menuToggleGestureMode = {
            let key = "menuToggleGestureMode"
            guard UserDefaults.standard.object(forKey: key) != nil else { return GestureDefaults.menuToggleGestureMode }
            let raw = UserDefaults.standard.integer(forKey: key)
            return MenuToggleGestureMode(rawValue: Int32(raw)) ?? GestureDefaults.menuToggleGestureMode
        }()
        value.perFingerTapGestureEnabled = loadBool("perFingerTapGestureEnabled", default: GestureDefaults.perFingerTapGestureEnabled)
        value.perFingerTapLeftActions = GestureDefaults.loadPerFingerTapActions(keyPrefix: "perFingerTapLeft")
        value.perFingerTapRightActions = GestureDefaults.loadPerFingerTapActions(keyPrefix: "perFingerTapRight")
        value.perFingerTapActivateThreshold = loadFloat("perFingerTapActivateThreshold", default: GestureDefaults.perFingerTapActivateThreshold)
        value.perFingerTapReleaseThreshold = loadFloat("perFingerTapReleaseThreshold", default: GestureDefaults.perFingerTapReleaseThreshold)
        value.perFingerTapHoldDuration = loadFloat("perFingerTapHoldDuration", default: GestureDefaults.perFingerTapHoldDuration)
        value.perFingerTapCooldown = loadFloat("perFingerTapCooldown", default: GestureDefaults.perFingerTapCooldown)
        return value
    }

    // Per-finger tap-to-palm gesture layer
    private var _gestureConfigurationVersion: UInt64 = 1

    // macOS-only: orbit the fractal by tilting the laptop (Sudden Motion Sensor).

    // Safety bubble controls (defaults live on SafetyBubbleConfig: on for
    // visionOS comfort, off on desktop)

    // Hand Attraction: a per-hand interaction sphere (visionOS only) that pulls
    // the fractal surface toward each tracked palm — the inverse of the safety
    // bubble's push-away carve. ON by default (out of beta 2026-07-06). Defaults
    // mirror HandAttractionConfig (tuned 2026-07-02).

    // === COLOR SCHEME ===
    // Controls the color palette and post-processing for fractal coloring
    private var _colorScheme: ColorScheme = .classic      // Current color scheme
    static let colorSchemeCycle: [ColorScheme] = ColorScheme.allCases
    
    // === MODULAR LIGHTING EFFECTS ===
    // Card-based lighting system with presets and individual effect toggles
    // Integrated cycle phases. Each is ∫ rate·dt rather than clock·speed, so changing a
    // speed slider (or an audio transient nudging the rate) only bends the future curve —
    // it never rescales the accumulated phase, which is what used to snap the colours.
    static func initialLightingConfig() -> LightingConfig {
        var value = LightingConfig()
        value.hueRotationEffect = .off
        value.pulseEffect = .off
        value.glowEffect = .off
        value.bloomEffect = .off
        value.edgeDetectionEffect = .off
        value.convolutionEffect = .off
        value.fogEffect = .off
        value.gradientCycleEffect = .off
        value.linearRailEffect = .off
        value.beatFlashEffect = .off
        value.polarRotationEffect = .off
        value.juliaDriftEffect = .off
        return value
    }
    /// Eased mixed-immersion fog attenuation applied at pack time (1.0 = full
    /// authored fog). Fog reads heavy against passthrough, so in .mixed the
    /// packed intensity is scaled down by a band-based factor. Not persisted —
    /// re-derived each frame by `updateMixedFogMultiplierLocked`.
    
    // === GEOMETRY STABILITY STATE ===
    // Tracks whether geometry parameters have settled for optimization
    private let geometrySettleThreshold: Float = 0.001       // Threshold for considering parameters settled
    
    // === GMT-FRACTALS OPTIMIZATIONS ===
    // Step over-relaxation: >1.0 takes larger steps for faster convergence.
    // 1.0 = safe default, 1.2-1.5 during stable geometry, reduced during interaction.
    
    // === GRADIENT COLORING SYSTEM ===
    // Replaces hardcoded palettes with user-editable gradient stops.
    
    // === GESTURE TARGET VALUES ===
    // These are set by gestures asynchronously. Renderer interpolates from current to target each frame.
    // This decouples gesture detection (30Hz async) from render smoothing (90Hz sync).
    
    // === TWO-POINT GRAB GESTURE: World rotation + scale ===
    // Driven by two-hand middle-finger pinch grab gesture.
    // worldRotation is a unit quaternion applied in the model matrix.
    // detailScale is a multiplier applied on top of the base `authored.geometry.scale`.
    // Driven by two-hand grab gesture (pulling hands apart/together).
    // Named "detail" to distinguish from Mandelbox `fractalScale` parameter.

    // === VELOCITY STATE FOR SMOOTH DAMP ===
    // Track velocities for critically-damped spring interpolation

    var minDistance: Float {
        get { withLock { authored.geometry.minDistance } }
        set { withLock { authored.geometry.minDistance = newValue; writeBoundGeometryParamLocked(geometryBindingsLocked?.minDistance, newValue) } }
    }
    
    var scale: Float {
        get { withLock { authored.geometry.scale } }
        set { withLock { authored.geometry.scale = newValue } }
    }
    
    var position: SIMD3<Float> {
        get { withLock { authored.geometry.position } }
        set { withLock { authored.geometry.position = newValue } }
    }

    /// Independently placed scene-level SDF objects. The renderer has a fixed
    /// eight-record ABI; enforce that cap at the settings boundary so UI,
    /// persistence, previews, and the GPU always agree.
    var scenePrimitives: [ScenePrimitive] {
        get { withLock { authored.geometry.scenePrimitives } }
        set {
            withLock {
                authored.geometry.scenePrimitives = Array(newValue.prefix(ScenePrimitive.maximumCount))
            }
        }
    }
    
    /// Self-similar repeats of the base primitive, capped to the GPU record count.
    var primitiveRepeats: [PrimitiveRepeat] {
        get { withLock { authored.geometry.primitiveRepeats } }
        set {
            withLock {
                authored.geometry.primitiveRepeats = Array(newValue.prefix(PrimitiveRepeat.maximumCount))
            }
        }
    }

    // --- Two-point grab world rotation (unit quaternion) ---
    var worldRotation: simd_quatf {
        get { withLock { authored.geometry.worldRotation } }
        set { withLock { authored.geometry.worldRotation = newValue } }
    }
    var targetWorldRotation: simd_quatf {
        get { withLock { dynamics.targetWorldRotation } }
        set { withLock { dynamics.targetWorldRotation = newValue } }
    }
    /// Detail scale factor (multiplied with base scale) — driven by grab gesture
    var detailScale: Float {
        get { withLock { authored.geometry.detailScale } }
        set { withLock { authored.geometry.detailScale = newValue } }
    }
    var targetDetailScale: Float {
        get { withLock { dynamics.targetDetailScale } }
        set { withLock { dynamics.targetDetailScale = newValue } }
    }

    /// Stopping freezes the current view. The repeat offset stays transient.
    var infiniteZoomEnabled: Bool {
        get { withLock { authored.motion.infiniteZoomEnabled } }
        set {
            withLock {
                if !newValue, let scale = dynamics.autoZoomScale {
                    dynamics.targetDetailScale = scale
                }
                authored.motion.infiniteZoomEnabled = newValue
            }
        }
    }
    /// Signed continuous-zoom rate in log-units/sec (e^(rate·dt) per frame).
    /// Positive dives in; negative pulls out. Clamped to ±infiniteZoomMaxRate.
    var infiniteZoomRate: Float {
        get { withLock { authored.motion.infiniteZoomRate } }
        set { withLock { authored.motion.infiniteZoomRate = max(-Self.infiniteZoomMaxRate, min(Self.infiniteZoomMaxRate, newValue)) } }
    }

    var fractalScale: Float {
        get { withLock { authored.geometry.fractalScale } }
        set { withLock { authored.geometry.fractalScale = newValue; writeBoundGeometryParamLocked(geometryBindingsLocked?.fractalScale, newValue) } }
    }
    
    /// Current effective fractal iterations
    var fractalIterations: Int {
        get { withLock { _fractalIterations } }
        set {
            withLock {
                _fractalIterations = newValue.clamped(to: ControlCatalog.iterations.allowedIntegerRange)
            }
        }
    }
    
    /// Current effective ray steps
    var maxRaySteps: Int {
        get { withLock { _maxRaySteps } }
        set { withLock { _maxRaySteps = newValue } }
    }
    
    /// Base fractal iterations set by user
    var baseFractalIterations: Int {
        get { withLock { authored.quality.values.baseFractalIterations } }
        set {
            withLock {
                let clamped = newValue.clamped(to: ControlCatalog.iterations.allowedIntegerRange)
                authored.quality.values.baseFractalIterations = clamped
                _fractalIterations = clamped  // Also update current
            }
            persistQuality()
        }
    }

    /// Base ray steps set by user
    var baseMaxRaySteps: Int {
        get { withLock { authored.quality.values.baseMaxRaySteps } }
        set {
            withLock {
                let clamped = newValue.clamped(to: ControlCatalog.maxRaySteps.allowedIntegerRange)
                authored.quality.values.baseMaxRaySteps = clamped
                _maxRaySteps = clamped  // Also update current
            }
            persistQuality()
        }
    }
    
    var lightingPlay: Bool {
        get { withLock { authored.display.lightingPlay } }
        set { withLock { authored.display.lightingPlay = newValue } }
    }
    
    var spotlightBrightness: Float {
        get { withLock { authored.display.spotlightBrightness } }
        set { withLock { authored.display.spotlightBrightness = newValue.isFinite ? max(0, min(3, newValue)) : 1 } }
    }
    var sceneLights: SceneLights {
        get { withLock { authored.display.lights } }
        set { withLock { authored.display.lights = newValue.clamped } }
    }
    var lightMotionSpeed: Float {
        get { withLock { authored.display.lightMotionSpeed } }
        set { withLock { authored.display.lightMotionSpeed = newValue.isFinite ? max(0, min(3, newValue)) : 1 } }
    }
    var simpleAmbientFill: Float {
        get { withLock { authored.display.simpleAmbientFill } }
        set { withLock { authored.display.simpleAmbientFill = newValue.isFinite ? max(0, min(1, newValue)) : 0.16 } }
    }
    var lightingMode: LightingMode {
        get { withLock { authored.display.lightingMode } }
        set { withLock { authored.display.lightingMode = newValue } }
    }

    var sphericalInversionMode: SphericalInversionMode {
        get { withLock { authored.display.sphericalInversionMode } }
        set {
            withLock { authored.display.sphericalInversionMode = newValue }
            persistDisplay()
        }
    }

    /// Custom space-warp strength (0 = off). Drives the built-in "Twist" warp, or
    /// a loaded `.threshfx` space-warp effect once that overrides the GPU function.
    var spaceWarpStrength: Float {
        get { withLock { authored.space.warpStrength } }
        set { withLock { authored.space.warpStrength = ControlCatalog.spaceWarpStrength.clamp(newValue) } }
    }
    var spaceWarpParam1: Float {
        get { withLock { authored.space.warpOrigin.x } }
        set { withLock { authored.space.warpOrigin.x = newValue } }
    }
    var spaceWarpParam2: Float {
        get { withLock { authored.space.warpOrigin.y } }
        set { withLock { authored.space.warpOrigin.y = newValue } }
    }
    var spaceWarpParam3: Float {
        get { withLock { authored.space.warpOrigin.z } }
        set { withLock { authored.space.warpOrigin.z = newValue } }
    }

    /// The built-in Twist's rotation axis (orientation). Normalized on the GPU;
    /// `(0, 1, 0)` reproduces the original vertical twist. The origin point is
    /// carried by `spaceWarpParam1/2/3`.
    var spaceWarpAxis: SIMD3<Float> {
        get { withLock { authored.space.warpAxis } }
        set { withLock { authored.space.warpAxis = newValue } }
    }

    /// Twist origin point (x, y, z), backed by the generic warp params.
    var spaceWarpOrigin: SIMD3<Float> {
        get { withLock { authored.space.warpOrigin } }
        set { withLock { authored.space.warpOrigin = newValue } }
    }

    /// The composable domain-transform stack (Transformations UI). Order is the
    /// order of application; an empty stack means no transforms.
    /// Over-capacity stacks (only possible from an imported scene — the UI
    /// blocks additions past the cap) truncate to the GPU ABI here, keeping
    /// repeat groups intact, so the live stack can never render a
    /// group-sliced mutation of the authored fractal.
    /// Render this stack in place of the authored one, to compare speed before
    /// a simplification is committed. Nil ends the preview. Music offsets are
    /// not applied to it: its steps are not the mapped ones.
    var spaceWarpPreviewStack: [SpaceWarpOpValue]? {
        get { withLock { _spaceWarpPreviewStack } }
        set {
            withLock {
                let stack = newValue.map(spaceWarpOpsFittingGPUCap)
                guard stack != _spaceWarpPreviewStack else { return }
                _spaceWarpPreviewStack = stack
                _previewWarpTypeMask = stack.map { spaceWarpTypeMask($0) }
                _previewRepeatZoomSlot = stack.flatMap { Self.leadingRepeatSlot(in: $0) }
                _cachedPackedSpaceWarpStack = nil
            }
        }
    }

    var spaceWarpStack: [SpaceWarpOpValue] {
        get { withLock { authored.space.warpStack } }
        set {
            withLock {
                _spaceWarpPreviewStack = nil
                _previewWarpTypeMask = nil
                _previewRepeatZoomSlot = nil
                let previous = repeatZoomSlot.map { authored.space.warpStack[$0] }
                let stack = spaceWarpOpsFittingGPUCap(newValue)
                authored.space.warpStack = stack
                repeatZoomSlot = Self.leadingRepeatSlot(in: stack)
                let next = repeatZoomSlot.map { stack[$0] }
                // Repeat and camera zoom share a switch. Losing the repeat
                // during editing must not start moving the camera. A scene
                // replacement supplies its own motion settings.
                if _sceneReplacementDepth == 0, previous != nil, next == nil,
                   authored.motion.infiniteZoomEnabled {
                    infiniteZoomEnabled = false
                }
                // Editing the phase sets an absolute starting point. Keep our
                // progress when editing turn, scale factor or other operations.
                if previous?.id != next?.id || previous?.type != next?.type || previous?.p2 != next?.p2 {
                    dynamics.repeatZoomPhase = 0
                }
                _authoredWarpTypeMask = spaceWarpTypeMask(authored.space.warpStack)
                _spaceWarpAudioOffsets = allowedSpaceWarpAudioOffsetsLocked(
                    _spaceWarpAudioOffsets
                )
                _cachedPackedSpaceWarpStack = nil
            }
        }
    }

    static func leadingRepeatSlot(in stack: [SpaceWarpOpValue]) -> Int? {
        guard let slot = stack.firstIndex(where: { $0.isEffectivelyEnabled && !SpaceWarpStackSimplifier.isSkipped($0) }),
              stack[slot].groupID == nil,
              stack[slot].kind == .scaleRepeat || stack[slot].kind == .spiralRepeat else { return nil }
        return slot
    }

    /// The View page can set up a repeat without opening the transform editor.
    /// Honor the same interaction access as the live stack.
    var editableWarpKinds: Set<Int32>? {
        withLock { _spaceWarpAllowsUnmappedInteraction ? nil : _spaceWarpMappedKindIDs }
    }

    /// Apply the user-level transformation access policy without making it scene
    /// state. Locked Education operations can keep rendering as imported black boxes,
    /// but hidden music mappings cannot continue manipulating them behind the lesson
    /// gate. Passing `allowsUnmapped: true` is the Just Use policy.
    func setSpaceWarpInteractionAccess(allowsUnmapped: Bool,
                                       mappedKindIDs: Set<Int32>) {
        withLock {
            guard _spaceWarpAllowsUnmappedInteraction != allowsUnmapped
                    || _spaceWarpMappedKindIDs != mappedKindIDs else { return }
            _spaceWarpAllowsUnmappedInteraction = allowsUnmapped
            _spaceWarpMappedKindIDs = mappedKindIDs
            let allowedOffsets = allowedSpaceWarpAudioOffsetsLocked(
                _spaceWarpAudioOffsets
            )
            if allowedOffsets != _spaceWarpAudioOffsets {
                _spaceWarpAudioOffsets = allowedOffsets
                _cachedPackedSpaceWarpStack = nil
            }
        }
    }

    /// Replace the music-driven per-(slot, field) offsets atomically. Called once per
    /// audio frame by the music engine; pass `[:]` to clear (mapping removed / music
    /// off). Folded into each op's chosen field at snapshot time.
    func setSpaceWarpAudioOffsets(_ offsets: [SpaceWarpFieldKey: Float]) {
        withLock {
            let allowedOffsets = allowedSpaceWarpAudioOffsetsLocked(offsets)
            // Called every audio frame ("always publish"). Only invalidate the packed
            // cache when the offsets actually change, so the common no-transform-binding
            // case (an empty set re-published each frame) keeps the cache warm.
            guard _spaceWarpAudioOffsets != allowedOffsets else { return }
            _spaceWarpAudioOffsets = allowedOffsets
            _cachedPackedSpaceWarpStack = nil
        }
    }

    /// Filter at the render-settings mutation boundary, not only in SwiftUI. That
    /// keeps stale/imported mappings and delayed control callbacks from bypassing
    /// Education mode. Lock-free — call only from inside `withLock`.
    private func allowedSpaceWarpAudioOffsetsLocked(
        _ offsets: [SpaceWarpFieldKey: Float]
    ) -> [SpaceWarpFieldKey: Float] {
        return offsets.reduce(into: [:]) { allowed, entry in
            let slot = entry.key.slot
            guard authored.space.warpStack.indices.contains(slot) else { return }
            let rawKindID = authored.space.warpStack[slot].type
            guard SpaceWarpKind(rawValue: rawKindID) != nil,
                  authored.space.warpStack[slot].musicFieldDescriptor(entry.key.field) != nil,
                  _spaceWarpAllowsUnmappedInteraction
                    || _spaceWarpMappedKindIDs.contains(rawKindID) else { return }
            allowed[entry.key] = entry.value
        }
    }

    /// Apply the live music offsets to a copy of the stack, clamped to each op's
    /// own strength range. Lock-free — call only from inside `withLock`.
    private func spaceWarpStackWithAudioOffsetsLocked() -> [SpaceWarpOpValue] {
        if let preview = _spaceWarpPreviewStack { return preview }
        guard !_spaceWarpAudioOffsets.isEmpty else { return authored.space.warpStack }
        var ops = authored.space.warpStack
        for (key, delta) in _spaceWarpAudioOffsets where key.slot >= 0 && key.slot < ops.count {
            ops[key.slot].applyAudioDelta(delta, field: key.field)
        }
        return ops
    }

    /// Rebuild on the first snapshot after a stack edit or an audio offset change.
    /// Call only while holding the render-settings lock.
    private func packedSpaceWarpStackLocked() -> SpaceWarpStack {
        if let cached = _cachedPackedSpaceWarpStack { return cached }
        let effective = spaceWarpStackWithAudioOffsetsLocked()
        let packed = _spaceWarpPacker.pack(effective)
        _cachedPackedSpaceWarpStack = packed
        return packed
    }

    var audioLevel: Float {
        get { withLock { dynamics.audioLevel } }
        set { withLock { dynamics.audioLevel = max(0.0, min(1.0, newValue)) } }
    }
    
    var bassLevel: Float {
        get { withLock { dynamics.bassLevel } }
        set { withLock { dynamics.bassLevel = max(0.0, min(1.0, newValue)) } }
    }
    
    var midLevel: Float {
        get { withLock { dynamics.midLevel } }
        set { withLock { dynamics.midLevel = max(0.0, min(1.0, newValue)) } }
    }
    
    var trebleLevel: Float {
        get { withLock { dynamics.trebleLevel } }
        set { withLock { dynamics.trebleLevel = max(0.0, min(1.0, newValue)) } }
    }
    
    var beatIntensity: Float {
        get { withLock { dynamics.beatIntensity } }
        set { withLock { dynamics.beatIntensity = max(0.0, min(1.0, newValue)) } }
    }
    
    var bassSensitivity: Float {
        get { withLock { authored.audioReactive.bassSensitivity } }
        set {
            withLock { authored.audioReactive.bassSensitivity = max(0.0, min(2.0, newValue)) }
            persistAudioReactive()
        }
    }

    var midSensitivity: Float {
        get { withLock { authored.audioReactive.midSensitivity } }
        set {
            withLock { authored.audioReactive.midSensitivity = max(0.0, min(2.0, newValue)) }
            persistAudioReactive()
        }
    }

    var trebleSensitivity: Float {
        get { withLock { authored.audioReactive.trebleSensitivity } }
        set {
            withLock { authored.audioReactive.trebleSensitivity = max(0.0, min(2.0, newValue)) }
            persistAudioReactive()
        }
    }

    var beatSensitivity: Float {
        get { withLock { authored.audioReactive.beatSensitivity } }
        set {
            withLock { authored.audioReactive.beatSensitivity = max(0.0, min(2.0, newValue)) }
            persistAudioReactive()
        }
    }

    var fractalAudioReactiveEnabled: Bool {
        get { withLock { authored.audioReactive.fractalAudioReactiveEnabled } }
        set {
            withLock { authored.audioReactive.fractalAudioReactiveEnabled = newValue }
            persistAudioReactive()
        }
    }

    var fractalAudioAmount: Float {
        get { withLock { authored.audioReactive.fractalAudioAmount } }
        set {
            let clamped = max(0.0, min(1.0, newValue))
            withLock { authored.audioReactive.fractalAudioAmount = clamped }
            persistAudioReactive()
        }
    }

    var fractalBeatPunch: Float {
        get { withLock { authored.audioReactive.fractalBeatPunch } }
        set {
            let clamped = max(0.0, min(1.0, newValue))
            withLock { authored.audioReactive.fractalBeatPunch = clamped }
            persistAudioReactive()
        }
    }

    var fractalAudioDamping: Float {
        get { withLock { authored.audioReactive.fractalAudioDamping } }
        set {
            let clamped = newValue.clamped(to: AudioReactiveConfig.dampingRange)
            withLock { authored.audioReactive.fractalAudioDamping = clamped }
            persistAudioReactive()
        }
    }

    // MARK: - Arm-slider live updates (visionOS forearm music gesture)
    // The arm-slider gesture writes a new value every frame while the fingertip
    // is engaged. Routing that through the persisting setters above would thrash
    // UserDefaults, so the gesture uses these no-persist live setters during the
    // slide and calls persistAudioReactiveNow() once on release.
    func setFractalAudioAmountLive(_ v: Float) {
        let clamped = max(0.0, min(1.0, v))
        withLock { authored.audioReactive.fractalAudioAmount = clamped }
    }
    func setFractalAudioDampingLive(_ v: Float) {
        let clamped = v.clamped(to: AudioReactiveConfig.dampingRange)
        withLock { authored.audioReactive.fractalAudioDamping = clamped }
    }
    /// Persist the audio-reactive domain now (used by the arm-slider gesture on
    /// release, after a run of live setter writes).
    func persistAudioReactiveNow() {
        guard !persistenceIsSuppressed else { return }
        SettingsPersistence.save(audioReactiveConfig, domain: .audioReactive)
    }

    var musicReactiveMappings: [MusicReactiveMapping] {
        get { withLock { authored.audioReactive.musicReactiveMappings } }
        set {
            withLock {
                authored.audioReactive.musicReactiveMappings = Self.sanitizeMusicReactiveMappings(newValue)
                if let isolatedID = _isolatedMusicReactiveMappingID,
                   !authored.audioReactive.musicReactiveMappings.contains(where: { $0.id == isolatedID }) {
                    _isolatedMusicReactiveMappingID = nil
                }
                _recomputeFingerMappingFlag_locked()
            }
            persistAudioReactive()
        }
    }

    /// The mapping set consumed by the reactive engine. Isolation is projected
    /// at read time, never written into scene state or UserDefaults.
    var effectiveMusicReactiveMappings: [MusicReactiveMapping] {
        withLock { _effectiveMusicReactiveMappings_locked() }
    }

    var isolatedMusicReactiveMappingID: UUID? {
        withLock { _isolatedMusicReactiveMappingID }
    }

    /// Immediately changes the shared runtime projection used by every renderer.
    /// Passing nil returns to the persisted enabled states; passing another ID
    /// while active switches the audition target without losing that baseline.
    @discardableResult
    func setMusicReactiveIsolation(_ mappingID: UUID?) -> Bool {
        withLock {
            if let mappingID,
               !authored.audioReactive.musicReactiveMappings.contains(where: { $0.id == mappingID }) {
                return false
            }
            _isolatedMusicReactiveMappingID = mappingID
            _recomputeFingerMappingFlag_locked()
            return true
        }
    }

    /// Whether any enabled mapping reads a finger-pinch source. Cached and
    /// recomputed on mutation so the render loops can gate finger-input work
    /// per frame without copying the mappings array out of the lock and
    /// scanning it.
    var hasEnabledFingerInputMapping: Bool {
        withLock { _hasEnabledFingerInputMapping }
    }

    private func _recomputeFingerMappingFlag_locked() {
        _hasEnabledFingerInputMapping = _effectiveMusicReactiveMappings_locked().contains {
            $0.isEnabled && $0.source.isFingerInput
        }
    }

    private func _effectiveMusicReactiveMappings_locked() -> [MusicReactiveMapping] {
        guard let isolatedID = _isolatedMusicReactiveMappingID else {
            return authored.audioReactive.musicReactiveMappings
        }
        return authored.audioReactive.musicReactiveMappings.map { mapping in
            var projected = mapping
            projected.isEnabled = mapping.id == isolatedID
            return projected
        }
    }

    
    // ═══════════════════════════════════════════════════════════════════════════
    // AUDIO MODULATION SETTERS (bypass lighting preset tracking)
    // Used by Renderer for per-frame audio-reactive modulation without
    // triggering authored.lighting.lightingPreset = .custom every frame.
    // ═══════════════════════════════════════════════════════════════════════════
    
    /// Modulate glow intensity (respects user's enabled/disabled toggle)
    func audioModulateGlowIntensity(_ value: Float) {
        withLock {
            // Clamp to the control's authoritative 0…2 range (was 0…1 here, which
            // capped audio/animation playback below the manual slider's reach — a
            // value of e.g. 1.8 set by hand or stored in a keyframe was silently
            // clamped to 1.0 on the audio path).
            authored.lighting.glowEffect.intensity = ControlCatalog.glow.clamp(value)
        }
    }
    
    /// Modulate fog intensity (respects user's enabled/disabled toggle)
    func audioModulateFogIntensity(_ value: Float) {
        withLock {
            authored.lighting.fogEffect.intensity = ControlCatalog.fog.clamp(value)
        }
    }
    
    /// Modulate bloom strength (respects user's enabled/disabled toggle)
    func audioModulateBloomStrength(_ value: Float) {
        withLock {
            // Clamp to the control's authoritative 0…2 range (was 0…1, same
            // audio/animation under-reach bug as glow above).
            authored.lighting.bloomEffect.strength = ControlCatalog.bloom.clamp(value)
        }
    }
    
    /// Modulate hue rotation speed (respects user's enabled/disabled toggle)
    func audioModulateHueSpeed(_ value: Float) {
        withLock {
            authored.lighting.hueRotationEffect.speed = ControlCatalog.hueSpeed.clamp(value)
        }
    }
    
    /// Modulate color scheme saturation
    func audioModulateSaturation(_ value: Float) {
        withLock {
            authored.color.colorSchemeSaturation = ControlCatalog.saturation.clamp(value)
        }
    }

    /// Modulate the gradient phase offset ("Color Offset"). Writes the backing
    /// value directly (no persistence), mirroring the other `audioModulate*` setters.
    func audioModulateGradientOffset(_ value: Float) {
        withLock {
            authored.color.gradientState.gradient.offset = ControlCatalog.gradientOffset.clamp(value)
        }
    }

    /// Modulate a routed lighting scalar (fold seams, a bundled filter layer's
    /// parameter). Writes the backing value directly (no persistence), like the
    /// other `audioModulate*` setters.
    func audioModulateLighting(_ keyPath: WritableKeyPath<LightingConfig, Float> & Sendable,
                               spec: ControlSpec, _ value: Float) {
        withLock { authored.lighting[keyPath: keyPath] = spec.clamp(value) }
    }

    /// The Iteration Glow atmosphere's parameter `index`, when it is the
    /// scene's atmosphere (else `fallback`).
    func iterationGlowValue(_ index: Int, default fallback: Float) -> Float {
        withLock {
            let effect = authored.display.resolvedSurfaceEffect
            return effect.atmosphere?.id == BundledAtmosphereEffects.iterationGlowID ? effect.atmosphereValue(at: index) : fallback
        }
    }

    /// Modulate an Iteration Glow parameter. A uniform: no shader reselection,
    /// no persistence, like the other `audioModulate*` setters.
    func audioModulateIterationGlow(_ index: Int, spec: ControlSpec, _ value: Float) {
        withLock {
            var effect = authored.display.resolvedSurfaceEffect
            guard effect.atmosphere?.id == BundledAtmosphereEffects.iterationGlowID else { return }
            effect.setAtmosphereValue(spec.clamp(value), at: index)
            authored.display.surfaceEffect = effect
        }
    }

    /// Modulate the safety-bubble inner radius. Writes the private backing value
    /// directly (no persistence) so the audio layer can drive it every frame
    /// without spamming disk, mirroring the other `audioModulate*` effects.
    func audioModulateSafetyBubbleRadius(_ value: Float) {
        withLock {
            authored.safetyBubble.radius = ControlCatalog.safetyBubbleRadius.clamp(value)
        }
    }

    /// Modulate sphere-projection blend (gesture/audio path). Writes the backing
    /// value directly (no persistence), mirroring the other `audioModulate*` setters.
    func audioModulateSphereProjectionBlend(_ value: Float) {
        withLock {
            authored.display.sphereProjectionBlend = ControlCatalog.sphereProjectionBlend.clamp(value)
        }
    }

    /// Modulate sphere-projection radius (gesture/audio path). Writes the backing
    /// value directly (no persistence), mirroring the other `audioModulate*` setters.
    func audioModulateSphereProjectionRadius(_ value: Float) {
        withLock {
            authored.display.sphereProjectionRadius = ControlCatalog.sphereProjectionRadius.clamp(value)
        }
    }

    /// Modulate built-in Twist strength (gesture/audio path). Clamps 0…2.
    func audioModulateSpaceWarpStrength(_ value: Float) {
        withLock {
            authored.space.warpStrength = ControlCatalog.spaceWarpStrength.clamp(value)
        }
    }

    /// Modulate built-in Twist origin components (gesture/audio path).
    func audioModulateSpaceWarpOriginX(_ value: Float) { withLock { authored.space.warpOrigin.x = value } }
    func audioModulateSpaceWarpOriginY(_ value: Float) { withLock { authored.space.warpOrigin.y = value } }
    func audioModulateSpaceWarpOriginZ(_ value: Float) { withLock { authored.space.warpOrigin.z = value } }

    /// Generic, catalog-clamped audio-modulation entry (parameter-node hierarchy
    /// Slice 9). Clamps `value` to the routed descriptor's authoritative
    /// `ParameterCatalog` spec range — the single source of truth — then writes it
    /// through that descriptor's off-main settings binding.
    ///
    /// This is the sanctioned front door for driving a routed core/effect/space
    /// scalar from the audio layer: new parameters get audio modulation for free by
    /// authoring a descriptor, instead of hand-writing a per-name `audioModulate<Name>`
    /// setter with its own copied `ControlCatalog.<spec>.clamp` literal (the "6th
    /// registry" the migration set out to retire). The per-name setters remain because
    /// the animation-playback compose loop calls them directly; `ParameterCatalogTests`
    /// asserts each one clamps to its descriptor's spec, so the two clamp paths can't
    /// silently drift. No-op for an unknown id.
    ///
    /// Modulation uses the catalog interval even when the manual slider is widened.
    func audioModulate(targetID: String, value: Float) {
        guard let descriptor = RenderParameterCatalog.byID[targetID] else { return }
        let range = descriptor.spec.range
        descriptor.settings.write(self, value.isNaN ? range.lowerBound : value.clamped(to: range))
    }
    
    var foldingLimit: Float {
        get { withLock { authored.geometry.foldingLimit } }
        set { withLock { authored.geometry.foldingLimit = newValue; writeBoundGeometryParamLocked(geometryBindingsLocked?.foldingLimit, newValue) } }
    }
    
    var sphereRadius: Float {
        get { withLock { authored.geometry.sphereRadius } }
        set { withLock { authored.geometry.sphereRadius = newValue; writeBoundGeometryParamLocked(geometryBindingsLocked?.sphereRadius, newValue) } }
    }

    var resolutionScale: Float {
        get { withLock { device.quality.resolutionScale } }
        // Uses the platform's full range, including iOS's 10% minimum.
        set {
            withLock { device.quality.resolutionScale = ControlCatalog.resolutionScale.clamp(newValue) }
            persistQuality()
        }
    }

    /// visionOS-only: drives `layerRenderer.renderQuality`, the compositor's
    /// native, gaze-foveated drawable resolution. 1.0 = native (sharpest); lower
    /// lets the compositor render a smaller drawable and upscale it with a
    /// smoothed transition. Orthogonal to `resolutionScale` (the MetalFX input
    /// scale) — this is the preferred sharpness/perf lever on Vision Pro.
    var renderQuality: Float {
        get { withLock { device.quality.renderQuality } }
        set {
            withLock { device.quality.renderQuality = QualityConfig.clampedVisionRenderQuality(newValue) }
            persistQuality()
        }
    }

    /// visionOS-only: per-axis fraction of the foveated drawable region the
    /// scene is raymarched at before the spatial upscale; 1.0 = off. The
    /// renderer reads it through `resolvedVisionUpscaleScale()`. Always one of
    /// `QualityConfig.visionUpscaleScaleOptions`.
    var visionUpscaleScale: Float {
        get { withLock { device.quality.visionUpscaleScale } }
        set {
            withLock { device.quality.visionUpscaleScale = QualityConfig.nearestVisionUpscaleScaleOption(newValue) }
            persistQuality()
        }
    }

    /// A benchmark sweep is measuring the direct path: the upscale stays off
    /// whatever the stored scale or THRESHOLD_VISION_UPSCALE say. Run state,
    /// never persisted; `BenchmarkSweepPolicy` sets and clears it.
    var visionUpscaleForcedOff: Bool {
        get { withLock { _visionUpscaleForcedOff } }
        set { withLock { _visionUpscaleForcedOff = newValue } }
    }
    private var _visionUpscaleForcedOff = false

    /// The upscale scale the renderer uses this frame.
    func resolvedVisionUpscaleScale(override: String? = QualityConfig.visionUpscaleOverride) -> Float {
        let (stored, forcedOff) = withLock { (device.quality.visionUpscaleScale, _visionUpscaleForcedOff) }
        return QualityConfig.resolvedVisionUpscaleScale(stored, override: override, forcedOff: forcedOff)
    }

    var fractalType: FractalModelType {
        get { withLock { authored.geometry.fractalType } }
        set {
            // UserDefaults can synchronously deliver notifications. Resolve the
            // persisted replacement before taking the renderer lock, and defer
            // saving the outgoing snapshot until after releasing it.
            let restoredBindings = PerFractalGestureStore.load(for: newValue)
            var outgoingBindings: (
                bindings: [String: GestureActionBinding],
                fractalType: FractalModelType
            )?
            withLock {
                let oldValue = authored.geometry.fractalType
                authored.geometry.fractalType = newValue
                // Single descriptor lookup — reused for params and gesture validation.
                let definition = FormulaCatalog.shared.definition(for: newValue)
                let desc = definition.metadata

                // ── Per-fractal gesture binding save / restore ───────────
                // Save current gesture bindings under the old fractal type.
                if oldValue != newValue, _persistenceSuppressionDepth == 0 {
                    outgoingBindings = (device.gestures.gestureBindings, oldValue)
                }
                // Try to restore saved bindings for the new fractal type.
                if let saved = restoredBindings {
                    device.gestures.gestureBindings = saved
                }

                // Auto-set default formula params when switching types
                authored.geometry.formulaParams = definition.buildParams()
                _syncAnimationBaseFormulaParamsFromCurrent_locked()
                playback.manualOffsetFormulaParams = Array(repeating: 0.0, count: 16)

                // Apply per-type default color scheme if specified.
                if let scheme = desc.defaultColorScheme {
                    authored.color.colorScheme = scheme
                    dynamics.colorSchemeTransitionProgress = 0.0
                    syncGradientPresetForColorSchemeLocked(scheme)
                }

                // Rebind any gesture fingers assigned to core actions unsupported by
                // the new fractal type (e.g. fractalScale on non-Mandelbox), and
                // clean cross-type .parameter() bindings that belong to a different
                // fractal type.
                let supported = Set(desc.supportedCoreGestureActions)
                func sanitize(_ binding: inout GestureActionBinding) {
                    switch binding {
                    case .core(let action):
                        if !supported.contains(action) {
                            binding = .core(.none)
                        }
                    case .parameter(let descriptor):
                        // Universal core params (no formulaIndex, e.g. sphere
                        // projection) work on every fractal — keep them. Only
                        // type-specific formula params get cleared cross-type.
                        if descriptor.formulaIndex != nil && descriptor.fractalType != newValue {
                            binding = .core(.none)
                        }
                    case .parameterTriplet(let triplet):
                        if triplet.fractalType != newValue {
                            binding = .core(.none)
                        }
                    }
                }
                for key in device.gestures.gestureBindings.keys {
                    if var binding = device.gestures.gestureBindings[key] {
                        sanitize(&binding)
                        device.gestures.gestureBindings[key] = binding
                    }
                }

                // Restore default both-hand bindings for any slot that was
                // cleared to .none, provided the default is supported by the new type.
                // This ensures switching back to Mandelbox automatically re-enables
                // the standard geometry gesture mappings.
                let slotDefaults: [String: GestureActionBinding] = [
                    "bothIndexBinding":   .core(.grab),
                    "bothMiddleBinding":  .core(.minDistance),
                    "bothRingBinding":    .core(.fractalScale),
                    "rightIndexBinding":  .core(.translate),
                ]
                func restoreDefault(_ binding: inout GestureActionBinding, _ fallback: GestureActionBinding) {
                    if case .core(.none) = binding,
                       case .core(let action) = fallback,
                       supported.contains(action) {
                        binding = fallback
                    }
                }
                for (key, fallback) in slotDefaults {
                    if var binding = device.gestures.gestureBindings[key] {
                        restoreDefault(&binding, fallback)
                        device.gestures.gestureBindings[key] = binding
                    }
                }

                // Apply per-type default triplet bindings (e.g. Kleinian Mins/Maxs).
                let tripletDefaults = desc.defaultTripletBindings
                if !tripletDefaults.isEmpty,
                   let catDesc = FormulaCatalog.shared.descriptor(for: newValue) {
                    let detected = FormulaTripletDetector.triplets(in: catDesc.params)
                    for (slot, groupName) in tripletDefaults {
                        let key = slot.persistenceKey
                        let current = device.gestures.gestureBindings[key] ?? .core(.none)
                        guard case .core(.none) = current else { continue }
                        guard let group = detected.first(where: {
                            $0.groupName.caseInsensitiveCompare(groupName) == .orderedSame
                        }) else { continue }
                        let x = (index: group.x.index, name: group.x.name, lo: group.x.min, hi: group.x.max)
                        let y = (index: group.y.index, name: group.y.name, lo: group.y.min, hi: group.y.max)
                        let z = (index: group.z.index, name: group.z.name, lo: group.z.min, hi: group.z.max)
                        let lo = Swift.min(x.lo, y.lo, z.lo)
                        let hi = Swift.max(x.hi, y.hi, z.hi)
                        let triplet = GestureBindableTriplet(
                            fractalType: newValue,
                            groupName: group.groupName,
                            xNodeID: ParameterTargetID.formula(fractalType: newValue, formulaIndex: x.index, name: x.name),
                            yNodeID: ParameterTargetID.formula(fractalType: newValue, formulaIndex: y.index, name: y.name),
                            zNodeID: ParameterTargetID.formula(fractalType: newValue, formulaIndex: z.index, name: z.name),
                            xFormulaIndex: x.index,
                            yFormulaIndex: y.index,
                            zFormulaIndex: z.index,
                            range: lo...hi,
                            display: GestureDisplayMetadata(
                                title: "\(group.groupName) XYZ",
                                subtitle: catDesc.name,
                                icon: "move.3d"
                            )
                        )
                        device.gestures.gestureBindings[key] = .parameterTriplet(triplet)
                        // Mutual exclusion: clear the both-hand slot for this finger.
                        let bothKey = GestureSlot(hand: .both, finger: slot.finger).persistenceKey
                        device.gestures.gestureBindings[bothKey] = .core(.none)
                    }
                }

                // Apply per-type default scalar bindings (e.g. Mandelbulb Power, PolarRotation).
                let scalarDefaults = desc.defaultScalarBindings
                if !scalarDefaults.isEmpty,
                   let catDesc = FormulaCatalog.shared.descriptor(for: newValue) {
                    let paramLookup = Dictionary(uniqueKeysWithValues: catDesc.params.map { ($0.name, $0) })
                    for (slot, paramName) in scalarDefaults {
                        let key = slot.persistenceKey
                        let current = device.gestures.gestureBindings[key] ?? .core(.none)
                        guard case .core(.none) = current else { continue }
                        guard let param = paramLookup[paramName], param.isContinuous else { continue }
                        let nodeID = ParameterTargetID.formula(fractalType: newValue, formulaIndex: param.index, name: param.name)
                        let binding = GestureBindableParameter(
                            fractalType: newValue,
                            parameterNodeID: nodeID,
                            formulaIndex: param.index,
                            display: GestureDisplayMetadata(
                                title: param.displayName,
                                subtitle: catDesc.name,
                                icon: "slider.horizontal.3"
                            )
                        )
                        device.gestures.gestureBindings[key] = .parameter(binding)
                        // Mutual exclusion: clear the both-hand slot for this finger.
                        let bothKey = GestureSlot(hand: .both, finger: slot.finger).persistenceKey
                        device.gestures.gestureBindings[bothKey] = .core(.none)
                    }
                }
            }
            if let outgoingBindings {
                PerFractalGestureStore.save(
                    outgoingBindings.bindings,
                    for: outgoingBindings.fractalType
                )
            }
        }
    }

    var formulaParams: FormulaParams {
        get { withLock { authored.geometry.formulaParams } }
        set {
            withLock {
                authored.geometry.formulaParams = newValue
                if !playback.isAnimationPlaying {
                    _syncAnimationBaseFormulaParamsFromCurrent_locked()
                }
            }
        }
    }

    /// Atomically write one formula-param slot (0–15). Callers that read-
    /// modify-write the shared 16-float blob (`ParameterPipeline`'s gesture and
    /// audio dispatch threads) previously read + wrote through the property
    /// separately — two concurrent dispatches could lose an update between the
    /// property's own locks.
    func mutateFormulaParam(index: Int, value: Float) {
        withLock {
            guard index >= 0, index < 16 else { return }
            FormulaCatalog.setParam(&authored.geometry.formulaParams, index: index, value: value)
            if !playback.isAnimationPlaying {
                _syncAnimationBaseFormulaParamsFromCurrent_locked()
            }
        }
    }

    // 0 = disabled (standard per-pixel raymarch)
    // 8 = 8x8 adaptive hierarchical (legacy compute opt-in)
    // The Renderer Mode UI was removed: one fragment path everywhere, for
    // consistent behavior across platforms and fractal types. tileSize is
    // pinned to 0 so restored settings/presets/iCloud state can't resurrect
    // the legacy compute path. The property stays until the compute renderer
    // machinery itself is deleted (see the renderer demolition plan).
    var tileSize: Int {
        get { withLock { device.quality.tileSize } }
        set {
            withLock { device.quality.tileSize = 0 }
            persistQuality()
        }
    }
    
    /// Legacy distance LOD setting. Specialized geometry currently ignores the
    /// runtime iteration count, so enabling this would disagree with hit caches.
    /// Ignore old values and writes until all geometry consumers agree.
    var distanceLODStrength: Float {
        get { withLock { device.quality.distanceLODStrength } }
        set {
            withLock {
                device.quality.distanceLODStrength = 0
            }
            persistQuality()
        }
    }

    /// Bounding-edge treatment: 0 = off (hard clip), 1 = Ghost Fade (fades RGB and,
    /// under passthrough, alpha too — translucent), 2 = Inner Shadow (fades RGB
    /// only — stays opaque). Only takes effect while `boundingSphereSkipEnabled` is on.
    var boundingShapeFogMode: Int {
        get { withLock { authored.quality.values.boundingShapeFogMode } }
        set {
            withLock { authored.quality.values.boundingShapeFogMode = max(0, min(2, newValue)) }
            persistQuality()
        }
    }

    /// Bounding Shape family/preset. 0...1 = sphere/cube morph (no rotation),
    /// 2...6 select discrete platonic solids — same encoding as `safetyBubbleShape`.
    var boundingShapeType: Float {
        get { withLock { authored.quality.values.boundingShapeType } }
        set {
            withLock { authored.quality.values.boundingShapeType = max(0.0, min(SafetyBubbleShapePreset.maxStoredValue, newValue)) }
            persistQuality()
        }
    }

    /// Which room faces bound the fractal: 0 = Match Space (closed box),
    /// 1 = Ceiling Open (walls + floor), 2 = Walls Open (floor + ceiling only).
    var boundToSpaceMode: Int {
        get { withLock { authored.quality.values.boundToSpaceMode } }
        set {
            withLock { authored.quality.values.boundToSpaceMode = max(0, min(2, newValue)) }
            persistQuality()
        }
    }

    /// Flash intensity for limit feedback (0-1). Set to 1.0 to trigger flash, decays automatically.
    var limitFlash: Float {
        get { withLock { dynamics.limitFlash } }
        set { withLock { dynamics.limitFlash = newValue } }
    }
    
    /// Decay the limit flash. Call once per frame.
    func updateLimitFlash(deltaTime: Float) {
        withLock {
            if dynamics.limitFlash > 0 {
                dynamics.limitFlash = max(0, dynamics.limitFlash - deltaTime * 4.0) // Fade over ~0.25s
            }
        }
    }
    
    /// Trigger a limit flash
    func triggerLimitFlash() {
        withLock {
            dynamics.limitFlash = 1.0
        }
    }
    
    /// Whether menu UI interaction is currently active.
    /// Used to suppress gesture motion bleed-through and bias rendering for UI responsiveness.
    var isMenuInteractionActive: Bool {
        get { withLock { _isMenuInteractionActive } }
        set { withLock { _isMenuInteractionActive = newValue } }
    }
    
    var activeGestureIndex: Int {
        get { withLock { _activeGestureIndex } }
        set { withLock { _activeGestureIndex = newValue } }
    }
    
    var useRelativeGestures: Bool {
        get { withLock { device.gestures.useRelativeGestures } }
        set { withLock { device.gestures.useRelativeGestures = newValue } }
    }

    /// Multiplier on how far a parameter or translate gesture moves its value
    /// per unit of hand travel. See `GestureDefaults.travelSensitivity`.
    var gestureTravelSensitivity: Float {
        get { withLock { device.gestures.gestureTravelSensitivity } }
        set {
            withLock { device.gestures.gestureTravelSensitivity = GestureConfig.clampedTravelSensitivity(newValue) }
            persistGesture()
        }
    }

    /// Enable/disable the menu toggle gesture without disabling parameter gestures.
    var menuToggleGestureEnabled: Bool {
        get { withLock { device.gestures.menuToggleGestureEnabled } }
        set {
            withLock {
                device.gestures.menuToggleGestureEnabled = newValue
                _gestureConfigurationVersion &+= 1
            }
            persistGesture()
        }
    }

    /// Which right-hand gesture toggles the floating menu window.
    var menuToggleGestureMode: MenuToggleGestureMode {
        get { withLock { device.gestures.menuToggleGestureMode } }
        set {
            withLock {
                device.gestures.menuToggleGestureMode = newValue
                _gestureConfigurationVersion &+= 1
            }
            persistGesture()
        }
    }

    // ── Per-hand gesture binding accessors ──────────────────────────────────

    /// Get binding for a specific hand+finger slot.
    func binding(for slot: GestureSlot) -> GestureActionBinding {
        withLock { device.gestures.gestureBindings[slot.persistenceKey] ?? .core(.none) }
    }

    /// Set binding for a specific hand+finger slot.
    /// Enforces mutual exclusion between single-hand and both-hand slots,
    /// and validates that the binding is appropriate for the hand mode.
    func setBinding(_ binding: GestureActionBinding, for slot: GestureSlot) {
        // Validate binding is appropriate for the hand mode
        let validated = Self.validated(binding, forHandMode: slot.hand)
        let key = slot.persistenceKey
        var perFractalSnapshot: (
            bindings: [String: GestureActionBinding],
            fractalType: FractalModelType
        )?
        withLock {
            device.gestures.gestureBindings[key] = validated
            // ── Mutual exclusion: single-hand vs two-hand ──────────────
            if case .core(.none) = validated { /* clearing — no conflict to resolve */ } else {
                if slot.hand == .left || slot.hand == .right {
                    // Check if the other hand also has a binding for this finger;
                    // if so, clear the both-hand slot.
                    let otherHand: GestureHandMode = (slot.hand == .left) ? .right : .left
                    let hasOtherBinding = GestureDirection.allCases.contains { dir in
                        let otherKey = GestureSlot(hand: otherHand, finger: slot.finger, direction: dir).persistenceKey
                        if let b = device.gestures.gestureBindings[otherKey], b != .core(.none) { return true }
                        return false
                    }
                    if hasOtherBinding {
                        let bothKey = GestureSlot(hand: .both, finger: slot.finger).persistenceKey
                        device.gestures.gestureBindings[bothKey] = .core(.none)
                    }
                } else if slot.hand == .both {
                    // Clear all single-hand directional sub-slots for this finger
                    for dir in GestureDirection.allCases {
                        let leftKey = GestureSlot(hand: .left, finger: slot.finger, direction: dir).persistenceKey
                        let rightKey = GestureSlot(hand: .right, finger: slot.finger, direction: dir).persistenceKey
                        device.gestures.gestureBindings[leftKey] = .core(.none)
                        device.gestures.gestureBindings[rightKey] = .core(.none)
                    }
                }
            }
            if _persistenceSuppressionDepth == 0 {
                perFractalSnapshot = (device.gestures.gestureBindings, authored.geometry.fractalType)
            }
        }
        persistGesture()
        // Also save bindings under the current fractal type for per-fractal restore.
        if let perFractalSnapshot {
            PerFractalGestureStore.save(
                perFractalSnapshot.bindings,
                for: perFractalSnapshot.fractalType
            )
        }
    }

    /// Validates that a binding is appropriate for the given hand mode.
    /// Returns `.core(.none)` for invalid combinations (e.g. `.translate` on both-hand).
    static func validated(_ binding: GestureActionBinding, forHandMode hand: GestureHandMode) -> GestureActionBinding {
        switch hand {
        case .both:
            // Both-hand only supports core (except .translate) and scalar .parameter
            if case .core(.translate) = binding { return .core(.none) }
            if case .parameterTriplet = binding { return .core(.none) }
            return binding
        case .left, .right:
            // Single-hand supports .translate, .parameter, .parameterTriplet, .core(.none)
            // Does NOT support .core(.grab), .core(.minDistance), etc.
            if case .core(let action) = binding {
                if action == .none || action == .translate { return binding }
                return .core(.none) // two-hand-only core actions
            }
            return binding
        }
    }

    /// Returns the binding for a given hand mode and digit (1=index, 2=middle, 3=ring).
    func binding(forHand hand: GestureHandMode, digit: Int) -> GestureActionBinding {
        guard let finger = FingerDigit(rawValue: digit) else { return .core(.none) }
        return binding(for: GestureSlot(hand: hand, finger: finger))
    }

    // MARK: - Per-Finger Tap Gesture Layer

    var perFingerTapGestureEnabled: Bool {
        get { withLock { device.gestures.perFingerTapGestureEnabled } }
        set {
            withLock {
                device.gestures.perFingerTapGestureEnabled = newValue
                _gestureConfigurationVersion &+= 1
            }
            persistGesture()
        }
    }

    var perFingerTapLeftActions: [PerFingerTapAction] {
        get { withLock { device.gestures.perFingerTapLeftActions } }
        set {
            withLock {
                device.gestures.perFingerTapLeftActions = newValue.map { $0 == .toggleMenu ? .none : $0 }
                _gestureConfigurationVersion &+= 1
            }
            persistGesture()
        }
    }

    var perFingerTapRightActions: [PerFingerTapAction] {
        get { withLock { device.gestures.perFingerTapRightActions } }
        set {
            withLock {
                device.gestures.perFingerTapRightActions = newValue.map { $0 == .toggleMenu ? .none : $0 }
                _gestureConfigurationVersion &+= 1
            }
            persistGesture()
        }
    }

    var perFingerTapActivateThreshold: Float {
        get { withLock { device.gestures.perFingerTapActivateThreshold } }
        set {
            let clamped = max(0.2, min(0.95, newValue))
            withLock {
                device.gestures.perFingerTapActivateThreshold = clamped
                _gestureConfigurationVersion &+= 1
            }
            persistGesture()
        }
    }

    var perFingerTapReleaseThreshold: Float {
        get { withLock { device.gestures.perFingerTapReleaseThreshold } }
        set {
            let clamped = max(0.1, min(0.9, newValue))
            withLock {
                device.gestures.perFingerTapReleaseThreshold = clamped
                _gestureConfigurationVersion &+= 1
            }
            persistGesture()
        }
    }

    var perFingerTapHoldDuration: Float {
        get { withLock { device.gestures.perFingerTapHoldDuration } }
        set {
            let clamped = max(0.05, min(0.6, newValue))
            withLock {
                device.gestures.perFingerTapHoldDuration = clamped
                _gestureConfigurationVersion &+= 1
            }
            persistGesture()
        }
    }

    var perFingerTapCooldown: Float {
        get { withLock { device.gestures.perFingerTapCooldown } }
        set {
            let clamped = max(0.1, min(2.5, newValue))
            withLock {
                device.gestures.perFingerTapCooldown = clamped
                _gestureConfigurationVersion &+= 1
            }
            persistGesture()
        }
    }

    /// Copies gesture configuration only after an authored change. The hand
    /// processor calls this every frame, but the steady-state path returns nil
    /// after reading one integer under the settings lock.
    func gestureConfigurationSnapshot(ifNewerThan version: UInt64) -> GestureConfigurationSnapshot? {
        withLock {
            guard _gestureConfigurationVersion != version else { return nil }
            return GestureConfigurationSnapshot(
                version: _gestureConfigurationVersion,
                menuToggleEnabled: device.gestures.menuToggleGestureEnabled,
                menuToggleMode: device.gestures.menuToggleGestureMode,
                perFingerTapEnabled: GestureDefaults.perFingerTapLayerAvailable
                    && device.gestures.perFingerTapGestureEnabled,
                leftTapActions: device.gestures.perFingerTapLeftActions.map { $0 == .toggleMenu ? .none : $0 },
                rightTapActions: device.gestures.perFingerTapRightActions.map { $0 == .toggleMenu ? .none : $0 },
                tapActivateThreshold: device.gestures.perFingerTapActivateThreshold,
                tapReleaseThreshold: device.gestures.perFingerTapReleaseThreshold,
                tapHoldDuration: device.gestures.perFingerTapHoldDuration,
                tapCooldown: device.gestures.perFingerTapCooldown
            )
        }
    }

    /// Device-local: hand-dominance is intentionally stored as a bare UserDefaults
    /// key and deliberately omitted from the domain save/restore + iCloud sync, since
    /// it pairs with the device-local gesture bindings and shouldn't follow a preset
    /// or sync across devices.
    var leftHandedMode: Bool {
        get { withLock { device.leftHandedMode } }
        set {
            withLock { device.leftHandedMode = newValue }
            UserDefaults.standard.set(newValue, forKey: "leftHandedMode")
        }
    }

    /// macOS-only: when enabled, tilting the laptop orbits the fractal via the
    /// built-in Sudden Motion Sensor (Intel MacBooks only; a no-op where the
    /// sensor is unavailable).
    ///
    /// Device-local: stored as a bare UserDefaults key and deliberately omitted from
    /// the domain save/restore + iCloud sync, since the tilt sensor only exists on
    /// Intel MacBooks and the setting is meaningless to sync to other devices.
    /// Scroll and pinch travel through the leading repeat's loop instead of
    /// moving the camera, which stops at its zoom limits.
    var scrollRepeatZoomEnabled: Bool {
        get { withLock { device.scrollRepeatZoomEnabled } }
        set {
            withLock { device.scrollRepeatZoomEnabled = newValue }
            UserDefaults.standard.set(newValue, forKey: "View.scrollRepeatZoom")
        }
    }

    /// Advances the leading repeat by `logStep` (natural log of the zoom
    /// factor, positive inward). Returns false when the scene has no leading
    /// repeat to travel through, so the caller zooms the camera instead.
    func scrollRepeatZoom(logStep: Float) -> Bool {
        withLock {
            guard device.scrollRepeatZoomEnabled, !playback.isAnimationPlaying, logStep.isFinite,
                  let slot = renderedRepeatZoomSlot else { return false }
            let stack = packedSpaceWarpStackLocked()
            guard _spaceWarpPacker.packedSlotMap[slot]?.index == 0, stack.ops.0.p1 > 0 else { return false }
            let phase = dynamics.repeatZoomPhase + Double(logStep) / Double(stack.ops.0.p1)
            dynamics.repeatZoomPhase = phase - floor(phase)
            return true
        }
    }

    /// Scroll and pinch zoom toward the surface in the middle of the view,
    /// instead of toward the shape's own centre.
    var zoomToSurfaceEnabled: Bool {
        get { withLock { device.zoomToSurfaceEnabled } }
        set {
            withLock { device.zoomToSurfaceEnabled = newValue }
            if !Self.isUnderTest { UserDefaults.standard.set(newValue, forKey: "View.zoomToSurface") }
        }
    }

    /// Zooms by `logStep` (natural log of the zoom factor, positive inward)
    /// about the point `distance` straight ahead of the eye: that point stays
    /// where it is on screen and in depth, and everything grows around it.
    /// `approach` then brings the whole shape that much nearer the eye: the caller uses it to hold the surface at the
    /// distance it had, since a closer look finds it thinner and further back.
    /// Returns false when it does not apply, so the caller zooms as usual.
    func zoomTowardSurface(distance: Float, logStep: Float, approach: Float = 0, zoomLimits: ClosedRange<Float>) -> Bool {
        withLock {
            guard device.zoomToSurfaceEnabled, !playback.isAnimationPlaying,
                  logStep.isFinite, distance.isFinite, distance > 0, approach.isFinite else { return false }
            let scale = dynamics.targetDetailScale
            let factor = min(max(scale * exp(logStep), zoomLimits.lowerBound), zoomLimits.upperBound) / max(scale, 1e-6)
            // The renderer adds the rail translation after the authored
            // position, so the eye the point is measured from excludes it.
            let pivot = _orbitCameraPosition - linearRailPositionLocked(from: .zero) - SIMD3<Float>(0, 0, distance)
            let nearer = SIMD3<Float>(0, 0, approach)
            let goal = pivot + factor * (dynamics.targetPosition - pivot) + nearer
            guard simd_reduce_max(simd_abs(goal)) <= Self.positionLimit(detailScale: scale * factor) else { return true }
            // The live pose and its goal move together, so nothing eases apart.
            authored.geometry.position = pivot + factor * (authored.geometry.position - pivot) + nearer
            dynamics.targetPosition = goal
            dynamics.velocityPosition *= factor
            authored.geometry.detailScale *= factor
            dynamics.targetDetailScale = scale * factor
            return true
        }
    }

    /// How much of a turn to keep when the surface in the middle of the view is `distance` ahead, with Zoom to Surface.
    ///
    /// The shape turns about its own centre. A point `far` from that centre sweeps an arc of `angle · far`, which
    /// the eye, `distance` from it, sees as `angle · far / distance` across the view. After a deep zoom toward a
    /// surface the centre is very far and the surface near, so the least turn throws the view across the shape.
    /// The turn is cut by `distance / far`, times `surfaceTurnSweep`: the surface then crosses the view at the
    /// same pace at any zoom. Never more than the turn asked for, so an ordinary view turns as before.
    func surfaceTurnScale(distance: Float?) -> Float {
        withLock {
            guard device.zoomToSurfaceEnabled, !playback.isAnimationPlaying,
                  let distance, distance.isFinite, distance > 0 else { return 1 }
            let spot = _orbitCameraPosition - linearRailPositionLocked(from: .zero) - SIMD3<Float>(0, 0, distance)
            let far = simd_length(spot - dynamics.targetPosition)
            return far.isFinite ? min(1, Self.surfaceTurnSweep * distance / max(far, 1e-9)) : 1
        }
    }
    /// How many times the angle turned the surface may cross in the view. An unzoomed scene has its nearest surface
    /// about a fifth as far from the eye as from the centre, and turns as it always has.
    static let surfaceTurnSweep: Float = 5

    var viewportTiltControlEnabled: Bool {
        get { withLock { device.viewportTiltControlEnabled } }
        set {
            withLock { device.viewportTiltControlEnabled = newValue }
            // Retain the persisted key so existing users do not lose the setting.
            UserDefaults.standard.set(newValue, forKey: "macTiltControlEnabled")
        }
    }

    /// Enable safety bubble around the camera to prevent clipping into fractal geometry
    var safetyBubbleEnabled: Bool {
        get { withLock { authored.safetyBubble.enabled } }
        set {
            withLock { authored.safetyBubble.enabled = newValue }
            persistSafetyBubble()
        }
    }

    /// Radius of the safety bubble in meters (0 - 2.5); 0 carves nothing
    var safetyBubbleRadius: Float {
        get { withLock { authored.safetyBubble.radius } }
        set {
            withLock { authored.safetyBubble.radius = ControlCatalog.safetyBubbleRadius.clamp(newValue) }
            persistSafetyBubble()
        }
    }

    /// Mixed immersion: cap the bubble at `safetyBubbleMixedRadius` while Mixed
    /// is active (live override; the saved radius is untouched).
    var safetyBubbleMixedAutoShrink: Bool {
        get { withLock { authored.safetyBubble.mixedAutoShrinkEnabled } }
        set {
            withLock { authored.safetyBubble.mixedAutoShrinkEnabled = newValue }
            persistSafetyBubble()
        }
    }

    /// Bubble radius cap while Mixed immersion is active (0.05 - 1.0 meters).
    var safetyBubbleMixedRadius: Float {
        get { withLock { authored.safetyBubble.mixedRadius } }
        set {
            withLock {
                authored.safetyBubble.mixedRadius = newValue.clamped(
                    to: ControlCatalog.safetyBubbleMixedRadius
                )
            }
            persistSafetyBubble()
        }
    }
    
    /// Shape of the safety bubble.
    /// 0...1 preserve the legacy sphere/cube morph, 2...6 select discrete solids.
    /// The bubble stays axis-aligned and only translates with the viewer position.
    var safetyBubbleShape: Float {
        get { withLock { authored.safetyBubble.shape } }
        set {
            withLock { authored.safetyBubble.shape = max(0.0, min(SafetyBubbleShapePreset.maxStoredValue, newValue)) }
            persistSafetyBubble()
        }
    }

    /// Compatibility alias for the legacy safety-bubble blend slider.
    /// Maps onto the shader's temporal bubble-strength control.
    var safetyBubbleBlend: Float {
        get { withLock { authored.safetyBubble.strength } }
        set {
            withLock {
                authored.safetyBubble.strength = newValue.clamped(to: ControlCatalog.safetyBubbleBlend)
            }
            persistSafetyBubble()
        }
    }

    var safetyBubbleFadeEnabled: Bool { withLock { authored.safetyBubble.fadeEnabled } }

    var safetyBubbleFadeWidth: Float { withLock { authored.safetyBubble.fadeWidth } }

    var safetyBubbleStrength: Float { withLock { authored.safetyBubble.strength } }

    /// Enable the Hand Attraction interaction sphere on each tracked hand (visionOS only).
    var handAttractionEnabled: Bool {
        get { withLock { authored.handAttraction.enabled } }
        set {
            withLock { authored.handAttraction.enabled = newValue }
            persistHandAttraction()
        }
    }

    /// Per-hand influence radius, in meters (0.05 - 1.0).
    var handAttractionRadius: Float {
        get { withLock { authored.handAttraction.radius } }
        set {
            withLock {
                authored.handAttraction.radius = ControlCatalog.handAttractionRadius.clamp(newValue)
            }
            persistHandAttraction()
        }
    }

    /// Signed strength: negative = Repel (push away), positive = Attract (pull toward), 0 = off. Range -1...1.
    var handAttractionStrength: Float {
        get { withLock { authored.handAttraction.strength } }
        set {
            withLock {
                authored.handAttraction.strength = ControlCatalog.handAttractionStrength.clamp(newValue)
            }
            persistHandAttraction()
        }
    }

    /// Attract-only: carve a small repel pocket right at the hand (dual-sphere pocket mode).
    var handAttractionPocketEnabled: Bool {
        get { withLock { authored.handAttraction.pocketEnabled } }
        set {
            withLock { authored.handAttraction.pocketEnabled = newValue }
            persistHandAttraction()
        }
    }

    /// Ball size as a fraction of the influence radius (0.1 - 1.0).
    var handAttractionBallScale: Float {
        get { withLock { authored.handAttraction.ballScale } }
        set {
            withLock {
                authored.handAttraction.ballScale = ControlCatalog.handAttractionBallScale.clamp(newValue)
            }
            persistHandAttraction()
        }
    }

    /// Blend softness (×ball radius, 0.05 - 2.0): transition width into the surface.
    var handAttractionSoftness: Float {
        get { withLock { authored.handAttraction.softness } }
        set {
            withLock {
                authored.handAttraction.softness = ControlCatalog.handAttractionSoftness.clamp(newValue)
            }
            persistHandAttraction()
        }
    }

    /// Pocket hollow size (×ball radius, 0.1 - 1.5).
    var handAttractionPocketSize: Float {
        get { withLock { authored.handAttraction.pocketSize } }
        set {
            withLock {
                authored.handAttraction.pocketSize = ControlCatalog.handAttractionPocketSize.clamp(newValue)
            }
            persistHandAttraction()
        }
    }

    /// Pocket blend softness (×pocket radius, 0.1 - 1.5).
    var handAttractionPocketSoftness: Float {
        get { withLock { authored.handAttraction.pocketSoftness } }
        set {
            withLock {
                authored.handAttraction.pocketSoftness =
                    ControlCatalog.handAttractionPocketSoftness.clamp(newValue)
            }
            persistHandAttraction()
        }
    }

    /// Reach offset in meters (0 - 1): projects the ball outward from the body
    /// center through the hand so it floats in front of the palm.
    var handAttractionProjectionDistance: Float {
        get { withLock { authored.handAttraction.projectionDistance } }
        set {
            withLock {
                authored.handAttraction.projectionDistance =
                    ControlCatalog.handAttractionProjectionDistance.clamp(newValue)
            }
            persistHandAttraction()
        }
    }

    /// Forearm capsule: extend the interaction along the wrist→elbow segment.
    var handAttractionForearmEnabled: Bool {
        get { withLock { authored.handAttraction.forearmEnabled } }
        set {
            withLock { authored.handAttraction.forearmEnabled = newValue }
            persistHandAttraction()
        }
    }

    /// Forearm capsule radius in meters (0.02 - 0.3).
    var handAttractionForearmRadius: Float {
        get { withLock { authored.handAttraction.forearmRadius } }
        set {
            withLock {
                authored.handAttraction.forearmRadius =
                    ControlCatalog.handAttractionForearmRadius.clamp(newValue)
            }
            persistHandAttraction()
        }
    }

    /// Extra hand-anchor prediction trim, milliseconds (-30 to 100). Added on top
    /// of CompositorServices' `trackableAnchorTime`; 0 trusts ARKit's own
    /// prediction. Positive leads the hand, negative trails it.
    var handPredictionOffsetMs: Float {
        get { withLock { authored.handAttraction.predictionOffsetMs } }
        set {
            withLock {
                authored.handAttraction.predictionOffsetMs = ControlCatalog.handPredictionOffset.clamp(newValue)
            }
            persistHandAttraction()
        }
    }

    // === COLOR SCHEME SETTINGS ===
    // Controls the color palette and transitions for fractal coloring
    
    /// Current color scheme (or target when transitioning)
    var colorScheme: ColorScheme {
        get { withLock { _colorScheme } }
        set { 
            withLock { 
                if authored.color.colorScheme != newValue {
                    authored.color.colorScheme = newValue
                    dynamics.colorSchemeTransitionProgress = 0.0
                }
                syncGradientPresetForColorSchemeLocked(newValue)
            } 
        }
    }
    
    /// Transition progress (0 = start, 1 = complete)
    var colorSchemeTransitionProgress: Float {
        get { withLock { dynamics.colorSchemeTransitionProgress } }
        set { withLock { dynamics.colorSchemeTransitionProgress = max(0.0, min(1.0, newValue)) } }
    }
    
    /// Duration of color scheme transitions in seconds
    var colorSchemeTransitionDuration: Float {
        get { withLock { authored.color.colorSchemeTransitionDuration } }
        set { withLock { authored.color.colorSchemeTransitionDuration = ControlCatalog.colorSchemeTransitionDuration.clamp(newValue) } }
    }
    
    /// Enable auto-cycling through color schemes
    var colorSchemeAutoTransition: Bool {
        get { withLock { authored.color.colorSchemeAutoTransition } }
        set {
            withLock {
                if !newValue { dynamics.paletteBeforeCycling = nil }
                authored.color.colorSchemeAutoTransition = newValue
            }
        }
    }
    
    /// Seconds between auto-transitions
    var colorSchemeAutoInterval: Float {
        get { withLock { authored.color.colorSchemeAutoInterval } }
        set { withLock { authored.color.colorSchemeAutoInterval = ControlCatalog.colorSchemeAutoInterval.clamp(newValue) } }
    }
    
    /// Saturation override (independent of scheme default)
    var colorSchemeSaturation: Float {
        get { withLock { authored.color.colorSchemeSaturation } }
        set {
            withLock { authored.color.colorSchemeSaturation = ControlCatalog.saturation.clamp(newValue) }
            persistColor()
        }
    }

    // ═══════════════════════════════════════════════════════════════════════════
    // GRADIENT COLORING SYSTEM
    // ═══════════════════════════════════════════════════════════════════════════
    
    /// Current gradient color map
    var gradientColorMap: GradientColorMap {
        get { withLock { authored.color.gradientState.gradient } }
        set {
            withLock {
                var sorted = newValue
                sorted.sortStops()
                dynamics.paletteBeforeCycling = nil
                authored.color.gradientState.gradient = sorted
                authored.color.gradientState.markAsCustom()
            }
            persistColor()
        }
    }
    
    /// The colors of an animation between two gradients, which belong to no preset. Mapping, repeats and grading stay.
    func setAnimatedGradientStops(_ stops: [GradientStop]) {
        withLock {
            dynamics.paletteBeforeCycling = nil
            authored.color.gradientState.gradient.stops = stops
            authored.color.gradientState.gradientPreset = nil
        }
    }

    /// Current gradient preset (nil if custom)
    var gradientPreset: GradientPreset? {
        get { withLock { authored.color.gradientState.gradientPreset } }
    }
    
    /// Color mapping mode for gradient sampling
    var colorMappingMode: ColorMappingMode {
        get { withLock { authored.color.gradientState.gradient.mappingMode } }
        set {
            withLock { authored.color.gradientState.gradient.mappingMode = newValue }
            persistColor()
        }
    }
    
    /// Gradient repeat count
    var gradientRepeat: Float {
        get { withLock { authored.color.gradientState.gradient.repeatCount } }
        set {
            withLock {
                authored.color.gradientState.gradient.repeatCount =
                    ControlCatalog.gradientRepeat.clamp(newValue)
            }
            persistColor()
        }
    }
    
    /// Gradient offset
    var gradientOffset: Float {
        get { withLock { authored.color.gradientState.gradient.offset } }
        set {
            withLock { authored.color.gradientState.gradient.offset = newValue }
            persistColor()
        }
    }
    
    /// Gradient smoothing
    var gradientSmoothing: Float {
        get { withLock { authored.color.gradientState.gradient.smoothing } }
        set {
            withLock {
                authored.color.gradientState.gradient.smoothing =
                    ControlCatalog.gradientSmoothing.clamp(newValue)
            }
            persistColor()
        }
    }
    
    /// Apply a gradient preset (replaces current gradient and enables gradient mode)
    func applyGradientPreset(_ preset: GradientPreset) {
        withLock {
            dynamics.paletteBeforeCycling = nil
            authored.color.gradientState.applyPreset(preset)
            
            // Also update post-processing to match preset suggestion
            let pp = preset.postProcessing
            authored.color.colorSchemeSaturation = pp.saturation
            authored.color.colorSchemeContrast = pp.contrast
            authored.color.colorSchemeGamma = pp.gamma
            
            // Update neon params if applicable
            if preset.isNeonMode {
                // Neon presets keep neon active through the gradient system
            }
        }
        persistColor()
    }
    
    /// Full gradient state (for serialization)
    var gradientState: GradientState {
        get { withLock { authored.color.gradientState } }
        set {
            withLock {
                var sorted = newValue
                sorted.gradient.sortStops()
                dynamics.paletteBeforeCycling = nil
                authored.color.gradientState = sorted
            }
            persistColor()
        }
    }
    
    // ═══════════════════════════════════════════════════════════════════════════
    // MODULAR LIGHTING EFFECTS - Card-based system with presets
    // ═══════════════════════════════════════════════════════════════════════════
    
    /// Current lighting preset package
    var lightingPreset: LightingPreset {
        get { withLock { authored.lighting.lightingPreset } }
        set {
            withLock {
                authored.lighting.lightingPreset = newValue
                // If not custom, apply the preset's effect bundle
                if newValue != .custom {
                    let effects = newValue.effects()
                    authored.lighting.hueRotationEffect = effects.hue
                    authored.lighting.pulseEffect = effects.pulse
                    authored.lighting.glowEffect = effects.glow
                    authored.lighting.bloomEffect = effects.bloom
                    authored.lighting.edgeDetectionEffect = effects.edge
                    authored.lighting.convolutionEffect = .off
                    authored.lighting.fogEffect = effects.fog
                    authored.lighting.gradientCycleEffect = effects.gradientCycle
                    authored.lighting.linearRailEffect = effects.linearRail
                }
            }
            persistLighting()
        }
    }

    /// Master speed for time-based light/color variation — hue rotation, pulse,
    /// and gradient cycle. 1.0 = full speed, 0.0 = lights hold steady. Lets the
    /// user calm overly-flashy animation without disabling individual effects or
    /// touching geometry/camera motion (Linear Rail, Polar Rotation, etc.).
    var lightVariationRate: Float {
        get { withLock { authored.lighting.lightVariationRate } }
        set {
            withLock {
                authored.lighting.lightVariationRate = ControlCatalog.lightVariationRate.clamp(newValue)
            }
            persistLighting()
        }
    }

    /// Hue rotation effect (color cycling through YIQ space)
    var hueRotationEffect: HueRotationEffect {
        get { withLock { authored.lighting.hueRotationEffect } }
        set {
            withLock {
                authored.lighting.hueRotationEffect = newValue
                authored.lighting.lightingPreset = .custom  // Switch to custom when manually adjusted
            }
            persistLighting()
        }
    }

    /// Screen-space convolution-style edge detector.
    var edgeDetectionEffect: EdgeDetectionEffect {
        get { withLock { authored.lighting.edgeDetectionEffect } }
        set {
            var normalized = newValue
            normalized.normalize()
            withLock {
                authored.lighting.edgeDetectionEffect = normalized
                authored.lighting.lightingPreset = .custom
            }
            persistLighting()
        }
    }

    /// The Post Processing stack, in the order its layers run.
    var filterLayers: [PostFilterLayer] {
        get { withLock { authored.lighting.filterLayers } }
        set {
            var normalized = Array(newValue.prefix(PostFilterLayer.maximumCount))
            for index in normalized.indices { normalized[index].normalize() }
            withLock {
                authored.lighting.filterLayers = normalized
                authored.lighting.lightingPreset = .custom
            }
            persistLighting()
        }
    }

    /// Output-resolution, scene-owned convolution filter. Invalid or incomplete
    /// kernel text stays editable but is never sent to the GPU.
    var convolutionEffect: ConvolutionEffect {
        get { withLock { authored.lighting.convolutionEffect } }
        set {
            var normalized = newValue
            normalized.normalize()
            withLock {
                authored.lighting.convolutionEffect = normalized
                authored.lighting.lightingPreset = .custom
            }
            persistLighting()
        }
    }

    // === GEOMETRY STABILITY STATE (read-only) ===
    
    /// Whether a geometry-affecting gesture is currently active (read-only).
    /// Set internally by the geometry state machine in `interpolateToTargets`.
    var isGeometryGestureActive: Bool {
        get { withLock { dynamics.isGeometryGestureActive } }
        set { withLock { dynamics.isGeometryGestureActive = newValue } }
    }
    
    /// Update color scheme transitions and animation time. Call once per frame.
    /// `mixedImmersionActive` drives the eased mixed-mode fog attenuation; the
    /// render loop passes `immersionStyleForRenderer == .mixed`. Defaults to
    /// false so non-app callers (e.g. the QuickLook headless renderer, which
    /// has no AppModel) leave fog at full authored strength.
    /// An effect amount with its time modulator applied. Call with the lock held.
    private func modulatedLocked(_ target: EffectModulator.Target, _ base: Float) -> Float {
        guard !Self.isBenchmarkProcess,
              let modulator = authored.lighting.modulators.active(for: target) else { return base }
        return modulator.apply(to: base, phase: dynamics.modulatorPhases[target] ?? 0)
    }

    func updateColorSchemeTransition(deltaTime: Float, mixedImmersionActive: Bool = false) {
        withLock {
            // Update animation time. dynamics.colorAnimTime is the raw clock (position effects);
            // dynamics.lightAnimTime is scaled by the master variation rate so the user can slow
            // down flashy hue/pulse/gradient cycling without freezing camera motion.
            dynamics.colorAnimTime += deltaTime * dynamics.animationActivityFactor
            let lightStep = deltaTime * dynamics.animationActivityFactor * authored.lighting.lightVariationRate
            dynamics.lightAnimTime += lightStep

            // Ease mixed-immersion fog attenuation toward its target every frame.
            // Uses raw deltaTime (not lightStep) so it animates even when colour
            // animation is paused — this is a mode transition, not a flashy cycle.
            updateMixedFogMultiplierLocked(deltaTime: deltaTime, mixedActive: mixedImmersionActive)

            // Integrate cycle phases from the *current* speeds (and audio coupling) rather
            // than multiplying an accumulated clock by a live speed. This is the fix for
            // colours snapping when you drag a cycle speed, and for hue jumping on treble
            // transients: a rate change now only affects how fast the phase advances next.
            let twoPi = Float.pi * 2.0
            if authored.lighting.hueRotationEffect.enabled {
                // Treble excites the spin rate (same coupling as before — now integrated,
                // so a treble spike speeds the drift instead of teleporting the hue).
                let audioHueBoost = 1.0 + dynamics.trebleLevel * 0.35
                dynamics.huePhase += lightStep * authored.lighting.hueRotationEffect.speed * twoPi * audioHueBoost
                dynamics.huePhase = dynamics.huePhase.truncatingRemainder(dividingBy: twoPi)
            }
            if authored.lighting.pulseEffect.enabled {
                dynamics.pulsePhase += lightStep * authored.lighting.pulseEffect.speed * twoPi
                dynamics.pulsePhase = dynamics.pulsePhase.truncatingRemainder(dividingBy: twoPi)
            }
            if authored.lighting.fogEffect.hueRotateEnabled {
                // Fog tint cycles its hue on its own timer. Uses the same
                // master-variation-scaled `lightStep` as the global hue rotation
                // so the Color Shift Speed slider calms it too; no audio coupling
                // keeps it a steady atmospheric drift.
                dynamics.fogHuePhase += lightStep * authored.lighting.fogEffect.hueRotateSpeed * twoPi
                dynamics.fogHuePhase = dynamics.fogHuePhase.truncatingRemainder(dividingBy: twoPi)
            }
            for modulator in authored.lighting.modulators where modulator.isActive {
                let step = modulator.followsCycleSpeed
                    ? lightStep : deltaTime * dynamics.animationActivityFactor
                let phase = (dynamics.modulatorPhases[modulator.target] ?? 0) + step * modulator.speed
                dynamics.modulatorPhases[modulator.target] = phase - floor(phase)
            }
            if authored.lighting.gradientCycleEffect.enabled {
                dynamics.gradientPhase += lightStep * authored.lighting.gradientCycleEffect.speed
                dynamics.gradientPhase = dynamics.gradientPhase.truncatingRemainder(dividingBy: 1.0)
            }

            // Accumulate polar rotation angle when enabled and fractal supports it
            if authored.lighting.polarRotationEffect.enabled && authored.geometry.fractalType.supports(.polarRotation) {
                // Apply rotation based on configured speed and direction
                let effectSpeed = authored.lighting.polarRotationEffect.speed * authored.lighting.polarRotationEffect.direction.sign
                dynamics.polarRotationAccum += deltaTime * effectSpeed
            }

            // Accumulate Julia C drift angle when enabled and fractal supports it
            if authored.lighting.juliaDriftEffect.enabled && authored.geometry.fractalType.supports(.juliaDrift) {
                dynamics.juliaDriftAccum += deltaTime * authored.lighting.juliaDriftEffect.speed
            }
            
            // Handle ongoing transition
            if dynamics.colorSchemeTransitionProgress < 1.0 {
                let step = deltaTime / authored.color.colorSchemeTransitionDuration
                dynamics.colorSchemeTransitionProgress = min(1.0, dynamics.colorSchemeTransitionProgress + step)
                
                // When transition completes, update current scheme
                if dynamics.colorSchemeTransitionProgress >= 1.0 {
                    _colorScheme = authored.color.colorScheme
                }
            }
            
            // Handle auto-cycling
            // OPTIMIZATION: Use rawValue arithmetic instead of allCases iteration
            if authored.color.colorSchemeAutoTransition && dynamics.colorSchemeTransitionProgress >= 1.0 {
                dynamics.colorSchemeAutoTimer += deltaTime
                if dynamics.colorSchemeAutoTimer >= authored.color.colorSchemeAutoInterval {
                    dynamics.colorSchemeAutoTimer = 0.0
                    // Advance to next scheme using cached array + tracked index (avoids firstIndex search)
                    let allSchemes = Self.colorSchemeCycle
                    if !allSchemes.isEmpty {
                        dynamics.colorSchemeCycleIndex = (dynamics.colorSchemeCycleIndex + 1) % allSchemes.count
                        let nextScheme = allSchemes[dynamics.colorSchemeCycleIndex]
                        if dynamics.paletteBeforeCycling == nil {
                            dynamics.paletteBeforeCycling = (authored.color.colorScheme, authored.color.gradientState)
                        }
                        _colorScheme = authored.color.colorScheme
                        authored.color.colorScheme = nextScheme
                        dynamics.colorSchemeTransitionProgress = 0.0
                        syncGradientPresetForColorSchemeLocked(nextScheme, automatic: true)
                    }
                }
            }
        }
    }

    // === MIXED-IMMERSION FOG ATTENUATION ===
    // Fog reads heavy against video passthrough, so in .mixed immersion the
    // packed fog intensity is scaled down by a band-based factor keyed off the
    // *authored* intensity — heavier fog is cut more. The percentage is "taken
    // off" the intensity before it's packed for the shader. Immersive/full and
    // Mac (no mixed mode) leave fog untouched.
    private static let mixedFogHeavyThreshold: Float = 0.6    // ≥ this → "heavy"
    private static let mixedFogMediumThreshold: Float = 0.35  // ≥ this → "medium"
    private static let mixedFogHeavyMultiplier: Float = 0.34  // heavy: take off 66%
    private static let mixedFogMediumMultiplier: Float = 0.60 // medium: take off 40%
    private static let mixedFogLowMultiplier: Float = 0.75    // low: take off 25%
    private static let mixedFogEaseRate: Float = 3.5          // per-sec ease; higher = snappier

    /// Ease `dynamics.mixedFogMultiplier` toward its immersion-driven target. Assumes the
    /// settings lock is held (called from `updateColorSchemeTransition`). Target is
    /// 1.0 outside mixed immersion; in .mixed it's the band cut for the authored
    /// fog intensity. Snaps on the first frame so a cold start already in mixed
    /// mode doesn't flash full fog before easing down.
    private func updateMixedFogMultiplierLocked(deltaTime: Float, mixedActive: Bool) {
        let target: Float
        if mixedActive && authored.lighting.fogEffect.enabled {
            let i = authored.lighting.fogEffect.intensity
            if i >= Self.mixedFogHeavyThreshold {
                target = Self.mixedFogHeavyMultiplier
            } else if i >= Self.mixedFogMediumThreshold {
                target = Self.mixedFogMediumMultiplier
            } else {
                target = Self.mixedFogLowMultiplier  // low: take off 25%
            }
        } else {
            target = 1.0
        }

        if !dynamics.mixedFogMultiplierPrimed {
            dynamics.mixedFogMultiplier = target
            dynamics.mixedFogMultiplierPrimed = true
            return
        }
        let alpha = min(1.0, Self.mixedFogEaseRate * max(0.0, deltaTime))
        dynamics.mixedFogMultiplier += (target - dynamics.mixedFogMultiplier) * alpha
    }

    @inline(__always)
    private func syncGradientPresetForColorSchemeLocked(_ scheme: ColorScheme, automatic: Bool = false) {
        if !automatic { dynamics.paletteBeforeCycling = nil }
        let preset = scheme
        if authored.color.gradientState.gradientPreset != preset {
            authored.color.gradientState.applyPreset(preset)
        }
    }
    
    /// The fog tint to render this frame. When the fog hue-cycle is enabled, the
    /// configured tint is rotated through the hue wheel by the accumulated
    /// `dynamics.fogHuePhase`; otherwise the raw configured color is returned. Caller must
    /// hold the settings lock (reads `authored.lighting.fogEffect` / `dynamics.fogHuePhase` backing values).
    /// Mirrors `BenchmarkMode.isActive` for targets that don't compile Analytics.
    private static let isBenchmarkProcess: Bool =
        ProcessInfo.processInfo.environment["THRESHOLD_BENCHMARK"] == "1"

    private func effectiveFogColorLocked() -> SIMD3<Float> {
        // Benchmark runs must be capture-deterministic: `dynamics.fogHuePhase` integrates
        // ∫speed·dt from launch, so its value at the PNG-capture frame varies with
        // wall-clock startup timing — the one animation phase benchStableColorScheme
        // cannot pin (the renderer only ever sees the already-shifted color).
        // Env read directly (not BenchmarkMode) — that type isn't compiled into
        // every target this file is.
        guard authored.lighting.fogEffect.hueRotateEnabled, !Self.isBenchmarkProcess else { return authored.lighting.fogEffect.color }
        let turns = dynamics.fogHuePhase / (Float.pi * 2.0)   // radians → [0,1) hue turns
        return Self.shiftHue(authored.lighting.fogEffect.color, byTurns: turns)
    }

    /// Rotates an RGB color's hue by `byTurns` (1.0 = full wheel), preserving
    /// saturation and value. Pure function; used for the fog hue cycle.
    static func shiftHue(_ rgb: SIMD3<Float>, byTurns: Float) -> SIMD3<Float> {
        let r = rgb.x, g = rgb.y, b = rgb.z
        let maxC = max(r, max(g, b))
        let minC = min(r, min(g, b))
        let delta = maxC - minC

        var h: Float = 0
        if delta > 1e-6 {
            if maxC == r {
                h = (g - b) / delta
            } else if maxC == g {
                h = 2 + (b - r) / delta
            } else {
                h = 4 + (r - g) / delta
            }
            h /= 6
        }
        let s = maxC > 1e-6 ? delta / maxC : 0
        let v = maxC

        // Shift hue and wrap into [0,1).
        h = (h + byTurns).truncatingRemainder(dividingBy: 1.0)
        if h < 0 { h += 1 }

        if s <= 1e-6 { return SIMD3<Float>(v, v, v) }   // grey: hue is undefined

        let sector = h * 6.0
        let i = Int(floor(sector)) % 6
        let f = sector - floor(sector)
        let p = v * (1 - s)
        let q = v * (1 - f * s)
        let t = v * (1 - (1 - f) * s)

        switch i {
        case 0: return SIMD3<Float>(v, t, p)
        case 1: return SIMD3<Float>(q, v, p)
        case 2: return SIMD3<Float>(p, v, t)
        case 3: return SIMD3<Float>(p, q, v)
        case 4: return SIMD3<Float>(t, p, v)
        default: return SIMD3<Float>(v, p, q)
        }
    }

    private func makeColorSchemeParamsLocked() -> ColorSchemeParams {
        let currentNeon = authored.color.colorScheme.neonParams
        let previousNeon = _colorScheme.neonParams
        let t = dynamics.colorSchemeTransitionProgress
        
        // Interpolate neon intensity (0 for non-neon, 1 for neon)
        let prevNeonIntensity: Float = _colorScheme.isNeonMode ? 1.0 : 0.0
        let currNeonIntensity: Float = authored.color.colorScheme.isNeonMode ? 1.0 : 0.0
        let neonIntensity = prevNeonIntensity + (currNeonIntensity - prevNeonIntensity) * t
        
        // Interpolate neon parameters
        let hueFreq = previousNeon.hueFreq + (currentNeon.hueFreq - previousNeon.hueFreq) * t
        let hueOffset = previousNeon.hueOffset + (currentNeon.hueOffset - previousNeon.hueOffset) * t
        let bandFreq = previousNeon.bandFreq + (currentNeon.bandFreq - previousNeon.bandFreq) * t
        let glowSharpness = previousNeon.glowSharpness + (currentNeon.glowSharpness - previousNeon.glowSharpness) * t
        let satPower = previousNeon.satPower + (currentNeon.satPower - previousNeon.satPower) * t
        
        // === Build gradient stop data for shader (no per-frame allocations) ===
        let gradState = authored.color.gradientState
        let stops = gradState.gradient.stops
        let gradCount = min(stops.count, 8)

        @inline(__always)
        func pack(_ stop: GradientStop) -> SIMD4<Float> {
            SIMD4<Float>(stop.color.x, stop.color.y, stop.color.z, stop.position)
        }

        var s0 = SIMD4<Float>(0, 0, 0, 0)
        var s1 = SIMD4<Float>(0, 0, 0, 0)
        var s2 = SIMD4<Float>(0, 0, 0, 0)
        var s3 = SIMD4<Float>(0, 0, 0, 0)
        var s4 = SIMD4<Float>(0, 0, 0, 0)
        var s5 = SIMD4<Float>(0, 0, 0, 0)
        var s6 = SIMD4<Float>(0, 0, 0, 0)
        var s7 = SIMD4<Float>(0, 0, 0, 0)

        if gradCount > 0 { s0 = pack(stops[0]) }
        if gradCount > 1 { s1 = pack(stops[1]) }
        if gradCount > 2 { s2 = pack(stops[2]) }
        if gradCount > 3 { s3 = pack(stops[3]) }
        if gradCount > 4 { s4 = pack(stops[4]) }
        if gradCount > 5 { s5 = pack(stops[5]) }
        if gradCount > 6 { s6 = pack(stops[6]) }
        if gradCount > 7 { s7 = pack(stops[7]) }

        // C array becomes a tuple in Swift — fill all 8 slots
        let gs = (s0, s1, s2, s3, s4, s5, s6, s7)

        @inline(__always)
        func packRGB10(_ color: SIMD3<Float>) -> UInt32 {
            @inline(__always)
            func channel(_ value: Float) -> UInt32 {
                let safeValue = value.isFinite ? min(max(value, 0.0), 1.0) : 0.0
                return UInt32((safeValue * 1023.0).rounded())
            }

            return channel(color.x)
                | (channel(color.y) << 10)
                | (channel(color.z) << 20)
        }

        let animationActivity = dynamics.animationActivityFactor

        return ColorSchemeParams(
            saturation: authored.color.colorSchemeSaturation,
            contrast: authored.color.colorSchemeContrast,
            gamma: authored.color.colorSchemeGamma,
            brightness: 0.0,
            vibrance: authored.color.colorSchemeVibrance,
            colorCurve: authored.color.colorSchemeCurve,
            shadows: authored.color.colorSchemeShadows,
            highlights: authored.color.colorSchemeHighlights,
            cellShadingEnabled: authored.color.cellShadingEnabled ? 1 : 0,
            cellShadingLevels: authored.color.cellShadingLevels,
            aoStrength: authored.color.aoStrength,
            tonemapStrength: authored.color.tonemapStrength,
            vignetteStrength: authored.color.vignetteStrength,
            neonIntensity: neonIntensity,
            hueFrequency: hueFreq,
            hueOffset: hueOffset,
            bandFrequency: bandFreq,
            glowSharpness: glowSharpness,
            saturationPower: satPower,
            // === GRADIENT COLORING ===
            gradientStops: gs,
            gradientStopCount: Int32(gradCount),
            colorMappingMode: Int32(gradState.gradient.mappingMode.rawValue),
            gradientRepeat: gradState.gradient.repeatCount,
            gradientOffset: gradState.gradient.offset + (authored.lighting.gradientCycleEffect.enabled ? dynamics.gradientPhase : 0),
            gradientSmoothing: gradState.gradient.smoothing,
            gradientLoopSmooth: authored.lighting.gradientCycleEffect.mirrorLoop ? 1 : 0,
            _gradPad: (0.0),
            // === MODULAR LIGHTING EFFECTS ===
            animTime: dynamics.lightAnimTime,
            hueRotationEnabled: authored.lighting.hueRotationEffect.enabled ? 1 : 0,
            hueCyclePhase: dynamics.huePhase,
            hueRotationIntensity: authored.lighting.hueRotationEffect.intensity * animationActivity,
            pulseEnabled: authored.lighting.pulseEffect.enabled ? 1 : 0,
            pulseCyclePhase: dynamics.pulsePhase,
            pulseAmount: authored.lighting.pulseEffect.amount * animationActivity,
            glowEnabled: authored.lighting.glowEffect.enabled ? 1 : 0,
            glowIntensity: modulatedLocked(.glow, authored.lighting.glowEffect.intensity),
            bloomEnabled: authored.lighting.bloomEffect.enabled ? 1 : 0,
            bloomStrength: modulatedLocked(.bloom, authored.lighting.bloomEffect.strength),
            edgeDetectionEnabled: authored.lighting.renderedEdgeDetectionEffect.isActive ? 1 : 0,
            edgeDetectionStrength: authored.lighting.renderedEdgeDetectionEffect.strength,
            edgeDetectionThreshold: authored.lighting.renderedEdgeDetectionEffect.threshold,
            edgeDetectionSoftness: authored.lighting.renderedEdgeDetectionEffect.softness,
            edgeDetectionWindowRadius: Int32(max(1, min(3, authored.lighting.renderedEdgeDetectionEffect.windowRadius))),
            beatFlashEnabled: authored.lighting.beatFlashEffect.enabled ? 1 : 0,
            beatFlashIntensity: authored.lighting.beatFlashEffect.intensity * animationActivity,
            // Display state, not artistic: 1 = SDR. The interactive renderer
            // stamps the real per-frame EDR headroom before upload.
            edrHeadroom: 1.0,
            glowColorRGB10: packRGB10(authored.lighting.glowEffect.color),
            bloomColorRGB10: packRGB10(authored.lighting.bloomEffect.color)
        )
    }
    
    /// Get a snapshot of render-critical settings in a single lock.
    func snapshot() -> RenderSettingsSnapshot {
        return withLock {
            let frameDescriptor = authored.geometry.fractalType == .custom
                ? selectedFormulaDescriptor : authored.geometry.fractalType.descriptor
            // Apply animated polar rotation offset into a local copy of formulaParams
            var fp = authored.geometry.formulaParams
            // Per-type polar-rotation animation now lives on the fractal type
            // (FractalTypeDescriptor.applyPolarRotation — Stage 3 step 5). The guard
            // (effect enabled + capability) stays here; only the per-type math moved.
            if authored.lighting.polarRotationEffect.enabled && frameDescriptor.supportedEffectTags.contains(.polarRotation) {
                frameDescriptor.applyPolarRotation(into: &fp, accum: dynamics.polarRotationAccum)
            }

            // Apply Julia C drift — orbit Julia C vector around diagonal axis (1,1,1)/√3
            // using Rodrigues rotation so all three components evolve smoothly.
            if authored.lighting.juliaDriftEffect.enabled && frameDescriptor.supportedEffectTags.contains(.juliaDrift) {
                let cx = FormulaCatalog.getParam(fp, index: 9)
                let cy = FormulaCatalog.getParam(fp, index: 10)
                let cz = FormulaCatalog.getParam(fp, index: 11)
                let theta = dynamics.juliaDriftAccum
                let cosT = cos(theta)
                let sinT = sin(theta)
                // k = (1,1,1)/√3 — rotation axis
                let inv3: Float = 1.0 / 3.0
                let kDotV = (cx + cy + cz) * inv3  // (k·v) / √3 * √3 = (k·v)
                let oneMinusCos = 1.0 - cosT
                let invSqrt3: Float = 1.0 / sqrt(3.0)
                // k × v = (ky*vz - kz*vy, kz*vx - kx*vz, kx*vy - ky*vx) where kx=ky=kz=1/√3
                let crossX = (cz - cy) * invSqrt3
                let crossY = (cx - cz) * invSqrt3
                let crossZ = (cy - cx) * invSqrt3
                FormulaCatalog.setParam(&fp, index: 9,  value: cx * cosT + crossX * sinT + invSqrt3 * kDotV * oneMinusCos)
                FormulaCatalog.setParam(&fp, index: 10, value: cy * cosT + crossY * sinT + invSqrt3 * kDotV * oneMinusCos)
                FormulaCatalog.setParam(&fp, index: 11, value: cz * cosT + crossZ * sinT + invSqrt3 * kDotV * oneMinusCos)
            }

            let railPosition = linearRailPositionLocked(from: authored.geometry.position)
            // Rail's own translation this frame (position carries it; kept apart
            // so the Bounding Shape can stay pinned while content slides past it).
            let railOffset = railPosition - authored.geometry.position

            if let bindings = frameDescriptor.geometryBindings {
                if let index = bindings.minDistance { FormulaCatalog.setParam(&fp, index: index, value: authored.geometry.minDistance) }
                if let index = bindings.foldingLimit { FormulaCatalog.setParam(&fp, index: index, value: authored.geometry.foldingLimit) }
                if let index = bindings.sphereRadius { FormulaCatalog.setParam(&fp, index: index, value: authored.geometry.sphereRadius) }
                if let index = bindings.fractalScale { FormulaCatalog.setParam(&fp, index: index, value: authored.geometry.fractalScale) }
            }
            var frameGeometry = authored.geometry
            frameGeometry.position = railPosition
            frameGeometry.formulaParams = fp
            // Apply motion to a copy after audio modulation. Keep the cached
            // operands, authored phase and saved scene independent of time.
            var packedWarps = packedSpaceWarpStackLocked(), warpSteps = spaceWarpStackWithAudioOffsetsLocked()
            if let slot = renderedRepeatZoomSlot, _spaceWarpPacker.packedSlotMap[slot]?.index == 0,
               dynamics.repeatZoomPhase != 0 {
                let phase = packedWarps.ops.0.p2 + Float(dynamics.repeatZoomPhase)
                packedWarps.ops.0.p2 = phase - floorf(phase)
                if warpSteps.indices.contains(slot) { warpSteps[slot].p2 += Float(dynamics.repeatZoomPhase) }
            }
            return RenderSettingsSnapshot(
                shaderParameterDrivers: ShaderParameterDrivers(
                    mappings: authored.audioReactive.fractalAudioReactiveEnabled
                        ? authored.audioReactive.musicReactiveMappings : [],
                    isolatedMapping: _isolatedMusicReactiveMappingID,
                    gestures: shaderGestureBindingsLocked,
                    playing: playback.isAnimationPlaying,
                    animatedFormulaCount: playback.isAnimationPlaying ? playback.animatedFormulaCount : 0,
                    keyframeChannels: playback.isAnimationPlaying ? playback.shaderKeyframeChannels : [],
                    packedWarpSlots: _spaceWarpPacker.packedSlotMap,
                    // A scrolled loop moves its contents just as the automatic one does.
                    animatedRepeatSlot: authored.motion.infiniteZoomEnabled || dynamics.repeatZoomPhase != 0
                        ? renderedRepeatZoomSlot : nil,
                    animatesGlow: (playback.isAnimationPlaying && playback.sceneDrivesGlow)
                        || authored.lighting.modulators.active(for: .glow) != nil,
                    animatesBloom: (playback.isAnimationPlaying && playback.sceneDrivesBloom)
                        || authored.lighting.modulators.active(for: .bloom) != nil,
                    animatesFog: (playback.isAnimationPlaying && playback.sceneDrivesFog)
                        || authored.lighting.modulators.active(for: .fog) != nil,
                    animatesSaturation: playback.isAnimationPlaying && playback.sceneDrivesSaturation,
                    animatesHue: authored.lighting.hueRotationEffect.enabled || (playback.isAnimationPlaying && playback.sceneDrivesHueSpeed),
                    animatesPulse: authored.lighting.pulseEffect.enabled,
                    animatesGradient: authored.lighting.gradientCycleEffect.enabled,
                    animatesFogColor: authored.lighting.fogEffect.hueRotateEnabled,
                    animatesPalette: authored.color.colorSchemeAutoTransition || dynamics.colorSchemeTransitionProgress < 1,
                    animatesSpotlight: (authored.display.lightingMode != .staticLight && authored.display.lightingMode != .simple)
                        || authored.display.lights.spotFollowsCamera,
                    animatesSun: authored.display.lights.sunFollowsCamera,
                    animatesRail: LinearRailEffect.isSupportedOnThisPlatform && authored.lighting.linearRailEffect.enabled,
                    polarRotation: authored.lighting.polarRotationEffect.enabled ? frameDescriptor.polarRotation : nil,
                    juliaDrift: authored.lighting.juliaDriftEffect.enabled && frameDescriptor.supportedEffectTags.contains(.juliaDrift),
                    lightingPlay: authored.display.lightingPlay,
                    fractalType: authored.geometry.fractalType,
                    formulaBinding: selectedShader?.id,
                    geometryBindings: frameDescriptor.geometryBindings
                ),
                geometry: frameGeometry,
                color: authored.color,
                display: authored.display,
                safetyBubble: authored.safetyBubble,
                handAttraction: authored.handAttraction,
                space: authored.space,
                quality: authored.quality.values,
                deviceQuality: device.quality,
                surfaceEffect: surfaceEffect,
                formulaDefinition: selectedFormula,
                shaderBinding: selectedShader,
                lacksShader: requestedShaderHash != nil && selectedShader == nil,
                linearRailWorldOffset: railOffset,
                fractalIterations: _fractalIterations,
                maxRaySteps: _maxRaySteps,
                // Hidden layers draw nothing (the editing views include them).
                edgeDetectionEffect: authored.lighting.renderedEdgeDetectionEffect,
                convolutionEffect: authored.lighting.renderedConvolutionEffect,
                filterLayers: authored.lighting.filterLayers.activeLayers,
                glowFadesWithFog: authored.lighting.glowEffect.fadesWithFog,
                foldSeams: authored.lighting.foldSeamEffect,
                spaceWarpStack: packedWarps,
                warpSteps: warpSteps,
                spaceWarpTypeMask: _previewWarpTypeMask ?? _authoredWarpTypeMask,
                audioLevel: dynamics.audioLevel,
                bassLevel: dynamics.bassLevel,
                midLevel: dynamics.midLevel,
                trebleLevel: dynamics.trebleLevel,
                beatIntensity: dynamics.beatIntensity,
                // No per-scene gate: the user's Cone Marching setting applies
                // identically to every scene and every fractal type.
                limitFlash: dynamics.limitFlash,
                activeGestureIndex: _activeGestureIndex,
                colorSchemeParams: makeColorSchemeParamsLocked(),
                fogEnabled: authored.lighting.fogEffect.enabled,
                fogIntensity: modulatedLocked(.fog, authored.lighting.fogEffect.intensity) * dynamics.mixedFogMultiplier,
                fogColor: effectiveFogColorLocked(),
                fogStart: authored.lighting.fogEffect.rangeStart,
                fogEnd: authored.lighting.fogEffect.rangeEnd,
                geometryState: dynamics.geometryState,
                isGeometryGestureActive: dynamics.isGeometryGestureActive,
                stepMultiplier: dynamics.stepMultiplier,
                leftHandedMode: device.leftHandedMode,
                refinesSurface: device.zoomToSurfaceEnabled && !playback.isAnimationPlaying
            )
        }
    }

    private var shaderGestureBindingsLocked: [String: GestureActionBinding] {
        #if os(visionOS)
        device.gestures.gestureBindings
        #else
        [:]
        #endif
    }

    @inline(__always)
    private func linearRailPositionLocked(from basePosition: SIMD3<Float>) -> SIMD3<Float> {
        let effect = authored.lighting.linearRailEffect
        guard LinearRailEffect.isSupportedOnThisPlatform,
              effect.enabled, effect.amplitude > 0.0001 else {
            return basePosition
        }

        let axisVector = effect.axis.vector
        let amplitude = effect.amplitude * dynamics.animationActivityFactor
        let orbitMix = max(0.0, min(1.0, effect.orbitAmount))
        let linearMix = 1.0 - orbitMix
        let twoPi = Float.pi * 2.0

        let harmonic = max(0.0, effect.multiplier)
        let linearPhase = dynamics.colorAnimTime * effect.speed * harmonic * twoPi
        var offset = axisVector * (sin(linearPhase) * amplitude * linearMix)

        if orbitMix > 0.0001 {
            let planeNormal = simd_normalize(axisVector)
            let hintVector: SIMD3<Float> = abs(planeNormal.y) < 0.9 ? SIMD3<Float>(0, 1, 0) : SIMD3<Float>(1, 0, 0)
            let orbitBasisU = simd_normalize(simd_cross(hintVector, planeNormal))
            let orbitBasisV = simd_cross(planeNormal, orbitBasisU)
            let orbitPhase = dynamics.colorAnimTime * effect.orbitSpeed * twoPi
            offset += (orbitBasisU * cos(orbitPhase) + orbitBasisV * sin(orbitPhase)) * (amplitude * orbitMix)
        }

        return basePosition + offset
    }
    
    /// Manually trigger a transition to a new scheme
    func transitionToColorScheme(_ scheme: ColorScheme) {
        withLock {
            if authored.color.colorScheme != scheme {
                // Current becomes previous
                _colorScheme = authored.color.colorScheme
                authored.color.colorScheme = scheme
                dynamics.colorSchemeTransitionProgress = 0.0
            }
            syncGradientPresetForColorSchemeLocked(scheme)
        }
    }
    
    // ═══════════════════════════════════════════════════════════════════════════
    // MARK: - Smoothing Pipeline (Target → Current → Snapshot → GPU)
    // ═══════════════════════════════════════════════════════════════════════════
    //
    // ARCHITECTURE: Unified smoothing for gesture, music, and animation streams.
    //
    //   ┌─────────────┐   ┌─────────────┐   ┌─────────────┐
    //   │   Gesture    │   │    Music     │   │  Animation  │
    //   │ Controller   │   │  Renderer   │   │   Manager   │
    //   └──────┬───────┘   └──────┬───────┘   └──────┬───────┘
    //          │                   │                   │
    //          ▼                   ▼                   ▼
    //   ParameterOperation  ParameterOperation  Direct write
    //          │                   │            to current values
    //          ▼                   ▼                   │
    //   ┌──────────────────────────────┐               │
    //   │     ParameterLayerStack      │               │
    //   │  (priority + exp lerp)       │               │
    //   │  Geometry: bypass lerp (→0)  │               │
    //   │  Effects:  apply lerp        │               │
    //   └──────────────┬───────────────┘               │
    //                  │                               │
    //                  ▼                               │
    //          _target* properties ◄────────────────────┘
    //                  │
    //                  ▼
    //   ┌──────────────────────────┐
    //   │   interpolateToTargets() │  ← called every frame @90Hz
    //   │   smoothDamp (crit.      │
    //   │   damped spring)         │
    //   └──────────────┬───────────┘
    //                  │
    //                  ▼
    //          _current values
    //                  │
    //                  ▼
    //           snapshot() → GPU
    //
    // Key design decisions:
    //  • Geometry params (minDist, fold, sphere, scale, position) use smoothDamp
    //    for critically-damped spring physics — the smoothest possible motion.
    //  • Effect params (glow, fog, bloom, hue, saturation) use LayerStack's
    //    exponential lerp directly — adequate for non-positional values.
    //  • Declared geometry bindings map formula slots onto shared spring targets.
    //  • Animation offset decay: when animation plays, gesture perturbations
    //    exponentially decay to zero so animation reasserts as source of truth.
    // ═══════════════════════════════════════════════════════════════════════════
    
    var targetMinDistance: Float {
        get { withLock { dynamics.targetMinDistance } }
        set { withLock { dynamics.targetMinDistance = newValue; writeBoundGeometryParamLocked(geometryBindingsLocked?.minDistance, newValue) } }
    }
    
    var targetFoldingLimit: Float {
        get { withLock { dynamics.targetFoldingLimit } }
        set { withLock { dynamics.targetFoldingLimit = newValue; writeBoundGeometryParamLocked(geometryBindingsLocked?.foldingLimit, newValue) } }
    }
    
    var targetSphereRadius: Float {
        get { withLock { dynamics.targetSphereRadius } }
        set { withLock { dynamics.targetSphereRadius = newValue; writeBoundGeometryParamLocked(geometryBindingsLocked?.sphereRadius, newValue) } }
    }
    
    var targetFractalScale: Float {
        get { withLock { dynamics.targetFractalScale } }
        set { withLock { dynamics.targetFractalScale = newValue; writeBoundGeometryParamLocked(geometryBindingsLocked?.fractalScale, newValue) } }
    }
    
    var targetPosition: SIMD3<Float> {
        get { withLock { dynamics.targetPosition } }
        set { withLock { dynamics.targetPosition = newValue } }
    }

    func setViewMovement(_ movement: ViewMovement) {
        withLock { dynamics.viewMovement = movement }
    }

    /// Compose in screen space against the current renderer pose, even if a
    /// grab, orbit or keyframe has moved it since the last control refresh.
    func rotateView(by delta: simd_quatf, mode: OrbitMode = .origin) -> simd_quatf {
        withLock {
            dynamics.isViewRotating = true
            dynamics.sceneTransitionActive = false
            if mode == .inPlace {
                // The renderer adds the rail translation after the authored
                // position. Remove it from the eye to pivot the visible pose.
                let eye = _orbitCameraPosition - linearRailPositionLocked(from: .zero)
                func turned(_ point: SIMD3<Float>) -> SIMD3<Float> {
                    eye + delta.act(point - eye)
                }
                authored.geometry.position = turned(authored.geometry.position)
                dynamics.targetPosition = turned(dynamics.targetPosition)
                dynamics.velocityPosition = delta.act(dynamics.velocityPosition)
                if playback.isAnimationPlaying {
                    // The next batch rebuilds the live position from the base
                    // plus travel. Pending pan belongs only to its spring target.
                    let base = playback.animationBasePosition
                    playback.viewTravel = turned(base + playback.viewTravel) - base
                    playback.manualOffsetPosition = delta.act(playback.manualOffsetPosition)
                }
            }
            let rotation = (delta * authored.geometry.worldRotation).normalized
            authored.geometry.worldRotation = rotation
            dynamics.targetWorldRotation = rotation
            if playback.isAnimationPlaying {
                playback.manualRotationOffset = (rotation * playback.animationBaseWorldRotation.inverse).normalized
            }
            return rotation
        }
    }

    func endViewRotation() {
        withLock { dynamics.isViewRotating = false }
    }

    var animationActivityFactor: Float {
        get { withLock { dynamics.animationActivityFactor } }
    }

    /// Gesture override of rotation during animation, as a delta quaternion composed
    /// onto the scene's animated base: effective = manualRotationOffset * animationBaseWorldRotation.
    /// identity == no override.
    var manualRotationOffset: simd_quatf {
        get { withLock { playback.manualRotationOffset } }
        set { withLock { playback.manualRotationOffset = newValue.normalized } }
    }

    /// Store the per-frame music delta for a formula param while a scene animates, so the
    /// rebuild composes it on top of the animation base instead of the dispatcher's
    /// absolute write (which the rebuild would stomp). Bound geometry channels
    /// compose the same offset through their shared smoothing state.
    func setAudioFormulaParamOffset(index: Int, offset: Float) {
        withLock {
            guard index >= 0 && index < 16 else { return }
            playback.audioOffsetFormulaParams[index] = offset
            _syncBoundGeometryAudioOffset_locked(index: index, offset: offset)
            _rebuildFormulaParamsFromAnimationState_locked()
        }
    }

    /// Zero every audio-modulation offset (e.g. music disabled, or playback stops). Cheap
    /// no-lock-reentrancy variant for callers already inside `withLock` is below.
    func clearAudioPlaybackOffsets() {
        withLock { _clearAudioPlaybackOffsets_locked() }
    }

    private func _clearAudioPlaybackOffsets_locked() {
        playback.audioOffsetMinDistance = 0.0
        playback.audioOffsetFoldingLimit = 0.0
        playback.audioOffsetSphereRadius = 0.0
        playback.audioOffsetFractalScale = 0.0
        playback.audioOffsetGlowIntensity = 0.0
        playback.audioOffsetBloomStrength = 0.0
        playback.audioOffsetFogIntensity = 0.0
        playback.audioOffsetSaturation = 0.0
        playback.audioOffsetHueSpeed = 0.0
        for index in 0..<16 { playback.audioOffsetFormulaParams[index] = 0.0 }
    }

    var effectiveTargetMinDistance: Float {
        withLock {
            playback.isAnimationPlaying ? playback.animationBaseMinDistance + playback.manualOffsetMinDistance : dynamics.targetMinDistance
        }
    }
    
    var effectiveTargetFoldingLimit: Float {
        withLock {
            playback.isAnimationPlaying ? playback.animationBaseFoldingLimit + playback.manualOffsetFoldingLimit : dynamics.targetFoldingLimit
        }
    }
    
    var effectiveTargetSphereRadius: Float {
        withLock {
            playback.isAnimationPlaying ? playback.animationBaseSphereRadius + playback.manualOffsetSphereRadius : dynamics.targetSphereRadius
        }
    }
    
    var effectiveTargetFractalScale: Float {
        withLock {
            playback.isAnimationPlaying ? playback.animationBaseFractalScale + playback.manualOffsetFractalScale : dynamics.targetFractalScale
        }
    }
    
    func setAnimationBaseFormulaParams(_ values: [Float]) {
        withLock {
            for index in 0..<16 {
                let current = FormulaCatalog.getParam(authored.geometry.formulaParams, index: index)
                let next = index < values.count ? values[index] : current
                playback.animationBaseFormulaParams[index] = _clampFormulaParamValue_locked(next, index: index)
            }
            _rebuildFormulaParamsFromAnimationState_locked()
        }
    }

    func setManualFormulaParamOverride(index: Int, value: Float) {
        withLock {
            guard index >= 0 && index < 16 else { return }
            let clamped = _clampFormulaParamValue_locked(value, index: index)

            if playback.isAnimationPlaying {
                playback.manualOffsetFormulaParams[index] = clamped - playback.animationBaseFormulaParams[index]
                _syncBoundGeometryAnimationOffset_locked(index: index, value: clamped)
                _rebuildFormulaParamsFromAnimationState_locked()
            } else {
                FormulaCatalog.setParam(&authored.geometry.formulaParams, index: index, value: clamped)
                _syncAnimationBaseFormulaParamsFromCurrent_locked()
            }
        }
    }

    func setManualFormulaParamOverrides(_ values: [Float]) {
        withLock {
            for index in 0..<16 {
                let current = FormulaCatalog.getParam(authored.geometry.formulaParams, index: index)
                let next = index < values.count ? values[index] : current
                let clamped = _clampFormulaParamValue_locked(next, index: index)
                playback.manualOffsetFormulaParams[index] = clamped - playback.animationBaseFormulaParams[index]
                _syncBoundGeometryAnimationOffset_locked(index: index, value: clamped)
            }
            _rebuildFormulaParamsFromAnimationState_locked()
        }
    }

    private func _syncAnimationBaseFormulaParamsFromCurrent_locked() {
        for index in 0..<16 {
            playback.animationBaseFormulaParams[index] = FormulaCatalog.getParam(authored.geometry.formulaParams, index: index)
        }
    }

    private func _rebuildFormulaParamsFromAnimationState_locked() {
        guard playback.isAnimationPlaying else { return }

        var params = authored.geometry.formulaParams
        for index in 0..<16 {
            let resolved = _clampFormulaParamValue_locked(
                playback.animationBaseFormulaParams[index] + playback.manualOffsetFormulaParams[index] + playback.audioOffsetFormulaParams[index],
                index: index
            )
            FormulaCatalog.setParam(&params, index: index, value: resolved)
        }
        authored.geometry.formulaParams = params
    }

    private func _syncBoundGeometryAnimationOffset_locked(index: Int, value: Float) {
        guard let bindings = geometryBindingsLocked else { return }
        if bindings.minDistance == index { playback.manualOffsetMinDistance = value - playback.animationBaseMinDistance }
        if bindings.foldingLimit == index { playback.manualOffsetFoldingLimit = value - playback.animationBaseFoldingLimit }
        if bindings.sphereRadius == index { playback.manualOffsetSphereRadius = value - playback.animationBaseSphereRadius }
        if bindings.fractalScale == index { playback.manualOffsetFractalScale = value - playback.animationBaseFractalScale }
    }

    /// Route a formula's audio delta through its declared shared geometry channel.
    private func _syncBoundGeometryAudioOffset_locked(index: Int, offset: Float) {
        guard let bindings = geometryBindingsLocked else { return }
        if bindings.minDistance == index { playback.audioOffsetMinDistance = offset }
        if bindings.foldingLimit == index { playback.audioOffsetFoldingLimit = offset }
        if bindings.sphereRadius == index { playback.audioOffsetSphereRadius = offset }
        if bindings.fractalScale == index { playback.audioOffsetFractalScale = offset }
    }

    private func _clampFormulaParamValue_locked(_ value: Float, index: Int) -> Float {
        let params = authored.geometry.fractalType == .custom ? selectedFormula?.params : FormulaCatalog.shared.descriptor(for: authored.geometry.fractalType)?.params
        guard let param = params?.first(where: { $0.index == index }) else {
            return value
        }

        if !param.isContinuous, !value.isNaN { return param.settled(value) }

        // A value a slider zoomed out to (or a min/max override) must hold here
        // too: during playback the per-frame rebuild clamps every value, and the
        // catalog range alone pulled a dragged-past-the-default value straight back.
        guard !value.isNaN else { return param.min }
        let id = ParameterTargetID.formula(fractalType: authored.geometry.fractalType,
                                           formulaIndex: index, name: param.name)
        let range = ParameterRangeOverrides.clampRange(forFormula: id, default: param.min...param.max,
                                                       step: param.step)
        return min(range.upperBound, max(range.lowerBound, value))
    }
    
    // === SMOOTH DAMP PARAMETERS ===
    // Critically-damped spring with velocity/acceleration limits for buttery smooth motion
    
    /// Smooth time - how long (in seconds) to reach the target. Higher = smoother but more latency.
    /// Fixed at the gesture-smoothing default (no longer user-adjustable).
    private var smoothTime: Float { GestureDefaults.gestureSmoothing }

    /// Maximum speed the parameter can travel (units per second). Prevents jarring fast motion.
    private let maxSpeed: Float = 8.0
    
    /// Maximum speed for position (meters per second) - higher to allow responsive flicking
    private let maxPositionSpeed: Float = 12.0

    // ═══════════════════════════════════════════════════════════════════════════
    // SCENE TRANSITION ("Same Scene Transition Time")
    // One-shot eased blend of compatible shape parameters toward a newly loaded
    // scene/preset's values. Authored camera and scale framing load immediately;
    // the blend overrides the default smoothing time and speed caps for its window.
    // ═══════════════════════════════════════════════════════════════════════════

    /// Configured transition time in seconds (slider-driven). `0` = instant.
    private var _sceneTransitionStyle: SceneTransitionStyle = .smooth
    var sceneTransitionStyle: SceneTransitionStyle {
        get { withLock { _sceneTransitionStyle } }
        set { withLock { _sceneTransitionStyle = newValue } }
    }
    enum OrbitMode: String, CaseIterable {
        case origin = "Around Origin"
        case inPlace = "In Place"
    }
    private var _orbitMode: OrbitMode = .origin
    var orbitMode: OrbitMode {
        get { withLock { _orbitMode } }
        set { withLock { _orbitMode = newValue; dynamics.orbitVelocity = .zero } }
    }
    /// Where the scene's own origin sits in the room on Vision Pro. Scenes are
    /// authored against a camera at the scene origin's height (the desktop
    /// viewport), while ARKit's origin is on the floor, so the renderer lifts
    /// the scene by the wearer's eye height. `position` stays in scene space;
    /// add this to get its world position. Zero on every other platform.
    private var _sceneWorldOffset = SIMD3<Float>.zero
    var sceneWorldOffset: SIMD3<Float> {
        get { withLock { _sceneWorldOffset } }
        set { withLock { _sceneWorldOffset = newValue } }
    }
    private var _orbitCameraPosition = SIMD3<Float>(0, 0, 3)
    /// Where the viewer stands, in the same space as `position`.
    var viewPosition: SIMD3<Float> { withLock { _orbitCameraPosition } }
    func updateViewPose(position: SIMD3<Float>, back: SIMD2<Float>) {
        withLock {
            _orbitCameraPosition = position
            // Keep the last horizontal heading while looking straight up or down.
            let length = simd_length(back)
            if length.isFinite && length > 0.001 { dynamics.viewBack = back / length }
        }
    }
    private var _orbitEnabled = false
    private var _orbitSpeed: Float = 0.15
    private var _orbitWander: Float = 0.5
    private var _orbitDamping: Float = 2
    private var _orbitBeatReactive = false
    var orbitEnabled: Bool {
        get { withLock { _orbitEnabled } }
        set { withLock { _orbitEnabled = newValue; dynamics.orbitVelocity = .zero } }
    }
    var orbitSpeed: Float {
        get { withLock { _orbitSpeed } }
        set { withLock { _orbitSpeed = max(0, min(1, newValue)) } }
    }
    var orbitWander: Float {
        get { withLock { _orbitWander } }
        set { withLock { _orbitWander = max(0, min(1, newValue)) } }
    }
    var orbitDamping: Float {
        get { withLock { _orbitDamping } }
        set { withLock { _orbitDamping = max(0.1, min(8, newValue)) } }
    }
    var orbitBeatReactive: Bool {
        get { withLock { _orbitBeatReactive } }
        set { withLock { _orbitBeatReactive = newValue; dynamics.orbitBeatLatched = false } }
    }
    private var _sceneTransitionDuration: Float = 0
    /// Snapshot taken before a preset load is applied.
    /// Whether an eased transition is currently in progress.
    private var _sceneLoadGeneration: UInt64 = 0
    /// Targets whose music "center of variation" the user just reset manually
    /// (slider/gesture). Drained by the music-reactive engine each frame. Only
    /// populated while audio reactivity is enabled, so the set stays bounded.
    private var _musicRecenterRequests: Set<String> = []

    /// Configured scene transition time in seconds. Clamped to 0...10.
    var sceneTransitionDuration: Float {
        get { withLock { _sceneTransitionDuration } }
        set { withLock { _sceneTransitionDuration = max(0, min(10, newValue)) } }
    }

    /// Monotonic counter bumped each time a scene/preset load is committed.
    /// Lets per-renderer systems (e.g. the music-reactive engine) detect a
    /// preset load and reset accumulated state like drift offsets.
    var sceneLoadGeneration: UInt64 {
        withLock { _sceneLoadGeneration }
    }

    /// Record that the user manually changed `targetID` (slider/gesture) so the
    /// music-reactive engine re-zeros that target's accumulated drift/decay/phase
    /// and audio variation restarts around the fresh value. Guarded on the
    /// audio-reactive flag so non-reactive sessions don't accumulate entries.
    func requestMusicRecenter(targetID: String) {
        withLock {
            guard authored.audioReactive.fractalAudioReactiveEnabled else { return }
            _musicRecenterRequests.insert(targetID)
        }
    }

    /// Atomically read and clear the pending music-recenter requests.
    func drainMusicRecenterRequests() -> Set<String> {
        withLock {
            guard !_musicRecenterRequests.isEmpty else { return [] }
            let drained = _musicRecenterRequests
            _musicRecenterRequests.removeAll(keepingCapacity: true)
            return drained
        }
    }

    /// Snapshot compatible shape parameters before a new scene/preset is applied.
    /// Pair with `commitSceneTransition()`.
    func beginSceneTransitionSnapshot() {
        withLock {
            dynamics.stRotation = authored.geometry.worldRotation
            dynamics.stMinDistance = authored.geometry.minDistance
            dynamics.stFoldingLimit = authored.geometry.foldingLimit
            dynamics.stSphereRadius = authored.geometry.sphereRadius
            dynamics.stFractalType = authored.geometry.fractalType
            dynamics.sceneTransitionArmed = true
        }
    }

    /// Begin easing compatible shape parameters from the snapshot toward the
    /// freshly applied targets. Camera and scale framing remain at the preset's
    /// authored values so switching scenes cannot temporarily frame empty space.
    func commitSceneTransition() {
        withLock {
            guard dynamics.sceneTransitionArmed else { return }
            dynamics.sceneTransitionArmed = false
            // A preset/scene load completed, whether or not the visual ease runs.
            _sceneLoadGeneration &+= 1

            // Skip when disabled or while the keyframe animation system owns the
            // displayed values (it drives them directly, bypassing this path).
            guard _sceneTransitionStyle != .instant, _sceneTransitionDuration > 0, !playback.isAnimationPlaying else {
                dynamics.sceneTransitionActive = false
                return
            }

            // The snapshot's shape values belong to the outgoing distance
            // estimator. Restoring them after a formula switch can leave the
            // viewport empty until smoothing catches up. Custom formulas share
            // one enum case despite having unrelated estimators, so treat every
            // custom-formula load as a cross-formula switch as well.
            if dynamics.stFractalType == authored.geometry.fractalType, authored.geometry.fractalType != .custom {
                authored.geometry.minDistance = dynamics.stMinDistance
                authored.geometry.foldingLimit = dynamics.stFoldingLimit
                authored.geometry.sphereRadius = dynamics.stSphereRadius
            }
            authored.geometry.worldRotation = dynamics.stRotation

            dynamics.velocityMinDistance = 0
            dynamics.velocityFoldingLimit = 0
            dynamics.velocitySphereRadius = 0
            dynamics.velocityFractalScale = 0
            dynamics.velocityPosition = .zero

            dynamics.sceneTransitionActive = true
            dynamics.sceneTransitionElapsed = 0
        }
    }
    
    /// Critically-damped smooth damp function (like Unity's SmoothDamp)
    /// Smoothly moves a value toward a target with velocity tracking and limits
    /// OPTIMIZATION: Precompute repeated calculations
    @inline(__always)
    private func smoothDamp(
        current: Float,
        target: Float,
        velocity: inout Float,
        smoothTime: Float,
        maxSpeed: Float,
        deltaTime: Float
    ) -> Float {
        // Based on Game Programming Gems 4, Chapter 1.10
        // OPTIMIZATION: Precompute omega and derived values
        let omega = 2.0 / smoothTime
        let x = omega * deltaTime
        let x2 = x * x
        let exp_factor = 1.0 / (1.0 + x + 0.48 * x2 + 0.235 * x2 * x)
        
        var change = current - target
        let originalTo = target
        
        // Clamp maximum speed
        let maxChange = maxSpeed * smoothTime
        change = max(-maxChange, min(maxChange, change))
        let clampedTarget = current - change
        
        let omegaChange = omega * change
        let temp = (velocity + omegaChange) * deltaTime
        velocity = (velocity - omega * temp) * exp_factor
        var output = clampedTarget + (change + temp) * exp_factor
        
        // Prevent overshooting
        if (originalTo - current > 0.0) == (output > originalTo) {
            output = originalTo
            velocity = (output - originalTo) / deltaTime
        }
        
        return output
    }
    
    // ═══════════════════════════════════════════════════════════════════════════
    // BATCHED ANIMATION KEYFRAME APPLY
    // One lock acquisition for the ~45 unconditional per-frame writes of
    // animation playback (90 Hz), replacing one settings-lock round-trip per
    // property. Also a coherence fix: the manual/audio offset reads and the
    // writes they compose into can no longer shear against a concurrent
    // render-thread access mid-apply.
    // ═══════════════════════════════════════════════════════════════════════════

    /// The unconditional per-frame portion of an animation keyframe apply.
    /// Change-gated effect-struct writes (glowEffect, lightingMode, gradient
    /// preset, …) intentionally stay ordinary setters in AnimationManager:
    /// they fire once per keyframe change and carry persistence/preset side
    /// effects that must not be replicated here.
    struct AnimationKeyframeBatch {
        var minDistance: Float
        var foldingLimit: Float
        var sphereRadius: Float
        var fractalScale: Float
        var scale: Float
        var position: SIMD3<Float>
        var detailScale: Float
        var worldRotation: simd_quatf
        /// nil = user has overridden the iteration budget; keep theirs.
        var baseFractalIterations: Int?
        var baseMaxRaySteps: Int?
        var formulaParamValues: [Float]?
        /// Legacy mandelboxSphereProjection scenes drive projection from
        /// formula params every frame; nil for everything else.
        var legacyProjectionBlend: Float?
        var legacyProjectionRadius: Float?
        /// Per-channel scene drives: nil = scene does not drive the channel.
        var hueSpeedBase: Float?
        var glowIntensityBase: Float?
        var bloomStrengthBase: Float?
        var fogIntensityBase: Float?
        var saturationBase: Float?
    }

    /// Apply the per-frame keyframe batch under a single lock. Never persists
    /// (the animation hot path always runs persistence-suppressed; this method
    /// writes backing fields directly, like the audioModulate* setters).
    func applyAnimationKeyframeBatch(_ batch: AnimationKeyframeBatch) {
        withLock { _applyAnimationKeyframeBatch_locked(batch) }
    }

    private func _applyAnimationKeyframeBatch_locked(_ batch: AnimationKeyframeBatch) {
        // Statement order mirrors the pre-batch applyKeyframeWithoutPersistence
        // exactly; later writes must not observe reordered earlier ones.
        var batch = batch
        playback.animatedFormulaCount = min(16, batch.formulaParamValues?.count ?? 0)
        playback.shaderKeyframeChannels = []
        if batch.baseFractalIterations != nil { playback.shaderKeyframeChannels.insert(.iterations) }
        if batch.baseMaxRaySteps != nil { playback.shaderKeyframeChannels.insert(.maxRaySteps) }
        if batch.legacyProjectionBlend != nil && batch.legacyProjectionRadius != nil {
            playback.shaderKeyframeChannels.insert(.projection)
        }
        if let values = batch.formulaParamValues, let bindings = geometryBindingsLocked {
            if let index = bindings.minDistance, values.indices.contains(index) { batch.minDistance = _clampFormulaParamValue_locked(values[index], index: index) }
            if let index = bindings.foldingLimit, values.indices.contains(index) { batch.foldingLimit = _clampFormulaParamValue_locked(values[index], index: index) }
            if let index = bindings.sphereRadius, values.indices.contains(index) { batch.sphereRadius = _clampFormulaParamValue_locked(values[index], index: index) }
            if let index = bindings.fractalScale, values.indices.contains(index) { batch.fractalScale = _clampFormulaParamValue_locked(values[index], index: index) }
        }
        playback.animationBaseMinDistance = batch.minDistance
        playback.animationBaseFoldingLimit = batch.foldingLimit
        playback.animationBaseSphereRadius = batch.sphereRadius
        playback.animationBaseFractalScale = batch.fractalScale
        playback.animationBasePosition = batch.position

        // Immediate values bypass smoothing for responsive playback. The
        // audio offset folds into the live value (full-amplitude wiggle); the
        // gesture offset eases in via the targets below.
        authored.geometry.minDistance = batch.minDistance + playback.audioOffsetMinDistance
        authored.geometry.foldingLimit = batch.foldingLimit + playback.audioOffsetFoldingLimit
        authored.geometry.sphereRadius = batch.sphereRadius + playback.audioOffsetSphereRadius
        authored.geometry.fractalScale = batch.fractalScale + playback.audioOffsetFractalScale
        authored.geometry.scale = batch.scale

        if let iterations = batch.baseFractalIterations {
            let clamped = iterations.clamped(to: ControlCatalog.iterations.allowedIntegerRange)
            authored.quality.values.baseFractalIterations = clamped
            _fractalIterations = clamped
        }
        if let raySteps = batch.baseMaxRaySteps {
            let clamped = QualityPreset.sceneRaySteps(raySteps, current: authored.quality.values.baseMaxRaySteps, fractalType: authored.geometry.fractalType)
                .clamped(to: ControlCatalog.maxRaySteps.allowedIntegerRange)
            authored.quality.values.baseMaxRaySteps = clamped
            _maxRaySteps = clamped
        }
        authored.geometry.position = batch.position + playback.viewTravel

        // Rotation/zoom: store the scene value as the base, compose the
        // gesture override on top, write the composed result.
        playback.animationBaseDetailScale = batch.detailScale
        playback.animationBaseWorldRotation = batch.worldRotation
        let composedDetailScale = max(0.01, batch.detailScale + playback.manualOffsetDetailScale)
        let composedRotation = (playback.manualRotationOffset * batch.worldRotation).normalized
        authored.geometry.detailScale = composedDetailScale
        dynamics.targetDetailScale = composedDetailScale
        authored.geometry.worldRotation = composedRotation
        dynamics.targetWorldRotation = composedRotation

        if let values = batch.formulaParamValues {
            for index in 0..<16 {
                let current = FormulaCatalog.getParam(authored.geometry.formulaParams, index: index)
                let next = index < values.count ? values[index] : current
                playback.animationBaseFormulaParams[index] = _clampFormulaParamValue_locked(next, index: index)
            }
            _rebuildFormulaParamsFromAnimationState_locked()
        }

        if let blend = batch.legacyProjectionBlend, let radius = batch.legacyProjectionRadius {
            authored.display.sphereProjectionEnabled = true
            authored.display.sphereProjectionBlend = ControlCatalog.sphereProjectionBlend.clamp(blend)
            authored.display.sphereProjectionRadius = ControlCatalog.sphereProjectionRadius.clamp(radius)
        }

        // Scene-driven effect channels: drive flag + animation base + the
        // per-frame modulated live value (same math as the audioModulate*
        // setters, composed under this one lock).
        if let hueSpeed = batch.hueSpeedBase {
            playback.sceneDrivesHueSpeed = true
            playback.animationBaseHueSpeed = hueSpeed
            authored.lighting.hueRotationEffect.speed = ControlCatalog.hueSpeed.clamp(hueSpeed + playback.manualOffsetHueSpeed + playback.audioOffsetHueSpeed)
        } else {
            playback.sceneDrivesHueSpeed = false
        }
        if let glow = batch.glowIntensityBase {
            playback.sceneDrivesGlow = true
            playback.animationBaseGlowIntensity = glow
            authored.lighting.glowEffect.intensity = ControlCatalog.glow.clamp(
                glow + playback.manualOffsetGlowIntensity + playback.audioOffsetGlowIntensity)
        } else {
            playback.sceneDrivesGlow = false
        }
        if let bloom = batch.bloomStrengthBase {
            playback.sceneDrivesBloom = true
            playback.animationBaseBloomStrength = bloom
            authored.lighting.bloomEffect.strength = ControlCatalog.bloom.clamp(
                bloom + playback.manualOffsetBloomStrength + playback.audioOffsetBloomStrength)
        } else {
            playback.sceneDrivesBloom = false
        }
        if let fog = batch.fogIntensityBase {
            playback.sceneDrivesFog = true
            playback.animationBaseFogIntensity = fog
            authored.lighting.fogEffect.intensity = ControlCatalog.fog.clamp(
                fog + playback.manualOffsetFogIntensity + playback.audioOffsetFogIntensity)
        } else {
            playback.sceneDrivesFog = false
        }
        if let saturation = batch.saturationBase {
            playback.sceneDrivesSaturation = true
            playback.animationBaseSaturation = saturation
            authored.color.colorSchemeSaturation = ControlCatalog.saturation.clamp(
                saturation + playback.manualOffsetSaturation + playback.audioOffsetSaturation)
        } else {
            playback.sceneDrivesSaturation = false
        }

        // Targets stay in sync so gestures blend naturally when playback stops.
        dynamics.targetMinDistance = batch.minDistance + playback.manualOffsetMinDistance + playback.audioOffsetMinDistance
        dynamics.targetFoldingLimit = batch.foldingLimit + playback.manualOffsetFoldingLimit + playback.audioOffsetFoldingLimit
        dynamics.targetSphereRadius = batch.sphereRadius + playback.manualOffsetSphereRadius + playback.audioOffsetSphereRadius
        dynamics.targetFractalScale = batch.fractalScale + playback.manualOffsetFractalScale + playback.audioOffsetFractalScale
        dynamics.targetPosition = authored.geometry.position + playback.manualOffsetPosition
    }

    /// Called by Renderer every frame to smoothly interpolate current values toward targets.
    /// Uses critically-damped spring physics for smooth acceleration/deceleration.
    /// - Parameter deltaTime: Time since last frame in seconds
    func interpolateToTargets(deltaTime: Float) {
        withLock { _interpolateToTargets_locked(deltaTime: deltaTime) }
    }

    private func _interpolateToTargets_locked(deltaTime: Float) {
            guard deltaTime.isFinite, deltaTime > 0 else { return }
            if playback.isAnimationPlaying || dynamics.isGeometryGestureActive { dynamics.sceneTransitionActive = false }
            // Apply transition curves after ordinary target smoothing so convergence
            // cannot cancel a rotation-only transition on its first frame.
            defer {
                if dynamics.sceneTransitionActive {
                    dynamics.sceneTransitionElapsed += max(0, min(0.1, deltaTime))
                    let t = _sceneTransitionStyle.progress(dynamics.sceneTransitionElapsed / max(0.001, _sceneTransitionDuration))
                    if dynamics.stFractalType == authored.geometry.fractalType, authored.geometry.fractalType != .custom {
                        authored.geometry.minDistance = dynamics.stMinDistance + (dynamics.targetMinDistance - dynamics.stMinDistance) * t
                        authored.geometry.foldingLimit = dynamics.stFoldingLimit + (dynamics.targetFoldingLimit - dynamics.stFoldingLimit) * t
                        authored.geometry.sphereRadius = dynamics.stSphereRadius + (dynamics.targetSphereRadius - dynamics.stSphereRadius) * t
                    }
                    authored.geometry.worldRotation = simd_slerp(dynamics.stRotation, dynamics.targetWorldRotation, t)
                    if t >= 1 { dynamics.sceneTransitionActive = false }
                }
                // Same centre rotation channel as dragging. Pause while direct
                // manipulation, playback or a scene transition owns the transform.
                if _orbitEnabled && !playback.isAnimationPlaying && !dynamics.isGeometryGestureActive
                    && !dynamics.isViewRotating && !dynamics.sceneTransitionActive {
                    let dt = max(0, min(0.1, deltaTime)) * dynamics.animationActivityFactor
                    if _orbitBeatReactive {
                        if dynamics.beatIntensity < 0.1 { dynamics.orbitBeatLatched = false }
                        if dynamics.beatIntensity >= 0.2 && !dynamics.orbitBeatLatched {
                            dynamics.orbitDirection = -dynamics.orbitDirection
                            dynamics.orbitBeatLatched = true
                        }
                    } else {
                        dynamics.orbitBeatLatched = false
                        dynamics.orbitCountdown -= dt
                    }
                    if !_orbitBeatReactive && dynamics.orbitCountdown <= 0 {
                        let random = SIMD3<Float>(Float.random(in: -1...1), Float.random(in: -1...1), Float.random(in: -1...1))
                        dynamics.orbitDirection = simd_length_squared(random) > 0.001 ? simd_normalize(random) : SIMD3<Float>(0, 1, 0)
                        dynamics.orbitCountdown = Float.random(in: 1...3)
                    }
                    let direction = _orbitBeatReactive ? dynamics.orbitDirection :
                        SIMD3<Float>(0, 1, 0) * (1 - _orbitWander) + dynamics.orbitDirection * _orbitWander
                    let desired = direction * _orbitSpeed
                    dynamics.orbitVelocity += (desired - dynamics.orbitVelocity) * (1 - exp(-dt / _orbitDamping))
                    let speed = simd_length(dynamics.orbitVelocity)
                    if speed > 0.00001 {
                        let rotation = simd_quatf(angle: speed * dt, axis: dynamics.orbitVelocity / speed)
                        if _orbitMode == .inPlace {
                            // Rotate the model about the eye: its inverse rotates the
                            // view direction while preserving the eye in model space.
                            authored.geometry.position = _orbitCameraPosition + rotation.act(authored.geometry.position - _orbitCameraPosition)
                            dynamics.targetPosition = _orbitCameraPosition + rotation.act(dynamics.targetPosition - _orbitCameraPosition)
                        }
                        authored.geometry.worldRotation = (rotation * authored.geometry.worldRotation).normalized
                        dynamics.targetWorldRotation = (rotation * dynamics.targetWorldRotation).normalized
                    }
                } else { dynamics.orbitVelocity = .zero }
            }
            // Guard against bad deltaTime values that could cause instability
            let clampedDT = max(0.001, min(0.1, deltaTime))  // 10ms to 100ms range

            // Integrate a held stick once per scene frame. Moving both ends of
            // the spring preserves other input without adding coast on release.
            let moving = dynamics.viewMovement != .centered
            if moving {
                let delta = dynamics.viewMovement.sceneDelta(back: dynamics.viewBack,
                                                            detailScale: dynamics.targetDetailScale,
                                                            deltaTime: clampedDT)
                authored.geometry.position += delta
                dynamics.targetPosition += delta
                if playback.isAnimationPlaying { playback.viewTravel += delta }
            }

            // ═══════════════════════════════════════════════════════════════════════════
            // INFINITE ZOOM. Each radial repeat cycle magnifies by its scale
            // factor. Metal stores log(factor) in p1. Wrapping p2 preserves
            // the octave index plus phase, including Spiral Repeat's turn.
            // ═══════════════════════════════════════════════════════════════════════════
            if authored.motion.infiniteZoomEnabled && !playback.isAnimationPlaying && dynamics.animationActivityFactor > 0.0001 {
                let logStep = authored.motion.infiniteZoomRate * clampedDT * dynamics.animationActivityFactor
                if let slot = renderedRepeatZoomSlot {
                    let stack = packedSpaceWarpStackLocked()
                    if _spaceWarpPacker.packedSlotMap[slot]?.index == 0, stack.ops.0.p1 > 0 {
                        let phase = dynamics.repeatZoomPhase + Double(logStep) / Double(stack.ops.0.p1)
                        dynamics.repeatZoomPhase = phase - floor(phase)
                    }
                } else {
                    dynamics.autoZoomScale = max(Self.infiniteZoomMinScale,
                                             min(Self.infiniteZoomMaxScale, dynamics.targetDetailScale * exp(logStep)))
                }
            }

            // Scene-transition override: ease toward the new target over the
            // configured duration instead of the default snappy smoothing.
            let stActive = dynamics.sceneTransitionActive
            // smoothDamp reaches ~95% of the distance in ~2× its smoothTime, so
            // halve the requested duration to make the perceived settle time match.
            let effSmoothTime = stActive ? max(0.05, _sceneTransitionDuration * 0.5) : smoothTime
            let effMaxSpeed = stActive ? Float(1e9) : maxSpeed
            let effMaxPositionSpeed = stActive ? Float(1e9) : maxPositionSpeed
            // Rotation/scale (grab) smoothing tracks gesture-smoothing but is clamped to
            // a minimum rate so direct-manipulation grab never feels frozen at high smoothing.
            let minGrabRate: Float = 10.0  // floor on the exponential rate (≈0.1s settle)
            let rotRate: Float = stActive ? (2.0 / effSmoothTime) : max(2.0 / max(effSmoothTime, 0.001), minGrabRate)
            
            // ═══════════════════════════════════════════════════════════════════════════
            // ANIMATION OFFSET DECAY: When animation is playing and no gesture is
            // active, tween manual offsets back to zero so the animation reasserts
            // as the source of truth. This prevents "sticky" gesture perturbations
            // that cause flickering when the user stops touching.
            // ═══════════════════════════════════════════════════════════════════════════
            if playback.isAnimationPlaying && !dynamics.isGeometryGestureActive && !dynamics.isViewRotating && !_isMenuInteractionActive {
                let decayRate: Float = 1.0 - exp(-6.0 * clampedDT)  // ~6Hz half-life
                playback.manualOffsetMinDistance   *= (1.0 - decayRate)
                playback.manualOffsetFoldingLimit  *= (1.0 - decayRate)
                playback.manualOffsetSphereRadius  *= (1.0 - decayRate)
                playback.manualOffsetFractalScale  *= (1.0 - decayRate)
                playback.manualOffsetPosition      *= (1.0 - decayRate)
                if !moving { playback.viewTravel *= (1.0 - decayRate) }
                playback.manualOffsetGlowIntensity *= (1.0 - decayRate)
                playback.manualOffsetBloomStrength *= (1.0 - decayRate)
                playback.manualOffsetFogIntensity  *= (1.0 - decayRate)
                playback.manualOffsetSaturation    *= (1.0 - decayRate)
                playback.manualOffsetHueSpeed      *= (1.0 - decayRate)
                playback.manualOffsetDetailScale   *= (1.0 - decayRate)
                // Rotation override is a quaternion: ease it back toward identity via slerp.
                playback.manualRotationOffset = simd_slerp(playback.manualRotationOffset, simd_quatf(ix: 0, iy: 0, iz: 0, r: 1), decayRate)
                for index in 0..<16 {
                    playback.manualOffsetFormulaParams[index] *= (1.0 - decayRate)
                    if abs(playback.manualOffsetFormulaParams[index]) < 1e-5 {
                        playback.manualOffsetFormulaParams[index] = 0
                    }
                }
                // Snap to zero when negligible to avoid micro-drift
                if abs(playback.manualOffsetMinDistance)  < 1e-5 { playback.manualOffsetMinDistance = 0 }
                if abs(playback.manualOffsetFoldingLimit) < 1e-5 { playback.manualOffsetFoldingLimit = 0 }
                if abs(playback.manualOffsetSphereRadius) < 1e-5 { playback.manualOffsetSphereRadius = 0 }
                if abs(playback.manualOffsetFractalScale) < 1e-5 { playback.manualOffsetFractalScale = 0 }
                if simd_length_squared(playback.manualOffsetPosition) < 1e-10 { playback.manualOffsetPosition = .zero }
                if simd_length_squared(playback.viewTravel) < 1e-10 { playback.viewTravel = .zero }
                if abs(playback.manualOffsetGlowIntensity) < 1e-5 { playback.manualOffsetGlowIntensity = 0 }
                if abs(playback.manualOffsetBloomStrength) < 1e-5 { playback.manualOffsetBloomStrength = 0 }
                if abs(playback.manualOffsetFogIntensity) < 1e-5 { playback.manualOffsetFogIntensity = 0 }
                if abs(playback.manualOffsetSaturation) < 1e-5 { playback.manualOffsetSaturation = 0 }
                if abs(playback.manualOffsetHueSpeed) < 1e-5 { playback.manualOffsetHueSpeed = 0 }
                if abs(playback.manualOffsetDetailScale) < 1e-5 { playback.manualOffsetDetailScale = 0 }
                // Snap the rotation override to identity once its angle is negligible.
                if abs(playback.manualRotationOffset.real) > 0.999999 { playback.manualRotationOffset = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1) }
                _rebuildFormulaParamsFromAnimationState_locked()
            }

            // ═══════════════════════════════════════════════════════════════════════════
            // Bound geometry uses the same spring targets for every formula.
            if !playback.isAnimationPlaying {
                dynamics.syncBoundGeometryTargets(authored.geometry.formulaParams, bindings: geometryBindingsLocked)
            }

            // ═══════════════════════════════════════════════════════════════════════════
            // GMT-FRACTALS PATTERN: Convergence Lock
            // Like VirtualSpace.updateSmoothing which skips computation when distSq < 1e-21,
            // skip the expensive smoothDamp calls when all parameters have converged AND
            // all velocities are near zero. This saves ~7 smoothDamp calls per frame at 90Hz
            // (630 calls/sec) when the fractal is sitting still.
            // ═══════════════════════════════════════════════════════════════════════════
            let convergenceThreshold: Float = 1e-6
            let velocityThreshold: Float = 1e-5
            let distSqMinDist = (authored.geometry.minDistance - dynamics.targetMinDistance) * (authored.geometry.minDistance - dynamics.targetMinDistance)
            let distSqFold = (authored.geometry.foldingLimit - dynamics.targetFoldingLimit) * (authored.geometry.foldingLimit - dynamics.targetFoldingLimit)
            let distSqSphere = (authored.geometry.sphereRadius - dynamics.targetSphereRadius) * (authored.geometry.sphereRadius - dynamics.targetSphereRadius)
            let distSqScale = (authored.geometry.fractalScale - dynamics.targetFractalScale) * (authored.geometry.fractalScale - dynamics.targetFractalScale)
            let posDiff = authored.geometry.position - dynamics.targetPosition
            let distSqPos = posDiff.x * posDiff.x + posDiff.y * posDiff.y + posDiff.z * posDiff.z
            let totalDistSq = distSqMinDist + distSqFold + distSqSphere + distSqScale + distSqPos
            let totalVelSq = dynamics.velocityMinDistance * dynamics.velocityMinDistance +
                             dynamics.velocityFoldingLimit * dynamics.velocityFoldingLimit +
                             dynamics.velocitySphereRadius * dynamics.velocitySphereRadius +
                             dynamics.velocityFractalScale * dynamics.velocityFractalScale +
                             simd_dot(dynamics.velocityPosition, dynamics.velocityPosition)
            
            let isConverged = totalDistSq < convergenceThreshold && totalVelSq < velocityThreshold
            
            if isConverged {
                // Transition (if any) has settled — release the override.
                // Snap to exact targets and zero velocities to prevent micro-drift
                authored.geometry.minDistance = dynamics.targetMinDistance
                authored.geometry.foldingLimit = dynamics.targetFoldingLimit
                authored.geometry.sphereRadius = dynamics.targetSphereRadius
                authored.geometry.fractalScale = dynamics.targetFractalScale
                authored.geometry.position = dynamics.targetPosition
                authored.geometry.worldRotation = dynamics.targetWorldRotation
                authored.geometry.detailScale = dynamics.targetDetailScale
                dynamics.velocityMinDistance = 0.0
                dynamics.velocityFoldingLimit = 0.0
                dynamics.velocitySphereRadius = 0.0
                dynamics.velocityFractalScale = 0.0
                dynamics.velocityPosition = .zero
                
                // Still update geometry state machine when converged
                if !dynamics.isGeometryGestureActive && dynamics.geometryState != .stable {
                    dynamics.geometryState = .stable
                    dynamics.geometryStableFrameCount = 0
                } else if dynamics.geometryState == .stable {
                    dynamics.geometryStableFrameCount += 1
                }
                // Step multiplier stays high when converged (already settled).
                // The march loops now run Keinert overstep-failure detection, so
                // over-relaxation is hit-identical to 1.0 — 1.4 is safe everywhere.
                let targetStepMultiplier: Float = device.quality.overRelaxationMax
                dynamics.stepMultiplier += (targetStepMultiplier - dynamics.stepMultiplier) * 0.1
            } else {
            
            // Check for NaN/Inf in targets before interpolating
            if dynamics.targetMinDistance.isNaN || dynamics.targetMinDistance.isInfinite {
                print("⚠️ ANOMALY: targetMinDistance is \(dynamics.targetMinDistance), resetting to 0.8")
                dynamics.targetMinDistance = 0.8
                dynamics.velocityMinDistance = 0.0
            }
            if dynamics.targetFoldingLimit.isNaN || dynamics.targetFoldingLimit.isInfinite {
                print("⚠️ ANOMALY: targetFoldingLimit is \(dynamics.targetFoldingLimit), resetting to 1.0")
                dynamics.targetFoldingLimit = 1.0
                dynamics.velocityFoldingLimit = 0.0
            }
            if dynamics.targetSphereRadius.isNaN || dynamics.targetSphereRadius.isInfinite {
                print("⚠️ ANOMALY: targetSphereRadius is \(dynamics.targetSphereRadius), resetting to 0.5")
                dynamics.targetSphereRadius = 0.5
                dynamics.velocitySphereRadius = 0.0
            }
            if dynamics.targetFractalScale.isNaN || dynamics.targetFractalScale.isInfinite {
                print("⚠️ ANOMALY: targetFractalScale is \(dynamics.targetFractalScale), resetting to 2.8")
                dynamics.targetFractalScale = 2.8
                dynamics.velocityFractalScale = 0.0
            }
            if dynamics.targetPosition.x.isNaN || dynamics.targetPosition.y.isNaN || dynamics.targetPosition.z.isNaN {
                print("⚠️ ANOMALY: targetPosition contains NaN, resetting to zero")
                dynamics.targetPosition = .zero
                dynamics.velocityPosition = .zero
            }
            
            // Apply smooth damp to each parameter
            authored.geometry.minDistance = smoothDamp(
                current: authored.geometry.minDistance,
                target: dynamics.targetMinDistance,
                velocity: &dynamics.velocityMinDistance,
                smoothTime: effSmoothTime,
                maxSpeed: effMaxSpeed,
                deltaTime: clampedDT
            )
            
            authored.geometry.foldingLimit = smoothDamp(
                current: authored.geometry.foldingLimit,
                target: dynamics.targetFoldingLimit,
                velocity: &dynamics.velocityFoldingLimit,
                smoothTime: effSmoothTime,
                maxSpeed: effMaxSpeed,
                deltaTime: clampedDT
            )
            
            authored.geometry.sphereRadius = smoothDamp(
                current: authored.geometry.sphereRadius,
                target: dynamics.targetSphereRadius,
                velocity: &dynamics.velocitySphereRadius,
                smoothTime: effSmoothTime,
                maxSpeed: effMaxSpeed,
                deltaTime: clampedDT
            )
            
            authored.geometry.fractalScale = smoothDamp(
                current: authored.geometry.fractalScale,
                target: dynamics.targetFractalScale,
                velocity: &dynamics.velocityFractalScale,
                smoothTime: effSmoothTime,
                maxSpeed: effMaxSpeed,
                deltaTime: clampedDT
            )
            
            // Smooth damp position (each component separately)
            authored.geometry.position.x = smoothDamp(
                current: authored.geometry.position.x,
                target: dynamics.targetPosition.x,
                velocity: &dynamics.velocityPosition.x,
                smoothTime: effSmoothTime,
                maxSpeed: effMaxPositionSpeed,
                deltaTime: clampedDT
            )
            authored.geometry.position.y = smoothDamp(
                current: authored.geometry.position.y,
                target: dynamics.targetPosition.y,
                velocity: &dynamics.velocityPosition.y,
                smoothTime: effSmoothTime,
                maxSpeed: effMaxPositionSpeed,
                deltaTime: clampedDT
            )
            authored.geometry.position.z = smoothDamp(
                current: authored.geometry.position.z,
                target: dynamics.targetPosition.z,
                velocity: &dynamics.velocityPosition.z,
                smoothTime: effSmoothTime,
                maxSpeed: effMaxPositionSpeed,
                deltaTime: clampedDT
            )
            
            // Smooth interpolation for world rotation (slerp) and grab scale (exp lerp)
            let rotLerpT = 1.0 - exp(-rotRate * clampedDT)  // Same speed as main smoothing
            authored.geometry.worldRotation = simd_slerp(authored.geometry.worldRotation, dynamics.targetWorldRotation, rotLerpT)
            // Re-normalize only when drift exceeds threshold (saves sqrt per frame)
            let rotLenSq = simd_length_squared(authored.geometry.worldRotation.vector)
            if abs(rotLenSq - 1.0) > 1e-4 {
                authored.geometry.worldRotation = authored.geometry.worldRotation.normalized
            }
            
            let scaleRatio = dynamics.targetDetailScale / max(authored.geometry.detailScale, 1e-6)
            let logRatio = log(max(scaleRatio, 1e-6))
            authored.geometry.detailScale *= exp(logRatio * rotLerpT)  // Exponential lerp for multiplicative scale
            
            // Clamp current values to sane ranges as a safety net
            // These MUST cover the full gesture/slider ranges (including negatives
            // for inverted effects) otherwise gestures and UI appear to "stop working"
            // at the clamp boundary.
            // Standard ranges:  minDist -2…8, fold -5…20, sphere -3…4
            // Extended ranges:  minDist -5…15, fold -10…30, sphere -5…8
            authored.geometry.minDistance = max(-5.0, min(15.0, authored.geometry.minDistance))
            authored.geometry.foldingLimit = max(-10.0, min(30.0, authored.geometry.foldingLimit))
            authored.geometry.sphereRadius = max(-5.0, min(8.0, authored.geometry.sphereRadius))
            authored.geometry.fractalScale = ControlCatalog.fractalScale.clamp(authored.geometry.fractalScale)
            
            // Clamp position to prevent drifting to infinity
            let maxPos = Self.positionLimit(detailScale: authored.geometry.detailScale)
            authored.geometry.position.x = max(-maxPos, min(maxPos, authored.geometry.position.x))
            authored.geometry.position.y = max(-maxPos, min(maxPos, authored.geometry.position.y))
            authored.geometry.position.z = max(-maxPos, min(maxPos, authored.geometry.position.z))
            
            // ═══════════════════════════════════════════════════════════════════════════
            // GEOMETRY STABILITY STATE MACHINE UPDATE
            // Check if geometry-affecting parameters have settled (interpolation complete)
            // ═══════════════════════════════════════════════════════════════════════════
            let minDistSettled = abs(authored.geometry.minDistance - dynamics.targetMinDistance) < geometrySettleThreshold
            let foldSettled = abs(authored.geometry.foldingLimit - dynamics.targetFoldingLimit) < geometrySettleThreshold
            let sphereSettled = abs(authored.geometry.sphereRadius - dynamics.targetSphereRadius) < geometrySettleThreshold
            let scaleSettled = abs(authored.geometry.fractalScale - dynamics.targetFractalScale) < geometrySettleThreshold
            let allGeometrySettled = minDistSettled && foldSettled && sphereSettled && scaleSettled

            // Geometry stability is independent of camera convergence. Canonicalize
            // settled values here so exact consumers
            // do not see endless sub-threshold float drift while the camera is still
            // easing toward its own target.
            if allGeometrySettled && !dynamics.isGeometryGestureActive {
                authored.geometry.minDistance = dynamics.targetMinDistance
                authored.geometry.foldingLimit = dynamics.targetFoldingLimit
                authored.geometry.sphereRadius = dynamics.targetSphereRadius
                authored.geometry.fractalScale = dynamics.targetFractalScale
                dynamics.velocityMinDistance = 0.0
                dynamics.velocityFoldingLimit = 0.0
                dynamics.velocitySphereRadius = 0.0
                dynamics.velocityFractalScale = 0.0
            }
            
            switch dynamics.geometryState {
            case .dynamic:
                // Stay dynamic while gesture is active
                if !dynamics.isGeometryGestureActive {
                    dynamics.geometryState = .settling
                    dynamics.geometryStableFrameCount = 0
                }
                
            case .settling:
                // Transition to stable once interpolation completes
                if dynamics.isGeometryGestureActive {
                    dynamics.geometryState = .dynamic
                    dynamics.geometryStableFrameCount = 0
                } else if allGeometrySettled {
                    dynamics.geometryState = .stable
                    dynamics.geometryStableFrameCount = 0
                    #if DEBUG
                    print("🎯 GEOMETRY: Transition to STABLE (parameters settled)")
                    #endif
                }
                
            case .stable:
                // Break out of stable if gesture starts or parameters drift
                if dynamics.isGeometryGestureActive {
                    dynamics.geometryState = .dynamic
                    dynamics.geometryStableFrameCount = 0
                    #if DEBUG
                    print("🎯 GEOMETRY: Transition to DYNAMIC (gesture started)")
                    #endif
                } else if allGeometrySettled {
                    dynamics.geometryStableFrameCount += 1
                } else {
                    // Parameters changed externally (e.g., slider)
                    dynamics.geometryState = .settling
                    dynamics.geometryStableFrameCount = 0
                }
            }
            
            // ═══════════════════════════════════════════════════════════════════════════
            // GMT-FRACTALS: ADAPTIVE STEP MULTIPLIER
            // Over-relaxation factor adjusts based on geometry stability:
            // - Parameters changing: 1.2
            // - Parameters settled: 1.4
            // The march loops run Keinert overstep-failure detection (retreat +
            // conservative fallback when unbounding spheres stop overlapping), so
            // over-relaxation can never skip a surface that 1.0 would hit — the
            // multiplier is purely a speed knob now, safe even during interaction.
            // Uses allGeometrySettled directly instead of dynamics.isGeometryGestureActive,
            // which may not be wired to all gesture sources.
            // ═══════════════════════════════════════════════════════════════════════════
            let targetStepMultiplier: Float = allGeometrySettled ? device.quality.overRelaxationMax
                                                                  : max(1.0, device.quality.overRelaxationMax - 0.2)
            // Smooth transition to avoid popping
            dynamics.stepMultiplier += (targetStepMultiplier - dynamics.stepMultiplier) * 0.1
            
            } // end convergence lock else
    }
    
    /// When animation stops/pauses, bake manual offsets into targets and clear offsets.
    /// Also zeroes spring velocities to prevent overshoot/ringing.
    func commitAnimationOffsetsToTargets() {
        withLock {
            dynamics.targetMinDistance = authored.geometry.minDistance
            dynamics.targetFoldingLimit = authored.geometry.foldingLimit
            dynamics.targetSphereRadius = authored.geometry.sphereRadius
            dynamics.targetFractalScale = authored.geometry.fractalScale
            // Retain the visible value through both aliases; otherwise the next
            // non-playing smoothing pass would restore a stale formula target.
            if let bindings = geometryBindingsLocked {
                writeBoundGeometryParamLocked(bindings.minDistance, authored.geometry.minDistance)
                writeBoundGeometryParamLocked(bindings.foldingLimit, authored.geometry.foldingLimit)
                writeBoundGeometryParamLocked(bindings.sphereRadius, authored.geometry.sphereRadius)
                writeBoundGeometryParamLocked(bindings.fractalScale, authored.geometry.fractalScale)
            }
            dynamics.targetPosition = authored.geometry.position
            // Bake the live (already overridden) rotation/zoom into the targets so the
            // grab override survives when playback stops, then clear the overrides.
            dynamics.targetWorldRotation = authored.geometry.worldRotation
            dynamics.targetDetailScale = authored.geometry.detailScale
            playback.animationBaseWorldRotation = authored.geometry.worldRotation
            playback.animationBaseDetailScale = authored.geometry.detailScale
            playback.manualRotationOffset = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)
            playback.manualOffsetDetailScale = 0.0
            playback.manualOffsetMinDistance = 0.0
            playback.manualOffsetFoldingLimit = 0.0
            playback.manualOffsetSphereRadius = 0.0
            playback.manualOffsetFractalScale = 0.0
            playback.manualOffsetPosition = .zero
            playback.viewTravel = .zero
            playback.manualOffsetGlowIntensity = 0.0
            playback.manualOffsetBloomStrength = 0.0
            playback.manualOffsetFogIntensity = 0.0
            playback.manualOffsetSaturation = 0.0
            playback.manualOffsetHueSpeed = 0.0
            playback.manualOffsetFormulaParams = Array(repeating: 0.0, count: 16)
            // Drop any leftover music modulation so it doesn't bake a frozen offset into
            // the baked targets; the dispatcher re-centers music around the user value
            // once playback stops.
            _clearAudioPlaybackOffsets_locked()
            playback.sceneDrivesGlow = false
            playback.sceneDrivesBloom = false
            playback.sceneDrivesFog = false
            playback.sceneDrivesSaturation = false
            playback.sceneDrivesHueSpeed = false
            _syncAnimationBaseFormulaParamsFromCurrent_locked()
            playback.animatedFormulaCount = 0
            playback.shaderKeyframeChannels = []
            // Zero spring velocities so interpolation doesn't overshoot
            dynamics.velocityMinDistance = 0.0
            dynamics.velocityFoldingLimit = 0.0
            dynamics.velocitySphereRadius = 0.0
            dynamics.velocityFractalScale = 0.0
            dynamics.velocityPosition = .zero
        }
    }

    /// Clear gesture/user offsets that are applied on top of animation base values.
    /// Used by animation playback reset so scene-driven values fully take over.
    func clearAnimationManualOffsets() {
        withLock {
            playback.manualOffsetMinDistance = 0.0
            playback.manualOffsetFoldingLimit = 0.0
            playback.manualOffsetSphereRadius = 0.0
            playback.manualOffsetFractalScale = 0.0
            playback.manualOffsetPosition = .zero
            playback.viewTravel = .zero
            playback.manualOffsetGlowIntensity = 0.0
            playback.manualOffsetBloomStrength = 0.0
            playback.manualOffsetFogIntensity = 0.0
            playback.manualOffsetSaturation = 0.0
            playback.manualOffsetHueSpeed = 0.0
            playback.manualRotationOffset = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)
            playback.manualOffsetDetailScale = 0.0
            playback.manualOffsetFormulaParams = Array(repeating: 0.0, count: 16)
            _rebuildFormulaParamsFromAnimationState_locked()
            dynamics.velocityMinDistance = 0.0
            dynamics.velocityFoldingLimit = 0.0
            dynamics.velocitySphereRadius = 0.0
            dynamics.velocityFractalScale = 0.0
            dynamics.velocityPosition = .zero
        }
    }

    /// Set all targets at once (for preset loading)
    /// Non-finite input is rejected (previous target kept): callers feed this
    /// from files and animation keyframes — a NaN/Inf target
    /// poisons the smooth-damp pipeline session-wide.
    func setTargets(minDistance: Float, foldingLimit: Float, sphereRadius: Float, position: SIMD3<Float>) {
        withLock {
            if minDistance.isFinite { dynamics.targetMinDistance = minDistance }
            if foldingLimit.isFinite { dynamics.targetFoldingLimit = foldingLimit }
            if sphereRadius.isFinite { dynamics.targetSphereRadius = sphereRadius }
            if position.x.isFinite, position.y.isFinite, position.z.isFinite {
                dynamics.targetPosition = position
            }
        }
    }
    
    /// Apply grab-gesture state with lightweight one-pole lerp smoothing.
    /// Much faster than the full smooth-damp pipeline but takes the edge off
    /// hand-tracking jitter. Uses an adaptive rate: slower for tiny movements
    /// (dead-zone on noise), faster for clear intentional motion.
    func applyDetailState(position: SIMD3<Float>, worldRotation: simd_quatf, detailScale: Float, responsiveness: Float = 0.75) {
        withLock { _applyDetailState_locked(position: position, worldRotation: worldRotation, detailScale: detailScale, responsiveness: responsiveness) }
    }

    private func _applyDetailState_locked(position: SIMD3<Float>, worldRotation: simd_quatf, detailScale: Float, responsiveness: Float) {
            // Adaptive lerp: base 0.30 (smoother), ramp up to 0.55 for large motions.
            // This damps hand-tracking micro-jitter while keeping big gestures snappy.
            let positionDelta = simd_length(position - authored.geometry.position)
            let scaleDelta = abs(log(max(detailScale, 1e-6)) - log(max(authored.geometry.detailScale, 1e-6)))
            let motionMag = positionDelta + scaleDelta * 0.5  // rough combined metric
            let tBase: Float = 0.30
            let tMax:  Float = 0.55
            let rampStart: Float = 0.001   // below this → mostly noise
            let rampEnd:   Float = 0.02    // above this → full response
            let rampT = simd_clamp((motionMag - rampStart) / (rampEnd - rampStart), 0, 1)
            let baseT = tBase + (tMax - tBase) * rampT
            let responsivenessClamped = simd_clamp(responsiveness, 0.0, 1.0)
            let t = simd_clamp(baseT * (0.5 + 0.5 * responsivenessClamped), 0.0, 1.0)
            
            // Position: lerp current toward new value, keep target = raw input
            authored.geometry.position = authored.geometry.position + (position - authored.geometry.position) * t
            dynamics.targetPosition = authored.geometry.position  // keep in sync so smooth-damp doesn't fight us
            dynamics.velocityPosition = .zero
            
            // Rotation: slerp current toward new value
            authored.geometry.worldRotation = simd_slerp(authored.geometry.worldRotation, worldRotation, t)
            let keyRotLenSq = simd_length_squared(authored.geometry.worldRotation.vector)
            if abs(keyRotLenSq - 1.0) > 1e-4 {
                authored.geometry.worldRotation = authored.geometry.worldRotation.normalized
            }
            dynamics.targetWorldRotation = authored.geometry.worldRotation
            
            // Scale: exponential lerp (so doubling and halving feel symmetric)
            let logCurrent = log(max(authored.geometry.detailScale, 1e-6))
            let logTarget = log(max(detailScale, 1e-6))
            authored.geometry.detailScale = exp(logCurrent + (logTarget - logCurrent) * t)
            dynamics.targetDetailScale = authored.geometry.detailScale
    }
    
    /// Reset detail transform to identity (worldRotation = identity, detailScale = 1)
    func resetDetailTransform() {
        withLock {
            dynamics.repeatZoomPhase = 0
            let identity = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)
            authored.geometry.worldRotation = identity
            dynamics.targetWorldRotation = identity
            authored.geometry.detailScale = 1.0
            dynamics.targetDetailScale = 1.0
            // Also clear the animation override so a stale grab rotation/zoom can't
            // re-apply on the next applyKeyframe during playback (the "Detail" reset
            // button calls this directly without going through clearAnimationManualOffsets).
            playback.animationBaseWorldRotation = identity
            playback.manualRotationOffset = identity
            playback.animationBaseDetailScale = 1.0
            playback.manualOffsetDetailScale = 0.0
        }
    }

    /// Put the eye exactly on one of the shape's own axes: square the rotation
    /// to the nearest axis-aligned orientation and slide the shape sideways
    /// until its origin is dead ahead. Depth and zoom stay as they are, so a
    /// view from inside the shape stays inside it.
    @discardableResult
    func centerView() -> simd_quatf {
        withLock {
            dynamics.sceneTransitionActive = false
            // The renderer adds the rail translation after the authored
            // position, so the eye the shape is centred on excludes it.
            let eye = _orbitCameraPosition - linearRailPositionLocked(from: .zero)
            let rotation = SceneDeviceFraming.nearestAxisAlignedRotation(authored.geometry.worldRotation)
            var position = authored.geometry.position
            position.x = eye.x
            position.y = eye.y

            authored.geometry.position = position
            dynamics.targetPosition = position
            dynamics.velocityPosition = .zero
            authored.geometry.worldRotation = rotation
            dynamics.targetWorldRotation = rotation
            if playback.isAnimationPlaying {
                // The next batch rebuilds the pose from the keyframe base plus
                // these offsets.
                playback.viewTravel = position - playback.animationBasePosition
                playback.manualOffsetPosition = .zero
                playback.manualRotationOffset = (rotation * playback.animationBaseWorldRotation.inverse).normalized
            }
            return rotation
        }
    }

    // (Rotation auto-snap removed — grab rotation now engages immediately with no snap-on-release.)

    // ═══════════════════════════════════════════════════════════════════════════
    // MARK: - Domain-Level Persistence Helpers
    // Replace 30+ scattered UserDefaults.standard.set(...) calls with
    // one persist call per domain. Each saves the entire config struct as JSON.
    // ═══════════════════════════════════════════════════════════════════════════

    /// Persist the audio-reactive config (throttled — continuous sliders may fire rapidly).
    private func persistAudioReactive() {
        guard !persistenceIsSuppressed else { return }
        SettingsPersistence.saveDebounced(audioReactiveConfig, domain: .audioReactive)
    }

    /// Persist the gesture config (called after binding/threshold/sensitivity changes).
    private func persistGesture() {
        guard !persistenceIsSuppressed else { return }
        SettingsPersistence.saveDebounced(gestureConfig, domain: .gesture)
    }

    /// Persist the display config (throttled like the other domains — the Float
    /// subscript fires per slider tick; lifecycle flushes still write it promptly).
    private func persistDisplay() {
        guard !persistenceIsSuppressed else { return }
        SettingsPersistence.saveDebounced(displayConfig, domain: .display)
    }

    /// Persist the color config (throttled — sliders/gradients may fire at 90fps).
    private func persistColor() {
        guard !persistenceIsSuppressed else { return }
        SettingsPersistence.saveDebounced(colorConfig, domain: .color)
    }

    /// Benchmark-harness only: pin every CPU-side animation accumulator to a fixed
    /// value so measurements and PNG regression captures are phase-deterministic
    /// across runs (the phases integrate ∫speed·dt, so they otherwise land at
    /// run-dependent values and identical builds render different geometry).
    /// Never called in normal use.
    func benchFreezeAnimationPhases() {
        withLock {
            dynamics.repeatZoomPhase = 0
            dynamics.colorAnimTime = 5.0
            dynamics.lightAnimTime = 5.0
            dynamics.huePhase = 1.0
            dynamics.pulsePhase = 1.0
            dynamics.fogHuePhase = 1.0
            dynamics.gradientPhase = 0.25
            dynamics.polarRotationAccum = 0.0
            dynamics.juliaDriftAccum = 0.0
            dynamics.colorSchemeAutoTimer = 0.0
            // Stop the auto color-scheme cycler and finish any in-flight
            // transition: the cycler advances on a wall-clock interval, which
            // lands at run-dependent points → a capture mid-lerp (or one cycle
            // ahead) diffs as "different" between identical builds. Disabling is
            // transient — backing var only, never persisted.
            authored.color.colorSchemeAutoTransition = false
            _colorScheme = authored.color.colorScheme
            dynamics.colorSchemeTransitionProgress = 1.0
        }
    }

    /// Start a newly loaded authored scene from a deterministic animation phase
    /// instead of inheriting clocks/accumulators from the previous scene.
    func resetSceneAnimationPhases() {
        withLock {
            dynamics.repeatZoomPhase = 0
            dynamics.colorAnimTime = 0
            dynamics.lightAnimTime = 0
            dynamics.huePhase = 0
            dynamics.pulsePhase = 0
            dynamics.fogHuePhase = 0
            dynamics.gradientPhase = 0
            dynamics.polarRotationAccum = 0
            dynamics.juliaDriftAccum = 0
            dynamics.colorSchemeAutoTimer = 0
        }
    }

    /// Persist the quality config (throttled — foveation slider may fire rapidly).
    private func persistQuality() {
        guard !persistenceIsSuppressed else { return }
        SettingsPersistence.saveDebounced(qualityConfig, domain: .quality)
    }

    /// Persist the lighting config (throttled — effect intensity sliders may fire rapidly).
    /// Scalar validation belongs to the canonical control spec. Color Mix's
    /// direct setter intentionally remains raw; its input pipeline clamps it.
    private static let colorScalarSpecs: [WritableKeyPath<ColorConfig, Float> & Sendable: ControlSpec] = [
        \.colorIterations: ControlCatalog.colorIterations,
        \.colorSchemeContrast: ControlCatalog.colorSchemeContrast,
        \.colorSchemeGamma: ControlCatalog.colorSchemeGamma,
        \.colorSchemeVibrance: ControlCatalog.colorSchemeVibrance,
        \.lightingSoftness: ControlCatalog.lightingSoftness,
        \.cellShadingLevels: ControlCatalog.cellShadingLevels,
        \.aoStrength: ControlCatalog.aoStrength,
        \.tonemapStrength: ControlCatalog.tonemapStrength,
        \.vignetteStrength: ControlCatalog.vignetteStrength,
        \.colorSchemeCurve: ControlCatalog.colorSchemeCurve,
        \.colorSchemeShadows: ControlCatalog.colorSchemeShadows,
        \.colorSchemeHighlights: ControlCatalog.colorSchemeHighlights,
    ]

    subscript(dynamicMember keyPath: WritableKeyPath<ColorConfig, Float> & Sendable) -> Float {
        get { withLock { authored.color[keyPath: keyPath] } }
        set {
            withLock { authored.color[keyPath: keyPath] = Self.colorScalarSpecs[keyPath]?.clamp(newValue) ?? newValue }
            persistColor()
        }
    }

    subscript(dynamicMember keyPath: WritableKeyPath<ColorConfig, Bool> & Sendable) -> Bool {
        get { withLock { authored.color[keyPath: keyPath] } }
        set {
            withLock { authored.color[keyPath: keyPath] = newValue }
            persistColor()
        }
    }

    subscript(dynamicMember keyPath: WritableKeyPath<QualityConfig, Bool> & Sendable) -> Bool {
        get { withLock { qualityValues[keyPath: keyPath] } }
        set {
            withLock { qualityValues[keyPath: keyPath] = newValue }
            persistQuality()
        }
    }

    subscript(dynamicMember keyPath: WritableKeyPath<DisplayConfig, Bool> & Sendable) -> Bool {
        get { withLock { displayValues[keyPath: keyPath] } }
        set {
            withLock { displayValues[keyPath: keyPath] = newValue }
            persistDisplay()
        }
    }

    private static let qualityScalarSpecs: [WritableKeyPath<QualityConfig, Float> & Sendable: ControlSpec] = [
        \.coneMarchStrength: ControlCatalog.coneMarchStrength,
        \.hitDistance: ControlCatalog.hitDistance,
        \.overRelaxationMax: ControlCatalog.overRelaxationMax,
        \.boundingShapeRadius: ControlCatalog.boundingShapeRadius,
        \.boundingShapeShadowDepth: ControlCatalog.boundingShapeShadowDepth,
        \.boundSpaceWidth: ControlCatalog.boundSpaceWidth,
        \.boundSpaceDepth: ControlCatalog.boundSpaceDepth,
        \.boundSpaceHeight: ControlCatalog.boundSpaceHeight,
        \.boundAmbientStrength: ControlCatalog.boundAmbientStrength,
    ]

    subscript(dynamicMember keyPath: WritableKeyPath<QualityConfig, Float> & Sendable) -> Float {
        get { withLock { qualityValues[keyPath: keyPath] } }
        set {
            withLock { qualityValues[keyPath: keyPath] = Self.qualityScalarSpecs[keyPath]?.clamp(newValue) ?? newValue }
            persistQuality()
        }
    }

    private static let displayScalarSpecs: [WritableKeyPath<DisplayConfig, Float> & Sendable: ControlSpec] = [
        \.sphericalInversionRadius: ControlCatalog.sphericalInversionRadius,
        \.sphereProjectionBlend: ControlCatalog.sphereProjectionBlend,
        \.sphereProjectionRadius: ControlCatalog.sphereProjectionRadius,
        \.platformRadius: ControlCatalog.platformRadius,
    ]

    subscript(dynamicMember keyPath: WritableKeyPath<DisplayConfig, Float> & Sendable) -> Float {
        get { withLock { displayValues[keyPath: keyPath] } }
        set {
            withLock { displayValues[keyPath: keyPath] = Self.displayScalarSpecs[keyPath]?.clamp(newValue) ?? newValue }
            persistDisplay()
        }
    }

    /// Ordinary effect fields share their domain's edit policy. Explicit
    /// properties retain specialized normalization, preset, or shader behavior.
    subscript<Value>(dynamicMember keyPath: WritableKeyPath<LightingConfig, Value> & Sendable) -> Value {
        get { withLock { authored.lighting[keyPath: keyPath] } }
        set {
            withLock {
                authored.lighting[keyPath: keyPath] = newValue
                authored.lighting.lightingPreset = .custom
            }
            persistLighting()
        }
    }

    private func persistLighting() {
        guard !persistenceIsSuppressed else { return }
        SettingsPersistence.saveDebounced(lightingConfig, domain: .lighting)
    }

    /// Persist the safety bubble config (throttled — radius/shape sliders).
    private func persistSafetyBubble() {
        guard !persistenceIsSuppressed else { return }
        SettingsPersistence.saveDebounced(safetyBubbleConfig, domain: .safetyBubble)
    }

    /// Persist the hand attraction config (throttled — radius/strength sliders).
    private func persistHandAttraction() {
        guard !persistenceIsSuppressed else { return }
        SettingsPersistence.saveDebounced(handAttractionConfig, domain: .handAttraction)
    }

    // ═══════════════════════════════════════════════════════════════════════════
    // MARK: - Domain Config Struct Accessors
    // Domain values are the backing storage. Accessors retain validation and
    // scene side effects; transient evaluation state remains outside the values.
    // ═══════════════════════════════════════════════════════════════════════════

    /// Scene loads select the formula and geometry together. The control panel
    /// must see the same pair, even while the next formula is being prepared.
    var geometryForControls: (GeometryConfig, EmbeddedFormula?) {
        withLock { (authored.geometry, selectedFormula) }
    }

    var geometryConfig: GeometryConfig {
        get { withLock { authored.geometry } }
        set {
            var value = newValue
            value.scenePrimitives = Array(value.scenePrimitives.prefix(ScenePrimitive.maximumCount))
            value.primitiveRepeats = Array(value.primitiveRepeats.prefix(PrimitiveRepeat.maximumCount))
            withLock { authored.geometry = value }
        }
    }

    var qualityConfig: QualityConfig {
        get { withLock { qualityValues } }
        set {
            var value = newValue
            value.clamp()
            value.resolutionScale = ControlCatalog.resolutionScale.clamp(value.resolutionScale)
            value.renderQuality = QualityConfig.clampedVisionRenderQuality(value.renderQuality)
            value.visionUpscaleScale = QualityConfig.nearestVisionUpscaleScaleOption(value.visionUpscaleScale)
            // Restoring legacy config must not resurrect retired rendering paths.
            value.tileSize = 0
            value.distanceLODStrength = 0
            value.coneMarchStrength = ControlCatalog.coneMarchStrength.clamp(value.coneMarchStrength)
            value.hitDistance = ControlCatalog.hitDistance.clamp(value.hitDistance)
            value.overRelaxationMax = max(1.0, min(1.6, value.overRelaxationMax))
            value.boundingShapeRadius = ControlCatalog.boundingShapeRadius.clamp(value.boundingShapeRadius)
            value.boundingShapeType = max(0.0, min(SafetyBubbleShapePreset.maxStoredValue, value.boundingShapeType))
            withLock {
                qualityValues = value
                _fractalIterations = value.baseFractalIterations
                _maxRaySteps = value.baseMaxRaySteps
            }
        }
    }

    var colorConfig: ColorConfig {
        get { withLock { authored.color } }
        set {
            var value = newValue
            value.clamp()
            value.colorIterations = ControlCatalog.colorIterations.clamp(value.colorIterations)
            value.cellShadingLevels = ControlCatalog.cellShadingLevels.clamp(value.cellShadingLevels)
            value.aoStrength = ControlCatalog.aoStrength.clamp(value.aoStrength)
            value.tonemapStrength = ControlCatalog.tonemapStrength.clamp(value.tonemapStrength)
            value.vignetteStrength = ControlCatalog.vignetteStrength.clamp(value.vignetteStrength)
            withLock {
                if authored.color.colorScheme != value.colorScheme {
                    _colorScheme = authored.color.colorScheme
                    dynamics.colorSchemeTransitionProgress = 0.0
                }
                dynamics.paletteBeforeCycling = nil
                authored.color = value
            }
        }
    }

    var lightingConfig: LightingConfig {
        get { withLock { authored.lighting } }
        set {
            var normalized = newValue
            normalized.clamp()
            withLock { authored.lighting = normalized }
        }
    }

    var audioReactiveConfig: AudioReactiveConfig {
        get { withLock { authored.audioReactive } }
        set {
            var value = newValue
            value.clamp()
            withLock {
                value.musicReactiveMappings = Self.sanitizeMusicReactiveMappings(value.musicReactiveMappings)
                authored.audioReactive = value
                // Restoration ends temporary audition without changing enabled flags.
                _isolatedMusicReactiveMappingID = nil
                _recomputeFingerMappingFlag_locked()
            }
        }
    }

    var gestureConfig: GestureConfig {
        get { withLock { device.gestures } }
        set {
            // Activate the (previously dead) clamp() before restore (see qualityConfig).
            var newValue = newValue
            newValue.clamp()
            withLock { device.gestures = newValue }
        }
    }

    var safetyBubbleConfig: SafetyBubbleConfig {
        get { withLock { authored.safetyBubble } }
        set {
            var value = newValue
            value.clamp()
            value.radius = ControlCatalog.safetyBubbleRadius.clamp(value.radius)
            withLock { authored.safetyBubble = value }
        }
    }

    var handAttractionConfig: HandAttractionConfig {
        get { withLock { authored.handAttraction } }
        set {
            var newValue = newValue
            newValue.clamp()
            withLock { authored.handAttraction = newValue }
        }
    }

    var displayConfig: DisplayConfig {
        get { withLock { displayValues } }
        set {
            withLock {
                device.showMusicShortcuts = newValue.showMusicShortcuts
                authored.display.lightingPlay = newValue.lightingPlay
                spotlightBrightness = newValue.spotlightBrightness
                lightMotionSpeed = newValue.lightMotionSpeed
                authored.display.lights = newValue.lights.clamped
                simpleAmbientFill = newValue.simpleAmbientFill
                authored.display.lightingMode = newValue.lightingMode
                authored.display.surfaceEffect = newValue.surfaceEffect
                selectFormulaShader(selectedFormula)
                authored.display.sphericalInversionMode = newValue.sphericalInversionMode
                authored.display.sphericalInversionRadius = max(0.2, min(12.0, newValue.sphericalInversionRadius))
                authored.display.sphereProjectionEnabled = newValue.sphereProjectionEnabled
                authored.display.sphereProjectionBlend = max(0.0, min(1.0, newValue.sphereProjectionBlend))
                authored.display.sphereProjectionRadius = max(0.2, min(12.0, newValue.sphereProjectionRadius))
                authored.display.platformRadius = newValue.platformRadius.clamped(
                    to: ControlCatalog.platformRadius
                )
                authored.display.platformEnabled = newValue.platformEnabled
            }
        }
    }

}
