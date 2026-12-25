/// Metal source the compiler assembles. The laws in the comments are theorems in Proofs/ThresholdProofs.
enum ShaderLibrary {
    static let common = """
    #include <metal_stdlib>
    using namespace metal;
    struct Frame { float4 eye, right, up, forward, light, lightRight, lightUp, marched, clearing; float pixel, far; uint2 size; uint lightCells; float step; uint shadows, pad0; };
    struct Record { float t; uint normal, owner; float light; };   // the hit record: all the look pass knows
    struct SolvedHit { float t; float3 normal; };
    constant uint kNothing = 0xffffffff;
    static float3 rayDirection(float2 pixel, constant Frame& f) {
        float2 p = (pixel - 0.5f * float2(f.size)) * f.pixel;
        return normalize(f.forward.xyz + p.x * f.right.xyz - p.y * f.up.xyz);
    }
    static float2 foldOct(float2 v) { return (1.0f - abs(v.yx)) * select(float2(-1), float2(1), v >= 0.0f); }
    static uint packNormal(float3 n) { n /= abs(n.x) + abs(n.y) + abs(n.z); return pack_float_to_snorm2x16(n.z >= 0 ? n.xy : foldOct(n.xy)); }
    static float3 unpackNormal(uint u) { float2 e = unpack_snorm2x16_to_float(u); float3 n = float3(e, 1.0f - abs(e.x) - abs(e.y)); if (n.z < 0) n.xy = foldOct(n.xy); return normalize(n); }
    """

