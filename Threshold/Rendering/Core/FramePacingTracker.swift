//
//  FramePacingTracker.swift
//  Threshold
//
//  Presentation-based frame pacing statistics. Unlike the simulation delta used
//  by the renderer, these samples come from CAMetalDrawable.presentedTime and
//  therefore include main-thread stalls, drawable starvation, and GPU overruns.
//

import Foundation

struct FramePacingSnapshot: Equatable, Sendable {
    var fps: Double = 0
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

struct FramePacingTracker: Sendable {
    private static let maximumRetainedSamples = 240
    private static let absoluteHitchThresholdMs = 33.3

    private var lastPresentedTime: TimeInterval?
    /// Rolling window in arrival order (a ring once full) plus the same samples
    /// kept sorted, so the per-frame median and the percentile snapshot are
    /// lookups instead of a sort of the whole window on every presented frame.
    private var frameGapsMs: [Double] = []
    private var oldestIndex = 0
    private var sortedGapsMs: [Double] = []
    private var cumulativeHitchCount = 0

    mutating func recordPresentation(at presentedTime: TimeInterval) -> FramePacingSnapshot {
        guard presentedTime.isFinite, presentedTime > 0 else { return snapshot() }
        defer { lastPresentedTime = presentedTime }

        guard let lastPresentedTime else { return snapshot() }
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

    func snapshot() -> FramePacingSnapshot {
        snapshot(maximumOverride: nil, lastFrameGapMs: 0, didRecordHitch: false)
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

        // Summed in arrival order, as before the ring, so the mean is unchanged.
        var sum = 0.0
        for offset in 0..<frameGapsMs.count {
            sum += frameGapsMs[(oldestIndex + offset) % frameGapsMs.count]
        }
        let meanGap = sum / Double(frameGapsMs.count)
        return FramePacingSnapshot(
            fps: meanGap > 0 ? 1_000.0 / meanGap : 0,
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
