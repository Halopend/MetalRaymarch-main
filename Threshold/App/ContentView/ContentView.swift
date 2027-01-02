//
//  ContentView.swift
//  MetalProject
//
//  Created by MU on 18/11/24.
//  Reorganized: Sidebar + Sub-Tab layout
//

import SwiftUI
import UniformTypeIdentifiers
#if os(iOS)
import UIKit
#endif

// ═══════════════════════════════════════════════════════════════════════════════
// MARK: - ContentView
// ═══════════════════════════════════════════════════════════════════════════════

struct ContentView: View {
    /// Radial navigation already supplies the app hierarchy around the pointer.
    /// Its fallback panel therefore renders only the selected destination and
    /// persistent actions; standalone and conventional panel presentations keep
    /// the complete top dock and section rail.
    let showsOuterNavigation: Bool
    /// macOS's persistent root owns the first-run storage sheet so an
    /// auto-hidden slide-over panel cannot tear down its presentation host.
    let handlesStorageChoice: Bool
    /// Whether this view presents the unsaved scene changes sheet. On the Mac
    /// the render window's root presents it: a sheet on the hover slide-over
    /// panel lives in a separate window, so moving the pointer into it ended
    /// the panel's hover, hid the panel, and took the sheet down with it.
    let hostsSceneEditsReview: Bool
    /// The detached Mac controls window puts the workspace tabs in its title
    /// bar, beside the stoplights, and drops the card around the controls.
    let dockInTitleBar: Bool
    /// Non-nil when the panel can be dismissed in place (the Mac slide-over);
    /// draws a close button in its top-right corner.
    let onClose: (() -> Void)?

    init(showsOuterNavigation: Bool = true, handlesStorageChoice: Bool = true,
         hostsSceneEditsReview: Bool = true, dockInTitleBar: Bool = false,
         onClose: (() -> Void)? = nil) {
        self.onClose = onClose
        self.dockInTitleBar = dockInTitleBar
        self.showsOuterNavigation = showsOuterNavigation
        self.handlesStorageChoice = handlesStorageChoice
        self.hostsSceneEditsReview = hostsSceneEditsReview
    }

    @Environment(AppModel.self) var appModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    private var panelBackground = ControlPanelBackground()
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.usesPhoneLayout) private var usesPhoneLayout
    @Environment(\.usesPopoutControls) var usesPopoutControls
    @Environment(\.parameterSliderPreview) private var parameterSliderPreview
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openWindow) var openWindow
    @Environment(\.dismissWindow) var dismissWindow
    #if os(visionOS)
    @Environment(SpatialRadialMenuModel.self) private var spatialRadialMenu
    @State private var spatialActivationOwner = UUID()
    @AppStorage(VisionSliderFocusSettings.defaultsKey)
    var fadeWindowWhileAdjustingSliders = VisionSliderFocusSettings.defaultValue
    #endif
    
    var cache: ControlStateStore { appModel.controlStateStore }

    func cacheBinding<Value>(_ keyPath: ReferenceWritableKeyPath<ControlStateStore, Value>) -> Binding<Value> {
        Binding(
            get: { cache[keyPath: keyPath] },
            set: { cache[keyPath: keyPath] = $0 }
        )
    }
    @State var animateEditButtonsVisible = false
#if os(macOS)
    @AppStorage("MacTabLauncher.style") var macTabLauncherStyle: NavigationPresentationStyle = .controlPanel
    @State var performanceReportStatus: String?
#endif
    /// Width of the Quality page, for its one- or two-column layout.
    @State var qualityPageWidth: CGFloat = 0
    @AppStorage("RadialMenu.enabled") var radialMenuEnabled = false
    @AppStorage("View.rotationSnapEnabled") var rotationSnaps = false
    @AppStorage("View.rotationSnapDegrees") var rotationSnapDegrees = 15
    @AppStorage("View.zoomToSurface") var zoomsToSurface = false
    @AppStorage(SceneListDensity.defaultsKey) var sceneListDensity = SceneListDensity.platformDefault
    @AppStorage("ContentView.showPerformanceInMenu") var showPerformanceInMenu: Bool = false
    @AppStorage("ContentView.showFPSInHUD") var showFPSInHUD: Bool = false
    @AppStorage("ContentView.showFrameGapsInHUD") var showFrameGapsInHUD = false
    /// Vision Pro Mixed-reality scenes are hidden from the scene catalog on
    /// flat-display hosts unless the user opts in (Settings ▸ Advanced). Held
    /// here so flipping the toggle re-renders the navigation rail and scene
    /// browser live; the same key drives `MixedRealitySceneCatalogSettings`.
    @AppStorage(MixedRealitySceneCatalogSettings.defaultsKey)
    var includesMixedRealityScenes: Bool = false
    @AppStorage(SceneTestingSettings.defaultsKey) var opensScenesFromExport = false
    @AppStorage(SceneNavigationFeedbackSettings.defaultsKey)
    var showSceneNavigationFeedback: Bool = SceneNavigationFeedbackSettings.defaultValue
    @State var showStopsPopover = false
    /// Post Processing layers whose controls are open.
    @State var expandedFilterLayerIDs: Set<UUID> = []
    /// Drag-to-reorder of the Post Processing layers (see `ReorderDrag.swift`).
    @State var filterLayerReorder = FilterLayerReorderState()
    /// The Post Processing "Import .threshfx…" file picker.
    @State var isImportingFilter = false
    @State var filterImportRequest: EmbeddedFormula?
    @State private var newSceneDraft: FractalPreset?
    @State private var createdSceneToLoad: FractalPreset?
    @State private var isConfirmingResetReplacement = false
    @State private var saveConfirmationMessage: String?
    @State private var isControlFinderPresented = false
    @State private var workspaceSize: CGSize = .zero
    /// Explore's second level is the user's library tree, persisted as a
    /// kind plus a folder path rather than as a hard-coded smart-view route.
    @SceneStorage("ContentView.exploreLibraryKind") private var exploreLibraryKindRaw = LibraryItemKind.scene.rawValue
    @SceneStorage("ContentView.exploreLibraryCategory") private var exploreLibraryCategoryRaw: String?
    /// Selected sidebar tag row (a tag moved out of the tag strip); nil = none.
    @SceneStorage("ContentView.exploreLibraryTag") private var exploreLibraryTagRaw: String?
    /// Tags shown as rows in the Explore sidebar rather than in the tag strip.
    @AppStorage(SceneTagging.sidebarTagsDefaultsKey) private var sidebarTagsRaw = ""
    @AppStorage("hasCompletedIntroOnboarding") var hasCompletedIntroOnboarding = false
    #if os(iOS)
    @State var isWelcomePresented = false
    #endif
    /// One-time first-run prompt to choose local vs iCloud storage.
    @State private var showStorageChoice = false
    #if os(macOS)
    @State var isHoldingNewSceneAdjustment = false
    @State var isHoldingImportSheetAdjustment = false
    @State var isHoldingExportSheetAdjustment = false
    #endif

    // Tab-local UI state (kept here because stored properties cannot live in
    // the per-tab `extension ContentView` files).
    @State var revealViewpointSafety = false
    @State var revealTransformID: UUID?
    @State var renamingGradientIndex: Int? = nil
    @State var renamingGradientName: String = ""
    /// Menu text size (Dynamic Type). Index into `DS.textSizeSteps`; the "Text
    /// Size" slider in Settings ▸ Display writes it and the menu body applies it
    /// via `.dynamicTypeSize`. Default is platform-aware (one step up on
    /// visionOS, system default elsewhere).
    @AppStorage(DS.textSizeStorageKey) var uiMenuTextSizeIndex: Int = DS.defaultTextSizeIndex
#if os(iOS)
    @AppStorage(TouchVisualizationSettings.defaultsKey) var showTouchIndicators: Bool = true
