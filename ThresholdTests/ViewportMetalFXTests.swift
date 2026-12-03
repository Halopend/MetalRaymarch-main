#if os(macOS)
import Metal
import MetalFX
import QuartzCore
import Testing
import simd
@testable import Threshold

@MainActor
@Suite("Viewport MetalFX")
struct ViewportMetalFXTests {
    @Test("Projection samples the same top-left pixel offset reported to MetalFX")
    func jitterCoordinates() {
        let size = SIMD2<Float>(513, 257)
        let offset = SIMD2<Float>(0.375, -0.25)
        let projection = RenderPrecompute.makePerspectiveProjection(fovyRadians: 1, aspect: size.x / size.y,
                                                                    nearZ: 0.01, farZ: 100)
        let jittered = ViewportRenderer.jitteredProjection(projection, sampleOffset: offset, inputSize: size)
        for z: Float in [-1, -8] {
            let point = SIMD4<Float>(0.16, -0.07, z, 1)
            let a = projection * point, b = jittered * point
            let screenShift = (SIMD2(b.x, b.y) / b.w - SIMD2(a.x, a.y) / a.w) * size * SIMD2(0.5, -0.5)
            #expect(simd_length(screenShift + offset) < 0.0001)
        }
    }

    @Test("Temporal geometry follows each field in its rendering coordinate system")
    func viewDependentGeometry() {
        var a = Uniforms()
        a.inverseModelViewMatrix = matrix_identity_float4x4
        var b = a
        b.inverseModelViewMatrix.columns.3.x = 1
        #expect(ViewportRenderer.canReproject(b, previous: a))
        a.safetyBubbleEnabled = 1
        b.safetyBubbleEnabled = 1
        a.safetyBubbleStrength = 1
        b.safetyBubbleStrength = 1
        #expect(!ViewportRenderer.canReproject(b, previous: a))
        // View rotation about a stationary eye preserves this camera-centered carve.
        b.inverseModelViewMatrix = matrix4x4_rotation(radians: 0.2, axis: SIMD3(0, 1, 0))
        #expect(ViewportRenderer.canReproject(b, previous: a))
        b.sphericalInversionMode = SphericalInversionMode.outwardIn.rawValue
        #expect(!ViewportRenderer.canReproject(b, previous: b))
        #expect(!ViewportRenderer.canReproject(b, previous: nil))
        b = a
        b.handField.enabled = 1
        b.handField.leftHand = SIMD4(0, 0, 1, 1)
        #expect(!ViewportRenderer.canReproject(b, previous: a))
    }

