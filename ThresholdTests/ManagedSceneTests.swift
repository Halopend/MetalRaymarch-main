import Foundation
import Metal
import Testing
@testable import Threshold

/// A managed scene (`.thresh`) stores references to its formula and effects
/// and no Metal source; a self-contained one (`.threshx`) carries everything.
/// These tests hold the rules for which a save writes, for what opens when a
/// reference cannot be found, and for the scenes and formula files that ship.
@MainActor
@Suite("Managed scenes store references", .serialized, .usesSharedStore)
struct ManagedSceneTests {
    private static let examples = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Threshold/Examples")

    private static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    private static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = .sortedKeys
        return encoder
    }

    /// A real distance estimator under an id of this test's own, read from
    /// a file of the tests so that nothing here depends on which formulas
    /// ship.
    private func fractal(id: String = "test.managed.fractal") throws -> EmbeddedFormula {
        var formula = try EmbeddedFormulaContainer.decode(fromContainerAt:
            URL(fileURLWithPath: #filePath).deletingLastPathComponent()
                .appendingPathComponent("Fixtures/test-distance-estimator.threshfx")).formula
        formula.id = id
        formula.name = "Test Formula"
        return formula
    }

    private func catalog(_ extra: [EmbeddedFormula] = []) -> EffectCatalog {
        EffectCatalog(EffectCatalog.builtIns + extra)
    }

    /// A scene using a formula, a surface effect, an atmosphere and a filter,
    /// each in both copies a scene file keeps.
    private func scene(formula: EmbeddedFormula) -> FractalPreset {
        var config = SurfaceEffectConfig(effect: BundledSurfaceEffects.metallic, parameterValues: [0.25, 0.5],
                                         useSceneColors: false)
        config.atmosphere = BundledAtmosphereEffects.depthTint
        config.atmosphereValues = [0.75]
        var settings = CustomFilterSettings(effect: BundledFilterEffects.kaleidoscope)
        settings.setValue(5, at: 0)
        var scene = FractalPreset(name: "Managed \(UUID().uuidString.prefix(6))")
        scene.fractalType = .custom
        scene.embeddedFormula = formula
        scene.formulaParamValues = (0..<16).map { Float($0) * 0.125 }
        scene.surfaceEffect = config
        scene.postFilterLayers = [PostFilterLayer(filter: .custom(settings))]
        var state = SceneState()
        state.display.surfaceEffect = config
        state.lighting.filterLayers = scene.postFilterLayers ?? []
        scene.sceneState = state
        return scene
    }

    private func json(_ scene: FractalPreset) throws -> String {
        String(decoding: try Self.encoder().encode(scene), as: UTF8.self)
    }

    private func reread(_ scene: FractalPreset) throws -> FractalPreset {
        var copy = try Self.decoder().decode(FractalPreset.self, from: Self.encoder().encode(scene))
        copy.adoptFileExtension(scene.storeExtension)
        return copy
    }

    // MARK: - The reference itself

    @Test func aReferenceIsWrittenWithoutSourceAndReadBack() throws {
        let formula = try fractal()
        let reference = EmbeddedFormula(reference: formula.asReference)
        #expect(reference.isReference && reference.isUnresolved && !reference.isStandIn)
        let data = try JSONEncoder().encode(reference)
        let keys = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any]).keys.sorted()
        #expect(keys == ["controls", "id", "kind", "name", "sourceHash"])
        let back = try JSONDecoder().decode(EmbeddedFormula.self, from: data)
        #expect(back.isReference)
        #expect(back.reference == formula.asReference)
        #expect(back.identityHash == formula.sourceHash)
        // Nothing to compile, nothing to put in a formula file.
        #expect(throws: (any Error).self) { try back.validate() }
        #expect(throws: (any Error).self) { _ = try EmbeddedFormulaContainer(formula: back).encode() }
        // A formula with source still reads as before.
        let full = try JSONDecoder().decode(EmbeddedFormula.self, from: JSONEncoder().encode(formula))
        #expect(!full.isUnresolved && full.sourceHash == formula.sourceHash)
    }

    // MARK: - What a save writes

    @Test func aSceneOfManagedContentIsStoredAsReferencesAndOpensTheSame() throws {
        let formula = try fractal()
        let catalog = catalog([formula])
        let original = scene(formula: formula)
        let stored = original.resolved(in: catalog).scene.storedForm(in: catalog)
        #expect(!stored.fileIsSelfContained)
        #expect(stored.storeExtension == "thresh")
        #expect(!stored.carriesMetal)
        let text = try json(stored)
        #expect(!text.contains("metalSource"))
        #expect(text.contains(formula.id))
        #expect(text.utf8.count < (try json(original)).utf8.count / 2)

        let file = try reread(stored)
        #expect(file.unresolvedReferences.count == 4)
        let opened = file.resolved(in: catalog)
        #expect(opened.missing.isEmpty)
        #expect(opened.scene.embeddedFormula?.isSameVersion(as: formula) == true)
        #expect(opened.scene.formulaParamValues == original.formulaParamValues)
        for config in [opened.scene.surfaceEffect, opened.scene.sceneState?.display.surfaceEffect] {
            let config = try #require(config)
            #expect(config.effect?.isSameVersion(as: BundledSurfaceEffects.metallic) == true)
            #expect(config.parameterValues == original.surfaceEffect?.parameterValues)
            #expect(config.atmosphere?.isSameVersion(as: BundledAtmosphereEffects.depthTint) == true)
            #expect(config.atmosphereValues == original.surfaceEffect?.atmosphereValues)
        }
        for layers in [opened.scene.postFilterLayers, opened.scene.sceneState?.lighting.filterLayers] {
            let custom = try #require(layers?.first?.custom)
            #expect(custom.effect.isSameVersion(as: BundledFilterEffects.kaleidoscope))
            #expect(custom.value(at: 0) == 5)
        }
        // Saving what opened writes the same file again.
        #expect(try json(opened.scene.storedForm(in: catalog)) == json(file))
    }

    @Test func anythingUnmanagedMakesTheWholeSceneSelfContained() throws {
        let formula = try fractal()
        // The formula is in no catalog: everything is written in full, the
        // built-in effects too.
        let unknown = scene(formula: formula).storedForm(in: catalog())
        #expect(unknown.fileIsSelfContained && unknown.storeExtension == "threshx")
        #expect(unknown.unresolvedReferences.isEmpty)
        #expect(unknown.slots.allSatisfy { !$0.metalSource.isEmpty })
        #expect(unknown.unmanagedItems(in: catalog()).map(\.id) == [formula.id])

        // Other code under a managed id is not the managed formula. A scene
        // that follows the catalog takes the catalog's version on opening; a
        // frozen one keeps its own and stays self-contained.
        var edited = formula
        // (A comment alone is not other code: see `isSameCode`.)
        edited.metalSource += "\nstatic const float kEditedByHand = 1.0f;"
        let managed = catalog([formula])
        var frozen = scene(formula: edited)
        frozen.fileIsSelfContained = true
        let kept = frozen.resolved(in: managed).scene
        #expect(kept.embeddedFormula?.sourceHash == edited.sourceHash)
        #expect(kept.storedForm(in: managed).fileIsSelfContained)
        let following = scene(formula: edited).resolved(in: managed).scene
        #expect(following.embeddedFormula?.sourceHash == formula.sourceHash)
        #expect(!following.storedForm(in: managed).fileIsSelfContained)

        // The user's choice to embed does the same with managed content.
        var chosen = scene(formula: formula)
        chosen.embedsEffects = true
        let embedded = chosen.storedForm(in: managed)
        #expect(embedded.fileIsSelfContained && embedded.carriesMetal)
        #expect(try reread(embedded).resolved(in: managed).scene.embeddedFormula?.sourceHash == formula.sourceHash)
    }

    @Test func aFileFromBeforeReferencesFollowsWhatIsManagedAndIsNotDecidedOnAGuess() throws {
        let formula = try fractal()
        var older = formula
        older.metalSource += "\n// as the old file carried it"
        let legacy = scene(formula: older)
        #expect(try json(legacy).contains("metalSource"))

        // Same id managed: the scene opens with the managed version, and the
        // next save stores references.
        let managed = catalog([formula])
        let opened = try reread(legacy).resolved(in: managed)
        #expect(opened.missing.isEmpty)
        #expect(opened.scene.embeddedFormula?.sourceHash == formula.sourceHash)
        #expect(!opened.scene.storedForm(in: managed).carriesMetal)

        // No such id: the carried copy is used, and a save keeps everything.
        let alone = try reread(legacy).resolved(in: catalog())
        #expect(alone.missing.isEmpty)
        #expect(alone.scene.embeddedFormula?.sourceHash == older.sourceHash)
        #expect(alone.scene.storedForm(in: catalog()).fileIsSelfContained)

        // While the library is still being read, an id the catalog lacks may
        // yet be managed: the scene keeps its form, source included, and is
        // not marked self-contained.
        let partial = EffectCatalog(EffectCatalog.builtIns, isComplete: false)
        let undecided = alone.scene.storedForm(in: partial)
        #expect(!undecided.fileIsSelfContained)
        #expect(undecided.embeddedFormula?.sourceHash == older.sourceHash)
        #expect(undecided.storeExtension == "thresh")
        // A scene of only managed content is still stored as references.
        #expect(!opened.scene.storedForm(in: EffectCatalog(EffectCatalog.builtIns + [formula], isComplete: false)).carriesMetal)
    }

    // MARK: - A scene saved from what the view shows

    /// Other code under a managed id, held by the live scene (a formula
    /// edited in Metal Studio and not saved to the library), is the user's:
    /// a save or an export of what is shown writes it. A record read from a
    /// file and never opened takes the managed version instead.
    @Test func aSceneSavedAsShownKeepsAnEditUnderAManagedId() throws {
        let formula = try fractal()
        let managed = catalog([formula])
        var edited = formula
        edited.metalSource += "\nstatic const float kEditedByHand = 1.0f;"
        let live = scene(formula: edited)

        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ManagedScene-\(UUID().uuidString)")
        StorageLocation.shared.ensureLayout(at: root)
        StorageLocation.shared.testRootOverride = root
        defer {
            StorageLocation.shared.testRootOverride = nil
            try? FileManager.default.removeItem(at: root)
        }
        let manager = PresetManager()
        manager.storageCatalog = { managed }

        let shown = manager.stored(live, asShown: true)
        #expect(shown.fileIsSelfContained && shown.storeExtension == "threshx")
        #expect(shown.embeddedFormula?.sourceHash == edited.sourceHash)
        #expect(try json(shown).contains("kEditedByHand"))
        // It reopens with the edit, whatever is managed.
        #expect(try reread(shown).resolved(in: managed).scene.embeddedFormula?.sourceHash == edited.sourceHash)

        let record = manager.stored(live)
        #expect(!record.fileIsSelfContained && !record.carriesMetal)
        #expect(record.resolved(in: managed).scene.embeddedFormula?.sourceHash == formula.sourceHash)

        #expect(try live.selfContained(in: managed, asShown: true).embeddedFormula?.sourceHash == edited.sourceHash)
        #expect(try live.selfContained(in: managed).embeddedFormula?.sourceHash == formula.sourceHash)

        // What is shown and all managed is still stored as references.
        #expect(!manager.stored(scene(formula: formula), asShown: true).carriesMetal)

        // The scene editor says what the save will do.
        #expect(SceneEmbeddingState(live, catalog: managed, asShown: true).isOn)
        #expect(!SceneEmbeddingState(live, catalog: managed, asShown: true).isForced)
        #expect(!SceneEmbeddingState(live, catalog: managed).isOn)
    }

    // MARK: - A reference that does not resolve

    @Test func aMissingReferenceOpensWithAStandInAndIsSavedBackUnchanged() throws {
        let formula = try fractal()
        let full = catalog([formula])
        let stored = try reread(scene(formula: formula).storedForm(in: full))
        let text = try json(stored)

        // Nothing of the scene is on this device.
        let opened = stored.resolved(in: EffectCatalog())
        #expect(Set(opened.missing.map(\.kind)) == [.fractal, .surface, .atmosphere, .filter])
        #expect(opened.missing.first { $0.kind == .fractal }?.name == "Test Formula")
        let standIn = try #require(opened.scene.embeddedFormula)
        #expect(standIn.isStandIn && standIn.effectKind == .fractal && !standIn.metalSource.isEmpty)
        #expect(throws: Never.self) { try standIn.validate() }
        #expect(opened.scene.formulaParamValues == stored.formulaParamValues)
        let config = try #require(opened.scene.surfaceEffect)
        #expect(config.effect == nil && config.atmosphere == nil)
        #expect(config.effectReference?.id == BundledSurfaceEffects.metallic.id)
        #expect(config.atmosphereReference?.id == BundledAtmosphereEffects.depthTint.id)
        #expect(config.customEffect == nil)
        let filter = try #require(opened.scene.postFilterLayers?.first?.custom)
        #expect(filter.effect.isStandIn && filter.value(at: 0) == 5)

        // Saved from that state, whatever the catalog, the file names what it
        // named: the stand-in is never written.
        for catalog in [EffectCatalog(), EffectCatalog(isComplete: false), full] {
            let saved = opened.scene.storedForm(in: catalog)
            #expect(!saved.fileIsSelfContained)
            #expect(try json(saved) == text)
        }
        #expect(!text.contains(EmbeddedFormula.standInID))
        #expect(!text.contains("MissingStandIn"))

        // Nothing a stand-in could leak into: no export, no formula file, no
        // place in a catalog.
        #expect(throws: SceneExportError.self) { _ = try opened.scene.selfContained(in: EffectCatalog()) }
        #expect(throws: (any Error).self) { _ = try EmbeddedFormulaContainer(formula: standIn).encode() }
        #expect(EffectCatalog([standIn]).all(of: .fractal).isEmpty)
        #expect(!standIn.canAppearInFractalMenu)

        // When it is back, the scene is whole again, values in place.
        let back = opened.scene.resolved(in: full)
        #expect(back.missing.isEmpty)
        #expect(back.scene.embeddedFormula?.sourceHash == formula.sourceHash)
        #expect(back.scene.surfaceEffect?.effect?.id == BundledSurfaceEffects.metallic.id)
        #expect(back.scene.surfaceEffect?.parameterValues == [0.25, 0.5])
        #expect(back.scene.postFilterLayers?.first?.custom?.effect.id == BundledFilterEffects.kaleidoscope.id)
    }

    @Test func assigningARealEffectReplacesAMissingOne() throws {
        let stored = scene(formula: try fractal()).storedForm(in: catalog([try fractal()]))
        var config = try #require(try reread(stored).resolved(in: EffectCatalog()).scene.surfaceEffect)
        #expect(config.effectReference != nil)
        config.effect = BundledSurfaceEffects.simple
        #expect(config.effectReference == nil)
        #expect(config.effectSlot?.id == BundledSurfaceEffects.simple.id)
    }

    /// Choosing another surface rebuilds the surface settings. The name of an
    /// atmosphere this device is missing has to come along, or the next save
    /// would write the scene with no atmosphere at all.
    @Test func aMissingAtmosphereSurvivesChoosingAnotherSurface() throws {
        let formula = try fractal()
        let full = catalog([formula])
        let withoutAtmospheres = EffectCatalog(EffectCatalog.builtIns.filter { $0.effectKind != .atmosphere } + [formula])
        let stored = try reread(scene(formula: formula).storedForm(in: full))
        var opened = stored.resolved(in: withoutAtmospheres).scene
        let config = try #require(opened.surfaceEffect)
        #expect(config.atmosphere == nil && config.atmosphereReference != nil)

        var next = SurfaceEffectConfig(effect: BundledSurfaceEffects.simple, useSceneColors: false)
        next.atmosphereSlot = config.atmosphereSlot
        next.atmosphereValues = config.atmosphereValues
        #expect(next.atmosphere == nil)
        #expect(next.atmosphereReference?.id == BundledAtmosphereEffects.depthTint.id)

        opened.surfaceEffect = next
        opened.sceneState?.display.surfaceEffect = next
        let saved = try reread(opened.storedForm(in: withoutAtmospheres))
        #expect(!saved.carriesMetal)
        let back = try #require(saved.resolved(in: full).scene.surfaceEffect)
        #expect(back.effect?.id == BundledSurfaceEffects.simple.id)
        #expect(back.atmosphere?.id == BundledAtmosphereEffects.depthTint.id)
        #expect(back.atmosphereValues == [0.75])
    }

    /// A build from before references requires `metalSource`, so it refuses
    /// a managed scene whole instead of opening it with part of it reset.
    /// That only holds if every reference also sits in a field such a build
    /// reads strictly.
    @Test func aReferenceIsAlsoWrittenWhereOlderBuildsReadStrictly() throws {
        let formula = try fractal()
        var original = scene(formula: formula)
        original.surfaceEffect = nil
        original.postFilterLayers = nil
        let stored = original.storedForm(in: catalog([formula]))
        #expect(stored.surfaceEffect?.effectReference != nil)
        #expect(stored.postFilterLayers?.first?.custom?.effect.isReference == true)
        let object = try #require(JSONSerialization.jsonObject(with: Self.encoder().encode(stored)) as? [String: Any])
        let written = try #require(object["embeddedFormula"] as? [String: Any])
        #expect(written["metalSource"] == nil && written["functionStem"] == nil)
        #expect(written["id"] as? String == formula.id)
    }

    @Test func valuesFollowAControlWhoseSlotMoved() throws {
        func parameter(_ index: Int, _ name: String, _ value: Float) -> FormulaParamDescriptor {
            FormulaParamDescriptor(index: index, name: name, default: value, min: 0, max: 100, step: 1)
        }
        var saved = BundledSurfaceEffects.metallic
        saved.params = [parameter(0, "B", 1), parameter(1, "A", 2)]
        saved.presets = nil
        var current = saved
        current.params = [parameter(0, "A", 2), parameter(1, "B", 1), parameter(2, "C", 7)]
        var scene = FractalPreset(name: "Moved")
        scene.surfaceEffect = SurfaceEffectConfig(effect: saved, parameterValues: [10, 20], useSceneColors: true)
        let stored = try reread(scene.storedForm(in: EffectCatalog([saved])))
        #expect(!stored.carriesMetal)
        let opened = try #require(stored.resolved(in: EffectCatalog([current])).scene.surfaceEffect)
        #expect(opened.value(at: 0) == 20)   // A
        #expect(opened.value(at: 1) == 10)   // B
        #expect(opened.value(at: 2) == 7)    // C is new: its default
    }

    // MARK: - Export

    @Test func anExportCarriesEverythingAndRefusesWhatIsMissing() throws {
        let formula = try fractal()
        let full = catalog([formula])
        let managed = try reread(scene(formula: formula).storedForm(in: full))
        let url = try PresetManager.exportPresetFile(managed, catalog: full)
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(url.pathExtension == "threshx")
        var exported = try SceneFileCodec.decode(FractalPreset.self, from: Data(contentsOf: url), decoder: Self.decoder())
        exported.adoptFileExtension(url.pathExtension)
        #expect(exported.fileIsSelfContained)
        #expect(exported.unresolvedReferences.isEmpty)
        #expect(exported.slots.count == 7)
        #expect(exported.slots.allSatisfy { !$0.metalSource.isEmpty })
        // It opens with nothing else on the device.
        let opened = exported.resolved(in: EffectCatalog())
        #expect(opened.missing.isEmpty)
        #expect(opened.scene.embeddedFormula?.sourceHash == formula.sourceHash)

        #expect(throws: SceneExportError.self) { _ = try PresetManager.exportPresetFile(managed, catalog: EffectCatalog()) }
    }

    // MARK: - The library store

    @Test func theStoreWritesTheExtensionTheStoredFormCallsFor() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        typealias Store = SceneDocumentStore<FractalPreset>
        let formula = try fractal()
        let full = catalog([formula])
        let original = scene(formula: formula)

        // A file from before references: `.thresh` with source inside.
        let legacyURL = try Store.write(original, root: root)
        #expect(legacyURL.pathExtension == "thresh")
        let store = Store()
        let legacy = try store.decode(from: legacyURL)
        #expect(legacy.carriesMetal && !legacy.fileIsSelfContained)
        // Reading it changed nothing on disk.
        let before = try Data(contentsOf: legacyURL)

        // Its next save follows the rule: references, same file name.
        store.cache[legacyURL] = CachedLibraryFile(signature: .init(fileSize: nil, modificationDate: nil), record: legacy)
        let managed = legacy.resolved(in: full).scene.storedForm(in: full)
        #expect(store.save(managed, root: root))
        await store.waitForPendingOperations()
        let after = try Data(contentsOf: legacyURL)
        #expect(after.count < before.count)
        #expect(try !store.decode(from: legacyURL).carriesMetal)

        // The formula leaves the library: the next save of the open scene
        // (now holding a stand-in) still writes the reference.
        let lost = try store.decode(from: legacyURL).resolved(in: catalog())
        #expect(lost.missing.map(\.id) == [formula.id])
        #expect(store.save(lost.scene.storedForm(in: catalog()), root: root))
        await store.waitForPendingOperations()
        #expect(try Data(contentsOf: legacyURL) == after)
        #expect(!FileManager.default.fileExists(atPath: legacyURL.deletingPathExtension().appendingPathExtension("threshx").path))
    }

    /// The first save that stores a file from before references as
    /// references drops the copies it carried. One that is not the managed
    /// code is kept in Backups, also when the store has not been scanned (a
    /// save queued while the store was being found) or is not there at all.
    @Test func aFileAboutToLoseItsOwnCopyIsKeptOnce() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("ManagedKeep-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: base) }
        typealias Store = SceneDocumentStore<FractalPreset>
        let root = base.appendingPathComponent("Store")
        let formula = try fractal()
        var older = formula
        older.metalSource += "\nstatic const float kCarriedByTheFile = 1.0f;"
        let legacy = scene(formula: older)
        let url = try Store.write(legacy, root: root)

        // Not scanned: the file a save would write over is found by name.
        let backups = base.appendingPathComponent("Backups")
        let store = Store(backupRoot: backups)
        let found = try #require(store.existingRecord(for: legacy.resolved(in: catalog([formula])).scene.storedForm(in: catalog([formula])), root: root))
        #expect(found.embeddedFormula?.sourceHash == older.sourceHash)
        let unrelated = scene(formula: older)
        #expect(store.existingRecord(for: unrelated, root: root) == nil)

        store.keepCopy(of: found, root: root, inBackupFolder: PresetManager.replacedCopiesFolder)
        let kept = backups.appendingPathComponent(PresetManager.replacedCopiesFolder)
            .appendingPathComponent(url.lastPathComponent)
        #expect(try store.decode(from: kept).embeddedFormula?.sourceHash == older.sourceHash)
        // Once: a later version of the file does not replace the first copy.
        let first = try Data(contentsOf: kept)
        var later = legacy
        later.rating = 5
        store.keepCopy(of: later, root: root, inBackupFolder: PresetManager.replacedCopiesFolder)
        #expect(try Data(contentsOf: kept) == first)

        // No store: the record is written from memory.
        let offline = Store(backupRoot: base.appendingPathComponent("Offline"))
        offline.keepCopy(of: legacy, root: nil, inBackupFolder: PresetManager.replacedCopiesFolder)
        let written = base.appendingPathComponent("Offline").appendingPathComponent(PresetManager.replacedCopiesFolder)
            .appendingPathComponent(url.lastPathComponent)
        #expect(try offline.decode(from: written).embeddedFormula?.sourceHash == older.sourceHash)
    }

    // MARK: - The user's own version of something the app ships

    private func libraryStore() throws -> (FormulaLibraryStore, URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ManagedLibrary-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let storage = StorageLocation()
        storage.testRootOverride = root
        return (FormulaLibraryStore(storage: storage), root)
    }

    /// Other code under an id the app ships is filed as the user's own, and
    /// always under the same id: saving it again, importing it again or
    /// switching stores adds no second file.
    @Test func aChangedCopyOfAShippedEffectIsFiledOnceAsTheUsersOwn() throws {
        let shipped = BundledSurfaceEffects.metallic
        #expect(EffectCatalog.shipped.managed(.surface, id: shipped.id) != nil)
        #expect(FormulaLibraryStore.libraryForm(of: shipped).id == shipped.id)
        var mine = shipped
        mine.metalSource += "\nstatic const float kMyOwnVersion = 1.0f;"
        let filed = FormulaLibraryStore.libraryForm(of: mine)
        #expect(filed.id != shipped.id && filed.id.hasPrefix("user."))
        #expect(filed.sourceHash == mine.sourceHash)
        #expect(FormulaLibraryStore.libraryForm(of: mine).id == filed.id)
        // Already the user's own: left as it is.
        #expect(FormulaLibraryStore.libraryForm(of: filed).id == filed.id)

        let (store, root) = try libraryStore()
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(try store.save(mine).formula.id == filed.id)
        #expect(try store.save(mine).formula.id == filed.id)
        store.adopt([mine, filed, mine])
        #expect(store.entries.count == 1)
        #expect(try FileManager.default.contentsOfDirectory(atPath: store.entries[0].url.deletingLastPathComponent().path)
            .filter { $0.hasSuffix(".threshfx") }.count == 1)
        // A stand-in is never filed.
        let standIn = try #require(EmbeddedFormula.standIn(for: try fractal().asReference))
        #expect(throws: (any Error).self) { _ = try store.save(standIn) }
    }

    /// Metal Studio goes on as the formula the library filed, so the next
    /// save lands on the same file, and says so for the open scene to follow.
    @Test func theEditorGoesOnAsTheFormulaTheLibraryFiled() throws {
        let (store, root) = try libraryStore()
        defer { try? FileManager.default.removeItem(at: root) }
        // A distance estimator that ships as a formula file, changed.
        var mine = try #require(Self.shippedFromSource.all(of: .fractal).first {
            EffectCatalog.shipped.managed(.fractal, id: $0.id) != nil
        })
        mine.metalSource += "\nstatic const float kMyOwnVersion = 1.0f;"
        let model = FormulaEditorModel(library: store)
        var moves: [(String, String)] = []
        model.identityChangedHandler = { old, saved in moves.append((old, saved.id)) }
        model.load(mine)
        let first = try #require(try model.save())
        #expect(first.formula.id != mine.id)
        #expect(model.formulaID == first.formula.id)
        #expect(model.currentDraft().id == first.formula.id)
        #expect(moves.count == 1 && moves.first?.0 == mine.id && moves.first?.1 == first.formula.id)
        let second = try #require(try model.save())
        #expect(second.formula.id == first.formula.id && second.url == first.url)
        #expect(moves.count == 1)
        #expect(store.entries.count == 1)
    }

    // MARK: - What ships with the app

    private static func bundledScenes(_ ext: String) -> [URL] {
        let enumerator = FileManager.default.enumerator(at: examples, includingPropertiesForKeys: nil)
        return (enumerator?.compactMap { $0 as? URL } ?? []).filter { $0.pathExtension == ext }
            .sorted { $0.path < $1.path }
    }

    private static let shippedFromSource = EffectCatalog(
        EffectCatalog.builtIns + BundledFormulaLibrary.load(from: examples.appendingPathComponent("Formulas")))

    @Test func everyBundledThreshSceneHoldsReferencesThatResolve() throws {
        let files = Self.bundledScenes("thresh")
        #expect(files.count > 50)
        var referencing = 0
        for url in files {
            let data = try Data(contentsOf: url)
            let text = String(decoding: try SceneFileCodec.jsonData(from: data), as: UTF8.self)
            #expect(!text.contains("metalSource"), "\(url.lastPathComponent) carries Metal source")
            let scene = try SceneFileCodec.decode(FractalPreset.self, from: data, decoder: Self.decoder())
            #expect(!scene.carriesMetal, "\(url.lastPathComponent) carries Metal source")
            #expect(!scene.embedsEffects)
            let opened = scene.resolved(in: Self.shippedFromSource)
            #expect(opened.missing.isEmpty,
                    "\(url.lastPathComponent) references \(opened.missing.map(\.id)), which does not ship")
            if !scene.unresolvedReferences.isEmpty {
                referencing += 1
                // As shipped is as the app would save it.
                let again = opened.scene.storedForm(in: Self.shippedFromSource)
                #expect(!again.fileIsSelfContained && !again.carriesMetal)
            }
        }
        #expect(referencing > 0)
    }

    @Test func everyBundledThreshxSceneCarriesItsOwnFormula() throws {
        for url in Self.bundledScenes("threshx") {
            var scene = try SceneFileCodec.decode(FractalPreset.self, from: Data(contentsOf: url), decoder: Self.decoder())
            scene.adoptFileExtension(url.pathExtension)
            // One drawn by a built-in fractal, with no effect of its own, has nothing to carry.
            if !scene.carriesMetal && scene.unresolvedReferences.isEmpty && scene.fractalType != .custom { continue }
            #expect(scene.carriesMetal && scene.unresolvedReferences.isEmpty, "\(url.lastPathComponent)")
            // Opening leaves it as it is, with nothing else on the device.
            let opened = scene.resolved(in: EffectCatalog())
            #expect(opened.missing.isEmpty)
            #expect(opened.scene.embeddedFormula?.sourceHash == scene.embeddedFormula?.sourceHash)
            // What it carries is not something that ships beside it: a scene
            // whose formula is managed would be a `.thresh`.
            #expect(!scene.unmanagedItems(in: Self.shippedFromSource).isEmpty, "\(url.lastPathComponent)")
        }
    }

    /// The formula files written out of the bundled scenes declare their
    /// controls in the source. They must read back as the very list those
    /// scenes carried (ThresholdTests/Fixtures/bundled_formula_controls.json,
    /// recorded by Scripts/manage_bundled_scenes.sh), or sliders would move.
    @Test func extractedFormulaFilesKeepTheControlsTheirScenesCarried() throws {
        let record = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/bundled_formula_controls.json")
        let carried = try JSONDecoder().decode([String: [FormulaParamDescriptor]].self, from: Data(contentsOf: record))
        #expect(!carried.isEmpty)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        for (key, params) in carried {
            let parts = key.split(separator: "|", maxSplits: 1).map(String.init)
            let kind = try #require(EffectKind(rawValue: parts[0]))
            let formula = try #require(Self.shippedFromSource.managed(kind, id: parts[1]), "\(key) does not ship")
            let sort = { (list: [FormulaParamDescriptor]) in list.sorted { $0.index < $1.index } }
            #expect(try encoder.encode(sort(formula.params)) == encoder.encode(sort(params)), "\(key)")
            #expect(throws: Never.self) { try formula.validate() }
        }
    }

    /// A built-in effect comes ahead of a formula file with its id, so the
    /// file is never what a scene gets. The two must be the same effect, or
    /// the file would say one thing and the app draw another.
    @Test func aShippedEffectFileEqualsTheBuiltInThatComesAheadOfIt() throws {
        let builtIns = EffectCatalog(EffectCatalog.builtIns)
        for file in BundledFormulaLibrary.load(from: Self.examples.appendingPathComponent("Formulas")) {
            guard let builtIn = builtIns.managed(file.effectKind, id: file.id) else { continue }
            #expect(builtIn.isSameCode(as: file), "\(file.name): the file's code differs from the built-in")
            #expect(builtIn.hasSameControls(as: file.asReference.namedSlots),
                    "\(file.name): the file's controls differ from the built-in")
        }
    }

    @Test func bundledFormulaFilesHaveOneIdEachAndAreOfferedAsFractalTypes() throws {
        let folder = Self.examples.appendingPathComponent("Formulas")
        let files = (FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? [])
            .filter { $0.pathExtension == "threshfx" }
        let loaded = BundledFormulaLibrary.load(from: folder)
        #expect(loaded.count == files.count)
        #expect(Set(loaded.map { "\($0.effectKind.rawValue)|\($0.id)" }).count == loaded.count)
        #expect(loaded.allSatisfy { !$0.isUnresolved })
        // Sorted into one folder per type.
        let folders: [EffectKind: String] = [.fractal: "DE", .spaceWarp: "Space Warp", .surface: "Surface",
                                             .atmosphere: "Atmosphere", .filter: "Filter"]
        for file in files {
            let kind = try EmbeddedFormulaContainer.decode(fromContainerAt: file).formula.effectKind
            #expect(file.deletingLastPathComponent().lastPathComponent == folders[kind], "\(file.lastPathComponent)")
        }
        let fractals = loaded.filter { $0.effectKind == .fractal }
        #expect(!fractals.isEmpty)
        let rows = EffectPickerCatalog.menuEntries(bundled: loaded, library: [], active: nil)
        #expect(Set(rows.map(\.formula.id)).isSuperset(of: fractals.map(\.id)))
        #expect(rows.allSatisfy { $0.isManaged && $0.provenance == .bundled })
    }

    // MARK: - The stand-in draws

    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil, "No Metal device available"),
          .timeLimit(.minutes(10)))
    func theStandInsCompile() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let compiler = CustomShaderCompiler(device: device)
        let formula = try fractal()
        let distance = try #require(EmbeddedFormula.standIn(for: formula.asReference))
        var warp = formula.asReference
        warp.kind = .spaceWarp
        let noWarp = try #require(EmbeddedFormula.standIn(for: warp))
        #expect(throws: Never.self) { try noWarp.validate() }
        _ = try await compiler.library(forFractal: distance, spaceWarp: noWarp, surface: nil)
        var filter = formula.asReference
        filter.kind = .filter
        let passThrough = try #require(EmbeddedFormula.standIn(for: filter))
        #expect(throws: Never.self) { try passThrough.validate() }
        _ = try CustomFilterPipelines.build(passThrough, device: device, format: .bgra8Unorm, layout: .mono)
        #expect(EmbeddedFormula.standIn(for: BundledSurfaceEffects.metallic.asReference) == nil)
    }
}
