import SwiftUI
#if os(macOS)
import AppKit

/// An accessory on the quit alert works even after the main window closes.
@MainActor
@Observable
final class SceneQuitPrompt {
    let edits: [PendingSceneEdit]
    let openID: UUID?
    private(set) var selectedIDs: Set<UUID>
    @ObservationIgnored private weak var saveButton: NSButton?

    init(edits: [PendingSceneEdit], openID: UUID?, selectAll: Bool) {
        self.edits = edits
        self.openID = openID
        selectedIDs = selectAll || edits.count == 1 ? Set(edits.map(\.id)) : []
    }

    func select(_ id: UUID, _ selected: Bool) {
        if selected { selectedIDs.insert(id) } else { selectedIDs.remove(id) }
        updateSaveButton()
    }

    func selectAll(_ selected: Bool) {
        selectedIDs = selected ? Set(edits.map(\.id)) : []
        updateSaveButton()
    }

    private func updateSaveButton() {
        saveButton?.isEnabled = !selectedIDs.isEmpty
        guard edits.count > 1 else { return }
        saveButton?.title = selectedIDs.count == edits.count
            ? String(localized: "Save All") : String(localized: "Save Selected")
    }

    func makeAlert(canReview: Bool) -> NSAlert {
        let alert = NSAlert()
        alert.alertStyle = .warning
        if edits.count == 1 {
            alert.messageText = String(localized: "Save changes to “\(edits[0].source.name)” before quitting?")
            alert.informativeText = String(localized: "Discarded changes cannot be recovered.")
        } else {
            alert.messageText = String(localized: "Save changes to \(edits.count) scenes before quitting?")
            alert.informativeText = String(localized: "Choose the scenes to save. You’ll be asked about any unchecked scenes before quitting.")
            let checklist = NSHostingView(rootView: SceneQuitChecklist(prompt: self))
            checklist.setFrameSize(checklist.fittingSize)
            alert.accessoryView = checklist
        }
        saveButton = alert.addButton(withTitle: edits.count == 1
            ? String(localized: "Save") : String(localized: "Save Selected"))
        updateSaveButton()
        alert.addButton(withTitle: String(localized: "Cancel")).keyEquivalent = "\u{1b}"
        let discard = alert.addButton(withTitle: edits.count == 1
            ? String(localized: "Discard") : String(localized: "Discard All"))
        discard.hasDestructiveAction = true
        if canReview { alert.addButton(withTitle: String(localized: "Review…")) }
        return alert
    }

    func run(canReview: Bool) -> PendingSceneEdits.QuitChoice {
        switch makeAlert(canReview: canReview).runModal() {
        case .alertFirstButtonReturn: return .save(selectedIDs)
        case .alertThirdButtonReturn: return .discardAll
        case NSApplication.ModalResponse(rawValue: NSApplication.ModalResponse.alertThirdButtonReturn.rawValue + 1):
            return .review
        default: return .cancel
        }
    }
}

private struct SceneQuitChecklist: View {
    let prompt: SceneQuitPrompt

    var body: some View {
        let count = prompt.edits.count
        let selected = prompt.selectedIDs.count
        VStack(spacing: 8) {
            HStack {
                Text("\(selected) of \(count) selected")
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                Spacer()
                Button(selected == count ? "Deselect All" : "Select All") {
                    prompt.selectAll(selected != count)
                }
                .buttonStyle(.link)
            }
            .font(.callout)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(prompt.edits) { edit in
                        Toggle(isOn: Binding(
                            get: { prompt.selectedIDs.contains(edit.id) },
                            set: { prompt.select(edit.id, $0) }
                        )) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(edit.source.name)
                                    .fontWeight(.medium)
                                HStack(spacing: 5) {
                                    if edit.id == prompt.openID {
                                        Text("Open now").foregroundStyle(.tint)
                                    }
                                    if let path = edit.source.categoryPath, !path.isEmpty {
                                        Text(path.joined(separator: " / "))
                                            .truncationMode(.middle)
                                    }
                                    Text(edit.updatedAt, format: .dateTime.month().day().hour().minute())
                                }
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            }
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .toggleStyle(.checkbox)
                        .frame(height: 46)
                        .padding(.horizontal, 10)
                        .help(edit.source.name)
                        .overlay(alignment: .bottom) {
                            if edit.id != prompt.edits.last?.id { Divider() }
                        }
                    }
                }
            }
            .frame(height: CGFloat(min(count, 6)) * 46)
            .background(.background, in: RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(.separator))
        }
        .frame(width: 360)
    }
}
#endif

