//
//  SpaceWarpFusionTests.swift
//  ThresholdTests
//
//  Runs of Rotate, Scale and Move reach the GPU as one similarity, and they
//  move past a Sphere Inversion by restating its centre and radius. These tests
//  show the effect (fewer transform steps per distance sample) and measure the
//  fused stack against the authored one in the shader itself: same point, same
//  DE divisor, to float rounding.
//

import Foundation
@preconcurrency import Metal
import simd
import Testing
@testable import Threshold

@Suite("Space warp fusion — similarity runs and inversions")
struct SpaceWarpFusionTests {
    private func rotate(_ degrees: Float, _ axis: SIMD3<Float>) -> SpaceWarpOpValue {
        warpOp(.rotate, strength: degrees, axis: axis)
    }
    private func move(_ offset: SIMD3<Float>, amount: Float = 1) -> SpaceWarpOpValue {
        warpOp(.translate, strength: amount, axis: offset)
    }
    private func scale(_ factor: Float) -> SpaceWarpOpValue { warpOp(.scale, strength: factor) }
    private func inversion(_ centre: SIMD3<Float>, radius: Float, strength: Float = 1) -> SpaceWarpOpValue {
        warpOp(.inversion, strength: strength, p1: radius, axis: centre)
    }
    private func kinds(_ stack: SpaceWarpStack) -> [SpaceWarpKind] {
        withUnsafePointer(to: stack.ops) { tuple in
            tuple.withMemoryRebound(to: SpaceWarpOp.self, capacity: Int(kMaxSpaceWarpOps)) { base in
                (0..<Int(stack.count)).compactMap { SpaceWarpKind(rawValue: base[$0].type) }
            }
        }
    }

    /// Authored stacks with the steps per sample they cost before and after.
    private var cases: [(name: String, ops: [SpaceWarpOpValue], before: Int, after: Int)] {
        let similarity = [rotate(35, SIMD3(0, 1, 0)), move(SIMD3(0.4, -0.2, 0.1)), scale(1.6),
                          rotate(-70, SIMD3(1, 2, 0.5)), move(SIMD3(-0.3, 0.5, 0.2), amount: 0.5), scale(-0.75)]
        let pureRotation = [rotate(90, SIMD3(1, 0, 0)), rotate(90, SIMD3(0, 1, 0)), rotate(45, SIMD3(0, 0, 1))]
        let cancelling = [scale(2), move(SIMD3(1, 0, 0)), move(SIMD3(-1, 0, 0)), scale(0.5), warpOp(.mirror)]
        // The inversion's centre is off the origin, so sample points land in
        // both clamped zones and in the true inversion.
        func around(_ strength: Float) -> [SpaceWarpOpValue] {
            [move(SIMD3(0.3, 0.1, -0.2)), rotate(50, SIMD3(0, 0, 1)), scale(1.4),
             inversion(SIMD3(0.2, -0.4, 0.3), radius: 1.1, strength: strength),
             rotate(-25, SIMD3(1, 1, 0)), scale(0.8), move(SIMD3(0, 0.6, 0))]
        }
        let withInversion = around(1)
        // Below full strength the inversion is a blend, not a Möbius map: it
        // stays, and the steps on each side combine separately.
        let blended = around(0.7)
        let twoInversions = [rotate(20, SIMD3(0, 1, 0)), scale(1.3), inversion(SIMD3(0.5, 0, 0), radius: 0.9),
                             move(SIMD3(0.2, 0.2, 0.2)), rotate(40, SIMD3(1, 0, 0)),
                             inversion(SIMD3(0, -0.3, 0.1), radius: 1.5), scale(0.7), rotate(15, SIMD3(0, 0, 1))]
        let folded = [warpOp(.mirror), rotate(30, SIMD3(0, 1, 0)), move(SIMD3(0.2, 0, 0)),
                      rotate(30, SIMD3(0, 1, 0)), move(SIMD3(0, 0.2, 0)), warpOp(.boxFold)]
        let group = warpGroup([warpOp(.mirror), rotate(25, SIMD3(0, 0, 1)), move(SIMD3(0.15, 0, 0)),
                               rotate(10, SIMD3(1, 0, 0)), move(SIMD3(0, 0.1, 0))], iterations: 3)
        return [
            ("similarity", similarity, 6, 1),
            ("pure rotation", pureRotation, 3, 1),
            ("cancelling", cancelling, 5, 1),
            ("with inversion", withInversion, 7, 1),
            ("two inversions", twoInversions, 8, 2),
            ("between folds", folded, 6, 3),
            ("repeat group", group, 15, 6),
            ("blended inversion", blended, 7, 3),
        ]
    }

    @Test("Fusion runs fewer transform steps per distance sample")
    func fewerSteps() {
        for item in cases {
            #expect(SpaceWarpStackSimplifier.stepsPerSample(item.ops, fusing: false) == item.before, "\(item.name)")
            #expect(SpaceWarpStackSimplifier.stepsPerSample(item.ops, fusing: true) == item.after, "\(item.name)")
            // Idempotent, and the authored stack keeps its length and ids.
            let once = SpaceWarpStackSimplifier.fusingSimilarityRuns(item.ops)
            #expect(once.map(\.id) == item.ops.map(\.id))
            #expect(SpaceWarpStackSimplifier.fusingSimilarityRuns(once) == once, "\(item.name)")
        }
        // One Möbius step is two slots; a run that is a single plain step stays plain.
        #expect(kinds(cSpaceWarpStack(from: cases[0].ops, fusing: true)) == [.mobius, .mobius])
        #expect(kinds(cSpaceWarpStack(from: cases[1].ops, fusing: true)) == [.rotate])
        #expect(kinds(cSpaceWarpStack(from: cases[3].ops, fusing: true)) == [.mobius, .mobius])
        #expect(kinds(cSpaceWarpStack(from: cases[4].ops, fusing: true)) == [.mobius, .mobius, .mobius, .mobius])
        #expect(kinds(cSpaceWarpStack(from: cases[7].ops, fusing: true)) == [.mobius, .mobius, .inversion, .mobius, .mobius])
        #expect(kinds(cSpaceWarpStack(from: cases[2].ops, fusing: true)) == [.mirror])
        // A converted Sphere Inversion keeps its clamp.
        let converted = try? #require(SpaceWarpStackSimplifier.fusingSimilarityRuns(cases[3].ops).first?.general)
        #expect(converted?.inverts == true && converted?.limitsStretch == true)
    }

    @Test("Fusion leaves alone what it cannot restate")
    func guards() {
        let a = rotate(30, SIMD3(0, 1, 0)), b = rotate(40, SIMD3(1, 0, 0)), c = move(SIMD3(1, 0, 0))
        // Off: the packed stack is the authored one.
        #expect(cSpaceWarpStack(from: [a, b], fusing: false).count == 2)
        #expect(cSpaceWarpStack(from: [a, b], fusing: true).count == 1)
        // A music-driven step keeps its own slot and its authored kind.
        var packer = SpaceWarpStackPacker()
        #expect(packer.pack([a, b, c], fusing: true, pinned: [b.id]).count == 3)
        #expect(packer.packedSlotMap[1]?.kind == .rotate)
        #expect(packer.pack([c, a, b], fusing: true, pinned: [c.id]).count == 2)
        #expect(packer.packedSlotMap[0]?.index == 0)
        // A fold between two steps, a group boundary and a +p₀ recurrence all break a run.
        #expect(SpaceWarpStackSimplifier.stepsPerSample([a, warpOp(.mirror), b], fusing: true) == 3)
        #expect(SpaceWarpStackSimplifier.stepsPerSample(warpGroup([a], iterations: 2) + [b], fusing: true) == 3)
        #expect(SpaceWarpStackSimplifier.stepsPerSample(
            warpGroup([a, b], iterations: 2, mode: .mandelboxRecurrence), fusing: true) == 4)
        // A switched-off step between two members does not.
        var off = warpOp(.mirror)
        off.isEnabled = false
        #expect(SpaceWarpStackSimplifier.stepsPerSample([a, off, b], fusing: true) == 1)
        // Inside a repeat group every step can join, the first included: the
        // shape is kept, and a change in iteration colouring is accepted.
        let led = warpGroup([a, b, c, c], iterations: 2)
        #expect(SpaceWarpStackSimplifier.stepsPerSample(led, fusing: true) == 2)
        var back = a
        back.strength = -a.strength
        #expect(SpaceWarpStackSimplifier.stepsPerSample(warpGroup([a, back], iterations: 4), fusing: true) == 0)
        // A result outside the range the packed step holds is not written.
        let huge = [scale(90), scale(90)]
        #expect(SpaceWarpStackSimplifier.fusingSimilarityRuns(huge) == huge)
        // The Shift / Twist form of Möbius never joins a run.
        let shift = warpOp(.mobius, strength: 0.5)
        #expect(SpaceWarpStackSimplifier.stepsPerSample([a, shift, b], fusing: true) == 3)
        // Two different steps become one Möbius step.
        #expect(SpaceWarpStackSimplifier.fusingSimilarityRuns([c, a]).filter(\.isEnabled).map(\.isGeneralMobius) == [true])
    }

    @Test("The shader gives the fused stack the same point and DE divisor")
    func shaderEquivalence() async throws {
        // Points from −3 to 3, a tight cluster at the origin and a far shell.
        var points: [SIMD3<Float>] = []
        var seed: UInt32 = 0x9E3779B9
        func unit() -> Float {
            seed = seed &* 1_664_525 &+ 1_013_904_223
            return Float(seed >> 8) / Float(1 << 24)
        }
        for index in 0..<96 {
            let radius: Float = index < 64 ? 3 : (index < 80 ? 0.15 : 12)
            points.append((SIMD3(unit(), unit(), unit()) * 2 - 1) * radius)
        }
        let all = cases
        // Both clamp zones of every inversion, where it sits after fusion:
        // the factor reaches 20 inside 0.22 R and 0.05 outside 4.5 R.
        for item in all {
            for op in SpaceWarpStackSimplifier.fusingSimilarityRuns(item.ops)
            where op.isEnabled {
                guard let sphere = op.general.flatMap({ $0.inverts ? ($0.centre, $0.radius) : nil })
                        ?? (op.kind == .inversion ? (op.axis, op.p1) : nil) else { continue }
                for reach: Float in [0.05, 0.15, 0.22, 1, 4.4, 6] {
                    let direction = simd_normalize(SIMD3(unit(), unit(), unit()) * 2 - 1)
                    points.append(sphere.0 + direction * reach * sphere.1)
                }
            }
        }
        var stacks: [SpaceWarpStack] = []
        for item in all {
            stacks.append(cSpaceWarpStack(from: item.ops, fusing: false))
            stacks.append(cSpaceWarpStack(from: item.ops, fusing: true))
        }

        let source = try CustomShaderCompiler.synthesizeSource(fractal: nil, spaceWarp: nil, profile: .fragment) + """
        \n kernel void probeFusion(constant SpaceWarpStack* stacks [[buffer(0)]],
                                 constant float3* points [[buffer(1)]], device float4* result [[buffer(2)]],
                                 uint id [[thread_position_in_grid]]) {
            FractalParams params = {};
            params.spaceWarpOps = stacks[id / \(points.count)u].ops;
            params.spaceWarpCount = stacks[id / \(points.count)u].count;
            SpaceTransform r = applySpaceWarpTransform(points[id % \(points.count)u], params);
            result[id] = float4(r.point, r.deScale);
        }
        """
        let device = try #require(MTLCreateSystemDefaultDevice())
        let library = try await device.makeLibrary(source: source, options: nil)
        let function = try await library.makeFunction(name: "probeFusion", constantValues: MTLFunctionConstantValues())
        let pipeline = try await device.makeComputePipelineState(function: function)
        let count = stacks.count * points.count
        let output = try #require(device.makeBuffer(length: count * MemoryLayout<SIMD4<Float>>.stride,
                                                    options: .storageModeShared))
        let queue = try #require(device.makeCommandQueue())
        let command = try #require(queue.makeCommandBuffer())
        let encoder = try #require(command.makeComputeCommandEncoder())
        encoder.setComputePipelineState(pipeline)
        encoder.setBytes(stacks, length: stacks.count * MemoryLayout<SpaceWarpStack>.stride, index: 0)
        encoder.setBytes(points, length: points.count * MemoryLayout<SIMD3<Float>>.stride, index: 1)
        encoder.setBuffer(output, offset: 0, index: 2)
        encoder.dispatchThreads(.init(width: count, height: 1, depth: 1),
                                threadsPerThreadgroup: .init(width: pipeline.threadExecutionWidth, height: 1, depth: 1))
        encoder.endEncoding()
        command.commit()
        await command.completed()
        try #require(command.status == .completed)
        let results = output.contents().bindMemory(to: SIMD4<Float>.self, capacity: count)

        for (index, item) in all.enumerated() {
            var worstPoint: Float = 0, worstDE: Float = 0, moved: Float = 0
            for sample in points.indices {
                let authored = results[(2 * index) * points.count + sample]
                let fused = results[(2 * index + 1) * points.count + sample]
                let size = 1 + simd_length(authored.xyz)
                worstPoint = max(worstPoint, simd_length(authored.xyz - fused.xyz) / size)
                worstDE = max(worstDE, abs(authored.w - fused.w) / max(abs(authored.w), 1e-6))
                moved = max(moved, simd_length(authored.xyz - points[sample]))
            }
            // The stack must do something, or agreement would prove nothing.
            #expect(moved > 0.1 || item.name == "cancelling", "\(item.name) is not a real transform")
            #expect(worstPoint < 2e-5, "\(item.name): point differs by \(worstPoint)")
            #expect(worstDE < 2e-5, "\(item.name): DE divisor differs by \(worstDE)")
            print("fusion \(item.name): \(item.before) → \(item.after) steps/sample, " +
                  "point error \(worstPoint), DE error \(worstDE)")
        }
    }
}

