// Run from the repository root with a Metal-capable local Mac:
// CLANG_MODULE_CACHE_PATH=/tmp/threshold-raymarch-probe-cache swift Scripts/probe_raymarch_contracts.swift
// Diagnostic probe, not an all-controls pass/fail gate. Extracts the production
// step helpers and uses independent analytic SDFs.
// estimator: 0=exact, 1=conservative half-distance, 2=10% overestimate (invalid bound).
// shape: 0=sphere, 1=box, 2=union of two small spheres.
// algorithm: 0=conservative baseline, 1=relaxed 1.6, 2=smart cap 1.6, 3=smart cap 2.8.
// Compares algorithms against conservative stepping using the SAME estimator.
import Foundation
import Metal
let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let source = try String(contentsOf: root.appendingPathComponent("Threshold/Rendering/Shaders/Rendering/SceneRaymarch.h"), encoding: .utf8)
func section(_ start: String, _ end: String) -> String {
    let a = source.range(of: start)!.lowerBound
    let b = source.range(of: end, range: a..<source.endIndex)!.lowerBound
    return String(source[a..<b])
}
let helpers = section("FORCE_INLINE bool relaxedStepUpdate", "// ── DE MARCH PROFILE") + section("FORCE_INLINE bool smartStepUpdate", "// Raymarch that")
let metal = """
#include <metal_stdlib>
using namespace metal;
#define FORCE_INLINE inline
#define UNLIKELY(x) (x)
\(helpers)
float sdf(float3 p, uint shape) {
    if (shape == 0) return length(p)-1.0f;
    if (shape == 1) {
        float3 q = abs(p)-float3(0.75f);
        return length(max(q,0.0f))+min(max(q.x,max(q.y,q.z)),0.0f);
    }
    return min(length(p-float3(-0.55f,0,0))-0.32f,
               length(p-float3(0.55f,0,0))-0.12f);
}
kernel void check(device float4* output [[buffer(0)]], uint id [[thread_position_in_grid]]) {
    uint pixel = id % 4096;
    uint config = id / 4096;
    uint algo = config % 4;
    uint shape = (config / 4) % 3;
    uint estimator = config / 12;
    float factor = estimator == 0 ? 1.0f : (estimator == 1 ? 0.5f : 1.1f);
    float2 uv = (float2(pixel % 64, pixel / 64)+0.5f)/64.0f*2.0f-1.0f;
    float3 ro = float3(0,0,-3);
    float3 rd = normalize(float3(uv * 0.65f,1));
    float t = 0, prevH = 0, stepLen = 0, omega = 1.6f;
    bool gaveUp = false;
    uint failures = 0, steps = 0;
    float hit = -1;
    for (; steps < 512 && t < 12; ++steps) {
        float h = sdf(ro + rd*t,shape)*factor;
        bool fail = false;
        if (algo == 0) stepLen = h;
        else if (algo == 1) fail = relaxedStepUpdate(h,omega,prevH,stepLen);
        else fail = smartStepUpdate(h,algo == 2 ? 1.6f : 2.8f,gaveUp,prevH,stepLen);
        if (fail) failures++;
        if (!fail && h < 0.00001f) { hit = t; break; }
        t += stepLen;
    }
    output[id] = float4(hit,steps,failures,0);
}
"""
guard let device = MTLCreateSystemDefaultDevice() else { fatalError("No Metal device") }
let lib = try device.makeLibrary(source: metal, options: nil)
let pipeline = try device.makeComputePipelineState(function: lib.makeFunction(name: "check")!)
let count = 4096 * 36
let output = device.makeBuffer(length: count * MemoryLayout<SIMD4<Float>>.stride, options: .storageModeShared)!
let cb = device.makeCommandQueue()!.makeCommandBuffer()!
let encoder = cb.makeComputeCommandEncoder()!
encoder.setComputePipelineState(pipeline)
encoder.setBuffer(output, offset: 0, index: 0)
encoder.dispatchThreads(MTLSize(width: count,height:1,depth:1), threadsPerThreadgroup: MTLSize(width:pipeline.threadExecutionWidth,height:1,depth:1))
encoder.endEncoding(); cb.commit(); cb.waitUntilCompleted()
guard cb.status == .completed else { fatalError(String(describing: cb.error)) }
let data = output.contents().bindMemory(to: SIMD4<Float>.self, capacity: count)
print("GPU: \(device.name); actual production step helpers; 4096 rays per shape/configuration; fixed camera/geometry/budget/threshold")
print("estimator,shape,algorithm,hit_pixels,hit_mismatches,depth_errors_gt_0.001,max_depth_error,mean_steps")
for estimator in 0..<3 {
    for shape in 0..<3 {
        let referenceBase = ((estimator*3+shape)*4)*4096
        for algo in 0..<4 {
            let base = referenceBase + algo*4096
            var hits=0, mismatch=0, depthErrors=0
            var maxError:Float=0, sum:Float=0
            for i in 0..<4096 {
                let ref=data[referenceBase+i], v=data[base+i]
                sum += v.y
                if v.x >= 0 { hits += 1 }
                if (v.x >= 0) != (ref.x >= 0) { mismatch += 1 }
                if v.x >= 0 && ref.x >= 0 {
                    let e=abs(v.x-ref.x); maxError=max(maxError,e)
                    if e > 0.001 { depthErrors += 1 }
                }
            }
            print("\(estimator),\(shape),\(algo),\(hits),\(mismatch),\(depthErrors),\(maxError),\(sum/4096)")
        }
    }
}
