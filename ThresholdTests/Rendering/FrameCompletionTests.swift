import Dispatch
import Metal
import Testing
@testable import Threshold

@Suite("Frame resource ownership")
struct FrameCompletionTests {
    @Test("A later completed slot can be recycled without touching an older readback")
    func outOfOrderReadback() throws {
        let pool = FrameSlotPool(count: 2)
        let first = try #require(pool.acquire(timeout: .now()))
        let second = try #require(pool.acquire(timeout: .now()))
        #expect(first != second)
        pool.release(second)
        #expect(pool.acquire(timeout: .now()) == second)
        #expect(pool.acquire(timeout: .now()) == nil)
        pool.release(first)
        #expect(pool.acquire(timeout: .now()) == first)
        #expect(pool.acquire(timeout: .now()) == nil)
        pool.release(first)
        pool.release(second)
    }

    @Test("A completed GPU frame keeps its slot until CPU readback returns")
    func readbackOwnsSlot() throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let queue = try #require(device.makeCommandQueue())
        let command = try #require(queue.makeCommandBuffer())
        let available = FrameSlotPool(count: 1)
        let slot = try #require(available.acquire(timeout: .now()))
        let reading = DispatchSemaphore(value: 0)
        let finishReadback = DispatchSemaphore(value: 0)
        defer { finishReadback.signal() }
        command.addFrameCompletionHandler(releasing: available, slot: slot) { _ in
            reading.signal()
            _ = finishReadback.wait(timeout: .now() + 5)
        }
        command.commit()
        try #require(reading.wait(timeout: .now() + 5) == .success)
        #expect(available.acquire(timeout: .now()) == nil)
        finishReadback.signal()
        if let recycled = available.acquire(timeout: .now() + 5) {
            #expect(recycled == slot)
            #expect(available.acquire(timeout: .now()) == nil)
            available.release(recycled)
        } else {
            Issue.record("Frame slot was not returned after readback")
        }
    }

    @Test("Frames with no readback still release one slot")
    func noReadback() throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let command = try #require(device.makeCommandQueue()?.makeCommandBuffer())
        let available = FrameSlotPool(count: 1)
        let slot = try #require(available.acquire(timeout: .now()))
        command.addFrameCompletionHandler(releasing: available, slot: slot)
        command.commit()
        if let recycled = available.acquire(timeout: .now() + 5) {
            #expect(recycled == slot)
            #expect(available.acquire(timeout: .now()) == nil)
            available.release(recycled)
        } else {
            Issue.record("Frame slot was not returned after GPU completion")
        }
    }
}