    /// Words: scale, site, ratio, D rows of 4, then L + 1 containers.
    static let cubeRepeat = """
    template<int D> struct Vec { float v[D]; };
    template<int D> static float dotv(Vec<D> a, Vec<D> b) { float s = 0; for (int i = 0; i < D; ++i) s += a.v[i] * b.v[i]; return s; }
    template<int D> static Vec<D> lift(float3 p, float w, float m, constant float* rows) {
        Vec<D> r; for (int i = 0; i < D; ++i) r.v[i] = m * dot(float4(rows[4*i], rows[4*i+1], rows[4*i+2], rows[4*i+3]), float4(p, w)); return r;
    }
    // Where a ray of unit direction is inside a ball; x > y when it misses. (quadric_hit, quadric_miss)
    template<int D> static float2 inBall(Vec<D> p, Vec<D> d, float radius) {
        float b = dotv(p, d), h = radius * radius; for (int i = 0; i < D; ++i) { float n = p.v[i] - b * d.v[i]; h -= n * n; }
        if (h < 0) return float2(1e9f, -1e9f);
        h = sqrt(h); return float2(-b - h, -b + h);
    }
    // The face of the shape that `x` is most outside of: its direction (any length) and its height for
    // size 1. KIND is RepeatShape: 1 cube, 2 octahedron, 3 rhombic. For the ball, the direction outwards.
    template<int D, int KIND> static Vec<D> worstFace(Vec<D> x, thread float& height) {
        Vec<D> n; height = 1;
        if (KIND == 0) return x;
        if (KIND == 2) { for (int i = 0; i < D; ++i) n.v[i] = x.v[i] < 0 ? -1.0f : 1.0f; return n; }
        int a = 0, b = -1; for (int i = 1; i < D; ++i) if (abs(x.v[i]) > abs(x.v[a])) a = i;
        for (int i = 0; i < D; ++i) n.v[i] = 0;
        n.v[a] = x.v[a] < 0 ? -1.0f : 1.0f; height = rsqrt(float(D));
        if (KIND == 3) {
            for (int i = 0; i < D; ++i) if (i != a && (b < 0 || abs(x.v[i]) > abs(x.v[b]))) b = i;
            n.v[b] = x.v[b] < 0 ? -1.0f : 1.0f; height = min(1.0f, 2.0f * rsqrt(float(D)));   // its corners are at 1 or at sqrt(D)/2
        }
        return n;
    }
    // Where a ray enters the shape of size `s`, or 1e9. Starts at the ball around it and jumps to the plane of
    // the face it is most outside of (Clear.to_face), until it is outside none. A face is jumped to at
    // most once (face_once), and one it is not heading into means a miss (Clear.of_face_away).
    template<int D, int KIND> static float enterShape(Vec<D> p, Vec<D> d, float s) {
        if (KIND == 1) {   // few faces, in pairs: all of them at once (ray_mem_faces)
            const float h = s * rsqrt(float(D)); float enter = -1e9f, leave = 1e9f;
            for (int i = 0; i < D; ++i) {
                if (abs(d.v[i]) < 1e-9f) { if (abs(p.v[i]) > h) return 1e9f; continue; }
                const float a = (-h - p.v[i]) / d.v[i], b = (h - p.v[i]) / d.v[i];
                enter = max(enter, min(a, b)); leave = min(leave, max(a, b));
            }
            return enter <= leave ? enter : 1e9f;
        }
        const float2 round = inBall(p, d, s);
        if (KIND == 0 || round.x > round.y) return round.x;
        float t = round.x;
        for (int i = 0; i < 2 * D + 2; ++i) {
            Vec<D> x; for (int j = 0; j < D; ++j) x.v[j] = p.v[j] + t * d.v[j];
            float height; const Vec<D> n = worstFace<D, KIND>(x, height);
            const float outside = dotv(n, x) - height * s;
            if (outside <= 1e-6f * (s + abs(t))) return t;
            const float slope = dotv(n, d);
            if (slope >= -1e-9f) return 1e9f;
            t -= outside / slope;
            if (t > round.y) return 1e9f;
        }
        return t;
    }
    template<int D, int KIND> static float shapeDistance(Vec<D> q, float s) {
        if (KIND == 0) return sqrt(dotv(q, q)) - s;
        for (int i = 0; i < D; ++i) q.v[i] = abs(q.v[i]);
        if (KIND == 1) { float out = 0, in = -1e9f; for (int i = 0; i < D; ++i) { float a = q.v[i] - s * rsqrt(float(D)); out += a > 0 ? a * a : 0; in = max(in, a); } return sqrt(out) + min(in, 0.0f); }
        if (KIND == 2) { float a = 0; for (int i = 0; i < D; ++i) a += q.v[i]; return (a - s) * rsqrt(float(D)); }
        float a = 0, b = 0; for (int i = 0; i < D; ++i) { float x = q.v[i]; if (x > a) { b = a; a = x; } else b = max(b, x); }
        return (a + b - s * min(1.0f, 2.0f * rsqrt(float(D)))) * 0.70710678f;
    }
    // A solid by its faces, already cut and placed: between the latest entry and the earliest exit over
    // all of them (ray_mem_faces). Words: a ball around it, then 4 a face, a unit normal and a height.
    template<int N> static SolvedHit solidHit(float3 o, float3 d, constant float* v) {
        const float3 q = o - float3(v[0], v[1], v[2]); const float along = dot(q, d), h = v[3] - length_squared(q - along * d);
        if (h < 0 || -along + sqrt(h) < 0) return { 1e9f, float3(0) };
        v += 4;
        float enter = 0, leave = 1e9f; int face = -1;
        for (int i = 0; i < N; ++i) {
            const float3 n = float3(v[4*i], v[4*i+1], v[4*i+2]); const float slope = dot(n, d), gap = v[4*i+3] - dot(n, o);
            if (slope < -1e-9f) { float t = gap / slope; if (t > enter) { enter = t; face = i; } }
            else if (slope > 1e-9f) leave = min(leave, gap / slope);
            else if (gap < 0) return { 1e9f, float3(0) };
            if (enter > leave) return { 1e9f, float3(0) };
        }
        if (face < 0) return { 1e9f, float3(0) };
        return { enter, float3(v[4*face], v[4*face+1], v[4*face+2]) };
    }
    template<int N> static float solidDistance(float3 p, constant float* v) {
        v += 4; float e = -1e9f; for (int i = 0; i < N; ++i) e = max(e, dot(float4(p, -1), float4(v[4*i], v[4*i+1], v[4*i+2], v[4*i+3]))); return e;
    }
    // The first hit of a repeat, without folding the ray: copies are moved, not turned
    // (image_copy_unturned), and a missed container clears all it holds (Clear.mono).
    // Proofs/ThresholdProofs/Loop.lean models this loop: it misses nothing, returns the first hit
    // and ends, for an eye outside the shape. Copies too large to fit are cut at the mirrors
    // between them, which Cut.lean covers for every size (cube_cut_piece).
    // Keep the two in step.
    template<int D, int L, int KIND> static SolvedHit walk(float3 eye, float3 rd, float limit, constant float* v) {
        const SolvedHit nothing = { 1e9f, float3(0) };
        const float size = v[0], site = v[1], ratio = v[2]; constant float* rows = v + 3; constant float* around = rows + 4 * D;
        Vec<D> p = lift<D>(eye, 1, 1, rows); const Vec<D> d = lift<D>(rd, 0, size, rows);
        const float2 whole = inBall(p, d, around[0]);
        if (whole.x > whole.y || whole.y <= 0 || whole.x * size >= limit) return nothing;
        float t = max(whole.x, 0.0f), best = 1e9f, x = enterShape<D, KIND>(p, d, 1.0f); Vec<D> centre = p;
        // Without levels the ball is its own container, so allow for rounding between the two.
        if (x > 0 && x < 1e9f && x >= t - 1e-5f * max(t, 1.0f)) best = x;
        float until[L + 1], leaves[L + 1], shift[L + 1]; int axis[L + 1];
        until[0] = leaves[0] = whole.y;
        int k = 0; float scale = 1.0f; bool found = false;
        for (int i = 0; i < 512; ++i) {
            float end = until[k];
            if (k < L && t < leaves[k]) {
                const float ahead = t + 2e-5f * max(t, 1.0f);
                int top = 0; float most = -1.0f;
                for (int j = 0; j < D; ++j) { float a = abs(p.v[j] + ahead * d.v[j]); if (a > most) { most = a; top = j; } }
                const float side = p.v[top] + ahead * d.v[top] < 0 ? -1.0f : 1.0f, po = side * p.v[top], pd = side * d.v[top];
                // Mirrors where another child takes over; each is met at most once. (mirror_crossed_once)
                for (int j = 0; j < D; ++j) if (j != top) {
                    float a = d.v[j] - pd, b = -d.v[j] - pd;
                    if (a > 0) { float y = (po - p.v[j]) / a; if (y > ahead) end = min(end, y); }
                    if (b > 0) { float y = (po + p.v[j]) / b; if (y > ahead) end = min(end, y); }
                }
                const float move = side * site * scale;
                p.v[top] -= move;
                // The container: a ball, or for the octahedron and the rhombic solids their own shape, which
                // fits much more closely (level_subset_seminorm).
                const float room = around[k + 1] * scale * ratio;
                float2 inside = inBall(p, d, room);
                if (KIND >= 2 && inside.x <= inside.y && inside.y > ahead && inside.x < end)
                    inside.x = enterShape<D, KIND>(p, d, KIND == 3 ? room * max(1.0f, 0.5f * sqrt(float(D))) : room);
                if (inside.x <= inside.y && inside.y > ahead && inside.x < end) {
                    t = max(t, inside.x);
                    if (best <= t) { found = true; break; }
                    ++k; scale *= ratio; axis[k] = top; shift[k] = move; until[k] = end; leaves[k] = inside.y;
                    x = enterShape<D, KIND>(p, d, scale);
                    if (x >= t - 1e-5f && x <= end && x < best) { best = x; centre = p; }
                    continue;
                }
                p.v[top] += move;
            }
            if (best <= end) { found = true; break; }
            t = end;
            if (t * size >= limit) break;
            while (k > 0 && until[k] <= t) { p.v[axis[k]] += shift[k]; scale /= ratio; --k; }
            if (k == 0 && t >= whole.y) break;
        }
        if (!found || best <= 0) return nothing;
        for (int i = 0; i < D; ++i) centre.v[i] += best * d.v[i];
        float height; const Vec<D> up = worstFace<D, KIND>(centre, height);
        float3 n = 0; for (int i = 0; i < D; ++i) n += up.v[i] * float3(rows[4*i], rows[4*i+1], rows[4*i+2]);
        return { best * size, normalize(n) };
    }
    // The same shape as a distance, for comparison. A slice keeps only a lower bound. (slice_safe)
    template<int D, int L, int KIND> static float cubeDistance(float3 at, constant float* v) {
        const float size = v[0], site = v[1], ratio = v[2]; constant float* rows = v + 3; constant float* around = rows + 4 * D;
        Vec<D> q = lift<D>(at, 1, 1, rows);
        float scale = 1.0f, best = shapeDistance<D, KIND>(q, 1.0f);
        for (int k = 0; k < L; ++k) {
            if (sqrt(dotv(q, q)) - around[k] * scale >= best) break;
            for (int i = 0; i < D; ++i) q.v[i] = abs(q.v[i]);
            for (int i = 1; i < D; ++i) { float a = max(q.v[0], q.v[i]), b = min(q.v[0], q.v[i]); q.v[0] = a; q.v[i] = b; }
            q.v[0] -= site * scale; scale *= ratio;
            best = min(best, shapeDistance<D, KIND>(q, scale));
        }
        return best * size;
    }
    // From the world to a node's own space, turned, moved and scaled.
    static float3 placed(float4 p, constant float* w) { return float3(dot(float4(w[0], w[1], w[2], w[3]), p), dot(float4(w[4], w[5], w[6], w[7]), p), dot(float4(w[8], w[9], w[10], w[11]), p)); }
    // Room cleared around the viewer, `v` away along the node's axes. (clearing_safe, clearing_adds)
    static float cleared(float d, float3 v, constant Frame& f) {
        const float radius = f.clearing.x, fade = f.clearing.z; const float3 c = abs(v) - radius;
        const float inside = -mix(length(v) - radius, length(max(c, 0.0f)) + min(max(c.x, max(c.y, c.z)), 0.0f), f.clearing.y);
        const float soft = max(fade - abs(d - inside), 0.0f);
        return mix(d, max(d, inside) + soft * soft / (4.0f * fade), f.clearing.w);
    }
    // A placed formula. Words: 3 rows of 4, scale, container, step, then its own. Well outside the
    // container the distance to that is enough, and the formula is not run. (Clear.mono) A cut
    // formula ends at its container. (Clear.inter)
    #define CONTAINER(w) ((w)[12] * (w)[14] * (length(placed(float4(p, 1), w)) - (w)[13]))
    #define FORMULA(name, words, cut) \\
        constant float* w = words; const float3 q = placed(float4(p, 1), w); \\
        float e = length(q) - w[13]; if (e < 0.05f * w[13]) { float inner = name(q, w + 15); e = cut ? max(e, inner) : inner; } e *= w[12]; \\
        if (clearing) e = cleared(e, w[12] * placed(float4(p - f.eye.xyz, 0), w), f); \\
        e *= w[14];
    """

