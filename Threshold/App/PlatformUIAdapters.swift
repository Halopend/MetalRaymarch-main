import SwiftUI

#if os(macOS)
import AppKit
#elseif os(iOS) || os(visionOS)
import UIKit
#endif

/// Native image encoding kept out of reusable SwiftUI controls.
enum PlatformImageEncodingAdapter {
    @MainActor
    static func pngData<Content: View>(for content: Content, scale: CGFloat = 2) -> Data? {
        let renderer = ImageRenderer(content: content)
        renderer.scale = scale
        #if os(macOS)
        guard let image = renderer.nsImage,
              let tiffData = image.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiffData) else { return nil }
        return bitmap.representation(using: .png, properties: [:])
        #else
        return renderer.uiImage?.pngData()
        #endif
    }
}

/// Platform accessibility announcement seam used by shared views.
enum PlatformAccessibilityAdapter {
    @MainActor
    static func announce(_ message: String, urgent: Bool = false) {
        #if os(macOS)
        NSAccessibility.post(
            element: NSApplication.shared,
            notification: .announcementRequested,
            userInfo: [
                .announcement: message,
                .priority: (urgent
                    ? NSAccessibilityPriorityLevel.high
                    : NSAccessibilityPriorityLevel.medium).rawValue,
            ]
        )
        #else
        UIAccessibility.post(notification: .announcement, argument: message)
        #endif
    }
}

/// Finder behavior is native; shared views fall back to their SwiftUI share sheet.
enum PlatformFilePresentationAdapter {
    @MainActor
    static func revealIfSupported(_ url: URL) -> Bool {
        #if os(macOS)
        NSWorkspace.shared.activateFileViewerSelecting([url])
        return true
        #else
        return false
        #endif
    }
}

#if os(macOS)
/// Tracks whether AppKit's shared color panel is on screen.
///
/// Visibility — not key-window status — is the signal: `NSColorPanel` only
/// becomes key when one of its text fields needs it, and it resigns key the
/// moment the user clicks anywhere else while staying open. Keying a hold off
/// either would let the sidebar slide away, unmounting the `ColorPicker` and
/// leaving the still-open panel with no color well to drive.
@MainActor
private final class SystemColorPanelMonitor: ObservableObject {
    static let shared = SystemColorPanelMonitor()

    @Published private(set) var isPanelVisible = false

    private var panelObservation: NSKeyValueObservation?
    private var discoveryObserver: NSObjectProtocol?
    private var activationObserver: NSObjectProtocol?

    private init() {
        activationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        if NSColorPanel.sharedColorPanelExists {
            observe(NSColorPanel.shared)
        } else {
            // Don't instantiate the panel just to watch it; wait for AppKit to
            // create and show it the first time a color well is clicked.
            discoveryObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didUpdateNotification, object: nil, queue: .main
            ) { [weak self] note in
                guard note.object is NSColorPanel else { return }
                MainActor.assumeIsolated {
                    guard let self, self.panelObservation == nil else { return }
                    self.observe(NSColorPanel.shared)
                }
            }
        }
    }

    private func observe(_ panel: NSColorPanel) {
        if let discoveryObserver {
            NotificationCenter.default.removeObserver(discoveryObserver)
            self.discoveryObserver = nil
        }
        panelObservation = panel.observe(\.isVisible, options: [.initial, .new]) { [weak self] _, _ in
            // Deferred so an app deactivation (which hides the panel) has
            // finished updating `NSApp.isActive` before we look at it.
            DispatchQueue.main.async { self?.refresh() }
        }
    }

    private func refresh() {
        guard NSColorPanel.sharedColorPanelExists else { return }
        let visible = NSColorPanel.shared.isVisible
        // The panel hides while the app is in the background and comes back on
        // reactivation; that is not the user closing it, so keep the hold.
        if !visible && !NSApp.isActive { return }
        if isPanelVisible != visible { isPanelVisible = visible }
    }
}
#endif

private struct SystemColorPanelOwnershipModifier: ViewModifier {
    let begin: () -> Void
    let end: () -> Void
    #if os(macOS)
    @ObservedObject private var monitor = SystemColorPanelMonitor.shared
    @State private var isHolding = false
    #endif

    @ViewBuilder
    func body(content: Content) -> some View {
        #if os(macOS)
        content
            .onAppear { setHolding(monitor.isPanelVisible) }
            .onChange(of: monitor.isPanelVisible) { _, visible in setHolding(visible) }
            .onDisappear { setHolding(false) }
        #else
        content
        #endif
    }

    #if os(macOS)
    private func setHolding(_ holding: Bool) {
        guard isHolding != holding else { return }
        isHolding = holding
        if holding { begin() } else { end() }
    }
    #endif
}

extension View {
    /// Keeps a transient control surface alive for as long as AppKit's shared
    /// color panel is open. It is intentionally a no-op elsewhere.
    func retainsMenuDuringSystemColorPanel(
        begin: @escaping () -> Void,
        end: @escaping () -> Void
    ) -> some View {
        modifier(SystemColorPanelOwnershipModifier(begin: begin, end: end))
    }
}
