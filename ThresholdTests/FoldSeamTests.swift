import Foundation
import Metal
import simd
import Testing
@testable import Threshold

@Suite("Glowing fold seams", .serialized)
struct FoldSeamTests {
    private static func configured(_ settings: RenderSettings) {
        settings.withPersistenceSuppressed {
            settings.fractalType = .mandelbox
            settings.baseFractalIterations = 10
            settings.fractalIterations = 10
            settings.baseMaxRaySteps = 128
            settings.maxRaySteps = 128
            settings.fractalScale = 2.8
            settings.safetyBubbleEnabled = false
        }
    }

    @Test("Only the switch picks the variant; the sliders never recompile")
    func identityFollowsTheToggleOnly() {
        let settings = RenderSettings()
        Self.configured(settings)
        let off = FragmentPipelineIdentity(settings: settings.snapshot(), iterations: 10, neon: false)
        #expect(off.foldSeams == nil)
        #expect(!off.cacheKey.contains("_FS"))

        var seams = FoldSeamEffect()
        seams.enabled = true
        settings.withPersistenceSuppressed { settings.foldSeamEffect = seams }
        let on = FragmentPipelineIdentity(settings: settings.snapshot(), iterations: 10, neon: false)
        #expect(on.foldSeams == true)
        #expect(on.cacheKey.contains("_FS1"))
        #expect(on.prewarmed.cacheKey.contains("_FS1"))

        seams.intensity = 3.2
        seams.sharpness = 1500
        seams.depth = 7
        seams.color = SIMD3(0.1, 0.9, 0.4)
        settings.withPersistenceSuppressed { settings.foldSeamEffect = seams }
        #expect(FragmentPipelineIdentity(settings: settings.snapshot(), iterations: 10, neon: false) == on)
    }

    @Test("Music drives the seams and the first Kaleidoscope layer")
    func musicReachesSeamsAndKaleidoscope() throws {
        let targets = MusicReactiveTarget.availableCases.compactMap(\.parameterTargetID)
        for id in [ParameterTargetID.Effect.foldSeamIntensity, ParameterTargetID.Effect.foldSeamSharpness,
                   ParameterTargetID.Effect.kaleidoscopeSegments, ParameterTargetID.Effect.kaleidoscopeSpin,
                   ParameterTargetID.Effect.kaleidoscopeCentreX] {
            #expect(targets.contains(id))
        }
        let settings = RenderSettings()
        settings.withPersistenceSuppressed {
            settings.filterLayers = [PostFilterLayer(filter: .custom(CustomFilterSettings(effect: BundledFilterEffects.kaleidoscope)))]
        }
        let pipeline = ParameterPipeline()
        pipeline.dispatchAudio([
            ParameterOperation(targetID: ParameterTargetID.Effect.kaleidoscopeSegments, source: .audio, value: 2, frameIndex: 1),
            ParameterOperation(targetID: ParameterTargetID.Effect.foldSeamIntensity, source: .audio, value: 0.5, frameIndex: 1),
        ], settings: settings)
        let layer = try #require(settings.filterLayers.first?.custom)
        #expect(layer.value(at: 0) > 6, "Audio should push the segments above the base of 6")
        #expect(settings.foldSeamEffect.intensity > FoldSeamEffect().intensity)
        // The snapshot the renderers draw carries the modulated value.
        #expect(settings.snapshot().filterLayers.first?.custom?.value(at: 0) == layer.value(at: 0))
    }

    @Test("Reset Centre puts the Kaleidoscope's centre back and leaves the rest")
    func kaleidoscopeResetCentre() {
        var settings = CustomFilterSettings(effect: BundledFilterEffects.kaleidoscope)
        #expect(settings.isAtDefault(LightingConfig.kaleidoscopeCentreIndices))
        settings.setValue(0.1, at: 3)
        settings.setValue(0.9, at: 4)
        settings.setValue(9, at: 0)
        #expect(!settings.isAtDefault(LightingConfig.kaleidoscopeCentreIndices))
        settings.resetValues(at: LightingConfig.kaleidoscopeCentreIndices)
        #expect(settings.value(at: 3) == 0.5 && settings.value(at: 4) == 0.5)
        #expect(settings.value(at: 0) == 9)
    }

    @Test("Seams survive a save and a reload")
    func roundTrip() throws {
        var lighting = LightingConfig()
        lighting.foldSeamEffect.enabled = true
        lighting.foldSeamEffect.depth = 5
        lighting.foldSeamEffect.color = SIMD3(0.2, 0.4, 1)
        let decoded = try JSONDecoder().decode(LightingConfig.self, from: JSONEncoder().encode(lighting))
        #expect(decoded.foldSeamEffect == lighting.foldSeamEffect)
        // A scene saved before seams existed decodes with them off.
        let legacy = try JSONDecoder().decode(LightingConfig.self, from: JSONEncoder().encode(LightingConfig()))
        #expect(legacy.foldSeamEffect == FoldSeamEffect())
    }

