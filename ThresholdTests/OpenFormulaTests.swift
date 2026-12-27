import Foundation
import Testing
@testable import Threshold

@Suite("Verified Engine, opening a formula", .usesSharedStore, .serialized)
@MainActor
struct OpenFormulaTests {
    @Test("A formula opens while the Standard Engine's shader for it still compiles")
    func opensAtOnce() async throws {
        let was = EngineTrialSwitch.shared.enabled; EngineTrialSwitch.shared.enabled = true
        defer { EngineTrialSwitch.shared.enabled = was }
        let app = AppModel(); Self.apps.append(app); app.pendingSceneEditsBackupTask?.cancel()
        let preset = try #require(PresetManager.bundledPresetsForBenchmark().first { $0.name == "Pseudo Knightyan" })
        var isCompiling = false, isDone = false
        app.prepareSurfaceEffectHandler = { @MainActor _, _ in isCompiling = true; while !isDone { try await Task.sleep(for: .milliseconds(20)) } }
        app.activateEmbeddedFormulaHandler = { @MainActor _ in }
        app.loadStaticScene(preset, options: [])
        for _ in 0..<3000 where !(isCompiling && app.renderSettings.fractalType == .custom) { try await Task.sleep(for: .milliseconds(20)) }
        #expect(app.renderSettings.fractalType == .custom && app.activeEmbeddedFormula?.name == "Pseudo Knightyan")
        #expect(isCompiling && app.awaitsStandardShader && app.renderSettings.snapshot().lacksShader)
        #expect(app.customFormulaCompileStatus == nil)
        isDone = true
        for _ in 0..<3000 where app.awaitsStandardShader { try await Task.sleep(for: .milliseconds(20)) }
        #expect(!app.awaitsStandardShader)
    }
    private static var apps: [AppModel] = []
}
