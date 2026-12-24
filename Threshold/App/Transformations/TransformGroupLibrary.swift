import Foundation
import Observation

/// An authored snapshot. Per-slot music bindings belong to the scene.
struct SavedTransformGroup: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    let steps: [SpaceWarpOpValue]

    /// Resolve the clicked card in the current stack, including slider edits
    /// made since SwiftUI built the menu. Never collect a second disjoint run.
    init?(groupID: UUID, firstID: UUID, in stack: [SpaceWarpOpValue]) {
        guard let start = stack.firstIndex(where: { $0.id == firstID }),
              stack[start].groupID == groupID,
              start == 0 || stack[start - 1].groupID != groupID else { return nil }
        let members = Array(stack[start...].prefix { $0.groupID == groupID })
        guard members.allSatisfy({ SpaceWarpKind(rawValue: $0.type) != nil }) else { return nil }
        steps = members
        if let savedName = stack[start].groupName {
            name = savedName
        } else if stack[start].effectiveGroupMode == .mandelboxRecurrence,
                  members.map(\.kind) == [.boxFold, .sphereFold, .scale] {
            name = "Mandelbox Recurrence"
        } else {
            let sequence = members.map(\.kind.displayName).joined(separator: " + ")
            name = sequence.count <= 32 ? sequence : String(localized: "\(stack[start].kind.displayName) Group")
        }
    }

    var passes: Int { steps.first?.effectiveGroupIterations ?? 1 }
    var mode: SpaceWarpGroupMode { steps.first?.effectiveGroupMode ?? .repeatOutput }

    func insertionIssue(stackCount: Int, allows: (SpaceWarpOpValue) -> Bool) -> String? {
        guard !steps.isEmpty, steps.allSatisfy({ SpaceWarpKind(rawValue: $0.type) != nil && allows($0) }) else {
            return String(localized: "This group contains an unavailable transformation.")
        }
        let available = max(0, Int(kMaxSpaceWarpOps) - stackCount)
        let needed = steps.packedSlotTotal
        guard needed <= available else {
            return needed == 1 ? String(localized: "Needs one free slot.") : String(localized: "Needs \(needed) slots. \(available) available.")
        }
        return nil
    }

    func makeCopy() -> [SpaceWarpOpValue] {
        let copies = steps.map { step in
            var copy = step
            copy.id = UUID()
            copy.groupName = name
            return copy
        }
        return warpGroup(copies, iterations: passes, mode: mode)
    }
}

@MainActor
@Observable
final class TransformGroupLibrary {
    private static let key = "savedTransformGroups"
    private let defaults: UserDefaults
    private(set) var groups: [SavedTransformGroup] = []
    private(set) var loadFailed = false

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        guard let data = defaults.data(forKey: Self.key) else { return }
        do {
            groups = try JSONDecoder().decode([SavedTransformGroup].self, from: data)
        } catch {
            // Don't overwrite a library a newer version may still be able to open.
            loadFailed = true
        }
    }

    func hasName(_ name: String, excluding id: UUID) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return groups.contains { $0.id != id && $0.name.caseInsensitiveCompare(trimmed) == .orderedSame }
    }

    @discardableResult
    func save(_ group: SavedTransformGroup, named name: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !hasName(trimmed, excluding: group.id),
              !groups.contains(where: { $0.id == group.id }) else { return false }
        var entry = group
        entry.name = trimmed
        return persist([entry] + groups)
    }

    @discardableResult
    func rename(_ id: UUID, to name: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !hasName(trimmed, excluding: id),
              let index = groups.firstIndex(where: { $0.id == id }) else { return false }
        var updated = groups
        updated[index].name = trimmed
        return persist(updated)
    }

    @discardableResult
    func delete(_ id: UUID) -> Bool {
        persist(groups.filter { $0.id != id })
    }

    private func persist(_ updated: [SavedTransformGroup]) -> Bool {
        guard !loadFailed, let data = try? JSONEncoder().encode(updated) else { return false }
        defaults.set(data, forKey: Self.key)
        groups = updated
        return true
    }
}

extension ControlStateStore {
    /// Recheck the entire group at the point of insertion. The scene may have
    /// changed while the library was open. Never let the GPU cap slice a group.
    func appendTransformGroup(_ group: SavedTransformGroup,
                              allows: (SpaceWarpOpValue) -> Bool) -> UUID? {
        guard let settings = renderSettings else { return nil }
        return settings.withSceneTransaction {
            let live = settings.spaceWarpStack
            guard group.insertionIssue(stackCount: live.packedSlotTotal, allows: allows) == nil else { return nil }
            let copies = group.makeCopy()
            replaceSpaceWarpStack(live + copies)
            return copies.first?.groupID
        }
    }
}
