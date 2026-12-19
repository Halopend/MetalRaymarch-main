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
            // One tap per surface: the list is short, so every choice stays
            // in view; a long library scrolls sideways.
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(choices) { choice in
                        Button { choose(choice) } label: {
                            Label(choice.name, systemImage: choice.icon)
                                .font(.subheadline)
                                .lineLimit(1)
                                .padding(.horizontal, 10).padding(.vertical, 6)
                                .frame(minHeight: 32)
                                .background(Capsule().fill(choice == current ? Color.accentColor.opacity(0.22) : Color.secondary.opacity(0.12)))
                                .overlay(Capsule().strokeBorder(choice == current ? Color.accentColor : .clear, lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(choice == current ? .isSelected : [])
                    }
                }
                .padding(.vertical, 1)
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Surface Effect")
            .disabled(isCompiling)
            Text(current.summary(effect: config.effect))
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Label(current.appliesNote, systemImage: "info.circle")
                .font(.caption2).foregroundStyle(.secondary)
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

    // MARK: Choices

    struct Choice: Identifiable, Hashable {
        enum Kind { case standard, classic, simple, library(EmbeddedFormula) }
        let kind: Kind
        var id: String {
            switch kind {
            case .standard: "standard"
            case .classic: "classic"
            case .simple: "simple"
            case .library(let effect): "library.\(effect.id)"
            }
        }
        var name: String {
            switch kind {
            case .standard: String(localized: "Standard")
            case .classic: String(localized: "Classic")
            case .simple: String(localized: "Simple")
            case .library(let effect): effect.name
            }
        }
        var icon: String {
            switch kind {
            case .standard: "lightbulb.2"
            case .classic: "clock.arrow.circlepath"
            case .simple: "sun.min"
            case .library: "function"
            }
        }
        func summary(effect: EmbeddedFormula?) -> String {
            switch kind {
            case .standard:
                String(localized: "Scene colours with spotlight, sunlight, shadows, ambient occlusion and specular highlights.")
            case .classic:
                String(localized: "The February 2026 shading: spotlight and a fixed sun with sharp specular, no ambient fill.")
            case .simple, .library:
                effect?.formulaDescription?.localizedDisplay
                    ?? String(localized: "Surface shading defined by this effect, with its own controls and optional scene colours.")
            }
        }
        /// Which other controls this surface listens to.
        var appliesNote: String {
            switch kind {
            case .standard, .classic:
                String(localized: "Light Animation moves its spotlight. Lighting › Softness, Cell Shading and Ambient Occlusion apply.")
            case .simple:
                String(localized: "Its light is fixed: Light Animation and Lighting's shading controls don't apply. Fog, glow and grading still do.")
            case .library:
                String(localized: "It reads the spotlight Light Animation moves, but not Lighting's shading controls. Fog, glow and grading still apply.")
            }
        }
        static func == (lhs: Choice, rhs: Choice) -> Bool { lhs.id == rhs.id }
        func hash(into hasher: inout Hasher) { hasher.combine(id) }
    }

    private var choices: [Choice] {
        let library = appModel.formulaLibrary.entries.map(\.formula).filter {
            $0.effectKind == .surface && $0.id != BundledSurfaceEffects.simple.id
        }
        return [Choice(kind: .standard), Choice(kind: .classic), Choice(kind: .simple)]
            + library.map { Choice(kind: .library($0)) }
    }

    private var current: Choice {
        guard let effect = config.effect else {
            return Choice(kind: appModel.controlStateStore.color.classicStyles.contains(.shading) ? .classic : .standard)
        }
        return effect.id == BundledSurfaceEffects.simple.id ? Choice(kind: .simple) : Choice(kind: .library(effect))
    }

    private func choose(_ choice: Choice) {
        // Classic shading is a mode of the standard shader; any other surface
        // turns it off so the switch never claims a look it isn't drawing.
        setClassicShading(choice.id == Choice(kind: .classic).id)
        switch choice.kind {
        case .standard, .classic: select(.standard)
        case .simple: select(.simple())
        case .library(let effect): select(SurfaceEffectConfig(effect: effect, useSceneColors: true))
        }
    }

    private func setClassicShading(_ on: Bool) {
        let store = appModel.controlStateStore
        var styles = store.color.classicStyles
        if on { styles.insert(.shading) } else { styles.remove(.shading) }
        guard styles != store.color.classicStyles else { return }
        store.color.classicStyles = styles
        store.push(\.classicStyles, value: styles)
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
