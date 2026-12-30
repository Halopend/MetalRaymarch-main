//
//  PrimitivesSection.swift
//  Threshold
//
//  The shapes of a scene: the main one and how it repeats, and the ones added
//  beside it. Where there is room, the shapes stay on the left and the chosen
//  one's settings are on the right. Choosing a primitive changes the base
//  distance estimator and keeps the Transform stack.
//

import SwiftUI

struct PrimitivesSection: View {
    let cache: ControlStateStore
    /// Source of the primitives written in Metal Studio.
    var formulaLibrary: FormulaLibraryStore? = nil
    /// Opens the Studio on a new primitive; nil where there is no Studio.
    var onNewPrimitive: (() -> Void)? = nil
    /// Opens the Studio on an existing primitive.
    var onEditPrimitive: ((EmbeddedFormula) -> Void)? = nil
    /// Returns the whole scene to its defaults around the current base shape.
    var onResetAll: (() -> Void)? = nil
    @State private var showsShapeNames = false
    /// The added shape whose settings are open. nil is the main shape.
    @State private var chosenObject: UUID?
    /// Where there is no room for both: the main shape's repeat, or its library.
    @State private var showsRepeat = false
    @State private var isWide = false
    /// Room for the library beside the repeat's controls.
    private static let wideEnough: CGFloat = 700

    private var selectedPrimitive: FractalPrimitiveKind? { cache.selectedPrimitive }

    private var object: ScenePrimitive? { cache.scenePrimitives.first { $0.id == chosenObject } }

    private static let columns = [GridItem(.adaptive(minimum: 84), spacing: 6)]

    /// Library formulas marked `// @primitive`, by name.
    private var userPrimitives: [EmbeddedFormula] {
        (formulaLibrary?.entries ?? []).map(\.formula).filter(\.isUserPrimitive)
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private func seedGroup<Content: View>(title: String, subtitle: String,
                                          @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            columnTitle(title.localizedDisplay)
                .help(subtitle.localizedDisplay)
                .accessibilityHint(subtitle.localizedDisplay)
            LazyVGrid(columns: Self.columns, spacing: 6) {
                content()
            }
        }
    }

