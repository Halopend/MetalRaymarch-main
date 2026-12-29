//
//  MetalProjectApp.swift
//  MetalProject
//
//  Created by MU on 18/11/24.
//

#if os(visionOS)
import SwiftUI
import CompositorServices
import Metal

struct ContentStageConfiguration: CompositorLayerConfiguration {
    func makeConfiguration(capabilities: LayerRenderer.Capabilities, configuration: inout LayerRenderer.Configuration) {
        configuration.depthFormat = .depth32Float
        configuration.colorFormat = .bgra8Unorm_srgb

        // Enable foveation but don't force foveation-enabled layouts
        configuration.isFoveationEnabled = capabilities.supportsFoveation

        let supportedLayouts = capabilities.supportedLayouts(options: [])

        configuration.layout = supportedLayouts.contains(.layered) ? .layered : .dedicated

        // === RENDER QUALITY (visionOS 26+) ===
        // The platform DEFAULT runtime render quality is below native, which is why
        // the image looked uniformly soft. The app drives layerRenderer.renderQuality
        // at runtime (see Renderer.applyRenderQualityIfNeeded), bounded by this
        // ceiling. maxRenderQuality governs the drawable texture MEMORY allocation,
        // so we set it to the minimum our content needs per Apple's guidance — the
        // runtime slider scales within it for free (no realloc). Shared with the
        // Render Quality slider's top via QualityConfig.visionMaxRenderQuality.
        if configuration.isFoveationEnabled {
            configuration.maxRenderQuality = LayerRenderer.RenderQuality(QualityConfig.visionMaxRenderQuality)
            print("✓ maxRenderQuality = \(QualityConfig.visionMaxRenderQuality) (platform defaultRenderQuality: \(capabilities.defaultRenderQuality))")
        }

        // === PROGRESSIVE IMMERSION (visionOS 26+) ===
        // Declaring a render-context stencil format opts the layer into the
        // compositor's portal-mask machinery, which is what lets the
        // ImmersiveSpace use the .progressive style (Digital Crown dials the
        // portal size). Full immersion is unaffected while the style stays
        // .full. NOTE: once configured, the compositor requires the drawable
        // render-context pass before every present in EVERY style — see
        // Renderer.encodeDrawableRenderContextPass.
        var progressiveImmersionEnabled = false
        if configuration.layout == .layered,
           capabilities.supportedLayouts(options: [.progressiveImmersionEnabled]).contains(.layered) {
            let stencilFormats = capabilities.drawableRenderContextSupportedStencilFormats
            // The portal pass uses the compositor's depth texture and a
            // separate stencil attachment. A packed depth/stencil fallback
            // is not interchangeable: Metal requires both aspects of a
            // packed format to refer to the same texture, while the
            // compositor requires its own depth texture here. Enable the
            // render context only when the separate stencil8 format that
            // this pass is authored for is actually supported.
            if stencilFormats.contains(.stencil8) {
                configuration.drawableRenderContextStencilFormat = .stencil8
                progressiveImmersionEnabled = true
                print("✓ progressive immersion enabled (render-context stencil format: \(MTLPixelFormat.stencil8.rawValue))")
            } else {
                print("⚠️ progressive immersion unavailable: separate stencil8 render context is unsupported")
            }
        }

        // === HDR / EDR COLOR OUTPUT ===
        // rgba16Float is the compositor's HDR-renderable format: content is
        // composited as extended linear Display P3 with a 2.0x SDR-white EDR
        // headroom (WWDC23 10089). The raymarch fragment shader already
        // returns linear-light values — the sRGB drawable merely hardware-
        // encoded them — so the SDR body renders identically while highlight
        // energy above 1.0 (glow, bloom, specular; see the display mapping in
        // Shaders.metal) now reaches the panel instead of clipping. Every
        // downstream pipeline/texture derives its format from
        // `layerRenderer.configuration.colorFormat`, so this is the single
        // decision point. Checked last so the capability query can account for
        // the progressive-immersion portal machinery configured above.
        if QualityConfig.visionHDRColorEnabled {
            let hdrSupported: Bool
            let options: LayerRenderer.Capabilities.SupportedColorFormatsOptions =
                progressiveImmersionEnabled ? [.progressiveImmersionEnabled] : []
            hdrSupported = capabilities.supportedColorFormats(options: options).contains(.rgba16Float)
            if hdrSupported {
                configuration.colorFormat = .rgba16Float
                print("✓ HDR color output enabled (rgba16Float, EDR headroom \(QualityConfig.visionEDRHeadroom)x SDR)")
            } else {
                print("⚠️ HDR color output unavailable: rgba16Float unsupported for current layer options")
            }
        }
    }
}

