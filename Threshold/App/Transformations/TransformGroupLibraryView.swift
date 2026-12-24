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
    @State private var previews = TransformPreviewSelection()
    @State private var pendingDeletion: SavedTransformGroup?
    @State private var name = ""
    @State private var error: String?
    @FocusState private var editingName: Bool

    private var library: TransformGroupLibrary { cache.transformGroupLibrary }
    private var stackCount: Int {
        _ = cache.spaceWarpStructureRevision
        return (cache.renderSettings?.spaceWarpStack ?? cache.spaceWarpStack).packedSlotTotal
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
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
        .onChange(of: showSaved) { _, _ in previews.close() }
        .alert("Delete “\(pendingDeletion?.name ?? "")”?", isPresented: Binding(
            get: { pendingDeletion != nil },
            set: { if !$0 { pendingDeletion = nil } }
        ), presenting: pendingDeletion) { group in
            Button("Delete", role: .destructive) {
                if !library.delete(group.id) { error = String(localized: "Couldn’t delete this group.") }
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
        else { error = String(localized: "Couldn’t save this group. Check the library and try again.") }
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
            if draft == nil {
                Text("\(stackCount)/\(Int(kMaxSpaceWarpOps)) slots")
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
        }
        if draft == nil && showSaved {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    tabs
                    Spacer(minLength: 0)
                    previewHint
                }
                VStack(alignment: .leading, spacing: 6) {
                    tabs
                    previewHint
                }
            }
        }
        if draft == nil && !showSaved {
            catalog.tabs($showSaved)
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
            TransformPreviewScroll {
                LazyVStack(spacing: 12) {
                    ForEach(library.groups) { group in
                        row(group, stackCount: count)
                        Divider()
                    }
                }
            }
        }
    }

    private var tabs: some View { TransformLibraryTabs(showSaved: $showSaved) }

    private var previewHint: some View {
        Text("Select a grid to preview").font(.caption).foregroundStyle(.secondary)
    }

    private func row(_ group: SavedTransformGroup, stackCount: Int) -> some View {
        let issue = group.insertionIssue(stackCount: stackCount, allows: allows)
        let available = group.steps.allSatisfy(allows)
        return VStack(spacing: 8) {
            HStack(alignment: .top, spacing: 12) {
                if available {
                    TransformThumbnail(id: .saved(group.id), selection: previews,
                                       title: group.name, source: .configuredGroup(group.steps), side: 60)
                        .opacity(group.steps.first?.effectiveGroupEnabled == false ? 0.5 : 1)
                }
                groupInfo(group, issue: issue)
            }
            if available {
                InlineTransformPreview(id: .saved(group.id), selection: previews)
            }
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
                        error = String(localized: "The stack changed. Check the available slots and try again.")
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
            let title = SpaceWarpKind(rawValue: step.type)?.displayName ?? String(localized: "Unavailable")
            return step.isEnabled ? title : "\(title) (off)"
        }.joined(separator: LocaleFormat.sequenceSeparator)
        return VStack(alignment: .leading, spacing: 4) {
            Text(sequence)
            TransformGroupSummary(steps: group.steps)
        }
        .font(.callout)
    }
}

/// The catalog draws the same tabs beside its search field.
struct TransformLibraryTabs: View {
    @Binding var showSaved: Bool

    var body: some View {
        Picker("Library", selection: $showSaved) {
            Text("Transforms").tag(false)
            Text("Saved Groups").tag(true)
        }
        .labelsHidden()
        .pickerStyle(.segmented)
    }
}
