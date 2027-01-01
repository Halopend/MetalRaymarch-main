import Foundation
import Testing
@testable import Threshold

/// Mandelbulb Julia and Box-Fold Mandelbulb were folded into Mandelbulb.
/// Scenes that saved either type must open looking the same.
@Suite("Retired Mandelbulb variants")
struct RetiredMandelbulbVariantTests {
    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try JSONDecoder().decode(type, from: Data(json.utf8))
    }

    @Test("Both retired types decode to Mandelbulb, by name and by raw value")
    func typeAlias() throws {
        for json in [#"["mandelbulbJulia"]"#, #"["boxFoldMandelbulb"]"#, "[5]", "[18]"] {
            #expect(try decode([FractalModelType].self, json) == [.mandelbulb], "\(json)")
        }
        #expect(FractalModelType(rawValue: 5) == nil)
        #expect(FractalModelType(rawValue: 18) == nil)
    }

    @Test("A Mandelbulb Julia scene opens with the Julia toggle on")
    func juliaTurnsOn() throws {
        // The flag is 0 in this file on purpose: the type alone meant Julia.
        let geometry = try decode(GeometryConfig.self, """
        {"fractalType":"mandelbulbJulia","formulaParamValues":[8,4,1,0,0,0,0,0,0,0.25,-0.5,0.75,0,0,0,0]}
        """)
        #expect(geometry.fractalType == .mandelbulb)
        #expect(FormulaCatalog.getParam(geometry.formulaParams, index: 8) == 1)
        #expect(FormulaCatalog.getParam(geometry.formulaParams, index: 9) == 0.25)
        #expect(FormulaCatalog.getParam(geometry.formulaParams, index: 11) == 0.75)
        #expect(geometry.retiredBoxFoldLimit == nil)
    }

    @Test("A Box-Fold Mandelbulb scene opens as Mandelbulb with a Box Fold step last")
    func boxFoldBecomesAStep() throws {
        let state = try decode(SceneState.self, """
        {"geometry":{"fractalType":"boxFoldMandelbulb","formulaParamValues":[8,4,1,0.5]}}
        """)
        #expect(state.geometry.fractalType == .mandelbulb)
        #expect(state.geometry.retiredBoxFoldLimit == nil)
        let step = try #require(state.space.warpStack.last)
        #expect(state.space.warpStack.count == 1)
        #expect(step.kind == .boxFold)
        #expect(step.p1 == 0.5)
        #expect(step.strength == 1)
        #expect(step.p2 == 0)
        #expect(step.axis == SIMD3<Float>(1, 1, 1))
        #expect(step.groupID == nil)
    }

    @Test("A plain Mandelbulb scene is left alone, Julia off")
    func plainMandelbulbUnchanged() throws {
        let state = try decode(SceneState.self, """
        {"geometry":{"fractalType":"mandelbulb","formulaParamValues":[8,4,1,0,0,0,0,0,0,0,0,0,0,0,0,0]}}
        """)
        #expect(state.geometry.fractalType == .mandelbulb)
        #expect(state.space.warpStack.isEmpty)
        #expect(FormulaCatalog.getParam(state.geometry.formulaParams, index: 8) == 0)
        // The cosine form changes the shape, so old scenes must keep it off.
        #expect(FormulaCatalog.getParam(state.geometry.formulaParams, index: 5) == 0)
        // Saved before the toggle existed, so C was zero: it gets the default
        // constant, which is unused until Julia is turned on.
        #expect(FormulaCatalog.getParam(state.geometry.formulaParams, index: 9) == 0.2)
        #expect(FormulaCatalog.getParam(state.geometry.formulaParams, index: 11) == 0.35)
    }

    @Test("An authored Julia constant is kept, including zero with Julia on")
    func authoredConstantKept() throws {
        let zero = try decode(GeometryConfig.self, """
        {"fractalType":"mandelbulb","formulaParamValues":[8,4,1,0,0,0,0,0,1,0,0,0,0,0,0,0]}
        """)
        #expect(FormulaCatalog.getParam(zero.formulaParams, index: 9) == 0)
        let authored = try decode(GeometryConfig.self, """
        {"fractalType":"mandelbulb","formulaParamValues":[8,4,1,0,0,0,0,0,0,0,0.5,0,0,0,0,0]}
        """)
        #expect(FormulaCatalog.getParam(authored.formulaParams, index: 9) == 0)
        #expect(FormulaCatalog.getParam(authored.formulaParams, index: 10) == 0.5)
    }

    @Test("Mandelbulb defaults agree between the descriptor and the catalog")
    func defaultsAgree() {
        let params = FractalModelType.mandelbulb.defaultFormulaParams()
        let expected: [Float] = [8, 4, 1, 0, 0, 0, 0, 0, 0, 0.2, -0.15, 0.35]
        for (index, value) in expected.enumerated() {
            #expect(FormulaCatalog.getParam(params, index: index) == value, "param \(index)")
        }
        #expect(FractalModelType.mandelbulb.supports(.juliaDrift))
    }
}
