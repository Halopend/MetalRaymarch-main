//
//  NavigationDestinations.swift
//  MetalProject
//
//  Shared navigation destinations and presentation-state enums.
//

import SwiftUI

enum ExploreRailSection: String, CaseIterable, Codable, Hashable, Sendable {
    case jumpingOff = "Jumping Off"
    case musicReactive = "Music Reactive"
    case animated = "Animated"
    case mixed = "Mixed"
    case customScenes = "Custom Scenes"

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

enum ShapeRailSection: String, CaseIterable, Codable, Hashable, Sendable {
    /// Legacy decode-only value. Parameters now live under the Input workspace.
    case parameters = "Parameters"
    /// The fractal formula (distance estimator) picker.
    case formula = "Formula"
    case primitives = "Primitives"
    /// The open scene's formula, one step at a time.
    case steps = "Step by Step"
    case hands = "Hands"
    case space = "Space"
    case transformations = "Transform"
    case bounding = "Bounding"
    case encyclopedia = "Encyclopedia"
    /// Legacy decode-only value. Current presentation enumeration is authored
    /// below and never exposes it; NavigationStore redirects it to Quality.
    case performance = "Performance"

    /// Display order. The Encyclopedia leads the Shape list; opening the
    /// Shape workspace still lands on Formula (`WorkspaceRoot.defaultRoute`).
    static let allCases: [ShapeRailSection] = [
        .encyclopedia, .formula, .primitives, .steps, .transformations, .space, .hands, .bounding,
    ]

    var icon: String {
        switch self {
        case .parameters: return "slider.horizontal.3"
        case .formula: return "function"
        case .primitives: return "cube.transparent"
        case .steps: return "forward.frame"
        case .hands: return "hand.raised.fingers.spread"
        case .space: return "rotate.3d"
        case .transformations: return "square.stack.3d.up"
        case .bounding: return "circle.dashed"
        case .encyclopedia: return "books.vertical"
        case .performance: return "speedometer"
        }
    }

    /// Preserve the saved route name while making the remaining page contents
    /// (platform, zoom, and orientation) easier to recognize.
    var title: String {
        switch self {
        case .space: String(localized: "View")
        case .encyclopedia: String(localized: "Encyclopedia", table: "Learning")
        // The raw value is the saved route name and the catalog key.
        default: rawValue.localizedDisplay
        }
    }
}

enum PerformanceRailSection: String, CaseIterable, Codable, Hashable, Sendable {
    /// Iteration and ray-step budget, and resolution.
    case tuning = "Tuning"
    /// Cone marching and the other march speedups.
    case advanced = "Advanced"
    /// The live performance dashboard.
    case metrics = "Metrics"

