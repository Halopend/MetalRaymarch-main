import SwiftUI

struct DualLesson: View {
    @Binding var solid: PlatonicSolid

    var body: some View {
        Text("Put a point at the centre of every face. Join the points on faces that share an edge. The new solid is the **dual**.", tableName: "Learning")
        SolidPicker(solid: $solid)
        DualDiagram(solid: solid)
        Text("Follow the large dot from a face centre to a new corner. The dual is enlarged so you can see it.", tableName: "Learning")
            .font(.subheadline).foregroundStyle(.secondary)
        Text("In the Schläfli symbol **\(solid.symbol)**, \(solid.p) counts sides on one face and \(solid.q) counts faces meeting at a corner.", tableName: "Learning")
        if solid == .tetrahedron {
            Text("The tetrahedron is its own dual. Its four faces give four new vertices, and swapping the two 3s leaves its symbol unchanged.", tableName: "Learning")
        } else {
            Button {
                solid = solid.dual
            } label: {
                Label {
                    Text("Swap \(solid.symbol) and \(solid.dual.symbol)", tableName: "Learning")
                } icon: {
                    Image(systemName: "arrow.left.arrow.right")
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            Text("The \(solid.faceCount) faces of the first solid become the \(solid.faceCount) vertices of its dual. Both share the same mirrors and all \(solid.chamberCount) symmetries.", tableName: "Learning")
        }
        GroupNotationLink(solid: solid)
    }
}
