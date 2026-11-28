import Foundation
import Metal
import Testing
@testable import Threshold

@Suite("Per-pass GPU timing and render-quality probe")
struct GPUPassTimerTests {
    typealias Pass = GPUPassTimer.Frame.Pass

    @Test("Timestamps convert per pass, reading only the slots each pass requested")
    func timestampConversion() {
        // Render pass: vertex 1000-1400, fragment 1200-3000 → 2000 ticks.
        // Compute pass: 5000-5500; its unrequested slots hold stale values
        // from an earlier frame that must not widen it.
        let samples: [UInt64] = [1000, 1400, 1200, 3000,
                                 5000, 5500, 10, 99_999]
        let passes = [Pass(label: "scene", stagePairs: 2), Pass(label: "reduce", stagePairs: 1)]
        // 2 ns per GPU tick.
        let timings = GPUPassTimer.Frame.timings(passes: passes, samples: samples,
                                                 cpuDelta: 2_000_000, gpuDelta: 1_000_000)
        #expect(timings == [GPUPassTiming(label: "scene", ms: 0.004), GPUPassTiming(label: "reduce", ms: 0.001)])
        // Unwritten (error value) samples drop the pass instead of inventing a time.
        let failed = GPUPassTimer.Frame.timings(passes: [Pass(label: "portal", stagePairs: 2)],
                                                samples: [UInt64.max, UInt64.max, UInt64.max, UInt64.max],
                                                cpuDelta: 1, gpuDelta: 1)
        #expect(failed.isEmpty)
        // No usable clock correlation: ticks are taken as nanoseconds.
        let fallback = GPUPassTimer.Frame.timings(passes: [Pass(label: "x", stagePairs: 1)],
                                                  samples: [0, 0, 0, 0].enumerated().map { UInt64($0.offset + 1) * 1_000_000 },
                                                  cpuDelta: 0, gpuDelta: 0)
        #expect(fallback == [GPUPassTiming(label: "x", ms: 1)])
    }

