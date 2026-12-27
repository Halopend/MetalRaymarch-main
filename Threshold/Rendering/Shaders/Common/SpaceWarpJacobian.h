// ── Derivative of the transform stack ───────────────────────────────────────
// A formula's orbit Jacobian describes its field at the point the stack
// produced. The scene's field is d(x) = raw(T(x)) / S(x), so on the surface,
// where raw = 0, its gradient is (dT/dx)ᵀ · ∇raw and the total Jacobian is
// J_formula · dT/dx. This walks the stack once per hit to build dT/dx, and
// GetNormal then needs no distance probes. Derivations: Context/TRANSFORM_JACOBIAN.md.
//
// Not every step has a derivative here. Bend, Compression Shells, Vortex, Julia
// Step, Pinch & Bulge, Mandelbulb Step, Ring Wrap and 4D Rotate return false,
// and the hit keeps its probes.

FORCE_INLINE float3x3 warpDiagonal(float3 d) {
    return float3x3(float3(d.x, 0.0f, 0.0f), float3(0.0f, d.y, 0.0f), float3(0.0f, 0.0f, d.z));
}
// a · bᵀ
FORCE_INLINE float3x3 warpOuter(float3 a, float3 b) {
    return float3x3(a * b.x, a * b.y, a * b.z);
}
FORCE_INLINE float3x3 warpRotationMatrix(float3 axis, float c, float s) {
    float3x3 cross = float3x3(float3(0.0f, axis.z, -axis.y), float3(-axis.z, 0.0f, axis.x), float3(axis.y, -axis.x, 0.0f));
    return warpDiagonal(float3(c)) + s * cross + (1.0f - c) * warpOuter(axis, axis);
}
// (1 − t)·I + t·M, the derivative of mix(p, f(p), t).
FORCE_INLINE float3x3 warpBlendDerivative(float3x3 m, float t) {
    return warpDiagonal(float3(1.0f - t)) + t * m;
}
FORCE_INLINE float3 warpSideSign(bool3 positive) {
    return select(float3(-1.0f), float3(1.0f), positive);
}

FORCE_INLINE float3x3 warpKaleidoDerivative(float3 p, SpaceWarpOp op) {
    float seg = op.p1;
    float3 n = float3(op.axisX, op.axisY, op.axisZ);
    bool tilted = n.y < 0.999999f;
    float3 q = tilted ? warpAlignAxisToY(p, n, false) : p;
    // Each wedge is one turn (slope +1) or one reflection (slope −1) of the
    // plane. Both the mirror and the angle form of warpKaleido are this map.
    float start = warpAzimuth(q.xz);
    float ang = start - op.p2;
    ang -= 2.0f * M_PI_F * round(ang / (2.0f * M_PI_F));
    float phase = fmod(fabs(ang) + seg, 4.0f * seg);
    float end = seg - fabs(phase - 2.0f * seg) + op.p2;
    bool turns = (ang >= 0.0f) == (phase < 2.0f * seg);
    float c; float s = sincos(turns ? end - start : end + start, c);
    float3x3 m;
    for (int i = 0; i < 3; ++i) {
        float3 v = float3(i == 0, i == 1, i == 2);
        if (tilted) v = warpAlignAxisToY(v, n, false);
        v = turns ? float3(c * v.x - s * v.z, v.y, s * v.x + c * v.z)
                  : float3(c * v.x + s * v.z, v.y, s * v.x - c * v.z);
        if (tilted) v = warpAlignAxisToY(v, n, true);
        m[i] = v;
    }
    return m;
}

