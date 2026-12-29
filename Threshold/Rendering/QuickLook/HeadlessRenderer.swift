#if os(macOS)
import CoreGraphics
import Foundation
import Metal
import MetalKit
import os
import simd

/// Draws one still of a scene with the Verified Engine, without the app, a window or a run loop: Finder's thumbnails and
/// Quick Look's previews. Each extension brings the engine's files and the compiled shaders that the app
/// has, because its sandbox cannot read the app around it. So a scene that ships with the app, or any made of its formulas, compiles nothing.
final class HeadlessRenderer: @unchecked Sendable {
    /// Nil if Metal or the app's files are missing. The callers show a card with the document's name then.
    static let shared: HeadlessRenderer? = {
        do { return try HeadlessRenderer() } catch { log.error("The Verified Engine could not start: \(error)"); return nil }
    }()
    private static let log = Logger(subsystem: "com.puppypower.Threshold", category: "QuickLook")
    enum Failure: Error { case noDevice, notReady, noTexture, cannotDraw, noFilters }

    let device: MTLDevice
    private let queue: MTLCommandQueue
    /// One picture at a time, to its commit: the engine keeps the scene it draws and its buffers, and the filters their pipelines.
    private let lock = NSLock()
    private let engine: EngineTrial
    /// The app's shaders for Post Processing. Only a scene that has some loads them.
    private lazy var filters = device.makeDefaultLibrary()
    private var filterPipelines: [String: MTLRenderPipelineState] = [:]

    /// The engine hands over linear light, and the target encodes it.
    static let pixelFormat = MTLPixelFormat.bgra8Unorm_srgb

    init() throws {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { throw Failure.noDevice }
        self.device = device; self.queue = queue; engine = try EngineTrial(device: device); engine.fixesPasses = false
    }

    /// A square picture of a scene, or nil when the engine cannot draw its shape.
    func render(snapshot: RenderSettingsSnapshot, pixelSize: CGSize) -> CGImage? {
        let side = min(max(Int(max(pixelSize.width, pixelSize.height).rounded()), 128), 1024), start = ContinuousClock.now
        do {
            let color = try texture(Self.pixelFormat, side, side, .shared)
            guard let command = queue.makeCommandBuffer() else { throw Failure.noDevice }
            try lock.withLock { try encode(snapshot, into: color, to: command); command.commit() }
            command.waitUntilCompleted()
            if let error = command.error { throw error }
            Self.log.notice("Drew \(side) x \(side) with the Verified Engine in \(String(describing: ContinuousClock.now - start), privacy: .public)")
            return Self.image(color, side: side)
        } catch {
            Self.log.error("The Verified Engine did not draw: \(error)")
            return nil
        }
    }

    /// Draws into a view of the format above.
    @MainActor
    func render(snapshot: RenderSettingsSnapshot, in view: MTKView) {
        guard let drawable = view.currentDrawable, let command = queue.makeCommandBuffer() else { return }
        do {
            try lock.withLock { try encode(snapshot, into: drawable.texture, to: command); command.present(drawable); command.commit() }
        } catch { Self.log.error("The Verified Engine did not draw: \(error)") }
    }

    // MARK: The scene

    private func encode(_ settings: RenderSettingsSnapshot, into target: MTLTexture, to command: MTLCommandBuffer) throws {
        let width = target.width, height = target.height
        let uniforms = packUniforms(settings, drawableSize: CGSize(width: width, height: height), elapsedTime: 0)
        // Neon and the like are left out. A shape that is not the scene's would be another scene.
        guard EngineTrial.hasShape(of: settings, uniforms) else { throw Failure.cannotDraw }
        engine.keep(Dictionary(engine.unread(settings).map { ($0.key, engine.read($0)) }) { first, _ in first })
        let eye = uniforms.inverseModelViewMatrix[3], viewer = SIMD3(eye.x, eye.y, eye.z)
        var failure: (any Error)?
        func choose() throws -> Bool {
            try engine.choose(settings, uniforms, viewer: viewer) { scene, options in
                do { _ = try engine.renderer.prepare(scene, options: options) } catch { failure = error }
            }
        }
        // The first time it gets the program ready, and the second time draws with it.
        if try !choose() || engine.shaderStatus.level == .compiling { guard try choose() else { throw failure ?? Failure.notReady } }

        let layers = settings.filterLayers.filter { $0.kind != .custom }
        let scene = layers.isEmpty ? target : try texture(.rgba16Float, width, height, .private), pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = scene; pass.colorAttachments[0].loadAction = .clear; pass.colorAttachments[0].storeAction = .store
        pass.depthAttachment.texture = try texture(.depth32Float, width, height, .private); pass.depthAttachment.loadAction = .clear; pass.depthAttachment.storeAction = .dontCare
        try engine.encode(uniforms, into: pass, to: command)
        var source = scene
        for (k, layer) in layers.enumerated() {
            let next = k == layers.count - 1 ? target : try texture(.rgba16Float, width, height, .private)
            try filter(layer, from: source, into: next, to: command); source = next
        }
    }

    // MARK: Post Processing

