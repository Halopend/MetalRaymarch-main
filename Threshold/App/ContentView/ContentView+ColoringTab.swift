//
//  ContentView+ColoringTab.swift
//  Threshold
//
//  Coloring tab UI extracted from ContentView.swift (Phase C refactor).
//  Stored properties remain on the main `ContentView` struct.
//

import SwiftUI

extension ContentView {
    private enum OutputFilter: String, CaseIterable, Identifiable {
        case none = "None"
        case edgeDetection = "Edge Detection (Canny-style)"
        case convolution = "Convolution"
        case differenceOfGaussians = "Difference of Gaussians"

        var id: Self { self }
    }

    // ═══════════════════════════════════════════════════════════════════════════
    // MARK: - Coloring Tab
    // ═══════════════════════════════════════════════════════════════════════════
    
    var coloringTabContent: some View {
        @Bindable var navigation = appModel.navigationStore
        return VStack(spacing: 0) {
            if currentRoute == .look(.color) {
                Picker("Color Controls", selection: $navigation.colorPanel) {
                    ForEach(NavigationStore.ColorPanel.allCases, id: \.self) { panel in
                        Text(panel.rawValue.localizedDisplay).tag(panel)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16).padding(.top, 8)
            }
            ScrollView(.vertical, showsIndicators: true) {
                VStack(spacing: 12) {
                    switch currentRoute {
                    case .look(.color):
                        switch navigation.colorPanel {
                        case .gradients: coloringGradientContent
                        case .lighting: coloringLightingContent
                        }
                    case .look(.mapping): coloringMappingContent
                    case .look(.grading): coloringGradingContent
                    default: EmptyView()
                    }
                }
                .padding(.horizontal, 16).padding(.vertical, 8)
            }
            .id(navigation.colorPanel)
        }
    }
    
    private var coloringGradientContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Gradient Coloring", systemImage: AppIcons.paintbrushFill)
                    .font(.headline)
                Spacer()
                Text("Current: \(cache.color.gradientState.gradientPreset?.displayName ?? cache.gradientLibrary.savedCustomGradients.first(where: { $0.id == cache.color.gradientState.gradient.id })?.name ?? "Custom")")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.blue)
                    .lineLimit(1)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(Color.blue.opacity(0.12)))
            }
            Button {
                showStopsPopover = true
            } label: {
                GradientPreviewBar(gradient: cache.color.gradientState.gradient)
                    .frame(height: 28)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .contentShape(RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.4), lineWidth: 1))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Edit gradient colors")
            .accessibilityHint("Opens the gradient stop editor")
            .popover(isPresented: $showStopsPopover, arrowEdge: .bottom) {
                GradientStopsPopover(cache: cache)
            }
            // ── Saved Custom Gradients ──
            HStack {
                Text("Saved").font(.subheadline).foregroundColor(.secondary)
                Spacer()
                if !cache.gradientLibrary.savedCustomGradients.isEmpty {
                    Text("\(cache.gradientLibrary.savedCustomGradients.count)").font(.caption2).foregroundStyle(.tertiary)
                }
            }
            if cache.gradientLibrary.savedCustomGradients.isEmpty {
                Text("Edit a gradient and tap Save to build your library.")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 100, maximum: 180), spacing: 6)], spacing: 6) {
                    ForEach(Array(cache.gradientLibrary.savedCustomGradients.enumerated()), id: \.element.id) { index, saved in
                        let isActive = cache.color.gradientState.gradientPreset == nil && cache.color.gradientState.gradient.id == saved.id
                        Button {
                            cache.applySavedGradient(saved)
                        } label: {
                            VStack(spacing: 3) {
                                GradientPreviewBar(gradient: saved)
                                    .frame(height: 10)
                                    .clipShape(RoundedRectangle(cornerRadius: 3))
                                    .allowsHitTesting(false)
                                Text(saved.name).font(.caption2).lineLimit(1)
                                if isActive {
                                    Label("Selected", systemImage: AppIcons.checkmarkCircleFill)
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(.blue)
                                }
                            }.frame(maxWidth: .infinity).padding(.vertical, 4)
                        }
                        .buttonStyle(.bordered)
                        .tint(isActive ? .purple : .indigo)
                        .accessibilityAddTraits(isActive ? .isSelected : [])
                        .contextMenu {
                            Button {
                                renamingGradientName = saved.name
                                renamingGradientIndex = index
                            } label: {
                                Label("Rename", systemImage: AppIcons.pencil)
                            }
                            Button {
                                cache.updateSavedGradient(at: index)
                            } label: {
                                Label("Overwrite with Current", systemImage: AppIcons.arrowDownCircle)
                            }
                            Divider()
                            Button(role: .destructive) {
                                cache.deleteSavedGradient(at: index)
                            } label: {
                                Label("Delete", systemImage: AppIcons.trash)
                            }
                        }
                        .onLongPressGesture(minimumDuration: 0.5) {
                            renamingGradientName = saved.name
                            renamingGradientIndex = index
                        }
                    }
                }
            }
            
            // ── Presets ──
            Text("Presets").font(.subheadline).foregroundColor(.secondary)
                .padding(.top, 4)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 100, maximum: 180), spacing: 6)], spacing: 6) {
                ForEach(GradientPreset.allCases, id: \.rawValue) { preset in
                    let isSelected = cache.color.gradientState.gradientPreset == preset
                    Button { cache.applyGradientPreset(preset) } label: {
                        VStack(spacing: 3) {
                            Image(systemName: preset.icon).font(.caption)
                            Text(preset.displayName).font(.caption2).lineLimit(1)
                            if isSelected {
                                Label("Selected", systemImage: AppIcons.checkmarkCircleFill)
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.blue)
                            }
                        }.frame(maxWidth: .infinity).padding(.vertical, 4)
                    }
                    .buttonStyle(.bordered)
                    .tint(isSelected ? .blue : .secondary)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }

            // ── Save / Edit Buttons ──
            HStack(spacing: 8) {
                Button { showStopsPopover = true } label: {
                    Label("Edit Gradient", systemImage: AppIcons.sliderHorizontal3)
                        .font(.caption)
                }
                .buttonStyle(.bordered).tint(cache.color.gradientState.gradientPreset == nil ? .blue : .secondary)
            }
        }
        .alert("Rename Gradient", isPresented: .init(
            get: { renamingGradientIndex != nil },
            set: { if !$0 { renamingGradientIndex = nil } }
        )) {
            TextField("Name", text: $renamingGradientName)
            Button("Cancel", role: .cancel) { renamingGradientIndex = nil }
            Button("Rename") {
                if let idx = renamingGradientIndex {
                    cache.renameSavedGradient(at: idx, to: renamingGradientName)
                }
                renamingGradientIndex = nil
            }
        } message: {
            Text("Enter a new name for this gradient")
        }
    }
    
    private var coloringMappingContent: some View {
        VStack(spacing: 12) {
            HStack {
                Label("Mapping Mode", systemImage: AppIcons.target).font(.headline)
                Spacer()
                Text(cache.color.gradientState.gradient.mappingMode.displayName)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.blue)
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(Capsule().fill(Color.blue.opacity(0.12)))
            }

            LazyVGrid(columns: [GridItem(.adaptive(minimum: 120, maximum: 220), spacing: 8)], spacing: 8) {
                ForEach(ColorMappingMode.allCases, id: \.rawValue) { mode in
                    let isSelected = cache.color.gradientState.gradient.mappingMode == mode
                    Button {
                        cache.color.gradientState.gradient.mappingMode = mode
                        cache.push(\.colorMappingMode, value: mode)
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            // Fixed icon box, a checkmark that is always laid
                            // out, and two reserved description lines keep
                            // every card the same height.
                            HStack(spacing: 5) {
                                Image(systemName: mappingModeIcon(mode))
                                    .font(.caption)
                                    .frame(width: 14, height: 14)
                                    .foregroundStyle(isSelected ? Color.blue : .secondary)
                                Text(mode.displayName)
                                    .font(.caption.weight(.semibold))
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.85)
                                Spacer(minLength: 0)
                                Image(systemName: AppIcons.checkmarkCircleFill)
                                    .font(.caption2)
                                    .foregroundStyle(.blue)
                                    .opacity(isSelected ? 1 : 0)
                                    .accessibilityHidden(true)
                            }
                            Text(mappingModeDescription(mode))
                                .font(.system(size: 9))
                                .foregroundStyle(.tertiary)
                                .multilineTextAlignment(.leading)
                                .lineLimit(2, reservesSpace: true)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 7)
                        .background(
                            RoundedRectangle(cornerRadius: 8)
                                .fill(isSelected ? Color.blue.opacity(0.18) : Color.white.opacity(0.05))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8)
                                .strokeBorder(isSelected ? Color.blue.opacity(0.5) : Color.secondary.opacity(0.12), lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(mode.displayName)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }

            // Gradient transform controls
            VStack(spacing: 4) {
                CatalogSliderRow(spec: ControlCatalog.gradientRepeat, cache: cache, label: "Repeat", icon: "repeat")
                Divider().padding(.leading, 159)
                CatalogSliderRow(spec: ControlCatalog.gradientOffset, cache: cache, label: "Offset", icon: "arrow.right",
                    musicTargetID: ParameterTargetID.Effect.gradientOffset,
                    onChanged: { cache.commitGradientOffset() })
                Divider().padding(.leading, 159)
                CatalogSliderRow(spec: ControlCatalog.gradientSmoothing, cache: cache, label: "Gradient Easing", icon: "waveform.path")
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.purple.opacity(0.06)))

            Divider()

            // Color blend controls
            VStack(spacing: 4) {
                if cache.color.gradientState.gradient.mappingMode == .blended {
                    CatalogSliderRow(spec: ControlCatalog.colorMix, cache: cache, label: "Trap / Iteration Mix", icon: "circle.lefthalf.filled")
                    Divider().padding(.leading, 159)
                }
                CatalogSliderRow(spec: ControlCatalog.colorIterations, cache: cache,
                                 label: "Color Iterations", icon: "number",
                                 enabled: .constant(cache.usesFormulaIterations))
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.indigo.opacity(0.06)))
        }
    }

    private func mappingModeIcon(_ mode: ColorMappingMode) -> String {
        switch mode {
        case .orbitTrap:  return "scope"
        case .iterations: return "number.circle"
        case .zDepth:     return "arrow.forward.to.line"
        case .angle:      return "rotate.right"
        case .normal:     return "arrow.up.right.circle"
        case .blended:    return "blendmode"
        }
    }

    private func mappingModeDescription(_ mode: ColorMappingMode) -> String {
        switch mode {
        case .orbitTrap:  return String(localized: "Distance to orbit trap")
        case .iterations: return String(localized: "Normalized iteration count")
        case .zDepth:     return String(localized: "Camera depth")
        case .angle:      return String(localized: "Polar trap angle")
        case .normal:     return String(localized: "Surface normal")
        case .blended:    return String(localized: "Trap + iteration mix")
        }
    }

    private var coloringGradingContent: some View {
        VStack(spacing: 12) {
            Label("Post Processing", systemImage: AppIcons.cameraFilters).font(.headline)
                .frame(maxWidth: .infinity, alignment: .leading)

            postProcessingFiltersContent
        }
    }

    private var coloringLightingContent: some View {
        VStack(spacing: 12) {
            CatalogSliderGroup(rows: [
                CatalogSliderRow(spec: ControlCatalog.colorSchemeContrast, cache: cache, label: "Contrast", icon: "circle.lefthalf.filled"),
                CatalogSliderRow(spec: ControlCatalog.colorSchemeGamma, cache: cache, label: "Gamma", icon: "circle.lefthalf.filled"),
                CatalogSliderRow(spec: ControlCatalog.colorSchemeCurve, cache: cache, label: "Midtone Curve", icon: "waveform.path")
            ])
            .moduleCard(.orange)

            CatalogSliderGroup(rows: [
                CatalogSliderRow(spec: ControlCatalog.saturation, cache: cache, label: "Saturation", musicTargetID: ParameterTargetID.Effect.saturation),
                CatalogSliderRow(spec: ControlCatalog.colorSchemeVibrance, cache: cache, label: "Vibrance", icon: "paintpalette.fill"),
                CatalogSliderRow(spec: ControlCatalog.colorSchemeShadows, cache: cache, label: "Shadows", icon: "shadow"),
                CatalogSliderRow(spec: ControlCatalog.colorSchemeHighlights, cache: cache, label: "Highlights", icon: "sun.max.fill")
            ])
            .moduleCard(.yellow)

            // Zero is a true bypass for scalar effects; Cell Shading retains
            // its toggle because its useful band-count range starts at two.
            CatalogSliderGroup(rows: [
                CatalogSliderRow(spec: ControlCatalog.lightingSoftness, cache: cache, label: "Lighting Softness"),
                CatalogSliderRow(spec: ControlCatalog.cellShadingLevels, cache: cache, label: "Cell Shading",
                    enabled: cacheBinding(\.color.cellShadingEnabled), showToggle: true,
                    onChanged: {
                        cache.push(\.cellShadingEnabled, value: cache.color.cellShadingEnabled)
                        cache.push(\.cellShadingLevels, value: cache.color.cellShadingLevels)
                    }),
                CatalogSliderRow(spec: ControlCatalog.aoStrength, cache: cache, label: "Ambient Occlusion", icon: "circle.lefthalf.striped.horizontal"),
                CatalogSliderRow(spec: ControlCatalog.tonemapStrength, cache: cache, label: "Filmic Tonemap", icon: "camera.aperture"),
                CatalogSliderRow(spec: ControlCatalog.vignetteStrength, cache: cache, label: "Vignette",
                    valueFormat: { $0 <= 0.001 ? String(localized: "Off") : String(format: "%.2f", locale: .current, $0) })
            ])
            .moduleCard(.purple)
        }
    }

    private var postProcessingFiltersContent: some View {
        VStack(spacing: 12) {
            // Output-space filters are scene-authored and mutually exclusive.
            // Upscaled frames apply them after the upscale, so their footprint
            // is measured in display pixels.
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Label("Filter", systemImage: AppIcons.cameraFilters)
                        .font(.subheadline.weight(.medium))
                    Spacer()
                    Picker("Filter", selection: outputFilterBinding) {
                        ForEach(OutputFilter.allCases) { filter in
                            Text(filter.rawValue.localizedDisplay).tag(filter)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                }

                switch selectedOutputFilter {
                case .none:
                    Text("No output-space image filter is applied.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                case .edgeDetection:
                    edgeDetectionFilterControls
                case .convolution:
                    convolutionFilterControls
                case .differenceOfGaussians:
                    differenceOfGaussiansControls
                }
            }
            .environment(\.sliderSensitivityEnabled, false)
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.indigo.opacity(0.06)))

        }
    }

    private var selectedOutputFilter: OutputFilter {
        if cache.lighting.convolutionEffect.enabled {
            return cache.lighting.convolutionEffect.mode == .differenceOfGaussians ? .differenceOfGaussians : .convolution
        }
        if cache.lighting.edgeDetectionEffect.enabled { return .edgeDetection }
        return .none
    }
    private var outputFilterBinding: Binding<OutputFilter> {
        Binding(get: { selectedOutputFilter }, set: { filter in
            switch filter {
            case .none:
                cache.lighting.edgeDetectionEffect.setStrength(0)
                cache.lighting.convolutionEffect.setStrength(0)
            case .edgeDetection:
                cache.lighting.convolutionEffect.setStrength(0)
                if !cache.lighting.edgeDetectionEffect.isActive {
                    cache.lighting.edgeDetectionEffect.setStrength(0.8)
                }
            case .convolution, .differenceOfGaussians:
                // Both draw through the output convolution pass; the mode
                // picks the kernel or the Difference of Gaussians outline.
                cache.lighting.edgeDetectionEffect.setStrength(0)
                cache.lighting.convolutionEffect.mode = filter == .differenceOfGaussians ? .differenceOfGaussians : .kernel
                if !cache.lighting.convolutionEffect.isActive {
                    cache.lighting.convolutionEffect.setStrength(0.8)
                }
            }
            cache.lighting.lightingPreset = .custom
            cache.commitEdgeDetectionEffect()
            cache.commitConvolutionEffect()
        })
    }


}

