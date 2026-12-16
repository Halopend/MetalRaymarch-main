#if os(visionOS) && SPATIAL_PREVIEWS
import SwiftUI
import simd

extension SpatialPlot {
    static func simplex(_ exchange: SimplexExchange, colors: [Color], mirror: Bool) -> Self {
        let points: [V]
        if exchange.dimension == 3 {
            // Equal edge lengths, with the same front and rear pairs as
            // the fixed tetrahedron used to choose a transposition.
            let s = Float(0.5).squareRoot()
            points = [V(0,1,s), V(1,0,-s), V(0,-1,s), V(-1,0,-s)].map(simd_normalize)
        } else {
            // Project a regular 5-cell with three orthogonal Fourier modes.
            // The first two axes preserve the pentagon of the letter layout.
            points = (0..<5).map { i in
                let angle = 2 * Float.pi * Float(i) / 5
                return V(sin(angle), cos(angle), cos(2 * angle + 0.25)) / sqrt(2)
            }
        }
        var wire = Lines(color: .label.withAlphaComponent(0.6), width: 0.01)
        var highlight = Lines(color: UIColor(colors[mirror ? 1 : 0]), width: 0.023)
        var section = Lines(color: UIColor(colors[0]).withAlphaComponent(0.38))
        var layers = [Lines]()
        for i in points.indices {
            var tip = Lines(color: UIColor(colors[exchange.labels[i]]))
            tip.dot(points[i], exchange.first == i ? 0.105 : 0.072)
            layers.append(tip)
            for j in points.indices where j > i {
                wire.segment(points[i], points[j])
            }
        }
        if let (a,b) = exchange.exchanged {
            highlight.segment(points[a], points[b])
            if mirror {
                let mid = (points[a]+points[b]) / 2
                let fixed = points.indices.filter { $0 != a && $0 != b }.map { points[$0] }
                let vertices = [mid] + fixed
                highlight.dot(mid, 0.045)
                if vertices.count == 4 {
                    for i in vertices.indices {
                        section.polygon(vertices.indices.filter { $0 != i }.map { vertices[$0] })
                    }
                } else {
                    section.polygon(vertices)
                }
            }
        }
        return Self(layers: layers + [wire, section, highlight], yaw: 0.18, tilt: 0.30)
    }

    /// The original and dual meshes both wind their faces outwards. Each
    /// common edge therefore appears once in each direction.
    private static func edges(_ points: [V], faces: [[Int]], color: UIColor) -> Lines {
        var wire = Lines(color: color, width: 0.011)
        for face in faces {
            for i in face.indices {
                let a = face[i], b = face[(i + 1) % face.count]
                if a < b { wire.segment(points[a], points[b]) }
            }
        }
        return wire
    }

    static func dual(points: [SIMD3<Double>], faces: [[Int]], marks: [SIMD3<Double>], dual: Bool,
                     marker: Color, highlight: Color, yaw: Double, tilt: Double) -> Self {
        let points = points.map { V($0) }
        let wire = edges(points, faces: faces, color: .label)
        var skin = Lines(color: UIColor(dual ? marker : highlight).withAlphaComponent(0.20))
        var selected = Lines(color: UIColor(highlight).withAlphaComponent(0.52))
        for (i, face) in faces.enumerated() {
            let corners = face.map { points[$0] }
            if !dual && i == 0 { selected.polygon(corners) }
            else { skin.polygon(corners) }
        }
        var dots = Lines(color: UIColor(marker))
        var focus = Lines(color: UIColor(highlight))
        for (i, point) in marks.enumerated() {
            if i == 0 { focus.dot(V(point), 0.084) }
            else { dots.dot(V(point), 0.049) }
        }
        return Self(layers: [skin, selected, wire, dots, focus], yaw: Float(yaw), tilt: Float(tilt))
    }

    static func chambers(_ faces: [ChamberFace], coverage: ChamberDiagram.Coverage, tint: Color,
                         copy: Color, yaw: Float) -> Self {
        var skin = Lines(color: UIColor(tint).withAlphaComponent(0.12))
        var copies = [Lines(color: UIColor(copy).withAlphaComponent(0.38)),
                      Lines(color: UIColor(copy).withAlphaComponent(0.19))]
        var selected = Lines(color: UIColor(tint).withAlphaComponent(0.80))
        var border = Lines(color: .label, width: 0.011)
        var spokes = Lines(color: UIColor(copy), width: 0.006)
        var highlight = Lines(color: UIColor(tint), width: 0.019)
        for (index, face) in faces.enumerated() {
            let divided = coverage == .all || (coverage == .face && index == 0)
            for i in face.perimeter.indices {
                let triangle = face.triangle(i)
                let a = V(triangle[0]), b = V(triangle[1]), c = V(triangle[2])
                // Tile every face exactly once, including the highlighted chamber.
                if index == 0 && i == 0 {
                    selected.triangle(a, b, c)
                    highlight.segment(a, b)
                    highlight.segment(b, c)
                    highlight.segment(c, a)
                } else if divided {
                    copies[i % 2].triangle(a, b, c)
                    if index != 0 || i != 1 { spokes.segment(a, b) }
                } else {
                    skin.triangle(a, b, c)
                }
                // On the adjacent face, the same half-edge ends at a corner.
                if i.isMultiple(of: 2) { border.segment(b, c) }
            }
        }
        return Self(layers: [skin] + copies + [selected, border, spokes, highlight], yaw: yaw, tilt: 0.29)
    }

