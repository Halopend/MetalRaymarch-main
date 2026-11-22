import Dispatch
import Metal
import Synchronization

/// Tracks actual free slots, not just a count followed by a rotating index.
/// CPU readbacks may finish out of order even when GPU commands are ordered.
final class FrameSlotPool: Sendable {
    private let available: DispatchSemaphore
    private let occupied: Mutex<[Bool]>

    init(count: Int) {
        precondition(count > 0)
        available = DispatchSemaphore(value: count)
        occupied = Mutex(Array(repeating: false, count: count))
    }

    func acquire(timeout: DispatchTime) -> Int? {
        guard available.wait(timeout: timeout) == .success else { return nil }
        return occupied.withLock { slots in
            let index = slots.firstIndex(of: false)!
            slots[index] = true
            return index
        }
    }

    func release(_ index: Int) {
        occupied.withLock { slots in
            precondition(slots[index], "Frame slot released twice")
            slots[index] = false
        }
        available.signal()
    }
}

extension MTLCommandBuffer {
    /// The frame slot belongs to its CPU readback as well as its GPU work.
    /// Release in this same callback, after copying any shared-buffer results.
    /// The callback must not await actor/UI work before returning the slot.
    func addFrameCompletionHandler(
        releasing slots: FrameSlotPool,
        slot: Int,
        readback: @escaping @Sendable (MTLCommandBuffer) -> Void = { _ in }
    ) {
        addCompletedHandler { command in
            defer { slots.release(slot) }
            readback(command)
        }
    }
}
