import SwiftUI

struct CellLesson: View {
    @Binding var figure: CellFigure

    var body: some View {
        Text("Six squares form the surface of a cube. Eight cubes form the boundary of a tesseract. Each of those cubes is a **cell**, a three-dimensional face.", tableName: "Learning")
        CellFigurePicker(figure: $figure, details: Text("\(figure.mesh.vertices.count) vertices · \(figure.mesh.edges.count) edges", tableName: "Learning"))
        // Keep plane settings when comparing shapes in the same dimension.
        CellExplorer(figure: figure)
            .id(figure.dimension)
        explanation
        CellChambersLink()
    }

    private var explanation: Text {
        let count = figure.mesh.cells.count
        switch figure {
        case .regular(let shape):
            return Text("In **\(shape.symbol)**, the first two numbers describe one cell, \(shape.cellShape.symbol). The last number counts how many cells meet along each edge.", tableName: "Learning")
        case .higher(.simplex, _):
            return Text("Choose any four of the \(figure.mesh.vertices.count) vertices of this simplex. They form a tetrahedron. There are **\(count) tetrahedral cells** in total.", tableName: "Learning")
        case .higher(.hypercube, let d):
            let positions = 1 << (d - 3)
            return Text("Choose three axes for a cube and fix each remaining axis at either end. There are \(count / positions) choices of axes and \(positions) positions for each, giving **\(count) cubes**.", tableName: "Learning")
        case .higher(.cross, _):
            return Text("Choose four axes and pick one tip on each. The four tips form a tetrahedron. This cross-polytope has **\(count) tetrahedral cells**.", tableName: "Learning")
        }
    }
}

struct CellFigurePicker: View {
    @Binding var figure: CellFigure
    let details: Text

    var body: some View {
        Picker(String(localized: "Dimension", table: "Learning"), selection: Binding(
            get: { figure.dimension }, set: { figure = figure.resized(to: $0) }
        )) {
            ForEach(CellFigure.dimensions, id: \.self) { d in
                Text("\(d)D", tableName: "Learning").tag(d)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        ViewThatFits(in: .horizontal) {
            HStack {
                picker.fixedSize()
                Spacer(minLength: 12)
                counts
            }
            VStack(alignment: .leading, spacing: 6) {
                picker
                counts
            }
        }
    }

    private var picker: some View {
        Picker(String(localized: "Shape", table: "Learning"), selection: $figure) {
            ForEach(CellFigure.choices(in: figure.dimension), id: \.self) { choice in
                Text(choice.name).tag(choice)
            }
        }
        .pickerStyle(.menu)
    }

    private var counts: some View {
        details.font(.subheadline.monospacedDigit())
            .foregroundStyle(.secondary)
    }
}

private struct CellExplorer: View {
    let figure: CellFigure
    @State private var selectedCell = 0
    @State private var planes: CellPlanes
    @State private var solidRotation = DiagramRotation()
    @Environment(\.scenePhase) private var scenePhase

    init(figure: CellFigure) {
        self.figure = figure
        _planes = State(initialValue: CellPlanes(dimension: figure.dimension))
    }

    var body: some View {
        let total = figure.mesh.cells.count
        // The new mesh can be smaller before onChange resets the selection.
        let cell = min(selectedCell, total - 1)
        TimelineView(.animation(minimumInterval: 1.0 / 60, paused: !planes.isPlaying)) { _ in
            // Sample the same monotonic instant for the wireframe and every readout.
            let turns = planes.turns(at: CACurrentMediaTime())
            VStack(spacing: 10) {
                CellDiagram(figure: figure, cell: cell, turns: turns,
                            onDrag: { planes.drag(by: $0, at: CACurrentMediaTime()) },
                            solidRotation: $solidRotation)
                cellSelection(cell: cell, total: total)
                Divider()
                playbackHeader
                ForEach(turns, id: \.plane) { turn in
                    PlaneControls(plane: turn.plane, angle: turn.degrees, planes: $planes)
                }
                if !planes.unused.isEmpty {
                    Menu {
                        ForEach(planes.unused, id: \.self) { plane in
                            Button(plane.name) { planes.add(plane) }
                        }
                    } label: {
                        Label(String(localized: "Add plane", table: "Learning"), systemImage: "plus")
                    }
                    .fixedSize()
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .font(.subheadline.weight(.medium).monospacedDigit())
        .onChange(of: figure) { selectedCell = 0 }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { planes.pause(at: CACurrentMediaTime()) }
        }
        .onDisappear { planes.pause(at: CACurrentMediaTime()) }
        Text("Drag sideways to turn in \(planes.horizontal.name), then up or down to turn in \(planes.vertical.name). Each pair of letters names the two axes of a rotation plane. Drag the smaller cell to inspect it separately.", tableName: "Learning")
    }

    private func cellSelection(cell: Int, total: Int) -> some View {
        let number = Text("Cell \(cell + 1) of \(total)", tableName: "Learning")
        return VStack(spacing: 4) {
            Stepper(value: Binding(get: { cell }, set: { selectedCell = $0 }), in: 0...(total - 1)) { number }
                .frame(maxWidth: .infinity, alignment: .leading)
            ParameterSlider(value: Binding(get: { Double(cell) }, set: { selectedCell = Int($0.rounded()) }),
                   in: 0...Double(total - 1), step: 1, showsValue: false)
                .accessibilityLabel(number)
                .accessibilityValue(number)
        }
    }

    private var playbackHeader: some View {
        let title = Text("Rotation planes", tableName: "Learning")
        return ViewThatFits(in: .horizontal) {
            HStack {
                title
                Spacer()
                playbackButtons
            }
            VStack(alignment: .leading, spacing: 6) {
                title
                playbackButtons
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var playbackButtons: some View {
        HStack {
            Button(String(localized: "Play all", table: "Learning")) {
                planes.play(at: CACurrentMediaTime())
            }
            .disabled(planes.allPlaying)
            Button(String(localized: "Pause all", table: "Learning")) {
                planes.pause(at: CACurrentMediaTime())
            }
            .disabled(!planes.isPlaying)
            Button(String(localized: "Reset", table: "Learning")) {
                planes.reset()
                solidRotation = DiagramRotation()
            }
            .accessibilityLabel(Text("Reset rotation", tableName: "Learning"))
            .help(Text("Reset rotation", tableName: "Learning"))
            .disabled(!planes.isPlaying && solidRotation == DiagramRotation()
                      && planes.order.allSatisfy { planes[$0].angle(at: 0) == 0 })
        }
    }
}
