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
    if (params.spatial == 1) {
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

// Enlarges the picture of an engine that traces edges with rays of their own, in place of the scaler. Where the four texels around
// this pixel agree they are blended. Elsewhere the surrounding ones are weighted along the edge, which the slopes between them
// show, and parted into the two sides of it, by the two of the four that differ most. The two sides' colours are then mixed by
// how much of each is at this pixel, a little steeper than a blend, and held to the range of the four, so nothing rings.
// It works on the square root of light, and returns light.
inline float3 enlargedAlongEdges(texture2d_array<float> picture, constant FoveatedUpscaleLandingParams& params, float2 corner) {
    const int2 first = int2(floor(corner)), last = int2(params.contentSize) - 1; const half2 t = half2(corner - floor(corner));
    half3 c[16]; half l[16];
    // Held well inside what half precision squares without running over.
    #define TEXEL(x, y) half3(min(params.colorEncoding == kFoveatedUpscaleEncodingSquareRoot ? max(picture.read(uint2(clamp(first + int2(x, y), int2(0), last)), params.eye).rgb, 0.0f) \
                                                                                            : sqrt(max(picture.read(uint2(clamp(first + int2(x, y), int2(0), last)), params.eye).rgb, 0.0f)), 128.0f))
    c[5] = TEXEL(0, 0); c[6] = TEXEL(1, 0); c[9] = TEXEL(0, 1); c[10] = TEXEL(1, 1);
    const half3 low = min(min(c[5], c[6]), min(c[9], c[10])), high = max(max(c[5], c[6]), max(c[9], c[10])), wide = high - low;
    if (max3(wide.x, wide.y, wide.z) <= 0.02h) { const float3 v = float3(mix(mix(c[5], c[6], t.x), mix(c[9], c[10], t.x), t.y)); return v * v; }
    for (int i = 0; i < 16; ++i) {
        if (!(i == 5 || i == 6 || i == 9 || i == 10)) c[i] = TEXEL(i % 4 - 1, i / 4 - 1);
        l[i] = dot(c[i], half3(0.299h, 0.587h, 0.114h));
    }
    #undef TEXEL
    // Which way the edge runs, as the direction of the steepest slope.
    half3 slopes = 0;
    for (int y = 0; y < 3; ++y) for (int x = 0; x < 3; ++x) {
        const int i = y * 4 + x; const half a = l[i + 5] - l[i], b = l[i + 1] - l[i + 4]; const half2 g = half2(a + b, a - b), d = half2(x - 0.5h, y - 0.5h) - t;
        slopes += max(0.0h, 1.0h - 0.45h * dot(d, d)) * half3(g.x * g.x, g.y * g.y, g.x * g.y);
    }
    const float2 twice = float2(slopes.x - slopes.y, 2.0f * slopes.z); const float r = length(twice), clear = r / (slopes.x + slopes.y + 1e-5f);
    const half2 across = half2(normalize(twice.x < 0.0f ? float2(twice.y, r - twice.x + 1e-9f) : float2(twice.x + r + 1e-9f, twice.y)));
    const half over = 4.0h, along = over / half((1.0f + 3.0f * clear) * (1.0f + 3.0f * clear));
    // The two of the four that differ most: one for each side.
    half3 a = c[10], axis = c[5] - c[10]; half most = dot(axis, axis);
    const half3 apart[5] = { c[6] - c[9], c[5] - c[6], c[9] - c[10], c[5] - c[9], c[6] - c[10] }, ends[5] = { c[9], c[6], c[10], c[9], c[10] };
    for (int i = 0; i < 5; ++i) { const half m = dot(apart[i], apart[i]); if (m > most) { most = m; a = ends[i]; axis = apart[i]; } }
    const float3 share = 2.0f * float3(axis) / (float(most) + 1e-6f); half3 one = 0, other = 0; half ones = 0, others = 0;
    for (int i = 0; i < 16; ++i) {
        const int x = i % 4, y = i / 4; const bool side = x == 0 || x == 3, top = y == 0 || y == 3; if (side && top) continue;
        const half2 d = half2(x - 1, y - 1) - t; const half u = dot(d, across), v = dot(d, half2(-across.y, across.x)), e = u * u * over + v * v * along;
        half w = exp(-0.5h * e) * (1.0h - 0.15h * e); if (side || top) w *= saturate(2.0h - max(abs(d.x), abs(d.y)));
        const half z = half(saturate(dot(float3(c[i] - a), share) - 0.5f)); one += w * (1.0h - z) * c[i]; ones += w * (1.0h - z); other += w * z * c[i]; others += w * z;
    }
    const half part = saturate(others / (ones + others)), steep = mix(1.0h, 1.5h, smoothstep(0.05h, 0.101h, sqrt(most))), to = saturate((part - 0.5h) * steep + 0.5h);
    const float3 v = float3(clamp(mix(one / max(ones, 1e-3h), other / max(others, 1e-3h), to), low, high)); return v * v;
}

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
        if (params.spatial == 2) {
            rgb = enlargedAlongEdges(lowColor, params, corner);
        } else {
            float3 low = min(min(c00.rgb, c10.rgb), min(c01.rgb, c11.rgb));
            float3 high = max(max(c00.rgb, c10.rgb), max(c01.rgb, c11.rgb));
            float3 scaled = foveatedUpscaleDecodeColor(reconstructed.read(uint2(in.position.xy), params.eye).rgb,
                                                       params.colorEncoding);
            rgb = clamp(scaled, low, high);
        }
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
    // x = enabled, y = blend amount, z = kernel dimension, w = mono edge smoothing.
    float4 convolution;
    // Row-major coefficients, padded to 28 values for a stable ABI.
    float4 convolutionWeights[7];
};

