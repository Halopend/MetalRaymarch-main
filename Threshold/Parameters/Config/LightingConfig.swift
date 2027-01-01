//
//  LightingConfig.swift
//  Threshold
//
//  Domain config: modular lighting effects and presets.
//  Part of the RenderSettings decomposition (Phase 1).
//

import Foundation

struct LightingConfig: Codable, Equatable, Sendable {
    var lightingPreset: LightingPreset = .off
    /// Master speed for time-based light variation (hue/pulse/gradient cycle).
    /// 1.0 = full speed, 0.0 = lights hold steady. Default 0.5 keeps presets from
    /// sweeping colours too fast; the user can raise it for intense looks.
    var lightVariationRate: Float = 0.5
    var hueRotationEffect: HueRotationEffect = HueRotationEffect()
    var pulseEffect: PulseEffect = PulseEffect()
    var glowEffect: GlowEffect = GlowEffect()
    var bloomEffect: BloomEffect = BloomEffect()
    /// The Post Processing stack, in the order its layers run.
    var filterLayers: [PostFilterLayer] = []
    var fogEffect: FogEffect = FogEffect()
    var gradientCycleEffect: GradientCycleEffect = GradientCycleEffect()
    var linearRailEffect: LinearRailEffect = LinearRailEffect()
    var beatFlashEffect: BeatFlashEffect = BeatFlashEffect()
    var polarRotationEffect: PolarRotationEffect = PolarRotationEffect()
    var juliaDriftEffect: JuliaDriftEffect = JuliaDriftEffect()
    /// Glowing fold seams (Coloring > Mapping).
    var foldSeamEffect: FoldSeamEffect = FoldSeamEffect()
    /// Time modulators on effect amounts (the cycle buttons on Glow, Bloom
    /// and Fog). At most one per target; see `EffectModulator`.
    var modulators: [EffectModulator] = []

    init() {}

    /// The stack's primary edge layer (see `primaryIndex(of:)`): the
    /// single-filter view presets, keyframes and the edge controls use.
    /// Writing anything but `.off` when the stack has no edge layer appends
    /// one, so tuning kept at zero strength is remembered as before.
    var edgeDetectionEffect: EdgeDetectionEffect {
        get { filterLayers.primaryIndex(of: .edgeDetection).flatMap { filterLayers[$0].edgeDetection } ?? .off }
        set {
            if let index = filterLayers.primaryIndex(of: .edgeDetection) {
                filterLayers[index].filter = .edgeDetection(newValue)
            } else if newValue != .off {
                filterLayers.append(PostFilterLayer(filter: .edgeDetection(newValue)))
            }
        }
    }

    /// The stack's primary convolution layer; see `edgeDetectionEffect`.
    var convolutionEffect: ConvolutionEffect {
        get { filterLayers.primaryIndex(of: .convolution).flatMap { filterLayers[$0].convolution } ?? .off }
        set {
            if let index = filterLayers.primaryIndex(of: .convolution) {
                filterLayers[index].filter = .convolution(newValue)
            } else if newValue != .off {
                filterLayers.append(PostFilterLayer(filter: .convolution(newValue)))
            }
        }
    }

    /// What the single-filter render path draws: the primary layer of each
    /// kind only while it is visible. The editing views above return a hidden
    /// layer too (so its settings stay editable), which drew hidden layers.
    var renderedEdgeDetectionEffect: EdgeDetectionEffect {
        guard let index = filterLayers.primaryIndex(of: .edgeDetection), filterLayers[index].isVisible else { return .off }
        return filterLayers[index].edgeDetection ?? .off
    }

    var renderedConvolutionEffect: ConvolutionEffect {
        guard let index = filterLayers.primaryIndex(of: .convolution), filterLayers[index].isVisible else { return .off }
        return filterLayers[index].convolution ?? .off
    }

