import SwiftUI

/// Nonmodal feedback: library work must never cover or disable scene controls.
struct LibraryLoadingBanner: View {
    let status: LibraryLoadingStatus

    var body: some View {
        HStack(spacing: 12) {
            ProgressView().controlSize(.small)
            VStack(alignment: .leading, spacing: 4) {
                Text(status.title).font(.callout.weight(.semibold))
                Text(status.detail).font(.caption).foregroundStyle(.secondary)
                if let fraction = status.fractionCompleted {
                    ProgressView(value: fraction).tint(.cyan)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(maxWidth: 360, alignment: .leading)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(.cyan.opacity(0.3), lineWidth: 1))
        .accessibilityElement(children: .combine)
        .allowsHitTesting(false)
    }
}
