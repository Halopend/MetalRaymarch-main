//
//  AutoUpscaleController.swift
//  Threshold
//
//  Vision Pro Auto Upscaling: picks the Upscaling stop under Auto Quality.
//
//  The two settings multiply: the scene is raymarched at
//  (Render Quality × Upscaling)² of the native pixel count. Resolution goes
//  first: while a lower stop is left, the renderer locks the governor
//  (`AdaptiveRenderQualityController`, `shedLocked`) so Render Quality stays
//  put, and the governor's wish to shed (`shedPressureDuration`) drives this
//  gearbox down instead. Only at the lowest stop may Render Quality drop
//  (to its 40% floor). Recovery runs the other way: Render Quality climbs
//  back to its ceiling first, then the gearbox shifts up.
//
//  - Shift down (fewer raymarched pixels, MetalFX reconstructs more) once the
//    governor has wanted to shed for `downshiftHold`. Render Quality is kept,
//    so the cost falls by the pixel ratio of the two stops.
//  - Shift up (toward Off) once Render Quality has stayed at its ceiling for
//    `upshiftHold` and the measured GPU time, scaled by the sharper stop's
//    pixel ratio, still clears `upshiftPredictedLoad` of the budget.
//  - One stop at a time; downshifts at least `downshiftCooldown` apart (an
//    entry build plus the governor refilling its samples), upshifts at least
//    `shiftCooldown` after any shift.
//
//  Every threshold is a FIRST GUESS, not tuned on a headset.
//

import QuartzCore

/// The gearbox thresholds. UNTUNED: first guesses, to calibrate on a Vision Pro.
struct AutoUpscaleTuning: Sendable {
    /// Shift down once the governor has wanted to shed for this long.
    var downshiftHold: CFTimeInterval = 1.0
    /// Minimum spacing before a downshift: an entry build plus the governor
    /// settling and refilling its GPU samples at the new stop.
    var downshiftCooldown: CFTimeInterval = 2.0
    /// Render Quality within this of its ceiling counts as at the ceiling.
    var ceilingTolerance: Float = 0.02
    var upshiftHold: CFTimeInterval = 4.0
    /// Shift up only if the cost predicted at the sharper stop stays below
    /// this multiple of the GPU budget (the governor recovers below 0.85 too).
    var upshiftPredictedLoad: Double = 0.85
    /// Minimum spacing before an upshift, after any shift. Longer than the
    /// downshift spacing so a stop is not given back on a lucky few seconds.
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
        /// How long the governor has continuously wanted to shed.
        var pressureFor: CFTimeInterval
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
        guard input.stop.isFinite, input.stop > 0, input.quality.isFinite, input.quality > 0 else { return nil }
        let i = index(of: input.stop)
        let current = stops[i]
        if input.pressureFor >= tuning.downshiftHold, i + 1 < stops.count,
           input.sinceShift >= tuning.downshiftCooldown {
            return Shift(stop: stops[i + 1], quality: input.quality)
        }
        guard input.sinceShift >= tuning.shiftCooldown else { return nil }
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
    private var highSince: CFTimeInterval?
    private var lastShift: CFTimeInterval = 0
    private var lastUpdate: CFTimeInterval?

    /// - Parameters:
    ///   - enabled: Auto Quality and Auto Upscaling are both on, and nothing
    ///     (a benchmark sweep, the developer override) has fixed the scale.
    ///   - manualStop: the stored Upscaling setting; the first gear.
    ///   - quality: Render Quality the governor applied this frame.
    ///   - pressureFor: the governor's `shedPressureDuration`.
    ///   - allowUpshift: false while the governor has fallen back to the
    ///     reduced frame rate: the lowest stop is kept, so the return to the
    ///     full rate is judged at the same stop.
    ///   - ceiling: the governor's ceiling.
    ///   - gpuMs: the governor's filtered GPU time, if it has one.
    ///   - budgetMs: the governor's GPU budget.
    /// - Returns: the shift to make, if any. The caller hands `quality` back
    ///   to the governor (`AdaptiveRenderQualityController.rebase`).
    mutating func update(enabled: Bool, manualStop: Float, quality: Float, ceiling: Float,
                         pressureFor: CFTimeInterval = 0, allowUpshift: Bool = true, gpuMs: Double?, budgetMs: Double, now: CFTimeInterval) -> AutoUpscaleLaw.Shift? {
        guard enabled, now.isFinite else {
            stop = nil
            highSince = nil
            lastUpdate = nil
            return nil
        }
        if let last = lastUpdate, now - last > tuning.presentationGap {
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

        if allowUpshift, quality >= ceiling - tuning.ceilingTolerance {
            highSince = highSince ?? now
        } else {
            highSince = nil
        }

        let input = AutoUpscaleLaw.Input(
            stop: current, quality: quality, ceiling: ceiling, gpuMs: gpuMs, budgetMs: budgetMs,
            pressureFor: pressureFor.isFinite ? max(0, pressureFor) : 0,
            highFor: highSince.map { now - $0 } ?? 0,
            sinceShift: now - lastShift)
        guard let shift = AutoUpscaleLaw.nextShift(input, tuning: tuning) else { return nil }
        stop = shift.stop
        lastShift = now
        highSince = nil
        return shift
    }
}
