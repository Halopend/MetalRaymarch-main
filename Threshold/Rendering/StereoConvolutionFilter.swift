import Foundation
import Metal

/// Vision Pro output convolution: filters the scene pass's foveated physical
/// pixels into the compositor's drawable with the kernel's taps placed in
/// SCREEN pixels (shader: `stereoConvolutionFragment` and
/// `applyScreenSpaceConvolution` in Shaders/Post/MetalFXResolve.h).
///
/// Physical texels are not display pixels under foveation: in the periphery,
/// and everywhere at a low renderQuality, one texel spans several display
/// pixels. Integer taps in physical space therefore gave the kernel a footprint
/// that grew with the texel, and the compositor's magnification turned a
/// sharpen's halo into large blocky rings. Each tap is instead offset in screen
/// space through the eye's rasterization rate map and sampled bilinearly.
///
/// All eyes are written by one layered pass whose render area is the eyes'
/// physical extent; compositor depth is left untouched.
final class StereoConvolutionFilter {
    /// A/B switch for the tap footprint, `THRESHOLD_CONVOLUTION_SAMPLING` (on a
    /// headset, set it in the Xcode scheme's environment): unset = `screen`;
    /// `physical` = the original look, one-texel tap offsets in foveated
    /// physical space with no overshoot bound, through the same single pass.
    enum Sampling: Equatable, Sendable {
        case screen
        case physical

        static let current: Sampling =
            ProcessInfo.processInfo.environment["THRESHOLD_CONVOLUTION_SAMPLING"] == "physical"
            ? .physical : .screen
    }

    /// How far beyond the 3×3 neighbourhood's range a bounded kernel may reach,
    /// as a fraction of that range. Small enough that a sharpen cannot ring
    /// (on EDR highlights an unbounded overshoot is unlimited), large enough to
    /// keep a little edge crispness.
    static let neighbourhoodBoundExpansion: Float = 0.125

    /// Kernels whose weights sum to 1 within this tolerance preserve energy.
    static let energyPreservingTolerance: Float = 0.02

    /// Sharpen / unsharp-mask shape: energy-preserving, a centre above one and
    /// only non-positive weights around it. Only these get the neighbourhood
    /// bound; it would flatten an edge detector (sums to 0), an emboss
    /// (positive off-centre lobe) or a gain kernel, whose response is the
    /// point. Blurs need no bound: a convex combination cannot overshoot.
    static func isSharpening(_ weights: [Float]) -> Bool {
        guard !weights.isEmpty, abs(weights.reduce(0, +) - 1) <= energyPreservingTolerance else { return false }
        let centre = weights.count / 2
        let others = weights.indices.filter { $0 != centre }.map { weights[$0] }
        return weights[centre] > 1 && others.allSatisfy { $0 <= 0 } && others.contains { $0 < 0 }
    }

    struct PreparedEffect {
        fileprivate let params: ViewportBlitParams
        let sampling: Sampling
        /// True when the result is clamped to the local neighbourhood range.
        var isBounded: Bool { params.convolution.w >= 0 }
    }

    /// One eye of the output pass.
    struct Eye {
        var sourceSlice: Int
        var destinationSlice: Int
        /// Physical texels of `sourceSlice` the scene pass wrote. Every tap is
        /// clamped inside it.
        var written: MTLRegion
        /// Physical texels of `destinationSlice` this pass produces (the eye's
        /// viewport and scissor). Texels outside `written` repeat its edge.
        var output: MTLRegion
        /// The map that produced the source, which the compositor also applies
        /// to the destination; nil for an unfoveated eye.
        var rateMap: MTLRasterizationRateMap?
        var rateMapLayer: Int
    }

    /// One destination texture and the eyes it receives (both eyes of the
    /// compositor's layered texture, or one eye of a dedicated texture).
    struct Output {
        var destination: MTLTexture
        var eyes: [Eye]
    }

    /// Mirrors `StereoConvolutionEye` in MetalFXResolve.h.
    private struct GPUEye {
        var written: SIMD4<UInt32>
        var sourceSlice: UInt32
        var destinationSlice: UInt32
        var rateMapLayer: UInt32
        var rateMapOffset: UInt32
    }

