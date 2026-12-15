import SwiftUI

extension EnvironmentValues {
    /// Set by a section's single info button. Controls stay bare until then.
    @Entry var showsExplanations = false
}

/// Owns the on/off state for one section, so explanations are a choice the
/// reader makes once per section instead of a button on every control.
struct ExplanationScope<Content: View>: View {
    @ViewBuilder let content: (Binding<Bool>) -> Content
    @State private var shown = false

    var body: some View {
        content($shown).environment(\.showsExplanations, shown)
    }
}

/// The section's info button. Hover help never appears on a phone, so this is
/// how the same text is reached on every device.
struct ExplanationsToggle: View {
    @Binding var isOn: Bool
    var tint: Color = .cyan
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    // Wide enough to tap, without making the section header taller.
    #if os(macOS)
    private static let hitSize = CGSize(width: 26, height: 22)
    #else
    private static let hitSize = CGSize(width: 44, height: 30)
    #endif

    var body: some View {
        Button {
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.15)) { isOn.toggle() }
        } label: {
            Image(systemName: isOn ? "info.circle.fill" : "info.circle")
                .foregroundStyle(isOn ? tint : .secondary)
                .frame(width: Self.hitSize.width, height: Self.hitSize.height)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(isOn ? "Hide explanations" : "Explain these controls")
        .accessibilityLabel("Explain these controls")
        .accessibilityValue(isOn ? "Shown" : "Hidden")
    }
}

/// A control with its tooltip text available in place when the section asks.
/// The text is a catalog key: pass a literal so it is extracted for translation.
struct Explained<Content: View>: View {
    let help: LocalizedStringResource
    var status: AnyView?
    @ViewBuilder let content: Content
    @Environment(\.showsExplanations) private var shown

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            content.help(Text(help))
            if let status { status }
            if shown {
                Text(help)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

struct ShaderBakeIcon: View {
    let state: ShaderBakeState

    var body: some View {
        switch state {
        case .baked:
            Image(systemName: state.icon).foregroundStyle(Color.green)
        case .compiling:
            Image(systemName: state.icon).foregroundStyle(Color.red)
        default:
            Image(systemName: state.icon)
        }
    }
}

/// The renderer writes its bake decision outside observation, from the render
/// loop. Poll it while the page is on screen. Nothing shows while baking is off.
struct ShaderBakeStatusLabel: View {
    let appModel: AppModel

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { _ in
            let state = appModel.shaderBakeState
            if state != .off {
                Label {
                    Text(state.title)
                } icon: {
                    ShaderBakeIcon(state: state)
                }
                    .font(.caption2)
                    .foregroundStyle(state == .baked ? Color.green : .secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Bake status")
                    .accessibilityValue(Text(state.title))
            }
        }
    }
}
