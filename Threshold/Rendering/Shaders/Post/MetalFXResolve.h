struct MacBlitVertexOut {
    float4 position [[position]];
    float2 texCoord;
};

vertex MacBlitVertexOut macBlitVertex(uint vertexID [[vertex_id]]) {
    MacBlitVertexOut out;
    float2 p;
    p.x = (vertexID == 1) ? 3.0 : -1.0;
    p.y = (vertexID == 2) ? 3.0 : -1.0;
    out.position = float4(p, 0.0, 1.0);
    out.texCoord = float2((p.x + 1.0) * 0.5, (1.0 - p.y) * 0.5);
    return out;
}

struct MacBlitParams {
    // x = enabled window radius (0 means off), y = strength,
    // z = threshold, w = softness.
    float4 edge;
    // x = enabled, y = blend amount, z = kernel dimension, w = reserved.
    float4 convolution;
    // Row-major coefficients, padded to 28 values for a stable ABI.
    float4 convolutionWeights[7];
};

inline float macConvolutionWeight(constant MacBlitParams& params, int index) {
    return params.convolutionWeights[index / 4][index % 4];
}

// Vision Pro's offscreen source already contains foveated physical pixels.
// Read those pixels directly; a second rate map or normalized full-texture UV
// mapping would distort the image or sample the unwritten backing-texture tail.
fragment float4 stereoConvolutionFragment(MacBlitVertexOut in [[stage_in]],
                                          texture2d_array<float> source [[texture(0)]],
                                          constant MacBlitParams& params [[buffer(0)]],
                                          constant uint4& region [[buffer(1)]],
                                          constant uint& eye [[buffer(2)]]) {
    int2 p = int2(in.position.xy);
    int2 lo = int2(region.xy);
    int2 hi = lo + int2(region.zw) - 1;
    float4 center = source.read(uint2(p), eye);
    int size = clamp(int(params.convolution.z), 1, 5);
    int radius = (size - 1) / 2;
    float3 filtered = float3(0.0f);
    for (int y = -2; y <= 2; ++y) {
        for (int x = -2; x <= 2; ++x) {
            if (abs(x) > radius || abs(y) > radius) continue;
            int index = (y + radius) * size + x + radius;
            filtered += source.read(uint2(clamp(p + int2(x, y), lo, hi)), eye).rgb
                * macConvolutionWeight(params, index);
        }
    }
    // Preserve passthrough coverage and linear EDR energy. Render attachments
    // perform sRGB encoding when required by the drawable format.
    return float4(mix(center.rgb, max(filtered, float3(0.0f)), params.convolution.y), center.a);
}

fragment float4 macBlitFragment(MacBlitVertexOut in [[stage_in]],
                                texture2d<float> source [[texture(0)]],
                                constant MacBlitParams& params [[buffer(0)]]) {
    constexpr sampler s(mag_filter::nearest, min_filter::nearest, address::clamp_to_edge);
    float3 color = source.sample(s, in.texCoord).rgb;

    if (params.convolution.x > 0.0f) {
        int size = clamp(int(params.convolution.z), 1, 5);
        int radius = (size - 1) / 2;
        float2 texel = 1.0f / float2(source.get_width(), source.get_height());
        float3 filtered = float3(0.0f);
        for (int y = -2; y <= 2; ++y) {
            for (int x = -2; x <= 2; ++x) {
                if (abs(x) > radius || abs(y) > radius) continue;
                int index = (y + radius) * size + (x + radius);
                filtered += source.sample(s, in.texCoord + float2(x, y) * texel).rgb
                    * macConvolutionWeight(params, index);
            }
        }
        color = mix(color, max(filtered, float3(0.0f)), params.convolution.y);
    }

    if (params.edge.x > 0.0f) {
        const float3 lumaWeights = float3(0.2126f, 0.7152f, 0.0722f);
        float gradient;
        if (params.edge.x < 1.5f) {
            // Default radius: quad derivatives reuse the one center fetch, so
            // post-upscale edge enhancement adds no texture samples or pass.
            float luma = dot(color, lumaWeights);
            gradient = length(float2(dfdx(luma), dfdy(luma)));
        } else {
            // Wider user-selected windows opt into four taps. The common radius
            // 1 path above remains the performant one-fetch implementation.
            float2 offset = params.edge.x
                / float2(source.get_width(), source.get_height());
            float left = dot(source.sample(s, in.texCoord - float2(offset.x, 0.0f)).rgb, lumaWeights);
            float right = dot(source.sample(s, in.texCoord + float2(offset.x, 0.0f)).rgb, lumaWeights);
            float top = dot(source.sample(s, in.texCoord - float2(0.0f, offset.y)).rgb, lumaWeights);
            float bottom = dot(source.sample(s, in.texCoord + float2(0.0f, offset.y)).rgb, lumaWeights);
            gradient = 0.5f * length(float2(right - left, bottom - top));
        }
        float softness = max(params.edge.w, 0.001f);
        float outline = smoothstep(params.edge.z, params.edge.z + softness, gradient);
        color = mix(color, float3(0.0f), outline * params.edge.y);
    }

    return float4(color, 1.0);
}
