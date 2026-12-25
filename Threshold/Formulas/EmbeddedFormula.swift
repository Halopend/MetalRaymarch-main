//
//  EmbeddedFormula.swift
//  Threshold
//
//  Portable distance-estimator payload that can ship inside .threshfx, .threshanim,
//  or .thresh scene files. Carries Metal source for both DE variants
//  (DE_<stem> + DE_<stem>_Dist) plus catalog-style parameter metadata.
//
//  The renderer compiles the embedded source at runtime into a separate MTLLibrary
//  and treats the formula as FractalModelType.custom for dispatch & cache keying.
//

import CryptoKit
import Foundation
import Synchronization

// MARK: - Container (for standalone .threshfx files)

/// File-level wrapper for a `.threshfx` document.
///
/// Version 2 (written since December 2026) has one version number and states
/// everything the version-1 file left implicit:
///
///     { "threshfx": 2,
///       "effect": { "kind": "surface", "id": "…", "name": "…",
///                   "entry": "Surface_Matte",   // the function, named outright
///                   "source": "…Metal…" } }
///
/// * `kind` is required (version 1 read a missing kind as a fractal).
/// * `entry` names the function the kind calls (`DE_<stem>`,
///   `Surface_<stem>`, `Filter_<stem>`, `Atmosphere_<stem>`,
///   `customSpaceWarp`) instead of a stem plus a prefix the reader had to know.
/// * Parameters are written once: when the source declares them with
///   `// @param` lines the file has no `params` array; a source without them
///   keeps the array.
/// * The shader contract's fields sit beside the rest: `abi` (the entry
///   points' signature: 1 or 2) and `dependencies`;
///   `implicitHelpers` marks a formula written before dependencies were
///   declared, which still sees every bundled helper.
///
/// Version-1 files (`{ "version": 1, "formula": {…} }`) still open. Every
/// save writes version 2; app versions before it cannot open those files.
struct EmbeddedFormulaContainer: Codable, Equatable {
    /// Format version of the file this was read from, or will be written as.
    let version: Int
    /// The effect payload.
    var formula: EmbeddedFormula

    static let currentVersion: Int = 2

    init(formula: EmbeddedFormula, version: Int = EmbeddedFormulaContainer.currentVersion) {
        self.version = version
        self.formula = formula
    }

    private enum CodingKeys: String, CodingKey {
        case threshfx, effect
        case version, formula
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let format = try c.decodeIfPresent(Int.self, forKey: .threshfx) {
            guard format == 2 else {
                throw DecodingError.dataCorruptedError(
                    forKey: .threshfx, in: c,
                    debugDescription: "This .threshfx file needs a newer version of Threshold (format \(format)).")
            }
            version = format
            formula = try c.decode(ThreshFXEffect.self, forKey: .effect).formula
        } else {
            version = try c.decode(Int.self, forKey: .version)
            formula = try c.decode(EmbeddedFormula.self, forKey: .formula)
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(Self.currentVersion, forKey: .threshfx)
        try c.encode(ThreshFXEffect(formula), forKey: .effect)
    }
}

/// A named look for an effect: a value for each of its parameters, stored with
/// the effect (`presets` in a `.threshfx`) and offered beside its sliders.
struct EffectPreset: Codable, Equatable, Sendable, Identifiable {
    var name: String
    /// Parameter name to value. A parameter the preset leaves out takes its
    /// default, so a preset always gives the whole look. Names rather than
    /// indices keep a hand-written file readable; a name the effect no longer
    /// declares is ignored.
    var values: [String: Float]
    /// A surface effect's Use Scene Colors. Nil leaves the choice as it is.
    var useSceneColors: Bool?

    var id: String { name }

    init(_ name: String, _ values: [String: Float] = [:], useSceneColors: Bool? = nil) {
        self.name = name
        self.values = values
        self.useSceneColors = useSceneColors
    }

    private enum CodingKeys: String, CodingKey {
        case name, values
        case useSceneColors = "sceneColors"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        values = try c.decodeIfPresent([String: Float].self, forKey: .values) ?? [:]
        useSceneColors = try c.decodeIfPresent(Bool.self, forKey: .useSceneColors)
    }

    /// The value this preset gives a parameter.
    func value(for parameter: FormulaParamDescriptor) -> Float {
        guard let value = values[parameter.name], value.isFinite else { return parameter.default }
        return value
    }
}

/// The `effect` object of a version-2 `.threshfx` file; see
/// `EmbeddedFormulaContainer`. Converts to and from the in-memory
/// `EmbeddedFormula` without loss, so the source hash of a formula is the
/// same whichever version it was read from.
struct ThreshFXEffect: Codable {
    var formula: EmbeddedFormula

    init(_ formula: EmbeddedFormula) { self.formula = formula }

    private enum CodingKeys: String, CodingKey {
        case kind, id, name, category, author, description
        case entry, stem, abi, implicitHelpers, dependencies
        case polarRotation, marchProfile, geometryBindings
        case params, presets, defaultIterations, defaultColorIterations, supportedEffectTags
        case source
    }

    /// The function a kind's renderer calls, for a stem. A space warp's
    /// functions have fixed names, so its stem is stored apart.
    static func entry(kind: EffectKind, stem: String) -> String {
        switch kind {
        case .fractal: return "DE_\(stem)"
        case .spaceWarp: return "customSpaceWarp"
        case .surface: return "Surface_\(stem)"
        case .filter: return "Filter_\(stem)"
        case .atmosphere: return "Atmosphere_\(stem)"
        }
    }

    static func stem(kind: EffectKind, entry: String) -> String? {
        switch kind {
        case .fractal: return entry.hasPrefix("DE_") ? String(entry.dropFirst(3)) : nil
        case .spaceWarp: return nil
        case .surface: return entry.hasPrefix("Surface_") ? String(entry.dropFirst(8)) : nil
        case .filter: return entry.hasPrefix("Filter_") ? String(entry.dropFirst(7)) : nil
        case .atmosphere: return entry.hasPrefix("Atmosphere_") ? String(entry.dropFirst(11)) : nil
        }
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try c.decode(EffectKind.self, forKey: .kind)
        let source = try c.decode(String.self, forKey: .source)
        let abi = try c.decodeIfPresent(Int.self, forKey: .abi)
        let entry = try c.decode(String.self, forKey: .entry)
        // Scene functions (abi 3, entry `sceneDE`) were removed with the tiled
        // raymarcher. Say so, rather than report a malformed entry name.
        if abi == FormulaShaderContract.retiredSceneFunctionVersion
            || (kind == .fractal && entry == FormulaShaderContract.retiredSceneFunctionEntry) {
            throw EmbeddedFormula.ValidationError.sceneFunctionNoLongerSupported
        }
        let expected = Self.entry(kind: kind, stem: "")
        let stem: String
        if let explicit = try c.decodeIfPresent(String.self, forKey: .stem) {
            stem = explicit
        } else if let derived = Self.stem(kind: kind, entry: entry) {
            stem = derived
        } else {
            throw DecodingError.dataCorruptedError(
                forKey: .entry, in: c,
                debugDescription: "A \(kind.rawValue) effect's entry must be \(expected)… (found \(entry)).")
        }
        let contract: FormulaShaderContract? = try abi.map { version in
            FormulaShaderContract(
                version: version,
                dependencies: try c.decodeIfPresent([FormulaSourceModule].self, forKey: .dependencies) ?? [],
                polarRotation: try c.decodeIfPresent(FormulaPolarRotation.self, forKey: .polarRotation),
                marchProfile: try c.decodeIfPresent(DEMarchProfile.self, forKey: .marchProfile),
                geometryBindings: try c.decodeIfPresent(FormulaGeometryBindings.self, forKey: .geometryBindings))
        }
        let params = try c.decodeIfPresent([FormulaParamDescriptor].self, forKey: .params)
            ?? FormulaPragmaParser.parse(source).params
        formula = EmbeddedFormula(
            schemaVersion: try c.decodeIfPresent(Bool.self, forKey: .implicitHelpers) == true
                ? 1 : EmbeddedFormula.currentSchemaVersion,
            kind: kind,
            id: try c.decode(String.self, forKey: .id),
            name: try c.decode(String.self, forKey: .name),
            category: try c.decodeIfPresent(String.self, forKey: .category),
            author: try c.decodeIfPresent(String.self, forKey: .author),
            formulaDescription: try c.decodeIfPresent(String.self, forKey: .description),
            functionStem: stem,
            metalSource: source,
            params: params,
            defaultIterations: try c.decodeIfPresent(Int.self, forKey: .defaultIterations),
            defaultColorIterations: try c.decodeIfPresent(Int.self, forKey: .defaultColorIterations),
            supportedEffectTagsRaw: try c.decodeIfPresent([String].self, forKey: .supportedEffectTags),
            shaderContract: contract,
            presets: try c.decodeIfPresent([EffectPreset].self, forKey: .presets))
    }

    func encode(to encoder: Encoder) throws {
        // A `.threshfx` holds a formula in full, never a reference or what
        // stood in for one.
        if formula.isUnresolved { throw EmbeddedFormula.ValidationError.unresolvedReference(formula.name) }
        var c = encoder.container(keyedBy: CodingKeys.self)
        let kind = formula.effectKind
        try c.encode(kind, forKey: .kind)
        try c.encode(formula.id, forKey: .id)
        try c.encode(formula.name, forKey: .name)
        try c.encodeIfPresent(formula.category, forKey: .category)
        try c.encodeIfPresent(formula.author, forKey: .author)
        try c.encodeIfPresent(formula.formulaDescription, forKey: .description)
        let entry = Self.entry(kind: kind, stem: formula.functionStem)
        try c.encode(entry, forKey: .entry)
        if Self.stem(kind: kind, entry: entry) != formula.functionStem {
            try c.encode(formula.functionStem, forKey: .stem)
        }
        if formula.schemaVersion < 2 { try c.encode(true, forKey: .implicitHelpers) }
        if let contract = formula.shaderContract {
            try c.encode(contract.version, forKey: .abi)
            if !contract.dependencies.isEmpty { try c.encode(contract.dependencies, forKey: .dependencies) }
            try c.encodeIfPresent(contract.polarRotation, forKey: .polarRotation)
            try c.encodeIfPresent(contract.marchProfile, forKey: .marchProfile)
            try c.encodeIfPresent(contract.geometryBindings, forKey: .geometryBindings)
        }
        // Written once: the source's `// @param` lines when they say the same.
        let declared = FormulaPragmaParser.parse(formula.metalSource)
        if !(declared.hasPragmas && Self.sameParams(declared.params, formula.params)) {
            try c.encode(formula.params, forKey: .params)
        }
        if let presets = formula.presets, !presets.isEmpty { try c.encode(presets, forKey: .presets) }
        try c.encodeIfPresent(formula.defaultIterations, forKey: .defaultIterations)
        try c.encodeIfPresent(formula.defaultColorIterations, forKey: .defaultColorIterations)
        try c.encodeIfPresent(formula.supportedEffectTagsRaw, forKey: .supportedEffectTags)
        try c.encode(formula.metalSource, forKey: .source)
    }