/// The scenes with unsaved edits, to save or discard each one or all of them.
struct PendingSceneEditsView: View {
    @Environment(AppModel.self) private var appModel
    @Environment(\.dismiss) private var dismiss
    @State private var isConfirmingDiscardAll = false

    private var edits: PendingSceneEdits { appModel.pendingSceneEdits }

    var body: some View {
        NavigationStack {
            Group {
                if edits.isEmpty {
                    ContentUnavailableView(
                        "No Unsaved Changes",
                        systemImage: "checkmark.circle",
                        description: Text("Changes you make to a scene are kept here until you save or discard them.")
                    )
                } else {
                    List {
                        Section {
                            ForEach(edits.sorted) { edit in
                                row(edit)
                            }
                        } footer: {
                            Text("Unsaved changes are kept while Threshold is open, and backed up for a week in case it closes unexpectedly.")
                        }
                    }
                }
            }
            .navigationTitle("Unsaved Changes")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .navigation) {
                    Button("Done") { dismiss() }
                }
                if !edits.isEmpty {
                    ToolbarItem(placement: .primaryAction) {
                        Button("Discard All…", role: .destructive) {
                            isConfirmingDiscardAll = true
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.red)
                        .confirmationDialog(
                            "Discard changes to all scenes?",
                            isPresented: $isConfirmingDiscardAll,
                            titleVisibility: .visible
                        ) {
                            Button("Discard All", role: .destructive) {
                                appModel.discardAllSceneEdits()
                            }
                        } message: {
                            Text("This cannot be undone.")
                        }
                    }
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if !edits.isEmpty {
                    VStack(spacing: 0) {
                        Divider()
                        HStack {
                            Spacer()
                            Button("Save All") { appModel.saveAllSceneEdits() }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.blue)
                        .padding(.horizontal)
                        .padding(.vertical, 10)
                    }
                    .background(.bar)
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 380, minHeight: 320)
        #endif
        .onAppear { appModel.captureCurrentSceneEdits() }
    }

    private func row(_ edit: PendingSceneEdit) -> some View {
        let isOpen = appModel.editingScene?.source.id == edit.id
        return HStack(spacing: 10) {
            PendingEditsDot()
            VStack(alignment: .leading, spacing: 2) {
                Text(edit.source.name)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Text(isOpen
                     ? String(localized: "Open now · changed \(edit.updatedAt.formatted(.relative(presentation: .named)))")
                     : String(localized: "Changed \(edit.updatedAt.formatted(.relative(presentation: .named)))"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if edits.recoveredSceneIDs.contains(edit.id) {
                    Text("Recovered from the last session")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                }
            }
            Spacer(minLength: 8)
            Button("Discard", role: .destructive) { appModel.discardSceneEdits(edit.id) }
                .buttonStyle(.borderless)
            Button("Save") { appModel.saveSceneEdits(edit.id) }
                .buttonStyle(.bordered)
        }
        .padding(.vertical, 2)
    }
}

/// The small mark on a scene with unsaved edits.
struct PendingEditsDot: View {
    var body: some View {
        Circle()
            .fill(Color.orange)
            .frame(width: 7, height: 7)
            .accessibilityHidden(true)
    }
}

/// Shown in the scene library header only while scenes have unsaved edits.
/// Sized like the header's Current pill so the two sit on one line.
struct PendingSceneEditsChip: View {
    @Environment(AppModel.self) private var appModel

    var body: some View {
        let count = appModel.pendingSceneEdits.count
        if count > 0 {
            Button {
                appModel.captureCurrentSceneEdits()
                appModel.isSceneEditsReviewPresented = true
            } label: {
                HStack(spacing: 5) {
                    PendingEditsDot()
                    Text("\(count) edited")
                        .font(.caption2.weight(.semibold))
                        .lineLimit(1)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Capsule().fill(Color.orange.opacity(0.15)))
            }
            .buttonStyle(.plain)
            .help("Scenes with unsaved changes")
            .accessibilityLabel(Text("\(count) scenes with unsaved changes"))
        }
    }
}
