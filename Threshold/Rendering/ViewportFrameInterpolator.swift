#if (os(macOS) || os(iOS)) && canImport(MetalFX)
import Dispatch
import Metal
import MetalFX
import Synchronization
import simd

/// MetalFX frame interpolation for the Mac/iOS viewport: from two finished
/// frames it generates the one halfway between them, so the display shows
/// twice the frames the raymarch renders.
///
/// It reads the final image (after the upscale and the output filters) at
/// display size, plus the render-size depth and motion vectors the temporal
/// upscaler already produces. The renderer therefore lands each frame in one
/// of this class's two colour targets instead of the drawable, and presents
/// the generated frame and then the real one from those (see
/// `ViewportRenderer.flushPendingPresent`).
///
/// Cost is per display pixel, not per rendered pixel: about 15 ms for a
/// 3024x1964 output on an M1 Pro, 5.5 ms at 1920x1080 (Dec 2026).
///
/// Building the effect blocks its thread (0.5 s measured cold), so it runs on
/// a private queue, latest size wins, as in `ViewportTemporalUpscaler`. Until
/// the requested size is ready `prepare` returns nil and the frame is drawn
/// without interpolation.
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
        let interpolator: MTLFXFrameInterpolator
        /// This frame's and the previous frame's image, swapped every frame.
        let colors: [MTLTexture]
        let output: MTLTexture
    }

    private struct State: Sendable {
        var ready: (key: Key, pass: Pass)?
        var wanted: Key?
        var building = false
        var failed: Set<Key> = []
    }

    static func isSupported(_ device: MTLDevice) -> Bool {
        MTLFXFrameInterpolatorDescriptor.supportsDevice(device)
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
            let (found, startBuild): ((key: Key, pass: Pass)?, Bool) = state.withLock { s in
                if let ready = s.ready, ready.key == key { return (ready, false) }
                guard !s.failed.contains(key) else { return (nil, false) }
                s.wanted = key
                guard !s.building else { return (nil, false) }
                s.building = true
                return (nil, true)
            }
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
    }

    /// Encodes the in-between frame for the image just landed in `prepare`'s
    /// target. `depth` and `motion` are the temporal upscaler's, at render
    /// size; `reset` marks a cut (the upscaler reset its own history).
    func encode(commandBuffer: MTLCommandBuffer, depth: MTLTexture, motion: MTLTexture,
                jitterPixels: SIMD2<Float>, deltaTime: Float,
                fieldOfViewDegrees: Float, nearPlane: Float, farPlane: Float,
                reset: Bool) -> Frame? {
        guard let pass = active?.pass else { return nil }
        let color = pass.colors[colorIndex]
        let previous = pass.colors[1 - colorIndex]
        let interpolates = hasHistory && !reset
        hasHistory = true
        colorIndex = 1 - colorIndex
        guard interpolates else { return Frame(interpolated: nil, color: color) }

        let effect = pass.interpolator
        effect.shouldResetHistory = false
        effect.colorTexture = color
        effect.prevColorTexture = previous
        effect.depthTexture = depth
        effect.motionTexture = motion
        effect.outputTexture = pass.output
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
        return Frame(interpolated: pass.output, color: color)
    }

    private func drainBuilds() {
        while true {
            let next: Key? = state.withLock { s in
                guard let key = s.wanted else {
                    s.building = false
                    return nil
                }
                s.wanted = nil
                return key
            }
            guard let key = next else { return }
            let built = build(key)
            state.withLock { s in
                if let built {
                    s.ready = (key, built)
                } else {
                    s.failed.insert(key)
                }
            }
        }
    }

    private func build(_ key: Key) -> Pass? {
        let descriptor = MTLFXFrameInterpolatorDescriptor()
        descriptor.inputWidth = key.inW
        descriptor.inputHeight = key.inH
        descriptor.outputWidth = key.outW
        descriptor.outputHeight = key.outH
        descriptor.colorTextureFormat = colorFormat
        descriptor.outputTextureFormat = colorFormat
        descriptor.depthTextureFormat = depthFormat
        descriptor.motionTextureFormat = ViewportTemporalUpscaler.motionFormat
        guard let made = descriptor.makeFrameInterpolator(device: device) else {
            print("❌ MetalFX makeFrameInterpolator failed: input=\(key.inW)x\(key.inH) output=\(key.outW)x\(key.outH)")
            return nil
        }
        // Raymarch depth is standard 0 (near) … 1 (far).
        made.isDepthReversed = false

        func texture(_ usage: MTLTextureUsage, _ label: String) -> MTLTexture? {
            MetalFXTextureSupport.makeTexture(device: device, width: key.outW, height: key.outH,
                                              format: colorFormat, usage: usage,
                                              depthFormat: depthFormat, label: label)
        }
        let colorUsage = made.colorTextureUsage.union([.renderTarget, .shaderRead])
        guard let first = texture(colorUsage, "Frame Interpolation Color 0"),
              let second = texture(colorUsage, "Frame Interpolation Color 1"),
              let output = texture(made.outputTextureUsage.union(.shaderRead), "Frame Interpolation Output")
        else { return nil }
        return Pass(interpolator: made, colors: [first, second], output: output)
    }
}
#endif
