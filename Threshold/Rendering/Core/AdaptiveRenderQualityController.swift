//
//  AdaptiveRenderQualityController.swift
//  Threshold
//
//  Vision Pro adaptive render-quality governor.
//
//  Closed-loop controller that lowers the compositor Render Quality (shaded
//  pixels) when the app's GPU frame time exceeds the display's frame budget and
//  raises it back toward the user's ceiling when there is measured headroom.
//  The user's Render Quality slider is the CEILING (max sharpness); the
//  controller renders at or below it and never below
//  `QualityConfig.visionAutoMinRenderQuality` (40%). With Auto Upscaling on,
//  the renderer locks shedding (`shedLocked`) until the Upscaling gearbox has
//  reached its lowest stop: resolution goes first, Render Quality last. While
//  locked the governor still measures, and reports the shed it wanted as
//  `shedPressureDuration`, which is what makes the gearbox shift down.
//
//  Target: the full display rate (90 fps on a 90 Hz Vision Pro) first. Only
//  when the bottom of the range (lowest Upscaling stop, Render Quality at its
//  floor) still misses it for `fallbackHold` does the governor fall back to
//  half rate (`fallbackFrameDivisor`, 45 fps): a frame that misses one vsync
//  is presented on the next, so a steady 45 is the next even cadence, and the
//  compositor reprojects head motion at the full display rate. At 45 the
//  budget doubles and Render Quality climbs back (Auto Upscaling stays at its
//  lowest stop meanwhile). It returns to full rate when the cost predicted at
//  the floor, from the measured cost and slope at the climbed quality, stays
//  under `returnLoad` of the full-rate budget for `returnHold`. Only GPU time
//  triggers the fallback: a CPU-bound frame is not helped by halving the
//  GPU's frame rate.
//
//  Signal: GPU time of the app's command buffer (`gpuEndTime - gpuStartTime`),
//  filtered over a short window, against a budget derived from the display's
//  frame interval. Presentation FPS is vsync-capped, so it cannot show headroom
//  and only reports a miss after it happened; it is kept as a second shed
//  trigger (CPU stalls, drawable starvation, thermal throttling) and as the
//  whole signal when GPU timing is unavailable.
//
//  Why it stays smooth and quiet:
//  - `layerRenderer.renderQuality` is ramped by Apple's compositor (see
//    `Renderer.applyRenderQualityIfNeeded`), so an occasional step reads as a
//    gentle tween, not a snap.
//  - Shedding is fast and proportional to the overshoot; recovery is slow, small
//    and predictive (it only steps up when the predicted cost at the higher
//    quality still clears the budget), so there is a dead band between the two.
//  - GPU samples taken while the compositor is still ramping to a new quality are
//    discarded, so one adjustment is never judged by the previous quality's cost.
//
//  Every threshold lives in `AdaptiveRenderQualityTuning`. They are FIRST GUESSES
//  that have not been tuned on a headset.
//

import QuartzCore

/// The one place for the governor's thresholds. UNTUNED: first guesses from
/// code reading, to be calibrated on a Vision Pro.
struct AdaptiveRenderQualityTuning: Sendable {
    // --- GPU-time path ---

