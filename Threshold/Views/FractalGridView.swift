//
//  FractalGridView.swift
//  Threshold
//
//  Browse surface for scene discovery and recall.
//

import SwiftUI

enum FractalBrowseTab: String, CaseIterable, Sendable {
    case jumpingOff = "Jumping Off"
    case musicReactive = "Music Reactive"
    case animated = "Animated"
    case mixed = "Mixed"
    case customScenes = "Custom Scenes"

    /// The raw value is the saved tab name and the catalog key.
    var title: String { rawValue.localizedDisplay }

    var icon: String {
        switch self {
        case .jumpingOff: return "photo.on.rectangle.angled"
        case .musicReactive: return "waveform"
        case .animated: return "film.stack"
        case .mixed: return "circle.dashed.inset.filled"
        case .customScenes: return "chevron.left.forwardslash.chevron.right"
        }
    }
}

/// Category-ordered list of selectable formulas, used by both the Browse and
/// Shape tabs.
enum FractalFormulaOrder {
    static let orderedTypes: [FractalModelType] = makeOrderedTypes()

    /// Formula picker order: the catalog's own category declaration order, each
    /// category sorted by formula name. There is deliberately no hardcoded
    /// preferred category list — the catalog is the taxonomy
    /// (see CONTENT_MODEL_PROPOSAL.md §2.10).
    private static func makeOrderedTypes() -> [FractalModelType] {
        let selectable = FractalModelType.selectableCases
        var seen: [String: [FractalModelType]] = [:]
        var order: [String] = []
        for type in selectable {
            let category = type.category
            if seen[category] == nil { order.append(category) }
            seen[category, default: []].append(type)
        }
        return order.flatMap { category in
            (seen[category] ?? []).sorted {
                $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending
            }
        }
    }

}

private enum FractalSceneSelection: Equatable {
    case none
    case animation(UUID)
    case staticPreset(UUID)
}

/// How much each scene shows in the Explore list (Settings ▸ Display).
enum SceneListDensity: String, CaseIterable {
    case compact, expanded

    static let defaultsKey = "FractalGridView.sceneListDensity"

    #if os(iOS)
    static let platformDefault = SceneListDensity.compact
    #else
    static let platformDefault = SceneListDensity.expanded
    #endif
}

struct FractalGridView: View {
    @Environment(\.usesPhoneLayout) private var usesPhoneLayout
    @Environment(AppModel.self) private var appModel
    #if os(macOS)
    @State private var isHoldingSceneEditorAdjustment = false
    @State private var isHoldingSceneDeletionAdjustment = false
    #endif
    let animationManager: AnimationManager?
    let presetManager: PresetManager?
    let activeStaticSceneID: UUID?
    /// Filesystem-derived folder/category snapshot, so a folder with no scenes
    /// yet still appears as a category. Optional: hosts without one fall back
    /// to folder paths derived from loaded scenes.
    let libraryStore: LibraryStore?
    let usesListLayout: Bool
    var captureCurrentScene: ((FractalPreset) -> FractalPreset)? = nil
    var captureDeviceView: ((FractalPreset, Bool) -> SceneDeviceFraming?)? = nil
    var onCreateScene: (() -> Void)? = nil
    var onCreateAnimation: (() -> Void)? = nil
    var onEditScene: ((AnimationScene) -> Void)? = nil
    var onLoadAnimationScene: ((AnimationScene) -> Void)? = nil
    var onLoadStaticScene: ((FractalPreset) -> Void)? = nil
    /// Explore is selected by a folder scope. Content traits stay filters, so
    /// they never create another competing level in the navigation.
    var librarySelection: Binding<LibrarySidebarSelection>? = nil
    /// False when the workspace rail already lists the folder scopes, so the
    /// in-content folder menu would only repeat it.
    var showsLibraryScopeMenu = true
    @AppStorage(SceneTagging.customTagsDefaultsKey) private var customTagsRaw = ""
    /// Outside Edit Mode (iPhone, iPad, Vision Pro) edited scenes are not marked.
    @AppStorage(SceneEditMode.defaultsKey) private var sceneEditMode = false
    /// Tags pinned to the library sidebar instead of the tag strip.
    @AppStorage(SceneTagging.sidebarTagsDefaultsKey) private var sidebarTagsRaw = ""
    /// Observed so deleting a built-in tag re-renders the strip.
    @AppStorage(SceneTagging.deletedBuiltInTagsDefaultsKey) private var deletedBuiltInTagsRaw = ""
    /// Tag awaiting confirmation from the tag strip's Delete Tag… item.
    @State private var pendingTagDeletion: String?
    /// Sidebar tag row when no outer selection binding drives the grid.
    @SceneStorage("FractalGridView.sidebarTag") private var storedSidebarTag: String?
    @State private var isNewTagPromptPresented = false
    @State private var newTagName = ""
    /// Visible width of the tag area, so the tags wrap at it.
    @State private var tagAreaWidth: CGFloat = 0
    /// Scene that receives the tag created from a card's Tags ▸ New Tag… item;
    /// nil when the prompt came from the filter bar (the tag only gets selected).
    @State private var newTagTarget: SceneTagTarget?
    @SceneStorage("FractalGridView.libraryKind") private var storedLibraryKindRaw = LibraryItemKind.scene.rawValue
    /// Held here so toggling Settings ▸ Display re-renders every browse tab
    /// live: `sceneCatalogPresets` re-filters with the current opt-in.
    @AppStorage(MixedRealitySceneCatalogSettings.defaultsKey)
    private var includesMixedRealityScenes = false
    @SceneStorage("FractalGridView.selectedTag") private var selectedTag: String?
    /// Folder-derived category filter (e.g. "Caverns" or "Caverns/Ice Caves"),
    /// "/"-joined for `@SceneStorage`. nil means every category. Any folder
    /// created under Scenes/ (or the legacy Music Presets/) becomes a category
    /// here — see CONTENT_MODEL_PROPOSAL.md §2.4.
    @SceneStorage("FractalGridView.selectedCategory") private var selectedCategoryPathRaw: String?
    @State private var selectedStaticSceneForEdit: FractalPreset?
    @State private var pendingSceneDeletion: FractalPreset?
    @State private var sceneShareItem: ExportShareItem?
    @State private var isHoldingSceneShareAdjustment = false
    @State private var isSceneDeleteConfirmationPresented = false
    @State private var sceneDeletionPresentationTask: Task<Void, Never>?
    private let sceneColumns = [GridItem(.adaptive(minimum: 170, maximum: 280), spacing: 12)]

    /// Settings ▸ Display ▸ Scene List.
    @AppStorage(SceneListDensity.defaultsKey) private var sceneListDensity = SceneListDensity.platformDefault

    /// Compact: three short lines per card with the rating inside, so more
    /// scenes fit on screen. Expanded: the taller card.
    private var usesCompactCards: Bool { sceneListDensity == .compact }

    private var sceneCardMinHeight: CGFloat { usesCompactCards ? 0 : (usesListLayout ? 88 : 116) }
    private var sceneCardPadding: CGFloat { usesCompactCards ? 10 : (usesListLayout ? 8 : 12) }

    init(
        animationManager: AnimationManager?,
        presetManager: PresetManager?,
        activeStaticSceneID: UUID? = nil,
        libraryStore: LibraryStore? = nil,
        librarySelection: Binding<LibrarySidebarSelection>? = nil,
        showsLibraryScopeMenu: Bool = true,
        usesListLayout: Bool = false,
        captureCurrentScene: ((FractalPreset) -> FractalPreset)? = nil,
        captureDeviceView: ((FractalPreset, Bool) -> SceneDeviceFraming?)? = nil,
        onCreateScene: (() -> Void)? = nil,
        onCreateAnimation: (() -> Void)? = nil,
        onEditScene: ((AnimationScene) -> Void)? = nil,
        onLoadAnimationScene: ((AnimationScene) -> Void)? = nil,
        onLoadStaticScene: ((FractalPreset) -> Void)? = nil
    ) {
        self.animationManager = animationManager
        self.presetManager = presetManager
        self.activeStaticSceneID = activeStaticSceneID
        self.libraryStore = libraryStore
        self.captureCurrentScene = captureCurrentScene
        self.captureDeviceView = captureDeviceView
        self.onCreateScene = onCreateScene
        self.usesListLayout = usesListLayout
        self.librarySelection = librarySelection
        self.showsLibraryScopeMenu = showsLibraryScopeMenu
        self.onCreateAnimation = onCreateAnimation
        self.onEditScene = onEditScene
        self.onLoadAnimationScene = onLoadAnimationScene
        self.onLoadStaticScene = onLoadStaticScene
    }

    private var effectiveLibrarySelection: Binding<LibrarySidebarSelection> {
        Binding(
            get: {
                // Flat `if let` returns instead of chained `??`: the nested
                // coalescing here triggered a swift-frontend Mem2Reg assertion
                // ("terminator instruction must not have critical successors")
                // in Release builds (Swift 6.4, SILBuilder.cpp:843). Keep the
                // control flow simple until the compiler bug is fixed.
                if let selection = librarySelection?.wrappedValue {
                    return selection
                }
                if let tag = storedSidebarTag,
                   let kind = LibraryItemKind(rawValue: storedLibraryKindRaw) {
                    return .tag(kind, tag)
                }
                if let kind = LibraryItemKind(rawValue: storedLibraryKindRaw) {
                    return .all(kind)
                }
                return .all(.scene)
            },
            set: { selection in
                switch selection {
                case .all(let kind):
                    storedLibraryKindRaw = kind.rawValue
                    selectedCategoryPathRaw = nil
                    storedSidebarTag = nil
                case .category(let kind, let path):
                    storedLibraryKindRaw = kind.rawValue
                    selectedCategoryPathRaw = path.joined(separator: "/")
                    storedSidebarTag = nil
                case .tag(let kind, let tag):
                    storedLibraryKindRaw = kind.rawValue
                    selectedCategoryPathRaw = nil
                    storedSidebarTag = tag
                }
                librarySelection?.wrappedValue = selection
            }
        )
    }

