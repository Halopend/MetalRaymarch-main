import SwiftUI

struct ChamberLesson: View {
    @Binding var solid: PlatonicSolid

    var body: some View {
        Text("A **mirror chamber** is one region between mirrors. On a regular solid, mark the centre of a face, the middle of an edge and a corner on that edge. The triangle they make is one chamber’s footprint.", tableName: "Learning")
        SolidPicker(solid: $solid)
        ChamberDiagram(solid: solid)
        Text("\(solid.faceCount) faces × \(2 * solid.p) pieces = \(solid.chamberCount) chambers", tableName: "Learning")
            .font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity)
            .multilineTextAlignment(.center)
        Text("Exactly one symmetry takes the first triangle to each piece. That gives \(solid.chamberCount) symmetries, including reflections.", tableName: "Learning")
        GroupNotationLink(solid: solid)
        if solid == .tetrahedron {
            Text("This is the simplex group **A₃** again. Counting triangles gives the same 24 as arranging four corners in 4 × 3 × 2 × 1 ways.", tableName: "Learning")
        } else {
            Text("The chamber leaves a triangular footprint, a 2D simplex. This solid has \(solid.mesh.vertices.count) corners. A 3D simplex has only four.", tableName: "Learning")
        }
        Text("A **simplex reflection group** gets its name from the chamber. Imagine projecting the triangle onto a sphere around the solid. Its three curved sides mark where the mirrors cut the sphere.", tableName: "Learning")
        if RegularPolychoron.allCases.contains(where: { $0.cellShape == solid }) {
            CellChambersLink()
        }
    }
}
