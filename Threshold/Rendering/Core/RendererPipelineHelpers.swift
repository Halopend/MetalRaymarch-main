@preconcurrency import CompositorServices
import Metal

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

        let vertexFunction = library?.makeFunction(name: vertexFunctionName)

        // IMPORTANT: Once a shader declares function constants, Metal requires using
        // makeFunction(name:constantValues:) even if no values are being set.
        // Always provide function constants (empty if nil) for fragment shaders that use them.
        let fragmentFunction: MTLFunction?
        let constants = functionConstants ?? MTLFunctionConstantValues()
        fragmentFunction = try library?.makeFunction(name: fragmentFunctionName, constantValues: constants)

        let pipelineDescriptor = MTLRenderPipelineDescriptor()
        pipelineDescriptor.label = functionConstants != nil ? "RenderPipeline_Specialized" : "RenderPipeline"
        pipelineDescriptor.vertexFunction = vertexFunction
        pipelineDescriptor.fragmentFunction = fragmentFunction
        pipelineDescriptor.vertexDescriptor = mtlVertexDescriptor
        pipelineDescriptor.rasterSampleCount = rasterSampleCount

        pipelineDescriptor.colorAttachments[0].pixelFormat = colorFormat ?? layerRenderer.configuration.colorFormat
        pipelineDescriptor.depthAttachmentPixelFormat = depthFormat ?? layerRenderer.configuration.depthFormat

        pipelineDescriptor.maxVertexAmplificationCount = usesVertexAmplification ? layerRenderer.properties.viewCount : 1

        // Route through the binary archive (lookup + capture under one lock) when
        // present, so this PSO's GPU compile is loaded from / saved to disk across
        // launches. Archive absent/miss → Metal compiles exactly as before.
        if let archive {
            return try archive.makeRenderPipeline(device: device, descriptor: pipelineDescriptor)
        }
        return try device.makeRenderPipelineState(descriptor: pipelineDescriptor)
    }

    /// Function constants of a main-pass `fragmentShader` pipeline: the scene's
    /// specialization (none for the generic shader) plus the march guide, whose
    /// buffers `renderFrame` binds on every main pass. Pipelines drawn anywhere
    /// else (screenshot) must not use this.
    static func mainPassConstants(identity: FragmentPipelineIdentity?) -> MTLFunctionConstantValues {
        let constants = identity?.makeConstants() ?? MTLFunctionConstantValues()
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
                                         archive: PipelineBinaryArchive? = nil) throws -> MTLRenderPipelineState {
        return try buildRenderPipelineWithDevice(
            device: device,
            layerRenderer: layerRenderer,
            rasterSampleCount: rasterSampleCount,
            mtlVertexDescriptor: mtlVertexDescriptor,
            fragmentFunctionName: fragmentFunctionName,
            functionConstants: mainPassConstants(identity: identity),
            library: library,
            archive: archive
        )
    }
}
