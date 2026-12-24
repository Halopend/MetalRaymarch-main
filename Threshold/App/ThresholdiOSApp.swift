#if os(iOS)
import MetalKit
import SwiftUI
import UIKit

@main
struct ThresholdiOSApp: App {
    @State private var appModel = AppModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            ThresholdiOSRootView()
                .environment(appModel)
        }
        .onChange(of: scenePhase) { _, newPhase in
            AppLifecycle.transition(to: newPhase, appModel: appModel)
        }
    }
}

private struct ThresholdiOSRootView: View {
    @Environment(AppModel.self) private var appModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var placement = HandedControlPlacement()
    @AppStorage("hasCompletedIntroOnboarding") private var hasCompletedIntroOnboarding = false
    @AppStorage("RadialMenu.enabled") private var radialMenuEnabled = false
    // Start phone users on the artwork; iPad keeps its visible side panel.
    @State private var isShowingControls = UIDevice.current.userInterfaceIdiom != .phone
    @State private var isAnimationEditorPresented = false
    @State private var isFormulaEditorPresented = false
    @State private var restoreControlsAfterFormulaEditor = false
    @State private var radialMenu = RadialMenuModel(interactionProfile: .touch)
    @State private var radialCurvature = 0.72
    @State private var isStartupCoverVisible = true
    private let controlsAnimation = MenuChrome.panelSpring
    @State private var windowSize: CGSize = .zero
    // Explore's library selection, shared with ContentView through the same
    // scene-storage keys, so the side bar can list and select its rows.
    @SceneStorage("ContentView.exploreLibraryKind") private var exploreLibraryKindRaw = LibraryItemKind.scene.rawValue
    @SceneStorage("ContentView.exploreLibraryCategory") private var exploreLibraryCategoryRaw: String?
    @SceneStorage("ContentView.exploreLibraryTag") private var exploreLibraryTagRaw: String?
    @AppStorage(SceneTagging.sidebarTagsDefaultsKey) private var sidebarTagsRaw = ""
    /// Counts taps on the artwork; the scene card fades when it changes.
    @State private var artworkTapCount = 0
    @State private var sceneFeedback = SceneNavigationFeedbackPresentation()

    /// True once the startup work is done; the viewport may draw.
    @State private var isStartupWorkDone = false
    /// Failsafe: a build that never lands must not trap the user.
    private static let startupWaitCap: Duration = .seconds(60)

    /// Shader builds and the first library load make scrolling and taps lag, so
    /// control is handed over only after they finish. Done means settled across
    /// several polls: loading a scene can change which pipeline is needed.
    private func waitForStartupWork() async {
        var waited: Duration = .zero
        var settledPolls = 0
        while settledPolls < 4, waited < Self.startupWaitCap {
            let pollStart = ContinuousClock.now
            let isDone = appModel.rendererStartupWarmupComplete
                && appModel.libraryLoadingStatus == nil
                && appModel.customFormulaCompileStatus == nil
                && appModel.isUsingSpecializedPipeline
            settledPolls = isDone ? settledPolls + 1 : 0
            do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
            // The cap counts foreground time only: nothing builds while the
            // app is suspended, and the clock keeps running.
            if appModel.isAppActive {
                waited += min(pollStart.duration(to: .now), .milliseconds(250))
            }
        }
    }

    /// A file opened during startup or setup waits: its import sheet would
    /// appear above the loading screen and before the safety acknowledgement.
    @State private var heldExternalURL: (url: URL, isAccessing: Bool)?

    private var canOpenExternalFiles: Bool {
        !isStartupCoverVisible && hasCompletedIntroOnboarding
    }

    private func openOrHoldExternalFile(_ url: URL) {
        guard !canOpenExternalFiles else { return appModel.openExternalFile(url) }
        releaseHeldAccess()
        heldExternalURL = (url, url.startAccessingSecurityScopedResource())
    }

    private func releaseHeldAccess() {
        if let held = heldExternalURL, held.isAccessing {
            held.url.stopAccessingSecurityScopedResource()
        }
        heldExternalURL = nil
    }

    private func openHeldExternalFile() {
        guard canOpenExternalFiles, let held = heldExternalURL else { return }
        appModel.openExternalFile(held.url)
        releaseHeldAccess()
    }

    /// Phone presentation for phone-sized windows only. The unfolded
    /// iPhone Duo is a phone with room for the iPad side panel.
    private var isPhone: Bool {
        PhoneLayout.applies(to: windowSize)
    }

    /// A side bar whose sections pop out beside it replaces the sheet and
    /// side panel on both of the iPhone Duo's screens, and on any iPhone or
    /// iPad held in landscape.
    private var usesSidebarPopouts: Bool {
        SidebarPopoutLayout.applies(to: windowSize) || windowSize.width > windowSize.height
    }