    @Test("The seam variant compiles, glows on the surface and leaves depth alone")
    func gpuSeamsGlow() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let queue = try #require(device.makeCommandQueue())
        let formula = try #require(EmbeddedFormula.studioDraft(for: .mandelbox,
            parameterValues: FractalModelType.mandelbox.defaultFormulaParams(), mandelboxScale: 2.8))
        // The shared fragment body over a small ray grid, drawing the built-in
        // Mandelbox (the synthesized source carries every bundled formula).
        let source = try CustomShaderCompiler.synthesizeSource(fractal: formula, spaceWarp: nil, profile: .fragment) + """
        \n vertex ColorInOut seamVertex(uint id [[vertex_id]]) {
            float2 p = id == 0 ? float2(-1, -1) : (id == 1 ? float2(3, -1) : float2(-1, 3));
            ColorInOut value = {};
            value.position = float4(p, 0, 1);
            value.modelPos = float3(p, 0);
            return value;
        }
        struct SeamOutput { float4 color [[color(0)]]; float depth [[color(1)]]; };
        fragment SeamOutput seamFragment(ColorInOut in [[stage_in]], constant UniformsArray& u [[buffer(0)]]) {
            FragmentOutput value = fragmentMain(in, u.uniforms[0], in.position.xy, 1.0f, nullptr, false);
            return { value.color, value.depth };
        }
        """
        let library = try await device.makeLibrary(source: source, options: nil)
        let settings = RenderSettings()
        Self.configured(settings)
        var seams = FoldSeamEffect()
        seams.enabled = true
        seams.intensity = 2
        seams.sharpness = 100
        settings.withPersistenceSuppressed { settings.foldSeamEffect = seams }
        let frame = settings.snapshot()
        let identity = FragmentPipelineIdentity(settings: frame, iterations: 10, neon: false)
        var plain = identity
        plain.foldSeams = nil
        var uniforms = Self.uniforms(frame)
        #expect(uniforms.foldSeams.intensity == 2)

        func render(_ identity: FragmentPipelineIdentity, _ uniforms: Uniforms) async throws -> (color: [SIMD4<Float>], depth: [Float]) {
            var pair = UniformsArray(uniforms: (uniforms, uniforms))
            return try await Self.draw(device: device, queue: queue, library: library,
                                       constants: identity.makeConstants(), uniforms: &pair)
        }
        let withSeams = try await render(identity, uniforms)
        let without = try await render(plain, uniforms)
        let glow = zip(withSeams.color, without.color).map { pair -> Float in
            let difference = pair.0 - pair.1
            return difference.x + difference.y + difference.z
        }
        #expect(glow.allSatisfy { $0 >= -1e-3 })
        #expect(glow.reduce(0, +) > 0.5, "Seams should add emission somewhere on the surface")
        #expect(withSeams.depth == without.depth)
        uniforms.foldSeams.intensity = 0
        let dark = try await render(identity, uniforms)
        #expect(dark.color == without.color, "Zero intensity draws exactly the plain image")
    }

    private static func draw(device: MTLDevice, queue: MTLCommandQueue, library: MTLLibrary,
                             constants: MTLFunctionConstantValues,
                             uniforms: inout UniformsArray) async throws -> (color: [SIMD4<Float>], depth: [Float]) {
        let function = try await library.makeFunction(name: "seamFragment", constantValues: constants)
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: "seamVertex")
        descriptor.fragmentFunction = function
        descriptor.colorAttachments[0].pixelFormat = .rgba32Float
        descriptor.colorAttachments[1].pixelFormat = .r32Float
        let pipeline = try await device.makeRenderPipelineState(descriptor: descriptor)
        func texture(_ format: MTLPixelFormat) throws -> MTLTexture {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: 32, height: 32, mipmapped: false)
            descriptor.storageMode = .shared
            descriptor.usage = .renderTarget
            return try #require(device.makeTexture(descriptor: descriptor))
        }
        let color = try texture(.rgba32Float), depth = try texture(.r32Float)
        let input = try #require(device.makeBuffer(bytes: &uniforms, length: MemoryLayout<UniformsArray>.stride,
                                                   options: .storageModeShared))
        let command = try #require(queue.makeCommandBuffer())
        let pass = MTLRenderPassDescriptor()
        for (index, texture) in [color, depth].enumerated() {
            pass.colorAttachments[index].texture = texture
            pass.colorAttachments[index].loadAction = .clear
            pass.colorAttachments[index].storeAction = .store
        }
        let encoder = try #require(command.makeRenderCommandEncoder(descriptor: pass))
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentBuffer(input, offset: 0, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        command.commit()
        await command.completed()
        try #require(command.status == .completed)
        var colors = [SIMD4<Float>](repeating: .zero, count: 1024)
        var depths = [Float](repeating: 0, count: 1024)
        colors.withUnsafeMutableBytes {
            color.getBytes($0.baseAddress!, bytesPerRow: 32 * 16, from: MTLRegionMake2D(0, 0, 32, 32), mipmapLevel: 0)
        }
        depths.withUnsafeMutableBytes {
            depth.getBytes($0.baseAddress!, bytesPerRow: 32 * 4, from: MTLRegionMake2D(0, 0, 32, 32), mipmapLevel: 0)
        }
        return (colors, depths)
    }

    private static func uniforms(_ settings: RenderSettingsSnapshot) -> Uniforms {
        var view = matrix_identity_float4x4
        view.columns.3 = SIMD4(0, 0, -3, 1)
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
