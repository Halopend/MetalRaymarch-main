//
//  SpaceWarpJacobianTests.swift
//  ThresholdTests
//
//  The transform stack's derivative (SpaceWarpJacobian.h) against differences
//  of the stack itself, and the normals it gives against the gradient of the
//  scene's own distance field. Also the hit threshold's float-spacing floor.
//

import Foundation
@preconcurrency import Metal
import simd
import Testing
@testable import Threshold

@Suite("Transform stack Jacobian", .serialized)
struct SpaceWarpJacobianTests {
    /// Kinds whose steps keep the distance probes.
    private static let probed: Set<SpaceWarpKind> = [
        .bend, .compressionShells, .vortex, .juliaStep, .pinchBulge, .mandelbulbStep, .ringWrap, .rotate4D,
    ]
    private static let tilt = SIMD3<Float>(0.3, 0.8, -0.4)

    private static var stacks: [(name: String, ops: [SpaceWarpOpValue])] {
        let rotate = warpOp(.rotate, strength: 35, axis: tilt)
        let move = warpOp(.translate, strength: 1, axis: SIMD3(0.4, -0.2, 0.1))
        var result = SpaceWarpKind.allCases.filter { !probed.contains($0) }.map { ("\($0)", [warpOp($0)]) }
        result += [
            ("twist, tilted", [warpOp(.twist, strength: 0.6, axis: tilt)]),
            ("mirror, partial", [warpOp(.mirror, strength: 0.6)]),
            ("sphere fold, partial", [warpOp(.sphereFold, strength: 0.7)]),
            ("inversion, off centre", [warpOp(.inversion, strength: 0.8, p1: 1.1, axis: SIMD3(0.2, -0.4, 0.3))]),
            ("tube fold, tilted", [warpOp(.circle, strength: 1, axis: tilt)]),
            ("kaleidoscope, tilted", [warpOp(.kaleidoscope, strength: 1, p1: 5, axis: tilt)]),
            ("kaleidoscope, turned", [warpOp(.kaleidoscope, strength: 0.8, p1: 12, p2: 25)]),
            ("shells, offset", [warpOp(.shells, strength: 0.9, p1: 0.8, p2: 0.2)]),
            ("coxeter {5,3}", [warpOp(.coxeter, strength: 1, p1: 5, p2: 3)]),
            ("coxeter {4,4}", [warpOp(.coxeter, strength: 1, p1: 4, p2: 4)]),
            ("coxeter {5,4}", [warpOp(.coxeter, strength: 0.8, p1: 5, p2: 4)]),
            ("mobius, twisted", [warpOp(.mobius, strength: 0.55, p1: 1.5, p2: 40, axis: tilt)]),
            // Fused into one general Möbius step, without and with an inversion.
            ("similarity run", [rotate, move, warpOp(.scale, strength: 1.6)]),
            ("run through an inversion", [move, rotate, warpOp(.inversion, strength: 1, p1: 1.1, axis: SIMD3(0.2, -0.4, 0.3)), rotate]),
            ("folds between runs", [warpOp(.mirror), rotate, move, warpOp(.boxFold), warpOp(.twist, strength: 0.3)]),
            ("repeat group", warpGroup([warpOp(.mengerFold), rotate, warpOp(.scale, strength: 1.4)], iterations: 3)),
            ("Mandelbox group", warpGroup([warpOp(.boxFold), warpOp(.sphereFold), warpOp(.scale, strength: 2)],
                                          iterations: 3, mode: .mandelboxRecurrence)),
            ("Mandelbox steps", warpGroup([rotate, warpOp(.mandelboxStep, strength: 2)], iterations: 2)),
        ]
        return result
    }

    private static func points(_ count: Int, radius: Float) -> [SIMD3<Float>] {
        var seed: UInt32 = 0x9E37_79B9
        func unit() -> Float {
            seed = seed &* 1_664_525 &+ 1_013_904_223
            return Float(seed >> 8) / Float(1 << 24)
        }
        return (0..<count).map { _ in (SIMD3(unit(), unit(), unit()) * 2 - 1) * radius }
    }

