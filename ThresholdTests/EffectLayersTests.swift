import Foundation
import Metal
import Testing
@testable import Threshold

@Suite("Post Processing layers and effect modulators")
struct EffectLayersTests {
    private func decodeLighting(_ json: String) throws -> LightingConfig {
        try JSONDecoder().decode(LightingConfig.self, from: Data(json.utf8))
    }

    @Test func legacyFiltersBecomeTheirOwnLayers() throws {
        var lighting = LightingConfig()
        lighting.edgeDetectionEffect = .outline
        var convolution = ConvolutionEffect.off
        convolution.setStrength(0.6)
        lighting.convolutionEffect = convolution
        #expect(lighting.filterLayers.map(\.kind) == [.edgeDetection, .convolution])

        // A file written before the stack holds only the two single filters.
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(lighting)) as! [String: Any]
        json.removeValue(forKey: "filterLayers")
        let legacy = try JSONDecoder().decode(LightingConfig.self,
                                              from: JSONSerialization.data(withJSONObject: json))
        #expect(legacy.filterLayers.map(\.id) == [PostFilterLayer.legacyEdgeID, PostFilterLayer.legacyConvolutionID])
        #expect(legacy.edgeDetectionEffect == EdgeDetectionEffect.outline)
        #expect(legacy.convolutionEffect.strength == 0.6)
        // Decoding the same old file twice gives equal settings.
        let again = try JSONDecoder().decode(LightingConfig.self,
                                             from: JSONSerialization.data(withJSONObject: json))
        #expect(again == legacy)
    }

    @Test func stackRoundTripsInOrder() throws {
        var lighting = LightingConfig()
        var dog = ConvolutionEffect.off
        dog.mode = .differenceOfGaussians
        dog.setStrength(0.8)
        var sharpen = ConvolutionEffect.off
        sharpen.setStrength(0.5)
        lighting.filterLayers = [
            PostFilterLayer(filter: .convolution(dog)),
            PostFilterLayer(isVisible: false, filter: .edgeDetection(.outline)),
            PostFilterLayer(filter: .convolution(sharpen)),
        ]
        let decoded = try JSONDecoder().decode(LightingConfig.self, from: JSONEncoder().encode(lighting))
        #expect(decoded.filterLayers == lighting.filterLayers)
        #expect(decoded.filterLayers.activeLayers.count == 2)
        // The single-filter view reads the first active layer of its kind.
        #expect(decoded.convolutionEffect.mode == .differenceOfGaussians)
        // A hidden layer is not active, but it is still the stack's only edge layer.
        #expect(!decoded.edgeDetectionEffect.isActive || !decoded.filterLayers[1].isVisible)
    }

    @Test func singleFilterWriteEditsThePrimaryLayer() {
        var lighting = LightingConfig()
        var first = ConvolutionEffect.off
        first.setStrength(0.3)
        var second = ConvolutionEffect.off
        second.setStrength(0.9)
        lighting.filterLayers = [PostFilterLayer(filter: .convolution(first)),
                                 PostFilterLayer(filter: .convolution(second))]
        var changed = lighting.convolutionEffect
        changed.setStrength(0.4)
        lighting.convolutionEffect = changed
        #expect(lighting.filterLayers.count == 2)
        #expect(lighting.filterLayers[0].convolution?.strength == 0.4)
        #expect(lighting.filterLayers[1].convolution?.strength == 0.9)
        // Writing `.off` never adds a layer.
        lighting.edgeDetectionEffect = .off
        #expect(lighting.filterLayers.count == 2)
    }

    @Test func dragReorderMovesOneLayerIntoTheTargetsPlace() throws {
        let layers = (0..<4).map { _ in PostFilterLayer(filter: .custom(CustomFilterSettings(effect: BundledFilterEffects.posterize))) }
        let ids = layers.map(\.id)
        // Down: lands after the target. Up: lands before it.
        #expect(try #require(layers.movingLayer(ids[0], onto: ids[2])).map(\.id) == [ids[1], ids[2], ids[0], ids[3]])
        #expect(try #require(layers.movingLayer(ids[3], onto: ids[1])).map(\.id) == [ids[0], ids[3], ids[1], ids[2]])
        #expect(layers.movingLayer(ids[1], onto: ids[1]) == nil)
        #expect(layers.movingLayer(UUID(), onto: ids[1]) == nil)
    }

    @Test func hiddenSingleLayersDrawNothing() {
        let settings = RenderSettings()
        var convolution = ConvolutionEffect.off
        convolution.setStrength(0.8)
        settings.withPersistenceSuppressed {
            settings.filterLayers = [PostFilterLayer(filter: .edgeDetection(.outline)),
                                     PostFilterLayer(filter: .convolution(convolution))]
            settings.filterLayers[1].isVisible = false
        }
        // One visible layer: the single-filter path draws it, not the hidden one.
        var frame = settings.snapshot()
        #expect(frame.colorSchemeParams.edgeDetectionEnabled == 1)
        #expect(!frame.convolutionEffect.isActive)
        #expect(frame.filterLayers.count == 1)

        settings.withPersistenceSuppressed {
            var layers = settings.filterLayers
            layers[0].isVisible = false
            settings.filterLayers = layers
        }
        frame = settings.snapshot()
        #expect(frame.colorSchemeParams.edgeDetectionEnabled == 0)
        #expect(!frame.edgeDetectionEffect.isActive)
        #expect(!frame.convolutionEffect.isActive)
        #expect(frame.filterLayers.isEmpty)
        // The hidden layers keep their settings for the editor.
        #expect(settings.edgeDetectionEffect.isActive)
        #expect(settings.convolutionEffect.isActive)
    }

    @Test func emptyStackIsNotWritten() throws {
        let json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(LightingConfig())) as! [String: Any]
        #expect(json["filterLayers"] == nil)
        #expect(json["modulators"] == nil)
    }

    @Test func modulatorSwingsAroundTheSliderValue() {
        let wave = EffectModulator(target: .glow, shape: .sine, speed: 1, depth: 0.5)
        #expect(wave.apply(to: 0.4, phase: 0) == 0.4)
        #expect(abs(wave.apply(to: 0.4, phase: 0.25) - 0.6) < 0.0001)
        #expect(abs(wave.apply(to: 0.4, phase: 0.75) - 0.2) < 0.0001)
        // Zero stays zero: a modulator never turns an effect on.
        #expect(wave.apply(to: 0, phase: 0.25) == 0)
        var off = wave
        off.enabled = false
        #expect(off.apply(to: 0.4, phase: 0.25) == 0.4)
    }

    @Test func modulatorsKeepOnePerTarget() throws {
        let lighting = try decodeLighting("""
        {"modulators":[{"target":"fog","depth":0.2},{"target":"glow","speed":9},{"target":"fog","depth":0.7}]}
        """)
        #expect(lighting.modulators.map(\.target) == [.glow, .fog])
        #expect(lighting.modulators.active(for: .fog)?.depth == 0.7)
        #expect(lighting.modulators.active(for: .glow)?.speed == EffectModulator.speedRange.upperBound)
    }

    @Test func effectsPagesKeepTheirStoredNames() {
        #expect(VisualizationsRailSection.effectsPages.allSatisfy {
            VisualizationsRailSection.allCases.contains($0) && $0.parentTitle == VisualizationsRailSection.effectsTitle
        })
        #expect(AppRoute.route(withStableID: "look.Atmosphere") == .look(.atmosphere))
        #expect(AppRoute.route(withStableID: "look.Surface Effects") == .look(.surface))
        #expect(AppRoute.route(withStableID: "look.Color Cycling") == .look(.colorCycling))
    }
}

