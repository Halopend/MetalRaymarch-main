import Foundation
@preconcurrency import Metal
import simd
import Testing
@testable import Threshold

@Suite("Raymarch visibility")
struct RaymarchVisibilityTests {
    @Test("Camera motion and guide starts preserve folded struts and grazing silhouettes")
    func firstVisibleSurface() async throws {
        // TEST_SCENE's Box Frame and camera, sampled on a 320 × 180 grid.
        // Each selected ray first encounters a strut on a Z face.
        // Rotation about Z preserves that plane, so we can intersect it exactly
        // without evaluating either the distance estimator or the repeat warp.
        let size: Float = 1.1136129, edge: Float = 0.07666265
        let factor: Float = 3.1270566, phase: Float = 0.78385174
        let scale: Float = 0.5594914
        let saved = simd_quatf(ix: -0.031746306, iy: -0.7296741, iz: -0.033954833, r: 0.6822133).normalized
        let yAxis = SIMD3<Float>(0, 1, 0)
        // A band that holds the whole frame shows the same picture wherever it
        // begins, so the rays with another start must land where that start is 1.
        let probes: [(yaw: Float, x: Float, y: Float, octave: Float, kind: SpaceWarpKind, start: Float)] = [
            (0, 163, 83, -2, .spiralRepeat, 1),
            (7, 150, 59, -1, .spiralRepeat, 1),
            (7, 226, 174, 1, .spiralRepeat, 1), // exits into the larger frame on the far side
            (7, 150, 59, -1, .spiralRepeat, 0.7),
            (7, 226, 174, 1, .spiralRepeat, 1.3),
            (7, 163, 62, -1, .scaleRepeat, 1),
            (7, 163, 62, -1, .scaleRepeat, 0.7),
            (7, 163, 62, -1, .scaleRepeat, 1.3),
        ]
        var rays: [SIMD3<Float>] = []
        var stacks: [SpaceWarpStack] = []
        var expected: [Float] = []
        for p in probes {
            let rotation = simd_quatf(angle: -p.yaw * .pi / 180, axis: yAxis)
                * saved * simd_quatf(angle: -.pi / 2, axis: yAxis)
            let origin = rotation.inverse.act(SIMD3(0, 0, 3 / scale))
            let xy = SIMD2(p.x - 159.5, 89.5 - p.y) * (tanf(.pi / 6) / 90)
            let direction = rotation.inverse.act(simd_normalize(SIMD3(xy, -1)))
            let faceZ = (p.octave < 0 ? -size : size - 2 * edge) * powf(factor, p.octave + phase)
            expected.append((faceZ - origin.z) / direction.z)
            rays += [origin, direction]
            var op = warpOp(p.kind, strength: p.kind == .spiralRepeat ? 25 : 1, p1: factor, p2: phase,
                            axis: p.kind == .spiralRepeat ? SIMD3(0, 0, 0.015464669) : SIMD3(p.start, 1, 0))
            if p.kind == .spiralRepeat { op.p3 = p.start }
            stacks.append(cSpaceWarpStack(from: [op]))
        }

        // Partially folded Box Frame, sampled on a 640 × 360 grid. Both
        // rays cross a Kaleidoscope seam before reaching a horizontal
        // strut. The Y-axis fold leaves its inner face at y = 1 - 2×0.1.
        let foldedView = simd_quatf(ix: -0.010499594, iy: -0.0014996765, iz: -0.000015767757, r: 0.99994373).normalized
            * simd_quatf(angle: -.pi / 2, axis: yAxis)
        let eye = foldedView.inverse.act(SIMD3(0, 0, 3))
        let fold = warpOp(.kaleidoscope, strength: 0.29011193, p1: 9.705894)
        for pixel in [SIMD2<Float>(202, 114), SIMD2<Float>(448, 104)] {
            let xy = (pixel - SIMD2(319.5, 179.5)) * SIMD2(1, -1) * (tanf(.pi / 6) / 180)
            let direction = foldedView.inverse.act(simd_normalize(SIMD3(xy, -1)))
            expected.append((0.8 - eye.y) / direction.y)
            rays += [eye, direction]
            stacks.append(cSpaceWarpStack(from: [fold]))
        }

        // Unwarped unit box. From (0,0,3) the closest corner is (1,0,1).
        // At the first slope the ray misses that corner by 0.0102, inside
        // the cone radius of 0.0109. A different start used to skip the
        // entire contact. The second ray clears the cone and must miss.
        for slope: Float in [0.5057, 0.51] {
            rays += [SIMD3(0, 0, 3), simd_normalize(SIMD3(slope, 0, -1))]
            stacks.append(SpaceWarpStack())
            expected.append(slope == 0.5057 ? sqrtf(5) : .infinity)
        }

        // The front face of the same box stays two world units from the
        // eye. Check both sides of a binary scale change and the camera
        // zoom limit, with a nonzero dither and all three guide modes.
        let firstZoomRay = expected.count
        for zoom: Float in [511, 512, 513, 4096, RenderSettings.infiniteZoomMaxScale] {
            let eyeZ = 1 + 2 / zoom
            rays += [SIMD3(0, 0, eyeZ), SIMD3(0, 0, -1)]
            stacks.append(SpaceWarpStack())
            expected.append(eyeZ - 1)
        }

        let source = try CustomShaderCompiler.synthesizeSource(fractal: nil, spaceWarp: nil, profile: .fragment) + """
        \n kernel void probeVisibility(constant SpaceWarpStack* stacks [[buffer(0)]],
                                     constant float3* rays [[buffer(1)]], device float2* result [[buffer(2)]],
                                     uint id [[thread_position_in_grid]]) {
            uint ray = id / 12;
            float3 origin = rays[2 * ray], direction = rays[2 * ray + 1];
            FractalParams params = {};
            params.spaceWarpOps = stacks[ray].ops;
            params.spaceWarpCount = stacks[ray].count;
            bool frame = params.spaceWarpCount > 0;
            bool kaleido = frame && warpOpType(params.spaceWarpOps[0]) == \(SpaceWarpKind.kaleidoscope.rawValue);
            bool repeated = frame && !kaleido;
            FormulaParams fp = {};
            fp.params[0] = frame ? 14 : 1; // Box Frame or box
            fp.params[1] = repeated ? \(size)f : 1.0f;
            fp.params[2] = repeated ? \(edge)f : (kaleido ? 0.1f : 0.0f);
            const int type = FractalTypeConstructionPrimitive;
            // Cold, normal warm start, and a guide looking through a gap
            // in the previous copy. The latter must stop at the first seam.
            uint mode = (id % 12) / 4;
            float start = -1.0f;
            if (mode == 1) start = frame ? MapUnified(origin, params, 8, type, fp) : 1.0f;
            if (mode == 2) start = repeated ? 20.0f : 1.83f;
            bool zoomed = ray >= \(firstZoomRay)u;
            float unit = zoomed ? (origin.z - 1.0f) * 0.5f : 1.0f;
            if (zoomed && start > 0) start *= unit;
            const float pixel = 2.0f * tan(M_PI_F / 6.0f) / 1080.0f;
            // The broken Kaleidoscope struts reproduced even with the cone off.
            const float cone = kaleido ? 0.0f : 0.7593177f * 6.0f * pixel;
            SceneResult hit = SceneWithCache(origin, direction, zoomed ? float2(71, 29) : float2(0), 1.0f, 200, 0.0f,
                params, 8, 0.0f, type, fp, 8, 0.0f, float3(0), 1.0f, 12.0f / \(scale)f,
                (id & 2u) != 0, unit, 1.2f, 1.0f, 0.05f, cone, -1.0f, int(id & 1u), pixel, start, -1.0f, frame);
            result[id] = float2(hit.distGlow.x, hit.clearT);
        }
        """
        let device = try #require(MTLCreateSystemDefaultDevice())
        let library = try await device.makeLibrary(source: source, options: nil)
        let function = try await library.makeFunction(name: "probeVisibility", constantValues: MTLFunctionConstantValues())
        let pipeline = try await device.makeComputePipelineState(function: function)
        let count = expected.count * 12
        let output = try #require(device.makeBuffer(length: count * MemoryLayout<SIMD2<Float>>.stride, options: .storageModeShared))
        let queue = try #require(device.makeCommandQueue())
        let command = try #require(queue.makeCommandBuffer())
        let encoder = try #require(command.makeComputeCommandEncoder())
        encoder.setComputePipelineState(pipeline)
        encoder.setBytes(stacks, length: stacks.count * MemoryLayout<SpaceWarpStack>.stride, index: 0)
        encoder.setBytes(rays, length: rays.count * MemoryLayout<SIMD3<Float>>.stride, index: 1)
        encoder.setBuffer(output, offset: 0, index: 2)
        encoder.dispatchThreads(.init(width: count, height: 1, depth: 1),
                                threadsPerThreadgroup: .init(width: pipeline.threadExecutionWidth, height: 1, depth: 1))
        encoder.endEncoding()
        command.commit()
        await command.completed()
        try #require(command.status == .completed)
        let results = output.contents().bindMemory(to: SIMD2<Float>.self, capacity: count)
        for id in 0..<count {
            let t = expected[id / 12]
            let depth = results[id].x
            if t.isInfinite {
                #expect(depth > 900)
                continue
            }
            // The cone can stop slightly early. A jump to a farther strut,
            // a miss, or treating an empty octave boundary as a hit must fail.
            #expect(abs(depth - t) < 0.01 * t,
                    "Ray \(id / 12), mode \(id % 12) expected \(t), got \(depth)")
            #expect(results[id].y <= depth, "Guide advanced past the first hit")
        }
    }
}
