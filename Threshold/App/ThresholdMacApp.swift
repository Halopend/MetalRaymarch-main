#if os(macOS)
import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Asks what to do with scenes that have unsaved edits before the app quits,
/// whichever way the quit comes (menu, Dock, logout).
@MainActor
final class ThresholdMacAppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        AppModel.shared?.terminationReply() ?? .terminateNow
    }
}

@main
struct ThresholdMacApp: App {
    @NSApplicationDelegateAdaptor(ThresholdMacAppDelegate.self) private var appDelegate
    @State private var appModel = AppModel()
    @Environment(\.scenePhase) private var scenePhase

    init() {
        #if DEBUG
        MetalPerformanceHUD.enable()
        #endif
        // Headless offscreen perf sweep (THRESHOLD_BENCHMARK=1). Launched from
        // init because background benchmark runs do not materialize a window.
        if BenchmarkMode.isActive {
            #if DEBUG || THRESHOLD_TESTING
            // Hermetic store root for benchmark runs. Unsigned debug builds
            // cannot resolve the iCloud ubiquity container, so an iCloud-mode
            // user store silently vanishes from the harness catalog. The gate
            // stages its benchmark scenes into a temp store and points the app
            // at it here — before AppModel/PresetManager first resolve a root.
            if let root = ProcessInfo.processInfo.environment["THRESHOLD_BENCHMARK_STORE_ROOT"] {
                StorageLocation.shared.testRootOverride = URL(fileURLWithPath: root, isDirectory: true)
            }
            #endif
            let model = AppModel()
            _appModel = State(initialValue: model)
            Task { @MainActor in
                await MacBenchmarkHarness.run(appModel: model)
            }
        }
    }

    /// True for the unit-test host and for the offscreen benchmark harness.
    /// The harness renders into its own offscreen targets; a window that does
    /// materialize runs a second renderer on the same settings (target
    /// smoothing, orbit, pointer input), which made launches measure and
    /// capture different scene states.
    /// Launch-constant (the environment and BenchmarkMode.isActive are fixed
    /// for the process), so it is computed once instead of rebuilding the
    /// environment dictionary on each of the body's reads.
    private static let isHeadlessTestHost: Bool =
        ProcessInfo.processInfo.environment["THRESHOLD_HEADLESS_TEST_HOST"] == "1"
            || BenchmarkMode.isActive
    private var isHeadlessTestHost: Bool { Self.isHeadlessTestHost }

    var body: some Scene {
        Window("Threshold", id: appModel.menuWindowID) {
            if !isHeadlessTestHost {
                ThresholdMacRootView()
                    .environment(appModel)
                    .onOpenURL { url in
                        appModel.openExternalFile(url)
                    }
            }
        }
        .defaultLaunchBehavior(isHeadlessTestHost ? .suppressed : .automatic)
        .restorationBehavior(isHeadlessTestHost ? .disabled : .automatic)
        .defaultSize(width: 1780, height: 920)
        .windowResizability(.contentMinSize)
        .onChange(of: scenePhase) { _, newPhase in
            AppLifecycle.transition(
                to: newPhase,
                appModel: appModel,
                keepActiveInBackground: BenchmarkMode.isActive
                    || BenchmarkMode.keepsLiveRenderInBackground
            )
        }
        // Breakout controls window — the same control panel that slides over
        // the render view, hosted in its own window so it can live on another
        // screen (or beside the render window) without covering the fractal.
        Window("Threshold Controls", id: AppModel.controlsWindowID) {
            ThresholdControlsWindowView()
                .environment(appModel)
        }
        .defaultLaunchBehavior(isHeadlessTestHost ? .suppressed : .automatic)
        .restorationBehavior(isHeadlessTestHost ? .disabled : .automatic)
        .defaultSize(width: 1040, height: 820)
        .windowResizability(.contentMinSize)
        .windowToolbarStyle(.unified(showsTitle: false))

        // A real utility window backs every Animation Editor affordance in the
        // control panel. Previously those buttons called openWindow(id:) for an
        // id that was only registered by the visionOS app, so they silently did
        // nothing on macOS.
        Window("Animation Editor", id: AppModel.animationEditorWindowID) {
            AnimationEditorWindowView()
                .environment(appModel)
        }
        .defaultLaunchBehavior(isHeadlessTestHost ? .suppressed : .automatic)
        .restorationBehavior(isHeadlessTestHost ? .disabled : .automatic)
        .defaultSize(width: 1120, height: 760)
        .windowResizability(.contentMinSize)

        Window("Welcome", id: AppModel.onboardingWindowID) {
            FirstLaunchWindowView()
                .environment(appModel)
        }
        .defaultLaunchBehavior(isHeadlessTestHost ? .suppressed : .automatic)
        .restorationBehavior(isHeadlessTestHost ? .disabled : .automatic)
        .defaultSize(width: 780, height: 600)
        .windowResizability(.contentSize)
        // On first launch the safety flow is already presented as a mandatory
        // sheet. Do not open or restore a second Welcome window behind it.
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)

        // Live formula editor: its own window so the fractal viewport stays
        // visible while typing — sliders regenerate per keystroke, the shader
        // swaps in a debounce later.
        Window("Metal Studio", id: AppModel.formulaEditorWindowID) {
            FormulaEditorWindowView()
                .environment(appModel)
        }
        .defaultLaunchBehavior(isHeadlessTestHost ? .suppressed : .automatic)
        .restorationBehavior(isHeadlessTestHost ? .disabled : .automatic)
        .defaultSize(width: 1180, height: 720)
        .windowResizability(.contentMinSize)

        .commands {
            // The first-launch safety flow is a non-dismissible sheet. Keep an
            // explicit, always-available quit command in the app menu so the
            // required acknowledgement cannot trap users in the app.
            CommandGroup(replacing: .appTermination) {
                Button("Quit Threshold") {
                    NSApp.terminate(nil)
                }
                .keyboardShortcut("q", modifiers: .command)
            }

            CommandGroup(after: .newItem) {
                Button("Open Scene…") {
                    openScene()
                }
                .keyboardShortcut("o", modifiers: .command)
            }

            CommandGroup(replacing: .saveItem) {
                Button("Save as New Scene…") {
                    appModel.openNewSceneEditorHandler?()
                }
                .keyboardShortcut("s", modifiers: .command)
                    .disabled(appModel.openNewSceneEditorHandler == nil)
            }

            CommandMenu("Navigate") {
                Button("Find Controls…") {
                    appModel.openControlFinderHandler?()
                }
                .keyboardShortcut("k", modifiers: .command)
                .disabled(appModel.openControlFinderHandler == nil)
            }
        }
    }

    private func openScene() {
        let panel = NSOpenPanel()
        panel.title = "Open Scene"
        panel.message = String(localized: "Choose a Threshold scene file.")
        panel.prompt = "Open"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [UTType(exportedAs: "com.puppypower.threshold.scene")]

        guard panel.runModal() == .OK, let url = panel.url else { return }
        appModel.openExternalFile(url)
    }
}

private struct ThresholdControlsWindowView: View {
    @Environment(AppModel.self) private var appModel
    @Environment(\.dismissWindow) private var dismissWindow
    @State private var appearanceGeneration: UInt?
    private var panelBackground = ControlPanelBackground()

