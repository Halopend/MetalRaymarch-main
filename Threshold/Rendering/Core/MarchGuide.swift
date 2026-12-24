import Foundation
import Metal
import os
import simd

/// Frame-to-frame warm start for the march (shader side:
/// `Shaders/Temporal/MarchGuide.h`, which explains the scheme).
///
/// Owns two buffers that swap roles every frame: the fragment shader fills
/// level 0 of one with how far each cell's rays travelled through open space, a
/// compute pass reduces it into a min pyramid, and the next frame reads it to
/// start its rays there. This type decides, per frame, whether the previous
/// pyramid may be read at all: only when both frames marched the same geometry
/// (`sameGeometry`).
///
/// The Mac/iPad viewport uses one pyramid indexed by pixel (`beginFrame`). The
/// visionOS compositor uses one pyramid per eye, indexed by ray direction
/// (`beginStereoFrame`); both eyes share each buffer.
///
/// Not thread-safe: used from the render thread only.
final class MarchGuide {
    /// Benchmark switch, `THRESHOLD_BENCHMARK_MARCH_GUIDE` (on a headset, set
    /// it in the Xcode scheme's environment):
    /// unset = normal; `0` = keep recording but never read (every ray starts
    /// cold); `capture` = normal, and PNG captures are warm too (they are cold
    /// by default so the perf gate's image does not depend on frame history);
    /// `off` = compositor pipelines are built without the guide at all (the
    /// shader of before the guide existed; the viewport ignores this value).
    /// THRESHOLD_BENCHMARK_GUIDE_GROUP=WxH: threads per threadgroup of the
    /// reduction, for sizing sweeps. Unset = the pipeline's execution width by
    /// the rows that fill its largest group.
    private static let benchmarkGroup: (width: Int, height: Int)? = {
        guard let text = ProcessInfo.processInfo.environment["THRESHOLD_BENCHMARK_GUIDE_GROUP"] else { return nil }
        let parts = text.split(separator: "x").compactMap { Int($0) }
        guard parts.count == 2, parts[0] > 0, parts[1] > 0 else { return nil }
        return (parts[0], parts[1])
    }()
    private static let benchmarkMode = ProcessInfo.processInfo.environment["THRESHOLD_BENCHMARK_MARCH_GUIDE"]
    static let readsAllowed = benchmarkMode != "0"
    static let warmCaptures = benchmarkMode == "capture"
    static let compositorEnabled = benchmarkMode != "off"

    /// Whether rays may skip the stretch the last frame found open. Not while
    /// the scene's atmosphere needs the whole step count (Full Step Glow), and
    /// not under spherical inversion, which bends the eye rays per pixel, so a
    /// ray's direction no longer identifies the cell it wrote.
    static func allowsSkip(_ uniforms: Uniforms) -> Bool {
        uniforms.atmosphereEffect.fullSteps == 0 && uniforms.sphericalInversionMode == 0
    }

    /// Words after each pyramid: the camera clearance, then the overflow flag.
    private static let trailingWords = 2

    private struct WrittenEye {
        let viewProjection: simd_float4x4
        let cameraPosition: SIMD3<Float>
        let uniforms: Uniforms
    }

    private struct WrittenFrame {
        let left: WrittenEye
        /// Second eye of a stereo frame.
        let right: WrittenEye?
        let extentCells: SIMD2<Float>
    }

    private let device: MTLDevice
    /// False on the iOS Simulator's Metal device, where `dispatchThreads`
    /// with a partial threadgroup is a validation failure.
    private let supportsNonUniformThreadgroups: Bool
    /// Pyramids per buffer.
    private let eyeCapacity: Int
    /// Compiled off the render thread; reads stay off until it lands.
    private let reducePipelineSlot = OSAllocatedUnfairLock<MTLComputePipelineState?>(uncheckedState: nil)
    private let clearPipelineSlot = OSAllocatedUnfairLock<MTLComputePipelineState?>(uncheckedState: nil)
    private var buffers: [MTLBuffer] = []
    /// Bumped by every `allocate`, so a stale `preCleared` can never match new buffers.
    private var bufferGeneration = 0
    /// The last `encodeReduce` also reset this buffer's first `eyes` pyramids
    /// (in the same command buffer, after this frame read it). `encodeClear`
    /// then skips its blit encoder, whose driver setup was a measurable share
    /// of the main thread's frame. Nil = the next `encodeClear` must blit.
    private var preCleared: (generation: Int, index: Int, eyes: Int)?
    private var writeIndex = 0
    private var sideX = 0
    private var sideY = 0
    private var levelCount = 0
    private var pyramidWords = 0
    private var targetWidth = 0
    private var targetHeight = 0
    /// Pyramids this frame writes, and whether unwritten cells poison the
    /// reduction (compositor) or are ignored (viewport padding).
    private var activeEyes = 1
    private var holesPoison = false
    /// The frame whose pyramid sits in the read buffer; nil = nothing usable.
    private var written: WrittenFrame?
    private var pending: WrittenFrame?

