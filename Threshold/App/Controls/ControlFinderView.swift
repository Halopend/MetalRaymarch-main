//
//  ControlFinderView.swift
//  Threshold
//
//  Searchable command-palette style navigation for every user-facing control
//  destination. The catalog is deliberately UI-independent: ContentView owns
//  the actual route mutation and receives typed metadata through `onSelect`.
//

import SwiftUI

// MARK: - Destination model

enum ControlFinderCategory: String, CaseIterable, Identifiable, Sendable {
    case explore = "Explore"
    case shape = "Shape"
    case look = "Style"
    case quality = "Detail"
    case input = "Input"
    case settings = "Settings"
    case workflow = "Workflow"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .explore: return WorkspaceRoot.explore.systemImage
        case .shape: return WorkspaceRoot.shape.systemImage
        case .look: return WorkspaceRoot.look.systemImage
        case .quality: return WorkspaceRoot.quality.systemImage
        case .input: return WorkspaceRoot.input.systemImage
        case .settings: return "gearshape.fill"
        case .workflow: return "arrow.triangle.branch"
        }
    }
}

struct ControlFinderDestination: Identifiable {
    let id: String
    let title: String
    let category: ControlFinderCategory
    let pathComponents: [String]
    let description: String
    let icon: String
    let searchKeywords: [String]
    let requiredCapabilities: PlatformCapability
    let target: AppNavigationTarget

    var path: String { pathComponents.joined(separator: " › ") }

    init(
        id: String? = nil,
        title: String,
        category: ControlFinderCategory,
        pathComponents: [String],
        description: String,
        icon: String,
        searchKeywords: [String] = [],
        requiredCapabilities: PlatformCapability = [],
        target: AppNavigationTarget
    ) {
        self.id = id ?? target.stableID
        self.title = title.localizedDisplay
        self.category = category
        self.pathComponents = pathComponents.map(\.localizedDisplay)
        self.description = description.localizedDisplay
        self.icon = icon
        self.searchKeywords = searchKeywords
        self.requiredCapabilities = requiredCapabilities
        self.target = target
    }

    @MainActor
    func activate(in navigation: NavigationStore) -> AppCommand? {
        return navigation.activate(target)
    }

    func isAvailable(on profile: PlatformProfile) -> Bool {
        guard profile.supports(requiredCapabilities) else { return false }
        // Mixed-reality scene browsing is authored for Vision Pro Mixed
        // immersion: visionOS always offers it, while flat-display hosts only
        // surface it after the Settings → Display opt-in (see
        // `MixedRealitySceneCatalogSettings`). The exemption follows the
        // queried profile so cross-platform availability stays correct even
        // when evaluated on a flat-display build.
        if target.stableID == AppNavigationTarget.route(.explore(.mixed)).stableID {
            if profile.platform == .visionOS { return true }
            if !MixedRealitySceneCatalogSettings.includesScenes { return false }
        }
        return true
    }

    var availabilityLabel: String? {
        let supported = PlatformProfile.all.filter(isAvailable(on:))
        guard supported.count != PlatformProfile.all.count else { return nil }
        return supported.map(\.platform.displayName).joined(separator: " · ")
    }

    var availabilityAccessibilityDescription: String {
        guard let availabilityLabel else { return String(localized: "Available on every platform") }
        let platforms = availabilityLabel.replacingOccurrences(of: " · ", with: ", ")
        return String(localized: "Available on \(platforms)")
    }

    // MARK: Catalog