    /// The small heading over a group of cards.
    private func columnTitle(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 10, weight: .bold))
            .foregroundStyle(.secondary)
            .textCase(.uppercase)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            if showsShapeNames {
                ShapeNameGuide(primitive: selectedPrimitive)
            }
            if isWide {
                HStack(alignment: .top, spacing: 16) {
                    VStack(alignment: .leading, spacing: 14) {
                        library
                        addedShapes
                    }
                    .frame(width: 300)
                    Divider()
                    VStack(alignment: .leading, spacing: 14) {
                        // The same heading as over the library, so that the cards of both columns start at one height.
                        VStack(alignment: .leading, spacing: 5) {
                            columnTitle(object == nil ? mainName : String(localized: "Added"))
                            if let object { scenePrimitiveEditor(object) } else { mainSettings }
                        }
                        if object == nil { mainRepeat }
                    }
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                }
            } else {
                shapesRow
                if let object {
                    scenePrimitiveEditor(object)
                } else {
                    if selectedPrimitive != nil {
                        HStack(spacing: 6) {
                            pageButton("Shape", isSelected: !showsRepeat) { showsRepeat = false }
                            pageButton("Repeat", isSelected: showsRepeat) { showsRepeat = true }
                        }
                    }
                    if showsRepeat, selectedPrimitive != nil { mainRepeat } else { mainSettings; library }
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: Bool.self) { $0.size.width >= Self.wideEnough } action: { isWide = $0 }
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.blue.opacity(0.06)))
    }

    private var header: some View {
        HStack(spacing: 10) {
            Label("Primitives", systemImage: "cube.transparent")
                .font(.headline)
                .help("Choose a seed shape. Switching seeds keeps your transformations.")
            Spacer(minLength: 4)
            if let onResetAll { resetControl(onResetAll) }
            Button {
                showsShapeNames.toggle()
            } label: {
                // Icon only: the title stays as the accessibility label.
                // A filled book marks the open guide.
                Label(String(localized: "Shape names", table: "Learning"),
                      systemImage: showsShapeNames ? "book.fill" : "book")
                    .labelStyle(.iconOnly)
                    .font(.subheadline.weight(.medium))
                    .frame(minWidth: 26, minHeight: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityValue(showsShapeNames ? Text("Expanded", tableName: "Learning") : Text("Collapsed", tableName: "Learning"))
            .help(Text("Explore polygons, polyhedra and cross-polytopes", tableName: "Learning"))
        }
    }

    // MARK: - Main shape

    private var library: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(FractalPrimitiveKind.Family.allCases) { family in
                let members = family.members
                if !members.isEmpty {
                    seedGroup(title: family.title, subtitle: family.subtitle) {
                        ForEach(members) { primitive in
                            primitiveCard(primitive)
                        }
                    }
                }
            }
            if !userPrimitives.isEmpty || onNewPrimitive != nil {
                seedGroup(title: String(localized: "Your Primitives"),
                          subtitle: String(localized: "Written in Metal Studio. Right-click or long-press one to edit it.")) {
                    if let onNewPrimitive {
                        newPrimitiveCard(onNewPrimitive)
                    }
                    ForEach(userPrimitives, id: \.shortHash) { formula in
                        userPrimitiveCard(formula)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var mainSettings: some View {
        if cache.activeFormulaIsUserPrimitive {
            Text("This primitive's parameters are in the Formula section.")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else if let selectedPrimitive {
            dimensionsEditor(for: selectedPrimitive)
        } else {
            HStack(alignment: .top, spacing: 9) {
                Image(systemName: "cursorarrow.click.2")
                    .foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Choose a primitive to begin")
                        .font(.subheadline.weight(.semibold))
                    Text("This replaces the active formula with an analytic solid; it does not clear Transform, color, lighting, or animation settings.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
            .background(Color.accentColor.opacity(0.07), in: RoundedRectangle(cornerRadius: 10))
        }
    }

    @ViewBuilder
    private var mainRepeat: some View {
        if let selectedPrimitive { PrimitiveRepeatPanel(cache: cache, primitive: selectedPrimitive) }
    }

    private func pageButton(_ title: LocalizedStringKey, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline.weight(isSelected ? .semibold : .regular))
                .frame(maxWidth: .infinity, minHeight: Self.rowHeight)
                .modifier(RepeatChoiceBackground(isSelected: isSelected))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private static var rowHeight: CGFloat {
        #if os(macOS)
        28
        #else
        44
        #endif
    }

    private var mainName: String {
        if let selectedPrimitive { return selectedPrimitive.name.localizedDisplay }
        return userPrimitives.first { cache.fractalType == .custom && cache.activeCustomFormulaHash == $0.shortHash }?.name
            ?? String(localized: "Fractal")
    }

    // MARK: - Shapes beside it

    /// Every shape of the scene, for a narrow page.
    private var shapesRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Shapes in this scene").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 104), spacing: 6)], spacing: 6) {
                mainChip
                ForEach(cache.scenePrimitives) { objectChip($0) }
                addMenu
            }
        }
    }

    /// The same for the left column, where the library already shows the main shape.
    private var addedShapes: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("More shapes").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                .help("They join the main shape where they touch it. Only the main shape can repeat.")
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 104), spacing: 6)], spacing: 6) {
                if !cache.scenePrimitives.isEmpty { mainChip }
                ForEach(cache.scenePrimitives) { objectChip($0) }
                addMenu
            }
        }
    }

    private var mainChip: some View {
        chip(mainName, icon: selectedPrimitive?.icon ?? "cube.transparent",
             note: cache.primitiveRepeat?.isEnabled == true && selectedPrimitive?.canRepeat == true
                ? String(localized: "Main, repeats") : String(localized: "Main"),
             isSelected: object == nil) { chosenObject = nil }
    }

    private func objectChip(_ shape: ScenePrimitive) -> some View {
        chip(shape.kind.displayName, icon: shape.kind.icon, note: String(localized: "Added"),
             isSelected: object?.id == shape.id) { chosenObject = shape.id }
    }

    private func chip(_ name: String, icon: String, note: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Image(systemName: icon).frame(width: 18)
                VStack(alignment: .leading, spacing: 0) {
                    Text(name).font(.caption.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.8)
                    Text(note).font(.caption2).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, minHeight: 44)
            .modifier(RepeatChoiceBackground(isSelected: isSelected))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var addMenu: some View {
        Menu {
            ForEach(ScenePrimitiveKind.allCases, id: \.self) { kind in
                Button {
                    cache.addScenePrimitive(kind)
                    chosenObject = cache.scenePrimitives.last?.id
                } label: {
                    Label(kind.displayName, systemImage: kind.icon)
                }
            }
        } label: {
            Label("Add", systemImage: "plus")
                .font(.caption.weight(.semibold))
                .foregroundStyle(Color.accentColor)
                .frame(maxWidth: .infinity, minHeight: 44)
                .modifier(RepeatChoiceBackground(isSelected: false))
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .disabled(cache.scenePrimitives.count >= ScenePrimitive.maximumCount)
        .help("Add a shape beside the main one, up to \(ScenePrimitive.maximumCount).")
    }

    // MARK: - Cards

    private func primitiveCard(_ primitive: FractalPrimitiveKind) -> some View {
        seedCard(icon: primitive.icon, name: primitive.name.localizedDisplay, summary: primitive.summary,
                 isSelected: selectedPrimitive == primitive,
                 accessibilityName: String(localized: "Primitive: \(primitive.name.localizedDisplay)")) {
            chosenObject = nil
            cache.pushConstructionPrimitive(primitive)
        }
    }

    private func userPrimitiveCard(_ formula: EmbeddedFormula) -> some View {
        seedCard(icon: "cube.transparent", name: formula.name,
                 summary: formula.formulaDescription ?? String(localized: "Written in Metal Studio."),
                 isSelected: cache.fractalType == .custom
                    && cache.activeCustomFormulaHash == formula.shortHash,
                 accessibilityName: String(localized: "Your primitive: \(formula.name)")) {
            chosenObject = nil
            cache.pushCustomFormula(formula)
        }
        .contextMenu {
            if let onEditPrimitive {
                Button(EffectActionLabel.edit) { onEditPrimitive(formula) }
            }
        }
    }

    /// One lozenge in two halves: clear the transforms, or the whole scene.
    private func resetControl(_ resetAll: @escaping () -> Void) -> some View {
        HStack(spacing: 8) {
            Label { if isWide { Text("Reset") } } icon: { Image(systemName: AppIcons.arrowCounterclockwise) }
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            HStack(spacing: 0) {
                Button { cache.removeAllTransforms() } label: { resetHalf("Transforms") }
                    .disabled(!cache.hasTransformsToRemove)
                    .help("Remove all transforms. The shape, lighting and color stay as they are.")
                    .accessibilityLabel("Remove all transforms")
                Rectangle()
                    .fill(Color.secondary.opacity(0.35))
                    .frame(width: 1)
                Button(action: resetAll) { resetHalf("All") }
                    .help("Reset transforms, scene objects, lighting, color, effects, music and view to defaults. The selected shape stays.")
                    .accessibilityLabel("Reset everything to defaults")
            }
            .buttonStyle(.plain)
            .fixedSize()
            .background(Color.secondary.opacity(0.10))
            .clipShape(Capsule())
            .overlay(Capsule().strokeBorder(Color.secondary.opacity(0.35), lineWidth: 1))
        }
    }

    private func resetHalf(_ title: LocalizedStringKey) -> some View {
        #if os(macOS)
        let height: CGFloat = 26
        #else
        let height: CGFloat = 44
        #endif
        return Text(title)
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 14)
            .frame(minHeight: height)
            .contentShape(Rectangle())
    }

    private func newPrimitiveCard(_ action: @escaping () -> Void) -> some View {
        seedCard(icon: "plus", name: String(localized: "New Primitive"),
                 summary: String(localized: "Write one in Metal Studio."),
                 isSelected: false, accessibilityName: String(localized: "New primitive"),
                 isAddCard: true, action: action)
    }

    /// One card of the grid: a picture and a name. The summary is in the hover
    /// help and the accessibility hint.
    private func seedCard(icon: String, name: String, summary: String, isSelected: Bool,
                          accessibilityName: String, isAddCard: Bool = false,
                          action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.title3)
                    .frame(height: 22)
                    .foregroundStyle(isSelected || isAddCard ? Color.accentColor : Color.secondary)
                Text(name)
                    .font(.caption2)
                    .foregroundStyle(isAddCard ? Color.accentColor : Color.primary)
                    .multilineTextAlignment(.center)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .frame(minHeight: 14)
            }
            .padding(.vertical, 7)
            .padding(.horizontal, 4)
            .frame(maxWidth: .infinity)
            .modifier(RepeatChoiceBackground(isSelected: isSelected))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityName)
        .help(summary)
        .accessibilityHint(summary)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func dimensionsEditor(for primitive: FractalPrimitiveKind) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                // Beside the library its name is in the heading above.
                Label(isWide ? String(localized: "Dimensions") : String(localized: "\(primitive.name.localizedDisplay) Dimensions"),
                      systemImage: "ruler")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Button {
                    cache.pushConstructionPrimitive(primitive, resetsShell: true)
                } label: {
                    Label("Reset", systemImage: AppIcons.arrowCounterclockwise)
                        .font(.caption)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("Reset \(primitive.name.localizedDisplay.lowercased()) dimensions")
            }

            ForEach(primitive.dimensions) { dimension in
                EffectSliderRow(
                    icon: dimension.icon,
                    label: dimension.name,
                    value: dimensionBinding(dimension),
                    range: dimension.range,
                    enabled: .constant(true),
                    onChanged: {},
                    showToggle: false,
                    valueFormat: { String(format: "%.2f", locale: .current, $0) },
                    rangeKey: ParameterNodeRegistry.shared.node(
                        for: .constructionPrimitive, formulaIndex: dimension.index
                    )?.id
                )
            }

            if primitive.canBeHollow { hollowEditor }
        }
        .padding(10)
        .background(Color.accentColor.opacity(0.07), in: RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(Color.accentColor.opacity(0.22), lineWidth: 1)
        )
    }

    @ViewBuilder
    private var hollowEditor: some View {
        Toggle(isOn: Binding(get: { cache.isPrimitiveHollow }, set: { cache.setPrimitiveHollow($0) })) {
            Label("Hollow", systemImage: "square.dashed.inset.filled")
                .font(.subheadline)
        }
        .toggleStyle(.switch)
        .help("Draws only the surface, with empty space inside.")

        if cache.isPrimitiveHollow {
            let thickness = FractalPrimitiveKind.Dimension(
                index: FractalPrimitiveKind.shellThicknessIndex, name: "Shell Thickness",
                icon: "circle.circle", range: FractalPrimitiveKind.shellThicknessRange)
            EffectSliderRow(
                icon: thickness.icon,
                label: thickness.name,
                value: dimensionBinding(thickness),
                range: thickness.range,
                enabled: .constant(true),
                onChanged: {},
                showToggle: false,
                valueFormat: { String(format: "%.3f", locale: .current, $0) },
                rangeKey: ParameterNodeRegistry.shared.node(
                    for: .constructionPrimitive, formulaIndex: thickness.index
                )?.id
            )
            Text("Walls keep this thickness after transforms and repeats. At 0 the surface is as thin as it can be drawn.")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func dimensionBinding(_ dimension: FractalPrimitiveKind.Dimension) -> Binding<Float> {
        Binding(
            get: { FormulaCatalog.getParam(cache.formulaParams, index: dimension.index) },
            set: { newValue in
                guard cache.fractalType == .constructionPrimitive,
                      let node = ParameterNodeRegistry.shared.node(
                        for: .constructionPrimitive,
                        formulaIndex: dimension.index
                      ) else { return }

                let allowed = ParameterRangeOverrides.clampRange(for: node.id, default: dimension.range)
                cache.dispatchParameterOperation(ParameterOperation(
                    targetID: node.id,
                    source: .slider,
                    value: min(max(newValue, allowed.lowerBound), allowed.upperBound),
                    frameIndex: UInt64(Date().timeIntervalSince1970 * 1_000)
                ))
            }
        )
    }

    private func scenePrimitiveEditor(_ primitive: ScenePrimitive) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Label(primitive.kind.displayName, systemImage: primitive.kind.icon)
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Button(role: .destructive) {
                    cache.removeScenePrimitive(id: primitive.id)
                    chosenObject = nil
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.borderless)
                .help("Remove \(primitive.kind.displayName)")
            }

            VStack(alignment: .leading, spacing: 5) {
                Text("Exact Placement")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                HStack(spacing: 7) {
                    exactField("X", value: scenePositionBinding(id: primitive.id, axis: 0))
                    exactField("Y", value: scenePositionBinding(id: primitive.id, axis: 1))
                    exactField("Z", value: scenePositionBinding(id: primitive.id, axis: 2))
                    exactField("Scale", value: sceneScaleBinding(id: primitive.id))
                }
            }

            if !primitive.kind.dimensionDescriptors.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Dimensions")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    HStack(spacing: 7) {
                        ForEach(primitive.kind.dimensionDescriptors) { descriptor in
                            exactField(
                                descriptor.name,
                                value: sceneDimensionBinding(
                                    id: primitive.id,
                                    index: descriptor.index
                                )
                            )
                        }
                    }
                }
            }
        }
        .padding(10)
        .background(Color.accentColor.opacity(0.07), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.accentColor.opacity(0.22), lineWidth: 1))
    }

    private func exactField(_ label: String, value: Binding<Float>) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label.localizedDisplay)
                .font(.caption2)
                .foregroundStyle(.tertiary)
            TextField(
                label.localizedDisplay,
                value: value,
                format: .number.precision(.fractionLength(0...6))
            )
            .textFieldStyle(.roundedBorder)
            .font(.caption.monospacedDigit())
            .frame(minWidth: 58)
        }
    }

    private func scenePositionBinding(id: UUID, axis: Int) -> Binding<Float> {
        Binding(
            get: {
                guard let value = cache.scenePrimitives.first(where: { $0.id == id }) else {
                    return 0
                }
                return value.position[axis]
            },
            set: { newValue in
                guard newValue.isFinite else { return }
                cache.updateScenePrimitive(id: id) { $0.position[axis] = newValue }
            }
        )
    }

    private func sceneScaleBinding(id: UUID) -> Binding<Float> {
        Binding(
            get: { cache.scenePrimitives.first(where: { $0.id == id })?.scale ?? 1 },
            set: { newValue in
                guard newValue.isFinite else { return }
                cache.updateScenePrimitive(id: id) { $0.scale = newValue }
            }
        )
    }

    private func sceneDimensionBinding(id: UUID, index: Int) -> Binding<Float> {
        Binding(
            get: {
                cache.scenePrimitives.first(where: { $0.id == id })?.dimensions[index] ?? 1
            },
            set: { newValue in
                guard newValue.isFinite else { return }
                cache.updateScenePrimitive(id: id) { $0.dimensions[index] = newValue }
            }
        )
    }
}

