import Testing
@testable import Threshold

@Suite("MetalFX mode")
struct MetalFXModeSettingTests {
    @Test("Spatial is the default and the first choice; Temporal stays available on Mac")
    func spatialLeads() {
        #expect(MetalFXModeSetting.Mode.defaultMode == .spatial)
        #expect(MetalFXModeSetting.Mode.available == [.spatial, .temporal, .off])
    }
}
