//
//  MacBenchmarkHarness.swift
//  Threshold
//
//  Headless, offscreen performance harness for the Mac renderer. When the app is
//  launched with THRESHOLD_BENCHMARK=1, this drives the real raymarch pipeline in
//  a tight loop into an offscreen texture (no window / display link required),
//  executes a benchmark PLAN (a scene × config job matrix) in ONE app launch, and
//  writes machine-readable results to disk before exiting. Driver scripts live in
//  Scripts/ (bench.sh, bench_report.py, perf-gate.sh).
//
//  Why offscreen: the MTKView render loop is display-link driven, which the
//  window server throttles to near-zero for a window that isn't the composited
//  foreground — so an unattended run produces almost no frames. Rendering
//  offscreen with `ViewportRenderer.renderBenchmarkFrame` decouples the
//  benchmark from compositing while staying faithful to the shipping shader.
//
//  Two entry modes:
//
//  PLAN MODE (preferred — one launch, many configs):
//    THRESHOLD_BENCHMARK=1 THRESHOLD_BENCHMARK_PLAN=/path/plan.json
//    Plan file: { "defaults": {<job fields>}, "out": "...", "pngDir": "...",
//                 "jobs": [ { "name": "...", "scene": "...", ...overrides } ] }
//    Job fields (all optional except scene; job value ?? defaults ?? built-in):
//      frames(120) warmup(40) size("1920x1080") settleSeconds(2.5) shadows(bool)
//      png(bool) qc({key:val}) params({"8":17}) ablate(int >=10)
//    "scene": "*" expands the job into one job per keyboard-switchable preset.
//    Output: schemaVersion-2 JSON { meta..., jobs: [{name, scene, config,
//    metrics: PerfSceneRecord, png}] }.
//
//  ENV MODE (legacy single-config; kept byte-compatible — perf-gate.sh uses it):
//    THRESHOLD_BENCHMARK=1                 enable the harness (see BenchmarkMode)
//    THRESHOLD_BENCHMARK_SCENES=a,b,c      comma-separated scene names (default: all
//                                          keyboard-switchable static presets)
//    THRESHOLD_BENCHMARK_FRAMES=240        measured frames per scene
//    THRESHOLD_BENCHMARK_WARMUP=60         warmup frames per scene (discarded)
//    THRESHOLD_BENCHMARK_SIZE=1920x1080    offscreen render resolution
//    THRESHOLD_BENCHMARK_OUT=/path.json    output path (PerfRunRecord JSON)
//    THRESHOLD_BENCHMARK_QC=k=v,k=v        QualityConfig overrides applied after
//                                          each scene load (see applyQCOverride).
//    THRESHOLD_BENCHMARK_ANIMATION=name    deterministically play this animation
//                                          forward on a fixed-rate loop.
//    THRESHOLD_BENCHMARK_LOOPS=2           complete animation loops to measure.
//    THRESHOLD_BENCHMARK_ANIMATION_FPS=60  fixed timeline updates per second.
//    THRESHOLD_BENCHMARK_FREEZE_INTRINSICS=1
//                                          hold the first keyframe's fractal
//                                          geometry while other lanes animate.
//    THRESHOLD_BENCHMARK_DEVICE_PARITY=1   bake the visionOS shadow/AO tier
//                                          (FC_QUALITY_MODE, FC_SHADOW_ITERATIONS)
//                                          into the Mac pipeline: device-equivalent
//                                          anchor, benchmark launches only.
//    THRESHOLD_BENCHMARK_HAND=1            with device parity: one synthetic tracked
//                                          palm near the camera (hand-field tail).
//    THRESHOLD_BENCHMARK_FC_SKIP=a,b       leave function constants undefined for an
//                                          A/B: warpMask, scenePrimitives, bubbleSphere,
//                                          smartAdvance.
//    THRESHOLD_BENCHMARK_ORBIT_DEG=0.1     rotate the model by this many degrees
//                                          before every warmup, measured and
//                                          capture frame (camera motion for the
//                                          frame-to-frame march guide). Unset = a
//                                          still camera.
//    THRESHOLD_BENCHMARK_MARCH_GUIDE=0     keep the march guide recording but
//                                          never read it: every ray starts cold.
//                                          =capture: also warm-start the PNG capture
//                                          (cold by default, so the image does not
//                                          depend on the frames before it).
//    THRESHOLD_BENCHMARK_ALL_STEPS=1       also count the primary-march steps of rays
//                                          that miss, and log steps per ray over all
//                                          pixels. Adds an atomic per pixel: for
//                                          comparing step counts, not frame times.
//    THRESHOLD_BENCHMARK_UPSCALE=temporal@0.34,threshold@0.25,basic@0.25
//                                          (temporal = MetalFX, threshold =
//                                          Threshold's own temporal resolve)
//                                          with PNG_DIR: also capture each upscaler
//                                          path; per-mode gpuMsMin/Avg and step
//                                          counters land in the scene's JSON
//                                          "upscale" array. Temporal scales the
//                                          live path would raise are refused;
//                                          spatial@ (MetalFX spatial, removed) is
//                                          logged as unsupported and skipped.
//                                          Defaults the launch to f16.
//    THRESHOLD_BENCHMARK_UPSCALE_ANIMATE=live|settled
//                                          live: advance the scene's colour and
//                                          light phases 1/60 s per captured frame
//                                          (and add UPSCALE_MORPH to fractalScale
//                                          per frame, ending on the scene's value).
//                                          settled: capture the same final state
//                                          still; the reference for live.
//    THRESHOLD_BENCHMARK_BASIC_FILTER=catmullrom
//                                          Catmull-Rom on the basic upscale path
//                                          instead of the default edge-adaptive
//                                          filter (A/B).
//    THRESHOLD_BENCHMARK_SHARPEN=0.5       RCAS sharpen strength (0...1) for the
//                                          temporal upscale captures (default: the
//                                          Sharpen control's default, 0.5, so a
//                                          persisted user setting never leaks in).
//                                          Basic captures are never sharpened.
//    THRESHOLD_BENCHMARK_FORMAT=f16|bgra8  color format (default bgra8, or f16
//                                          when UPSCALE is set).
//    THRESHOLD_BENCHMARK_FC_BAKE=coneCoverageAA
//                                          also bake FC_CONE_COVERAGE_AA (not baked
//                                          in shipped pipelines: rounding-level
//                                          image change, see RaymarchRenderView).
//    THRESHOLD_BENCHMARK_FRACTAL_ITERATIONS=24
//                                          force every animation keyframe to the
//                                          same DE iteration cost for cache A/Bs.
//                                          Needed because benchmark launches are
//                                          hermetic: persisted device-local
//                                          settings (incl. the acceleration
//                                          levers) are ignored.
//

#if os(macOS)
import Foundation
import Metal
import QuartzCore
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

@MainActor
enum MacBenchmarkHarness {

    // MARK: - Env (legacy) config

    struct Config {
        var scenes: [String]
        var frames: Int
        var warmup: Int
        var width: Int
        var height: Int
        var outPath: String
        /// Formula-param overrides applied AFTER a scene loads, e.g. "8=12" sets
        /// formula param index 8 to 12. Used for sensitivity sweeps.
        var paramOverride: [(Int, Float)]
        /// If set, one PNG per scene is written here (offscreen frame capture) for
        /// visual-regression checks.
        var pngDir: String?
        /// Force shadows on/off (nil = leave as the scene sets it). Shadows add two
        /// per-pixel shadow marches, so this isolates their DE-call cost.
        var shadows: Bool?
        /// QualityConfig overrides applied after each scene loads, e.g.
        /// "coneMarchStrength=1,distanceLODStrength=0.98". Benchmark launches are
        /// hermetic (persisted device-local settings are ignored), so the
        /// acceleration levers a real install runs with — worth ~2.7× on the
        /// canonical scene — must be pinned explicitly to be measured at all.
        var qcOverride: [(String, Float)]
    }