/// Keeps one menu window: when another appears, the one before it closes.
/// Only the newest reports that the menu has gone.
private struct NewestMenuWindow: ViewModifier {
    let appModel: AppModel
    @Environment(\.dismissWindow) private var dismissWindow
    @State private var id = UUID()
    @State private var hasAppeared = false

    func body(content: Content) -> some View {
        content
            // Lifecycle callbacks may run during a SwiftUI update, so both
            // publish on the next main-actor turn.
            .onAppear {
                Task { @MainActor in
                    await Task.yield()
                    hasAppeared = true
                    appModel.newestMenuWindow = id
                }
            }
            .onChange(of: appModel.newestMenuWindow) { _, newest in
                if hasAppeared, let newest, newest != id { dismissWindow() }
            }
            .onDisappear {
                Task { @MainActor in
                    await Task.yield()
                    guard appModel.newestMenuWindow == id else { return }
                    appModel.newestMenuWindow = nil
                    appModel.markMenuWindowDismissed()
                }
            }
    }
}

@main
struct MetalProjectTestApp: App {
    @State private var appModel = AppModel()
    @State private var spatialRadialMenu = SpatialRadialMenuModel()
    @State private var sliderPreview = ParameterSliderPreview()
    @AppStorage(VisionSliderFocusSettings.defaultsKey)
    private var fadeWindowWhileAdjustingSliders = VisionSliderFocusSettings.defaultValue

    /// Keep the entire morph in one progressive compositor style. The previous
    /// progressive-to-Mixed handoff changed alpha/depth semantics mid-animation,
    /// producing a visible pop and a dark seam around the portal.
    static let immersionCrownRange: ClosedRange<Double> = 0.28...1.0
    @AppStorage(AppModel.hasCompletedIntroOnboardingDefaultsKey) private var hasCompletedIntroOnboarding = false
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow

    /// Launch work shared by whichever window the system presents first
    /// (the Welcome window on first launch, the menu window afterwards).
    @MainActor private static var didRunLaunchSetup = false

    @MainActor
    private func runLaunchSetupOnce() {
        guard !Self.didRunLaunchSetup else { return }
        Self.didRunLaunchSetup = true

        Task { @MainActor in
            await appModel.startMicrophoneAtLaunchIfEnabled()
        }

        // Compile the restored scene's compositor pipeline now, while the
        // launch window / onboarding is up, instead of behind the loading
        // clear once the immersive space opens.
        CompositorPipelinePrewarm.start(appModel: appModel)

        // PGO: if this is an instrumented "Generate Optimization Profile"
        // build, start periodic counter flushing so the profile survives the
        // SIGKILL teardown typical of immersive apps. No-op in normal builds.
        PGOProfile.startPeriodicFlushIfInstrumented()

        // Dismiss any secondary windows that may have been restored by the
        // system from a previous session. Without this, windows like Music
        // Library can reappear and block immersive mode entry.
        dismissWindow(id: AppModel.libraryWindowID)
        dismissWindow(id: AppModel.fractalBrowserWindowID)
        dismissWindow(id: AppModel.animationEditorWindowID)

        // Set up handler for gesture-based window control
        appModel.openMenuWindowHandler = { [appModel, openWindow] in
            openWindow(id: appModel.menuWindowID, value: AppModel.menuWindowValue)
        }
        // Menu requests made before the intro is complete (scene-phase
        // activation, scene restore, file imports) re-present the Welcome
        // window instead of the menu.
        appModel.openOnboardingWindowHandler = { [openWindow] in
            openWindow(id: AppModel.onboardingWindowID)
        }
        // Set up handler to dismiss the menu window for real
        appModel.dismissMenuWindowHandler = { [appModel, dismissWindow] in
            dismissWindow(id: appModel.menuWindowID)
        }
        // This app-scoped seam remains alive while the main control window is
        // dismissed in immersive mode.
        appModel.openAnimationEditorHandler = { [openWindow] in
            openWindow(id: AppModel.animationEditorWindowID)
        }
        // CompositorLayer must remain the direct ImmersiveSpace content.
        // Without a spatial presentation handler, gesture commands
        // intentionally use AppModel's existing plain menu-window routes
        // instead of an unsupported RealityView sibling or a separate
        // volumetric window.
    }

