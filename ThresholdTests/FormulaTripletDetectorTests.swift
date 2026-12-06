import Testing
@testable import Threshold

@Suite("Formula XYZ triplet detection")
struct FormulaTripletDetectorTests {
    private func p(_ i: Int, _ name: String, group: String? = nil, bool: Bool = false) -> FormulaParamDescriptor {
        FormulaParamDescriptor(index: i, name: name, default: 0, min: -2, max: 2, step: 0.01,
                               isBool: bool ? true : nil, tripletGroup: group)
    }

    @Test("Pseudo Knightyan's spaced names form a CSize triplet")
    func spacedNames() {
        let t = FormulaTripletDetector.triplets(in: [
            p(0, "CSize X"), p(1, "CSize Y"), p(2, "CSize Z"), p(3, "Size"), p(4, "DEfactor"), p(5, "TwiddleRXY"),
        ])
        #expect(t.count == 1)
        #expect(t.first?.groupName == "CSize")
        #expect([t.first?.x.index, t.first?.y.index, t.first?.z.index] == [0, 1, 2])
    }

    @Test("Dot, underscore and camel-case suffixes all group", arguments: [
        ["Mins.x", "Mins.y", "Mins.z"],
        ["Offset_x", "Offset_y", "Offset_z"],
        ["OffsetX", "OffsetY", "OffsetZ"],
        ["Julia-z", "Julia-x", "Julia-y"],
    ])
    func suffixStyles(names: [String]) {
        let t = FormulaTripletDetector.triplets(in: names.enumerated().map { p($0.offset, $0.element) })
        #expect(t.count == 1)
        #expect(t.first.map { FormulaTripletDetector.axisSplit($0.x.name)?.axis } == 0)
        #expect(t.first.map { FormulaTripletDetector.axisSplit($0.z.name)?.axis } == 2)
    }

    @Test("Words that merely end in x/y/z do not group")
    func noFalsePositives() {
        #expect(FormulaTripletDetector.triplets(in: [p(0, "Max"), p(1, "Fly"), p(2, "Fuzz")]).isEmpty)
        #expect(FormulaTripletDetector.axisSplit("Box") == nil)
        #expect(FormulaTripletDetector.triplets(in: [p(0, "A X"), p(1, "A Y")]).isEmpty)
        #expect(FormulaTripletDetector.triplets(in: [p(0, "A X"), p(1, "A Y"), p(2, "A Z", bool: true)]).isEmpty)
    }

    @Test("An explicit group ties any three params, in index order")
    func explicitGroup() {
        let t = FormulaTripletDetector.triplets(in: [
            p(4, "Fold", group: "Shape"), p(1, "Twist", group: "Shape"), p(7, "Bend", group: "Shape"),
            p(2, "Other"),
        ])
        #expect(t.count == 1)
        #expect(t.first?.groupName == "Shape")
        #expect([t.first?.x.index, t.first?.y.index, t.first?.z.index] == [1, 4, 7])
    }

    @Test("The group= pragma round-trips")
    func pragmaGroup() {
        let source = """
        // @param 0 "Fold" default=0 min=-1 max=1 group=Shape
        // @param 1 "Twist" default=0 min=-1 max=1 group=Shape
        // @param 2 "Bend" default=0 min=-1 max=1 group=Shape
        """
        let parsed = FormulaPragmaParser.parse(source)
        #expect(parsed.diagnostics.isEmpty)
        #expect(parsed.params.allSatisfy { $0.tripletGroup == "Shape" })
        #expect(FormulaPragmaParser.pragmaLines(for: parsed.params).contains("group=Shape"))
        #expect(FormulaTripletDetector.triplets(in: parsed.params).count == 1)
    }
}