    private static let routeCatalog: [ControlFinderDestination] = [
        // Shape
        destination(
            ShapeRailSection.formula,
            description: String(localized: "Choose the fractal formula, or edit one in Metal Studio."),
            keywords: ["formula", "fractal type", "distance estimator", "metal studio", "metal de studio", "mandelbox", "mandelbulb", "menger", "julia"]
        ),
        destination(
            ShapeRailSection.primitives,
            description: String(localized: "Size analytic base solids independently of the transformation stack."),
            keywords: ["primitive", "solid", "sphere", "box", "torus", "capsule", "cylinder", "cone", "hex prism", "pyramid"]
        ),
        destination(
            ShapeRailSection.steps,
            description: String(localized: "Watch the open scene’s formula build it, one step at a time, with a graph and the math of each step."),
            keywords: ["step by step", "playback", "fold", "learn", "math", "graph", "how it works", "starting shape"]
        ),
        destination(
            ShapeRailSection.hands,
            description: String(localized: "Shape the fractal around tracked hands and forearms."),
            keywords: ["hand attraction", "tracking", "palm", "forearm", "pocket", "arkit"],
            requiredCapabilities: .handTracking
        ),
        destination(
            ShapeRailSection.space,
            description: String(localized: "Move forward or backward, strafe, zoom, and rotate the view."),
            keywords: ["move", "movement", "pad", "joystick", "top speed", "travel speed", "camera", "forward", "back", "strafe", "zoom", "rotation", "trackball", "pitch", "yaw", "roll", "detail", "view", "space"]
        ),
        ControlFinderDestination(
            id: "view.infiniteZoom",
            title: "Infinite Zoom",
            category: .shape,
            pathComponents: [WorkspaceRoot.bounding.displayName, VisualizationsRailSection.motion.title, "Infinite Zoom"],
            description: String(localized: "Start a recursive zoom, reverse direction, or adjust the speed of a camera zoom."),
            icon: "infinity",
            searchKeywords: ["loop", "scale repeat", "spiral repeat", "recursive", "automatic", "auto zoom"],
            target: .route(.look(.motion))
        ),
        destination(
            ShapeRailSection.transformations,
            description: String(localized: "Edit the full transformation catalog directly."),
            keywords: ["transform", "warp", "sphere projection", "inversion", "twist", "fold stack", "space cut", "icosahedral", "coxeter"]
        ),
        destination(
            ShapeRailSection.bounding,
            description: {
                #if os(visionOS)
                String(localized: "Choose how the fractal fits the room, set its outer shape, and keep it clear around your viewpoint.")
                #else
                String(localized: "Set the fractal’s room-sized bounds, outer shape, and viewpoint safety.")
                #endif
            }(),
            keywords: {
                #if os(visionOS)
                ["containment", "bound", "safety bubble", "viewpoint safety", "sphere", "cube", "platonic", "room"]
                #else
                ["containment", "bound", "safety bubble", "viewpoint safety", "space", "sphere", "cube", "platonic", "room"]
                #endif
            }()
        ),
        destination(
            ShapeRailSection.encyclopedia,
            description: String(localized: "Explore simplices and see how mirrors generate symmetry groups.", table: "Learning"),
            keywords: ["simplex", "simplices", "symmetry", "symmetries", "groups", "reflection", "mirror",
                       "Coxeter", "Schläfli", "geometry", "learn", "notation", "A3", "S4", "B3", "H3",
                       "A₃", "S₄", "B₃", "H₃", "hypercube", "tesseract", "polychoron", "rotation planes",
                       "5-cell", "8-cell", "16-cell", "24-cell", "120-cell", "600-cell"]
                + CellFigure.dimensions.map { "\($0)D" } + SymmetryTopic.allCases.map(\.title)
        ),

        // Visualizations
        destination(
            VisualizationsRailSection.color,
            description: String(localized: "Choose, save, and edit gradient colors."),
            keywords: ["gradient", "gradients", "gradient colors", "gradient colours", "palette", "colour", "color stops", "preset"]
        ),
        destination(
            VisualizationsRailSection.lighting,
            description: String(localized: "Adjust contrast, color grading, shading, and tonemapping."),
            keywords: ["grade", "contrast", "saturation", "gamma", "midtone curve", "vibrance", "shadows",
                       "highlights", "softness", "toon", "cell shading", "ambient occlusion", "filmic", "tonemap", "vignette"]
        ),
        destination(
            VisualizationsRailSection.mapping,
            description: String(localized: "Choose how fractal distance and orbit data map into the gradient."),
            keywords: ["mapping mode", "orbit trap", "distance", "color mix", "offset"]
        ),
        destination(
            VisualizationsRailSection.grading,
            description: String(localized: "Stack edge detection, Difference of Gaussians and convolution layers on the rendered image."),
            keywords: ["post processing", "filter", "layers", "canny", "edge", "outline", "contour", "convolution", "kernel", "difference of gaussians"]
        ),
        destination(
            VisualizationsRailSection.motion,
            description: String(localized: "Animate the view with auto rotation, the linear rail, and formula-specific motion."),
            keywords: ["motion", "auto rotation", "orbit", "linear rail", "polar rotation"]
        ),
        destination(
            VisualizationsRailSection.surface,
            description: String(localized: "Choose the shader that colors the surface."),
            keywords: ["effects", "surface", "surface effects", "simple", "visualizer", "threshfx", "shader", "metal"]
        ),
        destination(
            VisualizationsRailSection.lights,
            description: String(localized: "Animate the spotlight and place the sun."),
            keywords: ["effects", "light animation", "spotlight", "sun", "warmth", "scene lights"]
        ),
        destination(
            VisualizationsRailSection.atmosphere,
            description: String(localized: "Layer fog, glow and other atmospheres, and add bloom."),
            keywords: ["effects", "static effects", "glow", "bloom", "fog", "wave", "dynamic presets", "atmospheres", "custom atmosphere", "height fog", "depth tint", "iteration glow", "threshfx"]
        ),
        destination(
            VisualizationsRailSection.colorCycling,
            description: String(localized: "Animate the gradient, the hue and the brightness of the whole scene."),
            keywords: ["effects", "dynamic color", "cycling", "hue rotation", "pulse", "gradient cycle", "color shift",
                       "cycle speed", "dynamic presets"]
        ),
        destination(
            VisualizationsRailSection.transition,
            description: String(localized: "Set scene-change timing and interpolation behavior."),
            keywords: ["transition", "duration", "crossfade", "interpolation", "scene change"]
        ),
        // Performance
        destination(
            PerformanceRailSection.tuning,
            description: String(localized: "Balance renderer mode, iteration budget, and resolution."),
            keywords: ["quality", "performance", "renderer", "iterations", "ray steps", "resolution", "metalfx", "adaptive compute", "speed"]
        ),
        destination(
            PerformanceRailSection.advanced,
            description: String(localized: "Trade a little quality for frame rate with cone marching and other speedups."),
            keywords: ["acceleration", "performance", "speed", "cone marching", "smart advance", "self-shadows", "bake parameters"]
        ),
        destination(
            PerformanceRailSection.metrics,
            description: String(localized: "Inspect live frame rate, GPU time, and renderer diagnostics."),
            keywords: ["performance", "metrics", "fps", "gpu", "hitch", "diagnostics", "benchmark", "recompile shaders"]
        ),

        // Input
        destination(
            MusicRailSection.parameters,
            description: String(localized: "Adjust the active fractal's primary shape parameters."),
            keywords: ["parameter", "slider", "sculpt", "fold", "scale", "radius", "iterations"]
        ),
        destination(
            MusicRailSection.reactive,
            description: String(localized: "Tune audio response, map bands and beats to scene controls, and manage reusable reactivity presets."),
            keywords: [
                "audio reactive", "react to audio", "visualizer", "bass", "mid", "treble", "beat", "drop",
                "audio mapping", "modulation", "target", "curve", "smoothing", "intensity",
                "audio preset", "reactivity preset", "electronic", "ambient", "hip hop"
            ]
        ),
        destination(
            MusicRailSection.playback,
            description: String(localized: "Choose microphone, system audio, or music playback and monitor the live signal."),
            keywords: ["music app", "now playing", "microphone", "system audio", "transport", "visualizer"]
        ),
        destination(
            MusicRailSection.songs,
            description: String(localized: "Search the connected music library and play a song."),
            keywords: ["track", "library", "apple music", "search", "play"],
            requiredCapabilities: .musicLibraryBrowsing
        ),
        destination(
            MusicRailSection.playlists,
            description: String(localized: "Browse and play playlists from the connected music service."),
            keywords: ["playlist", "library", "shuffle", "apple music"],
            requiredCapabilities: .musicLibraryBrowsing
        ),
        destination(
            MusicRailSection.albums,
            description: String(localized: "Browse and play albums from the connected music service."),
            keywords: ["album", "artist", "library", "apple music"],
            requiredCapabilities: .musicLibraryBrowsing
        ),

        // Settings
        settingsDestination(
            .display,
            description: String(localized: "Choose the panel background, control alignment, scene list layout, and text size."),
            keywords: ["appearance", "panel background", "background color", "background colour", "theme", "handedness", "control alignment", "left", "right", "side", "text size", "launcher", "panel transparency", "scene list", "compact", "expanded"]
        ),
        settingsDestination(
            .sharing,
            description: String(localized: "Choose local or iCloud storage and control anonymous analytics."),
            keywords: ["storage", "icloud", "sync", "privacy", "analytics", "ratings", "files"]
        ),
        settingsDestination(
            .export,
            description: String(localized: "Export the current setup, saved presets, formulas, and animations."),
            keywords: ["share", "file", "scene", "preset", "animation", "thresh", "threshx", "threshscene", "threshfx"]
        ),
        settingsDestination(
            .advanced,
            description: String(localized: "Open touch indicators, Vision Pro mixed scenes, render diagnostics, and benchmark tools."),
            keywords: ["developer", "diagnostics", "raymarcher", "benchmark", "foveation", "advanced", "touch indicators", "touch feedback", "mixed scenes", "mixed reality", "custom scenes"]
        ),
        ControlFinderDestination(
            title: "Gesture Controls",
            category: .settings,
            pathComponents: ["Settings", "Gestures"],
            description: String(localized: "Assign menu and finger gestures, and set gesture sensitivity, for hands-free control."),
            icon: "hand.draw",
            searchKeywords: ["gesture", "hands", "finger", "pinch", "menu", "sensitivity", "travel"],
            requiredCapabilities: .gestureEditing,
            target: .route(.gestures)
        ),

        // Workflow shortcuts
        ControlFinderDestination(
            title: AppRoute.quickToggles.title,
            category: .workflow,
            pathComponents: [String(localized: "Workflow"), AppRoute.quickToggles.title],
            description: String(localized: "See important feature switches together in one scannable grid."),
            icon: "switch.2",
            searchKeywords: ["quick", "toggles", "switch", "enable", "disable", "effects", "space", "audio", "performance"],
            target: .route(.quickToggles)
        ),
        ControlFinderDestination(
            title: "Animation Editor",
            category: .workflow,
            pathComponents: [String(localized: "Workflow"), String(localized: "Animation Editor")],
            description: String(localized: "Create scenes, capture keyframes, adjust timing, and preview animation."),
            icon: "pencil.and.list.clipboard",
            searchKeywords: ["scene editor", "animation", "video", "keyframe", "timeline", "capture", "record"],
            target: .command(.openAnimationEditor)
        )
    ]

