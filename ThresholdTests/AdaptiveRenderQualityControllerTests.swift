import Foundation
import Testing
@testable import Threshold

@Suite("Vision Pro adaptive render quality")
struct AdaptiveRenderQualityControllerTests {
    @Test("Sustained load lowers the drawable only after 30% input and recovers one control at a time")
    func automaticUpscale() {
        var controller = AdaptiveRenderQualityController()
        var now = 1.0
        var output: Float = 0.8
        func update(_ frames: Int, ms: Double, interacting: Bool) {
            for _ in 0..<frames {
                now += 1.0 / 90
                let oldOutput = output
                let oldInput = controller.automaticUpscaleScale ?? 0.5
                output = controller.updateVision(enabled: true, canAdaptUpscale: true, manualQuality: 0.8,
                    smoothedFPS: 90, frameInterval: 1.0 / 90, now: now, interacting: interacting)
                let input = controller.automaticUpscaleScale ?? 0
                if oldOutput != output || oldInput != input {
                    #expect((0.6...0.8).contains(output) && (0.3...0.8).contains(input))
                    #expect(output == oldOutput || input == oldInput)
                    #expect(output == 0.8 || input == 0.3)
                    #expect(oldOutput - output <= 0.0501)
                    #expect(output - oldOutput <= 0.0201 && input - oldInput <= 0.0201)
                }
                controller.recordVisionGPUFrame(ms: ms, renderQuality: output, automaticUpscaleScale: input, now: now)
            }
        }
        update(1, ms: 20, interacting: false)
        #expect(output == 0.8 && controller.automaticUpscaleScale == 0.5)
        update(45, ms: 20, interacting: false)
        #expect(output == 0.8 && controller.automaticUpscaleScale == 0.3)
        update(360, ms: 20, interacting: false)
        #expect(abs(output - 0.6) < 0.0001 && controller.automaticUpscaleScale == 0.3)
        update(240, ms: 2, interacting: true)
        #expect(abs(output - 0.6) < 0.0001 && controller.automaticUpscaleScale == 0.3)
        update(9500, ms: 2, interacting: false)
        #expect(output == 0.8 && controller.automaticUpscaleScale == 0.8)

        let manual = controller.updateVision(enabled: false, canAdaptUpscale: true, manualQuality: 0.4,
            smoothedFPS: 90, frameInterval: nil, now: now, interacting: false)
        #expect(manual == 0.4 && controller.automaticUpscaleScale == nil)
        let overridden = controller.updateVision(enabled: true, canAdaptUpscale: false, manualQuality: 0.4,
            smoothedFPS: 90, frameInterval: nil, now: now, interacting: false)
        #expect(overridden == 0.6 && controller.automaticUpscaleScale == nil)
    }

