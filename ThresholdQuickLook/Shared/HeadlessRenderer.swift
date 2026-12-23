import Foundation
import Metal
import MetalKit
import ModelIO
import simd
import CoreGraphics
#if canImport(AppKit)
import AppKit
#endif

// ═══════════════════════════════════════════════════════════════════════════
// Headless offscreen fractal renderer for the Quick Look extensions.
//
// A single still frame of Threshold's raymarcher with NO app, NO MTKView, no
// run loop. Faithful reproduction of the app's Mac screenshot path:
//   decode FractalPreset → RenderSettings → apply → snapshot()
//   → packUniforms (mirror of makeUniforms in RaymarchRenderView.swift)
//   → draw a proxy ellipsoid with screenshotVertexShader / fragmentShaderMono
//   → read back BGRA → CGImage.
//
// The raymarch shaders are compiled into THIS bundle's own default.metallib
// (Shaders.metal is a member of the extension target), so `makeDefaultLibrary`
// finds them — identical GPU code to the app.
// ═══════════════════════════════════════════════════════════════════════════

// MARK: - Matrix helpers (tiny local copies; identical math to RendererMath).

private func hr_translation(_ tx: Float, _ ty: Float, _ tz: Float) -> matrix_float4x4 {
    matrix_float4x4(columns: (
        SIMD4<Float>(1, 0, 0, 0),
        SIMD4<Float>(0, 1, 0, 0),
        SIMD4<Float>(0, 0, 1, 0),
        SIMD4<Float>(tx, ty, tz, 1)
    ))
}

private func hr_scale(_ sx: Float, _ sy: Float, _ sz: Float) -> matrix_float4x4 {
    matrix_float4x4(columns: (
        SIMD4<Float>(sx, 0, 0, 0),
        SIMD4<Float>(0, sy, 0, 0),
        SIMD4<Float>(0, 0, sz, 0),
        SIMD4<Float>(0, 0, 0, 1)
    ))
}

private func hr_matrix4x4(from q: simd_quatf) -> matrix_float4x4 {
    let m3 = matrix_float3x3(q)
    return matrix_float4x4(columns: (
        SIMD4<Float>(m3.columns.0, 0),
        SIMD4<Float>(m3.columns.1, 0),
        SIMD4<Float>(m3.columns.2, 0),
        SIMD4<Float>(0, 0, 0, 1)
    ))
}

