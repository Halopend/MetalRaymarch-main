// The engine's own Metal. Generated: run WebExport/tools/copy_engine_metal.py after the engine changes.

export const SHARED = String.raw`static float solidEdge(float3 p, float radius, float shape) {
    const float3 q = abs(p);
    if (shape <= 1.0f) { const float3 c = q - radius; return mix(length(p) - radius, length(max(c, 0.0f)) + min(max(c.x, max(c.y, c.z)), 0.0f), saturate(shape)); }
    const float third = 0.57735027f;
    if (shape < 2.5f) return third * (max(max(p.x + p.y + p.z, p.x - p.y - p.z), max(p.y - p.x - p.z, p.z - p.x - p.y)) - radius);
    if (shape < 4.5f) return third * (q.x + q.y + q.z - radius);
    const float3 s = q.yzx, l = q.zxy;
    const float3 faces = shape < 5.5f ? 0.35682209f * s + 0.93417236f * l : 0.52573111f * (1.61803399f * q + s);
    const float most = max(faces.x, max(faces.y, faces.z)); return (shape < 5.5f ? max(most, third * (q.x + q.y + q.z)) : most) - 0.85065081f * radius;
}
static float3 placed(float4 p, constant float* w) { return float3(dot(float4(w[0], w[1], w[2], w[3]), p), dot(float4(w[4], w[5], w[6], w[7]), p), dot(float4(w[8], w[9], w[10], w[11]), p)); }
static float cleared(float d, float3 v, constant Frame& f) {
    const float fade = f.clearing.z, inside = -solidEdge(v, f.clearing.x, f.clearing.y);
    const float soft = max(fade - abs(d - inside), 0.0f);
    return mix(d, max(d, inside) + soft * soft / (4.0f * fade), f.clearing.w);
}
#define FORMULA(name, words, cut) \
    constant float* w = words; const float3 q = placed(float4(p, 1), w); \
    float e = length(q) - w[13]; if (e < 0.05f * w[13]) { float inner = name(q, w + 15); e = cut ? max(e, inner) : inner; } e *= w[12]; \
    if (clearing && distance_squared(p, f.viewer.xyz) < f.reach) e = cleared(e, w[12] * placed(float4(p - f.viewer.xyz, 0), w), f); \
    e *= w[14];`;

