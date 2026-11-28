//
//  PerfLog.swift
//  Threshold
//
//  Per-build performance log (Vision Pro focus). A deterministic scene sweep
//  (see PerfSweepRunner) measures the renderer on-device and appends one record
//  per run to Documents/PerfLog/perf-log.jsonl (+ a human-readable perf-log.md).
//  Pull those off-device via the Files app / iCloud Drive and append them to the
//  repo's tracked Threshold/PERF_LOG.jsonl + PERF_LOG.md to track perf across
//  builds. GPU/CPU numbers are only meaningful on a real device, never the
//  Simulator.
//

import Foundation
import Synchronization

// MARK: - Build identity

/// Runtime build identity for stamping perf records. `gitSHA`/`gitDirty` come
/// from the bundled GitStamp.plist resource written by the "Stamp Git SHA" build
/// phase, with Info.plist as a compatibility fallback.
enum BuildStamp {
    static var gitSHA: String {
        (stampValue("GitSHA") ?? Bundle.main.object(forInfoDictionaryKey: "GitSHA") as? String).flatMap {
            $0.isEmpty ? nil : $0
        } ?? "unknown"
    }
    static var gitDirty: Bool {
        (stampValue("GitDirty") ?? Bundle.main.object(forInfoDictionaryKey: "GitDirty") as? String) == "YES"
    }
    static var marketingVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
    }
    static var buildNumber: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
    }
    static var deviceModel: String {
        var info = utsname()
        uname(&info)
        let machine = withUnsafeBytes(of: &info.machine) { raw -> String in
            let ptr = raw.baseAddress!.assumingMemoryBound(to: CChar.self)
            return String(cString: ptr)
        }
        return machine.isEmpty ? "unknown" : machine
    }
    static var osVersion: String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
    }

    private static func stampValue(_ key: String) -> String? {
        guard let url = Bundle.main.url(forResource: "GitStamp", withExtension: "plist"),
              let data = try? Data(contentsOf: url),
              let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
              let dict = plist as? [String: String] else {
            return nil
        }
        return dict[key]
    }
}

// MARK: - Record schema

/// Timing excludes per-hit GPU atomics; iteration runs intentionally include them.
enum PerfMeasurementMode: String, Codable, CaseIterable, Sendable {
    case timing
    case iterations
    var label: String { self == .timing ? "Frame timing" : "March steps" }
    var collectsIterations: Bool { self == .iterations }
}

/// One swept scene's measured stats.
///
/// **Headline metric: `iterationsAvg`** — the average number of raymarch steps a
/// ray took to converge. Unlike GPU ms (which drifts with thermals / device /
/// OS), this is a deterministic, hardware-independent measure of how much work
/// the distance-field march does, so it's the right signal for tracking the
/// raymarcher's cost across builds. GPU ms / FPS are kept as secondary context.
struct PerfSceneRecord: Codable, Sendable {
    var name: String
    var fractalType: Int
    var frames: Int
    var holdSeconds: Double

    /// Average march iterations to converge — the primary cross-build metric.
    var iterationsAvg: Double

    var gpuMsAvg: Double
    var gpuMsMin: Double
    var gpuMsMax: Double
    var gpuMsP95: Double

    var fpsAvg: Double
    var fpsMin: Double
    var cpuEncodeMsAvg: Double

    var renderPath: String
    var drawableWidth: Int
    var drawableHeight: Int
    var tileSize: Int
    var iters: Int
    var raySteps: Int
    var views: Int
    // Optional additions preserve decoding of earlier performance logs.
    var renderQuality: Float? = nil
    var physicalWidth: Int? = nil
    var physicalHeight: Int? = nil
    var snapshotAgeMsAvg: Double? = nil
    var inFlightWaitMsAvg: Double? = nil
    var cpuEncodeMsP95: Double? = nil
    var configurationStable: Bool? = nil
    var iterationCountersEnabled: Bool? = nil
    var gpuAllocatedBytesPeak: UInt64? = nil
    var fragmentSpecializationKey: String? = nil
    var pipelineVariant: String? = nil
    /// Physical (shaded) pixels summed over both eyes' rate-map layers.
    var physicalPixels: Int? = nil
    /// Per-pass GPU ms (stage-boundary counters; see GPUPassTimer), keyed by
    /// pass label ("scene", "marchGuideReduce", "portal"). Absent when the
    /// device cannot sample at stage boundaries.
    var passGPUMsAvg: [String: Double]? = nil
    var passGPUMsP95: [String: Double]? = nil
    /// Times `queryNextFrame()` found the compositor frame pool empty during
    /// the hold (each one a ~0.75 ms render-loop back-off).
    var emptyFrameQueries: Int? = nil
    /// Render-quality probe records seen during the hold (the latest record
    /// before the hold first, then one per change, at most ~1 Hz).
    var renderProbes: [RenderQualityProbeRecord]? = nil
}

