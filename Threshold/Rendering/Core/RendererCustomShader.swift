//
//  RendererCustomShader.swift
//  Threshold
//
//  Adds runtime-compiled embedded formula support to the Renderer actor.
//
//  When an `EmbeddedFormula` is active (loaded from a `.threshfx`, `.threshanim`,
//  or `.thresh` file), the renderer compiles its Metal source via
//  `CustomShaderCompiler` and routes pipeline lookups for
//  `FractalModelType.custom` through the resulting `MTLLibrary`. Cache keys for
//  custom-formula pipelines are prefixed with `CX{shortHash}_` so they coexist
//  with the bundled built-in pipelines and so a formula switch can evict only
//  the previous formula's entries.
//

import Foundation
import Metal
import QuartzCore

extension Renderer {

    // MARK: - Self-heal

    /// Last-resort recovery for frames that arrive with `fractalType == .custom`
    /// but no compiled custom library. That state means a preset referencing a
    /// `.threshfx` formula was applied before (or its activation was lost
    /// across) the renderer's activation — cold-start file opens, immersive
    /// space re-entry rebinding handlers, or preview/import interleavings can
    /// all order that way, and without recovery the scene renders fog/sky
    /// forever. The formula stays registered on AppModel, so the renderer can
    /// simply re-activate it itself: any ordering bug degrades to a brief sky
    /// flash instead of a dead scene. Debounced to one attempt per second so a
    /// formula that genuinely fails to compile cannot hot-loop the compiler.
    func scheduleCustomLibrarySelfHeal() {
        let now = CACurrentMediaTime()
        guard ShaderCompilationGate.canCompile, !customLibrarySelfHealInFlight,
              now - lastCustomLibrarySelfHealAttempt > 1.0 else { return }
        customLibrarySelfHealInFlight = true
        lastCustomLibrarySelfHealAttempt = now

        Task { [weak self] in
            guard let self else { return }
            let formula = await MainActor.run { self.appModel.activeEmbeddedFormula }
            if formula != nil || self.appModel.renderSettings.surfaceEffect.customEffect != nil {
                do {
                    let prepared = try await self.activateEmbeddedFormula(formula, surfaceEffect: self.appModel.renderSettings.surfaceEffect)
                    if let prepared { self.appModel.renderSettings.registerPreparedShader(prepared, for: formula) }
                    print("🔧 [CustomScene] Self-heal: recompiled effect set after a frame requested it with no library installed")
                } catch {
                    print("❌ [CustomScene] Self-heal activation failed: \(error)")
                }
            }
            await self.finishCustomLibrarySelfHeal()
        }
    }

    private func finishCustomLibrarySelfHeal() {
        customLibrarySelfHealInFlight = false
    }

    /// Cache-key prefix to apply when looking up pipelines for the active
    /// embedded formula (returns "" when no custom library is active).
    func customCacheKeyPrefix() -> String {
        // Namespace whenever ANY custom library is active — a custom fractal OR a
        // custom space warp riding a built-in — so warp-on-built-in pipelines do
        // not collide with the default-library built-in pipelines.
        guard let h = frameShaderBinding?.hash else { return "" }
        return "CX\(h)_"
    }

    /// Returns the library that should resolve fragment / compute functions.
    /// Built-in fractals continue to render through the bundled default library
    /// so their cache stays hot.
    func renderingLibrary() -> MTLLibrary? {
        // Return the active custom library for ANY fractal type: a custom fractal
        // renders its own DE; a built-in with an active space warp renders the
        // built-in DE (present in the superset library) with the warp injected.
        // nil → the bundled default library.
        return frameShaderBinding?.library
    }

    /// Every draw/compute request binds the resources carried by its own settings,
    /// including captures made between display frames.
    func bindFrameShader(_ binding: SceneShaderBinding?) {
        if frameShaderBinding?.id != binding?.id {
            resetPipelineFastPaths()
        }
        frameShaderBinding = binding
    }

    // MARK: - Activation / deactivation