    private static func sameParams(_ a: [FormulaParamDescriptor], _ b: [FormulaParamDescriptor]) -> Bool {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let sort = { (list: [FormulaParamDescriptor]) in list.sorted { $0.index < $1.index } }
        return (try? encoder.encode(sort(a))) == (try? encoder.encode(sort(b)))
    }
}

// MARK: - Effect kind

/// What kind of GPU effect an embedded payload carries. The format is otherwise
/// identical (`.threshfx`); only the required Metal functions + the compiler's
/// injection point differ. Stored as an OPTIONAL on `EmbeddedFormula` so old files
/// (no key) decode to nil → treated as `.fractal` (full backward compatibility).
///
/// What each kind is, when it runs, where it appears and what it replaces is
/// written once, in `EffectKind.guide` (EffectKindGuide.swift).
enum EffectKind: String, Codable, Equatable, Sendable {
    /// A fractal distance estimator: defines `DE_<stem>` + `DE_<stem>_Dist`,
    /// injected at the dispatch markers; rides `FractalModelType.custom`.
    case fractal
    /// A space-domain warp: defines `customSpaceWarp` + `customSpaceWarpDEScale`,
    /// injected at `// __CUSTOM_SPACE_WARP__`; applies to any fractal.
    case spaceWarp
    /// Surface color/shading evaluated after a ray hit, independently of geometry.
    case surface
    /// An image filter: a Post Processing layer that defines
    /// `float3 Filter_<stem>(FilterInput input, FormulaParams fp)`, run on the
    /// finished image in display pixels (see CustomFilterPipelines).
    case filter
    /// A custom atmosphere: `float3 Atmosphere_<stem>(AtmosphereInput, FormulaParams)`
    /// runs once per pixel after fog and glow, with the ray and its hit
    /// distance (SimpleLighting.h). It compiles into the scene shader, like a
    /// surface effect, and rides in `SurfaceEffectConfig.atmosphere`.
    case atmosphere

    /// Library section title for this kind. A future effect kind (e.g. a 2D
    /// filter) slots in here without touching the picker: add the case, its
    /// Metal contract, and these three labels.
    var librarySectionTitle: String {
        switch self {
        case .fractal: return String(localized: "Fractal Formulas")
        case .spaceWarp: return String(localized: "Space Warps")
        case .surface: return "Surface Effects"
        case .filter: return String(localized: "Filters")
        case .atmosphere: return String(localized: "Atmospheres")
        }
    }

    /// Short human label for provenance captions and pickers.
    var displayName: String {
        switch self {
        case .fractal: return String(localized: "Fractal Formula")
        case .spaceWarp: return String(localized: "Space Warp")
        case .surface: return String(localized: "Surface Effect")
        case .filter: return String(localized: "Filter")
        case .atmosphere: return String(localized: "Atmosphere")
        }
    }

    /// SF Symbol for the kind's library tile.
    var icon: String {
        switch self {
        case .fractal: return "function"
        case .spaceWarp: return "arrow.triangle.2.circlepath"
        case .surface: return "lightbulb"
        case .filter: return "camera.filters"
        case .atmosphere: return "cloud.fog"
        }
    }

    /// Stable display order for grouped library sections.
    static let libraryOrder: [EffectKind] = [.fractal, .spaceWarp, .surface, .atmosphere, .filter]
}

/// Shared source-module names for bundled and portable formula compilation.
/// Dependencies are explicit; the compiler never guesses them from source text.
enum FormulaSourceModule: String, Codable, CaseIterable, Sendable {
    case mandelbulb, menger, quaternionJulia, octahedron, mengerSphere
    case theliPseudoKleinian, kleinian

    var source: String {
        switch self {
        case .mandelbulb: return EmbeddedMetalSources.mandelbulbH
        case .menger: return EmbeddedMetalSources.mengerH
        case .quaternionJulia: return EmbeddedMetalSources.quaternionJuliaH
        case .octahedron: return EmbeddedMetalSources.octahedronH
        case .mengerSphere: return EmbeddedMetalSources.mengerSphereH
        case .theliPseudoKleinian: return EmbeddedMetalSources.theliPseudoKleinianH
        case .kleinian: return EmbeddedMetalSources.kleinianH
        }
    }

    static func resolve(_ requested: [Self]) -> [Self] {
        let selected = Set(requested)
        return allCases.filter { selected.contains($0) }
    }
}

/// Parameter motion is part of the portable formula definition, not a
/// built-in type switch. Both catalog descriptors execute this same operation.
enum FormulaPolarRotation: Codable, Equatable, Sendable {
    case angle(index: Int)
    case plane(x: Int, y: Int)

    var indices: [Int] {
        switch self {
        case .angle(let index): return [index]
        case .plane(let x, let y): return [x, y]
        }
    }

    func apply(to params: inout FormulaParams, angle: Float) {
        switch self {
        case .angle(let index):
            FormulaCatalog.setParam(&params, index: index,
                value: FormulaCatalog.getParam(params, index: index) + angle)
        case .plane(let x, let y):
            let a = FormulaCatalog.getParam(params, index: x)
            let b = FormulaCatalog.getParam(params, index: y)
            FormulaCatalog.setParam(&params, index: x, value: a * cos(angle) - b * sin(angle))
            FormulaCatalog.setParam(&params, index: y, value: a * sin(angle) + b * cos(angle))
        }
    }
}

/// Versioned equation ABI: both DE entry points use FormulaParams and OrbitData.
/// A missing contract identifies the original format's implicit access to every
/// bundled helper. New documents declare just the modules they use.
struct FormulaGeometryBindings: Codable, Equatable, Sendable {
    var minDistance: Int? = nil
    var foldingLimit: Int? = nil
    var sphereRadius: Int? = nil
    var fractalScale: Int? = nil
    var indices: [Int] { [minDistance, foldingLimit, sphereRadius, fractalScale].compactMap { $0 } }

    func index(for action: FingerGestureAction) -> Int? {
        switch action {
        case .minDistance: return minDistance
        case .foldingLimit: return foldingLimit
        case .sphereRadius: return sphereRadius
        case .fractalScale: return fractalScale
        default: return nil
        }
    }
}

struct FormulaShaderContract: Codable, Equatable, Sendable {
    /// The entry-point signatures this build compiles.
    static let supportedVersions = 1...2
    /// Version 3 was the scene-function contract (one `sceneDE`, drawn by a
    /// separate tiled raymarcher). It was removed; the number and entry name
    /// stay so an old file is refused by name instead of misread.
    static let retiredSceneFunctionVersion = 3
    static let retiredSceneFunctionEntry = "sceneDE"

    var version: Int = 1
    var dependencies: [FormulaSourceModule] = []
    var polarRotation: FormulaPolarRotation?
    var marchProfile: DEMarchProfile?
    var geometryBindings: FormulaGeometryBindings?
}

// MARK: - Reference to a managed formula or effect

/// What a managed scene (`.thresh`) stores in place of a formula or effect:
/// which one, and nothing of its Metal source. On open it resolves by kind
/// and id against what the app manages (built-in, shipped with the app, or in
/// the user's library); see `FractalPreset.resolved(in:)`.
struct FormulaReference: Codable, Equatable, Sendable {
    var kind: EffectKind
    var id: String
    /// For messages when the reference does not resolve.
    var name: String
    /// The version the scene was saved against. Informational: resolution is
    /// by kind and id.
    var sourceHash: String?
    /// The control name of each parameter slot, trimmed after the last used
    /// one, so values follow a control whose slot later moves.
    var controls: [String?]?

    /// The slots that carry a named control.
    var namedSlots: [(index: Int, name: String)] {
        (controls ?? []).enumerated().compactMap { index, name in name.map { (index, $0) } }
    }
}

// MARK: - Embedded formula payload

/// A self-contained fractal distance estimator: Metal source + parameter metadata.
///
/// The same payload is embedded inside `.threshfx`, `.threshanim`, and `.thresh`
/// files under the shared `embeddedFormula` JSON key. When loaded, the renderer:
///   1. Validates the source (length, regex, forbidden tokens).
///   2. Registers an ephemeral entry in `FormulaCatalog` keyed to `FractalModelType.custom`.
///   3. Synthesizes a Metal source that wraps the embedded DE in the standard render
///      kernels and compiles a separate MTLLibrary keyed by `sourceHash`.
struct EmbeddedFormula: Codable, Equatable {
    static let currentSchemaVersion = 2

    /// Two embedded formulas are considered equal when their `id` and
    /// `sourceHash` (SHA-256 of stem + Metal source) match. We avoid synthesized
    /// Equatable because `FormulaParamDescriptor` does not (yet) conform.
    static func == (lhs: EmbeddedFormula, rhs: EmbeddedFormula) -> Bool {
        lhs.id == rhs.id && lhs.sourceHash == rhs.sourceHash
            && lhs.reference?.kind == rhs.reference?.kind && lhs.reference?.id == rhs.reference?.id
    }

    // MARK: Schema

    /// Schema version. Lets future fields land without breaking older readers.
    var schemaVersion: Int

    /// Effect kind. Optional so old files (no key) decode to nil; use `effectKind`
    /// to read the resolved value (nil → `.fractal`).
    var kind: EffectKind?

    /// Resolved effect kind (defaults to `.fractal` for legacy payloads).
    var effectKind: EffectKind { kind ?? .fractal }

    /// Stable identifier (e.g. `"user.boxFold01"`). Must be unique within a session.
    var id: String

    /// Author-facing display name (e.g. `"Box Fold 01"`). Used in pickers.
    var name: String

    /// Optional grouping name shown alongside built-in categories. Defaults to "Custom".
    var category: String?

    /// Optional author / mathematician / artist credit.
    var author: String?

    /// Optional long-form description shown in info popovers.
    var formulaDescription: String?

    /// Bare function-name stem. The Metal source MUST define both
    /// `DE_<functionStem>` (orbit-tracking variant) and `DE_<functionStem>_Dist`
    /// (lean distance-only variant).
    /// Validated against `[A-Za-z_][A-Za-z0-9_]*`.
    var functionStem: String { didSet { sourceHashCache = SourceHashCache() } }

    /// Metal source body for the distance estimator (the contents of a `.h` file).
    /// Must define both DE variants and may rely on declarations from
    /// `FractalFormulaCommon.h` (which is prepended automatically at compile time).
    var metalSource: String { didSet { sourceHashCache = SourceHashCache() } }
    var shaderContract: FormulaShaderContract? { didSet { sourceHashCache = SourceHashCache() } }

    /// `sourceHash` is read by `==`, cache keys and list identity, often many
    /// times per view update, so it is computed once per value. Copies share the
    /// box; changing an input gives the changed copy a fresh one.
    private final class SourceHashCache: Sendable {
        let value = Mutex<String?>(nil)
    }
    private var sourceHashCache = SourceHashCache()

    /// Catalog-style parameter metadata (reuses `FormulaParamDescriptor`).
    /// Indexes must be in 0...15 and unique.
    var params: [FormulaParamDescriptor]

    /// Named looks: parameter values the effect's controls offer as one tap.
    /// Not part of `sourceHash` or `==`: changing them never recompiles.
    var presets: [EffectPreset]?
    static let maxPresets = 64

    /// Optional default iteration count for new keyframes/presets.
    var defaultIterations: Int?

    /// Optional default color-iteration count.
    var defaultColorIterations: Int?

    /// Effect tags to surface in UI (raw `EffectTag.rawValue` strings).
    /// When omitted a baseline set is used. Stored raw so unknown tags from a future
    /// app version don't break decoding.
    var supportedEffectTagsRaw: [String]?

