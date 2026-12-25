import Testing
@testable import Threshold

@Suite("Frame interpolation on iPhone, iPad and Vision Pro")
struct FrameInterpolationSupportTests {
    private func rate(panel: Int = 120, preferred: Int = 120, phone: Bool = false,
                      key: Bool = false, lowPower: Bool = false, hot: Bool = false) -> Int {
        FrameInterpolationSupport.displayRate(panelMaximum: panel, preferred: preferred, isPhone: phone,
                                              phoneAllowsHighRate: key, lowPower: lowPower, hot: hot)
    }

    @Test("The pacing rate is the slowest of the caps the system applies")
    func displayRate() {
        #expect(rate() == 120)
        #expect(rate(panel: 60) == 60)
        // iPad with a control panel open asks for 60.
        #expect(rate(preferred: 60) == 60)
        #expect(rate(phone: true) == 60)
        #expect(rate(phone: true, key: true) == 120)
        #expect(rate(lowPower: true) == 60)
        #expect(rate(hot: true) == 60)
        // The covered viewport asks for 10; nothing divides by zero.
        #expect(rate(preferred: 10) == 10)
        #expect(rate(panel: 0, preferred: 0) == 1)
    }

    @Test("Memory: the textures must fit and leave the reserve free")
    func memory() {
        // iPhone, 1206x2622 at half-float colour: about 72 MB of images.
        let needed = FrameInterpolationSupport.requiredBytes(displayWidth: 1206, displayHeight: 2622, bytesPerPixel: 8,
                                                             renderWidth: 603, renderHeight: 1311)
        #expect(needed == 3 * 1206 * 2622 * 8 + 603 * 1311 * 4)
        let limit = needed + FrameInterpolationSupport.memoryReserveBytes
        #expect(FrameInterpolationSupport.memoryAllows(availableBytes: limit, requiredBytes: needed))
        #expect(!FrameInterpolationSupport.memoryAllows(availableBytes: limit - 1, requiredBytes: needed))
    }

    @Test("A cut is a pause or a reset, read from whichever path drew the frame")
    func cuts() {
        func cut(_ interval: Double, temporal: Bool, reset: Bool, requested: Bool) -> Bool {
            FrameInterpolationSupport.isCut(interval: interval, onTemporalPath: temporal,
                                            temporalReset: reset, resetRequested: requested)
        }
        #expect(!cut(0.03, temporal: false, reset: false, requested: false))
        #expect(cut(0.3, temporal: false, reset: false, requested: false))
        #expect(cut(0.03, temporal: false, reset: false, requested: true))
        // The temporal upscaler's flag is stale on the spatial path.
        #expect(!cut(0.03, temporal: false, reset: true, requested: false))
        #expect(cut(0.03, temporal: true, reset: true, requested: false))
    }

    @Test("Vision Pro halves its rate only when a scene stays over budget, and returns only well under it")
    func stereoCadence() {
        let refresh = 1.0 / 90.0
        var cadence = StereoFrameCadence()
        #expect(cadence.update(gpuMs: 8, refreshInterval: refresh, now: 0) == 0)
        // One slow moment is not a slow scene.
        #expect(cadence.update(gpuMs: 15, refreshInterval: refresh, now: 1) == 0)
        #expect(cadence.update(gpuMs: 8, refreshInterval: refresh, now: 1.5) == 0)
        #expect(cadence.update(gpuMs: 15, refreshInterval: refresh, now: 2) == 0)
        #expect(cadence.update(gpuMs: 15, refreshInterval: refresh, now: 2.9) == 0)
        #expect(cadence.update(gpuMs: 15, refreshInterval: refresh, now: 3) == 1)
        // 9.5 ms is 86% of a refresh: it stays, however long it lasts.
        #expect(cadence.update(gpuMs: 9.5, refreshInterval: refresh, now: 10) == 1)
        #expect(cadence.update(gpuMs: 8, refreshInterval: refresh, now: 11) == 1)
        #expect(cadence.update(gpuMs: 8, refreshInterval: refresh, now: 13) == 0)
        // Unmeasured keeps the rhythm.
        #expect(cadence.update(gpuMs: nil, refreshInterval: refresh, now: 20) == 0)
        #expect(cadence.update(gpuMs: 30, refreshInterval: nil, now: 30) == 0)
    }
}
