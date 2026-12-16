import SwiftUI

struct SimplexDiagram: View {
    let dimension: Int
    let generatorsOnly: Bool

    init(dimension: Int, generatorsOnly: Bool = false) {
        self.dimension = dimension
        self.generatorsOnly = generatorsOnly
    }

    var body: some View {
        VertexExchange(dimension: dimension, generatorsOnly: generatorsOnly)
            .id(dimension)
            .id(generatorsOnly)
    }
}

private struct VertexExchange: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var exchange: SimplexExchange
    private let letters = RegularSimplex.letters
    private let generatorsOnly: Bool

    init(dimension: Int, generatorsOnly: Bool) {
        _exchange = State(initialValue: SimplexExchange(dimension: dimension))
        self.generatorsOnly = generatorsOnly
    }

    private var instruction: Text {
        if exchange.dimension == 0 { return Text("A can only stay in place.", tableName: "Learning") }
        if let first = exchange.first {
            return Text("Swap \(letters[exchange.labels[first]]) with another letter.", tableName: "Learning")
        }
        guard let pair = exchange.exchanged else { return Text("Choose two letters to swap.", tableName: "Learning") }
        let a = letters[exchange.labels[pair.b]], b = letters[exchange.labels[pair.a]]
        let fixed = letters.prefix(exchange.labels.count).filter { $0 != a && $0 != b }
        if fixed.isEmpty { return Text("\(a) ↔ \(b) · Both ends swap.", tableName: "Learning") }
        if fixed.count == 1 { return Text("\(a) ↔ \(b) · \(fixed[0]) stays put.", tableName: "Learning") }
        return Text("\(a) ↔ \(b) · \(fixed.joined(separator: ", ")) stay put.", tableName: "Learning")
    }

    var body: some View {
        let dimension = exchange.dimension
        let tints = CoxeterAngle.allCases.map { $0.color(in: scheme) } + [Color.orange, .blue]
        VStack(spacing: DS.Spacing.xxs) {
            #if os(visionOS) && SPATIAL_PREVIEWS
            if dimension >= 3 {
                // The letter buttons keep their fixed positions for swaps.
                // The same coloured corners turn freely on the model.
                SpatialPlot.simplex(exchange, colors: tints, mirror: generatorsOnly)
                    .spatialRotation()
                    .frame(height: 186)
            }
            #endif
            GeometryReader { geometry in
                let points = exchange.points(in: geometry.size)
                Canvas { context, _ in
                    if dimension == 3 && !generatorsOnly {
                        // Two visible faces share the front edge from A to C
                        // in the starting arrangement.
                        for side in [1, 3] {
                            var face = Path()
                            face.addLines([points[0], points[side], points[2]])
                            face.closeSubpath()
                            context.fill(face, with: .color(tints[0].opacity(side == 1 ? 0.16 : 0.05)))
                        }
                    }
                    let edgeTint = generatorsOnly ? tints[1] : tints[0]
                    for a in points.indices {
                        for b in points.indices where b > a {
                            let back = dimension == 3 && a == 1 && b == 3
                            let swapped = exchange.exchanged.map { min($0.a, $0.b) == a && max($0.a, $0.b) == b } ?? false
                            var edge = Path()
                            edge.addLines([points[a], points[b]])
                            context.stroke(edge, with: .color(swapped ? edgeTint : .primary.opacity(back ? 0.3 : 0.54)),
                                           style: StrokeStyle(lineWidth: swapped ? 3 : 1.6, dash: back ? [4, 3] : []))
                        }
                    }
                    if generatorsOnly, dimension <= 3 {
                        let section = exchange.mirrorSection(in: points)
                        if let midpoint = section.first {
                            var mirror = Path()
                            mirror.addLines(section)
                            if dimension == 3 {
                                mirror.closeSubpath()
                                context.fill(mirror, with: .color(tints[0].opacity(0.24)))
                            }
                            context.stroke(mirror, with: .color(tints[0]), style: StrokeStyle(lineWidth: 2, dash: [5, 3]))
                            let dot = CGRect(x: midpoint.x - 4, y: midpoint.y - 4, width: 8, height: 8)
                            context.fill(Path(ellipseIn: dot), with: .color(tints[0]))
                        }
                    }
                }
                .accessibilityHidden(true)
                ForEach(points.indices, id: \.self) { slot in
                    let vertex = exchange.labels[slot]
                    let selected = exchange.first == slot
                    let badge = Text(verbatim: letters[vertex])
                        .font(.headline.weight(.bold))
                        .contentTransition(.opacity)
                        .frame(width: 30, height: 30)
                        .background(.regularMaterial, in: Circle())
                        .background(tints[vertex], in: Circle())
                        .overlay(Circle().strokeBorder(tints[vertex], lineWidth: 2))
                        .overlay {
                            if selected {
                                Circle().stroke(tints[vertex], lineWidth: 2).padding(-4)
                            }
                        }
                    if dimension == 0 || generatorsOnly {
                        badge.position(points[slot]).accessibilityHidden(true)
                    } else {
                        Button {
                            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.25)) {
                                exchange.choose(slot)
                            }
                        } label: {
                            badge.frame(width: 44, height: 44).contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Text("Vertex \(letters[vertex])", tableName: "Learning"))
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .position(points[slot])
                    }
                }
            }
            .frame(height: dimension < 2 ? 66 : (generatorsOnly ? 144 : 166))
            if dimension == 4 {
                Text("5-cell projected from 4D", tableName: "Learning").font(.caption2).foregroundStyle(.secondary)
            }
            if generatorsOnly && dimension > 0 {
                HStack(spacing: DS.Spacing.xxs) {
                    ForEach(exchange.generators, id: \.self) { index in
                        mirrorButton(index, tint: tints[0])
                    }
                }
                .environment(\.layoutDirection, .leftToRight)
            }
            HStack(spacing: DS.Spacing.xxs) {
                if generatorsOnly && dimension > 0 {
                    let order = exchange.labels.map { letters[$0] }
                    Text("Order  **\(order.joined(separator: "  "))**", tableName: "Learning")
                        .font(.subheadline)
                        .contentTransition(.opacity)
                        .accessibilityLabel(Text("Vertex order, \(order.joined(separator: ", "))", tableName: "Learning"))
                } else {
                    instruction.font(.caption.weight(.medium))
                }
                if dimension > 0 { resetButton }
            }
        }
        .multilineTextAlignment(.center)
    }

    private func mirrorButton(_ index: Int, tint: Color) -> some View {
        let (a, b) = exchange.generatorLabels(index)
        let active = exchange.exchanged?.a == index
        let outline = RoundedRectangle(cornerRadius: DS.Radius.inset)
        let number = ["₁", "₂", "₃", "₄"][index]
        return Button {
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.25)) {
                exchange.reflect(index)
            }
        } label: {
            VStack(spacing: 2) {
                Text(verbatim: "M\(number)").font(.subheadline.bold())
                Text(verbatim: "\(letters[a])↔\(letters[b])")
                    .font(.caption.weight(.medium))
                    .contentTransition(.opacity)
            }
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .frame(minWidth: 0, maxWidth: .infinity, minHeight: 44)
            .background(active ? tint.opacity(0.14) : .primary.opacity(0.055), in: outline)
            .overlay(outline.strokeBorder(tint, lineWidth: active ? 1.5 : 0))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("Mirror \(index + 1), swap \(letters[a]) and \(letters[b])", tableName: "Learning"))
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private var resetButton: some View {
        Button {
            exchange = SimplexExchange(dimension: exchange.dimension)
        } label: {
            Image(systemName: "arrow.counterclockwise")
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("Reset vertex labels", tableName: "Learning"))
        .help(Text("Reset vertex labels", tableName: "Learning"))
        .disabled(exchange.isAtStart)
    }
}
