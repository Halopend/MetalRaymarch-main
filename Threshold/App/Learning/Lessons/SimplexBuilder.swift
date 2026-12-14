import SwiftUI

struct SimplexBuilder: View {
    let select: (RegularSimplex) -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Text("A **simplex** is the simplest shape that fills out a dimension. Start with a point. Add a corner in a new direction, join it to every old corner and fill in the space between them.", tableName: "Learning")
        Text("Choose a shape to try its symmetries.", tableName: "Learning").font(.subheadline.weight(.medium))
        VStack(spacing: 0) {
            ForEach(RegularSimplex.allCases, id: \.self) { item in
                Button { select(item) } label: {
                    HStack(spacing: 10) {
                        sketch(item)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(item.rawValue)D · \(item.name)", tableName: "Learning").font(.subheadline.weight(.semibold))
                            counts(item)
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                        Text(item.reflectionGroup ?? item.permutationGroup)
                            .font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                        Image(systemName: "chevron.forward").font(.caption).foregroundStyle(.secondary)
                    }
                    .padding(8)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if item != .fiveCell { Divider().padding(.leading, 62) }
            }
        }
        .background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 12))
        Text("Each step adds **one vertex**. A triangle needs three corners in a plane. Lift a fourth point out of that plane to make a tetrahedron. The 5-cell needs a fourth dimension, so its drawing is a projection.", tableName: "Learning")
        Text("The examples are **regular** simplices. All their edges have the same length, even when they look different in the drawing.", tableName: "Learning")
    }

    private func counts(_ item: RegularSimplex) -> Text {
        switch item {
        case .point: Text("1 vertex", tableName: "Learning")
        case .segment: Text("2 vertices · 1 edge", tableName: "Learning")
        default: Text("\(item.vertices) vertices · \(item.edges) edges", tableName: "Learning")
        }
    }

    private func sketch(_ item: RegularSimplex) -> some View {
        let tint = CoxeterAngle.p.color(in: scheme)
        return Canvas { ctx, size in
            let points = SimplexExchange(dimension: item.rawValue).points(in: size, margin: 4)
            for (index, point) in points.enumerated() {
                for other in points.prefix(index) {
                    var line = Path()
                    line.addLines([other, point])
                    ctx.stroke(line, with: .color(.primary.opacity(0.62)), lineWidth: 1)
                }
            }
            for p in points {
                ctx.fill(Path(ellipseIn: CGRect(x: p.x - 3, y: p.y - 3, width: 6, height: 6)), with: .color(tint))
            }
        }
        .frame(width: 44, height: 40)
        .accessibilityHidden(true)
    }
}