    /// Individual control metadata is projected from the semantic catalog; the
    /// authored list above contains destinations/workflows only.
    static let catalog: [ControlFinderDestination] = routeCatalog +
        ParameterCatalog.semanticDescriptors.compactMap(controlDestination)

    private static func controlDestination(
        _ semantic: SemanticControlDescriptor
    ) -> ControlFinderDestination? {
        guard case .presented(let route, let section, _, let presentations) = semantic.placement,
              presentations.contains(.controlFinder) else { return nil }

        let metadata: (name: String, icon: String, target: AppNavigationTarget)
        switch semantic {
        case .scalar(let descriptor):
            metadata = (descriptor.spec.name.localizedDisplay, descriptor.spec.icon, .route(route))
        case .toggle(let descriptor):
            metadata = (descriptor.name, descriptor.icon, .route(route))
        case .action(let descriptor):
            metadata = (descriptor.name, descriptor.icon, .command(descriptor.command))
        }

        // A section named like its page would only repeat it in the path.
        let sectionTitle = section.localizedDisplay == route.title ? nil : section
        return ControlFinderDestination(
            id: "control.\(semantic.id.rawValue)",
            title: metadata.name,
            category: category(for: route),
            pathComponents: [route.workspaceRoot?.displayName ?? String(localized: "Workflow"),
                             route.parentTitle, route.title, sectionTitle].compactMap { $0 },
            description: String(localized: "Open the full controls for \(metadata.name)."),
            icon: metadata.icon,
            searchKeywords: [section, route.parentTitle, route.title, semantic.id.rawValue].compactMap { $0 },
            requiredCapabilities: semantic.requiredPlatformCapabilities,
            target: metadata.target
        )
    }

