#if os(macOS)
import Foundation
import Metal
import QuartzCore
import Testing
@testable import Threshold

/// Drives the real viewport renderer with each engine. It takes several
/// seconds of GPU time, so it runs only when asked:
/// `TEST_RUNNER_THRESHOLD_SURFACE_ZOOM=1 xcodebuild test -only-testing:ThresholdTests/ViewportSurfaceZoomRunTests …`
@Suite("Zoom to Surface in the Mac viewport", .serialized,
       .enabled(if: ProcessInfo.processInfo.environment["THRESHOLD_SURFACE_ZOOM"] == "1"))
@MainActor
struct ViewportSurfaceZoomRunTests {
    @Test("Either engine finds the surface ahead, and a zoom keeps it where it is",
          .timeLimit(.minutes(3)), arguments: [false, true])
    func zooms(verified: Bool) async throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let appModel = AppModel()
        let layer = CAMetalLayer()
        layer.device = device
        layer.pixelFormat = .rgba16Float
        let size = CGSize(width: 640, height: 480)
        layer.drawableSize = size
        let input = ViewportInputAccumulator()
        let renderer = try #require(ViewportRenderer(
            device: device, appModel: appModel, inputController: input, metalLayer: layer,
            colorPixelFormat: .rgba16Float, depthPixelFormat: .depth32Float,
            clearColor: MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)))
        renderer.drawableSizeDidChange(size)

        let settings = appModel.renderSettings
        let wasVerified = EngineTrialSwitch.shared.enabled
        defer { EngineTrialSwitch.shared.enabled = wasVerified }
        EngineTrialSwitch.shared.enabled = verified
        settings.zoomToSurfaceEnabled = true

        func draw(until done: () -> Bool, seconds: Double) async -> Bool {
            let deadline = CACurrentMediaTime() + seconds
            while CACurrentMediaTime() < deadline {
                renderer.draw(appModel: appModel)
                try? await Task.sleep(for: .milliseconds(8))
                if done() { return true }
            }
            return false
        }
        let engineReady = { !verified || EngineTrialSwitch.shared.status.isDrawing }
        let found = await draw(until: { renderer.surfaceDistanceAhead != nil && engineReady() }, seconds: 120)
        #expect(found, "no surface found, engine \(EngineTrialSwitch.shared.status)")
        // The scene eases in as it opens: wait until the surface has stopped moving.
        var before = try #require(renderer.surfaceDistanceAhead)
        for _ in 0..<40 {
            _ = await draw(until: { false }, seconds: 0.5)
            let now = try #require(renderer.surfaceDistanceAhead)
            if abs(now - before) < before * 0.005 { break }
            before = now
        }
        let scale = settings.targetDetailScale
        print("Zoom to Surface, verified \(verified): surface \(before) ahead at zoom \(scale)")

        // A pinch inward, then time for it to glide out.
        for _ in 0..<20 {
            input.addZoom(delta: -3)
            _ = await draw(until: { false }, seconds: 0.05)
        }
        // The fingers have stopped: the zoom coasts on for a moment, then rests.
        let lifted = settings.targetDetailScale
        _ = await draw(until: { false }, seconds: 0.5)
        let coasting = settings.targetDetailScale
        _ = await draw(until: { false }, seconds: 3)
        let rested = settings.targetDetailScale
        _ = await draw(until: { false }, seconds: 0.5)
        print("Zoom to Surface, verified \(verified): zoom \(lifted) as the fingers stop, \(coasting) half a second on, \(rested) at rest")
        #expect(coasting > lifted * 1.03)
        #expect(rested > coasting * 1.01)
        #expect(settings.targetDetailScale == rested)
        let after = try #require(renderer.surfaceDistanceAhead)
        print("Zoom to Surface, verified \(verified): surface \(after) ahead at zoom \(settings.targetDetailScale)")
        #expect(settings.targetDetailScale > scale * 2)
        // New detail comes into the middle as it grows, so the distance found shifts a little.
        #expect(abs(after - before) < before * 0.15)

        // Far past where the shape's centre used to stop it, the zoom goes on, and the surface is held at its distance
        // though a closer look finds it thinner.
        for _ in 0..<130 {
            input.addZoom(delta: -3)
            _ = await draw(until: { false }, seconds: 0.03)
        }
        _ = await draw(until: { false }, seconds: 2)
        let deep = renderer.surfaceDistanceAhead
        print("Zoom to Surface, verified \(verified): surface \(deep.map { "\($0)" } ?? "none") ahead at zoom \(settings.targetDetailScale), position \(settings.targetPosition)")
        #expect(settings.targetDetailScale > scale * 500)
        let held = try #require(deep)
        #expect(abs(held - before) < before * 0.1)

        // A slow zoom, however long, stays in front of the surface. A fast one goes through it: the point of the
        // shape that was in the middle of the view ends up behind the eye.
        let eye = Float(3)
        func spot() -> Float { (eye - held - settings.targetPosition.z) / settings.targetDetailScale }
        func ahead(_ spot: Float) -> Float { eye - settings.targetPosition.z - settings.targetDetailScale * spot }
        let slowly = spot()
        for _ in 0..<12 {
            input.addZoom(delta: -3)
            _ = await draw(until: { false }, seconds: 0.03)
        }
        _ = await draw(until: { false }, seconds: 2)
        let slow = ahead(slowly), fast = spot()
        for _ in 0..<12 {
            input.addZoom(delta: -14)
            _ = await draw(until: { false }, seconds: 0.012)
        }
        _ = await draw(until: { false }, seconds: 2)
        print("Zoom to Surface, verified \(verified): the point in the middle is \(slow) ahead after a slow zoom and \(ahead(fast)) after a fast one, zoom \(settings.targetDetailScale)")
        #expect(slow > held * 0.5)
        #expect(ahead(fast) < 0)
    }
}
#endif
