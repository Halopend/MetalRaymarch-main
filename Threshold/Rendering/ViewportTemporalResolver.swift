#if os(macOS) || os(iOS)
import Foundation
import Metal
import simd

/// Mirrors `TemporalResolveParams` in Shaders/Temporal/TemporalResolve.h.
struct ViewportTemporalResolveParams {
    /// xy = jitter in input pixels (texture space), zw = input size.
    var jitterAndInput: SIMD4<Float> = .zero
    /// xy = output size, z = history valid, w = clip gamma.
    var outputAndState: SIMD4<Float> = .zero
    /// x = minimum blend, y = maximum blend, z = kernel sharpness,
    /// w = confidence falloff.
    var tuning: SIMD4<Float> = .zero
}

/// Threshold's own temporal accumulate-and-upscale resolve for the Mac/iOS
/// viewport (shader: `temporalResolveFragment`). It owns an exact-size
/// low-resolution color/depth/motion set and two full-resolution history
/// textures that ping-pong: each frame reads one and writes the other, and the
/// written one is what the blit presents.
///
/// Compared with `ViewportTemporalUpscaler` (MetalFX) there is no scaler to
/// build, no 3× limit and no minimum input size, and the history lives in
/// OUTPUT space, so a Render Quality change keeps it. Render-thread only.
final class ViewportTemporalResolver {
    /// Blend and clip constants. `THRESHOLD_TEMPORAL_RESOLVE_TUNING=
    /// minBlend,maxBlend,kernel,falloff,gamma,jitterSign` overrides them for harness A/Bs.
    struct Tuning {
        // Defaults from the 2026-11-29 harness sweep (1080p f16, Twilight
        // Mandelbox and Pseudo Knightyan, still and 0.2°/frame orbit): a sharp
        // kernel and full trust in a sample that lands on the pixel help
        // everywhere; a tight clip and a higher floor cost ~0.5 dB still but
        // gain ~0.5-1 dB in motion.
        var minBlend: Float = 0.1
        var maxBlend: Float = 1.0
        var kernelSharpness: Float = 6.0
        var confidenceFalloff: Float = 4.0
        var clipGamma: Float = 1.0
        /// Harness-only: -1 flips the jitter the shader is told (sign A/B).
        var jitterSign: Float = 1

        static let current: Tuning = {
            var tuning = Tuning()
            guard let spec = ProcessInfo.processInfo.environment["THRESHOLD_TEMPORAL_RESOLVE_TUNING"] else {
                return tuning
            }
            let values = spec.split(separator: ",").map { Float($0) }
            if values.count > 0, let v = values[0] { tuning.minBlend = v }
            if values.count > 1, let v = values[1] { tuning.maxBlend = v }
            if values.count > 2, let v = values[2] { tuning.kernelSharpness = v }
            if values.count > 3, let v = values[3] { tuning.confidenceFalloff = v }
            if values.count > 4, let v = values[4] { tuning.clipGamma = v }
            if values.count > 5, let v = values[5] { tuning.jitterSign = v }
            return tuning
        }()
    }

    private let device: MTLDevice
    private let colorFormat: MTLPixelFormat
    private let depthFormat: MTLPixelFormat
    /// Built on first use: the resolve is opt-in, so launch does not pay for it.
    private lazy var pipeline: MTLRenderPipelineState? = Self.buildPipeline(device: device,
                                                                           colorFormat: colorFormat)

    private(set) var colorTexture: MTLTexture?
    private(set) var depthTexture: MTLTexture?
    private(set) var motionTexture: MTLTexture?
    private var history: [MTLTexture] = []
    /// Index of the history texture this frame WRITES.
    private var writeIndex = 0
    /// False until a frame has been resolved into the history being read.
    private var historyValid = false

    init(device: MTLDevice, colorFormat: MTLPixelFormat, depthFormat: MTLPixelFormat) {
        self.device = device
        self.colorFormat = colorFormat
        self.depthFormat = depthFormat
    }

    /// The full-resolution texture this frame resolves into (blit source).
    var outputTexture: MTLTexture? { history.indices.contains(writeIndex) ? history[writeIndex] : nil }

