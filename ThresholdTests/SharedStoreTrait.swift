import Testing
@testable import Threshold

/// For suites that open the app's shared store or point it somewhere else.
/// Swift Testing runs suites side by side, and `StorageLocation.shared` is one
/// per process, so two such suites would swap the store under each other.
/// This runs them one at a time, each starting from the test host's own store.
struct SharedStoreTrait: SuiteTrait, TestScoping {
    let isRecursive = false

    func provideScope(for test: Test, testCase: Test.Case?,
                      performing function: @Sendable () async throws -> Void) async throws {
        await SharedStoreLock.shared.acquire()
        await MainActor.run { StorageLocation.shared.testRootOverride = nil }
        do {
            try await function()
        } catch {
            await SharedStoreLock.shared.release()
            throw error
        }
        await SharedStoreLock.shared.release()
    }
}

extension Trait where Self == SharedStoreTrait {
    static var usesSharedStore: Self { Self() }
}

private actor SharedStoreLock {
    static let shared = SharedStoreLock()
    private var isHeld = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func acquire() async {
        guard isHeld else {
            isHeld = true
            return
        }
        await withCheckedContinuation { waiting.append($0) }
    }

    func release() {
        if waiting.isEmpty { isHeld = false } else { waiting.removeFirst().resume() }
    }
}
