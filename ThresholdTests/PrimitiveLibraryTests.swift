import Foundation
import Testing
@testable import Threshold

@Suite("Primitive library: families and Studio primitives")
struct PrimitiveLibraryTests {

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
