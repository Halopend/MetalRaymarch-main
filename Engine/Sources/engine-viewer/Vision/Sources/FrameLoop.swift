import ARKit
import CompositorServices
import Metal
import VerifiedEngine
import simd

/// Draws frames for the headset on a thread of its own.
final class FrameLoop {
    private let layer: LayerRenderer, shared: Shared, renderer: Renderer, queue: MTLCommandQueue
    private let session = ARKitSession(), tracking = WorldTrackingProvider()
    /// The scene chosen last. Its own camera is put where the head was then.
    private var place = -1
    private let slots = DispatchSemaphore(value: 2)

    static func start(_ layer: LayerRenderer, _ shared: Shared) {
        nonisolated(unsafe) let layer = layer
        let thread = Thread {
            do { try FrameLoop(layer, shared).run() } catch { let text = error.localizedDescription; shared.report { $0.problem = text } }
        }
        thread.name = "Engine frames"; thread.qualityOfService = .userInteractive; thread.start()
    }

    private init(_ layer: LayerRenderer, _ shared: Shared) throws {
        self.layer = layer; self.shared = shared; renderer = try Renderer(device: layer.device); queue = layer.device.makeCommandQueue()!
    }

    private func run() {
        let session = session, tracking = tracking
        Task { try? await session.run([tracking]) }
        while true {
            switch layer.state {
            case .paused: layer.waitUntilRunning()
            case .running: autoreleasepool { frame() }
            case .invalidated: return
            @unknown default: return
            }
        }
    }

    private func frame() {
        guard let frame = layer.queryNextFrame() else { return }
        frame.startUpdate(); let wanted = shared.wanted; frame.endUpdate()
        guard let timing = frame.predictTiming() else { return }
        LayerRenderer.Clock().wait(until: timing.optimalInputTime)
        slots.wait()
        guard let command = queue.makeCommandBuffer() else { slots.signal(); return }
        frame.startSubmission()
        guard let drawable = frame.queryDrawables().first else { slots.signal(); return }   // cancelled: the frame is gone
        defer { frame.endSubmission() }
        let at = LayerRenderer.Clock.Instant.epoch.duration(to: timing.presentationTime) / .seconds(1)
        let anchor = tracking.state == .running ? tracking.queryDeviceAnchor(atTimestamp: at) : nil
        drawable.deviceAnchor = anchor
        let head = anchor?.originFromAnchorTransform ?? matrix_identity_float4x4, middle = SIMD3(head[3].x, head[3].y, head[3].z)
        // A step in the room is a step in the scene, from where its camera stands, until hands move it.
        if place != wanted.place { let offset = wanted.eye - middle; shared.hold { $0 = Momentum(Standing(offset: offset)) }; if anchor != nil { place = wanted.place } }
        let passed = Float(min(max(at - stepped, 0), 0.1)); stepped = at
        let standing = shared.hold { $0.step(passed); return $0.shown }, sceneFromHead = standing.matrix * head, viewer = SIMD3(sceneFromHead[3].x, sceneFromHead[3].y, sceneFromHead[3].z)
        let views = drawable.views.indices.map { k -> EyeView in
            let view = drawable.views[k], map = map(drawable, view)
            let size = map.map { $0.0.physicalSize(layer: $0.1) } ?? MTLSize(width: Int(view.textureMap.viewport.width), height: Int(view.textureMap.viewport.height), depth: 1)
            return EyeView(sceneFromEye: sceneFromHead * view.transform, projection: drawable.computeProjection(viewIndex: k), width: size.width, height: size.height,
                           viewer: viewer, rates: map?.0, layer: map?.1 ?? 0, far: wanted.far * max(standing.scale, 1)).foveated(growth: wanted.foveation)
        }
        // The room kept clear is as large in the room whatever the scene's size.
        // Changed values glide, as in the Mac window. Locked ones are compiled in, so they cannot.
        var scene = wanted.scene; if !wanted.options.isLocked, let (last, then) = glided { scene = last.moved(toward: scene, share: Scene.share(of: min(at - then, 0.1), duration: 0.35)) }
        glided = (scene, at); scene.time = at - began; scene.clearing?.radius *= standing.scale; scene.clearing?.fade *= standing.scale
        do {
            try renderer.encode(scene, views: views, options: wanted.options, to: command)
            shared.report { $0.problem = nil }
        } catch { let text = error.localizedDescription; shared.report { $0.problem = text } }
        for (k, view) in drawable.views.enumerated() {
            let place = view.textureMap, pass = MTLRenderPassDescriptor(), color = drawable.colorTextures[place.textureIndex], depth = drawable.depthTextures[place.textureIndex]
            // Eyes side by side in one texture: only the first clears it.
            let action: MTLLoadAction = drawable.views[..<k].contains { $0.textureMap.textureIndex == place.textureIndex && $0.textureMap.sliceIndex == place.sliceIndex } ? .load : .clear
            pass.colorAttachments[0].texture = color; pass.colorAttachments[0].slice = place.sliceIndex; pass.colorAttachments[0].loadAction = action; pass.colorAttachments[0].storeAction = .store
            pass.depthAttachment.texture = depth; pass.depthAttachment.slice = place.sliceIndex; pass.depthAttachment.loadAction = action; pass.depthAttachment.clearDepth = 0; pass.depthAttachment.storeAction = .store
            guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { continue }
            let corner = map(drawable, view) == nil ? SIMD2(Float(place.viewport.originX), Float(place.viewport.originY)) : .zero
            try? renderer.show(eye: k, view: views[k], corner: corner, color: color.pixelFormat, depth: depth.pixelFormat, in: encoder)
            encoder.endEncoding()
        }
        drawable.encodePresent(commandBuffer: command)
        let slots = slots, shared = shared, drawn = SIMD2(views[0].width, views[0].height), viewport = drawable.views[0].textureMap.viewport, covers = SIMD2(Int(viewport.width), Int(viewport.height))
        command.addCompletedHandler { done in
            let start = done.gpuStartTime, end = done.gpuEndTime; slots.signal()
            shared.report { $0.meter.add(start: start, end: end); $0.drawn = drawn; $0.covers = covers }
        }
        command.commit()
        // For whoever reads the console: what the window shows, every few seconds.
        count += 1; if count % 270 == 0 { let r = shared.readout; print(String(format: "%@%@: %.1f ms GPU, %.1f ms a frame, slowest %.1f, %.0f fps, %d x %d", wanted.name, wanted.options.castsShadows ? " with shadows" : "", r.meter.gpu * 1000, r.meter.frame * 1000, r.meter.slowest * 1000, r.meter.framesPerSecond, r.drawn.x, r.drawn.y) + (wanted.options.isLocked ? ", locked" : "")); fflush(stdout) }
    }
    private var count = 0
    /// When the last frame was shown, for what moves on its own.
    private var stepped = 0.0
    /// The scene as last drawn, on its way to the one asked for, and when.
    private var glided: (VerifiedEngine.Scene, Double)?
    private let began = CACurrentMediaTime()

    /// The display's spacing of pixels for one eye, and which of its layers is this eye's.
    private func map(_ drawable: LayerRenderer.Drawable, _ view: LayerRenderer.Drawable.View) -> (any MTLRasterizationRateMap, Int)? {
        let maps = drawable.rasterizationRateMaps
        guard let map = maps.indices.contains(view.textureMap.textureIndex) ? maps[view.textureMap.textureIndex] : maps.first else { return nil }
        return (map, min(view.textureMap.sliceIndex, map.layerCount - 1))
    }
}
