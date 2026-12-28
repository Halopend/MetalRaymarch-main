import Testing
@testable import Threshold

@Suite("iPhone and iPad frame rate")
struct ViewportDisplayRateTests {
    @Test("iPhone asks for more than 60 only while frames are generated")
    func preferred() {
        func rate(phone: Bool, covered: Bool = false, controls: Bool = false, interpolates: Bool = false) -> Int {
            ViewportFrameRate.preferred(isPhone: phone, isCovered: covered, prioritizesControls: controls,
                                        interpolates: interpolates)
        }
        #expect(rate(phone: true) == 60)
        #expect(rate(phone: true, interpolates: true) == 120)
        #expect(rate(phone: true, covered: true, interpolates: true) == 10)
        #expect(rate(phone: false) == 120)
        #expect(rate(phone: false, controls: true) == 60)
    }

    @Test("Pairs are paced on the rate the screen can reach")
    func reachable() {
        #expect(ViewportFrameRate.reachable(panelMaximum: 120, preferred: 120, lowPower: false, hot: false) == 120)
        #expect(ViewportFrameRate.reachable(panelMaximum: 60, preferred: 120, lowPower: false, hot: false) == 60)
        #expect(ViewportFrameRate.reachable(panelMaximum: 120, preferred: 120, lowPower: true, hot: false) == 60)
        #expect(ViewportFrameRate.reachable(panelMaximum: 120, preferred: 120, lowPower: false, hot: true) == 60)
    }

    @Test("The FPS readout leaves generated frames out; gaps count them")
    func fpsCountsRenderedFrames() {
        var tracker = FramePacingTracker()
        for index in 0...240 {
            _ = tracker.recordPresentation(at: 1 + Double(index) / 120, generated: !index.isMultiple(of: 2))
        }
        let result = tracker.snapshot()
        #expect(abs(result.fps - 60) < 1)
        #expect(abs(result.frameGapP95Ms - 1000.0 / 120) < 0.1)
    }
}