    private static let unmappedOffset = UInt32.max
    /// Metal's viewport-array limit.
    static let maxEyes = 16

    private var lastEffect: ConvolutionEffect?
    private var lastSampling: Sampling?
    private var lastPreparedEffect: PreparedEffect?
    private var pipelines: [MTLPixelFormat: MTLRenderPipelineState] = [:]

    /// Rate-map parameter data, one slot per frame in flight. The compositor's
    /// map can change every frame (it follows gaze), so it is copied per frame
    /// into the slot of the frame being encoded; the renderer's frame slot is
    /// not reacquired until that frame's command buffer completes, so a slot is
    /// never rewritten while the GPU reads it. A larger map replaces the whole
    /// buffer; command buffers retain the old one until they finish.
    private var rateMapRing: MTLBuffer?
    private var rateMapSlotStride = 0
    private var rateMapSlotCount = 0

    func preparedPipeline(for format: MTLPixelFormat) -> MTLRenderPipelineState? { pipelines[format] }

    func prepare(_ effect: ConvolutionEffect, sampling: Sampling = .current) -> PreparedEffect? {
        if lastEffect == effect, lastSampling == sampling { return lastPreparedEffect }
        lastEffect = effect
        lastSampling = sampling
        lastPreparedEffect = nil
        guard effect.enabled, effect.strength > ConvolutionEffect.activationEpsilon else { return nil }
        let kernel = effect.parsedKernel
        guard kernel.isValid else { return nil }
        // The physical A/B mode reproduces the original, unbounded response.
        let bound: Float = sampling == .screen && Self.isSharpening(kernel.values)
            ? Self.neighbourhoodBoundExpansion : -1
        var params = ViewportBlitParams()
        params.convolution = SIMD4(1, effect.strength, Float(kernel.size), bound)
        params.setKernel(kernel.values)
        let prepared = PreparedEffect(params: params, sampling: sampling)
        lastPreparedEffect = prepared
        return prepared
    }

    func installPipeline(_ pipeline: MTLRenderPipelineState, for format: MTLPixelFormat) {
        pipelines[format] = pipeline
    }

