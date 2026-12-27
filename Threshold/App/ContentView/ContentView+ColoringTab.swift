//
//  ContentView+ColoringTab.swift
//  Threshold
//
//  Coloring tab UI extracted from ContentView.swift (Phase C refactor).
//  Stored properties remain on the main `ContentView` struct.
//

import SwiftUI

extension ContentView {
    // ═══════════════════════════════════════════════════════════════════════════
    // MARK: - Coloring Tab
    // ═══════════════════════════════════════════════════════════════════════════
    
    var coloringTabContent: some View {
        VStack(spacing: 0) {
            ScrollView(.vertical, showsIndicators: true) {
                VStack(spacing: 12) {
                    switch currentRoute {
                    case .look(.color): coloringGradientContent
                    case .look(.lighting): coloringLightingContent
                    case .look(.mapping): coloringMappingContent
                    case .look(.grading): coloringGradingContent
                    default: EmptyView()
                    }
                }
                .padding(.horizontal, 16).padding(.vertical, 8)
            }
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

            foldSeamControls
        }
    }

    /// Glowing fold seams: the switch picks the shader variant; the sliders
    /// are uniforms, so dragging them never recompiles.
    private var foldSeamControls: some View {
        let seams = cache.lighting.foldSeamEffect
        return VStack(spacing: 4) {
            EffectSliderRow(
                icon: "sparkles", label: "Fold Seams",
                value: foldSeamBinding(\.intensity),
                range: FoldSeamEffect.intensityRange,
                enabled: Binding(get: { cache.lighting.foldSeamEffect.enabled },
                                 set: { cache.lighting.foldSeamEffect.enabled = $0 }),
                onChanged: { cache.commitFoldSeamEffect() },
                pairedColor: Binding(get: { cache.lighting.foldSeamEffect.color },
                                     set: { cache.lighting.foldSeamEffect.color = $0 }),
                allowsRangeOverride: false
            )
            .help("Glow along the creases the first fold iterations leave in the surface.")
            if seams.enabled {
                Divider().padding(.leading, 159)
                EffectSliderRow(
                    icon: "scope", label: "Seam Sharpness",
                    value: foldSeamBinding(\.sharpness),
                    range: FoldSeamEffect.sharpnessRange,
                    enabled: .constant(true),
                    onChanged: { cache.commitFoldSeamEffect() },
                    showToggle: false,
                    valueFormat: { String(Int($0.rounded())) },
                    allowsRangeOverride: false
                )
                Divider().padding(.leading, 159)
                EffectSliderRow(
                    icon: "square.stack.3d.down.right", label: "Seam Depth",
                    value: Binding(get: { Float(cache.lighting.foldSeamEffect.depth) },
                                   set: { cache.lighting.foldSeamEffect.depth = Int($0.rounded()) }),
                    range: Float(FoldSeamEffect.depthRange.lowerBound)...Float(FoldSeamEffect.depthRange.upperBound),
                    enabled: .constant(true),
                    onChanged: { cache.commitFoldSeamEffect() },
                    showToggle: false,
                    valueFormat: { String(Int($0.rounded())) },
                    allowsRangeOverride: false, step: 1
                )
                .help("How many fold iterations leave a seam. Deeper iterations add finer seams.")
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.orange.opacity(0.06)))
    }

