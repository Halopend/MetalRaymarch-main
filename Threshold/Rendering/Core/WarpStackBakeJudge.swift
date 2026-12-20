//
//  WarpStackBakeJudge.swift
//  Threshold
//
//  Bake Parameters can turn the transform stack's words into literals. On
//  some scenes that is a large win (Blackout, Fountain A, Lost in the Woods:
//  2 to 2.5x on a Mac at 1080p); on others the same bake makes the shader
//  slower than not baking at all (Menger Sponge 16.4 ms unbaked, 19.5 ms
//  baked, 10.4 ms with every literal but the stack's; Forward, Box, Warp V2,
//  Tunnel and Pastel 20 to 45% slower). Which way a scene goes depends on how
//  the compiler treats the unrolled stack, which nothing on the CPU predicts.
//
//  So the renderer measures it. Once a plan bakes stack words, both literal
//  pipelines are built: the full plan, and the same plan with the stack left
//  as uniforms. They draw the same image, so the renderer alternates them frame
//  by frame (alternating cancels a moving camera's drift) and keeps the faster
//  one for that structural pipeline for the rest of the session.
//

import Foundation

struct WarpStackBakeJudge {
    enum Variant: Sendable, Equatable {
        /// Every eligible word baked, the stack's included.
        case full
        /// The stack's words left as uniforms.
        case unbakedStack
    }

    /// Frames of each variant discarded after both are ready (pipeline warm-up).
    var warmupFrames = 4
    /// Samples of each variant compared.
    var samplesPerVariant = 16
    /// The unbaked stack must be at least this much faster to be kept: the full
    /// bake is the default and wins ties.
    var requiredGain = 0.05

    private var decisions: [String: Variant] = [:]
    private var trialKey: String?
    private var counts: [Variant: Int] = [:]
    private var samples: [Variant: [Double]] = [:]
    private var nextVariant: Variant = .full

    /// The decided variant for a structural pipeline key, if any.
    func decision(for key: String) -> Variant? { decisions[key] }

    /// Which variant to draw this frame. `fullReady` / `unbakedReady`: whether
    /// each literal pipeline is compiled. Until both are, the ready one draws.
    mutating func variantToDraw(for key: String, fullReady: Bool, unbakedReady: Bool) -> Variant {
        if let decided = decisions[key] { return decided }
        guard fullReady, unbakedReady else { return unbakedReady && !fullReady ? .unbakedStack : .full }
        if trialKey != key {
            trialKey = key
            counts = [:]
            samples = [:]
            nextVariant = .full
        }
        let variant = nextVariant
        nextVariant = variant == .full ? .unbakedStack : .full
        return variant
    }

    /// Feed one completed frame's GPU time, tagged with the trial it belonged to.
    /// Returns the decision when this sample completes the trial.
    @discardableResult
    mutating func record(key: String, variant: Variant, gpuMs: Double?) -> Variant? {
        guard decisions[key] == nil, trialKey == key, let gpuMs, gpuMs.isFinite, gpuMs > 0 else { return nil }
        let seen = counts[variant, default: 0]
        counts[variant] = seen + 1
        guard seen >= warmupFrames else { return nil }
        samples[variant, default: []].append(gpuMs)
        guard let full = samples[.full], let unbaked = samples[.unbakedStack],
              full.count >= samplesPerVariant, unbaked.count >= samplesPerVariant else { return nil }
        let decided: Variant = Self.median(unbaked) < Self.median(full) * (1 - requiredGain) ? .unbakedStack : .full
        decisions[key] = decided
        trialKey = nil
        counts = [:]
        samples = [:]
        return decided
    }

    static func median(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        guard !sorted.isEmpty else { return .nan }
        let mid = sorted.count / 2
        return sorted.count % 2 == 0 ? (sorted[mid - 1] + sorted[mid]) / 2 : sorted[mid]
    }
}

/// Thread-safe wrapper for renderers whose GPU completion runs off the render thread.
final class LockedWarpStackBakeJudge: @unchecked Sendable {
    private let lock = NSLock()
    private var judge = WarpStackBakeJudge()

    func variantToDraw(for key: String, fullReady: Bool, unbakedReady: Bool) -> WarpStackBakeJudge.Variant {
        lock.lock(); defer { lock.unlock() }
        return judge.variantToDraw(for: key, fullReady: fullReady, unbakedReady: unbakedReady)
    }

    func decision(for key: String) -> WarpStackBakeJudge.Variant? {
        lock.lock(); defer { lock.unlock() }
        return judge.decision(for: key)
    }

    @discardableResult
    func record(key: String, variant: WarpStackBakeJudge.Variant, gpuMs: Double?) -> WarpStackBakeJudge.Variant? {
        lock.lock(); defer { lock.unlock() }
        return judge.record(key: key, variant: variant, gpuMs: gpuMs)
    }
}
