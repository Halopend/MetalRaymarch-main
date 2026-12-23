import Foundation
import Observation

enum WorkspaceRoot: String, CaseIterable, Codable, Hashable, Sendable {
    case explore
    case input
    case shape
    case bounding
    case look
    case quality

    var displayName: String {
        switch self {
        case .explore: return String(localized: "Explore")
        case .input: return String(localized: "Input")
        case .shape: return String(localized: "Shape")
        // The case keeps its name for saved state; the tab is called View.
        case .bounding: return String(localized: "View")
        // Likewise: the tab is called Style.
        case .look: return String(localized: "Style")
        case .quality: return String(localized: "Detail")
        }
    }

    var systemImage: String {
        switch self {
        case .explore: return "sparkles.rectangle.stack"
        case .input: return "waveform"
        case .shape: return "cube.transparent"
        case .bounding: return "eye"
        case .look: return "paintbrush.pointed.fill"
        case .quality: return "speedometer"
        }
    }

    var defaultRoute: AppRoute {
        switch self {
        case .explore: return .explore(.jumpingOff)
        case .input: return .input(.playback)
        case .shape: return .shape(.formula)
        case .bounding: return .shape(.bounding)
        case .look: return .look(.color)
        case .quality: return .quality(.tuning)
        }
    }
}

/// The single semantic destination used by every navigation presentation.
enum AppRoute: Codable, Hashable, Sendable {
    case explore(ExploreRailSection)
    case input(MusicRailSection)
    case shape(ShapeRailSection)
    case look(VisualizationsRailSection)
    case quality(PerformanceRailSection)
    case quickToggles
    case gestures
    case settings(SettingsSubTab)
    case animationLibrary

    var workspaceRoot: WorkspaceRoot? {
        switch self {
        case .explore: return .explore
        case .input: return .input
        // Route values are kept for saved state; only their top-bar home moved.
        case .shape(.bounding): return .bounding
        case .shape(.space): return .bounding
        case .look(.motion), .look(.transition): return .bounding
        case .shape: return .shape
        case .look: return .look
        case .quality: return .quality
        case .quickToggles, .gestures, .settings, .animationLibrary: return nil
        }
    }

    var stableID: String {
        switch self {
        case .explore(let section): return "explore.\(section.rawValue)"
        case .input(let section): return "input.\(section.canonical.rawValue)"
        case .shape(let section): return "shape.\(section.rawValue)"
        case .look(let section): return "look.\(section.rawValue)"
        case .quality(let section): return "quality.\(section.rawValue)"
        case .quickToggles: return "utility.quickToggles"
        case .gestures: return "utility.gestures"
        case .settings(let section): return "settings.\(section.rawValue)"
        case .animationLibrary: return "utility.animationLibrary"
        }
    }

    var isPinnable: Bool { workspaceRoot != nil }

    /// Whether the page edits the scene, so Reset can restore what it shows.
    /// Browsing, reading, playback, settings and gesture pages leave the scene
    /// alone; they hide Reset (and, on iPhone and iPad, the bar that holds it).
    var editsScene: Bool {
        switch self {
        case .explore, .settings, .gestures, .animationLibrary: return false
        case .shape(.encyclopedia): return false
        case .input(let section):
            switch section.canonical {
            case .parameters, .reactive: return true
            default: return false
            }
        case .shape, .look, .quality, .quickToggles: return true
        }
    }

    var title: String {
        switch self {
        case .explore(let section): return section.rawValue.localizedDisplay
        case .input(let section): return section.canonical.title
        case .shape(let section): return section == .performance ? String(localized: "Tuning") : section.title
        case .look(let section): return section.title
        case .quality(let section): return section.rawValue.localizedDisplay
        case .quickToggles: return String(localized: "Shortcut")
        case .gestures: return String(localized: "Gestures")
        case .settings(let section): return section.rawValue.localizedDisplay
        case .animationLibrary: return String(localized: "Animation Library")
        }
    }

