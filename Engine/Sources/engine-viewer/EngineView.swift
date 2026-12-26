import MetalKit
import SwiftUI
import VerifiedEngine

struct EngineView: NSViewRepresentable {
    let model: ViewerModel

    func makeCoordinator() -> Coordinator { Coordinator(model) }

    func makeNSView(context: Context) -> MTKView {
        let view = OrbitView(frame: .zero, device: context.coordinator.renderer?.device)
        view.model = model
        view.delegate = context.coordinator
        view.framebufferOnly = false   // the engine writes the picture straight into it
        view.colorPixelFormat = .bgra8Unorm
        view.autoResizeDrawable = false
        return view
    }
    func updateNSView(_ view: MTKView, context: Context) {}

    @MainActor final class Coordinator: NSObject, MTKViewDelegate {
        let model: ViewerModel, renderer: Renderer?
        private(set) var frames = 0
        private var meter = FrameMeter()
        private let started = CACurrentMediaTime()
        /// The scene as last drawn, on its way to the one the controls ask for.
        private var shown: VerifiedEngine.Scene?
        /// The MetalFX stage, once asked for.
        private var stage: AnyObject?

        init(_ model: ViewerModel) {
            self.model = model
            renderer = MTLCreateSystemDefaultDevice().flatMap { try? Renderer(device: $0) }
            super.init()
            if renderer == nil { model.message = "This Mac's GPU could not start the engine." }
        }
        func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}
        func draw(in view: MTKView) {
            guard let renderer, view.bounds.width > 1, view.bounds.height > 1 else { return }
            let backing = view.window?.backingScaleFactor ?? 2, scale = model.scalesUp ? backing : backing * model.resolution
            let wanted = CGSize(width: max(16, (view.bounds.width * scale).rounded()), height: max(16, (view.bounds.height * scale).rounded()))
            if view.drawableSize != wanted { view.drawableSize = wanted }
            guard let drawable = view.currentDrawable else { return }
            if model.turns { if model.stage == .scenes { model.look.x += 0.002 } else { model.orbit.x += 0.004 } }
            let now = CACurrentMediaTime() - started, passed = min(now - model.time, 0.1); model.time = now
            var scene = model.scene
            // Locked values are compiled in, so gliding would compile every frame.
            if !model.locks, let shown { scene = shown.moved(toward: scene, share: VerifiedEngine.Scene.share(of: passed, duration: model.glide)) }
            shown = scene
            let w = drawable.texture.width, h = drawable.texture.height
            do {
                let options = Renderer.Options(strategy: model.solves ? .solved : .marched, isExact: model.isExact, sharesRays: model.sharesRays, sharesShadows: model.sharesShadows, isLocked: model.locks, smoothsFrames: model.smoothsFrames)
                let milliseconds: Double; var report: String?
                if #available(macOS 26.0, *), model.scalesUp {
                    (milliseconds, report) = try drawScaled(scene, with: renderer, options: options, on: drawable)
                } else {
                    stage = nil; milliseconds = try renderer.render(scene, camera: model.camera, width: w, height: h, options: options).total
                    renderer.show(on: drawable, texture: drawable.texture)
                }
                frames += 1
                let end = CACurrentMediaTime(), before = meter.windows; meter.add(start: end - milliseconds / 1000, end: end)
                if meter.windows > before {   // a steady readout, and no view update per frame
                    model.meter = meter; model.stageReport = report
                    model.size = SIMD2(w, h); model.compiles = renderer.geometryCompiles; model.compileSeconds = renderer.lastCompileSeconds
                    if model.message != nil { model.message = nil }
                }
            } catch { model.message = "The scene could not be drawn: \(error.localizedDescription)" }
        }

        @available(macOS 26.0, *)
        private func drawScaled(_ scene: VerifiedEngine.Scene, with renderer: Renderer, options: Renderer.Options, on drawable: CAMetalDrawable) throws -> (Double, String) {
            let stage = try self.stage as? MetalFXStage ?? MetalFXStage(device: renderer.device); self.stage = stage
            let w = drawable.texture.width, h = drawable.texture.height, share = model.resolution
            let made = try stage.draw(scene, camera: model.camera, with: renderer, width: w, height: h, share: share, options: options), t = made.times
            stage.show(made.picture, on: drawable.texture) { $0.present(drawable) }
            return (t.scene + t.scaling, String(format: "MetalFX: %.1f ms to draw, %.1f to scale", t.scene, t.scaling))
        }
    }
}

/// Drag to orbit, scroll or pinch to zoom, double-click to go back.
final class OrbitView: MTKView {
    var model: ViewerModel?
    override var acceptsFirstResponder: Bool { true }
    override func mouseDown(with event: NSEvent) { if event.clickCount == 2 { model?.resetCamera() } }
    override func mouseDragged(with event: NSEvent) { model?.drag(event.deltaX, event.deltaY) }
    override func scrollWheel(with event: NSEvent) { model?.zoom(event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.scrollingDeltaY * 8) }
    override func magnify(with event: NSEvent) { model?.zoom(event.magnification * 100) }
}