    /// The governor targets the display rate divided by this: 1 aims for the
    /// full display rate, 2 for 45 fps on a 90 Hz display (one frame every
    /// other vsync). The GPU budget and the FPS thresholds both follow it. The
    /// controller starts each scene here and may fall back (below).
    var targetFrameDivisor: Double = 1
    /// Divisor used once the bottom of the range cannot hold the target.
    /// Nil (or not above `targetFrameDivisor`) never falls back.
    var fallbackFrameDivisor: Double? = 2
    /// How long the bottom of the range must stay over budget before falling back.
    var fallbackHold: CFTimeInterval = 2.0
    /// Back at the full rate once the GPU time predicted at the floor stays
    /// below this multiple of the full-rate budget for `returnHold`.
    var returnLoad: Double = 0.75
    var returnHold: CFTimeInterval = 3.0
    /// Lowest Render Quality the governor may apply.
    var minQuality: Float = QualityConfig.visionAutoMinRenderQuality
    /// Share of the target frame interval the app's own command buffer may
    /// use. The compositor shares the GPU and the frame has CPU work before the
    /// deadline, so the usable budget is below the full interval
    /// (0.90 x 22.2 ms = 20.0 ms at 45 fps on a 90 Hz display).
    var gpuBudgetFraction: Double = 0.90
    /// Shed when filtered GPU time exceeds this multiple of the budget.
    var shedLoad: Double = 1.0
    /// Above this multiple of the budget, shed on the short cooldown with the
    /// large step cap.
    var criticalLoad: Double = 1.4
    /// A shed aims for this multiple of the budget, not the budget itself, so
    /// the result lands inside the dead band.
    var shedAimLoad: Double = 0.92
    /// Recover only when the predicted load after the step is below this.
    var recoverPredictedLoad: Double = 0.85
    /// Quality added per GPU-path recovery (small: pixels grow with quality squared).
    var recoverStep: Float = 0.02
    /// Smallest GPU-path shed step.
    var minShedStep: Float = 0.02
    /// Minimum spacing before a GPU-path recovery.
    var gpuRecoverInterval: CFTimeInterval = 2.0
    /// GPU samples are ignored for this long after a quality change while the
    /// compositor ramps the drawable size.
    var settleTime: CFTimeInterval = 0.35
    /// Samples kept by the filter, and how many it needs before it reports.
    var filterWindow: Int = 30
    var filterMinimumSamples: Int = 12
    /// The filter reports this percentile of its window. Above the median so a
    /// scene that misses on a quarter of its frames counts as over budget;
    /// below the maximum so isolated hitches (pipeline compiles) are ignored.
    var filterPercentile: Double = 0.75
    /// Without a measured cost slope, a recovery step is predicted with the
    /// pixel ratio capped here. Uncapped, +0.02 at quality 0.05 is a 1.96x
    /// pixel jump and the prediction vetoes recovery for any scene with a
    /// resolution-independent cost; capped, one probe step is allowed and the
    /// two measured points then give the real slope.
    var unmeasuredPixelRatioCap: Double = 1.15
    /// Two qualities must differ by at least this for their loads to give a slope.
    var slopeMinQualityDelta: Float = 0.005
    /// If the cost at the current quality moves by more than this fraction
    /// after arriving there, the scene has changed and the slope measured
    /// against the previous quality is discarded.
    var slopeDriftTolerance: Double = 0.2
    /// With GPU timing live, an FPS-path shed needs the FPS deficit to have
    /// lasted this long, so one slow frame (hitch, pipeline swap) cannot cut
    /// quality while the GPU shows headroom. The smoothed FPS recovers from a
    /// single 200 ms frame in about 0.15 s.
    var fpsDeficitHold: CFTimeInterval = 0.5
    /// A gap this long between `update` calls means the render loop was paused
    /// (headset doffed, layer paused): stale samples are dropped and the
    /// cooldowns restart.
    var presentationGap: CFTimeInterval = 0.5

    // --- FPS path (second shed trigger, and the fallback without GPU timing) ---
    // Authored for a 90 fps target and scaled by the actual target (display
    // rate ÷ `targetFrameDivisor`): 36 / 42 / 25 fps at 45 fps.

    /// Display rate the FPS thresholds below were authored against.
    var referenceDisplayHz: Double = 90
    /// Drop quality when smoothed FPS falls below this.
    var lowFPS: Double = 72
    /// Without GPU timing, recover only above this. With GPU timing it is a
    /// required condition for recovery, not a sufficient one.
    var recoverFPS: Double = 84
    /// Below this cadence the app is badly bound, so shed resolution faster.
    var criticalFPS: Double = 50

    // --- Shared ---

