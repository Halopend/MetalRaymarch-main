//
//  FoveatedUpscaleLanding.swift
//  Threshold
//
//  The last step of the foveated upscale: one eye's low-resolution image
//  written back into the drawable at the physical pixels a direct render
//  would have filled, colour and depth together.
//
//  Like the convolution resolve, the pass has no rasterization rate map and
//  works in the drawable's physical texel space, so pixel (x, y) of the
//  reconstruction is pixel (x, y) of the slice: applying the map a second
//  time, or mapping through normalised texture coordinates, is the mistake
//  that put the old upscaler's image in the wrong place whenever the physical
//  region was smaller than the texture.
//

import Foundation
import Metal
import simd

enum FoveatedUpscaleLanding {
    /// Where one eye lands. Colour is the drawable's slice, or a slice of
    /// another array of the same format when a later pass (the convolution
    /// filter) resolves into the drawable; depth is always the drawable's.
    struct Destination {
        var color: MTLTexture
        var colorSlice: Int
        var depth: MTLTexture
        var depthSlice: Int
    }

    /// Built from the bundled library: custom-formula libraries hold only the
    /// scene shaders.
    static func buildPipeline(device: MTLDevice, colorFormat: MTLPixelFormat,
                              depthFormat: MTLPixelFormat = .depth32Float,
                              archive: PipelineBinaryArchive? = nil) throws -> MTLRenderPipelineState {
        guard let library = MetalLibraryCache.bundledDefaultLibrary(device: device),
              let vertex = library.makeFunction(name: "macBlitVertex"),
              let fragment = library.makeFunction(name: "foveatedUpscaleLandingFragment") else {
            throw NSError(domain: "Threshold.FoveatedUpscale", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "Foveated upscale landing shader unavailable"])
        }
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.label = "Foveated Upscale Landing"
        descriptor.vertexFunction = vertex
        descriptor.fragmentFunction = fragment
        descriptor.colorAttachments[0].pixelFormat = colorFormat
        descriptor.depthAttachmentPixelFormat = depthFormat
        if let archive { return try archive.makeRenderPipeline(device: device, descriptor: descriptor) }
        return try device.makeRenderPipelineState(descriptor: descriptor)
    }

    /// Every landed pixel replaces what the clear left: the low-resolution
    /// pass already resolved visibility.
    static func makeDepthState(device: MTLDevice) -> MTLDepthStencilState? {
        let descriptor = MTLDepthStencilDescriptor()
        descriptor.label = "Foveated Upscale Landing"
        descriptor.depthCompareFunction = .always
        descriptor.isDepthWriteEnabled = true
        return device.makeDepthStencilState(descriptor: descriptor)
    }

    /// The scalers' output when the plan lands spatial. An entry without
    /// scalers has no output to read; a plan never calls one spatial, and
    /// bilinear at the same factor is the same geometry.
    private static func spatialOutput(plan: FoveatedUpscale.FramePlan,
                                      entry: StereoSpatialUpscaler.Entry) -> MTLTexture? {
        plan.path == .spatial && entry.hasScalers ? entry.output : nil
    }

    /// Whether `encode` would accept these arguments. The renderer asks for
    /// every eye BEFORE it encodes the low-resolution scene pass, so a frame
    /// that cannot land is drawn direct instead of being found out after the
    /// scene has already gone into the entry.
    static func canEncode(plan: FoveatedUpscale.FramePlan, entry: StereoSpatialUpscaler.Entry, eye: Int,
                          destination: Destination) -> Bool {
        guard plan.path != .direct, plan.entry == entry.key, plan.eyes.indices.contains(eye),
              eye < entry.lowColor.arrayLength, eye < entry.lowDepth.arrayLength,
              destination.colorSlice >= 0, destination.colorSlice < destination.color.arrayLength,
              destination.depthSlice >= 0, destination.depthSlice < destination.depth.arrayLength else {
            return false
        }
        let eyePlan = plan.eyes[eye]
        let region = eyePlan.landingRegion
        if let output = spatialOutput(plan: plan, entry: entry) {
            guard eyePlan.packedSize.width <= output.width, eyePlan.packedSize.height <= output.height,
                  eye < output.arrayLength else { return false }
        }
        return region.width > 0 && region.height > 0
            && region.width <= min(destination.color.width, destination.depth.width)
            && region.height <= min(destination.color.height, destination.depth.height)
            && eyePlan.contentSize.fits(in: entry.key.lowResolutionSize)
    }

    /// Lands eye `eye` of an upscale frame.
    ///
    /// Both attachments are cleared over the whole slice first, as the direct
    /// scene pass clears them: later passes load the texture beyond the
    /// physical region. Then the region (0, 0, P) is written from `entry`.
    ///
    /// A pass only clears the area its attachments share. When the colour
    /// destination is not the drawable's size (the convolution source is the
    /// physical size rounded up), the larger attachment would keep the last
    /// frame beyond that area, so it is cleared in a pass of its own and
    /// loaded here.
    ///
    /// Colour follows the plan's path. A `.spatial` plan reads the scalers'
    /// output at the physical pixel, which is only that pixel's colour when
    /// the plan's factor is the entry's own (what `.spatial` means) and
    /// `StereoSpatialUpscaler.encode` ran for this entry earlier in the same
    /// command buffer: encode the scalers exactly when the plan is `.spatial`.
    /// Any other plan lands bilinear, whether or not the entry has scalers:
    /// its factor may be larger than the one they stretch by.
    ///
    /// - Parameters:
    ///   - clearColor: what the direct scene pass clears colour to (alpha 0
    ///     over passthrough). Alpha inside the region always comes from the
    ///     low-resolution image, never from the scaler, which writes 1.
    ///   - edge: the scene's edge outline (ViewportBlitParams.edge) when this
    ///     pass draws it; the scene must then leave it out.
    ///
    /// Returns false, having encoded nothing, when the plan and entry do not
    /// describe this eye.
    static func encode(commandBuffer: MTLCommandBuffer, pipeline: MTLRenderPipelineState,
                       depthState: MTLDepthStencilState, plan: FoveatedUpscale.FramePlan,
                       entry: StereoSpatialUpscaler.Entry, eye: Int, destination: Destination,
                       clearColor: MTLClearColor, clearDepth: Double = 1.0,
                       edge: SIMD4<Float> = .zero) -> Bool {
        guard canEncode(plan: plan, entry: entry, eye: eye, destination: destination) else { return false }
        let eyePlan = plan.eyes[eye]
        let region = eyePlan.landingRegion
        let output = spatialOutput(plan: plan, entry: entry)

        let factor = plan.factor
        var params = FoveatedUpscaleLandingParams(
            factor: SIMD2(Float(factor.x), Float(factor.y)),
            contentSize: SIMD2(Float(eyePlan.contentSize.width), Float(eyePlan.contentSize.height)),
            eye: UInt32(eye), spatial: output == nil ? 0 : 1,
            colorEncoding: FoveatedUpscale.colorEncoding(for: entry.key.colorFormat).rawValue,
            packed: 0, edgeDensity: 1, packingHalf: .zero, edge: edge, packingX: .zero, packingY: .zero)
        if let packing = eyePlan.packing {
            func axis(_ axis: FoveatedUpscale.AxisPacking) -> (map: SIMD4<Float>, half: Float) {
                (SIMD4(Float(axis.centre), Float(axis.origin), Float(axis.clear), Float(axis.falloff)), Float(axis.half))
            }
            let x = axis(packing.x), y = axis(packing.y)
            params.packed = 1
            params.edgeDensity = Float(packing.x.edgeDensity)
            params.packingHalf = SIMD2(x.half, y.half)
            params.packingX = x.map
            params.packingY = y.map
        }

        let sharedWidth = min(destination.color.width, destination.depth.width)
        let sharedHeight = min(destination.color.height, destination.depth.height)
        let colorCovered = destination.color.width == sharedWidth && destination.color.height == sharedHeight
        let depthCovered = destination.depth.width == sharedWidth && destination.depth.height == sharedHeight
        if !colorCovered {
            let clear = MTLRenderPassDescriptor()
            clear.colorAttachments[0].texture = destination.color
            clear.colorAttachments[0].slice = destination.colorSlice
            clear.colorAttachments[0].loadAction = .clear
            clear.colorAttachments[0].storeAction = .store
            clear.colorAttachments[0].clearColor = clearColor
            guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: clear) else { return false }
            encoder.label = "Foveated Upscale Landing Color Clear \(eye)"
            encoder.endEncoding()
        }
        if !depthCovered {
            let clear = MTLRenderPassDescriptor()
            clear.depthAttachment.texture = destination.depth
            clear.depthAttachment.slice = destination.depthSlice
            clear.depthAttachment.loadAction = .clear
            clear.depthAttachment.storeAction = .store
            clear.depthAttachment.clearDepth = clearDepth
            guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: clear) else { return false }
            encoder.label = "Foveated Upscale Landing Depth Clear \(eye)"
            encoder.endEncoding()
        }

        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = destination.color
        pass.colorAttachments[0].slice = destination.colorSlice
        pass.colorAttachments[0].loadAction = colorCovered ? .clear : .load
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = clearColor
        pass.depthAttachment.texture = destination.depth
        pass.depthAttachment.slice = destination.depthSlice
        pass.depthAttachment.loadAction = depthCovered ? .clear : .load
        pass.depthAttachment.storeAction = .store
        pass.depthAttachment.clearDepth = clearDepth
        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else { return false }
        encoder.label = "Foveated Upscale Landing Eye \(eye)"
        encoder.setRenderPipelineState(pipeline)
        encoder.setDepthStencilState(depthState)
        encoder.setViewport(MTLViewport(originX: 0, originY: 0, width: Double(region.width),
                                        height: Double(region.height), znear: 0, zfar: 1))
        encoder.setScissorRect(region)
        encoder.setFragmentTexture(entry.lowColor, index: 0)
        encoder.setFragmentTexture(entry.lowDepth, index: 1)
        // The shader declares the texture either way; bilinear does not read it.
        encoder.setFragmentTexture(output ?? entry.lowColor, index: 2)
        encoder.setFragmentBytes(&params, length: MemoryLayout<FoveatedUpscaleLandingParams>.stride, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        return true
    }
}