    /// `eyeCount`: 1 for the viewport, 2 for the compositor.
    init(device: MTLDevice, eyeCount: Int = 1) {
        self.device = device
        supportsNonUniformThreadgroups = device.supportsFamily(.apple4) || device.supportsFamily(.mac2)
        self.eyeCapacity = max(1, eyeCount)
        DispatchQueue.global(qos: .utility).async { [reducePipelineSlot, clearPipelineSlot] in
            guard let library = MetalLibraryCache.bundledDefaultLibrary(device: device) else { return }
            if let function = library.makeFunction(name: "marchGuideReduce"),
               let pipeline = try? device.makeComputePipelineState(function: function) {
                reducePipelineSlot.withLockUnchecked { $0 = pipeline }
            }
            // Optional: without it every frame clears with a blit, as before.
            if let function = library.makeFunction(name: "marchGuideClear"),
               let pipeline = try? device.makeComputePipelineState(function: function) {
                clearPipelineSlot.withLockUnchecked { $0 = pipeline }
            }
        }
    }

    /// Pipelines call this so their entry point takes the guide buffers; every
    /// pass drawn with such a pipeline must go through `bind`.
    static func bake(into constants: MTLFunctionConstantValues) {
        var enabled = true
        constants.setConstantValue(&enabled, type: .bool, index: FunctionConstantIndex.marchGuide.rawValue)
    }

    /// Word offset of pyramid level `level` (matches `marchGuideLevelOffset`).
    static func levelOffset(sideX: Int, sideY: Int, level: Int) -> Int {
        4 * (sideX * sideY - (sideX >> level) * (sideY >> level)) / 3
    }

    /// Words from one eye's pyramid to the next in a buffer.
    private var eyeWords: Int { pyramidWords + Self.trailingWords }

    // MARK: - Viewport (one pyramid, indexed by pixel)

    /// Chooses this frame's read/write pyramids. Call once per raymarch pass,
    /// before the render encoder is created; follow with `encodeClear`, `bind`,
    /// the draw, then `encodeReduce`.
    func beginFrame(uniforms: Uniforms, width: Int, height: Int) -> MarchGuideParams {
        ensureBuffers(width: width, height: height)
        activeEyes = 1
        holesPoison = false

        let viewProjection = uniforms.projectionMatrix * uniforms.modelViewMatrix
        let cameraPosition = (uniforms.inverseModelViewMatrix * SIMD4<Float>(0, 0, 0, 1)).xyz
        let cellSize = Float(1 << Int(kMarchGuideCellShift))
        let extentCells = SIMD2<Float>(Float(width), Float(height)) / cellSize
        pending = WrittenFrame(left: WrittenEye(viewProjection: viewProjection,
                                                cameraPosition: cameraPosition,
                                                uniforms: uniforms),
                               right: nil,
                               extentCells: extentCells)

        var params = baseParams(extentCells: extentCells)

        guard Self.readsAllowed, !buffers.isEmpty,
              Self.allowsSkip(uniforms),
              let written, written.right == nil,
              Self.sameGeometry(written.left.uniforms, uniforms),
              Self.bandCovers(recorded: written.left.uniforms, reading: uniforms) else {
            return params
        }

        // Level-0 cells crossed per radian of ray direction. On screen a
        // direction change of dθ moves a point by sec²θ·dθ in tangent units, so
        // the frustum corner is the worst case.
        let projection = uniforms.projectionMatrix
        let tanHalfX = 1.0 / max(abs(projection.columns.0.x), 1e-6)
        let tanHalfY = 1.0 / max(abs(projection.columns.1.y), 1e-6)
        let cellsPerTangent = max(written.extentCells.x / (2 * tanHalfX), written.extentCells.y / (2 * tanHalfY))
        params.cellsPerRadian = cellsPerTangent * (1 + tanHalfX * tanHalfX + tanHalfY * tanHalfY)
        params.cellsPerTangent = cellsPerTangent
        params.tangentMap = Self.tangentMap(projection: written.left.uniforms.projectionMatrix)
        params.previousViewProjection = written.left.viewProjection
        params.previousCameraPosition = written.left.cameraPosition
        params.extentCells = written.extentCells
        params.readEnabled = 1
        return params
    }

