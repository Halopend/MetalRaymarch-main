import Foundation
@preconcurrency import Metal
import Testing
@testable import Threshold

@Suite("Custom shader compilation lifecycle", .timeLimit(.minutes(1)))
struct CustomShaderCompilerLifecycleTests {
    private actor CompileGate {
        var count = 0
        private var pending: [Int: CheckedContinuation<Void, Error>] = [:]

        func compile() async throws {
            count += 1
            let index = count
            try await withCheckedThrowingContinuation { pending[index] = $0 }
        }

        func waitForStart(_ index: Int) async {
            while pending[index] == nil { await Task.yield() }
        }

        func finish(_ index: Int, fail: Bool = false) {
            let continuation = pending.removeValue(forKey: index)
            if fail { continuation?.resume(throwing: CocoaError(.fileReadUnknown)) }
            else { continuation?.resume() }
        }
    }

    private func fixture() throws -> (MTLDevice, MTLLibrary) {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let library = try device.makeLibrary(source: "#include <metal_stdlib>\nusing namespace metal;\nkernel void testKernel() {}", options: nil)
        return (device, library)
    }

    @Test("Overlapping prewarm and activation requests reuse one compilation")
    func coalescesRequests() async throws {
        let (device, library) = try fixture()
        let gate = CompileGate()
        let compiler = CustomShaderCompiler(device: device) { _ in
            try await gate.compile()
            return library
        }
        let first = Task { try await compiler.library(forFractal: nil, spaceWarp: nil) }
        await gate.waitForStart(1)
        let second = Task { try await compiler.library(forFractal: nil, spaceWarp: nil) }
        while await compiler.statistics.coalescedRequests == 0 { await Task.yield() }
        first.cancel() // Browsing cancellation must not cancel activation's shared work.
        await gate.finish(1)
        _ = try await first.value
        _ = try await second.value
        _ = try await compiler.library(forFractal: nil, spaceWarp: nil)
        #expect(await gate.count == 1)
    }

    @Test("Eviction prevents an old completion from repopulating the library cache")
    func evictionDuringCompilation() async throws {
        for evictAll in [false, true] {
            let (device, library) = try fixture()
            let gate = CompileGate()
            let compiler = CustomShaderCompiler(device: device) { _ in
                try await gate.compile()
                return library
            }
            let old = Task { try await compiler.library(forFractal: nil, spaceWarp: nil) }
            await gate.waitForStart(1)
            if evictAll { await compiler.evictAll() }
            else { await compiler.evict(combinedHash: CustomShaderCompiler.combinedHash(fractal: nil, spaceWarp: nil)) }
            await gate.finish(1)
            _ = try await old.value
            let fresh = Task { try await compiler.library(forFractal: nil, spaceWarp: nil) }
            await gate.waitForStart(2)
            await gate.finish(2)
            _ = try await fresh.value
            _ = try await compiler.library(forFractal: nil, spaceWarp: nil)
            #expect(await gate.count == 2)
        }
    }

    @Test("A failed compilation releases its entry so a later request can retry")
    func failureCanRetry() async throws {
        let (device, library) = try fixture()
        let gate = CompileGate()
        let compiler = CustomShaderCompiler(device: device) { _ in
            try await gate.compile()
            return library
        }
        let first = Task { try await compiler.library(forFractal: nil, spaceWarp: nil) }
        await gate.waitForStart(1)
        await gate.finish(1, fail: true)
        do {
            _ = try await first.value
            Issue.record("Expected the controlled compile failure")
        } catch {}
        let retry = Task { try await compiler.library(forFractal: nil, spaceWarp: nil) }
        await gate.waitForStart(2)
        await gate.finish(2)
        _ = try await retry.value
        #expect(await gate.count == 2)
    }
}
