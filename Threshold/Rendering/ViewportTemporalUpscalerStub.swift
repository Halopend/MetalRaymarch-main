#if os(iOS) && !canImport(MetalFX)
import Metal
import simd

/// Temporal-upscaler stub for iPad Simulator SDKs that do not ship
/// MetalFX. Keeping the same surface as the device implementation lets the
/// shared renderer compile; `prepare` returns `false`, so it always takes the
/// basic-upscale path.
final class ViewportTemporalUpscaler: @unchecked Sendable {
    typealias Size = ViewportPixelSize

    static let minimumInputShortEdge = ViewportTextureSupport.minimumInputShortEdge
    static let motionFormat: MTLPixelFormat = .rg16Float
    static let maxScaleFactor = 3.0

    private(set) var inputSize = Size(width: 0, height: 0)
    private(set) var outputSize = Size(width: 0, height: 0)
    private(set) var colorTexture: MTLTexture?
    private(set) var depthTexture: MTLTexture?
    private(set) var motionTexture: MTLTexture?
    private(set) var outputTexture: MTLTexture?

    init(device: MTLDevice, colorFormat: MTLPixelFormat, depthFormat: MTLPixelFormat,
         maxInputScale: Float) {}

    func prepare(inputWidth: Int, inputHeight: Int, outputWidth: Int, outputHeight: Int) -> Bool {
        false
    }

    func requestReset() {}

    func encode(commandBuffer: MTLCommandBuffer,
                jitterPixels: SIMD2<Float>,
                forceReset: Bool) {}
}
#endif