    private static func category(for route: AppRoute) -> ControlFinderCategory {
        switch route {
        case .explore: return .explore
        case .input: return .input
        case .shape: return .shape
        case .look: return .look
        case .quality: return .quality
        case .settings, .gestures: return .settings
        case .quickToggles, .animationLibrary: return .workflow
        }
    }

    static func results(
        matching query: String,
        on profile: PlatformProfile = .current,
        includeUnavailable: Bool = false
    ) -> [ControlFinderDestination] {
        let eligible = catalog.filter { includeUnavailable || $0.isAvailable(on: profile) }
        let tokens = searchTokens(in: query)
        guard !tokens.isEmpty else { return eligible }

        let catalogOrder = Dictionary(uniqueKeysWithValues: catalog.enumerated().map { ($1.id, $0) })
        return eligible
            .compactMap { destination -> (ControlFinderDestination, Int)? in
                guard let score = destination.searchScore(for: tokens) else { return nil }
                return (destination, score)
            }
            .sorted { lhs, rhs in
                if lhs.1 != rhs.1 { return lhs.1 < rhs.1 }
                return (catalogOrder[lhs.0.id] ?? .max) < (catalogOrder[rhs.0.id] ?? .max)
            }
            .map(\.0)
    }

    private func searchScore(for tokens: [String]) -> Int? {
        let titleText = Self.normalizedSearchText(title)
        let pathText = Self.normalizedSearchText(path)
        let descriptionText = Self.normalizedSearchText(description)
        let keywordTexts = searchKeywords.map(Self.normalizedSearchText)

        var total = 0
        for token in tokens {
            let score: Int
            if titleText == token {
                score = 0
            } else if titleText.hasPrefix(token) {
                score = 1
            } else if titleText.contains(token) {
                score = 3
            } else if pathText.contains(token) {
                score = 5
            } else if keywordTexts.contains(token) {
                score = 6
            } else if keywordTexts.contains(where: { $0.contains(token) }) {
                score = 7
            } else if descriptionText.contains(token) {
                score = 9
            } else {
                return nil
            }
            total += score
        }
        return total
    }

