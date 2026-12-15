import Foundation
import Observation

/// Edits to a library scene that have not been saved to its file. They are
/// kept while the app runs, so leaving a scene and coming back shows it as
/// it was left.
struct PendingSceneEdit: Codable, Identifiable, Sendable {
    var id: UUID { source.id }
    /// The scene as it was in the library when it was opened. Its name, tags
    /// and other details are what Save writes alongside the edits.
    var source: FractalPreset
    /// What counts as unedited, and what Reset returns to: the scene as
    /// loaded, or a reset point set since.
    var baseline: FractalPreset
    /// The scene as it was last left or checked.
    var edited: FractalPreset
    var updatedAt: Date
}

/// The pending edits of every scene, plus a temporary backup on disk so they
/// survive a crash or the system ending the app. The backup is deleted once
/// nothing is pending and is ignored after `backupLifetime`.
@MainActor
@Observable
final class PendingSceneEdits {
    static let backupLifetime: TimeInterval = 7 * 24 * 60 * 60

    private(set) var entries: [UUID: PendingSceneEdit] = [:]
    /// Scenes recovered from the backup at launch, until they are acted on.
    private(set) var recoveredSceneIDs: Set<UUID> = []

    @ObservationIgnored private var isDirty = false
    @ObservationIgnored private let backupURL: URL?

    init(backupURL: URL? = PendingSceneEdits.defaultBackupURL()) {
        self.backupURL = backupURL
    }

    var isEmpty: Bool { entries.isEmpty }
    var count: Int { entries.count }
    var sceneIDs: Set<UUID> { Set(entries.keys) }

    /// By scene name, for lists.
    var sorted: [PendingSceneEdit] {
        entries.values.sorted {
            $0.source.name.localizedStandardCompare($1.source.name) == .orderedAscending
        }
    }

    func entry(for id: UUID) -> PendingSceneEdit? { entries[id] }

    func record(_ edit: PendingSceneEdit) {
        // Once there is a real edit, keep its latest framing for Save and reopen.
        if let existing = entries[edit.id],
           !Self.differs(edit.edited, from: existing.edited, includingView: true),
           !Self.differs(edit.baseline, from: existing.baseline, includingView: true) {
            return
        }
        entries[edit.id] = edit
        isDirty = true
    }

    func discard(_ id: UUID) {
        recoveredSceneIDs.remove(id)
        guard entries.removeValue(forKey: id) != nil else { return }
        isDirty = true
    }

    func discardAll() {
        recoveredSceneIDs.removeAll()
        guard !entries.isEmpty else { return }
        entries.removeAll()
        isDirty = true
    }

    #if os(macOS)
    enum QuitChoice {
        case save(Set<UUID>), discardAll, review, cancel
    }

    enum QuitResult {
        case quit(discardedOpenScene: FractalPreset?)
        case review, cancel
    }

    /// Each round operates only on the scenes shown in that prompt. Saving a
    /// subset never implies permission to discard the other scenes.
    func resolveQuit(
        openID: UUID?,
        choose: ([PendingSceneEdit]) -> QuitChoice,
        save: (UUID) -> Bool
    ) -> QuitResult {
        while !isEmpty {
            let shown = sorted
            switch choose(shown) {
            case .cancel: return .cancel
            case .review: return .review
            case .save(let selected):
                let chosen = shown.filter { selected.contains($0.id) }
                guard !chosen.isEmpty else { return .cancel }
                var succeeded = true
                for edit in chosen where !save(edit.id) {
                    succeeded = false
                }
                // Successful saves remove their own entries. Keep the window
                // open if any write failed or the scene changed again.
                backupIfNeeded()
                guard succeeded, selected.isDisjoint(with: sceneIDs) else { return .cancel }
            case .discardAll:
                // The modal loop can process other events. Reconfirm if the
                // changes now pending aren't the ones the user just saw.
                guard shown.count == count,
                      shown.allSatisfy({ entries[$0.id]?.updatedAt == $0.updatedAt }) else { continue }
                let baseline = openID.flatMap { entries[$0]?.baseline }
                discardAll()
                deleteBackup()
                return .quit(discardedOpenScene: baseline)
            }
        }
        deleteBackup()
        return .quit(discardedOpenScene: nil)
    }
    #endif

    // MARK: Comparison

    /// Camera navigation alone never requests a save. Keep the actual camera
    /// in both snapshots so explicit saves and session restore retain the view.
    private nonisolated static func comparableScene(_ now: SceneState, matching then: SceneState,
                                                     includingView: Bool = false) -> SceneState {
        var normalized = now
        if !includingView {
            normalized.geometry.position = then.geometry.position
            normalized.geometry.worldRotation = then.geometry.worldRotation
            normalized.geometry.detailScale = then.geometry.detailScale
        }
        normalized.quality.resolutionScale = then.quality.resolutionScale
        normalized.quality.tileSize = then.quality.tileSize
        normalized.quality.coneMarchStrength = then.quality.coneMarchStrength
        normalized.presentation = then.presentation
        return normalized
    }