@Suite(".threshfx format 2")
struct ThreshFXFormatTests {
    private let examples = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Threshold/Examples/Formulas")

    private func files() throws -> [URL] {
        (FileManager.default.enumerator(at: examples, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? [])
            .filter { $0.pathExtension == "threshfx" }
    }

    @Test func everyExampleSurvivesARewrite() throws {
        let urls = try files()
        #expect(!urls.isEmpty)
        for url in urls {
            let original = try EmbeddedFormulaContainer.decode(fromContainerAt: url).formula
            let data = try EmbeddedFormulaContainer(formula: original).encode()
            let json = try JSONSerialization.jsonObject(with: data) as! [String: Any]
            #expect(json["threshfx"] as? Int == 2)
            #expect(json["version"] == nil && json["formula"] == nil)
            let effect = try #require(json["effect"] as? [String: Any])
            #expect(effect["kind"] != nil && effect["entry"] != nil && effect["source"] != nil)
            #expect(effect["schemaVersion"] == nil && effect["functionStem"] == nil && effect["metalSource"] == nil)

            let reread = try JSONDecoder().decode(EmbeddedFormulaContainer.self, from: data).formula
            try reread.validate()
            #expect(reread.sourceHash == original.sourceHash, "\(url.lastPathComponent)")
            #expect(reread.schemaVersion == original.schemaVersion)
            #expect(reread.effectKind == original.effectKind)
            #expect(reread.shaderContract == original.shaderContract)
            #expect(reread.params.map(\.id) == original.params.map(\.id))
            #expect(reread.params.map(\.default) == original.params.map(\.default))
        }
    }

    @Test func paramsDeclaredInTheSourceAreNotRepeated() throws {
        let surface = try EmbeddedFormulaContainer.decode(
            fromContainerAt: examples.appendingPathComponent("Surface/Simple Surface.threshfx")).formula
        let data = try EmbeddedFormulaContainer(formula: surface).encode()
        let effect = try #require((try JSONSerialization.jsonObject(with: data) as? [String: Any])?["effect"] as? [String: Any])
        #expect(effect["entry"] as? String == "Surface_\(surface.functionStem)")
        #expect(effect["params"] == nil)
    }

    @Test func versionOneStillOpens() throws {
        let json = """
        {"version":1,"formula":{"schemaVersion":1,"id":"test.v1","name":"V1",
         "functionStem":"Ball","metalSource":"float DE_Ball(float3 p, thread OrbitData &o) { return length(p) - 1.0; }\\nfloat DE_Ball_Dist(float3 p) { return length(p) - 1.0; }",
         "params":[]}}
        """
        let container = try JSONDecoder().decode(EmbeddedFormulaContainer.self, from: Data(json.utf8))
        #expect(container.version == 1)
        #expect(container.formula.effectKind == .fractal)
        let rewritten = try JSONDecoder().decode(EmbeddedFormulaContainer.self,
                                                 from: EmbeddedFormulaContainer(formula: container.formula).encode())
        #expect(rewritten.version == 2)
        #expect(rewritten.formula.schemaVersion == 1)
        #expect(rewritten.formula.sourceHash == container.formula.sourceHash)
    }

    @Test func aMissingKindIsRefusedInVersionTwo() {
        let json = #"{"threshfx":2,"effect":{"id":"x","name":"X","entry":"DE_X","source":"…"}}"#
        #expect(throws: (any Error).self) {
            try JSONDecoder().decode(EmbeddedFormulaContainer.self, from: Data(json.utf8))
        }
    }
}

