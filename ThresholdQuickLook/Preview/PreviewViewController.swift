import Cocoa
import Quartz   // QLPreviewingController (QuickLookUI) on macOS
import ThresholdPreviewKit

/// Spacebar Quick Look preview for Threshold documents.
///
/// For fractal scenes it installs a live, draggable `InteractiveFractalView`
/// (orbit on drag, scroll to zoom). For everything else — animations, custom
/// formulas, and scenes that cannot be drawn — it shows the static image of
/// `ThresholdPreviewRender`. Both are made off the main thread.
final class PreviewViewController: NSViewController, QLPreviewingController {

    private let container: NSView = {
        let v = NSView(frame: NSRect(x: 0, y: 0, width: 900, height: 900))
        v.wantsLayer = true
        v.layer?.backgroundColor = NSColor.black.cgColor
        return v
    }()

    override func loadView() { self.view = container }

    func preparePreviewOfFile(at url: URL) async throws {
        if let view = await ThresholdPreviewRender.interactiveView(for: url) { embed(view) } else { installStatic(await Self.image(for: url)) }
    }

    private nonisolated static func image(for url: URL) async -> CGImage? {
        ThresholdPreviewRender.image(for: url, pixelSize: CGSize(width: 1024, height: 1024))
    }

    // MARK: Install

    @MainActor private func installStatic(_ cg: CGImage?) {
        let imageView = NSImageView()
        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.wantsLayer = true
        imageView.layer?.backgroundColor = NSColor.black.cgColor
        if let cg { imageView.image = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height)) }
        embed(imageView)
    }

    @MainActor private func embed(_ subview: NSView) {
        container.subviews.forEach { $0.removeFromSuperview() }
        subview.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(subview)
        NSLayoutConstraint.activate([
            subview.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            subview.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            subview.topAnchor.constraint(equalTo: container.topAnchor),
            subview.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
    }
}
