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
    // x = enabled, y = blend amount, z = kernel dimension, w = overshoot
    // bound for applyScreenSpaceConvolution (negative = unbounded). The Mac
    // blit ignores w.
    float4 convolution;
    // Row-major coefficients, padded to 28 values for a stable ABI.
    float4 convolutionWeights[7];
};

inline float macConvolutionWeight(constant MacBlitParams& params, int index) {
    return params.convolutionWeights[index / 4][index % 4];
}

// MARK: - Screen-space convolution (Vision Pro)
//
// The compositor's drawable is foveated: one physical texel covers about one
// display pixel at the gaze point but several in the periphery, and several
// everywhere at a low renderQuality. A kernel applied with integer taps in that
// physical space has a footprint that grows with the texel, so a sharpen's halo
// becomes the large blocky rings of the first implementation. These helpers put
// every tap in SCREEN (display) pixels instead: the output texel centre is mapped
// to screen space through the rasterization rate map, offset by the kernel offset
// there, mapped back to physical space and sampled bilinearly. The kernel's
// footprint is then constant in display pixels wherever it lands.

// How one convolution reads its source for one eye. applyScreenSpaceConvolution
// is written against this rather than against the stereo pass, so a pass that
// runs at output resolution (an upscaler resolve, whose output pixels ARE screen
// pixels) can reuse the core by passing its own pixel centre as `screen`.
struct ConvolutionTapMapping {
    // Texel-centre bounds every tap is clamped to, in source texels: the region
    // the producing pass actually wrote, inset by half a texel so the bilinear
    // footprint never reaches a texel outside it.
    float2 lo;
    float2 hi;
    float2 inverseSourceSize;
    uint slice;
    // false: screen space IS source texel space (an unfoveated source, or the
    // legacy physical-texel footprint kept for A/B comparison).
    bool mapped;
    uint layer;
    constant rasterization_rate_map_data* map;
};

inline float2 convolutionSourcePosition(thread const ConvolutionTapMapping& mapping, float2 screen) {
    if (!mapping.mapped) { return screen; }
    rasterization_rate_map_decoder decoder(*mapping.map);
    return decoder.map_screen_to_physical_coordinates(screen, mapping.layer);
}

inline float2 convolutionScreenPosition(thread const ConvolutionTapMapping& mapping, float2 physical) {
    if (!mapping.mapped) { return physical; }
    rasterization_rate_map_decoder decoder(*mapping.map);
    return decoder.map_physical_to_screen_coordinates(physical, mapping.layer);
}

// Applies the kernel in `params` around `screen`, a pixel centre in the
// mapping's screen space. `center` is the exact source value at the output
// texel; its alpha (passthrough coverage) passes through untouched.
//
// params.convolution.w selects the overshoot bound. A non-negative w clamps the
// filtered colour to the min/max of the 3×3 screen-pixel neighbourhood, widened
// by w × that range: energy-preserving kernels with negative lobes (sharpen)
// then steepen an edge without ringing, where on EDR values the overshoot would
// otherwise be unbounded. A negative w keeps the kernel's own response (edge
// detect, emboss, gain), which would be destroyed by a neighbourhood clamp.
// Either way the result is floored at zero and capped at the largest finite
// half, so an rgba16Float target never stores a negative or infinite colour.
inline float4 applyScreenSpaceConvolution(texture2d_array<float> source,
                                          float4 center,
                                          float2 screen,
                                          thread const ConvolutionTapMapping& mapping,
                                          constant MacBlitParams& params) {
    constexpr sampler bilinear(filter::linear, address::clamp_to_edge);
    int size = clamp(int(params.convolution.z), 1, 5);
    int radius = (size - 1) / 2;
    bool bounded = params.convolution.w >= 0.0f;
    float3 lowest = center.rgb;
    float3 highest = center.rgb;
    float3 filtered = float3(0.0f);
    // Visit only the kernel's taps (radius <= 2), in the same row-major order.
    for (int y = -radius; y <= radius; ++y) {
        for (int x = -radius; x <= radius; ++x) {
            float weight = macConvolutionWeight(params, (y + radius) * size + x + radius);
            bool inner = abs(x) <= 1 && abs(y) <= 1;
            // A zero-weight tap is skipped unless the bound needs its value.
            if (weight == 0.0f && !(bounded && inner)) { continue; }
            float3 tap = center.rgb;
            if (x != 0 || y != 0) {
                float2 physical = convolutionSourcePosition(mapping, screen + float2(x, y));
                physical = clamp(physical, mapping.lo, mapping.hi);
                tap = source.sample(bilinear, physical * mapping.inverseSourceSize, mapping.slice).rgb;
            }
            filtered += tap * weight;
            if (inner) {
                lowest = min(lowest, tap);
                highest = max(highest, tap);
            }
        }
    }
    if (bounded) {
        float3 margin = (highest - lowest) * params.convolution.w;
        filtered = clamp(filtered, lowest - margin, highest + margin);
    }
    filtered = clamp(filtered, float3(0.0f), float3(HALF_MAX));
    // Linear EDR energy is preserved; render attachments perform sRGB encoding
    // when the drawable format requires it.
    return float4(mix(center.rgb, filtered, params.convolution.y), center.a);
}