@Suite("Filters written in Metal")
struct CustomFilterTests {
    @Test func bundledFiltersCompileForBothLayouts() throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        for effect in BundledFilterEffects.all {
            try effect.validate()
            #expect(FormulaPragmaParser.deriveFunctionStem(from: effect.metalSource, kind: .filter) == .derived(effect.functionStem))
            for layout in [CustomFilterPipelines.Layout.mono, .stereo] {
                _ = try CustomFilterPipelines.build(effect, device: device, format: .bgra8Unorm, layout: layout)
            }
        }
    }

    @Test func compileErrorsPointAtTheUsersLines() throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        var broken = BundledFilterEffects.posterize
        broken.metalSource += "\nfloat3 nope = ;"
        #expect {
            try CustomFilterPipelines.build(broken, device: device, format: .bgra8Unorm, layout: .mono)
        } throws: { error in
            (error as NSError).localizedDescription.contains(CustomFilterPipelines.userSourceFileName)
        }
    }

    @Test func aCustomLayerRoundTripsAndAlwaysGetsItsOwnPass() throws {
        var settings = CustomFilterSettings(effect: BundledFilterEffects.posterize, amount: 0.7)
        settings.setValue(9, at: 0)
        var lighting = LightingConfig()
        lighting.filterLayers = [PostFilterLayer(filter: .custom(settings))]
        let decoded = try JSONDecoder().decode(LightingConfig.self, from: JSONEncoder().encode(lighting))
        #expect(decoded.filterLayers == lighting.filterLayers)
        #expect(decoded.filterLayers[0].custom?.value(at: 0) == 9)
        #expect(decoded.filterLayers[0].displayName == "Posterize")

        // An edited definition keeps the values of the parameters it still has.
        var edited = BundledFilterEffects.posterize
        edited.metalSource += "\n// tweak"
        settings.replaceEffect(edited)
        #expect(settings.value(at: 0) == 9)
        #expect(settings.effect.sourceHash == edited.sourceHash)
    }

    @Test func filterFilesNameTheirEntry() throws {
        let data = try EmbeddedFormulaContainer(formula: BundledFilterEffects.filmGrain).encode()
        let effect = try #require((try JSONSerialization.jsonObject(with: data) as? [String: Any])?["effect"] as? [String: Any])
        #expect(effect["kind"] as? String == "filter")
        #expect(effect["entry"] as? String == "Filter_FilmGrain")
        let reread = try JSONDecoder().decode(EmbeddedFormulaContainer.self, from: data).formula
        #expect(reread.sourceHash == BundledFilterEffects.filmGrain.sourceHash)
    }
}

