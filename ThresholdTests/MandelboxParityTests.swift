import Foundation
@preconcurrency import Metal
import Testing
@testable import Threshold

@Suite("Portable Mandelbox parity", .serialized)
struct MandelboxParityTests {
    @Test("Native and exported contexts agree on GPU distances, fractional folds, traps and normals")
    func gpuParity() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let formula = try #require(EmbeddedFormula.studioDraft(for: .mandelbox,
            parameterValues: FractalModelType.mandelbox.defaultFormulaParams(), mandelboxScale: 2.8))
        let source = try CustomShaderCompiler.synthesizeSource(fractal: formula, spaceWarp: nil, profile: .fragment) + """
        \n kernel void compareMandelbox(device float4* output [[buffer(0)]], uint id [[thread_position_in_grid]]) {
            float3 p = float3(float(id % 17) * 0.17f - 1.31f,
                              float((id / 17) % 13) * 0.19f - 1.09f, 0.27f + float(id % 7) * 0.11f);
            int iterations = 3 + int(id % 8);
            FractalParams params = {};
            params.scale = float4(2.8f / 0.8f);
            params.absScalem1 = 1.8f;
            params.absScalePow = powr(2.8f, float(1 - iterations));
            params.sphereRadiusSq = 0.25f;
            params.foldingLimit = 1.0f;
            params.sphereProjBlend = float(id % 3) * 0.5f;
            params.sphereProjRadius = 0.9f;
            params.spaceWarpAxis = float3(0, 1, 0);
            params.spaceWarpStrength = (id % 5 == 0) ? 0.2f : 0.0f;
            FormulaParams fp = {};
            float a = MapUnified(p, params, iterations, FractalTypeMandelbox, fp);
            float b = MapUnified(p, params, iterations, FractalTypeCustom, fp);
            float ca = MapContinuousUnified(p, params, float(iterations) * 0.63f, FractalTypeMandelbox, fp);
            float cb = MapContinuousUnified(p, params, float(iterations) * 0.63f, FractalTypeCustom, fp);
            OrbitCache oa = {}, ob = {};
            float da = MapWithOrbitCacheUnified(p, params, iterations, FractalTypeMandelbox, fp, 4, oa);
            float db = MapWithOrbitCacheUnified(p, params, iterations, FractalTypeCustom, fp, 4, ob);
            float3 na = GetNormal(p, 2.0f, params, iterations, FractalTypeMandelbox, fp, oa);
            float3 nb = GetNormal(p, 2.0f, params, iterations, FractalTypeCustom, fp, ob);
            output[id] = float4(abs(a-b) + abs(da-db), abs(ca-cb),
                               abs(oa.trap-ob.trap) + length(oa.trapPosition-ob.trapPosition), length(na-nb));
        }
        """
        let library = try await device.makeLibrary(source: source, options: nil)
        let function = try await library.makeFunction(name: "compareMandelbox", constantValues: MTLFunctionConstantValues())
        let pipeline = try await device.makeComputePipelineState(function: function)
        let count = 512
        let output = try #require(device.makeBuffer(length: count * MemoryLayout<SIMD4<Float>>.stride, options: .storageModeShared))
        let queue = try #require(device.makeCommandQueue())
        let command = try #require(queue.makeCommandBuffer())
        let encoder = try #require(command.makeComputeCommandEncoder())
        encoder.setComputePipelineState(pipeline)
        encoder.setBuffer(output, offset: 0, index: 0)
        encoder.dispatchThreads(.init(width: count, height: 1, depth: 1),
            threadsPerThreadgroup: .init(width: 32, height: 1, depth: 1))
        encoder.endEncoding()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            command.addCompletedHandler { _ in continuation.resume() }
            command.commit()
        }
        #expect(command.status == .completed)
        let differences = output.contents().bindMemory(to: SIMD4<Float>.self, capacity: count)
        for i in 0..<count {
            for lane in 0..<4 { #expect(differences[i][lane].isFinite && differences[i][lane] < 0.00001) }
        }
    }

    @Test("Portable geometry bindings drive the same precomputed inputs")
    @MainActor
    func geometryBindings() throws {
        let native = RenderSettings()
        native.withPersistenceSuppressed {
            native.fractalType = .mandelbox
            native.minDistance = 0.71; native.foldingLimit = 0.92
            native.sphereRadius = 0.61; native.fractalScale = -2.3
        }
        var values = native.formulaParams
        FormulaCatalog.setParam(&values, index: 0, value: native.minDistance)
        FormulaCatalog.setParam(&values, index: 1, value: native.foldingLimit)
        FormulaCatalog.setParam(&values, index: 2, value: native.sphereRadius)
        let formula = try #require(EmbeddedFormula.studioDraft(for: .mandelbox,
            parameterValues: values, mandelboxScale: native.fractalScale))
        let restored = try JSONDecoder().decode(EmbeddedFormula.self, from: JSONEncoder().encode(formula))
        let external = RenderSettings()
        AppModel.makeCustomPreset(from: restored).apply(to: external)
        let a = native.snapshot(), b = external.snapshot()
        #expect(a.minDistance == b.minDistance)
        #expect(a.foldingLimit == b.foldingLimit)
        #expect(a.sphereRadius == b.sphereRadius)
        #expect(a.fractalScale == b.fractalScale)
        #expect(restored.functionStem == "Mandelbox")
        #expect(restored.shaderContract?.version == 2)
    }
    @Test("Bound controls share smoothing, core aliases and animation offsets")
    @MainActor
    func sharedControls() throws {
        let native = RenderSettings(), external = RenderSettings()
        let formula = try #require(EmbeddedFormula.studioDraft(for: .mandelbox,
            parameterValues: native.formulaParams, mandelboxScale: native.fractalScale))
        AppModel.makeCustomPreset(from: formula).apply(to: external)
        for settings in [native, external] {
            settings.setManualFormulaParamOverride(index: 0, value: 1.7)
            settings.setManualFormulaParamOverride(index: 1, value: 2.1)
            settings.targetSphereRadius = 0.9
            settings.targetFractalScale = 3.2
        }
        for _ in 0..<120 {
            native.interpolateToTargets(deltaTime: 1 / 60)
            external.interpolateToTargets(deltaTime: 1 / 60)
            let a = native.snapshot(), b = external.snapshot()
            #expect(abs(a.minDistance - b.minDistance) < 0.00001)
            #expect(abs(a.foldingLimit - b.foldingLimit) < 0.00001)
            #expect(abs(a.sphereRadius - b.sphereRadius) < 0.00001)
            #expect(abs(a.fractalScale - b.fractalScale) < 0.00001)
            #expect(FormulaCatalog.getParam(b.formulaParams, index: 0) == b.minDistance)
        }
        #expect(abs(external.sphereRadius - 0.9) < 0.001)
        #expect(abs(external.fractalScale - 3.2) < 0.001)
        for settings in [native, external] {
            settings.isAnimationPlaying = true
            settings.setManualFormulaParamOverride(index: 1, value: 2.3)
            settings.setAudioFormulaParamOffset(index: 1, offset: 0.15)
            settings.applyAnimationKeyframeBatch(.init(minDistance: 0.8, foldingLimit: 1,
                sphereRadius: 0.5, fractalScale: 2.8, scale: 1, position: .zero,
                detailScale: 1, worldRotation: .init(ix: 0, iy: 0, iz: 0, r: 1),
                baseFractalIterations: nil, baseMaxRaySteps: nil,
                formulaParamValues: [0.8, 1.4, 0.5, 2.8],
                legacyProjectionBlend: nil, legacyProjectionRadius: nil,
                hueSpeedBase: nil, glowIntensityBase: nil, bloomStrengthBase: nil,
                fogIntensityBase: nil, saturationBase: nil))
        }
        #expect(native.foldingLimit == external.foldingLimit)
        #expect(native.targetFoldingLimit == external.targetFoldingLimit)
        #expect(abs(external.foldingLimit - 1.55) < 0.00001)
        for settings in [native, external] {
            settings.isAnimationPlaying = false
            settings.commitAnimationOffsetsToTargets()
            let stopped = settings.snapshot()
            for _ in 0..<120 { settings.interpolateToTargets(deltaTime: 1 / 60) }
            #expect(settings.snapshot().foldingLimit == stopped.foldingLimit)
            #expect(settings.snapshot().minDistance == stopped.minDistance)
        }
        #expect(Set(formula.shaderContract!.geometryBindings!.indices) == [0, 1, 2, 3])
        #expect(Set(CustomFractalDescriptor(formula: formula).supportedCoreGestureActions) == Set(FractalModelType.mandelbox.descriptor.supportedCoreGestureActions))
    }

    @Test("Bindings work at arbitrary parameter indices without a Mandelbox type check")
    @MainActor
    func remappedControls() throws {
        var formula = try #require(EmbeddedFormula.studioDraft(for: .mandelbox,
            parameterValues: FractalModelType.mandelbox.defaultFormulaParams(), mandelboxScale: 2.8))
        formula.params = formula.params.map { param in
            .init(index: param.index + 4, name: param.name, default: param.default,
                  min: param.min, max: param.max, step: param.step)
        }
        formula.shaderContract?.geometryBindings = .init(minDistance: 4, foldingLimit: 5,
                                                          sphereRadius: 6, fractalScale: 7)
        try formula.validate()
        let settings = RenderSettings()
        AppModel.makeCustomPreset(from: formula).apply(to: settings)
        settings.targetFractalScale = 6
        #expect(FormulaCatalog.getParam(settings.formulaParams, index: 7) == 6)
        settings.setManualFormulaParamOverride(index: 5, value: 2)
        for _ in 0..<120 { settings.interpolateToTargets(deltaTime: 1 / 60) }
        #expect(abs(settings.foldingLimit - 2) < 0.001)
        #expect(abs(settings.fractalScale - 6) < 0.001)
        #expect(settings.geometryBindings?.index(for: .foldingLimit) == 5)
        #expect(CustomFractalDescriptor(formula: formula).supportedCoreGestureActions.contains(.fractalScale))
        settings.isAnimationPlaying = true
        settings.setAudioFormulaParamOffset(index: 6, offset: 0.2)
        #expect(settings.audioOffsetSphereRadius == 0.2)
        settings.setManualFormulaParamOverride(index: 7, value: 4)
        #expect(settings.manualOffsetFractalScale == 4 - settings.animationBaseFractalScale)
    }

    @Test("Legacy animation geometry is normalized once without changing authored values")
    func legacyAnimationGeometry() throws {
        var frame = AnimationKeyframe(name: "Legacy", duration: 1, minDistance: 1.25,
            foldingLimit: 1.5, sphereRadius: 0.75, fractalScale: 2.8, position: .zero)
        frame.formulaParamValues = [0.8, 1, 0.5]
        let scene = AnimationScene(name: "Legacy", initialKeyframe: frame, fractalType: .mandelbox)
        let data = try JSONEncoder().encode(scene)
        let modern = try JSONDecoder().decode(AnimationScene.self, from: data)
        #expect(modern.keyframes[0].formulaParamValues?[0] == 0.8)
        var json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        json.removeValue(forKey: "geometryParameterVersion")
        let legacy = try JSONDecoder().decode(AnimationScene.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(legacy.keyframes[0].formulaParamValues == [1.25, 1.5, 0.75])
        let roundtrip = try JSONDecoder().decode(AnimationScene.self, from: JSONEncoder().encode(legacy))
        #expect(roundtrip.keyframes[0].formulaParamValues == legacy.keyframes[0].formulaParamValues)
    }

    @Test("Geometry contracts reject ambiguous or undeclared aliases")
    func invalidBindings() throws {
        var formula = try #require(EmbeddedFormula.studioDraft(for: .mandelbox,
            parameterValues: FractalModelType.mandelbox.defaultFormulaParams(), mandelboxScale: 2.8))
        formula.shaderContract?.geometryBindings?.sphereRadius = 0
        #expect(throws: EmbeddedFormula.ValidationError.invalidGeometryBindings) { try formula.validate() }
        formula.shaderContract?.geometryBindings = .init(minDistance: 15)
        #expect(throws: EmbeddedFormula.ValidationError.invalidGeometryBindings) { try formula.validate() }
    }

}
