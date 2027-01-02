//
//  AppModel.swift
//  MetalProject
//
//  Created by MU on 18/11/24.
//

import SwiftUI
import ARKit
import CoreGraphics
import Synchronization

struct FormulaEditorSeed {
    let formula: EmbeddedFormula
    let activatesImmediately: Bool
}

/// High-frequency render metrics isolated from AppModel to avoid
/// broad observation invalidation on every FPS update.
@MainActor
@Observable
final class RenderMetrics {
    var fps: Double = 0
    var fpsIsRenderRate = false
    var fpsLabel: String { fpsIsRenderRate ? String(localized: "Render FPS") : String(localized: "FPS") }
    var fpsReadout: String { fps > 0 ? String(format: "%.0f", fps) : "—" }

    /// Rolling presentation-gap percentiles from CAMetalDrawable callbacks.
    /// These include CPU stalls, GPU overruns, and drawable starvation that a
    /// render-callback FPS average would hide.
    var frameGapP95Ms: Double = 0
    var frameGapP99Ms: Double = 0
    var maximumFrameGapMs: Double = 0
    var hitchCount: Int = 0

    /// Smoothed GPU time per frame in milliseconds (Mac fragment path). Unlike
    /// `fps`, which is quantized by vsync (60 → 30 → 20…), this is continuous, so
    /// it reveals whether an acceleration setting actually reduced GPU cost even
    /// when the frame rate is pinned to a refresh-rate step. 0 = not yet measured.
    var gpuFrameMs: Double = 0

    // In-headset render diagnostics, updated from the render loop only when a
    // value changes. Lets the user confirm the actual drawable resolution and
    // the runtime render quality the compositor granted (see
    // Renderer.publishRenderDiagnostics).
    var drawableWidth: Int = 0
    var drawableHeight: Int = 0
    var renderQuality: Float = 0      // current target, driven by the resolution slider
    /// Vision Pro Upscaling stop Auto Upscaling is using (0 while it is off).
    var upscaleScale: Float = 0
    var foveationEnabled: Bool = false
    var renderPath: String = "—"
    /// Active Mac presentation path. Updated only when the renderer switches
    /// between native rendering and a MetalFX scaler.
    var upscalerPath: String = "—"
    /// Whether frame interpolation is running, or why it stood down.
    var frameInterpolationStatus: FrameInterpolationStatus = .off
    /// Whether the edge anti-aliasing pass ran on that path (Mac/iOS).
    var smoothsEdges = false
    /// Path and edge pass together. Off and Edge AA share the Spatial scaler,
    /// so the path alone reads the same for both.
    var upscalerReadout: String {
        // ×2: a generated frame follows each rendered one.
        let path = upscalerPath.localizedDisplay + (frameInterpolationStatus == .active ? " ×2" : "")
        return smoothsEdges ? "\(path) + \(String(localized: "Edge AA"))" : path
    }

    /// Compute-path foveation rate-map decode dimensions (eye 0): physical texture
    /// size, rate-map screen size, and the per-eye viewport (size@origin), plus
    /// whether physical == drawable (the rateMapValid gate). Surfaced in-app so the
    /// decode that drives the compute ray reconstruction can be read on-device
    /// (console print() isn't visible untethered). "—" until a compute frame runs.
    var foveationDecode: String = "—"

    /// Measured average raymarch steps taken to converge, per converged (hit)
    /// pixel — the headline cost metric the Performance dashboard tunes against
    /// (config "Ray Steps" is only the *budget*; this is what actually happened).
    /// Read back from a GPU atomic counter at ~2 Hz while step profiling is on.
    /// 0 = not currently measuring (UI shows "—").
    var avgStepsPerPixel: Double = 0

    /// User toggle for live step profiling. Mirrored to
    /// `BenchmarkManager.shared.liveStepMeasurement`, which arms the in-kernel
    /// counter. Off by default because the per-ray atomics add GPU cost.
    var stepProfilingEnabled: Bool = false
}

/// High-frequency hand tracking UI state isolated from AppModel so that
/// ~15 Hz updates (gestureStatus, leftHandTracked, rightHandTracked) only
/// invalidate HandTrackingStatusView, not every AppModel observer.
@MainActor
@Observable
final class HandTrackingState {
    var gestureStatus: String = "Waiting for immersive space…"
    var leftHandTracked: Bool = false
    var rightHandTracked: Bool = false
}

enum ExternalFileImportPayload {
    case preset(FractalPreset)
    case animation(AnimationScene)
    /// A `.threshfx` that changes part of the current scene instead of opening
    /// one: a surface effect, atmosphere, filter or space warp. (A fractal
    /// `.threshfx` opens as a scene built around it, so it is a `.preset`.)
    case effect(EmbeddedFormula)
}

extension ExternalFileImportRequest {
    /// The effect a `.threshfx` request carries, whichever payload it rides in.
    /// Nil for scenes and animations, including ones that embed a formula.
    var importedEffect: EmbeddedFormula? {
        switch payload {
        case .effect(let formula): return formula
        case .preset(let preset):
            return ThresholdExportFormat(fileExtension: fileExtension)?.category == .formula
                ? preset.embeddedFormula : nil
        case .animation: return nil
        }
    }
}

/// Why an import that ran in the background did not land. Nothing was saved;
/// the open-file sheet comes back and shows the message.
struct ExternalImportFailure: Equatable {
    let requestID: UUID
    let message: String
}

struct ExternalFileImportRequest: Identifiable {
    let id = UUID()
    let fileName: String
    let fileExtension: String
    let payload: ExternalFileImportPayload
}

enum SceneNavigationDirection: Equatable {
    case previous
    case next
}

struct SceneNavigationFeedback: Identifiable, Equatable {
    let id: UUID
    let direction: SceneNavigationDirection
    let sceneName: String
}

struct ManualSceneNavigationRequest: Equatable {
    let id: UUID
    let direction: SceneNavigationDirection
}

struct ManualStaticSceneNavigationCursor: Equatable {
    let requestID: UUID
    let sceneID: UUID
}

@MainActor
@Observable
class AppModel {
    /// The sole support matrix consumed by shared navigation, controls, and
    /// input models. Native adapters are responsible for constructing it.
    nonisolated let platformProfile: PlatformProfile
    let navigationStore: NavigationStore
    // The dock and radial menu can outlive the panel that starts live-stat sync.
    // Keep one settings mirror per app, even when that panel is closed.
    @ObservationIgnored lazy var controlStateStore = ControlStateStore(renderSettings: renderSettings)
    let controlProjectionCache = ControlCatalogProjectionCache()
    let inputOwnershipStore = InputOwnershipStore()
    @ObservationIgnored lazy var controlAccessService = ControlAccessService(store: controlStateStore)
    let immersiveSpaceID = "ImmersiveSpace"
    let menuWindowID = "MenuWindow"
    #if os(visionOS)
    /// The one value of the menu's window group, so that opening the menu brings the open window forward.
    static let menuWindowValue = "Menu"
    /// The menu window that appeared last. Any other closes itself.
    var newestMenuWindow: UUID?
    #endif
    static let onboardingWindowID = "OnboardingWindow"
    static let fractalBrowserWindowID = "FractalBrowserWindow"
    static let animationEditorWindowID = "AnimationEditorWindow"
    static let controlsWindowID = "ControlsWindow"
    static let formulaEditorWindowID = "FormulaEditorWindow"

    /// User-authored `.threshfx` files in the store's Formulas/ folder.
    @ObservationIgnored lazy var formulaLibrary: FormulaLibraryStore = {
        let store = FormulaLibraryStore()
        store.onEntriesChanged = { [weak self] in self?.retryUnresolvedReferences() }
        return store
    }()
    /// What the open scene names that this device does not have: formulas or
    /// effects a managed scene references and neither the app nor the library
    /// holds. Empty for a scene that opened whole.
    var openSceneMissing: [FormulaReference] = []
    @ObservationIgnored var effectCatalogCache: EffectCatalogCache?
    /// Filesystem-derived folder/category snapshot of the active store. Drives
    /// folder-derived categories in the browse UI (see `LibraryIndex`).
    @ObservationIgnored lazy var library = LibraryStore()
    /// Formula handed to the editor window on open (nil = start a new one).
    /// One-shot payload consumed by Metal Studio when its window appears.
    /// Built-in formulas are opened for inspection first; an edit or explicit
    /// compile turns the draft into a custom formula without changing the
    /// rendered fractal merely because the Studio window was opened.
    var formulaEditorSeed: FormulaEditorSeed?

    /// Posted by AppModel when an external-file import needs the immersive
    /// space to be opened (e.g. a `.threshfx` was imported while the user
    /// was on the menu, and the renderer needs to come up to compile the
    /// custom MTLLibrary). The view that owns
    /// `@Environment(\.openImmersiveSpace)` observes this and calls it.
    /// The user-info dict carries an optional `presetID` (UUID string) so
    /// a view that's about to navigate elsewhere can dedupe.
    static let requestOpenImmersiveSpaceNotification = Notification.Name("AppModel.requestOpenImmersiveSpace")

    /// Latched auto-open request. The notification LISTENER lives inside the
    /// dismissible menu window (`ImmersiveSpaceAutoOpener`), so a request
    /// posted while the window is dismissed reached nothing — the space never
    /// auto-opened and the import timed out with a "queued" banner. The flag
    /// survives until a mounted opener drains it (at mount, or live).
    var isImmersiveSpaceAutoOpenRequested = false

    /// Queue an immersive-space auto-open: latch the request, remount the
    /// menu window when it was dismissed (re-mounting the opener listener),
    /// then post. Mount-time check drains a latched request even if the
    /// notification raced ahead of the view's `.task`.
    @MainActor
    func requestOpenImmersiveSpace() {
        isImmersiveSpaceAutoOpenRequested = true
        ensureWindowContentVisible()
        NotificationCenter.default.post(
            name: AppModel.requestOpenImmersiveSpaceNotification,
            object: nil
        )
    }

    /// Profiling/automation hook. When the process is launched with the
    /// `-ThresholdAutoOpenImmersive` argument — set ONLY in the Profile
    /// scheme's "Generate Optimization Profile" run — the
    /// `ImmersiveSpaceAutoOpener` brings the full immersive space up once on
    /// launch, so a PGO run exercises the GPU render path without a human
    /// tapping "Show Immersive Space" while wearing the headset. A normal Run
    /// never passes the flag, so the default windowed launch is unchanged.
    /// (The device still has to be worn for tracking — this only removes the
    /// manual tap once it's running.)
    static let autoOpenImmersiveOnLaunch: Bool =
        ProcessInfo.processInfo.arguments.contains("-ThresholdAutoOpenImmersive")

    static nonisolated(unsafe) var shared: AppModel?

    enum ImmersiveSpaceState {
        case closed
        case inTransition
        case open
    }

    enum RuntimeViewMode: String, Codable {
        case raymarch
    }

