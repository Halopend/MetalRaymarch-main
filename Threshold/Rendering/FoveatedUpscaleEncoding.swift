//
//  FoveatedUpscaleEncoding.swift
//  Threshold
//
//  The GPU-facing half of the foveated upscale that is the same on the
//  headset and in the Mac tests: the shader parameter block, the per-frame
//  parameter and table buffers, and the low-resolution scene pass itself.
//  The visionOS renderer only translates its drawable into
//  `FoveatedUpscale.Inputs` and calls these, so the tests run the code that
//  decides sizes, viewports and bindings rather than a copy of it.
//

import Foundation
import Metal
import simd

extension FoveatedUpscale {
    // MARK: - Shader parameters

    /// The block the stereo entry points read, from plain per-eye values.
    /// Eyes beyond `eyes.count` stay disabled.
    static func shaderParams(_ eyes: [EyeParams]) -> FoveatedUpscaleParams {
        func converted(_ eye: EyeParams) -> FoveatedUpscaleEyeParams {
            FoveatedUpscaleEyeParams(basis: eye.basis, factor: eye.factor, physicalSize: eye.physicalSize,
                                     viewportOrigin: eye.viewportOrigin, viewportSize: eye.viewportSize,
                                     lutStep: eye.lutStep, lutOffset: eye.lutOffset, lutCount: eye.lutCount,
                                     enabled: eye.enabled, colorEncoding: eye.colorEncoding)
        }
        func eye(_ index: Int) -> FoveatedUpscaleEyeParams {
            converted(index < eyes.count ? eyes[index] : .disabled)
        }
        return FoveatedUpscaleParams(eyes: (eye(0), eye(1)))
    }

    /// Binds what `vertexShader` / `fragmentShader` need to take their usual
    /// route. Both declare the upscale buffers unconditionally, so EVERY draw
    /// with them that is not a low-resolution scene pass calls this: the
    /// direct scene pass, the headset screenshot, the compositor tests.
    static func bindDisabled(to encoder: MTLRenderCommandEncoder) {
        var params = shaderParams([])
        let length = MemoryLayout<FoveatedUpscaleParams>.stride
        encoder.setVertexBytes(&params, length: length, index: BufferIndex.foveatedUpscaleParams.rawValue)
        encoder.setFragmentBytes(&params, length: length, index: BufferIndex.foveatedUpscaleParams.rawValue)
        // Never read while disabled; it only has to be a bound buffer.
        var table = SIMD4<Float>.zero
        encoder.setFragmentBytes(&table, length: MemoryLayout<SIMD4<Float>>.stride,
                                 index: BufferIndex.foveatedUpscaleLUT.rawValue)
    }

    // MARK: - Per-frame buffers

    /// One frame's shader parameters and tables, as bound to the scene pass.
    struct FrameBindings {
        let buffer: MTLBuffer
        /// Byte offset of the tables in `buffer`; table offsets in the
        /// parameters count floats from here.
        let tableOffset: Int
        let eyes: [EyeParams]
        let layouts: [LUTLayout]
        /// Per eye, the widest gap between neighbouring low-res fragments in
        /// logical pixels and the eye's viewport size, for `marchGuideSize`.
        let spacings: [(spacing: SIMD2<Double>, viewportSize: SIMD2<Double>)]

        /// The logical size to give `MarchGuide.beginStereoFrame` this frame
        /// in place of the view's own `width` × `height`.
        func marchGuideSize(width: Int, height: Int) -> (divisor: Int, width: Int, height: Int) {
            FoveatedUpscale.marchGuideSize(spacings: spacings, width: width, height: height)
        }

        /// The tables as written, for diagnostics and tests.
        var tables: UnsafeMutableBufferPointer<Float> {
            let count = (buffer.length - tableOffset) / MemoryLayout<Float>.stride
            return UnsafeMutableBufferPointer(
                start: buffer.contents().advanced(by: tableOffset).assumingMemoryBound(to: Float.self), count: count)
        }

        func bind(to encoder: MTLRenderCommandEncoder) {
            encoder.setVertexBuffer(buffer, offset: 0, index: BufferIndex.foveatedUpscaleParams.rawValue)
            encoder.setFragmentBuffer(buffer, offset: 0, index: BufferIndex.foveatedUpscaleParams.rawValue)
            encoder.setFragmentBuffer(buffer, offset: tableOffset, index: BufferIndex.foveatedUpscaleLUT.rawValue)
        }
    }

