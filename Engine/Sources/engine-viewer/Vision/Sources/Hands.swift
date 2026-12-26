import SwiftUI
import VerifiedEngine
import simd

/// Pinches in the immersive space: one moves the scene, two also resize it.
@MainActor final class Hands {
    private let shared: Shared
    private var held: [SpatialEventCollection.Event.ID: SIMD3<Float>] = [:]
    init(_ shared: Shared) { self.shared = shared }

    func moved(_ events: SpatialEventCollection) {
        var now = held
        for event in events {
            guard event.phase == .active, let pose = event.inputDevicePose else { now[event.id] = nil; continue }
            now[event.id] = SIMD3<Float>(pose.pose3D.position.vector)
        }
        // Only hands that held it before and hold it now. One that has just come or gone would make it jump.
        let both = held.keys.filter { now[$0] != nil }, old = held; held = now
        let count = now.count; shared.hold { $0.hold(count) }
        guard both.count == now.count || both.count == 1 else { return }
        switch both.count {
        case 1 where now.count == 1:
            let from = old[both[0]]!, to = now[both[0]]!
            shared.hold { $0.move { $0.drag(from: from, to: to, reach: 2) } }   // an arm is short, and scenes are large
        case 2:
            let from = (old[both[0]]!, old[both[1]]!), to = (now[both[0]]!, now[both[1]]!)
            shared.hold { $0.move { $0.pinch(from: from, to: to) } }
        default: break
        }
    }
}
