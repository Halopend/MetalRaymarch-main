#if os(macOS)
import AppKit
import MetalKit
import SwiftUI
import Testing
@testable import Threshold

/// Opt in with TEST_RUNNER_THRESHOLD_LIVE_FPS_TEST=1 when running xcodebuild
/// on a Mac with a display. This test briefly presents a real Metal viewport.
@MainActor
struct ViewportFrameRateTests {
    @Test("The live viewport publishes FPS and follows a lower frame limit",
          .enabled(if: ProcessInfo.processInfo.environment["THRESHOLD_LIVE_FPS_TEST"] == "1"))
    func liveIndicator() async throws {
        let app = try #require(AppModel.shared)
        let wasActive = app.isAppActive
        let window = NSPanel(contentRect: NSRect(x: 50, y: 50, width: 550, height: 220),
                             styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        let view = NSHostingView(rootView:
            ThresholdMacRenderView(appModel: app, allowsPointerRadialPassthrough: false)
                .overlay(alignment: .topLeading) { FPSIndicatorView().environment(app) }
                .frame(width: 550, height: 220))
        window.contentView = view
        window.isReleasedWhenClosed = false
        window.orderFrontRegardless()
        defer {
            window.orderOut(nil)
            window.contentView = nil
            window.close()
            app.isAppActive = wasActive
        }
        func metalView(_ view: NSView) -> MTKView? {
            if let metal = view as? MTKView { return metal }
            for child in view.subviews {
                if let metal = metalView(child) { return metal }
            }
            return nil
        }
        func waitForRate(_ matches: (Double) -> Bool, attempts: Int) async throws -> Bool {
            for _ in 0..<attempts {
                app.isAppActive = true
                try await Task.sleep(for: .milliseconds(500))
                let metrics = app.renderMetrics
                print("Viewport \(metrics.fpsLabel) \(metrics.fpsReadout), \(metrics.upscalerPath)")
                if matches(metrics.fps) { return true }
            }
            return false
        }
        // Allow cold shader compilation. Start from a rate clearly above
        // the cap so that hitting it requires the readout to change.
        let live = try await waitForRate({ $0 > 20 }, attempts: 180)
        try #require(live)
        let metal = try #require(metalView(view))
        metal.preferredFramesPerSecond = 10
        let slowed = try await waitForRate({ abs($0 - 10) < 1.5 }, attempts: 12)
        #expect(slowed)
        metal.preferredFramesPerSecond = 120
        let recovered = try await waitForRate({ $0 > 20 }, attempts: 16)
        #expect(recovered)
    }
}
#endif
