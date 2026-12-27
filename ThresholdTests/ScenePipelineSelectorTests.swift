import Foundation
import Testing
@testable import Threshold

/// The policy every renderer shares. A pipeline here is its own key.
@Suite("Scene pipeline selection")
struct ScenePipelineSelectorTests {
    private struct Host {
        var selector = ScenePipelineSelector()
        var built: Set<String> = []
        let settings = RenderSettings()
        var frame: RenderSettingsSnapshot
        var generation: UInt64 = 1
        /// Differs per test: decisions are shared by the process.
        let key = "FT0_" + UUID().uuidString

        init(baking: Bool = true) {
            let settings = settings
            settings.withPersistenceSuppressed { settings.qualityConfig.bakeStableShaderParameters = baking }
            frame = settings.snapshot()
            frame.shaderParameterDrivers = ShaderParameterDrivers()
        }

        mutating func flipShadows() {
            settings.withPersistenceSuppressed { settings.shadowsEnabled.toggle() }
            frame = settings.snapshot()
            frame.shaderParameterDrivers = ShaderParameterDrivers()
        }

        func uniforms(_ edit: (inout Uniforms) -> Void = { _ in }) -> Uniforms {
            var result = FirstCompileSwitches.uniforms(for: frame)
            edit(&result)
            return result
        }

        mutating func draw(_ uniforms: Uniforms? = nil, second: Uniforms? = nil, press: UInt64 = 0, at time: TimeInterval)
            -> (selection: ScenePipelineSelector.Selection<String>, wanted: ScenePipelineVariant?) {
            let built = built
            let lookup = { (variant: ScenePipelineVariant) in built.contains(variant.key) ? variant.key : nil }
            let structural: ScenePipelineSelector.Structural<String> = selector.structural(
                key: key, settings: frame, sceneGeneration: generation, at: time, lookup: lookup)
            let selection = selector.select(structural, first: uniforms ?? self.uniforms(), second: second, settings: frame,
                                            sceneGeneration: generation, bakeRequest: press, at: time, lookup: lookup)
            return (selection, selection.builds.first { !built.contains($0.key) })
        }

        /// Draws and lets the most wanted build finish, until nothing is wanted.
        mutating func settle(from time: TimeInterval) -> [ScenePipelineVariant.Kind] {
            var kinds: [ScenePipelineVariant.Kind] = []
            for step in 0..<400 {
                guard let wanted = draw(at: time + Double(step) / 60).wanted else { continue }
                built.insert(wanted.key)
                kinds.append(wanted.kind)
            }
            return kinds
        }
    }

    @Test("Builds the switches first, then the bake, and the plain pipeline last")
    func buildOrder() {
        var host = Host()
        let first = host.draw(at: 0)
        #expect(first.selection.pipeline == nil)
        #expect(first.wanted?.kind == .switches)
        #expect(first.selection.status(building: .switches) == ShaderStatus(level: .compiling, isBuilding: true))
        #expect(first.selection.status(building: nil) == ShaderStatus(level: .compiling))
        // Two bakes: with and without the transform stack, for the judge to time.
        #expect(host.settle(from: 0.01) == [.switches, .parameters, .parameters, .plain])
        #expect(host.draw(at: 10).selection.source == .parameters)
        #expect(host.draw(at: 10).selection.status(building: nil) == ShaderStatus(level: .baked))
        // The spare plain pipeline is built without a word. Another bake is not.
        #expect(host.draw(at: 10).selection.status(building: .plain) == ShaderStatus(level: .baked))
        #expect(host.draw(at: 10).selection.status(building: .parameters) == ShaderStatus(level: .baked, isBuilding: true))
    }

    @Test("A moved slider falls back to the switches, a flipped switch to the plain pipeline")
    func fallbacks() {
        var host = Host()
        _ = host.settle(from: 0)
        let dragged = host.draw(host.uniforms { $0.colorMix += 0.1 }, at: 10)
        #expect(dragged.selection.source == .switches)
        #expect(dragged.selection.status(building: nil) == ShaderStatus(level: .ready))
        #expect(dragged.wanted?.kind != .switches)

        host.flipShadows()
        let flipped = host.draw(at: 11)
        #expect(flipped.selection.source == .plain)
        #expect(flipped.wanted?.kind == .switches)
    }

    @Test("Switches that do not hold for the drawn bytes are never drawn, in either eye")
    func provesTheDraw() {
        var host = Host()
        host.built = [host.draw(at: 0).wanted!.key]
        #expect(host.draw(at: 0.01).selection.source == .switches)
        let other = host.uniforms { $0.shadowsEnabled = 1 - $0.shadowsEnabled }
        for result in [host.draw(other, at: 0.02), host.draw(second: other, at: 0.03)] {
            #expect(result.selection.pipeline == nil)
            #expect(result.wanted?.kind == .plain)
        }
    }

    @Test("With Bake Parameters off only the plain pipeline is built, until a bake is requested")
    func bakingOff() {
        var host = Host(baking: false)
        #expect(host.settle(from: 0) == [.plain])
        #expect(host.draw(at: 10).selection.status(building: nil) == ShaderStatus(level: .ready))
        // Nothing was observed before the press, so the second draw bakes.
        #expect(host.draw(press: 1, at: 11).wanted == nil)
        #expect(host.draw(press: 1, at: 11.02).wanted?.kind == .parameters)
    }
}
