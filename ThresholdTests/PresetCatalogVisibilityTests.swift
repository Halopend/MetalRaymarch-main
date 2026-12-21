import Foundation
import Testing
@testable import Threshold

@Suite("Preset catalog platform visibility")
struct PresetCatalogVisibilityTests {
    private let environmentID = UUID(uuidString: "10000000-0000-0000-0000-000000000001")!
    private let ordinaryID = UUID(uuidString: "10000000-0000-0000-0000-000000000002")!
    private let userEnvironmentID = UUID(uuidString: "10000000-0000-0000-0000-000000000003")!

    @Test("Vision Pro catalogs exclude screen-only tagged scenes")
    func screenOnlyScenesAreExcludedFromVisionCatalog() {
        var screenOnly = makePreset(id: environmentID, name: "Overwhelming")
        screenOnly.platformVisibility = .flat
        var ordinary = makePreset(id: ordinaryID, name: "Ordinary")
        ordinary.platformVisibility = .all

        let visionResult = PresetManager.filterSceneCatalogPresets(
            [screenOnly, ordinary],
            bundledPresets: [],
            includesScreenOnlyScenes: false
        )
        let screenResult = PresetManager.filterSceneCatalogPresets(
            [screenOnly, ordinary],
            bundledPresets: [],
            includesScreenOnlyScenes: true
        )

        #expect(visionResult.map(\.id) == [ordinaryID])
        #expect(screenResult.map(\.id) == [environmentID, ordinaryID])
    }

    @Test("A seeded copy resurfaces when its bundled source is marked for Vision Pro")
    func seededCopyFollowsLoosenedBundledClassification() {
        // Installs seeded the preset while the bundled file was restricted, and
        // the seed marker prevents a re-write, so only the bundled file's
        // CURRENT classification can unlock an untouched copy.
        var bundledNowMarked = makePreset(id: environmentID, name: "CLOWNING AROUND")
        bundledNowMarked.platformVisibility = .all
        var staleSeededCopy = bundledNowMarked // A seeded copy keeps the file's dates.
        staleSeededCopy.platformVisibility = .flat
        var ordinary = makePreset(id: ordinaryID, name: "Ordinary")
        ordinary.platformVisibility = .all

        let visionResult = PresetManager.filterSceneCatalogPresets(
            [staleSeededCopy, ordinary],
            bundledPresets: [bundledNowMarked],
            includesScreenOnlyScenes: false
        )

        #expect(visionResult.map(\.id) == [environmentID, ordinaryID])
    }

    @Test("Vision Pro offers only marked scenes, built in or personal")
    func visionCatalogIsOptIn() {
        var marked = makePreset(id: environmentID, name: "Marked")
        marked.platformVisibility = .all
        let unmarked = makePreset(id: ordinaryID, name: "Unmarked")
        let personal = makePreset(id: userEnvironmentID, name: "Personal")
        var markedPersonal = makePreset(id: UUID(), name: "Marked personal")
        markedPersonal.platformVisibility = .all
        let scenes = [marked, unmarked, personal, markedPersonal]

        let vision = PresetManager.filterSceneCatalogPresets(
            scenes, bundledPresets: [marked, unmarked],
            includesScreenOnlyScenes: false)
        let phone = PresetManager.filterSceneCatalogPresets(
            scenes, bundledPresets: [marked, unmarked],
            includesScreenOnlyScenes: true)

        #expect(vision.map(\.id) == [environmentID, markedPersonal.id])
        #expect(phone.map(\.id) == scenes.map(\.id))
    }

    @Test("A saved Vision Pro choice on a built-in scene wins; an untouched copy follows the bundle")
    func editedCopyOverridesBundledVisionMark() {
        func visionOffers(_ copy: FractalPreset, bundled: FractalPreset) -> Bool {
            !PresetManager.filterSceneCatalogPresets(
                [copy], bundledPresets: [bundled],
                includesScreenOnlyScenes: false).isEmpty
        }
        let unmarked = makePreset(id: environmentID, name: "Scene")
        var marked = unmarked
        marked.platformVisibility = .all
        var optedOut = unmarked
        optedOut.platformVisibility = .flat

        // Same `updatedAt` as the bundled file: seeded, never saved here.
        #expect(!visionOffers(marked, bundled: unmarked))
        #expect(visionOffers(optedOut, bundled: marked))
        #expect(visionOffers(unmarked, bundled: marked))

        for index in [0, 1, 2] {
            var copy = [marked, optedOut, unmarked][index]
            copy.updatedAt = unmarked.updatedAt.addingTimeInterval(60)
            // An edit that never touched the choice keeps following the bundle.
            #expect(visionOffers(copy, bundled: unmarked) == (index == 0))
            #expect(visionOffers(copy, bundled: marked) == (index != 1))
        }
    }

    @Test("The Vision Pro mark round-trips, and files without it stay undecided")
    func visionMarkRoundTrips() throws {
        var preset = makePreset(id: environmentID, name: "Scene")
        let undecided = try JSONEncoder().encode(preset)
        #expect(try JSONDecoder().decode(FractalPreset.self, from: undecided).platformVisibility == nil)

        preset.platformVisibility = .all
        let data = try JSONEncoder().encode(preset)
        let decoded = try JSONDecoder().decode(FractalPreset.self, from: data)
        let raw = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(decoded.platformVisibility == .all)
        #expect(decoded.tags.isEmpty)
        #expect(raw["platformVisibility"] as? String == "all")
    }

    @Test("Flat-display catalogs hide Mixed-reality scenes until opted in")
    func mixedRealityScenesAreHiddenUntilOptedIn() {
        var bundledMixed = makePreset(id: environmentID, name: "Passthrough float")
        bundledMixed.mixedModeScene = true
        // A user-authored copy whose scene file itself carries the Mixed mark.
        var userMixed = makePreset(id: userEnvironmentID, name: "User mixed")
        userMixed.mixedModeScene = true
        let ordinary = makePreset(id: ordinaryID, name: "Ordinary")

        let gatedResult = PresetManager.filterSceneCatalogPresets(
            [bundledMixed, userMixed, ordinary],
            bundledPresets: [bundledMixed],
            includesMixedRealityScenes: false
        )
        let optedInResult = PresetManager.filterSceneCatalogPresets(
            [bundledMixed, userMixed, ordinary],
            bundledPresets: [bundledMixed],
            includesMixedRealityScenes: true
        )

        #expect(gatedResult.map(\.id) == [ordinaryID])
        #expect(optedInResult.map(\.id) == [environmentID, userEnvironmentID, ordinaryID])
    }

    @Test("A stored copy seeded before its bundled source was marked Mixed is still classified")
    func seededMixedCopyIsClassifiedByBundledProvenance() {
        var bundledMixed = makePreset(id: environmentID, name: "Passthrough")
        bundledMixed.mixedModeScene = true
        var storedCopy = bundledMixed
        storedCopy.mixedModeScene = nil
        let ordinary = makePreset(id: ordinaryID, name: "Ordinary")

        let result = PresetManager.filterSceneCatalogPresets(
            [storedCopy, ordinary],
            bundledPresets: [bundledMixed],
            includesMixedRealityScenes: false
        )

        #expect(result.map(\.id) == [ordinaryID])
    }

    private func makePreset(id: UUID, name: String) -> FractalPreset {
        FractalPreset(id: id, name: name)
    }
}
