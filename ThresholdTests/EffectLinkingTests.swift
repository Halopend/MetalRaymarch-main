import Foundation
import Testing
@testable import Threshold

/// A `.thresh` scene follows what this device manages (it opens with the
/// current version of each formula and effect); a `.threshx` scene keeps its
/// own copies. Reference files themselves are covered by ManagedSceneTests.
@MainActor
@Suite("Linked and embedded scenes", .serialized)
struct EffectLinkingTests {
    private func parameter(_ index: Int, _ name: String, _ value: Float) -> FormulaParamDescriptor {
        FormulaParamDescriptor(index: index, name: name, default: value, min: 0, max: 100, step: 1)
    }

    /// An earlier and a later version of one effect: the later one swaps the
    /// two controls' slots and adds a third.
    private func versions(of base: EmbeddedFormula) -> (old: EmbeddedFormula, latest: EmbeddedFormula) {
        var old = base
        old.metalSource += "\n// earlier"
        old.params = [parameter(0, "B", 1), parameter(1, "A", 2)]
        old.presets = nil
        var latest = base
        latest.params = [parameter(0, "A", 2), parameter(1, "B", 1), parameter(2, "C", 7)]
        latest.presets = nil
        return (old, latest)
    }

    @Test func linkedSceneOpensWithTheLatestVersionAndKeepsValuesByName() throws {
        let surface = versions(of: BundledSurfaceEffects.metallic)
        let atmosphere = versions(of: BundledAtmosphereEffects.depthTint)
        let filter = versions(of: BundledFilterEffects.kaleidoscope)
        let catalog = EffectCatalog([surface.latest, atmosphere.latest, filter.latest])

        var config = SurfaceEffectConfig(effect: surface.old, parameterValues: [10, 20], useSceneColors: false)
        config.atmosphere = atmosphere.old
        config.atmosphereValues = [30]
        var settings = CustomFilterSettings(effect: filter.old)
        settings.setValue(50, at: 0)
        settings.setValue(60, at: 1)
        var scene = FractalPreset(name: "Linked")
        scene.surfaceEffect = config
        scene.postFilterLayers = [PostFilterLayer(filter: .custom(settings)),
                                  PostFilterLayer(filter: .edgeDetection(EdgeDetectionEffect()))]
        var state = SceneState()
        state.display.surfaceEffect = config
        state.lighting.filterLayers = scene.postFilterLayers ?? []
        scene.sceneState = state

        let opened = scene.resolved(in: catalog).scene
        for linked in [opened.surfaceEffect, opened.sceneState?.display.surfaceEffect] {
            let linked = try #require(linked)
            #expect(linked.effect?.isSameVersion(as: surface.latest) == true)
            #expect(linked.value(at: 0) == 20)   // A
            #expect(linked.value(at: 1) == 10)   // B
            #expect(linked.value(at: 2) == 7)    // C is new: its default
            #expect(!linked.useSceneColors)
            #expect(linked.atmosphere?.isSameVersion(as: atmosphere.latest) == true)
            #expect(linked.atmosphereValue(at: 0) == 2)    // A was never set: the old default
            #expect(linked.atmosphereValue(at: 1) == 30)   // B
        }
        for layers in [opened.postFilterLayers, opened.sceneState?.lighting.filterLayers] {
            let layers = try #require(layers)
            let custom = try #require(layers.first?.custom)
            #expect(custom.effect.isSameVersion(as: filter.latest))
            #expect(custom.value(at: 0) == 60)
            #expect(custom.value(at: 1) == 50)
            #expect(custom.value(at: 2) == 7)
            #expect(layers.last?.kind == .edgeDetection)
        }
        // Opening it again changes nothing more.
        #expect(opened.resolved(in: catalog).scene.surfaceEffect == opened.surfaceEffect)
    }

    @Test func embeddedSceneKeepsItsOwnCopies() {
        let surface = versions(of: BundledSurfaceEffects.metallic)
        var scene = FractalPreset(name: "Embedded")
        scene.surfaceEffect = SurfaceEffectConfig(effect: surface.old, parameterValues: [10, 20], useSceneColors: true)
        scene.embedsEffects = true
        let opened = scene.resolved(in: EffectCatalog([surface.latest])).scene
        #expect(opened.surfaceEffect?.effect?.isSameVersion(as: surface.old) == true)
        #expect(opened.surfaceEffect?.parameterValues == [10, 20])
    }

