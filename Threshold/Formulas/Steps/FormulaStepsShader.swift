import Foundation

/// The built-in fractals for the Verified Engine, stopped partway through their steps. Each is a formula like any other, so the
/// engine needs to know nothing of it. What stands for the iterations is a place among the steps, see `SteppedFormula.code`.
/// After the last step it is the formula itself, which FormulaStepsTests checks. SteppedFormula.swift does the same for one point.
enum FormulaStepsShader {
    /// The file the engine reads. Its controls are the app's own, so none are declared.
    static func file(_ type: FractalModelType) throws -> Data {
        let body: [String: Any] = ["kind": "fractal", "id": "threshold.steps.\(type)", "name": "\(type), step by step", "entry": "DE_Steps", "source": source(type)]
        return try JSONSerialization.data(withJSONObject: ["threshfx": 2, "effect": body])
    }

    static func source(_ type: FractalModelType) -> String { common + parts(type) + walk }

    private static let common = """
    struct Walk { float4 q; float w, near, inverse; float3 from; bool done; };
    \(FormulaStepKind.allCases.map { "constant int k_\($0) = \($0.rawValue);" }.joined(separator: " "))
    // A whole step lands exactly: later passes magnify any rounding, and it would show in the colours.
    FORCE_INLINE float3 moved(float3 from, float3 to, float f) { return f == 1.0f ? to : mix(from, to, f); }
    FORCE_INLINE void boxed(thread Walk& z, float3 a, float3 b, float f) { z.q.xyz = moved(z.q.xyz, 2.0f * min(max(z.q.xyz, a), b) - z.q.xyz, f); }
    FORCE_INLINE void grown(thread Walk& z, float k) { z.q.xyz *= k; z.w *= k; }
    FORCE_INLINE void turned(thread Walk& z, float3x3 rot, float f) {
        const float3 to = rot * z.q.xyz, middle = mix(z.q.xyz, to, f);
        z.q.xyz = f == 1.0f ? to : middle * (length(z.q.xyz) / max(length(middle), 1e-9f));
    }
    FORCE_INLINE float3 inOrder(float3 v) {
        v = abs(v); const float high = max(max(v.x, v.y), v.z), low = min(min(v.x, v.y), v.z); return float3(high, v.x + v.y + v.z - high - low, low);
    }
    // The other shapes to start from.
    FORCE_INLINE float seeded(int seed, float3 p, float s) {
        const float3 a = abs(p);
        if (seed == \(FormulaSeed.ball.rawValue)) return length(p) - s;
        if (seed == \(FormulaSeed.box.rawValue)) { const float3 q = a - s; return length(max(q, 0.0f)) + min(max(q.x, max(q.y, q.z)), 0.0f); }
        if (seed == \(FormulaSeed.ring.rawValue)) return length(float2(length(p.xy) - s, p.z)) - 0.35f * s;
        if (seed == \(FormulaSeed.column.rawValue)) return length(p.xy) - 0.6f * s;
        if (seed == \(FormulaSeed.octahedron.rawValue)) return (a.x + a.y + a.z - 1.4f * s) * 0.57735f;
        if (seed == \(FormulaSeed.cross.rawValue)) return min(max(a.x, a.y), min(max(a.y, a.z), max(a.z, a.x))) - 0.35f * s;
        if (seed == \(FormulaSeed.slab.rawValue)) return a.z - 0.12f * s;
        const float3 q = p / s; float d = max(a.x, max(a.y, a.z)) / s - 1.0f, k = 1.0f;
        for (int i = 0; i < 3; ++i) {
            const float3 r = abs(1.0f - 3.0f * abs(fract(q * k * 0.5f) * 2.0f - 1.0f)); k *= 3.0f;
            d = max(d, (min(max(r.x, r.y), min(max(r.y, r.z), max(r.z, r.x))) - 1.0f) / k);
        }
        return d * s;
    }

    """

