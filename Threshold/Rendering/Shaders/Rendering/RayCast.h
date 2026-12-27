// === RAY CAST ===
// Exact ray intersection for a construction primitive seen through a stack of
// piecewise-affine transforms, as an alternative to sphere tracing.
// Derivations: Context/RAY_CAST.md. Numerical check: Scripts/check_ray_cast.py,
// which compiles THIS file as C++ against the transforms in FractalCommon.h.
//
// The idea. A fold, a tiling, a scale, a turn and a move are all affine on
// each of their cells, so between two crease crossings a straight ray stays a
// straight ray, with the same parameter t. A walk carries the ray (not a
// point) through the stack, takes every fold decision at one parameter, and
// records the nearest parameter at which any decision would change. Up to
// there the primitive is intersected in closed form. Past it the walk starts
// again. A bounding ball per stack position lets a walk stop early, and jump
// to where the ball begins, when nothing further down can be hit.
//
// Not yet included by any shader: the entry point below is the whole
// interface, and wiring it into the fragment path is a separate change.

#ifndef RayCast_h
#define RayCast_h

// A walk restarts this far past a crease, relative to max(1, t). Float32
// cannot place a crease better than about 1e-6 of the ray's coordinates.
constant float kRayCastCreaseStep = 1.5e-5f;
constant float kRayCastNoBound = 1e30f;

struct RayCastRay {
    float3 o;     // image of the ray after the steps walked so far:
    float3 d;     //   point(tau) = o + tau * d, tau measured from the walk's start
    float t;      // parameter the cell decisions are taken at
    float exit;   // nearest crease past `t` found so far
    float end;    // past this, nothing further down the stack can be hit
};

// x = center, w = radius; a radius of kRayCastNoBound means "unbounded".
struct RayCastBounds {
    float4 before[kMaxSpaceWarpOps];   // everything solid, in the space before slot i
    float4 shape;                      // the primitive itself, after the last slot
};

struct RayCastHit {
    float t;
    bool hit;
    int walks;
};

// `s` is the value at r.t of a function affine in the parameter, `ds` its
// slope, and the sign of `s` (zero counts as positive) has decided a cell.
// Its root, if ahead, is where that decision changes.
FORCE_INLINE void rcCrease(thread RayCastRay& r, float s, float ds) {
    bool toward = (s < 0.0f) ? (ds > 0.0f) : (ds < 0.0f);
    if (toward) r.exit = min(r.exit, r.t - s / ds);
}

// p -= amount * 2 * (dot(p, n) - h) * n wherever dot(p, n) < h.
FORCE_INLINE bool rcReflect(thread RayCastRay& r, float3 n, float h, float amount) {
    float on = dot(r.o, n) - h;
    float dn = dot(r.d, n);
    float s = on + r.t * dn;
    rcCrease(r, s, dn);
    if (s < 0.0f) {
        r.o -= (2.0f * amount * on) * n;
        r.d -= (2.0f * amount * dn) * n;
        return true;
    }
    return false;
}

FORCE_INLINE void rcBlend(thread RayCastRay& r, float3 o0, float3 d0, float t) {
    r.o = mix(o0, r.o, t);
    r.d = mix(d0, r.d, t);
}

// Keep the part of the walk that can still reach the ball. False: none can.
FORCE_INLINE bool rcBall(thread RayCastRay& r, float4 ball) {
    if (ball.w > 1e19f) return true;
    float radius = ball.w * 1.002f + 1e-6f;
    float3 oc = r.o - float3(ball.x, ball.y, ball.z);
    float a = dot(r.d, r.d);
    float b = dot(oc, r.d);
    float c = dot(oc, oc) - radius * radius;
    if (a < 1e-30f) return c <= 0.0f;
    float disc = b * b - a * c;
    if (disc < 0.0f) return false;
    float root = sqrt(disc);
    float t0 = (-b - root) / a;
    float t1 = (-b + root) / a;
    if (t1 < r.t || t0 > min(r.exit, r.end)) return false;
    r.t = max(r.t, t0);
    r.end = min(r.end, t1);
    return true;
}

// ── One function per step, mirroring warpX(p, op) in FractalCommon.h ────────

