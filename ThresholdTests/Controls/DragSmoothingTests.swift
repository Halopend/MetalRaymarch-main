import Foundation
import Testing
@testable import Threshold

@Suite("Drag smoothing")
@MainActor
struct DragSmoothingTests {
    private final class Record {
        var writes: [Double] = []
        var finishes = 0
    }

    private func smoother(_ record: Record, from current: Double = 0, to target: Double = 1) -> DragSmoother {
        let smoother = DragSmoother(clock: nil)
        smoother.setTarget(target, from: current, span: 1) { record.writes.append($0) }
        return smoother
    }

    @Test("The spring takes the same path at any frame rate")
    func frameRateIndependent() {
        var coarse = DampedSpring(value: 0)
        var fine = DampedSpring(value: 0)
        coarse.step(toward: 1, smoothTime: 0.1, dt: 1.0 / 30)
        for _ in 0..<4 { fine.step(toward: 1, smoothTime: 0.1, dt: 1.0 / 120) }
        #expect(abs(coarse.value - fine.value) < 1e-9)
        #expect(abs(coarse.velocity - fine.velocity) < 1e-9)
    }

    @Test("A step is approached steadily and never passed")
    func monotonicWithoutOvershoot() {
        var spring = DampedSpring(value: 0)
        var last = 0.0
        for _ in 0..<240 {
            spring.step(toward: 1, smoothTime: 0.1, dt: 1.0 / 120)
            #expect(spring.value >= last)
            #expect(spring.value <= 1)
            last = spring.value
        }
        #expect(abs(spring.value - 1) < 1e-6)
    }

    @Test("Most of a step is covered within three smoothing times")
    func responsiveness() {
        var spring = DampedSpring(value: 0)
        for _ in 0..<36 { spring.step(toward: 1, smoothTime: 0.1, dt: 1.0 / 120) }
        #expect(spring.value > 0.98)
    }

    @Test("A target that reverses is not passed")
    func reversalDoesNotOvershoot() {
        var spring = DampedSpring(value: 0)
        for _ in 0..<6 { spring.step(toward: 1, smoothTime: 0.1, dt: 1.0 / 120) }
        #expect(spring.velocity > 0)
        // The value is still heading up fast when the target lands just
        // ahead of it: momentum alone would carry it past.
        var ahead = spring
        let near = ahead.value + 0.001
        ahead.step(toward: near, smoothTime: 0.1, dt: 1.0 / 120)
        #expect(ahead.value == near && ahead.velocity == 0)
        for _ in 0..<120 {
            ahead.step(toward: near, smoothTime: 0.1, dt: 1.0 / 120)
            #expect(ahead.value <= near)
        }
        // A target that drops just below it is returned to, not passed.
        let target = spring.value - 0.001
        for _ in 0..<120 {
            spring.step(toward: target, smoothTime: 0.1, dt: 1.0 / 120)
            #expect(spring.value >= target)
        }
    }

    @Test("A broken value or time lands on the target")
    func degenerateInput() {
        var spring = DampedSpring(value: .nan)
        spring.step(toward: 2, smoothTime: 0.1, dt: 1.0 / 60)
        #expect(spring.value == 2)
        spring = DampedSpring(value: 0)
        spring.step(toward: 2, smoothTime: 0, dt: 1.0 / 60)
        #expect(spring.value == 2 && spring.velocity == 0)
    }

    @Test("The value eases, then lands exactly on the target")
    func settlesExactly() {
        let record = Record()
        let smoother = smoother(record, to: 0.3)
        #expect(smoother.target == 0.3)
        smoother.advance(by: 1.0 / 60)
        #expect(record.writes.count == 1)
        #expect(record.writes[0] > 0 && record.writes[0] < 0.3)
        for _ in 0..<240 where smoother.target != nil { smoother.advance(by: 1.0 / 60) }
        #expect(smoother.target == nil)
        #expect(record.writes.last == 0.3)
        // Nothing is written once it has landed.
        let count = record.writes.count
        smoother.advance(by: 1.0 / 60)
        #expect(record.writes.count == count)
    }

    @Test("A held drag keeps easing however long it takes")
    func heldDragIsNotCutShort() {
        let record = Record()
        let smoother = DragSmoother(clock: nil)
        // A span this small never counts as arrived by closeness alone.
        smoother.setTarget(1, from: 0, span: 1e-12) { record.writes.append($0) }
        for _ in 0..<60 { smoother.advance(by: 1.0 / 60) }
        #expect(smoother.target == 1)
        #expect(!smoother.isReleased)
        #expect((record.writes.last ?? 1) < 1)
    }

