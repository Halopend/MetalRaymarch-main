//
//  FormulaCatalog.swift
//  Threshold
//
//  Loads formula metadata from catalog.json and builds FormulaParams.
//

import Foundation
import Synchronization
import simd

// MARK: - Catalog Models

/// One named value of a parameter that is a pick from a list, declared as
/// `// @choice <index> "Label" value=<number>`.
struct FormulaParamChoice: Codable, Hashable, Sendable {
    let label: String
    let value: Float
}

/// Metadata for a single adjustable parameter within a formula.
struct FormulaParamDescriptor: Codable, Identifiable, Sendable {
    let index: Int
    let name: String
    let `default`: Float
    let min: Float
    let max: Float
    let step: Float
    var isBool: Bool?
    var isHidden: Bool?
    /// Explicit XYZ tie: exactly three params sharing a group become one
    /// single-finger XYZ gesture target (x/y/z by axis suffix, else index
    /// order). Optional — names like "Mins.x" / "CSize X" / "OffsetX" are
    /// grouped automatically (see `FormulaTripletDetector`).
    var tripletGroup: String?
    /// Explicit min/max tie: the param with `rangeRole` .lower and the one
    /// with .upper in the same `rangeGroup` edit together on one range bar
    /// (three of each make an XYZ box). Optional — "Min Radius"/"Max Radius",
    /// "Mins.x"/"Maxs.x" and "Inner"/"Outer" names pair automatically (see
    /// `FormulaRangeDetector`).
    var rangeGroup: String?
    var rangeRole: FormulaRangeRole?
    /// Two or more named values make the parameter a picker instead of a
    /// slider. The stored value is still the one float in its slot.
    var choices: [FormulaParamChoice]?
    /// The name people see, where `name` is not good display text. `name` is
    /// part of the saved ID that music and gestures use, so it never changes.
    var label: String?
    /// The ends of the slider's travel, where part of `min...max` is not worth
    /// offering. `min` and `max` stay what music depth, gesture speed and
    /// limits are measured by, so narrowing a slider changes no saved scene.
    var sliderMin: Float?
    var sliderMax: Float?

    var displayName: String { label ?? name }
    var sliderRange: ClosedRange<Float> {
        let lower = sliderMin ?? min, upper = sliderMax ?? max
        return lower < upper ? lower...upper : min...max
    }

    /// This parameter as a pad shows it: under its display name, spanning
    /// `range`, or its slider's travel.
    func onPad(spanning range: ClosedRange<Float>?) -> FormulaParamDescriptor {
        let range = range ?? sliderRange
        return FormulaParamDescriptor(index: index, name: displayName, default: self.default,
                                      min: range.lowerBound, max: range.upperBound, step: step)
    }

    /// A slider: neither a switch nor a pick from named values. Only these
    /// are driven by music and gestures.
    var isContinuous: Bool { isBool != true && choices == nil }

    /// `value` as this parameter can hold it: 0 or 1 for a switch, the
    /// nearest named value for a pick, itself for a slider.
    func settled(_ value: Float) -> Float {
        if isBool == true { return value >= 0.5 ? 1 : 0 }
        guard let choices, value.isFinite else { return value }
        return choices.min { abs($0.value - value) < abs($1.value - value) }?.value ?? value
    }

    var id: String { "\(index)-\(name)" }
}

enum FormulaRangeRole: String, Codable, Sendable {
    case lower = "min"
    case upper = "max"
}

/// Finds min/max pairs in a formula's parameters, for the range-bar editor.
///
/// 1. Explicit: `rangeGroup` + `rangeRole` (pragma `rangeMin=Name` /
///    `rangeMax=Name`), one or three params on each side.
/// 2. Automatic: two params, or two XYZ triplets, whose names differ only by a
///    min/max word — Min/Max, Mins/Maxs, Minimum/Maximum, Lower/Upper,
///    Inner/Outer — at the start or end ("Min Radius", "Radius Max").
enum FormulaRangeDetector {
    struct Pair: Equatable {
        let title: String
        /// Formula param indexes: one, or three in x/y/z order.
        let lower: [Int]
        let upper: [Int]
    }

    private static let words: [(word: String, family: Int, role: FormulaRangeRole)] = [
        ("minimum", 0, .lower), ("maximum", 0, .upper),
        ("mins", 0, .lower), ("maxs", 0, .upper),
        ("min", 0, .lower), ("max", 0, .upper),
        ("lower", 1, .lower), ("upper", 1, .upper),
        ("inner", 2, .lower), ("outer", 2, .upper),
    ]
    private static let separators: Set<Character> = [" ", ".", "_", "-", ":"]

