import simd

/// Mirrors the blit parameters in Shaders.metal. Edge detection is deferred to
/// the full-resolution pass after an upscale (the MetalFX resolve, or Vision
/// Pro's physical-pixel pass) so its outline is measured in display pixels
/// instead of being enlarged with the low-resolution source image.
struct ViewportBlitParams {
    /// `edge` for a scene's outline, whether or not it is enabled.
    static func edge(_ scheme: ColorSchemeParams, enabled: Bool) -> SIMD4<Float> {
        SIMD4(enabled ? Float(max(1, min(3, scheme.edgeDetectionWindowRadius))) : 0,
              scheme.edgeDetectionStrength, scheme.edgeDetectionThreshold, scheme.edgeDetectionSoftness)
    }

    /// x = enabled window radius (0 means off), y = strength,
    /// z = threshold, w = softness.
    var edge: SIMD4<Float> = .zero
    /// x = enabled, y = blend amount, z = kernel dimension, w = mono edge smoothing.
    var convolution: SIMD4<Float> = .zero
    var kernel0: SIMD4<Float> = .zero
    var kernel1: SIMD4<Float> = .zero
    var kernel2: SIMD4<Float> = .zero
    var kernel3: SIMD4<Float> = .zero
    var kernel4: SIMD4<Float> = .zero
    var kernel5: SIMD4<Float> = .zero
    var kernel6: SIMD4<Float> = .zero

    // Slot 33 follows the 25 convolution coefficients in the shared buffer.
    var edgeAA: Float {
        get { kernel6.y }
        set { kernel6.y = newValue }
    }

    /// The scene's uniforms for a frame whose outline a later pass draws.
    /// The tuning values go too: the scene no longer reads them, and left in
    /// they would rebuild its baked pipeline whenever one is edited.
    static func omittingEdge(_ scheme: ColorSchemeParams) -> ColorSchemeParams {
        var scheme = scheme
        scheme.edgeDetectionEnabled = 0
        scheme.edgeDetectionStrength = 0
        scheme.edgeDetectionThreshold = 0
        scheme.edgeDetectionSoftness = 0
        scheme.edgeDetectionWindowRadius = 1
        return scheme
    }

    mutating func setKernel(_ values: [Float]) {
        let padded = Array(values.prefix(25)) + Array(repeating: 0, count: max(0, 25 - values.count))
        kernel0 = SIMD4(padded[0], padded[1], padded[2], padded[3])
        kernel1 = SIMD4(padded[4], padded[5], padded[6], padded[7])
        kernel2 = SIMD4(padded[8], padded[9], padded[10], padded[11])
        kernel3 = SIMD4(padded[12], padded[13], padded[14], padded[15])
        kernel4 = SIMD4(padded[16], padded[17], padded[18], padded[19])
        kernel5 = SIMD4(padded[20], padded[21], padded[22], padded[23])
        kernel6.x = padded[24]
    }
}

extension ViewportBlitParams {
    /// The blit parameters for one Post Processing layer drawn as its own
    /// pass. Kernels the fixed parameters can't hold (larger than 5×5,
    /// brightest/darkest, Difference of Gaussians) use the tap-list pass
    /// instead, so they leave these empty.
    static func layer(_ layer: PostFilterLayer) -> ViewportBlitParams {
        var params = ViewportBlitParams()
        switch layer.filter {
        case .edgeDetection(let effect):
            guard effect.isActive else { break }
            params.edge = SIMD4(Float(max(1, min(3, effect.windowRadius))) * effect.sampleSpacing,
                                effect.strength, effect.threshold, effect.softness)
            params.convolution.w = effect.smoothing
            params.edgeAA = effect.antiAliasing
        case .convolution(let effect):
            guard effect.isActive, !effect.usesTapList else { break }
            let kernel = effect.parsedKernel
            guard kernel.isValid else { break }
            params.convolution = SIMD4(1, effect.strength, Float(kernel.size), 0)
            params.setKernel(effect.resolvedWeights)
        case .custom:
            // Drawn by its own pipeline (CustomFilterPipelines).
            break
        }
        return params
    }
}
