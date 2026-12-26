// Numerical check of Threshold/Rendering/Shaders/Rendering/RayCast.h.
// Built and run by Scripts/check_ray_cast.py, which writes engine_extract.inc
// from the live shader sources: the transforms and shapes tested against are
// the app's own functions, not copies.
#include "metal_shim.h"
// Shapes the shape switch names but this check never selects.
#define STUB(name) inline float name(float3, float, float) { return 1e9f; }
STUB(DE_ConstructionBoxFrame_Dist) STUB(DE_ConstructionInfiniteCross_Dist) STUB(DE_ConstructionSlab_Dist)
STUB(DE_ConstructionEllipsoid_Dist) STUB(DE_ConstructionSuperquadric_Dist) STUB(DE_ConstructionChainLink_Dist)
STUB(DE_ConstructionGyroid_Dist) STUB(DE_ConstructionSchwarzP_Dist) STUB(DE_ConstructionStellaOctangula_Dist)
#include "engine_extract.inc"
#include "RayCast.h"

// ── Reference: the stack as spaceWarpStackApplyEntry walks it ───────────────
static float3 refStep(float3 p, const SpaceWarpOp& op) {
    switch (op.type) {
        case 2: return warpMirror(p, op);
        case 3: return warpBoxFold(p, op);
        case 6: return warpKaleido(p, op);
        case 11: case 18: { float unused; return warpCoxeterFold(p, op, unused); }
        case 12: return warpPlaneFold(p, op);
        case 13: return warpMengerFold(p, op);
        case 14: return warpTiling(p, op);
        case 15: return warpScale(p, op);
        case 16: return warpOffsetFold(p, op);
        case 20: return warpRotate(p, op);
        case 21: return warpTranslate(p, op);
        default: return p;
    }
}
static float3 refStack(float3 p, const SpaceWarpOp* ops, int n) {
    for (int i = 0; i < n; ) {
        const SpaceWarpOp& first = ops[i];
        int len = first.groupControl & kSpaceWarpGroupLengthMask;
        int iters = min((first.groupControl >> kSpaceWarpGroupIterationShift) & kSpaceWarpGroupIterationMask,
                        kMaxSpaceWarpGroupIterations);
        if (len > 0 && iters > 0) {
            len = min(len, n - i);
            float3 origin = p;
            for (int it = 0; it < iters; ++it) {
                for (int j = 0; j < len; ++j) p = refStep(p, ops[i + j]);
                if (first.groupControl & kSpaceWarpGroupMandelboxFeedback) p += origin;
            }
            i += len;
        } else { p = refStep(p, first); i += 1; }
    }
    return p;
}

struct Scene {
    SpaceWarpOp ops[kMaxSpaceWarpOps]; int n = 0;
    float kind = 0, a = 1, b = 0.3f;
    bool hasRot = false; float3x3 rot;
};
// The field whose zero set both renderers draw, before any division.
static float field(const Scene& s, float3 p) {
    float3 q = refStack(p, s.ops, s.n);
    if (s.hasRot) q = s.rot * q;
    return DE_ConstructionPrimitive_Shape(q, s.kind, s.a, s.b);
}

static std::mt19937 rng(20261225);
static float uni(float a, float b) { return std::uniform_real_distribution<float>(a, b)(rng); }
static int pick(int n) { return int(rng() % unsigned(n)); }
static float3 unitVec() {
    for (;;) { float3 v(uni(-1, 1), uni(-1, 1), uni(-1, 1)); float l = length(v); if (l > 0.2f && l < 1) return v / l; }
}
static float strength() { return pick(10) < 7 ? 1.0f : uni(0.1f, 0.95f); }

static const int kKinds[] = {0, 1, 3, 5, 6, 8, 9, 10, 11, 12, 22, 23};

