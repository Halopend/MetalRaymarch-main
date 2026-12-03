#if os(macOS) || os(iOS)
import Metal
import Testing
import simd
@testable import Threshold

@Suite("March guide")
struct MarchGuideTests {
    @Test("Every Uniforms field is classified as geometry or not")
    func everyUniformIsClassified() {
        let fields = Set(Mirror(reflecting: Uniforms()).children.compactMap(\.label))
        #expect(!fields.isEmpty)
        #expect(MarchGuide.geometryFields.isDisjoint(with: MarchGuide.nonGeometryFields))
        let unclassified = fields.subtracting(MarchGuide.geometryFields).subtracting(MarchGuide.nonGeometryFields)
        #expect(unclassified.isEmpty,
                "Classify \(unclassified.sorted()) in MarchGuide: a field that can move a surface belongs in geometryFields and in sameGeometry.")
        let stale = MarchGuide.geometryFields.union(MarchGuide.nonGeometryFields).subtracting(fields)
        #expect(stale.isEmpty, "MarchGuide lists fields Uniforms no longer has: \(stale.sorted())")
    }

    @Test("Camera, time and colour changes keep the geometry; shape changes do not")
    func geometryComparison() {
        var base = Uniforms()
        base.fractalScale = 2.8
        base.formulaParams.params.3 = 0.5
        base.spaceWarpStack.count = 1
        base.spaceWarpStack.ops.0.strength = 0.25

        var moved = base
        moved.modelViewMatrix = simd_float4x4(diagonal: SIMD4<Float>(2, 2, 2, 1))
        moved.time = 12
        moved.colorScheme.saturation = 0.3
        moved.glowIntensity = 0.9
        moved.maxRaySteps = 64
        #expect(MarchGuide.sameGeometry(base, moved))

        var scaled = base
        scaled.fractalScale = 2.81
        #expect(!MarchGuide.sameGeometry(base, scaled))

        var formula = base
        formula.formulaParams.params.3 = 0.51
        #expect(!MarchGuide.sameGeometry(base, formula))

        var warp = base
        warp.spaceWarpStack.ops.0.strength = 0.26
        #expect(!MarchGuide.sameGeometry(base, warp))

        var bubble = base
        bubble.safetyBubbleRadius = 2
        bubble.safetyBubbleStrength = 0.5
        #expect(MarchGuide.sameGeometry(base, bubble))
        bubble.safetyBubbleEnabled = 1
        #expect(!MarchGuide.sameGeometry(base, bubble))
        var largerBubble = bubble
        largerBubble.safetyBubbleRadius += 1
        #expect(!MarchGuide.sameGeometry(bubble, largerBubble))

        var bounds = base
        bounds.boundingShapeCenter = SIMD3<Float>(1, 2, 3)
        bounds.boundingShapeType = 1
        #expect(MarchGuide.sameGeometry(base, bounds))
        bounds.boundingSphereRadius = 2
        #expect(!MarchGuide.sameGeometry(base, bounds))
        var movedBounds = bounds
        movedBounds.boundingShapeCenter.x += 1
        #expect(!MarchGuide.sameGeometry(bounds, movedBounds))

        // The room matrix tracks the camera; it only matters while the room clips.
        var room = base
        room.modelToBoundSpaceMatrix = simd_float4x4(diagonal: SIMD4<Float>(3, 3, 3, 1))
        #expect(MarchGuide.sameGeometry(base, room))
        var clipped = base
        clipped.boundToSpaceMode = 1
        var clippedMoved = clipped
        clippedMoved.modelToBoundSpaceMatrix = simd_float4x4(diagonal: SIMD4<Float>(3, 3, 3, 1))
        #expect(!MarchGuide.sameGeometry(clipped, clippedMoved))

        var primitive = base
        primitive.sceneFields.scenePrimitiveCount = 1
        #expect(!MarchGuide.sameGeometry(base, primitive))
    }

    @Test("A frame recorded with glow off is not read once glow is on")
    func glowBand() {
        var off = Uniforms(), on = Uniforms()
        off.glowIntensity = 0
        on.glowIntensity = 0.35
        #expect(MarchGuide.bandCovers(recorded: on, reading: on))
        #expect(MarchGuide.bandCovers(recorded: off, reading: off))
        #expect(MarchGuide.bandCovers(recorded: on, reading: off))
        #expect(!MarchGuide.bandCovers(recorded: off, reading: on))
    }

    @Test("Viewport recording pauses during a morph and starts cold when it settles")
    func viewportRecordingDuringMorph() throws {
        let guide = MarchGuide(device: try #require(MTLCreateSystemDefaultDevice()))
        var uniforms = Uniforms()
        func begin() -> MarchGuideParams {
            guide.beginFrame(uniforms: uniforms, pipeline: nil, width: 32, height: 32)
        }

        #expect(begin().levelCount > 0)
        uniforms.minDistance = 1
        #expect(begin().levelCount > 0)
        // Moving the camera while the shape holds interrupts the sequence of changes.
        uniforms.modelViewMatrix = matrix_identity_float4x4
        uniforms.colorScheme.saturation = 0.5
        #expect(begin().levelCount > 0)
        uniforms.minDistance = 2
        #expect(begin().levelCount > 0)
        uniforms.minDistance = 3
        #expect(begin().levelCount == 0)
        uniforms.minDistance = 4
        #expect(begin().levelCount == 0)
        let resumed = begin()
        #expect(resumed.levelCount > 0)
        #expect(resumed.readEnabled == 0)
        #expect(begin().readEnabled == 0, "Beginning a frame alone cannot publish a guide")

        uniforms.minDistance = 5
        #expect(begin().levelCount > 0)
        uniforms.minDistance = 6
        #expect(begin().levelCount == 0)
        guide.invalidate()
        uniforms.minDistance = 7
        let fresh = begin()
        #expect(fresh.levelCount > 0)
        #expect(fresh.readEnabled == 0)
    }

    @Test("The compositor comparison leaves the hand field to the shader")
    func handsIgnoredForCompositor() {
        var base = Uniforms()
        base.fractalScale = 2.8
        var handMoved = base
        handMoved.handField.enabled = 1
        handMoved.handField.leftHand = SIMD4<Float>(0.1, 0.2, 0.3, 1)
        #expect(!MarchGuide.sameGeometry(base, handMoved))
        #expect(MarchGuide.sameGeometry(base, handMoved, ignoringHands: true))

        var scaled = handMoved
        scaled.fractalScale = 2.81
        #expect(!MarchGuide.sameGeometry(base, scaled, ignoringHands: true))
    }

    @Test("The compositor grid spans the view on powers of two")
    func stereoGrid() {
        #expect(MarchGuide.stereoGridSide(viewportWidth: 1888, viewportHeight: 1792) == (512, 512))
        #expect(MarchGuide.stereoGridSide(viewportWidth: 2048, viewportHeight: 1024) == (512, 256))
        #expect(MarchGuide.stereoGridSide(viewportWidth: 2049, viewportHeight: 1) == (1024, 1))
    }

    @Test("Cells per radian: centred frustum matches the viewport form, off-centre is wider")
    func stereoCellsPerRadian() {
        var projection = RenderPrecompute.makePerspectiveProjection(fovyRadians: .pi / 2, aspect: 1, nearZ: 0.01, farZ: 500)
        // 90° square view: one tangent unit either side, so 256 cells per
        // tangent on a 512 grid and sec² = 3 at the corner.
        let centred = MarchGuide.stereoCellsPerRadian(projection: projection, sideX: 512, sideY: 512)
        #expect(abs(centred - 256 * 3) < 0.01)
        // Shifted by half the view: the far edge is at tangent 1.5.
        projection.columns.2.x = 0.5
        let shifted = MarchGuide.stereoCellsPerRadian(projection: projection, sideX: 512, sideY: 512)
        #expect(abs(shifted - 256 * (1 + 2.25 + 1)) < 0.01)
    }

    @Test("Pyramid level offsets pack the levels back to back")
    func levelOffsets() {
        #expect(MarchGuide.levelOffset(sideX: 512, sideY: 256, level: 0) == 0)
        #expect(MarchGuide.levelOffset(sideX: 512, sideY: 256, level: 1) == 512 * 256)
        #expect(MarchGuide.levelOffset(sideX: 512, sideY: 256, level: 2) == 512 * 256 + 256 * 128)
        #expect(MarchGuide.levelOffset(sideX: 8, sideY: 4, level: 3) == 32 + 8 + 2)
    }
}
#endif
