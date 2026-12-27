#if os(visionOS)
@preconcurrency import CompositorServices
import CoreGraphics
import CoreText
import Metal
import QuartzCore
import simd

/// A line of text that floats in front of the wearer, whether or not the app's window is open.
struct FloatingLine {
    fileprivate var texture: MTLTexture?
    /// Where it hangs in the room. It follows the head softly, so it does not shake with it.
    private var centre: SIMD3<Float>?, last = 0.0

    /// The card a little over a metre ahead and `above` metres up, facing the wearer and level.
    fileprivate mutating func card(head: simd_float4x4, above: Float, halfHeight: Float, now: Double) -> SpatialRadialGPUInstance? {
        guard let texture, halfHeight > 1e-4 else { return nil }
        func column(_ k: Int) -> SIMD3<Float> { SIMD3(head[k].x, head[k].y, head[k].z) }
        let eye = column(3), wanted = eye - 1.2 * column(2) + above * column(1)
        let passed = Float(min(max(now - last, 0), 0.1)); last = now
        let centre = self.centre.map { $0 + (wanted - $0) * (1 - exp(-6 * passed)) } ?? wanted
        self.centre = centre
        let toHead = simd_normalize(eye - centre), across = simd_cross(SIMD3<Float>(0, 1, 0), toHead)
        let right = simd_length(across) > 1e-3 ? simd_normalize(across) : simd_normalize(column(0)), up = simd_cross(toHead, right)
        return SpatialRadialGPUInstance(
            centerAndKind: SIMD4(centre, SpatialRadialPrimitiveKind.card.rawValue),
            rightAndHalfWidth: SIMD4(right, halfHeight * Float(texture.width) / Float(texture.height)), upAndHalfHeight: SIMD4(up, halfHeight),
            fillColor: SIMD4(0.01, 0.025, 0.04, 0.85), strokeColor: .zero, labelUVRect: SIMD4(0, 0, 1, 1))
    }
}

/// Says for a few seconds which engine draws, each time that changes.
struct EngineBanner {
    static let shownFor = 3.5, growsFor = 0.2
    fileprivate var text = "", line = FloatingLine()
    /// Counted from the first frame that can show it, which at launch is not at once.
    fileprivate var since: Double?

    mutating func show(_ text: String) {
        self.text = text; since = nil; line.texture = nil
    }

    /// 0 to 1: it grows in and shrinks away.
    static func size(at age: Double) -> Float {
        let t = min(age / growsFor, (shownFor - age) / growsFor, 1)
        return t <= 0 ? 0 : Float(t * t * (3 - 2 * t))
    }
}

/// The frame rate and the GPU's time for a frame, in front of the wearer for as long as it is switched on.
struct FrameRateReadout {
    static let refreshesEvery = 0.5
    fileprivate var line = FloatingLine(), written = 0.0

    static func text(fps: Double, gpuMs: Double) -> String {
        let rate = Int(fps.rounded())
        return gpuMs > 0 ? String(localized: "\(rate) FPS · GPU \(gpuMs.formatted(.number.precision(.fractionLength(1)))) ms") : String(localized: "\(rate) FPS")
    }
}

extension Renderer {
    /// Last over the scene and the menu. Costs nothing while there is no banner.
    func encodeEngineBanner(commandBuffer: MTLCommandBuffer, drawable: LayerRenderer.Drawable) {
        guard !engineTrial.banner.text.isEmpty else { return }
        let now = CACurrentMediaTime(), age = engineTrial.banner.since.map { now - $0 } ?? 0
        guard age < EngineBanner.shownFor else { engineTrial.banner = EngineBanner(); return }
        guard hasValidDevicePose, let head = drawable.deviceAnchor?.originFromAnchorTransform, ensureSpatialRadialResources() else { return }
        if engineTrial.banner.line.texture == nil {
            guard let made = makeFloatingLineTexture(engineTrial.banner.text) else { engineTrial.banner = EngineBanner(); return }
            engineTrial.banner.line.texture = made
        }
        if engineTrial.banner.since == nil { engineTrial.banner.since = now }
        // 6 cm high, and over the frame rate when that shows.
        let card = engineTrial.banner.line.card(head: head, above: FrameRateReadoutSwitch.isEnabled ? 0.37 : 0.28, halfHeight: 0.03 * EngineBanner.size(at: age), now: now)
        encodeFloatingLine(card, texture: engineTrial.banner.line.texture, commandBuffer: commandBuffer, drawable: drawable)
    }

    /// High enough to clear the app's window and its tabs where they open. Costs nothing while it is off, and stays out of benchmark captures.
    func encodeFrameRateReadout(commandBuffer: MTLCommandBuffer, drawable: LayerRenderer.Drawable) {
        guard FrameRateReadoutSwitch.isEnabled, !BenchmarkManager.shared.isCapturing else {
            if frameRateReadout.line.texture != nil { frameRateReadout = FrameRateReadout() }
            return
        }
        guard hasValidDevicePose, let head = drawable.deviceAnchor?.originFromAnchorTransform, ensureSpatialRadialResources() else { return }
        let now = CACurrentMediaTime()
        if now - frameRateReadout.written >= FrameRateReadout.refreshesEvery {
            frameRateReadout.written = now
            frameRateReadout.line.texture = makeFloatingLineTexture(FrameRateReadout.text(fps: smoothedFPS, gpuMs: engineTrial.gpuMs))
        }
        let card = frameRateReadout.line.card(head: head, above: 0.3, halfHeight: 0.022, now: now)
        encodeFloatingLine(card, texture: frameRateReadout.line.texture, commandBuffer: commandBuffer, drawable: drawable)
    }

    private func encodeFloatingLine(_ card: SpatialRadialGPUInstance?, texture: MTLTexture?, commandBuffer: MTLCommandBuffer, drawable: LayerRenderer.Drawable) {
        guard var card, let texture, let pipeline = spatialRadialPipeline, let depthState = spatialRadialDepthState,
              let buffer = device.makeBuffer(bytes: &card, length: MemoryLayout<SpatialRadialGPUInstance>.stride, options: .storageModeShared) else { return }
        encodeSpatialCards(commandBuffer: commandBuffer, drawable: drawable, pipeline: pipeline, depthState: depthState,
                           instanceBuffer: buffer, instanceBufferOffset: 0, instanceCount: 1, atlas: texture, preserveSceneDepth: true)
    }

    private func makeFloatingLineTexture(_ text: String) -> MTLTexture? {
        let font = CTFontCreateUIFontForLanguage(.emphasizedSystem, 52, nil) ?? CTFontCreateWithName("SF Pro Display" as CFString, 52, nil)
        let attributes = [kCTFontAttributeName: font, kCTForegroundColorAttributeName: CGColor(gray: 1, alpha: 1)] as CFDictionary
        guard let string = CFAttributedStringCreate(nil, text as CFString, attributes) else { return nil }
        let line = CTLineCreateWithAttributedString(string)
        var ascent: CGFloat = 0, descent: CGFloat = 0
        let length = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, nil))
        let height = 128, width = Int(length.rounded(.up)) + 128
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.textPosition = CGPoint(x: 64, y: (CGFloat(height) - ascent + descent) / 2)
        CTLineDraw(line, context)
        let about = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm_srgb, width: width, height: height, mipmapped: false)
        about.storageMode = .shared; about.usage = .shaderRead
        guard let pixels = context.data, let texture = device.makeTexture(descriptor: about) else { return nil }
        texture.label = "Floating Line"
        texture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: pixels, bytesPerRow: width * 4)
        return texture
    }
}
#endif