// warpCoxeterFold with the derivative carried through every mirror it uses.
// Keep the mirrors, their order and the pass budgets the same as there.
FORCE_INLINE float3x3 warpCoxeterDerivative(float3 p, SpaceWarpOp op) {
    const bool rank4 = op.p2 < 0.0f;
    const bool spherical = !rank4 && op.axisY > 0.0f;
    const bool sphereMirror = rank4 ? op.axisY > 0.0f : op.axisY < 0.0f;
    float c; float s = sincos(op.axisZ, c);
    float3x3 toLocal = float3x3(float3(c, 0.0f, s), float3(0.0f, 1.0f, 0.0f), float3(-s, 0.0f, c));
    float3 n1 = rank4 ? float3(op.p1, sqrt(max(1.0f - op.p1 * op.p1, 0.0f)), 0.0f) : float3(op.p1, op.p2, 0.0f);
    float3 n2 = rank4 ? float3(0.0f, op.p2, sqrt(max(1.0f - op.p2 * op.p2, 0.0f))) : float3(0.0f, op.axisX, op.axisY);
    // The last mirror: a plane facing `last` at height axisX, or a sphere centred there.
    float3 last = rank4 ? float3(0.0f, 0.0f, 1.0f) : float3(0.0f, 1.0f, 0.0f);
    int passes = spherical ? coxeterSphericalPasses(-op.p1, -op.axisX * op.p2) : (sphereMirror && !rank4 ? 48 : 64);
    float3 q = toLocal * p;
    float3x3 m = toLocal;
    for (int i = 0; i < passes; ++i) {
        bool folded = false;
        for (int k = 0; k < 3; ++k) {
            if (k == 2 && !(rank4 || spherical)) break;
            float3 n = k == 0 ? float3(1.0f, 0.0f, 0.0f) : (k == 1 ? n1 : n2);
            float side = dot(q, n);
            if (side < 0.0f) {
                q -= 2.0f * side * n;
                m = m - 2.0f * warpOuter(n, n * m);
                folded = true;
            }
        }
        if (sphereMirror) {
            float3 centre = last * op.axisX;
            float3 rel = q - centre;
            float dist2 = max(dot(rel, rel), 1e-12f);
            if (dist2 < op.axisY * op.axisY) {
                float k = op.axisY * op.axisY / dist2;
                q = centre + rel * k;
                m = k * (m - (2.0f / dist2) * warpOuter(rel, rel * m));
                folded = true;
            }
        } else if (!spherical && dot(q, last) > op.axisX) {
            q -= 2.0f * (dot(q, last) - op.axisX) * last;
            m = m - 2.0f * warpOuter(last, last * m);
            folded = true;
        }
        if (!folded) break;
    }
    return transpose(toLocal) * m;
}

FORCE_INLINE bool warpMobiusDerivative(float3 p, SpaceWarpOp op, SpaceWarpOp tail, thread float3x3& m) {
    const int wide = op.groupControl & (kSpaceWarpWideHead | kSpaceWarpWideTail);
    if (wide == 0) {
        float k = clamp(op.strength, -0.95f, 0.95f);
        float s = op.p2;
        if (k == 0.0f && s == 0.0f) return true;
        float3 n = normalize(float3(op.axisX, op.axisY, op.axisZ));
        float3x3 turn = warpRotationMatrix(n, 1.0f - 2.0f * s * s, 2.0f * s * sqrt(max(1.0f - s * s, 0.0f)));
        float3 y = turn * (p / op.p1);
        float3 pole = n + k * y;
        float pole2 = max(dot(pole, pole), 1e-12f);
        float keep = 1.0f - k * k;
        float3 moved = (n * (k * (1.0f + 2.0f * k * dot(n, y) + dot(y, y))) + y * keep) / pole2;
        // Quotient rule on warpMobius's numerator and |n + k·y|².
        float3x3 slide = (1.0f / pole2) * (warpDiagonal(float3(keep)) + warpOuter(n, 2.0f * k * (k * n + y))
                                           - warpOuter(moved, 2.0f * k * pole));
        m = slide * turn;
        return true;
    }
    if (wide != kSpaceWarpWideHead || (tail.groupControl & kSpaceWarpWideTail) == 0) return true;
    float3 x = p - float3(op.axisX, op.axisY, op.axisZ);
    float g = op.strength;
    float3 slope = float3(0.0f);   // ∇g
    if ((op.groupControl & kSpaceWarpMobiusInvert) != 0) {
        float radius2 = fabs(op.strength);
        float r2 = dot(x, x);
        bool limited = false;
        if ((op.groupControl & kSpaceWarpMobiusLimit) != 0) {
            float free = radius2 / max(r2, 1e-6f);
            g = clamp(free, 0.05f, 20.0f);
            limited = g != free || r2 < 1e-6f;
        } else {
            if (r2 < max(1e-8f * radius2, 1e-12f)) return false;   // sent far away
            g = radius2 / r2;
        }
        g = copysign(g, op.strength);
        if (!limited) slope = (-2.0f * g / r2) * x;
    }
    float3 q = float3(tail.strength, tail.p1, tail.p2);
    float w = op.p2;
    float3x3 inner = warpDiagonal(float3(g)) + warpOuter(x, slope);
    for (int i = 0; i < 3; ++i) {
        float3 v = inner[i];
        m[i] = (dot(q, q) + w * w) * v + 2.0f * cross(q, w * v + cross(q, v));
    }
    return true;
}