    /// `steps` lists a pass, `one` takes a step or a share of it, `shape` is the distance to the starting shape after `passed` passes.
    private static func parts(_ type: FractalModelType) -> String {
        switch type {
        case .kleinian: """
            constant float kTrap = 1e20f; constant bool kTrapsFirst = false, kCountsEscape = true;
            FORCE_INLINE int steps(FormulaParams fp, thread int* k) { int n = 0; if (hasRot1Precomputed(fp)) k[n++] = k_turn; k[n++] = k_box; k[n++] = k_ball; return n; }
            FORCE_INLINE bool guarded(FormulaParams fp) { return fp.params[13] < 0.5f && (fp.params[0] > fp.params[4] || fp.params[1] > fp.params[5] || fp.params[2] > fp.params[6]) && fp.params[3] > 0.0f; }
            FORCE_INLINE bool escaped(int pass, Walk z, FormulaParams fp) { return false; }
            FORCE_INLINE void one(int kind, float f, thread Walk& z, FormulaParams fp, float3x3 rot) {
                if (kind == k_turn) { turned(z, rot, f); return; }
                if (kind == k_box) { boxed(z, float3(fp.params[0], fp.params[1], fp.params[2]), float3(fp.params[4], fp.params[5], fp.params[6]), f); return; }
                const float r2 = dot(z.q.xyz, z.q.xyz), size = fp.params[3];
                z.near = min(z.near, (r2 * z.inverse) * z.inverse / (f * f)); z.inverse *= mix(1.0f, min(max(r2, 1e-6f) / max(size, 1e-6f), 1.0f), f);
                grown(z, mix(1.0f, max(size / max(r2, 1e-6f), 1.0f), f));
            }
            FORCE_INLINE float shape(Walk z, FormulaParams fp, float passed) {
                const float flat2 = dot(z.q.xy, z.q.xy), flat = sqrt(flat2);
                return 0.7f * max(flat - fp.params[7], flat * z.q.z * rsqrt(max(flat2 + z.q.z * z.q.z, 1e-12f))) / max(z.w, 1e-6f);
            }
            FORCE_INLINE float seedSize(FormulaParams fp) { return 1.25f * max(sqrt(max(fp.params[3], 0.0f)), 0.4f); }

            """
        case .theliPseudoKleinian: """
            constant float kTrap = 1e20f; constant bool kTrapsFirst = false, kCountsEscape = true;
            FORCE_INLINE int steps(FormulaParams fp, thread int* k) {
                int n = 0; if (hasRot1Precomputed(fp)) k[n++] = k_turn;
                k[n++] = k_box; k[n++] = k_ball; if (fp.params[4] != 0.0f || fp.params[5] != 0.0f || fp.params[6] != 0.0f) k[n++] = k_shift; return n;
            }
            FORCE_INLINE bool guarded(FormulaParams fp) { return false; }
            FORCE_INLINE bool escaped(int pass, Walk z, FormulaParams fp) { const float3 a = abs(z.q.xyz); return max(a.x, max(a.y, a.z)) >= 60.0f; }
            FORCE_INLINE void one(int kind, float f, thread Walk& z, FormulaParams fp, float3x3 rot) {
                if (kind == k_turn) turned(z, rot, f);
                else if (kind == k_box) { const float3 b = max(float3(fp.params[1], fp.params[2], fp.params[3]), float3(1e-4f)); boxed(z, -b, b, f); }
                else if (kind == k_ball) grown(z, mix(1.0f, max(max(fp.params[0], 0.0f) / max(dot(z.q.xyz, z.q.xyz), 1e-6f), 1.0f), f));
                else z.q.xyz += f * float3(fp.params[4], fp.params[5], fp.params[6]);
            }
            FORCE_INLINE float shape(Walk z, FormulaParams fp, float passed) {
                const float3 o = float3(fp.params[13], fp.params[14], fp.params[15]); const float s = fp.params[12], third = 1.0f / 3.0f, m = o.z * third, back = 1.0f / max(abs(s), 1e-4f);
                const int rounds = clamp(int(fp.params[11]), 0, 20); float t = 1.0f;
                float3 a = inOrder(z.q.xyz - float3(fp.params[8], fp.params[9], fp.params[10])); a.z = third + abs(a.z - third);
                for (int i = 0; i < rounds && dot(a, a) < 100.0f; ++i) { a = inOrder(a * s + (o - s * o)); a.z = m + abs(a.z - m); t *= back; }
                return abs((a.x - o.x) * t * 0.5f / max(z.w, 1e-6f) - fp.params[7]);
            }
            FORCE_INLINE float seedSize(FormulaParams fp) { return 1.25f * max(sqrt(max(fp.params[0], 0.0f)), 0.4f); }

            """
        case .mandelbox: """
            constant float kTrap = 1.0f; constant bool kTrapsFirst = true, kCountsEscape = true;
            FORCE_INLINE int steps(FormulaParams fp, thread int* k) { int n = 0; k[n++] = k_box; k[n++] = k_ball; if (fp.params[4] > 0.0f) k[n++] = k_press; k[n++] = k_grow; return n; }
            FORCE_INLINE bool guarded(FormulaParams fp) { return false; }
            FORCE_INLINE bool escaped(int pass, Walk z, FormulaParams fp) { return false; }
            FORCE_INLINE void one(int kind, float f, thread Walk& z, FormulaParams fp, float3x3 rot) {
                if (kind == k_box) boxed(z, float3(-fp.params[1]), float3(fp.params[1]), f);
                else if (kind == k_ball) {
                    const float inner = max(fp.params[2] * fp.params[2], 1e-8f), k = mix(1.0f, min(max(1.0f / max(dot(z.q.xyz, z.q.xyz), inner), 1.0f), 1.0f / inner), f);
                    grown(z, k); z.near *= k;
                } else if (kind == k_press) {
                    const float k = mix(1.0f, fp.params[5] / max(length(z.q.xyz), 1e-6f), fp.params[4] * f); z.q.xyz *= k; z.near *= max(k, 1.0f - fp.params[4] * f);
                } else {
                    const float s = fp.params[3] / max(fp.params[0], 1e-4f), a = mix(1.0f, abs(s), f);
                    z.q.xyz = z.q.xyz * mix(1.0f, s, f) + f * z.from; z.w = z.w * a + f; z.near = z.near * a + f;
                }
            }
            FORCE_INLINE float shape(Walk z, FormulaParams fp, float passed) {
                const float inside = powr(max(abs(fp.params[3]), 1e-6f), 1.0f - passed), d = length(z.q.xyz) - abs(fp.params[3] - 1.0f);
                return fp.params[4] > 0.0f ? (d - z.w * inside) / max(z.near, z.w) : d / z.w - inside;
            }
            FORCE_INLINE float seedSize(FormulaParams fp) { return max(abs(fp.params[3] - 1.0f), 0.05f); }

            """
        case .menger, .mengerSphere, .octahedron: """
            constant float kTrap = 1e20f; constant bool kTrapsFirst = false, kCountsEscape = true, kJumps = \(type != .octahedron);
            FORCE_INLINE bool hasBall(FormulaParams fp) { return \(type == .mengerSphere ? "fp.params[4] > 0.5f" : "false"); }
            FORCE_INLINE int steps(FormulaParams fp, thread int* k) { int n = 0; k[n++] = k_mirror; k[n++] = k_grow; if (hasBall(fp)) k[n++] = k_ball; if (hasRot1Precomputed(fp)) k[n++] = k_turn; return n; }
            FORCE_INLINE bool guarded(FormulaParams fp) { return false; }
            FORCE_INLINE bool escaped(int pass, Walk z, FormulaParams fp) { return false; }
            FORCE_INLINE void one(int kind, float f, thread Walk& z, FormulaParams fp, float3x3 rot) {
                if (kind == k_turn) turned(z, rot, f);
                else if (kind == k_mirror) z.q.xyz = moved(z.q.xyz, inOrder(z.q.xyz), f);
                else if (kind == k_grow) {
                    const float s = fp.params[0]; const float3 o = float3(fp.params[1], fp.params[2], fp.params[3]) * (s - 1.0f); float3 a = fma(z.q.xyz, float3(s), -o);
                    if (kJumps && a.z < -0.5f * o.z) a.z += o.z;
                    z.q.xyz = moved(z.q.xyz, a, f); z.w *= mix(1.0f, abs(s), f); if (!hasBall(fp)) z.w += f;
                } else { const float r2 = dot(z.q.xyz, z.q.xyz); if (r2 > 1e-6f && r2 < 1.0f) grown(z, mix(1.0f, 1.0f / r2, f)); z.w += f; }
            }
            FORCE_INLINE float shape(Walk z, FormulaParams fp, float passed) { return (length(z.q.xyz) - 1.0f) / z.w; }
            FORCE_INLINE float seedSize(FormulaParams fp) { return 1.0f; }

            """
        case .mandelbulb: """
            constant float kTrap = 1e20f; constant bool kTrapsFirst = false, kCountsEscape = true;
            FORCE_INLINE int steps(FormulaParams fp, thread int* k) { int n = 0; k[n++] = k_power; k[n++] = k_add; if (hasRot1Precomputed(fp)) k[n++] = k_turn; return n; }
            FORCE_INLINE bool guarded(FormulaParams fp) { return false; }
            FORCE_INLINE bool escaped(int pass, Walk z, FormulaParams fp) { const float r2 = dot(z.q.xyz, z.q.xyz); return r2 >= fp.params[1] * fp.params[1] || r2 <= 1e-12f; }
            FORCE_INLINE void one(int kind, float f, thread Walk& z, FormulaParams fp, float3x3 rot) {
                if (kind == k_turn) turned(z, rot, f);
                else if (kind == k_add) { z.q.xyz += f * (fp.params[8] > 0.5f ? float3(fp.params[9], fp.params[10], fp.params[11]) : z.from); z.w += f; }
                else {
                    const float r2 = dot(z.q.xyz, z.q.xyz), m = mix(1.0f, fp.params[0], f), back = rsqrt(r2 + 1e-6f), rn = f == 1.0f ? fastPowFromR2(r2, m) : powr(r2, 0.5f * m);
                    const bool cosine = fp.params[5] > 0.5f; float a = asin(clamp11(z.q.z * back)); if (cosine) a = 0.5f * M_PI_F - a;
                    a *= m; const float b = (dot(z.q.xy, z.q.xy) > 1e-30f ? atan2(z.q.y, z.q.x) : 0.0f) * m + fp.params[4] * f;
                    const float2 t = cosine ? float2(sin(a), cos(a)) : float2(cos(a), sin(a));
                    z.w *= rn * m * back; z.q.xyz = rn * float3(t.x * cos(b), t.x * sin(b), t.y);
                }
            }
            FORCE_INLINE float shape(Walk z, FormulaParams fp, float passed) {
                const float r = max(length(z.q.xyz), 1e-6f), d = max(fp.params[2], 0.01f) * 0.5f * r * log(r) / max(z.w, 1e-16f); return r > fp.params[1] ? min(d, r - fp.params[1] * 0.9f) : d;
            }
            FORCE_INLINE float seedSize(FormulaParams fp) { return 1.0f; }

            """
        case .constructionPrimitive: TransformStepsShader.text(EmbeddedMetalSources.fractalFormulasH, from: "FORCE_INLINE float DE_ConstructionPyramid_Dist(", to: "FORCE_INLINE float primitiveShellHalf(") + """

            constant float kTrap = 1e20f; constant bool kTrapsFirst = false, kCountsEscape = true;
            FORCE_INLINE int steps(FormulaParams fp, thread int* k) { return 0; }
            FORCE_INLINE bool guarded(FormulaParams fp) { return false; }
            FORCE_INLINE bool escaped(int pass, Walk z, FormulaParams fp) { return false; }
            FORCE_INLINE void one(int kind, float f, thread Walk& z, FormulaParams fp, float3x3 rot) {}
            FORCE_INLINE float shape(Walk z, FormulaParams fp, float passed) { return DE_ConstructionPrimitive_Shape(hasRot1Precomputed(fp) ? fp.rotMatrix1 * z.q.xyz : z.q.xyz, fp.params[0], fp.params[1], fp.params[2]); }
            FORCE_INLINE float seedSize(FormulaParams fp) { return max(fp.params[1], 0.05f); }

            """
        default: """
            constant float kTrap = 1e20f; constant bool kTrapsFirst = false, kCountsEscape = false;
            FORCE_INLINE int steps(FormulaParams fp, thread int* k) { k[0] = k_power; k[1] = k_add; return 2; }
            FORCE_INLINE bool guarded(FormulaParams fp) { return false; }
            FORCE_INLINE bool escaped(int pass, Walk z, FormulaParams fp) { return pass > 0 && dot(z.q, z.q) > fp.params[4]; }
            FORCE_INLINE void one(int kind, float f, thread Walk& z, FormulaParams fp, float3x3 rot) {
                if (kind == k_add) { z.q += f * float4(fp.params[0], fp.params[1], fp.params[2], fp.params[3]); return; }
                const float r2 = dot(z.q, z.q);
                if (f == 1.0f) { z.w = min(z.w * 2.0f * sqrt(r2), 1e15f); z.q = float4(z.q.x * z.q.x - dot(z.q.yzw, z.q.yzw), 2.0f * z.q.x * z.q.yzw); return; }
                const float m = 1.0f + f, r = sqrt(max(r2, 1e-30f)), b = length(z.q.yzw), a = atan2(b, z.q.x) * m, rn = powr(r, m);
                z.w = min(z.w * m * powr(r, f), 1e15f); z.q = rn * float4(cos(a), b > 1e-20f ? sin(a) * z.q.yzw / b : float3(0.0f));
            }
            FORCE_INLINE float shape(Walk z, FormulaParams fp, float passed) { const float r2 = max(dot(z.q, z.q), 1e-12f); return 0.25f * sqrt(r2) * log(r2) / max(z.w, 1e-16f); }
            FORCE_INLINE float seedSize(FormulaParams fp) { return 1.0f; }

            """
        }
    }

