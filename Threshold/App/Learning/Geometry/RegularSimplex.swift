/// Count the full group, including orientation-reversing symmetries.
/// Only a regular simplex permits every permutation of its vertices.
enum RegularSimplex: Int, CaseIterable {
    case point, segment, triangle, tetrahedron, fiveCell

    var vertices: Int { rawValue + 1 }
    var edges: Int { vertices * rawValue / 2 }
    var order: Int { (1...vertices).reduce(1, *) }
    var factors: String { (1...vertices).reversed().map(String.init).joined(separator: " × ") }
    var permutationGroup: String { ["S₁", "S₂", "S₃", "S₄", "S₅"][rawValue] }
    var reflectionGroup: String? { [nil, "A₁", "A₂", "A₃", "A₄"][rawValue] }
    static let letters = ["A", "B", "C", "D", "E"]
    var basicMirrors: Int { rawValue }
    var mirrorPlanes: Int { edges } // Each unordered pair of vertices determines a reflection.
}
