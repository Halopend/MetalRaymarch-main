//
//  GPUPassTimer.swift
//  Threshold
//
//  Per-pass GPU timing from Metal stage-boundary counter samples.
//
//  `MTLCommandBuffer.gpuStartTime/gpuEndTime` give one number per command
//  buffer; the visionOS frame encodes several passes into one (scene, march
//  guide reduce, convolution, radial menu, compositor portal), so the governor
//  and the perf log cannot tell which one grew. Stage-boundary sampling writes
//  GPU timestamps at the start/end of each pass into an `MTLCounterSampleBuffer`
//  without splitting the command buffer, which keeps release frame structure
//  (and the compositor's view of it) unchanged.
//
//  Cost: only frames that call `beginFrame()` pay anything. The renderer asks
//  for a frame only while a benchmark sweep is capturing
//  (`BenchmarkManager.isCapturing`), so ordinary frames do no sampling at all.
//  A device without `.atStageBoundary` support gets a nil timer and no timings.
//
//  Usage (one line per pass):
//    let timing = timer?.beginFrame()                    // nil → no timing
//    timing?.attach(to: renderPassDescriptor, label: "scene")
//    ...
//    commandBuffer.addCompletedHandler { _ in let passes = timing?.resolve() }
//

import Metal
import Synchronization

/// GPU time of one encoder pass, in milliseconds (first stage start to last
/// stage end; on a tile-based GPU vertex and fragment work overlap, so this
/// is the pass's wall time on the GPU, not a sum of stages).
struct GPUPassTiming: Codable, Equatable, Sendable {
    let label: String
    let ms: Double
}

/// @unchecked Sendable: the Metal objects are thread-safe and never
/// reassigned; the free-buffer list is guarded by a Mutex.
final class GPUPassTimer: @unchecked Sendable {
    /// Passes one frame can time. Extra attaches in a frame are ignored.
    static let maxPassesPerFrame = 8
    /// A render pass samples vertex start/end and fragment start/end.
    private static let samplesPerPass = 4

    private let device: MTLDevice
    private let buffers: [MTLCounterSampleBuffer]
    private let freeBuffers: Mutex<[Int]>

    /// Nil when the device cannot sample timestamps at stage boundaries, or a
    /// sample buffer cannot be made: callers then simply get no timings.
    /// - Parameter framesInFlight: buffers in the pool; a frame that finds none
    ///   free (all still on the GPU) is not timed.
    init?(device: MTLDevice, framesInFlight: Int = 3) {
        guard device.supportsCounterSampling(.atStageBoundary),
              let timestamps = device.counterSets?.first(where: {
                  $0.name == MTLCommonCounterSet.timestamp.rawValue
              }) else { return nil }
        let descriptor = MTLCounterSampleBufferDescriptor()
        descriptor.counterSet = timestamps
        descriptor.storageMode = .shared
        descriptor.sampleCount = Self.maxPassesPerFrame * Self.samplesPerPass
        var buffers: [MTLCounterSampleBuffer] = []
        for index in 0..<max(1, framesInFlight) {
            descriptor.label = "GPUPassTimer[\(index)]"
            guard let buffer = try? device.makeCounterSampleBuffer(descriptor: descriptor) else { return nil }
            buffers.append(buffer)
        }
        self.device = device
        self.buffers = buffers
        self.freeBuffers = Mutex(Array(buffers.indices))
    }

    /// A timing context for one command buffer, or nil if every sample buffer
    /// is still in flight.
    func beginFrame() -> Frame? {
        guard let index = freeBuffers.withLock({ $0.popLast() }) else { return nil }
        return Frame(timer: self, index: index)
    }

    fileprivate func release(_ index: Int) {
        freeBuffers.withLock { $0.append(index) }
    }

    /// One frame's sampling. Attach on the encoding thread, then `resolve()`
    /// once from the command buffer's completion handler (Metal's commit ->
    /// completion ordering makes the attach-time state visible there). The
    /// sample buffer returns to the pool on resolve or when the frame is
    /// dropped without one (deinit), so an early-return path cannot leak it.
    /// @unchecked Sendable: see above; never used concurrently.
    final class Frame: @unchecked Sendable {
        private let timer: GPUPassTimer
        private let index: Int
        private var passes: [Pass] = []
        private var released = false
        private let cpuStart: MTLTimestamp
        private let gpuStart: MTLTimestamp

        fileprivate init(timer: GPUPassTimer, index: Int) {
            self.timer = timer
            self.index = index
            (cpuStart, gpuStart) = timer.device.sampleTimestamps()  // CPU ns, GPU ticks
        }

        deinit {
            if !released { timer.release(index) }
        }

