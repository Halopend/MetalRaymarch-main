#if os(macOS)
import Foundation
import Metal
import simd
import Testing
@testable import Threshold

/// The visionOS compositor's scene draw on the Mac GPU, shared by the suites
/// that exercise it: the real `vertexShader` / `fragmentShader` pair with the
/// scene's own specialisation and the march guide baked in, two eyes by
/// vertex amplification, one wall of the proxy as geometry.
///
/// It cannot stand in for a headset (rate maps, poses and scene are
/// synthetic), but it is the only place this shader path executes off device.
final class StereoSceneFixture {
    let device: MTLDevice
    let queue: MTLCommandQueue
    let colorFormat: MTLPixelFormat
    let pipeline: MTLRenderPipelineState
    let mesh: MTLBuffer
    let counters: MTLBuffer
    let projection: simd_float4x4
    let settings: RenderSettingsSnapshot
    /// Logical pixels per axis of the rate maps' screen and of the eyes' viewports.
    let screenSize: Int

    /// Nil when the device cannot run the path at all. Every Apple-silicon
    /// Mac can, so there a missing capability is recorded as a failure rather
    /// than letting the suite pass having checked nothing.
    /// - Parameter configure: sets up the scene in place of the fixture's
    ///   Mandelbox (for example by applying a scene file); its shader is then
    ///   the scene's own main-pass specialization.
    static func make(colorFormat: MTLPixelFormat, screenSize: Int = 1024,
                     configure: ((RenderSettings) -> Void)? = nil) async throws -> StereoSceneFixture? {
        let device = try #require(MTLCreateSystemDefaultDevice())
        guard device.supportsVertexAmplificationCount(2), device.supportsRasterizationRateMap(layerCount: 2),
              let queue = device.makeCommandQueue(),
              let library = MetalLibraryCache.bundledDefaultLibrary(device: device) else {
            #if arch(arm64)
            Issue.record("This Mac cannot run the compositor shader path: amplification, layered rate maps or the bundled library is missing")
            #endif
            return nil
        }
        return try await StereoSceneFixture(device: device, queue: queue, library: library,
                                            colorFormat: colorFormat, screenSize: screenSize, configure: configure)
    }

    private init(device: MTLDevice, queue: MTLCommandQueue, library: MTLLibrary, colorFormat: MTLPixelFormat,
                 screenSize: Int, configure: ((RenderSettings) -> Void)? = nil) async throws {
        self.device = device
        self.queue = queue
        self.colorFormat = colorFormat
        self.screenSize = screenSize

        let live = RenderSettings()
        live.withPersistenceSuppressed {
            if let configure {
                configure(live)
                return
            }
            live.fractalType = .mandelbox
            live.baseFractalIterations = 10
            live.fractalIterations = 10
            live.baseMaxRaySteps = 160
            live.maxRaySteps = 160
            live.fractalScale = 2.8
            live.safetyBubbleEnabled = true
        }
        settings = live.snapshot()
        projection = RenderPrecompute.makePerspectiveProjection(fovyRadians: .pi / 3, aspect: 1, nearZ: 0.01, farZ: 500)

        // The scene's specialized shader, hands left dynamic, guide baked:
        // what Renderer.mainPassConstants builds.
        var identity = configure == nil
            ? FragmentPipelineIdentity(settings: settings, iterations: 10, neon: false)
            : FragmentPipelineIdentity.mainPass(for: settings)
        identity.hands = nil
        let constants = identity.makeConstants()
        MarchGuide.bake(into: constants)

        let vertexDescriptor = MTLVertexDescriptor()
        vertexDescriptor.attributes[0].format = .float3
        vertexDescriptor.attributes[0].bufferIndex = 0
        vertexDescriptor.attributes[1].format = .float2
        vertexDescriptor.attributes[1].bufferIndex = 0
        vertexDescriptor.layouts[0].stride = MemoryLayout<SIMD4<Float>>.stride
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: "vertexShader")
        descriptor.fragmentFunction = try await library.makeFunction(name: "fragmentShader", constantValues: constants)
        descriptor.vertexDescriptor = vertexDescriptor
        descriptor.colorAttachments[0].pixelFormat = colorFormat
        descriptor.depthAttachmentPixelFormat = .depth32Float
        descriptor.inputPrimitiveTopology = .triangle
        descriptor.maxVertexAmplificationCount = 2
        pipeline = try await device.makeRenderPipelineState(descriptor: descriptor)

