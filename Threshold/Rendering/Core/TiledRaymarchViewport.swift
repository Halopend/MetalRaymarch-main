//
//  TiledRaymarchViewport.swift
//  Threshold
//
//  Draws scene-function formulas (formula shader contract 3) in the Mac/iPad
//  viewport. `TiledRaymarchSession` prepares the GPU resources off the render
//  thread; `TiledRaymarchViewportPass` encodes a frame on it: the tiled
//  compute raymarch into an 8-bit texture, then one triangle that copies that
//  texture to the drawable.
//
//  The visionOS compositor has no tiled path yet (it needs per-eye asymmetric
//  projections and a depth output this engine does not produce), so scene
//  functions are rejected there before they reach a renderer.
//

#if os(macOS) || os(iOS)
import Foundation
@preconcurrency import Metal
import QuartzCore
import os
import simd

/// Compiled resources for scene-function formulas, shared between the
/// activation handlers (any task) and the render thread.
final class TiledRaymarchSession: @unchecked Sendable {
    struct Ready {
        let compute: MTLComputePipelineState
        let present: MTLRenderPipelineState
    }

    private static let maximumReadyCount = 8
    private static let retryInterval: TimeInterval = 2
    private static let logger = Logger(subsystem: "com.puppypower.Threshold", category: "TiledRaymarch")

    private struct State {
        var present: MTLRenderPipelineState?
        /// Keyed by `EmbeddedFormula.sourceHash`, least recently prepared first.
        var ready: [String: Ready] = [:]
        var order: [String] = []
        var recovering: Set<String> = []
        var retryAfter: [String: TimeInterval] = [:]
    }

    private let device: MTLDevice
    private let colorPixelFormat: MTLPixelFormat
    private let compiler: TiledRaymarchCompiler?
    private let lock = NSLock()
    private var state = State()

    /// `colorPixelFormat` is the drawable's format.
    init(device: MTLDevice, colorPixelFormat: MTLPixelFormat) {
        self.device = device
        self.colorPixelFormat = colorPixelFormat
        self.compiler = try? TiledRaymarchCompiler(device: device)
    }

    /// Compiles everything a frame of `formula` needs. Throws the Metal compile
    /// log (`TiledRaymarchError.compileFailed`) when the user's source is wrong.
    func prepare(_ formula: EmbeddedFormula) async throws {
        guard let function = formula.raymarchFunction else { throw TiledRaymarchError.notASceneFunction }
        guard let compiler else { throw TiledRaymarchError.markerMissing }
        let compute: MTLComputePipelineState
        let present: MTLRenderPipelineState
        do {
            compute = try await compiler.pipeline(for: function)
            present = try await presentPipeline()
        } catch {
            // Also in the Xcode console: a failed activation otherwise only
            // shows as the previous scene staying on screen.
            print("❌ [Tiled] '\(formula.name)' failed to prepare: \(error.localizedDescription)")
            throw error
        }
        print("✅ [Tiled] prepared '\(formula.name)' [\(formula.shortHash)]")
        let key = formula.sourceHash
        lock.withLock {
            state.ready[key] = Ready(compute: compute, present: present)
            state.order.removeAll { $0 == key }
            state.order.append(key)
            while state.order.count > Self.maximumReadyCount {
                state.ready.removeValue(forKey: state.order.removeFirst())
            }
            state.retryAfter[key] = nil
        }
    }

    /// Resources for a formula that has been prepared; nil until then. Called
    /// every frame from the render thread.
    func ready(for formula: EmbeddedFormula) -> Ready? {
        let key = formula.sourceHash
        return lock.withLock { state.ready[key] }
    }

