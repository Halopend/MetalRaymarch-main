import CryptoKit
import Foundation
import Synchronization

/// Everything this device manages that a scene can name: each distance
/// estimator, space warp, surface effect, atmosphere and filter that is built
/// in, ships with the app as a formula file, or is in the user's library.
///
/// A managed scene (`.thresh`) stores references only and resolves them here
/// when it opens, so it follows updates. A self-contained scene (`.threshx`)
/// carries everything in full and is left as it is. A scene file from before
/// references existed carries source too: where the catalog has the same kind
/// and id it opens with the catalog's version, and otherwise with its own
/// copy. Nothing in here knows a particular formula or effect.
///
/// Animation scenes (`.threshanim`) always embed: they are larger files that
/// are meant to play back as made, so nothing links them.
struct EffectCatalog: Sendable {
    private var effects: [String: EmbeddedFormula] = [:]
    private var order: [String] = []

    /// False while part of the user's library could not be read yet (the
    /// store is still resolving, or a formula has not downloaded). An id this
    /// catalog lacks may then still be managed.
    var isComplete = true

    /// The first one given for a kind and id is the one kept, so list what
    /// ships with the app ahead of the library's: the pickers do the same.
    /// A reference or a stand-in is never managed content.
    init(_ list: [EmbeddedFormula] = [], isComplete: Bool = true) {
        self.isComplete = isComplete
        for effect in list where !effect.isUnresolved && effects[Self.key(effect)] == nil {
            effects[Self.key(effect)] = effect
            order.append(Self.key(effect))
        }
    }

    /// The effects compiled into the app.
    static var builtIns: [EmbeddedFormula] {
        [BundledSurfaceEffects.simple] + BundledSurfaceEffects.listed
            + BundledAtmosphereEffects.all + BundledFilterEffects.all
    }

    /// What ships with the app: the built-in effects, then its formula files.
    /// Every target that opens scenes has this much.
    static let shipped = EffectCatalog(builtIns + BundledFormulaLibrary.shared)

    /// What ships with the app, then the library's.
    static func current(library: [EmbeddedFormula], isComplete: Bool = true) -> EffectCatalog {
        EffectCatalog(builtIns + BundledFormulaLibrary.shared + library, isComplete: isComplete)
    }

    func managed(_ kind: EffectKind, id: String) -> EmbeddedFormula? {
        effects[Self.key(kind, id)]
    }

    func managed(_ reference: FormulaReference) -> EmbeddedFormula? {
        managed(reference.kind, id: reference.id)
    }

    /// Whether the catalog has `item` itself: the same kind and id, the same
    /// code and the same controls. A scene made only of such items needs no
    /// source of its own.
    func isManaged(_ item: EmbeddedFormula) -> Bool {
        guard !item.isUnresolved, let found = managed(item.effectKind, id: item.id) else { return false }
        return found.isSameCode(as: item) && found.hasSameControls(as: item.asReference.namedSlots)
    }

    /// The catalog's version of `effect` when it is not the one given: the
    /// same kind and id with other source, parameters or presets.
    func newerVersion(of effect: EmbeddedFormula) -> EmbeddedFormula? {
        guard !effect.isUnresolved, let found = effects[Self.key(effect)],
              !found.isSameVersion(as: effect) else { return nil }
        return found
    }

    /// How a slot holding `item` takes the catalog's version of it, or nil
    /// when the catalog has none or has this very one. Values stay in place
    /// unless the controls moved.
    func change(linking item: EmbeddedFormula) -> SceneSlotChange? {
        guard let latest = newerVersion(of: item) else { return nil }
        let old = item.asReference.namedSlots
        guard !latest.hasSameControls(as: old) else { return SceneSlotChange(formula: latest) }
        return SceneSlotChange(formula: latest) { latest.carryingValues(fromSlots: old, $0) }
    }

    /// Everything of one kind, in the order given.
    func all(of kind: EffectKind) -> [EmbeddedFormula] {
        order.compactMap { effects[$0] }.filter { $0.effectKind == kind }
    }