    private func foldSeamBinding(_ key: WritableKeyPath<FoldSeamEffect, Float>) -> Binding<Float> {
        Binding(get: { cache.lighting.foldSeamEffect[keyPath: key] },
                set: { cache.lighting.foldSeamEffect[keyPath: key] = $0 })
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

    /// Post Processing as a stack of layers, run top to bottom on the finished
    /// image in display pixels (after upscaling), each reading the one above.
    private var postProcessingFiltersContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            let layers = cache.lighting.filterLayers
            let activeCount = layers.activeLayers.count
            MissingContentNotice(missing: appModel.missingContentShown.filter { $0.kind == .filter })
            HStack {
                Text(activeCount == 0
                     ? String(localized: "No layers change the image.")
                     : String(localized: "\(activeCount) of \(layers.count) layers drawing"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                // Writing a new filter sits beside Add Layer, not inside it.
                #if os(macOS) || os(iOS)
                Button(EffectActionLabel.new(.filter), systemImage: "hammer") {
                    var draft = BundledFilterEffects.posterize
                    draft.id = "user.filter.\(UUID().uuidString.lowercased())"
                    draft.name = String(localized: "New Filter")
                    addFilterLayer(.custom(CustomFilterSettings(effect: draft)))
                    openFilterStudio(draft)
                }
                .controlSize(.small)
                .disabled(layers.count >= PostFilterLayer.maximumCount)
                .help("Write a new filter in Metal Studio and add it as a layer")
                #endif
                addFilterLayerMenu
                    .disabled(layers.count >= PostFilterLayer.maximumCount)
            }
            Text("Layers run top to bottom on the finished image, each reading the result of the one above. Amount is each layer's opacity. Every visible layer is one more full-screen pass.")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            ForEach(Array(layers.enumerated()), id: \.element.id) { index, layer in
                filterLayerCard(layer, index: index, count: layers.count)
                    .modifier(filterLayerReorderSlot(key: layer.id))
            }
        }
        .environment(\.sliderSensitivityEnabled, false)
        .importsSceneContent($filterImportRequest)
    }

    private var addFilterLayerMenu: some View {
        Menu {
            Section("Outline") {
                Button("Edge Detection") { addFilterLayer(.edgeDetection(.outline)) }
                Button("Difference of Gaussians") {
                    var effect = ConvolutionEffect.off
                    effect.mode = .differenceOfGaussians
                    effect.setStrength(0.8)
                    addFilterLayer(.convolution(effect))
                }
            }
            Section("Kernel") {
                Button("Convolution") {
                    var effect = ConvolutionEffect.off
                    effect.setStrength(0.8)
                    addFilterLayer(.convolution(effect))
                }
            }
            Section("Written in Metal") {
                ForEach(availableCustomFilters, id: \.id) { effect in
                    Button(effect.name.localizedDisplay) { addFilterLayer(.custom(CustomFilterSettings(effect: effect))) }
                }
                // Import here; New is the button beside this menu; Edit and
                // Export are on each layer's card, since they act on its filter.
                Button(EffectActionLabel.importFile, systemImage: "square.and.arrow.down") { isImportingFilter = true }
            }
        } label: {
            Label("Add Layer", systemImage: "plus")
        }
        .fixedSize()
    }

    /// Every filter this device manages: built-in, shipped with the app as
    /// a formula file, then the library's, without repeats.
    private var availableCustomFilters: [EmbeddedFormula] {
        appModel.effectCatalog.all(of: .filter)
    }

    func openFilterStudio(_ effect: EmbeddedFormula) {
        openMetalStudio(editing: effect, appModel: appModel, openWindow: openWindow)
    }

    private func addFilterLayer(_ filter: PostFilterLayer.Filter) {
        guard cache.lighting.filterLayers.count < PostFilterLayer.maximumCount else { return }
        let layer = PostFilterLayer(filter: filter)
        cache.lighting.filterLayers.append(layer)
        expandedFilterLayerIDs.insert(layer.id)
        cache.commitFilterLayers()
    }

    private func editFilterLayers(_ change: (inout [PostFilterLayer]) -> Void) {
        change(&cache.lighting.filterLayers)
        cache.commitFilterLayers()
    }

    private func filterLayerCard(_ layer: PostFilterLayer, index: Int, count: Int) -> some View {
        let expanded = expandedFilterLayerIDs.contains(layer.id)
        // A filter only the open scene has: dashed, like such a formula's card.
        let sceneOnly = layer.custom.map(\.effect).flatMap {
            $0.isUnresolved || appModel.effectCatalog.equivalent(of: $0) != nil ? nil : $0
        }
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Button {
                    if expanded { expandedFilterLayerIDs.remove(layer.id) } else { expandedFilterLayerIDs.insert(layer.id) }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .rotationEffect(.degrees(expanded ? 90 : 0))
                        VStack(alignment: .leading, spacing: 1) {
                            Text(layer.displayName).font(.subheadline.weight(.medium))
                            Text(filterLayerSummary(layer))
                                .font(.caption2).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 4)
                        if let sceneOnly { SceneCopyBadge(item: sceneOnly) }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(layer.displayName)
                .help(sceneOnly == nil ? "" : String(localized: "This filter comes from the open scene. Import it to your library from the layer’s menu."))
                .accessibilityValue(expanded ? String(localized: "Expanded") : String(localized: "Collapsed"))
                Button {
                    editFilterLayers { $0[index].isVisible.toggle() }
                } label: {
                    Image(systemName: layer.isVisible ? "eye" : "eye.slash")
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(layer.isVisible ? String(localized: "Hide Layer") : String(localized: "Show Layer"))
                Menu {
                    Button("Move Up", systemImage: "arrow.up") {
                        editFilterLayers { $0.swapAt(index, index - 1) }
                    }
                    .disabled(index == 0)
                    Button("Move Down", systemImage: "arrow.down") {
                        editFilterLayers { $0.swapAt(index, index + 1) }
                    }
                    .disabled(index >= count - 1)
                    Button("Duplicate", systemImage: "plus.square.on.square") {
                        editFilterLayers { layers in
                            var copy = layers[index]
                            copy.id = UUID()
                            layers.insert(copy, at: index + 1)
                        }
                    }
                    .disabled(count >= PostFilterLayer.maximumCount)
                    if let sceneOnly {
                        Button("Import to Library", systemImage: "square.and.arrow.down") { filterImportRequest = sceneOnly }
                    }
                    Divider()
                    Button("Delete", systemImage: "trash", role: .destructive) {
                        editFilterLayers { $0.remove(at: index) }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle").frame(width: 28, height: 28)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .accessibilityLabel("Layer Actions")
                // Order number over the drag handle, on the trailing edge,
                // as on the transformation stack's cards.
                VStack(spacing: 2) {
                    Text("\(index + 1)")
                        .font(.caption2.monospacedDigit().weight(.bold))
                        .foregroundStyle(.secondary)
                    filterLayerReorderHandle(layer)
                }
                .padding(.leading, 4)
            }
            if expanded {
                Group {
                    switch layer.filter {
                    case .edgeDetection:
                        edgeDetectionFilterControls(layer.id)
                    case .convolution(let effect):
                        if effect.mode == .differenceOfGaussians {
                            differenceOfGaussiansControls(layer.id)
                        } else {
                            convolutionFilterControls(layer.id)
                        }
                    case .custom(let settings):
                        customFilterControls(layer.id, settings: settings)
                    }
                }
                .disabled(!layer.isVisible)
                // Editing and exporting the Metal do not need the layer shown.
                if case .custom(let settings) = layer.filter {
                    customFilterActions(settings)
                }
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.indigo.opacity(layer.isActive ? 0.10 : 0.04)))
        .overlay {
            if sceneOnly != nil {
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(Color.secondary.opacity(0.6), style: StrokeStyle(lineWidth: 1.5, dash: [5, 3]))
                    .allowsHitTesting(false)
            }
        }
        .opacity(layer.isVisible ? 1 : 0.6)
    }

    // MARK: Drag to reorder (the same drag source, gap and drop delegate as the
    // transformation stack). Move Up / Move Down stay in the layer menu.

    private var filterLayerReorderAnimation: Animation {
        .spring(response: 0.3, dampingFraction: 0.86)
    }

    private func filterLayerReorderHandle(_ layer: PostFilterLayer) -> some View {
        Image(systemName: "line.3.horizontal")
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            #if os(macOS)
            .frame(minWidth: 22, minHeight: 22)
            #else
            .frame(minWidth: 44, minHeight: 44)
            #endif
            .contentShape(Rectangle())
            .overlay {
                ReorderDragSource(
                    payload: FilterLayerReorderState.payload(for: layer.id),
                    preview: ReorderDragPreview(subject: layer.displayName),
                    onBegin: { filterLayerReorder.dragged = layer.id },
                    onEnd: {
                        withAnimation(filterLayerReorderAnimation) {
                            filterLayerReorder.hoverOwner = nil
                            filterLayerReorder.gap = nil
                        }
                    })
            }
            .help("Drag to reorder")
            // Move Up / Move Down in the layer menu stay reachable by keyboard and VoiceOver.
            .accessibilityHidden(true)
    }

    private func filterLayerGap(dragging id: UUID, over key: UUID) -> ReorderGap? {
        let layers = cache.lighting.filterLayers
        guard layers.movingLayer(id, onto: key) != nil,
              let source = layers.firstIndex(where: { $0.id == id }),
              let target = layers.firstIndex(where: { $0.id == key }) else { return nil }
        return ReorderGap(key: key, edge: source < target ? .bottom : .top)
    }

    private func filterLayerReorderSlot(key: UUID) -> ReorderSlot {
        let state = filterLayerReorder
        return ReorderSlot(
            key: key,
            gap: state.gap,
            gapHeight: state.gapHeight,
            isDragSource: state.dragged == key && state.gap != nil,
            onHeight: { height in
                if abs((filterLayerReorder.heights[key] ?? 0) - height) > 0.5 {
                    filterLayerReorder.heights[key] = height
                }
            },
            delegate: ReorderDropDelegate(
                isValid: {
                    guard let dragged = filterLayerReorder.dragged else { return false }
                    return filterLayerGap(dragging: dragged, over: key) != nil
                },
                onEnter: {
                    guard let dragged = filterLayerReorder.dragged else { return }
                    let gap = filterLayerGap(dragging: dragged, over: key)
                    let height = filterLayerReorder.heights[dragged] ?? 56
                    withAnimation(filterLayerReorderAnimation) {
                        filterLayerReorder.hoverOwner = key
                        filterLayerReorder.gapHeight = min(max(height, 40), 140)
                        filterLayerReorder.gap = gap
                    }
                },
                onExit: {
                    guard filterLayerReorder.hoverOwner == key else { return }
                    withAnimation(filterLayerReorderAnimation) {
                        filterLayerReorder.hoverOwner = nil
                        filterLayerReorder.gap = nil
                    }
                },
                onPerform: {
                    guard let dragged = filterLayerReorder.dragged,
                          let moved = cache.lighting.filterLayers.movingLayer(dragged, onto: key) else { return false }
                    // The moved card takes the gap's place in the same frame.
                    var transaction = Transaction()
                    transaction.disablesAnimations = true
                    withTransaction(transaction) {
                        editFilterLayers { $0 = moved }
                        filterLayerReorder = FilterLayerReorderState()
                    }
                    return true
                }))
    }

    private func filterLayerSummary(_ layer: PostFilterLayer) -> String {
        guard layer.isVisible else { return String(localized: "Hidden") }
        switch layer.filter {
        case .edgeDetection(let effect):
            return effect.isActive
                ? String(localized: "Amount \(Int((effect.strength * 100).rounded()))%")
                : String(localized: "Amount 0, off")
        case .convolution(let effect):
            guard effect.isActive else { return String(localized: "Amount 0, off") }
            let amount = Int((effect.strength * 100).rounded())
            if effect.mode == .differenceOfGaussians {
                return effect.dogStyle == .ink
                    ? String(localized: "Ink · \(amount)%") : String(localized: "Blackout · \(amount)%")
            }
            return String(localized: "\(effect.kernelSize)×\(effect.kernelSize) · \(amount)%")
        case .custom(let settings):
            guard settings.isActive else { return String(localized: "Amount 0, off") }
            return String(localized: "Metal filter · \(Int((settings.amount * 100).rounded()))%")
        }
    }

    // MARK: Filters written in Metal

    private func stageCustomFilter(_ id: UUID, _ change: (inout CustomFilterSettings) -> Void) {
        guard let index = filterLayerIndex(id),
              var settings = cache.lighting.filterLayers[index].custom else { return }
        change(&settings)
        cache.lighting.filterLayers[index].filter = .custom(settings)
    }

    @ViewBuilder
    private func customFilterControls(_ id: UUID, settings: CustomFilterSettings) -> some View {
        if let description = settings.effect.formulaDescription, !description.isEmpty {
            Text(description.localizedDisplay)
                .font(.caption2).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        EffectUpdateNotice(appModel: appModel, effect: settings.effect)
        CustomFilterParameters(cache: cache, layerID: id)
        if settings.effect.id == LightingConfig.kaleidoscopeEffectID {
            Button("Reset Centre", systemImage: "scope") {
                stageCustomFilter(id) { $0.resetValues(at: LightingConfig.kaleidoscopeCentreIndices) }
                cache.commitFilterLayers()
            }
            .controlSize(.small)
            .disabled(settings.isAtDefault(LightingConfig.kaleidoscopeCentreIndices))
            .help("Move the kaleidoscope's centre back to the middle of the image.")
            #if os(visionOS)
            Toggle(isOn: Binding(
                get: { settings.value(at: LightingConfig.kaleidoscopeStaysIndex) > 0.5 },
                set: { stays in
                    stageCustomFilter(id) { $0.setValue(stays ? 1 : 0, at: LightingConfig.kaleidoscopeStaysIndex) }
                    cache.commitFilterLayers()
                })) { Text("Stay in Place").font(.subheadline) }
                .tint(.cyan)
                .help("Leave the mirrors where they are in the room, so you can look around and move among them. Off, they follow your head. Turn it off and on to place them again. Needs the Verified Engine.")
            #endif
        }
    }

    private func customFilterActions(_ settings: CustomFilterSettings) -> some View {
        HStack(spacing: 8) {
            #if os(macOS) || os(iOS)
            Button(EffectActionLabel.edit, systemImage: "pencil") { openFilterStudio(settings.effect) }
            #endif
            EffectExportButton(effect: settings.effect) { message in
                appModel.errorReporter.report(.preset(.exportFailed(message)))
            }
        }
        .controlSize(.small)
    }

}

extension ContentView {
    @ViewBuilder
    private func edgeDetectionFilterControls(_ id: UUID) -> some View {
        EffectSliderRow(
            icon: "circle.lefthalf.filled", label: "Amount",
            value: Binding(
                get: { edgeDetection(id).strength },
                set: { value in stageEdgeDetection(id) { $0.setStrength(value) } }
            ),
            range: ControlCatalog.edgeStrength.range,
            enabled: .constant(true),
            onChanged: { cache.commitFilterLayers() },
            showToggle: false, allowsRangeOverride: false
        )
        Divider().padding(.leading, 159)
        edgeSlider(id, "Threshold", spec: ControlCatalog.edgeThreshold, key: \.threshold)
        Divider().padding(.leading, 159)
        edgeSlider(id, "Softness", spec: ControlCatalog.edgeSoftness, key: \.softness)
        Divider().padding(.leading, 159)
        EffectSliderRow(
            icon: ControlCatalog.edgeWindowRadius.icon, label: "Window Size",
            value: Binding(
                get: { Float(edgeDetection(id).windowRadius) },
                set: { value in stageEdgeDetection(id) { $0.windowRadius = Int(value.rounded()) } }
            ),
            range: ControlCatalog.edgeWindowRadius.range,
            enabled: .constant(true),
            onChanged: { cache.commitFilterLayers() },
            showToggle: false,
            valueFormat: { String(Int($0.rounded())) },
            allowsRangeOverride: false, step: 1
        )
        #if !os(visionOS)
        Divider().padding(.leading, 159)
        edgeSlider(id, "Sample Spacing", spec: ControlCatalog.edgeSampleSpacing, key: \.sampleSpacing)
            .help("Multiply the window radius to sample closer together or farther apart.")
        Divider().padding(.leading, 159)
        edgeSlider(id, "Smoothing", spec: ControlCatalog.edgeSmoothing, key: \.smoothing)
            .help("Average neighboring pixels along the outline. At 0.5 the filter uses standard Sobel weights.")
        // The outline's own anti-aliasing slider left with the other AA
        // controls (Dec 2026): it changed the image very little with any
        // Anti-Aliasing method. Saved values still apply.
        #endif
    }

    private func edgeSlider(_ id: UUID, _ label: String, spec: ControlSpec,
                            key: WritableKeyPath<EdgeDetectionEffect, Float>) -> some View {
        EffectSliderRow(
            icon: spec.icon, label: label,
            value: Binding(get: { edgeDetection(id)[keyPath: key] },
                           set: { value in stageEdgeDetection(id) { $0[keyPath: key] = value } }),
            range: spec.range, enabled: .constant(true),
            onChanged: { cache.commitFilterLayers() },
            showToggle: false, allowsRangeOverride: false
        )
    }

    // MARK: Layer access

    private func filterLayerIndex(_ id: UUID) -> Int? {
        cache.lighting.filterLayers.firstIndex { $0.id == id }
    }

    private func convolution(_ id: UUID) -> ConvolutionEffect {
        filterLayerIndex(id).flatMap { cache.lighting.filterLayers[$0].convolution } ?? .off
    }

    private func edgeDetection(_ id: UUID) -> EdgeDetectionEffect {
        filterLayerIndex(id).flatMap { cache.lighting.filterLayers[$0].edgeDetection } ?? .off
    }

    /// Changes a layer's convolution without sending it to the renderer (a
    /// slider mid-drag); `editConvolution` sends it.
    private func stageConvolution(_ id: UUID, _ change: (inout ConvolutionEffect) -> Void) {
        guard let index = filterLayerIndex(id),
              var effect = cache.lighting.filterLayers[index].convolution else { return }
        change(&effect)
        cache.lighting.filterLayers[index].filter = .convolution(effect)
    }

    private func stageEdgeDetection(_ id: UUID, _ change: (inout EdgeDetectionEffect) -> Void) {
        guard let index = filterLayerIndex(id),
              var effect = cache.lighting.filterLayers[index].edgeDetection else { return }
        change(&effect)
        cache.lighting.filterLayers[index].filter = .edgeDetection(effect)
    }

    private func editConvolution(_ id: UUID, _ change: (inout ConvolutionEffect) -> Void) {
        stageConvolution(id, change)
        cache.commitFilterLayers()
    }

    private func convolutionSlider(_ id: UUID, _ label: String, icon: String,
                                   key: WritableKeyPath<ConvolutionEffect, Float>,
                                   range: ClosedRange<Float> = 0...1) -> some View {
        EffectSliderRow(
            icon: icon, label: label,
            value: Binding(get: { convolution(id)[keyPath: key] },
                           set: { value in stageConvolution(id) { $0[keyPath: key] = value } }),
            range: range, enabled: .constant(true),
            onChanged: { cache.commitFilterLayers() },
            showToggle: false, allowsRangeOverride: false
        )
    }

    /// Difference of Gaussians: an outline along the zero-crossings of two
    /// blurs sized to the upscale, so it stays smooth over upscaled stair steps.
    @ViewBuilder
    private func differenceOfGaussiansControls(_ id: UUID) -> some View {
        EffectSliderRow(
            icon: "circle.lefthalf.filled", label: "Amount",
            value: Binding(
                get: { convolution(id).strength },
                set: { value in stageConvolution(id) { $0.setStrength(value) } }
            ),
            range: 0...1,
            enabled: .constant(true),
            onChanged: { cache.commitFilterLayers() },
            showToggle: false, allowsRangeOverride: false
        )
        HStack {
            Text("Style")
                .font(.subheadline)
            Spacer()
            Picker("Style", selection: Binding(
                get: { convolution(id).dogStyle },
                set: { style in editConvolution(id) { $0.dogStyle = style } }
            )) {
                Text("Ink").tag(ConvolutionEffect.OutlineStyle.ink)
                Text("Blackout").tag(ConvolutionEffect.OutlineStyle.blackout)
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .frame(maxWidth: 240)
        }
        Text(convolution(id).dogStyle == .ink
             ? "Keeps the colours and darkens the edges."
             : "Turns the image black and draws the edges in its colours.")
            .font(.caption2)
            .foregroundStyle(.secondary)
        convolutionSlider(id, "Line Width", icon: "pencil.line", key: \.dogLineWidth,
                          range: ConvolutionEffect.dogLineWidthRange)
            .help("Outline width in display pixels. Zero draws no outline and keeps only the smoothing.")
        convolutionSlider(id, "Size", icon: "circle.dashed", key: \.dogSize, range: ConvolutionEffect.dogSizeRange)
            .help("How wide the blur is that finds edges. Larger ignores more small detail and stair steps.")
        convolutionSlider(id, "Threshold", icon: ControlCatalog.edgeThreshold.icon, key: \.dogThreshold,
                          range: ConvolutionEffect.dogThresholdRange)
            .help("Edge contrast where the outline starts. Raise it to keep lines off soft shading.")
        convolutionSlider(id, "Softness", icon: ControlCatalog.edgeSoftness.icon, key: \.dogSoftness,
                          range: ConvolutionEffect.dogSoftnessRange)
            .help("How gradually the outline fades in above the threshold.")
        convolutionSlider(id, "Smoothing", icon: "waveform", key: \.dogSmoothing)
            .help("Blend in the blurred image near the outline to soften stair steps.")
        Toggle(isOn: Binding(
            get: { convolution(id).dogFollowsUpscaling },
            set: { value in editConvolution(id) { $0.dogFollowsUpscaling = value } }
        )) {
            Text("Follow Upscaling")
                .font(.subheadline)
        }
        .tint(.cyan)
        .help("Scale Size by the upscale factor, so the blur spans the upscaled pixels.")
    }

    @ViewBuilder
    private func convolutionFilterControls(_ id: UUID) -> some View {
        let effect = convolution(id)
        let size = effect.kernelSize
        let entry = effect.entryDimension

        EffectSliderRow(
            icon: "circle.lefthalf.filled", label: "Amount",
            value: Binding(
                get: { convolution(id).strength },
                set: { value in stageConvolution(id) { $0.setStrength(value) } }
            ),
            range: 0...1,
            enabled: .constant(true),
            onChanged: { cache.commitFilterLayers() },
            showToggle: false, allowsRangeOverride: false
        )

        convolutionSlider(id, "Sample Spacing", icon: "arrow.left.and.right", key: \.sampleSpacing, range: 0.5...2)
            .help("Set the distance between kernel samples in source pixels.")
        convolutionSlider(id, "Smoothing", icon: "waveform", key: \.smoothing)
            .help("Soften each sample before combining the kernel.")
        // Its anti-aliasing slider left with the other AA controls (Dec 2026);
        // saved values still apply.

        HStack {
            Text("Kernel Size")
                .font(.subheadline)
            Spacer()
            // Changing the size loads a kernel of that size (see setKernelSize).
            Picker("Kernel Size", selection: Binding(
                get: { convolution(id).kernelSize },
                set: { newSize in editConvolution(id) { $0.setKernelSize(newSize) } }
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
                get: { convolution(id).combine },
                set: { combine in editConvolution(id) { $0.combine = combine } }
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
            get: { convolution(id).symmetric },
            set: { on in editConvolution(id) { $0.setSymmetric(on) } }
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
                get: { convolution(id).normalizeWeights },
                set: { on in editConvolution(id) { $0.normalizeWeights = on } }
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
                        editConvolution(id) { $0.applyPreset(preset, seed: UInt64.random(in: 1...UInt64.max)) }
                    }
                }
            }
            .fixedSize()
        }

        TextEditor(text: Binding(
            get: { convolution(id).kernelText },
            set: { text in editConvolution(id) { $0.kernelText = text } }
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

/// Where a Post Processing layer drag stands: the dragged layer, the gap it
/// would land in, which card reported the hover, and card heights to size the gap.
struct FilterLayerReorderState {
    var dragged: UUID?
    var gap: ReorderGap?
    var hoverOwner: UUID?
    var gapHeight: CGFloat = 56
    var heights: [UUID: CGFloat] = [:]

    private static let prefix = "threshold.filter.layer:"
    static func payload(for id: UUID) -> String { prefix + id.uuidString }
}
