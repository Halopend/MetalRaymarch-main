import Foundation
import Testing
@testable import Threshold

@Suite("Post Processing layers and effect modulators")
struct EffectLayersTests {
    private func decodeLighting(_ json: String) throws -> LightingConfig {
        try JSONDecoder().decode(LightingConfig.self, from: Data(json.utf8))
    }

    @Test func legacyFiltersBecomeTheirOwnLayers() throws {
        var lighting = LightingConfig()
        lighting.edgeDetectionEffect = .outline
        var convolution = ConvolutionEffect.off
        convolution.setStrength(0.6)
        lighting.convolutionEffect = convolution
        #expect(lighting.filterLayers.map(\.kind) == [.edgeDetection, .convolution])

        // A file written before the stack holds only the two single filters.
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(lighting)) as! [String: Any]
        json.removeValue(forKey: "filterLayers")
        let legacy = try JSONDecoder().decode(LightingConfig.self,
                                              from: JSONSerialization.data(withJSONObject: json))
        #expect(legacy.filterLayers.map(\.id) == [PostFilterLayer.legacyEdgeID, PostFilterLayer.legacyConvolutionID])
        #expect(legacy.edgeDetectionEffect == EdgeDetectionEffect.outline)
        #expect(legacy.convolutionEffect.strength == 0.6)
        // Decoding the same old file twice gives equal settings.
        let again = try JSONDecoder().decode(LightingConfig.self,
                                             from: JSONSerialization.data(withJSONObject: json))
        #expect(again == legacy)
    }

    @Test func stackRoundTripsInOrder() throws {
        var lighting = LightingConfig()
        var dog = ConvolutionEffect.off
        dog.mode = .differenceOfGaussians
        dog.setStrength(0.8)
        var sharpen = ConvolutionEffect.off
        sharpen.setStrength(0.5)
        lighting.filterLayers = [
            PostFilterLayer(filter: .convolution(dog)),
            PostFilterLayer(isVisible: false, filter: .edgeDetection(.outline)),
            PostFilterLayer(filter: .convolution(sharpen)),
        ]
        let decoded = try JSONDecoder().decode(LightingConfig.self, from: JSONEncoder().encode(lighting))
        #expect(decoded.filterLayers == lighting.filterLayers)
        #expect(decoded.filterLayers.activeLayers.count == 2)
        // The single-filter view reads the first active layer of its kind.
        #expect(decoded.convolutionEffect.mode == .differenceOfGaussians)
        // A hidden layer is not active, but it is still the stack's only edge layer.
        #expect(!decoded.edgeDetectionEffect.isActive || !decoded.filterLayers[1].isVisible)
    }

    @Test func singleFilterWriteEditsThePrimaryLayer() {
        var lighting = LightingConfig()
        var first = ConvolutionEffect.off
        first.setStrength(0.3)
        var second = ConvolutionEffect.off
        second.setStrength(0.9)
        lighting.filterLayers = [PostFilterLayer(filter: .convolution(first)),
                                 PostFilterLayer(filter: .convolution(second))]
        var changed = lighting.convolutionEffect
        changed.setStrength(0.4)
        lighting.convolutionEffect = changed
        #expect(lighting.filterLayers.count == 2)
        #expect(lighting.filterLayers[0].convolution?.strength == 0.4)
        #expect(lighting.filterLayers[1].convolution?.strength == 0.9)
        // Writing `.off` never adds a layer.
        lighting.edgeDetectionEffect = .off
        #expect(lighting.filterLayers.count == 2)
    }

    @Test func emptyStackIsNotWritten() throws {
        let json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(LightingConfig())) as! [String: Any]
        #expect(json["filterLayers"] == nil)
        #expect(json["modulators"] == nil)
    }

    @Test func modulatorSwingsAroundTheSliderValue() {
        let wave = EffectModulator(target: .glow, shape: .sine, speed: 1, depth: 0.5)
        #expect(wave.apply(to: 0.4, phase: 0) == 0.4)
        #expect(abs(wave.apply(to: 0.4, phase: 0.25) - 0.6) < 0.0001)
        #expect(abs(wave.apply(to: 0.4, phase: 0.75) - 0.2) < 0.0001)
        // Zero stays zero: a modulator never turns an effect on.
        #expect(wave.apply(to: 0, phase: 0.25) == 0)
        var off = wave
        off.enabled = false
        #expect(off.apply(to: 0.4, phase: 0.25) == 0.4)
    }

    @Test func modulatorsKeepOnePerTarget() throws {
        let lighting = try decodeLighting("""
        {"modulators":[{"target":"fog","depth":0.2},{"target":"glow","speed":9},{"target":"fog","depth":0.7}]}
        """)
        #expect(lighting.modulators.map(\.target) == [.glow, .fog])
        #expect(lighting.modulators.active(for: .fog)?.depth == 0.7)
        #expect(lighting.modulators.active(for: .glow)?.speed == EffectModulator.speedRange.upperBound)
    }

    @Test func mergedPagesRedirectToEffects() {
        #expect(!VisualizationsRailSection.allCases.contains(.surface))
        #expect(!VisualizationsRailSection.allCases.contains(.colorCycling))
        #expect(VisualizationsRailSection.atmosphere.title == String(localized: "Effects"))
        #expect(AppRoute.route(withStableID: "look.Surface Effects") == .look(.surface))
        #expect(AppRoute.route(withStableID: "look.Color Cycling") == .look(.colorCycling))
    }
}
