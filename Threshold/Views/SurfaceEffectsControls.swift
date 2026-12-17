import SwiftUI
import UniformTypeIdentifiers

struct SurfaceEffectsControls: View {
    let appModel: AppModel
    @Environment(\.openWindow) private var openWindow
    @State private var isImporting = false
    @State private var isCompiling = false
    @State private var errorMessage: String?
    @State private var isExporting = false
    @State private var exportDocument: SurfaceEffectDocument?
    @State private var exportName = "Surface Effect"
    @State private var selectionTask: Task<Void, Never>?

    private var config: SurfaceEffectConfig {
        let display = appModel.controlStateStore.display
        return display.surfaceEffect ?? (display.lightingMode == .simple ? .simple(ambient: display.simpleAmbientFill) : .standard)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Surface Effects", systemImage: "lightbulb.2").font(.headline)
                Spacer(minLength: 8)
                effectActions
            }
            Menu {
                Button("Standard") { select(.standard) }
                Button("Simple (Bundled)") { select(.simple()) }
                ForEach(appModel.formulaLibrary.entries.filter {
                    $0.formula.effectKind == .surface && $0.formula != BundledSurfaceEffects.simple
                }) { entry in
                    Button(entry.formula.name) {
                        select(SurfaceEffectConfig(effect: entry.formula, useSceneColors: entry.formula.id != BundledSurfaceEffects.simple.id))
                    }
                }
            } label: {
                Text(config.effect?.name ?? "Standard")
            }
            .accessibilityLabel("Surface Effect")
            .accessibilityValue(config.effect?.name ?? "Standard")
            .disabled(isCompiling)
            Text(config.effect?.formulaDescription?.localizedDisplay ?? (config.effect == nil
                ? String(localized: "Scene colors with spotlight, sunlight, shadows, ambient occlusion, and specular highlights.")
                : String(localized: "Surface shading defined by this effect, with its own controls and optional scene colors.")))
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            SurfaceEffectParameters(appModel: appModel)
            if isCompiling { ProgressView("Compiling surface effect…").font(.caption) }
            if let errorMessage { Text(errorMessage).font(.caption).foregroundStyle(.red) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .moduleCard(.blue)
        .fileImporter(isPresented: $isImporting, allowedContentTypes: [UTType(filenameExtension: "threshfx") ?? .json]) { result in
            switch result {
            case .success(let url): appModel.openExternalFile(url)
            case .failure(let error): errorMessage = error.localizedDescription
            }
        }
        .fileExporter(isPresented: $isExporting, document: exportDocument,
                      contentType: SurfaceEffectDocument.contentType, defaultFilename: exportName) { result in
            if case .failure(let error) = result { errorMessage = error.localizedDescription }
            exportDocument = nil
        }
        .onDisappear { selectionTask?.cancel() }
    }

    private var effectActions: some View {
        Menu {
            #if os(macOS) || os(iOS)
            Button("New Effect…", systemImage: "plus") {
                var effect = BundledSurfaceEffects.simple
                effect.id = "user.surface.\(UUID().uuidString.lowercased())"
                effect.name = String(localized: "New Surface Effect")
                edit(effect)
            }
            if let effect = config.effect {
                Button("Edit Effect…", systemImage: "pencil") { edit(effect) }
            }
            Divider()
            #endif
            Button("Import .threshfx…", systemImage: "square.and.arrow.down") { isImporting = true }
            if let effect = config.effect {
                Button("Export .threshfx…", systemImage: "square.and.arrow.up") {
                    errorMessage = nil
                    exportDocument = SurfaceEffectDocument(container: EmbeddedFormulaContainer(formula: effect))
                    exportName = PresetManager.sanitizedExportFileNameStem(effect.name)
                    isExporting = true
                }
            }
        } label: {
            Label("Effect Actions", systemImage: "ellipsis")
                .labelStyle(.iconOnly)
        }
        .menuIndicator(.hidden)
        .controlSize(.small)
        .disabled(isCompiling)
        .help("Create, edit, import, or export a surface effect")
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
            default: errorMessage = String(localized: "Open the renderer to apply this effect.")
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

private struct SurfaceEffectDocument: FileDocument {
    static var contentType: UTType { UTType(filenameExtension: "threshfx") ?? .json }
    static var readableContentTypes: [UTType] { [contentType] }
    let container: EmbeddedFormulaContainer

    init(container: EmbeddedFormulaContainer) {
        self.container = container
    }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else {
            throw CocoaError(.fileReadCorruptFile)
        }
        container = try JSONDecoder().decode(EmbeddedFormulaContainer.self, from: data)
        try container.formula.validate()
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: try container.encode())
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
                    Toggle(parameter.name.localizedDisplay, isOn: Binding(get: { config.value(at: parameter.index) >= 0.5 }, set: { value in
                        update { $0.setValue(value ? 1 : 0, at: parameter.index) }
                    }))
                } else if parameter.min < parameter.max {
                    let step = parameter.step >= 1 && parameter.step.rounded() == parameter.step ? parameter.step : nil
                    let key = step == nil && effect.id != BundledSurfaceEffects.simple.id ? "surface.\(effect.id).\(parameter.index)" : nil
                    VStack(alignment: .leading) {
                        HStack {
                            Text(parameter.name.localizedDisplay)
                            Spacer()
                            ParameterValueField(surfaceParameterBinding(parameter.index),
                                                in: parameter.min...parameter.max, step: step,
                                                rangeKey: key, allowsExtendedValues: key != nil)
                                .monospacedDigit()
                        }.font(.caption)
                        ParameterSlider(value: surfaceParameterBinding(parameter.index),
                                        in: parameter.min...parameter.max, step: step,
                                        rangeKey: key, showsValue: false, allowsRangeOverride: key != nil)
                    }
                }
            }
        }
    }
    private func surfaceParameterBinding(_ index: Int) -> Binding<Float> {
        Binding(get: { config.value(at: index) }, set: { value in
            update { $0.setValue(value, at: index) }
        })
    }
    private func update(_ change: (inout SurfaceEffectConfig) -> Void) {
        var next = config
        change(&next)
        appModel.renderSettings.surfaceEffect = next
        appModel.controlStateStore.display.surfaceEffect = next
    }
}