FORCE_INLINE void rcMirror(thread RayCastRay& r, SpaceWarpOp op) {          // 2
    float t = clamp(op.strength, 0.0f, 1.0f);
    if (op.axisX * t > 0.0f) rcReflect(r, float3(1.0f, 0.0f, 0.0f), 0.0f, op.axisX * t);
    if (op.axisY * t > 0.0f) rcReflect(r, float3(0.0f, 1.0f, 0.0f), 0.0f, op.axisY * t);
    if (op.axisZ * t > 0.0f) rcReflect(r, float3(0.0f, 0.0f, 1.0f), 0.0f, op.axisZ * t);
}

// One axis of the box fold. `o`, `d` are that axis of the ray.
FORCE_INLINE void rcBoxFoldAxis(thread RayCastRay& r, thread float& o, thread float& d,
                                float L, bool hall, float t) {
    float p = o + r.t * d;
    float fo = o, fd = d;
    if (hall) {
        // Triangle wave: cells 2L wide, every other one mirrored.
        float u = p + L;
        float cell = floor(u / (2.0f * L));
        rcCrease(r, u - 2.0f * L * cell, d);
        rcCrease(r, 2.0f * L * (cell + 1.0f) - u, -d);
        bool odd = fmod(fabs(cell), 2.0f) > 0.5f;
        fo = odd ? 2.0f * L * cell - o : o - 2.0f * L * cell;
        fd = odd ? -d : d;
    } else {
        rcCrease(r, L - p, -d);
        rcCrease(r, p + L, d);
        if (p > L) { fo = 2.0f * L - o; fd = -d; }
        else if (p < -L) { fo = -2.0f * L - o; fd = -d; }
    }
    o = mix(o, fo, t);
    d = mix(d, fd, t);
}
FORCE_INLINE void rcBoxFold(thread RayCastRay& r, SpaceWarpOp op) {         // 3
    float t = clamp(op.strength, 0.0f, 1.0f);
    bool hall = op.p2 > 0.5f;
    rcBoxFoldAxis(r, r.o.x, r.d.x, op.axisX, hall, t);
    rcBoxFoldAxis(r, r.o.y, r.d.y, op.axisY, hall, t);
    rcBoxFoldAxis(r, r.o.z, r.d.z, op.axisZ, hall, t);
}

// The mirror form of the Kaleidoscope only (no spin, at most 9 segments).
FORCE_INLINE int rcKaleidoMirrors(SpaceWarpOp op) {
    return int(ceil(0.5f * (M_PI_F / op.p1 - 1.0f) - 1e-4f));
}
FORCE_INLINE void rcKaleido(thread RayCastRay& r, SpaceWarpOp op) {         // 6
    float t = clamp(op.strength, 0.0f, 1.0f);
    float3 n = float3(op.axisX, op.axisY, op.axisZ);
    bool tilted = n.y < 0.999999f;
    float3 o0 = r.o, d0 = r.d;
    if (tilted) {
        r.o = warpAlignAxisToY(r.o, n, false);
        r.d = warpAlignAxisToY(r.d, n, false);
    }
    int mirrors = rcKaleidoMirrors(op);
    float cs; float sn = sincos(op.p1, cs);
    rcReflect(r, float3(0.0f, 0.0f, 1.0f), 0.0f, 1.0f);
    for (int i = 0; i < 4; ++i) {
        if (i >= mirrors) break;
        // v -= 2 max(dot(v, edge), 0) edge: a reflection where dot(v, -edge) < 0.
        float3 edge = (i & 1) ? float3(sn, 0.0f, cs) : float3(sn, 0.0f, -cs);
        rcReflect(r, edge, 0.0f, 1.0f);
    }
    if (tilted) {
        r.o = warpAlignAxisToY(r.o, n, true);
        r.d = warpAlignAxisToY(r.d, n, true);
    }
    rcBlend(r, o0, d0, t);
}

