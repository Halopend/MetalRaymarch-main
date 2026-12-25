import Foundation
import Testing
@testable import Threshold

@Suite("Primitive library: families and Studio primitives")
struct PrimitiveLibraryTests {

    @MainActor
    @Test("Shape and Primitives reflect the scene on every platform", arguments: PlatformProfile.all)
    func primitiveActivity(profile: PlatformProfile) throws {
        let hierarchy = NavigationHierarchy.application(availability: .resolve(
            profile: profile, allowsCustomScenes: true, includesGestureEditing: false,
            includesMixedRealityScenes: true
        ))
        let shape = try #require(hierarchy.node(withID: NavigationHierarchy.rootID(for: .shape)))
        let section = try #require(shape.children.first { $0.target == .route(.shape(.primitives)) })
        let settings = RenderSettings()
        let store = ControlStateStore(renderSettings: settings)
        settings.withPersistenceSuppressed {
            #expect(!store.showsActivityDot(for: section.target))
            #expect(!store.showsActivityDot(for: shape.target))
            store.pushConstructionPrimitive(.box)
            #expect(store.selectedPrimitive == .box)
            #expect(store.showsActivityDot(for: shape.target))
            #expect(store.showsActivityDot(for: section.target))
            #expect(!store.showsActivityDot(for: .route(.shape(.formula))))

            store.addScenePrimitive(.sphere)
            settings.fractalType = .mandelbox
            store.loadFromSettings()
            #expect(store.selectedPrimitive == nil)
            #expect(store.usesFormulaIterations)
            #expect(store.showsActivityDot(for: section.target))
            for object in store.scenePrimitives { store.removeScenePrimitive(id: object.id) }
            #expect(!store.showsActivityDot(for: section.target))
            #expect(!store.showsActivityDot(for: shape.target))
        }
    }

    @MainActor
    @Test("Scene loads switch Studio primitive activity even when the formula type stays custom")
    func studioPrimitiveActivity() {
        let settings = RenderSettings()
        let store = ControlStateStore(renderSettings: settings)
        let primitive = FormulaEditorModel.newPrimitiveDraft()
        var ordinary = primitive
        ordinary.metalSource = ordinary.metalSource.replacingOccurrences(
            of: EmbeddedFormula.primitivePragma, with: ""
        )
        for formula in [primitive, ordinary, primitive] {
            AppModel.makeCustomPreset(from: formula).apply(to: settings)
            store.loadFromSettings()
            #expect(store.activeCustomFormulaHash == formula.shortHash)
            #expect(store.showsActivityDot(for: .route(.shape(.primitives))) == formula.isUserPrimitive)
            #expect(store.usesFormulaIterations != formula.isUserPrimitive)
        }
        FractalPreset(name: "Plain").apply(to: settings)
        store.loadFromSettings()
        #expect(store.activeCustomFormulaHash == nil)
        #expect(!store.hasActivePrimitives)
    }

    @Test("Every listed primitive belongs to exactly one family")
    func familiesCoverTheGrid() {
        let grouped = FractalPrimitiveKind.Family.allCases.flatMap(\.members)
        #expect(grouped.count == FractalPrimitiveKind.analyticCases.count)
        #expect(Set(grouped) == Set(FractalPrimitiveKind.analyticCases))
        for family in FractalPrimitiveKind.Family.allCases {
            #expect(!family.members.isEmpty, "\(family) is empty")
        }
    }

    @Test("Each primitive's dimensions have a matching default inside their range")
    func dimensionsAndDefaultsAgree() {
        for primitive in FractalPrimitiveKind.allCases {
            let params = primitive.bundledFormulaParams
            #expect(FormulaCatalog.getParam(params, index: 0) == Float(primitive.selector))
            for dimension in primitive.dimensions {
                let value = FormulaCatalog.getParam(params, index: dimension.index)
                #expect(dimension.range.contains(value), "\(primitive.name) \(dimension.name) default \(value)")
            }
            #expect(primitive.formula.params.count == primitive.dimensions.count, "\(primitive.name)")
        }
    }

    @MainActor
    @Test("A hollow shape stays hollow when the seed changes, until its dimensions are reset")
    func hollowFollowsTheSeed() {
        let settings = RenderSettings()
        let store = ControlStateStore(renderSettings: settings)
        let thickness = FractalPrimitiveKind.shellThicknessIndex
        settings.withPersistenceSuppressed {
            store.pushConstructionPrimitive(.box)
            #expect(!store.isPrimitiveHollow)
            store.setPrimitiveHollow(true)
            #expect(store.isPrimitiveHollow)
            #expect(FormulaCatalog.getParam(settings.formulaParams, index: thickness) == FractalPrimitiveKind.defaultShellThickness)
            store.pushConstructionPrimitive(.sphere)
            #expect(store.selectedPrimitive == .sphere && store.isPrimitiveHollow)
            store.pushConstructionPrimitive(.sphere, resetsShell: true)
            #expect(!store.isPrimitiveHollow)
            #expect(FormulaCatalog.getParam(settings.formulaParams, index: thickness) == 0)
        }
    }