// MARK: - Uniforms packing
//
// Faithful reproduction of `makeUniforms(settings:elapsedTime:deltaTime:)` in
// RaymarchRenderView.swift. For a single still frame we take the smoothing
// shortcut: with a huge implicit deltaTime every exponential smoother snaps to
// its target (smoothed == target). baseRotation = identity, jitter = 0,
// timing is fixed.
func packUniforms(_ settings: RenderSettingsSnapshot,
                  drawableSize: CGSize,
                  elapsedTime: Float) -> Uniforms {
    let smoothedScale = settings.scale

    let userRotationMatrix = hr_matrix4x4(from: settings.worldRotation)
    let combinedRotationMatrix = userRotationMatrix * matrix_identity_float4x4
    let effectiveScale = smoothedScale * settings.detailScale
    let translationMatrix = hr_translation(settings.position.x, settings.position.y, settings.position.z)
    let scaleMatrix = hr_scale(effectiveScale, effectiveScale, effectiveScale)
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
    let viewMatrix = hr_translation(0, 0, -3.0)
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

// MARK: - Headless Metal render harness

/// Immutable after `init` (all stored state is `let` GPU objects), so safe to
/// share across the Quick Look extension's worker threads.
final class HeadlessRenderer: @unchecked Sendable {

    /// Shared instance. nil if Metal or the bundled shaders are unavailable —
    /// callers must treat that as "no live render" and fall back.
    static let shared: HeadlessRenderer? = try? HeadlessRenderer()

    private let device: MTLDevice
    private let commandQueue: MTLCommandQueue
    private let pipelineState: MTLRenderPipelineState        // built-in fractals
    private let depthState: MTLDepthStencilState
    private let mesh: MTKMesh
    private let vertexDescriptor: MTLVertexDescriptor
    /// Also holds the app's post shaders (macBlitVertex and the convolution
    /// fragments), which Shaders.metal compiles into this bundle too.
    private let library: MTLLibrary

    /// Post-pass pipelines by fragment name, and the interactive view's
    /// offscreen scene targets, reused while the drawable keeps its size.
    private let postLock = NSLock()
    private var postPipelines: [String: MTLRenderPipelineState] = [:]
    private var interactiveTargets: (color: MTLTexture, depth: MTLTexture)?

    /// Custom (embedded-DE) pipelines compiled on demand from a scene's Metal
    /// source, cached by `EmbeddedFormula.sourceHash` so the interactive view
    /// never recompiles per frame.
    private let cacheLock = NSLock()
    private var customPipelines: [String: MTLRenderPipelineState] = [:]
    /// Compiles in flight, by the same key, so concurrent requests for one
    /// scene (Finder asks for several thumbnail sizes at once) share a compile.
    private var pendingCompiles: [String: PendingCompile] = [:]
    private let compileQueue = DispatchQueue(label: "com.polinate.threshold.ql-custom-compile",
                                             qos: .userInitiated, attributes: .concurrent)

    private final class PendingCompile: @unchecked Sendable {
        let finished = DispatchGroup()
        /// Written once before `finished` is left; read only after waiting on it.
        var pipeline: MTLRenderPipelineState?
    }

    /// Exposed so an interactive MTKView can share the same device.
    var metalDevice: MTLDevice { device }

    /// Largest square render we produce; Quick Look scales down as needed.
    private let maxSide = 1024
    private let minSide = 128

    enum Failure: Error { case noDevice, noQueue, noLibrary, noFunction(String), badMesh }

    init() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw Failure.noDevice }
        self.device = device
        guard let queue = device.makeCommandQueue() else { throw Failure.noQueue }
        self.commandQueue = queue

        // Shaders.metal is compiled into this extension bundle's default metallib;
        // this library backs the BUILT-IN fractal pipeline only (embedded-DE
        // scenes compile their own library from EmbeddedMetalSources at runtime).
        // Headless test seam: `THRESHOLD_QL_METALLIB` lets the render-check tool
        // (Scripts/ql_render_check.sh) point at a prebuilt metallib since a plain
        // CLI has no app bundle. Unset in the shipping appex → normal bundle path.
        let library: MTLLibrary?
        if let p = ProcessInfo.processInfo.environment["THRESHOLD_QL_METALLIB"] {
            library = try? device.makeLibrary(URL: URL(fileURLWithPath: p))
        } else {
            let bundle = Bundle(for: HeadlessRenderer.self)
            library = (try? device.makeDefaultLibrary(bundle: bundle)) ?? device.makeDefaultLibrary()
        }
        guard let library else { throw Failure.noLibrary }
        self.library = library

        guard let vertexFunction = library.makeFunction(name: "screenshotVertexShader") else {
            throw Failure.noFunction("screenshotVertexShader")
        }
        guard let fragmentFunction = try? library.makeFunction(name: "fragmentShaderMono",
                                                               constantValues: MTLFunctionConstantValues()) else {
            throw Failure.noFunction("fragmentShaderMono")
        }

        let vd = MTLVertexDescriptor()
        vd.attributes[VertexAttribute.position.rawValue].format = .float3
        vd.attributes[VertexAttribute.position.rawValue].offset = 0
        vd.attributes[VertexAttribute.position.rawValue].bufferIndex = BufferIndex.meshPositions.rawValue
        vd.attributes[VertexAttribute.texcoord.rawValue].format = .float2
        vd.attributes[VertexAttribute.texcoord.rawValue].offset = 0
        vd.attributes[VertexAttribute.texcoord.rawValue].bufferIndex = BufferIndex.meshGenerics.rawValue
        vd.layouts[BufferIndex.meshPositions.rawValue].stride = 12
        vd.layouts[BufferIndex.meshPositions.rawValue].stepFunction = .perVertex
        vd.layouts[BufferIndex.meshGenerics.rawValue].stride = 8
        vd.layouts[BufferIndex.meshGenerics.rawValue].stepFunction = .perVertex
        self.vertexDescriptor = vd

        let pd = MTLRenderPipelineDescriptor()
        pd.label = "Threshold QL Raymarch"
        pd.vertexFunction = vertexFunction
        pd.fragmentFunction = fragmentFunction
        pd.vertexDescriptor = vd
        pd.colorAttachments[0].pixelFormat = .bgra8Unorm
        pd.depthAttachmentPixelFormat = .depth32Float
        pd.rasterSampleCount = 1
        self.pipelineState = try device.makeRenderPipelineState(descriptor: pd)

        let dsd = MTLDepthStencilDescriptor()
        dsd.depthCompareFunction = .less
        dsd.isDepthWriteEnabled = true
        guard let ds = device.makeDepthStencilState(descriptor: dsd) else { throw Failure.badMesh }
        self.depthState = ds

        let allocator = MTKMeshBufferAllocator(device: device)
        let mdlMesh = MDLMesh.newEllipsoid(withRadii: SIMD3<Float>(repeating: 100),
                                           radialSegments: 64, verticalSegments: 32,
                                           geometryType: .triangles,
                                           inwardNormals: false, hemisphere: false,
                                           allocator: allocator)
        let mdlVD = MTKModelIOVertexDescriptorFromMetal(vd)
        (mdlVD.attributes[VertexAttribute.position.rawValue] as! MDLVertexAttribute).name = MDLVertexAttributePosition
        (mdlVD.attributes[VertexAttribute.texcoord.rawValue] as! MDLVertexAttribute).name = MDLVertexAttributeTextureCoordinate
        mdlMesh.vertexDescriptor = mdlVD
        guard let built = try? MTKMesh(mesh: mdlMesh, device: device) else { throw Failure.badMesh }
        self.mesh = built
    }

    // MARK: Public render entry points

    /// Render a scene / music-preset. Live-renders built-in fractals AND scenes
    /// with an embedded distance estimator (the DE Metal source is compiled at
    /// runtime and cached). Returns nil only when a scene claims `.custom` but
    /// carries no formula, on GPU failure, or when `compileBudget` runs out.
    /// Never throws.
    ///
    /// `compileBudget` bounds how long the caller waits for a scene's custom
    /// shader to compile (nil waits for it). A compile that outlives the budget
    /// keeps running and is cached, so a later request for the scene is served.
    func render(preset: FractalPreset, pixelSize: CGSize, compileBudget: TimeInterval? = nil) -> CGImage? {
        if preset.fractalType == .custom && preset.embeddedFormula == nil { return nil }
        let settings = RenderSettings()
        preset.apply(to: settings)
        return render(snapshot: settings.snapshot(), pixelSize: pixelSize, formula: preset.embeddedFormula,
                      compileBudget: compileBudget)
    }

    func render(snapshot: RenderSettingsSnapshot, pixelSize: CGSize, formula: EmbeddedFormula? = nil,
                compileBudget: TimeInterval? = nil,
                onGPUDuration: ((Double) -> Void)? = nil) -> CGImage? {
        guard let pipeline = resolvePipeline(for: formula, surface: snapshot.surfaceEffect.customEffect,
                                             compileBudget: compileBudget) else { return nil }
        let requested = Int(max(pixelSize.width, pixelSize.height).rounded())
        let side = max(minSide, min(maxSide, requested == 0 ? 512 : requested))
        let uniforms = packUniforms(
            snapshot,
            drawableSize: CGSize(width: side, height: side),
            elapsedTime: 0
        )
        return renderImage(uniforms: uniforms, side: side, pipeline: pipeline,
                           convolution: snapshot.convolutionEffect, onGPUDuration: onGPUDuration)
    }

    /// Live-render a snapshot into an interactive MTKView's current drawable.
    /// The view must be configured `.bgra8Unorm` + depth `.depth32Float` to
    /// match the shared pipeline. Presents and commits. The view's drawable is
    /// main-thread state, so this runs on the main actor (`draw(_:)` does).
    /// Pass the scene's `formula` for embedded-DE scenes.
    @MainActor
    func render(snapshot: RenderSettingsSnapshot, in view: MTKView, formula: EmbeddedFormula? = nil) {
        guard let pipeline = resolvePipeline(for: formula, surface: snapshot.surfaceEffect.customEffect),
              let rpd = view.currentRenderPassDescriptor,
              let drawable = view.currentDrawable,
              let cmd = commandQueue.makeCommandBuffer() else { return }
        let size = view.drawableSize
        let width = Int(size.width), height = Int(size.height)
        let uniforms = packUniforms(
            snapshot,
            drawableSize: size,
            elapsedTime: 0
        )
        let convolution = snapshot.convolutionEffect
        if convolution.isActive, let targets = interactiveSceneTargets(width: width, height: height) {
            // As in the app: draw the scene, then filter it onto the screen.
            let scene = Self.scenePass(color: targets.color, depth: targets.depth)
            guard encodeDraw(uniforms: uniforms, passDescriptor: scene, width: width, height: height,
                             pipeline: pipeline, commandBuffer: cmd),
                  encodeConvolution(convolution, source: targets.color, target: drawable.texture,
                                    commandBuffer: cmd) else { return }
        } else {
            rpd.colorAttachments[0].loadAction = .clear
            rpd.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
            rpd.depthAttachment.loadAction = .clear
            rpd.depthAttachment.clearDepth = 1.0
            guard encodeDraw(uniforms: uniforms, passDescriptor: rpd, width: width,
                             height: height, pipeline: pipeline, commandBuffer: cmd) else { return }
        }
        cmd.present(drawable)
        cmd.commit()
    }

    // MARK: Convolution (the app's post pass)

    /// Mirrors MacBlitParams in Shaders/Post/MetalFXResolve.h (the app's
    /// ViewportBlitParams). The edge outline stays in the scene shader here,
    /// as on the app's unscaled path, so `edge` stays zero.
    private struct BlitParams {
        var edge = SIMD4<Float>.zero
        var convolution = SIMD4<Float>.zero
        var weights: (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>,
                      SIMD4<Float>, SIMD4<Float>, SIMD4<Float>) = (.zero, .zero, .zero, .zero, .zero, .zero, .zero)
    }

    /// Mirrors ConvolutionTapParams in Shaders/Post/MetalFXResolve.h.
    private struct TapParams {
        var blend: Float
        var count: UInt32
        var combine: UInt32
    }

    private func postPipeline(_ fragment: String) -> MTLRenderPipelineState? {
        postLock.lock()
        defer { postLock.unlock() }
        if let ready = postPipelines[fragment] { return ready }
        // The fragments read their parameters from the buffer unless function
        // constants bake them in; leaving every constant unset selects the buffer.
        guard let vertex = library.makeFunction(name: "macBlitVertex"),
              let function = try? library.makeFunction(name: fragment,
                                                        constantValues: MTLFunctionConstantValues()) else { return nil }
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.label = "Threshold QL \(fragment)"
        descriptor.vertexFunction = vertex
        descriptor.fragmentFunction = function
        descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
        guard let pipeline = try? device.makeRenderPipelineState(descriptor: descriptor) else { return nil }
        postPipelines[fragment] = pipeline
        return pipeline
    }

    /// Filters `source` into `target` as the app's resolve pass does: kernels
    /// up to 5×5 that sum go through macBlitFragment, larger ones and the
    /// brightest/darkest combines through macTapConvolutionFragment.
    private func encodeConvolution(_ effect: ConvolutionEffect, source: MTLTexture, target: MTLTexture,
                                   commandBuffer: MTLCommandBuffer) -> Bool {
        let fragment = effect.usesTapList ? "macTapConvolutionFragment" : "macBlitFragment"
        guard let pipeline = postPipeline(fragment) else { return false }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else { return false }
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentTexture(source, index: 0)
        if effect.usesTapList {
            var taps = effect.taps.map { SIMD4<Float>(Float($0.x), Float($0.y), $0.weight, 0) }
            let combine: UInt32 = switch effect.combine {
            case .sum: 0
            case .brightest: 1
            case .darkest: 2
            }
            var params = TapParams(blend: effect.strength, count: UInt32(taps.count), combine: combine)
            encoder.setFragmentBytes(&params, length: MemoryLayout<TapParams>.stride, index: 0)
            // The shader still binds the buffer when there are no taps.
            if taps.isEmpty { taps = [.zero] }
            guard let tapBuffer = device.makeBuffer(bytes: taps,
                                                    length: taps.count * MemoryLayout<SIMD4<Float>>.stride,
                                                    options: .storageModeShared) else {
                encoder.endEncoding()
                return false
            }
            encoder.setFragmentBuffer(tapBuffer, offset: 0, index: 3)
        } else {
            let values = Array(effect.resolvedWeights.prefix(25))
            let w = values + Array(repeating: Float(0), count: 28 - values.count)
            var params = BlitParams()
            params.convolution = SIMD4(1, effect.strength, Float(effect.kernelSize), 0)
            params.weights = (SIMD4(w[0], w[1], w[2], w[3]), SIMD4(w[4], w[5], w[6], w[7]),
                              SIMD4(w[8], w[9], w[10], w[11]), SIMD4(w[12], w[13], w[14], w[15]),
                              SIMD4(w[16], w[17], w[18], w[19]), SIMD4(w[20], w[21], w[22], w[23]),
                              SIMD4(w[24], 0, 0, 0))
            encoder.setFragmentBytes(&params, length: MemoryLayout<BlitParams>.stride, index: 0)
        }
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        return true
    }

    private static func scenePass(color: MTLTexture, depth: MTLTexture) -> MTLRenderPassDescriptor {
        let rpd = MTLRenderPassDescriptor()
        rpd.colorAttachments[0].texture = color
        rpd.colorAttachments[0].loadAction = .clear
        rpd.colorAttachments[0].storeAction = .store
        rpd.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        rpd.depthAttachment.texture = depth
        rpd.depthAttachment.loadAction = .clear
        rpd.depthAttachment.storeAction = .dontCare
        rpd.depthAttachment.clearDepth = 1.0
        return rpd
    }

    private func makeSceneTargets(width: Int, height: Int,
                                  colorStorage: MTLStorageMode) -> (color: MTLTexture, depth: MTLTexture)? {
        let colorDesc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm,
                                                                 width: width, height: height, mipmapped: false)
        colorDesc.usage = [.renderTarget, .shaderRead]
        colorDesc.storageMode = colorStorage
        let depthDesc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .depth32Float,
                                                                 width: width, height: height, mipmapped: false)
        depthDesc.usage = [.renderTarget]
        depthDesc.storageMode = .private
        guard let color = device.makeTexture(descriptor: colorDesc),
              let depth = device.makeTexture(descriptor: depthDesc) else { return nil }
        return (color, depth)
    }

    private func interactiveSceneTargets(width: Int, height: Int) -> (color: MTLTexture, depth: MTLTexture)? {
        guard width > 0, height > 0 else { return nil }
        postLock.lock()
        defer { postLock.unlock() }
        if let targets = interactiveTargets, targets.color.width == width, targets.color.height == height {
            return targets
        }
        interactiveTargets = makeSceneTargets(width: width, height: height, colorStorage: .private)
        return interactiveTargets
    }

    /// Compiles the pipeline the interactive view's first frame will ask for,
    /// so that frame finds it cached. Pass the snapshot the view will draw: the
    /// cache key covers the scene's custom surface effect as well as its
    /// formula, and a prewarm without the surface compiles a library the draw
    /// never uses.
    @discardableResult
    func prewarm(snapshot: RenderSettingsSnapshot, formula: EmbeddedFormula?) -> Bool {
        resolvePipeline(for: formula, surface: snapshot.surfaceEffect.customEffect) != nil
    }

    // MARK: Pipeline resolution (built-in vs embedded-DE)

    /// `compileBudget`: seconds to wait for a compile that is not cached yet;
    /// nil waits until it finishes. Returns nil when the budget runs out (the
    /// compile carries on and lands in the cache) or the compile fails.
    private func resolvePipeline(for formula: EmbeddedFormula?, surface: EmbeddedFormula? = nil,
                                 compileBudget: TimeInterval? = nil) -> MTLRenderPipelineState? {
        // As in the app (AppModel+EmbeddedFormula, RaymarchRenderView): a
        // trusted built-in primitive renders through the precompiled
        // `.constructionPrimitive` type, which decoding the scene has already
        // selected, so its embedded source is never compiled.
        let formula = formula?.isBundledConstructionPrimitive == true ? nil : formula
        guard formula != nil || surface != nil else { return pipelineState }
        let key = (formula?.sourceHash ?? "0") + ":" + (surface?.sourceHash ?? "0")
        cacheLock.lock()
        if let cached = customPipelines[key] {
            cacheLock.unlock()
            return cached
        }
        let pending: PendingCompile
        if let running = pendingCompiles[key] {
            pending = running
        } else {
            pending = PendingCompile()
            pending.finished.enter()
            pendingCompiles[key] = pending
            compileQueue.async { [self] in
                let built = compileCustomPipeline(formula, surface: surface)
                cacheLock.lock()
                if let built { customPipelines[key] = built }
                pendingCompiles[key] = nil
                pending.pipeline = built
                cacheLock.unlock()
                pending.finished.leave()
            }
        }
        cacheLock.unlock()
        if let compileBudget {
            guard pending.finished.wait(timeout: .now() + compileBudget) == .success else { return nil }
        } else {
            pending.finished.wait()
        }
        return pending.pipeline
    }

    /// Synthesize the self-contained Metal source (base shaders + the scene's DE
    /// spliced in, via the app's `CustomShaderCompiler`), compile it, and build a
    /// pipeline on the same entry points. Compilation can take tens of seconds;
    /// `resolvePipeline` caches the result.
    private func compileCustomPipeline(_ formula: EmbeddedFormula?, surface: EmbeddedFormula?) -> MTLRenderPipelineState? {
        guard let diagnosticFormula = formula ?? surface else { return nil }
        let isWarp = formula?.effectKind == .spaceWarp
        let source: String
        do {
            source = try CustomShaderCompiler.synthesizeSource(
                fractal: isWarp ? nil : formula, spaceWarp: isWarp ? formula : nil, profile: .fragment, surface: surface)
        } catch {
            Self.reportCustomCompileFailure(diagnosticFormula, stage: "synthesize", error)
            return nil
        }
        let options = MTLCompileOptions()
        options.mathMode = .fast
        // Every failure below is reported to stderr: the Quick Look render gate
        // (and anyone debugging a blank preview) otherwise only sees "nil".
        let lib: MTLLibrary
        do {
            lib = try device.makeLibrary(source: source, options: options)
        } catch {
            Self.reportCustomCompileFailure(diagnosticFormula, stage: "makeLibrary", error)
            return nil
        }
        guard let vfn = lib.makeFunction(name: "screenshotVertexShader") else {
            Self.reportCustomCompileFailure(diagnosticFormula, stage: "vertex function", nil)
            return nil
        }
        let ffn: MTLFunction
        do {
            ffn = try lib.makeFunction(name: "fragmentShaderMono", constantValues: MTLFunctionConstantValues())
        } catch {
            Self.reportCustomCompileFailure(diagnosticFormula, stage: "fragment function", error)
            return nil
        }
        let pd = MTLRenderPipelineDescriptor()
        pd.label = "Threshold QL Custom DE"
        pd.vertexFunction = vfn
        pd.fragmentFunction = ffn
        pd.vertexDescriptor = vertexDescriptor
        pd.colorAttachments[0].pixelFormat = .bgra8Unorm
        pd.depthAttachmentPixelFormat = .depth32Float
        pd.rasterSampleCount = 1
        do {
            return try device.makeRenderPipelineState(descriptor: pd)
        } catch {
            Self.reportCustomCompileFailure(diagnosticFormula, stage: "pipeline", error)
            return nil
        }
    }

    private static func reportCustomCompileFailure(_ formula: EmbeddedFormula, stage: String, _ error: Error?) {
        let detail = error.map { String(describing: $0) } ?? "no error object"
        let message = "⚠️ QL custom DE '\(formula.name)' (\(formula.shortHash)) failed at \(stage): \(detail)\n"
        FileHandle.standardError.write(Data(message.utf8))
    }

    // MARK: Core render

    /// Shared draw: binds pipeline + uniforms + proxy mesh into a render pass.
    /// Returns false if the encoder or uniform buffer could not be created.
    @discardableResult
    private func encodeDraw(uniforms: Uniforms, passDescriptor rpd: MTLRenderPassDescriptor,
                            width: Int, height: Int, pipeline: MTLRenderPipelineState,
                            commandBuffer cmd: MTLCommandBuffer) -> Bool {
        var uniformsArray = UniformsArray(uniforms: (uniforms, uniforms))
        guard let uniformBuffer = device.makeBuffer(bytes: &uniformsArray,
                                                    length: MemoryLayout<UniformsArray>.stride,
                                                    options: .storageModeShared),
              let benchBuffer = device.makeBuffer(length: 16, options: .storageModeShared),
              let enc = cmd.makeRenderCommandEncoder(descriptor: rpd) else { return false }
        enc.setCullMode(.front)
        enc.setFrontFacing(.counterClockwise)
        enc.setRenderPipelineState(pipeline)
        enc.setDepthStencilState(depthState)
        enc.setViewport(MTLViewport(originX: 0, originY: 0, width: Double(width), height: Double(height), znear: 0, zfar: 1))
        enc.setVertexBuffer(uniformBuffer, offset: 0, index: BufferIndex.uniforms.rawValue)
        enc.setFragmentBuffer(uniformBuffer, offset: 0, index: BufferIndex.uniforms.rawValue)
        enc.setFragmentBuffer(benchBuffer, offset: 0, index: BufferIndex.benchCounters.rawValue)
        for (i, vb) in mesh.vertexBuffers.enumerated() {
            enc.setVertexBuffer(vb.buffer, offset: vb.offset, index: i)
        }
        for submesh in mesh.submeshes {
            enc.drawIndexedPrimitives(type: submesh.primitiveType,
                                      indexCount: submesh.indexCount,
                                      indexType: submesh.indexType,
                                      indexBuffer: submesh.indexBuffer.buffer,
                                      indexBufferOffset: submesh.indexBuffer.offset)
        }
        enc.endEncoding()
        return true
    }

    private func renderImage(uniforms: Uniforms, side: Int, pipeline: MTLRenderPipelineState,
                             convolution: ConvolutionEffect? = nil,
                             onGPUDuration: ((Double) -> Void)? = nil) -> CGImage? {
        let colorDesc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm,
                                                                 width: side, height: side, mipmapped: false)
        colorDesc.usage = [.renderTarget, .shaderRead]
        colorDesc.storageMode = .shared
        guard let colorTex = device.makeTexture(descriptor: colorDesc) else { return nil }

        let depthDesc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .depth32Float,
                                                                 width: side, height: side, mipmapped: false)
        depthDesc.usage = [.renderTarget]
        depthDesc.storageMode = .private
        guard let depthTex = device.makeTexture(descriptor: depthDesc) else { return nil }

        let rpd = MTLRenderPassDescriptor()
        rpd.colorAttachments[0].texture = colorTex
        rpd.colorAttachments[0].loadAction = .clear
        rpd.colorAttachments[0].storeAction = .store
        rpd.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        rpd.depthAttachment.texture = depthTex
        rpd.depthAttachment.loadAction = .clear
        rpd.depthAttachment.storeAction = .dontCare
        rpd.depthAttachment.clearDepth = 1.0

        guard let cmd = commandQueue.makeCommandBuffer() else { return nil }
        if let convolution, convolution.isActive,
           let scene = makeSceneTargets(width: side, height: side, colorStorage: .private) {
            // Scene into its own target, then filtered into the read-back one.
            guard encodeDraw(uniforms: uniforms, passDescriptor: Self.scenePass(color: scene.color, depth: scene.depth),
                             width: side, height: side, pipeline: pipeline, commandBuffer: cmd),
                  encodeConvolution(convolution, source: scene.color, target: colorTex,
                                    commandBuffer: cmd) else { return nil }
        } else {
            guard encodeDraw(uniforms: uniforms, passDescriptor: rpd, width: side, height: side,
                             pipeline: pipeline, commandBuffer: cmd) else { return nil }
        }
        if let blit = cmd.makeBlitCommandEncoder() {
            blit.synchronize(resource: colorTex)
            blit.endEncoding()
        }
        cmd.commit()
        cmd.waitUntilCompleted()
        if cmd.error != nil { return nil }
        // The render-check harness can time actual shader work without including
        // texture allocation, image readback or CPU scheduling in its GPU metric.
        if cmd.gpuEndTime > cmd.gpuStartTime {
            onGPUDuration?(cmd.gpuEndTime - cmd.gpuStartTime)
        }
        return Self.makeCGImage(from: colorTex, side: side)
    }

    private static func makeCGImage(from texture: MTLTexture, side: Int) -> CGImage? {
        let bytesPerRow = side * 4
        var raw = [UInt8](repeating: 0, count: bytesPerRow * side)
        raw.withUnsafeMutableBytes { ptr in
            texture.getBytes(ptr.baseAddress!, bytesPerRow: bytesPerRow,
                             from: MTLRegionMake2D(0, 0, side, side), mipmapLevel: 0)
        }
        let cs = CGColorSpaceCreateDeviceRGB()
        // bgra8Unorm (little-endian) → byteOrder32Little + premultipliedFirst reads BGRA.
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue).union(.byteOrder32Little)
        guard let ctx = CGContext(data: &raw, width: side, height: side, bitsPerComponent: 8,
                                  bytesPerRow: bytesPerRow, space: cs, bitmapInfo: bitmapInfo.rawValue) else { return nil }
        return ctx.makeImage()
    }
}
