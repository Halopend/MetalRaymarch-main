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

private struct TransformGroupIterationControls: View {
    let cache: ControlStateStore

    var body: some View {
        let groups = cache.transformGroupBudgets
        if !groups.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Label("Transform Group Iterations", systemImage: "repeat")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.indigo)
                ForEach(Array(groups.enumerated()), id: \.element.id) { offset, group in
                    let title = group.name ?? String(localized: "Group \(offset + 1)")
                    VStack(alignment: .leading, spacing: 2) {
                        CompactValueSlider(
                            title: title,
                            value: Binding(
                                get: { Float(group.passes) },
                                set: { cache.setTransformGroupIterations(Int($0.rounded()), for: group) }
                            ),
                            range: 1...Float(kMaxSpaceWarpGroupIterations),
                            step: 1,
                            display: "\(group.passes)",
                            tint: .indigo,
                            allowsRangeOverride: false
                        )
                        .disabled(!group.isEditable)

                        HStack(spacing: 6) {
                            if !group.isEditable { Image(systemName: "lock") }
                            if group.addsInput {
                                Text("+p₀").foregroundStyle(.orange)
                            }
                            Text("Steps per sample")
                            Spacer(minLength: 4)
                            Text(verbatim: "\(group.passes) × \(group.steps) = \(group.workPerSample)")
                                .monospacedDigit()
                        }
                        .font(.caption2)
                        .foregroundStyle(group.workPerSample > 32 ? .orange : .secondary)
                    }
                }
            }
            .padding(8)
            .background(Color.indigo.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
        }
    }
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
                        // Keeps device views; on a device with its own view
                        // the live camera goes there, not to the shared one.
                        original.storing(appModel.snapshotForSceneEdits(original),
                                         from: .current)
                    },
                    captureDeviceView: { preset, includingQuality in
                        appModel.liveDeviceFraming(for: preset, includingQuality: includingQuality)
                    },
                    onCreateScene: openNewSceneEditor,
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
                        case .shape(.formula):
                            fractalFormulaContent
                        case .shape(.primitives):
                            PrimitivesSection(
                                cache: cache,
                                formulaLibrary: appModel.formulaLibrary,
                                onNewPrimitive: primitiveAddAction,
                                onEditPrimitive: primitiveEditAction
                            )
                        case .shape(.hands):
                            fractalHandsContent
                        default:
                            EmptyView()
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                }

            case .shape(.encyclopedia):
                SymmetryEncyclopedia(showsTitle: !showsOuterNavigation)

            case .shape(.space):
                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: true) {
                        fractalSpaceContent
                            .padding(.horizontal, 16)
                            .padding(.vertical, 8)
                    }
                    .onAppear {
                        guard revealViewpointSafety else { return }
                        proxy.scrollTo("viewpointSafety", anchor: .top)
                        revealViewpointSafety = false
                    }
                }

            case .shape(.transformations):
                TransformPreviewScroll {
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
        TransformPreviewScroll {
            LazyVStack(alignment: .leading, spacing: 20) {
                fractalShapeContent
                TransformationsSection(renderSettings: appModel.renderSettings,
                                       cache: cache, parametersOnly: true, revealOperationID: .constant(nil))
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
                                       cache: cache, addMenuOnly: true, revealOperationID: .constant(nil))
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
                    Image(systemName: "hammer.fill")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .accessibilityLabel("Edit formula")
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
                        showToggle: false, allowsRangeOverride: false)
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
            // One row: title, the editor, then the formula that is loaded.
            let activeCustom = cache.fractalType == .custom ? appModel.activeEmbeddedFormula : nil
            HStack(spacing: 8) {
                // The short title keeps the row on one line in narrow panels.
                ViewThatFits(in: .horizontal) {
                    Label("Fractal Formula", systemImage: AppIcons.function)
                    Label("Formula", systemImage: AppIcons.function)
                }
                .font(.headline)
                .lineLimit(1)
                Button {
                    // Edits the loaded formula: the custom one, or a studio
                    // draft of the built-in one.
                    if let activeCustom {
                        openDistanceEstimatorStudio(editing: activeCustom)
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
                    Label("Edit", systemImage: "hammer.fill")
                        .lineLimit(1)
                }
                .controlSize(.small)
                .fixedSize()
                .layoutPriority(1)
                .help("Open the Metal DE Studio")
                Spacer(minLength: 4)
                Text(activeCustom?.name ?? cache.fractalType.displayName)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Text("A formula is a fractal on its own. For one solid to grow with Transformations, use Primitives.")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)

            Text("Switching formulas resets shape parameters to that formula's defaults.")
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity, alignment: .leading)

            FractalFormulaGrid(
                cache: cache,
                presetManager: appModel.presetManager,
                animationManager: appModel.animationManager,
                formulaLibrary: appModel.formulaLibrary,
                activeEmbeddedFormula: appModel.activeEmbeddedFormula,
                onAdd: formulaAddAction
            )
        }
    }

    /// The Add card opens the editor where one exists: a sheet on iPhone and
    /// iPad, a window on the Mac. Vision Pro has no formula editor.
    private var formulaAddAction: (() -> Void)? {
        #if os(iOS) || os(macOS)
        return { openDistanceEstimatorStudio() }
        #else
        return nil
        #endif
    }

    /// New Primitive opens the Studio on a primitive draft, where a Studio exists.
    private var primitiveAddAction: (() -> Void)? {
        #if os(iOS) || os(macOS)
        return { openDistanceEstimatorStudio(editing: FormulaEditorModel.newPrimitiveDraft()) }
        #else
        return nil
        #endif
    }

    private var primitiveEditAction: ((EmbeddedFormula) -> Void)? {
        #if os(iOS) || os(macOS)
        return { openDistanceEstimatorStudio(editing: $0, activatesImmediately: false) }
        #else
        return nil
        #endif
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
                .preset(.importFailed(String(localized: "Space warps are edited in Transformations, not in the Metal DE Studio."))))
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
                            if abs(v) < 0.02 { return String(localized: "Off") }
                            let amount = Double(abs(v)).formatted(.percent.precision(.fractionLength(0)))
                            return v < 0 ? String(localized: "Repel \(amount)") : String(localized: "Attract \(amount)")
                        })

                    CatalogSliderRow(spec: ControlCatalog.handAttractionBallScale, cache: cache, label: "Ball Size", icon: "circle.fill",
                        valueFormat: { v in let amount = Double(v).formatted(.percent.precision(.fractionLength(0))); return String(localized: "\(amount) of radius") })

                    CatalogSliderRow(spec: ControlCatalog.handAttractionSoftness, cache: cache, label: "Blend Softness", icon: "aqi.medium",
                        valueFormat: { v in String(format: "%.2f\u{00D7}", locale: .current, v) })

                    CatalogSliderRow(spec: ControlCatalog.handAttractionProjectionDistance, cache: cache, label: "Reach Offset", icon: "arrow.up.forward",
                        valueFormat: { v in v < 0.005 ? String(localized: "At hand") : String(localized: "\(Int((v * 100).rounded())) cm ahead") })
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
                            valueFormat: { v in String(localized: "\(Int((v * 100).rounded())) cm") })
                    }

                    Divider()
                    CatalogSliderRow(spec: ControlCatalog.handPredictionOffset, cache: cache, label: "Prediction Offset", icon: "clock.arrow.circlepath",
                        valueFormat: { v in
                            if abs(v) < 0.5 { return String(localized: "ARKit default") }
                            let ms = Int(v.rounded())
                            return v > 0 ? String(localized: "+\(ms) ms lead") : String(localized: "\(ms) ms lag")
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
                                valueFormat: { v in let amount = Double(v).formatted(.percent.precision(.fractionLength(0))); return String(localized: "\(amount) of ball") })

                            CatalogSliderRow(spec: ControlCatalog.handAttractionPocketSoftness, cache: cache, label: "Pocket Softness", icon: "aqi.low",
                                valueFormat: { v in String(format: "%.2f\u{00D7}", locale: .current, v) })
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
                                   cache: cache, revealOperationID: $revealTransformID)
        }
    }

    private var safetyBubbleSection: some View {
            // ── Viewpoint Safety ────────────────────────────────────────────
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label("Viewpoint Safety", systemImage: AppIcons.shieldLefthalfFilled)
                        .font(.headline)
                    Spacer()
                    Toggle("Viewpoint Safety", isOn: cacheBinding(\.safetyBubble.enabled))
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
                                Text(family.rawValue.localizedDisplay).tag(family)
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
        VStack(spacing: 12) {
            infiniteZoomControls
            ViewMovementPad()
            VStack(spacing: 10) {
                ViewRotationSphere()
                Divider()
                HStack {
                    Label("Zoom", systemImage: AppIcons.magnifyingglass).font(.caption)
                    Spacer()
                    Text(String(format: "%.2f×", locale: .current, cache.liveDetailScale))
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
                    showToggle: false, allowsRangeOverride: false)

                HStack {
                    #if os(visionOS)
                    Text("Pinch with both hands to rotate and zoom.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    #endif
                    Spacer()
                    Button {
                        appModel.renderSettings.resetDetailTransform()
                        cache.liveWorldRotation = appModel.renderSettings.worldRotation
                        cache.liveDetailScale = 1
                    } label: {
                        Label("Reset Rotation & Zoom", systemImage: AppIcons.arrowCounterclockwise)
                            .font(.caption)
                    }
                    .buttonStyle(.bordered)
                    .tint(.orange)
                    .controlSize(.small)
                }
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.purple.opacity(0.06)))

            safetyBubbleSection
                .id("viewpointSafety")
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
                                    help: LocalizedStringResource,
                                    onChange: @escaping (Float) -> Void) -> some View {
        Explained(help: help) {
            CompactValueSlider(
                title: title,
                value: Binding(get: { value }, set: { newValue in onChange(newValue) }),
                range: range,
                display: display,
                tint: .cyan
            )
        }
    }

    /// Compact toggle for the horizontal toggle grid. Its explanation is a
    /// tooltip, and appears in place when the section's info button is on.
    private func accelToggleCompact(_ title: LocalizedStringResource,
                                    isOn: Bool,
                                    help: LocalizedStringResource,
                                    status: AnyView? = nil,
                                    onChange: @escaping (Bool) -> Void) -> some View {
        Explained(help: help, status: status) {
            Toggle(isOn: Binding(get: { isOn }, set: { newValue in onChange(newValue) })) {
                Text(title).font(.caption).lineLimit(1).minimumScaleFactor(0.85)
            }
            .toggleStyle(.switch)
            .controlSize(.mini)
            .tint(.cyan)
        }
    }

    /// Controls used by the shared fragment render path. Distance Falloff is
    /// withheld until geometry, hit caches, and normals honor runtime iterations
    /// consistently in specialized pipelines.
    private var fractalAccelerationSection: some View {
        let twoCol = [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14)]
        let baking = ParameterCatalog.bakeStableShaderParameters
        let sceneAllowsCone = cache.quality.coneMarchingEnabled
        let coneOn = ConeMarchingSwitch.shared.enabled && sceneAllowsCone
        return ExplanationScope { explained in
          VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                Image(systemName: AppIcons.boltFill).foregroundStyle(.cyan)
                Text("Acceleration").font(.headline)
                Spacer(minLength: 0)
                ExplanationsToggle(isOn: explained)
            }

            // ── Cone marching: the switch and everything it governs. ──
            VStack(alignment: .leading, spacing: 8) {
                Explained(help: "Each ray is treated as a cone that widens with distance, and stops once the surface detail is smaller than the pixel it lands on. Applies to every scene. A scene can still turn cone marching off for itself in Edit Scene.") {
                    Toggle(isOn: Binding(
                        get: { ConeMarchingSwitch.shared.enabled },
                        set: { ConeMarchingSwitch.shared.enabled = $0 }
                    )) {
                        Label("Cone Marching", systemImage: "triangle")
                            .font(.subheadline.weight(.semibold))
                    }
                    .toggleStyle(.switch)
                    .tint(.cyan)
                }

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
                    Explained(help: "Stops each ray once the distance field fits inside its on-screen pixel footprint, so distant geometry resolves in far fewer steps. Faster in deep scenes; inflates distant silhouettes.") {
                        CompactValueSlider(
                            title: "Strength",
                            value: Binding(
                                get: { cache.quality.coneMarchStrength },
                                set: { cache.quality.coneMarchStrength = $0; cache.push(\.coneMarchStrength, value: $0) }
                            ),
                            range: ControlCatalog.coneMarchStrength.range,
                            display: cache.quality.coneMarchStrength < 0.01 ? String(localized: "Off")
                                : (Double(cache.quality.coneMarchStrength)).formatted(.percent.precision(.fractionLength(0))),
                            tint: .cyan,
                            valueIsOff: cache.quality.coneMarchStrength < 0.01
                        )
                    }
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

            // ── March bounds: where each ray starts and stops. ──
            marchBoundsGroup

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
                            help: "Compiles settled values directly into the shader as constants. After an edit, a value has to hold still before it is baked again. Until then the renderer reads live values, or uses an earlier bake whose values still match. Off uses the original uniform reads and floating-point rounding.",
                            status: AnyView(ShaderBakeStatusLabel(appModel: appModel))) { v in
                    baking.write(cache, v)
                }
            }
          }
          .padding()
          .background(Color.cyan.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
        }
    }

    /// The Bounding Shape (and the Room on visionOS) as the raymarcher's global
    /// early exit: the march starts where a ray enters the bound and stops where
    /// it leaves, and a ray that misses it is not marched. Same state as the
    /// Bounding page, which keeps the shape picker and the edge fade.
    private var marchBoundsGroup: some View {
        let _ = cache.spaceWarpPreviewRevision   // the stack itself is not observed
        let shapeOn = cache.quality.boundingSphereSkipEnabled
        let roomOn = cache.quality.boundToSpaceEnabled
        let endless = cache.spaceWarpStack.contains { $0.repeatsWithoutEnd }
        return VStack(alignment: .leading, spacing: 8) {
            Explained(help: "Rays start where they enter the bounding shape and stop where they leave it. Rays that miss it are not marched at all. Anything outside the shape is cut away.") {
                Toggle(isOn: Binding(get: { shapeOn }, set: { cache.setBoundingShapeEnabled($0) })) {
                    Label("Bounding Shape", systemImage: "circle.dashed.inset.filled")
                        .font(.subheadline.weight(.semibold))
                }
                .toggleStyle(.switch)
                .tint(Self.boundingShapeColor)
            }
            if shapeOn {
                accelSliderCompact("Size",
                            value: cache.quality.boundingShapeRadius,
                            range: ControlCatalog.boundingShapeRadius.range,
                            display: String(format: "%.2f", locale: .current, cache.quality.boundingShapeRadius),
                            help: "Radius of the boundary in model units. Smaller is faster, but cuts away more.") { v in
                    cache.quality.boundingShapeRadius = v; cache.push(\.boundingShapeRadius, value: v)
                }
            }
            #if os(visionOS)
            accelToggleCompact("Room",
                        isOn: roomOn,
                        help: "Rays start and stop at the walls of your room, measured in metres. Keeps the fractal inside the room.") { v in
                cache.setBoundToSpaceEnabled(v)
            }
            #endif
            if endless && !shapeOn && !roomOn {
                Label("This stack repeats without end, so every ray that misses marches to the view distance. A bound stops it.",
                      systemImage: "infinity")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button {
                openQuickToggleRoute(.shape(.bounding))
            } label: {
                Label("Shape and edge fade", systemImage: "arrow.up.forward")
            }
            .font(.caption)
            .buttonStyle(.borderless)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10).fill(Self.boundingShapeColor.opacity(0.08)))
    }

    // MARK: - Shape tab (rail sub-tab: Bounding)

    /// Bounding Shape/Radius/Fog controls on their own Shape rail tab. The bound
    /// is also the raymarcher's global early exit, so Acceleration repeats its
    /// switch and Size (`marchBoundsGroup`) over the same state.
    /// The containment cards beneath the Containment picker follow the
    /// selection: the card of whichever system was picked last (picker segment
    /// or side toggle) rises to the top, directly under the picker — even when
    /// a second system stays on (Custom), the card just activated still leads.
    var fractalBoundingContent: some View {
        boundingContent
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
                            display: Double(cache.quality.boundingShapeShadowDepth).formatted(.percent.precision(.fractionLength(0))),
                            help: "How far the darkening reaches in from the bounding edge, as a fraction of its radius.") { v in
                    cache.quality.boundingShapeShadowDepth = v; cache.push(\.boundingShapeShadowDepth, value: v)
                }
            }
        }
        .disabled(!boundingEdgeTreatmentActive)
        .opacity(boundingEdgeTreatmentActive ? 1 : 0.45)
    }

    private func openViewpointSafety() {
        revealViewpointSafety = true
        openQuickToggleRoute(.shape(.space))
    }

    /// Bounding shows the Safety switch alongside the outer bounds. Detailed
    /// viewpoint controls live on the View page.
    /// "Override Scene" (top right) holds this setup across scene loads.
    private var boundingContent: some View {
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
                #if os(visionOS)
                PassthroughToggle(asTile: true)
                #endif
                ControlIconTile(title: "Shape", systemImage: "circle.dashed.inset.filled",
                                isOn: cache.quality.boundingSphereSkipEnabled, tint: Self.boundingShapeColor) {
                    cache.setBoundingShapeEnabled(!cache.quality.boundingSphereSkipEnabled)
                }
                #if os(visionOS)
                ControlIconTile(title: "Room", systemImage: "house",
                                isOn: cache.quality.boundToSpaceEnabled, tint: Self.boundingRoomColor) {
                    cache.setBoundToSpaceEnabled(!cache.quality.boundToSpaceEnabled)
                }
                ControlIconTile(title: "Platform", systemImage: AppIcons.circleHexagongridFill,
                                isOn: cache.display.platformEnabled, tint: Self.boundingPlatformColor) {
                    cache.setPlatformEnabled(!cache.display.platformEnabled)
                }
                #endif
                ControlIconTile(title: "Safety", systemImage: "shield.lefthalf.filled",
                                isOn: cache.safetyBubble.enabled, tint: Self.boundingSafetyColor) {
                    // A hold navigates before release. Ignore a trailing button action.
                    guard currentRoute == .shape(.bounding) else { return }
                    cache.safetyBubble.enabled.toggle()
                    cache.push(\.safetyBubbleEnabled, value: cache.safetyBubble.enabled)
                }
                .overlay(alignment: .topTrailing) {
                    Image(systemName: "arrow.up.forward")
                        .font(.caption2.bold())
                        .padding(6)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
                .simultaneousGesture(LongPressGesture(minimumDuration: 0.4).onEnded { _ in
                    openViewpointSafety()
                })
                .accessibilityAction(named: Text("Open controls")) { openViewpointSafety() }
                .help("Press and hold to open Viewpoint Safety.")
            }

            boundingFadeControls

            if cache.quality.boundingSphereSkipEnabled {
                visionBoundingGroup("Shape", systemImage: "circle.dashed.inset.filled", color: Self.boundingShapeColor) {
                    boundingShapePicker
                    accelSliderCompact("Size",
                                value: cache.quality.boundingShapeRadius,
                                range: ControlCatalog.boundingShapeRadius.range,
                                display: String(format: "%.2f", locale: .current, cache.quality.boundingShapeRadius),
                                help: "Radius of the boundary in model units.") { v in
                        cache.quality.boundingShapeRadius = v; cache.push(\.boundingShapeRadius, value: v)
                    }
                }
            }

            #if os(visionOS)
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
            #endif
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
            Label(title.localizedDisplay, systemImage: systemImage)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(color)
            content()
                .tint(color)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10).fill(color.opacity(0.12)))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(color.opacity(0.45), lineWidth: 1))
    }

    #if os(visionOS)
    /// Room fallback dimensions (tucked away — only used before the room scan
    /// completes) plus the room contact shadow.
    private var roomFallbackAndAmbientSliders: some View {
        VStack(alignment: .leading, spacing: 8) {
            accelSliderCompact("Ambient",
                        value: cache.quality.boundAmbientStrength,
                        range: ControlCatalog.boundAmbientStrength.range,
                        display: Double(cache.quality.boundAmbientStrength).formatted(.percent.precision(.fractionLength(0))),
                        help: "Contact shadow from the room boundary. 0% disables it.") { value in
                cache.quality.boundAmbientStrength = value
                cache.push(\.boundAmbientStrength, value: value)
            }
            DisclosureGroup("Size before room scan") {
                accelSliderCompact("Width", value: cache.quality.boundSpaceWidth,
                            range: ControlCatalog.boundSpaceWidth.range,
                            display: LocaleFormat.length(meters: Double(cache.quality.boundSpaceWidth)),
                            help: "Used until a complete room scan is available.") { value in
                    cache.quality.boundSpaceWidth = value
                    cache.push(\.boundSpaceWidth, value: value)
                }
                accelSliderCompact("Depth", value: cache.quality.boundSpaceDepth,
                            range: ControlCatalog.boundSpaceDepth.range,
                            display: LocaleFormat.length(meters: Double(cache.quality.boundSpaceDepth)),
                            help: "Used until a complete room scan is available.") { value in
                    cache.quality.boundSpaceDepth = value
                    cache.push(\.boundSpaceDepth, value: value)
                }
                accelSliderCompact("Height", value: cache.quality.boundSpaceHeight,
                            range: ControlCatalog.boundSpaceHeight.range,
                            display: LocaleFormat.length(meters: Double(cache.quality.boundSpaceHeight)),
                            help: "Used until a complete room scan is available.") { value in
                    cache.quality.boundSpaceHeight = value
                    cache.push(\.boundSpaceHeight, value: value)
                }
            }
            .font(.caption)
        }
    }
    #endif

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
                ForEach(SafetyBubbleShapeFamily.allCases) { f in Text(f.rawValue.localizedDisplay).tag(f) }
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
                    Text(mode.rawValue.localizedDisplay).tag(mode)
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

    /// The edge treatment applies to both authored space and shape bounds.
    private var boundingEdgeTreatmentActive: Bool {
        cache.quality.boundingSphereSkipEnabled || cache.quality.boundToSpaceEnabled
    }

    // MARK: - Quality / Tuning

    @ViewBuilder
    var performanceTabContent: some View {
        performanceTuningContent
    }

    /// On iPhone the header drops the FPS headline; the live metrics card at
    /// the end of the page leads with it instead. iPad and Mac keep it in the
    /// section header.
    private var usesPhonePerformanceOrdering: Bool {
        usesPhoneWorkspaceLayout
    }

    /// Tuning header with the headline metric always one glance away when space
    /// and ordering permit it.
    private func performanceSectionHeader(
        _ title: String,
        systemImage: String,
        showsFPSIndicator: Bool = true
    ) -> some View {
        HStack {
            Label(title.localizedDisplay, systemImage: systemImage).font(.headline)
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
                    performanceReportStatus = String(localized: "Submitting…")
                    let report = appModel.makePerformanceReport()
                    Task { @MainActor in
                        let result = await UsageAnalytics.shared.submitPerformanceReport(report)
                        performanceReportStatus = switch result {
                        case .submitted: String(localized: "Report submitted.")
                        case .sharingDisabled: String(localized: "Enable anonymous analytics to submit.")
                        case .unavailable: String(localized: "CloudKit is unavailable right now.")
                        case .failed: String(localized: "Submission failed; please try again later.")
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

            // ── Budget card: formula iterations and ray steps, with the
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
                if !cache.usesFormulaIterations {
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

                TransformGroupIterationControls(cache: cache)

                if qualityGoalPreference != .advanced {
                    HStack(spacing: 8) {
                        ForEach(QualityPreset.allCases, id: \.rawValue) { preset in
                            Button {
                                let values = preset.values(for: cache.fractalType)
                                if cache.usesFormulaIterations {
                                    cache.quality.baseFractalIterations = values.fractalIterations
                                    cache.push(\.baseFractalIterations, value: values.fractalIterations)
                                }
                                cache.quality.baseMaxRaySteps = values.raySteps
                                cache.push(\.baseMaxRaySteps, value: values.raySteps)
                                appModel.animationManager?.markIterationBudgetUserOverridden()
                                appModel.preparePipeline(iterations: cache.quality.baseFractalIterations, raySteps: values.raySteps)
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
                        formulaIterationsSlider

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

            })

            // ── Resolution card: how many pixels are drawn (MetalFX on Mac
            //    and iOS, render quality and upscaling on Vision Pro). ──
            AnyView(ExplanationScope { explained in
                perfCard {
                    HStack(spacing: 6) {
                        Image(systemName: "aspectratio").foregroundStyle(.cyan)
                        Text("Resolution").font(.headline)
                        Spacer(minLength: 0)
                        ExplanationsToggle(isOn: explained)
                    }
                    performanceQualityControls(explained: explained.wrappedValue)
                }
            })

            // ── Acceleration card (already carries its own card chrome) ──
            AnyView(fractalAccelerationSection)

            // Live performance dashboard sits last so the actionable controls —
            // Budget, Resolution, Acceleration — lead the page on every device.
            // It carries its own FPS headline, so the phone needs no second one.
            AnyView(PerformanceMetricsView(cache: cache))

            #if os(macOS)
            AnyView(performanceReportCard)
            #endif
        }
    }

    private var formulaIterationsSlider: some View {
        let enabled = cache.usesFormulaIterations
        return CompactValueSlider(
            title: ControlCatalog.iterations.name,
            value: Binding(
                get: { Float(cache.quality.baseFractalIterations) },
                set: {
                    guard cache.usesFormulaIterations else { return }
                    cache.quality.baseFractalIterations = Int($0)
                    cache.push(\.baseFractalIterations, value: Int($0))
                    appModel.animationManager?.markIterationBudgetUserOverridden()
                }
            ),
            range: ControlCatalog.iterations.range,
            step: 1,
            display: enabled ? "\(cache.quality.baseFractalIterations)" : "—",
            tint: .cyan,
            valueIsOff: !enabled,
            rangeTitle: "Formula Iterations",
            onEditingChanged: { isEditing in
                guard !isEditing, cache.usesFormulaIterations else { return }
                appModel.preparePipeline(
                    iterations: cache.quality.baseFractalIterations,
                    raySteps: cache.quality.baseMaxRaySteps
                )
            }
        )
        .disabled(!enabled)
    }

    /// Render-quality controls — compositor drawable quality plus optional MetalFX
    /// raymarch input scale where supported.
    @ViewBuilder
    private func performanceQualityControls(explained: Bool) -> some View {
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

            if explained {
                Text(mode.help)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if mode != .off {
                Toggle("Antialiasing", isOn: Binding(
                    get: { MetalFXModeSetting.shared.antialiases },
                    set: { MetalFXModeSetting.shared.antialiases = $0 }
                ))
                if explained {
                    Text(mode == .temporal
                         ? "Smooths stair-stepped edges before a Spatial upscale. Temporal smooths edges itself, so this applies only while it falls back to a single-frame upscale."
                         : "Smooths stair-stepped edges and softens single-pixel specks in the rendered image before it is upscaled.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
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
                   display: (Double(QualityConfig.displayedResolutionPercent(cache.quality.resolutionScale)) / 100).formatted(.percent.precision(.fractionLength(0))),
                   entry: .percent, allowsRangeOverride: false,
                   notch: QualityConfig.halfResolutionScale,
                   dragSnap: QualityConfig.snapResolutionDrag)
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
                       display: Double(cache.quality.renderQuality).formatted(.percent.precision(.fractionLength(0))),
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
            // Auto Upscaling works under Auto Quality: the governor's Render
            // Quality is the throttle, the Upscaling stop the gear.
            let autoUpscaling = cache.quality.adaptiveRenderQualityEnabled && cache.quality.adaptiveUpscaleEnabled
            HStack {
                Text("Upscaling")
                Spacer()
                Text(autoUpscaling ? String(localized: "Auto") : (stops[stopIndex] >= QualityConfig.visionUpscaleScaleOff ? String(localized: "Off") : Double(stops[stopIndex]).formatted(.percent.precision(.fractionLength(0)))))
                    .fontWeight(.bold)
                    .monospacedDigit()
            }
            .padding(.top, 4)
            if cache.quality.adaptiveRenderQualityEnabled {
                Toggle(isOn: Binding(
                    get: { cache.quality.adaptiveUpscaleEnabled },
                    set: { v in
                        cache.quality.adaptiveUpscaleEnabled = v
                        cache.push(\.adaptiveUpscaleEnabled, value: v)
                    }
                )) {
                    HStack {
                        Text("Auto Upscaling")
                        Spacer()
                        if autoUpscaling {
                            LiveUpscaleStopText()
                        }
                    }
                }
                .tint(.cyan)
                if explained {
                    Text("Changes the upscaling step when Auto Quality stays at one end of its range for a few seconds. Starts from the step below.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack(spacing: 10) {
                qualityEndLabel("Faster")
                ParameterSlider(value: Binding(
                    get: { Double(stopIndex) },
                    set: { newValue in
                        let index = min(stops.count - 1, max(0, Int(newValue.rounded())))
                        cache.quality.visionUpscaleScale = stops[index]
                        cache.push(\.visionUpscaleScale, value: stops[index])
                    }
                ), in: 0...Double(stops.count - 1), step: 1, showsValue: false)
                .tint(.cyan)
                .accessibilityLabel(Text("Upscaling"))
                qualityEndLabel("Sharper")
            }
            if explained {
                Text("Renders a fraction of the pixels and reconstructs the rest. Off renders every pixel.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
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
        Text(text.localizedDisplay)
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
}


/// Active MetalFX path (Temporal / Spatial / Direct), isolated from the
/// page's body like `LiveRenderQualityText`.
private struct LiveUpscalerPathText: View {
    @Environment(AppModel.self) private var appModel

    var body: some View {
        Text(appModel.renderMetrics.upscalerPath.localizedDisplay)
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
            .help("What the renderer is using right now.")
    }
}

/// Upscaling step Auto Upscaling is using, isolated like
/// `LiveRenderQualityText`.
private struct LiveUpscaleStopText: View {
    @Environment(AppModel.self) private var appModel

    var body: some View {
        let stop = appModel.renderMetrics.upscaleScale
        Text(stop <= 0 ? "" : (stop >= QualityConfig.visionUpscaleScaleOff ? String(localized: "now Off") : String(localized: "now \(Double(stop).formatted(.percent.precision(.fractionLength(0))))")))
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
    }
}

/// Live render quality the adaptive governor is applying, isolated so the
/// ~2 Hz metrics updates don't invalidate the whole Quality page.
private struct LiveRenderQualityText: View {
    @Environment(AppModel.self) private var appModel

    var body: some View {
        let q = appModel.renderMetrics.renderQuality
        Text(q > 0 ? String(localized: "now \(Double(q).formatted(.percent.precision(.fractionLength(0))))") : "")
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
    }
}
