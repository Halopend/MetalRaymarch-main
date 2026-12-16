import Foundation
import Testing
@testable import Threshold

@Suite("Fixed quality benchmarking")
struct BenchmarkSweepTests {
    @Test("Sweep overrides survive scene settings and restore the user's policy")
    func restoresPolicy() {
        let settings = RenderSettings()
        settings.withPersistenceSuppressed {
            settings.tileSize = 8
            settings.resolutionScale = 0.75
            settings.renderQuality = 0.5
            settings.visionUpscaleScale = 0.67
            settings.adaptiveRenderQualityEnabled = true
            // Some platforms intentionally normalize the dormant compute mode
            // to fragment. Restore the effective value, not a rejected request.
            let originalTileSize = settings.tileSize
            let originalScale = settings.resolutionScale
            let policy = BenchmarkSweepPolicy(settings: settings)
            // Before the sweep the developer override is what the renderer uses.
            #expect(settings.resolvedVisionUpscaleScale(override: nil) == 0.67)
            #expect(settings.resolvedVisionUpscaleScale(override: "0.5") == 0.5)
            policy.apply(to: settings)
            // The sweep measures the direct path: THRESHOLD_VISION_UPSCALE must
            // not put the upscale back under it.
            #expect(settings.visionUpscaleForcedOff)
            for override in [nil, "0.5", "0.67", "off", "junk"] as [String?] {
                let resolved = settings.resolvedVisionUpscaleScale(override: override)
                #expect(resolved == 1 && !FoveatedUpscale.engages(resolved), "override \(override ?? "nil")")
            }
            #expect(settings.tileSize == 0)
            // Only the headset sweep forces the direct path; a viewport sweep
            // keeps the user's render scale as part of the configuration under test.
            #if os(visionOS)
            #expect(settings.resolutionScale == 1)
            #else
            #expect(settings.resolutionScale == originalScale)
            #endif
            #expect(settings.renderQuality == 0.5)
            #expect(settings.visionUpscaleScale == 1)
            #expect(!settings.adaptiveRenderQualityEnabled)
            settings.renderQuality = 0.3
            settings.visionUpscaleScale = 0.5
            settings.adaptiveRenderQualityEnabled = true
            // A scene load (or anything else) writing the scale mid-sweep
            // does not engage the upscale either, before the policy is reapplied.
            #expect(settings.resolvedVisionUpscaleScale(override: "0.5") == 1)
            #expect(settings.resolvedVisionUpscaleScale(override: nil) == 1)
            policy.apply(to: settings)
            #expect(settings.renderQuality == 0.5)
            #expect(settings.visionUpscaleScale == 1)
            #expect(!settings.adaptiveRenderQualityEnabled)
            policy.restore(to: settings)
            #expect(!settings.visionUpscaleForcedOff)
            #expect(settings.resolvedVisionUpscaleScale(override: nil) == 0.67)
            #expect(settings.resolvedVisionUpscaleScale(override: "0.5") == 0.5)
            #expect(settings.tileSize == originalTileSize)
            #expect(settings.resolutionScale == originalScale)
            #expect(settings.renderQuality == 0.5)
            #expect(settings.visionUpscaleScale == 0.67)
            #expect(settings.adaptiveRenderQualityEnabled)
        }
    }

    @Test("Timing runs flag counter contamination and retain sampled allocation peaks")
    func timingIsolation() throws {
        #expect(!PerfMeasurementMode.timing.collectsIterations)
        #expect(PerfMeasurementMode.iterations.collectsIterations)
        let manager = BenchmarkManager()
        func sample(_ counting: Bool, bytes: UInt64) {
            manager.recordSample(gpuMs: 2, cpuMs: 1, frameTimeMs: 11,
                renderPath: "fragment", drawableWidth: 64, drawableHeight: 64,
                tileSize: 0, iters: 10, raySteps: 128, views: 2,
                iterationCollection: counting, gpuAllocatedBytes: bytes)
        }
        manager.beginScene(name: "Timing", fractalType: 0, expectedIterationCollection: false)
        sample(false, bytes: 100)
        sample(false, bytes: 80)
        let timing = try #require(manager.endScene(holdSeconds: 1))
        #expect(timing.configurationStable == true)
        #expect(timing.iterationCountersEnabled == false)
        #expect(timing.gpuAllocatedBytesPeak == 100)
        manager.beginScene(name: "Contaminated", fractalType: 0, expectedIterationCollection: false)
        sample(true, bytes: 100)
        #expect(manager.endScene(holdSeconds: 1)?.configurationStable == false)
    }

