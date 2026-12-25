// Runs the app's own transform code and searches for steps that move a point further than the
// distance they were sized for. Usage: swift Proofs/Experiments/transform_steps.swift <repo root>
import Foundation
import Metal
let root = CommandLine.arguments[1]
let lines = try! String(contentsOfFile: root + "/Threshold/Rendering/Shaders/Common/FractalCommon.h", encoding: .utf8).components(separatedBy: "\n")
let first = lines.firstIndex { $0.contains("FORCE_INLINE float3 warpAxisNorm") }!
let last = lines.firstIndex { $0.contains("FORCE_INLINE int warpOpSlots") }!
// warpedDistance itself, which sits a little further down.
let stepStart = lines.firstIndex { $0.contains("FORCE_INLINE float warpedDistance(") }!
let stepEnd = lines[stepStart...].firstIndex { $0 == "}" }!
let defines = try! String(contentsOfFile: root + "/Threshold/Rendering/ShaderTypes.h", encoding: .utf8).components(separatedBy: "\n").filter { $0.hasPrefix("#define kSpaceWarp") }.joined(separator: "\n")
let source = """
#include <metal_stdlib>
using namespace metal;
#define FORCE_INLINE static inline __attribute__((always_inline))
#define WARP_HAS(k) true
\(defines)
constant int FC_WARP_TYPE_MASK [[function_constant(0)]];
constant int FC_WARP_TYPE_MASK_V = -1;
struct SpaceWarpOp { int type; float strength, p1, p2, axisX, axisY, axisZ; int groupControl; };
\(lines[first..<last].joined(separator: "\n"))
\(lines[stepStart...stepEnd].joined(separator: "\n"))
struct Out { float ratio, d, step; packed_float3 x; float share; };
static float rnd(thread uint& s) { s ^= s << 13; s ^= s >> 17; s ^= s << 5; return float(s >> 8) / 16777216.0f; }
static float3 cube(thread uint& s) { float a = rnd(s), b = rnd(s), c = rnd(s); return 2.0f * float3(a, b, c) - 1.0f; }
// The proven rules of Proofs/ThresholdProofs/Transforms.lean, as a step for the distance d.
static float foldFactor(float r, SpaceWarpOp op) { return max(1.0f, op.p2 / max(r * r, op.p1)); }
static float provenStep(float3 x, float d, SpaceWarpOp op, float usual) {
    float3 n = float3(op.axisX, op.axisY, op.axisZ);
    switch (op.type) {
        case 1: { float k = 1.0f + 1.5f * op.strength * abs(dot(x, n)); return d / sqrt(1.0f + k * k); }
        case 4: case 8: {
            float r = op.type == 4 ? length(x) : length(x - n * dot(x, n)), lo = 0.0f, hi = d;
            for (int i = 0; i < 24; ++i) { float m = 0.5f * (lo + hi);
                if (sqrt(foldFactor(r, op) * foldFactor(max(r - m, 0.0f), op)) * m <= d) lo = m; else hi = m; }
            return lo; }
        case 22: { float r = length(x), R = op.p1, a = 1.5f * abs(op.strength) * (M_PI_F / 180.0f) / R;
            return max(min(d, r - R), d / (1.0f + a * min(length(cross(n, x)), R))); }
        case 25: { float s = op.strength; return d / (s > 0.0f ? max(1.0f + s / 3.0f, abs(1.0f - s)) : 1.0f - s); }
        default: return usual;
    }
}
static float ratio(float3 x, float3 dir, float d, SpaceWarpOp op, float originDE, bool proven, thread float& step) {
    SpaceTransform i; i.point = x; i.deScale = 1.0f;
    SpaceTransform w = transformWarpOp(i, float3(0.0f), originDE, op, op);
    step = warpedDistance(d, w);
    if (proven) step = provenStep(x, d, op, step);
    SpaceTransform j; j.point = x + normalize(dir) * step; j.deScale = 1.0f;
    float r = length(transformWarpOp(j, float3(0.0f), originDE, op, op).point - w.point) / d;
    return isfinite(r) ? r : 0.0f;
}
kernel void search(constant SpaceWarpOp& op [[buffer(0)]], constant float& originDE [[buffer(1)]],
                   device Out* out [[buffer(2)]], constant bool& proven [[buffer(3)]], uint id [[thread_position_in_grid]]) {
    uint s = (id + 1) * 2654435769u; for (int k = 0; k < 8; ++k) rnd(s);
    float3 x = 3.0f * cube(s), dir = cube(s) + 1e-3f; float d = exp(mix(log(0.02f), log(1.0f), rnd(s)));
    float usual, mine; ratio(x, dir, d, op, originDE, false, usual); ratio(x, dir, d, op, originDE, true, mine); float share = mine / usual;
    float st, best = ratio(x, dir, d, op, originDE, proven, st), h = 1.0f;
    for (int k = 0; k < 300; ++k) {
        float3 a = x + h * cube(s), b = dir + 2.0f * h * cube(s); float e = clamp(d * exp(h * (2.0f * rnd(s) - 1.0f)), 0.02f, 1.0f), t;
        if (length(b) < 1e-3f || length(a) > 5.2f) continue;
        float r = ratio(a, b, e, op, originDE, proven, t);
        if (r > best) { best = r; x = a; dir = normalize(b); d = e; st = t; h = min(h * 1.4f, 1.0f); } else h *= 0.97f;
    }
    out[id] = { best, d, st, x, share };
}
"""
let device = MTLCreateSystemDefaultDevice()!, queue = device.makeCommandQueue()!
let library = try! device.makeLibrary(source: source, options: nil)
let pipeline = try! device.makeComputePipelineState(function: library.makeFunction(name: "search", constantValues: MTLFunctionConstantValues()))
struct Op { var type: Int32, strength: Float, p1: Float, p2: Float, x: Float, y: Float, z: Float, group: Int32 = 0 }
struct Out { var ratio: Float, d: Float, step: Float, x: Float, y: Float, z: Float, share: Float }
let pi = Float.pi, half = pi / 8, chord = sinf(half) / half
let cases: [(String, Op, Float)] = [
 ("0 Twist", Op(type: 0, strength: 0.6, p1: 0, p2: 1, x: 0, y: 1, z: 0), 0),
 ("1 Bend", Op(type: 1, strength: 0.6, p1: 0, p2: 0, x: 0, y: 1, z: 0), 0),
 ("2 Mirror", Op(type: 2, strength: 1, p1: 0, p2: 0, x: 1, y: 1, z: 1), 0),
 ("2 Mirror, half", Op(type: 2, strength: 0.5, p1: 0, p2: 0, x: 1, y: 1, z: 1), 0),
 ("3 Box Fold", Op(type: 3, strength: 1, p1: 0, p2: 0, x: 1, y: 1, z: 1), 0),
 ("3 Box Fold, hall", Op(type: 3, strength: 1, p1: 0, p2: 1, x: 1, y: 1, z: 1), 0),
 ("4 Sphere Fold", Op(type: 4, strength: 1, p1: 0.25, p2: 1, x: 0, y: 0, z: 0), 0),
 ("5 Inversion", Op(type: 5, strength: 1, p1: 1, p2: 0, x: 0, y: 0, z: 0), 0),
 ("6 Kaleidoscope", Op(type: 6, strength: 1, p1: pi / 6, p2: 0, x: 0, y: 1, z: 0), 0),
 ("6 Kaleido, spun", Op(type: 6, strength: 1, p1: pi / 6, p2: 0.4, x: 0, y: 1, z: 0), 0),
 ("7 Ripple", Op(type: 7, strength: 0.3, p1: 3, p2: 0, x: 0, y: 1, z: 0), 0),
 ("8 Tube Fold", Op(type: 8, strength: 1, p1: 0.25, p2: 1, x: 0, y: 1, z: 0), 0),
 ("9 Shells", Op(type: 9, strength: 1, p1: 1, p2: 0, x: 0, y: 0, z: 0), 0),
 ("9 Shells, offset", Op(type: 9, strength: 1, p1: 1, p2: 0.3, x: 0, y: 0, z: 0), 0),
 ("10 Scale Repeat", Op(type: 10, strength: 1, p1: log(2), p2: 0, x: 0, y: 0, z: 0), 0),
 ("11 Coxeter {4,3}", Op(type: 11, strength: 1, p1: -cosf(pi/4), p2: sinf(pi/4), x: -0.5 / sinf(pi/4), y: sqrtf(0.5), z: 0), 0),
 ("11 Coxeter hyperb.", Op(type: 11, strength: 1, p1: -cosf(pi/5), p2: sinf(pi/5), x: 1.5, y: -sqrtf(1.25), z: 0), 0),
 ("12 Plane Fold", Op(type: 12, strength: 1, p1: 0.3, p2: 0, x: 0, y: 1, z: 0), 0),
 ("13 Menger Fold", Op(type: 13, strength: 1, p1: 0, p2: 0, x: 0, y: 0, z: 0), 0),
 ("14 Tiling", Op(type: 14, strength: 1, p1: 0, p2: 0, x: 2, y: 2, z: 2), 0),
 ("14 Tiling, mirrored", Op(type: 14, strength: 1, p1: 0, p2: 1, x: 2, y: 2, z: 2), 0),
 ("15 Scale", Op(type: 15, strength: 2, p1: 0, p2: 0, x: 0, y: 0, z: 0), 0),
 ("16 Offset Fold", Op(type: 16, strength: 1, p1: 0, p2: 0, x: 0.3, y: 0.2, z: 0.1), 0),
 ("17 Mandelbox Step", Op(type: 17, strength: 2, p1: 1, p2: 0.25, x: 1, y: 0, z: 0), 0),
 ("19 Compr. Shells", Op(type: 19, strength: 0.5, p1: 1.5, p2: 0.12, x: 0.5, y: 3, z: 0), 0),
 ("20 Rotate", Op(type: 20, strength: 30, p1: cosf(pi/6), p2: sinf(pi/6), x: 0, y: 1, z: 0), 0),
 ("21 Move", Op(type: 21, strength: 1, p1: 0, p2: 0, x: 1, y: 0, z: 0), 0),
 ("22 Vortex", Op(type: 22, strength: 180, p1: 2, p2: 0, x: 0, y: 1, z: 0), 0),
 ("23 Spiral Repeat", Op(type: 23, strength: 30, p1: log(2), p2: 0, x: 0, y: 1, z: 0), 0),
 ("24 Julia Step x1", Op(type: 24, strength: 1, p1: -0.4, p2: 0.6, x: 0, y: 0, z: 0), 0),
 ("25 Pinch", Op(type: 25, strength: 0.8, p1: 2, p2: 0, x: 0, y: 0, z: 0), 0),
 ("25 Bulge", Op(type: 25, strength: -0.8, p1: 2, p2: 0, x: 0, y: 0, z: 0), 0),
 ("26 Helical Repeat", Op(type: 26, strength: 30, p1: 1, p2: 1, x: 0, y: 0, z: 0), 0),
 ("27 Mandelbulb Step", Op(type: 27, strength: 8, p1: 4, p2: 1, x: 0, y: 0, z: 0), 0),
 ("28 Ring Wrap", Op(type: 28, strength: 2, p1: pi / 4, p2: 2 / (chord * chord), x: 0, y: 1, z: 0), 0),
 ("29 4D Rotate", Op(type: 29, strength: 60, p1: 1, p2: 0.5, x: 0, y: 1, z: 0), 1),
 ("30 Mobius", Op(type: 30, strength: 0.5, p1: 1, p2: 0, x: 0, y: 2, z: 0), 0)]