    /// Shared buffers for the parameters and tables, one per in-flight frame.
    ///
    /// A slot's buffer is rewritten every time the slot comes round, so the
    /// caller must not reuse a slot until the command buffer that read it has
    /// completed: the renderer's frame-slot pool gives exactly that. A slot
    /// that is too small is replaced; the encoder that bound the old buffer
    /// keeps it alive.
    final class ParameterRing {
        private let device: MTLDevice
        private var buffers: [MTLBuffer?]

        /// The tables start on a 256-byte boundary after the parameters,
        /// which satisfies every platform's buffer-offset alignment.
        private static let tableOffset = 256

        init(device: MTLDevice, slotCount: Int) {
            self.device = device
            buffers = Array(repeating: nil, count: max(1, slotCount))
        }

        /// Writes the parameters and tables of an upscale frame into `slot`.
        ///
        /// Nil when the plan is direct, a view has no map or no direction
        /// basis, or the buffer cannot be allocated: the frame must then be
        /// drawn direct, with `bindDisabled`.
        ///
        /// - Parameter matrices: per eye, the projection and model-view the
        ///   scene uniforms carry for that eye.
        func write(slot: Int, plan: FramePlan, inputs: Inputs,
                   matrices: [(projection: simd_float4x4, modelView: simd_float4x4)]) -> FrameBindings? {
            guard plan.path != .direct, plan.entry != nil, buffers.indices.contains(slot),
                  plan.eyes.count == inputs.eyes.count, matrices.count == inputs.eyes.count,
                  (1...maximumViewCount).contains(inputs.eyes.count) else { return nil }

            var layouts: [LUTLayout] = []
            var floatCount = 0
            for (eye, eyePlan) in zip(inputs.eyes, plan.eyes) {
                guard let map = eye.rateMap, eye.layer >= 0, eye.layer < map.layerCount else { return nil }
                let layout = lutLayout(map: map, physicalSize: eyePlan.physicalSize, baseOffset: floatCount)
                layouts.append(layout)
                floatCount += layout.floatCount
            }
            let length = Self.tableOffset + floatCount * MemoryLayout<Float>.stride
            guard let buffer = buffer(slot: slot, length: length) else { return nil }
            let floats = UnsafeMutableBufferPointer(
                start: buffer.contents().advanced(by: Self.tableOffset).assumingMemoryBound(to: Float.self),
                count: floatCount)

            var eyes: [EyeParams] = []
            var spacings: [(spacing: SIMD2<Double>, viewportSize: SIMD2<Double>)] = []
            for index in inputs.eyes.indices {
                let eye = inputs.eyes[index]
                guard let map = eye.rateMap,
                      let params = eyeParams(plan: plan, inputs: inputs, eye: index, lut: layouts[index],
                                             projection: matrices[index].projection,
                                             modelView: matrices[index].modelView) else { return nil }
                fillLUT(map: map, layer: eye.layer, physicalSize: plan.eyes[index].physicalSize,
                        layout: layouts[index], into: floats)
                eyes.append(params)
                spacings.append((worstFragmentSpacing(lut: UnsafeBufferPointer(floats), layout: layouts[index],
                                                      factor: plan.factor),
                                 SIMD2(eye.viewport.width, eye.viewport.height)))
            }
            var block = shaderParams(eyes)
            buffer.contents().copyMemory(from: &block, byteCount: MemoryLayout<FoveatedUpscaleParams>.stride)
            return FrameBindings(buffer: buffer, tableOffset: Self.tableOffset, eyes: eyes, layouts: layouts,
                                 spacings: spacings)
        }

        private func buffer(slot: Int, length: Int) -> MTLBuffer? {
            if let existing = buffers[slot], existing.length >= length { return existing }
            // Rounded up so a physical size that creeps a few knots does not
            // reallocate every time.
            let rounded = (length + 4095) / 4096 * 4096
            guard let made = device.makeBuffer(length: rounded, options: .storageModeShared) else { return nil }
            made.label = "Foveated Upscale Params \(slot)"
            buffers[slot] = made
            return made
        }
    }

    // MARK: - Low-resolution scene pass

