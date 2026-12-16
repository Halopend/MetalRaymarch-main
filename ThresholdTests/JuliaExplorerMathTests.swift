import Testing
import simd
@testable import Threshold

@Suite("Julia explorer")
struct JuliaExplorerMathTests {
    private typealias Explorer = JuliaExplorerMath
    private typealias Point = Explorer.Point

    @Test("The sphere preserves complex coordinates, including steps outside the map")
    func sphere() {
        #expect(Explorer.onSphere(.zero) == [0, -1, 0])
        #expect(Explorer.onSphere([1, 0]) == [1, 0, 0])
        #expect(Explorer.onSphere([0, 1]) == [0, 0, -1])
        #expect(Explorer.onSphere([4, 0]).y == 15.0 / 17.0)
        for z in Explorer.orbit(seed: .zero, c: Explorer.Preset.study.c, steps: 96).points {
            let p = Explorer.onSphere(z)
            #expect(abs(simd_length_squared(p) - 1) < 1e-12)
            #expect(abs(p.x / (1 - p.y) - z.x) < 1e-10)
            #expect(abs(-p.z / (1 - p.y) - z.y) < 1e-10)
        }
    }

    @Test("The table starts at z₁ and the trace starts at z₀")
    func fiveSteps() {
        let c = Explorer.Preset.study.c
        let orbit = Explorer.orbit(seed: .zero, c: c, steps: Explorer.detailSteps)
        #expect(orbit.escapeStep == 11)
        #expect(orbit.points.count == 12)
        #expect(orbit.points.first == .zero)
        #expect(orbit.firstFive == Array(orbit.points[1...5]))
        #expect(orbit.firstFive.first == c)
        #expect(abs(orbit.firstFive[4].x + 0.8351299311378109) < 1e-12)
        #expect(abs(orbit.firstFive[4].y - 0.8254239672066883) < 1e-12)
    }

    @Test("Radius four takes another step and later table values stay off the escaped path")
    func cutoff() {
        let orbit = Explorer.orbit(seed: Point(2, 0), c: .zero, steps: Explorer.liveSteps)
        #expect(orbit.escapeStep == 2)
        #expect(orbit.points == [Point(2, 0), Point(4, 0), Point(16, 0)])
        #expect(orbit.firstFive.map(\.x) == [4, 16, 256, 65536, 4294967296])
        #expect(Explorer.escapeStep(seed: Point(2, 0), c: .zero, steps: 2) == 2)
        #expect(Explorer.escapeStep(seed: Point(2, 0), c: .zero, steps: 1) == nil)
    }

    @Test("Unresolved samples can still escape in the longer preview")
    func detailLimit() {
        let c = Point(0.355, 0.355)
        let live = Explorer.orbit(seed: .zero, c: c, steps: Explorer.liveSteps)
        let detail = Explorer.orbit(seed: .zero, c: c, steps: Explorer.detailSteps)
        #expect(live.escapeStep == nil)
        #expect(live.points.count == 17)
        #expect(detail.escapeStep == 29)
        #expect(detail.points.starts(with: live.points))
        #expect(live.firstFive == detail.firstFive)
    }

    @Test("Parameter presets produce their characteristic critical orbits")
    func presets() {
        let disk = Explorer.orbit(seed: .zero, c: Explorer.Preset.disk.c, steps: 96)
        #expect(disk.points.count == 97 && disk.points.allSatisfy { $0 == .zero })
        let basilica = Explorer.orbit(seed: .zero, c: Explorer.Preset.basilica.c, steps: 16)
        #expect(basilica.firstFive.map(\.x) == [-1, 0, -1, 0, -1])
        let rabbit = Explorer.orbit(seed: .zero, c: Explorer.Preset.rabbit.c, steps: 16)
        #expect(abs(rabbit.points[3].x) + abs(rabbit.points[3].y) < 1e-12)
        #expect(Explorer.escapeStep(seed: .zero, c: Explorer.Preset.dust.c, steps: 16) == 11)
    }

    @Test("Dragging and drawing share the same coordinates, with imaginary values increasing upward")
    func coordinates() {
        for plane in [Explorer.Plane.mandelbrot, .mandelbrotFull, .julia] {
            let unit = Point(0.25, 0.125)
            let point = plane.point(at: unit)
            #expect(point.x < plane.center.x && point.y > plane.center.y)
            let error = plane.unit(for: point) - unit
            #expect(abs(error.x) + abs(error.y) < 1e-12)
            #expect(plane.point(at: Point(-1, 2)) == plane.point(at: Point(0, 1)))
            #expect(plane.unit(for: Point(5, 0)).x > 1)
        }
    }

    @Test("Only the seed plane depends on the chosen constant")
    func escapeMaps() {
        let c = Explorer.Preset.dust.c
        for plane in [Explorer.Plane.mandelbrot, .mandelbrotFull, .julia] {
            let map = Explorer.escapeMap(plane: plane, c: c, steps: 16, width: 7, height: 5)
            let disk = Explorer.escapeMap(plane: plane, c: .zero, steps: 16, width: 7, height: 5)
            #expect(map.count == 35)
            #expect((map != disk) == (plane == .julia))
            #expect(map[17] == (plane == .julia ? 11 : 0))
            for (index, value) in map.enumerated() {
                let unit = Point((Double(index % 7) + 0.5) / 7, (Double(index / 7) + 0.5) / 5)
                let p = plane.point(at: unit)
                let orbit = Explorer.orbit(seed: plane == .julia ? p : .zero,
                                           c: plane == .julia ? c : p, steps: 16)
                #expect(Int(value) == (orbit.escapeStep ?? 0))
            }
        }
    }

    @Test("Cancelled maps never publish partial frames")
    func cancelledMap() async {
        let result = await Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return Explorer.escapeMap(plane: .julia, c: .zero, steps: 96, width: 7, height: 5)
        }.value
        #expect(result.isEmpty)
    }
}
