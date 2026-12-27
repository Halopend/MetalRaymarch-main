import Testing
@testable import Threshold

@Suite("Anti-aliasing method")
struct MetalFXModeSettingTests {
    @Test("Temporal is the Mac default, Edge AA the iPhone and iPad one; Off, Edge AA and Temporal are the choices")
    func temporalLeads() {
        #if os(iOS)
        #expect(MetalFXModeSetting.Method.defaultMethod == .edge)
        #else
        #expect(MetalFXModeSetting.Method.defaultMethod == .temporal)
        #expect(MetalFXModeSetting.Method.available == [.off, .edge, .temporal])
        #endif
    }

    @Test("Temporal takes scales down to a third, and never renders more pixels than a lower one asked for")
    func temporalScaleLimit() {
        #expect(MetalFXModeSetting.temporalFits(scale: 0.33))
        #expect(MetalFXModeSetting.temporalFits(scale: 0.5))
        // iPhone and iPad go lower: 32%, 25% (their default until Dec 2026) and the 10% floor.
        #expect(!MetalFXModeSetting.temporalFits(scale: 0.32))
        #expect(!MetalFXModeSetting.temporalFits(scale: 0.25))
        #expect(!MetalFXModeSetting.temporalFits(scale: 0.10))
    }

    @Test("The scaler's memory estimate covers its textures and history")
    func temporalMemoryEstimate() {
        // iPhone, half scale, half-float colour: about 136 MB.
        let bytes = ViewportTemporalUpscaler.estimatedBytes(inputWidth: 660, inputHeight: 1434,
                                                            outputWidth: 1320, outputHeight: 2868, colorBytes: 8)
        #expect(bytes == 660 * 1434 * 16 + 1320 * 2868 * 32)
    }

    @Test("Each method picks its scaler and whether single-frame paths smooth edges")
    func methodsMapToScalers() {
        let saved = MetalFXModeSetting.renderMethod
        defer { MetalFXModeSetting.renderMethod = saved }
        MetalFXModeSetting.renderMethod = .off
        #expect(MetalFXModeSetting.renderMode == .spatial && !MetalFXModeSetting.antialiasesUpscale)
        MetalFXModeSetting.renderMethod = .edge
        #expect(MetalFXModeSetting.renderMode == .spatial && MetalFXModeSetting.antialiasesUpscale)
        MetalFXModeSetting.renderMethod = .temporal
        #expect(MetalFXModeSetting.renderMode == .temporal && MetalFXModeSetting.antialiasesUpscale)
    }

    @Test("The live readout tells Off, Edge AA and Temporal apart")
    @MainActor
    func readoutFollowsMethod() {
        let metrics = RenderMetrics()
        metrics.upscalerPath = "Spatial"
        let off = metrics.upscalerReadout
        metrics.smoothsEdges = true
        let edge = metrics.upscalerReadout
        metrics.upscalerPath = "Temporal"
        metrics.smoothsEdges = false
        #expect(off == "Spatial".localizedDisplay)
        #expect(edge == "\(off) + \(String(localized: "Edge AA"))")
        #expect(metrics.upscalerReadout == "Temporal".localizedDisplay)
    }
}
