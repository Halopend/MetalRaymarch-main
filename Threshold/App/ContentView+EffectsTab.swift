//
//  ContentView+EffectsTab.swift
//  Threshold
//
//  Effects tab UI extracted from ContentView.swift (Phase C refactor).
//  Stored properties remain on the main `ContentView` struct.
//

import SwiftUI

extension ContentView {
    // ═══════════════════════════════════════════════════════════════════════════
    // MARK: - Effects Tab
    // ═══════════════════════════════════════════════════════════════════════════
    
    var effectsTabContent: some View {
        VStack(spacing: 0) {
            ScrollView(.vertical, showsIndicators: true) {
                VStack(alignment: .leading, spacing: 12) {
                    switch currentRoute {
                    case .look(.surface): surfaceEffectsContent
                    case .look(.atmosphere): effectsStaticContent
                    case .look(.motion): effectsDynamicContent
                    default: EmptyView()
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16).padding(.vertical, 8)
            }
        }
    }
    
    private func surfaceLightingSlider(_ title: String, keyPath: WritableKeyPath<DisplayConfig, Float>, range: ClosedRange<Float>) -> some View {
        EffectSliderRow(icon: "lightbulb", label: title,
            value: Binding(
                get: { cache.display[keyPath: keyPath] },
                set: { value in
                    cache.display[keyPath: keyPath] = value
                    var config = appModel.renderSettings.displayConfig
                    config[keyPath: keyPath] = value
                    appModel.renderSettings.displayConfig = config
                }),
            range: range, enabled: .constant(true), onChanged: {}, showToggle: false)
    }

    private var selectedLightAnimation: LightingMode {
        cache.display.lightingMode == .simple ? .staticLight : cache.display.lightingMode
    }

    private var surfaceEffectsContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            SurfaceEffectsControls(appModel: appModel)
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Label("Light Animation", systemImage: "lightbulb")
                        .font(.headline)
                    Spacer(minLength: 8)
                    Menu {
                        // Simple is a surface shader now; all four scene-light
                        // behaviors remain independently available.
                        ForEach(LightingMode.allCases.filter { $0 != .simple }, id: \.self) { mode in
                            Button {
                                // Freeze a legacy Simple surface before changing the light animation.
                                appModel.renderSettings.surfaceEffect = appModel.renderSettings.surfaceEffect
                                cache.display.surfaceEffect = appModel.renderSettings.surfaceEffect
                                cache.display.lightingMode = mode
                                cache.push(\.lightingMode, value: mode)
                            } label: {
                                if selectedLightAnimation == mode {
                                    Label(mode.displayName, systemImage: "checkmark")
                                } else {
                                    Text(mode.displayName)
                                }
                            }
                        }
                    } label: {
                        Text(selectedLightAnimation.displayName)
                    }
                    .accessibilityLabel("Light Animation")
                    .accessibilityValue(selectedLightAnimation.displayName)
                }
                Text(selectedLightAnimation.description)
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                surfaceLightingSlider("Spotlight Brightness", keyPath: \.spotlightBrightness, range: 0...3)
                if selectedLightAnimation != .staticLight {
                    surfaceLightingSlider("Movement Speed", keyPath: \.lightMotionSpeed, range: 0...3)
                }
                if appModel.renderSettings.surfaceEffect.effect?.sourceHash == BundledSurfaceEffects.simple.sourceHash {
                    Text("Simple uses a fixed light. Choose Standard above to see moving and audio-reactive lights.")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .moduleCard(.blue)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var effectsStaticContent: some View {
        CatalogSliderGroup(rows: [
            CatalogSliderRow(spec: ControlCatalog.glow, cache: cache, label: "Glow", icon: "light.max",
                enabled: cacheBinding(\.lighting.glowEffect.enabled), showToggle: true,
                musicTargetID: ParameterTargetID.Effect.glow, pairedColor: cacheBinding(\.lighting.glowEffect.color)),
            CatalogSliderRow(spec: ControlCatalog.bloom, cache: cache, label: "Bloom", icon: "sun.max.fill",
                enabled: cacheBinding(\.lighting.bloomEffect.enabled), showToggle: true,
                musicTargetID: ParameterTargetID.Effect.bloom, pairedColor: cacheBinding(\.lighting.bloomEffect.color)),
            CatalogSliderRow(spec: ControlCatalog.fog, cache: cache, label: "Fog", icon: "cloud.fog.fill",
                enabled: cacheBinding(\.lighting.fogEffect.enabled), showToggle: true,
                musicTargetID: ParameterTargetID.Effect.fog, pairedColor: cacheBinding(\.lighting.fogEffect.color))
        ])
        .moduleCard(.orange)
    }

    private var effectsDynamicContent: some View {
        VStack(spacing: 12) {
            dynamicPresetDisclosure

            Picker("Cycling Controls", selection: $cyclingShowsMotion) {
                Text("Motion").tag(true)
                Text("Colour & Light").tag(false)
            }
            .pickerStyle(.segmented)

            if cyclingShowsMotion {
                cyclingMotionContent
            } else {
                cyclingColourContent
            }
        }
    }

    private var cyclingColourContent: some View {
        VStack(spacing: 12) {
            lightVariationControls

            // ── Color Animation ──
            VStack(spacing: 4) {
                CatalogSliderRow(spec: ControlCatalog.gradientCycleSpeed, cache: cache, label: "Gradient Cycle", icon: "arrow.trianglehead.2.clockwise.rotate.90",
                    enabled: cacheBinding(\.lighting.gradientCycleEffect.enabled),
                    showToggle: true)
                if cache.lighting.gradientCycleEffect.enabled {
                    HStack(spacing: 8) {
                        Image(systemName: AppIcons.arrowTriangle2Circlepath)
                            .font(.caption)
                            .frame(width: 16)
                        Text("Mirror Loop")
                            .font(.subheadline)
                            .frame(width: 135, alignment: .leading)
                            .lineLimit(1)
                        Spacer()
                        Toggle("", isOn: Binding(
                            get: { cache.lighting.gradientCycleEffect.mirrorLoop },
                            set: { newVal in
                                cache.lighting.gradientCycleEffect.mirrorLoop = newVal
                                cache.commitGradientCycleEffect()
                            }))
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .controlSize(.mini)
                    }
                    .frame(height: 32)
                }
                Divider().padding(.leading, 159)
                CatalogSliderRow(spec: ControlCatalog.hueSpeed, cache: cache, label: "Hue Rotation", icon: "paintpalette.fill",
                    enabled: cacheBinding(\.lighting.hueRotationEffect.enabled),
                    showToggle: true)
                CatalogSliderRow(spec: ControlCatalog.hueRotationIntensity, cache: cache, label: "Hue Intensity", icon: "circle.lefthalf.filled",
                    enabled: cacheBinding(\.lighting.hueRotationEffect.enabled))
                Divider().padding(.leading, 159)
                CatalogSliderRow(spec: ControlCatalog.fogHueRotationSpeed, cache: cache, label: "Fog Hue Cycle", icon: "cloud.fog.fill",
                    enabled: cacheBinding(\.lighting.fogEffect.hueRotateEnabled),
                    showToggle: true)
                if cache.lighting.fogEffect.hueRotateEnabled {
                    Text("Cycles the Fog Tint's hue over time, separate from Hue Rotation. Pick a vivid Fog Tint in the Static tab to see it.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.leading, 24)
                }
            }
            .moduleCard(.blue)
            
            CatalogSliderGroup(rows: [
                CatalogSliderRow(spec: ControlCatalog.pulseSpeed, cache: cache, label: "Pulse Speed", icon: "waveform.path.ecg",
                    enabled: cacheBinding(\.lighting.pulseEffect.enabled), showToggle: true),
                CatalogSliderRow(spec: ControlCatalog.pulseAmount, cache: cache, label: "Pulse Amount", icon: "waveform.path",
                    enabled: cacheBinding(\.lighting.pulseEffect.enabled))
            ], dividers: false)
            .moduleCard(.purple)
        }
    }

    private var cyclingMotionContent: some View {
        VStack(spacing: 12) {
            orbitControls
            effectSizeAndDefinitionControls
            linearRailControls

            // ── Polar Rotation (fractal-specific) ──
            if cache.fractalType.supports(.polarRotation) {
                VStack(spacing: 8) {
                    HStack {
                        Label("Polar Rotation", systemImage: AppIcons.arrowTriangleheadCounterclockwiseRotate90)
                            .font(.subheadline.weight(.medium))
                        Spacer()
                        Picker("", selection: Binding(
                            get: { cache.lighting.polarRotationEffect.direction },
                            set: { newDir in
                                cache.lighting.polarRotationEffect.direction = newDir
                                cache.push(\.polarRotationEffect, value: cache.lighting.polarRotationEffect)
                            }
                        )) {
                            ForEach(PolarRotationDirection.allCases, id: \.self) { dir in
                                Label(dir.label, systemImage: dir.icon).tag(dir)
                            }
                        }
                        .pickerStyle(.segmented)
                        .frame(maxWidth: 180)
                    }
                    if cache.lighting.polarRotationEffect.enabled {
                        CatalogSliderRow(spec: ControlCatalog.polarRotationSpeed, cache: cache, label: "Speed", icon: "gauge.with.dots.needle.50percent")
                    }
                }
                .moduleCard(.green)
                .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
        }
    }

    private var orbitControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle("Auto Rotation", isOn: Binding(
                get: { cache.orbitEnabled },
                set: { cache.setOrbitEnabled($0) }
            ))
            Picker("Rotation Mode", selection: Binding(
                get: { cache.orbitMode },
                set: { cache.setOrbitMode($0) }
            )) {
                ForEach(RenderSettings.OrbitMode.allCases, id: \.self) { mode in
                    Text(mode.rawValue).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            Text(cache.orbitMode == .origin
                 ? "Rotates around the scene origin."
                 : "Turns the view in place without moving through the scene.")
                .font(.caption).foregroundStyle(.secondary)
            orbitSlider("Angular Speed", value: $orbitAngularSpeed, range: 0...1)
                .onChange(of: orbitAngularSpeed) { _, value in appModel.renderSettings.orbitSpeed = value }
            orbitSlider("Random Wander", value: $orbitRandomWander, range: 0...1)
                .onChange(of: orbitRandomWander) { _, value in appModel.renderSettings.orbitWander = value }
                .disabled(orbitBeatReactive)
            Toggle("Change direction on beat", isOn: $orbitBeatReactive)
                .onChange(of: orbitBeatReactive) { _, value in appModel.renderSettings.orbitBeatReactive = value }
            orbitSlider("Damping", value: $orbitMomentumDamping, range: 0.1...8)
                .onChange(of: orbitMomentumDamping) { _, value in appModel.renderSettings.orbitDamping = value }
            Text("Wander changes the rotation axis; higher damping makes momentum change more slowly. Pauses during dragging and keyframe playback.")
                .font(.caption2).foregroundStyle(.secondary)
        }
        .moduleCard(.green)
        .onAppear {
            orbitAngularSpeed = appModel.renderSettings.orbitSpeed
            orbitRandomWander = appModel.renderSettings.orbitWander
            orbitMomentumDamping = appModel.renderSettings.orbitDamping
            orbitBeatReactive = appModel.renderSettings.orbitBeatReactive
        }
    }

    private func orbitSlider(_ title: String, value: Binding<Float>, range: ClosedRange<Float>) -> some View {
        EffectSliderRow(icon: "arrow.triangle.2.circlepath", label: title,
            value: value, range: range, enabled: .constant(true), onChanged: {}, showToggle: false)
    }

    /// Master "calm" control — scales how fast all time-based color animation
    /// (hue rotation, gradient cycle, pulse) shifts, so the user can dial back
    /// fast/intense colour sweeping without disabling individual effects.
    private var lightVariationControls: some View {
        VStack(spacing: 6) {
            HStack {
                Label("Color Shift Speed", systemImage: AppIcons.paintpaletteFill)
                    .font(.subheadline.weight(.medium))
                Spacer()
                Text("\(Int((cache.lighting.lightVariationRate * 100).rounded()))%")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            CatalogSliderRow(spec: ControlCatalog.lightVariationRate, cache: cache, label: "Color Shift", icon: "tortoise.fill")
            Text("Master speed for colour shifting — scales hue rotation, gradient cycle, and pulse together across every preset. Starts at a calm 50%; raise it for intense looks, drop to 0% to hold the colours steady.")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .moduleCard(.teal)
    }

    /// Display controls for the animated visual itself. These live beside the
    /// periodic/chaotic effect controls so users can tune the feature's scale
    /// and legibility without jumping to another tab.
    private var effectSizeAndDefinitionControls: some View {
        VStack(spacing: 8) {
            HStack {
                Label("Visual", systemImage: "viewfinder")
                    .font(.subheadline.weight(.medium))
                Spacer()
                Text(String(format: "%.2f×", cache.liveDetailScale))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            EffectSliderRow(
                icon: "arrow.up.left.and.arrow.down.right",
                label: "Size",
                value: Binding(
                    get: { cache.liveDetailScale },
                    set: { newValue in
                        let clamped = max(0.05, min(20.0, newValue))
                        appModel.renderSettings.detailScale = clamped
                        appModel.renderSettings.targetDetailScale = clamped
                        cache.liveDetailScale = clamped
                    }
                ),
                range: 0.05...20.0,
                enabled: .constant(true),
                onChanged: {},
                showToggle: false
            )

            #if os(visionOS)
            EffectSliderRow(
                icon: "sparkles",
                label: "Definition",
                value: Binding(
                    get: { cache.quality.renderQuality },
                    set: { newValue in
                        let snapped = (newValue * 20).rounded() / 20
                        cache.quality.renderQuality = snapped
                        cache.push(\.renderQuality, value: snapped)
                    }
                ),
                range: QualityConfig.visionMinRenderQuality...QualityConfig.visionMaxRenderQuality,
                enabled: .constant(true),
                onChanged: {},
                showToggle: false
            )
            #else
            EffectSliderRow(
                icon: "sparkles",
                label: "Definition",
                value: Binding(
                    get: { cache.quality.resolutionScale },
                    set: { newValue in
                        let clamped = ControlCatalog.resolutionScale.clamp(newValue)
                        // Temporal/scaler construction is keyed by input size.
                        // Use coarse interaction steps so a drag cannot churn a
                        // fresh configuration for every pointer pixel, while still
                        // preserving the platform's exact minimum.
                        let coarse = (clamped * 20).rounded() / 20
                        let minimum = ControlCatalog.resolutionScale.range.lowerBound
                        let snapped = clamped < (minimum * 20).rounded(.up) / 20
                            ? minimum
                            : coarse
                        cache.quality.resolutionScale = snapped
                        cache.push(\.resolutionScale, value: snapped)
                    }
                ),
                range: ControlCatalog.resolutionScale.range,
                enabled: .constant(true),
                onChanged: {},
                showToggle: false
            )
            EffectSliderRow(
                icon: ControlCatalog.sharpenStrength.icon,
                label: ControlCatalog.sharpenStrength.name,
                value: Binding(
                    get: { cache.quality.sharpenStrength },
                    set: { newValue in
                        let snapped = (ControlCatalog.sharpenStrength.clamp(newValue) * 20).rounded() / 20
                        cache.quality.sharpenStrength = snapped
                        cache.push(\.sharpenStrength, value: snapped)
                    }
                ),
                range: ControlCatalog.sharpenStrength.range,
                enabled: .constant(true),
                onChanged: {},
                showToggle: false
            )
            upscalerPicker
            #endif

            Text("Size changes the visible zoom. Definition trades render sharpness against frame rate. Sharpen applies only to temporal upscaling.")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .moduleCard(.purple)
    }

    #if !os(visionOS)
    /// Which upscaler fills the window when Definition is below full size,
    /// with a plain description and the path actually in use this frame
    /// (it can differ: MetalFX falls back to Basic below 33% or while it builds).
    private var upscalerPicker: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Label("Upscaler", systemImage: "arrow.up.left.and.arrow.down.right")
                    .font(.subheadline.weight(.medium))
                Spacer()
                Picker("", selection: Binding(
                    get: { cache.quality.upscalerMode },
                    set: { mode in
                        cache.quality.upscalerMode = mode
                        cache.push(\.upscalerMode, value: mode)
                    }
                )) {
                    ForEach(ViewportUpscalerMode.allCases, id: \.self) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
            }
            Text(cache.quality.upscalerMode.summary)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text("Now using: \(appModel.renderMetrics.upscalerPath)")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
    #endif

    private var linearRailControls: some View {
        VStack(spacing: 8) {
            HStack {
                Label("Linear Rail", systemImage: AppIcons.arrowLeftAndRight)
                    .font(.subheadline.weight(.medium))
                Spacer()
                Picker("", selection: Binding(
                    get: { cache.lighting.linearRailEffect.axis },
                    set: { axis in
                        cache.lighting.linearRailEffect.axis = axis
                        cache.commitLinearRailEffect()
                    }
                )) {
                    ForEach(LinearRailAxis.allCases, id: \.self) { axis in
                        Text(axis.label).tag(axis)
                    }
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 230)
            }
            CatalogSliderRow(spec: ControlCatalog.linearRailSpeed, cache: cache, label: "Rail Speed", icon: "point.3.connected.trianglepath.dotted",
                enabled: cacheBinding(\.lighting.linearRailEffect.enabled),
                showToggle: true)
            if cache.lighting.linearRailEffect.enabled {
                CatalogSliderRow(spec: ControlCatalog.linearRailAmplitude, cache: cache, label: "Rail Reach", icon: "arrow.up.left.and.arrow.down.right")
                CatalogSliderRow(spec: ControlCatalog.linearRailMultiplier, cache: cache, label: "Harmonic", icon: "waveform")
                CatalogSliderRow(spec: ControlCatalog.linearRailOrbitAmount, cache: cache, label: "Orbit", icon: "circle.dotted")
                if cache.lighting.linearRailEffect.orbitAmount > 0.0001 {
                    CatalogSliderRow(spec: ControlCatalog.linearRailOrbitSpeed, cache: cache, label: "Orbit Speed", icon: "arrow.triangle.2.circlepath")
                }
            }
        }
        .moduleCard(.indigo)
    }

    private var dynamicPresetDisclosure: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Dynamic Presets", systemImage: AppIcons.sparkles)
                .font(.subheadline.weight(.medium))

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    // Edge Detection now has its own output-space controls and
                    // preset shortcut in Visualizations → Post Processing.
                    ForEach(LightingPreset.allCases.filter { $0 != .edgeDetection }, id: \.self) { preset in
                        PresetCardButton(preset: preset, isSelected: cache.lighting.lightingPreset == preset) {
                            cache.lighting.lightingPreset = preset
                            cache.push(\.lightingPreset, value: preset)
                            cache.reloadLightingEffects()
                        }
                    }
                }
                .padding(.horizontal, 4)
            }

            Text("Current: \(cache.lighting.lightingPreset.displayName)")
                .font(.caption2.weight(.medium))
                .foregroundStyle(.blue)
                .lineLimit(1)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Capsule().fill(Color.blue.opacity(0.12)))
                .frame(maxWidth: .infinity, alignment: .leading)

            if cache.lighting.lightingPreset != .custom {
                Text(cache.lighting.lightingPreset.description)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .moduleCard(.gray)
    }
}
