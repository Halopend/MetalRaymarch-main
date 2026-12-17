import Foundation
import Observation
import SwiftUI

/// One tile the Shortcut page can show: a catalog toggle, or Record Session.
struct QuickToggleCandidate: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let icon: String
}

/// The user's choice and order of Shortcut tiles.
///
/// `itemIDs == nil` keeps the catalog's grouped default. Once customized, the
/// page shows one grid in the saved order. Saved IDs that the current fractal
/// or platform doesn't offer are skipped, not forgotten, so switching scenes
/// never loses a choice.
@MainActor
@Observable
final class QuickToggleArrangement {
    static let shared = QuickToggleArrangement()
    static let recordSessionID = "session.record"
    static let defaultsKey = "QuickToggles.arrangement.v1"

    @ObservationIgnored private let defaults: UserDefaults
    private(set) var itemIDs: [String]?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        itemIDs = defaults.stringArray(forKey: Self.defaultsKey)
    }

    var isCustomized: Bool { itemIDs != nil }

    /// Saves `shown`, in order. IDs saved earlier that aren't offered right
    /// now (`offered` lacks them) keep their place after the shown ones.
    func save(shown: [String], offered: [String]) {
        let offeredSet = Set(offered)
        let kept = (itemIDs ?? []).filter { !offeredSet.contains($0) && !shown.contains($0) }
        let ids = Self.unique(shown + kept)
        itemIDs = ids
        defaults.set(ids, forKey: Self.defaultsKey)
    }

    func restoreDefault() {
        itemIDs = nil
        defaults.removeObject(forKey: Self.defaultsKey)
    }

    /// The saved order limited to what is offered now.
    static func shown(saved: [String], offered: [String]) -> [String] {
        let offeredSet = Set(offered)
        return unique(saved.filter(offeredSet.contains))
    }

    private static func unique(_ ids: [String]) -> [String] {
        var seen = Set<String>()
        return ids.filter { seen.insert($0).inserted }
    }
}

/// Choose which tiles the Shortcut page shows, and their order.
struct QuickToggleCustomizer: View {
    /// Every tile on offer, in the default order.
    let candidates: [QuickToggleCandidate]
    @Environment(\.dismiss) private var dismiss
    @State private var shown: [QuickToggleCandidate] = []
    @State private var loaded = false
    private var arrangement: QuickToggleArrangement { .shared }

    private var hidden: [QuickToggleCandidate] {
        let ids = Set(shown.map(\.id))
        return candidates.filter { !ids.contains($0.id) }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if shown.isEmpty {
                        Text("No tiles shown. Add some from the list below.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(shown) { item in
                        row(item, adding: false)
                    }
                    .onMove { shown.move(fromOffsets: $0, toOffset: $1) }
                    .onDelete { shown.remove(atOffsets: $0) }
                } header: {
                    Text("Shown")
                } footer: {
                    Text("Drag to reorder. Removed tiles move to the list below.")
                }

                if !hidden.isEmpty {
                    Section("More Tiles") {
                        ForEach(hidden) { item in
                            row(item, adding: true)
                        }
                    }
                }

                Section {
                    Button("Restore Default Layout", role: .destructive) {
                        arrangement.restoreDefault()
                        dismiss()
                    }
                    .disabled(!arrangement.isCustomized)
                }
            }
            #if !os(macOS)
            .environment(\.editMode, .constant(.active))
            #endif
            .navigationTitle(Text("Customize Shortcut"))
            #if !os(macOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        arrangement.save(shown: shown.map(\.id), offered: candidates.map(\.id))
                        dismiss()
                    }
                }
            }
        }
        .onAppear {
            guard !loaded else { return }
            loaded = true
            let byID = Dictionary(candidates.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            if let saved = arrangement.itemIDs {
                shown = QuickToggleArrangement.shown(saved: saved, offered: candidates.map(\.id))
                    .compactMap { byID[$0] }
            } else {
                shown = candidates
            }
        }
        #if os(macOS)
        .frame(minWidth: 380, idealWidth: 440, minHeight: 460, idealHeight: 560)
        #endif
    }

    private func row(_ item: QuickToggleCandidate, adding: Bool) -> some View {
        HStack(spacing: 12) {
            Image(systemName: item.icon)
                .symbolRenderingMode(.hierarchical)
                .frame(width: 24)
                .foregroundStyle(.secondary)
            Text(item.name)
            Spacer(minLength: 8)
            if adding {
                Button {
                    shown.append(item)
                } label: {
                    Image(systemName: "plus.circle.fill")
                        .foregroundStyle(.green)
                        .font(.title3)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Show \(item.name)"))
            } else {
                #if os(macOS)
                // macOS lists have no swipe-to-delete in edit mode.
                Button {
                    shown.removeAll { $0.id == item.id }
                } label: {
                    Image(systemName: "minus.circle.fill")
                        .foregroundStyle(.red)
                        .font(.title3)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Hide \(item.name)"))
                #endif
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAction(named: adding ? Text("Show") : Text("Hide")) {
            if adding { shown.append(item) } else { shown.removeAll { $0.id == item.id } }
        }
    }
}

/// Opens the customizer from the Shortcut page header.
struct QuickToggleCustomizeButton: View {
    let candidates: [QuickToggleCandidate]
    @State private var presented = false

    var body: some View {
        Button {
            presented = true
        } label: {
            Label("Customize", systemImage: "square.grid.2x2")
                .font(.subheadline.weight(.semibold))
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .help("Choose and order the Shortcut tiles")
        .sheet(isPresented: $presented) {
            QuickToggleCustomizer(candidates: candidates)
        }
    }
}
