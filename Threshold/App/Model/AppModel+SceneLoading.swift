//
//  AppModel+SceneLoading.swift
//  Threshold
//
//  Static-scene / preset loading orchestration: the eased apply path, the
//  formula-activation deferral queue, renderer-readiness wait, and per-preset
//  gesture overrides. Extracted verbatim from AppModel to keep the app
//  coordinator focused; behaviour is unchanged.
//

import Foundation

extension AppModel {

    /// Loads a jumping-off / static scene preset through the full pipeline:
    /// embedded-formula install, pipeline prep, eased parameter transition,
    /// gesture overrides, and a refresh of the shared controls. Keyboard scene
    /// switching, browsing, and external file imports all use this path.
    @MainActor
    func loadStaticScene(
        _ preset: FractalPreset,
        options: StaticSceneLoadOptions = [],
        manualSceneNavigationRequest: ManualSceneNavigationRequest? = nil
    ) {
        // Keep the outgoing scene's edits, and reopen this one as it was left
        // if it has kept edits. Must run before the animation is cleared below.
        // A scene opens with what it references resolved against what this
        // device manages; kept edits are a snapshot, so they resolve the
        // same way. What cannot be found is noted and stands in until it can.
        let catalog = effectCatalog
        let firstResolution = prepareSceneOpen(preset.resolved(in: catalog).scene, options: options)
            .resolved(in: catalog)
        let preset = firstResolution.scene
        // Reset returns to the baseline, so it follows the same versions.
        resolvePendingSceneRestore(in: catalog)
        let libraryWasUnread = !firstResolution.missing.isEmpty && !formulaLibrary.hasScanned
        if !libraryWasUnread { noteMissingContent(firstResolution.missing) }
        if manualSceneNavigationRequest == nil {
            manualStaticSceneNavigationCursor = nil
        }
        // Exit keyframe-animation mode before loading a static scene. While an
        // animation is playing, `RenderSettings.isAnimationPlaying` makes the
        // effective-target getters return the per-frame `animationBase` and the
        // keyframe loop keeps overwriting it every frame — so a newly loaded
        // scene never takes hold; the animation "overtakes" it. All entry points
        // must stop here, after capturing edits. Stopping earlier bakes a
        // partially eased frame into the outgoing scene's targets.
        // Runs synchronously (main-actor) before the async
        // apply Task so the stop lands immediately on tap/keypress.
        animationManager?.clearCurrentSceneSelection()
        // An effect still compiling was picked for the outgoing scene.
        cancelEffectSelection()
        staticSceneLoadGeneration &+= 1
        let generation = staticSceneLoadGeneration
        staticSceneLoadTask?.cancel()
        let source = options.contains(.currentSceneDraft) ? "draft" : (options.isEmpty ? "keyboard" : "external")
        let importRequest = options.contains(.closeExternalSheet) ? backgroundExternalImport : nil
        staticSceneLoadTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.staticSceneLoadGeneration == generation { self.staticSceneLoadTask = nil }
            }
            var preset = preset
            // An import whose sheet has closed is still filed when another scene
            // or import takes over before it compiled: only its place on screen
            // was given up. Landing and cancelling both clear the request.
            defer {
                if let importRequest, let current = backgroundExternalImport,
                   current.id != importRequest.id || staticSceneLoadGeneration != generation {
                    if current.id == importRequest.id { backgroundExternalImport = nil }
                    _ = persistImportedPreset(preset, options: options)
                }
            }
            let outgoingFormula = activeEmbeddedFormula
            if libraryWasUnread {
                // Something the scene names was not found, and the library
                // had not been read. Wait for it and look again before a
                // stand-in is installed or anything is reported missing.
                await formulaLibrary.waitUntilScanned()
                guard !Task.isCancelled, staticSceneLoadGeneration == generation else { return }
                let catalog = effectCatalog
                let again = preset.resolved(in: catalog)
                preset = again.scene
                if sceneOpeningSource?.id == preset.id {
                    sceneOpeningSource = sceneOpeningSource?.resolved(in: catalog).scene
                }
                resolvePendingSceneRestore(in: catalog)
                noteMissingContent(again.missing)
            }
            customSceneDiagnostic("🔬 [CSDiag] AppModel.loadStaticScene source=\(source) name='\(preset.name)' ft=\(preset.fractalType.rawValue) embeddedFormula=\(preset.embeddedFormula?.name ?? "nil")")
            if let formula = preset.embeddedFormula {
                let installResult = await installEmbeddedFormulaIfNeededAndWait(formula, selectForRendering: false, surfaceEffect: preset.resolvedSurfaceEffect,
                                                                               mayOpenEarly: Self.mayOpenEarly(options))
                guard !Task.isCancelled, staticSceneLoadGeneration == generation else { return }
                customSceneDiagnostic("🔬 [CSDiag] AppModel.loadStaticScene installEmbeddedFormula returned \(installResult)")
                if installResult == .failed { return }
                if installResult == .deferred {
                    // Renderer isn't up yet (typical: .threshfx opened from
                    // Finder before the user entered the immersive space).
                    // The formula is registered in the catalogs and
                    // `activeEmbeddedFormula` is set, but the renderer's
                    // activation handler is nil, so we can't compile the
                    // MTLLibrary yet. The renderer will pick this up the
                    // moment it starts (its startup reads
                    // `activeEmbeddedFormula` and calls the activation
                    // handler), so we just queue the preset-apply behind the
                    // handler and return immediately. The user can enter the
                    // scene at their own pace and the scene will load.
                    queuePresetApplyAfterFormulaActivation(
                        preset,
                        options: options,
                        manualSceneNavigationRequest: manualSceneNavigationRequest
                    )
                    return
                }
            } else {
                uninstallEmbeddedFormula(selectForRendering: false)
            }
            // Direct (non-deferred) load: clear any leftover queued preset /
            // scene from a previous deferred import, so a stale queued apply
            // can't fire on the next handler binding.
            pendingPresetActivationTask?.cancel()
            pendingPresetActivationGeneration &+= 1
            pendingPresetForActivation = nil
            pendingPresetSceneNavigationRequest = nil
            pendingSceneApplyAfterActivation = nil
            guard !Task.isCancelled, staticSceneLoadGeneration == generation else { return }
            let applied = await applyLoadedScene(
                preset,
                options: options,
                manualSceneNavigationRequest: manualSceneNavigationRequest,
                loadGeneration: generation
            )
            // The outgoing scene stays on screen, so it keeps its formula.
            if !applied, staticSceneLoadGeneration == generation, preset.embeddedFormula == nil,
               activeEmbeddedFormula == nil, let outgoingFormula {
                publishEmbeddedFormula(outgoingFormula)
            }
        }
    }

    /// Reset returns to a reopened scene's baseline, so the baseline resolves
    /// against the same catalog as the scene.
    @MainActor
    private func resolvePendingSceneRestore(in catalog: EffectCatalog) {
        guard let restore = pendingSceneRestore else { return }
        pendingSceneRestore = PendingSceneRestore(
            source: restore.source,
            baseline: restore.baseline.carryingMetadata(from: restore.source).resolved(in: catalog).scene)
    }

    /// Wait for `activateEmbeddedFormulaHandler` to bind, then apply the
    /// supplied preset. Surfaces a clear status message in the meantime so
    /// the user knows the import succeeded and they need to enter the scene
    /// to see it. Used as the deferred-activation follow-up to
    /// `loadStaticScene`.
    @MainActor
    func queuePresetApplyAfterFormulaActivation(
        _ preset: FractalPreset,
        options: StaticSceneLoadOptions,
        manualSceneNavigationRequest: ManualSceneNavigationRequest? = nil,
        timeout: TimeInterval = 10
    ) {
        // Persist + close the import sheet immediately so the user gets
        // visual feedback that the import succeeded. The *visual* scene
        // application (parameters, gesture overrides, eased transition) is
        // what waits for the renderer to come up.
        guard persistImportedPreset(preset, options: options) else { return }
        if options.contains(.persistLastState) {
            saveLastState()
        }
        if options.contains(.closeExternalSheet) {
            finishExternalImport()
        }
        // Stash the preset so the activateEmbeddedFormulaHandler.didSet
        // (and the renderer's startup deferred-activation block) can apply
        // it once the formula has actually been compiled in the renderer.
        // This handles the case where the user enters the scene *after* our
        // 10s timeout has expired: the renderer's startup picks up
        // `activeEmbeddedFormula` and the didSet consumes the queued preset.
        pendingPresetForActivation = preset
        pendingPresetSceneNavigationRequest = manualSceneNavigationRequest
        pendingPresetLoadOptions = options.intersection([.externalPreview, .currentSceneDraft])
        // Auto-open the immersive space if the user is on the menu (or in
        // any state other than already-open). The view that owns
        // @Environment(\.openImmersiveSpace) observes the notification and
        // triggers the open. This is the only way to bridge the import
        // sheet (AppModel-level) to the SwiftUI environment value.
        if immersiveSpaceState != .open {
            requestOpenImmersiveSpace()
        }
        // Structured poll: stored + generation-checked so a newer import or a
        // cancel replaces/aborts this one instead of racing it (double
        // compile, last-writer-wins, bogus timeout banner after cancel).
        pendingPresetActivationGeneration &+= 1
        let generation = pendingPresetActivationGeneration
        pendingPresetActivationTask?.cancel()
        pendingPresetActivationTask = Task { @MainActor [weak self] in
            guard let self else { return }
            customSceneDiagnostic("🔬 [CSDiag] queuePresetApplyAfterFormulaActivation name='\(preset.name)' hash=\(preset.embeddedFormula?.shortHash ?? "nil")")
            let deadline = Date().addingTimeInterval(timeout)
            while self.activateEmbeddedFormulaHandler == nil {
                if Task.isCancelled || self.pendingPresetActivationGeneration != generation {
                    return // superseded or cancelled — never apply this preset
                }
                if Date() > deadline {
                    // Only complain if the preset is still the queued one — a
                    // newer import may have replaced the slot meanwhile.
                    if self.pendingPresetForActivation?.id == preset.id {
                        self.errorReporter.report(.preset(.importFailed(
                            String(localized: "Custom scene is queued. Enter the immersive space to compile and render the custom shader.")
                        )))
                    }
                    return
                }
                try? await Task.sleep(nanoseconds: 100_000_000) // 100ms
            }
            if Task.isCancelled || self.pendingPresetActivationGeneration != generation {
                return
            }
            // Handler is now bound. Activate the formula, then run the
            // standard preset-apply path. The renderer's startup also runs
            // its own one-shot activation on `activeEmbeddedFormula`; the
            // activation is a no-op when hash + library already match.
            if let handler = self.activateEmbeddedFormulaHandler,
               let formula = preset.embeddedFormula,
               !self.opensWithoutStandardShader(formula, preset.resolvedSurfaceEffect) {
                let compileStatusID = UUID()
                self.customFormulaCompileStatus = .init(id: compileStatusID, stage: .formula(name: formula.name))
                defer { if self.customFormulaCompileStatus?.id == compileStatusID { self.customFormulaCompileStatus = nil } }
                do {
                    try await handler(formula)
                } catch is CancellationError {
                    // Superseded by a newer import/activation: it now owns the
                    // custom slot and the pending-preset state. Tearing down
                    // the registration or clearing the pending slot here would
                    // destroy the winner's work.
                    return
                } catch {
                    self.errorReporter.report(.preset(.importFailed(
                        String(localized: "Failed to compile custom shader: \(error.localizedDescription)")
                    )))
                    // Uninstall only when the failing formula is still active.
                    if self.activeEmbeddedFormulaHash == formula.shortHash {
                        self.uninstallEmbeddedFormula()
                    }
                    self.pendingPresetForActivation = nil
                    self.pendingPresetSceneNavigationRequest = nil
                    return
                }
            }
            if Task.isCancelled || self.pendingPresetActivationGeneration != generation {
                return
            }
            // If didSet hasn't already drained pendingPresetForActivation
            // (it may have, since it fires whenever the handler is bound),
            // apply the preset now and clear the slot. Re-check identity: a
            // newer import may have replaced the queued preset while we
            // awaited the activation.
            if self.pendingPresetForActivation?.id == preset.id {
                self.pendingPresetForActivation = nil
                self.pendingPresetSceneNavigationRequest = nil
                await self.applyLoadedScene(
                    preset,
                    options: self.pendingPresetLoadOptions,
                    manualSceneNavigationRequest: manualSceneNavigationRequest
                )
            }
        }
    }

    /// A file from outside waits until its shader compiled: one that does not is not kept.
    private static func mayOpenEarly(_ options: StaticSceneLoadOptions) -> Bool {
        options.isDisjoint(with: [.saveToLibrary, .closeExternalSheet, .externalPreview])
    }

    /// The shared tail of `loadStaticScene` and
    /// `queuePresetApplyAfterFormulaActivation`. Runs the eased preset
    /// transition, gesture overrides, and sheet/library/lastState cleanup
    /// exactly once per scene load. Caller is responsible for ensuring the
    /// formula is compiled before invoking this. False when the scene was not
    /// applied (nor queued) and the previous one is still in place.
    @MainActor
    @discardableResult
    func applyLoadedScene(
        _ preset: FractalPreset,
        options: StaticSceneLoadOptions,
        manualSceneNavigationRequest: ManualSceneNavigationRequest? = nil,
        loadGeneration: UInt64? = nil
    ) async -> Bool {
        // Activation already prepared a correct generic pipeline. Commit scene
        // parameters without another specialization await: otherwise the new
        // formula could render for seconds with the outgoing scene's settings.
        // Exact variants are optimized lazily by the renderer for both bundled
        // and external scenes.
        guard !Task.isCancelled,
              loadGeneration.map({ $0 == staticSceneLoadGeneration }) ?? true else { return false }
        cancelStandardShader()
        if let prepare = prepareSurfaceEffectHandler {
            let surface = preset.resolvedSurfaceEffect
            do {
                if Self.mayOpenEarly(options), preset.embeddedFormula != nil || surface.needsCustomLibrary,
                   opensWithoutStandardShader(preset.embeddedFormula, surface) {
                    compileStandardShaderLater(preset.embeddedFormula, surface)
                } else if surface.needsCustomLibrary {
                    try await runCancellableCompile(.effects(in: surface)) {
                        try await prepare(preset.embeddedFormula, surface)
                    }
                } else {
                    try await prepare(preset.embeddedFormula, surface)
                }
            } catch is CancellationError { return false }
            catch {
                errorReporter.report(.preset(.importFailed(String(localized: "Failed to compile surface effect: \(error.localizedDescription)"))))
                return false
            }
        } else if preset.resolvedSurfaceEffect.needsCustomLibrary {
            queuePresetApplyAfterFormulaActivation(preset, options: options, manualSceneNavigationRequest: manualSceneNavigationRequest)
            return true
        }
        guard !Task.isCancelled, loadGeneration.map({ $0 == staticSceneLoadGeneration }) ?? true else { return false }
        guard persistImportedPreset(preset, options: options) else { return false }
        customSceneDiagnostic("🔬 [CSDiag] applyLoadedScene committing prepared scene")
        // This device's own view, when the scene keeps one. Reopened edits are
        // snapshots with no device views, so they come back exactly as left.
        let device = SceneDeviceClass.current
        let shown = preset.resolved(for: device)
        // Snapshot the currently displayed parameters so the load can ease
        // from them toward the new preset.
        renderSettings.withSceneTransaction {
            renderSettings.beginSceneTransitionSnapshot()
            let heldBounding = overridesSceneBounding ? HeldBounding(renderSettings) : nil
            presetManager.loadPreset(
                shown,
                into: renderSettings,
                includePerformance: false,
                resetEnvironment: true,
                scope: options.restoreScope
            )
            if let quality = shown.framing(for: device)?.quality {
                // A quality level kept for this device was chosen by hand, so
                // the raise-only ray-step policy for scene loads does not apply.
                renderSettings.baseFractalIterations = quality.fractalIterations
                renderSettings.baseMaxRaySteps = quality.maxRaySteps
            }
            heldBounding?.restore(into: renderSettings)
            // The preset is now authoritative. Discard layer-stack history from
            // the previous scene before the next audio tick can resolve an old
            // music base and write it back over the newly loaded values.
            parameterPipeline.resetForSceneLoad()
            // A drag still easing was heading for a value in the scene just replaced.
            DragSmoothingClock.shared.cancelAll()
            // Ease displayed parameters toward the new preset's values over the
            // configured "Same Scene Transition Time" instead of snapping.
            renderSettings.commitSceneTransition()
            applyPresetGestureOverridesIfNeeded(for: shown)
        }
        syncGestureProcessor()
        rememberActiveResetPreset(shown)
        finishSceneOpen(shown, options: options)
        if options.contains(.persistLastState) {
            saveLastState()
        }
        controlStateStore.loadFromSettings()
        // The scene is in place: what it shows stand-ins for is now read
        // from it, also for a load that waited for the renderer.
        refreshMissingContent(force: true)
        if options.contains(.closeExternalSheet) {
            finishExternalImport()
        }
        if let manualSceneNavigationRequest {
            completeManualSceneNavigation(
                manualSceneNavigationRequest,
                sceneName: preset.name
            )
        }
        return true
    }

    /// Commit an external static scene whose preview is already applied: save
    /// it to the library and end the preview without re-applying the preset,
    /// so the live view (including anything changed while previewing) stays
    /// put. `activeResetPreset` was already set to the file's state when the
    /// preview loaded, so Reset still returns to the imported scene.
    @MainActor
    func commitPreviewedStaticScene(_ preset: FractalPreset) {
        guard persistImportedPreset(preset, options: [.saveToLibrary]) else { return }
        clearExternalPreview(restorePreviewedState: false)
        pendingExternalImport = nil
        saveLastState()
        controlStateStore.loadFromSettings()
        ensureWindowContentVisible()
    }

    private func persistImportedPreset(_ preset: FractalPreset, options: StaticSceneLoadOptions) -> Bool {
        guard options.contains(.saveToLibrary) else { return true }
        if case .failed(let detail) = presetManager.importPreset(preset) {
            errorReporter.report(.preset(.importFailed(String(localized: "Could not save \(preset.name): \(detail)"))))
            return false
        }
        return true
    }

    /// Wait for the renderer's custom-shader activation handler to bind, then
    /// ask it to compile and install the supplied formula's MTLLibrary.
    ///
    /// On visionOS the handler binds as soon as the user enters the immersive
    /// space (see `Renderer.startRenderLoop`); on iOS / macOS the renderer
    /// runs as soon as the main view appears, so the handler is usually
    /// already present by the time a user-driven import happens.
    ///
    /// We poll the handler — not `rendererStartupWarmupComplete` — because the
    /// handler is the *minimum* signal that "the renderer is alive and can
    /// accept activations." Warmup is a stronger signal (compute pipelines
    /// cached) but it can lag by several seconds; the handler binds first.
    ///
    /// If the user never enters the immersive space, we give up after
    /// `timeout` seconds and return `false` — the renderer-side deferred
    /// activation block will still pick up `activeEmbeddedFormula` if/when
    /// the user later enters the scene, so the formula is not lost.
    @MainActor
    func waitForRendererAndActivate(_ formula: EmbeddedFormula, timeout: TimeInterval = 10) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while activateEmbeddedFormulaHandler == nil {
            if Task.isCancelled {
                // Caller superseded: stop instead of busy-spinning (the
                // swallowed sleep below no longer throttles a cancelled task).
                return false
            }
            if Date() > deadline {
                errorReporter.report(.preset(.importFailed(
                    String(localized: "Custom scene is queued. Enter the immersive space to compile and render the custom shader.")
                )))
                return false
            }
            try? await Task.sleep(nanoseconds: 100_000_000) // 100ms
        }
        guard let handler = activateEmbeddedFormulaHandler else {
            // Lost the race: the renderer torn down between our poll and now.
            errorReporter.report(.preset(.importFailed(
                String(localized: "Custom scene is queued. Enter the immersive space to compile and render the custom shader.")
            )))
            return false
        }
        // The renderer's startup also re-reads activeEmbeddedFormula and
        // activates it the moment the handler binds, but call again here to
        // cover the case where our poll won the race. The activation is a
        // no-op when the hash + library already match.
        do {
            try await handler(formula)
            return true
        } catch is CancellationError {
            // Superseded by a newer activation: it owns the slot now; leave
            // its registration (and any newer pending state) alone.
            return false
        } catch {
            errorReporter.report(.preset(.importFailed(
                String(localized: "Failed to compile custom shader: \(error.localizedDescription)")
            )))
            // Uninstall only when the failing formula is still active — a
            // later install may already have replaced it.
            if activeEmbeddedFormulaHash == formula.shortHash {
                uninstallEmbeddedFormula()
            }
            return false
        }
    }

    /// Applies preset-specific gesture binding overrides for known scenes.
    func applyPresetGestureOverridesIfNeeded(for preset: FractalPreset) {
        let normalizedName = preset.name
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        guard ["ring around the rosie", "a space ring odyssey"].contains(normalizedName),
              preset.fractalType == .kleinian else { return }

        let triplets = ParameterNodeRegistry.shared.gestureBindableTriplets(for: .kleinian)
        guard let minsTriplet = triplets.first(where: { $0.groupName == "Mins" }),
              let maxsTriplet = triplets.first(where: { $0.groupName == "Maxs" }) else { return }

        renderSettings.withPersistenceSuppressed {
            renderSettings.setBinding(
                .parameterTriplet(minsTriplet),
                for: GestureSlot(hand: .left, finger: .middle)
            )
            renderSettings.setBinding(
                .parameterTriplet(maxsTriplet),
                for: GestureSlot(hand: .right, finger: .middle)
            )
        }
    }
}


