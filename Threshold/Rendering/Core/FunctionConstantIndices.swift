//
//  FunctionConstantIndices.swift
//  Threshold
//
//  Swift names for the function-constant map whose numeric source of truth is
//  ShaderTypes.h. Keeping the values in the shared C/Metal header makes every
//  app, Quick Look, benchmark, and shader target consume the same indices.
//

extension FunctionConstantIndex {
    static let fractalIterations = Self.FCIndexFractalIterations
    static let shadowIterations = Self.FCIndexShadowIterations
    static let safetyBubbleEnabled = Self.FCIndexSafetyBubbleEnabled
    static let hasSpaceWarp = Self.FCIndexHasSpaceWarp
    static let qualityMode = Self.FCIndexQualityMode
    static let fractalType = Self.FCIndexFractalType
    static let neonModeEnabled = Self.FCIndexNeonModeEnabled
    static let shadowsEnabled = Self.FCIndexShadowsEnabled
    static let mandelbulbPower = Self.FCIndexMandelbulbPower
    static let sphereProjectionEnabled = Self.FCIndexSphereProjection
    static let hasHandField = Self.FCIndexHasHandField
    static let warpTypeMask = Self.FCIndexWarpTypeMask
    static let hasScenePrimitives = Self.FCIndexHasScenePrimitives
    static let bubbleSphere = Self.FCIndexBubbleSphere
    static let smartAdvance = Self.FCIndexSmartAdvance
    static let coneCoverageAA = Self.FCIndexConeCoverageAA
    static let marchGuide = Self.FCIndexMarchGuide
    static let foldSeams = Self.FCIndexFoldSeams
    static let liveIterations = Self.FCIndexLiveIterations

    static let shaderSpecializationCases: [Self] = [
        .fractalIterations, .shadowIterations, .safetyBubbleEnabled,
        .hasSpaceWarp, .qualityMode,
        .fractalType, .neonModeEnabled,
        .shadowsEnabled, .mandelbulbPower,
        .sphereProjectionEnabled, .hasHandField, .warpTypeMask,
        .hasScenePrimitives, .bubbleSphere, .smartAdvance, .coneCoverageAA,
        .marchGuide, .foldSeams, .liveIterations,
    ]
}
