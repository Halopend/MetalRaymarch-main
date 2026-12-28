import Testing
@testable import Threshold

@Suite("Frame interpolation governor")
struct FrameInterpolationGovernorTests {
    // M1 Pro at 3024x1964, 120 Hz: the reprojection passes and the copies cost about 2 ms.
    private let cost = 2.0
    // MTLFXFrameInterpolator cost this much there.
    private let metalFXCost = 16.0
    private let refresh = 1000.0 / 120.0

    private func settle(_ governor: inout FrameInterpolationGovernor, sceneMs: Double,
                        from start: Double = 0, seconds: Double = 3) -> FrameInterpolationStatus {
        var status = FrameInterpolationStatus.off
        var time = start
        while time < start + seconds {
            status = governor.update(sceneMs: sceneMs, interpolationMs: cost, refreshMs: refresh, now: time)
            time += 1.0 / 60.0
        }
        return status
    }

    @Test("A pair spans the whole refreshes that cover its GPU time, at least one for each frame")
    func pairLength() {
        #expect(FrameInterpolationGovernor.pairRefreshes(sceneMs: 8.2, interpolationMs: cost, refreshMs: refresh) == 2)
        #expect(FrameInterpolationGovernor.pairRefreshes(sceneMs: 13.8, interpolationMs: cost, refreshMs: refresh) == 3)
        // Three refreshes are one for the generated frame and two for the rendered one.
        #expect(FrameInterpolationGovernor.holds(pairRefreshes: 3) == (1, 2))
        #expect(FrameInterpolationGovernor.holds(pairRefreshes: 4) == (2, 2))
        #expect(FrameInterpolationGovernor.holds(pairRefreshes: 2) == (1, 1))
        #expect(FrameInterpolationGovernor.generatedLead(pairRefreshes: 2) == 0.5)
        #expect(FrameInterpolationGovernor.generatedLead(pairRefreshes: 3) == 1.0 / 3.0)
        #expect(FrameInterpolationGovernor.generatedLead(pairRefreshes: 5) == 2.0 / 5.0)
        #expect(FrameInterpolationGovernor.pairRefreshes(sceneMs: 8.2, interpolationMs: metalFXCost, refreshMs: refresh) == 4)
        #expect(FrameInterpolationGovernor.pairRefreshes(sceneMs: 44, interpolationMs: metalFXCost, refreshMs: refresh) == 8)
        #expect(FrameInterpolationGovernor.pairRefreshes(sceneMs: 0, interpolationMs: 0, refreshMs: refresh) == 2)
    }

    @Test("A scene that renders at 120 a second shows fewer frames interpolated, so it stands down")
    func lightSceneStandsDown() {
        // 60 rendered and 60 generated do not beat 120 rendered; with MetalFX's
        // cost it was 56 shown against 113-120.
        #expect(FrameInterpolationGovernor.gain(sceneMs: 8.2, interpolationMs: metalFXCost, refreshMs: refresh) < 0.5)
        #expect(FrameInterpolationGovernor.gain(sceneMs: 8.2, interpolationMs: cost, refreshMs: refresh) < 1)
        var governor = FrameInterpolationGovernor()
        #expect(settle(&governor, sceneMs: 8.2) == .gainsTooLittle)
        #expect(!governor.engaged)
    }

    @Test("A heavy scene gains, so it engages at once: the dwell is for changing a decision")
    func heavySceneEngages() {
        #expect(FrameInterpolationGovernor.gain(sceneMs: 44, interpolationMs: cost, refreshMs: refresh) > 1.2)
        var governor = FrameInterpolationGovernor()
        #expect(governor.update(sceneMs: 44, interpolationMs: cost, refreshMs: refresh, now: 0) == .active)
        #expect(settle(&governor, sceneMs: 44) == .active)
        #expect(governor.pairRefreshes == 6)
    }

    @Test("An engaged scene that turns light stands down after the dwell, not before")
    func engagedStandsDown() {
        var governor = FrameInterpolationGovernor()
        #expect(governor.update(sceneMs: 44, interpolationMs: cost, refreshMs: refresh, now: 0) == .active)
        #expect(governor.update(sceneMs: 8.2, interpolationMs: cost, refreshMs: refresh, now: 1) == .active)
        #expect(governor.update(sceneMs: 8.2, interpolationMs: cost, refreshMs: refresh, now: 1.9) == .active)
        #expect(governor.update(sceneMs: 8.2, interpolationMs: cost, refreshMs: refresh, now: 2.1) == .gainsTooLittle)
        // And back, again only after the dwell.
        #expect(governor.update(sceneMs: 44, interpolationMs: cost, refreshMs: refresh, now: 3) == .gainsTooLittle)
        #expect(governor.update(sceneMs: 44, interpolationMs: cost, refreshMs: refresh, now: 4.1) == .active)
    }