// Spherical and Euclidean groups. Hyperbolic ones invert in a sphere, which
// bends a ray into a circle: rcStepSupported turns them away.
FORCE_INLINE bool rcCoxeterIsHyperbolic(SpaceWarpOp op) {
    return op.p2 < 0.0f ? op.axisY > 0.0f : op.axisY < 0.0f;
}
FORCE_INLINE void rcCoxeter(thread RayCastRay& r, SpaceWarpOp op) {         // 11, 18
    float t = clamp(op.strength, 0.0f, 1.0f);
    if (t <= 0.0f) return;
    float3 o0 = r.o, d0 = r.d;
    float sourceAngle = op.axisZ;
    float c = 1.0f, s = 0.0f;
    if (fabs(sourceAngle) > 1e-6f) {
        s = sincos(sourceAngle, c);
        r.o = float3(c * r.o.x - s * r.o.z, r.o.y, s * r.o.x + c * r.o.z);
        r.d = float3(c * r.d.x - s * r.d.z, r.d.y, s * r.d.x + c * r.d.z);
    }
    const float3 n0 = float3(1.0f, 0.0f, 0.0f);
    float3 n1 = float3(op.p1, op.p2, 0.0f);
    if (op.p2 < 0.0f) {
        // Euclidean {4,3,4} honeycomb: the fourth mirror is the plane z = axisX.
        n1 = float3(op.p1, sqrt(max(1.0f - op.p1 * op.p1, 0.0f)), 0.0f);
        float3 n2 = float3(0.0f, op.p2, sqrt(max(1.0f - op.p2 * op.p2, 0.0f)));
        for (int i = 0; i < 64; ++i) {
            bool folded = rcReflect(r, n0, 0.0f, 1.0f);
            folded = rcReflect(r, n1, 0.0f, 1.0f) || folded;
            folded = rcReflect(r, n2, 0.0f, 1.0f) || folded;
            folded = rcReflect(r, float3(0.0f, 0.0f, -1.0f), -op.axisX, 1.0f) || folded;
            if (!folded) break;
        }
    } else if (op.axisY > 0.0f) {
        float3 n2 = float3(0.0f, op.axisX, op.axisY);
        int passes = coxeterSphericalPasses(-op.p1, -op.axisX * op.p2);
        for (int i = 0; i < passes; ++i) {
            rcReflect(r, n0, 0.0f, 1.0f);
            rcReflect(r, n1, 0.0f, 1.0f);
            rcReflect(r, n2, 0.0f, 1.0f);
        }
    } else {
        // Euclidean: the third mirror is the plane y = axisX.
        for (int i = 0; i < 64; ++i) {
            bool folded = rcReflect(r, n0, 0.0f, 1.0f);
            folded = rcReflect(r, n1, 0.0f, 1.0f) || folded;
            folded = rcReflect(r, float3(0.0f, -1.0f, 0.0f), -op.axisX, 1.0f) || folded;
            if (!folded) break;
        }
    }
    if (fabs(sourceAngle) > 1e-6f) {
        r.o = float3(c * r.o.x + s * r.o.z, r.o.y, -s * r.o.x + c * r.o.z);
        r.d = float3(c * r.d.x + s * r.d.z, r.d.y, -s * r.d.x + c * r.d.z);
    }
    rcBlend(r, o0, d0, t);
}

FORCE_INLINE void rcPlaneFold(thread RayCastRay& r, SpaceWarpOp op) {       // 12
    float intensity = clamp(op.strength, 0.0f, 1.0f);
    if (intensity <= 0.0f) return;
    rcReflect(r, warpAxisNorm(op), op.p1, intensity);
}

FORCE_INLINE void rcMengerFold(thread RayCastRay& r, SpaceWarpOp op) {      // 13
    float t = clamp(op.strength, 0.0f, 1.0f);
    float3 o0 = r.o, d0 = r.d;
    rcReflect(r, float3(1.0f, 0.0f, 0.0f), 0.0f, 1.0f);
    rcReflect(r, float3(0.0f, 1.0f, 0.0f), 0.0f, 1.0f);
    rcReflect(r, float3(0.0f, 0.0f, 1.0f), 0.0f, 1.0f);
    // Each swap of the sort is the mirror between the two coordinates.
    const float h = 0.70710678118f;
    rcReflect(r, float3(h, -h, 0.0f), 0.0f, 1.0f);
    rcReflect(r, float3(h, 0.0f, -h), 0.0f, 1.0f);
    rcReflect(r, float3(0.0f, h, -h), 0.0f, 1.0f);
    rcBlend(r, o0, d0, t);
}

