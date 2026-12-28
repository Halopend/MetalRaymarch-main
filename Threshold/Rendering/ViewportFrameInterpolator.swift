#if (os(macOS) || os(iOS)) && canImport(MetalFX)
import Dispatch
import Metal
import MetalFX
import Synchronization
import simd

/// Frame interpolation for the Mac/iOS viewport: from two finished frames it
/// generates the one halfway between them, so the display shows twice the
/// frames the raymarch renders.
///
/// It reads the final image (after the upscale and the output filters) at
/// display size, plus the render-size depth and motion vectors the temporal
/// upscaler already produces. The renderer therefore lands each frame in one
/// of this class's two colour targets instead of the drawable, and presents
/// the generated frame and then the real one from those (see
/// `ViewportRenderer.flushPendingPresent`).
///
/// Two engines generate the frame:
/// - `.reprojection` (the default): slides both images halfway along the
///   motion vectors (FrameWarp.h). About 2 ms at 3024x1964 on an M1 Pro.
/// - `.metalFX` (`THRESHOLD_FI_ENGINE=metalfx`): MTLFXFrameInterpolator. It
///   cost 15 ms at that size (5.5 ms at 1920x1080), more than most scenes
///   take to render, so it only paid off below about 30 frames a second. Kept
///   to compare against.
/// Either way `FrameInterpolationGovernor` stands it down where it would not
/// show more frames.
///
/// Building the MetalFX effect blocks its thread (0.5 s measured cold), so it
/// runs on a private queue, latest size wins, as in `ViewportTemporalUpscaler`.
/// Until the requested size is ready `prepare` returns nil and the frame is
/// drawn without interpolation.
///
/// AUDIT — @unchecked Sendable: the Mutex guards what the build queue
/// touches; everything else is render-thread only.
final class ViewportFrameInterpolator: @unchecked Sendable {
    /// What one encoded frame hands to presentation.
    struct Frame {
        /// The frame halfway between the previous one and `color`; nil when
        /// there was no usable previous frame.
        let interpolated: MTLTexture?
        let color: MTLTexture
    }

    private struct Key: Hashable, Sendable {
        let inW: Int, inH: Int, outW: Int, outH: Int
    }

    /// AUDIT — @unchecked: immutable references to Metal objects; the
    /// interpolator's per-encode properties are set by the render thread only.
    private struct Pass: @unchecked Sendable {
        /// Nil with the reprojection engine.
        let interpolator: MTLFXFrameInterpolator?
        /// This frame's and the previous frame's image, swapped every frame.
        let colors: [MTLTexture]
        /// The generated images, swapped too: one may still wait for the
        /// screen while the next is made.
        let outputs: [MTLTexture]
        /// Reprojection only: the nearest surface's motion per 8x8 block.
        var tiles: MTLTexture?
    }

    private struct State: Sendable {
        var ready: (key: Key, pass: Pass)?
        var wanted: Key?
        /// The key the build queue is compiling now; asking for it again
        /// must not queue a second build of the same effect.
        var inFlight: Key?
        var building = false
        var failed: Set<Key> = []
        /// Bumped by `release`; a build started before it is thrown away.
        var epoch = 0
    }

    enum Engine: String, Sendable {
        case reprojection, metalFX

        /// Mirrors FrameWarpParams in FrameWarp.h.
        struct WarpParams {
            /// xy = 1 / motion size, zw = 1 / tile size.
            var texels: SIMD4<Float>
            /// xy = the motion and depth textures' jitter in UV; z, w = the
            /// relative colour difference where the previous image starts to
            /// be dropped, and where it is gone.
            var jitterAndMismatch: SIMD4<Float>
            /// xy = output size, z = how far back from the current frame the
            /// generated one sits, as a share of the frame time.
            var outputSize: SIMD4<Float>

            static let mismatchLow: Float = 0.12
            static let mismatchHigh: Float = 0.35

            init(motion: MTLTexture, tiles: MTLTexture, output: MTLTexture, jitterPixels: SIMD2<Float>, back: Float) {
                let motionSize = SIMD2(Float(max(motion.width, 1)), Float(max(motion.height, 1)))
                texels = SIMD4(1 / motionSize.x, 1 / motionSize.y,
                               1 / Float(max(tiles.width, 1)), 1 / Float(max(tiles.height, 1)))
                // The jittered projection moves the raster by this much
                // (RenderPrecompute.temporalProjection).
                let jitter = jitterPixels / motionSize
                jitterAndMismatch = SIMD4(jitter.x, jitter.y, Self.mismatchLow, Self.mismatchHigh)
                outputSize = SIMD4(Float(output.width), Float(output.height), back, 0)
            }
        }

