//
//  ContentView+FractalTab.swift
//  Threshold
//
//  Fractal tab UI extracted from ContentView.swift (Phase C refactor).
//  Stored properties and computed helpers remain on the main `ContentView` struct.
//

import SwiftUI
import simd
#if os(iOS)
import UIKit
#endif

private struct TransformationGroupBudget: Identifiable {
    let id: UUID
    let steps: Int
    let passes: Int
    let isMandelboxRecurrence: Bool

    var workPerSample: Int { steps * passes }
}

extension ContentView {
    // ═══════════════════════════════════════════════════════════════════════════
    // MARK: - Fractal Tab
    // ═══════════════════════════════════════════════════════════════════════════
    
    var fractalTabContent: some View {
        VStack(spacing: 0) {
            switch currentRoute {
            case .explore:
                FractalGridView(
                    animationManager: appModel.animationManager,
                    presetManager: appModel.presetManager,
                    activeStaticSceneID: appModel.activeResetPreset?.id,
                    libraryStore: appModel.library,
                    librarySelection: exploreLibrarySelectionBinding,
                    showsLibraryScopeMenu: !showsOuterNavigation,
                    usesListLayout: usesPortraitIPadLayout,
                    captureCurrentScene: { original in
                        var updated = FractalPreset.fromSettings(
                            appModel.renderSettings,
                            name: original.name,
                            id: original.id,
                            createdAt: original.createdAt,
                            embeddedFormula: appModel.activeEmbeddedFormula
                        )
                        updated.tags = original.tags
                        updated.platformVisibility = original.platformVisibility
                        updated.categoryPath = original.categoryPath
                        updated.jumpingOff = original.jumpingOff
                        updated.rating = original.rating
                        updated.mixedModeScene = original.mixedModeScene
                        return updated
                    },
                    onCreateAnimation: { openAnimationEditor() },
                    onEditScene: openAnimationEditor,
                    onLoadAnimationScene: { _ in
                        appModel.dismissMenuWindowForSceneLoad()
                    },
                    onLoadStaticScene: { preset in
                        appModel.loadStaticScene(preset)
                        appModel.dismissMenuWindowForSceneLoad()
                    }
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            case .shape(.formula), .shape(.primitives), .shape(.hands):
                ScrollView(.vertical, showsIndicators: true) {
                    Group {
                        switch currentRoute {
                        case .shape(.formula), .shape(.primitives):
                            VStack(alignment: .leading, spacing: 20) {
                                fractalFormulaContent
                                Divider()
                                PrimitivesSection(cache: cache)
                            }
                        case .shape(.hands):
                            fractalHandsContent
                        default:
                            EmptyView()
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                }

            case .shape(.space):
                ScrollView(.vertical, showsIndicators: true) {
                    fractalSpaceContent
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                }

            case .shape(.transformations):
                ScrollView(.vertical, showsIndicators: true) {
                    fractalTransformContent
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                }

            case .shape(.bounding):
                ScrollView(.vertical, showsIndicators: true) {
                    fractalBoundingContent
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                }

            case .quality, .shape(.performance):
                ScrollView(.vertical, showsIndicators: true) {
                    performanceTabContent
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                }
            default:
                EmptyView()
            }
        }
    }

    /// Parameters are part of the Input workspace so the active scene controls
    /// sit beside the sources and reactivity controls that can drive them.
    var parameterTabContent: some View {
        ScrollView(.vertical, showsIndicators: true) {
            LazyVStack(alignment: .leading, spacing: 20) {
                fractalShapeContent
                TransformationsSection(renderSettings: appModel.renderSettings,
                                       cache: cache, parametersOnly: true)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
    }
    
    private var fractalShapeContent: some View {
        VStack(spacing: 12) {
            HStack {
                Label(cache.fractalType.displayName, systemImage: cache.fractalType.icon)
                    .font(.headline)
                Spacer()
                TransformationsSection(renderSettings: appModel.renderSettings,
                                       cache: cache, addMenuOnly: true)
                    .help("Add a transformation to the stack")
                #if os(macOS) || os(iOS)
                Button {
                    if cache.fractalType == .custom, let active = appModel.activeEmbeddedFormula {
                        openDistanceEstimatorStudio(editing: active)
                    } else if let draft = EmbeddedFormula.studioDraft(
                        for: cache.fractalType,
                        parameterValues: cache.formulaParams,
                        mandelboxScale: cache.fractalScale
                    ) {
                        openDistanceEstimatorStudio(editing: draft, activatesImmediately: false)
                    } else {
                        openDistanceEstimatorStudio()
                    }
                } label: {
                    Label("DE Studio", systemImage: "hammer.fill")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("Open Distance Estimator Studio")
                #endif
            }

            Divider()

            // Formula-specific parameters (auto-generated from catalog.json)
            FormulaParamsEditor(cache: cache)

            if hasShapeMusicMapping {
                Divider()

                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Label("Music Shape Control", systemImage: AppIcons.waveformPath)
                            .font(.headline)
                        if hasFlashingMusicVisuals {
                            FlashingLightIndicator()
                                .help("Current music mappings can produce flashing or rapidly changing light.")
                        }
                        Spacer()
                    }

                    Text("Global music amount for iteration and shape-parameter mappings.")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)

                    EffectSliderRow(icon: "waveform.circle", label: "Music Amount",
                        value: Binding(
                            get: { cache.audioReactive.fractalAudioAmount },
                            set: { newValue in
                                cache.audioReactive.fractalAudioAmount = newValue
                                cache.push(\.fractalAudioAmount, value: newValue)
                            }
                        ), range: 0...1,
                        enabled: .constant(true),
                        onChanged: { cache.push(\.fractalAudioAmount, value: cache.audioReactive.fractalAudioAmount) },
                        showToggle: false)
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color.indigo.opacity(0.08)))
            }

            // Scale slider — only visible for Mandelbox (the only fractal whose
            // distance estimator uses this uniform).
            if cache.fractalType == .mandelbox {
                Divider()
                CatalogSliderRow(spec: ControlCatalog.fractalScale, cache: cache, label: "Scale", icon: "arrow.up.left.and.arrow.down.right",
                    musicTargetID: ParameterTargetID.Core.fractalScale)
            }
        }
    }

    private var fractalFormulaContent: some View {
        VStack(spacing: 12) {
            HStack {
                Label("Fractal Formula", systemImage: AppIcons.function)
                    .font(.headline)
                Spacer()
                Text(cache.fractalType.displayName)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }

            Text("Pick the distance estimator. Switching formulas resets shape parameters to that formula's defaults.")
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 8) {
                Button {
                    openDistanceEstimatorStudio()
                } label: {
                    Label("Open Metal DE Studio", systemImage: "hammer.fill")
                }
                if cache.fractalType == .custom, let active = appModel.activeEmbeddedFormula {
                    Button {
                        openDistanceEstimatorStudio(editing: active)
                    } label: {
                        Label("Edit Metal DE: \(active.name)", systemImage: "pencil.and.outline")
                    }
                }
                Spacer()
            }
            .controlSize(.small)

            FractalFormulaGrid(
                cache: cache,
                presetManager: appModel.presetManager,
                formulaLibrary: appModel.formulaLibrary,
                activeEmbeddedFormula: appModel.activeEmbeddedFormula
            )
        }
    }

    private func openDistanceEstimatorStudio(
        editing formula: EmbeddedFormula? = nil,
        activatesImmediately: Bool = true
    ) {
        // M4: the DE Studio's draft pipeline is fractal-only
        // (`FormulaEditorModel.currentDraft()` hardcodes `.fractal` and the
        // compile path registers `.custom` fractal descriptors) — seeding it
        // with a space-warp payload used to re-register the warp as the
        // ACTIVE custom fractal descriptor (corrupting its params) and wedge
        // the editor at `.blockedByParseIssues`. Keep warps out of the
        // editor; the Transformations rail edits warp instances instead.
        if let formula, formula.effectKind == .spaceWarp {
            appModel.errorReporter.report(
                .preset(.importFailed("Space warps are edited in Transformations, not in the Metal DE Studio.")))
            return
        }
        appModel.formulaEditorSeed = formula.map {
            FormulaEditorSeed(formula: $0, activatesImmediately: activatesImmediately)
        }
        #if os(iOS)
        appModel.openFormulaEditorHandler?()
        #elseif os(macOS)
        openWindow(id: AppModel.formulaEditorWindowID)
        #endif
    }

    // ── Hands ────────────────────────────────────────────────────────────────
    // Per-hand interaction sphere on each tracked ARKit palm. Signed strength:
    // negative (default) makes the surface recoil from the hand, positive makes
    // it reach toward it. Pocket mode layers a small repel hollow at the hand
    // on top of an Attract shell, so geometry still pulls toward the hand's
    // vicinity while leaving a hollow where the hand physically sits.
    // visionOS only (needs hand tracking).
    private var fractalHandsContent: some View {
        VStack(spacing: 12) {
#if os(visionOS)
            VStack(spacing: 8) {
                HStack {
                    Label("Hand Attraction", systemImage: "hand.raised.fingers.spread")
                        .font(.headline)
                    Spacer()
                    Toggle("", isOn: cacheBinding(\.handAttraction.enabled))
                        .labelsHidden()
                        .onChange(of: cache.handAttraction.enabled) { _, val in
                            cache.push(\.handAttractionEnabled, value: val)
                        }
                }
                Text("An interaction sphere on each tracked hand. Negative strength pushes the fractal surface away as you reach out; positive strength pulls it toward your palm.")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)

                if cache.handAttraction.enabled {
                    CatalogSliderRow(spec: ControlCatalog.handAttractionRadius, cache: cache, label: "Radius", icon: "circle.dashed")

                    CatalogSliderRow(spec: ControlCatalog.handAttractionStrength, cache: cache, label: "Repel \u{2190}\u{2192} Attract", icon: "arrow.left.and.right",
                        valueFormat: { v in
                            if abs(v) < 0.02 { return "Off" }
                            return v < 0 ? String(format: "Repel %.0f%%", -v * 100) : String(format: "Attract %.0f%%", v * 100)
                        })

                    CatalogSliderRow(spec: ControlCatalog.handAttractionBallScale, cache: cache, label: "Ball Size", icon: "circle.fill",
                        valueFormat: { v in String(format: "%.0f%% of radius", v * 100) })

                    CatalogSliderRow(spec: ControlCatalog.handAttractionSoftness, cache: cache, label: "Blend Softness", icon: "aqi.medium",
                        valueFormat: { v in String(format: "%.2f\u{00D7}", v) })

                    CatalogSliderRow(spec: ControlCatalog.handAttractionProjectionDistance, cache: cache, label: "Reach Offset", icon: "arrow.up.forward",
                        valueFormat: { v in v < 0.005 ? "At hand" : String(format: "%.0f cm ahead", v * 100) })
                    Text("Reach Offset projects the ball outward from your body through the hand, so it floats in front of the palm instead of on it.")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    Divider()
                    HStack {
                        Label("Forearms", systemImage: "figure.wave")
                            .font(.subheadline)
                        Spacer()
                        Toggle("", isOn: cacheBinding(\.handAttraction.forearmEnabled))
                            .labelsHidden()
                            .onChange(of: cache.handAttraction.forearmEnabled) { _, val in
                                cache.push(\.handAttractionForearmEnabled, value: val)
                            }
                    }
                    Text("Carves empty space along each wrist\u{2192}elbow segment so your real forearm stays visible through the fractal.")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if cache.handAttraction.forearmEnabled {
                        CatalogSliderRow(spec: ControlCatalog.handAttractionForearmRadius, cache: cache, label: "Forearm Radius", icon: "capsule",
                            valueFormat: { v in String(format: "%.0f cm", v * 100) })
                    }

                    Divider()
                    CatalogSliderRow(spec: ControlCatalog.handPredictionOffset, cache: cache, label: "Prediction Offset", icon: "clock.arrow.circlepath",
                        valueFormat: { v in
                            if abs(v) < 0.5 { return "ARKit default" }
                            return v > 0 ? String(format: "+%.0f ms lead", v) : String(format: "%.0f ms lag", v)
                        })
                    Text("ARKit already predicts hands forward to the frame's trackable-anchor time. This trims that further to cover render latency: positive leads the hand, negative trails it. Too much lead makes the surface overshoot and snap back.")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    if cache.handAttraction.strength > 0.02 {
                        Divider()
                        HStack {
                            Label("Pocket", systemImage: "circle.circle")
                                .font(.subheadline)
                            Spacer()
                            Toggle("", isOn: cacheBinding(\.handAttraction.pocketEnabled))
                                .labelsHidden()
                                .onChange(of: cache.handAttraction.pocketEnabled) { _, val in
                                    cache.push(\.handAttractionPocketEnabled, value: val)
                                }
                        }
                        Text("Hollows out a small pocket right at the hand while the wider surface still pulls toward it.")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                            .frame(maxWidth: .infinity, alignment: .leading)

                        if cache.handAttraction.pocketEnabled {
                            CatalogSliderRow(spec: ControlCatalog.handAttractionPocketSize, cache: cache, label: "Pocket Size", icon: "circle.circle",
                                valueFormat: { v in String(format: "%.0f%% of ball", v * 100) })

                            CatalogSliderRow(spec: ControlCatalog.handAttractionPocketSoftness, cache: cache, label: "Pocket Softness", icon: "aqi.low",
                                valueFormat: { v in String(format: "%.2f\u{00D7}", v) })
                        }
                    }
                }
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.pink.opacity(0.07)))
#else
            Text("Hand Attraction needs ARKit hand tracking and is available on visionOS only.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
#endif
        }
    }

