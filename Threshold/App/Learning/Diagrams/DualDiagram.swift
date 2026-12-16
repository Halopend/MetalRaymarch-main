import SwiftUI
import simd

struct DualDiagram: View {
    let solid: PlatonicSolid
    @Environment(\.colorScheme) private var scheme
    #if os(visionOS) && SPATIAL_PREVIEWS
    @State private var rotation = DiagramRotation()
    #endif

    var body: some View {
        let construction = DualConstruction(solid.mesh)
        HStack(spacing: 6) {
            panel(solid, points: construction.original, faces: solid.mesh.faces,
                  marks: construction.centres, dual: false)
            panel(solid.dual, points: construction.vertices, faces: construction.faces,
                  marks: construction.vertices, dual: true)
        }
        #if os(visionOS) && SPATIAL_PREVIEWS
        // Keep each highlighted face centre aligned with its dual vertex.
        .modifier(RotateByDragging { rotation = rotation.dragged(by: $0) })
        #endif
    }

    private func panel(_ value: PlatonicSolid, points: [SIMD3<Double>], faces: [[Int]],
                       marks: [SIMD3<Double>], dual: Bool) -> some View {
        let tint = (dual ? CoxeterAngle.q : .p).color(in: scheme)
        let marker = CoxeterAngle.q.color(in: scheme)
        let highlight = CoxeterAngle.p.color(in: scheme)
        return VStack(spacing: 3) {
            Text(value.name).font(.subheadline.weight(.medium)).lineLimit(1).minimumScaleFactor(0.72)
            Text(verbatim: value.symbol).font(.headline).foregroundStyle(tint)
            #if os(visionOS) && SPATIAL_PREVIEWS
            let yaw = solid == .tetrahedron || solid == .cube ? 0.72 : 0.36
            SpatialPlot.dual(points: points, faces: faces, marks: marks, dual: dual,
                             marker: marker, highlight: highlight,
                             yaw: yaw + rotation.yaw, tilt: 0.29 + rotation.tilt)
                .frame(height: 140)
            #else
            Canvas { context, size in
                let yaw = solid == .tetrahedron || solid == .cube ? 0.72 : 0.36
                let projection = GuideProjection(size: size, extent: 1.12, yaw: yaw, tilt: 0.29)
                let screen = points.map(projection.pt)
                let normals = faces.map { face in
                    let sum = face.reduce(SIMD3<Double>.zero) { $0 + points[$1] }
                    return simd_normalize(projection.view(sum))
                }
                for i in faces.indices.sorted(by: { normals[$0].z < normals[$1].z }) {
                    var polygon = Path()
                    polygon.addLines(faces[i].map { screen[$0] })
                    polygon.closeSubpath()
                    if normals[i].z > 0 {
                        let opacity = !dual && i == 0 ? 0.42 : 0.15 + 0.09 * normals[i].y
                        context.fill(polygon, with: .color(tint.opacity(opacity)))
                        context.stroke(polygon, with: .color(.primary.opacity(0.70)), lineWidth: 1.1)
                    } else {
                        context.stroke(polygon, with: .color(.primary.opacity(0.18)),
                                       style: StrokeStyle(lineWidth: 0.7, dash: [3, 3]))
                    }
                }
                for i in marks.indices.reversed() {
                    let centre = projection.pt(marks[i])
                    let front = dual
                        ? faces.indices.contains { normals[$0].z > 0 && faces[$0].contains(i) }
                        : normals[i].z > 0
                    let r: CGFloat = i == 0 ? 4.3 : 2.5
                    let dot = Path(ellipseIn: CGRect(x: centre.x - r, y: centre.y - r, width: 2 * r, height: 2 * r))
                    if front {
                        context.fill(dot, with: .color(i == 0 ? highlight : marker))
                    }
                    context.stroke(dot, with: .color(.primary.opacity(front ? 0.95 : 0.32)), lineWidth: i == 0 ? 1.6 : 0.8)
                }
            }
            .frame(height: 115).accessibilityHidden(true)
            #endif
            Text("\(faces.count) faces", tableName: "Learning")
            Text("\(points.count) vertices", tableName: "Learning")
        }
        .font(.caption)
        .padding(.vertical, 8)
        .frame(minWidth: 0, maxWidth: .infinity)
        .background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 10))
        #if os(visionOS) && SPATIAL_PREVIEWS
        .accessibilityElement(children: .contain)
        #else
        .accessibilityElement(children: .combine)
        #endif
        .accessibilityHint(dual
            ? Text("Each vertex comes from the centre of a face on the original solid.", tableName: "Learning")
            : Text("Dots mark the face centres.", tableName: "Learning"))
    }
}
