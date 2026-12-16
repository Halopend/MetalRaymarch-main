#if os(visionOS) && SPATIAL_PREVIEWS
import SwiftUI
import RealityKit
import simd

/// Indexed model geometry in a unit sphere. Each layer contributes one
/// material. Reuse the mesh resources in the inline and volumetric views.
struct SpatialPlot: View {
    typealias V = SIMD3<Float>

    struct Lines: Equatable {
        var vertices: [V] = []
        var normals: [V] = []
        var indices: [UInt32] = []
        var color: UIColor
        var width: Float = 0.009

        mutating func triangle(_ a: V, _ b: V, _ c: V) {
            let n = simd_cross(b-a, c-a)
            let area = simd_length(n)
            guard area.isFinite, area > 1e-12 else { return }
            let start = UInt32(vertices.count)
            let normal = n / area
            vertices += [a, b, c]
            normals += [normal, normal, normal]
            indices += [start, start+1, start+2]
        }

        mutating func polygon(_ points: [V]) {
            guard points.count >= 3 else { return }
            for i in 2..<points.count { triangle(points[0], points[i-1], points[i]) }
        }

        mutating func segment(_ a: V, _ b: V) {
            let length = simd_distance(a, b)
            guard length.isFinite, length > 0.00001 else { return }
            let axis = (b - a) / length
            let u = simd_normalize(simd_cross(axis, abs(axis.y) < 0.9 ? V(0,1,0) : V(1,0,0)))
            let v = simd_cross(axis, u)
            let start = UInt32(vertices.count)
            for n in [u, v, -u, -v] {
                vertices.append(a + n*width)
                vertices.append(b + n*width)
                normals.append(n)
                normals.append(n)
            }
            for i: UInt32 in 0..<4 {
                let j = start + i*2, k = start + ((i+1)%4)*2
                indices += [j,k,j+1,k,k+1,j+1]
            }
        }

        mutating func dot(_ p: V, _ r: Float) {
            let base = UInt32(vertices.count)
            for n in [V(1,0,0),V(0,1,0),V(-1,0,0),V(0,-1,0),V(0,0,1),V(0,0,-1)] {
                vertices.append(p + n*r)
                normals.append(n)
            }
            for i: UInt32 in 0..<4 {
                let j = base+i, k = base+(i+1)%4
                indices += [j,k,base+4,k,j,base+5]
            }
        }

        @MainActor func model() -> ModelComponent? {
            guard !indices.isEmpty else { return nil }
            var descriptor = MeshDescriptor()
            descriptor.positions = MeshBuffers.Positions(vertices)
            descriptor.normals = MeshBuffers.Normals(normals)
            descriptor.primitives = .triangles(indices)
            guard let mesh = try? MeshResource.generate(from: [descriptor]) else { return nil }
            var material = PhysicallyBasedMaterial()
            material.baseColor = .init(tint: color.withAlphaComponent(1))
            material.roughness = 0.66
            material.faceCulling = .none
            let alpha = Float(color.cgColor.alpha)
            if alpha < 1 { material.blending = .transparent(opacity: .init(floatLiteral: alpha)) }
            return ModelComponent(mesh: mesh, materials: [material])
        }
    }

    var layers: [Lines]
    var yaw: Float = 0
    var tilt: Float = 0
    @State private var model = SpatialModel()
    @Environment(SpatialViewer.self) private var viewer: SpatialViewer?
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        GeometryReader3D { proxy in
            let rotation = simd_quatf(angle: tilt, axis: [1,0,0]) * simd_quatf(angle: yaw, axis: [0,1,0])
            RealityView { content in
                content.add(Entity())
            } update: { content in
                guard let root = content.entities.first else { return }
                let bounds = content.convert(proxy.frame(in: .local), from: .local, to: .scene)
                let radius = min(bounds.extents.x, bounds.extents.y) * 0.45
                root.position = bounds.center + V(0,0,radius)
                root.scale = V(repeating: radius)
                root.orientation = rotation
                if model.update(layers) || root.children.isEmpty {
                    model.install(on: root)
                }
            }
            .allowsHitTesting(false)
            .overlay(alignment: .topTrailing) {
                if let viewer, proxy.size.width >= 130, proxy.size.height >= 110, !layers.isEmpty {
                    Button {
                        viewer.rotation = rotation
                        viewer.model = model
                        openWindow(id: SpatialViewer.id, value: SpatialViewer.id)
                    } label: {
                        Image(systemName: "view.3d").frame(width: 40, height: 40)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("View in space")
                    .help("View in space")
                }
            }
        }
        .contentShape(Rectangle())
    }

    func spatialRotation() -> some View { RotatableModel(plot: self) }