    /// The low-resolution textures of the entry a frame renders through:
    /// arrays with one slice per view, indexed by eye.
    struct SceneTargets {
        var color: MTLTexture
        var depth: MTLTexture
    }

    /// MetalFX reads the frame's full input region even when each eye lands
    /// only a crop. Keep the same padding as a separately sized input texture
    /// and leave the pooled allocation's unused capacity out of the pass.
    static func scenePassSize(for plan: FramePlan) -> Size? {
        let input = plan.factorDenominator
        guard let entry = plan.entry, input.isPositive, input.fits(in: entry.contentSize) else { return nil }
        let size = Size(width: input.width + entry.pad, height: input.height + entry.pad)
        guard plan.eyes.allSatisfy({ $0.shadedSize.fits(in: size) }) else { return nil }
        return size
    }

    /// Encodes the scene pass of an upscale frame: the raymarch into the
    /// entry's low-resolution arrays, with NO rasterization rate map.
    ///
    /// `bindScene` receives the encoder to set what the scene draw needs and
    /// this function does not know: the scene pipeline state (the same one
    /// the direct path uses), the uniforms, the bench counters, the march
    /// guide, and the proxy mesh's vertex buffers, which stay bound because
    /// `vertexShader` still declares its stage-in. Everything that differs
    /// from the direct pass is set here, after `bindScene`, so it cannot be
    /// overridden: one viewport over the whole texture and a scissor per eye,
    /// no culling (one triangle replaces the inside-out proxy), the upscale
    /// parameters and tables, and a three-vertex draw.
    ///
    /// Colour is stored in the entry format's `ColorEncoding` (the shader
    /// reads it from the parameters, the clear colour is encoded here);
    /// `clearColor` is given as the direct pass has it. Only
    /// `FoveatedUpscaleLanding` and the scalers read these textures.
    ///
    /// Clear and store the padded input for both slices. This keeps any
    /// texels beyond an eye's scissor that the scaler can reach at the
    /// clear colour (alpha 0 under passthrough).
    ///
    /// Returns false, having encoded nothing, if the plan is not an upscale
    /// plan for these targets.
    static func encodeScenePass(commandBuffer: MTLCommandBuffer, plan: FramePlan, targets: SceneTargets,
                                bindings: FrameBindings, clearColor: MTLClearColor, clearDepth: Double,
                                depthState: MTLDepthStencilState, label: String = "Foveated Upscale Scene",
                                bindScene: (MTLRenderCommandEncoder) -> Void) -> Bool {
        guard plan.path != .direct, let entry = plan.entry, let size = scenePassSize(for: plan),
              (1...maximumViewCount).contains(plan.eyes.count), plan.eyes.count == entry.viewCount,
              bindings.eyes.count == plan.eyes.count,
              Size(width: targets.color.width, height: targets.color.height) == entry.lowResolutionSize,
              Size(width: targets.depth.width, height: targets.depth.height) == entry.lowResolutionSize,
              targets.color.arrayLength >= entry.viewCount, targets.depth.arrayLength >= entry.viewCount else {
            return false
        }
        let viewCount = plan.eyes.count
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = targets.color
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = encoded(clearColor, colorEncoding(for: entry.colorFormat))
        pass.depthAttachment.texture = targets.depth
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.storeAction = .store
        pass.depthAttachment.clearDepth = clearDepth
        pass.renderTargetArrayLength = viewCount
        pass.renderTargetWidth = size.width
        pass.renderTargetHeight = size.height
        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else { return false }
        encoder.label = label
        bindScene(encoder)
        encoder.setDepthStencilState(depthState)
        encoder.setCullMode(.none)
        encoder.setViewports(Array(repeating: plan.lowResolutionViewport, count: viewCount))
        encoder.setScissorRects(plan.eyes.map(\.scissor))
        if viewCount > 1 {
            // Eye e draws into slice e through viewport and scissor e, as the
            // direct pass does.
            var mappings = (0..<viewCount).map {
                MTLVertexAmplificationViewMapping(viewportArrayIndexOffset: UInt32($0),
                                                  renderTargetArrayIndexOffset: UInt32($0))
            }
            encoder.setVertexAmplificationCount(viewCount, viewMappings: &mappings)
        }
        bindings.bind(to: encoder)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        return true
    }
}
