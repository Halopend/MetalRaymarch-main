//
//  RetiredSceneFunctionTests.swift
//  ThresholdTests
//
//  The scene-function contract (abi 3, entry `sceneDE`) and its tiled
//  raymarcher were removed. Files and saved scenes that still carry one must
//  be refused by name: never crash, never run as an ordinary fractal.
//

import Testing
import Foundation
@testable import Threshold

@Suite("Retired scene-function effects are refused")
struct RetiredSceneFunctionTests {

    private static let source = "float sceneDE(float3 p, constant float *params, int iterations, float time) { return length(p) - 1.0; }"

    private static func decodeContainer(_ json: String) throws -> EmbeddedFormulaContainer {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("retired-\(UUID().uuidString).threshfx")
        try Data(json.utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        return try EmbeddedFormulaContainer.decode(fromContainerAt: url)
    }

    @Test("A version-2 .threshfx with abi 3 fails to open")
    func currentFileFormat() {
        let json = """
        { "threshfx": 2,
          "effect": { "kind": "fractal", "id": "test.retired", "name": "Old Scene Function",
                      "abi": 3, "entry": "sceneDE",
                      "sceneFunction": { "boundsRadius": 1.5, "stepScale": 0.95 },
                      "source": "\(Self.source)" } }
        """
        #expect(throws: EmbeddedFormula.ValidationError.sceneFunctionNoLongerSupported) {
            try Self.decodeContainer(json)
        }
    }

    @Test("A fractal whose entry is sceneDE fails to open whatever abi it claims")
    func entryNameAlone() {
        let json = """
        { "threshfx": 2,
          "effect": { "kind": "fractal", "id": "test.retired", "name": "Old Scene Function",
                      "abi": 2, "entry": "sceneDE", "source": "\(Self.source)" } }
        """
        #expect(throws: EmbeddedFormula.ValidationError.sceneFunctionNoLongerSupported) {
            try Self.decodeContainer(json)
        }
    }

    @Test("A version-1 .threshfx with shader contract 3 fails to open")
    func legacyFileFormat() {
        let json = """
        { "version": 1,
          "formula": { "schemaVersion": 1, "kind": "fractal", "id": "test.retired",
                       "name": "Old Scene Function", "functionStem": "sceneDE",
                       "metalSource": "\(Self.source)", "params": [],
                       "shaderContract": { "version": 3, "dependencies": [],
                                           "sceneFunction": { "boundsRadius": 1.5, "stepScale": 0.95 } } } }
        """
        #expect(throws: EmbeddedFormula.ValidationError.sceneFunctionNoLongerSupported) {
            try Self.decodeContainer(json)
        }
    }

    @Test("A formula embedded in a saved scene is refused by validation")
    func embeddedPayload() {
        let formula = EmbeddedFormula(
            schemaVersion: EmbeddedFormula.currentSchemaVersion,
            kind: .fractal, id: "test.retired", name: "Old Scene Function", category: "Custom",
            functionStem: "sceneDE", metalSource: Self.source, params: [],
            supportedEffectTagsRaw: [],
            shaderContract: FormulaShaderContract(version: FormulaShaderContract.retiredSceneFunctionVersion))
        #expect(throws: EmbeddedFormula.ValidationError.sceneFunctionNoLongerSupported) {
            try formula.validate()
        }
        #expect(String(describing: EmbeddedFormula.ValidationError.sceneFunctionNoLongerSupported)
                == "Scene-function effects are no longer supported.")
    }
}
