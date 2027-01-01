import Foundation
import Testing
@testable import Threshold

@MainActor
@Suite("Shader compile status", .serialized, .usesSharedStore)
struct ShaderCompileStatusTests {
    private actor Gate {
        private var continuations: [CheckedContinuation<Void, Never>] = []
        private(set) var arrivals = 0
        func wait() async {
            arrivals += 1
            await withCheckedContinuation { continuations.append($0) }
        }
        func open() {
            continuations.forEach { $0.resume() }
            continuations = []
        }
    }

    /// Runs `body` on the hosted app's model with a stand-in compiler.
    private func withApp(prepare: @escaping @Sendable (EmbeddedFormula?, SurfaceEffectConfig) async throws -> Void,
                         _ body: (AppModel) async throws -> Void) async throws {
        let app = try #require(AppModel.shared)
        let original = (prepare: app.prepareSurfaceEffectHandler, shader: app.shaderStatus,
                        ready: app.rendererStartupWarmupComplete, surface: app.renderSettings.surfaceEffect,
                        lighting: app.renderSettings.lightingMode)
        defer {
            app.cancelEffectSelection()
            app.prepareSurfaceEffectHandler = original.prepare
            app.shaderStatus = original.shader
            app.rendererStartupWarmupComplete = original.ready
            app.renderSettings.surfaceEffect = original.surface
            app.renderSettings.lightingMode = original.lighting
            app.controlStateStore.loadFromSettings()
        }
        app.prepareSurfaceEffectHandler = prepare
        app.shaderStatus = ShaderStatus(level: .ready)
        app.rendererStartupWarmupComplete = true
        try await body(app)
    }

    @Test("A picked atmosphere compiles and applies without its panel, and reports its level")
    func selectionOutlivesPanel() async throws {
        let gate = Gate()
        try await withApp(prepare: { _, _ in await gate.wait() }) { app in
            var config = SurfaceEffectConfig.standard
            config.setAtmosphere(BundledAtmosphereEffects.heightFog)
            app.chooseSurfaceEffect(config, for: .atmosphere)
            let task = try #require(app.effectSelectionTask)
            while await gate.arrivals == 0 { await Task.yield() }
            #expect(app.isCompilingEffectSelection)
            #expect(app.shaderCompileStage == .atmosphere)
            await gate.open()
            await task.value
            #expect(app.renderSettings.surfaceEffect.atmosphere?.id == BundledAtmosphereEffects.heightFog.id)
            #expect(app.effectSelection == nil)
            #expect(app.customFormulaCompileStatus == nil)
        }
    }

    @Test("While the Verified Engine draws, a pick applies at once and goes back if it does not compile")
    func appliesAtOnce() async throws {
        let gate = Gate(), engine = EngineTrialSwitch.shared, before = (engine.enabled, engine.status)
        defer { (engine.enabled, engine.status) = before }
        try await withApp(prepare: { _, config in
            if config.effect != nil { throw CocoaError(.featureUnsupported) }
            await gate.wait()
        }) { app in
            app.renderSettings.surfaceEffect = .standard
            engine.enabled = true; engine.status = .drawing(width: 1, height: 1)
            var config = SurfaceEffectConfig.standard
            config.setAtmosphere(BundledAtmosphereEffects.heightFog)
            app.chooseSurfaceEffect(config, for: .atmosphere)
            #expect(app.renderSettings.surfaceEffect.atmosphere?.id == BundledAtmosphereEffects.heightFog.id)
            #expect(!app.isCompilingEffectSelection)
            while await gate.arrivals == 0 { await Task.yield() }
            await gate.open()
            await app.effectSelectionTask?.value
            #expect(app.renderSettings.surfaceEffect.atmosphere?.id == BundledAtmosphereEffects.heightFog.id)

            app.chooseSurfaceEffect(.simple(), for: .surface)
            #expect(app.renderSettings.surfaceEffect.effect != nil)
            await app.effectSelectionTask?.value
            #expect(app.renderSettings.surfaceEffect.effect == nil)
            #expect(app.effectSelection?.failure != nil)
        }
    }