    /// Set while this value stands for something the scene names but this
    /// device could not supply: either a bare reference (no source, as read
    /// from a managed scene before it is resolved) or a stand-in (see
    /// `standIn(for:)`). Encoding writes this reference and nothing else, so
    /// a save never replaces what the scene names with what stood in for it.
    /// Not part of `sourceHash`.
    var reference: FormulaReference?

    /// A reference as read from a file: no source to compile.
    var isReference: Bool { reference != nil && metalSource.isEmpty }
    /// Source the app supplies while a reference cannot be resolved.
    var isStandIn: Bool { id == Self.standInID }
    /// Not the formula or effect the scene names.
    var isUnresolved: Bool { isReference || isStandIn }

    /// What tells one formula from another across the reference and the
    /// resolved form: a reference has no source of its own to hash.
    var identityHash: String {
        guard let reference else { return sourceHash }
        return reference.sourceHash ?? "\(reference.kind.rawValue)|\(reference.id)"
    }
    var shortIdentityHash: String { String(identityHash.prefix(12)) }

    /// The reference a managed scene stores for this formula.
    var asReference: FormulaReference {
        if let reference { return reference }
        let last = params.map(\.index).filter { (0..<16).contains($0) }.max() ?? -1
        let controls: [String?] = (0...max(last, 0)).map { index in params.first { $0.index == index }?.name }
        return FormulaReference(kind: effectKind, id: id, name: name, sourceHash: sourceHash,
                                controls: last < 0 ? nil : controls)
    }

    // MARK: Derived

    /// SHA-256 of `functionStem | metalSource`. Used as the pipeline-cache key prefix
    /// and as the on-disk metallib filename.
    var sourceHash: String {
        sourceHashCache.value.withLock { cached in
            if let cached { return cached }
            let hash = computeSourceHash()
            cached = hash
            return hash
        }
    }

    private func computeSourceHash() -> String {
        var hasher = SHA256()
        hasher.update(data: Data(functionStem.utf8))
        hasher.update(data: Data("|".utf8))
        hasher.update(data: Data(metalSource.utf8))
        if let shaderContract {
            let modules = FormulaSourceModule.resolve(shaderContract.dependencies).map(\.rawValue).joined(separator: ",")
            hasher.update(data: Data("|abi:\(shaderContract.version)|modules:\(modules)".utf8))
        }
        let hexDigits = Array("0123456789abcdef".utf8)
        var hex = [UInt8]()
        hex.reserveCapacity(SHA256.byteCount * 2)
        for byte in hasher.finalize() {
            hex.append(hexDigits[Int(byte >> 4)])
            hex.append(hexDigits[Int(byte & 0x0f)])
        }
        return String(decoding: hex, as: UTF8.self)
    }

    /// The line that marks a custom fractal as a primitive (see `isUserPrimitive`).
    static let primitivePragma = "// @primitive"

    /// A primitive written in Metal Studio: one distance to a solid,
    /// evaluated once after the transform stack, with no iteration loop. It
    /// is listed with the Primitives rather than the formulas, and the shader
    /// treats it like the built-in seeds. The marker is a line of the source,
    /// so it travels with the file and is part of `sourceHash`.
    var isUserPrimitive: Bool {
        effectKind == .fractal
            && metalSource.split(separator: "\n", omittingEmptySubsequences: true).contains {
                $0.trimmingCharacters(in: .whitespaces) == Self.primitivePragma
            }
    }

    /// First 12 hex chars of `sourceHash` — used in cache keys for readability.
    var shortHash: String {
        let h = sourceHash
        return String(h.prefix(12))
    }

    /// Built-in construction primitives are shipped as embedded formulas so a
    /// scene remains self-contained, but unlike imported `.threshfx` files they
    /// are trusted app content, drawn by the precompiled primitive shader.
    /// Trust is granted by source hash, never by id alone: the payload must be
    /// byte-identical to the formula this build generates or to a revision an
    /// earlier build shipped (`historicalBundledSourceHashes`). The historical
    /// set is what keeps saved scenes and the auto-saved last session restoring
    /// as primitives across payload edits — without it, editing a primitive's
    /// Metal source demotes every previously saved scene embedding it to the
    /// runtime-compiled `.custom` path. Accepting a
    /// historical payload is safe: recognition always routes rendering to the
    /// precompiled `.constructionPrimitive` type, so the embedded source of a
    /// trusted primitive is never runtime-compiled.
    var bundledConstructionPrimitiveKind: FractalPrimitiveKind? {
        let prefix = "com.puppypower.threshold.primitive."
        guard id.hasPrefix(prefix),
              let kind = FractalPrimitiveKind(rawValue: String(id.dropFirst(prefix.count))),
              self == kind.formula
                || FractalPrimitiveKind.historicalBundledSourceHashes[kind]?
                    .contains(sourceHash) == true
        else { return nil }
        return kind
    }

    var isBundledConstructionPrimitive: Bool {
        bundledConstructionPrimitiveKind != nil
    }

    // MARK: Codable

    enum CodingKeys: String, CodingKey {
        case schemaVersion
        case kind
        case id
        case name
        case category
        case author
        case formulaDescription = "description"
        case functionStem
        case metalSource
        case shaderContract
        case params
        case presets
        case defaultIterations
        case defaultColorIterations
        case supportedEffectTagsRaw = "supportedEffectTags"
        /// Reference form only: the version the scene was saved against and
        /// its control names. A payload with source never writes these.
        case sourceHash
        case controls
    }

    /// A payload with no `metalSource` is a reference; anything else is the
    /// full formula, coded exactly as before references existed.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try c.decodeIfPresent(EffectKind.self, forKey: .kind)
        let id = try c.decode(String.self, forKey: .id)
        let name = try c.decode(String.self, forKey: .name)
        guard let source = try c.decodeIfPresent(String.self, forKey: .metalSource) else {
            self.init(reference: FormulaReference(
                kind: kind ?? .fractal, id: id, name: name,
                sourceHash: try c.decodeIfPresent(String.self, forKey: .sourceHash),
                controls: try c.decodeIfPresent([String?].self, forKey: .controls)))
            return
        }
        self.init(
            schemaVersion: try c.decode(Int.self, forKey: .schemaVersion),
            kind: kind, id: id, name: name,
            category: try c.decodeIfPresent(String.self, forKey: .category),
            author: try c.decodeIfPresent(String.self, forKey: .author),
            formulaDescription: try c.decodeIfPresent(String.self, forKey: .formulaDescription),
            functionStem: try c.decode(String.self, forKey: .functionStem),
            metalSource: source,
            params: try c.decode([FormulaParamDescriptor].self, forKey: .params),
            defaultIterations: try c.decodeIfPresent(Int.self, forKey: .defaultIterations),
            defaultColorIterations: try c.decodeIfPresent(Int.self, forKey: .defaultColorIterations),
            supportedEffectTagsRaw: try c.decodeIfPresent([String].self, forKey: .supportedEffectTagsRaw),
            shaderContract: try c.decodeIfPresent(FormulaShaderContract.self, forKey: .shaderContract),
            presets: try c.decodeIfPresent([EffectPreset].self, forKey: .presets))
        // The reserved stand-in id never names real content.
        if isStandIn { throw ValidationError.unresolvedReference(name) }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        if isUnresolved {
            // A stand-in without the reference it stands for has nothing
            // true to write; failing here keeps it out of every file.
            guard let reference else { throw ValidationError.unresolvedReference(name) }
            try c.encode(reference.kind, forKey: .kind)
            try c.encode(reference.id, forKey: .id)
            try c.encode(reference.name, forKey: .name)
            try c.encodeIfPresent(reference.sourceHash, forKey: .sourceHash)
            try c.encodeIfPresent(reference.controls, forKey: .controls)
            return
        }
        try c.encode(schemaVersion, forKey: .schemaVersion)
        try c.encodeIfPresent(kind, forKey: .kind)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encodeIfPresent(category, forKey: .category)
        try c.encodeIfPresent(author, forKey: .author)
        try c.encodeIfPresent(formulaDescription, forKey: .formulaDescription)
        try c.encode(functionStem, forKey: .functionStem)
        try c.encode(metalSource, forKey: .metalSource)
        try c.encodeIfPresent(shaderContract, forKey: .shaderContract)
        try c.encode(params, forKey: .params)
        try c.encodeIfPresent(presets, forKey: .presets)
        try c.encodeIfPresent(defaultIterations, forKey: .defaultIterations)
        try c.encodeIfPresent(defaultColorIterations, forKey: .defaultColorIterations)
        try c.encodeIfPresent(supportedEffectTagsRaw, forKey: .supportedEffectTagsRaw)
    }

    /// A bare reference, as a managed scene stores it.
    init(reference: FormulaReference) {
        self.init(schemaVersion: Self.currentSchemaVersion, kind: reference.kind, id: reference.id,
                  name: reference.name, functionStem: "", metalSource: "", params: [])
        self.reference = reference
    }

    init(
        schemaVersion: Int = 1,
        kind: EffectKind? = nil,
        id: String,
        name: String,
        category: String? = nil,
        author: String? = nil,
        formulaDescription: String? = nil,
        functionStem: String,
        metalSource: String,
        params: [FormulaParamDescriptor],
        defaultIterations: Int? = nil,
        defaultColorIterations: Int? = nil,
        supportedEffectTagsRaw: [String]? = nil,
        shaderContract: FormulaShaderContract? = nil,
        presets: [EffectPreset]? = nil
    ) {
        self.schemaVersion = schemaVersion
        self.kind = kind
        self.id = id
        self.name = name
        self.category = category
        self.author = author
        self.formulaDescription = formulaDescription
        self.functionStem = functionStem
        self.metalSource = metalSource
        self.shaderContract = shaderContract
        self.params = params
        self.defaultIterations = defaultIterations
        self.defaultColorIterations = defaultColorIterations
        self.supportedEffectTagsRaw = supportedEffectTagsRaw
        self.presets = presets
    }
}

// MARK: - Stand-ins for what a scene names but this device lacks

extension EmbeddedFormula {
    /// Reserved: never a real formula's id. A value with this id is refused
    /// by the library, the catalog, the editor and `.threshfx` export, and is
    /// written to a scene only as the reference it stands for.
    static let standInID = "threshold.standin.missing"

    /// Plain source for the slot a missing formula leaves, so the scene still
    /// opens: a unit sphere for a distance estimator, no warp for a space
    /// warp, the image unchanged for a filter. Surface effects and
    /// atmospheres need none: their slot can be empty (`SurfaceEffectConfig`
    /// keeps the reference beside it). It declares no controls, so the
    /// scene's sixteen values pass through a session untouched.
    static func standIn(for reference: FormulaReference) -> EmbeddedFormula? {
        let stem = "MissingStandIn"
        let source: String
        switch reference.kind {
        case .fractal:
            source = """
            FORCE_INLINE float DE_\(stem)(float3 pos, FormulaParams fp, float3x3 rot,
                                          int iterations, int colorIterations,
                                          thread OrbitData& orbit) {
                (void)iterations; (void)colorIterations;
                orbit.trap = dot(pos, pos);
                orbit.trapIteration = 0;
                orbit.trapPosition = pos;
                orbit.finalP = pos;
                orbit.iterationsUsed = 1;
                return length(pos) - 1.0f;
            }

            FORCE_INLINE float DE_\(stem)_Dist(float3 pos, FormulaParams fp,
                                               float3x3 rot, int iterations) {
                (void)iterations;
                return length(pos) - 1.0f;
            }
            """
        case .spaceWarp:
            source = """
            FORCE_INLINE float3 customSpaceWarp(float3 p, float strength, float param1, float param2, float param3) {
                return p;
            }
            FORCE_INLINE float customSpaceWarpDEScale(float3 p, float strength, float param1, float param2, float param3) {
                return 1.0f;
            }
            """
        case .filter:
            source = """
            float3 Filter_\(stem)(FilterInput input, FormulaParams fp) {
                return input.color;
            }
            """
        case .surface, .atmosphere:
            return nil
        }
        var formula = EmbeddedFormula(schemaVersion: currentSchemaVersion, kind: reference.kind, id: standInID,
                                      name: reference.name, functionStem: stem, metalSource: source, params: [])
        formula.reference = reference
        return formula
    }
}

