import Foundation
import Testing
@testable import Threshold

@Suite("Vision Pro Auto Upscaling")
struct AutoUpscaleControllerTests {
    private static let budget = 10.0

    /// Feeds one frame per 1/90 s from `start` for `seconds`, returning the shifts.
    /// `pressure`: the governor wants to shed for the whole run (it is
    /// restarted by each shift, as the governor's rebase does).
    private static func run(_ controller: inout AutoUpscaleController, from start: Double, seconds: Double,
                            quality: Float, gpuMs: Double?, pressure: Bool = false, ceiling: Float = 1,
                            manualStop: Float = 1, enabled: Bool = true) -> [AutoUpscaleLaw.Shift] {
        var shifts: [AutoUpscaleLaw.Shift] = []
        var t = start
        var pressureSince = start
        while t < start + seconds {
            if let shift = controller.update(enabled: enabled, manualStop: manualStop, quality: quality,
                                             ceiling: ceiling, pressureFor: pressure ? t - pressureSince : 0,
                                             gpuMs: gpuMs, budgetMs: budget, now: t) {
                pressureSince = t
                shifts.append(shift)
            }
            t += 1.0 / 90
        }
        return shifts
    }

    @Test("Off: no stop, so the renderer uses the stored setting")
    func offPassesThrough() {
        var controller = AutoUpscaleController()
        let shifts = Self.run(&controller, from: 1, seconds: 20, quality: 0.4, gpuMs: 30, pressure: true, enabled: false)
        #expect(shifts.isEmpty && controller.stop == nil)
    }

    @Test("Starts from the stored stop and waits a cooldown before the first shift")
    func startsFromManualStop() {
        var controller = AutoUpscaleController()
        let early = Self.run(&controller, from: 1, seconds: 1.9, quality: 1, gpuMs: 14, pressure: true, manualStop: 0.66)
        #expect(early.isEmpty)
        #expect(controller.stop == QualityConfig.visionUpscaleScale67)
    }

    @Test("Sustained shed pressure shifts down one stop and keeps Render Quality")
    func downshiftOnPressure() throws {
        var controller = AutoUpscaleController()
        let shifts = Self.run(&controller, from: 1, seconds: 2.5, quality: 1, gpuMs: 12, pressure: true)
        let shift = try #require(shifts.first)
        #expect(shifts.count == 1)
        #expect(shift.stop == QualityConfig.visionUpscaleScale75)
        #expect(shift.quality == 1)
    }

    @Test("Without shed pressure a low Render Quality does not shift down")
    func noPressureNoDownshift() {
        var controller = AutoUpscaleController()
        #expect(Self.run(&controller, from: 1, seconds: 20, quality: 0.4, gpuMs: 9).isEmpty)
    }

    @Test("Shifts are one stop at a time, at least a cooldown apart, and stop at the fastest")
    func cooldownAndBottom() {
        var controller = AutoUpscaleController()
        let shifts = Self.run(&controller, from: 1, seconds: 30, quality: 1, gpuMs: 20, pressure: true)
        #expect(shifts.map(\.stop) == Array(QualityConfig.visionUpscaleScaleOptions.dropFirst()))
        #expect(controller.stop == QualityConfig.visionUpscaleScale33)
        #expect(shifts.allSatisfy { $0.quality == 1 })
    }

    @Test("At the ceiling with headroom it shifts toward Off, without changing Render Quality")
    func upshiftWithHeadroom() throws {
        var controller = AutoUpscaleController()
        let shifts = Self.run(&controller, from: 1, seconds: 6, quality: 1, gpuMs: 3, manualStop: 0.5)
        let shift = try #require(shifts.first)
        #expect(shift.stop == QualityConfig.visionUpscaleScale67 && shift.quality == 1)
    }

    @Test("At the ceiling it holds when the sharper stop would not fit the budget, or without GPU timing")
    func upshiftNeedsMeasuredHeadroom() {
        var controller = AutoUpscaleController()
        // 0.5 → 0.67 costs 1.8x: 5 ms becomes 9 ms, over 0.85 of 10 ms.
        #expect(Self.run(&controller, from: 1, seconds: 20, quality: 1, gpuMs: 5, manualStop: 0.5).isEmpty)
        var blind = AutoUpscaleController()
        #expect(Self.run(&blind, from: 1, seconds: 20, quality: 1, gpuMs: nil, manualStop: 0.5).isEmpty)
    }

