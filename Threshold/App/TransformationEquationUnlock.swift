//
//  TransformationEquationUnlock.swift
//  Threshold
//
//  Stable transformation progress, legacy draft migration, and runtime access
//  policy retained after retirement of the disconnected equation workbench.
//

import Foundation

/// Stable curriculum identity. This deliberately does not reuse `SpaceWarpKind`'s
/// renderer-facing integer discriminator: lesson packs can add namespaced entries
/// without reserving GPU enum values or invalidating earned progress.
struct TransformationLessonID: RawRepresentable, Hashable, Codable, Comparable {
    let rawValue: String

    init(rawValue: String) {
        self.rawValue = rawValue
    }

    static func < (lhs: TransformationLessonID, rhs: TransformationLessonID) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    static func core(_ kind: SpaceWarpKind) -> TransformationLessonID {
        let slug: String
        switch kind {
        case .twist: slug = "twist"
        case .bend: slug = "bend"
        case .mirror: slug = "mirror"
        case .boxFold: slug = "box-fold"
        case .sphereFold: slug = "sphere-fold"
        case .inversion: slug = "inversion"
        case .kaleidoscope: slug = "kaleidoscope"
        case .ripple: slug = "ripple"
        case .circle: slug = "circle"
        case .shells: slug = "shells"
        case .scaleRepeat: slug = "scale-repeat"
        case .coxeter: slug = "coxeter"
        case .planeFold: slug = "plane-fold"
        case .mengerFold: slug = "menger-fold"
        case .tiling: slug = "tiling"
        case .scale: slug = "scale"
        case .offsetFold: slug = "offset-fold"
        case .mandelboxStep: slug = "mandelbox-step"
        case .icosahedralCut: slug = "icosahedral-cut"
        case .compressionShells: slug = "compression-shells"
        }
        return TransformationLessonID(rawValue: "core.\(slug)")
    }

    var isSafeForLocalStorage: Bool {
        guard !rawValue.isEmpty, rawValue.utf8.count <= 128,
              rawValue.contains(".") else { return false }
        return rawValue.utf8.allSatisfy { byte in
            (byte >= 48 && byte <= 57)
                || (byte >= 65 && byte <= 90)
                || (byte >= 97 && byte <= 122)
                || byte == 45 || byte == 46 || byte == 95
        }
    }
}

/// Identity retained for progress reconciliation and runtime access policy.
/// The disconnected equation workbench no longer consumes authored answer text.
struct TransformationEquationLesson: Identifiable, Equatable {
    let id: TransformationLessonID
    let kind: SpaceWarpKind
}

enum TransformationEquationCatalog {
    /// Legacy drafts remain bounded and retain their existing wire values.
    static let maximumInputLength = 4_096
    static let lessons: [TransformationEquationLesson] = ([
        .twist, .bend, .mirror, .boxFold,
        .sphereFold, .inversion, .kaleidoscope, .ripple,
        .circle, .shells, .compressionShells, .scaleRepeat,
        .coxeter, .planeFold, .mengerFold, .tiling,
        .scale, .offsetFold, .mandelboxStep, .icosahedralCut,
    ] as [SpaceWarpKind]).map { kind in TransformationEquationLesson(id: .core(kind), kind: kind) }
}

/// User-level presentation choice. It never enters scene data and never changes
/// equation progress by itself.
enum TransformationExperienceMode: String, CaseIterable, Identifiable {
    case education
    case justUse

    static let defaultsKey = "Transformations.experienceMode.v1"

    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .education: return "Learn"
        case .justUse: return "Edit"
        }
    }

    static func decode(_ storedValue: String) -> TransformationExperienceMode {
        TransformationExperienceMode(rawValue: storedValue) ?? .justUse
    }
}

struct TransformationEducationLevel: Identifiable, Equatable {
    let id: Int
    let numeral: String
    let title: String
    let subtitle: String
    let kinds: [SpaceWarpKind]
    /// Mappings required in this level before the next level opens. The final
    /// level has no successor and therefore no threshold.
    let requiredToAdvance: Int?

