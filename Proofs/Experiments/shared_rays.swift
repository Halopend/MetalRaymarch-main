// Shared rays on the GPU, for a shape that has to be marched: the Mandelbox with its usual estimate.
// A block of pixels marches as one ray while the clear ball is wide enough for all of them
// (Clear.of_neighbour), then smaller blocks go on from there, then single pixels.
// Each loop can also stop early, near the shape and far from it (near_stop, far_stop).
//   swift Proofs/Experiments/shared_rays.swift [picture folder]
import AppKit
import Metal
import simd

let source = """
#include <metal_stdlib>
using namespace metal;
struct Scene { float4 eye, right, up, forward; float scale, inner, bailout, pixel, head, margin, far; int iterations, near; uint2 size; };
struct Pass { uint block, parent; };   // pixels per side of this pass's block and of the one before; parent 0 = none
constant float kFar = 60.0f;
// `need`: below this the caller stops the ray, whatever the exact value.
static float estimate(float3 p, float need, constant Scene& s, thread float& work) {
    const float feedback = length(p) / (abs(s.scale) - 1.0f), enough = s.far > 0 ? s.bailout + (s.bailout + feedback) / s.far : 50.0f * s.bailout;
    float3 x = p; float w = 1.0f, e = length(p) - s.bailout;
    for (int i = 0; i < s.iterations; ++i) {
        x = 2.0f * clamp(x, -1.0f, 1.0f) - x;
        float c = max(1.0f, 1.0f / max(dot(x, x), s.inner));
        x = s.scale * c * x + p; w = abs(s.scale) * c * w + 1.0f; ++work;
        float r = length(x); e = max(e, (r - s.bailout) / w);
        if (r > enough) break;
        if (s.near && e < need && r + feedback < need * w) break;   // the ceiling is below `need`
    }
    return e;
}
static float3 direction(float2 pixel, constant Scene& s) {
    float2 p = (pixel - 0.5f * float2(s.size)) * s.pixel;
    return normalize(s.forward.xyz + p.x * s.right.xyz - p.y * s.up.xyz);
}
// `out`: how far every ray of the block is clear, and the work done. `in`: the pass before.
kernel void blocks(constant Scene& s [[buffer(0)]], constant Pass& pass [[buffer(1)]], device const float2* in [[buffer(2)]],
                   device float2* out [[buffer(3)]], uint2 id [[thread_position_in_grid]]) {
    const uint wide = (s.size.x + pass.block - 1) / pass.block;
    float t = 0, work = 0;
    if (pass.parent) { uint2 q = id * pass.block / pass.parent; t = in[q.y * ((s.size.x + pass.parent - 1) / pass.parent) + q.x].x; }
    const float3 rd = direction((float2(id) + 0.5f) * float(pass.block), s);
    const float spread = 0.7072f * float(pass.block) * s.pixel;   // no ray of the block is further than spread * t away
    for (int i = 0; i < 300 && t < kFar; ++i) {
        float gap = spread * t, e = estimate(s.eye.xyz + t * rd, s.margin * gap, s, work);
        if (e < s.margin * gap) break;
        t += e - gap;
    }
    out[id.y * wide + id.x] = float2(t, work);
}
kernel void pixels(constant Scene& s [[buffer(0)]], constant Pass& pass [[buffer(1)]], device const float2* in [[buffer(2)]],
                   device float2* out [[buffer(3)]], uint2 id [[thread_position_in_grid]]) {
    float t = s.head, work = 0; bool hit = false;
    if (pass.parent) { uint2 q = id / pass.parent; t = in[q.y * ((s.size.x + pass.parent - 1) / pass.parent) + q.x].x; }
    const float3 rd = direction(float2(id) + 0.5f, s);
    for (int i = 0; i < 400 && t < kFar; ++i) {
        float e = estimate(s.eye.xyz + t * rd, 0.5f * s.pixel * t, s, work);
        if (e < 0.5f * s.pixel * t) { hit = true; break; }
        t += e;
    }
    out[id.y * s.size.x + id.x] = float2(hit ? t : -1.0f, work);
}
"""
struct Scene { var eye = SIMD4<Float>(), right = SIMD4<Float>(), up = SIMD4<Float>(), forward = SIMD4<Float>()
    var scale: Float, inner: Float, bailout: Float, pixel: Float = 2 * tan(0.47) / 1080, head: Float = 0, margin: Float = 3, far: Float = 0, iterations: Int32 = 12, near: Int32 = 0, size = SIMD2<UInt32>(1920, 1080) }
