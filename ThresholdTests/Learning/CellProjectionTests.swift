import Foundation
import simd
import Testing
@testable import Threshold

@Suite("Projected cells")
struct CellProjectionTests {
    @Test("Changing dimensions keeps the regular family and offers only valid shapes")
    func families() {
        #expect(CellFigure.allCases.count == 18)
        for d in CellFigure.dimensions {
            let choices = CellFigure.choices(in: d)
            #expect(choices.count == (d == 4 ? 6 : 3))
            for figure in choices {
                #expect(figure.dimension == d && figure.mesh.dimension == d)
                #expect(figure.resized(to: d) == figure)
                if figure.family != nil {
                    for destination in CellFigure.dimensions {
                        let other = figure.resized(to: destination)
                        #expect(other.family == figure.family && other.resized(to: d) == figure)
                    }
                }
            }
        }
    }

    @Test("Every coordinate pair rotates the native axes before projection", arguments: CellFigure.dimensions)
    func planes(_ d: Int) {
        let choices = CellPlane.choices(in: d)
        #expect(Set(choices).count == d * (d - 1) / 2)
        #expect(Set(choices.map(\.name)).count == choices.count)
        let basis = CellProjection.basis(dimension: d)
        for plane in choices {
            var columns = basis
            plane.rotate(&columns, radians: .pi / 2)
            for axis in 0..<d {
                let expected: SIMD4<Double>
                if axis == plane.first { expected = basis[plane.second] }
                else if axis == plane.second { expected = -basis[plane.first] }
                else { expected = basis[axis] }
                #expect(simd_distance(columns[axis], expected) < 1e-10)
            }
        }
    }

    @Test("Two turns apply in drag order, including when both use the eighth axis")
    func order() {
        let mesh = CellFigure.higher(.cross, dimension: 8).mesh
        var planes = CellPlanes(dimension: 8)
        let old = planes
        planes.replace(planes.horizontal, with: old.vertical, at: 0)
        #expect(planes.horizontal == old.vertical && planes.vertical == old.horizontal)
        planes.replace(planes.vertical, with: old.vertical, at: 0)
        #expect(planes == old)
        let initial = CellProjection(mesh: mesh, cell: 0, planes: planes, rotation: .init())
        let result = CellProjection(mesh: mesh, cell: 0, planes: planes,
                                    rotation: .init(horizontal: 90, vertical: 90))
        // X goes to the eighth axis, which then goes to negative Y.
        let x = mesh.vertices.firstIndex { $0[0] == 1 }!
        let minusY = mesh.vertices.firstIndex { $0[1] == -1 }!
        #expect(simd_distance(result.points[x], initial.points[minusY]) < 1e-10)
    }

    @Test("Disjoint planes turn independently in every dimension", arguments: CellFigure.dimensions)
    func independentPlanes(_ d: Int) {
        let mesh = CellFigure.regular(.tesseract).resized(to: d).mesh
        var planes = CellPlanes(dimension: d)
        let xy = CellPlane(0, 1)
        let lastPair = CellPlane(d - 2, d - 1)
        planes.replace(planes.horizontal, with: xy, at: 0)
        planes.replace(planes.vertical, with: lastPair, at: 0)
        let a = CellProjection(mesh: mesh, cell: 0, planes: planes,
                               rotation: .init(horizontal: 29, vertical: 73))
        planes.replace(planes.vertical, with: xy, at: 0)
        let b = CellProjection(mesh: mesh, cell: 0, planes: planes,
                               rotation: .init(horizontal: 73, vertical: 29))
        #expect(a.points == b.points)
        let single = CellProjection(mesh: mesh, cell: 0, planes: planes,
                                    rotation: .init(horizontal: 73))
        #expect(single.points != b.points)
    }

    @Test("The opening projection keeps distinct vertices separate", arguments: CellFigure.allCases)
    func distinct(_ figure: CellFigure) {
        let mesh = figure.mesh
        let points = CellProjection.project(mesh.vertices, onto: mesh.basis)
        for (i, point) in points.enumerated() {
            #expect(points.prefix(i).allSatisfy { simd_distance($0, point) > 1e-8 })
        }
    }

