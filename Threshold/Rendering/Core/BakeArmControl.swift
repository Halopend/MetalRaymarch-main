import Foundation
import Synchronization

/// Benchmark-only: which `Uniforms` words Bake Parameters may turn into
/// literals, so a launch can time one group of values against another (see
/// MacBakeBenchmark and Scripts/perf_bake.py). Inert outside a benchmark launch
/// that sets THRESHOLD_BENCHMARK_BAKE_PLAN.
enum BakeArmControl {
    static let planPath: String? = BenchmarkMode.isActive
        ? ProcessInfo.processInfo.environment["THRESHOLD_BENCHMARK_BAKE_PLAN"] : nil
    static let isActive = planPath != nil

    struct Arm: Decodable, Sendable {
        var name: String
        /// Words baked whatever they hold.
        var words: [Int]
        /// Words baked only while they hold 0 or 1 as a float: the values that
        /// let the compiler drop a term rather than fold a number into it.
        var neutralWords: [Int]?
    }

    /// One specialized pipeline build, timed on the build queue.
    struct Build: Sendable {
        var key: String
        var literal: Bool
        var functionMs: Double
        var pipelineMs: Double
        var succeeded: Bool
    }

    private struct State: Sendable {
        var generation: UInt64 = 0
        var always: Set<Int> = []
        var neutral: Set<Int> = []
        var bakedWords = 0
        var planKey: String?
        var builds: [Build] = []
    }
    private static let state = Mutex(State())

    static func select(_ arm: Arm) {
        state.withLock {
            $0.generation &+= 1
            $0.always = Set(arm.words)
            $0.neutral = Set(arm.neutralWords ?? [])
            $0.bakedWords = 0
            $0.planKey = nil
        }
    }

    static var generation: UInt64 { state.withLock { $0.generation } }

    /// Leaves as uniforms every word the selected arm may not bake.
    static func mask(_ words: inout [UInt32?]) {
        let (always, neutral) = state.withLock { ($0.always, $0.neutral) }
        for index in words.indices {
            guard let bits = words[index], !always.contains(index) else { continue }
            let value = Float(bitPattern: bits)
            if !(neutral.contains(index) && (value == 0 || value == 1)) { words[index] = nil }
        }
    }

    static func notePlan(_ plan: ShaderParameterBakePlan?) {
        state.withLock {
            $0.planKey = plan?.cacheKey
            $0.bakedWords = plan?.words.reduce(0) { $0 + ($1 == nil ? 0 : 1) } ?? 0
        }
    }
    /// The plan the last observed draw asked for, and how many words it bakes.
    static var plan: (key: String?, bakedWords: Int) { state.withLock { ($0.planKey, $0.bakedWords) } }

    static func note(_ build: Build) { state.withLock { $0.builds.append(build) } }
    static func takeBuilds() -> [Build] {
        state.withLock { let builds = $0.builds; $0.builds = []; return builds }
    }
}
