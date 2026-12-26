import Foundation
import simd

public extension Scene {
    /// The scene part of the way to `target`, so that a changed value glides instead of jumping. Only values move:
    /// a node whose structure differs, or that is new, is the target's at once.
    /// - Parameter share: how much of the way, from 0 to 1.
    func moved(toward target: Scene, share: Float) -> Scene {
        var next = target; let old = Dictionary(nodes.map { ($0.id, $0) }) { a, _ in a }
        for i in next.nodes.indices { if let from = old[next.nodes[i].id] { next.nodes[i] = from.moved(toward: next.nodes[i], share: share) } }
        next.ambient = eased(ambient, target.ambient, share)
        let toLight = eased(light, target.light, share); next.light = toLight == target.light || simd_length(toLight) < 1e-3 ? target.light : simd_normalize(toLight)
        return next
    }

    /// How much of the way to go in `seconds` for a change that takes about `duration` to look finished.
    static func share(of seconds: Double, duration: Double) -> Float { duration > 0 ? Float(1 - exp(-3 * max(seconds, 0) / duration)) : 1 }
}

/// Ends on the target exactly, so a scene that has settled is still.
private func eased(_ a: Float, _ b: Float, _ share: Float) -> Float { abs(b - a) <= 1e-4 * max(abs(b), 1) || share >= 1 ? b : a + (b - a) * share }
private func eased(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ share: Float) -> SIMD3<Float> { SIMD3(eased(a.x, b.x, share), eased(a.y, b.y, share), eased(a.z, b.z, share)) }
private func eased(_ a: [Float], _ b: [Float], _ share: Float) -> [Float] { a.count == b.count ? zip(a, b).map { eased($0, $1, share) } : b }
private func eased(_ a: [(Int, Int, Float)], _ b: [(Int, Int, Float)], _ share: Float) -> [(Int, Int, Float)] {
    a.count == b.count ? zip(a, b).map { $0.0 == $1.0 && $0.1 == $1.1 ? ($1.0, $1.1, eased($0.2, $1.2, share)) : $1 } : b
}

private extension Node {
    func moved(toward target: Node, share: Float) -> Node {
        var next = target; let a = placement, b = target.placement
        next.placement.position = eased(a.position, b.position, share); next.placement.scale = eased(a.scale, b.scale, share)
        next.placement.rotation = simd_length((a.rotation - b.rotation).vector) < 1e-4 ? b.rotation : simd_slerp(a.rotation, b.rotation, share)
        next.color = eased(color, target.color, share)
        for (k, to) in target.levelColors { next.levelColors[k] = eased(levelColors[k] ?? color, to, share) }
        if transforms.count == target.transforms.count { for i in transforms.indices { next.transforms[i].amount = eased(transforms[i].amount, target.transforms[i].amount, share) } }
        switch (content, target.content) {
        case (.cubeRepeat(let from), .cubeRepeat(var to)) where from.shape == to.shape && from.levels == to.levels && from.dimension == to.dimension:
            to.ratio = eased(from.ratio, to.ratio, share); to.site = eased(from.site, to.site, share)
            to.sliceTurns = eased(from.sliceTurns, to.sliceTurns, share); to.sliceOffset = eased(from.sliceOffset, to.sliceOffset, share); next.content = .cubeRepeat(to)
        case (.solid(let from), .solid(var to)) where from.normals == to.normals:
            to.sliceTurns = eased(from.sliceTurns, to.sliceTurns, share); to.sliceOffset = eased(from.sliceOffset, to.sliceOffset, share); next.content = .solid(to)
        case (.polytopeRepeat(let from), .polytopeRepeat(var to)) where from.levels.map(\.group) == to.levels.map(\.group) && from.levels.map(\.corner) == to.levels.map(\.corner):
            for i in to.levels.indices { let l = from.levels[i]
                to.levels[i].distance = eased(l.distance, to.levels[i].distance, share); to.levels[i].ratio = eased(l.ratio, to.levels[i].ratio, share)
                to.levels[i].turn = eased(l.turn, to.levels[i].turn, share); to.levels[i].tilt = eased(l.tilt, to.levels[i].tilt, share)
            }
            to.sliceTurns = eased(from.sliceTurns, to.sliceTurns, share); to.sliceOffset = eased(from.sliceOffset, to.sliceOffset, share); next.content = .polytopeRepeat(to)
        case (.formula(let from), .formula(var to)) where from.function == to.function && from.values.count == to.values.count:
            // From one whole number to another is a count, a switch or a choice, with nothing in between.
            to.values = zip(from.values, to.values).map { $0 == $0.rounded() && $1 == $1.rounded() ? $1 : eased($0, $1, share) }
            to.container = eased(from.container, to.container, share); to.step = min(from.step, to.step); next.content = .formula(to)
        default: break
        }
        return next
    }
}
