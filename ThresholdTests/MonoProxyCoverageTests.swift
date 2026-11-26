import Metal
import simd
import Testing
@testable import Threshold

@Suite("Mono raymarch proxy coverage", .serialized)
struct MonoProxyCoverageTests {
    @Test("Zoomed proxy faces cover the viewport without hardware depth clamp", arguments: [false, true])
    func farPlaneCoverage(runtimeCompiled: Bool) async throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let queue = try #require(device.makeCommandQueue())
        let fragmentSource = """
        #include <metal_stdlib>
        using namespace metal;
        fragment float4 proxyCoverage() { return float4(1); }
        """
        let fragmentLibrary = try await device.makeLibrary(source: fragmentSource, options: nil)
        let vertexLibrary: MTLLibrary
        if runtimeCompiled {
            let source = try CustomShaderCompiler.synthesizeSource(fractal: nil, spaceWarp: nil, profile: .fragment)
            vertexLibrary = try await device.makeLibrary(source: source, options: nil)
        } else {
            vertexLibrary = try #require(MetalLibraryCache.bundledDefaultLibrary(device: device))
        }
        let vertices: [SIMD4<Float>] = [
            SIMD4(-100, -100, -100, 1), SIMD4(100, -100, -100, 1), SIMD4(-100, 100, -100, 1),
            SIMD4(-100, 100, -100, 1), SIMD4(100, -100, -100, 1), SIMD4(100, 100, -100, 1),
        ]
        let mesh = try #require(device.makeBuffer(bytes: vertices, length: MemoryLayout<SIMD4<Float>>.stride * vertices.count))
        let vertexDescriptor = MTLVertexDescriptor()
        vertexDescriptor.attributes[0].format = .float3
        vertexDescriptor.attributes[0].bufferIndex = 0
        vertexDescriptor.attributes[1].format = .float2
        vertexDescriptor.attributes[1].bufferIndex = 0
        vertexDescriptor.layouts[0].stride = MemoryLayout<SIMD4<Float>>.stride
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = vertexLibrary.makeFunction(name: "screenshotVertexShader")
        descriptor.fragmentFunction = fragmentLibrary.makeFunction(name: "proxyCoverage")
        descriptor.vertexDescriptor = vertexDescriptor
        descriptor.colorAttachments[0].pixelFormat = .rgba8Unorm
        let pipeline = try await device.makeRenderPipelineState(descriptor: descriptor)
        let textureDescriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: 16, height: 16, mipmapped: false)
        textureDescriptor.storageMode = .shared
        textureDescriptor.usage = .renderTarget
        let texture = try #require(device.makeTexture(descriptor: textureDescriptor))

        // The radius-100 proxy is inside the 500-unit far plane at scale 1,
        // but beyond it at scales used by Forward, [INERT], and Oh Honey.
        for scale: Float in [1, 8, 40] {
            var uniforms = Uniforms()
            uniforms.projectionMatrix = RenderPrecompute.makePerspectiveProjection(fovyRadians: .pi / 3, aspect: 1, nearZ: 0.01, farZ: 500)
            uniforms.modelViewMatrix = matrix_identity_float4x4
            uniforms.modelViewMatrix.columns.0.x = scale
            uniforms.modelViewMatrix.columns.1.y = scale
            uniforms.modelViewMatrix.columns.2.z = scale
            uniforms.modelViewMatrix.columns.3.z = -3
            uniforms.inverseModelViewMatrix = uniforms.modelViewMatrix.inverse
            uniforms.maxViewDistance = 4
            var pair = UniformsArray(uniforms: (uniforms, uniforms))
            let buffer = try #require(device.makeBuffer(bytes: &pair, length: MemoryLayout<UniformsArray>.stride))
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = texture
            pass.colorAttachments[0].loadAction = .clear
            pass.colorAttachments[0].storeAction = .store
            pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
            let command = try #require(queue.makeCommandBuffer())
            let encoder = try #require(command.makeRenderCommandEncoder(descriptor: pass))
            // Keep Metal's default .clip mode: Simulator cannot use .clamp.
            encoder.setRenderPipelineState(pipeline)
            encoder.setVertexBuffer(mesh, offset: 0, index: 0)
            encoder.setVertexBuffer(buffer, offset: 0, index: BufferIndex.uniforms.rawValue)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: vertices.count)
            encoder.endEncoding()
            command.commit()
            await command.completed()
            try #require(command.status == .completed)
            var pixels = [UInt8](repeating: 0, count: 16 * 16 * 4)
            texture.getBytes(&pixels, bytesPerRow: 16 * 4, from: MTLRegionMake2D(0, 0, 16, 16), mipmapLevel: 0)
            #expect(pixels.allSatisfy { $0 == 255 }, "Missing proxy coverage at scale \(scale), runtime shader: \(runtimeCompiled)")
        }
    }
}