    static func julia(_ orbit: JuliaExplorerMath.Orbit, selection: Int?) -> Self {
        var globe = Lines(color: .white.withAlphaComponent(0.28), width: 0.004)
        var equator = Lines(color: .systemCyan, width: 0.012)
        var cutoff = Lines(color: .systemMint, width: 0.012)
        var path = Lines(color: .systemOrange, width: 0.009)
        var seed = Lines(color: .white)
        var selected = Lines(color: .systemYellow)
        let limit = V(JuliaExplorerMath.onSphere([4, 0]))
        for i in 0..<64 {
            let a = 2 * Float.pi * Float(i) / 64, b = 2 * Float.pi * Float(i+1) / 64
            let p = V(cos(a), 0, -sin(a)), q = V(cos(b), 0, -sin(b))
            equator.segment(p, q)
            let center = V(0, limit.y, 0)
            cutoff.segment(center + limit.x * p, center + limit.x * q)
            for j in 0..<6 {
                let phi = Float.pi * Float(j) / 6
                let meridian = V(cos(phi), 0, -sin(phi))
                globe.segment(meridian * cos(a) + V(0, sin(a), 0),
                              meridian * cos(b) + V(0, sin(b), 0))
            }
        }
        let points = orbit.points.map { V(JuliaExplorerMath.onSphere($0)) }
        for (a,b) in zip(points, points.dropFirst()) { path.segment(a,b) }
        for (i,p) in points.enumerated() {
            if i == selection { selected.dot(p, 0.095) }
            else if i == 0 { seed.dot(p, 0.07) }
            else { path.dot(p, 0.045) }
        }
        return Self(layers: [globe, equator, cutoff, path, seed, selected], yaw: 0.7, tilt: -0.35)
    }

    private struct RotatableModel: View {
        let plot: SpatialPlot
        @State private var rotation = DiagramRotation()

        var body: some View {
            SpatialPlot(layers: plot.layers, yaw: plot.yaw + Float(rotation.yaw),
                        tilt: plot.tilt + Float(rotation.tilt))
                .modifier(RotateByDragging { rotation = rotation.dragged(by: $0) })
        }
    }

    static func signal(_ points: [V], rotation: Bool) -> Self {
        let colors: [UIColor] = [.systemCyan, .systemOrange, .systemMint]
        var layers = colors.map { Lines(color: $0, width: 0.021) }
        var frame = Lines(color: UIColor.white.withAlphaComponent(0.46), width: 0.007)
        let pose = rotation ? CycleSignal.rotation(points.last ?? .zero) : simd_quatf(real: 1, imag: .zero)
        // A rigid frame shows the actual composed pose, even when all
        // three angle signals are in phase and their raw plot is a line.
        for i in 0..<3 {
            var axis = V.zero
            axis[i] = 1
            for a: Float in [-0.44, 0.44] {
                for b: Float in [-0.44, 0.44] {
                    var mid = V.zero
                    mid[(i+1)%3] = a
                    mid[(i+2)%3] = b
                    frame.segment(pose.act(mid - axis*0.44), pose.act(mid + axis*0.44))
                }
            }
            let tip = pose.act(axis) * 0.93
            layers[i].segment(.zero, tip)
            layers[i].dot(tip, 0.06)
            if rotation {
                var trail = Lines(color: colors[i].withAlphaComponent(0.74), width: 0.009)
                var previous: V?
                for sample in points {
                    let next = CycleSignal.rotation(sample).act(axis) * 0.93
                    if let previous, simd_distance(previous, next) < 0.45 { trail.segment(previous, next) }
                    previous = next
                }
                layers.append(trail)
            }
        }
        if !rotation {
            let radius = points.reduce(Float(0.00001)) { max($0,simd_length($1)) }
            var trail = Lines(color: .white, width: 0.016)
            for (a,b) in zip(points, points.dropFirst()) { trail.segment(a/radius,b/radius) }
            if let p = points.last {
                trail.dot(p/radius,0.07)
                frame.segment(.zero,p/radius)
            }
            layers.append(trail)
        }
        return Self(layers: layers + [frame], yaw: 0.62, tilt: 0.36)
    }

    static func grid(_ grid: TransformGroupGrid, progress: Double, yaw: Double, tilt: Double) -> Self {
        let colors: [UIColor] = [.systemCyan, .systemOrange, .systemMint]
        var lines = colors.map { Lines(color: $0, width: grid.isDense ? 0.0035 : 0.006) }
        let input = TransformGroupGrid.input
        let scale = Float(grid.limit)
        if progress == 1, let p = grid.collapsedPoint {
            lines[0].dot(p/scale, 0.045)
        } else {
            // Skip over seams and poles. Join only adjacent samples of a single line.
            for start in stride(from: 0, to: input.count, by: SpatialLattice.samples) {
                let axis = SpatialLattice.family(at: start)
                var previous: V?
                for i in start..<(start+SpatialLattice.samples) {
                    let p = (input[i] + (grid.result[i]-input[i]) * Float(progress)) / scale
                    guard simd_length(p) <= 1.01 else { previous = nil; continue }
                    if let previous, simd_distance(previous,p) < 0.26 { lines[axis].segment(previous,p) }
                    previous = p
                }
            }
        }
        return Self(layers: lines, yaw: Float(0.4+yaw), tilt: Float(0.32+tilt))
    }

