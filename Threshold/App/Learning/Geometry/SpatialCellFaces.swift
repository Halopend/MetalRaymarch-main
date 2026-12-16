/// The cells in the reader are convex regular polyhedra. Their shortest
/// edge cycles are exactly their faces. Recover them in the original graph
/// so that even an edge-on projected face keeps the right connectivity.
enum SpatialCellFaces {
    static func faces(vertices: [Int], edges: [(Int, Int)]) -> [[Int]] {
        // Euler's formula gives F. Each edge contributes two face sides.
        let faceCount = 2 + edges.count - vertices.count
        guard faceCount > 0 else { return [] }
        let count = edges.count * 2 / faceCount
        guard (3...5).contains(count) else { return [] }
        var adjacent = [Int: [Int]]()
        for (a, b) in edges {
            adjacent[a, default: []].append(b)
            adjacent[b, default: []].append(a)
        }
        var result = [[Int]]()
        for first in vertices {
            var path = [first]
            func walk(_ current: Int) {
                let neighbours = adjacent[current] ?? []
                if path.count == count {
                    if neighbours.contains(first), path[1] < current { result.append(path) }
                    return
                }
                for next in neighbours where next > first && !path.contains(next) {
                    path.append(next)
                    walk(next)
                    path.removeLast()
                }
            }
            walk(first)
        }
        return result
    }
}
