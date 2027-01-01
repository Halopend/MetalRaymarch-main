import Testing
@testable import Threshold

@Suite("Vision Pro frame cadence")
struct StereoFrameCadenceTests {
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
