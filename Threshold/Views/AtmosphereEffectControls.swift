import SwiftUI

/// Picks the scene's custom atmosphere (a `.threshfx` of kind "atmosphere")
/// with one tap, and shows its parameters. It compiles into the scene's
/// shader alongside the surface effect, so a change can take a moment.
struct AtmosphereEffectControls: View {
    let appModel: AppModel
    @State private var isCompiling = false
    @State private var errorMessage: String?
    @State private var importRequest: EmbeddedFormula?
    @State private var selectionTask: Task<Void, Never>?

    private var config: SurfaceEffectConfig { appModel.renderSettings.surfaceEffect }
    private var current: EmbeddedFormula? { appModel.controlStateStore.display.surfaceEffect?.atmosphere ?? config.atmosphere }

    private var available: [EmbeddedFormula] {
        appModel.effectCatalog.all(of: .atmosphere)
    }

    var body: some View {
        let sceneOnly = appModel.openSceneContent(of: .atmosphere)
        // The managed one in use, under whatever id the scene has it.
        let usedID = current.flatMap { appModel.effectCatalog.equivalent(of: $0)?.id }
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
                    EffectChip(name: String(localized: "None"), icon: "circle.slash", isSelected: current == nil) { select(nil) }
                    ForEach(available, id: \.id) { effect in
                        EffectChip(name: effect.name.localizedDisplay, icon: "cloud.fog", isSelected: usedID == effect.id) { select(effect) }
                    }
                    if let own = sceneOnly {
                        EffectChip(name: own.name.localizedDisplay, icon: "link",
                                   isSelected: current?.isSameCode(as: own) == true, sceneContent: own,
                                   onImport: { importRequest = own }) { select(own) }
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
                EffectUpdateNotice(appModel: appModel, effect: current)
                AtmosphereEffectParameters(appModel: appModel)
            } else {
                Text("Runs after fog and glow, with each ray's direction and distance. Write your own in Metal Studio.")
                    .font(.caption2).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let errorMessage { Text(errorMessage).font(.caption).foregroundStyle(.red) }
        }
        .importsSceneContent($importRequest)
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
