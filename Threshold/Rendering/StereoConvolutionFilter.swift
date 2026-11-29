import Foundation
import Metal

/// Filters completed physical pixels without applying the compositor's rate map
/// a second time. Each eye is encoded separately, supporting layered and
/// dedicated destinations while leaving compositor depth untouched.
final class StereoConvolutionFilter {
    struct PreparedEffect {
        fileprivate let params: ViewportBlitParams
    }

    private var lastEffect: ConvolutionEffect?
    private var lastPreparedEffect: PreparedEffect?
    private var pipelines: [MTLPixelFormat: MTLRenderPipelineState] = [:]

    func preparedPipeline(for format: MTLPixelFormat) -> MTLRenderPipelineState? { pipelines[format] }

    func prepare(_ effect: ConvolutionEffect) -> PreparedEffect? {
        if lastEffect == effect { return lastPreparedEffect }
        lastEffect = effect
        lastPreparedEffect = nil
        guard effect.enabled, effect.strength > ConvolutionEffect.activationEpsilon else { return nil }
        let kernel = effect.parsedKernel
        guard kernel.isValid else { return nil }
        var params = ViewportBlitParams()
        params.convolution = SIMD4(1, effect.strength, Float(kernel.size), 0)
        params.setKernel(kernel.values)
        let prepared = PreparedEffect(params: params)
        lastPreparedEffect = prepared
        return prepared
    }

    func installPipeline(_ pipeline: MTLRenderPipelineState, for format: MTLPixelFormat) {
        pipelines[format] = pipeline
    }

    static func buildPipeline(device: MTLDevice, format: MTLPixelFormat,
                              archive: PipelineBinaryArchive? = nil) throws -> MTLRenderPipelineState {
        guard let library = MetalLibraryCache.bundledDefaultLibrary(device: device),
              let vertex = library.makeFunction(name: "viewportBlitVertex"),
              let fragment = library.makeFunction(name: "stereoConvolutionFragment") else {
            throw NSError(domain: "Threshold.Convolution", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "Convolution shader unavailable"])
        }
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.label = "Stereo Convolution"
        descriptor.vertexFunction = vertex
        descriptor.fragmentFunction = fragment
        descriptor.colorAttachments[0].pixelFormat = format
        if let archive { return try archive.makeRenderPipeline(device: device, descriptor: descriptor) }
        return try device.makeRenderPipelineState(descriptor: descriptor)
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
        encoder.setRenderPipelineState(pipeline)
        encoder.setViewport(MTLViewport(originX: Double(region.origin.x), originY: Double(region.origin.y),
                                        width: Double(region.size.width), height: Double(region.size.height),
                                        znear: 0, zfar: 1))
        encoder.setScissorRect(MTLScissorRect(x: region.origin.x, y: region.origin.y,
                                             width: region.size.width, height: region.size.height))
        encoder.setFragmentTexture(source, index: 0)
        encoder.setFragmentBytes(&params, length: MemoryLayout<ViewportBlitParams>.stride, index: 0)
        encoder.setFragmentBytes(&bounds, length: MemoryLayout<SIMD4<UInt32>>.stride, index: 1)
        encoder.setFragmentBytes(&eye, length: MemoryLayout<UInt32>.stride, index: 2)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        return true
    }
}