    /// Compiles the supplied formula and installs its library, evicting any
    /// previous custom-formula pipelines. Pass `nil` to deactivate.
    ///
    /// Throws if Metal compilation fails. The renderer continues to function
    /// (built-in fractal types unaffected).
    @discardableResult
    func activateEmbeddedFormula(_ formula: EmbeddedFormula?,
                                 surfaceEffect: SurfaceEffectConfig = .standard,
                                 force: Bool = false) async throws -> SceneShaderBinding? {
        customShaderActivationGeneration &+= 1
        let generation = customShaderActivationGeneration
        let prepared = try await Self.customShaderSession.prepare(
            formula, surfaceEffect: surfaceEffect, device: device, force: force
        ) { library, hash in
            try await self.prepareCustomGenericPipeline(library: library, hash: hash, generation: generation)
        }
        // Keep actor-local cache bookkeeping behind the same reentrancy guard
        // as activation: a newer request can run before this continuation resumes.
        guard generation == customShaderActivationGeneration else { throw CancellationError() }
        if prepared.changed {
            if let binding = prepared.binding {
                pipelineCache["CX\(binding.hash)_GENERIC"] = binding.pipeline
                retainCustomShaderPipelines(mostRecentHash: binding.hash)
                customSceneDiagnostic("🔬 [CSDiag] Activated effect set hash=\(binding.hash)")
            } else {
                resetPipelineFastPaths()
                customSceneDiagnostic("🔬 [CSDiag] Library detached; pipelines retained")
            }
        }
        return prepared.binding
    }

    private func prepareCustomGenericPipeline(library: MTLLibrary, hash: String,
                                              generation: UInt64) async throws -> MTLRenderPipelineState {
        if let cached = pipelineCache["CX\(hash)_GENERIC"] { return cached }
        let device = self.device
        // Immutable native configuration; pipeline construction stays off actor.
        nonisolated(unsafe) let layerRenderer = self.layerRenderer
        let sampleCount = rasterSampleCount
        nonisolated(unsafe) let vertexDescriptor = mtlVertexDescriptor
        let archive = await pipelineArchiveTask().value
        while true {
            try await ShaderCompilationGate.waitUntilIdle()
            guard !hasStopped, generation == customShaderActivationGeneration else { throw CancellationError() }
            do {
                return try await Task.detached(priority: .userInitiated) {
                    try Renderer.buildSpecializedPipeline(device: device, layerRenderer: layerRenderer,
                        rasterSampleCount: sampleCount, mtlVertexDescriptor: vertexDescriptor,
                        identity: nil, library: library, archive: archive)
                }.value
            } catch is ShaderCompilationGate.Deferred {
                // Unlike optional prewarming, an activation needs this PSO.
                // Retry after the gesture without losing the prepared library.
                continue
            }
        }
    }

    // MARK: - Force recompile (debug)

    /// Compile `formula`'s MTLLibrary into this renderer's compiler cache
    /// WITHOUT installing it. Backs `AppModel.warmCustomFormulaLibraryHandler`
    /// (Custom Scenes browse prewarm): a prewarmed formula makes the eventual
    /// `activateEmbeddedFormula` a cache hit, skipping the ~10–40 s compile.
    func prewarmCustomFormula(_ formula: EmbeddedFormula,
                                             surfaceEffect: SurfaceEffectConfig = .standard) async throws {
        try await Self.customShaderSession.prewarm(formula, surfaceEffect: surfaceEffect, device: device)
    }

    // MARK: - Force recompile (debug)

