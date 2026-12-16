import SwiftUI
import simd

struct CellChamberDiagram: View {
    let solid: PlatonicSolid
    @State private var piece: CellPiece
    @State private var lastMirror: CellPiece.Mirror?
    @State private var rotation = DiagramRotation()

    init(solid: PlatonicSolid) {
        self.solid = solid
        _piece = State(initialValue: CellPiece(solid: solid))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            model
            ViewThatFits(in: .horizontal) {
                HStack {
                    heading
                    Spacer()
                    mirrors
                }
                VStack(alignment: .leading, spacing: 6) {
                    heading
                    mirrors
                }
            }
            explanation
                .font(.subheadline)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var heading: some View {
        Text("Change one point", tableName: "Learning").font(.subheadline.weight(.semibold))
    }

    private var mirrors: some View {
        HStack(spacing: 6) {
            Button(String(localized: "Vertex", table: "Learning")) { reflect(.vertex) }
            Button(String(localized: "Edge", table: "Learning")) { reflect(.edge) }
            Button(String(localized: "Face", table: "Learning")) { reflect(.face) }
            Button(String(localized: "Reset", table: "Learning")) {
                piece = CellPiece(solid: solid)
                lastMirror = nil
                rotation = DiagramRotation()
            }
            .disabled(lastMirror == nil && rotation == DiagramRotation())
        }
        .buttonStyle(.bordered)
        .font(.subheadline)
    }

    private func reflect(_ mirror: CellPiece.Mirror) {
        piece = piece.reflected(across: mirror)
        lastMirror = mirror
    }

    private var explanation: Text {
        switch lastMirror {
        case nil:
            Text("Drag the cell to turn it. Choose a point to reflect the gold piece across the wall formed by the other three points.", tableName: "Learning")
        case .vertex:
            Text("The vertex moves to the other end of the same edge. The dashed outline shows the previous piece.", tableName: "Learning")
        case .edge:
            Text("The midpoint moves to the other edge at this vertex on the same face. The dashed outline shows the previous piece.", tableName: "Learning")
        case .face:
            Text("The face centre moves to the neighbouring face across the same edge. The dashed outline shows the previous piece.", tableName: "Learning")
        }
    }

    private let colors: [Color] = [.pink, .mint, Color(red: 0.75, green: 0.62, blue: 1), .white]
    private let gold = Color(red: 1, green: 0.77, blue: 0.33)

    private var model: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 14) {
                drawing.frame(minWidth: 235)
                VStack(alignment: .leading, spacing: 12) {
                    Text(solid.name).font(.headline)
                    vertex
                    edge
                    face
                    centre
                }
                .fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: 8)
            }
            VStack(spacing: 8) {
                drawing
                Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 6) {
                    GridRow { vertex; edge }
                    GridRow { face; centre }
                }
            }
        }
        .font(.subheadline)
        .foregroundStyle(.white)
        .padding(12)
        .frame(maxWidth: .infinity)
        .background(LinearGradient(colors: [Color(red: 0.07, green: 0.14, blue: 0.22),
                                            Color(red: 0.03, green: 0.06, blue: 0.12)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing),
                    in: RoundedRectangle(cornerRadius: 12))
        .environment(\.colorScheme, .dark)
    }

    private var vertex: some View { key(0, Text("Vertex", tableName: "Learning")) }
    private var edge: some View { key(1, Text("Edge midpoint", tableName: "Learning")) }
    private var face: some View { key(2, Text("Face centre", tableName: "Learning")) }
    private var centre: some View { key(3, Text("Cell centre", tableName: "Learning")) }

    private func key(_ index: Int, _ label: Text) -> some View {
        HStack(spacing: 6) {
            Circle().fill(colors[index]).frame(width: 9, height: 9)
            label
        }
    }

    // Align the initial edge horizontally, with its face towards the viewer.
    // Keep this basis fixed when reflecting so only the chosen point moves.
    private var vertices: [SIMD3<Double>] {
        let mesh = solid.mesh
        let start = CellPiece(solid: solid).points(in: mesh.vertices)
        let x = simd_normalize(start[1] - start[0])
        let z = simd_normalize(start[2])
        let y = simd_cross(z, x)
        return mesh.vertices.map { [simd_dot(x, $0), simd_dot(y, $0), simd_dot(z, $0)] }
    }

    private var drawing: some View {
        chamber
            .frame(maxWidth: .infinity, minHeight: 220, idealHeight: 250, maxHeight: 290)
            .modifier(RotateByDragging { rotation = rotation.dragged(by: $0) })
            #if os(visionOS) && SPATIAL_PREVIEWS
            .accessibilityElement(children: .contain)
            #else
            .accessibilityElement(children: .ignore)
            #endif
            .accessibilityLabel(Text("\(solid.name) with one tetrahedral piece highlighted", tableName: "Learning"))
            .accessibilityValue(explanation)
    }

    private var chamber: some View {
        #if os(visionOS) && SPATIAL_PREVIEWS
        SpatialPlot.cellChamber(piece: piece, vertices: vertices, lastMirror: lastMirror, colors: colors,
                                gold: gold, yaw: 0.60 + rotation.yaw, tilt: 0.30 + rotation.tilt)
        #else
        Canvas { ctx, size in
            let camera = GuideProjection(size: size, extent: 1.06, yaw: 0.60 + rotation.yaw, tilt: 0.30 + rotation.tilt)
            let points = vertices
            let screen = points.map(camera.pt)
            func triangle(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint) -> Path {
                Path { path in
                    path.addLines([a, b, c])
                    path.closeSubpath()
                }
            }

            for (index, face) in solid.mesh.faces.enumerated() {
                let front = camera.view(face.reduce(.zero) { $0 + points[$1] }).z > 0
                let outline = Path { path in
                    path.addLines(face.map { screen[$0] })
                    path.closeSubpath()
                }
                if index == piece.face { ctx.fill(outline, with: .color(.cyan.opacity(0.12))) }
                ctx.stroke(outline, with: .color(.cyan.opacity(front ? 0.48 : 0.13)),
                           style: StrokeStyle(lineWidth: 1.2, lineJoin: .round, dash: front ? [] : [3, 4]))
            }
            let p = piece.points(in: points).map(camera.pt)
            if let lastMirror {
                // The other three points coincide, so only draw the three old edges.
                let i = lastMirror.rawValue
                let old = camera.pt(piece.reflected(across: lastMirror).points(in: points)[i])
                var previous = Path()
                for j in p.indices where j != i {
                    previous.move(to: old)
                    previous.addLine(to: p[j])
                }
                ctx.stroke(previous, with: .color(.white.opacity(0.8)), style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
            }
            for i in 0..<3 {
                let wall = triangle(p[i], p[(i + 1) % 3], p[3])
                ctx.fill(wall, with: .color(gold.opacity(0.10 + 0.10 * Double(i))))
                ctx.stroke(wall, with: .color(gold), style: StrokeStyle(lineWidth: 2, lineJoin: .round))
            }
            for i in p.indices {
                let dot = Path(ellipseIn: CGRect(x: p[i].x - 4, y: p[i].y - 4, width: 8, height: 8))
                ctx.stroke(dot, with: .color(.black.opacity(0.7)), lineWidth: 3)
                ctx.fill(dot, with: .color(colors[i]))
            }
        }
        #endif
    }
}
