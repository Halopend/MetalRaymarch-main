//
//  MacBakeBenchmark.swift
//  Threshold
//
//  Which baked parameters pay for their compile? For each scene this builds one
//  pipeline per ARM (a set of uniform words allowed to become literals), then
//  times the arms in interleaved rounds: every round draws a short block of
//  every arm, over the same poses and animation phase, in a different order.
//  Comparing an arm with the others of its own round cancels slow drift in GPU
//  clock and temperature, which launches or long jobs in sequence do not.
//
//  Plan and results are JSON; Scripts/perf_bake.py writes one and reads the other.
//

#if os(macOS)
import Foundation
import QuartzCore
import simd

@MainActor
enum MacBakeBenchmark {
    private struct Plan: Decodable {
        var out: String
        var scenes: [String]
        var arms: [BakeArmControl.Arm]
        var width: Int
        var height: Int
        var rounds: Int
        var frames: Int
        var discard: Int
        var orbitDeg: Float
    }
    private struct ArmResult: Encodable {
        var name: String
        var bakedWords = 0
        /// Arms that bake the same words share one plan, hence one pipeline.
        var planKey: String?
        /// This arm's first build; nil when it shared an earlier arm's pipeline.
        var functionMs: Double?
        var pipelineMs: Double?
        /// gpu ms, one list per round.
        var rounds: [[Double]] = []
        /// Position of the arm's block within each round.
        var order: [Int] = []
        /// Measured frames not drawn by the arm's own pipeline.
        var wrongFrames = 0
        /// Builds requested while timing: a baked value was still moving.
        var rebuilds = 0
        var error: String?
    }
    private struct SceneResult: Encodable {
        var scene: String
        var fractalType: Int
        var customShader: Bool
        var iterations: Int
        var warpMask: Int
        var structuralFunctionMs: Double?
        var structuralPipelineMs: Double?
        var arms: [ArmResult]
    }
    private struct Output: Encodable {
        var capturedAt: String
        var gitSHA = BuildStamp.gitSHA
        var gitDirty = BuildStamp.gitDirty
        var deviceModel = BuildStamp.deviceModel
        var osVersion = BuildStamp.osVersion
        var width: Int
        var height: Int
        var scenes: [SceneResult] = []
    }

    private static func log(_ text: String) {
        FileHandle.standardError.write(Data("🏁 [bench] \(text)\n".utf8))
    }

    static func run(planPath: String, appModel: AppModel, renderer: ViewportRenderer,
                    settings: RenderSettings) async {
        let plan: Plan
        do {
            plan = try JSONDecoder().decode(Plan.self, from: Data(contentsOf: URL(fileURLWithPath: planPath)))
        } catch { log("FATAL bake plan: \(error)"); exit(4) }
        // The step counter is an atomic per pixel and not part of a shipped frame.
        BenchmarkManager.shared.collectIterations = false
        var output = Output(capturedAt: ISO8601DateFormatter().string(from: Date()),
                            width: plan.width, height: plan.height)
        let catalog = MacBenchmarkHarness.benchmarkPresetCatalog(appModel.presetManager)
        for name in plan.scenes {
            guard let preset = MacBenchmarkHarness.resolvePreset(named: name, in: catalog) else {
                log("WARN scene not found: '\(name)' — available: \(catalog.map(\.name).joined(separator: " | "))")
                continue
            }
            guard let result = await measure(preset, plan: plan, appModel: appModel,
                                             renderer: renderer, settings: settings) else { continue }
            output.scenes.append(result)
            // Written after every scene, so a stopped run keeps what it has.
            do {
                try JSONEncoder().encode(output).write(to: URL(fileURLWithPath: plan.out), options: .atomic)
            } catch { log("FATAL write failed: \(error)"); exit(5) }
        }
        log("done — \(output.scenes.count)/\(plan.scenes.count) scene(s)")
    }

