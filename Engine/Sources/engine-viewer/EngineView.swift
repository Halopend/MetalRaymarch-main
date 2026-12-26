import MetalKit
import SwiftUI
import Synchronization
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
        /// The MetalFX stage, once asked for, and what it last cost.
        private var stage: AnyObject?, cost = 0.0
        private let presents = Presents()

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
            // Pairs of frames want every refresh of the display.
            let rate = model.scalesUp && model.interpolates ? view.window?.screen?.maximumFramesPerSecond ?? 60 : 60
            if view.preferredFramesPerSecond != rate { view.preferredFramesPerSecond = rate }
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
                    (milliseconds, report) = try drawScaled(scene, with: renderer, options: options, on: drawable, layer: view.layer as? CAMetalLayer, seconds: passed)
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
        private func drawScaled(_ scene: VerifiedEngine.Scene, with renderer: Renderer, options: Renderer.Options, on drawable: CAMetalDrawable, layer: CAMetalLayer?, seconds: Double) throws -> (Double, String) {
            let stage = try self.stage as? MetalFXStage ?? MetalFXStage(device: renderer.device); self.stage = stage
            let w = drawable.texture.width, h = drawable.texture.height, share = model.resolution
            let made = try stage.draw(scene, camera: model.camera, with: renderer, width: w, height: h, share: share, options: options, interpolates: model.interpolates, seconds: seconds), t = made.times
            let total = t.scene + t.scaling + t.between; cost += 0.1 * (total - cost)
            // Each of a pair stays up for half the time the pair takes, or it would not look even.
            let hold = made.frames.count > 1 ? max(cost / 1000, 1 / 60.0) / 2 : 0
            for (i, frame) in made.frames.enumerated() {
                guard let target = i == 0 ? drawable : layer?.nextDrawable() else { break }
                let presents = presents; target.addPresentedHandler { presents.add($0.presentedTime) }
                stage.show(frame, on: target.texture) { if hold > 0 { $0.present(target, afterMinimumDuration: hold) } else { $0.present(target) } }
            }
            return (total, String(format: "MetalFX: %.1f ms to draw, %.1f to scale%@, %.0f shown a second", t.scene, t.scaling, model.interpolates ? String(format: ", %.1f between", t.between) : "", presents.perSecond))
        }
    }
}

/// How many frames reached the display in the last second.
private final class Presents: Sendable {
    private let times = Mutex<[Double]>([])
    func add(_ time: Double) { if time > 0 { times.withLock { $0.append(time); $0.removeAll { $0 < time - 1 } } } }
    var perSecond: Double { times.withLock { t in t.count > 1 ? Double(t.count - 1) / max(t.last! - t.first!, 1e-3) : 0 } }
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
