import CoreGraphics

/// Slots are fixed on the drawing. Each one holds the index of a vertex label.
/// A transposition is a reflection, so only show the two endpoint arrangements.
struct SimplexExchange {
    let dimension: Int
    private(set) var labels: [Int]
    private(set) var first: Int?
    private(set) var exchanged: (a: Int, b: Int)?

    init(dimension: Int) {
        self.dimension = dimension
        labels = Array(0...dimension)
    }

    /// Mirror M₁ always swaps slots zero and one. Their occupants change
    /// as the learner composes reflections.
    var generators: Range<Int> { 0..<dimension }

    func generatorLabels(_ index: Int) -> (Int, Int) {
        (labels[index], labels[index + 1])
    }

    mutating func reflect(_ index: Int) {
        swap(index, index + 1)
    }

    mutating func choose(_ slot: Int) {
        guard dimension > 0 else { return }
        if let first {
            swap(first, slot)
        } else {
            exchanged = nil
            first = slot
        }
    }

    private mutating func swap(_ a: Int, _ b: Int) {
        first = nil
        exchanged = a == b ? nil : (a, b)
        labels.swapAt(a, b)
    }

    var isAtStart: Bool {
        first == nil && exchanged == nil && labels.elementsEqual(0...dimension)
    }

    /// A reflection fixes the midpoint of the swapped edge and every
    /// other corner. Together they give the slice of the simplex lying
    /// in the mirror. Our linear projections preserve the midpoint.
    func mirrorSection(in points: [CGPoint]) -> [CGPoint] {
        guard let (a, b) = exchanged else { return [] }
        let midpoint = CGPoint(x: (points[a].x + points[b].x) / 2,
                               y: (points[a].y + points[b].y) / 2)
        return [midpoint] + points.indices.filter { $0 != a && $0 != b }.map { points[$0] }
    }

    func points(in size: CGSize, margin: CGFloat = 24) -> [CGPoint] {
        let centre = CGPoint(x: size.width / 2, y: size.height / 2)
        let width = max(0, size.width - 2 * margin)
        let height = max(0, size.height - 2 * margin)
        if dimension == 0 { return [centre] }
        if dimension == 1 {
            let half = min(width / 2, 88)
            return [CGPoint(x: centre.x - half, y: centre.y), CGPoint(x: centre.x + half, y: centre.y)]
        }
        if dimension == 3 {
            // Project the opposite edges of a regular tetrahedron. Tip the
            // nearer vertical edge up, leaving the rear crossbar visible.
            let tilt: CGFloat = 0.3
            let half = min(width / 2, height / (2 * cos(tilt)))
            let y = half * cos(tilt)
            let offset = half * sqrt(2) * sin(tilt)
            return [CGPoint(x: centre.x, y: centre.y - y),
                    CGPoint(x: centre.x + half, y: centre.y + offset),
                    CGPoint(x: centre.x, y: centre.y + y),
                    CGPoint(x: centre.x - half, y: centre.y + offset)]
        }
        // The Coxeter-plane projection of the 5-cell has a regular pentagon
        // for its outline. All ten edges, including the diagonals, remain.
        let n = CGFloat(labels.count)
        let radius = min(width / 2, height / (1 + cos(.pi / n)))
        let y = centre.y - radius * (1 + cos(.pi / n)) / 2 + radius
        return labels.indices.map { i in
            let angle = CGFloat(i) * 2 * .pi / n
            return CGPoint(x: centre.x + radius * sin(angle), y: y - radius * cos(angle))
        }
    }
}
