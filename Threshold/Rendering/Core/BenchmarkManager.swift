//
//  BenchmarkManager.swift
//  Threshold
//
//  Per-scene performance accumulator for the benchmark sweep (PerfSweepRunner).
//  `recordSample` is fed every frame from the render completion thread (via
//  RendererRenderSupport.recordFramePerf); begin/endScene are driven from the
//  MainActor sweep. Release-safe: when no sweep is active the hot path costs one
//  bool read. Produces a `PerfSceneRecord` per scene for the per-build perf log.
//

import Foundation
import os
import Synchronization

final class BenchmarkManager: @unchecked Sendable {
    static let shared = BenchmarkManager()

    private let capturing = Atomic<Bool>(false)
    private let collecting = Atomic<Bool>(false)
    private let liveMeasurement = Atomic<Bool>(false)

    /// Atomic hints avoid data races without taking the accumulation lock on
    /// ordinary frames. Accumulator ownership still uses the lock below.
    private(set) var isCapturing: Bool {
        get { capturing.load(ordering: .relaxed) }
        set { capturing.store(newValue, ordering: .relaxed) }
    }

    /// When true the renderer enables the in-kernel iteration counter (binds the
    /// counter buffer + sets the uniform flag) so "iterations to converge" is only
    /// measured during a sweep.
    var collectIterations: Bool {
        get { collecting.load(ordering: .relaxed) }
        set { collecting.store(newValue, ordering: .relaxed) }
    }

    /// Continuous "steps to converge" profiling driven by the Performance ▸ Metrics
    /// dashboard toggle, independent of a benchmark sweep. Arms the same in-kernel
    /// counter so the average is surfaced live to RenderMetrics.avgStepsPerPixel.
    /// Default off: the per-hit-ray atomics add GPU cost that would distort the
    /// frame-time reading shown beside it, so the user opts in to measure.
    var liveStepMeasurement: Bool {
        get { liveMeasurement.load(ordering: .relaxed) }
        set { liveMeasurement.store(newValue, ordering: .relaxed) }
    }

    /// The renderer arms the iteration counter (binds the buffer + sets
    /// `benchCollectSteps`) whenever a sweep OR the live dashboard wants it.
    var shouldCollectSteps: Bool { collectIterations || liveStepMeasurement }

    private var lock = os_unfair_lock()
    private var accum: SceneAccum?

    private struct SceneAccum {
        let name: String
        let fractalType: Int
        var sceneGeneration: UInt64?
        var expectedRenderQuality: Float?
        var expectedIterationCollection: Bool?
        var iterationCollection: Bool?
        var gpuAllocatedBytesPeak: UInt64?
        var fragmentSpecializationKey: String?
        var pipelineVariant: String?
        var frames = 0
        var gpu: [Double] = []           // all GPU-ms samples, for percentiles
        var totalCPU = 0.0
        var totalFrame = 0.0
        var fpsMin = Double.greatestFiniteMagnitude
        // Average march iterations to converge — the headline metric. Summed as
        // per-frame averages (the GPU counter is read back once per frame).
        var iterSum = 0.0
        var iterFrames = 0
        // Latest render context (identical every frame within a scene).
        var renderPath = "—"
        var drawableWidth = 0
        var drawableHeight = 0
        var tileSize = 0
        var iters = 0
        var raySteps = 0
        var views = 0
        var quality: Float?
        var physicalWidth: Int?
        var physicalHeight: Int?
        var snapshotAge = 0.0
        var inFlightWait = 0.0
        var cpu: [Double] = []
        var configurationStable = true
        var physicalPixels: Int?
        var emptyFrameQueries = 0
        var passGPU: [String: [Double]] = [:]
        var probes: [RenderQualityProbeRecord] = []
    }

    /// Probe records kept per scene; a hold of a few seconds at ~1 Hz on
    /// change stays far below it, a runaway emitter cannot grow the log.
    static let maxProbesPerScene = 32
    /// The latest probe record, so every scene starts with the geometry it was
    /// measured at even when nothing changes during its hold.
    private var latestProbe: RenderQualityProbeRecord?