    /// Ordinary shed step, and the FPS-path recovery step.
    var step: Float = 0.05
    /// Step (FPS path) or step cap (GPU path) while critically over budget.
    var criticalStep: Float = 0.10
    /// Minimum spacing between ordinary sheds.
    var adjustInterval: CFTimeInterval = 0.75
    /// Critical sheds react promptly, but still let the compositor's smoothed
    /// transition begin.
    var criticalAdjustInterval: CFTimeInterval = 0.5
    /// FPS-path recovery spacing; deliberately slower than shedding.
    var recoverInterval: CFTimeInterval = 1.5

    /// Display frame interval assumed until the display's cadence has been observed.
    var fallbackFrameInterval: CFTimeInterval = 1.0 / 90.0

    /// Divisor actually used (never below 1).
    var frameDivisor: Double {
        targetFrameDivisor.isFinite ? max(1, targetFrameDivisor) : 1
    }

    /// Target frame rate ÷ `referenceDisplayHz`, for a display frame interval:
    /// scales the authored FPS thresholds.
    func fpsScale(frameInterval: CFTimeInterval) -> Double {
        let interval = frameInterval.isFinite && frameInterval > 0 ? frameInterval : fallbackFrameInterval
        return (1.0 / interval) / frameDivisor / referenceDisplayHz
    }
}

/// The governor's control law: a pure function of its inputs.
enum AdaptiveRenderQualityLaw {
    struct Input {
        /// Quality currently applied, already clamped into `hardFloor...ceiling`.
        var quality: Float
        var ceiling: Float
        var hardFloor: Float
        /// Soft floor: at or below it, ordinary sheds run at half speed.
        var preferredFloor: Float
        /// Filtered GPU frame time at `quality`, or nil when there is none yet.
        var gpuMs: Double?
        /// True once this device has delivered GPU timing, even if `gpuMs` is
        /// nil (filter refilling after a change, loading frames, a pause).
        /// Blocks the blind FPS recovery.
        var gpuTimingLive: Bool
        /// Display frame interval in seconds.
        var frameInterval: CFTimeInterval
        var smoothedFPS: Double
        /// Seconds since the last adjustment.
        var elapsed: CFTimeInterval
        /// How long smoothed FPS has been continuously below the low-FPS
        /// threshold. Only consulted while `gpuTimingLive`.
        var fpsDeficitDuration: CFTimeInterval = .infinity
        /// Filtered GPU time measured at another quality (the one before the
        /// last adjustment), used to separate fixed cost from per-pixel cost.
        var reference: Reference? = nil
    }

    struct Reference: Equatable {
        var quality: Float
        var gpuMs: Double
    }

    /// Predicted GPU time at `target` from the cost measured at `quality`.
    /// With a usable reference point the cost is modelled as
    /// `fixed + k * quality^2` through both points, with `k` clamped between 0
    /// (all fixed) and `gpuMs / quality^2` (all per-pixel). Without one it is
    /// all per-pixel with the ratio capped at `unmeasuredPixelRatioCap`.
    static func predictedGPUMs(at target: Float, quality: Float, gpuMs: Double,
                               reference: Reference?, tuning: AdaptiveRenderQualityTuning) -> Double {
        let q2 = Double(quality) * Double(quality)
        let t2 = Double(target) * Double(target)
        guard q2 > 0 else { return gpuMs }
        if let reference, reference.gpuMs.isFinite, reference.gpuMs > 0,
           abs(reference.quality - quality) >= tuning.slopeMinQualityDelta {
            let r2 = Double(reference.quality) * Double(reference.quality)
            let slope = min(max((gpuMs - reference.gpuMs) / (q2 - r2), 0), gpuMs / q2)
            return gpuMs + slope * (t2 - q2)
        }
        return gpuMs * min(t2 / q2, max(1, tuning.unmeasuredPixelRatioCap))
    }

    /// GPU budget in milliseconds for a display frame interval: a share of the
    /// target frame interval (display interval × `targetFrameDivisor`).
    static func gpuBudgetMs(frameInterval: CFTimeInterval, tuning: AdaptiveRenderQualityTuning) -> Double {
        let interval = frameInterval.isFinite && frameInterval > 0 ? frameInterval : tuning.fallbackFrameInterval
        return interval * tuning.frameDivisor * 1000.0 * tuning.gpuBudgetFraction
    }

