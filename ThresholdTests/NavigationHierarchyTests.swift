import Testing
@testable import Threshold

@Suite("Platform-neutral navigation hierarchy")
struct NavigationHierarchyTests {
    private func makeHierarchy(
        allowCustomScenes: Bool = false,
        includesMixedRealityScenes: Bool = true,
        shapeSections: [ShapeRailSection] = [.formula, .space],
        musicSections: [MusicRailSection] = [.parameters, .reactive, .playback],
        includesGestureEditing: Bool = false
    ) -> NavigationHierarchy {
        NavigationHierarchy.application(availability: NavigationAvailability(
            allowsCustomScenes: allowCustomScenes,
            includesMixedRealityScenes: includesMixedRealityScenes,
            shapeSections: shapeSections,
            musicSections: musicSections,
            includesGestureEditing: includesGestureEditing
        ))
    }

    @Test("Workspace roots preserve the shared top-dock order")
    func workspaceOrder() {
        let hierarchy = makeHierarchy()

        #expect(hierarchy.workspaceRoots.map(\.id) == [
            NavigationHierarchy.rootID(for: .explore),
            NavigationHierarchy.rootID(for: .input),
            NavigationHierarchy.rootID(for: .shape),
            NavigationHierarchy.rootID(for: .bounding),
            NavigationHierarchy.rootID(for: .look),
            NavigationHierarchy.rootID(for: .quality)
        ])
        #expect(hierarchy.workspaceRoots.map(\.title) == [
            "Explore", "Input", "Shape", "Bounding", "Look", "Quality"
        ])
    }

    @Test("Callers supply platform availability without redefining structure")
    func platformAvailability() {
        let hierarchy = makeHierarchy(
            allowCustomScenes: true,
            shapeSections: [.formula, .hands, .bounding, .space],
            musicSections: [.playback, .songs],
            includesGestureEditing: true
        )

        // Explore's second level is supplied at runtime by the filesystem
        // library tree; static navigation deliberately has no smart-view leaf.
        #expect(hierarchy.children(ofWorkspace: .explore).isEmpty)
        #expect(hierarchy.children(ofWorkspace: .shape).map(\.id) == [
            "shape.\(ShapeRailSection.formula.rawValue)",
            "shape.\(ShapeRailSection.hands.rawValue)"
        ])
        // Bounding is its own top-level category, with View beside it.
        #expect(hierarchy.children(ofWorkspace: .bounding).map(\.id) == [
            "shape.\(ShapeRailSection.bounding.rawValue)",
            "shape.\(ShapeRailSection.space.rawValue)"
        ])
        #expect(hierarchy.children(ofWorkspace: .input).map(\.id) == [
            "input.\(MusicRailSection.playback.rawValue)",
            "input.\(MusicRailSection.songs.rawValue)"
        ])
        #expect(hierarchy.utilityRoots.map(\.id) == [
            "utility.gestures",
            "utility.quickToggles",
            "utility.settings"
        ])
    }

    @Test("Viewpoint Safety and Infinite Zoom have shortcut destinations on every platform",
          arguments: PlatformProfile.all)
    func shortcutDestinations(profile: PlatformProfile) {
        let hierarchy = NavigationHierarchy.application(availability: .resolve(
            profile: profile, allowsCustomScenes: true, includesGestureEditing: false,
            includesMixedRealityScenes: true
        ))
        #expect(hierarchy.children(ofWorkspace: .bounding).contains { $0.target == .route(.shape(.space)) })
        #expect(hierarchy.children(ofWorkspace: .shape).contains { $0.target == .route(.shape(.transformations)) })
    }

    @Test("iPad Input menu presents Parameters, Reactivity, Sources; View is under Bounding")
    func iPadInputOrder() {
        let availability = NavigationAvailability.resolve(
            profile: .iPadOS,
            allowsCustomScenes: true,
            includesGestureEditing: false,
            includesMixedRealityScenes: true
        )
        let input = NavigationHierarchy.application(availability: availability)
            .children(ofWorkspace: .input)

        #expect(input.map(\.title) == ["Parameters", "Reactivity", "Sources"])
        #expect(input.map(\.target) == [
            .route(.input(.parameters)),
            .route(.input(.reactive)),
            .route(.input(.playback))
        ])
        let bounding = NavigationHierarchy.application(availability: availability)
            .children(ofWorkspace: .bounding)
        #expect(bounding.map(\.target).last == .route(.shape(.space)))
        #expect(AppRoute.shape(.space).workspaceRoot == .bounding)
    }

    @Test("Explore never adds trait-based static navigation")
    func exploreIsRuntimeLibraryNavigation() {
        let included = makeHierarchy(includesMixedRealityScenes: true)
        let excluded = makeHierarchy(includesMixedRealityScenes: false)

        #expect(included.children(ofWorkspace: .explore).isEmpty)
        #expect(excluded.children(ofWorkspace: .explore).isEmpty)
    }

    @Test("Keyboard projection is stable preorder with ancestor paths")
    func keyboardProjection() {
        let hierarchy = makeHierarchy(
            shapeSections: [.formula, .encyclopedia],
            musicSections: [.parameters]
        )
        let targets = hierarchy.flattenedKeyboardTargets()

        #expect(targets.first?.id == NavigationHierarchy.rootID(for: .explore))
        #expect(targets.first(where: {
            $0.id == "input.\(MusicRailSection.parameters.rawValue)"
        })?.ancestorPath == [NavigationHierarchy.rootID(for: .input)])
        #expect(targets.first(where: {
            $0.id == AppRoute.shape(.encyclopedia).stableID
        })?.ancestorPath == [NavigationHierarchy.rootID(for: .shape)])
        // Settings is the final root. Preorder also includes each page below it.
        let settings = [NavigationHierarchy.KeyboardTarget(id: "utility.settings", ancestorPath: [])]
            + SettingsSubTab.visibleCases.map {
                NavigationHierarchy.KeyboardTarget(id: AppRoute.settings($0).stableID, ancestorPath: ["utility.settings"])
            }
        #expect(Array(targets.suffix(settings.count)) == settings)
    }

    @Test("Keyboard traversal wraps independently of presentation")
    func keyboardTraversal() {
        let targets = [
            NavigationHierarchy.KeyboardTarget(id: "one", ancestorPath: []),
            NavigationHierarchy.KeyboardTarget(id: "two", ancestorPath: [])
        ]

        #expect(NavigationKeyboardTraversal.nextID(
            from: "two", in: targets, backward: false
        ) == "one")
        #expect(NavigationKeyboardTraversal.nextID(
            from: "one", in: targets, backward: true
        ) == "two")
    }
}
