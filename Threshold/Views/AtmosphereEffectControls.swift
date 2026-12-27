import SwiftUI

/// Fog and Glow as the files the Verified Engine draws them from. Their `@param` lines say which controls they have and how
/// to show them, as for any other atmosphere, while the values stay where the app has always kept them.
enum EngineAtmospheres {
    static let fog = file("Fog"), glow = file("Glow")

    private static func file(_ name: String) -> EmbeddedFormula? {
        Bundle.main.url(forResource: name, withExtension: "threshfx", subdirectory: "VerifiedEngine")
            .flatMap { try? EmbeddedFormulaContainer.decode(fromContainerAt: $0).formula }
    }
}

/// One atmosphere in the list: a switch or a menu beside its name, then the controls its file declares.
struct AtmosphereCard<Trailing: View, Controls: View>: View {
    let name: String
    let icon: String
    var enabled: Binding<Bool>? = nil
    @ViewBuilder let trailing: () -> Trailing
    @ViewBuilder let controls: () -> Controls

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Label(name.localizedDisplay, systemImage: icon).font(.headline).lineLimit(1)
                Spacer(minLength: 8)
                trailing()
                if let enabled {
                    Toggle(name.localizedDisplay, isOn: enabled).labelsHidden().toggleStyle(.switch).compactSwitchSize()
                }
            }
            // Dimmed while off, not removed, so the switches of the cards below stay where they are.
            let isOn = enabled?.wrappedValue ?? true
            VStack(alignment: .leading, spacing: 8) { controls() }
                .disabled(!isOn)
                .opacity(isOn ? 1 : 0.45)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .moduleCard(.orange)
    }
}

/// The scene's own atmospheres after fog and glow, in the order they apply: add, reorder, adjust and remove.
struct AtmosphereEffectControls: View {
    let appModel: AppModel
    @State private var actionError: String?
    @State private var importRequest: EmbeddedFormula?

    /// One scene shader holds both the surface and the atmosphere, so a pick
    /// in either waits for the other to finish.
    private var isCompiling: Bool { appModel.isCompilingEffectSelection }
    private var ownSelection: AppModel.EffectSelection? {
        appModel.effectSelection.flatMap { $0.kind == .atmosphere ? $0 : nil }
    }
    private var errorMessage: String? { ownSelection?.failure ?? actionError }

    private var config: SurfaceEffectConfig { appModel.renderSettings.surfaceEffect }
    /// The store is observed, so the list follows a change made anywhere.
    private var layers: [AtmosphereLayer] { (appModel.controlStateStore.display.surfaceEffect ?? config).atmospheres }
    private var isFull: Bool { layers.count >= SurfaceEffectConfig.maximumAtmospheres }

    var body: some View {
        let layers = layers
        VStack(alignment: .leading, spacing: 12) {
            ForEach(Array(layers.enumerated()), id: \.element.id) { index, layer in
                AtmosphereCard(name: layer.effect.name, icon: "cloud.fog") {
                    layerMenu(index, of: layers.count, layer)
                } controls: {
                    if let description = layer.effect.formulaDescription {
                        Text(description.localizedDisplay)
                            .font(.caption2).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if !layer.effect.isReference { EffectUpdateNotice(appModel: appModel, effect: layer.effect) }
                    AtmosphereEffectParameters(appModel: appModel, layerID: layer.id)
                }
            }
            addRow
            if layers.count > 1, !EngineTrialSwitch.shared.status.isDrawing || !EngineTrialSwitch.shared.enabled {
                Text("The Standard Engine draws only the first of these. The Verified Engine draws them all.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let errorMessage { Text(errorMessage).font(.caption).foregroundStyle(.red) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .importsSceneContent($importRequest)
    }

    private func layerMenu(_ index: Int, of count: Int, _ layer: AtmosphereLayer) -> some View {
        HStack(spacing: 6) {
            Menu {
                Button("Move Up", systemImage: "arrow.up") { change { $0.swapAt(index, index - 1) } }.disabled(index == 0)
                Button("Move Down", systemImage: "arrow.down") { change { $0.swapAt(index, index + 1) } }.disabled(index == count - 1)
                Divider()
                Button("Remove", systemImage: "trash", role: .destructive) { change { $0.remove(at: index) } }
            } label: {
                Label("Order", systemImage: "arrow.up.arrow.down").labelStyle(.iconOnly)
            }
            .menuIndicator(.hidden)
            .controlSize(.small)
            .fixedSize()
            .accessibilityLabel(String(localized: "Move or remove \(layer.effect.name.localizedDisplay)"))
            EffectActionsMenu(appModel: appModel, kind: .atmosphere, current: layer.effect, makeDraft: newDraft, onError: { actionError = $0 })
        }
        .disabled(isCompiling)
    }

    private var addRow: some View {
        HStack(spacing: 10) {
            Menu {
                ForEach(appModel.effectCatalog.all(of: .atmosphere), id: \.id) { effect in
                    Button(effect.name.localizedDisplay) { add(effect) }
                }
                if let own = appModel.openSceneContent(of: .atmosphere) {
                    Divider()
                    Button(own.name.localizedDisplay, systemImage: "link") { add(own) }
                    Button("Add to Library…", systemImage: "square.and.arrow.down") { importRequest = own }
                }
            } label: {
                Label("Add Atmosphere", systemImage: "plus")
            }
            .fixedSize()
            .disabled(isFull || isCompiling)
            if isCompiling, ownSelection != nil { compilingIndicator }
            Spacer(minLength: 0)
            if layers.isEmpty {
                EffectActionsMenu(appModel: appModel, kind: .atmosphere, current: nil, makeDraft: newDraft, onError: { actionError = $0 })
                    .disabled(isCompiling)
            }
        }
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

    private func newDraft() -> EmbeddedFormula {
        var draft = BundledAtmosphereEffects.heightFog
        draft.id = "user.atmosphere.\(UUID().uuidString.lowercased())"
        draft.name = String(localized: "New Atmosphere")
        // The scene shows the draft while it is being written.
        if !isFull { add(draft) }
        return draft
    }

    private func add(_ effect: EmbeddedFormula) { change { $0.append(AtmosphereLayer(effect: effect)) } }

    private func change(_ edit: (inout [AtmosphereLayer]) -> Void) {
        var next = config
        edit(&next.atmospheres)
        actionError = nil
        appModel.chooseSurfaceEffect(next, for: .atmosphere)
    }
}
