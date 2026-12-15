import Foundation

/// One plane's angle in degrees, sampled against a caller-supplied monotonic
/// clock. Only edits move the time origin, so skipped frames cause no drift.
struct PlanePlayback: Equatable, Sendable {
    private static func piFraction(_ numerator: Int, _ denominator: Int) -> String {
        guard numerator != 0 else { return "0" }
        var a = numerator, b = denominator
        while b != 0 { (a, b) = (b, a % b) }
        let n = numerator / a, d = denominator / a
        let multiple = n == 1 ? "π" : "\(n)π"
        return d == 1 ? multiple : "\(multiple)/\(d)"
    }

    private static let stepsPerHalfTurn = 24
    static let angleStep = 180.0 / Double(stepsPerHalfTurn)
    private static let angleLabels = (0...(2 * stepsPerHalfTurn)).map {
        piFraction($0, stepsPerHalfTurn)
    }

    /// Only the slider snaps. Dragging and playback can land between ticks.
    static func angleFraction(_ degrees: Double) -> String {
        let step = Int((degrees / angleStep).rounded())
        let label = angleLabels[step]
        return degrees == Double(step) * angleStep ? label : "≈" + label
    }

    struct Speed: Sendable {
        let fraction: String
        let degreesPerSecond: Double

        // Convert π rad/s into the clock's units without rounding fractional degrees.
        init(_ numerator: Int, _ denominator: Int) {
            fraction = PlanePlayback.piFraction(numerator, denominator)
            degreesPerSecond = 180 * Double(numerator) / Double(denominator)
        }
    }

    // Finer steps near zero preserve slow turns while keeping the labels simple.
    static let speeds: [Speed] = [
        .init(1, 180), .init(1, 90), .init(1, 60), .init(1, 36), .init(1, 30),
        .init(1, 24), .init(1, 18), .init(1, 15), .init(1, 12), .init(1, 10),
        .init(1, 9), .init(1, 8), .init(1, 6), .init(1, 5), .init(1, 4),
        .init(1, 3), .init(3, 8), .init(2, 5), .init(5, 12), .init(1, 2),
        .init(7, 12), .init(3, 5), .init(5, 8), .init(2, 3), .init(3, 4),
        .init(4, 5), .init(5, 6), .init(7, 8), .init(11, 12), .init(1, 1)
    ]
    private static let defaultStep = speeds.firstIndex { $0.degreesPerSecond == 30 }!

    private(set) var speedStep = defaultStep
    var speed: Speed { Self.speeds[speedStep] }
    var signedFraction: String { reversed ? "−" + speed.fraction : speed.fraction }
    private(set) var reversed = false
    private var startAngle = 0.0
    private var startedAt: TimeInterval?

    var isPlaying: Bool { startedAt != nil }

    func angle(at time: TimeInterval) -> Double {
        guard let startedAt, time > startedAt else { return startAngle }
        let travel = (time - startedAt) * speed.degreesPerSecond
        return Self.wrapped(startAngle + (reversed ? -travel : travel))
    }

    mutating func setPlaying(_ playing: Bool, at time: TimeInterval) {
        guard isPlaying != playing else { return }
        startAngle = angle(at: time)
        startedAt = playing ? time : nil
    }

    mutating func setSpeedStep(_ step: Int, at time: TimeInterval) {
        guard Self.speeds.indices.contains(step), speedStep != step else { return }
        seek(angle(at: time), at: time)
        speedStep = step
    }

    mutating func reverse(at time: TimeInterval) {
        seek(angle(at: time), at: time)
        reversed.toggle()
    }

    mutating func seek(_ degrees: Double, at time: TimeInterval) {
        guard degrees.isFinite else { return }
        // Preserve the slider's right endpoint until the next turn.
        startAngle = degrees == 360 ? 360 : Self.wrapped(degrees)
        if isPlaying { startedAt = time }
    }

    mutating func reset() {
        startAngle = 0
        startedAt = nil
    }

    private static func wrapped(_ degrees: Double) -> Double {
        let remainder = degrees.truncatingRemainder(dividingBy: 360)
        return remainder < 0 ? remainder + 360 : remainder
    }
}
