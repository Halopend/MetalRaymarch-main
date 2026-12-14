import CoreGraphics
import Testing
@testable import Threshold

@Suite("Interactive simplex exchanges")
struct SimplexDiagramTests {
    @Test("Pairwise exchanges generate exactly the full symmetry group")
    func exchanges() {
        for (dimension, count) in [1, 2, 6, 24, 120].enumerated() {
            let start = SimplexExchange(dimension: dimension)
            var pending = [start]
            var seen: Set<[Int]> = [start.labels]
            while let state = pending.popLast() {
                for a in state.labels.indices {
                    for b in state.labels.indices where b > a {
                        var next = state
                        next.choose(a)
                        next.choose(b)
                        var expected = state.labels
                        expected.swapAt(a, b)
                        #expect(next.labels == expected)
                        if seen.insert(next.labels).inserted { pending.append(next) }
                    }
                }
            }
            #expect(seen.count == count)
        }
    }

    @Test("The basic mirrors alone reach every arrangement in 3D and 4D")
    func adjacentExchanges() {
        for (dimension, count) in [(3, 24), (4, 120)] {
            let start = SimplexExchange(dimension: dimension)
            var pending = [start]
            var seen: Set<[Int]> = [start.labels]
            while let state = pending.popLast() {
                for mirror in state.generators {
                    let (a, b) = state.generatorLabels(mirror)
                    #expect(a == state.labels[mirror])
                    #expect(b == state.labels[mirror + 1])
                    var next = state
                    next.reflect(mirror)
                    var expected = state.labels
                    expected.swapAt(mirror, mirror + 1)
                    #expect(next.labels == expected)
                    #expect(next.exchanged?.a == mirror)
                    #expect(next.exchanged?.b == mirror + 1)
                    if seen.insert(next.labels).inserted { pending.append(next) }
                }
            }
            #expect(seen.count == count)
        }
    }

    @Test("Each mirror passes through the fixed vertices and bisects the exchanged edge")
    func mirrorSections() {
        for dimension in 1...3 {
            var shape = SimplexExchange(dimension: dimension)
            let points = shape.points(in: CGSize(width: 215, height: 144))
            #expect(shape.mirrorSection(in: points).isEmpty)
            for index in shape.generators {
                shape.reflect(index)
                let section = shape.mirrorSection(in: points)
                #expect(section.count == dimension)
                #expect(section[0].x == (points[index].x + points[index + 1].x) / 2)
                #expect(section[0].y == (points[index].y + points[index + 1].y) / 2)
                for fixed in points.indices where fixed != index && fixed != index + 1 {
                    #expect(section.contains(points[fixed]))
                }
            }
        }
    }

    @Test("Picking the same vertex twice cancels the selection")
    func cancel() {
        var tetrahedron = SimplexExchange(dimension: 3)
        tetrahedron.choose(2)
        #expect(tetrahedron.first == 2)
        tetrahedron.choose(2)
        #expect(tetrahedron.first == nil)
        #expect(tetrahedron.exchanged == nil)
        #expect(tetrahedron.labels == [0, 1, 2, 3])
    }

    @Test("Every projected vertex has its own touch target in a narrow panel")
    func touchTargets() {
        for dimension in 0...4 {
            let size = CGSize(width: 215, height: dimension < 2 ? 66 : 166)
            let points = SimplexExchange(dimension: dimension).points(in: size)
            #expect(points.count == dimension + 1)
            for (index, p) in points.enumerated() {
                #expect(p.x >= 22 && p.x <= size.width - 22)
                #expect(p.y >= 22 && p.y <= size.height - 22)
                for q in points.prefix(index) {
                    #expect(hypot(p.x - q.x, p.y - q.y) >= 44)
                }
            }
        }
    }
}