    /// Mirrors ConvolutionTapParams in Shaders/Post/MetalFXResolve.h.
    private struct TapParams { var blend: Float, count: UInt32, combine: UInt32 }

    /// One layer as the app draws it in a pass of its own. Filters with a shader of their own are left out.
    private func filter(_ layer: PostFilterLayer, from source: MTLTexture, into target: MTLTexture, to command: MTLCommandBuffer) throws {
        let taps = layer.convolution.flatMap { $0.isActive && $0.usesTapList ? $0 : nil }
        let pipeline = try filterPipeline(taps == nil ? "macBlitFragment" : "macTapConvolutionFragment", target.pixelFormat), pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target; pass.colorAttachments[0].loadAction = .dontCare; pass.colorAttachments[0].storeAction = .store
        guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { throw Failure.noFilters }
        defer { encoder.endEncoding() }
        encoder.setRenderPipelineState(pipeline); encoder.setFragmentTexture(source, index: 0)
        if let taps {
            var list = taps.taps.map { SIMD4<Float>(Float($0.x), Float($0.y), $0.weight, 0) }
            let combine: UInt32 = switch taps.combine { case .sum: 0; case .brightest: 1; case .darkest: 2 }
            var params = TapParams(blend: taps.strength, count: UInt32(list.count), combine: combine)
            if list.isEmpty { list = [.zero] }   // the shader binds the buffer all the same
            encoder.setFragmentBytes(&params, length: MemoryLayout<TapParams>.stride, index: 0)
            encoder.setFragmentBuffer(device.makeBuffer(bytes: list, length: list.count * MemoryLayout<SIMD4<Float>>.stride, options: .storageModeShared), offset: 0, index: 3)
        } else {
            var params = ViewportBlitParams.layer(layer)
            encoder.setFragmentBytes(&params, length: MemoryLayout<ViewportBlitParams>.stride, index: 0)
        }
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
    }

    private func filterPipeline(_ fragment: String, _ format: MTLPixelFormat) throws -> MTLRenderPipelineState {
        let key = "\(fragment) \(format.rawValue)"
        if let ready = filterPipelines[key] { return ready }
        guard let filters else { throw Failure.noFilters }
        let about = MTLRenderPipelineDescriptor()
        about.vertexFunction = filters.makeFunction(name: "macBlitVertex")
        about.fragmentFunction = try filters.makeFunction(name: fragment, constantValues: MTLFunctionConstantValues())
        about.colorAttachments[0].pixelFormat = format
        let made = try device.makeRenderPipelineState(descriptor: about); filterPipelines[key] = made; return made
    }

    // MARK: Textures

    private func texture(_ format: MTLPixelFormat, _ width: Int, _ height: Int, _ storage: MTLStorageMode) throws -> MTLTexture {
        let about = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height, mipmapped: false)
        about.usage = [.renderTarget, .shaderRead]; about.storageMode = storage
        guard let made = device.makeTexture(descriptor: about) else { throw Failure.noTexture }
        return made
    }

    private static func image(_ texture: MTLTexture, side: Int) -> CGImage? {
        var bytes = [UInt8](repeating: 0, count: side * side * 4)
        texture.getBytes(&bytes, bytesPerRow: side * 4, from: MTLRegionMake2D(0, 0, side, side), mipmapLevel: 0)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB), let data = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue).union(.byteOrder32Little)
        return CGImage(width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: side * 4, space: space, bitmapInfo: info,
                       provider: data, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}

