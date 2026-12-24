import Foundation

/// Runtime capabilities that filter the shared application navigation without
/// changing its structure. Platform hosts provide capabilities; presentations
/// never redefine labels, routes, or ordering.
struct NavigationAvailability: Sendable {
    let allowsCustomScenes: Bool
    /// Whether Vision Pro Mixed-reality scenes appear in scene browse
    /// surfaces. visionOS always includes them; flat-display hosts require the
    /// Settings → Display opt-in (see `MixedRealitySceneCatalogSettings`).
    let includesMixedRealityScenes: Bool
    let shapeSections: [ShapeRailSection]
    let musicSections: [MusicRailSection]
    let includesGestureEditing: Bool
    /// False while the iOS window is upright; see `NavigationStore.allowsQuickToggles`.
    var includesQuickToggles: Bool = true

    /// Runtime feature flags remain explicit inputs; platform support comes
    /// from the injected profile rather than target-conditional navigation.
    /// Mixed-reality availability is a user preference rather than a
    /// process-constant platform fact, so hosts pass the live value from
    /// `MixedRealitySceneCatalogSettings.includesScenes`.
    static func resolve(
        profile: PlatformProfile,
        allowsCustomScenes: Bool,
        includesGestureEditing: Bool,
        includesMixedRealityScenes: Bool,
        includesQuickToggles: Bool = true
    ) -> NavigationAvailability {
        let shapeSections = ShapeRailSection.allCases.filter {
            $0 != .hands || profile.supports(.handTracking)
        }

        return NavigationAvailability(
            allowsCustomScenes: allowsCustomScenes,
            includesMixedRealityScenes: includesMixedRealityScenes,
            shapeSections: shapeSections,
            musicSections: MusicRailSection.availableCases(for: profile),
            includesGestureEditing: includesGestureEditing && profile.supports(.gestureEditing),
            includesQuickToggles: includesQuickToggles
        )
    }
}

/// The platform-neutral application navigation definition.
///
/// It owns destinations and parent/child relationships only. Grid, radial,
/// keyboard, touch, pointer, and spatial-input presentations all consume this
/// same tree and decide independently how to render or traverse it.
struct NavigationHierarchy: Sendable {
    enum RootPlacement: Sendable {
        case workspace
        case utility
    }

    struct Node: Identifiable, Sendable {
        let id: String
        let title: String
        let systemImage: String
        let target: AppNavigationTarget
        let rootPlacement: RootPlacement
        let children: [Node]

        /// Titles arrive as English catalog keys or as text that is already
        /// translated; translated text has no catalog entry and passes through.
        init(id: String, title: String, systemImage: String, target: AppNavigationTarget,
             rootPlacement: RootPlacement, children: [Node]) {
            self.id = id
            self.title = title.localizedDisplay
            self.systemImage = systemImage
            self.target = target
            self.rootPlacement = rootPlacement
            self.children = children
        }

        var isBranch: Bool { !children.isEmpty }

        /// The nodes from this one down to the one that targets `route`,
        /// this node first; empty when `route` is not under this node. A
        /// branch shares its first child's target, so the deepest match wins.
        func path(to route: AppRoute, canonical: (AppRoute) -> AppRoute) -> [Node] {
            for child in children {
                let below = child.path(to: route, canonical: canonical)
                if !below.isEmpty { return [self] + below }
            }
            if case .route(let candidate) = target, canonical(candidate) == route { return [self] }
            return []
        }
    }

    struct KeyboardTarget: Equatable, Sendable {
        let id: String
        let ancestorPath: [String]
    }

    let roots: [Node]

    var workspaceRoots: [Node] {
        roots.filter { $0.rootPlacement == .workspace }
    }

    var utilityRoots: [Node] {
        roots.filter { $0.rootPlacement == .utility }
    }

    func children(ofWorkspace root: WorkspaceRoot) -> [Node] {
        workspaceRoots.first(where: { node in
            guard case .workspace(let candidate) = node.target else { return false }
            return candidate == root
        })?.children ?? []
    }

    func node(withID id: String) -> Node? {
        func find(in nodes: [Node]) -> Node? {
            for node in nodes {
                if node.id == id { return node }
                if let match = find(in: node.children) { return match }
            }
            return nil
        }
        return find(in: roots)
    }

    /// Stable preorder used by keyboard and alternate-input presentations.
    func flattenedKeyboardTargets() -> [KeyboardTarget] {
        var targets: [KeyboardTarget] = []
        func append(_ nodes: [Node], ancestors: [String]) {
            for node in nodes {
                targets.append(KeyboardTarget(id: node.id, ancestorPath: ancestors))
                append(node.children, ancestors: ancestors + [node.id])
            }
        }
        append(roots, ancestors: [])
        return targets
    }