// One eye of the stereo convolution pass. Mirrors StereoConvolutionFilter.GPUEye.
struct StereoConvolutionEye {
    // Physical texels the scene pass wrote: xy = first, zw = one past the last.
    uint4 written;
    uint sourceSlice;
    uint destinationSlice;
    uint rateMapLayer;
    // Byte offset of this eye's rate-map parameter data in buffer(2), or
    // kStereoConvolutionUnmapped when taps are not mapped (no foveation, or the
    // legacy physical-texel footprint).
    uint rateMapOffset;
};

constant uint kStereoConvolutionUnmapped = 0xFFFFFFFFu;

struct StereoConvolutionVertexOut {
    float4 position [[position]];
    uint layer [[render_target_array_index]];
    uint viewport [[viewport_array_index]];
    uint eye [[flat]];
};

// One instance per eye: a full-viewport triangle routed to that eye's
// destination slice and to its viewport/scissor (the eye's physical output
// region), so one layered pass writes every eye.
vertex StereoConvolutionVertexOut stereoConvolutionVertex(uint vertexID [[vertex_id]],
                                                          uint instanceID [[instance_id]],
                                                          constant StereoConvolutionEye* eyes [[buffer(0)]]) {
    StereoConvolutionVertexOut out;
    float2 p;
    p.x = (vertexID == 1) ? 3.0 : -1.0;
    p.y = (vertexID == 2) ? 3.0 : -1.0;
    out.position = float4(p, 0.0, 1.0);
    out.layer = eyes[instanceID].destinationSlice;
    out.viewport = instanceID;
    out.eye = instanceID;
    return out;
}

// The source holds the scene pass's foveated physical pixels in the drawable's
// layout, so each output texel reads its own source texel as the centre tap and
// the rate map places the other taps in screen space.
fragment float4 stereoConvolutionFragment(StereoConvolutionVertexOut in [[stage_in]],
                                          texture2d_array<float> source [[texture(0)]],
                                          constant MacBlitParams& params [[buffer(0)]],
                                          constant StereoConvolutionEye* eyes [[buffer(1)]],
                                          constant uchar* rateMapData [[buffer(2)]]) {
    constant StereoConvolutionEye& eye = eyes[in.eye];
    ConvolutionTapMapping mapping;
    mapping.lo = float2(eye.written.xy) + 0.5f;
    mapping.hi = float2(eye.written.zw) - 0.5f;
    mapping.inverseSourceSize = 1.0f / float2(source.get_width(), source.get_height());
    mapping.slice = eye.sourceSlice;
    mapping.mapped = eye.rateMapOffset != kStereoConvolutionUnmapped;
    mapping.layer = eye.rateMapLayer;
    mapping.map = reinterpret_cast<constant rasterization_rate_map_data*>(
        rateMapData + (mapping.mapped ? eye.rateMapOffset : 0u));
    // Output texels past the written region (the rate map's alignment padding)
    // repeat its edge, so nothing unwritten is ever read, even as the centre.
    float2 physical = clamp(in.position.xy, mapping.lo, mapping.hi);
    float4 center = source.read(uint2(physical), eye.sourceSlice);
    return applyScreenSpaceConvolution(source, center, convolutionScreenPosition(mapping, physical),
                                       mapping, params);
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
        for (int y = -radius; y <= radius; ++y) {
            for (int x = -radius; x <= radius; ++x) {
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