    // MARK: - Plan (matrix) config

    /// One job in a benchmark plan. Every field except `scene` is optional and
    /// falls back to the plan's `defaults`, then to the built-in default — so a
    /// plan can express a whole A/B/N matrix over one shared config.
    struct BenchJobSpec: Decodable {
        var name: String?
        var scene: String?
        var frames: Int?
        var warmup: Int?
        var size: String?
        var settleSeconds: Double?
        var shadows: Bool?
        var png: Bool?
        var qc: [String: Float]?
        var params: [String: Float]?
        var ablate: UInt32?
    }

    struct BenchPlan: Decodable {
        var defaults: BenchJobSpec?
        var out: String?
        var pngDir: String?
        var jobs: [BenchJobSpec]
    }

    /// A fully-resolved job (spec ?? defaults ?? built-ins).
    struct ResolvedJob {
        var name: String
        var scene: String
        var frames: Int
        var warmup: Int
        var width: Int
        var height: Int
        var settleSeconds: Double
        var shadows: Bool?
        var png: Bool
        var qc: [(String, Float)]
        var params: [(Int, Float)]
        var ablate: UInt32?
    }

    struct BenchJobConfigEcho: Codable {
        var frames: Int
        var warmup: Int
        var width: Int
        var height: Int
        var settleSeconds: Double
        var shadows: Bool?
        var qc: [String: Float]
        var params: [String: Float]
        var ablate: UInt32?
    }

    struct BenchJobResult: Codable {
        var name: String
        var scene: String
        var config: BenchJobConfigEcho
        var metrics: PerfSceneRecord
        var png: String?
    }

    struct AnimationLoopRecord: Codable {
        var loop: Int
        var frames: Int
        var gpuMsAvg: Double
        var gpuMsP95: Double
        var gpuMsMax: Double
        var cpuEncodeMsAvg: Double
        var iterationsAvg: Double
    }

    struct AnimationLoopRun: Codable {
        var capturedAt: String
        var animation: String
        var timelineFPS: Double
        var loopDurationSeconds: Double
        var width: Int
        var height: Int
        var loops: [AnimationLoopRecord]
    }

    struct BenchPlanRunRecord: Codable {
        var schemaVersion: Int = 2
        var capturedAt: String
        var gitSHA: String
        var gitDirty: Bool
        var marketingVersion: String
        var buildNumber: String
        var deviceModel: String
        var osVersion: String
        var jobs: [BenchJobResult]
    }

    // MARK: - Config parsing

    /// Apply "key=value" QualityConfig overrides by field name. Unknown keys are
    /// logged and skipped so a typo fails loudly in the run log, not silently.
    private static func applyQCOverride(_ pairs: [(String, Float)], to settings: RenderSettings) {
        guard !pairs.isEmpty else { return }
        var qc = settings.qualityConfig
        for (key, v) in pairs {
            switch key {
            case "coneMarchStrength":            qc.coneMarchStrength = v
            case "distanceLODStrength":          qc.distanceLODStrength = v
            case "overRelaxationMax":            qc.overRelaxationMax = v
            case "smartAdvanceEnabled":          qc.smartAdvanceEnabled = v != 0
            case "boundingSphereSkipEnabled":    qc.boundingSphereSkipEnabled = v != 0
            case "zoomFogCompensationEnabled":   qc.zoomFogCompensationEnabled = v != 0
            case "baseFractalIterations":        qc.baseFractalIterations = Int(v)
            case "baseMaxRaySteps":              qc.baseMaxRaySteps = Int(v)
            case "boundToSpaceEnabled":          qc.boundToSpaceEnabled = v != 0
            case "boundToSpaceMode":             qc.boundToSpaceMode = Int(v)
            case "boundSpaceWidth":              qc.boundSpaceWidth = v
            case "boundSpaceDepth":              qc.boundSpaceDepth = v
            case "boundSpaceHeight":             qc.boundSpaceHeight = v
            case "boundAmbientStrength":         qc.boundAmbientStrength = v
            // Scene-state levers riding the same hook (not QualityConfig fields).
            case "safetyBubbleEnabled":          settings.safetyBubbleEnabled = v != 0
            case "safetyBubbleShape":            settings.safetyBubbleShape = v
            case "spaceWarpEnabled":             if v == 0 { settings.spaceWarpStack = [] }
            // Not a QualityConfig field, but riding the same override hook:
            // legacy DE mismatch δ for headless A/B captures.
            case "deIterationMismatch":          settings.deIterationMismatch = v
            default: log("  WARN unknown QC override key '\(key)' — skipped")
            }
        }
        settings.qualityConfig = qc
        log("  applied QC override \(pairs.map { "\($0.0)=\($0.1)" }.joined(separator: ","))")
    }

    /// `THRESHOLD_BENCHMARK_SHARPEN`, clamped to the Sharpen control's range.
    static var benchmarkSharpenStrength: Float {
        let raw = ProcessInfo.processInfo.environment["THRESHOLD_BENCHMARK_SHARPEN"].flatMap(Float.init)
            ?? ControlCatalog.sharpenStrength.defaultValue
        return ControlCatalog.sharpenStrength.clamp(raw)
    }

    private static func log(_ s: String) {
        FileHandle.standardError.write(Data("🏁 [bench] \(s)\n".utf8))
    }

    private static func parseSize(_ s: String?, defaultW: Int, defaultH: Int) -> (Int, Int) {
        guard let s, let x = s.firstIndex(of: "x"),
              let w = Int(s[..<x]), let h = Int(s[s.index(after: x)...]) else {
            return (defaultW, defaultH)
        }
        return (w, h)
    }

    static func configFromEnv() -> Config {
        let env = ProcessInfo.processInfo.environment
        let scenes = (env["THRESHOLD_BENCHMARK_SCENES"] ?? "")
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        func intEnv(_ k: String, _ d: Int) -> Int { env[k].flatMap { Int($0) } ?? d }
        let (w, h) = parseSize(env["THRESHOLD_BENCHMARK_SIZE"], defaultW: 1920, defaultH: 1080)
        let out = env["THRESHOLD_BENCHMARK_OUT"] ?? (NSHomeDirectory() + "/mac-bench.json")

        var overrides: [(Int, Float)] = []
        for pair in (env["THRESHOLD_BENCHMARK_PARAM_OVERRIDE"] ?? "").split(separator: ",") {
            let kv = pair.split(separator: "=")
            if kv.count == 2, let i = Int(kv[0].trimmingCharacters(in: .whitespaces)),
               let v = Float(kv[1].trimmingCharacters(in: .whitespaces)) {
                overrides.append((i, v))
            }
        }
        let pngDir = env["THRESHOLD_BENCHMARK_PNG_DIR"]
        let shadows = env["THRESHOLD_BENCHMARK_SHADOWS"].map { $0 == "1" }

        var qcOverride: [(String, Float)] = []
        for pair in (env["THRESHOLD_BENCHMARK_QC"] ?? "").split(separator: ",") {
            let kv = pair.split(separator: "=")
            if kv.count == 2, let v = Float(kv[1].trimmingCharacters(in: .whitespaces)) {
                qcOverride.append((kv[0].trimmingCharacters(in: .whitespaces), v))
            }
        }

        return Config(scenes: scenes,
                      frames: intEnv("THRESHOLD_BENCHMARK_FRAMES", 240),
                      warmup: intEnv("THRESHOLD_BENCHMARK_WARMUP", 60),
                      width: w, height: h, outPath: out,
                      paramOverride: overrides, pngDir: pngDir, shadows: shadows,
                      qcOverride: qcOverride)
    }

