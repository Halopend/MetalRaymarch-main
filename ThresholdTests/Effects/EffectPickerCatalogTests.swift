//
//  EffectPickerCatalogTests.swift
//  ThresholdTests
//
//  Picker entries come from library files and explicit scene opt-ins.
//

import Foundation
import Testing
@testable import Threshold

@Suite("Effect picker — library vs embedded provenance")
struct EffectPickerCatalogTests {

    // MARK: Fixtures

    private func formula(_ name: String, kind: EffectKind = .fractal, stem: String) -> EmbeddedFormula {
        EmbeddedFormula(
            kind: kind,
            id: "test.\(stem.lowercased())",
            name: name,
            functionStem: stem,
            metalSource: "// \(stem)",
            params: []
        )
    }

    private func libraryEntry(_ name: String, kind: EffectKind = .fractal, stem: String) -> FormulaLibraryEntry {
        FormulaLibraryEntry(
            url: URL(fileURLWithPath: "/tmp/effects/\(stem).threshfx"),
            formula: formula(name, kind: kind, stem: stem)
        )
    }

    @Test("Only the open scene's formula is listed beside the library, and one formula is one card")
    func menuSources() {
        let file = libraryEntry("One DE", stem: "One")
        let other = formula("Scene DE", stem: "SceneOnly")
        #expect(EffectPickerCatalog.menuEntries(library: [file], active: nil).map(\.provenance) == [.library(file.url)])
        let carried = EffectPickerCatalog.menuEntries(library: [file], active: other)
        #expect(carried.map(\.provenance) == [.library(file.url), .openScene])
        #expect(carried.last?.provenanceLabel == "This Scene")
        #expect(EffectPickerCatalog.selectedEntryID(in: carried, active: other) == "openScene")
        // Once imported, the same formula is a library row and nothing else.
        let imported = EffectPickerCatalog.menuEntries(library: [file], active: file.formula)
        #expect(imported.map(\.provenance) == [.library(file.url)])
        #expect(EffectPickerCatalog.selectedEntryID(in: imported, active: file.formula) == file.url.path)

        // A copy that differs only in comments and spacing, as Metal Studio
        // makes when it opens a formula, is still the library's card.
        var annotated = file.formula
        annotated.metalSource = "// @param 0 \"Size\" default=1\n\n" + annotated.metalSource.replacingOccurrences(of: "\n", with: "\n  ")
        #expect(annotated.sourceHash != file.formula.sourceHash)
        #expect(annotated.isSameCode(as: file.formula))
        let reread = EffectPickerCatalog.menuEntries(library: [file], active: annotated)
        #expect(reread.map(\.provenance) == [.library(file.url)])
        #expect(EffectPickerCatalog.selectedEntryID(in: reread, active: annotated) == file.url.path)

        // Code that really differs takes the library card's place: one card,
        // marked as the scene's, that can still reach the library's version.
        var edited = file.formula
        edited.metalSource += "\nfloat extra(float x) { return x * 2.0; }"
        #expect(!edited.isSameCode(as: file.formula))
        let differing = EffectPickerCatalog.menuEntries(library: [file], active: edited)
        #expect(differing.map(\.provenance) == [.openScene])
        #expect(differing.first?.libraryVersion == file.formula)
        #expect(differing.first?.provenanceLabel == "This Scene, differs from library")
    }

    @Test("What the app ships stays listed beside a scene's variant of it")
    func variantOfABuiltIn() {
        let shipped = formula("Shipped DE", stem: "Shipped")
        #expect(EffectPickerCatalog.menuEntries(bundled: [shipped], library: [], active: shipped).map(\.provenance) == [.bundled])
        var variant = shipped
        variant.metalSource += "\nfloat extra(float x) { return x * 2.0; }"
        let rows = EffectPickerCatalog.menuEntries(bundled: [shipped], library: [], active: variant)
        #expect(rows.map(\.provenance) == [.bundled, .openScene])
        #expect(rows.last?.provenanceLabel == "This Scene, differs from built-in")
        // The scene's card stays while the built-in is tried out, unticked.
        #expect(EffectPickerCatalog.selectedEntryID(in: rows, active: variant) == "openScene")
        #expect(EffectPickerCatalog.selectedEntryID(in: rows, active: shipped) == rows[0].id)
        #expect(EffectPickerCatalog.selectedEntryID(in: rows, active: nil) == nil)
    }

    @Test("An unchanged copy of a formula compiled into the app is that formula")
    func copyOfACompiledFormula() throws {
        let draft = try #require(EmbeddedFormula.studioDraft(for: .menger, parameterValues: FormulaParams(), mandelboxScale: 2))
        #expect(draft.builtInType == .menger)
        var edited = draft
        edited.metalSource += "\nfloat extra(float x) { return x * 2.0; }"
        #expect(edited.builtInType == nil)
    }

