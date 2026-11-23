import Foundation
import Testing
@testable import Threshold

@MainActor
@Suite("Renderer replacement lifecycle", .serialized)
struct RendererLifecycleTests {
    @Test("Late callbacks from a replaced renderer cannot close or ready the current immersive space")
    func staleRendererCallbacks() async throws {
        // Use the hosted app's process-lifetime model. Creating and destroying a
        // second AppModel here also registers/removes MetricKit subscribers,
        // which is unrelated to the render-loop lifecycle under test.
        let app = try #require(AppModel.shared)
        try #require(app.activeRenderLoopID == nil)
        let previousState = app.immersiveSpaceState
        let previousWarmup = app.rendererStartupWarmupComplete
        defer {
            app.cancelActiveRenderLoop()
            app.immersiveSpaceState = previousState
            app.rendererStartupWarmupComplete = previousWarmup
        }
        let firstLayer = NSObject()
        let secondLayer = NSObject()
        let oldID = try #require(app.beginRenderLoopRegistration(layerIdentity: ObjectIdentifier(firstLayer)))
        let oldTask = Task<Void, Never> {}
        app.setActiveRenderLoopTask(oldTask, id: oldID)
        // A duplicate callback must leave the running loop and handlers intact.
        #expect(app.beginRenderLoopRegistration(layerIdentity: ObjectIdentifier(firstLayer)) == nil)
        #expect(!oldTask.isCancelled)
        #expect(app.activeRenderLoopID == oldID)
        let currentID = try #require(app.beginRenderLoopRegistration(layerIdentity: ObjectIdentifier(secondLayer)))
        #expect(oldTask.isCancelled)
        app.updateImmersiveSpaceState(.open, renderLoopID: currentID)

        app.updateImmersiveSpaceState(.closed, renderLoopID: oldID)
        app.markRendererStartupComplete(renderLoopID: oldID)
        app.clearRendererHandlers(renderLoopID: oldID)
        #expect(app.immersiveSpaceState == .open)
        #expect(!app.rendererStartupWarmupComplete)
        #expect(app.activeRenderLoopID == currentID)

        app.markRendererStartupComplete(renderLoopID: currentID)
        #expect(app.rendererStartupWarmupComplete)
        app.cancelActiveRenderLoop()
        app.updateImmersiveSpaceState(.closed, renderLoopID: currentID)
        app.markRendererStartupComplete(renderLoopID: currentID)
        #expect(app.immersiveSpaceState == .open)
        #expect(!app.rendererStartupWarmupComplete)
        #expect(app.activeLayerRendererIdentity == nil)
        // Closing a layer permits a later registration, even for the same handle.
        #expect(app.beginRenderLoopRegistration(layerIdentity: ObjectIdentifier(secondLayer)) != nil)
        app.cancelActiveRenderLoop()
    }

    @Test("Late viewport readiness and teardown cannot change a replacement's handlers")
    func staleViewportCallbacks() throws {
        let app = try #require(AppModel.shared)
        let original = (owner: app.viewportCoordinatorID, ready: app.rendererStartupWarmupComplete,
                        surface: app.prepareSurfaceEffectHandler, formula: app.activateEmbeddedFormulaHandler,
                        recompile: app.forceShaderRecompileHandler, prewarm: app.warmCustomFormulaLibraryHandler,
                        command: app.viewportCommandHandler)
        defer {
            app.viewportCoordinatorID = original.owner
            app.rendererStartupWarmupComplete = original.ready
            app.prepareSurfaceEffectHandler = original.surface
            app.activateEmbeddedFormulaHandler = original.formula
            app.forceShaderRecompileHandler = original.recompile
            app.warmCustomFormulaLibraryHandler = original.prewarm
            app.viewportCommandHandler = original.command
        }
        let oldOwner = NSObject()
        let newOwner = NSObject()
        app.viewportCoordinatorID = ObjectIdentifier(newOwner)
        app.rendererStartupWarmupComplete = false
        var commands = 0
        app.viewportCommandHandler = { _ in commands += 1 }
        app.markViewportStartupComplete(ownerID: ObjectIdentifier(oldOwner))
        #expect(!app.rendererStartupWarmupComplete)
        app.markViewportStartupComplete(ownerID: ObjectIdentifier(newOwner))
        #expect(app.rendererStartupWarmupComplete)
        app.clearViewportRendererHandlers(ownerID: ObjectIdentifier(oldOwner))
        app.viewportCommandHandler?(.resetViewport)
        #expect(commands == 1)
        #expect(app.viewportCoordinatorID == ObjectIdentifier(newOwner))
        #expect(app.rendererStartupWarmupComplete)
        app.clearViewportRendererHandlers(ownerID: ObjectIdentifier(newOwner))
        #expect(app.viewportCoordinatorID == nil)
        #expect(app.viewportCommandHandler == nil)
        #expect(!app.rendererStartupWarmupComplete)
    }

}
