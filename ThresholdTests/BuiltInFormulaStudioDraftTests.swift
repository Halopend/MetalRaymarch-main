import Foundation
import Testing
@testable import Threshold

@Suite("Built-in formula Studio drafts")
struct BuiltInFormulaStudioDraftTests {
    @Test("Every selectable built-in opens its own valid equation source")
    func selectableBuiltInsProduceDrafts() throws {
        for type in FractalModelType.selectableCases where type != .custom {
            let values = type.defaultFormulaParams()
            let draft = try #require(EmbeddedFormula.studioDraft(
                for: type,
                parameterValues: values,
                mandelboxScale: 2.8
            ))

            #expect(draft.name == type.displayName)
            #expect(draft.metalSource.contains("DE_\(draft.functionStem)("))
            #expect(draft.metalSource.contains("DE_\(draft.functionStem)_Dist("))
            #expect(!draft.metalSource.contains("#ifndef DE_"))
            #expect(FormulaPragmaParser.deriveFunctionStem(from: draft.metalSource) == .derived(draft.functionStem))
            try draft.validate()
        }
    }

    @Test("Studio draft keeps the active parameter values")
    func activeValuesBecomeDraftDefaults() throws {
        var values = FractalModelType.mandelbulb.defaultFormulaParams()
        FormulaCatalog.setParam(&values, index: 0, value: 11)

        let draft = try #require(EmbeddedFormula.studioDraft(
            for: .mandelbulb,
            parameterValues: values,
            mandelboxScale: 2.8
        ))
        let power = try #require(draft.params.first { $0.index == 0 })

        #expect(power.default == 11)
    }
    @Test("Portable built-in source uses original entry points and explicit dependencies")
    func explicitSourceContract() throws {
        for type in FractalModelType.selectableCases where type != .custom && type != .mandelbox {
            let draft = try #require(EmbeddedFormula.studioDraft(for: type,
                parameterValues: type.defaultFormulaParams(), mandelboxScale: 2.8))
            #expect(draft.shaderContract != nil)
            #expect(!draft.functionStem.hasPrefix("Studio"))
            let source = try CustomShaderCompiler.synthesizeSource(fractal: draft, spaceWarp: nil)
            #expect(source.components(separatedBy: "float DE_\(draft.functionStem)_Dist(").count == 2)
            #expect(source.contains("#define THRESHOLD_SELECTED_FORMULA 1"))
            if type == .boxFoldMandelbulb {
                #expect(source.contains("float DE_Mandelbulb_Dist("))
            } else if type != .kleinian {
                #expect(!source.contains("float DE_Kleinian_Dist("))
            }
            let decoded = try JSONDecoder().decode(EmbeddedFormula.self, from: JSONEncoder().encode(draft))
            #expect(decoded.shaderContract == draft.shaderContract)
            #expect(decoded.sourceHash == draft.sourceHash)
        }
    }

    @Test("Source dependency identity changes compilation identity")
    func dependencyIdentity() {
        var formula = FractalPrimitiveKind.sphere.formula
        let legacyHash = formula.sourceHash
        formula.shaderContract = FormulaShaderContract()
        let standaloneHash = formula.sourceHash
        #expect(standaloneHash != legacyHash)
        formula.shaderContract?.dependencies = [.mandelbulb]
        #expect(formula.sourceHash != standaloneHash)
    }

    @Test("Built-in and portable descriptors apply identical polar motion")
    func portableParameterMotion() throws {
        for type in FractalModelType.selectableCases where type != .custom {
            var native = type.defaultFormulaParams()
            let formula = try #require(EmbeddedFormula.studioDraft(for: type,
                parameterValues: native, mandelboxScale: 2.8))
            let restored = try JSONDecoder().decode(EmbeddedFormula.self, from: JSONEncoder().encode(formula))
            var portable = native
            type.descriptor.applyPolarRotation(into: &native, accum: 0.73)
            let descriptor = CustomFractalDescriptor(formula: restored)
            #expect(descriptor.declaredMarchProfile == type.deMarchProfile)
            descriptor.applyPolarRotation(into: &portable, accum: 0.73)
            #expect(descriptor.supportedEffectTags.contains(.polarRotation) == type.descriptor.supportedEffectTags.contains(.polarRotation))
            for index in 0..<16 {
                #expect(FormulaCatalog.getParam(native, index: index) == FormulaCatalog.getParam(portable, index: index))
            }
        }
    }

}
