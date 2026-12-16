import Foundation
import Metal
import simd
import Testing
@testable import Threshold

@Suite("Fragment feature specialization", .serialized)
struct FragmentSpecializationTests {
    @Test("Live geometry uses the same iteration mismatch and snapped power as a settled frame")
    func liveGeometry() {
        let settings = RenderSettings()
        settings.withPersistenceSuppressed {
            settings.fractalType = .mandelbulb
            var params = FractalModelType.mandelbulb.defaultFormulaParams()
            FormulaCatalog.setParam(&params, index: 0, value: 8.005)
            settings.formulaParams = params
            settings.deIterationMismatch = -2
            let frame = settings.snapshot()
            let exact = FragmentPipelineIdentity.mainPass(for: frame)
            var eye = Uniforms()
            eye.formulaParams = frame.formulaParams
            frame.applyCompositorGeometry(to: &eye)
            #expect(eye.fractalIterations == Int32(max(0, frame.fractalIterations - 2)))
            #expect(eye.fractalIterations == exact.iterations)
            #expect(eye.formulaParams.params.0 == 8 && exact.power == 8)
        }
    }

    @Test("Only moving specialization constants keep numeric values live")
    func animatedConstants() {
        var drivers = ShaderParameterDrivers()
        drivers.keyframeChannels = [.iterations]
        #expect(!drivers.drivesSpecialization)
        drivers.playing = true
        #expect(drivers.drivesSpecialization)
        drivers.playing = false
        drivers.cycleSlots = [0]
        #expect(!drivers.drivesSpecialization)
        drivers.fractalType = .mandelbulb
        #expect(drivers.drivesSpecialization)
        drivers.cycleSlots = []
        drivers.mappings = [
            MusicReactiveMapping(target: .iterations, source: .bass, amount: 1, isEnabled: true),
            MusicReactiveMapping(target: .glow, source: .bass, amount: 1, isEnabled: true)
        ]
        #expect(drivers.drivesSpecialization)
        drivers.isolatedMapping = drivers.mappings[1].id
        #expect(!drivers.drivesSpecialization)
    }

    @Test("Shader literals override poisoned uniform bytes while adjacent live values still update")
    func sceneParameterLiteralReads() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let queue = try #require(device.makeCommandQueue())
        let probe = """
        kernel void readParameterBake(constant Uniforms& u [[buffer(0)]],
                                      device float* output [[buffer(1)]],
                                      uint index [[thread_position_in_grid]]) {
            FormulaParams formula = SCENE_PARAM(u, formulaParams);
            float4 stop = bakedGradientStop(u.colorScheme.gradientStops, index);
            SpaceWarpOp warp = bakedWarpOp(u.spaceWarpStack.ops, index);
            ScenePrimitiveGPU shape = bakedScenePrimitive(u.sceneFields.scenePrimitives, index);
            HandFieldParams hand = bakedUniform_handField(u.handField);
            output += index * 10;
            output[0] = SCENE_PARAM(u, fractalScale);
            output[1] = formula.params[index];
            output[2] = formula.rotMatrix1[0][index];
            output[3] = stop.x;
            output[4] = stop.y;
            output[5] = warp.strength;
            output[6] = warp.p1;
            output[7] = shape.positionScale.x;
            output[8] = hand.strength;
            output[9] = hand.leftHand.x;
        }
        """
        let source = try CustomShaderCompiler.synthesizeSource(fractal: nil, spaceWarp: nil, profile: .fragment)
        // This compute test needs the production ABI and parameter accessors only.
        // Compiling every bundled formula and fragment entry point adds substantial
        // Metal compiler work; the render parity test below exercises those paths.
        let formulas = try #require(source.range(of: "namespace BundledFormulas {"))
        let library = try await device.makeLibrary(source: String(source[..<formulas.lowerBound]) + "\n" + probe, options: nil)
        var original = Uniforms()
        original.fractalScale = 3
        original.formulaParams.params.0 = 4
        original.formulaParams.rotMatrix1.columns.0.x = 5
        original.colorScheme.gradientStops.0.x = 6
        original.spaceWarpStack.ops.0.strength = 7
        original.sceneFields.scenePrimitives.0.positionScale.x = 8
        original.handField.strength = 9
        let words = ShaderParameterLayout.capture(original)
        let constants = MTLFunctionConstantValues()
        // The seven distinctive values above are baked; every other word remains live.
        ShaderParameterLayout.apply(words.map { bits in
            guard let bits, (3...9).contains(Float(bitPattern: bits)) else { return nil }
            return bits
        }, to: constants)
        let function = try await library.makeFunction(name: "readParameterBake", constantValues: constants)
        let pipeline = try await device.makeComputePipelineState(function: function)
        let output = try #require(device.makeBuffer(length: 20 * MemoryLayout<Float>.stride, options: .storageModeShared))

