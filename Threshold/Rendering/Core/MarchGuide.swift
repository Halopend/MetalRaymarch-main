#if os(macOS) || os(iOS)
import Foundation
import Metal
import os
import simd

/// Frame-to-frame warm start for the viewport march (shader side:
/// `Shaders/Temporal/MarchGuide.h`, which explains the scheme).
///
/// Owns two pyramids that swap roles every frame: the fragment shader fills
/// level 0 of one with how far each 4×4-pixel cell's rays travelled through open
/// space, a compute pass reduces it into a min pyramid, and the next frame reads
/// it to start its rays there. This type decides, per frame, whether the
/// previous pyramid may be read at all: only when both frames marched the same
/// geometry (`sameGeometry`).
///
/// Not thread-safe: used from the render thread only.
final class MarchGuide {
    /// Benchmark harness switch, `THRESHOLD_BENCHMARK_MARCH_GUIDE`:
    /// unset = normal; `0` = keep recording but never read (every ray starts
    /// cold); `capture` = normal, and PNG captures are warm too (they are cold
    /// by default so the perf gate's image does not depend on frame history).
    private static let benchmarkMode = ProcessInfo.processInfo.environment["THRESHOLD_BENCHMARK_MARCH_GUIDE"]
    static let readsAllowed = benchmarkMode != "0"
    static let warmCaptures = benchmarkMode == "capture"

    private struct WrittenFrame {
        let viewProjection: simd_float4x4
        let cameraPosition: SIMD3<Float>
        let extentCells: SIMD2<Float>
        let uniforms: Uniforms
    }

    private let device: MTLDevice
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
    /// The frame whose pyramid sits in the read buffer; nil = nothing usable.
    private var written: WrittenFrame?
    private var pending: WrittenFrame?

    init(device: MTLDevice) {
        self.device = device
        DispatchQueue.global(qos: .utility).async { [reducePipelineSlot] in
            guard let library = MetalLibraryCache.bundledDefaultLibrary(device: device),
                  let function = library.makeFunction(name: "marchGuideReduce"),
                  let pipeline = try? device.makeComputePipelineState(function: function) else { return }
            reducePipelineSlot.withLockUnchecked { $0 = pipeline }
        }
    }

    /// Viewport pipelines call this so `fragmentShaderMono` takes the guide
    /// buffers; every pass drawn with such a pipeline must go through `bind`.
    static func bake(into constants: MTLFunctionConstantValues) {
        var enabled = true
        constants.setConstantValue(&enabled, type: .bool, index: FunctionConstantIndex.marchGuide.rawValue)
    }

    /// Word offset of pyramid level `level` (matches `marchGuideLevelOffset`).
    static func levelOffset(sideX: Int, sideY: Int, level: Int) -> Int {
        4 * (sideX * sideY - (sideX >> level) * (sideY >> level)) / 3
    }

