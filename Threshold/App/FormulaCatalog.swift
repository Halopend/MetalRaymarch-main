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
    
    var id: String { "\(index)-\(name)" }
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
            AppLog.error("[FormulaCatalog] Failed to decode catalog.json: \(error)")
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

    /// Formula types whose DE is `DE_Mandelbulb` with `params[0]` = Power: the
    /// Julia variant dispatches to it directly and Box-Fold calls it after its
    /// domain fold, so all three run the same `fastPow` chain FC_MANDELBULB_POWER
    /// folds. One predicate for the live identity and the preset prewarm key.
    static func bakesMandelbulbPower(_ fractalType: FractalModelType) -> Bool {
        fractalType == .mandelbulb || fractalType == .mandelbulbJulia || fractalType == .boxFoldMandelbulb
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