    var body: some Scene {
        // A group, not a `Window`: the system can hand over a second menu window
        // (opening the app again, or restoring both), and SwiftUI stops the
        // app when that happens to a `Window`. `NewestMenuWindow` keeps one.
        WindowGroup(appModel.menuWindowID, id: appModel.menuWindowID, for: String.self) { _ in
            Group {
                if hasCompletedIntroOnboarding {
                    ContentView()
                        .environment(appModel)
                        .environment(spatialRadialMenu)
                        .environment(\.parameterSliderPreview, sliderPreview)
                        .modifier(ThresholdSliderFocusPresentation(
                            preview: sliderPreview,
                            isEnabled: fadeWindowWhileAdjustingSliders
                        ))
                        .background(ImmersiveSpaceAutoOpener().environment(appModel))
                } else {
                    // Before the intro is complete this window must never be
                    // usable: if the system restores or presents it anyway
                    // (e.g. saved state from an older build), it shows nothing
                    // and is dismissed in favour of the Welcome window below.
                    Color.clear
                        .frame(width: 1, height: 1)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
                .onAppear { [appModel, openWindow, dismissWindow] in
                    runLaunchSetupOnce()

                    // A restored Welcome window is only stale once the intro
                    // is complete; before that it is the window we want.
                    if hasCompletedIntroOnboarding {
                        dismissWindow(id: AppModel.onboardingWindowID)
                    }

                    if !hasCompletedIntroOnboarding {
                        // Fallback only: launch behavior below presents the
                        // Welcome window alone, so normally this never runs.
                        openWindow(id: AppModel.onboardingWindowID)
                        dismissWindow(id: appModel.menuWindowID)
                    } else {
                        // Treat the window scene lifecycle as the source of
                        // truth; `openWindow` itself cannot report whether
                        // presentation succeeded. Defer the observed-state
                        // write past SwiftUI's current view-update turn.
                        Task { @MainActor in
                            await Task.yield()
                            appModel.markMenuWindowPresented()
                        }
                    }
                }
                .onOpenURL { url in
                    appModel.openExternalFile(url)
                }
                .modifier(NewestMenuWindow(appModel: appModel))
        } defaultValue: {
            AppModel.menuWindowValue
        }
        .defaultSize(width: 1460, height: 820)
        .windowStyle(.plain)
        .windowResizability(.contentSize)
        // Until the intro is complete the system launches the Welcome window
        // alone; presenting both let people skip the intro via the menu.
        // `.suppressed` also stops the app icon re-presenting this window.
        .defaultLaunchBehavior(hasCompletedIntroOnboarding ? .presented : .suppressed)

        Window("Welcome", id: AppModel.onboardingWindowID) {
            FirstLaunchWindowView()
                .environment(appModel)
                .onAppear { [dismissWindow] in
                    runLaunchSetupOnce()
                    // Never let a restored/stray menu window sit beside the
                    // intro; it is the only route into the fractals.
                    if !hasCompletedIntroOnboarding {
                        dismissWindow(id: appModel.menuWindowID)
                    }
                }
                .onOpenURL { url in
                    // Queued until the intro completes (the auto-opener is
                    // gated on it), then drained when the menu window mounts.
                    appModel.openExternalFile(url)
                }
        }
        .defaultSize(width: 880, height: 660)
        .windowResizability(.contentMinSize)
        .defaultLaunchBehavior(hasCompletedIntroOnboarding ? .suppressed : .presented)
        .restorationBehavior(.disabled)

        // Music Library pop-out window
        Window("Music Library", id: AppModel.libraryWindowID) {
            MusicLibraryWindow()
                .environment(appModel)
        }
        .defaultSize(width: 500, height: 700)
        .windowResizability(.contentMinSize)

        // Fractal Browser pop-out window (family-focused switcher + historical info)
        Window("Fractal Browser", id: AppModel.fractalBrowserWindowID) {
            FractalBrowserWindow()
                .environment(appModel)
        }
        .defaultSize(width: 980, height: 700)
        .defaultWindowPlacement { _, context in
            if let anchorWindow = context.windows.first(where: { $0.id == appModel.menuWindowID }) ?? context.windows.first {
                return WindowPlacement(.trailing(anchorWindow))
            }
            return WindowPlacement(nil)
        }
        .windowResizability(.contentMinSize)

        Window("Animation Editor", id: AppModel.animationEditorWindowID) {
            AnimationEditorWindowView()
                .environment(appModel)
        }
        .defaultSize(width: 1080, height: 760)
        .defaultWindowPlacement { _, context in
            if let anchorWindow = context.windows.first(where: { $0.id == appModel.menuWindowID }) ?? context.windows.first {
                return WindowPlacement(.trailing(anchorWindow))
            }
            return WindowPlacement(nil)
        }
        .windowResizability(.contentMinSize)

        ImmersiveSpace(id: appModel.immersiveSpaceID) {
            CompositorLayer(configuration: ContentStageConfiguration()) { @MainActor layerRenderer in
                Renderer.startRenderLoop(layerRenderer, appModel: appModel)
            }
        }
        #if targetEnvironment(simulator)
        // The visionOS simulator offers no drawable render-context stencil
        // format, and a space that declares `.progressive` must present every
        // frame through a render context (CompositorServices aborts otherwise).
        // Simulator builds therefore use `.full` in place of progressive; the
        // Passthrough switch still selects Mixed.
        .immersionStyle(
            selection: Binding(
                get: { () -> any ImmersionStyle in
                    if appModel.immersionStylePreference == .mixed { return .mixed }
                    return .full
                },
                set: { _ in }
            ),
            in: .full, .mixed
        )
        #else
        // The selection follows the effective Passthrough setting (off = Immersive, on = Mixed).
        // Immersive = progressive style starting fully immersed; the Digital
        // Crown dials the portal continuously between full and window size (the compositor's
        // portal mask is encoded by Renderer.encodeDrawableRenderContextPass).
        // Mixed has no portal — the scene composites over passthrough (miss
        // rays write alpha 0). The picker is authoritative: compositor writes
        // must not silently replace the mode the user selected.
        .immersionStyle(
            selection: Binding(
                get: { () -> any ImmersionStyle in
                    switch appModel.immersionStylePreference {
                    case .immersive:
                        if appModel.usesFullImmersionUntilRelaunch { return .full }
                        return .progressive(MetalProjectTestApp.immersionCrownRange, initialAmount: 1.0)
                    case .mixed:
                        return .mixed
                    }
                },
                // SwiftUI writes this binding while constructing or reconciling
                // the immersive stage. Those writes describe compositor state,
                // not an explicit user choice; accepting them made Mixed snap
                // back to Immersive. The in-app Passthrough switch writes
                // `immersionStylePreference` directly.
                set: { _ in }
            ),
            in: .progressive, .mixed, .full
        )
        #endif
        .upperLimbVisibility(.visible)
        .persistentSystemOverlays(.hidden)
        .onChange(of: appModel.immersiveSpaceState) { oldValue, newValue in
            if newValue == .closed {
                appModel.usesFullImmersionUntilRelaunch = false
                appModel.cancelActiveRenderLoop()
                if appModel.isSpatialMenuVisible {
                    appModel.setSpatialMenuVisible(false)
                }
                // PGO: capture render-path coverage at the moment the
                // immersive space tears down — the data a profiling run is
                // really after. No-op when not instrumented.
                PGOProfile.flush()
            }

            // When exiting immersive mode, ensure window is visible and populated
            if oldValue == .open && (newValue == .closed || newValue == .inTransition) {
                Task { @MainActor in
                    // Small delay to let the transition complete
                    try? await Task.sleep(for: .milliseconds(100))
                    appModel.ensureWindowContentVisible()
                    // Re-open the menu window to ensure it's in front
                    // (never ahead of an unfinished first-launch intro).
                    if hasCompletedIntroOnboarding {
                        openWindow(id: appModel.menuWindowID, value: AppModel.menuWindowValue)
                    }
                }
            }
        }
        .onChange(of: scenePhase) { _, newPhase in
            AppLifecycle.transition(to: newPhase, appModel: appModel)
            if newPhase == .active {
                appModel.ensureWindowContentVisible()
            } else if newPhase == .background {
                // No-op outside instrumented PGO builds.
                PGOProfile.flush()
            }
        }
    }
}
#endif