    enum CodingKeys: String, CodingKey {
        case lightingPreset, lightVariationRate, hueRotationEffect, pulseEffect, glowEffect, bloomEffect, edgeDetectionEffect, convolutionEffect, fogEffect
        case gradientCycleEffect, linearRailEffect, beatFlashEffect, polarRotationEffect, juliaDriftEffect
        case modulators, filterLayers, foldSeamEffect
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        lightingPreset = try container.decodeIfPresent(LightingPreset.self, forKey: .lightingPreset) ?? .off
        lightVariationRate = try container.decodeIfPresent(Float.self, forKey: .lightVariationRate) ?? 0.5
        hueRotationEffect = try container.decodeIfPresent(HueRotationEffect.self, forKey: .hueRotationEffect) ?? HueRotationEffect()
        pulseEffect = try container.decodeIfPresent(PulseEffect.self, forKey: .pulseEffect) ?? PulseEffect()
        glowEffect = try container.decodeIfPresent(GlowEffect.self, forKey: .glowEffect) ?? GlowEffect()
        bloomEffect = try container.decodeIfPresent(BloomEffect.self, forKey: .bloomEffect) ?? BloomEffect()
        // Scenes saved before the stack carry one edge and one convolution;
        // newer ones carry the stack and the same two as its primary layers.
        if let layers = try container.decodeIfPresent([PostFilterLayer].self, forKey: .filterLayers) {
            filterLayers = layers
        } else {
            filterLayers = .legacy(
                edge: try container.decodeIfPresent(EdgeDetectionEffect.self, forKey: .edgeDetectionEffect) ?? .off,
                convolution: try container.decodeIfPresent(ConvolutionEffect.self, forKey: .convolutionEffect) ?? .off)
        }
        fogEffect = try container.decodeIfPresent(FogEffect.self, forKey: .fogEffect) ?? FogEffect()
        gradientCycleEffect = try container.decodeIfPresent(GradientCycleEffect.self, forKey: .gradientCycleEffect) ?? GradientCycleEffect()
        linearRailEffect = try container.decodeIfPresent(LinearRailEffect.self, forKey: .linearRailEffect) ?? LinearRailEffect()
        beatFlashEffect = try container.decodeIfPresent(BeatFlashEffect.self, forKey: .beatFlashEffect) ?? BeatFlashEffect()
        polarRotationEffect = try container.decodeIfPresent(PolarRotationEffect.self, forKey: .polarRotationEffect) ?? PolarRotationEffect()
        juliaDriftEffect = try container.decodeIfPresent(JuliaDriftEffect.self, forKey: .juliaDriftEffect) ?? JuliaDriftEffect()
        modulators = try container.decodeIfPresent([EffectModulator].self, forKey: .modulators) ?? []
        foldSeamEffect = try container.decodeIfPresent(FoldSeamEffect.self, forKey: .foldSeamEffect) ?? FoldSeamEffect()
        clamp()
    }

    mutating func clamp() {
        lightVariationRate = lightVariationRate.clamped(to: ControlCatalog.lightVariationRate)
        hueRotationEffect.speed = hueRotationEffect.speed.clamped(to: ControlCatalog.hueSpeed)
        hueRotationEffect.intensity = hueRotationEffect.intensity.clamped(
            to: ControlCatalog.hueRotationIntensity
        )
        pulseEffect.speed = pulseEffect.speed.clamped(to: ControlCatalog.pulseSpeed)
        pulseEffect.amount = pulseEffect.amount.clamped(to: ControlCatalog.pulseAmount)
        glowEffect.intensity = glowEffect.intensity.clamped(to: ControlCatalog.glow)
        bloomEffect.strength = bloomEffect.strength.clamped(to: ControlCatalog.bloom)
        fogEffect.intensity = fogEffect.intensity.clamped(to: ControlCatalog.fog)
        fogEffect.hueRotateSpeed = fogEffect.hueRotateSpeed.clamped(
            to: ControlCatalog.fogHueRotationSpeed
        )
        fogEffect.clampRange()
        gradientCycleEffect.speed = gradientCycleEffect.speed.clamped(
            to: ControlCatalog.gradientCycleSpeed
        )
        polarRotationEffect.speed = polarRotationEffect.speed.clamped(
            to: ControlCatalog.polarRotationSpeed
        )
        linearRailEffect.speed = linearRailEffect.speed.clamped(to: ControlCatalog.linearRailSpeed)
        linearRailEffect.amplitude = linearRailEffect.amplitude.clamped(
            to: ControlCatalog.linearRailAmplitude
        )
        linearRailEffect.multiplier = linearRailEffect.multiplier.clamped(
            to: ControlCatalog.linearRailMultiplier
        )
        linearRailEffect.orbitAmount = linearRailEffect.orbitAmount.clamped(
            to: ControlCatalog.linearRailOrbitAmount
        )
        linearRailEffect.orbitSpeed = linearRailEffect.orbitSpeed.clamped(
            to: ControlCatalog.linearRailOrbitSpeed
        )
        filterLayers = Array(filterLayers.prefix(PostFilterLayer.maximumCount))
        for index in filterLayers.indices { filterLayers[index].normalize() }
        modulators = modulators.normalized()
        foldSeamEffect.normalize()
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(lightingPreset, forKey: .lightingPreset)
        try c.encode(lightVariationRate, forKey: .lightVariationRate)
        try c.encode(hueRotationEffect, forKey: .hueRotationEffect)
        try c.encode(pulseEffect, forKey: .pulseEffect)
        try c.encode(glowEffect, forKey: .glowEffect)
        try c.encode(bloomEffect, forKey: .bloomEffect)
        // The primary layers, for readers that predate the stack.
        var edge = edgeDetectionEffect, convolution = convolutionEffect
        if filterLayers.hidesPrimary(.edgeDetection) { edge.enabled = false }
        if filterLayers.hidesPrimary(.convolution) { convolution.enabled = false }
        try c.encode(edge, forKey: .edgeDetectionEffect)
        try c.encode(convolution, forKey: .convolutionEffect)
        try c.encode(fogEffect, forKey: .fogEffect)
        try c.encode(gradientCycleEffect, forKey: .gradientCycleEffect)
        try c.encode(linearRailEffect, forKey: .linearRailEffect)
        try c.encode(beatFlashEffect, forKey: .beatFlashEffect)
        try c.encode(polarRotationEffect, forKey: .polarRotationEffect)
        try c.encode(juliaDriftEffect, forKey: .juliaDriftEffect)
        if !modulators.isEmpty { try c.encode(modulators, forKey: .modulators) }
        if !filterLayers.isEmpty { try c.encode(filterLayers, forKey: .filterLayers) }
        if foldSeamEffect != FoldSeamEffect() { try c.encode(foldSeamEffect, forKey: .foldSeamEffect) }
    }

}