    /// Allocates (or reuses) the targets for these sizes. Returns false when a
    /// texture or the pipeline is unavailable; the caller then uses basic.
    func prepare(inputWidth: Int, inputHeight: Int, outputWidth: Int, outputHeight: Int) -> Bool {
        guard inputWidth > 0, inputHeight > 0, outputWidth > 0, outputHeight > 0,
              pipeline != nil else { return false }

        if colorTexture?.width != inputWidth || colorTexture?.height != inputHeight {
            // History is in output space and stays valid across this change.
            colorTexture = makeTexture(inputWidth, inputHeight, colorFormat, "Temporal Resolve Color")
            depthTexture = makeTexture(inputWidth, inputHeight, depthFormat, "Temporal Resolve Depth")
            motionTexture = makeTexture(inputWidth, inputHeight, ViewportTemporalUpscaler.motionFormat,
                                        "Temporal Resolve Motion")
        }
        if history.first?.width != outputWidth || history.first?.height != outputHeight {
            history = (0..<2).compactMap {
                makeTexture(outputWidth, outputHeight, colorFormat, "Temporal Resolve History \($0)")
            }
            writeIndex = 0
            historyValid = false
        }
        return colorTexture != nil && depthTexture != nil && motionTexture != nil && history.count == 2
    }

    /// Discards the accumulated history on the next resolve (view reset,
    /// geometry change).
    func requestReset() {
        historyValid = false
    }

    /// Encodes the resolve, then swaps the history so the next frame reads what
    /// this one wrote. Returns the texture it wrote (the blit source), or nil
    /// when nothing was encoded. `jitterPixels` is how far this frame's content
    /// moved in texture space, in input pixels.
    func encode(commandBuffer: MTLCommandBuffer, jitterPixels: SIMD2<Float>, forceReset: Bool) -> MTLTexture? {
        guard let pipeline, let colorTexture, let depthTexture, let motionTexture,
              history.count == 2 else { return nil }
        let target = history[writeIndex]
        let previous = history[1 - writeIndex]

        let descriptor = MTLRenderPassDescriptor()
        descriptor.colorAttachments[0].texture = target
        descriptor.colorAttachments[0].loadAction = .dontCare
        descriptor.colorAttachments[0].storeAction = .store
        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: descriptor) else {
            return nil
        }
        let tuning = Tuning.current
        var params = ViewportTemporalResolveParams(
            jitterAndInput: SIMD4(jitterPixels.x * tuning.jitterSign, jitterPixels.y * tuning.jitterSign,
                                  Float(colorTexture.width), Float(colorTexture.height)),
            outputAndState: SIMD4(Float(target.width), Float(target.height),
                                  historyValid && !forceReset ? 1 : 0, tuning.clipGamma),
            tuning: SIMD4(tuning.minBlend, tuning.maxBlend, tuning.kernelSharpness,
                          tuning.confidenceFalloff))
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentTexture(colorTexture, index: 0)
        encoder.setFragmentTexture(depthTexture, index: 1)
        encoder.setFragmentTexture(motionTexture, index: 2)
        encoder.setFragmentTexture(previous, index: 3)
        encoder.setFragmentBytes(&params, length: MemoryLayout<ViewportTemporalResolveParams>.stride, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()

        historyValid = true
        writeIndex = 1 - writeIndex
        return target
    }

    private func makeTexture(_ width: Int, _ height: Int, _ format: MTLPixelFormat, _ label: String) -> MTLTexture? {
        // Every target here is sampled by a later pass, so none is memoryless.
        ViewportTextureSupport.makeTexture(device: device, width: width, height: height,
                                           format: format, usage: [.renderTarget, .shaderRead],
                                           depthFormat: depthFormat, label: label)
    }

    private static func buildPipeline(device: MTLDevice, colorFormat: MTLPixelFormat) -> MTLRenderPipelineState? {
        guard let library = MetalLibraryCache.bundledDefaultLibrary(device: device),
              let vertexFunction = library.makeFunction(name: "viewportBlitVertex"),
              let fragmentFunction = library.makeFunction(name: "temporalResolveFragment") else {
            return nil
        }
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.label = "Threshold Temporal Resolve Pipeline"
        descriptor.vertexFunction = vertexFunction
        descriptor.fragmentFunction = fragmentFunction
        descriptor.rasterSampleCount = 1
        descriptor.colorAttachments[0].pixelFormat = colorFormat
        return try? device.makeRenderPipelineState(descriptor: descriptor)
    }
}
#endif
