//
//  TiledRaymarcher.h
//  Threshold
//
//  Engine half of the scene-function raymarcher (formula shader contract 3).
//  Xcode does not compile this header and Shaders.metal does not include it:
//  Scripts/generate_metal_embeds.sh embeds it as
//  EmbeddedMetalSources.tiledRaymarcherH, and TiledRaymarchCompiler.swift
//  prepends a few #defines, splices the user's source in at the marker line
//  below, and compiles the result at runtime into its own library.
//
//  Injected by the compiler before this text:
//      #define RM_BOUNDS_RADIUS <float>   bounding sphere of the scene
//      #define RM_STEP_SCALE    <float>   fraction of sceneDE() that is safe to step
//      #define RM_USER_COLOR    1         only if the user source defines sceneColor()
//
//  USER CONTRACT
//  -------------
//  Required:
//      float sceneDE(float3 p, constant float *params, int iterations, float time);
//          Distance estimate at p. RM_STEP_SCALE * sceneDE(p) must never
//          overshoot the surface; everything the engine does with threadgroup
//          memory relies on that and on nothing else.
//  Optional:
//      float3 sceneColor(float3 p, float3 normal, constant float *params, float time);
//          Base colour at a hit point.
//
//  `params` is the user's own float buffer (buffer index 1), laid out however
//  they like. The user never sees tiles, barriers or shared memory.
//

#include <metal_stdlib>
using namespace metal;

// MARK: - Uniforms (must match TiledRaymarchUniforms in TiledRaymarchCompiler.swift)

struct CommonUniforms {
    packed_float3 cameraPosition;
    float _pad0;

    packed_float3 cameraForward;
    float _pad1;
    packed_float3 cameraRight;
    float _pad2;
    packed_float3 cameraUp;
    float _pad3;

    packed_float3 lightPosition;
    float _pad4;
    packed_float3 lightColor;
    float lightIntensity;
    float ambientIntensity;

    int maxIterations;
    int maxSteps;
    float minDistance;
    float maxDistance;
    float bailoutRadius;

    packed_float3 backgroundColor;
    int colorScheme;
    int enableShadows;
    int enableAmbientOcclusion;
    float shadowSoftness;

    float time;
    float tanHalfFov;
    float aspectRatio;
    float _pad5;
};

// MARK: - User function

//@@USER_FUNCTION@@

// MARK: - Engine

#define RM_TILE_DIM         8
#define RM_TILE_THREADS     (RM_TILE_DIM * RM_TILE_DIM)
#define RM_MAX_ROUNDS       (2 * RM_TILE_THREADS)   // rm_alive[] is cleared two slots per thread
#define RM_STEPS_PER_ROUND  4
#define RM_SHARED_NORMALS   1
#define RM_MAX_SHADOW_STEPS 32

// A neighbour's hit feeds the normal only if its depth is within this many
// pixel footprints of ours; beyond that it is treated as a silhouette edge.
constant float RM_NORMAL_EDGE_TOLERANCE = 8.0f;

constant uint RM_MARCHING = 0;
constant uint RM_HIT      = 1;
constant uint RM_MISS     = 2;

struct RMTileSample {
    float t;   // distance along the ray
    float r;   // radius known to be empty around that point (0 = nothing to share)
};

static float3 rm_cameraRay(float2 uv, constant CommonUniforms& u) {
    float2 ndc = uv * 2.0 - 1.0;
    ndc.x *= u.aspectRatio;
    ndc.y = -ndc.y;
    return normalize(float3(u.cameraForward)
                     + ndc.x * float3(u.cameraRight) * u.tanHalfFov
                     + ndc.y * float3(u.cameraUp) * u.tanHalfFov);
}