    /// Returns the new quality, or nil to hold.
    static func nextQuality(_ input: Input, tuning: AdaptiveRenderQualityTuning) -> Float? {
        let quality = input.quality
        let interval = input.frameInterval.isFinite && input.frameInterval > 0
            ? input.frameInterval : tuning.fallbackFrameInterval
        let fpsScale = tuning.fpsScale(frameInterval: interval)
        let fps: Double? = input.smoothedFPS.isFinite && input.smoothedFPS > 1 ? input.smoothedFPS : nil
        let load: Double? = input.gpuMs.flatMap { ms in
            ms.isFinite && ms > 0 ? ms / gpuBudgetMs(frameInterval: interval, tuning: tuning) : nil
        }
        guard input.elapsed.isFinite else { return nil }
        let elapsed = max(0, input.elapsed)

        if quality > input.hardFloor {
            // Proportional shed: cost is taken as proportional to quality
            // squared (pixel count). Any fixed cost makes this under-correct,
            // which the next adjustment picks up.
            if let load, load > tuning.shedLoad {
                let critical = load > tuning.criticalLoad
                if elapsed >= (critical ? tuning.criticalAdjustInterval : tuning.adjustInterval) {
                    let wanted = quality * Float(1.0 - (tuning.shedAimLoad / load).squareRoot())
                    var down = min(max(wanted, tuning.minShedStep), critical ? tuning.criticalStep : tuning.step)
                    if !critical, quality <= input.preferredFloor { down *= 0.5 }
                    return max(input.hardFloor, quality - down)
                }
                return nil
            }
            // With GPU timing live the FPS triggers must persist: a single slow
            // frame drags the smoothed FPS under both thresholds for a moment.
            let fpsDeficitHeld = !input.gpuTimingLive || input.fpsDeficitDuration >= tuning.fpsDeficitHold
            if let fps, fpsDeficitHeld, fps < tuning.criticalFPS * fpsScale {
                return elapsed >= tuning.criticalAdjustInterval
                    ? max(input.hardFloor, quality - tuning.criticalStep) : nil
            }
            if let fps, fpsDeficitHeld, fps < tuning.lowFPS * fpsScale {
                guard elapsed >= tuning.adjustInterval else { return nil }
                // Below an authored quality preference, continue shedding load at
                // half speed. Smoothness wins, but the hint still has weight.
                let down = quality <= input.preferredFloor ? tuning.step * 0.5 : tuning.step
                return max(input.hardFloor, quality - down)
            }
        }

        guard quality < input.ceiling, let fps, fps > tuning.recoverFPS * fpsScale else { return nil }
        if let load {
            guard load <= tuning.shedLoad, elapsed >= tuning.gpuRecoverInterval else { return nil }
            let target = min(input.ceiling, quality + tuning.recoverStep)
            guard let gpuMs = input.gpuMs else { return nil }
            let predicted = predictedGPUMs(at: target, quality: quality, gpuMs: gpuMs,
                                           reference: input.reference, tuning: tuning)
            let budget = gpuBudgetMs(frameInterval: interval, tuning: tuning)
            return predicted / budget < tuning.recoverPredictedLoad ? target : nil
        }
        // This device has never delivered GPU timing: the original FPS-only recovery.
        guard !input.gpuTimingLive, elapsed >= tuning.recoverInterval else { return nil }
        return min(input.ceiling, quality + tuning.step)
    }

    /// The `percentile` (0...1) of `samples`, or nil when empty.
    static func percentile(_ samples: [Double], _ percentile: Double) -> Double? {
        guard !samples.isEmpty else { return nil }
        let sorted = samples.sorted()
        let position = min(1, max(0, percentile)) * Double(sorted.count - 1)
        return sorted[Int(position.rounded())]
    }
}

