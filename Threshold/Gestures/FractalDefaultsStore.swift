//
//  FractalDefaultsStore.swift
//  Threshold
//
//  Per-fractal-type parameter snapshot persistence.
//  AppModel-owned fractal defaults service.
//

import Foundation
import simd

private let customFractalDefaultsKey = "customFractalDefaults.v1"

// MARK: - Stored Fractal Defaults

/// Codable snapshot of per-fractal-type parameter defaults.
struct StoredFractalDefaults: Codable {
    var minDistance: Float
    var foldingLimit: Float
    var sphereRadius: Float
    var fractalScale: Float
    var formulaParamsData: Data
    var detailScale: Float
    var position: [Float]
    var worldRotation: [Float]
    var safetyBubbleEnabled: Bool?
    var colorMappingModeRaw: Int?
    /// Full v3 reset point. Legacy scalar fields remain for decoding installs
    /// that saved defaults before SceneState existed.
    var sceneState: SceneState? = nil
}

// MARK: - FractalDefaultsStore

/// Manages loading, saving, and applying per-fractal-type parameter defaults.
@MainActor
enum FractalDefaultsStore {

    /// Keep the decoded defaults map in memory so fractal selection does not
    /// pay JSON decode and UserDefaults I/O on the main thread every time.
    private static var cachedStoredDefaultsMap: [String: StoredFractalDefaults]?

    // MARK: - FormulaParams Serialization

    static func serializeFormulaParams(_ formulaParams: FormulaParams) -> Data {
        var copy = formulaParams
        return withUnsafeBytes(of: &copy) { Data($0) }
    }