FORCE_INLINE void rcTilingAxis(thread RayCastRay& r, thread float& o, thread float& d,
                               float s, bool mirrorCells, float t) {
    if (s <= 1e-6f) return;
    float p = o + r.t * d;
    float cell = round(p / s);
    float u = p - s * cell;
    rcCrease(r, u + 0.5f * s, d);
    rcCrease(r, 0.5f * s - u, -d);
    float fo = o - s * cell, fd = d;
    if (mirrorCells && fmod(fabs(cell), 2.0f) > 0.5f) { fo = -fo; fd = -fd; }
    o = mix(o, fo, t);
    d = mix(d, fd, t);
}
FORCE_INLINE void rcTiling(thread RayCastRay& r, SpaceWarpOp op) {          // 14
    float t = clamp(op.strength, 0.0f, 1.0f);
    bool mirrorCells = op.p2 > 0.5f;
    rcTilingAxis(r, r.o.x, r.d.x, op.axisX, mirrorCells, t);
    rcTilingAxis(r, r.o.y, r.d.y, op.axisY, mirrorCells, t);
    rcTilingAxis(r, r.o.z, r.d.z, op.axisZ, mirrorCells, t);
}

FORCE_INLINE void rcOffsetFoldAxis(thread RayCastRay& r, thread float& o, thread float& d,
                                   float c, float t) {
    float g = o + c + r.t * d;
    rcCrease(r, g, d);
    float fo = o + c, fd = d;
    if (g < 0.0f) { fo = -fo; fd = -fd; }
    o = mix(o, fo, t);
    d = mix(d, fd, t);
}
FORCE_INLINE void rcOffsetFold(thread RayCastRay& r, SpaceWarpOp op) {      // 16
    float t = clamp(op.strength, 0.0f, 1.0f);
    rcOffsetFoldAxis(r, r.o.x, r.d.x, op.axisX, t);
    rcOffsetFoldAxis(r, r.o.y, r.d.y, op.axisY, t);
    rcOffsetFoldAxis(r, r.o.z, r.d.z, op.axisZ, t);
}

FORCE_INLINE float3 rcRotate(float3 p, SpaceWarpOp op, float sine) {        // 20
    float3 axis = warpAxisNorm(op);
    return p * op.p1 + cross(axis, p) * sine + axis * (dot(axis, p) * (1.0f - op.p1));
}

// ── Which steps have a ray form ─────────────────────────────────────────────

FORCE_INLINE bool rcStepSupported(SpaceWarpOp op) {
    if ((op.groupControl & (kSpaceWarpWideHead | kSpaceWarpWideTail)) != 0) return false;
    switch (warpOpType(op)) {
        case 2: case 3: case 12: case 13: case 14: case 15: case 16: case 20: case 21:
            return true;
        case 6:
            return op.p2 == 0.0f && rcKaleidoMirrors(op) <= 4;
        case 11: case 18:
            return !rcCoxeterIsHyperbolic(op);
        default:
            return false;
    }
}

FORCE_INLINE void rcStep(thread RayCastRay& r, SpaceWarpOp op) {
    switch (warpOpType(op)) {
        case 2: rcMirror(r, op); break;
        case 3: rcBoxFold(r, op); break;
        case 6: rcKaleido(r, op); break;
        case 11: case 18: rcCoxeter(r, op); break;
        case 12: rcPlaneFold(r, op); break;
        case 13: rcMengerFold(r, op); break;
        case 14: rcTiling(r, op); break;
        case 15: r.o *= op.strength; r.d *= op.strength; break;
        case 16: rcOffsetFold(r, op); break;
        case 20: r.o = rcRotate(r.o, op, op.p2); r.d = rcRotate(r.d, op, op.p2); break;
        case 21: r.o += float3(op.axisX, op.axisY, op.axisZ) * clamp(op.strength, 0.0f, 1.0f); break;
        default: break;
    }
}

FORCE_INLINE bool rcIsGroup(SpaceWarpOp first, thread int& length, thread int& iterations) {
    length = first.groupControl & kSpaceWarpGroupLengthMask;
    iterations = min((first.groupControl >> kSpaceWarpGroupIterationShift) & kSpaceWarpGroupIterationMask,
                     kMaxSpaceWarpGroupIterations);
    return length > 0 && iterations > 0;
}