        /// Mirrors frameWarpTileSize in FrameWarp.h.
        static let tileSize = 8
        static let tileFormat: MTLPixelFormat = .rgba16Float
    }

    private let warpPipeline = PostPassPipeline(fragment: "frameWarpFragment")
    private let tilePipeline = PostPassPipeline(fragment: "frameWarpTileFragment")

    /// Starts compiling the reprojection passes; true once they can draw.
    /// MetalFX compiles its own with the effect.
    func warmUp() -> Bool {
        guard Self.engine == .reprojection else { return true }
        let warp = warpPipeline.pipeline(device: device, format: colorFormat)
        let tile = tilePipeline.pipeline(device: device, format: Engine.tileFormat)
        return warp != nil && tile != nil
    }

    static let engine: Engine =
        ProcessInfo.processInfo.environment["THRESHOLD_FI_ENGINE"]?.lowercased() == "metalfx" ? .metalFX : .reprojection

    static func isSupported(_ device: MTLDevice) -> Bool {
        engine == .reprojection || MTLFXFrameInterpolatorDescriptor.supportsDevice(device)
    }

    private let device: MTLDevice
    private let colorFormat: MTLPixelFormat
    private let depthFormat: MTLPixelFormat
    private let state = Mutex<State>(State())
    private let buildQueue = DispatchQueue(
        label: "com.polinate.threshold.frame-interpolator-build", qos: .userInitiated)

    // Render-thread state.
    private var active: (key: Key, pass: Pass)?
    private var colorIndex = 0
    private var hasHistory = false
    /// The last encode was skipped, so the effect's own history is stale.
    private var effectNeedsReset = true
    /// MetalFX refused the sizes `prepare` was last asked for.
    private(set) var buildFailed = false
    /// `prepare` has asked for a build since the last `release`.
    private var isPreparing = false

    init(device: MTLDevice, colorFormat: MTLPixelFormat, depthFormat: MTLPixelFormat) {
        self.device = device
        self.colorFormat = colorFormat
        self.depthFormat = depthFormat
    }

    /// The display-size target this frame's final image must land in, or nil
    /// while the effect for these sizes is unsupported or still building.
    func prepare(inputWidth: Int, inputHeight: Int, outputWidth: Int, outputHeight: Int) -> MTLTexture? {
        let key = Key(inW: inputWidth, inH: inputHeight, outW: outputWidth, outH: outputHeight)
        if active?.key != key {
            hasHistory = false
            effectNeedsReset = true
            let (found, startBuild, failed): ((key: Key, pass: Pass)?, Bool, Bool) = state.withLock { s in
                if let ready = s.ready, ready.key == key { return (ready, false, false) }
                guard !s.failed.contains(key) else { return (nil, false, true) }
                guard s.inFlight != key else {
                    s.wanted = nil
                    return (nil, false, false)
                }
                s.wanted = key
                guard !s.building else { return (nil, false, false) }
                s.building = true
                return (nil, true, false)
            }
            buildFailed = failed
            isPreparing = true
            if startBuild {
                buildQueue.async { [self] in drainBuilds() }
            }
            active = found
        }
        return active?.pass.colors[colorIndex]
    }

    /// The next frame must not be blended with the last one: it was drawn
    /// another way, or too long ago.
    func invalidate() {
        hasHistory = false
        effectNeedsReset = true
    }

