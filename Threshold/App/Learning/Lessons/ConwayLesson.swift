import SwiftUI

struct ConwayLesson: View {
    @State private var circle = ConwayCircle(ConwayCircle.initial)!
    @State private var focus = 3
    @State private var showCircle = true
    @State private var showIncircle = false
    private let colors: [Color] = [.cyan, .orange, .mint]
    private let names = ["A", "B", "C"]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Drag A, B or C. The six outer dots stay on one circle even as the triangle changes shape.", tableName: "Learning")
            diagram
                .frame(maxWidth: 440)
                .frame(maxWidth: .infinity)
            Picker(selection: $focus) {
                ForEach(0..<3, id: \.self) { index in
                    Text(verbatim: names[index]).tag(index)
                }
                Text("All", tableName: "Learning").tag(3)
            } label: {
                Text("Highlight extensions", tableName: "Learning")
            }
            .pickerStyle(.segmented)
            if focus < 3 {
                let opposite = names[(focus + 1) % 3] + names[(focus + 2) % 3]
                let length = circle.lengths[focus].formatted(.number.precision(.fractionLength(1)))
                Text("Extend both sides past \(names[focus]) by the length of \(opposite), currently \(length) units.", tableName: "Learning")
            } else {
                Text("Choose a corner to see how each extension matches the side opposite that corner.", tableName: "Learning")
            }
            Toggle(isOn: $showCircle) { Text("Conway’s circle", tableName: "Learning") }
            Toggle(isOn: $showIncircle) { Text("Incircle", tableName: "Learning") }
            HStack {
                Button { circle = ConwayCircle(ConwayCircle.regular)! } label: {
                    Text("Equilateral", tableName: "Learning")
                }
                Button {
                    circle = ConwayCircle(ConwayCircle.initial)!
                    showCircle = true
                    showIncircle = false
                    focus = 3
                } label: { Text("Reset", tableName: "Learning") }
            }.buttonStyle(.bordered)
            Text("The two circles share a center. Follow a side from the point where it touches the incircle to either outer dot. That distance is half the triangle’s perimeter. The incircle radius meets the side at a right angle, so all six dots are equally far from the center.", tableName: "Learning")
        }
    }

    private var diagram: some View {
        GeometryReader { proxy in
            let scale = proxy.size.width / 320
            ZStack(alignment: .topLeading) {
                Canvas { context, _ in
                    context.scaleBy(x: scale, y: scale)
                    func point(_ p: ConwayCircle.Point) -> CGPoint { CGPoint(x: p.x, y: p.y) }
                    func disk(_ p: ConwayCircle.Point, _ r: Double) -> Path {
                        Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: 2*r, height: 2*r))
                    }
                    if showCircle {
                        context.stroke(disk(circle.center, circle.radius), with: .color(.white.opacity(0.7)), lineWidth: 1.5)
                    }
                    if showIncircle {
                        context.stroke(disk(circle.center, circle.inradius), with: .color(.yellow), lineWidth: 2)
                    }
                    context.fill(disk(circle.center, 3), with: .color(.white))
                    for i in 0..<3 {
                        let active = focus == 3 || focus == i
                        let color = colors[i].opacity(active ? 1 : 0.23)
                        var side = Path()
                        side.move(to: point(circle.vertices[(i + 1) % 3]))
                        side.addLine(to: point(circle.vertices[(i + 2) % 3]))
                        context.stroke(side, with: .color(color), lineWidth: 3)
                        for end in circle.endpoints(at: i) {
                            var extensionLine = Path()
                            extensionLine.move(to: point(circle.vertices[i]))
                            extensionLine.addLine(to: point(end))
                            context.stroke(extensionLine, with: .color(color), style: StrokeStyle(lineWidth: 2, dash: [4, 3]))
                            context.fill(disk(end, 5), with: .color(color))
                        }
                    }
                }
                ForEach(0..<3, id: \.self) { i in
                    let p = circle.vertices[i]
                    Text(verbatim: names[i])
                        .font(.system(size: 14, weight: .bold)).foregroundStyle(.black)
                        .frame(width: 26, height: 26).background(colors[i], in: Circle())
                        .frame(width: 44, height: 44).contentShape(Circle())
                        .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("Conway"))
                            .onChanged { drag in
                                move(i, to: .init(drag.location.x / scale, drag.location.y / scale))
                            })
                        .accessibilityAdjustableAction { direction in
                            move(i, to: p + .init(0, direction == .increment ? -3 : 3))
                        }
                        .position(x: p.x * scale, y: p.y * scale)
                }
            }
            .coordinateSpace(name: "Conway")
            .background(Color(red: 0.04, green: 0.09, blue: 0.16), in: RoundedRectangle(cornerRadius: 12))
        }
        .aspectRatio(1, contentMode: .fit)
    }

    private func move(_ index: Int, to point: ConwayCircle.Point) {
        var vertices = circle.vertices
        vertices[index] = point
        if let updated = ConwayCircle(vertices) { circle = updated }
    }
}
