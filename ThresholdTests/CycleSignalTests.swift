import Testing
import Foundation
import simd
@testable import Threshold

struct CycleSignalTests {
    @Test func phasesAndRotation() {
        var s = CycleSignal()
        s.amplitude = .one
        s.phase = [0, 90, 180]
        #expect(simd_distance(s.output(turns: 0.25, external: .zero), .one) < 0.0001)
        s.linked = false
        #expect(simd_distance(s.output(turns: 0, external: .zero), [0,1,0]) < 0.0001)
        #expect(simd_distance(CycleSignal.rotation([0,0,90]).act([1,0,0]), [0,1,0]) < 0.0001)
    }

    @Test func previewTracksLivePhaseAndExternalInputs() {
        let settings = RenderSettings()
        var signal = CycleSignal()
        signal.frequency = 0.5
        signal.linked = false
        signal.phase = [0, 120, 240]
        signal.amplitude = .one
        settings.cycleSignals = [signal]
        settings.updateColorSchemeTransition(deltaTime: 0.5)
        let phase = settings.cyclePreview(signal.id).turns
        #expect(phase == 0.25)
        #expect(simd_distance(signal.output(turns: phase, external: .zero), [1,-0.5,-0.5]) < 0.0001)
        signal.enabled = false
        settings.cycleSignals = [signal]
        settings.updateColorSchemeTransition(deltaTime: 0.75)
        #expect(settings.cyclePreview(signal.id).turns == phase)
        signal.enabled = true
        signal.source = .midi
        settings.cycleSignals = [signal]
        settings.receiveCycleInput(.midi, value: [1,0,-1])
        settings.receiveCycleInput(.osc, value: [0,1,0])
        #expect(settings.cyclePreview(signal.id).input == [1,0,-1])
        signal.source = .osc
        settings.cycleSignals = [signal]
        #expect(settings.cyclePreview(signal.id).input == [0,1,0])
    }

    @Test func sceneAndClock() throws {
        let settings = RenderSettings()
        var s = CycleSignal()
        s.target = .position
        s.frequency = 1
        s.amplitude = [1,2,3]
        settings.cycleSignals = [s]
        let base = settings.snapshot().position
        settings.updateColorSchemeTransition(deltaTime: 0.25)
        #expect(simd_distance(settings.snapshot().position, base + [1,2,3]) < 0.0001)
        #expect(settings.geometryConfig.position == base)
        let state = try JSONDecoder().decode(SceneState.self, from: JSONEncoder().encode(settings.captureSceneState()))
        #expect(state.motion.signals == [s])
        settings.cycleSignals = []
        #expect(settings.snapshot().position == base)
    }

    @Test func formulaTriplet() {
        let fields = ["Shift X", "Shift Y", "Shift Z"].enumerated().map { i, name in
            FormulaParamDescriptor(index: i, name: name, default: 0, min: -5, max: 5, step: 0.01)
        }
        var signal = CycleSignal()
        signal.source = .osc
        signal.target = .triplet("Shift")
        signal.amplitude = [1,2,3]
        signal.linked = false
        var runtime = CycleRuntime()
        runtime.configure([signal], params: fields)
        runtime.osc = [1,-1,0.5]
        var geometry = GeometryConfig()
        for i in 0..<3 { FormulaCatalog.setParam(&geometry.formulaParams, index: i, value: 0) }
        runtime.apply(to: &geometry, bindings: nil)
        #expect(runtime.slots == [0,1,2])
        #expect((0..<3).map { FormulaCatalog.getParam(geometry.formulaParams, index: $0) } == [1,-2,1.5])
    }

    @Test func osc() {
        var packet = Data("/threshold/cycle".utf8)
        packet.append(contentsOf: [0,0,0,0,44,102,0,0,63,0,0,0])
        #expect(CyclePacket.osc(packet) == SIMD3<Float>(repeating: 0.5))
        #expect(CyclePacket.osc(packet.dropLast()) == nil)
    }

    @Test func simpleSceneResolution() throws {
        let settings = RenderSettings()
        let id = try #require(UUID(uuidString: "51FE11D1-CF8B-4EBD-8A27-2B91D0B5A63D"))
        let preset = FractalPreset.fromSettings(settings, name: "Simple Scene", id: id)
        preset.apply(to: settings, includePerformance: false)
        #expect(QualityConfig.displayedResolutionPercent(settings.resolutionScale) == 30)
        settings.resolutionScale = 0.45
        #expect(settings.resolutionScale == 0.45)
        preset.apply(to: settings, scope: .session)
        #expect(settings.resolutionScale == 0.45)
        preset.apply(to: settings)
        #expect(QualityConfig.displayedResolutionPercent(settings.resolutionScale) == 30)
    }
}
