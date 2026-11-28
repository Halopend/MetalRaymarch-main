#if os(macOS) || os(iOS)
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
        bubble.safetyBubbleStrength = 0.5
        #expect(!MarchGuide.sameGeometry(base, bubble))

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

    @Test("Pyramid level offsets pack the levels back to back")
    func levelOffsets() {
        #expect(MarchGuide.levelOffset(sideX: 512, sideY: 256, level: 0) == 0)
        #expect(MarchGuide.levelOffset(sideX: 512, sideY: 256, level: 1) == 512 * 256)
        #expect(MarchGuide.levelOffset(sideX: 512, sideY: 256, level: 2) == 512 * 256 + 256 * 128)
        #expect(MarchGuide.levelOffset(sideX: 8, sideY: 4, level: 3) == 32 + 8 + 2)
    }
}
#endif
