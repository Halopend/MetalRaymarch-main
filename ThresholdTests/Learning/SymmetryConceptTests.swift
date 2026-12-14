import Testing
@testable import Threshold

@Suite("Symmetry encyclopedia")
struct SymmetryConceptTests {
    @Test("The tetrahedron has three basic mirrors and six mirror planes")
    func notation() {
        let example = GroupExample(solid: .tetrahedron)
        #expect(example == .simplex(.tetrahedron))
        #expect(example.notation == "A₃ ≅ S₄")
        #expect(RegularSimplex.tetrahedron.basicMirrors == 3)
        #expect(RegularSimplex.tetrahedron.vertices == 4)
        #expect(RegularSimplex.tetrahedron.mirrorPlanes == 6)
        #expect(RegularSimplex.tetrahedron.order == 24)
        #expect(PlatonicSolid.cube.group.mirrorPlanes == 9)
        #expect(PlatonicSolid.icosahedron.group.mirrorPlanes == 15)
        #expect(GroupExample(solid: .cube).notation == "B₃")
        #expect(GroupExample(solid: .dodecahedron).notation == "H₃")
        #expect(GroupExample.simplex(.point).notation == "S₁")
        #expect(Set(GroupExample.choices).count == GroupExample.choices.count)
    }

    @Test("The notation link follows the illustrated shape across articles")
    func notationContext() {
        var study = SymmetryStudy()
        study.open(.notation)
        #expect(study.notation == .simplex(.tetrahedron))
        for shape in RegularSimplex.allCases {
            study.open(.simplexes)
            study.simplex = shape
            study.open(.notation)
            #expect(study.notation == .simplex(shape))
            #expect(GroupExample.choices.contains(study.notation))
        }
        for solid in PlatonicSolid.allCases {
            study.explain(GroupExample(solid: solid))
            #expect(study.topic == .notation)
            #expect(GroupExample.choices.contains(study.notation))
            study.open(.chambers)
            #expect(study.solid == solid)
            study.open(.notation)
            #expect(study.notation == GroupExample(solid: solid))
        }
    }

    @Test("Cycling in either direction wraps and visits every article exactly once")
    func cycle() {
        let topics = SymmetryTopic.allCases
        var current = SymmetryTopic.symmetry
        var visited = Set<SymmetryTopic>()
        for _ in topics {
            #expect(visited.insert(current).inserted)
            #expect(current.next.previous == current)
            #expect(current.previous.next == current)
            #expect(!current.related.contains(current))
            #expect(Set(current.related).count == 2)
            current = current.next
        }
        #expect(visited == Set(topics))
        #expect(current == .symmetry)
    }

    @Test("The triangle choices are exactly the six rearrangements, closed under composition")
    func triangle() {
        let moves = Set(TriangleMotion.allCases.map(\.labels))
        #expect(moves.count == RegularSimplex.triangle.order)
        #expect(TriangleMotion.turn.labels == [2, 0, 1])
        for motion in TriangleMotion.allCases {
            let labels = motion.labels
            #expect(labels.sorted() == [0, 1, 2])
            if let fixed = motion.fixedSlot {
                #expect(labels.indices.filter { labels[$0] == $0 } == [fixed])
            }
            for other in moves { #expect(moves.contains(other.map { labels[$0] })) }
        }
    }

    @Test("Simplex and chamber counts include reflections and agree on the tetrahedron")
    func groups() {
        let examples = RegularSimplex.allCases
        #expect(examples.map(\.order) == [1, 2, 6, 24, 120])
        #expect(examples.map(\.edges) == [0, 1, 3, 6, 10])
        #expect(examples.map(\.reflectionGroup) == [nil, "A₁", "A₂", "A₃", "A₄"])
        #expect(examples.map(\.permutationGroup) == ["S₁", "S₂", "S₃", "S₄", "S₅"])
        #expect(RegularSimplex.tetrahedron.order == PlatonicSolid.tetrahedron.chamberCount)
        for solid in PlatonicSolid.allCases {
            #expect(solid.chamberCount == solid.dual.chamberCount)
            #expect(solid.reflectionGroup == solid.dual.reflectionGroup)
            #expect(solid.chamberCount == ["A₃": 24, "B₃": 48, "H₃": 120][solid.reflectionGroup])
        }
    }

    @Test("Examples reproduce effective mirror orders while keeping the scene independent")
    func studyCopies() {
        for op in [
            warpOp(.icosahedralCut, strength: 0.2, p1: 3, p2: 5, axis: [4, 1, 0]),
            warpOp(.coxeter, p1: 4, p2: 3, axis: [4, 1, 0]),
            warpOp(.coxeter, p1: 3, p2: 3, axis: [3, 1, 0]),
            warpOp(.coxeter, p1: 4, p2: 4), warpOp(.coxeter, p1: 5, p2: 4)
        ] {
            let reading = SchlafliReading(op)
            var copy = reading.studyExample
            #expect(copy.kind == .coxeter)
            #expect(copy.id != op.id)
            #expect(copy.strength == 1)
            #expect(SchlafliReading(copy) == reading)
            copy.p1 = 8
            #expect(SchlafliReading(op) == reading)
        }
    }
}