    private static func key(_ effect: EmbeddedFormula) -> String { key(effect.effectKind, effect.id) }
    private static func key(_ kind: EffectKind, _ id: String) -> String { "\(kind.rawValue)|\(id)" }
}

extension FormulaReference: Identifiable {}

extension Array where Element == FormulaReference {
    /// One of each kind and id, first kept: a scene names the same thing in
    /// both copies its file keeps.
    func uniqued() -> [FormulaReference] {
        var found: [FormulaReference] = []
        for reference in self where !found.contains(where: { $0.kind == reference.kind && $0.id == reference.id }) {
            found.append(reference)
        }
        return found
    }
}

extension EmbeddedFormula {
    /// The same effect in every way a scene can tell: `==` compares only the
    /// id and the source, and a version can differ in its controls or presets
    /// alone.
    func isSameVersion(as other: EmbeddedFormula) -> Bool {
        func controls(_ formula: EmbeddedFormula) -> [String] {
            formula.params.map {
                "\($0.index)|\($0.name)|\($0.default)|\($0.min)|\($0.max)|\($0.step)|\($0.isBool == true)|\($0.isHidden == true)|\(($0.choices ?? []).map { "\($0.label)=\($0.value)" })"
            }
        }
        return self == other && presets == other.presets && controls(self) == controls(other)
    }

    /// The same control names in the same slots, so values need no carrying.
    func hasSameControls(as slots: [(index: Int, name: String)]) -> Bool {
        let own = asReference.namedSlots
        return own.count == slots.count && zip(own, slots).allSatisfy { $0.index == $1.index && $0.name == $1.name }
    }

    /// Values for this version's sixteen slots, taken from another version of
    /// the effect by its control names, which is all a reference keeps: a
    /// control keeps its value by name, wherever its slot has moved, and a
    /// control the other version lacks starts at its default.
    /// A control whose name the old version lacks is taken as renamed when the
    /// old control in its slot has a name this version no longer uses and its
    /// value fits the new range; otherwise it starts at its default.
    func carryingValues(fromSlots old: [(index: Int, name: String)], _ value: (Int) -> Float) -> [Float] {
        var values = [Float](repeating: 0, count: 16)
        let names = Set(params.map(\.name))
        for parameter in params where values.indices.contains(parameter.index) {
            // The same name in the same slot first, so two controls that
            // share a name each keep their own value.
            let named = old.first { $0.index == parameter.index && $0.name == parameter.name }
                ?? old.first { $0.name == parameter.name }
            var carried = named.map { value($0.index) } ?? parameter.default
            if named == nil, let renamed = old.first(where: { $0.index == parameter.index && !names.contains($0.name) }) {
                let kept = value(renamed.index)
                if kept.isFinite, kept >= parameter.min, kept <= parameter.max { carried = kept }
            }
            values[parameter.index] = carried.isFinite ? carried : parameter.default
        }
        return values
    }
}

// MARK: - Every place a scene holds a formula or effect

/// What replaces the content of one slot: the formula or effect, and, when
/// its controls moved, how to carry the slot's sixteen values across.
struct SceneSlotChange {
    var formula: EmbeddedFormula
    var carry: (((Int) -> Float) -> [Float])? = nil
}

extension SurfaceEffectConfig {
    fileprivate mutating func updateSlots(_ change: (EmbeddedFormula) -> SceneSlotChange?) {
        if let item = effectSlot, let next = change(item) {
            let values = next.carry?({ value(at: $0) })
            effectSlot = next.formula
            if let values { parameterValues = values }
        }
        if let item = atmosphereSlot, let next = change(item) {
            let values = next.carry?({ atmosphereValue(at: $0) })
            atmosphereSlot = next.formula
            if let values { atmosphereValues = values }
        }
        for index in moreAtmospheres.indices {
            let layer = moreAtmospheres[index]
            guard let next = change(layer.effect) else { continue }
            let values = next.carry?({ layer.value(at: $0) })
            moreAtmospheres[index].effect = next.formula
            if let values { moreAtmospheres[index].values = values }
        }
    }
    fileprivate var slots: [EmbeddedFormula] { [effectSlot, atmosphereSlot].compactMap { $0 } + moreAtmospheres.map(\.effect) }

