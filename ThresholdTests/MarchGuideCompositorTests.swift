#if os(macOS)
import Foundation
import Metal
import simd
import Testing
@testable import Threshold

/// Runs the visionOS compositor's march-guide path on the Mac GPU: the real
/// `vertexShader` / `fragmentShader` pair, two eyes by vertex amplification
/// into a layered target, through a rasterization rate map, with `MarchGuide`
/// driving the buffers exactly as `Renderer.renderFrame` does.
///
/// It cannot stand in for a headset (the rate map, the poses and the scene are
/// synthetic), but it is the only place this shader path executes off device.
/// Each case renders a frame, moves the head, and compares the warm second
/// frame against the same frame rendered cold.
@Suite("March guide, compositor path", .serialized)
struct MarchGuideCompositorTests {
    private static let screen = 1024

    private struct Frame {
        var readEnabled: Bool
        /// Per eye, linear view distance per physical pixel; 0 = miss.
        var distance: [[Float]]
        var width: Int
        var height: Int
        var stepsPerHit: Double
    }

    private struct Difference {
        var hits = 0
        /// Cold hit, warm missed or landed clearly farther.
        var lost = 0
        /// Lost with every neighbour a cold hit at a similar distance: a hole
        /// in a surface rather than a moved silhouette.
        var lostInterior = 0
        /// Warm hit clearly nearer than cold, or where cold missed.
        var gained = 0
    }

    private final class Fixture {
        let scene: StereoSceneFixture
        let depthState: MTLDepthStencilState
        let rateMap: MTLRasterizationRateMap
        let widestSpacing: Float
        let color: MTLTexture
        let depth: MTLTexture
        /// Logical size the guide's grid is laid over; larger than the screen
        /// makes the cells smaller than 4 × 4 pixels.
        var gridSize = MarchGuideCompositorTests.screen

        var device: MTLDevice { scene.device }

        init?(edgeRate: Float) async throws {
            guard let scene = try await StereoSceneFixture.make(colorFormat: .rgba8Unorm,
                                                                screenSize: MarchGuideCompositorTests.screen) else {
                return nil
            }
            self.scene = scene
            depthState = try scene.depthState(.always)

            // Full rate in the middle, `edgeRate` held across the outer quarters, per axis.
            let rates: [Float] = [edgeRate, edgeRate, (edgeRate + 1) / 2, 1, 1, (edgeRate + 1) / 2, edgeRate, edgeRate]
            let rateMap = try scene.rateMap(layers: [(rates, rates), (rates, rates)])
            self.rateMap = rateMap
            // Widest spacing the map really produces, in logical pixels per physical pixel.
            var widest: Float = 0
            let physical = rateMap.physicalSize(layer: 0)
            for x in 0..<(physical.width - 1) {
                let a = rateMap.screenCoordinates(physicalCoordinates: MTLCoordinate2D(x: Float(x) + 0.5, y: 0.5), layer: 0)
                let b = rateMap.screenCoordinates(physicalCoordinates: MTLCoordinate2D(x: Float(x) + 1.5, y: 0.5), layer: 0)
                widest = max(widest, b.x - a.x)
            }
            widestSpacing = widest

            color = try scene.arrayTexture(.rgba8Unorm, width: physical.width, height: physical.height,
                                           storage: .shared, usage: .renderTarget)
            depth = try scene.arrayTexture(.depth32Float, width: physical.width, height: physical.height,
                                           storage: .shared, usage: .renderTarget)
        }

        func eyes(head: SIMD3<Float>, yaw: Float, hand: HandFieldParams = .off, startShift: Float = 0) -> UniformsArray {
            scene.eyes(head: head, yaw: yaw, hand: hand, startShift: startShift)
        }

        func render(_ eyes: UniformsArray, guide: MarchGuide) async throws -> Frame {
            let uniforms = try scene.uniformsBuffer(eyes)
            let counters = scene.counters
            memset(counters.contents(), 0, 8)
            var params = MarchGuideStereoParams()
            try await scene.run { command in
                params = guide.beginStereoFrame(eyes: eyes, eyeCount: 2,
                                                viewportWidth: gridSize, viewportHeight: gridSize)
                guide.encodeClear(commandBuffer: command)

                let pass = MTLRenderPassDescriptor()
                pass.colorAttachments[0].texture = color
                pass.colorAttachments[0].loadAction = .clear
                pass.colorAttachments[0].storeAction = .store
                pass.depthAttachment.texture = depth
                pass.depthAttachment.loadAction = .clear
                pass.depthAttachment.clearDepth = 0
                pass.depthAttachment.storeAction = .store
                pass.rasterizationRateMap = rateMap
                pass.renderTargetArrayLength = 2
                let encoder = try #require(command.makeRenderCommandEncoder(descriptor: pass))
                scene.bindScene(to: encoder, uniforms: uniforms, guide: guide, guideParams: params)
                // A direct draw: the upscale buffers are declared by the
                // shaders regardless and must be bound.
                FoveatedUpscale.bindDisabled(to: encoder)
                encoder.setDepthStencilState(depthState)
                encoder.setCullMode(.none)
                encoder.setViewports([scene.screenViewport, scene.screenViewport])
                var mappings = (0..<2).map {
                    MTLVertexAmplificationViewMapping(viewportArrayIndexOffset: UInt32($0), renderTargetArrayIndexOffset: UInt32($0))
                }
                encoder.setVertexAmplificationCount(2, viewMappings: &mappings)
                encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: StereoSceneFixture.wallVertexCount)
                encoder.endEncoding()
                guide.encodeReduce(commandBuffer: command)
            }