    @Test("Scenes are counted by the copies they carry, not by references or names")
    func copyCount() {
        let item = formula("Scene DE", stem: "SceneOnly")
        func scene(_ formula: EmbeddedFormula?) -> FractalPreset {
            var preset = FractalPreset(name: "Scene")
            preset.embeddedFormula = formula
            return preset
        }
        var renamed = item
        renamed.name = "Other Name"
        renamed.id = "test.other"
        var edited = item
        edited.metalSource += "\nfloat extra(float x) { return x * 2.0; }"
        let scenes = [scene(item), scene(renamed), scene(edited), scene(nil),
                      scene(EmbeddedFormula(reference: item.asReference))]
        #expect(scenes.countCarrying(item) == 2)
        let catalog = EffectCatalog([item])
        #expect(catalog.equivalent(of: renamed)?.id == item.id)
        #expect(catalog.equivalent(of: edited) == nil)
    }

    @Test("Two files with the same code are two cards, and only one is ticked")
    func sameCodeInTwoFiles() {
        let original = libraryEntry("One DE", stem: "One")
        var copyFormula = original.formula
        copyFormula.id = "user.copy"
        copyFormula.name = "One DE Copy"
        let copy = FormulaLibraryEntry(url: URL(fileURLWithPath: "/tmp/effects/OneCopy.threshfx"), formula: copyFormula)
        let rows = EffectPickerCatalog.menuEntries(library: [original, copy], active: copyFormula)
        #expect(Set(rows.map(\.id)).count == 2)
        #expect(EffectPickerCatalog.selectedEntryID(in: rows, active: copyFormula) == copy.url.path)
        #expect(EffectPickerCatalog.selectedEntryID(in: rows, active: original.formula) == original.url.path)
    }

    @Test("The scene row is for distance estimators only")
    func menuEligibility() {
        var userPrimitive = formula("Ball", stem: "Ball")
        userPrimitive.metalSource = EmbeddedFormula.primitivePragma + "\n" + userPrimitive.metalSource
        for other in [formula("Warp", kind: .spaceWarp, stem: "Warp"),
                      formula("Surface", kind: .surface, stem: "Surface"),
                      FractalPrimitiveKind.sphere.formula, userPrimitive] {
            #expect(EffectPickerCatalog.menuEntries(library: [], active: other).isEmpty)
        }
    }

    // MARK: Library rows

    @Test("Library entries become reusable rows tagged as library")
    func libraryEntriesBecomeReusableRows() {
        let rows = EffectPickerCatalog.libraryEntries([
            libraryEntry("Beta", stem: "Beta"),
            libraryEntry("Alpha", stem: "Alpha"),
        ])
        #expect(rows.count == 2)
        #expect(rows.allSatisfy { $0.isLibrary })
        #expect(rows.allSatisfy { $0.provenanceLabel == "Library" })
        #expect(rows.allSatisfy { $0.provenanceIcon == EffectKind.fractal.icon })
    }

    @Test("A space warp wears its own icon, not the DE glyph")
    func spaceWarpIcon() {
        let rows = EffectPickerCatalog.libraryEntries([
            libraryEntry("Twist", kind: .spaceWarp, stem: "Twist")
        ])
        #expect(rows.first?.provenanceIcon == EffectKind.spaceWarp.icon)
        #expect(EffectKind.spaceWarp.icon != EffectKind.fractal.icon)
    }

    // MARK: Grouping

    @Test("Sections group by effect kind with a stable order and name sort")
    func sectionsGroupByKind() {
        let rows = EffectPickerCatalog.libraryEntries([
            libraryEntry("Zeta Warp", kind: .spaceWarp, stem: "Zeta"),
            libraryEntry("Beta DE", kind: .fractal, stem: "Beta"),
            libraryEntry("Alpha DE", kind: .fractal, stem: "Alpha"),
        ])
        let sections = EffectPickerCatalog.sections(rows)

        #expect(sections.map(\.kind) == [.fractal, .spaceWarp])
        #expect(sections.first?.title == "Fractal Formulas")
        #expect(sections.first?.entries.map(\.formula.name) == ["Alpha DE", "Beta DE"])
        #expect(sections.last?.entries.map(\.formula.name) == ["Zeta Warp"])
        #expect(sections.last?.title == "Space Warps")
    }

    @Test("Sections omit kinds with no entries, and an empty catalog is empty")
    func sectionsOmitEmptyKinds() {
        let sections = EffectPickerCatalog.sections(
            EffectPickerCatalog.libraryEntries([libraryEntry("Only DE", stem: "Only")])
        )
        #expect(sections.map(\.kind) == [.fractal])
        #expect(EffectPickerCatalog.sections([]).isEmpty)
    }

    @Test("The reusable catalog never fabricates rows without library files")
    func reusableCatalogIsLibraryOnly() {
        #expect(EffectPickerCatalog.libraryEntries([]).isEmpty)
    }

    // MARK: Kind metadata (the extension point)

    @Test("Every effect kind exposes library presentation metadata")
    func effectKindMetadata() {
        for kind in EffectKind.libraryOrder {
            #expect(!kind.librarySectionTitle.isEmpty)
            #expect(!kind.displayName.isEmpty)
            #expect(!kind.icon.isEmpty)
        }
        #expect(
            Set(EffectKind.libraryOrder).count == EffectKind.libraryOrder.count,
            "the library display order must not repeat a kind"
        )
    }
}