    /// Swaps in the catalog's version of the surface effect and of the
    /// atmosphere. True if either changed.
    @discardableResult
    mutating func link(to catalog: EffectCatalog) -> Bool {
        var changed = false
        updateSlots { item in
            let change = catalog.change(linking: item)
            if change != nil { changed = true }
            return change
        }
        return changed
    }
}

extension Array where Element == PostFilterLayer {
    fileprivate mutating func updateSlots(_ change: (EmbeddedFormula) -> SceneSlotChange?) {
        for index in indices {
            guard case .custom(var settings) = self[index].filter, let next = change(settings.effect) else { continue }
            let kept = settings.values
            settings.effect = next.formula
            if let carry = next.carry { settings.values = carry { kept.indices.contains($0) ? kept[$0] : 0 } }
            self[index].filter = .custom(settings)
        }
    }
    fileprivate var slots: [EmbeddedFormula] { compactMap { $0.custom?.effect } }

    @discardableResult
    mutating func link(to catalog: EffectCatalog) -> Bool {
        var changed = false
        updateSlots { item in
            let change = catalog.change(linking: item)
            if change != nil { changed = true }
            return change
        }
        return changed
    }
}

extension FractalPreset {
    /// The formula this scene writes. A built-in primitive is described by its
    /// selector and sizes and is never written, so it is not a slot.
    private var holdsWrittenFormula: Bool {
        embeddedFormula.map { !$0.isBundledConstructionPrimitive } ?? false
    }

    /// Every formula and effect this scene holds: the formula, then the
    /// surface effect, atmosphere and custom filters of both copies the file
    /// keeps (the flat fields and the scene state).
    var slots: [EmbeddedFormula] {
        (holdsWrittenFormula ? [embeddedFormula].compactMap { $0 } : [])
            + (surfaceEffect?.slots ?? []) + (sceneState?.display.surfaceEffect?.slots ?? [])
            + (postFilterLayers?.slots ?? []) + (sceneState?.lighting.filterLayers.slots ?? [])
    }

    /// The one walk over those slots that resolving, storing and embedding
    /// all use, so no copy is ever handled differently from another.
    mutating func updateSlots(_ change: (EmbeddedFormula) -> SceneSlotChange?) {
        if holdsWrittenFormula, let item = embeddedFormula, let next = change(item) {
            embeddedFormula = next.formula
            if let carry = next.carry {
                if let flat = formulaParamValues {
                    formulaParamValues = carry { flat.indices.contains($0) ? flat[$0] : 0 }
                }
                if let state = sceneState?.geometry.formulaParams {
                    let values = carry { FormulaCatalog.getParam(state, index: $0) }
                    for index in 0..<16 {
                        FormulaCatalog.setParam(&sceneState!.geometry.formulaParams, index: index, value: values[index])
                    }
                }
            }
        }
        surfaceEffect?.updateSlots(change)
        sceneState?.display.surfaceEffect?.updateSlots(change)
        postFilterLayers?.updateSlots(change)
        sceneState?.lighting.filterLayers.updateSlots(change)
    }

    /// What this scene names that this device does not have.
    var unresolvedReferences: [FormulaReference] {
        slots.compactMap { $0.isUnresolved ? $0.reference : nil }.uniqued()
    }

    /// True when a file of this scene would hold Metal source.
    var carriesMetal: Bool { slots.contains { !$0.isUnresolved } }

    /// Whether opening leaves this scene's own copies alone: the user chose
    /// to embed, or the file it came from is self-contained.
    var isFrozen: Bool { embedsEffects || fileIsSelfContained }
}

// MARK: - Opening, storing and exporting

/// A scene as it opens, and what it names that could not be found.
struct SceneResolution {
    var scene: FractalPreset
    var missing: [FormulaReference]
}

