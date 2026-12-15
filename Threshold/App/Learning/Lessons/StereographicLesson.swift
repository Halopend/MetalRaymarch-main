import SwiftUI
import simd

struct StereographicLesson: View {
    @State private var rotation = DiagramRotation(horizontal: 48, vertical: 22)
    @State private var degrees = 45.0
    @State private var phase = 60.0

    private var angle: Double { degrees * .pi / 180 }

    var body: some View {
        let q = StereographicProjection.fiber(angle: angle, longitude: 0, phase: phase * .pi / 180)
        VStack(alignment: .leading, spacing: 12) {
            Text("A unit quaternion q = w + xi + yj + zk is a point on S³, the unit sphere in four dimensions. Stereographic projection lets us see it in three dimensions.", tableName: "Learning")
            Text(verbatim: "P(q) = (x, y, z) / (1 − w)").font(.headline.monospaced())
            diagram
            Text("Drag to orbit the linked circles. Change the phase to follow the white point around the gold circle.", tableName: "Learning")
            Text("Phase \(Int(phase))°", tableName: "Learning").font(.headline)
            Slider(value: $phase, in: 0...360, step: 1) { Text("Phase", tableName: "Learning") }
                .accessibilityValue(Text("\(Int(phase))°", tableName: "Learning"))
            if let point = StereographicProjection.project(q) {
                VStack(alignment: .leading) {
                    Text(verbatim: "q = " + coordinates([q.real, q.imag.x, q.imag.y, q.imag.z]))
                    Text(verbatim: "P = " + coordinates([point.x, point.y, point.z]))
                }.font(.callout.monospaced())
            }
            Text("Seed angle \(Int(degrees))°", tableName: "Learning").font(.headline)
            Slider(value: $degrees, in: 20...75, step: 1) { Text("Seed angle", tableName: "Learning") }
                .accessibilityValue(Text("\(Int(degrees))°", tableName: "Learning"))
            Text("Each circle starts at a different unit quaternion. Multiplying it on the right by cos(t) + i sin(t) traces a great circle on S³ as the phase t turns. These circles are called Hopf fibers. Each pair links once in 3D.", tableName: "Learning")
            Text("Set the phase to 0° and lower the seed angle. The starting points approach the projection pole +1. As w approaches 1, the projected circles grow. The view zooms out to keep them in frame. The pole itself has no finite projection.", tableName: "Learning")
        }
    }

    private func coordinates(_ values: [Double]) -> String {
        "(" + values.map { (abs($0) < 0.005 ? 0 : $0).formatted(.number.precision(.fractionLength(2))) }
            .joined(separator: ", ") + ")"
    }

    private struct Segment {
        let start, end: CGPoint
        let depth: Double
        let gold: Bool
    }

    private var diagram: some View {
        Canvas { context, size in
            let extent = 1.1 / tan(angle / 2)
            let camera = GuideProjection(size: size, extent: extent, yaw: rotation.yaw, tilt: rotation.tilt)
            var segments = [Segment]()
            for index in 0..<14 {
                var previous: SIMD3<Double>?
                for step in 0...128 {
                    let q = StereographicProjection.fiber(angle: angle, longitude: Double(index) * .pi / 7,
                                                          phase: Double(step) * .pi / 64)
                    let point = StereographicProjection.project(q)
                    if let a = previous, let b = point {
                        segments.append(Segment(start: camera.pt(a), end: camera.pt(b),
                                                depth: camera.view((a + b) / 2).z / extent, gold: index == 0))
                    }
                    previous = point
                }
            }
            for segment in segments.sorted(by: { $0.depth < $1.depth }) {
                var path = Path()
                path.move(to: segment.start)
                path.addLine(to: segment.end)
                let color = segment.gold ? Color.yellow : Color.cyan
                let light = 0.68 + 0.32 * segment.depth
                context.stroke(path, with: .color(color.mix(with: .black, by: 1 - light)),
                               style: StrokeStyle(lineWidth: segment.gold ? 4 : 2, lineCap: .round))
            }
            let q = StereographicProjection.fiber(angle: angle, longitude: 0, phase: phase * .pi / 180)
            if let point = StereographicProjection.project(q) {
                let center = camera.pt(point)
                let dot = Path(ellipseIn: CGRect(x: center.x - 6, y: center.y - 6, width: 12, height: 12))
                context.stroke(dot, with: .color(.black), lineWidth: 3)
                context.fill(dot, with: .color(.white))
            }
        }
        .frame(height: 290)
        .background(Color(red: 0.03, green: 0.06, blue: 0.12), in: RoundedRectangle(cornerRadius: 12))
        .modifier(RotateByDragging { rotation = rotation.dragged(by: $0) })
        .accessibilityLabel(Text("Fourteen linked Hopf circles projected from S³ into 3D", tableName: "Learning"))
    }
}
