import Foundation
import Testing
import VerifiedEngine
import simd
@testable import Threshold

@Suite("Kaleidoscope as mirrors in space")
struct HeadMirrorsTests {
    static let heads = [
        HeadMirrors.Head(centre: SIMD3(0.4, 1.6, 3), axis: SIMD3(0, 0, -1), right: SIMD3(1, 0, 0)),
        HeadMirrors.Head(centre: SIMD3(-1, 0.2, 0.5), axis: simd_quatf(angle: -1.4, axis: SIMD3(1, 0, 0)).act(SIMD3(0, 0, -2)), right: SIMD3(2, 0, 0)),
        HeadMirrors.Head(centre: .zero, axis: SIMD3(0.7, 0.3, -0.6), right: simd_quatf(angle: 0.8, axis: SIMD3(0.3, 1, 0.2)).act(SIMD3(1, 0, 0))),
    ]

    /// From the head's middle the mirrors must show what the filter shows, so one place in the view is followed both ways.
    @Test("The mirrors keep the wedge that the filter keeps", arguments: 3...12, 0..<3)
    func matchesFilter(segments: Int, pose: Int) throws {
        var settings = CustomFilterSettings(effect: BundledFilterEffects.kaleidoscope)
        settings.setValue(Float(segments), at: 0); settings.setValue(25, at: 1); settings.setValue(40, at: 2); settings.amount = 0.8
        let head = Self.heads[pose], time: Float = 1.5, m = HeadMirrors.mirrors(settings, head: head, time: time)
        #expect(m.count == segments && m.strength == 0.8 && m.centre == head.centre)
        let axis = simd_normalize(m.axis), right = simd_normalize(head.right - simd_dot(head.right, axis) * axis), down = simd_cross(axis, right), across = simd_cross(axis, m.start)
        let turn = (25 + 40 * time) * Float.pi / 180, wedge = 2 * Float.pi / Float(segments)
        for k in 0..<40 {
            let angle = 0.1 + Float(k) * 0.157
            // The filter's own lines.
            var kept = angle - turn; kept -= wedge * (kept / wedge).rounded(.down); kept = min(kept, wedge - kept) + turn
            let shown = cos(kept) * right + sin(kept) * down
            // In the slice: from `start`, half a wedge towards axis x start.
            let place = atan2(simd_dot(shown, across), simd_dot(shown, m.start))
            #expect(place > -1e-3 && place < .pi / Float(segments) + 1e-3)
        }
    }

    @Test("Mirrors that stay keep the pose they were given, until they follow again or another scene loads")
    func stay() {
        var settings = CustomFilterSettings(effect: BundledFilterEffects.kaleidoscope), held: HeadMirrors.Held?
        func pose(_ x: Float) -> simd_float4x4 { var m = matrix_identity_float4x4; m[3].x = x; return m }
        func stands(_ x: Float, scene: UInt64 = 1) -> Float { HeadMirrors.pose(settings, now: pose(x), scene: scene, held: &held)[3].x }
        #expect(stands(1) == 1 && stands(2) == 2 && held == nil)
        settings.setValue(1, at: LightingConfig.kaleidoscopeStaysIndex)
        #expect(stands(3) == 3 && stands(4) == 3 && stands(5) == 3)
        #expect(stands(6, scene: 2) == 6 && stands(7, scene: 2) == 6)
        settings.setValue(0, at: LightingConfig.kaleidoscopeStaysIndex)
        #expect(stands(8, scene: 2) == 8 && held == nil)
    }

    @Test("Only the first Kaleidoscope layer moves, and the others stay")
    func movesOneLayer() {
        var snapshot = RenderSettings().snapshot(); let layer = PostFilterLayer(filter: .custom(CustomFilterSettings(effect: BundledFilterEffects.kaleidoscope)))
        let other = PostFilterLayer(filter: .custom(CustomFilterSettings(effect: BundledFilterEffects.posterize)))
        snapshot.filterLayers = [other, layer, layer]; snapshot.moveKaleidoscopeIntoSpace()
        #expect(snapshot.filterLayers == [other, layer] && snapshot.headMirrors == layer.custom)
        snapshot.filterLayers = [other]; snapshot.headMirrors = nil; snapshot.moveKaleidoscopeIntoSpace()
        #expect(snapshot.filterLayers == [other] && snapshot.headMirrors == nil)
    }
}