extension FractalPreset {
    /// This scene as it opens.
    ///
    /// - A reference becomes the catalog's formula or effect of that kind and
    ///   id. One the catalog lacks is reported in `missing` and the scene
    ///   still opens: a distance estimator, space warp or filter gets a plain
    ///   stand-in, a surface or atmosphere slot stays empty, and each keeps
    ///   its reference so that saving writes it back unchanged.
    /// - Source carried by a frozen scene is left as it is.
    /// - Source carried by any other scene (a file from before references)
    ///   gives way to the catalog's version of the same kind and id, and is
    ///   used as carried where the catalog has none.
    ///
    /// Values stay in their slots unless the controls moved, and then follow
    /// their control by name.
    func resolved(in catalog: EffectCatalog) -> SceneResolution {
        var scene = self
        var missing: [FormulaReference] = []
        let frozen = isFrozen
        scene.updateSlots { item in
            if item.isUnresolved, let reference = item.reference {
                guard let managed = catalog.managed(reference) else {
                    missing = (missing + [reference]).uniqued()
                    guard item.isReference, let standIn = EmbeddedFormula.standIn(for: reference) else { return nil }
                    return SceneSlotChange(formula: standIn)
                }
                let old = reference.namedSlots
                guard reference.controls != nil, !managed.hasSameControls(as: old) else {
                    return SceneSlotChange(formula: managed)
                }
                return SceneSlotChange(formula: managed) { managed.carryingValues(fromSlots: old, $0) }
            }
            return frozen ? nil : catalog.change(linking: item)
        }
        return SceneResolution(scene: scene, missing: missing)
    }

    /// What a save into the library writes. Call it on the scene as it opens
    /// (`resolved(in:)`), so the choice is made on what the scene shows.
    ///
    /// - Something the scene names but this device lacks is written back as
    ///   the reference it was read as, always.
    /// - When the user chose to embed, or anything else the scene holds is
    ///   not the catalog's own (an id it does not have, or other code under
    ///   that id), every formula and effect is written in full: `.threshx`.
    /// - Otherwise each is written as a reference: `.thresh`, with no Metal.
    ///
    /// The result's `fileIsSelfContained` says which, and with it the
    /// extension (`storeExtension`).
    func storedForm(in catalog: EffectCatalog) -> FractalPreset {
        var scene = self
        let unmanaged = slots.filter { !$0.isUnresolved && !catalog.isManaged($0) }
        if !embedsEffects, unmanaged.isEmpty {
            scene.updateSlots { item in
                item.isUnresolved ? nil : SceneSlotChange(formula: EmbeddedFormula(reference: item.asReference))
            }
            scene.fileIsSelfContained = false
        } else if !embedsEffects, !isFrozen, !catalog.isComplete,
                  unmanaged.allSatisfy({ catalog.managed($0.effectKind, id: $0.id) == nil }) {
            // Part of the library cannot be read yet, so an id the catalog
            // lacks may still be managed. Nothing is decided on a guess: the
            // scene keeps the form it has (its own copies, still following
            // the catalog) until a save that can see the whole library.
            scene.fileIsSelfContained = false
        } else {
            scene.fileIsSelfContained = true
        }
        // Builds from before references read the flat fields strictly and the
        // scene state leniently. A reference they cannot read must therefore
        // also be in a flat field, so they skip the file whole instead of
        // opening it with part of its state reset.
        if scene.surfaceEffect == nil, let state = scene.sceneState?.display.surfaceEffect,
           state.slots.contains(where: \.isUnresolved) {
            scene.surfaceEffect = state
        }
        if scene.postFilterLayers == nil, let state = scene.sceneState?.lighting.filterLayers,
           state.slots.contains(where: \.isUnresolved) {
            scene.postFilterLayers = state
        }
        return scene
    }

    /// This scene with everything it uses in full, for export and for
    /// embedding: what it shows now, so a scene that follows the catalog is
    /// brought up to it first. Throws when something it names is missing.
    ///
    /// `asShown` is for a scene built from what the view shows: it has been
    /// opened against the catalog already, and a copy it holds that differs
    /// from the managed one (an edit not saved to the library) is kept.
    func selfContained(in catalog: EffectCatalog, asShown: Bool = false) throws -> FractalPreset {
        var shown = self
        if asShown { shown.fileIsSelfContained = true }
        let resolution = shown.resolved(in: catalog)
        guard resolution.missing.isEmpty else { throw SceneExportError.missing(resolution.missing) }
        var scene = resolution.scene
        scene.fileIsSelfContained = true
        return scene
    }

