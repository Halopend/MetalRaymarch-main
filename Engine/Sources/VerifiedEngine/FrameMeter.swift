/// Frames a second, time from frame to frame, and the GPU's share of it. It is only told when each frame's GPU work began
/// and ended, so it measures the same way on every device and display.
public struct FrameMeter: Sendable {
    /// Seconds. Averages over the last window, and the longest wait in it.
    public private(set) var frame = 0.0, gpu = 0.0, slowest = 0.0
    public var framesPerSecond: Double { frame > 0 ? 1 / frame : 0 }
    /// How many windows have passed, for whoever wants to know that the numbers are new.
    public private(set) var windows = 0
    private let window: Double
    private var last: Double?, count = 0, frames = 0.0, work = 0.0, longest = 0.0

    /// - Parameter window: how many seconds each average covers.
    public init(window: Double = 0.5) { self.window = window }

    /// A frame whose GPU work ran from `start` to `end`, in seconds on any one clock. With several on their way at once, a
    /// frame's own time starts when the one before it is done.
    public mutating func add(start: Double, end: Double) {
        guard end >= start else { return }
        // After a pause there is no frame to measure from.
        guard let before = last, end > before, end - before < 1 else { if last == nil || end > last! { last = end }; return }
        last = end; count += 1; frames += end - before; work += end - max(start, before); longest = max(longest, end - before)
        guard frames >= window else { return }
        frame = frames / Double(count); gpu = work / Double(count); slowest = longest; windows += 1
        count = 0; frames = 0; work = 0; longest = 0
    }
}