    @Test("Mid-range Render Quality is the dead band: no shift either way")
    func deadBand() {
        var controller = AutoUpscaleController()
        #expect(Self.run(&controller, from: 1, seconds: 30, quality: 0.8, gpuMs: 2, manualStop: 0.5).isEmpty)
    }

    @Test("A pause restarts the hold timers")
    func pauseRestartsTimers() {
        var controller = AutoUpscaleController()
        #expect(Self.run(&controller, from: 1, seconds: 6, quality: 0.9, gpuMs: 8, manualStop: 0.5).isEmpty)
        // 3.9 s at the ceiling, a 10 s pause, then 3.9 s: never 4 s in a row.
        #expect(Self.run(&controller, from: 7, seconds: 3.9, quality: 1, gpuMs: 2, manualStop: 0.5).isEmpty)
        #expect(Self.run(&controller, from: 21, seconds: 3.9, quality: 1, gpuMs: 2, manualStop: 0.5).isEmpty)
        #expect(controller.stop == QualityConfig.visionUpscaleScale50)
    }

    @Test("Turning it off forgets the gear; turning it back on starts from the stored stop")
    func reenableStartsOver() {
        var controller = AutoUpscaleController()
        _ = Self.run(&controller, from: 1, seconds: 3.5, quality: 1, gpuMs: 12, pressure: true)
        #expect(controller.stop == QualityConfig.visionUpscaleScale75)
        _ = controller.update(enabled: false, manualStop: 0.5, quality: 0.5, ceiling: 1, gpuMs: 12, budgetMs: 10, now: 9)
        #expect(controller.stop == nil)
        _ = controller.update(enabled: true, manualStop: 0.5, quality: 0.5, ceiling: 1, gpuMs: 12, budgetMs: 10, now: 9.1)
        #expect(controller.stop == QualityConfig.visionUpscaleScale50)
    }

    @Test("The governor continues from a rebased quality, clamped to its range")
    func governorRebase() {
        var governor = AdaptiveRenderQualityController()
        _ = governor.update(smoothedFPS: 90, ceiling: 1, sceneFloor: QualityConfig.visionMinRenderQuality,
                            now: 1, enabled: true, frameInterval: 1.0 / 90)
        #expect(governor.rebase(quality: 0.8, ceiling: 1, now: 2) == 0.8)
        #expect(governor.rebase(quality: 0.2, ceiling: 1, now: 2) == QualityConfig.visionAutoMinRenderQuality)
        #expect(governor.rebase(quality: 0.8, ceiling: 1, now: 2) == 0.8)
        let next = governor.update(smoothedFPS: 90, ceiling: 1, sceneFloor: QualityConfig.visionMinRenderQuality,
                                   now: 2.01, enabled: true, frameInterval: 1.0 / 90)
        #expect(next == 0.8)
        #expect(governor.filteredGPUMs == nil)
        #expect(governor.rebase(quality: 3, ceiling: 1, now: 3) == 1)
        #expect(governor.rebase(quality: .nan, ceiling: 0.9, now: 3) == 0.9)
    }

    @Test("Locked, the governor keeps Render Quality and reports the shed it wanted")
    func lockedGovernorReportsPressure() {
        var governor = AdaptiveRenderQualityController()
        var quality: Float = 1
        for frame in 0..<450 {
            let now = 100 + Double(frame) / 90
            governor.recordGPUFrame(ms: 40, renderQuality: quality, now: now)
            quality = governor.update(smoothedFPS: 45, ceiling: 1, sceneFloor: 0, now: now,
                                      enabled: true, frameInterval: 1.0 / 90, shedLocked: true)
        }
        #expect(quality == 1)
        #expect(governor.shedPressureDuration(now: 105) > 3)
        // Unlocked (lowest stop reached) it sheds, never below the 40% floor.
        for frame in 450..<2700 {
            let now = 100 + Double(frame) / 90
            governor.recordGPUFrame(ms: 40, renderQuality: quality, now: now)
            quality = governor.update(smoothedFPS: 45, ceiling: 1, sceneFloor: 0, now: now,
                                      enabled: true, frameInterval: 1.0 / 90, shedLocked: false)
        }
        #expect(quality == QualityConfig.visionAutoMinRenderQuality)
    }

    @Test("The setting defaults to off and round-trips")
    func setting() throws {
        #expect(QualityConfig().adaptiveUpscaleEnabled == false)
        var config = QualityConfig()
        config.adaptiveUpscaleEnabled = true
        let decoded = try JSONDecoder().decode(QualityConfig.self, from: JSONEncoder().encode(config))
        #expect(decoded.adaptiveUpscaleEnabled)
    }
}