export const TRANSFORMS = String.raw`struct Warp { float3 p; float s, c, free, cut; };
static float stepFor(float d, Warp m) { const float plain = d / m.s; return plain <= m.free ? plain : max(m.free, d / (m.s + m.c * d)); }
static void tearAt(thread Warp& m, float gap) { m.cut = min(m.cut, stepFor(max(gap, 0.0f), m)); }
// The first tear of a chain, looked across: where the chain stood, the point of the nearest edge as the
// other side maps it, how far that edge is, and how far anything beyond the next piece must be.
struct Across { Warp at, next; float gap, far; };
static float acrossStep(float beyond, Across x) { return stepFor(max(x.gap, min(beyond - x.gap, x.far)), x.at); }   // (look_across)
#define WARPED(words, maps, ...) \
    constant float* w = words; Warp m = { placed(float4(p, 1), w), 1.0f, 0.0f, 1e9f, 1e9f }; \
    float e = length(m.p) - w[13]; \
    if (e < 0.05f * w[13]) { const float3 from = m.p; (void)from; maps e = max(e, stepFor(__VA_ARGS__, m)); tear = min(tear, m.cut * w[12]); } \
    e *= w[12]; if (clearing && distance_squared(p, f.viewer.xyz) < f.reach) e = cleared(e, w[12] * placed(float4(p - f.viewer.xyz, 0), w), f); \
    e *= w[14];
// The same for a chain that tears: 'rest' are the maps after the tear. The other side is only looked
// at when the step would cross.
#define TORN(words, maps, rest, ...) \
    constant float* w = words; Warp m = { placed(float4(p, 1), w), 1.0f, 0.0f, 1e9f, 1e9f }; \
    float e = length(m.p) - w[13]; \
    if (e < 0.05f * w[13]) { \
        const float3 from = m.p; (void)from; Across x; x.gap = 1e9f; maps rest \
        const float own = stepFor(__VA_ARGS__, m); e = max(e, own); \
        if (x.gap < 1e9f && min(own, m.cut) > stepFor(x.gap, x.at)) { \
            const float later = m.cut; const int hit = level; m = x.next; rest \
            m.cut = min(later, acrossStep(min(stepFor(__VA_ARGS__, m), m.cut), x)); level = hit; \
        } \
        tear = min(tear, m.cut * w[12]); \
    } \
    e *= w[12]; if (clearing && distance_squared(p, f.viewer.xyz) < f.reach) e = cleared(e, w[12] * placed(float4(p - f.viewer.xyz, 0), w), f); \
    e *= w[14];

// Multiplies by 'k' what lies 'rel' from a centre: its factor now, whether the factor still grows
// inwards, and how far away it starts to differ from a constant. (fold_bend, free_reach)
static void radial(thread Warp& m, float3 centre, float3 rel, float r, float k, bool grows, float away) {
    m.p = centre + rel * k;
    if (grows) { m.c += m.s / max(r, 1e-6f); m.free = away > 0 ? min(m.free, away / m.s) : 0.0f; }
    m.s *= max(k, 1e-6f);
}
// What moves only inside a ball and stretches by at most 'most'. Seen from outside, 'gap' before it, nothing does. (falloff_carried)
static void falloff(thread Warp& m, float gap, float size, float most) {
    if (most <= 1.0f) return;
    if (gap > 0.25f * size) radial(m, float3(0), m.p, most * gap / (most - 1.0f), 1.0f, true, gap); else m.s *= most;
}
// Words: centre, radius squared, amount, the most it stretches.
static Warp mapInversion(Warp m, constant float* v) {
    const float3 centre = float3(v[0], v[1], v[2]), rel = m.p - centre; const float r2 = max(length_squared(rel), 1e-6f), r = sqrt(r2);
    const float k = clamp(v[3] / r2, 1.0f / v[5], v[5]);
    radial(m, centre, rel, r, mix(1.0f, k, v[4]), k < v[5] && v[4] > 0, r - sqrt(v[3] * v[5])); return m;
}
// Words: inner and outer radius squared, amount.
static Warp mapSphereFold(Warp m, constant float* v) {
    const float r2 = length_squared(m.p), r = sqrt(r2), k = r2 < v[1] ? v[1] / max(r2, v[0]) : 1.0f;
    radial(m, float3(0), m.p, r, mix(1.0f, k, v[2]), r2 > v[0] && v[2] > 0, r - sqrt(v[1])); return m;
}
// Words: the same, axis. (across_dist_le)
static Warp mapTube(Warp m, constant float* v) {
    const float3 n = float3(v[3], v[4], v[5]), along = dot(m.p, n) * n; m.p -= along; m = mapSphereFold(m, v); m.p += along; return m;
}
// Words: the ball's radius, amount. (projection_isRadial)
static Warp mapProjection(Warp m, constant float* v) {
    const float r = length(m.p); radial(m, float3(0), m.p, r, mix(1.0f, v[0] / max(r, 1e-5f), v[1]), v[1] > 0, 0.0f); return m;
}
// Words: limit on each axis, amount.
template<bool REPEATS> static Warp mapBox(Warp m, constant float* v) {
    const float3 l = float3(v[0], v[1], v[2]);
    float3 q; if (REPEATS) { const float3 u = m.p + l; q = l - abs(u - 4.0f * l * floor(u / (4.0f * l)) - 2.0f * l); } else q = 2.0f * clamp(m.p, -l, l) - m.p;
    m.p = mix(m.p, q, v[3]); return m;
}
static Warp mapMenger(Warp m, constant float* v) {
    float3 a = abs(m.p); a.xy = float2(max(a.x, a.y), min(a.x, a.y)); a.xz = float2(max(a.x, a.z), min(a.x, a.z)); a.yz = float2(max(a.y, a.z), min(a.y, a.z));
    m.p = mix(m.p, a, v[0]); return m;
}
static Warp mapOffset(Warp m, constant float* v) { m.p = mix(m.p, abs(m.p + float3(v[0], v[1], v[2])), v[3]); return m; }
static float3 toUpright(float3 p, float3 n, bool back) { float3 v = float3(-n.z, 0, n.x); if (back) v = -v; const float3 w = cross(v, p); return p + w + cross(v, w) / (1.0f + n.y); }
// Words: half a wedge, turn, axis, amount.
static Warp mapKaleido(Warp m, constant float* v) {
    const float wedge = v[0]; const float3 n = float3(v[2], v[3], v[4]); const bool tilted = n.y < 0.999999f;
    const float3 q = tilted ? toUpright(m.p, n, false) : m.p;
    const float r = length(q.xz); float a = r > 0 ? atan2(q.z, q.x) - v[1] : 0.0f; a -= 2.0f * M_PI_F * round(a / (2.0f * M_PI_F));
    a = wedge - abs(fmod(abs(a) + wedge, 4.0f * wedge) - 2.0f * wedge) + v[1];
    float ca; const float sa = sincos(a, ca); float3 g = float3(ca * r, q.y, sa * r); if (tilted) g = toUpright(g, n, true);
    m.p = mix(m.p, g, v[5]); return m;
}
// Words: spacing, amount.
static Warp mapShells(Warp m, constant float* v) {
    const float r = length(m.p); if (r > 1e-5f) m.p *= mix(1.0f, abs(r - v[0] * round(r / v[0])) / r, v[1]); return m;
}
// Which ring the point is in, and the tear at its nearer edge. (same_ring)
static float ring(thread Warp& m, float r, float size, float phase) {
    const float k = floor(log(r) / size - phase) + phase, inner = exp(k * size); tearAt(m, min(r - inner, inner * exp(size) - r)); return k;
}
// The same, recorded to be looked across. 'k' is this ring, and the answer is the next one's.
static float ringAcross(thread Warp& m, float r, float size, float phase, thread Across& x, thread float& k) {
    k = floor(log(r) / size - phase) + phase; const float inner = exp(k * size), outer = inner * exp(size), in = r - inner, out = outer - r; const bool inward = in < out;
    x.at = m; x.gap = max(min(in, out), 0.0f); const float across = inward ? inner * (1.0f - exp(-size)) : outer * (exp(size) - 1.0f);
    x.far = min(max(in, out), x.gap + across); x.next = m; x.next.p = m.p * ((inward ? inner : outer) / r);
    x.next.s = 1.0f; x.next.c = 0.0f; x.next.free = 1e9f; x.next.cut = 1e9f; return inward ? k - 1.0f : k + 1.0f;
}
// Words: log of the ratio, phase, amount.
static Warp mapScaleRepeat(Warp m, constant float* v, thread Across& x) {
    const float r = length(m.p); if (r < 1e-10f || v[2] <= 0) return m;
    float o; const float n = ringAcross(m, r, v[0], v[1], x, o), k = mix(1.0f, exp(-o * v[0]), v[2]), k2 = mix(1.0f, exp(-n * v[0]), v[2]);
    x.next.p *= k2; x.next.s = max(k2, 1e-6f); m.p *= k; m.s *= max(k, 1e-6f); return m;
}
static Warp mapScaleRepeat(Warp m, constant float* v) {
    const float r = length(m.p); if (r < 1e-10f || v[2] <= 0) return m;
    const float k = mix(1.0f, exp(-ring(m, r, v[0], v[1]) * v[0]), v[2]); m.p *= k; m.s *= max(k, 1e-6f); return m;
}
static float3 turned(float3 p, float3 n, float a) { float c; const float s = sincos(a, c); return p * c + cross(n, p) * s + n * dot(n, p) * (1.0f - c); }
// Words: axis, turn for each unit along it.
static Warp mapTwist(Warp m, constant float* v) {
    const float3 n = float3(v[0], v[1], v[2]); const float a = dot(m.p, n), x = abs(v[3]) * length(m.p - a * n);
    m.p = turned(m.p, n, v[3] * a); m.s *= 0.5f * (x + sqrt(x * x + 4.0f)); return m;
}
// Words: axis, turn for each unit away from it.
static Warp mapBend(Warp m, constant float* v) {
    if (v[3] <= 0) return m;
    const float3 n = float3(v[0], v[1], v[2]); const float a = dot(m.p, n); const float3 q = m.p - a * n;
    const float r = length(q), x = 1.0f + v[3] * abs(a); float c; const float s = sincos(v[3] * r, c);
    m.p = q * (1.0f + (r > 1e-6f ? a * s / r : 0.0f)) + n * (a * c); m.s *= sqrt(1.0f + x * x); return m;
}
// Words: axis, height, frequency, phase.
static Warp mapRipple(Warp m, constant float* v) {
    const float3 n = float3(v[0], v[1], v[2]); m.p += n * (v[3] * sin(dot(m.p, n) * v[4] + v[5])); m.s *= 1.0f + abs(v[3] * v[4]); return m;
}
// Words: axis, turn in the middle, radius.
static Warp mapVortex(Warp m, constant float* v) {
    const float3 n = float3(v[0], v[1], v[2]); const float r = length(m.p), slope = 1.5f * abs(v[3]) / v[4];
    if (r >= v[4]) { falloff(m, r - v[4], v[4], 1.0f + slope * v[4]); return m; }
    m.s *= 1.0f + slope * length(cross(m.p, n)); m.p = turned(m.p, n, v[3] * (1.0f - smoothstep(0.0f, 1.0f, r / v[4]))); return m;
}
// Words: centre, radius, amount.
static Warp mapPinch(Warp m, constant float* v) {
    const float3 q = m.p - float3(v[0], v[1], v[2]); const float r = length(q), t = max(1.0f - r / v[3], 0.0f);
    falloff(m, r - v[3], v[3], 1.0f + abs(v[4])); m.p -= q * (v[4] * t * t); return m;
}
// Words: radius, width of a shell for its size, its flat part, amount.
static Warp mapCompression(Warp m, constant float* v) {
    const float r = max(length(m.p), 1e-5f); const float4 at = v[0] * float4(0.29289321881f, 0.38196601125f, 0.61803398875f, 1.0f), wide = v[1] * at;
    falloff(m, r - v[0] * (1.0f + v[1]), v[0], 1.0f + v[3]);
    const float moved = v[3] * dot(float4(1, -1, 1, -1), wide * (1.0f - smoothstep(float4(v[2]), float4(1.0f), abs(r - at) / wide))) * (1.0f - v[2]) / 1.5f;
    m.p *= max(r + moved, 1e-5f) / r; return m;
}
// Words: rise of a layer, how far off the axis it is, turn of a layer.
static Warp mapHelix(Warp m, constant float* v) {
    const float layer = round(m.p.y / v[0]); m.p.y -= layer * v[0]; tearAt(m, 0.5f * v[0] - abs(m.p.y));
    m.p = turned(m.p, float3(0, 1, 0), -layer * v[2]); m.p.x -= v[1]; return m;
}
// Words: axis, radius, half a cell's angle, the least a chord of one is for its arc.
static Warp mapRing(Warp m, constant float* v) {
    const float3 n = float3(v[0], v[1], v[2]); const bool tilted = n.y < 0.999999f; const float3 q = tilted ? toUpright(m.p, n, false) : m.p;
    const float r = max(length(q.xz), 1e-6f); float a = any(q.xz != 0.0f) ? atan2(q.z, q.x) : 0.0f; a -= 2.0f * v[4] * round(a / (2.0f * v[4]));
    tearAt(m, r * sin(clamp(v[4] - abs(a), 0.0f, 0.5f * M_PI_F)));
    // Closer to the axis than this the law would stop every ray. Only a shape that reaches the axis can be there.
    const float near = v[3] / v[5], at = max(r, 0.125f * near); radial(m, float3(0), m.p, at, max(near / at, 1.0f), true, r - near);
    m.p = float3(r - v[3], q.y, v[3] * a); if (tilted) m.p = toUpright(m.p, n, true); return m;
}
// Words: what is added, passes.
static Warp mapSquares(Warp m, constant float* v) {
    float2 z = m.p.xy; Warp flat = m;
    for (int i = 0; i < int(v[2]); ++i) {
        const float r = length(z), k = max(2.0f * r, 0.5f); tearAt(flat, abs(4.0f - r)); if (r > 4.0f) break;
        flat.c += flat.s / k; flat.s *= k; flat.free = 0.0f; z = float2(z.x * z.x - z.y * z.y, 2.0f * z.x * z.y) + float2(v[0], v[1]);
    }
    flat.p = float3(z, m.p.z); flat.s = max(flat.s, m.s); return flat;
}
// Words: power, where it stops. Adds 'add', which moves with the point when 'starts'.
static Warp bulb(Warp m, float n, float limit, float3 add, bool starts) {
    const float r = length(m.p), k = max(r, 0.5f); tearAt(m, abs(limit - r)); if (r > limit) return m;
    const float up = n * asin(clamp(m.p.z / max(r, 1e-12f), -1.0f, 1.0f)), about = any(m.p.xy != 0.0f) ? n * atan2(m.p.y, m.p.x) : 0.0f;
    float cu, ca; const float su = sincos(up, cu), sa = sincos(about, ca), grown = pow(k, n - 1.0f);
    m.p = pow(r, n) * float3(cu * ca, cu * sa, su) + add;
    m.c += m.s * n / k; m.free = 0.0f; m.s = m.s * n * grown + (starts ? 1.0f : 0.0f); return m;   // (feedback_bend)
}
static Warp mapBulbStep(Warp m, constant float* v, float3 from) { return bulb(m, v[0], v[1], from, true); }
// Words: what is added, power, where it stops.
static Warp mapBulb(Warp m, constant float* v) { return bulb(m, v[3], v[4], float3(v[0], v[1], v[2]), false); }
// Words: log of the ratio, phase, axis, turn for each ring.
static Warp mapSpiral(Warp m, constant float* v, thread Across& x) {
    const float r = length(m.p); if (r < 1e-10f) return m;
    const float3 axis = float3(v[2], v[3], v[4]); float o; const float n = ringAcross(m, r, v[0], v[1], x, o), k = exp(-o * v[0]), k2 = exp(-n * v[0]);
    x.next.p = k2 * turned(x.next.p, axis, n * v[5]); x.next.s = max(k2, 1e-6f); m.p = k * turned(m.p, axis, o * v[5]); m.s *= max(k, 1e-6f); return m;
}
static Warp mapSpiral(Warp m, constant float* v) {
    const float r = length(m.p); if (r < 1e-10f) return m;
    const float o = ring(m, r, v[0], v[1]), k = exp(-o * v[0]); m.p = k * turned(m.p, float3(v[2], v[3], v[4]), o * v[5]); m.s *= max(k, 1e-6f); return m;
}
// Words: cos and sin of the turn, two walls, the sphere's height and radius, passes, amount, the first wall upright.
// The flat mirrors are folded by in few rounds, in axes where two or three of them are signs. (any_route)
template<int KIND> static Warp mapMirrors(Warp m, constant float* v) {   // one number: macros split at commas
    const bool SPHERE = KIND & 1, THIRD = KIND & 2; const int ROUNDS = KIND / 4;
    const float3 from = m.p; const float stretch = m.s, t = v[9]; if (t <= 0) return m;
    const float a = v[4], b = v[5]; const float3 n = float3(v[10], v[11], v[12]), centre = float3(0, b * v[6], -a * v[6]);
    float3 q = float3(v[0] * from.x - v[1] * from.z, from.y, v[1] * from.x + v[0] * from.z); q = float3(q.x, a * q.y + b * q.z, b * q.y - a * q.z);
    for (int left = SPHERE ? int(v[8]) : 1; left > 0; --left) {
        q = float3(abs(q.xy), THIRD ? abs(q.z) : q.z);
        for (int round = 0; round < ROUNDS; ++round) { q -= 2.0f * min(dot(q, n), 0.0f) * n; q = float3(abs(q.xy), THIRD ? abs(q.z) : q.z); }
        if (!SPHERE) break;
        // Then inside out through the sphere, when inside it (sphereFold_isRadial). Each visit adds a
        // bend, so it is asked only once the flat ones are done.
        const float3 rel = q - centre; const float r2 = max(length_squared(rel), 1e-12f), r = sqrt(r2), k = max(1.0f, v[7] * v[7] / r2);
        m.p = q; radial(m, centre, rel, r, k, true, r - v[7]); q = m.p;
        if (k <= 1.0f) break;
    }
    q = float3(q.x, a * q.y + b * q.z, b * q.y - a * q.z); q = float3(v[0] * q.x + v[1] * q.z, q.y, -v[1] * q.x + v[0] * q.z);
    m.p = mix(from, q, t); m.s = mix(stretch, m.s, t); return m;   // (amount_slider)
}
// Words: direction, distance, amount. What lies behind the plane is mirrored in front of it. (planeFold_dist_le)
static Warp mapPlane(Warp m, constant float* v) { const float3 n = float3(v[0], v[1], v[2]); m.p -= 2.0f * v[4] * min(dot(m.p, n) - v[3], 0.0f) * n; return m; }
// Words: 3 rows of 4, and how much they stretch. (similarity_exact)
static Warp mapSimilarity(Warp m, constant float* v) { m.p = placed(float4(m.p, 1), v); m.s *= v[12]; return m; }
// Words: cell on each axis, amount. This one is recorded to be looked across.
static Warp mapTiling(Warp m, constant float* v, thread Across& x) {
    const float3 size = float3(v[0], v[1], v[2]), cell = round(m.p / max(size, 1e-6f)), q = m.p - size * cell; if (v[3] <= 0) return m;
    const float3 gap = select(float3(1e9f), 0.5f * size - abs(q), size > 0.0f);
    const int a = gap.x <= gap.y && gap.x <= gap.z ? 0 : gap.y <= gap.z ? 1 : 2;
    if (gap[a] < 1e9f) {
        float3 others = gap; others[a] = size[a] - gap[a]; float3 e = m.p, there = cell; const float side = q[a] < 0 ? -1.0f : 1.0f;
        e[a] += side * gap[a]; there[a] += side; x.at = m; x.gap = max(gap[a], 0.0f); x.far = min(others.x, min(others.y, others.z));
        x.next = m; x.next.p = e - v[3] * size * there; x.next.s = 1.0f; x.next.c = 0.0f; x.next.free = 1e9f; x.next.cut = 1e9f;
    }
    m.p -= v[3] * size * cell; return m;
}
template<bool MIRRORED> static Warp mapTiling(Warp m, constant float* v) {
    const float3 size = float3(v[0], v[1], v[2]), cell = round(m.p / max(size, 1e-6f)); float3 q = m.p - size * cell;
    if (MIRRORED) q = select(q, -q, fmod(abs(cell), 2.0f) > 0.5f && size > 0.0f);
    else if (v[3] > 0) { const float3 gap = select(float3(1e9f), 0.5f * size - abs(q), size > 0.0f); tearAt(m, min(gap.x, min(gap.y, gap.z))); }   // (same_cell)
    m.p = mix(m.p, q, v[3]); return m;
}
static Warp mapMove(Warp m, constant float* v) { m.p += float3(v[0], v[1], v[2]); return m; }
static Warp mapScale(Warp m, constant float* v) { m.p *= v[0]; m.s *= max(abs(v[0]), 1e-6f); return m; }
// Words: limit, inner and outer radius squared, scale. 'from' is where the transforms started.
static Warp mapStep(Warp m, constant float* v, float3 from) {
    const float3 q = 2.0f * clamp(m.p, -v[0], v[0]) - m.p; const float r2 = length_squared(q), r = sqrt(r2);
    radial(m, float3(0), q, r, r2 < v[2] ? v[2] / max(r2, v[1]) : 1.0f, r2 > v[1], r - sqrt(v[2]));
    m.p = m.p * v[3] + from; m.s = m.s * abs(v[3]) + 1.0f; return m;   // (feedback_bend)
}`;