    /// A frame asked for a formula that is not prepared: the renderer was
    /// recreated, or the cache was cleared. Prepares it in the background, at
    /// most one attempt at a time and one every `retryInterval` after a failure.
    func recover(_ formula: EmbeddedFormula) {
        let key = formula.sourceHash
        let now = CACurrentMediaTime()
        let shouldStart = lock.withLock { () -> Bool in
            guard !state.recovering.contains(key), now >= (state.retryAfter[key] ?? 0) else { return false }
            state.recovering.insert(key)
            return true
        }
        guard shouldStart else { return }
        Task { [self] in
            let failure: Error?
            do {
                try await prepare(formula)
                failure = nil
            } catch {
                failure = error
            }
            lock.withLock {
                state.recovering.remove(key)
                if failure != nil { state.retryAfter[key] = CACurrentMediaTime() + Self.retryInterval }
            }
            if let failure {
                Self.logger.error("Scene function '\(formula.name, privacy: .public)' failed to prepare: \(failure.localizedDescription, privacy: .public)")
            }
        }
    }

    /// Drops every prepared formula and compiled pipeline (debug Force Recompile).
    func evictAll() {
        lock.withLock {
            state.ready.removeAll()
            state.order.removeAll()
            state.retryAfter.removeAll()
        }
        compiler?.removeCachedPipelines()
    }

    // MARK: - Present pipeline

    private func presentPipeline() async throws -> MTLRenderPipelineState {
        if let existing = lock.withLock({ state.present }) { return existing }
        let device = self.device
        let format = colorPixelFormat
        let built: MTLRenderPipelineState = try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    continuation.resume(returning: try TiledRaymarchSession.buildPresentPipeline(device: device, format: format))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
        return lock.withLock {
            // Two first activations can both build; keep one.
            if let existing = state.present { return existing }
            state.present = built
            return built
        }
    }

    private static func buildPresentPipeline(device: MTLDevice, format: MTLPixelFormat) throws -> MTLRenderPipelineState {
        let library = try device.makeLibrary(source: presentSource, options: MTLCompileOptions())
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.label = "Tiled raymarch present"
        descriptor.vertexFunction = library.makeFunction(name: "rm_present_vertex")
        descriptor.fragmentFunction = library.makeFunction(name: "rm_present_fragment")
        descriptor.colorAttachments[0].pixelFormat = format
        return try device.makeRenderPipelineState(descriptor: descriptor)
    }

    /// One triangle covering the target. The kernel writes display-referred
    /// colour; `decodeSRGB` converts it for targets that expect linear values.
    private static let presentSource = """
    #include <metal_stdlib>
    using namespace metal;

    struct RMPresentVertex {
        float4 position [[position]];
        float2 uv;
    };

    vertex RMPresentVertex rm_present_vertex(uint vertexID [[vertex_id]]) {
        const float2 corner = float2(float((vertexID << 1) & 2), float(vertexID & 2));
        RMPresentVertex out;
        out.position = float4(corner * 2.0 - 1.0, 0.0, 1.0);
        out.uv = float2(corner.x, 1.0 - corner.y);
        return out;
    }

    fragment float4 rm_present_fragment(RMPresentVertex in [[stage_in]],
                                        texture2d<float> source [[texture(0)]],
                                        constant float& decodeSRGB [[buffer(0)]]) {
        constexpr sampler linearSampler(filter::linear, address::clamp_to_edge);
        float4 colour = source.sample(linearSampler, in.uv);
        if (decodeSRGB > 0.5) {
            const float3 c = saturate(colour.rgb);
            const float3 low = c / 12.92;
            const float3 high = pow((c + 0.055) / 1.055, float3(2.4));
            colour.rgb = mix(low, high, step(float3(0.04045), c));
        }
        return float4(colour.rgb, 1.0);
    }
    """
}

/// Render-thread state for the tiled path: the texture the kernel writes.
final class TiledRaymarchViewportPass {
    /// The engine's ambient term. The fragment renderer's ambient model has no
    /// counterpart here; a function that wants its own look supplies sceneColor.
    private static let ambientIntensity: Float = 0.25
    /// Penumbra sharpness (`k` in `k * h / t`) at lighting softness 0 and 1.
    private static let sharpShadow: Float = 32
    private static let softShadow: Float = 4

    private let device: MTLDevice
    private var output: MTLTexture?