    /// Encodes the in-between frame for the image just landed in `prepare`'s
    /// target. `depth` and `motion` are the temporal upscaler's, at render
    /// size; `reset` marks a cut (the upscaler reset its own history).
    /// `back` is how long before the rendered frame the generated one is
    /// shown, as a share of the time between rendered frames (MetalFX's
    /// effect only knows a half).
    func encode(commandBuffer: MTLCommandBuffer, depth: MTLTexture, motion: MTLTexture,
                jitterPixels: SIMD2<Float>, back: Float, deltaTime: Float,
                fieldOfViewDegrees: Float, nearPlane: Float, farPlane: Float,
                reset: Bool) -> Frame? {
        guard let pass = active?.pass else { return nil }
        let color = pass.colors[colorIndex]
        let output = pass.outputs[colorIndex]
        let previous = pass.colors[1 - colorIndex]
        let interpolates = hasHistory && !reset
        hasHistory = true
        colorIndex = 1 - colorIndex
        guard interpolates else {
            effectNeedsReset = true
            return Frame(interpolated: nil, color: color)
        }

        guard let effect = pass.interpolator else {
            // Reprojection keeps no history of its own: two images suffice.
            guard let tiles = pass.tiles,
                  let warp = warpPipeline.pipeline(device: device, format: colorFormat),
                  let tile = tilePipeline.pipeline(device: device, format: Engine.tileFormat),
                  Self.encodeReprojection(commandBuffer: commandBuffer, tilePipeline: tile, warpPipeline: warp,
                                          current: color, previous: previous, motion: motion, depth: depth,
                                          tiles: tiles, output: output, jitterPixels: jitterPixels, back: back)
            else { return Frame(interpolated: nil, color: color) }
            return Frame(interpolated: output, color: color)
        }

        // The effect may keep its history only when its previous encode saw
        // `previous` as the current image. After a skipped encode it has not,
        // so this one restarts it; what it writes then is not shown.
        let restarts = effectNeedsReset
        effectNeedsReset = false
        effect.shouldResetHistory = restarts
        effect.colorTexture = color
        effect.prevColorTexture = previous
        effect.depthTexture = depth
        effect.motionTexture = motion
        effect.outputTexture = output
        // Motion is stored as a UV delta; scale it to render pixels, as the
        // temporal upscaler does.
        effect.motionVectorScaleX = Float(depth.width)
        effect.motionVectorScaleY = Float(depth.height)
        effect.jitterOffsetX = jitterPixels.x
        effect.jitterOffsetY = jitterPixels.y
        effect.deltaTime = deltaTime
        effect.fieldOfView = fieldOfViewDegrees
        effect.aspectRatio = Float(color.width) / Float(max(color.height, 1))
        effect.nearPlane = nearPlane
        effect.farPlane = farPlane
        effect.encode(commandBuffer: commandBuffer)
        return Frame(interpolated: restarts ? nil : output, color: color)
    }

