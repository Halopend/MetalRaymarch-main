//
//  PrimitiveRepeatPanel.swift
//  Threshold
//
//  Repeats the primitive on a polytope, at its corners, edges or faces.
//

import SwiftUI
import simd

/// Everything a repeat has, on one page with nothing to open. With All chosen
/// the controls set every level; with one level chosen, that level alone.
struct PrimitiveRepeatPanel: View {
    let cache: ControlStateStore
    let primitive: FractalPrimitiveKind

    /// nil is All.
    @State private var chosenLevel: Int?
    /// Color mapping to go back to when Color by Level is switched off.
    @State private var mappingBeforeLevels: ColorMappingMode?
    @State private var width: CGFloat = 420
    private let outline = PrimitiveRepeatOutlineSwitch.shared

    private var recipe: PrimitiveRepeat { cache.primitiveRepeat ?? PrimitiveRepeat() }
    private var isOn: Bool { primitive.canRepeat && cache.primitiveRepeat?.isEnabled ?? false }
    private var lastLevel: Int { Int(recipe.levels.rounded(.up)) }
    /// The chosen level, while the repeat still has it.
    private var level: Int? { chosenLevel.flatMap { $0 <= lastLevel ? $0 : nil } }
    private var gradient: GradientColorMap { cache.color.gradientState.gradient }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Toggle(isOn: Binding(get: { isOn }, set: { on in cache.updatePrimitiveRepeat { $0.isEnabled = on } })) {
                    Label("Repeat", systemImage: "circle.hexagongrid")
                        .font(.subheadline.weight(.semibold))
                }
                .toggleStyle(.switch)
                .fixedSize()
                .disabled(!primitive.canRepeat)
                Spacer(minLength: 8)
                if isOn { presetMenu }
            }

            if !primitive.canRepeat {
                note(primitive == .mandelbulbSeed
                    ? "Bulb Seed cannot repeat. It needs Mandelbulb Steps to give a true distance."
                    : "This shape cannot repeat, because it goes on without end.")
            } else if isOn {
                editor
            } else {
                note("Grow smaller copies on the shape, then smaller copies on those.")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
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
        HStack(alignment: .top, spacing: 10) {
            RepeatPicture(recipe: recipe, formula: cache.formulaParams, gradient: gradient, chosen: level) { size, gap in
                cache.updatePrimitiveRepeat {
                    if let size { $0.size = size }
                    if let gap { $0.gap = gap }
                }
            }
            .frame(width: min(width * 0.46, 220), height: 196)
            VStack(alignment: .leading, spacing: 6) {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 33, maximum: 80), spacing: 5)], spacing: 5) {
                    ForEach(RepeatPolytope.allCases) { polytopeTile($0) }
                    if level == nil { keplerTile }
                }
                ForEach(RepeatPosition.allCases) { positionButton($0) }
            }
            // The parent sits on nothing.
            .disabled(level == 0)
            .opacity(level == 0 ? 0.35 : 1)
        }

        levelStrip

        if let level { levelEditor(level) } else { sharedEditor }
    }

    private var sharedEditor: some View {
        VStack(alignment: .leading, spacing: 10) {
            sliderGrid {
                slider(label: "Levels", range: recipe.levelsLimits, step: 0.1,
                       get: \.levels, set: { $0.levels = $1 },
                       format: { $0.formatted(.number.precision(.fractionLength(1))) })
                placementSliders(nil)
                slider(label: "Show From", range: recipe.levelsLimits, step: 1,
                       get: { Float($0.showFrom) }, set: { $0.showFrom = Int($1.rounded()) },
                       format: { $0 < 0.5 ? String(localized: "Parent") : Int($0.rounded()).formatted() })
            }
            HStack(spacing: 16) {
                Toggle(isOn: colorByLevel) { Text("Color by Level").font(.caption) }
                    .help("Color each round of copies differently. This sets the scene's color mapping to Iterations.")
                Toggle(isOn: Binding(get: { outline.wanted }, set: { outline.wanted = $0 })) {
                    Text("Show Polytope").font(.caption)
                }
                .disabled(recipe.isKepler)
                .help("Draw the polytope and the places copies go. This guide is not saved with the scene.")
            }
            HStack(alignment: .firstTextBaseline) {
                exactnessNote
                Spacer(minLength: 8)
                Text("\(recipe.shapeCount.formatted(.number.notation(.compactName).precision(.significantDigits(1...3)))) shapes")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func sliderGrid<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 18), count: width < 360 ? 1 : 2), spacing: 8, content: content)
    }

    /// Size, gap, joins and turns: every level's, or one level's own.
    @ViewBuilder
    private func placementSliders(_ level: Int?) -> some View {
        slider(label: "Size", range: PrimitiveRepeat.sizeRange, level, \.size, \.size, format: Self.percent)
        // Kepler's solids set their own spacing.
        if !recipe.isKepler {
            slider(label: "Gap", range: PrimitiveRepeat.gapRange, level, \.gap, \.gap,
                   format: { abs($0) < 0.005 ? String(localized: "Touch") : Self.percent($0) })
        }
        slider(label: "Blend Joins", range: PrimitiveRepeat.blendRange, level, \.blend, \.blend, format: Self.percent)
        slider(label: "Turn", range: PrimitiveRepeat.turnRange, step: 1, level, \.turn, \.turn, format: Self.degrees)
        slider(label: "Tilt", range: PrimitiveRepeat.tiltRange, step: 1, level, \.tilt, \.tilt, format: Self.degrees)
        if polytope == .polygon, !recipe.isKepler {
            slider(label: "Sides", range: Float(PrimitiveRepeat.sidesRange.lowerBound)...Float(PrimitiveRepeat.sidesRange.upperBound), step: 1,
                   get: { r in Float(level.flatMap { r.rule($0).sides } ?? r.sides) },
                   set: { r, value in
                       let sides = Int(value.rounded())
                       if let level { r.updateRule(level) { $0.sides = sides } } else { r.sides = sides }
                   },
                   format: { Int($0.rounded()).formatted() })
        }
    }

    // MARK: - Levels

    private var levelStrip: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 40), spacing: 5)], spacing: 5) {
            levelChip(nil)
            ForEach(0...lastLevel, id: \.self) { levelChip($0) }
        }
    }

    private func levelTitle(_ level: Int) -> String {
        if level == 0 { return String(localized: "Parent") }
        return recipe.isKepler ? PrimitiveRepeat.keplerSolids[level - 1].title : String(localized: "Level \(level)")
    }

    private func levelChip(_ number: Int?) -> some View {
        let isSelected = level == number, rule = number.map { recipe.rule($0) }
        let isDrawn = number.map { rule?.mode == .draw && $0 >= recipe.showFrom } ?? true
        return Button {
            chosenLevel = number
        } label: {
            VStack(spacing: 2) {
                if let number {
                    let side = max(16 * pow(0.68, CGFloat(number)), 5), color = RepeatPicture.color(of: number, in: recipe, gradient)
                    Circle().fill(isDrawn ? color : .clear)
                        .stroke(isDrawn ? Color.primary.opacity(0.3) : .secondary, style: StrokeStyle(lineWidth: 1, dash: isDrawn ? [] : [2, 2]))
                        .frame(width: side, height: side)
                        .frame(height: 17)
                    Text(number == 0 ? String(localized: "Parent") : number.formatted())
                        .font(.caption2).lineLimit(1).minimumScaleFactor(0.7)
                } else {
                    Text("All").font(.caption.weight(.semibold))
                }
            }
            .frame(maxWidth: .infinity, minHeight: 42)
            .overlay(alignment: .topTrailing) {
                if let rule, !Self.overridesNothing(rule) {
                    Circle().fill(Color.accentColor).frame(width: 5, height: 5).padding(4)
                }
            }
            .modifier(RepeatChoiceBackground(isSelected: isSelected))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(number.map(levelTitle) ?? String(localized: "All levels"))
        .accessibilityValue(rule.map { Self.overridesNothing($0) ? Text(verbatim: "") : Text("Has its own settings") } ?? Text(verbatim: ""))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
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
    private func levelEditor(_ level: Int) -> some View {
        let rule = recipe.rule(level)
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(levelTitle(level)).font(.caption.weight(.semibold))
                Spacer(minLength: 4)
                HStack(spacing: 4) {
                    modeButton("Draw", .draw, level)
                    modeButton("Hide", .hidden, level)
                    // Nothing comes before the parent, so it cannot be skipped.
                    if level > 0 { modeButton("Skip", .skip, level) }
                }
                .help("Hide keeps this level's places, so later levels still grow on them. Skip leaves the level out.")
            }
            colorRow(level, rule)
            if level > 0 {
                HStack(spacing: 14) {
                    levelChoice("Combine", selection: Binding(
                        get: { rule.combine ?? .add }, set: { value in setRule(level) { $0.combine = value == .add ? nil : value } }
                    )) {
                        Text("Add").tag(RepeatCombine.add)
                        Text("Subtract").tag(RepeatCombine.subtract)
                        Text("Intersect").tag(RepeatCombine.intersect)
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
                }
                sliderGrid { placementSliders(level) }
            }
            if !Self.overridesNothing(rule) {
                Button("Use the Shared Settings") {
                    setRule(level) { $0 = RepeatLevelRule(mode: $0.mode) }
                }
                .controlSize(.small)
                .help("Forget what this level does differently from the others.")
            }
        }
    }

    private func modeButton(_ title: LocalizedStringKey, _ mode: RepeatLevelMode, _ level: Int) -> some View {
        choice(title, isSelected: recipe.rule(level).mode == mode) { setRule(level) { $0.mode = mode } }
    }

    private func choice(_ title: LocalizedStringKey, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.caption).lineLimit(1)
                .padding(.horizontal, 10)
                .frame(minHeight: Self.buttonHeight)
                .modifier(RepeatChoiceBackground(isSelected: isSelected))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    /// The level's color: from the scene, from a chosen place on the gradient, or set by hand.
    private func colorRow(_ level: Int, _ rule: RepeatLevelRule) -> some View {
        let count = Float(lastLevel + 1), place = rule.colour ?? (Float(level) + 0.5) / count
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 4) {
                Text("Color").font(.caption).padding(.trailing, 6)
                choice("From the scene", isSelected: rule.colour == nil && rule.ownColour == nil) {
                    setRule(level) { $0.colour = nil; $0.ownColour = nil }
                }
                choice("Gradient", isSelected: rule.colour != nil && rule.ownColour == nil) {
                    setRule(level) { $0.colour = place; $0.ownColour = nil }
                }
                choice("Its own", isSelected: rule.ownColour != nil) {
                    setRule(level) { $0.ownColour = $0.ownColour ?? gradient.evaluate(at: place) }
                }
                Spacer(minLength: 4)
                if let own = rule.ownColour {
                    PopoverColorPicker(title: String(localized: "\(levelTitle(level)) color"),
                                       color: Binding(get: { recipe.rule(level).ownColour ?? own },
                                                      set: { value in setRule(level) { $0.ownColour = value } }),
                                       swatchSize: CGSize(width: 44, height: 24))
                }
            }
            if rule.colour != nil, rule.ownColour == nil {
                slider(label: "Place on Gradient", range: RepeatLevelRule.colourRange,
                       get: { $0.rule(level).colour ?? place }, set: { r, value in r.updateRule(level) { $0.colour = value } },
                       format: Self.percent)
            }
        }
    }

    private func levelChoice<Value: Hashable, Options: View>(
        _ title: LocalizedStringKey, selection: Binding<Value>, @ViewBuilder options: () -> Options
    ) -> some View {
        HStack(spacing: 6) {
            Text(title).font(.caption)
            Picker(title, selection: selection, content: options)
                .pickerStyle(.menu)
                .labelsHidden()
                .controlSize(.small)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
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

    // MARK: - Sliders

    private static func percent(_ value: Float) -> String {
        "\(Int((value * 100).rounded()))%"
    }

    private static func degrees(_ value: Float) -> String {
        "\(Int(value.rounded()))°"
    }

    /// One value of the recipe, or of a level where one is chosen. A level that has none of its own shows the recipe's.
    private func slider(label: String, range: ClosedRange<Float>, step: Float? = nil, _ level: Int?,
                        _ shared: WritableKeyPath<PrimitiveRepeat, Float>, _ own: WritableKeyPath<RepeatLevelRule, Float?>,
                        format: @escaping (Float) -> String) -> some View {
        slider(label: label, range: range, step: step,
               get: { r in level.flatMap { r.rule($0)[keyPath: own] } ?? r[keyPath: shared] },
               set: { r, value in
                   // A gap this close to touching touches.
                   let value = shared == \.gap && abs(value) < 0.005 ? 0 : value
                   if let level { r.updateRule(level) { $0[keyPath: own] = value } } else { r[keyPath: shared] = value }
               }, format: format)
    }

    @ViewBuilder
    private func slider(label: String, range: ClosedRange<Float>, step: Float? = nil,
                        get: @escaping (PrimitiveRepeat) -> Float,
                        set: @escaping (inout PrimitiveRepeat, Float) -> Void,
                        format: @escaping (Float) -> String) -> some View {
        let value = Binding(get: { get(recipe) }, set: { value in cache.updatePrimitiveRepeat { set(&$0, value) } })
        #if os(iOS)
        // The name and the number are inside the slider here.
        EffectSliderRow(icon: "slider.horizontal.3", label: label, value: value, range: range, enabled: .constant(true),
                        onChanged: {}, showToggle: false, valueFormat: format, allowsRangeOverride: false, step: step)
        #else
        VStack(alignment: .leading, spacing: 0) {
            Text(label.localizedDisplay).font(.caption).accessibilityHidden(true)
            ParameterSlider(value: value, in: range, step: step, title: label, display: format(value.wrappedValue),
                            entry: .inferred(format: { format(Float($0)) }, range: Double(range.lowerBound)...Double(range.upperBound)),
                            allowsRangeOverride: false)
                .accessibilityLabel(Text(label.localizedDisplay))
                .accessibilityValue(format(value.wrappedValue))
        }
        .parameterSliderPreviewRegion()
        #endif
    }

    // MARK: - Pictures

    private static var buttonHeight: CGFloat {
        #if os(macOS)
        26
        #else
        36
        #endif
    }

    private var polytope: RepeatPolytope { level.flatMap { recipe.rule($0).polytope } ?? recipe.polytope }
    private var position: RepeatPosition { level.flatMap { recipe.rule($0).position } ?? recipe.position }
    private var sides: Int { level.flatMap { recipe.rule($0).sides } ?? recipe.sides }

    private func polytopeTile(_ kind: RepeatPolytope) -> some View {
        tile(kind.title, isSelected: !recipe.isKepler && polytope == kind,
             solids: [.init(polytope: kind, radius: 1)]) { r in
            if let level { r.updateRule(level) { $0.polytope = kind } } else { r.isKepler = false; r.polytope = kind }
        }
        // Kepler's solids are one for each level.
        .disabled(level != nil && recipe.isKepler)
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
            PolytopeThumbnail(solids: solids, sides: sides, position: position)
                .frame(height: 40)
                .frame(maxWidth: .infinity)
                .modifier(RepeatChoiceBackground(isSelected: isSelected))
        }
        .buttonStyle(.plain)
        .help(title)
        .accessibilityLabel(title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func positionButton(_ place: RepeatPosition) -> some View {
        let frames = recipe.isKepler
            ? PrimitiveRepeat.keplerSolids.map { PolytopeFrame($0, sides: 6) } : [PolytopeFrame(polytope, sides: sides)]
        let count = frames.reduce(0) { $0 + $1.directions(place).count }, isSelected = position == place
        return Button {
            cache.updatePrimitiveRepeat { r in
                if let level { r.updateRule(level) { $0.position = place } } else { r.position = place }
            }
        } label: {
            Text(place.title(count: count))
                .font(.caption)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .frame(maxWidth: .infinity, minHeight: Self.buttonHeight)
                .padding(.horizontal, 4)
                .modifier(RepeatChoiceBackground(isSelected: isSelected))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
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

struct RepeatChoiceBackground: ViewModifier {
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
