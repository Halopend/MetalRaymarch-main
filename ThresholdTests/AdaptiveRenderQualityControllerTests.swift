import Foundation
import Testing
@testable import Threshold

@Suite("Vision Pro adaptive render quality")
struct AdaptiveRenderQualityControllerTests {
    @Test("Critical frame loss sheds quality quickly without adjusting every frame")
    func criticalLoadResponse() {
        var controller = AdaptiveRenderQualityController()

        let first = controller.update(
            smoothedFPS: 40,
            ceiling: 0.5,
            sceneFloor: 0.45,
            now: 1.0,
            enabled: true
        )
        let duringCooldown = controller.update(
            smoothedFPS: 40,
            ceiling: 0.5,
            sceneFloor: 0.45,
            now: 1.2,
            enabled: true
        )
        let second = controller.update(
            smoothedFPS: 40,
            ceiling: 0.5,
            sceneFloor: 0.45,
            now: 1.5,
            enabled: true
        )

        #expect(abs(first - 0.4) < 0.0001)
        #expect(abs(duringCooldown - first) < 0.0001)
        #expect(abs(second - 0.3) < 0.0001)
    }

    @Test("Authored quality floor is a preference, not a stutter trap")
    func preferredFloorCanBeOverridden() {
        var controller = AdaptiveRenderQualityController()

        let atPreference = controller.update(
            smoothedFPS: 60,
            ceiling: 0.5,
            sceneFloor: 0.45,
            now: 1.0,
            enabled: true
        )
        let belowPreference = controller.update(
            smoothedFPS: 60,
            ceiling: 0.5,
            sceneFloor: 0.45,
            now: 2.0,
            enabled: true
        )

        #expect(abs(atPreference - 0.45) < 0.0001)
        #expect(belowPreference < 0.45)
        #expect(belowPreference >= QualityConfig.visionMinRenderQuality)
    }

    @Test("Recovery is slower than load shedding")
    func recoveryHysteresis() {
        var controller = AdaptiveRenderQualityController()
        _ = controller.update(
            smoothedFPS: 40,
            ceiling: 0.5,
            sceneFloor: 0.05,
            now: 1.0,
            enabled: true
        )

        let early = controller.update(
            smoothedFPS: 90,
            ceiling: 0.5,
            sceneFloor: 0.05,
            now: 2.0,
            enabled: true
        )
        let recovered = controller.update(
            smoothedFPS: 90,
            ceiling: 0.5,
            sceneFloor: 0.05,
            now: 2.5,
            enabled: true
        )

        #expect(abs(early - 0.4) < 0.0001)
        #expect(abs(recovered - 0.45) < 0.0001)
    }

    @Test("Invalid external values never reach the compositor")
    func invalidValuesAreSanitized() {
        var controller = AdaptiveRenderQualityController()

        let invalidCeiling = controller.update(
            smoothedFPS: .nan,
            ceiling: .nan,
            sceneFloor: .infinity,
            now: .infinity,
            enabled: true
        )
        let disabled = controller.update(
            smoothedFPS: 30,
            ceiling: .infinity,
            sceneFloor: .nan,
            now: 2,
            enabled: false
        )

        #expect(invalidCeiling.isFinite)
        #expect(abs(invalidCeiling - QualityConfig.visionDefaultRenderQuality) < 0.0001)
        #expect(abs(disabled - QualityConfig.visionDefaultRenderQuality) < 0.0001)
    }

    // MARK: - GPU-time control law

    private static let interval90 = 1.0 / 90.0

    /// Deterministic noise in -1...1.
    private struct Noise {
        var state: UInt64 = 0x9E3779B97F4A7C15
        mutating func next() -> Double {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Double(state >> 11) / Double(1 << 53) * 2 - 1
        }
    }

    /// Runs the real controller against a simulated GPU whose cost is
    /// `fixedMs + pixelMs(t) * quality^2`, at 90 frames per second.
    private func simulate(
        seconds: Double,
        ceiling: Float = 0.5,
        fixedMs: Double = 1.0,
        noise: Double = 0,
        frameInterval: Double = interval90,
        controller: inout AdaptiveRenderQualityController,
        startTime: Double = 100,
        pixelMs: (Double) -> Double
    ) -> [Float] {
        var rng = Noise()
        var history: [Float] = []
        var pending: [(ms: Double, quality: Float)] = []
        let frames = Int(seconds / frameInterval)
        for frame in 0..<frames {
            let now = startTime + Double(frame) * frameInterval
            // GPU timings arrive three frames late, as on device.
            if pending.count > 3 {
                let sample = pending.removeFirst()
                controller.recordGPUFrame(ms: sample.ms, renderQuality: sample.quality, now: now)
            }
            let quality = controller.update(
                smoothedFPS: 1.0 / frameInterval,
                ceiling: ceiling,
                sceneFloor: QualityConfig.visionMinRenderQuality,
                now: now,
                enabled: true,
                frameInterval: frameInterval
            )
            let cost = fixedMs + pixelMs(now - startTime) * Double(quality * quality)
            pending.append((cost * (1 + noise * rng.next()), quality))
            history.append(quality)
        }
        return history
    }

    private func reversals(_ history: [Float]) -> Int {
        var count = 0
        var lastDirection: Float = 0
        for (previous, current) in zip(history, history.dropFirst()) where current != previous {
            let direction: Float = current > previous ? 1 : -1
            if lastDirection != 0, direction != lastDirection { count += 1 }
            lastDirection = direction
        }
        return count
    }

    @Test("Budget follows the display frame interval")
    func budgetFollowsFrameInterval() {
        let tuning = AdaptiveRenderQualityTuning()
        let at90 = AdaptiveRenderQualityLaw.gpuBudgetMs(frameInterval: 1.0 / 90.0, tuning: tuning)
        let at120 = AdaptiveRenderQualityLaw.gpuBudgetMs(frameInterval: 1.0 / 120.0, tuning: tuning)
        #expect(abs(at90 - 1000.0 / 90.0 * tuning.gpuBudgetFraction) < 1e-9)
        #expect(abs(at120 / at90 - 0.75) < 1e-9)
        #expect(at90 < 1000.0 / 90.0)
    }

