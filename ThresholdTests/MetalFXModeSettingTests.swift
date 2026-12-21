import Testing
@testable import Threshold

@Suite("Anti-aliasing method")
struct MetalFXModeSettingTests {
    @Test("Temporal is the Mac default; Off, Edge AA and Temporal are the choices")
    func temporalLeadsOnMac() {
        #if os(iOS)
        #expect(MetalFXModeSetting.Method.defaultMethod == .edge)
        #expect(MetalFXModeSetting.Method.available == [.off, .edge])
        #else
        #expect(MetalFXModeSetting.Method.defaultMethod == .temporal)
        #expect(MetalFXModeSetting.Method.available == [.off, .edge, .temporal])
        #endif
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
}