    private static let kernels = """
    \n struct JacobianProbe { float4 value; float4 coarse; float4 fine; };
    // One column of dT/dx: from the shader, and from central differences at two steps.
    kernel void probeJacobian(constant SpaceWarpStack* stacks [[buffer(0)]], constant float3* points [[buffer(1)]],
                              device JacobianProbe* result [[buffer(2)]], constant uint& pointCount [[buffer(3)]],
                              uint id [[thread_position_in_grid]]) {
        constant SpaceWarpStack& stack = stacks[id / (3 * pointCount)];
        FractalParams params = {};
        params.spaceWarpOps = stack.ops;
        params.spaceWarpCount = stack.count;
        float3 p = points[(id / 3) % pointCount];
        float3x3 j, coarse, fine;
        bool known = spaceWarpStackJacobian(p, stack.ops, stack.count, j);
        for (int c = 0; c < 3; ++c) {
            float3 h = float3(c == 0, c == 1, c == 2) * 4e-3f;
            coarse[c] = (applySpaceWarp(p + h, params) - applySpaceWarp(p - h, params)) / 8e-3f;
            h *= 0.5f;
            fine[c] = (applySpaceWarp(p + h, params) - applySpaceWarp(p - h, params)) / 4e-3f;
        }
        // The shader's result has its largest entry at 1; give the differences the same scale.
        float3 largest = max(max(abs(fine[0]), abs(fine[1])), abs(fine[2]));
        float size = max(max(largest.x, largest.y), max(largest.z, 1e-20f));
        uint c = id % 3;
        result[id] = { float4(j[c], known ? 1.0f : 0.0f), float4(coarse[c] / size, 0), float4(fine[c] / size, 0) };
    }
    // Marches a ray to the surface, then compares GetNormal with the slope of the field there.
    kernel void probeNormal(constant SpaceWarpStack& stack [[buffer(0)]], constant float3* points [[buffer(1)]],
                            device float4* result [[buffer(2)]], constant int& type [[buffer(3)]],
                            constant FormulaParams& fp [[buffer(4)]], constant int& iterations [[buffer(5)]], uint id [[thread_position_in_grid]]) {
        FractalParams params = {};
        params.spaceWarpOps = stack.ops;
        params.spaceWarpCount = stack.count;
        params.scale = float4(2.8f);
        params.absScalem1 = 1.8f;
        params.sphereRadiusSq = 0.25f;
        params.foldingLimit = 1.0f;
        // As RenderPrecompute packs it. Zero here would hide the slope of the derivative.
        params.absScalePow = pow(2.8f, float(1 - iterations));
        float3 origin = normalize(points[id] + 1e-3f) * 9.0f, direction = normalize(points[id] * 0.15f - origin);
        float t = 0.0f, d = 1.0f;
        for (int i = 0; i < 600 && t < 18.0f && d > 2e-4f; ++i) {
            d = MapUnified(origin + direction * t, params, iterations, type, fp);
            t += 0.6f * d;
        }
        result[id] = float4(0, 0, 0, -1);
        if (!(d <= 2e-4f)) return;
        float3 p = origin + direction * t;
        OrbitCache cache;
        MapWithOrbitCacheUnified(p, params, iterations, type, fp, iterations, cache);
        float3 gradient[2];
        for (int k = 0; k < 2; ++k) {
            float h = k == 0 ? 2e-3f : 1e-3f;
            for (int c = 0; c < 3; ++c) {
                float3 e = float3(c == 0, c == 1, c == 2) * h;
                gradient[k][c] = MapUnified(p + e, params, iterations, type, fp) - MapUnified(p - e, params, iterations, type, fp);
            }
            gradient[k] = normalize(gradient[k]);
        }
        float3 normal = GetNormal(p, t, params, iterations, type, fp, cache);
        result[id] = float4(dot(normal, gradient[1]), dot(gradient[0], gradient[1]), length(normal), cache.hasJacobian ? 1 : 0);
    }
    struct DeepNormal { float4 point; float4 normal; };
    // The same march, returning where the formula was evaluated and the normal, for a reference in double precision.
    kernel void probeDeepNormal(constant SpaceWarpStack& stack [[buffer(0)]], constant float3* points [[buffer(1)]],
                                device DeepNormal* result [[buffer(2)]], constant int& iterations [[buffer(3)]],
                                uint id [[thread_position_in_grid]]) {
        FractalParams params = {};
        FormulaParams fp = {};
        params.spaceWarpOps = stack.ops;
        params.spaceWarpCount = stack.count;
        params.scale = float4(2.8f);
        params.absScalem1 = 1.8f;
        params.sphereRadiusSq = 0.25f;
        params.foldingLimit = 1.0f;
        params.absScalePow = pow(2.8f, float(1 - iterations));
        const int type = FractalTypeMandelbox;
        float3 origin = normalize(points[id] + 1e-3f) * 9.0f, direction = normalize(points[id] * 0.15f - origin);
        float t = 0.0f, d = 1.0f;
        for (int i = 0; i < 600 && t < 18.0f && d > 2e-5f; ++i) {
            d = MapUnified(origin + direction * t, params, iterations, type, fp);
            t += 0.6f * d;
        }
        float3 p = origin + direction * t;
        OrbitCache cache;
        MapWithOrbitCacheUnified(p, params, iterations, type, fp, iterations, cache);
        result[id] = { float4(applySpaceWarp(p, params), d <= 2e-5f ? 1.0f : 0.0f),
                       float4(GetNormal(p, t, params, iterations, type, fp, cache), cache.hasJacobian ? 1.0f : 0.0f) };
    }
    kernel void probeFloor(device float* result [[buffer(0)]], uint id [[thread_position_in_grid]]) {
        const float zoom[4] = { 1.0f, 100.0f, 65536.0f, 65536.0f };
        result[id] = marchThresholdFloor(float3(id == 3 ? 1e-5f : -1.0f, 0, 0), 1.0f, 1.0f / zoom[id], 1.0f);
    }
    """

