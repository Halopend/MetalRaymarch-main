// === Threshold temporal resolve (Mac/iOS viewport) ===
// Accumulate-and-upscale resolve that stands in for MTLFXTemporalScaler. Each
// frame the raymarch renders a sub-pixel-jittered low-resolution image; this
// pass runs once per OUTPUT pixel and blends that frame into a full-resolution
// history:
//   1. reconstruct the current colour from the 3x3 input texels around the
//      output pixel, weighted by their distance to it (jitter-aware);
//   2. reproject the history through the motion vector of the closest-depth
//      texel in that neighbourhood (keeps silhouettes attached to geometry);
//   3. clip the history to the neighbourhood's colour distribution so stale
//      samples (disocclusion, animated geometry) cannot ghost;
//   4. blend, trusting the current frame more where one of its samples landed
//      close to this output pixel.
// Unlike MetalFX it has no scale limit, no minimum size and no scaler build.
struct TemporalResolveParams {
    // xy = jitter (how far this frame's content moved in texture space, input
    // pixels), zw = input size in pixels.
    float4 jitterAndInput;
    // xy = output size in pixels, z = history valid (0 resets), w = clip gamma.
    float4 outputAndState;
    // x = minimum blend, y = maximum blend, z = reconstruction kernel
    // sharpness, w = confidence falloff.
    float4 tuning;
};

inline float temporalResolveLuma(float3 c) {
    return dot(c, float3(0.2126f, 0.7152f, 0.0722f));
}

fragment float4 temporalResolveFragment(BlitVertexOut in [[stage_in]],
                                        texture2d<float> color [[texture(0)]],
                                        depth2d<float> depthTex [[texture(1)]],
                                        texture2d<float> motion [[texture(2)]],
                                        texture2d<float> history [[texture(3)]],
                                        constant TemporalResolveParams& params [[buffer(0)]]) {
    float2 inSize = params.jitterAndInput.zw;
    float2 outSize = params.outputAndState.xy;
    // This output pixel's centre in the jittered input texture's pixel space.
    float2 t = in.position.xy * (inSize / outSize) + params.jitterAndInput.xy;
    int2 maxCoord = int2(inSize) - 1;
    int2 centre = int2(floor(t));

    float3 weighted = float3(0.0f);
    float weightSum = 0.0f;
    float3 m1 = float3(0.0f);
    float3 m2 = float3(0.0f);
    float closestDepth = 2.0f;
    int2 closestCoord = clamp(centre, int2(0), maxCoord);
    for (int y = -1; y <= 1; ++y) {
        for (int x = -1; x <= 1; ++x) {
            int2 tap = centre + int2(x, y);
            int2 coord = clamp(tap, int2(0), maxCoord);
            float3 s = max(color.read(uint2(coord)).rgb, float3(0.0f));
            float2 d = float2(tap) + 0.5f - t;
            // Weight in tonemapped space so one HDR sample cannot dominate.
            float w = exp(-params.tuning.z * dot(d, d)) / (1.0f + temporalResolveLuma(s));
            weighted += s * w;
            weightSum += w;
            m1 += s;
            m2 += s * s;
            float z = depthTex.read(uint2(coord));
            if (z < closestDepth) {
                closestDepth = z;
                closestCoord = coord;
            }
        }
    }
    float3 current = weighted / max(weightSum, 1e-6f);

    float2 previousUV = in.texCoord + motion.read(uint2(closestCoord)).xy;
    bool historyValid = params.outputAndState.z > 0.5f
        && all(previousUV >= float2(0.0f)) && all(previousUV <= float2(1.0f));
    if (!historyValid) {
        return float4(current, 1.0f);
    }

    float3 previous = blitCatmullRom(history, previousUV, outSize, 1.0f / outSize);
    float3 mean = m1 / 9.0f;
    float3 deviation = sqrt(max(m2 / 9.0f - mean * mean, float3(0.0f)));
    float gamma = params.outputAndState.w;
    previous = clamp(previous, mean - gamma * deviation, mean + gamma * deviation);

    // How close this frame's nearest sample landed, in OUTPUT pixels.
    float2 nearest = (float2(centre) + 0.5f - t) * (outSize / inSize);
    float confidence = exp(-params.tuning.w * dot(nearest, nearest));
    float blend = mix(params.tuning.x, params.tuning.y, confidence);

    float wc = blend / (1.0f + temporalResolveLuma(current));
    float wp = (1.0f - blend) / (1.0f + temporalResolveLuma(previous));
    return float4((current * wc + previous * wp) / (wc + wp), 1.0f);
}