static bool rm_intersectBounds(float3 origin, float3 dir, thread float& tNear) {
    const float b = dot(origin, dir);
    const float c = dot(origin, origin) - RM_BOUNDS_RADIUS * RM_BOUNDS_RADIUS;
    const float disc = b * b - c;
    if (disc < 0.0) return false;
    const float root = sqrt(disc);
    if (-b + root < 0.0) return false;      // sphere entirely behind the camera
    tNear = max(0.0, -b - root);            // 0 when the camera is inside
    return true;
}

static float3 rm_gradientNormal(float3 p, float centre, float h,
                                constant float *params, int iterations, float time) {
    float3 n;
    n.x = sceneDE(p + float3(h, 0, 0), params, iterations, time) - centre;
    n.y = sceneDE(p + float3(0, h, 0), params, iterations, time) - centre;
    n.z = sceneDE(p + float3(0, 0, h), params, iterations, time) - centre;
    return normalize(n);
}

static float rm_shadow(float3 p, float3 lightDir, constant CommonUniforms& u,
                       constant float *params, int steps) {
    if (!u.enableShadows || steps == 0) return 1.0;
    const int iterations = max(u.maxIterations / 2, 3);
    float res = 1.0;
    float t = 0.01;
    for (int i = 0; i < steps; ++i) {
        if (t > 10.0) break;
        const float h = sceneDE(p + lightDir * t, params, iterations, u.time);
        if (h < u.minDistance) return 0.2;
        res = min(res, u.shadowSoftness * h / t);
        t += h * RM_STEP_SCALE;
    }
    return max(res, 0.2);
}

static float rm_ambientOcclusion(float3 p, float3 normal, constant CommonUniforms& u,
                                 constant float *params) {
    if (!u.enableAmbientOcclusion) return 1.0;
    const int iterations = max(u.maxIterations / 3, 2);
    float total = 0.0;
    for (int i = 1; i <= 5; ++i) {
        const float d = float(i) * 0.02;
        total += (d - sceneDE(p + normal * d, params, iterations, u.time)) / d;
    }
    return 1.0 - clamp(total / 5.0, 0.0, 1.0);
}

static half3 rm_palette(float t, int scheme, float time) {
    t = fract(t + time * 0.1);
    switch (scheme) {
        case 0:  return half3(float3(sin(t * 6.28318),
                                     sin(t * 6.28318 + 2.094395),
                                     sin(t * 6.28318 + 4.188790))) * 0.5h + 0.5h;
        case 1:  return half3(1.0h, half(t) * 0.7h, half(t * t) * 0.3h);
        case 2:  return half3(half(t) * 0.3h, half(t) * 0.7h, 1.0h);
        case 4:  return half3(1.0h - half(t), half(sin(t * 3.14159)), half(t));
        case 5:  return mix(half3(1.0h, 0.3h, 0.0h), half3(0.5h, 0.0h, 0.5h), half(t));
        default: return half3(half(t));
    }
}

// MARK: - Kernel
//
// One threadgroup = one 8x8 tile. Dispatch with dispatchThreadgroups and a
// threadsPerThreadgroup of exactly 8x8x1. Every thread must reach every
// barrier, so nothing below returns early.