    /// Words: scale, D rows of 4, then L + 1 frames (D walls, a plane, its height, a container) and
    /// L links (a site, a turn undone by rows, a ratio).
    static let polytopeRepeat = """
    \(MirrorGroup.allCases.map { "constant float kWalls_\($0.rawValue)[] = { \($0.walls.flatMap { $0 }.map { "\(Float($0))f" }.joined(separator: ", ")) };" }.joined(separator: "\n"))
    template<int G> static constant float* wallsOf(constant float* live) {
        return \(MirrorGroup.allCases.enumerated().map { "G == \($0.offset + 1) ? kWalls_\($0.element.rawValue) : " }.joined())live;
    }
    template<int D> static float dotc(Vec<D> a, constant float* b) { float s = 0; for (int i = 0; i < D; ++i) s += a.v[i] * b[i]; return s; }
    template<int D> struct Chamber { constant float* walls; constant float* plane; float height, around; };
    template<int D, int G> static Chamber<D> frameAt(constant float* v, int k) {
        constant float* f = v + 1 + 4 * D + k * (D * D + D + 2); return { wallsOf<G>(f), f + D * D, f[D * D + D], f[D * D + D + 1] };
    }
    template<int D, int L> static constant float* linkAt(constant float* v, int k) { return v + 1 + 4 * D + (L + 1) * (D * D + D + 2) + k * (D + D * D + 1); }
    template<int D> static void reflect(thread Vec<D>& x, constant float* n, float k) { for (int i = 0; i < D; ++i) x.v[i] -= 2.0f * k * n[i]; }
    // Folds the whole ray into the chamber its point at `t` belongs to. One rigid motion (foldAll_eq_motion),
    // found within as many passes as the group has mirrors (foldAll_iterate_chamber).
    template<int D> static void foldRay(thread Vec<D>& p, thread Vec<D>& d, float t, constant float* walls) {
        for (int pass = 0; pass < 60; ++pass) {
            bool moved = false;
            for (int j = 0; j < D; ++j) {
                constant float* n = walls + j * D; const float a = dotc(p, n), b = dotc(d, n);
                if (a + t * b < 0) { reflect(p, n, a); reflect(d, n, b); moved = true; }
            }
            if (!moved) break;
        }
    }
    template<int D> static Vec<D> turnedBack(Vec<D> x, constant float* rows) { Vec<D> r; for (int i = 0; i < D; ++i) r.v[i] = dotc(x, rows + i * D); return r; }

    // The first hit. In one chamber there is one copy, and a solid is one plane, so each stretch asks for
    // one plane or ball, one container and the next wall. Loop.lean covers the loop and Turn.lean the
    // stretches (fold_piece, fold_skip, turned_ray_mem), for any turn and any polytope on each level.
    template<int D, int L, int G> static SolvedHit chamberWalk(float3 eye, float3 rd, float limit, constant float* v) {
        const SolvedHit nothing = { 1e9f, float3(0) };
        const float size = v[0]; constant float* rows = v + 1;
        // The current level lives in registers; the levels above it wait on a stack.
        Vec<D> P[L + 1], E[L + 1]; float S[L + 1], U[L + 1], V[L + 1];
        Vec<D> p = lift<D>(eye, 1, 1, rows), d = lift<D>(rd, 0, size, rows); float scale = 1, until, leaves;
        const float2 whole = inBall(p, d, frameAt<D, G>(v, 0).around);
        if (whole.x > whole.y || whole.y <= 0 || whole.x * size >= limit) return nothing;
        float t = max(whole.x, 0.0f), best = 1e9f; int k = 0, owner = 0; bool found = false;
        until = leaves = whole.y;
        bool missed = false;   // the copy of this chamber was missed, and the ray only crossed mirrors through it
        for (int i = 0; i < 1024; ++i) {
            float end = until; int through = -1;
            if (t < leaves) {
                const Chamber<D> c = frameAt<D, G>(v, k); const float ahead = t + 2e-5f * max(t, 1.0f);
                foldRay(p, d, ahead, c.walls);
                for (int j = 0; j < D; ++j) {
                    const float b = dotc(d, c.walls + j * D); if (b >= 0) continue;
                    const float y = -dotc(p, c.walls + j * D) / b; if (y > ahead && y < end) { end = y; through = j; }
                }
                // The shape of this frame.
                float x = 1e9f;
                if (c.height > 0) {
                    const float gap = c.height * scale - dotc(p, c.plane), slope = dotc(d, c.plane);
                    if (gap - t * slope >= 0) x = t; else if (slope < 0) x = gap / slope;
                } else {
                    const float2 b = inBall(p, d, scale); if (b.x <= b.y && b.y > t) x = max(b.x, t);
                }
                if (x <= end && x < best && x > 0) { best = x; owner = k; }
                if (k < L && !missed) {
                    constant float* link = linkAt<D, L>(v, k);
                    Vec<D> q = p; for (int j = 0; j < D; ++j) q.v[j] -= scale * link[j];
                    q = turnedBack(q, link + D);
                    const Vec<D> e = turnedBack(d, link + D);
                    const float s = scale * link[D + D * D];
                    const float2 inside = inBall(q, e, frameAt<D, G>(v, k + 1).around * s);
                    if (inside.x <= inside.y && inside.y > ahead && inside.x < end) {
                        t = max(t, inside.x);
                        if (best <= t) { found = true; break; }
                        P[k] = p; E[k] = d; S[k] = scale; U[k] = until; V[k] = leaves; ++k;
                        p = q; d = e; scale = s; until = end; leaves = inside.y;
                        continue;
                    }
                    // Missed for good, not only in this chamber: past a mirror through the site the copy's ball is
                    // the same ball (image_closedBall, swap), so it need not be asked for again.
                    missed = inside.x > inside.y || inside.y <= ahead;
                }
            }
            if (best <= end) { found = true; break; }
            if (through >= 0 && k < L && missed) {
                constant float* link = linkAt<D, L>(v, k); constant float* n = wallsOf<G>(v + 1 + 4 * D + k * (D * D + D + 2)) + through * D;
                float on = 0; for (int j = 0; j < D; ++j) on += link[j] * n[j];
                missed = abs(on) < 1e-5f;
            } else missed = false;
            t = end;
            if (t * size >= limit) break;
            if (k > 0 && until <= t) {
                do { --k; } while (k > 0 && U[k] <= t);
                p = P[k]; d = E[k]; scale = S[k]; until = U[k]; leaves = V[k]; missed = false;
            }
            if (k == 0 && t >= whole.y) break;
        }
        if (!found || best <= 0) return nothing;
        // The normal: carry the three directions of the picture down to the frame that was hit.
        Vec<D> at = lift<D>(eye, 1, 1, rows), along = lift<D>(rd, 0, size, rows); float s = 1;
        const float before = best - 2e-5f * max(best, 1.0f);
        for (int i = 0; i < D; ++i) at.v[i] += before * along.v[i];
        Vec<D> axes[3]; for (int a = 0; a < 3; ++a) for (int i = 0; i < D; ++i) axes[a].v[i] = rows[4 * i + a];
        for (int f = 0; f <= owner; ++f) {
            const Chamber<D> c = frameAt<D, G>(v, f);
            for (int pass = 0; pass < 60; ++pass) {
                bool moved = false;
                for (int j = 0; j < D; ++j) {
                    constant float* n = c.walls + j * D; const float a = dotc(at, n);
                    if (a < 0) { reflect(at, n, a); for (int m = 0; m < 3; ++m) reflect(axes[m], n, dotc(axes[m], n)); moved = true; }
                }
                if (!moved) break;
            }
            if (f == owner) {
                float3 n; for (int m = 0; m < 3; ++m) n[m] = c.height > 0 ? dotc(axes[m], c.plane) : dotv(axes[m], at);
                return { best * size, normalize(n) };
            }
            constant float* link = linkAt<D, L>(v, f);
            for (int j = 0; j < D; ++j) at.v[j] -= s * link[j];
            at = turnedBack(at, link + D); for (int m = 0; m < 3; ++m) axes[m] = turnedBack(axes[m], link + D);
            s *= link[D + D * D];
        }
        return nothing;
    }
    // The same shape as a distance, for comparison.
    template<int D, int L, int G> static float chamberDistance(float3 world, constant float* v) {
        Vec<D> q = lift<D>(world, 1, 1, v + 1); float s = 1, best = 1e9f;
        for (int k = 0; k <= L; ++k) {
            const Chamber<D> c = frameAt<D, G>(v, k); const float size = sqrt(dotv(q, q));
            if (size - c.around * s >= best) break;
            Vec<D> none = q; foldRay(q, none, 0.0f, c.walls);
            best = min(best, c.height > 0 ? dotc(q, c.plane) - c.height * s : size - s);
            if (k == L) break;
            constant float* link = linkAt<D, L>(v, k);
            for (int j = 0; j < D; ++j) q.v[j] -= s * link[j];
            q = turnedBack(q, link + D); s *= link[D + D * D];
        }
        return best * v[0];
    }
    """