// MARK: - Render-quality probe (Vision Pro)

/// One compact snapshot of what the compositor actually gave the renderer for
/// a render-quality step. Emitted on change (requested quality, drawable
/// geometry, rate-map variation), at most ~1 Hz, to the unified log
/// (subsystem com.puppypower.Threshold, category RenderProbe) and, during a
/// Performance Sweep, into each scene's `renderProbes`.
struct RenderQualityProbeRecord: Codable, Equatable, Sendable {
    /// Seconds since the renderer started.
    var t: Double
    /// Last value pushed to `layerRenderer.renderQuality`.
    var requestedQuality: Float
    /// `layerRenderer.renderQuality` read back: tells whether the getter
    /// reports the target or the compositor's ramped value (UNVERIFIED).
    var layerQuality: Float?
    /// Governor output this frame, and the user's slider (its ceiling).
    var governorQuality: Float
    var ceiling: Float
    var adaptive: Bool
    /// Drawable color texture [width, height, arrayLength].
    var colorTexture: [Int]
    /// Physical (shaded) size per rate-map layer (one per eye), [w, h].
    var physical: [[Int]]
    /// `rasterizationRateMap.screenSize` per map, [w, h].
    var screen: [[Int]]
    /// `textureMap.viewport` per view, [x, y, w, h].
    var viewports: [[Int]]
    /// Sum of `physical` (the governor's pixel count).
    var physicalPixels: Int
    /// Rate-map signature checks (physical size + screen->physical mapping of
    /// a few probe points, every 30 frames) that changed while the quality and
    /// physical size held: nonzero means the foveation map follows gaze.
    var rateMapChanges: Int
    var rateMapChecks: Int
    /// `MTLDevice.currentAllocatedSize`, MiB.
    var gpuAllocatedMB: Double
    /// `queryNextFrame()` nil returns since the previous record.
    var emptyFrameQueries: Int
    var governor: AdaptiveRenderQualityDiagnostics?
}

/// Platform facts the perf log needs once per run. Written by the layer
/// configuration and the renderer as they learn them; read by the sweep.
struct RenderPlatformCapabilities: Codable, Equatable, Sendable {
    /// `LayerRenderer.Capabilities.defaultRenderQuality` (visionOS 26+).
    var defaultRenderQuality: Float?
    /// `configuration.maxRenderQuality` set at layer creation.
    var maxRenderQuality: Float?
    var foveationEnabled: Bool?
    /// `MTLFXSpatialScalerDescriptor.supportsDevice` (the only MetalFX
    /// scaler on visionOS 27.2).
    var spatialScalerSupported: Bool?
    /// `supportsCounterSampling(.atStageBoundary)`: per-pass GPU timing.
    var stageBoundaryCounterSampling: Bool?

    private static let store = Mutex(RenderPlatformCapabilities())

    static var current: RenderPlatformCapabilities { store.withLock { $0 } }

    static func update(_ body: (inout RenderPlatformCapabilities) -> Void) {
        store.withLock { body(&$0) }
    }
}