// MARK: - Bundled filter parameters

/// One parameter of the first layer in the stack that runs a given bundled
/// filter, by the effect's id (BundledFilterEffects). Music, gestures and the
/// control finder drive these through the routed specs; with no such layer
/// reads give the spec's default and writes do nothing. Ids, not the effects,
/// so Quick Look (which has no filter pipelines) compiles this too.
extension LightingConfig {
    static let kaleidoscopeEffectID = "threshold.filter.kaleidoscope"
    static let godRaysEffectID = "threshold.filter.godRays"
    /// Centre X and Centre Y, which Reset Centre puts back to the middle.
    static let kaleidoscopeCentreIndices = [3, 4]
    /// A value beside the filter's own, only read where its mirrors stand in space (HeadMirrors): above a half they stay where they
    /// are in the room. Scenes saved before it have 0 there, and mirrors that follow the head.
    static let kaleidoscopeStaysIndex = 5

    func bundledFilterLayerIndex(id: String) -> Int? {
        filterLayers.firstIndex { $0.custom?.effect.id == id }
    }

    func bundledFilterValue(id: String, _ index: Int, default fallback: Float) -> Float {
        guard let layer = bundledFilterLayerIndex(id: id), let custom = filterLayers[layer].custom else { return fallback }
        return custom.value(at: index)
    }

    mutating func setBundledFilterValue(id: String, _ index: Int, _ value: Float) {
        guard let layer = bundledFilterLayerIndex(id: id), var custom = filterLayers[layer].custom else { return }
        custom.setValue(value, at: index)
        filterLayers[layer].filter = .custom(custom)
    }

    var kaleidoscopeSegments: Float {
        get { bundledFilterValue(id: Self.kaleidoscopeEffectID, 0, default: 6) }
        set { setBundledFilterValue(id: Self.kaleidoscopeEffectID, 0, newValue) }
    }
    var kaleidoscopeRotation: Float {
        get { bundledFilterValue(id: Self.kaleidoscopeEffectID, 1, default: 0) }
        set { setBundledFilterValue(id: Self.kaleidoscopeEffectID, 1, newValue) }
    }
    var kaleidoscopeSpin: Float {
        get { bundledFilterValue(id: Self.kaleidoscopeEffectID, 2, default: 0) }
        set { setBundledFilterValue(id: Self.kaleidoscopeEffectID, 2, newValue) }
    }
    var kaleidoscopeCentreX: Float {
        get { bundledFilterValue(id: Self.kaleidoscopeEffectID, 3, default: 0.5) }
        set { setBundledFilterValue(id: Self.kaleidoscopeEffectID, 3, newValue) }
    }
    var kaleidoscopeCentreY: Float {
        get { bundledFilterValue(id: Self.kaleidoscopeEffectID, 4, default: 0.5) }
        set { setBundledFilterValue(id: Self.kaleidoscopeEffectID, 4, newValue) }
    }
    var godRaysIntensity: Float {
        get { bundledFilterValue(id: Self.godRaysEffectID, 0, default: 1.2) }
        set { setBundledFilterValue(id: Self.godRaysEffectID, 0, newValue) }
    }
    var godRaysDecay: Float {
        get { bundledFilterValue(id: Self.godRaysEffectID, 1, default: 0.95) }
        set { setBundledFilterValue(id: Self.godRaysEffectID, 1, newValue) }
    }
    var godRaysLength: Float {
        get { bundledFilterValue(id: Self.godRaysEffectID, 2, default: 0.85) }
        set { setBundledFilterValue(id: Self.godRaysEffectID, 2, newValue) }
    }
}
