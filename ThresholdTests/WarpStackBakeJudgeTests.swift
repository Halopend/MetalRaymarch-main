import Foundation
import Testing
@testable import Threshold

@Suite("Transform stack bake judge")
struct WarpStackBakeJudgeTests {
    /// Runs a trial: each frame draws what the judge picks and reports `cost(variant)`.
    private static func trial(_ judge: inout WarpStackBakeJudge, key: String = "K", frames: Int = 200,
                              cost: (WarpStackBakeJudge.Variant, Int) -> Double) -> WarpStackBakeJudge.Variant? {
        for frame in 0..<frames {
            let variant = judge.variantToDraw(for: key, fullReady: true, unbakedReady: true)
            if let decided = judge.record(key: key, variant: variant, gpuMs: cost(variant, frame)) { return decided }
        }
        return judge.decision(for: key)
    }

    @Test("Keeps the unbaked stack when it is clearly faster")
    func picksUnbakedWhenFaster() {
        var judge = WarpStackBakeJudge()
        #expect(Self.trial(&judge) { variant, _ in variant == .full ? 19.5 : 10.4 } == .unbakedStack)
        #expect(judge.variantToDraw(for: "K", fullReady: true, unbakedReady: true) == .unbakedStack)
    }

    @Test("Keeps the full bake when it is faster, or within the margin")
    func picksFullOtherwise() {
        var faster = WarpStackBakeJudge()
        #expect(Self.trial(&faster) { variant, _ in variant == .full ? 7.4 : 15.9 } == .full)
        var tie = WarpStackBakeJudge()
        #expect(Self.trial(&tie) { variant, _ in variant == .full ? 10.0 : 9.7 } == .full)
    }

    @Test("Alternating frames cancel a steady drift in scene cost")
    func driftDoesNotBias() {
        var judge = WarpStackBakeJudge()
        // Cost climbs 0.5 ms a frame (camera flying into detail); the variants are equal.
        #expect(Self.trial(&judge) { _, frame in 10 + 0.5 * Double(frame) } == .full)
    }

    @Test("Draws whichever pipeline is ready until both are, and samples nothing then")
    func untilBothReady() {
        var judge = WarpStackBakeJudge()
        #expect(judge.variantToDraw(for: "K", fullReady: false, unbakedReady: false) == .full)
        #expect(judge.variantToDraw(for: "K", fullReady: false, unbakedReady: true) == .unbakedStack)
        #expect(judge.variantToDraw(for: "K", fullReady: true, unbakedReady: false) == .full)
        for _ in 0..<100 { judge.record(key: "K", variant: .unbakedStack, gpuMs: 1) }
        #expect(judge.decision(for: "K") == nil)
    }

    @Test("Each structural pipeline gets its own decision; invalid samples are ignored")
    func perKey() {
        var judge = WarpStackBakeJudge()
        #expect(Self.trial(&judge, key: "A") { variant, _ in variant == .full ? 20 : 10 } == .unbakedStack)
        #expect(judge.decision(for: "B") == nil)
        #expect(Self.trial(&judge, key: "B", frames: 200) { variant, _ in variant == .full ? (.nan) : 10 } == nil)
        #expect(Self.trial(&judge, key: "B") { variant, _ in variant == .full ? 5 : 10 } == .full)
        #expect(judge.decision(for: "A") == .unbakedStack)
    }

    @Test("A plan's unbaked-stack twin drops exactly the stack words")
    func leavingStackUnbaked() throws {
        var tracker = ShaderParameterBakeTracker(settleTime: 0, rebuildInterval: 0)
        let count = MemoryLayout<Uniforms>.stride / 4
        let stack = ShaderParameterBakePlan.warpStackWords
        var words = [UInt32?](repeating: 7, count: count)
        _ = tracker.update(words, at: 1)
        let built = tracker.update(words, at: 2)
        let plan = try #require(built)
        let light = try #require(plan.leavingWarpStackUnbaked())
        #expect(light.cacheKey != plan.cacheKey)
        #expect(stack.allSatisfy { light.words[$0] == nil })
        #expect(light.words.indices.filter { !stack.contains($0) }.allSatisfy { light.words[$0] == 7 })
        // No stack word baked: nothing to compare.
        for index in stack { words[index] = nil }
        var bare = ShaderParameterBakeTracker(settleTime: 0, rebuildInterval: 0)
        _ = bare.update(words, at: 1)
        let barePlan = bare.update(words, at: 2)
        #expect(try #require(barePlan).leavingWarpStackUnbaked() == nil)
    }
}
