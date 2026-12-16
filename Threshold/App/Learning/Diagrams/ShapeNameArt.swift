import SwiftUI
import simd

private func outline(_ points: [CGPoint]) -> Path {
    Path { path in
        path.addLines(points)
        path.closeSubpath()
    }
}

private func marker(_ p: CGPoint, radius: CGFloat) -> Path {
    Path(ellipseIn: CGRect(x: p.x - radius, y: p.y - radius, width: radius * 2, height: radius * 2))
}

struct PolygonDiagram: View {
    let sides: Int
    let tint: Color
    let corner: Color
    let allCorners: Bool

    var body: some View {
        Canvas { ctx, size in
            let r = min(size.width, size.height) * 0.42
            let centre = CGPoint(x: size.width / 2, y: size.height / 2)
            let vertices = (0..<sides).map { i in
                let a = 2 * .pi * Double(i) / Double(sides) - .pi / 2
                return CGPoint(x: centre.x + r * cos(a), y: centre.y + r * sin(a))
            }
            let shape = outline(vertices)
            ctx.fill(shape, with: .color(tint.opacity(0.09)))
            ctx.stroke(shape, with: .color(tint), lineWidth: 1.6)
            // Mark the interior angle at the top corner, even on a 20-gon.
            let a = .pi / Double(sides)
            var wedge = Path()
            wedge.move(to: vertices[0])
            wedge.addArc(center: vertices[0], radius: min(15, r * 0.4),
                         startAngle: .radians(a), endAngle: .radians(.pi - a), clockwise: false)
            wedge.closeSubpath()
            ctx.fill(wedge, with: .color(corner.opacity(0.35)))
            for p in vertices.prefix(allCorners ? sides : 1) {
                ctx.fill(marker(p, radius: 2.7), with: .color(corner))
            }
        }
    }
}

struct SolidDiagram: View, Animatable {
    let solid: PlatonicSolid
    let tint: Color
    let corner: Color
    var rest: Double
    var rotation = DiagramRotation()

    nonisolated var animatableData: Double {
        get { rest }
        set { rest = newValue }
    }

    var body: some View {
        #if os(visionOS) && SPATIAL_PREVIEWS
        SpatialPlot.solid(solid, rest: rest, rotation: rotation, tint: tint)
        #else
        Canvas { ctx, size in
            // Show more than one face even on the two lowest-order solids.
            let yaw = solid == .tetrahedron || solid == .cube ? 0.88 : 0.33
            let camera = GuideProjection(size: size, extent: 1.16,
                                         yaw: yaw + (0.18 - yaw) * rest + rotation.yaw,
                                         tilt: 0.29 + rotation.tilt)
            let mesh = solid.mesh
            let points = mesh.posed(rest: rest)
            let screen = points.map(camera.pt)
            let front = mesh.faces[0]
            if rest > 0 {
                let floor = points.reduce(0.0) { min($0, $1.y) } - 0.1 * (1 - rest)
                let corners: [SIMD3<Double>] = [[-1, floor, -1], [1, floor, -1], [1, floor, 1], [-1, floor, 1]]
                let ground = outline(corners.map(camera.pt))
                ctx.fill(ground, with: .color(.primary.opacity(0.07 * rest)))
                ctx.stroke(ground, with: .color(.primary.opacity(0.22 * rest)), lineWidth: 0.8)
            }

            // All faces are convex and wound outwards. The sign of the
            // normal in view space separates the back edges from the front.
            let normals = mesh.faces.map { face in
                let sum = face.reduce(SIMD3<Double>.zero) { $0 + points[$1] }
                return simd_normalize(camera.view(sum))
            }
            for i in mesh.faces.indices.sorted(by: { normals[$0].z < normals[$1].z }) {
                let n = normals[i]
                let path = outline(mesh.faces[i].map { screen[$0] })
                if n.z > 0 {
                    ctx.fill(path, with: .color(tint.opacity(0.15 + 0.1 * n.y)))
                    ctx.stroke(path, with: .color(.primary.opacity(0.68)),
                               style: StrokeStyle(lineWidth: 1.1, lineJoin: .round))
                } else {
                    ctx.stroke(path, with: .color(.primary.opacity(0.2)),
                               style: StrokeStyle(lineWidth: 0.8, lineJoin: .round, dash: [3, 3]))
                }
            }
            // Keep the underside visible through the model as it lands.
            let face = outline(front.map { screen[$0] })
            if rotation != DiagramRotation(), normals[0].z < 0 { ctx.opacity *= 0.35 }
            ctx.fill(face, with: .color(tint.opacity(0.48)))
            ctx.stroke(face, with: .color(tint), style: StrokeStyle(lineWidth: 2, lineJoin: .round))
            ctx.fill(marker(screen[0], radius: 3.5), with: .color(corner))
        }
        #endif
    }
}

struct CrossDiagram: View {
    let shape: CrossPolytope
    let selection: Int
    let colors: [Color]

    var body: some View {
        #if os(visionOS) && SPATIAL_PREVIEWS
        if shape == .square {
            projection
        } else {
            SpatialPlot.cross(shape, selection: selection, colors: colors)
                .spatialRotation()
        }
        #else
        projection
        #endif
    }

    private var projection: some View {
        Canvas { ctx, size in
            let vertices = shape.projectedVertices
            let selected = shape.facet(selection)
            let radius = (min(size.width, size.height) / 2 - 20) / (vertices.map(simd_length).max() ?? 1)
            let middle = CGPoint(x: size.width / 2, y: size.height / 2)
            let points = vertices.map { CGPoint(x: middle.x + radius * $0.x, y: middle.y - radius * $0.y) }
            for axis in 0..<shape.rawValue {
                var path = Path()
                path.addLines([points[2 * axis], points[2 * axis + 1]])
                ctx.stroke(path, with: .color(colors[axis].opacity(0.55)),
                           style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
            }
            if selected.count >= 3 {
                // A projected tetrahedron has four points on the circle.
                // Changing signs can change their order around the centre.
                let hull = selected.sorted {
                    atan2(vertices[$0].y, vertices[$0].x) < atan2(vertices[$1].y, vertices[$1].x)
                }
                ctx.fill(outline(hull.map { points[$0] }), with: .color(.primary.opacity(0.07)))
            }
            for (a, b) in shape.edges {
                let active = selected.contains(a) && selected.contains(b)
                var path = Path()
                path.addLines([points[a], points[b]])
                ctx.stroke(path, with: .color(.primary.opacity(active ? 0.95 : 0.25)), lineWidth: active ? 2 : 1)
            }
            for i in vertices.indices {
                let tint = colors[i / 2], point = points[i]
                let dot = marker(point, radius: 4)
                if selected.contains(i) { ctx.fill(dot, with: .color(tint)) }
                ctx.stroke(dot, with: .color(tint), lineWidth: 1.5)
                let d = simd_normalize(vertices[i]) * 12
                let label = Text(verbatim: CrossPolytope.endpoint(i)).font(.caption2.bold()).foregroundColor(tint)
                ctx.draw(label, at: CGPoint(x: point.x + d.x, y: point.y - d.y))
            }
        }
    }
}
