//
//  AdaptiveRenderQualityController.swift
//  Threshold
//
//  Vision Pro adaptive render-quality governor.
//
//  One loop lowers spatial input first, then compositor quality if the
//  minimum input is still over budget. Recovery reverses that order.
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

    /// Share of the display frame interval the app's own command buffer may
    /// use. The compositor shares the GPU and the frame has CPU work before the
    /// deadline, so the usable budget is below the full interval
    /// (0.90 x 11.1 ms = 10.0 ms at 90 Hz).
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
    // Authored for a 90 Hz display and scaled by the measured refresh rate.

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

    /// Frame interval assumed until the display's cadence has been observed.
    var fallbackFrameInterval: CFTimeInterval = 1.0 / 90.0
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

    /// GPU budget in milliseconds for a display frame interval.
    static func gpuBudgetMs(frameInterval: CFTimeInterval, tuning: AdaptiveRenderQualityTuning) -> Double {
        let interval = frameInterval.isFinite && frameInterval > 0 ? frameInterval : tuning.fallbackFrameInterval
        return interval * 1000.0 * tuning.gpuBudgetFraction
    }

    /// Returns the new quality, or nil to hold.
    static func nextQuality(_ input: Input, tuning: AdaptiveRenderQualityTuning) -> Float? {
        let quality = input.quality
        let interval = input.frameInterval.isFinite && input.frameInterval > 0
            ? input.frameInterval : tuning.fallbackFrameInterval
        let fpsScale = (1.0 / interval) / tuning.referenceDisplayHz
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
    private(set) var automaticUpscaleScale: Float?
    private var outputQuality: Float?
    private var outputCeiling: Float?

    /// The input region changes in one frame, without a compositor ramp.
    /// Leave extra room for tracking and compositing, shed quickly and keep
    /// the slower predictive recovery shared with the compositor controller.
    private var activeTuning: AdaptiveRenderQualityTuning {
        guard automaticUpscaleScale != nil else { return tuning }
        var value = tuning
        value.gpuBudgetFraction = 0.8
        let floor = QualityConfig.visionAutoUpscaleRange.lowerBound
        if automaticUpscaleScale == floor, let outputCeiling {
            // A step below the input floor changes compositor quality.
            // Convert step sizes to the governor's per-axis units and wait
            // for the compositor's slower ramp before sampling again.
            let ratio = min(1, floor / outputCeiling)
            value.step *= ratio
            value.criticalStep = value.step
            value.minShedStep *= ratio
            value.recoverStep *= ratio
            return value
        }
        value.settleTime = 0.05
        value.adjustInterval = 0.3
        value.criticalAdjustInterval = 0.15
        return value
    }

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

    /// Filtered GPU frame time the next decision will use (diagnostics/tests).
    var filteredGPUMs: Double? {
        guard gpuSamples.count >= max(1, tuning.filterMinimumSamples) else { return nil }
        return AdaptiveRenderQualityLaw.percentile(gpuSamples, tuning.filterPercentile)
    }

    /// At the input floor, two frames can have identical MetalFX scales but
    /// very different drawable sizes. Only feed the current pair to the model.
    mutating func recordVisionGPUFrame(ms: Double?, renderQuality: Float?, automaticUpscaleScale: Float?,
                                       now: CFTimeInterval, transient: Bool = false) {
        guard let renderQuality, renderQuality == outputQuality,
              automaticUpscaleScale == self.automaticUpscaleScale else { return }
        recordGPUFrame(ms: ms, renderQuality: effective, now: now, transient: transient)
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
              now - lastAdjust >= activeTuning.settleTime else { return }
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
    }

    /// Call for frames that present no scene (loading frames): drops the
    /// samples and restarts the cooldowns, so nothing is decided from a
    /// smoothed FPS that is not being updated.
    mutating func holdForNonSceneFrame(now: CFTimeInterval) {
        resetGPUSamples()
        fpsDeficitSince = nil
        if now.isFinite { lastAdjust = now }
    }

    /// The governor tracks the per-axis ray count relative to the user's
    /// output ceiling: inputScale × outputQuality / ceiling. At the boundary
    /// (30%) finish one adjustment and measure again before moving the other.
    mutating func updateVision(
        enabled: Bool, canAdaptUpscale: Bool, manualQuality: Float,
        smoothedFPS: Double, frameInterval: CFTimeInterval?, now: CFTimeInterval,
        interacting: Bool
    ) -> Float {
        let manual = QualityConfig.clampedVisionRenderQuality(manualQuality)
        let outputFloor = enabled ? QualityConfig.visionMinAutoRenderQuality : QualityConfig.visionMinRenderQuality
        let ceiling = enabled ? max(outputFloor, min(manual, QualityConfig.visionDefaultRenderQuality)) : manual
        let range = QualityConfig.visionAutoUpscaleRange
        let floor = range.lowerBound
        let automatic = enabled && canAdaptUpscale
        if automatic != (automaticUpscaleScale != nil) || outputCeiling != ceiling {
            let output = max(outputFloor, min(outputQuality ?? ceiling, ceiling))
            outputCeiling = ceiling
            resetCostModel()
            // Retain a reduced drawable across both directions of a fallback.
            if automatic {
                let input = output < ceiling ? floor : (automaticUpscaleScale ?? QualityConfig.visionDefaultUpscaleScale)
                automaticUpscaleScale = input
                effective = input * (output / ceiling)
            } else {
                automaticUpscaleScale = nil
                effective = output
            }
            holdForNonSceneFrame(now: now)
        }
        guard automatic else {
            let output = update(smoothedFPS: smoothedFPS, ceiling: ceiling,
                                sceneFloor: outputFloor, now: now, enabled: enabled,
                                frameInterval: frameInterval, minimum: outputFloor, allowRecovery: !interacting)
            outputQuality = output
            return output
        }
        let previous = effective ?? floor
        let lower = floor * (outputFloor / ceiling)
        let next = update(smoothedFPS: smoothedFPS, ceiling: previous < floor ? floor : range.upperBound,
                          sceneFloor: lower, now: now, enabled: true, frameInterval: frameInterval,
                          minimum: previous > floor ? floor : lower, allowRecovery: !interacting)
        automaticUpscaleScale = max(floor, next)
        let output = max(outputFloor, ceiling * min(1, next / floor))
        outputQuality = output
        return output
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
    mutating func update(
        smoothedFPS: Double,
        ceiling: Float,
        sceneFloor: Float,
        now: CFTimeInterval,
        enabled: Bool,
        frameInterval: CFTimeInterval? = nil,
        minimum: Float = QualityConfig.visionMinRenderQuality,
        allowRecovery: Bool = true
    ) -> Float {
        let tuning = activeTuning
        let ceiling = QualityConfig.clampedVisionRenderQuality(ceiling)
        // Relative ray counts can be below the compositor's own hard minimum.
        let hardFloor = automaticUpscaleScale == nil
            ? min(ceiling, QualityConfig.clampedVisionRenderQuality(minimum)) : minimum
        // A scene's authored target is a soft preference. It slows further
        // downscaling once reached, but must never trap a heavy scene at a
        // visibly stuttering cadence.
        let preferredFloor = automaticUpscaleScale != nil ? hardFloor : min(
            ceiling,
            QualityConfig.clampedVisionRenderQuality(sceneFloor, fallback: hardFloor)
        )

        // Disabled → pass the ceiling through and re-seed, so re-enabling starts
        // from the user's current setting rather than a stale effective value.
        guard enabled else {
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
            let fpsScale = (1.0 / (frameInterval ?? tuning.fallbackFrameInterval)) / tuning.referenceDisplayHz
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
                ceiling: allowRecovery ? ceiling : quality,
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
            if let next = AdaptiveRenderQualityLaw.nextQuality(input, tuning: tuning) {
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