/// The uniforms of a single still, as `makeUniforms` in RaymarchRenderView.swift gives them to the app's viewport once every
/// smoothed value has arrived.
private func packUniforms(_ settings: RenderSettingsSnapshot,
                  drawableSize: CGSize,
                  elapsedTime: Float) -> Uniforms {
    let smoothedScale = settings.scale

    let userRotationMatrix = matrix4x4_from_quaternion(settings.worldRotation)
    let combinedRotationMatrix = userRotationMatrix * matrix_identity_float4x4
    let effectiveScale = smoothedScale * settings.detailScale
    let translationMatrix = matrix4x4_translation(settings.position.x, settings.position.y, settings.position.z)
    let scaleMatrix = matrix4x4_scale(effectiveScale, effectiveScale, effectiveScale)
    let modelMatrix = translationMatrix * combinedRotationMatrix * scaleMatrix

    let isKleinianFamily = settings.fractalType == .kleinian || settings.fractalType == .theliPseudoKleinian
    let traceScaleFloor: Float = isKleinianFamily ? 0.02 : 0.15
    let maxViewDistanceCap: Float = isKleinianFamily ? 420.0 : 80.0
    let baseViewDistance: Float = isKleinianFamily ? RenderSettings.maxViewDistance * 2.0 : RenderSettings.maxViewDistance
    let viewDistanceScale = max(min(effectiveScale, smoothedScale), traceScaleFloor)
    var targetMaxViewDistance = min(maxViewDistanceCap, baseViewDistance / viewDistanceScale)
    // Zoom-out: lift the horizon so the WORLD-space range never drops below
    // baseViewDistance (mirrors RaymarchRenderView; no-op at scale >= the floor).
    let safeScale = max(effectiveScale, 1e-4)
    if effectiveScale < traceScaleFloor {
        // Cover camera→model distance too; stay under kRayMissThreshold (900).
        let camDistWorld = simd_length(SIMD3<Float>(0, 0, 3) - settings.position)
        targetMaxViewDistance = max(targetMaxViewDistance,
                                    min(880.0, (camDistWorld + baseViewDistance) / safeScale))
    }
    let horizonCap = max(maxViewDistanceCap, 880.0)
    let maxViewDistance = max(4.0, min(horizonCap, targetMaxViewDistance))

    let aspect = Float(max(drawableSize.width, 1) / max(drawableSize.height, 1))
    let projection = RenderPrecompute.makePerspectiveProjection(fovyRadians: Float.pi / 3, aspect: aspect, nearZ: 0.01, farZ: 500.0)
    let viewMatrix = matrix4x4_translation(0, 0, -3.0)
    let modelView = viewMatrix * modelMatrix
    let inverseModelView = modelView.inverse
    let jitteredProjection = projection

    let precomputedFractal = RenderPrecompute.makePrecomputedFractal(from: settings)
    let precomputedLighting = RenderPrecompute.makePrecomputedLighting(time: elapsedTime,
                                                           lightingMode: settings.lightingMode,
                                                           audioLevel: settings.audioLevel,
                                                           bassLevel: settings.bassLevel,
                                                           midLevel: settings.midLevel,
                                                           trebleLevel: settings.trebleLevel,
                                                           beatIntensity: settings.beatIntensity,
                                                           vibrance: settings.colorSchemeParams.vibrance,
                                                           lightingSoftness: settings.lightingSoftness,
                                                           spotlightBrightness: settings.spotlightBrightness,
                                                           lightMotionSpeed: settings.lightMotionSpeed,
                                                           simpleAmbientFill: settings.simpleAmbientFill,
                                                           lights: settings.lights,
                                                           cameraToModel: RenderPrecompute.cameraRotation(inverseModelView: inverseModelView))
    let precomputedAudio = RenderPrecompute.makePrecomputedAudio(from: settings)
    var precomputedFog = RenderPrecompute.makePrecomputedFog(from: settings)
    // Honor the same fog range as the viewport when zooming out.
    precomputedFog = RenderPrecompute.applyZoomFogCompensation(
        precomputedFog,
        enabled: settings.zoomFogCompensationEnabled,
        effectiveScale: effectiveScale)

    // Platform inputs the shared assembler can't derive; the identical field list
    // + derived math (bubble scaling, epsilon/LOD, animated color/glow)
    // now live once in assembleUniforms (TECH_DEBT.md #2).
    let platform = UniformsPlatformInputs(
        projectionMatrix: jitteredProjection,
        modelViewMatrix: modelView,
        inverseModelViewMatrix: inverseModelView,
        modelToWorldMatrix: modelMatrix,
        boundSpaceWorldToLocalMatrix: manualBoundSpaceWorldToLocalMatrix(size: settings.boundSpaceSize),
        maxViewDistance: maxViewDistance,
        coneMarchScale: RenderPrecompute.coneMarchScale(
            strength: settings.coneMarchStrength,
            sceneEnabled: settings.coneMarchingEnabled,
            projection: projection,
            viewportHeight: Float(drawableSize.height)),
        pixelFootprintPerDist: RenderPrecompute.pixelFootprintPerDist(
            projection: projection,
            viewportHeight: Float(drawableSize.height)),
        safetyBubbleRadiusMeters: settings.safetyBubbleRadius,
        // No hand tracking in Quick Look — single-source disabled block.
        handField: .off,
        precomputedFractal: precomputedFractal,
        precomputedLighting: precomputedLighting,
        precomputedAudio: precomputedAudio,
        precomputedFog: precomputedFog,
        colorScheme: settings.colorSchemeParams,
        floorPlane: SIMD4<Float>(0, 1, 0, 0),
        floorCenterRadius: SIMD4<Float>(0, 0, 0, 0),
        benchCollectSteps: 0,
        benchAblate: 0,
        passthroughBackground: 0,
        // Bounding Shape fog/shadow/type/ambient and the Bound-to-Space size
        // are SCENE-AUTHORABLE (persisted in presets) — the hardcoded zeros
        // and 4/2.5/4 size made previews silently render without them while
        // the matrix above already followed the settings-backed size.
        boundingFogEnabled: Int32(settings.boundingShapeFogMode),
        boundingShadowDepth: settings.boundingShapeShadowDepth,
        boundingShapeType: settings.boundingShapeType,
        // Pin the Bounding Shape while the Linear Rail slides content through it.
        boundingShapeCenter: settings.boundingShapeCenterModel(modelMatrix: modelMatrix),
        // Bound-to-Space clipping is a live-room feature; thumbnails render
        // unclipped (mode pinned off), but the SIZE still rides the scene.
        boundToSpaceMode: 0,
        boundSpaceSize: settings.boundSpaceSize,
        boundAmbientStrength: settings.boundAmbientStrength)

    return assembleUniforms(settings: settings,
                            effectiveScale: effectiveScale,
                            time: elapsedTime,
                            platform: platform)
}
#endif