            let width = depth.width, height = depth.height
            // depth = wzScale / D - zScale for a hit at view distance D; a miss writes ~0.
            let zScale = scene.projection.columns.2.z, wzScale = scene.projection.columns.3.z
            var distance: [[Float]] = []
            for eye in 0..<2 {
                var raw = [Float](repeating: 0, count: width * height)
                raw.withUnsafeMutableBytes {
                    depth.getBytes($0.baseAddress!, bytesPerRow: width * 4, bytesPerImage: width * height * 4,
                                   from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, slice: eye)
                }
                distance.append(raw.map { $0 < 1e-5 ? 0 : wzScale / ($0 + zScale) })
            }
            let counts = counters.contents().bindMemory(to: UInt32.self, capacity: 2)
            return Frame(readEnabled: params.eyes.0.guide.readEnabled != 0 && params.eyes.1.guide.readEnabled != 0,
                         distance: distance, width: width, height: height,
                         stepsPerHit: counts[1] > 0 ? Double(counts[0]) / Double(counts[1]) : 0)
        }

        /// Renders `first` until the guide can be read (its reduce pipeline
        /// compiles in the background), then `second` warm, and `second` again
        /// on a fresh guide for the cold reference. `shifted` is `second` with
        /// every ray started a little farther along, cold: its difference from
        /// `cold` is what moving a ray's first sample through open space does
        /// to this scene with no guide involved.
        func warmAndCold(first: UniformsArray, second: UniformsArray,
                         shifted: UniformsArray) async throws -> (warm: Frame, cold: Frame, shifted: Frame) {
            let guide = MarchGuide(device: device, eyeCount: 2)
            var primed = false
            for _ in 0..<400 where !primed {
                primed = try await render(first, guide: guide).readEnabled
                if !primed { try await Task.sleep(for: .milliseconds(25)) }
            }
            try #require(primed, "The guide never became readable")
            let warm = try await render(second, guide: guide)
            let cold = try await render(second, guide: MarchGuide(device: device, eyeCount: 2))
            let other = try await render(shifted, guide: MarchGuide(device: device, eyeCount: 2))
            return (warm, cold, other)
        }
    }

    private static func compare(warm: Frame, cold: Frame) -> Difference {
        var result = Difference()
        let width = cold.width, height = cold.height
        func clearlyFarther(_ a: Float, than b: Float) -> Bool { a == 0 || a > b * 1.03 + 0.02 }
        for eye in 0..<2 {
            let c = cold.distance[eye], w = warm.distance[eye]
            for y in 0..<height {
                for x in 0..<width {
                    let i = y * width + x
                    if c[i] > 0 { result.hits += 1 }
                    if c[i] > 0, clearlyFarther(w[i], than: c[i]) {
                        result.lost += 1
                        var interior = x > 0 && y > 0 && x < width - 1 && y < height - 1
                        if interior {
                            for dy in -1...1 {
                                for dx in -1...1 {
                                    let n = c[(y + dy) * width + x + dx]
                                    if n == 0 || abs(n - c[i]) > c[i] * 0.03 + 0.02 { interior = false }
                                }
                            }
                        }
                        if interior { result.lostInterior += 1 }
                    } else if w[i] > 0, clearlyFarther(c[i], than: w[i]) {
                        result.gained += 1
                    }
                }
            }
        }
        return result
    }

    /// Compares warm against cold, prints both that and the shifted-start
    /// floor, and returns them.
    private static func measure(_ label: String,
                                _ frames: (warm: Frame, cold: Frame, shifted: Frame)) -> (guide: Difference, floor: Difference) {
        let guide = compare(warm: frames.warm, cold: frames.cold)
        let floor = compare(warm: frames.shifted, cold: frames.cold)
        let pixels = 2 * frames.cold.width * frames.cold.height
        print("March guide compositor [\(label)]: \(frames.cold.width)x\(frames.cold.height) physical px per eye, "
            + "\(guide.hits) of \(pixels) hit; steps per hit cold \(String(format: "%.2f", frames.cold.stepsPerHit)) "
            + "warm \(String(format: "%.2f", frames.warm.stepsPerHit)); warm vs cold: lost \(guide.lost) "
            + "(interior \(guide.lostInterior)), gained \(guide.gained); shifted start: lost \(floor.lost) "
            + "(interior \(floor.lostInterior)), gained \(floor.gained)")
        return (guide, floor)
    }

    /// The guide may change which marginal rays hit no more than moving the
    /// rays' start through open space already does.
    private static func expectNoHoles(_ guide: Difference, floor: Difference) {
        #expect(guide.lostInterior <= 2 * floor.lostInterior + 8)
        #expect(guide.lost <= 2 * floor.lost + guide.hits / 2000)
    }

    private func frames(_ fixture: Fixture, firstHand: HandFieldParams = .off,
                        secondHand: HandFieldParams = .off,
                        headMoves: Bool = true) async throws -> (warm: Frame, cold: Frame, shifted: Frame) {
        let head = headMoves ? Self.movedHead : Self.head
        let yaw = headMoves ? Self.movedYaw : 0
        return try await fixture.warmAndCold(
            first: fixture.eyes(head: Self.head, yaw: 0, hand: firstHand),
            second: fixture.eyes(head: head, yaw: yaw, hand: secondHand),
            // The head is over 2.5 from anything; 0.4 is open for every ray.
            shifted: fixture.eyes(head: head, yaw: yaw, hand: secondHand, startShift: 0.4))
    }

    private static let head = SIMD3<Float>(0.2, 0.3, 7)
    private static let movedHead = SIMD3<Float>(0.212, 0.305, 6.985)
    private static let movedYaw: Float = 0.004

    @Test("A moving head reads the guide through a foveated rate map without opening holes")
    func foveatedHeadMotion() async throws {
        guard let fixture = try await Fixture(edgeRate: 0.15) else { return }
        let frames = try await frames(fixture)
        let (guide, floor) = Self.measure("head motion, edge rate 0.15, widest spacing \(fixture.widestSpacing) px", frames)
        #expect(frames.warm.readEnabled)
        #expect(guide.hits > 20_000, "The fixture should show a surface")
        #expect(guide.hits < 2 * frames.cold.width * frames.cold.height * 9 / 10, "…and some sky around it")
        // The guide must actually shorten the march.
        #expect(frames.warm.stepsPerHit < frames.cold.stepsPerHit * 0.9)
        Self.expectNoHoles(guide, floor: floor)
    }

    @Test("A still head reads the finest level where peripheral fragments are wider than a cell")
    func foveatedStillHead() async throws {
        guard let fixture = try await Fixture(edgeRate: 0.15) else { return }
        // 2-pixel cells: an edge fragment spans two to three of them, so a
        // fragment that wrote only its own cell would leave the rest unwritten.
        fixture.gridSize = Self.screen * 2
        let frames = try await frames(fixture, headMoves: false)
        let (guide, floor) = Self.measure("still head, 2 px cells", frames)
        #expect(frames.warm.readEnabled)
        #expect(frames.warm.stepsPerHit < frames.cold.stepsPerHit * 0.9)
        Self.expectNoHoles(guide, floor: floor)
    }

    @Test("Fragments too wide to write their cells turn the guide off for the next frame")
    func overflowDisablesReads() async throws {
        guard let fixture = try await Fixture(edgeRate: 0.15) else { return }
        // Metal on this GPU does not thin a rate map past about 6 logical
        // pixels per physical pixel, which 4-pixel cells absorb. Cells of one
        // pixel put the edge fragments over kMarchGuideMaxSplat instead.
        fixture.gridSize = Self.screen * 4
        try #require(fixture.widestSpacing > 4.5)
        let frames = try await frames(fixture)
        _ = Self.measure("overflow, 1 px cells", frames)
        #expect(frames.warm.readEnabled, "The CPU side cannot see the overflow; the shader must")
        #expect(frames.warm.distance == frames.cold.distance)
        #expect(frames.warm.stepsPerHit == frames.cold.stepsPerHit)
    }

    @Test("Hands that move between frames keep the guide readable and open no holes",
          arguments: [Float(0.7), Float(-0.7)])
    func movingHands(strength: Float) async throws {
        guard let fixture = try await Fixture(edgeRate: 0.15) else { return }
        func hand(_ palm: SIMD3<Float>) -> HandFieldParams {
            var hand = HandFieldParams.off
            hand.enabled = 1
            hand.radius = 1.2
            hand.strength = strength
            hand.pocketEnabled = strength > 0 ? 1 : 0
            hand.leftHand = SIMD4<Float>(palm, 1)
            hand.rightHand = SIMD4<Float>(palm + SIMD3<Float>(-1.6, 0.2, 0.3), 1)
            hand.leftForearmA = SIMD4<Float>(palm + SIMD3<Float>(0.1, -0.3, 0.4), 1)
            hand.leftForearmB = SIMD4<Float>(palm + SIMD3<Float>(0.3, -1.0, 1.4), 0.25)
            return hand
        }
        let frames = try await frames(fixture, firstHand: hand(SIMD3<Float>(0.9, 0.1, 4.6)),
                                      secondHand: hand(SIMD3<Float>(0.75, 0.25, 4.45)))
        let (guide, floor) = Self.measure("moving hands, strength \(strength)", frames)
        #expect(frames.warm.readEnabled)
        #expect(frames.warm.stepsPerHit < frames.cold.stepsPerHit)
        Self.expectNoHoles(guide, floor: floor)
    }
}
#endif
