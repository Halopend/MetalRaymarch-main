import SwiftUI

struct MirrorAngleLesson: View {
    @State private var order = 3
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let angle = CoxeterDynkinDiagram.mirrorAngleRadians(order: order)
        let degrees = angle * 180 / .pi
        Text("Imagine two mirrors meeting at a corner. Their reflections repeat a single wedge all the way around. The wedge is called a **chamber**.", tableName: "Learning")
        Picker(selection: $order) {
            ForEach(2...8, id: \.self) { n in Text(verbatim: String(n)).tag(n) }
        } label: {
            Text("Divisions in a half-turn", tableName: "Learning")
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .controlSize(.small)
        .frame(maxWidth: .infinity)
        VStack(spacing: 8) {
            Text("\(order) wedges per half-turn", tableName: "Learning").font(.subheadline.weight(.medium))
            wheel(angle)
                .frame(height: 176)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text("\(order * 2) wedges. The first two mirrors enclose the highlighted wedge.", tableName: "Learning"))
            Text("π ÷ \(order) ≈ \(angle, format: .number.precision(.fractionLength(2))) rad · \(degrees, format: .number.precision(.fractionLength(0...1)))°", tableName: "Learning")
                .font(.headline.monospacedDigit())
        }
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity)
        .background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 12))
        Text("A half-turn is **180°**, or **π radians**. Divide it into \(order) equal parts to get the angle between the mirrors. A bigger number gives a narrower wedge.", tableName: "Learning")
        Text("Reflect across one mirror, then the other. Together the two flips make a **\(degrees * 2, format: .number.precision(.fractionLength(0...1)))° turn**. The \(order) turns and \(order) flipped copies form a *dihedral group*.", tableName: "Learning")
        if order == 3 {
            Text("These are the six moves of the equilateral triangle. Its two basic mirrors meet at 60°.", tableName: "Learning")
        }
    }

    private func wheel(_ angle: Double) -> some View {
        let primary = CoxeterAngle.p.color(in: scheme)
        let secondary = CoxeterAngle.q.color(in: scheme)
        return Canvas { ctx, size in
            let centre = CGPoint(x: size.width / 2, y: size.height / 2)
            let radius = min(size.width, size.height) / 2 - 3
            func point(_ a: Double, _ r: Double) -> CGPoint {
                CGPoint(x: centre.x + radius * r * cos(a), y: centre.y - radius * r * sin(a))
            }
            for i in 0..<(2 * order) {
                let start = Double(i) * angle
                let reflected = !i.isMultiple(of: 2)
                let tint = reflected ? secondary : primary
                var wedge = Path()
                wedge.move(to: centre)
                wedge.addArc(center: centre, radius: radius, startAngle: .radians(-start),
                             endAngle: .radians(-start - angle), clockwise: true)
                wedge.closeSubpath()
                ctx.fill(wedge, with: .color(tint.opacity(i == 0 ? 0.3 : 0.07)))
                ctx.stroke(wedge, with: .color(.secondary.opacity(0.45)), lineWidth: 0.8)
                // An asymmetric mark makes each reversal visible.
                func mark(_ fraction: Double, _ r: Double) -> CGPoint {
                    point(start + angle * (reflected ? 1 - fraction : fraction), r)
                }
                var shape = Path()
                shape.addLines([mark(0.28, 0.45), mark(0.28, 0.86), mark(0.72, 0.75)])
                shape.closeSubpath()
                ctx.fill(shape, with: .color(tint.opacity(i == 0 ? 1 : 0.65)))
            }
            var sides = Path()
            sides.addLines([point(0, 1), centre, point(angle, 1)])
            ctx.stroke(sides, with: .color(primary), lineWidth: 2.5)
        }
    }
}