    private static let runtimeViewModeDefaultsKey = "AppModel.runtimeViewMode"
    private nonisolated static let immersionStyleDefaultsKey = "immersionStylePreference"

    var immersiveSpaceState = ImmersiveSpaceState.closed
    /// True while the controls are broken out into their own macOS window (via the
    /// "Detach" / "Merge" toggle). The main window's
    /// slide-over sidebar suppresses itself while this is set so the controls
    /// don't appear twice.
    var isControlsWindowOpen = false
    #if os(macOS)
    /// Transient presentation state for the macOS recording-view shortcut. This is
    /// deliberately separate from the persisted FPS preference so showing the
    /// interface again restores the user's previous HUD choice.
    var isViewportChromeHidden = false
    /// Desired controls-window state, updated synchronously before SwiftUI's
    /// asynchronous Window open/dismiss lifecycle begins.
    var isControlsWindowRequested = false
    private(set) var controlsWindowRequestGeneration: UInt = 0
    var shouldRestoreControlsWindowAfterRecording = false
    /// True while the main render window's root view is mounted. Recording mode
    /// is owned by that view (its H monitor, restore logic, and exit path all
    /// live there), so the detached controls window must not enter it — and
    /// must self-heal out of it — while no render viewport exists.
    var isRootRenderViewMounted = false
    #endif
    var rendererStartupWarmupComplete = false
    /// Identifies the viewport coordinator that currently owns the renderer
    /// handlers and `rendererStartupWarmupComplete`.
    ///
    /// A departing coordinator's teardown has to hop to the main actor, so it
    /// can land *after* a replacement view has already configured itself
    /// (SwiftUI rebuilds the Metal representable when the inspector, an editor,
    /// or a scene change re-parents it). Clearing unconditionally then stranded
    /// the new, live renderer with no handlers and the warm-up flag stuck
    /// false — the startup cover stays up over a viewport that renders and
    /// accepts nothing. Mirrors the visionOS `activeRenderLoopID` handshake in
    /// `AppModel+RendererActivation`.
    @ObservationIgnored var viewportCoordinatorID: ObjectIdentifier?
    /// True only while an Audio Reactivity mapping is being held in isolation.
    /// Presentation hosts use this transient flag to reveal the live renderer
    /// without changing the user's normal controls visibility.
    var isAudioReactivityIsolationPreviewActive = false
    /// Sanitize the persisted view mode. A stale value from an older build
    /// (the removed Buddhabrot mode) falls back to `.raymarch`.
    private static func restoredRuntimeViewMode() -> RuntimeViewMode {
        let raw = UserDefaults.standard.string(forKey: runtimeViewModeDefaultsKey)
        return RuntimeViewMode(rawValue: raw ?? "") ?? .raymarch
    }

    var runtimeViewMode: RuntimeViewMode = AppModel.restoredRuntimeViewMode() {
        didSet {
            runtimeViewModeForRenderer = runtimeViewMode
            if !SettingsPersistence.benchmarkHermetic {
                UserDefaults.standard.set(runtimeViewMode.rawValue, forKey: Self.runtimeViewModeDefaultsKey)
            }
        }
    }
    @ObservationIgnored nonisolated(unsafe) var runtimeViewModeForRenderer: RuntimeViewMode = .raymarch

    /// Immersive-space presentation style, shown to the user as the
    /// Passthrough switch (off = `.immersive`, on = `.mixed`).
    /// - `.immersive`: progressive style that starts fully immersed; the
    ///   Digital Crown continuously reduces it toward a window-sized aperture.
    /// - `.mixed`: no portal — the fractal floats in the real room and the
    ///   background is fully transparent (passthrough).
    enum ImmersionStylePreference: String, CaseIterable {
        case immersive
        case mixed

        /// Decodes persisted values. Everything but "mixed" — including the
        /// retired "window" mode and the legacy "full"/"progressive" styles —
        /// opens immersive.
        static func fromPersisted(_ raw: String?) -> ImmersionStylePreference {
            raw == ImmersionStylePreference.mixed.rawValue ? .mixed : .immersive
        }

        /// Scenes may opt into Mixed, but may not otherwise replace the user's
        /// selected presentation mode.
        static func resolvedForScene(
            userPreference: ImmersionStylePreference,
            isMixedScene: Bool
        ) -> ImmersionStylePreference {
            isMixedScene ? .mixed : userPreference
        }
    }

    /// Last mode chosen directly by the user. A Mixed-authored scene may
    /// temporarily override the effective style, but it must not replace this
    /// choice: the next ordinary scene returns to the user's mode.
    @ObservationIgnored private var userImmersionStylePreference: ImmersionStylePreference =
        .fromPersisted(UserDefaults.standard.string(forKey: immersionStyleDefaultsKey))

    var immersionStylePreference: ImmersionStylePreference =
        .fromPersisted(UserDefaults.standard.string(forKey: immersionStyleDefaultsKey)) {
        didSet {
            // A scene's explicit Mixed opt-in is a temporary presentation
            // override, not a new user default. Only a Passthrough switch change updates the
            // sticky session/launch preference.
            if !immersionChangeIsSceneDriven {
                userImmersionStylePreference = immersionStylePreference
                if !SettingsPersistence.benchmarkHermetic {
                    UserDefaults.standard.set(
                        immersionStylePreference.rawValue,
                        forKey: Self.immersionStyleDefaultsKey
                    )
                }
            }
            immersionStyleForRenderer = immersionStylePreference
            // Containment follows immersion. Entering Mixed resets to the safe,
            // pre-gated default — Bounded (bounding shape on) — so a
            // fractal doesn't dump unbounded into the room. Entering Immersive
            // means you're inside the fractal, so drop all containment. This only flips
            // on a manual style change — the user can re-pick a containment mode
            // afterward, and scene loads set these authoritatively themselves so
            // they suppress the coupling via immersionChangeIsSceneDriven.
            if oldValue != immersionStylePreference && !immersionChangeIsSceneDriven
                && !overridesSceneBounding {
                if immersionStylePreference != .immersive {
                    renderSettings.boundingSphereSkipEnabled = true
                    renderSettings.boundToSpaceEnabled = false
                } else {
                    renderSettings.boundingSphereSkipEnabled = false
                    renderSettings.boundToSpaceEnabled = false
                }
                controlStateStore.loadFromSettings()
            }
        }
    }

    /// Set when Passthrough is turned off while the space is open: the space
    /// then shows Immersive as `.full` (an open Mixed space does not switch to
    /// `.progressive`). Cleared when the space closes.
    var usesFullImmersionUntilRelaunch = false

    /// Bounding tab's "Override Scene" switch. Off: each scene load applies the
    /// scene's authored bounding (and a Passthrough change resets it to the
    /// safe default). On: the user's current bounding setup is held across
    /// scene loads and Passthrough changes.
    var overridesSceneBounding: Bool =
        UserDefaults.standard.bool(forKey: overridesSceneBoundingDefaultsKey) {
        didSet {
            UserDefaults.standard.set(overridesSceneBounding, forKey: Self.overridesSceneBoundingDefaultsKey)
        }
    }
    nonisolated static let overridesSceneBoundingDefaultsKey = "overridesSceneBounding"

    /// True while a scene load is applying its explicit Mixed override (or
    /// returning from one to the user's sticky preference), so didSet doesn't
    /// persist it or clobber the containment fields applied by the scene.
    @ObservationIgnored private var immersionChangeIsSceneDriven = false

    /// Applies the only presentation override a scene is allowed to carry.
    /// Ordinary scenes preserve/restore the user's last explicit Passthrough choice;
    /// scenes marked Mixed temporarily request passthrough presentation.
    func applySceneImmersionPreference(isMixedScene: Bool) {
        let resolvedStyle = ImmersionStylePreference.resolvedForScene(
            userPreference: userImmersionStylePreference,
            isMixedScene: isMixedScene
        )
        guard immersionStylePreference != resolvedStyle else { return }

        immersionChangeIsSceneDriven = true
        defer { immersionChangeIsSceneDriven = false }
        immersionStylePreference = resolvedStyle
    }

    /// Mirror of `immersionStylePreference` readable from the render loop off
    /// the MainActor (same pattern as runtimeViewModeForRenderer).
    @ObservationIgnored nonisolated(unsafe) var immersionStyleForRenderer: ImmersionStylePreference =
        .fromPersisted(UserDefaults.standard.string(forKey: immersionStyleDefaultsKey))

    // App activity state (used to avoid submitting GPU work while backgrounded)
    // @ObservationIgnored + nonisolated(unsafe) allows cross-thread access without @Observable macro interference
    @ObservationIgnored nonisolated(unsafe) var isAppActive: Bool = true

    /// Isolated container for high-frequency render metrics.
    /// Reading renderMetrics.fps only invalidates views that subscribe to RenderMetrics,
    /// not all AppModel observers.
    let renderMetrics = RenderMetrics()

    /// Isolated container for high-frequency hand tracking UI state.
    /// Reading handTrackingState.gestureStatus only invalidates views that subscribe
    /// to HandTrackingState, not all AppModel observers.
    let handTrackingState = HandTrackingState()

    /// Whether the renderer is currently using a specialized (compiled) pipeline vs generic fallback
    @ObservationIgnored nonisolated(unsafe) var isUsingSpecializedPipeline: Bool = false

    /// Written by whichever engine drew the last frame, outside observation. Every shader indicator shows it.
    @ObservationIgnored nonisolated(unsafe) var shaderStatus = ShaderStatus()

    /// Presses of an effect's Bake button. The render loop bakes the values
    /// it is drawing when this changes, without waiting for them to settle.
    nonisolated let shaderBakeRequests = Atomic<UInt64>(0)
    nonisolated func requestShaderBake() { shaderBakeRequests.add(1, ordering: .relaxed) }
    
    nonisolated let renderSettings = RenderSettings()
    nonisolated let parameterPipeline = ParameterPipeline()
    nonisolated let sceneFrameEvaluator = SceneFrameEvaluator()
    nonisolated let animationTransport = AnimationTransport()


    // Microphone FFT backend. `AudioHub` owns source selection and publishes
    // the coherent render-facing snapshot; this remains available during the
    // migration for the microphone capture adapter.
    let audioAnalyzer = AudioAnalyzer()

    // Apple Music integration for music visualizer
    let appleMusicManager = AppleMusicManager()
    
    // Unified music service (wraps Apple Music)
    let musicService: MusicService

    /// Central audio composition root. It owns a dedicated analyzer per PCM
    /// capture source, media-feature fallback policy, and the immutable
    /// snapshot read by every renderer.
    nonisolated let audioHub: AudioHub
    
