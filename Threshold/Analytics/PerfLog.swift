//
//  PerfLog.swift
//  Threshold
//
//  Per-build performance log (Vision Pro focus). A deterministic scene sweep
//  (see PerfSweepRunner) measures the renderer on-device and appends one record
//  per run to Documents/PerfLog/perf-log.jsonl (+ a human-readable perf-log.md).
//  Pull those off-device via the Files app / iCloud Drive and append them to the
//  repo's tracked PERF_LOG.jsonl (repo root) to track perf across
//  builds. GPU/CPU numbers are only meaningful on a real device, never the
//  Simulator.
//

import Foundation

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
    /// Mac harness `THRESHOLD_BENCHMARK_UPSCALE` captures, one per requested
    /// mode@scale (nil, and absent from the JSON, when none were requested).
    var upscale: [PerfUpscaleRecord]? = nil
}

/// One upscaler capture of a benchmark scene: the same pose rendered through
/// temporal / spatial / basic at a render scale. Timing and counters cover the
/// capture's measured frames (second half of the accumulation run).
struct PerfUpscaleRecord: Codable, Sendable {
    var mode: String
    var scale: Float
    /// "ok", "refused" (temporal would march above the requested scale),
    /// "failed" (scaler not ready / encode failure) or "png-failed".
    var status: String
    var colorFormat: String
    var inputWidth: Int? = nil
    var inputHeight: Int? = nil
    var measuredFrames: Int? = nil
    /// Whole-frame GPU time: raymarch + motion + upscaler + blit.
    var gpuMsAvg: Double? = nil
    var gpuMsMin: Double? = nil
    /// Primary-march steps per hit ray (input-resolution rays).
    var iterationsAvg: Double? = nil
    /// `THRESHOLD_BENCHMARK_ALL_STEPS=1` only: evaluations per ray over every
    /// input pixel, rays that missed after marching, and evaluations per miss.
    var allRayStepsAvg: Double? = nil
    var marchedMissesAvg: Double? = nil
    var missStepsAvg: Double? = nil
    var png: String? = nil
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

    /// A compact human-readable block for the on-device perf-log.md.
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
