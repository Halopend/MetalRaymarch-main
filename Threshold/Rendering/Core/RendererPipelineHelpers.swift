@preconcurrency import CompositorServices
import Metal

/// The LayerRenderer values that enter a compositor pipeline's identity. A
/// pipeline built from a predicted target before the immersive space opens
/// (CompositorPipelinePrewarm) hits the renderer's archive lookup only when
/// these match the real layer exactly.
struct CompositorRenderTarget: Equatable, Sendable {
    var colorFormat: MTLPixelFormat
    var depthFormat: MTLPixelFormat
    var viewCount: Int

    init(colorFormat: MTLPixelFormat, depthFormat: MTLPixelFormat, viewCount: Int) {
        self.colorFormat = colorFormat
        self.depthFormat = depthFormat
        self.viewCount = viewCount
    }

    init(layerRenderer: LayerRenderer) {
        self.init(colorFormat: layerRenderer.configuration.colorFormat,
                  depthFormat: layerRenderer.configuration.depthFormat,
                  viewCount: layerRenderer.properties.viewCount)
    }
}

extension Renderer {
    static func bundledDefaultLibrary(device: MTLDevice) -> MTLLibrary? {
        MetalLibraryCache.bundledDefaultLibrary(device: device)
    }

    static func buildRenderPipelineWithDevice(device: MTLDevice,
                                              layerRenderer: LayerRenderer,
                                              rasterSampleCount: Int,
                                              mtlVertexDescriptor: MTLVertexDescriptor,
                                              colorFormat: MTLPixelFormat? = nil,
                                              depthFormat: MTLPixelFormat? = nil,
                                              vertexFunctionName: String = "vertexShader",
                                              fragmentFunctionName: String = "fragmentShader",
                                              usesVertexAmplification: Bool = true,
                                              functionConstants: MTLFunctionConstantValues? = nil,
                                              library: MTLLibrary? = nil,
                                              archive: PipelineBinaryArchive? = nil) throws -> MTLRenderPipelineState {
        try buildRenderPipelineWithDevice(
            device: device, target: CompositorRenderTarget(layerRenderer: layerRenderer),
            rasterSampleCount: rasterSampleCount, mtlVertexDescriptor: mtlVertexDescriptor,
            colorFormat: colorFormat, depthFormat: depthFormat,
            vertexFunctionName: vertexFunctionName, fragmentFunctionName: fragmentFunctionName,
            usesVertexAmplification: usesVertexAmplification, functionConstants: functionConstants,
            library: library, archive: archive)
    }

    static func buildRenderPipelineWithDevice(device: MTLDevice,
                                              target: CompositorRenderTarget,
                                              rasterSampleCount: Int,
                                              mtlVertexDescriptor: MTLVertexDescriptor,
                                              colorFormat: MTLPixelFormat? = nil,
                                              depthFormat: MTLPixelFormat? = nil,
                                              vertexFunctionName: String = "vertexShader",
                                              fragmentFunctionName: String = "fragmentShader",
                                              usesVertexAmplification: Bool = true,
                                              functionConstants: MTLFunctionConstantValues? = nil,
                                              library: MTLLibrary? = nil,
                                              archive: PipelineBinaryArchive? = nil) throws -> MTLRenderPipelineState {
        /// Build a render state pipeline object. When `library` is non-nil, all
        /// `makeFunction` calls target it (used for runtime-compiled `.threshfx`
        /// formulas). Otherwise the bundled `default.metallib` is used and cached.

        let resolvedLibrary: MTLLibrary?
        if let library {
            resolvedLibrary = library
        } else {
            resolvedLibrary = bundledDefaultLibrary(device: device)
        }
        let library = resolvedLibrary

        try ShaderCompilationGate.checkAdmission()
        let vertexFunction = library?.makeFunction(name: vertexFunctionName)

        // IMPORTANT: Once a shader declares function constants, Metal requires using
        // makeFunction(name:constantValues:) even if no values are being set.
        // Always provide function constants (empty if nil) for fragment shaders that use them.
        let fragmentFunction: MTLFunction?
        let constants = functionConstants ?? MTLFunctionConstantValues()
        try ShaderCompilationGate.checkAdmission()
        fragmentFunction = try library?.makeFunction(name: fragmentFunctionName, constantValues: constants)

        let pipelineDescriptor = MTLRenderPipelineDescriptor()
        pipelineDescriptor.label = functionConstants != nil ? "RenderPipeline_Specialized" : "RenderPipeline"
        pipelineDescriptor.vertexFunction = vertexFunction
        pipelineDescriptor.fragmentFunction = fragmentFunction
        pipelineDescriptor.vertexDescriptor = mtlVertexDescriptor
        pipelineDescriptor.rasterSampleCount = rasterSampleCount

        pipelineDescriptor.colorAttachments[0].pixelFormat = colorFormat ?? target.colorFormat
        pipelineDescriptor.depthAttachmentPixelFormat = depthFormat ?? target.depthFormat

        pipelineDescriptor.maxVertexAmplificationCount = usesVertexAmplification ? target.viewCount : 1

        // Route through the binary archive (lookup + capture under one lock) when
        // present, so this PSO's GPU compile is loaded from / saved to disk across
        // launches. Archive absent/miss → Metal compiles exactly as before.
        if let archive {
            return try archive.makeRenderPipeline(device: device, descriptor: pipelineDescriptor)
        }
        try ShaderCompilationGate.checkAdmission()
        return try device.makeRenderPipelineState(descriptor: pipelineDescriptor)
    }