kernel void rm_tiled_raymarch(
    uint2 gid [[thread_position_in_grid]],
    uint2 lid [[thread_position_in_threadgroup]],
    texture2d<float, access::write> outputTexture [[texture(0)]],
    constant CommonUniforms& common [[buffer(0)]],
    constant float *params [[buffer(1)]]
) {
    // ---- Shared tile state (about 3 KB) ------------------------------------
    threadgroup float3       rm_dirs[RM_TILE_THREADS];        // written once, then read-only
    threadgroup RMTileSample rm_samples[2][RM_TILE_THREADS];  // double-buffered per round
    threadgroup uint         rm_alive[RM_MAX_ROUNDS];         // 1 if any ray marched in round r
    threadgroup float        rm_hitT[RM_TILE_THREADS];        // final hit depth, -1 if none

    const uint li = lid.y * RM_TILE_DIM + lid.x;

    const uint2 size = uint2(outputTexture.get_width(), outputTexture.get_height());
    const bool inBounds = gid.x < size.x && gid.y < size.y;

    const float2 uv = (float2(gid) + 0.5) / float2(size);
    const float3 origin = float3(common.cameraPosition);
    const float3 dir = rm_cameraRay(uv, common);
    const float time = common.time;

    // ---- Per-ray private state ---------------------------------------------
    uint  state  = RM_MARCHING;
    float t      = 0.0;
    float safe   = 0.0;    // empty radius at t that has not been stepped through yet
    float lastDE = 0.0;
    int   steps  = 0;

    float tNear = 0.0;
    if (!inBounds || !rm_intersectBounds(origin, dir, tNear)) {
        state = RM_MISS;
    } else {
        t = tNear;
    }

    rm_dirs[li] = dir;
    rm_samples[0][li] = RMTileSample { t, 0.0 };
    rm_alive[li] = 0;
    rm_alive[li + RM_TILE_THREADS] = 0;
    threadgroup_barrier(mem_flags::mem_threadgroup);

    const int rounds = min((common.maxSteps + RM_STEPS_PER_ROUND - 1) / RM_STEPS_PER_ROUND,
                           RM_MAX_ROUNDS);

    // ---- Cooperative march --------------------------------------------------
    for (int r = 0; r < rounds; ++r) {
        const int readBuf  = r & 1;
        const int writeBuf = readBuf ^ 1;

        if (state == RM_MARCHING) {
            // 1. Harvest: grow our known-empty interval [t, reach] with any
            //    neighbour sphere that overlaps it.
            float reach = t + safe;
            for (int oy = -1; oy <= 1; ++oy) {
                for (int ox = -1; ox <= 1; ++ox) {
                    const int nx = int(lid.x) + ox;
                    const int ny = int(lid.y) + oy;
                    if ((ox == 0 && oy == 0) ||
                        nx < 0 || ny < 0 || nx >= RM_TILE_DIM || ny >= RM_TILE_DIM) {
                        continue;
                    }
                    const uint ni = uint(ny * RM_TILE_DIM + nx);
                    const RMTileSample s = rm_samples[readBuf][ni];
                    if (s.r <= 0.0) continue;

                    // Shared origin, so the test is |x*dir - s.t*nDir|^2 = s.r^2.
                    // sin^2 via the cross product: 1 - cos^2 has no precision
                    // left for rays one pixel apart.
                    const float3 nDir = rm_dirs[ni];
                    const float3 cr = cross(dir, nDir);
                    const float disc = s.r * s.r - s.t * s.t * dot(cr, cr);
                    if (disc <= 0.0) continue;

                    const float mid = s.t * dot(dir, nDir);
                    const float halfChord = sqrt(disc);
                    if (mid - halfChord <= reach && mid + halfChord > reach) {
                        reach = mid + halfChord;
                    }
                }
            }
            t = reach;
            safe = 0.0;

            // 2. March a few private steps.
            for (int s = 0; s < RM_STEPS_PER_ROUND; ++s) {
                if (t > common.maxDistance || steps >= common.maxSteps) {
                    state = RM_MISS;
                    break;
                }
                int lod = int(mix(float(common.maxIterations),
                                  float(common.maxIterations) / 4.0,
                                  smoothstep(0.0, common.maxDistance * 0.5, t)));
                lod = max(lod, 2);

                const float dist = sceneDE(origin + t * dir, params, lod, time);
                lastDE = dist;
                ++steps;

                if (dist < common.minDistance) {
                    state = RM_HIT;
                    break;
                }
                safe = dist * RM_STEP_SCALE;
                if (s + 1 < RM_STEPS_PER_ROUND) {
                    t += safe;
                    safe = 0.0;
                }
            }
        }

        // 3. Publish. Each thread writes only its own slot, into the buffer
        //    nobody reads this round. rm_alive[r] is a benign race: every
        //    writer stores 1.
        rm_samples[writeBuf][li] = RMTileSample { t, state == RM_MARCHING ? safe : 0.0f };
        if (state == RM_MARCHING) {
            rm_alive[r] = 1;
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);

        // Every thread reads the same value, so the whole tile leaves together.
        if (rm_alive[r] == 0) break;
    }

    // ---- Publish final depth -------------------------------------------------
    const bool hit = (state == RM_HIT);
    rm_hitT[li] = hit ? t : -1.0f;
    threadgroup_barrier(mem_flags::mem_threadgroup);

    // ---- Shade ---------------------------------------------------------------
    float4 finalColor = float4(float3(common.backgroundColor), 1.0);

    if (hit) {
        const float3 position = origin + t * dir;
        const float footprint = t * 2.0 * common.tanHalfFov / float(size.y);
        float3 normal = float3(0.0);
        bool haveNormal = false;

#if RM_SHARED_NORMALS
        {
            // Per screen axis, take the in-tile neighbour whose depth is closest.
            const float maxDelta = RM_NORMAL_EDGE_TOLERANCE * footprint;
            float3 tangent[2];
            bool ok[2] = { false, false };
            const int stride[2] = { 1, RM_TILE_DIM };
            const uint coord[2] = { lid.x, lid.y };

            for (int axis = 0; axis < 2; ++axis) {
                float best = maxDelta;
                if (coord[axis] > 0) {
                    const uint ni = li - uint(stride[axis]);
                    const float nt = rm_hitT[ni];
                    if (nt > 0.0 && abs(nt - t) < best) {
                        best = abs(nt - t);
                        tangent[axis] = position - (origin + nt * rm_dirs[ni]);
                        ok[axis] = true;
                    }
                }
                if (coord[axis] < RM_TILE_DIM - 1) {
                    const uint ni = li + uint(stride[axis]);
                    const float nt = rm_hitT[ni];
                    if (nt > 0.0 && abs(nt - t) < best) {
                        tangent[axis] = (origin + nt * rm_dirs[ni]) - position;
                        ok[axis] = true;
                    }
                }
            }

            if (ok[0] && ok[1]) {
                const float3 n = cross(tangent[0], tangent[1]);
                const float len2 = dot(n, n);
                if (len2 > 0.0) {
                    normal = n * rsqrt(len2);
                    if (dot(normal, dir) > 0.0) normal = -normal;   // face the camera
                    haveNormal = true;
                }
            }
        }
#endif
        if (!haveNormal) {
            // Silhouette edges and isolated hits fall back to the DE gradient.
            normal = rm_gradientNormal(position, lastDE, max(0.5 * footprint, 1e-5),
                                       params, common.maxIterations, time);
        }

        const float3 lightDir = normalize(float3(common.lightPosition) - position);
        const float diffuse = max(0.0, dot(normal, lightDir));

        const int shadowSteps = common.enableShadows
            ? min(common.maxSteps / 8, RM_MAX_SHADOW_STEPS) : 0;
        const float shadow = rm_shadow(position + normal * (2.0 * common.minDistance),
                                       lightDir, common, params, shadowSteps);
        const float ao = rm_ambientOcclusion(position, normal, common, params);

#ifdef RM_USER_COLOR
        const half3 base = half3(sceneColor(position, normal, params, time));
#else
        // Geometry-based default. Step count is deliberately not used: sharing
        // changes it per tile, which would show up as seams.
        const half3 base = rm_palette(length(position) / RM_BOUNDS_RADIUS,
                                      common.colorScheme, time);
#endif
        const half3 composed = base * (half(common.ambientIntensity * ao)
                                       + half(diffuse * shadow * common.lightIntensity));
        finalColor = float4(float3(composed), 1.0);
    }

    if (inBounds) {
        outputTexture.write(finalColor, gid);
    }
}