private extension SIMD4<Float> {
    var xyz: SIMD3<Float> { SIMD3(x, y, z) }
}

@Suite("Möbius transform")
struct MobiusTransformTests {
    private typealias V = SIMD3<Double>

    @Test("Möbius packs its shift, radius and half-twist, and only zero shift and twist is skipped")
    func packing() throws {
        var op = warpOp(.mobius, strength: 0.6, p1: 2, p2: 90, axis: SIMD3(0, 0, 3))
        let stack = cSpaceWarpStack(from: [op])
        #expect(stack.count == 1)
        #expect(stack.ops.0.type == 30)
        #expect(stack.ops.0.strength == 0.6)
        #expect(stack.ops.0.p1 == 2)
        #expect(abs(stack.ops.0.p2 - sinf(.pi / 4)) < 1e-6)
        // The unit axis is packed with length 1 + Step Safety (1 unless set).
        #expect(SIMD3(stack.ops.0.axisX, stack.ops.0.axisY, stack.ops.0.axisZ) == SIMD3<Float>(0, 0, 2))
        var careful = op
        careful.stepSafety = 0.5
        #expect(cSpaceWarpStack(from: [careful]).ops.0.axisZ == 1.5)
        #expect(try JSONDecoder().decode(SpaceWarpOpValue.self, from: JSONEncoder().encode(careful)) == careful)
        #expect(!String(decoding: try JSONEncoder().encode(op), as: UTF8.self).contains("stepSafety"))
        // The kind has its own mask bit, apart from the group bit.
        let own = Int32(1) << 30, group = Int32(1) << kSpaceWarpTypeMaskGroupBit
        #expect(spaceWarpTypeMask([op]) == own)
        #expect(spaceWarpTypeMask(warpGroup([op], iterations: 2)) == own | group)
        #expect(kSpaceWarpTypeMaskGroupBit == 31)
        op.strength = 0
        #expect(!SpaceWarpStackSimplifier.isSkipped(op))   // a pure twist still turns space
        op.p2 = 0
        #expect(SpaceWarpStackSimplifier.isSkipped(op))
        // Scene files keep the twist.
        let saved = warpOp(.mobius, strength: -0.4, p1: 1.2, p2: -35, axis: SIMD3(1, 1, 0))
        let restored = try JSONDecoder().decode(SpaceWarpOpValue.self, from: JSONEncoder().encode(saved))
        #expect(restored == saved)
    }

    @Test("The map keeps its sphere and poles, preserves angles, and undoes itself with the opposite shift")
    func geometry() {
        let op = warpOp(.mobius, strength: 0.55, p1: 1.5, p2: 40, axis: SIMD3(0.3, 0.8, -0.4))
        var back = op
        back.strength = -op.strength
        back.p2 = -op.p2
        let n = simd_normalize(V(spaceWarpUnitAxis(op.axis, for: .mobius)))
        // Poles stay put.
        #expect(simd_length(TransformGuideArt.mobius(n * 1.5, op: op) - n * 1.5) < 1e-12)
        #expect(simd_length(TransformGuideArt.mobius(n * -1.5, op: op) + n * 1.5) < 1e-12)
        for i in 0..<64 {
            let height = 1 - 2 * (Double(i) + 0.5) / 64, angle = Double(i) * 2.399963
            let across = sqrt(1 - height * height)
            let direction = V(across * cos(angle), height, across * sin(angle))
            // The sphere of radius R maps onto itself.
            #expect(abs(simd_length(TransformGuideArt.mobius(direction * 1.5, op: op)) - 1.5) < 1e-12)
            // The opposite shift and twist is the inverse map.
            let p = direction * (0.2 + 0.11 * Double(i % 9))
            let image = TransformGuideArt.mobius(p, op: op)
            #expect(simd_length(TransformGuideArt.mobius(image, op: back) - p) < 1e-9)
            // Conformal: a small step in any direction is stretched by the same factor.
            let h = 1e-6
            let lengths = [V(1, 0, 0), V(0, 1, 0), V(0, 0, 1)].map {
                simd_length(TransformGuideArt.mobius(p + $0 * h, op: op) - image) / h
            }
            #expect(abs(lengths[0] - lengths[1]) < 1e-4 * lengths[0])
            #expect(abs(lengths[0] - lengths[2]) < 1e-4 * lengths[0])
        }
    }

    @Test("The shader matches the CPU map, and the step it allows is safe for any scene")
    func shader() async throws {
        func mobius(_ k: Float, _ r: Float, _ twist: Float, _ axis: SIMD3<Float>, safety: Float? = nil) -> SpaceWarpOpValue {
            var op = warpOp(.mobius, strength: k, p1: r, p2: twist, axis: axis)
            op.stepSafety = safety
            return op
        }
        let first = mobius(0.55, 1.5, 40, SIMD3(0.3, 0.8, -0.4))
        // Alone, after a scale, chained, repeated in a group, and before other steps.
        let stacks: [[SpaceWarpOpValue]] = [
            [first],
            [mobius(-0.9, 0.8, 0, SIMD3(0, 1, 0))],
            [mobius(0, 2, -170, SIMD3(1, 0, 0))],
            [mobius(0.95, 1, 180, SIMD3(0, 0, 1))],
            [warpOp(.scale, strength: 3), mobius(0.5, 1, 0, SIMD3(0, 1, 0))],
            [mobius(0.5, 1, 20, SIMD3(0, 1, 0)), mobius(-0.7, 1.2, 0, SIMD3(1, 0, 0))],
            warpGroup([mobius(0.3, 1, 0, SIMD3(0, 1, 0)), warpOp(.rotate, strength: 50, axis: SIMD3(1, 0, 0))], iterations: 2),
            [mobius(0.5, 1, 0, SIMD3(0, 0, 1)), warpOp(.scale, strength: 0.5), warpOp(.rotate, strength: 30, axis: SIMD3(0, 1, 0))],
            [mobius(0.55, 1.5, 40, SIMD3(0.3, 0.8, -0.4), safety: 2)],
            [mobius(0.55, 1.5, 40, SIMD3(0.3, 0.8, -0.4), safety: 0)],
        ]
        func apply(_ stack: [SpaceWarpOpValue], _ start: V) -> V {
            let passes = stack.first?.groupID == nil ? 1 : stack[0].effectiveGroupIterations
            var p = start
            for _ in 0..<passes {
                for op in stack {
                    switch op.kind {
                    case .mobius: p = TransformGuideArt.mobius(p, op: op)
                    case .scale: p *= Double(op.strength)
                    default:
                        let axis = simd_normalize(V(spaceWarpUnitAxis(op.axis, for: .rotate)))
                        p = simd_quatd(angle: Double(op.strength) * .pi / 180, axis: axis).act(p)
                    }
                }
            }
            return p
        }
        var points: [SIMD3<Float>] = []
        for i in 0..<160 {
            // A spiral over spheres from well inside to far outside.
            let height = 1 - 2 * (Double(i) + 0.5) / 160, angle = Double(i) * 2.399963
            let across = sqrt(1 - height * height)
            points.append(SIMD3<Float>(V(across * cos(angle), height, across * sin(angle)) * (0.3 * pow(1.6, Double(i % 8)))))
        }
        let packed = stacks.map { cSpaceWarpStack(from: $0) }
        let source = try CustomShaderCompiler.synthesizeSource(fractal: nil, spaceWarp: nil, profile: .fragment) + """
        \n kernel void probeMobius(constant SpaceWarpStack* stacks [[buffer(0)]],
                                 constant float3* points [[buffer(1)]], device float4* result [[buffer(2)]],
                                 uint id [[thread_position_in_grid]]) {
            FractalParams params = {};
            params.spaceWarpOps = stacks[id / \(points.count)u].ops;
            params.spaceWarpCount = stacks[id / \(points.count)u].count;
            SpaceTransform r = applySpaceWarpTransform(points[id % \(points.count)u], params);
            result[2 * id] = float4(r.point, r.deScale);
            // The curve term, and the step the march takes for a distance of 1.
            result[2 * id + 1] = float4(r.curve, warpedDistance(1.0f, r), 0.0f, 0.0f);
        }
        """
        let device = try #require(MTLCreateSystemDefaultDevice())
        let library = try await device.makeLibrary(source: source, options: nil)
        let function = try await library.makeFunction(name: "probeMobius", constantValues: MTLFunctionConstantValues())
        let pipeline = try await device.makeComputePipelineState(function: function)
        let count = packed.count * points.count
        let output = try #require(device.makeBuffer(length: 2 * count * MemoryLayout<SIMD4<Float>>.stride,
                                                    options: .storageModeShared))
        let queue = try #require(device.makeCommandQueue())
        let command = try #require(queue.makeCommandBuffer())
        let encoder = try #require(command.makeComputeCommandEncoder())
        encoder.setComputePipelineState(pipeline)
        encoder.setBytes(packed, length: packed.count * MemoryLayout<SpaceWarpStack>.stride, index: 0)
        encoder.setBytes(points, length: points.count * MemoryLayout<SIMD3<Float>>.stride, index: 1)
        encoder.setBuffer(output, offset: 0, index: 2)
        encoder.dispatchThreads(.init(width: count, height: 1, depth: 1),
                                threadsPerThreadgroup: .init(width: pipeline.threadExecutionWidth, height: 1, depth: 1))
        encoder.endEncoding()
        command.commit()
        await command.completed()
        try #require(command.status == .completed)
        let results = output.contents().bindMemory(to: SIMD4<Float>.self, capacity: 2 * count)

        for (index, stack) in stacks.enumerated() {
            let images = points.map { apply(stack, V($0)) }
            var worst = 0.0, tightest = Double.infinity
            for a in points.indices {
                let got = results[2 * (index * points.count + a)]
                let extra = results[2 * (index * points.count + a) + 1]
                let scale = Double(got.w), curve = Double(extra.x)
                #expect(got.w.isFinite && got.w > 0 && extra.x.isFinite && extra.x >= 0)
                // The march divides by exactly these two terms.
                #expect(abs(Double(extra.y) - 1 / (scale + curve)) <= 1e-5 / (scale + curve))
                guard simd_length(images[a]) < 500 else { continue }   // next to a point sent to infinity
                worst = max(worst, simd_length(V(SIMD3(got.x, got.y, got.z)) - images[a]) / (1 + simd_length(images[a])))
                guard index != 9 else { continue }   // safety 0 is allowed to overstep
                // Take every other sample b as the nearest surface, with no
                // assumption about where the shape is. The step from a for
                // that distance must not pass b.
                for b in points.indices where b != a && simd_length(images[b]) < 500 {
                    let distance = simd_length(images[a] - images[b])
                    let step = distance / (scale + distance * curve)
                    tightest = min(tightest, simd_length(V(points[a]) - V(points[b])) / max(step, 1e-12))
                }
            }
            #expect(worst < 1e-4, "stack \(index): point differs by \(worst)")
            if index != 9 {
                #expect(tightest > 0.999, "stack \(index): a step overshoots, ratio \(tightest)")
            }
            print("möbius stack \(index): point error \(worst), tightest step ratio \(tightest)")
        }
        // Step Safety scales the curve term and nothing else.
        for a in points.indices {
            let exact = results[2 * a + 1].x
            #expect(abs(results[2 * (8 * points.count + a) + 1].x - 2 * exact) <= 1e-4 * exact)
            #expect(results[2 * (9 * points.count + a) + 1].x == 0)
            #expect(results[2 * (8 * points.count + a)].w == results[2 * a].w)
        }
    }
}

