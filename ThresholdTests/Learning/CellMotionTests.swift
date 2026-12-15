import Foundation
import simd
import Testing
@testable import Threshold

@Suite("Cell animation")
struct CellMotionTests {
    @Test("Play all resumes only the selected planes and leaves running clocks untouched")
    func playAll() throws {
        var planes = CellPlanes(dimension: 4)
        let hidden = planes.horizontal, a = CellPlane(0, 1), b = planes.vertical
        planes[hidden].seek(45, at: 0)
        planes.replace(hidden, with: a, at: 0)
        planes[a].seek(10, at: 0)
        let step = try #require(PlanePlayback.speeds.firstIndex { $0.fraction == "π/9" })
        planes[b].setSpeedStep(step, at: 0)
        planes[b].reverse(at: 0)
        #expect(!planes.allPlaying)

        planes.play(at: 5)
        #expect(planes.allPlaying)
        #expect(planes.unused.allSatisfy { !planes[$0].isPlaying })
        #expect(planes.turns(at: 6).map(\.degrees) == [40, 340])

        planes[b].setPlaying(false, at: 6)
        #expect(planes.isPlaying && !planes.allPlaying)
        let running = planes[a]
        planes.play(at: 8)
        #expect(planes.allPlaying && planes[a] == running)
        #expect(planes.turns(at: 9).map(\.degrees) == [130, 320])
    }

    @Test("A drag offsets live angles without stopping the other planes")
    func drag() throws {
        var planes = CellPlanes(dimension: 6)
        let a = planes.horizontal, b = planes.vertical, c = CellPlane(2, 3)
        planes.add(c)
        planes[b].reverse(at: 0)
        let step = try #require(PlanePlayback.speeds.firstIndex { $0.fraction == "π/18" })
        planes[c].setSpeedStep(step, at: 0)
        planes.play(at: 0)
        planes.drag(by: CGSize(width: 40, height: 0), at: 1)
        #expect(planes.turns(at: 2).map(\.degrees) == [90, 300, 20])
        planes[a].setPlaying(false, at: 2)
        #expect(planes.turns(at: 3).map(\.degrees) == [90, 270, 30])
        planes.pause(at: 4)
        #expect(!planes.isPlaying)
        #expect(planes.turns(at: 60).map(\.degrees) == [90, 240, 40])
        planes.play(at: 60)
        #expect(planes.turns(at: 61).map(\.degrees) == [120, 210, 50])
        planes.reset()
        #expect(planes.turns(at: 61).allSatisfy { $0.degrees == 0 })
        #expect(planes[b].reversed && planes[c].speed.degreesPerSecond == 10)
    }

    @Test("Playback follows a plane when reassigned and stops when hidden")
    func assignment() {
        var planes = CellPlanes(dimension: 4)
        let a = planes.horizontal, b = planes.vertical, c = CellPlane(0, 1)
        planes[a].setPlaying(true, at: 0)
        planes.replace(a, with: b, at: 1)
        #expect(planes.turns(at: 2).map(\.degrees) == [0, 60])
        planes.replace(a, with: c, at: 3)
        #expect(!planes.isPlaying)
        planes.add(a)
        #expect(planes.turns(at: 8).map(\.degrees) == [0, 0, 90])
        planes[a].setPlaying(true, at: 8)
        planes.remove(a)
        #expect(!planes.isPlaying && planes.order == [b, c])
    }

    @Test("Every available plane can turn together, once and in order", arguments: CellFigure.dimensions)
    func allPlanes(_ dimension: Int) throws {
        var planes = CellPlanes(dimension: dimension)
        for plane in planes.choices { planes.add(plane) }
        planes.remove(planes.horizontal)
        planes.add(CellPlane(0, dimension))
        #expect(planes.unused.isEmpty)
        #expect(planes.order.count == dimension * (dimension - 1) / 2)

        let mesh = CellFigure.regular(.tesseract).resized(to: dimension).mesh
        var vertices = mesh.vertices
        try #require(PlanePlayback.speeds.count >= planes.order.count)
        for (index, plane) in planes.order.enumerated() {
            planes[plane].setSpeedStep(index, at: 0)
            let angle = PlanePlayback.speeds[index].degreesPerSecond * .pi / 180
            // Independent reference: rotate vertices directly in native space.
            for i in vertices.indices {
                let a = vertices[i][plane.first], b = vertices[i][plane.second]
                vertices[i][plane.first] = a * cos(angle) - b * sin(angle)
                vertices[i][plane.second] = a * sin(angle) + b * cos(angle)
            }
        }
        planes.play(at: 0)
        let actual = CellProjection(mesh: mesh, cell: 0, turns: planes.turns(at: 1))
        let expected = CellProjection.project(vertices, onto: mesh.basis)
        #expect(zip(actual.points, expected).allSatisfy { simd_distance($0, $1) < 1e-10 })
    }
}
