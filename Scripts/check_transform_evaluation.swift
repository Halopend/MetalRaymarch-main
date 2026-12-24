// Run from the repository root:
// CLANG_MODULE_CACHE_PATH=/tmp/threshold-module-cache swift Scripts/check_transform_evaluation.swift
// Add --benchmark for GPU timings; --baseline-shader /path/to/FractalCommon.h
// compares the actual previous combined/runtime implementation with this one.
// GPU numerical regression: compare the combined evaluator with the independent
// legacy point/DE functions, including repeated non-unit derivative recurrence.
import Foundation
import Metal

func require(_ condition: Bool, _ message: String) throws {
    if !condition { throw NSError(domain: "TransformEvaluation", code: 1,
                                 userInfo: [NSLocalizedDescriptionKey: message]) }
}
let baselineIndex = CommandLine.arguments.firstIndex(of: "--baseline-shader")
if let index = baselineIndex {
    try require(index + 1 < CommandLine.arguments.count, "--baseline-shader requires a file path")
}
let baselineShader = try baselineIndex.map { try String(contentsOfFile: CommandLine.arguments[$0 + 1], encoding: .utf8) }
let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let shader = try String(contentsOf: root.appendingPathComponent("Threshold/Rendering/Shaders/Common/FractalCommon.h"), encoding: .utf8)
let header = try String(contentsOf: root.appendingPathComponent("Threshold/Rendering/ShaderTypes.h"), encoding: .utf8)
let config = try String(contentsOf: root.appendingPathComponent("Threshold/Rendering/Shaders/Common/ShaderConfig.h"), encoding: .utf8)
let maskStart = config.range(of: "constant int FC_WARP_TYPE_MASK ")!.lowerBound
let maskEnd = config.range(of: "#define WARP_HAS_GROUPS WARP_HAS(kWarpTypeMaskGroupBit)")!.upperBound
// This standalone library has a single function constant. An empty specialization
// exercises the production fallback with all transform kinds and groups available.
let warpMaskConfig = """
#define FCIndexWarpTypeMask 0
// The standalone parity kernels exercise the generic, uniform-driven stack.
#define bakedWarpOp(table, index) ((table)[(index)])
#define bakedWarpCount(count) (count)
// The words the stack walkers test to choose the baked walk (op 0's group
// word and the op count). Left undefined, the walkers take the dynamic loop;
// the baked-walk pipeline below defines them so the same states run through
// the literal-index walk. Only their being defined is read here: the ops and
// the count still come from the buffers.
constant uint FC_UNIFORM_WORD_251 [[function_constant(251)]];
constant uint FC_UNIFORM_WORD_308 [[function_constant(308)]];
""" + "\n" + config[maskStart..<maskEnd]
let opEnd = header.range(of: "} SpaceWarpOp;")!.upperBound
let definitionsStart = header.range(of: "#define kMaxSpaceWarpOps ")!.lowerBound
let start = shader.range(of: "FORCE_INLINE float3 warpAxisNorm")!.lowerBound
let end = shader.range(of: "// The deconstructed Mandelbox")!.lowerBound
let builtInCount = 31
let sampledKinds = builtInCount + 2 // Include two unknown identity adapters.
let source = """
#include <metal_stdlib>
using namespace metal;
#define FORCE_INLINE inline __attribute__((always_inline))
\(warpMaskConfig)
\(header[definitionsStart..<opEnd])
\(shader[start..<end])
kernel void check(device float4* errors [[buffer(0)]], uint id [[thread_position_in_grid]]) {
    SpaceWarpOp op = {};
    op.type = int(id % \(sampledKinds));
    uint sample = id / \(sampledKinds);
    op.strength = float(sample % 9) * 0.31f - 0.31f;
    op.p1 = 0.25f; op.p2 = 1.0f;
    if (op.type == 0) op.p2 = (sample % 2 == 0) ? 1.0f : -1.0f;
    if (op.type == 7) op.p2 = float(int(sample % 5) - 2) * M_PI_F / 2.0f;
    float3 axis = normalize(float3(0.3f, 0.8f, -0.4f));
    op.axisX = axis.x; op.axisY = axis.y; op.axisZ = axis.z;
    // Kinds whose axis fields are packed magnitudes, not a direction.
    if (op.type == 2) { op.axisX = 1.0f; op.axisY = 0.5f; op.axisZ = 0.0f; }
    if (op.type == 3) { op.axisX = 0.25f; op.axisY = 0.4f; op.axisZ = 0.1f; }
    if (op.type == 10) op.p2 = float(sample % 4) * 0.25f;
    if (op.type == 14) { op.axisX = 0.7f; op.axisY = 0.0f; op.axisZ = 1.3f; op.p2 = float(sample % 2); }
    if (op.type == 17) op.axisX = 2.25f;
    if (op.type == 19) { op.axisX = 0.3f; op.axisY = 1.5f / 0.7f; }
    if (op.type == 20) { op.p1 = cos(op.strength); op.p2 = sin(op.strength); }
    if (op.type == 22) { op.strength = float(int(sample % 9) - 4) * 90; op.p1 = 1.8f; }
    if (op.type == 23) { op.strength = -35; op.p1 = log(1.6f); op.p2 = float(sample % 4) * 0.25f; }
    if (op.type == 24) { op.strength = float(sample % 8); op.p1 = -0.78f; op.p2 = 0.156f; }
    if (op.type == 25) { op.strength = float(int(sample % 7) - 3) * 0.3f; op.p1 = 2.0f; }
    if (op.type == 26) { op.strength = float(int(sample % 7) - 3) * 60; op.p1 = 1.2f; }
    if (op.type == 27) { op.strength = 2.0f + float(sample % 7); op.p1 = 16.0f; op.p2 = 0.0f; }
    if (op.type == 28) { op.strength = 1.5f; op.p1 = 2.0f * M_PI_F / float(1 + sample % 9); op.p2 = 2.2f; }
    if (op.type == 29) { op.p1 = 1.5f; op.p2 = float(int(sample % 9) - 4) * 0.25f; }
    if (op.type == 30) { op.strength = float(int(sample % 7) - 3) * 0.3f; op.p1 = 1.5f; op.p2 = float(int(sample % 5) - 2) * 0.4f; }
    float3 p = float3(sin(float(sample)*0.71f), cos(float(sample)*0.37f),
                      sin(float(sample)*0.13f)) * float(sample % 17) * 0.23f;
    if (sample % 31 == 0) p = float3(0.0f);
    if (sample % 31 == 1) p = axis * 1e-7f;
    if (sample % 31 == 2) p = float3(0.5f, 0, 0); // min-radius boundary
    if (sample % 31 == 3) p = float3(1, 0, 0); // max-radius boundary
    // Keep the legacy scale repeat probe away from its log singularity.
    if (op.type == 10 && length(p) < 0.1f)
        p = float3(0.3f, 0.5f, -0.2f);
    // On the ring's axis the angle around it is undefined, so rounding picks it.
    if (op.type == 28 && length(cross(axis, p)) < 1e-4f)
        p = float3(0.3f, 0.5f, -0.2f);
    if (op.type == 11 || op.type == 18) {
        op.p1 = -0.5f; op.p2 = 0.8660254f;
        op.axisX = -0.5773503f; op.axisY = 0.8164966f; op.axisZ = 0.2f;
    }
    float3 origin = p * 0.3f;
    float originDE = 1.7f;
    SpaceTransform fused = {p, 2.3f};
    SpaceTransform reference = fused;
    float pointError = 0, scaleError = 0;
    for (int pass = 0; pass < 8; ++pass) {
        // Ring Wrap stretches up to 8x a pass near its axis, which multiplies
        // rounding differences. Compare each of its passes from a shared start.
        if (op.type == 28) reference = fused;
        fused = transformWarpOp(fused, origin, originDE, op);
        float d = warpOpDEUpdate(reference.point, reference.deScale, originDE, op);
        reference.point = applyWarpOp(reference.point, origin, op);
        reference.deScale = d;
        float pe = length(fused.point-reference.point) / max(1.0f, length(reference.point));
        float se = abs(fused.deScale-reference.deScale) / max(1.0f, abs(reference.deScale));
        if (!all(isfinite(fused.point)) || !isfinite(fused.deScale)
            || !all(isfinite(reference.point)) || !isfinite(reference.deScale)) {
            pointError = INFINITY; break;
        }
        pointError = max(pointError, pe); scaleError = max(scaleError, se);
    }
    // At height one, the Y twist rotates (1,1,0) with opposite handedness.
    // At height zero, the ripple displacement directly exposes its phase.
    if ((op.type == 0 || op.type == 7) && op.strength > 0.0f) {
        op.axisX = 0; op.axisY = 1; op.axisZ = 0;
        float3 probe = float3(1, op.type == 0 ? 1 : 0, 0);
        float angle = (sample % 2 == 0 ? 1.5f : -1.5f) * op.strength;
        float3 expected = op.type == 0
            ? float3(cos(angle), 1, -sin(angle))
            : float3(1, op.strength * sin(op.p2), 0);
        SpaceTransform result = transformWarpOp({probe, 1.0f}, probe, 1.0f, op);
        pointError = max(pointError, length(result.point - expected));
    }
    errors[id] = float4(pointError, scaleError, float(op.type), float(sample));
}
"""
guard let device = MTLCreateSystemDefaultDevice() else { fatalError("A Metal GPU is required") }
let library = try device.makeLibrary(source: source, options: nil)
func warpPipeline(_ library: MTLLibrary, name: String) throws -> MTLComputePipelineState {
    let function = try library.makeFunction(name: name, constantValues: MTLFunctionConstantValues())
    return try device.makeComputePipelineState(function: function)
}
let pipeline = try warpPipeline(library, name: "check")
let count = sampledKinds * 4096
let buffer = device.makeBuffer(length: count * MemoryLayout<SIMD4<Float>>.stride, options: .storageModeShared)!
let queue = device.makeCommandQueue()!
let command = queue.makeCommandBuffer()!
let encoder = command.makeComputeCommandEncoder()!
encoder.setComputePipelineState(pipeline)
encoder.setBuffer(buffer, offset: 0, index: 0)
encoder.dispatchThreads(MTLSize(width: count, height: 1, depth: 1),
                        threadsPerThreadgroup: MTLSize(width: pipeline.threadExecutionWidth, height: 1, depth: 1))