    private var sidebarHierarchy: NavigationHierarchy {
        let base = NavigationHierarchy.application(availability: .resolve(
            profile: appModel.platformProfile,
            allowsCustomScenes: true,
            includesGestureEditing: appModel.platformProfile.supports(.gestureEditing),
            includesMixedRealityScenes: MixedRealitySceneCatalogSettings.includesScenes,
            includesQuickToggles: appModel.navigationStore.allowsQuickToggles
        ))
        // The phone's bottom bar shows the top level only.
        guard usesSidebarPopouts else { return base }
        // The shared tree leaves Explore's second level to the presentation:
        // here it is the library's rows, listed like any other workspace's.
        let rows = librarySidebarRows
        return NavigationHierarchy(roots: base.roots.map { root in
            guard case .workspace(.explore) = root.target else { return root }
            return NavigationHierarchy.Node(
                id: root.id, title: root.title, systemImage: root.systemImage,
                target: root.target, rootPlacement: root.rootPlacement,
                children: rows.map { row in
                    NavigationHierarchy.Node(
                        id: row.selection.railNodeID, title: row.title, systemImage: row.icon,
                        target: .workspace(.explore), rootPlacement: .workspace, children: []
                    )
                }
            )
        })
    }

    /// All, pinned tags and folders; Scenes then Animations.
    private var librarySidebarRows: [LibrarySidebarRow] {
        [LibraryItemKind.scene, .animation].flatMap { kind in
            LibrarySidebarCatalog.section(
                kind: kind,
                index: appModel.library.index,
                allItemCount: FractalGridView.catalogItemCount(kind: kind, presetManager: appModel.presetManager),
                tagCategories: FractalGridView.tagCategories(
                    kind: kind,
                    sidebarTagsRaw: sidebarTagsRaw,
                    presetManager: appModel.presetManager,
                    animationManager: appModel.animationManager
                )
            ).rows
        }
    }

    private var librarySelection: LibrarySidebarSelection {
        .stored(kindRaw: exploreLibraryKindRaw, categoryRaw: exploreLibraryCategoryRaw,
                tagRaw: exploreLibraryTagRaw, sidebarTagsRaw: sidebarTagsRaw)
    }

    /// Tapping the open top-level node closes it; any other node opens its
    /// pop-out.
    private func activateSidebarNode(_ node: NavigationHierarchy.Node) {
        if let row = librarySidebarRows.first(where: { $0.selection.railNodeID == node.id }) {
            exploreLibraryKindRaw = row.selection.kind.rawValue
            exploreLibraryCategoryRaw = row.selection.storedCategory
            exploreLibraryTagRaw = row.selection.sidebarTag
            appModel.navigationStore.activate(.workspace(.explore))
            setControlsVisible(true)
            return
        }
        let currentID = sidebarHierarchy.root(for: appModel.navigationStore.currentRoute)?.id
        if isShowingControls, currentID == node.id {
            setControlsVisible(false)
            return
        }
        switch appModel.navigationStore.activate(node.target) {
        case .openAnimationEditor:
            presentAnimationEditor()
        case nil, .toggleRadialMenu, .dismissRadialMenu, .resetViewport, .centerViewport,
             .toggleAnimationPlayback, .selectRoute:
            setControlsVisible(true)
        }
    }

    var body: some View {
        rootViewport
            .accessibilityHidden(isStartupCoverVisible)
            .onOpenURL(perform: openOrHoldExternalFile)
            .onChange(of: canOpenExternalFiles) { openHeldExternalFile() }
            .overlay {
                if isFormulaEditorPresented {
                    FormulaEditorWindowView(onClose: dismissFormulaEditor)
                        .environment(appModel)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .overlay {
                if isStartupCoverVisible {
                    startupCover
                        .transition(.opacity)
                        .zIndex(100)
                }
            }
            .task {
                guard isStartupCoverVisible else { return }
                await waitForStartupWork()
                guard !Task.isCancelled else { return }
                isStartupWorkDone = true

                // Pipeline readiness precedes the first visible Metal frame. Keep
                // the cover through that handoff so startup never flashes the
                // clear surface or a stale renderer snapshot.
                try? await Task.sleep(nanoseconds: 180_000_000)
                guard !Task.isCancelled else { return }
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.22)) {
                    isStartupCoverVisible = false
                }
            }
            // Safety and privacy setup (photosensitivity acknowledgement, microphone,
            // analytics, storage). Mirrors the macOS/visionOS gate; the cover cannot
            // be swiped away and only `FirstLaunchWindowView` completes it.
            .fullScreenCover(isPresented: Binding(
                get: { !hasCompletedIntroOnboarding && !isStartupCoverVisible },
                set: { _ in }
            )) {
                FirstLaunchWindowView()
                    .environment(appModel)
                    .environment(\.usesPhoneLayout, isPhone)
                    .interactiveDismissDisabled()
            }
            .fullScreenCover(isPresented: $isAnimationEditorPresented) {
                AnimationEditorWindowView()
                    .environment(appModel)
                    .environment(\.usesPhoneLayout, isPhone)
            }
            .onAppear {
                appModel.openFormulaEditorHandler = presentFormulaEditor
                appModel.openAnimationEditorHandler = presentAnimationEditor
                appModel.dismissAnimationEditorHandler = { isAnimationEditorPresented = false }
                // External-file imports (Files app, Share sheet) surface their
                // sheet, progress, and errors inside the inspector's ContentView.
                // Let AppModel.ensureWindowContentVisible() reveal it on iOS.
                appModel.openMenuWindowHandler = { setControlsVisible(true) }
                syncMenuWindowVisibility(isShowingControls)
                Task { @MainActor in
                    await appModel.startMicrophoneAtLaunchIfEnabled()
                }
            }
            .onChange(of: radialMenuEnabled) { _, isEnabled in
                if !isEnabled { dismissRadialMenu() }
            }
            .onChange(of: isShowingControls) { _, isVisible in
                syncMenuWindowVisibility(isVisible)
            }
            .onDisappear {
                appModel.openFormulaEditorHandler = nil
                appModel.openAnimationEditorHandler = nil
                appModel.dismissAnimationEditorHandler = nil
                appModel.openMenuWindowHandler = nil
            }
            // The window, not the device, decides the phone layout: an
            // iPhone Duo keeps one window as it folds and unfolds.
            .onGeometryChange(for: CGSize.self) { proxy in
                // The whole window: the Duo's status column is a safe-area
                // inset, and the layouts are told apart by window shape.
                let insets = proxy.safeAreaInsets
                return CGSize(width: proxy.size.width + insets.leading + insets.trailing,
                              height: proxy.size.height + insets.top + insets.bottom)
            } action: { size in
                windowSize = size
                // The Shortcut page is offered only while the window is
                // wider than it is tall.
                if size != .zero {
                    appModel.navigationStore.allowsQuickToggles = size.width > size.height
                }
            }
            .environment(\.usesPhoneLayout, isPhone)
    }