    private static func searchTokens(in text: String) -> [String] {
        normalizedSearchText(text)
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
    }

    private static func normalizedSearchText(_ text: String) -> String {
        text
            .folding(options: [.diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .lowercased()
    }

    private static func destination(
        _ section: ExploreRailSection,
        description: String,
        keywords: [String],
        requiredCapabilities: PlatformCapability = []
    ) -> ControlFinderDestination {
        ControlFinderDestination(
            title: section.rawValue,
            category: .explore,
            pathComponents: [WorkspaceRoot.explore.displayName, section.rawValue],
            description: description,
            icon: section.icon,
            searchKeywords: keywords,
            requiredCapabilities: requiredCapabilities,
            target: .route(.explore(section))
        )
    }

    private static func destination(
        _ section: ShapeRailSection,
        description: String,
        keywords: [String],
        requiredCapabilities: PlatformCapability = []
    ) -> ControlFinderDestination {
        ControlFinderDestination(
            title: section.title,
            category: .shape,
            pathComponents: [(AppRoute.shape(section).workspaceRoot ?? .shape).displayName, section.title],
            description: description,
            icon: section.icon,
            searchKeywords: keywords,
            requiredCapabilities: requiredCapabilities,
            target: .route(.shape(section))
        )
    }

    private static func destination(
        _ section: VisualizationsRailSection,
        description: String,
        keywords: [String],
        requiredCapabilities: PlatformCapability = []
    ) -> ControlFinderDestination {
        ControlFinderDestination(
            title: section.title,
            category: .look,
            pathComponents: [(AppRoute.look(section).workspaceRoot ?? .look).displayName, section.parentTitle, section.title].compactMap { $0 },
            description: description,
            icon: section.icon,
            searchKeywords: keywords,
            requiredCapabilities: requiredCapabilities,
            target: .route(.look(section))
        )
    }

    private static func destination(
        _ section: PerformanceRailSection,
        description: String,
        keywords: [String],
        requiredCapabilities: PlatformCapability = []
    ) -> ControlFinderDestination {
        ControlFinderDestination(
            title: section.rawValue,
            category: .quality,
            pathComponents: [WorkspaceRoot.quality.displayName, section.rawValue],
            description: description,
            icon: section.icon,
            searchKeywords: keywords,
            requiredCapabilities: requiredCapabilities,
            target: .route(.quality(section))
        )
    }

    private static func destination(
        _ section: MusicRailSection,
        description: String,
        keywords: [String],
        requiredCapabilities: PlatformCapability = []
    ) -> ControlFinderDestination {
        ControlFinderDestination(
            title: section.title,
            category: .input,
            pathComponents: [WorkspaceRoot.input.displayName, section.title],
            description: description,
            icon: section.icon,
            searchKeywords: keywords,
            requiredCapabilities: requiredCapabilities,
            target: .route(.input(section))
        )
    }

    private static func settingsDestination(
        _ section: SettingsSubTab,
        description: String,
        keywords: [String],
        requiredCapabilities: PlatformCapability = []
    ) -> ControlFinderDestination {
        ControlFinderDestination(
            title: section.rawValue,
            category: .settings,
            pathComponents: ["Settings", section.rawValue],
            description: description,
            icon: section.icon,
            searchKeywords: keywords,
            requiredCapabilities: requiredCapabilities,
            target: .route(.settings(section))
        )
    }
}

// MARK: - Search view

struct ControlFinderView: View {
    let profile: PlatformProfile
    let onSelect: (ControlFinderDestination) -> Void
    let onDismiss: () -> Void
    /// False while an iOS window is upright, where the Shortcut page is not offered.
    var includesQuickToggles = true

    @State private var query = ""
    @State private var highlightedDestinationID: String?
    @FocusState private var focusTarget: FocusTarget?

    private enum FocusTarget: Hashable {
        case search
        case destination(String)
    }

    init(
        profile: PlatformProfile = .current,
        onSelect: @escaping (ControlFinderDestination) -> Void,
        onDismiss: @escaping () -> Void,
        includesQuickToggles: Bool = true
    ) {
        self.profile = profile
        self.onSelect = onSelect
        self.onDismiss = onDismiss
        self.includesQuickToggles = includesQuickToggles
    }

    /// The body and the key handlers read `results` many times per keystroke;
    /// the search runs once per query. Not observed: it only mirrors `query`.
    private final class ResultsMemo {
        var key: (query: String, profile: PlatformProfile)?
        var value: [ControlFinderDestination] = []
    }
    @State private var resultsMemo = ResultsMemo()

    private var results: [ControlFinderDestination] {
        if let key = resultsMemo.key, key.query == query, key.profile == profile {
            return resultsMemo.value
        }
        var value = ControlFinderDestination.results(matching: query, on: profile)
        if !includesQuickToggles {
            value.removeAll { $0.target == .route(.quickToggles) }
        }
        resultsMemo.key = (query, profile)
        resultsMemo.value = value
        return value
    }

    private var resultIDs: [String] { results.map(\.id) }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            searchField
            Divider()
            resultsPane
            Divider()
            footer
        }
        .background(.regularMaterial)
        #if os(macOS)
        .frame(minWidth: 620, idealWidth: 700, minHeight: 520, idealHeight: 680)
        #else
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        #endif
        .onAppear {
            // Availability can depend on settings changed while this was closed.
            resultsMemo.key = nil
            highlightedDestinationID = results.first?.id
            Task { @MainActor in focusTarget = .search }
        }
        .onChange(of: resultIDs) { _, ids in
            if let highlightedDestinationID, ids.contains(highlightedDestinationID) {
                return
            }
            highlightedDestinationID = ids.first
        }
        #if os(macOS)
        .onMoveCommand(perform: handleMoveCommand)
        #endif
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image(systemName: "scope")
                .font(.title2.weight(.semibold))
                .foregroundStyle(.blue)
                .frame(width: 34, height: 34)
                .background(Color.blue.opacity(0.14), in: RoundedRectangle(cornerRadius: 9))

            VStack(alignment: .leading, spacing: 2) {
                Text("Find a Control")
                    .font(.headline)
                Text("Jump directly to any Threshold feature or setting.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 12)

            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.subheadline.weight(.semibold))
                    .frame(width: 30, height: 30)
                    .background(Color.secondary.opacity(0.10), in: Circle())
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.cancelAction)
            .accessibilityLabel("Close Control Finder")
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
    }

