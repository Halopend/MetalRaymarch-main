import Foundation
import Testing
@testable import Threshold

@Suite("Shader compilation during headset interaction")
struct ShaderCompilationGateTests {
    @Test("A fresh gesture sample restarts the quiet period")
    func gestureSamples() {
        var state = ShaderCompilationGate.State()
        #expect(!state.isInteracting(at: 0))
        #expect(!state.hasRecentInput(at: 0))
        state.record(at: 1)
        state.record(at: 2.5)
        #expect(state.isInteracting(at: 3))
        #expect(!state.isInteracting(at: 4.5))
        #expect(state.hasRecentInput(at: 22.49))
        #expect(!state.hasRecentInput(at: 22.5))
    }

    @Test("Stationary input continues to block through overlapping window releases")
    func overlappingInput() {
        let first = NSObject()
        let second = NSObject()
        var state = ShaderCompilationGate.State()
        state.setHeld(true, by: ObjectIdentifier(first), at: 1)
        state.setHeld(true, by: ObjectIdentifier(second), at: 2)
        state.setHeld(false, by: ObjectIdentifier(first), at: 3)
        #expect(state.isInteracting(at: 60))
        #expect(state.hasRecentInput(at: 60))
        state.setHeld(false, by: ObjectIdentifier(second), at: 60)
        #expect(state.isInteracting(at: 61))
        // UIKit reset can follow cancellation. Releasing twice must be harmless.
        state.setHeld(false, by: ObjectIdentifier(second), at: 61)
        #expect(!state.isInteracting(at: 62))
        #expect(state.hasRecentInput(at: 79.99))
        #expect(!state.hasRecentInput(at: 80))
    }

    #if !os(visionOS)
    @Test("Non-headset compilers continue to accept work during input")
    func otherPlatforms() async throws {
        ShaderCompilationGate.recordInteraction()
        #expect(!ShaderCompilationGate.isInteracting)
        #expect(!ShaderCompilationGate.hasRecentInput)
        #expect(ShaderCompilationGate.canCompile)
        try ShaderCompilationGate.checkAdmission()
        try await ShaderCompilationGate.waitUntilIdle()
    }
    #endif
}
