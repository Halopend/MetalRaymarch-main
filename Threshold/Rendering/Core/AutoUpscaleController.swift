//
//  AutoUpscaleController.swift
//  Threshold
//
//  Vision Pro Auto Upscaling: picks the Upscaling stop while Auto Quality
//  holds the frame rate with Render Quality.
//
//  The two settings multiply: the scene is raymarched at
//  (Render Quality × Upscaling)² of the native pixel count. Two controllers
//  reacting to one GPU-time signal would fight, and an upscale change is
//  expensive (an entry build, a few bilinear stand-in frames, a reset of the
//  governor's cost model). So this is a gearbox: the governor
//  (`AdaptiveRenderQualityController`) keeps the throttle, Render Quality,
//  which moves continuously; this picks the gear, the Upscaling stop, and
//  only when Render Quality has sat at one end of its range for a while.
//
//  - Shift down (fewer raymarched pixels, MetalFX reconstructs more) once
//    Render Quality has stayed at or below `downshiftQuality` for
//    `downshiftHold`. Render Quality rises by old stop ÷ new stop in the same
//    frame, so the raymarched pixel count (and the cost) stays about the
//    same while the drawable the scaler fills grows.
//  - Shift up (toward Off) once Render Quality has stayed at its ceiling for
//    `upshiftHold` and the measured GPU time, scaled by the sharper stop's
//    pixel ratio, still clears `upshiftPredictedLoad` of the budget. Render
//    Quality is kept; the cost rises by that ratio.
//  - One stop at a time, at least `shiftCooldown` apart.
//
//  Every threshold is a FIRST GUESS, not tuned on a headset. The knee
//  (`downshiftQuality`) depends on what the upscale's own passes cost, which
//  has not been measured yet: on a cheap scene that fixed cost may outweigh
//  the saving, and a lower knee would be right.
//

import QuartzCore

/// The gearbox thresholds. UNTUNED: first guesses, to calibrate on a Vision Pro.
struct AutoUpscaleTuning: Sendable {
    /// Shift down once the governor holds Render Quality at or below this.
    var downshiftQuality: Float = 0.6
    var downshiftHold: CFTimeInterval = 2.0
    /// Render Quality within this of its ceiling counts as at the ceiling.
    var ceilingTolerance: Float = 0.02
    var upshiftHold: CFTimeInterval = 4.0
    /// Shift up only if the cost predicted at the sharper stop stays below
    /// this multiple of the GPU budget (the governor recovers below 0.85 too).
    var upshiftPredictedLoad: Double = 0.85
    /// Longer than an entry build plus the governor refilling its samples.
    var shiftCooldown: CFTimeInterval = 5.0
    /// A gap this long between updates means the render loop was paused
    /// (headset off): the timers restart rather than shift on stale time.
    var presentationGap: CFTimeInterval = 0.5
}

/// The gearbox's decision: a pure function of its inputs.
enum AutoUpscaleLaw {
    /// Upscaling stops, sharpest (Off) first.
    static var stops: [Float] { QualityConfig.visionUpscaleScaleOptions }

    struct Input {
        /// The stop in use.
        var stop: Float
        /// Render Quality the governor applied this frame.
        var quality: Float
        var ceiling: Float
        /// The governor's filtered GPU time at `quality` and `stop`, if any.
        var gpuMs: Double?
        var budgetMs: Double
        /// How long Render Quality has stayed at or below the knee.
        var lowFor: CFTimeInterval
        /// How long Render Quality has stayed at its ceiling.
        var highFor: CFTimeInterval
        var sinceShift: CFTimeInterval
    }

    struct Shift: Equatable, Sendable {
        var stop: Float
        /// Render Quality to continue from.
        var quality: Float
    }

    static func index(of stop: Float) -> Int {
        let nearest = QualityConfig.nearestVisionUpscaleScaleOption(stop)
        return stops.firstIndex(of: nearest) ?? 0
    }

