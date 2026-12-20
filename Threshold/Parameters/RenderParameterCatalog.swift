import Foundation

/// Animation channels carry their complete base/manual/audio relationship.
/// This prevents partially configured playback bindings and repeats the
/// composition rule once for all animated parameters.
struct ParameterPlaybackBinding: Sendable {
    let base: KeyPath<RenderSettings, Float> & Sendable
    let manual: ReferenceWritableKeyPath<RenderSettings, Float> & Sendable
    let audio: ReferenceWritableKeyPath<RenderSettings, Float> & Sendable
    let isActive: @Sendable (RenderSettings) -> Bool

    init(base: KeyPath<RenderSettings, Float> & Sendable,
         manual: ReferenceWritableKeyPath<RenderSettings, Float> & Sendable,
         audio: ReferenceWritableKeyPath<RenderSettings, Float> & Sendable,
         isActive: @escaping @Sendable (RenderSettings) -> Bool = { _ in true }) {
        self.base = base
        self.manual = manual
        self.audio = audio
        self.isActive = isActive
    }

    func writeManualBase(_ settings: RenderSettings, _ value: Float) {
        settings[keyPath: manual] = value - settings[keyPath: base]
    }
}

/// Engine bindings are independent of controls, navigation and application state.
struct SettingsBinding: Sendable {
    let read: @Sendable (RenderSettings) -> Float
    let write: @Sendable (RenderSettings, Float) -> Void
    /// Destination of this control's manual base in a settled scene. The
    /// effective iteration count is runtime-only and has no scene field.
    let sceneValue: (WritableKeyPath<SceneState, Float> & Sendable)?
    let playback: ParameterPlaybackBinding?

    init(read: @escaping @Sendable (RenderSettings) -> Float,
         write: @escaping @Sendable (RenderSettings, Float) -> Void,
         sceneValue: (WritableKeyPath<SceneState, Float> & Sendable)? = nil,
         playback: ParameterPlaybackBinding? = nil) {
        self.read = read
        self.write = write
        self.sceneValue = sceneValue
        self.playback = playback
    }
}

struct MusicFacet: Sendable {
    let category: MusicReactiveTargetCategory
    let defaultSource: MusicReactiveSource
    let defaultResponseCurve: ResponseCurve
    let hasFlashingRisk: Bool
}

struct RenderParameterDescriptor: Sendable, Identifiable {
    let spec: ControlSpec
    let music: MusicFacet?
    let settings: SettingsBinding
    var id: String { spec.id }
}

