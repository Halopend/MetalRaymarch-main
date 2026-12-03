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
    /// cold); `always` = keep recording through morphs, with normal reads;
    /// `capture` = normal, and PNG captures are warm too (they are cold
    /// by default so the perf gate's image does not depend on frame history);
    /// `off` = compositor pipelines are built without the guide at all (the
    /// shader of before the guide existed; the viewport ignores this value).
    private static let benchmarkMode = ProcessInfo.processInfo.environment["THRESHOLD_BENCHMARK_MARCH_GUIDE"]
    static let readsAllowed = benchmarkMode != "0"
    static let warmCaptures = benchmarkMode == "capture"
    static let compositorEnabled = benchmarkMode != "off"
    private static let alwaysRecord = benchmarkMode == "0" || benchmarkMode == "always"

    /// Words after each pyramid: the camera clearance, then the overflow flag.
    private static let trailingWords = 2

    private struct WrittenEye {
        let uniforms: Uniforms
        var viewProjection: simd_float4x4 { uniforms.projectionMatrix * uniforms.modelViewMatrix }
        var cameraPosition: SIMD3<Float> { uniforms.inverseModelViewMatrix.columns.3.xyz }
    }

    private struct WrittenFrame {
        // Custom shader code and baked iteration counts can change the distance
        // field without changing Uniforms. Keep the actual draw pipeline alive
        // until the next comparison so its identity cannot be recycled.
        let pipeline: MTLRenderPipelineState?
        let left: WrittenEye
        /// Second eye of a stereo frame.
        let right: WrittenEye?
        let extentCells: SIMD2<Float>
    }

    private let device: MTLDevice
    /// Pyramids per buffer.
    private let eyeCapacity: Int
    /// Compiled off the render thread; reads stay off until it lands.
    private let reducePipelineSlot = OSAllocatedUnfairLock<MTLComputePipelineState?>(uncheckedState: nil)
    private var buffers: [MTLBuffer] = []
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
    /// Most recent observation, including frames that never wrote a pyramid.
    private var lastFrame: WrittenFrame?
    private var geometryChangedLastFrame = false
    private var historyAvailable = false
    private(set) var isRecording = false

    /// `eyeCount`: 1 for the viewport, 2 for the compositor.
    init(device: MTLDevice, eyeCount: Int = 1) {
        self.device = device
        self.eyeCapacity = max(1, eyeCount)
        DispatchQueue.global(qos: .utility).async { [reducePipelineSlot] in
            guard let library = MetalLibraryCache.bundledDefaultLibrary(device: device),
                  let function = library.makeFunction(name: "marchGuideReduce"),
                  let pipeline = try? device.makeComputePipelineState(function: function) else { return }
            reducePipelineSlot.withLockUnchecked { $0 = pipeline }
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
    func beginFrame(uniforms: Uniforms, pipeline: MTLRenderPipelineState?, width: Int, height: Int) -> MarchGuideParams {
        ensureBuffers(width: width, height: height)
        activeEyes = 1
        holesPoison = false

        let cellSize = Float(1 << Int(kMarchGuideCellShift))
        let extentCells = SIMD2<Float>(Float(width), Float(height)) / cellSize
        let frame = WrittenFrame(pipeline: pipeline, left: WrittenEye(uniforms: uniforms),
                                 right: nil,
                                 extentCells: extentCells)
        let previous = beginRecording(frame, ignoringHands: false)
        guard isRecording else { return MarchGuideParams() }

        var params = baseParams(extentCells: extentCells)

        guard let written = previous else { return params }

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
    func beginStereoFrame(eyes: UniformsArray, pipeline: MTLRenderPipelineState, eyeCount: Int,
                          viewportWidth: Int, viewportHeight: Int) -> MarchGuideStereoParams {
        let side = Self.stereoGridSide(viewportWidth: viewportWidth, viewportHeight: viewportHeight)
        ensureGrid(sideX: side.x, sideY: side.y)
        activeEyes = min(max(1, eyeCount), eyeCapacity, 2)
        holesPoison = true

        let extentCells = SIMD2<Float>(Float(sideX), Float(sideY))
        let frame = WrittenFrame(pipeline: pipeline, left: WrittenEye(uniforms: eyes.uniforms.0),
                                 right: activeEyes > 1 ? WrittenEye(uniforms: eyes.uniforms.1) : nil,
                                 extentCells: extentCells)
        // The compositor shader bounds hand influence independently on each ray.
        let previous = beginRecording(frame, ignoringHands: true)
        guard isRecording else { return MarchGuideStereoParams() }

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

    /// Record isolated edits immediately. When geometry changes on consecutive
    /// frames, stop building pyramids until two observations agree. That first
    /// stable frame starts cold and primes the next frame's read buffer.
    private func beginRecording(_ frame: WrittenFrame, ignoringHands: Bool) -> WrittenFrame? {
        let previous = lastFrame
        let hadHistory = historyAvailable
        lastFrame = frame
        historyAvailable = false

        guard let previous, (previous.right == nil) == (frame.right == nil) else {
            geometryChangedLastFrame = false
            isRecording = !buffers.isEmpty
            return nil
        }
        var same = previous.pipeline === frame.pipeline
            && Self.sameGeometry(previous.left.uniforms, frame.left.uniforms, ignoringHands: ignoringHands)
        if same, let then = previous.right, let now = frame.right {
            same = Self.sameGeometry(then.uniforms, now.uniforms, ignoringHands: ignoringHands)
        }
        isRecording = !buffers.isEmpty && (Self.alwaysRecord || same || !geometryChangedLastFrame)
        geometryChangedLastFrame = !same
        guard isRecording, same, hadHistory, Self.readsAllowed else { return nil }

        // Spherical inversion bends eye rays per pixel, so a ray's direction
        // no longer identifies the cell it wrote.
        func canRead(_ then: WrittenEye, _ now: WrittenEye) -> Bool {
            now.uniforms.sphericalInversionMode == 0
                && Self.bandCovers(recorded: then.uniforms, reading: now.uniforms)
        }
        guard canRead(previous.left, frame.left) else { return nil }
        if let then = previous.right, let now = frame.right, !canRead(then, now) { return nil }
        return previous
    }

    /// Resets level 0, the camera clearance and the overflow flag of every
    /// pyramid this frame writes to "no data".
    func encodeClear(commandBuffer: MTLCommandBuffer) {
        guard isRecording else { return }
        guard let blit = commandBuffer.makeBlitCommandEncoder() else {
            isRecording = false
            return
        }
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
        guard isRecording, !historyAvailable, let reducePipeline = reducePipelineSlot.withLockUnchecked({ $0 }),
              let compute = commandBuffer.makeComputeCommandEncoder() else { return }
        compute.label = "March Guide Reduce"
        compute.setComputePipelineState(reducePipeline)
        compute.setBuffer(buffers[writeIndex], offset: 0, index: 0)
        let groupWidth = reducePipeline.threadExecutionWidth
        let groupHeight = max(1, reducePipeline.maxTotalThreadsPerThreadgroup / groupWidth)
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
                compute.dispatchThreads(MTLSize(width: sideX >> level, height: sideY >> level, depth: 1),
                                        threadsPerThreadgroup: MTLSize(width: groupWidth, height: groupHeight, depth: 1))
            }
        }
        compute.endEncoding()
        historyAvailable = true
        writeIndex = 1 - writeIndex
    }

    /// Forget the previous frame (the next frame starts every ray cold).
    func invalidate() {
        lastFrame = nil
        historyAvailable = false
        geometryChangedLastFrame = false
        isRecording = false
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
        invalidate()
        let shift = Int(kMarchGuideCellShift)
        let cellsX = max(1, (width + (1 << shift) - 1) >> shift)
        let cellsY = max(1, (height + (1 << shift) - 1) >> shift)
        ensureGrid(sideX: Self.nextPowerOfTwo(cellsX), sideY: Self.nextPowerOfTwo(cellsY))
    }

    private func ensureGrid(sideX newSideX: Int, sideY newSideY: Int) {
        guard newSideX != sideX || newSideY != sideY || buffers.isEmpty else { return }
        invalidate()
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
        "boundAmbientStrength",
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
            && a.safetyBubbleEnabled == b.safetyBubbleEnabled
            // The packed bubble radius follows model scale even when the carve is off.
            && (a.safetyBubbleEnabled == 0
                || (a.safetyBubbleRadius == b.safetyBubbleRadius
                    && a.safetyBubbleShape == b.safetyBubbleShape
                    && a.safetyBubbleFadeEnabled == b.safetyBubbleFadeEnabled
                    && a.safetyBubbleFadeWidth == b.safetyBubbleFadeWidth
                    && a.safetyBubbleStrength == b.safetyBubbleStrength))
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
            // All three bounds consumers skip the shape when its radius is zero.
            && (a.boundingSphereRadius <= 0
                || (a.boundingShapeCenter == b.boundingShapeCenter && a.boundingShapeType == b.boundingShapeType))
            && sameBytes(a.formulaParams.params, b.formulaParams.params)
            && a.formulaParams.rotMatrix1 == b.formulaParams.rotMatrix1
            && a.formulaParams.rotMatrix2 == b.formulaParams.rotMatrix2
            && a.formulaParams.rotationFlags == b.formulaParams.rotationFlags
            && sameBytes(a.precomputedFractal, b.precomputedFractal)
            && a.boundToSpaceMode == b.boundToSpaceMode
            // The room is fixed in the world, so its model-space matrix follows
            // every camera move; it only clips anything while the mode is on.
            && (a.boundToSpaceMode == 0
                || (a.boundSpaceSize == b.boundSpaceSize && a.modelToBoundSpaceMatrix == b.modelToBoundSpaceMatrix))
            && sameBytes(a.sceneFields.scenePrimitives, b.sceneFields.scenePrimitives)
            && a.sceneFields.scenePrimitiveCount == b.sceneFields.scenePrimitiveCount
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