/// Estimates the display's frame interval from compositor presentation-time
/// deltas (CompositorServices reports no refresh rate). Presented frames land
/// on whole multiples of the interval, so the shortest steady delta is it.
struct DisplayFrameIntervalEstimator {
    /// Plausible display intervals (144 Hz ... 85 Hz); anything else is a
    /// repeated or dropped frame. The slow end stops at 85 Hz so that missing
    /// every other vsync on a 120 Hz display (a steady 1/60 s) is never read
    /// as a 60 Hz display; visionOS displays run at 90, 96, 100 or 120 Hz.
    static let plausible: ClosedRange<CFTimeInterval> = (1.0 / 144.0)...(1.0 / 85.0)
    /// The first estimate needs this many consecutive deltas at one cadence.
    static let initialConfirmFrames = 4
    /// Deltas within this ratio of the estimate are the same cadence.
    static let tolerance = 0.03
    /// A slower cadence is adopted only after this many consecutive frames at
    /// it, and only if it is under 1.3x the estimate, so missing every other
    /// vsync (2x) is never mistaken for a slower display.
    static let slowerConfirmFrames = 120
    static let slowerMaxRatio = 1.3

    private(set) var interval: CFTimeInterval?
    private var candidate: CFTimeInterval?
    private var candidateCount = 0
    private var slowerCount = 0
    private var slowerMin = CFTimeInterval.infinity

    mutating func observe(delta: CFTimeInterval) {
        guard delta.isFinite, Self.plausible.contains(delta) else {
            if interval == nil { candidate = nil; candidateCount = 0 }
            return
        }
        guard let current = interval else {
            if let seen = candidate, abs(delta - seen) <= seen * Self.tolerance {
                candidate = min(seen, delta)
                candidateCount += 1
            } else {
                candidate = delta
                candidateCount = 1
            }
            if candidateCount >= Self.initialConfirmFrames {
                interval = candidate
                candidate = nil
                candidateCount = 0
            }
            return
        }
        if delta < current * (1 - Self.tolerance) {
            interval = delta
            slowerCount = 0
            slowerMin = .infinity
        } else if delta > current * (1 + Self.tolerance), delta < current * Self.slowerMaxRatio {
            slowerCount += 1
            slowerMin = min(slowerMin, delta)
            if slowerCount >= Self.slowerConfirmFrames {
                interval = slowerMin
                slowerCount = 0
                slowerMin = .infinity
            }
        } else {
            slowerCount = 0
            slowerMin = .infinity
        }
    }
}

/// Stateful — store one instance per renderer and call `update` once per frame.
/// Not thread-safe on its own; the visionOS `Renderer` actor serializes access.
struct AdaptiveRenderQualityController {
    var tuning = AdaptiveRenderQualityTuning()

    /// Effective quality currently applied; `nil` until the first frame seeds it
    /// from the ceiling.
    private var effective: Float?
    private var lastAdjust: CFTimeInterval = 0
    private var gpuSamples: [Double] = []
    private var gpuSampleCursor = 0
    /// Latched by the first GPU sample: this device reports GPU timing.
    private var hasGPUTiming = false
    private var lastUpdateTime: CFTimeInterval?
    private var fpsDeficitSince: CFTimeInterval?
    /// Filtered GPU time at the quality before the last adjustment.
    private var reference: AdaptiveRenderQualityLaw.Reference?
    /// First filtered GPU time seen at the current quality.
    private var arrivalGPUMs: Double?
    /// Since when the law has continuously wanted to shed (applied or locked).
    private var shedPressureSince: CFTimeInterval?
    /// Divisor in use: `tuning.targetFrameDivisor`, or the fallback.
    private var fellBack = false
    private var bottomOverBudgetSince: CFTimeInterval?
    private var cheapSince: CFTimeInterval?

    /// The tuning with the divisor in use: the budget and FPS thresholds the
    /// governor is holding right now (Auto Upscaling's upshift budget too).
    var activeTuning: AdaptiveRenderQualityTuning {
        var active = tuning
        if fellBack, let fallback = tuning.fallbackFrameDivisor { active.targetFrameDivisor = fallback }
        return active
    }

