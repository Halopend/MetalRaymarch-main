// One axis of the foveated upscale's physical → screen table. Kept in step
// with FoveatedUpscale.lutLerp, the CPU reference the tests compare against.
FORCE_INLINE float foveatedUpscaleScreenCoordinate(const device float* lut, uint offset, uint count,
                                                   float step, float physical)
{
    float scaled = physical / step;
    uint index = min(uint(scaled), count - 2u);
    float from = lut[offset + index];
    float to = lut[offset + index + 1u];
    return from + (to - from) * (scaled - float(index));
}

// The point of the eye ray a direct render would have shaded at the physical
// pixel this low-resolution fragment stands for (FoveatedUpscale.shaderSample
// is the same arithmetic on the CPU). `outside` is set when that pixel lies
// outside the view's viewport, where a direct render draws nothing.
FORCE_INLINE float3 foveatedUpscaleModelPos(constant FoveatedUpscaleEyeParams& eye, const device float* lut,
                                            float2 position, float3 cameraPos, thread bool& outside)
{
    // Clamped, not discarded, past the physical size: those texels are the
    // edge-replicated margin the spatial scaler reads beyond its content.
    float2 physical = clamp(position * eye.factor, float2(0.0f), eye.physicalSize);
    float2 screen = float2(
        foveatedUpscaleScreenCoordinate(lut, eye.lutOffset.x, eye.lutCount.x, eye.lutStep.x, physical.x),
        foveatedUpscaleScreenCoordinate(lut, eye.lutOffset.y, eye.lutCount.y, eye.lutStep.y, physical.y));
    float2 ndc = ((screen - eye.viewportOrigin) / eye.viewportSize) * float2(2.0f, -2.0f) + float2(-1.0f, 1.0f);
    // The rasteriser's top-left rule inside the physical region. A fragment
    // clamped to its far edge maps to the screen's far edge, which that rule
    // always rejects; it belongs to the margin and is kept while the edge is
    // inside the viewport (to the table's rounding).
    float2 limit = eye.viewportOrigin + eye.viewportSize;
    bool2 beyond = select(screen >= limit, screen > limit + 0.01f, physical >= eye.physicalSize);
    outside = any(screen < eye.viewportOrigin) || any(beyond);
    // modelPos only ever defines the ray through the camera. Placed as far out
    // as the camera is from the origin (plus the proxy's radius) so that
    // subtracting the camera position again keeps the direction's precision.
    float3 direction = normalize(eye.basis * float3(ndc, 1.0f));
    return cameraPos + direction * (length(cameraPos) + 100.0f);
}

