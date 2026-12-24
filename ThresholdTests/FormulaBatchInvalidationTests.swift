//
//  FormulaBatchInvalidationTests.swift
//  ThresholdTests
//
//  Pins the live-edit invalidation seam: re-registering a custom formula
//  under the SAME id with different params must rebuild the .custom parameter
//  node batch. Before the registration-token fix, ParameterNodeRegistry keyed
//  its cache on the descriptor id alone, so an in-place edit left stale
//  sliders (old names, old ranges) bound to the new formula.
//

import Foundation
import Testing
@testable import Threshold

@Suite("Custom formula batch invalidation", .serialized)
struct FormulaBatchInvalidationTests {

    private func makeFormula(id: String, params: [FormulaParamDescriptor]) -> EmbeddedFormula {
        EmbeddedFormula(
            kind: .fractal,
            id: id,
            name: "Test Formula",
            category: "Tests",
            author: "ThresholdTests",
            formulaDescription: "Invalidation test fixture",
            functionStem: "InvalidationFixture",
            metalSource: """
            FORCE_INLINE float DE_InvalidationFixture_Dist(float3 p, FormulaParams fp) {
                return length(p) - fp.params[0];
            }
            FORCE_INLINE float2 DE_InvalidationFixture(float3 p, FormulaParams fp) {
                return float2(DE_InvalidationFixture_Dist(p, fp), 0.0f);
            }
            """,
            params: params,
            defaultIterations: 1,
            defaultColorIterations: 1,
            supportedEffectTagsRaw: []
        )
    }

    @Test("Opening an embedded DE before the formula picker keeps it out of the built-in types")
    func embeddedFormulaStaysOutOfTypePicker() {
        defer { FormulaCatalog.shared.unregisterEphemeral() }
        let formula = makeFormula(id: "test.picker.embedded", params: [])
        FormulaCatalog.shared.registerEphemeral(formula)
        #expect(FractalModelType.custom.displayName == formula.name)
        #expect(!FractalModelType.custom.descriptor.isSelectableInUI)
        #expect(!FractalModelType.selectableCases.contains(.custom))
        #expect(!FractalFormulaOrder.orderedTypes.contains(.custom))
        #expect(FractalFormulaOrder.orderedTypes.contains(.kleinian))
    }

    @Test("Re-registering the same formula id with edited params rebuilds the node batch")
    func sameIDReRegistrationRebuildsBatch() {
        defer { FormulaCatalog.shared.unregisterEphemeral() }

        let original = makeFormula(id: "test.invalidation.same-id", params: [
            FormulaParamDescriptor(index: 0, name: "Alpha", default: 1.0,
                                   min: 0.0, max: 2.0, step: 0.01),
            FormulaParamDescriptor(index: 2, name: "Flag", default: 1,
                                   min: 0, max: 1, step: 1, isBool: true),
            FormulaParamDescriptor(index: 3, name: "Hidden", default: 0,
                                   min: 0, max: 1, step: 0.01, isHidden: true)
        ])
        FormulaCatalog.shared.registerEphemeral(original)
        let batchBefore = ParameterNodeRegistry.shared.formulaBatch(for: .custom)
        #expect(batchBefore.floatNodeByFormulaIndex[0]?.range == 0.0...2.0)
        #expect(batchBefore.floatNodeByFormulaIndex[1] == nil)
        #expect(batchBefore.allNodes.map(\.name) == ["Alpha", "Flag"])
        #expect(batchBefore.discreteNodes.count == 1)

        // Live edit: SAME id, new param set (renamed slot 0 with a new range,
        // plus a brand-new slot 1).
        let edited = makeFormula(id: "test.invalidation.same-id", params: [
            FormulaParamDescriptor(index: 0, name: "Beta", default: 3.0,
                                   min: 0.5, max: 4.0, step: 0.01),
            FormulaParamDescriptor(index: 1, name: "Gamma", default: 0.25,
                                   min: 0.0, max: 1.0, step: 0.01),
            FormulaParamDescriptor(index: 2, name: "Continuous Flag", default: 0.5,
                                   min: -1, max: 1, step: 0.01)
        ])
        FormulaCatalog.shared.registerEphemeral(edited)

        let batchAfter = ParameterNodeRegistry.shared.formulaBatch(for: .custom)
        #expect(batchAfter.floatNodeByFormulaIndex[0]?.range == 0.5...4.0)
        #expect(batchAfter.floatNodeByFormulaIndex[1] != nil)
        #expect(batchAfter.discreteNodes.isEmpty)
        #expect(batchAfter.floatNodeByFormulaIndex[2]?.range == -1...1)
    }

    @Test("Unregistering the ephemeral formula empties the custom batch")
    func unregisterEmptiesBatch() {
        let formula = makeFormula(id: "test.invalidation.unregister", params: [
            FormulaParamDescriptor(index: 0, name: "Alpha", default: 1.0,
                                   min: 0.0, max: 2.0, step: 0.01)
        ])
        FormulaCatalog.shared.registerEphemeral(formula)
        #expect(ParameterNodeRegistry.shared.formulaBatch(for: .custom)
            .floatNodeByFormulaIndex[0] != nil)

