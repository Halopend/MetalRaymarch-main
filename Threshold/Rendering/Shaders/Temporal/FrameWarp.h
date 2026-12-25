// === Frame interpolation by reprojection (Mac viewport) ===
// Generates the frame halfway between the previous finished image and the
// current one, from the motion vectors the temporal upscaler's motion pass
// already wrote (MotionVectors.h): for the surface at current pixel q,
// m(q) is the UV step to where it was in the previous image.
//
// Halfway there the surface sits at q + m(q)/2. So the output pixel p shows
// the surface whose q satisfies
//
//     q + m(q)/2 = p        solved by   q <- p - m(q)/2.
//
// Which surface that is cannot be read from the motion at p alone: a nearer
// surface moving across p covers it halfway although p is background now. So
// the solve starts from several motions, p's own and the nearest surface's
// in each 8x8 block around p (frameWarpTileFragment), keeps the starts that
// come back to p, and of those takes the nearest surface: the one that
// covers. When none comes back, p is ground the current frame hides; only
// the previous image shows it.
//
// The surface's colour is known twice: in the current image at q and in the
// previous image at q + m(q). Where the two agree they are averaged. Where
// they do not (a surface one of the frames does not show), the current image
// alone is used: half a double image is worse than a slight stretch. Where
// nothing moves, there or around it, there is no such surface, and a
// difference is the shape or the light changing: that is cross-faded.
//
// Both images are read with a Catmull-Rom filter. Plain bilinear reads made
// every generated frame softer than the rendered ones around it.
//
// Two passes, a few milliseconds at 3024x1964 on an M1 Pro where
// MTLFXFrameInterpolator took 15 ms. It has only camera motion to go on, as
// that effect did.
struct FrameWarpParams {
    // xy = 1 / motion texture size, zw = 1 / tile texture size.
    float4 texels;
    // xy = the sub-pixel jitter the motion and depth were rasterised with, in
    // UV; z, w = relative colour difference where the previous image starts
    // to be dropped, and where it is gone.
    float4 jitterAndMismatch;
    // xy = output size in pixels, z = how far back from the current frame
    // the generated one sits, as a share of the frame time.
    float4 outputSize;
};

constant int frameWarpTileSize = 8;

// One texel per 8x8 block of the motion texture: the motion (xy) and depth
// (z) of the block's nearest surface.
fragment float4 frameWarpTileFragment(MacBlitVertexOut in [[stage_in]],
                                      texture2d<float> motionTex [[texture(0)]],
                                      depth2d<float> depthTex [[texture(1)]]) {
    uint2 limit = uint2(depthTex.get_width() - 1, depthTex.get_height() - 1);
    uint2 origin = uint2(in.position.xy) * uint(frameWarpTileSize);
    float nearestDepth = 2.0f;
    uint2 nearest = min(origin, limit);
    for (int y = 0; y < frameWarpTileSize; ++y) {
        for (int x = 0; x < frameWarpTileSize; ++x) {
            uint2 texel = min(origin + uint2(x, y), limit);
            float depth = depthTex.read(texel);
            if (depth < nearestDepth) {
                nearestDepth = depth;
                nearest = texel;
            }
        }
    }
    return float4(motionTex.read(nearest).xy, nearestDepth, 1.0f);
}