encoder.endEncoding()
command.commit()
command.waitUntilCompleted()
try require(command.status == .completed, "GPU execution failed: \(String(describing: command.error))")
let values = buffer.contents().bindMemory(to: SIMD4<Float>.self, capacity: count)
var worstPoint: Float = 0
var worstScale: Float = 0
for i in 0..<count {
    let value = values[i]
    try require(value.x.isFinite && value.y.isFinite && value.x < 2e-4 && value.y < 2e-4,
                "Mismatch: point=\(value.x), DE=\(value.y), type=\(value.z), sample=\(value.w)")
    worstPoint = max(worstPoint, value.x); worstScale = max(worstScale, value.y)
}
print("Passed \(count) GPU cases × 8 repetitions; max relative point error \(worstPoint), DE error \(worstScale)")

// Exercise the actual custom-dispatch function in both ABI modes. A deliberately
// different combined result proves that opt-in dispatch is taken; strength zero
// must bypass either implementation.
let customStart = shader.range(of: "FORCE_INLINE SpaceTransform applySpaceWarpTransform")!.lowerBound
let customEnd = shader.range(of: "FORCE_INLINE float safetyBubbleCubeDistance")!.lowerBound
for combined in [false, true] {
    let customSource = """
    #include <metal_stdlib>
    using namespace metal;
    #define FORCE_INLINE inline
    #define FC_HAS_SPACEWARP_ON true
    #define THRESHOLD_CUSTOM_SPACE_WARP
    \(combined ? "#define THRESHOLD_CUSTOM_SPACE_WARP_COMBINED" : "")
    struct SpaceTransform { float3 point; float deScale; };
    struct FractalParams {
        float spaceWarpStrength, spaceWarpParam1, spaceWarpParam2, spaceWarpParam3;
    };
    float3 customSpaceWarp(float3 p, float s, float a, float b, float c) { return p * 2; }
    float customSpaceWarpDEScale(float3 p, float s, float a, float b, float c) { return 2; }
    float3 customSpaceWarpCombined(float3 p, float s, float a, float b, float c,
                                  thread float& divisor) { divisor = 3; return p * 3; }
    \(shader[customStart..<customEnd])
    kernel void customCheck(device float4* output [[buffer(0)]], uint id [[thread_position_in_grid]]) {
        FractalParams params = {};
        params.spaceWarpStrength = float(id);
        SpaceTransform r = applySpaceWarpTransform(float3(1), params);
        output[id] = float4(r.point, r.deScale);
    }
    """
    let customLibrary = try device.makeLibrary(source: customSource, options: nil)
    let customPipeline = try device.makeComputePipelineState(function: customLibrary.makeFunction(name: "customCheck")!)
    let cb = queue.makeCommandBuffer()!
    let enc = cb.makeComputeCommandEncoder()!
    enc.setComputePipelineState(customPipeline)
    enc.setBuffer(buffer, offset: 0, index: 0)
    enc.dispatchThreads(MTLSize(width: 2, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 2, height: 1, depth: 1))
    enc.endEncoding(); cb.commit(); cb.waitUntilCompleted()
    try require(cb.status == .completed, "Custom hook GPU execution failed")
    try require(values[0] == SIMD4<Float>(repeating: 1), "Zero strength must bypass custom hooks")
    try require(values[1] == SIMD4<Float>(repeating: combined ? 3 : 2), "Wrong custom hook dispatch")
}
print("Passed legacy/custom combined hook dispatch and zero-strength bypass")