    /// ("Radius", family, role) for "Min Radius"; nil for names with no min/max word.
    static func classify(_ name: String) -> (rest: String, family: Int, role: FormulaRangeRole)? {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        let lower = trimmed.lowercased()
        for entry in words {
            if lower.hasPrefix(entry.word) {
                let rest = trimmed.dropFirst(entry.word.count)
                // A word boundary must follow: "Min Radius", "MinRadius", "Mins".
                if let next = rest.first, !(separators.contains(next) || next.isUppercase || next.isNumber) { continue }
                return (String(rest).trimmingCharacters(in: CharacterSet(charactersIn: " ._-:")), entry.family, entry.role)
            }
            if lower.hasSuffix(entry.word), lower.count > entry.word.count {
                let rest = trimmed.dropLast(entry.word.count)
                guard let previous = rest.last, separators.contains(previous) || trimmed[rest.endIndex].isUppercase else { continue }
                return (String(rest).trimmingCharacters(in: CharacterSet(charactersIn: " ._-:")), entry.family, entry.role)
            }
        }
        return nil
    }

    static func pairs(in params: [FormulaParamDescriptor]) -> [Pair] {
        let scalars = params.filter { !($0.isBool ?? false) && !($0.isHidden ?? false) }
        var result: [Pair] = []
        var used = Set<Int>()

        // 1. Explicit.
        var explicit: [String: (lower: [FormulaParamDescriptor], upper: [FormulaParamDescriptor])] = [:]
        for p in scalars {
            guard let group = p.rangeGroup?.trimmingCharacters(in: .whitespaces), !group.isEmpty,
                  let role = p.rangeRole else { continue }
            if role == .lower { explicit[group, default: ([], [])].lower.append(p) }
            else { explicit[group, default: ([], [])].upper.append(p) }
        }
        func ordered(_ members: [FormulaParamDescriptor]) -> [Int] {
            var byAxis: [Int: FormulaParamDescriptor] = [:]
            for m in members { if let a = FormulaTripletDetector.axisSplit(m.name)?.axis, byAxis[a] == nil { byAxis[a] = m } }
            if members.count == 3, byAxis.count == 3 { return [byAxis[0]!.index, byAxis[1]!.index, byAxis[2]!.index] }
            return members.sorted { $0.index < $1.index }.map(\.index)
        }
        for (group, members) in explicit.sorted(by: { $0.key < $1.key })
        where members.lower.count == members.upper.count && [1, 3].contains(members.lower.count) {
            let pair = Pair(title: group, lower: ordered(members.lower), upper: ordered(members.upper))
            result.append(pair)
            used.formUnion(pair.lower + pair.upper)
        }

        // 2. Automatic: triplets pair with triplets, single params with single params.
        let triplets = FormulaTripletDetector.triplets(in: scalars)
        let inTriplet = Set(triplets.flatMap { [$0.x.index, $0.y.index, $0.z.index] })
        var units: [(name: String, indexes: [Int])] = triplets.map { ($0.groupName, [$0.x.index, $0.y.index, $0.z.index]) }
        units += scalars.filter { !inTriplet.contains($0.index) }.map { ($0.name, [$0.index]) }
        units.removeAll { $0.indexes.contains(where: used.contains) }

        var lowers: [String: (name: String, indexes: [Int], rest: String)] = [:]
        var uppers: [String: (name: String, indexes: [Int], rest: String)] = [:]
        for unit in units {
            guard let (rest, family, role) = classify(unit.name) else { continue }
            let key = "\(family)|\(unit.indexes.count)|\(rest.lowercased())"
            if role == .lower { if lowers[key] == nil { lowers[key] = (unit.name, unit.indexes, rest) } }
            else if uppers[key] == nil { uppers[key] = (unit.name, unit.indexes, rest) }
        }
        for (key, low) in lowers.sorted(by: { $0.value.indexes[0] < $1.value.indexes[0] }) {
            guard let high = uppers[key] else { continue }
            let title = low.rest.isEmpty ? "\(low.name) – \(high.name)" : low.rest
            result.append(Pair(title: title, lower: low.indexes, upper: high.indexes))
        }
        return result
    }
}

