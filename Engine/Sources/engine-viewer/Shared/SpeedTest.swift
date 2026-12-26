import Foundation
import SwiftUI
import VerifiedEngine
import simd

/// The scenes that must work, always from the same view and at the same size, so that numbers from two builds, or a Mac and
/// a headset, can be set side by side. It draws both eyes without showing them, one frame straight after another. Every
/// scene pulses a little, as with music, so no frame can be kept.
enum SpeedTest {
    static let scenes = ["Dancing Math", "Reap x2", "Clowning Around", "A Space Ring Odyssey", "Start", "Tuned", "Tunnel", "Mandala"]
    /// Pixels of one eye: what a Vision Pro asked for, but evenly spread.
    static let size = SIMD2(2048, 1984)
    /// Two eyes have this long at 90 frames a second.
    static let goal = 1000.0 / 90

    /// GPU milliseconds for both eyes. nil where the scene could not be drawn.
    struct Row: Identifiable, Sendable { let id: String; var whole: Double?, noShadows: Double?, half: Double?, problem: String? }

    static func run(_ files: [SceneFile], device: MTLDevice, row: @Sendable (Row) -> Void) {
        for name in scenes {
            guard let file = files.first(where: { $0.name == name }) else { row(Row(id: name, problem: "not found")); continue }
            do {
                let renderer = try Renderer(device: device); renderer.keepsFrames = false
                func time(shadows: Bool, share: Int) throws -> Double {
                    var times: [Double] = []
                    for i in 0..<20 {
                        var scene = file.scene; for k in scene.nodes.indices { scene.nodes[k].placement.scale *= 1 + 0.01 * sin(Float(i) * 0.7) }
                        let views = [Float(-0.032), 0.032].map { side in
                            var camera = file.camera; camera.fieldOfView = 1.6; camera.eye.x += side; camera.target.x += side
                            var view = EyeView(camera, width: size.x / share, height: size.y / share); view.viewer = file.camera.eye; return view
                        }
                        times.append(try renderer.render(scene, views: views, options: .init(castsShadows: shadows)).total)
                    }
                    return times.min()!   // whatever else the GPU was doing only adds to the others
                }
                row(Row(id: name, whole: try time(shadows: true, share: 1), noShadows: try time(shadows: false, share: 1), half: try time(shadows: true, share: 2)))
            } catch { row(Row(id: name, problem: error.localizedDescription)) }
        }
    }

    static func line(_ r: Row) -> String {
        let name = r.id.padding(toLength: 22, withPad: " ", startingAt: 0)
        guard let whole = r.whole, let none = r.noShadows, let half = r.half else { return name + (r.problem ?? "") }
        return name + String(format: "%7.1f ms   no shadows %6.1f   half size %6.1f", whole, none, half)
    }
}