// Compile the actual runtime stack once, then change only its uniform data. This
// catches stale stack specializations after live count/type/order/slider edits.
// The oracle deliberately never calls transformWarpOp, stack wrappers, or the
// recognized-group helpers: it replays the legacy point and derivative pair.
let runtimeSource = """
#include <metal_stdlib>
using namespace metal;
#define FORCE_INLINE inline __attribute__((always_inline))
#define FC_HAS_SPACEWARP_ON true
\(warpMaskConfig)
\(header[definitionsStart..<opEnd])
struct FractalParams {
    constant SpaceWarpOp* spaceWarpOps;
    int spaceWarpCount;
};
\(shader[start..<customEnd])
SpaceTransform legacyStack(float3 point, constant SpaceWarpOp* ops, int count) {
    SpaceTransform result = {point, 1.0f};
    const float3 stackOrigin = point;
    int end = min(count, kMaxSpaceWarpOps);
    for (int i = 0; i < end; ) {
        SpaceWarpOp first = ops[i];
        int length = first.groupControl & kSpaceWarpGroupLengthMask;
        int passes = min((first.groupControl >> kSpaceWarpGroupIterationShift)
                         & kSpaceWarpGroupIterationMask, kMaxSpaceWarpGroupIterations);
        bool grouped = length > 0 && passes > 0;
        length = grouped ? min(length, end - i) : 1;
        passes = grouped ? passes : 1;
        float3 origin = grouped ? result.point : stackOrigin;
        float originDE = grouped ? result.deScale : 1.0f;
        for (int pass = 0; pass < passes; ++pass) {
            for (int child = 0; child < length; ++child) {
                SpaceWarpOp op = ops[i + child];
                // A step can span two slots. The oracle still visits every slot:
                // a tail met on its own must do nothing.
                bool wide = (op.groupControl & kSpaceWarpWideHead) != 0 && i + child + 1 < end
                    && (!grouped || child + 1 < length);
                SpaceWarpOp tail = wide ? ops[i + child + 1] : op;
                float divisor = warpOpDEUpdate(result.point, result.deScale, originDE, op, tail);
                result.point = applyWarpOp(result.point, origin, op, tail);
                result.deScale = divisor;
            }
            if (grouped && (first.groupControl & kSpaceWarpGroupMandelboxFeedback) != 0) {
                result.point += origin;
                result.deScale += originDE;
            }
        }
        i += length;
    }
    return result;
}
float3 stackSample(uint id) {
    // Exact boundaries and their adjacent floats exercise branch choices at the
    // sphere/circle radii, box creases, bend axis, and radial origin guards.
    switch (id) {
        case 0: return float3(0);
        case 1: return float3(1e-7f, 0, 0);
        case 2: return float3(0, 1.0f, 0);
        case 3: return float3(0.5f, 0, 0);
        case 4: return float3(nextafter(0.5f, 0.0f), 0, 0);
        case 5: return float3(nextafter(0.5f, 1.0f), 0, 0);
        case 6: return float3(1.0f, 0, 0);
        case 7: return float3(nextafter(1.0f, 0.0f), 0, 0);
        case 8: return float3(nextafter(1.0f, 2.0f), 0, 0);
        case 9: return float3(-1.0f, 1.0f, -1.0f);
        case 10: return float3(1e-6f, 0.7f, 0);
        case 11: return float3(nextafter(1e-6f, 0.0f), 0.7f, 0);
        case 12: return float3(nextafter(1e-6f, 1.0f), 0.7f, 0);
        case 13: return float3(1e-5f, 0, 0);
        case 14: return float3(nextafter(1e-5f, 0.0f), 0, 0);
        case 15: return float3(nextafter(1e-5f, 1.0f), 0, 0);
        case 16: return float3(0, -1.0f, 0);
        case 17: return float3(-0.5f, 0, 0);
        case 18: return float3(0, 0, 0.5f);
        case 19: return float3(0, 0, 1.0f);
        default: return float3(sin(float(id) * 0.71f), cos(float(id) * 0.37f),
                               sin(float(id) * 0.13f)) * float(id % 17) * 0.23f;
    }
}
float pointError(float3 value, float3 reference) {
    // Componentwise relative error avoids overflowing dot(p,p) for large stacks.
    return max(max(abs(value.x-reference.x), abs(value.y-reference.y)), abs(value.z-reference.z))
        / max(1.0f, max(max(abs(reference.x), abs(reference.y)), abs(reference.z)));
}
kernel void stackCheck(device float4* output [[buffer(0)]],
                       constant SpaceWarpOp* ops [[buffer(1)]],
                       constant int& count [[buffer(2)]],
                       uint id [[thread_position_in_grid]]) {
    float3 point = stackSample(id);
    FractalParams params = {ops, count};
    SpaceTransform reference = legacyStack(point, ops, count);
    SpaceTransform result = applySpaceWarpTransform(point, params);
    float3 pointOnly = applySpaceWarp(point, params);
    float scaleOnly = applySpaceWarpDEScale(point, params);
    bool finite = all(isfinite(reference.point)) && isfinite(reference.deScale)
        && all(isfinite(result.point)) && isfinite(result.deScale)
        && all(isfinite(pointOnly)) && isfinite(scaleOnly);
    float denominator = max(1.0f, abs(reference.deScale));
    output[id * 2] = float4(pointError(result.point, reference.point),
        abs(result.deScale-reference.deScale) / denominator,
        pointError(pointOnly, reference.point), abs(scaleOnly-reference.deScale) / denominator);
    uint exact = (all(as_type<uint3>(result.point) == as_type<uint3>(reference.point)) ? 1u : 0u)
        | (as_type<uint>(result.deScale) == as_type<uint>(reference.deScale) ? 2u : 0u)
        | (all(as_type<uint3>(pointOnly) == as_type<uint3>(reference.point)) ? 4u : 0u)
        | (as_type<uint>(scaleOnly) == as_type<uint>(reference.deScale) ? 8u : 0u);
    bool combinedMatchesScaleOnly = as_type<uint>(result.deScale) == as_type<uint>(scaleOnly);
    output[id * 2 + 1] = float4(float(exact), finite ? 1.0f : 0.0f,
                              combinedMatchesScaleOnly ? 1.0f : 0.0f, 0);
}
"""
let baselineRuntimeSource = try baselineShader.map { baseline -> String in
    guard let baselineStart = baseline.range(of: "FORCE_INLINE float3 warpAxisNorm")?.lowerBound,
          let baselineEnd = baseline.range(of: "FORCE_INLINE float safetyBubbleCubeDistance")?.lowerBound else {
        throw NSError(domain: "TransformEvaluation", code: 2,
                      userInfo: [NSLocalizedDescriptionKey: "Baseline shader is missing stack extraction anchors"])
    }
    return runtimeSource.replacingOccurrences(of: String(shader[start..<customEnd]),
                                              with: String(baseline[baselineStart..<baselineEnd]))
}
// Disable reassociation for the independent oracle: chaotic repeated folds can
// amplify different fast-math inlining decisions even when both formulas are
// unchanged. Production fast-math output is also compared with a supplied
// --baseline-shader below, separately from this mathematical parity check.
let parityOptions = MTLCompileOptions()
if #available(macOS 15.0, *) { parityOptions.mathMode = .safe }
else { parityOptions.fastMathEnabled = false }
let runtimeLibrary = try device.makeLibrary(source: runtimeSource, options: parityOptions)
let runtimePipeline = try warpPipeline(runtimeLibrary, name: "stackCheck")
// The same kernel with the structure words defined: every stack that goes on
// past its first entry then runs through the non-inlined literal-index walk
// (spaceWarpStack...Baked) instead of the dynamic loop.
let bakedWalkConstants = MTLFunctionConstantValues()
var bakedWalkWord: UInt32 = 0
bakedWalkConstants.setConstantValue(&bakedWalkWord, type: .uint, index: 251)
bakedWalkConstants.setConstantValue(&bakedWalkWord, type: .uint, index: 308)
let bakedWalkPipeline = try device.makeComputePipelineState(
    function: try runtimeLibrary.makeFunction(name: "stackCheck", constantValues: bakedWalkConstants))

