// Run from the repository root with swift Scripts/check_kleinian_clearance.swift.
// A Space Ring Odyssey has an off-axis ring that a terminal-only DE can skip.
import Foundation
import Metal

let formula = try String(contentsOfFile: "Threshold/Formulas/Kleinian/Kleinian.h", encoding: .utf8)
let source = """
#include <metal_stdlib>
using namespace metal;
#define FORCE_INLINE inline
struct FormulaParams { float params[16]; };
struct OrbitData { float trap; int trapIteration; float3 trapPosition, finalP; int iterationsUsed; };
bool hasRot1Precomputed(FormulaParams fp) { return fp.params[15] != 0; }
\(formula)
kernel void sampleRing(device float2 *out [[buffer(0)]], uint i [[thread_position_in_grid]]) {
    FormulaParams fp = {{-0.039576516f, -0.06265694f, -0.20706588f, 0.69f,
                         -1.0201464f, -0.95993775f, 1.0054224f, 0.84f}};
    // An identity matrix exercises the rotation branch at the same two points.
    fp.params[14] = 1.0f;  // Hole Guard on, as in A Space Ring Odyssey
    fp.params[15] = float(i / 2);
    float3 p = float3(-2.619661f + float(i % 2)*0.7f, -1.7233387f, -0.39739055f);
    OrbitData orbit;
    out[i] = float2(DE_Kleinian_Dist(p, fp, float3x3(1.0f), 8),
                    DE_Kleinian(p, fp, float3x3(1.0f), 8, 8, orbit));
}
"""
guard let device = MTLCreateSystemDefaultDevice(),
      let queue = device.makeCommandQueue(), let command = queue.makeCommandBuffer(),
      let encoder = command.makeComputeCommandEncoder(),
      let output = device.makeBuffer(length: 4 * MemoryLayout<SIMD2<Float>>.stride, options: .storageModeShared)
else { fatalError("A Metal device is required") }
let library = try device.makeLibrary(source: source, options: nil)
let pipeline = try device.makeComputePipelineState(function: library.makeFunction(name: "sampleRing")!)
encoder.setComputePipelineState(pipeline)
encoder.setBuffer(output, offset: 0, index: 0)
encoder.dispatchThreads(MTLSize(width: 4, height: 1, depth: 1),
                        threadsPerThreadgroup: MTLSize(width: 2, height: 1, depth: 1))
encoder.endEncoding()
command.commit()
command.waitUntilCompleted()
if let error = command.error { throw error }
let samples = output.contents().assumingMemoryBound(to: SIMD2<Float>.self)
for i in 0..<4 {
    precondition(abs(samples[i].x - samples[i].y) < 1e-5, "Orbit and distance paths disagree")
    precondition(abs(samples[i].x - samples[i % 2].x) < 1e-5, "Identity rotation changed clearance")
}
// Nearest folded radius at this point is 0.612025 in input units.
precondition(abs(samples[0].x - 0.5 * 0.612025) < 1e-4, "Expected the calibrated half-radius step")
precondition(samples[1].x < 0, "Expected a point inside the secondary ring")
precondition(samples[0].x > 0 && samples[0].x < 0.7, "March can skip the secondary ring")
print("Kleinian clearance", samples[0].x, "inside", samples[1].x)
