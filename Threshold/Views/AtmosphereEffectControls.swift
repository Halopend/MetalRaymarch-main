import SwiftUI

/// Picks the scene's custom atmosphere (a `.threshfx` of kind "atmosphere")
/// with one tap, and shows its parameters. It compiles into the scene's
/// shader alongside the surface effect, so a change can take a moment.
struct AtmosphereEffectControls: View {
    let appModel: AppModel
    @State private var isCompiling = false
    @State private var errorMessage: String?
    @State private var selectionTask: Task<Void, Never>?

    private var config: SurfaceEffectConfig { appModel.renderSettings.surfaceEffect }
    private var current: EmbeddedFormula? { appModel.controlStateStore.display.surfaceEffect?.atmosphere ?? config.atmosphere }

    private var available: [EmbeddedFormula] {
        let library = appModel.formulaLibrary.entries.map(\.formula).filter { $0.effectKind == .atmosphere }
        var seen = Set<String>()
        return (BundledAtmosphereEffects.all + library).filter { seen.insert($0.id).inserted }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Custom Atmosphere", systemImage: "cloud.fog").font(.headline)
                    .lineLimit(1)
                    .layoutPriority(1)
                Spacer(minLength: 8)
                // In the header, so it is in view and the controls below stay put.
                if isCompiling { compilingIndicator }
                EffectActionsMenu(appModel: appModel, kind: .atmosphere, current: current, makeDraft: {
                    var draft = BundledAtmosphereEffects.heightFog
                    draft.id = "user.atmosphere.\(UUID().uuidString.lowercased())"
                    draft.name = String(localized: "New Atmosphere")
                    // The scene shows the draft while it is being written.
                    select(draft)
                    return draft
                }, onError: { errorMessage = $0 })
                .disabled(isCompiling)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    chip(String(localized: "None"), icon: "circle.slash", selected: current == nil) { select(nil) }
                    ForEach(available, id: \.id) { effect in
                        chip(effect.name.localizedDisplay, icon: "cloud.fog", selected: current?.id == effect.id) { select(effect) }
                    }
                }
                .padding(.vertical, 1)
            }
            .disabled(isCompiling)
            if let current {
                if let description = current.formulaDescription {
                    Text(description.localizedDisplay)
                        .font(.caption2).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                AtmosphereEffectParameters(appModel: appModel)
            } else {
                Text("Runs after fog and glow, with each ray's direction and distance. Write your own in Metal Studio.")
                    .font(.caption2).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let errorMessage { Text(errorMessage).font(.caption).foregroundStyle(.red) }
        }
        .onDisappear { selectionTask?.cancel() }
    }

    /// The spinner with its text, or the spinner alone where the header is narrow.
    private var compilingIndicator: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Compiling atmosphere…")
                    .font(.caption).foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            ProgressView().controlSize(.small)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Compiling atmosphere…")
    }

    private func chip(_ name: String, icon: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(name, systemImage: icon)
                .font(.subheadline)
                .lineLimit(1)
                .padding(.horizontal, 10).padding(.vertical, 6)
                .frame(minHeight: 32)
                .background(Capsule().fill(selected ? Color.accentColor.opacity(0.22) : Color.secondary.opacity(0.12)))
                .overlay(Capsule().strokeBorder(selected ? Color.accentColor : .clear, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func select(_ effect: EmbeddedFormula?) {
        var next = config
        next.setAtmosphere(effect)
        selectionTask?.cancel()
        selectionTask = Task { @MainActor in
            isCompiling = true
            errorMessage = nil
            defer { isCompiling = false }
            switch await appModel.selectSurfaceEffect(next) {
            case .ready: break
            case .invalid(let error), .compileFailed(let error):
                if !Task.isCancelled { errorMessage = error.localizedDescription }
            default: errorMessage = String(localized: "Open the renderer to apply this atmosphere.")
            }
        }
    }
}
