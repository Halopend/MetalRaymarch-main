import SwiftUI
import simd

struct MengerLesson: View {
    @State private var plane = MengerSection.Plane.diagonal
    @State private var level = 3
    @State private var offsetStep = 0.0
    @State private var sideBySide = false

    var body: some View {
        let offset = Int(offsetStep.rounded()) * 5
        let section = MengerSection(level: level, plane: plane, offset: offset)
        let layout = sideBySide ? AnyLayout(HStackLayout(spacing: 12)) : AnyLayout(VStackLayout(spacing: 12))
        VStack(alignment: .leading, spacing: 12) {
            Text("A diagonal cut through the center of a Menger sponge reveals six-pointed stars. Drag the model to see the tunnels that make them.", tableName: "Learning")
            Picker(selection: $plane) {
                Text("Diagonal", tableName: "Learning").tag(MengerSection.Plane.diagonal)
                Text("Horizontal", tableName: "Learning").tag(MengerSection.Plane.horizontal)
            } label: {
                Text("Cutting plane", tableName: "Learning")
            }
            .pickerStyle(.segmented)
            layout {
                VStack {
                    MengerCutaway(section: section)
                        .aspectRatio(1, contentMode: .fit)
                    Text("3D cutaway", tableName: "Learning")
                }
                VStack {
                    cutFace(section)
                        .aspectRatio(1, contentMode: .fit)
                    Text("Cut face, straight on", tableName: "Learning")
                        .foregroundStyle(.cyan)
                }
            }
            .font(.caption.weight(.medium))
            .padding(12)
            .frame(maxWidth: .infinity)
            .background(Color(red: 0.04, green: 0.09, blue: 0.16), in: RoundedRectangle(cornerRadius: 12))
            .environment(\.colorScheme, .dark)
            .onGeometryChange(for: Bool.self) { $0.size.width >= 440 } action: { sideBySide = $0 }
            HStack {
                Text("Offset from center · \(offset)%", tableName: "Learning").monospacedDigit()
                Spacer()
                Button { offsetStep = 0 } label: { Text("Center", tableName: "Learning") }
                    .disabled(offset == 0)
            }
            Slider(value: $offsetStep, in: -18...18, step: 1) {
                Text("Offset from center", tableName: "Learning")
            }
            .labelsHidden()
            .accessibilityValue(Text("\(offset)%", tableName: "Learning"))
            Stepper(value: $level, in: 1...3) {
                Text("Recursion level · \(level)", tableName: "Learning")
            }
            Text("\(section.cubeCount) cubes before cutting", tableName: "Learning")
                .font(.headline.monospacedDigit())
            Text("Divide a cube into 27 smaller cubes. Remove the center cube and the center of each face. Each of the 20 cubes left is one third as wide. Repeat the same rule inside every remaining cube.", tableName: "Learning")
        }
    }

    /// An orthographic view looking directly down the section normal.
    private func cutFace(_ section: MengerSection) -> some View {
        Canvas { context, size in
            let right = section.plane.right, up = simd_cross(section.plane.normal, right)
            let scale = min(size.width, size.height) * (section.plane == .diagonal ? 0.55 : 0.76)
            context.translateBy(x: size.width / 2, y: size.height / 2)
            var path = Path()
            for face in section.faces where face.isCut {
                path.addLines(face.vertices.map { p in
                    CGPoint(x: CGFloat(simd_dot(p, right)) * scale, y: -CGFloat(simd_dot(p, up)) * scale)
                })
                path.closeSubpath()
            }
            context.fill(path, with: .color(.cyan))
        }
        .accessibilityLabel(Text("Cross-section", tableName: "Learning"))
        .accessibilityValue(Text("\(section.faces.lazy.filter(\.isCut).count) cubes meet the plane", tableName: "Learning"))
    }
}

/// Keep orbit changes local so turning the model never re-clips the mesh.
private struct MengerCutaway: View {
    @State private var rotation = DiagramRotation()
    #if os(visionOS) && SPATIAL_PREVIEWS
    let layers: [SpatialPlot.Lines]

    init(section: MengerSection) {
        var layers = [SpatialPlot.Lines(color: .lightGray), SpatialPlot.Lines(color: .systemCyan)]
        for face in section.faces {
            let points = face.vertices
            for i in 2..<points.count {
                layers[face.isCut ? 1 : 0].triangle(points[0], points[i - 1], points[i])
            }
        }
        self.layers = layers
    }
    #else
    let section: MengerSection
    #endif

    var body: some View {
        let yaw = Float(rotation.yaw) + 0.35, tilt = Float(rotation.tilt) + 0.55
        ZStack {
            #if os(visionOS) && SPATIAL_PREVIEWS
            Color.clear
            SpatialPlot(layers: layers, yaw: yaw, tilt: tilt)
            #else
            Canvas { context, size in
                let pose = simd_quatf(angle: tilt, axis: [1, 0, 0]) * simd_quatf(angle: yaw, axis: [0, 1, 0])
                let eye = pose.inverse.act([0, 0, 1])
                let scale = min(size.width, size.height) * 0.46
                // A ray crosses cells in order of increasing center depth.
                // Only the front-facing walls of each convex cell are visible.
                let faces = section.faces.filter { simd_dot($0.normal, eye) > 0 }.sorted {
                    simd_dot($0.center, eye) < simd_dot($1.center, eye)
                }
                context.withCGContext { cg in
                    cg.translateBy(x: size.width / 2, y: size.height / 2)
                    cg.setShouldAntialias(false)  // Avoid seams between adjacent cells.
                    let cyan = CGColor(red: 0.24, green: 0.85, blue: 1, alpha: 1)
                    let walls = [0.35, 0.69, 0.52].map { CGColor(gray: $0, alpha: 1) }
                    for face in faces {
                        let axis = face.normal.x != 0 ? 0 : face.normal.y != 0 ? 1 : 2
                        cg.setFillColor(face.isCut ? cyan : walls[axis])
                        cg.beginPath()
                        for (i, vertex) in face.vertices.enumerated() {
                            let v = pose.act(vertex)
                            let p = CGPoint(x: CGFloat(v.x) * scale, y: -CGFloat(v.y) * scale)
                            if i == 0 { cg.move(to: p) } else { cg.addLine(to: p) }
                        }
                        cg.fillPath()
                    }
                }
            }
            #endif
        }
        .modifier(RotateByDragging { rotation = rotation.dragged(by: $0) })
        .accessibilityLabel(Text("Menger sponge cutaway", tableName: "Learning"))
        .accessibilityAdjustableAction { direction in
            rotation.horizontal += direction == .increment ? 15 : -15
        }
    }
}