    @Test("Constant over-budget load converges under the budget and stays there")
    func convergesUnderConstantOverload() {
        var controller = AdaptiveRenderQualityController()
        // 1 + 60 * 0.25 = 16 ms at the 0.5 ceiling: 1.6x the 10 ms budget.
        let history = simulate(seconds: 30, controller: &controller) { _ in 60 }
        let budget = AdaptiveRenderQualityLaw.gpuBudgetMs(
            frameInterval: Self.interval90, tuning: controller.tuning)
        let final = history.last!
        #expect(final < 0.5)
        #expect(1.0 + 60.0 * Double(final * final) <= budget)
        // Not over-shed: still using most of the budget.
        #expect(1.0 + 60.0 * Double(final * final) > budget * 0.7)
        // Settled within the first ten seconds, monotonically.
        #expect(Set(history.suffix(from: 900)).count == 1)
        #expect(reversals(history) == 0)
        #expect(final >= QualityConfig.visionMinRenderQuality)
    }

    @Test("Quality recovers to the ceiling when the load drops, without overshooting")
    func recoversWhenLoadDrops() {
        var controller = AdaptiveRenderQualityController()
        // Heavy for 10 s, then light enough to afford the ceiling (1 + 20 * 0.25 = 6 ms).
        let history = simulate(seconds: 60, controller: &controller) { $0 < 10 ? 60 : 20 }
        let low = history[899]
        #expect(low < 0.5)
        #expect(abs(history.last! - 0.5) < 0.0001)
        // Predictive recovery jumps instead of crawling +0.02 every 2 s: the
        // ceiling is back within a few seconds of the load dropping.
        let fullIndex = history.indices.last(where: { history[$0] < 0.4999 })! + 1
        #expect(fullIndex - 900 < Int(4 / Self.interval90))
        // Recovery never climbs back over the budget and has to shed again.
        #expect(reversals(Array(history.suffix(from: 900))) == 0)
    }

    @Test("Noisy input around the target does not make the quality hunt")
    func noisyLoadDoesNotOscillate() {
        var controller = AdaptiveRenderQualityController()
        let history = simulate(seconds: 60, noise: 0.08, controller: &controller) { _ in 60 }
        // After settling, the quality holds one value despite +/-8% frame noise.
        #expect(Set(history.suffix(from: 1350)).count == 1)
        #expect(reversals(history) <= 1)

        // Pure law: any load inside the dead band holds, whatever the cooldown.
        let tuning = AdaptiveRenderQualityTuning()
        let budget = AdaptiveRenderQualityLaw.gpuBudgetMs(frameInterval: Self.interval90, tuning: tuning)
        var rng = Noise()
        for _ in 0..<500 {
            let load = 0.9 + 0.09 * rng.next()
            let next = AdaptiveRenderQualityLaw.nextQuality(
                .init(quality: 0.33, ceiling: 0.5, hardFloor: 0.05, preferredFloor: 0.05,
                      gpuMs: load * budget, gpuTimingLive: true, frameInterval: Self.interval90,
                      smoothedFPS: 90, elapsed: 60),
                tuning: tuning)
            #expect(next == nil)
        }
    }