    /// True while the governor has fallen back to the reduced frame rate.
    var isAtFallbackRate: Bool { fellBack }

    /// How long, up to `now`, the law has continuously wanted a lower quality
    /// than the current one, whether or not `shedLocked` let it act. Zero
    /// without pressure. Auto Upscaling shifts down on this.
    func shedPressureDuration(now: CFTimeInterval) -> CFTimeInterval {
        guard let since = shedPressureSince, now.isFinite else { return 0 }
        return max(0, now - since)
    }

    /// Filtered GPU frame time the next decision will use (diagnostics/tests).
    var filteredGPUMs: Double? {
        guard gpuSamples.count >= max(1, tuning.filterMinimumSamples) else { return nil }
        return AdaptiveRenderQualityLaw.percentile(gpuSamples, tuning.filterPercentile)
    }

    /// Feed one completed frame's GPU time.
    /// - Parameters:
    ///   - ms: `gpuEndTime - gpuStartTime` in milliseconds; nil/invalid is ignored.
    ///   - renderQuality: the quality requested when that frame was encoded.
    ///     Frames encoded at another quality than the current one are dropped.
    ///   - now: the same monotonic clock `update` receives.
    ///   - transient: the frame was drawn by a fallback pipeline while the exact
    ///     one compiles. It proves GPU timing exists but is not steady-state cost.
    mutating func recordGPUFrame(ms: Double?, renderQuality: Float?, now: CFTimeInterval,
                                 transient: Bool = false) {
        guard let ms, ms.isFinite, ms > 0, now.isFinite else { return }
        hasGPUTiming = true
        guard !transient, let effective, let renderQuality, abs(renderQuality - effective) < 0.0005,
              now - lastAdjust >= tuning.settleTime else { return }
        let window = max(1, tuning.filterWindow)
        if gpuSamples.count < window {
            gpuSamples.append(ms)
        } else {
            gpuSampleCursor %= window
            gpuSamples[gpuSampleCursor] = ms
            gpuSampleCursor += 1
        }
    }

    /// Forget collected GPU samples (scene load / loading frames), so a stale or
    /// hitch-polluted window never drives a decision.
    mutating func resetGPUSamples() {
        gpuSamples.removeAll(keepingCapacity: true)
        gpuSampleCursor = 0
    }

    /// Forget everything measured about what a frame costs: the samples, the
    /// slope reference from the previous quality and the arrival cost. For a
    /// change of what the frame does at a given quality (upscale scale or
    /// path), after which the old cost points describe a different renderer.
    /// The applied quality and the cooldowns are kept.
    mutating func resetCostModel() {
        resetGPUSamples()
        reference = nil
        arrivalGPUMs = nil
        shedPressureSince = nil
    }

    /// Continue from `quality` (clamped into the floor and `ceiling`), for
    /// Auto Upscaling: a gear change raises Render Quality to keep the
    /// raymarched pixel count, and changes what a frame costs at any quality.
    /// The cost model is dropped and the cooldown restarts, so the next
    /// decision waits for samples taken at the new gear.
    @discardableResult
    mutating func rebase(quality: Float, ceiling: Float, now: CFTimeInterval) -> Float {
        let ceiling = QualityConfig.clampedVisionRenderQuality(ceiling)
        let value = quality.isFinite ? quality : ceiling
        let applied = min(ceiling, max(tuning.minQuality, value))
        effective = applied
        resetCostModel()
        if now.isFinite { lastAdjust = now }
        return applied
    }

    /// Call for frames that present no scene (loading frames): drops the
    /// samples and restarts the cooldowns, so nothing is decided from a
    /// smoothed FPS that is not being updated.
    mutating func holdForNonSceneFrame(now: CFTimeInterval) {
        resetGPUSamples()
        fpsDeficitSince = nil
        shedPressureSince = nil
        // The fallback is kept: a glitch or a pause must not throw away the
        // climbed quality. A cheaper scene returns through the cost check.
        bottomOverBudgetSince = nil
        cheapSince = nil
        if now.isFinite { lastAdjust = now }
    }

