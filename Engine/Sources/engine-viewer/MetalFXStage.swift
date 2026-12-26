import Foundation
import Metal
import MetalFX
import VerifiedEngine
import simd

/// Apple's MetalFX on the engine's pictures, to try it: draws fewer pixels and lets the temporal scaler fill in the rest from
/// earlier frames, and makes a frame between each two. It only reads what the engine leaves behind, a picture and how far
/// each pixel is. Not on Vision Pro, which has neither effect.
@available(macOS 26.0, *)
final class MetalFXStage {
    /// GPU milliseconds.
    struct Times { var scene = 0.0, scaling = 0.0, between = 0.0 }
    /// What to show, oldest first: the frame in between, if there is one, then the one drawn.
    struct Shown { var frames: [MTLTexture], times: Times }
    enum Problem: Error, LocalizedError { case unsupported; var errorDescription: String? { "This Mac's GPU does not have MetalFX's temporal effects." } }

    private struct Shape: Equatable { var width: Int, height: Int, outWidth: Int, outHeight: Int }
    private struct Seen { var eye: SIMD4<Float>, right: SIMD4<Float>, up: SIMD4<Float>, forward: SIMD4<Float> }
    private struct Numbers { var now: Seen, before: Seen, corner: SIMD2<Float>, pixel: SIMD2<Float>, size: SIMD2<UInt32>, far: Float, near: Float }

    private let device: MTLDevice, queue: MTLCommandQueue, gather: MTLComputePipelineState
    private var shape: Shape?, scaler: (any MTLFXTemporalScaler)?, between: (any MTLFXFrameInterpolator)?
    private var color: MTLTexture!, depth: MTLTexture!, motion: MTLTexture!, outputs: [MTLTexture] = [], middle: MTLTexture!
    private var turn = 0, last: Seen?, interpolated = false
    private static let near: Float = 0.01

    init(device: MTLDevice) throws {
        self.device = device; queue = device.makeCommandQueue()!
        gather = try device.makeComputePipelineState(function: device.makeLibrary(source: Self.source, options: nil).makeFunction(name: "gather")!)
    }