/// Finds the XYZ triplets in a formula's parameters — the single source for
/// gesture triplet bindings, the parameter editor's grouped rows, and the
/// per-type default triplet bindings.
///
/// 1. Explicit: params with the same `tripletGroup` (exactly three).
/// 2. Automatic: three params whose names share a prefix and end in an axis —
///    "Mins.x", "CSize X", "Offset_y", "Julia-z", or camel-case "OffsetX".
///    A bare lowercase letter needs a separator, so "Max"/"Box" never match.
/// A param belongs to at most one triplet; explicit groups win.
enum FormulaTripletDetector {
    struct Triplet: Equatable {
        let groupName: String
        let x: FormulaParamDescriptor
        let y: FormulaParamDescriptor
        let z: FormulaParamDescriptor

        static func == (a: Triplet, b: Triplet) -> Bool {
            a.groupName == b.groupName && a.x.index == b.x.index
                && a.y.index == b.y.index && a.z.index == b.z.index
        }
    }

    /// Splits "CSize X" into ("CSize", 0). nil when the name has no axis suffix.
    static func axisSplit(_ name: String) -> (prefix: String, axis: Int)? {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard trimmed.count >= 2, let last = trimmed.last else { return nil }
        let axis: Int
        switch last {
        case "x", "X": axis = 0
        case "y", "Y": axis = 1
        case "z", "Z": axis = 2
        default: return nil
        }
        var body = trimmed.dropLast()
        let separators: Set<Character> = [" ", ".", "_", "-", ":"]
        if let sep = body.last, separators.contains(sep) {
            while let c = body.last, separators.contains(c) { body = body.dropLast() }
        } else {
            // No separator: only camel case counts ("OffsetX", not "Max").
            guard last.isUppercase, let prev = body.last, prev.isLowercase || prev.isNumber else { return nil }
        }
        let prefix = String(body).trimmingCharacters(in: .whitespaces)
        return prefix.isEmpty ? nil : (prefix, axis)
    }

    static func triplets(in params: [FormulaParamDescriptor]) -> [Triplet] {
        let candidates = params.filter { !($0.isBool ?? false) }
        var used = Set<Int>()
        var result: [Triplet] = []

        // 1. Explicit groups.
        var explicit: [String: [FormulaParamDescriptor]] = [:]
        for p in candidates {
            if let g = p.tripletGroup?.trimmingCharacters(in: .whitespaces), !g.isEmpty {
                explicit[g, default: []].append(p)
            }
        }
        for (group, members) in explicit.sorted(by: { $0.key < $1.key }) where members.count == 3 {
            var byAxis: [Int: FormulaParamDescriptor] = [:]
            for m in members { if let a = axisSplit(m.name)?.axis, byAxis[a] == nil { byAxis[a] = m } }
            let ordered: [FormulaParamDescriptor] = byAxis.count == 3
                ? [byAxis[0]!, byAxis[1]!, byAxis[2]!]
                : members.sorted { $0.index < $1.index }
            result.append(Triplet(groupName: group, x: ordered[0], y: ordered[1], z: ordered[2]))
            used.formUnion(members.map(\.index))
        }

        // 2. Automatic by name.
        var auto: [String: [Int: FormulaParamDescriptor]] = [:]
        var displayPrefix: [String: String] = [:]
        for p in candidates where !used.contains(p.index) && p.tripletGroup == nil {
            guard let (prefix, axis) = axisSplit(p.name) else { continue }
            let key = prefix.lowercased()
            displayPrefix[key] = displayPrefix[key] ?? prefix
            if auto[key, default: [:]][axis] == nil { auto[key, default: [:]][axis] = p }
        }
        for (key, axes) in auto.sorted(by: { $0.key < $1.key }) where axes.count == 3 {
            result.append(Triplet(groupName: displayPrefix[key] ?? key, x: axes[0]!, y: axes[1]!, z: axes[2]!))
        }
        return result.sorted { $0.groupName < $1.groupName }
    }
}

/// Full description of a fractal formula loaded from the catalog.
struct FormulaDescriptor: Codable, Identifiable, Sendable {
    let id: String
    let name: String
    let fractalType: Int32
    let category: String
    let description: String
    let params: [FormulaParamDescriptor]
    /// Name(s) of the mathematician or artist who originated or popularized this formula.
    var author: String?
    /// How the controls are laid out: the lines a custom formula writes as
    /// comments in its source, such as `@section "Advanced"` and `@param 0`.
    var layout: [String]?

    /// `layout`, read by the same parser as a custom formula's source.
    var controlLayout: EffectControlLayout? {
        layout.map { EffectControlLayout.parse($0.map { "// " + $0 }.joined(separator: "\n"), params: params).layout }
    }

    enum CodingKeys: String, CodingKey {
        case id, name, fractalType, category, description, params, author, layout
    }
}

