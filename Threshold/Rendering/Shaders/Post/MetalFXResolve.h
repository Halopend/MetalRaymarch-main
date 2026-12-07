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

// The outline: darkens `color` where `gradient`, the change in luminance per
// pixel, passes the threshold.
inline float3 postEdgeOutline(float3 color, float gradient, float threshold, float softness, float strength) {
    float outline = smoothstep(threshold, threshold + max(softness, 0.001f), gradient);
    return mix(color, float3(0.0f), outline * strength);
}

constant float3 postLumaWeights = float3(0.2126f, 0.7152f, 0.0722f);

// Luminance of the upscaled image at another physical pixel of the eye, for
// an outline window wider than one pixel: the scaler's output or, without
// one, a filtered read of the low-resolution image. The range and coverage
// corrections the landed pixel gets are left out; a gradient does not need them.
inline float foveatedUpscaleLandingLuma(texture2d_array<float> lowColor, texture2d_array<float> reconstructed,
                                        constant FoveatedUpscaleLandingParams& params, float2 position) {
    float2 extent = params.contentSize * params.factor;
    position = clamp(position, float2(0.5f), extent - 0.5f);
    float3 stored;
    if (params.spatial != 0) {
        uint2 last = uint2(reconstructed.get_width(), reconstructed.get_height()) - 1u;
        stored = reconstructed.read(min(uint2(position), last), params.eye).rgb;
    } else {
        constexpr sampler texels(coord::pixel, filter::linear, address::clamp_to_edge);
        float2 u = clamp(position / params.factor, float2(0.5f), params.contentSize - 0.5f);
        stored = lowColor.sample(texels, u, params.eye).rgb;
    }
    return dot(foveatedUpscaleDecodeColor(stored, params.colorEncoding), postLumaWeights);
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

    // The scene's edge outline, when the frame draws it here: these are the
    // display's pixels, so the line keeps its width whatever the upscale.
    // The one-pixel window is the quad's derivatives, with no reads; a wider
    // one reads four neighbours (as in macBlitFragment).
    if (params.edge.x > 0.0f) {
        float gradient;
        if (params.edge.x < 1.5f) {
            float luma = dot(rgb, postLumaWeights);
            gradient = length(float2(dfdx(luma), dfdy(luma)));
        } else {
            float reach = floor(params.edge.x);
            float2 p = in.position.xy;
            float left = foveatedUpscaleLandingLuma(lowColor, reconstructed, params, p - float2(reach, 0.0f));
            float right = foveatedUpscaleLandingLuma(lowColor, reconstructed, params, p + float2(reach, 0.0f));
            float top = foveatedUpscaleLandingLuma(lowColor, reconstructed, params, p - float2(0.0f, reach));
            float bottom = foveatedUpscaleLandingLuma(lowColor, reconstructed, params, p + float2(0.0f, reach));
            gradient = 0.5f * length(float2(right - left, bottom - top));
        }
        rgb = postEdgeOutline(rgb, gradient, params.edge.z, params.edge.w, params.edge.y);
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
    // x = enabled, y = blend amount, z = kernel dimension,
    // w = pixels between taps (0 reads as 1).
    float4 convolution;
    // Row-major coefficients, padded to 28 values for a stable ABI.
    float4 convolutionWeights[7];
};

// Post-process constants are separate from the raymarch Uniforms ABI. The
// indices mirror the float slots of ViewportBlitParams, including its padding.
#define POST_SCALARS(M) M(edgeRadius, 0) M(edgeStrength, 1) M(edgeThreshold, 2) M(edgeSoftness, 3) \
                        M(convolutionEnabled, 4) M(convolutionBlend, 5) M(convolutionSize, 6) \
                        M(convolutionSpacing, 7)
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
constant bool readsBlitParams = bakedWeightMask != 0x01ffffffu
    || !is_function_constant_defined(post_convolutionBlend)
    || !is_function_constant_defined(post_convolutionSize)
    || !is_function_constant_defined(post_convolutionSpacing)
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

// Pixels between neighbouring taps. Above 1 the kernel is measured in the
// pixels that were rendered before an upscale, and taps fall between pixels.
inline float macConvolutionSpacing(float stored) {
    return stored > 0.0f ? stored : 1.0f;
}

// One tap of an eye's physical pixels, held inside the region that was drawn.
inline float3 stereoConvolutionTap(texture2d_array<float> source, uint eye, int2 p, float2 offset,
                                   int2 lo, int2 hi, bool betweenPixels) {
    if (!betweenPixels) return source.read(uint2(clamp(p + int2(offset), lo, hi)), eye).rgb;
    constexpr sampler pixels(coord::pixel, filter::linear, address::clamp_to_edge);
    float2 at = clamp(float2(p) + 0.5f + offset, float2(lo) + 0.5f, float2(hi) + 0.5f);
    return source.sample(pixels, at, eye).rgb;
}

// Vision Pro's offscreen source already contains foveated physical pixels.
// Read those pixels directly; a second rate map or normalized full-texture UV
// mapping would distort the image or sample the unwritten backing-texture tail.
// Convolution and the edge outline are each optional, as in macBlitFragment.
fragment float4 stereoConvolutionFragment(MacBlitVertexOut in [[stage_in]],
                                          texture2d_array<float> source [[texture(0)]],
                                          constant MacBlitParams& params [[buffer(0), function_constant(readsBlitParams)]],
                                          constant uint4& region [[buffer(1)]],
                                          constant uint& eye [[buffer(2)]]) {
    int2 p = int2(in.position.xy);
    int2 lo = int2(region.xy);
    int2 hi = lo + int2(region.zw) - 1;
    float4 center = source.read(uint2(p), eye);
    float3 color = center.rgb;
    if (POST_PARAM(convolutionEnabled, params.convolution.x) > 0.0f) {
        int size = clamp(int(POST_PARAM(convolutionSize, params.convolution.z)), 1, 5);
        int radius = (size - 1) / 2;
        float spacing = macConvolutionSpacing(POST_PARAM(convolutionSpacing, params.convolution.w));
        float3 filtered = float3(0.0f);
        // Visit only the kernel's taps (radius <= 2), in the same row-major order.
        for (int y = -radius; y <= radius; ++y) {
            for (int x = -radius; x <= radius; ++x) {
                int index = (y + radius) * size + x + radius;
                filtered += stereoConvolutionTap(source, eye, p, float2(x, y) * spacing, lo, hi, spacing != 1.0f)
                    * macConvolutionWeight(params, index);
            }
        }
        color = mix(color, max(filtered, float3(0.0f)), POST_PARAM(convolutionBlend, params.convolution.y));
    }

    // The outline of a frame that was upscaled, measured in the drawable's
    // physical pixels (see macBlitFragment for the two window forms).
    float edgeRadius = POST_PARAM(edgeRadius, params.edge.x);
    if (edgeRadius > 0.0f) {
        float gradient;
        if (edgeRadius < 1.5f) {
            float luma = dot(color, postLumaWeights);
            gradient = length(float2(dfdx(luma), dfdy(luma)));
        } else {
            int reach = int(edgeRadius);
            float left = dot(source.read(uint2(clamp(p - int2(reach, 0), lo, hi)), eye).rgb, postLumaWeights);
            float right = dot(source.read(uint2(clamp(p + int2(reach, 0), lo, hi)), eye).rgb, postLumaWeights);
            float top = dot(source.read(uint2(clamp(p - int2(0, reach), lo, hi)), eye).rgb, postLumaWeights);
            float bottom = dot(source.read(uint2(clamp(p + int2(0, reach), lo, hi)), eye).rgb, postLumaWeights);
            gradient = 0.5f * length(float2(right - left, bottom - top));
        }
        color = postEdgeOutline(color, gradient, POST_PARAM(edgeThreshold, params.edge.z),
                                POST_PARAM(edgeSoftness, params.edge.w), POST_PARAM(edgeStrength, params.edge.y));
    }
    // Preserve passthrough coverage and linear EDR energy. Render attachments
    // perform sRGB encoding when required by the drawable format.
    return float4(color, center.a);
}

fragment float4 macBlitFragment(MacBlitVertexOut in [[stage_in]],
                                texture2d<float> source [[texture(0)]],
                                constant MacBlitParams& params [[buffer(0), function_constant(readsBlitParams)]]) {
    constexpr sampler s(mag_filter::nearest, min_filter::nearest, address::clamp_to_edge);
    float3 color = source.sample(s, in.texCoord).rgb;

    if (POST_PARAM(convolutionEnabled, params.convolution.x) > 0.0f) {
        int size = clamp(int(POST_PARAM(convolutionSize, params.convolution.z)), 1, 5);
        int radius = (size - 1) / 2;
        float spacing = macConvolutionSpacing(POST_PARAM(convolutionSpacing, params.convolution.w));
        float2 texel = spacing / float2(source.get_width(), source.get_height());
        constexpr sampler between(mag_filter::linear, min_filter::linear, address::clamp_to_edge);
        float3 filtered = float3(0.0f);
        for (int y = -radius; y <= radius; ++y) {
            for (int x = -radius; x <= radius; ++x) {
                int index = (y + radius) * size + (x + radius);
                float2 at = in.texCoord + float2(x, y) * texel;
                filtered += (spacing != 1.0f ? source.sample(between, at) : source.sample(s, at)).rgb
                    * macConvolutionWeight(params, index);
            }
        }
        color = mix(color, max(filtered, float3(0.0f)), POST_PARAM(convolutionBlend, params.convolution.y));
    }

    if (POST_PARAM(edgeRadius, params.edge.x) > 0.0f) {
        const float3 lumaWeights = postLumaWeights;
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
        color = postEdgeOutline(color, gradient, POST_PARAM(edgeThreshold, params.edge.z),
                                POST_PARAM(edgeSoftness, params.edge.w), POST_PARAM(edgeStrength, params.edge.y));
    }

    return float4(color, 1.0);
}

#undef POST_PARAM

// Kernels larger than the 5×5 the blit parameters hold, and the brightest /
// darkest combines, are drawn from a list of the taps that contribute.
// ConvolutionTapProgram (Swift) writes both structures.
struct ConvolutionTapParams {
    float blend;
    // Pixels between neighbouring taps (see macConvolutionSpacing).
    float spacing;
    uint count;
    // 0 = weighted sum, 1 = brightest weighted tap, 2 = darkest tap.
    uint combine;
};

// xy = offset from the centre in taps, z = weight.
typedef float4 ConvolutionTap;

inline float3 convolutionTapCombine(float3 result, float3 sample, float weight, uint combine) {
    if (combine == 1u) return max(result, sample * weight);
    if (combine == 2u) return min(result, sample / weight);
    return result + sample * weight;
}

inline float3 convolutionTapStart(uint combine) {
    return combine == 2u ? float3(MAXFLOAT) : float3(0.0f);
}

fragment float4 stereoTapConvolutionFragment(MacBlitVertexOut in [[stage_in]],
                                             texture2d_array<float> source [[texture(0)]],
                                             constant ConvolutionTapParams& params [[buffer(0)]],
                                             constant uint4& region [[buffer(1)]],
                                             constant uint& eye [[buffer(2)]],
                                             const device ConvolutionTap* taps [[buffer(3)]]) {
    int2 p = int2(in.position.xy);
    int2 lo = int2(region.xy);
    int2 hi = lo + int2(region.zw) - 1;
    float4 center = source.read(uint2(p), eye);
    // No taps: brightest/darkest pass the picture through; an empty sum is black.
    if (params.count == 0u && params.combine != 0u) return center;
    float3 filtered = convolutionTapStart(params.combine);
    for (uint i = 0u; i < params.count; ++i) {
        ConvolutionTap tap = taps[i];
        filtered = convolutionTapCombine(
            filtered,
            stereoConvolutionTap(source, eye, p, tap.xy * params.spacing, lo, hi, params.spacing != 1.0f),
            tap.z, params.combine);
    }
    return float4(mix(center.rgb, max(filtered, float3(0.0f)), params.blend), center.a);
}

fragment float4 macTapConvolutionFragment(MacBlitVertexOut in [[stage_in]],
                                          texture2d<float> source [[texture(0)]],
                                          constant ConvolutionTapParams& params [[buffer(0)]],
                                          const device ConvolutionTap* taps [[buffer(3)]]) {
    // Linear, so taps between pixels blend; a tap on a pixel centre reads it exactly.
    constexpr sampler s(mag_filter::linear, min_filter::linear, address::clamp_to_edge);
    float3 center = source.sample(s, in.texCoord).rgb;
    if (params.count == 0u && params.combine != 0u) return float4(center, 1.0f);
    float2 texel = params.spacing / float2(source.get_width(), source.get_height());
    float3 filtered = convolutionTapStart(params.combine);
    for (uint i = 0u; i < params.count; ++i) {
        ConvolutionTap tap = taps[i];
        filtered = convolutionTapCombine(filtered, source.sample(s, in.texCoord + tap.xy * texel).rgb,
                                         tap.z, params.combine);
    }
    return float4(mix(center, max(filtered, float3(0.0f)), params.blend), 1.0f);
}


// Edge antialiasing of the low-resolution image before it is upscaled. The
// scene is point-sampled, one ray per pixel, so its edges are stair-steps;
// a scaler enlarges the steps with everything else. This pass finds each
// step's edge, measures how far the edge runs to either side, and shifts the
// read toward the neighbour across it by the coverage that distance implies
// (the search of FXAA, Lottes 2011). Pixels away from edges are copied.
struct EdgeAntialiasParams {
    // 0...1: how much of the computed shift is applied.
    float strength;
    // Contrast below this fraction of the local maximum is left alone.
    float relativeThreshold;
    // Contrast below this is left alone whatever the neighbourhood.
    float absoluteThreshold;
    // 0...1: how strongly single-pixel specks are softened.
    float subpixel;
};

// Perceptual brightness that stays finite for HDR values.
inline float edgeAntialiasLuma(float3 color) {
    float y = dot(max(color, float3(0.0f)), float3(0.299f, 0.587f, 0.114f));
    return sqrt(y / (1.0f + y));
}

inline float4 edgeAntialias(texture2d<float> source, float2 uv, EdgeAntialiasParams params) {
    constexpr sampler s(mag_filter::linear, min_filter::linear, address::clamp_to_edge);
    float2 texel = 1.0f / float2(source.get_width(), source.get_height());
    float4 middle = source.sample(s, uv, level(0.0f));
    float m = edgeAntialiasLuma(middle.rgb);
    float n = edgeAntialiasLuma(source.sample(s, uv + float2(0.0f, -texel.y), level(0.0f)).rgb);
    float so = edgeAntialiasLuma(source.sample(s, uv + float2(0.0f, texel.y), level(0.0f)).rgb);
    float w = edgeAntialiasLuma(source.sample(s, uv + float2(-texel.x, 0.0f), level(0.0f)).rgb);
    float e = edgeAntialiasLuma(source.sample(s, uv + float2(texel.x, 0.0f), level(0.0f)).rgb);
    float highest = max(m, max(max(n, so), max(w, e)));
    float lowest = min(m, min(min(n, so), min(w, e)));
    float range = highest - lowest;
    if (range < max(params.absoluteThreshold, highest * params.relativeThreshold)) return middle;

    float nw = edgeAntialiasLuma(source.sample(s, uv + float2(-texel.x, -texel.y), level(0.0f)).rgb);
    float ne = edgeAntialiasLuma(source.sample(s, uv + float2(texel.x, -texel.y), level(0.0f)).rgb);
    float sw = edgeAntialiasLuma(source.sample(s, uv + float2(-texel.x, texel.y), level(0.0f)).rgb);
    float se = edgeAntialiasLuma(source.sample(s, uv + float2(texel.x, texel.y), level(0.0f)).rgb);

    // Second differences across each axis: the larger one runs across the edge.
    float acrossRows = abs(nw + sw - 2.0f * w) + 2.0f * abs(n + so - 2.0f * m) + abs(ne + se - 2.0f * e);
    float acrossColumns = abs(nw + ne - 2.0f * n) + 2.0f * abs(w + e - 2.0f * m) + abs(sw + se - 2.0f * so);
    bool horizontal = acrossRows >= acrossColumns;

    // The neighbour across the edge is the one that differs more.
    float before = horizontal ? n : w;
    float after = horizontal ? so : e;
    float gradientBefore = abs(before - m);
    float gradientAfter = abs(after - m);
    bool towardBefore = gradientBefore >= gradientAfter;
    float gradient = 0.25f * max(gradientBefore, gradientAfter);
    float step = horizontal ? texel.y : texel.x;
    if (towardBefore) step = -step;
    float edgeLuma = 0.5f * (m + (towardBefore ? before : after));

    // Walk along the edge until the brightness of the two rows either side
    // of it stops averaging to the edge's: that is where the step ends. The
    // rows are read separately, as edgeLuma was: the brightness of a blended
    // colour differs from the mean of the two brightnesses.
    float2 onEdge = uv;
    if (horizontal) onEdge.y += 0.5f * step; else onEdge.x += 0.5f * step;
    float2 along = horizontal ? float2(texel.x, 0.0f) : float2(0.0f, texel.y);
    float2 across = horizontal ? float2(0.0f, 0.5f * step) : float2(0.5f * step, 0.0f);
    const float strides[10] = { 1.0f, 1.0f, 1.0f, 1.0f, 1.5f, 2.0f, 2.0f, 2.0f, 4.0f, 8.0f };
    float2 back = onEdge, forward = onEdge;
    float backDelta = 0.0f, forwardDelta = 0.0f;
    bool backDone = false, forwardDone = false;
    for (int i = 0; i < 10 && !(backDone && forwardDone); ++i) {
        if (!backDone) {
            back -= along * strides[i];
            backDelta = 0.5f * (edgeAntialiasLuma(source.sample(s, back - across, level(0.0f)).rgb)
                               + edgeAntialiasLuma(source.sample(s, back + across, level(0.0f)).rgb)) - edgeLuma;
            backDone = abs(backDelta) >= gradient;
        }
        if (!forwardDone) {
            forward += along * strides[i];
            forwardDelta = 0.5f * (edgeAntialiasLuma(source.sample(s, forward - across, level(0.0f)).rgb)
                                  + edgeAntialiasLuma(source.sample(s, forward + across, level(0.0f)).rgb)) - edgeLuma;
            forwardDone = abs(forwardDelta) >= gradient;
        }
    }
    float backDistance = horizontal ? uv.x - back.x : uv.y - back.y;
    float forwardDistance = horizontal ? forward.x - uv.x : forward.y - uv.y;
    bool nearerBack = backDistance < forwardDistance;
    float span = backDistance + forwardDistance;
    // Only the half of the step whose end turns toward this pixel is covered.
    bool endTurnsThisWay = ((nearerBack ? backDelta : forwardDelta) < 0.0f) != (m < edgeLuma);
    float coverage = endTurnsThisWay ? 0.5f - min(backDistance, forwardDistance) / max(span, 1e-6f) : 0.0f;

    // A speck with no edge to follow is softened toward its neighbourhood.
    float average = (2.0f * (n + so + w + e) + nw + ne + sw + se) / 12.0f;
    float speck = smoothstep(0.0f, 1.0f, saturate(abs(average - m) / range));
    coverage = max(coverage, speck * speck * 0.75f * params.subpixel);

    float2 shifted = uv;
    float shift = coverage * step * params.strength;
    if (horizontal) shifted.y += shift; else shifted.x += shift;
    return float4(source.sample(s, shifted, level(0.0f)).rgb, middle.a);
}

fragment float4 edgeAntialiasFragment(MacBlitVertexOut in [[stage_in]],
                                      texture2d<float> source [[texture(0)]],
                                      constant EdgeAntialiasParams& params [[buffer(0)]]) {
    return edgeAntialias(source, in.texCoord, params);
}