    @MainActor
    @Test("Reset Transforms empties the stack and nothing else")
    func resetTransforms() {
        let settings = RenderSettings()
        let store = ControlStateStore(renderSettings: settings)
        settings.withPersistenceSuppressed {
            store.pushConstructionPrimitive(.box)
            store.addScenePrimitive(.sphere)
            store.replaceSpaceWarpStack([SpaceWarpOpValue(kind: .sphereFold)])
            #expect(store.hasTransformsToRemove)
            store.removeAllTransforms()
            #expect(!store.hasTransformsToRemove)
            #expect(settings.spaceWarpStack.isEmpty)
            #expect(store.selectedPrimitive == .box)
            #expect(settings.scenePrimitives.count == 1)
        }
    }

    @MainActor
    @Test("Reset All keeps the seed shape and returns the rest to defaults")
    func resetAll() {
        let settings = RenderSettings()
        let store = ControlStateStore(renderSettings: settings)
        settings.withPersistenceSuppressed {
            store.pushConstructionPrimitive(.box)
            var params = settings.formulaParams
            FormulaCatalog.setParam(&params, index: 1, value: 0.123)
            settings.formulaParams = params
            store.addScenePrimitive(.sphere)
            store.replaceSpaceWarpStack([SpaceWarpOpValue(kind: .sphereFold)])
            var lighting = LightingConfig()
            lighting.lightingPreset = LightingPreset.allCases.last!
            settings.lightingConfig = lighting
            settings.vignetteStrength = 0.9
            settings.infiniteZoomEnabled = true
            settings.detailScale = 7

            FractalDefaultsStore.factoryScene(keepingShapeOf: settings, formula: nil)
                .apply(to: settings, includePerformance: false, resetEnvironment: true, scope: .session)
            store.loadFromSettings()

            #expect(store.selectedPrimitive == .box)
            #expect((0..<16).allSatisfy {
                FormulaCatalog.getParam(settings.formulaParams, index: $0)
                    == FormulaCatalog.getParam(FractalPrimitiveKind.box.bundledFormulaParams, index: $0)
            })
            #expect(settings.scenePrimitives.isEmpty)
            #expect(settings.spaceWarpStack.isEmpty)
            #expect(settings.lightingConfig == RenderSettings.initialLightingConfig())
            #expect(settings.vignetteStrength == ColorConfig().vignetteStrength)
            #expect(!settings.infiniteZoomEnabled)
            #expect(settings.detailScale == FormulaCatalog.shared
                .definition(for: .constructionPrimitive).metadata.defaultViewState.detailScale)
        }
    }

    @MainActor
    @Test("The Studio primitive template is a valid primitive")
    func studioTemplateIsAPrimitive() throws {
        let draft = FormulaEditorModel.newPrimitiveDraft()
        #expect(draft.isUserPrimitive)
        #expect(FormulaPragmaParser.parse(draft.metalSource).params.count == 2)
        #expect(FormulaPragmaParser.deriveFunctionStem(from: draft.metalSource, kind: .fractal).stem == "MyPrimitive")
        try draft.validate()
    }

    @Test("Only the marker line makes a primitive, and it reaches the shader")
    func primitiveMarker() throws {
        var formula = FractalPrimitiveKind.sphere.formula
        #expect(!formula.isUserPrimitive)
        let plain = try CustomShaderCompiler.synthesizeSource(fractal: formula, spaceWarp: nil)
        #expect(!plain.contains("#define THRESHOLD_CUSTOM_PRIMITIVE 1"))

        formula.metalSource = EmbeddedFormula.primitivePragma + "\n" + formula.metalSource
        #expect(formula.isUserPrimitive)
        let marked = try CustomShaderCompiler.synthesizeSource(fractal: formula, spaceWarp: nil)
        #expect(marked.contains("#define THRESHOLD_CUSTOM_PRIMITIVE 1"))

        // Prose that mentions the marker is not the marker.
        var prose = FractalPrimitiveKind.sphere.formula
        prose.metalSource = "// see // @primitive in the docs\n" + prose.metalSource
        #expect(!prose.isUserPrimitive)
    }
}