    /// Debug "Force Recompile": drop every cached pipeline state (built-in +
    /// custom) so they rebuild fresh on the next frames, and recompile the
    /// active custom `.threshfx` library from source. Safe to call mid-render:
    /// the actor serializes this against frame-time pipeline selection, and a
    /// cleared cache falls back to the base `pipelineState` while specialized
    /// variants rebuild lazily (the same path used for cold starts and formula
    /// switches). Returns a short status summary for the UI.
    func forceRecompileShaders() async -> String {
        do {
            try await ShaderCompilationGate.waitUntilIdle()
        } catch {
            return "Recompile cancelled."
        }
        let renderCount = pipelineCache.count

        // Drop all cached pipeline states; next frames rebuild lazily.
        pipelineCache.removeAll()
        literalPipelineCache.removeAll()
        pendingPipelineBuildKeys.invalidate()
        renderPipelineBuildRetryStates.removeAll()
        recentCustomFormulaHashes.removeAll()
        resetPipelineFastPaths()

        // If a custom formula is active, recompile it from source. Evicting the
        // compiler's library cache and bypassing the unchanged guard forces
        // `activateEmbeddedFormula` past its no-op guard and re-runs the Metal
        // compiler instead of returning the cached `MTLLibrary`.
        let formula = await MainActor.run { appModel.activeEmbeddedFormula }
        let surface = appModel.renderSettings.surfaceEffect
        if formula != nil || surface.customEffect != nil {
            await Self.customShaderSession.compiler(for: device).evictAll()
            do {
                if let prepared = try await activateEmbeddedFormula(formula, surfaceEffect: surface, force: true) {
                    appModel.renderSettings.registerPreparedShader(prepared, for: formula)
                }
                return "Recompiled '\(formula?.name ?? surface.effect?.name ?? "Surface")' and cleared \(renderCount) render pipelines."
            } catch {
                return "⚠️ Recompile of '\(formula?.name ?? "Surface")' failed: \(error.localizedDescription)"
            }
        }

        return "Cleared \(renderCount) render pipelines — rebuilding on next frames."
    }

    // MARK: - Eviction

    /// How many recent custom formulas keep their specialized pipelines cached.
    /// Keys are namespaced per formula hash (`CX{hash}_`) and frame-time
    /// selection filters to the ACTIVE hash, so retained pipelines are inert
    /// until their formula re-activates — switching back becomes a cache hit
    /// instead of a recompile storm. Pipelines are small (~100-500 KB each),
    /// so four formulas' worth is a few MB at most.
    static let customPipelineRetentionLimit = 4

    /// Record `hash` as the most recently used custom formula and evict
    /// pipelines only for formulas that fall off the MRU list. Replaces the
    /// previous blanket "evict every CX* entry on each switch", which forced
    /// a full recompile every time the user A/B'd two formulas.
    func retainCustomShaderPipelines(mostRecentHash hash: String) {
        recentCustomFormulaHashes.removeAll { $0 == hash }
        recentCustomFormulaHashes.insert(hash, at: 0)
        while recentCustomFormulaHashes.count > Self.customPipelineRetentionLimit {
            let evicted = recentCustomFormulaHashes.removeLast()
            evictCustomShaderPipelines(forHash: evicted)
        }
        resetPipelineFastPaths()
    }

    /// Drop cached pipelines belonging to one specific custom formula.
    func evictCustomShaderPipelines(forHash hash: String) {
        let prefix = "CX\(hash)_"
        pendingPipelineBuildKeys.invalidate(prefix: prefix)
        resetPipelineFastPaths()
        var renderEvicted = 0

        for key in pipelineCache.keys.filter({ $0.hasPrefix(prefix) }) {
            pipelineCache.removeValue(forKey: key)
            renderEvicted += 1
        }
        for key in literalPipelineCache.keys.filter({ $0.hasPrefix(prefix) }) {
            literalPipelineCache.removeValue(forKey: key)
            renderEvicted += 1
        }
        if RENDERER_DEBUG && renderEvicted > 0 {
            print("🧹 [CustomShader] Evicted \(renderEvicted) render pipelines for \(hash)")
        }
        customSceneDiagnostic("🔬 [CSDiag] evictCustomShaderPipelines(forHash: \(hash)) render=\(renderEvicted)")
    }

    /// Reset the one-entry pipeline fast paths so a stale cached pointer from
    /// the previous formula can't be returned after a switch/deactivation.
    func resetPipelineFastPaths() {
        lastSelectedPipeline = nil
        lastSelectedIdentity = nil
    }

    /// Preserve the spatial renderer's process-wide compiler/binding ownership.
    nonisolated static let customShaderSession = CustomShaderSession()
}