    private static func measure(_ preset: FractalPreset, plan: Plan, appModel: AppModel,
                                renderer: ViewportRenderer, settings: RenderSettings) async -> SceneResult? {
        appModel.loadStaticScene(preset)
        await appModel.staticSceneLoadTask?.value
        guard appModel.activeResetPreset?.id == preset.id else {
            log("WARN scene '\(preset.name)' did not apply"); return nil
        }
        try? await Task.sleep(for: .seconds(1.5))
        for _ in 0..<1200 { settings.interpolateToTargets(deltaTime: 1.0 / 60.0) }
        settings.qualityConfig.bakeStableShaderParameters = true
        let pose = settings.worldRotation
        let step = simd_quatf(angle: plan.orbitDeg * .pi / 180, axis: SIMD3<Float>(0, 1, 0))
        func frame() -> Double {
            settings.worldRotation = simd_normalize(step * settings.worldRotation)
            return renderer.renderBenchmarkFrame(appModel: appModel, width: plan.width, height: plan.height)?.gpuMs ?? 0
        }
        func restart(_ arm: BakeArmControl.Arm) {
            settings.benchFreezeAnimationPhases()
            settings.worldRotation = pose
            BakeArmControl.select(arm)
        }
        func ready(_ arm: BakeArmControl.Arm) -> Bool {
            arm.words.isEmpty && (arm.neutralWords ?? []).isEmpty
                ? appModel.isUsingSpecializedPipeline && BakeArmControl.plan.key == nil
                : renderer.usingParameterLiterals
        }
        /// Draws until the arm's own pipeline does the drawing.
        func waitUntilReady(_ arm: BakeArmControl.Arm, limit: Double) async -> Bool {
            let deadline = CACurrentMediaTime() + limit
            _ = frame(); _ = frame()
            while !ready(arm) {
                if CACurrentMediaTime() > deadline { return false }
                try? await Task.sleep(for: .milliseconds(20))
                _ = frame()
            }
            return true
        }

        _ = BakeArmControl.takeBuilds()
        let structuralArm = BakeArmControl.Arm(name: "", words: [])
        restart(structuralArm)
        guard await waitUntilReady(structuralArm, limit: 180) else {
            log("WARN '\(preset.name)': structural pipeline not ready"); return nil
        }
        let structural = BakeArmControl.takeBuilds().last { !$0.literal }
        let snapshot = settings.snapshot()
        var results: [ArmResult] = []
        for arm in plan.arms {
            var result = ArmResult(name: arm.name)
            restart(arm)
            if !(await waitUntilReady(arm, limit: 180)) { result.error = "pipeline not ready" }
            (result.planKey, result.bakedWords) = BakeArmControl.plan
            let builds = BakeArmControl.takeBuilds().filter(\.literal)
            result.functionMs = builds.last?.functionMs
            result.pipelineMs = builds.last?.pipelineMs
            if builds.count > 1 { result.rebuilds += builds.count - 1 }
            results.append(result)
        }

        for round in 0..<plan.rounds {
            // Rotate, and reverse every other round, so no arm keeps a neighbour.
            var order = Array(plan.arms.indices)
            let shift = round * 7 % order.count
            order = Array(order[shift...] + order[..<shift])
            if round % 2 == 1 { order.reverse() }
            for (position, index) in order.enumerated() where results[index].error == nil {
                let arm = plan.arms[index]
                restart(arm)
                guard await waitUntilReady(arm, limit: 60) else { results[index].error = "lost its pipeline"; continue }
                settings.worldRotation = pose
                for _ in 0..<plan.discard { _ = frame() }
                var times: [Double] = []
                for _ in 0..<plan.frames {
                    let ms = frame()
                    if ms > 0, ready(arm), BakeArmControl.plan.key == results[index].planKey { times.append(ms) }
                    else { results[index].wrongFrames += 1 }
                }
                results[index].rounds.append(times)
                results[index].order.append(position)
                results[index].rebuilds += BakeArmControl.takeBuilds().filter(\.literal).count
            }
        }
        func median(_ name: String) -> Double {
            let all = (results.first { $0.name == name }?.rounds.flatMap { $0 } ?? []).sorted()
            return all.isEmpty ? 0 : all[all.count / 2]
        }
        log(String(format: "'%@' none %.2f ms, full %.2f ms, structural compile %.0f ms, literal compiles %.0f ms",
                   preset.name, median("none"), median("full"),
                   (structural?.functionMs ?? 0) + (structural?.pipelineMs ?? 0),
                   results.reduce(0) { $0 + ($1.functionMs ?? 0) + ($1.pipelineMs ?? 0) }))
        return SceneResult(scene: preset.name, fractalType: Int(preset.fractalType.rawValue),
                           customShader: snapshot.shaderBinding != nil, iterations: snapshot.fractalIterations,
                           warpMask: Int(UInt32(bitPattern: snapshot.spaceWarpTypeMask)),
                           structuralFunctionMs: structural?.functionMs, structuralPipelineMs: structural?.pipelineMs,
                           arms: results)
    }
}
#endif