    private func fit(_ wanted: Shape) throws {
        guard wanted != shape else { return }
        shape = nil; last = nil; between = nil; interpolated = false
        let about = MTLFXTemporalScalerDescriptor()
        about.inputWidth = wanted.width; about.inputHeight = wanted.height; about.outputWidth = wanted.outWidth; about.outputHeight = wanted.outHeight
        about.colorTextureFormat = .bgra8Unorm; about.outputTextureFormat = .bgra8Unorm; about.depthTextureFormat = .r32Float; about.motionTextureFormat = .rg16Float
        guard MTLFXTemporalScalerDescriptor.supportsDevice(device), let made = about.makeTemporalScaler(device: device) else { throw Problem.unsupported }
        made.isDepthReversed = true; scaler = made
        color = texture(wanted.width, wanted.height, .bgra8Unorm, made.colorTextureUsage); depth = texture(wanted.width, wanted.height, .r32Float, made.depthTextureUsage)
        motion = texture(wanted.width, wanted.height, .rg16Float, made.motionTextureUsage)
        outputs = (0..<2).map { _ in texture(wanted.outWidth, wanted.outHeight, .bgra8Unorm, made.outputTextureUsage) }
        shape = wanted
    }
    private func texture(_ width: Int, _ height: Int, _ format: MTLPixelFormat, _ usage: MTLTextureUsage) -> MTLTexture {
        let about = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height, mipmapped: false)
        about.usage = usage.union([.shaderRead, .shaderWrite, .renderTarget]); about.storageMode = .private; return device.makeTexture(descriptor: about)!
    }
    /// Only made when asked for: it is slow to make.
    private func makeBetween(_ shape: Shape) throws -> any MTLFXFrameInterpolator {
        if let between { return between }
        let about = MTLFXFrameInterpolatorDescriptor()
        about.inputWidth = shape.width; about.inputHeight = shape.height; about.outputWidth = shape.outWidth; about.outputHeight = shape.outHeight
        about.colorTextureFormat = .bgra8Unorm; about.outputTextureFormat = .bgra8Unorm; about.depthTextureFormat = .r32Float; about.motionTextureFormat = .rg16Float
        guard MTLFXFrameInterpolatorDescriptor.supportsDevice(device), let made = about.makeFrameInterpolator(device: device) else { throw Problem.unsupported }
        made.isDepthReversed = true; middle = texture(shape.outWidth, shape.outHeight, .bgra8Unorm, made.outputTextureUsage); between = made; return made
    }

    /// Draws the scene at `share` of the size on each side, and brings it to full size.
    /// - Parameter seconds: since the last frame that was drawn.
    func draw(_ scene: Scene, camera: Camera, with renderer: Renderer, width: Int, height: Int, share: Double, options: Renderer.Options, interpolates: Bool, seconds: Double) throws -> Shown {
        let shape = Shape(width: max(Int((Double(width) * share).rounded()), 16), height: max(Int((Double(height) * share).rounded()), 16), outWidth: width, outHeight: height)
        try fit(shape)
        // Each frame looks through another part of every pixel. The smaller the drawn picture, the more parts there are to see.
        let parts = max(Int((8 / (share * share)).rounded(.up)), 8); turn = turn % parts + 1
        func part(_ base: Int) -> Float { var i = turn, f: Float = 1, r: Float = 0; while i > 0 { f /= Float(base); r += f * Float(i % base); i /= base }; return r - 0.5 }
        let jitter = SIMD2(part(2), part(3)), view = EyeView(camera, width: shape.width, height: shape.height).shifted(by: jitter)
        var options = options; options.smoothsFrames = false
        var times = Times(); times.scene = try renderer.render(scene, views: [view], options: options).total

        let now = Seen(eye: SIMD4(view.eye, 0), right: SIMD4(view.right, 0), up: SIMD4(view.up, 0), forward: SIMD4(view.forward, 0)), isFirst = last == nil
        var numbers = Numbers(now: now, before: last ?? now, corner: SIMD2(view.columns[0], view.rows[0]), pixel: SIMD2(view.columns[1] - view.columns[0], view.rows[1] - view.rows[0]),
                              size: SIMD2(UInt32(shape.width), UInt32(shape.height)), far: camera.far, near: Self.near)
        last = now; outputs.swapAt(0, 1)
        times.scaling = run { command in
            let encoder = command.makeComputeCommandEncoder()!; encoder.setComputePipelineState(gather)
            encoder.setBytes(&numbers, length: MemoryLayout<Numbers>.stride, index: 0); encoder.setBuffer(renderer.picture, offset: 0, index: 1); encoder.setBuffer(renderer.records, offset: 0, index: 2)
            encoder.setTextures([color, depth, motion], range: 0..<3)
            encoder.dispatchThreads(MTLSize(width: shape.width, height: shape.height, depth: 1), threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1)); encoder.endEncoding()
            // MetalFX wants how far the picture moved, which is the other way from where the rays look.
            let s = scaler!; s.reset = isFirst
            s.colorTexture = color; s.depthTexture = depth; s.motionTexture = motion; s.outputTexture = outputs[0]
            s.inputContentWidth = shape.width; s.inputContentHeight = shape.height; s.jitterOffsetX = -jitter.x; s.jitterOffsetY = -jitter.y; s.motionVectorScaleX = 1; s.motionVectorScaleY = 1
            s.encode(commandBuffer: command)
        }
        guard interpolates, !isFirst else { interpolated = false; return Shown(frames: [outputs[0]], times: times) }
        let b = try makeBetween(shape), restarts = !interpolated; interpolated = true
        times.between = run { command in
            b.shouldResetHistory = restarts; b.colorTexture = outputs[0]; b.prevColorTexture = outputs[1]; b.depthTexture = depth; b.motionTexture = motion; b.outputTexture = middle
            b.motionVectorScaleX = 1; b.motionVectorScaleY = 1; b.jitterOffsetX = -jitter.x; b.jitterOffsetY = -jitter.y; b.deltaTime = Float(seconds)
            b.fieldOfView = camera.fieldOfView * 180 / .pi; b.aspectRatio = Float(width) / Float(height); b.nearPlane = Self.near; b.farPlane = camera.far
            b.encode(commandBuffer: command)
        }
        return Shown(frames: restarts ? [outputs[0]] : [middle, outputs[0]], times: times)
    }

    /// Copies a finished frame to the screen's texture.
    func show(_ frame: MTLTexture, on texture: MTLTexture, present: (MTLCommandBuffer) -> Void) {
        let command = queue.makeCommandBuffer()!, encoder = command.makeBlitCommandEncoder()!
        encoder.copy(from: frame, to: texture); encoder.endEncoding(); present(command); command.commit()
    }
    private func run(_ body: (MTLCommandBuffer) -> Void) -> Double {
        let command = queue.makeCommandBuffer()!; body(command); command.commit(); command.waitUntilCompleted()
        return (command.gpuEndTime - command.gpuStartTime) * 1000
    }

    /// Colour as it is, depth with 1 at the nearest and 0 for the sky, and from each pixel to where it was, in pixels.
    private static let source = """
    #include <metal_stdlib>
    using namespace metal;
    struct Seen { float4 eye, right, up, forward; };
    struct Numbers { Seen now, before; float2 corner, pixel; uint2 size; float far, near; };
    struct Record { float t; uint normal, owner; float light; };
    kernel void gather(constant Numbers& n [[buffer(0)]], device const uchar4* picture [[buffer(1)]], device const Record* records [[buffer(2)]],
                       texture2d<float, access::write> color [[texture(0)]], texture2d<float, access::write> depth [[texture(1)]], texture2d<float, access::write> motion [[texture(2)]], uint2 id [[thread_position_in_grid]]) {
        const uint i = id.y * n.size.x + id.x; const Record r = records[i]; const bool sky = r.owner == 0xffffffff;
        color.write(float4(picture[i]) / 255.0f, id);
        const float2 at = n.corner + (float2(id) + 0.5f) * n.pixel;
        const float3 ray = n.now.forward.xyz + at.x * n.now.right.xyz + at.y * n.now.up.xyz; const float ahead = (sky ? n.far : min(r.t, n.far)) / length(ray);
        depth.write(float4(sky ? 0.0f : saturate(n.near / ahead)), id);
        const float3 v = n.now.eye.xyz + ahead * ray - n.before.eye.xyz; const float was = dot(v, n.before.forward.xyz);
        const float2 moved = was > 0 ? (float2(dot(v, n.before.right.xyz), dot(v, n.before.up.xyz)) / was - at) / n.pixel : float2(0);
        motion.write(float4(moved, 0, 0), id);
    }
    """
}