// MARK: - Built-in Studio drafts

extension EmbeddedFormula {
    private static let builtInTypesByCode: [String: FractalModelType] = Dictionary(
        FractalModelType.allCases.compactMap { type in
            studioDraft(for: type, parameterValues: FormulaParams(), mandelboxScale: 2).map { ($0.codeFingerprint, type) }
        }, uniquingKeysWith: { first, _ in first })

    /// The formula compiled into the app that this is an unchanged copy of.
    var builtInType: FractalModelType? {
        effectKind == .fractal && !isUnresolved ? Self.builtInTypesByCode[codeFingerprint] : nil
    }

    /// Makes an editable Studio copy of a built-in distance estimator. The
    /// source contract declares its dependencies, so the standard headers keep
    /// their original entry points and helpers in both compilation paths.
    static func studioDraft(
        for type: FractalModelType,
        parameterValues: FormulaParams,
        mandelboxScale: Float
    ) -> EmbeddedFormula? {
        guard type != .custom,
              type != .constructionPrimitive,
              let descriptor = FormulaCatalog.shared.descriptor(for: type)
        else { return nil }

        let source: String
        let originalStem: String
        let studioStem: String

        switch type {
        case .mandelbox:
            originalStem = "Mandelbox"
            studioStem = "Mandelbox"
            source = EmbeddedMetalSources.mandelboxH
        case .mandelbulb:
            originalStem = "Mandelbulb"
            studioStem = "Mandelbulb"
            source = EmbeddedMetalSources.mandelbulbH
        case .menger:
            originalStem = "Menger"
            studioStem = "Menger"
            source = EmbeddedMetalSources.mengerH
        case .quaternionJulia:
            originalStem = "QuaternionJulia"
            studioStem = "QuaternionJulia"
            source = EmbeddedMetalSources.quaternionJuliaH
        case .octahedron:
            originalStem = "Octahedron"
            studioStem = "Octahedron"
            source = EmbeddedMetalSources.octahedronH
        case .mengerSphere:
            originalStem = "MengerSphere"
            studioStem = "MengerSphere"
            source = EmbeddedMetalSources.mengerSphereH
        case .theliPseudoKleinian:
            originalStem = "TheliPseudoKleinian"
            studioStem = "TheliPseudoKleinian"
            source = EmbeddedMetalSources.theliPseudoKleinianH
        case .kleinian:
            originalStem = "Kleinian"
            studioStem = "Kleinian"
            source = EmbeddedMetalSources.kleinianH
        case .constructionPrimitive, .custom:
            return nil
        }

        let editableSource = stripOuterHeaderGuard(source, stem: originalStem)

        var params = descriptor.params.map { param in
            FormulaParamDescriptor(
                index: param.index,
                name: param.name,
                default: FormulaCatalog.getParam(parameterValues, index: param.index),
                min: param.min,
                max: param.max,
                step: param.step,
                isBool: param.isBool,
                isHidden: param.isHidden,
                tripletGroup: param.tripletGroup,
                rangeGroup: param.rangeGroup,
                rangeRole: param.rangeRole,
                choices: param.choices
            )
        }
        if type == .mandelbox {
            params.append(FormulaParamDescriptor(
                index: 3, name: ControlCatalog.fractalScale.name, default: mandelboxScale,
                min: ControlCatalog.fractalScale.range.lowerBound, max: ControlCatalog.fractalScale.range.upperBound, step: 0.01
            ))
        }

        return EmbeddedFormula(
            schemaVersion: Self.currentSchemaVersion,
            id: "studio.builtin.\(descriptor.id).\(UUID().uuidString.lowercased())",
            name: descriptor.name,
            category: descriptor.category,
            author: descriptor.author,
            formulaDescription: type.summary,
            functionStem: studioStem,
            metalSource: editableSource,
            params: params,
            supportedEffectTagsRaw: type.descriptor.supportedEffectTags.map(\.rawValue).sorted(),
            shaderContract: FormulaShaderContract(version: type == .mandelbox ? 2 : 1, dependencies: [],
                                                   polarRotation: type.descriptor.polarRotation,
                                                   marchProfile: type.deMarchProfile,
                                                   geometryBindings: type == .mandelbox ? .init(minDistance: 0, foldingLimit: 1, sphereRadius: 2, fractalScale: 3) : nil)
        )
    }

    private static func stripOuterHeaderGuard(_ source: String, stem: String) -> String {
        let guardName = "DE_\(stem)_h"
        return source
            .split(separator: "\n", omittingEmptySubsequences: false)
            .filter { line in
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                return trimmed != "#ifndef \(guardName)"
                    && trimmed != "#define \(guardName)"
                    && trimmed != "#endif /* \(guardName) */"
            }
            .joined(separator: "\n")
    }

}

// MARK: - Bundled construction primitives

/// Analytic SDFs selected and sized in the dedicated Primitives workspace, then
/// optionally used as seed geometry for the Transformations editor.
/// They deliberately use the same EmbeddedFormula contract as imported `.threshfx`
/// content, so saving a scene embeds the selected primitive and its attribution.
/// Current builds render these through the precompiled construction-primitive
/// type; the source payload keeps the scene portable to builds that only know
/// the runtime custom-formula contract.
enum FractalPrimitiveKind: String, CaseIterable, Identifiable {
    case sphere
    case box
    case torus
    case octahedron
    case capsule
    case cylinder
    case cone
    case hexagonalPrism
    case pyramid
    case tetrahedron
    case icosahedron
    case dodecahedron
    case boxFrame
    case infiniteCross
    case slab
    case ellipsoid
    case superquadric
    case link
    case gyroid
    case schwarzP
    case cuboctahedron
    case rhombicDodecahedron
    case stellatedOctahedron
    case mandelboxSeed
    /// Root for repeated Mandelbulb Step transforms: the escape potential
    /// 0.5·r·ln(r / R), which those steps' derivative turns into the
    /// Mandelbulb distance estimate. On its own it draws a ball of radius R.
    case mandelbulbSeed

    var id: String { rawValue }

    /// Selector values are persisted in FormulaParams, so existing values must
    /// never be renumbered when the library grows.
    var selector: Int {
        switch self {
        case .sphere: return 0
        case .box: return 1
        case .torus: return 2
        case .octahedron: return 3
        case .mandelboxSeed: return 4
        case .capsule: return 5
        case .cylinder: return 6
        case .cone: return 7
        case .hexagonalPrism: return 8
        case .pyramid: return 9
        case .tetrahedron: return 10
        case .icosahedron: return 11
        case .dodecahedron: return 12
        case .mandelbulbSeed: return 13
        case .boxFrame: return 14
        case .infiniteCross: return 15
        case .slab: return 16
        case .ellipsoid: return 17
        case .superquadric: return 18
        case .link: return 19
        case .gyroid: return 20
        case .schwarzP: return 21
        case .cuboctahedron: return 22
        case .rhombicDodecahedron: return 23
        case .stellatedOctahedron: return 24
        }
    }

    init?(selector: Int) {
        guard let match = Self.allCases.first(where: { $0.selector == selector }) else {
            return nil
        }
        self = match
    }

    /// Selector slot 0 reaches the UI as a raw, unclamped Float — preset decode
    /// applies `formulaParamValues` verbatim — and Swift's `Int(Float)` traps on
    /// NaN or magnitudes beyond `Int`'s range. This is the Swift-side twin of
    /// the shader's `clamp(int(round(fp.params[0])), 0, 24)` guard, except it
    /// rejects instead of clamping so a corrupt selector reads as "no primitive
    /// selected" rather than snapping to an arbitrary shape.
    init?(rawSelector: Float) {
        let rounded = rawSelector.rounded()
        guard rounded.isFinite,
              rounded >= 0,
              rounded <= Float(Self.allCases.count - 1) else { return nil }
        self.init(selector: Int(rounded))
    }

    /// Source hashes of payload revisions that EARLIER builds embedded in saved
    /// scenes and the auto-saved last session. `bundledConstructionPrimitiveKind`
    /// accepts these alongside the current payload so old files keep restoring
    /// as trusted primitives after `formula`'s Metal source evolves.
    /// RULE: when changing an existing primitive's helper (or the shared
    /// `metalSource` template), append the outgoing `sourceHash` for every
    /// affected kind — the pinned-hash test in EmbeddedFormulaCompileTests
    /// fails until this ledger is updated.
    static let historicalBundledSourceHashes: [FractalPrimitiveKind: Set<String>] = [
        // Box before the roundness clamp gained its `size` upper bound
        // (`max(fp.params[1], 0.0f)` → `min(max(fp.params[1], 0.0f), size)`).
        .box: ["ed1daccfbc870c8fa6915210fae8614eabd012624e2059651bc0350022105b8e"],
        // Pyramid before its field became the largest of its five plane
        // distances: the earlier one changed sign at the base without
        // passing through zero.
        .pyramid: ["40d5e3f2823cd203c4704418ad963acb67544815686a672a31b073d2dbeb6333"],
        // Icosahedron before its golden faces looked along (0, 1, phi^2): the
        // earlier (0, 1, phi) drew a dodecahedron with cut corners.
        .icosahedron: ["6d717a8406d75a0fd33f8be082277495f3e93cb513aa591f5ddb886464777b53"]
    ]

    static var analyticCases: [Self] {
        allCases.filter { $0 != .mandelboxSeed }
    }

    /// How the Primitives section groups the seeds.
    enum Family: String, CaseIterable, Identifiable {
        case solids, polyhedra, lattices, recurrenceSeeds

        var id: String { rawValue }

        var title: String {
            switch self {
            case .solids: return String(localized: "Solids")
            case .polyhedra: return String(localized: "Polyhedra")
            case .lattices: return String(localized: "Frames & Lattices")
            case .recurrenceSeeds: return String(localized: "Recurrence Seeds")
            }
        }

        var subtitle: String {
            switch self {
            case .solids: return String(localized: "Rounded and curved shapes.")
            case .polyhedra: return String(localized: "Flat faces, straight edges.")
            case .lattices: return String(localized: "Open or endless. Endless ones need Bounding.")
            case .recurrenceSeeds: return String(localized: "Starting points for a repeated fractal step, such as Mandelbulb Step.")
            }
        }

        var members: [FractalPrimitiveKind] {
            FractalPrimitiveKind.analyticCases.filter { $0.family == self }
        }
    }

    var family: Family {
        switch self {
        case .sphere, .box, .torus, .capsule, .cylinder, .cone, .hexagonalPrism,
             .ellipsoid, .superquadric, .link:
            return .solids
        case .octahedron, .pyramid, .tetrahedron, .icosahedron, .dodecahedron,
             .cuboctahedron, .rhombicDodecahedron, .stellatedOctahedron:
            return .polyhedra
        case .boxFrame, .infiniteCross, .slab, .gyroid, .schwarzP:
            return .lattices
        case .mandelboxSeed, .mandelbulbSeed:
            return .recurrenceSeeds
        }
    }

