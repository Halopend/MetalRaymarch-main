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
                        // In Edit Mode this may first ask to save the open
                        // scene; the menu stays up for that question.
                        if appModel.openLibraryScene(preset) {
                            appModel.dismissMenuWindowForSceneLoad()
                        }
                    }
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            #if os(visionOS)
            // The page has the window to itself, beside the scene.
            case .shape(.formula) where FormulaStepsMode.shared.isOn && FormulaStepsMode.shared.isOutside:
                FormulaStepsWorkspace()
            #endif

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
                                onEditPrimitive: primitiveEditAction,
                                onResetAll: { appModel.resetSceneToFactoryDefaults() }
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
                .help("Open Metal Studio")
                #endif
            }

            Divider()

            // Formula-specific parameters (auto-generated from catalog.json;
            // Mandelbox's Scale is added inside the same card).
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

        }
    }

    private var fractalFormulaContent: some View {
        VStack(spacing: 12) {
            MissingContentNotice(missing: appModel.missingContentShown)
            // One row: title, the editor, then the formula that is loaded.
            let activeCustom = cache.fractalType == .custom ? appModel.activeEmbeddedFormula : nil
            HStack(spacing: 8) {
                // The short title keeps the row on one line in narrow panels.
                ViewThatFits(in: .horizontal) {
                    Label("Fractal Formula", systemImage: AppIcons.function)
                    Label("Formula", systemImage: AppIcons.function).fixedSize()   // The formula's name gives way first.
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
                .help("Open Metal Studio")
                StepByStepButton(cache: cache, renderSettings: appModel.renderSettings)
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

            FormulaStackSection(cache: cache, renderSettings: appModel.renderSettings)

            FractalFormulaGrid(
                cache: cache,
                formulaLibrary: appModel.formulaLibrary,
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
        // M4: Metal Studio's draft pipeline is fractal-only
        // (`FormulaEditorModel.currentDraft()` hardcodes `.fractal` and the
        // compile path registers `.custom` fractal descriptors) — seeding it
        // with a space-warp payload used to re-register the warp as the
        // ACTIVE custom fractal descriptor (corrupting its params) and wedge
        // the editor at `.blockedByParseIssues`. Keep warps out of the
        // editor; the Transformations rail edits warp instances instead.
        if let formula, formula.effectKind == .spaceWarp {
            appModel.errorReporter.report(
                .preset(.importFailed(String(localized: "Metal Studio cannot edit a space warp yet. Change its .threshfx file and import it again."))))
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
            ViewMovementPad()
            VStack(spacing: 10) {
                ViewRotationSphere()
                HStack {
                    Toggle("Snap Rotation", isOn: $rotationSnaps)
                    Spacer()
                    Picker("Snap increment", selection: $rotationSnapDegrees) {
                        ForEach([15, 30, 45, 60, 90], id: \.self) { Text("\($0)°").tag($0) }
                    }
                    .labelsHidden()
                    .fixedSize()
                    .disabled(!rotationSnaps)
                    .help("Rotation turns in steps of this angle.")
                }
                .font(.caption)
                .controlSize(.small)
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

                #if os(macOS)
                Toggle("Zoom to Surface", isOn: Binding(
                    get: { zoomsToSurface },
                    set: { zoomsToSurface = $0; appModel.renderSettings.zoomToSurfaceEnabled = $0 }
                ))
                .font(.caption)
                .controlSize(.small)
                .help("Scrolling or pinching zooms toward the surface in the center of the view, instead of the center of the shape. A Mandelbox without transforms, drawn by the Verified Engine, gains iterations where the view comes close to its surface, so it keeps its detail.")
                #endif

                #if !os(visionOS)
                Toggle("Zoom Fog Comp", isOn: Binding(
                    get: { cache.quality.zoomFogCompensationEnabled },
                    set: { appModel.controlAccessService.writeToggle($0, to: ControlID("toggle.quality.zoomFog")) }
                ))
                .font(.caption)
                .controlSize(.small)
                .help("Keeps fog at the same distance when you zoom out.")
                #endif

                HStack {
                    #if os(visionOS)
                    Text("Pinch with both hands to rotate and zoom.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    #endif
                    Spacer()
                    Button {
                        appModel.centerView()
                    } label: {
                        Label("Centre View", systemImage: "scope")
                            .font(.caption)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("Squares the view to the shape's nearest axis and centres it, keeping depth and zoom.")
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

    // ── Advanced page: the gamut of march speedup techniques ──
    // Each control trades a little quality for frame rate in a different way.
    // Bindings write the live RenderSettings (via cache.push) and the UI cache.
    // Defaults reproduce the renderer's prior behavior, so an untouched panel is
    // a no-op.

    private func accelSliderCompact(_ title: String,
                                    value: Float,
                                    range: ClosedRange<Float>,
                                    display: String,
                                    help: LocalizedStringResource,
                                    spec: ControlSpec? = nil,
                                    onChange: @escaping (Float) -> Void) -> some View {
        Explained(help: help) {
            CompactValueSlider(
                title: title,
                value: Binding(get: { value }, set: { newValue in onChange(newValue) }),
                range: range,
                display: display,
                tint: .cyan,
                spec: spec
            )
        }
    }

    /// One switch per row: its name on the left, the switch at the right edge,
    /// so the switches line up. Its explanation is a tooltip, and appears in
    /// place when the section's info button is on.
    private func accelToggleCompact(_ title: LocalizedStringResource,
                                    isOn: Bool,
                                    help: LocalizedStringResource,
                                    onChange: @escaping (Bool) -> Void) -> some View {
        Explained(help: help) {
            Toggle(isOn: Binding(get: { isOn }, set: { newValue in onChange(newValue) })) {
                Text(title).font(.caption).lineLimit(1).minimumScaleFactor(0.85)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .toggleStyle(.switch)
            .compactSwitchSize()
            .tint(.cyan)
        }
    }

    /// Controls used by the shared fragment render path. Distance Falloff is
    /// withheld until geometry, hit caches, and normals honor runtime iterations
    /// consistently in specialized pipelines.
    private var fractalAccelerationSection: some View {
        let sceneAllowsCone = cache.quality.coneMarchingEnabled
        let coneOn = ConeMarchingSwitch.shared.enabled && sceneAllowsCone
        return ExplanationScope { explained in
          VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                Image(systemName: AppIcons.boltFill).foregroundStyle(.cyan)
                Text("Advanced").font(.headline)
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
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .toggleStyle(.switch)
                    .compactSwitchSize()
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
                }
                .disabled(!coneOn)
                .opacity(coneOn ? 1 : 0.45)
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.cyan.opacity(0.08)))

            // ── Everything else, one group per column when there is room. ──
            let columns = qualityPageWidth >= 560
                ? AnyLayout(HStackLayout(alignment: .top, spacing: 12))
                : AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
            columns {
                engineSwitches
                VStack(alignment: .leading, spacing: 12) {
                    speedSwitches
                    diagnosticSwitches
                }
            }
          }
          .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { qualityPageWidth = $0 }
          .padding(12)
          .background(Color.cyan.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
        }
    }

    private func advancedGroup<Content: View>(_ title: LocalizedStringKey, systemImage: String,
                                              @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: systemImage).font(.subheadline.weight(.semibold))
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.cyan.opacity(0.08)))
    }

    private var speedSwitches: some View {
        advancedGroup("Speed", systemImage: "speedometer") {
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
        }
    }

    /// Which engine draws, and what is compiled into its shader. Every row stays
    /// whichever engine draws, dimmed while it does not apply, so that no switch
    /// moves when another one changes or when the engine takes over.
    private var engineSwitches: some View {
        let engine = EngineTrialSwitch.shared
        let baking = ParameterCatalog.bakeStableShaderParameters
        return advancedGroup("Engine", systemImage: "cpu") {
            accelToggleCompact("Verified Engine",
                        isOn: engine.enabled,
                        help: "Draws a scene with the new engine when it supports everything in it. The platform and Hand Attraction are left out. The Standard Engine draws every other scene.") { v in
                engine.enabled = v
            }
            Text(engine.enabled ? engine.status.title : EngineTrialSwitch.standardName)
                .font(.caption2).foregroundStyle(.secondary)
                .lineLimit(1).minimumScaleFactor(0.8)

            accelToggleCompact("Share Rays Through Glow",
                        isOn: engine.sharesGlow,
                        help: "In scenes with Glow or Bloom, nearby rays start together, which draws the scene faster. The glow can differ a little. Scenes with Iteration Glow stay as they are. Off again at the next launch.") { v in
                engine.sharesGlow = v
            }
            .disabled(!engine.enabled)
            .opacity(engine.enabled ? 1 : 0.45)

            accelToggleCompact("Adaptive Sampling",
                        isOn: engine.adaptiveSampling,
                        help: "Traces every second pixel, then traces the rest only where neighbors differ. Smooth areas are interpolated. Needs the Verified Engine.") { v in
                engine.adaptiveSampling = v
            }
            .disabled(!engine.enabled)
            .opacity(engine.enabled ? 1 : 0.45)

            accelToggleCompact("Wavefront Rendering",
                        isOn: engine.wavefront,
                        help: "Puts all rays in one queue, so finished ones make room for the next right away. Most scenes get faster. With Adaptive Sampling, it starts from every fourth pixel and can miss a little more fine detail. Needs the Verified Engine.") { v in
                engine.wavefront = v
            }
            .disabled(!engine.enabled)
            .opacity(engine.enabled ? 1 : 0.45)

            Explained(help: "How near a surface a ray counts as landed in the Verified Engine, in pixels. Wider is faster, and smooths away finer detail. Saved with the scene.") {
                CompactValueSlider(
                    title: ControlCatalog.hitDistance.name,
                    value: Binding(
                        get: { cache.quality.hitDistance },
                        set: { cache.quality.hitDistance = $0; cache.push(\.hitDistance, value: $0) }
                    ),
                    range: ControlCatalog.hitDistance.range,
                    display: Double(cache.quality.hitDistance).formatted(.number.precision(.fractionLength(1))),
                    tint: .cyan
                )
            }
            .disabled(!engine.enabled)
            .opacity(engine.enabled ? 1 : 0.45)

            // The Standard Engine bakes by itself while this is on. The Verified Engine bakes when asked to, with the button.
            accelToggleCompact("Bake Parameters",
                        isOn: baking.read(cache),
                        help: "Compiles settled values directly into the shader as constants. After an edit, a value has to hold still before it is baked again. Until then the renderer reads live values, or uses an earlier bake whose values still match. Off uses the original uniform reads and floating-point rounding.") { v in
                baking.write(cache, v)
            }
            .disabled(engine.draws)
            .opacity(engine.draws ? 0.45 : 1)
            HStack(spacing: 8) {
                ShaderStatusLabel(appModel: appModel).font(.caption2)
                Spacer(minLength: 0)
                Button { appModel.requestShaderBake() } label: { Label("Bake", systemImage: "oven") }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("Compiles the shape's current values into the shader, which draws it faster. Lasts until one of them changes, also by music or animation.")
                    .disabled(!engine.draws)
            }
        }
    }

    private var diagnosticSwitches: some View {
        advancedGroup("Diagnostics", systemImage: "eye") {
            accelToggleCompact("Raymarch Heatmap",
                        isOn: MarchHeatmapSwitch.shared.enabled,
                        help: "Shows how many steps each ray took to converge instead of the image. Blue is few steps and red is most of the Max Ray Steps budget. White rays ran out of steps. Black rays never marched. Not saved with the scene.") { v in
                MarchHeatmapSwitch.shared.enabled = v
            }
            #if os(visionOS)
            accelToggleCompact("Foveation View",
                        isOn: FoveationViewSwitch.shared.enabled,
                        help: "Colours the picture by how closely rays are spaced. Red is the sharpest area and blue the coarsest. If the red area moves with your eyes, foveation is following your gaze. Not saved with the scene.") { v in
                FoveationViewSwitch.shared.enabled = v
            }
            #endif
        }
    }

    // MARK: - Shape tab (rail sub-tab: Bounding)

    /// Bounding Shape/Radius/Fog controls on their own Shape rail tab.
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
                .compactSwitchSize()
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
                                help: "Radius of the boundary in model units.",
                                spec: ControlCatalog.boundingShapeRadius) { v in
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

    /// The edge treatment applies to both authored space and shape bounds.
    private var boundingEdgeTreatmentActive: Bool {
        cache.quality.boundingSphereSkipEnabled || cache.quality.boundToSpaceEnabled
    }

    // MARK: - Quality / Tuning

    @ViewBuilder
    var performanceTabContent: some View {
        switch currentRoute {
        case .quality(.advanced):
            fractalAccelerationSection
        case .quality(.metrics):
            VStack(spacing: 12) {
                PerformanceMetricsView(cache: cache)
                #if os(macOS)
                performanceReportCard
                #endif
            }
        default:
            performanceTuningContent
        }
    }

    /// On iPhone the Budget header drops the FPS headline, which is on the
    /// Metrics page. iPad and Mac keep it in the section header.
    private var usesPhonePerformanceOrdering: Bool {
        usesPhoneWorkspaceLayout
    }

    /// Standard Performance-tab card chrome — matches the Advanced page so
    /// every Tuning group reads as the same kind of panel.
    @ViewBuilder
    private func perfCard<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color.cyan.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
    }

    #if os(macOS)
    private var performanceReportCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Label("Performance Report", systemImage: "waveform.path.ecg")
                    .font(.headline)
                Spacer(minLength: 4)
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
                .controlSize(.small)
                .disabled(!UsageAnalytics.shared.analyticsEnabled)
            }

            Text(performanceReportStatus
                 ?? String(localized: "Sends this device's frame timings anonymously. MetricKit reports are sent automatically."))
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color.indigo.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
    }
    #endif

    /// The iteration and ray-step budget, and render resolution.
    private var performanceTuningContent: some View {
        // Two masonry columns once the panel is wide enough for two cards;
        // Keep the large card trees out of one deeply nested SwiftUI type;
        // runtime metadata decoding otherwise overflows while opening Tuning.
        SettingsMasonryLayout(columns: qualityPageWidth >= 688 ? 2 : 1, spacing: 12, rowSpacing: 12) {
            AnyView(performanceBudgetCard)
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
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { qualityPageWidth = $0 }
    }

    /// Formula iterations and ray steps: presets (Simplified) or sliders
    /// (Advanced), plus transform-group passes, which also run inside every
    /// distance sample.
    private var performanceBudgetCard: some View {
        let activePreset = QualityPreset.detect(
            fractalIterations: cache.quality.baseFractalIterations,
            raySteps: cache.quality.baseMaxRaySteps,
            fractalType: cache.fractalType
        )
        return perfCard {
            HStack(spacing: 6) {
                Image(systemName: "chart.bar.fill").foregroundStyle(.cyan)
                Text("Budget").font(.headline)
                Spacer(minLength: 4)
                // The live FPS badge rides along when it fits; the Metrics
                // page carries the full readout either way.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        budgetGoalPicker
                        if !usesPhonePerformanceOrdering { FPSIndicatorView() }
                    }
                    budgetGoalPicker
                }
            }

            if !cache.usesFormulaIterations {
                HStack {
                    Label("Analytic Base Shape", systemImage: "function")
                        .font(.caption.weight(.semibold))
                    Spacer()
                    Text("1 EVALUATION")
                        .font(.caption2.monospacedDigit().weight(.bold))
                        .foregroundStyle(.green)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(Color.green.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
            }

            TransformGroupIterationControls(cache: cache)

            if qualityGoalPreference != .advanced {
                HStack(spacing: 6) {
                    ForEach(QualityPreset.allCases, id: \.rawValue) { preset in
                        Button {
                            applyQualityPreset(preset)
                        } label: {
                            Label(preset.displayName, systemImage: preset.icon)
                                .font(.caption)
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .tint(activePreset == preset ? .blue : .secondary)
                    }
                }
                // What the presets actually set, so Simplified is not a black box.
                HStack(spacing: 4) {
                    if cache.usesFormulaIterations {
                        Text("\(cache.quality.baseFractalIterations) iterations")
                        Text(verbatim: "·")
                    }
                    Text("\(cache.quality.baseMaxRaySteps) ray steps")
                    if activePreset == nil {
                        Text(verbatim: "·")
                        Text("Custom").foregroundStyle(.orange)
                    }
                    Spacer(minLength: 0)
                }
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
            } else {
                VStack(spacing: 10) {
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
                        spec: ControlCatalog.maxRaySteps,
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
        }
    }

    private var budgetGoalPicker: some View {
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
        .fixedSize()
    }

    private func applyQualityPreset(_ preset: QualityPreset) {
        let values = preset.values(for: cache.fractalType)
        if cache.usesFormulaIterations {
            cache.quality.baseFractalIterations = values.fractalIterations
            cache.push(\.baseFractalIterations, value: values.fractalIterations)
        }
        cache.quality.baseMaxRaySteps = values.raySteps
        cache.push(\.baseMaxRaySteps, value: values.raySteps)
        appModel.animationManager?.markIterationBudgetUserOverridden()
        appModel.preparePipeline(iterations: cache.quality.baseFractalIterations, raySteps: values.raySteps)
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
            spec: ControlCatalog.iterations,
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
        // Every slider here runs from faster (left) to sharper (right).
        #if os(macOS) || os(iOS)
        // ── Anti-aliasing (Mac/iOS): pick the method, then how many pixels to render. ──
        let method = MetalFXModeSetting.shared.method
        VStack(alignment: .leading, spacing: 8) {
            // Label, path picker and what the renderer is actually using, on
            // one line when they fit.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    Label("Anti-Aliasing", systemImage: "wand.and.rays")
                        .lineLimit(1)
                        .fixedSize()
                    metalFXModePicker
                    Spacer(minLength: 4)
                    LiveUpscalerPathText()
                }
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Label("Anti-Aliasing", systemImage: "wand.and.rays")
                        Spacer()
                        LiveUpscalerPathText()
                    }
                    metalFXModePicker
                }
            }

            if explained {
                Text(method.help)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if method == .temporal, !MetalFXModeSetting.temporalFits(scale: cache.quality.resolutionScale) {
                Text("Temporal starts at \(MetalFXModeSetting.temporalMinimumPercent)% Render Scale. Below that, each frame is smoothed on its own.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if MetalFXModeSetting.frameInterpolationAvailable {
                Toggle(isOn: Binding(
                    get: { MetalFXModeSetting.shared.frameInterpolation },
                    set: { MetalFXModeSetting.shared.frameInterpolation = $0 }
                )) {
                    HStack(spacing: 6) {
                        Text("Frame Interpolation")
                        Text("Experimental")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.orange)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(Color.orange.opacity(0.15)))
                    }
                }
                .tint(.cyan)
                .help(MetalFXModeSetting.frameInterpolationHelp)
                LiveFrameInterpolationNote()
                if explained {
                    Text(MetalFXModeSetting.frameInterpolationHelp)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            // The slider shows its own value, so the label shares its row.
            HStack(spacing: 8) {
                Text("Render Scale")
                    .font(.caption)
                    .lineLimit(1)
                    .fixedSize()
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
            }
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
                    Text("Lowers the upscaling step first when frames run slow. Auto Quality drops only once the lowest step is reached. Starts from the step below.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack(spacing: 10) {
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

    #if os(macOS) || os(iOS)
    private var metalFXModePicker: some View {
        Picker("Anti-Aliasing", selection: Binding(
            get: { MetalFXModeSetting.shared.method },
            set: { MetalFXModeSetting.shared.method = $0 }
        )) {
            ForEach(MetalFXModeSetting.Method.available) { m in
                Text(m.title).tag(m)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
    }
    #endif

    /// Upscaling slider stops, left (fastest) to right (Off = every pixel).
    static let visionUpscaleStops: [Float] = [
        QualityConfig.visionUpscaleScale33,
        QualityConfig.visionUpscaleScale40,
        QualityConfig.visionUpscaleScale50,
        QualityConfig.visionUpscaleScale67,
        QualityConfig.visionUpscaleScale75,
        QualityConfig.visionUpscaleScaleOff,
    ]

    private func setDetailScale(_ value: Float) {
        let clamped = max(0.05, min(20.0, value))
        appModel.renderSettings.detailScale = clamped
        appModel.renderSettings.targetDetailScale = clamped
        cache.liveDetailScale = clamped
    }
}


/// Active MetalFX path (Temporal / Spatial / Direct) and edge pass, isolated from the
/// page's body like `LiveRenderQualityText`.
private struct LiveUpscalerPathText: View {
    @Environment(AppModel.self) private var appModel

    var body: some View {
        Text(appModel.renderMetrics.upscalerReadout)
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
            .help("What the renderer is using right now.")
    }
}

/// Why frame interpolation is on but not running, isolated like
/// `LiveUpscalerPathText` so the renderer's updates redraw only this line.
private struct LiveFrameInterpolationNote: View {
    @Environment(AppModel.self) private var appModel

    var body: some View {
        if let note = appModel.renderMetrics.frameInterpolationStatus.note {
            Text(note)
                .font(.caption2)
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
        }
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
