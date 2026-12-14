import SwiftUI

struct TilingLesson: View {
    @Binding var sample: SpaceWarpOpValue

    var body: some View {
        Text("Three mirrors can enclose a triangle. Repeated reflections place a copy across each edge. The angles decide **where the copies fit**.", tableName: "Learning")
        Text("Choose a pattern to compare three triangles. Each has a right angle and a 45° angle. Only the third angle changes.", tableName: "Learning")
        HStack(spacing: 5) {
            ForEach(3...5, id: \.self) { q in
                let selected = sample.p1 == 4 && sample.p2 == Float(q)
                let name = switch q {
                case 3: Text("Sphere", tableName: "Learning")
                case 4: Text("Plane", tableName: "Learning")
                default: Text("Disk", tableName: "Learning")
                }
                Button {
                    sample = warpOp(.coxeter, p1: 4, p2: Float(q))
                } label: {
                    VStack(spacing: 5) {
                        name.font(.caption.weight(.medium))
                        GeometryReader { proxy in
                            CoxeterFoldPreview(p: 4, q: q, side: proxy.size.width)
                        }
                        .aspectRatio(1, contentMode: .fit)
                        Text(verbatim: "{4,\(q)}").font(.subheadline.weight(.semibold))
                    }
                    .padding(6)
                    .background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.accentColor, lineWidth: selected ? 2 : 0))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        let reading = SchlafliReading(sample)
        let p = reading.p, q = reading.q
        let family = reading.solid?.group.familyName ?? reading.title
        let sum = 90 + 180 / Double(p) + 180 / Double(q)
        HStack {
            CoxeterFoldPreview(p: p, q: q, side: 92)
            VStack(alignment: .leading, spacing: 4) {
                Text("{\(p),\(q)} · \(family)", tableName: "Learning").font(.headline)
                Text("90° + \(180 / Double(p), format: .number.precision(.fractionLength(0...1)))° + \(180 / Double(q), format: .number.precision(.fractionLength(0...1)))°", tableName: "Learning")
                Text("\(sum, format: .number.precision(.fractionLength(0...1)))° in total", tableName: "Learning").fontWeight(.medium)
            }
            .font(.subheadline.monospacedDigit())
        }
        if p * q < 2 * (p + q) {
            Text("More than 180° gives a **spherical** triangle. The mirrors cut a sphere into a finite number of chambers. You see the front half here.", tableName: "Learning")
        } else if p * q == 2 * (p + q) {
            Text("Exactly 180° gives an ordinary triangle on a **flat plane**. You could keep reflecting it across a sheet of paper forever.", tableName: "Learning")
        } else {
            Text("Less than 180° gives a **hyperbolic** triangle. The disk shows an infinite plane. Equally sized chambers look smaller as they approach its rim.", tableName: "Learning")
        }
        Text("The coloured triangle is one chamber. The two shades show whether an even or odd number of reflections takes it to each copy.", tableName: "Learning")
            .font(.subheadline).foregroundStyle(.secondary)
    }
}
