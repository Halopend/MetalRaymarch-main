import Foundation
import Metal

/// Filters completed physical pixels without applying the compositor's rate map
/// a second time. Each eye is encoded separately, supporting layered and
/// dedicated destinations while leaving compositor depth untouched.
final class StereoConvolutionFilter {
    struct PreparedEffect {
        let params: ViewportBlitParams
        /// Set for kernels drawn from a tap list; `params` is then unused.
        var taps: ConvolutionTapFilter.Prepared?
        /// Set for a filter written in Metal: bound at buffer 0 instead of `params`.
        var custom: CustomFilterPipelines.Uniforms?
    }

    private let specializer = BlitParameterSpecializer(.stereo)
    private let tapFilter = ConvolutionTapFilter(.stereo)
    private var lastEffect: ConvolutionEffect?
    private var lastEdge: SIMD4<Float> = .zero
    private var lastPreparedEffect: PreparedEffect?
    private var pipelines: [MTLPixelFormat: MTLRenderPipelineState] = [:]

    func preparedPipeline(for format: MTLPixelFormat) -> MTLRenderPipelineState? { pipelines[format] }

    /// The fixed-parameter form of a kernel that fits it (up to 5×5, summed).
    /// `edge` (ViewportBlitParams.edge) adds the scene's outline to the pass;
    /// with no kernel the pass draws the outline alone.
    func prepare(_ effect: ConvolutionEffect, edge: SIMD4<Float> = .zero) -> PreparedEffect? {
        if lastEffect == effect, lastEdge == edge { return lastPreparedEffect }
        lastEffect = effect
        lastEdge = edge
        lastPreparedEffect = nil
        var params = ViewportBlitParams()
        params.edge = edge
        if effect.enabled, effect.strength > ConvolutionEffect.activationEpsilon {
            let kernel = effect.parsedKernel
            guard !effect.usesTapList, kernel.isValid else { return nil }
            params.convolution = SIMD4(1, effect.strength, Float(kernel.size), 0)
            params.setKernel(effect.resolvedWeights)
        } else if edge.x <= 0 {
            return nil
        }
        let prepared = PreparedEffect(params: params)
        lastPreparedEffect = prepared
        return prepared
    }

    /// The tap-list form of a larger kernel or a brightest/darkest combine;
    /// nil while its pipeline compiles.
    func prepareTaps(_ effect: ConvolutionEffect, device: MTLDevice,
                     format: MTLPixelFormat,
                     archive: Task<PipelineBinaryArchive?, Never>? = nil,
                     upscaleFactor: Float = 1) -> PreparedEffect? {
        tapFilter.prepare(effect, device: device, format: format, archive: archive, upscaleFactor: upscaleFactor)
            .map { PreparedEffect(params: ViewportBlitParams(), taps: $0) }
    }

    func installPipeline(_ pipeline: MTLRenderPipelineState, for format: MTLPixelFormat) {
        pipelines[format] = pipeline
    }

    static func buildPipeline(device: MTLDevice, format: MTLPixelFormat,
                              archive: PipelineBinaryArchive? = nil) throws -> MTLRenderPipelineState {
        try BlitParameterSpecializer.build(device: device, format: format, pass: .stereo, archive: archive)
    }

    func selection(for effect: PreparedEffect, format: MTLPixelFormat,
                   bakingEnabled: Bool = true) -> BlitParameterSpecializer.Selection? {
        guard let generic = preparedPipeline(for: format) else { return nil }
        return specializer.select(params: effect.params, fallback: generic,
                                  format: format, now: ProcessInfo.processInfo.systemUptime, bakingEnabled: bakingEnabled)
    }

    /// A foveated pass can leave alignment padding within physicalSize unwritten.
    /// Initialize it without a rate map before the scene pass loads this source.
    static func initializeSource(commandBuffer: MTLCommandBuffer, source: MTLTexture,
                                 color: MTLClearColor) -> Bool {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = source
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = color
        pass.renderTargetArrayLength = source.arrayLength
        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else { return false }
        encoder.label = "Convolution Source Padding"
        encoder.endEncoding()
        return true
    }

    static func encode(
        commandBuffer: MTLCommandBuffer,
        source: MTLTexture,
        sourceSlice: Int,
        destination: MTLTexture,
        destinationSlice: Int,
        region: MTLRegion,
        effect: PreparedEffect,
        pipeline: MTLRenderPipelineState,
        readsParameters: Bool = true,
        clearAlpha: Double?
    ) -> Bool {
        guard region.size.width > 0, region.size.height > 0 else { return false }
        var params = effect.params
        var bounds = SIMD4<UInt32>(UInt32(region.origin.x), UInt32(region.origin.y),
                                   UInt32(region.size.width), UInt32(region.size.height))
        var eye = UInt32(sourceSlice)
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = destination
        pass.colorAttachments[0].slice = destinationSlice
        if let clearAlpha {
            pass.colorAttachments[0].loadAction = .clear
            pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: clearAlpha)
        } else {
            pass.colorAttachments[0].loadAction = .load
        }
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else { return false }
        encoder.label = "Convolution Eye \(sourceSlice)"
        if let taps = effect.taps {
            // stereoTapConvolutionFragment centres the kernel on the texel
            // under each pixel.
            ConvolutionTapFilter.bind(taps, to: encoder, aligned: true)
        } else {
            encoder.setRenderPipelineState(pipeline)
        }
        encoder.setViewport(MTLViewport(originX: Double(region.origin.x), originY: Double(region.origin.y),
                                        width: Double(region.size.width), height: Double(region.size.height),
                                        znear: 0, zfar: 1))
        encoder.setScissorRect(MTLScissorRect(x: region.origin.x, y: region.origin.y,
                                             width: region.size.width, height: region.size.height))
        encoder.setFragmentTexture(source, index: 0)
        if var custom = effect.custom {
            encoder.setFragmentBytes(&custom, length: MemoryLayout<CustomFilterPipelines.Uniforms>.stride, index: 0)
        } else if readsParameters, effect.taps == nil {
            encoder.setFragmentBytes(&params, length: MemoryLayout<ViewportBlitParams>.stride, index: 0)
        }
        encoder.setFragmentBytes(&bounds, length: MemoryLayout<SIMD4<UInt32>>.stride, index: 1)
        encoder.setFragmentBytes(&eye, length: MemoryLayout<UInt32>.stride, index: 2)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        return true
    }
}