    private static let walk = """
    // `code`: the place among the steps, and the starting shape. See SteppedFormula.code.
    FORCE_INLINE Walk went(float3 pos, FormulaParams fp, float3x3 rot, int code, int colorIterations, thread OrbitData& orbit, bool gathers, thread float& passed) {
        const int at = code % \(SteppedFormula.seedUnit), whole = at / \(SteppedFormula.placesInStep);
        const float part = float(at % \(SteppedFormula.placesInStep)) / \(SteppedFormula.placesInStep).0f;
        int kinds[5]; const int count = steps(fp, kinds), last = whole + (part > 0.0f ? 1 : 0); passed = (float(whole) + part) / float(max(count, 1));
        Walk z; z.q = float4(pos, 0.0f); z.w = z.near = z.inverse = 1.0f; z.from = pos; z.done = false; if (guarded(fp)) z.near = 1e20f;
        float trap = kTrap; int trapStep = 0, pass = 0; float3 trapPosition = pos;
        for (int i = 0, k = 0; i < last; ++i) {
            if (k == 0 && escaped(pass, z, fp)) break;
            one(kinds[k], i < whole ? 1.0f : part, z, fp, rot);
            if (gathers && i < whole && k == (kTrapsFirst ? 0 : count - 1) && pass < colorIterations) {
                const float r2 = dot(z.q, z.q); if (r2 < trap) { trap = r2; trapStep = pass; trapPosition = z.q.xyz; }
            }
            if (++k == count) { k = 0; ++pass; }
        }
        if (gathers) {
            if (count == 0) trap = dot(z.q, z.q);
            orbit.trap = trap; orbit.trapIteration = trapStep; orbit.trapPosition = count == 0 ? z.q.xyz : trapPosition; orbit.finalP = z.q.xyz;
            // The Quaternion Julia does not count the pass in which a point got away.
            orbit.iterationsUsed = pass - (!kCountsEscape && escaped(pass, z, fp) ? 1 : 0);
        }
        return z;
    }
    FORCE_INLINE float walked(float3 pos, FormulaParams fp, float3x3 rot, int code, int colorIterations, thread OrbitData& orbit, bool gathers) {
        float passed; const Walk z = went(pos, fp, rot, code, colorIterations, orbit, gathers, passed); const int seed = code / \(SteppedFormula.seedUnit);
        const float d = seed == 0 ? shape(z, fp, passed) : 0.6f * seeded(seed, z.q.xyz, seedSize(fp)) / max(z.w, 1e-16f);
        return guarded(fp) ? min(d, 0.5f * sqrt(z.near)) : d;
    }
    // Where a point is after its steps, and how much the space around it was magnified.
    FORCE_INLINE float4 landed(float3 pos, FormulaParams fp, float3x3 rot, int code) { OrbitData none; float passed; const Walk z = went(pos, fp, rot, code, 0, none, false, passed); return float4(z.q.xyz, z.w); }
    FORCE_INLINE float DE_Steps(float3 pos, FormulaParams fp, float3x3 rot, int iterations, int colorIterations, thread OrbitData& orbit) { return walked(pos, fp, rot, iterations, colorIterations, orbit, true); }
    FORCE_INLINE float DE_Steps_Dist(float3 pos, FormulaParams fp, float3x3 rot, int iterations) { OrbitData none; return walked(pos, fp, rot, iterations, 0, none, false); }
    """