    private var searchField: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)

            TextField("Search controls, features, and settings", text: $query)
                .textFieldStyle(.plain)
                .focused($focusTarget, equals: .search)
                .submitLabel(.go)
                .onSubmit(activateHighlightedDestination)
                .accessibilityLabel("Search controls")
                .accessibilityHint("Type a feature name, setting, or related keyword")

            if !query.isEmpty {
                Button {
                    query = ""
                    focusTarget = .search
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 44)
        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(focusTarget == .search ? Color.blue.opacity(0.55) : Color.secondary.opacity(0.15), lineWidth: 1)
        )
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
    }

    @ViewBuilder
    private var resultsPane: some View {
        if results.isEmpty {
            VStack(spacing: 12) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 34, weight: .medium))
                    .foregroundStyle(.secondary)
                Text("No controls found")
                    .font(.headline)
                Text("Try a feature name such as “fog,” “gesture,” “FPS,” or “export.”")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Button("Clear Search") {
                    query = ""
                    focusTarget = .search
                }
                .buttonStyle(.bordered)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(32)
            .accessibilityElement(children: .combine)
        } else {
            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: true) {
                    LazyVStack(alignment: .leading, spacing: 18) {
                        ForEach(ControlFinderCategory.allCases) { category in
                            let categoryResults = results.filter { $0.category == category }
                            if !categoryResults.isEmpty {
                                resultSection(category, destinations: categoryResults)
                            }
                        }
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 14)
                }
                .onChange(of: highlightedDestinationID) { _, destinationID in
                    guard let destinationID else { return }
                    withAnimation(.easeOut(duration: 0.12)) {
                        proxy.scrollTo(destinationID, anchor: .center)
                    }
                }
            }
        }
    }

    private func resultSection(
        _ category: ControlFinderCategory,
        destinations: [ControlFinderDestination]
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                Image(systemName: category.icon)
                    .font(.caption.weight(.semibold))
                Text(category.rawValue.localizedDisplay)
                    .font(.caption.weight(.bold))
                Text("\(destinations.count)")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.tertiary)
            }
            .foregroundStyle(.secondary)
            .textCase(.uppercase)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("\(category.rawValue), \(destinations.count) results")

            VStack(spacing: 6) {
                ForEach(destinations) { destination in
                    destinationRow(destination)
                }
            }
        }
    }

    private func destinationRow(_ destination: ControlFinderDestination) -> some View {
        let isHighlighted = highlightedDestinationID == destination.id
        return Button {
            select(destination)
        } label: {
            ControlFinderDestinationRowLabel(
                destination: destination,
                isHighlighted: isHighlighted
            )
        }
        .buttonStyle(.plain)
        .focused($focusTarget, equals: .destination(destination.id))
        .id(destination.id)
        #if os(macOS) || os(visionOS)
        .onHover { hovering in
            if hovering { highlightedDestinationID = destination.id }
        }
        #endif
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(destination.title), \(destination.path). \(destination.description)")
        .accessibilityHint("Opens this control. \(destination.availabilityAccessibilityDescription).")
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Text("\(results.count) destinations")
            Text("•")
            Text(profile.platform.displayName)
            Spacer()
            #if os(macOS)
            Text("↑↓ Navigate   ↵ Open   esc Close")
                .monospaced()
            #endif
        }
        .font(.caption2)
        .foregroundStyle(.tertiary)
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .accessibilityElement(children: .combine)
    }

    private func select(_ destination: ControlFinderDestination) {
        onDismiss()
        // Let the finder presentation leave the hierarchy before a destination
        // opens another sheet/window (notably Animation Editor on iPad).
        Task { @MainActor in
            await Task.yield()
            onSelect(destination)
        }
    }

    private func activateHighlightedDestination() {
        guard let destination = results.first(where: { $0.id == highlightedDestinationID }) ?? results.first else {
            return
        }
        select(destination)
    }

    #if os(macOS)
    private func handleMoveCommand(_ direction: MoveCommandDirection) {
        switch direction {
        case .down:
            moveHighlight(by: 1)
        case .up:
            moveHighlight(by: -1)
        default:
            break
        }
    }

    private func moveHighlight(by delta: Int) {
        guard !results.isEmpty else { return }

        if focusTarget == .search {
            let index = delta > 0 ? 0 : results.count - 1
            focus(destinationAt: index)
            return
        }

        let currentIndex = results.firstIndex(where: { $0.id == highlightedDestinationID }) ?? 0
        let nextIndex = currentIndex + delta
        if nextIndex < 0 {
            focusTarget = .search
            return
        }
        focus(destinationAt: min(nextIndex, results.count - 1))
    }

    private func focus(destinationAt index: Int) {
        guard results.indices.contains(index) else { return }
        let destination = results[index]
        highlightedDestinationID = destination.id
        focusTarget = .destination(destination.id)
    }
    #endif
}

