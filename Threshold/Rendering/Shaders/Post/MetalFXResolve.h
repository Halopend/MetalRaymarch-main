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

struct FoveatedUpscaleLandingOut {
    float4 color [[color(0)]];
    float depth [[depth(any)]];
};

// Lands one eye of the foveated upscale in the drawable: the pass has no rate
// map, so `in.position` is the physical pixel a direct render writes, and
// physical pixel centre c reads the low-resolution image at c / factor.
// Colour is the spatial scaler's output or, without one, a bilinear read.
// FoveatedUpscaleTests.LandingModel is the same arithmetic on the CPU.
fragment FoveatedUpscaleLandingOut foveatedUpscaleLandingFragment(
    MacBlitVertexOut in [[stage_in]],
    texture2d_array<float> lowColor [[texture(0)]],
    depth2d_array<float> lowDepth [[texture(1)]],
    texture2d_array<float> reconstructed [[texture(2)]],
    constant FoveatedUpscaleLandingParams& params [[buffer(0)]])
{
    // Held inside the texels that were shaded for this eye's region.
    float2 u = clamp(in.position.xy / params.factor, float2(0.5f), params.contentSize - 0.5f);
    float2 corner = u - 0.5f;
    float2 weight = corner - floor(corner);
    uint2 lo = uint2(floor(corner));
    uint2 hi = min(lo + 1u, uint2(params.contentSize) - 1u);
    // Explicit reads: a sampler's 8-bit weights would move silhouettes by up
    // to 1/256 of a texel and round small alpha away from zero.
    float4 c00 = lowColor.read(lo, params.eye);
    float4 c10 = lowColor.read(uint2(hi.x, lo.y), params.eye);
    float4 c01 = lowColor.read(uint2(lo.x, hi.y), params.eye);
    float4 c11 = lowColor.read(hi, params.eye);
    // Back to linear light before anything is computed from them (see
    // foveatedUpscaleEncodeColor): the bilinear result is then the one an
    // unencoded target gives, and alpha was never encoded.
    c00.rgb = foveatedUpscaleDecodeColor(c00.rgb, params.colorEncoding);
    c10.rgb = foveatedUpscaleDecodeColor(c10.rgb, params.colorEncoding);
    c01.rgb = foveatedUpscaleDecodeColor(c01.rgb, params.colorEncoding);
    c11.rgb = foveatedUpscaleDecodeColor(c11.rgb, params.colorEncoding);
    float4 bilinear = mix(mix(c00, c10, weight.x), mix(c01, c11, weight.x), weight.y);

    float3 rgb = bilinear.rgb;
    if (params.spatial != 0) {
        // The scaler sharpens past its input at strong edges; hold the result
        // to the range of the texels it was built from. (The encoding is
        // monotonic, so the range is the same one in either space.)
        float3 low = min(min(c00.rgb, c10.rgb), min(c01.rgb, c11.rgb));
        float3 high = max(max(c00.rgb, c10.rgb), max(c01.rgb, c11.rgb));
        float3 scaled = foveatedUpscaleDecodeColor(reconstructed.read(uint2(in.position.xy), params.eye).rgb,
                                                   params.colorEncoding);
        rgb = clamp(scaled, low, high);
        // The scaler steepens colour across a coverage edge while alpha (below)
        // stays the bilinear ramp, so the two would no longer describe the same
        // coverage: composited over the room that is a bright fringe inside
        // the silhouette and a dark one outside. The range above does not
        // prevent it, since it spans the surface colour and 0. Where coverage
        // varies over the four texels the colour returns to the bilinear one,
        // which is exactly premultiplied by the bilinear alpha; a quarter of
        // full range is treated as a silhouette. Opaque frames have alpha 1
        // everywhere and are not touched.
        float coverageLow = min(min(c00.a, c10.a), min(c01.a, c11.a));
        float coverageHigh = max(max(c00.a, c10.a), max(c01.a, c11.a));
        rgb = mix(rgb, bilinear.rgb, saturate((coverageHigh - coverageLow) * 4.0f));
    }

    FoveatedUpscaleLandingOut out;
    // The scaler writes alpha 1 everywhere; coverage comes from the low-res
    // image. Colour under alpha 0 is kept as it is: over passthrough the
    // scene's glow and fog are premultiplied light added to the room, and the
    // range above already holds it to what the low-res image has there.
    out.color = float4(rgb, bilinear.a);
    // Nearest, never interpolated: a blend of two surfaces' depths is neither.
    out.depth = lowDepth.read(uint2(u), params.eye);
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

// Post-process constants are separate from the raymarch Uniforms ABI. The
// indices mirror the float slots of ViewportBlitParams, including its padding.
#define POST_SCALARS(M) M(edgeRadius, 0) M(edgeStrength, 1) M(edgeThreshold, 2) M(edgeSoftness, 3) \
                        M(convolutionEnabled, 4) M(convolutionBlend, 5) M(convolutionSize, 6)
#define POST_WEIGHTS(M) M(0) M(1) M(2) M(3) M(4) M(5) M(6) M(7) M(8) M(9) M(10) M(11) M(12) \
                        M(13) M(14) M(15) M(16) M(17) M(18) M(19) M(20) M(21) M(22) M(23) M(24)
#define POST_DECLARE(name, slot) constant uint post_##name [[function_constant(768 + slot)]];
POST_SCALARS(POST_DECLARE)
#define POST_WEIGHT(i) POST_DECLARE(weight##i, 8 + i)
POST_WEIGHTS(POST_WEIGHT)
#undef POST_WEIGHT
#undef POST_DECLARE
#undef POST_SCALARS

#define POST_MASK(i) | (is_function_constant_defined(post_weight##i) ? (1u << i) : 0u)
constant uint bakedWeightMask = 0u POST_WEIGHTS(POST_MASK);
#define POST_VALUE(i) (is_function_constant_defined(post_weight##i) ? as_type<float>(post_weight##i) : 0.0f),
constant float bakedWeights[25] = { POST_WEIGHTS(POST_VALUE) };
constant bool stereoReadsBlitParams = bakedWeightMask != 0x01ffffffu
    || !is_function_constant_defined(post_convolutionBlend)
    || !is_function_constant_defined(post_convolutionSize);
constant bool monoReadsBlitParams = stereoReadsBlitParams
    || !is_function_constant_defined(post_convolutionEnabled)
    || !is_function_constant_defined(post_edgeRadius)
    || !is_function_constant_defined(post_edgeStrength)
    || !is_function_constant_defined(post_edgeThreshold)
    || !is_function_constant_defined(post_edgeSoftness);
#undef POST_VALUE
#undef POST_MASK
#undef POST_WEIGHTS

#define POST_PARAM(name, source) (is_function_constant_defined(post_##name) ? as_type<float>(post_##name) : (source))
inline float macConvolutionWeight(constant MacBlitParams& params, int index) {
    if (bakedWeightMask == 0x01ffffffu || (bakedWeightMask & (1u << index)) != 0u)
        return bakedWeights[index];
    return params.convolutionWeights[index / 4][index % 4];
}

// Vision Pro's offscreen source already contains foveated physical pixels.
// Read those pixels directly; a second rate map or normalized full-texture UV
// mapping would distort the image or sample the unwritten backing-texture tail.
fragment float4 stereoConvolutionFragment(MacBlitVertexOut in [[stage_in]],
                                          texture2d_array<float> source [[texture(0)]],
                                          constant MacBlitParams& params [[buffer(0), function_constant(stereoReadsBlitParams)]],
                                          constant uint4& region [[buffer(1)]],
                                          constant uint& eye [[buffer(2)]]) {
    int2 p = int2(in.position.xy);
    int2 lo = int2(region.xy);
    int2 hi = lo + int2(region.zw) - 1;
    float4 center = source.read(uint2(p), eye);
    int size = clamp(int(POST_PARAM(convolutionSize, params.convolution.z)), 1, 5);
    int radius = (size - 1) / 2;
    float3 filtered = float3(0.0f);
    // Visit only the kernel's taps (radius <= 2), in the same row-major order.
    for (int y = -radius; y <= radius; ++y) {
        for (int x = -radius; x <= radius; ++x) {
            int index = (y + radius) * size + x + radius;
            filtered += source.read(uint2(clamp(p + int2(x, y), lo, hi)), eye).rgb
                * macConvolutionWeight(params, index);
        }
    }
    // Preserve passthrough coverage and linear EDR energy. Render attachments
    // perform sRGB encoding when required by the drawable format.
    return float4(mix(center.rgb, max(filtered, float3(0.0f)), POST_PARAM(convolutionBlend, params.convolution.y)), center.a);
}

fragment float4 macBlitFragment(MacBlitVertexOut in [[stage_in]],
                                texture2d<float> source [[texture(0)]],
                                constant MacBlitParams& params [[buffer(0), function_constant(monoReadsBlitParams)]]) {
    constexpr sampler s(mag_filter::nearest, min_filter::nearest, address::clamp_to_edge);
    float3 color = source.sample(s, in.texCoord).rgb;

    if (POST_PARAM(convolutionEnabled, params.convolution.x) > 0.0f) {
        int size = clamp(int(POST_PARAM(convolutionSize, params.convolution.z)), 1, 5);
        int radius = (size - 1) / 2;
        float2 texel = 1.0f / float2(source.get_width(), source.get_height());
        float3 filtered = float3(0.0f);
        for (int y = -radius; y <= radius; ++y) {
            for (int x = -radius; x <= radius; ++x) {
                int index = (y + radius) * size + (x + radius);
                filtered += source.sample(s, in.texCoord + float2(x, y) * texel).rgb
                    * macConvolutionWeight(params, index);
            }
        }
        color = mix(color, max(filtered, float3(0.0f)), POST_PARAM(convolutionBlend, params.convolution.y));
    }

    if (POST_PARAM(edgeRadius, params.edge.x) > 0.0f) {
        const float3 lumaWeights = float3(0.2126f, 0.7152f, 0.0722f);
        float gradient;
        if (POST_PARAM(edgeRadius, params.edge.x) < 1.5f) {
            // Default radius: quad derivatives reuse the one center fetch, so
            // post-upscale edge enhancement adds no texture samples or pass.
            float luma = dot(color, lumaWeights);
            gradient = length(float2(dfdx(luma), dfdy(luma)));
        } else {
            // Wider user-selected windows opt into four taps. The common radius
            // 1 path above remains the performant one-fetch implementation.
            float2 offset = POST_PARAM(edgeRadius, params.edge.x)
                / float2(source.get_width(), source.get_height());
            float left = dot(source.sample(s, in.texCoord - float2(offset.x, 0.0f)).rgb, lumaWeights);
            float right = dot(source.sample(s, in.texCoord + float2(offset.x, 0.0f)).rgb, lumaWeights);
            float top = dot(source.sample(s, in.texCoord - float2(0.0f, offset.y)).rgb, lumaWeights);
            float bottom = dot(source.sample(s, in.texCoord + float2(0.0f, offset.y)).rgb, lumaWeights);
            gradient = 0.5f * length(float2(right - left, bottom - top));
        }
        float softness = max(POST_PARAM(edgeSoftness, params.edge.w), 0.001f);
        float outline = smoothstep(POST_PARAM(edgeThreshold, params.edge.z), POST_PARAM(edgeThreshold, params.edge.z) + softness, gradient);
        color = mix(color, float3(0.0f), outline * POST_PARAM(edgeStrength, params.edge.y));
    }

    return float4(color, 1.0);
}

#undef POST_PARAM