    private mutating func leaveFallback() {
        fellBack = false
        bottomOverBudgetSince = nil
        cheapSince = nil
    }

    /// Falls back to the reduced rate when the bottom of the range stays over
    /// the target, and returns when the frame is cheap enough for the full rate.
    private mutating func updateFrameRateTarget(atBottom: Bool, overBudget: Bool, gpuMs: Double?,
                                                floorGPUMs: Double?,
                                                frameInterval: CFTimeInterval, now: CFTimeInterval) {
        guard let fallback = tuning.fallbackFrameDivisor, fallback > tuning.frameDivisor else {
            leaveFallback()
            return
        }
        if !fellBack {
            cheapSince = nil
            if atBottom && overBudget {
                if bottomOverBudgetSince == nil { bottomOverBudgetSince = now }
                if let since = bottomOverBudgetSince, now - since >= tuning.fallbackHold {
                    fellBack = true
                    bottomOverBudgetSince = nil
                    // The FPS deficit was measured against the old target.
                    fpsDeficitSince = nil
                    shedPressureSince = nil
                }
            } else {
                bottomOverBudgetSince = nil
            }
            return
        }
        // No estimate (refilling after a quality step) neither starts nor breaks the hold.
        guard let floorGPUMs, floorGPUMs.isFinite, floorGPUMs > 0 else { return }
        let fullBudget = AdaptiveRenderQualityLaw.gpuBudgetMs(frameInterval: frameInterval, tuning: tuning)
        if floorGPUMs < fullBudget * tuning.returnLoad {
            if cheapSince == nil { cheapSince = now }
            if let since = cheapSince, now - since >= tuning.returnHold {
                leaveFallback()
                fpsDeficitSince = nil
                shedPressureSince = nil
            }
        } else {
            cheapSince = nil
        }
    }

