// Compositor entry point (visionOS: one draw, both eyes by vertex amplification).
// The march-guide arguments exist only on pipelines that bake FC_MARCH_GUIDE;
// see "COMPOSITOR" in Temporal/MarchGuide.h.
fragment FragmentOutput fragmentShader(ColorInOut in [[stage_in]],
                               constant UniformsArray & uniformsArray [[buffer(BufferIndexUniforms)]],
                               device atomic_uint* benchCounters [[buffer(BufferIndexBenchCounters)]],
                               constant MarchGuideStereoParams& guide [[buffer(BufferIndexMarchGuideParams), function_constant(FC_MARCH_GUIDE_ON)]],
                               const device uint* guideRead [[buffer(BufferIndexMarchGuideRead), function_constant(FC_MARCH_GUIDE_ON)]],
                               device atomic_uint* guideWrite [[buffer(BufferIndexMarchGuideWrite), function_constant(FC_MARCH_GUIDE_ON)]],
                               ushort ampId [[amplification_id]])
{
    // Scene fields from slot 0, per-eye fields from this eye's slot (see
    // fragmentMain): both eyes share everything but UniformsEyeInputs.
    constant Uniforms& uniforms = uniformsArray.uniforms[0];
    constant Uniforms& eyeUniforms = uniformsArray.uniforms[ampId];
    float2 fragCoord = in.position.xy;
    if (!FC_MARCH_GUIDE_ON) {
        return fragmentMain(in, uniforms, eyeUniforms, fragCoord, uniforms.time, benchCounters, true);
    }

    constant MarchGuideEyeParams& eye = guide.eyes[ampId];
    // The same eye ray fragmentMain builds; the guide is indexed by its direction.
    float3 cameraPos = (eyeUniforms.inverseModelViewMatrix * float4(0,0,0,1)).xyz;
    float3 rd = normalize(in.rayDir);
    float3 cell = marchGuideCell(eye, rd);
    // Distance to the neighbouring fragments' rays, in cells and in tangent
    // units; fragCoord is foveated, so it varies across the view.
    float2 spacing = abs(dfdx(cell.xy)) + abs(dfdy(cell.xy));
    float footprint = max(eyeUniforms.pixelFootprintPerDist,
                          max(spacing.x * eye.tangentPerCell.x, spacing.y * eye.tangentPerCell.y));
    float2 band = marchGuideBand(uniforms.precomputedFractal.deHitThresholdScale, 1.0f,
                                 uniforms.marchEpsilonScale, eyeUniforms.coneMarchScale, footprint,
                                 uniforms.glowIntensity);
    // .x bounds the warm start, .y what is recorded.
    float2 handLimits = marchGuideHandLimits(cameraPos, rd, uniforms.handField, band);

    float warmStartT = marchGuideEyeStartDistance(eye, guideRead + eye.cellsOffset, cameraPos, rd,
                                                  uniforms.precomputedFractal.deStartDistance);
    warmStartT = min(warmStartT, handLimits.x);
    MarchGuideSample sample;
    sample.clearT = 0.0f;
    sample.cameraClearance = 0.0f;
    // The field at the camera says nothing about the fractal while a hand carve covers it.
    sample.sampleCameraClearance = marchGuideSamplesCamera(fragCoord) && handLimits.y > 0.0f;
    FragmentOutput output = fragmentMain(in, uniforms, eyeUniforms, fragCoord, uniforms.time, benchCounters, true,
                                         warmStartT, &sample, footprint);
    sample.clearT = min(sample.clearT, handLimits.y);
    if (cell.z > 1e-6f) {
        marchGuideRecordFoveated(guideWrite + eye.cellsOffset, eye, cell.xy, spacing, sample);
    }
    return output;
}

// Viewport entry point (Mac/iPad window, benchmark, screenshot, Quick Look).
// The march-guide arguments exist only on pipelines that bake FC_MARCH_GUIDE.
fragment FragmentOutput fragmentShaderMono(ColorInOut in [[stage_in]],
                               constant UniformsArray & uniformsArray [[buffer(BufferIndexUniforms)]],
                               device atomic_uint* benchCounters [[buffer(BufferIndexBenchCounters)]],
                               constant MarchGuideParams& guide [[buffer(BufferIndexMarchGuideParams), function_constant(FC_MARCH_GUIDE_ON)]],
                               const device uint* guideRead [[buffer(BufferIndexMarchGuideRead), function_constant(FC_MARCH_GUIDE_ON)]],
                               device atomic_uint* guideWrite [[buffer(BufferIndexMarchGuideWrite), function_constant(FC_MARCH_GUIDE_ON)]])
{
    constant Uniforms& uniforms = uniformsArray.uniforms[0];
    float2 fragCoord = in.position.xy;
    if (!FC_MARCH_GUIDE_ON) {
        return fragmentMain(in, uniforms, uniforms, fragCoord, uniforms.time, benchCounters, false);
    }

    // The same eye ray fragmentMain builds; the guide is indexed by its direction.
    float3 cameraPos = (uniforms.inverseModelViewMatrix * float4(0,0,0,1)).xyz;
    float3 rd = normalize(in.rayDir);
    float warmStartT = marchGuideStartDistance(guide, guideRead, cameraPos, rd,
                                               uniforms.precomputedFractal.deStartDistance);
    MarchGuideSample sample;
    sample.clearT = 0.0f;
    sample.cameraClearance = 0.0f;
    sample.sampleCameraClearance = marchGuideSamplesCamera(fragCoord);
    FragmentOutput output = fragmentMain(in, uniforms, uniforms, fragCoord, uniforms.time, benchCounters, false,
                                         warmStartT, &sample);
    marchGuideRecord(guideWrite, guide, fragCoord, sample);
    return output;
}
