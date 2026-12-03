//
//  RenderSettingsSupportTypes.swift
//  Threshold
//
//  Types used by RenderSettings, moved out of RenderSettings.swift unchanged.
//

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
        perFingerTapEnabled: GestureDefaults.perFingerTapGestureEnabled,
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
    var manualRotationOffset: simd_quatf = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)  // identity = none
    var animationBaseFormulaParams: [Float] = {
        let defaults = FractalModelType.mandelbox.defaultFormulaParams()
        return (0..<16).map { FormulaCatalog.getParam(defaults, index: $0) }
    }()
    var manualOffsetFormulaParams: [Float] = Array(repeating: 0.0, count: 16)
    var audioOffsetFormulaParams: [Float] = Array(repeating: 0.0, count: 16)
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
    var colorAnimTime: Float = 0.0
    var lightAnimTime: Float = 0.0
    var huePhase: Float = 0.0
    var pulsePhase: Float = 0.0
    var fogHuePhase: Float = 0.0
    var gradientPhase: Float = 0.0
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
    var targetWorldRotation: simd_quatf = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)
    var targetDetailScale: Float = 1.0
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
}