    // Hand tracking state
    var handTrackingEnabled: Bool = {
        let key = "handTrackingEnabled"
        guard UserDefaults.standard.object(forKey: key) != nil else { return true }
        return UserDefaults.standard.bool(forKey: key)
    }() {
        didSet {
            handTrackingEnabledForRenderer = handTrackingEnabled
            UserDefaults.standard.set(handTrackingEnabled, forKey: "handTrackingEnabled")
            if !handTrackingEnabled {
                leftHandTracked = false
                rightHandTracked = false
                syncGestureProcessor()
            }
        }
    }
    /// Cross-thread mirror of `handTrackingEnabled` for the render loop's
    /// hand-tracking path (`RendererFrameLoopHelpers`). The writer is MainActor
    /// (init + the `handTrackingEnabled` didSet); the reader is the render
    /// thread. Relaxed ordering is sufficient: a one-frame-stale toggle only
    /// delays gesture routing by a frame. Replaces the former unguarded
    /// `nonisolated(unsafe)` field (tech debt #6, sharpest site).
    @ObservationIgnored private let handTrackingEnabledForRendererValue = Atomic<Bool>(true)

    /// Mirror of `handTrackingEnabled` readable from the render loop off the
    /// MainActor. Writes are MainActor-only; the load/store pair makes the
    /// cross-thread read race-free instead of relying on `nonisolated(unsafe)`.
    /// `nonisolated` is what makes the render-thread read legal — the atomic
    /// backing is what makes it sound.
    nonisolated var handTrackingEnabledForRenderer: Bool {
        get { handTrackingEnabledForRendererValue.load(ordering: .relaxed) }
        set { handTrackingEnabledForRendererValue.store(newValue, ordering: .relaxed) }
    }
    /// Forwarding accessors for hand tracking UI state.
    /// Reads/writes route to the isolated `handTrackingState` container so that
    /// high-frequency updates don't invalidate all AppModel observers.
    var leftHandTracked: Bool {
        get { handTrackingState.leftHandTracked }
        set { handTrackingState.leftHandTracked = newValue }
    }
    var rightHandTracked: Bool {
        get { handTrackingState.rightHandTracked }
        set { handTrackingState.rightHandTracked = newValue }
    }
    var gestureStatus: String {
        get { handTrackingState.gestureStatus }
        set { handTrackingState.gestureStatus = newValue }
    }
    
    /// Whether the hand tracking ARKit provider is actively running.
    /// Only written by the render loop, never read by SwiftUI views — skip observation.
    @ObservationIgnored var handTrackingRunning: Bool = false

    
    // Gesture controller for mapping hand gestures to parameters
    nonisolated let gestureProcessor: GestureProcessor

    // Preset management
    let presetManager = PresetManager()
    var libraryLoadingStatus: LibraryLoadingStatus? {
        presetManager.loadingStatus ?? animationManager?.loadingStatus
    }
    /// Drives the on-device performance sweep that writes the per-build perf log.
    let perfSweepRunner = PerfSweepRunner()
    /// Receives OS-delivered MetricKit payloads without adding work to the
    /// render loop. The payloads stay bounded and local until a user chooses to
    /// share a performance report.
    let metricKitPerformanceReporter = MetricKitPerformanceReporter()

    // Error reporting for transient banners
    let errorReporter = ErrorReporter()

    var pendingExternalImport: ExternalFileImportRequest?
    /// Why `pendingExternalImport` failed when it was last tried, for its sheet.
    var externalImportFailure: ExternalImportFailure?
    /// The confirmed import still compiling. Its sheet closed when Import was
    /// chosen; the viewport's compile status shows it and can cancel it.
    @ObservationIgnored var backgroundExternalImport: ExternalFileImportRequest?
    @ObservationIgnored var externalEffectImportTask: Task<Void, Never>?
    /// Non-nil while an externally opened Threshold file is being read and
    /// decoded. External scenes can be large enough that synchronous parsing
    /// looks like an application hang, so ContentView presents a progress
    /// overlay while AppModel performs that work off the main actor.
    var externalImportLoadingFileName: String?
    @ObservationIgnored var externalImportDecodeTask: Task<Void, Never>?
    @ObservationIgnored var externalImportDecodeGeneration: UInt64 = 0
    @ObservationIgnored var externalPreviewRestorePreset: FractalPreset?
    @ObservationIgnored var externalPreviewRestoreShader: SceneShaderBinding?
    @ObservationIgnored var externalPreviewRestoreScene: AnimationScene?
    @ObservationIgnored var externalPreviewRestoreEmbeddedFormula: EmbeddedFormula?
    @ObservationIgnored var externalPreviewCapturedScene = false
    @ObservationIgnored var externalPreviewCapturedEmbeddedFormula = false
    @ObservationIgnored var activeExternalPreviewID: UUID?
    /// An externally opened file the user chose to Preview. The import sheet is
    /// dismissed so the fractal can be explored directly, and the scene switcher
    /// panel pins a preview card for it as the active scene; that card's context
    /// menu commits (`commitExternalPreview`) or discards
    /// (`discardExternalPreview`) the preview. Cleared by `clearExternalPreview`.
    var externalPreviewSession: ExternalFileImportRequest?

    // Animation/Scene playback manager
    var animationManager: AnimationManager?
    /// Finds walks between scenes. Kept here, so that a search goes on while another page is open.
    @ObservationIgnored lazy var sceneWalker = SceneWalker(app: self)
    
    /// Feature gate for the planted spatial radial menu. Disabled for now —
    /// the direct-hand interaction still needs on-device tuning — so menu
    /// gestures route to the conventional controls window on every platform.
    /// The renderer skips installing the spatial presentation handlers when
    /// false, and every gesture entry point already falls back to the window
    /// path when those handlers are nil. Flip to re-enable.
    static let spatialRadialMenuEnabled = false

    // Menu window visibility acknowledged by the window scene lifecycle.
    // Gesture requests do not mutate this optimistically because openWindow and
    // dismissWindow provide no success result.
    var isMenuWindowVisible: Bool = true
    var isSpatialMenuVisible: Bool = false
    var isMenuInteractionActive: Bool = false
    /// Monotonic token shared by the MainActor presentation edge and Renderer.
    /// It makes rapid open/close/open requests last-writer-wins even though the
    /// renderer calls cross an actor boundary.
    @ObservationIgnored var spatialMenuPresentationGeneration: UInt64 = 0
    /// Also drives the scene browser's selection when navigation happens elsewhere.
    private(set) var activeResetPreset: FractalPreset?

    // Pending scene edits (AppModel+PendingSceneEdits.swift).
    /// Edits to library scenes not yet saved to their files.
    let pendingSceneEdits = PendingSceneEdits()
    /// The library scene on screen whose edits are tracked; nil when none is.
    @ObservationIgnored var editingScene: EditingSceneContext?
    /// Tests set this to stand in for a scene being in Edit Mode or not.
    @ObservationIgnored var keepsSceneEditsOverride: Bool?
    /// Whether changes to scenes outside Edit Mode are kept too, as the Mac
    /// does. Tests set it to stand in for either kind of device.
    @ObservationIgnored var keepsSceneEditsInBackground = SceneEditMode.keepsEditsInBackground
    /// The scene in Edit Mode, remembered across launches. Its changes are
    /// kept until saved or discarded. Every other scene opens as saved, unless
    /// changes are kept in the background.
    var sceneEditModeID: UUID? = SceneEditMode.storedSceneID() {
        didSet { SceneEditMode.store(sceneEditModeID) }
    }
    /// The saved version of an open scene explicitly discarded during quit.
    @ObservationIgnored var discardedSceneAtQuit: FractalPreset?
    /// The scene `loadStaticScene` is reopening with its kept edits.
    @ObservationIgnored var pendingSceneRestore: PendingSceneRestore?
    /// The library version of the scene `loadStaticScene` is opening.
    @ObservationIgnored var sceneOpeningSource: FractalPreset?
    @ObservationIgnored var pendingSceneEditsBackupTask: Task<Void, Never>?
    @ObservationIgnored var pendingSceneEditsObserver: NSObjectProtocol?
    /// The tracked scene when an external preview started, for Cancel.
    @ObservationIgnored var externalPreviewEditingScene: EditingSceneContext?
    /// Shows the list of scenes with unsaved edits.
    var isSceneEditsReviewPresented = false
    /// How many mounted views can present that list.
    @ObservationIgnored var sceneEditsReviewHosts = 0
    /// Edit Mode: leaving an edited scene asks
    /// to save it. Set while that question is showing (AppModel+SceneEditPreview.swift).
    var sceneLeavePrompt: SceneLeavePrompt?
    /// The scene edits shown side by side with their saved state, outside the review list.
    var sceneEditPreview: SceneEditPreviewRequest?
    /// True while the live view shows an edited scene's saved state for comparison.
    /// Edits are not captured meanwhile, so the comparison never becomes an edit.
    var isShowingSceneEditOriginal = false

    @ObservationIgnored private let menuWindowRetoggleGuardInterval: CFTimeInterval = 0.45
    @ObservationIgnored private var lastMenuWindowOpenedAt: CFTimeInterval = 0

    @ObservationIgnored private var isMenuHovering: Bool = false
    @ObservationIgnored private var menuAdjustmentDepth: Int = 0
    
    // Screenshot capture (set by Renderer)
    var captureScreenshotHandler: (() async -> Data?)?

    @ObservationIgnored var activeRenderLoopTask: Task<Void, Never>?
    @ObservationIgnored var activeRenderLoopID: UUID?
    @ObservationIgnored var activeLayerRendererIdentity: ObjectIdentifier?
    @ObservationIgnored nonisolated(unsafe) private var storageWatcherObservers: [NSObjectProtocol] = []

    // Render-loop lifecycle (begin/registration, active-task set/cancel,
    // renderer-handler clearing) lives in AppModel+RendererActivation.swift.

    // Pipeline preparation handler (set by Renderer)
    // Called when a preset is about to be loaded to ensure the pipeline is ready
    var preparePipelineHandler: ((FractalPreset) async -> Void)?
    
    // Pipeline preparation for specific iteration/ray step values (set by Renderer)
    // Called when sliders change to pre-compile the needed pipeline
    var preparePipelineForValuesHandler: ((Int, Int) async -> Void)?