    init(device: MTLDevice) {
        self.device = device
    }

    /// Encodes the raymarch and the copy to `destination` (the drawable).
    ///
    /// - Parameters:
    ///   - frame: the uniforms the fragment renderer would have drawn with.
    ///   - renderScale: fraction of the destination size to raymarch at; the
    ///     copy upscales with bilinear filtering.
    /// - Returns: false when nothing was drawn to `destination`.
    func encode(commandBuffer: MTLCommandBuffer,
                destination: MTLTexture,
                ready: TiledRaymarchSession.Ready,
                boundsRadius: Float,
                frame: Uniforms,
                renderScale: Float,
                background: MTLClearColor) -> Bool {
        let scale = renderScale.isFinite ? min(max(renderScale, 0.05), 1) : 1
        let width = max(1, Int((Float(destination.width) * scale).rounded()))
        let height = max(1, Int((Float(destination.height) * scale).rounded()))
        guard let output = outputTexture(width: width, height: height) else { return false }

        var uniforms = TiledRaymarchUniforms()
        uniforms.setCamera(projection: frame.projectionMatrix,
                           inverseModelView: frame.inverseModelViewMatrix,
                           outputHeight: height,
                           boundsRadius: boundsRadius,
                           maxViewDistance: frame.maxViewDistance)
        let light = frame.precomputedLighting
        uniforms.lightPosition = (light.spotLightPosition.x, light.spotLightPosition.y, light.spotLightPosition.z)
        uniforms.lightIntensity = light.lightIntensity
        uniforms.ambientIntensity = Self.ambientIntensity
        uniforms.maxIterations = max(frame.fractalIterations, 1)
        uniforms.maxSteps = max(frame.maxRaySteps, 1)
        uniforms.backgroundColor = (Float(background.red), Float(background.green), Float(background.blue))
        uniforms.enableShadows = frame.shadowsEnabled != 0 ? 1 : 0
        let softness = min(max(frame.lightingSoftness, 0), 1)
        uniforms.shadowSoftness = Self.sharpShadow + (Self.softShadow - Self.sharpShadow) * softness
        uniforms.time = frame.time

        let params = withUnsafeBytes(of: frame.formulaParams.params) { Array($0.bindMemory(to: Float.self)) }
        guard TiledRaymarchCompiler.encode(ready.compute, into: commandBuffer, output: output,
                                           uniforms: uniforms, params: params) else { return false }

        let descriptor = MTLRenderPassDescriptor()
        descriptor.colorAttachments[0].texture = destination
        descriptor.colorAttachments[0].loadAction = .dontCare
        descriptor.colorAttachments[0].storeAction = .store
        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: descriptor) else { return false }
        encoder.label = "Tiled raymarch present"
        encoder.setRenderPipelineState(ready.present)
        encoder.setFragmentTexture(output, index: 0)
        var decodeSRGB: Float = Self.expectsLinearColour(destination.pixelFormat) ? 1 : 0
        encoder.setFragmentBytes(&decodeSRGB, length: MemoryLayout<Float>.stride, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        return true
    }

    /// Formats whose stored values are linear light: float targets, and sRGB
    /// formats, which encode on write.
    static func expectsLinearColour(_ format: MTLPixelFormat) -> Bool {
        switch format {
        case .rgba16Float, .rgba32Float, .bgra8Unorm_srgb, .rgba8Unorm_srgb, .bgr10_xr_srgb, .bgra10_xr_srgb:
            return true
        default:
            return false
        }
    }

    private func outputTexture(width: Int, height: Int) -> MTLTexture? {
        if let output, output.width == width, output.height == height { return output }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm,
                                                                  width: width, height: height,
                                                                  mipmapped: false)
        descriptor.usage = [.shaderWrite, .shaderRead]
        descriptor.storageMode = .private
        let texture = device.makeTexture(descriptor: descriptor)
        texture?.label = "Tiled raymarch output"
        output = texture
        return texture
    }
}
#endif
