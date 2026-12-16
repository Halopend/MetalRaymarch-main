import SwiftUI
import simd

struct ChamberDiagram: View {
    let solid: PlatonicSolid
    @Environment(\.colorScheme) private var scheme
    @State private var coverage = Coverage.one

    enum Coverage { case one, face, all }

    private var description: Text {
        let count = 2 * solid.p
        switch coverage {
        case .one:
            return Text("One triangle connects the face centre, a corner and the midpoint of an edge.", tableName: "Learning")
        case .face:
            return Text("\(count) triangles fill one face.", tableName: "Learning")
        case .all:
            return Text("\(solid.faceCount) faces with \(count) triangles each give \(solid.chamberCount) chambers.", tableName: "Learning")
        }
    }

    var body: some View {
        let points = solid.mesh.posed(rest: 0)
        let faces = solid.mesh.faces.map { indices in ChamberFace(indices.map { points[$0] }) }
        VStack(spacing: 6) {
            HStack(spacing: 6) {
                panel(Text("One face", tableName: "Learning"), faces: faces, flat: true)
                panel(Text(solid.name), faces: faces, flat: false)
            }
            #if os(visionOS) && SPATIAL_PREVIEWS
            .accessibilityElement(children: .contain)
            #else
            .accessibilityElement(children: .ignore)
            #endif
            .accessibilityLabel(Text("\(solid.name) mirror chambers", tableName: "Learning"))
            .accessibilityValue(description)
            Picker(selection: $coverage) {
                Text("1 piece", tableName: "Learning").tag(Coverage.one)
                Text("\(2 * solid.p) per face", tableName: "Learning").tag(Coverage.face)
                Text("\(solid.chamberCount) total", tableName: "Learning").tag(Coverage.all)
            } label: {
                Text("Show mirror chambers", tableName: "Learning")
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)
        }
    }

    private func panel(_ title: Text, faces: [ChamberFace], flat: Bool) -> some View {
        let tint = CoxeterAngle.p.color(in: scheme)
        let copy = CoxeterAngle.q.color(in: scheme)
        return VStack(spacing: 2) {
            title.font(.caption.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.75)
            let projection = Canvas { context, size in
                // Undo the mesh's initial tip to see the selected face square on.
                // Both panels show the same triangle from the very same mesh.
                let distance = simd_length(faces[0].centre)
                let radius = simd_distance(faces[0].perimeter[0], faces[0].centre)
                let yaw = solid == .tetrahedron || solid == .cube ? 0.79 : 0.33
                let camera = GuideProjection(size: size, extent: flat ? 1.12 * radius : 1.08,
                                             yaw: flat ? 0 : yaw, tilt: flat ? asin(distance) : 0.29)
                func polygon(_ vertices: [ChamberFace.V]) -> Path {
                    Path { path in
                        path.addLines(vertices.map(camera.pt))
                        path.closeSubpath()
                    }
                }
                for (index, face) in faces.enumerated() {
                    if flat && index != 0 { break }
                    let normal = camera.view(simd_normalize(face.centre))
                    guard normal.z > 0 else { continue }
                    let outline = polygon(face.perimeter)
                    context.fill(outline, with: .color(tint.opacity(0.10 + normal.y * 0.07)))
                    if coverage == .all || (coverage == .face && index == 0) {
                        for i in face.perimeter.indices {
                            let piece = polygon(face.triangle(i))
                            let amount = i.isMultiple(of: 2) ? 0.29 : 0.11
                            context.fill(piece, with: .color(copy.opacity(amount)))
                            context.stroke(piece, with: .color(copy.opacity(0.52)), lineWidth: flat ? 0.8 : 0.45)
                        }
                    }
                    context.stroke(outline, with: .color(.primary.opacity(0.72)), lineWidth: flat ? 1.4 : 1)
                }
                let original = faces[0].triangle(0)
                let piece = polygon(original)
                context.fill(piece, with: .color(tint.opacity(0.65)))
                context.stroke(piece, with: .color(tint), style: StrokeStyle(lineWidth: 1.7, lineJoin: .round))
                if flat {
                    for vertex in original {
                        let point = camera.pt(vertex)
                        let dot = Path(ellipseIn: CGRect(x: point.x - 3, y: point.y - 3, width: 6, height: 6))
                        context.fill(dot, with: .color(tint))
                        context.stroke(dot, with: .color(.primary), lineWidth: 0.9)
                    }
                }
            }
            #if os(visionOS) && SPATIAL_PREVIEWS
            if flat {
                projection.aspectRatio(1, contentMode: .fit).frame(maxHeight: 140)
            } else {
                SpatialPlot.chambers(faces, coverage: coverage, tint: tint, copy: copy,
                                     yaw: solid == .tetrahedron || solid == .cube ? 0.79 : 0.33)
                    .spatialRotation()
                    .aspectRatio(1, contentMode: .fit)
                    .frame(maxHeight: 140)
            }
            #else
            projection.aspectRatio(1, contentMode: .fit).frame(maxHeight: 140)
            #endif
        }
        .padding(.vertical, 6)
        .frame(minWidth: 0, maxWidth: .infinity)
        .background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8))
    }
}