// Catmull-Rom through five bilinear taps (the nine-tap form without its
// corners). Exact at texel centres, so a frame that did not move is copied.
static inline float3 frameWarpSample(texture2d<float> tex, float2 uv, float2 size) {
    constexpr sampler linearSampler(mag_filter::linear, min_filter::linear, address::clamp_to_edge);
    float2 position = uv * size;
    float2 centre = floor(position - 0.5f) + 0.5f;
    float2 f = position - centre;
    float2 w0 = f * (-0.5f + f * (1.0f - 0.5f * f));
    float2 w1 = 1.0f + f * f * (-2.5f + 1.5f * f);
    float2 w2 = f * (0.5f + f * (2.0f - 1.5f * f));
    float2 w3 = f * f * (-0.5f + 0.5f * f);
    float2 w12 = w1 + w2;
    float2 uv0 = (centre - 1.0f) / size;
    float2 uv3 = (centre + 2.0f) / size;
    float2 uv12 = (centre + w2 / w12) / size;
    float4 sum = float4(tex.sample(linearSampler, float2(uv12.x, uv0.y)).rgb, 1.0f) * (w12.x * w0.y)
        + float4(tex.sample(linearSampler, float2(uv0.x, uv12.y)).rgb, 1.0f) * (w0.x * w12.y)
        + float4(tex.sample(linearSampler, uv12).rgb, 1.0f) * (w12.x * w12.y)
        + float4(tex.sample(linearSampler, float2(uv3.x, uv12.y)).rgb, 1.0f) * (w3.x * w12.y)
        + float4(tex.sample(linearSampler, float2(uv12.x, uv3.y)).rgb, 1.0f) * (w12.x * w3.y);
    return max(sum.rgb / sum.a, 0.0f);
}

// Relative difference of two colours. Any channel, so two surfaces of equal
// brightness and different colour are still told apart.
static inline float frameWarpMismatch(float3 a, float3 b) {
    float3 difference = abs(a - b);
    float3 larger = max(a, b);
    return max(difference.r, max(difference.g, difference.b)) / (max(larger.r, max(larger.g, larger.b)) + 0.05f);
}

