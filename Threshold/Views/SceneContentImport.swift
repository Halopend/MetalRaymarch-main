//
//  SceneContentImport.swift
//  Threshold
//
//  A scene can carry a formula or effect that neither the app nor the library
//  has. While that scene is open, the pickers show it with a dashed outline;
//  importing it writes a `.threshfx` to the user's library, which offers it to
//  every scene and keeps it when the scene is deleted. Formulas, surface
//  effects, atmospheres and filters all do this with the pieces below.
//

import SwiftUI

// MARK: - What the open scene carries

extension EffectCatalog {
    /// The managed entry that is the same code as `item`: the one with its id
    /// where that matches, else any other of its kind.
    func equivalent(of item: EmbeddedFormula) -> EmbeddedFormula? {
        guard !item.isUnresolved else { return nil }
        if let same = managed(item.effectKind, id: item.id), same.isSameCode(as: item) { return same }
        return all(of: item.effectKind).first { $0.isSameCode(as: item) }
    }
}

extension AppModel {
    /// What the open scene has in use of `kind`, or was opened with, that
    /// nothing manages: the picker's one dashed entry. The scene's own stays
    /// listed after another is picked, so it can be picked again.
    func openSceneContent(of kind: EffectKind) -> EmbeddedFormula? {
        let catalog = effectCatalog
        func isSceneOnly(_ item: EmbeddedFormula) -> Bool {
            item.effectKind == kind && !item.isUnresolved && !item.isBundledConstructionPrimitive
                && !item.isUserPrimitive && catalog.equivalent(of: item) == nil
        }
        if let live = liveContent.first(where: isSceneOnly) { return live }
        return (sceneOpeningSource ?? editingScene?.source)?.resolved(in: catalog).scene.slots.first(where: isSceneOnly)
    }

    /// Every formula and effect the view uses now.
    var liveContent: [EmbeddedFormula] {
        let formula = activeEmbeddedFormula.flatMap {
            $0.effectKind != .fractal || renderSettings.fractalType == .custom ? $0 : nil
        }
        let surface = controlStateStore.display.surfaceEffect ?? renderSettings.surfaceEffect
        return ([formula, surface.effect, surface.atmosphere] + controlStateStore.lighting.filterLayers.map { $0.custom?.effect })
            .compactMap { $0 }
    }

    /// What importing `item` would replace: a library formula of the same
    /// identity whose code or controls differ.
    func libraryVersionReplaced(by item: EmbeddedFormula) -> EmbeddedFormula? {
        let filed = FormulaLibraryStore.libraryForm(of: item)
        return formulaLibrary.entries.first {
            $0.formula.effectKind == filed.effectKind && $0.formula.id == filed.id && !$0.formula.isSameVersion(as: filed)
        }?.formula
    }

    /// Writes `item` to the library as a `.threshfx`. `asCopy` files it under
    /// an identity of its own, beside a library version it differs from. When
    /// the open scene holds this very item, it names the library's file from
    /// here on.
    func importToLibrary(_ item: EmbeddedFormula, asCopy: Bool = false) throws {
        var filed = item
        if asCopy { filed.id = FormulaLibraryStore.variantID(of: item) }
        let saved = try formulaLibrary.save(filed).formula
        if liveContent.contains(where: { $0.effectKind == item.effectKind && $0.id == item.id && $0.isSameCode(as: item) }) {
            adoptLibraryIdentity(of: saved, replacing: item.id)
        }
    }
}

// MARK: - Importing, with its questions

extension View {
    /// Imports what `item` is set to, asking first when the library has a
    /// different version of it, and says so when it can't be saved.
    func importsSceneContent(_ item: Binding<EmbeddedFormula?>) -> some View {
        modifier(SceneContentImport(item: item))
    }
}

private struct SceneContentImport: ViewModifier {
    @Binding var item: EmbeddedFormula?
    @Environment(AppModel.self) private var appModel
    @State private var conflict: EmbeddedFormula?
    @State private var errorMessage: String?

    func body(content: Content) -> some View {
        content
            .onChange(of: item) { _, requested in
                guard let requested else { return }
                item = nil
                if appModel.libraryVersionReplaced(by: requested) != nil { conflict = requested } else { save(requested) }
            }
            .confirmationDialog("Replace the version in your library?", isPresented: Binding(
                get: { conflict != nil }, set: { if !$0 { conflict = nil } }
            ), titleVisibility: .visible, presenting: conflict) { formula in
                Button("Keep Both") { save(formula, asCopy: true) }
                Button("Replace", role: .destructive) { save(formula) }
                Button("Cancel", role: .cancel) {}
            } message: { formula in
                Text("Your library already has a different version of “\(formula.name)”. If you replace it, scenes that use the library’s version will use this one.")
            }
            .alert("Could Not Import to Library", isPresented: Binding(
                get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(errorMessage ?? "")
            }
            .holdsControlsOpen(while: conflict != nil || errorMessage != nil)
    }

    private func save(_ formula: EmbeddedFormula, asCopy: Bool = false) {
        do { try appModel.importToLibrary(formula, asCopy: asCopy) }
        catch { errorMessage = error.localizedDescription }
    }
}

/// The part of a scene card's menu that imports what the scene carries, one
/// piece at a time. Empty for a scene made of managed content.
struct SceneContentImportMenu: View {
    let preset: FractalPreset
    let onImport: (EmbeddedFormula) -> Void
    @Environment(AppModel.self) private var appModel

