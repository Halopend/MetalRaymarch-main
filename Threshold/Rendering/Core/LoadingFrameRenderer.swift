import Metal

/// Initializes compositor-owned textures without compiling a shader, allocating
/// offscreen targets, or rendering the scene through a temporary quality preset.
enum LoadingFrameRenderer {
    static func encode(
        commandBuffer: MTLCommandBuffer,
        colors: [MTLTexture]?,
        depths: [MTLTexture],
        layeredViewCount: Int,
        transparent: Bool
    ) -> Bool {
        guard !depths.isEmpty, colors == nil || colors?.count == depths.count else { return false }
        for index in depths.indices {
            let descriptor = MTLRenderPassDescriptor()
            if let colors {
                descriptor.colorAttachments[0].texture = colors[index]
                descriptor.colorAttachments[0].loadAction = .clear
                descriptor.colorAttachments[0].storeAction = .store
                descriptor.colorAttachments[0].clearColor = MTLClearColor(
                    red: 0, green: 0, blue: 0, alpha: transparent ? 0 : 1
                )
            }
            descriptor.depthAttachment.texture = depths[index]
            descriptor.depthAttachment.loadAction = .clear
            descriptor.depthAttachment.storeAction = .store
            // CompositorServices uses reverse Z. Empty space has far depth.
            descriptor.depthAttachment.clearDepth = 0
            descriptor.renderTargetArrayLength = max(1, layeredViewCount)
            // This pass only clears. Omitting the rate map also clears padding
            // that a later portal load may read outside the mapped region.
            guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: descriptor) else {
                return false
            }
            encoder.label = "Scene Loading Clear"
            encoder.endEncoding()
        }
        return true
    }
}