    func bind(to encoder: MTLRenderCommandEncoder, params: MarchGuideParams) {
        guard !buffers.isEmpty else { return }
        var params = params
        encoder.setFragmentBytes(&params, length: MemoryLayout<MarchGuideParams>.stride,
                                 index: BufferIndex.marchGuideParams.rawValue)
        bindBuffers(to: encoder)
    }

    // MARK: - Compositor (one pyramid per eye, indexed by ray direction)

    /// Level-0 grid for a logical view of `width` × `height` pixels: cells of at
    /// most 4 × 4 pixels on a power-of-two grid that spans the whole view, so
    /// the grid only changes when the view crosses a power of two.
    static func stereoGridSide(viewportWidth width: Int, viewportHeight height: Int) -> (x: Int, y: Int) {
        let shift = Int(kMarchGuideCellShift)
        return (nextPowerOfTwo(max(1, (width + (1 << shift) - 1) >> shift)),
                nextPowerOfTwo(max(1, (height + (1 << shift) - 1) >> shift)))
    }

    /// Level-0 cells crossed per radian of ray direction, worst case over an
    /// off-centre frustum (`beginFrame` has the centred form).
    static func stereoCellsPerRadian(projection: simd_float4x4, sideX: Int, sideY: Int) -> Float {
        let scaleX = max(abs(projection.columns.0.x), 1e-6)
        let scaleY = max(abs(projection.columns.1.y), 1e-6)
        let tanMaxX = (1 + abs(projection.columns.2.x)) / scaleX
        let tanMaxY = (1 + abs(projection.columns.2.y)) / scaleY
        let cellsPerTangent = max(Float(sideX) * scaleX / 2, Float(sideY) * scaleY / 2)
        return cellsPerTangent * (1 + tanMaxX * tanMaxX + tanMaxY * tanMaxY)
    }

    /// Maps a direction's NDC position to its view-plane tangent
    /// (`ndc.xy * .xy + .zw`): clip.x = P00·x + P20·z and clip.w = -z, so
    /// x / -z = (ndc.x + P20) / P00, and the same in y.
    static func tangentMap(projection: simd_float4x4) -> SIMD4<Float> {
        let scaleX = projection.columns.0.x, scaleY = projection.columns.1.y
        guard abs(scaleX) > 1e-6, abs(scaleY) > 1e-6 else { return .zero }
        return SIMD4<Float>(1 / scaleX, 1 / scaleY, projection.columns.2.x / scaleX, projection.columns.2.y / scaleY)
    }