@Suite("Combine Steps — a confirmed rewrite, never automatic")
struct CombineStepsTests {
    @Test("The renderer runs the authored steps unless a caller asks for the rewrite")
    func nothingIsAutomatic() {
        let stack = [warpOp(.rotate, strength: 30), warpOp(.rotate, strength: 40), warpOp(.translate, axis: SIMD3(1, 0, 0))]
        #expect(cSpaceWarpStack(from: stack).count == 3)
        #expect(SpaceWarpStackSimplifier.stepsPerSample(stack) == 3)
        #expect(SpaceWarpStackSimplifier.simplify(stack) == stack)
        let settings = RenderSettings()
        settings.withPersistenceSuppressed { settings.spaceWarpStack = stack }
        #expect(settings.snapshot().spaceWarpStack.count == 3)
    }

    @Test("Combining replaces each run with its shorter equivalent and keeps everything else")
    func rewrite() throws {
        let mirror = warpOp(.mirror)
        var off = warpOp(.twist)
        off.isEnabled = false
        let a = warpOp(.rotate, strength: 30, axis: SIMD3(0, 1, 0)), b = warpOp(.rotate, strength: 40, axis: SIMD3(0, 1, 0))
        let c = warpOp(.translate, axis: SIMD3(1, 0, 0)), d = warpOp(.translate, axis: SIMD3(0, 2, 0))
        let stack = [a, b, mirror, off, c, d]
        let plan = try #require(SpaceWarpStackSimplifier.combiningRuns(stack))
        #expect(plan.before == 5)
        #expect(plan.after == 3)
        #expect(plan.stack.map(\.kind) == [.rotate, .mirror, .twist, .translate])
        #expect(plan.stack.map(\.id) == [a.id, mirror.id, off.id, c.id])
        #expect(plan.stack[2] == off)   // a switched-off step is kept as it was
        #expect(abs(plan.stack[0].strength - 70) < 1e-4)
        #expect(simd_distance(plan.stack[3].axis, SIMD3(1, 2, 0)) < 1e-6)
        // The rewritten stack costs what the plan said and has nothing left to combine.
        #expect(SpaceWarpStackSimplifier.stepsPerSample(plan.stack) == plan.after)
        #expect(SpaceWarpStackSimplifier.combiningRuns(plan.stack) == nil)
        // A music-driven step is left out, and a stack with no run offers nothing.
        #expect(SpaceWarpStackSimplifier.combiningRuns([a, b], pinned: [b.id]) == nil)
        #expect(SpaceWarpStackSimplifier.combiningRuns([a, mirror, c]) == nil)
    }
}

@Suite("General Möbius step — two slots, one step")
struct GeneralMobiusTests {
    private typealias V = SIMD3<Double>

    private func general(inverts: Bool, limits: Bool = false, safety: Float? = nil) -> SpaceWarpOpValue {
        var value = SpaceWarpMobiusValue()
        value.centre = SIMD3(0.3, -0.2, 0.4)
        value.inverts = inverts
        value.radius = 1.3
        value.limitsStretch = limits
        value.scale = -0.8
        value.rotationAxis = SIMD3(1, 2, -0.5)
        value.rotationDegrees = 110
        value.move = SIMD3(-0.4, 0.5, 0.1)
        var op = SpaceWarpOpValue.generalMobius(value)
        op.stepSafety = safety
        return op
    }

    @Test("A general step packs as a head and a tail, and the limit of 8 counts slots")
    func packing() throws {
        let op = general(inverts: true)
        let stack = cSpaceWarpStack(from: [warpOp(.mirror), op, warpOp(.twist)])
        #expect(stack.count == 4)
        #expect(stack.ops.1.type == 30 && stack.ops.2.type == 30)
        #expect(stack.ops.1.groupControl == Int32(kSpaceWarpWideHead | kSpaceWarpMobiusInvert))
        #expect(stack.ops.2.groupControl == Int32(kSpaceWarpWideTail))
        #expect(abs(stack.ops.1.strength + 1.3 * 1.3) < 1e-6)   // −R²: the scale is negative
        let q = SIMD4(stack.ops.2.strength, stack.ops.2.p1, stack.ops.2.p2, stack.ops.1.p2)
        #expect(abs(simd_length_squared(q) - 0.8) < 1e-6 && q.w >= 0)
        #expect(stack.ops.3.type == SpaceWarpKind.twist.rawValue)
        #expect(spaceWarpTypeMask(packed: stack) == spaceWarpTypeMask([warpOp(.mirror), op, warpOp(.twist)]))
        // In a group the header counts slots and keeps the step's own flags.
        let grouped = cSpaceWarpStack(from: warpGroup([warpOp(.mirror), op], iterations: 3))
        #expect(grouped.count == 3)
        #expect(grouped.ops.0.groupControl & Int32(kSpaceWarpGroupLengthMask) == 3)
        #expect(grouped.ops.1.groupControl == Int32(kSpaceWarpWideHead | kSpaceWarpMobiusInvert))
        // Four general steps fill the stack; a fifth step of any kind is dropped whole.
        let full = Array(repeating: op, count: 4).map { step -> SpaceWarpOpValue in var s = step; s.id = UUID(); return s }
        #expect(full.packedSlotTotal == 8)
        #expect(cSpaceWarpStack(from: full + [warpOp(.mirror)]).count == 8)
        #expect(spaceWarpOpsFittingGPUCap(Array(full.prefix(3)) + [warpOp(.mirror), op]).count == 4)
        // Saved with the scene, and no music mapping on this form.
        let restored = try JSONDecoder().decode(SpaceWarpOpValue.self, from: JSONEncoder().encode(op))
        #expect(restored == op && restored.isGeneralMobius)
        #expect(op.musicFieldDescriptors.isEmpty)
        #expect(!SpaceWarpStackSimplifier.isSkipped(op))
        #expect(SpaceWarpStackSimplifier.isSkipped(.generalMobius(SpaceWarpMobiusValue())))
    }