    @Test("Just under a pair-length step it does not engage: a little more scene time would undo it")
    func stepMargin() {
        // 13.5 ms + 2 ms fits 2 refreshes (gain 1.38); 14 ms needs 3 (gain 0.95).
        #expect(FrameInterpolationGovernor.gain(sceneMs: 13.5, interpolationMs: cost, refreshMs: refresh) > 1.2)
        #expect(FrameInterpolationGovernor.gain(sceneMs: 14, interpolationMs: cost, refreshMs: refresh) < 1.05)
        var governor = FrameInterpolationGovernor()
        #expect(governor.update(sceneMs: 13.5, interpolationMs: cost, refreshMs: refresh, now: 0) == .gainsTooLittle)
        // With room under the step it does engage.
        var roomy = FrameInterpolationGovernor()
        #expect(roomy.update(sceneMs: 12.2, interpolationMs: cost, refreshMs: refresh, now: 0) == .active)
    }

    @Test("Frames shown alone after cuts earn no credit: with every other frame a cut it stands down")
    func cutsLowerTheGain() {
        let full = FrameInterpolationGovernor.gain(sceneMs: 44, interpolationMs: cost, refreshMs: refresh)
        let none = FrameInterpolationGovernor.gain(sceneMs: 44, interpolationMs: cost, refreshMs: refresh, pairShare: 0)
        #expect(abs(none - full / (1 + FrameInterpolationGovernor.generatedFrameWorth)) < 1e-9)
        var governor = FrameInterpolationGovernor()
        #expect(governor.update(sceneMs: 44, interpolationMs: cost, refreshMs: refresh, pairShare: 0.3, now: 0) == .gainsTooLittle)
    }

    @Test("A scene that measures slower while interpolating is still judged by its time without")
    func engagedSceneTimeIsDividedOut() {
        // 10.5 ms plain reads 13.6 ms engaged (measured). Judged on 13.6 the
        // gain would read 1.39 and it would stay engaged on a scene it does not help.
        var governor = FrameInterpolationGovernor()
        #expect(governor.update(sceneMs: 12.2, interpolationMs: cost, refreshMs: refresh, now: 0) == .active)
        var status = FrameInterpolationStatus.off
        var time = 0.0
        while time < 4 {
            time += 1.0 / 60.0
            status = governor.update(sceneMs: 12.2 * 1.3, interpolationMs: cost, refreshMs: refresh, now: time)
        }
        #expect(abs(governor.engagedRatio - 1.3) < 1e-9)
        // 12.2 ms plain over a 25 ms pair (15.9 + 2 + 1 ms needs three refreshes): gain 0.83.
        #expect(status == .gainsTooLittle)
    }

    @Test("At 60 Hz the same rule holds on its longer refresh")
    func sixtyHertz() {
        let slow = 1000.0 / 60.0
        #expect(FrameInterpolationGovernor.pairRefreshes(sceneMs: 25.5, interpolationMs: 6.5, refreshMs: slow) == 2)
        #expect(abs(FrameInterpolationGovernor.gain(sceneMs: 25.5, interpolationMs: 6.5, refreshMs: slow) - 1.30) < 0.01)
        #expect(FrameInterpolationGovernor.gain(sceneMs: 26.5, interpolationMs: 6.5, refreshMs: slow) < 1)
    }

    @Test("Near break-even it keeps the state it is in")
    func hysteresis() {
        // 11 ms: a 16.7 ms pair, gain 1.12, between the stand-down and engage thresholds.
        var governor = FrameInterpolationGovernor()
        #expect(settle(&governor, sceneMs: 11) == .gainsTooLittle)
        #expect(settle(&governor, sceneMs: 44, from: 3) == .active)
        #expect(settle(&governor, sceneMs: 11, from: 6) == .active)
    }

    @Test("A pair too long to fill in is not interpolated; unmeasured time decides nothing")
    func slideshowAndUnmeasured() {
        var governor = FrameInterpolationGovernor()
        #expect(settle(&governor, sceneMs: 300) == .tooSlow)
        // 219 ms of scene plus the 2 ms of interpolation is past the limit too.
        var near = FrameInterpolationGovernor()
        #expect(settle(&near, sceneMs: 219) == .tooSlow)
        var fresh = FrameInterpolationGovernor()
        #expect(settle(&fresh, sceneMs: 0) == .standby)
        #expect(!fresh.engaged)
    }

    @Test("Where frames come no faster than 60 a second without it, a quick scene gains on a 120 Hz screen only")
    func plainFrameFloor() {
        let floor = 1000.0 / 60
        func gain(refreshMs: Double, floorMs: Double) -> Double {
            FrameInterpolationGovernor.gain(sceneMs: 7, interpolationMs: 2, refreshMs: refreshMs, plainFrameFloorMs: floorMs)
        }
        #expect(gain(refreshMs: 1000.0 / 120, floorMs: 0) < 1)
        #expect(gain(refreshMs: 1000.0 / 120, floorMs: floor) > FrameInterpolationGovernor.engageGain)
        #expect(gain(refreshMs: floor, floorMs: floor) < 1)
    }

    @Test("Only the states with a reason show a note")
    func notes() {
        for status in [FrameInterpolationStatus.off, .active, .standby] { #expect(status.note == nil) }
        for status in [FrameInterpolationStatus.needsTemporal, .convolution, .gainsTooLittle, .tooSlow, .filterLayers, .unavailable, .lowMemory] {
            #expect(status.note != nil)
        }
    }
}
