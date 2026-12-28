//
//  FramePacingTracker.swift
//  Threshold
//
//  Presentation-based frame pacing statistics. When Metal supplies no usable
//  presentation timestamps, only the live FPS readout falls back to render
//  completions. Gap and hitch diagnostics always measure actual presentations.
//

import Foundation

struct FramePacingSnapshot: Equatable, Sendable {
    var fps: Double = 0
    var fpsIsRenderRate = false
    var frameGapP95Ms: Double = 0
    var frameGapP99Ms: Double = 0
    var maximumFrameGapMs: Double = 0
    var hitchCount: Int = 0
    var sampleCount: Int = 0
    /// Populated only by `recordPresentation` for the frame just recorded.
    /// A plain `snapshot()` is an aggregate and leaves these event fields clear.
    var lastFrameGapMs: Double = 0
    var didRecordHitch: Bool = false
}

/// Keep roughly one second of intervals for the live number. The 240-frame
/// percentile history can take tens of seconds to turn over on a heavy scene.
private struct RecentFrameRate: Sendable {
    private var times: [TimeInterval] = []
    private var first = 0
    var last: TimeInterval { times.last ?? 0 }

    mutating func record(at time: TimeInterval) {
        guard time.isFinite, time > last else { return }
        if time - last > 2 {
            times.removeAll(keepingCapacity: true)
            first = 0
        }
        times.append(time)
        // Keep one sample just outside the window to measure the first gap.
        while first + 1 < times.count, time - times[first + 1] >= 1 { first += 1 }
        // Compact occasionally instead of shifting the array on every frame.
        if first >= 240 {
            times.removeFirst(first)
            first = 0
        }
    }

    var fps: Double {
        guard first + 1 < times.count else { return 0 }
        return Double(times.count - first - 1) / (last - times[first])
    }
}

struct FramePacingTracker: Sendable {
    private static let maximumRetainedSamples = 240
    private static let absoluteHitchThresholdMs = 33.3

    private var presentations = RecentFrameRate()
    /// The rendered ones among them.
    private var renderedPresentations = RecentFrameRate()
    /// Whether the FPS readout counts generated frames. On the Mac it counts
    /// every frame that reaches the screen, as it did before iPhone and iPad
    /// got interpolation: counting rendered frames only halved the readout of
    /// an unchanged scene (82 read 41) and looked like a slowdown. iPhone and
    /// iPad count rendered frames, with "×2" beside the render path.
    var fpsCountsGeneratedFrames: Bool = {
        #if os(macOS)
        true
        #else
        false
        #endif
    }()
    private var completions = RecentFrameRate()
    /// Rolling window in arrival order (a ring once full) plus the same samples
    /// kept sorted, so the per-frame median and the percentile snapshot are
    /// lookups instead of a sort of the whole window on every presented frame.
    private var frameGapsMs: [Double] = []
    private var oldestIndex = 0
    private var sortedGapsMs: [Double] = []
    private var cumulativeHitchCount = 0

    mutating func recordRenderCompletion(at time: TimeInterval) {
        completions.record(at: time)
    }

    /// `generated` marks a frame made by interpolation: it closes a gap on
    /// screen, but is not a rendered frame.
    mutating func recordPresentation(at presentedTime: TimeInterval, generated: Bool = false) -> FramePacingSnapshot {
        let lastPresentedTime = presentations.last
        guard presentedTime.isFinite, presentedTime > lastPresentedTime else { return snapshot() }
        presentations.record(at: presentedTime)
        if !generated { renderedPresentations.record(at: presentedTime) }
        guard lastPresentedTime > 0 else { return snapshot() }
        let gapMs = (presentedTime - lastPresentedTime) * 1_000.0
        guard gapMs.isFinite, gapMs > 0 else { return snapshot() }

        // A frame after wake/backgrounding should not poison the rolling window.
        // It is still a visible discontinuity, so account for it as one hitch.
        if gapMs > 2_000 {
            cumulativeHitchCount += 1
            frameGapsMs.removeAll(keepingCapacity: true)
            sortedGapsMs.removeAll(keepingCapacity: true)
            oldestIndex = 0
            return snapshot(
                maximumOverride: gapMs,
                lastFrameGapMs: gapMs,
                didRecordHitch: true
            )
        }

        let previousMedian = percentile(sortedGapsMs, 0.5)
        let relativeThreshold = previousMedian > 0 ? previousMedian * 2.0 : 0
        let didRecordHitch = gapMs > max(Self.absoluteHitchThresholdMs, relativeThreshold)
        if didRecordHitch {
            cumulativeHitchCount += 1
        }

        if frameGapsMs.count < Self.maximumRetainedSamples {
            frameGapsMs.append(gapMs)
        } else {
            sortedGapsMs.remove(at: insertionIndex(of: frameGapsMs[oldestIndex]))
            frameGapsMs[oldestIndex] = gapMs
            oldestIndex = (oldestIndex + 1) % Self.maximumRetainedSamples
        }
        sortedGapsMs.insert(gapMs, at: insertionIndex(of: gapMs))
        return snapshot(
            maximumOverride: nil,
            lastFrameGapMs: gapMs,
            didRecordHitch: didRecordHitch
        )
    }

    func snapshot(at now: TimeInterval? = nil) -> FramePacingSnapshot {
        var result = snapshot(maximumOverride: nil, lastFrameGapMs: 0, didRecordHitch: false)
        // A single missed presentation is common. Prefer the display clock
        // until a whole window passes without a fresh timestamp.
        let latest = now ?? max(presentations.last, completions.last)
        if result.fps == 0 || latest - presentations.last > 1 {
            result.fps = latest - completions.last <= 1 ? completions.fps : 0
            result.fpsIsRenderRate = result.fps > 0
        }
        return result
    }

    private func snapshot(
        maximumOverride: Double?,
        lastFrameGapMs: Double,
        didRecordHitch: Bool
    ) -> FramePacingSnapshot {
        guard !frameGapsMs.isEmpty else {
            return FramePacingSnapshot(
                maximumFrameGapMs: maximumOverride ?? 0,
                hitchCount: cumulativeHitchCount,
                lastFrameGapMs: lastFrameGapMs,
                didRecordHitch: didRecordHitch
            )
        }

        return FramePacingSnapshot(
            fps: (fpsCountsGeneratedFrames ? presentations : renderedPresentations).fps,
            frameGapP95Ms: percentile(sortedGapsMs, 0.95),
            frameGapP99Ms: percentile(sortedGapsMs, 0.99),
            maximumFrameGapMs: max(maximumOverride ?? 0, sortedGapsMs.last ?? 0),
            hitchCount: cumulativeHitchCount,
            sampleCount: frameGapsMs.count,
            lastFrameGapMs: lastFrameGapMs,
            didRecordHitch: didRecordHitch
        )
    }

    /// First index whose sample is not below `value`: where `value` is inserted,
    /// and where a sample known to be in the window is found.
    private func insertionIndex(of value: Double) -> Int {
        var low = 0
        var high = sortedGapsMs.count
        while low < high {
            let middle = (low + high) / 2
            if sortedGapsMs[middle] < value { low = middle + 1 } else { high = middle }
        }
        return low
    }

    private func percentile(_ sorted: [Double], _ percentile: Double) -> Double {
        guard !sorted.isEmpty else { return 0 }
        guard sorted.count > 1 else { return sorted[0] }
        let position = Double(sorted.count - 1) * percentile
        let lower = Int(position.rounded(.down))
        let upper = min(lower + 1, sorted.count - 1)
        let fraction = position - Double(lower)
        return sorted[lower] + (sorted[upper] - sorted[lower]) * fraction
    }
}
