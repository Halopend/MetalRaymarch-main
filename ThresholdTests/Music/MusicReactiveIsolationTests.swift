import Foundation
import Testing
@testable import Threshold

@Suite("Music reactive effect isolation")
struct MusicReactiveIsolationTests {
    private func mappings() -> [MusicReactiveMapping] {
        [
            MusicReactiveTarget.fractalScale.defaultMapping(enabled: true),
            MusicReactiveTarget.glow.defaultMapping(enabled: false),
            MusicReactiveTarget.fog.defaultMapping(enabled: true),
        ]
    }

    @Test("Isolation is immediate, temporary, and restores authored enabled states")
    func isolatesAndRestores() {
        let settings = RenderSettings()
        let authored = mappings()
        settings.musicReactiveMappings = authored

        #expect(settings.setMusicReactiveIsolation(authored[1].id))
        #expect(settings.isolatedMusicReactiveMappingID == authored[1].id)
        #expect(settings.effectiveMusicReactiveMappings.map(\.isEnabled) == [false, true, false])

        // Neither the authored model nor its persistence snapshot contains the
        // temporary disabled states.
        #expect(settings.musicReactiveMappings.map(\.isEnabled) == [true, false, true])
        #expect(settings.audioReactiveConfig.musicReactiveMappings.map(\.isEnabled) == [true, false, true])

        #expect(settings.setMusicReactiveIsolation(nil))
        #expect(settings.isolatedMusicReactiveMappingID == nil)
        #expect(settings.effectiveMusicReactiveMappings.map(\.isEnabled) == [true, false, true])
    }

    @Test("Selecting another effect switches isolation without losing the baseline")
    func switchesIsolatedEffect() {
        let settings = RenderSettings()
        let authored = mappings()
        settings.musicReactiveMappings = authored

        #expect(settings.setMusicReactiveIsolation(authored[0].id))
        #expect(settings.effectiveMusicReactiveMappings.map(\.isEnabled) == [true, false, false])

        #expect(settings.setMusicReactiveIsolation(authored[2].id))
        #expect(settings.effectiveMusicReactiveMappings.map(\.isEnabled) == [false, false, true])

        settings.setMusicReactiveIsolation(nil)
        #expect(settings.effectiveMusicReactiveMappings.map(\.isEnabled) == [true, false, true])
    }

    @Test("Removing or restoring over the isolated effect ends the temporary session safely")
    func invalidationEndsIsolation() {
        let settings = RenderSettings()
        let authored = mappings()
        settings.musicReactiveMappings = authored
        settings.setMusicReactiveIsolation(authored[1].id)

        settings.musicReactiveMappings = [authored[0], authored[2]]
        #expect(settings.isolatedMusicReactiveMappingID == nil)
        #expect(settings.effectiveMusicReactiveMappings.map(\.isEnabled) == [true, true])

        settings.musicReactiveMappings = authored
        settings.setMusicReactiveIsolation(authored[0].id)
        let restoredConfig = settings.audioReactiveConfig
        settings.audioReactiveConfig = restoredConfig
        #expect(settings.isolatedMusicReactiveMappingID == nil)
        #expect(settings.effectiveMusicReactiveMappings.map(\.isEnabled) == [true, false, true])
    }

    @Test("Unknown mapping cannot replace the current isolation target")
    func rejectsUnknownMapping() {
        let settings = RenderSettings()
        let authored = mappings()
        settings.musicReactiveMappings = authored
        settings.setMusicReactiveIsolation(authored[0].id)

        #expect(!settings.setMusicReactiveIsolation(UUID()))
        #expect(settings.isolatedMusicReactiveMappingID == authored[0].id)
        #expect(settings.effectiveMusicReactiveMappings.map(\.isEnabled) == [true, false, false])
    }
}

@Suite("Audio damping range")
struct AudioDampingRangeTests {
    @Test("Slider curve spans the full range and round-trips")
    func sliderCurveRoundTrips() {
        let range = AudioReactiveConfig.dampingRange
        #expect(AudioReactiveConfig.damping(fromSliderPosition: 0) == range.lowerBound)
        #expect(AudioReactiveConfig.damping(fromSliderPosition: 1) == range.upperBound)
        for damping: Float in [0, 0.05, 0.5, 1, 3, 7.5, 10] {
            let position = AudioReactiveConfig.sliderPosition(fromDamping: damping)
            #expect(abs(AudioReactiveConfig.damping(fromSliderPosition: position) - damping) < 1e-4)
        }
    }

    @Test("Motion scale is continuous, positive, and strictly decreasing")
    func motionScaleDecreases() {
        // Values authored under the old 0...3 range keep their meaning.
        #expect(MusicReactiveEngine.motionScale(forDamping: 0) == 1.0)
        #expect(abs(MusicReactiveEngine.motionScale(forDamping: 1) - 0.15) < 1e-6)
        #expect(abs(MusicReactiveEngine.motionScale(forDamping: 3) - 0.05) < 1e-6)

        var previous = MusicReactiveEngine.motionScale(forDamping: 0)
        var damping: Float = 0.01
        while damping <= AudioReactiveConfig.dampingRange.upperBound {
            let scale = MusicReactiveEngine.motionScale(forDamping: damping)
            #expect(scale > 0)
            #expect(scale < previous)
            #expect(previous - scale < 0.01)
            previous = scale
            damping += 0.01
        }
    }

    @Test("Settings accept the extended range and clamp beyond it")
    func settingsClamp() {
        let settings = RenderSettings()
        settings.setFractalAudioDampingLive(8)
        #expect(settings.fractalAudioDamping == 8)
        settings.setFractalAudioDampingLive(50)
        #expect(settings.fractalAudioDamping == AudioReactiveConfig.dampingRange.upperBound)
    }
}