export const FORMULA_SUPPORT = String.raw`#ifndef FORCE_INLINE
#define FORCE_INLINE static inline __attribute__((always_inline))
#endif
namespace formula_support {
struct FormulaParams { float params[16]; float3x3 rotMatrix1, rotMatrix2; uint rotationFlags; };
struct OrbitData { float trap; int trapIteration; float3 trapPosition, finalP; int iterationsUsed; float derivativeW = 1.0f; float3x3 jacobian = float3x3(1.0f); bool hasJacobian = false; };
constant float kEpsLen = 1e-16f, kEpsAcos = 1e-8f, kLn2 = 0.6931471805599453f, kLog2_10 = 3.32192809488736234787f;
FORCE_INLINE bool hasRot1Precomputed(FormulaParams fp) { return (fp.rotationFlags & 1u) != 0u; }
FORCE_INLINE float3x3 rotationMatrix3(float3 v, float degrees) {
    float a = degrees * M_PI_F / 180.0f, c = cos(a), s = sin(a), t = 1.0f - c; v = normalize(v);
    return float3x3(float3(t*v.x*v.x + c, t*v.x*v.y - s*v.z, t*v.x*v.z + s*v.y), float3(t*v.x*v.y + s*v.z, t*v.y*v.y + c, t*v.y*v.z - s*v.x),
                    float3(t*v.x*v.z - s*v.y, t*v.y*v.z + s*v.x, t*v.z*v.z + c));
}
FORCE_INLINE float clamp11(float x) { return clamp(x, -1.0f, 1.0f); }
FORCE_INLINE bool isIdentityRotation3(float3x3 m) {
    return all(abs(m[0] - float3(1, 0, 0)) <= 1e-6f) && all(abs(m[1] - float3(0, 1, 0)) <= 1e-6f) && all(abs(m[2] - float3(0, 0, 1)) <= 1e-6f);
}
FORCE_INLINE bool isFastIntegerPower(float p) {
    return p == 2.0f || p == 3.0f || p == 4.0f || p == 5.0f || p == 6.0f || p == 8.0f || p == 10.0f || p == 12.0f || p == 16.0f;
}
// r^p from r^2, by multiplying where the power allows.
FORCE_INLINE float fastPowFromR2(float r2, float p) {
    float r4 = r2 * r2;
    if (p == 2.0f) return r2;
    if (p == 4.0f) return r4;
    if (p == 6.0f) return r4 * r2;
    if (p == 8.0f) return r4 * r4;
    if (p == 10.0f) return r4 * r4 * r2;
    if (p == 12.0f) return r4 * r4 * r4;
    if (p == 16.0f) { float r8 = r4 * r4; return r8 * r8; }
    return powr(max(r2, 1e-20f), 0.5f * p);
}
FORCE_INLINE float fastPowR(float r, float p) { return isFastIntegerPower(p) && p != 3.0f && p != 5.0f ? fastPowFromR2(r * r, p) : powr(max(r, 1e-10f), p); }
FORCE_INLINE float2 unitComplexMul(float2 a, float2 b) { return float2(a.x * b.x - a.y * b.y, a.x * b.y + a.y * b.x); }
FORCE_INLINE float2 unitComplexPow(float2 u, float p) {
    float2 u2 = unitComplexMul(u, u); if (p == 2.0f) return u2;
    if (p == 3.0f) return unitComplexMul(u2, u);
    float2 u4 = unitComplexMul(u2, u2); if (p == 4.0f) return u4;
    if (p == 5.0f) return unitComplexMul(u4, u);
    if (p == 6.0f) return unitComplexMul(u4, u2);
    float2 u8 = unitComplexMul(u4, u4); if (p == 8.0f) return u8;
    if (p == 10.0f) return unitComplexMul(u8, u2);
    if (p == 12.0f) return unitComplexMul(u8, u4);
    return unitComplexMul(u8, u8);
}
FORCE_INLINE float safePow(float a, float b) { return exp2(b * log2(max(a, 1e-30f))); }
FORCE_INLINE float signedPow(float s, float e) { return sign(s) * exp2(e * log2(max(abs(s), 1e-30f))); }
FORCE_INLINE void UpdateTrapMinR2(thread float& trap, thread int& trapIter, thread float3& trapPos, float r2, int i, int colorIterations, float3 p) {
    if (i < colorIterations && r2 < trap) { trap = r2; trapIter = i; trapPos = p; }
}
FORCE_INLINE float3 mapProjectToSphere(float3 p, float radius) { float l = dot(p, p); return l <= 1e-12f ? float3(radius, 0, 0) : p * (radius * rsqrt(l)); }
}`;

export const EFFECT_INPUTS = String.raw`namespace formula_support {
struct AtmosphereInput { float3 color, rayOrigin, rayDirection; float distance; bool hit; float glow, time, steps; };
struct PrecomputedLighting { float3 spotLightPosition; float lightIntensity, spotSize, spotWarmth, sunStrength; float3 sunDir; float sunDiffuseScale, specPower; float2 surfaceLighting; };
struct SurfaceInput {
    float3 position, normal, viewDirection, baseColor; PrecomputedLighting lighting; float time; bool useSceneColors; float3 spotDirection; float spotAttenuation, spotShadow, sunShadow;
    float3 sunDirection; float trap, colorMix; float3 cameraRight, cameraUp, cameraBack; float openness;
};
}`;