private extension ScenePrimitiveKind {
    struct DimensionDescriptor: Identifiable {
        let index: Int
        let name: String
        var id: Int { index }
    }

    var displayName: String {
        switch self {
        case .sphere: return String(localized: "Sphere")
        case .box: return String(localized: "Box")
        case .torus: return String(localized: "Torus")
        case .octahedron: return String(localized: "Octahedron")
        case .capsule: return String(localized: "Capsule")
        case .cylinder: return String(localized: "Cylinder")
        case .cone: return String(localized: "Cone")
        case .hexagonalPrism: return String(localized: "Hex Prism")
        case .pyramid: return String(localized: "Pyramid")
        case .tetrahedron: return String(localized: "Tetrahedron")
        case .icosahedron: return String(localized: "Icosahedron")
        case .dodecahedron: return String(localized: "Dodecahedron")
        }
    }

    var icon: String {
        switch self {
        case .sphere: return "circle.fill"
        case .box: return "cube.fill"
        case .torus: return "circle.dashed"
        case .octahedron: return "diamond.fill"
        case .capsule: return "capsule.fill"
        case .cylinder: return "cylinder.fill"
        case .cone, .pyramid, .tetrahedron: return "triangle.fill"
        case .hexagonalPrism, .icosahedron: return "hexagon.fill"
        case .dodecahedron: return "pentagon.fill"
        }
    }