    /// Start accumulating frames for a scene. Called after the scene has settled.
    func beginScene(name: String, fractalType: Int, sceneGeneration: UInt64? = nil,
                    expectedRenderQuality: Float? = nil, expectedIterationCollection: Bool? = nil) {
        os_unfair_lock_lock(&lock); defer { os_unfair_lock_unlock(&lock) }
        accum = SceneAccum(name: name, fractalType: fractalType, sceneGeneration: sceneGeneration,
                           expectedRenderQuality: expectedRenderQuality, expectedIterationCollection: expectedIterationCollection)
        if let latestProbe { accum!.probes.append(latestProbe) }
        isCapturing = true
    }

    /// Fed by the visionOS render loop whenever it emits a probe record (on
    /// change, at most ~1 Hz), capturing or not.
    func recordProbe(_ record: RenderQualityProbeRecord) {
        os_unfair_lock_lock(&lock); defer { os_unfair_lock_unlock(&lock) }
        latestProbe = record
        guard accum != nil, accum!.probes.count < Self.maxProbesPerScene else { return }
        accum!.probes.append(record)
    }

    /// Fed once per rendered frame from the render thread while a scene is active.
    func recordSample(gpuMs: Double?, cpuMs: Double, frameTimeMs: Double,
                      iterationsAvg: Double? = nil,
                      renderPath: String, drawableWidth: Int, drawableHeight: Int,
                      tileSize: Int, iters: Int, raySteps: Int, views: Int,
                      sceneGeneration: UInt64? = nil, renderQuality: Float? = nil,
                      physicalWidth: Int? = nil, physicalHeight: Int? = nil,
                      snapshotAgeMs: Double = 0, inFlightWaitMs: Double = 0,
                      iterationCollection: Bool? = nil, gpuAllocatedBytes: UInt64? = nil,
                      fragmentSpecializationKey: String? = nil, pipelineVariant: String? = nil,
                      physicalPixels: Int? = nil, emptyFrameQueries: Int = 0,
                      passTimings: [GPUPassTiming] = []) {
        os_unfair_lock_lock(&lock); defer { os_unfair_lock_unlock(&lock) }
        guard accum != nil else { return }
        if let expected = accum!.sceneGeneration, let sceneGeneration, expected != sceneGeneration { return }
        if let expected = accum!.expectedRenderQuality, let renderQuality, expected != renderQuality {
            accum!.configurationStable = false
        }
        if let expected = accum!.expectedIterationCollection, iterationCollection != expected {
            // Includes frames submitted before the instrumentation mode changed.
            accum!.configurationStable = false
        }
        if let bytes = gpuAllocatedBytes {
            accum!.gpuAllocatedBytesPeak = max(accum!.gpuAllocatedBytesPeak ?? 0, bytes)
        }
        if accum!.frames > 0 {
            accum!.configurationStable = accum!.configurationStable
                && accum!.renderPath == renderPath && accum!.tileSize == tileSize
                && accum!.iters == iters && accum!.raySteps == raySteps && accum!.views == views
                && accum!.drawableWidth == drawableWidth && accum!.drawableHeight == drawableHeight
                && accum!.quality == renderQuality
                && accum!.physicalWidth == physicalWidth && accum!.physicalHeight == physicalHeight
                && accum!.iterationCollection == iterationCollection
                && accum!.fragmentSpecializationKey == fragmentSpecializationKey
                && accum!.pipelineVariant == pipelineVariant
        }
        accum!.fragmentSpecializationKey = fragmentSpecializationKey
        accum!.pipelineVariant = pipelineVariant
        accum!.physicalPixels = physicalPixels ?? accum!.physicalPixels
        accum!.emptyFrameQueries += max(0, emptyFrameQueries)
        for pass in passTimings where pass.ms.isFinite && pass.ms >= 0 {
            accum!.passGPU[pass.label, default: []].append(pass.ms)
        }
        accum!.iterationCollection = iterationCollection
        accum!.quality = renderQuality
        accum!.physicalWidth = physicalWidth
        accum!.physicalHeight = physicalHeight
        accum!.snapshotAge += snapshotAgeMs
        accum!.inFlightWait += inFlightWaitMs
        accum!.cpu.append(cpuMs)
        accum!.frames += 1
        if let g = gpuMs, g > 0 { accum!.gpu.append(g) }
        if let it = iterationsAvg, it > 0 { accum!.iterSum += it; accum!.iterFrames += 1 }
        accum!.totalCPU += cpuMs
        accum!.totalFrame += frameTimeMs
        if frameTimeMs > 0 { accum!.fpsMin = min(accum!.fpsMin, 1000.0 / frameTimeMs) }
        accum!.renderPath = renderPath
        accum!.drawableWidth = drawableWidth
        accum!.drawableHeight = drawableHeight
        accum!.tileSize = tileSize
        accum!.iters = iters
        accum!.raySteps = raySteps
        accum!.views = views
    }