    private var rootViewport: some View {
        GeometryReader { proxy in
            let widths = inspectorColumnWidths(for: proxy.size)
            let safeAreaInsets = proxy.safeAreaInsets
            let feedbackLayer = SceneNavigationFeedbackLayer(
                presentation: sceneFeedback,
                isPanelVisible: isShowingControls || radialMenu.isPresented,
                isObscured: radialMenu.isPresented
                    || isFormulaEditorPresented
                    || isAnimationEditorPresented,
                instruction: String(localized: "Three-finger swipe · Swipe card"),
                // On the phone the card sits above the bottom bar, whether
                // or not the bar is showing, so the two never overlap.
                bottomPadding: isPhone && !usesSidebarPopouts
                    ? HierarchyRail.barHeight + 4 + 12
                    : max(24, safeAreaInsets.bottom + 12)
            )

            ThresholdiOSRenderView(
                appModel: appModel,
                isViewportCovered: !isStartupWorkDone || !hasCompletedIntroOnboarding,
                isLoadingScreenVisible: !isStartupWorkDone,
                prioritizesControlUpdates: isShowingControls
                    || radialMenu.isPresented
                    || isFormulaEditorPresented
                    || isAnimationEditorPresented,
                onRadialMenuRequest: { location in
                    guard radialMenuEnabled else { return }
                    toggleRadialMenu(at: location, viewportSize: proxy.size)
                }
            )
                .ignoresSafeArea()
                .background(Color.black)
                .overlay(alignment: .bottom) {
                    if !appModel.rendererStartupWarmupComplete {
                        shaderCompileBanner
                            .transition(.opacity)
                            .padding(.bottom, max(24, safeAreaInsets.bottom + 12))
                    }
                }
                .overlay(alignment: placement.isLeading ? .bottomTrailing : .bottomLeading) {
                    LibraryLoadingOverlay(insets: EdgeInsets(
                        top: 0, leading: placement.isLeading ? 0 : safeAreaInsets.leading + 12,
                        bottom: max(12, safeAreaInsets.bottom + 8),
                        trailing: placement.isLeading ? safeAreaInsets.trailing + 12 : 0))
                }
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: appModel.rendererStartupWarmupComplete)
                .overlay(alignment: .bottom) { feedbackLayer }
                .modifier(ThresholdiOSControlsPresentation(
                    isShowingControls: $isShowingControls,
                    isPhone: isPhone,
                    widths: widths,
                    safeAreaInsets: safeAreaInsets,
                    sidebar: (usesSidebarPopouts || isPhone) ? .init(
                        hierarchy: sidebarHierarchy,
                        usesPopouts: usesSidebarPopouts,
                        viewportWidth: proxy.size.width,
                        maxPopoutWidth: sidebarPopoutMaxWidth(for: proxy.size),
                        isRailVisible: isStartupWorkDone && !isFormulaEditorPresented && !radialMenu.isPresented,
                        selectedLibraryNodeID: librarySelection.railNodeID,
                        onActivate: activateSidebarNode
                    ) : nil
                ))
                // Keep the launch button inside the safe area. The canvas
                // ignores it but this overlay does not, so adding a safe-area
                // inset again pushes the control too far down on iPhone and
                // to mid-screen beside the iPhone Duo's status column.
                .overlay(alignment: placement.isLeading ? .topLeading : .topTrailing) {
                    if !isFormulaEditorPresented && !isShowingControls && !usesSidebarPopouts && !isPhone {
                        controlsToggle
                            .padding(.top, 8)
                            .padding(placement.edges, 16)
                            .transition(.opacity)
                    }
                }
                .accessibilityAction(named: Text("Open controls")) { setControlsVisible(true) }
                // The radial menu is a modal interaction surface. Keep the
                // covered Metal view, inspector, and controls button out of
                // VoiceOver traversal until the menu is dismissed.
                .accessibilityHidden(radialMenu.isPresented)
                .overlay {
                    if radialMenuEnabled && radialMenu.isPresented {
                        RadialMenu(
                            size: proxy.size,
                            pointerAnchor: radialMenu.anchor,
                            curvature: $radialCurvature,
                            projection: radialProjection,
                            interactionProfile: radialMenu.interactionProfile,
                            layout: isPhone ? .straightEdge : .radial,
                            allowsPresentationSelection: false,
                            path: Binding(
                                get: { radialMenu.path },
                                set: { radialMenu.path = $0 }
                            ),
                            sceneAccent: RadialMenuSceneAccent.color(
                                from: appModel.renderSettings.gradientColorMap
                            ),
                            quickAccessShortcuts: RadialMenuProjectionFactory.quickAccessShortcuts(
                                pinnedRouteIDs: appModel.navigationStore.pinnedRouteIDs,
                                selectedRoute: appModel.navigationStore.currentRoute
                            ),
                            suspendsHoverNavigation: false,
                            hoveredSlider: Binding(
                                get: { radialMenu.hoveredSlider },
                                set: { radialMenu.hoveredSlider = $0 }
                            ),
                            onSliderEditingChanged: { editing in
                                if editing { appModel.beginMenuAdjustment() }
                                else { appModel.endMenuAdjustment() }
                            },
                            onSelectPresentation: { _ in },
                            onActivateQuickAccess: { route in
                                activateQuickAccessRoute(route)
                            },
                            onDismiss: dismissRadialMenu
                        )
                        .transition(.opacity)
                        .zIndex(10)
                    }
                }
                .onSceneLoadAutoHide {
                    // Auto-hide the controls inspector when a scene is selected.
                    // iOS has no pin concept, so it always collapses.
                    setControlsVisible(false)
                }
                .sceneNavigationFeedbackOverlay(feedbackLayer, dismissalTrigger: artworkTapCount)
                .background {
                    WindowTapObserver { isOnArtwork in
                        if isOnArtwork { artworkTapCount += 1 }
                    }
                }
                .onDisappear(perform: dismissRadialMenu)
        }
    }

    /// Keep AppModel's window-visibility model truthful on iOS so
    /// `ensureWindowContentVisible()` re-presents the inspector instead of
    /// assuming its content is already on screen.
    private func syncMenuWindowVisibility(_ isVisible: Bool) {
        if isVisible {
            if !appModel.isMenuWindowVisible { appModel.markMenuWindowPresented() }
        } else if appModel.isMenuWindowVisible {
            appModel.markMenuWindowDismissed()
        }
    }

    private func presentAnimationEditor() {
        guard let animationManager = appModel.animationManager else { return }
        if animationManager.currentScene == nil {
            animationManager.currentScene = animationManager.scenes.first
        }
        dismissRadialMenu()
        isAnimationEditorPresented = true
    }

    private var radialProjection: RadialNavigationProjection {
        RadialMenuProjectionFactory.make(appModel: appModel) { target in
            activateRadialTarget(target)
        }
    }

    private func toggleRadialMenu(at location: CGPoint, viewportSize: CGSize) {
        guard radialMenuEnabled else { return }
        if radialMenu.isPresented {
            dismissRadialMenu()
            return
        }
        guard appModel.inputOwnershipStore.claim(.radialMenu) else { return }
        presentRadialMenu(at: location, viewportSize: viewportSize)
    }

    private func presentRadialMenu(at location: CGPoint, viewportSize: CGSize) {
        setControlsVisible(false)
        appModel.controlStateStore.startSync(with: appModel.renderSettings, appModel: appModel)
        let anchor = CGPoint(
            x: min(max(location.x, 24), max(24, viewportSize.width - 24)),
            y: min(max(location.y, 32), max(32, viewportSize.height - 32))
        )
        let route = appModel.navigationStore.currentRoute
        let projection = radialProjection
        var preferredPath = route.workspaceRoot.map {
            [NavigationHierarchy.rootID(for: $0)]
        } ?? []
        // Route controls are flattened for touch, so opening directly to the
        // current route exposes its most useful controls with no traversal.
        // Reconciliation naturally falls back to the workspace (or root menu)
        // when the route has no quick-input branch.
        preferredPath.append(route.stableID)
        let initialPath = projection.reconciledPath(preferredPath)
        withAnimation(reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.82)) {
            radialMenu.present(at: anchor, initialPath: initialPath)
        }
    }

    private func dismissRadialMenu() {
        guard radialMenu.isPresented else { return }
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.14)) {
            radialMenu.dismiss()
        }
        appModel.controlStateStore.stopSync()
        appModel.inputOwnershipStore.release(.radialMenu)
    }

    private func presentFormulaEditor() {
        guard !isFormulaEditorPresented else { return }
        restoreControlsAfterFormulaEditor = isShowingControls
        dismissRadialMenu()
        // This must happen without animation: the transparent presentation
        // should reveal only the Metal viewport on its very first frame.
        isShowingControls = false
        isFormulaEditorPresented = true
    }

    private func dismissFormulaEditor() {
        isFormulaEditorPresented = false
        if restoreControlsAfterFormulaEditor {
            setControlsVisible(true)
        }
        restoreControlsAfterFormulaEditor = false
    }

    private func activateRadialTarget(_ target: AppNavigationTarget) {
        let command = appModel.navigationStore.activate(target)
        switch command {
        case .openAnimationEditor:
            presentAnimationEditor()
        case .resetViewport:
            appModel.viewportCommandHandler?(.resetViewport)
            dismissRadialMenu()
        case .centerViewport:
            appModel.centerView()
            dismissRadialMenu()
        case .dismissRadialMenu, .toggleRadialMenu:
            dismissRadialMenu()
        case .toggleAnimationPlayback, .selectRoute:
            dismissRadialMenu()
        case nil:
            dismissRadialMenu()
            setControlsVisible(true)
        }
    }

    /// Pinned items are explicit section shortcuts, so unlike a radial leaf
    /// interaction they always reveal the inspector that contains the route.
    private func activateQuickAccessRoute(_ route: AppRoute) {
        appModel.navigationStore.select(route)
        dismissRadialMenu()
        setControlsVisible(true)
    }

    private func inspectorColumnWidths(for size: CGSize) -> (min: CGFloat, ideal: CGFloat, max: CGFloat) {
        let availableWidth = max(size.width, 1)
        // Keep the iPad panel readable without covering most of the artwork.
        // A narrow Stage Manager/Split View window can use its full width;
        // the phone inspector still leaves room for system sheet chrome.
        let widthCeiling = isPhone ? max(1, availableWidth - 32) : availableWidth
        // Give iPad's inspector enough room for its section controls and dense
        // parameter rows. The former 620pt cap made it feel like a narrow
        // floating drawer on larger iPads; keep a generous width while leaving
        // a useful slice of the canvas visible on either orientation.
        let preferredIdeal = isPhone ? max(460, availableWidth * 0.72) : min(760, max(560, availableWidth * 0.76))
        let idealWidth = min(preferredIdeal, widthCeiling)
        let minWidth = min(340, idealWidth)
        let maxWidth = min(widthCeiling, max(idealWidth, availableWidth * 0.82))
        return (min: minWidth, ideal: idealWidth, max: maxWidth)
    }

    /// Widest a sidebar pop-out may grow. The iPhone Duo keeps a phone-width
    /// pop-out on each screen; an iPhone or iPad held in landscape gives the
    /// controls most of the width and leaves a slice of the artwork beside
    /// them.
    private func sidebarPopoutMaxWidth(for size: CGSize) -> CGFloat {
        let duoPopoutWidth: CGFloat = 460
        if SidebarPopoutLayout.applies(to: windowSize) { return duoPopoutWidth }
        let width = max(size.width, 1)
        let share: CGFloat = isPhone ? 0.78 : 0.62
        let ceiling: CGFloat = isPhone ? .infinity : 760
        return min(ceiling, max(duoPopoutWidth, width * share))
    }

    private func setControlsVisible(_ isVisible: Bool) {
        if isVisible { dismissRadialMenu() }
        withAnimation(reduceMotion ? nil : controlsAnimation) {
            isShowingControls = isVisible
        }
    }

    /// Shown while the renderer's generic pipeline is still compiling. On a
    /// cold GPU shader cache (first launch, OS update) this takes several
    /// seconds on iPad; without feedback the black viewport reads as a hang.
    private var shaderCompileBanner: some View {
        HStack(spacing: 10) {
            ProgressView()
            Text("Compiling shaders — first launch may take a moment…")
                .font(.footnote.weight(.medium))
                .multilineTextAlignment(.center)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.1), lineWidth: 1))
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        .padding(.horizontal, 16)
        .accessibilityElement(children: .combine)
    }

    /// App-owned half of the launch handoff. The system launch storyboard is
    /// necessarily brief; this cover remains visible while the first Metal
    /// pipeline and drawable become ready, which is the interval users
    /// perceive as the splash screen on a cold launch.
    private var startupCover: some View {
        ZStack {
            Color(red: 0.005, green: 0.006, blue: 0.008)
                .ignoresSafeArea()

            VStack(spacing: 18) {
                Image("LaunchWindowIcon")
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 120, height: 120)
                    .clipShape(RoundedRectangle(cornerRadius: 27, style: .continuous))
                    .shadow(color: .black.opacity(0.35), radius: 16, y: 8)

                if let fraction = appModel.libraryLoadingStatus?.fractionCompleted {
                    ProgressView(value: fraction)
                        .tint(.white.opacity(0.82))
                        .frame(width: 160)
                        .animation(.linear(duration: 0.15), value: fraction)
                } else {
                    ProgressView()
                        .tint(.white.opacity(0.82))
                }

                Text(appModel.libraryLoadingStatus?.title ?? String(localized: "Preparing shaders…\nThe first launch can take a moment."))
                    .font(.callout)
                    .foregroundStyle(.white.opacity(0.82))
                    .multilineTextAlignment(.center)
            }
            // Centre on the screen, not on the safe area. The iPhone Duo's
            // status column is a trailing inset, which would otherwise push
            // the mark half that column's width off-centre.
            .padding(.horizontal, 24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .ignoresSafeArea()
        }
        // Opaque to touches: the controls beneath are not ready yet.
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Threshold is starting")
    }

    private var controlsToggle: some View {
        Button {
            setControlsVisible(!isShowingControls)
        } label: {
            Image(systemName: AppIcons.sliderHorizontalBelowRectangle)
                .font(.system(size: 16, weight: .semibold))
                .frame(width: 38, height: 38)
                .background(.ultraThinMaterial, in: Circle())
                .overlay(Circle().strokeBorder(Color.white.opacity(0.12), lineWidth: 1))
                .foregroundStyle(.primary)
                .shadow(color: Color.black.opacity(0.35), radius: 10, x: 0, y: 4)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Show controls")
        .accessibilityHint("Opens the scene controls panel.")
    }

}

