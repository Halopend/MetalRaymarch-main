import SwiftUI
import UniformTypeIdentifiers

struct SurfaceEffectsControls: View {
    let appModel: AppModel
    @Environment(\.openWindow) private var openWindow
    @State private var isImporting = false
    @State private var isCompiling = false
    @State private var errorMessage: String?
    @State private var exportURL: URL?
    @State private var selectionTask: Task<Void, Never>?

    private var config: SurfaceEffectConfig {
        let display = appModel.controlStateStore.display
        return display.surfaceEffect ?? (display.lightingMode == .simple ? .simple(ambient: display.simpleAmbientFill) : .standard)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Surface Effects", systemImage: "lightbulb.2").font(.headline)
            Menu {
                Button("Standard") { select(.standard) }
                Button("Simple (Bundled)") { select(.simple()) }
                ForEach(appModel.formulaLibrary.entries.filter { $0.formula.effectKind == .surface }) { entry in
                    Button(entry.formula.name) {
                        select(SurfaceEffectConfig(effect: entry.formula, useSceneColors: entry.formula.id != BundledSurfaceEffects.simple.id))
                    }
                }
            } label: {
                HStack {
                    Text(config.effect?.name ?? "Standard")
                    Spacer()
                    Image(systemName: "chevron.up.chevron.down")
                }
            }
            .disabled(isCompiling)
            Text(config.effect?.formulaDescription ?? (config.effect == nil
                ? "Scene colors with spotlight, sunlight, shadows, ambient occlusion, and specular highlights."
                : "Surface shading defined by this effect, with its own controls and optional scene colors."))
                .font(.caption).foregroundStyle(.secondary)
            SurfaceEffectParameters(appModel: appModel)
            HStack {
                Button("Import .threshfx", systemImage: "square.and.arrow.down") { isImporting = true }
                #if os(macOS) || os(iOS)
                Button("New", systemImage: "plus") {
                    var effect = BundledSurfaceEffects.simple
                    effect.id = "user.surface.\(UUID().uuidString.lowercased())"
                    effect.name = "New Surface Effect"
                    edit(effect)
                }
                Button("Edit", systemImage: "pencil") {
                    if let effect = config.effect { edit(effect) }
                }.disabled(config.effect == nil)
                #endif
            }
            .controlSize(.small)
            if let effect = config.effect {
                Button("Prepare .threshfx Export", systemImage: "square.and.arrow.up") {
                    exportURL = EmbeddedFormulaContainer(formula: effect).exportToFile()
                    if exportURL == nil { errorMessage = "Could not export the surface effect." }
                }.controlSize(.small)
                if let exportURL { ShareLink("Share .threshfx", item: exportURL).controlSize(.small) }
            }
            if isCompiling { ProgressView("Compiling surface effect…").font(.caption) }
            if let errorMessage { Text(errorMessage).font(.caption).foregroundStyle(.red) }
        }
        .moduleCard(.blue)
        .fileImporter(isPresented: $isImporting, allowedContentTypes: [UTType(filenameExtension: "threshfx") ?? .json]) { result in
            switch result {
            case .success(let url): appModel.openExternalFile(url)
            case .failure(let error): errorMessage = error.localizedDescription
            }
        }
        .onChange(of: config.effect?.sourceHash) { _, _ in exportURL = nil }
        .onDisappear { selectionTask?.cancel() }
    }

    private func select(_ next: SurfaceEffectConfig) {
        selectionTask?.cancel()
        selectionTask = Task { @MainActor in
            isCompiling = true
            errorMessage = nil
            defer { isCompiling = false }
            switch await appModel.selectSurfaceEffect(next) {
            case .ready: break
            case .invalid(let error), .compileFailed(let error):
                if !Task.isCancelled { errorMessage = error.localizedDescription }
            default: errorMessage = "Open the renderer to apply this effect."
            }
        }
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

/// Shares the same independent parameter controls with Surface Effect Studio.
struct SurfaceEffectParameters: View {
    let appModel: AppModel
    private var config: SurfaceEffectConfig {
        let display = appModel.controlStateStore.display
        return display.surfaceEffect ?? (display.lightingMode == .simple ? .simple(ambient: display.simpleAmbientFill) : .standard)
    }
    var body: some View {
        if let effect = config.effect {
            Toggle("Use Scene Colors", isOn: Binding(get: { config.useSceneColors }, set: { value in
                update { $0.useSceneColors = value }
            }))
            Text("Uses the palette and Mapping Mode from Coloring. Turn off to let the effect supply its own colors.")
                .font(.caption2).foregroundStyle(.secondary)
            ForEach(effect.params.filter { $0.isHidden != true }) { parameter in
                if parameter.isBool == true {
                    Toggle(parameter.name, isOn: Binding(get: { config.value(at: parameter.index) >= 0.5 }, set: { value in
                        update { $0.setValue(value ? 1 : 0, at: parameter.index) }
                    }))
                } else if parameter.min < parameter.max {
                    VStack(alignment: .leading) {
                        HStack {
                            Text(parameter.name)
                            Spacer()
                            Text(config.value(at: parameter.index), format: .number.precision(.fractionLength(2)))
                                .monospacedDigit()
                        }.font(.caption)
                        Slider(value: Binding(get: { config.value(at: parameter.index) }, set: { value in
                            update { $0.setValue(value, at: parameter.index) }
                        }), in: parameter.min...parameter.max)
                    }
                }
            }
        }
    }
    private func update(_ change: (inout SurfaceEffectConfig) -> Void) {
        var next = config
        change(&next)
        appModel.renderSettings.surfaceEffect = next
        appModel.controlStateStore.display.surfaceEffect = next
    }
}
