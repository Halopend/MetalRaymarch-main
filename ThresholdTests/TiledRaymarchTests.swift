//
//  TiledRaymarchTests.swift
//  ThresholdTests
//
//  The scene-function contract (formula shader contract 3) and the tiled
//  compute raymarcher that draws it: payload validation, source composition,
//  the uniform layout shared with TiledRaymarcher.h, and one real frame.
//

import Foundation
import Metal
import simd
import Testing
@testable import Threshold

@Suite("Tiled raymarcher — scene-function formulas")
struct TiledRaymarchTests {

    private static func sceneFunction(source: String = RaymarchFunction.mandelbulb.source,
                                      options: FormulaSceneFunctionOptions? = nil) -> EmbeddedFormula {
        EmbeddedFormula(
            schemaVersion: EmbeddedFormula.currentSchemaVersion,
            kind: .fractal,
            id: "test.scene-function",
            name: "Scene Function",
            functionStem: EmbeddedFormula.sceneFunctionName,
            metalSource: source,
            params: [FormulaParamDescriptor(index: 0, name: "Power", default: 8, min: 2, max: 12, step: 0.1)],
            shaderContract: FormulaShaderContract(version: FormulaShaderContract.sceneFunctionVersion,
                                                   sceneFunction: options))
    }

    // MARK: - Contract

    @Test("A scene function validates with sceneDE alone and maps to the engine input")
    func contractValidates() throws {
        let formula = Self.sceneFunction(options: FormulaSceneFunctionOptions(boundsRadius: 1.5, stepScale: 0.9))
        try formula.validate()
        #expect(formula.usesSceneFunctionContract)
        let function = try #require(formula.raymarchFunction)
        #expect(function.source == formula.metalSource)
        #expect(function.boundsRadius == 1.5)
        #expect(function.stepScale == 0.9)

        // Options are optional; defaults apply.
        let plain = Self.sceneFunction()
        try plain.validate()
        #expect(plain.raymarchFunction?.boundsRadius == FormulaSceneFunctionOptions.defaultBoundsRadius)
        #expect(plain.raymarchFunction?.stepScale == FormulaSceneFunctionOptions.defaultStepScale)
    }

    @Test("Other formulas are not scene functions")
    func otherContractsAreUnaffected() {
        var formula = Self.sceneFunction()
        formula.shaderContract = FormulaShaderContract(version: 1)
        #expect(!formula.usesSceneFunctionContract)
        #expect(formula.raymarchFunction == nil)
        formula.shaderContract = nil
        #expect(!formula.usesSceneFunctionContract)
    }