    static func buildPipeline(device: MTLDevice, format: MTLPixelFormat,
                              archive: PipelineBinaryArchive? = nil) throws -> MTLRenderPipelineState {
        guard let library = MetalLibraryCache.bundledDefaultLibrary(device: device),
              let vertex = library.makeFunction(name: "stereoConvolutionVertex"),
              let fragment = library.makeFunction(name: "stereoConvolutionFragment") else {
            throw NSError(domain: "Threshold.Convolution", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "Convolution shader unavailable"])
        }
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.label = "Stereo Convolution"
        descriptor.vertexFunction = vertex
        descriptor.fragmentFunction = fragment
        descriptor.colorAttachments[0].pixelFormat = format
        // Required for the vertex stage to select render_target_array_index.
        descriptor.inputPrimitiveTopology = .triangle
        if let archive { return try archive.makeRenderPipeline(device: device, descriptor: descriptor) }
        return try device.makeRenderPipelineState(descriptor: descriptor)
    }

    /// Physical regions for an eye drawn into `viewport` (screen space when a
    /// rate map is attached, as Metal interprets viewports under a rate map).
    ///
    /// `written` is the physical image of the viewport, rounded inward: texels
    /// whose centres the scene pass rasterizes. Correctness does not depend on
    /// how far a rate-mapped clear reaches, because nothing outside this region
    /// is ever sampled. `output` rounds outward and, where the viewport reaches
    /// the map's screen edge, extends to the layer's physical size, so the rate
    /// map's alignment padding receives edge texels rather than stale contents.
    static func regions(viewport: MTLViewport, rateMap: MTLRasterizationRateMap?, layer: Int,
                        textureSize: MTLSize) -> (written: MTLRegion, output: MTLRegion)? {
        let minX = viewport.originX, minY = viewport.originY
        let maxX = viewport.originX + viewport.width, maxY = viewport.originY + viewport.height
        var limitX = textureSize.width, limitY = textureSize.height
        var written: (Int, Int, Int, Int)
        var output: (Int, Int, Int, Int)
        if let rateMap {
            guard layer < rateMap.layerCount else { return nil }
            let physical = rateMap.physicalSize(layer: layer)
            limitX = min(limitX, physical.width)
            limitY = min(limitY, physical.height)
            let low = rateMap.physicalCoordinates(screenCoordinates: MTLCoordinate2D(x: Float(minX), y: Float(minY)),
                                                  layer: layer)
            let high = rateMap.physicalCoordinates(screenCoordinates: MTLCoordinate2D(x: Float(maxX), y: Float(maxY)),
                                                   layer: layer)
            written = (Int(low.x.rounded(.up)), Int(low.y.rounded(.up)),
                       Int(high.x.rounded(.down)), Int(high.y.rounded(.down)))
            let screen = rateMap.screenSize
            output = (Int(low.x.rounded(.down)), Int(low.y.rounded(.down)),
                      maxX >= Double(screen.width) ? limitX : Int(high.x.rounded(.up)),
                      maxY >= Double(screen.height) ? limitY : Int(high.y.rounded(.up)))
        } else {
            written = (Int(minX.rounded()), Int(minY.rounded()), Int(maxX.rounded()), Int(maxY.rounded()))
            output = written
        }
        func region(_ box: (Int, Int, Int, Int)) -> MTLRegion? {
            let x0 = max(0, box.0), y0 = max(0, box.1)
            let x1 = min(limitX, box.2), y1 = min(limitY, box.3)
            guard x1 > x0, y1 > y0 else { return nil }
            return MTLRegionMake2D(x0, y0, x1 - x0, y1 - y0)
        }
        guard let writtenRegion = region(written), let outputRegion = region(output) else { return nil }
        return (writtenRegion, outputRegion)
    }

    /// Encodes one frame's convolution: one layered pass per output (a single
    /// pass in the compositor's layered layout). Every output of a frame goes
    /// through ONE call because the rate-map data is copied into the frame's
    /// slot here; a second call for the same `frameSlot` would overwrite data
    /// the first call's pass has yet to read. `frameSlot` (< `frameSlotCount`)
    /// must stay owned by this frame until its command buffer completes.
    func encode(
        commandBuffer: MTLCommandBuffer,
        source: MTLTexture,
        outputs: [Output],
        effect: PreparedEffect,
        pipeline: MTLRenderPipelineState,
        frameSlot: Int,
        frameSlotCount: Int,
        clearColor: MTLClearColor
    ) -> Bool {
        guard !outputs.isEmpty, frameSlotCount > 0, (0..<frameSlotCount).contains(frameSlot) else { return false }

        // Each distinct map is copied once; the eyes of a layered map share it.
        var mapOffsets: [ObjectIdentifier: Int] = [:]
        var maps: [MTLRasterizationRateMap] = []
        var slotSize = 0
        var slotAlign = 16
        if effect.sampling == .screen {
            for map in outputs.flatMap(\.eyes).compactMap(\.rateMap) where mapOffsets[ObjectIdentifier(map)] == nil {
                let layout = map.parameterDataSizeAndAlign
                let align = max(1, layout.align)
                slotSize = (slotSize + align - 1) / align * align
                mapOffsets[ObjectIdentifier(map)] = slotSize
                maps.append(map)
                slotSize += layout.size
                slotAlign = max(slotAlign, align)
            }
        }
        var ring: MTLBuffer?
        if !maps.isEmpty {
            let stride = (slotSize + slotAlign - 1) / slotAlign * slotAlign
            if rateMapRing == nil || stride > rateMapSlotStride || frameSlotCount != rateMapSlotCount {
                guard let buffer = commandBuffer.device.makeBuffer(length: stride * frameSlotCount,
                                                                   options: .storageModeShared) else { return false }
                buffer.label = "Convolution Rate Map Data"
                rateMapRing = buffer
                rateMapSlotStride = stride
                rateMapSlotCount = frameSlotCount
            }
            ring = rateMapRing
            let slotBase = frameSlot * rateMapSlotStride
            for map in maps {
                let offset = slotBase + mapOffsets[ObjectIdentifier(map)]!
                mapOffsets[ObjectIdentifier(map)] = offset
                map.copyParameterData(buffer: rateMapRing!, offset: offset)
            }
        }

        for output in outputs {
            guard encodePass(commandBuffer: commandBuffer, source: source, output: output, effect: effect,
                             pipeline: pipeline, ring: ring, mapOffsets: mapOffsets,
                             clearColor: clearColor) else { return false }
        }
        return true
    }

    private func encodePass(
        commandBuffer: MTLCommandBuffer,
        source: MTLTexture,
        output: Output,
        effect: PreparedEffect,
        pipeline: MTLRenderPipelineState,
        ring: MTLBuffer?,
        mapOffsets: [ObjectIdentifier: Int],
        clearColor: MTLClearColor
    ) -> Bool {
        let eyes = output.eyes
        let destination = output.destination
        guard !eyes.isEmpty, eyes.count <= Self.maxEyes else { return false }
        var gpuEyes = eyes.map { eye -> GPUEye in
            let offset = eye.rateMap.flatMap { mapOffsets[ObjectIdentifier($0)] }
            return GPUEye(
                written: SIMD4(UInt32(eye.written.origin.x), UInt32(eye.written.origin.y),
                               UInt32(eye.written.origin.x + eye.written.size.width),
                               UInt32(eye.written.origin.y + eye.written.size.height)),
                sourceSlice: UInt32(eye.sourceSlice),
                destinationSlice: UInt32(eye.destinationSlice),
                rateMapLayer: UInt32(eye.rateMapLayer),
                rateMapOffset: offset.map { UInt32($0) } ?? Self.unmappedOffset)
        }

        // The render area is the eyes' physical extent, not the whole slice.
        let width = eyes.map { $0.output.origin.x + $0.output.size.width }.max() ?? 0
        let height = eyes.map { $0.output.origin.y + $0.output.size.height }.max() ?? 0
        let layered = destination.textureType == .type2DArray
        let layers = layered ? destination.arrayLength : 1
        guard width > 0, height > 0, width <= destination.width, height <= destination.height,
              eyes.allSatisfy({ (0..<layers).contains($0.destinationSlice) }) else { return false }
        // When each layer's render area is exactly one eye's output, the draw
        // writes every texel the pass stores, so nothing needs loading or
        // clearing. Otherwise (unequal eye extents) clear the uncovered texels.
        let coversRenderArea = (0..<layers).allSatisfy { layer in
            eyes.contains {
                $0.destinationSlice == layer && $0.output.origin.x == 0 && $0.output.origin.y == 0
                    && $0.output.size.width == width && $0.output.size.height == height
            }
        }

        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = destination
        pass.colorAttachments[0].loadAction = coversRenderArea ? .dontCare : .clear
        pass.colorAttachments[0].clearColor = clearColor
        pass.colorAttachments[0].storeAction = .store
        pass.renderTargetWidth = width
        pass.renderTargetHeight = height
        if layered { pass.renderTargetArrayLength = layers }
        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else { return false }
        encoder.label = "Stereo Convolution"
        encoder.setRenderPipelineState(pipeline)
        encoder.setViewports(eyes.map {
            MTLViewport(originX: Double($0.output.origin.x), originY: Double($0.output.origin.y),
                        width: Double($0.output.size.width), height: Double($0.output.size.height),
                        znear: 0, zfar: 1)
        })
        encoder.setScissorRects(eyes.map {
            MTLScissorRect(x: $0.output.origin.x, y: $0.output.origin.y,
                           width: $0.output.size.width, height: $0.output.size.height)
        })
        var params = effect.params
        let eyesLength = MemoryLayout<GPUEye>.stride * gpuEyes.count
        encoder.setVertexBytes(&gpuEyes, length: eyesLength, index: 0)
        encoder.setFragmentTexture(source, index: 0)
        encoder.setFragmentBytes(&params, length: MemoryLayout<ViewportBlitParams>.stride, index: 0)
        encoder.setFragmentBytes(&gpuEyes, length: eyesLength, index: 1)
        if let ring {
            encoder.setFragmentBuffer(ring, offset: 0, index: 2)
        } else {
            // Bound for validation only; unmapped eyes never read it.
            var unused = SIMD4<UInt32>.zero
            encoder.setFragmentBytes(&unused, length: MemoryLayout<SIMD4<UInt32>>.stride, index: 2)
        }
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3, instanceCount: eyes.count)
        encoder.endEncoding()
        return true
    }
}
