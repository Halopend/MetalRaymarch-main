import SwiftUI

struct LipschitzLesson: View {
    @State private var scale = 2.0

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Imagine a wall one unit ahead. Double the scale of the coordinates and the distance field reads two units at your feet. Walking that far would take you through the wall.", tableName: "Learning")
            Text("Coordinate scale ×\(scale.formatted(.number.precision(.fractionLength(2))))", tableName: "Learning")
                .font(.headline).monospacedDigit()
            Slider(value: $scale, in: 1...3, step: 0.25) {
                Text("Coordinate scale", tableName: "Learning")
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("Raw distance · \(scale.formatted())", tableName: "Learning")
                GeometryReader { geo in
                    let unit = geo.size.width / 3.2
                    ZStack(alignment: .topLeading) {
                        Rectangle().fill(.orange.opacity(0.09))
                            .padding(.leading, unit)
                        Capsule().fill(.orange).frame(width: unit * scale, height: 8).offset(y: 16)
                        Capsule().fill(Color.accentColor).frame(width: unit, height: 8).offset(y: 66)
                        Rectangle().frame(width: 2).offset(x: unit - 1)
                        Text("Wall", tableName: "Learning").font(.caption.bold())
                            .offset(x: unit + 6, y: 36)
                    }
                }
                .frame(height: 90)
                Text("Corrected step · \(scale.formatted()) ÷ \(scale.formatted()) = 1", tableName: "Learning")
            }
            .font(.subheadline.monospacedDigit())
            .padding(12)
            .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 12))
            Text("A Lipschitz bound L tells us how fast a field can change. Over one unit of travel, its value can change by at most L. Here the field changes at exactly that rate.", tableName: "Learning")
            Text(verbatim: "|f(a) − f(b)| ≤ L × |a − b|").font(.body.monospaced())
            Text("The surface is where f reaches zero. If the reading is positive and the bound holds along the ray, the first possible hit is at least f ÷ L away. Try moving the scale back to 1 and watch the two steps line up.", tableName: "Learning")
        }
    }
}

struct MarchingLesson: View {
    @State private var steps = 2

    // Horizontal ray at y = 0, circle centred at (4, 1), radius 1.25.
    private func distance(_ x: Double) -> Double { hypot(4 - x, 1) - 1.25 }

    private var samples: [Double] {
        var x = 0.0
        return (0...steps).map { _ in
            defer { x += distance(x) }
            return x
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Follow one pixel’s ray from left to right. Each ring reaches the nearest point on the solid disk. Its interior is empty, so the ray can advance by the radius.", tableName: "Learning")
            Canvas { context, size in
                let unit = min(size.width / 9, size.height / 6)
                context.translateBy(x: size.width / 2 - unit * 1.25, y: size.height / 2)
                func circle(_ x: Double, _ y: Double, _ radius: Double) -> Path {
                    Path(ellipseIn: CGRect(x: (x - radius) * unit, y: (y - radius) * unit,
                                           width: radius * unit * 2, height: radius * unit * 2))
                }
                context.fill(circle(4, 1, 1.25), with: .color(.orange.opacity(0.5)))
                context.stroke(circle(4, 1, 1.25), with: .color(.orange), lineWidth: 2)
                let points = samples
                for (index, x) in points.enumerated() {
                    let current = index == steps
                    context.stroke(circle(x, 0, distance(x)), with: .color(.accentColor.opacity(current ? 1 : 0.35)),
                                   lineWidth: current ? 2 : 1)
                    context.fill(circle(x, 0, 3 / unit), with: .color(.primary))
                }
                var ray = Path()
                ray.move(to: .zero)
                ray.addLine(to: CGPoint(x: points[steps] * unit, y: 0))
                context.stroke(ray, with: .color(.primary), lineWidth: 2)
            }
            .aspectRatio(1.5, contentMode: .fit)
            .accessibilityHidden(true)
            Stepper(value: $steps, in: 0...6) {
                Text("Steps taken · \(steps)", tableName: "Learning")
            }
            Text("Distance left to the nearest surface · \(distance(samples[steps]).formatted(.number.precision(.fractionLength(4))))", tableName: "Learning")
                .font(.subheadline.monospacedDigit())
            Text("The nearest point lies below the ray at first. That’s why the first step falls short. As the rings shrink, the ray approaches the edge. Renderers usually count a hit once the gap falls below a small tolerance.", tableName: "Learning")
        }
    }
}

struct NormalLightLesson: View {
    @State private var angle = 45.0

    var body: some View {
        let radians = angle * .pi / 180
        let diffuse = max(0, cos(radians))
        VStack(alignment: .leading, spacing: 12) {
            Text("The normal N points straight out of the surface. Move the light direction L away from it and watch the patch dim. At 90° the light skims the surface.", tableName: "Learning")
            Canvas { context, size in
                let radius = min(size.width * 0.42, size.height * 0.42)
                context.translateBy(x: size.width / 2, y: size.height / 2)
                let patch = Path(CGRect(x: -size.width / 2, y: 0, width: size.width, height: size.height / 2))
                context.fill(patch, with: .color(Color(white: 0.12 + diffuse * 0.83)))
                context.stroke(patch, with: .color(.secondary))
                func vector(_ x: Double, _ y: Double, _ name: String, _ color: Color) {
                    let end = CGPoint(x: x * radius, y: y * radius)
                    var line = Path()
                    line.move(to: .zero)
                    line.addLine(to: end)
                    context.stroke(line, with: .color(color), lineWidth: 3)
                    context.fill(Path(ellipseIn: CGRect(x: end.x - 4, y: end.y - 4, width: 8, height: 8)), with: .color(color))
                    context.draw(Text(verbatim: name).bold().foregroundColor(color),
                                 at: CGPoint(x: end.x + (x == 0 ? -14 : 14), y: end.y))
                }
                vector(0, -1, "N", .blue)
                vector(sin(radians), -cos(radians), "L", .orange)
            }
            .frame(height: 200)
            .accessibilityHidden(true)
            Text("Angle · \(Int(angle))°", tableName: "Learning").font(.headline)
            Slider(value: $angle, in: 0...180, step: 1) {
                Text("Light angle", tableName: "Learning")
            }
            Text(verbatim: "max(0, N · L) = " + diffuse.formatted(.number.precision(.fractionLength(2))))
                .font(.body.monospaced())
            Text("For unit vectors, the dot product is the cosine of their angle. At 60° this patch receives half the direct light. Beyond 90° the light is behind the surface, so we clamp negative values to zero.", tableName: "Learning")
        }
    }
}
