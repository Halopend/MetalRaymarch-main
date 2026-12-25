//
//  PrimitiveRepeatPanel.swift
//  Threshold
//
//  Repeat this primitive, on this polytope, at its corners, edges or faces.
//

import SwiftUI
import simd

struct PrimitiveRepeatPanel: View {
    let cache: ControlStateStore
    let primitive: FractalPrimitiveKind

    @State private var showsMore = false
    /// Closed until asked for: the panel sits above the shape library, and the
    /// open editor would push the library off the page.
    @State private var showsEditor = false
    /// The level whose own settings are open.
    @State private var openLevel: Int?
    /// Color mapping to go back to when Color by Level is switched off.
    @State private var mappingBeforeLevels: ColorMappingMode?
    private let outline = PrimitiveRepeatOutlineSwitch.shared

    private static let tileColumns = Array(repeating: GridItem(.flexible(minimum: 60), spacing: 8), count: 3)

    private var recipe: PrimitiveRepeat { cache.primitiveRepeat ?? PrimitiveRepeat() }
    private var isOn: Bool { cache.primitiveRepeat?.isEnabled ?? false }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle(isOn: Binding(get: { isOn }, set: { on in
                cache.updatePrimitiveRepeat { $0.isEnabled = on }
                showsEditor = on
            })) {
                Label("Repeat This Primitive", systemImage: "circle.hexagongrid")
                    .font(.subheadline.weight(.semibold))
            }
            .toggleStyle(.switch)
            .disabled(!primitive.canRepeat)

