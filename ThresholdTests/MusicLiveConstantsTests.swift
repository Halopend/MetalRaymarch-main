import Foundation
import Testing
@testable import Threshold

/// A value every pipeline builds in would recompile each time music moves it.
@Suite("Music-driven values are not built into pipelines")
struct MusicLiveConstantsTests {
    private func settings(_ type: FractalModelType, _ target: MusicReactiveTarget, enabled: Bool = true,
                          reactive: Bool = true) -> RenderSettings {
        let settings = RenderSettings()
        settings.withPersistenceSuppressed {
            settings.fractalType = type
            settings.baseFractalIterations = 12
            settings.musicReactiveMappings = [
                MusicReactiveMapping(target: target, source: .bass, amount: 1, isEnabled: enabled)]
            settings.fractalAudioReactiveEnabled = reactive
        }
        return settings
    }

    private func key(_ settings: RenderSettings) -> String {
        FragmentPipelineIdentity.mainPass(for: settings.snapshot()).cacheKey
    }

    @Test("Iterations moved by music keep one pipeline, silent or not; unmapped counts are still built in")
    func iterations() {
        let mapped = settings(.kleinian, .iterations)
        #expect(mapped.snapshot().bakedIterations == nil)
        let resting = key(mapped)
        for count in [6, 9, 15] {
            mapped.fractalIterations = count
            #expect(key(mapped) == resting)
        }
        for other in [settings(.kleinian, .iterations, enabled: false), settings(.kleinian, .iterations, reactive: false),
                      settings(.kleinian, .glow)] {
            #expect(other.snapshot().bakedIterations == 12)
            #expect(key(other) != resting)
        }
    }

    @Test("Isolating another mapping leaves the paused one built in")
    func isolation() {
        var frame = settings(.kleinian, .iterations).snapshot()
        frame.shaderParameterDrivers.isolatedMapping = UUID()
        #expect(frame.bakedIterations == 12)
        frame.shaderParameterDrivers.isolatedMapping = frame.shaderParameterDrivers.mappings[0].id
        #expect(frame.bakedIterations == nil)
    }

    @Test("Mandelbulb Power is built in unless music drives that slot")
    func power() {
        func frame(_ target: MusicReactiveTarget) -> RenderSettingsSnapshot {
            let settings = settings(.mandelbulb, target)
            settings.withPersistenceSuppressed {
                var params = settings.formulaParams
                FormulaCatalog.setParam(&params, index: 0, value: 8)
                settings.formulaParams = params
            }
            return settings.snapshot()
        }
        #expect(frame(.glow).bakedMandelbulbPower == 8)
        #expect(frame(.formulaParam0).bakedMandelbulbPower == nil)
    }

    @Test("A projection resting at zero is compiled in only when music will move it")
    func projection() {
        for (target, compiled) in [(MusicReactiveTarget.sphereProjectionBlend, true), (.glow, false)] {
            let settings = settings(.mandelbox, target)
            settings.withPersistenceSuppressed {
                settings.sphereProjectionEnabled = true
                settings.sphereProjectionBlend = 0
            }
            #expect(settings.snapshot().compilesSphereProjection == compiled)
        }
    }
}