/// iPad scene selection auto-hides the controls. Keeping its panel in the
/// SwiftUI hierarchy avoids a UIKit split-view dismissal while the scene load
/// updates the explorer and viewport.
/// On phones, the same content sits in a bottom panel that can be dismissed
/// by dragging its handle down.
private struct ThresholdiOSControlsPresentation: ViewModifier {
    @Environment(AppModel.self) private var appModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var placement = HandedControlPlacement()
    private var controlInset: CGFloat {
        placement.isLeading ? safeAreaInsets.leading : safeAreaInsets.trailing
    }
    @State private var sliderPreview = ParameterSliderPreview()
    @State private var phoneControlsExpanded = false
    /// The idle side bar fades away to leave the artwork clear; a tap
    /// anywhere brings it back.
    @State private var isRailFaded = false
    @State private var railActivity = 0
    @Environment(\.accessibilityVoiceOverEnabled) private var isVoiceOverEnabled
    @Binding var isShowingControls: Bool
    let isPhone: Bool
    let widths: (min: CGFloat, ideal: CGFloat, max: CGFloat)
    let safeAreaInsets: EdgeInsets
    /// Set where the first navigation level floats over the artwork: the
    /// iPhone Duo's side bar with pop-outs, or the phone's bottom bar that
    /// opens the sheet.
    let sidebar: Sidebar?