extension ContentView {
    @ViewBuilder
    private var edgeDetectionFilterControls: some View {
        EffectSliderRow(
            icon: "circle.lefthalf.filled", label: "Strength",
            value: Binding(
                get: { cache.lighting.edgeDetectionEffect.strength },
                set: { cache.lighting.edgeDetectionEffect.setStrength($0) }
            ),
            range: ControlCatalog.edgeStrength.range,
            enabled: .constant(true),
            onChanged: { cache.commitEdgeDetectionEffect() },
            showToggle: false, allowsRangeOverride: false
        )
        Divider().padding(.leading, 159)
        CatalogSliderRow(spec: ControlCatalog.edgeThreshold, cache: cache, label: "Threshold", icon: ControlCatalog.edgeThreshold.icon)
        Divider().padding(.leading, 159)
        CatalogSliderRow(spec: ControlCatalog.edgeSoftness, cache: cache, label: "Softness", icon: ControlCatalog.edgeSoftness.icon)
        Divider().padding(.leading, 159)
        EffectSliderRow(
            icon: ControlCatalog.edgeWindowRadius.icon, label: "Window Size",
            value: Binding(
                get: { Float(cache.lighting.edgeDetectionEffect.windowRadius) },
                set: { cache.lighting.edgeDetectionEffect.windowRadius = Int($0.rounded()) }
            ),
            range: ControlCatalog.edgeWindowRadius.range,
            enabled: .constant(true),
            onChanged: { cache.commitEdgeDetectionEffect() },
            showToggle: false,
            valueFormat: { String(Int($0.rounded())) },
            allowsRangeOverride: false, step: 1
        )
        #if !os(visionOS)
        Divider().padding(.leading, 159)
        CatalogSliderRow(spec: ControlCatalog.edgeSampleSpacing, cache: cache, label: "Sample Spacing", icon: ControlCatalog.edgeSampleSpacing.icon)
            .help("Multiply the window radius to sample closer together or farther apart.")
        Divider().padding(.leading, 159)
        CatalogSliderRow(spec: ControlCatalog.edgeSmoothing, cache: cache, label: "Smoothing", icon: ControlCatalog.edgeSmoothing.icon)
            .help("Average neighboring pixels along the outline. At 0.5 the filter uses standard Sobel weights.")
        Divider().padding(.leading, 159)
        CatalogSliderRow(spec: ControlCatalog.edgeAntiAliasing, cache: cache, label: "Edge Anti-Aliasing", icon: ControlCatalog.edgeAntiAliasing.icon)
            .help("Blend in four subpixel samples to smooth outline stair steps. Set to zero to skip the extra samples.")
        #endif
    }

