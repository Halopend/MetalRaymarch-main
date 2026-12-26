import Foundation
import Observation
import Synchronization

/// Verified Engine, a trial on Vision Pro: one scene drawn by the engine in `Engine/` in place of the app's
/// own renderer. Never saved, and off at launch unless `THRESHOLD_VERIFIED_ENGINE=1`. The render thread reads the plain mirrors.
@Observable
final class EngineTrialSwitch {
    @MainActor static let shared = EngineTrialSwitch()

    /// A Space Ring Odyssey: a plain Kleinian, without the glow and surface effects the engine does not draw.
    static let sceneID = UUID(uuidString: "43F8F97E-592A-4511-A12E-4EDACFAA5BD4")!

    enum Status: Sendable {
        case otherScene, unavailable, preparing, drawing, failed
        var title: String {
            switch self {
            case .otherScene: String(localized: "Open A Space Ring Odyssey")
            case .unavailable: String(localized: "Not with this view or filter")
            case .preparing: String(localized: "Preparing…")
            case .drawing: String(localized: "Drawing this scene")
            case .failed: String(localized: "Could not start")
            }
        }
    }

    private static let mirror = Mutex((isEnabled: ProcessInfo.processInfo.environment["THRESHOLD_VERIFIED_ENGINE"] == "1", isSceneOpen: false))
    static var isEnabled: Bool { mirror.withLock { $0.isEnabled } }
    static var isSceneOpen: Bool { mirror.withLock { $0.isSceneOpen } }
    static func sceneChanged(to id: UUID?) { mirror.withLock { $0.isSceneOpen = id == sceneID } }

    var enabled = EngineTrialSwitch.isEnabled {
        didSet { let enabled = enabled; Self.mirror.withLock { $0.isEnabled = enabled } }
    }
    var status = Status.otherScene
}

#if os(visionOS)
@preconcurrency import CompositorServices
import Metal
import QuartzCore
import VerifiedEngine
import simd

/// The engine with the trial's scene. The scene stays where its file puts it, and the eyes move instead, so the
/// app's own placement, dragging and zoom apply without the engine knowing of them.
/// Made on a background task and then used only by the render actor.
final class EngineTrial: @unchecked Sendable {
    private struct Missing: Error {}
    private let renderer: VerifiedEngine.Renderer, file: SceneFile
    /// The app's model space to the engine's scene.
    private let sceneFromModel: simd_float4x4
    private let began = CACurrentMediaTime()

    /// Reads the scene and compiles it, which takes too long for the render thread.
    init(device: MTLDevice) throws {
        guard let formula = Bundle.main.url(forResource: "Kleinian", withExtension: "threshfx", subdirectory: "VerifiedEngine"),
              let scene = Bundle.main.url(forResource: "A_Space_Ring_Odyssey_43F8F97E", withExtension: "thresh") else { throw Missing() }
        file = try SceneFile(data: Data(contentsOf: scene), formulas: SceneFile.formulas([FormulaFile(contentsOf: formula)]))
        let place = file.scene.nodes[0].placement
        var turned = simd_float4x4(place.rotation); for i in 0..<3 { turned[i] *= place.scale }
        turned[3] = SIMD4(place.position, 1); sceneFromModel = turned
        renderer = try VerifiedEngine.Renderer(device: device)
        try renderer.render(file.scene, camera: file.camera, width: 64, height: 64)
    }