    var lessons: [TransformationEquationLesson] {
        kinds.compactMap { kind in
            guard let lesson = TransformationEquationCatalog.lessons.first(where: {
                $0.kind == kind
            }) else {
                // Authored-curriculum drift must never brick a RELEASE build at
                // layout time; the level simply renders fewer lessons (all
                // consumers filter/first/reduce over these). The unit suite pins
                // the curriculum; DEBUG additionally traps on the drift.
                NSLog("Education level \(id) references missing lesson \(kind)")
                assertionFailure("Education level \(id) references missing lesson \(kind)")
                return nil
            }
            return lesson
        }
    }
}

/// Authored curriculum order. Availability is derived entirely from successfully
/// mapped lesson IDs, so there is no separately persisted "current level" to drift.
enum TransformationEducationPath {
    static let levels: [TransformationEducationLevel] = [
        .init(
            id: 1,
            numeral: "I",
            title: "Foundations",
            subtitle: "Scale, reflect, and repeat coordinates.",
            kinds: [.scale, .mirror, .tiling],
            requiredToAdvance: 2
        ),
        .init(
            id: 2,
            numeral: "II",
            title: "Folds & Directions",
            subtitle: "Displace points and fold them across boundaries.",
            kinds: [.ripple, .boxFold, .planeFold, .offsetFold],
            requiredToAdvance: 3
        ),
        .init(
            id: 3,
            numeral: "III",
            title: "Curved & Repeating Space",
            subtitle: "Work with radii, angles, shells, and logarithmic repetition.",
            kinds: [.sphereFold, .inversion, .shells, .compressionShells,
                    .kaleidoscope, .circle, .scaleRepeat],
            requiredToAdvance: 4
        ),
        .init(
            id: 4,
            numeral: "IV",
            title: "Composition & Motion",
            subtitle: "Combine coordinate ordering with axis-driven motion.",
            kinds: [.mengerFold, .twist, .bend],
            requiredToAdvance: 2
        ),
        .init(
            id: 5,
            numeral: "V",
            title: "Systems & Recurrence",
            subtitle: "Assemble reflection systems and a full recurrence step.",
            kinds: [.coxeter, .icosahedralCut, .mandelboxStep],
            requiredToAdvance: nil
        ),
    ]

    static func mappedCount(in level: TransformationEducationLevel,
                            mappedIDs: Set<TransformationLessonID>) -> Int {
        level.lessons.reduce(into: 0) { count, lesson in
            if mappedIDs.contains(lesson.id) { count += 1 }
        }
    }

    static func isComplete(_ level: TransformationEducationLevel,
                           mappedIDs: Set<TransformationLessonID>) -> Bool {
        mappedCount(in: level, mappedIDs: mappedIDs) == level.kinds.count
    }

    static func isUnlocked(_ level: TransformationEducationLevel,
                           mappedIDs: Set<TransformationLessonID>) -> Bool {
        guard let index = levels.firstIndex(where: { $0.id == level.id }) else { return false }
        guard index > 0 else { return true }

        let previous = levels[index - 1]
        guard isUnlocked(previous, mappedIDs: mappedIDs),
              let threshold = previous.requiredToAdvance else { return false }
        return mappedCount(in: previous, mappedIDs: mappedIDs) >= threshold
    }

    static func unlockedLevelIDs(mappedIDs: Set<TransformationLessonID>) -> Set<Int> {
        Set(levels.filter { isUnlocked($0, mappedIDs: mappedIDs) }.map(\.id))
    }

    static func deepestUnlockedLevel(
        mappedIDs: Set<TransformationLessonID>
    ) -> TransformationEducationLevel {
        levels.last { isUnlocked($0, mappedIDs: mappedIDs) } ?? levels[0]
    }

    static func level(containing kind: SpaceWarpKind) -> TransformationEducationLevel? {
        levels.first { $0.kinds.contains(kind) }
    }

    /// The workbench follows the deepest open level. Once that level is exhausted,
    /// it returns to an unfinished earlier lesson rather than claiming completion.
    static func preferredLesson(
        mappedIDs: Set<TransformationLessonID>
    ) -> TransformationEquationLesson? {
        let current = deepestUnlockedLevel(mappedIDs: mappedIDs)
        if let next = current.lessons.first(where: { !mappedIDs.contains($0.id) }) {
            return next
        }
        return guideLessons(mappedIDs: mappedIDs).first {
            !mappedIDs.contains($0.id)
        } ?? current.lessons.first
    }

