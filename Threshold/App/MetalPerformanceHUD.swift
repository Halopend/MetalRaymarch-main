#if DEBUG && (os(macOS) || os(iOS))
import Foundation

/// Apple's Metal Performance HUD (frame rate, GPU time, memory) over the
/// viewport in Debug builds, however the app is started. Vision Pro has no
/// such display: its SDK does not include the library that draws it.
enum MetalPerformanceHUD {
    /// Metal reads this variable once, when the process makes its first
    /// device, so call this from the app's `init`. Setting
    /// `CAMetalLayer.developerHUDProperties` alone does not load the display.
    /// To run without it, set `MTL_HUD_ENABLED=0` in the scheme.
    static func enable() {
        let environment = ProcessInfo.processInfo.environment
        // Tests and benchmark captures measure frames, so keep it out of them.
        guard !BenchmarkMode.isActive,
              environment["THRESHOLD_HEADLESS_TEST_HOST"] != "1",
              environment["XCTestConfigurationFilePath"] == nil else { return }
        setenv("MTL_HUD_ENABLED", "1", 0)
    }
}
#endif