    static func deserializeFormulaParams(_ data: Data) -> FormulaParams? {
        let size = MemoryLayout<FormulaParams>.size
        guard data.count == size else { return nil }
        var formulaParams = FormulaParams()
        data.withUnsafeBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress else { return }
            memcpy(&formulaParams, baseAddress, size)
        }
        FormulaCatalog.normalizeRotationFlags(&formulaParams)
        return formulaParams
    }

    // MARK: - Defaults Map I/O

    static func loadStoredDefaultsMap() -> [String: StoredFractalDefaults] {
        if let cachedStoredDefaultsMap {
            return cachedStoredDefaultsMap
        }

        guard let data = UserDefaults.standard.data(forKey: customFractalDefaultsKey) else {
            cachedStoredDefaultsMap = [:]
            return [:]
        }

        let decoded = (try? JSONDecoder().decode([String: StoredFractalDefaults].self, from: data)) ?? [:]
        cachedStoredDefaultsMap = decoded
        return decoded
    }

    static func saveStoredDefaultsMap(_ defaultsMap: [String: StoredFractalDefaults]) {
        guard let data = try? JSONEncoder().encode(defaultsMap) else { return }
        cachedStoredDefaultsMap = defaultsMap
        UserDefaults.standard.set(data, forKey: customFractalDefaultsKey)
    }

    // MARK: - Factory Defaults

    /// Create factory defaults for a fractal type using its descriptor.
    static func makeFactoryDefaults(for fractalType: FractalModelType) -> StoredFractalDefaults {
        let desc = FormulaCatalog.shared.definition(for: fractalType).metadata
        var formulaParams = fractalType.defaultFormulaParams()
        let viewState = desc.defaultViewState
        let shape = desc.defaultShapeParams

        FormulaCatalog.normalizeRotationFlags(&formulaParams)
        return StoredFractalDefaults(
            minDistance: shape.minDistance,
            foldingLimit: shape.foldingLimit,
            sphereRadius: shape.sphereRadius,
            fractalScale: shape.fractalScale,
            formulaParamsData: serializeFormulaParams(formulaParams),
            detailScale: viewState.detailScale,
            position: [viewState.position.x, viewState.position.y, viewState.position.z],
            worldRotation: [viewState.rotation.vector.x, viewState.rotation.vector.y, viewState.rotation.vector.z, viewState.rotation.vector.w],
            safetyBubbleEnabled: viewState.safetyBubbleEnabled,
            colorMappingModeRaw: fractalType == .kleinian ? ColorMappingMode.iterations.rawValue : nil
        )
    }

    /// A blank scene around the current base shape: factory shape, view,
    /// lighting and color, with no transforms, scene objects, effects or music.
    /// Ignores defaults the user saved. Quality and the safety bubble belong to
    /// the device and its user, so they keep their current values.
    static func factoryScene(keepingShapeOf settings: RenderSettings, formula: EmbeddedFormula?) -> FractalPreset {
        let current = SceneState(capturing: settings, settled: true)
        let type = current.geometry.fractalType
        let factory = makeFactoryDefaults(for: type)
        let view = FormulaCatalog.shared.definition(for: type).metadata.defaultViewState

        var state = SceneState()
        state.geometry.fractalType = type
        if type == .constructionPrimitive,
           let primitive = FractalPrimitiveKind(
            rawSelector: FormulaCatalog.getParam(current.geometry.formulaParams, index: 0)) {
            state.geometry.formulaParams = primitive.bundledFormulaParams
        } else {
            state.geometry.formulaParams = deserializeFormulaParams(factory.formulaParamsData)
                ?? type.defaultFormulaParams()
        }
        state.geometry.minDistance = factory.minDistance
        state.geometry.foldingLimit = factory.foldingLimit
        state.geometry.sphereRadius = factory.sphereRadius
        state.geometry.fractalScale = factory.fractalScale
        state.geometry.position = view.position
        state.geometry.worldRotation = view.rotation
        state.geometry.detailScale = view.detailScale
        if let mode = factory.colorMappingModeRaw.flatMap(ColorMappingMode.init(rawValue:)) {
            state.color.gradientState.gradient.mappingMode = mode
        }
        state.lighting = RenderSettings.initialLightingConfig()
        state.quality = current.quality
        state.safetyBubble = current.safetyBubble
        return FractalPreset.fromState(state, name: "__typeDefault__", embeddedFormula: formula,
                                       canonicalOnly: true)
    }

    // MARK: - Apply / Save

    /// Apply stored defaults to a RenderSettings instance.
    static func applyStoredDefaults(_ stored: StoredFractalDefaults, to settings: RenderSettings) {
        if let sceneState = stored.sceneState {
            settings.withPersistenceSuppressed {
                sceneState.apply(to: settings, includePerformance: false, scope: .session)
            }
            return
        }

        settings.targetMinDistance = stored.minDistance
        settings.targetFoldingLimit = stored.foldingLimit
        settings.targetSphereRadius = stored.sphereRadius
        settings.targetFractalScale = stored.fractalScale

        settings.minDistance = stored.minDistance
        settings.foldingLimit = stored.foldingLimit
        settings.sphereRadius = stored.sphereRadius
        settings.fractalScale = stored.fractalScale

        if let formulaParams = deserializeFormulaParams(stored.formulaParamsData) {
            settings.formulaParams = formulaParams
        }

        if stored.position.count == 3 {
            let position = SIMD3<Float>(stored.position[0], stored.position[1], stored.position[2])
            settings.position = position
            settings.targetPosition = position
        }

        if stored.worldRotation.count == 4 {
            let rotation = simd_quatf(ix: stored.worldRotation[0],
                                      iy: stored.worldRotation[1],
                                      iz: stored.worldRotation[2],
                                      r: stored.worldRotation[3]).normalized
            settings.worldRotation = rotation
            settings.targetWorldRotation = rotation
        }

        settings.detailScale = stored.detailScale
        settings.targetDetailScale = stored.detailScale

        if let safetyBubbleEnabled = stored.safetyBubbleEnabled {
            settings.safetyBubbleEnabled = safetyBubbleEnabled
        }

        if let modeRaw = stored.colorMappingModeRaw,
           let mode = ColorMappingMode(rawValue: modeRaw) {
            settings.colorMappingMode = mode
        }
    }

    /// Capture the current state of settings as stored defaults for the active fractal type.
    @discardableResult
    static func saveCurrentAsFractalDefaults(from settings: RenderSettings) -> Bool {
        let fractalType = settings.fractalType
        let stored = StoredFractalDefaults(
            minDistance: settings.minDistance,
            foldingLimit: settings.foldingLimit,
            sphereRadius: settings.sphereRadius,
            fractalScale: settings.fractalScale,
            formulaParamsData: serializeFormulaParams(settings.formulaParams),
            detailScale: settings.detailScale,
            position: [settings.position.x, settings.position.y, settings.position.z],
            worldRotation: [settings.worldRotation.vector.x,
                            settings.worldRotation.vector.y,
                            settings.worldRotation.vector.z,
                            settings.worldRotation.vector.w],
            safetyBubbleEnabled: settings.safetyBubbleEnabled,
            colorMappingModeRaw: settings.colorMappingMode.rawValue,
            sceneState: SceneState(capturing: settings)
        )

        var defaultsMap = loadStoredDefaultsMap()
        defaultsMap[String(fractalType.rawValue)] = stored
        saveStoredDefaultsMap(defaultsMap)
        return true
    }

    /// Load stored defaults (or factory defaults) for a fractal type and apply them.
    static func applyFractalDefaults(for fractalType: FractalModelType, to settings: RenderSettings) {
        let defaultsMap = loadStoredDefaultsMap()
        let stored = defaultsMap[String(fractalType.rawValue)]
            ?? makeFactoryDefaults(for: fractalType)
        applyStoredDefaults(stored, to: settings)

        // Backward compatibility: legacy stored defaults may not include coloring mode.
        // Keep Kleinian's default coloring on iterations unless the user has saved a mode.
        if fractalType == .kleinian, stored.colorMappingModeRaw == nil {
            settings.colorMappingMode = .iterations
        }
    }
}