    private struct GPU {
        let device: MTLDevice, queue: MTLCommandQueue, library: MTLLibrary

        init() async throws {
            device = try #require(MTLCreateSystemDefaultDevice())
            queue = try #require(device.makeCommandQueue())
            let source = try CustomShaderCompiler.synthesizeSource(fractal: nil, spaceWarp: nil, profile: .fragment) + kernels
            library = try await device.makeLibrary(source: source, options: nil)
        }

        func pipeline(_ name: String, constants: MTLFunctionConstantValues = .scene()) async throws -> MTLComputePipelineState {
            let function = try await library.makeFunction(name: name, constantValues: constants)
            return try device.buildPipeline(function: function)
        }

        func run<T>(_ pipeline: MTLComputePipelineState, count: Int, output: Int, of type: T.Type,
                    bind: (MTLComputeCommandEncoder) -> Void) async throws -> [T] {
            let buffer = try #require(device.makeBuffer(length: count * MemoryLayout<T>.stride, options: .storageModeShared))
            let command = try #require(queue.makeCommandBuffer())
            let encoder = try #require(command.makeComputeCommandEncoder())
            encoder.setComputePipelineState(pipeline)
            bind(encoder)
            encoder.setBuffer(buffer, offset: 0, index: output)
            encoder.dispatchThreads(.init(width: count, height: 1, depth: 1),
                                    threadsPerThreadgroup: .init(width: pipeline.threadExecutionWidth, height: 1, depth: 1))
            encoder.endEncoding()
            command.commit()
            await command.completed()
            try #require(command.status == .completed)
            return Array(UnsafeBufferPointer(start: buffer.contents().bindMemory(to: T.self, capacity: count), count: count))
        }
    }