    var systemImage: String {
        switch self {
        case .explore(let section): return section.icon
        case .input(let section): return section.canonical.icon
        case .shape(let section): return section.icon
        case .look(let section): return section.icon
        case .quality(let section): return section.icon
        case .quickToggles: return "switch.2"
        case .gestures: return "hand.draw"
        case .settings(let section): return section.icon
        case .animationLibrary: return AppIcons.pencilAndListClipboard
        }
    }

    static let allWorkspaceRoutes: [AppRoute] =
        ExploreRailSection.allCases.map(AppRoute.explore)
        + MusicRailSection.allCases.map(AppRoute.input)
        + ShapeRailSection.allCases.map(AppRoute.shape)
        + VisualizationsRailSection.allCases.map(AppRoute.look)
        + PerformanceRailSection.allCases.map(AppRoute.quality)

    static func route(withStableID id: String) -> AppRoute? {
        if let current = allWorkspaceRoutes.first(where: { $0.stableID == id }) { return current }
        // Decode retired IDs before NavigationStore canonicalizes them. They
        // remain valid persisted pins even though they are no longer menu rows.
        switch id {
        case "shape.Formula": return .shape(.formula)
        case "shape.Parameters": return .shape(.parameters)
        case "shape.Performance": return .shape(.performance)
        case "look.Reactive": return .look(.reactive)
        case "look.Surface Effects": return .look(.surface)
        case "look.Color Cycling": return .look(.colorCycling)
        default: return nil
        }
    }
}

enum AppCommand: Hashable, Sendable {
    case openAnimationEditor
    case toggleRadialMenu
    case dismissRadialMenu
    case resetViewport
    case centerViewport
    case toggleAnimationPlayback
    case selectRoute(AppRoute)
}

enum AppNavigationTarget: Hashable, Sendable {
    case workspace(WorkspaceRoot)
    case route(AppRoute)
    case command(AppCommand)

    var stableID: String {
        switch self {
        case .workspace(let root): return "root.\(root.rawValue)"
        case .route(let route): return route.stableID
        case .command(.openAnimationEditor): return "workflow.animation-editor"
        case .command(.toggleRadialMenu): return "command.toggle-radial-menu"
        case .command(.dismissRadialMenu): return "command.dismiss-radial-menu"
        case .command(.resetViewport): return "command.reset-viewport"
        case .command(.centerViewport): return "command.center-viewport"
        case .command(.toggleAnimationPlayback): return "command.toggle-animation-playback"
        case .command(.selectRoute(let route)): return "command.select-route.\(route.stableID)"
        }
    }
}

struct NavigationState: Codable, Equatable, Sendable {
    static let currentVersion = 1

    var version: Int
    var currentRoute: AppRoute
    var lastRouteByWorkspace: [String: AppRoute]
    var returnRoute: AppRoute?
    var pinnedRouteIDs: [String]

    init(
        version: Int = currentVersion,
        currentRoute: AppRoute = .explore(.jumpingOff),
        lastRouteByWorkspace: [String: AppRoute] = [:],
        returnRoute: AppRoute? = nil,
        pinnedRouteIDs: [String] = []
    ) {
        self.version = version
        self.currentRoute = currentRoute
        self.lastRouteByWorkspace = lastRouteByWorkspace
        self.returnRoute = returnRoute
        self.pinnedRouteIDs = pinnedRouteIDs
    }

    func lastRoute(for root: WorkspaceRoot) -> AppRoute? {
        lastRouteByWorkspace[root.rawValue]
    }

    mutating func setLastRoute(_ route: AppRoute, for root: WorkspaceRoot) {
        lastRouteByWorkspace[root.rawValue] = route
    }
}

enum NavigationAction: Hashable, Sendable {
    case select(AppRoute)
    case selectRoot(WorkspaceRoot)
    case returnToWorkspace
    case togglePin(AppRoute)
    case clearPins
}

/// App-owned reducer and persistence boundary for all navigation presentations.
@MainActor
@Observable
final class NavigationStore {
    static let snapshotKey = "Navigation.state.v1"

