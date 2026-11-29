// Full-screen presentation passes shared by every platform: the Mac/iOS
// viewport blit (edge-adaptive or Catmull-Rom basic upscale, RCAS after MetalFX temporal, user
// convolution, edge outline) and the Vision Pro stereo convolution.
struct BlitVertexOut {
    float4 position [[position]];
    float2 texCoord;
};

vertex BlitVertexOut viewportBlitVertex(uint vertexID [[vertex_id]]) {
    BlitVertexOut out;
    float2 p;
    p.x = (vertexID == 1) ? 3.0 : -1.0;
    p.y = (vertexID == 2) ? 3.0 : -1.0;
    out.position = float4(p, 0.0, 1.0);
    out.texCoord = float2((p.x + 1.0) * 0.5, (1.0 - p.y) * 0.5);
    return out;
}

struct ViewportBlitParams {
    // x = enabled window radius (0 means off), y = strength,
    // z = threshold, w = softness.
    float4 edge;
    // x = enabled, y = blend amount, z = kernel dimension,
    // w = RCAS sharpen strength (0 = off; set only on MetalFX temporal frames).
    float4 convolution;
    // Row-major coefficients, padded to 28 values for a stable ABI.
    float4 convolutionWeights[7];
};

inline float blitConvolutionWeight(constant ViewportBlitParams& params, int index) {
    return params.convolutionWeights[index / 4][index % 4];
}

// Vision Pro's offscreen source already contains foveated physical pixels.
// Read those pixels directly; a second rate map or normalized full-texture UV
// mapping would distort the image or sample the unwritten backing-texture tail.
fragment float4 stereoConvolutionFragment(BlitVertexOut in [[stage_in]],
                                          texture2d_array<float> source [[texture(0)]],
                                          constant ViewportBlitParams& params [[buffer(0)]],
                                          constant uint4& region [[buffer(1)]],
                                          constant uint& eye [[buffer(2)]]) {
    int2 p = int2(in.position.xy);
    int2 lo = int2(region.xy);
    int2 hi = lo + int2(region.zw) - 1;
    float4 center = source.read(uint2(p), eye);
    int size = clamp(int(params.convolution.z), 1, 5);
    int radius = (size - 1) / 2;
    float3 filtered = float3(0.0f);
    // Visit only the kernel's taps (radius <= 2), in the same row-major order.
    for (int y = -radius; y <= radius; ++y) {
        for (int x = -radius; x <= radius; ++x) {
            int index = (y + radius) * size + x + radius;
            filtered += source.read(uint2(clamp(p + int2(x, y), lo, hi)), eye).rgb
                * blitConvolutionWeight(params, index);
        }
    }
    // Preserve passthrough coverage and linear EDR energy. Render attachments
    // perform sRGB encoding when required by the drawable format.
    return float4(mix(center.rgb, max(filtered, float3(0.0f)), params.convolution.y), center.a);
}

// Pre-clamp off-centre taps to the texel-centre interior so the sampler never
// hardware-clamps an out-of-range coordinate (Metal driver bug FB172520325 /
// 177318505 on some Apple-family-10 GPUs returns ZERO instead of the edge
// texel). With nearest filtering this equals working clamp-to-edge.
inline float2 blitInterior(float2 uv, float2 rcpSize) {
    return clamp(uv, rcpSize * 0.5f, 1.0f - rcpSize * 0.5f);
}

// Optimized 5-tap Catmull-Rom (bilinear taps, corner taps dropped), clamped
// to the min/max of the nearest 2x2 source texels so the negative lobes cannot
// ring on HDR highlights.
inline float3 blitCatmullRom(texture2d<float> source, float2 uv, float2 size, float2 rcpSize) {
    constexpr sampler lin(mag_filter::linear, min_filter::linear, address::clamp_to_edge);
    float2 samplePos = uv * size;
    float2 tc1 = floor(samplePos - 0.5f) + 0.5f;
    float2 f = samplePos - tc1;
    float2 w0 = f * (-0.5f + f * (1.0f - 0.5f * f));
    float2 w1 = 1.0f + f * f * (-2.5f + 1.5f * f);
    float2 w2 = f * (0.5f + f * (2.0f - 1.5f * f));
    float2 w3 = f * f * (-0.5f + 0.5f * f);
    float2 w12 = w1 + w2;
    float2 tc0 = blitInterior((tc1 - 1.0f) * rcpSize, rcpSize);
    float2 tc3 = blitInterior((tc1 + 2.0f) * rcpSize, rcpSize);
    float2 tc12 = blitInterior((tc1 + w2 / w12) * rcpSize, rcpSize);
    float3 sum = source.sample(lin, float2(tc12.x, tc0.y)).rgb * (w12.x * w0.y)
               + source.sample(lin, float2(tc0.x, tc12.y)).rgb * (w0.x * w12.y)
               + source.sample(lin, tc12).rgb * (w12.x * w12.y)
               + source.sample(lin, float2(tc3.x, tc12.y)).rgb * (w3.x * w12.y)
               + source.sample(lin, float2(tc12.x, tc3.y)).rgb * (w12.x * w3.y);
    float weight = w12.x * w0.y + w0.x * w12.y + w12.x * w12.y + w3.x * w12.y + w12.x * w3.y;
    float3 result = sum / weight;

    int2 maxCoord = int2(size) - 1;
    int2 i0 = clamp(int2(tc1 - 0.5f), int2(0), maxCoord);
    int2 i1 = clamp(i0 + 1, int2(0), maxCoord);
    float3 a = source.read(uint2(i0)).rgb;
    float3 b = source.read(uint2(i1.x, i0.y)).rgb;
    float3 c = source.read(uint2(i0.x, i1.y)).rgb;
    float3 d = source.read(uint2(i1)).rgb;
    return clamp(result, min(min(a, b), min(c, d)), max(max(a, b), max(c, d)));
}