    @Test("Validation rejects a missing sceneDE and unusable options")
    func contractRejectsBadPayloads() {
        let missing = Self.sceneFunction(source: "float notTheEntryPoint(float3 p) { return length(p) - 1.0; }")
        #expect(throws: EmbeddedFormula.ValidationError.missingFunctionDefinition("sceneDE")) {
            try missing.validate()
        }
        for options in [FormulaSceneFunctionOptions(boundsRadius: 0, stepScale: 0.9),
                        FormulaSceneFunctionOptions(boundsRadius: .infinity, stepScale: 0.9),
                        FormulaSceneFunctionOptions(boundsRadius: 2, stepScale: 0),
                        FormulaSceneFunctionOptions(boundsRadius: 2, stepScale: 1.5)] {
            #expect(throws: EmbeddedFormula.ValidationError.invalidSceneFunction) {
                try Self.sceneFunction(options: options).validate()
            }
        }
    }

    @Test("Bounds and step scale are part of the formula's identity")
    func optionsChangeSourceHash() {
        let a = Self.sceneFunction(options: FormulaSceneFunctionOptions(boundsRadius: 1.5))
        let b = Self.sceneFunction(options: FormulaSceneFunctionOptions(boundsRadius: 2.5))
        #expect(a.sourceHash != b.sourceHash)
        // Explicit defaults and omitted options compile to the same kernel.
        #expect(Self.sceneFunction().sourceHash
                == Self.sceneFunction(options: FormulaSceneFunctionOptions()).sourceHash)
    }

    @Test("Scene-function options decode with either key missing")
    func optionsDecodeWithDefaults() throws {
        let json = #"{"version":3,"dependencies":[],"sceneFunction":{"boundsRadius":1.25}}"#
        let contract = try JSONDecoder().decode(FormulaShaderContract.self, from: Data(json.utf8))
        #expect(contract.version == FormulaShaderContract.sceneFunctionVersion)
        #expect(contract.sceneFunction?.boundsRadius == 1.25)
        #expect(contract.sceneFunction?.stepScale == FormulaSceneFunctionOptions.defaultStepScale)
    }

    @Test("The fragment compiler refuses a scene function instead of failing on missing DE functions")
    func fragmentCompilerRefuses() {
        #expect(throws: CustomShaderCompilerError.self) {
            _ = try CustomShaderCompiler.synthesizeSource(fractal: Self.sceneFunction(), spaceWarp: nil)
        }
    }

    // MARK: - Studio

    @Test("Studio derives the fixed stem and reads @bounds / @stepScale")
    @MainActor
    func studioPragmas() {
        let source = FormulaEditorModel.newSceneFunctionTemplate
        #expect(FormulaPragmaParser.deriveSceneFunctionStem(from: source) == .derived("sceneDE"))
        #expect(FormulaPragmaParser.deriveSceneFunctionStem(from: "// float sceneDE(float3 p) {") == .missing)

        let options = FormulaPragmaParser.sceneFunctionOptions(in: source, fallback: FormulaSceneFunctionOptions())
        #expect(options.boundsRadius == 1.5)
        #expect(options.stepScale == 0.95)

        // Unusable values keep the fallback.
        let fallback = FormulaSceneFunctionOptions(boundsRadius: 4, stepScale: 0.5)
        let bad = FormulaPragmaParser.sceneFunctionOptions(in: "// @bounds -2\n// @stepScale 3", fallback: fallback)
        #expect(bad == fallback)
    }

    @Test("A new Studio scene-function draft is a valid scene function with one parameter")
    @MainActor
    func studioDraft() throws {
        let model = FormulaEditorModel()
        model.startNewSceneFunctionDraft()
        let draft = model.currentDraft()
        try draft.validate()
        #expect(draft.usesSceneFunctionContract)
        #expect(draft.functionStem == "sceneDE")
        #expect(draft.params.map(\.name) == ["Power"])
        #expect(draft.raymarchFunction?.boundsRadius == 1.5)
    }

    // MARK: - Source composition

    @Test("Composed source: defines, then the user's code under its own #line, then the engine",
          .enabled(if: MTLCreateSystemDefaultDevice() != nil, "No Metal device available"))
    func composedSourceLayout() throws {
        let template = "HEAD\n\(TiledRaymarchCompiler.marker)\nTAIL\n"
        let device = try #require(MTLCreateSystemDefaultDevice())
        let compiler = try TiledRaymarchCompiler(device: device, template: template)
        let function = RaymarchFunction(source: "float sceneDE(float3 p, constant float *params, int iterations, float time) { return 1.0; }",
                                        boundsRadius: 2, stepScale: 0.5)
        let source = compiler.composedSource(for: function)

        #expect(source.hasPrefix("#define RM_BOUNDS_RADIUS 2.0f\n#define RM_STEP_SCALE 0.5f\n"))
        #expect(!source.contains("RM_USER_COLOR"))
        let user = try #require(source.range(of: "#line 1 \"\(TiledRaymarchCompiler.userSourceFileName)\"\n" + function.source))
        let engine = try #require(source.range(of: "#line 1 \"\(TiledRaymarchCompiler.engineSourceFileName)\"\n"))
        let head = try #require(source.range(of: "HEAD"))
        let tail = try #require(source.range(of: "TAIL"))
        #expect(head.upperBound <= user.lowerBound)
        #expect(user.upperBound <= engine.lowerBound)
        #expect(engine.upperBound <= tail.lowerBound)
    }

    @Test("sceneColor switches on only when the source defines it")
    func sceneColorDetection() {
        #expect(!TiledRaymarchCompiler.definesSceneColor(RaymarchFunction.mandelbulb.source))
        #expect(!TiledRaymarchCompiler.definesSceneColor("// float3 sceneColor(float3 p, float3 normal, constant float *params, float time);"))
        #expect(!TiledRaymarchCompiler.definesSceneColor("/* float3 sceneColor(float3 p) */"))
        #expect(TiledRaymarchCompiler.definesSceneColor(
            "float3 sceneColor(float3 p, float3 normal, constant float *params, float time) { return float3(1.0); }"))
    }

    @Test("Float literals are always valid Metal")
    func literals() {
        #expect(TiledRaymarchCompiler.literal(3) == "3.0f")
        #expect(TiledRaymarchCompiler.literal(0.95) == "0.95f")
        #expect(TiledRaymarchCompiler.literal(.nan) == "1.0f")
    }

    @Test("The embedded template carries the splice marker and the kernel")
    func embeddedTemplate() {
        #expect(EmbeddedMetalSources.tiledRaymarcherH.contains(TiledRaymarchCompiler.marker))
        #expect(EmbeddedMetalSources.tiledRaymarcherH.contains("kernel void \(TiledRaymarchCompiler.kernelName)("))
    }

    // MARK: - Uniforms

    @Test("TiledRaymarchUniforms matches CommonUniforms in TiledRaymarcher.h")
    func uniformLayout() {
        // 41 four-byte fields, packed_float3 + float pairs, no padding.
        #expect(MemoryLayout<TiledRaymarchUniforms>.size == 164)
        #expect(MemoryLayout<TiledRaymarchUniforms>.stride == 164)
        #expect(MemoryLayout<TiledRaymarchUniforms>.offset(of: \.cameraPosition) == 0)
        #expect(MemoryLayout<TiledRaymarchUniforms>.offset(of: \.cameraForward) == 16)
        #expect(MemoryLayout<TiledRaymarchUniforms>.offset(of: \.cameraRight) == 32)
        #expect(MemoryLayout<TiledRaymarchUniforms>.offset(of: \.cameraUp) == 48)
        #expect(MemoryLayout<TiledRaymarchUniforms>.offset(of: \.lightPosition) == 64)
        #expect(MemoryLayout<TiledRaymarchUniforms>.offset(of: \.lightColor) == 80)
        #expect(MemoryLayout<TiledRaymarchUniforms>.offset(of: \.lightIntensity) == 92)
        #expect(MemoryLayout<TiledRaymarchUniforms>.offset(of: \.ambientIntensity) == 96)
        #expect(MemoryLayout<TiledRaymarchUniforms>.offset(of: \.maxIterations) == 100)
        #expect(MemoryLayout<TiledRaymarchUniforms>.offset(of: \.maxSteps) == 104)
        #expect(MemoryLayout<TiledRaymarchUniforms>.offset(of: \.minDistance) == 108)
        #expect(MemoryLayout<TiledRaymarchUniforms>.offset(of: \.maxDistance) == 112)
        #expect(MemoryLayout<TiledRaymarchUniforms>.offset(of: \.bailoutRadius) == 116)
        #expect(MemoryLayout<TiledRaymarchUniforms>.offset(of: \.backgroundColor) == 120)
        #expect(MemoryLayout<TiledRaymarchUniforms>.offset(of: \.colorScheme) == 132)
        #expect(MemoryLayout<TiledRaymarchUniforms>.offset(of: \.enableShadows) == 136)
        #expect(MemoryLayout<TiledRaymarchUniforms>.offset(of: \.enableAmbientOcclusion) == 140)
        #expect(MemoryLayout<TiledRaymarchUniforms>.offset(of: \.shadowSoftness) == 144)
        #expect(MemoryLayout<TiledRaymarchUniforms>.offset(of: \.time) == 148)
        #expect(MemoryLayout<TiledRaymarchUniforms>.offset(of: \.tanHalfFov) == 152)
        #expect(MemoryLayout<TiledRaymarchUniforms>.offset(of: \.aspectRatio) == 156)
        #expect(MemoryLayout<TiledRaymarchUniforms>.offset(of: \.pad5) == 160)
    }

    @Test("The camera comes from the fragment renderer's matrices, in model space")
    func cameraFromMatrices() {
        // The viewport's view matrix (camera 3 units back) with a 2x zoom:
        // in model space the camera sits 1.5 units from the origin.
        let scale: Float = 2
        var modelView = matrix_identity_float4x4
        modelView.columns.0.x = scale
        modelView.columns.1.y = scale
        modelView.columns.2.z = scale
        modelView.columns.3 = SIMD4(0, 0, -3, 1)
        let projection = RenderPrecompute.makePerspectiveProjection(
            fovyRadians: .pi / 3, aspect: 2, nearZ: 0.01, farZ: 500)

        var uniforms = TiledRaymarchUniforms()
        uniforms.setCamera(projection: projection, inverseModelView: modelView.inverse,
                           outputHeight: 1000, boundsRadius: 1, maxViewDistance: 12)

        func near(_ a: Float, _ b: Float) -> Bool { abs(a - b) < 1e-4 }
        #expect(near(uniforms.cameraPosition.0, 0) && near(uniforms.cameraPosition.1, 0) && near(uniforms.cameraPosition.2, 1.5))
        #expect(near(uniforms.cameraForward.0, 0) && near(uniforms.cameraForward.1, 0) && near(uniforms.cameraForward.2, -1))
        #expect(near(uniforms.cameraRight.0, 1) && near(uniforms.cameraUp.1, 1))
        #expect(near(uniforms.tanHalfFov, tan(Float.pi / 6)))
        #expect(near(uniforms.aspectRatio, 2))
        // Half a pixel footprint where the bounding sphere starts (0.5 away).
        let footprint = 2 * tan(Float.pi / 6) / 1000
        #expect(abs(uniforms.minDistance - 0.5 * footprint * 0.5) < 1e-7)
        #expect(uniforms.maxDistance == 12)

        // A horizon nearer than the far side of the bounds is pushed out to it.
        uniforms.setCamera(projection: projection, inverseModelView: modelView.inverse,
                           outputHeight: 1000, boundsRadius: 1, maxViewDistance: 0.1)
        #expect(near(uniforms.maxDistance, 2.5))
    }

    // MARK: - GPU

    @Test("The example Mandelbulb compiles and renders: shape in the middle, background in the corner",
          .enabled(if: MTLCreateSystemDefaultDevice() != nil, "No Metal device available"),
          .timeLimit(.minutes(2)))
    func rendersAFrame() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let compiler = try TiledRaymarchCompiler(device: device)
        let pipeline = try await compiler.pipeline(for: .mandelbulb)
        // Cached afterwards, for the render thread's synchronous lookup.
        #expect(compiler.cachedPipeline(for: .mandelbulb) != nil)

        // Not a multiple of the tile, so partial tiles are exercised too.
        let side = 100
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm,
                                                                  width: side, height: side, mipmapped: false)
        descriptor.usage = [.shaderWrite, .shaderRead]
        descriptor.storageMode = .shared
        let output = try #require(device.makeTexture(descriptor: descriptor))
        let queue = try #require(device.makeCommandQueue())
        let commandBuffer = try #require(queue.makeCommandBuffer())

        // Default uniforms: camera at (0, 0, 3) looking at the origin, black background.
        var uniforms = TiledRaymarchUniforms()
        uniforms.maxDistance = 10
        #expect(TiledRaymarchCompiler.encode(pipeline, into: commandBuffer, output: output,
                                             uniforms: uniforms, params: [8]))
        commandBuffer.commit()
        await commandBuffer.completed()
        #expect(commandBuffer.status == .completed)

        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        pixels.withUnsafeMutableBytes { bytes in
            output.getBytes(bytes.baseAddress!, bytesPerRow: side * 4,
                            from: MTLRegionMake2D(0, 0, side, side), mipmapLevel: 0)
        }
        func pixel(_ x: Int, _ y: Int) -> [UInt8] { Array(pixels[(y * side + x) * 4 ..< (y * side + x) * 4 + 4]) }

        // The corner ray misses the bounding sphere.
        #expect(pixel(0, 0) == [0, 0, 0, 255])
        #expect(pixel(side - 1, side - 1) == [0, 0, 0, 255])
        // The centre ray hits the bulb and is lit.
        let centre = pixel(side / 2, side / 2)
        #expect(centre[3] == 255)
        #expect(centre[0] > 0 || centre[1] > 0 || centre[2] > 0)
    }

    @Test("A broken function reports the user's own line number",
          .enabled(if: MTLCreateSystemDefaultDevice() != nil, "No Metal device available"),
          .timeLimit(.minutes(2)))
    func compileErrorsMapToUserLines() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let compiler = try TiledRaymarchCompiler(device: device)
        let broken = RaymarchFunction(source: """
        float sceneDE(float3 p, constant float *params, int iterations, float time) {
            return length(p) - undeclaredRadius;
        }
        """)
        do {
            _ = try await compiler.pipeline(for: broken)
            Issue.record("A function using an undeclared identifier compiled")
        } catch let error as TiledRaymarchError {
            guard case .compileFailed(let log) = error else {
                Issue.record("Expected a compile failure, got \(error)")
                return
            }
            let rebased = log.replacingOccurrences(of: "\(TiledRaymarchCompiler.userSourceFileName):", with: "program_source:")
            let diagnostics = MetalCompileLogParser.parse(log: rebased, userSourceStartLine: 1, userSourceLineCount: 3)
            #expect(MetalCompileLogParser.primaryError(in: diagnostics)?.userLine == 2)
        }
    }
}