    @Test("The shader matches the CPU map, alone and in a group, and its step is exactly safe")
    func shader() async throws {
        let stacks: [[SpaceWarpOpValue]] = [
            [general(inverts: true)],
            [general(inverts: false)],
            [general(inverts: true, limits: true)],
            [warpOp(.scale, strength: 2), general(inverts: true), warpOp(.rotate, strength: 40, axis: SIMD3(0, 0, 1))],
            warpGroup([warpOp(.rotate, strength: 20, axis: SIMD3(0, 1, 0)), general(inverts: true)], iterations: 2),
            [general(inverts: true), general(inverts: true)],
            [general(inverts: true, safety: 0)],
        ]
        func apply(_ stack: [SpaceWarpOpValue], _ start: V) -> V {
            let passes = stack.first?.groupID == nil ? 1 : stack[0].effectiveGroupIterations
            var p = start
            for _ in 0..<passes {
                for op in stack {
                    switch op.kind {
                    case .mobius: p = TransformGuideArt.mobius(p, op: op)
                    case .scale: p *= Double(op.strength)
                    default:
                        let axis = simd_normalize(V(spaceWarpUnitAxis(op.axis, for: .rotate)))
                        p = simd_quatd(angle: Double(op.strength) * .pi / 180, axis: axis).act(p)
                    }
                }
            }
            return p
        }
        var points: [SIMD3<Float>] = []
        for i in 0..<160 {
            let height = 1 - 2 * (Double(i) + 0.5) / 160, angle = Double(i) * 2.399963
            let across = sqrt(1 - height * height)
            points.append(SIMD3<Float>(V(across * cos(angle), height, across * sin(angle)) * (0.3 * pow(1.6, Double(i % 8)))))
        }
        let packed = stacks.map { cSpaceWarpStack(from: $0) }
        let source = try CustomShaderCompiler.synthesizeSource(fractal: nil, spaceWarp: nil, profile: .fragment) + """
        \n kernel void probeGeneral(constant SpaceWarpStack* stacks [[buffer(0)]],
                                  constant float3* points [[buffer(1)]], device float4* result [[buffer(2)]],
                                  uint id [[thread_position_in_grid]]) {
            FractalParams params = {};
            params.spaceWarpOps = stacks[id / \(points.count)u].ops;
            params.spaceWarpCount = stacks[id / \(points.count)u].count;
            float3 start = points[id % \(points.count)u];
            SpaceTransform r = applySpaceWarpTransform(start, params);
            result[3 * id] = float4(r.point, r.deScale);
            // The point-only and divisor-only walks must agree with the fused one.
            result[3 * id + 1] = float4(applySpaceWarp(start, params), applySpaceWarpDEScale(start, params));
            result[3 * id + 2] = float4(r.curve, 0.0f, 0.0f, 0.0f);
        }
        """
        let device = try #require(MTLCreateSystemDefaultDevice())
        let library = try await device.makeLibrary(source: source, options: nil)
        let function = try await library.makeFunction(name: "probeGeneral", constantValues: MTLFunctionConstantValues())
        let pipeline = try await device.makeComputePipelineState(function: function)
        let count = packed.count * points.count
        let output = try #require(device.makeBuffer(length: 3 * count * MemoryLayout<SIMD4<Float>>.stride,
                                                    options: .storageModeShared))
        let queue = try #require(device.makeCommandQueue())
        let command = try #require(queue.makeCommandBuffer())
        let encoder = try #require(command.makeComputeCommandEncoder())
        encoder.setComputePipelineState(pipeline)
        encoder.setBytes(packed, length: packed.count * MemoryLayout<SpaceWarpStack>.stride, index: 0)
        encoder.setBytes(points, length: points.count * MemoryLayout<SIMD3<Float>>.stride, index: 1)
        encoder.setBuffer(output, offset: 0, index: 2)
        encoder.dispatchThreads(.init(width: count, height: 1, depth: 1),
                                threadsPerThreadgroup: .init(width: pipeline.threadExecutionWidth, height: 1, depth: 1))
        encoder.endEncoding()
        command.commit()
        await command.completed()
        try #require(command.status == .completed)
        let results = output.contents().bindMemory(to: SIMD4<Float>.self, capacity: 3 * count)

        for (index, stack) in stacks.enumerated() {
            let images = points.map { apply(stack, V($0)) }
            var worst = 0.0, walks = 0.0, tightest = Double.infinity
            for a in points.indices {
                let base = 3 * (index * points.count + a)
                let got = results[base], split = results[base + 1]
                let scale = Double(got.w), curve = Double(results[base + 2].x)
                #expect(got.w.isFinite && got.w > 0 && curve.isFinite && curve >= 0)
                guard simd_length(images[a]) < 500 else { continue }
                let size = 1 + simd_length(images[a])
                worst = max(worst, simd_length(V(SIMD3(got.x, got.y, got.z)) - images[a]) / size)
                walks = max(walks, simd_length(V(SIMD3(split.x, split.y, split.z)) - V(SIMD3(got.x, got.y, got.z))) / size)
                walks = max(walks, abs(Double(split.w) - scale) / scale)
                // Step Safety 0 carries no curve term, by design.
                guard index != 6 else { #expect(curve == 0); continue }
                for b in points.indices where b != a && simd_length(images[b]) < 500 {
                    let distance = simd_length(images[a] - images[b])
                    let step = distance / (scale + distance * curve)
                    tightest = min(tightest, simd_length(V(points[a]) - V(points[b])) / max(step, 1e-12))
                }
            }
            #expect(worst < 1e-4, "stack \(index): point differs by \(worst)")
            #expect(walks < 1e-5, "stack \(index): the three stack walks disagree by \(walks)")
            if index != 6 {
                #expect(tightest > 0.999, "stack \(index): a step overshoots, ratio \(tightest)")
            }
            print("general möbius stack \(index): point error \(worst), tightest step ratio \(tightest)")
        }
    }

    @Test("Two true inversions combine into one step, concentric or not")
    func twoInversions() {
        func sphere(_ centre: SIMD3<Float>, _ radius: Float) -> SpaceWarpOpValue {
            var value = SpaceWarpMobiusValue()
            value.centre = centre
            value.inverts = true
            value.radius = radius
            value.limitsStretch = false
            value.rotationAxis = SIMD3(0, 0, 1)
            value.rotationDegrees = 30
            value.scale = 1.2
            value.move = centre + SIMD3(0.1, 0, 0)
            return .generalMobius(value)
        }
        for second in [SIMD3<Float>(0.6, -0.3, 0.2), SIMD3<Float>(0.1, 0, 0)] {
            // The second case inverts about the point the first sends infinity to.
            let stack = [sphere(.zero, 1.1), sphere(second, 0.7), warpOp(.rotate, strength: 25, axis: SIMD3(1, 0, 0))]
            let fused = SpaceWarpStackSimplifier.fusingSimilarityRuns(stack).filter(\.isEnabled)
            #expect(fused.count == 1)
            #expect(fused.first?.general?.inverts == (second != SIMD3<Float>(0.1, 0, 0)))
            var worst = 0.0
            for i in 0..<64 {
                let p = V(sin(Double(i) * 0.7), cos(Double(i) * 0.37), sin(Double(i) * 0.13)) * (0.4 + 0.05 * Double(i))
                var expected = p
                for op in stack {
                    expected = op.general.map { $0.apply(expected) }
                        ?? simd_quatd(angle: 25 * .pi / 180, axis: V(1, 0, 0)).act(expected)
                }
                guard let combined = fused.first?.general, simd_length(expected) < 100 else { continue }
                worst = max(worst, simd_length(combined.apply(p) - expected) / (1 + simd_length(expected)))
            }
            #expect(worst < 1e-5, "combined inversions differ by \(worst)")
        }
    }
}

@Suite("Combine marks — which steps the Transforms page colours")
struct CombineMarkTests {
    @Test("Steps in a run are marked, and an unticked step splits the run")
    func marks() {
        let a = warpOp(.rotate, strength: 30, axis: SIMD3(0, 1, 0)), b = warpOp(.translate, axis: SIMD3(1, 0, 0))
        var c = warpOp(.scale, strength: 1.5)
        let d = warpOp(.rotate, strength: 20, axis: SIMD3(1, 0, 0)), e = warpOp(.translate, axis: SIMD3(0, 1, 0))
        let mirror = warpOp(.mirror)
        var marks = SpaceWarpStackSimplifier.combineMarks([a, b, c, d, e, mirror])
        #expect([a, b, c, d, e].allSatisfy { marks[$0.id] == .combines(.mobius) })
        #expect(marks[mirror.id] == nil)
        // Unticking the middle step leaves two runs, and so two Möbius steps.
        c.keepsSeparate = true
        let split = [a, b, c, d, e, mirror]
        marks = SpaceWarpStackSimplifier.combineMarks(split)
        #expect(marks[c.id] == .keptSeparate)
        #expect([a, b, d, e].allSatisfy { marks[$0.id] == .combines(.mobius) })
        let combined = SpaceWarpStackSimplifier.combiningRuns(split)?.stack ?? []
        #expect(combined.map(\.isGeneralMobius) == [true, false, true, false])
        #expect(combined[1] == c)   // the unticked step is untouched, flag included
        // A run is coloured by what it becomes.
        let turns = [a, d, mirror, b, warpOp(.translate, axis: SIMD3(-1, 0, 0))]
        marks = SpaceWarpStackSimplifier.combineMarks(turns)
        #expect(marks[a.id] == .combines(.mobius) || marks[a.id] == .combines(.step(.rotate)))
        #expect(marks[b.id] == .combines(.nothing))
        let sameAxis = [a, warpOp(.rotate, strength: 10, axis: SIMD3(0, 1, 0))]
        #expect(SpaceWarpStackSimplifier.combineMarks(sameAxis)[a.id] == .combines(.step(.rotate)))
        // A lone step, or an unticked step with no partner, shows nothing.
        #expect(SpaceWarpStackSimplifier.combineMarks([a, mirror, b]).isEmpty)
        var alone = a
        alone.keepsSeparate = true
        #expect(SpaceWarpStackSimplifier.combineMarks([alone, mirror]).isEmpty)
        // The flag is saved only when set.
        #expect((try? JSONDecoder().decode(SpaceWarpOpValue.self, from: JSONEncoder().encode(c))) == c)
        #expect(!String(decoding: (try? JSONEncoder().encode(a)) ?? Data(), as: UTF8.self).contains("keepsSeparate"))
    }
}

@Suite("Combine sample scenes")
struct CombineSampleSceneTests {
    /// `SampleScenes/Combine` at the repo root: scenes for trying Combine by
    /// hand. They are not bundled with the app.
    private static var folder: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("SampleScenes/Combine")
    }

    @MainActor
    @Test("Every sample opens through the app's decoder and combines as its name says")
    func samples() throws {
        // File name prefix → steps per sample before and after Combine.
        let expected: [String: (Int, Int)] = [
            "Combine 1": (6, 1), "Combine 2": (7, 1), "Combine 3": (8, 2), "Combine 4": (7, 3), "Combine 5": (6, 3),
            "Combine 6": (15, 6), "Combine 7": (5, 3), "Combine 8": (5, 1), "Combine 9": (2, 2),
            "Combine 10": (24, 1), "Combine 11": (2, 2), "Combine 12": (2, 2),
            "Combine 13": (3, 2), "Combine 14": (3, 2), "Combine 15": (3, 1), "Combine 16": (4, 2),
            "Combine 17": (5, 3), "Combine 18": (18, 12),
        ]
        // The hint samples show a hint, and so does sample 4, whose Sphere
        // Inversion is below full strength. No other sample does.
        let hinted: Set<String> = ["Combine 4", "Combine 17", "Combine 18"]
        let files = try FileManager.default.contentsOfDirectory(at: Self.folder, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "thresh" }
        #expect(files.count == expected.count)
        for file in files {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let preset = try SceneFileCodec.decode(FractalPreset.self, from: Data(contentsOf: file), decoder: decoder)
            let stack = SceneContentsSummary.warpOps(preset)
            let key = file.lastPathComponent.split(separator: " ").prefix(2).joined(separator: " ")
            let counts = try #require(expected[key], "unexpected sample \(file.lastPathComponent)")
            #expect(stack.packedSlotTotal <= Int(kMaxSpaceWarpOps))
            #expect(SpaceWarpStackSimplifier.stepsPerSample(stack) == counts.0, "\(key)")
            let combined = SpaceWarpStackSimplifier.simplifying(stack)?.stack ?? stack
            #expect(SpaceWarpStackSimplifier.stepsPerSample(combined) == counts.1, "\(key)")
            #expect(combined.packedSlotTotal <= Int(kMaxSpaceWarpOps), "\(key)")
            #expect(SpaceWarpStackSimplifier.potentials(stack).isEmpty != hinted.contains(key), "\(key)")
            // Applied to live settings, the scene keeps every step.
            let settings = RenderSettings()
            settings.withPersistenceSuppressed { preset.apply(to: settings) }
            #expect(settings.spaceWarpStack == stack, "\(key)")
        }
    }
}

@Suite("Möbius by source and sink")
struct MobiusFixedPointTests {
    private typealias V = SIMD3<Double>