@Suite("Custom atmospheres", .serialized)
struct AtmosphereEffectTests {
    @Test("A scene keeps several atmospheres, in order and with their own values, through saving and linking")
    func stackedAtmospheres() throws {
        var config = SurfaceEffectConfig.standard
        for effect in BundledAtmosphereEffects.all { config.use(effect) }
        #expect(config.atmospheres.map(\.effect.id) == BundledAtmosphereEffects.all.map(\.id))
        #expect(config.atmosphere?.id == BundledAtmosphereEffects.heightFog.id && config.moreAtmospheres.count == BundledAtmosphereEffects.all.count - 1)
        config.moreAtmospheres[0].setValue(7, at: 2)
        config.atmospheres.swapAt(0, 1)
        #expect(config.atmosphereValue(at: 2) == 7, "a value goes with its atmosphere")
        let read = try JSONDecoder().decode(SurfaceEffectConfig.self, from: JSONEncoder().encode(config))
        #expect(read == config && read.atmospheres[1].value(at: 1) == 1.5)
        // The same file again takes its old place and keeps its values.
        config.use(BundledAtmosphereEffects.depthTint)
        #expect(config.atmospheres.count == BundledAtmosphereEffects.all.count && config.atmosphereValue(at: 2) == 7)
        // A file from before there could be more than one reads the same.
        #expect(try JSONDecoder().decode(SurfaceEffectConfig.self, from: Data(#"{"parameterValues": [], "useSceneColors": true}"#.utf8)).atmospheres.isEmpty)
        config.atmospheres = []
        #expect(config == .standard)
    }

    @Test("Fog and glow declare the controls the Atmosphere page draws")
    func builtInAtmosphereControls() throws {
        for file in [EngineAtmospheres.fog, EngineAtmospheres.glow] {
            let effect = try #require(file)
            #expect(effect.effectKind == .atmosphere && Array(effect.params.map(\.index).sorted().prefix(4)) == [0, 1, 2, 3])
        }
        #expect(try #require(EngineAtmospheres.glow).controlLayout.leading.count == 2, "an amount and a color")
        let fog = try #require(EngineAtmospheres.fog)
        #expect(fog.controlLayout.leading.map(\.indices) == [[0], [4, 5], [1, 2, 3]], "an amount, a range and a color")
        let ends = fog.params.filter { $0.index > 3 }.sorted { $0.index < $1.index }
        #expect(ends.map(\.default) == [FogEffect.defaultRange.lowerBound, FogEffect.defaultRange.upperBound])
        #expect(ends.allSatisfy { $0.min...$0.max == FogEffect.rangeBounds })
    }