// The whole stack, in the order spaceWarpStackApply walks it. False: the walk
// stopped because nothing further down can be hit before min(exit, end).
FORCE_INLINE bool rcWalkStack(thread RayCastRay& r, constant SpaceWarpOp* ops, int n,
                              thread RayCastBounds& bounds) {
    for (int i = 0; i < n; ) {
        SpaceWarpOp first = bakedWarpOp(ops, i);
        int groupLength, iterations;
        if (rcIsGroup(first, groupLength, iterations)) {
            groupLength = min(groupLength, n - i);
            bool feedback = (first.groupControl & kSpaceWarpGroupMandelboxFeedback) != 0;
            float3 og = r.o, dg = r.d;
            for (int iteration = 0; iteration < iterations; ++iteration) {
                for (int j = 0; j < groupLength; ++j) {
                    if (!rcBall(r, bounds.before[i + j])) return false;
                    rcStep(r, bakedWarpOp(ops, i + j));
                }
                // `+ original point`: the point the group began at is itself
                // affine along the ray, so the sum still is.
                if (feedback) { r.o += og; r.d += dg; }
            }
            i += groupLength;
        } else {
            if (!rcBall(r, bounds.before[i])) return false;
            rcStep(r, first);
            i += 1;
        }
    }
    return true;
}

// ── Bounding balls ──────────────────────────────────────────────────────────
// A ball that holds every point the step can send into `ball`.

FORCE_INLINE float4 rcUnbounded() { return float4(0.0f, 0.0f, 0.0f, kRayCastNoBound); }
FORCE_INLINE float4 rcAboutOrigin(float4 ball) {
    return float4(0.0f, 0.0f, 0.0f, length(float3(ball.x, ball.y, ball.z)) + ball.w);
}
FORCE_INLINE bool rcWhole(float amount) { return amount >= 0.999999f; }

FORCE_INLINE float4 rcBallBefore(SpaceWarpOp op, float4 ball) {
    if (ball.w > 1e19f) return rcUnbounded();
    float3 c = float3(ball.x, ball.y, ball.z);
    float t = clamp(op.strength, 0.0f, 1.0f);
    switch (warpOpType(op)) {
        case 2: {
            float3 a = float3(op.axisX, op.axisY, op.axisZ) * t;
            bool whole = (a.x <= 0.0f || rcWhole(a.x)) && (a.y <= 0.0f || rcWhole(a.y))
                      && (a.z <= 0.0f || rcWhole(a.z));
            return whole ? rcAboutOrigin(ball) : rcUnbounded();
        }
        case 3: {
            if (!rcWhole(t) || op.p2 > 0.5f) return rcUnbounded();
            float4 b = rcAboutOrigin(ball);
            b.w += 2.0f * length(float3(op.axisX, op.axisY, op.axisZ));
            return b;
        }
        case 6: case 13:
            return rcWhole(t) ? rcAboutOrigin(ball) : rcUnbounded();
        case 11: case 18:
            // Only the spherical groups: every mirror passes through the origin.
            return (rcWhole(t) && op.p2 >= 0.0f && op.axisY > 0.0f) ? rcAboutOrigin(ball) : rcUnbounded();
        case 12: {
            if (t <= 0.0f) return ball;
            if (!rcWhole(t)) return rcUnbounded();
            return float4(c, ball.w + 2.0f * fabs(dot(c, warpAxisNorm(op)) - op.p1));
        }
        case 15: {
            float s = op.strength;
            if (fabs(s) < 1e-6f) return rcUnbounded();
            return float4(c / s, ball.w / fabs(s));
        }
        case 16: {
            if (!rcWhole(t)) return rcUnbounded();
            return float4(-float3(op.axisX, op.axisY, op.axisZ), length(c) + ball.w);
        }
        case 20:
            return float4(rcRotate(c, op, -op.p2), ball.w);
        case 21:
            return float4(c - float3(op.axisX, op.axisY, op.axisZ) * t, ball.w);
        default:
            return rcUnbounded();
    }
}

// One ball that holds both: keep the held centre and grow the radius.
FORCE_INLINE float4 rcBallUnion(float4 held, float4 next) {
    if (held.w > 1e19f || next.w > 1e19f) return rcUnbounded();
    float reach = length(float3(next.x - held.x, next.y - held.y, next.z - held.z)) + next.w;
    return float4(held.x, held.y, held.z, max(held.w, reach));
}