        // One wall of the proxy, far enough to fill a 60° view from every pose used.
        let vertices: [SIMD4<Float>] = [
            SIMD4(-100, -100, -100, 1), SIMD4(100, -100, -100, 1), SIMD4(-100, 100, -100, 1),
            SIMD4(-100, 100, -100, 1), SIMD4(100, -100, -100, 1), SIMD4(100, 100, -100, 1),
        ]
        mesh = try #require(device.makeBuffer(bytes: vertices, length: MemoryLayout<SIMD4<Float>>.stride * vertices.count))
        counters = try #require(device.makeBuffer(length: 8, options: .storageModeShared))
    }

    static let wallVertexCount = 6

    // MARK: - Scene

    /// Both eyes' uniforms for a head at `head` (model space) turned by `yaw`
    /// and tilted by `roll` about its line of sight.
    func eyes(head: SIMD3<Float>, yaw: Float, roll: Float = 0, hand: HandFieldParams = .off, startShift: Float = 0,
              passthrough: Bool = false) -> UniformsArray {
        func eye(_ offset: Float) -> Uniforms {
            let rotation = simd_float4x4(simd_quatf(angle: yaw, axis: SIMD3<Float>(0, 1, 0))
                                         * simd_quatf(angle: roll, axis: SIMD3<Float>(0, 0, 1)))
            var cameraToModel = rotation
            cameraToModel.columns.3 = SIMD4<Float>(head, 1) + rotation * SIMD4<Float>(offset, 0, 0, 0)
            let view = cameraToModel.inverse
            let platform = UniformsPlatformInputs(
                projectionMatrix: projection, modelViewMatrix: view, inverseModelViewMatrix: cameraToModel,
                modelToWorldMatrix: matrix_identity_float4x4, boundSpaceWorldToLocalMatrix: matrix_identity_float4x4,
                maxViewDistance: 40, coneMarchScale: 0,
                pixelFootprintPerDist: RenderPrecompute.pixelFootprintPerDist(projection: projection,
                                                                             viewportHeight: Float(screenSize)),
                safetyBubbleRadiusMeters: settings.safetyBubbleRadius, handField: hand,
                precomputedFractal: RenderPrecompute.makePrecomputedFractal(from: settings),
                precomputedLighting: RenderPrecompute.makePrecomputedLighting(time: 1, lightingMode: settings.lightingMode,
                    audioLevel: 0, bassLevel: 0, midLevel: 0, trebleLevel: 0, beatIntensity: 0,
                    vibrance: settings.colorSchemeParams.vibrance, lightingSoftness: settings.lightingSoftness),
                precomputedAudio: RenderPrecompute.makePrecomputedAudio(from: settings),
                precomputedFog: RenderPrecompute.makePrecomputedFog(from: settings), colorScheme: settings.colorSchemeParams,
                floorPlane: SIMD4(0, 1, 0, 0), floorCenterRadius: .zero,
                benchCollectSteps: 1, benchAblate: 0, passthroughBackground: passthrough ? 1 : 0,
                boundingFogEnabled: 0, boundingShadowDepth: 0, boundingShapeType: 0, boundingShapeCenter: .zero,
                boundToSpaceMode: 0, boundSpaceSize: SIMD3(4, 4, 4), boundAmbientStrength: 0)
            var uniforms = assembleUniforms(settings: settings, effectiveScale: 1, time: 1, platform: platform)
            uniforms.precomputedFractal.deStartDistance += startShift
            return uniforms
        }
        return UniformsArray(uniforms: (eye(-0.032), eye(0.032)))
    }

    func uniformsBuffer(_ eyes: UniformsArray) throws -> MTLBuffer {
        var eyes = eyes
        return try #require(device.makeBuffer(bytes: &eyes, length: MemoryLayout<UniformsArray>.stride,
                                              options: .storageModeShared))
    }

    /// What every scene draw binds whichever target it renders into: the
    /// pipeline, the proxy wall, the uniforms, the step counters and the
    /// march guide. The upscale buffers are the caller's: `bindDisabled` for
    /// a direct draw, the frame's bindings for a low-resolution one.
    func bindScene(to encoder: MTLRenderCommandEncoder, uniforms: MTLBuffer, guide: MarchGuide,
                   guideParams: MarchGuideStereoParams) {
        encoder.setRenderPipelineState(pipeline)
        encoder.setVertexBuffer(mesh, offset: 0, index: BufferIndex.meshPositions.rawValue)
        encoder.setVertexBuffer(uniforms, offset: 0, index: BufferIndex.uniforms.rawValue)
        encoder.setFragmentBuffer(uniforms, offset: 0, index: BufferIndex.uniforms.rawValue)
        encoder.setFragmentBuffer(counters, offset: 0, index: BufferIndex.benchCounters.rawValue)
        guide.bind(to: encoder, params: guideParams)
    }

    // MARK: - Resources

    func depthState(_ compare: MTLCompareFunction) throws -> MTLDepthStencilState {
        let descriptor = MTLDepthStencilDescriptor()
        descriptor.depthCompareFunction = compare
        descriptor.isDepthWriteEnabled = true
        return try #require(device.makeDepthStencilState(descriptor: descriptor))
    }

    /// A two-slice array, as the compositor's layered drawable textures are.
    func arrayTexture(_ format: MTLPixelFormat, width: Int, height: Int, storage: MTLStorageMode = .private,
                      usage: MTLTextureUsage = [.renderTarget, .shaderRead]) throws -> MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height,
                                                                  mipmapped: false)
        descriptor.textureType = .type2DArray
        descriptor.arrayLength = 2
        descriptor.storageMode = storage
        descriptor.usage = usage
        return try #require(device.makeTexture(descriptor: descriptor))
    }

    /// A two-layer rate map over the fixture's screen. Each layer gives its
    /// horizontal and vertical rate samples.
    func rateMap(layers: [(horizontal: [Float], vertical: [Float])]) throws -> MTLRasterizationRateMap {
        let descriptor = MTLRasterizationRateMapDescriptor(
            screenSize: MTLSize(width: screenSize, height: screenSize, depth: 0),
            layers: layers.map { MTLRasterizationRateLayerDescriptor(horizontal: $0.horizontal, vertical: $0.vertical) })
        return try #require(device.makeRasterizationRateMap(descriptor: descriptor))
    }

    var screenViewport: MTLViewport {
        MTLViewport(originX: 0, originY: 0, width: Double(screenSize), height: Double(screenSize), znear: 0, zfar: 1)
    }

    func run(_ encode: (MTLCommandBuffer) throws -> Void) async throws {
        let command = try #require(queue.makeCommandBuffer())
        try encode(command)
        command.commit()
        await command.completed()
        try #require(command.status == .completed, "\(String(describing: command.error))")
    }

    // MARK: - Readback

    /// Copies a region of one slice into a shared texture and returns its
    /// bytes; private textures (every MetalFX output is one) have no other way out.
    private func bytes(_ texture: MTLTexture, slice: Int, width: Int, height: Int,
                       bytesPerPixel: Int) async throws -> [UInt8] {
        try #require(width <= texture.width && height <= texture.height && slice < texture.arrayLength)
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: texture.pixelFormat, width: width,
                                                                  height: height, mipmapped: false)
        descriptor.storageMode = .shared
        let shared = try #require(device.makeTexture(descriptor: descriptor))
        try await run { command in
            let blit = try #require(command.makeBlitCommandEncoder())
            blit.copy(from: texture, sourceSlice: slice, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                      sourceSize: MTLSize(width: width, height: height, depth: 1), to: shared, destinationSlice: 0,
                      destinationLevel: 0, destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0))
            blit.endEncoding()
        }
        var raw = [UInt8](repeating: 0, count: width * height * bytesPerPixel)
        raw.withUnsafeMutableBytes {
            shared.getBytes($0.baseAddress!, bytesPerRow: width * bytesPerPixel,
                            from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        }
        return raw
    }

    /// The top-left `width` × `height` of one slice as RGBA. 8-bit sRGB
    /// formats give the stored (encoded) values over 255: what a display, and
    /// a PSNR in display terms, sees. Alpha is never encoded.
    ///
    /// A value that is not finite is recorded as a failure here, once, for
    /// every measure downstream: a NaN drops out of `max`, fails every `>`
    /// and poisons a running sum, so shift, PSNR and largest-difference
    /// figures computed from it would each read as a pass.
    func readColor(_ texture: MTLTexture, slice: Int, width: Int, height: Int) async throws -> StereoSceneImage {
        var pixels = [SIMD4<Float>](repeating: .zero, count: width * height)
        switch texture.pixelFormat {
        case .rgba16Float:
            let raw = try await bytes(texture, slice: slice, width: width, height: height, bytesPerPixel: 8)
            raw.withUnsafeBytes { buffer in
                let values = buffer.bindMemory(to: Float16.self)
                for index in pixels.indices {
                    pixels[index] = SIMD4(Float(values[index * 4]), Float(values[index * 4 + 1]),
                                          Float(values[index * 4 + 2]), Float(values[index * 4 + 3]))
                }
            }
            let unusable = pixels.filter { !($0.x.isFinite && $0.y.isFinite && $0.z.isFinite && $0.w.isFinite) }.count
            if unusable > 0 {
                Issue.record("\(unusable) of \(pixels.count) pixels read from '\(texture.label ?? "texture")' slice \(slice) are not finite")
            }
        case .bgra8Unorm_srgb, .bgra8Unorm:
            let raw = try await bytes(texture, slice: slice, width: width, height: height, bytesPerPixel: 4)
            for index in pixels.indices {
                pixels[index] = SIMD4(Float(raw[index * 4 + 2]), Float(raw[index * 4 + 1]), Float(raw[index * 4]),
                                      Float(raw[index * 4 + 3])) / 255
            }
        case .rgba8Unorm:
            let raw = try await bytes(texture, slice: slice, width: width, height: height, bytesPerPixel: 4)
            for index in pixels.indices {
                pixels[index] = SIMD4(Float(raw[index * 4]), Float(raw[index * 4 + 1]), Float(raw[index * 4 + 2]),
                                      Float(raw[index * 4 + 3])) / 255
            }
        default:
            Issue.record("No readback for pixel format \(texture.pixelFormat.rawValue)")
        }
        return StereoSceneImage(width: width, height: height, pixels: pixels,
                                isSRGBEncoded: texture.pixelFormat == .bgra8Unorm_srgb)
    }

    func readDepth(_ texture: MTLTexture, slice: Int, width: Int, height: Int) async throws -> [Float] {
        try #require(texture.pixelFormat == .depth32Float)
        let raw = try await bytes(texture, slice: slice, width: width, height: height, bytesPerPixel: 4)
        return raw.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
    }
}

