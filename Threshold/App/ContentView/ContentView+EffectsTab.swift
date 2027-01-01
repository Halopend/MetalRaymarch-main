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
                    case .look(.surface):
                        sceneShadersContent
                    case .look(.lights):
                        lightAnimationContent
                    case .look(.atmosphere):
                        dynamicPresetDisclosure
                        atmosphereContent
                    case .look(.colorCycling):
                        dynamicPresetDisclosure
                        colorCycleBanner
                        sceneColorCycleContent
                    case .look(.motion):
                        // A zoom that runs by itself is motion, so it sits
                        // here with rotation and the rail, not on View.
                        infiniteZoomControls
                        cyclingMotionContent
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
            range: range, enabled: .constant(true), onChanged: {}, showToggle: false, allowsRangeOverride: false)
    }

    private func surfaceLightingToggle(_ title: LocalizedStringKey, keyPath: WritableKeyPath<DisplayConfig, Bool>) -> some View {
        Toggle(title, isOn: Binding(
            get: { cache.display[keyPath: keyPath] },
            set: { value in
                cache.display[keyPath: keyPath] = value
                var config = appModel.renderSettings.displayConfig
                config[keyPath: keyPath] = value
                appModel.renderSettings.displayConfig = config
            }))
            .font(.subheadline)
    }

    private var selectedLightAnimation: LightingMode {
        cache.display.lightingMode == .simple ? .staticLight : cache.display.lightingMode
    }

    /// What colours each surface. What colours the air is on the Atmosphere page.
    private var sceneShadersContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            SurfaceEffectsControls(appModel: appModel)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var lightAnimationContent: some View {
        VStack(alignment: .leading, spacing: 12) {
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
                } else {
                    surfaceLightingSlider("Spotlight Direction", keyPath: \.scene.lights.spotAzimuth, range: -180...180)
                    surfaceLightingSlider("Spotlight Height", keyPath: \.scene.lights.spotElevation, range: -90...90)
                }
                surfaceLightingSlider("Spotlight Warmth", keyPath: \.scene.lights.spotWarmth, range: -1...1)
                surfaceLightingSlider("Spotlight Size", keyPath: \.scene.lights.spotSize, range: 0...1)
                Text("Size is how large shiny surface effects such as Metallic show the spotlight. Standard shading ignores it.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                surfaceLightingToggle("Spotlight Follows Camera", keyPath: \.scene.lights.spotFollowsCamera)
                Divider()
                Label("Sun", systemImage: "sun.max")
                    .font(.headline)
                surfaceLightingSlider("Sun Direction", keyPath: \.scene.lights.sunAzimuth, range: -180...180)
                surfaceLightingSlider("Sun Height", keyPath: \.scene.lights.sunElevation, range: -90...90)
                surfaceLightingSlider("Sun Strength", keyPath: \.scene.lights.sunStrength, range: 0...3)
                surfaceLightingToggle("Sun Follows Camera", keyPath: \.scene.lights.sunFollowsCamera)
                Text("A light that follows the camera stays where it is on screen as you turn. Otherwise it stays with the scene.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if appModel.renderSettings.surfaceEffect.effect?.sourceHash == BundledSurfaceEffects.simple.sourceHash {
                    Text("Simple uses a fixed light. Choose Standard on the Shaders page to see moving and audio-reactive lights.")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .moduleCard(.blue)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Color cycling

    private struct ActiveColorCycle: Identifiable {
        let id: String
        let name: String
    }

    private var activeColorCycles: [ActiveColorCycle] {
        var cycles: [ActiveColorCycle] = []
        if cache.lighting.fogEffect.hueRotateEnabled {
            cycles.append(.init(id: "fog", name: String(localized: "Fog Tint")))
        }
        if cache.lighting.gradientCycleEffect.enabled {
            cycles.append(.init(id: "gradient", name: String(localized: "Gradient")))
        }
        if cache.lighting.hueRotationEffect.enabled {
            cycles.append(.init(id: "hue", name: String(localized: "Whole-Image Hue")))
        }
        if cache.lighting.pulseEffect.enabled {
            cycles.append(.init(id: "pulse", name: String(localized: "Brightness Pulse")))
        }
        for modulator in cache.lighting.modulators where modulator.isActive {
            cycles.append(.init(id: "wave.\(modulator.target.rawValue)",
                                name: String(localized: "\(modulator.target.displayName) Wave")))
        }
        return cycles
    }

    /// What is cycling right now, and the master speed that scales all of it
    /// (was Color Shift Speed on the Color Cycling page).
    private var colorCycleBanner: some View {
        VStack(alignment: .leading, spacing: 6) {
            let cycles = activeColorCycles
            HStack(spacing: 6) {
                Image(systemName: "arrow.triangle.2.circlepath")
                    .foregroundStyle(cycles.isEmpty ? Color.secondary : Color.accentColor)
                Text(cycles.isEmpty
                     ? String(localized: "Nothing is cycling")
                     : String(localized: "\(cycles.count) cycling"))
                    .font(.subheadline.weight(.medium))
                Spacer()
            }
            if !cycles.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(cycles) { cycle in
                            Text(cycle.name)
                                .font(.caption)
                                .padding(.horizontal, 8).padding(.vertical, 3)
                                .background(Capsule().fill(Color.accentColor.opacity(0.15)))
                        }
                    }
                }
            }
            CatalogSliderRow(spec: ControlCatalog.lightVariationRate, cache: cache,
                             label: "Cycle Speed", icon: "tortoise.fill",
                             valueFormat: { "\(Int(($0 * 100).rounded()))%" })
            Text("Tap a cycle button to animate that value. Fog, Glow and Bloom have theirs on the Atmosphere page. Cycle Speed scales every colour cycle together; 0% holds the colours steady.")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .moduleCard(.teal)
    }

    /// A row with a trailing cycle button, or an equal gap where the value
    /// cannot cycle yet, so the rows stay aligned.
    private func cycleRow<Row: View, Popover: View>(
        _ title: String, isActive: Bool, cycles: Bool = true,
        @ViewBuilder row: () -> Row, @ViewBuilder popover: @escaping () -> Popover
    ) -> some View {
        HStack(spacing: 8) {
            row()
            if cycles {
                EffectCycleButton(title: title, isActive: isActive, content: popover)
            } else {
                Color.clear.frame(width: EffectCycleButton<EmptyView>.width, height: 1)
            }
        }
    }

    /// Everything between the eye and the surfaces, in the order it applies: fog, glow, then the scene's own files. Each
    /// shows the controls its file declares. Bloom works on the finished colours, so it comes last.
    private var atmosphereContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            AtmosphereCard(name: "Fog", icon: "cloud.fog.fill", enabled: applied(\.lighting.fogEffect.enabled) { $0.commitFogEffect() }) {
                EffectCycleButton(title: String(localized: "Fog"),
                                  isActive: cache.lighting.fogEffect.hueRotateEnabled || cache.lighting.modulators.active(for: .fog) != nil) {
                    Text("Tint Hue").font(.subheadline.weight(.medium))
                    CatalogSpinDialRow(spec: ControlCatalog.fogHueRotationSpeed, cache: cache, label: "Hue Speed", icon: "cloud.fog.fill",
                        enabled: cacheBinding(\.lighting.fogEffect.hueRotateEnabled), showToggle: true)
                    Text("Turns the Fog tint around the colour wheel, separately from Whole-Image Hue. A vivid tint shows it best.")
                        .font(.caption2).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Divider()
                    Text("Amount").font(.subheadline.weight(.medium))
                    modulatorControls(.fog)
                }
            } controls: {
                builtInAtmosphere(EngineAtmospheres.fog, spec: ControlCatalog.fog, musicTargetID: ParameterTargetID.Effect.fog,
                                  icon: "cloud.fog.fill", color: applied(\.lighting.fogEffect.color) { $0.commitFogEffect() },
                                  more: [4: applied(\.lighting.fogEffect.rangeStart) { $0.commitFogEffect() },
                                         5: applied(\.lighting.fogEffect.rangeEnd) { $0.commitFogEffect() }])
                Text("Depth Range sets where fog begins and where it hides everything. More Density brings both closer.")
                    .font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                zoomFogToggle
            }
            AtmosphereCard(name: "Glow", icon: "light.max", enabled: applied(\.lighting.glowEffect.enabled) { $0.commitGlowEffect() }) {
                EffectCycleButton(title: String(localized: "Glow"), isActive: cache.lighting.modulators.active(for: .glow) != nil) { modulatorControls(.glow) }
            } controls: {
                builtInAtmosphere(EngineAtmospheres.glow, spec: ControlCatalog.glow, musicTargetID: ParameterTargetID.Effect.glow,
                                  icon: "light.max", color: applied(\.lighting.glowEffect.color) { $0.commitGlowEffect() })
                glowFogToggle
            }
            AtmosphereEffectControls(appModel: appModel)
            cycleRow(String(localized: "Bloom"), isActive: cache.lighting.modulators.active(for: .bloom) != nil) {
                CatalogSliderRow(spec: ControlCatalog.bloom, cache: cache, label: "Bloom", icon: "sun.max.fill",
                    enabled: cacheBinding(\.lighting.bloomEffect.enabled), showToggle: true,
                    musicTargetID: ParameterTargetID.Effect.bloom, pairedColor: cacheBinding(\.lighting.bloomEffect.color))
            } popover: { modulatorControls(.bloom) }
            .moduleCard(.orange)
        }
    }

    /// Whether fog keeps its distance when the scene shrinks. On Vision Pro the choice holds for every scene.
    private var zoomFogToggle: some View {
        #if os(visionOS)
        let isOn = Binding(get: { HeadsetZoomFogSwitch.shared.enabled }, set: { HeadsetZoomFogSwitch.shared.enabled = $0 })
        let explanation = Text("Keeps fog at the same distance when you zoom out. Applies to every scene.")
        #else
        let isOn = Binding(get: { cache.quality.zoomFogCompensationEnabled },
                           set: { appModel.controlAccessService.writeToggle($0, to: ControlID("toggle.quality.zoomFog")) })
        let explanation = Text("Keeps fog at the same distance when you zoom out.")
        #endif
        return Toggle(isOn: isOn) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Zoom Compensation").font(.subheadline)
                explanation.font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .toggleStyle(.switch)
        .compactSwitchSize()
    }

    private var glowFogToggle: some View {
        Toggle(isOn: applied(\.lighting.glowEffect.fadesWithFog) { $0.commitGlowEffect() }) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Fade with Fog").font(.subheadline)
                Text("Distant glow fades as fog hides the shapes around it. Needs Fog and the Verified Engine.")
                    .font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .toggleStyle(.switch)
        .compactSwitchSize()
    }

    /// A control's value that reaches the scene as soon as it changes.
    private func applied<Value>(_ keyPath: ReferenceWritableKeyPath<ControlStateStore, Value>, commit: @escaping (ControlStateStore) -> Void) -> Binding<Value> {
        Binding(get: { cache[keyPath: keyPath] }, set: { cache[keyPath: keyPath] = $0; commit(cache) })
    }

    /// Fog or glow by its file's own designations. Its first parameter is the amount, which keeps the slider that music and
    /// waves already know, and the next three are its colour. `more` holds any others by index.
    @ViewBuilder
    private func builtInAtmosphere(_ file: EmbeddedFormula?, spec: ControlSpec, musicTargetID: String, icon: String,
                                   color: Binding<SIMD3<Float>>, more: [Int: Binding<Float>] = [:]) -> some View {
        if let file {
            EffectControlLayoutView(effect: file, value: { index in
                (1...3).contains(index)
                    ? Binding(get: { color.wrappedValue[index - 1] }, set: { color.wrappedValue[index - 1] = $0 })
                    : more[index] ?? .constant(0)   // the amount has its own row
            }) { parameter in
                CatalogSliderRow(spec: spec, cache: cache, label: parameter.name, icon: icon, musicTargetID: musicTargetID)
            }
        } else {
            CatalogSliderRow(spec: spec, cache: cache, label: "Amount", icon: icon, musicTargetID: musicTargetID, pairedColor: color)
        }
    }

    // MARK: - Effect modulators

    private func modulator(_ target: EffectModulator.Target) -> EffectModulator {
        cache.lighting.modulators.first { $0.target == target }
            ?? EffectModulator(target: target, enabled: false)
    }

    private func editModulator(_ target: EffectModulator.Target, _ change: (inout EffectModulator) -> Void) {
        var value = modulator(target)
        change(&value)
        value.sanitize()
        cache.lighting.modulators.removeAll { $0.target == target }
        cache.lighting.modulators.append(value)
        cache.lighting.lightingPreset = .custom
        cache.commitModulators()
    }

    private func modulatorBinding<T>(_ target: EffectModulator.Target,
                                     _ key: WritableKeyPath<EffectModulator, T>) -> Binding<T> {
        Binding(get: { modulator(target)[keyPath: key] },
                set: { value in editModulator(target) { $0[keyPath: key] = value } })
    }

    /// Wave controls for an effect amount: it swings around the slider's value.
    @ViewBuilder
    private func modulatorControls(_ target: EffectModulator.Target) -> some View {
        let current = modulator(target)
        Toggle(isOn: modulatorBinding(target, \.enabled)) {
            Text("Wave").font(.subheadline)
        }
        Picker("Shape", selection: modulatorBinding(target, \.shape)) {
            Text("Sine").tag(LFOShape.sine)
            Text("Triangle").tag(LFOShape.triangle)
            Text("Ramp").tag(LFOShape.sawtooth)
            Text("Square").tag(LFOShape.square)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .disabled(!current.enabled)
        EffectSliderRow(icon: "speedometer", label: "Speed",
            value: modulatorBinding(target, \.speed), range: EffectModulator.speedRange,
            enabled: .constant(true), onChanged: {}, showToggle: false,
            valueFormat: { String(format: "%.2f/s", locale: .current, $0) }, allowsRangeOverride: false)
            .disabled(!current.enabled)
        EffectSliderRow(icon: "arrow.up.and.down", label: "Depth",
            value: modulatorBinding(target, \.depth), range: EffectModulator.depthRange,
            enabled: .constant(true), onChanged: {}, showToggle: false,
            valueFormat: { "±\(Int(($0 * 100).rounded()))%" }, allowsRangeOverride: false)
            .disabled(!current.enabled)
        Toggle(isOn: modulatorBinding(target, \.followsCycleSpeed)) {
            Text("Follow Cycle Speed").font(.subheadline)
        }
        .disabled(!current.enabled)
        Text("Swings \(target.displayName) around its slider value. It never turns an effect on by itself: switch it on and raise its amount first.")
            .font(.caption2).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func cycleStatusRow(_ title: LocalizedStringKey, icon: String, status: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon).font(.caption).frame(width: 16)
            Text(title).font(.subheadline)
            Spacer()
            Text(status).font(.caption).foregroundStyle(.secondary)
        }
        .frame(minHeight: 36)
    }

    /// Colour cycles that act on the whole scene rather than one effect.
    private var sceneColorCycleContent: some View {
        VStack(spacing: 4) {
            let gradient = cache.lighting.gradientCycleEffect
            cycleRow(String(localized: "Gradient"), isActive: gradient.enabled) {
                cycleStatusRow("Gradient", icon: "arrow.trianglehead.2.clockwise.rotate.90",
                               status: gradient.enabled
                                   ? (gradient.mirrorLoop ? String(localized: "Cycling, mirrored") : String(localized: "Cycling"))
                                   : String(localized: "Still"))
            } popover: {
                CatalogSpinDialRow(spec: ControlCatalog.gradientCycleSpeed, cache: cache, label: "Speed", icon: "arrow.trianglehead.2.clockwise.rotate.90",
                    enabled: cacheBinding(\.lighting.gradientCycleEffect.enabled), showToggle: true)
                Toggle(isOn: Binding(
                    get: { cache.lighting.gradientCycleEffect.mirrorLoop },
                    set: { newVal in
                        cache.lighting.gradientCycleEffect.mirrorLoop = newVal
                        cache.commitGradientCycleEffect()
                    })) {
                    Label("Mirror Loop", systemImage: AppIcons.arrowTriangle2Circlepath).font(.subheadline)
                }
                .disabled(!cache.lighting.gradientCycleEffect.enabled)
                Text("Slides the colours along the gradient. Mirror runs forward then back instead of wrapping.")
                    .font(.caption2).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Divider().padding(.leading, 24)
            let hue = cache.lighting.hueRotationEffect
            cycleRow(String(localized: "Whole-Image Hue"), isActive: hue.enabled) {
                cycleStatusRow("Whole-Image Hue", icon: "paintpalette.fill",
                               status: hue.enabled ? String(localized: "Rotating") : String(localized: "Still"))
            } popover: {
                CatalogSpinDialRow(spec: ControlCatalog.hueSpeed, cache: cache, label: "Speed", icon: "paintpalette.fill",
                    enabled: cacheBinding(\.lighting.hueRotationEffect.enabled), showToggle: true)
                CatalogSliderRow(spec: ControlCatalog.hueRotationIntensity, cache: cache, label: "Amount", icon: "circle.lefthalf.filled",
                    enabled: cacheBinding(\.lighting.hueRotationEffect.enabled))
            }
            Divider().padding(.leading, 24)
            let pulse = cache.lighting.pulseEffect
            cycleRow(String(localized: "Brightness"), isActive: pulse.enabled) {
                cycleStatusRow("Brightness", icon: "waveform.path.ecg",
                               status: pulse.enabled ? String(localized: "Pulsing") : String(localized: "Steady"))
            } popover: {
                CatalogSpinDialRow(spec: ControlCatalog.pulseSpeed, cache: cache, label: "Pulse Speed", icon: "waveform.path.ecg",
                    enabled: cacheBinding(\.lighting.pulseEffect.enabled), showToggle: true, tint: .purple)
                CatalogSliderRow(spec: ControlCatalog.pulseAmount, cache: cache, label: "Depth", icon: "waveform.path",
                    enabled: cacheBinding(\.lighting.pulseEffect.enabled))
            }
        }
        .moduleCard(.blue)
    }

    private var cyclingMotionContent: some View {
        VStack(spacing: 12) {
            orbitControls
            if cache.fractalType.supports(.linearRail) {
                linearRailControls
            }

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
                        CatalogSpinDialRow(spec: ControlCatalog.polarRotationSpeed, cache: cache, label: "Speed", icon: "gauge.with.dots.needle.50percent", tint: .green)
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
                    Text(mode.rawValue.localizedDisplay).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            Text(cache.orbitMode == .origin
                 ? "Rotates around the scene origin."
                 : "Turns the view in place without moving through the scene.")
                .font(.caption).foregroundStyle(.secondary)
            SpinDialRow(icon: "arrow.triangle.2.circlepath", label: "Angular Speed",
                        value: $orbitAngularSpeed, range: 0...1, tint: .green)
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
            value: value, range: range, enabled: .constant(true), onChanged: {}, showToggle: false, allowsRangeOverride: false)
    }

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
            CatalogSpinDialRow(spec: ControlCatalog.linearRailSpeed, cache: cache, label: "Rail Speed", icon: "point.3.connected.trianglepath.dotted",
                enabled: cacheBinding(\.lighting.linearRailEffect.enabled),
                showToggle: true)
            if cache.lighting.linearRailEffect.enabled {
                CatalogSliderRow(spec: ControlCatalog.linearRailAmplitude, cache: cache, label: "Rail Reach", icon: "arrow.up.left.and.arrow.down.right")
                CatalogSliderRow(spec: ControlCatalog.linearRailMultiplier, cache: cache, label: "Harmonic", icon: "waveform")
                CatalogSliderRow(spec: ControlCatalog.linearRailOrbitAmount, cache: cache, label: "Orbit", icon: "circle.dotted")
                if cache.lighting.linearRailEffect.orbitAmount > 0.0001 {
                    CatalogSpinDialRow(spec: ControlCatalog.linearRailOrbitSpeed, cache: cache, label: "Orbit Speed", icon: "arrow.triangle.2.circlepath")
                }
            }
        }
        .moduleCard(.indigo)
    }

    /// Presets set fog, glow and bloom together with the colour cycles, so
    /// both of those pages offer them.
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
