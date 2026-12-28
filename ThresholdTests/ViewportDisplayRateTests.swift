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

    @Test("The FPS readout leaves generated frames out on iPhone and iPad and counts them on the Mac; gaps count them",
          arguments: [false, true])
    func fpsCountsRenderedFrames(countsGenerated: Bool) {
        var tracker = FramePacingTracker()
        tracker.fpsCountsGeneratedFrames = countsGenerated
        for index in 0...240 {
            _ = tracker.recordPresentation(at: 1 + Double(index) / 120, generated: !index.isMultiple(of: 2))
        }
        let result = tracker.snapshot()
        #expect(abs(result.fps - (countsGenerated ? 120 : 60)) < 1)
        #expect(abs(result.frameGapP95Ms - 1000.0 / 120) < 0.1)
    }

    @Test("Frame interpolation starts on, keeps a saved choice, and stays out of tests and benchmarks")
    func interpolationStartsOn() {
        #expect(MetalFXModeSetting.frameInterpolationStartsOn(stored: nil, environment: [:]))
        #expect(!MetalFXModeSetting.frameInterpolationStartsOn(stored: false, environment: [:]))
        #expect(MetalFXModeSetting.frameInterpolationStartsOn(stored: true, environment: ["THRESHOLD_BENCHMARK": "1"]))
        #expect(!MetalFXModeSetting.frameInterpolationStartsOn(stored: nil, environment: ["XCTestConfigurationFilePath": "/x"]))
        #expect(!MetalFXModeSetting.frameInterpolationStartsOn(stored: nil, environment: ["THRESHOLD_BENCHMARK": "1"]))
    }

    #if os(macOS)
    @Test("The Mac's readout counts every frame on screen, as before iPhone and iPad got interpolation")
    func macCountsGeneratedFrames() {
        #expect(FramePacingTracker().fpsCountsGeneratedFrames)
    }
    #endif
}
