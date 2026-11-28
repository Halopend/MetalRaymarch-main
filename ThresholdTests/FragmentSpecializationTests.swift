import Foundation
import Metal
import simd
import Testing
@testable import Threshold

@Suite("Fragment feature specialization", .serialized)
struct FragmentSpecializationTests {
    @Test("Every feature gate changes identity; preset fallbacks leave device gates dynamic")
    func identityAndPrewarm() {
        let settings = RenderSettings()
        settings.withPersistenceSuppressed {
            settings.fractalType = .mandelbox
            settings.baseFractalIterations = 10
            settings.fractalIterations = 10
            settings.baseMaxRaySteps = 128
            settings.maxRaySteps = 128
            let frame = settings.snapshot()
            let identity = FragmentPipelineIdentity(settings: frame, iterations: 10,
                                                    neon: frame.colorSchemeParams.neonIntensity > 0)
            let preset = FractalPreset.fromSettings(settings, name: "Parity")
            #expect(identity.prewarmed.cacheKey == preset.pipelineCacheKey)
            // The step budget is a uniform: dragging it must not select (or
            // compile) another pipeline.
            settings.baseMaxRaySteps = 200
            settings.maxRaySteps = 200
            #expect(FragmentPipelineIdentity(settings: settings.snapshot(), iterations: 10,
                                             neon: identity.neon) == identity)
            #expect(identity.scenePrimitives == false)
            #expect(identity.bubbleSphere == nil || frame.bakesSphereBubble)
            var sphere = identity
            sphere.bubbleSphere = true
            #expect(sphere.cacheKey != identity.prewarmed.cacheKey && sphere.cacheKey.contains("_BS1"))
            #expect(sphere.prewarmed.cacheKey == identity.prewarmed.cacheKey)
            for axis in [\FragmentPipelineIdentity.hands, \.sphereProjection, \.shadows, \.scenePrimitives,
                         \.smartAdvance] {
                var off = identity, on = identity
                off[keyPath: axis] = false
                on[keyPath: axis] = true
                #expect(off != on)
                #expect(off.cacheKey != on.cacheKey)
            }
            var anotherLibrary = identity
            anotherLibrary.shaderHash = "different-source"
            #expect(anotherLibrary.cacheKey != identity.cacheKey)
            var secondary = identity
            secondary.shadowIterations += 1
            #expect(secondary.cacheKey != identity.cacheKey)
            settings.sphereProjectionEnabled.toggle()
            settings.shadowsEnabled.toggle()
            #expect(identity == FragmentPipelineIdentity(settings: frame, iterations: 10,
                                                        neon: frame.colorSchemeParams.neonIntensity > 0))
            #expect(identity != FragmentPipelineIdentity(settings: settings.snapshot(), iterations: 10, neon: identity.neon))
        }
    }

    @Test("New gates preserve stereo fragment color and depth for all combinations and custom formulas")
    func gpuParity() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let queue = try #require(device.makeCommandQueue())
        let formula = try #require(EmbeddedFormula.studioDraft(for: .mandelbox,
            parameterValues: FractalModelType.mandelbox.defaultFormulaParams(), mandelboxScale: 2.8))
        // Execute the actual shared fragment body over a deterministic stereo ray
        // grid. Only the newly baked gates differ; existing quality/iteration
        // constants stay identical to the baseline specialized pipeline.
        let source = try CustomShaderCompiler.synthesizeSource(fractal: formula, spaceWarp: nil, profile: .fragment) + """
        \n vertex ColorInOut parityVertex(uint id [[vertex_id]],
                                         constant UniformsArray& u [[buffer(0)]],
                                         constant uint& eye [[buffer(1)]]) {
            float2 p = id == 0 ? float2(-1, -1) : (id == 1 ? float2(3, -1) : float2(-1, 3));
            ColorInOut value = {};
            value.position = float4(p, 0, 1);
            // Rays from the eye through the model-space plane z = 0 at (p, 0).
            float3 cameraPos = (u.uniforms[eye].inverseModelViewMatrix * float4(0, 0, 0, 1)).xyz;
            value.rayDir = float3(p, 0) - cameraPos;
            return value;
        }
        struct ParityOutput { float4 color [[color(0)]]; float depth [[color(1)]]; };
        fragment ParityOutput featureParity(ColorInOut in [[stage_in]],
                                             constant UniformsArray& u [[buffer(0)]],
                                             constant uint& eye [[buffer(1)]]) {
            // Scene fields from slot 0, the eye's own matrices from its slot,
            // as the compositor entry point reads them.
            FragmentOutput value = fragmentMain(in, u.uniforms[0], u.uniforms[eye], uniformMarchFootprint(u.uniforms[eye]),
                                                in.position.xy, 1.0f, nullptr, false);
            return { value.color, value.depth };
        }
        """
        let library = try await device.makeLibrary(source: source, options: nil)
        let settings = RenderSettings()
        settings.withPersistenceSuppressed {
            settings.fractalType = .mandelbox
            settings.baseFractalIterations = 10
            settings.fractalIterations = 10
            settings.baseMaxRaySteps = 128
            settings.maxRaySteps = 128
            settings.fractalScale = 2.8
            settings.safetyBubbleEnabled = false
            settings.sphereProjectionBlend = 0.4
        }
        var observedColorError: Float = 0, observedDepthError: Float = 0
        for custom in [false, true] {
            var baselineImages: [Int: [SIMD4<Float>]] = [:]
            for mask in 0..<16 {
                settings.withPersistenceSuppressed {
                    settings.sphereProjectionEnabled = mask & 4 != 0
                    settings.shadowsEnabled = mask & 8 != 0
                }
                let frame = settings.snapshot()
                var exact = FragmentPipelineIdentity(settings: frame, iterations: 10, neon: false)
                exact.hands = mask & 2 != 0
                if custom { exact.fractalType = FractalModelType.custom.rawValue; exact.spaceWarp = true }
                var baseline = exact
                baseline.hands = nil
                baseline.sphereProjection = nil; baseline.shadows = nil
                var uniforms = Self.uniforms(frame, eye: -0.03)
                uniforms.fractalType = exact.fractalType
                uniforms.handField.enabled = exact.hands == true ? 1 : 0
                uniforms.handField.radius = 0.8
                uniforms.handField.strength = 0.7
                uniforms.handField.shape = SIMD4(1, 0.3, 0.5, 0.2)
                uniforms.handField.leftHand = SIMD4(0.3, 0, 0.8, 1)
                var right = uniforms
                right.inverseModelViewMatrix.columns.3.x = 0.03
                right.modelViewMatrix.columns.3.x = -0.03
                var pair = UniformsArray(uniforms: (uniforms, right))
                let input = try #require(device.makeBuffer(bytes: &pair, length: MemoryLayout<UniformsArray>.stride, options: .storageModeShared))
                var results: [[SIMD4<Float>]] = []
                for identity in [baseline, exact] {
                    let function = try await library.makeFunction(name: "featureParity", constantValues: identity.makeConstants())
                    let descriptor = MTLRenderPipelineDescriptor()
                    descriptor.vertexFunction = library.makeFunction(name: "parityVertex")
                    descriptor.fragmentFunction = function
                    descriptor.colorAttachments[0].pixelFormat = .rgba32Float
                    descriptor.colorAttachments[1].pixelFormat = .r32Float
                    let pipeline = try await device.makeRenderPipelineState(descriptor: descriptor)
                    func texture(_ format: MTLPixelFormat) throws -> MTLTexture {
                        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: 16, height: 16, mipmapped: false)
                        descriptor.textureType = .type2DArray
                        descriptor.arrayLength = 2
                        descriptor.storageMode = .shared
                        descriptor.usage = .renderTarget
                        return try #require(device.makeTexture(descriptor: descriptor))
                    }
                    let color = try texture(.rgba32Float), depth = try texture(.r32Float)
                    let command = try #require(queue.makeCommandBuffer())
                    for eye in 0..<2 {
                        let pass = MTLRenderPassDescriptor()
                        for (index, texture) in [color, depth].enumerated() {
                            pass.colorAttachments[index].texture = texture
                            pass.colorAttachments[index].slice = eye
                            pass.colorAttachments[index].loadAction = .clear
                            pass.colorAttachments[index].storeAction = .store
                        }
                        let encoder = try #require(command.makeRenderCommandEncoder(descriptor: pass))
                        encoder.setRenderPipelineState(pipeline)
                        encoder.setVertexBuffer(input, offset: 0, index: 0)
                        encoder.setFragmentBuffer(input, offset: 0, index: 0)
                        var eyeIndex = UInt32(eye)
                        encoder.setVertexBytes(&eyeIndex, length: 4, index: 1)
                        encoder.setFragmentBytes(&eyeIndex, length: 4, index: 1)
                        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
                        encoder.endEncoding()
                    }
                    command.commit()
                    await command.completed()
                    try #require(command.status == .completed)
                    var pixels: [SIMD4<Float>] = []
                    for eye in 0..<2 {
                        var colors = [SIMD4<Float>](repeating: .zero, count: 256)
                        var depths = [Float](repeating: 0, count: 256)
                        colors.withUnsafeMutableBytes {
                            color.getBytes($0.baseAddress!, bytesPerRow: 16 * 16, bytesPerImage: 256 * 16,
                                from: MTLRegionMake2D(0, 0, 16, 16), mipmapLevel: 0, slice: eye)
                        }
                        depths.withUnsafeMutableBytes {
                            depth.getBytes($0.baseAddress!, bytesPerRow: 16 * 4, bytesPerImage: 256 * 4,
                                from: MTLRegionMake2D(0, 0, 16, 16), mipmapLevel: 0, slice: eye)
                        }
                        for pixel in 0..<256 { pixels += [colors[pixel], SIMD4(depths[pixel], 0, 0, 0)] }
                    }
                    results.append(pixels)
                }

                var maxColor: Float = 0, maxDepth: Float = 0
                for i in 0..<1024 {
                    for lane in 0..<4 {
                        try #require(results[0][i][lane].isFinite && results[1][i][lane].isFinite)
                        let delta = abs(results[0][i][lane] - results[1][i][lane])
                        if i.isMultiple(of: 2) { maxColor = max(maxColor, delta) }
                        else { maxDepth = max(maxDepth, delta) }
                    }
                }
                baselineImages[mask] = results[0]
                observedColorError = max(observedColorError, maxColor)
                observedDepthError = max(observedDepthError, maxDepth)
                #expect(maxColor <= 0.001, "color: custom=\(custom) mask=\(mask) error=\(maxColor)")
                #expect(maxDepth <= 0.00001, "depth: custom=\(custom) mask=\(mask) error=\(maxDepth)")
                #expect(results[0].enumerated().contains { $0.offset.isMultiple(of: 2) && $0.element.x > 0.01 })
                #expect(results[0].enumerated().contains { !$0.offset.isMultiple(of: 2) && $0.element.x < 0.999 })
            }
            for bit in [2, 4, 8] {
                #expect((0..<16).contains { mask in
                    mask & bit == 0 && baselineImages[mask] != baselineImages[mask | bit]
                }, "Fixture did not exercise feature bit \(bit), custom=\(custom)")
            }
        }
        print("Fragment feature parity maximum errors: color=\(observedColorError), depth=\(observedDepthError)")
    }

    private static func uniforms(_ settings: RenderSettingsSnapshot, eye: Float) -> Uniforms {
        var view = matrix_identity_float4x4
        view.columns.3 = SIMD4(-eye, 0, -3, 1)
        let projection = RenderPrecompute.makePerspectiveProjection(fovyRadians: .pi / 3, aspect: 1, nearZ: 0.01, farZ: 500)
        let platform = UniformsPlatformInputs(
            projectionMatrix: projection, modelViewMatrix: view, inverseModelViewMatrix: view.inverse,
            modelToWorldMatrix: matrix_identity_float4x4, boundSpaceWorldToLocalMatrix: matrix_identity_float4x4,
            maxViewDistance: 40, coneMarchScale: 0, pixelFootprintPerDist: 0,
            safetyBubbleRadiusMeters: settings.safetyBubbleRadius, handField: .off,
            precomputedFractal: RenderPrecompute.makePrecomputedFractal(from: settings),
            precomputedLighting: RenderPrecompute.makePrecomputedLighting(time: 1, lightingMode: settings.lightingMode,
                audioLevel: 0, bassLevel: 0, midLevel: 0, trebleLevel: 0, beatIntensity: 0,
                vibrance: settings.colorSchemeParams.vibrance, lightingSoftness: settings.lightingSoftness),
            precomputedAudio: RenderPrecompute.makePrecomputedAudio(from: settings),
            precomputedFog: RenderPrecompute.makePrecomputedFog(from: settings), colorScheme: settings.colorSchemeParams,
            floorPlane: SIMD4(0, 1, 0, 0), floorCenterRadius: .zero,
            benchCollectSteps: 0, benchAblate: 0, passthroughBackground: 0,
            boundingFogEnabled: 0, boundingShadowDepth: 0, boundingShapeType: 0, boundingShapeCenter: .zero,
            boundToSpaceMode: 0, boundSpaceSize: SIMD3(4, 4, 4), boundAmbientStrength: 0)
        return assembleUniforms(settings: settings, effectiveScale: 1, time: 1, platform: platform)
    }
}
