import simd
import Testing
@testable import Threshold

@Suite("Chambers in regular polytopes")
struct CellChamberTests {
    @Test("Each mirror reaches a congruent neighbour and the three mirrors visit every piece",
          arguments: PlatonicSolid.allCases)
    func reflections(_ solid: PlatonicSolid) {
        let vertices = solid.mesh.posed(rest: 0)
        let start = CellPiece(solid: solid)
        #expect(start.vertex == 0 && start.face == 0)
        #expect(start.points(in: vertices)[0] == vertices[0])

        var seen = Set<CellPiece>()
        var pending = [start]
        while let piece = pending.popLast() {
            guard seen.insert(piece).inserted else { continue }
            let p = piece.points(in: vertices)
            #expect(p[3] == .zero)
            for mirror in CellPiece.Mirror.allCases {
                let neighbour = piece.reflected(across: mirror)
                #expect(neighbour.reflected(across: mirror) == piece)
                let q = neighbour.points(in: vertices)
                let i = mirror.rawValue
                #expect(p.indices.filter { p[$0] != q[$0] } == [i])

                // The other two points and the origin span the common wall.
                // Reflecting across it preserves all six edge lengths.
                let normal = simd_normalize(simd_cross(p[(i + 1) % 3], p[(i + 2) % 3]))
                let expected = p[i] - 2 * simd_dot(p[i], normal) * normal
                #expect(simd_distance(q[i], expected) < 1e-10)
                pending.append(neighbour)
            }
        }
        #expect(seen.count == solid.chamberCount)
    }

    @Test("Each tetrahedral piece determines a full chamber in 4D", arguments: RegularPolychoron.allCases)
    func fourDimensions(_ shape: RegularPolychoron) {
        let figure = CellFigure.regular(shape)
        let expected = switch shape {
        case .fiveCell: 120
        case .tesseract, .sixteenCell: 384
        case .twentyFourCell: 1_152
        case .oneHundredTwentyCell, .sixHundredCell: 14_400
        }
        #expect(figure.chambersPerPiece == 1)
        #expect(figure.chamberCount == expected)
    }

    @Test("Chamber counts match vertex permutations or signed axis permutations",
          arguments: CellFigure.dimensions.dropFirst())
    func higherDimensions(_ d: Int) {
        let permutations = (1...d).reduce(1, *)
        let signed = (1 << d) * permutations
        let simplex = CellFigure.higher(.simplex, dimension: d)
        let cube = CellFigure.higher(.hypercube, dimension: d)
        let cross = CellFigure.higher(.cross, dimension: d)
        #expect(simplex.chamberCount == (d + 1) * permutations)
        #expect(cube.chamberCount == signed)
        #expect(cross.chamberCount == signed)
    }

    @Test("The displayed factors give the number of choices from a cell up to a facet")
    func chains() {
        #expect(CellFigure.regular(.tesseract).chamberChoices.isEmpty)
        #expect(CellFigure.higher(.hypercube, dimension: 5).chamberChoices == [2])
        #expect(CellFigure.higher(.simplex, dimension: 8).chamberChoices == [5, 4, 3, 2])
        #expect(CellFigure.higher(.cross, dimension: 8).chamberChoices == [8, 6, 4, 2])
    }
}
