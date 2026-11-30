import SwiftUI

/// Nonmodal feedback: library work must never cover or disable scene controls.
/// Appears only when loading outlasts `revealDelay`, so quick loads never
/// flash a banner over the render.
struct LibraryLoadingBanner: View {
    let status: LibraryLoadingStatus
    var revealDelay: Duration = .milliseconds(700)

    @State private var isRevealed = false

    var body: some View {
        Group {
            if isRevealed {
                banner.transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: isRevealed)
        .task {
            try? await Task.sleep(for: revealDelay)
            if !Task.isCancelled { isRevealed = true }
        }
    }

    private var banner: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.mini)
            VStack(alignment: .leading, spacing: 2) {
                Text(status.title).font(.caption.weight(.semibold))
                if let completed = status.completed, let total = status.total, total > 0 {
                    Text("\(completed) of \(total)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .frame(maxWidth: 220, alignment: .leading)
        .background(.ultraThinMaterial, in: Capsule())
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text("\(status.title) \(status.detail)"))
        .allowsHitTesting(false)
    }
}

/// Reads the status here so each progress update invalidates only the banner,
/// not the window that hosts it.
struct LibraryLoadingOverlay: View {
    @Environment(AppModel.self) private var appModel
    var insets = EdgeInsets(top: 16, leading: 16, bottom: 16, trailing: 16)

    var body: some View {
        if let status = appModel.libraryLoadingStatus {
            LibraryLoadingBanner(status: status)
                .padding(insets)
                .transition(.opacity)
        }
    }
}
