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

    @State private var confirmsDiscardAll = false

    private var edits: PendingSceneEdits { appModel.pendingSceneEdits }

    private var discardAllButton: some View {
        Button("Discard All…", role: .destructive) { confirmsDiscardAll = true }
            .disabled(edits.isEmpty)
    }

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
                            Text("Kept while Threshold is open, and backed up for a week in case it quits unexpectedly.")
                        }
                    }
                }
            }
            #if os(macOS)
            // The sheet's own title bar insets the title past the rows and
            // shows no trailing button: draw the header, in line with the rows.
            .safeAreaInset(edge: .top, spacing: 0) {
                HStack {
                    Text("Unsaved Changes").font(.headline)
                    Spacer()
                    discardAllButton.buttonStyle(.borderless)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
            .toolbar(removing: .title)
            #endif
            .navigationTitle("Unsaved Changes")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
                #if !os(macOS)
                ToolbarItem(placement: .cancellationAction) { discardAllButton }
                #endif
            }
            .confirmationDialog("Discard all unsaved changes?", isPresented: $confirmsDiscardAll, titleVisibility: .visible) {
                Button("Discard All", role: .destructive) {
                    for edit in edits.sorted { appModel.discardSceneEdits(edit.id) }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This cannot be undone.")
            }
        }
        #if os(macOS)
        .frame(minWidth: 420, idealWidth: 460, minHeight: 320)
        // A Mac sheet ignores clicks outside it; close on one instead.
        // Nothing is lost: unsaved changes stay listed until saved or discarded.
        .background(DismissOnOutsideClick { dismiss() })
        #endif
        #if os(iOS)
        // Leaves the scene in view above, to compare while previewing.
        .presentationDetents([.medium, .large])
        #endif
        .onAppear { appModel.captureCurrentSceneEdits() }
        .onDisappear { appModel.endSceneEditComparison() }
        // Done once every change is saved or discarded.
        .onChange(of: edits.isEmpty) { _, empty in
            if empty { dismiss() }
        }
    }

    private func row(_ edit: PendingSceneEdit) -> some View {
        let isOpen = appModel.editingScene?.source.id == edit.id
        let recovered = edits.recoveredSceneIDs.contains(edit.id)
        return HStack(spacing: 10) {
            PendingEditsDot()
            VStack(alignment: .leading, spacing: 2) {
                Text(edit.source.name)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                // One quiet line: open now, where it lives, when it changed,
                // and whether it came back from the last session.
                HStack(spacing: 4) {
                    if isOpen {
                        Text("Open now").foregroundStyle(.tint)
                        Text(verbatim: "·")
                    }
                    if let path = edit.source.categoryPath, !path.isEmpty {
                        Text(path.joined(separator: " / "))
                            .truncationMode(.middle)
                        Text(verbatim: "·")
                    }
                    Text(edit.updatedAt, format: .relative(presentation: .named))
                    if recovered {
                        Text(verbatim: "·")
                        Text("Recovered").foregroundStyle(.orange)
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
            Spacer(minLength: 8)
            NavigationLink {
                SceneEditPreviewView(sceneID: edit.id)
            } label: {
                Label("Preview", systemImage: "eye")
                    .labelStyle(.iconOnly)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(Text("Preview changes to \(edit.source.name)"))
            Button("Discard", role: .destructive) { appModel.discardSceneEdits(edit.id) }
                .buttonStyle(.borderless)
                .accessibilityLabel(Text("Discard changes to \(edit.source.name)"))
            Button("Save") { appModel.saveSceneEdits(edit.id) }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .accessibilityLabel(Text("Save \(edit.source.name)"))
        }
        .padding(.vertical, 2)
        .help(edit.source.name)
    }
}

#if os(macOS)
/// Calls `action` when the mouse goes down in any window other than the one
/// this view is in, such as the window a sheet is attached to.
private struct DismissOnOutsideClick: NSViewRepresentable {
    let action: () -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        context.coordinator.view = view
        context.coordinator.action = action
        context.coordinator.start()
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.action = action
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.stop()
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    @MainActor
    final class Coordinator {
        weak var view: NSView?
        var action: () -> Void = {}
        private var monitor: Any?

        func start() {
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
                guard let self, let own = self.view?.window,
                      let clicked = event.window, !Self.belongs(clicked, to: own) else { return event }
                self.action()
                return event
            }
        }

        /// The sheet's own window, or one attached under it (a confirmation
        /// dialog), counts as inside.
        private static func belongs(_ window: NSWindow, to own: NSWindow) -> Bool {
            var current: NSWindow? = window
            while let candidate = current {
                if candidate === own { return true }
                current = candidate.sheetParent
            }
            return false
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }
    }
}
#endif

/// The small mark on a scene with unsaved edits.
struct PendingEditsDot: View {
    var body: some View {
        Circle()
            .fill(Color.orange)
            .frame(width: 7, height: 7)
            .accessibilityHidden(true)
    }
}

/// Shown in the scene library header while scenes have unsaved edits, where
/// changes are kept in the background (the Mac). It stays beside the Edit Mode
/// controls. Sized like the header's Current pill so the two sit on one line.
struct PendingSceneEditsChip: View {
    @Environment(AppModel.self) private var appModel

    var body: some View {
        let count = appModel.pendingSceneEdits.count
        // Elsewhere only the scene in Edit Mode has edits: its controls say so.
        if count > 0, appModel.keepsSceneEditsInBackground {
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

/// Edit Mode for the open scene, in the scene library header. Offers Edit on
/// the open scene; while it is being edited, shows that with Save and Discard.
/// If the scene being edited is not the open one, offers the way back to it.
struct SceneEditModeControls: View {
    @Environment(AppModel.self) private var appModel
    /// The library scene in view, if it is one.
    let openSceneID: UUID?

    var body: some View {
        if let editingID = appModel.sceneEditModeID,
                  let scene = appModel.libraryScene(editingID) {
            if editingID == openSceneID {
                editingBar(scene)
            } else {
                Button {
                    appModel.loadStaticScene(scene)
                } label: {
                    HStack(spacing: 5) {
                        PendingEditsDot()
                        Text("Editing “\(scene.name)”")
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .modifier(SceneEditCapsule(tint: .orange))
                }
                .buttonStyle(.plain)
                .accessibilityHint(Text("Opens the scene you are editing"))
            }
        } else if let openSceneID, appModel.canBeginSceneEditMode(openSceneID) {
            Button {
                appModel.beginSceneEditMode(openSceneID)
            } label: {
                Label("Edit", systemImage: "pencil")
                    .modifier(SceneEditCapsule(tint: .secondary))
                    .fixedSize()
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Edit this scene"))
            .accessibilityHint(Text("Keeps your changes to this scene until you save or discard them"))
        }
    }

    private func editingBar(_ scene: FractalPreset) -> some View {
        HStack(spacing: 6) {
            Button {
                appModel.captureCurrentSceneEdits()
                if appModel.pendingSceneEdits.entry(for: scene.id) != nil {
                    appModel.sceneEditPreview = SceneEditPreviewRequest(id: scene.id, destination: nil)
                }
            } label: {
                HStack(spacing: 5) {
                    PendingEditsDot()
                    Text("Editing")
                }
                .modifier(SceneEditCapsule(tint: .orange))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Editing \(scene.name)"))
            .accessibilityHint(Text("Shows what you have changed"))

            Button(role: .destructive) {
                appModel.endSceneEditMode(saving: false)
            } label: {
                Text("Discard").modifier(SceneEditCapsule(tint: .red))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Discard changes to \(scene.name)"))

            Button {
                appModel.endSceneEditMode(saving: true)
            } label: {
                Text("Save").modifier(SceneEditCapsule(tint: .blue, filled: true))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Save \(scene.name)"))
        }
        // The title beside it gives way first, never the button names.
        .fixedSize()
    }
}

/// The pill shape shared by the Edit Mode controls, sized like the header's
/// Current pill but tall enough to tap.
private struct SceneEditCapsule: ViewModifier {
    let tint: Color
    var filled = false

    func body(content: Content) -> some View {
        content
            .font(.caption.weight(.semibold))
            .foregroundStyle(filled ? Color.white : tint)
            .lineLimit(1)
            .padding(.horizontal, 10)
            .frame(minHeight: 32)
            .background(Capsule().fill(filled ? tint : tint.opacity(0.15)))
            .contentShape(Capsule())
    }
}

/// One scene's changes next to its saved state: the settings that differ,
/// and for the open scene a switch that shows either in view.
struct SceneEditPreviewView: View {
    @Environment(AppModel.self) private var appModel
    @Environment(\.dismiss) private var dismiss
    let sceneID: UUID
    /// Set when opened from the question asked on leaving the scene: Save and
    /// Discard then go on to open this scene.
    var destination: FractalPreset? = nil

    var body: some View {
        Group {
            if let edit = appModel.pendingSceneEdits.entry(for: sceneID) {
                content(edit)
            } else {
                ContentUnavailableView("No Unsaved Changes", systemImage: "checkmark.circle")
            }
        }
        .navigationTitle(appModel.pendingSceneEdits.entry(for: sceneID)?.source.name
                         ?? String(localized: "Preview"))
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .onAppear { appModel.captureCurrentSceneEdits() }
        .onDisappear { appModel.endSceneEditComparison() }
    }

    private func content(_ edit: PendingSceneEdit) -> some View {
        let changes = PendingSceneEdits.changedSettings(edit.edited, from: edit.baseline)
        let sections = Self.grouped(changes)
        return List {
            Section {
                if appModel.canCompareSceneEditsLive(sceneID) {
                    Picker("Show", selection: Binding(
                        get: { !appModel.isShowingSceneEditOriginal },
                        set: { appModel.showSceneEdits(changed: $0, for: sceneID) }
                    )) {
                        Text("Original").tag(false)
                        Text("Changed").tag(true)
                    }
                    .pickerStyle(.segmented)
                }
            } footer: {
                Text(liveFooter(edit))
            }
            if sections.isEmpty {
                Section {
                    Text("The changes are too small to show here.")
                        .foregroundStyle(.secondary)
                }
            }
            ForEach(sections, id: \.title) { section in
                Section(section.title) {
                    ForEach(section.changes) { change in
                        changeRow(change)
                    }
                }
            }
            Section {
                Button("Save Changes") { save(edit) }
                Button("Discard Changes", role: .destructive) { discard(edit) }
            }
        }
    }

    private func liveFooter(_ edit: PendingSceneEdit) -> String {
        if appModel.canCompareSceneEditsLive(sceneID) {
            return String(localized: "Switches the scene in view between how it was saved and your changes. The camera stays where it is.")
        }
        if appModel.editingScene?.source.id != sceneID {
            return String(localized: "Open this scene to compare it in view.")
        }
        if edit.edited.embeddedFormula?.shortIdentityHash != edit.baseline.embeddedFormula?.shortIdentityHash {
            return String(localized: "The formula changed, so the two can’t be switched in view.")
        }
        return String(localized: "Stop the animation to compare the two in view.")
    }

    private func changeRow(_ change: PendingSceneEdits.SettingChange) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(change.name)
                .font(.subheadline.weight(.medium))
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(change.original)
                    .foregroundStyle(.secondary)
                Image(systemName: "arrow.right")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
                Text(change.changed)
                    .foregroundStyle(.orange)
            }
            .font(.callout.monospacedDigit())
            .lineLimit(2)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text("\(change.name), from \(change.original) to \(change.changed)"))
    }

    private func save(_ edit: PendingSceneEdit) {
        if let destination {
            appModel.sceneEditPreview = nil
            appModel.leaveEditedScene(edit.id, saving: true, to: destination)
        } else if appModel.saveSceneEdits(edit.id) {
            dismiss()
        }
    }

    private func discard(_ edit: PendingSceneEdit) {
        if let destination {
            appModel.sceneEditPreview = nil
            appModel.leaveEditedScene(edit.id, saving: false, to: destination)
        } else {
            appModel.discardSceneEdits(edit.id)
            dismiss()
        }
    }

    private struct ChangeSection {
        var title: String
        var changes: [PendingSceneEdits.SettingChange]
    }

    private static func grouped(_ changes: [PendingSceneEdits.SettingChange]) -> [ChangeSection] {
        var sections: [ChangeSection] = []
        for change in changes {
            if sections.last?.title == change.section {
                sections[sections.count - 1].changes.append(change)
            } else {
                sections.append(ChangeSection(title: change.section, changes: [change]))
            }
        }
        return sections
    }
}

/// What Edit Mode asks and shows over the app: the question on leaving an
/// edited scene (`AppModel.openLibraryScene`), and the preview of a scene's
/// changes. Mounted where the unsaved changes sheet is.
struct SceneEditModePrompts: ViewModifier {
    @Environment(AppModel.self) private var appModel
    /// False for a view that leaves these to another host.
    var isHost = true

    func body(content: Content) -> some View {
        content
            .alert("Save Changes?", isPresented: Binding(
                get: { isHost && appModel.sceneLeavePrompt != nil },
                set: { if !$0 { appModel.sceneLeavePrompt = nil } }
            ), presenting: appModel.sceneLeavePrompt) { prompt in
                Button("Save") { appModel.leaveEditedScene(prompt.id, saving: true, to: prompt.destination) }
                Button("Discard", role: .destructive) {
                    appModel.leaveEditedScene(prompt.id, saving: false, to: prompt.destination)
                }
                Button("Preview…") {
                    appModel.sceneEditPreview = SceneEditPreviewRequest(id: prompt.id, destination: prompt.destination)
                }
                Button("Cancel", role: .cancel) {}
            } message: { prompt in
                Text("“\(prompt.edit.source.name)” has unsaved changes. Save them before opening “\(prompt.destination.name)”?")
            }
            .sheet(item: Binding(
                get: { isHost ? appModel.sceneEditPreview : nil },
                set: { appModel.sceneEditPreview = $0 }
            )) { request in
                SceneEditPreviewSheet(request: request)
                    .environment(appModel)
            }
    }
}

/// The preview opened from the question asked on leaving an edited scene.
struct SceneEditPreviewSheet: View {
    @Environment(AppModel.self) private var appModel
    let request: SceneEditPreviewRequest

    var body: some View {
        NavigationStack {
            SceneEditPreviewView(sceneID: request.id, destination: request.destination)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        // Stays on the edited scene; nothing is saved or lost.
                        Button("Cancel") { appModel.sceneEditPreview = nil }
                    }
                }
        }
        #if os(iOS)
        .presentationDetents([.medium, .large])
        #elseif os(macOS)
        .frame(minWidth: 420, idealWidth: 460, minHeight: 360)
        #endif
    }
}