    /// The two reprojection passes: the per-block nearest motion, then the
    /// frame itself. False when an encoder could not be made.
    static func encodeReprojection(commandBuffer: MTLCommandBuffer,
                                   tilePipeline: MTLRenderPipelineState, warpPipeline: MTLRenderPipelineState,
                                   current: MTLTexture, previous: MTLTexture,
                                   motion: MTLTexture, depth: MTLTexture,
                                   tiles: MTLTexture, output: MTLTexture,
                                   jitterPixels: SIMD2<Float>, back: Float = 0.5) -> Bool {
        func pass(to target: MTLTexture, debugName: String, _ bind: (MTLRenderCommandEncoder) -> Void) -> Bool {
            let descriptor = MTLRenderPassDescriptor()
            descriptor.colorAttachments[0].texture = target
            descriptor.colorAttachments[0].loadAction = .dontCare
            descriptor.colorAttachments[0].storeAction = .store
            guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: descriptor) else { return false }
            encoder.label = debugName
            bind(encoder)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            encoder.endEncoding()
            return true
        }
        guard pass(to: tiles, debugName: "FrameInterpolationTiles", { encoder in
            encoder.setRenderPipelineState(tilePipeline)
            encoder.setFragmentTexture(motion, index: 0)
            encoder.setFragmentTexture(depth, index: 1)
        }) else { return false }
        var params = Engine.WarpParams(motion: motion, tiles: tiles, output: output, jitterPixels: jitterPixels,
                                       back: back)
        return pass(to: output, debugName: "FrameInterpolationReprojection") { encoder in
            encoder.setRenderPipelineState(warpPipeline)
            encoder.setFragmentTexture(current, index: 0)
            encoder.setFragmentTexture(previous, index: 1)
            encoder.setFragmentTexture(motion, index: 2)
            encoder.setFragmentTexture(depth, index: 3)
            encoder.setFragmentTexture(tiles, index: 4)
            encoder.setFragmentBytes(&params, length: MemoryLayout<Engine.WarpParams>.stride, index: 0)
        }
    }

    /// The tile texture for a motion texture of this size.
    static func makeTileTexture(device: MTLDevice, motionWidth: Int, motionHeight: Int) -> MTLTexture? {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: Engine.tileFormat,
            width: max(1, (motionWidth + Engine.tileSize - 1) / Engine.tileSize),
            height: max(1, (motionHeight + Engine.tileSize - 1) / Engine.tileSize), mipmapped: false)
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = .private
        let texture = device.makeTexture(descriptor: descriptor)
        texture?.label = "Frame Interpolation Tiles"
        return texture
    }

    /// Frees the display-size textures. `prepare` makes them again.
    func release() {
        guard holdsTextures || buildFailed else { return }
        active = nil
        hasHistory = false
        effectNeedsReset = true
        buildFailed = false
        isPreparing = false
        state.withLock { s in
            s.ready = nil
            s.wanted = nil
            s.failed = []
            s.epoch += 1
        }
    }

    /// Whether textures exist or are being made.
    var holdsTextures: Bool { active != nil || isPreparing }

    private func drainBuilds() {
        while true {
            let next: (key: Key, epoch: Int)? = state.withLock { s in
                guard let key = s.wanted else {
                    s.building = false
                    s.inFlight = nil
                    return nil
                }
                s.wanted = nil
                s.inFlight = key
                return (key, s.epoch)
            }
            guard let (key, epoch) = next else { return }
            let built = build(key)
            state.withLock { s in
                s.inFlight = nil
                guard s.epoch == epoch else { return }
                if let built {
                    s.ready = (key, built)
                } else {
                    s.failed.insert(key)
                }
            }
        }
    }

    private func build(_ key: Key) -> Pass? {
        func texture(_ usage: MTLTextureUsage, _ label: String) -> MTLTexture? {
            MetalFXTextureSupport.makeTexture(device: device, width: key.outW, height: key.outH,
                                              format: colorFormat, usage: usage,
                                              depthFormat: depthFormat, label: label)
        }
        if Self.engine == .reprojection {
            let usage: MTLTextureUsage = [.renderTarget, .shaderRead]
            guard let first = texture(usage, "Frame Interpolation Color 0"),
                  let second = texture(usage, "Frame Interpolation Color 1"),
                  let output = texture(usage, "Frame Interpolation Output"),
                  let secondOutput = texture(usage, "Frame Interpolation Output"),
                  let tiles = Self.makeTileTexture(device: device, motionWidth: key.inW, motionHeight: key.inH)
            else { return nil }
            return Pass(interpolator: nil, colors: [first, second], outputs: [output, secondOutput], tiles: tiles)
        }

        let descriptor = MTLFXFrameInterpolatorDescriptor()
        descriptor.inputWidth = key.inW
        descriptor.inputHeight = key.inH
        descriptor.outputWidth = key.outW
        descriptor.outputHeight = key.outH
        descriptor.colorTextureFormat = colorFormat
        descriptor.outputTextureFormat = colorFormat
        descriptor.depthTextureFormat = depthFormat
        descriptor.motionTextureFormat = ViewportTemporalUpscaler.motionFormat
        // Linking `descriptor.scaler` to the temporal scaler was tried and
        // measured no cheaper here (15.2 ms against 14.8 ms unlinked).
        guard let made = descriptor.makeFrameInterpolator(device: device) else {
            print("❌ MetalFX makeFrameInterpolator failed: input=\(key.inW)x\(key.inH) output=\(key.outW)x\(key.outH)")
            return nil
        }
        // Raymarch depth is standard 0 (near) … 1 (far).
        made.isDepthReversed = false

        let colorUsage = made.colorTextureUsage.union([.renderTarget, .shaderRead])
        guard let first = texture(colorUsage, "Frame Interpolation Color 0"),
              let second = texture(colorUsage, "Frame Interpolation Color 1"),
              let output = texture(made.outputTextureUsage.union(.shaderRead), "Frame Interpolation Output"),
              let secondOutput = texture(made.outputTextureUsage.union(.shaderRead), "Frame Interpolation Output")
        else { return nil }
        return Pass(interpolator: made, colors: [first, second], outputs: [output, secondOutput])
    }
}
#endif
