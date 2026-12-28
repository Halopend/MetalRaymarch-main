import SwiftUI

/// Carries the Quick Look extensions for people who do not have Threshold. macOS finds them once this app has been opened.
@main
struct ThresholdQuickLookApp: App {
    var body: some Scene {
        Window("Threshold Quick Look", id: "main") { AboutView() }
            .windowResizability(.contentSize)
    }
}

private struct AboutView: View {
    @State private var hasThreshold = false
    @State private var showsLicense = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 64, height: 64).accessibilityHidden(true)
                Text("Threshold Quick Look").font(.title.bold())
            }
            if hasThreshold {
                Label("Threshold is installed on this Mac and already includes this. You can delete this app.", systemImage: "checkmark.circle.fill").font(.headline)
            }
            Text("Finder now shows a picture of each Threshold scene. Select a scene and press the space bar for a larger one, then drag to turn it and scroll to zoom. Animations and formulas show a card with their name.")
            Text("Keep this app in the Applications folder. It does not have to stay open.")
            VStack(alignment: .leading, spacing: 8) {
                Text("If you see no pictures").font(.headline)
                Text("In System Settings, open General > Login Items & Extensions, then Quick Look, and turn on Threshold Preview and Threshold Thumbnails.")
                Button("Open System Settings") {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension")!)
                }
            }
            Divider()
            HStack {
                Text("Free software under the GNU General Public License, version 3.").foregroundStyle(.secondary)
                Spacer()
                Button("License") { showsLicense = true }
                Link("Source Code", destination: URL(string: "https://github.com/Halopend/MetalRaymarch-main")!)
            }
            .font(.callout)
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(24)
        .frame(width: 560)
        .onAppear(perform: look)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in look() }
        .sheet(isPresented: $showsLicense) { LicenseView() }
    }

    private func look() { hasThreshold = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.puppypower.Threshold") != nil }
}

private struct LicenseView: View {
    @Environment(\.dismiss) private var dismiss
    private let text = Bundle.main.url(forResource: "LICENSE", withExtension: nil).flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""

    var body: some View {
        VStack(alignment: .trailing) {
            ScrollView { Text(verbatim: text).font(.caption.monospaced()).textSelection(.enabled).padding() }
            Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
        }
        .padding()
        .frame(width: 620, height: 520)
    }
}