    /// What one update of the view reads from the library, read once.
    /// `PresetManager.sceneCatalogPresets` rebuilds and sorts the whole catalog
    /// on every read, and the tag bar, the grid, the folder label and the two
    /// `onChange` checks below each used to read it for themselves.
    /// Actions (tagging, deleting) do not use this: they read the catalog as
    /// it is when they run.
    private struct LibraryPass {
        let catalog: [FractalPreset]
        let availableTags: [String]
        let sidebarSection: LibrarySidebarSection
    }

    private var libraryPass: LibraryPass {
        let catalog = allStaticPresets()
        return LibraryPass(catalog: catalog,
                           availableTags: availableTags(in: catalog),
                           sidebarSection: sidebarSection(catalog: catalog))
    }

    var body: some View {
        let pass = libraryPass
        VStack(spacing: 10) {
            tagFilterBar(pass)

            ScrollView(.vertical, showsIndicators: true) {
                LazyVStack(alignment: .leading, spacing: usesListLayout ? 10 : (usesCompactCards ? 12 : 18)) {
                    switch currentKind {
                    case .scene:
                        libraryScenesGrid(animationManager, pass: pass)
                    case .animation:
                        animatedScenesGrid(animationManager, pass: pass)
                    case .effect:
                        EmptyView()
                    }
                }
                .padding(.horizontal, usesListLayout ? 8 : 12)
                .padding(.vertical, usesListLayout ? 4 : 8)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .padding(.bottom, 8)
        .onAppear {
            dropFiltersThatHideEverything()
            presetManager?.refreshBundledPresets()
            // Refresh the folder tree so a category added in Finder/Files while
            // the app was elsewhere shows up on the next visit.
            libraryStore?.reload()
        }
        .onChange(of: currentKind) { _, _ in
            // Tag and type filters are shared by Scenes and Animations (and
            // persist across launches); one picked on the other side must not
            // leave this side's grid empty.
            dropFiltersThatHideEverything()
        }
        .onChange(of: pass.availableTags) { _, tags in
            if let selectedTag, !tags.contains(where: { $0.caseInsensitiveCompare(selectedTag) == .orderedSame }) {
                self.selectedTag = nil
            }
        }
        .onChange(of: pass.sidebarSection.rows.map(\.id)) { _, rowIDs in
            // Drop a selection whose folder disappeared, or that belongs to the
            // kind we just switched away from.
            guard let selected = selectedCategoryPath else { return }
            let stillExists = rowIDs.contains { row in
                guard case .category(let kind, let path) = row, kind == currentKind else { return false }
                return path.starts(with: selected) || selected.starts(with: path)
            }
            if !stillExists { selectedCategoryPath = nil }
        }
        .onDisappear {
            releaseSceneEditorAdjustment()
            releaseSceneShareAdjustment()
            finishSceneDeletion()
        }
        .sheet(item: $selectedStaticSceneForEdit, onDismiss: releaseSceneEditorAdjustment) { preset in
            if let presetManager {
                StaticSceneSettingsView(preset: preset, presetManager: presetManager,
                                        captureCurrentScene: captureCurrentScene,
                                        captureDeviceView: captureDeviceView)
            }
        }
        .sheet(item: $sceneShareItem, onDismiss: releaseSceneShareAdjustment) { item in
            ShareSheet(activityItems: [item.url])
        }
        .confirmationDialog("Remove Scene?", isPresented: $isSceneDeleteConfirmationPresented, presenting: pendingSceneDeletion) { preset in
            let isBundled = presetManager?.isBundledPreset(preset) == true
            Button(isBundled ? "Hide Scene" : "Delete Scene", role: .destructive) {
                if isBundled {
                    presetManager?.hideBundledPreset(preset)
                } else {
                    presetManager?.deletePreset(preset)
                }
                // A removed scene has nothing left to save its edits into.
                appModel.pendingSceneEdits.discard(preset.id)
                appModel.pendingSceneEdits.backupIfNeeded()
                finishSceneDeletion()
            }
            Button("Cancel", role: .cancel) { finishSceneDeletion() }
        } message: { preset in
            if presetManager?.isBundledPreset(preset) == true {
                Text("\(preset.name) will be hidden from the scene library. You can restore it in Settings.")
            } else {
                Text("\(preset.name) will be permanently removed from your scene library.")
            }
        }
        .onChange(of: isSceneDeleteConfirmationPresented) { _, isPresented in
            // Also release the panel when the dialog is dismissed with Escape
            // or by clicking outside it, without choosing either button.
            if !isPresented { finishSceneDeletion() }
        }
    }

    @ViewBuilder
    private func libraryScenesGrid(_ animationManager: AnimationManager?, pass: LibraryPass) -> some View {
        let presets = filteredStaticPresets(in: pass.catalog)
        let storedFileURLs = presetManager?.storedFileURLsByID ?? [:]
        // Once per pass: every card's context menu lists these (see sceneCard).
        let tagChoices = pass.availableTags
        let activeSelection = currentSceneSelection(
            currentScene: animationManager?.currentScene,
            visibleAnimationScenes: [],
            staticScenePresets: presets
        )

        VStack(alignment: .leading, spacing: 10) {
            browserHeader(
                title: libraryScopeLabel(pass),
                systemImage: selectedCategoryPath == nil ? "square.grid.2x2" : "folder",
                description: String(localized: "Scenes stored in this folder and its subfolders."),
                current: currentSceneSelectionLabel(
                    selection: activeSelection,
                    visibleAnimationScenes: [],
                    staticScenePresets: presets
                ),
                accentColor: .teal,
                showsPendingEdits: true
            )

            sceneCollectionLayout {
                if let onCreateScene {
                    newSceneCard(action: onCreateScene)
                }
                ForEach(Array(presets.enumerated()), id: \.offset) { _, preset in
                    sceneCard(
                        title: preset.name,
                        subtitle: preset.embeddedFormula?.name ?? preset.fractalType.displayName,
                        detail: staticSceneDetail(for: preset),
                        systemImage: "photo",
                        tags: preset.tags,
                        hasCustomDistanceEstimator: preset.embeddedFormula != nil,
                        rating: preset.rating,
                        onRate: { value in
                            var rated = preset
                            rated.rating = value
                            _ = presetManager?.updatePreset(rated)
                        },
                        isSelected: activeSelection == .staticPreset(preset.id),
                        onEdit: staticSceneEditAction(for: preset),
                        deleteTitle: sceneDeleteTitle(for: preset),
                        onDelete: { requestSceneDeletion(preset) },
                        onShare: {
                            // Share a clean copy: the rating and folder are
                            // this library's bookkeeping, not the scene's.
                            var shared = preset
                            shared.rating = 0
                            shared.categoryPath = nil
                            let cleanCopy = shared
                            shareScene { PresetManager.exportPresetFile(cleanCopy) }
                        },
                        revealURL: storedFileURLs[preset.id],
                        tagTarget: presetManager == nil ? nil : .staticPreset(preset.id),
                        tagChoices: tagChoices,
                        hasPendingEdits: (sceneEditMode || !SceneEditMode.isSetting)
                            && appModel.pendingSceneEdits.entry(for: preset.id) != nil
                    ) {
                        onLoadStaticScene?(preset)
                    }
                }
            }

            if presets.isEmpty, let status = presetManager?.loadingStatus {
                LibraryLoadingBanner(status: status)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 18)
            } else if presets.isEmpty {
                ContentUnavailableView {
                    Label("No Scenes Here", systemImage: "folder")
                } description: {
                    Text(hasActiveFilters
                         ? "The tag or type filter hides every scene in this folder."
                         : "Save or import scenes into this folder to see them here.")
                } actions: {
                    clearFiltersButton
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 18)
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.teal.opacity(0.08)))
    }

    /// Capture manual edits at tap time, excluding transient music modulation.
    /// The draft gets its own identity and stays out of the library until saved.
    static func newScenePreset(from settings: RenderSettings, pipeline: ParameterPipeline,
                               embeddedFormula: EmbeddedFormula?) -> FractalPreset {
        var preset = FractalPreset.fromState(pipeline.settledSceneState(in: settings),
                                             name: "",
                                             embeddedFormula: embeddedFormula)
        preset.platformVisibility = .forNewScene
        return preset
    }

    private func newSceneCard(action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: usesCompactCards ? 3 : 6) {
                Image(systemName: AppIcons.plusCircle)
                    .font(.title2)
                    .foregroundStyle(.tint)
                    .accessibilityHidden(true)
                Text("New Scene")
                    .font(.subheadline.weight(.semibold))
                Text("Use Current Tweaks")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, minHeight: sceneCardMinHeight)
            .padding(sceneCardPadding)
            .background(Color.accentColor.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
            .overlay {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(Color.accentColor.opacity(0.45), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
            }
            .contentShape(RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    @ViewBuilder
    private func animatedScenesGrid(_ animationManager: AnimationManager?, pass: LibraryPass) -> some View {
        // Explicit self: the local binding shadows the method inside its own
        // initializer on release-toolchain Swift (CI) even though the beta
        // toolchain resolves it — "cannot call value of non-function type".
        let animatedScenes = animationManager.map { self.animatedScenes(in: $0) } ?? []
        let staticScenePresets = filteredStaticPresets(in: pass.catalog)
        // Once per pass: every card's context menu lists these (see sceneCard).
        let tagChoices = pass.availableTags
        let activeSelection = currentSceneSelection(
            currentScene: animationManager?.currentScene,
            visibleAnimationScenes: animatedScenes,
            staticScenePresets: staticScenePresets
        )

        VStack(alignment: .leading, spacing: 10) {
            browserHeader(
                title: libraryScopeLabel(pass),
                systemImage: AppIcons.sparklesRectangleStack,
                description: String(localized: "Keyframed motion studies in this folder and its subfolders."),
                current: currentSceneSelectionLabel(
                    selection: activeSelection,
                    visibleAnimationScenes: animatedScenes,
                    staticScenePresets: staticScenePresets
                ),
                accentColor: .purple
            )

            if animatedScenes.isEmpty, let status = animationManager?.loadingStatus {
                LibraryLoadingBanner(status: status)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 18)
            } else if animatedScenes.isEmpty {
                ContentUnavailableView {
                    Label("No Animated Scenes", systemImage: AppIcons.sparklesRectangleStack)
                } description: {
                    Text(hasActiveFilters
                         ? "The tag or type filter hides every animation in this folder."
                         : "Create an animation with at least two keyframes to make it available here.")
                } actions: {
                    clearFiltersButton
                    if let onCreateAnimation {
                        Button(action: onCreateAnimation) {
                            Label("Create Animation", systemImage: AppIcons.plusCircleFill)
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 18)
            } else {
                sceneCollectionLayout {
                    ForEach(Array(animatedScenes.enumerated()), id: \.offset) { _, scene in
                        sceneCard(
                            title: scene.name,
                            subtitle: scene.fractalType?.displayName ?? String(localized: "Any fractal"),
                            detail: scene.attachedSong?.title ?? String(localized: "Visual-only scene"),
                            systemImage: scene.attachedSong == nil ? AppIcons.sparklesRectangleStack : AppIcons.musicNote,
                            tags: scene.tags,
                            showsFlashingWarning: scene.name.localizedCaseInsensitiveContains("ambient blur"),
                            hasCustomDistanceEstimator: scene.embeddedFormula != nil,
                            isSelected: activeSelection == .animation(scene.id),
                            onEdit: onEditScene.map { editScene in
                                { editScene(scene) }
                            },
                            onShare: {
                                var shared = scene
                                shared.categoryPath = nil
                                let cleanCopy = shared
                                shareScene { AnimationManager.exportSceneFile(cleanCopy) }
                            },
                            tagTarget: animationManager == nil ? nil : .animation(scene.id),
                            tagChoices: tagChoices
                        ) {
                            if let animationManager {
                                selectScene(scene, using: animationManager)
                            }
                        }
                    }
                }
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.purple.opacity(0.08)))
    }

    private func allStaticPresets() -> [FractalPreset] {
        (presetManager?.sceneCatalogPresets ?? []).filter { preset in
            // Skip transient utility entries if they ever leak into the shared preset list.
            preset.name != "__lastState__"
        }
    }

    private func filteredStaticPresets() -> [FractalPreset] {
        filteredStaticPresets(in: allStaticPresets())
    }

    private func filteredStaticPresets(in catalog: [FractalPreset]) -> [FractalPreset] {
        // A scene matches when its folder is the selected category or any folder
        // beneath it, so picking "Caverns" also shows "Caverns/Ice Caves". The
        // folder map is O(files) to build, so it is read once per pass.
        let selectedCategory = currentKind == .scene ? selectedCategoryPath : nil
        let categoryPaths = selectedCategory == nil ? nil : presetManager?.categoryPathsByPresetID
        return catalog.filter { preset in
            matchesSelectedTag(preset.tags)
                && matchesSidebarTag(preset.tags)
                && (selectedCategory.map { categoryPaths?[preset.id]?.starts(with: $0) ?? false } ?? true)
        }
    }



    @ViewBuilder
    private func sceneCollectionLayout<Content: View>(
        @ViewBuilder content: () -> Content
    ) -> some View {
        if usesListLayout {
            LazyVStack(alignment: .leading, spacing: 6) {
                content()
            }
        } else {
            LazyVGrid(columns: sceneColumns, spacing: usesCompactCards ? 8 : 12) {
                content()
            }
        }
    }

    private func staticSceneEditAction(for preset: FractalPreset) -> (() -> Void)? {
        guard presetManager != nil else { return nil }
        return {
            #if os(macOS)
            if !isHoldingSceneEditorAdjustment {
                isHoldingSceneEditorAdjustment = true
                appModel.beginMenuAdjustment()
            }
            #endif
            selectedStaticSceneForEdit = preset
        }
    }

    private func sceneDeleteTitle(for preset: FractalPreset) -> String {
        presetManager?.isBundledPreset(preset) == true ? String(localized: "Hide Built-in Scene…") : String(localized: "Delete Scene…")
    }

    private func requestSceneDeletion(_ preset: FractalPreset) {
        sceneDeletionPresentationTask?.cancel()
        #if os(macOS)
        // The context menu stops holding the auto-hiding panel open when it
        // closes. Keep the dialog's host mounted until confirmation finishes.
        if !isHoldingSceneDeletionAdjustment {
            isHoldingSceneDeletionAdjustment = true
            appModel.beginMenuAdjustment()
        }
        #endif
        pendingSceneDeletion = preset
        // Let the context menu finish dismissing before presenting its follow-up.
        sceneDeletionPresentationTask = Task { @MainActor in
            do {
                try await Task.sleep(for: .milliseconds(200))
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            isSceneDeleteConfirmationPresented = true
        }
    }

    private func finishSceneDeletion() {
        sceneDeletionPresentationTask?.cancel()
        sceneDeletionPresentationTask = nil
        isSceneDeleteConfirmationPresented = false
        pendingSceneDeletion = nil
        #if os(macOS)
        guard isHoldingSceneDeletionAdjustment else { return }
        isHoldingSceneDeletionAdjustment = false
        appModel.endMenuAdjustment()
        #endif
    }

    /// Exports off the main actor, then presents the system share sheet.
    private func shareScene(_ produce: @escaping @Sendable () -> URL?) {
        #if os(macOS)
        // The context menu stops holding the auto-hiding panel open when it
        // closes. Keep the sheet's host mounted through the export and the picker.
        if !isHoldingSceneShareAdjustment {
            isHoldingSceneShareAdjustment = true
            appModel.beginMenuAdjustment()
        }
        #endif
        Task {
            let url = await Task.detached(priority: .userInitiated) { produce() }.value
            if let url {
                sceneShareItem = ExportShareItem(url: url)
            } else {
                releaseSceneShareAdjustment()
            }
        }
    }

    private func releaseSceneShareAdjustment() {
        #if os(macOS)
        guard isHoldingSceneShareAdjustment else { return }
        isHoldingSceneShareAdjustment = false
        appModel.endMenuAdjustment()
        #endif
    }

    private func releaseSceneEditorAdjustment() {
        #if os(macOS)
        guard isHoldingSceneEditorAdjustment else { return }
        isHoldingSceneEditorAdjustment = false
        appModel.endMenuAdjustment()
        #endif
    }

    private func animatedScenes(in animationManager: AnimationManager) -> [AnimationScene] {
        let selectedCategory = currentKind == .animation ? selectedCategoryPath : nil
        let categoryPaths = selectedCategory == nil ? nil : animationManager.categoryPathsBySceneID
        return animationManager.scenes.filter { scene in
            scene.keyframes.count >= 2
                && matchesSelectedTag(scene.tags)
                && matchesSidebarTag(scene.tags)
                && (selectedCategory.map { categoryPaths?[scene.id]?.starts(with: $0) ?? false } ?? true)
        }
    }

    private func availableTags(in catalog: [FractalPreset]) -> [String] {
        let staticTags = catalog.flatMap(\.tags)
        let animationTags = (animationManager?.scenes ?? []).flatMap(\.tags)
        let customTags = SceneTagging.knownTags(customRaw: customTagsRaw)
        let sidebarTags = SceneTagging.decodeSidebarTags(sidebarTagsRaw)
        return Array(Set(SceneTagging.normalized(customTags + staticTags + animationTags, limit: nil)
            .filter { !SceneTagging.isReserved($0) && !SceneTagging.contains(sidebarTags, tag: $0) }))
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    // MARK: - Fractal type label

    static func fractalTypeLabel(for preset: FractalPreset) -> String {
        preset.embeddedFormula?.name ?? preset.fractalType.displayName
    }

    /// nil for an animation that runs on whatever fractal is active.
    static func fractalTypeLabel(for scene: AnimationScene) -> String? {
        scene.embeddedFormula?.name ?? scene.fractalType?.displayName
    }

    /// Whether every active filter together leaves the current kind's grid empty.
    private var currentKindFilteredResultsAreEmpty: Bool {
        switch currentKind {
        case .scene:
            return filteredStaticPresets().isEmpty
        case .animation:
            guard let animationManager else { return false }
            return animatedScenes(in: animationManager).isEmpty
        default:
            return false
        }
    }

    /// Drops a tag filter that leaves the current kind's grid empty, so
    /// switching kinds never shows an empty library just because of a filter
    /// chosen elsewhere.
    private func dropFiltersThatHideEverything() {
        // While the library is still loading everything is empty; keep filters.
        let hasUnfilteredItems: Bool = switch currentKind {
        case .scene: !allStaticPresets().isEmpty
        case .animation: (animationManager?.scenes ?? []).contains { $0.keyframes.count >= 2 }
        case .effect: false
        }
        guard hasUnfilteredItems, currentKindFilteredResultsAreEmpty else { return }
        if selectedTag != nil { selectedTag = nil }
    }

    private var hasActiveFilters: Bool {
        selectedTag != nil
    }

    @ViewBuilder
    private var clearFiltersButton: some View {
        if hasActiveFilters {
            Button("Clear Filters") {
                selectedTag = nil
            }
            .buttonStyle(.bordered)
        }
    }

    private func matchesSelectedTag(_ tags: [String]) -> Bool {
        guard let selectedTag else { return true }
        return SceneTagging.contains(tags, tag: selectedTag)
    }

    /// The tag row selected in the library sidebar, if any.
    private func matchesSidebarTag(_ tags: [String]) -> Bool {
        guard let tag = effectiveLibrarySelection.wrappedValue.sidebarTag else { return true }
        return SceneTagging.contains(tags, tag: tag)
    }

    /// Tag menu ▸ Pin to Menu: the tag leaves the strip and becomes a
    /// sidebar row. If it was the active strip filter, the sidebar row takes
    /// over so the visible scenes don't change. (Not Quick Access pinning.)
    private func pinTagToSidebar(_ tag: String) {
        sidebarTagsRaw = SceneTagging.addingSidebarTag(tag, to: sidebarTagsRaw)
        if let selectedTag, selectedTag.caseInsensitiveCompare(tag) == .orderedSame {
            self.selectedTag = nil
            effectiveLibrarySelection.wrappedValue = .tag(currentKind, tag)
        }
    }

    /// Removes a tag's sidebar row (back to the strip), leaving the row
    /// first if it was selected.
    private func removeTagFromSidebar(_ tag: String) {
        sidebarTagsRaw = SceneTagging.removingSidebarTag(tag, from: sidebarTagsRaw)
        if let current = effectiveLibrarySelection.wrappedValue.sidebarTag,
           current.caseInsensitiveCompare(tag) == .orderedSame {
            effectiveLibrarySelection.wrappedValue = .all(currentKind)
        }
    }

    /// Scenes and animations carrying `tag`, for the delete confirmation.
    private func itemCount(taggedWith tag: String) -> Int {
        allStaticPresets().filter { SceneTagging.contains($0.tags, tag: tag) }.count
            + (animationManager?.scenes ?? []).filter { SceneTagging.contains($0.tags, tag: tag) }.count
    }

    /// Tag menu ▸ Delete Tag: strips the tag from every scene and animation,
    /// then drops it from the vocabulary and the sidebar.
    private func deleteTag(_ tag: String) {
        for preset in allStaticPresets() where SceneTagging.contains(preset.tags, tag: tag) {
            setTag(tag, enabled: false, on: .staticPreset(preset.id))
        }
        for scene in animationManager?.scenes ?? [] where SceneTagging.contains(scene.tags, tag: tag) {
            setTag(tag, enabled: false, on: .animation(scene.id))
        }
        if let selectedTag, selectedTag.caseInsensitiveCompare(tag) == .orderedSame {
            self.selectedTag = nil
        }
        if let current = effectiveLibrarySelection.wrappedValue.sidebarTag,
           current.caseInsensitiveCompare(tag) == .orderedSame {
            effectiveLibrarySelection.wrappedValue = .all(currentKind)
        }
        SceneTagging.forgetTag(tag)
        // Keep the observed copies in step with what forgetTag wrote.
        sidebarTagsRaw = UserDefaults.standard.string(forKey: SceneTagging.sidebarTagsDefaultsKey) ?? ""
        customTagsRaw = UserDefaults.standard.string(forKey: SceneTagging.customTagsDefaultsKey) ?? ""
        deletedBuiltInTagsRaw = UserDefaults.standard.string(forKey: SceneTagging.deletedBuiltInTagsDefaultsKey) ?? ""
    }


    /// Scenes the grid can show under "All Scenes" (bundled and the user's),
    /// so the All row's count matches the grid. nil for other kinds, which
    /// keep the library index count.
    /// `catalog`: the scene catalog without utility entries, when the caller
    /// has already read it (here and in `tagCategories`).
    static func catalogItemCount(kind: LibraryItemKind, presetManager: PresetManager?,
                                 catalog: [FractalPreset]? = nil) -> Int? {
        guard kind == .scene, let presetManager else { return nil }
        if let catalog { return catalog.count }
        return presetManager.sceneCatalogPresets.filter { $0.name != "__lastState__" }.count
    }

    /// Sidebar tag rows for one section. Scenes always list every sidebar
    /// tag; animations only those some animation carries.
    static func tagCategories(
        kind: LibraryItemKind,
        sidebarTagsRaw: String,
        presetManager: PresetManager?,
        animationManager: AnimationManager?,
        catalog: [FractalPreset]? = nil
    ) -> [LibraryTagCategory] {
        let tags = SceneTagging.decodeSidebarTags(sidebarTagsRaw)
        guard !tags.isEmpty else { return [] }
        let tagLists: [[String]]
        switch kind {
        case .scene:
            tagLists = (catalog ?? (presetManager?.sceneCatalogPresets ?? [])
                .filter { $0.name != "__lastState__" })
                .map(\.tags)
        case .animation:
            tagLists = (animationManager?.scenes ?? [])
                .filter { $0.keyframes.count >= 2 }
                .map(\.tags)
        default:
            return []
        }
        return tags.compactMap { tag in
            let count = tagLists.filter { SceneTagging.contains($0, tag: tag) }.count
            guard kind == .scene || count > 0 else { return nil }
            return LibraryTagCategory(name: tag, count: count)
        }
    }

    // MARK: - Folder categories (see CONTENT_MODEL_PROPOSAL.md §2.4)

    /// Selected folder category as path components. nil = every category.
    private var selectedCategoryPath: [String]? {
        get {
            if let librarySelection {
                if case .category(_, let path) = librarySelection.wrappedValue {
                    return path
                }
                return nil
            }
            guard let raw = selectedCategoryPathRaw, !raw.isEmpty else { return nil }
            return raw.components(separatedBy: "/")
        }
        nonmutating set {
            if let librarySelection {
                let kind = currentKind
                librarySelection.wrappedValue = newValue.map { .category(kind, path: $0) } ?? .all(kind)
            } else {
                selectedCategoryPathRaw = newValue?.joined(separator: "/")
            }
        }
    }

    /// The content kind follows Explore's selected folder scope.
    private var currentKind: LibraryItemKind {
        effectiveLibrarySelection.wrappedValue.kind
    }

    /// Folder-derived rows for the current kind (All + every category).
    private func sidebarSection(catalog: [FractalPreset]) -> LibrarySidebarSection {
        LibrarySidebarCatalog.section(
            kind: currentKind,
            index: libraryStore?.index ?? .empty,
            allItemCount: Self.catalogItemCount(kind: currentKind, presetManager: presetManager, catalog: catalog),
            tagCategories: Self.tagCategories(
                kind: currentKind,
                sidebarTagsRaw: sidebarTagsRaw,
                presetManager: presetManager,
                animationManager: animationManager,
                catalog: catalog
            )
        )
    }

    private func selectLibraryScope(_ row: LibrarySidebarRow) {
        effectiveLibrarySelection.wrappedValue = row.selection
    }

    private func libraryScopeLabel(_ pass: LibraryPass) -> String {
        if let path = selectedCategoryPath, !path.isEmpty {
            return path.joined(separator: " / ")
        }
        if let tag = effectiveLibrarySelection.wrappedValue.sidebarTag {
            return tag
        }
        return pass.sidebarSection.rows.first?.title ?? String(localized: "All \(currentKind.displayName)")
    }

    @ViewBuilder
    private func tagFilterBar(_ pass: LibraryPass) -> some View {
        if currentKind == .scene || currentKind == .animation {
            VStack(alignment: .leading, spacing: 8) {
                if showsLibraryScopeMenu {
                    libraryScopeMenuButton(catalog: pass.catalog)
                }

                tagFilterStrip(tags: pass.availableTags)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color.secondary.opacity(0.06)))
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Filter the selected folder")
            .alert("New Tag", isPresented: $isNewTagPromptPresented) {
                TextField("Tag name", text: $newTagName)
                Button("Add") {
                    guard let tag = SceneTagging.registerCustomTag(newTagName) else { return }
                    if let newTagTarget {
                        setTag(tag, enabled: true, on: newTagTarget)
                    } else {
                        selectedTag = tag
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(newTagTarget == nil
                     ? "Then tag scenes from a scene's context menu: Tags."
                     : "The new tag is added to this scene.")
            }
            .confirmationDialog(
                "Delete Tag?",
                isPresented: Binding(
                    get: { pendingTagDeletion != nil },
                    set: { if !$0 { pendingTagDeletion = nil } }
                ),
                presenting: pendingTagDeletion
            ) { tag in
                Button("Delete \u{201C}\(SceneTagging.displayName(tag))\u{201D}", role: .destructive) {
                    deleteTag(tag)
                    pendingTagDeletion = nil
                }
                Button("Cancel", role: .cancel) { pendingTagDeletion = nil }
            } message: { tag in
                let count = itemCount(taggedWith: tag)
                let tagName = SceneTagging.displayName(tag)
                Text(count == 0
                     ? String(localized: "\(tagName) isn't on any scenes. It will be removed from your tags.")
                     : String(localized: "\(tagName) will be removed from \(count) scenes. The scenes themselves are kept."))
            }
        }
    }

    /// Tags wrap onto at most two rows, scrolling sideways only if two rows
    /// can't hold them.
    private func tagFilterStrip(tags: [String]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            TwoRowWrapLayout(wrapWidth: tagAreaWidth, spacing: 6, rowSpacing: 6) {
                Label("Tags", systemImage: "tag.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)

                Button {
                    selectedTag = nil
                } label: {
                    Text("All")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(selectedTag == nil ? Color.white : Color.secondary)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(
                            Capsule().fill(selectedTag == nil ? Color.accentColor : Color.secondary.opacity(0.12))
                        )
                }
                .buttonStyle(.plain)

                ForEach(tags, id: \.self) { tag in
                    Button {
                        selectedTag = tag
                    } label: {
                        SceneTagPill(
                            tag: tag,
                            isSelected: selectedTag?.caseInsensitiveCompare(tag) == .orderedSame
                        )
                    }
                    .buttonStyle(.plain)
                    // Long-hold, or right-click, manages the tag.
                    .contextMenu {
                        Button {
                            pinTagToSidebar(tag)
                        } label: {
                            Label("Pin to Menu", systemImage: "pin")
                        }
                        Divider()
                        Button(role: .destructive) {
                            pendingTagDeletion = tag
                        } label: {
                            Label("Delete Tag…", systemImage: "trash")
                        }
                    }
                }

                Button {
                    promptForNewTag(target: nil)
                } label: {
                    Label("New Tag", systemImage: "plus")
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(Capsule().strokeBorder(Color.secondary.opacity(0.3), lineWidth: 1))
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .accessibilityLabel("Create a new tag")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { tagAreaWidth = $0 }
    }

    private func libraryScopeMenuButton(catalog: [FractalPreset]) -> some View {
        Menu {
            let index = libraryStore?.index ?? .empty
            ForEach([LibraryItemKind.scene, .animation], id: \.rawValue) { kind in
                Section(kind.displayName) {
                    ForEach(LibrarySidebarCatalog.section(
                        kind: kind,
                        index: index,
                        allItemCount: Self.catalogItemCount(kind: kind, presetManager: presetManager, catalog: catalog),
                        tagCategories: Self.tagCategories(
                            kind: kind,
                            sidebarTagsRaw: sidebarTagsRaw,
                            presetManager: presetManager,
                            animationManager: animationManager,
                            catalog: catalog
                        )
                    ).rows) { row in
                        Button {
                            selectLibraryScope(row)
                        } label: {
                            Text(String(repeating: "    ", count: row.depth) + row.title)
                        }
                    }
                }
            }
            // A menu row can't be long-held, so tags go back from here.
            let sidebarTags = SceneTagging.decodeSidebarTags(sidebarTagsRaw)
            if !sidebarTags.isEmpty {
                Menu("Remove from Menu") {
                    ForEach(sidebarTags, id: \.self) { tag in
                        Button(SceneTagging.displayName(tag)) { removeTagFromSidebar(tag) }
                    }
                }
            }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "folder")
                    .font(.caption.weight(.semibold))
                Text(libraryScopePickerLabel)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                Spacer(minLength: 4)
                Image(systemName: "chevron.down")
                    .font(.caption2.weight(.bold))
            }
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, minHeight: 36)
            .background(RoundedRectangle(cornerRadius: 9).fill(Color.blue.opacity(0.14)))
            .contentShape(RoundedRectangle(cornerRadius: 9))
        }
        .buttonStyle(.plain)
        .foregroundStyle(.primary)
        .accessibilityLabel("Choose a library folder")
    }

    private var libraryScopePickerLabel: String {
        switch effectiveLibrarySelection.wrappedValue {
        case .all(let kind): return String(localized: "All \(kind.displayName)")
        case .category(_, let path): return path.joined(separator: " / ")
        case .tag(_, let tag): return tag
        }
    }

    private func currentSceneSelection(
        currentScene: AnimationScene?,
        visibleAnimationScenes: [AnimationScene],
        staticScenePresets: [FractalPreset]
    ) -> FractalSceneSelection {
        if let sceneID = currentScene?.id {
            return visibleAnimationScenes.contains(where: { $0.id == sceneID })
                ? .animation(sceneID) : .none
        }

        guard let staticID = activeStaticSceneID,
              staticScenePresets.contains(where: { $0.id == staticID }) else {
            return .none
        }
        return .staticPreset(staticID)
    }

    private func currentSceneSelectionLabel(
        selection: FractalSceneSelection,
        visibleAnimationScenes: [AnimationScene],
        staticScenePresets: [FractalPreset]
    ) -> String {
        switch selection {
        case .none:
            return String(localized: "Choose a scene")
        case .animation(let sceneID):
            return visibleAnimationScenes.first(where: { $0.id == sceneID })?.name
                ?? "Scene"
        case .staticPreset(let presetID):
            return staticScenePresets.first(where: { $0.id == presetID })?.name
                ?? "Static Scene"
        }
    }

    private func selectScene(_ scene: AnimationScene, using animationManager: AnimationManager) {
        animationManager.currentScene = scene
        onLoadAnimationScene?(scene)
#if os(visionOS)
        if let appModel = AppModel.shared, appModel.immersiveSpaceState != .open {
            appModel.requestOpenImmersiveSpace()
        }
#endif

        if scene.keyframes.count == 1 {
            animationManager.jumpToKeyframe(0)
            return
        }

        guard scene.keyframes.count >= 2 else { return }
        animationManager.play()
    }

    private func staticSceneDetail(for preset: FractalPreset) -> String {
        let origin = presetManager?.isBundledPreset(preset) == true ? "Built-in" : "Custom"
        let detail: String
        if preset.mixedModeScene == true { detail = String(localized: "Mixed immersion scene") }
        else if preset.isCustomScenePreset { detail = String(localized: "Embedded formula") }
        else if preset.hasMusicReactiveMappings { detail = String(localized: "Music-reactive preset") }
        else { detail = String(localized: "Static starting scene") }
        return origin + " · " + detail
    }

    /// `showsPendingEdits` puts the "N edited" chip in the header's free
    /// leading corner (beside the Current pill in the list layout) so it never
    /// takes a row of its own above the grid.
    private func browserHeader(title: String, systemImage: String, description: String, current: String, accentColor: Color,
                               showsPendingEdits: Bool = false) -> some View {
        // The title block is centred in the full width, so overlaying the
        // "Current:" pill on top of it only reads correctly while the column is
        // wide enough that the two never meet. In the iPad inspector they do —
        // the pill printed straight through the section title. The list layout
        // therefore stacks them instead of overlaying.
        let titleBlock = VStack(spacing: 4) {
            Label(title.localizedDisplay, systemImage: systemImage)
                .font(.headline)
                .lineLimit(1)

            Text(description)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)

        let currentPill = Text("Current: \(current)")
            .font(.caption2.weight(.medium))
            .foregroundStyle(accentColor)
            .lineLimit(1)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(
                Capsule()
                    .fill(accentColor.opacity(0.12))
            )

        return Group {
            if usesListLayout {
                VStack(spacing: 6) {
                    titleBlock
                    HStack(spacing: 6) {
                        if showsPendingEdits { PendingSceneEditsChip() }
                        currentPill
                    }
                }
            } else {
                ZStack(alignment: .top) {
                    titleBlock
                    HStack(spacing: 6) {
                        if showsPendingEdits { PendingSceneEditsChip() }
                        Spacer(minLength: 0)
                        currentPill
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func sceneCard(title: String, subtitle: String, detail: String, systemImage: String, tags: [String] = [], showsFlashingWarning: Bool = false, hasCustomDistanceEstimator: Bool = false, rating: Int? = nil, onRate: ((Int) -> Void)? = nil, isSelected: Bool, onEdit: (() -> Void)? = nil, deleteTitle: String = "Delete Scene…", onDelete: (() -> Void)? = nil, onShare: (() -> Void)? = nil, revealURL: URL? = nil, tagTarget: SceneTagTarget? = nil, tagChoices: [String] = [], hasPendingEdits: Bool = false, action: @escaping () -> Void) -> some View {
        let card = Button(action: action) {
            Group {
                if usesCompactCards {
                    compactCardContent(title: title, subtitle: subtitle, detail: detail,
                                       systemImage: systemImage, tags: tags,
                                       showsFlashingWarning: showsFlashingWarning,
                                       hasCustomDistanceEstimator: hasCustomDistanceEstimator,
                                       reservesRating: rating != nil && onRate != nil,
                                       isSelected: isSelected)
                } else if usesListLayout {
                    HStack(alignment: .top, spacing: 10) {
                        sceneCardIcon(systemImage: systemImage)
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text(title).font(.subheadline.weight(.semibold)).lineLimit(1)
                                if showsFlashingWarning { FlashingLightIndicator() }
                            }
                            Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            Text(cardDetail(detail, hasCustomDistanceEstimator: hasCustomDistanceEstimator))
                                .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                            SceneTagRow(tags: tags)
                            if isSelected {
                                Label("Selected", systemImage: AppIcons.checkmarkCircleFill)
                                    .font(.caption.weight(.semibold)).foregroundStyle(.blue)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .top, spacing: 8) {
                    sceneCardIcon(systemImage: systemImage)

                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(title)
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(2)
                            if showsFlashingWarning {
                                FlashingLightIndicator()
                                    .help("Contains flashing or rapidly changing light.")
                            }
                        }

                        Text(subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }

                Text(cardDetail(detail, hasCustomDistanceEstimator: hasCustomDistanceEstimator))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)

                SceneTagRow(tags: tags)

                Spacer(minLength: 0)

                if isSelected {
                    Label("Selected", systemImage: AppIcons.checkmarkCircleFill)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.blue)
                }
                    }
                }
            }
            .frame(maxWidth: .infinity, minHeight: sceneCardMinHeight, alignment: .leading)
            .padding(sceneCardPadding)
            .background(
                RoundedRectangle(cornerRadius: 12)
                    .fill(isSelected ? Color.blue.opacity(0.2) : Color.white.opacity(0.06))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(isSelected ? Color.blue.opacity(0.55) : Color.secondary.opacity(0.15), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .contentShape(Rectangle())
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        // Over the card, not inside its label: a button inside a button's
        // label does not reliably get its own taps.
        .overlay(alignment: .bottomTrailing) {
            if usesCompactCards, let rating, let onRate {
                ratingStars(rating, compact: true, onRate: onRate)
                    .padding(.trailing, 6)
                    .padding(.bottom, 10)
            }
        }
        // Unsaved edits: a quiet dot, explained on hover and to VoiceOver.
        .overlay(alignment: .topTrailing) {
            if hasPendingEdits {
                PendingEditsDot()
                    .padding(8)
                    .help("Unsaved changes")
            }
        }
        .accessibilityValue(hasPendingEdits ? Text("Unsaved changes") : Text(""))

        VStack(alignment: .leading, spacing: 5) {
            if onEdit != nil || onDelete != nil || onShare != nil || tagTarget != nil {
                card
                .contextMenu {
                    if let onEdit {
                        Button("Edit Scene…", systemImage: "slider.horizontal.3", action: onEdit)
                    }
                    if let tagTarget {
                        sceneTagsMenu(tags: tags, choices: tagChoices, target: tagTarget)
                    }
                    if let onShare {
                        Button("Share…", systemImage: "square.and.arrow.up", action: onShare)
                    }
                    if let onDelete {
                        if onEdit != nil { Divider() }
                        Button(deleteTitle, systemImage: "trash", role: .destructive, action: onDelete)
                    }
#if os(macOS)
                    if let revealURL {
                        Button("Reveal in Finder", systemImage: "folder") {
                            _ = PlatformFilePresentationAdapter.revealIfSupported(revealURL)
                        }
                    }
#endif
                }
                .accessibilityAction(named: Text("Edit Scene")) {
                    onEdit?()
                }
                .accessibilityAction(named: Text("New Tag")) {
                    if let tagTarget { promptForNewTag(target: tagTarget) }
                }
            } else {
                card
            }
            if !usesCompactCards, let rating, let onRate {
                ratingStars(rating, compact: false, onRate: onRate)
            }
        }
    }

    /// Width of the compact rating, reserved at the end of the tag line.
    private static let compactStarWidth: CGFloat = 20
    private static let compactRowHeight: CGFloat = 26

    /// Name and warning; formula and origin; tags beside the rating.
    private func compactCardContent(title: String, subtitle: String, detail: String, systemImage: String,
                                    tags: [String], showsFlashingWarning: Bool, hasCustomDistanceEstimator: Bool,
                                    reservesRating: Bool, isSelected: Bool) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                sceneCardIcon(systemImage: systemImage)
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                if showsFlashingWarning {
                    FlashingLightIndicator()
                        .help("Contains flashing or rapidly changing light.")
                }
                Spacer(minLength: 0)
                // The tinted card already marks the selection; the check
                // replaces the old "Selected" line.
                if isSelected {
                    Image(systemName: AppIcons.checkmarkCircleFill)
                        .font(.caption)
                        .foregroundStyle(.blue)
                        .accessibilityHidden(true)
                }
            }
            Text(verbatim: "\(subtitle) · \(cardDetail(detail, hasCustomDistanceEstimator: hasCustomDistanceEstimator))")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            if reservesRating {
                HStack(spacing: 0) {
                    SceneTagRow(tags: tags)
                    Spacer(minLength: 0)
                }
                .padding(.trailing, Self.compactStarWidth * 5 + 4)
                .frame(height: Self.compactRowHeight)
            } else {
                SceneTagRow(tags: tags)
            }
        }
    }

    private func ratingStars(_ rating: Int, compact: Bool, onRate: @escaping (Int) -> Void) -> some View {
        HStack(spacing: compact ? 0 : 2) {
            ForEach(1...5, id: \.self) { value in
                Button {
                    onRate(value)
                } label: {
                    Image(systemName: value <= min(5, max(0, rating)) ? "star.fill" : "star")
                        .font(compact ? .caption2 : .caption)
                        .foregroundStyle(value <= rating ? Color.yellow : Color.secondary.opacity(0.65))
                        .frame(minWidth: compact ? Self.compactStarWidth : 22,
                               minHeight: compact ? Self.compactRowHeight : 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Rate \(value) out of 5 stars")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Scene rating")
    }

    // MARK: - Quick tagging (scene card context menu)

    /// Tags ▸ submenu: one checkmark toggle per known tag, plus New Tag….
    /// `choices` is `availableTags`, read once by the grid and handed to every
    /// card: SwiftUI builds each card's menu with the card, and that list
    /// rebuilds and sorts the whole scene catalog, so reading it here cost
    /// two catalog sorts per card on every grid update.
    @ViewBuilder
    private func sceneTagsMenu(tags: [String], choices: [String], target: SceneTagTarget) -> some View {
        let isFull = SceneTagging.normalized(tags).count >= SceneTagging.maximumTagCount
        Menu {
            ForEach(choices, id: \.self) { tag in
                let isOn = SceneTagging.contains(tags, tag: tag)
                Toggle(tag, isOn: Binding(
                    get: { isOn },
                    set: { setTag(tag, enabled: $0, on: target) }
                ))
                .disabled(!isOn && isFull)
            }
            if !choices.isEmpty { Divider() }
            Button("New Tag…", systemImage: "plus") {
                promptForNewTag(target: target)
            }
            .disabled(isFull)
        } label: {
            Label("Tags", systemImage: "tag")
        }
    }

    private func promptForNewTag(target: SceneTagTarget?) {
        newTagName = ""
        newTagTarget = target
        isNewTagPromptPresented = true
    }

    /// Adds or removes `tag` on a scene and saves it. Built-in scenes save as
    /// the same override their rating uses.
    private func setTag(_ tag: String, enabled: Bool, on target: SceneTagTarget) {
        func apply(_ tags: [String]) -> [String] {
            let without = tags.filter { $0.caseInsensitiveCompare(tag) != .orderedSame }
            return SceneTagging.normalized(enabled ? without + [tag] : without)
        }
        switch target {
        case .staticPreset(let id):
            guard let presetManager,
                  var preset = allStaticPresets().first(where: { $0.id == id }) else { return }
            let updatedTags = apply(preset.tags)
            guard updatedTags != preset.tags else { return }
            preset.tags = updatedTags
            _ = presetManager.updatePreset(preset)
        case .animation(let id):
            guard let animationManager,
                  var scene = animationManager.scenes.first(where: { $0.id == id }) else { return }
            let updatedTags = apply(scene.tags)
            guard updatedTags != scene.tags else { return }
            scene.tags = updatedTags
            animationManager.updateScene(scene)
        }
    }

    private func cardDetail(_ detail: String, hasCustomDistanceEstimator: Bool) -> String {
        hasCustomDistanceEstimator ? String(localized: "Custom DE · \(detail)") : detail
    }

    private func sceneCardIcon(systemImage: String) -> some View {
        Image(systemName: systemImage)
            .font(.subheadline)
            .frame(width: 18)
    }
}

/// Which scene a card's quick-tag menu edits.
enum SceneTagTarget: Hashable {
    case staticPreset(UUID)
    case animation(UUID)
}

// MARK: - Static Scene Settings

/// Shared by New Scene and the Edit Scene action on an existing card.
struct StaticSceneSettingsView: View {
    @Environment(\.dismiss) private var dismiss

    @State var preset: FractalPreset
    let presetManager: PresetManager
    var captureCurrentScene: ((FractalPreset) -> FractalPreset)? = nil
    /// The live view of the scene on this device, or nil when it is not open.
    /// The Bool asks for the current quality level as well.
    var captureDeviceView: ((FractalPreset, Bool) -> SceneDeviceFraming?)? = nil
    var onCreated: ((FractalPreset) -> Void)? = nil
    @FocusState private var nameFocused: Bool
    /// For a device without its own view yet: whether keeping the view also
    /// keeps the quality level. Off by default.
    @State private var includeQualityInDeviceView = false
    @State private var deviceViewNotice: String?
    @State private var parameterJSON = ""
    @State private var saveError: String?
    @State private var currentTweaksApplied = false
    private var isCreating: Bool { onCreated != nil }
    private var trimmedName: String { preset.name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            Form {
                Section("Scene") {
                    TextField("Name", text: $preset.name)
                        .focused($nameFocused)
                    if !isCreating {
                        LabeledContent("Source", value: presetManager.isBundledPreset(preset) ? String(localized: "Built-in") : String(localized: "External / Personal"))
                    }
                    Picker("Rating", selection: $preset.rating) {
                        Text("Unrated").tag(0)
                        ForEach(1...5, id: \.self) { value in
                            Text(String(repeating: "★", count: value)).tag(value)
                        }
                    }
                    if !isCreating && presetManager.isBundledPreset(preset) {
                        Text("Changes to built-in scenes are saved in your library.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if let captureCurrentScene {
                        Button(currentTweaksApplied ? "Current Tweaks Applied" : "Use Current Tweaks",
                               systemImage: currentTweaksApplied ? "checkmark.circle.fill" : "arrow.down.doc") {
                            currentTweaksApplied = false
                            do {
                                try applyParameterDraft()
                                preset = captureCurrentScene(preset)
                                try refreshParameterDraft()
                                currentTweaksApplied = true
                            } catch {
                                saveError = error.localizedDescription
                            }
                        }
                        Text(currentTweaksApplied
                             ? "Current tweaks copied to this draft. Choose Save to keep them, or Cancel to discard them."
                             : "Copies the current live parameters into this draft. Save overwrites this scene; Cancel discards the draft.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                if !isCreating {
                    deviceViewSection
                }

                Section("Inside This Scene") {
                    let contents = SceneContentsSummary(preset)
                    // Counts are interpolated into catalog keys, so each
                    // language supplies its own plural forms.
                    LabeledContent("Formula") {
                        Text("\(contents.formula) · \(contents.iterations) iterations")
                    }
                    if preset.embeddedFormula?.canAppearInFractalMenu == true {
                        SceneFormulaMenuToggle(isOn: Binding(
                            get: { preset.showFormulaInFractalMenu == true },
                            set: { enabled in
                                updateParameterDraft { $0.showFormulaInFractalMenu = enabled }
                            }
                        ))
                    }
                    LabeledContent("Transforms") {
                        if contents.transforms.isEmpty { Text("None") }
                        else { Text(verbatim: contents.transforms.joined(separator: " → ")) }
                    }
                    LabeledContent("Music") {
                        if contents.musicMappingCount == 0 { Text("None") }
                        else { Text("\(contents.musicMappingCount) mapped controls") }
                    }
                    LabeledContent("Ray Budget") {
                        Text("Up to \(contents.maxRaySteps) steps per ray")
                    }
                }

                Section("Parameters (JSON)") {
                    TextEditor(text: Binding(
                        get: { parameterJSON },
                        set: {
                            parameterJSON = $0
                            currentTweaksApplied = false
                        }
                    ))
                        .font(.system(.caption, design: .monospaced))
                        .frame(height: 260)
                        .padding(6)
                        .overlay {
                            RoundedRectangle(cornerRadius: 6)
                                .strokeBorder(.secondary.opacity(0.3))
                        }
                        .autocorrectionDisabled()
                    Text("Edit sceneState for scene parameters. Name, tags, and presentation options below are saved separately.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section("Presentation") {
                    VisionProAvailabilityToggle(
                        visibility: $preset.platformVisibility,
                        isAvailable: presetManager.isAvailableOnVisionPro(afterSaving: preset))

                    Text("Turn on for scenes that look good and run smoothly on the headset. Scenes stay out of the Vision Pro library until this is on.")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    Toggle("Show in Jumping Off", isOn: Binding(
                        get: { preset.jumpingOff == true },
                        set: { preset.jumpingOff = $0 ? true : nil }
                    ))
                    .help("List this scene as a static starting point, even when it has music mappings.")

                    Toggle("Open with Passthrough", isOn: Binding(
                        get: { preset.mixedModeScene == true },
                        set: { enabled in
                            preset.mixedModeScene = enabled
                            preset.sceneState?.presentation.immersionStyle = nil
                        }
                    ))

                    Text("When off, loading this scene uses your own Passthrough setting.")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    // Mixed-immersion scenes composite over room passthrough
                    // on Vision Pro, so flat-display hosts keep them out of
                    // the catalog until the Settings → Display opt-in.
#if !os(visionOS)
                    if preset.mixedModeScene == true {
                        Text("Mixed scenes are authored for Vision Pro and stay hidden from this library unless \"Vision Pro Mixed Scenes\" is enabled in Settings ▸ Display.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
#endif
                }

                Section("Rendering") {
                    Toggle("Cone Marching", isOn: Binding(
                        get: { preset.sceneState?.quality.coneMarchingEnabled ?? preset.coneMarchingEnabled ?? true },
                        set: { enabled in
                            updateParameterDraft {
                                $0.coneMarchingEnabled = enabled
                                $0.sceneState?.quality.coneMarchingEnabled = enabled
                            }
                        }
                    ))
                    .help("Turn off for scenes whose thin or distant detail cone marching inflates.")

                    Text("When off, this scene always renders without cone marching. When on, it follows the Cone Marching setting under Acceleration.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section("Tags") {
                    SceneTagEditor(tags: $preset.tags)
                }
            }
            .formStyle(.grouped)
            .navigationTitle(isCreating ? String(localized: "New Scene") : preset.name)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                        .disabled(trimmedName.isEmpty)
                }
            }
        }
        #if os(macOS)
        .frame(width: 680, height: 720)
        #endif
        .onAppear {
            guard parameterJSON.isEmpty else { return }
            nameFocused = isCreating
            do { try refreshParameterDraft() }
            catch { saveError = error.localizedDescription }
        }
        .alert(
            "Couldn’t Save Scene",
            isPresented: Binding(
                get: { saveError != nil },
                set: { if !$0 { saveError = nil } }
            )
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(saveError ?? String(localized: "The scene could not be saved."))
        }
    }

    // MARK: View on this device

    @ViewBuilder
    private var deviceViewSection: some View {
        let device = SceneDeviceClass.current
        let kept = preset.framing(for: device)
        let others = preset.framedDeviceClasses.filter { $0 != device }
        Section {
            LabeledContent(device.displayName) {
                if kept == nil {
                    Text("Uses the scene's view")
                } else if kept?.quality == nil {
                    Text("Own view")
                } else {
                    Text("Own view and quality")
                }
            }
            Toggle("Include Quality Level", isOn: Binding(
                get: { kept.map { $0.quality != nil } ?? includeQualityInDeviceView },
                set: { setDeviceViewKeepsQuality($0) }
            ))
            .help("Also keep this device's iterations and ray steps for this scene.")
            if captureDeviceView != nil {
                if kept == nil {
                    Button("Keep Current View on \(device.displayName)", systemImage: "camera.viewfinder") {
                        keepCurrentDeviceView()
                    }
                } else {
                    Button("Update to Current View", systemImage: "camera.viewfinder") {
                        keepCurrentDeviceView()
                    }
                }
            }
            if kept != nil {
                Button("Use the Scene's View", systemImage: "arrow.uturn.backward", role: .destructive) {
                    updateParameterDraft { $0.setFraming(nil, for: device) }
                    deviceViewNotice = nil
                }
            }
            ForEach(others, id: \.self) { other in
                LabeledContent(other.displayName) {
                    Button("Remove", role: .destructive) {
                        updateParameterDraft { $0.setFraming(nil, for: other) }
                    }
                }
            }
            if let deviceViewNotice {
                Text(deviceViewNotice)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("View on This Device")
        } footer: {
            Text("Keeps the camera position, rotation, scale and zoom for every \(device.displayName). Other devices keep the scene's view. While this device has its own view, Use Current Tweaks and saved edits update it rather than the shared view.")
        }
    }

    private func keepCurrentDeviceView() {
        let device = SceneDeviceClass.current
        let keepsQuality = preset.framing(for: device).map { $0.quality != nil } ?? includeQualityInDeviceView
        guard let view = captureDeviceView?(preset, keepsQuality) else {
            deviceViewNotice = String(localized: "Open this scene to keep its current view for this device.")
            return
        }
        updateParameterDraft { $0.setFraming(view, for: device) }
        deviceViewNotice = String(localized: "View copied to this draft. Choose Save to keep it.")
    }

    private func setDeviceViewKeepsQuality(_ keeps: Bool) {
        let device = SceneDeviceClass.current
        guard var kept = preset.framing(for: device) else {
            includeQualityInDeviceView = keeps
            return
        }
        // The live level when the scene is open, otherwise the scene's own.
        kept.quality = keeps
            ? (captureDeviceView?(preset, true)?.quality ?? preset.ownFraming(includingQuality: true).quality)
            : nil
        updateParameterDraft { $0.setFraming(kept, for: device) }
    }

    /// Preserve pending JSON edits and keep the displayed document in sync
    /// with controls whose values can also be edited in the draft.
    private func updateParameterDraft(_ edit: (inout FractalPreset) -> Void) {
        do {
            try applyParameterDraft()
            edit(&preset)
            try refreshParameterDraft()
            currentTweaksApplied = false
        } catch {
            saveError = error.localizedDescription
        }
    }

    private func refreshParameterDraft() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        var document = try JSONSerialization.jsonObject(with: encoder.encode(preset)) as! [String: Any]
        // Make typed state authoritative, so legacy compatibility fields
        // cannot undo edits to sceneState.
        if preset.sceneState != nil {
            document["canonicalStateOnly"] = true
        }
        parameterJSON = String(decoding: try JSONSerialization.data(withJSONObject: document, options: [.prettyPrinted, .sortedKeys]), as: UTF8.self)
    }

    private func applyParameterDraft() throws {
        var edited = try JSONDecoder().decode(FractalPreset.self, from: Data(parameterJSON.utf8))
        guard edited.id == preset.id else {
            throw NSError(domain: "SceneEditor", code: 1, userInfo: [NSLocalizedDescriptionKey: String(localized: "The scene ID cannot be changed.")])
        }
        edited.name = preset.name
        edited.rating = min(5, max(0, preset.rating))
        edited.tags = preset.tags
        edited.platformVisibility = preset.platformVisibility
        edited.jumpingOff = preset.jumpingOff
        edited.mixedModeScene = preset.mixedModeScene
        if edited.mixedModeScene == true {
            edited.sceneState?.presentation.immersionStyle = nil
        }
        edited.categoryPath = preset.categoryPath
        edited.createdAt = preset.createdAt
        preset = edited
    }

    private func save() {
        do { try applyParameterDraft() }
        catch {
            saveError = error.localizedDescription
            return
        }
        guard !trimmedName.isEmpty else {
            saveError = String(localized: "Enter a scene name.")
            return
        }
        preset.name = trimmedName
        switch presetManager.updatePreset(preset) {
        case .saved, .queuedForStorage:
            if let onCreated {
                onCreated(presetManager.presets.first { $0.id == preset.id } ?? preset)
            }
            dismiss()
        case .failed(let detail):
            saveError = detail
        }
    }
}

// MARK: - Grid Cell

struct FractalGridCell: View {
    let type: FractalModelType
    let isSelected: Bool
    let action: () -> Void

    private var formulaAuthor: String? {
        FormulaCatalog.shared.descriptor(for: type)?.author
    }

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Image(systemName: type.icon)
                        .font(.caption)
                        .frame(width: 14)
                        .foregroundStyle(isSelected ? Color.blue : .secondary)
                    Text(type.displayName)
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    if isSelected {
                        Image(systemName: AppIcons.checkmarkCircleFill)
                            .font(.caption2)
                            .foregroundStyle(.blue)
                    }
                }
                Text(type.category.localizedDisplay)
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                // Always present so every card is the same height.
                Text(formulaAuthor ?? " ")
                    .font(.system(size: 9))
                    .foregroundStyle(Color.secondary.opacity(0.6))
                    .lineLimit(1)
                    .accessibilityHidden(formulaAuthor == nil)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .fill(isSelected ? Color.blue.opacity(0.18) : Color.white.opacity(0.05))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(isSelected ? Color.blue.opacity(0.5) : Color.secondary.opacity(0.12), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(type.displayName)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// First card of the formula grid: opens the formula editor on a new
/// formula. Same size as the formula cards beside it.
struct FormulaAddCell: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Image(systemName: "plus")
                        .font(.caption.weight(.semibold))
                        .frame(width: 14)
                    Text("Add")
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .foregroundStyle(.tint)
                Text("New formula")
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                // Matches the author line of the other cards.
                Text(verbatim: " ")
                    .font(.system(size: 9))
                    .accessibilityHidden(true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color.accentColor.opacity(0.06))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(Color.accentColor.opacity(0.45), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
            )
            .contentShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Add formula")
        .accessibilityHint("Opens the formula editor on a new formula.")
        .help("Start a new formula in the formula editor")
    }
}

// MARK: - Formula Grid

/// Built-in formulas, library effects and embedded DEs from opted-in scenes.
struct FractalFormulaGrid: View {
    var cache: ControlStateStore
    let presetManager: PresetManager?
    let animationManager: AnimationManager?
    let formulaLibrary: FormulaLibraryStore?
    var activeEmbeddedFormula: EmbeddedFormula? = nil
    /// Starts a new formula in the formula editor. Nil where there is no
    /// editor (Vision Pro), which leaves the Add card out.
    var onAdd: (() -> Void)? = nil

    @State private var exportShareItem: ExportShareItem?
    @State private var extractError: String?

    private let columns = [GridItem(.adaptive(minimum: 132, maximum: 220), spacing: 8)]
    private let orderedTypes: [FractalModelType] = FractalFormulaOrder.orderedTypes

    private var libraryEntries: [FormulaLibraryEntry] {
        // Studio primitives are listed in the Primitives section instead.
        (formulaLibrary?.entries ?? []).filter {
            $0.formula.effectKind != .surface && $0.formula.effectKind != .filter && $0.formula.effectKind != .atmosphere && !$0.formula.isUserPrimitive
        }
    }

    private var sections: [EffectPickerSection] {
        EffectPickerCatalog.sections(EffectPickerCatalog.menuEntries(
            library: libraryEntries,
            presets: presetManager?.sceneCatalogPresets ?? [],
            animations: animationManager?.scenes ?? []
        ))
    }

    /// The active effect came from a scene, not a library file.
    private var isActiveEmbeddedOnly: Bool {
        EffectPickerCatalog.isEmbeddedOnly(
            hash: cache.activeCustomFormulaHash,
            libraryHashes: Set(libraryEntries.map(\.formula.shortHash))
        ) && activeEmbeddedFormula != nil
            // A Studio primitive is in the library, just listed under Primitives.
            && activeEmbeddedFormula?.isUserPrimitive != true
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 8) {
                formulaSectionLabel("Built-in")
                LazyVGrid(columns: columns, spacing: 8) {
                    if let onAdd {
                        FormulaAddCell(action: onAdd)
                    }
                    ForEach(orderedTypes, id: \.self) { type in
                        FractalGridCell(
                            type: type,
                            isSelected: type == cache.fractalType && cache.activeCustomFormulaHash == nil
                        ) {
                            cache.fractalType = type
                            cache.pushFractalType(type)
                        }
                    }
                }
            }

            let sections = self.sections
            ForEach(sections) { section in
                VStack(alignment: .leading, spacing: 8) {
                    formulaSectionLabel(section.title)
                    LazyVGrid(columns: columns, spacing: 8) {
                        ForEach(section.entries) { entry in
                            FractalCustomFormulaCell(
                                entry: entry,
                                isSelected: cache.fractalType == .custom
                                    && cache.activeCustomFormulaHash == entry.formula.shortHash,
                                action: {
                                    cache.pushCustomFormula(entry.formula)
                                },
                                onReveal: entry.isLibrary ? {
                                    revealFormulaFile(entry.formula)
                                } : nil
                            )
                        }
                    }
                }
            }

            if sections.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    formulaSectionLabel("Effects")
                    Text("Save a formula in Metal DE Studio or enable Show Formula in Fractal Type Menu when editing a scene.")
                        .font(.system(size: 9))
                        .foregroundStyle(.tertiary)
                }
            }
            if isActiveEmbeddedOnly, let formula = activeEmbeddedFormula {
                Button("Extract Active Formula to Effects…") { extractEmbedded(formula) }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(formulaLibrary == nil)
                    .help("Save a separate copy of the active formula in your library.")
            }
        }
        .sheet(item: $exportShareItem) { item in
            ShareSheet(activityItems: [item.url])
        }
        .alert("Could Not Extract Effect", isPresented: Binding(
            get: { extractError != nil },
            set: { if !$0 { extractError = nil } }
        )) {
            Button("OK", role: .cancel) { extractError = nil }
        } message: {
            Text(extractError ?? "")
        }
    }

    private func formulaSectionLabel(_ text: String) -> some View {
        Text(text.localizedDisplay)
            .font(.system(size: 10, weight: .bold))
            .foregroundStyle(.tertiary)
            .textCase(.uppercase)
    }

    /// Promote the active scene-embedded effect into a real library file, so it
    /// becomes reusable by every scene.
    private func extractEmbedded(_ formula: EmbeddedFormula) {
        guard let formulaLibrary else { return }
        do {
            _ = try formulaLibrary.save(formula)
        } catch {
            extractError = error.localizedDescription
        }
    }

    /// Writes the formula out to a standalone `.threshfx` file and hands the
    /// user straight to it: reveals it in Finder on Mac, or offers the
    /// share/Save-to-Files sheet on iOS/visionOS (there's no Finder-equivalent
    /// "reveal" API on those platforms).
    private func revealFormulaFile(_ formula: EmbeddedFormula) {
        let container = EmbeddedFormulaContainer(formula: formula)
        exportOffMain({ container.exportToFile() }) { url in
            if !PlatformFilePresentationAdapter.revealIfSupported(url) {
                exportShareItem = ExportShareItem(url: url)
            }
        }
    }
}

/// A reusable formula backed by a library file or a scene.
struct FractalCustomFormulaCell: View {
    let entry: EffectPickerEntry
    private var formula: EmbeddedFormula { entry.formula }
    let isSelected: Bool
    let action: () -> Void
    var onReveal: (() -> Void)? = nil

    @ViewBuilder
    var body: some View {
        let cell = Button(action: action) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Image(systemName: entry.provenanceIcon)
                        .font(.caption)
                        .frame(width: 14)
                        .foregroundStyle(isSelected ? Color.blue : .secondary)
                    Text(formula.name)
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    if isSelected {
                        Image(systemName: AppIcons.checkmarkCircleFill)
                            .font(.caption2)
                            .foregroundStyle(.blue)
                    }
                }
                Text(formula.category.map { "\(entry.provenanceLabel) · \($0)" } ?? entry.provenanceLabel)
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                // Always present so every card is the same height.
                Text(formula.author ?? " ")
                    .font(.system(size: 9))
                    .foregroundStyle(Color.secondary.opacity(0.6))
                    .lineLimit(1)
                    .accessibilityHidden(formula.author == nil)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .fill(isSelected ? Color.blue.opacity(0.18) : Color.white.opacity(0.05))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(isSelected ? Color.blue.opacity(0.5) : Color.secondary.opacity(0.12), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(formula.name)
        .accessibilityAddTraits(isSelected ? .isSelected : [])

        if let onReveal {
            cell
                .simultaneousGesture(
                    LongPressGesture(minimumDuration: 0.6, maximumDistance: 24)
                        .onEnded { _ in onReveal() }
                )
                .accessibilityAction(named: Text("Reveal Formula File")) {
                    onReveal()
                }
        } else {
            cell
        }
    }
}

/// Lays its children out in reading order, wrapping at `wrapWidth` onto at most
/// `maxRows` rows. When the children need more rows than that, each row grows
/// past `wrapWidth` (to the narrowest width that fits `maxRows`), so a
/// surrounding horizontal scroll view can reveal the rest.
private struct TwoRowWrapLayout: Layout {
    var wrapWidth: CGFloat
    var maxRows = 2
    var spacing: CGFloat = 6
    var rowSpacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        let rows = arrange(sizes)
        let width = rows.map { rowWidth($0, sizes) }.max() ?? 0
        let height = rows.map { rowHeight($0, sizes) }.reduce(0, +)
            + rowSpacing * CGFloat(max(rows.count - 1, 0))
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        var y = bounds.minY
        for row in arrange(sizes) {
            let height = rowHeight(row, sizes)
            var x = bounds.minX
            for index in row {
                subviews[index].place(
                    at: CGPoint(x: x, y: y + height / 2),
                    anchor: .leading,
                    proposal: ProposedViewSize(sizes[index])
                )
                x += sizes[index].width + spacing
            }
            y += height + rowSpacing
        }
    }

    /// Greedy rows at `wrapWidth`; if that takes more than `maxRows`, the
    /// narrowest wider limit that fits in `maxRows`.
    private func arrange(_ sizes: [CGSize]) -> [[Int]] {
        guard !sizes.isEmpty else { return [] }
        let rows = greedyRows(sizes, limit: wrapWidth)
        guard rows.count > maxRows else { return rows }
        var low = max(wrapWidth, sizes.map(\.width).max() ?? 0)
        var high = sizes.map(\.width).reduce(0, +) + spacing * CGFloat(sizes.count - 1)
        while high - low > 1 {
            let mid = (low + high) / 2
            if greedyRows(sizes, limit: mid).count > maxRows { low = mid } else { high = mid }
        }
        return greedyRows(sizes, limit: high)
    }

    private func greedyRows(_ sizes: [CGSize], limit: CGFloat) -> [[Int]] {
        var rows: [[Int]] = []
        var current: [Int] = []
        var width: CGFloat = 0
        for (index, size) in sizes.enumerated() {
            let needed = current.isEmpty ? size.width : width + spacing + size.width
            if needed > limit, !current.isEmpty {
                rows.append(current)
                current = [index]
                width = size.width
            } else {
                current.append(index)
                width = needed
            }
        }
        if !current.isEmpty { rows.append(current) }
        return rows
    }

    private func rowWidth(_ row: [Int], _ sizes: [CGSize]) -> CGFloat {
        row.map { sizes[$0].width }.reduce(0, +) + spacing * CGFloat(max(row.count - 1, 0))
    }

    private func rowHeight(_ row: [Int], _ sizes: [CGSize]) -> CGFloat {
        row.map { sizes[$0].height }.max() ?? 0
    }
}