// Edge-adaptive upsampling after AMD FSR 1.0's EASU: a 12-tap Lanczos-like
// kernel that is rotated along, and stretched across, the local luma gradient,
// so an edge is reconstructed along its direction instead of as a staircase.
// FSR expects a perceptual 0..1 signal; the taps are run through a reversible
// tonemap (c / (1 + max(c))) so linear EDR highlights do not swamp the
// direction estimate or ring, and the result is clamped to the nearest 2x2.
inline float3 blitEASUTonemap(float3 c) {
    c = max(c, float3(0.0f));
    return c / (1.0f + max(c.r, max(c.g, c.b)));
}

inline float blitEASULuma(float3 c) {
    return c.b * 0.5f + (c.r * 0.5f + c.g);
}

// Accumulates direction and edge length for one bilinear quadrant from the
// '+' of lumas around it:   a
//                         b c d
//                           e
inline void blitEASUSet(thread float2& dir, thread float& len, float w,
                        float lA, float lB, float lC, float lD, float lE) {
    float dc = lD - lC;
    float cb = lC - lB;
    float lenX = 1.0f / max(max(abs(dc), abs(cb)), 1e-5f);
    float dirX = lD - lB;
    dir.x += dirX * w;
    lenX = saturate(abs(dirX) * lenX);
    len += lenX * lenX * w;
    float ec = lE - lC;
    float ca = lC - lA;
    float lenY = 1.0f / max(max(abs(ec), abs(ca)), 1e-5f);
    float dirY = lE - lA;
    dir.y += dirY * w;
    lenY = saturate(abs(dirY) * lenY);
    len += lenY * lenY * w;
}

inline void blitEASUTap(thread float3& colour, thread float& weight, float2 off,
                        float2 dir, float2 len, float lob, float clp, float3 c) {
    float2 v = float2(off.x * dir.x + off.y * dir.y, off.x * (-dir.y) + off.y * dir.x) * len;
    float d2 = min(dot(v, v), clp);
    float wB = 0.4f * d2 - 1.0f;
    float wA = lob * d2 - 1.0f;
    wB *= wB;
    wA *= wA;
    wB = 1.5625f * wB - 0.5625f;
    float w = wB * wA;
    colour += c * w;
    weight += w;
}

