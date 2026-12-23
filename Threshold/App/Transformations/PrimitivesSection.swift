//
//  PrimitivesSection.swift
//  Threshold
//
//  Dedicated analytic-solid library. Primitive selection changes the base
//  distance estimator while deliberately preserving the composable Transform
//  stack that is edited in TransformationsSection.
//

import SwiftUI

/// The Apply action checks authoritative state again: a scene load or another
/// editor can change the seed/stack after SwiftUI produced a suggestion card.
enum PrimitiveTransformSuggestions {
    @MainActor
    @discardableResult
    static func apply(_ recipe: WarpRecipe, to cache: ControlStateStore,
                      expectedSeed: FractalPrimitiveKind, variation: UInt64,
                      eligibleKinds: Set<SpaceWarpKind>) -> Bool {
        guard let settings = cache.renderSettings,
              settings.fractalType == .constructionPrimitive,
              settings.spaceWarpStack.isEmpty,
              FractalPrimitiveKind(rawSelector: FormulaCatalog.getParam(
                settings.formulaParams, index: 0
              )) == expectedSeed,
              let ops = recipe.suggestedStack(
                for: expectedSeed,
                size: FormulaCatalog.getParam(settings.formulaParams, index: 1),
                secondarySize: FormulaCatalog.getParam(settings.formulaParams, index: 2),
                variation: variation, eligibleKinds: eligibleKinds
              ) else { return false }
        cache.replaceSpaceWarpStack(ops)
        return cache.spaceWarpStack.map(\.id) == ops.map(\.id)
    }
}

struct PrimitivesSection: View {
    let cache: ControlStateStore
    /// Source of the primitives written in Metal Studio.
    var formulaLibrary: FormulaLibraryStore? = nil
    /// Opens the Studio on a new primitive; nil where there is no Studio.
    var onNewPrimitive: (() -> Void)? = nil
    /// Opens the Studio on an existing primitive.
    var onEditPrimitive: ((EmbeddedFormula) -> Void)? = nil
    @State private var recipeVariations: [WarpRecipeID: UInt64] = [:]
    @State private var showsShapeNames = false

    private var hasEmptyTransformStack: Bool {
        _ = cache.spaceWarpStructureRevision
        return cache.spaceWarpStack.isEmpty
    }

    private var selectedPrimitive: FractalPrimitiveKind? { cache.selectedPrimitive }

    private static let columns = [GridItem(.adaptive(minimum: 145), spacing: 8)]

