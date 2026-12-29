import Cocoa
import MetalKit
import simd

/// A live, draggable fractal view for the Quick Look preview.
///
/// Holds the scene's `RenderSettings` and re-renders on demand as the user
/// interacts:
///   * drag  → orbit (yaw/pitch applied on top of the scene's authored rotation)
///   * scroll → zoom (model scale, matching the app's desktop zoom semantics)
///
/// Rendering is on-demand (`isPaused` + `enableSetNeedsDisplay`) so an idle
/// preview costs nothing.
final class InteractiveFractalView: MTKView {

    private let settings: RenderSettings
    private let renderer: HeadlessRenderer
    private let baseRotation: simd_quatf
    private let baseScale: Float

    private var yaw: Float = 0     // radians, accumulated from horizontal drag
    private var pitch: Float = 0   // radians, accumulated from vertical drag
    private var zoom: Float = 1     // multiplies the scene's base scale

    private let orbitSensitivity: Float = 0.008
    private let zoomSensitivity: Float = 0.02

    /// The view for a scene file, or nil for any other document and for a scene
    /// that cannot be drawn. A first small picture is made off the main thread,
    /// so that the view finds the scene's shaders ready.
    nonisolated static func make(for url: URL) async -> InteractiveFractalView? {
        switch ThresholdPreviewRender.DocumentKind(url: url) {
        case .scene, .musicPreset: break
        default: return nil
        }
        guard let renderer = HeadlessRenderer.shared, let settings = ThresholdPreviewRender.settings(at: url),
              renderer.render(snapshot: settings.snapshot(), pixelSize: CGSize(width: 128, height: 128)) != nil else { return nil }
        return await MainActor.run { InteractiveFractalView(settings: settings, renderer: renderer) }
    }

    private init(settings: RenderSettings, renderer: HeadlessRenderer) {
        self.settings = settings
        self.renderer = renderer
        self.baseRotation = settings.worldRotation
        self.baseScale = settings.scale
        super.init(frame: .zero, device: renderer.device)

        colorPixelFormat = HeadlessRenderer.pixelFormat
        colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        framebufferOnly = true
        isPaused = true
        enableSetNeedsDisplay = true
        autoResizeDrawable = true
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
    }

    required init(coder: NSCoder) { fatalError("init(coder:) unavailable") }

    override var acceptsFirstResponder: Bool { true }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.makeFirstResponder(self)
        needsDisplay = true
    }

    // MARK: Interaction

    override func mouseDragged(with event: NSEvent) {
        yaw += Float(event.deltaX) * orbitSensitivity
        pitch += Float(event.deltaY) * orbitSensitivity
        applyCamera()
        needsDisplay = true
    }

    override func scrollWheel(with event: NSEvent) {
        // Scroll up (positive) zooms in.
        zoom *= (1 + Float(event.scrollingDeltaY) * zoomSensitivity)
        zoom = min(max(zoom, 0.15), 12.0)
        applyCamera()
        needsDisplay = true
    }

    override func rightMouseDragged(with event: NSEvent) {
        // Right-drag also orbits (convenience).
        mouseDragged(with: event)
    }

    private func applyCamera() {
        let qYaw = simd_quatf(angle: yaw, axis: SIMD3<Float>(0, 1, 0))
        let qPitch = simd_quatf(angle: pitch, axis: SIMD3<Float>(1, 0, 0))
        settings.worldRotation = simd_normalize(qYaw * qPitch * baseRotation)
        settings.scale = baseScale * zoom
    }

    // MARK: Draw

    override func draw(_ dirtyRect: NSRect) {
        renderer.render(snapshot: settings.snapshot(), in: self)
    }
}

extension ThresholdPreviewRender {
    /// The live view of a scene file; see `InteractiveFractalView.make(for:)`.
    public static func interactiveView(for url: URL) async -> NSView? { await InteractiveFractalView.make(for: url) }
}
