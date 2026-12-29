//
//  EffectFileActions.swift
//  Threshold
//
//  The four things every kind of effect written in Metal offers, in one
//  order with one set of labels: New, Edit in Metal Studio, Import, Export.
//  Surface effects, atmospheres and filters all use these, so the menus
//  cannot drift apart again.
//

import SwiftUI
import UniformTypeIdentifiers

/// Menu titles shared by every effect kind.
enum EffectActionLabel {
    static func new(_ kind: EffectKind) -> String { String(localized: "New \(kind.displayName)…") }
    static var edit: String { String(localized: "Edit in Metal Studio…") }
    static var importFile: String { String(localized: "Import .threshfx…") }
    static var exportFile: String { String(localized: "Export .threshfx…") }
}

/// A `.threshfx` on its way out through the system's save panel.
struct ThreshFXDocument: FileDocument {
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

/// One pending export: the document and the file name the panel suggests.
struct ThreshFXExport {
    let document: ThreshFXDocument
    let fileName: String

    init(_ effect: EmbeddedFormula) {
        document = ThreshFXDocument(container: EmbeddedFormulaContainer(formula: effect))
        fileName = PresetManager.sanitizedExportFileNameStem(effect.name)
    }
}

extension View {
    /// Presents the save panel while `export` holds a document.
    func threshFXExporter(_ export: Binding<ThreshFXExport?>,
                          onError: @escaping (String) -> Void = { _ in }) -> some View {
        fileExporter(
            isPresented: Binding(get: { export.wrappedValue != nil },
                                 set: { if !$0 { export.wrappedValue = nil } }),
            document: export.wrappedValue?.document,
            contentType: ThreshFXDocument.contentType,
            defaultFilename: export.wrappedValue?.fileName
        ) { result in
            if case .failure(let error) = result { onError(error.localizedDescription) }
            export.wrappedValue = nil
        }
        .holdsControlsOpen(while: export.wrappedValue != nil)
    }

    /// Presents the open panel for a `.threshfx`. The file goes through
    /// `AppModel.openExternalFile`, so its import sheet says what it is and
    /// what it replaces before anything changes.
    func threshFXImporter(isPresented: Binding<Bool>, appModel: AppModel,
                          onError: @escaping (String) -> Void = { _ in }) -> some View {
        fileImporter(isPresented: isPresented, allowedContentTypes: [ThreshFXDocument.contentType]) { result in
            switch result {
            case .success(let url): appModel.openExternalFile(url)
            case .failure(let error): onError(error.localizedDescription)
            }
        }
        .holdsControlsOpen(while: isPresented.wrappedValue)
    }

    /// Keeps the Mac's slide-over controls on screen while `isPresented`.
    /// They hide shortly after a menu closes or the pointer leaves, and a file
    /// panel or dialog presented from inside them closes with its host.
    func holdsControlsOpen(while isPresented: Bool) -> some View {
        #if os(macOS)
        modifier(ControlsHold(isPresented: isPresented))
        #else
        self
        #endif
    }
}

#if os(macOS)
private struct ControlsHold: ViewModifier {
    let isPresented: Bool
    @Environment(AppModel.self) private var appModel
    @State private var isHolding = false

    func body(content: Content) -> some View {
        content
            .onChange(of: isPresented, initial: true) { _, presented in hold(presented) }
            .onDisappear { hold(false) }
    }

    private func hold(_ holds: Bool) {
        guard holds != isHolding else { return }
        isHolding = holds
        if holds { appModel.beginMenuAdjustment() } else { appModel.endMenuAdjustment() }
    }
}
#endif

/// Opens Metal Studio on an effect. There is no editor on Vision Pro.
@MainActor
func openMetalStudio(editing effect: EmbeddedFormula, appModel: AppModel, openWindow: OpenWindowAction) {
    appModel.formulaEditorSeed = FormulaEditorSeed(formula: effect, activatesImmediately: false)
    #if os(macOS)
    openWindow(id: AppModel.formulaEditorWindowID)
    #elseif os(iOS)
    appModel.openFormulaEditorHandler?()
    #endif
}

/// The "…" menu beside an effect picker: New, Edit, Import, Export.
struct EffectActionsMenu: View {
    let appModel: AppModel
    let kind: EffectKind
    /// The effect Edit and Export act on. Nil leaves both out.
    let current: EmbeddedFormula?
    /// Builds the draft New opens in Metal Studio (and may select it first).
    let makeDraft: () -> EmbeddedFormula
    var onError: (String) -> Void = { _ in }

    @Environment(\.openWindow) private var openWindow
    @State private var isImporting = false
    @State private var export: ThreshFXExport?

    // No article before the kind ("an Atmosphere"), and Vision Pro has no editor.
    private var menuHelp: String {
        #if os(macOS) || os(iOS)
        String(localized: "\(kind.displayName): edit, import or export")
        #else
        String(localized: "\(kind.displayName): import or export")
        #endif
    }

    var body: some View {
        HStack(spacing: 6) {
            // New stays in view, as the Add card does for fractal formulas.
            #if os(macOS) || os(iOS)
            Button {
                openMetalStudio(editing: makeDraft(), appModel: appModel, openWindow: openWindow)
            } label: {
                Label { Text(EffectActionLabel.new(kind)) } icon: { Self.glyph("plus") }
            }
            .labelStyle(.iconOnly)
            .controlSize(.small)
            .help(String(localized: "Write a new \(kind.displayName) in Metal Studio"))
            #endif
            actionsMenu
        }
    }

    /// One box for both glyphs: an ellipsis is far shorter than a plus, and
    /// a button sizes to its glyph, so without it the two differ in height.
    private static func glyph(_ name: String) -> some View {
        Image(systemName: name).frame(width: 16, height: 16)
    }

    private var actionsMenu: some View {
        Menu {
            #if os(macOS) || os(iOS)
            if let current {
                Button(EffectActionLabel.edit, systemImage: "pencil") {
                    openMetalStudio(editing: current, appModel: appModel, openWindow: openWindow)
                }
            }
            Divider()
            #endif
            Button(EffectActionLabel.importFile, systemImage: "square.and.arrow.down") { isImporting = true }
            if let current {
                EffectExportMenuItem(effect: current, export: $export)
            }
        } label: {
            Label { Text("\(kind.displayName) Actions") } icon: { Self.glyph("ellipsis") }
                .labelStyle(.iconOnly)
        }
        .menuIndicator(.hidden)
        .controlSize(.small)
        .fixedSize()
        .help(menuHelp)
        .threshFXImporter(isPresented: $isImporting, appModel: appModel, onError: onError)
        .threshFXExporter($export, onError: onError)
    }
}

/// The Export item on its own, for a menu that owns the exporter.
private struct EffectExportMenuItem: View {
    let effect: EmbeddedFormula
    @Binding var export: ThreshFXExport?

    var body: some View {
        Button(EffectActionLabel.exportFile, systemImage: "square.and.arrow.up") {
            export = ThreshFXExport(effect)
        }
    }
}

/// Export as a stand-alone button, where there is no "…" menu to hold it
/// (a Post Processing layer's card).
struct EffectExportButton: View {
    let effect: EmbeddedFormula
    var onError: (String) -> Void = { _ in }
    @State private var export: ThreshFXExport?

    var body: some View {
        EffectExportMenuItem(effect: effect, export: $export)
            .threshFXExporter($export, onError: onError)
    }
}