// Compositor entry point (visionOS: one draw, both eyes by vertex amplification).
// The march-guide arguments exist only on pipelines that bake FC_MARCH_GUIDE;
// see "COMPOSITOR" in Temporal/MarchGuide.h. The foveated-upscale arguments are
// always present; see FoveatedUpscaleParams.
fragment FragmentOutput fragmentShader(ColorInOut in [[stage_in]],
                               constant UniformsArray & uniformsArray [[buffer(BufferIndexUniforms)]],
                               device atomic_uint* benchCounters [[buffer(BufferIndexBenchCounters)]],
                               constant MarchGuideStereoParams& guide [[buffer(BufferIndexMarchGuideParams), function_constant(FC_MARCH_GUIDE_ON)]],
                               const device uint* guideRead [[buffer(BufferIndexMarchGuideRead), function_constant(FC_MARCH_GUIDE_ON)]],
                               device atomic_uint* guideWrite [[buffer(BufferIndexMarchGuideWrite), function_constant(FC_MARCH_GUIDE_ON)]],
                               constant FoveatedUpscaleParams& upscale [[buffer(BufferIndexFoveatedUpscaleParams)]],
                               const device float* upscaleLUT [[buffer(BufferIndexFoveatedUpscaleLUT)]],
                               ushort ampId [[amplification_id]])
{
    constant Uniforms& uniforms = uniformsArray.uniforms[ampId];
    float2 fragCoord = in.position.xy;
    float3 cameraPos = (uniforms.inverseModelViewMatrix * float4(0,0,0,1)).xyz;
    // A fragment outside the viewport still marches (its neighbours take
    // screen derivatives through it) but leaves no trace: no counter, no guide
    // record, and it is discarded at the end.
    bool outside = false;
    if (upscale.eyes[ampId].enabled != 0) {
        in.modelPos = foveatedUpscaleModelPos(upscale.eyes[ampId], upscaleLUT, fragCoord, cameraPos, outside);
        if (outside) {
            benchCounters = nullptr;
        }
    }
    if (!FC_MARCH_GUIDE_ON) {
        FragmentOutput direct = fragmentMain(in, uniforms, fragCoord, uniforms.time, benchCounters, true);
        if (outside) {
            discard_fragment();
        }
        if (upscale.eyes[ampId].enabled != 0) {
            // The low-resolution target holds what the spatial scaler wants to
            // read; the landing pass undoes it. Premultiplied alpha is left alone.
            direct.color.rgb = foveatedUpscaleEncodeColor(direct.color.rgb, upscale.eyes[ampId].colorEncoding);
        }
        return direct;
    }

    constant MarchGuideEyeParams& eye = guide.eyes[ampId];
    // The same eye ray fragmentMain builds; the guide is indexed by its direction.
    float3 rd = normalize(in.modelPos - cameraPos);
    float3 cell = marchGuideCell(eye, rd);
    // Distance to the neighbouring fragments' rays, in cells and in tangent
    // units; fragCoord is foveated, so it varies across the view.
    float2 spacing = abs(dfdx(cell.xy)) + abs(dfdy(cell.xy));
    float footprint = max(uniforms.pixelFootprintPerDist,
                          max(spacing.x * eye.tangentPerCell.x, spacing.y * eye.tangentPerCell.y));
    float2 band = marchGuideBand(cameraPos, SCENE_PARAM(uniforms, precomputedFractal).deHitThresholdScale, 1.0f,
                                 SCENE_PARAM(uniforms, marchEpsilonScale), SCENE_PARAM(uniforms, coneMarchScale), footprint,
                                 SCENE_PARAM(uniforms, glowIntensity));
    // .x bounds the warm start, .y what is recorded.
    float2 handLimits = marchGuideHandLimits(cameraPos, rd, uniforms.handField, band);

    float warmStartT = marchGuideEyeStartDistance(eye, guideRead + eye.cellsOffset, cameraPos, rd,
                                                  SCENE_PARAM(uniforms, precomputedFractal).deStartDistance
                                                  * marchNearScale(SCENE_PARAM(uniforms, marchEpsilonScale)));
    warmStartT = min(warmStartT, handLimits.x);
    MarchGuideSample sample;
    sample.clearT = 0.0f;
    sample.cameraClearance = 0.0f;
    // The field at the camera says nothing about the fractal while a hand carve covers it.
    sample.sampleCameraClearance = marchGuideSamplesCamera(fragCoord) && handLimits.y > 0.0f;
    FragmentOutput output = fragmentMain(in, uniforms, fragCoord, uniforms.time, benchCounters, true,
                                         warmStartT, &sample, footprint);
    if (outside) {
        discard_fragment();
        return output;
    }
    if (uniforms.marchHeatmapEnabled == 2) {
        // Foveation View (diagnostic): the distance to the next ray in display
        // pixels, in bands half an octave wide. Red is one pixel per ray, blue
        // 32 or more; the scene stays visible underneath by its brightness.
        float octaves = log2(max(footprint / max(uniforms.pixelFootprintPerDist, 1e-9f), 1.0f));
        float band = floor(octaves * 2.0f) * 0.5f;
        float3 heat = pow(marchHeatmapColor(1.0f - saturate(band / 5.0f) * 0.9f - 0.05f), float3(2.2f));
        float luma = saturate(dot(output.color.rgb, float3(0.2126f, 0.7152f, 0.0722f)));
        output.color = float4(heat * (0.45f + 0.55f * sqrt(luma)), 1.0f);
    }
    if (upscale.eyes[ampId].enabled != 0) {
        output.color.rgb = foveatedUpscaleEncodeColor(output.color.rgb, upscale.eyes[ampId].colorEncoding);
    }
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
        return fragmentMain(in, uniforms, fragCoord, uniforms.time, benchCounters, false);
    }

    // The same eye ray fragmentMain builds; the guide is indexed by its direction.
    float3 cameraPos = (uniforms.inverseModelViewMatrix * float4(0,0,0,1)).xyz;
    float3 rd = normalize(in.modelPos - cameraPos);
    float warmStartT = marchGuideStartDistance(guide, guideRead, cameraPos, rd,
                                               SCENE_PARAM(uniforms, precomputedFractal).deStartDistance
                                               * marchNearScale(SCENE_PARAM(uniforms, marchEpsilonScale)));
    MarchGuideSample sample;
    sample.clearT = 0.0f;
    sample.cameraClearance = 0.0f;
    sample.sampleCameraClearance = marchGuideSamplesCamera(fragCoord);
    FragmentOutput output = fragmentMain(in, uniforms, fragCoord, uniforms.time, benchCounters, false,
                                         warmStartT, &sample);
    marchGuideRecord(guideWrite, guide, fragCoord, sample);
    return output;
}