// Walks the stack backwards from the primitive. A group's slot gets one ball
// that holds its ball at every pass.
FORCE_INLINE void rcMakeBounds(thread RayCastBounds& bounds, constant SpaceWarpOp* ops, int n,
                               float shapeRadius) {
    // Where each entry starts, found forwards.
    int starts[kMaxSpaceWarpOps];
    int entries = 0;
    for (int i = 0; i < n; ) {
        SpaceWarpOp first = bakedWarpOp(ops, i);
        int groupLength, iterations;
        starts[entries++] = i;
        i += rcIsGroup(first, groupLength, iterations) ? min(groupLength, n - i) : 1;
    }
    float4 ball = float4(0.0f, 0.0f, 0.0f, shapeRadius);
    bounds.shape = ball;
    for (int e = entries - 1; e >= 0; --e) {
        int i = starts[e];
        SpaceWarpOp first = bakedWarpOp(ops, i);
        int groupLength, iterations;
        if (rcIsGroup(first, groupLength, iterations)) {
            groupLength = min(groupLength, n - i);
            if ((first.groupControl & kSpaceWarpGroupMandelboxFeedback) != 0) ball = rcUnbounded();
            for (int iteration = 0; iteration < iterations; ++iteration) {
                for (int j = groupLength - 1; j >= 0; --j) {
                    ball = rcBallBefore(bakedWarpOp(ops, i + j), ball);
                    bounds.before[i + j] = iteration == 0 ? ball : rcBallUnion(bounds.before[i + j], ball);
                }
            }
        } else {
            ball = rcBallBefore(first, ball);
            bounds.before[i] = ball;
        }
    }
}

// ── The primitives ──────────────────────────────────────────────────────────
// Each returns the stretch [t0, t1] of the line o + t d inside the solid, for
// any d (it need not be a unit vector: an affine image of a ray is not).

// Keep the part of the line with dot(p, n) <= h.
FORCE_INLINE void rcClip(float3 o, float3 d, float3 n, float h, thread float& t0, thread float& t1) {
    float on = dot(o, n) - h;
    float dn = dot(d, n);
    if (dn > 1e-20f) t1 = min(t1, -on / dn);
    else if (dn < -1e-20f) t0 = max(t0, -on / dn);
    else if (on > 0.0f) t1 = -kRayCastNoBound;
}
// dot(abs(p), n) <= h for n >= 0: one plane per choice of signs.
FORCE_INLINE void rcClipAbs(float3 o, float3 d, float3 n, float h, thread float& t0, thread float& t1) {
    for (int k = 0; k < 8; ++k) {
        float3 signs = float3((k & 1) ? -1.0f : 1.0f, (k & 2) ? -1.0f : 1.0f, (k & 4) ? -1.0f : 1.0f);
        rcClip(o, d, n * signs, h, t0, t1);
    }
}
// a t² + 2 b t + c <= 0.
FORCE_INLINE bool rcQuadratic(float a, float b, float c, thread float& t0, thread float& t1) {
    if (a < 1e-30f) {
        if (c > 0.0f) return false;
        t0 = -kRayCastNoBound; t1 = kRayCastNoBound;
        return true;
    }
    float disc = b * b - a * c;
    if (disc < 0.0f) return false;
    float root = sqrt(disc);
    t0 = (-b - root) / a;
    t1 = (-b + root) / a;
    return true;
}
FORCE_INLINE bool rcSphere(float3 o, float3 d, float radius, thread float& t0, thread float& t1) {
    return rcQuadratic(dot(d, d), dot(o, d), dot(o, o) - radius * radius, t0, t1);
}

// The kinds of DE_ConstructionPrimitive_Shape with a closed form here.
FORCE_INLINE bool rcShapeSupported(int kind, float primary, float secondary) {
    switch (kind) {
        case 0: case 3: case 4: case 5: case 6: case 8: case 9: case 10: case 11: case 12: case 22: case 23:
            return true;
        case 1:
            return min(secondary, primary) <= 1e-6f;   // sharp box only, for now
        default:
            return false;
    }
}

FORCE_INLINE float rcShapeRadius(int kind, float primary, float secondary) {
    float thick = max(secondary, 0.001f);
    switch (kind) {
        case 1: return primary * 1.73205080757f;
        case 5: return primary + thick;
        case 6: return length(float2(primary, thick));
        case 8: return length(float2(primary, thick * 1.15470053838f));
        case 9: return sqrt(2.0f * thick * thick + 0.25f * primary * primary);
        case 10: return primary * 1.73205080757f;
        case 11: case 12: return primary * 1.0705f;
        default: return primary;   // sphere, octahedron, cuboctahedron, rhombic dodecahedron
    }
}