static SpaceWarpOp randomOp() {
    SpaceWarpOp op{}; op.strength = 1; op.groupControl = 0;
    static const int types[] = {2, 3, 6, 11, 12, 13, 14, 15, 16, 20, 21};
    op.type = types[pick(11)];
    switch (op.type) {
        case 2: op.strength = strength();
            op.axisX = pick(3) ? 1.0f : 0.0f; op.axisY = pick(3) ? 1.0f : 0.0f; op.axisZ = pick(3) ? 1.0f : uni(0, 1); break;
        case 3: op.strength = strength(); op.axisX = uni(0.2f, 1.5f); op.axisY = uni(0.2f, 1.5f); op.axisZ = uni(0.2f, 1.5f);
            op.p2 = pick(2) ? 1.0f : 0.0f; break;
        case 6: { op.strength = strength(); op.p1 = M_PI_F / float(2 + pick(8)); op.p2 = 0;
            float3 n = pick(2) ? float3(0, 1, 0) : unitVec(); if (n.y < -0.9f) n = -n;
            op.axisX = n.x; op.axisY = n.y; op.axisZ = n.z; break; }
        case 11: {
            op.strength = strength(); op.axisZ = pick(2) ? 0.0f : uni(-1, 1);
            int form = pick(4);
            if (form <= 1) {            // spherical [p,q]
                static const int pq[][2] = {{3,3},{3,4},{4,3},{3,5},{5,3},{2,2},{2,5},{6,2},{2,8},{7,2}};
                const int* g = pq[pick(10)];
                float ap = M_PI_F / g[0], aq = M_PI_F / g[1];
                op.p1 = -std::cos(ap); op.p2 = std::sin(ap);
                op.axisX = -std::cos(aq) / std::sin(ap);
                op.axisY = std::sqrt(std::max(1.0f - op.axisX * op.axisX, 0.0f));
            } else if (form == 2) {     // Euclidean [4,4], [3,6], [6,3]
                static const int pq[][2] = {{4,4},{3,6},{6,3}};
                float ap = M_PI_F / pq[pick(3)][0];
                op.p1 = -std::cos(ap); op.p2 = std::sin(ap); op.axisX = uni(0.6f, 1.6f); op.axisY = 0;
            } else {                    // Euclidean {4,3,4} honeycomb
                op.p1 = -std::cos(M_PI_F / 4); op.p2 = -std::cos(M_PI_F / 3) / std::sin(M_PI_F / 4);
                op.axisX = uni(0.6f, 1.6f); op.axisY = 0;
            }
            break; }
        case 12: { op.strength = strength(); float3 n = unitVec(); op.axisX = n.x; op.axisY = n.y; op.axisZ = n.z;
            op.p1 = uni(-0.6f, 0.6f); break; }
        case 13: op.strength = strength(); break;
        case 14: op.strength = strength(); op.axisX = pick(4) ? uni(1.5f, 4) : 0; op.axisY = pick(4) ? uni(1.5f, 4) : 0;
            op.axisZ = pick(4) ? uni(1.5f, 4) : 0; op.p2 = pick(2) ? 1.0f : 0.0f; break;
        case 15: op.strength = (pick(5) ? 1.0f : -1.0f) * uni(0.6f, 2.5f); break;
        case 16: op.strength = strength(); op.axisX = uni(-1, 1); op.axisY = uni(-1, 1); op.axisZ = uni(-1, 1); break;
        case 20: { float3 n = unitVec(); float ang = uni(-3, 3); op.axisX = n.x; op.axisY = n.y; op.axisZ = n.z;
            op.p1 = std::cos(ang); op.p2 = std::sin(ang); break; }
        case 21: op.strength = strength(); op.axisX = uni(-1.5f, 1.5f); op.axisY = uni(-1.5f, 1.5f); op.axisZ = uni(-1.5f, 1.5f); break;
    }
    return op;
}

static Scene randomScene() {
    Scene s;
    s.n = pick(7);
    for (int i = 0; i < s.n; ++i) s.ops[i] = randomOp();
    if (s.n >= 2 && pick(2)) {          // one repeat group somewhere
        int len = 1 + pick(min(3, s.n));
        int at = pick(s.n - len + 1);
        int iters = 1 + pick(4);
        s.ops[at].groupControl = len | (iters << kSpaceWarpGroupIterationShift)
                               | (pick(6) == 0 ? kSpaceWarpGroupMandelboxFeedback : 0);
    }
    s.kind = float(kKinds[pick(12)]);
    s.a = uni(0.3f, 1.2f);
    s.b = int(s.kind) == 1 ? 0.0f : uni(0.1f, 0.6f);
    if (pick(3) == 0) {
        s.hasRot = true;
        float3 x = unitVec(), y = normalize(cross(x, unitVec())), z = cross(x, y);
        s.rot = float3x3(x, y, z);
    }
    return s;
}

static RayCastHit cast(const Scene& s, float3 ro, float3 rd, float tEnd, int maxWalks, bool bounds) {
    return rayCast(ro, rd, 0.0f, tEnd, s.ops, s.n, s.kind, s.a, s.b, s.hasRot, s.rot, maxWalks, bounds);
}

static int failures = 0;
static void fail(const char* what, const Scene& s, float x, float y) {
    if (++failures <= 12) {
        std::printf("  FAIL %s (%g, %g) kind %g ops:", what, x, y, s.kind);
        for (int i = 0; i < s.n; ++i) std::printf(" %d%s", s.ops[i].type, s.ops[i].groupControl ? "g" : "");
        std::printf("\n");
    }
}