    /// Compositor form of `beginFrame`: `eyes` holds the frame's per-eye
    /// uniforms (`eyeCount` of them), the viewport is one eye's logical size.
    /// Follow with `encodeClear`, `bind`, the draw, then `encodeReduce`.
    func beginStereoFrame(eyes: UniformsArray, eyeCount: Int,
                          viewportWidth: Int, viewportHeight: Int) -> MarchGuideStereoParams {
        let side = Self.stereoGridSide(viewportWidth: viewportWidth, viewportHeight: viewportHeight)
        ensureGrid(sideX: side.x, sideY: side.y)
        activeEyes = min(max(1, eyeCount), eyeCapacity, 2)
        holesPoison = true

        let extentCells = SIMD2<Float>(Float(sideX), Float(sideY))
        func eye(_ uniforms: Uniforms) -> WrittenEye {
            WrittenEye(viewProjection: uniforms.projectionMatrix * uniforms.modelViewMatrix,
                       cameraPosition: (uniforms.inverseModelViewMatrix * SIMD4<Float>(0, 0, 0, 1)).xyz,
                       uniforms: uniforms)
        }
        let frame = WrittenFrame(left: eye(eyes.uniforms.0),
                                 right: activeEyes > 1 ? eye(eyes.uniforms.1) : nil,
                                 extentCells: extentCells)
        pending = frame

        // The hand field is not compared: the shader bounds, per ray, what may
        // be read and recorded around the hands (marchGuideHandLimits).
        let previous: WrittenFrame? = {
            guard Self.readsAllowed, !buffers.isEmpty, let written,
                  (written.right == nil) == (frame.right == nil) else { return nil }
            func readable(_ then: WrittenEye, _ now: WrittenEye) -> Bool {
                Self.allowsSkip(now.uniforms)
                    && Self.sameGeometry(then.uniforms, now.uniforms, ignoringHands: true)
                    && Self.bandCovers(recorded: then.uniforms, reading: now.uniforms)
            }
            guard readable(written.left, frame.left) else { return nil }
            if let then = written.right, let now = frame.right, !readable(then, now) { return nil }
            return written
        }()

        func params(index: Int, now: WrittenEye, then: WrittenEye?) -> MarchGuideEyeParams {
            var eye = MarchGuideEyeParams()
            eye.guide = baseParams(extentCells: extentCells)
            eye.viewProjection = now.viewProjection
            let projection = now.uniforms.projectionMatrix
            eye.tangentPerCell = SIMD2<Float>(2 / (Float(sideX) * max(abs(projection.columns.0.x), 1e-6)),
                                              2 / (Float(sideY) * max(abs(projection.columns.1.y), 1e-6)))
            eye.cellsOffset = UInt32(index * eyeWords)
            eye.overflowOffset = UInt32(pyramidWords + 1)
            if let then {
                let projection = then.uniforms.projectionMatrix
                eye.guide.cellsPerRadian = Self.stereoCellsPerRadian(projection: projection, sideX: sideX, sideY: sideY)
                eye.guide.cellsPerTangent = max(Float(sideX) * abs(projection.columns.0.x),
                                                Float(sideY) * abs(projection.columns.1.y)) / 2
                eye.guide.tangentMap = Self.tangentMap(projection: projection)
                eye.guide.previousViewProjection = then.viewProjection
                eye.guide.previousCameraPosition = then.cameraPosition
                eye.guide.readEnabled = 1
            }
            return eye
        }
        var stereo = MarchGuideStereoParams()
        stereo.eyes.0 = params(index: 0, now: frame.left, then: previous?.left)
        // With one view the second slot is never indexed; it mirrors the first.
        stereo.eyes.1 = frame.right.map { params(index: 1, now: $0, then: previous?.right) } ?? stereo.eyes.0
        return stereo
    }

    func bind(to encoder: MTLRenderCommandEncoder, params: MarchGuideStereoParams) {
        guard !buffers.isEmpty else { return }
        var params = params
        encoder.setFragmentBytes(&params, length: MemoryLayout<MarchGuideStereoParams>.stride,
                                 index: BufferIndex.marchGuideParams.rawValue)
        bindBuffers(to: encoder)
    }

    // MARK: - Shared encoding

    /// Resets level 0, the camera clearance and the overflow flag of every
    /// pyramid this frame writes to "no data".
    func encodeClear(commandBuffer: MTLCommandBuffer) {
        let cleared = preCleared
        preCleared = nil
        if let cleared, cleared.generation == bufferGeneration, cleared.index == writeIndex,
           cleared.eyes >= activeEyes, !buffers.isEmpty {
            return
        }
        guard !buffers.isEmpty, let blit = commandBuffer.makeBlitCommandEncoder() else { return }
        blit.label = "March Guide Clear"
        let word = MemoryLayout<UInt32>.stride
        for eye in 0..<activeEyes {
            let base = eye * eyeWords
            blit.fill(buffer: buffers[writeIndex], range: (base * word)..<((base + sideX * sideY) * word), value: 0xff)
            blit.fill(buffer: buffers[writeIndex],
                      range: ((base + pyramidWords) * word)..<((base + eyeWords) * word), value: 0xff)
        }
        blit.endEncoding()
    }

    private func bindBuffers(to encoder: MTLRenderCommandEncoder) {
        encoder.setFragmentBuffer(buffers[1 - writeIndex], offset: 0, index: BufferIndex.marchGuideRead.rawValue)
        encoder.setFragmentBuffer(buffers[writeIndex], offset: 0, index: BufferIndex.marchGuideWrite.rawValue)
    }