    var name: String {
        switch self {
        case .sphere: return "Sphere"
        case .box: return "Box"
        case .torus: return "Torus"
        case .octahedron: return "Octahedron"
        case .capsule: return "Capsule"
        case .cylinder: return "Cylinder"
        case .cone: return "Cone"
        case .hexagonalPrism: return "Hex Prism"
        case .pyramid: return "Pyramid"
        case .tetrahedron: return "Tetrahedron"
        case .icosahedron: return "Icosahedron"
        case .dodecahedron: return "Dodecahedron"
        case .mandelboxSeed: return "Mandelbox Seed"
        case .mandelbulbSeed: return "Bulb Seed"
        case .boxFrame: return "Box Frame"
        case .infiniteCross: return "Infinite Cross"
        case .slab: return "Slab"
        case .ellipsoid: return "Ellipsoid"
        case .superquadric: return "Superquadric"
        case .link: return "Chain Link"
        case .gyroid: return "Gyroid"
        case .schwarzP: return "Schwarz P"
        case .cuboctahedron: return "Cuboctahedron"
        case .rhombicDodecahedron: return "Rhombic Dodecahedron"
        case .stellatedOctahedron: return "Stella Octangula"
        }
    }

    var icon: String {
        switch self {
        case .sphere, .mandelboxSeed: return "circle.fill"
        case .box: return "cube.fill"
        case .torus: return "circle.dashed"
        case .octahedron: return "diamond.fill"
        case .capsule: return "capsule.fill"
        case .cylinder: return "cylinder.fill"
        case .cone: return "triangle.fill"
        case .hexagonalPrism: return "hexagon.fill"
        case .pyramid: return "triangle.fill"
        case .tetrahedron: return "triangle.fill"
        case .icosahedron: return "hexagon.fill"
        case .dodecahedron: return "pentagon.fill"
        case .mandelbulbSeed: return "smallcircle.filled.circle"
        case .boxFrame: return "cube"
        case .infiniteCross: return "plus"
        case .slab: return "rectangle.fill"
        case .ellipsoid: return "oval.fill"
        case .superquadric: return "app.fill"
        case .link: return "link"
        case .gyroid: return "water.waves"
        case .schwarzP: return "circle.grid.cross.fill"
        case .cuboctahedron: return "octagon.fill"
        case .rhombicDodecahedron: return "rhombus.fill"
        case .stellatedOctahedron: return "star.fill"
        }
    }

    var summary: String {
        switch self {
        case .sphere: return String(localized: "A smooth radial solid with one radius.")
        case .box: return String(localized: "A cube with 6 square faces at zero roundness.")
        case .torus: return String(localized: "A ring with independent major and tube radii.")
        case .octahedron: return String(localized: "8 triangles, 4 at each vertex. The 3D cross-polytope.")
        case .capsule: return String(localized: "A line segment swept by a sphere.")
        case .cylinder: return String(localized: "A flat-capped round column.")
        case .cone: return String(localized: "A centered, flat-based pointed solid.")
        case .hexagonalPrism: return String(localized: "2 hexagons joined by 6 rectangles.")
        case .pyramid: return String(localized: "4 triangles and a square base.")
        case .tetrahedron: return String(localized: "4 triangles, 3 at each vertex.")
        case .icosahedron: return String(localized: "20 triangles, 5 at each vertex.")
        case .dodecahedron: return String(localized: "12 pentagons, 3 at each vertex.")
        case .mandelboxSeed: return String(localized: "The terminal sphere used by the Mandelbox construction recipe.")
        case .mandelbulbSeed: return String(localized: "The root for repeated Mandelbulb Step transforms. Alone it is a ball.")
        case .boxFrame: return String(localized: "Only the 12 edges of a box.")
        case .infiniteCross: return String(localized: "Three endless square bars, the Menger hole.")
        case .slab: return String(localized: "An endless flat layer. Pair with Bounding.")
        case .ellipsoid: return String(localized: "A sphere stretched or squashed in height.")
        case .superquadric: return String(localized: "Exponent 1 is an octahedron, 2 a sphere, 8 a cube.")
        case .link: return String(localized: "One link of a chain.")
        case .gyroid: return String(localized: "An endless curved lattice. Pair with Bounding.")
        case .schwarzP: return String(localized: "An endless lattice of tubes. Pair with Bounding.")
        case .cuboctahedron: return String(localized: "8 triangles and 6 squares.")
        case .rhombicDodecahedron: return String(localized: "12 rhombi. Copies fill space with no gaps.")
        case .stellatedOctahedron: return String(localized: "Two tetrahedra through each other: a star.")
        }
    }

    struct Dimension: Identifiable {
        let index: Int
        let name: String
        let icon: String
        let range: ClosedRange<Float>

        var id: Int { index }
    }

    /// Hollow reads slot 3 as a switch and slot 4 as the shell's thickness
    /// (primitiveShellHalf in FractalFormulas.h). Zero in scenes saved before it.
    static let hollowIndex = 3
    static let shellThicknessIndex = 4
    static let shellThicknessRange: ClosedRange<Float> = 0...1
    static let defaultShellThickness: Float = 0.02

    /// The Bulb Seed's value is an escape potential, with no wall to draw.
    var canBeHollow: Bool { self != .mandelbulbSeed }

    /// Shape-specific labels for the statically compiled parameter slots.
    var dimensions: [Dimension] {
        switch self {
        case .sphere:
            return [Dimension(index: 1, name: "Radius", icon: "circle", range: 0.05...30)]
        case .box:
            return [
                Dimension(index: 1, name: "Half Size", icon: "arrow.left.and.right", range: 0.05...30),
                Dimension(index: 2, name: "Roundness", icon: "square", range: 0...2)
            ]
        case .torus:
            return [
                Dimension(index: 1, name: "Major Radius", icon: "circle.dashed", range: 0.05...6),
                Dimension(index: 2, name: "Tube Radius", icon: "circle", range: 0.02...2)
            ]
        case .octahedron:
            return [Dimension(index: 1, name: "Radius", icon: "diamond", range: 0.05...30)]
        case .capsule:
            return [
                Dimension(index: 1, name: "Half Length", icon: "arrow.up.and.down", range: 0.05...6),
                Dimension(index: 2, name: "Radius", icon: "circle", range: 0.02...2)
            ]
        case .cylinder:
            return [
                Dimension(index: 1, name: "Half Height", icon: "arrow.up.and.down", range: 0.05...6),
                Dimension(index: 2, name: "Radius", icon: "circle", range: 0.02...2)
            ]
        case .cone:
            return [
                Dimension(index: 1, name: "Half Height", icon: "arrow.up.and.down", range: 0.05...6),
                Dimension(index: 2, name: "Base Radius", icon: "arrow.left.and.right", range: 0.02...2)
            ]
        case .hexagonalPrism:
            return [
                Dimension(index: 1, name: "Half Height", icon: "arrow.up.and.down", range: 0.05...6),
                Dimension(index: 2, name: "Radius", icon: "hexagon", range: 0.02...2)
            ]
        case .pyramid:
            return [
                Dimension(index: 1, name: "Height", icon: "arrow.up.and.down", range: 0.05...6),
                Dimension(index: 2, name: "Base Half Width", icon: "arrow.left.and.right", range: 0.02...2)
            ]
        case .tetrahedron, .icosahedron, .dodecahedron:
            return [Dimension(index: 1, name: "Radius", icon: icon, range: 0.05...30)]
        case .mandelboxSeed:
            return [Dimension(index: 1, name: "Terminal Radius", icon: "circle", range: 0.05...6)]
        case .mandelbulbSeed:
            return [Dimension(index: 1, name: "Threshold Radius", icon: "circle", range: 0.5...2)]
        case .boxFrame:
            return [
                Dimension(index: 1, name: "Half Size", icon: "arrow.left.and.right", range: 0.05...30.0),
                Dimension(index: 2, name: "Edge Width", icon: "square.dashed", range: 0.01...1.0)
            ]
        case .infiniteCross:
            return [Dimension(index: 1, name: "Arm Half Width", icon: "arrow.left.and.right", range: 0.02...6.0)]
        case .slab:
            return [Dimension(index: 1, name: "Half Thickness", icon: "arrow.up.and.down", range: 0.01...6.0)]
        case .ellipsoid:
            return [
                Dimension(index: 1, name: "Width Radius", icon: "arrow.left.and.right", range: 0.05...6.0),
                Dimension(index: 2, name: "Height Radius", icon: "arrow.up.and.down", range: 0.05...6.0)
            ]
        case .superquadric:
            return [
                Dimension(index: 1, name: "Size", icon: "arrow.left.and.right", range: 0.05...30.0),
                Dimension(index: 2, name: "Exponent", icon: "slider.horizontal.3", range: 1.0...8.0)
            ]
        case .link:
            return [
                Dimension(index: 1, name: "Ring Radius", icon: "circle", range: 0.05...6.0),
                Dimension(index: 2, name: "Thickness", icon: "circle.fill", range: 0.02...2.0)
            ]
        case .gyroid:
            return [
                Dimension(index: 1, name: "Cell Size", icon: "square.grid.3x3", range: 0.1...10.0),
                Dimension(index: 2, name: "Wall Thickness", icon: "square", range: 0.01...2.0)
            ]
        case .schwarzP:
            return [
                Dimension(index: 1, name: "Cell Size", icon: "square.grid.3x3", range: 0.1...10.0),
                Dimension(index: 2, name: "Wall Thickness", icon: "square", range: 0.01...2.0)
            ]
        case .cuboctahedron:
            return [Dimension(index: 1, name: "Radius", icon: "octagon", range: 0.05...30.0)]
        case .rhombicDodecahedron:
            return [Dimension(index: 1, name: "Radius", icon: "rhombus", range: 0.05...30.0)]
        case .stellatedOctahedron:
            return [Dimension(index: 1, name: "Radius", icon: "star", range: 0.05...30.0)]
        }
    }

