import SwiftUI

struct CellChambersLink: View {
    @Environment(\.learningReader) private var reader

    var body: some View {
        if let reader {
            Button { reader.wrappedValue.open(.cellChambers) } label: {
                HStack {
                    Label(SymmetryTopic.cellChambers.title, systemImage: "cube.transparent")
                    Spacer()
                    Image(systemName: "arrow.forward").imageScale(.small)
                }
                .font(.subheadline.weight(.medium))
                .frame(minHeight: 32)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.tint)
        }
    }
}

struct CellChamberLesson: View {
    @Binding var figure: CellFigure

    var body: some View {
        Text("Mirrors divide a regular figure into **chambers**. The gold tetrahedron shows the part of one chamber that lies in this 3D cell.", tableName: "Learning")
        CellFigurePicker(figure: $figure, details: Text("\(figure.mesh.cells.count) cells · \(figure.solid.name)", tableName: "Learning"))
        CellChamberDiagram(solid: figure.solid)
            .id(figure.solid)
        Text("Counting chambers", tableName: "Learning")
            .font(.headline)
            .accessibilityAddTraits(.isHeader)
        Text("Each of the \(figure.solid.faceCount) faces has \(figure.solid.p) edges. Choose either end of an edge as the vertex. That gives **\(figure.solid.chamberCount) pieces per cell**.", tableName: "Learning")
        if figure.dimension == 4 {
            Text("In 4D, each piece marks one chamber. Join its four points to the centre of the whole figure to complete the chamber.", tableName: "Learning")
        } else if figure.dimension == 5 {
            Text("In 5D, each cell belongs to two 4D faces. Two chambers share the gold piece, one for each choice of face.", tableName: "Learning")
        } else {
            let factors = figure.chamberChoices.map(String.init).joined(separator: " × ")
            Text("Choose a 4D face containing the cell, then a 5D face containing that face. Continue up to the \(figure.dimension - 1)D faces. Multiplying the choices at each step gives **\(factors) = \(figure.chambersPerPiece) chambers** that share this piece.", tableName: "Learning")
        }
        total
    }

    private var total: some View {
        let cells = figure.mesh.cells.count
        let pieces = figure.solid.chamberCount
        let count = figure.chamberCount.formatted()
        return VStack(spacing: 5) {
            if figure.dimension == 4 {
                Text("\(cells) cells × \(pieces) pieces per cell", tableName: "Learning")
            } else {
                Text("\(cells) cells × \(pieces) pieces × \(figure.chambersPerPiece) chambers per piece", tableName: "Learning")
            }
            Text("\(count) chambers", tableName: "Learning")
                .font(.system(.title2, design: .rounded, weight: .semibold))
        }
        .monospacedDigit()
        .multilineTextAlignment(.center)
        .padding(12)
        .frame(maxWidth: .infinity)
        .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
        .accessibilityElement(children: .combine)
    }
}