    var body: some View {
        ZStack(alignment: .topLeading) {
            ContentView(handlesStorageChoice: false, hostsSceneEditsReview: false,
                        dockInTitleBar: true)

            ViewportChromeShortcutMonitor {
                // Recording mode is owned by the render window's root view;
                // with no viewport mounted there is nothing to record and no
                // monitor left anywhere to toggle back out.
                guard appModel.isRootRenderViewMounted else { return }
                appModel.toggleViewportChromeVisibility()
            }
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
        }
        .frame(minWidth: 980, minHeight: 576)
        .background { StoplightSlideIn() }
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .modifier(ControlsWindowBackground(seeThrough: panelBackground.replacesSystemSurface))
        .onAppear {
            // A Window-menu request (or an in-flight open request) must not
            // punch through recording mode after its hide transition has won.
            guard !appModel.isViewportChromeHidden else {
                guard appModel.isRootRenderViewMounted else {
                    // Recording mode outlived the render window (its owner).
                    // Self-heal instead of flash-dismissing every reopen of
                    // the only window the user can still summon.
                    appModel.isViewportChromeHidden = false
                    appearanceGeneration = appModel.controlsWindowDidAppear()
                    return
                }
                appModel.requestControlsWindowDismissal()
                dismissWindow(id: AppModel.controlsWindowID)
                return
            }
            appearanceGeneration = appModel.controlsWindowDidAppear()
        }
        .onDisappear {
            appModel.controlsWindowDidDisappear(generation: appearanceGeneration)
            appearanceGeneration = nil
        }
        .onChange(of: appModel.isViewportChromeHidden) { _, isHidden in
            if isHidden {
                appModel.requestControlsWindowDismissal()
                dismissWindow(id: AppModel.controlsWindowID)
            }
        }
    }
}

/// The detached controls window's background, carried up under the title bar
/// so the tabs there sit on the same surface as the controls. Custom or Glass
/// also clears the window, so a see-through fill shows what is behind it.
private struct ControlsWindowBackground: ViewModifier {
    let seeThrough: Bool

    func body(content: Content) -> some View {
        if seeThrough {
            content
                .controlPanelSurface(in: Rectangle(), system: Color(nsColor: .windowBackgroundColor),
                                     extendsUnder: .top)
                .containerBackground(Color.clear, for: .window)
        } else {
            content
                .controlPanelSurface(in: Rectangle(), system: Color(nsColor: .windowBackgroundColor),
                                     extendsUnder: .top)
        }
    }
}

/// When the controls window opens, slides the stoplights from their usual
/// title-bar corner down into the tab row.
private struct StoplightSlideIn: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { SlideView(frame: .zero) }
    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class SlideView: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
            // Next turn of the run loop: the toolbar has placed the buttons.
            DispatchQueue.main.async {
                let kinds: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]
                let buttons = kinds.compactMap { window.standardWindowButton($0) }
                let homes = buttons.map(\.frame.origin)
                for (button, home) in zip(buttons, homes) {
                    button.setFrameOrigin(NSPoint(x: home.x - 11, y: home.y + 12))
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                    NSAnimationContext.runAnimationGroup { animation in
                        animation.duration = 0.35
                        animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                        for (button, home) in zip(buttons, homes) {
                            button.animator().setFrameOrigin(home)
                        }
                    }
                }
            }
        }
    }
}

/// Window-local, single-key shortcut for recording mode. A local event monitor
/// reaches both the Metal viewport and the radial controls without registering
/// a menu command that would steal H from editors elsewhere in the app.
private struct ViewportChromeShortcutMonitor: NSViewRepresentable {
    let onToggle: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onToggle: onToggle)
    }

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        context.coordinator.hostView = view
        context.coordinator.start()
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.hostView = nsView
        context.coordinator.onToggle = onToggle
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.stop()
    }

    @MainActor
    final class Coordinator {
        weak var hostView: NSView?
        var onToggle: () -> Void
        private var monitor: Any?

        init(onToggle: @escaping () -> Void) {
            self.onToggle = onToggle
        }

        func start() {
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self,
                      let hostWindow = hostView?.window,
                      event.window === hostWindow,
                      event.charactersIgnoringModifiers?.lowercased() == "h",
                      event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty
                else { return event }

                // Text fields and source editors must receive literal H input.
                if hostWindow.firstResponder is NSTextView || hostWindow.firstResponder is NSTextField {
                    return event
                }

                // Consume repeat events without retriggering the toggle.
                guard !event.isARepeat else { return nil }
                onToggle()
                return nil
            }
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }
    }
}

/// Window-local, unmodified shortcuts for the three most-used control
/// destinations. Keeping these in a local monitor (instead of app menu key
/// equivalents) lets text fields and the formula source editor type P/F/R
/// normally.
private struct ImportantSceneShortcutMonitor: NSViewRepresentable {
    let onParameters: () -> Void
    let onFormula: () -> Void
    let onRadialMenu: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(
            onParameters: onParameters,
            onFormula: onFormula,
            onRadialMenu: onRadialMenu
        )
    }

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        context.coordinator.hostView = view
        context.coordinator.start()
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.hostView = nsView
        context.coordinator.onParameters = onParameters
        context.coordinator.onFormula = onFormula
        context.coordinator.onRadialMenu = onRadialMenu
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.stop()
    }

    @MainActor
    final class Coordinator {
        weak var hostView: NSView?
        var onParameters: () -> Void
        var onFormula: () -> Void
        var onRadialMenu: () -> Void
        private var monitor: Any?

        init(
            onParameters: @escaping () -> Void,
            onFormula: @escaping () -> Void,
            onRadialMenu: @escaping () -> Void
        ) {
            self.onParameters = onParameters
            self.onFormula = onFormula
            self.onRadialMenu = onRadialMenu
        }

        func start() {
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self,
                      let hostWindow = hostView?.window,
                      event.window === hostWindow,
                      event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty,
                      let key = event.charactersIgnoringModifiers?.lowercased()
                else { return event }

                if hostWindow.firstResponder is NSTextView || hostWindow.firstResponder is NSTextField {
                    return event
                }

                guard !event.isARepeat else {
                    return ["p", "f", "r"].contains(key) ? nil : event
                }

                switch key {
                case "p": onParameters()
                case "f": onFormula()
                case "r": onRadialMenu()
                default: return event
                }
                return nil
            }
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }
    }
}

/// Mutable timestamp box for the viewport HUD idle fade. Deliberately not
/// @Observable: nothing renders from it, so writes must not invalidate views.
private final class ViewportHUDActivityClock {
    var last: TimeInterval = ProcessInfo.processInfo.systemUptime
}

private struct ThresholdMacRootView: View {
    @Environment(AppModel.self) private var appModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow

