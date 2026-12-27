#if os(macOS) || os(iOS)
import Foundation
import Testing
import simd
@testable import Threshold

@Suite("Eye-relative motion vectors")
struct ViewportMotionProjectionTests {
    private let projection = RenderPrecompute.makePerspectiveProjection(
        fovyRadians: .pi / 3, aspect: 16.0 / 9.0, nearZ: 0.01, farZ: 500)

    private var jittered: simd_float4x4 {
        RenderPrecompute.temporalProjection(projection, jitterPixels: SIMD2(0.375, -0.25),
                                            inputWidth: 1920, inputHeight: 1080)
    }

    private func pixel(_ clip: SIMD4<Float>) -> SIMD2<Float> {
        SIMD2(960 * clip.x / clip.w, -540 * clip.y / clip.w)
    }

    // Reproduce macMotionFragment's depth reconstruction and previous-minus-current motion.
    private func motion(_ history: ViewportRenderer.MotionProjection, at eye: SIMD4<Float>) -> SIMD2<Float> {
        let clip = jittered * eye
        let p = history.params
        let recovered = p.currentInvViewProj * (clip / clip.w)
        return pixel(p.previousViewProjNoJitter * recovered) - pixel(p.currentViewProjNoJitter * recovered)
    }

    @Test("Jitter on a stationary deep zoom yields zero motion, including on history reset")
    func stationary() {
        var history = ViewportRenderer.MotionProjection()
        var view = simd_float4x4(diagonal: SIMD4(65_536, 65_536, 65_536, 1))
        view.columns.3 = SIMD4(-65_536, 98_304, 131_072, 1)
        let point = SIMD4<Float>(0.65, -0.4, -2.237, 1)
        history.update(projection: projection, jitteredProjection: projection, modelView: view)
        history.update(projection: projection, jitteredProjection: jittered, modelView: view)
        #expect(simd_length(motion(history, at: point)) < 0.001)
        history.reset()
        history.update(projection: projection, jitteredProjection: jittered, modelView: matrix_identity_float4x4)
        #expect(simd_length(motion(history, at: point)) < 0.001)
    }

    @Test("Simultaneous scale, roll and pan preserve subpixel reprojection", arguments: [1, 4096, 65_536])
    func moving(scale: Int) {
        // Frame the same model-space anchor (1,1,1) in both views. The previous
        // pose rolls 90 degrees and offsets that anchor by a fraction of a unit.
        let s = Float(scale), old = 0.75 * s
        let previous = simd_float4x4(SIMD4(0, old, 0, 0), SIMD4(-old, 0, 0, 0),
                                     SIMD4(0, 0, old, 0), SIMD4(old + 0.125, -old, -old - 0.25, 1))
        var current = simd_float4x4(diagonal: SIMD4(s, s, s, 1))
        current.columns.3 = SIMD4(-s, -s, -s, 1)
        var history = ViewportRenderer.MotionProjection()
        history.update(projection: projection, jitteredProjection: projection, modelView: previous)
        history.update(projection: projection, jitteredProjection: jittered, modelView: current)
        let eye = SIMD4<Float>(0.2, 0.55, -2.237, 1)
        let oldEye = SIMD4<Float>(-0.75 * eye.y + 0.125, 0.75 * eye.x, 0.75 * eye.z - 0.25, 1)
        let expected = pixel(projection * oldEye) - pixel(projection * eye)
        #expect(simd_length(motion(history, at: eye) - expected) < 0.01)
    }

    private func repeatSettings() -> RenderSettings {
        let settings = RenderSettings()
        settings.withPersistenceSuppressed {
            settings.infiniteZoomEnabled = true
            settings.sphericalInversionMode = .off
            settings.sphereProjectionEnabled = false
        }
        return settings
    }

    @Test("Scale and Spiral Repeat reproject the same bar across both phase wraps")
    func repeatMotion() {
        let settings = repeatSettings()
        var view = matrix_identity_float4x4
        view.columns.3.z = -3
        for kind in [SpaceWarpKind.scaleRepeat, .spiralRepeat] {
            for sign: Float in [-1, 1] {
                settings.spaceWarpStack = [warpOp(kind, strength: kind == .spiralRepeat ? 25 : 1,
                                                  p1: 2, p2: sign > 0 ? 0.95 : 0.05,
                                                  axis: SIMD3(0, 0, 0.01))]
                // Where the rings begin does not change how the copies move.
                if kind == .spiralRepeat { settings.spaceWarpStack[0].p3 = 0.7 }
                settings.infiniteZoomRate = sign * logf(2)
                var history = ViewportRenderer.MotionProjection()
                history.update(projection: projection, jitteredProjection: projection, modelView: view,
                               repeatMotion: .init(settings.snapshot()))
                settings.interpolateToTargets(deltaTime: 0.1)
                let reset = history.update(projection: projection, jitteredProjection: jittered, modelView: view,
                                           repeatMotion: .init(settings.snapshot()))
                #expect(!reset)
                // A point on the positive X axis was one tenth of a cycle
                // away in the previous copy, even across the phase boundary.
                let angle: Float = kind == .spiralRepeat ? sign * 2.5 * .pi / 180 : 0
                let radius = 0.5 * exp2f(-sign * 0.1)
                let current = SIMD4<Float>(0.5, 0, -3, 1)
                let previous = SIMD4<Float>(radius * cosf(angle), radius * sinf(angle), -3, 1)
                let expected = pixel(projection * previous) - pixel(projection * current)
                #expect(simd_length(motion(history, at: current) - expected) < 0.01)
            }
        }
    }

    @Test("An incompatible repeat discards history instead of moving an unrelated copy")
    func repeatReset() {
        let settings = repeatSettings()
        settings.spaceWarpStack = [warpOp(.scaleRepeat, strength: 1, p1: 2)]
        var history = ViewportRenderer.MotionProjection()
        func resetRequested() -> Bool {
            history.update(projection: projection, jitteredProjection: jittered, modelView: matrix_identity_float4x4,
                           repeatMotion: .init(settings.snapshot()))
        }
        #expect(!resetRequested())
        settings.spaceWarpStack[0].p1 = 3
        #expect(resetRequested())
        #expect(!resetRequested())
        settings.spaceWarpStack[0].strength = 0.5
        #expect(resetRequested())
        #expect(!resetRequested())
        settings.spaceWarpStack[0].p2 += 0.1
        #expect(resetRequested())
        settings.spaceWarpStack[0].strength = 1
        settings.withPersistenceSuppressed { settings.sphericalInversionMode = .outwardIn }
        #expect(resetRequested())
        #expect(!resetRequested())
        settings.spaceWarpStack[0].p2 += 0.1
        #expect(resetRequested())
    }
}
#endif
