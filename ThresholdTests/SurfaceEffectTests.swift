import Foundation
import Metal
import simd
import Testing
@testable import Threshold

@Suite("Portable surface effects", .serialized)
struct SurfaceEffectTests {
    @Test func bundledFileMatchesStaticEffect() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let container = try EmbeddedFormulaContainer.decode(fromContainerAt:
            root.appendingPathComponent("Threshold/Examples/Formulas/Simple Surface.threshfx"))
        #expect(container.formula.sourceHash == BundledSurfaceEffects.simple.sourceHash)
        #expect(container.formula.effectKind == .surface)
        #expect(SurfaceEffectConfig(effect: container.formula).customEffect == nil)
        var edited = container.formula
        edited.metalSource += "\n// User revision"
        #expect(SurfaceEffectConfig(effect: edited).customEffect != nil)
        edited.metalSource = "float3 somethingElse() { return float3(1); }"
        #expect(throws: (any Error).self) { try edited.validate() }
    }

    @Test @MainActor func legacyAndPortableSceneRoundTrip() throws {
        let settings = RenderSettings()
        var legacy = FractalPreset(name: "Legacy Simple")
        legacy.lightingMode = .simple
        legacy.simpleAmbientFill = 0.37
        legacy.apply(to: settings)
        #expect(settings.surfaceEffect.effect == BundledSurfaceEffects.simple)
        #expect(settings.surfaceEffect.value(at: 0) == 0.37)
        #expect(!settings.surfaceEffect.useSceneColors)
        var effect = BundledSurfaceEffects.simple
        effect.id = "test.surface.custom"
        effect.metalSource += "\n// Custom revision"
        settings.surfaceEffect = SurfaceEffectConfig(effect: effect, parameterValues: [0.6], useSceneColors: true)
        settings.lightingMode = .visualizer
        settings.colorMappingMode = .angle
        let beforeGeometry = settings.formulaParams
        let saved = FractalPreset.fromSettings(settings, name: "Portable")
        let decoded = try JSONDecoder().decode(FractalPreset.self, from: JSONEncoder().encode(saved))
        let restored = RenderSettings()
        decoded.apply(to: restored)
        #expect(restored.surfaceEffect == settings.surfaceEffect)
        #expect(restored.lightingMode == .visualizer)
        #expect(restored.colorMappingMode == .angle)
        #expect(restored.surfaceEffect.uniforms.mode == 2)
        #expect(FormulaCatalog.getParam(settings.formulaParams, index: 0) == FormulaCatalog.getParam(beforeGeometry, index: 0))
        // Canonical-only documents carry the effect in their display domain.
        var canonical = decoded
        canonical.surfaceEffect = nil
        #expect(canonical.resolvedSurfaceEffect == settings.surfaceEffect)
        var standard = FractalPreset(name: "Standard")
        standard.lightingMode = .staticLight
        standard.apply(to: restored)
        #expect(restored.surfaceEffect == .standard)
    }

    /// A scene saved with the first Metallic opens with the current one and its
    /// newer sliders, keeping the values it had; an edited copy is left alone.
    @Test func earlierBuiltInMetallicIsUpdatedOnLoad() throws {
        var old = BundledSurfaceEffects.metallic
        old.metalSource = try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/metallic-surface-v1.txt"), encoding: .utf8)
        old.params = FormulaPragmaParser.parse(old.metalSource).params
        #expect(old.params.count == 7)
        func reload(_ effect: EmbeddedFormula) throws -> SurfaceEffectConfig {
            let saved = SurfaceEffectConfig(effect: effect, parameterValues: [1, 0.55], useSceneColors: false)
            return try JSONDecoder().decode(SurfaceEffectConfig.self, from: JSONEncoder().encode(saved))
        }
        let updated = try reload(old)
        #expect(updated.effect?.sourceHash == BundledSurfaceEffects.metallic.sourceHash)
        #expect(updated.effect?.params.count == 16)
        #expect(updated.value(at: 1) == 0.55)
        #expect(updated.value(at: 13) == 0.85)
        #expect(!updated.useSceneColors)

        var edited = old
        edited.metalSource += "\n// My version"
        #expect(try reload(edited).effect?.sourceHash == edited.sourceHash)
    }

    /// Presets travel in the `.threshfx` and in a scene's copy of the effect,
    /// name every value by a parameter the effect declares, and set the whole look.
    @Test func presetsRoundTripAndApply() throws {
        let metallic = BundledSurfaceEffects.metallic
        let presets = try #require(metallic.presets)
        #expect(presets.count == 8)
        let names = Set(metallic.params.map(\.name))
        for preset in presets {
            #expect(Set(preset.values.keys).isSubset(of: names), "\(preset.name) names an unknown parameter")
            for parameter in metallic.params {
                #expect((parameter.min...parameter.max).contains(preset.value(for: parameter)))
            }
        }
        // The file and the scene encodings both keep them; an effect without any writes no key.
        let file = try JSONDecoder().decode(EmbeddedFormulaContainer.self, from: EmbeddedFormulaContainer(formula: metallic).encode()).formula
        #expect(file.presets == presets)
        let inScene = try JSONDecoder().decode(SurfaceEffectConfig.self,
                                               from: JSONEncoder().encode(SurfaceEffectConfig(effect: metallic)))
        #expect(inScene.effect?.presets == presets)
        let plain = try JSONSerialization.jsonObject(
            with: EmbeddedFormulaContainer(formula: BundledSurfaceEffects.simple).encode()) as? [String: Any]
        #expect((plain?["effect"] as? [String: Any])?["presets"] == nil)

        var config = SurfaceEffectConfig(effect: metallic, useSceneColors: true)
        config.setValue(0.9, at: 13)
        #expect(config.currentPreset == nil)
        let gold = try #require(presets.first { $0.name == "Gold" })
        config.apply(gold)
        #expect(config.currentPreset == gold)
        #expect(!config.useSceneColors)
        #expect(config.value(at: 1) == 0.18)
        // A value the preset leaves out returns to its default.
        #expect(config.value(at: 13) == 0.85)
        config.setValue(0.5, at: 1)
        #expect(config.currentPreset == nil)

        // A scene saved before presets existed gets the built-in ones; an edited copy keeps its own.
        var bare = metallic
        bare.presets = nil
        #expect(BundledSurfaceEffects.current(for: bare).presets == presets)
        var edited = bare
        edited.metalSource += "\n// My version"
        #expect(BundledSurfaceEffects.current(for: edited).presets == nil)

        var invalid = metallic
        invalid.presets = [EffectPreset("Twice"), EffectPreset("Twice")]
        #expect(throws: (any Error).self) { try invalid.validate() }
        invalid.presets = [EffectPreset("Bad", ["Roughness": .nan])]
        #expect(throws: (any Error).self) { try invalid.validate() }
    }

    @Test @MainActor func editorKeepsSurfaceKindAndParametersIndependent() async throws {
        let model = FormulaEditorModel(compileHandler: { draft in
            #expect(draft.effectKind == .surface)
            try? draft.validate()
            return .ready
        })
        model.load(BundledSurfaceEffects.simple)
        #expect(model.stemDerivation == .derived("Simple"))
        #expect(model.currentDraft().effectKind == .surface)
        #expect(model.parsedParams.count == 1)
        let withComment = BundledSurfaceEffects.simpleSource + "\n// Surface_Other(input, fp) is only an example."
        #expect(FormulaPragmaParser.deriveFunctionStem(from: withComment, kind: .surface) == .derived("Simple"))
        model.startNewDraft()
        #expect(model.currentDraft().effectKind == .surface)
        #expect(model.currentDraft().id != BundledSurfaceEffects.simple.id)
        model.invalidate()
    }

    /// Every example surface effect opens, validates and compiles into the scene shader.
    @Test func exampleSurfaceEffectsCompile() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let examples = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Threshold/Examples/Formulas")
        let surfaces = try FileManager.default.contentsOfDirectory(at: examples, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "threshfx" }
            .map { try EmbeddedFormulaContainer.decode(fromContainerAt: $0).formula }
            .filter { $0.effectKind == .surface }
        // The example file is the built-in Metallic effect, parameters included.
        let metallic = try #require(surfaces.first { $0.id == BundledSurfaceEffects.metallic.id })
        #expect(metallic.sourceHash == BundledSurfaceEffects.metallic.sourceHash)
        #expect(metallic.params.map(\.name) == BundledSurfaceEffects.metallic.params.map(\.name))
        #expect(BundledSurfaceEffects.metallic.params.count == 16)
        #expect(metallic.presets == BundledSurfaceEffects.metallicPresets)
        try BundledSurfaceEffects.metallic.validate()
        for surface in surfaces {
            try surface.validate()
            let source = try CustomShaderCompiler.synthesizeSource(
                fractal: FractalPrimitiveKind.sphere.formula, spaceWarp: nil, surface: surface)
            _ = try await device.makeLibrary(source: source, options: nil)
        }
    }

    @Test func synthesizedEffectsCompileTogetherAndSimpleMatchesOriginal() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let fractal = FractalPrimitiveKind.sphere.formula
        let surface = BundledSurfaceEffects.simple
        let source = try CustomShaderCompiler.synthesizeSource(fractal: fractal, spaceWarp: nil, surface: surface) + """

        kernel void checkSurface(device float4* output [[buffer(0)]], uint index [[thread_position_in_grid]]) {
            float3 p = float3(0, float(index), 0);
            float3 n = index == 0 ? normalize(float3(-0.5, 0.8, 0.7)) : float3(0, -1, 0);
            PrecomputedLighting lighting = {};
            SurfaceEffectUniforms effect = {};
            effect.parameters.params[0] = 0.16;
            effect.mode = 1;
            half3 bundled = ShadeSurfaceEffect(p, n, float3(0,0,1), half3(0.25), lighting, 0, effect);
            effect.mode = 2;
            half3 external = ShadeSurfaceEffect(p, n, float3(0,0,1), half3(0.25), lighting, 0, effect);
            output[index * 3] = float4(float3(bundled), 1);
            output[index * 3 + 1] = float4(float3(external), 1);
            effect.useSceneColors = 1;
            output[index * 3 + 2] = float4(float3(ShadeSurfaceEffect(p,n,float3(0,0,1),half3(0.25),lighting,0,effect)),1);
        }
        """
        let library = try await device.makeLibrary(source: source, options: nil)
        let pipeline = try await device.makeComputePipelineState(function: #require(library.makeFunction(name: "checkSurface")))
        let buffer = try #require(device.makeBuffer(length: MemoryLayout<SIMD4<Float>>.stride * 6, options: .storageModeShared))
        let queue = try #require(device.makeCommandQueue())
        let command = try #require(queue.makeCommandBuffer())
        let encoder = try #require(command.makeComputeCommandEncoder())
        encoder.setComputePipelineState(pipeline)
        encoder.setBuffer(buffer, offset: 0, index: 0)
        encoder.dispatchThreads(MTLSize(width: 2, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 2, height: 1, depth: 1))
        encoder.endEncoding()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            command.addCompletedHandler { _ in continuation.resume() }
            command.commit()
        }
        #expect(command.status == .completed)
        let output = buffer.contents().bindMemory(to: SIMD4<Float>.self, capacity: 6)
        for index in 0..<2 {
            let brightness: Float = index == 0 ? 1 : 0.16
            for (channel, phase) in [Float(0), 0.33, 0.67].enumerated() {
                let palette: Float = 0.53 + 0.38 * cos(6.2831853 * (0.57 + 0.22 * Float(index) + phase))
                #expect(abs(output[index * 3][channel] - sqrt(palette * brightness)) < 0.001)
                #expect(abs(output[index * 3 + 1][channel] - output[index * 3][channel]) < 0.001)
                #expect(abs(output[index * 3 + 2][channel] - sqrt(0.25 * brightness)) < 0.001)
            }
        }
        #expect(CustomShaderCompiler.combinedHash(fractal: fractal, spaceWarp: nil, surface: surface)
            != CustomShaderCompiler.combinedHash(fractal: fractal, spaceWarp: nil))
    }

    @Test @MainActor func shaderBindingsIncludeSurfaceAndRetainLastGood() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let library = try await device.makeLibrary(source: """
        #include <metal_stdlib>
        using namespace metal;
        vertex float4 screenshotVertexShader(uint id [[vertex_id]]) { return float4(0, 0, 0, 1); }
        fragment float4 fragmentShaderMono() { return float4(1); }
        """, options: nil)
        let compiler = CustomShaderCompiler(device: device) { source in
            if source.contains("FAIL_SURFACE") { throw NSError(domain: "test", code: 1) }
            return library
        }
        let box = CustomShaderSession(compiler: compiler)
        let builder = ViewportSpecializedPipelineBuilder(device: device,
            colorPixelFormat: .rgba16Float, depthPixelFormat: .depth32Float,
            vertexDescriptor: MTLVertexDescriptor(), cache: ViewportSpecializedPipelineCache())
        var external = BundledSurfaceEffects.simple
        external.metalSource += "\n// editable"
        let surface = SurfaceEffectConfig(effect: external)
        let binding = try #require(try await box.activate(nil, surfaceEffect: surface, device: device, builder: builder))
        let settings = RenderSettings()
        settings.registerPreparedShader(binding, for: nil)
        #expect(settings.snapshot().shaderBinding == nil)
        settings.surfaceEffect = surface
        #expect(settings.snapshot().shaderBinding === binding)
        settings.surfaceEffect = .standard
        #expect(settings.snapshot().shaderBinding == nil)
        settings.surfaceEffect = surface
        external.metalSource += "\n// FAIL_SURFACE"
        do {
            try await box.activate(nil, surfaceEffect: SurfaceEffectConfig(effect: external), device: device, builder: builder)
            Issue.record("Expected surface compilation failure")
        } catch {}
        #expect(box.snapshot().hash == binding.hash)
        #expect(settings.snapshot().shaderBinding === binding)
    }
}
