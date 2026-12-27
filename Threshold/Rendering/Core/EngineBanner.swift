#if os(visionOS)
@preconcurrency import CompositorServices
import CoreGraphics
import CoreText
import Metal
import QuartzCore
import simd

/// A line of text that floats in front of the wearer for a few seconds and then goes, whether or not the app's window
/// is open. It says which engine draws, each time that changes.
struct EngineBanner {
    static let shownFor = 3.5, growsFor = 0.2
    fileprivate var text = "", last = 0.0
    /// Counted from the first frame that can show it, which at launch is not at once.
    fileprivate var since: Double?
    fileprivate var texture: MTLTexture?, halfSize = SIMD2<Float>()
    /// Where it hangs in the room. It follows the head softly, so it does not shake with it.
    fileprivate var centre: SIMD3<Float>?

    mutating func show(_ text: String) {
        self.text = text; since = nil; texture = nil
    }

    /// 0 to 1: it grows in and shrinks away.
    static func size(at age: Double) -> Float {
        let t = min(age / growsFor, (shownFor - age) / growsFor, 1)
        return t <= 0 ? 0 : Float(t * t * (3 - 2 * t))
    }
}

extension Renderer {
    /// Last over the scene and the menu. Costs nothing while there is no banner.
    func encodeEngineBanner(commandBuffer: MTLCommandBuffer, drawable: LayerRenderer.Drawable) {
        guard !engineTrial.banner.text.isEmpty else { return }
        let now = CACurrentMediaTime(), age = engineTrial.banner.since.map { now - $0 } ?? 0
        guard age < EngineBanner.shownFor else { engineTrial.banner = EngineBanner(); return }
        guard hasValidDevicePose, let head = drawable.deviceAnchor?.originFromAnchorTransform, ensureSpatialRadialResources(),
              let pipeline = spatialRadialPipeline, let depthState = spatialRadialDepthState else { return }
        if engineTrial.banner.texture == nil {
            guard let made = makeEngineBannerTexture(engineTrial.banner.text) else { engineTrial.banner = EngineBanner(); return }
            // 6 cm high, a little over a metre away.
            engineTrial.banner.texture = made
            engineTrial.banner.halfSize = SIMD2(Float(made.width) / Float(made.height), 1) * 0.03
        }
        guard let texture = engineTrial.banner.texture else { return }
        if engineTrial.banner.since == nil { engineTrial.banner.since = now }
        func column(_ k: Int) -> SIMD3<Float> { SIMD3(head[k].x, head[k].y, head[k].z) }
        let eye = column(3), wanted = eye - 1.2 * column(2) + 0.28 * column(1)
        let passed = Float(min(max(now - engineTrial.banner.last, 0), 0.1)); engineTrial.banner.last = now
        let centre = engineTrial.banner.centre.map { $0 + (wanted - $0) * (1 - exp(-6 * passed)) } ?? wanted
        engineTrial.banner.centre = centre
        // Faces the wearer, and stays level.
        let toHead = simd_normalize(eye - centre), across = simd_cross(SIMD3<Float>(0, 1, 0), toHead)
        let right = simd_length(across) > 1e-3 ? simd_normalize(across) : simd_normalize(column(0)), up = simd_cross(toHead, right)
        let half = engineTrial.banner.halfSize * EngineBanner.size(at: age)
        guard half.y > 1e-4 else { return }
        var card = SpatialRadialGPUInstance(
            centerAndKind: SIMD4(centre, SpatialRadialPrimitiveKind.card.rawValue), rightAndHalfWidth: SIMD4(right, half.x), upAndHalfHeight: SIMD4(up, half.y),
            fillColor: SIMD4(0.01, 0.025, 0.04, 0.85), strokeColor: .zero, labelUVRect: SIMD4(0, 0, 1, 1))
        guard let buffer = device.makeBuffer(bytes: &card, length: MemoryLayout<SpatialRadialGPUInstance>.stride, options: .storageModeShared) else { return }
        encodeSpatialCards(commandBuffer: commandBuffer, drawable: drawable, pipeline: pipeline, depthState: depthState,
                           instanceBuffer: buffer, instanceBufferOffset: 0, instanceCount: 1, atlas: texture, preserveSceneDepth: true)
    }

    private func makeEngineBannerTexture(_ text: String) -> MTLTexture? {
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
        texture.label = "Engine Banner"
        texture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: pixels, bytesPerRow: width * 4)
        return texture
    }
}
#endif
