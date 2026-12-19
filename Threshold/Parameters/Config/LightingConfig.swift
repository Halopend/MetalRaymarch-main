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
        try c.encode(edgeDetectionEffect, forKey: .edgeDetectionEffect)
        try c.encode(convolutionEffect, forKey: .convolutionEffect)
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