    @Test("The map keeps its source and sink, flows from one to the other, and round-trips to the pole form")
    func roundTrip() throws {
        for points in [
            SpaceWarpMobiusFixedPoints(source: SIMD3(0, -1, 0), sink: SIMD3(0, 1, 0), flow: 2, twistDegrees: 0),
            SpaceWarpMobiusFixedPoints(source: SIMD3(0.4, -0.3, 0.2), sink: SIMD3(-0.5, 0.6, 0.1), flow: 3, twistDegrees: 70),
            SpaceWarpMobiusFixedPoints(source: SIMD3(1, 0, 0), sink: SIMD3(-1, 0.5, 0), flow: 1.5, twistDegrees: -120),
        ] {
            let value = try #require(SpaceWarpStackSimplifier.mobiusValue(fixedPoints: points))
            let source = V(points.source), sink = V(points.sink)
            #expect(value.inverts && !value.limitsStretch)
            // Both points stay where they are.
            #expect(simd_length(value.apply(source) - source) < 1e-5)
            #expect(simd_length(value.apply(sink) - sink) < 1e-5)
            // A point near the source moves away from it by the flow factor;
            // repeated, every point ends at the sink.
            let near = source + V(0.001, 0.0007, -0.0004)
            #expect(abs(simd_length(value.apply(near) - source) / simd_length(near - source) - Double(points.flow)) < 0.02)
            var p = V(0.2, 0.1, 0.5)
            for _ in 0..<200 { p = value.apply(p) }
            #expect(simd_length(p - sink) < 1e-4)
            // Read back from the pole form alone, the same points come out.
            var bare = value
            bare.fixedPoints = nil
            let found = try #require(SpaceWarpStackSimplifier.mobiusFixedPoints(of: bare))
            #expect(simd_distance(found.source, points.source) < 1e-3 && simd_distance(found.sink, points.sink) < 1e-3)
            #expect(abs(found.flow - points.flow) < 1e-2)
            let turn = abs(found.twistDegrees - points.twistDegrees)
            #expect(min(turn, 360 - turn) < 0.5)
            // Attaching the points for display leaves the rendered map as it was.
            var shown = bare
            shown.fixedPoints = found
            var packedBare = cSpaceWarpStack(from: [.generalMobius(bare)])
            var packedShown = cSpaceWarpStack(from: [.generalMobius(shown)])
            #expect(withUnsafeBytes(of: &packedBare) { a in withUnsafeBytes(of: &packedShown) { a.elementsEqual($0) } })
            // Saved with the scene.
            let op = SpaceWarpOpValue.generalMobius(value)
            #expect(try JSONDecoder().decode(SpaceWarpOpValue.self, from: JSONEncoder().encode(op)) == op)
        }
    }

    @Test("Maps with no source and sink form say so")
    func unavailable() {
        var limited = SpaceWarpMobiusValue()
        limited.inverts = true
        #expect(SpaceWarpStackSimplifier.mobiusFixedPoints(of: limited) == nil)   // stretch limited
        var mirrored = limited
        mirrored.limitsStretch = false
        #expect(SpaceWarpStackSimplifier.mobiusFixedPoints(of: mirrored) == nil)  // a mirror image
        #expect(SpaceWarpStackSimplifier.mobiusFixedPoints(of: SpaceWarpMobiusValue()) == nil)   // no inversion
        let same = SpaceWarpMobiusFixedPoints(source: .zero, sink: .zero, flow: 2, twistDegrees: 0)
        #expect(SpaceWarpStackSimplifier.mobiusValue(fixedPoints: same) == nil)
    }
}

@Suite("Simplification review — every kind of collapse the app knows")
struct SimplificationReviewTests {
    private typealias V = SIMD3<Double>

    @Test("A repeat group of one similarity becomes one step with the same map")
    func closedForm() throws {
        let body = [warpOp(.rotate, strength: 10, axis: SIMD3(0, 1, 0)), warpOp(.scale, strength: 1.05),
                    warpOp(.translate, axis: SIMD3(0.1, 0, 0))]
        let stack = [warpOp(.mirror)] + warpGroup(body, iterations: 8)
        let marks = SpaceWarpStackSimplifier.review(stack)
        #expect(body.allSatisfy { step in
            marks[stack.first { $0.kind == step.kind && $0.strength == step.strength }!.id]?.kind == .closedForm
        })
        let plan = try #require(SpaceWarpStackSimplifier.simplifying(stack))
        #expect(plan.before == 25 && plan.after == 2)
        #expect(plan.stack.map(\.isGeneralMobius) == [false, true])
        #expect(plan.stack[1].groupID == nil)
        // The one step is the eight passes.
        let combined = try #require(plan.stack[1].general)
        for i in 0..<32 {
            var p = V(sin(Double(i)), cos(Double(i) * 0.7), sin(Double(i) * 0.3)) * 1.5
            let start = p
            for _ in 0..<8 {
                p = simd_quatd(angle: 10 * .pi / 180, axis: V(0, 1, 0)).act(p) * Double(Float(1.05)) + V(Double(Float(0.1)), 0, 0)
            }
            #expect(simd_length(combined.apply(start) - p) < 1e-5)
        }
        // Switched off in the review, the group stays.
        let proposal = try #require(marks.values.first { $0.kind == .closedForm }?.proposal)
        #expect(SpaceWarpStackSimplifier.simplifying(stack, excluding: [proposal]) == nil)
        // A group with a fold, or one that adds its input back, is not one similarity.
        #expect(SpaceWarpStackSimplifier.review(warpGroup(body + [warpOp(.mirror)], iterations: 4))
            .values.allSatisfy { $0.kind != .closedForm })
        #expect(SpaceWarpStackSimplifier.review(warpGroup(body, iterations: 4, mode: .mandelboxRecurrence)).isEmpty)
        // One Rotate repeated is one Rotate.
        let turns = warpGroup([warpOp(.rotate, strength: 15, axis: SIMD3(0, 0, 1))], iterations: 6)
        let turned = try #require(SpaceWarpStackSimplifier.simplifying(turns)?.stack)
        #expect(turned.count == 1 && turned[0].kind == .rotate && abs(turned[0].strength - 90) < 1e-3)
    }

    @Test("Repeated folds and steps that do nothing can be removed, one proposal each")
    func removals() throws {
        var mirrorA = SpaceWarpOpValue(kind: .mirror)
        mirrorA.strength = 1
        var mirrorB = mirrorA
        mirrorB.id = UUID()
        let idle = warpOp(.scale, strength: 1)
        let twist = warpOp(.twist)
        let stack = [mirrorA, mirrorB, idle, twist]
        let marks = SpaceWarpStackSimplifier.review(stack)
        #expect(marks[mirrorA.id] == nil && marks[twist.id] == nil)
        #expect(marks[mirrorB.id]?.kind == .repeated && marks[idle.id]?.kind == .doesNothing)
        let plan = try #require(SpaceWarpStackSimplifier.simplifying(stack))
        #expect(plan.stack == [mirrorA, twist])
        // The renderer already ran these as two steps: nothing gets cheaper.
        #expect(plan.before == 2 && plan.after == 2)
        #expect(plan.rewritten == [mirrorB.id, idle.id])
        let keepIdle = try #require(marks[idle.id]?.proposal)
        #expect(SpaceWarpStackSimplifier.simplifying(stack, excluding: [keepIdle])?.stack == [mirrorA, idle, twist])
        #expect(SpaceWarpStackSimplifier.review(stack, excluding: [keepIdle])[idle.id]?.selected == false)
    }

    @Test("Runs keep working through the general review")
    func runs() throws {
        let a = warpOp(.rotate, strength: 30, axis: SIMD3(0, 1, 0)), b = warpOp(.translate, axis: SIMD3(1, 0, 0))
        var c = warpOp(.scale, strength: 1.5)
        c.keepsSeparate = true
        let d = warpOp(.rotate, strength: 20, axis: SIMD3(1, 0, 0)), e = warpOp(.translate, axis: SIMD3(0, 1, 0))
        let marks = SpaceWarpStackSimplifier.review([a, b, c, d, e])
        #expect([a, b, d, e].allSatisfy { marks[$0.id]?.kind == .closure && marks[$0.id]?.selected == true })
        #expect(marks[c.id]?.selected == false && marks[c.id]?.perStep == true)
        let plan = try #require(SpaceWarpStackSimplifier.simplifying([a, b, c, d, e]))
        #expect(plan.stack.map(\.isGeneralMobius) == [true, false, true])
        #expect(plan.before == 5 && plan.after == 3)
    }
}

@Suite("Simplification preview — render only, never saved")
struct SimplificationPreviewTests {
    @Test("A previewed stack is what renders, and the authored stack is untouched")
    func preview() throws {
        let authored = [warpOp(.rotate, strength: 30, axis: SIMD3(0, 1, 0)), warpOp(.translate, axis: SIMD3(1, 0, 0)),
                        warpOp(.scale, strength: 1.2)]
        let plan = try #require(SpaceWarpStackSimplifier.simplifying(authored))
        let settings = RenderSettings()
        settings.withPersistenceSuppressed { settings.spaceWarpStack = authored }
        let before = settings.snapshot()
        #expect(before.spaceWarpStack.count == 3)

        settings.spaceWarpPreviewStack = plan.stack
        let previewed = settings.snapshot()
        #expect(previewed.spaceWarpStack.count == 2)   // one Möbius step, two slots
        #expect(previewed.spaceWarpTypeMask == spaceWarpTypeMask(plan.stack))
        #expect(settings.spaceWarpStack == authored)

        settings.spaceWarpPreviewStack = nil
        var restored = settings.snapshot().spaceWarpStack, original = before.spaceWarpStack
        #expect(withUnsafeBytes(of: &restored) { a in withUnsafeBytes(of: &original) { a.elementsEqual($0) } })
        #expect(settings.snapshot().spaceWarpTypeMask == before.spaceWarpTypeMask)

        // Any edit of the real stack ends a preview.
        settings.spaceWarpPreviewStack = plan.stack
        settings.withPersistenceSuppressed { settings.spaceWarpStack = authored + [warpOp(.mirror)] }
        #expect(settings.spaceWarpPreviewStack == nil)
        #expect(settings.snapshot().spaceWarpStack.count == 4)
    }
}

@Suite("Absorbed and moves-past rules, and the cases the proof check found")
struct NeighbourRuleTests {
    private typealias V = SIMD3<Double>
    private func rotate(_ d: Float, _ a: SIMD3<Float>) -> SpaceWarpOpValue { warpOp(.rotate, strength: d, axis: a) }
    private func move(_ o: SIMD3<Float>, _ amount: Float = 1) -> SpaceWarpOpValue { warpOp(.translate, strength: amount, axis: o) }
    private func scale(_ f: Float) -> SpaceWarpOpValue { warpOp(.scale, strength: f) }
    private func mirror(_ strength: Float = 1, _ shares: SIMD3<Float> = .one) -> SpaceWarpOpValue {
        warpOp(.mirror, strength: strength, axis: shares)
    }
    private func boxFold(_ limit: Float, _ shares: SIMD3<Float>, hall: Bool = false) -> SpaceWarpOpValue {
        warpOp(.boxFold, strength: 1, p1: limit, p2: hall ? 1 : 0, axis: shares)
    }

