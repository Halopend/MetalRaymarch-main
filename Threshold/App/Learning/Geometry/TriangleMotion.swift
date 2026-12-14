/// Vertex slots are numbered clockwise from the top of the triangle.
/// A reflection fixes one slot and exchanges the other two.
enum TriangleMotion: CaseIterable {
    case identity, turn, twice, flipA, flipB, flipC

    var fixedSlot: Int? {
        switch self {
        case .flipA: 0
        case .flipB: 1
        case .flipC: 2
        default: nil
        }
    }

    var labels: [Int] {
        if let fixedSlot { return (0..<3).map { (2 * fixedSlot + 3 - $0) % 3 } }
        let steps = self == .identity ? 0 : self == .turn ? 1 : 2
        return (0..<3).map { ($0 + 3 - steps) % 3 }
    }

    static let letters = RegularSimplex.letters
}