    /// Reduces the level 0 the draw just filled into the full pyramid and makes
    /// it the next frame's read pyramid. If the command buffer is then dropped
    /// instead of committed, call `invalidate`.
    func encodeReduce(commandBuffer: MTLCommandBuffer) {
        guard let reducePipeline = reducePipelineSlot.withLockUnchecked({ $0 }),
              !buffers.isEmpty, let pending,
              let compute = commandBuffer.makeComputeCommandEncoder() else {
            written = nil
            preCleared = nil
            return
        }
        compute.label = "March Guide Reduce"
        compute.setComputePipelineState(reducePipeline)
        compute.setBuffer(buffers[writeIndex], offset: 0, index: 0)
        let groupWidth = Self.benchmarkGroup?.width ?? reducePipeline.threadExecutionWidth
        let groupHeight = Self.benchmarkGroup?.height
            ?? max(1, reducePipeline.maxTotalThreadsPerThreadgroup / groupWidth)
        for eye in 0..<activeEyes {
            let base = eye * eyeWords
            for level in 1..<levelCount {
                var reduce = MarchGuideReduceParams()
                reduce.sourceOffset = UInt32(base + Self.levelOffset(sideX: sideX, sideY: sideY, level: level - 1))
                reduce.destinationOffset = UInt32(base + Self.levelOffset(sideX: sideX, sideY: sideY, level: level))
                reduce.destinationSideX = UInt32(sideX >> level)
                reduce.destinationSideY = UInt32(sideY >> level)
                reduce.holesPoison = holesPoison ? 1 : 0
                compute.setBytes(&reduce, length: MemoryLayout<MarchGuideReduceParams>.stride, index: 1)
                let width = sideX >> level, height = sideY >> level
                let group = MTLSize(width: groupWidth, height: groupHeight, depth: 1)
                if supportsNonUniformThreadgroups {
                    compute.dispatchThreads(MTLSize(width: width, height: height, depth: 1),
                                            threadsPerThreadgroup: group)
                } else {
                    // The kernel skips threads past the destination side.
                    compute.dispatchThreadgroups(MTLSize(width: (width + groupWidth - 1) / groupWidth,
                                                         height: (height + groupHeight - 1) / groupHeight,
                                                         depth: 1),
                                                 threadsPerThreadgroup: group)
                }
            }
        }
        // Clear the buffer this frame read, which the next frame writes, with
        // the same ranges and value as `encodeClear`'s blit. Encoded after this
        // command buffer's draw read it; the queue and hazard tracking order it
        // before the next frame's draw writes it.
        preCleared = nil
        let readIndex = 1 - writeIndex
        if let clearPipeline = clearPipelineSlot.withLockUnchecked({ $0 }) {
            compute.setComputePipelineState(clearPipeline)
            compute.setBuffer(buffers[readIndex], offset: 0, index: 0)
            let width = clearPipeline.threadExecutionWidth
            func clear(from offset: Int, count: Int) {
                var range = SIMD2<UInt32>(UInt32(offset), UInt32(count))
                compute.setBytes(&range, length: MemoryLayout<SIMD2<UInt32>>.stride, index: 1)
                let group = MTLSize(width: width, height: 1, depth: 1)
                if supportsNonUniformThreadgroups {
                    compute.dispatchThreads(MTLSize(width: count, height: 1, depth: 1), threadsPerThreadgroup: group)
                } else {
                    // The kernel skips threads past the range.
                    compute.dispatchThreadgroups(MTLSize(width: (count + width - 1) / width, height: 1, depth: 1),
                                                 threadsPerThreadgroup: group)
                }
            }
            for eye in 0..<activeEyes {
                let base = eye * eyeWords
                clear(from: base, count: sideX * sideY)
                clear(from: base + pyramidWords, count: Self.trailingWords)
            }
            preCleared = (bufferGeneration, readIndex, activeEyes)
        }
        compute.endEncoding()
        written = pending
        self.pending = nil
        writeIndex = 1 - writeIndex
    }

    /// Forget the previous frame (the next frame starts every ray cold). Also
    /// forgets the pre-clear: the command buffer that encoded it may be dropped
    /// or have failed, so the next frame clears with its own blit.
    func invalidate() {
        written = nil
        preCleared = nil
    }

    private func baseParams(extentCells: SIMD2<Float>) -> MarchGuideParams {
        var params = MarchGuideParams()
        params.sideX = UInt32(sideX)
        params.sideY = UInt32(sideY)
        params.levelCount = UInt32(levelCount)
        params.cameraClearanceOffset = UInt32(pyramidWords)
        params.extentCells = extentCells
        params.previousViewProjection = matrix_identity_float4x4
        return params
    }