    /// Parameters consumed by the statically compiled construction-primitive
    /// shader. Keeping this separate from the portable embedded formula lets
    /// iPad render trusted primitives without runtime-compiling all Shaders.metal.
    var bundledFormulaParams: FormulaParams {
        var fp = FractalTypeDescriptor.baseFormulaParams()
        switch self {
        case .sphere:
            fp.params.0 = 0; fp.params.1 = 1.0; fp.params.2 = 0.0
        case .box:
            fp.params.0 = 1; fp.params.1 = 1.0; fp.params.2 = 0.0
        case .torus:
            fp.params.0 = 2; fp.params.1 = 1.0; fp.params.2 = 0.25
        case .octahedron:
            fp.params.0 = 3; fp.params.1 = 1.0; fp.params.2 = 0.0
        case .capsule:
            fp.params.0 = 5; fp.params.1 = 1.0; fp.params.2 = 0.35
        case .cylinder:
            fp.params.0 = 6; fp.params.1 = 1.0; fp.params.2 = 0.75
        case .cone:
            fp.params.0 = 7; fp.params.1 = 1.0; fp.params.2 = 0.85
        case .hexagonalPrism:
            fp.params.0 = 8; fp.params.1 = 1.0; fp.params.2 = 0.85
        case .pyramid:
            fp.params.0 = 9; fp.params.1 = 1.6; fp.params.2 = 0.9
        case .tetrahedron:
            fp.params.0 = 10; fp.params.1 = 1.0; fp.params.2 = 0.0
        case .icosahedron:
            fp.params.0 = 11; fp.params.1 = 1.0; fp.params.2 = 0.0
        case .dodecahedron:
            fp.params.0 = 12; fp.params.1 = 1.0; fp.params.2 = 0.0
        case .mandelboxSeed:
            fp.params.0 = 4; fp.params.1 = 2.5; fp.params.2 = 0.0
        case .mandelbulbSeed:
            fp.params.0 = 13; fp.params.1 = 1.0; fp.params.2 = 0.0
        case .boxFrame:
            fp.params.0 = 14; fp.params.1 = 1.0; fp.params.2 = 0.1
        case .infiniteCross:
            fp.params.0 = 15; fp.params.1 = 0.33; fp.params.2 = 0.0
        case .slab:
            fp.params.0 = 16; fp.params.1 = 0.25; fp.params.2 = 0.0
        case .ellipsoid:
            fp.params.0 = 17; fp.params.1 = 1.0; fp.params.2 = 0.6
        case .superquadric:
            fp.params.0 = 18; fp.params.1 = 1.0; fp.params.2 = 4.0
        case .link:
            fp.params.0 = 19; fp.params.1 = 0.6; fp.params.2 = 0.18
        case .gyroid:
            fp.params.0 = 20; fp.params.1 = 2.0; fp.params.2 = 0.08
        case .schwarzP:
            fp.params.0 = 21; fp.params.1 = 2.0; fp.params.2 = 0.08
        case .cuboctahedron:
            fp.params.0 = 22; fp.params.1 = 1.0; fp.params.2 = 0.0
        case .rhombicDodecahedron:
            fp.params.0 = 23; fp.params.1 = 1.0; fp.params.2 = 0.0
        case .stellatedOctahedron:
            fp.params.0 = 24; fp.params.1 = 1.0; fp.params.2 = 0.0
        }
        FormulaCatalog.normalizeRotationFlags(&fp)
        return fp
    }

