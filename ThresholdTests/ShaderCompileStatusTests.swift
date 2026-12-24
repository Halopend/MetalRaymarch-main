import Foundation
import Testing
@testable import Threshold

@MainActor
@Suite("Shader compile status", .serialized)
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
        let original = (prepare: app.prepareSurfaceEffectHandler, build: app.specializedBuildStageHandler,
                        ready: app.rendererStartupWarmupComplete, surface: app.renderSettings.surfaceEffect,
                        lighting: app.renderSettings.lightingMode)
        defer {
            app.cancelEffectSelection()
            app.prepareSurfaceEffectHandler = original.prepare
            app.specializedBuildStageHandler = original.build
            app.rendererStartupWarmupComplete = original.ready
            app.renderSettings.surfaceEffect = original.surface
            app.renderSettings.lightingMode = original.lighting
            app.controlStateStore.loadFromSettings()
        }
        app.prepareSurfaceEffectHandler = prepare
        app.specializedBuildStageHandler = nil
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

    @Test("The level the picture waits for comes before the faster variants")
    func stageOrder() async throws {
        try await withApp(prepare: { _, _ in }) { app in
            let previous = app.customFormulaCompileStatus
            defer { app.customFormulaCompileStatus = previous }
            app.customFormulaCompileStatus = nil
            #expect(app.shaderCompileStage == nil)
            app.specializedBuildStageHandler = { .baking }
            #expect(app.shaderCompileStage == .baking)
            app.customFormulaCompileStatus = .init(id: UUID(), stage: .formula(name: "Test"))
            #expect(app.shaderCompileStage == .formula(name: "Test"))
            app.rendererStartupWarmupComplete = false
            #expect(app.shaderCompileStage == .preparing)
        }
    }
}
