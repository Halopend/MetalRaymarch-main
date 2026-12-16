import Metal
import Testing
@testable import Threshold

@MainActor
@Suite("Scene loading preparation")
struct ScenePreparationTests {
    private func frame(_ settings: RenderSettings, generation: UInt64 = 1, time: Double = 1) -> EvaluatedSceneFrame {
        EvaluatedSceneFrame(settings: settings.snapshot(), sceneGeneration: generation,
                            timestamp: time, deltaTime: 0, animationPlaying: true)
    }

    @Test("Startup waits without omitting effects or reducing quality")
    func startup() {
        let settings = RenderSettings()
        settings.withPersistenceSuppressed {
            settings.maxRaySteps = 88
            settings.convolutionEffect = ConvolutionEffect(enabled: true, strength: 1, kernelSize: 3,
                                                          kernelText: "0 -1 0 -1 5 -1 0 -1 0")
            let renderQuality = settings.renderQuality
            let input = frame(settings)
            var state = ScenePreparationState()
            let pending = state.frameToPrepare(input)
            #expect(state.canPresentLoadingClear)
            #expect(state.needsStartupPipeline(for: pending))
            #expect(state.frameIfReady(pending, ready: false) == nil)
            let ready = state.frameIfReady(pending, ready: true)
            #expect(ready?.settings.maxRaySteps == 88)
            #expect(ready?.settings.convolutionEffect == input.settings.convolutionEffect)
            #expect(settings.renderQuality == renderQuality)
            #expect(ready?.settings.resolutionScale == input.settings.resolutionScale)
            // Resource readiness alone does not mark the scene as visible.
            #expect(state.needsStartupPipeline(for: pending))
            state.didSubmit(pending)
            #expect(!state.canPresentLoadingClear)
            #expect(!state.needsStartupPipeline(for: pending))
        }
    }

    @Test("Changing audio iterations cannot starve startup; live updates resume after readiness")
    func movingTarget() {
        let settings = RenderSettings()
        settings.withPersistenceSuppressed {
            var state = ScenePreparationState()
            settings.fractalIterations = 7
            let pending = state.frameToPrepare(frame(settings))
            #expect(state.frameIfReady(pending, ready: false) == nil)
            settings.fractalIterations = 8
            let latest = frame(settings, time: 2)
            let stable = state.frameToPrepare(latest)
            #expect(stable.settings.fractalIterations == 7)
            #expect(stable.timestamp == 1)
            state.didSubmit(stable)
            let live = state.frameToPrepare(latest)
            #expect(live.settings.fractalIterations == 8)
            #expect(live.timestamp == 2)
        }
    }

    @Test("A replacement scene supersedes preparation and never displays the outgoing scene")
    func replacement() {
        let settings = RenderSettings()
        var state = ScenePreparationState()
        let first = state.frameToPrepare(frame(settings))
        state.didSubmit(first)
        let second = state.frameToPrepare(frame(settings, generation: 2))
        #expect(!state.canPresentLoadingClear)
        #expect(state.needsStartupPipeline(for: second))
        #expect(state.frameIfReady(second, ready: false) == nil)
        let third = state.frameToPrepare(frame(settings, generation: 3))
        #expect(third.sceneGeneration == 3)
        #expect(state.frameIfReady(third, ready: false) == nil)
        #expect(state.frameIfReady(third, ready: true)?.sceneGeneration == 3)
    }

    @Test("Enabling an effect keeps the whole previous frame until its pipeline is ready")
    func effectActivation() {
        let settings = RenderSettings()
        var state = ScenePreparationState()
        let first = state.frameToPrepare(frame(settings))
        state.didSubmit(first)
        let next = state.frameToPrepare(frame(settings, time: 2))
        #expect(!state.canPresentLoadingClear)
        #expect(state.frameIfReady(next, ready: false)?.timestamp == 1)
        #expect(state.frameIfReady(next, ready: true)?.timestamp == 2)
    }

    @Test("A newly prepared shader replaces an unbound startup snapshot")
    func shaderBecomesAvailable() throws {
        let settings = RenderSettings()
        var state = ScenePreparationState()
        let unbound = state.frameToPrepare(frame(settings))
        #expect(state.frameIfReady(unbound, ready: false) == nil)
        let device = try #require(MTLCreateSystemDefaultDevice())
        let library = try #require(MetalLibraryCache.bundledDefaultLibrary(device: device))
        let pipeline = try StereoConvolutionFilter.buildPipeline(device: device, format: .rgba16Float)
        let binding = SceneShaderBinding(library: library, hash: "prepared", pipeline: pipeline, formula: nil)
        var snapshot = settings.snapshot()
        snapshot.shaderBinding = binding
        let bound = EvaluatedSceneFrame(settings: snapshot, sceneGeneration: 1,
                                       timestamp: 2, deltaTime: 0, animationPlaying: false)
        let next = state.frameToPrepare(bound)
        #expect(next.settings.shaderBinding?.id == binding.id)
        #expect(next.timestamp == 2)
        #expect(state.frameIfReady(next, ready: true)?.settings.shaderBinding?.id == binding.id)
    }
}