    @Test("Feature toggles and fallback-to-exact transitions invalidate timing windows")
    func pipelineTransitions() {
        let manager = BenchmarkManager()
        func sample(key: String, variant: String) {
            manager.recordSample(gpuMs: 2, cpuMs: 1, frameTimeMs: 11,
                renderPath: "fragment", drawableWidth: 64, drawableHeight: 64,
                tileSize: 0, iters: 10, raySteps: 128, views: 2,
                fragmentSpecializationKey: key, pipelineVariant: variant)
        }
        manager.beginScene(name: "Feature change", fractalType: 0)
        sample(key: "SH0", variant: "exact")
        sample(key: "SH1", variant: "exact")
        #expect(manager.endScene(holdSeconds: 1)?.configurationStable == false)
        manager.beginScene(name: "Pipeline ready", fractalType: 0)
        sample(key: "SH1", variant: "generic")
        sample(key: "SH1", variant: "exact")
        #expect(manager.endScene(holdSeconds: 1)?.configurationStable == false)
        manager.beginScene(name: "Steady state", fractalType: 0)
        sample(key: "SH1", variant: "exact")
        sample(key: "SH1", variant: "exact")
        let result = manager.endScene(holdSeconds: 1)
        #expect(result?.configurationStable == true)
        #expect(result?.pipelineVariant == "exact")
    }

    @Test("Old scene completions are ignored and quality changes invalidate a window")
    func measurementIdentity() throws {
        let manager = BenchmarkManager()
        manager.beginScene(name: "Test", fractalType: 0, sceneGeneration: 2)
        func sample(generation: UInt64, quality: Float) {
            manager.recordSample(gpuMs: 4, cpuMs: 2, frameTimeMs: 11,
                                 renderPath: "fragment", drawableWidth: 100, drawableHeight: 100,
                                 tileSize: 0, iters: 8, raySteps: 100, views: 2,
                                 sceneGeneration: generation, renderQuality: quality,
                                 physicalWidth: 80, physicalHeight: 80,
                                 snapshotAgeMs: 3, inFlightWaitMs: 1)
        }
        sample(generation: 1, quality: 0.1)
        sample(generation: 2, quality: 0.5)
        sample(generation: 2, quality: 0.5)
        let stable = try #require(manager.endScene(holdSeconds: 1))
        #expect(stable.frames == 2)
        #expect(stable.configurationStable == true)
        #expect(stable.renderQuality == 0.5)
        #expect(stable.snapshotAgeMsAvg == 3)
        #expect(stable.cpuEncodeMsP95 == 2)
        var legacy = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(stable)) as? [String: Any])
        for key in ["renderQuality", "physicalWidth", "physicalHeight", "snapshotAgeMsAvg",
                    "inFlightWaitMsAvg", "cpuEncodeMsP95", "configurationStable",
                    "iterationCountersEnabled", "gpuAllocatedBytesPeak", "fragmentSpecializationKey", "pipelineVariant"] {
            legacy.removeValue(forKey: key)
        }
        let decoded = try JSONDecoder().decode(PerfSceneRecord.self, from: JSONSerialization.data(withJSONObject: legacy))
        #expect(decoded.frames == stable.frames)
        #expect(decoded.renderQuality == nil)
        manager.beginScene(name: "Test", fractalType: 0, sceneGeneration: 2)
        sample(generation: 2, quality: 0.5)
        sample(generation: 2, quality: 0.4)
        #expect(manager.endScene(holdSeconds: 1)?.configurationStable == false)
        manager.beginScene(name: "Test", fractalType: 0, sceneGeneration: 2,
                           expectedRenderQuality: 0.5)
        sample(generation: 2, quality: 0.4)
        #expect(manager.endScene(holdSeconds: 1)?.configurationStable == false)
        manager.cancel()
        #expect(!manager.isCapturing)
    }
}