    /// Chooses this frame's read/write pyramids and binds them. Call once per
    /// raymarch pass, before the render encoder is created; follow with
    /// `encodeClear`, the draw, then `encodeReduce`.
    func beginFrame(uniforms: Uniforms, width: Int, height: Int) -> MarchGuideParams {
        ensureBuffers(width: width, height: height)

        let viewProjection = uniforms.projectionMatrix * uniforms.modelViewMatrix
        let cameraPosition = (uniforms.inverseModelViewMatrix * SIMD4<Float>(0, 0, 0, 1)).xyz
        let cellSize = Float(1 << Int(kMarchGuideCellShift))
        let extentCells = SIMD2<Float>(Float(width), Float(height)) / cellSize
        pending = WrittenFrame(viewProjection: viewProjection,
                               cameraPosition: cameraPosition,
                               extentCells: extentCells,
                               uniforms: uniforms)

        var params = MarchGuideParams()
        params.sideX = UInt32(sideX)
        params.sideY = UInt32(sideY)
        params.levelCount = UInt32(levelCount)
        params.cameraClearanceOffset = UInt32(pyramidWords)
        params.extentCells = extentCells
        params.previousViewProjection = matrix_identity_float4x4

        // Spherical inversion bends the eye rays per pixel, so a ray's direction
        // no longer identifies the cell it wrote.
        guard Self.readsAllowed, !buffers.isEmpty,
              uniforms.sphericalInversionMode == 0,
              let written, Self.sameGeometry(written.uniforms, uniforms) else {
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
        params.previousViewProjection = written.viewProjection
        params.previousCameraPosition = written.cameraPosition
        params.extentCells = written.extentCells
        params.readEnabled = 1
        return params
    }

    /// Resets level 0 and the camera-clearance word of this frame's write pyramid to "no data".
    func encodeClear(commandBuffer: MTLCommandBuffer) {
        guard !buffers.isEmpty, let blit = commandBuffer.makeBlitCommandEncoder() else { return }
        blit.label = "March Guide Clear"
        let word = MemoryLayout<UInt32>.stride
        blit.fill(buffer: buffers[writeIndex], range: 0..<(sideX * sideY * word), value: 0xff)
        blit.fill(buffer: buffers[writeIndex], range: (pyramidWords * word)..<((pyramidWords + 1) * word), value: 0xff)
        blit.endEncoding()
    }

    func bind(to encoder: MTLRenderCommandEncoder, params: MarchGuideParams) {
        guard !buffers.isEmpty else { return }
        var params = params
        encoder.setFragmentBytes(&params, length: MemoryLayout<MarchGuideParams>.stride,
                                 index: BufferIndex.marchGuideParams.rawValue)
        encoder.setFragmentBuffer(buffers[1 - writeIndex], offset: 0, index: BufferIndex.marchGuideRead.rawValue)
        encoder.setFragmentBuffer(buffers[writeIndex], offset: 0, index: BufferIndex.marchGuideWrite.rawValue)
    }

    /// Reduces the level 0 the draw just filled into the full pyramid and makes
    /// it the next frame's read pyramid.
    func encodeReduce(commandBuffer: MTLCommandBuffer) {
        guard let reducePipeline = reducePipelineSlot.withLockUnchecked({ $0 }),
              !buffers.isEmpty, let pending,
              let compute = commandBuffer.makeComputeCommandEncoder() else {
            written = nil
            return
        }
        compute.label = "March Guide Reduce"
        compute.setComputePipelineState(reducePipeline)
        compute.setBuffer(buffers[writeIndex], offset: 0, index: 0)
        let groupWidth = reducePipeline.threadExecutionWidth
        let groupHeight = max(1, reducePipeline.maxTotalThreadsPerThreadgroup / groupWidth)
        for level in 1..<levelCount {
            var reduce = MarchGuideReduceParams()
            reduce.sourceOffset = UInt32(Self.levelOffset(sideX: sideX, sideY: sideY, level: level - 1))
            reduce.destinationOffset = UInt32(Self.levelOffset(sideX: sideX, sideY: sideY, level: level))
            reduce.destinationSideX = UInt32(sideX >> level)
            reduce.destinationSideY = UInt32(sideY >> level)
            compute.setBytes(&reduce, length: MemoryLayout<MarchGuideReduceParams>.stride, index: 1)
            compute.dispatchThreads(MTLSize(width: sideX >> level, height: sideY >> level, depth: 1),
                                    threadsPerThreadgroup: MTLSize(width: groupWidth, height: groupHeight, depth: 1))
        }
        compute.endEncoding()
        written = pending
        self.pending = nil
        writeIndex = 1 - writeIndex
    }

    /// Forget the previous frame (the next frame starts every ray cold).
    func invalidate() {
        written = nil
    }

    private func ensureBuffers(width: Int, height: Int) {
        guard width != targetWidth || height != targetHeight || buffers.isEmpty else { return }
        targetWidth = width
        targetHeight = height
        written = nil
        let shift = Int(kMarchGuideCellShift)
        let cellsX = max(1, (width + (1 << shift) - 1) >> shift)
        let cellsY = max(1, (height + (1 << shift) - 1) >> shift)
        let newSideX = Self.nextPowerOfTwo(cellsX)
        let newSideY = Self.nextPowerOfTwo(cellsY)
        guard newSideX != sideX || newSideY != sideY || buffers.isEmpty else { return }
        // Pipelines that bake the guide need both buffers bound, so an
        // allocation failure falls back to a one-cell pyramid (which only ever
        // carries the camera clearance) instead of leaving them unbound.
        if !allocate(sideX: newSideX, sideY: newSideY) { _ = allocate(sideX: 1, sideY: 1) }
    }

    private func allocate(sideX newSideX: Int, sideY newSideY: Int) -> Bool {
        // Levels stop while both sides still have at least one cell.
        let levels = min(newSideX.trailingZeroBitCount, newSideY.trailingZeroBitCount) + 1
        let words = Self.levelOffset(sideX: newSideX, sideY: newSideY, level: levels)
        let allocated: [MTLBuffer] = (0..<2).compactMap { index in
            // One extra word after the pyramid holds the camera clearance.
            let buffer = device.makeBuffer(length: (words + 1) * MemoryLayout<UInt32>.stride, options: .storageModePrivate)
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
    static func sameGeometry(_ a: Uniforms, _ b: Uniforms) -> Bool {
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
            && sameBytes(a.handField, b.handField)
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
            && a.boundingShapeCenter == b.boundingShapeCenter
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
#endif