    var dimensionDescriptors: [DimensionDescriptor] {
        switch self {
        case .sphere, .octahedron, .tetrahedron, .icosahedron, .dodecahedron:
            return [DimensionDescriptor(index: 0, name: "Radius")]
        case .box:
            return [
                DimensionDescriptor(index: 0, name: "Half X"),
                DimensionDescriptor(index: 1, name: "Half Y"),
                DimensionDescriptor(index: 2, name: "Half Z")
            ]
        case .torus:
            return [
                DimensionDescriptor(index: 0, name: "Major"),
                DimensionDescriptor(index: 1, name: "Tube")
            ]
        case .capsule:
            return [
                DimensionDescriptor(index: 0, name: "Half Length"),
                DimensionDescriptor(index: 1, name: "Radius")
            ]
        case .cylinder:
            return [
                DimensionDescriptor(index: 0, name: "Half Height"),
                DimensionDescriptor(index: 1, name: "Radius")
            ]
        case .cone:
            return [
                DimensionDescriptor(index: 0, name: "Half Height"),
                DimensionDescriptor(index: 1, name: "Base Radius")
            ]
        case .hexagonalPrism:
            return [
                DimensionDescriptor(index: 0, name: "Half Height"),
                DimensionDescriptor(index: 1, name: "Radius")
            ]
        case .pyramid:
            return [
                DimensionDescriptor(index: 0, name: "Height"),
                DimensionDescriptor(index: 1, name: "Base Half Width")
            ]
        }
    }
}