    /// The deepest currently open level is the actionable blocker for any later
    /// locked level; pointing at an inaccessible immediate predecessor is misleading.
    static func blockingLevel(for level: TransformationEducationLevel,
                              mappedIDs: Set<TransformationLessonID>) -> TransformationEducationLevel? {
        guard !isUnlocked(level, mappedIDs: mappedIDs) else { return nil }
        return deepestUnlockedLevel(mappedIDs: mappedIDs)
    }

    static func mappingsRemainingToAdvance(from level: TransformationEducationLevel,
                                           mappedIDs: Set<TransformationLessonID>) -> Int {
        guard let threshold = level.requiredToAdvance else { return 0 }
        return max(0, threshold - mappedCount(in: level, mappedIDs: mappedIDs))
    }

    static func newlyUnlockedLevels(before: Set<TransformationLessonID>,
                                    after: Set<TransformationLessonID>) -> [TransformationEducationLevel] {
        let previousIDs = unlockedLevelIDs(mappedIDs: before)
        return levels.filter {
            !previousIDs.contains($0.id) && isUnlocked($0, mappedIDs: after)
        }
    }

    static func unmappedLessonCount(mappedIDs: Set<TransformationLessonID>) -> Int {
        TransformationEquationCatalog.lessons.reduce(into: 0) { count, lesson in
            if !mappedIDs.contains(lesson.id) { count += 1 }
        }
    }

    /// Unlocked levels expose every lesson. A successfully mapped out-of-order
    /// lesson remains visible in its native locked level without opening that level.
    static func guideLessons(
        mappedIDs: Set<TransformationLessonID>
    ) -> [TransformationEquationLesson] {
        levels.flatMap { level in
            if isUnlocked(level, mappedIDs: mappedIDs) { return level.lessons }
            return level.lessons.filter { mappedIDs.contains($0.id) }
        }
    }
}

/// One access policy keeps direct-use availability separate from earned Education
/// progress. These functions are read-only: browsing or adding can never map a lesson.
enum TransformationAccessPolicy {
    /// Raw-ID entry point for imported stack data. Unknown future IDs fail closed
    /// instead of inheriting `SpaceWarpOpValue.kind`'s legacy Twist fallback.
    static func canInteract(withRawKindID rawKindID: Int32,
                            mode: TransformationExperienceMode,
                            mappedIDs: Set<Int32>) -> Bool {
        guard SpaceWarpKind(rawValue: rawKindID) != nil else { return false }
        return mode == .justUse || mappedIDs.contains(rawKindID)
    }

    static func canAdd(_ kind: SpaceWarpKind,
                       mode: TransformationExperienceMode,
                       mappedIDs: Set<Int32>) -> Bool {
        canInteract(
            withRawKindID: kind.rawValue,
            mode: mode,
            mappedIDs: mappedIDs
        )
    }

    static func addMenuLessons(mode: TransformationExperienceMode,
                               mappedIDs: Set<Int32>) -> [TransformationEquationLesson] {
        TransformationEquationCatalog.lessons.filter {
            canAdd($0.kind, mode: mode, mappedIDs: mappedIDs)
        }
    }

    static func canInspectSource(for kind: SpaceWarpKind,
                                 mode: TransformationExperienceMode,
                                 mappedIDs: Set<Int32>) -> Bool {
        canInteract(
            withRawKindID: kind.rawValue,
            mode: mode,
            mappedIDs: mappedIDs
        )
    }

    /// Pack recipes are all-or-nothing in Education: every constituent operator
    /// must already have been mapped. Returning the missing kinds lets a future
    /// pack browser guide the learner without revealing recipe internals early.
    static func missingKinds(for recipe: WarpRecipe,
                             mode: TransformationExperienceMode,
                             mappedIDs: Set<Int32>) -> [SpaceWarpKind] {
        recipe.requiredKinds.filter {
            !canAdd($0, mode: mode, mappedIDs: mappedIDs)
        }
    }

