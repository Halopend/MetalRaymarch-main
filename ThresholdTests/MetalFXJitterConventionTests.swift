#if os(macOS) || os(iOS)
import simd
import Testing
@testable import Threshold

/// MetalFX temporal is told how far the sub-pixel jitter moved the rendered
/// content, in TEXTURE space (+x right, +y down, input pixels). The projection
/// offset must move the image by exactly that amount; when the x sign was mirrored,
/// history accumulated at the wrong sample positions and the upscale was
/// visibly softer (6-9 dB worse against a native-res TAA reference in the
/// benchmark harness's THRESHOLD_BENCHMARK_UPSCALE captures).
@Suite("MetalFX jitter convention")
struct MetalFXJitterConventionTests {
    /// Texture-space pixel position of a view-space point under `projection`.
    private func texturePixel(_ projection: simd_float4x4, _ point: SIMD3<Float>,
                              width: Float, height: Float) -> SIMD2<Float> {
        let clip = projection * SIMD4<Float>(point, 1)
        let ndc = SIMD2<Float>(clip.x, clip.y) / clip.w
        return SIMD2<Float>((ndc.x * 0.5 + 0.5) * width, (0.5 - ndc.y * 0.5) * height)
    }

    @Test("The projection offset moves content by the jitter MetalFX is told",
          arguments: [SIMD2<Float>(0.25, -0.375), SIMD2<Float>(-0.4375, 0.3888889)])
    func projectionMatchesReportedJitter(jitter: SIMD2<Float>) {
        let width = 960, height = 540
        let base = RenderPrecompute.makePerspectiveProjection(
            fovyRadians: .pi / 3, aspect: Float(width) / Float(height), nearZ: 0.01, farZ: 500)
        var jittered = base
        let offset = ViewportRenderer.projectionJitter(
            forTexturePixels: jitter, inputWidth: width, inputHeight: height)
        jittered.columns.2.x += offset.x
        jittered.columns.2.y += offset.y

        for point in [SIMD3<Float>(0.3, -0.2, -2), SIMD3<Float>(-1.5, 0.8, -7)] {
            let before = texturePixel(base, point, width: Float(width), height: Float(height))
            let after = texturePixel(jittered, point, width: Float(width), height: Float(height))
            let contentShift = after - before
            #expect(abs(contentShift.x - jitter.x) < 1e-3)
            #expect(abs(contentShift.y - jitter.y) < 1e-3)
        }
    }

    /// Temporal must not silently march more pixels than the user's Definition:
    /// iOS allows 0.10-0.33, below MetalFX temporal's 3× limit.
    @Test("Temporal serves only scales MetalFX supports exactly")
    func temporalOnlyAtSupportedScales() {
        // Mac floor (0.33) is rounding away from 1/3 and stays temporal.
        #expect(ViewportRenderer.temporalFitsRequestedScale(0.33, inputWidth: 634, inputHeight: 356))
        #expect(ViewportRenderer.temporalFitsRequestedScale(0.5, inputWidth: 960, inputHeight: 540))
        // iOS default (0.25) and minimum (0.10) go to the exact-size spatial/basic path.
        #expect(!ViewportRenderer.temporalFitsRequestedScale(0.25, inputWidth: 688, inputHeight: 516))
        #expect(!ViewportRenderer.temporalFitsRequestedScale(0.10, inputWidth: 275, inputHeight: 206))
        // A small window whose exact input is under MetalFX's minimum edge.
        #expect(!ViewportRenderer.temporalFitsRequestedScale(0.5, inputWidth: 300, inputHeight: 100))
    }
}
#endif
