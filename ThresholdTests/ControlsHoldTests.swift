#if os(macOS)
import AppKit
import SwiftUI
import Testing
@testable import Threshold

/// The Mac's slide-over controls hide shortly after a menu closes. A file
/// panel opened from one of their menus closes with them, so the controls
/// have to stay while it is up.
@MainActor
@Suite("Controls stay open behind their file panels")
struct ControlsHoldTests {
    /// Tearing an AppModel down during its launch work can crash the test host.
    private static var apps: [AppModel] = []

    @Observable final class Presentation {
        var isPresented = false
        var isMounted = true
    }

    private struct Host: View {
        let presentation: Presentation
        var body: some View {
            if presentation.isMounted {
                Color.clear.holdsControlsOpen(while: presentation.isPresented)
            }
        }
    }

    private func settles(_ app: AppModel, holding: Bool) async throws -> Bool {
        for _ in 0..<100 {
            if app.isMenuInteractionActive == holding { return true }
            try await Task.sleep(for: .milliseconds(20))
        }
        return false
    }

    @Test("Held while presented, released on close and when the host goes away")
    func holdsAndReleases() async throws {
        let app = AppModel()
        Self.apps.append(app)
        app.pendingSceneEditsBackupTask?.cancel()
        try #require(!app.isMenuInteractionActive)
        let presentation = Presentation()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 80, height: 80),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: Host(presentation: presentation).environment(app))
        window.orderFrontRegardless()
        defer { window.contentView = nil; window.close() }

        presentation.isPresented = true
        #expect(try await settles(app, holding: true))
        presentation.isPresented = false
        #expect(try await settles(app, holding: false))

        presentation.isPresented = true
        #expect(try await settles(app, holding: true))
        presentation.isMounted = false
        #expect(try await settles(app, holding: false))
    }
}
#endif