    @Test func bundledAtmospheresCompileIntoTheSceneShader() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let fractal = FractalPrimitiveKind.sphere.formula
        for atmosphere in BundledAtmosphereEffects.all {
            try atmosphere.validate()
            #expect(FormulaPragmaParser.deriveFunctionStem(from: atmosphere.metalSource, kind: .atmosphere)
                    == .derived(atmosphere.functionStem))
            let source = try CustomShaderCompiler.synthesizeSource(
                fractal: fractal, spaceWarp: nil, surface: BundledSurfaceEffects.simple, atmosphere: atmosphere) + """

            kernel void checkAtmosphere(device float4* output [[buffer(0)]], uint index [[thread_position_in_grid]]) {
                AtmosphereInput input = { float3(0.5), float3(0, 1, -3), float3(0, -0.2, 1), 2.0f, true, 0.8f, 0, float3(0.2), 0.3f, 0.6f };
                FormulaParams fp = {};
                fp.params[0] = 0.1; fp.params[1] = 1.5; fp.params[2] = 0.6; fp.params[3] = 0.35;
                output[index] = float4(customAtmosphereEffect(input, fp), 1);
            }
            """
            let library = try await device.makeLibrary(source: source, options: nil)
            let pipeline = try device.buildPipeline(function: #require(library.makeFunction(name: "checkAtmosphere")))
            let buffer = try #require(device.makeBuffer(length: MemoryLayout<SIMD4<Float>>.stride, options: .storageModeShared))
            let queue = try #require(device.makeCommandQueue())
            let commands = try #require(queue.makeCommandBuffer())
            let encoder = try #require(commands.makeComputeCommandEncoder())
            encoder.setComputePipelineState(pipeline)
            encoder.setBuffer(buffer, offset: 0, index: 0)
            encoder.dispatchThreads(MTLSize(width: 1, height: 1, depth: 1),
                                    threadsPerThreadgroup: MTLSize(width: 1, height: 1, depth: 1))
            encoder.endEncoding()
            commands.commit()
            await commands.completed()
            let result = buffer.contents().bindMemory(to: SIMD4<Float>.self, capacity: 1)[0]
            #expect(result.x.isFinite && result.y.isFinite && result.z.isFinite)
            #expect(result != SIMD4(0.5, 0.5, 0.5, 1), "\(atmosphere.name) changed nothing")
        }
    }

    @Test func iterationGlowIsBuiltInAndMatchesItsSource() async throws {
        var config = SurfaceEffectConfig.standard
        config.setAtmosphere(BundledAtmosphereEffects.iterationGlow)
        // Built in: choosing it compiles nothing.
        #expect(config.customAtmosphere == nil)
        #expect(!config.needsCustomLibrary)
        #expect(config.atmosphereUniforms.mode == 1)
        var edited = BundledAtmosphereEffects.iterationGlow
        edited.metalSource += "\n// edited"
        config.setAtmosphere(edited)
        #expect(config.customAtmosphere != nil && config.atmosphereUniforms.mode == 2)

        // The static copy and the bundled source compute the same colour.
        let device = try #require(MTLCreateSystemDefaultDevice())
        let source = try CustomShaderCompiler.synthesizeSource(
            fractal: FractalPrimitiveKind.sphere.formula, spaceWarp: nil, surface: BundledSurfaceEffects.simple,
            atmosphere: BundledAtmosphereEffects.iterationGlow) + """

        kernel void checkGlow(device float4* output [[buffer(0)]], uint index [[thread_position_in_grid]]) {
            AtmosphereInput input = { float3(0.2), float3(0, 1, -3), float3(0, -0.2, 1), 2.0f, true, 0, 0, float3(0.2), 0.3f,
                                      float(index) / 7.0f };
            FormulaParams fp = {};
            float defaults[8] = { 1.5, 1.5, 0.45, 0.75, 1, 1, 0.55, 0.2 };
            for (int i = 0; i < 8; ++i) fp.params[i] = defaults[i];
            output[index * 2] = float4(BundledAtmosphere_IterationGlow(input, fp), 1);
            output[index * 2 + 1] = float4(customAtmosphereEffect(input, fp), 1);
        }
        """
        let library = try await device.makeLibrary(source: source, options: nil)
        let pipeline = try device.buildPipeline(function: #require(library.makeFunction(name: "checkGlow")))
        let buffer = try #require(device.makeBuffer(length: MemoryLayout<SIMD4<Float>>.stride * 16, options: .storageModeShared))
        let queue = try #require(device.makeCommandQueue())
        let commands = try #require(queue.makeCommandBuffer())
        let encoder = try #require(commands.makeComputeCommandEncoder())
        encoder.setComputePipelineState(pipeline)
        encoder.setBuffer(buffer, offset: 0, index: 0)
        encoder.dispatchThreads(MTLSize(width: 8, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 8, height: 1, depth: 1))
        encoder.endEncoding()
        commands.commit()
        await commands.completed()
        let values = buffer.contents().bindMemory(to: SIMD4<Float>.self, capacity: 16)
        for index in 0..<8 {
            #expect(simd_distance(values[index * 2], values[index * 2 + 1]) < 1e-5, "step \(index): built-in and source differ")
        }
        #expect(values[14].x > values[0].x + 0.5, "More steps, more glow")
    }

    @Test func atmosphereTravelsWithTheSceneAndKeepsItsValues() throws {
        var config = SurfaceEffectConfig.standard
        config.setAtmosphere(BundledAtmosphereEffects.heightFog)
        config.setAtmosphereValue(1.25, at: 0)
        #expect(config.needsCustomLibrary)
        #expect(config.atmosphereUniforms.mode == 2)
        let decoded = try JSONDecoder().decode(SurfaceEffectConfig.self, from: JSONEncoder().encode(config))
        #expect(decoded == config)
        var edited = BundledAtmosphereEffects.heightFog
        edited.metalSource += "\n// tweak"
        config.setAtmosphere(edited)
        #expect(config.atmosphereValue(at: 0) == 1.25)
        config.setAtmosphere(BundledAtmosphereEffects.depthTint)
        #expect(config.atmosphereValue(at: 0) == BundledAtmosphereEffects.depthTint.params[0].default)
        #expect(!SurfaceEffectConfig.standard.needsCustomLibrary)
    }
}