    var formula: EmbeddedFormula {
        let stem: String
        let description: String
        let params: [FormulaParamDescriptor]
        let helper: String

        switch self {
        case .sphere:
            stem = "PrimitiveSphere"
            description = "Analytic sphere seed for building forms with the transformation stack."
            params = [Self.param(0, "Radius", 1.0, 0.05, 30.0, 0.05)]
            helper = """
            FORCE_INLINE float primitiveDistance(float3 p, FormulaParams fp) {
                return length(p) - max(fp.params[0], 0.001f);
            }
            """
        case .box:
            stem = "PrimitiveBox"
            description = "Analytic rounded-box seed for building forms with the transformation stack."
            params = [
                Self.param(0, "Half Size", 1.0, 0.05, 30.0, 0.05),
                Self.param(1, "Roundness", 0.0, 0.0, 2.0, 0.01)
            ]
            helper = """
            FORCE_INLINE float primitiveDistance(float3 p, FormulaParams fp) {
                float size = max(fp.params[0], 0.001f);
                float roundness = min(max(fp.params[1], 0.0f), size);
                float3 q = abs(p) - float3(size - roundness);
                return length(max(q, 0.0f)) + min(max(q.x, max(q.y, q.z)), 0.0f) - roundness;
            }
            """
        case .torus:
            stem = "PrimitiveTorus"
            description = "Analytic torus seed for building forms with the transformation stack."
            params = [
                Self.param(0, "Major Radius", 1.0, 0.05, 6.0, 0.05),
                Self.param(1, "Tube Radius", 0.25, 0.02, 2.0, 0.02)
            ]
            helper = """
            FORCE_INLINE float primitiveDistance(float3 p, FormulaParams fp) {
                float2 q = float2(length(p.xz) - max(fp.params[0], 0.001f), p.y);
                return length(q) - max(fp.params[1], 0.001f);
            }
            """
        case .octahedron:
            stem = "PrimitiveOctahedron"
            description = "Analytic octahedron seed for building forms with the transformation stack."
            params = [Self.param(0, "Radius", 1.0, 0.05, 30.0, 0.05)]
            helper = """
            FORCE_INLINE float primitiveDistance(float3 p, FormulaParams fp) {
                return (abs(p.x) + abs(p.y) + abs(p.z) - max(fp.params[0], 0.001f)) * 0.57735026919f;
            }
            """
        case .capsule:
            stem = "PrimitiveCapsule"
            description = "Analytic vertical capsule seed for building forms with the transformation stack."
            params = [
                Self.param(0, "Half Length", 1.0, 0.05, 6.0, 0.05),
                Self.param(1, "Radius", 0.35, 0.02, 2.0, 0.02)
            ]
            helper = """
            FORCE_INLINE float primitiveDistance(float3 p, FormulaParams fp) {
                float halfLength = max(fp.params[0], 0.001f);
                p.y -= clamp(p.y, -halfLength, halfLength);
                return length(p) - max(fp.params[1], 0.001f);
            }
            """
        case .cylinder:
            stem = "PrimitiveCylinder"
            description = "Analytic capped-cylinder seed for building forms with the transformation stack."
            params = [
                Self.param(0, "Half Height", 1.0, 0.05, 6.0, 0.05),
                Self.param(1, "Radius", 0.75, 0.02, 2.0, 0.02)
            ]
            helper = """
            FORCE_INLINE float primitiveDistance(float3 p, FormulaParams fp) {
                float2 d = abs(float2(length(p.xz), p.y))
                         - float2(max(fp.params[1], 0.001f), max(fp.params[0], 0.001f));
                return min(max(d.x, d.y), 0.0f) + length(max(d, 0.0f));
            }
            """
        case .cone:
            stem = "PrimitiveCone"
            description = "Analytic centered capped-cone seed for building forms with the transformation stack."
            params = [
                Self.param(0, "Half Height", 1.0, 0.05, 6.0, 0.05),
                Self.param(1, "Base Radius", 0.85, 0.02, 2.0, 0.02)
            ]
            helper = """
            FORCE_INLINE float primitiveDistance(float3 p, FormulaParams fp) {
                float h = max(fp.params[0], 0.001f);
                float r = max(fp.params[1], 0.001f);
                float2 q = float2(length(p.xz), p.y);
                float2 k1 = float2(0.0f, h);
                float2 k2 = float2(-r, 2.0f * h);
                float2 ca = float2(q.x - min(q.x, q.y < 0.0f ? r : 0.0f), abs(q.y) - h);
                float2 cb = q - k1 + k2 * clamp(dot(k1 - q, k2) / dot(k2, k2), 0.0f, 1.0f);
                float signValue = (cb.x < 0.0f && ca.y < 0.0f) ? -1.0f : 1.0f;
                return signValue * sqrt(min(dot(ca, ca), dot(cb, cb)));
            }
            """
        case .hexagonalPrism:
            stem = "PrimitiveHexagonalPrism"
            description = "Analytic hexagonal-prism seed for building forms with the transformation stack."
            params = [
                Self.param(0, "Half Height", 1.0, 0.05, 6.0, 0.05),
                Self.param(1, "Radius", 0.85, 0.02, 2.0, 0.02)
            ]
            helper = """
            FORCE_INLINE float primitiveDistance(float3 p, FormulaParams fp) {
                float3 q = abs(p);
                float side = max(q.x * 0.86602540378f + q.z * 0.5f, q.z)
                           - max(fp.params[1], 0.001f);
                return max(q.y - max(fp.params[0], 0.001f), side);
            }
            """
        case .pyramid:
            stem = "PrimitivePyramid"
            description = "Analytic centered square-pyramid seed for building forms with the transformation stack."
            params = [
                Self.param(0, "Height", 1.6, 0.05, 6.0, 0.05),
                Self.param(1, "Base Half Width", 0.9, 0.02, 2.0, 0.02)
            ]
            helper = """
            FORCE_INLINE float primitiveDistance(float3 p, FormulaParams fp) {
                float baseScale = 2.0f * max(fp.params[1], 0.001f);
                float h = max(fp.params[0], 0.001f) / baseScale;
                float3 x = p / baseScale;
                x.y += 0.5f * h;
                float m = max(abs(x.x), abs(x.z));
                float side = (h * (m - 0.5f) + 0.5f * x.y) / sqrt(h * h + 0.25f);
                return max(side, -x.y) * baseScale;
            }
            """
        case .tetrahedron:
            stem = "PrimitiveTetrahedron"
            description = "Analytic tetrahedral seed using the same radius convention as the Bounding system."
            params = [Self.param(0, "Radius", 1.0, 0.05, 30.0, 0.05)]
            helper = """
            FORCE_INLINE float primitiveDistance(float3 p, FormulaParams fp) {
                float radius = max(fp.params[0], 0.001f);
                float invSqrt3 = 0.5773502691896258f;
                float faceOffset = radius * invSqrt3;
                float d1 = dot(p, float3( invSqrt3,  invSqrt3,  invSqrt3));
                float d2 = dot(p, float3( invSqrt3, -invSqrt3, -invSqrt3));
                float d3 = dot(p, float3(-invSqrt3,  invSqrt3, -invSqrt3));
                float d4 = dot(p, float3(-invSqrt3, -invSqrt3,  invSqrt3));
                return max(max(d1, d2), max(d3, d4)) - faceOffset;
            }
            """
        case .icosahedron:
            stem = "PrimitiveIcosahedron"
            description = "Analytic icosahedral seed using the same radius convention as the Bounding system."
            params = [Self.param(0, "Radius", 1.0, 0.05, 30.0, 0.05)]
            helper = """
            FORCE_INLINE float primitiveDistance(float3 p, FormulaParams fp) {
                float radius = max(fp.params[0], 0.001f);
                float3 q = abs(p);
                float d1 = dot(q, float3(1.0f, 1.0f, 1.0f) * 0.5773502691896258f);
                float d2 = dot(q, float3(0.0f, 0.3568220897730899f, 0.9341723589627157f));
                float d3 = dot(q, float3(0.3568220897730899f, 0.9341723589627157f, 0.0f));
                float d4 = dot(q, float3(0.9341723589627157f, 0.0f, 0.3568220897730899f));
                return max(max(d1, d2), max(d3, d4)) - radius * 0.85065080835204f;
            }
            """
        case .dodecahedron:
            stem = "PrimitiveDodecahedron"
            description = "Analytic dodecahedral seed using the same radius convention as the Bounding system."
            params = [Self.param(0, "Radius", 1.0, 0.05, 30.0, 0.05)]
            helper = """
            FORCE_INLINE float primitiveDistance(float3 p, FormulaParams fp) {
                float radius = max(fp.params[0], 0.001f);
                float phi = 1.618033988749895f;
                float3 q = abs(p);
                float d1 = dot(q, float3(phi, 1.0f, 0.0f) * 0.5257311121191336f);
                float d2 = dot(q, float3(1.0f, 0.0f, phi) * 0.5257311121191336f);
                float d3 = dot(q, float3(0.0f, phi, 1.0f) * 0.5257311121191336f);
                return max(d1, max(d2, d3)) - radius * 0.85065080835204f;
            }
            """
        case .mandelboxSeed:
            stem = "MandelboxConstructionSeed"
            description = "The terminal sphere used by the classic Mandelbox distance estimator. Repeat Mandelbox Step transformations to build the recurrence."
            params = [Self.param(0, "Terminal Radius", 2.5, 0.05, 6.0, 0.05)]
            helper = """
            FORCE_INLINE float primitiveDistance(float3 p, FormulaParams fp) {
                return length(p) - max(fp.params[0], 0.001f);
            }
            """
        case .mandelbulbSeed:
            stem = "MandelbulbConstructionSeed"
            description = "The Mandelbulb's escape potential, 0.5·r·ln(r / R). Repeat Mandelbulb Step transformations over it to build the recurrence; their derivative turns this value into the Mandelbulb distance estimate."
            params = [Self.param(0, "Threshold Radius", 1.0, 0.5, 2.0, 0.01)]
            helper = """
            FORCE_INLINE float primitiveDistance(float3 p, FormulaParams fp) {
                float r = max(length(p), 1e-6f);
                return 0.5f * r * log(r / max(fp.params[0], 0.001f));
            }
            """
        case .boxFrame:
            stem = "PrimitiveBoxFrame"
            description = "Analytic box-frame seed: the twelve edges of a box."
            params = [
                Self.param(0, "Half Size", 1.0, 0.05, 30.0, 0.01),
                Self.param(1, "Edge Width", 0.1, 0.01, 1.0, 0.01)
            ]
            helper = """
            FORCE_INLINE float primitiveDistance(float3 p, FormulaParams fp) {
                float size = max(fp.params[0], 0.001f);
                float edge = min(fp.params[1], size);
                float3 a = abs(p) - float3(size);
                float3 q = abs(a + edge) - edge;
                float dx = length(max(float3(a.x, q.y, q.z), 0.0f)) + min(max(a.x, max(q.y, q.z)), 0.0f);
                float dy = length(max(float3(q.x, a.y, q.z), 0.0f)) + min(max(q.x, max(a.y, q.z)), 0.0f);
                float dz = length(max(float3(q.x, q.y, a.z), 0.0f)) + min(max(q.x, max(q.y, a.z)), 0.0f);
                return min(dx, min(dy, dz));
            }
            """
        case .infiniteCross:
            stem = "PrimitiveInfiniteCross"
            description = "Analytic infinite cross: three square bars along the axes, the shape a Menger sponge removes."
            params = [Self.param(0, "Arm Half Width", 0.33, 0.02, 6.0, 0.01)]
            helper = """
            FORCE_INLINE float primitiveDistance(float3 p, FormulaParams fp) {
                float w = max(fp.params[0], 0.001f);
                float3 q = abs(p) - float3(w);
                float bx = length(max(q.yz, 0.0f)) + min(max(q.y, q.z), 0.0f);
                float by = length(max(q.zx, 0.0f)) + min(max(q.z, q.x), 0.0f);
                float bz = length(max(q.xy, 0.0f)) + min(max(q.x, q.y), 0.0f);
                return min(bx, min(by, bz));
            }
            """
        case .slab:
            stem = "PrimitiveSlab"
            description = "Analytic slab: the space between two horizontal planes."
            params = [Self.param(0, "Half Thickness", 0.25, 0.01, 6.0, 0.01)]
            helper = """
            FORCE_INLINE float primitiveDistance(float3 p, FormulaParams fp) {
                return abs(p.y) - max(fp.params[0], 0.001f);
            }
            """
        case .ellipsoid:
            stem = "PrimitiveEllipsoid"
            description = "Ellipsoid seed. The distance is a lower bound, exact on the surface."
            params = [
                Self.param(0, "Width Radius", 1.0, 0.05, 6.0, 0.01),
                Self.param(1, "Height Radius", 0.6, 0.05, 6.0, 0.01)
            ]
            helper = """
            FORCE_INLINE float primitiveDistance(float3 p, FormulaParams fp) {
                float3 radii = float3(max(fp.params[0], 0.001f), max(fp.params[1], 0.001f), max(fp.params[0], 0.001f));
                // Scaling by the shortest radius keeps this a lower bound everywhere,
                // inside included, so folded interior points cannot overstep.
                return (length(p / radii) - 1.0f) * min(radii.x, radii.y);
            }
            """
        case .superquadric:
            stem = "PrimitiveSuperquadric"
            description = "Superquadric seed, |x|ⁿ + |y|ⁿ + |z|ⁿ = sizeⁿ. The distance is a lower bound."
            params = [
                Self.param(0, "Size", 1.0, 0.05, 30.0, 0.01),
                Self.param(1, "Exponent", 4.0, 1.0, 8.0, 0.01)
            ]
            helper = """
            FORCE_INLINE float primitiveDistance(float3 p, FormulaParams fp) {
                float n = clamp(fp.params[1], 1.0f, 8.0f);
                float3 q = abs(p) / max(fp.params[0], 0.001f);
                float m = max(q.x, max(q.y, q.z));
                float norm = m > 0.0f ? m * pow(pow(q.x / m, n) + pow(q.y / m, n) + pow(q.z / m, n), 1.0f / n) : 0.0f;
                // The n-norm stretches distances by at most 3^(1/n − 1/2) below n = 2.
                return (norm - 1.0f) * max(fp.params[0], 0.001f) / max(1.0f, pow(3.0f, 1.0f / n - 0.5f));
            }
            """
        case .link:
            stem = "PrimitiveChainLink"
            description = "Chain-link seed: two half rings joined by straight sides, as long as the ring radius."
            params = [
                Self.param(0, "Ring Radius", 0.6, 0.05, 6.0, 0.01),
                Self.param(1, "Thickness", 0.18, 0.02, 2.0, 0.01)
            ]
            helper = """
            FORCE_INLINE float primitiveDistance(float3 p, FormulaParams fp) {
                float ring = max(fp.params[0], 0.001f);
                float3 q = float3(p.x, max(abs(p.y) - ring, 0.0f), p.z);
                return length(float2(length(q.xy) - ring, q.z)) - max(fp.params[1], 0.001f);
            }
            """
        case .gyroid:
            stem = "PrimitiveGyroid"
            description = "Gyroid sheet thickened to a wall. Endless; the distance is a lower bound."
            params = [
                Self.param(0, "Cell Size", 2.0, 0.1, 10.0, 0.01),
                Self.param(1, "Wall Thickness", 0.08, 0.01, 2.0, 0.01)
            ]
            helper = """
            FORCE_INLINE float primitiveDistance(float3 p, FormulaParams fp) {
                float k = 6.28318530718f / max(fp.params[0], 0.001f);
                float3 s = p * k;
                float g = dot(sin(s), cos(s.yzx));
                // |∇g| is at most √3·k, so |g| / (√3·k) never passes the sheet.
                return abs(g) / (1.73205080757f * k) - max(fp.params[1], 0.0f);
            }
            """
        case .schwarzP:
            stem = "PrimitiveSchwarzP"
            description = "Schwarz P surface thickened to a wall. Endless; the distance is a lower bound."
            params = [
                Self.param(0, "Cell Size", 2.0, 0.1, 10.0, 0.01),
                Self.param(1, "Wall Thickness", 0.08, 0.01, 2.0, 0.01)
            ]
            helper = """
            FORCE_INLINE float primitiveDistance(float3 p, FormulaParams fp) {
                float k = 6.28318530718f / max(fp.params[0], 0.001f);
                float3 c = cos(p * k);
                return abs(c.x + c.y + c.z) / (1.73205080757f * k) - max(fp.params[1], 0.0f);
            }
            """
        case .cuboctahedron:
            stem = "PrimitiveCuboctahedron"
            description = "Analytic cuboctahedron seed; Radius is the distance to a vertex."
            params = [Self.param(0, "Radius", 1.0, 0.05, 30.0, 0.01)]
            helper = """
            FORCE_INLINE float primitiveDistance(float3 p, FormulaParams fp) {
                float s = max(fp.params[0], 0.001f) * 0.70710678118f;
                float3 q = abs(p);
                float square = max(q.x, max(q.y, q.z)) - s;
                float triangle = (q.x + q.y + q.z) * 0.57735026919f - s * 1.15470053838f;
                return max(square, triangle);
            }
            """
        case .rhombicDodecahedron:
            stem = "PrimitiveRhombicDodecahedron"
            description = "Analytic rhombic dodecahedron seed; Radius is the distance to a 4-edge vertex."
            params = [Self.param(0, "Radius", 1.0, 0.05, 30.0, 0.01)]
            helper = """
            FORCE_INLINE float primitiveDistance(float3 p, FormulaParams fp) {
                float3 q = abs(p);
                return (max(q.x + q.y, max(q.y + q.z, q.z + q.x)) - max(fp.params[0], 0.001f)) * 0.70710678118f;
            }
            """
        case .stellatedOctahedron:
            stem = "PrimitiveStellaOctangula"
            description = "Stellated octahedron seed: the union of two opposed tetrahedra with the Tetrahedron's radius."
            params = [Self.param(0, "Radius", 1.0, 0.05, 30.0, 0.01)]
            helper = """
            FORCE_INLINE float primitiveDistance(float3 p, FormulaParams fp) {
                float faceOffset = max(fp.params[0], 0.001f) * 0.57735026919f;
                float i3 = 0.5773502691896258f;
                float t1 = max(max(dot(p, float3( i3,  i3,  i3)), dot(p, float3( i3, -i3, -i3))),
                               max(dot(p, float3(-i3,  i3, -i3)), dot(p, float3(-i3, -i3,  i3))));
                float t2 = max(max(dot(p, float3(-i3, -i3, -i3)), dot(p, float3(-i3,  i3,  i3))),
                               max(dot(p, float3( i3, -i3,  i3)), dot(p, float3( i3,  i3, -i3))));
                return min(t1, t2) - faceOffset;
            }
            """
        }

        return EmbeddedFormula(
            kind: .fractal,
            id: "com.puppypower.threshold.primitive.\(rawValue)",
            name: name,
            category: "Primitives",
            author: "Threshold",
            formulaDescription: description,
            functionStem: stem,
            metalSource: Self.metalSource(stem: stem, helper: helper),
            params: params,
            defaultIterations: 1,
            defaultColorIterations: 1,
            supportedEffectTagsRaw: []
        )
    }

    private static func param(_ index: Int, _ name: String, _ value: Float,
                              _ min: Float, _ max: Float, _ step: Float) -> FormulaParamDescriptor {
        FormulaParamDescriptor(index: index, name: name, default: value,
                               min: min, max: max, step: step)
    }

    private static func metalSource(stem: String, helper: String) -> String {
        """
        // Threshold bundled construction primitive. This source is embedded in
        // saved scenes so the primitive remains portable as a custom fractal type.
        \(helper)

        FORCE_INLINE float DE_\(stem)(float3 pos, FormulaParams fp, float3x3 rot,
                                      int iterations, int colorIterations,
                                      thread OrbitData& orbit) {
            (void)iterations; (void)colorIterations;
            float3 p = hasRot1Precomputed(fp) ? (rot * pos) : pos;
            float d = primitiveDistance(p, fp);
            orbit.trap = dot(p, p);
            orbit.trapIteration = 0;
            orbit.trapPosition = p;
            orbit.finalP = p;
            orbit.iterationsUsed = 1;
            return d;
        }

        FORCE_INLINE float DE_\(stem)_Dist(float3 pos, FormulaParams fp,
                                           float3x3 rot, int iterations) {
            (void)iterations;
            float3 p = hasRot1Precomputed(fp) ? (rot * pos) : pos;
            return primitiveDistance(p, fp);
        }
        """
    }
}

// MARK: - Validation

extension EmbeddedFormula {

