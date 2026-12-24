import Foundation
import Testing
@testable import Threshold

/// Built-in formulas' labels, layouts and slider ranges in catalog.json.
@Suite("Built-in formula layouts")
struct FormulaCatalogLayoutTests {
    private static let types = FractalModelType.allCases.filter { $0 != .custom }

    private func descriptor(_ type: FractalModelType) throws -> FormulaDescriptor {
        try #require(FormulaCatalog.shared.descriptor(for: type))
    }

    @Test("Every line of a layout is used, and places every control once", arguments: types)
    func layoutsAreValid(type: FractalModelType) throws {
        let descriptor = try descriptor(type)
        guard let lines = descriptor.layout else { return }
        let result = EffectControlLayout.parse(lines.map { "// " + $0 }.joined(separator: "\n"), params: descriptor.params)
        #expect(result.diagnostics.isEmpty)
        let visible = descriptor.params.filter { $0.isHidden != true }.map(\.index).sorted()
        #expect(result.layout.sections.flatMap(\.items).flatMap(\.indices).sorted() == visible)
        // The parser puts a control the layout forgot at the end; none may be.
        let written = lines.joined(separator: "\n")
        for index in visible {
            #expect(written.contains("@param \(index)") || written.contains("x=\(index)") || written.contains("y=\(index)"))
        }
    }

    /// Music, gestures and saved ranges find a parameter by an ID that holds
    /// its name, so a label must never replace the name.
    @Test("Labels leave saved parameter IDs alone")
    func labelsKeepIDs() throws {
        let expected: [(FractalModelType, Int, String, String)] = [
            (.mandelbulb, 1, "formula.1.1.Bailout", "Escape Radius"),
            (.kleinian, 7, "formula.17.7.CrossR", "Cylinder Radius"),
            (.quaternionJulia, 0, "formula.6.0.C.x", "C Real"),
            (.theliPseudoKleinian, 12, "formula.15.12.MnScale", "Menger Scale"),
        ]
        for (type, index, id, name) in expected {
            let node = try #require(ParameterNodeRegistry.shared.node(for: type, formulaIndex: index))
            #expect(node.id == id)
            #expect(node.name == name)
        }
        // The finger bindings of saved scenes name these sets.
        #expect(ParameterNodeRegistry.shared.gestureBindableTriplets(for: .kleinian).map(\.groupName).sorted() == ["Maxs", "Mins"])
        #expect(ParameterNodeRegistry.shared.gestureBindableTriplets(for: .quaternionJulia).map(\.groupName) == ["C"])
    }

    /// Music depth and gesture speed are measured by `min...max`.
    @Test("A narrower slider leaves the parameter's own range alone")
    func sliderRanges() throws {
        let expected: [(FractalModelType, Int, ClosedRange<Float>, ClosedRange<Float>)] = [
            (.mandelbox, 0, 0.05...15, -5...15),
            (.mandelbox, 2, 0.01...8, -5...8),
            (.mandelbulb, 1, 2...16, 1...64),
            (.quaternionJulia, 4, 4...100, 1...100),
            (.theliPseudoKleinian, 12, 1.05...4, 0...4),
        ]
        for (type, index, slider, full) in expected {
            let node = try #require(ParameterNodeRegistry.shared.node(for: type, formulaIndex: index))
            #expect(node.sliderRange == slider)
            #expect(node.range == full)
        }
        for type in Self.types {
            for param in FormulaCatalog.shared.descriptor(for: type)?.params ?? [] {
                #expect(param.min <= param.sliderRange.lowerBound && param.sliderRange.upperBound <= param.max)
                #expect(param.isHidden == true || param.sliderRange.contains(param.default), "\(type) \(param.name)")
            }
        }
    }

    @Test("Menger Sphere starts spherified; a saved file that left it out does not")
    func mengerSphereDefault() throws {
        let type = FractalModelType.mengerSphere
        #expect(FormulaCatalog.getParam(type.defaultFormulaParams(), index: 4) == 1)
        #expect(FormulaCatalog.getParam(type.savedFormulaParams(nil), index: 4) == 0)
        #expect(FormulaCatalog.getParam(type.savedFormulaParams([3, 1, 1, 1]), index: 4) == 0)
        #expect(FormulaCatalog.getParam(type.savedFormulaParams([3, 1, 1, 1, 1]), index: 4) == 1)

        let old = try JSONDecoder().decode(GeometryConfig.self, from: Data(#"{"fractalType":"mengerSphere"}"#.utf8))
        #expect(FormulaCatalog.getParam(old.formulaParams, index: 4) == 0)
    }

    @Test("The Kleinian fold box is one named set of range bars")
    func foldBox() throws {
        let pairs = FormulaRangeDetector.pairs(in: try descriptor(.kleinian).params)
        #expect(pairs == [.init(title: "Fold Box", lower: [0, 1, 2], upper: [4, 5, 6])])
    }
}