    /// Library formulas marked `// @primitive`, by name.
    private var userPrimitives: [EmbeddedFormula] {
        (formulaLibrary?.entries ?? []).map(\.formula).filter(\.isUserPrimitive)
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private func seedGroup<Content: View>(title: String, subtitle: String,
                                          @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title.localizedDisplay)
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.tertiary)
                    .textCase(.uppercase)
                Text(subtitle.localizedDisplay)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            LazyVGrid(columns: Self.columns, spacing: 8) {
                content()
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Label("Primitives", systemImage: "cube.transparent")
                        .font(.headline)
                    Spacer(minLength: 4)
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
                Text("Choose a seed shape. Switching seeds keeps your transformations.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if showsShapeNames {
                ShapeNameGuide(primitive: selectedPrimitive)
            }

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

            if cache.activeFormulaIsUserPrimitive {
                Text("This primitive's parameters are in the Formula section.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else if let selectedPrimitive {
                dimensionsEditor(for: selectedPrimitive)
                if selectedPrimitive != .mandelboxSeed, hasEmptyTransformStack {
                    suggestedTransforms(for: selectedPrimitive)
                }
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
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .background(Color.accentColor.opacity(0.07), in: RoundedRectangle(cornerRadius: 10))
            }

            sceneAssemblyEditor
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.blue.opacity(0.06)))
    }

    @ViewBuilder
    private func suggestedTransforms(for primitive: FractalPrimitiveKind) -> some View {
        // The Transformations editor currently uses the direct-edit policy.
        let eligibleKinds = TransformationAccessPolicy.eligibleKinds(
            from: SpaceWarpKind.allCases, mode: .justUse, mappedIDs: []
        )
        let size = FormulaCatalog.getParam(cache.formulaParams, index: 1)
        let secondarySize = FormulaCatalog.getParam(cache.formulaParams, index: 2)
        let recipes = WarpCatalog.suggestedRecipes(
            for: primitive, size: size, secondarySize: secondarySize, eligibleKinds: eligibleKinds
        )
        if !recipes.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Label("Suggested transforms", systemImage: "sparkles")
                    .font(.subheadline.weight(.semibold))
                ForEach(recipes) { recipe in
                    let variation = recipeVariations[recipe.id, default: 0]
                    if let ops = recipe.suggestedStack(
                        for: primitive, size: size, secondarySize: secondarySize, variation: variation,
                        eligibleKinds: eligibleKinds
                    ) {
                        VStack(alignment: .leading, spacing: 5) {
                            HStack(spacing: 8) {
                                Label(recipe.name.localizedDisplay, systemImage: recipe.icon)
                                    .font(.caption.weight(.semibold))
                                Spacer(minLength: 4)
                                Button("Vary") {
                                    recipeVariations[recipe.id] = variation &+ 1
                                }
                                .help("Try nearby settings while keeping the same transformation sequence")
                                Button("Apply") {
                                    PrimitiveTransformSuggestions.apply(
                                        recipe, to: cache, expectedSeed: primitive,
                                        variation: variation, eligibleKinds: eligibleKinds
                                    )
                                }
                                .buttonStyle(.borderedProminent)
                                .accessibilityLabel("Apply \(recipe.name.localizedDisplay) to \(primitive.name.localizedDisplay)")
                            }
                            Text(recipe.blurb.localizedDisplay)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            Text(variationSummary(for: recipe, ops: ops))
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                            let variant = variation == 0 ? Text("Curated") : Text("Variation \(variation.formatted())")
                            let steps = WarpRecipe.operationCount(ops)
                            HStack {
                                variant
                                Text("·")
                                if steps == 1 {
                                    Text("1 step")
                                } else {
                                    Text("\(steps) steps")
                                }
                            }
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                        .controlSize(.small)
                        .padding(8)
                        .background(Color.accentColor.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
                    }
                }
            }
        }
    }

    private func variationSummary(for recipe: WarpRecipe, ops: [SpaceWarpOpValue]) -> String {
        recipe.parameterRanges.compactMap { parameter in
            guard ops.indices.contains(parameter.operationIndex) else { return nil }
            let op = ops[parameter.operationIndex]
            let value = op[parameter.field]
            let label = parameter.field == .strength
                ? op.kind.displayName : op.kind.musicFieldLabel(parameter.field)
            return "\(label) \(value.formatted(.number.precision(.fractionLength(2))))"
        }.joined(separator: " · ")
    }

    private func primitiveCard(_ primitive: FractalPrimitiveKind) -> some View {
        seedCard(icon: primitive.icon, name: primitive.name.localizedDisplay, summary: primitive.summary,
                 isSelected: selectedPrimitive == primitive,
                 accessibilityName: String(localized: "Primitive: \(primitive.name.localizedDisplay)")) {
            cache.pushConstructionPrimitive(primitive)
        }
    }

    private func userPrimitiveCard(_ formula: EmbeddedFormula) -> some View {
        seedCard(icon: "cube.transparent", name: formula.name,
                 summary: formula.formulaDescription ?? String(localized: "Written in Metal Studio."),
                 isSelected: cache.fractalType == .custom
                    && cache.activeCustomFormulaHash == formula.shortHash,
                 accessibilityName: String(localized: "Your primitive: \(formula.name)")) {
            cache.pushCustomFormula(formula)
        }
        .contextMenu {
            if let onEditPrimitive {
                Button(EffectActionLabel.edit) { onEditPrimitive(formula) }
            }
        }
    }

    private func newPrimitiveCard(_ action: @escaping () -> Void) -> some View {
        seedCard(icon: "plus", name: String(localized: "New Primitive"),
                 summary: String(localized: "Write one in Metal Studio."),
                 isSelected: false, accessibilityName: String(localized: "New primitive"),
                 isAddCard: true, action: action)
    }

    /// One card of the grid. Every card is one name line and two summary
    /// lines, so the rows are all the same height; the full summary is in the
    /// hover help and the accessibility hint.
    private func seedCard(icon: String, name: String, summary: String, isSelected: Bool,
                          accessibilityName: String, isAddCard: Bool = false,
                          action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 9) {
                Image(systemName: icon)
                    .font(.title3)
                    .frame(width: 24, height: 24)
                    .foregroundStyle(isSelected || isAddCard ? Color.accentColor : Color.secondary)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 5) {
                        Text(name)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(isAddCard ? Color.accentColor : Color.primary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                        Spacer(minLength: 0)
                        // Always laid out, so selecting a card cannot change its size.
                        Image(systemName: "checkmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(Color.accentColor)
                            .opacity(isSelected ? 1 : 0)
                            .accessibilityHidden(true)
                    }
                    Text(summary)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.leading)
                        .lineLimit(2, reservesSpace: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .padding(9)
            .background(
                RoundedRectangle(cornerRadius: 9).fill(
                    isSelected ? Color.accentColor.opacity(0.14)
                        : isAddCard ? Color.accentColor.opacity(0.05) : Color.primary.opacity(0.045)
                )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9).stroke(
                    isSelected ? Color.accentColor.opacity(0.7)
                        : isAddCard ? Color.accentColor.opacity(0.45) : Color.primary.opacity(0.08),
                    style: StrokeStyle(lineWidth: 1, dash: isAddCard ? [4, 3] : [])
                )
            )
            .contentShape(RoundedRectangle(cornerRadius: 9))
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
                Label("\(primitive.name.localizedDisplay) Dimensions", systemImage: "ruler")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Button {
                    cache.pushConstructionPrimitive(primitive)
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
        }
        .padding(10)
        .background(Color.accentColor.opacity(0.07), in: RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(Color.accentColor.opacity(0.22), lineWidth: 1)
        )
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

    private var sceneAssemblyEditor: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Scene Objects", systemImage: "square.3.layers.3d")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text("\(cache.scenePrimitives.count)/\(ScenePrimitive.maximumCount)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.tertiary)
                Menu {
                    ForEach(ScenePrimitiveKind.allCases, id: \.self) { kind in
                        Button {
                            cache.addScenePrimitive(kind)
                        } label: {
                            Label(kind.displayName, systemImage: kind.icon)
                        }
                    }
                } label: {
                    Label("Add", systemImage: "plus")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(cache.scenePrimitives.count >= ScenePrimitive.maximumCount)
            }

            Text("Objects are unioned with the active fractal in model space. Enter X, Y, and Z directly for exact placement.")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if cache.scenePrimitives.isEmpty {
                Text("No scene objects yet. Add an analytic solid.")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 6)
            } else {
                ForEach(cache.scenePrimitives) { primitive in
                    scenePrimitiveEditor(primitive)
                }
            }
        }
        .padding(10)
        .background(Color.indigo.opacity(0.07), in: RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(Color.indigo.opacity(0.2), lineWidth: 1)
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
        .padding(9)
        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 9))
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
