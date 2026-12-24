//
//  AppModel+RendererActivation.swift
//  Threshold
//
//  Render-loop lifecycle: registration handshake, active render-loop task
//  set/cancel, and renderer-handler teardown. Extracted verbatim from AppModel
//  to keep the app coordinator focused; behaviour is unchanged.
//

import Foundation

extension AppModel {

    @discardableResult
    func beginRenderLoopRegistration(layerIdentity: ObjectIdentifier) -> UUID? {
        // Repeated SwiftUI setup callbacks for the same live compositor layer
        // must not cancel its loop, recreate ARKit, or repeat Metal compilation.
        guard activeRenderLoopID == nil || activeLayerRendererIdentity != layerIdentity else { return nil }
        activeRenderLoopTask?.cancel()
        clearRendererHandlers()

        let id = UUID()
        activeRenderLoopID = id
        activeLayerRendererIdentity = layerIdentity
        rendererStartupWarmupComplete = false
        return id
    }

    func setActiveRenderLoopTask(_ task: Task<Void, Never>, id: UUID) {
        guard activeRenderLoopID == id else {
            task.cancel()
            return
        }

        activeRenderLoopTask = task
    }

    func cancelActiveRenderLoop() {
        activeRenderLoopTask?.cancel()
        activeRenderLoopTask = nil
        activeRenderLoopID = nil
        activeLayerRendererIdentity = nil
        clearRendererHandlers()
    }

    func clearRendererHandlers(renderLoopID: UUID) {
        guard activeRenderLoopID == renderLoopID else { return }

        activeRenderLoopTask = nil
        activeRenderLoopID = nil
        activeLayerRendererIdentity = nil
        clearRendererHandlers()
    }

    /// An old renderer can finish a frame after its replacement is registered.
    /// Its queued MainActor callbacks must not close or mark the new loop ready.
    func updateImmersiveSpaceState(_ state: ImmersiveSpaceState, renderLoopID: UUID) {
        guard activeRenderLoopID == renderLoopID else { return }
        if immersiveSpaceState != state { immersiveSpaceState = state }
    }

    func markRendererStartupComplete(renderLoopID: UUID) {
        guard activeRenderLoopID == renderLoopID else { return }
        rendererStartupWarmupComplete = true
    }

    func markViewportStartupComplete(ownerID: ObjectIdentifier) {
        guard viewportCoordinatorID == ownerID else { return }
        rendererStartupWarmupComplete = true
    }

    /// A deferred teardown may arrive after a replacement viewport configured
    /// itself. Only the owner that installed these handlers may remove them.
    func clearViewportRendererHandlers(ownerID: ObjectIdentifier) {
        guard viewportCoordinatorID == ownerID else { return }
        viewportCoordinatorID = nil
        prepareSurfaceEffectHandler = nil
        activateEmbeddedFormulaHandler = nil
        forceShaderRecompileHandler = nil
        warmCustomFormulaLibraryHandler = nil
        specializedBuildStageHandler = nil
        viewportCommandHandler = nil
        rendererStartupWarmupComplete = false
    }

    private func clearRendererHandlers() {
        // Invalidate completions from presentation tasks owned by the renderer
        // whose handlers are about to be removed.
        spatialMenuPresentationGeneration &+= 1
        captureScreenshotHandler = nil
        preparePipelineHandler = nil
        preparePipelineForValuesHandler = nil
        forceShaderRecompileHandler = nil
        prepareSurfaceEffectHandler = nil
        activateEmbeddedFormulaHandler = nil
        warmCustomFormulaLibraryHandler = nil
        presentSpatialMenuHandler = nil
        dismissSpatialMenuHandler = nil
        if isSpatialMenuVisible {
            setSpatialMenuVisible(false)
        }
        rendererStartupWarmupComplete = false
    }
}
