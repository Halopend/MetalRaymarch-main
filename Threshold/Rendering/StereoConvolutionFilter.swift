import Foundation
import Metal

/// Filters completed physical pixels without applying the compositor's rate map
/// a second time. Each eye is encoded separately, supporting layered and
/// dedicated destinations while leaving compositor depth untouched.
final class StereoConvolutionFilter {
    private let device: MTLDevice
    private var pipelines: [MTLPixelFormat: MTLRenderPipelineState] = [:]

    init(device: MTLDevice) {
        self.device = device
    }

    func pipeline(for format: MTLPixelFormat) -> MTLRenderPipelineState? {
        if let pipeline = pipelines[format] { return pipeline }
        guard let pipeline = try? Self.buildPipeline(device: device, format: format) else { return nil }
        pipelines[format] = pipeline
        return pipeline
    }

    func hasPipeline(for format: MTLPixelFormat) -> Bool { pipelines[format] != nil }

    func installPipeline(_ pipeline: MTLRenderPipelineState, for format: MTLPixelFormat) {
        pipelines[format] = pipeline
    }

    static func buildPipeline(device: MTLDevice, format: MTLPixelFormat,
                              archive: PipelineBinaryArchive? = nil) throws -> MTLRenderPipelineState {
        guard let library = MetalLibraryCache.bundledDefaultLibrary(device: device),
              let vertex = library.makeFunction(name: "macBlitVertex"),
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

    @discardableResult
    func encode(
        commandBuffer: MTLCommandBuffer,
        source: MTLTexture,
        sourceSlice: Int,
        destination: MTLTexture,
        destinationSlice: Int,
        region: MTLRegion,
        effect: ConvolutionEffect
    ) -> Bool {
        guard effect.isActive,
              let pipeline = pipeline(for: destination.pixelFormat),
              region.size.width > 0, region.size.height > 0 else { return false }
        let parsed = effect.parsedKernel
        var params = ViewportBlitParams()
        params.convolution = SIMD4(1, effect.strength, Float(parsed.size), 0)
        params.setKernel(parsed.values)
        var bounds = SIMD4<UInt32>(UInt32(region.origin.x), UInt32(region.origin.y),
                                   UInt32(region.size.width), UInt32(region.size.height))
        var eye = UInt32(sourceSlice)
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = destination
        pass.colorAttachments[0].slice = destinationSlice
        pass.colorAttachments[0].loadAction = .load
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