    // Embedded-formula activation handler (set by Renderer).
    // When non-nil, AppModel can ask the renderer to compile + install a custom
    // MTLLibrary for a `.threshfx` formula. Pass `nil` to detach.
    @ObservationIgnored var standardShaderTask: Task<Void, Never>?
    /// The Standard Engine's shader for the scene is on its way (see AppModel+StandardShader). Read by the render loop.
    @ObservationIgnored nonisolated(unsafe) var awaitsStandardShader = false
    /// It did not compile, and is not tried again for this scene.
    @ObservationIgnored nonisolated(unsafe) var lacksStandardShaderForGood = false
    var prepareSurfaceEffectHandler: ((EmbeddedFormula?, SurfaceEffectConfig) async throws -> Void)?
    var activateEmbeddedFormulaHandler: ((EmbeddedFormula?) async throws -> Void)? {
        didSet {
            guard let handler = activateEmbeddedFormulaHandler else { return }
            let generation = embeddedFormulaActivationGeneration
            let formula = activeEmbeddedFormula
            let rendererFormula = formula?.isBundledConstructionPrimitive == true ? nil : formula
            let queuedPreset = pendingPresetForActivation
            let queuedSurface = queuedPreset?.resolvedSurfaceEffect ?? renderSettings.surfaceEffect
            let opensNow = rendererFormula != nil && opensWithoutStandardShader(rendererFormula, queuedSurface)
            let autoCompileStatusID = UUID()
            if !opensNow, let startupFormula = rendererFormula {
                // The startup re-activation of the restored formula also
                // compiles for tens of seconds on a fresh session — show it.
                customFormulaCompileStatus = .init(
                    id: autoCompileStatusID,
                    stage: .formula(name: startupFormula.name)
                )
            }
            Task { @MainActor in
                guard generation == embeddedFormulaActivationGeneration else { return }
                // Cleared here (inside the detached task) rather than at
                // didSet scope exit: the status must outlive this synchronous
                // body for the whole duration of the compile.
                defer { if customFormulaCompileStatus?.id == autoCompileStatusID { customFormulaCompileStatus = nil } }
                do {
                    if opensNow { compileStandardShaderLater(rendererFormula, queuedSurface) } else { try await handler(rendererFormula) }
                    guard generation == embeddedFormulaActivationGeneration else { return }
                    // If a preset was queued behind a deferred activation,
                    // apply it now. This is the late-binding path that
                    // handles imports that happened *before* the user
                    // entered the immersive space: the queued Task in
                    // `queuePresetApplyAfterFormulaActivation` may have
                    // already timed out, but the renderer's startup
                    // triggered this didSet, so the formula is now compiled
                    // and we can apply the preset.
                    if let queued = queuedPreset,
                       pendingPresetForActivation?.id == queued.id,
                       queued.embeddedFormula?.shortIdentityHash == formula?.shortIdentityHash {
                        let navigationRequest = pendingPresetSceneNavigationRequest
                        pendingPresetForActivation = nil
                        pendingPresetSceneNavigationRequest = nil
                        await applyLoadedScene(
                            queued,
                            options: pendingPresetLoadOptions,
                            manualSceneNavigationRequest: navigationRequest
                        )
                    }
                    // Same late-binding drain for a queued animation scene.
                    if let queuedScene = pendingSceneApplyAfterActivation,
                       queuedScene.formulaHash == formula?.shortHash {
                        pendingSceneApplyAfterActivation = nil
                        queuedScene.apply()
                    }
                } catch is CancellationError {
                    // Superseded by a newer activation: the winner owns the
                    // slot; tearing the registration down here would destroy
                    // its install and kill its self-heal.
                } catch {
                    guard generation == embeddedFormulaActivationGeneration else { return }
                    self.errorReporter.report(.preset(.importFailed(
                        String(localized: "Failed to compile custom shader: \(error.localizedDescription)")
                    )))
                    // Uninstall only when the failing formula is still active.
                    if activeEmbeddedFormulaHash == formula?.shortHash {
                        self.uninstallEmbeddedFormula()
                    }
                    self.pendingPresetForActivation = nil
                    self.pendingPresetSceneNavigationRequest = nil
                }
            }
        }
    }

    /// Full payload for the formula currently installed in the renderer.
    /// Stored so preview cancellation and save/export paths can restore the
    /// previous custom formula rather than only its hash.
    @ObservationIgnored var activeEmbeddedFormula: EmbeddedFormula?
    @ObservationIgnored var embeddedFormulaActivationGeneration: UInt64 = 0

    /// Embedded-formula PREWARM handler (set by Renderer / ViewportRenderer).
    /// Compiles a `.threshfx` formula's MTLLibrary into the renderer's compiler
    /// cache WITHOUT installing it as the active library. Used by the Custom
    /// Scenes browse tab so a scene's ~10–40 s first compile runs while the
    /// user is still browsing instead of after the tap. Pass-through: the
    /// activation handler remains the sole owner of what is installed.
    @ObservationIgnored var warmCustomFormulaLibraryHandler: ((EmbeddedFormula) async throws -> Void)?

    /// Set while a custom formula, surface or atmosphere is compiling into the
    /// scene's MTLLibrary. The scene-load path blocks on that compile (tens of
    /// seconds on current Apple Silicon for the ~400 KB synthesized source),
    /// and without this state the tap appears dead. Shown in the viewport by
    /// `ShaderCompileStatusView`.
    struct CustomFormulaCompileStatus: Equatable {
        let id: UUID
        let stage: ShaderCompileStage
        /// Stops waiting for the compile, which then ends as a
        /// `CancellationError`. Nil where the scene on screen depends on it.
        var cancel: (@MainActor () -> Void)?

        static func == (a: Self, b: Self) -> Bool { a.id == b.id && a.stage == b.stage }
    }
    var customFormulaCompileStatus: CustomFormulaCompileStatus?

    /// Whether the work `shaderCompileStage` reports can be cancelled.
    var canCancelShaderCompile: Bool {
        rendererStartupWarmupComplete && customFormulaCompileStatus?.cancel != nil
    }

    /// Runs `compile` as the compile the viewport shows, with a cancel button.
    /// Cancelled, it throws `CancellationError` even if the compile itself
    /// went on to finish or fail: Metal cannot be stopped midway, so its
    /// result is dropped.
    func runCancellableCompile<T: Sendable>(
        _ stage: ShaderCompileStage, _ compile: @escaping @MainActor () async throws -> T
    ) async throws -> T {
        let task = Task { @MainActor in
            try Task.checkCancellation()
            return try await compile()
        }
        let id = UUID()
        customFormulaCompileStatus = .init(id: id, stage: stage, cancel: { task.cancel() })
        defer { if customFormulaCompileStatus?.id == id { customFormulaCompileStatus = nil } }
        let result = await withTaskCancellationHandler { await task.result } onCancel: { task.cancel() }
        if task.isCancelled { throw CancellationError() }
        return try result.get()
    }

    /// The compile status's cancel button: the scene stays as it is, and an
    /// import that was compiling saves nothing.
    func cancelShaderCompile() {
        guard canCancelShaderCompile, let status = customFormulaCompileStatus else { return }
        customFormulaCompileStatus = nil
        status.cancel?()
        if isCompilingEffectSelection { cancelEffectSelection() }
        externalEffectImportTask?.cancel()
        externalEffectImportTask = nil
        backgroundExternalImport = nil
    }

    /// The shader work that the picture waits for.
    var shaderCompileStage: ShaderCompileStage? {
        if !rendererStartupWarmupComplete { return .preparing }
        if let stage = customFormulaCompileStatus?.stage { return stage }
        let status = shaderStatus
        return status.level == .compiling && status.isBuilding ? .scene : nil
    }

    /// A surface or atmosphere picked in the controls. The model owns it, so
    /// the compile finishes when the panel that started it closes.
    struct EffectSelection {
        let id = UUID()
        let kind: EffectKind
        /// Why it failed; nil while it compiles.
        var failure: String?
    }
    var effectSelection: EffectSelection?
    @ObservationIgnored var effectSelectionTask: Task<Void, Never>?

    /// The formula currently installed in the renderer (if any). Used to avoid
    /// redundant recompilation when the same formula is referenced multiple times
    /// across previews/imports.
    @ObservationIgnored var activeEmbeddedFormulaHash: String?

    /// Preset that was queued behind a deferred formula activation (e.g. a
    /// `.threshfx` imported before the user entered the immersive space).
    /// Set by `loadStaticScene` when the install is `.deferred`, and
    /// consumed by the `activateEmbeddedFormulaHandler.didSet` once the
    /// renderer has compiled the formula. Cleared on success, on failure,
    /// and on every successful direct (non-deferred) load.
    @ObservationIgnored var pendingPresetForActivation: FractalPreset?
    @ObservationIgnored var pendingPresetSceneNavigationRequest: ManualSceneNavigationRequest?
    /// Apply-time load options for `pendingPresetForActivation`. Only the options
    /// that change how the scene is applied (preview, draft scope) are kept; the
    /// one-shot side effects (library save, sheet close) ran when it was queued.
    @ObservationIgnored var pendingPresetLoadOptions: StaticSceneLoadOptions = []

    /// The deferred-import poll task started by
    /// `queuePresetApplyAfterFormulaActivation`. Stored so a newer import or a
    /// cancel can stop it: an abandoned poll would otherwise keep running to
    /// its 10 s deadline (double-compile against the newer import and post a
    /// bogus "Custom scene is queued…" banner after the user cancelled).
    @ObservationIgnored var pendingPresetActivationTask: Task<Void, Never>?
    /// Bumped each time a new deferred-import poll starts or the pending slot
    /// is cleared; the poll re-checks it so a superseded/cancelled import
    /// never applies its captured preset.
    @ObservationIgnored var pendingPresetActivationGeneration: UInt64 = 0

    /// Animation-scene counterpart of `pendingPresetForActivation`: an external
    /// `.threshanim`/`.threshanimv` whose embedded formula couldn't activate in
    /// time (renderer not up). The apply closure runs from the activation
    /// handler's didSet once the formula is compiled, so the scene loads when
    /// the user eventually enters the immersive space instead of being
    /// silently dropped after the activation wait times out.
    @ObservationIgnored var pendingSceneApplyAfterActivation: (formulaHash: String, apply: @MainActor () -> Void)?

    /// Prevents an older asynchronous scene load from applying after a newer
    /// selection, which is especially easy to trigger in the iPad scene list.
    @ObservationIgnored var staticSceneLoadTask: Task<Void, Never>?
    @ObservationIgnored var staticSceneLoadGeneration: UInt64 = 0

    /// Latest successfully applied manual scene step, observed by the desktop
    /// scene-information overlay.
    var sceneNavigationFeedback: SceneNavigationFeedback?
    @ObservationIgnored var activeManualSceneNavigationRequest: ManualSceneNavigationRequest?
    @ObservationIgnored var manualStaticSceneNavigationCursor: ManualStaticSceneNavigationCursor?

    /// Queue an animation-scene apply behind formula activation and nudge the
    /// immersive space open (same UX as the queued-preset path).
    func queueSceneApplyAfterFormulaActivation(formulaHash: String, apply: @escaping @MainActor () -> Void) {
        // If the activation handler is already bound, the handler's didSet has
        // already fired and will NOT fire again — a closure stored now would
        // never drain. This happens on the narrow path where the renderer came
        // up (handler bound) but the formula activation threw during the wait.
        // Apply immediately instead of queuing into a slot nothing will read.
        if activateEmbeddedFormulaHandler != nil {
            apply()
            return
        }
        pendingSceneApplyAfterActivation = (formulaHash, apply)
        if immersiveSpaceState != .open {
            requestOpenImmersiveSpace()
        }
    }
    