    struct Sidebar {
        let hierarchy: NavigationHierarchy
        /// Sections pop out beside the rail instead of opening the sheet.
        let usesPopouts: Bool
        /// Width of the viewport's safe area.
        let viewportWidth: CGFloat
        /// Widest the pop-out may grow before the viewport limits it.
        let maxPopoutWidth: CGFloat
        let isRailVisible: Bool
        /// The library row on show under Explore.
        let selectedLibraryNodeID: String
        let onActivate: (NavigationHierarchy.Node) -> Void
    }

    /// Fades the idle first level away after a few seconds. A tap on the
    /// artwork toggles it; any other tap keeps it on screen.
    private var fading: RailFade {
        RailFade(isFaded: $isRailFaded, activity: $railActivity,
                 isPinned: isShowingControls || isVoiceOverEnabled,
                 reduceMotion: reduceMotion)
    }

    struct RailFade: ViewModifier {
        @Binding var isFaded: Bool
        @Binding var activity: Int
        /// An open section stays put, and VoiceOver needs the nodes.
        let isPinned: Bool
        let reduceMotion: Bool
        static let idleInterval: Duration = .seconds(4)

        func body(content: Content) -> some View {
            content
                .opacity(isFaded && !isPinned ? 0 : 1)
                .allowsHitTesting(!(isFaded && !isPinned))
                .background {
                    WindowTapObserver { isOnArtwork in
                        activity += 1
                        guard !isPinned, isFaded || isOnArtwork else { return }
                        withAnimation(reduceMotion ? nil : .easeOut(duration: isFaded ? 0.18 : 0.3)) {
                            isFaded.toggle()
                        }
                    }
                }
                // Restarts on every tap and whenever a section opens or closes.
                .task(id: [activity, isPinned ? 1 : 0]) {
                    if isPinned { isFaded = false }
                    guard !isPinned, !isFaded else { return }
                    do { try await Task.sleep(for: Self.idleInterval) } catch { return }
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.6)) {
                        isFaded = true
                    }
                }
        }
    }

    /// The phone's first level: a bar of the top-level nodes along the bottom.
    private func bottomBar(_ sidebar: Sidebar) -> some View {
        HierarchyRail(
            axis: .horizontal,
            groups: [sidebar.hierarchy.workspaceRoots, sidebar.hierarchy.utilityRoots],
            selectedPath: [],
            onActivate: sidebar.onActivate,
            onBack: {}
        )
        .padding(.horizontal, 8)
        .padding(.bottom, 4)
        .modifier(fading)
        .opacity(appModel.isAudioReactivityIsolationPreviewActive ? 0 : 1)
    }

    @ViewBuilder
    private func sidebarOverlay(_ sidebar: Sidebar) -> some View {
        // Use the Duo's status column only when the rail is on that side.
        // Otherwise stay inside the safe area, clear of the camera and corners.
        let hasStatusColumn = !placement.isLeading && controlInset >= HierarchyRail.itemWidth + 8
        let railColumn = hasStatusColumn ? controlInset : HierarchyRail.itemWidth + 12
        let edgeInset = hasStatusColumn ? 0 : controlInset
        // The encyclopedia is for reading, so it takes the width beside the rail.
        let popoutWidth = max(1, min(isReading ? .infinity : sidebar.maxPopoutWidth, sidebar.viewportWidth
                                     - (hasStatusColumn ? 0 : railColumn) - 16))
        let store = appModel.navigationStore
        let openRoot = isShowingControls
            ? sidebar.hierarchy.root(for: store.currentRoute)
                ?? sidebar.hierarchy.workspaceRoots.first
            : nil
        // Down to the open page, however deep it is nested.
        let openPath: [NavigationHierarchy.Node] = openRoot.map { root in
            if let library = root.children.first(where: { $0.id == sidebar.selectedLibraryNodeID }) {
                return [root, library]
            }
            let below = root.children.lazy
                .map { $0.path(to: store.currentRoute, canonical: store.canonical) }
                .first { !$0.isEmpty } ?? []
            return [root] + below
        } ?? []

        HandedControlRow(alignment: .bottom, spacing: 0) {
            HierarchyRail(
                groups: [sidebar.hierarchy.workspaceRoots, sidebar.hierarchy.utilityRoots],
                selectedPath: openPath.map(\.id),
                onActivate: sidebar.onActivate,
                onBack: {
                    withAnimation(reduceMotion ? nil : MenuChrome.panelSpring) {
                        isShowingControls = false
                    }
                }
            )
            .frame(width: railColumn)
            .padding(.top, hasStatusColumn ? Self.statusItemsClearance : 8)
            .padding(.bottom, 8)
            .modifier(fading)
        } details: {
            if !openPath.isEmpty {
                HierarchyPopout(path: openPath, onClose: {
                    withAnimation(reduceMotion ? nil : MenuChrome.panelSpring) {
                        isShowingControls = false
                    }
                }) {
                    ThresholdiOSInspectorContent()
                        .environment(\.parameterSliderPreview, sliderPreview)
                        // The pop-out keeps the single-column phone controls,
                        // even where landscape makes it wider.
                        .environment(\.usesPhoneLayout, true)
                        .environment(\.usesPopoutControls, true)
                }
                .frame(width: popoutWidth)
                .frame(maxHeight: .infinity)
                .padding(.vertical, 8)
                .padding(placement.edges, hasStatusColumn ? 8 : 0)
                .transition(.move(edge: placement.edge).combined(with: .opacity))
            }
        }
        .modifier(ThresholdSliderFocusPresentation(preview: sliderPreview))
        .padding(placement.edges, edgeInset)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: placement.isLeading ? .bottomLeading : .bottomTrailing)
        .opacity(appModel.isAudioReactivityIsolationPreviewActive ? 0 : 1)
        .ignoresSafeArea(.all, edges: placement.edges)
    }

    /// The encyclopedia is open in the controls.
    private var isReading: Bool {
        appModel.navigationStore.currentRoute == .shape(.encyclopedia)
    }

    /// Height the Duo's status items (camera, clock, connectivity) take at
    /// the top of its status column; the system does not report it.
    private static let statusItemsClearance: CGFloat = 168

    @ViewBuilder
    func body(content: Content) -> some View {
        if let sidebar, sidebar.usesPopouts {
            content.overlay {
                if sidebar.isRailVisible {
                    sidebarOverlay(sidebar)
                        .transition(.opacity)
                }
            }
        } else if isPhone {
            content
                // Keep the renderer visible and undimmed beneath the controls.
                .allowsHitTesting(!isShowingControls)
                .overlay {
                    GeometryReader { geometry in
                        if isShowingControls {
                            let availableHeight = max(0, geometry.size.height - safeAreaInsets.top)
                            let panelHeight = min(availableHeight,
                                                  max(320, availableHeight * (phoneControlsExpanded || isReading ? 0.94 : 0.78)))

                            VStack(spacing: 0) {
                                Button {
                                    withAnimation(reduceMotion ? nil : MenuChrome.panelSpring) {
                                        isShowingControls = false
                                        phoneControlsExpanded = false
                                    }
                                } label: {
                                    Capsule()
                                        .fill(Color.primary.opacity(0.5))
                                        .frame(width: 36, height: 5)
                                        .frame(maxWidth: .infinity)
                                        .frame(height: 24)
                                        .padding(.top, 4)
                                }
                                .buttonStyle(.plain)
                                .contentShape(Rectangle())
                                .simultaneousGesture(DragGesture(minimumDistance: 12).onEnded { gesture in
                                    withAnimation(reduceMotion ? nil : MenuChrome.panelSpring) {
                                        if gesture.translation.height < -36 {
                                            phoneControlsExpanded = true
                                        } else if gesture.translation.height > 60 {
                                            if phoneControlsExpanded { phoneControlsExpanded = false }
                                            else { isShowingControls = false }
                                        }
                                    }
                                })
                                .accessibilityLabel("Hide controls")

                                ThresholdiOSInspectorContent()
                                    .environment(\.parameterSliderPreview, sliderPreview)
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                                    .opacity(appModel.isAudioReactivityIsolationPreviewActive ? 0 : 1)
                            }
                            .frame(maxWidth: .infinity)
                            .frame(height: panelHeight, alignment: .top)
                            .padding(.bottom, safeAreaInsets.bottom)
                            .controlPanelSurface(
                                in: UnevenRoundedRectangle(topLeadingRadius: 20, topTrailingRadius: 20, style: .continuous),
                                system: Material.regular, extendsUnder: .bottom
                            )
                            .shadow(color: .black.opacity(0.18), radius: 16, y: -4)
                            .modifier(ThresholdSliderFocusPresentation(preview: sliderPreview))
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                            .frame(maxHeight: .infinity, alignment: .bottom)
                        }
                    }
                    // Keep the phone overlay in the renderer's full-device
                    // bounds so its bottom edge reaches past the safe area.
                    .ignoresSafeArea(.container, edges: .bottom)
                }
                .overlay(alignment: .bottom) {
                    if let sidebar, sidebar.isRailVisible, !isShowingControls {
                        bottomBar(sidebar)
                            .transition(.opacity)
                    }
                }
        } else {
            content.overlay(alignment: placement.isLeading ? .leading : .trailing) {
                if isShowingControls {
                    VStack(spacing: 0) {
                        HandedControlRow(spacing: 8) {
                            Button {
                                withAnimation(reduceMotion ? nil : MenuChrome.panelSpring) {
                                    isShowingControls = false
                                }
                            } label: {
                                Image(systemName: placement.leftHanded ? "sidebar.left" : "sidebar.right")
                                    .font(.system(size: 16, weight: .medium))
                                    .frame(width: 36, height: 36)
                                    .background(.ultraThinMaterial, in: Circle())
                                    .contentShape(Circle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Hide controls")
                            .help("Hide controls")
                        } details: {
                            Text("Controls")
                                .font(.headline)
                                .accessibilityAddTraits(.isHeader)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .padding(.leading, placement.isLeading ? 8 : 20)
                        .padding(.trailing, placement.isLeading ? 20 : 8)
                        .padding(.top, max(8, safeAreaInsets.top + 8))
                        .padding(.bottom, 8)
                        Divider()
                        ThresholdiOSInspectorContent()
                            .environment(\.parameterSliderPreview, sliderPreview)
                    }
                    // Reading takes the widest panel the window allows.
                    .frame(width: isReading ? widths.max : widths.ideal)
                    .frame(maxHeight: .infinity)
                    .padding(.bottom, safeAreaInsets.bottom)
                    // Extend the material to the edge, keeping controls inside the safe area.
                    .padding(placement.edges, controlInset)
                    .controlPanelSurface(in: Rectangle(), system: Material.regular)
                    .overlay(alignment: placement.isLeading ? .trailing : .leading) {
                        Divider()
                            .ignoresSafeArea(.container, edges: .vertical)
                            .allowsHitTesting(false)
                    }
                    .modifier(ThresholdSliderFocusPresentation(preview: sliderPreview))
                    .opacity(appModel.isAudioReactivityIsolationPreviewActive ? 0 : 1)
                    .ignoresSafeArea(.container, edges: [.top, .bottom])
                    // The iPhone Duo's status column is a trailing inset that
                    // the `.container` region does not cover.
                    .ignoresSafeArea(.all, edges: placement.edges)
                    .transition(.move(edge: placement.edge).combined(with: .opacity))
                }
            }
        }
    }
}


/// Reports taps anywhere in the window without taking them from the views
/// that handle them (the viewport's own gestures keep working).
private struct WindowTapObserver: UIViewRepresentable {
    /// The argument says whether the tap landed on the artwork itself
    /// rather than on a control above it.
    let onTap: (Bool) -> Void

    func makeUIView(context: Context) -> Probe {
        let probe = Probe()
        probe.isUserInteractionEnabled = false
        probe.onTap = onTap
        return probe
    }

    func updateUIView(_ probe: Probe, context: Context) {
        probe.onTap = onTap
    }

    final class Probe: UIView, UIGestureRecognizerDelegate {
        var onTap: ((Bool) -> Void)?
        private weak var observedWindow: UIWindow?
        private lazy var recognizer: UITapGestureRecognizer = {
            let recognizer = UITapGestureRecognizer(target: self, action: #selector(didTap))
            recognizer.cancelsTouchesInView = false
            recognizer.delaysTouchesEnded = false
            recognizer.delegate = self
            return recognizer
        }()

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window !== observedWindow else { return }
            observedWindow?.removeGestureRecognizer(recognizer)
            window?.addGestureRecognizer(recognizer)
            observedWindow = window
        }

        @objc private func didTap() {
            let window = recognizer.view
            let hit = window?.hitTest(recognizer.location(in: window), with: nil)
            onTap?(hit is MTKView)
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
        ) -> Bool {
            true
        }
    }
}

private struct ThresholdiOSInspectorContent: View {
    @Environment(AppModel.self) private var appModel

    var body: some View {
        ContentView()
            .environment(appModel)
            // The controls live in a side panel or inspector column, even when
            // the enclosing iPad window has a regular size class. Mark the column
            // compact so ContentView selects its rail-free responsive shell.
            .environment(\.horizontalSizeClass, .compact)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            // Keep the inspector mounted during either kind of live preview.
            .opacity(appModel.isAudioReactivityIsolationPreviewActive ? 0 : 1)
    }
}
#endif