// 1. Each shape: the stretch rcShape returns is exactly where the shape's own
//    field is not positive, and the bounding radius holds the whole solid.
static void checkShapes() {
    long lines = 0, samples = 0;
    for (int kind : kKinds) for (int trial = 0; trial < 4000; ++trial) {
        Scene s; s.kind = float(kind); s.a = uni(0.3f, 1.2f); s.b = kind == 1 ? 0.0f : uni(0.1f, 0.6f);
        float primary = max(s.a, 0.001f), secondary = max(s.b, 0.0f);
        float3 o = unitVec() * uni(0, 3), d = unitVec() * uni(0.3f, 3.0f);
        float t0, t1; bool ok = rcShape(o, d, kind, primary, secondary, t0, t1);
        float radius = rcShapeRadius(kind, primary, secondary);
        ++lines;
        for (int k = 0; k < 200; ++k) {
            float t = uni(-8, 8);
            float3 p = o + t * d;
            float v = DE_ConstructionPrimitive_Shape(p, s.kind, s.a, s.b);
            bool inside = ok && t >= t0 && t <= t1;
            float edge = ok ? min(fabs(t - t0), fabs(t - t1)) * length(d) : 1e9f;
            ++samples;
            if (edge > 2e-4f && inside != (v <= 0.0f)) fail("shape interval", s, t, v);
            if (v <= 0.0f && length(p) > radius * 1.0005f) fail("shape radius", s, length(p), radius);
        }
    }
    std::printf("shapes: %ld lines, %ld samples\n", lines, samples);
}

struct Tally { long rays = 0, hits = 0, exhausted = 0, walks = 0, walksNoBounds = 0, samples = 0; };

// 2. Whole scenes. For every ray: the hit lies on the solid, nothing solid
//    lies before it, and the bounding balls change nothing.
static void checkScenes(int scenes, int raysPerScene, Tally& tally) {
    const float tEnd = 14.0f;
    const int maxWalks = 20000;
    for (int k = 0; k < scenes; ++k) {
        Scene s = randomScene();
        if (!rayCastSupported(s.ops, s.n, s.kind, s.a, s.b)) { fail("unsupported scene generated", s, 0, 0); continue; }
        for (int j = 0; j < raysPerScene; ++j) {
            float3 ro = unitVec() * uni(2.5f, 6.0f);
            float3 rd = normalize(unitVec() * uni(0, 2.0f) - ro);
            RayCastHit h = cast(s, ro, rd, tEnd, maxWalks, true);
            RayCastHit plain = cast(s, ro, rd, tEnd, maxWalks, false);
            ++tally.rays; tally.walks += h.walks; tally.walksNoBounds += plain.walks;
            if ((!h.hit && h.walks >= maxWalks) || (!plain.hit && plain.walks >= maxWalks)) { ++tally.exhausted; continue; }
            float slack = 3e-4f * max(1.0f, h.t);
            if (h.hit != plain.hit || (h.hit && fabs(h.t - plain.t) > slack)) fail("bounds changed the answer", s, h.t, plain.t);
            if (h.hit) {
                ++tally.hits;
                // Something solid within the slack of the hit.
                float best = 1e9f;
                for (int q = -8; q <= 8; ++q) best = min(best, field(s, ro + (h.t + slack * float(q) / 8.0f) * rd));
                if (best > 0.0f) {
                    // A grazing hit: accept a field value that is tiny next to its own change over the slack.
                    float around = fabs(field(s, ro + (h.t + 8 * slack) * rd)) + fabs(field(s, ro + (h.t - 8 * slack) * rd));
                    if (best > 0.02f * around + 1e-5f) fail("hit is not on the solid", s, h.t, best);
                }
            }
            // Nothing solid, and thicker than the crease step, before it.
            float until = (h.hit ? h.t : tEnd) - slack;
            for (int q = 0; q < 1200; ++q) {
                float t = uni(0.0f, max(until, 0.0f));
                ++tally.samples;
                if (field(s, ro + t * rd) < 0.0f
                    && field(s, ro + (t + slack) * rd) < 0.0f && field(s, ro + (t - slack) * rd) < 0.0f
                    && t + slack < until && t - slack > 0.0f)
                    fail("solid before the hit", s, t, h.hit ? h.t : -1.0f);
            }
        }
    }
}

