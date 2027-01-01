#if os(macOS)
import AppKit
import SwiftUI
import Testing
@testable import Threshold

/// A system segmented control in the lazy list of mappings stopped the app
/// while the list was scrolled: its selection was set before its segments.
@MainActor
@Suite("Music mapping list")
struct MusicMappingListTests {
    /// Tearing an AppModel down during its launch work can crash the test host.
    private static var apps: [AppModel] = []

    private func views<T: NSView>(_ type: T.Type, in view: NSView) -> [T] {
        ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap { views(type, in: $0) }
    }

    @Test("The cards hold no system segmented control, from the first to the last")
    func cardsDrawTheirOwnSegments() async throws {
        let app = AppModel()
        Self.apps.append(app)
        app.pendingSceneEditsBackupTask?.cancel()
        let cache = app.controlStateStore
        cache.audioReactive.fractalAudioReactiveEnabled = true
        cache.setMusicReactiveMappings(
            MusicReactiveTarget.allCases.filter { $0.spaceWarpSlot == nil }.prefix(12)
                .map { $0.defaultMapping(enabled: true) }
        )
        try #require(cache.audioReactive.musicReactiveMappings.count == 12)

        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 400),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: MusicTabContent(
            cache: cache, musicService: app.musicService, audioHub: app.audioHub,
            renderSettings: app.renderSettings, tabSelection: .constant(.mappings)
        ).environment(app))
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.contentView = nil; window.close() }

        try await Task.sleep(for: .milliseconds(500))
        let scroll = try #require(views(NSScrollView.self, in: host).max {
            ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0)
        })
        #expect((scroll.documentView?.frame.height ?? 0) > 1200, "the list is longer than the window")
        for step in 0...10 {
            let end = max((scroll.documentView?.frame.height ?? 0) - scroll.contentView.bounds.height, 0)
            scroll.contentView.scroll(to: NSPoint(x: 0, y: end * CGFloat(step) / 10))
            scroll.reflectScrolledClipView(scroll.contentView)
            try await Task.sleep(for: .milliseconds(80))
            let curves = views(NSSegmentedControl.self, in: host).filter { $0.segmentCount == ResponseCurve.pickerCases.count }
            #expect(curves.isEmpty)
        }
    }
}
#endif
