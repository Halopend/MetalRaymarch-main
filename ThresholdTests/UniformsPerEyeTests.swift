import simd
import Testing
@testable import Threshold

/// The compositor fragment shader reads every eye-independent field from
/// uniforms[0] and only the per-eye fields from uniforms[ampId]
/// (FragmentShaders.h). That is exact only while the two slots agree on every
/// other field. `RendererGameState` guarantees it by building eye 1 as eye 0
/// with `withEye`; this checks that doing so is the same as assembling eye 1
/// from scratch, i.e. that `assembleUniforms` derives nothing else from the
/// per-eye inputs.
@Suite("Per-eye uniforms")
struct UniformsPerEyeTests {
    /// The fields `withEye` replaces; `inverseProjectionMatrix` is derived from
    /// the projection.
    private static let perEyeFields: Set<String> = [
        "projectionMatrix", "modelViewMatrix", "inverseModelViewMatrix", "inverseProjectionMatrix",
        "coneMarchScale", "pixelFootprintPerDist",
    ]

    @Test("Eye 1 as eye 0 with only the per-eye fields replaced equals assembling eye 1")
    func eyeCopyMatchesAssembly() {
        let live = RenderSettings()
        live.withPersistenceSuppressed {
            live.fractalType = .mandelbox
            live.fractalScale = 2.8
            live.safetyBubbleEnabled = true
            live.coneMarchStrength = 0.84
        }
        let settings = live.snapshot()
        let left = Self.eye(settings, offset: -0.032, skew: -0.04, viewportHeight: 1760)
        let right = Self.eye(settings, offset: 0.032, skew: 0.05, viewportHeight: 1760)
        let assembledLeft = Self.assemble(settings, left)
        let assembledRight = Self.assemble(settings, right)
        let copied = assembledLeft.withEye(right)

        let copiedFields = Self.fields(copied), rightFields = Self.fields(assembledRight)
        #expect(copiedFields.count == rightFields.count)
        let mismatched = copiedFields.keys.filter { copiedFields[$0] != rightFields[$0] }
        #expect(mismatched.isEmpty, "assembleUniforms derives \(mismatched.sorted()) from the per-eye inputs; add them to UniformsEyeInputs and read them through `eye` in fragmentMain")

        // The inputs differ in every per-eye field, so all of them must differ
        // between the eyes, and nothing else.
        let leftFields = Self.fields(assembledLeft)
        let differing = Set(leftFields.keys.filter { leftFields[$0] != rightFields[$0] })
        #expect(differing == Self.perEyeFields)
    }

    private static func eye(_ settings: RenderSettingsSnapshot, offset: Float, skew: Float,
                            viewportHeight: Float) -> UniformsEyeInputs {
        var projection = RenderPrecompute.makePerspectiveProjection(fovyRadians: 1.7, aspect: 1.05, nearZ: 0.01, farZ: 500)
        // Asymmetric per-eye frusta, like computeProjection's.
        projection.columns.2.x = skew
        projection.columns.1.y *= 1 + skew
        var cameraToModel = simd_float4x4(simd_quatf(angle: 0.3, axis: SIMD3<Float>(0, 1, 0)))
        cameraToModel.columns.3 = SIMD4<Float>(offset, 0.2, 4, 1)
        let modelView = cameraToModel.inverse
        return UniformsEyeInputs(
            projectionMatrix: projection, modelViewMatrix: modelView, inverseModelViewMatrix: cameraToModel,
            coneMarchScale: RenderPrecompute.coneMarchScale(strength: settings.coneMarchStrength, projection: projection,
                                                            viewportHeight: viewportHeight),
            pixelFootprintPerDist: RenderPrecompute.pixelFootprintPerDist(projection: projection,
                                                                         viewportHeight: viewportHeight))
    }

    private static func assemble(_ settings: RenderSettingsSnapshot, _ eye: UniformsEyeInputs) -> Uniforms {
        var hand = HandFieldParams.off
        hand.enabled = 1
        hand.radius = 0.8
        hand.leftHand = SIMD4<Float>(0.3, 0, 0.8, 1)
        let modelMatrix = simd_float4x4(diagonal: SIMD4<Float>(1.5, 1.5, 1.5, 1))
        let platform = UniformsPlatformInputs(
            projectionMatrix: eye.projectionMatrix, modelViewMatrix: eye.modelViewMatrix,
            inverseModelViewMatrix: eye.inverseModelViewMatrix,
            modelToWorldMatrix: modelMatrix, boundSpaceWorldToLocalMatrix: manualBoundSpaceWorldToLocalMatrix(size: SIMD3(4, 3, 4)),
            maxViewDistance: 40, coneMarchScale: eye.coneMarchScale, pixelFootprintPerDist: eye.pixelFootprintPerDist,
            safetyBubbleRadiusMeters: settings.safetyBubbleRadius, handField: hand,
            precomputedFractal: RenderPrecompute.makePrecomputedFractal(from: settings),
            precomputedLighting: RenderPrecompute.makePrecomputedLighting(time: 1, lightingMode: settings.lightingMode,
                audioLevel: 0.2, bassLevel: 0, midLevel: 0, trebleLevel: 0, beatIntensity: 0,
                vibrance: settings.colorSchemeParams.vibrance, lightingSoftness: settings.lightingSoftness),
            precomputedAudio: RenderPrecompute.makePrecomputedAudio(from: settings),
            precomputedFog: RenderPrecompute.makePrecomputedFog(from: settings), colorScheme: settings.colorSchemeParams,
            floorPlane: SIMD4(0, 1, 0, 0.5), floorCenterRadius: SIMD4(0, 0, 0, 2),
            benchCollectSteps: 1, benchAblate: 0, passthroughBackground: 1,
            boundingFogEnabled: 1, boundingShadowDepth: 0.35, boundingShapeType: 0, boundingShapeCenter: .zero,
            boundToSpaceMode: 1, boundSpaceSize: SIMD3(4, 3, 4), boundAmbientStrength: 0.5)
        return assembleUniforms(settings: settings, effectiveScale: 1.5, time: 2, platform: platform)
    }

    /// Field-by-field values: the struct's padding bytes are not stable
    /// between copies (see MarchGuide.sameGeometry), so no byte compare.
    private static func fields(_ uniforms: Uniforms) -> [String: String] {
        var result: [String: String] = [:]
        for child in Mirror(reflecting: uniforms).children {
            if let label = child.label { result[label] = String(describing: child.value) }
        }
        return result
    }
}