// Post-process constants are separate from the raymarch Uniforms ABI. The
// indices mirror the float slots of ViewportBlitParams, including its padding.
// They start above the last Uniforms word, whose constants start at 128
// (FC_BASE in Scripts/shader_parameter_layout.py).
static_assert(128 + sizeof(Uniforms) / 4 <= 4096,
              "Uniforms word constants reach the post-process constants: move both bases apart");
#define POST_SCALARS(M) M(edgeRadius, 0) M(edgeStrength, 1) M(edgeThreshold, 2) M(edgeSoftness, 3) \
                        M(convolutionEnabled, 4) M(convolutionBlend, 5) M(convolutionSize, 6) M(edgeSmoothing, 7) M(edgeAA, 33)
#define POST_WEIGHTS(M) M(0) M(1) M(2) M(3) M(4) M(5) M(6) M(7) M(8) M(9) M(10) M(11) M(12) \
                        M(13) M(14) M(15) M(16) M(17) M(18) M(19) M(20) M(21) M(22) M(23) M(24)
#define POST_DECLARE(name, slot) constant uint post_##name [[function_constant(4096 + slot)]];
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

// One tap of an eye's physical pixels, held inside the region that was drawn.
inline float3 stereoConvolutionTap(texture2d_array<float> source, uint eye, int2 p, int2 offset,
                                   int2 lo, int2 hi) {
    return source.read(uint2(clamp(p + offset, lo, hi)), eye).rgb;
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
        float3 filtered = float3(0.0f);
        // Visit only the kernel's taps (radius <= 2), in the same row-major order.
        for (int y = -radius; y <= radius; ++y) {
            for (int x = -radius; x <= radius; ++x) {
                int index = (y + radius) * size + x + radius;
                filtered += stereoConvolutionTap(source, eye, p, int2(x, y), lo, hi)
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

inline float monoEdgeMask(texture2d<float> source, float2 uv, float2 dx, float2 dy,
                          float radius, float smoothing, float threshold, float softness) {
    constexpr sampler linearSampler(filter::linear, address::clamp_to_edge);
    float2 gradientXY = 0.0f;
    for (int side = -1; side <= 1; side += 2) {
        float2 x = uv + float(side) * radius * dx;
        float2 y = uv + float(side) * radius * dy;
        float3 column = source.sample(linearSampler, x - smoothing * dy).rgb
                      + source.sample(linearSampler, x + smoothing * dy).rgb;
        float3 row = source.sample(linearSampler, y - smoothing * dx).rgb
                   + source.sample(linearSampler, y + smoothing * dx).rgb;
        gradientXY += float(side) * float2(dot(column, postLumaWeights), dot(row, postLumaWeights));
    }
    float gradient = 0.25f * length(gradientXY);
    return smoothstep(threshold, threshold + max(softness, 0.001f), gradient);
}

constant bool readsMonoParams = readsBlitParams || !is_function_constant_defined(post_edgeSmoothing)
    || !is_function_constant_defined(post_edgeAA);

fragment float4 macBlitFragment(MacBlitVertexOut in [[stage_in]],
                                texture2d<float> source [[texture(0)]],
                                constant MacBlitParams& params [[buffer(0), function_constant(readsMonoParams)]]) {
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

    float radius = POST_PARAM(edgeRadius, params.edge.x);
    if (radius > 0.0f) {
        // Offsets are in drawable pixels, including when the source is scaled.
        float2 dx = dfdx(in.texCoord);
        float2 dy = dfdy(in.texCoord);
        float smoothing = POST_PARAM(edgeSmoothing, params.convolution.w);
        float threshold = POST_PARAM(edgeThreshold, params.edge.z);
        float softness = POST_PARAM(edgeSoftness, params.edge.w);
        float aa = POST_PARAM(edgeAA, params.convolutionWeights[6].y);
        float mask = monoEdgeMask(source, in.texCoord, dx, dy, radius, smoothing, threshold, softness);
        if (aa > 0.0f) {
            // Integrate coverage after thresholding. Only the outline is supersampled.
            float coverage = 0.0f;
            for (int i = 0; i < 4; ++i) {
                float2 uv = in.texCoord + ((i & 1) ? 0.25f : -0.25f) * dx
                                       + ((i & 2) ? 0.25f : -0.25f) * dy;
                coverage += monoEdgeMask(source, uv, dx, dy, radius, smoothing, threshold, softness);
            }
            mask = mix(mask, coverage * 0.25f, aa);
        }
        color *= 1.0f - mask * POST_PARAM(edgeStrength, params.edge.y);
    }

    return float4(color, 1.0);
}

#undef POST_PARAM

// Kernels larger than the 5×5 the blit parameters hold, and the brightest /
// darkest combines, are drawn from a list of the taps that contribute.
// ConvolutionTapProgram (Swift) writes both structures.
struct ConvolutionTapParams {
    float blend;
    uint count;
    // 0 = weighted sum, 1 = brightest weighted tap, 2 = darkest tap,
    // 3 = folded sum, two taps per texel (one weight per AA subsample),
    // 4 = Difference of Gaussians.
    // 5-7 are only used when the kernel centre is a texel centre of the
    // source (ConvolutionTapFilter.bind, `aligned`): 5 = folded sum of
    // whole-texel taps read exactly instead of filtered; 7 = weighted sum of
    // bilinear reads at the taps' offsets. (6 is unused.)
    uint combine;
    float sampleSpacing;
    float smoothing;
    float antiAliasing;
    // Difference of Gaussians only.
    float threshold;
    float softness;
    float lineWidth;
    float ratio;
    // 0 = ink (darken edges over colour), 1 = blackout (coloured edges over black).
    uint style;
};

// xy = offset from the centre in pixels, z = weight.
typedef float4 ConvolutionTap;

inline float3 convolutionTapCombine(float3 result, float3 sample, float weight, uint combine) {
    if (combine == 1u) return max(result, sample * weight);
    if (combine == 2u) return min(result, sample / weight);
    return result + sample * weight;
}

inline float3 convolutionTapStart(uint combine) {
    return combine == 2u ? float3(MAXFLOAT) : float3(0.0f);
}

// Pixel coordinates use half-integer centers. Keep stereo samples inside the
// drawn region, including the subpixel samples at the boundary of each eye.
inline float3 convolutionRead(texture2d<float> source, uint eye, float2 p, float2 lo, float2 hi) {
    constexpr sampler linearFilter(coord::pixel, filter::linear, address::clamp_to_edge);
    return source.sample(linearFilter, p).rgb;
}

inline float3 convolutionRead(texture2d_array<float> source, uint eye, float2 p, float2 lo, float2 hi) {
    constexpr sampler linearFilter(coord::pixel, filter::linear, address::clamp_to_edge);
    return source.sample(linearFilter, clamp(p, lo, hi), eye).rgb;
}

// The texel whose centre is `p` (a half-integer position), clamped to the
// readable region as clamp_to_edge would: the value convolutionRead filters
// to there, without the sampler's filtering cost.
inline float3 convolutionTexel(texture2d<float> source, uint eye, float2 p, float2 lo, float2 hi) {
    return source.read(uint2(clamp(p, lo, hi))).rgb;
}

inline float3 convolutionTexel(texture2d_array<float> source, uint eye, float2 p, float2 lo, float2 hi) {
    return source.read(uint2(clamp(p, lo, hi)), eye).rgb;
}

template<typename Source>
inline float3 convolutionResult(Source source, uint eye, float2 center, float2 lo, float2 hi,
                                constant ConvolutionTapParams& params,
                                const device ConvolutionTap* taps) {
    // Difference of Gaussians (ConvolutionEffect.Mode.differenceOfGaussians).
    // Taps hold a narrow (σ = 1) and a wide (σ = ratio) Gaussian on a grid
    // of sampleSpacing display pixels, sized to span the upscaled blocks.
    // Their difference of perceptual luma crosses zero along edges at that
    // scale, where the stair steps are already blurred away, so a line of
    // fixed width drawn along the crossing is smooth. The difference's
    // gradient, from the same reads, gives the distance to the crossing and
    // the edge's contrast.
    if (params.combine == 4u) {
        float3 blurred = 0.0f;
        float difference = 0.0f;
        float2 gradient = 0.0f;
        float inverseWide = 1.0f / max(params.ratio * params.ratio, 1e-4f);
        for (uint i = 0; i < params.count; ++i) {
            ConvolutionTap tap = taps[i];
            float3 color = convolutionRead(source, eye, center + tap.xy * params.sampleSpacing, lo, hi);
            float perceived = sqrt(max(dot(color, postLumaWeights), 0.0f));
            blurred += color * tap.z;
            difference += perceived * (tap.z - tap.w);
            gradient += perceived * tap.xy * (tap.z - tap.w * inverseWide);
        }
        float3 original = convolutionRead(source, eye, center, lo, hi);
        float slope = length(gradient);
        float edgeWeight = smoothstep(params.threshold, params.threshold + max(params.softness, 1e-4f), slope);
        float toCrossing = abs(difference) / max(slope / max(params.sampleSpacing, 1e-4f), 1e-6f);
        float halfWidth = 0.5f * params.lineWidth;
        // Below one pixel the line fades rather than thins: 0 draws none.
        float lineMask = (1.0f - smoothstep(halfWidth - 0.5f, halfWidth + 0.5f, toCrossing))
            * edgeWeight * saturate(params.lineWidth);
        float nearEdge = (1.0f - smoothstep(0.0f, params.sampleSpacing, toCrossing)) * edgeWeight;
        if (params.style == 1u) {
            // Blackout: the outline alone, in the colour of the edge's bright
            // side. The narrow blur carries it across the crossing, where the
            // pixel itself may be the dark side; doubled because a step edge
            // halves it there.
            float3 lineColor = max(original, 2.0f * blurred);
            return max(lineColor * lineMask, float3(0.0f));
        }
        float3 base = mix(original, blurred, params.smoothing * nearEdge);
        // Colour kept, edges darkened, as postEdgeOutline does: the fragment's
        // blend by Amount makes this color · (1 − line · Amount).
        return max(base * (1.0f - lineMask), float3(0.0f));
    }
    // Folded sum (ConvolutionTapProgram.foldedSum): spacing, smoothing and
    // the bilinear weights are already in the taps, so each texel is read
    // once at a whole-pixel offset and feeds all four subsamples.
    if (params.combine == 3u) {
        float3 r0 = 0.0f, r1 = 0.0f, r2 = 0.0f, r3 = 0.0f;
        for (uint i = 0; i < params.count; ++i) {
            float4 a = taps[2u * i];
            float4 b = taps[2u * i + 1u];
            float3 color = convolutionRead(source, eye, center + a.xy, lo, hi);
            r0 += color * a.z;
            r1 += color * a.w;
            r2 += color * b.x;
            r3 += color * b.y;
        }
        return 0.25f * (max(r0, float3(0.0f)) + max(r1, float3(0.0f))
                      + max(r2, float3(0.0f)) + max(r3, float3(0.0f)));
    }
    // A plain weighted sum at a texel-centred kernel: 5 = folded whole-texel
    // taps read exactly (the sum combine 0 makes of them, without filtering),
    // 7 = Smoothing's bilinear reads, each position read once
    // (ConvolutionTapProgram.mergedReads).
    // Separate loops: a per-tap select between the two reads cost time in
    // the measured anti-aliased variant of this loop.
    if (params.combine == 5u) {
        float3 result = 0.0f;
        for (uint i = 0; i < params.count; ++i) {
            ConvolutionTap tap = taps[i];
            result = result + convolutionTexel(source, eye, center + tap.xy, lo, hi) * tap.z;
        }
        return max(result, float3(0.0f));
    }
    if (params.combine == 7u) {
        float3 result = 0.0f;
        for (uint i = 0; i < params.count; ++i) {
            ConvolutionTap tap = taps[i];
            result = result + convolutionRead(source, eye, center + tap.xy, lo, hi) * tap.z;
        }
        return max(result, float3(0.0f));
    }
    // Smoothing filters each input tap. AA integrates the finished kernel,
    // including its nonlinear min/max and negative-value clipping.
    float3 total = 0.0f;
    uint samples = params.antiAliasing > 0.0f ? 4u : 1u;
    for (uint j = 0; j < samples; ++j) {
        float2 offset = float2((j & 1u) ? 1 : -1, (j & 2u) ? 1 : -1) * (0.25f * params.antiAliasing);
        float3 result = convolutionTapStart(params.combine);
        for (uint i = 0; i < params.count; ++i) {
            ConvolutionTap tap = taps[i];
            float2 p = center + offset + tap.xy * params.sampleSpacing;
            float3 color;
            if (params.smoothing > 0.0f) {
                float2 a = float2(0.5f, 0.5f) * params.smoothing;
                float2 b = float2(a.x, -a.y);
                color = 0.25f * (convolutionRead(source, eye, p-a, lo, hi)
                               + convolutionRead(source, eye, p+a, lo, hi)
                               + convolutionRead(source, eye, p-b, lo, hi)
                               + convolutionRead(source, eye, p+b, lo, hi));
            } else {
                color = convolutionRead(source, eye, p, lo, hi);
            }
            result = convolutionTapCombine(result, color, tap.z, params.combine);
        }
        total += max(result, float3(0.0f));
    }
    return total / float(samples);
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
    float3 filtered = convolutionResult(source, eye, float2(p) + 0.5f, float2(lo) + 0.5f,
                                        float2(hi) + 0.5f, params, taps);
    return float4(mix(center.rgb, filtered, params.blend), center.a);
}

fragment float4 macTapConvolutionFragment(MacBlitVertexOut in [[stage_in]],
                                          texture2d<float> source [[texture(0)]],
                                          constant ConvolutionTapParams& params [[buffer(0)]],
                                          const device ConvolutionTap* taps [[buffer(3)]]) {
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    if (params.count == 0u && params.combine != 0u) return float4(source.sample(s, in.texCoord).rgb, 1.0f);
    float2 size = float2(source.get_width(), source.get_height());
    // Combines 5-7 are bound only when the source is the size of the target,
    // so this pixel's centre is exactly the centre of the texel under it.
    float2 kernelCenter = params.combine >= 5u ? floor(in.position.xy) + 0.5f : in.texCoord * size;
    float3 filtered = convolutionResult(source, 0u, kernelCenter, float2(0.5f),
                                        size - 0.5f, params, taps);
    // At full Amount the picture itself does not show: skip reading it.
    if (params.blend == 1.0f) return float4(filtered, 1.0f);
    float3 center = source.sample(s, in.texCoord).rgb;
    return float4(mix(center, filtered, params.blend), 1.0f);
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
    // Reaches 51.5 pixels each way. A near-horizontal edge is a run of steps
    // 50-100 pixels long, and a search that stops short of a step's ends
    // ramps only part of it, leaving the stair visible: on a CPU model of
    // this pass the two wide strides at the end cut the coverage error of
    // 48-96 pixel steps by 40-60% and leave shorter steps as they were.
    // Only pixels on such long steps take them.
    const float strides[12] = { 1.0f, 1.0f, 1.0f, 1.0f, 1.5f, 2.0f, 2.0f, 2.0f, 4.0f, 8.0f, 12.0f, 16.0f };
    float2 back = onEdge, forward = onEdge;
    float backDelta = 0.0f, forwardDelta = 0.0f;
    bool backDone = false, forwardDone = false;
    for (int i = 0; i < 12 && !(backDone && forwardDone); ++i) {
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