        for driving: Float in [11, 17] {
            var live = Uniforms() // every baked word now contains zero in the bound buffer
            live.formulaParams.params.1 = driving
            live.formulaParams.rotMatrix1.columns.0.y = driving
            live.colorScheme.gradientStops.0.y = driving
            live.colorScheme.gradientStops.1.x = driving
            live.spaceWarpStack.ops.0.p1 = driving
            live.spaceWarpStack.ops.1.strength = driving
            live.sceneFields.scenePrimitives.1.positionScale.x = driving
            live.handField.leftHand.x = driving
            let command = try #require(queue.makeCommandBuffer())
            let encoder = try #require(command.makeComputeCommandEncoder())
            encoder.setComputePipelineState(pipeline)
            encoder.setBytes(&live, length: MemoryLayout<Uniforms>.stride, index: 0)
            encoder.setBuffer(output, offset: 0, index: 1)
            encoder.dispatchThreads(MTLSize(width: 2, height: 1, depth: 1),
                                    threadsPerThreadgroup: MTLSize(width: 2, height: 1, depth: 1))
            encoder.endEncoding()
            await withCheckedContinuation { done in
                command.addCompletedHandler { _ in done.resume() }
                command.commit()
            }
            try #require(command.status == .completed)
            let values = UnsafeBufferPointer(start: output.contents().assumingMemoryBound(to: Float.self), count: 20)
            #expect(Array(values.prefix(10)) == [3, 4, 5, 6, driving, 7, driving, 8, 9, driving])
            #expect(Array(values.suffix(10)) == [3, driving, driving, driving, 0, driving, 0, driving, 9, driving])
        }
    }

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

    @Test("Live variants share numeric edits and stay scoped to the active formula and library")
    func variantIdentity() {
        let frame = RenderSettings().snapshot()
        let base = FragmentPipelineIdentity.mainPass(for: frame)
        var edited = base
        edited.iterations += 3
        edited.shadowIterations += 1
        edited.qualityMode = (edited.qualityMode + 1) % 3
        edited.power = 7
        #expect(base != edited)
        #expect(base.variant(.balanced) == edited.variant(.balanced))
        #expect(base.variant(.balanced).cacheKey == edited.variant(.balanced).cacheKey)
        edited.neon.toggle()
        edited.bubble.toggle()
        edited.spaceWarp.toggle()
        edited.warpTypeMask = 123
        edited.shadows = nil
        #expect(base.variant(.balanced).cacheKey != edited.variant(.balanced).cacheKey)
        #expect(base.interactive == edited.interactive)
        #expect(base.interactive.cacheKey == edited.interactive.cacheKey)
        let keys = CompositorShaderStage.preference.map { base.variant($0).cacheKey }
        #expect(Set(keys).count == 3)
        edited.shaderHash = "custom"
        #expect(base.interactive.cacheKey != edited.interactive.cacheKey)
        edited.shaderHash = nil
        edited.fractalType += 1
        #expect(base.interactive.cacheKey != edited.interactive.cacheKey)
    }

    @Test("A drag keeps compatible specialization and cannot queue builds")
    func stages() {
        typealias Stage = CompositorShaderStage
        let live = Stage.requested(interacting: true, recentEdits: false)
        #expect(live == .interactive)
        #expect(live.buildStage == nil)
        #expect(Stage.preference == [.settled, .balanced, .interactive])
        let recent = Stage.requested(interacting: false, recentEdits: true)
        #expect(recent == .balanced)
        #expect(recent.buildStage == .balanced)
        let idle = Stage.requested(interacting: false, recentEdits: false)
        #expect(idle == .settled)
        #expect(idle.buildStage == .settled)
    }

    @Test("Stationary geometry keeps exact shaders, including silent mappings and unrelated gestures")
    func idleSpecialization() {
        var activity = CompositorShaderActivity()
        let id = FragmentPipelineIdentity.mainPass(for: RenderSettings().snapshot())
        #expect(activity.stage(for: id, previous: nil, interacting: false, driven: true, now: 0) == .settled)
        #expect(activity.stage(for: id, previous: id, interacting: true, driven: false, now: 1) == .interactive)
        #expect(activity.stage(for: id, previous: id, interacting: false, driven: true, now: 3) == .settled)
        var edited = id
        edited.iterations += 1
        #expect(activity.stage(for: edited, previous: id, interacting: false, driven: true, now: 4) == .balanced)
        #expect(activity.stage(for: edited, previous: edited, interacting: false, driven: true, now: 23) == .balanced)
        #expect(activity.stage(for: edited, previous: edited, interacting: false, driven: true, now: 24) == .settled)
        edited.power = 12
        #expect(activity.stage(for: edited, previous: id, interacting: false, driven: false, now: 25) == .balanced)
        #expect(activity.stage(for: edited, previous: edited, interacting: false, driven: false, now: 27) == .settled)
    }

    @Test("New gates preserve stereo fragment color and depth for all combinations and custom formulas")
    func gpuParity() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let queue = try #require(device.makeCommandQueue())
        let formula = try #require(EmbeddedFormula.studioDraft(for: .mandelbox,
            parameterValues: FractalModelType.mandelbox.defaultFormulaParams(), mandelboxScale: 2.8))
        // Execute the actual shared fragment body over a deterministic stereo ray
        // grid. Exercise the live modes above and below both lighting cutoffs.
        let source = try CustomShaderCompiler.synthesizeSource(fractal: formula, spaceWarp: nil, profile: .fragment) + """
        \n vertex ColorInOut parityVertex(uint id [[vertex_id]]) {
            float2 p = id == 0 ? float2(-1, -1) : (id == 1 ? float2(3, -1) : float2(-1, 3));
            ColorInOut value = {};
            value.position = float4(p, 0, 1);
            value.modelPos = float3(p, 0);
            return value;
        }
        struct ParityOutput { float4 color [[color(0)]]; float depth [[color(1)]]; };
        fragment ParityOutput featureParity(ColorInOut in [[stage_in]],
                                             constant UniformsArray& u [[buffer(0)]],
                                             constant uint& eye [[buffer(1)]]) {
            FragmentOutput value = fragmentMain(in, u.uniforms[eye], in.position.xy, 1.0f, nullptr, false);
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
            for trial in 0..<18 {
                let mask = trial < 16 ? trial : 8
                let iterations = trial == 16 ? 7 : (trial == 17 ? 8 : 10)
                settings.withPersistenceSuppressed {
                    settings.baseFractalIterations = iterations
                    settings.fractalIterations = iterations
                    settings.sphereProjectionEnabled = mask & 4 != 0
                    settings.shadowsEnabled = mask & 8 != 0
                }
                let frame = settings.snapshot()
                var exact = FragmentPipelineIdentity(settings: frame, iterations: iterations, neon: false)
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
                var variants = [baseline.makeConstants(), exact.makeConstants()]
                if mask == 0 || mask == 14 {
                    let literals = exact.makeConstants()
                    ShaderParameterLayout.apply(ShaderParameterLayout.capture(uniforms, second: right), to: literals)
                    variants.append(literals)
                }
                if mask == 0 || mask == 14 || trial >= 16 {
                    variants.append(exact.interactive.makeConstants())
                    variants.append(exact.variant(.balanced).makeConstants())
                }
                for constants in variants {
                    let function = try await library.makeFunction(name: "featureParity", constantValues: constants)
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
                        encoder.setFragmentBuffer(input, offset: 0, index: 0)
                        var eyeIndex = UInt32(eye)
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
                for variant in results.dropFirst() {
                    for i in results[0].indices {
                        for lane in 0..<4 {
                            try #require(results[0][i][lane].isFinite && variant[i][lane].isFinite)
                            let delta = abs(results[0][i][lane] - variant[i][lane])
                            if i.isMultiple(of: 2) { maxColor = max(maxColor, delta) }
                            else { maxDepth = max(maxDepth, delta) }
                        }
                    }
                }
                if trial < 16 { baselineImages[mask] = results[0] }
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
