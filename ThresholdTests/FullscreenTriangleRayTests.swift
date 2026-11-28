import Metal
import simd
import Testing
@testable import Threshold

/// The raymarch draws one vertex-id triangle (VertexShaders.h) instead of the
/// old radius-100 proxy ellipsoid. This pins what the proxy used to be tested
/// for (full viewport coverage at zoom scales whose proxy wall crossed the far
/// plane, without the hardware depth clamp Simulator lacks) and what replaced
/// its geometry: every pixel's interpolated ray is the exact eye ray through
/// that pixel's centre, including for a camera far from the model origin and an
/// off-centre (jittered) projection.
@Suite("Fullscreen triangle eye rays", .serialized)
struct FullscreenTriangleRayTests {
    private static let side = 32

    @Test("Covers the viewport and interpolates the exact eye ray, bundled and runtime libraries",
          arguments: [false, true])
    func coverageAndRays(runtimeCompiled: Bool) async throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let queue = try #require(device.makeCommandQueue())
        // The probe fragment compiles against the same ColorInOut as the
        // vertex function: from the synthesized (runtime) source either way.
        let source = try CustomShaderCompiler.synthesizeSource(fractal: nil, spaceWarp: nil, profile: .fragment) + """
        \nfragment float4 rayProbe(ColorInOut in [[stage_in]]) { return float4(normalize(in.rayDir), 1.0f); }
        """
        let runtimeLibrary = try await device.makeLibrary(source: source, options: nil)
        let vertexLibrary = runtimeCompiled
            ? runtimeLibrary
            : try #require(MetalLibraryCache.bundledDefaultLibrary(device: device))
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = vertexLibrary.makeFunction(name: "screenshotVertexShader")
        descriptor.fragmentFunction = runtimeLibrary.makeFunction(name: "rayProbe")
        descriptor.colorAttachments[0].pixelFormat = .rgba32Float
        let pipeline = try await device.makeRenderPipelineState(descriptor: descriptor)
        let textureDescriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba32Float, width: Self.side,
                                                                         height: Self.side, mipmapped: false)
        textureDescriptor.storageMode = .shared
        textureDescriptor.usage = .renderTarget
        let texture = try #require(device.makeTexture(descriptor: textureDescriptor))

        var worstError: Double = 0
        // Scales 8 and 40 put the old proxy's far wall past this far plane; the
        // far camera is where normalize(modelPos - cameraPos) used to cancel.
        for (scale, cameraOffset, jitter) in [(Float(1), SIMD3<Float>(0, 0, 0), SIMD2<Float>(0, 0)),
                                              (8, SIMD3(0, 0, 0), SIMD2(0.004, -0.003)),
                                              (40, SIMD3(0, 0, 0), SIMD2(0, 0)),
                                              (0.01, SIMD3(3, -2, 5), SIMD2(0.002, 0.001))] {
            var projection = RenderPrecompute.makePerspectiveProjection(fovyRadians: .pi / 3, aspect: 1.3,
                                                                        nearZ: 0.01, farZ: 500)
            projection.columns.2.x += jitter.x
            projection.columns.2.y += jitter.y
            var modelView = simd_float4x4(simd_quatf(angle: 0.6, axis: simd_normalize(SIMD3<Float>(0.3, 1, 0.2))))
            modelView.columns.0 *= scale
            modelView.columns.1 *= scale
            modelView.columns.2 *= scale
            modelView.columns.3 = SIMD4<Float>(cameraOffset, 1)
            modelView.columns.3.z -= 3
            var uniforms = Uniforms()
            uniforms.projectionMatrix = projection
            uniforms.modelViewMatrix = modelView
            uniforms.inverseModelViewMatrix = modelView.inverse
            uniforms.inverseProjectionMatrix = projection.inverse
            var pair = UniformsArray(uniforms: (uniforms, uniforms))
            let buffer = try #require(device.makeBuffer(bytes: &pair, length: MemoryLayout<UniformsArray>.stride))
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = texture
            pass.colorAttachments[0].loadAction = .clear
            pass.colorAttachments[0].storeAction = .store
            pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
            let command = try #require(queue.makeCommandBuffer())
            let encoder = try #require(command.makeRenderCommandEncoder(descriptor: pass))
            // Metal's default .clip mode: Simulator cannot use .clamp.
            encoder.setRenderPipelineState(pipeline)
            encoder.setVertexBuffer(buffer, offset: 0, index: BufferIndex.uniforms.rawValue)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            encoder.endEncoding()
            command.commit()
            await command.completed()
            try #require(command.status == .completed)
            var pixels = [SIMD4<Float>](repeating: .zero, count: Self.side * Self.side)
            pixels.withUnsafeMutableBytes {
                texture.getBytes($0.baseAddress!, bytesPerRow: Self.side * 16,
                                 from: MTLRegionMake2D(0, 0, Self.side, Self.side), mipmapLevel: 0)
            }

            // The proxy's ray, in double precision: the model-space point under
            // the pixel centre at an arbitrary depth, minus the camera.
            let inverseViewProjection = Self.double(projection * modelView).inverse
            let camera = Self.double(modelView).inverse * SIMD4<Double>(0, 0, 0, 1)
            var uncovered = 0
            for y in 0..<Self.side {
                for x in 0..<Self.side {
                    let pixel = pixels[y * Self.side + x]
                    if pixel.w != 1 { uncovered += 1; continue }
                    let ndc = SIMD2<Double>((Double(x) + 0.5) / Double(Self.side) * 2 - 1,
                                            1 - (Double(y) + 0.5) / Double(Self.side) * 2)
                    let point = inverseViewProjection * SIMD4<Double>(ndc.x, ndc.y, 0.5, 1)
                    let expected = simd_normalize(SIMD3(point.x, point.y, point.z) / point.w
                                                  - SIMD3(camera.x, camera.y, camera.z))
                    let observed = SIMD3<Double>(Double(pixel.x), Double(pixel.y), Double(pixel.z))
                    worstError = max(worstError, simd_length(observed - expected))
                }
            }
            #expect(uncovered == 0, "Uncovered pixels at scale \(scale), runtime shader: \(runtimeCompiled)")
        }
        // In units of one pixel's angular size (the vertical one, the larger).
        // What remains is the rasterizer's sub-pixel vertex snapping and float
        // interpolation, which the proxy mesh shared; its subtraction of the
        // camera added an error that grew with the camera's distance from the
        // model origin, which the far-camera case would expose.
        let pixelAngle = 2 * tan(Double.pi / 6) / Double(Self.side)
        print("Fullscreen triangle rays (runtime shader: \(runtimeCompiled)): worst direction error "
            + "\(worstError) = \(worstError / pixelAngle) px")
        #expect(worstError < 0.002 * pixelAngle)
    }

    private static func double(_ m: simd_float4x4) -> simd_double4x4 {
        func column(_ c: SIMD4<Float>) -> SIMD4<Double> { SIMD4<Double>(Double(c.x), Double(c.y), Double(c.z), Double(c.w)) }
        return simd_double4x4(columns: (column(m.columns.0), column(m.columns.1), column(m.columns.2), column(m.columns.3)))
    }
}
