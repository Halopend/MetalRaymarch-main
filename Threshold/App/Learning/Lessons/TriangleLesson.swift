import SwiftUI

struct TriangleLesson: View {
    @State private var motion = TriangleMotion.flipA
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Text("A **symmetry** is a move that makes a shape fit its original outline exactly. Follow the letters to see which corners move.", tableName: "Learning")
        VStack(spacing: 10) {
            HStack(spacing: 5) {
                triangle(String(localized: "Original", table: "Learning"), labels: [0, 1, 2], mirror: motion.fixedSlot)
                Image(systemName: "arrow.right").foregroundStyle(.secondary).accessibilityHidden(true)
                triangle(String(localized: "After", table: "Learning"), labels: motion.labels, mirror: nil)
            }
            ForEach(0..<2, id: \.self) { row in
                HStack(spacing: 6) {
                    ForEach(TriangleMotion.allCases.dropFirst(row * 3).prefix(3), id: \.self) { move in
                        let active = motion == move
                        Button {
                            motion = move
                        } label: {
                            Text(move.title)
                                .font(.subheadline.weight(.medium))
                                .frame(maxWidth: .infinity, minHeight: 42)
                                .background(active ? Color.accentColor.opacity(0.17) : .primary.opacity(0.05),
                                            in: RoundedRectangle(cornerRadius: 8))
                                .overlay(RoundedRectangle(cornerRadius: 8)
                                    .strokeBorder(Color.accentColor, lineWidth: active ? 1.5 : 0))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(move.explanation)
                        .accessibilityAddTraits(active ? .isSelected : [])
                    }
                }
            }
            Text(motion.explanation).font(.subheadline.weight(.medium))
                .multilineTextAlignment(.center)
        }
        Text("An equilateral triangle has **six symmetries**. The first row keeps the corners in clockwise order. The three flips reverse that order.", tableName: "Learning")
        Text("All six together form a **group**. Combine any two moves and you get another move in the set. Each has an undo, and staying still counts too.", tableName: "Learning")
    }

    private func triangle(_ title: String, labels: [Int], mirror: Int?) -> some View {
        let colors = CoxeterAngle.allCases.map { $0.color(in: scheme) }
        return VStack(spacing: 0) {
            Text(title).font(.caption.weight(.medium)).foregroundStyle(.secondary)
            Canvas { ctx, size in
                let points = SimplexExchange(dimension: 2).points(in: size, margin: 20)
                var outline = Path()
                outline.addLines(points)
                outline.closeSubpath()
                ctx.fill(outline, with: .color(colors[0].opacity(0.08)))
                ctx.stroke(outline, with: .color(.primary.opacity(0.65)), lineWidth: 1.8)
                if let mirror {
                    let vertex = points[mirror]
                    let a = points[(mirror + 1) % 3], b = points[(mirror + 2) % 3]
                    let dx = (a.x + b.x) / 2 - vertex.x, dy = (a.y + b.y) / 2 - vertex.y
                    var axis = Path()
                    axis.move(to: vertex)
                    axis.addLine(to: CGPoint(x: vertex.x + 1.25 * dx, y: vertex.y + 1.25 * dy))
                    ctx.stroke(axis, with: .color(colors[mirror]), style: StrokeStyle(lineWidth: 2, dash: [4, 3]))
                }
                for (slot, vertex) in labels.enumerated() {
                    let p = points[slot]
                    let dot = Path(ellipseIn: CGRect(x: p.x - 12, y: p.y - 12, width: 24, height: 24))
                    ctx.fill(dot, with: .color(colors[vertex]))
                    let letter = Text(TriangleMotion.letters[vertex]).font(.system(size: 13, weight: .bold))
                        .foregroundColor(scheme == .dark ? .black : .white)
                    ctx.draw(letter, at: p)
                }
            }
            .aspectRatio(1, contentMode: .fit)
            .frame(maxHeight: 142)
        }
        .frame(minWidth: 0, maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("\(title), clockwise from the top, \(labels.map { TriangleMotion.letters[$0] }.joined(separator: ", "))", tableName: "Learning"))
    }
}


private extension TriangleMotion {
    var explanation: String {
        if let fixedSlot {
            return String(localized: "The dashed mirror passes through \(Self.letters[fixedSlot]). The other two corners trade places.", table: "Learning")
        }
        if self == .identity {
            return String(localized: "Staying still also counts. This symmetry is called the identity.", table: "Learning")
        }
        return String(localized: "Turn clockwise by \(title). \(Self.letters[labels[0]]) now sits at the top and the outline still fits.", table: "Learning")
    }
}