    @ViewBuilder
    // Composable domain-transform stack (Twist / Bend / folds / inversion / kaleido /
    // ripple / Coxeter), reorderable + stackable — its own "Transform" rail section.
    private var fractalTransformContent: some View {
        VStack(spacing: 12) {
            TransformationsSection(renderSettings: appModel.renderSettings,
                                   cache: cache)
        }
    }

    private var safetyBubbleSection: some View {
            // ── Viewpoint Safety ────────────────────────────────────────────
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label("Viewpoint Safety", systemImage: AppIcons.shieldLefthalfFilled)
                        .font(.headline)
                    Spacer()
                    Toggle("", isOn: cacheBinding(\.safetyBubble.enabled))
                        .labelsHidden()
                        .onChange(of: cache.safetyBubble.enabled) { _, val in
                            cache.push(\.safetyBubbleEnabled, value: val)
                        }
                }
                Text("Keeps fractal geometry clear around your viewpoint. On Vision Pro, this follows your head. Room and shape bounds define the fractal’s outer edge.")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity, alignment: .leading)

                if cache.safetyBubble.enabled {
                    let selectedBubbleFamily = SafetyBubbleShapePreset.family(for: cache.safetyBubble.shape)

                    VStack(alignment: .leading, spacing: 8) {
                        Text("Shape")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Picker("Shape", selection: Binding<SafetyBubbleShapeFamily>(
                            get: { selectedBubbleFamily },
                            set: { family in
                                let newValue = SafetyBubbleShapePreset.storedValue(for: family, currentValue: cache.safetyBubble.shape)
                                cache.safetyBubble.shape = newValue
                                cache.push(\.safetyBubbleShape, value: newValue)
                            }
                        )) {
                            ForEach(SafetyBubbleShapeFamily.allCases) { family in
                                Text(family.rawValue).tag(family)
                            }
                        }
                        .pickerStyle(.segmented)

                        if selectedBubbleFamily == .platonic {
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), spacing: 8)], spacing: 8) {
                                ForEach(SafetyBubbleShapePreset.platonicOptions) { preset in
                                    let isSelected = SafetyBubbleShapePreset(storedValue: cache.safetyBubble.shape) == preset

                                    Button {
                                        cache.safetyBubble.shape = preset.storedValue
                                        cache.push(\.safetyBubbleShape, value: preset.storedValue)
                                    } label: {
                                        Text(preset.displayName)
                                            .font(.caption.weight(.semibold))
                                            .frame(maxWidth: .infinity, alignment: .center)
                                            .padding(.horizontal, 10)
                                            .padding(.vertical, 8)
                                    }
                                    .buttonStyle(.plain)
                                    .foregroundStyle(isSelected ? Color.black : Color.primary)
                                    .background(
                                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                                            .fill(isSelected ? Color.white.opacity(0.88) : Color.white.opacity(0.08))
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                                            .strokeBorder(Color.white.opacity(isSelected ? 0.14 : 0.08), lineWidth: 1)
                                    )
                                }
                            }
                        }
                    }
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Color.green.opacity(0.05)))

                    VStack(alignment: .leading, spacing: 8) {
                        CatalogSliderRow(spec: ControlCatalog.safetyBubbleRadius, cache: cache, label: "Safety Radius", icon: "circle.dashed")
                    }
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Color.green.opacity(0.05)))


                    VStack(alignment: .leading, spacing: 8) {
                        Text("Blend")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Text("Controls how strongly the bubble masks fractal geometry. Fine control at low values.")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Label("Cost varies by scene, fractal, and zoom.", systemImage: AppIcons.exclamationmarkTriangle)
                            .font(.caption2)
                            .foregroundStyle(.orange)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        EffectSliderRow(icon: "circle.righthalf.filled", label: "Blend",
                            value: Binding<Float>(
                                get: { 1.0 - ControlStateStore.blendValueToSlider(cache.safetyBubble.strength) },
                                set: { cache.safetyBubble.strength = ControlStateStore.blendSliderToValue(1.0 - $0) }
                            ), range: ControlCatalog.safetyBubbleBlend.range,
                            enabled: .constant(true),
                            onChanged: { cache.push(\.safetyBubbleBlend, value: cache.safetyBubble.strength) },
                            showToggle: false, allowsRangeOverride: false)
                    }
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Color.green.opacity(0.05)))
                }
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.cyan.opacity(0.07)))
    }

    private var fractalSpaceContent: some View {
        let rotationEuler = eulerAngles(from: cache.liveWorldRotation)

        return VStack(spacing: 12) {
#if !os(visionOS)
            safetyBubbleSection
#endif

            // (Spherical Inversion + Sphere Projection moved to the Transformations
            // section → fractalTransformContent, where they show as active cards and
            // are add-able alongside the warp stack.)

            // ── Detail (Grab Gesture Transform) ──────────────────────────────
            VStack(spacing: 8) {
                HStack {
                    Label("Detail", systemImage: AppIcons.move3d).font(.headline)
                    Spacer()
                    Button {
                        appModel.renderSettings.resetDetailTransform()
                    } label: {
                        Label("Reset", systemImage: AppIcons.arrowCounterclockwise)
                            .font(.caption)
                    }
                    .buttonStyle(.bordered)
                    .tint(.orange)
                    .controlSize(.small)
                }
                Text("Orientation and zoom controlled by the grab gesture (both hands pinch).")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                
                HStack {
                    Label("Zoom", systemImage: AppIcons.magnifyingglass).font(.caption)
                    Spacer()
                    Text(String(format: "%.2f×", cache.liveDetailScale))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                EffectSliderRow(icon: "arrow.up.left.and.arrow.down.right", label: "Stretch",
                    value: Binding(
                        get: { cache.liveDetailScale },
                        set: { setDetailScale($0) }
                    ), range: 0.05...20.0,
                    enabled: .constant(true),
                    onChanged: {},
                    showToggle: false)
                
                HStack {
                    Label("Rotation", systemImage: AppIcons.rotate3d).font(.caption)
                    Spacer()
                    Text(String(format: "%.0f° %.0f° %.0f°", rotationEuler.x, rotationEuler.y, rotationEuler.z))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                EffectSliderRow(icon: "arrow.left.and.right", label: "Pitch",
                    value: Binding(
                        get: { rotationEuler.x },
                        set: { newValue in setDetailRotationAxis(0, newValue) }
                    ), range: -180...180,
                    enabled: .constant(true),
                    onChanged: {},
                    showToggle: false)

                EffectSliderRow(icon: "arrow.clockwise", label: "Yaw",
                    value: Binding(
                        get: { rotationEuler.y },
                        set: { newValue in setDetailRotationAxis(1, newValue) }
                    ), range: -180...180,
                    enabled: .constant(true),
                    onChanged: {},
                    showToggle: false)

                EffectSliderRow(icon: "arrow.up.and.down", label: "Roll",
                    value: Binding(
                        get: { rotationEuler.z },
                        set: { newValue in setDetailRotationAxis(2, newValue) }
                    ), range: -180...180,
                    enabled: .constant(true),
                    onChanged: {},
                    showToggle: false)
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.purple.opacity(0.06)))
        }
    }

    // Spherical Inversion + Sphere Projection now render inside the Transformations
    // section (Shape → Transform) as active "SPACE" cards, add-able from its ✚ menu.
    // See `TransformationsSection.sphericalInversionCard` / `sphereProjectionCard`.

    // ── Acceleration panel: the gamut of march speedup techniques ──
    // Each control trades a little quality for frame rate in a different way.
    // Bindings write the live RenderSettings (via cache.push) and the UI cache.
    // Defaults reproduce the renderer's prior behavior, so an untouched panel is
    // a no-op.

    private func accelSliderCompact(_ title: String,
                                    value: Float,
                                    range: ClosedRange<Float>,
                                    display: String,
                                    help: String,
                                    onChange: @escaping (Float) -> Void) -> some View {
        CompactValueSlider(
            title: title,
            value: Binding(get: { value }, set: { newValue in onChange(newValue) }),
            range: range,
            display: display,
            tint: .cyan,
            helpText: help
        )
    }

    /// Compact toggle for the horizontal toggle grid. Explanation in a tooltip.
    private func accelToggleCompact(_ title: String,
                                    isOn: Bool,
                                    help: String,
                                    onChange: @escaping (Bool) -> Void) -> some View {
        Toggle(isOn: Binding(get: { isOn }, set: { newValue in onChange(newValue) })) {
            Text(title).font(.caption).lineLimit(1).minimumScaleFactor(0.85)
        }
        .toggleStyle(.switch)
        .controlSize(.mini)
        .tint(.cyan)
        .help(help)
    }

    /// Controls used by the shared fragment render path. Distance Falloff is
    /// withheld until geometry, hit caches, and normals honor runtime iterations
    /// consistently in specialized pipelines.
    private var fractalAccelerationSection: some View {
        let twoCol = [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14)]
        let baking = ParameterCatalog.bakeStableShaderParameters
        let sceneAllowsCone = cache.quality.coneMarchingEnabled
        let coneOn = ConeMarchingSwitch.shared.enabled && sceneAllowsCone
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                Image(systemName: AppIcons.boltFill).foregroundStyle(.cyan)
                Text("Acceleration").font(.headline)
            }

            // ── Cone marching: the switch and everything it governs. ──
            VStack(alignment: .leading, spacing: 8) {
                Toggle(isOn: Binding(
                    get: { ConeMarchingSwitch.shared.enabled },
                    set: { ConeMarchingSwitch.shared.enabled = $0 }
                )) {
                    Label("Cone Marching", systemImage: "triangle")
                        .font(.subheadline.weight(.semibold))
                }
                .toggleStyle(.switch)
                .tint(.cyan)
                .help("Applies to every scene. A scene can still turn cone marching off for itself in Edit Scene.")

                if !sceneAllowsCone {
                    HStack(spacing: 8) {
                        Text("Off for this scene (Edit Scene ▸ Cone Marching).")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        // Live state only; the saved scene keeps its flag.
                        Button("Turn On") {
                            cache.quality.coneMarchingEnabled = true
                            cache.push(\.coneMarchingEnabled, value: true)
                        }
                        .font(.caption)
                        .buttonStyle(.borderless)
                    }
                }

                Group {
                    CompactValueSlider(
                        title: "Strength",
                        value: Binding(
                            get: { cache.quality.coneMarchStrength },
                            set: { cache.quality.coneMarchStrength = $0; cache.push(\.coneMarchStrength, value: $0) }
                        ),
                        range: ControlCatalog.coneMarchStrength.range,
                        display: cache.quality.coneMarchStrength < 0.01 ? "Off" : "\(Int((cache.quality.coneMarchStrength * 100).rounded()))%",
                        tint: .cyan,
                        helpText: "Stops each ray once the distance field fits inside its on-screen pixel footprint, so distant geometry resolves in far fewer steps. Faster in deep scenes; inflates distant silhouettes."
                    )
                    accelToggleCompact("Edge Coverage AA",
                                isOn: cache.quality.coneCoverageAAEnabled,
                                help: "Blends partial coverage at silhouette edges using the pixel footprint. Softens outer edges; adds shading work at edges.") { v in
                        cache.quality.coneCoverageAAEnabled = v; cache.push(\.coneCoverageAAEnabled, value: v)
                    }
                }
                .disabled(!coneOn)
                .opacity(coneOn ? 1 : 0.45)
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.cyan.opacity(0.08)))

            // ── Everything else. ──
            LazyVGrid(columns: twoCol, alignment: .leading, spacing: 8) {
                accelToggleCompact("Smart Advance",
                            isOn: cache.quality.smartAdvanceEnabled,
                            help: "Takes larger steps at grazing angles and retreats when an overstep is detected. Can lose thin features.") { v in
                    cache.quality.smartAdvanceEnabled = v; cache.push(\.smartAdvanceEnabled, value: v)
                }

                accelToggleCompact("Self-Shadows",
                            isOn: cache.quality.shadowsEnabled,
                            help: "Approximate self-shadowing from the spotlight and sun. Off is faster with flatter lighting.") { v in
                    cache.quality.shadowsEnabled = v; cache.push(\.shadowsEnabled, value: v)
                }

                accelToggleCompact("Bake Parameters",
                            isOn: baking.read(cache),
                            help: "Compiles settled values directly into the shader. Off uses the original uniform reads and floating-point rounding.") { v in
                    baking.write(cache, v)
                }
            }
        }
        .padding()
        .background(Color.cyan.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
    }

    // MARK: - Shape tab (rail sub-tab: Bounding)

    /// Bounding Shape/Radius/Fog controls, moved out of Acceleration into their
    /// own Shape rail tab — these are shape/framing choices, not perf knobs.
    /// The containment cards beneath the Containment picker follow the
    /// selection: the card of whichever system was picked last (picker segment
    /// or side toggle) rises to the top, directly under the picker — even when
    /// a second system stays on (Custom), the card just activated still leads.
    var fractalBoundingContent: some View {
        #if os(visionOS)
        visionBoundingContent
        #else
        VStack(alignment: .leading, spacing: 10) {
            // No Containment picker on other platforms, so the cards keep the
            // static order.
            boundToSpaceSection

            Divider().padding(.vertical, 2)

            boundingShapeSection

            boundingFadeControls
        }
        .padding()
        .background(Color.cyan.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
        #endif
    }

    /// Edge fade picker (+ Inner Shadow depth). Applies to shape and room bounds.
    private var boundingFadeControls: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Fade Effect").font(.caption)
            Picker("Fade Effect", selection: Binding(
                get: { BoundingFogMode(rawValue: cache.quality.boundingShapeFogMode) ?? .off },
                set: { mode in
                    cache.quality.boundingShapeFogMode = mode.rawValue
                    cache.push(\.boundingShapeFogMode, value: mode.rawValue)
                }
            )) {
                ForEach(BoundingFogMode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .pickerStyle(.segmented)

            if cache.quality.boundingShapeFogMode == BoundingFogMode.innerShadow.rawValue {
                accelSliderCompact("Shadow Depth",
                            value: cache.quality.boundingShapeShadowDepth,
                            range: ControlCatalog.boundingShapeShadowDepth.range,
                            display: "\(Int((cache.quality.boundingShapeShadowDepth * 100).rounded()))%",
                            help: "How far the darkening reaches in from the bounding edge, as a fraction of its radius.") { v in
                    cache.quality.boundingShapeShadowDepth = v; cache.push(\.boundingShapeShadowDepth, value: v)
                }
            }
        }
        .disabled(!boundingEdgeTreatmentActive)
        .opacity(boundingEdgeTreatmentActive ? 1 : 0.45)
    }

    #if os(visionOS)
    /// Vision Pro Bounding page: one row of icon tiles (Passthrough, Shape,
    /// Room, Safety), the edge fade, then settings for whatever is on.
    /// "Override Scene" (top right) holds this setup across scene loads.
    private var visionBoundingContent: some View {
        @Bindable var appModel = appModel
        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Label("Bounding", systemImage: "circle.dashed").font(.headline)
                Spacer()
                Toggle(isOn: $appModel.overridesSceneBounding) {
                    Text("Override Scene").font(.caption.weight(.semibold))
                }
                .toggleStyle(.switch)
                .controlSize(.mini)
                .tint(.orange)
                .fixedSize()
            }
            Text(appModel.overridesSceneBounding
                 ? "Your setup stays as you change scenes."
                 : "Follows each scene's bounding.")
                .font(.caption2)
                .foregroundStyle(.secondary)

            HStack(spacing: 10) {
                PassthroughToggle(asTile: true)
                ControlIconTile(title: "Shape", systemImage: "circle.dashed.inset.filled",
                                isOn: cache.quality.boundingSphereSkipEnabled, tint: Self.boundingShapeColor) {
                    cache.setBoundingShapeEnabled(!cache.quality.boundingSphereSkipEnabled)
                }
                ControlIconTile(title: "Room", systemImage: "house",
                                isOn: cache.quality.boundToSpaceEnabled, tint: Self.boundingRoomColor) {
                    cache.setBoundToSpaceEnabled(!cache.quality.boundToSpaceEnabled)
                }
                ControlIconTile(title: "Platform", systemImage: AppIcons.circleHexagongridFill,
                                isOn: cache.display.platformEnabled, tint: Self.boundingPlatformColor) {
                    cache.setPlatformEnabled(!cache.display.platformEnabled)
                }
                ControlIconTile(title: "Safety", systemImage: "shield.lefthalf.filled",
                                isOn: cache.safetyBubble.enabled, tint: Self.boundingSafetyColor) {
                    cache.safetyBubble.enabled.toggle()
                    cache.push(\.safetyBubbleEnabled, value: cache.safetyBubble.enabled)
                }
            }

            boundingFadeControls

            if cache.quality.boundingSphereSkipEnabled {
                visionBoundingGroup("Shape", systemImage: "circle.dashed.inset.filled", color: Self.boundingShapeColor) {
                    boundingShapePicker
                    accelSliderCompact("Size",
                                value: cache.quality.boundingShapeRadius,
                                range: ControlCatalog.boundingShapeRadius.range,
                                display: String(format: "%.2f", cache.quality.boundingShapeRadius),
                                help: "Radius of the boundary in model units.") { v in
                        cache.quality.boundingShapeRadius = v; cache.push(\.boundingShapeRadius, value: v)
                    }
                }
            }

            if cache.quality.boundToSpaceEnabled {
                visionBoundingGroup("Room", systemImage: "house", color: Self.boundingRoomColor) {
                    Picker("Faces", selection: Binding(
                        get: { BoundToSpaceMode(rawValue: cache.quality.boundToSpaceMode) ?? .matchSpace },
                        set: { mode in
                            cache.quality.boundToSpaceMode = mode.rawValue
                            cache.push(\.boundToSpaceMode, value: mode.rawValue)
                        }
                    )) {
                        ForEach(BoundToSpaceMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    roomFallbackAndAmbientSliders
                }
            }

            if cache.display.platformEnabled {
                visionBoundingGroup("Platform", systemImage: AppIcons.circleHexagongridFill, color: Self.boundingPlatformColor) {
                    CatalogSliderRow(spec: ControlCatalog.platformRadius, cache: cache, label: "Radius", icon: "circle.dotted")
                    if appModel.immersionStylePreference == .mixed {
                        Text("Hidden while Passthrough is on.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            if cache.safetyBubble.enabled {
                visionBoundingGroup("Safety", systemImage: "shield.lefthalf.filled", color: Self.boundingSafetyColor) {
                    CatalogSliderRow(spec: ControlCatalog.safetyBubbleRadius, cache: cache, label: "Radius", icon: "circle.dashed")
                    EffectSliderRow(icon: "circle.righthalf.filled", label: "Blend",
                        value: Binding<Float>(
                            get: { 1.0 - ControlStateStore.blendValueToSlider(cache.safetyBubble.strength) },
                            set: { cache.safetyBubble.strength = ControlStateStore.blendSliderToValue(1.0 - $0) }
                        ), range: ControlCatalog.safetyBubbleBlend.range,
                        enabled: .constant(true),
                        onChanged: { cache.push(\.safetyBubbleBlend, value: cache.safetyBubble.strength) },
                        showToggle: false, allowsRangeOverride: false)
                }
            }
        }
        .padding()
        .background(Color.cyan.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
    }

    // One colour per bounding system: its tile and its settings section share it.
    static let boundingShapeColor = Color.purple
    static let boundingRoomColor = Color.orange
    static let boundingSafetyColor = Color.green
    static let boundingPlatformColor = Color.blue

    private func visionBoundingGroup<Content: View>(
        _ title: String,
        systemImage: String,
        color: Color,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: systemImage)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(color)
            content()
                .tint(color)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10).fill(color.opacity(0.12)))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(color.opacity(0.45), lineWidth: 1))
    }

    /// Room fallback dimensions (tucked away — only used before the room scan
    /// completes) plus the room contact shadow.
    private var roomFallbackAndAmbientSliders: some View {
        VStack(alignment: .leading, spacing: 8) {
            accelSliderCompact("Ambient",
                        value: cache.quality.boundAmbientStrength,
                        range: ControlCatalog.boundAmbientStrength.range,
                        display: String(format: "%.0f%%", cache.quality.boundAmbientStrength * 100),
                        help: "Contact shadow from the room boundary. 0% disables it.") { value in
                cache.quality.boundAmbientStrength = value
                cache.push(\.boundAmbientStrength, value: value)
            }
            DisclosureGroup("Size before room scan") {
                accelSliderCompact("Width", value: cache.quality.boundSpaceWidth,
                            range: ControlCatalog.boundSpaceWidth.range,
                            display: String(format: "%.1f m", cache.quality.boundSpaceWidth),
                            help: "Used until a complete room scan is available.") { value in
                    cache.quality.boundSpaceWidth = value
                    cache.push(\.boundSpaceWidth, value: value)
                }
                accelSliderCompact("Depth", value: cache.quality.boundSpaceDepth,
                            range: ControlCatalog.boundSpaceDepth.range,
                            display: String(format: "%.1f m", cache.quality.boundSpaceDepth),
                            help: "Used until a complete room scan is available.") { value in
                    cache.quality.boundSpaceDepth = value
                    cache.push(\.boundSpaceDepth, value: value)
                }
                accelSliderCompact("Height", value: cache.quality.boundSpaceHeight,
                            range: ControlCatalog.boundSpaceHeight.range,
                            display: String(format: "%.1f m", cache.quality.boundSpaceHeight),
                            help: "Used until a complete room scan is available.") { value in
                    cache.quality.boundSpaceHeight = value
                    cache.push(\.boundSpaceHeight, value: value)
                }
            }
            .font(.caption)
        }
    }

    /// Shape family segmented control plus the platonic-solid grid.
    private var boundingShapePicker: some View {
        let family = SafetyBubbleShapePreset.family(for: cache.quality.boundingShapeType)
        let preset = SafetyBubbleShapePreset(storedValue: cache.quality.boundingShapeType)
        return VStack(alignment: .leading, spacing: 8) {
            Picker("Shape", selection: Binding<SafetyBubbleShapeFamily>(
                get: { family },
                set: { newFamily in
                    let v = SafetyBubbleShapePreset.storedValue(for: newFamily, currentValue: cache.quality.boundingShapeType)
                    cache.quality.boundingShapeType = v
                    cache.push(\.boundingShapeType, value: v)
                }
            )) {
                ForEach(SafetyBubbleShapeFamily.allCases) { f in Text(f.rawValue).tag(f) }
            }
            .pickerStyle(.segmented)
            if family == .platonic {
                Picker("Solid", selection: Binding<SafetyBubbleShapePreset>(
                    get: { preset },
                    set: { p in
                        cache.quality.boundingShapeType = p.storedValue
                        cache.push(\.boundingShapeType, value: p.storedValue)
                    }
                )) {
                    ForEach(SafetyBubbleShapePreset.platonicOptions) { p in
                        Text(p.displayName).tag(p)
                    }
                }
                .pickerStyle(.segmented)
            }
        }
    }
    #endif

    #if os(visionOS)
    /// The setup picker — the headline framing at the very top of
    /// the Bounding tab. Picking a canonical mode applies its exclusive combo
    /// (and promotes its card to the top of the tab); tapping the derived
    /// "Custom" segment is a no-op (applyMixedContainment guards it) — Custom
    /// is only reachable via the side toggles.
    private var containmentModePickerSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "circle.dashed.inset.filled").foregroundStyle(.cyan)
                Text("How should it fit?").font(.headline)
                Spacer()
            }
            Picker("Fractal bounds", selection: Binding(
                get: { cache.mixedContainment },
                set: { cache.applyMixedContainment($0) }
            )) {
                ForEach(MixedContainment.allCases) { mode in
                    Text(mode.rawValue).tag(mode)
                }
            }
            .pickerStyle(.menu)
            Text(cache.mixedContainment.help)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var enabledContainmentSections: [ContainmentSection] {
        cache.containmentSectionOrder.filter { section in
            switch section {
            case .space: return cache.quality.boundToSpaceEnabled
            case .shape: return cache.quality.boundingSphereSkipEnabled
            }
        }
    }

    private var inactiveContainmentSections: [ContainmentSection] {
        cache.containmentSectionOrder.filter { !enabledContainmentSections.contains($0) }
    }
    #endif

    /// Bound to Space card: clips the fractal to the sensed rectangular room
    /// on Vision Pro, with the authored dimensions below as a fallback.
    private var boundToSpaceSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "house").foregroundStyle(.cyan)
                Text("Room Bounds").font(.headline)
                Spacer()
                Toggle("", isOn: Binding(
                    get: { cache.quality.boundToSpaceEnabled },
                    set: { cache.setBoundToSpaceEnabled($0) }
                ))
                .labelsHidden()
                .help("Clips the fractal to the sensed room on Vision Pro, with the authored room dimensions below as a fallback.")
            }

            VStack(alignment: .leading, spacing: 6) {
                Picker("Faces", selection: Binding(
                    get: { BoundToSpaceMode(rawValue: cache.quality.boundToSpaceMode) ?? .matchSpace },
                    set: { mode in
                        cache.quality.boundToSpaceMode = mode.rawValue
                        cache.push(\.boundToSpaceMode, value: mode.rawValue)
                    }
                )) {
                    ForEach(BoundToSpaceMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .pickerStyle(.segmented)

                Text(BoundToSpaceMode(rawValue: cache.quality.boundToSpaceMode)?.help ?? BoundToSpaceMode.matchSpace.help)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                #if os(visionOS)
                Text("Room Tracking automatically follows the current room's center, wall angle, footprint, floor, and ceiling. Fallback dimensions are used until the room scan is complete.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                #endif

                accelSliderCompact("Fallback Width",
                            value: cache.quality.boundSpaceWidth,
                            range: ControlCatalog.boundSpaceWidth.range,
                            display: String(format: "%.1f m", cache.quality.boundSpaceWidth),
                            help: "Fallback width used until a complete room scan is available.") { value in
                    cache.quality.boundSpaceWidth = value
                    cache.push(\.boundSpaceWidth, value: value)
                }
                accelSliderCompact("Fallback Depth",
                            value: cache.quality.boundSpaceDepth,
                            range: ControlCatalog.boundSpaceDepth.range,
                            display: String(format: "%.1f m", cache.quality.boundSpaceDepth),
                            help: "Fallback depth used until a complete room scan is available.") { value in
                    cache.quality.boundSpaceDepth = value
                    cache.push(\.boundSpaceDepth, value: value)
                }
                accelSliderCompact("Fallback Height",
                            value: cache.quality.boundSpaceHeight,
                            range: ControlCatalog.boundSpaceHeight.range,
                            display: String(format: "%.1f m", cache.quality.boundSpaceHeight),
                            help: "Fallback height used until a complete room scan is available.") { value in
                    cache.quality.boundSpaceHeight = value
                    cache.push(\.boundSpaceHeight, value: value)
                }
                accelSliderCompact("Space Ambient",
                            value: cache.quality.boundAmbientStrength,
                            range: ControlCatalog.boundAmbientStrength.range,
                            display: String(format: "%.0f%%", cache.quality.boundAmbientStrength * 100),
                            help: "Contact shadow contributed by the room boundary. 0% disables it.") { value in
                    cache.quality.boundAmbientStrength = value
                    cache.push(\.boundAmbientStrength, value: value)
                }
            }
            .disabled(!cache.quality.boundToSpaceEnabled)
            .opacity(cache.quality.boundToSpaceEnabled ? 1 : 0.45)
        }
    }

    /// Shape card: the signed-distance bounding shape that culls rays and
    /// clips the fractal, plus its size slider. The shape pickers move with
    /// the card when it is promoted to the top of the tab.
    private var boundingShapeSection: some View {
        let selectedBoundingFamily = SafetyBubbleShapePreset.family(
            for: cache.quality.boundingShapeType
        )
        let selectedBoundingPreset = SafetyBubbleShapePreset(
            storedValue: cache.quality.boundingShapeType
        )

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "circle.dashed").foregroundStyle(.cyan)
                Text("Fractal Bounds").font(.headline)
                Spacer()
                Toggle("", isOn: Binding(
                    get: { cache.quality.boundingSphereSkipEnabled },
                    // Independent toggle — does not turn another containment
                    // system off. A manual combination appears as Custom.
                    set: { v in cache.setBoundingShapeEnabled(v) }
                ))
                .labelsHidden()
                .help("Bounds the visible fractal to the shape below: rays that miss it skip the march entirely. Large sizes just cull background; tight sizes deliberately clip the fractal to the shape. Independent of Bound to Space; the combination appears as Custom.")
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("Boundary Shape")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)

                Picker("Boundary Shape", selection: Binding<SafetyBubbleShapeFamily>(
                    get: { selectedBoundingFamily },
                    set: { family in
                        let newValue = SafetyBubbleShapePreset.storedValue(
                            for: family,
                            currentValue: cache.quality.boundingShapeType
                        )
                        cache.quality.boundingShapeType = newValue
                        cache.push(\.boundingShapeType, value: newValue)
                    }
                )) {
                    ForEach(SafetyBubbleShapeFamily.allCases) { family in
                        Text(family.rawValue).tag(family)
                    }
                }
                .pickerStyle(.segmented)

                if selectedBoundingFamily == .platonic {
                    LazyVGrid(
                        columns: [GridItem(.adaptive(minimum: 120), spacing: 8)],
                        spacing: 8
                    ) {
                        ForEach(SafetyBubbleShapePreset.platonicOptions) { preset in
                            let isSelected = selectedBoundingPreset == preset
                            Button {
                                cache.quality.boundingShapeType = preset.storedValue
                                cache.push(\.boundingShapeType, value: preset.storedValue)
                            } label: {
                                Text(preset.displayName)
                                    .font(.caption.weight(.semibold))
                                    .frame(maxWidth: .infinity)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 8)
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(isSelected ? Color.black : Color.primary)
                            .background(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(isSelected ? Color.white.opacity(0.88) : Color.white.opacity(0.08))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(Color.white.opacity(isSelected ? 0.14 : 0.08), lineWidth: 1)
                            )
                        }
                    }
                }

                Text("The selected signed-distance shape defines both ray culling and the final clipping silhouette.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .disabled(!cache.quality.boundingSphereSkipEnabled)
            .opacity(cache.quality.boundingSphereSkipEnabled ? 1 : 0.45)

            accelSliderCompact("Shape Size",
                        value: cache.quality.boundingShapeRadius,
                        range: ControlCatalog.boundingShapeRadius.range,
                        display: String(format: "%.2f", cache.quality.boundingShapeRadius),
                        help: "Radius/half-size of the selected boundary in model units. Only active while Shape is on.") { v in
                cache.quality.boundingShapeRadius = v; cache.push(\.boundingShapeRadius, value: v)
            }
            .disabled(!cache.quality.boundingSphereSkipEnabled)
            .opacity(cache.quality.boundingSphereSkipEnabled ? 1 : 0.45)
        }
    }

    /// The edge treatment applies to both authored space and shape bounds.
    private var boundingEdgeTreatmentActive: Bool {
        cache.quality.boundingSphereSkipEnabled || cache.quality.boundToSpaceEnabled
    }

    // MARK: - Quality / Tuning

    @ViewBuilder
    var performanceTabContent: some View {
        performanceTuningContent
    }

    /// On iPhone the header drops the FPS headline, which then reappears beside
    /// the live diagnostics at the tail of the page. iPad and Mac keep it in the
    /// section header.
    private var usesPhonePerformanceOrdering: Bool {
        #if os(iOS)
        UIDevice.current.userInterfaceIdiom == .phone
        #else
        false
        #endif
    }

    /// Tuning header with the headline metric always one glance away when space
    /// and ordering permit it.
    private func performanceSectionHeader(
        _ title: String,
        systemImage: String,
        showsFPSIndicator: Bool = true
    ) -> some View {
        HStack {
            Label(title, systemImage: systemImage).font(.headline)
            Spacer()
            if showsFPSIndicator {
                FPSIndicatorView()
            }
        }
    }

    /// Standard Performance-tab card chrome — matches the Acceleration section so
    /// every Tuning group reads as the same kind of panel.
    @ViewBuilder
    private func perfCard<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(Color.cyan.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
    }

    #if os(macOS)
    private var performanceReportCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Share a performance report", systemImage: "waveform.path.ecg")
                    .font(.headline)
                Spacer()
                Text("MetricKit automatic")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.green)
            }

            HStack(spacing: 8) {
                Button {
                    performanceReportStatus = "Submitting…"
                    let report = appModel.makePerformanceReport()
                    Task { @MainActor in
                        let result = await UsageAnalytics.shared.submitPerformanceReport(report)
                        performanceReportStatus = switch result {
                        case .submitted: "Report submitted."
                        case .sharingDisabled: "Enable anonymous analytics to submit."
                        case .unavailable: "CloudKit is unavailable right now."
                        case .failed: "Submission failed; please try again later."
                        }
                    }
                } label: {
                    Label("Submit", systemImage: "arrow.up.circle")
                }
                .disabled(!UsageAnalytics.shared.analyticsEnabled)
            }

            if let performanceReportStatus {
                Text(performanceReportStatus)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(Color.indigo.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
    }
    #endif

    /// Every performance control and diagnostic in one place: live metrics, shader
    /// recompilation, iteration/ray-step budget, render quality, and acceleration.
    private var performanceTuningContent: some View {
        VStack(spacing: 12) {
            // Keep the large card trees out of one deeply nested SwiftUI type;
            // runtime metadata decoding otherwise overflows while opening Tuning.
            AnyView(performanceSectionHeader(
                "Tuning",
                systemImage: "slider.horizontal.3",
                showsFPSIndicator: !usesPhonePerformanceOrdering
            ))

            #if os(macOS)
            AnyView(performanceReportCard)
            #endif

            // ── Budget card: iteration budget + detail budget, with the
            //    Simplified/Advanced goal picker in the header. ──
            AnyView(perfCard {
                HStack(spacing: 6) {
                    Image(systemName: "chart.bar.fill").foregroundStyle(.cyan)
                    Text("Budget").font(.headline)
                    Spacer()
                    Picker("Budget Goal", selection: Binding(
                        get: { qualityGoalPreference },
                        set: { newValue in
                            qualityGoalPreferenceRaw = newValue.rawValue
                        }
                    )) {
                        ForEach(QualityGoalPreference.allCases, id: \.rawValue) { goal in
                            Text(goal.displayName).tag(goal)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(maxWidth: 220)
                }

                // Formula and raymarch budgets. Transform-group passes are surfaced
                // alongside them because they also run inside every distance sample.
                Text("Raymarch & Formula Budget")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)

                if cache.fractalType == .constructionPrimitive {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Label("Analytic Base Shape", systemImage: "function")
                                .font(.caption.weight(.semibold))
                            Spacer()
                            Text("1 EVALUATION")
                                .font(.caption2.monospacedDigit().weight(.bold))
                                .foregroundStyle(.green)
                        }
                    }
                    .padding(8)
                    .background(Color.green.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                }

                transformationGroupBudgetSummary

                if qualityGoalPreference != .advanced {
                    HStack(spacing: 8) {
                        ForEach(QualityPreset.allCases, id: \.rawValue) { preset in
                            Button {
                                let values = preset.values(for: cache.fractalType)
                                cache.quality.baseFractalIterations = values.fractalIterations
                                cache.quality.baseMaxRaySteps = values.raySteps
                                cache.push(\.baseFractalIterations, value: values.fractalIterations)
                                cache.push(\.baseMaxRaySteps, value: values.raySteps)
                                appModel.animationManager?.markIterationBudgetUserOverridden()
                                appModel.preparePipeline(iterations: values.fractalIterations, raySteps: values.raySteps)
                            } label: {
                                VStack(spacing: 2) {
                                    Image(systemName: preset.icon).font(.caption)
                                    Text(preset.displayName).font(.caption2)
                                }
                                .frame(maxWidth: .infinity).padding(.vertical, 6)
                            }
                            .buttonStyle(.bordered)
                            .tint(QualityPreset.detect(
                                fractalIterations: cache.quality.baseFractalIterations,
                                raySteps: cache.quality.baseMaxRaySteps,
                                fractalType: cache.fractalType
                            ) == preset ? .blue : .secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    VStack(spacing: 12) {
                        if cache.fractalType != .constructionPrimitive {
                            CompactValueSlider(
                                title: "Formula Iterations",
                                value: Binding(
                                    get: { Float(cache.quality.baseFractalIterations) },
                                    set: {
                                        cache.quality.baseFractalIterations = Int($0)
                                        cache.push(\.baseFractalIterations, value: Int($0))
                                        appModel.animationManager?.markIterationBudgetUserOverridden()
                                    }
                                ),
                                range: ControlCatalog.iterations.range,
                                step: 1,
                                display: "\(cache.quality.baseFractalIterations)",
                                tint: .cyan,
                                onEditingChanged: { isEditing in
                                    guard !isEditing else { return }
                                    appModel.preparePipeline(
                                        iterations: cache.quality.baseFractalIterations,
                                        raySteps: cache.quality.baseMaxRaySteps
                                    )
                                }
                            )
                        }

                        CompactValueSlider(
                            title: "Max Ray Steps",
                            value: Binding(
                                get: { Float(cache.quality.baseMaxRaySteps) },
                                set: {
                                    cache.quality.baseMaxRaySteps = Int($0)
                                    cache.push(\.baseMaxRaySteps, value: Int($0))
                                    appModel.animationManager?.markIterationBudgetUserOverridden()
                                }
                            ),
                            range: ControlCatalog.maxRaySteps.range,
                            step: 8,
                            display: "\(cache.quality.baseMaxRaySteps)",
                            tint: .cyan,
                            onEditingChanged: { isEditing in
                                guard !isEditing else { return }
                                appModel.preparePipeline(
                                    iterations: cache.quality.baseFractalIterations,
                                    raySteps: cache.quality.baseMaxRaySteps
                                )
                            }
                        )
                    }
                }

                Divider().padding(.vertical, 2)

                // Detail budget (Mac/iOS resolution scale) / Priority (visionOS).
                performanceQualityControls
            })

            // ── Acceleration card (already carries its own card chrome) ──
            AnyView(fractalAccelerationSection)

            // Live performance dashboard sits last so the actionable controls —
            // Budget, Acceleration — lead the page on every device.
            #if os(iOS)
            if usesPhonePerformanceOrdering {
                AnyView(FPSIndicatorView())
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            #endif
            AnyView(PerformanceMetricsView(cache: cache))
        }
    }

    private var transformationGroupBudgets: [TransformationGroupBudget] {
        let stack = appModel.renderSettings.spaceWarpStack
        var result: [TransformationGroupBudget] = []
        var index = 0
        while index < stack.count {
            guard let groupID = stack[index].groupID else {
                index += 1
                continue
            }
            var end = index + 1
            while end < stack.count && stack[end].groupID == groupID { end += 1 }
            let enabledSteps = stack[index..<end].filter(\.isEnabled).count
            if enabledSteps > 0 {
                result.append(TransformationGroupBudget(
                    id: groupID,
                    steps: enabledSteps,
                    passes: stack[index].effectiveGroupIterations,
                    isMandelboxRecurrence:
                        stack[index].effectiveGroupMode == .mandelboxRecurrence
                ))
            }
            index = end
        }
        return result
    }

    @ViewBuilder
    private var transformationGroupBudgetSummary: some View {
        let groups = transformationGroupBudgets
        if !groups.isEmpty {
            VStack(alignment: .leading, spacing: 5) {
                Label("Transform Group Work", systemImage: "repeat")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.indigo)
                ForEach(Array(groups.enumerated()), id: \.element.id) { offset, group in
                    HStack(spacing: 6) {
                        Text(groups.count == 1 ? "Group" : "Group \(offset + 1)")
                        if group.isMandelboxRecurrence {
                            Text("+p₀")
                                .foregroundStyle(.orange)
                        }
                        Spacer()
                        Text("\(group.passes) passes × \(group.steps) steps = \(group.workPerSample)")
                            .monospacedDigit()
                    }
                    .font(.caption2)
                    .foregroundStyle(group.workPerSample > 32 ? .orange : .secondary)
                }
            }
            .padding(8)
            .background(Color.indigo.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
        }
    }

    /// Render-quality controls — compositor drawable quality plus optional MetalFX
    /// raymarch input scale where supported.
    @ViewBuilder
    private var performanceQualityControls: some View {
        // Every control here reads the same way: left = faster, right = sharper.
        #if os(macOS) || os(iOS)
        // ── MetalFX (Mac/iOS): pick the path, then how many pixels to render. ──
        let mode = MetalFXModeSetting.shared.mode
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("MetalFX", systemImage: "wand.and.rays")
                Spacer()
                LiveUpscalerPathText()
            }

            Picker("MetalFX", selection: Binding(
                get: { MetalFXModeSetting.shared.mode },
                set: { MetalFXModeSetting.shared.mode = $0 }
            )) {
                ForEach(MetalFXModeSetting.Mode.available) { m in
                    Text(m.title).tag(m)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            Text(mode.help)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if mode != .off {
                Toggle("Antialiasing", isOn: Binding(
                    get: { MetalFXModeSetting.shared.antialiases },
                    set: { MetalFXModeSetting.shared.antialiases = $0 }
                ))
                Text(mode == .temporal
                     ? "Smooths stair-stepped edges before a Spatial upscale. Temporal smooths edges itself, so this applies only while it falls back to a single-frame upscale."
                     : "Smooths stair-stepped edges and softens single-pixel specks in the rendered image before it is upscaled.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Text("Render Scale")
                Spacer()
                Text(mode == .off ? "100%" : "\(QualityConfig.displayedResolutionPercent(cache.quality.resolutionScale))%")
                    .fontWeight(.bold)
                    .monospacedDigit()
            }
            HStack(spacing: 10) {
                qualityEndLabel("Faster")
                ParameterSlider(value: Binding(
                    get: { cache.quality.resolutionScale },
                    set: { newValue in
                        let snapped = (newValue * 100).rounded() / 100
                        cache.quality.resolutionScale = snapped
                        cache.push(\.resolutionScale, value: snapped)
                    }
                ), in: ControlCatalog.resolutionScale.range, step: 0.01,
                   display: "\(QualityConfig.displayedResolutionPercent(cache.quality.resolutionScale))%",
                   entry: .percent, allowsRangeOverride: false)
                .accessibilityLabel(Text("Render Scale"))
                qualityEndLabel("Sharper")
            }
            .disabled(mode == .off)
            .opacity(mode == .off ? 0.45 : 1)
        }
        #endif

        #if os(visionOS)
        // ── Render Quality (Vision Pro compositor drawable resolution) ──
        // Auto: the governor picks the quality to hold frame rate (up to the
        // platform maximum). Manual: the slider sets it exactly.
        VStack(alignment: .leading, spacing: 8) {
            Toggle(isOn: Binding(
                get: { cache.quality.adaptiveRenderQualityEnabled },
                set: { v in
                    cache.quality.adaptiveRenderQualityEnabled = v
                    cache.push(\.adaptiveRenderQualityEnabled, value: v)
                }
            )) {
                HStack {
                    Text("Auto Quality")
                    Spacer()
                    if cache.quality.adaptiveRenderQualityEnabled {
                        LiveRenderQualityText()
                    }
                }
            }
            .tint(.cyan)

            if !cache.quality.adaptiveRenderQualityEnabled {
                HStack {
                    Text("Render Quality")
                    Spacer()
                    Text("\(Int((cache.quality.renderQuality * 100).rounded()))%")
                        .fontWeight(.bold)
                        .monospacedDigit()
                }
                HStack(spacing: 10) {
                    qualityEndLabel("Faster")
                    ParameterSlider(value: Binding(
                        get: { cache.quality.renderQuality },
                        set: { newValue in
                            let snapped = (newValue * 20).rounded() / 20   // 5% steps
                            cache.quality.renderQuality = snapped
                            cache.push(\.renderQuality, value: snapped)
                        }
                    ), in: QualityConfig.visionMinRenderQuality...QualityConfig.visionMaxRenderQuality, step: 0.05,
                       display: "\(Int((cache.quality.renderQuality * 100).rounded()))%",
                       entry: .percent, allowsRangeOverride: false)
                    .accessibilityLabel(Text("Render Quality"))
                    qualityEndLabel("Sharper")
                }
            }

            // ── Upscaling (foveated MetalFX spatial reconstruction) ──
            // The simulator has neither MetalFX nor a foveation map, so the
            // renderer always draws direct there and the control is left out.
            #if !targetEnvironment(simulator)
            let stops = Self.visionUpscaleStops
            let stopIndex = stops.firstIndex(of: QualityConfig.nearestVisionUpscaleScaleOption(cache.quality.visionUpscaleScale)) ?? stops.count - 1
            HStack {
                Text("Upscaling")
                Spacer()
                Text(stops[stopIndex] >= QualityConfig.visionUpscaleScaleOff ? "Off" : "\(Int((stops[stopIndex] * 100).rounded()))%")
                    .fontWeight(.bold)
                    .monospacedDigit()
            }
            .padding(.top, 4)
            HStack(spacing: 10) {
                qualityEndLabel("Faster")
                Slider(value: Binding(
                    get: { Double(stopIndex) },
                    set: { newValue in
                        let index = min(stops.count - 1, max(0, Int(newValue.rounded())))
                        cache.quality.visionUpscaleScale = stops[index]
                        cache.push(\.visionUpscaleScale, value: stops[index])
                    }
                ), in: 0...Double(stops.count - 1), step: 1)
                .tint(.cyan)
                .accessibilityLabel(Text("Upscaling"))
                qualityEndLabel("Sharper")
            }
            Text("Renders a fraction of the pixels and reconstructs the rest. Off renders every pixel.")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            // The control shows the stored setting; say so when the renderer
            // is using the developer override instead.
            if let override = QualityConfig.visionUpscaleOverrideScale() {
                Text("Overridden for this run by THRESHOLD_VISION_UPSCALE: \(Int((override * 100).rounded()))%\(override >= QualityConfig.visionUpscaleScaleOff ? " (off)" : "").")
                    .font(.caption2)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            #endif
        }
        #endif
    }

    /// Upscaling slider stops, left (fastest) to right (Off = every pixel).
    static let visionUpscaleStops: [Float] = [
        QualityConfig.visionUpscaleScale33,
        QualityConfig.visionUpscaleScale40,
        QualityConfig.visionUpscaleScale50,
        QualityConfig.visionUpscaleScale67,
        QualityConfig.visionUpscaleScale75,
        QualityConfig.visionUpscaleScaleOff,
    ]

    private func qualityEndLabel(_ text: String) -> some View {
        Text(text)
            .font(.caption2)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .fixedSize()
    }

    private func setDetailScale(_ value: Float) {
        let clamped = max(0.05, min(20.0, value))
        appModel.renderSettings.detailScale = clamped
        appModel.renderSettings.targetDetailScale = clamped
        cache.liveDetailScale = clamped
    }

    private func setDetailRotationEuler(_ eulerDegrees: SIMD3<Float>) {
        let q = quaternionFromEulerDegrees(eulerDegrees)
        appModel.renderSettings.worldRotation = q
        appModel.renderSettings.targetWorldRotation = q
        cache.liveWorldRotation = q
    }

    /// Set one Detail-rotation axis. Samples the LIVE quaternion at set-time:
    /// composing from the 0.5 s-stale `cache.liveWorldRotation` mirror made a
    /// drag after a grab rotation revert the gesture's yaw/roll with a visible
    /// snap-back (M32).
    private func setDetailRotationAxis(_ axis: Int, _ value: Float) {
        var e = eulerAngles(from: appModel.renderSettings.worldRotation)
        e[axis] = value
        setDetailRotationEuler(e)
    }
    
    /// Extract Euler angles (degrees) from a quaternion for display.
    private func eulerAngles(from q: simd_quatf) -> SIMD3<Float> {
        let sinP = 2.0 * (q.real * q.imag.y - q.imag.z * q.imag.x)
        let pitch: Float
        if abs(sinP) >= 1 {
            pitch = copysign(.pi / 2, sinP)
        } else {
            pitch = asin(sinP)
        }
        let sinYCosP = 2.0 * (q.real * q.imag.z + q.imag.x * q.imag.y)
        let cosYCosP = 1.0 - 2.0 * (q.imag.y * q.imag.y + q.imag.z * q.imag.z)
        let yaw = atan2(sinYCosP, cosYCosP)
        let sinRCosP = 2.0 * (q.real * q.imag.x + q.imag.y * q.imag.z)
        let cosRCosP = 1.0 - 2.0 * (q.imag.x * q.imag.x + q.imag.y * q.imag.y)
        let roll = atan2(sinRCosP, cosRCosP)
        let toDeg: Float = 180.0 / .pi
        return SIMD3<Float>(pitch * toDeg, yaw * toDeg, roll * toDeg)
    }

    /// Build quaternion from Euler angles in degrees using the same convention
    /// as eulerAngles(from:): x=pitch(Y-axis), y=yaw(Z-axis), z=roll(X-axis).
    private func quaternionFromEulerDegrees(_ euler: SIMD3<Float>) -> simd_quatf {
        let toRad: Float = .pi / 180.0
        let pitchY = euler.x * toRad
        let yawZ = euler.y * toRad
        let rollX = euler.z * toRad

        let qx = simd_quatf(angle: rollX, axis: SIMD3<Float>(1, 0, 0))
        let qy = simd_quatf(angle: pitchY, axis: SIMD3<Float>(0, 1, 0))
        let qz = simd_quatf(angle: yawZ, axis: SIMD3<Float>(0, 0, 1))

        return (qz * qy * qx).normalized
    }
}


/// Active MetalFX path (Temporal / Spatial / Direct), isolated from the
/// page's body like `LiveRenderQualityText`.
private struct LiveUpscalerPathText: View {
    @Environment(AppModel.self) private var appModel

    var body: some View {
        Text(appModel.renderMetrics.upscalerPath)
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
            .help("What the renderer is using right now.")
    }
}

/// Live render quality the adaptive governor is applying, isolated so the
/// ~2 Hz metrics updates don't invalidate the whole Quality page.
private struct LiveRenderQualityText: View {
    @Environment(AppModel.self) private var appModel

    var body: some View {
        let q = appModel.renderMetrics.renderQuality
        Text(q > 0 ? "now \(Int((q * 100).rounded()))%" : "")
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
    }
}