#endif
    @State var exportShareItem: ExportShareItem?

    // MARK: Canonical navigation projections

    /// Transitional panel projections are computed from the semantic route.
    /// They do not persist or synchronize a second navigation state.
    private var activeWorkspaceRoute: AppRoute {
        if appModel.navigationStore.currentRoute.workspaceRoot != nil {
            return appModel.navigationStore.currentRoute
        }
        return appModel.navigationStore.state.returnRoute ?? .explore(.jumpingOff)
    }

    var currentRoute: AppRoute {
        appModel.navigationStore.currentRoute
    }

    private var activeWorkspaceRoot: WorkspaceRoot {
        activeWorkspaceRoute.workspaceRoot ?? .explore
    }

    var settingsSubTab: SettingsSubTab {
        get {
            guard case .settings(let section) = appModel.navigationStore.currentRoute else { return .display }
            return section
        }
        nonmutating set { appModel.navigationStore.select(.settings(newValue)) }
    }

    var exploreLibrarySelectionBinding: Binding<LibrarySidebarSelection> {
        Binding(
            get: {
                let kind = LibraryItemKind(rawValue: exploreLibraryKindRaw) ?? .scene
                if let tag = exploreLibraryTagRaw,
                   SceneTagging.contains(SceneTagging.decodeSidebarTags(sidebarTagsRaw), tag: tag) {
                    return .tag(kind, tag)
                }
                guard let raw = exploreLibraryCategoryRaw, !raw.isEmpty else {
                    return .all(kind)
                }
                return .category(kind, path: raw.components(separatedBy: "/"))
            },
            set: { selection in
                switch selection {
                case .all(let kind):
                    exploreLibraryKindRaw = kind.rawValue
                    exploreLibraryCategoryRaw = nil
                    exploreLibraryTagRaw = nil
                case .category(let kind, let path):
                    exploreLibraryKindRaw = kind.rawValue
                    exploreLibraryCategoryRaw = path.joined(separator: "/")
                    exploreLibraryTagRaw = nil
                case .tag(let kind, let tag):
                    exploreLibraryKindRaw = kind.rawValue
                    exploreLibraryCategoryRaw = nil
                    exploreLibraryTagRaw = tag
                }
            }
        )
    }

    private var musicSectionBinding: Binding<MusicRailSection> {
        Binding(
            get: {
                guard case .input(let section) = appModel.navigationStore.lastRoute(for: .input) else {
                    return .playback
                }
                return section.canonical
            },
            set: { appModel.navigationStore.select(.input($0)) }
        )
    }

    var settingsSubTabBinding: Binding<SettingsSubTab> {
        Binding(get: { settingsSubTab }, set: { settingsSubTab = $0 })
    }

    private var sectionRailWidth: CGFloat {
        switch appModel.platformProfile.platform {
        case .visionOS: return 228
        case .iPadOS: return 208
        case .macOS: return 170
        }
    }

    private var immersiveLayoutMinimumWidth: CGFloat? {
        switch appModel.platformProfile.platform {
        case .visionOS: return 1240
        case .iPadOS: return nil
        case .macOS: return showsOuterNavigation ? 980 : 720
        }
    }

    private var immersiveLayoutMinimumHeight: CGFloat? {
        // iPad windows can be shorter than the desktop workspace in Stage
        // Manager, Split View, and while the software keyboard is visible.
        appModel.platformProfile.platform == .iPadOS ? nil : 576
    }

    private var usesCompactWorkspaceLayout: Bool {
        appModel.platformProfile.platform == .iPadOS && horizontalSizeClass == .compact
    }

    /// The iOS target shares its capability profile between iPad and iPhone,
    /// and the inspector forces a compact size class, so neither tells a
    /// phone-sized window from a narrow iPad inspector. The root sets
    /// `usesPhoneLayout` from the window size (an unfolded iPhone Duo gets
    /// the iPad layout). Keep the phone presentation deliberately shallower:
    /// both navigation levels scroll horizontally instead of consuming
    /// multiple rows above the actual controls.
    var usesPhoneWorkspaceLayout: Bool {
        usesPhoneLayout
    }

    var usesPortraitIPadLayout: Bool {
        appModel.platformProfile.platform == .iPadOS
            && workspaceSize != .zero
            && workspaceSize.height > workspaceSize.width
    }

    /// Shared definition consumed by the regular top-dock/rail grid, compact
    /// iPad grid, keyboard navigation, and any radial presentation.
    private var navigationHierarchy: NavigationHierarchy {
        NavigationHierarchy.application(availability: .resolve(
            profile: appModel.platformProfile,
            allowsCustomScenes: true,
            includesGestureEditing: supportsGestureEditing,
            includesMixedRealityScenes: includesMixedRealityScenes,
            includesQuickToggles: appModel.navigationStore.allowsQuickToggles
        ))
    }

    /// Reset only restores scene values, so pages that don't edit the scene
    /// leave it out. See `AppRoute.editsScene`.
    private var showsResetControl: Bool {
        appModel.navigationStore.currentRoute.editsScene
    }

    private var activeWorkspaceNavigationNodes: [NavigationHierarchy.Node] {
        navigationHierarchy.children(ofWorkspace: activeWorkspaceRoot)
    }

    /// The workspace's nodes from its section down to the open page.
    private var activeNavigationPath: [NavigationHierarchy.Node] {
        let store = appModel.navigationStore
        return activeWorkspaceNavigationNodes.lazy
            .map { $0.path(to: store.currentRoute, canonical: store.canonical) }
            .first { !$0.isEmpty } ?? []
    }

    /// The sub-page rows to show under the section bar: the children of each
    /// open branch, outermost first. Empty when the open page isn't nested.
    private var activeSubsectionLevels: [[NavigationHierarchy.Node]] {
        activeNavigationPath.filter(\.isBranch).map(\.children)
    }

    private var activeMusicPermutationCount: Int {
        guard cache.audioReactive.fractalAudioReactiveEnabled else { return 0 }
        return cache.audioReactive.musicReactiveMappings.count
    }

    private var isPrimaryWorkspaceSelection: Bool {
        appModel.navigationStore.currentRoute.workspaceRoot != nil
    }

    var hasShapeMusicMapping: Bool {
        cache.audioReactive.musicReactiveMappings.contains { mapping in
            let target = mapping.target.migrated
            return target == .iterations || target.isFormulaParam
        }
    }

    var hasFlashingMusicVisuals: Bool {
        cache.audioReactive.musicReactiveMappings.contains(where: \.hasFlashingRisk)
    }

        private var shouldUseWorkspaceLayout: Bool {
            appModel.platformProfile.platform != .visionOS
                || appModel.immersiveSpaceState == .open
        }

        private var isMenuContentVisible: Bool {
            appModel.platformProfile.platform != .visionOS
                || appModel.isMenuWindowVisible
        }

        private var shouldRenderInlineTopDock: Bool {
            appModel.platformProfile.platform != .visionOS
        }

        private var supportsGestureEditing: Bool {
            appModel.platformProfile.supports(.gestureEditing)
        }

    @AppStorage("qualityGoalPreference.v3") var qualityGoalPreferenceRaw: Int = QualityGoalPreference.simplified.rawValue
    var qualityGoalPreference: QualityGoalPreference {
        QualityGoalPreference(rawValue: qualityGoalPreferenceRaw) ?? .simplified
    }

    var body: some View {
        @Bindable var appModel = appModel

        let isShortcutOrnamentVisible = !shouldRenderInlineTopDock && appModel.immersiveSpaceState != .closed && appModel.isMenuWindowVisible && isRendererNavigationReady

        // Type-erased on purpose: with the whole menu tree in one concrete
        // type, Release/archive builds crash swift-frontend in ContentView.body
        // ("Possible non-terminating type substitution detected", Swift 6.4.2).
        // Splitting body into properties does not help under whole-module
        // optimization; only erasure cuts the type.
        AnyView(Group {
            if shouldUseWorkspaceLayout {
                immersiveLayout
            } else {
                preImmersiveLayout
            }
        })
        .overlay(alignment: .top) {
            VStack(spacing: 8) {
                // Surfaces ErrorReporter failures (preset/animation import, etc.) that
                // were previously reported but never shown. Transient: self-dismisses
                // and only renders while currentError is set.
                ErrorBannerView(errorReporter: appModel.errorReporter)


                if let saveConfirmationMessage {
                    Label(saveConfirmationMessage.localizedDisplay, systemImage: AppIcons.checkmarkCircleFill)
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(.ultraThinMaterial, in: Capsule())
                        .overlay(Capsule().strokeBorder(Color.green.opacity(0.45), lineWidth: 1))
                        .transition(.move(edge: .top).combined(with: .opacity))
                        .accessibilityLabel(saveConfirmationMessage.localizedDisplay)
                }
            }
            .padding(.top, 8)
        }
        .overlay(alignment: .bottomLeading) {
            LibraryLoadingOverlay()
        }
        .overlay {
            if let fileName = appModel.externalImportLoadingFileName {
                ZStack {
                    Color.black.opacity(0.22)

                    VStack(spacing: 12) {
                        ProgressView()
                            .controlSize(.large)
                        Text("Loading scene…")
                            .font(.headline)
                        Text(fileName)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .frame(maxWidth: 280)
                    }
                    .padding(.horizontal, 24)
                    .padding(.vertical, 20)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14)
                            .strokeBorder(Color.secondary.opacity(0.2), lineWidth: 1)
                    )
                    .shadow(radius: 16)
                }
                .transition(.opacity)
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Loading scene \(fileName)")
            }
        }
        .animation(
            motionSensitiveAnimation(.easeInOut(duration: 0.16)),
            value: appModel.externalImportLoadingFileName
        )
        .environment(\.menuAdjustmentActions, MenuAdjustmentActions(
            begin: { appModel.beginMenuAdjustment() },
            end: { appModel.endMenuAdjustment() }
        ))
        .environment(\.derivedValueProvider, DerivedValueProvider(
            resolve: { [cache] id in cache.liveDerivedValue(for: id) },
            musicActive: cache.isMusicReactiveActive
        ))
        #if os(visionOS)
        // Menu text size (Settings ▸ Display ▸ Text Size). Enlarges the menu's
        // semantic-font text crisply via Dynamic Type and reflows around it,
        // leaving icons and chrome geometry untouched.
        .dynamicTypeSize(DS.textSize(forIndex: uiMenuTextSizeIndex))
        #endif
        .animation(motionSensitiveAnimation(.easeInOut(duration: 0.3)), value: appModel.immersiveSpaceState)
        .background { menuSurfaceBackground }
        .overlay { menuSurfaceBorder }
        .thresholdGlassBackground(cornerRadius: 20, isEnabled: !isSliderWindowFading)
        // Holding an Audio Reactivity isolate control temporarily turns the
        // controls into a transparent preview surface. It remains in the view
        // hierarchy so the same press reliably receives its touch-up edge.
        .opacity(isMenuContentVisible && !appModel.isAudioReactivityIsolationPreviewActive ? 1 : 0)
        .animation(motionSensitiveAnimation(.easeInOut(duration: 0.18)), value: isMenuContentVisible)
        .allowsHitTesting(isMenuContentVisible)
        .thresholdTopDockOrnament(isVisible: isShortcutOrnamentVisible) {
            topDockOrnament
                .padding(.bottom, 10)
                .opacity(isSliderWindowFading ? 0 : 1)
                .allowsHitTesting(!isSliderWindowFading)
                .animation(motionSensitiveAnimation(.easeInOut(duration: 0.18)), value: isSliderWindowFading)
        }
        #if os(visionOS)
        .ornament(visibility: isShortcutOrnamentVisible ? .visible : .hidden,
                  attachmentAnchor: .scene(.topLeading), contentAlignment: .bottomLeading) {
            WindowFrameRateView()
                .opacity(isSliderWindowFading ? 0 : 1)
        }
        #endif
        .onHover { hovering in
            // Treat gaze-hover as active UI interaction for robust gesture suppression.
            appModel.setMenuHovering(hovering)
        }
        .onAppear {
            // First-run: prompt once for the storage location (local vs iCloud).
            // On iPad the welcome/safety flow is presented first by the app
            // root; the storage prompt follows once it completes (see
            // `onChange(of: hasCompletedIntroOnboarding)` below).
            if handlesStorageChoice && hasCompletedIntroOnboarding && !StorageLocation.shared.hasChosenMode {
                showStorageChoice = true
            }
            appModel.openShapeMenuHandler = {
                withMotionSensitiveAnimation(.easeInOut(duration: 0.2)) {
                    activateMusicSection(.parameters)
                }
            }
            appModel.isShapeMenuActiveHandler = {
                if case .input(.parameters) = appModel.navigationStore.currentRoute { return true }
                guard case .shape(let section) = appModel.navigationStore.currentRoute else { return false }
                return [.formula, .primitives, .hands, .encyclopedia].contains(section)
            }
            appModel.openRenderMenuHandler = {
                withMotionSensitiveAnimation(.easeInOut(duration: 0.2)) {
                    activateShapeSection(.performance)
                }
            }
            appModel.isRenderMenuActiveHandler = {
                appModel.navigationStore.currentRoute.workspaceRoot == .quality
            }
            appModel.openQuickTogglesHandler = {
                withMotionSensitiveAnimation(.easeInOut(duration: 0.2)) {
                    appModel.navigationStore.select(.quickToggles)
                }
            }
            appModel.isQuickTogglesActiveHandler = {
                appModel.navigationStore.currentRoute == .quickToggles
            }
            appModel.openNewSceneEditorHandler = openNewSceneEditor
            // iPadOS: the always-mounted renderer root owns this handler so the
            // radial menu can open the editor after the inspector collapses.
            #if os(macOS)
            appModel.openAnimationEditorHandler = {
                openAnimationEditor()
            }
            #endif
            cache.startSync(with: appModel.renderSettings, appModel: appModel)
            normalizeDesktopSelectionIfNeeded()
            #if os(visionOS)
            spatialRadialMenu.installActivationHandler(owner: spatialActivationOwner) { nodeID in
                guard let node = navigationHierarchy.node(withID: nodeID) else { return }
                withMotionSensitiveAnimation(.easeInOut(duration: 0.2)) {
                    activateNavigationNode(node)
                }
            }
            #endif
        }
        .onDisappear {
            cache.stopSync()
            appModel.openNewSceneEditorHandler = nil
            #if os(macOS)
            appModel.openAnimationEditorHandler = nil
            #endif
            #if os(visionOS)
            spatialRadialMenu.removeActivationHandler(owner: spatialActivationOwner)
            #endif
        }
        .onChange(of: appModel.navigationStore.currentRoute) { _, _ in
            normalizeDesktopSelectionIfNeeded()
        }
        .onChange(of: appModel.immersiveSpaceState) { _, _ in
            // When the renderer is not ready, snap back to Explore so the user
            // never gets stuck on a tab that requires active rendering.
            if shouldGateRendererNavigation, !isRendererNavigationReady, activeWorkspaceRoot != .explore {
                withMotionSensitiveAnimation(.easeInOut(duration: 0.2)) { activateTopDock(.explore) }
            }
        }
        .onChange(of: appModel.rendererStartupWarmupComplete) { _, isReady in
            if shouldGateRendererNavigation, !isReady, activeWorkspaceRoot != .explore {
                withMotionSensitiveAnimation(.easeInOut(duration: 0.2)) { activateTopDock(.explore) }
            }
        }
        .onChange(of: scenePhase) { _, phase in
            // Returning to the app: re-mirror the store folder so any files added
            // or deleted while away (e.g. in the Files app) reflect immediately.
            if phase == .active { appModel.reloadStoresFromDisk() }
        }
        .onChange(of: hasCompletedIntroOnboarding) { _, completed in
            guard completed, handlesStorageChoice, !StorageLocation.shared.hasChosenMode else { return }
            Task { @MainActor in
                await Task.yield()
                showStorageChoice = true
            }
        }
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
        .sheet(item: $newSceneDraft, onDismiss: finishNewSceneEditor) { draft in
            StaticSceneSettingsView(preset: draft, presetManager: appModel.presetManager,
                                    effectCatalog: { appModel.effectCatalog },
                                    onCreated: { createdSceneToLoad = $0 })
        }
        .alert("Replace the reset point?", isPresented: $isConfirmingResetReplacement) {
            Button("Cancel", role: .cancel) {}
            Button("Replace Reset Point", role: .destructive) {
                saveCurrentAsResetDefaults()
            }
        } message: {
            Text("Reset will return to the current settings instead of the previous saved baseline.")
        }
        .sheet(isPresented: $isControlFinderPresented) {
            ControlFinderView(
                profile: appModel.platformProfile,
                onSelect: navigateFromControlFinder,
                onDismiss: { isControlFinderPresented = false },
                includesQuickToggles: appModel.navigationStore.allowsQuickToggles
            )
        }
        #if os(iOS)
        .fullScreenCover(isPresented: $isWelcomePresented) {
            FirstLaunchWindowView()
                .environment(appModel)
        }
        #endif
        .sheet(isPresented: Binding(
            get: { hostsSceneEditsReview && appModel.isSceneEditsReviewPresented },
            set: { appModel.isSceneEditsReviewPresented = $0 }
        )) {
            PendingSceneEditsView()
                .environment(appModel)
        }
        // Post Processing › Add Layer › Import .threshfx…: a filter file opens
        // like any other, and a filter lands as a new layer.
        .threshFXImporter(isPresented: $isImportingFilter, appModel: appModel)
        .modifier(SceneEditModePrompts(isHost: hostsSceneEditsReview))
        .onAppear { if hostsSceneEditsReview { appModel.sceneEditsReviewHosts += 1 } }
        .onDisappear { if hostsSceneEditsReview { appModel.sceneEditsReviewHosts -= 1 } }
        .sheet(item: $appModel.pendingExternalImport) { request in
            ExternalFileImportSheet(
                request: request,
                onPreview: {
                    previewExternalFile(request)
                },
                onImport: {
                    importExternalFile(request)
                },
                onCancel: {
                    cancelExternalFileImport(request)
                }
            )
            .environment(appModel)
            // A `.threshfx` also explains its kind, which needs more room.
            .presentationDetents(request.importedEffect != nil
                                 ? [.large] : [.height(390), .height(460)])
            .presentationDragIndicator(.hidden)
            .interactiveDismissDisabled()
        }
        #if os(macOS)
        // Sheets present as child windows on Mac, so the pointer leaves the
        // sidebar's hover region while they're open. Hold the panel open for
        // their lifetime the same way MusicTabView holds it for its popover.
        .onChange(of: newSceneDraft != nil) { _, isPresented in
            updateMacSheetMenuAdjustment(isPresented, holding: &isHoldingNewSceneAdjustment)
        }
        .onChange(of: appModel.pendingExternalImport != nil) { _, isPresented in
            updateMacSheetMenuAdjustment(isPresented, holding: &isHoldingImportSheetAdjustment)
        }
        #endif
    }

    #if os(macOS)
    func updateMacSheetMenuAdjustment(_ isPresented: Bool, holding flag: inout Bool) {
        guard flag != isPresented else { return }
        flag = isPresented
        if isPresented {
            appModel.beginMenuAdjustment()
        } else {
            appModel.endMenuAdjustment()
        }
    }
    #endif

    private var menuSurfaceFill: Color {
        colorScheme == .dark ? Color.black.opacity(0.8) : Color.white.opacity(0.72)
    }

    private var menuSurfaceStroke: Color {
        colorScheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.08)
    }

    private var usesSliderFocusPresentation: Bool {
        #if os(visionOS)
        fadeWindowWhileAdjustingSliders && parameterSliderPreview != nil
        #else
        parameterSliderPreview != nil
        #endif
    }

    private var isSliderWindowFading: Bool {
        #if os(visionOS)
        usesSliderFocusPresentation && parameterSliderPreview?.isAdjusting == true
        #else
        false
        #endif
    }

    @ViewBuilder
    private var menuSurfaceBackground: some View {
        if usesSliderFocusPresentation || panelBackground.replacesSystemSurface || dockInTitleBar {
            // The host panel (or visionOS glass) owns the continuous background,
            // so slider focus can fade the entire surface together.
            Color.clear
        } else if usesCompactWorkspaceLayout {
            // The iPad inspector is already a bounded system surface. Extending
            // a rectangular fill through its vertical safe-area insets removes
            // the empty bands left by treating that column as a floating card.
            Rectangle()
                .fill(menuSurfaceFill)
                .ignoresSafeArea(.container, edges: .vertical)
        } else {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(menuSurfaceFill)
        }
    }

    @ViewBuilder
    private var menuSurfaceBorder: some View {
        if !usesCompactWorkspaceLayout && !usesSliderFocusPresentation && !dockInTitleBar {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(menuSurfaceStroke, lineWidth: 1)
        }
    }

    @State var orbitAngularSpeed: Float = 0.15
    @State var orbitRandomWander: Float = 0.5
    @State var orbitBeatReactive = false
    @State var orbitMomentumDamping: Float = 2

    private func motionSensitiveAnimation(_ animation: Animation) -> Animation? {
        reduceMotion ? nil : animation
    }

    private func withMotionSensitiveAnimation(_ animation: Animation, _ updates: () -> Void) {
        if reduceMotion {
            updates()
        } else {
            withAnimation(animation, updates)
        }
    }

    private var updateResetPointAction: some View {
        Button("Update Reset Point") { isConfirmingResetReplacement = true }
    }

    private var resetControl: some View {
        ResetControl(onReset: resetCurrentFractalSettings)
            .contextMenu { updateResetPointAction }
            .accessibilityAction(named: Text("Update Reset Point")) {
                isConfirmingResetReplacement = true
            }
    }

    private func resetCurrentFractalSettings() {
        // Tween the reset the same way scene switching does: snapshot the current
        // displayed values, apply the reset target, then ease back to it (rather
        // than snapping). commitSceneTransition is a no-op when the transition
        // duration is 0 or an animation is playing.
        // A drag still easing must not write its value back over the reset.
        DragSmoothingClock.shared.cancelAll()
        appModel.renderSettings.beginSceneTransitionSnapshot()
        if let preset = appModel.activeResetPreset {
            appModel.presetManager.loadPreset(
                preset,
                into: appModel.renderSettings,
                resetEnvironment: true
            )
            appModel.applyPresetGestureOverridesIfNeeded(for: preset)
            appModel.syncGestureProcessor()
        } else {
            appModel.applyFractalDefaults()
        }
        appModel.renderSettings.commitSceneTransition()
        cache.loadFromSettings()
        cache.invalidateSpaceWarpPresentation()
        // Back at the saved state, the scene has no edits left to keep.
        appModel.captureCurrentSceneEdits()
    }

    private func saveCurrentAsResetDefaults() {
        guard appModel.saveCurrentAsFractalDefaults() else { return }
        if let activeResetPreset = appModel.activeResetPreset {
            // Preserve the source scene's identity so keyboard scene cycling can
            // still locate it after the user replaces its reset values.
            appModel.rememberActiveResetPreset(activeResetPreset)
        } else {
            appModel.rememberActiveResetPresetFromCurrent()
        }
        cache.loadFromSettings()
        showSaveConfirmation(String(localized: "Reset point updated"))
    }

    func openNewSceneEditor() {
        guard newSceneDraft == nil, createdSceneToLoad == nil else { return }
        newSceneDraft = FractalGridView.newScenePreset(from: appModel.renderSettings,
                                                       pipeline: appModel.parameterPipeline,
                                                       embeddedFormula: appModel.activeEmbeddedFormula)
        // A new scene made from one the user chose to embed starts embedded
        // too. Only that choice is carried: whether a scene came from a
        // self-contained file is no reason to embed a new one.
        newSceneDraft?.embedsEffects = appModel.openSceneEmbedsEffects
    }

    /// Closing the editor without saving must leave the original scene active.
    /// Wait for sheet dismissal because loading a scene also hides the menu.
    private func finishNewSceneEditor() {
        guard let saved = createdSceneToLoad else { return }
        createdSceneToLoad = nil
        appModel.loadStaticScene(saved, options: .currentSceneDraft)
        appModel.dismissMenuWindowForSceneLoad()
    }

    private func showSaveConfirmation(_ message: String) {
        withMotionSensitiveAnimation(.easeOut(duration: 0.18)) {
            saveConfirmationMessage = message
        }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2.4))
            guard saveConfirmationMessage == message else { return }
            withMotionSensitiveAnimation(.easeIn(duration: 0.16)) {
                saveConfirmationMessage = nil
            }
        }
    }

    private func previewExternalFile(_ request: ExternalFileImportRequest) {
        withAnimation(.easeInOut(duration: 0.2)) {
            routeExternalFile(request)
        }
        #if os(visionOS)
        // No scene switcher panel on visionOS to host the preview card, so
        // the sheet stays up and keeps its Import / Cancel buttons.
        appModel.previewExternalImport(request)
        #else
        // Dismiss the sheet and preview live; the scene switcher panel shows
        // the file as the active scene with Import / Discard in its context menu.
        appModel.beginInteractiveExternalPreview(request)
        #endif
        cache.loadFromSettings()
    }

    private func importExternalFile(_ request: ExternalFileImportRequest) {
        withAnimation(.easeInOut(duration: 0.2)) {
            routeExternalFile(request)
        }
        appModel.importExternalFile(request)
        cache.loadFromSettings()
    }

    private func cancelExternalFileImport(_ request: ExternalFileImportRequest) {
        appModel.cancelExternalImport(request)
        cache.loadFromSettings()
    }

    private func routeExternalFile(_ request: ExternalFileImportRequest) {
        switch request.payload {
        case .preset(let preset):
            if preset.isCustomScenePreset {
                activateExploreSection(.customScenes)
            } else if preset.hasMusicReactiveMappings {
                activateExploreSection(.musicReactive)
            } else {
                activateExploreSection(.jumpingOff)
            }
        case .animation:
            appModel.navigationStore.select(.animationLibrary)
        case .effect:
            // An effect changes the scene on screen; the sheet already says
            // where its controls are, so the current page stays.
            break
        }
    }
    
    // MARK: - Pre-Immersive Layout
    
    private var preImmersiveLayout: some View {
        let isTransitioning = appModel.immersiveSpaceState == .inTransition

        return VStack(spacing: 16) {
            Text("Threshold")
                .font(.title2.bold())

            // Feature icon row
            HStack(spacing: 14) {
                ForEach([
                    ("cube.transparent", "Fractals", Color.indigo),
                    ("hand.raised.fingers.spread", "Gestures", Color.green),
                    ("waveform", "Reactive", Color.blue),
                    ("paintbrush.pointed.fill", "Lights", Color.pink),
                ] as [(String, String, Color)], id: \.0) { icon, label, color in
                    VStack(spacing: 5) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(color.opacity(0.16))
                            Image(systemName: icon)
                                .font(.system(size: IconSize.large, weight: .semibold))
                                .foregroundStyle(color)
                        }
                        .frame(width: 44, height: 44)
                        Text(label.localizedDisplay)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            ToggleImmersiveSpaceButton()

#if os(visionOS)
            PassthroughToggle()
                .frame(maxWidth: PassthroughToggleMetrics.launchWindowToggleWidth)
#endif

            VStack(spacing: 8) {
                ProgressView()
                Text("Compiling shaders — first launch may take a moment…")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .opacity(isTransitioning ? 1 : 0)
            .animation(.easeInOut(duration: 0.2), value: isTransitioning)
        }
        .padding(30)
        .frame(
            minWidth: PassthroughToggleMetrics.launchWindowMinimumWidth,
            idealWidth: PassthroughToggleMetrics.launchWindowWidth,
            maxWidth: PassthroughToggleMetrics.launchWindowWidth,
            minHeight: 280
        )
    }
    
    // MARK: - Immersive Layout (Sidebar + Content)
    
    private var immersiveLayout: some View {
        Group {
            if usesPopoutControls {
                popoutWorkspaceLayout
            } else if usesPhoneWorkspaceLayout {
                phoneStudioLayout
            } else if usesCompactWorkspaceLayout {
                compactWorkspaceLayout
            } else {
                regularWorkspaceLayout
            }
        }
        .padding(.horizontal, usesPhoneWorkspaceLayout ? 6 : 12)
        .background {
            GeometryReader { proxy in
                Color.clear
                    .allowsHitTesting(false)
                    .onAppear { workspaceSize = proxy.size }
                    .onChange(of: proxy.size) { _, newSize in
                        workspaceSize = newSize
                    }
            }
        }
        // The system inspector supplies the outer vertical boundary on iPad.
        // Keeping desktop card padding here exposed two black strips above and
        // below an otherwise full-height controls column.
        .padding(.vertical, usesCompactWorkspaceLayout ? 0 : 10)
        .frame(minWidth: immersiveLayoutMinimumWidth, minHeight: immersiveLayoutMinimumHeight)
        #if os(macOS)
        .overlay(alignment: .topTrailing) {
            if !showsOuterNavigation { closeControlsButton.padding(8) }
        }
        .toolbar { if dockInTitleBar && showsOuterNavigation { titleBarDock } }
        #endif
    }

    private var regularWorkspaceLayout: some View {
        VStack(spacing: 10) {
#if os(macOS) || os(iOS)
            if showsOuterNavigation && !dockInTitleBar {
                HStack(spacing: 0) {
                    topDockOrnament
                    Spacer(minLength: 0)
                }
            }
#endif
            HStack(spacing: 0) {
                if showsOuterNavigation {
                    // ── LEFT: Context Rail ──
                    sectionRail

                    Divider()
                }
                
                // ── RIGHT: Content Panel ──
                VStack(spacing: 0) {
                    contentPanel
                    
                    Divider()
                    
                    // ── BOTTOM BAR: Persistent controls ──
                    bottomBar
                }
            }
        }
    }

    /// Compact inspector layout used by iPhone and narrow iPad windows. The persistent
    /// 208-point rail left too little room for the editor; sections become a
    /// horizontal, keyboard/VoiceOver-addressable strip and the bottom bar only
    /// keeps actions that are meaningful on iPad.
    private var compactWorkspaceLayout: some View {
        VStack(spacing: 8) {
            topDockOrnament

            compactSectionBar

            subsectionRows

            Divider()

            contentPanel

            // On iPhone and iPad the bar holds only scene actions, so pages
            // that don't edit the scene give its height to their content.
            if showsResetControl {
                Divider()

                compactBottomBar
            }
        }
    }

    /// iPhone presents the former sidebar hierarchy as a bottom-tab studio.
    /// The primary workspaces stay fixed at the bottom, their contextual
    /// destinations form a scrollable row immediately above, and infrequent
    /// utilities/actions live under More so editor content gets the height.
    private var phoneStudioLayout: some View {
        VStack(spacing: 0) {
            contentPanel

            Divider()

            if isPrimaryWorkspaceSelection {
                if activeWorkspaceRoot == .explore {
                    phoneExploreTabs
                } else {
                    subsectionRows
                        .padding(.horizontal, 8)
                        .padding(.top, 6)
                    phoneSectionTabs
                }
                Divider()
            }

            phoneWorkspaceTabs
        }
    }

    /// A side-bar pop-out: the rail outside presents the navigation levels,
    /// so only the destination's controls appear here.
    /// Type-erased: a third opaque layout branch in `body` crashes the
    /// Release compiler (Swift 6.4.2, opaque type substitution in SILGen).
    private var popoutWorkspaceLayout: AnyView {
        AnyView(VStack(spacing: 0) {
            contentPanel

            if showsResetControl {
            Divider()

            HStack(spacing: 10) {
                resetControl

                Spacer(minLength: 8)

                compactUtilityButton(String(localized: "Find"), systemImage: AppIcons.magnifyingglass) {
                    presentControlFinder()
                }
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 4)
            }
        })
    }

    /// One row per open branch: the sub-pages of the open section (and of
    /// any open sub-page below it), under the section bar.
    @ViewBuilder
    private var subsectionRows: some View {
        let levels = activeSubsectionLevels
        if !levels.isEmpty {
            VStack(spacing: 6) {
                ForEach(Array(levels.enumerated()), id: \.offset) { _, nodes in
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            Image(systemName: "arrow.turn.down.right")
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                                .accessibilityHidden(true)
                            ForEach(nodes) { node in
                                compactSectionButton(
                                    title: node.title,
                                    systemImage: node.systemImage,
                                    isSelected: isNavigationNodeSelected(node),
                                    isActive: cache.showsActivityDot(for: node)
                                ) { activateNavigationNode(node) }
                            }
                        }
                        .padding(.horizontal, 2)
                    }
                }
            }
        }
    }

    private var phoneSectionTabs: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(activeWorkspaceNavigationNodes) { node in
                    let isActive = cache.showsActivityDot(for: node)
                    Button {
                        withMotionSensitiveAnimation(.easeInOut(duration: 0.16)) {
                            activateNavigationNode(node)
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Label(node.title, systemImage: node.systemImage)
                            if isActive { NavigationActivityDot() }
                        }
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                            .padding(.horizontal, 10)
                            .frame(minHeight: 38)
                            .background(
                                Capsule().fill(
                                    isNavigationNodeSelected(node)
                                        ? Color.accentColor.opacity(0.20)
                                        : Color.secondary.opacity(0.08)
                                )
                            )
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(isNavigationNodeSelected(node) ? .primary : .secondary)
                    .accessibilityAddTraits(isNavigationNodeSelected(node) ? .isSelected : [])
                    .accessibilityValue(isActive ? "Active" : "")
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
        }
        .frame(minHeight: 48)
    }

    /// Explore's second level (All, pinned tags, folders; Scenes then
    /// Animations) for the layouts without the side rail.
    private var exploreLibraryRows: [LibrarySidebarRow] {
        let index = appModel.library.index
        return [LibraryItemKind.scene, .animation].flatMap { kind in
            LibrarySidebarCatalog.section(
                kind: kind,
                index: index,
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

    /// Long-hold on a pinned tag sends it back to the tag strip.
    @ViewBuilder
    private func exploreRowMenu(_ row: LibrarySidebarRow) -> some View {
        if let tag = row.selection.sidebarTag {
            Button {
                removeSidebarTag(tag)
            } label: {
                Label("Remove from Menu", systemImage: "pin.slash")
            }
        }
    }

    /// The phone's second-level row for Explore, styled as `phoneSectionTabs`.
    private var phoneExploreTabs: some View {
        let selection = exploreLibrarySelectionBinding.wrappedValue
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(exploreLibraryRows) { row in
                    let isSelected = row.selection == selection
                    Button {
                        withMotionSensitiveAnimation(.easeInOut(duration: 0.16)) {
                            exploreLibrarySelectionBinding.wrappedValue = row.selection
                        }
                    } label: {
                        Label(row.title, systemImage: row.icon)
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                            .padding(.horizontal, 10)
                            .frame(minHeight: 38)
                            .background(
                                Capsule().fill(
                                    isSelected
                                        ? Color.accentColor.opacity(0.20)
                                        : Color.secondary.opacity(0.08)
                                )
                            )
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(isSelected ? .primary : .secondary)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                    .contextMenu { exploreRowMenu(row) }
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
        }
        .frame(minHeight: 48)
    }

    /// The compact bar's second-level buttons for Explore.
    @ViewBuilder
    private var compactExploreButtons: some View {
        let selection = exploreLibrarySelectionBinding.wrappedValue
        ForEach(exploreLibraryRows) { row in
            compactSectionButton(
                title: row.title,
                systemImage: row.icon,
                isSelected: row.selection == selection
            ) { exploreLibrarySelectionBinding.wrappedValue = row.selection }
            .contextMenu { exploreRowMenu(row) }
        }
    }

    private var phoneWorkspaceTabs: some View {
        HStack(spacing: 0) {
            ForEach(navigationHierarchy.workspaceRoots) { node in
                phoneWorkspaceTab(node)
            }

            phoneMoreTab
        }
        .padding(.horizontal, 2)
        .padding(.top, 3)
        .padding(.bottom, 5)
    }

    @ViewBuilder
    private func phoneWorkspaceTab(_ node: NavigationHierarchy.Node) -> some View {
        if case .workspace(let root) = node.target {
            let isSelected = isPrimaryWorkspaceSelection && activeWorkspaceRoot == root
            Button {
                withMotionSensitiveAnimation(.easeInOut(duration: 0.16)) {
                    activateNavigationNode(node)
                }
            } label: {
                VStack(spacing: 2) {
                    ZStack(alignment: .topTrailing) {
                        Image(systemName: node.systemImage)
                            .font(.system(size: 16, weight: .semibold))
                        topDockBadge(for: root)
                    }
                    Text(node.title)
                        .font(.system(size: 9.5, weight: .semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.72)
                }
                .frame(maxWidth: .infinity)
                .frame(minHeight: 46)
                .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .navigationActivityBadge(for: node)
            .accessibilityAddTraits(isSelected ? .isSelected : [])
        }
    }

    private var phoneMoreTab: some View {
        Menu {
            Button(action: presentControlFinder) {
                Label("Find Controls", systemImage: AppIcons.magnifyingglass)
            }

            if showsResetControl {
                Divider()

                Button(action: resetCurrentFractalSettings) {
                    Label("Reset", systemImage: AppIcons.arrowCounterclockwise)
                }

                updateResetPointAction
            }

            Divider()

            // Settings is the last utility, so it is always the bottom item,
            // right above the More button, whatever else the page adds.
            ForEach(navigationHierarchy.utilityRoots) { node in
                Button {
                    activateNavigationNode(node)
                } label: {
                    Label(node.title, systemImage: node.systemImage)
                }
            }
        } label: {
            VStack(spacing: 2) {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 16, weight: .semibold))
                Text("More")
                    .font(.system(size: 9.5, weight: .semibold))
            }
            .frame(maxWidth: .infinity)
            .frame(minHeight: 46)
            .foregroundStyle(isPrimaryWorkspaceSelection ? Color.secondary : Color.accentColor)
            .contentShape(Rectangle())
        }
        // As written, top to bottom. The default order on iPhone puts the
        // first item nearest the button instead.
        .menuOrder(.fixed)
        .buttonStyle(.plain)
        .accessibilityLabel("More studio tabs and actions")
        .accessibilityAddTraits(isPrimaryWorkspaceSelection ? [] : .isSelected)
    }

    private var compactSectionBar: some View {
        Group {
            // Explore's folders and tags can outnumber a two-row grid, so it
            // always takes the scrolling row.
            if usesPortraitIPadLayout && !usesPhoneWorkspaceLayout && activeWorkspaceRoot != .explore {
                VStack(spacing: 8) {
                    LazyVGrid(
                        columns: secondLevelColumns(for: activeWorkspaceNavigationNodes.count),
                        spacing: 8
                    ) {
                        ForEach(activeWorkspaceNavigationNodes) { node in
                            compactSectionButton(
                                title: node.title,
                                systemImage: node.systemImage,
                                isSelected: isNavigationNodeSelected(node),
                                isActive: cache.showsActivityDot(for: node),
                                fillsGridCell: true
                            ) { activateNavigationNode(node) }
                        }
                    }

                }
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        if activeWorkspaceRoot == .explore {
                            compactExploreButtons
                        } else {
                            ForEach(activeWorkspaceNavigationNodes) { node in
                                compactSectionButton(
                                    title: node.title,
                                    systemImage: node.systemImage,
                                    isSelected: isNavigationNodeSelected(node),
                                    isActive: cache.showsActivityDot(for: node)
                                ) { activateNavigationNode(node) }
                            }
                        }

                        // The portrait iPad bar never lists the utilities.
                        if !(usesPortraitIPadLayout && !usesPhoneWorkspaceLayout) {
                            Divider()
                                .frame(height: 28)

                            ForEach(navigationHierarchy.utilityRoots) { node in
                                compactSectionButton(
                                    title: node.title,
                                    systemImage: node.systemImage,
                                    isSelected: isNavigationNodeSelected(node),
                                    isActive: cache.showsActivityDot(for: node)
                                ) { activateNavigationNode(node) }
                            }
                        }
                    }
                    .padding(.horizontal, 2)
                }
                .frame(minHeight: 44)
            }
        }
    }

    private func secondLevelColumns(for itemCount: Int) -> [GridItem] {
        let columnCount = max(1, (itemCount + 1) / 2)
        return Array(repeating: GridItem(.flexible(), spacing: 8), count: columnCount)
    }

    private func compactSectionButton(
        title: String,
        systemImage: String,
        isSelected: Bool,
        isActive: Bool = false,
        fillsGridCell: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Label(title, systemImage: systemImage)
                if isActive { NavigationActivityDot() }
            }
                .font(.caption.weight(.semibold))
                .lineLimit(1)
                .padding(.horizontal, 11)
                .frame(minHeight: 40)
                .frame(maxWidth: fillsGridCell ? .infinity : nil)
                .background(
                    Capsule().fill(isSelected ? Color.blue.opacity(0.20) : Color.secondary.opacity(0.08))
                )
                .overlay(
                    Capsule().strokeBorder(isSelected ? Color.blue.opacity(0.38) : Color.secondary.opacity(0.14), lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
        .foregroundStyle(isSelected ? .primary : .secondary)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityValue(isActive ? "Active" : "")
    }

    /// Scene actions only. Find and the utility pages sit in the dock above,
    /// so they stay reachable on pages that drop this bar.
    private var compactBottomBar: some View {
        HStack(spacing: 10) {
            resetControl

            Spacer(minLength: 8)

            if !usesPhoneWorkspaceLayout {
                if appModel.navigationStore.allowsQuickToggles {
                    compactUtilityButton(AppRoute.quickToggles.title, systemImage: "switch.2", isEmphasized: true) {
                        withMotionSensitiveAnimation(.easeInOut(duration: 0.2)) {
                            appModel.navigationStore.select(.quickToggles)
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 4)
    }

    private func compactUtilityButton(
        _ title: String,
        systemImage: String,
        isEmphasized: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 15, weight: .semibold))
                .frame(width: 38, height: 38)
                .background(Circle().fill(isEmphasized ? Color.orange.opacity(0.38) : Color.secondary.opacity(0.10)))
                .overlay(Circle().strokeBorder(isEmphasized ? Color.orange.opacity(0.70) : Color.secondary.opacity(0.16), lineWidth: 1))
        }
        .buttonStyle(.plain)
        .foregroundStyle(isEmphasized ? .primary : .secondary)
        .accessibilityLabel(title)
        .help(title)
    }
    
    // MARK: - Top Dock

    private var topDockBar: some View {
        #if os(macOS)
        macTopDockBar
        #else
        HStack(spacing: 10) {
            ForEach(navigationHierarchy.workspaceRoots) { node in
                workspaceRootPill(node)
            }

            Divider()
                .frame(height: 24)

            findControlsButton
        }
        #endif
    }

    #if os(macOS)
    /// Mac: the scene workspaces as one segmented track on the left; Quality,
    /// which is about the renderer rather than the scene, sits apart on the
    /// right beside Find.
    private var macTopDockBar: some View {
        HStack(spacing: 8) {
            workspaceTrack
            Spacer(minLength: 10)
            trailingDockButtons
                .padding(.trailing, onClose == nil ? 6 : 0)
            closeControlsButton
        }
    }

    @ViewBuilder
    private var closeControlsButton: some View {
        if let onClose {
            Button(action: onClose) {
                Image(systemName: AppIcons.xmark)
                    .font(.system(size: 13, weight: .semibold))
                    .frame(width: 30, height: 30)
                    .modifier(MacDockButtonPlate())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help("Close Controls")
            .accessibilityLabel("Close Controls")
        }
    }

    /// The same two halves as window toolbar items, so AppKit lines them up
    /// with the stoplights and keeps them clickable.
    @ToolbarContentBuilder
    private var titleBarDock: some ToolbarContent {
        ToolbarItem(placement: .navigation) { workspaceTrack }
            .sharedBackgroundVisibility(.hidden)
        ToolbarSpacer(.flexible)
        ToolbarItem(placement: .primaryAction) { trailingDockButtons }
            .sharedBackgroundVisibility(.hidden)
    }

    private var isQualityNode: (NavigationHierarchy.Node) -> Bool {
        { node in
            if case .workspace(.quality) = node.target { return true }
            return false
        }
    }

    private var workspaceTrack: some View {
        HStack(spacing: 2) {
            ForEach(navigationHierarchy.workspaceRoots.filter { !isQualityNode($0) }) { node in
                workspaceSegment(node)
            }
        }
        .padding(3)
        .background(RoundedRectangle(cornerRadius: 11, style: .continuous)
            .fill(Color.secondary.opacity(0.12)))
    }

    private var trailingDockButtons: some View {
        HStack(spacing: 8) {
            ForEach(navigationHierarchy.workspaceRoots.filter(isQualityNode)) { node in
                qualityDockButton(node)
            }

            Button(action: presentControlFinder) {
                Image(systemName: AppIcons.magnifyingglass)
                    .font(.system(size: 13, weight: .semibold))
                    .frame(width: 30, height: 30)
                    .modifier(MacDockButtonPlate())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help("Find any control or setting (⌘K)")
            .accessibilityLabel("Find controls")
        }
    }

    /// The Detail page's button, drawn like the Find button beside it.
    @ViewBuilder
    private func qualityDockButton(_ node: NavigationHierarchy.Node) -> some View {
        if case .workspace(let root) = node.target {
            let isActive = activeWorkspaceRoot == root && isPrimaryWorkspaceSelection
            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    activateNavigationNode(node)
                }
            } label: {
                HStack(spacing: 6) {
                    ZStack(alignment: .topTrailing) {
                        Image(systemName: node.systemImage)
                            .font(.system(size: 13, weight: .semibold))
                        topDockBadge(for: root)
                    }
                    Text(node.title)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                }
                .padding(.horizontal, 10)
                .frame(height: 30)
                .modifier(MacDockButtonPlate(isActive: isActive))
            }
            .buttonStyle(.plain)
            .foregroundStyle(isActive ? .primary : .secondary)
            .navigationActivityBadge(for: node)
            .accessibilityAddTraits(isActive ? .isSelected : [])
        }
    }

    /// One workspace in the Mac segmented track: the selected one is raised.
    @ViewBuilder
    private func workspaceSegment(_ node: NavigationHierarchy.Node) -> some View {
        if case .workspace(let root) = node.target {
            let isActive = activeWorkspaceRoot == root && isPrimaryWorkspaceSelection
            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    activateNavigationNode(node)
                }
            } label: {
                HStack(spacing: 6) {
                    ZStack(alignment: .topTrailing) {
                        Image(systemName: node.systemImage)
                            .font(.system(size: 13, weight: .semibold))
                        topDockBadge(for: root)
                    }
                    Text(node.title)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 6)
                .background {
                    if isActive {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color(nsColor: .controlBackgroundColor).opacity(colorScheme == .dark ? 0.55 : 1))
                            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.10), lineWidth: 1))
                            .shadow(color: .black.opacity(0.12), radius: 1, y: 0.5)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(isActive ? .primary : .secondary)
            .navigationActivityBadge(for: node)
            .accessibilityAddTraits(isActive ? .isSelected : [])
        }
    }
    #endif

    /// Narrow-iPad variant of the dock. The single scrolling row fits only the
    /// first three workspaces in the inspector column, and with no scroll
    /// indicator the remaining roots (and Find) read as if they do not exist.
    /// Wrapping them into rows keeps every workspace one tap away, matching how
    /// `compactSectionBar` already handles its own overflow.
    private var wrappedTopDockBar: some View {
        let roots = navigationHierarchy.workspaceRoots
        // Adaptive rather than a fixed column count: a fixed 3-up grid truncated
        // "Explore" and "Quality" to "Expl…"/"Qual…" in the portrait inspector,
        // while a wider Stage Manager window has room for all three across.
        return VStack(spacing: 8) {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 132), spacing: 8)], spacing: 8) {
                ForEach(roots) { node in
                    workspaceRootPill(node, fillsGridCell: true)
                }
            }
            // Find and the utility pages live here rather than in the bottom
            // bar, which only scene pages show.
            HStack(spacing: 8) {
                ForEach(navigationHierarchy.utilityRoots) { node in
                    utilityRootButton(node)
                }
                Spacer(minLength: 0)
                findControlsButton
            }
        }
    }

    private func utilityRootButton(_ node: NavigationHierarchy.Node) -> some View {
        let isActive: Bool = {
            guard case .route(let route) = node.target else { return false }
            let current = appModel.navigationStore.currentRoute
            if case .settings = route, case .settings = current { return true }
            return route == current
        }()
        return Button {
            withMotionSensitiveAnimation(.easeInOut(duration: 0.2)) {
                activateNavigationNode(node)
            }
        } label: {
            Image(systemName: node.systemImage)
                .font(.system(size: 15, weight: .semibold))
                .frame(width: 38, height: 38)
                .background(Circle().fill(isActive ? Color.blue.opacity(0.18) : Color.secondary.opacity(0.08)))
                .overlay(Circle().strokeBorder(isActive ? Color.blue.opacity(0.22) : Color.secondary.opacity(0.16), lineWidth: 1))
        }
        .buttonStyle(.plain)
        .foregroundStyle(isActive ? .primary : .secondary)
        .accessibilityLabel(node.title)
        .accessibilityAddTraits(isActive ? .isSelected : [])
        .help(node.title)
    }

    @ViewBuilder
    private func workspaceRootPill(_ node: NavigationHierarchy.Node, fillsGridCell: Bool = false) -> some View {
        if case .workspace(let root) = node.target {
            let isActive = activeWorkspaceRoot == root && isPrimaryWorkspaceSelection
            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    activateNavigationNode(node)
                }
            } label: {
                HStack(spacing: 8) {
                    ZStack(alignment: .topTrailing) {
                        Image(systemName: node.systemImage)
                            .font(.system(size: IconSize.medium, weight: .semibold))
                        topDockBadge(for: root)
                    }
                    Text(node.title)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .frame(maxWidth: fillsGridCell ? .infinity : nil)
                .background(
                    Capsule()
                        .fill(isActive ? Color.blue.opacity(0.18) : Color.clear)
                )
                .overlay(
                    Capsule()
                        .strokeBorder(isActive ? Color.blue.opacity(0.22) : Color.secondary.opacity(0.14), lineWidth: 1)
                )
            }
            .buttonStyle(.plain)
            .foregroundStyle(isActive ? .primary : .secondary)
            .navigationActivityBadge(for: node)
            .accessibilityAddTraits(isActive ? .isSelected : [])
        }
    }

    private var findControlsButton: some View {
        Button(action: presentControlFinder) {
            Label("Find", systemImage: AppIcons.magnifyingglass)
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 13)
                .padding(.vertical, 10)
                .background(Capsule().fill(Color.secondary.opacity(0.08)))
                .overlay(Capsule().strokeBorder(Color.secondary.opacity(0.16), lineWidth: 1))
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .help("Find any control or setting (⌘K)")
        .accessibilityLabel("Find controls")
        #if !os(macOS)
        .keyboardShortcut("k", modifiers: .command)
        #endif
    }

    private var topDockOrnament: some View {
#if os(visionOS)
        // On visionOS the ornament's plate is the system glass — supplying our own
        // translucent RoundedRectangle fill on top of it fought the glass and left
        // the bar reading as an empty transparent card with no visible icons/text.
        // Use glassBackgroundEffect as the sole plate and keep the content in front.
        topDockBar
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .thresholdGlassBackground(cornerRadius: 18, isEnabled: !isSliderWindowFading)
#elseif os(iOS)
        Group {
            if usesPortraitIPadLayout && !usesPhoneWorkspaceLayout {
                wrappedTopDockBar
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    topDockBar
                        .padding(.horizontal, usesPhoneWorkspaceLayout ? 10 : 14)
                        .padding(.vertical, usesPhoneWorkspaceLayout ? 6 : 10)
                }
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(panelBackground.chromeFill ?? (colorScheme == .dark ? Color.black.opacity(0.82) : Color.white.opacity(0.72)))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(colorScheme == .dark ? Color.white.opacity(0.10) : Color.black.opacity(0.14), lineWidth: 1)
        )
#else
        topDockBar
            .padding(.horizontal, 4)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(panelBackground.chromeFill ?? Color(nsColor: .windowBackgroundColor))
            // A rule, not `Divider()`: this bar sits in an HStack, which turns
            // a Divider vertical — it drew a full-height line down the middle
            // of the bar, between Look and Quality.
            .overlay(alignment: .bottom) {
                Rectangle()
                    .fill(.separator)
                    .frame(height: 1)
            }
#endif
    }

    // MARK: - Context Rail

    private var sectionRail: some View {
        VStack(spacing: 0) {
            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 8) {
                    if activeWorkspaceRoot == .explore {
                        exploreLibraryRail
                    } else {
                        ForEach(activeWorkspaceNavigationNodes) { node in
                            railBranch(node, depth: 0)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .top)
            }
            .frame(maxHeight: .infinity, alignment: .top)

            VStack(spacing: 8) {
                Divider()
                    .padding(.vertical, 4)

                let leadingUtilities = navigationHierarchy.utilityRoots.filter(isLeadingUtilityNode)
                ForEach(leadingUtilities) { node in
                    railButton(
                        title: node.title,
                        systemImage: node.systemImage,
                        isSelected: isNavigationNodeSelected(node),
                        emphasis: utilityEmphasis(for: node)
                    ) {
                        activateNavigationNode(node)
                    }
                }

                if !pinnedRailControls.isEmpty {
                    // Without a leading utility (no Gestures entry on this
                    // platform) the divider above already separates Quick
                    // Access; a second one would sit directly under it.
                    if !leadingUtilities.isEmpty {
                        Divider()
                            .padding(.vertical, 4)
                    }

                    HStack {
                        Label("Quick Access", systemImage: AppIcons.pinFill)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 4)
                        Button("Clear") {
                            appModel.navigationStore.dispatch(.clearPins)
                        }
                        .buttonStyle(.plain)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.blue)
                        .accessibilityLabel("Clear Quick Access")
                    }
                    .padding(.horizontal, 4)

                    LazyVGrid(
                        columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3),
                        alignment: .leading,
                        spacing: 8
                    ) {
                        ForEach(pinnedRailControls, id: \.self) { control in
                            pinnedRailButton(
                                title: control.title,
                                systemImage: control.systemImage,
                                isSelected: isPinnedRouteSelected(control),
                                pinControl: control
                            ) {
                                activatePinnedRoute(control)
                            }
                        }
                    }
                }

                ForEach(navigationHierarchy.utilityRoots.filter { !isLeadingUtilityNode($0) }) { node in
                    railButton(
                        title: node.title,
                        systemImage: node.systemImage,
                        isSelected: isNavigationNodeSelected(node),
                        emphasis: utilityEmphasis(for: node)
                    ) {
                        activateNavigationNode(node)
                    }
                }
            }
            .padding(.top, 8)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(width: sectionRailWidth)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    /// Explore mirrors the user's folders in the existing second-level rail.
    /// There is no intermediate smart-view column and no duplicate category
    /// picker in the content area.
    private var exploreLibraryRail: some View {
        let index = appModel.library.index
        let selection = exploreLibrarySelectionBinding.wrappedValue
        return Group {
            ForEach([LibraryItemKind.scene, .animation], id: \.rawValue) { kind in
                libraryRailSection(
                    LibrarySidebarCatalog.section(
                        kind: kind,
                        index: index,
                        allItemCount: FractalGridView.catalogItemCount(kind: kind, presetManager: appModel.presetManager),
                        tagCategories: FractalGridView.tagCategories(
                            kind: kind,
                            sidebarTagsRaw: sidebarTagsRaw,
                            presetManager: appModel.presetManager,
                            animationManager: appModel.animationManager
                        )
                    ),
                    selection: selection
                )
            }
        }
    }

    @ViewBuilder
    private func libraryRailSection(
        _ section: LibrarySidebarSection,
        selection: LibrarySidebarSelection
    ) -> some View {
        Text(section.kind.displayName.uppercased())
            .font(.caption2.weight(.bold))
            .foregroundStyle(.tertiary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10)
            .padding(.top, section.kind == .scene ? 2 : 10)

        ForEach(section.rows) { row in
            if let tag = row.selection.sidebarTag {
                libraryRailButton(row, isSelected: row.selection == selection) {
                    exploreLibrarySelectionBinding.wrappedValue = row.selection
                }
                // Long-hold, or right-click, removes the row (the tag itself
                // stays, back in the tag strip). Separate from Quick Access pins.
                .contextMenu {
                    Button {
                        removeSidebarTag(tag)
                    } label: {
                        Label("Remove from Menu", systemImage: "pin.slash")
                    }
                }
            } else {
                libraryRailButton(row, isSelected: row.selection == selection) {
                    exploreLibrarySelectionBinding.wrappedValue = row.selection
                }
            }
        }
    }

    private func removeSidebarTag(_ tag: String) {
        let selection = exploreLibrarySelectionBinding.wrappedValue
        if let current = selection.sidebarTag, current.caseInsensitiveCompare(tag) == .orderedSame {
            exploreLibrarySelectionBinding.wrappedValue = .all(selection.kind)
        }
        sidebarTagsRaw = SceneTagging.removingSidebarTag(tag, from: sidebarTagsRaw)
    }

    private func libraryRailButton(
        _ row: LibrarySidebarRow,
        isSelected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: row.icon)
                    .font(.system(size: IconSize.small, weight: .semibold))
                    .frame(width: 16)
                Text(row.title)
                    .font(.footnote.weight(.semibold))
                    .lineLimit(1)
                Spacer(minLength: 0)
                if let count = row.itemCount {
                    Text(count, format: .number)
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(.leading, 10 + CGFloat(row.depth) * 12)
            .padding(.trailing, 10)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(isSelected ? Color.blue.opacity(0.18) : Color.clear)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(isSelected ? Color.blue.opacity(0.22) : Color.secondary.opacity(0.10), lineWidth: 1)
        )
        .foregroundStyle(isSelected ? .primary : .secondary)
    }

    @ViewBuilder
    private func topDockBadge(for root: WorkspaceRoot) -> some View {
        switch root {
        case .look where cache.activeDynamicEffectCount > 0:
            countBadge(cache.activeDynamicEffectCount, color: .pink)
        case .input where activeMusicPermutationCount > 0:
            countBadge(activeMusicPermutationCount, color: .green)
        case .shape where cache.isSphericalInversionActive:
            dotBadge(color: .indigo)
        case .explore where appModel.sceneEditModeID != nil:
            // A scene is in Edit Mode: its changes are being kept.
            dotBadge(color: .orange)
        default:
            EmptyView()
        }
    }

    /// Utility entries that get a standing accent tint in the rail so people
    /// notice them: Shortcut in orange, Gestures in purple.
    private func utilityEmphasis(for node: NavigationHierarchy.Node) -> Color? {
        switch node.target {
        case .route(.quickToggles): return .orange
        case .route(.gestures): return .purple
        default: return nil
        }
    }

    /// A rail entry and, while it is open, its sub-pages indented beneath it.
    private func railBranch(_ node: NavigationHierarchy.Node, depth: Int) -> AnyView {
        let isOpen = node.isBranch && isNavigationNodeSelected(node)
        return AnyView(VStack(spacing: 6) {
            railButton(
                title: node.title,
                systemImage: node.systemImage,
                // An open branch is a heading; its open sub-page is the selection.
                isSelected: !node.isBranch && isNavigationNodeSelected(node),
                pinControl: node.isBranch ? nil : pinnedRailControl(for: node.target),
                disclosure: node.isBranch ? isOpen : nil,
                // Once open, the sub-pages show their own dots.
                isActive: !isOpen && cache.showsActivityDot(for: node),
                // Nested rows are narrower; the indent rule stands in for the icon.
                showsIcon: depth == 0
            ) {
                activateNavigationNode(node)
            }
            if isOpen {
                VStack(spacing: 6) {
                    ForEach(node.children) { child in
                        railBranch(child, depth: depth + 1)
                    }
                }
                .padding(.leading, 8)
                .overlay(alignment: .leading) {
                    Capsule()
                        .fill(Color.secondary.opacity(0.25))
                        .frame(width: 2)
                        .padding(.leading, 2)
                        .padding(.vertical, 6)
                }
            }
        })
    }

    @ViewBuilder
    private func railButton(title: String, systemImage: String, isSelected: Bool, emphasis: Color? = nil, pinControl: AppRoute? = nil, disclosure: Bool? = nil, isActive: Bool = false, showsIcon: Bool = true, action: @escaping () -> Void) -> some View {
        let isPinned = pinControl.map { pinnedRailControls.contains($0) } ?? false

        HStack(spacing: 2) {
            Button(action: action) {
                HStack(spacing: 10) {
                    if showsIcon {
                        Image(systemName: systemImage)
                            .font(.system(size: IconSize.medium, weight: .semibold))
                            .frame(width: 18)
                    }

                    Text(title.localizedDisplay)
                        .font(.footnote.weight(.semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)

                    if isActive {
                        Spacer(minLength: 0)
                        NavigationActivityDot()
                    }
                    if let disclosure {
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right")
                            .font(.system(size: IconSize.small, weight: .bold))
                            .rotationEffect(.degrees(disclosure ? 90 : 0))
                            .foregroundStyle(.tertiary)
                            .accessibilityHidden(true)
                    }
                }
                .padding(.leading, 10)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            .accessibilityValue(isActive ? "Active" : "")

            if let pinControl {
                Button {
                    togglePinnedRoute(pinControl)
                } label: {
                    Image(systemName: isPinned ? AppIcons.pinFill : AppIcons.pin)
                        .font(.system(size: IconSize.small, weight: .semibold))
                        .frame(width: 34, height: 42)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(isPinned ? Color.blue : Color.secondary.opacity(0.8))
                .help(isPinned ? "Remove \(title) from Quick Access" : "Pin \(title) to Quick Access")
                .accessibilityLabel(isPinned ? "Unpin \(title)" : "Pin \(title)")
            }
        }
        .padding(.trailing, pinControl == nil ? 10 : 4)
        .frame(maxWidth: .infinity, minHeight: 44)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(isSelected ? Color.blue.opacity(0.18) : (emphasis?.opacity(0.30) ?? Color.clear))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(isSelected ? Color.blue.opacity(0.22) : (emphasis?.opacity(0.65) ?? Color.secondary.opacity(0.10)), lineWidth: 1)
        )
        .foregroundStyle(isSelected || emphasis != nil ? .primary : .secondary)
    }

    private func pinnedRailButton(title: String, systemImage: String, isSelected: Bool, pinControl: AppRoute, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: IconSize.medium, weight: .semibold))
                .frame(maxWidth: .infinity)
                .frame(minHeight: 44)
                .background(
                    RoundedRectangle(cornerRadius: 10)
                        .fill(isSelected ? Color.blue.opacity(0.18) : Color.clear)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(isSelected ? Color.blue.opacity(0.22) : Color.secondary.opacity(0.10), lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
        .foregroundStyle(isSelected ? .primary : .secondary)
        .navigationActivityBadge(for: .route(pinControl))
        .help(title)
        .accessibilityLabel(title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityAction(named: Text("Remove from Quick Access")) {
            togglePinnedRoute(pinControl)
        }
        .contextMenu {
            Button("Remove from Quick Access", systemImage: AppIcons.pin) {
                togglePinnedRoute(pinControl)
            }
        }
    }

    private var pinnedRailControls: [AppRoute] {
        appModel.navigationStore.pinnedRouteIDs.compactMap(AppRoute.route(withStableID:))
    }

    private func countBadge(_ count: Int, color: Color) -> some View {
        Text("\(count)")
            .font(.system(size: 9, weight: .bold, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(.white)
            .frame(minWidth: 15, minHeight: 15)
            .padding(.horizontal, 2)
            .background(Capsule().fill(color))
            .offset(x: 9, y: -7)
            .accessibilityHidden(true)
    }

    /// Small filled dot for boolean "active" states (e.g. spherical inversion on the Shape tab).
    private func dotBadge(color: Color) -> some View {
        Circle()
            .fill(color)
            .frame(width: 8, height: 8)
            .overlay(Circle().strokeBorder(Color.white.opacity(0.85), lineWidth: 1))
            .offset(x: 5, y: -5)
            .accessibilityHidden(true)
    }

    private var shouldGateRendererNavigation: Bool {
        appModel.platformProfile.platform != .iPadOS
    }

    private var isRendererNavigationReady: Bool {
        switch appModel.platformProfile.platform {
        case .iPadOS:
            return true
        case .macOS:
            return appModel.rendererStartupWarmupComplete
        case .visionOS:
            return appModel.immersiveSpaceState == .open && appModel.rendererStartupWarmupComplete
        }
    }

    func dismissMenuWindowIfNeeded() {
#if os(visionOS)
        // Window visibility is acknowledged by the scene's onDisappear
        // callback; dismissWindow itself does not report success.
        dismissWindow(id: appModel.menuWindowID)
#endif
    }

    private func activateNavigationNode(_ node: NavigationHierarchy.Node) {
        switch appModel.navigationStore.activate(node.target) {
        case .openAnimationEditor:
            openAnimationEditor()
        case nil, .toggleRadialMenu, .dismissRadialMenu, .resetViewport, .centerViewport,
             .toggleAnimationPlayback, .selectRoute: break
        }
    }

    private func isNavigationNodeSelected(_ node: NavigationHierarchy.Node) -> Bool {
        if node.isBranch {
            return activeNavigationPath.contains { $0.id == node.id }
        }
        switch node.target {
        case .workspace(let root):
            return isPrimaryWorkspaceSelection && activeWorkspaceRoot == root
        case .route(let route):
            return appModel.navigationStore.currentRoute == appModel.navigationStore.canonical(route)
        case .command:
            return false
        }
    }

    private func isLeadingUtilityNode(_ node: NavigationHierarchy.Node) -> Bool {
        switch node.target {
        case .route(.gestures), .command(.openAnimationEditor): return true
        case .workspace, .route, .command: return false
        }
    }

    private func pinnedRailControl(
        for target: AppNavigationTarget
    ) -> AppRoute? {
        guard case .route(let route) = target, route.isPinnable else { return nil }
        return appModel.navigationStore.canonical(route)
    }

    private func activateTopDock(_ root: WorkspaceRoot) {
        guard root == .explore || isRendererNavigationReady else {
            appModel.navigationStore.select(.explore(.jumpingOff))
            return
        }
        appModel.navigationStore.selectRoot(root)
    }

    private func activateExploreSection(_ section: ExploreRailSection) {
        appModel.navigationStore.select(.explore(section))
    }

    private func activateShapeSection(_ section: ShapeRailSection) {
        appModel.navigationStore.select(.shape(section))
    }

    private func activateMusicSection(_ section: MusicRailSection) {
        appModel.navigationStore.select(.input(section))
    }

    private func presentControlFinder() {
        #if os(macOS)
        if let openControlFinderHandler = appModel.openControlFinderHandler {
            openControlFinderHandler()
            return
        }
        #endif
        isControlFinderPresented = true
    }

    private func navigateFromControlFinder(_ destination: ControlFinderDestination) {
        withMotionSensitiveAnimation(.easeInOut(duration: 0.2)) {
            switch destination.activate(in: appModel.navigationStore) {
            case .openAnimationEditor: openAnimationEditor()
            case nil, .toggleRadialMenu, .dismissRadialMenu, .resetViewport, .centerViewport,
                 .toggleAnimationPlayback, .selectRoute: break
            }
        }
    }

    private func togglePinnedRoute(_ control: AppRoute) {
        appModel.navigationStore.dispatch(.togglePin(control))
    }

    private func isPinnedRouteSelected(_ control: AppRoute) -> Bool {
        appModel.navigationStore.currentRoute == appModel.navigationStore.canonical(control)
    }

    private func activatePinnedRoute(_ control: AppRoute) {
        withAnimation(.easeInOut(duration: 0.2)) {
            appModel.navigationStore.select(control)
        }
    }

    /// Navigate from a Shortcut tile to the catalog-authored full-controls
    /// destination through the same canonical route reducer as every other
    /// presentation.
    func openQuickToggleRoute(_ route: AppRoute) {
        appModel.navigationStore.select(route)
    }

    // MARK: - Content Panel

    private var contentPanel: some View {
        Group {
            switch appModel.navigationStore.currentRoute {
            case .explore, .shape, .quality:
                fractalTabContent
            case .input(.parameters):
                parameterTabContent
            case .animationLibrary:
                animateTabContent
            case .look(.color), .look(.lighting), .look(.mapping), .look(.grading):
                coloringTabContent
            case .look(.motion), .look(.surface), .look(.lights), .look(.atmosphere), .look(.colorCycling):
                effectsTabContent
            case .input, .look(.reactive):
                MusicTabContent(cache: cache,
                                musicService: appModel.musicService,
                                audioHub: appModel.audioHub,
                                renderSettings: appModel.renderSettings,
                                tabSelection: musicSectionBinding)
            case .look(.transition):
                if let animationManager = appModel.animationManager {
                    TransitionTabContent(animationManager: animationManager, sceneWalker: appModel.sceneWalker,
                                         sceneLoads: appModel.renderSettings.sceneLoadGeneration)
                } else {
                    EmptyView()
                }
            case .gestures:
                if supportsGestureEditing {
                    gesturesTabContent
                } else {
                    settingsTabContent
                }
            case .quickToggles:
                quickTogglesTabContent
            case .settings:
                settingsTabContent
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func normalizeDesktopSelectionIfNeeded() {
        if !supportsGestureEditing, appModel.navigationStore.currentRoute == .gestures {
            appModel.navigationStore.select(.shape(.formula))
        }

        if !appModel.platformProfile.supports(.handTracking),
           appModel.navigationStore.currentRoute == .shape(.hands) {
            appModel.navigationStore.select(.shape(.formula))
        }
    }
    
    // MARK: - Bottom Bar
    
    private var bottomBar: some View {
        HStack(spacing: 14) {
            HStack(spacing: 10) {
                // The desktop bar keeps its height on every page; pages that
                // don't edit the scene leave the Reset slot empty.
                resetControl
                    .opacity(showsResetControl ? 1 : 0)
                    .allowsHitTesting(showsResetControl)
                    .accessibilityHidden(!showsResetControl)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            #if !os(iOS)
            ToggleImmersiveSpaceButton()
                .frame(width: 132)
            #endif

            HStack(spacing: 0) {
                Spacer(minLength: 0)
                EngineNameLabel()
                if showPerformanceInMenu {
                    BottomPerformanceStripView()
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    // ═══════════════════════════════════════════════════════════════════════════
    // MARK: - Fractal Tab
    // ═══════════════════════════════════════════════════════════════════════════
    // (Extracted to ContentView+FractalTab.swift)
    
    // ═══════════════════════════════════════════════════════════════════════════
    // MARK: - Animate Tab
    // ═══════════════════════════════════════════════════════════════════════════
    // (Extracted to ContentView+AnimateTab.swift)
    
    // ═══════════════════════════════════════════════════════════════════════════
    // MARK: - Coloring Tab
    // ═══════════════════════════════════════════════════════════════════════════
    // (Extracted to ContentView+ColoringTab.swift)
    
    // ═══════════════════════════════════════════════════════════════════════════
    // MARK: - Effects Tab
    // ═══════════════════════════════════════════════════════════════════════════
    // (Extracted to ContentView+EffectsTab.swift)
    
    // ═══════════════════════════════════════════════════════════════════════════
    // MARK: - Gestures Tab
    // ═══════════════════════════════════════════════════════════════════════════
    // (Extracted to ContentView+GesturesTab.swift)
    
}

// MARK: - Extracted Components
//
// ResetControl, ExternalFileImportSheet, and
// FPSIndicatorView moved to ContentViewComponents.swift (Phase 3 refactor).
// The platform-gated View helpers (thresholdGlassBackground, etc.) moved to
// ContentViewModifiers.swift.

#if os(visionOS)
#Preview(windowStyle: .automatic) {
    ContentView().environment(AppModel())
}
#else
#Preview {
    ContentView().environment(AppModel())
}
#endif

#if os(macOS)
/// The plate shared by the standalone buttons at the right of the Mac top bar.
private struct MacDockButtonPlate: ViewModifier {
    var isActive = false

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        content
            .background(shape.fill(isActive ? Color.blue.opacity(0.18) : Color.secondary.opacity(0.08)))
            .overlay(shape.strokeBorder(isActive ? Color.blue.opacity(0.22) : Color.secondary.opacity(0.16), lineWidth: 1))
            .contentShape(Rectangle())
    }
}
#endif