/// The single runtime binding table used by live rendering AND Quick Look.
/// ParameterCatalog adds presentation/UI facets to these same bindings.
enum RenderParameterCatalog {
    static let descriptors: [RenderParameterDescriptor] = [
        RenderParameterDescriptor(
            spec: ControlCatalog.fractalScale,
            music: MusicFacet(category: .geometry, defaultSource: .composite, defaultResponseCurve: .sinusoidal, hasFlashingRisk: false),
            settings: SettingsBinding(
                read: { $0.targetFractalScale },
                write: { settings, value in settings.targetFractalScale = value },
                sceneValue: \SceneState.geometry.fractalScale,
                playback: ParameterPlaybackBinding(
                    base: \.animationBaseFractalScale, manual: \.manualOffsetFractalScale, audio: \.audioOffsetFractalScale))),

        RenderParameterDescriptor(
            spec: ControlCatalog.colorMix,
            music: MusicFacet(category: .color, defaultSource: .composite, defaultResponseCurve: .drift, hasFlashingRisk: false),
            settings: SettingsBinding(
                read: { $0.colorMix },
                write: { settings, value in settings.colorMix = value },
                sceneValue: \SceneState.color.colorMix)),

        RenderParameterDescriptor(
            spec: ControlCatalog.iterations,
            music: MusicFacet(category: .geometry, defaultSource: .mid, defaultResponseCurve: .sinusoidal, hasFlashingRisk: false),
            settings: SettingsBinding(
                read: { Float($0.fractalIterations) },
                write: { settings, value in settings.fractalIterations = max(2, min(24, Int(round(value)))) })),

        RenderParameterDescriptor(
            spec: ControlCatalog.glow,
            music: MusicFacet(category: .light, defaultSource: .beat, defaultResponseCurve: .pulse, hasFlashingRisk: true),
            settings: SettingsBinding(
                read: { $0.glowEffect.intensity },
                write: { settings, value in settings.audioModulateGlowIntensity(value) },
                sceneValue: \SceneState.lighting.glowEffect.intensity,
                playback: ParameterPlaybackBinding(
                    base: \.animationBaseGlowIntensity, manual: \.manualOffsetGlowIntensity, audio: \.audioOffsetGlowIntensity,
                    isActive: { $0.sceneDrivesGlow }))),

        RenderParameterDescriptor(
            spec: ControlCatalog.fog,
            music: MusicFacet(category: .light, defaultSource: .composite, defaultResponseCurve: .drift, hasFlashingRisk: false),
            settings: SettingsBinding(
                read: { $0.fogEffect.intensity },
                write: { settings, value in settings.audioModulateFogIntensity(value) },
                sceneValue: \SceneState.lighting.fogEffect.intensity,
                playback: ParameterPlaybackBinding(
                    base: \.animationBaseFogIntensity, manual: \.manualOffsetFogIntensity, audio: \.audioOffsetFogIntensity,
                    isActive: { $0.sceneDrivesFog }))),

        RenderParameterDescriptor(
            spec: ControlCatalog.bloom,
            music: MusicFacet(category: .light, defaultSource: .beat, defaultResponseCurve: .pulse, hasFlashingRisk: true),
            settings: SettingsBinding(
                read: { $0.bloomEffect.strength },
                write: { settings, value in settings.audioModulateBloomStrength(value) },
                sceneValue: \SceneState.lighting.bloomEffect.strength,
                playback: ParameterPlaybackBinding(
                    base: \.animationBaseBloomStrength, manual: \.manualOffsetBloomStrength, audio: \.audioOffsetBloomStrength,
                    isActive: { $0.sceneDrivesBloom }))),

        RenderParameterDescriptor(
            spec: ControlCatalog.hueSpeed,
            music: MusicFacet(category: .color, defaultSource: .treble, defaultResponseCurve: .drift, hasFlashingRisk: true),
            settings: SettingsBinding(
                read: { $0.hueRotationEffect.speed },
                write: { settings, value in settings.audioModulateHueSpeed(value) },
                sceneValue: \SceneState.lighting.hueRotationEffect.speed,
                playback: ParameterPlaybackBinding(
                    base: \.animationBaseHueSpeed, manual: \.manualOffsetHueSpeed, audio: \.audioOffsetHueSpeed,
                    isActive: { $0.sceneDrivesHueSpeed }))),

        RenderParameterDescriptor(
            spec: ControlCatalog.saturation,
            music: MusicFacet(category: .color, defaultSource: .mid, defaultResponseCurve: .drift, hasFlashingRisk: true),
            settings: SettingsBinding(
                read: { $0.colorSchemeSaturation },
                write: { settings, value in settings.audioModulateSaturation(value) },
                sceneValue: \SceneState.color.colorSchemeSaturation,
                playback: ParameterPlaybackBinding(
                    base: \.animationBaseSaturation, manual: \.manualOffsetSaturation, audio: \.audioOffsetSaturation,
                    isActive: { $0.sceneDrivesSaturation }))),

        RenderParameterDescriptor(
            spec: ControlCatalog.safetyBubbleRadius,
            music: MusicFacet(category: .geometry, defaultSource: .composite, defaultResponseCurve: .drift, hasFlashingRisk: false),
            settings: SettingsBinding(
                read: { $0.safetyBubbleRadius },
                write: { settings, value in settings.audioModulateSafetyBubbleRadius(value) },
                sceneValue: \SceneState.safetyBubble.radius)),

        RenderParameterDescriptor(
            spec: ControlCatalog.gradientOffset,
            music: MusicFacet(category: .color, defaultSource: .composite, defaultResponseCurve: .drift, hasFlashingRisk: false),
            settings: SettingsBinding(
                read: { $0.gradientOffset },
                write: { settings, value in settings.audioModulateGradientOffset(value) },
                sceneValue: \SceneState.color.gradientState.gradient.offset)),

        RenderParameterDescriptor(
            spec: ControlCatalog.foldSeamIntensity,
            music: MusicFacet(category: .light, defaultSource: .beat, defaultResponseCurve: .pulse, hasFlashingRisk: true),
            settings: SettingsBinding(
                read: { $0.foldSeamEffect.intensity },
                write: { settings, value in settings.audioModulateLighting(\.foldSeamEffect.intensity, spec: ControlCatalog.foldSeamIntensity, value) },
                sceneValue: \SceneState.lighting.foldSeamEffect.intensity)),

        RenderParameterDescriptor(
            spec: ControlCatalog.foldSeamSharpness,
            music: MusicFacet(category: .light, defaultSource: .mid, defaultResponseCurve: .drift, hasFlashingRisk: false),
            settings: SettingsBinding(
                read: { $0.foldSeamEffect.sharpness },
                write: { settings, value in settings.audioModulateLighting(\.foldSeamEffect.sharpness, spec: ControlCatalog.foldSeamSharpness, value) },
                sceneValue: \SceneState.lighting.foldSeamEffect.sharpness)),

        RenderParameterDescriptor(
            spec: ControlCatalog.kaleidoscopeSegments,
            music: MusicFacet(category: .light, defaultSource: .bass, defaultResponseCurve: .drift, hasFlashingRisk: false),
            settings: SettingsBinding(
                read: { $0.kaleidoscopeSegments },
                write: { settings, value in settings.audioModulateLighting(\.kaleidoscopeSegments, spec: ControlCatalog.kaleidoscopeSegments, value) },
                sceneValue: \SceneState.lighting.kaleidoscopeSegments)),

        RenderParameterDescriptor(
            spec: ControlCatalog.kaleidoscopeRotation,
            music: MusicFacet(category: .light, defaultSource: .composite, defaultResponseCurve: .drift, hasFlashingRisk: false),
            settings: SettingsBinding(
                read: { $0.kaleidoscopeRotation },
                write: { settings, value in settings.audioModulateLighting(\.kaleidoscopeRotation, spec: ControlCatalog.kaleidoscopeRotation, value) },
                sceneValue: \SceneState.lighting.kaleidoscopeRotation)),

        RenderParameterDescriptor(
            spec: ControlCatalog.kaleidoscopeSpin,
            music: MusicFacet(category: .light, defaultSource: .treble, defaultResponseCurve: .drift, hasFlashingRisk: false),
            settings: SettingsBinding(
                read: { $0.kaleidoscopeSpin },
                write: { settings, value in settings.audioModulateLighting(\.kaleidoscopeSpin, spec: ControlCatalog.kaleidoscopeSpin, value) },
                sceneValue: \SceneState.lighting.kaleidoscopeSpin)),

        RenderParameterDescriptor(
            spec: ControlCatalog.kaleidoscopeCentreX,
            music: MusicFacet(category: .light, defaultSource: .mid, defaultResponseCurve: .drift, hasFlashingRisk: false),
            settings: SettingsBinding(
                read: { $0.kaleidoscopeCentreX },
                write: { settings, value in settings.audioModulateLighting(\.kaleidoscopeCentreX, spec: ControlCatalog.kaleidoscopeCentreX, value) },
                sceneValue: \SceneState.lighting.kaleidoscopeCentreX)),

        RenderParameterDescriptor(
            spec: ControlCatalog.kaleidoscopeCentreY,
            music: MusicFacet(category: .light, defaultSource: .treble, defaultResponseCurve: .drift, hasFlashingRisk: false),
            settings: SettingsBinding(
                read: { $0.kaleidoscopeCentreY },
                write: { settings, value in settings.audioModulateLighting(\.kaleidoscopeCentreY, spec: ControlCatalog.kaleidoscopeCentreY, value) },
                sceneValue: \SceneState.lighting.kaleidoscopeCentreY)),

        RenderParameterDescriptor(
            spec: ControlCatalog.godRaysIntensity,
            music: MusicFacet(category: .light, defaultSource: .beat, defaultResponseCurve: .pulse, hasFlashingRisk: true),
            settings: SettingsBinding(
                read: { $0.godRaysIntensity },
                write: { settings, value in settings.audioModulateLighting(\.godRaysIntensity, spec: ControlCatalog.godRaysIntensity, value) },
                sceneValue: \SceneState.lighting.godRaysIntensity)),

        RenderParameterDescriptor(
            spec: ControlCatalog.godRaysDecay,
            music: MusicFacet(category: .light, defaultSource: .mid, defaultResponseCurve: .drift, hasFlashingRisk: false),
            settings: SettingsBinding(
                read: { $0.godRaysDecay },
                write: { settings, value in settings.audioModulateLighting(\.godRaysDecay, spec: ControlCatalog.godRaysDecay, value) },
                sceneValue: \SceneState.lighting.godRaysDecay)),

        RenderParameterDescriptor(
            spec: ControlCatalog.godRaysLength,
            music: MusicFacet(category: .light, defaultSource: .bass, defaultResponseCurve: .drift, hasFlashingRisk: false),
            settings: SettingsBinding(
                read: { $0.godRaysLength },
                write: { settings, value in settings.audioModulateLighting(\.godRaysLength, spec: ControlCatalog.godRaysLength, value) },
                sceneValue: \SceneState.lighting.godRaysLength)),

        RenderParameterDescriptor(
            spec: ControlCatalog.iterationGlowIntensity,
            music: MusicFacet(category: .light, defaultSource: .beat, defaultResponseCurve: .pulse, hasFlashingRisk: true),
            settings: SettingsBinding(
                read: { $0.iterationGlowValue(0, default: ControlCatalog.iterationGlowIntensity.defaultValue) },
                write: { settings, value in settings.audioModulateIterationGlow(0, spec: ControlCatalog.iterationGlowIntensity, value) })),

        RenderParameterDescriptor(
            spec: ControlCatalog.sphereProjectionBlend,
            music: MusicFacet(category: .geometry, defaultSource: .composite, defaultResponseCurve: .drift, hasFlashingRisk: false),
            settings: SettingsBinding(
                read: { $0.sphereProjectionBlend },
                write: { settings, value in settings.audioModulateSphereProjectionBlend(value) },
                sceneValue: \SceneState.display.sphereProjectionBlend)),

        RenderParameterDescriptor(
            spec: ControlCatalog.sphereProjectionRadius,
            music: MusicFacet(category: .geometry, defaultSource: .bass, defaultResponseCurve: .drift, hasFlashingRisk: false),
            settings: SettingsBinding(
                read: { $0.sphereProjectionRadius },
                write: { settings, value in settings.audioModulateSphereProjectionRadius(value) },
                sceneValue: \SceneState.display.sphereProjectionRadius)),

        RenderParameterDescriptor(
            spec: ControlCatalog.spaceWarpStrength,
            music: nil,
            settings: SettingsBinding(
                read: { $0.spaceWarpStrength },
                write: { settings, value in settings.audioModulateSpaceWarpStrength(value) })),

        RenderParameterDescriptor(
            spec: ControlCatalog.spaceWarpOriginX,
            music: nil,
            settings: SettingsBinding(
                read: { $0.spaceWarpParam1 },
                write: { settings, value in settings.audioModulateSpaceWarpOriginX(value) })),

        RenderParameterDescriptor(
            spec: ControlCatalog.spaceWarpOriginY,
            music: nil,
            settings: SettingsBinding(
                read: { $0.spaceWarpParam2 },
                write: { settings, value in settings.audioModulateSpaceWarpOriginY(value) })),

        RenderParameterDescriptor(
            spec: ControlCatalog.spaceWarpOriginZ,
            music: nil,
            settings: SettingsBinding(
                read: { $0.spaceWarpParam3 },
                write: { settings, value in settings.audioModulateSpaceWarpOriginZ(value) })),
    ]
    static let byID = Dictionary(uniqueKeysWithValues: descriptors.map { ($0.id, $0) })
}
