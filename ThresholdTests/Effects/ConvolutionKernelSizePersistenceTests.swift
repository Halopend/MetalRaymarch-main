import Foundation
import Testing
@testable import Threshold

/// Every selectable kernel size must survive the scene save/load path.
@Suite("Convolution kernel size persistence")
struct ConvolutionKernelSizePersistenceTests {
    @Test("Kernel size survives a scene file round trip", arguments: ConvolutionEffect.supportedKernelSizes)
    func sceneFileRoundTrip(size: Int) throws {
        var effect = ConvolutionEffect.off
        effect.setKernelSize(size)
        effect.setStrength(0.8)
        #expect(effect.kernelSize == size)
        #expect(effect.parsedKernel.isValid)

        let settings = RenderSettings()
        settings.convolutionEffect = effect
        #expect(settings.convolutionEffect.kernelSize == size)

        let preset = FractalPreset.fromSettings(settings, name: "Kernel \(size)", settled: true)
        #expect(preset.convolutionEffect?.kernelSize == size)
        #expect(preset.sceneState?.lighting.convolutionEffect.kernelSize == size)

        let data = try SceneFileCodec.encode(preset, encoder: JSONEncoder())
        let decoded = try SceneFileCodec.decode(FractalPreset.self, from: data, decoder: JSONDecoder())
        #expect(decoded.convolutionEffect?.kernelSize == size)
        #expect(decoded.sceneState?.lighting.convolutionEffect.kernelSize == size)

        let fresh = RenderSettings()
        decoded.apply(to: fresh)
        #expect(fresh.convolutionEffect.kernelSize == size)
        #expect(fresh.convolutionEffect.kernelText == effect.kernelText)
        #expect(fresh.convolutionEffect.isActive)
    }
}