    private(set) var state: NavigationState

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let profile: PlatformProfile
    @ObservationIgnored private let allowsCustomScenes: Bool
    @ObservationIgnored private let encoder = JSONEncoder()
    @ObservationIgnored private let decoder = JSONDecoder()

    var currentRoute: AppRoute { state.currentRoute }

    /// The Shortcut page is offered only while the window is wider than it is
    /// tall. The iOS host updates this as the window turns; leaving the page
    /// open when it turns upright returns to the page it was opened from.
    var allowsQuickToggles = true {
        didSet {
            guard oldValue != allowsQuickToggles, !allowsQuickToggles,
                  state.currentRoute == .quickToggles else { return }
            select(state.returnRoute ?? .explore(.jumpingOff))
        }
    }
    var pinnedRouteIDs: [String] { state.pinnedRouteIDs }

    init(
        profile: PlatformProfile,
        defaults: UserDefaults = .standard,
        allowsCustomScenes: Bool? = nil
    ) {
        self.defaults = defaults
        self.profile = profile
        self.allowsCustomScenes = allowsCustomScenes ?? true

        if let data = defaults.data(forKey: Self.snapshotKey),
           let decoded = try? decoder.decode(NavigationState.self, from: data),
           decoded.version == NavigationState.currentVersion {
            state = Self.canonicalized(
                decoded,
                profile: profile,
                allowsCustomScenes: self.allowsCustomScenes,
                includesMixedRealityScenes: MixedRealitySceneCatalogSettings.includesScenes
            )
        } else {
            state = Self.canonicalized(
                NavigationState(returnRoute: .explore(.jumpingOff)),
                profile: profile,
                allowsCustomScenes: self.allowsCustomScenes,
                includesMixedRealityScenes: MixedRealitySceneCatalogSettings.includesScenes
            )
        }
        persist()
    }

    func dispatch(_ action: NavigationAction) {
        switch action {
        case .select(let route):
            select(route)
        case .selectRoot(let root):
            // A route remembered before a page changed category (Bounding,
            // View) must not open under its old top-bar button.
            let remembered = state.lastRoute(for: root).flatMap { $0.workspaceRoot == root ? $0 : nil }
                ?? root.defaultRoute
            select(remembered)
        case .returnToWorkspace:
            guard let route = state.returnRoute else { return }
            select(route)
        case .togglePin(let route):
            let route = canonical(route)
            guard route.isPinnable else { return }
            if let index = state.pinnedRouteIDs.firstIndex(of: route.stableID) {
                state.pinnedRouteIDs.remove(at: index)
            } else {
                state.pinnedRouteIDs.append(route.stableID)
            }
            persist()
        case .clearPins:
            state.pinnedRouteIDs.removeAll(keepingCapacity: true)
            persist()
        }
    }

    func select(_ proposedRoute: AppRoute) {
        let route = canonical(proposedRoute)
        if route == .quickToggles && !allowsQuickToggles { return }
        if let root = route.workspaceRoot {
            state.currentRoute = route
            state.returnRoute = route
            state.setLastRoute(route, for: root)
        } else {
            if let currentRoot = state.currentRoute.workspaceRoot {
                state.returnRoute = state.currentRoute
                state.setLastRoute(state.currentRoute, for: currentRoot)
            }
            state.currentRoute = route
        }
        persist()
    }

    func selectRoot(_ root: WorkspaceRoot) {
        dispatch(.selectRoot(root))
    }

    /// Shared activation seam for flat, radial, spatial, Finder, intent, and
    /// gesture sources. Commands are returned to the platform host; routes are
    /// reduced and persisted here.
    @discardableResult
    func activate(_ target: AppNavigationTarget) -> AppCommand? {
        switch target {
        case .workspace(let root):
            selectRoot(root)
            return nil
        case .route(let route):
            select(route)
            return nil
        case .command(.selectRoute(let route)):
            select(route)
            return nil
        case .command(let command):
            return command
        }
    }