    /// Stacks, the kind of rule each exercises, and the steps per sample after.
    private var cases: [(name: String, ops: [SpaceWarpOpValue], kind: SpaceWarpStackSimplifier.SimplificationKind, after: Int)] {
        [
            ("move into mirror", [move(SIMD3(0.3, -0.2, 0.1), 0.5), mirror()], .absorbed, 1),
            ("move into offset fold", [move(SIMD3(0.3, -0.2, 0.1)), warpOp(.offsetFold, strength: 1, axis: SIMD3(0.5, 0.1, 0))],
             .absorbed, 1),
            ("mirror after menger", [warpOp(.mengerFold, strength: 1), mirror(0.6, SIMD3(1, 0.5, 0))], .absorbed, 1),
            ("mirror after offset fold", [warpOp(.offsetFold, strength: 1, axis: SIMD3(0.4, 0, 0.2)), mirror(0.8)], .absorbed, 1),
            ("scale past box fold", [scale(2), boxFold(1, SIMD3(1, 0.8, 0.6)), scale(0.5)], .movesPast, 1),
            ("negative scale past hall of mirrors", [scale(-2), boxFold(0.8, .one, hall: true), move(SIMD3(0.2, 0, 0.1))],
             .movesPast, 2),
            ("scale past plane fold", [scale(1.5), warpOp(.planeFold, strength: 0.7, p1: 0.3, axis: SIMD3(1, -1, 0.3)),
                                       rotate(30, SIMD3(0, 1, 0))], .movesPast, 2),
            ("scale back past offset fold", [rotate(20, SIMD3(0, 0, 1)), warpOp(.offsetFold, strength: 0.7, axis: SIMD3(0.3, 0.2, 0)),
                                             scale(1.4), warpOp(.mengerFold, strength: 1)], .movesPast, 3),
            ("scale past partial mirror", [scale(2), mirror(0.5, SIMD3(1, 0, 1)), scale(3)], .movesPast, 2),
            ("scale past menger", [scale(0.7), warpOp(.mengerFold, strength: 0.4), move(SIMD3(0.1, 0.2, 0))], .movesPast, 2),
        ]
    }

    @Test("Each rule is offered, applies, and can be switched off")
    func rules() throws {
        for item in cases {
            let marks = SpaceWarpStackSimplifier.review(item.ops)
            let proposal = try #require(marks.values.first { $0.kind == item.kind }?.proposal, "\(item.name)")
            let plan = try #require(SpaceWarpStackSimplifier.simplifying(item.ops), "\(item.name)")
            #expect(plan.after == item.after, "\(item.name): \(plan.after)")
            #expect(plan.stack.packedSlotTotal <= item.ops.packedSlotTotal, "\(item.name)")
            // Nothing is left to do, and switched off the pair stays as authored.
            #expect(SpaceWarpStackSimplifier.simplifying(plan.stack) == nil, "\(item.name)")
            let kept = SpaceWarpStackSimplifier.simplifying(item.ops, excluding: [proposal])?.stack ?? item.ops
            for step in item.ops where marks[step.id]?.proposal == proposal {
                #expect(kept.contains(step), "\(item.name)")
            }
        }
        // The restated values, from the derivations.
        let box = try #require(SpaceWarpStackSimplifier.simplifying(cases[4].ops)?.stack)
        #expect(box.count == 1 && box[0].kind == .boxFold && abs(box[0].p1 - 0.5) < 1e-6)
        let offset = try #require(SpaceWarpStackSimplifier.simplifying(cases[0].ops)?.stack)
        #expect(offset.count == 1 && offset[0].kind == .offsetFold && simd_distance(offset[0].axis, SIMD3(0.15, -0.1, 0.05)) < 1e-6)
        let plane = try #require(SpaceWarpStackSimplifier.simplifying(cases[6].ops)?.stack)
        #expect(plane[0].kind == .planeFold && abs(plane[0].p1 - 0.2) < 1e-6)
    }

    @Test("The rules refuse what their derivations do not cover")
    func refusals() {
        func kinds(_ ops: [SpaceWarpOpValue], pinned: Set<UUID> = []) -> Set<String> {
            Set(SpaceWarpStackSimplifier.review(ops, pinned: pinned).values.map { "\($0.kind)" })
        }
        // A negative scale does not pass an absolute value.
        #expect(!kinds([scale(-2), mirror(), move(SIMD3(1, 0, 0))]).contains("movesPast"))
        // The positive Scale on the other side can still cross, going the other way.
        #expect(SpaceWarpStackSimplifier.simplifying([scale(-2), mirror(), scale(3)])?.stack.map(\.kind) == [.scale, .mirror])
        // A box limit that would fall under the packer's floor.
        #expect(!kinds([scale(50), boxFold(0.2, .one), move(SIMD3(1, 0, 0))]).contains("movesPast"))
        // A Scale that already has a partner where it is gains nothing by moving.
        #expect(!kinds([rotate(10, SIMD3(0, 1, 0)), scale(2), mirror(), move(SIMD3(1, 0, 0))]).contains("movesPast"))
        // A Mirror Fold that does not fold every axis fully is not |p + t|.
        #expect(!kinds([move(SIMD3(1, 0, 0)), mirror(1, SIMD3(1, 1, 0))]).contains("absorbed"))
        #expect(!kinds([move(SIMD3(1, 0, 0)), mirror(0.9)]).contains("absorbed"))
        // A partial Menger Fold leaves negative coordinates.
        #expect(!kinds([warpOp(.mengerFold, strength: 0.5), mirror()]).contains("absorbed"))
        // A fold that music can take below full strength makes nothing redundant.
        let menger = warpOp(.mengerFold, strength: 1)
        #expect(!kinds([menger, mirror(0.6)], pinned: [menger.id]).contains("absorbed"))
        let first = mirror()
        #expect(!kinds([first, mirror()], pinned: [first.id]).contains("repeated"))
    }

    @Test("Cases the proof check found stay closed")
    func proofCheck() throws {
        // A clamped inversion whose restated radius would meet the shader's floor.
        let tiny = [scale(20), warpOp(.inversion, strength: 1, p1: 0.05, axis: .zero)]
        #expect(SpaceWarpStackSimplifier.fusingSimilarityRuns(tiny) == tiny)
        // With Inversion off the centre has no effect, in the map and in packing.
        var stale = SpaceWarpMobiusValue()
        stale.centre = SIMD3(1, 0, 0)
        #expect(stale.apply(V(0.2, 0.3, 0.4)) == V(0.2, 0.3, 0.4))
        #expect(SpaceWarpStackSimplifier.isSkipped(.generalMobius(stale)))
        stale.rotationDegrees = 90
        let packed = cSpaceWarpStack(from: [.generalMobius(stale)])
        #expect(packed.ops.0.axisX == 0)
        // A radius from a damaged file stays finite when squared.
        var huge = SpaceWarpMobiusValue()
        huge.inverts = true
        huge.radius = 2e19
        #expect(cSpaceWarpStack(from: [.generalMobius(huge)]).ops.0.strength.isFinite)
        // A step that only does nothing at its current value ends a run while it stays.
        let idle = warpOp(.twist, strength: 0)
        let around = [move(SIMD3(0.3, 0, 0)), idle, scale(2)]
        #expect(SpaceWarpStackSimplifier.fusingSimilarityRuns(around) == around)
        let removal = try #require(SpaceWarpStackSimplifier.review(around)[idle.id]?.proposal)
        #expect(SpaceWarpStackSimplifier.simplifying(around, excluding: [removal]) == nil)
        #expect(SpaceWarpStackSimplifier.simplifying(around)?.stack.map(\.isGeneralMobius) == [true])
        // Step Safety travels with a true inversion into the combined step.
        var careful = SpaceWarpMobiusValue()
        careful.inverts = true
        careful.limitsStretch = false
        var member = SpaceWarpOpValue.generalMobius(careful)
        member.stepSafety = 2
        let fused = SpaceWarpStackSimplifier.fusingSimilarityRuns([scale(2), member, rotate(30, SIMD3(0, 1, 0))])
        #expect(fused.filter(\.isEnabled).map(\.effectiveStepSafety) == [2])
        // Two true inversions do not merge away from the exact setting, nor when
        // nearly concentric, where the combined pole would be too far to compute with.
        var other = SpaceWarpOpValue.generalMobius(careful)
        other.id = UUID()
        #expect(SpaceWarpStackSimplifier.fusingSimilarityRuns([member, other]).filter(\.isEnabled).count == 2)
        var small = careful
        small.radius = 1e-3
        var shifted = small
        shifted.centre = SIMD3(1e-9, 0, 0)
        #expect(SpaceWarpStackSimplifier.fusingSimilarityRuns([.generalMobius(small), .generalMobius(shifted)])
            .filter(\.isEnabled).count == 2)
    }

    @Test("Music-driven and idle steps are never relied on or reached across")
    func barriers() throws {
        func kinds(_ ops: [SpaceWarpOpValue], pinned: Set<UUID> = []) -> Set<String> {
            Set(SpaceWarpStackSimplifier.review(ops, pinned: pinned).values.map { "\($0.kind)" })
        }
        // A music-driven Scale is not moved past a fold restated for one value of it.
        let driven = scale(2)
        let crossing = [driven, boxFold(1, .one), scale(0.5)]
        #expect(kinds(crossing).contains("movesPast"))
        // The other Scale can still cross toward it; the driven one then only
        // joins a run, which removes its mapping with the warning.
        #expect(SpaceWarpStackSimplifier.review(crossing, pinned: [driven.id])[driven.id]?.kind == .closure)
        let lone = [driven, boxFold(1, .one), move(SIMD3(1, 0, 0))]
        #expect(kinds(lone).contains("movesPast") && !kinds(lone, pinned: [driven.id]).contains("movesPast"))
        // An idle step between two steps keeps them apart, whichever rule wants them.
        let idle = rotate(0, SIMD3(0, 0, 1))
        #expect(!kinds([move(SIMD3(1, 0, 0)), idle, mirror()], pinned: [idle.id]).contains("absorbed"))
        #expect(!kinds([mirror(), idle, mirror()], pinned: [idle.id]).contains("repeated"))
        #expect(!kinds([mirror(), idle, mirror()], pinned: [idle.id]).contains("doesNothing"))
        // Unpinned, the idle step is offered for removal first; the pair waits for the next review.
        #expect(kinds([mirror(), idle, mirror()]) == ["doesNothing"])
        // A switched-off step between Scale and fold: no offer that would do nothing.
        var off = warpOp(.twist)
        off.isEnabled = false
        let parted = [scale(2), off, boxFold(1, .one), scale(0.5)]
        #expect(SpaceWarpStackSimplifier.review(parted).isEmpty && SpaceWarpStackSimplifier.simplifying(parted) == nil)
        // A crossing that would not let the Scale combine is not offered.
        let tooBig = [scale(50), mirror(0.5), scale(50)]
        #expect(!kinds(tooBig).contains("movesPast") && SpaceWarpStackSimplifier.simplifying(tooBig) == nil)
        // A repeat group with an idle member waits until that member is gone.
        let waiting = warpGroup([scale(2), mirror(0), scale(0.5)], iterations: 2)
        #expect(!kinds(waiting).contains("closedForm"))
        // What the review marks as selected is what changes.
        for stack in [crossing, parted, tooBig, waiting, [move(SIMD3(1, 0, 0)), mirror(), scale(2), boxFold(1, .one), rotate(20, SIMD3(0, 1, 0))]] {
            let marked = Set(SpaceWarpStackSimplifier.review(stack).filter { $0.value.selected }.keys)
            let changed = SpaceWarpStackSimplifier.simplifying(stack)?.rewritten ?? []
            #expect(changed.isSubset(of: marked) || marked.isEmpty == changed.isEmpty)
        }
    }

    @Test("The shader gives every simplified stack the same point and DE divisor")
    func shaderEquivalence() async throws {
        var all = cases.map { (name: $0.name, ops: $0.ops) }
        all.append(("closed form group", warpGroup([rotate(10, SIMD3(0, 1, 0)), scale(1.05), move(SIMD3(0.05, 0, 0))], iterations: 8)))
        var points: [SIMD3<Float>] = []
        var seed: UInt32 = 0x2545F491
        func unit() -> Float {
            seed = seed &* 1_664_525 &+ 1_013_904_223
            return Float(seed >> 8) / Float(1 << 24)
        }
        // From deep inside every fold limit to well outside, both signs on every axis.
        for index in 0..<192 {
            points.append((SIMD3(unit(), unit(), unit()) * 2 - 1) * [0.2, 1, 3, 9][index % 4])
        }
        var stacks: [SpaceWarpStack] = []
        for item in all {
            stacks.append(cSpaceWarpStack(from: item.ops))
            stacks.append(cSpaceWarpStack(from: try #require(SpaceWarpStackSimplifier.simplifying(item.ops)?.stack)))
        }
        let source = try CustomShaderCompiler.synthesizeSource(fractal: nil, spaceWarp: nil, profile: .fragment) + """
        \n kernel void probeRules(constant SpaceWarpStack* stacks [[buffer(0)]],
                                constant float3* points [[buffer(1)]], device float4* result [[buffer(2)]],
                                uint id [[thread_position_in_grid]]) {
            FractalParams params = {};
            params.spaceWarpOps = stacks[id / \(points.count)u].ops;
            params.spaceWarpCount = stacks[id / \(points.count)u].count;
            SpaceTransform r = applySpaceWarpTransform(points[id % \(points.count)u], params);
            result[id] = float4(r.point, r.deScale);
        }
        """
        let device = try #require(MTLCreateSystemDefaultDevice())
        let library = try await device.makeLibrary(source: source, options: nil)
        let function = try await library.makeFunction(name: "probeRules", constantValues: MTLFunctionConstantValues())
        let pipeline = try await device.makeComputePipelineState(function: function)
        let count = stacks.count * points.count
        let output = try #require(device.makeBuffer(length: count * MemoryLayout<SIMD4<Float>>.stride,
                                                    options: .storageModeShared))
        let queue = try #require(device.makeCommandQueue())
        let command = try #require(queue.makeCommandBuffer())
        let encoder = try #require(command.makeComputeCommandEncoder())
        encoder.setComputePipelineState(pipeline)
        encoder.setBytes(stacks, length: stacks.count * MemoryLayout<SpaceWarpStack>.stride, index: 0)
        encoder.setBytes(points, length: points.count * MemoryLayout<SIMD3<Float>>.stride, index: 1)
        encoder.setBuffer(output, offset: 0, index: 2)
        encoder.dispatchThreads(.init(width: count, height: 1, depth: 1),
                                threadsPerThreadgroup: .init(width: pipeline.threadExecutionWidth, height: 1, depth: 1))
        encoder.endEncoding()
        command.commit()
        await command.completed()
        try #require(command.status == .completed)
        let results = output.contents().bindMemory(to: SIMD4<Float>.self, capacity: count)
        for (index, item) in all.enumerated() {
            var worstPoint: Float = 0, worstDE: Float = 0
            for sample in points.indices {
                let authored = results[(2 * index) * points.count + sample]
                let simplified = results[(2 * index + 1) * points.count + sample]
                let a = SIMD3(authored.x, authored.y, authored.z), b = SIMD3(simplified.x, simplified.y, simplified.z)
                worstPoint = max(worstPoint, simd_length(a - b) / (1 + simd_length(a)))
                worstDE = max(worstDE, abs(authored.w - simplified.w) / max(abs(authored.w), 1e-6))
            }
            #expect(worstPoint < 2e-5, "\(item.name): point differs by \(worstPoint)")
            #expect(worstDE < 2e-5, "\(item.name): DE divisor differs by \(worstDE)")
            print("rule \(item.name): point error \(worstPoint), DE error \(worstDE)")
        }
    }
}