inline float3 blitEASU(texture2d<float> source, float2 uv, float2 size) {
    float2 pp = uv * size - 0.5f;
    float2 fp = floor(pp);
    pp -= fp;
    int2 base = int2(fp);
    int2 maxCoord = int2(size) - 1;
    // 12 taps:    b c
    //           e f g h
    //           i j k l
    //             n o
    #define BLIT_EASU_TAP(x, y) blitEASUTonemap(source.read(uint2(clamp(base + int2(x, y), int2(0), maxCoord))).rgb)
    float3 b = BLIT_EASU_TAP(0, -1), c = BLIT_EASU_TAP(1, -1);
    float3 e = BLIT_EASU_TAP(-1, 0), f = BLIT_EASU_TAP(0, 0), g = BLIT_EASU_TAP(1, 0), h = BLIT_EASU_TAP(2, 0);
    float3 i = BLIT_EASU_TAP(-1, 1), j = BLIT_EASU_TAP(0, 1), k = BLIT_EASU_TAP(1, 1), l = BLIT_EASU_TAP(2, 1);
    float3 n = BLIT_EASU_TAP(0, 2), o = BLIT_EASU_TAP(1, 2);
    #undef BLIT_EASU_TAP
    float bL = blitEASULuma(b), cL = blitEASULuma(c), eL = blitEASULuma(e), fL = blitEASULuma(f);
    float gL = blitEASULuma(g), hL = blitEASULuma(h), iL = blitEASULuma(i), jL = blitEASULuma(j);
    float kL = blitEASULuma(k), lL = blitEASULuma(l), nL = blitEASULuma(n), oL = blitEASULuma(o);

    float2 dir = float2(0.0f);
    float len = 0.0f;
    blitEASUSet(dir, len, (1.0f - pp.x) * (1.0f - pp.y), bL, eL, fL, gL, jL);
    blitEASUSet(dir, len, pp.x * (1.0f - pp.y), cL, fL, gL, hL, kL);
    blitEASUSet(dir, len, (1.0f - pp.x) * pp.y, fL, iL, jL, kL, nL);
    blitEASUSet(dir, len, pp.x * pp.y, gL, jL, kL, lL, oL);

    float dirR = dot(dir, dir);
    bool flat = dirR < (1.0f / 32768.0f);
    dir = flat ? float2(1.0f, 0.0f) : dir * rsqrt(dirR);
    len = len * 0.5f;
    len *= len;
    float stretch = dot(dir, dir) / max(abs(dir.x), abs(dir.y));
    float2 len2 = float2(1.0f + (stretch - 1.0f) * len, 1.0f - 0.5f * len);
    float lob = 0.5f + ((0.25f - 0.04f) - 0.5f) * len;
    float clp = 1.0f / lob;

    float3 colour = float3(0.0f);
    float weight = 0.0f;
    blitEASUTap(colour, weight, float2(0.0f, -1.0f) - pp, dir, len2, lob, clp, b);
    blitEASUTap(colour, weight, float2(1.0f, -1.0f) - pp, dir, len2, lob, clp, c);
    blitEASUTap(colour, weight, float2(-1.0f, 1.0f) - pp, dir, len2, lob, clp, i);
    blitEASUTap(colour, weight, float2(0.0f, 1.0f) - pp, dir, len2, lob, clp, j);
    blitEASUTap(colour, weight, float2(0.0f, 0.0f) - pp, dir, len2, lob, clp, f);
    blitEASUTap(colour, weight, float2(-1.0f, 0.0f) - pp, dir, len2, lob, clp, e);
    blitEASUTap(colour, weight, float2(1.0f, 1.0f) - pp, dir, len2, lob, clp, k);
    blitEASUTap(colour, weight, float2(2.0f, 1.0f) - pp, dir, len2, lob, clp, l);
    blitEASUTap(colour, weight, float2(2.0f, 0.0f) - pp, dir, len2, lob, clp, h);
    blitEASUTap(colour, weight, float2(1.0f, 0.0f) - pp, dir, len2, lob, clp, g);
    blitEASUTap(colour, weight, float2(1.0f, 2.0f) - pp, dir, len2, lob, clp, o);
    blitEASUTap(colour, weight, float2(0.0f, 2.0f) - pp, dir, len2, lob, clp, n);

    float3 lo = min(min(f, g), min(j, k));
    float3 hi = max(max(f, g), max(j, k));
    float3 t = clamp(colour / weight, lo, hi);
    // Invert the tonemap (t < 1 by construction; guard the limit).
    return t / max(1.0f - max(t.r, max(t.g, t.b)), 1e-4f);
}

// RCAS (Robust Contrast Adaptive Sharpening, AMD FSR 1.0), ported from the
// deleted RCAS.h (6b483dd2) to texture2d. Runs only on 1:1 sources (MetalFX
// temporal output): `e` is the centre texel and the cross taps are its four
// nearest neighbours. HDR-safe: the noise term is a
// ratio of luma differences (scale-invariant for linear EDR), and the result
// is clamped to the neighbourhood, so no value leaves the local [min, max].
inline float3 blitRCAS(texture2d<float> source, float2 uv, float3 e,
                       float2 rcpSize, float strength) {
    constexpr sampler nearest(mag_filter::nearest, min_filter::nearest, address::clamp_to_edge);
    float3 b = source.sample(nearest, blitInterior(uv + float2(0.0f, -rcpSize.y), rcpSize)).rgb;
    float3 d = source.sample(nearest, blitInterior(uv + float2(-rcpSize.x, 0.0f), rcpSize)).rgb;
    float3 f = source.sample(nearest, blitInterior(uv + float2(rcpSize.x, 0.0f), rcpSize)).rgb;
    float3 h = source.sample(nearest, blitInterior(uv + float2(0.0f, rcpSize.y), rcpSize)).rgb;
    const float3 kLuma = float3(0.5f, 1.0f, 0.5f);
    float bL = dot(b, kLuma), dL = dot(d, kLuma), eL = dot(e, kLuma);
    float fL = dot(f, kLuma), hL = dot(h, kLuma);
    float3 mn4 = min(min(b, d), min(f, h));
    float3 mx4 = max(max(b, d), max(f, h));
    float maxL = max(max(bL, dL), max(fL, hL));
    float minL = min(min(bL, dL), min(fL, hL));
    // Relative floor instead of 1/255: EDR luma is unbounded, so an absolute
    // 8-bit floor would over-suppress dark detail and under-suppress highlights.
    float nz = abs(0.25f * (bL + dL + fL + hL) - eL) / max(maxL - minL, max(maxL, 1e-4f) * (1.0f / 255.0f));
    float ns = saturate(1.0f - nz);
    float w = max(-0.125f, -0.125f * strength * ns);
    float3 result = (b + d + f + h) * w + e * (1.0f + 4.0f * (-w));
    return clamp(result, min(mn4, e), max(mx4, e));
}

