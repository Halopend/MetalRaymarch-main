import Foundation

/// The Standard Engine splices a scene's formula and effect files into its whole shader, which takes half a minute to compile.
/// The Verified Engine reads the same files by itself, in well under a second. So when it is on, a scene opens at once, and the
/// Standard Engine's shader is compiled after it, for when that engine draws again.
@MainActor
extension AppModel {
    /// Whether a scene with these files can open before the Standard Engine's shader for them is there.
    func opensWithoutStandardShader(_ formula: EmbeddedFormula?, _ surface: SurfaceEffectConfig) -> Bool {
        EngineTrialSwitch.shared.enabled && EngineTrialSwitch.shared.status != .failed && EngineTrial.canRead(formula, surface)
    }

    /// Compiles the Standard Engine's shader once the scene is on screen, or once it is known that only that engine can draw it.
    func compileStandardShaderLater(_ formula: EmbeddedFormula?, _ surface: SurfaceEffectConfig) {
        cancelStandardShader()
        let formula = formula?.isBundledConstructionPrimitive == true ? nil : formula
        guard !renderSettings.hasPreparedShader(for: formula, surface: surface), let prepare = prepareSurfaceEffectHandler else { return }
        awaitsStandardShader = true
        standardShaderTask = Task { @MainActor [weak self] in
            await self?.verifiedEngineGoesFirst()
            guard !Task.isCancelled else { return }
            var failure: (any Error)?
            do { try await prepare(formula, surface) } catch { failure = error }
            guard let self, !Task.isCancelled else { return }
            awaitsStandardShader = false; lacksStandardShaderForGood = failure.map { !($0 is CancellationError) } ?? false
            // While the other engine draws the scene, nobody misses this shader.
            if let failure, !(failure is CancellationError), !EngineTrialSwitch.shared.draws {
                errorReporter.report(.preset(.importFailed(String(localized: "Failed to compile custom shader: \(failure.localizedDescription)"))))
            }
        }
    }

    /// Waits while the Verified Engine compiles the small programs that the picture waits for, at most ten seconds. Its status is
    /// still the last scene's for a moment.
    func verifiedEngineGoesFirst() async {
        let limit = ContinuousClock.now + .seconds(10), engine = EngineTrialSwitch.shared
        repeat { try? await Task.sleep(for: .milliseconds(300)) } while !Task.isCancelled && ContinuousClock.now < limit && engine.enabled && (engine.status == .preparing || shaderStatus.isBuilding)
    }

    /// The Standard Engine has to draw a scene whose shader nobody asked for any more.
    func compileMissingStandardShader() {
        guard !awaitsStandardShader, !lacksStandardShaderForGood else { return }
        compileStandardShaderLater(activeEmbeddedFormula, renderSettings.surfaceEffect)
    }

    /// Another scene or file takes over.
    func cancelStandardShader() {
        standardShaderTask?.cancel(); standardShaderTask = nil; awaitsStandardShader = false; lacksStandardShaderForGood = false
    }
}