    /// Embedding a linked scene freezes what it shows, not the older copy
    /// its file may still hold.
    @Test func embeddingALinkedSceneKeepsTheVersionItShows() {
        let surface = versions(of: BundledSurfaceEffects.metallic)
        var scene = FractalPreset(name: "To embed")
        scene.surfaceEffect = SurfaceEffectConfig(effect: surface.old, parameterValues: [10, 20], useSceneColors: true)
        let embedded = scene.embeddingEffects(from: EffectCatalog([surface.latest]))
        #expect(embedded.embedsEffects)
        #expect(embedded.surfaceEffect?.effect?.isSameVersion(as: surface.latest) == true)
        #expect(embedded.surfaceEffect?.value(at: 0) == 20)
        // Once embedded it no longer follows the catalog.
        var newer = surface.latest
        newer.metalSource += "\n// newer still"
        #expect(embedded.resolved(in: EffectCatalog([newer])).scene.surfaceEffect?.effect?.isSameVersion(as: surface.latest) == true)
    }

    @Test func catalogKnowsAVersionByItsSourceControlsAndPresets() {
        let metallic = BundledSurfaceEffects.metallic
        let catalog = EffectCatalog.current(library: [])
        #expect(catalog.newerVersion(of: metallic) == nil)
        var edited = metallic
        edited.metalSource += "\n// mine"
        #expect(catalog.newerVersion(of: edited)?.sourceHash == metallic.sourceHash)
        var fewerPresets = metallic
        fewerPresets.presets = nil
        #expect(catalog.newerVersion(of: fewerPresets) != nil)
        // An effect this device does not have stays as the scene carries it.
        var unknown = metallic
        unknown.id = "someone.else.surface"
        #expect(catalog.newerVersion(of: unknown) == nil)
        // The same id as another kind is another effect.
        var asFilter = edited
        asFilter.kind = .filter
        #expect(catalog.newerVersion(of: asFilter) == nil)
        // Built-in effects come before the library's.
        var shadow = metallic
        shadow.metalSource += "\n// library copy"
        #expect(EffectCatalog.current(library: [shadow]).newerVersion(of: shadow)?.sourceHash == metallic.sourceHash)
        // A formula follows its managed version like any effect.
        var fractal = edited
        fractal.kind = .fractal
        var other = fractal
        other.metalSource += "\n// other"
        #expect(EffectCatalog([fractal]).newerVersion(of: other)?.sourceHash == fractal.sourceHash)
        // A reference or a stand-in is never what a catalog manages.
        #expect(EffectCatalog([EmbeddedFormula(reference: fractal.asReference)]).managed(.fractal, id: fractal.id) == nil)
    }

    @Test func theExtensionSaysWhetherASceneIsSelfContained() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        typealias Store = SceneDocumentStore<FractalPreset>
        var scene = FractalPreset(name: "Kind \(UUID().uuidString.prefix(6))")
        let linkedURL = try Store.write(scene, root: root)
        #expect(linkedURL.pathExtension == "thresh")
        let store = Store()
        #expect(try !store.decode(from: linkedURL).fileIsSelfContained)

        // Stored as self-contained it is written as .threshx, and no .thresh
        // is left behind.
        store.cache[linkedURL] = CachedLibraryFile(signature: .init(fileSize: nil, modificationDate: nil), record: scene)
        scene.embedsEffects = true
        scene = scene.storedForm(in: EffectCatalog())
        #expect(scene.fileIsSelfContained)
        #expect(store.save(scene, root: root))
        await store.waitForPendingOperations()
        let embeddedURL = linkedURL.deletingPathExtension().appendingPathExtension("threshx")
        #expect(FileManager.default.fileExists(atPath: embeddedURL.path))
        #expect(!FileManager.default.fileExists(atPath: linkedURL.path))
        let reread = try store.decode(from: embeddedURL)
        #expect(reread.fileIsSelfContained)
        #expect(reread.embedsEffects)

        // The extension wins over what the file says inside.
        let renamed = embeddedURL.deletingPathExtension().appendingPathExtension("thresh")
        try FileManager.default.moveItem(at: embeddedURL, to: renamed)
        #expect(try !store.decode(from: renamed).fileIsSelfContained)

        #expect(Store.export(scene)?.pathExtension == "threshx")
        scene.embedsEffects = false
        #expect(Store.export(scene.storedForm(in: EffectCatalog()))?.pathExtension == "thresh")

        // The user's choice travels inside the scene; where the file came
        // from travels only in the app's own snapshots.
        scene.embedsEffects = true
        scene.fileIsSelfContained = true
        let plain = try JSONDecoder().decode(FractalPreset.self, from: JSONEncoder().encode(scene))
        #expect(plain.embedsEffects)
        #expect(!plain.fileIsSelfContained)
        let snapshots = JSONEncoder()
        snapshots.userInfo[.sceneSnapshot] = true
        #expect(try JSONDecoder().decode(FractalPreset.self, from: snapshots.encode(scene)).fileIsSelfContained)
        #expect(FractalPreset(name: "Edit").carryingMetadata(from: scene).embedsEffects)
        #expect(FractalPreset(name: "Edit").carryingMetadata(from: scene).fileIsSelfContained)
    }
}
