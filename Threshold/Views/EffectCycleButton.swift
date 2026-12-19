import SwiftUI

/// The cycle button that sits beside a value on the Effects page. It is lit
/// while that value is cycling, and opens a popover with the cycle's controls.
/// The popover content is supplied by the caller, so any effect that can move
/// over time can offer one without a page of its own.
struct EffectCycleButton<Content: View>: View {
    let title: String
    let isActive: Bool
    @ViewBuilder var content: () -> Content
    @State private var isPresented = false

    static var width: CGFloat { 30 }

    var body: some View {
        Button {
            isPresented.toggle()
        } label: {
            Image(systemName: "arrow.triangle.2.circlepath")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(isActive ? Color.accentColor : Color.secondary)
                .frame(width: Self.width, height: Self.width)
                .background(Circle().fill(isActive ? Color.accentColor.opacity(0.18) : Color.clear))
                .overlay(Circle().strokeBorder(isActive ? Color.accentColor.opacity(0.8) : Color.secondary.opacity(0.35), lineWidth: 1))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(String(localized: "Cycle \(title)"))
        .accessibilityLabel(String(localized: "Cycle \(title)"))
        .accessibilityValue(isActive ? String(localized: "On") : String(localized: "Off"))
        .popover(isPresented: $isPresented, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 10) {
                Label(String(localized: "Cycle · \(title)"), systemImage: "arrow.triangle.2.circlepath")
                    .font(.headline)
                content()
            }
            .environment(\.sliderSensitivityEnabled, false)
            .padding(16)
            .frame(width: 360, alignment: .leading)
            .presentationCompactAdaptation(.popover)
        }
    }
}