    static func cell(_ projection: CellProjection, mesh: CellMesh, yaw: Double, tilt: Double) -> Self {
        let points = projection.points.map { V($0) }
        var wire = Lines(color: .systemCyan, width: mesh.edges.count > 200 ? 0.002 : 0.006)
        var highlight = Lines(color: .systemYellow, width: 0.015)
        for (a,b) in mesh.edges { wire.segment(points[a], points[b]) }
        for (a,b) in projection.cellEdges { highlight.segment(points[a], points[b]) }
        for i in projection.cellVertices { highlight.dot(points[i],0.035) }
        var cell = Lines(color: UIColor.systemYellow.withAlphaComponent(0.28))
        for face in SpatialCellFaces.faces(vertices: projection.cellVertices, edges: projection.cellEdges) {
            cell.polygon(face.map { points[$0] })
        }
        return Self(layers: [wire,highlight,cell], yaw: Float(yaw), tilt: Float(tilt))
    }

    static func solid(_ solid: PlatonicSolid, rest: Double, rotation: DiagramRotation, tint: Color) -> Self {
        let mesh = solid.mesh
        let points = mesh.posed(rest: rest).map { V($0) }
        var surface = Lines(color: UIColor(tint).withAlphaComponent(0.64))
        var first = Lines(color: UIColor(tint))
        var wire = Lines(color: .white, width: 0.012)
        for (index, face) in mesh.faces.enumerated() {
            let polygon = face.map { points[$0] }
            if index == 0 { first.polygon(polygon) } else { surface.polygon(polygon) }
            for i in face.indices {
                wire.segment(polygon[i], polygon[(i+1)%face.count])
            }
        }
        wire.dot(points[0], 0.055)
        let yaw = solid == .tetrahedron || solid == .cube ? 0.88 : 0.33
        return Self(layers: [surface,first,wire], yaw: Float(rotation.yaw+yaw+(0.18-yaw)*rest),
                    tilt: Float(rotation.tilt+0.29))
    }
}

/// A single layer snapshot per diagram. Angle and window-size changes only
/// move the root entity. A detached model shares the existing mesh resources.
@MainActor @Observable
private final class SpatialModel {
    @ObservationIgnored private var source = [SpatialPlot.Lines]()
    @ObservationIgnored private var components = [ModelComponent]()
    private var revision = UUID().uuidString

    func update(_ layers: [SpatialPlot.Lines]) -> Bool {
        guard layers != source else { return false }
        source = layers
        components = layers.compactMap { $0.model() }
        revision = UUID().uuidString
        return true
    }

    func install(on root: Entity) {
        guard root.name != revision else { return }
        root.name = revision
        root.children.removeAll()
        for component in components {
            let child = ModelEntity()
            child.model = component
            root.addChild(child)
        }
    }
}

@MainActor @Observable
final class SpatialViewer {
    static let id = "spatial-diagram"
    fileprivate var model: SpatialModel?
    fileprivate var rotation = simd_quatf(real: 1, imag: .zero)
}

/// A volumetric scene lets the viewer move around the actual back and sides
/// of the model. Keep its orientation independent from the inline controls.
struct SpatialVolume: View {
    let viewer: SpatialViewer
    @State private var turn = CGSize.zero
    @GestureState private var delta = CGSize.zero

    var body: some View {
        let angle = CGSize(width: turn.width + delta.width, height: turn.height + delta.height)
        GeometryReader3D { proxy in
            RealityView { content in
                let root = Entity()
                root.components.set(InputTargetComponent())
                root.components.set(CollisionComponent(shapes: [.generateSphere(radius: 1)]))
                content.add(root)
            } update: { content in
                guard let root = content.entities.first, let model = viewer.model else { return }
                let bounds = content.convert(proxy.frame(in: .local), from: .local, to: .scene)
                let radius = min(bounds.extents.x, bounds.extents.y, bounds.extents.z) * 0.45
                root.position = bounds.center
                root.scale = SIMD3(repeating: radius)
                let x = simd_quatf(angle: Float(angle.height) * 0.009, axis: [1,0,0])
                let y = simd_quatf(angle: Float(angle.width) * 0.009, axis: [0,1,0])
                root.orientation = x * y * viewer.rotation
                model.install(on: root)
            }
            .gesture(DragGesture().targetedToAnyEntity()
                .updating($delta) { value, state, _ in state = value.gestureValue.translation }
                .onEnded { value in
                    turn.width += value.gestureValue.translation.width
                    turn.height += value.gestureValue.translation.height
                })
        }
        .onChange(of: viewer.model.map(ObjectIdentifier.init)) { turn = .zero }
        .onDisappear { viewer.model = nil }
    }
}
#endif
