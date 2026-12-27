//
//  EffectKindGuideTests.swift
//  ThresholdTests
//
//  The import sheet tells people what a `.threshfx` is and what importing it
//  replaces. Both come from pure values: `EffectKind.guide` and
//  `EffectImportImpact`.
//

import Testing
import Foundation
@testable import Threshold

@Suite("Effect kinds explain themselves")
struct EffectKindGuideTests {

    private static let allKinds: [EffectKind] = [.fractal, .spaceWarp, .surface, .atmosphere, .filter]

    @Test("Every kind has a complete guide", arguments: allKinds)
    func guideIsComplete(kind: EffectKind) {
        let guide = kind.guide
        for text in [guide.summary, guide.runs, guide.location, guide.capacity, guide.compile, guide.functions] {
            #expect(!text.trimmingCharacters(in: .whitespaces).isEmpty)
        }
    }

    @Test("The library lists every kind, and no two guides read the same")
    func kindsAreDistinct() {
        #expect(Set(EffectKind.libraryOrder.map(\.rawValue)) == Set(Self.allKinds.map(\.rawValue)))
        #expect(Set(Self.allKinds.map(\.guide.summary)).count == Self.allKinds.count)
        #expect(Set(Self.allKinds.map(\.guide.location)).count == Self.allKinds.count)
    }

    @Test("A guide names the function its kind's file must define", arguments: allKinds)
    func guideNamesTheEntryPoint(kind: EffectKind) {
        let entry = ThreshFXEffect.entry(kind: kind, stem: "<Name>")
        #expect(kind.guide.functions.contains(entry))
    }

    @Test("The filter guide states the real layer limit")
    func filterLimit() {
        #expect(EffectKind.filter.guide.capacity.contains("\(PostFilterLayer.maximumCount)"))
    }
}

@Suite("What importing an effect replaces")
struct EffectImportImpactTests {

    @Test("A surface replaces the named surface and keeps the atmosphere")
    func surfaceReplacesSurface() {
        var context = EffectImportContext()
        context.surfaceName = "Matte"
        context.atmosphereName = "Height Fog"
        let impact = EffectImportImpact(kind: .surface, context: context)
        #expect(impact.change.contains("Matte"))
        #expect(impact.change.contains("Height Fog"))
        #expect(impact.appliesToScene)
    }

    @Test("With no surface effect, a surface replaces Standard shading")
    func surfaceReplacesStandard() {
        let impact = EffectImportImpact(kind: .surface, context: EffectImportContext())
        #expect(impact.change.contains("Standard"))
    }

    @Test("An atmosphere names the version it replaces, or says it is added")
    func atmosphere() {
        var context = EffectImportContext()
        context.atmosphereName = "Height Fog"
        let added = EffectImportImpact(kind: .atmosphere, context: context)
        #expect(!added.change.contains("Height Fog"))
        context.replacedAtmosphereName = "Depth Tint"
        let replaced = EffectImportImpact(kind: .atmosphere, context: context)
        #expect(replaced.change.contains("Depth Tint"))
        #expect(added.change != replaced.change)
    }

    @Test("A filter is added as the next layer and replaces nothing")
    func filterAddsLayer() {
        var context = EffectImportContext()
        context.filterLayerCount = 2
        let impact = EffectImportImpact(kind: .filter, context: context, maximumFilterLayers: 6)
        #expect(impact.change.contains("3"))
        #expect(impact.change.contains("6"))
        #expect(impact.appliesToScene)
    }

    @Test("A full Post Processing stack saves the filter without adding it")
    func filterStackFull() {
        var context = EffectImportContext()
        context.filterLayerCount = 6
        let impact = EffectImportImpact(kind: .filter, context: context, maximumFilterLayers: 6)
        #expect(!impact.appliesToScene)
        #expect(impact.libraryNote != nil)
    }

    @Test("A space warp says which custom fractal it displaces")
    func spaceWarpReplacesCustomFractal() {
        var context = EffectImportContext()
        context.customFractalName = "Starter Sphere"
        let impact = EffectImportImpact(kind: .spaceWarp, context: context)
        #expect(impact.change.contains("Starter Sphere"))
        // A space warp stays with the scene; it never overwrites a library file.
        context.libraryMatch = .differentSource(name: "Other")
        #expect(!EffectImportImpact(kind: .spaceWarp, context: context).overwritesLibraryEntry)
    }

    @Test("A fractal says which custom fractal or warp it displaces")
    func fractalReplacesSlot() {
        var context = EffectImportContext()
        let plain = EffectImportImpact(kind: .fractal, context: context)
        context.spaceWarpName = "Twister"
        let overWarp = EffectImportImpact(kind: .fractal, context: context)
        context.customFractalName = "Starter Sphere"
        let overFractal = EffectImportImpact(kind: .fractal, context: context)
        #expect(overWarp.change.contains("Twister"))
        #expect(overFractal.change.contains("Starter Sphere"))
        #expect(plain.change != overWarp.change)
        #expect(plain.libraryNote == nil)
    }

    @Test("Overwriting different code under the same id is flagged",
          arguments: [EffectKind.surface, .atmosphere, .filter])
    func libraryOverwrite(kind: EffectKind) {
        var context = EffectImportContext()
        let fresh = EffectImportImpact(kind: kind, context: context)
        context.libraryMatch = .identical
        let same = EffectImportImpact(kind: kind, context: context)
        context.libraryMatch = .differentSource(name: "Old Matte")
        let overwrite = EffectImportImpact(kind: kind, context: context)
        #expect(!fresh.overwritesLibraryEntry)
        #expect(!same.overwritesLibraryEntry)
        #expect(overwrite.overwritesLibraryEntry)
        #expect(overwrite.libraryNote?.contains("Old Matte") == true)
        #expect(Set([fresh.libraryNote, same.libraryNote, overwrite.libraryNote]).count == 3)
    }
}

@Suite("Which open-file requests carry an effect")
struct ExternalImportEffectTests {

    @Test("An effect payload and a fractal .threshfx both expose their effect")
    func threshfxRequests() {
        let surface = BundledSurfaceEffects.simple
        let effect = ExternalFileImportRequest(fileName: "s.threshfx", fileExtension: "threshfx", payload: .effect(surface))
        #expect(effect.importedEffect?.id == surface.id)

        var preset = FractalPreset(name: "Fractal file")
        preset.embeddedFormula = surface
        let fractalFile = ExternalFileImportRequest(fileName: "f.threshfx", fileExtension: "threshfx", payload: .preset(preset))
        #expect(fractalFile.importedEffect?.id == surface.id)
    }

    @Test("A scene that embeds a formula is a scene, not an effect import")
    func sceneRequests() {
        var preset = FractalPreset(name: "Scene")
        preset.embeddedFormula = BundledSurfaceEffects.simple
        let scene = ExternalFileImportRequest(fileName: "s.thresh", fileExtension: "thresh", payload: .preset(preset))
        #expect(scene.importedEffect == nil)
    }
}