extension FormulaDescriptor {
    /// Built-in entries in catalog.json carry no description: a built-in type's
    /// text lives in `FractalTypeDescriptor.summary`. Custom formulas still
    /// supply theirs.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        fractalType = try container.decode(Int32.self, forKey: .fractalType)
        category = try container.decode(String.self, forKey: .category)
        description = try container.decodeIfPresent(String.self, forKey: .description) ?? ""
        params = try container.decode([FormulaParamDescriptor].self, forKey: .params)
        author = try container.decodeIfPresent(String.self, forKey: .author)
        layout = try container.decodeIfPresent([String].self, forKey: .layout)
    }
}

private struct CatalogRoot: Codable {
    let version: Int
    let formulas: [FormulaDescriptor]
}

// MARK: - FormulaCatalog

/// One coherent definition: catalog parameters and runtime capabilities always
/// describe the same registration, even while a formula is being edited.
struct FormulaDefinition: Sendable {
    let type: FractalModelType
    let parameters: FormulaDescriptor?
    let metadata: FractalTypeDescriptor
    let registrationToken: String?

    /// Missing catalog entries retain the metadata fallback. Overrides follow
    /// declared defaults, including repeated/invalid slots and rotation flags.
    func buildParams(overrides: [(Int, Float)] = []) -> FormulaParams {
        guard let parameters else { return metadata.defaultFormulaParams() }
        var params = FractalTypeDescriptor.baseFormulaParams()
        for parameter in parameters.params {
            FormulaCatalog.setParam(&params, index: parameter.index, value: parameter.default)
        }
        for (index, value) in overrides { FormulaCatalog.setParam(&params, index: index, value: value) }
        FormulaCatalog.normalizeRotationFlags(&params)
        return params
    }

}

/// Immutable bundled definitions plus one mutex-owned custom registration.
/// Render and editor consumers copy values; no metadata overlay is published
/// separately and no reader can observe partially updated dictionaries.
final class FormulaCatalog: Sendable {
    static let shared = FormulaCatalog()
    private static let rot1NonIdentityFlag: UInt32 = UInt32(FormulaRotationFlagRot1NonIdentity)
    private static let rot2NonIdentityFlag: UInt32 = UInt32(FormulaRotationFlagRot2NonIdentity)
    private let bundled: [Int32: FormulaDescriptor]
    private struct Registration: Sendable {
        var revision: UInt64 = 0
        var definition: FormulaDefinition?
    }
    private let registration = Mutex(Registration())

    private init() {
        let url = Bundle.main.url(forResource: "catalog", withExtension: "json", subdirectory: "Formulas")
            ?? Bundle.main.url(forResource: "catalog", withExtension: "json")
        do {
            let data = try url.map { try Data(contentsOf: $0) }
            let root = try data.map { try JSONDecoder().decode(CatalogRoot.self, from: $0) }
            bundled = Dictionary((root?.formulas ?? []).map { ($0.fractalType, $0) },
                                 uniquingKeysWith: { _, latest in latest })
        } catch {
            print("[FormulaCatalog] Failed to decode catalog.json: \(error)")
            bundled = [:]
        }
        assert(FractalTypeDescriptor.builtins.count == FractalModelType.allCases.count)
        assert(Set(FractalTypeDescriptor.builtins.values.map(\.codableString)).count == FractalModelType.allCases.count)
        assert(FractalTypeDescriptor.builtins.allSatisfy { $0.key.rawValue == $0.value.rawValue })
    }

    private static let specializedMandelbulbPowers: Set<Int> = [2, 3, 4, 5, 6, 8, 10, 12, 16]

    /// Returns the integer Mandelbulb power that the shaders have explicit fast
    /// paths for, or nil when the current value should stay runtime-driven.
    static func specializedMandelbulbPower(rawPower: Float) -> Int32? {
        let rounded = roundf(rawPower)
        guard abs(rawPower - rounded) < 0.01,
              specializedMandelbulbPowers.contains(Int(rounded)) else {
            return nil
        }
        return Int32(rounded)
    }

    /// Formula types whose DE is `DE_Mandelbulb` with `params[0]` = Power, the
    /// `fastPow` chain FC_MANDELBULB_POWER folds. One predicate for the live
    /// identity and the preset prewarm key.
    static func bakesMandelbulbPower(_ fractalType: FractalModelType) -> Bool {
        fractalType == .mandelbulb
    }