/// Decides when the render loop emits a `RenderQualityProbeRecord`: when the
/// cheap per-frame key changes, at most once per `minimumInterval` (a change
/// inside the window is emitted when it opens), and when the rate-map
/// signature check is due (every `signatureInterval` frames). Pure logic so
/// the throttle is testable off-device.
struct RenderQualityProbeState: Sendable {
    /// Fields whose change warrants a record. Fixed-size (no heap) because it
    /// is built every frame; Vision Pro renders two views, so the first two
    /// layers/views are compared (the record itself lists all of them).
    struct Key: Equatable, Sendable {
        var requestedQuality: Float
        /// Color texture width, height, array length.
        var colorTexture: SIMD3<Int>
        /// Physical size of layers 0 and 1 (w0, h0, w1, h1).
        var physical: SIMD4<Int>
        /// First rate map's screen size.
        var screen: SIMD2<Int>
        /// Viewports of views 0 and 1 (x, y, w, h each).
        var viewports: SIMD8<Int>
        var rateMapVaries: Bool
    }

    static let minimumInterval: Double = 1.0
    static let signatureInterval = 30

    private var lastKey: Key?
    private var lastEmit = -Double.infinity
    private var framesUntilSignature = 0
    private var lastSignature: [Double]?
    private var signatureKey: Key?
    private(set) var rateMapChanges = 0
    private(set) var rateMapChecks = 0
    /// Accumulated between records.
    private(set) var emptyFrameQueries = 0

    /// True on the frames the caller should compute the rate-map signature.
    mutating func signatureDue() -> Bool {
        guard framesUntilSignature <= 0 else {
            framesUntilSignature -= 1
            return false
        }
        framesUntilSignature = Self.signatureInterval - 1
        return true
    }

    /// Compare a fresh signature with the previous one taken under the same
    /// quality and physical size (`key`). A change there is gaze-dependent
    /// foveation; a change of key just restarts the comparison.
    mutating func recordSignature(_ signature: [Double], key: Key) {
        defer {
            lastSignature = signature
            signatureKey = key
        }
        guard let lastSignature, let signatureKey,
              signatureKey.requestedQuality == key.requestedQuality, signatureKey.physical == key.physical else { return }
        rateMapChecks += 1
        if lastSignature != signature { rateMapChanges += 1 }
    }

    mutating func noteEmptyFrameQueries(_ count: Int) {
        emptyFrameQueries += max(0, count)
    }

    /// Whether to emit a record for `key` now. On true the change state and
    /// the empty-query count restart.
    mutating func shouldEmit(_ key: Key, now: Double) -> Bool {
        guard key != lastKey, now - lastEmit >= Self.minimumInterval else { return false }
        lastKey = key
        lastEmit = now
        return true
    }

    /// Empty-frame queries since the previous record; resets the count.
    mutating func takeEmptyFrameQueries() -> Int {
        defer { emptyFrameQueries = 0 }
        return emptyFrameQueries
    }
}

/// The raymarch acceleration techniques active during a run, recorded as its own
/// section so iteration averages are interpretable: a drop in `iterationsAvg`
/// across builds only means something against the same technique config.
struct PerfRaymarchConfig: Codable, Sendable {
    var baseFractalIterations: Int
    var baseMaxRaySteps: Int
    var tileSize: Int
    var overRelaxationMax: Double
    var coneMarchStrength: Double
    var distanceLODStrength: Double
    var smartAdvanceEnabled: Bool
    var shadowsEnabled: Bool
    var boundingSphereSkipEnabled: Bool

    /// One-line human summary for the markdown log.
    var summary: String {
        func pct(_ v: Double) -> String { v < 0.005 ? "off" : "\(Int((v * 100).rounded()))%" }
        return "tile=\(tileSize) iters=\(baseFractalIterations) steps=\(baseMaxRaySteps) "
            + "overRelax=\(String(format: "%.2f", overRelaxationMax)) cone=\(pct(coneMarchStrength)) "
            + "lod=\(pct(distanceLODStrength)) smartAdv=\(smartAdvanceEnabled ? "on" : "off") "
            + "shadows=\(shadowsEnabled ? "on" : "off") "
            + "boundSphere=\(boundingSphereSkipEnabled ? "on" : "off")"
    }
}