    @Test("One long stall after release still ends the edit")
    func stallAfterReleaseFinishes() {
        let record = Record()
        let smoother = smoother(record)
        smoother.release { record.finishes += 1 }
        smoother.advance(by: 5)
        #expect(record.finishes == 1)
        #expect(record.writes.last == 1)
    }

    @Test("Release finishes once, after the target is written")
    func releaseFinishesOnce() {
        let record = Record()
        let smoother = smoother(record)
        smoother.advance(by: 1.0 / 60)
        var valueAtFinish: Double?
        smoother.release {
            record.finishes += 1
            valueAtFinish = record.writes.last
        }
        #expect(record.finishes == 0)
        #expect(smoother.isReleased)
        var elapsed = 0.0
        while smoother.target != nil, elapsed < 2 {
            smoother.advance(by: 1.0 / 60)
            elapsed += 1.0 / 60
        }
        #expect(record.finishes == 1)
        #expect(valueAtFinish == 1)
        #expect(elapsed <= DragSmoother.releaseLimit + 1.0 / 60 + 1e-9)
        smoother.advance(by: 1.0 / 60)
        smoother.settle()
        #expect(record.finishes == 1)
    }

    @Test("A far target is closed at the release limit")
    func releaseLimitCapsTheTail() {
        let record = Record()
        let smoother = DragSmoother(clock: nil)
        // A span this small never counts as arrived by closeness alone.
        smoother.setTarget(1, from: 0, span: 1e-12) { record.writes.append($0) }
        smoother.release { record.finishes += 1 }
        var elapsed = 0.0
        while smoother.target != nil, elapsed < 2 {
            smoother.advance(by: 1.0 / 120)
            elapsed += 1.0 / 120
        }
        #expect(record.finishes == 1)
        #expect(record.writes.last == 1)
        #expect(abs(elapsed - DragSmoother.releaseLimit) < 0.02)
    }

    @Test("Picking the control up again keeps the edit open")
    func resumeSuppressesFinish() {
        let record = Record()
        let smoother = smoother(record)
        smoother.release { record.finishes += 1 }
        smoother.resume()
        #expect(!smoother.isReleased)
        for _ in 0..<240 { smoother.advance(by: 1.0 / 60) }
        #expect(record.finishes == 0)
        #expect(record.writes.last == 1)
    }

    @Test("A new target after release keeps the edit open and eases from where the value is")
    func retargetAfterRelease() {
        let record = Record()
        let smoother = smoother(record)
        smoother.advance(by: 1.0 / 60)
        let reached = record.writes[0]
        smoother.release { record.finishes += 1 }
        // `from` is ignored mid-flight: the spring carries on from its own value.
        smoother.setTarget(0.5, from: 99, span: 1) { record.writes.append($0) }
        smoother.advance(by: 1.0 / 60)
        #expect(record.finishes == 0)
        #expect(record.writes[1] > reached && record.writes[1] < 0.5)
    }

    @Test("Settle writes the target; cancel writes nothing; both finish")
    func settleAndCancel() {
        let settled = Record()
        let first = smoother(settled, to: 0.7)
        first.release { settled.finishes += 1 }
        first.settle()
        #expect(settled.writes == [0.7])
        #expect(settled.finishes == 1)
        #expect(first.target == nil)

        let cancelled = Record()
        let second = smoother(cancelled, to: 0.7)
        second.release { cancelled.finishes += 1 }
        second.cancel()
        #expect(cancelled.writes.isEmpty)
        #expect(cancelled.finishes == 1)
        #expect(second.target == nil)
    }

    @Test("Release with nothing in flight finishes at once")
    func idleRelease() {
        let smoother = DragSmoother(clock: nil)
        var finishes = 0
        smoother.release { finishes += 1 }
        #expect(finishes == 1)
        #expect(!smoother.isReleased)
    }

    @Test("A stalled frame moves the value no further than a tenth of a second would")
    func stalledFrameIsClamped() {
        let stalled = Record(), expected = Record()
        smoother(stalled).advance(by: 5)
        smoother(expected).advance(by: 0.1)
        #expect(stalled.writes == expected.writes)
    }

    @Test("A target that is not a number is ignored")
    func nonFiniteTarget() {
        let smoother = DragSmoother(clock: nil)
        smoother.setTarget(.nan, from: 0, span: 1) { _ in }
        #expect(smoother.target == nil)
    }
}