    /// Function constants of a main-pass `fragmentShader` pipeline: the scene's
    /// specialization (none for the generic shader) plus the march guide, whose
    /// buffers `renderFrame` binds on every main pass. Pipelines drawn anywhere
    /// else (screenshot) must not use this.
    static func mainPassConstants(identity: FragmentPipelineIdentity?) -> MTLFunctionConstantValues {
        let constants = identity?.makeConstants() ?? MTLFunctionConstantValues()
        if identity == nil {
            // The generic cross-formula fallback uses the same live shading
            // rules as the per-formula interactive and balanced pipelines.
            var live = true
            constants.setConstantValue(&live, type: .bool, index: FunctionConstantIndex.liveIterations.rawValue)
        }
        if MarchGuide.compositorEnabled { MarchGuide.bake(into: constants) }
        return constants
    }

    /// Build a main-pass pipeline with function constants for compile-time optimization
    static func buildSpecializedPipeline(device: MTLDevice,
                                         layerRenderer: LayerRenderer,
                                         rasterSampleCount: Int,
                                         mtlVertexDescriptor: MTLVertexDescriptor,
                                         identity: FragmentPipelineIdentity?,
                                         fragmentFunctionName: String = "fragmentShader",
                                         library: MTLLibrary? = nil,
                                         archive: PipelineBinaryArchive? = nil,
                                         bakePlan: ShaderParameterBakePlan? = nil) throws -> MTLRenderPipelineState {
        try buildSpecializedPipeline(
            device: device, target: CompositorRenderTarget(layerRenderer: layerRenderer),
            rasterSampleCount: rasterSampleCount, mtlVertexDescriptor: mtlVertexDescriptor,
            identity: identity, fragmentFunctionName: fragmentFunctionName,
            library: library, archive: archive, bakePlan: bakePlan)
    }

    static func buildSpecializedPipeline(device: MTLDevice,
                                         target: CompositorRenderTarget,
                                         rasterSampleCount: Int,
                                         mtlVertexDescriptor: MTLVertexDescriptor,
                                         identity: FragmentPipelineIdentity?,
                                         fragmentFunctionName: String = "fragmentShader",
                                         library: MTLLibrary? = nil,
                                         archive: PipelineBinaryArchive? = nil,
                                         bakePlan: ShaderParameterBakePlan? = nil) throws -> MTLRenderPipelineState {
        let constants = mainPassConstants(identity: identity)
        if let bakePlan {
            ShaderParameterLayout.apply(bakePlan.words, to: constants)
        }
        return try buildRenderPipelineWithDevice(
            device: device,
            target: target,
            rasterSampleCount: rasterSampleCount,
            mtlVertexDescriptor: mtlVertexDescriptor,
            fragmentFunctionName: fragmentFunctionName,
            functionConstants: constants,
            library: library,
            archive: archive
        )
    }
}