FORCE_INLINE bool rcShape(float3 o, float3 d, int kind, float primary, float secondary,
                          thread float& t0, thread float& t1) {
    t0 = -kRayCastNoBound;
    t1 = kRayCastNoBound;
    float thick = max(secondary, 0.001f);
    switch (kind) {
        case 1:
            rcClipAbs(o, d, float3(1.0f, 0.0f, 0.0f), primary, t0, t1);
            rcClipAbs(o, d, float3(0.0f, 1.0f, 0.0f), primary, t0, t1);
            rcClipAbs(o, d, float3(0.0f, 0.0f, 1.0f), primary, t0, t1);
            return t0 <= t1;
        case 3:
            rcClipAbs(o, d, float3(1.0f, 1.0f, 1.0f), primary, t0, t1);
            return t0 <= t1;
        case 5: {
            // A tube between two balls. All three are convex and overlap, so
            // the line meets their union in one stretch.
            bool any = false;
            float a0, a1;
            float3 flatO = float3(o.x, 0.0f, o.z), flatD = float3(d.x, 0.0f, d.z);
            if (rcQuadratic(dot(flatD, flatD), dot(flatO, flatD), dot(flatO, flatO) - thick * thick, a0, a1)) {
                rcClip(o, d, float3(0.0f, 1.0f, 0.0f), primary, a0, a1);
                rcClip(o, d, float3(0.0f, -1.0f, 0.0f), primary, a0, a1);
                if (a0 <= a1) { t0 = a0; t1 = a1; any = true; }
            }
            for (int k = 0; k < 2; ++k) {
                float3 centre = float3(0.0f, k == 0 ? primary : -primary, 0.0f);
                if (rcSphere(o - centre, d, thick, a0, a1)) {
                    t0 = any ? min(t0, a0) : a0;
                    t1 = any ? max(t1, a1) : a1;
                    any = true;
                }
            }
            return any;
        }
        case 6: {
            float3 flatO = float3(o.x, 0.0f, o.z), flatD = float3(d.x, 0.0f, d.z);
            if (!rcQuadratic(dot(flatD, flatD), dot(flatO, flatD), dot(flatO, flatO) - thick * thick, t0, t1))
                return false;
            rcClip(o, d, float3(0.0f, 1.0f, 0.0f), primary, t0, t1);
            rcClip(o, d, float3(0.0f, -1.0f, 0.0f), primary, t0, t1);
            return t0 <= t1;
        }
        case 8:
            rcClipAbs(o, d, float3(0.0f, 1.0f, 0.0f), primary, t0, t1);
            rcClipAbs(o, d, float3(0.86602540378f, 0.0f, 0.5f), thick, t0, t1);
            rcClipAbs(o, d, float3(0.0f, 0.0f, 1.0f), thick, t0, t1);
            return t0 <= t1;
        case 9: {
            // DE_ConstructionPyramid_Dist's own frame: base at y = 0, edge 1.
            float baseScale = 2.0f * thick;
            float h = max(primary, 0.001f) / baseScale;
            float3 po = o / baseScale + float3(0.0f, 0.5f * h, 0.0f);
            float3 pd = d / baseScale;
            rcClip(po, pd, float3(h, 0.5f, 0.0f), 0.5f * h, t0, t1);
            rcClip(po, pd, float3(-h, 0.5f, 0.0f), 0.5f * h, t0, t1);
            rcClip(po, pd, float3(0.0f, 0.5f, h), 0.5f * h, t0, t1);
            rcClip(po, pd, float3(0.0f, 0.5f, -h), 0.5f * h, t0, t1);
            rcClip(po, pd, float3(0.0f, -1.0f, 0.0f), 0.0f, t0, t1);
            return t0 <= t1;
        }
        case 10:
            rcClip(o, d, float3(1.0f, 1.0f, 1.0f), primary, t0, t1);
            rcClip(o, d, float3(1.0f, -1.0f, -1.0f), primary, t0, t1);
            rcClip(o, d, float3(-1.0f, 1.0f, -1.0f), primary, t0, t1);
            rcClip(o, d, float3(-1.0f, -1.0f, 1.0f), primary, t0, t1);
            return t0 <= t1;
        case 11: {
            float h = primary * 0.85065080835204f;
            rcClipAbs(o, d, float3(0.5773502691896258f), h, t0, t1);
            rcClipAbs(o, d, float3(0.0f, 0.3568220897730899f, 0.9341723589627157f), h, t0, t1);
            rcClipAbs(o, d, float3(0.3568220897730899f, 0.9341723589627157f, 0.0f), h, t0, t1);
            rcClipAbs(o, d, float3(0.9341723589627157f, 0.0f, 0.3568220897730899f), h, t0, t1);
            return t0 <= t1;
        }
        case 12: {
            float h = primary * 0.85065080835204f;
            const float major = 1.618033988749895f * 0.5257311121191336f;
            const float minor = 0.5257311121191336f;
            rcClipAbs(o, d, float3(major, minor, 0.0f), h, t0, t1);
            rcClipAbs(o, d, float3(minor, 0.0f, major), h, t0, t1);
            rcClipAbs(o, d, float3(0.0f, major, minor), h, t0, t1);
            return t0 <= t1;
        }
        case 22: {
            float s = primary * 0.70710678118f;
            rcClipAbs(o, d, float3(1.0f, 0.0f, 0.0f), s, t0, t1);
            rcClipAbs(o, d, float3(0.0f, 1.0f, 0.0f), s, t0, t1);
            rcClipAbs(o, d, float3(0.0f, 0.0f, 1.0f), s, t0, t1);
            rcClipAbs(o, d, float3(1.0f, 1.0f, 1.0f), 2.0f * s, t0, t1);
            return t0 <= t1;
        }
        case 23:
            rcClipAbs(o, d, float3(1.0f, 1.0f, 0.0f), primary, t0, t1);
            rcClipAbs(o, d, float3(0.0f, 1.0f, 1.0f), primary, t0, t1);
            rcClipAbs(o, d, float3(1.0f, 0.0f, 1.0f), primary, t0, t1);
            return t0 <= t1;
        default:
            return rcSphere(o, d, primary, t0, t1);
    }
}