struct Pass { var block: UInt32, parent: UInt32 }
let device = MTLCreateSystemDefaultDevice()!, queue = device.makeCommandQueue()!, count = 1920 * 1080
let library = try! device.makeLibrary(source: source, options: nil)
let blocks = try! device.makeComputePipelineState(function: library.makeFunction(name: "blocks")!), pixels = try! device.makeComputePipelineState(function: library.makeFunction(name: "pixels")!)
let buffers = (0..<6).map { _ in device.makeBuffer(length: count * 8, options: .storageModeShared)! }
/// Runs the block sizes in order, then every pixel. Returns ms and iterations per pixel; the picture is in `target`.
func render(_ scene: Scene, _ sizes: [UInt32], into target: MTLBuffer) -> (Double, Double) {
    var s = scene
    let command = queue.makeCommandBuffer()!, encoder = command.makeComputeCommandEncoder()!
    encoder.setBytes(&s, length: MemoryLayout<Scene>.stride, index: 0)
    var before: UInt32 = 0
    for (i, block) in (sizes + [1]).enumerated() {
        var pass = Pass(block: block, parent: before)
        encoder.setComputePipelineState(block == 1 ? pixels : blocks)
        encoder.setBytes(&pass, length: 8, index: 1); encoder.setBuffer(buffers[max(i - 1, 0)], offset: 0, index: 2)
        encoder.setBuffer(block == 1 ? target : buffers[i], offset: 0, index: 3)
        encoder.dispatchThreads(MTLSize(width: Int((1920 + block - 1) / block), height: Int((1080 + block - 1) / block), depth: 1), threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
        before = block
    }
    encoder.endEncoding(); command.commit(); command.waitUntilCompleted()
    var work = 0.0
    for (i, block) in (sizes + [1]).enumerated() {
        let n = Int((1920 + block - 1) / block) * Int((1080 + block - 1) / block), p = (block == 1 ? target : buffers[i]).contents().bindMemory(to: SIMD2<Float>.self, capacity: n)
        for k in 0..<n { work += Double(p[k].y) }
    }
    return ((command.gpuEndTime - command.gpuStartTime) * 1000, work / Double(count))
}
let views: [(String, Scene, SIMD3<Float>, SIMD3<Float>)] = [
    ("scale 2, whole", Scene(scale: 2, inner: 0.25, bailout: 12), SIMD3(9, 7, 13), .zero), ("scale 2, close", Scene(scale: 2, inner: 0.25, bailout: 12), SIMD3(3.2, 2.6, 7.4), SIMD3(1.5, 1, 0)),
    ("scale 3, whole", Scene(scale: 3, inner: 0.25, bailout: 8), SIMD3(4.5, 3.5, 6.5), .zero), ("scale 3, close", Scene(scale: 3, inner: 0.25, bailout: 8), SIMD3(1.6, 1.4, 3.3), SIMD3(0.8, 0.6, 0)),
    ("scale -1.5, whole", Scene(scale: -1.5, inner: 0.25, bailout: 12), SIMD3(6, 5, 9), .zero), ("scale -1.5, close", Scene(scale: -1.5, inner: 0.25, bailout: 12), SIMD3(1.5, 1.2, 4), .zero)]
let ways: [(String, [UInt32], Int32, Float)] = [("alone", [], 0, 0), ("alone near", [], 1, 0), ("alone near+far", [], 1, 0.1), ("shared", [16, 4, 2], 0, 0), ("shared near", [16, 4, 2], 1, 0), ("shared near+far", [16, 4, 2], 1, 0.1)]
let folder = CommandLine.arguments.dropFirst().first, reference = device.makeBuffer(length: count * 8, options: .storageModeShared)!, target = device.makeBuffer(length: count * 8, options: .storageModeShared)!
setvbuf(stdout, nil, _IOLBF, 0)
print("GPU ms per 1920 x 1080 frame, fastest of 4; Mandelbox iterations per pixel; % of pixels vanished/appeared/nearer/further by over 1%")
for iterations in [12, 24] as [Int32] { for (name, base, eye, look) in views {
    var s = base; s.iterations = iterations
    let f = simd_normalize(look - eye), r = simd_normalize(simd_cross(f, SIMD3(0, 1, 0))), u = simd_cross(r, f)
    s.eye = SIMD4(eye, 0); s.forward = SIMD4(f, 0); s.right = SIMD4(r, 0); s.up = SIMD4(u, 0)
    _ = render(s, [], into: reference)
    let a = reference.contents().bindMemory(to: SIMD2<Float>.self, capacity: count), b = target.contents().bindMemory(to: SIMD2<Float>.self, capacity: count)
    func changed() -> Double { var n = 0; for i in 0..<count where (a[i].x > 0) != (b[i].x > 0) || (a[i].x > 0 && abs(a[i].x - b[i].x) > 0.01 * a[i].x) { n += 1 }; return 100 * Double(n) / Double(count) }
    // Of the changed pixels: surface that vanished, surface that appeared, moved nearer, moved further.
    func split() -> String { var n = [0, 0, 0, 0]; for i in 0..<count { let x = a[i].x, y = b[i].x
        if x > 0 && y < 0 { n[0] += 1 } else if x < 0 && y > 0 { n[1] += 1 } else if x > 0 && y < 0.99 * x { n[2] += 1 } else if x > 0 && y > 1.01 * x { n[3] += 1 } }
        return n.map { String(format: "%.2f", 100 * Double($0) / Double(count)) }.joined(separator: "/") }
    // Control: every ray alone, started a hair further along. What it changes is the shape's own noise.
    var control = s; control.head = 1e-3; _ = render(control, [], into: target); let noise = changed()
    var line = "\(iterations) " + name.padding(toLength: 18, withPad: " ", startingAt: 0) + String(format: "hits %3.0f%%, noise %.2f%% |", 100 * Double((0..<count).filter { a[$0].x > 0 }.count) / Double(count), noise), alone = 0.0
    for (label, sizes, near, far) in ways {
        s.near = near; s.far = far
        var best = 1e9, work = 0.0
        for _ in 0..<4 { let (ms, w) = render(s, sizes, into: target); best = min(best, ms); work = w }
        if sizes.isEmpty { alone = best }
        line += String(format: "\n    %@ %.2f ms %.2fx, %.0f it, %@", label, best, alone / best, work, split())
        if let folder, iterations == 24 && (label == "alone" || label == "shared near+far") {
            let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1920, pixelsHigh: 1080, bitsPerSample: 8, samplesPerPixel: 1, hasAlpha: false, isPlanar: false, colorSpaceName: .deviceWhite, bytesPerRow: 1920, bitsPerPixel: 8)!
            for y in 0..<1079 { for x in 0..<1919 { let i = y * 1920 + x, t = b[i].x
                guard t > 0 else { continue }
                let n = simd_normalize(SIMD3<Float>(t - b[i + 1].x, t - b[i + 1920].x, s.pixel * t)); image.bitmapData![i] = UInt8(max(0, min(1, 0.15 + 0.85 * simd_dot(n, simd_normalize(SIMD3(0.4, 0.5, 0.75))))) * 255) } }
            try! image.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(folder)/\(name) \(label).png"))
        }
    }
    print(line)
} }
