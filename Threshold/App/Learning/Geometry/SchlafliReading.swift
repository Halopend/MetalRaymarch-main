/// A symmetry group can belong to two different solids. Keep the orders
/// in sequence when interpreting the symbol, including the fixed space cut.
struct SchlafliReading: Equatable {
    let p: Int
    let q: Int
    let r: Int?
    let solid: PlatonicSolid?

    init(_ op: SpaceWarpOpValue) {
        let orders = TransformGuideArt.coxeterOrders(op)
        p = orders.p
        q = orders.q
        solid = PlatonicSolid(p: p, q: q)
        let requested = Int(op.axis.x.rounded())
        r = op.kind == .coxeter && coxeterHoneycombOrders(p: p, q: q).contains(requested) ? requested : nil
    }

    var symbol: String { "{\(p),\(q)" + (r.map { ",\($0)" } ?? "") + "}" }

    enum Pattern: Equatable {
        case solid(PlatonicSolid)
        case honeycomb(cell: PlatonicSolid, aroundEdge: Int)
        case dihedral
        case euclideanTiling
        case hyperbolicTiling
    }

    var pattern: Pattern {
        if let solid {
            if let r { return .honeycomb(cell: solid, aroundEdge: r) }
            return .solid(solid)
        }
        if p == 2 || q == 2 { return .dihedral }
        // The mirrors meet at π/p, π/q and π/2. An angle sum of π
        // gives a flat triangle, which is equivalent to pq = 2(p + q).
        return p * q == 2 * (p + q) ? .euclideanTiling : .hyperbolicTiling
    }
}
