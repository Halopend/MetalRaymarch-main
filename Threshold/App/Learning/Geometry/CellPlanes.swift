import Foundation

struct CellTurn: Sendable {
    let plane: CellPlane
    let degrees: Double
}

/// Row order determines composition. Each plane owns its clock, even when
/// exchanged with another row. The first two rows also receive drag input.
struct CellPlanes: Equatable, Sendable {
    let choices: [CellPlane]
    private(set) var order: [CellPlane]
    private var clocks: [CellPlane: PlanePlayback] = [:]

    init(dimension: Int) {
        choices = CellPlane.choices(in: dimension)
        order = [CellPlane(0, dimension - 1), CellPlane(1, dimension - 1)]
    }

    var horizontal: CellPlane { order[0] }
    var vertical: CellPlane { order[1] }
    var unused: [CellPlane] { choices.filter { !order.contains($0) } }
    var isPlaying: Bool { order.contains { self[$0].isPlaying } }
    var allPlaying: Bool { order.allSatisfy { self[$0].isPlaying } }

    subscript(plane: CellPlane) -> PlanePlayback {
        get { clocks[plane] ?? PlanePlayback() }
        set { clocks[plane] = newValue }
    }

    mutating func add(_ plane: CellPlane) {
        guard choices.contains(plane), !order.contains(plane) else { return }
        order.append(plane)
    }

    mutating func remove(_ plane: CellPlane) {
        guard let index = order.firstIndex(of: plane), index >= 2 else { return }
        order.remove(at: index)
        clocks.removeValue(forKey: plane)
    }

    mutating func replace(_ plane: CellPlane, with next: CellPlane, at time: TimeInterval) {
        guard let index = order.firstIndex(of: plane), choices.contains(next), next != plane else { return }
        if let other = order.firstIndex(of: next) {
            order.swapAt(index, other)
        } else {
            // Keep the old plane's settings for a later comparison, frozen
            // at the point it was taken out of the drawing.
            if self[plane].isPlaying { self[plane].setPlaying(false, at: time) }
            order[index] = next
        }
    }

    func turns(at time: TimeInterval) -> [CellTurn] {
        order.map { CellTurn(plane: $0, degrees: self[$0].angle(at: time)) }
    }

    mutating func drag(by delta: CGSize, at time: TimeInterval) {
        let start = DiagramRotation(horizontal: self[horizontal].angle(at: time),
                                    vertical: self[vertical].angle(at: time))
        let result = start.dragged(by: delta)
        if delta.width != 0 { self[horizontal].seek(result.horizontal, at: time) }
        if delta.height != 0 { self[vertical].seek(result.vertical, at: time) }
    }

    mutating func play(at time: TimeInterval) {
        for plane in order where !self[plane].isPlaying {
            self[plane].setPlaying(true, at: time)
        }
    }

    mutating func pause(at time: TimeInterval) {
        for plane in order where self[plane].isPlaying {
            self[plane].setPlaying(false, at: time)
        }
    }

    mutating func reset() {
        for plane in clocks.keys { clocks[plane]?.reset() }
    }
}