struct WarpUniform {
    var type: Int32
    var strength: Float
    var p1: Float
    var p2: Float
    var axisX: Float = 0
    var axisY: Float = 1
    var axisZ: Float = 0
    var groupControl: Int32 = 0
}
try require(MemoryLayout<WarpUniform>.stride == 32, "SpaceWarpOp host ABI must remain 32 bytes")
func makeOp(_ type: Int32, _ strength: Float = 0.7) -> WarpUniform {
    var op = WarpUniform(type: type, strength: strength, p1: 0.25, p2: 1)
    switch type {
    case 0: op.p2 = 1
    case 2: op.axisX = 1; op.axisZ = 1
    case 3: op.p1 = 1; op.p2 = 0; op.axisX = 1; op.axisZ = 1
    case 6: op.p1 = .pi / 6
    case 7: op.p2 = 0
    case 9: op.p1 = 0.8
    case 10: op.p1 = log(2); op.p2 = 0
    case 14: op.p2 = 0; op.axisX = 0.7; op.axisY = 0; op.axisZ = 1.3
    case 11, 18: op.p1 = -0.5; op.p2 = 0.8660254; op.axisX = -0.5773503; op.axisY = 0.8164966; op.axisZ = 0.2
    case 15: op.strength = strength
    case 17: op.p1 = 1; op.p2 = 0.25; op.axisX = 1
    case 19: op.p1 = 1; op.p2 = 0.08; op.axisX = 0.5; op.axisY = 3
    case 20: op.p1 = cos(strength); op.p2 = sin(strength)
    case 21: op.axisX = 0.4; op.axisY = -0.3; op.axisZ = 0.2
    case 22: op.p1 = 1.8
    case 23: op.p1 = log(1.6); op.p2 = 0.25
    case 24: op.p1 = -0.78; op.p2 = 0.156
    case 25: op.p1 = 2; op.axisX = 0.2; op.axisY = -0.4
    case 26: op.p1 = 1.2
    case 27: op.p1 = 16; op.p2 = 0  // Mandelbulb Step, squared bailout
    default: break
    }
    return op
}
func group(_ input: [WarpUniform], passes: Int, feedback: Bool = false, length: Int? = nil) -> [WarpUniform] {
    var ops = input
    ops[0].groupControl = (ops[0].groupControl & ~0x1ffff) | Int32((length ?? ops.count) | (passes << 8) | (feedback ? 1 << 16 : 0))
    return ops
}
/// A general Möbius step: a head and a tail slot (see SpaceWarpOp in ShaderTypes.h).
func makeWide(invert: Bool, limit: Bool) -> [WarpUniform] {
    let head = WarpUniform(type: 30, strength: invert ? -1.44 : -1, p1: 1, p2: 0.6,
                           axisX: 0.3, axisY: -0.2, axisZ: 0.1,
                           groupControl: (1 << 17) | (invert ? 1 << 19 : 0) | (limit ? 1 << 20 : 0))
    let tail = WarpUniform(type: 30, strength: 0.3, p1: -0.4, p2: 0.5,
                           axisX: 0.2, axisY: 0.1, axisZ: -0.3, groupControl: 1 << 18)
    return [head, tail]
}
struct StackCase {
    var name: String
    var ops: [WarpUniform]
    var count: Int32
    var exact: Bool
    init(_ name: String, _ ops: [WarpUniform], count: Int32? = nil, exact: Bool = false) {
        self.name = name; self.ops = ops; self.count = count ?? Int32(ops.count); self.exact = exact
    }
}
let unknownOp = makeOp(Int32(builtInCount))
var stackCases = [StackCase("disabled", [], exact: true), StackCase("unknown identity", [unknownOp], exact: true)]
for kind in 0..<sampledKinds {
    let strengths: [Float]
    switch kind {
    case 22, 23, 26: strengths = [-180, -30, 0, 0.001, 45, 135]
    case 24: strengths = [0, 1, 2, 3, 5, 7]
    case 25: strengths = [-0.9, -0.3, 0, 0.001, 0.3, 0.9]
    case 27: strengths = [2, 3, 4, 5, 8, 16]
    default: strengths = [-0.31, 0, 0.001, 0.37, 1, 1.7]
    }
    for strength in strengths {
        let identity = strength <= 0 && ![15, 17, 20, 23, 26].contains(kind)
            && (strength == 0 || (kind != 22 && kind != 25))
        stackCases.append(StackCase("live kind \(kind), strength \(strength)", [makeOp(Int32(kind), strength)],
                                    exact: identity))
    }
}
for logScale: Float in [log(1.1), log(1.5), log(3.5)] {
    var op = makeOp(10, 0.8)
    op.p1 = logScale
    stackCases.append(StackCase("scale-repeat live log-scale \(logScale)", [op]))
}
for phase: Float in [0.25, 0.5, 0.999] {
    var op = makeOp(10, 0.8)
    op.p2 = phase
    stackCases.append(StackCase("scale-repeat live zoom phase \(phase)", [op]))
}
for (name, edit) in [
    ("box-fold per-axis limit", { (op: inout WarpUniform) in op = makeOp(3); op.axisX = 0.5; op.axisY = 1.5 }),
    ("mirror per-axis share", { op in op = makeOp(2); op.axisX = 0.25; op.axisY = 0 }),
    ("mandelbox fixed radius", { op in op = makeOp(17, -1.5); op.axisX = 2.25 }),
    ("compression-shell flat core", { op in op = makeOp(19); op.axisX = 0.2; op.axisY = 1.5 / 0.8 }),
    ("tiling mirrored cells", { op in op = makeOp(14); op.p2 = 1 }),
] as [(String, (inout WarpUniform) -> Void)] {
    var op = makeOp(4)
    edit(&op)
    stackCases.append(StackCase("live \(name)", [op]))
}
for passes in [2, 3] {
    stackCases.append(StackCase("near-origin scale-repeat ×\(passes)", group([makeOp(10, 0.8)], passes: passes)))
}
let mixed = [makeOp(0), makeOp(1), makeOp(4), makeOp(5), makeOp(8), makeOp(15, 1.7), makeOp(17, -1.3), makeOp(19)]
for activeCount in [8, 3, 0, 1, 6, 8, 9, 0, 8] {
    stackCases.append(StackCase("live count/enable \(activeCount)", mixed, count: Int32(activeCount), exact: activeCount == 0))
}
stackCases.append(StackCase("live reversed order", Array(mixed.reversed())))
for index in mixed.indices {
    var changed = mixed
    changed[index] = makeOp(Int32((index + 10) % builtInCount), 0.35)
    stackCases.append(StackCase("live child type \(index)", changed))
}
var adjustedAxis = mixed
for index in [0, 1] {
    adjustedAxis[index].axisX = 0.31799936; adjustedAxis[index].axisY = 0.8479983; adjustedAxis[index].axisZ = -0.42399916
}
stackCases.append(StackCase("live axis sliders", adjustedAxis))
let mandelbox = [makeOp(3, 1), makeOp(4, 1), makeOp(15, -1.5)]
for feedback in [false, true] {
    for passes in [0, 1, 2, 4, 8, 16, 255] {
        let repeated = group(mandelbox, passes: passes, feedback: feedback)
        stackCases.append(StackCase("box/sphere/scale ×\(passes), feedback \(feedback)", repeated))
        stackCases.append(StackCase("nonunit group origin ×\(passes), feedback \(feedback)",
                                    [makeOp(15, 1.7)] + repeated + [makeOp(0, 0.15), makeOp(1, 0.2)]))
    }
}
for child in mandelbox.indices {
    for strength: Float in [0, 0.35, 1.6] {
        var changed = mandelbox
        changed[child].strength = strength
        stackCases.append(StackCase("group live child \(child) strength \(strength)", group(changed, passes: 8, feedback: true)))
    }
}
var hall = mandelbox
hall[0].p1 = 0.8; hall[0].p2 = 1
hall[0].axisX = 0.8; hall[0].axisY = 0.8; hall[0].axisZ = 0.8
hall[1].p1 = 0.09; hall[1].p2 = 0.81
stackCases.append(StackCase("group live fold/radius sliders", group(hall, passes: 8, feedback: true)))
var tube = makeOp(8, 0.65)
tube.p1 = 0.16; tube.p2 = 0.81
stackCases.append(StackCase("tube with edited radii", [tube]))
for passes in [1, 4, 16] {
    // Similar-looking sequences must leave the recognized Mandelbox fast path.
    let circleGroup = group([makeOp(3, 1), makeOp(8, 0.65), makeOp(15, -1.2)], passes: passes, feedback: true)
    stackCases.append(StackCase("group live sphere-to-circle ×\(passes)", circleGroup))
    stackCases.append(StackCase("group live reordered ×\(passes)", group(Array(mandelbox.reversed()), passes: passes, feedback: true)))
    stackCases.append(StackCase("Mandelbox recurrence nonunit origin ×\(passes)",
                                [makeOp(15, 1.7)] + group([makeOp(17, -1.5)], passes: passes)))
}
stackCases.append(StackCase("group truncated by live count", group(mandelbox, passes: 8, feedback: true), count: 2))
stackCases.append(StackCase("group malformed length clamped", group(mixed, passes: 2, feedback: true, length: 255)))
for (name, wide) in [("turn", makeWide(invert: false, limit: false)), ("limited inversion", makeWide(invert: true, limit: true)),
                     ("inversion", makeWide(invert: true, limit: false))] {
    stackCases.append(StackCase("two-slot \(name)", wide))
    stackCases.append(StackCase("two-slot \(name) in the last slots", Array(mixed.prefix(6)) + wide))
    stackCases.append(StackCase("two-slot \(name) before a step", wide + [makeOp(20)]))
    stackCases.append(StackCase("two-slot \(name) leading a group", group(wide + [makeOp(20)], passes: 2)))
    stackCases.append(StackCase("two-slot \(name) ending a group", group([makeOp(20)] + wide, passes: 2)))
    // A head cut off from its tail, and a tail alone, leave the point where it was.
    stackCases.append(StackCase("two-slot \(name) without its tail", wide, count: 1, exact: true))
    stackCases.append(StackCase("two-slot \(name), tail alone", [wide[1]], exact: true))
}
stackCases.append(StackCase("reenabled original group", group(mandelbox, passes: 8, feedback: true)))
let stackSampleCount = 4096
let stackOutput = device.makeBuffer(length: stackSampleCount * 2 * MemoryLayout<SIMD4<Float>>.stride, options: .storageModeShared)!
let stackOps = device.makeBuffer(length: 8 * MemoryLayout<WarpUniform>.stride, options: .storageModeShared)!
let stackValues = stackOutput.contents().bindMemory(to: SIMD4<Float>.self, capacity: stackSampleCount * 2)
var stackWorst = SIMD4<Float>(repeating: 0)
var exactResults = [Int](repeating: 0, count: 4)
for (walk, stackPipeline) in [("dynamic loop", runtimePipeline), ("baked walk", bakedWalkPipeline)] {
for test in stackCases {
    let padded = test.ops + Array(repeating: unknownOp, count: 8 - test.ops.count)
    padded.withUnsafeBytes { stackOps.contents().copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
    var activeCount = test.count
    let cb = queue.makeCommandBuffer()!
    let enc = cb.makeComputeCommandEncoder()!
    enc.setComputePipelineState(stackPipeline)
    enc.setBuffer(stackOutput, offset: 0, index: 0)
    enc.setBuffer(stackOps, offset: 0, index: 1)
    enc.setBytes(&activeCount, length: MemoryLayout<Int32>.size, index: 2)
    enc.dispatchThreads(MTLSize(width: stackSampleCount, height: 1, depth: 1),
                        threadsPerThreadgroup: MTLSize(width: stackPipeline.threadExecutionWidth, height: 1, depth: 1))
    enc.endEncoding(); cb.commit(); cb.waitUntilCompleted()
    try require(cb.status == .completed, "Runtime stack GPU execution failed: \(test.name) [\(walk)]")
    for sample in 0..<stackSampleCount {
        let errors = stackValues[sample * 2]
        let metadata = stackValues[sample * 2 + 1]
        try require(metadata.y == 1, "Nonfinite runtime stack result: \(test.name) [\(walk)], sample \(sample)")
        try require(metadata.z == 1, "Combined/DE-only divisor must be bitwise equal for normal-cache reuse: \(test.name) [\(walk)], sample \(sample)")
        for component in 0..<4 {
            try require(errors[component].isFinite && errors[component] < 2e-4,
                        "Runtime stack mismatch: \(test.name) [\(walk)], sample \(sample), component \(component), error \(errors[component])")
            stackWorst[component] = max(stackWorst[component], errors[component])
            if Int(metadata.x) & (1 << component) != 0 { exactResults[component] += 1 }
        }
        if test.exact {
            try require(metadata.x == 15, "Identity/disabled path must be bitwise equal: \(test.name) [\(walk)], sample \(sample)")
        }
    }
}
}
let stackTotal = stackCases.count * stackSampleCount * 2
print("Passed \(stackCases.count) live uniform states × \(stackSampleCount) GPU samples on the runtime pipeline, with the dynamic loop and with the baked walk")
print("Runtime max relative errors [combined point, combined DE, point-only, DE-only]: \(stackWorst)")
print("Combined and DE-only divisors are bitwise equal in every live state")
print("Bitwise-equal results per output: \(exactResults) / \(stackTotal) (identity/disabled states require equality)")

// Preserve the renderer's actual fast-math behavior across optimizations. This
// comparison intentionally uses separate old/new pipelines; comparing an
// independently inlined oracle under fast math can accumulate harmless rounding
// into a different orbit after 16 chaotic fold/feedback passes.
if let baselineSource = baselineRuntimeSource {
    let captureKernel = """
    kernel void stackCapture(device float4* output [[buffer(0)]],
                             constant SpaceWarpOp* ops [[buffer(1)]],
                             constant int& count [[buffer(2)]],
                             uint id [[thread_position_in_grid]]) {
        float3 point = stackSample(id);
        FractalParams params = {ops, count};
        SpaceTransform result = applySpaceWarpTransform(point, params);
        output[id * 2] = float4(result.point, result.deScale);
        output[id * 2 + 1] = float4(applySpaceWarp(point, params), applySpaceWarpDEScale(point, params));
    }
    """
    var capturePipelines = [MTLComputePipelineState]()
    for capturedSource in [baselineSource, runtimeSource] {
        let library = try device.makeLibrary(source: capturedSource + captureKernel, options: nil)
        capturePipelines.append(try warpPipeline(library, name: "stackCapture"))
    }
    var maximum = SIMD4<Float>(repeating: 0)
    var exact = [Int](repeating: 0, count: 4)
    // Older baselines have no implementation for the newly introduced kinds.
    let comparable = stackCases.filter { test in
        test.ops.allSatisfy { op in
            op.type < 22 || op.type >= builtInCount || baselineSource.contains("case \(op.type):")
        }
    }
    for test in comparable {
        let padded = test.ops + Array(repeating: unknownOp, count: 8 - test.ops.count)
        padded.withUnsafeBytes { stackOps.contents().copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
        var baselineValues = [SIMD4<Float>]()
        for lane in 0..<2 {
            var activeCount = test.count
            let cb = queue.makeCommandBuffer()!
            let enc = cb.makeComputeCommandEncoder()!
            let pipeline = capturePipelines[lane]
            enc.setComputePipelineState(pipeline)
            enc.setBuffer(stackOutput, offset: 0, index: 0)
            enc.setBuffer(stackOps, offset: 0, index: 1)
            enc.setBytes(&activeCount, length: MemoryLayout<Int32>.size, index: 2)
            enc.dispatchThreads(MTLSize(width: stackSampleCount, height: 1, depth: 1),
                                threadsPerThreadgroup: MTLSize(width: pipeline.threadExecutionWidth, height: 1, depth: 1))
            enc.endEncoding(); cb.commit(); cb.waitUntilCompleted()
            try require(cb.status == .completed, "Fast-math capture failed: \(test.name)")
            if lane == 0 {
                baselineValues = Array(UnsafeBufferPointer(start: stackValues, count: stackSampleCount * 2))
                continue
            }
            for sample in 0..<stackSampleCount {
                let combinedDE = stackValues[sample * 2].w
                let separateDE = stackValues[sample * 2 + 1].w
                try require(combinedDE.bitPattern == separateDE.bitPattern,
                            "Fast-math normal-cache divisor mismatch: \(test.name), sample \(sample)")
                for output in 0..<2 {
                    let before = baselineValues[sample * 2 + output]
                    let after = stackValues[sample * 2 + output]
                    let pointDenominator = max(1, abs(before.x), abs(before.y), abs(before.z))
                    let pointError = max(abs(after.x-before.x), abs(after.y-before.y), abs(after.z-before.z)) / pointDenominator
                    let scaleError = abs(after.w-before.w) / max(1, abs(before.w))
                    try require(pointError.isFinite && scaleError.isFinite && pointError < 2e-4 && scaleError < 2e-4,
                                "Fast-math baseline mismatch: \(test.name), sample \(sample), output \(output), point \(pointError), DE \(scaleError)")
                    maximum[output * 2] = max(maximum[output * 2], pointError)
                    maximum[output * 2 + 1] = max(maximum[output * 2 + 1], scaleError)
                    let samePoint = before.x.bitPattern == after.x.bitPattern && before.y.bitPattern == after.y.bitPattern && before.z.bitPattern == after.z.bitPattern
                    if samePoint { exact[output * 2] += 1 }
                    if before.w.bitPattern == after.w.bitPattern { exact[output * 2 + 1] += 1 }
                }
            }
        }
    }
    let baselineTotal = comparable.count * stackSampleCount
    print("Production fast-math baseline comparison: \(baselineTotal) samples; max relative errors \(maximum)")
    print("Production bitwise-equal baseline outputs: \(exact) / \(baselineTotal); cached normal divisors bitwise equal in every state")
}

// Optional microbenchmark, not an end-to-end frame-rate prediction. Unlike a
// comparison with the two legacy calls, --baseline-shader measures NEW savings
// against the previous combined evaluator. Use an idle GPU and compare medians;
// dispatch overhead and thermal state can dominate small workloads.
if CommandLine.arguments.contains("--benchmark") {
    let benchmarkSources = [baselineRuntimeSource ?? runtimeSource, runtimeSource]
    let labels = baselineRuntimeSource == nil ? ["legacy pair", "combined"] : ["before", "after"]
    var pipelines = [MTLComputePipelineState]()
    for lane in 0..<2 {
        let call = baselineIndex == nil && lane == 0 ? "legacyStack(point, ops, count)" : "spaceWarpStackTransform(point, params)"
        let benchmarkSource = benchmarkSources[lane] + """
        kernel void stackBench(device float4* output [[buffer(0)]],
                               constant SpaceWarpOp* ops [[buffer(1)]],
                               constant int& count [[buffer(2)]],
                               uint id [[thread_position_in_grid]]) {
            FractalParams params = {ops, count};
            float3 origin = float3(float(id % 101) * 0.021f - 1.0f, 0.3f, -0.4f);
            float3 point = origin;
            float accumulatedDE = 0;
            for (int pass = 0; pass < 16; ++pass) {
                SpaceTransform result = \(call);
                point = result.point * 0.25f + origin;
                accumulatedDE += min(result.deScale, 10000.0f);
            }
            output[id] = float4(point, accumulatedDE);
        }
        """
        let lib = try device.makeLibrary(source: benchmarkSource, options: nil)
        pipelines.append(try warpPipeline(lib, name: "stackBench"))
    }
    let workloads = [
        StackCase("twist", [makeOp(0, 0.8)]),
        StackCase("bend", [makeOp(1, 0.8)]),
        StackCase("sphere fold", [hall[1]]),
        StackCase("tube fold", [tube]),
        StackCase("scale-repeat", [makeOp(10, 0.8)]),
        StackCase("mixed 8-op stack", mixed),
        StackCase("box/sphere/scale ×8", group(mandelbox, passes: 8, feedback: true)),
        StackCase("box/circle/scale ×8", group([makeOp(3, 1), makeOp(8, 0.65), makeOp(15, -1.2)], passes: 8, feedback: true))
    ]
    print("GPU: \(device.name); timings are milliseconds per \(count) samples ×16 stack evaluations")
    for workload in workloads {
        let padded = workload.ops + Array(repeating: makeOp(21), count: 8 - workload.ops.count)
        padded.withUnsafeBytes { stackOps.contents().copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
        var timings = [[Double](), [Double]()]
        for iteration in 0..<24 {
            // Four warmups, then 20 measurements in alternating lane order.
            for lane in (iteration % 2 == 0 ? [0, 1] : [1, 0]) {
                let cb = queue.makeCommandBuffer()!
                let enc = cb.makeComputeCommandEncoder()!
                let pipe = pipelines[lane]
                var activeCount = workload.count
                enc.setComputePipelineState(pipe)
                enc.setBuffer(buffer, offset: 0, index: 0)
                enc.setBuffer(stackOps, offset: 0, index: 1)
                enc.setBytes(&activeCount, length: MemoryLayout<Int32>.size, index: 2)
                enc.dispatchThreads(MTLSize(width: count, height: 1, depth: 1),
                                    threadsPerThreadgroup: MTLSize(width: pipe.threadExecutionWidth, height: 1, depth: 1))
                enc.endEncoding(); cb.commit(); cb.waitUntilCompleted()
                try require(cb.status == .completed, "Benchmark GPU execution failed: \(workload.name)")
                if iteration >= 4 { timings[lane].append((cb.gpuEndTime - cb.gpuStartTime) * 1000) }
            }
        }
        let before = timings[0].sorted(), after = timings[1].sorted()
        let old = (before[9] + before[10]) / 2, new = (after[9] + after[10]) / 2
        print(String(format: "%@: %@ median %.3f / p95 %.3f ms; %@ median %.3f / p95 %.3f ms (%.2fx)",
                     workload.name, labels[0], old, before[18], labels[1], new, after[18], old / new))
    }
}