    @State private var isControlsPinnedOpen = false
    @State private var isHoverVisible = false
    @State private var isPaneHovering = false
    @State private var isEdgeRevealHovering = false
    /// Set on close: the close button sits inside the reveal edge, so edge
    /// hover stays off until the pointer has left that strip.
    @State private var isEdgeRevealSuppressed = false
    /// A camera drag, scroll or pinch is under way; the panel steps aside.
    @State private var isViewportInteracting = false
    @State private var radialMenu = RadialMenuModel(interactionProfile: .pointer)
    @State private var isShiftPressed = false
    /// Live parameter mirror backing the launcher's hierarchy sliders. Synced
    /// only while the launcher is visible (each live cache costs a 0.5s
    /// main-thread timer), following the ContentView start/stopSync pattern.
    private var radialCache: ControlStateStore { appModel.controlStateStore }
    @State private var activeMenuTrackingCount = 0
    @State private var pendingAutoHide: DispatchWorkItem?
    @State private var pendingRadialReveal: DispatchWorkItem?
    @State private var isViewportHUDVisible = true
    /// Last pointer-activity time, held in a plain (non-observable) box so the
    /// per-mouse-move write does not invalidate this root view; only the hide
    /// work item reads it.
    @State private var viewportHUDActivity = ViewportHUDActivityClock()
    @State private var pendingViewportHUDHide: DispatchWorkItem?
    @State private var isControlFinderPresented = false
    @State private var radialRestoreAnchor: CGPoint?
    @State private var radialRestorePath: [String] = []
    @State private var sliderPreview = ParameterSliderPreview()
    @State private var sceneFeedback = SceneNavigationFeedbackPresentation()
    @AppStorage("MacTabLauncher.style") private var launcherStyle: NavigationPresentationStyle = .controlPanel
    @AppStorage("RadialMenu.enabled") private var radialMenuEnabled = false
    @AppStorage("ContentView.showFPSInHUD") private var showFPSInHUD = false
    @AppStorage("MacTabLauncher.curvature") private var launcherCurvature: Double = 0.82
    @AppStorage("hasCompletedIntroOnboarding") private var hasCompletedIntroOnboarding = false
    @State private var showStorageChoice = false

    private var radialActiveWorkspaceRoute: AppRoute {
        if appModel.navigationStore.currentRoute.workspaceRoot != nil {
            return appModel.navigationStore.currentRoute
        }
        return appModel.navigationStore.state.returnRoute ?? .explore(.jumpingOff)
    }

    private var radialWorkspaceRoot: WorkspaceRoot {
        radialActiveWorkspaceRoute.workspaceRoot ?? .explore
    }

    private let contentMinimumSize = CGSize(width: 980, height: 576)
    private let minimumWindowSize = CGSize(width: 1440, height: 640)
    private let panelPreferredWidth: CGFloat = 1040
    private let radialContentPanelPreferredWidth: CGFloat = 840
    private let minimumVisibleViewportWidth: CGFloat = 360
    private let panelPadding: CGFloat = 14
    private let edgeRevealWidth: CGFloat = 46
    private let edgeRevealDelay: TimeInterval = 0.10
    private let autoHideDelay: TimeInterval = 0.22
    private let viewportHUDIdleDelay: TimeInterval = 2.5
    private let panelAnimation = MenuChrome.panelSpring

    private var hasDetachedControls: Bool {
        appModel.isControlsWindowOpen || appModel.isControlsWindowRequested
    }

    private var shouldShowControls: Bool {
        guard !appModel.isViewportChromeHidden, !(FormulaStepsMode.shared.isOn && FormulaStepsMode.shared.isOutside && appModel.pendingExternalImport == nil) else { return false }
        // An import confirmation must stay reachable. If a
        // detached controls window is already hosting it, avoid mounting a
        // duplicate panel in the viewport.
        if appModel.pendingExternalImport != nil && !hasDetachedControls {
            return true
        }
        // Separate Window mode never mounts a second copy over the viewport,
        // even during menu tracking or a stale pin state.
        guard launcherStyle != .separateWindow else { return false }
        // While the controls are broken out into their own window, never show
        // the slide-over sidebar — otherwise the panel appears twice. (The breakout
        // window hosts its own ContentView, so the import sheet below shows there.)
        guard !hasDetachedControls else { return false }
        // While the launcher is up the slide-over panel stays put: quick-input
        // drags mark menu interaction active, which must not summon the panel
        // over the rings mid-adjustment. An explicit pin still wins.
        if radialMenu.isPresented { return isControlsPinnedOpen }
        return isControlsPinnedOpen || isHoverVisible || appModel.isMenuInteractionActive || activeMenuTrackingCount > 0
    }

    private var feedbackLayer: SceneNavigationFeedbackLayer {
        SceneNavigationFeedbackLayer(
            presentation: sceneFeedback,
            isPanelVisible: shouldShowControls || radialMenu.isPresented,
            isObscured: radialMenu.isPresented,
            instruction: String(localized: "Arrow keys · Swipe card"),
            bottomPadding: panelPadding
        )
    }

    private var motionSensitivePanelAnimation: Animation? {
        reduceMotion ? nil : panelAnimation
    }

    private var panelTransition: AnyTransition {
        reduceMotion ? .opacity : .move(edge: .trailing).combined(with: .opacity)
    }