    /// This scene with the versions it shows now frozen in by the user's
    /// choice.
    func embeddingEffects(from catalog: EffectCatalog) -> FractalPreset {
        var scene = resolved(in: catalog).scene
        scene.embedsEffects = true
        return scene
    }

    /// The names of what keeps this scene from being stored as references:
    /// what it holds that the catalog does not have as it is.
    func unmanagedItems(in catalog: EffectCatalog) -> [EmbeddedFormula] {
        var found: [EmbeddedFormula] = []
        for item in slots where !item.isUnresolved && !catalog.isManaged(item)
            && !found.contains(where: { $0.effectKind == item.effectKind && $0.id == item.id }) {
            found.append(item)
        }
        return found
    }
}

/// Why a scene cannot be written with everything it uses.
enum SceneExportError: LocalizedError, Equatable {
    case missing([FormulaReference])

    var errorDescription: String? {
        switch self {
        case .missing(let references):
            return MissingContentWording.uses(references.map(\.name.localizedDisplay))
        }
    }
}

/// What is said about formulas and effects a scene names that this device
/// does not have, given their names. Each message is a whole sentence for
/// one name and another for several, so both read right in every language.
enum MissingContentWording {
    private static func list(_ names: [String]) -> String { names.formatted(.list(type: .and)) }

    static func uses(_ names: [String]) -> String {
        names.count == 1
            ? String(localized: "This scene uses \(list(names)), which is not on this device.")
            : String(localized: "This scene uses \(list(names)), which are not on this device.")
    }

    /// The scene opened with stand-ins.
    static func opened(_ names: [String]) -> String {
        names.count == 1
            ? String(localized: "This scene uses \(list(names)), which is not on this device. A stand-in is shown until it is back, and the scene keeps its link to it.")
            : String(localized: "This scene uses \(list(names)), which are not on this device. Stand-ins are shown until they are back, and the scene keeps its links to them.")
    }

    /// An animation would keep the stand-ins.
    static func animation(_ names: [String]) -> String {
        names.count == 1
            ? String(localized: "This scene uses \(list(names)), which is not on this device. Put it back in your library before making an animation, so the animation keeps the real thing.")
            : String(localized: "This scene uses \(list(names)), which are not on this device. Put them back in your library before making an animation, so the animation keeps the real things.")
    }

    static func export(scene: String, _ names: [String]) -> String {
        names.count == 1
            ? String(localized: "“\(scene)” can’t be exported: it uses \(list(names)), which is not on this device.")
            : String(localized: "“\(scene)” can’t be exported: it uses \(list(names)), which are not on this device.")
    }
}

// MARK: - Recognizing the same code

extension EmbeddedFormula {
    private static let codeFingerprints = Mutex<[String: String]>([:])

    /// A fingerprint of what the code does rather than how it is typed:
    /// comments are dropped and spacing is ignored, so two copies that differ
    /// only in a note or an indent are the same code. The identity, name,
    /// controls and presets are not part of it. `sourceHash` stays byte-exact
    /// for compile caches; this is only for telling people what they have.
    var codeFingerprint: String {
        let key = sourceHash
        if let known = Self.codeFingerprints.withLock({ $0[key] }) { return known }
        var code = metalSource
        for (pattern, replacement) in [("/\\*[\\s\\S]*?\\*/", " "), ("//[^\n]*", " "), ("\\s+", " "),
                                       ("(?<![A-Za-z0-9_]) | (?![A-Za-z0-9_])", "")] {
            code = code.replacingOccurrences(of: pattern, with: replacement, options: .regularExpression)
        }
        let digest = SHA256.hash(data: Data("\(effectKind.rawValue)|\(functionStem)|\(code)".utf8))
        let fingerprint = digest.map { String(format: "%02x", $0) }.joined()
        Self.codeFingerprints.withLock { $0[key] = fingerprint }
        return fingerprint
    }

    func isSameCode(as other: EmbeddedFormula) -> Bool {
        sourceHash == other.sourceHash || codeFingerprint == other.codeFingerprint
    }
}