    /// Resolve a plan's job specs against its defaults and the built-in defaults,
    /// expanding `"scene": "*"` into one job per keyboard-switchable preset.
    private static func resolveJobs(_ plan: BenchPlan, allScenes: [String]) -> [ResolvedJob] {
        let d = plan.defaults
        var out: [ResolvedJob] = []
        for (i, spec) in plan.jobs.enumerated() {
            guard let sceneField = spec.scene ?? d?.scene else {
                log("WARN job #\(i) has no scene — skipped"); continue
            }
            let sceneNames = sceneField == "*" ? allScenes : [sceneField]
            for scene in sceneNames {
                let (w, h) = parseSize(spec.size ?? d?.size, defaultW: 1920, defaultH: 1080)
                let baseName = spec.name ?? "job\(i)"
                let name = sceneField == "*" ? "\(baseName)-\(scene)" : baseName
                // qc/params merge: defaults first, job overrides win per key.
                var qc = d?.qc ?? [:]
                for (k, v) in spec.qc ?? [:] { qc[k] = v }
                var params = d?.params ?? [:]
                for (k, v) in spec.params ?? [:] { params[k] = v }
                out.append(ResolvedJob(
                    name: name,
                    scene: scene,
                    frames: spec.frames ?? d?.frames ?? 120,
                    warmup: spec.warmup ?? d?.warmup ?? 40,
                    width: w, height: h,
                    settleSeconds: spec.settleSeconds ?? d?.settleSeconds ?? 2.5,
                    shadows: spec.shadows ?? d?.shadows,
                    png: spec.png ?? d?.png ?? false,
                    qc: qc.sorted { $0.key < $1.key }.map { ($0.key, $0.value) },
                    params: params.sorted { $0.key < $1.key }
                        .compactMap { k, v in Int(k).map { ($0, v) } },
                    ablate: spec.ablate ?? d?.ablate))
            }
        }
        return out
    }

    // MARK: - Run

    static func run(appModel: AppModel) async {
        appModel.presetManager.refreshBundledPresets()
        // Benchmark scene resolution must not race the app's debounced startup
        // reload. Await the same off-main scan explicitly so every plan sees a
        // deterministic catalog without putting file I/O back on MainActor.
        await appModel.presetManager.loadPresetsNow()

        guard let device = MTLCreateSystemDefaultDevice() else { log("FATAL no Metal device"); exit(2) }

        // THRESHOLD_BENCHMARK_FORMAT=f16 renders in the shipping Mac/iPad surface
        // format (linear EDR rgba16Float) instead of the gate's historical
        // bgra8 sRGB; captures are clamped to SDR and sRGB-encoded on readback.
        // A launch that requests upscale captures (THRESHOLD_BENCHMARK_UPSCALE)
        // defaults to f16, because the upscalers ship in that format and the
        // sRGB-era branches would otherwise be what gets measured. The format is
        // per launch (pipelines are built for it), so that launch's native frames
        // and PNG are f16 too; launches without UPSCALE (perf-gate) keep bgra8.
        // THRESHOLD_BENCHMARK_FORMAT=bgra8 forces the historical format.
        let colorFormat = benchmarkColorFormat(ProcessInfo.processInfo.environment)
        log("color format \(colorFormat == .rgba16Float ? "f16 (rgba16Float)" : "bgra8 (bgra8Unorm_srgb)")")
        let layer = CAMetalLayer()
        layer.device = device
        layer.pixelFormat = colorFormat
        let inputController = ViewportInputAccumulator()
        guard let renderer = ViewportRenderer(
            device: device,
            appModel: appModel,
            inputController: inputController,
            metalLayer: layer,
            colorPixelFormat: colorFormat,
            depthPixelFormat: .depth32Float,
            clearColor: MTLClearColor(red: 0.005, green: 0.006, blue: 0.008, alpha: 1.0)) else {
            log("FATAL renderer init failed"); exit(3)
        }

        // Mirror the view's Coordinator so embedded-DE (.threshfx) scenes compile.
        appModel.activateEmbeddedFormulaHandler =
            renderer.embeddedFormulaActivator(renderSettings: appModel.renderSettings)
        appModel.forceShaderRecompileHandler = renderer.shaderRecompiler(appModel: appModel)
        appModel.rendererStartupWarmupComplete = true

        // Native res + fragment full-march + armed step counter, so GPU cost and
        // "iterations to converge" are measured consistently (as PerfSweepRunner does).
        let settings = appModel.renderSettings
        settings.resolutionScale = 1.0
        settings.tileSize = 0
        settings.sharpenStrength = Self.benchmarkSharpenStrength
        // Snap scene loads instead of the user's eased transition: an ease still
        // mid-flight when measurement starts makes both the perf numbers (march
        // steps drift run-to-run) and the PNG capture nondeterministic.
        settings.sceneTransitionDuration = 0
        BenchmarkManager.shared.collectIterations = true
        defer { BenchmarkManager.shared.collectIterations = false }

        let env = ProcessInfo.processInfo.environment
        if let animationName = env["THRESHOLD_BENCHMARK_ANIMATION"],
           !animationName.isEmpty {
            await runAnimationLoopMode(
                name: animationName,
                appModel: appModel,
                renderer: renderer,
                settings: settings
            )
        } else if let planPath = env["THRESHOLD_BENCHMARK_PLAN"] {
            await runPlan(path: planPath, appModel: appModel, renderer: renderer, settings: settings)
        } else {
            await runEnvMode(appModel: appModel, renderer: renderer, settings: settings)
        }
        try? await Task.sleep(for: .milliseconds(200))
        exit(0)
    }

    static func benchmarkColorFormat(_ env: [String: String]) -> MTLPixelFormat {
        switch env["THRESHOLD_BENCHMARK_FORMAT"] {
        case "f16": return .rgba16Float
        case "bgra8": return .bgra8Unorm_srgb
        default:
            let upscale = env["THRESHOLD_BENCHMARK_UPSCALE"] ?? ""
            return upscale.isEmpty ? .bgra8Unorm_srgb : .rgba16Float
        }
    }

    // MARK: - Plan mode (one launch, scene × config matrix)

    private static func benchmarkPresetCatalog(_ manager: PresetManager) -> [FractalPreset] {
        let store = manager.presets.filter { $0.name != "__lastState__" }
        let storeIDs = Set(store.map(\.id))
        let storeNames = Set(store.map(\.name))
        let bundledFallbacks = PresetManager.bundledPresetsForBenchmark().filter {
            !storeIDs.contains($0.id) && !storeNames.contains($0.name)
        }
        // PresetManager keeps the hydrated store newest-first. Preserve that
        // ordering so duplicate user names resolve exactly as they did before;
        // immutable bundle entries are fallback-only.
        return store + bundledFallbacks
    }