struct StereoSceneImage {
    var width: Int
    var height: Int
    var pixels: [SIMD4<Float>]
    /// The colour channels hold sRGB-encoded values.
    var isSRGBEncoded = false

    subscript(x: Int, y: Int) -> SIMD4<Float> { pixels[y * width + x] }

    static func linear(_ encoded: Float) -> Float {
        encoded <= 0.04045 ? encoded / 12.92 : pow((encoded + 0.055) / 1.055, 2.4)
    }

    /// The values a shader reads from the texture: colour decoded, alpha as stored.
    var linearPixels: StereoSceneImage {
        guard isSRGBEncoded else { return self }
        return StereoSceneImage(width: width, height: height, pixels: pixels.map {
            SIMD4(Self.linear($0.x), Self.linear($0.y), Self.linear($0.z), $0.w)
        })
    }

    /// Rec. 709 luminance in linear light, row-major. Linear whatever the
    /// storage, so that where an edge sits does not depend on the format: an
    /// encoded edge interpolated in linear light reads as shifted towards
    /// its dark side.
    var luma: [Float] {
        func linear(_ value: Float) -> Float { isSRGBEncoded ? Self.linear(value) : value }
        return pixels.map { 0.2126 * linear($0.x) + 0.7152 * linear($0.y) + 0.0722 * linear($0.z) }
    }
}
#endif