    /// Returns the render quality to apply this frame.
    /// - Parameters:
    ///   - smoothedFPS: the renderer's smoothed frame rate (prior-frame value is fine).
    ///   - ceiling: the user's Render Quality slider (the maximum allowed).
    ///   - sceneFloor: the loaded scene's preferred quality floor (a high/ultra
    ///     scene lifts this so it resists downscaling). Sustained load may move
    ///     below it; only the global minimum is hard.
    ///   - now: a monotonic timestamp (`CACurrentMediaTime()`).
    ///   - enabled: the user's auto-adjust toggle.
    ///   - frameInterval: the display's frame interval in seconds; nil uses
    ///     `tuning.fallbackFrameInterval`.
    ///   - shedLocked: Auto Upscaling still has a lower stop to give, so the
    ///     governor must not lower Render Quality yet. It keeps measuring,
    ///     still recovers, and reports the wanted shed as pressure.
    mutating func update(
        smoothedFPS: Double,
        ceiling: Float,
        sceneFloor: Float,
        now: CFTimeInterval,
        enabled: Bool,
        frameInterval: CFTimeInterval? = nil,
        shedLocked: Bool = false
    ) -> Float {
        let ceiling = QualityConfig.clampedVisionRenderQuality(ceiling)
        let hardFloor = min(ceiling, QualityConfig.clampedVisionRenderQuality(
            tuning.minQuality, fallback: QualityConfig.visionAutoMinRenderQuality))
        // A scene's authored target is a soft preference. It slows further
        // downscaling once reached, but must never trap a heavy scene at a
        // visibly stuttering cadence.
        let preferredFloor = min(
            ceiling,
            QualityConfig.clampedVisionRenderQuality(sceneFloor, fallback: hardFloor)
        )

        // Disabled → pass the ceiling through and re-seed, so re-enabling starts
        // from the user's current setting rather than a stale effective value.
        guard enabled else {
            shedPressureSince = nil
            leaveFallback()
            if effective != ceiling { resetGPUSamples() }
            effective = ceiling
            return ceiling
        }

        // Seed from the ceiling, then clamp into [hardFloor, ceiling] every frame so a
        // slider move is honored immediately (the user can always cap quality).
        var quality = min(effective ?? ceiling, ceiling)
        quality = max(quality.isFinite ? quality : ceiling, hardFloor)
        if quality != effective { resetGPUSamples() }

        if now.isFinite {
            // First frame after a pause: the samples and the smoothed FPS
            // describe the time before it. (Without GPU timing the original
            // FPS-only law is left exactly as it was.)
            if hasGPUTiming, let last = lastUpdateTime, now - last > tuning.presentationGap {
                holdForNonSceneFrame(now: now)
            }
            lastUpdateTime = now
            let interval = frameInterval ?? tuning.fallbackFrameInterval
            let active = activeTuning
            let fpsScale = active.fpsScale(frameInterval: interval)
            if smoothedFPS.isFinite, smoothedFPS > 1, fpsScale.isFinite,
               smoothedFPS < tuning.lowFPS * fpsScale {
                if fpsDeficitSince == nil { fpsDeficitSince = now }
            } else {
                fpsDeficitSince = nil
            }
            let gpuTimingLive = hasGPUTiming
            let measured = filteredGPUMs
            if let measured {
                if let arrival = arrivalGPUMs {
                    if abs(measured - arrival) > arrival * tuning.slopeDriftTolerance {
                        reference = nil
                        arrivalGPUMs = measured
                    }
                } else {
                    arrivalGPUMs = measured
                }
            }
            let input = AdaptiveRenderQualityLaw.Input(
                quality: quality,
                ceiling: ceiling,
                hardFloor: hardFloor,
                preferredFloor: preferredFloor,
                gpuMs: measured,
                gpuTimingLive: gpuTimingLive,
                frameInterval: frameInterval ?? tuning.fallbackFrameInterval,
                smoothedFPS: smoothedFPS,
                elapsed: now - lastAdjust,
                fpsDeficitDuration: fpsDeficitSince.map { now - $0 } ?? 0,
                reference: reference
            )
            // Pressure ignores the cooldown: would the law shed if it could?
            var unthrottled = input
            unthrottled.elapsed = 1e9
            if let wanted = AdaptiveRenderQualityLaw.nextQuality(unthrottled, tuning: active), wanted < quality {
                if shedPressureSince == nil { shedPressureSince = now }
            } else {
                shedPressureSince = nil
            }
            // Over the target at the bottom of the range: nothing left to shed.
            let gpuOver = measured.map {
                $0 / AdaptiveRenderQualityLaw.gpuBudgetMs(frameInterval: interval, tuning: active) > tuning.shedLoad
            } ?? false
            // The fallback is GPU-driven only: a CPU-bound frame would loop
            // between the two rates, and without GPU timing there is no way
            // to tell when the full rate is reachable again.
            // Cost predicted at the floor, from the cost and slope measured at
            // the current quality: whether the full rate is reachable again.
            // Without a measured slope the cost is taken as all fixed: the
            // frame must already fit at the current quality.
            let floorGPUMs: Double? = measured.flatMap { ms in
                if quality <= hardFloor { return ms }
                guard let reference, abs(reference.quality - quality) >= tuning.slopeMinQualityDelta else { return ms }
                return AdaptiveRenderQualityLaw.predictedGPUMs(at: hardFloor, quality: quality, gpuMs: ms,
                                                               reference: reference, tuning: tuning)
            }
            updateFrameRateTarget(atBottom: !shedLocked && quality <= hardFloor,
                                  overBudget: gpuOver, gpuMs: measured, floorGPUMs: floorGPUMs,
                                  frameInterval: interval, now: now)
            var decision = AdaptiveRenderQualityLaw.nextQuality(input, tuning: activeTuning)
            // Locked: a shed is left to Auto Upscaling; recovery still runs.
            if shedLocked, let next = decision, next < quality { decision = nil }
            if let next = decision {
                if next != quality {
                    if let measured { reference = .init(quality: quality, gpuMs: measured) }
                    arrivalGPUMs = nil
                    resetGPUSamples()
                }
                quality = next
                lastAdjust = now
            }
        }

        effective = quality
        return quality
    }
}
