import Foundation
import Synchronization
@preconcurrency import Metal
import Testing
@testable import Threshold

@Suite("Prepared formula activation", .serialized)
struct PreparedFormulaActivationTests {
    private actor Gate {
        var waiting = false
        private var continuation: CheckedContinuation<Void, Never>?
        func suspend() async {
            await withCheckedContinuation { continuation = $0; waiting = true }
        }
        func release() { continuation?.resume(); continuation = nil }
    }

    @Test("A superseded preparation cannot overwrite a newer activation or detach", arguments: [false, true])
    func supersededPreparation(duringPipeline: Bool) async throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let library = try await device.makeLibrary(source: """
        #include <metal_stdlib>
        using namespace metal;
        vertex float4 screenshotVertexShader(uint id [[vertex_id]]) { return float4(0, 0, 0, 1); }
        fragment float4 fragmentShaderMono() { return float4(1); }
        """, options: nil)
        for detach in [false, true] {
            let gate = Gate()
            let compiler = CustomShaderCompiler(device: device) { source in
                if !duringPipeline, source.contains("WAIT_FOR_NEWER") { await gate.suspend() }
                return library
            }
            let box = CustomShaderSession(compiler: compiler)
            let builder = ViewportSpecializedPipelineBuilder(device: device,
                colorPixelFormat: .rgba16Float, depthPixelFormat: .depth32Float,
                vertexDescriptor: MTLVertexDescriptor(), cache: ViewportSpecializedPipelineCache())
            var older = FractalPrimitiveKind.sphere.formula
            older.metalSource += "\n// WAIT_FOR_NEWER"
            let waitingFormula = older
            let pending = Task {
                try await box.prepare(waitingFormula, device: device) { library, hash in
                    if duringPipeline { await gate.suspend() }
                    return try await builder.prepareGeneric(library: library, hash: hash)
                }.binding
            }
            while !(await gate.waiting) { await Task.yield() }
            try await box.activate(detach ? nil : FractalPrimitiveKind.box.formula, device: device, builder: builder)
            let winner = box.snapshot()
            await gate.release()
            do {
                try await pending.value
                Issue.record("A superseded activation must report cancellation")
            } catch is CancellationError {} catch { throw error }
            #expect(box.snapshot().hash == winner.hash)
            #expect(box.snapshot().pipeline === winner.pipeline)
        }
    }

    @Test("Failed pipeline preparation retains the complete previous activation")
    func failedPreparationKeepsPrevious() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let goodLibrary = try await device.makeLibrary(source: """
        #include <metal_stdlib>
        using namespace metal;
        vertex float4 screenshotVertexShader(uint id [[vertex_id]]) { return float4(0, 0, 0, 1); }
        fragment float4 fragmentShaderMono() { return float4(1); }
        """, options: nil)
        let badLibrary = try await device.makeLibrary(source: "kernel void missingEntryPoints() {}", options: nil)
        let compiler = CustomShaderCompiler(device: device) { source in
            source.contains("FAIL_PIPELINE") ? badLibrary : goodLibrary
        }
        let box = CustomShaderSession(compiler: compiler)
        let cache = ViewportSpecializedPipelineCache()
        let builder = ViewportSpecializedPipelineBuilder(device: device,
            colorPixelFormat: .rgba16Float, depthPixelFormat: .depth32Float,
            vertexDescriptor: MTLVertexDescriptor(), cache: cache)
        var formula = FractalPrimitiveKind.sphere.formula
        try await box.activate(formula, device: device, builder: builder)
        let ready = box.snapshot()
        #expect(ready.library != nil)
        #expect(ready.pipeline != nil)
        let pipeline = try #require(ready.pipeline)
        let preparations = Mutex(0)
        let prepare: CustomShaderSession.PipelinePreparer = { _, _ in
            preparations.withLock { $0 += 1 }
            return pipeline
        }
        var warmed = formula
        warmed.metalSource += "\n// PREWARM_ONLY"
        try await box.prewarm(warmed, device: device, pipeline: prepare)
        #expect(box.snapshot().hash == ready.hash)
        let unchanged = try await box.prepare(formula, device: device, pipeline: prepare)
        #expect(!unchanged.changed)
        #expect(preparations.withLock { $0 } == 1)
        let forced = try await box.prepare(formula, device: device, force: true, pipeline: prepare)
        #expect(forced.changed)
        #expect(preparations.withLock { $0 } == 2)
        formula.metalSource += "\n// FAIL_PIPELINE"
        do {
            try await box.activate(formula, device: device, builder: builder)
            Issue.record("A missing fragment entry point must fail preparation")
        } catch {}
        let retained = box.snapshot()
        #expect(retained.hash == ready.hash)
        #expect(retained.pipeline === ready.pipeline)
        #expect(retained.library === ready.library)
        try await box.activate(nil, device: device, builder: builder)
        #expect(box.snapshot().hash == nil)
        #expect(box.snapshot().pipeline == nil)
    }

    @Test("Scene snapshots retain their exact prepared shader across replacement and detach")
    @MainActor
    func frameBindingIsAtomic() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let library = try await device.makeLibrary(source: """
        #include <metal_stdlib>
        using namespace metal;
        vertex float4 v(uint id [[vertex_id]]) { return float4(0, 0, 0, 1); }
        fragment float4 f() { return float4(1); }
        """, options: nil)
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: "v")
        descriptor.fragmentFunction = library.makeFunction(name: "f")
        descriptor.colorAttachments[0].pixelFormat = .rgba16Float
        let pipeline = try await device.makeRenderPipelineState(descriptor: descriptor)
        var a = FractalPrimitiveKind.sphere.formula
        a.metalSource += "\n// editable A"
        var b = a
        b.metalSource += "\n// editable B"
        let bindingA = SceneShaderBinding(library: library, hash: "a", pipeline: pipeline, formula: a)
        let bindingB = SceneShaderBinding(library: library, hash: "b", pipeline: pipeline, formula: b)
        let settings = RenderSettings()
        settings.registerPreparedShader(bindingA, for: a)
        var presetA = AppModel.makeCustomPreset(from: a)
        presetA.fractalIterations = 5
        presetA.apply(to: settings)
        let frameA = EvaluatedSceneFrame.capture(settings, at: 1)
        settings.registerPreparedShader(SceneShaderBinding(library: library, hash: "a", pipeline: pipeline, formula: a), for: a)
        #expect(settings.sceneLoadGeneration == frameA.sceneGeneration)
        #expect(settings.snapshot().shaderBinding === bindingA)
        settings.registerPreparedShader(bindingB, for: b)
        #expect(settings.snapshot().shaderBinding === bindingA)
        var presetB = AppModel.makeCustomPreset(from: b)
        presetB.fractalIterations = 12
        presetB.apply(to: settings)
        let frameB = EvaluatedSceneFrame.capture(settings, at: 2)
        #expect(frameA.settings.shaderBinding === bindingA)
        #expect(frameA.settings.fractalIterations == 5)
        #expect(frameB.settings.shaderBinding === bindingB)
        #expect(frameB.settings.fractalIterations == 12)
        #expect(frameA.sceneGeneration != frameB.sceneGeneration)
        let formulaA = a, formulaB = b
        // Stress the lock boundary with independent render capture and scene writers.
        let mismatches = Mutex(0)
        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global().async {
            for index in 0..<1000 {
                settings.withSceneReplacement {
                    settings.fractalIterations = index.isMultiple(of: 2) ? 5 : 12
                    settings.selectFormulaShader(index.isMultiple(of: 2) ? formulaA : formulaB)
                }
            }
            group.leave()
        }
        group.enter()
        DispatchQueue.global().async {
            for _ in 0..<1000 {
                let snapshot = settings.snapshot()
                let expected = snapshot.shaderBinding?.hash == "a" ? 5 : 12
                if snapshot.fractalIterations != expected { mismatches.withLock { $0 += 1 } }
            }
            group.leave()
        }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            group.notify(queue: .main) { continuation.resume() }
        }
        #expect(mismatches.withLock { $0 } == 0)
        FractalPreset(name: "Built in").apply(to: settings)
        #expect(settings.snapshot().shaderBinding == nil)
        #expect(frameB.settings.shaderBinding === bindingB)
    }

    @Test("Fragment profile preserves formula entry points without compute kernels")
    func fragmentProfileCompiles() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let formula = try #require(EmbeddedFormula.studioDraft(for: .boxFoldMandelbulb,
            parameterValues: FractalModelType.boxFoldMandelbulb.defaultFormulaParams(), mandelboxScale: 2.8))
        let compiler = CustomShaderCompiler(device: device, profile: .fragment)
        let library = try await compiler.library(forFractal: formula, spaceWarp: nil)
        #expect(library.functionNames.contains("fragmentShaderMono"))
        #expect(library.functionNames.contains("fragmentShader"))
        #expect(!library.functionNames.contains(where: { $0.lowercased().contains("adaptive") }))
    }
}