// The derivative of one step at `p`. False when it has none here.
FORCE_INLINE bool warpOpDerivative(float3 p, SpaceWarpOp op, SpaceWarpOp tail, thread float3x3& m) {
    m = float3x3(1.0f);
    const float t = clamp(op.strength, 0.0f, 1.0f);
    const float3 axis = float3(op.axisX, op.axisY, op.axisZ);
    const int kind = warpOpType(op);
    switch (kind) {
        case 0: {
            if (!WARP_HAS(0) || op.strength <= 0.0f) return true;
            float rate = op.p2 < 0.0f ? -1.5f * op.strength : 1.5f * op.strength;
            float c; float s = sincos(rate * dot(p, axis), c);
            m = warpRotationMatrix(axis, c, s);
            // The turn grows along the axis, which shears the point around it.
            m += warpOuter(rate * cross(axis, m * p), axis);
            return true;
        }
        case 2:
            if (WARP_HAS(2)) m = warpDiagonal(mix(float3(1.0f), warpSideSign(p >= 0.0f), t * axis));
            return true;
        case 3: {
            if (!WARP_HAS(3)) return true;
            bool3 rising;
            if (op.p2 > 0.5f) {
                float3 period = 4.0f * axis, u = p + axis;
                rising = (u - period * floor(u / period)) < 2.0f * axis;
            } else {
                rising = abs(p) < axis;
            }
            m = warpDiagonal(mix(float3(1.0f), warpSideSign(rising), t));
            return true;
        }
        case 4: case 5: case 8: {   // see transformRadialWarpOp
            if (!(WARP_HAS(4) || WARP_HAS(5) || WARP_HAS(8))) return true;
            float3 rel = kind == 5 ? p - axis : (kind == 8 ? p - axis * dot(p, axis) : p);
            float r2 = dot(rel, rel);
            float factor = 1.0f;
            bool varies;   // where the factor is K/r², not one of its limits
            if (kind == 5) {
                factor = clamp(op.p1 / max(r2, 1e-6f), 0.05f, 20.0f);
                varies = factor > 0.05f && factor < 20.0f;
            } else {
                float inner = max(op.p1, 1e-6f);
                if (r2 < op.p2) factor = op.p2 / max(r2, inner);
                varies = r2 > inner && r2 < op.p2;
            }
            float blend = mix(1.0f, factor, t);
            m = warpDiagonal(float3(blend));
            if (kind == 8) m += (1.0f - blend) * warpOuter(axis, axis);
            if (varies) m += warpOuter(rel, (-2.0f * t * factor / r2) * rel);
            return true;
        }
        case 6:
            if (WARP_HAS(6)) m = warpBlendDerivative(warpKaleidoDerivative(p, op), t);
            return true;
        case 7:
            if (WARP_HAS(7) && op.strength > 0.0f)
                m += (op.strength * op.p1 * cos(dot(p, axis) * op.p1 + op.p2)) * warpOuter(axis, axis);
            return true;
        case 9: {
            float r = length(p);
            if (!WARP_HAS(9) || r < 1e-5f) return true;
            float shifted = r - op.p2;
            float offset = shifted - op.p1 * round(shifted / op.p1);
            float ratio = fabs(offset) / r;
            m = warpDiagonal(float3(mix(1.0f, ratio, t)))
                + warpOuter(p, (t * ((offset < 0.0f ? -1.0f : 1.0f) - ratio) / (r * r)) * p);
            return true;
        }
        case 10: case 23: {   // one scale (and one turn) per octave
            float r = length(p);
            if (!(WARP_HAS(10) || WARP_HAS(23)) || r < kRepeatMinRadius) return true;
            float3 turnAxis;
            float edge = kind == 10 ? op.axisX : warpSpiralAxis(op, turnAxis);   // log of the initial radius
            float octave = floor((log(r) - edge) / op.p1 - op.p2) + op.p2;
            float scale = exp(-octave * op.p1);
            if (kind == 10) {
                m = warpDiagonal(float3(mix(1.0f, scale, t)));
            } else {
                float c; float s = sincos(octave * (op.strength * (M_PI_F / 180.0f)), c);
                m = scale * warpRotationMatrix(turnAxis, c, s);
            }
            return true;
        }
        case 11: case 18:
            if ((WARP_HAS(11) || WARP_HAS(18)) && t > 0.0f) m = warpBlendDerivative(warpCoxeterDerivative(p, op), t);
            return true;
        case 12:
            if (WARP_HAS(12) && dot(p, axis) < op.p1) m -= (2.0f * t) * warpOuter(axis, axis);
            return true;
        case 13: {
            if (!WARP_HAS(13)) return true;
            // The sort permutes rows; each row carries its axis's sign.
            float3 a = abs(p), side = warpSideSign(p >= 0.0f);
            float3x3 rows = warpDiagonal(side);
            if (a.x < a.y) { a = a.yxz; rows = float3x3(rows[1], rows[0], rows[2]); }
            if (a.x < a.z) { a = a.zyx; rows = float3x3(rows[2], rows[1], rows[0]); }
            if (a.y < a.z) { a = a.xzy; rows = float3x3(rows[0], rows[2], rows[1]); }
            m = warpBlendDerivative(transpose(rows), t);
            return true;
        }
        case 14: {
            if (!WARP_HAS(14) || op.p2 <= 0.5f) return true;
            float3 s = max(axis, 0.0f);
            float3 cell = round(p / max(s, 1e-6f));
            bool3 flipped = (fmod(fabs(cell), 2.0f) > 0.5f) && (s > 0.0f);
            m = warpDiagonal(mix(float3(1.0f), warpSideSign(!flipped), t));
            return true;
        }
        case 15: if (WARP_HAS(15)) m = warpDiagonal(float3(op.strength)); return true;
        case 16:
            if (WARP_HAS(16)) m = warpDiagonal(mix(float3(1.0f), warpSideSign(p + axis >= 0.0f), t));
            return true;
        case 17: {   // without its + p₀, which spaceWarpStackJacobian adds
            if (!WARP_HAS(17)) return true;
            float3 folded = fma(clamp(p, -op.p1, op.p1), float3(2.0f), -p);
            float r2 = dot(folded, folded);
            float factor = op.strength * mandelboxStepSphereScale(folded, op);
            m = warpDiagonal(float3(factor));
            if (r2 > max(op.p2, 1e-6f) && r2 < op.axisX) m += warpOuter(folded, (-2.0f * factor / r2) * folded);
            m = m * warpDiagonal(warpSideSign(abs(p) < op.p1));
            return true;
        }
        case 20: if (WARP_HAS(20)) m = warpRotationMatrix(axis, op.p1, op.p2); return true;
        case 26: {
            if (!WARP_HAS(26)) return true;
            float layer = floor(p.y / op.p1 + 0.5f);
            float c; float s = sincos(-layer * (op.strength * (M_PI_F / 180.0f)), c);
            m = float3x3(float3(c, 0.0f, -s), float3(0.0f, 1.0f, 0.0f), float3(s, 0.0f, c));
            return true;
        }
        case 30: return WARP_HAS(30) ? warpMobiusDerivative(p, op, tail, m) : true;
        case 1: case 19: case 22: case 24: case 25: case 27: case 28: case 29:
            return false;
        default:   // Move, and the unknown kinds applyWarpOp leaves alone
            return true;
    }
}