    @Test("Auto never drops below 60% output, even with a lower saved quality or no upscaler")
    func autoOutputFloor() {
        for available in [false, true] {
            for saved in [Float(0.3), 0.6, 0.7, 1] {
                var controller = AdaptiveRenderQualityController()
                let ceiling = max(0.6, min(0.8, saved))
                var output = controller.updateVision(enabled: false, canAdaptUpscale: available, manualQuality: saved,
                    smoothedFPS: 32, frameInterval: 1.0 / 90, now: 0, interacting: false)
                #expect(output == saved)
                for frame in 1...360 {
                    let now = Double(frame) / 90
                    output = controller.updateVision(enabled: true, canAdaptUpscale: available, manualQuality: saved,
                        smoothedFPS: 32, frameInterval: 1.0 / 90, now: now, interacting: true)
                    let input = controller.automaticUpscaleScale
                    #expect((0.6...ceiling).contains(output))
                    if available && output < ceiling { #expect(input == 0.3) }
                    controller.recordVisionGPUFrame(ms: 30, renderQuality: output, automaticUpscaleScale: input, now: now)
                }
                #expect(abs(output - 0.6) < 0.0001)
                let manual = controller.updateVision(enabled: false, canAdaptUpscale: available, manualQuality: saved,
                    smoothedFPS: 32, frameInterval: 1.0 / 90, now: 5, interacting: false)
                #expect(manual == saved)
            }
        }
    }

    @Test("A direct fallback keeps the current drawable size and can immediately shed load")
    func automaticUpscaleHandoff() {
        var controller = AdaptiveRenderQualityController()
        func tick(_ frame: Int, available: Bool) -> Float {
            let now = Double(frame) / 90
            let output = controller.updateVision(enabled: true, canAdaptUpscale: available, manualQuality: 1,
                smoothedFPS: 90, frameInterval: 1.0 / 90, now: now, interacting: true)
            controller.recordVisionGPUFrame(ms: 24, renderQuality: output,
                                            automaticUpscaleScale: controller.automaticUpscaleScale, now: now)
            return output
        }
        #expect(tick(0, available: true) == 0.8)
        #expect(tick(1, available: false) == 0.8)
        #expect(controller.automaticUpscaleScale == nil)
        for frame in 2..<180 { _ = tick(frame, available: false) }
        let reduced = tick(180, available: false)
        #expect(reduced == 0.6)
        let restored = tick(181, available: true)
        #expect(abs(restored - reduced) < 0.0001)
        #expect(controller.automaticUpscaleScale == 0.3)
        for _ in 0..<controller.tuning.filterMinimumSamples {
            controller.recordVisionGPUFrame(ms: 24, renderQuality: 0.8, automaticUpscaleScale: 0.3, now: 3)
        }
        #expect(controller.filteredGPUMs == nil)
    }

    @Test("Auto upscaling respects a 120 Hz display's tighter GPU budget")
    func automaticUpscaleRefreshRate() {
        func scale(_ hz: Double) -> Float? {
            var controller = AdaptiveRenderQualityController()
            for frame in 0..<Int(hz) {
                let now = Double(frame) / hz
                let output = controller.updateVision(enabled: true, canAdaptUpscale: true, manualQuality: 1,
                    smoothedFPS: hz, frameInterval: 1 / hz, now: now, interacting: false)
                controller.recordVisionGPUFrame(ms: 8.5, renderQuality: output,
                                                automaticUpscaleScale: controller.automaticUpscaleScale, now: now)
            }
            return controller.automaticUpscaleScale
        }
        #expect(scale(90) == 0.5)
        #expect((scale(120) ?? 1) < 0.5)
    }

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

    @Test("Quality recovers to the ceiling when the load drops, slower than it shed")
    func recoversWhenLoadDrops() {
        var controller = AdaptiveRenderQualityController()
        // Heavy for 10 s, then light enough to afford the ceiling (1 + 20 * 0.25 = 6 ms).
        let history = simulate(seconds: 60, controller: &controller) { $0 < 10 ? 60 : 20 }
        let shedFrames = history.prefix(900).firstIndex(of: history[899])!
        let low = history[899]
        #expect(low < 0.5)
        #expect(abs(history.last! - 0.5) < 0.0001)
        let fullIndex = history.indices.last(where: { history[$0] < 0.4999 })! + 1
        #expect(fullIndex - 900 > shedFrames)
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

    @Test("A step up is refused when its predicted cost would break the budget")
    func recoveryIsPredictive() {
        let tuning = AdaptiveRenderQualityTuning()
        let budget = AdaptiveRenderQualityLaw.gpuBudgetMs(frameInterval: Self.interval90, tuning: tuning)
        func next(load: Double, quality: Float, elapsed: Double = 60) -> Float? {
            AdaptiveRenderQualityLaw.nextQuality(
                .init(quality: quality, ceiling: 0.5, hardFloor: 0.05, preferredFloor: 0.05,
                      gpuMs: load * budget, gpuTimingLive: true, frameInterval: Self.interval90,
                      smoothedFPS: 90, elapsed: elapsed),
                tuning: tuning)
        }
        #expect(next(load: 0.80, quality: 0.33) == nil)
        #expect(next(load: 0.60, quality: 0.33) == 0.33 + tuning.recoverStep)
        #expect(next(load: 0.60, quality: 0.33, elapsed: tuning.gpuRecoverInterval - 0.1) == nil)
        // The same load at a low quality is a much larger pixel jump. Once two
        // measured points show the cost really scales with pixels, it is refused.
        let perPixel = AdaptiveRenderQualityLaw.Reference(quality: 0.08, gpuMs: 0.60 * budget * (0.08 * 0.08) / (0.06 * 0.06))
        #expect(AdaptiveRenderQualityLaw.nextQuality(
            .init(quality: 0.06, ceiling: 0.5, hardFloor: 0.05, preferredFloor: 0.05,
                  gpuMs: 0.60 * budget, gpuTimingLive: true, frameInterval: Self.interval90,
                  smoothedFPS: 90, elapsed: 60, reference: perPixel),
            tuning: tuning) == nil)
        // With no slope measured yet, one probe step is allowed (capped ratio)...
        #expect(next(load: 0.60, quality: 0.06) == 0.06 + tuning.recoverStep)
        // ...but not from just under the budget.
        #expect(next(load: 0.80, quality: 0.06) == nil)
        // Two points showing a flat (fixed) cost predict no increase.
        let flat = AdaptiveRenderQualityLaw.Reference(quality: 0.08, gpuMs: 0.80 * budget)
        #expect(AdaptiveRenderQualityLaw.predictedGPUMs(at: 0.08, quality: 0.06, gpuMs: 0.80 * budget,
                                                        reference: flat, tuning: tuning) == 0.80 * budget)
        // Sheds are faster and larger than recoveries.
        let shed = next(load: 1.3, quality: 0.33, elapsed: tuning.adjustInterval)!
        #expect(0.33 - shed > tuning.recoverStep)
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

    @Test("Resetting the cost model drops the samples and the slope reference, not the applied quality")
    func resetCostModel() {
        // A frame that costs 8 ms whatever the quality, shed once by a lasting FPS stall.
        func settledBelowCeiling() -> AdaptiveRenderQualityController {
            var controller = AdaptiveRenderQualityController()
            #expect(run(&controller, from: 100, frames: 180, gpuMs: 8) == 0.5)
            #expect(abs(run(&controller, from: 102, frames: 60, gpuMs: 8) { _ in 40 } - 0.4) < 0.0001)
            #expect(abs(run(&controller, from: 103, frames: 60, gpuMs: 8) - 0.4) < 0.0001)
            #expect(controller.filteredGPUMs == 8)
            return controller
        }

        // Kept: 8 ms at 0.5 and at 0.4 measures a fixed cost, so +0.02 is
        // predicted to cost the same and the governor recovers.
        var kept = settledBelowCeiling()
        #expect(run(&kept, from: 103 + 60 * Self.interval90, frames: 270, gpuMs: 8) > 0.4)

        // Reset (the frame now takes another path): the 0.5 point no longer
        // describes it. Without a slope the step is predicted per-pixel,
        // 8 x (0.42 / 0.4)^2 = 8.8 ms, above the recovery threshold: hold.
        var reset = settledBelowCeiling()
        reset.resetCostModel()
        #expect(reset.filteredGPUMs == nil)
        let held = run(&reset, from: 103 + 60 * Self.interval90, frames: 270, gpuMs: 8)
        #expect(abs(held - 0.4) < 0.0001)
        #expect(reset.filteredGPUMs == 8)
    }
}