let n = 16384, buffer = device.makeBuffer(length: n * MemoryLayout<Out>.stride)!
func run(_ op: Op, _ originDE: Float, _ proven: Bool) -> [Out] {
    var op = op, de = originDE, proven = proven
    let command = queue.makeCommandBuffer()!, encoder = command.makeComputeCommandEncoder()!
    encoder.setComputePipelineState(pipeline); encoder.setBytes(&op, length: 32, index: 0); encoder.setBytes(&de, length: 4, index: 1)
    encoder.setBuffer(buffer, offset: 0, index: 2); encoder.setBytes(&proven, length: 1, index: 3)
    encoder.dispatchThreads(MTLSize(width: n, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 64, height: 1, depth: 1))
    encoder.endEncoding(); command.commit(); command.waitUntilCompleted()
    return Array(UnsafeBufferPointer(start: buffer.contents().bindMemory(to: Out.self, capacity: n), count: n))
}
for (name, op, originDE) in cases {
    let now = run(op, originDE, false).map(\.ratio).max()!
    var line = name.padding(toLength: 20, withPad: " ", startingAt: 0) + String(format: "app's step: worst %8.3f %@", now, now > 1.01 ? "can overshoot" : "safe")
    if [1, 4, 8, 22, 25].contains(op.type) {
        let r = run(op, originDE, true)
        line += String(format: "   proven rule: worst %.3f, median step %.2f of the app's", r.map(\.ratio).max()!, r.map(\.share).sorted()[n / 2])
    }
    print(line)
}