    private func editConvolution(_ change: (inout ConvolutionEffect) -> Void) {
        change(&cache.lighting.convolutionEffect)
        cache.commitConvolutionEffect()
    }

    private func convolutionSlider(_ label: String, icon: String,
                                   key: WritableKeyPath<ConvolutionEffect, Float>,
                                   range: ClosedRange<Float> = 0...1) -> some View {
        EffectSliderRow(
            icon: icon, label: label,
            value: Binding(get: { cache.lighting.convolutionEffect[keyPath: key] },
                           set: { cache.lighting.convolutionEffect[keyPath: key] = $0 }),
            range: range, enabled: .constant(true),
            onChanged: { cache.commitConvolutionEffect() },
            showToggle: false, allowsRangeOverride: false
        )
    }

    /// Difference of Gaussians: an outline along the zero-crossings of two
    /// blurs sized to the upscale, so it stays smooth over upscaled stair steps.
    @ViewBuilder
    private var differenceOfGaussiansControls: some View {
        EffectSliderRow(
            icon: "circle.lefthalf.filled", label: "Amount",
            value: Binding(
                get: { cache.lighting.convolutionEffect.strength },
                set: { cache.lighting.convolutionEffect.setStrength($0) }
            ),
            range: 0...1,
            enabled: .constant(true),
            onChanged: { cache.commitConvolutionEffect() },
            showToggle: false, allowsRangeOverride: false
        )
        HStack {
            Text("Style")
                .font(.subheadline)
            Spacer()
            Picker("Style", selection: Binding(
                get: { cache.lighting.convolutionEffect.dogStyle },
                set: { style in editConvolution { $0.dogStyle = style } }
            )) {
                Text("Ink").tag(ConvolutionEffect.OutlineStyle.ink)
                Text("Blackout").tag(ConvolutionEffect.OutlineStyle.blackout)
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .frame(maxWidth: 240)
        }
        Text(cache.lighting.convolutionEffect.dogStyle == .ink
             ? "Keeps the colours and darkens the edges."
             : "Turns the image black and draws the edges in its colours.")
            .font(.caption2)
            .foregroundStyle(.secondary)
        convolutionSlider("Line Width", icon: "pencil.line", key: \.dogLineWidth,
                          range: ConvolutionEffect.dogLineWidthRange)
            .help("Outline width in display pixels. Zero draws no outline and keeps only the smoothing.")
        convolutionSlider("Size", icon: "circle.dashed", key: \.dogSize, range: ConvolutionEffect.dogSizeRange)
            .help("How wide the blur is that finds edges. Larger ignores more small detail and stair steps.")
        convolutionSlider("Threshold", icon: ControlCatalog.edgeThreshold.icon, key: \.dogThreshold,
                          range: ConvolutionEffect.dogThresholdRange)
            .help("Edge contrast where the outline starts. Raise it to keep lines off soft shading.")
        convolutionSlider("Softness", icon: ControlCatalog.edgeSoftness.icon, key: \.dogSoftness,
                          range: ConvolutionEffect.dogSoftnessRange)
            .help("How gradually the outline fades in above the threshold.")
        convolutionSlider("Smoothing", icon: "waveform", key: \.dogSmoothing)
            .help("Blend in the blurred image near the outline to soften stair steps.")
        Toggle(isOn: Binding(
            get: { cache.lighting.convolutionEffect.dogFollowsUpscaling },
            set: { value in editConvolution { $0.dogFollowsUpscaling = value } }
        )) {
            Text("Follow Upscaling")
                .font(.subheadline)
        }
        .tint(.cyan)
        .help("Scale Size by the upscale factor, so the blur spans the upscaled pixels.")
    }

    @ViewBuilder
    private var convolutionFilterControls: some View {
        let effect = cache.lighting.convolutionEffect
        let size = effect.kernelSize
        let entry = effect.entryDimension

        EffectSliderRow(
            icon: "circle.lefthalf.filled", label: "Amount",
            value: Binding(
                get: { cache.lighting.convolutionEffect.strength },
                set: { cache.lighting.convolutionEffect.setStrength($0) }
            ),
            range: 0...1,
            enabled: .constant(true),
            onChanged: { cache.commitConvolutionEffect() },
            showToggle: false, allowsRangeOverride: false
        )

        convolutionSlider("Sample Spacing", icon: "arrow.left.and.right", key: \.sampleSpacing, range: 0.5...2)
            .help("Set the distance between kernel samples in source pixels.")
        convolutionSlider("Smoothing", icon: "waveform", key: \.smoothing)
            .help("Soften each sample before combining the kernel.")
        convolutionSlider("Anti-Aliasing", icon: "circle.dotted", key: \.antiAliasing)
            .help("Average four subpixel results. Higher values spread the samples farther apart. Zero skips the extra work.")

        HStack {
            Text("Kernel Size")
                .font(.subheadline)
            Spacer()
            // Changing the size loads a kernel of that size (see setKernelSize).
            Picker("Kernel Size", selection: Binding(
                get: { cache.lighting.convolutionEffect.kernelSize },
                set: { newSize in editConvolution { $0.setKernelSize(newSize) } }
            )) {
                ForEach(ConvolutionEffect.supportedKernelSizes, id: \.self) { size in
                    Text("\(size)×\(size)").tag(size)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
        }

        HStack {
            Text("Combine")
                .font(.subheadline)
            Spacer()
            Picker("Combine", selection: Binding(
                get: { cache.lighting.convolutionEffect.combine },
                set: { combine in editConvolution { $0.combine = combine } }
            )) {
                Text("Sum").tag(ConvolutionEffect.Combine.sum)
                Text("Brightest").tag(ConvolutionEffect.Combine.brightest)
                Text("Darkest").tag(ConvolutionEffect.Combine.darkest)
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .frame(maxWidth: 240)
        }
        if effect.combine != .sum {
            let flat = ConvolutionEffect.usesFlatFootprint(effect.parsedKernel)
            Text(effect.combine == .brightest
                 ? "Expands bright details and fills dark gaps."
                 : "Expands dark details and removes bright specks.")
                .font(.caption2)
                .foregroundStyle(.secondary)
            if !effect.taps.contains(where: { $0.x != 0 || $0.y != 0 }) {
                Text("No neighboring pixels selected. Try a 3×3 Box Blur kernel.")
                    .font(.caption2)
                    .foregroundStyle(.orange)
            } else {
                Text(flat ? "Only the center is positive, so every nonzero cell counts equally."
                          : "Positive cells select neighbors. Larger weights give them more influence.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }

        Toggle(isOn: Binding(
            get: { cache.lighting.convolutionEffect.symmetric },
            set: { on in editConvolution { $0.setSymmetric(on) } }
        )) {
            Text("Symmetric")
                .font(.subheadline)
        }
        .disabled(size == 1)
        if effect.symmetric, size > 1 {
            Text("Type only the top-left \(entry)×\(entry) corner; its last value is the centre. It is mirrored left to right and top to bottom into the \(size)×\(size) kernel shown below.")
                .font(.caption2)
                .foregroundStyle(.secondary)
        } else if size > 1, !effect.isMirrorSymmetric {
            Text("This kernel is not symmetric: turning Symmetric on averages its four quarters into one corner.")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }

        if effect.combine == .sum {
            Toggle(isOn: Binding(
                get: { cache.lighting.convolutionEffect.normalizeWeights },
                set: { on in editConvolution { $0.normalizeWeights = on } }
            )) {
                Text("Keep Brightness")
                    .font(.subheadline)
            }
            if effect.normalizeWeights {
                Text("The values are divided by their total, so whole numbers can be typed without brightening or darkening the image.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }

        HStack {
            Text(effect.symmetric && size > 1 ? "Corner \(entry)×\(entry)" : "Kernel \(size)×\(size)")
                .font(.subheadline)
            Spacer()
            Menu("Fill") {
                ForEach(ConvolutionEffect.KernelPreset.allCases) { preset in
                    Button(preset.rawValue.localizedDisplay) {
                        editConvolution { $0.applyPreset(preset, seed: UInt64.random(in: 1...UInt64.max)) }
                    }
                }
            }
            .fixedSize()
        }

        TextEditor(text: Binding(
            get: { cache.lighting.convolutionEffect.kernelText },
            set: {
                cache.lighting.convolutionEffect.kernelText = $0
                cache.commitConvolutionEffect()
            }
        ))
        .font(.system(entry > 7 ? .caption2 : (entry > 5 ? .footnote : .callout), design: .monospaced))
        .autocorrectionDisabled()
        .scrollContentBackground(.hidden)
        .padding(8)
        .frame(minHeight: 84, maxHeight: entry > 5 ? 220 : 130)
        .background(Color.black.opacity(0.18))
        .clipShape(RoundedRectangle(cornerRadius: 6))

        let kernel = effect.parsedKernel
        if let error = kernel.error {
            Label(error, systemImage: "exclamationmark.triangle")
                .font(.caption2)
                .foregroundStyle(.orange)
        } else {
            Text("Values are read left-to-right, top-to-bottom. Spaces, commas, semicolons, and new lines are accepted.")
                .font(.caption2)
                .foregroundStyle(.secondary)
            if size > 1 {
                ConvolutionKernelPreview(values: effect.combine == .sum ? kernel.values : effect.resolvedWeights.map { max(0, $0) },
                                         size: size,
                                         typedCorner: effect.symmetric ? entry : nil)
                    .frame(width: 108, height: 108)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .accessibilityLabel(effect.symmetric
                        ? "The \(size) by \(size) kernel, with the typed corner outlined"
                        : "The \(size) by \(size) kernel")
            }
        }
    }
}

/// The whole kernel as a grid: brighter cells weigh more, orange cells are
/// negative. With a mirrored kernel the typed corner is outlined, so it is
/// plain which values were entered and where their copies land.
private struct ConvolutionKernelPreview: View {
    let values: [Float]
    let size: Int
    let typedCorner: Int?

    var body: some View {
        Canvas { context, canvas in
            guard size > 0, values.count == size * size else { return }
            let cell = min(canvas.width, canvas.height) / CGFloat(size)
            let gap: CGFloat = size > 9 ? 0.5 : 1
            let peak = max(values.map(abs).max() ?? 0, .leastNonzeroMagnitude)
            for (index, value) in values.enumerated() {
                let rect = CGRect(x: CGFloat(index % size) * cell + gap / 2,
                                  y: CGFloat(index / size) * cell + gap / 2,
                                  width: cell - gap, height: cell - gap)
                // Square root keeps small weights of a peaked kernel visible.
                let level = Double((abs(value) / peak).squareRoot())
                let color = value < 0 ? Color.orange : Color.white
                context.fill(Path(rect), with: .color(.white.opacity(0.06)))
                context.fill(Path(rect), with: .color(color.opacity(level * 0.9)))
            }
            if let typedCorner {
                let side = CGFloat(typedCorner) * cell
                context.stroke(Path(CGRect(x: 0.75, y: 0.75, width: side - 1.5, height: side - 1.5)),
                               with: .color(.accentColor), lineWidth: 1.5)
            }
        }
    }
}