    /// Deterministic animation benchmark. The normal render loop is not running
    /// in benchmark mode, so advance the AnimationManager by one fixed timeline
    /// step before each offscreen frame. This makes cache-off/cache-on runs sample
    /// exactly the same geometry and keeps loop boundaries independent of GPU speed.
    private static func runAnimationLoopMode(
        name: String,
        appModel: AppModel,
        renderer: ViewportRenderer,
        settings: RenderSettings
    ) async {
        let env = ProcessInfo.processInfo.environment
        let cfg = configFromEnv()
        guard let manager = appModel.animationManager else {
            log("FATAL animation manager unavailable")
            return
        }
        guard var scene = manager.scenes.first(where: {
            $0.name.caseInsensitiveCompare(name) == .orderedSame
        }) else {
            log("FATAL animation not found: '\(name)' — available: "
                + manager.scenes.map(\.name).joined(separator: " | "))
            return
        }
        guard scene.keyframes.count >= 2 else {
            log("FATAL animation '\(scene.name)' has fewer than two keyframes")
            return
        }

        if env["THRESHOLD_BENCHMARK_FREEZE_INTRINSICS"] == "1" {
            let seed = scene.keyframes[0]
            for index in scene.keyframes.indices {
                scene.keyframes[index].minDistance = seed.minDistance
                scene.keyframes[index].fractalScale = seed.fractalScale
                scene.keyframes[index].foldingLimit = seed.foldingLimit
                scene.keyframes[index].sphereRadius = seed.sphereRadius
                scene.keyframes[index].baseFractalIterations = seed.baseFractalIterations
                scene.keyframes[index].formulaParamValues = seed.formulaParamValues
            }
            log("  froze intrinsic Mandelbox geometry at keyframe 0")
        }

        if let forcedIterations = env["THRESHOLD_BENCHMARK_FRACTAL_ITERATIONS"]
            .flatMap(Int.init) {
            let clampedIterations = max(2, forcedIterations)
            for index in scene.keyframes.indices {
                scene.keyframes[index].baseFractalIterations = clampedIterations
            }
            log("  forced fractal iterations=\(clampedIterations)")
        }

        let timelineFPS = max(
            1.0,
            Double(env["THRESHOLD_BENCHMARK_ANIMATION_FPS"] ?? "") ?? 60.0
        )
        let requestedLoops = Int(env["THRESHOLD_BENCHMARK_LOOPS"] ?? "") ?? 2
        let loopCount = max(2, requestedLoops)

        // Match AnimationManager.segmentDuration and SegmentAdvancer for forced
        // forward looping, including the final-keyframe → first-keyframe segment.
        var loopDuration = 0.0
        for fromIndex in scene.keyframes.indices {
            let toIndex = (fromIndex + 1) % scene.keyframes.count
            let durationIndex = max(fromIndex, toIndex)
            let authored = scene.keyframes[durationIndex].duration
            loopDuration += authored > 0 ? authored : 2.0
        }
        let framesPerLoop = max(1, Int(ceil(loopDuration * timelineFPS)))

        scene.isLooping = true
        scene.playbackMode = .forward
        manager.currentScene = scene
        manager.play()
        manager.playbackSpeed = 1.0
        guard manager.isPlaying else {
            log("FATAL animation '\(scene.name)' did not enter playback")
            return
        }

        if let shadows = cfg.shadows {
            settings.shadowsEnabled = shadows
        }
        applyQCOverride(cfg.qcOverride, to: settings)
        settings.resolutionScale = 1.0
        settings.tileSize = 0
        settings.sharpenStrength = Self.benchmarkSharpenStrength

        // Allocate benchmark targets and compile the active render path without
        // advancing the timeline or completing a cache bake.
        _ = renderer.renderBenchmarkFrame(
            appModel: appModel, width: cfg.width, height: cfg.height
        )

        log("animation '\(scene.name)' loops=\(loopCount) timeline=\(timelineFPS)Hz "
            + "duration=\(String(format: "%.3f", loopDuration))s "
            + "framesPerLoop=\(framesPerLoop) size=\(cfg.width)x\(cfg.height)")

        var records: [AnimationLoopRecord] = []
        for loopIndex in 1...loopCount {
            var gpu: [Double] = []
            var cpuSum = 0.0
            var stepSum = 0.0
            var stepCount = 0
            var measured = 0

            for _ in 0..<framesPerLoop {
                manager.update(deltaTime: 1.0 / timelineFPS)
                guard let metric = renderer.renderBenchmarkFrame(
                    appModel: appModel, width: cfg.width, height: cfg.height
                ) else { continue }
                measured += 1
                if metric.gpuMs > 0 {
                    gpu.append(metric.gpuMs)
                }
                cpuSum += metric.cpuEncodeMs
                if metric.avgSteps > 0 {
                    stepSum += metric.avgSteps
                    stepCount += 1
                }
            }

            let sortedGPU = gpu.sorted()
            let record = AnimationLoopRecord(
                loop: loopIndex,
                frames: measured,
                gpuMsAvg: gpu.reduce(0, +) / Double(max(gpu.count, 1)),
                gpuMsP95: percentile(sortedGPU, 0.95),
                gpuMsMax: sortedGPU.last ?? 0,
                cpuEncodeMsAvg: cpuSum / Double(max(measured, 1)),
                iterationsAvg: stepCount > 0
                    ? stepSum / Double(stepCount)
                    : 0
            )
            records.append(record)
            log(String(
                format: "  loop %d → gpu avg %.3fms p95 %.3fms max %.3fms "
                    + "steps %.2f cpuEnc %.3fms",
                loopIndex, record.gpuMsAvg, record.gpuMsP95,
                record.gpuMsMax, record.iterationsAvg, record.cpuEncodeMsAvg
            ))
        }
        manager.stop()

        if records.count >= 2 {
            let first = records[0].gpuMsAvg
            let second = records[1].gpuMsAvg
            let delta = first > 0 ? 100.0 * (second - first) / first : 0
            let speedup = second > 0 ? first / second : 0
            log(String(
                format: "  loop 2 vs 1 → %+.2f%%, %.3fx",
                delta, speedup
            ))
        }

        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]
        let run = AnimationLoopRun(
            capturedAt: iso.string(from: Date()),
            animation: scene.name,
            timelineFPS: timelineFPS,
            loopDurationSeconds: loopDuration,
            width: cfg.width,
            height: cfg.height,
            loops: records
        )
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(run).write(
                to: URL(fileURLWithPath: cfg.outPath),
                options: .atomic
            )
            log("done → \(cfg.outPath)")
        } catch {
            log("FATAL animation benchmark write failed: \(error)")
        }
    }

    private static func runPlan(path: String, appModel: AppModel,
                                renderer: ViewportRenderer, settings: RenderSettings) async {
        let plan: BenchPlan
        do {
            plan = try JSONDecoder().decode(BenchPlan.self, from: Data(contentsOf: URL(fileURLWithPath: path)))
        } catch {
            log("FATAL plan decode failed (\(path)): \(error)"); exit(4)
        }
        let env = ProcessInfo.processInfo.environment
        let outPath = env["THRESHOLD_BENCHMARK_OUT"] ?? plan.out
            ?? (path as NSString).deletingPathExtension + ".results.json"
        let pngDir = env["THRESHOLD_BENCHMARK_PNG_DIR"] ?? plan.pngDir
            ?? (outPath as NSString).deletingLastPathComponent + "/png"

        // The active iCloud store may legitimately contain unhydrated placeholders.
        // Use immutable bundled scenes only as fallbacks for missing store entries.
        let all = benchmarkPresetCatalog(appModel.presetManager)
        let allSceneNames = all.filter { $0.isKeyboardSwitchableStaticPreset }.map { $0.name }
        let jobs = resolveJobs(plan, allScenes: allSceneNames)
        guard !jobs.isEmpty else { log("FATAL plan has no runnable jobs"); exit(4) }
        log("plan \(path): \(jobs.count) job(s), out=\(outPath)")

        var results: [BenchJobResult] = []
        var lastLoadedScene: String?
        // What the previous job pinned, so a same-scene job that DOESN'T
        // re-pin an axis can reload instead of silently measuring with the
        // previous job's overrides (a nil shadows/qc pair is an early-return
        // no-op, not a reset).
        var lastPinnedShadows: Bool?
        var lastPinnedQC: [(String, Float)] = []
        for job in jobs {
            guard let preset = resolvePreset(named: job.scene, in: all) else {
                log("WARN scene not found: '\(job.scene)' — job '\(job.name)' skipped. Available: "
                    + all.map { $0.name }.joined(separator: " | "))
                continue
            }
            // Consecutive jobs on the same scene skip the reload + settle — but
            // ONLY when the previous job left nothing pinned that this job
            // doesn't pin identically. Otherwise job B would measure with
            // job A's overrides and downstream baselines would be wrong.
            let needsLoad = lastLoadedScene != job.scene
                || !previousPinsCovered(previousShadows: lastPinnedShadows,
                                        previousQC: lastPinnedQC,
                                        currentShadows: job.shadows,
                                        currentQC: job.qc)
            lastPinnedShadows = job.shadows
            lastPinnedQC = job.qc
            if let record = await measure(job: job, preset: preset, reload: needsLoad,
                                          appModel: appModel, renderer: renderer, settings: settings,
                                          pngDir: job.png ? pngDir : nil) {
                results.append(record)
                lastLoadedScene = job.scene
            } else {
                // A failed measure leaves unknown settings state: force the
                // next same-scene job to reload.
                lastLoadedScene = nil
            }
        }

        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]
        let run = BenchPlanRunRecord(
            capturedAt: iso.string(from: Date()),
            gitSHA: BuildStamp.gitSHA,
            gitDirty: BuildStamp.gitDirty,
            marketingVersion: BuildStamp.marketingVersion,
            buildNumber: BuildStamp.buildNumber,
            deviceModel: BuildStamp.deviceModel,
            osVersion: BuildStamp.osVersion,
            jobs: results)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        do {
            try FileManager.default.createDirectory(
                atPath: (outPath as NSString).deletingLastPathComponent,
                withIntermediateDirectories: true)
            try encoder.encode(run).write(to: URL(fileURLWithPath: outPath))
            log("done — \(results.count)/\(jobs.count) job(s) → \(outPath)")
        } catch {
            log("FATAL write failed: \(error)"); exit(5)
        }
    }

    /// True when the current job re-pins (or leaves clean) every axis the
    /// previous same-scene job pinned — the only case where skipping the
    /// reload cannot leak the previous job's configuration into this
    /// measurement. A nil shadows/qc on the previous job means it pinned
    /// nothing (nothing to cover).
    private static func previousPinsCovered(previousShadows: Bool?, previousQC: [(String, Float)],
                                            currentShadows: Bool?, currentQC: [(String, Float)]) -> Bool {
        if let previousShadows, previousShadows != currentShadows { return false }
        if !previousQC.isEmpty {
            // Tuples aren't Equatable — compare via stable key=value strings.
            let serialize: ([(String, Float)]) -> [String] = { $0.map { "\($0.0)=\($0.1)" } }
            if serialize(previousQC) != serialize(currentQC) { return false }
        }
        return true
    }

    /// Measure one resolved job. `reload: false` skips the scene load + settle
    /// (valid only when the same scene is already loaded — every config axis a
    /// job can carry is re-applied below regardless).
    private static func measure(job: ResolvedJob, preset: FractalPreset, reload: Bool,
                                appModel: AppModel, renderer: ViewportRenderer,
                                settings: RenderSettings, pngDir: String?) async -> BenchJobResult? {
        log("job '\(job.name)': scene '\(job.scene)' \(job.width)x\(job.height) "
            + "frames=\(job.frames) warmup=\(job.warmup)\(reload ? "" : " (scene cached)")")
        if reload {
            appModel.loadStaticScene(preset)
            // The load is asynchronous: an embedded-DE scene compiles its
            // formula first, which can take far longer than the settle. Wait
            // for the load itself, then let the (snapped) apply and the
            // renderer's exponential camera smoothers settle before warmup.
            await appModel.staticSceneLoadTask?.value
            try? await Task.sleep(for: .seconds(job.settleSeconds))
            // A failed load leaves the PREVIOUS scene on screen; measuring it
            // under this scene's name produced mislabeled numbers and PNGs.
            guard settings.fractalType == preset.fractalType,
                  appModel.activeEmbeddedFormula?.name == preset.embeddedFormula?.name else {
                log("FATAL scene '\(preset.name)' did not apply (fractalType "
                    + "\(settings.fractalType.rawValue), expected \(preset.fractalType.rawValue); "
                    + "formula \(appModel.activeEmbeddedFormula?.name ?? "none"), expected "
                    + "\(preset.embeddedFormula?.name ?? "none")) — skipped")
                return nil
            }
        }

        // Re-pin every config axis after the scene's own values applied.
        if let s = job.shadows { settings.shadowsEnabled = s; log("  forced shadows=\(s)") }
        applyQCOverride(job.qc, to: settings)
        // Device-level and persisted: a late settings restore during the scene
        // load can overwrite it, so re-pin after the settle like the QC axes.
        settings.sharpenStrength = benchmarkSharpenStrength
        if ViewportRenderer.benchDeviceParity {
            // visionOS starts every scene that does not author the bubble with
            // it ON (SafetyBubbleConfig.defaultEnabled); desktop defaults to off.
            settings.safetyBubbleEnabled = true
        }
        log("  bubble enabled=\(settings.safetyBubbleEnabled) radius=\(settings.safetyBubbleRadius) "
            + "shape=\(settings.safetyBubbleShape) fade=\(settings.safetyBubbleFadeEnabled ? settings.safetyBubbleFadeWidth : 0) "
            + "strength=\(settings.safetyBubbleStrength) hands=\(settings.handAttractionEnabled) "
            + "warpMask=0x\(String(settings.snapshot().spaceWarpTypeMask, radix: 16)) "
            + "smartAdvance=\(settings.snapshot().smartAdvanceEnabled) coneAA=\(settings.snapshot().coneCoverageAAEnabled)")

        // Target smoothing normally advances in the render-thread scene-frame
        // evaluation, which only a presented window drives. A background launch
        // usually has no window, so the scene stayed at its pre-smoothing state
        // while a launch whose window did draw measured the settled one: two
        // "modes" with different step counts and PNGs. Settle here on a fixed
        // clock so every launch measures the same, fully-applied scene.
        for _ in 0..<1200 { settings.interpolateToTargets(deltaTime: 1.0 / 60.0) }

        // Dev hook: force a zoom level (detail scale) for zoom-out captures.
        // Set the target too — interpolateToTargets stomps the raw value.
        if let ds = ProcessInfo.processInfo.environment["THRESHOLD_BENCHMARK_DETAIL_SCALE"].flatMap(Float.init) {
            settings.detailScale = ds
            settings.targetDetailScale = ds
            log("  forced detailScale=\(ds)")
            try? await Task.sleep(for: .seconds(1))
            for _ in 0..<1200 { settings.interpolateToTargets(deltaTime: 1.0 / 60.0) }
        }

        // Ablation mode is read by the renderer per frame; racy-by-design gate
        // (main-actor write, render-thread read) like the other benchmark toggles.
        ViewportRenderer.benchAblateMode = job.ablate ?? ViewportRenderer.benchAblateModeEnvDefault

        // Provenance guard: log the quality values actually in effect so a
        // measurement made with the wrong iteration/step budget is visible in the
        // run log instead of silently producing a bogus number.
        let qcNow = settings.qualityConfig
        log("  effective iters=\(qcNow.baseFractalIterations) raySteps=\(qcNow.baseMaxRaySteps) "
            + "resScale=\(settings.resolutionScale) shadows=\(settings.shadowsEnabled)"
            + (job.ablate.map { " ablate=\($0)" } ?? ""))
        if settings.sharpenStrength > 0 { log("  sharpen=\(settings.sharpenStrength)") }

        // Start every job from the same animation phase, even when PNG capture
        // is disabled. Otherwise A/B jobs render different geometry and their
        // GPU times and march-step counts are not directly comparable.
        settings.benchFreezeAnimationPhases()

        // Formula-param overrides (e.g. MaxReflections sweep) after the apply
        // has settled, so they aren't stomped by the transition.
        if !job.params.isEmpty {
            var fp = settings.formulaParams
            for (i, v) in job.params { FormulaCatalog.setParam(&fp, index: i, value: v) }
            settings.formulaParams = fp
            log("  applied param override \(job.params.map { "\($0.0)=\($0.1)" }.joined(separator: ","))")
            try? await Task.sleep(for: .milliseconds(300))
        }

        // The specialized pipeline compiles asynchronously and the generic one
        // renders until it lands. Without this wait a launch measured (and
        // captured) whichever pipeline happened to be live, so identical builds
        // reported two different step counts, GPU times and PNGs.
        let specializedDeadline = CACurrentMediaTime() + 120
        var specializationFrames = 0
        repeat {
            _ = renderer.renderBenchmarkFrame(appModel: appModel, width: job.width, height: job.height)
            specializationFrames += 1
            if appModel.isUsingSpecializedPipeline { break }
            try? await Task.sleep(for: .milliseconds(50))
        } while CACurrentMediaTime() < specializedDeadline
        log("  specialized pipeline \(appModel.isUsingSpecializedPipeline ? "ready" : "NOT READY (measuring the generic pipeline)") "
            + "after \(specializationFrames) frame(s)"
            + (ViewportRenderer.benchDeviceParity ? " [device parity]" : ""))

        // Optional camera motion: a fixed model rotation per frame, so the pose
        // of every frame (and of the capture) is the same in every launch.
        let orbitStep = ProcessInfo.processInfo.environment["THRESHOLD_BENCHMARK_ORBIT_DEG"]
            .flatMap(Float.init).map { simd_quatf(angle: $0 * .pi / 180, axis: SIMD3<Float>(0, 1, 0)) }
        func advanceOrbit() {
            guard let orbitStep else { return }
            settings.worldRotation = simd_normalize(orbitStep * settings.worldRotation)
        }
        if orbitStep != nil { log("  orbit \(ProcessInfo.processInfo.environment["THRESHOLD_BENCHMARK_ORBIT_DEG"] ?? "")° per frame") }

        for _ in 0..<job.warmup {
            advanceOrbit()
            _ = renderer.renderBenchmarkFrame(appModel: appModel, width: job.width, height: job.height)
        }

        var gpu: [Double] = []
        var cpuSum = 0.0
        var stepSum = 0.0
        var stepN = 0
        var allRayStepSum = 0.0
        var allRayStepN = 0
        var missStepSum = 0.0
        var marchedMissSum = 0.0
        var measured = 0
        var genericFrames = 0
        for _ in 0..<job.frames {
            advanceOrbit()
            guard let m = renderer.renderBenchmarkFrame(appModel: appModel,
                                                        width: job.width, height: job.height) else { continue }
            measured += 1
            if !appModel.isUsingSpecializedPipeline { genericFrames += 1 }
            if m.gpuMs > 0 { gpu.append(m.gpuMs) }
            cpuSum += m.cpuEncodeMs
            if m.avgSteps > 0 { stepSum += m.avgSteps; stepN += 1 }
            if m.allRaySteps > 0 {
                allRayStepSum += m.allRaySteps; allRayStepN += 1
                missStepSum += m.missSteps; marchedMissSum += m.marchedMisses
            }
        }
        if genericFrames > 0 {
            log("  WARN \(genericFrames)/\(measured) measured frame(s) used the generic pipeline")
        }

        var rec = makeRecord(preset: preset, gpu: gpu,
                             cpuAvg: cpuSum / Double(max(measured, 1)),
                             iterAvg: stepN > 0 ? stepSum / Double(stepN) : 0,
                             frames: measured, w: job.width, h: job.height,
                             qc: settings.qualityConfig)
        log(String(format: "  '%@' → gpu avg %.2fms  p95 %.2fms  max %.2fms  steps %.1f  cpuEnc %.2fms",
                   job.name, rec.gpuMsAvg, rec.gpuMsP95, rec.gpuMsMax, rec.iterationsAvg, rec.cpuEncodeMsAvg))
        if allRayStepN > 0 {
            // THRESHOLD_BENCHMARK_ALL_STEPS=1: primary-march distance evaluations
            // per ray over every pixel, hit or not. Deterministic, unlike the frame time.
            log(String(format: "  '%@' → march evals per ray %.3f; misses that marched: %.0f rays, %.1f evals each (min frame %.3fms)",
                       job.name, allRayStepSum / Double(allRayStepN), marchedMissSum / Double(allRayStepN),
                       missStepSum / Double(allRayStepN), rec.gpuMsMin))
        }

        var pngPath: String?
        if let dir = pngDir {
            // Pin the phase accumulators again right before capture (they resume
            // integrating during the measurement frames).
            settings.benchFreezeAnimationPhases()
            advanceOrbit()
            if let cap = renderer.captureBenchmarkBytes(appModel: appModel,
                                                        width: job.width, height: job.height) {
                let safe = job.name.replacingOccurrences(of: "/", with: "_")
                let path = (dir as NSString).appendingPathComponent("\(safe).png")
                try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
                if writePNG(bytes: cap.bytes, width: job.width, height: job.height,
                            bytesPerRow: cap.bytesPerRow, to: path) {
                    pngPath = path
                    log("  wrote \(path)")
                    // A scene authored for gesture navigation can be black from
                    // its start camera; comparisons on it measure nothing.
                    let brightness = meanBrightness(bytes: cap.bytes, bytesPerRow: cap.bytesPerRow,
                                                    width: job.width, height: job.height)
                    if brightness < 12 {
                        log(String(format: "  WARN '%@' capture is near-black (mean %.1f/255): "
                                   + "image comparisons on this scene are meaningless", job.name, brightness))
                    }
                } else {
                    log("  PNG write FAILED for '\(job.name)'")
                }
            }
            let upscale = captureUpscaleVariants(job: job, dir: dir, appModel: appModel, renderer: renderer,
                                                 settings: settings, orbitStep: orbitStep)
            if !upscale.isEmpty { rec.upscale = upscale }
        }

        return BenchJobResult(
            name: job.name,
            scene: job.scene,
            config: BenchJobConfigEcho(
                frames: job.frames, warmup: job.warmup,
                width: job.width, height: job.height,
                settleSeconds: job.settleSeconds,
                shadows: job.shadows,
                qc: Dictionary(uniqueKeysWithValues: job.qc),
                params: Dictionary(uniqueKeysWithValues: job.params.map { (String($0.0), $0.1) }),
                ablate: job.ablate),
            metrics: rec,
            png: pngPath)
    }

    /// `THRESHOLD_BENCHMARK_UPSCALE=temporal@0.5,basic@0.5`: after the
    /// native PNG, capture the same pose through each upscaler path at the given
    /// render scale (`<job>-<mode>@<scale>.png`), accumulating
    /// `THRESHOLD_BENCHMARK_UPSCALE_FRAMES` (default 32) frames first. With an
    /// orbit, the accumulation runs the orbit forward so its LAST frame lands on
    /// the native capture's pose — temporal then shows real motion handling.
    /// Returns one record per requested variant (gpuMsMin/Avg and step counters
    /// over the measured frames), written into the job's JSON metrics. A temporal
    /// scale that `temporalInputSize` would raise is REFUSED (status "refused"),
    /// not silently marched at the larger size.
    private static func captureUpscaleVariants(job: ResolvedJob, dir: String, appModel: AppModel,
                                               renderer: ViewportRenderer, settings: RenderSettings,
                                               orbitStep: simd_quatf?) -> [PerfUpscaleRecord] {
        let env = ProcessInfo.processInfo.environment
        guard let spec = env["THRESHOLD_BENCHMARK_UPSCALE"], !spec.isEmpty else { return [] }
        let frames = max(1, env["THRESHOLD_BENCHMARK_UPSCALE_FRAMES"].flatMap { Int($0) } ?? 32)
        let formatName = benchmarkColorFormat(env) == .rgba16Float ? "f16" : "bgra8"
        let finalRotation = settings.worldRotation
        // Animated probe: "live" advances the scene's colour/light phases (and
        // optionally morphs fractalScale) on every captured frame; "settled"
        // jumps straight to the same final state and captures it still, as the
        // reference the live captures are compared against.
        let animate = env["THRESHOLD_BENCHMARK_UPSCALE_ANIMATE"]
        let morph = env["THRESHOLD_BENCHMARK_UPSCALE_MORPH"].flatMap(Float.init) ?? 0
        let animationStep: Float = 1.0 / 60.0
        let finalFractalScale = settings.fractalScale
        if let animate { log("  upscale animate=\(animate) morph=\(morph)/frame over \(frames) frames") }
        var records: [PerfUpscaleRecord] = []
        for item in spec.split(separator: ",") {
            let parts = item.split(separator: "@")
            if parts.first == "spatial" {
                log("  upscale '\(item)' unsupported: MetalFX spatial was removed (use temporal or basic); skipped")
                continue
            }
            guard let mode = ViewportRenderer.BenchmarkUpscaler(rawValue: String(parts[0])),
                  let scale = parts.count > 1 ? Float(parts[1]) : 0.5, scale > 0, scale <= 1 else {
                log("  WARN bad upscale spec '\(item)'"); continue
            }
            var record = PerfUpscaleRecord(mode: mode.rawValue, scale: scale, status: "ok",
                                           colorFormat: formatName)
            guard ViewportRenderer.benchmarkUpscaleHonorsScale(mode: mode, scale: scale,
                                                               width: job.width, height: job.height) else {
                let (tw, th) = ViewportRenderer.temporalInputSize(scale: scale, outputWidth: job.width,
                                                                  outputHeight: job.height)
                log(String(format: "  upscale %@@%.2f REFUSED: temporal would march %dx%d (raised from the requested scale; MetalFX max %.0fx, min short edge %d)",
                           mode.rawValue, scale, tw, th, Double(ViewportTemporalUpscaler.maxScaleFactor),
                           ViewportTemporalUpscaler.minimumInputShortEdge))
                record.status = "refused"
                records.append(record)
                continue
            }
            var rotation = finalRotation
            if let orbitStep {
                for _ in 0..<(frames - 1) { rotation = simd_normalize(orbitStep.inverse * rotation) }
            }
            settings.worldRotation = rotation
            settings.benchFreezeAnimationPhases()
            if animate == "settled" {
                for _ in 0..<(frames - 1) { settings.updateColorSchemeTransition(deltaTime: animationStep) }
            } else if animate == "live" {
                settings.fractalScale = finalFractalScale - Float(frames - 1) * morph
            }
            defer { settings.fractalScale = finalFractalScale }
            guard let cap = renderer.captureUpscaledBenchmarkBytes(
                appModel: appModel, width: job.width, height: job.height,
                scale: scale, mode: mode, frames: frames,
                beforeFrame: { frame in
                    guard frame > 0 else { return }
                    if animate == "live" {
                        settings.updateColorSchemeTransition(deltaTime: animationStep)
                        settings.fractalScale = finalFractalScale - Float(frames - 1 - frame) * morph
                    }
                    guard let orbitStep else { return }
                    settings.worldRotation = simd_normalize(orbitStep * settings.worldRotation)
                }) else {
                log("  upscale \(mode.rawValue)@\(scale) FAILED")
                record.status = "failed"
                records.append(record)
                continue
            }
            let safe = job.name.replacingOccurrences(of: "/", with: "_")
            let path = (dir as NSString).appendingPathComponent("\(safe)-\(mode.rawValue)@\(scale).png")
            let wrote = writePNG(bytes: cap.bytes, width: job.width, height: job.height,
                                 bytesPerRow: cap.bytesPerRow, to: path)
            record.status = wrote ? "ok" : "png-failed"
            record.png = wrote ? path : nil
            record.inputWidth = cap.input.width
            record.inputHeight = cap.input.height
            record.measuredFrames = cap.measuredFrames
            record.gpuMsAvg = cap.gpuMsAvg
            record.gpuMsMin = cap.gpuMsMin
            if cap.counters.avgSteps > 0 { record.iterationsAvg = cap.counters.avgSteps }
            if cap.counters.allRaySteps > 0 {
                record.allRayStepsAvg = cap.counters.allRaySteps
                record.marchedMissesAvg = cap.counters.marchedMisses
                record.missStepsAvg = cap.counters.missSteps
            }
            records.append(record)
            log(String(format: "  upscale %@@%.2f input %dx%d → gpu min %.3fms avg %.3fms (%d frames) steps %.1f %@",
                       mode.rawValue, scale, cap.input.width, cap.input.height, cap.gpuMsMin, cap.gpuMsAvg,
                       cap.measuredFrames, cap.counters.avgSteps, wrote ? path : "PNG write FAILED"))
            if cap.counters.allRaySteps > 0 {
                log(String(format: "  upscale %@@%.2f → march evals per ray %.3f; misses that marched: %.0f rays, %.1f evals each",
                           mode.rawValue, scale, cap.counters.allRaySteps, cap.counters.marchedMisses,
                           cap.counters.missSteps))
            }
        }
        settings.worldRotation = finalRotation
        return records
    }

    private static func resolvePreset(named name: String, in all: [FractalPreset]) -> FractalPreset? {
        if let p = all.first(where: { $0.name == name }) { return p }
        if name == "Mandelbox" || name == "__default__"
            || name.caseInsensitiveCompare("start") == .orderedSame {
            // The app's startup scene is a built-in mandelbox default, not a
            // bundled .thresh scene, so resolve it directly.
            return PresetManager.mandelboxDefaultPreset()
        }
        return nil
    }

    // MARK: - Env (legacy) mode — behavior kept identical for perf-gate.sh

    private static func runEnvMode(appModel: AppModel,
                                   renderer: ViewportRenderer, settings: RenderSettings) async {
        let cfg = configFromEnv()
        log("start scenes=\(cfg.scenes.isEmpty ? "<all>" : cfg.scenes.joined(separator: ",")) "
            + "frames=\(cfg.frames) warmup=\(cfg.warmup) size=\(cfg.width)x\(cfg.height)")

        // Resolve requested scenes by exact name.
        let all = benchmarkPresetCatalog(appModel.presetManager)
        var targets: [FractalPreset] = []
        if cfg.scenes.isEmpty {
            targets = all.filter { $0.isKeyboardSwitchableStaticPreset }
        } else {
            for name in cfg.scenes {
                if let p = resolvePreset(named: name, in: all) {
                    targets.append(p)
                } else {
                    log("WARN scene not found: '\(name)' — available: "
                        + all.map { $0.name }.joined(separator: " | "))
                }
            }
        }
        guard !targets.isEmpty else { log("FATAL no matching scenes"); exit(4) }

        var records: [PerfSceneRecord] = []
        for preset in targets {
            log("loading '\(preset.name)' (fractalType \(preset.fractalType.rawValue))")
            let job = ResolvedJob(
                name: preset.name, scene: preset.name,
                frames: cfg.frames, warmup: cfg.warmup,
                width: cfg.width, height: cfg.height,
                settleSeconds: 2.5,
                shadows: cfg.shadows,
                png: cfg.pngDir != nil,
                qc: cfg.qcOverride,
                params: cfg.paramOverride,
                ablate: nil)
            if let r = await measure(job: job, preset: preset, reload: true,
                                     appModel: appModel, renderer: renderer, settings: settings,
                                     pngDir: cfg.pngDir) {
                records.append(r.metrics)
            }
        }

        // Captured after the scene loop so QC overrides (applied per scene) are
        // reflected in the recorded config.
        let raymarch = PerfRaymarchConfig(from: settings.qualityConfig)
        writeOut(cfg: cfg, raymarch: raymarch, records: records)
        log("done → \(cfg.outPath)")
    }

    // MARK: - Helpers

    /// Mean of the brightest channel (0-255) over a sparse grid of BGRA8 pixels.
    private static func meanBrightness(bytes: Data, bytesPerRow: Int, width: Int, height: Int) -> Double {
        var sum = 0, count = 0
        bytes.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            for y in stride(from: 0, to: height, by: 8) {
                for x in stride(from: 0, to: width, by: 8) {
                    let i = y * bytesPerRow + x * 4
                    guard i + 2 < raw.count else { continue }
                    sum += Int(max(raw[i], raw[i + 1], raw[i + 2]))
                    count += 1
                }
            }
        }
        return count > 0 ? Double(sum) / Double(count) : 0
    }

    /// Encode BGRA8 (sRGB) bytes to a PNG file. Returns true on success.
    private static func writePNG(bytes: Data, width: Int, height: Int, bytesPerRow: Int, to path: String) -> Bool {
        guard let cs = CGColorSpace(name: CGColorSpace.sRGB),
              let provider = CGDataProvider(data: bytes as CFData) else { return false }
        // The offscreen target is bgra8Unorm_srgb → byteOrder32Little + skip-first alpha.
        let bitmapInfo = CGBitmapInfo(rawValue:
            CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        guard let cg = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                               bytesPerRow: bytesPerRow, space: cs, bitmapInfo: bitmapInfo,
                               provider: provider, decode: nil, shouldInterpolate: false,
                               intent: .defaultIntent) else { return false }
        let url = URL(fileURLWithPath: path) as CFURL
        guard let dest = CGImageDestinationCreateWithURL(url, UTType.png.identifier as CFString, 1, nil)
        else { return false }
        CGImageDestinationAddImage(dest, cg, nil)
        return CGImageDestinationFinalize(dest)
    }

    private static func percentile(_ sorted: [Double], _ p: Double) -> Double {
        guard !sorted.isEmpty else { return 0 }
        let idx = min(sorted.count - 1, max(0, Int((p * Double(sorted.count)).rounded(.down))))
        return sorted[idx]
    }

    private static func makeRecord(preset: FractalPreset, gpu: [Double], cpuAvg: Double,
                                   iterAvg: Double, frames: Int, w: Int, h: Int,
                                   qc: QualityConfig) -> PerfSceneRecord {
        let g = gpu.sorted()
        let gpuAvg = g.isEmpty ? 0 : g.reduce(0, +) / Double(g.count)
        // Offscreen frames are rendered serially (commit → waitUntilCompleted), so
        // the GPU-bound ceiling fps is 1000 / gpuAvg. Reported as context only.
        let fps = gpuAvg > 0 ? 1000.0 / gpuAvg : 0
        return PerfSceneRecord(
            name: preset.name,
            fractalType: Int(preset.fractalType.rawValue),
            frames: frames,
            holdSeconds: 0,
            iterationsAvg: iterAvg,
            gpuMsAvg: gpuAvg,
            gpuMsMin: g.first ?? 0,
            gpuMsMax: g.last ?? 0,
            gpuMsP95: percentile(g, 0.95),
            fpsAvg: fps,
            fpsMin: g.last.map { $0 > 0 ? 1000.0 / $0 : 0 } ?? 0,
            cpuEncodeMsAvg: cpuAvg,
            renderPath: "mac-offscreen",
            drawableWidth: w,
            drawableHeight: h,
            tileSize: 0,
            iters: qc.baseFractalIterations,
            raySteps: qc.baseMaxRaySteps,
            views: 1)
    }

    private static func writeOut(cfg: Config, raymarch: PerfRaymarchConfig, records: [PerfSceneRecord]) {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]
        let run = PerfRunRecord(
            capturedAt: iso.string(from: Date()),
            gitSHA: BuildStamp.gitSHA,
            gitDirty: BuildStamp.gitDirty,
            marketingVersion: BuildStamp.marketingVersion,
            buildNumber: BuildStamp.buildNumber,
            deviceModel: BuildStamp.deviceModel,
            osVersion: BuildStamp.osVersion,
            raymarch: raymarch,
            scenes: records)

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(run) else { log("FATAL encode failed"); return }
        do {
            try data.write(to: URL(fileURLWithPath: cfg.outPath))
        } catch {
            log("FATAL write failed: \(error)")
        }

        appendPerfCSV(run: run, tag: ProcessInfo.processInfo.environment["THRESHOLD_PERF_TAG"] ?? "adhoc")
    }

    /// Optional CSV perf history: THRESHOLD_PERF_CSV=/path/perf_history.csv appends
    /// one row per scene per run, tagged by THRESHOLD_PERF_TAG, so GPU-time history
    /// reads as an experiment log (companion to the occupancy CSV).
    private static func appendPerfCSV(run: PerfRunRecord, tag: String) {
        guard let csvPath = ProcessInfo.processInfo.environment["THRESHOLD_PERF_CSV"] else { return }
        let dirty = run.gitDirty ? "dirty" : "clean"
        let rows = run.scenes.map { s in
            "\(run.capturedAt),\(run.gitSHA),\(dirty),\(tag),\(s.name),\(s.fractalType),"
            + "\(s.drawableWidth)x\(s.drawableHeight),\(s.renderPath),\(s.iters),"
            + String(format: "%.3f,%.3f,%.3f,%.2f", s.gpuMsAvg, s.gpuMsP95, s.gpuMsMax, s.iterationsAvg)
        }
        let body = rows.joined(separator: "\n") + "\n"
        let fm = FileManager.default
        if !fm.fileExists(atPath: csvPath) {
            let header = "timestamp,gitSHA,gitState,tag,scene,fractalType,size,renderPath,iters,gpuMsAvg,gpuMsP95,gpuMsMax,stepsAvg\n"
            try? (header + body).write(toFile: csvPath, atomically: true, encoding: .utf8)
            log("perf CSV created → \(csvPath) (\(rows.count) rows, tag=\(tag))")
        } else if let h = FileHandle(forWritingAtPath: csvPath) {
            h.seekToEndOfFile(); h.write(Data(body.utf8)); try? h.close()
            log("perf CSV appended → \(csvPath) (\(rows.count) rows, tag=\(tag))")
        }
    }
}
#endif