            if !primitive.canRepeat {
                note(primitive == .mandelbulbSeed
                    ? "Bulb Seed cannot repeat. It needs Mandelbulb Steps to give a true distance."
                    : "This shape cannot repeat, because it goes on without end.")
            } else if isOn {
                DisclosureGroup(isExpanded: $showsEditor) {
                    VStack(alignment: .leading, spacing: 10) { editor }
                        .padding(.top, 8)
                } label: {
                    Text("Repeat settings").font(.caption.weight(.semibold))
                }
            } else {
                note("Grow smaller copies on the shape, then smaller copies on those.")
            }
        }
        .padding(10)
        .background(Color.purple.opacity(0.07), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.purple.opacity(0.22), lineWidth: 1))
        .onAppear { outline.isPanelVisible = true }
        .onDisappear { outline.isPanelVisible = false }
    }

    private func note(_ text: LocalizedStringKey) -> some View {
        Text(text)
            .font(.caption2)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: - Recipe

    @ViewBuilder
    private var editor: some View {
        HStack {
            presetMenu
            Spacer(minLength: 8)
            Text("\(recipe.shapeCount.formatted(.number.notation(.compactName).precision(.significantDigits(1...3)))) shapes")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        }

        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text("On this polytope").font(.caption.weight(.semibold))
                if !recipe.isKepler {
                    let symbol = recipe.polytope.schlafli(sides: recipe.sides)
                    Text(verbatim: "{\(symbol.p),\(symbol.q)}")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.tertiary)
                        .help("Schläfli symbol")
                        .accessibilityHidden(true)
                }
            }
            LazyVGrid(columns: Self.tileColumns, spacing: 8) {
                ForEach(RepeatPolytope.allCases) { polytopeTile($0) }
                keplerTile
            }
            if recipe.polytope == .polygon, !recipe.isKepler {
                slider(label: "Sides", icon: "hexagon", range: Float(PrimitiveRepeat.sidesRange.lowerBound)...Float(PrimitiveRepeat.sidesRange.upperBound),
                       step: 1, get: { Float($0.sides) }, set: { $0.sides = Int($1.rounded()) },
                       format: { Int($0.rounded()).formatted() })
            }
        }

        VStack(alignment: .leading, spacing: 6) {
            Text("At its").font(.caption.weight(.semibold))
            HStack(spacing: 8) {
                let frames = recipe.isKepler
                    ? PrimitiveRepeat.keplerSolids.map { PolytopeFrame($0, sides: 6) } : [PolytopeFrame(recipe)]
                ForEach(RepeatPosition.allCases) { position in
                    positionButton(position, count: frames.reduce(0) { $0 + $1.directions(position).count })
                }
            }
        }

        slider(label: "Size", icon: "arrow.up.left.and.arrow.down.right", range: PrimitiveRepeat.sizeRange,
               get: \.size, set: { $0.size = $1 }, format: Self.percent)
        // Kepler's solids set their own spacing.
        if !recipe.isKepler {
            slider(label: "Gap", icon: "arrow.left.and.right", range: PrimitiveRepeat.gapRange,
                   get: \.gap, set: { $0.gap = abs($1) < 0.005 ? 0 : $1 },
                   format: { abs($0) < 0.005 ? String(localized: "Touch") : Self.percent($0) })
        }
        slider(label: "Levels", icon: "square.stack.3d.up", range: recipe.levelsLimits, step: 0.1,
               get: \.levels, set: { $0.levels = $1 },
               format: { $0.formatted(.number.precision(.fractionLength(1))) })

        levelList
        exactnessNote

        DisclosureGroup(isExpanded: $showsMore) {
            VStack(alignment: .leading, spacing: 8) {
                slider(label: "Turn", icon: "arrow.clockwise", range: PrimitiveRepeat.turnRange, step: 1,
                       get: \.turn, set: { $0.turn = $1 }, format: Self.degrees)
                slider(label: "Tilt", icon: "angle", range: PrimitiveRepeat.tiltRange, step: 1,
                       get: \.tilt, set: { $0.tilt = $1 }, format: Self.degrees)
                slider(label: "Show From", icon: "eye", range: recipe.levelsLimits, step: 1,
                       get: { Float($0.showFrom) }, set: { $0.showFrom = Int($1.rounded()) },
                       format: { $0 < 0.5 ? String(localized: "Parent") : Int($0.rounded()).formatted() })
                slider(label: "Blend Joins", icon: "drop", range: PrimitiveRepeat.blendRange,
                       get: \.blend, set: { $0.blend = $1 }, format: Self.percent)
            }
            .padding(.top, 6)
        } label: {
            Group {
                if moreInUse > 0 { Text("More (\(moreInUse) in use)") } else { Text("More options") }
            }
            .font(.caption.weight(.semibold))
        }

        Toggle(isOn: Binding(get: { outline.wanted }, set: { outline.wanted = $0 })) {
            Text("Show Polytope").font(.caption)
        }
        .disabled(recipe.isKepler)
        .help("Draw the polytope and the places copies go. This guide is not saved with the scene.")
        Toggle(isOn: colorByLevel) {
            Text("Color by Level").font(.caption)
        }
        .help("Color each round of copies differently. This sets the scene's color mapping to Iterations.")
    }

    // MARK: - Levels

    private var levelList: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Each level").font(.caption.weight(.semibold))
            ForEach(0...Int(recipe.levels.rounded(.up)), id: \.self) { levelRow($0) }
        }
    }

    private func levelTitle(_ level: Int) -> String {
        if level == 0 { return String(localized: "Parent") }
        return recipe.isKepler ? PrimitiveRepeat.keplerSolids[level - 1].title : String(localized: "Level \(level)")
    }

    @ViewBuilder
    private func levelRow(_ level: Int) -> some View {
        let rule = recipe.rule(level)
        let isOpen = openLevel == level
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Button {
                    openLevel = isOpen ? nil : level
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: isOpen ? "chevron.down" : "chevron.right")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .frame(width: 10)
                        Text(levelTitle(level)).font(.caption)
                        if !Self.overridesNothing(rule) {
                            Circle().fill(Color.accentColor).frame(width: 5, height: 5)
                                .accessibilityLabel("Has its own settings")
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityValue(isOpen ? Text("Open") : Text("Closed"))
                Spacer(minLength: 4)
                Picker(levelTitle(level), selection: Binding(
                    get: { rule.mode },
                    set: { mode in cache.updatePrimitiveRepeat { $0.updateRule(level) { $0.mode = mode } } }
                )) {
                    Text("Draw").tag(RepeatLevelMode.draw)
                    Text("Hide").tag(RepeatLevelMode.hidden)
                    // Nothing comes before the parent, so it cannot be skipped.
                    if level > 0 { Text("Skip").tag(RepeatLevelMode.skip) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
                .fixedSize()
                .help("Hide keeps this level's places, so later levels still grow on them. Skip leaves the level out.")
            }
            if isOpen { levelSettings(level, rule) }
        }
        .padding(.vertical, 4)
        .padding(.horizontal, 6)
        .background(Color.primary.opacity(isOpen ? 0.05 : 0.025), in: RoundedRectangle(cornerRadius: 7))
    }

    /// True when the level only draws, hides or skips, and takes all else from the recipe.
    private static func overridesNothing(_ rule: RepeatLevelRule) -> Bool {
        var plain = rule
        plain.mode = .draw
        return plain.isDefault
    }

    private func setRule(_ level: Int, _ mutate: @escaping (inout RepeatLevelRule) -> Void) {
        cache.updatePrimitiveRepeat { $0.updateRule(level, mutate) }
    }

    @ViewBuilder
    private func levelSettings(_ level: Int, _ rule: RepeatLevelRule) -> some View {
        if level > 0 {
            levelChoice("Combine", selection: Binding(
                get: { rule.combine ?? .add }, set: { value in setRule(level) { $0.combine = value == .add ? nil : value } }
            )) {
                Text("Add").tag(RepeatCombine.add)
                Text("Subtract").tag(RepeatCombine.subtract)
                Text("Intersect").tag(RepeatCombine.intersect)
            }
            if !recipe.isKepler {
                levelChoice("Polytope", selection: Binding(
                    get: { rule.polytope }, set: { value in setRule(level) { $0.polytope = value } }
                )) {
                    Text("Same as the recipe").tag(RepeatPolytope?.none)
                    ForEach(RepeatPolytope.allCases) { Text($0.title).tag(RepeatPolytope?.some($0)) }
                }
            }
            levelChoice("Position", selection: Binding(
                get: { rule.position }, set: { value in setRule(level) { $0.position = value } }
            )) {
                Text("Same as the recipe").tag(RepeatPosition?.none)
                Text("Corners").tag(RepeatPosition?.some(.corners))
                Text("Edges").tag(RepeatPosition?.some(.edges))
                Text("Faces").tag(RepeatPosition?.some(.faces))
            }
            levelChoice("Shape", selection: Binding(
                get: { rule.shape?.kind },
                set: { value in setRule(level) { $0.shape = value.map { RepeatLevelShape($0) } } }
            )) {
                Text("Same as the primitive").tag(FractalPrimitiveKind?.none)
                ForEach(FractalPrimitiveKind.allCases.filter(\.canRepeat)) {
                    Text($0.name.localizedDisplay).tag(FractalPrimitiveKind?.some($0))
                }
            }
            levelSlider(level, label: "Size", icon: "arrow.up.left.and.arrow.down.right",
                        range: PrimitiveRepeat.sizeRange, path: \.size, fallback: recipe.size)
            if !recipe.isKepler {
                levelSlider(level, label: "Gap", icon: "arrow.left.and.right",
                            range: PrimitiveRepeat.gapRange, path: \.gap, fallback: recipe.gap)
            }
            levelSlider(level, label: "Blend Joins", icon: "drop",
                        range: PrimitiveRepeat.blendRange, path: \.blend, fallback: recipe.blend)
        }
        levelSlider(level, label: "Color", icon: "paintpalette",
                    range: RepeatLevelRule.colourRange, path: \.colour, fallback: 0.5)
        if !Self.overridesNothing(rule) {
            Button("Use the Recipe's Settings") {
                setRule(level) { $0 = RepeatLevelRule(mode: $0.mode) }
            }
            .controlSize(.small)
        }
    }

    private func levelChoice<Value: Hashable, Options: View>(
        _ title: LocalizedStringKey, selection: Binding<Value>, @ViewBuilder options: () -> Options
    ) -> some View {
        HStack {
            Text(title).font(.caption)
            Spacer(minLength: 8)
            Picker(title, selection: selection, content: options)
                .labelsHidden()
                .controlSize(.small)
                .fixedSize()
        }
    }

    /// A value the level takes from the recipe until its switch is on.
    private func levelSlider(_ level: Int, label: String, icon: String, range: ClosedRange<Float>,
                             path: WritableKeyPath<RepeatLevelRule, Float?>, fallback: Float) -> some View {
        EffectSliderRow(
            icon: icon,
            label: label,
            value: Binding(get: { recipe.rule(level)[keyPath: path] ?? fallback },
                           set: { value in setRule(level) { $0[keyPath: path] = value } }),
            range: range,
            enabled: Binding(get: { recipe.rule(level)[keyPath: path] != nil },
                             set: { on in setRule(level) { $0[keyPath: path] = on ? fallback : nil } }),
            onChanged: {},
            allowsRangeOverride: false
        )
    }

    // MARK: - Exactness

    @ViewBuilder
    private var exactnessNote: some View {
        switch recipe.exactness(for: cache.formulaParams) {
        case .exact:
            Label("Exact distance", systemImage: "checkmark.seal")
                .font(.caption)
                .foregroundStyle(.green)
                .help("The renderer knows the true distance to every copy, so this draws at full speed.")
        case .safe(let reasons):
            VStack(alignment: .leading, spacing: 3) {
                Label("Safe distance", systemImage: "shield.lefthalf.filled")
                    .font(.caption)
                    .help("The renderer uses a careful estimate here, so it can take more steps to draw.")
                ForEach(RepeatSafeReason.allCases.filter(reasons.contains), id: \.self) { reason in
                    note(reason.sentence)
                }
            }
        }
    }

    private var moreInUse: Int {
        [recipe.turn != 0, recipe.tilt != 0, recipe.showFrom != 0, recipe.blend != 0].count { $0 }
    }

    private var colorByLevel: Binding<Bool> {
        Binding(
            get: { cache.color.gradientState.gradient.mappingMode == .iterations },
            set: { on in
                let current = cache.color.gradientState.gradient.mappingMode
                let mode: ColorMappingMode
                if on {
                    mappingBeforeLevels = current
                    mode = .iterations
                } else {
                    mode = mappingBeforeLevels ?? .orbitTrap
                }
                cache.color.gradientState.gradient.mappingMode = mode
                cache.push(\.colorMappingMode, value: mode)
            }
        )
    }

    private static func percent(_ value: Float) -> String {
        "\(Int((value * 100).rounded()))%"
    }

    private static func degrees(_ value: Float) -> String {
        "\(Int(value.rounded()))°"
    }

    private func slider(label: String, icon: String, range: ClosedRange<Float>, step: Float? = nil,
                        get: @escaping (PrimitiveRepeat) -> Float,
                        set: @escaping (inout PrimitiveRepeat, Float) -> Void,
                        format: @escaping (Float) -> String) -> some View {
        EffectSliderRow(
            icon: icon,
            label: label,
            value: Binding(get: { get(recipe) }, set: { value in cache.updatePrimitiveRepeat { set(&$0, value) } }),
            range: range,
            enabled: .constant(true),
            onChanged: {},
            showToggle: false,
            valueFormat: format,
            allowsRangeOverride: false,
            step: step
        )
    }

    // MARK: - Pictures

    private func polytopeTile(_ polytope: RepeatPolytope) -> some View {
        tile(polytope.title, isSelected: !recipe.isKepler && recipe.polytope == polytope,
             solids: [.init(polytope: polytope, radius: 1)]) {
            $0.isKepler = false
            $0.polytope = polytope
        }
    }

    private var keplerTile: some View {
        tile(String(localized: "Kepler"), isSelected: recipe.isKepler,
             solids: zip(PrimitiveRepeat.keplerSolids, PrimitiveRepeat.keplerSpheres).map { .init(polytope: $0, radius: $1) }) {
            $0.isKepler = true
        }
        .help("Five solids around one center, each fitted between two planet spheres, as in Kepler’s Mysterium Cosmographicum.")
    }

    private func tile(_ title: String, isSelected: Bool, solids: [PolytopeThumbnail.Solid],
                      select: @escaping (inout PrimitiveRepeat) -> Void) -> some View {
        Button {
            cache.updatePrimitiveRepeat(select)
        } label: {
            VStack(spacing: 2) {
                PolytopeThumbnail(solids: solids, sides: recipe.sides, position: recipe.position)
                    .frame(height: 62)
                Text(title)
                    .font(.caption2)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            .frame(maxWidth: .infinity)
            .padding(6)
            .modifier(RepeatChoiceBackground(isSelected: isSelected))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func positionButton(_ position: RepeatPosition, count: Int) -> some View {
        let selected = recipe.position == position
        return Button {
            cache.updatePrimitiveRepeat { $0.position = position }
        } label: {
            Text(position.title(count: count))
                .font(.caption)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .frame(maxWidth: .infinity, minHeight: 28)
                .padding(.horizontal, 4)
                .modifier(RepeatChoiceBackground(isSelected: selected))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    // MARK: - Presets

    private var presetMenu: some View {
        let current = PrimitiveRepeatPreset.all.first {
            $0.primitive == primitive && $0.recipe.hasSameRecipe(as: recipe)
        }
        return Menu {
            ForEach(PrimitiveRepeatPreset.all) { preset in
                Button(preset.title) {
                    var next = preset.recipe
                    next.id = recipe.id
                    if preset.primitive == primitive {
                        cache.updatePrimitiveRepeat { $0 = next }
                    } else {
                        cache.pushConstructionPrimitive(preset.primitive, repeating: next)
                    }
                }
            }
        } label: {
            Text("Preset: \(current?.title ?? String(localized: "Custom"))")
        }
        .controlSize(.small)
        .fixedSize()
        .help("Start from a ready-made repeat. A preset can also change the primitive.")
    }
}

struct PrimitiveRepeatPreset: Identifiable {
    let id: String
    let title: String
    let primitive: FractalPrimitiveKind
    let recipe: PrimitiveRepeat

    static let all: [PrimitiveRepeatPreset] = [
        .init(id: "starburst", title: String(localized: "Starburst"), primitive: .sphere,
              recipe: PrimitiveRepeat()),
        .init(id: "bloom", title: String(localized: "Icosahedral Bloom"), primitive: .sphere,
              recipe: PrimitiveRepeat(polytope: .icosahedron, position: .corners, size: 0.3, levels: 4)),
        .init(id: "sierpinski", title: String(localized: "Sierpinski"), primitive: .octahedron,
              recipe: PrimitiveRepeat(polytope: .tetrahedron, position: .corners, size: 0.5, gap: -0.42,
                                      levels: 6, showFrom: 6)),
        .init(id: "rings", title: String(localized: "Ring of Rings"), primitive: .sphere,
              recipe: PrimitiveRepeat(polytope: .polygon, position: .corners, size: 0.33)),
        .init(id: "coral", title: String(localized: "Twisted Coral"), primitive: .sphere,
              recipe: PrimitiveRepeat(size: 0.55, gap: -0.15, turn: 35, tilt: 28, levels: 6, blend: 0.18)),
        .init(id: "blocks", title: String(localized: "Corner Blocks"), primitive: .box,
              recipe: PrimitiveRepeat(position: .corners)),
        .init(id: "carved", title: String(localized: "Carved Cube"), primitive: .box,
              recipe: PrimitiveRepeat(size: 0.5, gap: -0.5, levels: 3,
                                      rules: [RepeatLevelRule(), RepeatLevelRule(combine: .subtract, shape: RepeatLevelShape(.sphere))])),
        .init(id: "tips", title: String(localized: "Only the Tips"), primitive: .sphere,
              recipe: PrimitiveRepeat(polytope: .octahedron, position: .corners, size: 0.4, levels: 4,
                                      rules: [RepeatLevelRule(mode: .hidden), RepeatLevelRule(mode: .hidden),
                                              RepeatLevelRule(mode: .hidden)])),
        .init(id: "mixed", title: String(localized: "Mixed Symmetry"), primitive: .sphere,
              recipe: PrimitiveRepeat(polytope: .icosahedron, position: .corners, size: 0.35, levels: 3,
                                      rules: [RepeatLevelRule(), RepeatLevelRule(),
                                              RepeatLevelRule(polytope: .cube, position: .faces)])),
        .init(id: "kepler", title: String(localized: "Kepler’s Mysterium Cosmographicum"), primitive: .sphere,
              recipe: PrimitiveRepeat(position: .corners, isKepler: true, size: 0.15,
                                      rules: [RepeatLevelRule(mode: .hidden)])),
    ]
}

private struct RepeatChoiceBackground: ViewModifier {
    let isSelected: Bool

    func body(content: Content) -> some View {
        content
            .background(RoundedRectangle(cornerRadius: 8)
                .fill(isSelected ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.045)))
            .overlay(RoundedRectangle(cornerRadius: 8)
                .stroke(isSelected ? Color.accentColor.opacity(0.7) : Color.primary.opacity(0.08), lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: 8))
    }
}

/// The wireframe of each solid, with a dot everywhere a copy will go.
struct PolytopeThumbnail: View {
    struct Solid {
        let polytope: RepeatPolytope
        /// Corner radius, 1 for the largest solid.
        let radius: Float
    }

    let solids: [Solid]
    let sides: Int
    let position: RepeatPosition

    var body: some View {
        Canvas { context, size in
            let radius = min(size.width, size.height) * 0.42
            /// x and y on the canvas, z toward the viewer.
            func project(_ v: SIMD3<Float>) -> (point: CGPoint, depth: Float) {
                let x = v.x * cos(0.45) + v.z * sin(0.45)
                let z = v.z * cos(0.45) - v.x * sin(0.45)
                let y = v.y * cos(0.35) - z * sin(0.35)
                return (CGPoint(x: size.width / 2 + CGFloat(x) * radius,
                                y: size.height / 2 - CGFloat(y) * radius),
                        z * cos(0.35) + v.y * sin(0.35))
            }
            for solid in solids {
                let frame = PolytopeFrame(solid.polytope, sides: sides)
                let corners = frame.directions(.corners)
                for (a, b) in frame.edges(corners: corners) {
                    let from = project(corners[a] * solid.radius), to = project(corners[b] * solid.radius)
                    var line = Path()
                    line.move(to: from.point)
                    line.addLine(to: to.point)
                    context.stroke(line, with: .color(.secondary.opacity(from.depth + to.depth < -0.1 ? 0.35 : 1)),
                                   lineWidth: solids.count > 1 ? 0.6 : 1)
                }
                // A flat polygon's two faces are above and below its middle.
                let distance = frame.radius(position) > 0 ? frame.radius(position) : 0.45
                for direction in frame.directions(position) {
                    let dot = project(direction * (distance * solid.radius))
                    let r: CGFloat = max(2.8 * CGFloat(solid.radius), 0.7)
                    context.fill(Path(ellipseIn: CGRect(x: dot.point.x - r, y: dot.point.y - r, width: 2 * r, height: 2 * r)),
                                 with: .color(.orange.opacity(dot.depth < -0.05 ? 0.55 : 1)))
                }
            }
        }
        .accessibilityHidden(true)
    }
}

private extension RepeatPolytope {
    var title: String {
        switch self {
        case .tetrahedron: return String(localized: "Tetrahedron")
        case .cube: return String(localized: "Cube")
        case .octahedron: return String(localized: "Octahedron")
        case .dodecahedron: return String(localized: "Dodecahedron")
        case .icosahedron: return String(localized: "Icosahedron")
        case .polygon: return String(localized: "Polygon")
        }
    }
}

private extension RepeatPosition {
    func title(count: Int) -> String {
        switch self {
        case .corners: return String(localized: "\(count) corners")
        case .edges: return String(localized: "\(count) edges")
        case .faces: return String(localized: "\(count) faces")
        }
    }
}

private extension RepeatSafeReason {
    var sentence: LocalizedStringKey {
        switch self {
        case .turned: return "A level is turned or tilted."
        case .mixedPolytopes: return "Levels use different polytopes."
        case .shapeLacksSymmetry: return "A shape does not match the polytope's mirrors where it sits."
        case .crossesWall: return "Copies reach past their own part of the polytope, so they are cut where they meet."
        case .shapeIsBound: return "A shape's own distance is an estimate."
        case .blended: return "Joins are blended."
        case .carved: return "A level subtracts or intersects."
        case .rotatedPrimitive: return "The primitive is rotated."
        }
    }
}
