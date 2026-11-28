fragment FragmentOutput fragmentShader(ColorInOut in [[stage_in]],
                               constant UniformsArray & uniformsArray [[buffer(BufferIndexUniforms)]],
                               device atomic_uint* benchCounters [[buffer(BufferIndexBenchCounters)]],
                               ushort ampId [[amplification_id]])
{
    constant Uniforms& uniforms = uniformsArray.uniforms[ampId];
    float2 fragCoord = in.position.xy;

    return fragmentMain(in, uniforms, fragCoord, uniforms.time, benchCounters, true);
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
        return fragmentMain(in, uniforms, fragCoord, uniforms.time, benchCounters, false);
    }

    // The same eye ray fragmentMain builds; the guide is indexed by its direction.
    float3 cameraPos = (uniforms.inverseModelViewMatrix * float4(0,0,0,1)).xyz;
    float3 rd = normalize(in.modelPos - cameraPos);
    float warmStartT = marchGuideStartDistance(guide, guideRead, cameraPos, rd,
                                               uniforms.precomputedFractal.deStartDistance);
    MarchGuideSample sample;
    sample.clearT = 0.0f;
    sample.cameraClearance = 0.0f;
    sample.sampleCameraClearance = marchGuideSamplesCamera(fragCoord);
    FragmentOutput output = fragmentMain(in, uniforms, fragCoord, uniforms.time, benchCounters, false,
                                         warmStartT, &sample);
    marchGuideRecord(guideWrite, guide, fragCoord, sample);
    return output;
}