// dT/dx of the whole stack at `p`, up to a positive factor: GetNormal reads
// only the direction, and dividing by the largest entry keeps the product with
// the formula's Jacobian in range. One noinline copy: it runs once per hit, and
// the entries are the same walk as spaceWarpStackApplyEntry.
__attribute__((noinline))
bool spaceWarpStackJacobian(float3 p, constant SpaceWarpOp* ops, int count, thread float3x3& result) {
    const float3 stackOrigin = p;
    float3x3 j = float3x3(1.0f), m;
    const int n = min(count, kMaxSpaceWarpOps);
    for (int i = 0; i < n; ) {
        SpaceWarpOp first = bakedWarpOp(ops, i);
        int groupLength = first.groupControl & kSpaceWarpGroupLengthMask;
        int iterations = min((first.groupControl >> kSpaceWarpGroupIterationShift) & kSpaceWarpGroupIterationMask,
                             kMaxSpaceWarpGroupIterations);
        const bool grouped = WARP_HAS_GROUPS && groupLength > 0 && iterations > 0;
        const bool feedback = grouped && (first.groupControl & kSpaceWarpGroupMandelboxFeedback) != 0;
        groupLength = grouped ? min(groupLength, n - i) : 1;
        // A recurrence step adds the point it started from: the group's input,
        // or the stack's for a lone step.
        const float3 origin = grouped ? p : stackOrigin;
        const float3x3 originJacobian = grouped ? j : float3x3(1.0f);
        const int end = grouped ? i + groupLength : n;
        for (int iteration = 0; iteration < (grouped ? iterations : 1); ++iteration) {
            for (int k = i; k < i + groupLength; ++k) {
                SpaceWarpOp op = bakedWarpOp(ops, k);
                SpaceWarpOp tail = warpOpTail(ops, k, end, op);
                if (!warpOpDerivative(p, op, tail, m)) return false;
                j = m * j;
                if (WARP_HAS(17) && warpOpType(op) == 17) j += originJacobian;
                p = applyWarpOp(p, origin, op, tail);
            }
            if (feedback) {
                p += origin;
                j += originJacobian;
            }
        }
        i += grouped ? groupLength : warpOpSlots(first);
    }
    float3 largest = max(max(abs(j[0]), abs(j[1])), abs(j[2]));
    float size = max(max(largest.x, largest.y), largest.z);
    if (!(size > 1e-30f && size < 1e30f)) return false;
    result = (1.0f / size) * j;
    return true;
}

// Turns a formula's Jacobian at the warped point into the scene's at `pos`.
// False when the stack has a step without a derivative.
FORCE_INLINE bool composeSpaceWarpJacobian(float3 pos, FractalParams params, thread float3x3& jacobian) {
    if (!FC_HAS_SPACEWARP_ON) return true;
#ifdef THRESHOLD_CUSTOM_SPACE_WARP
    return params.spaceWarpStrength <= 0.0f;
#else
    if (params.spaceWarpCount <= 0) return true;
    float3x3 stack;
    if (!spaceWarpStackJacobian(pos, params.spaceWarpOps, params.spaceWarpCount, stack)) return false;
    // Many iterations take the formula's entries past what GetNormal can square.
    float3 largest = max(max(abs(jacobian[0]), abs(jacobian[1])), abs(jacobian[2]));
    float size = max(max(largest.x, largest.y), largest.z);
    if (!(size > 1e-30f && size < 1e30f)) return false;
    jacobian = ((1.0f / size) * jacobian) * stack;
    return true;
#endif
}