@Suite("Potential simplifications — only when the numbers align")
struct PotentialHintTests {
    private func rotate(_ d: Float, _ a: SIMD3<Float>) -> SpaceWarpOpValue { warpOp(.rotate, strength: d, axis: a) }
    private func move(_ o: SIMD3<Float>) -> SpaceWarpOpValue { warpOp(.translate, strength: 1, axis: o) }
    private func scale(_ f: Float) -> SpaceWarpOpValue { warpOp(.scale, strength: f) }

    @Test("A hint names the value that would simplify the stack, and following it does")
    func hints() throws {
        func after(_ ops: [SpaceWarpOpValue]) -> Int {
            SpaceWarpStackSimplifier.stepsPerSample(SpaceWarpStackSimplifier.simplifying(ops)?.stack ?? ops)
        }
        // A Sphere Inversion below full strength between steps it could join: 3 steps would be 1.
        let inversion = warpOp(.inversion, strength: 0.7, p1: 1.2, axis: SIMD3(0.2, 0, 0))
        let blended = [rotate(30, SIMD3(0, 1, 0)), inversion, scale(1.2)]
        #expect(SpaceWarpStackSimplifier.potentials(blended) == [inversion.id: .fullStrength])
        var full = blended
        full[1].strength = 1
        #expect(after(blended) - after(full) >= 2)

        // Inside a repeat group every saved step counts once per pass.
        let nearly = scale(0.49)
        let scales = warpGroup([warpOp(.mirror), scale(2), nearly], iterations: 4)
        let hint = SpaceWarpStackSimplifier.potentials(scales)
        #expect(hint.count == 1 && hint.values.first == .cancellingScale(0.5))
        var followed = scales
        hint.values.first?.apply(to: &followed[2])
        #expect(followed[2].strength == 0.5 && after(scales) - after(followed) >= 2)
        // A value that two decimals cannot show is still set exactly.
        let third = warpGroup([warpOp(.mirror), scale(3), scale(0.33)], iterations: 4)
        var exact = third
        SpaceWarpStackSimplifier.potentials(third).values.first?.apply(to: &exact[2])
        #expect(exact[2].strength == 1 / Float(3) && after(third) - after(exact) >= 2)

        let back = rotate(-29, SIMD3(0, 1, 0))
        #expect(SpaceWarpStackSimplifier.potentials(warpGroup([warpOp(.mirror), rotate(30, SIMD3(0, 1, 0)), back], iterations: 3))
            .values.first == .cancellingAngle(-30))
        let almost = move(SIMD3(-1, 0.02, 0))
        #expect(SpaceWarpStackSimplifier.potentials(warpGroup([warpOp(.twist), move(SIMD3(1, 0, 0)), almost], iterations: 3))
            .values.first == .oppositeMove(SIMD3(-1, 0, 0)))
        let negative = scale(-2)
        #expect(SpaceWarpStackSimplifier.potentials(warpGroup([warpOp(.twist), negative, warpOp(.mirror), move(SIMD3(1, 0, 0))],
                                                              iterations: 3)).values.first == .positiveScale)
    }

    @Test("No hint for a trivial saving")
    func trivial() {
        // Each of these would save one plain step per sample. Not worth a hint.
        #expect(SpaceWarpStackSimplifier.potentials([scale(2), scale(0.49), warpOp(.mirror)]).isEmpty)
        #expect(SpaceWarpStackSimplifier.potentials([rotate(30, SIMD3(0, 1, 0)), rotate(-29, SIMD3(0, 1, 0)), warpOp(.mirror)]).isEmpty)
        #expect(SpaceWarpStackSimplifier.potentials([move(SIMD3(1, 0, 0)), move(SIMD3(-1, 0.02, 0)), warpOp(.twist)]).isEmpty)
        #expect(SpaceWarpStackSimplifier.potentials([move(SIMD3(0.3, 0, 0)), warpOp(.mirror, strength: 0.9)]).isEmpty)
        // A Scale of −1 with no fold beside it: making it positive only deletes it.
        #expect(SpaceWarpStackSimplifier.potentials(warpGroup([warpOp(.twist), scale(-1)], iterations: 4)).isEmpty)
        // A music-driven step gets no hint.
        let driven = warpOp(.inversion, strength: 0.7, p1: 1.2)
        #expect(SpaceWarpStackSimplifier.potentials([rotate(30, SIMD3(0, 1, 0)), driven, scale(1.2)], pinned: [driven.id]).isEmpty)
        #expect(SpaceWarpStackSimplifier.potentials([scale(-2), warpOp(.mirror), move(SIMD3(1, 0, 0))]).isEmpty)
        // Two Rotates are one Rotate whatever their axes: nothing to gain by aligning them.
        #expect(SpaceWarpStackSimplifier.potentials([rotate(30, SIMD3(0, 1, 0)), rotate(20, SIMD3(0.05, 1, 0)), warpOp(.mirror)]).isEmpty)
    }

    @Test("No hint where the change would gain nothing")
    func noFalseHints() {
        // Nothing to combine with: full strength changes nothing.
        #expect(SpaceWarpStackSimplifier.potentials([warpOp(.inversion, strength: 0.7), warpOp(.twist)]).isEmpty)
        // Already aligned, or nowhere near.
        #expect(SpaceWarpStackSimplifier.potentials([scale(2), scale(0.5), warpOp(.mirror)]).isEmpty)
        #expect(SpaceWarpStackSimplifier.potentials([scale(2), scale(3), warpOp(.mirror)]).isEmpty)
        // A step the user unticked is left alone.
        var kept = scale(0.49)
        kept.keepsSeparate = true
        #expect(SpaceWarpStackSimplifier.potentials([scale(2), kept, warpOp(.mirror)]).isEmpty)
    }
}

@Suite("Sphere Inversion step safety")
struct InversionStepSafetyTests {
    private typealias V = SIMD3<Double>