    func isPinned(_ route: AppRoute) -> Bool {
        state.pinnedRouteIDs.contains(canonical(route).stableID)
    }

    func lastRoute(for root: WorkspaceRoot) -> AppRoute {
        canonical(state.lastRoute(for: root) ?? root.defaultRoute)
    }

    func canonical(_ route: AppRoute) -> AppRoute {
        // The Mixed-reality gate is a user preference rather than a
        // process-constant platform fact, so it is read live on every
        // canonicalization — toggling Settings reroutes stale destinations
        // without a relaunch.
        Self.canonical(
            route,
            profile: profile,
            allowsCustomScenes: allowsCustomScenes,
            includesMixedRealityScenes: MixedRealitySceneCatalogSettings.includesScenes
        )
    }

    private func persist() {
        guard let data = try? encoder.encode(state) else { return }
        defaults.set(data, forKey: Self.snapshotKey)
    }

    private static func canonicalized(
        _ decoded: NavigationState,
        profile: PlatformProfile,
        allowsCustomScenes: Bool,
        includesMixedRealityScenes: Bool
    ) -> NavigationState {
        var result = decoded
        result.version = NavigationState.currentVersion
        result.currentRoute = canonical(
            decoded.currentRoute,
            profile: profile,
            allowsCustomScenes: allowsCustomScenes,
            includesMixedRealityScenes: includesMixedRealityScenes
        )
        result.returnRoute = decoded.returnRoute.map {
            canonical(
                $0,
                profile: profile,
                allowsCustomScenes: allowsCustomScenes,
                includesMixedRealityScenes: includesMixedRealityScenes
            )
        }
        result.lastRouteByWorkspace = Dictionary(uniqueKeysWithValues: WorkspaceRoot.allCases.map { root in
            let route = decoded.lastRoute(for: root) ?? root.defaultRoute
            return (root.rawValue, canonical(
                route,
                profile: profile,
                allowsCustomScenes: allowsCustomScenes,
                includesMixedRealityScenes: includesMixedRealityScenes
            ))
        })
        var seen = Set<String>()
        result.pinnedRouteIDs = decoded.pinnedRouteIDs.compactMap { id in
            guard let route = AppRoute.route(withStableID: id) else { return nil }
            let canonicalID = canonical(
                route,
                profile: profile,
                allowsCustomScenes: allowsCustomScenes,
                includesMixedRealityScenes: includesMixedRealityScenes
            ).stableID
            return seen.insert(canonicalID).inserted ? canonicalID : nil
        }
        return result
    }

    private static func canonical(
        _ route: AppRoute,
        profile: PlatformProfile,
        allowsCustomScenes: Bool,
        includesMixedRealityScenes: Bool
    ) -> AppRoute {
        switch route {
        case .explore(.customScenes) where !allowsCustomScenes:
            return .explore(.jumpingOff)
        // A persisted Mixed destination outlives the Settings opt-in; fall
        // back to the explore root so a hidden section is never restored.
        case .explore(.mixed) where !includesMixedRealityScenes:
            return .explore(.jumpingOff)
        case .shape(.parameters):
            return .input(.parameters)
        case .shape(.hands) where !profile.supports(.handTracking):
            return .shape(.formula)
        case .shape(.performance):
            return .quality(.tuning)
        case .look(.reactive):
            return .input(.reactive)
        // Surface Effects and Color Cycling are sections of the Effects page.
        case .look(.surface), .look(.colorCycling):
            return .look(.atmosphere)
        case .input(let section):
            let canonical = section.canonical
            if [.songs, .playlists, .albums].contains(canonical),
               !profile.supports(.musicLibraryBrowsing) {
                return .input(.playback)
            }
            return .input(canonical)
        case .gestures where !profile.supports(.gestureEditing):
            return .settings(.display)
        case .settings(.gestures):
            return profile.supports(.gestureEditing) ? .gestures : .settings(.display)
        default:
            return route
        }
    }
}
