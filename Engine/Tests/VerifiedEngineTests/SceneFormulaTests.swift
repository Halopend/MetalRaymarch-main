import Foundation
import Metal
import Testing
@testable import VerifiedEngine

@Suite("A scene's formula")
struct SceneFormulaTests {
    @Test("Every scene opens at its saved values, and changing them compiles nothing")
    func values() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        func files(_ folder: String, _ kind: String) throws -> [URL] { try FileManager.default.contentsOfDirectory(at: root.appending(path: folder), includingPropertiesForKeys: nil).filter { $0.pathExtension == kind } }
        let kleinian = try FormulaFile(contentsOf: root.appending(path: "Engine/Formulas/Kleinian.threshfx"))
        let formulas = SceneFile.formulas(try (files("Engine/Formulas", "threshfx") + files("Threshold/Examples/Formulas/DE", "threshfx")).compactMap { try? FormulaFile(contentsOf: $0, helpers: [kleinian]) })
        let scenes = try files("Threshold/Examples/Scenes", "thresh").compactMap { try? SceneFile(data: Data(contentsOf: $0), formulas: formulas) }
        var withControls = 0
        for file in scenes {
            #expect(SceneCompiler.pack(file.scene(with: [:])) == SceneCompiler.pack(file.scene))
            guard let formula = file.formula, let p = formula.parameters.first else { continue }
            withControls += 1; #expect(file.value(p).isFinite)
            let changed = file.scene(with: [p.index: file.value(p) + 0.25], iterations: file.iterations + 1), before = SceneCompiler.pack(file.scene), after = SceneCompiler.pack(changed)
            #expect(zip(before, after).filter { $0 != $1 }.count == 2, "only the value and the iterations")
            #expect(SceneCompiler.compile(changed).geometrySource == SceneCompiler.compile(file.scene).geometrySource)
        }
        #expect(withControls > 0)
    }
}
