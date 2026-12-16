import SwiftUI

/// The highlighted edges share their endpoints with the surrounding figure.
/// The separate solid shows the shape before perspective distorts it.
struct CellDiagram: View {
    let figure: CellFigure
    let cell: Int
    let turns: [CellTurn]
    let onDrag: (CGSize) -> Void
    @Binding var solidRotation: DiagramRotation

    private let gold = Color(red: 1, green: 0.77, blue: 0.33)
    private let blue = Color(red: 0.35, green: 0.81, blue: 0.98)

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                wireframe.frame(minWidth: 236, maxWidth: .infinity, minHeight: 264)
                VStack(spacing: 8) {
                    solid.frame(width: 128, height: 128)
                    caption
                }
                .frame(minWidth: 138)
            }
            VStack(spacing: 0) {
                wireframe.frame(maxWidth: .infinity, minHeight: 216)
                HStack(spacing: 10) {
                    solid.frame(width: 76, height: 76)
                    caption
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity)
        .background(LinearGradient(colors: [Color(red: 0.07, green: 0.14, blue: 0.22),
                                            Color(red: 0.03, green: 0.06, blue: 0.12)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing),
                    in: RoundedRectangle(cornerRadius: 12))
        .environment(\.colorScheme, .dark)
        #if os(visionOS) && SPATIAL_PREVIEWS
        .accessibilityElement(children: .contain)
        #else
        .accessibilityElement(children: .ignore)
        #endif
        .accessibilityLabel(Text("\(figure.name) with one \(figure.solid.name) highlighted", tableName: "Learning"))
        .accessibilityValue(figure.solid.faceSummary)
    }

    private var solid: some View {
        SolidDiagram(solid: figure.solid, tint: gold, corner: .white, rest: 0, rotation: solidRotation)
            .modifier(RotateByDragging { solidRotation = solidRotation.dragged(by: $0) })
    }

    private var caption: some View {
        VStack(spacing: 3) {
            Text(figure.solid.name).font(.headline).foregroundStyle(gold)
            Text(figure.solid.faceSummary).font(.subheadline).foregroundStyle(.white.opacity(0.8))
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
    }

    /// The framing belongs to the original mesh and stays fixed as it turns.
    func camera(size: CGSize) -> GuideProjection {
        let framing = figure.mesh.framing
        return GuideProjection(size: size, extent: 1.03, yaw: framing.yaw, tilt: framing.tilt)
    }

    private var wireframe: some View {
        #if os(visionOS) && SPATIAL_PREVIEWS
        let mesh = figure.mesh
        let projection = CellProjection(mesh: mesh, cell: cell, turns: turns)
        let framing = mesh.framing
        return SpatialPlot.cell(projection, mesh: mesh, yaw: framing.yaw, tilt: framing.tilt)
            .modifier(RotateByDragging(move: onDrag))
        #else
        Canvas { ctx, size in
            let mesh = figure.mesh
            let projection = CellProjection(mesh: mesh, cell: cell, turns: turns)
            let camera = camera(size: size)
            let points = projection.points.map(camera.pt)
            let depth = projection.points.map { camera.view($0).z }
            let dense = mesh.edges.count > 200

            // Batch strokes by depth so the 120-cell can draw all 1,200 edges
            // without submitting a separate graphics operation for each one.
            var layers = [Path](repeating: Path(), count: 4)
            for (a, b) in mesh.edges {
                let layer = min(3, max(0, Int(depth[a] + depth[b] + 2)))
                layers[layer].move(to: points[a])
                layers[layer].addLine(to: points[b])
            }
            for (i, path) in layers.enumerated() {
                let opacity = (dense ? 0.12 : 0.28) + Double(i) * (dense ? 0.085 : 0.16)
                ctx.stroke(path, with: .color(blue.opacity(opacity)), lineWidth: dense ? 0.8 : 1.3)
            }
            var highlight = Path()
            for (a, b) in projection.cellEdges {
                highlight.move(to: points[a])
                highlight.addLine(to: points[b])
            }
            ctx.stroke(highlight, with: .color(.black.opacity(0.56)), lineWidth: 4)
            ctx.stroke(highlight, with: .color(gold), lineWidth: 2)
            for index in projection.cellVertices {
                let p = points[index]
                let dot = Path(ellipseIn: CGRect(x: p.x - 2.8, y: p.y - 2.8, width: 5.6, height: 5.6))
                ctx.fill(dot, with: .color(.white))
                ctx.stroke(dot, with: .color(gold), lineWidth: 1)
            }
        }
        .modifier(RotateByDragging(move: onDrag))
        #endif
    }
}

struct RotateByDragging: ViewModifier {
    let move: (CGSize) -> Void
    #if !os(iOS)
    @GestureState private var dragging = false
    @State private var previous: CGSize?
    @Environment(\.menuAdjustmentActions) private var menuActions
    #endif

    func body(content: Content) -> some View {
        content
            .contentShape(Rectangle())
            #if os(iOS)
            // PreviewOrbit reports deltas and leaves vertical swipes to the reader.
            .gesture(PreviewOrbit(move: move))
            #else
            .gesture(DragGesture(minimumDistance: 3)
                .updating($dragging) { _, active, _ in active = true }
                .onChanged { drag in
                    if previous == nil { menuActions.begin() }
                    dragTo(drag.translation)
                }
                .onEnded { drag in
                    if previous != nil { dragTo(drag.translation) }
                    finish()
                })
            .onChange(of: dragging) { _, active in
                if !active { finish() }
            }
            .onDisappear { finish() }
            #endif
            .help(Text("Drag to rotate", tableName: "Learning"))
    }

    #if !os(iOS)
    /// Add only the latest displacement so a live animation can keep moving
    /// underneath the pointer and the untouched axis retains its own time.
    private func dragTo(_ position: CGSize) {
        let last = previous ?? .zero
        previous = position
        if position != last {
            move(CGSize(width: position.width - last.width, height: position.height - last.height))
        }
    }

    private func finish() {
        guard previous != nil else { return }
        previous = nil
        menuActions.end()
    }
    #endif
}