    /// The shift to make now, or nil to hold.
    static func nextShift(_ input: Input, tuning: AutoUpscaleTuning) -> Shift? {
        guard input.sinceShift >= tuning.shiftCooldown,
              input.stop.isFinite, input.stop > 0, input.quality.isFinite, input.quality > 0 else { return nil }
        let i = index(of: input.stop)
        let current = stops[i]
        if input.lowFor >= tuning.downshiftHold, i + 1 < stops.count {
            let next = stops[i + 1]
            return Shift(stop: next, quality: min(input.ceiling, input.quality * current / next))
        }
        if input.highFor >= tuning.upshiftHold, i > 0,
           let gpuMs = input.gpuMs, gpuMs.isFinite, gpuMs > 0, input.budgetMs > 0 {
            let next = stops[i - 1]
            let ratio = Double(next / current)
            // All of the cost is taken to scale with raymarched pixels: an
            // overestimate, which errs toward holding the faster stop.
            let predicted = gpuMs * ratio * ratio
            if predicted / input.budgetMs < tuning.upshiftPredictedLoad {
                return Shift(stop: next, quality: input.quality)
            }
        }
        return nil
    }
}

/// Stateful: one per renderer, `update` once per frame. Not thread-safe; the
/// visionOS `Renderer` actor serializes access.
struct AutoUpscaleController {
    var tuning = AutoUpscaleTuning()

    /// The stop in use while Auto Upscaling runs; nil while it is off, so the
    /// renderer falls back to the stored setting.
    private(set) var stop: Float?
    private var lowSince: CFTimeInterval?
    private var highSince: CFTimeInterval?
    private var lastShift: CFTimeInterval = 0
    private var lastUpdate: CFTimeInterval?

    /// - Parameters:
    ///   - enabled: Auto Quality and Auto Upscaling are both on, and nothing
    ///     (a benchmark sweep, the developer override) has fixed the scale.
    ///   - manualStop: the stored Upscaling setting; the first gear.
    ///   - quality: Render Quality the governor applied this frame.
    ///   - ceiling: the governor's ceiling.
    ///   - gpuMs: the governor's filtered GPU time, if it has one.
    ///   - budgetMs: the governor's GPU budget.
    /// - Returns: the shift to make, if any. The caller hands `quality` back
    ///   to the governor (`AdaptiveRenderQualityController.rebase`).
    mutating func update(enabled: Bool, manualStop: Float, quality: Float, ceiling: Float,
                         gpuMs: Double?, budgetMs: Double, now: CFTimeInterval) -> AutoUpscaleLaw.Shift? {
        guard enabled, now.isFinite else {
            stop = nil
            lowSince = nil
            highSince = nil
            lastUpdate = nil
            return nil
        }
        if let last = lastUpdate, now - last > tuning.presentationGap {
            lowSince = nil
            highSince = nil
        }
        lastUpdate = now
        let current: Float
        if let stop {
            current = stop
        } else {
            // Start from the user's stop, and give the governor a cooldown's
            // worth of frames there before the first shift.
            current = QualityConfig.nearestVisionUpscaleScaleOption(manualStop)
            stop = current
            lastShift = now
        }

        if quality <= tuning.downshiftQuality { lowSince = lowSince ?? now } else { lowSince = nil }
        if quality >= ceiling - tuning.ceilingTolerance { highSince = highSince ?? now } else { highSince = nil }

        let input = AutoUpscaleLaw.Input(
            stop: current, quality: quality, ceiling: ceiling, gpuMs: gpuMs, budgetMs: budgetMs,
            lowFor: lowSince.map { now - $0 } ?? 0,
            highFor: highSince.map { now - $0 } ?? 0,
            sinceShift: now - lastShift)
        guard let shift = AutoUpscaleLaw.nextShift(input, tuning: tuning) else { return nil }
        stop = shift.stop
        lastShift = now
        lowSince = nil
        highSince = nil
        return shift
    }
}