    static func canApply(_ recipe: WarpRecipe,
                         mode: TransformationExperienceMode,
                         mappedIDs: Set<Int32>) -> Bool {
        recipe.instantiate {
            canAdd($0, mode: mode, mappedIDs: mappedIDs)
        } != nil
    }

    /// The construction boundary itself is checked; callers never need to invoke
    /// a recipe builder first and remember to authorize its declared metadata.
    static func instantiate(_ recipe: WarpRecipe,
                            mode: TransformationExperienceMode,
                            mappedIDs: Set<Int32>) -> [SpaceWarpOpValue]? {
        recipe.instantiate {
            canAdd($0, mode: mode, mappedIDs: mappedIDs)
        }
    }

    static func eligibleKinds<S: Sequence>(from candidates: S,
                                            mode: TransformationExperienceMode,
                                            mappedIDs: Set<Int32>) -> Set<SpaceWarpKind>
    where S.Element == SpaceWarpKind {
        Set(candidates.filter { canAdd($0, mode: mode, mappedIDs: mappedIDs) })
    }

    /// Reward/existence checks must use the persisted raw discriminator. The model's
    /// legacy `kind` convenience falls unknown future IDs back to Twist for rendering;
    /// treating that fallback as identity would suppress a real Twist unlock.
    static func hasExactInstance(of kind: SpaceWarpKind,
                                 in stack: [SpaceWarpOpValue]) -> Bool {
        stack.contains { $0.type == kind.rawValue }
    }
}

enum TransformationUnlockProgress {
    /// User-level progress stays out of scene/preset formats. V2 stores stable,
    /// namespaced curriculum IDs; V1 remains readable so existing learners keep
    /// everything they previously mapped.
    static let defaultsKey = "Transformations.unlockedEquationLessonIDs.v2"
    static let legacyDefaultsKey = "Transformations.unlockedEquationRawIDs.v1"

    /// UI callers see only lessons understood by this build. Unknown semantic IDs
    /// remain in the V2 payload whenever another lesson is unlocked, allowing a
    /// build without an optional transformation pack to preserve that pack's data.
    static func decode(_ encoded: String,
                       legacyEncoded: String = "") -> Set<TransformationLessonID> {
        let knownIDs = Set(TransformationEquationCatalog.lessons.map(\.id))
        return storedLessonIDs(encoded)
            .union(migratedLegacyIDs(legacyEncoded))
            .intersection(knownIDs)
    }

    /// Runtime access is still expressed in renderer IDs at the final boundary.
    /// Keeping this projection explicit prevents the curriculum store from taking
    /// an accidental dependency on GPU enum values again.
    static func runtimeKindIDs(
        from lessonIDs: Set<TransformationLessonID>
    ) -> Set<Int32> {
        Set(TransformationEquationCatalog.lessons.compactMap { lesson in
            lessonIDs.contains(lesson.id) ? lesson.kind.rawValue : nil
        })
    }

    /// Deterministic JSON avoids delimiter restrictions on future pack namespaces.
    /// Invalid IDs are discarded, while valid IDs unknown to this build survive.
    static func encode(_ lessonIDs: Set<TransformationLessonID>) -> String {
        let rawValues = lessonIDs
            .filter(\.isSafeForLocalStorage)
            .map(\.rawValue)
            .sorted()
        guard let data = try? JSONEncoder().encode(rawValues),
              let encoded = String(data: data, encoding: .utf8) else { return "[]" }
        return encoded
    }

    /// Returns a canonical V2 snapshot that merges any already-present pack IDs
    /// with known lessons imported from the legacy raw-ID store.
    static func migratedEncoding(_ encoded: String, legacyEncoded: String) -> String {
        encode(storedLessonIDs(encoded).union(migratedLegacyIDs(legacyEncoded)))
    }

    static func unlock(_ kind: SpaceWarpKind,
                       in encoded: String,
                       legacyEncoded: String = "") -> String {
        unlock(kind, merging: [encoded], legacyEncodedValues: [legacyEncoded])
    }

