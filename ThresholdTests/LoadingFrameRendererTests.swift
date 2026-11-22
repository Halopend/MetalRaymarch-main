import Metal
import Testing
@testable import Threshold

@Suite("Vision Pro loading frames")
struct LoadingFrameRendererTests {
    @Test("Loading clears overwrite both eyes' HDR color and reverse-Z depth",
          arguments: [false, true], [false, true])
    func initializedStereoFrames(layered: Bool, transparent: Bool) async throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let queue = try #require(device.makeCommandQueue())
        let command = try #require(queue.makeCommandBuffer())
        let width = 8, height = 4, rowBytes = 256
        let imageBytes = rowBytes * height
        func texture(_ format: MTLPixelFormat) throws -> MTLTexture {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: format, width: width, height: height, mipmapped: false)
            descriptor.textureType = layered ? .type2DArray : .type2D
            descriptor.arrayLength = layered ? 2 : 1
            descriptor.storageMode = .private
            descriptor.usage = .renderTarget
            return try #require(device.makeTexture(descriptor: descriptor))
        }
        let colors = try (0..<(layered ? 1 : 2)).map { _ in try texture(.rgba16Float) }
        let depths = try colors.map { _ in try texture(.depth32Float) }
        // Poison every slice first: freshly allocated zeroed memory could hide
        // a missing second-eye clear or a missing depth store.
        for index in colors.indices {
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = colors[index]
            pass.colorAttachments[0].loadAction = .clear
            pass.colorAttachments[0].storeAction = .store
            pass.colorAttachments[0].clearColor = MTLClearColor(red: 3, green: 2, blue: 1, alpha: 0.5)
            pass.depthAttachment.texture = depths[index]
            pass.depthAttachment.loadAction = .clear
            pass.depthAttachment.storeAction = .store
            pass.depthAttachment.clearDepth = 0.75
            pass.renderTargetArrayLength = layered ? 2 : 1
            let encoder = try #require(command.makeRenderCommandEncoder(descriptor: pass))
            encoder.endEncoding()
        }
        #expect(LoadingFrameRenderer.encode(commandBuffer: command, colors: colors, depths: depths,
            rateMaps: [], layeredViewCount: layered ? 2 : 1, transparent: transparent))
        let colorReadback = try #require(device.makeBuffer(length: imageBytes * 2, options: .storageModeShared))
        let depthReadback = try #require(device.makeBuffer(length: imageBytes * 2, options: .storageModeShared))
        let blit = try #require(command.makeBlitCommandEncoder())
        for eye in 0..<2 {
            let index = layered ? 0 : eye
            let slice = layered ? eye : 0
            for (source, destination) in [(colors[index], colorReadback), (depths[index], depthReadback)] {
                blit.copy(from: source, sourceSlice: slice, sourceLevel: 0,
                          sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                          sourceSize: MTLSize(width: width, height: height, depth: 1),
                          to: destination, destinationOffset: eye * imageBytes,
                          destinationBytesPerRow: rowBytes, destinationBytesPerImage: imageBytes)
            }
        }
        blit.endEncoding()
        let slots = FrameSlotPool(count: 1)
        let slot = try #require(slots.acquire(timeout: .now()))
        command.addFrameCompletionHandler(releasing: slots, slot: slot)
        command.commit()
        await command.completed()
        try #require(command.status == .completed)
        let returnedSlot = try #require(slots.acquire(timeout: .now() + 5))
        #expect(returnedSlot == slot)
        #expect(slots.acquire(timeout: .now()) == nil)
        slots.release(returnedSlot)
        for eye in 0..<2 {
            for y in 0..<height {
                let offset = eye * imageBytes + y * rowBytes
                let color = colorReadback.contents().advanced(by: offset).assumingMemoryBound(to: Float16.self)
                let depth = depthReadback.contents().advanced(by: offset).assumingMemoryBound(to: Float.self)
                for x in 0..<width {
                    #expect(color[x * 4] == 0 && color[x * 4 + 1] == 0 && color[x * 4 + 2] == 0)
                    #expect(color[x * 4 + 3] == (transparent ? Float16(0) : Float16(1)))
                    #expect(depth[x] == 0)
                }
            }
        }
    }
}