    static let geometryPasses = """
    struct Pass { uint block, parent; };
    // Shared rays: how far a whole block of pixels is clear. (Clear.of_neighbour)
    kernel void blocks(constant Frame& f [[buffer(0)]], constant Arena& a [[buffer(1)]], constant Pass& pass [[buffer(2)]],
                       device const float* in [[buffer(3)]], device float* out [[buffer(4)]], uint2 id [[thread_position_in_grid]]) {
        float t = 0;
        if (pass.parent) { uint2 q = id * pass.block / pass.parent; t = in[q.y * ((f.size.x + pass.parent - 1) / pass.parent) + q.x]; }
        const float3 rd = rayDirection((float2(id) + 0.5f) * float(pass.block), f);
        const float spread = 0.7072f * float(pass.block) * f.pixel;
        for (int i = 0; i < 300 && t < f.far; ++i) {
            float e = marchBlocks(f.eye.xyz + t * rd, f, a, kClears), gap = spread * t;
            if (e < 3.0f * gap) break;
            t += e - gap;
        }
        out[id.y * ((f.size.x + pass.block - 1) / pass.block) + id.x] = t;
    }
    // Shared shadow rays: the same from the light. Its rays run side by side, so a block keeps one
    // width at every depth (light_block). `out` is how deep each cell is clear, from the light's side
    // of the ball that holds every marched node. The camera plays no part, so it is reused:
    // room cleared around the viewer is left out, which only makes it more careful. (clearing_adds)
    kernel void lightBlocks(constant Frame& f [[buffer(0)]], constant Arena& a [[buffer(1)]], constant Pass& pass [[buffer(2)]],
                            device const float* in [[buffer(3)]], device float* out [[buffer(4)]], uint2 id [[thread_position_in_grid]]) {
        const uint wide = f.lightCells / pass.block; const float radius = f.marched.w, cell = 2.0f * radius / float(wide), spread = 0.7072f * cell;
        float t = 0;
        if (pass.parent) { uint2 q = id * pass.block / pass.parent; t = in[q.y * (f.lightCells / pass.parent) + q.x]; }
        const float2 at = (float2(id) + 0.5f) * cell - radius;
        const float3 o = f.marched.xyz + at.x * f.lightRight.xyz + at.y * f.lightUp.xyz + radius * f.light.xyz;
        for (int i = 0; i < 300 && t < 2.0f * radius; ++i) {
            float e = marchBlocks(o - t * f.light.xyz, f, a, false);
            if (e < 3.0f * spread) break;
            t += e - spread;
        }
        out[id.y * wide + id.x] = t;
    }
    // How far a shadow ray from `p` has to go before the light has cleared the rest. (Clear.meets_light)
    static float shadowLength(float3 p, constant Frame& f, device const float* cleared) {
        const float3 q = p - f.marched.xyz; const float radius = f.marched.w, height = dot(q, f.light.xyz);
        const float2 at = float2(dot(q, f.lightRight.xyz), dot(q, f.lightUp.xyz));
        if (length_squared(at) > radius * radius) return 0;   // passes beside everything marched
        float t = 0;
        if (f.lightCells) {
            uint2 c = min(uint2((at + radius) * (float(f.lightCells) / (2.0f * radius))), f.lightCells - 1);
            t = cleared[c.y * f.lightCells + c.x];
        }
        return radius - t - height;
    }
    static float3 slope(float3 p, float e, constant Frame& f, constant Arena& a) {
        int o; const float2 k = float2(1, -1);
        return normalize(k.xyy * marchAll(p + k.xyy * e, f, a, o) + k.yyx * marchAll(p + k.yyx * e, f, a, o)
                       + k.yxy * marchAll(p + k.yxy * e, f, a, o) + k.xxx * marchAll(p + k.xxx * e, f, a, o));
    }
    kernel void geometry(constant Frame& f [[buffer(0)]], constant Arena& a [[buffer(1)]], constant Pass& pass [[buffer(2)]],
                         device const float* in [[buffer(3)]], device Record* out [[buffer(4)]],
                         device const float* cleared [[buffer(5)]], uint2 id [[thread_position_in_grid]]) {
        const float3 eye = f.eye.xyz, rd = rayDirection(float2(id) + 0.5f, f), light = f.light.xyz;
        int owner; SolvedHit hit = solveAll(eye, rd, a, owner);
        if (kMarches) {
            // A solved hit caps the march. (Clear.union)
            const float stop = min(hit.t, f.far);
            float t = 0; int who = -1; bool landed = false;
            if (pass.parent) { uint2 q = id / pass.parent; t = in[q.y * ((f.size.x + pass.parent - 1) / pass.parent) + q.x]; }
            for (int i = 0; i < 400 && t < stop; ++i) {
                float e = marchAll(eye + t * rd, f, a, who);
                if (e < 0.5f * f.pixel * t * f.step) { landed = true; break; }
                t += e;
            }
            if (landed) { hit.t = t; owner = who; hit.normal = slope(eye + t * rd, 0.5f * f.pixel * t, f, a); }
        }
        Record r = { -1.0f, 0, kNothing, 0 };
        if (owner >= 0) {
            r.t = hit.t; r.owner = uint(owner); r.normal = packNormal(hit.normal);
            r.light = max(dot(hit.normal, light), 0.0f);
            if (r.light > 0 && f.shadows) {
                const float lift = 1.5f * f.pixel * hit.t; const float3 p = eye + hit.t * rd + lift * hit.normal;
                if (occludedBySolved(p, light, a)) r.light = 0;
                else if (kMarches) {
                    const float stop = shadowLength(p, f, cleared);
                    float t = lift; int who;
                    for (int i = 0; i < 160 && t < stop; ++i) { float e = marchAll(p + t * light, f, a, who); if (e < 0.25f * lift * f.step) { r.light = 0; break; } t += e; }
                }
            }
        }
        out[id.y * f.size.x + id.x] = r;
    }
    """