    static func cellChamber(piece: CellPiece, vertices: [SIMD3<Double>], lastMirror: CellPiece.Mirror?,
                            colors: [Color], gold: Color, yaw: Double, tilt: Double) -> Self {
        let points = vertices.map { V($0) }
        let faces = piece.solid.mesh.faces
        let wire = edges(points, faces: faces, color: .systemCyan.withAlphaComponent(0.52))
        var face = Lines(color: .systemCyan.withAlphaComponent(0.16))
        face.polygon(faces[piece.face].map { points[$0] })

        let p = piece.points(in: vertices).map { V($0) }
        var outline = Lines(color: UIColor(gold), width: 0.015)
        var layers = [wire, face]
        // The base lies on the cyan face. Each free wall reaches the cell centre.
        for i in 0..<3 {
            let next = p[(i + 1) % 3]
            var wall = Lines(color: UIColor(gold).withAlphaComponent(0.18 + 0.1 * CGFloat(i)))
            wall.triangle(p[i], next, p[3])
            layers.append(wall)
            outline.segment(p[i], next)
            outline.segment(p[i], p[3])
        }
        if let mirror = lastMirror {
            let i = mirror.rawValue
            let old = V(piece.reflected(across: mirror).points(in: vertices)[i])
            var previous = Lines(color: .white.withAlphaComponent(0.85))
            for j in p.indices where j != i { previous.dashed(old, p[j]) }
            layers.append(previous)
        }
        layers.append(outline)
        for i in p.indices {
            var dot = Lines(color: UIColor(colors[i]))
            dot.dot(p[i], 0.052)
            layers.append(dot)
        }
        return Self(layers: layers, yaw: Float(yaw), tilt: Float(tilt))
    }

    static func cross(_ shape: CrossPolytope, selection: Int, colors: [Color]) -> Self {
        let axes: [V]
        if shape == .sixteenCell {
            // Columns of a 3 × 4 orthographic projection. The first two rows
            // match CrossPolytope.projectedVertices. The third is orthogonal
            // to both, with unit length, and keeps every tetrahedron nonflat.
            let s = Float(0.5).squareRoot()
            axes = [[s, 0, s], [0, s, 0], [-0.5, -0.5, 0.5], [-0.5, 0.5, 0.5]]
        } else {
            axes = [[1, 0, 0], [0, 1, 0], [0, 0, 1]]
        }
        let points = axes.flatMap { [$0, -$0] }
        let facet = shape.facet(selection)
        var skin = Lines(color: .label.withAlphaComponent(0.19))
        if facet.count == 4 {
            for i in facet {
                skin.polygon(facet.filter { $0 != i }.map { points[$0] })
            }
        } else {
            skin.polygon(facet.map { points[$0] })
        }
        var wire = Lines(color: .label.withAlphaComponent(0.33), width: 0.009)
        var active = Lines(color: .label, width: 0.016)
        for (a, b) in shape.edges {
            if facet.contains(a) && facet.contains(b) { active.segment(points[a], points[b]) }
            else { wire.segment(points[a], points[b]) }
        }
        var layers = [skin, wire, active]
        for i in axes.indices {
            var axis = Lines(color: UIColor(colors[i]), width: 0.008)
            axis.dashed(axes[i], -axes[i])
            let tip = points[facet[i]]
            axis.dot(tip, 0.078)
            axis.dot(-tip, 0.036)
            layers.append(axis)
        }
        return shape == .octahedron ? Self(layers: layers, yaw: -0.59, tilt: 0.54) : Self(layers: layers)
    }
}

private extension SpatialPlot.Lines {
    mutating func dashed(_ a: SpatialPlot.V, _ b: SpatialPlot.V) {
        let count = max(1, Int((simd_distance(a, b) / 0.09).rounded()))
        let step = (b - a) / Float(count)
        for i in 0..<count {
            segment(a + step * (Float(i) + 0.2), a + step * (Float(i) + 0.8))
        }
    }
}
#endif