    @Test("Every step's derivative matches differences of the step, alone and in stacks")
    func derivatives() async throws {
        let gpu = try await GPU()
        let pipeline = try await gpu.pipeline("probeJacobian")
        let points = Self.points(200, radius: 2.5)
        // Packed as authored and as the renderer fuses them.
        let cases = Self.stacks.flatMap { [($0.name, cSpaceWarpStack(from: $0.ops, fusing: false)),
                                           ($0.name + ", fused", cSpaceWarpStack(from: $0.ops, fusing: true))] }
        struct Probe { var value, coarse, fine: SIMD4<Float> }
        var stacks = cases.map(\.1), pointCount = UInt32(points.count)
        let stackBuffer = try #require(gpu.device.makeBuffer(
            bytes: &stacks, length: stacks.count * MemoryLayout<SpaceWarpStack>.stride, options: .storageModeShared))
        let results = try await gpu.run(pipeline, count: cases.count * points.count * 3, output: 2, of: Probe.self) {
            $0.setBuffer(stackBuffer, offset: 0, index: 0)
            $0.setBytes(points, length: points.count * MemoryLayout<SIMD3<Float>>.stride, index: 1)
            $0.setBytes(&pointCount, length: 4, index: 3)
        }
        for (index, item) in cases.enumerated() {
            var compared = 0, wrong = 0, worst: Float = 0
            for sample in points.indices {
                let columns = (0..<3).map { results[(index * points.count + sample) * 3 + $0] }
                #expect(columns[0].value.w == 1, "\(item.0) has no derivative")
                // Skip samples whose two differences disagree: a crease or a pole runs between them.
                let agreement = columns.map { simd_length($0.coarse - $0.fine) }.max()!
                guard agreement < 5e-3 else { continue }
                compared += 1
                let error = columns.map { column -> Float in
                    var value = column.value
                    value.w = 0
                    return simd_length(value - column.fine)
                }.max()!
                worst = max(worst, error)
                if error > 0.02 { wrong += 1 }
            }
            print("jacobian \(item.0): \(compared) compared, worst \(worst), wrong \(wrong)")
            #expect(compared > points.count / 3, "\(item.0): too few smooth samples")
            // A crease one difference step away can still fool both differences the same way.
            #expect(wrong <= compared / 50, "\(item.0): \(wrong) of \(compared) differ, worst \(worst)")
        }
    }

    @Test("Steps without a derivative say so")
    func probedKinds() async throws {
        let gpu = try await GPU()
        let pipeline = try await gpu.pipeline("probeJacobian")
        var point = SIMD3<Float>(0.4, 0.3, -0.5), pointCount: UInt32 = 1
        for kind in Self.probed {
            var stack = cSpaceWarpStack(from: [warpOp(.mirror), warpOp(kind)])
            let result = try await gpu.run(pipeline, count: 3, output: 2, of: (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>).self) {
                $0.setBytes(&stack, length: MemoryLayout<SpaceWarpStack>.stride, index: 0)
                $0.setBytes(&point, length: MemoryLayout<SIMD3<Float>>.stride, index: 1)
                $0.setBytes(&pointCount, length: 4, index: 3)
            }
            #expect(result[0].0.w == 0, "\(kind)")
        }
    }

    @Test("Transformed Mandelbox and Mandelbulb hits get analytic normals that follow the field")
    func normals() async throws {
        let gpu = try await GPU()
        let points = Self.points(1500, radius: 1)
        let rotate = warpOp(.rotate, strength: 35, axis: Self.tilt)
        let stacks: [(String, [SpaceWarpOpValue])] = [
            ("plain", []),
            ("rotate + move", [rotate, warpOp(.translate, strength: 1, axis: SIMD3(0.3, 0.1, 0))]),
            ("mirror + rotate", [warpOp(.mirror), rotate]),
            ("twist", [warpOp(.twist, strength: 0.2)]),
            ("kaleidoscope", [warpOp(.kaleidoscope)]),
            ("menger group", warpGroup([warpOp(.mengerFold), rotate, warpOp(.scale, strength: 1.3)], iterations: 2)),
        ]
        for model in [FractalModelType.mandelbox, .mandelbulb] {
            let pipeline = try await gpu.pipeline("probeNormal", constants: .scene(warpOps: stacks.flatMap(\.1), type: model))
            var type = Int32(model.rawValue), fp = FormulaParams()
            if model == .mandelbulb {
                withUnsafeMutableBytes(of: &fp.params) {
                    let values = $0.bindMemory(to: Float.self)
                    values[0] = 8; values[1] = 4; values[2] = 1
                }
            }
            for (name, ops) in stacks {
                // Each pass magnifies the reference's step up to 2.8 times (8 for the bulb's
                // power), so deeper it straddles folds. deepNormals covers real depths.
                let depth = Int32(3)
                var iterations = depth
                var stack = cSpaceWarpStack(from: ops, fusing: true)
                let results = try await gpu.run(pipeline, count: points.count, output: 2, of: SIMD4<Float>.self) {
                    $0.setBytes(&stack, length: MemoryLayout<SpaceWarpStack>.stride, index: 0)
                    $0.setBytes(points, length: points.count * MemoryLayout<SIMD3<Float>>.stride, index: 1)
                    $0.setBytes(&type, length: 4, index: 3)
                    $0.setBytes(&fp, length: MemoryLayout<FormulaParams>.stride, index: 4)
                    $0.setBytes(&iterations, length: 4, index: 5)
                }
                let hits = results.filter { $0.w >= 0 }
                let smooth = hits.filter { $0.y > 0.9995 }
                let analytic = hits.filter { $0.w == 1 }.count
                let close = Float(smooth.filter { $0.x > 0.98 }.count) / Float(max(smooth.count, 1))
                print("normals \(model) \(name), \(depth) iterations: \(hits.count) hits, \(analytic) analytic, \(smooth.count) smooth, \(close) within 11°")
                #expect(smooth.count > 100, "\(model) \(name) at \(depth)")
                #expect(analytic == hits.count, "\(model) \(name) at \(depth)")
                #expect(hits.allSatisfy { abs($0.z - 1) < 0.02 }, "\(model) \(name) at \(depth): not unit length")
                // The plain Mandelbox keeps an approximate Jacobian (see Mandelbox.h).
                if !(model == .mandelbox && ops.isEmpty) {
                    #expect(close > 0.97, "\(model) \(name) at \(depth): only \(close) follow the field")
                }
            }
        }
    }

    /// The Mandelbox distance in double precision, as `MandelboxOrbit` computes it with the kernel's parameters.
    private static func mandelboxDistance(_ x: SIMD3<Double>, iterations: Int) -> Double {
        var p = x, w = 1.0
        for _ in 0..<iterations {
            p = 2 * simd_clamp(p, SIMD3(repeating: -1), SIMD3(repeating: 1)) - p
            let t = min(max(1 / max(simd_length_squared(p), 0.25), 1), 4)
            p = p * (t * 2.8) + x
            w = w * t * 2.8 + 1
        }
        return (simd_length(p) - 1.8) / w
    }

    @Test("At real iteration counts the Mandelbox's exact normals match a double-precision field")
    func deepNormals() async throws {
        let gpu = try await GPU()
        let pipeline = try await gpu.pipeline("probeDeepNormal")
        let points = Self.points(1500, radius: 1)
        // A move switches the exact Jacobian on and leaves directions alone.
        var stack = cSpaceWarpStack(from: [warpOp(.translate, strength: 1, axis: SIMD3(0.3, 0.1, 0))], fusing: false)
        for depth in [Int32(6), 10] {
            var iterations = depth
            let results = try await gpu.run(pipeline, count: points.count, output: 2, of: (SIMD4<Float>, SIMD4<Float>).self) {
                $0.setBytes(&stack, length: MemoryLayout<SpaceWarpStack>.stride, index: 0)
                $0.setBytes(points, length: points.count * MemoryLayout<SIMD3<Float>>.stride, index: 1)
                $0.setBytes(&iterations, length: 4, index: 3)
            }
            var compared = 0, close = 0
            for (point, normal) in results where point.w == 1 {
                #expect(normal.w == 1)
                let x = SIMD3<Double>(Double(point.x), Double(point.y), Double(point.z))
                func slope(_ h: Double) -> SIMD3<Double> {
                    var g = SIMD3<Double>()
                    for c in 0..<3 {
                        var e = SIMD3<Double>(); e[c] = h
                        g[c] = Self.mandelboxDistance(x + e, iterations: Int(depth)) - Self.mandelboxDistance(x - e, iterations: Int(depth))
                    }
                    return simd_normalize(g)
                }
                let reference = slope(1e-8)
                guard simd_dot(reference, slope(2e-8)) > 0.9995 else { continue }
                compared += 1
                if simd_dot(reference, SIMD3(Double(normal.x), Double(normal.y), Double(normal.z))) > 0.98 { close += 1 }
            }
            print("deep normals, \(depth) iterations: \(compared) compared, \(close) within 11°")
            #expect(compared > 1000)
            #expect(Double(close) > 0.97 * Double(compared), "\(depth) iterations: \(close) of \(compared)")
        }
    }

    @Test("The hit threshold stops at float spacing, and only when zoomed far in")
    func thresholdFloor() async throws {
        let gpu = try await GPU()
        let floor = try await gpu.run(try await gpu.pipeline("probeFloor"), count: 4, output: 0, of: Float.self) { _ in }
        #expect(floor[0] == 0.0005)                       // ordinary view: unchanged
        #expect(abs(floor[1] / 0.000005 - 1) < 1e-5)      // 100×: unchanged
        #expect(floor[2] == 2 * Float.ulpOfOne)           // deepest zoom, one unit out
        #expect(abs(floor[3] * 65536 / 0.0005 - 1) < 1e-5) // deepest zoom at the origin: unchanged
    }
}