    /// For every pair of samples (ray position a, nearest surface b), the step
    /// the march takes from a for that distance must not pass b. `curve` off
    /// is the rule before the fix: distance ÷ stretch at a.
    @Test("The march never steps past a surface through a Sphere Inversion")
    func safety() async throws {
        func inversion(_ strength: Float, _ centre: SIMD3<Float> = .zero, radius: Float = 1) -> SpaceWarpOpValue {
            warpOp(.inversion, strength: strength, p1: radius, axis: centre)
        }
        let stacks: [(name: String, ops: [SpaceWarpOpValue])] = [
            ("full strength", [inversion(1)]),
            ("strength 0.7", [inversion(0.7)]),
            ("strength 0.3", [inversion(0.3)]),
            ("off centre, radius 1.6", [inversion(1, SIMD3(0.4, -0.2, 0.3), radius: 1.6)]),
            ("after Scale 2", [warpOp(.scale, strength: 2), inversion(1, SIMD3(0.5, 0, 0))]),
            ("group of two passes", warpGroup([inversion(1, SIMD3(0.3, 0, 0)), warpOp(.rotate, strength: 40, axis: SIMD3(0, 1, 0))], iterations: 2)),
            ("combined into one step", SpaceWarpStackSimplifier.fusingSimilarityRuns(
                [warpOp(.scale, strength: 2), inversion(1, SIMD3(0.5, 0, 0)), warpOp(.rotate, strength: 30, axis: SIMD3(0, 0, 1))])
                .filter(\.isEnabled)),
            ("the same steps, authored", [warpOp(.scale, strength: 2), inversion(1, SIMD3(0.5, 0, 0)),
                                          warpOp(.rotate, strength: 30, axis: SIMD3(0, 0, 1))]),
        ]
        // Shells from inside the inner clamp (0.22 R) to beyond the outer one (4.5 R).
        var points: [SIMD3<Float>] = []
        for i in 0..<220 {
            let height = 1 - 2 * (Double(i) + 0.5) / 220, angle = Double(i) * 2.399963
            let across = sqrt(1 - height * height)
            let radius = [0.05, 0.12, 0.2, 0.25, 0.4, 0.7, 1, 1.6, 2.5, 4, 5, 8][i % 12]
            points.append(SIMD3<Float>(V(across * cos(angle), height, across * sin(angle)) * radius))
        }
        let packed = stacks.map { cSpaceWarpStack(from: $0.ops) }
        let source = try CustomShaderCompiler.synthesizeSource(fractal: nil, spaceWarp: nil, profile: .fragment) + """
        \n kernel void probeInversion(constant SpaceWarpStack* stacks [[buffer(0)]],
                                    constant float3* points [[buffer(1)]], device float4* result [[buffer(2)]],
                                    uint id [[thread_position_in_grid]]) {
            FractalParams params = {};
            params.spaceWarpOps = stacks[id / \(points.count)u].ops;
            params.spaceWarpCount = stacks[id / \(points.count)u].count;
            SpaceTransform r = applySpaceWarpTransform(points[id % \(points.count)u], params);
            result[2 * id] = float4(r.point, r.deScale);
            result[2 * id + 1] = float4(r.curve, warpedDistance(1.0f, r), 0.0f, 0.0f);
        }
        """
        let device = try #require(MTLCreateSystemDefaultDevice())
        let library = try await device.makeLibrary(source: source, options: nil)
        let function = try await library.makeFunction(name: "probeInversion", constantValues: MTLFunctionConstantValues())
        let pipeline = try await device.makeComputePipelineState(function: function)
        let count = packed.count * points.count
        let output = try #require(device.makeBuffer(length: 2 * count * MemoryLayout<SIMD4<Float>>.stride,
                                                    options: .storageModeShared))
        let queue = try #require(device.makeCommandQueue())
        let command = try #require(queue.makeCommandBuffer())
        let encoder = try #require(command.makeComputeCommandEncoder())
        encoder.setComputePipelineState(pipeline)
        encoder.setBytes(packed, length: packed.count * MemoryLayout<SpaceWarpStack>.stride, index: 0)
        encoder.setBytes(points, length: points.count * MemoryLayout<SIMD3<Float>>.stride, index: 1)
        encoder.setBuffer(output, offset: 0, index: 2)
        encoder.dispatchThreads(.init(width: count, height: 1, depth: 1),
                                threadsPerThreadgroup: .init(width: pipeline.threadExecutionWidth, height: 1, depth: 1))
        encoder.endEncoding()
        command.commit()
        await command.completed()
        try #require(command.status == .completed)
        let results = output.contents().bindMemory(to: SIMD4<Float>.self, capacity: 2 * count)
        for (index, item) in stacks.enumerated() {
            var worst = 0.0, withoutCurve = 0.0
            for a in points.indices {
                let ra = results[2 * (index * points.count + a)], extra = results[2 * (index * points.count + a) + 1]
                let image = V(Double(ra.x), Double(ra.y), Double(ra.z)), scale = Double(ra.w), curve = Double(extra.x)
                // The march divides by exactly these two terms.
                #expect(abs(Double(extra.y) - 1 / (scale + curve)) <= 1e-5 / (scale + curve))
                for b in points.indices where b != a {
                    let rb = results[2 * (index * points.count + b)]
                    let distance = simd_length(image - V(Double(rb.x), Double(rb.y), Double(rb.z)))
                    let gap = simd_length(V(points[a]) - V(points[b]))
                    worst = max(worst, distance / (scale + distance * curve) / gap)
                    withoutCurve = max(withoutCurve, distance / scale / gap)
                }
            }
            print("inversion \(item.name): largest step ÷ gap \(worst) (stretch only: \(withoutCurve))")
            #expect(worst < 1.001, "\(item.name): the march steps \(worst) times the gap to the surface")
            // The old rule did overstep; without that this test would prove nothing.
            #expect(withoutCurve > 1.5, "\(item.name)")
        }
        // Combined and authored step alike: same stretch and same curve term.
        for a in points.indices {
            let combined = (results[2 * (6 * points.count + a)].w, results[2 * (6 * points.count + a) + 1].x)
            let authored = (results[2 * (7 * points.count + a)].w, results[2 * (7 * points.count + a) + 1].x)
            #expect(abs(combined.0 - authored.0) <= 2e-5 * authored.0)
            #expect(abs(combined.1 - authored.1) <= 2e-5 * max(authored.1, 1e-3))
        }
    }
}

@Suite("Sphere Fold and Tube Fold step safety")
struct FoldStepSafetyTests {
    private typealias V = SIMD3<Double>

    /// For every pair of samples (ray position a, nearest surface b), the step
    /// the march takes from a for that distance must not pass b. The laws are
    /// proven in Engine/Proofs/ThresholdProofs/StepForm.lean.
    @Test("The march never steps past a surface through a Sphere Fold or Tube Fold")
    func safety() async throws {
        let sphere = warpOp(.sphereFold, strength: 1, p1: 0.5, p2: 1)
        let tube = warpOp(.circle, strength: 1, p1: 0.5, p2: 1, axis: SIMD3(0, 1, 0))
        // `overstepped`: the rule before the fix, distance ÷ stretch, went past.
        let stacks: [(name: String, ops: [SpaceWarpOpValue], overstepped: Bool)] = [
            ("sphere fold", [sphere], true),
            ("sphere fold, strength 0.6", [warpOp(.sphereFold, strength: 0.6, p1: 0.5, p2: 1)], true),
            ("tube fold", [tube], true),
            ("after Scale 2", [warpOp(.scale, strength: 2), sphere], true),
            ("sphere, then tube", [sphere, tube], true),
            ("group of two passes", warpGroup([sphere, warpOp(.scale, strength: 1.5)], iterations: 2), true),
            ("box, sphere, scale group", warpGroup([warpOp(.boxFold, strength: 1, p1: 1), sphere,
                                                    warpOp(.scale, strength: 1.5)], iterations: 2), true),
            ("with a Sphere Inversion", [sphere, warpOp(.inversion, strength: 1, p1: 1, axis: SIMD3(0.4, 0, 0))], true),
            ("no fold", [warpOp(.scale, strength: 2)], false),
        ]
        var points: [SIMD3<Float>] = []
        for i in 0..<220 {
            let height = 1 - 2 * (Double(i) + 0.5) / 220, angle = Double(i) * 2.399963
            let across = sqrt(1 - height * height)
            let radius = [0.05, 0.2, 0.35, 0.5, 0.6, 0.75, 0.9, 1.05, 1.2, 1.6, 2.5, 5][i % 12]
            points.append(SIMD3<Float>(V(across * cos(angle), height, across * sin(angle)) * radius))
        }
        let packed = stacks.map { cSpaceWarpStack(from: $0.ops) }, count = points.count
        let source = try CustomShaderCompiler.synthesizeSource(fractal: nil, spaceWarp: nil, profile: .fragment) + """
        \n kernel void probeFolds(constant SpaceWarpStack* stacks [[buffer(0)]],
                                constant float3* points [[buffer(1)]], device float4* result [[buffer(2)]],
                                uint id [[thread_position_in_grid]]) {
            // x: the largest step ÷ gap over every surface point; y: the same without the fix.
            constant SpaceWarpStack& stack = stacks[id / \(count)u];
            FractalParams params = {};
            params.spaceWarpOps = stack.ops;
            params.spaceWarpCount = stack.count;
            float3 a = points[id % \(count)u];
            SpaceTransform r = applySpaceWarpTransform(a, params);
            float2 worst = 0.0f;
            for (uint i = 0; i < \(count)u; ++i) {
                float gap = length(points[i] - a);
                if (gap == 0.0f) continue;
                float d = length(applySpaceWarpTransform(points[i], params).point - r.point);
                float scale = r.deScale + d * r.curve;
                worst = max(worst, float2(warpedDistance(d, r), d / scale) / gap);
                if (abs(warpedDivisor(d, r) * warpedDistance(d, r) - d) > 1e-5f * d) worst.x = INFINITY;
            }
            result[id] = float4(worst, 0.0f, 0.0f);
        }
        """
        let device = try #require(MTLCreateSystemDefaultDevice())
        let library = try await device.makeLibrary(source: source, options: nil)
        let function = try await library.makeFunction(name: "probeFolds", constantValues: MTLFunctionConstantValues())
        let pipeline = try await device.makeComputePipelineState(function: function)
        let total = packed.count * count
        let output = try #require(device.makeBuffer(length: total * MemoryLayout<SIMD4<Float>>.stride,
                                                    options: .storageModeShared))
        let queue = try #require(device.makeCommandQueue())
        let command = try #require(queue.makeCommandBuffer())
        let encoder = try #require(command.makeComputeCommandEncoder())
        encoder.setComputePipelineState(pipeline)
        encoder.setBytes(packed, length: packed.count * MemoryLayout<SpaceWarpStack>.stride, index: 0)
        encoder.setBytes(points, length: count * MemoryLayout<SIMD3<Float>>.stride, index: 1)
        encoder.setBuffer(output, offset: 0, index: 2)
        encoder.dispatchThreads(.init(width: total, height: 1, depth: 1),
                                threadsPerThreadgroup: .init(width: pipeline.threadExecutionWidth, height: 1, depth: 1))
        encoder.endEncoding()
        command.commit()
        await command.completed()
        try #require(command.status == .completed)
        let results = output.contents().bindMemory(to: SIMD4<Float>.self, capacity: total)
        for (index, item) in stacks.enumerated() {
            let rows = (0..<count).map { results[index * count + $0] }
            let worst = rows.map(\.x).max()!, before = rows.map(\.y).max()!
            print("fold \(item.name): largest step ÷ gap \(worst) (stretch only: \(before))")
            #expect(worst < 1.001, "\(item.name): the march steps \(worst) times the gap to the surface")
            #expect((before > 1.05) == item.overstepped, "\(item.name): \(before)")
        }
    }
}