fragment float4 frameWarpFragment(MacBlitVertexOut in [[stage_in]],
                                  texture2d<float> currentTex [[texture(0)]],
                                  texture2d<float> previousTex [[texture(1)]],
                                  texture2d<float> motionTex [[texture(2)]],
                                  depth2d<float> depthTex [[texture(3)]],
                                  texture2d<float> tileTex [[texture(4)]],
                                  constant FrameWarpParams& params [[buffer(0)]]) {
    constexpr sampler nearestSampler(mag_filter::nearest, min_filter::nearest, address::clamp_to_edge);
    constexpr sampler linearSampler(mag_filter::linear, min_filter::linear, address::clamp_to_edge);
    float2 p = in.texCoord;
    float2 motionTexel = params.texels.xy;
    float2 tileTexel = params.texels.zw;
    // The image is the de-jittered one; its motion and depth sit a fraction
    // of a texel away.
    float2 jitter = params.jitterAndMismatch.xy;

    // Motions are read unfiltered: between two surfaces a blend of their
    // vectors belongs to neither.
    float2 starts[6];
    starts[0] = motionTex.sample(nearestSampler, p + jitter).xy;
    starts[1] = tileTex.sample(nearestSampler, p).xy;
    starts[2] = tileTex.sample(nearestSampler, p + float2(tileTexel.x, 0.0f)).xy;
    starts[3] = tileTex.sample(nearestSampler, p - float2(tileTexel.x, 0.0f)).xy;
    starts[4] = tileTex.sample(nearestSampler, p + float2(0.0f, tileTexel.y)).xy;
    starts[5] = tileTex.sample(nearestSampler, p - float2(0.0f, tileTexel.y)).xy;

    // How far back from the current frame the generated one sits: half a
    // frame, unless the pair's refreshes split unevenly.
    float back = params.outputSize.z;
    float mismatchLow = params.jitterAndMismatch.z;
    float mismatchHigh = params.jitterAndMismatch.w;

    // A candidate must land on p, and the two images must agree about it.
    // Motion follows the surface; an outline, a reflection or a cut that
    // follows the eye does not, and sliding those tears them.
    bool found = false;
    bool agrees = false;
    float2 q = p;
    float2 motion = float2(0.0f);
    float bestDepth = 2.0f;
    float bestMismatch = 2.0f;
    float farDepth = -1.0f;
    float2 farMotion = starts[0];
    float fastestStart = 0.0f;
    for (int i = 0; i < 6; ++i) {
        fastestStart = max(fastestStart, dot(starts[i], starts[i]));
        // Away from edges the starts are the same motion and lead to the
        // same place; most of the picture needs one.
        bool repeated = false;
        for (int k = 0; k < i; ++k) {
            float2 apart = (starts[i] - starts[k]) * back / motionTexel;
            repeated = repeated || dot(apart, apart) < 0.25f;
        }
        if (repeated) continue;
        float2 candidate = p - back * starts[i];
        float2 candidateMotion = starts[i];
        for (int round = 0; round < 2; ++round) {
            candidateMotion = motionTex.sample(nearestSampler, candidate + jitter).xy;
            candidate = p - back * candidateMotion;
        }
        candidateMotion = motionTex.sample(nearestSampler, candidate + jitter).xy;
        float depth = depthTex.sample(nearestSampler, candidate + jitter);
        if (depth > farDepth) {
            farDepth = depth;
            farMotion = candidateMotion;
        }
        float2 miss = (candidate + back * candidateMotion - p) / motionTexel;
        if (dot(miss, miss) >= 1.0f) continue;
        float2 before = candidate + candidateMotion;
        bool inside = all(candidate >= 0.0f) && all(candidate <= 1.0f) && all(before >= 0.0f) && all(before <= 1.0f);
        // Off an edge there is nothing to compare: neither for nor against.
        float mismatch = inside ? frameWarpMismatch(currentTex.sample(linearSampler, candidate).rgb,
                                                    previousTex.sample(linearSampler, before).rgb) : mismatchHigh;
        bool candidateAgrees = mismatch < mismatchLow;
        // Among those the images agree on, the nearest covers; otherwise the
        // least wrong.
        bool better = !found || (candidateAgrees != agrees ? candidateAgrees
                                 : (agrees ? depth < bestDepth : mismatch < bestMismatch));
        if (better) {
            found = true;
            agrees = candidateAgrees;
            bestDepth = depth;
            bestMismatch = mismatch;
            q = candidate;
            motion = candidateMotion;
        }
    }

    float2 size = params.outputSize.xy;
    float moved = sqrt(fastestStart) * max(size.x, size.y);
    if (!agrees) {
        // The picture did not move as the surface did. Where it did not move
        // at all, both images show the same thing here.
        float3 current = currentTex.sample(linearSampler, p).rgb;
        float3 previous = previousTex.sample(linearSampler, p).rgb;
        float still = frameWarpMismatch(current, previous);
        if (still < mismatchLow || moved < 0.25f) {
            return float4(mix(frameWarpSample(currentTex, p, size), frameWarpSample(previousTex, p, size), back), 1.0f);
        }
    }
    if (!found) {
        // Hidden now, so shown only before: the farthest surface around,
        // where it was then.
        float2 uncovered = p + (1.0f - back) * farMotion;
        bool inside = all(uncovered >= 0.0f) && all(uncovered <= 1.0f);
        return float4(inside ? frameWarpSample(previousTex, uncovered, size)
                             : frameWarpSample(currentTex, p, size), 1.0f);
    }

    float2 previousUV = q + motion;
    bool currentInside = all(q >= 0.0f) && all(q <= 1.0f);
    bool previousInside = all(previousUV >= 0.0f) && all(previousUV <= 1.0f);
    float3 previous = frameWarpSample(previousTex, previousUV, size);
    // Off the edge of either image there is only the other one.
    if (!currentInside) {
        return float4(previousInside ? previous : frameWarpSample(currentTex, p, size), 1.0f);
    }
    float3 current = frameWarpSample(currentTex, q, size);
    if (!previousInside) {
        return float4(current, 1.0f);
    }
    float mismatch = frameWarpMismatch(current, previous);
    float previousWeight = back * (1.0f - smoothstep(mismatchLow, mismatchHigh, mismatch));
    return float4(mix(current, previous, previousWeight), 1.0f);
}
