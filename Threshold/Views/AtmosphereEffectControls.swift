import SwiftUI

/// Picks the scene's custom atmosphere (a `.threshfx` of kind "atmosphere")
/// with one tap, and shows its parameters. It compiles into the scene's
/// shader alongside the surface effect, so a change can take a moment.
struct AtmosphereEffectControls: View {
    let appModel: AppModel
    @Environment(\.openWindow) private var openWindow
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
                Text("Custom Atmosphere").font(.subheadline.weight(.medium))
                Spacer()
                #if os(macOS) || os(iOS)
                Menu {
                    Button("New Atmosphere…", systemImage: "plus") {
                        var draft = BundledAtmosphereEffects.heightFog
                        draft.id = "user.atmosphere.\(UUID().uuidString.lowercased())"
                        draft.name = String(localized: "New Atmosphere")
                        select(draft)
                        edit(draft)
                    }
                    if let current {
                        Button("Edit in Studio…", systemImage: "pencil") { edit(current) }
                    }
                } label: {
                    Label("Atmosphere Actions", systemImage: "ellipsis").labelStyle(.iconOnly)
                }
                .menuIndicator(.hidden)
                .controlSize(.small)
                .fixedSize()
                #endif
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    chip(String(localized: "None"), icon: "circle.slash", selected: current == nil) { select(nil) }
                    ForEach(available, id: \.id) { effect in
                        chip(effect.name, icon: "cloud.fog", selected: current?.id == effect.id) { select(effect) }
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
                ForEach(current.params.filter { $0.isHidden != true && $0.min < $0.max }) { parameter in
                    EffectSliderRow(
                        icon: "slider.horizontal.3", label: parameter.name.localizedDisplay,
                        value: Binding(get: { config.atmosphereValue(at: parameter.index) },
                                       set: { value in update { $0.setAtmosphereValue(value, at: parameter.index) } }),
                        range: parameter.min...parameter.max, enabled: .constant(true),
                        onChanged: {
                            // Re-anchor music on a routed parameter, as other sliders do.
                            if current.id == BundledAtmosphereEffects.iterationGlowID, parameter.index == 0 {
                                appModel.controlStateStore.pushEffectParam(ParameterTargetID.Effect.iterationGlowIntensity,
                                                                           value: config.atmosphereValue(at: 0))
                            }
                        }, showToggle: false, allowsRangeOverride: false,
                        step: parameter.step >= 1 && parameter.step.rounded() == parameter.step ? parameter.step : nil)
                }
            } else {
                Text("Runs after fog and glow, with each ray's direction and distance. Write your own in Atmosphere Studio.")
                    .font(.caption2).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if isCompiling { ProgressView("Compiling atmosphere…").font(.caption) }
            if let errorMessage { Text(errorMessage).font(.caption).foregroundStyle(.red) }
        }
        .onDisappear { selectionTask?.cancel() }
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

    /// Parameter edits are uniforms: no recompile.
    private func update(_ change: (inout SurfaceEffectConfig) -> Void) {
        var next = config
        change(&next)
        appModel.renderSettings.surfaceEffect = next
        appModel.controlStateStore.display.surfaceEffect = next
    }

    private func edit(_ effect: EmbeddedFormula) {
        appModel.formulaEditorSeed = FormulaEditorSeed(formula: effect, activatesImmediately: false)
        #if os(macOS)
        openWindow(id: AppModel.formulaEditorWindowID)
        #elseif os(iOS)
        appModel.openFormulaEditorHandler?()
        #endif
    }
}