    /// Adds the whole scene, colour and depth, to a frame. When it throws, the app's renderer can still draw the
    /// frame: that clears what is there.
    func encode(modelFromEyes: [simd_float4x4], castsShadows: Bool, drawable: LayerRenderer.Drawable, to command: MTLCommandBuffer) throws {
        let sceneFromHead = sceneFromModel * modelFromEyes[0] * drawable.views[0].transform.inverse
        let viewer = SIMD3(sceneFromHead[3].x, sceneFromHead[3].y, sceneFromHead[3].z)
        // The scene's units in one metre of the room.
        let scale = simd_length(sceneFromHead[2])
        let maps = drawable.rasterizationRateMaps
        let views = drawable.views.indices.map { k -> EyeView in
            let place = drawable.views[k].textureMap
            let map = maps.indices.contains(place.textureIndex) ? maps[place.textureIndex] : maps.first
            let layer = map.map { min(place.sliceIndex, $0.layerCount - 1) } ?? 0
            let size = map?.physicalSize(layer: layer) ?? MTLSize(width: Int(place.viewport.width), height: Int(place.viewport.height), depth: 1)
            return EyeView(sceneFromEye: sceneFromModel * modelFromEyes[k], projection: drawable.computeProjection(viewIndex: k),
                           width: size.width, height: size.height, viewer: viewer, rates: map, layer: layer,
                           far: file.camera.far * max(scale, 1) + simd_distance(viewer, file.camera.eye))
        }
        var scene = file.scene; scene.time = CACurrentMediaTime() - began
        // The room kept clear is as large in the room whatever the scene's size.
        scene.clearing?.radius *= scale; scene.clearing?.fade *= scale
        try renderer.encode(scene, views: views, options: .init(castsShadows: castsShadows), to: command)
        for (k, view) in drawable.views.enumerated() {
            let place = view.textureMap, pass = MTLRenderPassDescriptor()
            let color = drawable.colorTextures[place.textureIndex], depth = drawable.depthTextures[place.textureIndex]
            // Eyes side by side in one texture: only the first clears it.
            let isShared = drawable.views[..<k].contains { $0.textureMap.textureIndex == place.textureIndex && $0.textureMap.sliceIndex == place.sliceIndex }
            pass.colorAttachments[0].texture = color; pass.colorAttachments[0].slice = place.sliceIndex
            pass.colorAttachments[0].loadAction = isShared ? .load : .clear; pass.colorAttachments[0].storeAction = .store
            pass.depthAttachment.texture = depth; pass.depthAttachment.slice = place.sliceIndex
            pass.depthAttachment.loadAction = isShared ? .load : .clear; pass.depthAttachment.clearDepth = 0; pass.depthAttachment.storeAction = .store
            guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { throw Missing() }
            defer { encoder.endEncoding() }
            encoder.label = "Verified Engine"
            let corner = maps.isEmpty ? SIMD2(Float(place.viewport.originX), Float(place.viewport.originY)) : .zero
            try renderer.show(eye: k, view: views[k], corner: corner, color: color.pixelFormat, depth: depth.pixelFormat, in: encoder)
        }
    }
}

/// What the render actor keeps of the trial.
struct EngineTrialState {
    enum Engine { case none, preparing, ready(EngineTrial), failed }
    var engine = Engine.none
    /// Whether it drew the last frame.
    var isDrawing = false
    var published: EngineTrialSwitch.Status?
}

extension Renderer {
    /// Draws the frame with the trial's engine when it is switched on and can. False leaves the frame to the app's
    /// renderer, which is also what draws while the engine gets ready. `isPlain` is a frame without filters.
    func encodeEngineTrial(isPlain: Bool, castsShadows: Bool, drawable: LayerRenderer.Drawable, commandBuffer: MTLCommandBuffer) -> Bool {
        guard EngineTrialSwitch.isEnabled else {
            if case .none = engineTrial.engine {} else { engineTrial.engine = .none }   // gives its memory back
            return false
        }
        guard EngineTrialSwitch.isSceneOpen else { publishEngineTrial(.otherScene); return false }
        guard isPlain, !passthroughBackgroundActive, !MarchHeatmapSwitch.isEnabled, !FoveationViewSwitch.isEnabled else {
            publishEngineTrial(.unavailable); return false
        }
        switch engineTrial.engine {
        case .none:
            engineTrial.engine = .preparing; publishEngineTrial(.preparing)
            let device = device
            Task.detached(priority: .userInitiated) { [weak self] in
                let made = Result { try EngineTrial(device: device) }
                await self?.installEngineTrial(made)
            }
            return false
        case .preparing: publishEngineTrial(.preparing); return false
        case .failed: publishEngineTrial(.failed); return false
        case .ready(let trial):
            let eyes = [uniforms[0].uniforms.0.inverseModelViewMatrix, uniforms[0].uniforms.1.inverseModelViewMatrix]
            do {
                try trial.encode(modelFromEyes: Array(eyes.prefix(drawable.views.count)), castsShadows: castsShadows, drawable: drawable, to: commandBuffer)
            } catch { engineTrialFailed(error); return false }
            publishEngineTrial(.drawing)
            return true
        }
    }

    private func installEngineTrial(_ made: Result<EngineTrial, any Error>) {
        // Switched off, or stopped, in the meantime.
        guard !hasStopped, case .preparing = engineTrial.engine else { return }
        switch made {
        case .success(let trial): engineTrial.engine = .ready(trial)
        case .failure(let error): engineTrialFailed(error)
        }
    }

    private func engineTrialFailed(_ error: any Error) {
        print("⚠️ Verified Engine: \(error.localizedDescription)")
        engineTrial.engine = .failed; publishEngineTrial(.failed)
    }

    private func publishEngineTrial(_ status: EngineTrialSwitch.Status) {
        guard engineTrial.published != status else { return }
        engineTrial.published = status
        Task { @MainActor in EngineTrialSwitch.shared.status = status }
    }
}
#endif