    /// Stop the current scene and produce its record (nil if no frames landed).
    func endScene(holdSeconds: Double) -> PerfSceneRecord? {
        os_unfair_lock_lock(&lock); defer { os_unfair_lock_unlock(&lock) }
        defer { accum = nil; isCapturing = false }
        guard let a = accum, a.frames > 0 else { return nil }

        let gpu = a.gpu.sorted()
        func percentile(_ p: Double) -> Double {
            guard !gpu.isEmpty else { return 0 }
            let idx = min(gpu.count - 1, max(0, Int((p * Double(gpu.count)).rounded(.down))))
            return gpu[idx]
        }
        let gpuAvg = gpu.isEmpty ? 0 : gpu.reduce(0, +) / Double(gpu.count)
        let avgFrame = a.totalFrame / Double(a.frames)

        var record = PerfSceneRecord(
            name: a.name, fractalType: a.fractalType, frames: a.frames, holdSeconds: holdSeconds,
            iterationsAvg: a.iterFrames > 0 ? a.iterSum / Double(a.iterFrames) : 0,
            gpuMsAvg: gpuAvg, gpuMsMin: gpu.first ?? 0, gpuMsMax: gpu.last ?? 0, gpuMsP95: percentile(0.95),
            fpsAvg: avgFrame > 0 ? 1000.0 / avgFrame : 0,
            fpsMin: a.fpsMin == .greatestFiniteMagnitude ? 0 : a.fpsMin,
            cpuEncodeMsAvg: a.totalCPU / Double(a.frames),
            renderPath: a.renderPath, drawableWidth: a.drawableWidth, drawableHeight: a.drawableHeight,
            tileSize: a.tileSize, iters: a.iters, raySteps: a.raySteps, views: a.views)
        record.renderQuality = a.quality
        record.physicalWidth = a.physicalWidth
        record.physicalHeight = a.physicalHeight
        record.snapshotAgeMsAvg = a.snapshotAge / Double(a.frames)
        record.inFlightWaitMsAvg = a.inFlightWait / Double(a.frames)
        let cpu = a.cpu.sorted()
        record.cpuEncodeMsP95 = cpu[min(cpu.count - 1, Int(Double(cpu.count) * 0.95))]
        record.configurationStable = a.configurationStable
        record.iterationCountersEnabled = a.iterationCollection
        record.gpuAllocatedBytesPeak = a.gpuAllocatedBytesPeak
        record.fragmentSpecializationKey = a.fragmentSpecializationKey
        record.pipelineVariant = a.pipelineVariant
        record.physicalPixels = a.physicalPixels
        record.emptyFrameQueries = a.emptyFrameQueries
        if !a.passGPU.isEmpty {
            record.passGPUMsAvg = a.passGPU.mapValues { $0.reduce(0, +) / Double($0.count) }
            record.passGPUMsP95 = a.passGPU.mapValues { samples in
                let sorted = samples.sorted()
                return sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.95))]
            }
        }
        record.renderProbes = a.probes.isEmpty ? nil : a.probes
        return record
    }

    /// Abort any in-progress capture (e.g. the sweep was cancelled).
    func cancel() {
        os_unfair_lock_lock(&lock); defer { os_unfair_lock_unlock(&lock) }
        accum = nil
        isCapturing = false
    }
}