        FormulaCatalog.shared.unregisterEphemeral()
        #expect(FormulaCatalog.shared.customRegistrationToken() == nil)
        #expect(ParameterNodeRegistry.shared.formulaBatch(for: .custom)
            .floatNodeByFormulaIndex.isEmpty)
    }

    @Test("The registration token changes on every registration, even for the same id")
    func tokenChangesOnEveryRegistration() {
        defer { FormulaCatalog.shared.unregisterEphemeral() }

        let formula = makeFormula(id: "test.invalidation.token", params: [
            FormulaParamDescriptor(index: 0, name: "Alpha", default: 1.0,
                                   min: 0.0, max: 2.0, step: 0.01)
        ])
        FormulaCatalog.shared.registerEphemeral(formula)
        let first = FormulaCatalog.shared.customRegistrationToken()
        FormulaCatalog.shared.registerEphemeral(formula)
        let second = FormulaCatalog.shared.customRegistrationToken()
        #expect(first != nil)
        #expect(second != nil)
        #expect(first != second)
    }

    @Test("One registration owns capabilities, defaults, and control batches; captured definitions survive edits")
    func definitionOwnsMetadataAndControls() throws {
        defer { FormulaCatalog.shared.unregisterEphemeral() }
        var original = makeFormula(id: "test.definition", params: [
            FormulaParamDescriptor(index: 0, name: "Size", default: 1, min: 0, max: 2, step: 0.01),
            FormulaParamDescriptor(index: 9, name: "Angle", default: 0.75, min: -2, max: 2, step: 0.01)
        ])
        original.shaderContract = FormulaShaderContract(polarRotation: .angle(index: 9),
            marchProfile: DEMarchProfile(omegaCap: 1.1, hitThresholdScale: 0.25, startDistance: 0.005),
            geometryBindings: FormulaGeometryBindings(minDistance: 0))
        FormulaCatalog.shared.registerEphemeral(original)
        let captured = FormulaCatalog.shared.definition(for: .custom)
        let originalBatch = ParameterNodeRegistry.shared.formulaBatch(for: .custom)
        #expect(captured.metadata.geometryBindings?.minDistance == 0)
        #expect(FractalModelType.custom.deMarchProfile == original.shaderContract?.marchProfile)
        #expect(captured.metadata.supportedEffectTags.contains(.polarRotation))
        #expect(originalBatch.floatNodeByFormulaIndex[0]?.motionStrategy == .smoothDamp)
        #expect(FormulaCatalog.getParam(captured.buildParams(), index: 9) == 0.75)

        var edited = makeFormula(id: original.id, params: [
            FormulaParamDescriptor(index: 0, name: "Radius", default: 4, min: 0, max: 8, step: 0.01)
        ])
        edited.name = "Edited Definition"
        edited.supportedEffectTagsRaw = [EffectTag.polarRotation.rawValue]
        FormulaCatalog.shared.registerEphemeral(edited)
        let current = FormulaCatalog.shared.definition(for: .custom)
        let currentBatch = ParameterNodeRegistry.shared.formulaBatch(for: .custom)
        #expect(current.registrationToken != captured.registrationToken)
        #expect(FractalModelType.custom.displayName == edited.name)
        #expect(current.metadata.geometryBindings == nil)
        #expect(!current.metadata.supportedEffectTags.contains(.polarRotation))
        #expect(currentBatch.floatNodeByFormulaIndex[0]?.motionStrategy == .layerLerp)
        #expect(currentBatch.floatNodeByFormulaIndex[0]?.range == 0...8)
        #expect(FormulaCatalog.getParam(current.buildParams(), index: 0) == 4)
        #expect(FormulaCatalog.getParam(captured.buildParams(), index: 0) == 1)
        #expect(originalBatch.definition.registrationToken == captured.registrationToken)
        #expect(originalBatch.floatNodeByFormulaIndex[0]?.motionStrategy == .smoothDamp)

        FormulaCatalog.shared.unregisterEphemeral()
        #expect(FormulaCatalog.shared.definition(for: .custom).parameters == nil)
        #expect(FractalModelType.custom.displayName == "Custom Formula")
        #expect(ParameterNodeRegistry.shared.formulaBatch(for: .custom).allNodes.isEmpty)
    }

    @Test("Concurrent replacements cannot mix a control revision with another definition")
    func concurrentDefinitionsRemainCoherent() async {
        defer { FormulaCatalog.shared.unregisterEphemeral() }
        let prototype = makeFormula(id: "test.definition.concurrent", params: [])
        await withTaskGroup(of: Void.self) { group in
            for worker in 0..<4 {
                group.addTask {
                    for iteration in 0..<64 {
                        var formula = prototype
                        let value = Float(worker * 64 + iteration)
                        formula.name = "Definition \(value)"
                        formula.params = [FormulaParamDescriptor(index: 0, name: "Size", default: value,
                            min: 0, max: 300, step: 0.01)]
                        FormulaCatalog.shared.registerEphemeral(formula)
                        let definition = FormulaCatalog.shared.definition(for: .custom)
                        #expect(definition.metadata.displayName == definition.parameters?.name)
                        #expect(FormulaCatalog.getParam(definition.metadata.defaultFormulaParams(), index: 0)
                            == definition.parameters?.params.first?.default)
                        let batch = ParameterNodeRegistry.shared.formulaBatch(for: .custom)
                        #expect(batch.floatNodeByFormulaIndex[0]?.spec.defaultValue
                            == batch.definition.parameters?.params.first?.default)
                        #expect(batch.floatNodeByFormulaIndex[0]?.group?.title == batch.definition.metadata.displayName)
                    }
                }
            }
        }
    }

}