    @Test("Dragging wraps in both directions and continues from the slider setting")
    func dragAngles() {
        let fromSlider = DiagramRotation(horizontal: 350)
        let right = fromSlider.dragged(by: CGSize(width: 40, height: -60))
        #expect(right == DiagramRotation(horizontal: 20, vertical: 315))
        let left = right.dragged(by: CGSize(width: -40, height: 60))
        #expect(left == fromSlider)
        let split = fromSlider.dragged(by: CGSize(width: 20, height: -30))
            .dragged(by: CGSize(width: 20, height: -30))
        #expect(split == right)
        let vertical = DiagramRotation(horizontal: 360).dragged(by: CGSize(width: 0, height: 40))
        #expect(vertical.horizontal == 360)
        #expect(vertical.vertical == 30)
    }

    @Test("Vertical drag turns the same cell in a second plane", arguments: CellFigure.allCases)
    func tilt(_ figure: CellFigure) {
        let mesh = figure.mesh
        let planes = CellPlanes(dimension: mesh.dimension)
        let cell = mesh.cells.count - 1
        let start = CellProjection(mesh: mesh, cell: cell, planes: planes, rotation: .init(horizontal: 23))
        let tilted = CellProjection(mesh: mesh, cell: cell, planes: planes, rotation: .init(horizontal: 23, vertical: 90))
        #expect(start.points != tilted.points)
        #expect(start.cellVertices == tilted.cellVertices)
        #expect(tilted.points.allSatisfy { simd_length($0) <= 1.000000001 })
    }

    @MainActor
    @Test("The opening view separates each highlighted corner at compact size", arguments: CellFigure.allCases)
    func initialView(_ figure: CellFigure) {
        let planes = CellPlanes(dimension: figure.dimension)
        let diagram = CellDiagram(figure: figure, cell: 0, turns: planes.turns(at: 0),
                                  onDrag: { _ in }, solidRotation: .constant(.init()))
        let camera = diagram.camera(size: CGSize(width: 216, height: 216))
        let view = CellProjection(mesh: figure.mesh, cell: 0, planes: planes, rotation: .init())
        let corners = view.cellVertices.map { camera.pt(view.points[$0]) }
        for (i, a) in corners.enumerated() {
            // Vertex markers are just under seven points across, including the outline.
            #expect(corners.prefix(i).allSatisfy { b in hypot(a.x - b.x, a.y - b.y) > 7 })
        }
    }

    @Test("A turn keeps each point inside the frame and returns to the starting view",
          arguments: CellFigure.allCases)
    func rotation(_ figure: CellFigure) {
        let mesh = figure.mesh
        let planes = CellPlanes(dimension: mesh.dimension)
        let initial = CellProjection(mesh: mesh, cell: 0, planes: planes, rotation: .init())
        let quarter = CellProjection(mesh: mesh, cell: 0, planes: planes, rotation: .init(horizontal: 90))
        #expect(initial.points != quarter.points)
        #expect(initial.cellVertices == quarter.cellVertices)
        for step in 0...24 {
            let result = CellProjection(mesh: mesh, cell: 0, planes: planes, rotation: .init(horizontal: Double(step) * 15))
            #expect(result.points.count == mesh.vertices.count)
            #expect(result.points.allSatisfy { simd_length($0) <= 1.000000001 })
            if step == 24 {
                #expect(zip(initial.points, result.points).allSatisfy { simd_distance($0, $1) < 1e-10 })
            }
        }
    }

    @Test("Selecting a different cell moves only the highlights", arguments: CellFigure.allCases)
    func highlight(_ figure: CellFigure) {
        let mesh = figure.mesh
        let planes = CellPlanes(dimension: mesh.dimension)
        let initial = CellProjection(mesh: mesh, cell: 0, planes: planes, rotation: .init(horizontal: 34))
        let last = CellProjection(mesh: mesh, cell: mesh.cells.count - 1, planes: planes, rotation: .init(horizontal: 34))
        #expect(initial.points == last.points)
        #expect(initial.cellVertices != last.cellVertices)
        for projection in [initial, last] {
            #expect(projection.cellVertices.count == figure.solid.mesh.vertices.count)
            #expect(projection.cellEdges.count == figure.solid.faceCount * figure.solid.p / 2)
            #expect(projection.cellEdges.allSatisfy { a, b in
                projection.cellVertices.contains(a) && projection.cellVertices.contains(b)
            })
        }
    }
}

private extension CellProjection {
    init(mesh: CellMesh, cell: Int, planes: CellPlanes, rotation: DiagramRotation) {
        var sample = planes
        sample[planes.horizontal].seek(rotation.horizontal, at: 0)
        sample[planes.vertical].seek(rotation.vertical, at: 0)
        self.init(mesh: mesh, cell: cell, turns: sample.turns(at: 0))
    }
}
