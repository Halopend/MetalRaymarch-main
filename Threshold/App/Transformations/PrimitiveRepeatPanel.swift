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
    /// Color mapping to go back to when Color by Level is switched off.
    @State private var mappingBeforeLevels: ColorMappingMode?
    private let outline = PrimitiveRepeatOutlineSwitch.shared

    private static let tileColumns = Array(repeating: GridItem(.flexible(minimum: 60), spacing: 8), count: 3)

    private var recipe: PrimitiveRepeat { cache.primitiveRepeat ?? PrimitiveRepeat() }
    private var isOn: Bool { cache.primitiveRepeat?.isEnabled ?? false }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle(isOn: Binding(get: { isOn }, set: { on in cache.updatePrimitiveRepeat { $0.isEnabled = on } })) {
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
                editor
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
                let symbol = recipe.polytope.schlafli(sides: recipe.sides)
                Text(verbatim: "{\(symbol.p),\(symbol.q)}")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.tertiary)
                    .help("Schläfli symbol")
                    .accessibilityHidden(true)
            }
            LazyVGrid(columns: Self.tileColumns, spacing: 8) {
                ForEach(RepeatPolytope.allCases) { polytopeTile($0) }
            }
            if recipe.polytope == .polygon {
                slider(label: "Sides", icon: "hexagon", range: Float(PrimitiveRepeat.sidesRange.lowerBound)...Float(PrimitiveRepeat.sidesRange.upperBound),
                       step: 1, get: { Float($0.sides) }, set: { $0.sides = Int($1.rounded()) },
                       format: { Int($0.rounded()).formatted() })
            }
        }

        VStack(alignment: .leading, spacing: 6) {
            Text("At its").font(.caption.weight(.semibold))
            HStack(spacing: 8) {
                let frame = PolytopeFrame(recipe)
                ForEach(RepeatPosition.allCases) { position in
                    positionButton(position, count: frame.directions(position).count)
                }
            }
        }

        slider(label: "Size", icon: "arrow.up.left.and.arrow.down.right", range: PrimitiveRepeat.sizeRange,
               get: \.size, set: { $0.size = $1 }, format: Self.percent)
        slider(label: "Gap", icon: "arrow.left.and.right", range: PrimitiveRepeat.gapRange,
               get: \.gap, set: { $0.gap = abs($1) < 0.005 ? 0 : $1 },
               format: { abs($0) < 0.005 ? String(localized: "Touch") : Self.percent($0) })
        slider(label: "Levels", icon: "square.stack.3d.up", range: PrimitiveRepeat.levelsRange, step: 0.1,
               get: \.levels, set: { $0.levels = $1 },
               format: { $0.formatted(.number.precision(.fractionLength(1))) })

        DisclosureGroup(isExpanded: $showsMore) {
            VStack(alignment: .leading, spacing: 8) {
                slider(label: "Turn", icon: "arrow.clockwise", range: PrimitiveRepeat.turnRange, step: 1,
                       get: \.turn, set: { $0.turn = $1 }, format: Self.degrees)
                slider(label: "Tilt", icon: "angle", range: PrimitiveRepeat.tiltRange, step: 1,
                       get: \.tilt, set: { $0.tilt = $1 }, format: Self.degrees)
                slider(label: "Show From", icon: "eye", range: PrimitiveRepeat.levelsRange, step: 1,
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
        .help("Draw the polytope and the places copies go. This guide is not saved with the scene.")
        Toggle(isOn: colorByLevel) {
            Text("Color by Level").font(.caption)
        }
        .help("Color each round of copies differently. This sets the scene's color mapping to Iterations.")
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
        let selected = recipe.polytope == polytope
        return Button {
            cache.updatePrimitiveRepeat { $0.polytope = polytope }
        } label: {
            VStack(spacing: 2) {
                PolytopeThumbnail(polytope: polytope, sides: recipe.sides, position: recipe.position)
                    .frame(height: 62)
                Text(polytope.title)
                    .font(.caption2)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            .frame(maxWidth: .infinity)
            .padding(6)
            .modifier(RepeatChoiceBackground(isSelected: selected))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(polytope.title)
        .accessibilityAddTraits(selected ? .isSelected : [])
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

/// The polytope's wireframe, with a dot everywhere a copy will go.
struct PolytopeThumbnail: View {
    let polytope: RepeatPolytope
    let sides: Int
    let position: RepeatPosition

    var body: some View {
        Canvas { context, size in
            let frame = PolytopeFrame(polytope, sides: sides)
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
            let corners = frame.directions(.corners)
            for (a, b) in frame.edges(corners: corners) {
                let from = project(corners[a]), to = project(corners[b])
                var line = Path()
                line.move(to: from.point)
                line.addLine(to: to.point)
                context.stroke(line, with: .color(.secondary.opacity(from.depth + to.depth < -0.1 ? 0.35 : 1)), lineWidth: 1)
            }
            // A flat polygon's two faces are above and below its middle.
            let distance = frame.radius(position) > 0 ? frame.radius(position) : 0.45
            for direction in frame.directions(position) {
                let dot = project(direction * distance)
                let r: CGFloat = 2.8
                context.fill(Path(ellipseIn: CGRect(x: dot.point.x - r, y: dot.point.y - r, width: 2 * r, height: 2 * r)),
                             with: .color(.orange.opacity(dot.depth < -0.05 ? 0.55 : 1)))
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
