//
//  PerfSweepRunner.swift
//  Threshold
//
//  Drives a deterministic on-device performance sweep for the per-build perf log
//  (Vision Pro focus). For each curated scene it: loads the scene, lets it settle,
//  measures GPU/CPU/FPS over a hold window (via BenchmarkManager fed by the render
//  loop), then writes one PerfRunRecord to the device PerfLog (see PerfLog).
//
//  Trigger: the "Run Benchmark Sweep" button in Settings. Run it while the
//  immersive view is up — that's where frames are actually rendered.
//

import Foundation
import Observation

@MainActor
@Observable
final class PerfSweepRunner {
    private(set) var isRunning = false
    private(set) var progressText = String(localized: "Idle")
    private(set) var currentScene = 0
    private(set) var totalScenes = 0
    private(set) var lastResultPath: String?

    /// Seconds to let a freshly-loaded scene settle (camera/animation/geometry)
    /// before measuring, so load transients don't pollute the numbers.
    var settleSeconds: Double = 2.0
    /// Seconds to measure each scene.
    var holdSeconds: Double = 8.0
    /// Cap on distinct scenes in the curated subset (~1–2 min total).
    var maxScenes: Int = 10

    var measurementMode: PerfMeasurementMode = .timing

    private var task: Task<Void, Never>?

    func start(appModel: AppModel) {
        guard !isRunning else { return }
        isRunning = true
        let mode = measurementMode
        task = Task { @MainActor in await self.run(appModel: appModel, mode: mode) }
    }

    func cancel() {
        task?.cancel()
        BenchmarkManager.shared.cancel()
    }

    private func run(appModel: AppModel, mode: PerfMeasurementMode) async {
        defer { isRunning = false; task = nil }
        let scenes = curatedScenes(appModel: appModel)
        guard !scenes.isEmpty else { progressText = String(localized: "No scenes to sweep"); return }

        totalScenes = scenes.count
        lastResultPath = nil

        // Force the fragment full-march path during the sweep so "iterations to
        // converge" is measured consistently (the compute path's coarse seeding
        // makes its fine-march count path-dependent). Restore the user's mode after.
        let settings = appModel.renderSettings
        let policy = BenchmarkSweepPolicy(settings: settings)
        let previousCollection = BenchmarkManager.shared.collectIterations
        let previousLiveMeasurement = BenchmarkManager.shared.liveStepMeasurement
        policy.apply(to: settings)
        BenchmarkManager.shared.collectIterations = mode.collectsIterations
        BenchmarkManager.shared.liveStepMeasurement = false
        defer {
            policy.restore(to: settings)
            BenchmarkManager.shared.collectIterations = previousCollection
            BenchmarkManager.shared.liveStepMeasurement = previousLiveMeasurement
            BenchmarkManager.shared.cancel()
        }

        let raymarch = PerfRaymarchConfig(from: settings.qualityConfig)

        var records: [PerfSceneRecord] = []
        for (i, scene) in scenes.enumerated() {
            if Task.isCancelled { BenchmarkManager.shared.cancel(); progressText = String(localized: "Cancelled"); return }
            currentScene = i + 1
            progressText = String(localized: "Loading \(scene.name) (\(i + 1)/\(scenes.count))")
            let previousGeneration = settings.sceneLoadGeneration
            appModel.loadStaticScene(scene)
            let loadGeneration = appModel.staticSceneLoadGeneration
            let loadTask = appModel.staticSceneLoadTask
            // Awaiting an unstructured compile's value is not cancellation
            // responsive. Let Cancel restore the temporary policy immediately,
            // and prevent this load from committing later when Metal returns.
            do {
                while appModel.staticSceneLoadGeneration == loadGeneration,
                      appModel.staticSceneLoadTask != nil {
                    try await Task.sleep(for: .milliseconds(20))
                }
            } catch {
                loadTask?.cancel()
                progressText = String(localized: "Cancelled")
                return
            }
            guard !Task.isCancelled else { progressText = String(localized: "Cancelled"); return }
            guard appModel.staticSceneLoadGeneration == loadGeneration,
                  settings.sceneLoadGeneration != previousGeneration else {
                progressText = String(localized: "Stopped — scene activation did not complete")
                return
            }
            policy.apply(to: settings)
            do { try await Task.sleep(for: .seconds(settleSeconds)) }
            catch { progressText = String(localized: "Cancelled"); return }
            guard appModel.staticSceneLoadGeneration == loadGeneration else {
                progressText = String(localized: "Stopped — scene changed during sweep")
                return
            }

            BenchmarkManager.shared.beginScene(name: scene.name, fractalType: Int(scene.fractalType.rawValue),
                                               sceneGeneration: settings.sceneLoadGeneration,
                                               expectedRenderQuality: policy.renderQuality,
                                               expectedIterationCollection: mode.collectsIterations)
            progressText = String(localized: "Measuring \(scene.name) (\(i + 1)/\(scenes.count))")
            do { try await Task.sleep(for: .seconds(holdSeconds)) }
            catch { progressText = String(localized: "Cancelled"); return }
            guard appModel.staticSceneLoadGeneration == loadGeneration else {
                progressText = String(localized: "Stopped — scene changed during sweep")
                return
            }

            if let record = BenchmarkManager.shared.endScene(holdSeconds: holdSeconds) {
                guard record.configurationStable != false else {
                    progressText = String(localized: "Stopped — render quality or configuration changed during measurement")
                    return
                }
                records.append(record)
            }
        }

        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]
        var run = PerfRunRecord(
            capturedAt: iso.string(from: Date()),
            gitSHA: BuildStamp.gitSHA,
            gitDirty: BuildStamp.gitDirty,
            marketingVersion: BuildStamp.marketingVersion,
            buildNumber: BuildStamp.buildNumber,
            deviceModel: BuildStamp.deviceModel,
            osVersion: BuildStamp.osVersion,
            raymarch: raymarch,
            scenes: records)

        run.measurementMode = mode
        #if DEBUG
        run.buildConfiguration = "Debug"
        #else
        run.buildConfiguration = "Release"
        #endif
        lastResultPath = PerfLog.write(run)
        if records.isEmpty {
            progressText = String(localized: "Done — no frames captured (is the immersive view running?)")
        } else {
            let file = lastResultPath.map { ($0 as NSString).lastPathComponent } ?? "perf-log.jsonl"
            progressText = "Saved \(records.count) scenes → \(file)"
        }
    }

    /// One representative scene per distinct fractal type, in the bundled order,
    /// capped at `maxScenes`. Static (keyboard-switchable) presets only, so runs
    /// are reproducible — excludes the music-reactive scenes (audio variance).
    private func curatedScenes(appModel: AppModel) -> [FractalPreset] {
        let all = appModel.presetManager.presets
            .filter { $0.name != "__lastState__" && $0.isKeyboardSwitchableStaticPreset }
        var seenTypes = Set<Int>()
        var picked: [FractalPreset] = []
        for preset in all {
            let type = Int(preset.fractalType.rawValue)
            if seenTypes.insert(type).inserted {
                picked.append(preset)
                if picked.count >= maxScenes { break }
            }
        }
        return picked
    }
}