    private func ensureBuffers(width: Int, height: Int) {
        guard width != targetWidth || height != targetHeight || buffers.isEmpty else { return }
        targetWidth = width
        targetHeight = height
        written = nil
        let shift = Int(kMarchGuideCellShift)
        let cellsX = max(1, (width + (1 << shift) - 1) >> shift)
        let cellsY = max(1, (height + (1 << shift) - 1) >> shift)
        ensureGrid(sideX: Self.nextPowerOfTwo(cellsX), sideY: Self.nextPowerOfTwo(cellsY))
    }

    private func ensureGrid(sideX newSideX: Int, sideY newSideY: Int) {
        guard newSideX != sideX || newSideY != sideY || buffers.isEmpty else { return }
        written = nil
        // Pipelines that bake the guide need both buffers bound, so an
        // allocation failure falls back to a one-cell pyramid (which only ever
        // carries the camera clearance) instead of leaving them unbound.
        if !allocate(sideX: newSideX, sideY: newSideY) { _ = allocate(sideX: 1, sideY: 1) }
    }

    private func allocate(sideX newSideX: Int, sideY newSideY: Int) -> Bool {
        // Levels stop while both sides still have at least one cell.
        let levels = min(newSideX.trailingZeroBitCount, newSideY.trailingZeroBitCount) + 1
        let words = Self.levelOffset(sideX: newSideX, sideY: newSideY, level: levels)
        let length = eyeCapacity * (words + Self.trailingWords) * MemoryLayout<UInt32>.stride
        let allocated: [MTLBuffer] = (0..<2).compactMap { index in
            let buffer = device.makeBuffer(length: length, options: .storageModePrivate)
            buffer?.label = "March Guide \(index)"
            return buffer
        }
        guard allocated.count == 2 else { return false }
        buffers = allocated
        bufferGeneration &+= 1
        preCleared = nil
        sideX = newSideX
        sideY = newSideY
        levelCount = levels
        pyramidWords = words
        writeIndex = 0
        return true
    }

    private static func nextPowerOfTwo(_ value: Int) -> Int {
        var side = 1
        while side < value { side <<= 1 }
        return side
    }

    /// `Uniforms` fields that shape the distance field (in model space, where
    /// the march runs). Two frames that agree on all of them marched the same
    /// geometry, whatever the camera, time, march tuning, shading or colour did.
    static let geometryFields: Set<String> = [
        "minDistance", "fractalScale", "fractalIterations", "foldingLimit", "sphereRadius",
        "safetyBubbleRadius", "safetyBubbleEnabled", "safetyBubbleShape", "safetyBubbleFadeEnabled",
        "safetyBubbleFadeWidth", "safetyBubbleStrength", "handField", "fractalType",
        "sphericalInversionMode", "sphericalInversionRadius", "sphereProjectionBlend", "sphereProjectionRadius",
        "spaceWarpStrength", "spaceWarpParam1", "spaceWarpParam2", "spaceWarpParam3", "spaceWarpAxis",
        "spaceWarpStack", "boundingSphereRadius", "formulaParams", "precomputedFractal",
        "boundingShapeType", "boundToSpaceMode", "boundSpaceSize", "modelToBoundSpaceMatrix",
        "sceneFields", "boundingShapeCenter",
    ]

    /// Every other `Uniforms` field: none of them can move a surface.
    /// `MarchGuideTests` fails when a field is in neither set, so a new uniform
    /// has to be classified before the guide can silently ignore it.
    static let nonGeometryFields: Set<String> = [
        "projectionMatrix", "modelViewMatrix", "inverseModelViewMatrix", "time", "maxRaySteps",
        "maxViewDistance", "marchEpsilonScale", "colorMix", "glowIntensity", "colorIterations", "limitFlash",
        "lightingSoftness", "stepMultiplier", "smartAdvanceEnabled", "coneMarchScale", "coneCoverageAAEnabled",
        "shadowsEnabled", "benchCollectSteps", "pixelFootprintPerDist",
        "floorPlane", "floorCenterRadius",
        "surfaceEffect", "precomputedLighting", "precomputedAudio", "precomputedFog", "colorScheme",
        "benchAblate", "passthroughBackground", "boundingFogEnabled", "boundingShadowDepth",
        "boundAmbientStrength", "atmosphereEffect", "foldSeams", "marchHeatmapEnabled",
    ]