/// One benchmark run = one build's perf snapshot across the swept scenes.
struct PerfRunRecord: Codable, Sendable {
    var schemaVersion: Int = 1
    var capturedAt: String          // ISO-8601 UTC
    var gitSHA: String
    var gitDirty: Bool
    var marketingVersion: String
    var buildNumber: String
    var deviceModel: String
    var osVersion: String
    var raymarch: PerfRaymarchConfig
    var scenes: [PerfSceneRecord]
    var measurementMode: PerfMeasurementMode? = nil
    var buildConfiguration: String? = nil
    var platform: RenderPlatformCapabilities? = nil

    /// A compact human-readable block for PERF_LOG.md.
    var markdownSummary: String {
        let dirtyTag = gitDirty ? "+dirty" : ""
        var lines = [
            "## \(capturedAt) · build \(buildNumber) · \(gitSHA)\(dirtyTag) · \(deviceModel) \(osVersion)",
            "",
            "_raymarch: \(raymarch.summary)_",
            "_measurement: \(measurementMode?.label ?? "Legacy / unspecified") · build: \(buildConfiguration ?? "unspecified")_",
            "",
            "| scene | iters avg | gpu avg | gpu p95 | fps avg | fps min | path |",
            "|---|---|---|---|---|---|---|",
        ]
        for s in scenes {
            lines.append(String(
                format: "| %@ | %@ | %.1f | %.1f | %.0f | %.0f | %@ |",
                s.name, s.iterationCountersEnabled == false ? "—" : String(format: "%.1f", s.iterationsAvg), s.gpuMsAvg, s.gpuMsP95, s.fpsAvg, s.fpsMin, s.renderPath))
        }
        // Per-pass GPU split, when the device sampled it.
        for s in scenes {
            guard let passes = s.passGPUMsAvg, !passes.isEmpty else { continue }
            let split = passes.sorted { $0.key < $1.key }
                .map { String(format: "%@ %.2f", $0.key, $0.value) }
                .joined(separator: " · ")
            lines.append("_\(s.name) passes (ms avg): \(split)_")
        }
        lines.append("")
        return lines.joined(separator: "\n")
    }
}

extension PerfRaymarchConfig {
    init(from q: QualityConfig) {
        self.init(
            baseFractalIterations: q.baseFractalIterations,
            baseMaxRaySteps: q.baseMaxRaySteps,
            tileSize: q.tileSize,
            overRelaxationMax: Double(q.overRelaxationMax),
            coneMarchStrength: Double(q.coneMarchStrength),
            distanceLODStrength: Double(q.distanceLODStrength),
            smartAdvanceEnabled: q.smartAdvanceEnabled,
            shadowsEnabled: q.shadowsEnabled,
            boundingSphereSkipEnabled: q.boundingSphereSkipEnabled)
    }
}

// MARK: - File sink

enum PerfLog {
    /// Appends a run to Documents/PerfLog/{perf-log.jsonl, perf-log.md}.
    /// Returns the JSONL file path (for surfacing in the UI), or nil on failure.
    @discardableResult
    static func write(_ run: PerfRunRecord) -> String? {
        let fm = FileManager.default
        guard let docs = try? fm.url(for: .documentDirectory, in: .userDomainMask,
                                     appropriateFor: nil, create: true) else { return nil }
        let dir = docs.appendingPathComponent("PerfLog", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)

        let jsonlURL = dir.appendingPathComponent("perf-log.jsonl")
        let mdURL = dir.appendingPathComponent("perf-log.md")

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(run),
              let jsonLine = String(data: data, encoding: .utf8) else { return nil }

        append(jsonLine + "\n", to: jsonlURL)
        append(run.markdownSummary + "\n", to: mdURL)
        return jsonlURL.path
    }

    /// Append text to a file, creating it (with a header for the .md) if absent.
    private static func append(_ text: String, to url: URL) {
        let fm = FileManager.default
        if !fm.fileExists(atPath: url.path) {
            let header = url.pathExtension == "md"
                ? "# Threshold — Vision Pro Performance Log\n\nOne block per benchmark run. GPU ms is the headline metric (lower = faster).\n\n"
                : ""
            try? (header).data(using: .utf8)?.write(to: url)
        }
        guard let handle = try? FileHandle(forWritingTo: url) else { return }
        defer { try? handle.close() }
        handle.seekToEndOfFile()
        if let data = text.data(using: .utf8) { handle.write(data) }
    }
}
