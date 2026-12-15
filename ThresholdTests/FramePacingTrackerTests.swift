import Testing
@testable import Threshold

@Suite("Presented-frame pacing")
struct FramePacingTrackerTests {
    @Test("Missing presentation timestamps use render cadence without inventing display gaps")
    func missingPresentations() {
        var tracker = FramePacingTracker()
        for index in 0...60 {
            tracker.recordRenderCompletion(at: 1 + Double(index) / 60)
            _ = tracker.recordPresentation(at: 0)
        }
        let result = tracker.snapshot(at: 2)
        #expect(result.fpsIsRenderRate)
        #expect(abs(result.fps - 60) < 0.01)
        #expect(result.sampleCount == 0)
        #expect(result.frameGapP99Ms == 0)
        #expect(result.hitchCount == 0)
        #expect(tracker.snapshot(at: 5).fps == 0)
        tracker.recordRenderCompletion(at: 5)
        #expect(tracker.snapshot().fps == 0)
    }

    @Test("Display timing wins over faster renders, expires when frozen and recovers")
    func alternatingSources() {
        var tracker = FramePacingTracker()
        for index in 0...60 {
            let time = 1 + Double(index) / 60
            tracker.recordRenderCompletion(at: time)
            if index.isMultiple(of: 2) { _ = tracker.recordPresentation(at: time) }
        }
        _ = tracker.recordPresentation(at: 1.5)
        _ = tracker.recordPresentation(at: 0)
        #expect(!tracker.snapshot(at: 2.1).fpsIsRenderRate)
        #expect(abs(tracker.snapshot().fps - 30) < 0.01)
        for index in 1...72 {
            tracker.recordRenderCompletion(at: 2 + Double(index) / 60)
            _ = tracker.recordPresentation(at: 2)
        }
        #expect(tracker.snapshot().fpsIsRenderRate)
        #expect(abs(tracker.snapshot().fps - 60) < 0.01)
        #expect(tracker.snapshot().sampleCount == 30)
        for index in 0...24 { _ = tracker.recordPresentation(at: 3.2 + Double(index) / 24) }
        #expect(!tracker.snapshot().fpsIsRenderRate)
        #expect(abs(tracker.snapshot().fps - 24) < 0.01)
    }

    @Test("FPS follows a slowdown and recovery within one second while percentiles keep their history")
    func responsiveRate() {
        var tracker = FramePacingTracker()
        for index in 0...240 { _ = tracker.recordPresentation(at: 1 + Double(index) / 120) }
        for index in 1...10 { _ = tracker.recordPresentation(at: 3 + Double(index) / 10) }
        #expect(abs(tracker.snapshot().fps - 10) < 0.01)
        for index in 1...120 { _ = tracker.recordPresentation(at: 4 + Double(index) / 120) }
        #expect(abs(tracker.snapshot().fps - 120) < 0.01)
        #expect(tracker.snapshot().sampleCount == 240)
        #expect(tracker.snapshot().frameGapP99Ms > 99)
    }

    @Test("FPS and percentiles use actual presentation gaps")
    func presentationStatistics() {
        var tracker = FramePacingTracker()
        _ = tracker.recordPresentation(at: 1.0)
        for index in 1...120 {
            _ = tracker.recordPresentation(at: 1.0 + Double(index) / 120.0)
        }

        let snapshot = tracker.snapshot()
        #expect(abs(snapshot.fps - 120) < 0.01)
        #expect(abs(snapshot.frameGapP95Ms - (1_000.0 / 120.0)) < 0.01)
        #expect(snapshot.hitchCount == 0)
        #expect(snapshot.sampleCount == 120)
    }

    @Test("A long presented-frame gap is counted as a hitch")
    func hitchDetection() {
        var tracker = FramePacingTracker()
        _ = tracker.recordPresentation(at: 1.0)
        for index in 1...30 {
            _ = tracker.recordPresentation(at: 1.0 + Double(index) / 60.0)
        }
        let event = tracker.recordPresentation(at: 1.75)

        let snapshot = tracker.snapshot()
        #expect(snapshot.hitchCount == 1)
        #expect(snapshot.frameGapP99Ms > 100)
        #expect(snapshot.maximumFrameGapMs >= 250)
        #expect(event.didRecordHitch)
        #expect(event.lastFrameGapMs >= 250)
        #expect(!snapshot.didRecordHitch)
    }

    @Test("Wake-sized gaps reset the rolling window without inflating every percentile")
    func wakeGapReset() {
        var tracker = FramePacingTracker()
        _ = tracker.recordPresentation(at: 1.0)
        _ = tracker.recordPresentation(at: 1.0 + 1.0 / 60.0)
        let snapshot = tracker.recordPresentation(at: 5.0)

        #expect(snapshot.hitchCount == 1)
        #expect(snapshot.sampleCount == 0)
        #expect(snapshot.maximumFrameGapMs > 3_000)
    }
}
