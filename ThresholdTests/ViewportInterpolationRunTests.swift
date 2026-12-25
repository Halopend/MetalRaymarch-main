#if os(macOS)
import Foundation
import Metal
import QuartzCore
import Testing
@testable import Threshold

/// Drives the real viewport renderer, frame after frame, on the path iPhone
/// and iPad take. Needs the switch that turns that path on for a Mac, so it
/// runs only when asked:
/// `TEST_RUNNER_THRESHOLD_FI_SPATIAL=1 xcodebuild test -only-testing:ThresholdTests/ViewportInterpolationRunTests …`
@Suite("Frame interpolation on the iPhone and iPad path", .serialized,
       .enabled(if: ProcessInfo.processInfo.environment["THRESHOLD_FI_SPATIAL"] == "1"))
@MainActor
struct ViewportInterpolationRunTests {
    /// The two paths iPhone and iPad take: Temporal from a third up, and the
    /// single-frame upscale below it (chosen here by method, since the Mac's
    /// Render Scale does not go that low).
    @Test("Generated frames are shown on both upscales, and turning them off frees their textures",
          .timeLimit(.minutes(2)), arguments: [(MetalFXModeSetting.Method.temporal, "Temporal"), (.edge, "Spatial")])
    func interpolates(method: MetalFXModeSetting.Method, path: String) async throws {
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
        appModel.renderSettings.resolutionScale = 0.5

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
        let started = await draw(until: { metrics.upscalerPath == path + " ×2" }, seconds: 60)
        #expect(started, "path \(metrics.upscalerPath), status \(metrics.frameInterpolationStatus)")
        #expect(metrics.frameInterpolationStatus == .active)
        // Long enough for pairs to be presented, one after another.
        _ = await draw(until: { false }, seconds: 4)
        #expect(metrics.upscalerPath == path + " ×2")
        #expect(renderer.interpolationHoldsTextures)

        MetalFXModeSetting.renderFrameInterpolation = false
        let stopped = await draw(until: { metrics.upscalerPath == path }, seconds: 10)
        #expect(stopped, "path \(metrics.upscalerPath)")
        #expect(metrics.frameInterpolationStatus == .off)
        #expect(!renderer.interpolationHoldsTextures)
    }
}
#endif