        private var buffer: MTLCounterSampleBuffer { timer.buffers[index] }

        /// One attached pass: its label and how many (start, end) sample pairs
        /// it requested (2 for render: vertex + fragment; 1 for compute/blit).
        /// Only requested slots are read back: the buffers are reused, so a
        /// slot this frame did not request can hold another frame's timestamp.
        struct Pass: Equatable {
            var label: String
            var stagePairs: Int
        }

        /// First sample index for a new pass, or nil when the frame is full.
        private func reserve(_ label: String, stagePairs: Int) -> Int? {
            guard !released, passes.count < GPUPassTimer.maxPassesPerFrame else { return nil }
            passes.append(Pass(label: label, stagePairs: stagePairs))
            return (passes.count - 1) * GPUPassTimer.samplesPerPass
        }

        /// Attach right before making the encoder: a descriptor that never
        /// becomes an encoder leaves its slots unwritten.
        func attach(to descriptor: MTLRenderPassDescriptor, label: String) {
            guard let base = reserve(label, stagePairs: 2) else { return }
            let attachment = descriptor.sampleBufferAttachments[0]!
            attachment.sampleBuffer = buffer
            attachment.startOfVertexSampleIndex = base
            attachment.endOfVertexSampleIndex = base + 1
            attachment.startOfFragmentSampleIndex = base + 2
            attachment.endOfFragmentSampleIndex = base + 3
        }

        func attach(to descriptor: MTLComputePassDescriptor, label: String) {
            guard let base = reserve(label, stagePairs: 1) else { return }
            let attachment = descriptor.sampleBufferAttachments[0]!
            attachment.sampleBuffer = buffer
            attachment.startOfEncoderSampleIndex = base
            attachment.endOfEncoderSampleIndex = base + 1
        }

        func attach(to descriptor: MTLBlitPassDescriptor, label: String) {
            guard let base = reserve(label, stagePairs: 1) else { return }
            let attachment = descriptor.sampleBufferAttachments[0]!
            attachment.sampleBuffer = buffer
            attachment.startOfEncoderSampleIndex = base
            attachment.endOfEncoderSampleIndex = base + 1
        }

        /// Per-pass GPU milliseconds, in attach order. Passes whose samples
        /// were not written (encoder never created, command buffer failed)
        /// are omitted. Call once, after the command buffer completed.
        func resolve() -> [GPUPassTiming] {
            guard !released else { return [] }
            released = true
            defer { timer.release(index) }
            guard !passes.isEmpty else { return [] }
            let count = passes.count * GPUPassTimer.samplesPerPass
            guard let data = try? buffer.resolveCounterRange(0..<count) else { return [] }
            let (cpuEnd, gpuEnd) = timer.device.sampleTimestamps()
            let samples = data.withUnsafeBytes { raw in
                Array(raw.bindMemory(to: MTLCounterResultTimestamp.self).prefix(count).map(\.timestamp))
            }
            return Self.timings(passes: passes, samples: samples,
                                cpuDelta: cpuEnd &- cpuStart, gpuDelta: gpuEnd &- gpuStart)
        }

        /// Pure conversion, separated for tests. `samples` holds
        /// `samplesPerPass` raw GPU timestamps per pass; the CPU/GPU deltas
        /// over the frame give the GPU tick period (CPU timestamps are
        /// nanoseconds). A zero or invalid GPU delta assumes 1 ns ticks.
        static func timings(passes: [Pass], samples: [UInt64],
                            cpuDelta: UInt64, gpuDelta: UInt64) -> [GPUPassTiming] {
            let nsPerTick = gpuDelta > 0 && cpuDelta > 0 ? Double(cpuDelta) / Double(gpuDelta) : 1
            var result: [GPUPassTiming] = []
            for (index, pass) in passes.enumerated() {
                let base = index * GPUPassTimer.samplesPerPass
                let pairs = min(max(pass.stagePairs, 1), GPUPassTimer.samplesPerPass / 2)
                guard base + 2 * pairs <= samples.count else { break }
                // Even offsets are stage starts, odd offsets stage ends. 0 and
                // MTLCounterErrorValue (all ones) mean "not sampled".
                let valid = { (value: UInt64) in value != 0 && value != UInt64.max }
                let starts = (0..<pairs).map { samples[base + 2 * $0] }.filter(valid)
                let ends = (0..<pairs).map { samples[base + 2 * $0 + 1] }.filter(valid)
                guard let start = starts.min(), let end = ends.max(), end >= start else { continue }
                result.append(GPUPassTiming(label: pass.label, ms: Double(end - start) * nsPerTick / 1_000_000))
            }
            return result
        }
    }
}
