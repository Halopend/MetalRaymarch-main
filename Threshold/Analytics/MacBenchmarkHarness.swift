//
//  MacBenchmarkHarness.swift
//  Threshold
//
//  Headless, offscreen performance harness for the Mac renderer. When the app is
//  launched with THRESHOLD_BENCHMARK=1, this drives the real raymarch pipeline in
//  a tight loop into an offscreen texture (no window / display link required),
//  executes a benchmark PLAN (a scene × config job matrix) in ONE app launch, and
//  writes machine-readable results to disk before exiting. Driver scripts live in
//  Scripts/ (perf_matrix.py, perf-gate.sh).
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
//      upscale(["spatial@0.5","temporal@0.5","resolve@1"]) preAA(bool)
//      (temporal@1 runs the temporal scaler 1:1, native temporal AA; preAA
//      also covers the edge antialiasing of resolve@1 and full-scale captures)
//      convolution({ConvolutionEffect}) orbitDeg(float) waitLiterals(bool)
//    The last five default to the THRESHOLD_BENCHMARK_* variables of the same
//    purpose, so one launch can A/B them job against job.
//    "scene": "*" expands the job into one job per keyboard-switchable preset.
//    Output: schemaVersion-2 JSON { meta..., jobs: [{name, scene, config,
//    metrics: PerfSceneRecord, upscale: [{spec, path, gpuMs…}], png}] }.
//
//  ENV MODE (legacy single-config; kept byte-compatible — perf-gate.sh uses it):
//    THRESHOLD_BENCHMARK=1                 enable the harness (see BenchmarkMode)
//    THRESHOLD_BENCHMARK_SCENES=a,b,c      comma-separated scene names (default: all
//                                          keyboard-switchable static presets)
//    THRESHOLD_BENCHMARK_FRAMES=240        measured frames per scene
//    THRESHOLD_BENCHMARK_WARMUP=60         warmup frames per scene (discarded)
//    THRESHOLD_BENCHMARK_SIZE=1920x1080    offscreen render resolution
//    THRESHOLD_BENCHMARK_OUT=/path.json    output path (PerfRunRecord JSON)
//    THRESHOLD_BENCHMARK_FORMAT=f16        draw into rgba16Float, the shipping view's
//                                          format (default: the 8-bit sRGB target).
//    THRESHOLD_BENCHMARK_FRAME_TIMES=1     plan mode: also write every measured
//                                          frame's GPU time, in order (frameMs).
//    THRESHOLD_BENCHMARK_QC=k=v,k=v        QualityConfig overrides applied after
//                                          each scene load (see applyQCOverride).
//    THRESHOLD_BENCHMARK_ANIMATION=name    deterministically play this animation
//                                          forward on a fixed-rate loop.
//    THRESHOLD_BENCHMARK_LOOPS=2           complete animation loops to measure.
//    THRESHOLD_BENCHMARK_ANIMATION_FPS=60  fixed timeline updates per second.
//    THRESHOLD_BENCHMARK_ANIMATION_PNG_EVERY=30
//                                          write every 30th frame of the first loop
//                                          into THRESHOLD_BENCHMARK_PNG_DIR.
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
//                                          smartAdvance, parameterLiterals, switches
//                                          (the first compile's, FirstCompileSwitches).
//                                          parameterLiterals alone still bakes the
//                                          switches; skip both for no baking at all.
//                                          iterations, power and sphereProjection take
//                                          the path of a value that music drives.
//    THRESHOLD_BENCHMARK_BAKE_PLAN=/p.json time groups of baked parameters against
//                                          each other (MacBakeBenchmark.swift,
//                                          driven by Scripts/perf_bake.py).
//    THRESHOLD_BENCHMARK_WAIT_LITERALS=1   wait for parameter-literal compilation
//                                          before timing a steady scene.
//    THRESHOLD_BENCHMARK_UPSCALE=temporal@0.33,spatial@0.5,off@1
//                                          also time the shipping MetalFX chain
//                                          (raymarch + scaler + resolve) per entry.
//                                          With THRESHOLD_BENCHMARK_PNG_DIR each
//                                          entry also writes <job>-<mode>@<scale>.png
//                                          after THRESHOLD_BENCHMARK_UPSCALE_FRAMES
//                                          (default 16) frames; off@1 is the
//                                          full-resolution frame through the resolve.
//                                          resolve@1 times that full-resolution chain
//                                          (scene pass + resolve, so an output
//                                          filter's cost shows); off@1 times the
//                                          scene pass alone.
//    THRESHOLD_BENCHMARK_CONVOLUTION=json  a ConvolutionEffect applied to every
//                                          job, e.g. {"enabled":true,"strength":1,
//                                          "kernelSize":3,"kernelText":"0 -1 0 -1 5 -1 0 -1 0"}.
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
//    THRESHOLD_BENCHMARK_MARCH_HEATMAP=1   render the Raymarch Heatmap view (steps
//                                          per ray as colour) instead of the image,
//                                          for PNG captures.
//    THRESHOLD_BENCHMARK_ALL_STEPS=1       also count the primary-march steps of rays
//                                          that miss, and log steps per ray over all
//                                          pixels. Adds an atomic per pixel: for
//                                          comparing step counts, not frame times.
//    THRESHOLD_BENCHMARK_FC_BAKE=coneCoverageAA
//                                          also bake FC_CONE_COVERAGE_AA (not baked
//                                          in shipped pipelines: rounding-level
//                                          image change, see RaymarchRenderView).
//    THRESHOLD_BENCHMARK_ACTIVITY=0        do not hold the latency-critical activity
//                                          assertion a benchmark run takes by default
//                                          (for measuring what it changes).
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
        var upscale: [String]?
        var preAA: Bool?
        var convolution: ConvolutionEffect?
        var orbitDeg: Float?
        var waitLiterals: Bool?
        #if DEBUG
        /// Name of an earlier job in the same launch whose capture this job's
        /// capture is compared with (both need `png`). Internal pair benchmarks.
        var compareTo: String?
        #endif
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
        /// "mode@scale" entries timed after the native measurement.
        var upscale: [String]
        /// nil = the Antialiasing setting; otherwise the pre-upscale pass pinned.
        var preAA: Bool?
        /// nil = the scene's own convolution.
        var convolution: ConvolutionEffect?
        /// Model rotation per frame, in degrees; nil = a still camera.
        var orbitDeg: Float?
        var waitLiterals: Bool
        #if DEBUG
        var compareTo: String? = nil
        #endif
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
        var upscale: [String]? = nil
        var preAA: Bool? = nil
        var convolution: ConvolutionEffect? = nil
        var orbitDeg: Float? = nil
        var waitLiterals: Bool? = nil
    }

    /// One timed "mode@scale" of the upscale chain.
    struct BenchUpscaleResult: Codable {
        var spec: String
        /// What ran: Direct, Spatial, Temporal, Basic, with a note when a pass
        /// was still compiling.
        var path: String
        var inputWidth: Int
        var inputHeight: Int
        var frames: Int
        var gpuMsAvg: Double
        var gpuMsMin: Double
        var gpuMsP50: Double
        var gpuMsP95: Double
        var gpuMsMax: Double
        /// Every measured frame in order, with THRESHOLD_BENCHMARK_FRAME_TIMES=1.
        var frameMs: [Double]? = nil
    }

    struct BenchJobResult: Codable {
        var name: String
        var scene: String
        var config: BenchJobConfigEcho
        var metrics: PerfSceneRecord
        var upscale: [BenchUpscaleResult]? = nil
        /// The native measurement's frames in order, with THRESHOLD_BENCHMARK_FRAME_TIMES=1.
        var frameMs: [Double]? = nil
        /// Measured frames drawn with the parameter-literal pipeline.
        var literalFrames: Int? = nil
        var png: String?
        #if DEBUG
        /// This job's capture against the `compareTo` job's capture.
        var pixelDiff: BenchPixelDiff? = nil
        #endif
    }

    #if DEBUG
    /// Difference between two captures of one launch, over the colour channels
    /// of the sRGB 8-bit pixels the PNGs hold. Deltas are in 0...255 steps.
    struct BenchPixelDiff: Codable {
        var comparedTo: String
        var pixels: Int
        /// Pixels where any channel differs at all.
        var differingPixels: Int
        /// Pixels where some channel differs by more than 16 steps.
        var pixelsOver16: Int
        var maxChannelDelta: Int
        /// Mean absolute channel difference over every pixel and channel.
        var meanAbsDelta: Double
        // The same comparison after a box filter: each capture is averaged over
        // blockSize x blockSize pixel blocks first, so texture finer than a
        // block (sub-pixel detail sampled at slightly different depths)
        // cancels and what is left is shape, lighting and shadow.
        var blockSize: Int
        var blocks: Int
        /// Blocks whose mean differs by more than 8 / 16 steps in some channel.
        var blocksOver8: Int
        var blocksOver16: Int
        /// Mean absolute difference of the block means, over blocks and channels.
        var meanBlockDelta: Double
        /// Largest difference between two block means, in any channel.
        var maxBlockDelta: Double
        /// Blocks that show something in either capture: the block mean is
        /// more than `backgroundTolerance` steps, in some channel, from every
        /// corner block of its own capture (the background), or the two
        /// captures differ there by more than that. The denominator for a
        /// verdict on the shape; `blocks` counts the empty background too.
        var shapeBlocks: Int
        var backgroundTolerance: Double
    }

    private static let pixelDiffBlockSize = 8
    private static let pixelDiffBackgroundTolerance = 4.0

    /// Captures kept for a later job's `compareTo`, by job name.
    private static var keptCaptures: [String: (bytes: Data, width: Int, height: Int, bytesPerRow: Int)] = [:]
    /// Job names some job of the running plan compares against.
    private static var compareTargets: Set<String> = []

    private static func pixelDiff(_ a: Data, _ b: Data, width: Int, height: Int,
                                  bytesPerRow: Int, comparedTo: String) -> BenchPixelDiff? {
        guard a.count == b.count, bytesPerRow >= width * 4, a.count >= bytesPerRow * height else { return nil }
        var differing = 0, over16 = 0, maxDelta = 0
        var sum: UInt64 = 0
        let block = pixelDiffBlockSize
        let blocksWide = (width + block - 1) / block, blocksHigh = (height + block - 1) / block
        // Channel sums per block, for each capture.
        var sumsA = [Int](repeating: 0, count: blocksWide * blocksHigh * 3)
        var sumsB = sumsA
        a.withUnsafeBytes { (pa: UnsafeRawBufferPointer) in
            b.withUnsafeBytes { (pb: UnsafeRawBufferPointer) in
                for y in 0..<height {
                    var i = y * bytesPerRow
                    let blockRow = (y / block) * blocksWide
                    for x in 0..<width {
                        let k = (blockRow + x / block) * 3
                        sumsA[k] += Int(pa[i]); sumsA[k + 1] += Int(pa[i + 1]); sumsA[k + 2] += Int(pa[i + 2])
                        sumsB[k] += Int(pb[i]); sumsB[k + 1] += Int(pb[i + 1]); sumsB[k + 2] += Int(pb[i + 2])
                        // BGRX: the fourth byte is not colour.
                        let d0 = abs(Int(pa[i]) - Int(pb[i]))
                        let d1 = abs(Int(pa[i + 1]) - Int(pb[i + 1]))
                        let d2 = abs(Int(pa[i + 2]) - Int(pb[i + 2]))
                        let m = max(d0, max(d1, d2))
                        if m > 0 { differing += 1 }
                        if m > 16 { over16 += 1 }
                        if m > maxDelta { maxDelta = m }
                        sum += UInt64(d0 + d1 + d2)
                        i += 4
                    }
                }
            }
        }
        // The background of a capture is what its four corner blocks show.
        func blockMean(_ sums: [Int], _ bx: Int, _ by: Int) -> SIMD3<Double> {
            let count = Double(min(block, height - by * block) * min(block, width - bx * block))
            let k = (by * blocksWide + bx) * 3
            return SIMD3(Double(sums[k]), Double(sums[k + 1]), Double(sums[k + 2])) / count
        }
        let cornerBlocks = [(0, 0), (blocksWide - 1, 0), (0, blocksHigh - 1), (blocksWide - 1, blocksHigh - 1)]
        let cornersA = cornerBlocks.map { blockMean(sumsA, $0.0, $0.1) }
        let cornersB = cornerBlocks.map { blockMean(sumsB, $0.0, $0.1) }
        func offBackground(_ mean: SIMD3<Double>, _ corners: [SIMD3<Double>]) -> Double {
            corners.map { simd_reduce_max(simd_abs(mean - $0)) }.min() ?? 0
        }
        let tolerance = pixelDiffBackgroundTolerance
        var blocksOver8 = 0, blocksOver16 = 0, shapeBlocks = 0
        var blockDeltaSum = 0.0, maxBlockDelta = 0.0
        for by in 0..<blocksHigh {
            for bx in 0..<blocksWide {
                let meanA = blockMean(sumsA, bx, by), meanB = blockMean(sumsB, bx, by)
                let delta = simd_abs(meanA - meanB)
                let worst = simd_reduce_max(delta)
                blockDeltaSum += simd_reduce_add(delta)
                if worst > 8 { blocksOver8 += 1 }
                if worst > 16 { blocksOver16 += 1 }
                maxBlockDelta = max(maxBlockDelta, worst)
                if worst > tolerance || offBackground(meanA, cornersA) > tolerance
                    || offBackground(meanB, cornersB) > tolerance { shapeBlocks += 1 }
            }
        }
        let pixels = width * height
        let blocks = blocksWide * blocksHigh
        return BenchPixelDiff(comparedTo: comparedTo, pixels: pixels, differingPixels: differing,
                              pixelsOver16: over16, maxChannelDelta: maxDelta,
                              meanAbsDelta: pixels > 0 ? Double(sum) / Double(pixels * 3) : 0,
                              blockSize: block, blocks: blocks,
                              blocksOver8: blocksOver8, blocksOver16: blocksOver16,
                              meanBlockDelta: blocks > 0 ? blockDeltaSum / Double(blocks * 3) : 0,
                              maxBlockDelta: maxBlockDelta,
                              shapeBlocks: shapeBlocks, backgroundTolerance: tolerance)
    }
    #endif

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
        var colorFormat: String? = nil
        var buildConfiguration: String? = nil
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
            case "coneCoverageAAEnabled":        qc.coneCoverageAAEnabled = v != 0
            case "bakeStableShaderParameters":   qc.bakeStableShaderParameters = v != 0
            case "boundingSphereSkipEnabled":    qc.boundingSphereSkipEnabled = v != 0
            case "hitDistance":                  qc.hitDistance = v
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
            default: log("  WARN unknown QC override key '\(key)' — skipped")
            }
        }
        settings.qualityConfig = qc
        log("  applied QC override \(pairs.map { "\($0.0)=\($0.1)" }.joined(separator: ","))")
    }

    private static let recordsFrameTimes =
        ProcessInfo.processInfo.environment["THRESHOLD_BENCHMARK_FRAME_TIMES"] == "1"

    private static var buildConfigurationName: String {
        #if DEBUG
        "Debug"
        #else
        "Release"
        #endif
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

    /// The per-job axes the THRESHOLD_BENCHMARK_* variables set for a whole launch.
    private struct EnvJobAxes {
        var upscale: [String]
        var preAA: Bool?
        var convolution: ConvolutionEffect?
        var orbitDeg: Float?
        var waitLiterals: Bool

        @MainActor static let current: EnvJobAxes = {
            let env = ProcessInfo.processInfo.environment
            var convolution: ConvolutionEffect?
            if let json = env["THRESHOLD_BENCHMARK_CONVOLUTION"] {
                convolution = try? JSONDecoder().decode(ConvolutionEffect.self, from: Data(json.utf8))
                if convolution == nil { log("WARN THRESHOLD_BENCHMARK_CONVOLUTION is not a ConvolutionEffect") }
            }
            return EnvJobAxes(
                upscale: (env["THRESHOLD_BENCHMARK_UPSCALE"] ?? "").split(separator: ",").map(String.init),
                preAA: env["THRESHOLD_BENCHMARK_PREAA"].map { $0 != "0" },
                convolution: convolution,
                orbitDeg: env["THRESHOLD_BENCHMARK_ORBIT_DEG"].flatMap(Float.init),
                waitLiterals: env["THRESHOLD_BENCHMARK_WAIT_LITERALS"] == "1")
        }()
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
                    ablate: spec.ablate ?? d?.ablate,
                    upscale: spec.upscale ?? d?.upscale ?? EnvJobAxes.current.upscale,
                    preAA: spec.preAA ?? d?.preAA ?? EnvJobAxes.current.preAA,
                    convolution: spec.convolution ?? d?.convolution ?? EnvJobAxes.current.convolution,
                    orbitDeg: spec.orbitDeg ?? d?.orbitDeg ?? EnvJobAxes.current.orbitDeg,
                    waitLiterals: spec.waitLiterals ?? d?.waitLiterals ?? EnvJobAxes.current.waitLiterals))
                #if DEBUG
                out[out.count - 1].compareTo = spec.compareTo
                #endif
            }
        }
        return out
    }

    // MARK: - Run

    /// The colour target of this launch, echoed into plan results.
    private static var benchColorFormatName = "bgra8Unorm_srgb"

    static func run(appModel: AppModel) async {
        appModel.presetManager.refreshBundledPresets()
        // Benchmark scene resolution must not race the app's debounced startup
        // reload. Await the same off-main scan explicitly so every plan sees a
        // deterministic catalog without putting file I/O back on MainActor.
        await appModel.presetManager.loadPresetsNow()

        guard let device = MTLCreateSystemDefaultDevice() else { log("FATAL no Metal device"); exit(2) }

        // A benchmark launch has no window, so the system may treat it as an
        // idle background app part-way through a long plan. Declare the whole
        // run as latency-critical work the user asked for; the assertion ends
        // with the process. THRESHOLD_BENCHMARK_ACTIVITY=0 leaves it out.
        var benchmarkActivity: NSObjectProtocol?
        if ProcessInfo.processInfo.environment["THRESHOLD_BENCHMARK_ACTIVITY"] != "0" {
            benchmarkActivity = ProcessInfo.processInfo.beginActivity(
                options: [.userInitiated, .latencyCritical], reason: "Threshold benchmark run")
        }
        defer { if let benchmarkActivity { ProcessInfo.processInfo.endActivity(benchmarkActivity) } }
        log("activity assertion \(benchmarkActivity == nil ? "off" : "held")")

        // The shipping Mac and iOS view draws into rgba16Float; the harness
        // kept the 8-bit target its baselines were recorded with. "f16" times
        // (and captures) the shipping format, which also puts the MetalFX
        // spatial scaler in the HDR mode a real frame uses.
        let colorFormat: MTLPixelFormat =
            ProcessInfo.processInfo.environment["THRESHOLD_BENCHMARK_FORMAT"] == "f16" ? .rgba16Float : .bgra8Unorm_srgb
        benchColorFormatName = colorFormat == .rgba16Float ? "rgba16Float" : "bgra8Unorm_srgb"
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

        // Mirror the view's Coordinator so embedded-DE (.threshfx) scenes and
        // custom surface effects compile. Without the surface-effect preparer a
        // scene that carries one never applies, and the job would time the
        // scene loaded before it.
        appModel.prepareSurfaceEffectHandler =
            renderer.surfaceEffectPreparer(renderSettings: appModel.renderSettings)
        appModel.activateEmbeddedFormulaHandler =
            renderer.embeddedFormulaActivator(renderSettings: appModel.renderSettings)
        appModel.forceShaderRecompileHandler = renderer.shaderRecompiler(appModel: appModel)
        appModel.rendererStartupWarmupComplete = true

        // Native res + fragment full-march + armed step counter, so GPU cost and
        // "iterations to converge" are measured consistently (as PerfSweepRunner does).
        let settings = appModel.renderSettings
        settings.resolutionScale = 1.0
        settings.tileSize = 0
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
        } else if let planPath = BakeArmControl.planPath {
            await MacBakeBenchmark.run(planPath: planPath, appModel: appModel, renderer: renderer, settings: settings)
        } else if let planPath = env["THRESHOLD_BENCHMARK_PLAN"] {
            await runPlan(path: planPath, appModel: appModel, renderer: renderer, settings: settings)
        } else {
            await runEnvMode(appModel: appModel, renderer: renderer, settings: settings)
        }
        try? await Task.sleep(for: .milliseconds(200))
        exit(0)
    }

    // MARK: - Plan mode (one launch, scene × config matrix)

    static func benchmarkPresetCatalog(_ manager: PresetManager) -> [FractalPreset] {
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

        // Allocate benchmark targets and compile the active render path without
        // advancing the timeline or completing a cache bake.
        _ = renderer.renderBenchmarkFrame(
            appModel: appModel, width: cfg.width, height: cfg.height
        )

        log("animation '\(scene.name)' loops=\(loopCount) timeline=\(timelineFPS)Hz "
            + "duration=\(String(format: "%.3f", loopDuration))s "
            + "framesPerLoop=\(framesPerLoop) size=\(cfg.width)x\(cfg.height)")

        let pictureEvery = Int(env["THRESHOLD_BENCHMARK_ANIMATION_PNG_EVERY"] ?? "") ?? 0
        var records: [AnimationLoopRecord] = []
        for loopIndex in 1...loopCount {
            var gpu: [Double] = []
            var cpuSum = 0.0
            var stepSum = 0.0
            var stepCount = 0
            var measured = 0

            for frame in 0..<framesPerLoop {
                manager.update(deltaTime: 1.0 / timelineFPS)
                guard let metric = renderer.renderBenchmarkFrame(
                    appModel: appModel, width: cfg.width, height: cfg.height
                ) else { continue }
                measured += 1
                if metric.gpuMs > 0 {
                    gpu.append(metric.gpuMs)
                }
                if loopIndex == 1, pictureEvery > 0, frame % pictureEvery == 0, let dir = cfg.pngDir,
                   let picture = await renderer.captureBenchmarkBytes(appModel: appModel, width: cfg.width, height: cfg.height, waitForLiterals: false) {
                    _ = writePNG(bytes: picture.bytes, width: cfg.width, height: cfg.height, bytesPerRow: picture.bytesPerRow,
                                 to: (dir as NSString).appendingPathComponent(String(format: "frame%05d.png", frame)))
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
        #if DEBUG
        compareTargets = Set(jobs.compactMap { $0.compareTo })
        keptCaptures = [:]
        #endif

        var results: [BenchJobResult] = []
        var lastLoadedScene: String?
        // What the previous job pinned, so a same-scene job that DOESN'T
        // re-pin an axis can reload instead of silently measuring with the
        // previous job's overrides (a nil shadows/qc pair is an early-return
        // no-op, not a reset).
        var lastPinnedShadows: Bool?
        var lastPinnedQC: [(String, Float)] = []
        var lastPinnedConvolution: ConvolutionEffect?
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
                // A convolution override replaces the scene's own; only a
                // reload brings that back for a job that pins none.
                || (lastPinnedConvolution != nil && job.convolution == nil)
            lastPinnedShadows = job.shadows
            lastPinnedQC = job.qc
            lastPinnedConvolution = job.convolution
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
            colorFormat: benchColorFormatName,
            buildConfiguration: buildConfigurationName,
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
            // The load compiles an embedded formula or surface effect before it
            // applies, which can outlast any fixed sleep. Wait for the load
            // itself, then confirm this scene is the one in effect: a job must
            // never time whatever the previous job left on screen.
            await appModel.staticSceneLoadTask?.value
            guard appModel.activeResetPreset?.id == preset.id else {
                log("FATAL scene '\(job.scene)' did not apply (active: '\(appModel.activeResetPreset?.name ?? "none")') — job '\(job.name)' skipped")
                return nil
            }
            // Let the (snapped) apply + the renderer's exponential camera
            // smoothers settle before warmup.
            try? await Task.sleep(for: .seconds(job.settleSeconds))
        }

        // Re-pin every config axis after the scene's own values applied.
        if let s = job.shadows { settings.shadowsEnabled = s; log("  forced shadows=\(s)") }
        applyQCOverride(job.qc, to: settings)
        if let effect = job.convolution {
            settings.convolutionEffect = effect
            let applied = settings.convolutionEffect
            log("  convolution \(applied.kernelSize)x\(applied.kernelSize) active=\(applied.isActive) "
                + "taps=\(applied.usesTapList ? applied.taps.count : applied.kernelSize * applied.kernelSize) "
                + "combine=\(applied.combine.rawValue)"
                + (applied.parsedKernel.error.map { " ERROR \($0)" } ?? ""))
        }
        ViewportRenderer.benchForcedAntialias = job.preAA
        if let preAA = job.preAA { log("  forced pre-upscale antialiasing=\(preAA)") }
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
        let waitForLiterals = job.waitLiterals
            && !ViewportRenderer.benchSkipsConstant("parameterLiterals")
            && settings.qualityConfig.bakeStableShaderParameters
        var specializationFrames = 0
        repeat {
            _ = renderer.renderBenchmarkFrame(appModel: appModel, width: job.width, height: job.height)
            specializationFrames += 1
            if appModel.isUsingSpecializedPipeline && (!waitForLiterals || renderer.usingParameterLiterals) { break }
            try? await Task.sleep(for: .milliseconds(50))
        } while CACurrentMediaTime() < specializedDeadline
        log("  specialized pipeline \(appModel.isUsingSpecializedPipeline ? "ready" : "NOT READY (measuring the generic pipeline)") "
            + "after \(specializationFrames) frame(s)"
            + (ViewportRenderer.benchDeviceParity ? " [device parity]" : "")
            + " \(renderer.scenePipelineKey ?? "")")
        if waitForLiterals && !renderer.usingParameterLiterals {
            log("  parameter-literal pipeline missed the warmup deadline")
        }

        // Optional camera motion: a fixed model rotation per frame, so the pose
        // of every frame (and of the capture) is the same in every launch.
        let orbitStep = job.orbitDeg.map { simd_quatf(angle: $0 * .pi / 180, axis: SIMD3<Float>(0, 1, 0)) }
        func advanceOrbit() {
            guard let orbitStep else { return }
            settings.worldRotation = simd_normalize(orbitStep * settings.worldRotation)
        }
        if let orbitDeg = job.orbitDeg { log("  orbit \(orbitDeg)° per frame") }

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
        var literalFrames = 0
        for _ in 0..<job.frames {
            advanceOrbit()
            guard let m = renderer.renderBenchmarkFrame(appModel: appModel,
                                                        width: job.width, height: job.height) else { continue }
            measured += 1
            if !appModel.isUsingSpecializedPipeline { genericFrames += 1 }
            if renderer.usingParameterLiterals { literalFrames += 1 }
            if m.gpuMs > 0 { gpu.append(m.gpuMs) }
            cpuSum += m.cpuEncodeMs
            if m.avgSteps > 0 { stepSum += m.avgSteps; stepN += 1 }
            if m.allRaySteps > 0 {
                allRayStepSum += m.allRaySteps; allRayStepN += 1
                missStepSum += m.missSteps; marchedMissSum += m.marchedMisses
            }
        }
        let literalStats = renderer.parameterLiteralStatistics
        log("  parameter literals active on \(literalFrames)/\(measured) measured frames "
            + "(\(literalStats.builds) build requests, \(literalStats.failures) failures this session)")
        if genericFrames > 0 {
            log("  WARN \(genericFrames)/\(measured) measured frame(s) used the generic pipeline")
        }

        let rec = makeRecord(preset: preset, gpu: gpu,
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

        // Time the shipping upscale chain for each "mode@scale" at this job's
        // output size. "resolve" is Off with the resolve pass in the timing.
        var upscaleResults: [BenchUpscaleResult] = []
        for spec in job.upscale {
            let parts = spec.split(separator: "@")
            let throughResolve = parts.first == "resolve"
            guard parts.count == 2, let scale = Float(parts[1]),
                  let mode = throughResolve ? .off : MetalFXModeSetting.Mode(rawValue: String(parts[0])) else {
                log("  WARN bad upscale spec '\(spec)' (want temporal|spatial|off|resolve@scale)")
                continue
            }
            // temporal@1 is native-resolution temporal antialiasing.
            let wanted = mode == .off || (scale >= 0.985 && mode != .temporal) ? "Direct" : mode.title
            func frame() -> (gpuMs: Double, path: String, inputWidth: Int, inputHeight: Int)? {
                renderer.renderUpscaleBenchmarkFrame(appModel: appModel, width: job.width, height: job.height,
                                                     mode: mode, scale: scale, throughResolve: throughResolve)
            }
            // Scalers and the passes around them build in the background; wait
            // for the requested path with nothing still compiling.
            let ready = CACurrentMediaTime() + 30
            var path = ""
            repeat {
                path = frame()?.path ?? ""
                if path == wanted { break }
                try? await Task.sleep(for: .milliseconds(50))
            } while CACurrentMediaTime() < ready
            for _ in 0..<job.warmup {
                advanceOrbit()
                _ = frame()
            }
            var times: [Double] = []
            var series: [Double] = []
            var inputSize = (width: 0, height: 0)
            for _ in 0..<job.frames {
                advanceOrbit()
                if let m = frame(), m.gpuMs > 0 {
                    times.append(m.gpuMs)
                    series.append(m.gpuMs)
                    path = m.path
                    inputSize = (m.inputWidth, m.inputHeight)
                }
            }
            times.sort()
            let avg = times.reduce(0, +) / Double(max(times.count, 1))
            if path != wanted { log("  WARN upscale \(spec) measured path '\(path)', wanted '\(wanted)'") }
            log(String(format: "  upscale %@ → path %@  %dx%d  gpu avg %.2fms  min %.2fms  p95 %.2fms  (%d frames)",
                       String(spec), path, inputSize.width, inputSize.height,
                       avg, times.first ?? 0, percentile(times, 0.95), times.count))
            upscaleResults.append(BenchUpscaleResult(
                spec: spec, path: path, inputWidth: inputSize.width, inputHeight: inputSize.height,
                frames: times.count, gpuMsAvg: avg, gpuMsMin: times.first ?? 0,
                gpuMsP50: percentile(times, 0.5), gpuMsP95: percentile(times, 0.95), gpuMsMax: times.last ?? 0,
                frameMs: recordsFrameTimes ? series : nil))
            if let dir = pngDir {
                settings.benchFreezeAnimationPhases()
                let frames = ProcessInfo.processInfo.environment["THRESHOLD_BENCHMARK_UPSCALE_FRAMES"].flatMap(Int.init) ?? 16
                let file = "\(job.name.replacingOccurrences(of: "/", with: "_"))-\(spec).png"
                let target = (dir as NSString).appendingPathComponent(file)
                try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
                if let cap = renderer.captureUpscaleBenchmarkBytes(appModel: appModel, width: job.width, height: job.height,
                                                                   mode: mode, scale: scale, frames: frames,
                                                                   beforeFrame: advanceOrbit),
                   writePNG(bytes: cap.bytes, width: job.width, height: job.height,
                            bytesPerRow: cap.bytesPerRow, to: target) {
                    log("  wrote \(target) (path \(cap.path))")
                } else {
                    log("  PNG capture FAILED for upscale \(spec)")
                }
            }
        }

        var pngPath: String?
        #if DEBUG
        var pixelDiffResult: BenchPixelDiff?
        if let other = job.compareTo, pngDir == nil {
            log("  WARN compareTo '\(other)' needs png on job '\(job.name)'")
        }
        #endif
        if let dir = pngDir {
            // Pin the phase accumulators again right before capture (they resume
            // integrating during the measurement frames).
            settings.benchFreezeAnimationPhases()
            advanceOrbit()
            if let cap = await renderer.captureBenchmarkBytes(appModel: appModel, width: job.width,
                                                              height: job.height, waitForLiterals: waitForLiterals) {
                let safe = job.name.replacingOccurrences(of: "/", with: "_")
                let path = (dir as NSString).appendingPathComponent("\(safe).png")
                try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
                if writePNG(bytes: cap.bytes, width: job.width, height: job.height,
                            bytesPerRow: cap.bytesPerRow, to: path) {
                    pngPath = path
                    log("  wrote \(path) (parameter literals \(renderer.usingParameterLiterals ? "on" : "off"))")
                } else {
                    log("  PNG write FAILED for '\(job.name)'")
                }
                #if DEBUG
                if compareTargets.contains(job.name) {
                    keptCaptures[job.name] = (cap.bytes, job.width, job.height, cap.bytesPerRow)
                }
                if let other = job.compareTo {
                    if let kept = keptCaptures[other], kept.width == job.width, kept.height == job.height,
                       kept.bytesPerRow == cap.bytesPerRow,
                       let diff = pixelDiff(cap.bytes, kept.bytes, width: job.width, height: job.height,
                                            bytesPerRow: cap.bytesPerRow, comparedTo: other) {
                        pixelDiffResult = diff
                        log("  pixel diff vs '\(other)': \(diff.differingPixels)/\(diff.pixels) px differ, "
                            + "\(diff.pixelsOver16) by more than 16, max channel delta \(diff.maxChannelDelta), "
                            + String(format: "mean abs delta %.4f", diff.meanAbsDelta))
                        log("  block diff (\(diff.blockSize)x\(diff.blockSize) means): \(diff.blocksOver16)/\(diff.blocks) blocks "
                            + "off by more than 16, \(diff.blocksOver8) by more than 8, "
                            + String(format: "mean %.4f, max %.2f", diff.meanBlockDelta, diff.maxBlockDelta)
                            + "; \(diff.shapeBlocks) blocks are not background in at least one")
                    } else {
                        log("  WARN compareTo '\(other)': no capture of the same size from an earlier job")
                    }
                }
                #endif
            } else { log("  PNG capture FAILED for '\(job.name)'") }
        }

        let measuredResult = BenchJobResult(
            name: job.name,
            scene: job.scene,
            config: BenchJobConfigEcho(
                frames: job.frames, warmup: job.warmup,
                width: job.width, height: job.height,
                settleSeconds: job.settleSeconds,
                shadows: job.shadows,
                qc: Dictionary(uniqueKeysWithValues: job.qc),
                params: Dictionary(uniqueKeysWithValues: job.params.map { (String($0.0), $0.1) }),
                ablate: job.ablate,
                upscale: job.upscale.isEmpty ? nil : job.upscale,
                preAA: job.preAA,
                convolution: job.convolution,
                orbitDeg: job.orbitDeg,
                waitLiterals: job.waitLiterals),
            metrics: rec,
            upscale: upscaleResults.isEmpty ? nil : upscaleResults,
            frameMs: recordsFrameTimes ? gpu : nil,
            literalFrames: literalFrames,
            png: pngPath)
        #if DEBUG
        var result = measuredResult
        result.pixelDiff = pixelDiffResult
        return result
        #else
        return measuredResult
        #endif
    }

    static func resolvePreset(named name: String, in all: [FractalPreset]) -> FractalPreset? {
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
                ablate: nil,
                upscale: EnvJobAxes.current.upscale,
                preAA: EnvJobAxes.current.preAA,
                convolution: EnvJobAxes.current.convolution,
                orbitDeg: EnvJobAxes.current.orbitDeg,
                waitLiterals: EnvJobAxes.current.waitLiterals)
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

    /// Encode BGRA8 (sRGB) bytes to a PNG file. Returns true on success.
    private static func writePNG(bytes: Data, width: Int, height: Int, bytesPerRow: Int, to path: String) -> Bool {
        guard let cs = CGColorSpace(name: CGColorSpace.sRGB),
              let provider = CGDataProvider(data: bytes as CFData) else { return false }
        // Captures arrive as sRGB BGRA8 (benchReadBGRA8) → byteOrder32Little + skip-first alpha.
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
