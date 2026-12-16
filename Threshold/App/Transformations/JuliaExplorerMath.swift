/// The XY recurrence used by Julia Step. The longer limit is for inspection
/// only and does not change the scene's iteration budget.
enum JuliaExplorerMath {
    typealias Point = SIMD2<Double>

    static let liveSteps = 16
    static let detailSteps = 96

    enum Preset: String, CaseIterable, Sendable {
        case disk = "Disk"
        case basilica = "Basilica"
        case rabbit = "Rabbit"
        case dust = "Dust"
        case study = "Study point"

        var c: Point {
            switch self {
            case .disk: .zero
            case .basilica: Point(-1, 0)
            case .rabbit: Point(-0.1225611668766536, 0.7448617666197442)
            case .dust: Point(0.35, 0.05)
            case .study: Point(-0.20427, 0.88685)
            }
        }
    }

    enum Plane: Hashable, Sendable {
        case mandelbrot
        case mandelbrotFull
        case julia

        var center: Point { self == .mandelbrot ? Point(-0.65, 0) : .zero }

        var span: Point {
            switch self {
            case .mandelbrot: Point(2.9, 2.52)
            case .mandelbrotFull: Point(4.6, 4)
            case .julia: Point(4.14, 3.6)
            }
        }

        /// Unit coordinates run from the top left to the bottom right.
        /// Positive imaginary values are above the real axis.
        func point(at unit: Point) -> Point {
            let u = Point(min(1, max(0, unit.x)), min(1, max(0, unit.y)))
            return center + (u - 0.5) * Point(span.x, -span.y)
        }

        /// Leave values outside the frame intact for orbit clipping.
        func unit(for point: Point) -> Point {
            (point - center) / Point(span.x, -span.y) + 0.5
        }
    }

    struct Orbit: Sendable {
        /// Includes z₀ and stops at the first escape or the selected limit.
        let points: [Point]
        /// First step with |z| > 4, or nil if none was observed within the limit.
        let escapeStep: Int?
        /// z₁ through z₅. After an early escape these are mathematical
        /// continuations only and are excluded from the plotted path.
        let firstFive: [Point]
    }

    @inline(__always)
    static func next(_ z: Point, c: Point) -> Point {
        Point(z.x * z.x - z.y * z.y + c.x, 2 * z.x * z.y + c.y)
    }

    /// Inverse stereographic projection in RealityKit's Y-up coordinates.
    /// Zero is at the south pole. The unit circle is the equator.
    static func onSphere(_ z: Point) -> SIMD3<Double> {
        let square = z.x * z.x + z.y * z.y
        guard square.isFinite else { return [0, 1, 0] }
        return SIMD3(2 * z.x, square - 1, -2 * z.y) / (square + 1)
    }

    @inline(__always)
    static func escapeStep(seed: Point, c: Point, steps: Int) -> Int? {
        var z = seed
        var step = 0
        let limit = min(steps, detailSteps)
        while true {
            if z.x * z.x + z.y * z.y > 16 { return step }
            if step >= limit { return nil }
            z = next(z, c: c)
            step += 1
        }
    }

    static func orbit(seed: Point, c: Point, steps: Int) -> Orbit {
        let escape = escapeStep(seed: seed, c: c, steps: steps)
        let last = escape ?? min(detailSteps, max(0, steps))
        var values = [seed]
        var z = seed
        for _ in 0..<max(5, last) {
            z = next(z, c: c)
            values.append(z)
        }
        return Orbit(points: Array(values.prefix(last + 1)), escapeStep: escape,
                     firstFive: Array(values.dropFirst().prefix(5)))
    }

    /// Row-major escape times sampled at pixel centres. Every displayed seed
    /// starts inside radius 4, leaving zero available for unresolved samples.
    /// A cancelled render returns an empty array instead of a partial frame.
    static func escapeMap(plane: Plane, c: Point, steps: Int, width: Int, height: Int) -> [UInt8] {
        guard width > 0, height > 0 else { return [] }
        var map = [UInt8](repeating: 0, count: width * height)
        let delta = plane.span / Point(Double(width), -Double(height))
        let first = plane.point(at: .zero) + delta * 0.5
        for row in 0..<height {
            if Task.isCancelled { return [] }
            let imaginary = first.y + Double(row) * delta.y
            for column in 0..<width {
                let pixel = Point(first.x + Double(column) * delta.x, imaginary)
                let escape = plane == .julia
                    ? escapeStep(seed: pixel, c: c, steps: steps)
                    : escapeStep(seed: .zero, c: pixel, steps: steps)
                map[row * width + column] = UInt8(escape ?? 0)
            }
        }
        return map
    }
}
