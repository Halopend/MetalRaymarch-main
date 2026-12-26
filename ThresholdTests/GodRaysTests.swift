import Foundation
import Metal
import simd
import Testing
@testable import Threshold

@Suite("God Rays filter layer", .serialized)
struct GodRaysTests {
    @Test("The light is projected to the screen and fades off it or behind the camera")
    func lightProjection() {
        let identity = matrix_identity_float4x4
        let centre = CustomFilterPipelines.Frame.light(SIMD3(0, 0, 0.5), viewProjection: identity)
        #expect(abs(centre.x - 0.5) < 1e-5 && abs(centre.y - 0.5) < 1e-5)
        #expect(centre.z == 1)
        // Up in clip space is up on screen (texture y runs down).
        #expect(CustomFilterPipelines.Frame.light(SIMD3(0, 0.5, 0.5), viewProjection: identity).y < 0.5)
        // Far off to the side, and behind the camera (w <= 0): invisible.
        #expect(CustomFilterPipelines.Frame.light(SIMD3(5, 0, 0.5), viewProjection: identity).z == 0)
        var behind = identity
        behind.columns.3.w = -1
        #expect(CustomFilterPipelines.Frame.light(SIMD3(0, 0, 0.5), viewProjection: behind).z == 0)
    }

    @Test("Only `// @sky` filters read the scene's depth")
    func readsDepthPragma() {
        #expect(CustomFilterPipelines.readsSceneDepth(BundledFilterEffects.godRays))
        #expect(!CustomFilterPipelines.readsSceneDepth(BundledFilterEffects.kaleidoscope))
    }

    /// The Mac / iPhone viewport writes misses at forward depth (1 - 1e-6);
    /// the compositor at reversed (1e-7). Before this the sky test assumed
    /// reversed, so the app found no sky and drew no rays.
    @Test("Rays light the sky toward the light, stop at geometry, and vanish with the light",
          arguments: [false, true])
    func gpuRays(reversed: Bool) async throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let queue = try #require(device.makeCommandQueue())
        let size = 64
        let pipeline = try CustomFilterPipelines.build(BundledFilterEffects.godRays, device: device,
                                                       format: .rgba32Float, layout: .mono)
        // Black image, all sky (reversed depth ≈ 0) but for a vertical bar of
        // geometry (depth 0.5) at x 28..<36.
        let colorDescriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba32Float, width: size, height: size, mipmapped: false)
        colorDescriptor.usage = [.shaderRead, .renderTarget]
        colorDescriptor.storageMode = .shared
        let source = try #require(device.makeTexture(descriptor: colorDescriptor))
        source.replace(region: MTLRegionMake2D(0, 0, size, size), mipmapLevel: 0,
                       withBytes: [Float](repeating: 0, count: size * size * 4), bytesPerRow: size * 16)
        let depthDescriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .depth32Float, width: size, height: size, mipmapped: false)
        depthDescriptor.usage = [.shaderRead, .renderTarget]
        depthDescriptor.storageMode = .private
        let depth = try #require(device.makeTexture(descriptor: depthDescriptor))
        try await Self.fillDepth(depth, device: device, queue: queue, size: size, sky: reversed ? 1e-7 : 1 - 1e-6)

        func render(visibility: Float, length: Float? = nil) async throws -> [SIMD4<Float>] {
            let output = try #require(device.makeTexture(descriptor: colorDescriptor))
            var settings = CustomFilterSettings(effect: BundledFilterEffects.godRays)
            settings.setValue(2, at: 0)
            if let length { settings.setValue(length, at: 2) }
            var frame = CustomFilterPipelines.Frame()
            frame.light = SIMD4(0.25, 0.5, visibility, 0)   // in the sky, left of centre
            frame.depth = depth
            frame.reversedDepth = reversed
            let command = try #require(queue.makeCommandBuffer())
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = output
            pass.colorAttachments[0].loadAction = .clear
            pass.colorAttachments[0].storeAction = .store
            let encoder = try #require(command.makeRenderCommandEncoder(descriptor: pass))
            encoder.setFragmentTexture(source, index: 0)
            CustomFilterPipelines.bind(pipeline, settings: settings, time: 0, frame: frame, to: encoder)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            encoder.endEncoding()
            command.commit()
            await command.completed()
            var pixels = [SIMD4<Float>](repeating: .zero, count: size * size)
            pixels.withUnsafeMutableBytes {
                output.getBytes($0.baseAddress!, bytesPerRow: size * 16, from: MTLRegionMake2D(0, 0, size, size), mipmapLevel: 0)
            }
            return pixels
        }
        let lit = try await render(visibility: 1)
        // The light sits at (16, 32). Two sky pixels 28 px from it: one below
        // (open path), one to the right with the bar in between.
        let open = lit[60 * size + 16]
        let shadowed = lit[32 * size + 44]
        let beside = lit[32 * size + 18]
        #expect(beside.x > open.x, "Brightest beside the light")
        #expect(open.x > 0.01, "Open sky should glow")
        #expect(shadowed.x < open.x * 0.8, "The bar between pixel and light casts a shadow in the rays")
        // Length past 1 carries the shafts further from the light.
        let full = try await render(visibility: 1, length: 1)
        let extended = try await render(visibility: 1, length: 3)
        #expect(extended[60 * size + 16].x > full[60 * size + 16].x * 1.2, "Longer rays reach further")
        let dark = try await render(visibility: 0)
        #expect(dark.allSatisfy { $0.x == 0 && $0.y == 0 && $0.z == 0 }, "No visible light, no rays")
    }

    /// Writes reversed-depth sky (1e-7), with geometry (0.5) in a bar at x 28..<36.
    private static func fillDepth(_ depth: MTLTexture, device: MTLDevice, queue: MTLCommandQueue, size: Int,
                                  sky: Float) async throws {
        let source = """
        #include <metal_stdlib>
        using namespace metal;
        struct V { float4 position [[position]]; };
        vertex V fillVertex(uint id [[vertex_id]]) {
            float2 p = float2(id == 1 ? 3.0f : -1.0f, id == 2 ? 3.0f : -1.0f);
            return { float4(p, 0.0f, 1.0f) };
        }
        struct D { float depth [[depth(any)]]; };
        fragment D fillFragment(V in [[stage_in]], constant float& width [[buffer(0)]], constant float& sky [[buffer(1)]]) {
            bool bar = in.position.x >= width * 0.4375f && in.position.x < width * 0.5625f;
            return { bar ? 0.5f : sky };
        }
        """
        let library = try await device.makeLibrary(source: source, options: nil)
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: "fillVertex")
        descriptor.fragmentFunction = library.makeFunction(name: "fillFragment")
        descriptor.depthAttachmentPixelFormat = .depth32Float
        let pipeline = try await device.makeRenderPipelineState(descriptor: descriptor)
        let stencil = MTLDepthStencilDescriptor()
        stencil.depthCompareFunction = .always
        stencil.isDepthWriteEnabled = true
        let state = try #require(device.makeDepthStencilState(descriptor: stencil))
        let command = try #require(queue.makeCommandBuffer())
        let pass = MTLRenderPassDescriptor()
        pass.depthAttachment.texture = depth
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.storeAction = .store
        let encoder = try #require(command.makeRenderCommandEncoder(descriptor: pass))
        encoder.setRenderPipelineState(pipeline)
        encoder.setDepthStencilState(state)
        var width = Float(size)
        encoder.setFragmentBytes(&width, length: 4, index: 0)
        var skyDepth = sky
        encoder.setFragmentBytes(&skyDepth, length: 4, index: 1)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        command.commit()
        await command.completed()
        try #require(command.status == .completed)
    }
}