    // MARK: - The pictures from outside

    /// The two pictures of the page beside `formula`, which was made from this file: a block of the space, and a flat cut.
    /// Both are the website's, WebExport/out/experiments/formula.html.
    /// - Parameter function: of the formula in that file. `wrapper` is what TransformStepsShader put before it, which `source` then has too.
    static func pictures(function inner: String, wrapper: String?, prelude: String, source: String) -> String {
        let name = wrapper ?? inner
        return "#include <metal_stdlib>\nusing namespace metal;\n\(prelude)\n\(source)\n" + """
        struct Look { float4 eye, right, up, back, mid, ax, ay, size, more; };
        struct Corner { float4 at [[position]]; };
        vertex Corner corner(uint i [[vertex_id]]) { return { float4(float2(i & 1, i >> 1) * 4.0f - 1.0f, 0.0f, 1.0f) }; }
        static float4 landed(float3 p, constant float* v) {
            formula_support::FormulaParams fp; for (int i = 0; i < 16; ++i) fp.params[i] = v[i + 1];
            fp.rotMatrix1 = float3x3(float3(v[17], v[18], v[19]), float3(v[20], v[21], v[22]), float3(v[23], v[24], v[25])); fp.rotMatrix2 = float3x3(1.0f); fp.rotationFlags = v[26] > 0 ? 1u : 0u;
            \(wrapper == nil ? "const float4 carried = float4(p, 1.0f);" : "const float4 carried = \(name)_carried(p, v);")
            const float4 to = \(inner)_file::landed(carried.xyz, fp, fp.rotMatrix1, int(v[0])); return float4(to.xyz, to.w * carried.w);
        }
        static float3 tint(float w) { const float k = log2(max(w, 1.0f)); return mix(0.5f + 0.5f * cos(6.2832f * (k * 0.085f + float3(0.02f, 0.17f, 0.36f)) + 0.6f), float3(0.80f, 0.72f, 0.62f), exp(-k * 1.2f)); }
        // Only a block of the space is drawn, since some shapes go on for ever.
        static float edge(float3 p, float room) { const float3 a = abs(p) - room; return max(max(a.x, a.y), a.z); }
        static float block(float3 p, constant float* v, float room) { return max(\(name)(p, v), edge(p, room)); }
        fragment float4 solid(Corner in [[stage_in]], constant float* v [[buffer(0)]], constant Look& l [[buffer(1)]]) {
            const float2 size = l.size.xy; const float room = l.size.z, metre = 2.8f / room, lens = l.more.x, careful = l.more.y, px = 2.0f * lens / size.y;
            const float2 c = float2(2.0f * in.at.x - size.x, size.y - 2.0f * in.at.y) / size.y * lens; const float3x3 turn = float3x3(l.right.xyz, l.up.xyz, l.back.xyz);
            const float3 rd = turn * normalize(float3(c, -1.0f)), eye = l.eye.xyz, i = 1.0f / (rd + float3(rd == 0.0f) * 1e-6f), a = (-room - eye) * i, b = (room - eye) * i, near = min(a, b), far = max(a, b);
            const float begin = max(0.05f, max(max(near.x, near.y), near.z) * metre), end = min(min(far.x, far.y), far.z) * metre;
            float t = begin; bool hit = false; int k = 0;
            for (; k < 420 && t < end; ++k) { const float e = block(eye + t / metre * rd, v, room) * metre; if (e < 0.6f * px * t) { hit = true; break; } t += e * careful; }
            const float3 sky = mix(float3(0.055f, 0.06f, 0.075f), float3(0.10f, 0.11f, 0.14f), 0.5f + 0.5f * rd.y); float3 col = sky;
            if (hit) {
                const float3 q = eye + t / metre * rd; const float h = 0.7f * px * t / metre; const float2 j = float2(1, -1);
                float3 m = normalize(j.xyy * block(q + j.xyy * h, v, room) + j.yyx * block(q + j.yyx * h, v, room) + j.yxy * block(q + j.yxy * h, v, room) + j.xxx * block(q + j.xxx * h, v, room) + 1e-12f);
                const bool cut = edge(q, room) > -1.5f * px * t / metre;
                if (cut) { const float3 s = abs(q); m = sign(q) * step(max(max(s.x, s.y), s.z) - 1e-4f * room, s); }
                const float3 L = turn * normalize(float3(-0.5f, 0.75f, 0.6f)); const float dif = max(dot(m, L), 0.0f), facing = max(-dot(m, rd), 0.0f), ao = cut ? 0.62f : 1.0f - 0.75f * clamp(float(k) / 170.0f, 0.0f, 1.0f);
                col = tint(landed(q, v).w) * (0.16f + 0.30f * facing + 0.75f * dif) * ao + 0.12f * pow(max(dot(reflect(rd, m), L), 0.0f), 24.0f); col = mix(col, sky, 1.0f - exp(-max(t - begin, 0.0f) * 0.035f));
            }
            return float4(pow(col, float3(1.0f / 1.5f)), 1.0f);
        }
        fragment float4 cut(Corner in [[stage_in]], constant float* v [[buffer(0)]], constant Look& l [[buffer(1)]]) {
            const float2 size = l.size.xy, c = float2(2.0f * in.at.x - size.x, size.y - 2.0f * in.at.y) / size.x * l.size.w; const float3 p = l.mid.xyz + c.x * l.ax.xyz + c.y * l.ay.xyz;
            const float px = 2.0f * l.size.w / size.x, d = \(name)(p, v), fit = 2.8f / l.size.z; const float4 q = landed(p, v);
            // A square grid of the space after the steps, so that it is seen to bend.
            float3 g = abs(fract(q.xyz * 2.0f * fit + 0.5f) - 0.5f) / (2.0f * fit) / (px * q.w); g = mix(float3(1e3f), g, abs(l.ax.xyz) + abs(l.ay.xyz));
            const float line = (1.0f - smoothstep(0.4f, 1.5f, min(min(g.x, g.y), g.z))) * (1.0f - smoothstep(6.0f, 20.0f, q.w * px * fit * 60.0f)), filled = 1.0f - smoothstep(-0.7f * px, 0.7f * px, d - 0.6f * px);
            float3 col = mix(float3(0.085f, 0.09f, 0.11f), float3(0.13f, 0.14f, 0.17f), 0.5f + 0.5f * cos(min(d * fit, 2.0f) * 30.0f) * exp(-d * fit * 3.0f));
            col = mix(col, tint(q.w) * 0.8f, filled); col = mix(col, float3(0.62f, 0.66f, 0.74f), line * mix(0.34f, 0.30f, filled));
            return float4(pow(col, float3(1.0f / 1.5f)), 1.0f);
        }
        """
    }
}
