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
        var judge = WarpStackBakeJudge(store: WarpStackBakeDecisionStore())
        #expect(Self.trial(&judge) { variant, _ in variant == .full ? 19.5 : 10.4 } == .unbakedStack)
        #expect(judge.variantToDraw(for: "K", fullReady: true, unbakedReady: true) == .unbakedStack)
    }

    @Test("Keeps the full bake when it is faster, or within the margin")
    func picksFullOtherwise() {
        var faster = WarpStackBakeJudge(store: WarpStackBakeDecisionStore())
        #expect(Self.trial(&faster) { variant, _ in variant == .full ? 7.4 : 15.9 } == .full)
        var tie = WarpStackBakeJudge(store: WarpStackBakeDecisionStore())
        #expect(Self.trial(&tie) { variant, _ in variant == .full ? 10.0 : 9.7 } == .full)
    }

    @Test("Alternating frames cancel a steady drift in scene cost")
    func driftDoesNotBias() {
        var judge = WarpStackBakeJudge(store: WarpStackBakeDecisionStore())
        // Cost climbs 0.5 ms a frame (camera flying into detail); the variants are equal.
        #expect(Self.trial(&judge) { _, frame in 10 + 0.5 * Double(frame) } == .full)
    }

    @Test("Draws whichever pipeline is ready until both are, and samples nothing then")
    func untilBothReady() {
        var judge = WarpStackBakeJudge(store: WarpStackBakeDecisionStore())
        #expect(judge.variantToDraw(for: "K", fullReady: false, unbakedReady: false) == .full)
        #expect(judge.variantToDraw(for: "K", fullReady: false, unbakedReady: true) == .unbakedStack)
        #expect(judge.variantToDraw(for: "K", fullReady: true, unbakedReady: false) == .full)
        for _ in 0..<100 { judge.record(key: "K", variant: .unbakedStack, gpuMs: 1) }
        #expect(judge.decision(for: "K") == nil)
    }

    @Test("Each structural pipeline gets its own decision; invalid samples are ignored")
    func perKey() {
        var judge = WarpStackBakeJudge(store: WarpStackBakeDecisionStore())
        #expect(Self.trial(&judge, key: "A") { variant, _ in variant == .full ? 20 : 10 } == .unbakedStack)
        #expect(judge.decision(for: "B") == nil)
        #expect(Self.trial(&judge, key: "B", frames: 200) { variant, _ in variant == .full ? (.nan) : 10 } == nil)
        #expect(Self.trial(&judge, key: "B") { variant, _ in variant == .full ? 5 : 10 } == .full)
        #expect(judge.decision(for: "A") == .unbakedStack)
    }

    /// Frames a trial ran before deciding.
    private static func framesToDecide(_ judge: inout WarpStackBakeJudge, key: String = "K",
                                       cost: (WarpStackBakeJudge.Variant) -> Double) -> Int? {
        for frame in 0..<200 {
            let variant = judge.variantToDraw(for: key, fullReady: true, unbakedReady: true)
            if judge.record(key: key, variant: variant, gpuMs: cost(variant)) != nil { return frame + 1 }
        }
        return nil
    }

    @Test("A clearly slower unbaked stack ends the trial after the early samples")
    func stopsEarlyWhenUnbakedIsSlower() {
        var judge = WarpStackBakeJudge(store: WarpStackBakeDecisionStore())
        // Blackout at 1080p on an M1 Pro: 13 ms baked, 26 ms with the stack unbaked.
        let frames = Self.framesToDecide(&judge) { $0 == .full ? 13.0 : 25.9 }
        let expected = 2 * (judge.warmupFrames + judge.earlySamplesPerVariant)
        #expect(frames == expected)
        #expect(judge.decision(for: "K") == .full)
    }

    @Test("A clearly faster unbaked stack also ends the trial early")
    func stopsEarlyWhenUnbakedIsFaster() {
        var judge = WarpStackBakeJudge(store: WarpStackBakeDecisionStore())
        let frames = Self.framesToDecide(&judge) { $0 == .full ? 19.5 : 10.4 }
        #expect(frames == 2 * (judge.warmupFrames + judge.earlySamplesPerVariant))
        #expect(judge.decision(for: "K") == .unbakedStack)
    }

    @Test("A close call still takes the full sample count")
    func closeCallRunsFullTrial() {
        var judge = WarpStackBakeJudge(store: WarpStackBakeDecisionStore())
        let frames = Self.framesToDecide(&judge) { $0 == .full ? 10.0 : 9.0 }
        #expect(frames == 2 * (judge.warmupFrames + judge.samplesPerVariant))
        #expect(judge.decision(for: "K") == .unbakedStack)
    }

    @Test("A later judge on the same store reuses the decision without a trial")
    func decisionsOutliveTheJudge() {
        let store = WarpStackBakeDecisionStore()
        var first = WarpStackBakeJudge(store: store)
        #expect(Self.trial(&first) { variant, _ in variant == .full ? 13 : 26 } == .full)
        // A new renderer (new immersive session or viewport) builds a new judge.
        var second = WarpStackBakeJudge(store: store)
        #expect(second.decision(for: "K") == .full)
        for _ in 0..<10 {
            #expect(second.variantToDraw(for: "K", fullReady: true, unbakedReady: true) == .full)
        }
        #expect(second.record(key: "K", variant: .unbakedStack, gpuMs: 1) == nil)
        #expect(store.decision(for: "K") == .full)
        #expect(WarpStackBakeJudge(store: WarpStackBakeDecisionStore()).decision(for: "K") == nil)
    }

    @Test("Trial frames are not steady-state cost for the Auto Quality governor")
    func trialFramesAreGovernorTransient() {
        var frame = FramePhaseBreakdown()
        #expect(!frame.governorTransient)
        frame.warpStackTrial = WarpStackTrialTag(key: "K", variant: .unbakedStack)
        #expect(frame.governorTransient)
        frame.warpStackTrial = WarpStackTrialTag(key: "K", variant: .full)
        #expect(frame.governorTransient)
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