    /// Merges cached and freshly persisted snapshots before adding a mapping. This
    /// prevents two scene windows from overwriting one another's recently earned ID.
    static func unlock(_ kind: SpaceWarpKind,
                       merging encodedValues: [String],
                       legacyEncodedValues: [String] = []) -> String {
        var lessonIDs = encodedValues.reduce(into: Set<TransformationLessonID>()) {
            result, encoded in
            result.formUnion(storedLessonIDs(encoded))
        }
        for legacyEncoded in legacyEncodedValues {
            lessonIDs.formUnion(migratedLegacyIDs(legacyEncoded))
        }
        lessonIDs.insert(.core(kind))
        return encode(lessonIDs)
    }

    static func contains(_ kind: SpaceWarpKind,
                         in encoded: String,
                         legacyEncoded: String = "") -> Bool {
        decode(encoded, legacyEncoded: legacyEncoded).contains(.core(kind))
    }

    private static func storedLessonIDs(_ encoded: String) -> Set<TransformationLessonID> {
        guard let data = encoded.data(using: .utf8),
              let rawValues = try? JSONDecoder().decode([String].self, from: data) else {
            return []
        }
        return Set(rawValues.compactMap { rawValue in
            let lessonID = TransformationLessonID(rawValue: rawValue)
            return lessonID.isSafeForLocalStorage ? lessonID : nil
        })
    }

    private static func migratedLegacyIDs(_ encoded: String) -> Set<TransformationLessonID> {
        Set(encoded.split(separator: ",").compactMap { token in
            let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let rawID = Int32(trimmed), rawID >= 0,
                  let kind = SpaceWarpKind(rawValue: rawID) else { return nil }
            return .core(kind)
        })
    }

}

/// Scene-local drafts follow lessons rather than the currently visible text field.
/// Switching clues cannot submit a retained answer under the wrong prompt, and
/// unknown pack drafts survive while that pack is not installed.
enum TransformationEquationDraftStore {
    private static let maximumStoredDraftLength =
        TransformationEquationCatalog.maximumInputLength * 2

    static func draft(for lessonID: TransformationLessonID,
                      in encoded: String) -> String {
        storedDrafts(encoded)[lessonID] ?? ""
    }

    static func update(_ draft: String,
                       for lessonID: TransformationLessonID,
                       in encoded: String) -> String {
        var drafts = storedDrafts(encoded)
        if draft.isEmpty {
            drafts.removeValue(forKey: lessonID)
        } else if lessonID.isSafeForLocalStorage {
            drafts[lessonID] = String(draft.prefix(maximumStoredDraftLength))
        }
        return encode(drafts)
    }

    static func decode(_ encoded: String) -> [TransformationLessonID: String] {
        storedDrafts(encoded)
    }

    /// V1 used `-1` for its original default lesson (Mirror) and otherwise stored
    /// `SpaceWarpKind.rawValue`. Unknown future raw IDs remain unresolved instead
    /// of being filed under the wrong lesson.
    static func legacyLessonID(focusedRawID: Int) -> TransformationLessonID? {
        if focusedRawID < 0 { return .core(.mirror) }
        guard let rawID = Int32(exactly: focusedRawID),
              let kind = SpaceWarpKind(rawValue: rawID) else { return nil }
        return .core(kind)
    }

    private static func storedDrafts(
        _ encoded: String
    ) -> [TransformationLessonID: String] {
        guard let data = encoded.data(using: .utf8),
              let rawDrafts = try? JSONDecoder().decode([String: String].self, from: data) else {
            return [:]
        }
        return rawDrafts.reduce(into: [:]) { result, entry in
            let lessonID = TransformationLessonID(rawValue: entry.key)
            guard lessonID.isSafeForLocalStorage,
                  entry.value.count <= maximumStoredDraftLength else { return }
            result[lessonID] = entry.value
        }
    }

    private static func encode(_ drafts: [TransformationLessonID: String]) -> String {
        let rawDrafts = Dictionary(uniqueKeysWithValues: drafts.map {
            ($0.key.rawValue, $0.value)
        })
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(rawDrafts),
              let encoded = String(data: data, encoding: .utf8) else { return "{}" }
        return encoded
    }
}