    private var carried: [EmbeddedFormula] {
        guard preset.carriesMetal else { return [] }
        let catalog = appModel.effectCatalog
        return preset.resolved(in: catalog).scene.unmanagedItems(in: catalog)
            .filter { catalog.equivalent(of: $0) == nil }
    }

    var body: some View {
        let carried = self.carried
        if !carried.isEmpty {
            Menu("Import to Library", systemImage: "square.and.arrow.down") {
                ForEach(carried, id: \.sourceHash) { item in
                    Button("\(item.effectKind.displayName): \(item.name.localizedDisplay)", systemImage: item.effectKind.icon) {
                        onImport(item)
                    }
                }
            }
        }
    }
}

// MARK: - Copies in other scenes

extension Sequence where Element == FractalPreset {
    /// How many of these scenes carry their own copy of `item`'s code. The
    /// name and the comments may differ.
    func countCarrying(_ item: EmbeddedFormula) -> Int {
        count { scene in
            scene.slots.contains {
                !$0.isUnresolved && $0.effectKind == item.effectKind
                    && $0.functionStem == item.functionStem && $0.isSameCode(as: item)
            }
        }
    }
}

/// How many scenes carry their own copy of a formula or effect, shown from
/// two up: the more there are, the better it is kept in the library.
struct SceneCopyBadge: View {
    let item: EmbeddedFormula
    @Environment(AppModel.self) private var appModel
    @State private var count = 0

    private struct Key: Equatable {
        let hash: String
        let scenes: Int
    }

    var body: some View {
        let presets = appModel.presetManager.presets
        Group {
            if count > 1 {
                Text(count, format: .number)
                    .font(.caption2.weight(.semibold).monospacedDigit())
                    .padding(.horizontal, 6).padding(.vertical, 1)
                    .background(Capsule().fill(Color.accentColor.opacity(0.22)))
                    .help(Self.note(count))
                    .accessibilityLabel(Self.note(count))
            } else {
                Color.clear.frame(width: 0, height: 0).accessibilityHidden(true)
            }
        }
        .task(id: Key(hash: item.sourceHash, scenes: presets.count)) {
            let item = item
            let found = await Task.detached(priority: .utility) { presets.countCarrying(item) }.value
            if !Task.isCancelled { count = found }
        }
    }

    static func note(_ count: Int) -> String {
        String(localized: "\(count) scenes carry a copy of this. Import it to your library to use it in any scene.")
    }
}

// MARK: - Chips

/// One choice in a row of effects. Dashed when only the open scene has it.
struct EffectChip: View {
    let name: String
    let icon: String
    let isSelected: Bool
    /// Set for an effect only the open scene carries.
    var sceneContent: EmbeddedFormula? = nil
    var onImport: (() -> Void)? = nil
    let action: () -> Void

    private var stroke: Color {
        if isSelected { return .accentColor }
        return sceneContent == nil ? .clear : .secondary.opacity(0.6)
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Label(name, systemImage: icon).font(.subheadline).lineLimit(1)
                if let sceneContent { SceneCopyBadge(item: sceneContent) }
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .frame(minHeight: 32)
            .background(Capsule().fill(isSelected ? Color.accentColor.opacity(0.22) : Color.secondary.opacity(0.12)))
            .overlay(Capsule().strokeBorder(stroke, style: sceneContent == nil
                                            ? StrokeStyle(lineWidth: 1) : StrokeStyle(lineWidth: 1.5, dash: [5, 3])))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .modifier(SceneContentHints(isSceneOnly: sceneContent != nil, onImport: onImport))
    }
}

/// The tooltip, spoken value and right-click import of a dashed entry.
private struct SceneContentHints: ViewModifier {
    let isSceneOnly: Bool
    let onImport: (() -> Void)?

    func body(content: Content) -> some View {
        if isSceneOnly, let onImport {
            content
                .contextMenu { Button("Import to Library", systemImage: "square.and.arrow.down", action: onImport) }
                .help("This effect comes from the open scene. Right-click to import it to your library.")
                .accessibilityValue("From this scene, not in your library")
                .accessibilityAction(named: Text("Import to Library"), onImport)
        } else {
            content
        }
    }
}