    @Test("While the Verified Engine gets ready, a pick does not wait for the Standard Engine's shader")
    func appliesWhilePreparing() async throws {
        let gate = Gate(), engine = EngineTrialSwitch.shared, before = (engine.enabled, engine.status)
        defer { (engine.enabled, engine.status) = before }
        try await withApp(prepare: { _, _ in await gate.wait() }) { app in
            app.renderSettings.surfaceEffect = .standard
            engine.enabled = true; engine.status = .preparing
            app.chooseSurfaceEffect(.simple(), for: .surface)
            #expect(app.renderSettings.surfaceEffect.effect != nil && !app.isCompilingEffectSelection)
            // The other engine's compile comes after it.
            #expect(await gate.arrivals == 0)
            while await gate.arrivals == 0 { try await Task.sleep(for: .milliseconds(20)) }
            await gate.open()
        }
    }

    @Test("A pick cancelled by a scene load neither applies nor reports a failure")
    func cancelledSelection() async throws {
        let gate = Gate()
        try await withApp(prepare: { _, _ in await gate.wait() }) { app in
            app.renderSettings.surfaceEffect = .standard
            app.chooseSurfaceEffect(.simple(), for: .surface)
            let task = try #require(app.effectSelectionTask)
            while await gate.arrivals == 0 { await Task.yield() }
            app.cancelEffectSelection()
            await gate.open()
            await task.value
            #expect(app.renderSettings.surfaceEffect.effect == nil)
            #expect(app.effectSelection == nil)
        }
    }

    @Test("The status button cancels a compile at once, and a late failure is not reported")
    func cancelFromStatus() async throws {
        let gate = Gate()
        try await withApp(prepare: { _, _ in
            await gate.wait()
            throw CocoaError(.featureUnsupported)
        }) { app in
            app.renderSettings.surfaceEffect = .standard
            app.chooseSurfaceEffect(.simple(), for: .surface)
            let task = try #require(app.effectSelectionTask)
            while await gate.arrivals == 0 { await Task.yield() }
            #expect(app.canCancelShaderCompile)
            app.cancelShaderCompile()
            #expect(app.customFormulaCompileStatus == nil)
            #expect(!app.isCompilingEffectSelection)
            await gate.open()
            await task.value
            #expect(app.renderSettings.surfaceEffect.effect == nil)
            #expect(app.effectSelection == nil)
        }
    }

    private func surfaceImport() -> ExternalFileImportRequest {
        var effect = BundledSurfaceEffects.simple
        effect.id = "test.background-import.\(UUID().uuidString)"
        return ExternalFileImportRequest(fileName: "test.threshfx", fileExtension: "threshfx", payload: .effect(effect))
    }

    @Test("Import closes its sheet while compiling, and cancelling saves nothing")
    func importRunsInBackground() async throws {
        let gate = Gate()
        try await withApp(prepare: { _, _ in await gate.wait() }) { app in
            app.renderSettings.surfaceEffect = .standard
            let request = surfaceImport()
            let entries = app.formulaLibrary.entries.count
            app.pendingExternalImport = request
            app.importExternalFile(request)
            #expect(app.pendingExternalImport == nil)
            let task = try #require(app.externalEffectImportTask)
            while await gate.arrivals == 0 { await Task.yield() }
            #expect(app.shaderCompileStage == .surface)
            app.cancelShaderCompile()
            await gate.open()
            await task.value
            #expect(app.pendingExternalImport == nil)
            #expect(app.renderSettings.surfaceEffect.effect == nil)
            #expect(app.formulaLibrary.entries.count == entries)
        }
    }

    @Test("A failed background import brings its sheet back with the reason")
    func failedImportReturns() async throws {
        try await withApp(prepare: { _, _ in throw CocoaError(.featureUnsupported) }) { app in
            let request = surfaceImport()
            app.pendingExternalImport = request
            app.importExternalFile(request)
            await app.externalEffectImportTask?.value
            #expect(app.pendingExternalImport?.id == request.id)
            #expect(app.externalImportFailure?.requestID == request.id)
            app.cancelExternalImport(request)
            #expect(app.pendingExternalImport == nil)
            #expect(app.externalImportFailure == nil)
        }
    }