    /// True when `a` and `b` agree on every field in `geometryFields`. Compared
    /// field by field: the struct's padding bytes are not stable between copies.
    /// `ignoringHands` leaves `handField` out, for the compositor, where the
    /// shader bounds the hands' influence per ray instead.
    static func sameGeometry(_ a: Uniforms, _ b: Uniforms, ignoringHands: Bool = false) -> Bool {
        a.minDistance == b.minDistance
            && a.fractalScale == b.fractalScale
            && a.fractalIterations == b.fractalIterations
            && a.foldingLimit == b.foldingLimit
            && a.sphereRadius == b.sphereRadius
            && a.safetyBubbleRadius == b.safetyBubbleRadius
            && a.safetyBubbleEnabled == b.safetyBubbleEnabled
            && a.safetyBubbleShape == b.safetyBubbleShape
            && a.safetyBubbleFadeEnabled == b.safetyBubbleFadeEnabled
            && a.safetyBubbleFadeWidth == b.safetyBubbleFadeWidth
            && a.safetyBubbleStrength == b.safetyBubbleStrength
            && (ignoringHands || sameBytes(a.handField, b.handField))
            && a.fractalType == b.fractalType
            && a.sphericalInversionMode == b.sphericalInversionMode
            && a.sphericalInversionRadius == b.sphericalInversionRadius
            && a.sphereProjectionBlend == b.sphereProjectionBlend
            && a.sphereProjectionRadius == b.sphereProjectionRadius
            && a.spaceWarpStrength == b.spaceWarpStrength
            && a.spaceWarpParam1 == b.spaceWarpParam1
            && a.spaceWarpParam2 == b.spaceWarpParam2
            && a.spaceWarpParam3 == b.spaceWarpParam3
            && a.spaceWarpAxis == b.spaceWarpAxis
            && sameBytes(a.spaceWarpStack, b.spaceWarpStack)
            && a.boundingSphereRadius == b.boundingSphereRadius
            && sameBytes(a.formulaParams.params, b.formulaParams.params)
            && a.formulaParams.rotMatrix1 == b.formulaParams.rotMatrix1
            && a.formulaParams.rotMatrix2 == b.formulaParams.rotMatrix2
            && a.formulaParams.rotationFlags == b.formulaParams.rotationFlags
            && sameBytes(a.precomputedFractal, b.precomputedFractal)
            && a.boundingShapeType == b.boundingShapeType
            && a.boundToSpaceMode == b.boundToSpaceMode
            // The room is fixed in the world, so its model-space matrix follows
            // every camera move; it only clips anything while the mode is on.
            && (a.boundToSpaceMode == 0
                || (a.boundSpaceSize == b.boundSpaceSize && a.modelToBoundSpaceMatrix == b.modelToBoundSpaceMatrix))
            && sameBytes(a.sceneFields.scenePrimitives, b.sceneFields.scenePrimitives)
            && a.sceneFields.scenePrimitiveCount == b.sceneFields.scenePrimitiveCount
            && a.sceneFields.primitiveRepeatCount == b.sceneFields.primitiveRepeatCount
            && sameBytes(a.sceneFields.primitiveRepeats, b.sceneFields.primitiveRepeats)
            && a.boundingShapeCenter == b.boundingShapeCenter
    }

    /// The guide band only keeps its glow floor while glow is on (see MARCH
    /// GUIDE BAND in SceneRaymarch.h). A frame recorded with glow off stops its
    /// open stretches closer to surfaces than a frame with glow on may skip to.
    static func bandCovers(recorded: Uniforms, reading: Uniforms) -> Bool {
        recorded.glowIntensity > 0 || reading.glowIntensity <= 0
    }

    /// Byte comparison, for the nested blocks that have no padding
    /// (all-scalar or all-`float4` layouts, and homogeneous tuples).
    private static func sameBytes<T>(_ a: T, _ b: T) -> Bool {
        withUnsafeBytes(of: a) { lhs in
            withUnsafeBytes(of: b) { rhs in
                memcmp(lhs.baseAddress!, rhs.baseAddress!, lhs.count) == 0
            }
        }
    }
}

private extension SIMD4 where Scalar == Float {
    var xyz: SIMD3<Float> { SIMD3(x, y, z) }
}