    @Test("sRGB raymarch color reaches the final blit as linear light")
    func sRGBTransfer() throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        guard MTLFXTemporalScalerDescriptor.supportsDevice(device) else { return }
        let queue = try #require(device.makeCommandQueue())
        let w = 192, h = 128
        let scaler = ViewportTemporalUpscaler(device: device, colorFormat: .bgra8Unorm_srgb, depthFormat: .depth32Float)
        let timeout = Date().addingTimeInterval(60)
        while !scaler.prepare(inputWidth: w, inputHeight: h, outputWidth: w * 2, outputHeight: h * 2),
              Date() < timeout {
            Thread.sleep(forTimeInterval: 0.02)
        }
        let input = try #require(scaler.colorTexture)
        let depth = try #require(scaler.depthTexture)
        let motion = try #require(scaler.motionTexture)
        let output = try #require(scaler.outputTexture)
        let command = try #require(queue.makeCommandBuffer())
        let clear = MTLRenderPassDescriptor()
        clear.colorAttachments[0].texture = input
        clear.colorAttachments[0].loadAction = .clear
        clear.colorAttachments[0].storeAction = .store
        clear.colorAttachments[0].clearColor = MTLClearColorMake(0.05, 0.25, 0.60, 1)
        clear.colorAttachments[1].texture = motion
        clear.colorAttachments[1].loadAction = .clear
        clear.colorAttachments[1].storeAction = .store
        clear.depthAttachment.texture = depth
        clear.depthAttachment.loadAction = .clear
        clear.depthAttachment.storeAction = .store
        clear.depthAttachment.clearDepth = 0.5
        let fill = try #require(command.makeRenderCommandEncoder(descriptor: clear))
        fill.endEncoding()
        scaler.encode(commandBuffer: command, jitterPixels: .zero, forceReset: true)
        let readback = try #require(device.makeBuffer(length: 256, options: .storageModeShared))
        let blit = try #require(command.makeBlitCommandEncoder())
        blit.copy(from: output, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: w, y: h, z: 0),
                  sourceSize: MTLSize(width: 1, height: 1, depth: 1), to: readback, destinationOffset: 0,
                  destinationBytesPerRow: 256, destinationBytesPerImage: 256)
        blit.endEncoding()
        command.commit()
        command.waitUntilCompleted()
        try #require(command.status == .completed, "\(String(describing: command.error))")
        // The final shader reads the writable BGRA-unorm output as linear; its sRGB
        // render attachment performs the display transfer exactly once.
        try #require(output.pixelFormat == .bgra8Unorm)
        let bgr = readback.contents().assumingMemoryBound(to: UInt8.self)
        let rgb = SIMD3(Float(bgr[2]), Float(bgr[1]), Float(bgr[0])) / 255
        print("METALFX_SRGB linearRGB=\(rgb)")
        #expect(simd_length(rgb - SIMD3<Float>(0.05, 0.25, 0.60)) < 0.035)
    }

    /// A synchronous real GPU capture of the live viewport encoder. Each command completes
    /// before slot zero or its destination is reused.
    @MainActor
    private struct Capture {
        let model: AppModel
        let settings = RenderSettings()
        let renderer: ViewportRenderer
        let queue: MTLCommandQueue
        let output: MTLTexture
        let start = CACurrentMediaTime()

        init(device: MTLDevice, model: AppModel, width: Int, height: Int) throws {
            self.model = model
            let layer = CAMetalLayer()
            layer.device = device
            layer.pixelFormat = .rgba16Float
            renderer = try #require(ViewportRenderer(
                device: device, appModel: model, inputController: ViewportInputAccumulator(),
                metalLayer: layer, colorPixelFormat: layer.pixelFormat, depthPixelFormat: .depth32Float,
                clearColor: MTLClearColorMake(0, 0, 0, 1)))
            renderer.drawableSizeDidChange(CGSize(width: width, height: height))
            _ = try #require(renderer.genericPipelineSlot.waitForPipeline(timeout: 60))
            queue = try #require(device.makeCommandQueue())
            let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: width,
                                                                height: height, mipmapped: false)
            desc.usage = .renderTarget
            desc.storageMode = .shared
            output = try #require(device.makeTexture(descriptor: desc))
        }

        func render(at timestamp: Double) throws -> (path: ViewportRenderer.UpscalePath, input: SIMD2<Int>, gpuMs: Double) {
            let command = try #require(queue.makeCommandBuffer())
            let frame = EvaluatedSceneFrame.capture(settings, at: timestamp, deltaTime: 1.0 / 60)
            let result = try #require(renderer.encodeViewportFrame(commandBuffer: command, destination: output,
                                                                   frame: frame, appModel: model, frameSlot: 0))
            command.commit()
            command.waitUntilCompleted()
            try #require(command.status == .completed, "\(String(describing: command.error))")
            return (result.path, result.inputSize, (command.gpuEndTime - command.gpuStartTime) * 1000)
        }

        func pixels() -> [Float16] {
            var data = [Float16](repeating: 0, count: output.width * output.height * 4)
            data.withUnsafeMutableBytes { bytes in
                output.getBytes(bytes.baseAddress!, bytesPerRow: output.width * 8,
                                from: MTLRegionMake2D(0, 0, output.width, output.height), mipmapLevel: 0)
            }
            return data
        }
    }

    @Test("Keyframed geometry uses current pixels and rigid camera motion accumulates history")
    func animatedViewport() throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        guard MTLFXTemporalScalerDescriptor.supportsDevice(device),
              MTLFXSpatialScalerDescriptor.supportsDevice(device) else { return }
        let model = try #require(AppModel.shared)
        let previousPipelineIndicator = model.isUsingSpecializedPipeline
        defer { model.isUsingSpecializedPipeline = previousPipelineIndicator }
        let capture = try Capture(device: device, model: model, width: 512, height: 384)
        let settings = capture.settings
        // A monotonic synthetic display clock exercises the hold without advancing shader
        // wall time (the image comparison revisits exactly the same shading/dither).
        var clock: Double = 0
        func render() throws -> ViewportRenderer.UpscalePath {
            clock += 1.0 / 120
            return try capture.render(at: clock).path
        }
        try settings.withPersistenceSuppressed {
            settings.fractalType = .mandelbox
            settings.safetyBubbleEnabled = false
            settings.boundToSpaceEnabled = false
            settings.spaceWarpStack = []
            settings.position = .zero
            settings.scale = 1
            settings.detailScale = 1
            settings.resolutionScale = 0.5
            settings.baseFractalIterations = 6
            settings.baseMaxRaySteps = 64
            settings.shadowsEnabled = false
            let initial = AnimationKeyframe(from: settings, duration: 1)
            var end = initial
            end.id = UUID()
            end.easingType = .linear
            end.foldingLimit = initial.foldingLimit + 0.32
            end.synchronizeGeometryParameters(settings.geometryBindings)
            var clip = AnimationScene(name: "Viewport deformation", initialKeyframe: initial)
            clip.keyframes = [initial, end]
            let transport = AnimationTransport()
            transport.timeline = AnimationTimeline(scene: clip, globalEasing: .linear)
            transport.playhead = AnimationPlayhead(state: .playing)
            transport.apply(initial, to: settings)

            // Scalers compile asynchronously. Warm the real path before evaluating motion.
            var path = try render()
            let timeout = Date().addingTimeInterval(60)
            while path != .temporal && Date() < timeout {
                Thread.sleep(forTimeInterval: 0.02)
                path = try render()
            }
            try #require(path == .temporal)
            let spatialTimeout = Date().addingTimeInterval(60)
            var flip = true
            repeat {
                transport.apply(flip ? end : initial, to: settings)
                flip.toggle()
                path = try render()
                if path == .spatial { break }
                Thread.sleep(forTimeInterval: 0.02)
            } while Date() < spatialTimeout
            try #require(path == .spatial)
            transport.apply(initial, to: settings)
            for _ in 0..<14 { _ = try render() }
            let before = capture.pixels()
            var midPixels: [Float16] = []
            for step in 0..<3 {
                transport.advance(by: 1.0 / 30, settings: settings)
                // Each 30 Hz geometry sample lasts four 120 Hz display frames.
                // Compare the first render of a changed surface on both visits, before the
                // march guide can seed subsequent identical samples.
                for repeatIndex in 0..<4 {
                    path = try render()
                    #expect(path == .spatial)
                    if step == 2 && repeatIndex == 0 { midPixels = capture.pixels() }
                }
            }
            let middle = settings.foldingLimit
            let midPlayhead = transport.playhead
            transport.advance(by: 0.25, settings: settings)
            _ = try render()
            #expect(settings.foldingLimit != middle)

            // Revisit the very same moving sample from another geometry history.
            // A nonzero difference between initial/middle confirms that the animation moved pixels.
            transport.playhead = midPlayhead
            transport.advance(by: 0, settings: settings)
            #expect(settings.foldingLimit == middle)
            let returnedPath = try render()
            try #require(returnedPath == .spatial && path == .spatial)
            let returned = capture.pixels()
            var changed = 0, worstRepeatError: Float = 0
            for pixel in stride(from: 0, to: returned.count, by: 4) {
                var pixelChange: Float = 0
                for channel in pixel..<(pixel + 3) {
                    let current = Float(midPixels[channel])
                    pixelChange = max(pixelChange, abs(current - Float(before[channel])))
                    worstRepeatError = max(worstRepeatError, abs(current - Float(returned[channel])))
                }
                if pixelChange > 0.02 { changed += 1 }
            }
            print("METALFX_VIEWPORT format=rgba16Float scale=0.5 shape=\(returnedPath.rawValue) movedPixels=\(changed) maxRepeatedRGBError=\(worstRepeatError)")
            #expect(changed > 64)
            #expect(worstRepeatError <= 0.01)
            for _ in 0..<8 { #expect(try render() == .spatial) }
            for _ in 0..<3 { path = try render() }
            #expect(path == .temporal)
            settings.worldRotation = simd_quatf(angle: 0.1, axis: SIMD3(0, 1, 0))
            #expect(try render() == .temporal)
            settings.resolutionScale = 0.1
            #expect(try render() == .basic)
        }
    }
    @Test("Bundled Resolution playback through the 75% HDR viewport",
          .enabled(if: ProcessInfo.processInfo.environment["THRESHOLD_VIEWPORT_RESOLUTION_SMOKE"] == "1"))
    func bundledResolutionViewport() throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let model = try #require(AppModel.shared)
        let previousPipelineIndicator = model.isUsingSpecializedPipeline
        defer { model.isUsingSpecializedPipeline = previousPipelineIndicator }
        let clip = try #require(DefaultScenes.all().first { $0.name == "Resolution" })
        let capture = try Capture(device: device, model: model, width: 1920, height: 1080)
        let settings = capture.settings
        let manager = AnimationManager(renderSettings: settings)
        try settings.withPersistenceSuppressed {
            manager.currentScene = clip
            manager.play()
            manager.playbackSpeed = 1
            defer { manager.stop() }
            settings.resolutionScale = 0.75
            // Skip the ease-in and measure consecutive 60 Hz samples of the authored segment.
            manager.update(deltaTime: 3)
            var pathCounts: [String: Int] = [:]
            var times: [Double] = []
            var distinctGeometry = Set<Float>()
            for frameIndex in 0..<108 {
                manager.update(deltaTime: 1.0 / 60)
                let frame = try capture.render(at: capture.start + 3 + Double(frameIndex + 1) / 60)
                #expect(frame.input == SIMD2(1440, 810))
                if frameIndex < 48 { continue }
                pathCounts[frame.path.rawValue, default: 0] += 1
                distinctGeometry.insert(settings.minDistance)
                times.append(frame.gpuMs)
            }
            try #require(times.count == 60 && distinctGeometry.count == 60)
            #expect(pathCounts["Spatial"] == times.count)
            times.sort()
            let average = times.reduce(0, +) / Double(times.count)
            print("METALFX_RESOLUTION device=\(device.name) output=1920x1080 input=1440x810 format=rgba16Float "
                  + "paths=\(pathCounts) varyingGeometrySamples=\(distinctGeometry.count) "
                  + "gpuAvgMs=\(average) gpuP95Ms=\(times[56])")
        }
    }

}
#endif