    static func specializedMandelbulbPower(fractalType: FractalModelType,
                                           formulaParams: FormulaParams) -> Int32? {
        specializedMandelbulbPower(fractalType: fractalType, rawPower: getParam(formulaParams, index: 0))
    }

    static func specializedMandelbulbPower(fractalType: FractalModelType, rawPower: Float) -> Int32? {
        guard bakesMandelbulbPower(fractalType) else { return nil }
        // Plain Mandelbulb has always snapped a power within 0.01 of a
        // specialized integer. The Julia and Box-Fold variants rendered the
        // runtime value until now, so they bake only an exact integer: a
        // near-integer or animated power keeps its previous surface.
        guard fractalType == .mandelbulb || rawPower == roundf(rawPower) else { return nil }
        return specializedMandelbulbPower(rawPower: rawPower)
    }
    
    /// Capturing under one lock keeps parameter defaults, capability gates, and
    /// invalidation identity coherent for the caller's entire operation.
    func definition(for type: FractalModelType) -> FormulaDefinition {
        if type == .custom, let definition = registration.withLock({ $0.definition }) { return definition }
        return FormulaDefinition(type: type, parameters: bundled[type.rawValue],
            metadata: FractalTypeDescriptor.builtins[type]!, registrationToken: nil)
    }

    func descriptor(for type: FractalModelType) -> FormulaDescriptor? { definition(for: type).parameters }

    // MARK: - FormulaParams Builder
    
    func buildParams(for type: FractalModelType, overrides: [(Int, Float)] = []) -> FormulaParams {
        definition(for: type).buildParams(overrides: overrides)
    }

    // MARK: - Param Accessors

    /// Precompute matrix identity flags once on CPU so shader hot loops can avoid
    /// per-call epsilon identity checks.
    @inline(__always)
    private static func isIdentityRotation3(_ m: simd_float3x3, epsilon: Float = 1e-6) -> Bool {
        abs(m.columns.0.x - 1.0) <= epsilon &&
        abs(m.columns.0.y) <= epsilon &&
        abs(m.columns.0.z) <= epsilon &&
        abs(m.columns.1.x) <= epsilon &&
        abs(m.columns.1.y - 1.0) <= epsilon &&
        abs(m.columns.1.z) <= epsilon &&
        abs(m.columns.2.x) <= epsilon &&
        abs(m.columns.2.y) <= epsilon &&
        abs(m.columns.2.z - 1.0) <= epsilon
    }

    static func normalizeRotationFlags(_ fp: inout FormulaParams) {
        var flags: UInt32 = 0
        if !isIdentityRotation3(fp.rotMatrix1) {
            flags |= rot1NonIdentityFlag
        }
        if !isIdentityRotation3(fp.rotMatrix2) {
            flags |= rot2NonIdentityFlag
        }
        fp.rotationFlags = flags
    }
    
    /// Read a single param from FormulaParams by slot index (0-15).
    static func getParam(_ fp: FormulaParams, index: Int) -> Float {
        withUnsafePointer(to: fp.params) { ptr in
            let base = UnsafeRawPointer(ptr).assumingMemoryBound(to: Float.self)
            guard index >= 0 && index < 16 else { return 0 }
            return base[index]
        }
    }
    
    /// Write a single param into FormulaParams by slot index (0-15).
    static func setParam(_ fp: inout FormulaParams, index: Int, value: Float) {
        withUnsafeMutablePointer(to: &fp.params) { ptr in
            let base = UnsafeMutableRawPointer(ptr).assumingMemoryBound(to: Float.self)
            guard index >= 0 && index < 16 else { return }
            base[index] = value
        }
    }
    
    // MARK: - Ephemeral (custom) formula registration

    /// Every replacement receives a fresh identity, including edits with the
    /// same formula ID. All derived metadata is constructed before publication.
    func registerEphemeral(_ formula: EmbeddedFormula) {
        let parameters = FormulaDescriptor(id: formula.id, name: formula.name,
            fractalType: FractalModelType.custom.rawValue, category: formula.category ?? "Custom",
            description: formula.formulaDescription ?? "", params: formula.params, author: formula.author)
        let metadata = FractalTypeDescriptor.custom(formula)
        registration.withLock { state in
            state.revision &+= 1
            state.definition = FormulaDefinition(type: .custom, parameters: parameters,
                metadata: metadata, registrationToken: "\(formula.id)|\(state.revision)")
        }
    }

    func customRegistrationToken() -> String? { registration.withLock { $0.definition?.registrationToken } }
    func unregisterEphemeral() { registration.withLock { $0.definition = nil } }
}