fragment float4 viewportBlitFragment(BlitVertexOut in [[stage_in]],
                                texture2d<float> source [[texture(0)]],
                                constant ViewportBlitParams& params [[buffer(0)]]) {
    constexpr sampler s(mag_filter::nearest, min_filter::nearest, address::clamp_to_edge);
    constexpr sampler lin(mag_filter::linear, min_filter::linear, address::clamp_to_edge);
    float2 size = float2(source.get_width(), source.get_height());
    float2 rcpSize = 1.0f / size;
    // One output pixel in UV. texCoord is affine in screen space, so its
    // derivatives are exact constants (1 / destination size).
    float2 outTexel = abs(float2(dfdx(in.texCoord.x), dfdy(in.texCoord.y)));
    // Basic upscale: the source is the low-resolution raymarch target.
    // MetalFX outputs and native post-filtering are 1:1 and keep the exact
    // nearest path, so those frames stay byte-identical.
    bool upsampling = outTexel.x * size.x < 0.999f || outTexel.y * size.y < 0.999f;
    // convolutionWeights[6].y selects the basic upscale filter (the kernel
    // itself only uses 25 of the 28 slots): 0 = Catmull-Rom, 1 = edge-adaptive.
    float3 color;
    if (!upsampling) {
        color = source.sample(s, in.texCoord).rgb;
    } else if (params.convolutionWeights[6].y > 0.5f) {
        color = blitEASU(source, in.texCoord, size);
    } else {
        color = blitCatmullRom(source, in.texCoord, size, rcpSize);
    }

    // Sharpen strength is only ever set for MetalFX temporal frames, whose
    // source is already at output size.
    if (params.convolution.w > 0.0f && !upsampling) {
        color = blitRCAS(source, in.texCoord, color, rcpSize, params.convolution.w);
    }

    if (params.convolution.x > 0.0f) {
        int size = clamp(int(params.convolution.z), 1, 5);
        int radius = (size - 1) / 2;
        // Taps are spaced in OUTPUT texels so the kernel looks the same on
        // every path (at 1:1 outTexel equals the source texel).
        float3 filtered = float3(0.0f);
        for (int y = -radius; y <= radius; ++y) {
            for (int x = -radius; x <= radius; ++x) {
                int index = (y + radius) * size + (x + radius);
                float2 uv = in.texCoord + float2(x, y) * outTexel;
                float3 tap = upsampling ? source.sample(lin, uv).rgb : source.sample(s, uv).rgb;
                filtered += tap * blitConvolutionWeight(params, index);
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
            // On basic the centre is now Catmull-Rom, so gradients are smooth
            // per output pixel instead of stepping at source-texel boundaries.
            float luma = dot(color, lumaWeights);
            gradient = length(float2(dfdx(luma), dfdy(luma)));
        } else {
            // Wider user-selected windows opt into four taps, offset in OUTPUT
            // texels so the outline width matches on every path.
            float2 offset = params.edge.x * outTexel;
            float3 l, r, t, b;
            if (upsampling) {
                l = source.sample(lin, in.texCoord - float2(offset.x, 0.0f)).rgb;
                r = source.sample(lin, in.texCoord + float2(offset.x, 0.0f)).rgb;
                t = source.sample(lin, in.texCoord - float2(0.0f, offset.y)).rgb;
                b = source.sample(lin, in.texCoord + float2(0.0f, offset.y)).rgb;
            } else {
                l = source.sample(s, in.texCoord - float2(offset.x, 0.0f)).rgb;
                r = source.sample(s, in.texCoord + float2(offset.x, 0.0f)).rgb;
                t = source.sample(s, in.texCoord - float2(0.0f, offset.y)).rgb;
                b = source.sample(s, in.texCoord + float2(0.0f, offset.y)).rgb;
            }
            gradient = 0.5f * length(float2(dot(r, lumaWeights) - dot(l, lumaWeights),
                                            dot(b, lumaWeights) - dot(t, lumaWeights)));
        }
        float softness = max(params.edge.w, 0.001f);
        float outline = smoothstep(params.edge.z, params.edge.z + softness, gradient);
        color = mix(color, float3(0.0f), outline * params.edge.y);
    }

    return float4(color, 1.0);
}