    @Test("Recovery moves to the predicted-safe quality, and refuses a move that would break the budget")
    func recoveryIsPredictive() {
        let tuning = AdaptiveRenderQualityTuning()
        let budget = AdaptiveRenderQualityLaw.gpuBudgetMs(frameInterval: Self.interval90, tuning: tuning)
        func input(load: Double, quality: Float, elapsed: Double = 60,
                   points: [AdaptiveRenderQualityLaw.CostPoint] = []) -> AdaptiveRenderQualityLaw.Input {
            .init(quality: quality, ceiling: 0.5, hardFloor: 0.05, preferredFloor: 0.05,
                  gpuMs: load * budget, gpuTimingLive: true, frameInterval: Self.interval90,
                  smoothedFPS: 90, elapsed: elapsed, costPoints: points)
        }
        func next(load: Double, quality: Float, elapsed: Double = 60) -> Float? {
            AdaptiveRenderQualityLaw.nextQuality(input(load: load, quality: quality, elapsed: elapsed), tuning: tuning)
        }
        // Inside the dead band: hold.
        #expect(next(load: 0.80, quality: 0.33) == nil)
        // Headroom without a measured slope: every ms is taken as per-pixel
        // (the upper bound on cost growth), so the move lands at a predicted
        // load of `recoverPredictedLoad` under the quality^2 fallback.
        let jump = next(load: 0.60, quality: 0.33)!
        #expect(abs(jump - 0.33 * Float((tuning.recoverPredictedLoad / 0.60).squareRoot())) < 1e-4)
        #expect(jump - 0.33 > tuning.recoverStep)
        #expect(next(load: 0.60, quality: 0.33, elapsed: tuning.gpuRecoverInterval - 0.1) == nil)
        // ...unless the user just raised the ceiling.
        var waived = input(load: 0.60, quality: 0.33, elapsed: 0.1)
        waived.recoverCooldownWaived = true
        #expect(AdaptiveRenderQualityLaw.nextQuality(waived, tuning: tuning) == jump)
        // One move never multiplies the pixels by more than the cap.
        let light = next(load: 0.05, quality: 0.2)!
        #expect(abs(light - 0.2 * Float(tuning.maxRecoverPixelRatio.squareRoot())) < 1e-4)
        // Measured points showing the cost really scales with pixels refuse
        // the probe step at a low quality that the unmeasured cap would allow.
        let perPixel = AdaptiveRenderQualityLaw.CostPoint(
            quality: 0.08, pixels: nil, gpuMs: 0.60 * budget * (0.08 * 0.08) / (0.06 * 0.06))
        #expect(AdaptiveRenderQualityLaw.nextQuality(input(load: 0.60, quality: 0.06, points: [perPixel]),
                                                     tuning: tuning) == nil)
        // With no slope measured yet, one probe step is allowed (capped ratio)...
        #expect(abs(next(load: 0.60, quality: 0.06)! - (0.06 + tuning.recoverStep)) < 1e-5)
        // ...but not from just under the budget.
        #expect(next(load: 0.80, quality: 0.06) == nil)
        // Points showing a flat (fixed) cost fit a zero slope, which predicts
        // no increase; a recovery does not trust it to size a move (see
        // recoverySlopeNeedsAWellMeasuredFit).
        let flat = AdaptiveRenderQualityLaw.CostPoint(quality: 0.08, pixels: nil, gpuMs: 0.80 * budget)
        let model = QualityPixelModel(quality: 0.06, pixels: nil, map: QualityPixelMap())
        let slope = AdaptiveRenderQualityLaw.costSlope(model: model, gpuMs: 0.80 * budget, points: [flat], tuning: tuning)
        #expect(slope == 0)
        #expect(AdaptiveRenderQualityLaw.predictedGPUMs(atPixels: 0.08 * 0.08, model: model, gpuMs: 0.80 * budget,
                                                        slope: slope, tuning: tuning) == 0.80 * budget)
        // Sheds are faster than recoveries.
        let shed = next(load: 1.3, quality: 0.33, elapsed: tuning.adjustInterval)!
        #expect(0.33 - shed >= tuning.minShedStep)
        #expect(tuning.adjustInterval < tuning.gpuRecoverInterval)
        // Never below the hard floor.
        #expect(next(load: 5, quality: 0.06)! >= 0.05)
        #expect(next(load: 5, quality: 0.05) == nil)
    }

    @Test("GPU timing sheds at full frame rate; without it the FPS path is unchanged")
    func gpuSignalShedsBeforeFramesDrop() {
        var controller = AdaptiveRenderQualityController()
        // 90 fps reported throughout, but GPU time is over budget.
        let history = simulate(seconds: 3, controller: &controller) { _ in 60 }
        #expect(history.last! < 0.5)

        // Same cadence with no GPU samples: nothing to act on, quality holds.
        var blind = AdaptiveRenderQualityController()
        var quality: Float = 0
        for frame in 0..<270 {
            quality = blind.update(smoothedFPS: 90, ceiling: 0.5, sceneFloor: 0.05,
                                   now: 100 + Double(frame) / 90, enabled: true,
                                   frameInterval: Self.interval90)
        }
        #expect(abs(quality - 0.5) < 0.0001)
    }

    @Test("Disabled governor passes the ceiling through whatever the GPU time")
    func disabledIgnoresGPUTime() {
        var controller = AdaptiveRenderQualityController()
        for frame in 0..<400 {
            let now = 100 + Double(frame) / 90
            controller.recordGPUFrame(ms: 40, renderQuality: 0.5, now: now)
            let quality = controller.update(smoothedFPS: 30, ceiling: 0.5, sceneFloor: 0.05,
                                            now: now, enabled: false, frameInterval: Self.interval90)
            #expect(abs(quality - 0.5) < 0.0001)
        }
    }

    @Test("Hitch frames and frames from another quality do not trigger a shed")
    func outliersAndStaleSamplesAreIgnored() {
        var controller = AdaptiveRenderQualityController()
        var quality: Float = 0
        for frame in 0..<600 {
            let now = 100 + Double(frame) / 90
            quality = controller.update(smoothedFPS: 90, ceiling: 0.5, sceneFloor: 0.05,
                                        now: now, enabled: true, frameInterval: Self.interval90)
            // One 80 ms hitch every 10 frames on an otherwise in-band 9.5 ms scene.
            controller.recordGPUFrame(ms: frame % 10 == 0 ? 80 : 9.5, renderQuality: quality, now: now)
            // Heavy frames tagged with a quality that is not the applied one.
            controller.recordGPUFrame(ms: 40, renderQuality: 0.7, now: now)
            controller.recordGPUFrame(ms: .nan, renderQuality: quality, now: now)
            controller.recordGPUFrame(ms: -1, renderQuality: quality, now: now)
        }
        #expect(abs(quality - 0.5) < 0.0001)
        #expect(controller.filteredGPUMs == 9.5)
    }

    @Test("Display interval estimate locks to the vsync cadence and ignores missed frames")
    func displayIntervalEstimate() {
        var estimator = DisplayFrameIntervalEstimator()
        #expect(estimator.interval == nil)
        // Missing every other vsync at 90 Hz is outside the plausible range.
        for _ in 0..<500 { estimator.observe(delta: 2.0 / 90.0) }
        #expect(estimator.interval == nil)
        // One in-range delta is not enough; a steady run is.
        estimator.observe(delta: 1.0 / 90.0)
        #expect(estimator.interval == nil)
        for _ in 0..<DisplayFrameIntervalEstimator.initialConfirmFrames { estimator.observe(delta: 1.0 / 90.0) }
        #expect(estimator.interval == 1.0 / 90.0)
        for _ in 0..<500 { estimator.observe(delta: .nan); estimator.observe(delta: 3.0 / 90.0) }
        #expect(estimator.interval == 1.0 / 90.0)
        // A faster display is adopted at once.
        estimator.observe(delta: 1.0 / 120.0)
        #expect(estimator.interval == 1.0 / 120.0)
        // 60 fps on that 120 Hz display is missed frames, not a slower display.
        for _ in 0..<500 { estimator.observe(delta: 1.0 / 60.0) }
        #expect(estimator.interval == 1.0 / 120.0)
        // A sustained slightly slower cadence (120 -> 100 Hz) is a real mode change.
        for _ in 0..<DisplayFrameIntervalEstimator.slowerConfirmFrames { estimator.observe(delta: 1.0 / 100.0) }
        #expect(estimator.interval == 1.0 / 100.0)
    }

    // MARK: - Review findings

    @Test("Half rate on a 120 Hz display is never taken for a 60 Hz display")
    func halfRateIsNotADisplayRate() {
        var estimator = DisplayFrameIntervalEstimator()
        // A heavy scene missing every other vsync from its first frame.
        for _ in 0..<2000 { estimator.observe(delta: 1.0 / 60.0) }
        #expect(estimator.interval == nil)
        // Interleaved good and missed frames do not confirm either.
        for _ in 0..<50 { estimator.observe(delta: 1.0 / 120.0); estimator.observe(delta: 1.0 / 60.0) }
        #expect(estimator.interval == nil)
        for _ in 0..<DisplayFrameIntervalEstimator.initialConfirmFrames { estimator.observe(delta: 1.0 / 120.0) }
        #expect(estimator.interval == 1.0 / 120.0)
    }

    @Test("Quality recovers from the floor when the cost there is mostly fixed")
    func recoversFromFloorWithFixedCost() {
        var controller = AdaptiveRenderQualityController()
        // A transient drives quality to the floor; afterwards the frame costs
        // 5 ms almost regardless of resolution (load 0.5 of a 10 ms budget).
        let history = simulate(seconds: 90, fixedMs: 5, controller: &controller) { $0 < 10 ? 6000 : 4 }
        let floorIndex = Int(10 / Self.interval90)
        #expect(history[floorIndex] == QualityConfig.visionMinRenderQuality)
        #expect(abs(history.last! - 0.5) < 0.0001)
        #expect(reversals(Array(history[floorIndex...])) == 0)
    }

    @Test("At the floor with a per-pixel cost the governor does not hunt")
    func floorWithPerPixelCostHolds() {
        var controller = AdaptiveRenderQualityController()
        // After the transient, cost is 2800 * q^2: 7 ms at 0.05, 13.7 ms at 0.07.
        let history = simulate(seconds: 60, fixedMs: 0, controller: &controller) { $0 < 10 ? 6000 : 2800 }
        let tail = Array(history[Int(20 / Self.interval90)...])
        #expect(tail.last! == QualityConfig.visionMinRenderQuality)
        #expect(reversals(tail) <= 1)
        #expect(Set(tail).count <= 2)
    }

    /// Drives the controller at 90 fps with a steady GPU time and a per-frame FPS reading.
    private func run(_ controller: inout AdaptiveRenderQualityController, from start: Double, frames: Int,
                     gpuMs: Double?, transient: Bool = false, fps: (Int) -> Double = { _ in 90 }) -> Float {
        var quality: Float = 0
        for frame in 0..<frames {
            let now = start + Double(frame) * Self.interval90
            quality = controller.update(smoothedFPS: fps(frame), ceiling: 0.5, sceneFloor: 0.05,
                                        now: now, enabled: true, frameInterval: Self.interval90)
            if let gpuMs { controller.recordGPUFrame(ms: gpuMs, renderQuality: quality, now: now, transient: transient) }
        }
        return quality
    }

    @Test("One slow frame does not shed while the GPU shows headroom; a lasting deficit does")
    func singleHitchDoesNotShed() {
        var controller = AdaptiveRenderQualityController()
        #expect(run(&controller, from: 100, frames: 180, gpuMs: 6) == 0.5)
        // A 200 ms hitch: smoothed FPS falls to 16 and climbs back within ~0.15 s.
        let afterHitch = run(&controller, from: 102, frames: 180, gpuMs: 6) { frame in
            90 - 74 * exp(-10 * Double(frame) * Self.interval90)
        }
        #expect(afterHitch == 0.5)
        // The same low reading held for a second is a real stall: shed.
        #expect(run(&controller, from: 104, frames: 90, gpuMs: 6) { _ in 40 } < 0.5)
    }

    @Test("Loading frames and pauses never start a blind FPS recovery")
    func gapsDoNotRecoverBlind() {
        var controller = AdaptiveRenderQualityController()
        // Settle below the ceiling on a heavy scene.
        var history = simulate(seconds: 12, controller: &controller) { _ in 60 }
        let settled = history.last!
        #expect(settled < 0.5)
        // 3 s of loading frames: update runs, no scene frame is timed, FPS reads a stale 90.
        var quality: Float = 0
        for frame in 0..<270 {
            let now = 112 + Double(frame) * Self.interval90
            quality = controller.update(smoothedFPS: 90, ceiling: 0.5, sceneFloor: 0.05,
                                        now: now, enabled: true, frameInterval: Self.interval90)
            controller.holdForNonSceneFrame(now: now)
        }
        #expect(quality == settled)
        // No samples at all for 3 s (GPU timing must stay latched).
        #expect(run(&controller, from: 115, frames: 270, gpuMs: nil) == settled)
        // The render loop pauses for 30 s, then resumes with a stale 90 fps reading.
        #expect(run(&controller, from: 148, frames: 20, gpuMs: nil) == settled)
        // The same scene resumes: it holds, with no re-shed.
        history = simulate(seconds: 6, controller: &controller, startTime: 149) { _ in 60 }
        #expect(history.allSatisfy { $0 == settled })
    }

    @Test("Frames drawn by a fallback pipeline do not drive the governor")
    func fallbackPipelineFramesAreIgnored() {
        var controller = AdaptiveRenderQualityController()
        #expect(run(&controller, from: 100, frames: 90, gpuMs: 9) == 0.5)
        // A 3 s compile served by the generic shader at 1.3x the budget.
        #expect(run(&controller, from: 101, frames: 270, gpuMs: 13, transient: true) == 0.5)
        #expect(controller.filteredGPUMs == 9)
        // The same cost from the exact pipeline is real and sheds.
        #expect(run(&controller, from: 104, frames: 270, gpuMs: 13) < 0.5)
    }

    // MARK: - Measured physical pixels (simulated compositor plant)

    /// A stand-in for CompositorServices + the GPU. The drawable's physical
    /// pixel count is affine in the requested quality (the governor must learn
    /// that; it is not quality^2), reaches a new quality only after a delay and
    /// a linear ramp, and may update the size only every few frames. GPU time
    /// is a fixed overhead plus a cost per physical megapixel.
    private struct CompositorPlant {
        var basePixels = 1_200_000.0
        var pixelsPerQuality = 6_000_000.0
        var rampDelayFrames = 2
        var rampFrames = 27
        var rampUpdateEvery = 1
        var fixedMs = 1.5
        var msPerMegapixel: (Double) -> Double

        private var requested: Float?
        private var from = 0.0
        private var target = 0.0
        private var shown = 0.0
        private var framesSinceRequest = 0

        init(msPerMegapixel: @escaping (Double) -> Double) {
            self.msPerMegapixel = msPerMegapixel
        }

        func pixels(at quality: Float) -> Double { basePixels + pixelsPerQuality * Double(quality) }

        /// The physical pixel count of this frame's drawable.
        mutating func frame(requesting quality: Float) -> Int {
            if requested == nil {
                shown = pixels(at: quality)
                target = shown
                from = shown
            }
            if requested != quality {
                requested = quality
                from = shown
                target = pixels(at: quality)
                framesSinceRequest = 0
            } else {
                framesSinceRequest += 1
            }
            let rampFrame = framesSinceRequest - rampDelayFrames
            if rampFrame >= 0, rampFrame % max(1, rampUpdateEvery) == 0 {
                let t = min(1, Double(rampFrame) / Double(max(1, rampFrames)))
                shown = from + (target - from) * t
            }
            return Int(shown.rounded())
        }

        func gpuMs(pixels: Int, time: Double) -> Double {
            fixedMs + msPerMegapixel(time) * Double(pixels) / 1_000_000
        }
    }

    private struct PlantFrame {
        var time: Double
        var quality: Float
        var pixels: Int
        var gpuMs: Double
        var sceneGeneration: UInt64 = 0
    }

    /// Runs the real controller against `plant` at 90 Hz. Each frame: decide,
    /// acquire the drawable (observed by the governor), and deliver GPU timing
    /// three frames late, tagged with the frame's quality and physical pixels.
    private func simulate(plant: inout CompositorPlant, controller: inout AdaptiveRenderQualityController,
                          seconds: Double, startTime: Double = 0, noise: Double = 0,
                          sceneGeneration: UInt64 = 0,
                          ceiling: (Double) -> Float) -> [PlantFrame] {
        var rng = Noise()
        var frames: [PlantFrame] = []
        var pending: [PlantFrame] = []
        let count = Int(seconds / Self.interval90)
        for index in 0..<count {
            let time = startTime + Double(index) * Self.interval90
            let now = 100 + time
            if pending.count > 3 {
                let sample = pending.removeFirst()
                controller.recordGPUFrame(ms: sample.gpuMs, renderQuality: sample.quality,
                                          physicalPixels: sample.pixels, now: now,
                                          sceneGeneration: sample.sceneGeneration)
            }
            let quality = controller.update(smoothedFPS: 90, ceiling: ceiling(time),
                                            sceneFloor: QualityConfig.visionMinRenderQuality,
                                            now: now, enabled: true, frameInterval: Self.interval90)
            let pixels = plant.frame(requesting: quality)
            controller.observeDrawable(physicalPixels: pixels, renderQuality: quality, now: now)
            let cost = plant.gpuMs(pixels: pixels, time: time) * (1 + noise * rng.next())
            let frame = PlantFrame(time: time, quality: quality, pixels: pixels, gpuMs: cost,
                                   sceneGeneration: sceneGeneration)
            pending.append(frame)
            frames.append(frame)
        }
        return frames
    }

    private var budget90: Double {
        AdaptiveRenderQualityLaw.gpuBudgetMs(frameInterval: Self.interval90, tuning: AdaptiveRenderQualityTuning())
    }

    @Test("Converges under the budget on measured pixels without oscillating, through a ramped resize")
    func plantConvergesWithoutOscillation() {
        // The ramp start delay is undocumented: 2 frames, and 40 frames (0.44 s,
        // past any short time-guess settle; the tracker must wait for the size
        // to move rather than settle at the old size).
        for (updateEvery, delay) in [(1, 2), (4, 2), (1, 40), (4, 40)] {
            var plant = CompositorPlant { _ in 3.45 }   // 1.5 + 3.45 * 4.2 MP = 16 ms at 0.5
            plant.rampUpdateEvery = updateEvery
            plant.rampDelayFrames = delay
            var controller = AdaptiveRenderQualityController()
            let frames = simulate(plant: &plant, controller: &controller, seconds: 30, noise: 0.05) { _ in 0.5 }
            let history = frames.map(\.quality)
            let final = frames.last!
            let settledCost = plant.gpuMs(pixels: Int(plant.pixels(at: final.quality)), time: 30)
            #expect(final.quality < 0.5)
            #expect(settledCost <= budget90)
            // Not over-shed: still using most of the budget.
            #expect(settledCost > budget90 * 0.75)
            // Settles within ten seconds and never turns back.
            #expect(Set(history.suffix(from: Int(10 / Self.interval90))).count == 1)
            #expect(reversals(history) == 0)
            // The quality -> pixels relation was learned from settled drawables.
            #expect(controller.pixelMap.isUsable)
            for point in controller.pixelMap.points {
                #expect(abs(point.pixels - plant.pixels(at: point.quality)) <= 1)
            }
            // The probe's measured ramp includes the start delay.
            let rampMs = controller.diagnostics(now: 130).lastRampMs ?? 0
            #expect(rampMs >= Double(delay) * Self.interval90 * 1000)
        }
    }

    @Test("Raising the ceiling jumps to the predicted-safe quality instead of crawling")
    func ceilingRaiseIsFast() {
        for delay in [2, 40] {
            var plant = CompositorPlant { _ in 1.0 }   // 1.5 + 5.4 MP = 6.9 ms at 0.7: affordable
            plant.rampDelayFrames = delay
            var controller = AdaptiveRenderQualityController()
            let frames = simulate(plant: &plant, controller: &controller, seconds: 20) { $0 < 10 ? 0.33 : 0.7 }
            let raise = Int(10 / Self.interval90)
            #expect(abs(frames[raise - 1].quality - 0.33) < 1e-4)
            // The old +0.02-per-2-s crawl took ~37 s; now it takes a couple of
            // predictive moves, each waiting only for the drawable to settle.
            let reached = frames[raise...].firstIndex { $0.quality >= 0.7 - 1e-4 }
            #expect(reached != nil)
            if let reached { #expect(frames[reached].time - 10 < 3) }
            // Monotonic climb, never over the budget.
            #expect(reversals(frames[raise...].map(\.quality)) == 0)
            #expect(frames[raise...].allSatisfy { $0.gpuMs <= budget90 })

            // Cutting the ceiling is honoured on the same frame and restarts the
            // settle; raising it again returns to the ceiling in one move.
            let cut = simulate(plant: &plant, controller: &controller, seconds: 4, startTime: 20) { $0 < 22 ? 0.4 : 0.7 }
            #expect(abs(cut[0].quality - 0.4) < 1e-4)
            let back = cut.firstIndex { $0.quality >= 0.7 - 1e-4 }
            #expect(back != nil)
            if let back { #expect(cut[back].time - 22 < 0.1) }
            for point in controller.pixelMap.points {
                #expect(abs(point.pixels - plant.pixels(at: point.quality)) <= 1)
            }
        }
    }

    @Test("A sudden overload is shed safely: back under budget quickly, never below the floor, not over-shed")
    func overloadIsShedSafely() {
        // Comfortable at the 0.5 ceiling (1.5 + 1.5 * 4.2 = 7.8 ms), then the
        // scene becomes 2.5x as expensive per pixel (17.25 ms at 0.5).
        var plant = CompositorPlant { $0 < 10 ? 1.5 : 3.75 }
        var controller = AdaptiveRenderQualityController()
        let frames = simulate(plant: &plant, controller: &controller, seconds: 30, noise: 0.05) { _ in 0.5 }
        let step = Int(10 / Self.interval90)
        #expect(abs(frames[step - 1].quality - 0.5) < 1e-4)
        let after = Array(frames[step...])
        // Back inside the budget (by the noiseless cost) within three seconds.
        let recovered = after.firstIndex { plant.gpuMs(pixels: $0.pixels, time: $0.time) <= budget90 }
        #expect(recovered != nil)
        if let recovered { #expect(after[recovered].time - 10 < 3) }
        #expect(after.allSatisfy { $0.quality >= QualityConfig.visionMinRenderQuality })
        let final = after.last!
        let settledCost = plant.gpuMs(pixels: Int(plant.pixels(at: final.quality)), time: 30)
        #expect(settledCost <= budget90)
        #expect(settledCost > budget90 * 0.75)
        #expect(reversals(after.map(\.quality)) == 0)
        #expect(Set(after.suffix(from: Int(10 / Self.interval90)).map(\.quality)).count == 1)
    }

    @Test("Cost points from a previous scene never size a recovery on the next one")
    func sceneChangeForgetsCostPoints() {
        // Scene A: mostly fixed cost (7 ms + 0.3 ms/MP). The user cuts the
        // ceiling 0.4 -> 0.3 and raises it back, so A leaves cost points at
        // several qualities between 0.3 and 0.4.
        var plant = CompositorPlant { _ in 0.3 }
        plant.fixedMs = 7
        var controller = AdaptiveRenderQualityController()
        let a = simulate(plant: &plant, controller: &controller, seconds: 6, sceneGeneration: 0) {
            $0 < 2 || $0 >= 4 ? 0.4 : 0.3
        }
        #expect(abs(a.last!.quality - 0.4) < 1e-4)
        #expect(controller.diagnostics(now: 106).gpuMsPerMegapixel != nil)
        // Scene B at the same quality: all per-pixel, 13% cheaper than A here,
        // inside the arrival-drift tolerance that would otherwise have kept
        // A's points (which, with B's cost, fit a negative slope).
        let pixelsAt04 = Double(a.last!.pixels)
        let costB = 0.87 * plant.gpuMs(pixels: a.last!.pixels, time: 6)
        plant.fixedMs = 0
        plant.msPerMegapixel = { _ in costB / pixelsAt04 * 1_000_000 }
        #expect(plant.gpuMs(pixels: Int(plant.pixels(at: 0.7)), time: 8) > budget90)
        let b = simulate(plant: &plant, controller: &controller, seconds: 2, startTime: 6, sceneGeneration: 1) { _ in 0.4 }
        #expect(controller.filteredGPUMs != nil)
        #expect(controller.diagnostics(now: 108).gpuMsPerMegapixel == nil)
        // The user raises the ceiling to 0.7, where B is over the budget. The recovery is sized by the all-per-pixel bound, not
        // by A's flat line (which would jump straight to the ceiling).
        let raised = simulate(plant: &plant, controller: &controller, seconds: 6, startTime: 8,
                              sceneGeneration: 1) { _ in 0.7 }
        #expect(raised.last!.quality > b.last!.quality)
        #expect(raised.last!.quality < 0.7)
        #expect(raised.allSatisfy { plant.gpuMs(pixels: $0.pixels, time: $0.time) <= budget90 })
        #expect(reversals(raised.map(\.quality)) == 0)
    }

    @Test("A recovery trusts the fitted line only when it is well measured")
    func recoverySlopeNeedsAWellMeasuredFit() {
        let tuning = AdaptiveRenderQualityTuning()
        let budget = AdaptiveRenderQualityLaw.gpuBudgetMs(frameInterval: Self.interval90, tuning: tuning)
        func next(gpuMs: Double, quality: Float, points: [AdaptiveRenderQualityLaw.CostPoint]) -> Float? {
            AdaptiveRenderQualityLaw.nextQuality(
                .init(quality: quality, ceiling: 0.7, hardFloor: 0.05, preferredFloor: 0.05,
                      gpuMs: gpuMs, gpuTimingLive: true, frameInterval: Self.interval90,
                      smoothedFPS: 90, elapsed: 60, costPoints: points),
                tuning: tuning)
        }
        func point(_ quality: Float, _ gpuMs: Double) -> AdaptiveRenderQualityLaw.CostPoint {
            .init(quality: quality, pixels: nil, gpuMs: gpuMs)
        }
        let aim = tuning.recoverPredictedLoad * budget
        // All-per-pixel bound from 0.2 at half the budget (quality^2 proxy).
        let bound = 0.2 * Float((aim / (0.5 * budget)).squareRoot())
        // A flat fit (cost the same at other qualities) and a negative one
        // (noise, or another scene's point) fall back to the bound instead of
        // jumping by the full pixel cap, with two points or with three.
        for points in [[point(0.3, 0.5 * budget)], [point(0.3, 0.45 * budget)],
                       [point(0.3, 0.5 * budget), point(0.25, 0.5 * budget)],
                       [point(0.3, 0.45 * budget), point(0.25, 0.47 * budget)]] {
            let flat = next(gpuMs: 0.5 * budget, quality: 0.2, points: points)!
            #expect(abs(flat - bound) < 1e-4)
            #expect(flat < 0.2 * Float(tuning.maxRecoverPixelRatio.squareRoot()) - 0.05)
        }
        // A real line (cost = 2 + 100 q^2): two points are not enough to size
        // a recovery past the bound...
        func cost(_ q: Double) -> Double { 2 + 100 * q * q }
        let twoPoints = next(gpuMs: cost(0.2), quality: 0.2, points: [point(0.25, cost(0.25))])!
        #expect(abs(twoPoints - 0.2 * Float((aim / cost(0.2)).squareRoot())) < 1e-4)
        // ...three spanning a wide range and lying on the line are, and the
        // move lands where the line predicts `aim`.
        let three = next(gpuMs: cost(0.2), quality: 0.2, points: [point(0.25, cost(0.25)), point(0.15, cost(0.15))])!
        #expect(abs(three - Float(((aim - 2) / 100).squareRoot())) < 1e-4)
        #expect(three > twoPoints)
        // The same points with one far off the line are not trusted.
        let scattered = next(gpuMs: cost(0.2), quality: 0.2,
                             points: [point(0.25, cost(0.25)), point(0.15, cost(0.15)),
                                      point(0.22, cost(0.22) * 1.25)])!
        #expect(abs(scattered - twoPoints) < 1e-4)
    }

    @Test("GPU samples are accepted only once the physical size has settled after a change")
    func settleWaitsForStablePhysicalSize() {
        let tuning = AdaptiveRenderQualityTuning()
        var tracker = DrawableSettleTracker()
        var now = 0.0
        func frame(_ quality: Float, _ pixels: Int) -> DrawableSettleTracker.Settled? {
            defer { now += Self.interval90 }
            return tracker.observe(quality: quality, pixels: pixels, now: now, tuning: tuning)
        }
        // The first drawable proves nothing on its own (it may predate the
        // applied quality); a resize that then holds at 0.3 / 3.0 MP settles.
        var reported: DrawableSettleTracker.Settled?
        #expect(frame(0.3, 2_900_000) == nil)
        for _ in 0..<30 { if let point = frame(0.3, 3_000_000) { reported = point } }
        #expect(reported?.pixels == 3_000_000)
        #expect(tracker.isSettled(now: now, tuning: tuning))
        // Quality changes; the compositor has not resized yet. Old-size samples
        // must not be taken for the new quality.
        _ = frame(0.4, 3_000_000)
        #expect(!tracker.isSettled(now: now, tuning: tuning))
        #expect(!tracker.accepts(samplePixels: 3_000_000, now: now, tuning: tuning))
        // The ramp: sizes move every frame.
        for pixels in stride(from: 3_100_000, through: 3_600_000, by: 100_000) {
            #expect(frame(0.4, pixels) == nil)
            #expect(!tracker.isSettled(now: now, tuning: tuning))
        }
        // Holds still: settled after `settleStableFrames`, at the new size only.
        for _ in 0..<(tuning.settleStableFrames - 1) {
            #expect(frame(0.4, 3_600_000) == nil)
        }
        #expect(frame(0.4, 3_600_000)?.pixels == 3_600_000)
        #expect(tracker.accepts(samplePixels: 3_600_000, now: now, tuning: tuning))
        #expect(!tracker.accepts(samplePixels: 3_300_000, now: now, tuning: tuning))
        #expect(tracker.lastRampSeconds.map { abs($0 - 6 * Self.interval90) < 1e-9 } == true)

        // A change that maps to the same size (or whose ramp has not started)
        // is not settled by stability, however long the old size has held:
        // only the `maxSettleWait` bound accepts it, and it teaches nothing.
        let measuredRamp = tracker.lastRampSeconds
        let changed = now
        while now - changed < tuning.maxSettleWait - 1.5 * Self.interval90 {
            #expect(frame(0.401, 3_600_000) == nil)
            #expect(!tracker.isSettled(now: now, tuning: tuning))
        }
        // When the bound runs out the pair is reported once, as unmeasured.
        reported = nil
        for _ in 0..<3 { if let point = frame(0.401, 3_600_000) { reported = point } }
        #expect(reported == DrawableSettleTracker.Settled(quality: 0.401, pixels: 3_600_000, measured: false))
        #expect(tracker.isSettled(now: now, tuning: tuning))
        #expect(!tracker.settledByStability(tuning: tuning))
        #expect(tracker.lastRampSeconds == measuredRamp)

        // A size that never holds still is accepted after `maxSettleWait`.
        let restless = now
        var size = 4_000_000
        while now - restless < tuning.maxSettleWait - 1.5 * Self.interval90 {
            size += 1
            _ = frame(0.5, size)
            #expect(!tracker.isSettled(now: now, tuning: tuning))
        }
        for _ in 0..<2 {
            size += 1
            _ = frame(0.5, size)
        }
        #expect(tracker.isSettled(now: now, tuning: tuning))
        #expect(tracker.accepts(samplePixels: size - 7, now: now, tuning: tuning))
    }

    @Test("A ramp that starts late is never settled at the old size, and a late resize re-reports")
    func lateRampIsNotSettledAtTheOldSize() {
        let tuning = AdaptiveRenderQualityTuning()
        var tracker = DrawableSettleTracker()
        var now = 0.0
        func frame(_ quality: Float, _ pixels: Int) -> DrawableSettleTracker.Settled? {
            defer { now += Self.interval90 }
            return tracker.observe(quality: quality, pixels: pixels, now: now, tuning: tuning)
        }
        // Steady for seconds at 0.33: a long stable run at the old size.
        for _ in 0..<30 { _ = frame(0.33, 3_000_000) }
        for _ in 0..<10 { _ = frame(0.33, 3_100_000) }
        for _ in 0..<300 { _ = frame(0.33, 3_000_000) }
        #expect(tracker.stableFrames > 200)
        // The compositor starts resizing 40 frames (0.44 s) after the change.
        for _ in 0..<40 {
            #expect(frame(0.45, 3_000_000) == nil)
            #expect(!tracker.isSettled(now: now, tuning: tuning))
        }
        for pixels in stride(from: 3_100_000, through: 3_700_000, by: 100_000) { #expect(frame(0.45, pixels) == nil) }
        var reported: DrawableSettleTracker.Settled?
        for _ in 0..<tuning.settleStableFrames { if let point = frame(0.45, 3_700_000) { reported = point } }
        #expect(reported?.pixels == 3_700_000)
        // The measured ramp includes the start delay.
        #expect((tracker.lastRampSeconds ?? 0) >= 40 * Self.interval90)

        // A ramp that starts even after `maxSettleWait`: samples at the old
        // size are accepted by the bound, but once the size moves the settle
        // is withdrawn (the bound restarts) and the real size is reported.
        let changed = now
        reported = nil
        while now - changed < tuning.maxSettleWait + 0.2 { if let point = frame(0.55, 3_700_000) { reported = point } }
        #expect(reported?.measured == false)
        #expect(tracker.accepts(samplePixels: 3_700_000, now: now, tuning: tuning))
        for pixels in stride(from: 3_800_000, through: 4_300_000, by: 100_000) {
            #expect(frame(0.55, pixels) == nil)
            #expect(!tracker.isSettled(now: now, tuning: tuning))
        }
        reported = nil
        for _ in 0..<tuning.settleStableFrames { if let point = frame(0.55, 4_300_000) { reported = point } }
        #expect(reported == DrawableSettleTracker.Settled(quality: 0.55, pixels: 4_300_000, measured: true))
        #expect(!tracker.accepts(samplePixels: 3_700_000, now: now, tuning: tuning))
        // A second resize at the same quality after a reported settle
        // withdraws it and reports the new size.
        _ = frame(0.55, 4_400_000)
        #expect(!tracker.isSettled(now: now, tuning: tuning))
        reported = nil
        for _ in 0..<tuning.settleStableFrames { if let point = frame(0.55, 4_400_000) { reported = point } }
        #expect(reported?.pixels == 4_400_000)
    }

    @Test("Quality -> pixels map: exact inside, conservative outside, quality^2 until two points")
    func qualityPixelMap() {
        var map = QualityPixelMap()
        map.record(quality: 0.3, pixels: 3_000_000)
        #expect(!map.isUsable)
        // One point: the model falls back to the quality^2 law.
        let fallback = QualityPixelModel(quality: 0.3, pixels: 3_000_000, map: map)
        #expect(abs(fallback.pixels(at: 0.6) - 12_000_000) < 1)
        #expect(abs(fallback.quality(forPixels: 12_000_000) - 0.6) < 1e-5)

        // Affine device mapping: 1.2 MP + 6 MP x quality.
        map.record(quality: 0.5, pixels: 4_200_000)
        map.record(quality: 0.4, pixels: 3_600_000)
        #expect(map.isUsable)
        #expect(map.points.map(\.quality) == [0.3, 0.4, 0.5])
        #expect(abs(map.pixels(at: 0.45) - 3_900_000) < 1)
        #expect(abs(map.quality(forPixels: 3_900_000) - 0.45) < 1e-5)
        // Outside the measured range the larger estimate wins (safe in both
        // directions), and the relation stays invertible.
        #expect(map.pixels(at: 0.7) >= 1_200_000 + 6_000_000 * 0.7 - 1)
        #expect(map.pixels(at: 0.1) >= 1_200_000 + 6_000_000 * 0.1 - 1)
        #expect(abs(map.pixels(at: map.quality(forPixels: 6_000_000)) - 6_000_000) < 10)
        // Relative to a measured point that disagrees slightly with the map,
        // the model scales by the map's shape.
        let model = QualityPixelModel(quality: 0.4, pixels: 3_636_000, map: map)
        #expect(abs(model.pixels(at: 0.5) - 3_636_000 * 4_200_000 / 3_600_000) < 1)
        // A measurement that contradicts older points replaces them.
        map.record(quality: 0.45, pixels: 3_500_000)
        #expect(map.points.map(\.quality) == [0.3, 0.45, 0.5])
        // Bounded: the oldest points go.
        for index in 0..<40 {
            map.record(quality: 0.05 + Float(index) * 0.016, pixels: 1_000_000 + Double(index) * 90_000)
        }
        #expect(map.points.count == QualityPixelMap.capacity)
        #expect(zip(map.points, map.points.dropFirst()).allSatisfy { $0.quality < $1.quality && $0.pixels < $1.pixels })
    }

    @Test("The pixel plan is delivered by the ordered levers; render quality is the only lever today")
    func leverOrder() {
        #expect(AdaptiveQualityLever.order == [.renderQuality])
        // An exact (FPS-path) request round-trips through the learned pixel model.
        let tuning = AdaptiveRenderQualityTuning()
        var map = QualityPixelMap()
        map.record(quality: 0.3, pixels: 3_000_000)
        map.record(quality: 0.5, pixels: 4_200_000)
        let input = AdaptiveRenderQualityLaw.Input(
            quality: 0.4, ceiling: 0.5, hardFloor: 0.05, preferredFloor: 0.05, gpuMs: nil,
            gpuTimingLive: false, frameInterval: Self.interval90, smoothedFPS: 60, elapsed: 60,
            pixels: 3_600_000, pixelMap: map)
        #expect(abs((AdaptiveRenderQualityLaw.nextQuality(input, tuning: tuning) ?? 0) - 0.35) < 1e-4)
    }
}
