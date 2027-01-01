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

    @Test("Glow in Empty Space stops the skip only for an atmosphere that reads the step count")
    func fullStepGlowStopsSkip() throws {
        func allowed(_ atmosphere: EmbeddedFormula?, full: Bool) -> Bool {
            var config = SurfaceEffectConfig.standard
            config.setAtmosphere(atmosphere)
            config.fullStepGlow = full
            var uniforms = Uniforms()
            uniforms.atmosphereEffect = config.atmosphereUniforms
            return MarchGuide.allowsSkip(uniforms)
        }
        #expect(!allowed(BundledAtmosphereEffects.iterationGlow, full: true))
        #expect(allowed(BundledAtmosphereEffects.iterationGlow, full: false))
        #expect(allowed(BundledAtmosphereEffects.heightFog, full: true))
        #expect(allowed(nil, full: true))

        var config = SurfaceEffectConfig.standard
        config.setAtmosphere(BundledAtmosphereEffects.iterationGlow)
        config.fullStepGlow = true
        let saved = try JSONEncoder().encode(config)
        #expect(try JSONDecoder().decode(SurfaceEffectConfig.self, from: saved).fullStepGlow)
        // Scenes saved before the switch existed keep it off.
        #expect(try !JSONDecoder().decode(SurfaceEffectConfig.self, from: Data("{}".utf8)).fullStepGlow)
    }

    @Test("Only an atmosphere that reads the step count asks the march for a continuous one")
    func continuousStepsFollowAtmosphere() {
        func reads(_ atmosphere: EmbeddedFormula?) -> Int32 {
            var config = SurfaceEffectConfig.standard
            config.setAtmosphere(atmosphere)
            return config.atmosphereUniforms.readsSteps
        }
        #expect(reads(BundledAtmosphereEffects.iterationGlow) == 1)
        #expect(reads(BundledAtmosphereEffects.heightFog) == 0)
        #expect(reads(BundledAtmosphereEffects.depthTint) == 0)
        #expect(reads(nil) == 0)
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
