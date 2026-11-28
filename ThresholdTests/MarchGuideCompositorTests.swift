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
        /// Per eye, whether the pass shaded the physical pixel (a miss still
        /// writes its far depth over the 0 clear).
        var covered: [[Bool]]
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
        let device: MTLDevice
        let queue: MTLCommandQueue
        let pipeline: MTLRenderPipelineState
        let depthState: MTLDepthStencilState
        let rateMap: MTLRasterizationRateMap
        let widestSpacing: Float
        let color: MTLTexture
        let depth: MTLTexture
        let counters: MTLBuffer
        let projection: simd_float4x4
        let settings: RenderSettingsSnapshot
        /// Logical size the guide's grid is laid over; larger than the screen
        /// makes the cells smaller than 4 × 4 pixels.
        var gridSize = MarchGuideCompositorTests.screen

        /// `coneStrength` 0 (the default) keeps the cone term off on both
        /// footprint paths.
        init?(device: MTLDevice, edgeRate: Float, coneStrength: Float = 0) async throws {
            guard device.supportsVertexAmplificationCount(2),
                  device.supportsRasterizationRateMap(layerCount: 2),
                  let queue = device.makeCommandQueue(),
                  let library = MetalLibraryCache.bundledDefaultLibrary(device: device) else { return nil }
            self.device = device
            self.queue = queue

            let live = RenderSettings()
            live.withPersistenceSuppressed {
                live.fractalType = .mandelbox
                live.baseFractalIterations = 10
                live.fractalIterations = 10
                live.baseMaxRaySteps = 160
                live.maxRaySteps = 160
                live.fractalScale = 2.8
                live.safetyBubbleEnabled = true
                live.coneMarchStrength = coneStrength
            }
            settings = live.snapshot()
            projection = RenderPrecompute.makePerspectiveProjection(fovyRadians: .pi / 3, aspect: 1, nearZ: 0.01, farZ: 500)

            // The scene's specialized shader, hands left dynamic, guide baked:
            // what Renderer.mainPassConstants builds.
            var identity = FragmentPipelineIdentity(settings: settings, iterations: 10, neon: false)
            identity.hands = nil
            let constants = identity.makeConstants()
            MarchGuide.bake(into: constants)

            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = library.makeFunction(name: "vertexShader")
            descriptor.fragmentFunction = try await library.makeFunction(name: "fragmentShader", constantValues: constants)
            descriptor.colorAttachments[0].pixelFormat = .rgba8Unorm
            descriptor.depthAttachmentPixelFormat = .depth32Float
            descriptor.inputPrimitiveTopology = .triangle
            descriptor.maxVertexAmplificationCount = 2
            pipeline = try await device.makeRenderPipelineState(descriptor: descriptor)

            let depthDescriptor = MTLDepthStencilDescriptor()
            depthDescriptor.depthCompareFunction = .always
            depthDescriptor.isDepthWriteEnabled = true
            guard let depthState = device.makeDepthStencilState(descriptor: depthDescriptor) else { return nil }
            self.depthState = depthState

            // Full rate in the middle, `edgeRate` held across the outer quarters, per axis.
            let rates: [Float] = [edgeRate, edgeRate, (edgeRate + 1) / 2, 1, 1, (edgeRate + 1) / 2, edgeRate, edgeRate]
            let layer = MTLRasterizationRateLayerDescriptor(horizontal: rates, vertical: rates)
            let mapDescriptor = MTLRasterizationRateMapDescriptor(
                screenSize: MTLSize(width: Self.screenSize, height: Self.screenSize, depth: 0),
                layers: [layer, layer])
            guard let rateMap = device.makeRasterizationRateMap(descriptor: mapDescriptor) else { return nil }
            self.rateMap = rateMap
            // Widest spacing the map really produces, in logical pixels per physical pixel.
            var widest: Float = 0
            let size = rateMap.physicalSize(layer: 0)
            for x in 0..<(size.width - 1) {
                let a = rateMap.screenCoordinates(physicalCoordinates: MTLCoordinate2D(x: Float(x) + 0.5, y: 0.5), layer: 0)
                let b = rateMap.screenCoordinates(physicalCoordinates: MTLCoordinate2D(x: Float(x) + 1.5, y: 0.5), layer: 0)
                widest = max(widest, b.x - a.x)
            }
            widestSpacing = widest
            let physical = rateMap.physicalSize(layer: 0)

            func target(_ format: MTLPixelFormat) -> MTLTexture? {
                let texture = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: physical.width,
                                                                       height: physical.height, mipmapped: false)
                texture.textureType = .type2DArray
                texture.arrayLength = 2
                texture.storageMode = .shared
                texture.usage = .renderTarget
                return device.makeTexture(descriptor: texture)
            }
            guard let color = target(.rgba8Unorm), let depth = target(.depth32Float),
                  let counters = device.makeBuffer(length: 8, options: .storageModeShared) else { return nil }
            self.color = color
            self.depth = depth
            self.counters = counters
        }

        static let screenSize = MarchGuideCompositorTests.screen

        /// Both eyes' uniforms for a head at `head` (model space) turned by
        /// `yaw`. `footprintMode` sets Uniforms.foveatedFootprint (whatever the
        /// settings or the environment say); the default is the shipping one.
        func eyes(head: SIMD3<Float>, yaw: Float, hand: HandFieldParams = .off, startShift: Float = 0,
                  footprintMode: Int32 = Int32(FoveatedFootprintCoarsenOnly)) -> UniformsArray {
            func eye(_ offset: Float) -> Uniforms {
                let rotation = simd_float4x4(simd_quatf(angle: yaw, axis: SIMD3<Float>(0, 1, 0)))
                var cameraToModel = rotation
                cameraToModel.columns.3 = SIMD4<Float>(head, 1) + rotation * SIMD4<Float>(offset, 0, 0, 0)
                let view = cameraToModel.inverse
                let platform = UniformsPlatformInputs(
                    projectionMatrix: projection, modelViewMatrix: view, inverseModelViewMatrix: cameraToModel,
                    modelToWorldMatrix: matrix_identity_float4x4, boundSpaceWorldToLocalMatrix: matrix_identity_float4x4,
                    maxViewDistance: 40,
                    coneMarchScale: RenderPrecompute.coneMarchScale(strength: settings.coneMarchStrength,
                                                                    projection: projection,
                                                                    viewportHeight: Float(Self.screenSize)),
                    pixelFootprintPerDist: RenderPrecompute.pixelFootprintPerDist(projection: projection,
                                                                                 viewportHeight: Float(Self.screenSize)),
                    safetyBubbleRadiusMeters: settings.safetyBubbleRadius, handField: hand,
                    precomputedFractal: RenderPrecompute.makePrecomputedFractal(from: settings),
                    precomputedLighting: RenderPrecompute.makePrecomputedLighting(time: 1, lightingMode: settings.lightingMode,
                        audioLevel: 0, bassLevel: 0, midLevel: 0, trebleLevel: 0, beatIntensity: 0,
                        vibrance: settings.colorSchemeParams.vibrance, lightingSoftness: settings.lightingSoftness),
                    precomputedAudio: RenderPrecompute.makePrecomputedAudio(from: settings),
                    precomputedFog: RenderPrecompute.makePrecomputedFog(from: settings), colorScheme: settings.colorSchemeParams,
                    floorPlane: SIMD4(0, 1, 0, 0), floorCenterRadius: .zero,
                    benchCollectSteps: 1, benchAblate: 0, passthroughBackground: 0,
                    boundingFogEnabled: 0, boundingShadowDepth: 0, boundingShapeType: 0, boundingShapeCenter: .zero,
                    boundToSpaceMode: 0, boundSpaceSize: SIMD3(4, 4, 4), boundAmbientStrength: 0)
                var uniforms = assembleUniforms(settings: settings, effectiveScale: 1, time: 1, platform: platform)
                uniforms.precomputedFractal.deStartDistance += startShift
                uniforms.foveatedFootprint = footprintMode
                return uniforms
            }
            return UniformsArray(uniforms: (eye(-0.032), eye(0.032)))
        }

        /// `scissor`, in logical (screen) coordinates, limits the pass to one
        /// region of the rate map, both eyes.
        func render(_ eyes: UniformsArray, guide: MarchGuide, scissor: MTLScissorRect? = nil) async throws -> Frame {
            var eyes = eyes
            let uniforms = try #require(device.makeBuffer(bytes: &eyes, length: MemoryLayout<UniformsArray>.stride,
                                                          options: .storageModeShared))
            memset(counters.contents(), 0, 8)
            let command = try #require(queue.makeCommandBuffer())
            let params = guide.beginStereoFrame(eyes: eyes, eyeCount: 2,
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
            encoder.setRenderPipelineState(pipeline)
            encoder.setDepthStencilState(depthState)
            encoder.setCullMode(.none)
            let viewport = MTLViewport(originX: 0, originY: 0, width: Double(Self.screenSize),
                                       height: Double(Self.screenSize), znear: 0, zfar: 1)
            encoder.setViewports([viewport, viewport])
            if let scissor { encoder.setScissorRects([scissor, scissor]) }
            var mappings = (0..<2).map {
                MTLVertexAmplificationViewMapping(viewportArrayIndexOffset: UInt32($0), renderTargetArrayIndexOffset: UInt32($0))
            }
            encoder.setVertexAmplificationCount(2, viewMappings: &mappings)
            encoder.setVertexBuffer(uniforms, offset: 0, index: BufferIndex.uniforms.rawValue)
            encoder.setFragmentBuffer(uniforms, offset: 0, index: BufferIndex.uniforms.rawValue)
            encoder.setFragmentBuffer(counters, offset: 0, index: BufferIndex.benchCounters.rawValue)
            guide.bind(to: encoder, params: params)
            // The renderer's fullscreen triangle (VertexShaders.h).
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            encoder.endEncoding()
            guide.encodeReduce(commandBuffer: command)
            command.commit()
            await command.completed()
            try #require(command.status == .completed)

            let width = depth.width, height = depth.height
            // depth = wzScale / D - zScale for a hit at view distance D; a miss writes ~0.
            let zScale = projection.columns.2.z, wzScale = projection.columns.3.z
            var distance: [[Float]] = [], covered: [[Bool]] = []
            for eye in 0..<2 {
                var raw = [Float](repeating: 0, count: width * height)
                raw.withUnsafeMutableBytes {
                    depth.getBytes($0.baseAddress!, bytesPerRow: width * 4, bytesPerImage: width * height * 4,
                                   from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, slice: eye)
                }
                distance.append(raw.map { $0 < 1e-5 ? 0 : wzScale / ($0 + zScale) })
                covered.append(raw.map { $0 > 0 })
            }
            let counts = counters.contents().bindMemory(to: UInt32.self, capacity: 2)
            return Frame(readEnabled: params.eyes.0.guide.readEnabled != 0 && params.eyes.1.guide.readEnabled != 0,
                         distance: distance, covered: covered, width: width, height: height,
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
        let device = try #require(MTLCreateSystemDefaultDevice())
        guard let fixture = try await Fixture(device: device, edgeRate: 0.15) else { return }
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
        let device = try #require(MTLCreateSystemDefaultDevice())
        guard let fixture = try await Fixture(device: device, edgeRate: 0.15) else { return }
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
        let device = try #require(MTLCreateSystemDefaultDevice())
        guard let fixture = try await Fixture(device: device, edgeRate: 0.15) else { return }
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
        let device = try #require(MTLCreateSystemDefaultDevice())
        guard let fixture = try await Fixture(device: device, edgeRate: 0.15) else { return }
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

    /// Foveated footprint modes against off, cold (a fresh guide each render,
    /// so no warm start), at the default cone strength, region by region of
    /// the synthetic rate map (full rate over the middle of the screen, 0.15
    /// asked for over the outer quarters). Off is the frame-uniform footprint:
    /// strength x 6 logical pixels everywhere (5.04 px). The foveated modes ask
    /// for strength x 2/0.84 = 2 PHYSICAL pixels; coarsen-only (the default)
    /// keeps the larger of that and off's threshold, sharp fovea takes it as is.
    ///
    /// Every render takes the same samples along every ray (the threshold does
    /// not move them), so where one threshold is the larger everywhere the
    /// comparison is exact: that render's hits contain the other's and none of
    /// them lands farther. Full rate (a physical pixel spans at most one
    /// logical one): coarsen-only is off exactly, sharp fovea the smaller.
    /// Where a physical pixel spans over 2.52 logical ones in angle: both
    /// foveated modes are the same, and larger than off. Coarsen-only is never
    /// smaller than off anywhere, so over the whole view it never costs steps.
    @Test("The foveated footprint coarsens the low-rate periphery and only sharpens the fovea when asked")
    func foveatedFootprint() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        guard let fixture = try await Fixture(device: device, edgeRate: 0.15,
                                              coneStrength: QualityConfig.defaultConeMarchStrength) else { return }
        // Logical pixels per physical pixel along the middle row, in angle
        // (cos² of the angle off-axis: the per-fragment footprint is the angle
        // between neighbouring rays, the uniform one a tangent at the centre).
        let tanHalf = 1 / fixture.projection.columns.0.x
        func angularSpacing(atLogicalX x: Float) -> Float {
            let middle = Float(Self.screen) / 2
            let physical = fixture.rateMap.physicalCoordinates(screenCoordinates: MTLCoordinate2D(x: x, y: middle), layer: 0)
            let a = fixture.rateMap.screenCoordinates(physicalCoordinates: MTLCoordinate2D(x: physical.x - 0.5, y: physical.y), layer: 0)
            let b = fixture.rateMap.screenCoordinates(physicalCoordinates: MTLCoordinate2D(x: physical.x + 0.5, y: physical.y), layer: 0)
            let tangent = (x / middle - 1) * tanHalf
            return (b.x - a.x) / (1 + tangent * tangent)
        }
        // The periphery strip: from the left edge for as long as every
        // physical pixel spans over 3 logical ones in angle (the foveated
        // threshold is the larger there with margin).
        var stripWidth = 0
        while stripWidth < Self.screen / 2, angularSpacing(atLogicalX: Float(stripWidth) + 0.5) > 3 { stripWidth += 1 }
        try #require(stripWidth >= 64, "The rate map should leave a wide low-rate strip, got \(stripWidth) px")
        print("Foveated footprint: low-rate strip \(stripWidth) logical px wide; angular spacing "
            + "\(String(format: "%.2f", angularSpacing(atLogicalX: 0.5))) px at the edge, "
            + "\(String(format: "%.2f", angularSpacing(atLogicalX: Float(Self.screen) / 2))) at the centre")

        let coarsenOnly = Int32(FoveatedFootprintCoarsenOnly), sharpFovea = Int32(FoveatedFootprintSharpFovea)
        let regions: [(String, MTLScissorRect, [(Int32, FootprintExpectation)])] = [
            ("fovea", MTLScissorRect(x: 384, y: 384, width: 256, height: 256),
             [(coarsenOnly, .same), (sharpFovea, .sharper)]),
            ("periphery", MTLScissorRect(x: 0, y: 0, width: stripWidth, height: Self.screen),
             [(coarsenOnly, .coarser), (sharpFovea, .coarser)]),
            ("whole view", MTLScissorRect(x: 0, y: 0, width: Self.screen, height: Self.screen),
             [(coarsenOnly, .coarserOrSame), (sharpFovea, .mixed)]),
        ]
        for (label, rect, modes) in regions {
            let off = try await fixture.render(fixture.eyes(head: Self.head, yaw: 0, footprintMode: Int32(FoveatedFootprintOff)),
                                               guide: MarchGuide(device: device, eyeCount: 2), scissor: rect)
            var rendered: [Int32: Frame] = [:]
            for (mode, expected) in modes {
                let on = try await fixture.render(fixture.eyes(head: Self.head, yaw: 0, footprintMode: mode),
                                                  guide: MarchGuide(device: device, eyeCount: 2), scissor: rect)
                rendered[mode] = on
                Self.expectFootprint(on, against: off, expected: expected, label: "\(label), mode \(mode)",
                                     rect: rect, fixture: fixture)
            }
            // Where the physical pixel is large the uniform floor never binds,
            // so the two foveated modes are the same render.
            if label == "periphery", let a = rendered[coarsenOnly], let b = rendered[sharpFovea] {
                #expect(a.distance == b.distance)
                #expect(a.stepsPerHit == b.stepsPerHit)
            }
        }
    }

    /// How a foveated render's threshold relates to the uniform one's over a
    /// region: equal, smaller, larger everywhere, never smaller, or either.
    private enum FootprintExpectation { case same, sharper, coarser, coarserOrSame, mixed }

    /// One foveated render against the uniform-footprint one, same region:
    /// prints steps per hit and how the hits moved, and checks `expected`.
    private static func expectFootprint(_ on: Frame, against off: Frame, expected: FootprintExpectation, label: String,
                                        rect: MTLScissorRect, fixture: Fixture) {
        #expect(off.covered == on.covered)
        // The scissor is in logical coordinates: every shaded physical
        // pixel's centre maps inside it, give or take one physical pixel.
        var outside = 0
        for y in 0..<on.height {
            for x in 0..<on.width where on.covered[0][y * on.width + x] {
                let logical = fixture.rateMap.screenCoordinates(
                    physicalCoordinates: MTLCoordinate2D(x: Float(x) + 0.5, y: Float(y) + 0.5), layer: 0)
                let slack = fixture.widestSpacing
                if logical.x < Float(rect.x) - slack || logical.x > Float(rect.x + rect.width) + slack
                    || logical.y < Float(rect.y) - slack || logical.y > Float(rect.y + rect.height) + slack {
                    outside += 1
                }
            }
        }
        #expect(outside == 0, "\(label): \(outside) shaded pixels outside the logical scissor")

        var hitsOff = 0, hitsOn = 0, onlyOff = 0, onlyOn = 0, both = 0, nearer = 0, farther = 0
        var relativeChange = 0.0
        for eye in 0..<2 {
            for i in 0..<(on.width * on.height) {
                let a = off.distance[eye][i], b = on.distance[eye][i]
                if a > 0 { hitsOff += 1 }
                if b > 0 { hitsOn += 1 }
                if a > 0, b == 0 { onlyOff += 1 }
                if b > 0, a == 0 { onlyOn += 1 }
                if a > 0, b > 0 {
                    both += 1
                    relativeChange += Double((b - a) / a)
                    if b < a * 0.9999 { nearer += 1 }
                    if b > a * 1.0001 { farther += 1 }
                }
            }
        }
        let meanChange = both > 0 ? relativeChange / Double(both) : 0
        print("Foveated footprint [\(label)]: steps per hit off \(String(format: "%.2f", off.stepsPerHit)) "
            + "on \(String(format: "%.2f", on.stepsPerHit)) (\(String(format: "%+.1f%%", 100 * (on.stepsPerHit / off.stepsPerHit - 1)))); "
            + "hits off \(hitsOff) on \(hitsOn) (only off \(onlyOff), only on \(onlyOn)); of \(both) hit by both: "
            + "on nearer \(nearer), farther \(farther), mean distance change \(String(format: "%+.3f%%", 100 * meanChange))")
        #expect(hitsOff > 5_000, "\(label) should show surface")
        switch expected {
        case .same:
            #expect(on.distance == off.distance, "\(label): the uniform floor binds everywhere here")
            #expect(on.stepsPerHit == off.stepsPerHit)
        case .sharper:
            #expect(onlyOn == 0 && nearer == 0, "A smaller threshold never stops a ray earlier")
            #expect(on.stepsPerHit > off.stepsPerHit)
        case .coarser:
            #expect(onlyOff == 0 && farther == 0, "A larger threshold never stops a ray later")
            #expect(on.stepsPerHit < off.stepsPerHit)
        case .coarserOrSame:
            #expect(onlyOff == 0 && farther == 0, "A threshold never below off's never stops a ray later")
            #expect(on.stepsPerHit <= off.stepsPerHit)
        case .mixed:
            break
        }
    }
}
#endif