// 3. A Menger sponge as a repeat group, cast and sphere traced, as pictures.
static Scene mengerScene(int iterations) {
    Scene s;
    s.n = 4;
    s.ops[0] = SpaceWarpOp{13, 1, 0, 0, 0, 0, 0, 4 | (iterations << kSpaceWarpGroupIterationShift)};
    s.ops[1] = SpaceWarpOp{15, 3, 0, 0, 0, 0, 0, 0};
    s.ops[2] = SpaceWarpOp{21, 1, 0, 0, -2, -2, -2, 0};
    s.ops[3] = SpaceWarpOp{12, 1, -1, 0, 0, 0, 1, 0};
    s.kind = 1; s.a = 1; s.b = 0;
    return s;
}
static float3 shade(const Scene& s, float3 p, float3 rd, float e) {
    float3 n(field(s, p + float3(e, 0, 0)) - field(s, p - float3(e, 0, 0)),
             field(s, p + float3(0, e, 0)) - field(s, p - float3(0, e, 0)),
             field(s, p + float3(0, 0, e)) - field(s, p - float3(0, 0, e)));
    float l = length(n); n = l > 0 ? n / l : -rd;
    float diff = max(dot(n, normalize(float3(0.5f, 0.8f, 0.3f))), 0.0f);
    float rim = 0.25f * max(dot(n, -rd), 0.0f);
    return float3(0.10f, 0.11f, 0.16f) + float3(0.95f, 0.78f, 0.45f) * diff + float3(rim);
}
static void render(const char* path, int iterations, int size, bool sphereTrace, double& seconds, double& cost) {
    Scene s = mengerScene(iterations);
    float deScale = std::pow(3.0f, float(iterations));
    std::vector<unsigned char> img(size_t(size) * size * 3);
    float3 ro(2.3f, 1.7f, 2.9f), fwd = normalize(-ro);
    float3 right = normalize(cross(fwd, float3(0, 1, 0))), up = cross(right, fwd);
    long work = 0;
    auto begin = std::chrono::steady_clock::now();
    for (int y = 0; y < size; ++y) for (int x = 0; x < size; ++x) {
        float u = (x + 0.5f) / size * 2 - 1, v = 1 - (y + 0.5f) / size * 2;
        float3 rd = normalize(fwd * 1.9f + right * u + up * v);
        float t = 0; bool hit = false;
        if (sphereTrace) {
            for (int i = 0; i < 400 && t < 12; ++i) {
                float d = field(s, ro + t * rd) / deScale; ++work;
                if (d < 0.0005f + 0.0008f * t) { hit = true; break; }
                t += d;
            }
        } else {
            RayCastHit h = cast(s, ro, rd, 12.0f, 4000, true);
            work += h.walks; hit = h.hit; t = h.t;
        }
        float3 c = hit ? shade(s, ro + t * rd, rd, 0.6f / deScale) : float3(0.04f, 0.05f, 0.08f);
        for (int k = 0; k < 3; ++k) {
            float ch = k == 0 ? c.x : k == 1 ? c.y : c.z;
            img[(size_t(y) * size + x) * 3 + k] = (unsigned char)(255.0f * std::pow(clamp(ch, 0.0f, 1.0f), 0.4545f));
        }
    }
    seconds = std::chrono::duration<double>(std::chrono::steady_clock::now() - begin).count();
    cost = double(work) / (double(size) * size);
    if (FILE* f = std::fopen(path, "wb")) {
        std::fprintf(f, "P6\n%d %d\n255\n", size, size);
        std::fwrite(img.data(), 1, img.size(), f);
        std::fclose(f);
    }
}

int main(int argc, char** argv) {
    int scenes = argc > 1 ? std::atoi(argv[1]) : 600;
    const char* out = argc > 2 ? argv[2] : nullptr;
    checkShapes();
    Tally tally;
    checkScenes(scenes, 60, tally);
    std::printf("scenes: %d, rays %ld, hits %ld, out of walks %ld, samples %ld\n",
                scenes, tally.rays, tally.hits, tally.exhausted, tally.samples);
    std::printf("walks per ray: %.1f with bounding balls, %.1f without\n",
                double(tally.walks) / tally.rays, double(tally.walksNoBounds) / tally.rays);
    if (out) {
        for (int it = 3; it <= 7; it += 2) {
            char path[512]; double sec, cost;
            std::snprintf(path, sizeof path, "%s/menger-%d-raycast.ppm", out, it);
            render(path, it, 720, false, sec, cost);
            std::printf("menger x%d ray cast:     %.2f walks per pixel, %.2f s on this CPU\n", it, cost, sec);
            std::snprintf(path, sizeof path, "%s/menger-%d-spheretrace.ppm", out, it);
            render(path, it, 720, true, sec, cost);
            std::printf("menger x%d sphere trace: %.2f distance samples per pixel, %.2f s on this CPU\n", it, cost, sec);
        }
    }
    std::printf(failures ? "FAILED: %d\n" : "OK (%d failures)\n", failures);
    return failures ? 1 : 0;
}
