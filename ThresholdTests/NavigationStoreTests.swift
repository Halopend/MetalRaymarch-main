import Foundation
import Testing

@testable import Threshold

@MainActor
@Suite("Canonical navigation store")
struct NavigationStoreTests {
    private func isolatedDefaults() -> (UserDefaults, String) {
        let name = "NavigationStoreTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return (defaults, name)
    }

    @Test("Reducer restores root history and utility return route")
    func rootHistoryAndReturnRoute() {
        let (defaults, name) = isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let store = NavigationStore(profile: .visionOS, defaults: defaults, allowsCustomScenes: true)

        store.select(.shape(.formula))
        store.select(.look(.motion))
        store.select(.quickToggles)
        #expect(store.currentRoute == .quickToggles)
        #expect(store.state.returnRoute == .look(.motion))

        store.dispatch(.returnToWorkspace)
        #expect(store.currentRoute == .look(.motion))

        store.selectRoot(.shape)
        #expect(store.currentRoute == .shape(.formula))
    }

    @Test("Finder opens Lighting and Gradients as their own pages under Colour")
    func colorSubpageSelection() throws {
        let (defaults, name) = isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let store = NavigationStore(profile: .macOS, defaults: defaults)
        let contrast = try #require(ControlFinderDestination.results(matching: "contrast", on: .macOS).first)
        let gradient = try #require(ControlFinderDestination.results(matching: "gradient colors", on: .macOS).first)
        _ = contrast.activate(in: store)
        #expect(store.currentRoute == .look(.lighting))
        _ = gradient.activate(in: store)
        #expect(store.currentRoute == .look(.color))
    }

    @Test("Formula is its own Shape section, ahead of Primitives")
    func formulaIsItsOwnSection() {
        let (defaults, name) = isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let store = NavigationStore(profile: .visionOS, defaults: defaults, allowsCustomScenes: true)
        store.select(.shape(.formula))
        #expect(store.currentRoute == .shape(.formula))
        #expect(Array(ShapeRailSection.allCases.prefix(3)) == [.encyclopedia, .formula, .primitives])
    }

    @Test("Encyclopedia opens from Shape and restores as a pinned destination on every platform")
    func encyclopediaRoute() throws {
        let route = AppRoute.shape(.encyclopedia)
        for profile in PlatformProfile.all {
            let hierarchy = NavigationHierarchy.application(availability: .resolve(
                profile: profile, allowsCustomScenes: false,
                includesGestureEditing: false, includesMixedRealityScenes: false
            ))
            let entry = try #require(hierarchy.children(ofWorkspace: .shape).first)
            #expect(entry.target == .route(route))
            #expect(!entry.isBranch)
            let (defaults, name) = isolatedDefaults()
            defer { defaults.removePersistentDomain(forName: name) }
            let store = NavigationStore(profile: profile, defaults: defaults)
            store.activate(entry.target)
            store.dispatch(.togglePin(route))
            let restored = NavigationStore(profile: profile, defaults: defaults)
            #expect(restored.currentRoute == route)
            #expect(restored.pinnedRouteIDs == [route.stableID])
        }
    }

    @Test("Infinite Zoom opens the Motion page of the View workspace")
    func infiniteZoomRoute() throws {
        for profile in PlatformProfile.all {
            let hierarchy = NavigationHierarchy.application(availability: .resolve(
                profile: profile, allowsCustomScenes: false,
                includesGestureEditing: false, includesMixedRealityScenes: false
            ))
            let destination = try #require(ControlFinderDestination.results(matching: "infinite zoom", on: profile).first)
            #expect(hierarchy.children(ofWorkspace: .bounding).contains { $0.target == destination.target })
            let (defaults, name) = isolatedDefaults()
            defer { defaults.removePersistentDomain(forName: name) }
            let store = NavigationStore(profile: profile, defaults: defaults)
            _ = destination.activate(in: store)
            #expect(store.currentRoute == .look(.motion))
            #expect(store.currentRoute.workspaceRoot == .bounding)
        }
    }

