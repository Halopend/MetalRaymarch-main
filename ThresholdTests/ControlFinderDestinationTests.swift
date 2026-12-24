import Testing
@testable import Threshold

@Suite("Control Finder destination catalog")
struct ControlFinderDestinationTests {
    @Test("Opening Look replaces a removed saved section with Color")
    func staleLookSectionFallsBackToColor() {
        #expect(VisualizationsRailSection.reactive.lookWorkspaceDestination == .color)
        #expect(VisualizationsRailSection.mapping.lookWorkspaceDestination == .mapping)
        #expect(VisualizationsRailSection.allCases.allSatisfy {
            $0.lookWorkspaceDestination == $0
        })
    }

    @Test("Catalog IDs are unique and every destination is routable")
    func uniqueRoutableDestinations() {
        let catalog = ControlFinderDestination.catalog
        #expect(catalog.count >= 27)
        #expect(Set(catalog.map(\.id)).count == catalog.count)
        #expect(catalog.allSatisfy { !$0.title.isEmpty && !$0.path.isEmpty && !$0.description.isEmpty })
        #expect(catalog.allSatisfy { !$0.target.stableID.isEmpty })
    }

    @Test("Catalog covers every current navigation section")
    func routeCoverage() {
        var explore = Set<String>()
        var shape = Set<String>()
        var visualizations = Set<String>()
        var performance = Set<String>()
        var music = Set<String>()
        var settings = Set<String>()
        var utilities = Set<String>()
        var hasAnimationEditor = false

        for destination in ControlFinderDestination.catalog {
            switch destination.target {
            case .route(.explore(let section)): explore.insert(section.rawValue)
            case .route(.shape(let section)): shape.insert(section.rawValue)
            case .route(.look(let section)): visualizations.insert(section.rawValue)
            case .route(.quality(let section)): performance.insert(section.rawValue)
            case .route(.input(let section)): music.insert(section.rawValue)
            case .route(.settings(let section)): settings.insert(section.rawValue)
            case .route(.gestures): utilities.insert("gestures")
            case .route(.quickToggles): utilities.insert("quickToggles")
            case .command(.openAnimationEditor): hasAnimationEditor = true
            case .workspace, .route, .command: break
            }
        }

        #expect(explore.isEmpty)
        #expect(shape == Set(ShapeRailSection.allCases.map(\.rawValue)))
        #expect(visualizations == Set(VisualizationsRailSection.allCases.map(\.rawValue)))
        #expect(performance == Set(PerformanceRailSection.allCases.map(\.rawValue)))
        #expect(music == Set(MusicRailSection.allCases.map(\.rawValue)))
        #expect(settings == Set(SettingsSubTab.visibleCases.map(\.rawValue)))
        #expect(utilities == ["gestures", "quickToggles"])
        #expect(hasAnimationEditor)
    }

    // Serialize changes to the shared Mixed preference with NavigationStoreTests.
    @MainActor
    @Test("Platform filtering hides unsupported routes")
    func platformFiltering() {
        // The Mixed-reality gate is a live user preference stored in the
        // standard defaults domain; pin and restore it around the assertions.
        let mixedKey = MixedRealitySceneCatalogSettings.defaultsKey
        let originalMixedSetting = UserDefaults.standard.bool(forKey: mixedKey)
        defer { UserDefaults.standard.set(originalMixedSetting, forKey: mixedKey) }

        // Folder browsing is runtime data, not a static finder destination;
        // other platform capabilities still produce the expected ordering.
        UserDefaults.standard.set(false, forKey: mixedKey)
        let mac = ControlFinderDestination.results(matching: "", on: .macOS)
        let iPad = ControlFinderDestination.results(matching: "", on: .iPadOS)
        let vision = ControlFinderDestination.results(matching: "", on: .visionOS)

        #expect(mac.count < iPad.count)
        #expect(iPad.count < vision.count)

        #expect(!mac.contains { $0.id == "input.Songs" })
        #expect(iPad.contains { $0.id == "input.Songs" })
        #expect(!iPad.contains { $0.id == "shape.Hands" })
        #expect(vision.contains { $0.id == "shape.Hands" })
        // The setting no longer changes static navigation results.
        UserDefaults.standard.set(true, forKey: mixedKey)
        let macOptedIn = ControlFinderDestination.results(matching: "", on: .macOS)
        let iPadOptedIn = ControlFinderDestination.results(matching: "", on: .iPadOS)
        #expect(macOptedIn.count == mac.count)
        #expect(iPadOptedIn.count == iPad.count)
    }

    @Test("Lighting controls open Style › Colour › Lighting while image filters stay in Post Processing")
    func lightingControlRoutes() throws {
        let lighting = [
            ControlCatalog.colorSchemeContrast, ControlCatalog.colorSchemeGamma, ControlCatalog.colorSchemeCurve,
            ControlCatalog.saturation, ControlCatalog.colorSchemeVibrance, ControlCatalog.colorSchemeShadows,
            ControlCatalog.colorSchemeHighlights, ControlCatalog.lightingSoftness, ControlCatalog.cellShadingLevels,
            ControlCatalog.aoStrength, ControlCatalog.tonemapStrength, ControlCatalog.vignetteStrength
        ]
        for spec in lighting {
            let result = try #require(ControlFinderDestination.catalog.first { $0.id == "control.\(spec.id)" })
            #expect(result.target == .route(.look(.lighting)))
        }
        for term in ["lighting", "contrast", "midtone curve", "ambient occlusion"] {
            let results = ControlFinderDestination.results(matching: term, on: .macOS)
            #expect(results.first?.target == .route(.look(.lighting)))
            #expect(!results.contains { $0.target == .route(.look(.grading)) })
        }
        for term in ["edge detection", "convolution"] {
            let results = ControlFinderDestination.results(matching: term, on: .iPadOS)
            #expect(results.first?.target == .route(.look(.grading)))
        }
    }

    @Test("Touch indicators and mixed scenes are found on the Advanced settings page")
    func movedSettings() {
        for term in ["touch indicators", "mixed scenes"] {
            let results = ControlFinderDestination.results(matching: term, on: .iPadOS)
            #expect(results.contains { $0.target == .route(.settings(.advanced)) })
            #expect(!results.contains { $0.target == .route(.settings(.display)) })
        }
    }

    @Test("Search uses titles, descriptions, paths, and synonyms")
    func keywordSearch() {
        for term in ["infinite zoom", "recursive zoom", "spiral repeat", "scale repeat"] {
            let result = ControlFinderDestination.results(matching: term, on: .macOS).first
            #expect(result?.title == "Infinite Zoom")
            #expect(result?.target == .route(.look(.motion)))
            #expect(result?.pathComponents == ["View", "Motion", "Infinite Zoom"])
        }

        for term in ["shortcut", "quick toggles"] {
            let result = ControlFinderDestination.results(matching: term, on: .macOS).first
            #expect(result?.target == .route(.quickToggles))
            #expect(result?.title == "Shortcut")
            #expect(result?.pathComponents == ["Workflow", "Shortcut"])
        }

        for term in ["simplex", "simplices", "symmetries", "symmetry groups", "schlafli",
                     "group notation", "A3", "S4", "B3", "H3", "tesseract", "24-cell", "hypercube",
                     "8D", "rotation planes"] {
            let results = ControlFinderDestination.results(matching: term, on: .macOS)
            #expect(results.first?.target == .route(.shape(.encyclopedia)))
        }

        for term in ["strafe", "joystick", "trackball", "pitch yaw roll"] {
            let view = ControlFinderDestination.results(matching: term, on: .macOS)
            #expect(view.first?.target == .route(.shape(.space)))
        }

        let fog = ControlFinderDestination.results(matching: "fog", on: .visionOS)
        #expect(fog.contains { $0.target == .route(.look(.atmosphere)) })
        #expect(fog.first { $0.id == "look.Atmosphere" }?.pathComponents == ["Style", "Effects", "Atmosphere"])
        #expect(ControlFinderDestination.catalog.first { $0.id == "control.\(ControlCatalog.fog.id)" }?.pathComponents
                == ["Style", "Effects", "Atmosphere"])
        #expect(ControlFinderDestination.catalog.first { $0.id == "control.\(ControlCatalog.pulseSpeed.id)" }?.target
                == .route(.look(.colorCycling)))

        let metrics = ControlFinderDestination.results(matching: "fps gpu", on: .macOS)
        #expect(metrics.first?.id == "quality.Metrics")

        let colour = ControlFinderDestination.results(matching: "colour", on: .iPadOS)
        #expect(colour.first?.id == "look.Color")

        let edge = ControlFinderDestination.results(matching: "edge outline", on: .macOS)
        #expect(edge.contains { $0.target == .route(.look(.grading)) })

        let custom = ControlFinderDestination.results(matching: "threshfx", on: .macOS)
        #expect(!custom.contains { $0.id.hasPrefix("explore.") })

        let mapping = ControlFinderDestination.results(matching: "audio mapping smoothing", on: .macOS)
        #expect(mapping.first?.id == "input.Reactive")

        let preset = ControlFinderDestination.results(matching: "reactivity preset", on: .macOS)
        #expect(preset.first?.id == "input.Reactive")
    }
}