    @Test("A failure is kept for the panel to show when it opens again")
    func failureIsKept() async throws {
        try await withApp(prepare: { _, _ in throw CocoaError(.featureUnsupported) }) { app in
            app.chooseSurfaceEffect(.simple(), for: .surface)
            await app.effectSelectionTask?.value
            #expect(app.effectSelection?.kind == .surface)
            #expect(app.effectSelection?.failure != nil)
            #expect(!app.isCompilingEffectSelection)
        }
    }

    @Test("Shows only work that the picture waits for")
    func stageOrder() async throws {
        try await withApp(prepare: { _, _ in }) { app in
            let previous = app.customFormulaCompileStatus
            defer { app.customFormulaCompileStatus = previous }
            app.customFormulaCompileStatus = nil
            #expect(app.shaderCompileStage == nil)
            app.shaderStatus = ShaderStatus(level: .ready, isBuilding: true)
            #expect(app.shaderCompileStage == nil)
            app.shaderStatus = ShaderStatus(level: .compiling)
            #expect(app.shaderCompileStage == nil)
            app.shaderStatus = ShaderStatus(level: .compiling, isBuilding: true)
            #expect(app.shaderCompileStage == .scene)
            app.customFormulaCompileStatus = .init(id: UUID(), stage: .formula(name: "Test"))
            #expect(app.shaderCompileStage == .formula(name: "Test"))
            app.rendererStartupWarmupComplete = false
            #expect(app.shaderCompileStage == .preparing)
        }
    }
}

@Test("The Verified Engine is on at a first launch, keeps the choice, and stays out of tests and benchmarks")
func verifiedEngineAtLaunch() {
    #expect(EngineTrialSwitch.atLaunch(environment: [:], saved: nil))
    #expect(!EngineTrialSwitch.atLaunch(environment: [:], saved: false))
    #expect(EngineTrialSwitch.atLaunch(environment: [:], saved: true))
    #expect(!EngineTrialSwitch.atLaunch(environment: ["THRESHOLD_VERIFIED_ENGINE": "0"], saved: true))
    #expect(EngineTrialSwitch.atLaunch(environment: ["THRESHOLD_VERIFIED_ENGINE": "1", "THRESHOLD_BENCHMARK": "1"], saved: false))
    #expect(!EngineTrialSwitch.atLaunch(environment: ["THRESHOLD_BENCHMARK": "1"], saved: true))
    #expect(!EngineTrialSwitch.atLaunch(environment: ["XCTestConfigurationFilePath": "x"], saved: true))
}

@Test("Adaptive Sampling starts off and keeps the choice, and a test or benchmark neither reads nor changes it")
func adaptiveSamplingIsRemembered() throws {
    let name = "AdaptiveSampling-\(UUID().uuidString)", store = try #require(UserDefaults(suiteName: name)); defer { store.removePersistentDomain(forName: name) }
    #expect(!EngineTrialSwitch.samplesAtLaunch(environment: [:], store: store))
    EngineTrialSwitch.keepSampling(true, environment: [:], store: store); #expect(EngineTrialSwitch.samplesAtLaunch(environment: [:], store: store))
    for run in [["XCTestConfigurationFilePath": "x"], ["THRESHOLD_BENCHMARK": "1"]] {
        #expect(!EngineTrialSwitch.samplesAtLaunch(environment: run, store: store))
        EngineTrialSwitch.keepSampling(false, environment: run, store: store); #expect(EngineTrialSwitch.samplesAtLaunch(environment: [:], store: store))
    }
    EngineTrialSwitch.keepSampling(false, environment: [:], store: store); #expect(!EngineTrialSwitch.samplesAtLaunch(environment: [:], store: store))
}
