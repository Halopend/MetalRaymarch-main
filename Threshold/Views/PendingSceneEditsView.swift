import SwiftUI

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
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
                if !edits.isEmpty {
                    ToolbarItem(placement: .primaryAction) {
                        Menu {
                            Button("Save All") { appModel.saveAllSceneEdits() }
                            Button("Discard All…", role: .destructive) { isConfirmingDiscardAll = true }
                        } label: {
                            Label("All Scenes", systemImage: "ellipsis.circle")
                        }
                    }
                }
            }
            .confirmationDialog(
                "Discard changes to all scenes?",
                isPresented: $isConfirmingDiscardAll,
                titleVisibility: .visible
            ) {
                Button("Discard All", role: .destructive) { appModel.discardAllSceneEdits() }
            } message: {
                Text("This cannot be undone.")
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

/// Shown above the scene grid only while scenes have unsaved edits.
struct PendingSceneEditsChip: View {
    @Environment(AppModel.self) private var appModel

    var body: some View {
        let count = appModel.pendingSceneEdits.count
        if count > 0 {
            Button {
                appModel.captureCurrentSceneEdits()
                appModel.isSceneEditsReviewPresented = true
            } label: {
                HStack(spacing: 6) {
                    PendingEditsDot()
                    Text("\(count) edited")
                        .font(.caption.weight(.semibold))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Capsule().fill(Color.orange.opacity(0.15)))
            }
            .buttonStyle(.plain)
            .help("Scenes with unsaved changes")
            .accessibilityLabel(Text("\(count) scenes with unsaved changes"))
        }
    }
}