    var icon: String {
        switch self {
        case .tuning: return "slider.horizontal.3"
        case .advanced: return AppIcons.boltFill
        case .metrics: return "waveform.path.ecg"
        }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let value = try container.decode(String.self)
        switch value {
        case Self.tuning.rawValue, "Overview":
            self = .tuning
        case Self.advanced.rawValue:
            self = .advanced
        case Self.metrics.rawValue:
            self = .metrics
        default:
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Unknown Quality section: \(value)"
            )
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

enum VisualizationsRailSection: String, CaseIterable, Codable, Hashable, Sendable {
    case color = "Color"
    /// Lighting finish and colour grade; was a segmented panel inside Color.
    case lighting = "Lighting"
    case mapping = "Mapping"
    case grading = "Grading"
    case motion = "Cycling"
    // The pages under Effects. Raw values are stored navigation state, so
    // they keep their original names.
    /// Surface effects and custom atmospheres: the shaders written in Metal.
    case surface = "Surface Effects"
    /// The scene's spotlight and sun.
    case lights = "Lights"
    /// Fog, glow and bloom.
    case atmosphere = "Atmosphere"
    case colorCycling = "Color Cycling"
    case transition = "Transition"
    /// Legacy decode-only value. NavigationStore redirects it to Input.
    case reactive = "Reactive"

    static let allCases: [VisualizationsRailSection] = [
        .color, .lighting, .mapping, .surface, .lights, .atmosphere, .colorCycling,
        .grading, .motion, .transition,
    ]

    /// The pages under Style › Effects, in display order.
    static let effectsPages: [VisualizationsRailSection] = [
        .surface, .lights, .atmosphere, .colorCycling,
    ]

    static var effectsTitle: String { String(localized: "Effects") }

    /// The section this page sits under when it is a sub-page.
    var parentTitle: String? {
        if Self.effectsPages.contains(self) { return Self.effectsTitle }
        return self == .lighting ? Self.color.title : nil
    }

    /// A safe destination when opening the top-level Look workspace. Older
    /// installs can still have the removed `reactive` section in AppStorage;
    /// that legacy route belongs to Input now and must not make the Look button
    /// appear to open Music.
    var lookWorkspaceDestination: VisualizationsRailSection {
        Self.allCases.contains(self) ? self : .color
    }

    var title: String {
        switch self {
        case .grading:
            // Keep the raw value "Grading" stable for existing @AppStorage
            // navigation state while presenting the broader scene-control home.
            return String(localized: "Post Processing")
        case .reactive:
            return String(localized: "Audio Reactive")
        case .motion:
            return String(localized: "Motion")
        case .surface:
            return String(localized: "Shaders")
        default:
            return rawValue.localizedDisplay
        }
    }

    var icon: String {
        switch self {
        case .color: return "paintpalette.fill"
        case .lighting: return "sun.max.fill"
        case .colorCycling: return "circle.hexagongrid"
        case .mapping: return "target"
        case .grading: return "camera.filters"
        case .motion: return "sparkles"
        case .surface: return "circle.lefthalf.filled"
        case .lights: return "lightbulb"
        case .atmosphere: return "cloud.fog.fill"
        case .transition: return "timer"
        case .reactive: return "waveform.path.ecg"
        }
    }
}

enum MusicRailSection: String, CaseIterable, Codable, Hashable, Sendable {
    case parameters = "Parameters"
    case playback = "Playback"
    case reactive = "Reactive"
    // Legacy persisted routes. Mappings and presets now live on the combined
    // Reactivity page, but the raw values must remain decodable from AppStorage.
    case mappings = "Mappings"
    case presets = "Presets"
    case songs = "Songs"
    case playlists = "Playlists"
    case albums = "Albums"

    // Songs, playlists, and albums remain valid library subroutes launched
    // from Sources, but they are not peer destinations in the Input menu.
    static let allCases: [MusicRailSection] = [
        .parameters, .reactive, .playback, .songs, .playlists, .albums,
    ]

    static let visibleCases: [MusicRailSection] = [
        .parameters, .reactive, .playback,
    ]

    var title: String {
        switch self {
        case .parameters:
            return rawValue.localizedDisplay
        case .playback:
            return String(localized: "Sources")
        case .reactive:
            return String(localized: "Reactivity")
        case .mappings, .presets, .songs, .playlists, .albums:
            return rawValue.localizedDisplay
        }
    }

    var icon: String {
        switch self {
        case .parameters:
            return "slider.horizontal.3"
        case .playback:
            return "waveform.circle.fill"
        case .reactive:  return "waveform.path.ecg"
        case .mappings:  return "point.3.connected.trianglepath.dotted"
        case .presets:   return "square.stack.3d.up"
        case .songs:     return "music.note"
        case .playlists: return "music.note.list"
        case .albums:    return "square.stack"
        }
    }

    static func availableCases(for _: PlatformProfile) -> [MusicRailSection] {
        visibleCases
    }

    /// Resolves old split-page routes to their single current destination.
    var canonical: MusicRailSection {
        switch self {
        case .mappings, .presets:
            return .reactive
        case .parameters, .playback, .reactive, .songs, .playlists, .albums:
            return self
        }
    }

}

/// How a scene is contained in the room. This is the concept that
/// distinguishes an intentionally *unbounded* Mixed scene from a bounded one:
///
///  - `.bounded`      — a bounding shape holds the fractal. The safe default:
///                      big/overwhelming fractals stay pre-gated behind a shape.
///  - `.space`        — an authored room-sized box holds the fractal in world
///                      space without depending on a scanned environment.
///  - `.free`         — no containment; the fractal fills the space unbounded.
///
/// Derived from the underlying enable flags (all scene-persisted), so it needs
/// no separate saved field — a scene records its mode simply by saving its
/// Bounding Shape / Bound to Space toggles.
enum MixedContainment: String, CaseIterable, Identifiable {
    case bounded = "Shape"
    case space = "Room"
    case free = "Open"
    /// Derived, read-only override state: multiple containment systems are on
    /// at once. Only reachable by flipping the individual side/quick toggles
    /// (the top-bar picker is mutually exclusive); tapping it in the picker is a
    /// no-op. Pick Shape/Room/Open to snap back to a
    /// single mode.
    case custom = "Custom"

    var id: String { rawValue }

    var help: String {
        switch self {
        case .bounded:
            return String(localized: "Clip the fractal to a chosen shape to give it a clear outer edge.")
        case .space:
            return String(localized: "Fit the fractal to your scanned room. Fallback dimensions apply until room tracking is ready.")
        case .free:
            return String(localized: "No outer limit. The fractal can fill outward freely.")
        case .custom:
            return String(localized: "More than one bound is active. Choose a setup above to return to one clear boundary.")
        }
    }

    /// The Bounding-tab card this picker segment selects: picking a segment
    /// promotes that card to the top of the tab (the top card follows the
    /// containment selection). Free selects no card; Custom is derived and
    /// never picked directly, so it selects none either.
    var sectionFocus: ContainmentSection? {
        switch self {
        case .bounded: return .shape
        case .space: return .space
        case .free, .custom: return nil
        }
    }
}
/// Inner tabs of the Settings panel. Drives the segmented picker in
/// `ContentView.settingsTabContent` and the corresponding switch dispatch.
enum SettingsSubTab: String, CaseIterable, Identifiable, Codable, Hashable, Sendable {
    case display   = "Display"
    case gestures  = "Gestures"
    case sharing   = "Sharing"
    case export    = "Export"
    case advanced  = "Advanced"

    var id: String { rawValue }

    static var visibleCases: [SettingsSubTab] {
        [.display, .sharing, .export, .advanced]
    }

    var icon: String {
        switch self {
        case .display:   return "rectangle.on.rectangle.angled"
        case .gestures:  return "hand.draw"
        case .sharing:   return "person.2.wave.2"
        case .export:    return "square.and.arrow.up"
        case .advanced:  return "wrench.and.screwdriver"
        }
    }

}

// RendererModeOption was removed with the Renderer Mode picker: the product
// renders with a single fragment path on every platform, so there is no
// renderer "mode" left to pick. The old 8×8 compute opt-in (tileSize == 8)
// was a Vision Pro-only experimental path whose controls were inert
// everywhere else; tileSize is now pinned to 0 (fragment).

enum QualityGoalPreference: Int, CaseIterable {
    case simplified = 0
    case advanced = 1

    var displayName: String {
        switch self {
        case .simplified: return String(localized: "Simplified")
        case .advanced: return String(localized: "Advanced")
        }
    }
}
