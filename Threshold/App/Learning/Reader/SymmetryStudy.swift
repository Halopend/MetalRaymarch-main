/// A regular tetrahedron appears in both lists. Always use its simplex
/// example so the relationship between A₃ and S₄ is visible on entry.
enum GroupExample: Hashable {
    case simplex(RegularSimplex)
    case otherSolid(PlatonicSolid)

    init(solid: PlatonicSolid) {
        self = solid == .tetrahedron ? .simplex(.tetrahedron) : .otherSolid(solid)
    }

    static let choices = RegularSimplex.allCases.map(Self.simplex) +
        PlatonicSolid.allCases.filter { $0 != .tetrahedron }.map(Self.otherSolid)

    var notation: String {
        switch self {
        case .simplex(let shape):
            guard let group = shape.reflectionGroup else { return shape.permutationGroup }
            return "\(group) ≅ \(shape.permutationGroup)"
        case .otherSolid(let solid): return solid.reflectionGroup
        }
    }
}

/// Local examples only. Passing a value to a new page never hands the
/// lesson a live renderer or a binding into the scene.
struct SymmetryStudy {
    private(set) var topic: SymmetryTopic
    var simplex: RegularSimplex
    var cellFigure: CellFigure = .regular(.tesseract)
    var cross: CrossPolytope = .octahedron
    var solid: PlatonicSolid
    var sample: SpaceWarpOpValue
    var notation: GroupExample

    init(topic: SymmetryTopic = .symmetry, solid: PlatonicSolid = .tetrahedron,
         reading: SchlafliReading? = nil) {
        self.topic = topic
        self.simplex = topic == .simplexes && solid == .tetrahedron ? .tetrahedron : .triangle
        self.solid = reading?.solid ?? solid
        self.sample = reading?.studyExample ?? warpOp(.coxeter, p1: 4, p2: 3)
        self.notation = GroupExample(solid: self.solid)
    }

    mutating func explain(_ example: GroupExample) {
        notation = example
        topic = .notation
    }

    mutating func open(_ other: SymmetryTopic) {
        switch (topic, other) {
        case (.symmetry, .simplexes): simplex = .triangle
        case (.chambers, .simplexes): simplex = .tetrahedron
        case (.simplexes, .chambers): solid = .tetrahedron
        case (.simplexes, .cells): cellFigure = .regular(.fiveCell)
        case (.cross, .cells): cellFigure = .regular(.sixteenCell)
        case (.cells, .simplexes): simplex = .fiveCell
        case (.cells, .cross): cross = .sixteenCell
        case (.cellChambers, .chambers): solid = cellFigure.solid
        case (.chambers, .cellChambers):
            if cellFigure.solid != solid,
               let shape = RegularPolychoron.allCases.first(where: { $0.cellShape == solid }) {
                cellFigure = .regular(shape)
            }
        case (.simplexes, .notation), (.building, .notation): notation = .simplex(simplex)
        case (.chambers, .notation), (.duals, .notation): notation = GroupExample(solid: solid)
        case (.notation, .simplexes):
            if case let .simplex(value) = notation { simplex = value }
        case (.notation, .chambers):
            if case let .otherSolid(value) = notation { solid = value }
            else { solid = .tetrahedron }
        case (.chambers, .coxeter):
            sample = warpOp(.coxeter, p1: Float(solid.p), p2: Float(solid.q))
        case (.coxeter, .chambers):
            if let cell = SchlafliReading(sample).solid { solid = cell }
        default: break
        }
        topic = other
    }
}

extension SchlafliReading {
    /// Use the effective orders including the fixed Space Cut and the
    /// renderer’s validation of r. The sample gets its own identity and values.
    var studyExample: SpaceWarpOpValue {
        warpOp(.coxeter, p1: Float(p), p2: Float(q), axis: [Float(r ?? 0), 1, 0])
    }
}