    /// Prepare the shader pipeline for specific iteration and ray step values
    /// Call this when slider values change to avoid compilation hitches
    func preparePipeline(iterations: Int, raySteps: Int) {
        Task {
            await preparePipelineForValuesHandler?(iterations, raySteps)
        }
    }
    
    // Force shader/pipeline recompile (set by the live renderer — the visionOS
    // `Renderer` actor or the macOS/iOS `ViewportRenderer`). Clears the
    // specialized pipeline caches and recompiles the active custom `.threshfx`
    // library from source. Returns a short status summary for the UI.
    var forceShaderRecompileHandler: (() async -> String)?

    /// Force a full shader/pipeline recompile (debug). Drops cached pipeline
    /// states so they rebuild fresh, and recompiles any active custom formula
    /// from source. Returns a human-readable summary of what happened.
    func forceShaderRecompile() async -> String {
        await forceShaderRecompileHandler?() ?? String(localized: "No renderer is active.")
    }
    
    var parameterOperationDebugTrace: Bool = false {
        didSet {
            parameterPipeline.setDebugTraceEnabled(parameterOperationDebugTrace)
            Task { await gestureProcessor.setDebugTraceEnabled(parameterOperationDebugTrace) }
        }
    }
    
    init(platformProfile: PlatformProfile = .current) {
        self.platformProfile = platformProfile
        self.navigationStore = NavigationStore(profile: platformProfile)
        self.gestureProcessor = GestureProcessor(
            renderSettings: renderSettings,
            parameterPipeline: parameterPipeline
        )
        ParameterRoutingValidation.validateStartupRouting()

        // Initialize media control and the independent signal hub before any
        // renderer can observe `self`.
        musicService = MusicService(appleMusic: appleMusicManager)
        audioHub = AudioHub(microphoneAnalyzer: audioAnalyzer,
                            appleMusicManager: appleMusicManager)
        handTrackingEnabledForRenderer = handTrackingEnabled

        // Publish the shared reference only after all stored properties are
        // initialized — `self` cannot escape an initializer before then.
        synchronizeTransformationInteractionAccessFromDefaults()
        AppModel.shared = self
        runtimeViewModeForRenderer = runtimeViewMode

        // Serial off-main gesture processor. ARKit anchors never cross into it;
        // the Renderer supplies one Sendable pose snapshot per accepted frame.
        parameterPipeline.setDebugTraceEnabled(parameterOperationDebugTrace)
        Task { await gestureProcessor.setDebugTraceEnabled(parameterOperationDebugTrace) }
        
        // Initialize animation manager
        animationManager = AnimationManager(renderSettings: renderSettings, transport: animationTransport)

        // The cue group can include both animations and saved static scenes.
        // Keep static-scene loading routed through AppModel so custom formulas,
        // gesture overrides, and the established scene-transition path remain
        // identical whether the switch comes from a cue or the scene browser.
        animationManager?.musicCueStaticSceneProvider = { [weak self] in
            self?.presetManager.sceneCatalogPresets ?? []
        }
        animationManager?.musicCueStaticSceneLoadHandler = { [weak self] preset in
            self?.loadStaticScene(
                preset,
                manualSceneNavigationRequest: self?.activeManualSceneNavigationRequest
            )
        }
        animationManager?.musicCueCurrentStaticSceneIDProvider = { [weak self] in
            self?.activeResetPreset?.id
        }

        // AudioHub publishes one coherent snapshot after each capture tick.
        // Feed it to the transition controller on the main actor so cue-driven
        // switches continue to work even when no other music-reactive visual
        // effect is enabled.
        audioHub.onFeatureSnapshotUpdated = { [weak self] snapshot in
            self?.animationManager?.consumeMusicCue(snapshot)
        }
        
        // Wire up animation manager's pipeline preparation callback
        animationManager?.preparePipelineHandler = { [weak self] iterations, raySteps in
            self?.preparePipeline(iterations: iterations, raySteps: raySteps)
        }
        
        // Wire up song playback for scene-attached songs via unified music service
        animationManager?.playSongHandler = { [weak self] song in
            self?.musicService.play(attachment: song)
        }
        animationManager?.stopSongHandler = { [weak self] in
            guard let self, self.musicService.isPlaying else { return }
            self.musicService.togglePlayPause()
        }

        // Stop looping music scenes when the attached track naturally ends,
        // and clear residual audio-reactive layers/state.
        appleMusicManager.onPlaybackFinished = { [weak self] in
            guard let self else { return }
            let didStopMusicScene = self.animationManager?.stopIfAttachedSongFinished() ?? false
            guard didStopMusicScene else { return }

            self.parameterPipeline.clearMusicLayers(settings: self.renderSettings)
            self.renderSettings.audioLevel = 0
            self.renderSettings.bassLevel = 0
            self.renderSettings.midLevel = 0
            self.renderSettings.trebleLevel = 0
            self.renderSettings.beatIntensity = 0
        }

        appleMusicManager.onPlaybackProgress = { [weak self] currentTime, duration, isPlaying in
            self?.animationManager?.updateAttachedSongFade(
                currentTime: currentTime,
                duration: duration,
                isSongPlaying: isPlaying
            )
        }
        
        refreshMenuInteractionState()
        
        // Add built-in presets if this is first launch
        presetManager.storageCatalog = { [weak self] in self?.storageEffectCatalog ?? .shipped }
        presetManager.addBuiltInPresetsIfNeeded()
        
        // Device/user preferences are the base layer. Restore them BEFORE the
        // last scene so scene-owned values can be applied authoritatively without
        // a later domain restore stomping them. Scene/session apply suppresses
        // persistence, so startup cannot write a half-applied hybrid back into
        // these blobs.
        SettingsPersistence.restoreAll(into: renderSettings)

        // Restore last scene/session state if available. If it carries an
        // embedded formula, install it so custom scenes survive app relaunch.
        // A linked scene left open follows its effects across launches too,
        // as when it is opened: an app update can bring a newer built-in.
        // The library is not read yet, so only what ships with the app
        // applies here. The session snapshot carries its formula and effects
        // in full, so there is normally nothing left to resolve; anything it
        // names that is missing gets a stand-in, and the library is read so
        // the scene can take it up once found.
        let launchCatalog = EffectCatalog.shipped
        var missingAtLaunch: [FormulaReference] = []
        var restoredPreset = presetManager.restoreLastState(to: renderSettings) {
            let resolution = $0.resolved(in: launchCatalog)
            missingAtLaunch = resolution.missing
            return resolution.scene
        }
        if !missingAtLaunch.isEmpty {
            openSceneMissing = missingAtLaunch
            _ = formulaLibrary
        }
        if let formula = restoredPreset?.embeddedFormula {
            if formula.effectKind == .spaceWarp {
                installSpaceWarp(formula)
            } else if renderSettings.fractalType == .custom, let reason = Self.validationFailure(of: formula) {
                // The session is already applied, so a formula this build
                // refuses (a retired scene function) would leave a custom
                // scene with no shader. Start from the default scene instead.
                let fallback = PresetManager.mandelboxDefaultPreset()
                fallback.apply(to: renderSettings, scope: .session)
                restoredPreset = fallback
                errorReporter.report(.preset(.importFailed(
                    String(localized: "Your last scene could not be reopened: \(reason)")
                )))
            } else {
                installEmbeddedFormulaIfNeeded(formula, isCancellable: false)
            }
        }
        // Reset needs a target after a relaunch too. Without one it fell back
        // to per-type defaults, which leave the transform stack (and every
        // other scene-only lane) as edited. Prefer the target saved with the
        // session; if it belongs to a different formula, or none was saved,
        // reset returns to the session as restored.
        if let savedTarget = (presetManager.restoreLastResetTarget().map { $0.resolved(in: launchCatalog).scene }),
           savedTarget.fractalType == renderSettings.fractalType,
           savedTarget.embeddedFormula?.shortIdentityHash == restoredPreset?.embeddedFormula?.shortIdentityHash {
            activeResetPreset = savedTarget
        } else {
            activeResetPreset = FractalPreset.fromSettings(
                renderSettings,
                name: "__typeDefault__",
                embeddedFormula: restoredPreset?.embeddedFormula,
                settled: true
            )
        }
        // Bring back scene edits a previous session left unsaved and resume
        // tracking the restored scene.
        startPendingSceneEdits()
        
        // Live-watch the active store folder so external adds/deletes in iCloud
        // Drive reflect without a relaunch. Re-evaluated when the store root
        // resolves (async iCloud discovery) or the user switches storage mode.
        refreshStorageWatcher()
        for name in [StorageLocation.rootResolvedNotification, StorageLocation.modeChangedNotification] {
            let observer = NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.refreshStorageWatcher() }
            }
            storageWatcherObservers.append(observer)
        }
        let transformationDefaultsObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.synchronizeTransformationInteractionAccessFromDefaults()
            }
        }
        storageWatcherObservers.append(transformationDefaultsObserver)
    }

    /// Starts microphone capture once at application launch when the user has
    /// explicitly enabled that device-local preference.
    func startMicrophoneAtLaunchIfEnabled() async {
        await audioHub.startMicrophoneAtLaunchIfEnabled()
    }

    /// The learning mode is a user preference, not scene data, but render-side
    /// modulation still needs the same access boundary as SwiftUI. Seed the shared
    /// lock-backed settings before either renderer starts; the Transformations view
    /// keeps it synchronized when the user changes mode or maps an equation.
    private func synchronizeTransformationInteractionAccessFromDefaults() {
        if SettingsPersistence.benchmarkHermetic {
            renderSettings.setSpaceWarpInteractionAccess(
                allowsUnmapped: true,
                mappedKindIDs: []
            )
            return
        }
        let defaults = UserDefaults.standard
        let mode = TransformationExperienceMode.decode(
            defaults.string(forKey: TransformationExperienceMode.defaultsKey) ?? ""
        )
        let mappedLessonIDs = TransformationUnlockProgress.decode(
            defaults.string(forKey: TransformationUnlockProgress.defaultsKey) ?? ""
        )
        let mappedIDs = TransformationUnlockProgress.runtimeKindIDs(
            from: mappedLessonIDs
        )
        renderSettings.setSpaceWarpInteractionAccess(
            allowsUnmapped: mode == .justUse,
            mappedKindIDs: mappedIDs
        )
    }
    
    /// Save current state for restore on next launch
    func saveLastState() {
        if let discardedSceneAtQuit {
            presetManager.saveLastState(discardedSceneAtQuit)
            presetManager.saveLastResetTarget(discardedSceneAtQuit)
        } else {
            // Resume a tracked scene from the same snapshot used for edits.
            // Saving an eased or music-driven frame would create an edit at relaunch.
            // The snapshot has no file name to say whether the scene embeds
            // its effects, so it carries that itself for the next launch.
            var snapshot = checkpointPendingSceneEdits()
                ?? FractalPreset.fromSettings(renderSettings, name: "__lastState__", embeddedFormula: activeEmbeddedFormula)
            snapshot.embedsEffects = openSceneEmbedsEffects
            snapshot.fileIsSelfContained = openSceneIsSelfContained
            presetManager.saveLastState(snapshot)
            var target = activeResetPreset
            target?.embedsEffects = openSceneEmbedsEffects
            target?.fileIsSelfContained = openSceneIsSelfContained
            presetManager.saveLastResetTarget(target)
        }
        // Scene/session state is already checkpointed above. Flush only
        // user-originated debounced writes; a blanket save of the live renderer
        // would undo the scene mutation boundary and overwrite device defaults.
        SettingsPersistence.flushPendingSaves()
        // Flush the AnimationManager's 100 ms coalesced hidden-defaults /
        // override writes (they live only in UserDefaults): quit/kill within
        // the coalesce window — or a visionOS SIGKILL teardown that skips the
        // `.inactive` scene phase entirely — otherwise loses the edit.
        animationManager?.flushPendingSavesNow()
    }

    // MARK: - Storage Location

    /// Switch the active storage location (On This Device ⇄ iCloud Drive), merging
    /// both stores newest-wins so nothing is lost either way. A safety backup of the
    /// current data is taken first. For iCloud the container resolves asynchronously,
    /// so the merge runs once the new root is ready.
    func switchStorageMode(to newMode: StorageMode) {
        guard newMode != StorageLocation.shared.mode else { return }

        // Snapshot the CURRENT store's data + take a safety backup before re-pointing.
        let oldPresets = presetManager.presets
        let oldScenes = animationManager?.userScenes ?? []
        // Scenes name their formulas by id, so the library goes with them.
        let oldFormulas = formulaLibrary.entries.map(\.formula)
        presetManager.backupCurrentPresetsNow()
        animationManager?.backupCurrentScenesNow()

        StorageLocation.shared.setMode(newMode)

        // Explicitly reload the managers from the NEW store, then union the old
        // store's items in (newest-wins). Done here rather than relying on the
        // managers' own reload observers so ordering can't race the merge.
        let doMerge: @MainActor () async -> Void = { [weak self] in
            guard let self else { return }
            await self.presetManager.loadPresetsNow()
            await self.animationManager?.reloadUserScenesFromStoreNow()
            // Before any scene is written: a reference must find its formula
            // in the store it lands in.
            self.formulaLibrary.adopt(oldFormulas)

            let mergedPresets = BackupMerge.newestWins(
                local: oldPresets, cloud: self.presetManager.presets, timestamp: { $0.updatedAt })
            // Merge animations in this same turn, before the preset batch
            // suspends: a later merge would resurrect one deleted meanwhile.
            let mergedScenes = BackupMerge.newestWins(
                local: oldScenes, cloud: self.animationManager?.userScenes ?? [], timestamp: { $0.modifiedAt })
            self.animationManager?.replaceUserScenes(with: mergedScenes)
            await self.presetManager.replaceAllIncrementally(with: mergedPresets)

            print("🔀 Storage → \(StorageLocation.shared.mode.displayName): merged \(mergedPresets.count) presets, \(mergedScenes.count) user scenes")
        }

        if StorageLocation.shared.activeRoot != nil {
            Task(priority: .utility) { @MainActor in await doMerge() }
        } else {
            // iCloud not resolved yet — merge once its root becomes available (one-shot).
            final class OneShotObserverBox: @unchecked Sendable {
                var token: NSObjectProtocol?
            }
            let observerBox = OneShotObserverBox()
            observerBox.token = NotificationCenter.default.addObserver(
                forName: StorageLocation.rootResolvedNotification, object: nil, queue: .main
            ) { [observerBox] _ in
                if let token = observerBox.token {
                    NotificationCenter.default.removeObserver(token)
                    observerBox.token = nil
                }
                Task(priority: .utility) { @MainActor in await doMerge() }
            }
        }
    }

    /// Start/stop live folder watching for the active store. iCloud mode watches
    /// the store subfolders via NSMetadataQuery so external adds/deletes reflect
    /// live; local mode relies on `reloadStoresFromDisk()` at foreground (an
    /// NSMetadataQuery only covers ubiquitous files).
    func refreshStorageWatcher() {
        guard StorageLocation.shared.mode == .iCloud, let root = StorageLocation.shared.activeRoot else {
            animationManager?.stopWatchingiCloudAnimations()
            presetManager.stopWatchingiCloudPresets()
            return
        }
        animationManager?.startWatchingiCloudAnimations(animDir: StorageLocation.animationsDir(root))
        presetManager.startWatchingiCloudPresets(scenesDir: StorageLocation.scenesDir(root),
                                                 musicDir: StorageLocation.musicPresetsDir(root))
    }

    /// Re-mirror both stores from disk (used on app foreground so a file deleted or
    /// added in the store folder while the app was backgrounded reflects on return).
    func reloadStoresFromDisk() {
        formulaLibrary.reload()
        presetManager.loadPresets()
        animationManager?.reloadUserScenesFromStore()
    }

    // External-file import (open / preview / commit / cancel / restore) lives in
    // AppModel+ExternalImport.swift.

    /// Callback to open the menu window (set by App scene)
    var openMenuWindowHandler: (() -> Void)?

    /// visionOS: callback to open the first-launch Welcome window. While the
    /// intro is incomplete, every menu-window request is redirected here so
    /// no launch/lifecycle/import path can surface the menu and skip it.
    var openOnboardingWindowHandler: (() -> Void)?

    static let hasCompletedIntroOnboardingDefaultsKey = "hasCompletedIntroOnboarding"

    static var hasCompletedIntroOnboarding: Bool {
        UserDefaults.standard.bool(forKey: hasCompletedIntroOnboardingDefaultsKey)
    }
    
    /// Callback to dismiss the menu window (set by App scene)
    var dismissMenuWindowHandler: (() -> Void)?

    /// visionOS volumetric radial controls. Kept as closure seams so AppModel
    /// remains independent of SwiftUI's window environment and other platforms
    /// keep their existing menu behavior.
    var presentSpatialMenuHandler: ((String?) -> Void)?
    var dismissSpatialMenuHandler: (() -> Void)?

    /// Callback to navigate directly to the active parameter controls.
    var openShapeMenuHandler: (() -> Void)?

    /// Returns true when the active parameter controls or Shape workspace are
    /// already active.
    var isShapeMenuActiveHandler: (() -> Bool)?

    /// Callback to navigate directly to the Fractal > Render tab.
    var openRenderMenuHandler: (() -> Void)?

    /// Returns true when the Fractal > Render tab is already active.
    var isRenderMenuActiveHandler: (() -> Bool)?

    /// Callback to navigate directly to the Shortcut tab.
    var openQuickTogglesHandler: (() -> Void)?

    /// Returns true when the Shortcut tab is already active.
    var isQuickTogglesActiveHandler: (() -> Bool)?

    /// Present the same New Scene editor as the first card in Explore.
    var openNewSceneEditorHandler: (() -> Void)?

    /// Native presentation edge for the typed animation-editor command.
    var openAnimationEditorHandler: (() -> Void)?

    /// iPadOS counterpart: the renderer root owns the full-screen cover, so
    /// controls inside the inspector dismiss it through this seam.
    var dismissAnimationEditorHandler: (() -> Void)?

    /// Native presentation edge for Metal Studio. On iPad this is owned by
    /// the renderer root so the underlying controls can be removed first.
    var openFormulaEditorHandler: (() -> Void)?

    /// Installed by the active viewport adapter. Semantic UI surfaces dispatch
    /// renderer commands without retaining a platform view or input controller.
    var viewportCommandHandler: ((AppCommand) -> Void)?

    /// Callback to present the global control finder. The macOS root installs
    /// this so Command-K works even while the slide-over control panel is hidden.
    var openControlFinderHandler: (() -> Void)?

    #if os(macOS)
    func toggleViewportChromeVisibility() {
        if !isViewportChromeHidden {
            shouldRestoreControlsWindowAfterRecording = isControlsWindowRequested || isControlsWindowOpen
        }
        isViewportChromeHidden.toggle()
    }

    /// Records intent before `openWindow` returns asynchronously. Repeated open
    /// requests share one generation so a later ordinary close is still
    /// recognized as belonging to the visible window.
    func requestControlsWindowPresentation() {
        guard !isControlsWindowRequested else { return }
        controlsWindowRequestGeneration &+= 1
        isControlsWindowRequested = true
    }

    /// Invalidates the visible window generation before requesting dismissal.
    /// This keeps a late `onDisappear` from cancelling a newer reopen request.
    func requestControlsWindowDismissal() {
        guard isControlsWindowRequested || isControlsWindowOpen else { return }
        controlsWindowRequestGeneration &+= 1
        isControlsWindowRequested = false
        isControlsWindowOpen = false
    }

    /// Returns the generation represented by this concrete Window instance.
    func controlsWindowDidAppear() -> UInt {
        if !isControlsWindowRequested {
            controlsWindowRequestGeneration &+= 1
            isControlsWindowRequested = true
        }
        isControlsWindowOpen = true
        return controlsWindowRequestGeneration
    }

    func controlsWindowDidDisappear(generation: UInt?) {
        guard generation == controlsWindowRequestGeneration else { return }
        isControlsWindowOpen = false
        guard !isViewportChromeHidden else { return }
        isControlsWindowRequested = false
    }
    #endif
    
    /// Toggle menu window visibility.
    /// Closing dismisses the actual window; opening reuses the system-restored placement.
    func toggleMenuWindow() {
        if immersiveSpaceState == .open, let presentSpatialMenuHandler {
            if isSpatialMenuVisible {
                setSpatialMenuVisible(false)
                dismissSpatialMenuHandler?()
            } else {
                presentSpatialMenuHandler(nil)
            }
            return
        }

        if isMenuWindowVisible {
            guard canCloseMenuWindowNow() else {
                refreshMenuInteractionState()
                return
            }
            closeMenuWindow(reason: "toggle")
        } else {
            showMenuWindow(reason: "toggle")
        }
    }

    func openShapeMenuFromGesture() {
        if immersiveSpaceState == .open, let presentSpatialMenuHandler {
            // Shape is its own workspace in the shared navigation hierarchy.
            // Routing this to Input made the gesture open the wrong branch only
            // while immersive mode was active.
            presentSpatialMenuHandler(NavigationHierarchy.rootID(for: .shape))
            return
        }
        toggleFractalMenuFromGesture(
            isRequestedTabAlreadyOpen: isShapeMenuActiveHandler?() ?? false,
            openRequestedTab: openShapeMenuHandler,
            label: "Shape"
        )
    }

    func openRenderMenuFromGesture() {
        if immersiveSpaceState == .open, let presentSpatialMenuHandler {
            presentSpatialMenuHandler(NavigationHierarchy.rootID(for: .quality))
            return
        }
        toggleFractalMenuFromGesture(
            isRequestedTabAlreadyOpen: isRenderMenuActiveHandler?() ?? false,
            openRequestedTab: openRenderMenuHandler,
            label: "Render"
        )
    }

    func openQuickTogglesFromGesture() {
        // Upright iOS windows don't offer the Shortcut page.
        guard navigationStore.allowsQuickToggles else { return }
        if immersiveSpaceState == .open, let presentSpatialMenuHandler {
            presentSpatialMenuHandler("utility.quickToggles")
            return
        }
        toggleFractalMenuFromGesture(
            isRequestedTabAlreadyOpen: isQuickTogglesActiveHandler?() ?? false,
            openRequestedTab: openQuickTogglesHandler,
            label: AppRoute.quickToggles.title
        )
    }

    /// Bumped whenever a scene is selected, to ask the Mac/iPad controls panels to
    /// auto-hide (Mac respects its pin; iPad always hides). Observed via `.onChange`.
    var menuAutoHideRequestID: Int = 0

    /// Dismiss the menu during scene load so the result is immediately visible
    /// (and, on visionOS, hand gestures are available). Cross-platform: bumps the
    /// auto-hide signal for the Mac/iPad panels, then closes the visionOS window.
    func dismissMenuWindowForSceneLoad() {
        menuAutoHideRequestID &+= 1
        if isSpatialMenuVisible {
            setSpatialMenuVisible(false)
            dismissSpatialMenuHandler?()
        }
        guard isMenuWindowVisible else { return }
        closeMenuWindow(reason: "scene load", bypassGuard: true)
    }

    /// Load a space-warp `.threshfx` into the single active custom slot WITHOUT
    /// changing the fractal type — the warp applies to whatever fractal is active.
    /// Nudge `spaceWarpStrength` up so the loaded warp is visible.
    @MainActor
    func installSpaceWarp(_ warp: EmbeddedFormula) {
        Task { @MainActor in _ = await applySpaceWarp(warp) }
    }

    /// `installSpaceWarp`, awaited: false when the warp failed to validate or
    /// compile (already reported) or was superseded, and nothing changed.
    @MainActor
    @discardableResult
    func applySpaceWarp(_ warp: EmbeddedFormula) async -> Bool {
        let result = await installEmbeddedFormulaIfNeededAndWait(warp)
        guard result != .failed, !Task.isCancelled else { return false }
        renderSettings.withSceneReplacement {
            if renderSettings.fractalType == .custom { renderSettings.fractalType = .mandelbox }
            if renderSettings.spaceWarpStrength <= 0 { renderSettings.spaceWarpStrength = 0.6 }
            renderSettings.selectFormulaShader(warp)
        }
        controlStateStore.loadFromSettings()
        return true
    }

    /// Toggle scene playback without opening a separate player window.
    func toggleAnimationPlayback() {
        guard let manager = animationManager else { return }

        if manager.isPlaying {
            manager.stop()
            return
        }

        if manager.currentScene?.keyframes.count ?? 0 < 2 {
            manager.currentScene = manager.scenes.first { $0.keyframes.count >= 2 }
        }

        guard manager.currentScene != nil else { return }
        manager.play()
    }

    /// Ensure menu window content is visible — call when exiting immersive mode or on app launch.
    func ensureWindowContentVisible() {
        if !isMenuWindowVisible {
            showMenuWindow(reason: "ensure visible")
            return
        }
        refreshMenuInteractionState()
    }

    /// Window-scene lifecycle acknowledgement. An `openWindow` request has no
    /// success result, so visibility only becomes true when SwiftUI confirms
    /// that the scene's content actually appeared.
    func markMenuWindowPresented() {
        isMenuWindowVisible = true
        lastMenuWindowOpenedAt = CACurrentMediaTime()
        refreshMenuInteractionState()
    }

    /// Window-scene lifecycle acknowledgement for a completed dismissal.
    func markMenuWindowDismissed() {
        isMenuWindowVisible = false
        isMenuHovering = false
        menuAdjustmentDepth = 0
        refreshMenuInteractionState()
    }

    func setMenuHovering(_ hovering: Bool) {
        isMenuHovering = hovering
        lastHoverEventTime = CACurrentMediaTime()
        refreshMenuInteractionState()
    }

    func setSpatialMenuVisible(_ visible: Bool) {
        guard isSpatialMenuVisible != visible else { return }
        if visible {
            guard inputOwnershipStore.claim(.spatialControls) else { return }
        } else {
            inputOwnershipStore.release(.spatialControls)
        }
        isSpatialMenuVisible = visible
        refreshMenuInteractionState()
    }

    func beginSpatialMenuPresentationRequest() -> UInt64 {
        spatialMenuPresentationGeneration &+= 1
        return spatialMenuPresentationGeneration
    }

    func isCurrentSpatialMenuPresentationRequest(_ generation: UInt64) -> Bool {
        spatialMenuPresentationGeneration == generation
    }

    /// Resolves a terminal spatial-menu selection through the same canonical
    /// hierarchy and NavigationStore activation seam as the Mac radial menu.
    /// Renderer passes the target from its exact immutable hierarchy snapshot,
    /// so a runtime availability change cannot strand menu input ownership.
    @MainActor
    func activateSpatialNavigationTarget(_ target: AppNavigationTarget) {
        // Release hand-input ownership before any fallible route work.
        setSpatialMenuVisible(false)
        dismissSpatialMenuHandler?()

        switch navigationStore.activate(target) {
        case .openAnimationEditor:
            if animationManager?.currentScene == nil {
                animationManager?.currentScene = animationManager?.scenes.first
            }
            if let openAnimationEditorHandler {
                openAnimationEditorHandler()
            } else {
                // A missing native window seam must never strand the selection.
                revealMenuWindowForSpatialNavigation()
            }
        case .toggleAnimationPlayback:
            toggleAnimationPlayback()
        case .toggleRadialMenu, .dismissRadialMenu, .resetViewport, .centerViewport,
             .selectRoute:
            revealMenuWindowForSpatialNavigation()
        case nil:
            // Route targets are reduced by NavigationStore and displayed in the
            // conventional controls window.
            revealMenuWindowForSpatialNavigation()
        }
    }

    /// Spatial leaves call this before routing to a dense destination. If the
    /// conventional menu was dismissed, reconstruct it; otherwise simply keep
    /// its interaction state current while the route is delivered.
    func revealMenuWindowForSpatialNavigation() {
        if !isMenuWindowVisible {
            showMenuWindow(reason: "spatial navigation")
        } else {
            refreshMenuInteractionState()
        }
    }
    
    /// Timestamp of the last `.onHover` event received.  Used to detect stuck hover state.
    @ObservationIgnored private var lastHoverEventTime: CFTimeInterval = 0
    
    /// Call periodically (e.g. from the render loop FPS update) to auto-clear hover if
    /// no hover event has been received for an extended period.
    /// This prevents `suppressParameterGestures` from getting permanently stuck when
    /// the `.onHover(false)` callback is dropped by the system.
    func clearStaleHoverIfNeeded() {
        guard isMenuHovering else { return }
        let now = CACurrentMediaTime()
        // If no hover event for 3 seconds, assume the user is no longer gazing at the window
        if lastHoverEventTime > 0, now - lastHoverEventTime > 3.0 {
            isMenuHovering = false
            refreshMenuInteractionState()
        }
    }

    func beginMenuAdjustment() {
        menuAdjustmentDepth += 1
        refreshMenuInteractionState()
    }

    func endMenuAdjustment() {
        menuAdjustmentDepth = max(0, menuAdjustmentDepth - 1)
        refreshMenuInteractionState()
    }

    private func refreshMenuInteractionState() {
        // `isMenuWindowVisible` tracks the dismissable visionOS ornament window and is
        // permanently latched to `false` by `dismissMenuWindowForSceneLoad()` the first
        // time any scene loads (Mac never calls `showMenuWindow()` to reset it — its
        // panel visibility is unconditional, per the comment on `closeMenuWindow`).
        // Gating on it here would silently and permanently disable this "hold the
        // panel open" signal on Mac after the first scene load, breaking every
        // control that relies on `beginMenuAdjustment()`/`endMenuAdjustment()`
        // (color pickers, popovers, sheets) for the rest of the session.
        #if os(macOS)
        let interacting = isSpatialMenuVisible || isMenuHovering || menuAdjustmentDepth > 0
        #else
        let interacting = isSpatialMenuVisible
            || (isMenuWindowVisible && (isMenuHovering || menuAdjustmentDepth > 0))
        #endif
        isMenuInteractionActive = interacting
        renderSettings.isMenuInteractionActive = interacting
        Task { await gestureProcessor.setParameterGesturesSuppressed(interacting) }
    }

    func syncGestureProcessor() {
        Task { await gestureProcessor.syncWithSettings() }
    }

    /// - Parameter keepsView: leaves the camera where it is, for a change of starting shape.
    func applyFractalDefaults(keepsView: Bool = false) {
        let apply = { FractalDefaultsStore.applyFractalDefaults(for: self.renderSettings.fractalType, to: self.renderSettings) }
        if keepsView { renderSettings.keepingView(apply) } else { apply() }
        syncGestureProcessor()
    }

    /// Clears everything but the base shape. Goes through the scene loader, so a
    /// playing animation stops and an open library scene is left untouched.
    func resetSceneToFactoryDefaults() {
        // A custom warp is a transform, so only a formula that is the shape stays.
        let shape = activeEmbeddedFormula.flatMap { $0.effectKind == .fractal ? $0 : nil }
        loadStaticScene(FractalDefaultsStore.factoryScene(keepingShapeOf: renderSettings, formula: shape),
                        options: .currentSceneDraft)
    }

    @discardableResult
    func saveCurrentAsFractalDefaults() -> Bool {
        FractalDefaultsStore.saveCurrentAsFractalDefaults(from: renderSettings)
    }

    /// The sole MainActor application edge for off-main gesture output.
    func applyGestureOutput(_ output: GestureOutput, publishDiagnostics: Bool) {
        for command in output.commands {
            switch command {
            case .toggleRadialMenu:
                toggleMenuWindow()
            case .dismissRadialMenu:
                setSpatialMenuVisible(false)
                dismissSpatialMenuHandler?()
            case .toggleAnimationPlayback:
                toggleAnimationPlayback()
            case .selectRoute(let route):
                navigationStore.activate(.command(.selectRoute(route)))
                switch route {
                case .shape: openShapeMenuFromGesture()
                case .quality: openRenderMenuFromGesture()
                case .quickToggles: openQuickTogglesFromGesture()
                default: break
                }
            case .openAnimationEditor:
                openAnimationEditorHandler?()
            case .resetViewport:
                viewportCommandHandler?(.resetViewport)
            case .centerViewport:
                centerView()
            }
        }

        if output.didUseGesture {
            UsageAnalytics.shared.trackHandGestureUsed()
        }
        guard publishDiagnostics else { return }
        leftHandTracked = output.diagnostics.leftTracked
        rightHandTracked = output.diagnostics.rightTracked
        if output.diagnostics.parametersSuppressed {
            gestureStatus = "Suppressed (interacting with controls)"
        } else if !output.diagnostics.leftTracked && !output.diagnostics.rightTracked {
            gestureStatus = "No hands detected"
        } else if output.diagnostics.activeGestureIndex > 0 {
            let names = ["", "Index", "Middle", "Ring"]
            gestureStatus = "Active: \(names[min(output.diagnostics.activeGestureIndex, 3)])"
        } else {
            let hands = [output.diagnostics.leftTracked ? "L" : nil,
                         output.diagnostics.rightTracked ? "R" : nil]
                .compactMap { $0 }
                .joined(separator: "+")
            gestureStatus = "Ready (\(hands) tracked)"
        }
    }

    private static func validationFailure(of formula: EmbeddedFormula) -> String? {
        do { try formula.validate(); return nil } catch { return error.localizedDescription }
    }

    /// Switch to a built-in fractal through one canonical side-effect path.
    /// App Intents and the in-app picker both use this so formula layers,
    /// gesture defaults, reset state, and cached UI cannot drift apart.
    func switchFractalType(_ type: FractalModelType, keepsView: Bool = false) {
        guard renderSettings.fractalType != type else { return }

        renderSettings.withSceneReplacement {
            // A custom distance estimator is tied to `.custom`; detach it before
            // selecting a built-in type. Custom space warps intentionally survive
            // type changes because they apply to every fractal.
            if type != .custom, activeEmbeddedFormula?.effectKind == .fractal {
                uninstallEmbeddedFormula()
            }

            renderSettings.fractalType = type
            parameterPipeline.clearFormulaStacks()
            applyFractalDefaults(keepsView: keepsView)
            renderSettings.selectFormulaShader(activeEmbeddedFormula)
        }
        rememberActiveResetPresetFromCurrent()
        controlStateStore.loadFromSettings()
        refreshMissingContent()
    }

    func rememberActiveResetPreset(_ preset: FractalPreset) {
        // Settled: this runs right after the load starts easing toward the
        // scene, and Reset must return to the scene, not to a frame of the ease.
        activeResetPreset = snapshotForSceneEdits(preset)
    }

    /// Sets the reset target to a snapshot made earlier, such as a reopened
    /// scene's saved state.
    func restoreActiveResetPreset(_ preset: FractalPreset) {
        activeResetPreset = preset
    }

    /// Capture the CURRENT settings as the reset target — used when the user
    /// manually switches fractal type (there is no source scene). A type switch
    /// applies that type's defaults, so snapshotting here makes Reset ease back
    /// to the freshly-selected type instead of the previously-loaded scene's
    /// type ("reset should also work for last fractal type selected").
    func rememberActiveResetPresetFromCurrent(name: String = "__typeDefault__") {
        activeResetPreset = FractalPreset.fromSettings(
            renderSettings,
            name: name,
            embeddedFormula: activeEmbeddedFormula,
            settled: true
        )
    }

    /// Optional side-effects to run around a scene load. Defaults match the
    /// in-app / keyboard scene-switch path; external file imports opt in to
    /// persistence + sheet cleanup.
    struct StaticSceneLoadOptions: OptionSet {
        let rawValue: Int
        static let saveToLibrary = StaticSceneLoadOptions(rawValue: 1 << 0)
        static let persistLastState = StaticSceneLoadOptions(rawValue: 1 << 1)
        static let closeExternalSheet = StaticSceneLoadOptions(rawValue: 1 << 2)
        /// A file being previewed before import: shown as is, never matched
        /// with kept scene edits and never tracked for edits.
        static let externalPreview = StaticSceneLoadOptions(rawValue: 1 << 3)
        /// A local draft should retain the user's exact settings, including
        /// ray budgets below the minimum normally applied to shared scenes.
        static let currentSceneDraft = StaticSceneLoadOptions(rawValue: 1 << 4)

        var restoreScope: SceneRestoreScope { contains(.currentSceneDraft) ? .session : .scene }
    }

    // Static-scene / preset loading (loadStaticScene + the formula-activation
    // queue + applyLoadedScene + waitForRendererAndActivate + gesture overrides)
    // lives in AppModel+SceneLoading.swift.

    /// Handles the canvas left/right quick controls. A configured cue group
    /// takes priority so performers can step their chosen animation sequence
    /// instantly; without one, preserve the existing static-scene shortcut.
    @MainActor
    func cycleConfiguredSceneGroupOrStaticScene(forward: Bool) {
        // Stepping to another scene while previewing an opened file leaves the
        // preview behind. Drop its restore snapshot without restoring — the
        // scene being navigated to replaces it — so a later Discard can't snap
        // back to the pre-preview state over the newly chosen scene.
        if externalPreviewSession != nil {
            clearExternalPreview(restorePreviewedState: false)
        }
        let request = ManualSceneNavigationRequest(
            id: UUID(),
            direction: forward ? .next : .previous
        )

        if let animationManager,
           animationManager.canStepMusicCueSceneGroup {
            manualStaticSceneNavigationCursor = nil
            activeManualSceneNavigationRequest = request
            defer { activeManualSceneNavigationRequest = nil }

            guard let target = animationManager.stepMusicCueSceneGroup(by: forward ? 1 : -1) else {
                return
            }
            if target.kind == .animation {
                completeManualSceneNavigation(request, sceneName: target.name)
            }
            return
        }
        cycleJumpingOffScene(forward: forward, manualSceneNavigationRequest: request)
    }

    /// Loads the previous or next built-in static scene (Jumping Off or Music
    /// Reactive), wrapping around at the ends. Used by the canvas left/right
    /// shortcut when no playable cue group has been configured.
    @MainActor
    func cycleJumpingOffScene(
        forward: Bool,
        manualSceneNavigationRequest: ManualSceneNavigationRequest? = nil
    ) {
        let scenes = presetManager.sceneCatalogPresets
            .filter { $0.name != "__lastState__" && $0.isKeyboardSwitchableStaticPreset }
        guard !scenes.isEmpty else { return }

        let cursorIndex = manualStaticSceneNavigationCursor.flatMap { cursor in
            scenes.firstIndex(where: { $0.id == cursor.sceneID })
        }
        let appliedIndex = activeResetPreset.flatMap { active in
            scenes.firstIndex(where: { $0.id == active.id })
        }
        let currentIndex = cursorIndex ?? appliedIndex

        let nextIndex: Int
        if let currentIndex {
            let count = scenes.count
            nextIndex = ((currentIndex + (forward ? 1 : -1)) % count + count) % count
        } else {
            nextIndex = forward ? 0 : scenes.count - 1
        }

        let nextScene = scenes[nextIndex]
        if let manualSceneNavigationRequest {
            manualStaticSceneNavigationCursor = ManualStaticSceneNavigationCursor(
                requestID: manualSceneNavigationRequest.id,
                sceneID: nextScene.id
            )
        } else {
            manualStaticSceneNavigationCursor = nil
        }
        loadStaticScene(
            nextScene,
            manualSceneNavigationRequest: manualSceneNavigationRequest
        )
    }

    @MainActor
    func completeManualSceneNavigation(
        _ request: ManualSceneNavigationRequest,
        sceneName: String
    ) {
        if manualStaticSceneNavigationCursor?.requestID == request.id {
            manualStaticSceneNavigationCursor = nil
        }
        let trimmedName = sceneName.trimmingCharacters(in: .whitespacesAndNewlines)
        sceneNavigationFeedback = SceneNavigationFeedback(
            id: request.id,
            direction: request.direction,
            sceneName: trimmedName.isEmpty ? String(localized: "Untitled Scene") : trimmedName
        )
    }


    private func canCloseMenuWindowNow() -> Bool {
        CACurrentMediaTime() - lastMenuWindowOpenedAt >= menuWindowRetoggleGuardInterval
    }

    private func showMenuWindow(reason: String) {
        // `openWindow` is a fire-and-forget request. Keep the lifecycle-backed
        // visibility false until the window scene's onAppear confirms presentation;
        // if the system declines or delays the request, the next gesture can
        // retry instead of taking the stale "close" branch.
        #if os(visionOS)
        if !AppModel.hasCompletedIntroOnboarding, let openOnboardingWindowHandler {
            openOnboardingWindowHandler()
            refreshMenuInteractionState()
            return
        }
        #endif
        openMenuWindowHandler?()
        refreshMenuInteractionState()
    }

    private func closeMenuWindow(reason: String, bypassGuard: Bool = false) {
        guard isMenuWindowVisible else {
            refreshMenuInteractionState()
            return
        }
        guard bypassGuard || canCloseMenuWindowNow() else {
            refreshMenuInteractionState()
            return
        }

        isMenuHovering = false
        menuAdjustmentDepth = 0
        // Truly dismiss the window so it actually closes — no lingering, invisible
        // window scene (the old opacity-only hide left a "ghost" window in place).
        // On visionOS the system re-presents unlocked windows in front of the person on
        // reopen; there is no API to restore an exact prior floating position (see Apple's
        // "Adopting best practices for persistent UI"). On macOS this handler is nil, so
        // nothing is torn down there (menu content visibility is unconditional on Mac).
        //
        // Trade-off the prior opacity-hide avoided: dismiss tears down the heavy
        // ContentView and the reopen rebuilds it on the main thread, which can briefly
        // hitch the @MainActor hand-gesture task. If that reopen hitch is noticeable in
        // use, revert to the opacity-hide (drop this call).
        //
        // Visibility remains true until the window scene's onDisappear callback
        // confirms teardown. If dismissal is declined, the next gesture retries
        // the close request instead of assuming the window vanished.
        dismissMenuWindowHandler?()
        refreshMenuInteractionState()
    }

    private func toggleFractalMenuFromGesture(
        isRequestedTabAlreadyOpen: Bool,
        openRequestedTab: (() -> Void)?,
        label: String
    ) {
        guard let openRequestedTab else { return }

        if isMenuWindowVisible && isRequestedTabAlreadyOpen {
            closeMenuWindow(reason: "\(label) gesture")
            return
        }

        if !isMenuWindowVisible {
            showMenuWindow(reason: "\(label) gesture")
        }

        openRequestedTab()
        refreshMenuInteractionState()
    }

    /// Capture a screenshot of the current render.
    func captureScreenshot() async -> Data? {
        return await captureScreenshotHandler?()
    }

    deinit {
        externalImportDecodeTask?.cancel()
        storageWatcherObservers.forEach { NotificationCenter.default.removeObserver($0) }
    }

}