// ── Entry point ─────────────────────────────────────────────────────────────

// Whether this stack and primitive can be cast. `selector`, `a`, `b` are the
// first three formula parameters, as DE_ConstructionPrimitive_Shape reads them.
FORCE_INLINE bool rayCastSupported(constant SpaceWarpOp* ops, int n, float selector, float a, float b) {
    int kind = clamp(int(round(selector)), 0, 24);
    if (!rcShapeSupported(kind, max(a, 0.001f), max(b, 0.0f))) return false;
    for (int i = 0; i < n; ++i) {
        if (!rcStepSupported(bakedWarpOp(ops, i))) return false;
    }
    return true;
}

// First point of the ray ro + t rd, tStart <= t <= tEnd, inside the solid
// { p : shape(rotation * stack(p)) <= 0 }. `useBounds` false walks every cell.
FORCE_INLINE RayCastHit rayCast(float3 ro, float3 rd, float tStart, float tEnd,
                                constant SpaceWarpOp* ops, int n,
                                float selector, float a, float b,
                                bool hasRotation, float3x3 rotation,
                                int maxWalks, bool useBounds = true) {
    int kind = clamp(int(round(selector)), 0, 24);
    float primary = max(a, 0.001f);
    float secondary = max(b, 0.0f);

    RayCastBounds bounds;
    if (useBounds) {
        rcMakeBounds(bounds, ops, n, rcShapeRadius(kind, primary, secondary));
    } else {
        for (int i = 0; i < kMaxSpaceWarpOps; ++i) bounds.before[i] = rcUnbounded();
        bounds.shape = rcUnbounded();
    }

    RayCastHit result;
    result.t = tEnd;
    result.hit = false;
    result.walks = 0;
    float t = tStart;
    for (int walk = 0; walk < maxWalks; ++walk) {
        if (t >= tEnd) break;
        result.walks = walk + 1;
        RayCastRay r;
        r.o = ro + t * rd;
        r.d = rd;
        r.t = 0.0f;
        r.exit = tEnd - t;
        r.end = r.exit;
        if (rcWalkStack(r, ops, n, bounds) && rcBall(r, bounds.shape)) {
            if (hasRotation) { r.o = rotation * r.o; r.d = rotation * r.d; }
            float t0, t1;
            if (rcShape(r.o, r.d, kind, primary, secondary, t0, t1)
                && t1 >= r.t && t0 <= min(r.exit, r.end)) {
                result.t = t + max(t0, r.t);
                result.hit = true;
                return result;
            }
        }
        t += max(min(r.exit, r.end), 0.0f) + kRayCastCreaseStep * max(1.0f, t);
    }
    return result;
}

#endif /* RayCast_h */