/// The user's bounding setup, held across a scene load while the Bounding
/// tab's "Override Scene" switch is on.
struct HeldBounding {
    let shapeEnabled: Bool
    let shapeType: Float
    let shapeRadius: Float
    let fogMode: Int
    let shadowDepth: Float
    let spaceEnabled: Bool
    let spaceMode: Int
    let spaceWidth: Float
    let spaceDepth: Float
    let spaceHeight: Float
    let ambient: Float

    init(_ s: RenderSettings) {
        shapeEnabled = s.boundingSphereSkipEnabled
        shapeType = s.boundingShapeType
        shapeRadius = s.boundingShapeRadius
        fogMode = s.boundingShapeFogMode
        shadowDepth = s.boundingShapeShadowDepth
        spaceEnabled = s.boundToSpaceEnabled
        spaceMode = s.boundToSpaceMode
        spaceWidth = s.boundSpaceWidth
        spaceDepth = s.boundSpaceDepth
        spaceHeight = s.boundSpaceHeight
        ambient = s.boundAmbientStrength
    }

    func restore(into s: RenderSettings) {
        s.boundingSphereSkipEnabled = shapeEnabled
        s.boundingShapeType = shapeType
        s.boundingShapeRadius = shapeRadius
        s.boundingShapeFogMode = fogMode
        s.boundingShapeShadowDepth = shadowDepth
        s.boundToSpaceEnabled = spaceEnabled
        s.boundToSpaceMode = spaceMode
        s.boundSpaceWidth = spaceWidth
        s.boundSpaceDepth = spaceDepth
        s.boundSpaceHeight = spaceHeight
        s.boundAmbientStrength = ambient
    }
}
