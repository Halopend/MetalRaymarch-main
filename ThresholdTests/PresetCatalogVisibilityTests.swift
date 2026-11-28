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
        let ordinary = makePreset(id: ordinaryID, name: "Ordinary")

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

    @Test("Mac-only bundled identities stay hidden from non-Mac catalogs")
    func macOnlyBundledScenesAreExcludedFromNonMacCatalogs() {
        var bundledMacOnly = makePreset(id: environmentID, name: "Mountain")
        bundledMacOnly.platformVisibility = .mac
        // Simulate a copy seeded before the bundled scene gained its tag.
        let previouslySeededCopy = makePreset(id: environmentID, name: "Mountain")
        let ordinary = makePreset(id: ordinaryID, name: "Ordinary")

        let nonMacResult = PresetManager.filterSceneCatalogPresets(
            [previouslySeededCopy, ordinary],
            bundledPresets: [bundledMacOnly],
            includesScreenOnlyScenes: true,
            includesMacOnlyScenes: false
        )
        let macResult = PresetManager.filterSceneCatalogPresets(
            [previouslySeededCopy, ordinary],
            bundledPresets: [bundledMacOnly],
            includesScreenOnlyScenes: true,
            includesMacOnlyScenes: true
        )

        #expect(nonMacResult.map(\.id) == [ordinaryID])
        #expect(macResult.map(\.id) == [environmentID, ordinaryID])
    }

    @Test("A seeded copy resurfaces when its bundled source drops Mac-only")
    func seededCopyFollowsLoosenedBundledClassification() {
        // CLOWNING AROUND scenario: installs seeded the preset back when the
        // bundled file carried the Mac-only tag. The seeded copy re-encoded the
        // explicit `.mac` classification into its own field (the encoder
        // re-emits the legacy tag) and the seed marker prevents a re-write, so
        // only the bundled file's CURRENT classification can unlock it again.
        var bundledNowUnrestricted = makePreset(id: environmentID, name: "CLOWNING AROUND")
        bundledNowUnrestricted.platformVisibility = nil
        var staleSeededCopy = makePreset(id: environmentID, name: "CLOWNING AROUND")
        staleSeededCopy.platformVisibility = .mac
        let ordinary = makePreset(id: ordinaryID, name: "Ordinary")

        let visionResult = PresetManager.filterSceneCatalogPresets(
            [staleSeededCopy, ordinary],
            bundledPresets: [bundledNowUnrestricted],
            includesScreenOnlyScenes: false,
            includesMacOnlyScenes: false
        )

        #expect(visionResult.map(\.id) == [environmentID, ordinaryID])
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