    @Test("A real render + compute pass on this GPU yields per-pass times, and buffers recycle")
    func realPasses() throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        guard let timer = GPUPassTimer(device: device, framesInFlight: 1) else {
            // No stage-boundary sampling here: the timer degrades to nil.
            #expect(!device.supportsCounterSampling(.atStageBoundary))
            return
        }
        let queue = try #require(device.makeCommandQueue())
        // A kernel with real work, so the compute pass is certain to sample.
        let library = try device.makeLibrary(source: """
            #include <metal_stdlib>
            kernel void spin(device float *out [[buffer(0)]], uint id [[thread_position_in_grid]]) {
                float x = float(id);
                for (int i = 0; i < 256; ++i) { x = metal::fma(x, 1.0001f, 0.5f); }
                out[id] = x;
            }
            """, options: nil)
        let pipeline = try device.makeComputePipelineState(function: try #require(library.makeFunction(name: "spin")))
        let output = try #require(device.makeBuffer(length: 65_536 * 4, options: .storageModePrivate))
        let texture = try #require(device.makeTexture(descriptor: {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .rgba8Unorm, width: 64, height: 64, mipmapped: false)
            descriptor.usage = .renderTarget
            descriptor.storageMode = .private
            return descriptor
        }()))
        for _ in 0..<2 {
            let timing = try #require(timer.beginFrame())
            // Pool of one: in use until resolved.
            #expect(timer.beginFrame() == nil)
            let command = try #require(queue.makeCommandBuffer())
            let render = MTLRenderPassDescriptor()
            render.colorAttachments[0].texture = texture
            render.colorAttachments[0].loadAction = .clear
            render.colorAttachments[0].storeAction = .store
            timing.attach(to: render, label: "clear")
            try #require(command.makeRenderCommandEncoder(descriptor: render)).endEncoding()
            let computePass = MTLComputePassDescriptor()
            timing.attach(to: computePass, label: "spin")
            let compute = try #require(command.makeComputeCommandEncoder(descriptor: computePass))
            compute.setComputePipelineState(pipeline)
            compute.setBuffer(output, offset: 0, index: 0)
            compute.dispatchThreads(MTLSize(width: 65_536, height: 1, depth: 1),
                                    threadsPerThreadgroup: MTLSize(width: 64, height: 1, depth: 1))
            compute.endEncoding()
            command.commit()
            command.waitUntilCompleted()
            let timings = timing.resolve()
            #expect(Set(timings.map(\.label)).isSubset(of: ["clear", "spin"]))
            #expect(timings.contains { $0.label == "spin" && $0.ms > 0 })
            #expect(timings.allSatisfy { $0.ms >= 0 && $0.ms < 1000 })
            #expect(timing.resolve().isEmpty)
        }
        // A frame dropped without resolving returns its buffer.
        do { _ = timer.beginFrame() }
        #expect(timer.beginFrame() != nil)
    }

    @Test("Probe records on change, at most once a second, and flags a rate map that moves under a fixed quality")
    func probeThrottle() {
        var probe = RenderQualityProbeState()
        func key(_ quality: Float, physical: SIMD4<Int> = SIMD4(1000, 900, 1000, 900)) -> RenderQualityProbeState.Key {
            .init(requestedQuality: quality, colorTexture: SIMD3(1900, 1700, 2), physical: physical,
                  screen: SIMD2(1900, 1700), viewports: SIMD8(0, 0, 1900, 1700, 0, 0, 1900, 1700),
                  rateMapVaries: probe.rateMapChanges > 0)
        }
        // #expect cannot call a mutating member, so each verdict is taken first.
        var emitted: [Bool] = []
        emitted.append(probe.shouldEmit(key(0.33), now: 0))
        // Unchanged: nothing, however long.
        emitted.append(probe.shouldEmit(key(0.33), now: 5))
        // A change inside the 1 s window waits for the window to open.
        emitted.append(probe.shouldEmit(key(0.4), now: 6))
        emitted.append(probe.shouldEmit(key(0.45), now: 6.5))
        emitted.append(probe.shouldEmit(key(0.45), now: 7.0))
        #expect(emitted == [true, false, true, false, true])

        // Signature checks are due every 30 frames.
        let due = (0..<90).filter { _ in probe.signatureDue() }.count
        #expect(due == 3)
        // Same signature under the same quality and size: no variation.
        probe.recordSignature([1, 2, 3], key: key(0.45))
        probe.recordSignature([1, 2, 3], key: key(0.45))
        #expect(probe.rateMapChecks == 1 && probe.rateMapChanges == 0)
        // A different signature after a quality change is not variation...
        probe.recordSignature([4, 5, 6], key: key(0.5, physical: SIMD4(1100, 990, 1100, 990)))
        #expect(probe.rateMapChanges == 0)
        // ...but under a fixed quality and size it is (gaze-dependent foveation).
        probe.recordSignature([4, 5, 7], key: key(0.5, physical: SIMD4(1100, 990, 1100, 990)))
        #expect(probe.rateMapChanges == 1 && probe.rateMapChecks == 2)

        probe.noteEmptyFrameQueries(3)
        probe.noteEmptyFrameQueries(2)
        let first = probe.takeEmptyFrameQueries()
        let second = probe.takeEmptyFrameQueries()
        #expect(first == 5 && second == 0)
    }

    @Test("Sweep records carry per-pass GPU time, empty frame queries and the probe geometry")
    func benchmarkStream() throws {
        let manager = BenchmarkManager()
        let probe = RenderQualityProbeRecord(
            t: 1, requestedQuality: 0.33, layerQuality: 0.33, governorQuality: 0.33, ceiling: 0.33,
            adaptive: false, colorTexture: [1900, 1700, 2], physical: [[1000, 900], [1000, 900]],
            screen: [[1900, 1700]], viewports: [[0, 0, 1900, 1700], [0, 0, 1900, 1700]],
            physicalPixels: 1_800_000, rateMapChanges: 0, rateMapChecks: 4, gpuAllocatedMB: 512,
            emptyFrameQueries: 0, governor: nil)
        // Recorded before the scene: becomes the scene's first probe.
        manager.recordProbe(probe)
        manager.beginScene(name: "Probe", fractalType: 0)
        for index in 0..<20 {
            manager.recordSample(gpuMs: 8, cpuMs: 1, frameTimeMs: 11,
                                 renderPath: "fragment", drawableWidth: 1900, drawableHeight: 1700,
                                 tileSize: 0, iters: 10, raySteps: 128, views: 2,
                                 physicalPixels: 1_800_000, emptyFrameQueries: index == 0 ? 3 : 0,
                                 passTimings: [GPUPassTiming(label: "scene", ms: Double(index)),
                                               GPUPassTiming(label: "portal", ms: 0.1)])
        }
        var changed = probe
        changed.requestedQuality = 0.4
        manager.recordProbe(changed)
        let record = try #require(manager.endScene(holdSeconds: 1))
        #expect(record.passGPUMsAvg?["scene"] == 9.5)
        #expect(record.passGPUMsP95?["scene"] == 19)
        #expect(abs((record.passGPUMsAvg?["portal"] ?? 0) - 0.1) < 1e-12)
        #expect(record.emptyFrameQueries == 3)
        #expect(record.physicalPixels == 1_800_000)
        #expect(record.renderProbes == [probe, changed])

        // The additions are optional: an older perf log still decodes.
        var legacy = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(record)) as? [String: Any])
        for field in ["physicalPixels", "passGPUMsAvg", "passGPUMsP95", "emptyFrameQueries", "renderProbes"] {
            legacy.removeValue(forKey: field)
        }
        let decoded = try JSONDecoder().decode(PerfSceneRecord.self, from: JSONSerialization.data(withJSONObject: legacy))
        #expect(decoded.passGPUMsAvg == nil && decoded.renderProbes == nil)
    }
}