    static func application(availability: NavigationAvailability) -> NavigationHierarchy {
        func leaf(
            title: String,
            systemImage: String,
            route: AppRoute
        ) -> Node {
            Node(
                id: route.stableID,
                title: title,
                systemImage: systemImage,
                target: .route(route),
                rootPlacement: .workspace,
                children: []
            )
        }

        func workspace(_ root: WorkspaceRoot, children: [Node]) -> Node {
            Node(
                id: rootID(for: root),
                title: root.displayName,
                systemImage: root.systemImage,
                target: .workspace(root),
                rootPlacement: .workspace,
                children: children
            )
        }

        // Explore's second level is not static application navigation. It is
        // the live filesystem folder tree, supplied by `LibraryStore` at the
        // presentation layer. Keeping this branch empty prevents smart-view
        // traits from masquerading as a second taxonomy beside user folders.
        let explore: [Node] = []
        // Bounding is its own top-level category and View lives under it;
        // both keep their `.shape(...)` routes so saved state still resolves.
        let shape = availability.shapeSections.filter { $0 != .bounding && $0 != .space }.map { section in
            leaf(
                title: section.title,
                systemImage: section.icon,
                route: .shape(section)
            )
        }
        func lookLeaf(_ section: VisualizationsRailSection, title: String? = nil, systemImage: String? = nil) -> Node {
            leaf(title: title ?? section.title, systemImage: systemImage ?? section.icon, route: .look(section))
        }
        // A page with sub-pages is a branch: it opens its first sub-page and
        // lists the rest beneath it, one level deeper, in every presentation.
        func branch(id: String, title: String, systemImage: String, children: [Node]) -> Node {
            Node(id: id, title: title, systemImage: systemImage, target: children[0].target,
                 rootPlacement: .workspace, children: children)
        }
        let visualizations: [Node] = [
            branch(id: "branch.look.color", title: VisualizationsRailSection.color.title,
                   systemImage: VisualizationsRailSection.color.icon, children: [
                lookLeaf(.color, title: String(localized: "Gradients"), systemImage: "paintbrush.fill"),
                lookLeaf(.lighting),
            ]),
            lookLeaf(.mapping),
            branch(id: "branch.look.effects", title: VisualizationsRailSection.effectsTitle,
                   systemImage: "wand.and.stars",
                   children: VisualizationsRailSection.effectsPages.map { lookLeaf($0) }),
            lookLeaf(.grading),
        ]
        let music = availability.musicSections.map { section in
            leaf(
                title: section.title,
                systemImage: section.icon,
                route: .input(section)
            )
        }
        // The View tab: Bounding (where the fractal sits), View (camera
        // movement and rotation), Motion (how the view moves by itself) and
        // Transition (how one scene gives way to the next). The last two keep
        // their `.look` routes so saved state still resolves.
        var bounding: [Node] = []
        if availability.shapeSections.contains(.bounding) {
            bounding.append(leaf(
                title: ShapeRailSection.bounding.title,
                systemImage: ShapeRailSection.bounding.icon,
                route: .shape(.bounding)
            ))
        }
        if availability.shapeSections.contains(.space) {
            bounding.append(leaf(
                title: ShapeRailSection.space.title,
                systemImage: ShapeRailSection.space.icon,
                route: .shape(.space)
            ))
        }
        bounding.append(lookLeaf(.motion, systemImage: "arrow.triangle.2.circlepath"))
        bounding.append(lookLeaf(.transition))
        let performance = PerformanceRailSection.allCases.map { section in
            leaf(
                title: section.rawValue,
                systemImage: section.icon,
                route: .quality(section)
            )
        }

        // The Animation Editor has no utility button: it opens by editing an
        // animation scene in Explore.
        var utilities = [
            Node(
                id: "utility.quickToggles",
                title: AppRoute.quickToggles.title,
                systemImage: "switch.2",
                target: .route(.quickToggles),
                rootPlacement: .utility,
                children: []
            ),
            Node(
                id: "utility.settings",
                title: "Settings",
                systemImage: "gearshape.fill",
                target: .route(.settings(.display)),
                rootPlacement: .utility,
                // The Settings pages are its second level, like a
                // workspace's sections.
                children: SettingsSubTab.visibleCases.map { tab in
                    Node(
                        id: AppRoute.settings(tab).stableID,
                        title: tab.rawValue,
                        systemImage: tab.icon,
                        target: .route(.settings(tab)),
                        rootPlacement: .utility,
                        children: []
                    )
                }
            )
        ]
        if !availability.includesQuickToggles {
            utilities.removeAll { $0.id == "utility.quickToggles" }
        }
        if availability.includesGestureEditing {
            utilities.insert(
                Node(
                    id: "utility.gestures",
                    title: "Gestures",
                    systemImage: "hand.draw",
                    target: .route(.gestures),
                    rootPlacement: .utility,
                    children: []
                ),
                at: 0
            )
        }

        return NavigationHierarchy(roots: [
            workspace(.explore, children: explore),
            workspace(.input, children: music),
            workspace(.shape, children: shape),
            workspace(.bounding, children: bounding),
            workspace(.look, children: visualizations),
            workspace(.quality, children: performance)
        ] + utilities)
    }

    static func rootID(for root: WorkspaceRoot) -> String {
        "root.\(root.rawValue)"
    }
}

/// Layout-independent wraparound policy for keyboard and alternate input.
enum NavigationKeyboardTraversal {
    static func nextID(
        from currentID: String?,
        in targets: [NavigationHierarchy.KeyboardTarget],
        backward: Bool
    ) -> String? {
        guard !targets.isEmpty else { return nil }
        guard let currentID,
              let currentIndex = targets.firstIndex(where: { $0.id == currentID }) else {
            return backward ? targets.last?.id : targets.first?.id
        }
        let delta = backward ? -1 : 1
        return targets[(currentIndex + delta + targets.count) % targets.count].id
    }
}
