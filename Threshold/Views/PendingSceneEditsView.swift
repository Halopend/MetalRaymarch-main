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
                            Text("Kept while Threshold is open, and backed up for a week in case it quits unexpectedly.")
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
            }
        }
        #if os(macOS)
        .frame(minWidth: 420, idealWidth: 460, minHeight: 320)
        // A Mac sheet ignores clicks outside it; close on one instead.
        // Nothing is lost: unsaved changes stay listed until saved or discarded.
        .background(DismissOnOutsideClick { dismiss() })
        #endif
        .onAppear { appModel.captureCurrentSceneEdits() }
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