    var body: some View {
        GeometryReader { proxy in
            let controlsWidth = controlsPanelWidth(for: proxy.size)

            ZStack(alignment: .topTrailing) {
                ThresholdMacRenderView(
                    appModel: appModel,
                    allowsPointerRadialPassthrough: isShiftPressed
                )
                    .frame(minWidth: minimumWindowSize.width, minHeight: minimumWindowSize.height)
                    .background(Color.black)
                    .ignoresSafeArea()

                feedbackLayer
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)

                if FormulaStepsMode.shared.isInScene, !appModel.isViewportChromeHidden {
                    FormulaStepsBar()
                        .padding(.bottom, panelPadding)
                        .padding(.trailing, shouldShowControls ? controlsWidth : 0)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                }

                if launcherStyle == .radial && radialMenu.isPresented && !hasDetachedControls
                    && !appModel.isViewportChromeHidden {
                    RadialMenu(
                        size: proxy.size,
                        pointerAnchor: radialMenu.anchor,
                        curvature: $launcherCurvature,
                        projection: radialProjection,
                        interactionProfile: radialMenu.interactionProfile,
                        layout: .radial,
                        allowsPresentationSelection: true,
                        path: Binding(
                            get: { radialMenu.path },
                            set: { radialMenu.path = $0 }
                        ),
                        sceneAccent: RadialMenuSceneAccent.color(from: appModel.renderSettings.gradientColorMap),
                        quickAccessShortcuts: RadialMenuProjectionFactory.quickAccessShortcuts(
                            pinnedRouteIDs: appModel.navigationStore.pinnedRouteIDs,
                            selectedRoute: appModel.navigationStore.currentRoute
                        ),
                        suspendsHoverNavigation: isShiftPressed,
                        hoveredSlider: Binding(
                            get: { radialMenu.hoveredSlider },
                            set: { radialMenu.hoveredSlider = $0 }
                        ),
                        onSliderEditingChanged: { editing in
                            if editing {
                                appModel.beginMenuAdjustment()
                            } else {
                                appModel.endMenuAdjustment()
                            }
                        },
                        onSelectPresentation: { style in
                            launcherStyle = style
                        },
                        onActivateQuickAccess: { route in
                            activateRadialTarget(.route(route))
                        },
                        onDismiss: {
                            hideRadialTabs(animated: true)
                        }
                    )
                    .opacity(isShiftPressed ? 0.16 : 1)
                    .allowsHitTesting(!isShiftPressed)
                    .animation(.easeOut(duration: 0.12), value: isShiftPressed)
                    .transition(.opacity)
                    .zIndex(2)
                }

                HStack(spacing: 0) {
                    Spacer(minLength: 0)

                    if shouldShowControls {
                        controlsHoverRegion(width: controlsWidth)
                            .padding(.vertical, panelPadding)
                            // Moved aside rather than removed, so scroll
                            // position and editor state survive the gesture.
                            .offset(x: isViewportInteracting && !reduceMotion
                                    ? controlsWidth + panelPadding : 0)
                            .opacity(isViewportInteracting ? 0 : 1)
                            .animation(motionSensitivePanelAnimation, value: isViewportInteracting)
                            .opacity(isShiftPressed ? 0.16 : 1)
                            .animation(.easeOut(duration: 0.12), value: isShiftPressed)
                            .transition(panelTransition)
                    }
                }
                .animation(motionSensitivePanelAnimation, value: shouldShowControls)
                .allowsHitTesting(shouldShowControls && !isViewportInteracting)

                // The pin toggles the slide-over sidebar, which doesn't exist while
                // the controls are broken out or recording mode is active.
                if !hasDetachedControls && !appModel.isViewportChromeHidden {
                    floatingToggle(windowSize: proxy.size)
                        .padding(.top, panelPadding)
                        .padding(.trailing, panelPadding)
                        .opacity(isViewportHUDVisible && !shouldShowControls ? 1 : 0)
                        .allowsHitTesting(isViewportHUDVisible && !shouldShowControls)
                        .accessibilityHidden(shouldShowControls)
                        .animation(viewportHUDAnimation, value: isViewportHUDVisible)
                }

                // Perf HUD (top-leading, opposite the pin button). Shows FPS
                // plus the continuous GPU-ms cost so acceleration tuning is
                // visible even when the frame rate is pinned by the display
                // refresh. Pinned up through the startup shader compile —
                // watching the meter recover as pipelines land is the whole
                // point during warmup — then it fades out shortly after the
                // compile completes (the completion handler below re-marks
                // HUD activity, handing it back to the shared idle fade).
                // Compile progress sits under it, and shows on its own while
                // the meter is off or faded.
                if !appModel.isViewportChromeHidden {
                    VStack(alignment: .leading, spacing: 6) {
                        if showFPSInHUD && !hasDetachedControls && isFPSMeterVisible {
                            FPSIndicatorView().transition(.opacity)
                                .allowsHitTesting(false)
                        }
                        ShaderCompileStatusView()
                    }
                        .environment(appModel)
                        .padding(.top, panelPadding)
                        .padding(.leading, panelPadding)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .animation(viewportHUDAnimation, value: isViewportHUDVisible)
                        .animation(viewportHUDAnimation, value: appModel.rendererStartupWarmupComplete)
                }

                EngineNoticeView()

                if FormulaStepsMode.shared.isOn, FormulaStepsMode.shared.isOutside {
                    FormulaStepsWorkspace().transition(.opacity).zIndex(5)
                }

                MacRadialInputMonitor(
                    isPressed: $isShiftPressed,
                    isRadialVisible: radialMenu.isPresented,
                    onMouseMoved: { location in
                        noteViewportHUDActivity()
                        handleWindowMouseMoved(location, windowSize: proxy.size)
                    },
                    onTwoFingerSwipeUp: {
                        hideRadialTabs(animated: true)
                    },
                    isPointerOverSlider: { locationInWindow in
                        // Geometric check: hover-exit events can be dropped, so a
                        // stale hovered id must not hijack scrolls window-wide.
                        // Shift-peek makes the faded pills inert.
                        guard !isShiftPressed, let hovered = radialMenu.hoveredSlider else { return false }
                        let point = CGPoint(
                            x: locationInWindow.x,
                            y: proxy.size.height - locationInWindow.y
                        )
                        return hovered.frame.contains(point)
                    },
                    isPointerOverWindowDragHandle: { locationInWindow in
                        guard radialMenu.isPresented, !isShiftPressed else { return false }
                        let point = CGPoint(
                            x: locationInWindow.x,
                            y: proxy.size.height - locationInWindow.y
                        )
                        return RadialMenu.windowDragHandleFrame(
                            size: proxy.size,
                            pointerAnchor: radialMenu.anchor
                        ).contains(point)
                    },
                    onSliderScroll: { upwardDelta in
                        applyRadialSliderScroll(upwardDelta)
                    }
                )
                    .frame(width: 0, height: 0)
                    .allowsHitTesting(false)

                ViewportChromeShortcutMonitor {
                    appModel.toggleViewportChromeVisibility()
                }
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)

                ImportantSceneShortcutMonitor(
                    onParameters: {
                        openImportantScene(.input(.parameters))
                    },
                    onFormula: {
                        openImportantScene(.shape(.formula))
                    },
                    onRadialMenu: {
                        toggleRadialShortcut(windowSize: proxy.size)
                    }
                )
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)
            }
            .sceneNavigationFeedbackOverlay(feedbackLayer)
            .overlay(alignment: .bottomLeading) {
                LibraryLoadingOverlay(insets: EdgeInsets(
                    top: 0, leading: panelPadding, bottom: panelPadding, trailing: 0))
            }
            .frame(minWidth: minimumWindowSize.width, minHeight: minimumWindowSize.height)
            .onReceive(
                NotificationCenter.default.publisher(
                    for: ThresholdMacInteractiveView.didClickViewportNotification
                )
            ) { notification in
                guard let value = notification.userInfo?[ThresholdMacInteractiveView.clickLocationUserInfoKey] as? NSValue else {
                    return
                }
                handleViewportClick(
                    anchor: CGPoint(
                        x: value.pointValue.x,
                        y: proxy.size.height - value.pointValue.y
                    ),
                    windowSize: proxy.size
                )
            }
            .onReceive(
                NotificationCenter.default.publisher(
                    for: ThresholdMacInteractiveView.didChangeInteractionNotification
                )
            ) { notification in
                isViewportInteracting = notification.userInfo?[
                    ThresholdMacInteractiveView.isInteractingUserInfoKey
                ] as? Bool ?? false
            }
            .onChange(of: appModel.isViewportChromeHidden) { _, isHidden in
                // Inside the GeometryReader so the exit path can re-clamp the
                // stashed radial anchor against the size the window has NOW —
                // it may have been resized while the chrome was hidden.
                applyViewportChromeVisibility(isHidden: isHidden, windowSize: proxy.size)
            }
        }
        .frame(minWidth: minimumWindowSize.width, minHeight: minimumWindowSize.height)
        .sheet(isPresented: $isControlFinderPresented) {
            ControlFinderView(
                profile: appModel.platformProfile,
                onSelect: navigateFromControlFinder,
                onDismiss: { isControlFinderPresented = false }
            )
        }
        .sheet(isPresented: Binding(
            get: { !hasCompletedIntroOnboarding },
            set: { _ in }
        )) {
            FirstLaunchWindowView()
                .environment(appModel)
                .interactiveDismissDisabled()
        }
        .onAppear {
            appModel.isRootRenderViewMounted = true
            if hasCompletedIntroOnboarding && !StorageLocation.shared.hasChosenMode {
                showStorageChoice = true
            }
            if !radialMenuEnabled && launcherStyle == .radial {
                launcherStyle = .controlPanel
            }
            Task { @MainActor in
                await appModel.startMicrophoneAtLaunchIfEnabled()
            }
            appModel.openControlFinderHandler = {
                isControlFinderPresented = true
            }
            if launcherStyle == .separateWindow && !appModel.isViewportChromeHidden {
                presentControlsWindow()
            }
            noteViewportHUDActivity()
        }
        .onChange(of: appModel.isMenuInteractionActive) { _, _ in
            updateAutoHideState(animated: true)
        }
        .onChange(of: appModel.rendererStartupWarmupComplete) { _, isComplete in
            // The startup shader compile just finished: the FPS capsule has
            // shown the frame-rate recovery, so hand it to the shared HUD
            // idle fade — it drops out `viewportHUDIdleDelay` from now (or
            // from the last pointer activity, whichever is later).
            if isComplete { noteViewportHUDActivity() }
        }
        .onChange(of: launcherStyle) { _, style in
            applyNavigationStyle(style)
        }
        .onChange(of: radialMenuEnabled) { _, isEnabled in
            if isEnabled {
                launcherStyle = .radial
            } else if launcherStyle == .radial {
                launcherStyle = .controlPanel
            }
        }
        .onSceneLoadAutoHide {
            // A scene chosen from the radial-launched browser has completed
            // the launcher interaction, so always remove its outer layers.
            // The full controls panel is a separate policy and still respects
            // an explicit pin.
            hideRadialTabs(animated: false)
            guard !isControlsPinnedOpen else { return }
            pendingAutoHide?.cancel()
            pendingAutoHide = nil
            setHoverVisible(false, animated: true)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSMenu.didBeginTrackingNotification)) { _ in
            activeMenuTrackingCount += 1
            showControls(animated: true)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSMenu.didEndTrackingNotification)) { _ in
            activeMenuTrackingCount = max(0, activeMenuTrackingCount - 1)
            updateAutoHideState(animated: true)
        }
        .onChange(of: appModel.isControlsWindowOpen) { _, isOpen in
            if !isOpen,
               appModel.isControlsWindowRequested,
               !appModel.isViewportChromeHidden {
                // A late disappearance from an older hide transition must not
                // cancel a newer show request for this singleton Window scene.
                DispatchQueue.main.async {
                    guard appModel.isControlsWindowRequested,
                          !appModel.isViewportChromeHidden else { return }
                    openWindow(id: AppModel.controlsWindowID)
                }
            }
            // The breakout window unmounts the launcher; without this the
            // session (cache sync timer, scroll-consuming monitor state, stale
            // browse path) would silently outlive it and ghost-remount later.
            if isOpen { hideRadialTabs(animated: false) }
        }
        .onChange(of: appModel.pendingExternalImport != nil) { _, isPending in
            // Opening a file is an explicit interruption to recording. Leave
            // the clean view so its confirmation sheet has a mounted host.
            if isPending && appModel.isViewportChromeHidden {
                appModel.isViewportChromeHidden = false
            }
        }
        .onChange(of: hasCompletedIntroOnboarding) { _, completed in
            guard completed, !StorageLocation.shared.hasChosenMode else { return }
            Task { @MainActor in
                await Task.yield()
                showStorageChoice = true
            }
        }
        // The unsaved scene changes sheet lives here, on the window that is
        // always mounted, not on the hover panel (see ContentView).
        .sheet(isPresented: Binding(
            get: { appModel.isSceneEditsReviewPresented },
            set: { appModel.isSceneEditsReviewPresented = $0 }
        )) {
            PendingSceneEditsView()
                .environment(appModel)
        }
        .modifier(SceneEditModePrompts())
        .onAppear { appModel.sceneEditsReviewHosts += 1 }
        .onDisappear { appModel.sceneEditsReviewHosts -= 1 }
        .sheet(isPresented: $showStorageChoice) {
            StorageModeChoiceSheet { chosen in
                if chosen != StorageLocation.shared.mode {
                    appModel.switchStorageMode(to: chosen)
                } else {
                    StorageLocation.shared.markModeChosen()
                }
                showStorageChoice = false
            }
            .interactiveDismissDisabled(true)
        }
        .onDisappear {
            appModel.isRootRenderViewMounted = false
            // Recording mode must not outlive the viewport it records: with
            // this view unmounted there is no H monitor, restore logic, or
            // exit affordance left to leave it.
            appModel.isViewportChromeHidden = false
            appModel.openControlFinderHandler = nil
            pendingAutoHide?.cancel()
            pendingAutoHide = nil
            pendingRadialReveal?.cancel()
            pendingRadialReveal = nil
            pendingViewportHUDHide?.cancel()
            pendingViewportHUDHide = nil
            endRadialSession()
        }
    }

    private var viewportHUDAnimation: Animation? {
        reduceMotion ? nil : .easeInOut(duration: 0.28)
    }

    /// The FPS capsule stays visible through the startup shader compile
    /// regardless of pointer idle, then falls back to the shared HUD idle
    /// fade shortly after the compile completes.
    private var isFPSMeterVisible: Bool {
        isViewportHUDVisible || !appModel.rendererStartupWarmupComplete
    }

    /// Keeps the lightweight viewport affordances available while the pointer is
    /// active, then gets them out of the way once the user settles on the artwork.
    /// One pending work item re-checks the latest activity time instead of
    /// cancelling and allocating a new item for every high-frequency mouse event.
    private func noteViewportHUDActivity() {
        viewportHUDActivity.last = ProcessInfo.processInfo.systemUptime
        if !isViewportHUDVisible {
            withAnimation(viewportHUDAnimation) {
                isViewportHUDVisible = true
            }
        }
        scheduleViewportHUDHideIfNeeded()
    }

    private func scheduleViewportHUDHideIfNeeded(after delay: TimeInterval? = nil) {
        guard pendingViewportHUDHide == nil else { return }

        let workItem = DispatchWorkItem {
            pendingViewportHUDHide = nil
            let idleTime = ProcessInfo.processInfo.systemUptime - viewportHUDActivity.last
            guard idleTime >= viewportHUDIdleDelay else {
                scheduleViewportHUDHideIfNeeded(after: viewportHUDIdleDelay - idleTime)
                return
            }
            withAnimation(viewportHUDAnimation) {
                isViewportHUDVisible = false
            }
        }
        pendingViewportHUDHide = workItem
        DispatchQueue.main.asyncAfter(
            deadline: .now() + (delay ?? viewportHUDIdleDelay),
            execute: workItem
        )
    }

    private var slideOverPanel: some View {
        ContentView(
            showsOuterNavigation: launcherStyle != .radial,
            handlesStorageChoice: false,
            hostsSceneEditsReview: false,
            onClose: closeControls
        )
            .environment(appModel)
            .environment(\.parameterSliderPreview, sliderPreview)
            .frame(maxHeight: .infinity)
            .controlPanelSurface(in: RoundedRectangle(cornerRadius: 22, style: .continuous),
                                 system: Color(nsColor: .windowBackgroundColor))
            .overlay(
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .modifier(ThresholdSliderFocusPresentation(preview: sliderPreview))
            // The panel stays mounted during the press so the isolate gesture
            // receives its release edge, while its visual chrome disappears.
            .opacity(appModel.isAudioReactivityIsolationPreviewActive ? 0 : 1)
    }

    private func controlsHoverRegion(width: CGFloat) -> some View {
        HStack(spacing: 0) {
            slideOverPanel
                .frame(width: width)

            Color.clear
                .frame(width: panelPadding)
        }
        .contentShape(Rectangle())
        .onHover(perform: handlePaneHover)
    }

    private func floatingToggle(windowSize: CGSize) -> some View {
        let title: String = {
            switch launcherStyle {
            case .separateWindow:
                return String(localized: "Open Controls")
            case .radial:
                return radialMenu.isPresented ? String(localized: "Hide Menu") : String(localized: "Menu")
            case .controlPanel:
                return shouldShowControls ? String(localized: "Hide Controls") : String(localized: "Controls")
            }
        }()

        return Button {
            toggleSelectedNavigation(windowSize: windowSize)
        } label: {
            Label(title.localizedDisplay, systemImage: launcherStyle.systemImage)
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 12)
                .frame(minHeight: 44)
                .foregroundStyle(radialMenu.isPresented ? Color.accentColor : Color.primary)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(radialMenu.isPresented ? "Hide radial menu (⌘.)" : "Open \(launcherStyle.displayName.lowercased()) (⌘.)")
        .keyboardShortcut(".", modifiers: .command)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.1), lineWidth: 1))
        .foregroundStyle(.primary)
        .accessibilityLabel(title)
        .accessibilityHint("Opens the Threshold control surface")
        .contextMenu {
            ForEach(NavigationPresentationStyle.allCases.filter { $0 != .radial || radialMenuEnabled }, id: \.self) { style in
                Button {
                    launcherStyle = style
                } label: {
                    Label(
                        style.displayName,
                        systemImage: launcherStyle == style ? "checkmark" : style.systemImage
                    )
                }
            }

            if launcherStyle != .separateWindow {
                Divider()

                Button(isControlsPinnedOpen ? "Unpin Control Panel" : "Pin Control Panel") {
                    toggleControlsPin()
                }
            }
        }
    }

    private func navigateFromControlFinder(_ destination: ControlFinderDestination) {
        // Choosing a destination is an explicit interruption to recording,
        // like an external import: otherwise the activation is invisible
        // (shouldShowControls stays false) and the pin latched below pops the
        // panel open only much later, on the next H press. Cancelling the
        // finder instead (Esc) keeps the clean recording view. The stashed
        // radial state is dropped so exiting recording here doesn't also
        // re-present the launcher over the destination panel.
        if appModel.isViewportChromeHidden {
            radialRestoreAnchor = nil
            radialRestorePath = []
            appModel.isViewportChromeHidden = false
        }
        hideRadialTabs(animated: false)
        withAnimation(motionSensitivePanelAnimation) {
            isControlsPinnedOpen = true
            switch destination.activate(in: appModel.navigationStore) {
            case .openAnimationEditor:
                if appModel.animationManager?.currentScene == nil {
                    appModel.animationManager?.currentScene = appModel.animationManager?.scenes.first
                }
                openWindow(id: AppModel.animationEditorWindowID)
            case nil, .toggleRadialMenu, .dismissRadialMenu, .resetViewport, .centerViewport,
                 .toggleAnimationPlayback, .selectRoute: break
            }
        }
    }

    private func handlePaneHover(_ hovering: Bool) {
        isPaneHovering = hovering
        if hovering {
            showControls(animated: true)
        } else {
            updateAutoHideState(animated: true)
        }
    }

    private func handleWindowMouseMoved(_ location: CGPoint, windowSize: CGSize) {
        guard !appModel.isViewportChromeHidden else { return }
        let isInsideRevealEdge = location.x >= windowSize.width - edgeRevealWidth
            && location.x <= windowSize.width + 2

        if radialMenu.isPresented {
            // Keep the launcher fixed after it opens. If the anchor follows the
            // pointer, every button moves away while the user approaches it and
            // the eventual click falls through to the viewport instead.
            isEdgeRevealHovering = isInsideRevealEdge
            pendingRadialReveal?.cancel()
            pendingRadialReveal = nil
            return
        }

        if !isInsideRevealEdge { isEdgeRevealSuppressed = false }

        guard isInsideRevealEdge, !isEdgeRevealSuppressed else {
            if isEdgeRevealHovering {
                isEdgeRevealHovering = false
                pendingRadialReveal?.cancel()
                pendingRadialReveal = nil
                updateAutoHideState(animated: true)
            }
            return
        }

        isEdgeRevealHovering = true
        radialMenu.anchor = clampedLauncherAnchor(
            CGPoint(x: location.x, y: windowSize.height - location.y),
            windowSize: windowSize
        )
        scheduleNavigationReveal()
    }

    /// A short dwell is enough to reveal navigation. The old implementation
    /// required additional rightward motion after the pointer had already
    /// reached the edge, which is impossible once the pointer is screen-clamped
    /// and made edge reveal feel intermittent.
    private func scheduleNavigationReveal() {
        guard launcherStyle != .separateWindow,
              !radialMenu.isPresented,
              pendingRadialReveal == nil,
              !shouldShowControls else { return }

        let workItem = DispatchWorkItem {
            pendingRadialReveal = nil
            guard !radialMenu.isPresented,
                  isEdgeRevealHovering,
                  !shouldShowControls else { return }

            if launcherStyle == .controlPanel {
                showControls(animated: true)
                return
            }

            guard launcherStyle == .radial else { return }

            guard beginRadialSession() else { return }
            let path = [Self.rootNodeID(for: radialWorkspaceRoot)]
            if reduceMotion {
                radialMenu.present(at: radialMenu.anchor, initialPath: path)
            } else {
                withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
                    radialMenu.present(at: radialMenu.anchor, initialPath: path)
                }
            }
        }
        pendingRadialReveal = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + edgeRevealDelay, execute: workItem)
    }

    private func hideRadialTabs(animated: Bool) {
        pendingRadialReveal?.cancel()
        pendingRadialReveal = nil
        guard radialMenu.isPresented else {
            // Also repair an interrupted presentation that claimed ownership
            // before its visible state was committed.
            endRadialSession()
            return
        }

        endRadialSession()
        if animated && !reduceMotion {
            withAnimation(.easeOut(duration: 0.14)) {
                radialMenu.dismiss()
            }
        } else {
            radialMenu.dismiss()
        }
    }

    /// Prepares the launcher's transient state for a reveal: browsing path at
    /// the committed dock tab, and a live slider cache. startSync is only safe
    /// to call once per session, so both reveal paths route through here while
    /// the launcher is still hidden.
    private func beginRadialSession() -> Bool {
        // Presentation requests can converge in the same run-loop turn (edge,
        // keyboard, and button). Treat an existing claim as the same session
        // instead of incrementing the ownership store's re-entrant count.
        if appModel.inputOwnershipStore.owner == .radialMenu { return true }
        guard appModel.inputOwnershipStore.claim(.radialMenu) else { return false }
        radialCache.startSync(with: appModel.renderSettings, appModel: appModel)
        return true
    }

    private func endRadialSession() {
        guard appModel.inputOwnershipStore.owner == .radialMenu else { return }
        appModel.inputOwnershipStore.release(.radialMenu)
        radialCache.stopSync()
    }

    // ═══════════════════════════════════════════════════════════════════════
    // MARK: Shared hierarchy → radial projection
    //
    // `NavigationHierarchy` owns the routes, labels, and ordering used by the
    // existing cross-platform grid. This host adapter supplies selection and
    // fallback actions; the radial model and renderer are shared with iPadOS.
    // ═══════════════════════════════════════════════════════════════════════

    static func rootNodeID(for root: WorkspaceRoot) -> String {
        NavigationHierarchy.rootID(for: root)
    }

    private var radialProjection: RadialNavigationProjection {
        // Memoized per STRUCTURE (route selection + fractal type + transform
        // revision + profile). Building the tree per body evaluation AND per
        // scroll tick (applyRadialSliderScroll) re-walked NavigationHierarchy,
        // re-decoded transformation-mode/unlock UserDefaults JSON, and
        // re-allocated every node + closure ~90×/s while scrolling a slider.
        // Live VALUES stay live through the node closures, so only structure
        // changes need a rebuild.
        let store = appModel.controlStateStore
        let nav = appModel.navigationStore.state
        let key = RadialProjectionCacheKey(
            currentRoute: nav.currentRoute,
            returnRoute: nav.returnRoute,
            pinnedRouteIDs: nav.pinnedRouteIDs,
            fractalType: store.fractalType,
            selectedPrimitive: store.selectedPrimitive,
            transformRevision: store.spaceWarpStructureRevision,
            profile: appModel.platformProfile
        )
        let memo = radialProjectionMemo
        if memo.key == key, let cached = memo.projection {
            return cached
        }
        let fresh = RadialMenuProjectionFactory.make(
            appModel: appModel,
            allowsCustomScenes: true,
            onActivate: activateRadialTarget
        )
        memo.key = key
        memo.projection = fresh
        return fresh
    }

    /// Reference-type memo so body evaluations and scroll ticks share one
    /// built projection without triggering SwiftUI invalidation.
    @State private var radialProjectionMemo = RadialProjectionMemo()

    private final class RadialProjectionMemo {
        var key: RadialProjectionCacheKey?
        var projection: RadialNavigationProjection?
    }

    private struct RadialProjectionCacheKey: Equatable {
        let currentRoute: AppRoute
        let returnRoute: AppRoute?
        let pinnedRouteIDs: [String]
        let fractalType: FractalModelType
        let selectedPrimitive: FractalPrimitiveKind?
        let transformRevision: Int
        let profile: PlatformProfile
    }

    private func activateRadialTarget(_ target: AppNavigationTarget) {
        let command = appModel.navigationStore.activate(target)
        switch command {
        case .openAnimationEditor:
            if appModel.animationManager?.currentScene == nil {
                appModel.animationManager?.currentScene = appModel.animationManager?.scenes.first
            }
            hideRadialTabs(animated: true)
            openWindow(id: AppModel.animationEditorWindowID)
        case .resetViewport:
            appModel.viewportCommandHandler?(.resetViewport)
            hideRadialTabs(animated: true)
        case .centerViewport:
            appModel.centerView()
            hideRadialTabs(animated: true)
        case .toggleAnimationPlayback:
            appModel.toggleAnimationPlayback()
        case .toggleRadialMenu, .dismissRadialMenu:
            hideRadialTabs(animated: true)
        case .selectRoute(let route):
            appModel.navigationStore.select(route)
            showControlsAfterLauncherSelection()
        case nil:
            showControlsAfterLauncherSelection()
        }
    }

    /// Trackpad scroll over a hovered slider pill, normalized so physical
    /// finger-up increases the value. 240pt of travel sweeps the full range —
    /// finer than the arc drag, for dialing in exact values.
    private func applyRadialSliderScroll(_ upwardDelta: CGFloat) {
        guard let hovered = radialMenu.hoveredSlider,
              let slider = radialProjection.node(withID: hovered.id)?.slider,
              slider.isEnabled() else { return }
        // A drag still easing lands first, so the scroll is not written over.
        DragSmoothingClock.shared.settleAll()
        let span = slider.range.upperBound - slider.range.lowerBound
        let value = (slider.read() + Float(upwardDelta / 240) * span).clamped(to: slider.range)
        slider.writeIfEnabled(value)
    }

    private func showControlsAfterLauncherSelection() {
        hideRadialTabs(animated: true)
        showControls(animated: true)
    }

    /// Opens the panel to stay: only the close button, the Controls toggle or
    /// a double-click on the viewport puts it away.
    private func openControls() {
        withMotionSensitivePanelAnimation { isControlsPinnedOpen = true }
        showControls(animated: true)
    }

    private func closeControls() {
        pendingAutoHide?.cancel()
        pendingAutoHide = nil
        pendingRadialReveal?.cancel()
        pendingRadialReveal = nil
        isPaneHovering = false
        isEdgeRevealHovering = false
        isEdgeRevealSuppressed = true
        // The panel is removed from under the pointer, so no hover exit arrives.
        appModel.setMenuHovering(false)
        withMotionSensitivePanelAnimation { isControlsPinnedOpen = false }
        setHoverVisible(false, animated: true)
    }

    private func toggleSelectedNavigation(windowSize: CGSize) {
        switch launcherStyle {
        case .separateWindow:
            presentControlsWindow()

        case .controlPanel:
            guard !hasDetachedControls else { return }
            if shouldShowControls {
                closeControls()
            } else {
                openControls()
            }

        case .radial:
            guard radialMenuEnabled else { return }
            guard !hasDetachedControls else { return }
            if radialMenu.isPresented {
                hideRadialTabs(animated: true)
                return
            }

            showRadialLauncher(
                anchor: CGPoint(x: windowSize.width - 18, y: windowSize.height * 0.48),
                windowSize: windowSize
            )
        }
    }

    private func openImportantScene(_ route: AppRoute) {
        guard !appModel.isViewportChromeHidden else { return }
        hideRadialTabs(animated: false)
        appModel.navigationStore.select(route)

        switch launcherStyle {
        case .separateWindow:
            presentControlsWindow()
        case .radial, .controlPanel:
            showControls(animated: true)
        }
    }

    private func toggleRadialShortcut(windowSize: CGSize) {
        guard radialMenuEnabled, !appModel.isViewportChromeHidden, !hasDetachedControls else { return }

        let toggle = {
            toggleSelectedNavigation(windowSize: windowSize)
        }
        guard launcherStyle != .radial else {
            toggle()
            return
        }

        // applyNavigationStyle runs from onChange and clears the previous
        // presentation. Reveal on the next turn so that cleanup happens first.
        launcherStyle = .radial
        DispatchQueue.main.async {
            toggleSelectedNavigation(windowSize: windowSize)
        }
    }

    /// Viewport clicks are toggles. In particular, a click outside an already
    /// open radial menu dismisses it instead of moving its anchor and resetting
    /// the current path.
    private func handleViewportClick(anchor: CGPoint, windowSize: CGSize) {
        guard !appModel.isViewportChromeHidden else { return }
        switch launcherStyle {
        case .separateWindow:
            presentControlsWindow()

        case .controlPanel:
            if shouldShowControls {
                closeControls()
            } else {
                openControls()
            }

        case .radial:
            if radialMenu.isPresented {
                hideRadialTabs(animated: true)
                return
            }
            showRadialLauncher(anchor: anchor, windowSize: windowSize)
        }
    }

    /// Applies the recording-mode state toggled by H. The persisted FPS
    /// preference and panel pin/hover state stay untouched, so leaving recording
    /// mode restores exactly the chrome that was visible beforehand.
    private func applyViewportChromeVisibility(isHidden: Bool, windowSize: CGSize) {
        if !isHidden {
            if appModel.shouldRestoreControlsWindowAfterRecording {
                presentControlsWindow()
            }

            if let anchor = radialRestoreAnchor {
                let path = radialRestorePath
                radialRestoreAnchor = nil
                radialRestorePath = []
                if beginRadialSession() {
                    // The window may have been resized while the chrome was
                    // hidden, leaving the stashed anchor out of bounds.
                    let clamped = clampedLauncherAnchor(anchor, windowSize: windowSize)
                    if reduceMotion {
                        radialMenu.present(at: clamped, initialPath: path)
                    } else {
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
                            radialMenu.present(at: clamped, initialPath: path)
                        }
                    }
                }
            }
            return
        }

        if radialMenu.isPresented {
            radialRestoreAnchor = radialMenu.anchor
            radialRestorePath = radialMenu.path
            hideRadialTabs(animated: true)
        } else {
            radialRestoreAnchor = nil
            radialRestorePath = []
        }

        pendingAutoHide?.cancel()
        pendingAutoHide = nil
        pendingRadialReveal?.cancel()
        pendingRadialReveal = nil

        if appModel.isControlsWindowRequested || appModel.isControlsWindowOpen {
            dismissControlsWindow()
        }
    }

    private func presentControlsWindow() {
        appModel.requestControlsWindowPresentation()
        openWindow(id: AppModel.controlsWindowID)
    }

    private func dismissControlsWindow() {
        appModel.requestControlsWindowDismissal()
        dismissWindow(id: AppModel.controlsWindowID)
    }

    private func applyNavigationStyle(_ style: NavigationPresentationStyle) {
        pendingRadialReveal?.cancel()
        pendingRadialReveal = nil
        isEdgeRevealHovering = false

        switch style {
        case .separateWindow:
            hideRadialTabs(animated: false)
            isControlsPinnedOpen = false
            setHoverVisible(false, animated: false)
            presentControlsWindow()

        case .radial:
            hideRadialTabs(animated: false)
            isControlsPinnedOpen = false
            setHoverVisible(false, animated: false)
            if appModel.isControlsWindowRequested || appModel.isControlsWindowOpen {
                dismissControlsWindow()
            }

        case .controlPanel:
            hideRadialTabs(animated: true)
            if appModel.isControlsWindowRequested || appModel.isControlsWindowOpen {
                dismissControlsWindow()
            }
            showControls(animated: true)
        }
    }

    private func showRadialLauncher(anchor: CGPoint, windowSize: CGSize) {
        guard radialMenuEnabled, launcherStyle == .radial, !hasDetachedControls else { return }

        pendingAutoHide?.cancel()
        pendingAutoHide = nil
        pendingRadialReveal?.cancel()
        pendingRadialReveal = nil
        isControlsPinnedOpen = false
        setHoverVisible(false, animated: false)
        let clampedAnchor = clampedLauncherAnchor(anchor, windowSize: windowSize)

        // Re-anchoring while visible resets the browse path to the committed
        // tab but must not restart the already-running cache sync.
        guard !radialMenu.isPresented else {
            radialMenu.anchor = clampedAnchor
            radialMenu.path = [Self.rootNodeID(for: radialWorkspaceRoot)]
            return
        }

        guard beginRadialSession() else { return }
        let path = [Self.rootNodeID(for: radialWorkspaceRoot)]
        if reduceMotion {
            radialMenu.present(at: clampedAnchor, initialPath: path)
        } else {
            withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
                radialMenu.present(at: clampedAnchor, initialPath: path)
            }
        }
    }

    private func clampedLauncherAnchor(_ anchor: CGPoint, windowSize: CGSize) -> CGPoint {
        CGPoint(
            x: min(max(anchor.x, 18), windowSize.width - 18),
            y: min(max(anchor.y, 30), windowSize.height - 30)
        )
    }

    private func toggleControlsPin() {
        hideRadialTabs(animated: true)
        pendingAutoHide?.cancel()
        pendingAutoHide = nil

        withMotionSensitivePanelAnimation {
            isControlsPinnedOpen.toggle()
            if isControlsPinnedOpen {
                isHoverVisible = true
            }
        }

        if !isControlsPinnedOpen {
            updateAutoHideState(animated: true)
        }
    }

    private func showControls(animated: Bool) {
        pendingAutoHide?.cancel()
        pendingAutoHide = nil
        setHoverVisible(true, animated: animated)
    }

    private func updateAutoHideState(animated: Bool) {
        pendingAutoHide?.cancel()
        pendingAutoHide = nil

        guard !isControlsPinnedOpen,
              !isPaneHovering,
              !isEdgeRevealHovering,
              !appModel.isMenuInteractionActive,
              activeMenuTrackingCount == 0 else {
            // While the launcher is up the hover latch has no visual effect
            // (shouldShowControls ignores it), so latching would only leave
            // stale state that flashes the panel open after dismissal.
            if !radialMenu.isPresented { setHoverVisible(true, animated: animated) }
            return
        }

        let workItem = DispatchWorkItem {
            guard !isControlsPinnedOpen,
                  !isPaneHovering,
                  !isEdgeRevealHovering,
                  !appModel.isMenuInteractionActive,
                  activeMenuTrackingCount == 0 else {
                return
            }

            setHoverVisible(false, animated: true)
        }

        pendingAutoHide = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + autoHideDelay, execute: workItem)
    }

    private func setHoverVisible(_ visible: Bool, animated: Bool) {
        guard isHoverVisible != visible else { return }

        if animated {
            withMotionSensitivePanelAnimation {
                isHoverVisible = visible
            }
        } else {
            isHoverVisible = visible
        }
    }

    private func withMotionSensitivePanelAnimation(_ updates: () -> Void) {
        if reduceMotion {
            updates()
        } else {
            withAnimation(panelAnimation, updates)
        }
    }

    private func controlsPanelWidth(for size: CGSize) -> CGFloat {
        let preferredWidth = launcherStyle == .radial
            ? radialContentPanelPreferredWidth
            : panelPreferredWidth
        let minimumWidth: CGFloat = launcherStyle == .radial ? 720 : contentMinimumSize.width
        return min(
            preferredWidth,
            max(minimumWidth, size.width - minimumVisibleViewportWidth)
        )
    }
}
#endif