/// Kept separate from `ControlFinderView` so Swift's result-builder type checker
/// does not have to solve the complete row and focus/hover modifier chain as one
/// large expression.
private struct ControlFinderDestinationRowLabel: View {
    let destination: ControlFinderDestination
    let isHighlighted: Bool

    private var accent: Color { isHighlighted ? .blue : .secondary }
    private var fill: Color {
        isHighlighted ? Color.blue.opacity(0.12) : Color.secondary.opacity(0.045)
    }
    private var stroke: Color {
        isHighlighted ? Color.blue.opacity(0.34) : Color.secondary.opacity(0.10)
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            leadingIcon
            copy
            Image(systemName: "arrow.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(isHighlighted ? Color.blue : Color.secondary.opacity(0.65))
                .padding(.top, 8)
        }
        .padding(10)
        .contentShape(RoundedRectangle(cornerRadius: 11))
        .background(RoundedRectangle(cornerRadius: 11).fill(fill))
        .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(stroke, lineWidth: 1))
    }

    private var leadingIcon: some View {
        Image(systemName: destination.icon)
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(accent)
            .frame(width: 32, height: 32)
            .background(accent.opacity(isHighlighted ? 0.16 : 0.08), in: RoundedRectangle(cornerRadius: 8))
    }

    private var copy: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
                Text(destination.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                Text(destination.path)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                availabilityBadge
            }

            Text(destination.description)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .multilineTextAlignment(.leading)
        }
    }

    @ViewBuilder
    private var availabilityBadge: some View {
        if let availability = destination.availabilityLabel {
            Text(availability)
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(Color.secondary.opacity(0.10), in: Capsule())
        }
    }
}
