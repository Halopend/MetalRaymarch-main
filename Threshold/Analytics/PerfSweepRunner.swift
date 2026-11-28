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
    private(set) var progressText = "Idle"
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

    /// Device A/B matrix: the curated scenes (capped by `matrixScenes`), each
    /// measured once per `PerfMatrixVariant`. A scene is loaded once and every
    /// variant is applied to it in turn, so the variants of one scene differ
    /// only by the setting under test. Records are named
    /// "<scene> [<variant label>]" in the same perf-log run.
    ///
    /// Trigger: `-ThresholdAutoPerfMatrix` (see `AppModel.autoPerfMatrixOnLaunch`),
    /// which also opens the immersive space, so a run needs nobody to touch
    /// the UI — only to wear the headset. Pull the log afterwards with
    /// `xcrun devicectl device copy from --domain-type appDataContainer
    ///  --domain-identifier com.puppypower.Threshold --source Documents/PerfLog ...`.
    func startMatrix(appModel: AppModel, variants: [PerfMatrixVariant] = PerfMatrixVariant.fromEnvironment()) {
        guard !isRunning, !variants.isEmpty else { return }
        isRunning = true
        let mode = measurementMode
        task = Task { @MainActor in await self.run(appModel: appModel, mode: mode, variants: variants) }
    }

    /// Scenes per matrix run: variants multiply the run time, so the matrix
    /// uses fewer scenes than a plain sweep.
    var matrixScenes: Int = 3

    func cancel() {
        task?.cancel()
        BenchmarkManager.shared.cancel()
    }

    private func run(appModel: AppModel, mode: PerfMeasurementMode,
                     variants: [PerfMatrixVariant] = []) async {
        defer { isRunning = false; task = nil }
        var scenes = curatedScenes(appModel: appModel)
        if !variants.isEmpty { scenes = Array(scenes.prefix(max(1, matrixScenes))) }
        // A variant mutates QualityConfig fields the sweep policy does not
        // own; restore the user's whole config afterwards, without persisting
        // any variant.
        let userQuality = appModel.renderSettings.qualityConfig
        defer {
            if !variants.isEmpty {
                appModel.renderSettings.withPersistenceSuppressed {
                    appModel.renderSettings.qualityConfig = userQuality
                }
            }
        }
        guard !scenes.isEmpty else { progressText = "No scenes to sweep"; return }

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
            if Task.isCancelled { BenchmarkManager.shared.cancel(); progressText = "Cancelled"; return }
            currentScene = i + 1
            progressText = "Loading \(scene.name) (\(i + 1)/\(scenes.count))"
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
                progressText = "Cancelled"
                return
            }
            guard !Task.isCancelled else { progressText = "Cancelled"; return }
            guard appModel.staticSceneLoadGeneration == loadGeneration,
                  settings.sceneLoadGeneration != previousGeneration else {
                progressText = "Stopped — scene activation did not complete"
                return
            }
            // One pass per variant (a plain sweep is one pass with no variant).
            let passes: [PerfMatrixVariant?] = variants.isEmpty ? [nil] : variants.map { $0 }
            for variant in passes {
                policy.apply(to: settings)
                if let variant {
                    settings.withPersistenceSuppressed {
                        var quality = settings.qualityConfig
                        variant.apply(&quality)
                        settings.qualityConfig = quality
                    }
                }
                // A render-quality change ramps in the compositor "over a set
                // duration"; the variant's settle covers it.
                let settle = variant.map { max(settleSeconds, $0.settleSeconds) } ?? settleSeconds
                do { try await Task.sleep(for: .seconds(settle)) }
                catch { progressText = "Cancelled"; return }
                guard appModel.staticSceneLoadGeneration == loadGeneration else {
                    progressText = "Stopped — scene changed during sweep"
                    return
                }

                let recordName = variant.map { "\(scene.name) [\($0.label)]" } ?? scene.name
                BenchmarkManager.shared.beginScene(name: recordName, fractalType: Int(scene.fractalType.rawValue),
                                                   sceneGeneration: settings.sceneLoadGeneration,
                                                   expectedRenderQuality: settings.renderQuality,
                                                   expectedIterationCollection: mode.collectsIterations)
                progressText = "Measuring \(recordName) (\(i + 1)/\(scenes.count))"
                do { try await Task.sleep(for: .seconds(holdSeconds)) }
                catch { progressText = "Cancelled"; return }
                guard appModel.staticSceneLoadGeneration == loadGeneration else {
                    progressText = "Stopped — scene changed during sweep"
                    return
                }

                if let record = BenchmarkManager.shared.endScene(holdSeconds: holdSeconds) {
                    guard record.configurationStable != false else {
                        progressText = "Stopped — render quality or configuration changed during measurement"
                        return
                    }
                    records.append(record)
                }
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
        run.platform = RenderPlatformCapabilities.current
        #if DEBUG
        run.buildConfiguration = "Debug"
        #else
        run.buildConfiguration = "Release"
        #endif
        lastResultPath = PerfLog.write(run)
        if records.isEmpty {
            progressText = "Done — no frames captured (is the immersive view running?)"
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

/// One configuration of a device A/B matrix run (`PerfSweepRunner.startMatrix`).
/// `apply` mutates a copy of the user's QualityConfig after the sweep policy has
/// pinned the governor off; nothing a variant sets is persisted.
struct PerfMatrixVariant: Sendable {
    let label: String
    /// Settle before measuring. Render-quality changes ramp in the compositor
    /// over an undocumented duration, so variants that move it wait longer.
    var settleSeconds: Double = 3.0
    let apply: @Sendable (inout QualityConfig) -> Void

    enum Footprint: String, CaseIterable, Sendable {
        case off, coarsen, sharp
        func apply(to quality: inout QualityConfig) {
            quality.foveatedFootprint = self != .off
            quality.foveatedSharpFovea = self == .sharp
        }
    }

    /// The variant list for a launch: `THRESHOLD_PERF_MATRIX` when set, else
    /// the default matrix. Grammar: semicolon-separated axes, each
    /// `name=v1,v2,...`; the matrix is their cross product in the order given.
    /// Axes: `q` (render quality, 0.05...0.7) and `fp` (footprint: off,
    /// coarsen, sharp). Example: `q=0.33,0.7;fp=off,coarsen`.
    static func fromEnvironment(_ environment: [String: String] = ProcessInfo.processInfo.environment) -> [PerfMatrixVariant] {
        guard let spec = environment["THRESHOLD_PERF_MATRIX"], !spec.isEmpty else { return defaultMatrix }
        return parse(spec) ?? defaultMatrix
    }

    /// Render quality × footprint model: the levers that exist on device today.
    static let defaultMatrix: [PerfMatrixVariant] =
        parse("q=0.33,0.5,0.7;fp=off,coarsen,sharp") ?? []

    static func parse(_ spec: String) -> [PerfMatrixVariant]? {
        var variants: [PerfMatrixVariant] = [PerfMatrixVariant(label: "", apply: { _ in })]
        for axis in spec.split(separator: ";") {
            let parts = axis.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2 else { return nil }
            let values = parts[1].split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            var axisVariants: [PerfMatrixVariant] = []
            for value in values {
                switch parts[0] {
                case "q":
                    guard let q = Float(value) else { return nil }
                    let clamped = QualityConfig.clampedVisionRenderQuality(q)
                    axisVariants.append(PerfMatrixVariant(label: "q=\(value)", settleSeconds: 4.0) { $0.renderQuality = clamped })
                case "fp":
                    guard let footprint = Footprint(rawValue: value) else { return nil }
                    axisVariants.append(PerfMatrixVariant(label: "fp=\(value)") { footprint.apply(to: &$0) })
                default:
                    return nil
                }
            }
            guard !axisVariants.isEmpty else { return nil }
            variants = variants.flatMap { base in
                axisVariants.map { next in
                    PerfMatrixVariant(label: base.label.isEmpty ? next.label : "\(base.label) \(next.label)",
                                      settleSeconds: max(base.settleSeconds, next.settleSeconds)) { quality in
                        base.apply(&quality)
                        next.apply(&quality)
                    }
                }
            }
        }
        return variants
    }
}