    nonisolated static func differs(_ current: FractalPreset, from baseline: FractalPreset,
                                    includingView: Bool = false) -> Bool {
        if current.embeddedFormula?.shortHash != baseline.embeddedFormula?.shortHash { return true }
        // Without both snapshots there is nothing reliable to compare, so treat
        // the scenes as different: that keeps edits rather than dropping them.
        guard let now = current.sceneState, let then = baseline.sceneState else { return true }
        return comparableScene(now, matching: then, includingView: includingView) != then
    }

    /// The parts of the scene `differs` found changed, for diagnostics.
    nonisolated static func differingParts(_ current: FractalPreset, from baseline: FractalPreset) -> [String] {
        var parts: [String] = []
        if current.embeddedFormula?.shortHash != baseline.embeddedFormula?.shortHash { parts.append("formula") }
        guard let state = current.sceneState, let then = baseline.sceneState else {
            return parts + ["no scene state to compare"]
        }
        let now = comparableScene(state, matching: then)
        if now.geometry != then.geometry { parts.append("geometry") }
        if now.color != then.color { parts.append("color") }
        if now.lighting != then.lighting { parts.append("lighting") }
        if now.quality != then.quality { parts.append("quality") }
        if now.display != then.display { parts.append("display") }
        if now.safetyBubble != then.safetyBubble { parts.append("safety bubble") }
        if now.handAttraction != then.handAttraction { parts.append("hand attraction") }
        if now.audioReactive != then.audioReactive { parts.append("audio") }
        if now.space != then.space { parts.append("transformations") }
        if now.motion != then.motion { parts.append("motion") }
        if now.schemaVersion != then.schemaVersion { parts.append("schema version") }
        return parts
    }

    // MARK: Temporary backup

    private struct Backup: Codable {
        var savedAt: Date
        var entries: [PendingSceneEdit]
    }

    nonisolated static func defaultBackupURL() -> URL? {
        guard let support = FileManager.default.urls(for: .applicationSupportDirectory,
                                                     in: .userDomainMask).first else { return nil }
        return support.appendingPathComponent("PendingSceneEdits", isDirectory: true)
            .appendingPathComponent("backup.json")
    }

    /// Writes the backup if anything changed since the last write. With
    /// nothing pending, the backup is deleted instead.
    func backupIfNeeded(now: Date = Date()) {
        guard isDirty else { return }
        isDirty = false
        guard let backupURL else { return }
        guard !entries.isEmpty else {
            deleteBackup()
            return
        }
        let backup = Backup(savedAt: now, entries: Array(entries.values))
        do {
            try FileManager.default.createDirectory(at: backupURL.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(backup)
            try data.write(to: backupURL, options: .atomic)
        } catch {
            // A failed backup must never disturb the session. Try again next time.
            isDirty = true
        }
    }

    /// Loads the backup left by a session that ended without acting on its
    /// edits. Entries already in memory win. A backup past its lifetime, or
    /// one that cannot be read, is deleted. Returns how many scenes came back.
    @discardableResult
    func restoreBackup(now: Date = Date()) -> Int {
        guard let backupURL, let data = try? Data(contentsOf: backupURL) else { return 0 }
        guard let backup = try? JSONDecoder().decode(Backup.self, from: data),
              now.timeIntervalSince(backup.savedAt) < Self.backupLifetime else {
            deleteBackup()
            return 0
        }
        var restored = 0
        for edit in backup.entries where entries[edit.id] == nil {
            // Older versions also backed up camera-only changes.
            guard Self.differs(edit.edited, from: edit.baseline) else { continue }
            entries[edit.id] = edit
            recoveredSceneIDs.insert(edit.id)
            restored += 1
        }
        return restored
    }

    func deleteBackup() {
        guard let backupURL else { return }
        try? FileManager.default.removeItem(at: backupURL)
    }
}

extension FractalPreset {
    /// This scene's content with `original`'s name and library details, for
    /// saving edits made to `original`. Edited snapshots are made with the
    /// scene's own id (`fromSettings(id:)`), so the identity already matches.
    func carryingMetadata(from original: FractalPreset) -> FractalPreset {
        var preset = self
        preset.name = original.name
        preset.createdAt = original.createdAt
        preset.tags = original.tags
        preset.platformVisibility = original.platformVisibility
        preset.categoryPath = original.categoryPath
        preset.jumpingOff = original.jumpingOff
        preset.showFormulaInFractalMenu = original.showFormulaInFractalMenu
        preset.rating = original.rating
        preset.mixedModeScene = original.mixedModeScene
        return preset
    }
}
