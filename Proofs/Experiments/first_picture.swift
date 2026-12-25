// The first gate of Context/VERIFIED_ENGINE_SPEC.md: one repeated shape, solved and marched.
// Balls on balls with the symmetry of the n-cube, `levels` deep, cut to 3D from n dimensions.
//   swift Proofs/Experiments/first_picture.swift [picture folder]
import AppKit
import Metal
import simd

let source = """
#include <metal_stdlib>
using namespace metal;
#ifndef DIM
#define DIM 3
#endif
struct Vec { float v[DIM]; };
struct Scene { float4 eye, right, up, forward; float4 axes[5]; float ratio, site, pixel; int levels; float reach[8], inside[8]; uint2 size; };
static float dotv(Vec a, Vec b) { float s = 0; for (int i = 0; i < DIM; ++i) s += a.v[i] * b.v[i]; return s; }
static Vec at(Vec o, Vec d, float t) { for (int i = 0; i < DIM; ++i) o.v[i] += t * d.v[i]; return o; }
// The slice: 3D into n dimensions. `w` is 1 for a point and 0 for a direction.
static Vec lift(float3 p, float w, constant Scene& s) { Vec r; for (int i = 0; i < DIM; ++i) r.v[i] = dot(s.axes[i], float4(p, w)); return r; }
static float3 rayDirection(uint2 id, constant Scene& s) {
    float2 p = (float2(id) + 0.5f - 0.5f * float2(s.size)) * s.pixel;
    return normalize(s.forward.xyz + p.x * s.right.xyz - p.y * s.up.xyz);
}

static float2 ball(Vec o, Vec d, float radius2) {   // where the ray is inside; x > y when it misses
    float a = dotv(d, d), b = dotv(o, d) / a; Vec n = at(o, d, -b);
    float h = (radius2 - dotv(n, n)) / a;
    return h < 0 ? float2(1e9f, -1e9f) : float2(-b - sqrt(h), -b + sqrt(h));
}

// ---- March: sphere tracing on the folded distance, with the early exit by reach.
static float field(Vec q, constant Scene& s) {
    float scale = 1.0f, best = sqrt(dotv(q, q)) - 1.0f;
    for (int k = 1; k <= s.levels; ++k) {
        if (sqrt(dotv(q, q)) - s.reach[k] * scale >= best) break;
        for (int i = 0; i < DIM; ++i) q.v[i] = abs(q.v[i]);
        for (int i = 1; i < DIM; ++i) { float a = max(q.v[0], q.v[i]), b = min(q.v[0], q.v[i]); q.v[0] = a; q.v[i] = b; }
        q.v[0] -= s.site * scale;
        scale *= s.ratio;
        best = min(best, sqrt(dotv(q, q)) - scale);
    }
    return best;
}
kernel void march(constant Scene& s [[buffer(0)]], device float2* out [[buffer(1)]], uint2 id [[thread_position_in_grid]]) {
    float3 rd = rayDirection(id, s);
    Vec o = lift(s.eye.xyz, 1, s), d = lift(rd, 0, s);
    const float2 whole = ball(o, d, s.reach[0] * s.reach[0]);   // the same container `solve` starts from
    float t = max(whole.x, 0.0f), steps = 0; bool hit = false;
    for (int i = 0; i < 400 && t <= whole.y; ++i) {
        float h = field(at(o, d, t), s); ++steps;
        if (h < 0.5f * s.pixel * t) { hit = true; break; }
        t += h;
    }
    out[id.y * s.size.x + id.x] = float2(hit ? t : -1.0f, steps);
}

// ---- Solve: every step ends at a hit, a mirror or a container, all found by equation.
kernel void solve(constant Scene& s [[buffer(0)]], device float2* out [[buffer(1)]], uint2 id [[thread_position_in_grid]]) {
    float3 rd = rayDirection(id, s);
    const Vec o0 = lift(s.eye.xyz, 1, s), d0 = lift(rd, 0, s);
    const float2 whole = ball(o0, d0, s.reach[0] * s.reach[0]);
    const float2 parent = ball(o0, d0, 1.0f);
    float t = max(whole.x, 0.0f), steps = 0, found = -1.0f;
    for (int i = 0; i < 400 && whole.x <= whole.y && t <= whole.y; ++i) {
        ++steps;
        Vec o = o0, d = d0;
        const float ahead = t + 2e-5f * max(t, 1.0f);   // which side of a mirror the ray is entering
        float next = whole.y + 1.0f, best = parent.x >= t && parent.x <= parent.y ? parent.x : 1e9f;
        for (int k = 1; k <= s.levels; ++k) {
            float2 inside = ball(o, d, s.reach[k] * s.reach[k]);
            if (inside.x > inside.y || inside.y < ahead) break;
            if (inside.x > ahead) { next = min(next, inside.x); break; }
            // Fold the whole ray by the mirrors its point is behind, and find the next one it meets.
            for (int j = 0; j < DIM; ++j) if (o.v[j] + ahead * d.v[j] < 0) { o.v[j] = -o.v[j]; d.v[j] = -d.v[j]; }
            int top = 0; float most = o.v[0] + ahead * d.v[0];
            for (int j = 1; j < DIM; ++j) { float x = o.v[j] + ahead * d.v[j]; if (x > most) { most = x; top = j; } }
            { float a = o.v[top], b = d.v[top]; o.v[top] = o.v[0]; d.v[top] = d.v[0]; o.v[0] = a; d.v[0] = b; }
            // Only the mirrors that change which child is nearest matter: |x_j| = x_0.
            for (int j = 1; j < DIM; ++j) {
                float a = d.v[j] - d.v[0], b = -d.v[j] - d.v[0];
                if (a > 0) { float x = (o.v[0] - o.v[j]) / a; if (x > ahead) next = min(next, x); }
                if (b > 0) { float x = (o.v[0] + o.v[j]) / b; if (x > ahead) next = min(next, x); }
            }
            o.v[0] -= s.site;
            for (int j = 0; j < DIM; ++j) { o.v[j] /= s.ratio; d.v[j] /= s.ratio; }
            float x = ball(o, d, 1.0f).x;
            if (x >= t && x <= next) best = min(best, x);
        }
        if (best <= next) { found = best; break; }
        t = next;
    }
    out[id.y * s.size.x + id.x] = float2(found, steps);
}

// ---- Walk: the same events, without folding the ray. A copy is its parent's child moved and
// not turned (`image_copy_unturned`), so a step down or up a level adds one number.
static float2 around(Vec p, Vec d, float radius) {   // `ball` for a direction of length 1
    float b = dotv(p, d); Vec n = at(p, d, -b); float h = radius * radius - dotv(n, n);
    return h < 0 ? float2(1e9f, -1e9f) : float2(-b - sqrt(h), -b + sqrt(h));
}
kernel void walk(constant Scene& s [[buffer(0)]], device float2* out [[buffer(1)]], uint2 id [[thread_position_in_grid]]) {
    const float3 rd = rayDirection(id, s);
    Vec p = lift(s.eye.xyz, 1, s); const Vec d = lift(rd, 0, s);   // p: the eye, seen from this level's centre
    const float2 whole = around(p, d, s.reach[0]), parent = around(p, d, 1.0f);
    float t = max(whole.x, 0.0f), steps = 0, found = -1.0f;
    float best = parent.x >= t && parent.x <= parent.y ? parent.x : 1e9f;
    float until[8], leaves[8], move[8]; int axis[8];   // per level: end of its piece, end of its container, how we got here
    until[0] = leaves[0] = whole.y;
    int k = 0; float scale = 1.0f;
    for (int i = 0; i < 400 && whole.x <= whole.y; ++i) {
        ++steps;
        float end = until[k];
        if (k < s.levels && t < leaves[k]) {
            const float ahead = t + 2e-5f * max(t, 1.0f);
            // The child the ray is entering, and where the next one takes over.
            int top = 0; float most = -1.0f;
            for (int j = 0; j < DIM; ++j) { float x = abs(p.v[j] + ahead * d.v[j]); if (x > most) { most = x; top = j; } }
            const float side = p.v[top] + ahead * d.v[top] < 0 ? -1.0f : 1.0f, po = side * p.v[top], pd = side * d.v[top];
            for (int j = 0; j < DIM; ++j) if (j != top) {
                float a = d.v[j] - pd, b = -d.v[j] - pd;
                if (a > 0) { float x = (po - p.v[j]) / a; if (x > ahead) end = min(end, x); }
                if (b > 0) { float x = (po + p.v[j]) / b; if (x > ahead) end = min(end, x); }
            }
            const float shift = side * s.site * scale;
            p.v[top] -= shift;
            const float2 inside = around(p, d, s.inside[k + 1] * scale * s.ratio);
            if (inside.x <= inside.y && inside.y > ahead && inside.x < end) {
                t = max(t, inside.x);
                if (best <= t) { found = best; break; }
                ++k; scale *= s.ratio; axis[k] = top; move[k] = shift; until[k] = end; leaves[k] = inside.y;
                const float x = around(p, d, scale).x;
                if (x >= t - 1e-5f && x <= end) best = min(best, x);
                continue;
            }
            p.v[top] += shift;
        }
        // Nothing more before `end`.
        if (best <= end) { found = best; break; }
        t = end;
        while (k > 0 && until[k] <= t) { p.v[axis[k]] += move[k]; scale /= s.ratio; --k; }
        if (k == 0 && t >= whole.y) break;
    }
    out[id.y * s.size.x + id.x] = float2(found, steps);
}
"""
struct Scene {
    var eye = SIMD4<Float>(), right = SIMD4<Float>(), up = SIMD4<Float>(), forward = SIMD4<Float>()
    var axes = (SIMD4<Float>(), SIMD4<Float>(), SIMD4<Float>(), SIMD4<Float>(), SIMD4<Float>())
    var ratio: Float = 0.42, site: Float = 1.3, pixel: Float = 0, levels: Int32 = 1
    var reach: (Float, Float, Float, Float, Float, Float, Float, Float) = (0, 0, 0, 0, 0, 0, 0, 0)
    var inside: (Float, Float, Float, Float, Float, Float, Float, Float) = (0, 0, 0, 0, 0, 0, 0, 0)
    var size = SIMD2<UInt32>(1920, 1080)
}
func scene(levels: Int, dimension: Int, distance: Float) -> Scene {
    var s = Scene(); s.levels = Int32(levels)
    // reach[k]: a ball around a frame that holds levels k and deeper. reach[0] holds everything.
    // inside[k]: the same around a level's own centre, its own ball included.
    var reach = [Float](repeating: 0, count: 8), inside = reach, below: Float = 1
    for k in stride(from: levels, through: 1, by: -1) { inside[k] = below; reach[k] = s.site + s.ratio * below; below = max(1, reach[k]) }
    reach[0] = below
    withUnsafeMutableBytes(of: &s.reach) { $0.copyBytes(from: reach.withUnsafeBytes { Array($0) }) }
    withUnsafeMutableBytes(of: &s.inside) { $0.copyBytes(from: inside.withUnsafeBytes { Array($0) }) }
    let f = simd_normalize(SIMD3<Float>(-0.62, -0.42, -0.66)), r = simd_normalize(simd_cross(f, SIMD3(0, 1, 0))), u = simd_cross(r, f)
    s.eye = SIMD4(-distance * f, 0); s.forward = SIMD4(f, 0); s.right = SIMD4(r, 0); s.up = SIMD4(u, 0); s.pixel = 2 * tan(0.47) / 1080
    // Orthonormal columns: a turn of the slice through the extra directions, and a small offset.
    var c: [[Float]] = [[1, 0, 0, 0, 0], [0, 1, 0, 0, 0], [0, 0, 1, 0, 0]]
    func turn(_ i: Int, _ j: Int, _ a: Float) { for k in 0..<3 { let x = c[k][i], y = c[k][j]; c[k][i] = cos(a) * x - sin(a) * y; c[k][j] = sin(a) * x + cos(a) * y } }
    var offset = [Float](repeating: 0, count: 5)
    if dimension >= 4 { turn(0, 3, 0.5); turn(1, 3, 0.35); offset[3] = 0.12 }
    if dimension >= 5 { turn(2, 4, 0.45); turn(0, 4, 0.3); offset[4] = 0.1 }
    let rows = (0..<5).map { SIMD4<Float>(c[0][$0], c[1][$0], c[2][$0], offset[$0]) }
    s.axes = (rows[0], rows[1], rows[2], rows[3], rows[4])
    return s
}
let device = MTLCreateSystemDefaultDevice()!, queue = device.makeCommandQueue()!, count = 1920 * 1080
let buffers = (0..<3).map { _ in device.makeBuffer(length: count * 8, options: .storageModeShared)! }
let folder = CommandLine.arguments.dropFirst().first
print("GPU ms per 1920 x 1080 frame, fastest of 30. Primary rays only, no shading.")
for dimension in 3...5 {
    let options = MTLCompileOptions(); options.preprocessorMacros = ["DIM": NSNumber(value: dimension)]
    let library = try! device.makeLibrary(source: source, options: options)
    let pipelines = ["march", "solve", "walk"].map { try! device.makeComputePipelineState(function: library.makeFunction(name: $0)!) }
    for (view, distance) in [("whole shape", Float(4.2)), ("close-up", Float(2.25))] { for levels in [1, 3, 5] {
        var s = scene(levels: levels, dimension: dimension, distance: distance), best = [Double](repeating: 1e9, count: 3)
        for _ in 0..<30 { for k in 0..<3 {
            let command = queue.makeCommandBuffer()!, encoder = command.makeComputeCommandEncoder()!
            encoder.setComputePipelineState(pipelines[k]); encoder.setBytes(&s, length: MemoryLayout<Scene>.stride, index: 0); encoder.setBuffer(buffers[k], offset: 0, index: 1)
            encoder.dispatchThreads(MTLSize(width: 1920, height: 1080, depth: 1), threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
            encoder.endEncoding(); command.commit(); command.waitUntilCompleted()
            best[k] = min(best[k], (command.gpuEndTime - command.gpuStartTime) * 1000)
        } }
        let p = buffers.map { $0.contents().bindMemory(to: SIMD2<Float>.self, capacity: count) }, a = p[0], b = p[2]
        var steps = SIMD3<Double>(), hits = 0, onlyMarch = 0, onlyWalk = 0, apart = 0, differs = 0
        for i in 0..<count {
            steps += SIMD3(Double(a[i].y), Double(p[1][i].y), Double(b[i].y))
            if b[i].x > 0 { hits += 1 }
            if a[i].x > 0 && b[i].x < 0 { onlyMarch += 1 }
            if a[i].x < 0 && b[i].x > 0 { onlyWalk += 1 }
            if a[i].x > 0 && b[i].x > 0 && abs(a[i].x - b[i].x) > 0.01 * b[i].x { apart += 1 }
            if abs(p[1][i].x - b[i].x) > 1e-3 { differs += 1 }
        }
        let percent = { (n: Int) in 100 * Double(n) / Double(count) }, n = Double(count)
        print(String(format: "%dD %@, %d levels: march %5.2f ms (%4.1f)  solve %5.2f (%3.1f)  walk %5.2f (%3.1f)  march/walk %4.2fx  hits %4.1f%%  only march %.2f%%, only walk %.3f%%, apart %.2f%%, walk differs from solve %.3f%%",
                     dimension, view, levels, best[0], steps.x / n, best[1], steps.y / n, best[2], steps.z / n, best[0] / best[2], percent(hits), percent(onlyMarch), percent(onlyWalk), percent(apart), percent(differs)))
        if let folder, levels == 5 {
            for (name, p) in [("march", a), ("walk", b)] {
                let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1920, pixelsHigh: 1080, bitsPerSample: 8, samplesPerPixel: 1, hasAlpha: false, isPlanar: false, colorSpaceName: .deviceWhite, bytesPerRow: 1920, bitsPerPixel: 8)!
                for y in 1..<1079 { for x in 1..<1919 { let i = y * 1920 + x, t = p[i].x
                    guard t > 0 else { continue }
                    let dx = p[i + 1].x - t, dy = p[i + 1920].x - t, e = s.pixel * t
                    let n = simd_normalize(SIMD3<Float>(-dx, dy, e)); image.bitmapData![i] = UInt8(max(0, min(1, 0.15 + 0.85 * simd_dot(n, simd_normalize(SIMD3(0.4, 0.5, 0.75))))) * 255) } }
                try! image.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(folder)/\(name)-\(dimension)d-\(view.prefix(5)).png"))
            }
        }
    } }
}
