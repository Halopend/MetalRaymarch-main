import SwiftUI

/// Shared by the transformation stack and the Parameters page's Add shortcut.
struct TransformLibraryView: View {
    let cache: ControlStateStore
    let draft: SavedTransformGroup?
    let catalog: TransformCatalogView
    let allows: (SpaceWarpOpValue) -> Bool
    let didInsert: (UUID) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.menuAdjustmentActions) private var menuActions
    @State private var renaming: SavedTransformGroup?
    @State private var showSaved = false
    @State private var pendingDeletion: SavedTransformGroup?
    @State private var name = ""
    @State private var error: String?
    @FocusState private var editingName: Bool

    private var library: TransformGroupLibrary { cache.transformGroupLibrary }
    private var stackCount: Int {
        _ = cache.spaceWarpStructureRevision
        return cache.renderSettings?.spaceWarpStack.count ?? cache.spaceWarpStack.count
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let group = draft ?? renaming, !library.loadFailed {
                nameEditor(group)
            } else {
                browser
            }
            if let error {
                Text(error).font(.caption).foregroundStyle(.red)
            }
        }
        .padding(20)
        #if os(macOS)
        .frame(width: 460, height: draft == nil ? 540 : 240, alignment: .topLeading)
        #elseif os(visionOS)
        .frame(width: 540, height: draft == nil ? 580 : 360, alignment: .topLeading)
        #else
        .presentationDetents(draft == nil ? [.large] : [.medium, .large])
        .presentationDragIndicator(.visible)
        #endif
        .onAppear {
            menuActions.begin()
            if let draft {
                name = draft.name
                var suffix = 2
                while library.hasName(name, excluding: draft.id) {
                    name = "\(draft.name) \(suffix)"
                    suffix += 1
                }
            }
        }
        .onDisappear { menuActions.end() }
        .alert("Delete “\(pendingDeletion?.name ?? "")”?", isPresented: Binding(
            get: { pendingDeletion != nil },
            set: { if !$0 { pendingDeletion = nil } }
        ), presenting: pendingDeletion) { group in
            Button("Delete", role: .destructive) {
                if !library.delete(group.id) { error = "Couldn’t delete this group." }
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Copies already in your scenes will stay unchanged.")
        }
    }

    @ViewBuilder
    private func nameEditor(_ group: SavedTransformGroup) -> some View {
        let duplicate = library.hasName(name, excluding: group.id)
        let canSave = !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !duplicate
        Text(draft == nil ? "Rename Group" : "Save Group")
            .font(.headline)
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                TextField("Group name", text: $name)
                    .textFieldStyle(.roundedBorder)
                    .focused($editingName)
                    .onAppear { editingName = true }
                    .onSubmit { if canSave { commit(group) } }
                if duplicate {
                    Text("A saved group already uses this name.")
                        .font(.caption).foregroundStyle(.red)
                }
                summary(group)
                Text(draft == nil
                     ? "Existing copies keep their names."
                     : "Choose Add → Saved Groups to use a copy in any scene.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(4)
        }
        HStack {
            Button("Cancel", role: .cancel) { closeEditor() }
                .keyboardShortcut(.cancelAction)
            Spacer()
            Button(draft == nil ? "Rename" : "Save") { commit(group) }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(!canSave)
        }
    }

    private func commit(_ group: SavedTransformGroup) {
        let saved = draft == nil
            ? library.rename(group.id, to: name)
            : library.save(group, named: name)
        if saved { closeEditor() }
        else { error = "Couldn’t save this group. Check the library and try again." }
    }

    private func closeEditor() {
        error = nil
        if draft == nil { renaming = nil } else { dismiss() }
    }

    @ViewBuilder
    private var browser: some View {
        HStack {
            Text(draft == nil ? "Add Transform" : "Save Group").font(.headline)
            Spacer()
            Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
        }
        if draft == nil {
            Picker("Library", selection: $showSaved) {
                Text("Transforms").tag(false)
                Text("Saved Groups").tag(true)
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            Text("Select a grid to preview. \(stackCount) of \(Int(kMaxSpaceWarpOps)) slots used.")
                .font(.caption).foregroundStyle(.secondary)
        }
        if draft == nil && !showSaved {
            catalog
        } else if library.loadFailed {
            ContentUnavailableView("Can’t Open Saved Groups", systemImage: "exclamationmark.triangle",
                                   description: Text("The saved data has been left intact."))
                .frame(maxHeight: .infinity)
        } else if library.groups.isEmpty {
            ContentUnavailableView("No Saved Groups", systemImage: "bookmark",
                                   description: Text("Use Group to combine adjacent transformations. Open the group’s ••• menu and choose Save Group."))
                .frame(maxHeight: .infinity)
        } else {
            let count = stackCount
            ScrollView {
                LazyVStack(spacing: 12) {
                    ForEach(library.groups) { group in
                        row(group, stackCount: count)
                        Divider()
                    }
                }
            }
        }
    }

    private func row(_ group: SavedTransformGroup, stackCount: Int) -> some View {
        let issue = group.insertionIssue(stackCount: stackCount, allows: allows)
        return HStack(alignment: .top, spacing: 12) {
            if group.steps.allSatisfy(allows) {
                TransformThumbnail(title: group.name, source: .stack(group.steps))
            }
            groupInfo(group, issue: issue)
        }
    }

    private func groupInfo(_ group: SavedTransformGroup, issue: String?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                Text(group.name).font(.body.weight(.semibold))
                Spacer(minLength: 0)
                Button("Add") {
                    if let id = cache.appendTransformGroup(group, allows: allows) {
                        didInsert(id)
                        dismiss()
                    } else {
                        error = "The stack changed. Check the available slots and try again."
                    }
                }
                .buttonStyle(.bordered)
                .fixedSize()
                .disabled(issue != nil)
                .accessibilityLabel("Add \(group.name)")
                Menu {
                    Button("Rename…", systemImage: "pencil") {
                        name = group.name
                        error = nil
                        renaming = group
                    }
                    Button("Delete…", systemImage: "trash", role: .destructive) {
                        pendingDeletion = group
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityLabel("\(group.name) actions")
            }
            summary(group)
            if let issue {
                Text(issue).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func summary(_ group: SavedTransformGroup) -> some View {
        let sequence = group.steps.map { step in
            let title = SpaceWarpKind(rawValue: step.type)?.displayName ?? "Unavailable"
            return step.isEnabled ? title : "\(title) (off)"
        }.joined(separator: " → ")
        let passes = group.passes == 1 ? "1 pass" : "\(group.passes) passes"
        let feedback = group.mode == .mandelboxRecurrence ? " · Add input after each pass" : ""
        return VStack(alignment: .leading, spacing: 4) {
            Text(sequence)
            Text(passes + feedback).foregroundStyle(.secondary)
        }
        .font(.callout)
    }
}
