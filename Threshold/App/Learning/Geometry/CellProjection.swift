import Foundation
import simd

enum CellFigure: Hashable, CaseIterable, Sendable {
    case regular(RegularPolychoron)
    case higher(RegularCellFamily, dimension: Int)

    // The viewer draws every edge. An 8-cube already has 1,024 of them.
    static let dimensions = 4...8
    static let allCases = dimensions.flatMap(choices)

    static func choices(in dimension: Int) -> [Self] {
        if dimension == 4 { return RegularPolychoron.allCases.map(Self.regular) }
        return RegularCellFamily.allCases.map { .higher($0, dimension: dimension) }
    }

    var dimension: Int {
        switch self {
        case .regular: 4
        case .higher(_, let dimension): dimension
        }
    }

    var family: RegularCellFamily? {
        switch self {
        case .regular(let shape): shape.family
        case .higher(let family, _): family
        }
    }

    func resized(to dimension: Int) -> Self {
        guard dimension != self.dimension else { return self }
        let target = family ?? .hypercube
        return Self.choices(in: dimension).first { $0.family == target }!
    }

    var mesh: CellMesh {
        switch self {
        case .regular(let shape): shape.mesh
        case .higher: Self.higherMeshes[self]!
        }
    }

    private static let higherMeshes: [Self: CellMesh] = {
        var meshes: [Self: CellMesh] = [:]
        for case let .higher(family, dimension) in allCases {
            meshes[.higher(family, dimension: dimension)] = family.makeMesh(dimension: dimension)
        }
        return meshes
    }()

    var solid: PlatonicSolid {
        switch self {
        case .regular(let shape): shape.cellShape
        case .higher(let family, _): family.solid
        }
    }
}

/// Keep the horizontal angle in the same degree range as the rotation slider.
struct DiagramRotation: Equatable {
    var horizontal = 0.0
    var vertical = 0.0

    var yaw: Double { horizontal * .pi / 180 }
    var tilt: Double { vertical * .pi / 180 }

    func dragged(by delta: CGSize) -> Self {
        func turned(_ degrees: Double, by points: CGFloat) -> Double {
            guard points != 0 else { return degrees }
            let value = (degrees + Double(points) * 0.75).truncatingRemainder(dividingBy: 360)
            return value < 0 ? value + 360 : value
        }
        return Self(horizontal: turned(horizontal, by: delta.width),
                    vertical: turned(vertical, by: delta.height))
    }
}

/// A plane is an unordered pair of coordinate axes. Always rotate from the
/// lower numbered axis toward the higher one for a positive angle.
struct CellPlane: Hashable, Sendable {
    let first: Int
    let second: Int

    init(_ first: Int, _ second: Int) {
        precondition(0 <= first && first < second)
        self.first = first
        self.second = second
    }

    static func choices(in dimension: Int) -> [Self] {
        (0..<dimension).flatMap { i in
            ((i + 1)..<dimension).map { j in Self(i, j) }
        }
    }

    /// Compose the rotation with the projection matrix once per frame.
    /// This computes B × R, so even an axis beyond W rotates before projection.
    func rotate(_ columns: inout [SIMD4<Double>], radians: Double) {
        let a = columns[first], b = columns[second]
        let c = cos(radians), s = sin(radians)
        columns[first] = a * c + b * s
        columns[second] = b * c - a * s
    }
}

struct CellProjection {
    let points: [SIMD3<Double>]
    let cellVertices: [Int]
    let cellEdges: [(Int, Int)]

    init(mesh: CellMesh, cell: Int, turns: [CellTurn]) {
        cellVertices = mesh.cells[cell]
        let members = Set(cellVertices)
        cellEdges = mesh.edges.filter { members.contains($0.0) && members.contains($0.1) }
        // Compose from right to left so native rotations apply in row order.
        var columns = mesh.basis
        for turn in turns.reversed() where turn.degrees != 0 {
            turn.plane.rotate(&columns, radians: turn.degrees * .pi / 180)
        }
        points = Self.project(mesh.vertices, onto: columns)
    }

    static func basis(dimension: Int) -> [SIMD4<Double>] {
        if dimension == 4 {
            return [[1, 0, 0, 0], [0, 1, 0, 0], [0, 0, 1, 0], [0, 0, 0, 1]]
        }
        // Four orthonormal rows of the type IV discrete sine transform.
        // All axes contribute, and the unrotated corners remain distinct.
        let n = Double(dimension)
        return (0..<dimension).map { i in
            let t = .pi * (Double(i) + 0.5) / (2 * n)
            return SIMD4(sin(3*t), sin(5*t), sin(7*t), sin(9*t)) * sqrt(2 / n)
        }
    }

    static func project(_ vertices: [[Double]], onto columns: [SIMD4<Double>]) -> [SIMD3<Double>] {
        // A slight camera tilt separates the poles of the fourth axis.
        let ct = cos(0.14), st = sin(0.14)
        let eye = 1.8
        let scale = sqrt(eye * eye - 1)
        return vertices.map { vertex in
            var v = SIMD4<Double>.zero
            for i in columns.indices { v += vertex[i] * columns[i] }
            let y = ct * v.y - st * v.w, depth = st * v.y + ct * v.w
            return SIMD3(v.x, y, v.z) * (scale / (eye - depth))
        }
    }
}
