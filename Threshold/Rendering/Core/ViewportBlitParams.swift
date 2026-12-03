import simd

/// Mirrors the blit parameters in Shaders.metal. Edge detection is deferred to
/// the full-resolution MetalFX resolve so its outline is measured in output
/// pixels instead of being enlarged with the low-resolution source image.
struct ViewportBlitParams {
    /// x = enabled window radius (0 means off), y = strength,
    /// z = threshold, w = softness.
    var edge: SIMD4<Float> = .zero
    /// x = enabled, y = blend amount, z = kernel dimension, w = reserved.
    var convolution: SIMD4<Float> = .zero
    var kernel0: SIMD4<Float> = .zero
    var kernel1: SIMD4<Float> = .zero
    var kernel2: SIMD4<Float> = .zero
    var kernel3: SIMD4<Float> = .zero
    var kernel4: SIMD4<Float> = .zero
    var kernel5: SIMD4<Float> = .zero
    var kernel6: SIMD4<Float> = .zero

    /// Packs up to 25 row-major weights; missing entries are zero. No allocation:
    /// this runs every frame while a convolution is active.
    mutating func setKernel(_ values: [Float]) {
        func w(_ i: Int) -> Float { i < values.count ? values[i] : 0 }
        kernel0 = SIMD4(w(0), w(1), w(2), w(3))
        kernel1 = SIMD4(w(4), w(5), w(6), w(7))
        kernel2 = SIMD4(w(8), w(9), w(10), w(11))
        kernel3 = SIMD4(w(12), w(13), w(14), w(15))
        kernel4 = SIMD4(w(16), w(17), w(18), w(19))
        kernel5 = SIMD4(w(20), w(21), w(22), w(23))
        kernel6 = SIMD4(w(24), 0, 0, 0)
    }
}

/// Remembers the last parsed convolution kernel. `ConvolutionEffect.parsedKernel`
/// parses the kernel text on every access, and the viewport reads it several
/// times a frame; the text only changes when the user edits it.
struct ConvolutionKernelCache {
    private var text: String?
    private var size = 0
    private var parsed = ConvolutionEffect.ParsedKernel()

    /// The parsed kernel when `effect` is active (same rule as `isActive`), else nil.
    mutating func activeKernel(for effect: ConvolutionEffect) -> ConvolutionEffect.ParsedKernel? {
        guard effect.enabled, effect.strength > ConvolutionEffect.activationEpsilon else { return nil }
        if text != effect.kernelText || size != effect.kernelSize {
            text = effect.kernelText
            size = effect.kernelSize
            parsed = effect.parsedKernel
        }
        return parsed.isValid ? parsed : nil
    }
}
