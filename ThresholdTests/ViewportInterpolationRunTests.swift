#if os(macOS)
import Foundation
import Metal
import QuartzCore
import Testing
@testable import Threshold

/// Drives the real viewport renderer, frame after frame. It takes several
/// seconds of GPU time, so it runs only when asked:
/// `TEST_RUNNER_THRESHOLD_FI_LOG=1 xcodebuild test -only-testing:ThresholdTests/ViewportInterpolationRunTests …`
@Suite("Frame interpolation in the Mac viewport", .serialized,
       .enabled(if: ProcessInfo.processInfo.environment["THRESHOLD_FI_LOG"] == "1"))
@MainActor
struct ViewportInterpolationRunTests {
    /// The Mac keeps interpolation on the Temporal path
    /// (`FrameInterpolationGovernor.runsOffTemporal`): the other paths say why
    /// it is paused and draw as they do without it.
    @Test("Generated frames are shown on Temporal and nowhere else, and turning them off frees their textures",
          .timeLimit(.minutes(2)),
          arguments: [("Temporal", .temporal, 0.5), ("Spatial", .edge, 0.5), ("Direct", .edge, 1), ("Direct", .off, 1)]
              as [(String, MetalFXModeSetting.Method, Float)])
    func interpolates(path: String, method: MetalFXModeSetting.Method, scale: Float) async throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let appModel = AppModel()
        let layer = CAMetalLayer()
        layer.device = device
        layer.pixelFormat = .rgba16Float
        let size = CGSize(width: 640, height: 960)
        layer.drawableSize = size
        let renderer = try #require(ViewportRenderer(
            device: device, appModel: appModel, inputController: ViewportInputAccumulator(), metalLayer: layer,
            colorPixelFormat: .rgba16Float, depthPixelFormat: .depth32Float,
            clearColor: MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)))
        renderer.drawableSizeDidChange(size)

        let savedMethod = MetalFXModeSetting.renderMethod
        let savedInterpolation = MetalFXModeSetting.renderFrameInterpolation
        let savedScale = appModel.renderSettings.resolutionScale
        defer {
            MetalFXModeSetting.renderMethod = savedMethod
            MetalFXModeSetting.renderFrameInterpolation = savedInterpolation
            appModel.renderSettings.resolutionScale = savedScale
        }
        MetalFXModeSetting.renderMethod = method
        MetalFXModeSetting.renderFrameInterpolation = true
        appModel.renderSettings.resolutionScale = scale

        func draw(until done: () -> Bool, seconds: Double) async -> Bool {
            let deadline = CACurrentMediaTime() + seconds
            while CACurrentMediaTime() < deadline {
                renderer.draw(appModel: appModel)
                try? await Task.sleep(for: .milliseconds(8))
                if done() { return true }
            }
            return false
        }
        let metrics = appModel.renderMetrics
        if path != "Temporal" {
            let paused = await draw(until: { metrics.upscalerPath == path && metrics.frameInterpolationStatus == .needsTemporal }, seconds: 60)
            #expect(paused, "path \(metrics.upscalerPath), status \(metrics.frameInterpolationStatus)")
            _ = await draw(until: { false }, seconds: 1)
            #expect(metrics.frameInterpolationStatus == .needsTemporal)
            #expect(!metrics.upscalerReadout.contains("×2"))
            #expect(!renderer.interpolationHoldsTextures)
            return
        }
        let started = await draw(until: { metrics.upscalerPath == path && metrics.frameInterpolationStatus == .active }, seconds: 60)
        #expect(started, "path \(metrics.upscalerPath), status \(metrics.frameInterpolationStatus)")
        // Long enough for pairs to be presented, one after another.
        _ = await draw(until: { false }, seconds: 4)
        #expect(metrics.upscalerPath == path && metrics.frameInterpolationStatus == .active)
        #expect(metrics.upscalerReadout.contains("×2"))
        #expect(renderer.interpolationHoldsTextures)

        MetalFXModeSetting.renderFrameInterpolation = false
        let stopped = await draw(until: { metrics.frameInterpolationStatus == .off }, seconds: 10)
        #expect(stopped, "path \(metrics.upscalerPath)")
        #expect(!renderer.interpolationHoldsTextures)
    }
}
#endif