    /// Reasons an embedded formula payload may be rejected before compilation.
    enum ValidationError: LocalizedError, Equatable, CustomStringConvertible {
        // Banners and the import sheet read `localizedDescription`.
        var errorDescription: String? { description }

        case unsupportedSchemaVersion(Int)
        case unresolvedReference(String)
        case invalidGeometryBindings
        case invalidMarchProfile
        case sceneFunctionNoLongerSupported
        case emptyId
        case invalidFunctionStem(String)
        case emptyMetalSource
        case metalSourceTooLong(Int)
        case forbiddenToken(String)
        case missingFunctionDefinition(String)
        case invalidSurfaceParameter(String)
        case invalidPreset(String)
        case duplicateParamIndex(Int)
        case paramIndexOutOfRange(Int)

        var description: String {
            switch self {
            case .unresolvedReference(let name):
                return String(localized: "“\(name)” is not on this device, so there is nothing to compile or save.")
            case .invalidGeometryBindings:
                return String(localized: "Geometry bindings must reference distinct, declared numeric parameters.")
            case .invalidMarchProfile:
                return String(localized: "The formula march profile requires finite values: omega in 1...2, positive hit scale, and nonnegative start distance.")
            case .sceneFunctionNoLongerSupported:
                return String(localized: "Scene-function effects are no longer supported.")
            case .unsupportedSchemaVersion(let v):
                return String(localized: "Embedded formula schema version \(v) is not supported by this build.")
            case .emptyId:
                return String(localized: "Embedded formula is missing an id.")
            case .invalidFunctionStem(let stem):
                return String(localized: "Embedded formula function stem '\(stem)' is invalid (must match [A-Za-z_][A-Za-z0-9_]*).")
            case .emptyMetalSource:
                return String(localized: "Embedded formula has empty Metal source.")
            case .metalSourceTooLong(let n):
                return String(localized: "Embedded formula Metal source is too long (\(n) bytes; max \(EmbeddedFormula.maxSourceBytes)).")
            case .forbiddenToken(let tok):
                return String(localized: "Embedded formula contains forbidden token '\(tok)'.")
            case .invalidSurfaceParameter(let name):
                return String(localized: "Surface parameter \(name) needs finite bounds and a positive step.")
            case .invalidPreset(let name):
                return String(localized: "Preset “\(name)” needs a name of its own and finite values, and an effect holds at most \(EmbeddedFormula.maxPresets) presets.")
            case .missingFunctionDefinition(let name):
                return String(localized: "Embedded formula source does not appear to define '\(name)'.")
            case .duplicateParamIndex(let i):
                return String(localized: "Embedded formula has duplicate parameter index \(i).")
            case .paramIndexOutOfRange(let i):
                return String(localized: "Embedded formula parameter index \(i) is out of range (must be 0...15).")
            }
        }
    }

    /// Maximum permitted size of `metalSource` in bytes (UTF-8). Keeps scene files
    /// reasonable and bounds compile time.
    static let maxSourceBytes: Int = 64 * 1024

    /// True when a line of Metal source is a preprocessor `#include`/`#import`
    /// directive. Whitespace-tolerant (`#  include` is valid C — the previous
    /// raw substring scan missed it) and comment-aware (prose mentions inside
    /// `//`-comments no longer over-reject). Block comments can still hide a
    /// directive-looking line; erring toward rejection is the safe side.
    static func isIncludeOrImportDirective(_ line: some StringProtocol) -> Bool {
        var t = line.drop(while: { $0 == " " || $0 == "\t" })
        guard t.first == "#" else { return false }
        t = t.dropFirst().drop(while: { $0 == " " || $0 == "\t" })
        return t.hasPrefix("include") || t.hasPrefix("import")
    }

    /// Tokens that must not appear anywhere in `metalSource`. These would let the
    /// embedded payload pull in arbitrary headers or files at compile time, which
    /// defeats the validation we do up-front.
    static let forbiddenTokens: [String] = [
        "@import"
    ]

    /// Validates the payload. Throws on first failure.
    func validate() throws {
        // A reference has nothing to compile; a path that forgot to resolve
        // it fails here by name instead of compiling an empty source.
        guard !isReference else { throw ValidationError.unresolvedReference(name) }
        for index in shaderContract?.geometryBindings?.indices ?? [] where !(0..<16).contains(index) {
            throw ValidationError.paramIndexOutOfRange(index)
        }
        if let bindings = shaderContract?.geometryBindings {
            guard Set(bindings.indices).count == bindings.indices.count,
                  bindings.indices.allSatisfy({ index in params.contains { $0.index == index && $0.isContinuous } }) else {
                throw ValidationError.invalidGeometryBindings
            }
        }
        if let profile = shaderContract?.marchProfile {
            guard profile.omegaCap.isFinite, (1...2).contains(profile.omegaCap),
                  profile.hitThresholdScale.isFinite, profile.hitThresholdScale > 0,
                  profile.startDistance.isFinite, profile.startDistance >= 0 else {
                throw ValidationError.invalidMarchProfile
            }
        }
        if let motion = shaderContract?.polarRotation {
            for index in motion.indices where !(0..<16).contains(index) {
                throw ValidationError.paramIndexOutOfRange(index)
            }
        }
        // Checked before the range so an old scene-function payload (also the
        // form embedded in saved scenes) is refused by name.
        if shaderContract?.version == FormulaShaderContract.retiredSceneFunctionVersion {
            throw ValidationError.sceneFunctionNoLongerSupported
        }
        if let shaderContract, !FormulaShaderContract.supportedVersions.contains(shaderContract.version) {
            throw ValidationError.unsupportedSchemaVersion(shaderContract.version)
        }
        guard schemaVersion >= 1, schemaVersion <= Self.currentSchemaVersion else {
            throw ValidationError.unsupportedSchemaVersion(schemaVersion)
        }
        guard !id.trimmingCharacters(in: .whitespaces).isEmpty else {
            throw ValidationError.emptyId
        }
        try Self.validateFunctionStem(functionStem)

        let trimmed = metalSource.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw ValidationError.emptyMetalSource
        }
        let byteCount = metalSource.utf8.count
        guard byteCount <= Self.maxSourceBytes else {
            throw ValidationError.metalSourceTooLong(byteCount)
        }
        for token in Self.forbiddenTokens where metalSource.contains(token) {
            throw ValidationError.forbiddenToken(token)
        }
        // Directive-level check for #include / #import (see
        // isIncludeOrImportDirective — whitespace-tolerant, comment-aware).
        for line in metalSource.split(separator: "\n", omittingEmptySubsequences: false)
        where Self.isIncludeOrImportDirective(line) {
            throw ValidationError.forbiddenToken("#include")
        }

        // Cheap text check — confirm the kind's required functions appear by name.
        let requiredFunctions: [String]
        switch effectKind {
        case .fractal:
            requiredFunctions = ["DE_\(functionStem)", "DE_\(functionStem)_Dist"]
        case .spaceWarp:
            // Bare names: the compiler's `#define THRESHOLD_CUSTOM_SPACE_WARP`
            // skips the built-in defaults, so there is no symbol collision.
            requiredFunctions = ["customSpaceWarp", "customSpaceWarpDEScale"]
        case .surface:
            requiredFunctions = ["Surface_\(functionStem)"]
        case .filter:
            requiredFunctions = ["Filter_\(functionStem)"]
        case .atmosphere:
            requiredFunctions = ["Atmosphere_\(functionStem)"]
        }
        for fn in requiredFunctions where !Self.containsFunctionDefinition(in: metalSource, named: fn) {
            throw ValidationError.missingFunctionDefinition(fn)
        }

        if effectKind == .surface || effectKind == .filter || effectKind == .atmosphere {
            for p in params where !p.default.isFinite || !p.min.isFinite || !p.max.isFinite
                || !p.step.isFinite || p.min > p.max || p.step <= 0 {
                throw ValidationError.invalidSurfaceParameter(p.name)
            }
        }
        var presetNames = Set<String>()
        for preset in presets ?? [] {
            guard presetNames.count < Self.maxPresets,
                  !preset.name.trimmingCharacters(in: .whitespaces).isEmpty,
                  presetNames.insert(preset.name).inserted,
                  preset.values.values.allSatisfy(\.isFinite) else {
                throw ValidationError.invalidPreset(preset.name)
            }
        }
        // Parameter index bounds + uniqueness.
        var seen = Set<Int>()
        for p in params {
            guard p.index >= 0 && p.index < 16 else {
                throw ValidationError.paramIndexOutOfRange(p.index)
            }
            if !seen.insert(p.index).inserted {
                throw ValidationError.duplicateParamIndex(p.index)
            }
        }
    }

    private static func validateFunctionStem(_ stem: String) throws {
        guard !stem.isEmpty else {
            throw ValidationError.invalidFunctionStem(stem)
        }
        let firstScalar = stem.unicodeScalars.first!
        let isFirstValid = firstScalar.isASCII &&
            (CharacterSet.letters.contains(firstScalar) || firstScalar == "_")
        guard isFirstValid else {
            throw ValidationError.invalidFunctionStem(stem)
        }
        for scalar in stem.unicodeScalars.dropFirst() {
            let ok = scalar.isASCII &&
                (CharacterSet.alphanumerics.contains(scalar) || scalar == "_")
            guard ok else {
                throw ValidationError.invalidFunctionStem(stem)
            }
        }
    }

    private static func containsFunctionDefinition(in source: String, named name: String) -> Bool {
        let escapedName = NSRegularExpression.escapedPattern(for: name)
        // Require a leading RETURN TYPE token and reject the call-site shapes
        // that used to satisfy the old pattern and pass validation before
        // failing at `makeLibrary` with an unmapped scaffolding error:
        //   `return DE_Foo(...)`   — a call, not a definition
        //   `case …: DE_Foo(...)`  — a dispatch arm
        let pattern = "(?m)^\\s*(?!(?:return|case)\\b)(?:[A-Za-z_][A-Za-z0-9_]*\\s+)+" + escapedName + "\\s*\\("
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            return source.contains(name)
        }
        let range = NSRange(source.startIndex..<source.endIndex, in: source)
        return regex.firstMatch(in: source, options: [], range: range) != nil
    }
}

// MARK: - File I/O helpers

extension EmbeddedFormulaContainer {

    /// Decodes a `.threshfx` container from disk, validating the formula payload.
    static func decode(fromContainerAt url: URL) throws -> EmbeddedFormulaContainer {
        let data = try Data(contentsOf: url)
        let decoder = JSONDecoder()
        // Defensive: matches PresetManager.decodePreset / AnimationManager so a
        // future Date field on the formula wouldn't silently break .threshfx
        // imports. Harmless today (the container has no Date fields).
        decoder.dateDecodingStrategy = .iso8601
        let container = try decoder.decode(EmbeddedFormulaContainer.self, from: data)
        try container.formula.validate()
        return container
    }

    /// Encodes this container to JSON data with stable, sorted keys for diff-friendly output.
    func encode() throws -> Data {
        try formula.validate()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }

    /// Writes this container to a shareable `.threshfx` file in the temp
    /// directory. Call off the main actor (see `exportOffMain`) — validate +
    /// encode + write blocks for the file's size.
    func exportToFile() -> URL? {
        let fileName = "\(PresetManager.sanitizedExportFileNameStem(formula.name)).\(ThresholdExportFormat.customFormula.ext)"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(fileName)
        do {
            try encode().write(to: url)
            return url
        } catch {
            print("Failed to export formula: \(error)")
            return nil
        }
    }
}