    /// The look pass has its own library. It reads the hit record and can never touch geometry.
    static let look = common + """

    struct Look { float4 sky; float ambient; uint count; float2 pad; };
    kernel void look(constant Frame& f [[buffer(0)]], constant Look& look [[buffer(1)]], constant float4* colors [[buffer(2)]],
                     device const Record* in [[buffer(3)]], device uchar4* out [[buffer(4)]], uint2 id [[thread_position_in_grid]]) {
        const Record r = in[id.y * f.size.x + id.x];
        float3 c = look.sky.rgb * mix(1.15f, 0.6f, float(id.y) / float(f.size.y));
        if (r.owner != kNothing) {
            const float3 n = unpackNormal(r.normal);
            c = colors[r.owner].rgb * (look.ambient * (0.65f + 0.35f * n.y) * (0.5f + look.sky.rgb) + (1.0f - look.ambient) * r.light);
        }
        out[id.y * f.size.x + id.x] = uchar4(uchar3(pow(saturate(c), 1.0f / 2.2f) * 255.0f + 0.5f), 255);
    }
    // Puts the finished picture on screen.
    kernel void show(device const uchar4* picture [[buffer(0)]], texture2d<float, access::write> screen [[texture(0)]], uint2 id [[thread_position_in_grid]]) {
        screen.write(float4(picture[id.y * screen.get_width() + id.x]) / 255.0f, id);
    }
    """
}