    @Test("Saved pins for retired sections migrate instead of disappearing")
    func retiredPinsSurviveRestore() throws {
        let (defaults, name) = isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let state = NavigationState(pinnedRouteIDs: ["shape.Formula", "shape.Performance", "look.Reactive"])
        defaults.set(try JSONEncoder().encode(state), forKey: NavigationStore.snapshotKey)
        let store = NavigationStore(profile: .visionOS, defaults: defaults, allowsCustomScenes: true)
        #expect(store.pinnedRouteIDs == [
            AppRoute.shape(.formula).stableID,
            AppRoute.quality(.tuning).stableID,
            AppRoute.input(.reactive).stableID
        ])
    }

    @Test("Detail opens on Tuning, with Advanced and Metrics beside it")
    func qualityDefaultsToTuning() {
        let (defaults, name) = isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let store = NavigationStore(profile: .visionOS, defaults: defaults, allowsCustomScenes: true)

        store.selectRoot(.quality)
        #expect(store.currentRoute == .quality(.tuning))
        #expect(PerformanceRailSection.allCases == [.tuning, .advanced, .metrics])
    }

    @Test("Detail sections survive saving", arguments: PerformanceRailSection.allCases)
    func detailSectionsRoundTrip(section: PerformanceRailSection) throws {
        let data = try JSONEncoder().encode(AppRoute.quality(section))
        #expect(try JSONDecoder().decode(AppRoute.self, from: data) == .quality(section))
    }

    @Test("Saved Overview sections migrate to Tuning")
    func savedOverviewMigratesToTuning() throws {
        let data = Data(#""Overview""#.utf8)
        #expect(try JSONDecoder().decode(PerformanceRailSection.self, from: data) == .tuning)
    }

    @Test("Pinning uses canonical route IDs and stable order")
    func canonicalPinning() {
        let (defaults, name) = isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let store = NavigationStore(profile: .visionOS, defaults: defaults, allowsCustomScenes: true)
        for route in [AppRoute.input(.mappings), .explore(.jumpingOff), .input(.playback)] {
            store.dispatch(.togglePin(route))
        }
        #expect(store.pinnedRouteIDs == [
            AppRoute.input(.reactive).stableID,
            AppRoute.explore(.jumpingOff).stableID,
            AppRoute.input(.playback).stableID
        ])
    }

    @Test("Unavailable routes fall back by injected platform profile")
    func unavailableRouteFallbacks() {
        let (macDefaults, macName) = isolatedDefaults()
        defer { macDefaults.removePersistentDomain(forName: macName) }
        let mac = NavigationStore(profile: .macOS, defaults: macDefaults, allowsCustomScenes: false)

        mac.select(.shape(.hands))
        #expect(mac.currentRoute == .shape(.formula))
        mac.select(.input(.songs))
        #expect(mac.currentRoute == .input(.playback))
        mac.select(.explore(.customScenes))
        #expect(mac.currentRoute == .explore(.jumpingOff))
        mac.select(.gestures)
        #expect(mac.currentRoute == .settings(.display))

        let (visionDefaults, visionName) = isolatedDefaults()
        defer { visionDefaults.removePersistentDomain(forName: visionName) }
        let vision = NavigationStore(profile: .visionOS, defaults: visionDefaults, allowsCustomScenes: true)
        vision.select(.shape(.hands))
        #expect(vision.currentRoute == .shape(.hands))
    }

    @Test("Hierarchy and Finder targets reduce identically")
    func presentationSourceParity() {
        let hierarchy = NavigationHierarchy.application(availability: .resolve(
            profile: .visionOS,
            allowsCustomScenes: true,
            includesGestureEditing: true,
            includesMixedRealityScenes: true
        ))
        let expected = AppRoute.look(.mapping)
        let hierarchyTarget = hierarchy.node(withID: expected.stableID)!.target
        let finderTarget = ControlFinderDestination.catalog.first {
            $0.target.stableID == expected.stableID
        }!.target

        for target in [
            hierarchyTarget,
            finderTarget,
            .route(expected),                 // flat/radial/spatial presentation
            .command(.selectRoute(expected)), // App Intent / gesture command
        ] {
            let (defaults, name) = isolatedDefaults()
            let store = NavigationStore(profile: .visionOS, defaults: defaults, allowsCustomScenes: true)
            store.activate(target)
            #expect(store.currentRoute == expected)
            defaults.removePersistentDomain(forName: name)
        }
    }

    @Test("A persisted Mixed destination follows the Settings opt-in")
    func persistedMixedRouteFollowsOptIn() throws {
        // Seed a persisted snapshot that lands on the Mixed browse section.
        let snapshot = try JSONEncoder().encode(NavigationState(
            currentRoute: .explore(.mixed),
            lastRouteByWorkspace: [WorkspaceRoot.explore.rawValue: .explore(.mixed)],
            returnRoute: .explore(.mixed)
        ))

        // The Mixed-reality gate is a live user preference in the standard
        // defaults domain; pin and restore it around the assertions.
        let mixedKey = MixedRealitySceneCatalogSettings.defaultsKey
        let originalSetting = UserDefaults.standard.bool(forKey: mixedKey)
        defer { UserDefaults.standard.set(originalSetting, forKey: mixedKey) }

        // Opted out: the stale Mixed destination falls back to the explore root.
        UserDefaults.standard.set(false, forKey: mixedKey)
        let (gatedDefaults, gatedName) = isolatedDefaults()
        defer { gatedDefaults.removePersistentDomain(forName: gatedName) }
        gatedDefaults.set(snapshot, forKey: NavigationStore.snapshotKey)
        let gated = NavigationStore(profile: .macOS, defaults: gatedDefaults, allowsCustomScenes: true)
        #expect(gated.currentRoute == .explore(.jumpingOff))
        #expect(gated.state.returnRoute == .explore(.jumpingOff))

        // Opted in: the persisted Mixed destination survives unchanged.
        UserDefaults.standard.set(true, forKey: mixedKey)
        let (openDefaults, openName) = isolatedDefaults()
        defer { openDefaults.removePersistentDomain(forName: openName) }
        openDefaults.set(snapshot, forKey: NavigationStore.snapshotKey)
        let optedIn = NavigationStore(profile: .macOS, defaults: openDefaults, allowsCustomScenes: true)
        #expect(optedIn.currentRoute == .explore(.mixed))
    }
}
