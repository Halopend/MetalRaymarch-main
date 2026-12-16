import Foundation
import Metal
import simd
import Testing
@testable import Threshold

/// The pure half of the visionOS foveated upscale: sizes, selection, tables
/// and ray directions. No pass is encoded here.
@Suite("Foveated upscale geometry", .serialized)
struct FoveatedUpscaleGeometryTests {
    typealias Size = FoveatedUpscale.Size

    static let texture = Size(width: 1888, height: 1792)
    static let viewport = MTLViewport(originX: 0, originY: 0, width: 2048, height: 1944, znear: 0, zfar: 1)

    // MARK: - Fixtures

    static func device() throws -> MTLDevice {
        let device = try #require(MTLCreateSystemDefaultDevice())
        try #require(device.supportsRasterizationRateMap(layerCount: 2))
        return device
    }

    /// Two layers with different, non-uniform rates on both axes.
    static func layeredMap(_ device: MTLDevice, screen: Size = Size(width: 1536, height: 1280)) throws
        -> MTLRasterizationRateMap {
        let left = MTLRasterizationRateLayerDescriptor(horizontal: [0.3, 0.5, 1, 1, 0.6, 0.25],
                                                       vertical: [0.4, 1, 1, 0.5])
        let right = MTLRasterizationRateLayerDescriptor(horizontal: [0.25, 0.6, 1, 1, 0.5, 0.3, 0.3],
                                                        vertical: [0.5, 0.75, 1, 0.3, 0.3])
        let descriptor = MTLRasterizationRateMapDescriptor(
            screenSize: MTLSize(width: screen.width, height: screen.height, depth: 0), layers: [left, right])
        return try #require(device.makeRasterizationRateMap(descriptor: descriptor))
    }

    static func singleLayerMap(_ device: MTLDevice, horizontal: [Float]) throws -> MTLRasterizationRateMap {
        let layer = MTLRasterizationRateLayerDescriptor(horizontal: horizontal, vertical: [0.5, 1, 0.5])
        let descriptor = MTLRasterizationRateMapDescriptor(
            screenSize: MTLSize(width: 1024, height: 768, depth: 0), layer: layer)
        return try #require(device.makeRasterizationRateMap(descriptor: descriptor))
    }

    /// Inputs for sizes alone; the map only has to exist and have two layers.
    static func inputs(_ map: MTLRasterizationRateMap, physical: [Size], texture: Size = texture,
                       scale: Float = 0.75, color: MTLPixelFormat = .rgba16Float) -> FoveatedUpscale.Inputs {
        FoveatedUpscale.Inputs(
            textureSize: texture,
            eyes: physical.enumerated().map { index, size in
                FoveatedUpscale.Eye(physicalSize: size, viewport: viewport, sliceIndex: index, rateMap: map,
                                    layer: index)
            },
            scale: scale, layered: true, colorFormat: color, depthFormat: .depth32Float)
    }

    static func key(_ output: Size, scale: Float = 0.75, views: Int = 2) -> FoveatedUpscale.EntryKey {
        FoveatedUpscale.entryKey(outputSize: output, scale: scale, colorFormat: .rgba16Float,
                                 depthFormat: .depth32Float, viewCount: views)
    }

    static func ready(_ key: FoveatedUpscale.EntryKey, scalers: Bool = true) -> FoveatedUpscale.ReadyEntry {
        FoveatedUpscale.ReadyEntry(key: key, hasScalers: scalers)
    }

    /// The pool a renderer would keep, with builds that take a few frames.
    struct SimulatedPool {
        var ready: [FoveatedUpscale.ReadyEntry] = []
        var building: (key: FoveatedUpscale.EntryKey, framesLeft: Int)?
        var state = FoveatedUpscale.PlannerState()
        var builds = 0
        var buildFrames = 4

        mutating func frame(_ inputs: FoveatedUpscale.Inputs,
                            budget: Int = FoveatedUpscale.memoryBudgetBytes) -> FoveatedUpscale.FramePlan {
            let plan = FoveatedUpscale.planFrame(inputs: inputs, ready: ready, building: building?.key,
                                                 state: &state, budgetBytes: budget)
            ready.removeAll { plan.evictions.contains($0.key) }
            if let request = plan.buildRequest {
                building = (request, buildFrames)
                builds += 1
            }
            if var pending = building {
                pending.framesLeft -= 1
                if pending.framesLeft <= 0 {
                    ready.append(FoveatedUpscale.ReadyEntry(key: pending.key, hasScalers: pending.key.isTrueUpscale))
                    building = nil
                } else {
                    building = pending
                }
            }
            return plan
        }

        var readyBytes: Int { ready.reduce(0) { $0 + $1.key.estimatedBytes } }
    }

    // MARK: - Buckets

    @Test("Output sizes take 12% headroom, round up to 128 and stop at the texture")
    func wantedBucket() {
        let wanted = FoveatedUpscale.wantedOutputSize(maximumPhysicalSize: Size(width: 1000, height: 900),
                                                      textureSize: Self.texture)
        #expect(wanted == Size(width: 1152, height: 1024))
        // 1024 · 1.12 = 1146.9 → 1152; exactly on a multiple stays there.
        #expect(FoveatedUpscale.wantedOutputSize(maximumPhysicalSize: Size(width: 1024, height: 800),
                                                 textureSize: Self.texture) == Size(width: 1152, height: 896))
        let capped = FoveatedUpscale.wantedOutputSize(maximumPhysicalSize: Size(width: 1800, height: 1700),
                                                      textureSize: Self.texture)
        #expect(capped == Self.texture)
        #expect(FoveatedUpscale.wantedOutputSize(maximumPhysicalSize: Self.texture, textureSize: Self.texture)
            == Self.texture)
    }

    @Test("With quality pinned the output is the physical size plus a small margin, and is kept in a narrower band")
    func pinnedBucket() {
        func wanted(_ width: Int, _ height: Int) -> Size {
            FoveatedUpscale.wantedOutputSize(maximumPhysicalSize: Size(width: width, height: height),
                                             textureSize: Self.texture, pinned: true)
        }
        // 1000 + 16 → 1024; 900 + 16 → 960. Unpinned these are 1152 × 1024.
        #expect(wanted(1000, 900) == Size(width: 1024, height: 960))
        // At least the margin above the physical size, also from a multiple.
        #expect(wanted(1024, 1008) == Size(width: 1088, height: 1024))
        #expect(wanted(Self.texture.width, Self.texture.height) == Self.texture)
        let current = Size(width: 1024, height: 960)
        func keeps(_ width: Int, _ height: Int, pinned: Bool = true) -> Bool {
            FoveatedUpscale.keepsWantedOutputSize(current, maximumPhysicalSize: Size(width: width, height: height),
                                                  textureSize: Self.texture, pinned: pinned)
        }
        // Foveation moving the physical size a little keeps the entry.
        #expect(keeps(1000, 900) && keeps(1024, 960) && keeps(980, 880))
        #expect(!keeps(1025, 900))
        // 881 + 16 → 960, and 960 + 64 = 1024 still holds; 880 → 896 does not.
        #expect(keeps(881, 900))
        #expect(!keeps(880, 900))
        // A bucketed entry is given up when quality becomes pinned, and a
        // pinned one is kept when it stops being.
        let bucketed = FoveatedUpscale.wantedOutputSize(maximumPhysicalSize: Size(width: 1000, height: 900),
                                                        textureSize: Self.texture)
        #expect(!FoveatedUpscale.keepsWantedOutputSize(bucketed, maximumPhysicalSize: Size(width: 1000, height: 900),
                                                       textureSize: Self.texture, pinned: true))
        #expect(keeps(1000, 900, pinned: false))
    }

    @Test("The wanted size is kept inside the hysteresis band and dropped outside it")
    func hysteresis() {
        let current = Size(width: 1408, height: 1280)
        func keeps(_ width: Int, _ height: Int) -> Bool {
            FoveatedUpscale.keepsWantedOutputSize(current, maximumPhysicalSize: Size(width: width, height: height),
                                                  textureSize: Self.texture)
        }
        #expect(keeps(1200, 1100))
        #expect(keeps(1408, 1280))
        // Physical size above the output: the entry no longer covers it.
        #expect(!keeps(1409, 1100))
        #expect(!keeps(1200, 1281))
        // 915 · 1.12 → 1152, and 1152 + 256 = 1408 still holds; 914 → 1024 does not.
        #expect(keeps(915, 1100))
        #expect(!keeps(914, 1100))
        // A size left over from a larger texture is never kept.
        #expect(!FoveatedUpscale.keepsWantedOutputSize(current, maximumPhysicalSize: Size(width: 1200, height: 1100),
                                                       textureSize: Size(width: 1280, height: 1280)))
    }

    @Test("Entry keys: I = round(s · O), pad 4, exact per-axis k, true-upscale test")
    func entryKeys() {
        let key = Self.key(Size(width: 1152, height: 1024), scale: 0.67)
        #expect(key.contentSize == Size(width: 772, height: 686))
        #expect(key.pad == 4)
        #expect(key.lowResolutionSize == Size(width: 776, height: 690))
        #expect(key.factor.x == 1152.0 / 772.0)
        #expect(key.factor.y == 1024.0 / 686.0)
        #expect(key.isTrueUpscale)
        // 128 at 0.98: I + pad = 129 exceeds the output, so no scaler.
        #expect(!Self.key(Size(width: 128, height: 128), scale: 0.98).isTrueUpscale)
        // Automatic input regions can be as small as 30% per axis.
        #expect(Self.key(Size(width: 1024, height: 1024), scale: 0.1).contentSize == Size(width: 307, height: 307))
        #expect(Self.key(Size(width: 1024, height: 1024), scale: .nan).contentSize == Size(width: 1024, height: 1024))
        #expect(Self.key(Size(width: 1, height: 1), scale: 0.5).contentSize == Size(width: 1, height: 1))
    }

    @Test("Automatic input changes reuse the same stereo allocation and reconstruction factor")
    func automaticScaling() throws {
        let map = try Self.layeredMap(Self.device())
        var inputs = Self.inputs(map, physical: [Size(width: 900, height: 800), Size(width: 890, height: 808)])
        inputs.qualityPinned = true
        inputs.automaticScale = true
        var pool = SimulatedPool()
        for _ in 0..<pool.buildFrames { _ = pool.frame(inputs) }
        let key = try #require(pool.ready.first?.key)
        #expect(key.contentSize == FoveatedUpscale.contentSize(outputSize: key.outputSize, scale: 0.8))
        for scale in [Float(0.3), 0.57, 0.8, 0.31, 0.7] {
            inputs.scale = scale
            let plan = pool.frame(inputs)
            #expect(plan.path == .spatial && plan.entry == key)
            #expect(plan.factorDenominator == FoveatedUpscale.contentSize(outputSize: key.outputSize, scale: scale))
            #expect(plan.eyes.allSatisfy { $0.shadedSize.fits(in: key.lowResolutionSize) })
            #expect(plan.buildRequest == nil && plan.evictions.isEmpty)
        }
        #expect(pool.builds == 1)
    }

    @Test("Byte estimate counts low-res colour and depth plus the output for every view")
    func byteEstimate() {
        let hdr = Self.key(Size(width: 1152, height: 1024), scale: 0.5)
        // I = 576 × 512, low-res 580 × 516.
        #expect(hdr.estimatedBytes == 2 * (580 * 516 * (8 + 4) + 1152 * 1024 * 8))
        let sdr = FoveatedUpscale.entryKey(outputSize: Size(width: 1152, height: 1024), scale: 0.5,
                                           colorFormat: .bgra8Unorm_srgb, depthFormat: .depth32Float, viewCount: 1)
        #expect(sdr.estimatedBytes == 580 * 516 * (4 + 4) + 1152 * 1024 * 4)
        #expect(FoveatedUpscale.bytesPerPixel(.rgba16Float) == 8)
        #expect(FoveatedUpscale.bytesPerPixel(.depth32Float) == 4)
    }

    @Test("An entry over budget on its own is shrunk, keeping its aspect, until it fits")
    func fitsBudget() {
        let wanted = Self.texture
        func fitted(_ budget: Int) -> Size {
            FoveatedUpscale.fittedOutputSize(wanted, scale: 0.75, colorFormat: .rgba16Float,
                                             depthFormat: .depth32Float, viewCount: 2, budgetBytes: budget)
        }
        #expect(Self.key(wanted).estimatedBytes < FoveatedUpscale.memoryBudgetBytes)
        #expect(fitted(FoveatedUpscale.memoryBudgetBytes) == wanted)

        let small = fitted(40 * 1024 * 1024)
        #expect(Self.key(small).estimatedBytes <= 40 * 1024 * 1024)
        #expect(small.width % 128 == 0 && small.height % 128 == 0)
        #expect(small.width < wanted.width && small.height < wanted.height)
        let aspect = Double(wanted.width) / Double(wanted.height)
        #expect(abs(Double(small.width) / Double(small.height) - aspect) < 0.2)
        // One step larger on both axes would not have fitted.
        #expect(Self.key(Size(width: small.width + 128, height: small.height + 128)).estimatedBytes
            > 40 * 1024 * 1024)
        // Nothing fits: the loop still ends, at the smallest bucket.
        #expect(fitted(0) == Size(width: 128, height: 128))
        #expect(fitted(-5) == Size(width: 128, height: 128))
    }

    // MARK: - Selection

    @Test("Selection: smallest covering entry with scalers is spatial, otherwise bilinear, else direct")
    func selection() {
        let small = Self.key(Size(width: 1024, height: 1024))
        let large = Self.key(Size(width: 1408, height: 1280))
        let physical = Size(width: 1000, height: 900)

        var pick = FoveatedUpscale.select(ready: [Self.ready(large), Self.ready(small)],
                                          maximumPhysicalSize: physical, scale: 0.75)
        #expect(pick.path == .spatial)
        #expect(pick.entry == small)
        #expect(pick.numerator == small.outputSize && pick.denominator == small.contentSize)

        // The small one no longer covers: the large one serves at its own k.
        pick = FoveatedUpscale.select(ready: [Self.ready(large), Self.ready(small)],
                                      maximumPhysicalSize: Size(width: 1100, height: 900), scale: 0.75)
        #expect(pick.path == .spatial && pick.entry == large)

        // Without scalers a covering entry is bilinear at its own k.
        pick = FoveatedUpscale.select(ready: [Self.ready(small, scalers: false)], maximumPhysicalSize: physical,
                                      scale: 0.75)
        #expect(pick.path == .basic && pick.entry == small)
        #expect(pick.numerator == small.outputSize)

        // A covering entry without scalers is preferred over a larger k on one that does not cover.
        pick = FoveatedUpscale.select(ready: [Self.ready(small), Self.ready(large, scalers: false)],
                                      maximumPhysicalSize: Size(width: 1100, height: 1100), scale: 0.75)
        #expect(pick.path == .basic && pick.entry == large)

        // Nothing covers: the largest entry, k raised to Pmax / I per axis.
        pick = FoveatedUpscale.select(ready: [Self.ready(small), Self.ready(large)],
                                      maximumPhysicalSize: Size(width: 1500, height: 1200), scale: 0.75)
        #expect(pick.path == .basic && pick.entry == large)
        #expect(pick.numerator == Size(width: 1500, height: 1280))
        #expect(pick.denominator == large.contentSize)

        // Built for another scale: usable, but only as bilinear.
        pick = FoveatedUpscale.select(ready: [Self.ready(small)], maximumPhysicalSize: physical, scale: 0.5)
        #expect(pick.path == .basic && pick.entry == small)

        pick = FoveatedUpscale.select(ready: [], maximumPhysicalSize: physical, scale: 0.75)
        #expect(pick.path == .direct && pick.entry == nil)
    }

    @Test("Content, scissor and landing rectangles, including P == O and O == T")
    func rectangles() throws {
        let map = try Self.layeredMap(Self.device())
        func plan(_ physical: [Size], output: Size, scale: Float,
                  scalers: Bool = true) -> FoveatedUpscale.FramePlan {
            var state = FoveatedUpscale.PlannerState()
            return FoveatedUpscale.planFrame(
                inputs: Self.inputs(map, physical: physical, scale: scale),
                ready: [Self.ready(Self.key(output, scale: scale), scalers: scalers)], building: nil, state: &state)
        }

        // Eyes of different sizes inside one entry.
        var frame = plan([Size(width: 1000, height: 900), Size(width: 963, height: 881)],
                         output: Size(width: 1152, height: 1024), scale: 0.67)
        #expect(frame.path == .spatial)
        #expect(frame.factor.x == 1152.0 / 772.0 && frame.factor.y == 1024.0 / 686.0)
        for eye in frame.eyes {
            // ⌈P / k⌉ is the smallest content whose texels cover P.
            let width = Double(eye.physicalSize.width) / frame.factor.x
            let height = Double(eye.physicalSize.height) / frame.factor.y
            #expect(Double(eye.contentSize.width) >= width && Double(eye.contentSize.width - 1) < width)
            #expect(Double(eye.contentSize.height) >= height && Double(eye.contentSize.height - 1) < height)
            #expect(eye.scissor.x == 0 && eye.scissor.y == 0)
            #expect(eye.scissor.width == eye.contentSize.width + 2)
            #expect(eye.scissor.height == eye.contentSize.height + 2)
            #expect(eye.landingRegion.x == 0 && eye.landingRegion.y == 0)
            #expect(eye.landingRegion.width == eye.physicalSize.width)
            #expect(eye.landingRegion.height == eye.physicalSize.height)
        }
        #expect(frame.eyes[0].contentSize == Size(width: 671, height: 603))
        #expect(frame.eyes[1].contentSize == Size(width: 646, height: 591))
        #expect(frame.lowResolutionViewport.width == 776 && frame.lowResolutionViewport.height == 690)
        #expect(frame.lowResolutionViewport.originX == 0 && frame.lowResolutionViewport.originY == 0)

        // P == O: the content is exactly I for every scale (in floating point
        // O / (O / I) rounds up to I + 1 for some of them), and the margin
        // still fits in the pad.
        for scale: Float in [0.5, 0.67, 0.75, 0.9] {
            for output in [Size(width: 1152, height: 1024), Size(width: 1408, height: 896), Self.texture] {
                frame = plan([output, output], output: output, scale: scale)
                let key = Self.key(output, scale: scale)
                #expect(frame.path == .spatial)
                #expect(frame.eyes[0].contentSize == key.contentSize)
                #expect(frame.eyes[0].scissor.width == key.contentSize.width + 2)
                #expect(frame.eyes[0].scissor.height == key.contentSize.height + 2)
                #expect(frame.eyes[0].scissor.width <= key.lowResolutionSize.width)
            }
        }

        // O == T == P, the largest frame there is.
        frame = plan([Self.texture, Self.texture], output: Self.texture, scale: 0.75)
        #expect(frame.entry?.outputSize == Self.texture)
        #expect(frame.eyes[0].contentSize == Size(width: 1416, height: 1344))
        #expect(frame.eyes[0].landingRegion.width == Self.texture.width)

        // An entry too small for P serves as bilinear with k = Pmax / I; the
        // largest eye then fills the content exactly and the scissor stays
        // inside the texture.
        let output = Size(width: 1024, height: 1024)
        frame = plan([Size(width: 1500, height: 1200), Size(width: 1400, height: 1100)], output: output, scale: 0.5)
        #expect(frame.path == .basic)
        #expect(frame.factor.x == 1500.0 / 512.0 && frame.factor.y == 1200.0 / 512.0)
        #expect(frame.eyes[0].contentSize == Size(width: 512, height: 512))
        #expect(frame.eyes[0].scissor.width == 514 && frame.eyes[0].scissor.height == 514)
        #expect(frame.eyes[1].contentSize == Size(width: 478, height: 470))
        // A one-pixel physical region still gets a texel.
        frame = plan([Size(width: 1, height: 1), Size(width: 1, height: 1)], output: output, scale: 0.5)
        #expect(frame.eyes[0].contentSize == Size(width: 1, height: 1))
        #expect(frame.eyes[0].scissor.width == 3)
    }

    @Test("Integer ⌈P / k⌉ agrees with exact arithmetic for every P up to O")
    func contentExtent() {
        for (numerator, denominator) in [(1152, 772), (1888, 1416), (1500, 512), (128, 127)] {
            for physical in 1...numerator {
                let extent = FoveatedUpscale.contentExtent(physical: physical, numerator: numerator,
                                                           denominator: denominator)
                #expect(extent * numerator >= physical * denominator)
                #expect((extent - 1) * numerator < physical * denominator)
            }
            #expect(FoveatedUpscale.contentExtent(physical: numerator, numerator: numerator,
                                                  denominator: denominator) == denominator)
        }
        #expect(FoveatedUpscale.contentExtent(physical: 0, numerator: 4, denominator: 2) == 0)
        #expect(FoveatedUpscale.contentExtent(physical: 5, numerator: 0, denominator: 2) == 0)
    }

    // MARK: - Planner over time

    /// Physical size the compositor would give a quality, as a fraction of the texture.
    static func physical(quality: Double, jitter: Int = 0, texture: Size = texture) -> Size {
        let fraction = min(1, max(0.05, quality / 0.7))
        return Size(width: min(texture.width, max(1, Int((Double(texture.width) * fraction).rounded()) + jitter)),
                    height: min(texture.height, max(1, Int((Double(texture.height) * fraction).rounded()) + jitter)))
    }

    @Test("Governor trace: no direct frame once an entry exists, few builds, pool within its limits",
          arguments: [Float(0.75), 0.67, 0.5])
    func governorTrace(scale: Float) throws {
        let map = try Self.layeredMap(Self.device())
        var pool = SimulatedPool()
        var random = FoveatedUpscaleTraceRandom(state: 0x5eed)

        // Quality the governor asks for: sheds of 0.02...0.10 a second or so
        // apart down to the floor, then +0.02 recoveries back to the ceiling.
        var targets: [Double] = []
        var quality = 0.7
        for step in [0.10, 0.05, 0.02, 0.08, 0.10, 0.03, 0.02, 0.06, 0.10, 0.04] {
            quality = max(0.05, quality - step)
            targets.append(contentsOf: Array(repeating: quality, count: 70))
        }
        while quality < 0.7 - 1e-9 {
            quality = min(0.7, quality + 0.02)
            targets.append(contentsOf: Array(repeating: quality, count: 180))
        }
        targets.append(contentsOf: Array(repeating: quality, count: 400))

        var applied = 0.7
        var firstReadyFrame: Int?
        var directAfterReady = 0
        var wantedChanges = 0
        var lastWanted: Size?
        var paths: [FoveatedUpscale.Path: Int] = [:]
        var lastBuildFrame = -1000
        var steadyTransients = 0
        for (frame, target) in targets.enumerated() {
            // The compositor ramps the drawable towards the target; the two
            // eyes differ by a few pixels and both jitter from frame to frame.
            applied += (target - applied) * 0.12
            let left = Self.physical(quality: applied, jitter: Int.random(in: -3...3, using: &random))
            let right = Self.physical(quality: applied, jitter: Int.random(in: -3...3, using: &random) - 5)
            let buildsBefore = pool.builds
            let hadEntry = !pool.ready.isEmpty
            let wasBuilding = pool.building != nil
            let plan = pool.frame(Self.inputs(map, physical: [left, right], scale: scale))

            paths[plan.path, default: 0] += 1
            if hadEntry {
                if firstReadyFrame == nil { firstReadyFrame = frame }
                if plan.path == .direct { directAfterReady += 1 }
            }
            if pool.state.wantedOutputSize != lastWanted {
                wantedChanges += 1
                lastWanted = pool.state.wantedOutputSize
            }
            if pool.builds != buildsBefore {
                // Past the first build, requests are at least a debounce apart.
                if buildsBefore > 0 { #expect(frame - lastBuildFrame >= FoveatedUpscale.debounceFrames) }
                lastBuildFrame = frame
            }
            #expect(pool.ready.count <= FoveatedUpscale.maximumPooledEntries)
            // Outside a build (when the entry in use is kept beside the new one).
            if !wasBuilding, pool.building == nil {
                #expect(pool.readyBytes <= FoveatedUpscale.memoryBudgetBytes)
            }
            if plan.path != .direct {
                let entry = try #require(plan.entry)
                #expect(plan.eyes.count == 2)
                for eye in plan.eyes {
                    #expect(eye.contentSize.width >= 1 && eye.contentSize.height >= 1)
                    #expect(eye.contentSize.fits(in: entry.contentSize))
                    #expect(eye.scissor.width <= entry.lowResolutionSize.width)
                    #expect(eye.scissor.height <= entry.lowResolutionSize.height)
                    // The content's texels reach the last physical pixel (content · k ≥ P).
                    #expect(eye.contentSize.width * plan.factorNumerator.width
                        >= eye.physicalSize.width * plan.factorDenominator.width)
                    #expect(eye.contentSize.height * plan.factorNumerator.height
                        >= eye.physicalSize.height * plan.factorDenominator.height)
                }
                if plan.path == .spatial {
                    #expect(entry.outputSize.covers(Size(width: max(left.width, right.width),
                                                         height: max(left.height, right.height))))
                    #expect(plan.factorNumerator == entry.outputSize)
                }
            }
            // Held at the ceiling with only jitter: one entry, spatial, steady.
            if frame >= targets.count - 300 {
                #expect(plan.path == .spatial)
                #expect(plan.buildRequest == nil)
                if plan.transient { steadyTransients += 1 }
            }
        }

        #expect(firstReadyFrame == pool.buildFrames)
        #expect(directAfterReady == 0)
        #expect(paths[.direct, default: 0] == pool.buildFrames)
        #expect(steadyTransients == 0)
        // A build only follows a change of the wanted size, and the debounce
        // drops the sizes a ramp merely passes through.
        #expect(pool.builds <= wantedChanges)
        #expect(pool.builds <= 30, "builds: \(pool.builds) over \(targets.count) frames")
        #expect(paths[.spatial, default: 0] > targets.count * 8 / 10,
                "spatial \(paths[.spatial, default: 0]) basic \(paths[.basic, default: 0]) of \(targets.count)")
    }

    @Test("Jitter across a bucket edge settles on one entry instead of rebuilding")
    func jitterAtBucketEdge() throws {
        let map = try Self.layeredMap(Self.device())
        var random = FoveatedUpscaleTraceRandom(state: 7)
        // 1152 is an output size (covering edge); 914/915 is where a 1408
        // output leaves the hysteresis band.
        for centre in [1152, 914, 1024] {
            var pool = SimulatedPool()
            var afterSettling = 0
            for frame in 0..<600 {
                let width = centre + Int.random(in: -4...4, using: &random)
                let size = Size(width: width, height: 900)
                let plan = pool.frame(Self.inputs(map, physical: [size, size]))
                if frame > 100 {
                    #expect(plan.path == .spatial)
                    if plan.buildRequest != nil { afterSettling += 1 }
                }
            }
            #expect(afterSettling == 0)
            #expect(pool.builds <= 2, "centre \(centre): \(pool.builds) builds")
        }
    }

    @Test("Debounce, transient flags and stand-in frames around a rebuild")
    func rebuildSequence() throws {
        let map = try Self.layeredMap(Self.device())
        var pool = SimulatedPool()
        let small = Size(width: 900, height: 800)
        let large = Size(width: 1300, height: 1200)

        // Enabling: direct and transient until the first entry is built, which is requested at once.
        var plan = pool.frame(Self.inputs(map, physical: [small, small]))
        #expect(plan.path == .direct && plan.transient && !plan.pathChanged)
        #expect(plan.buildRequest == Self.key(Size(width: 1024, height: 896)))
        for _ in 1..<pool.buildFrames {
            plan = pool.frame(Self.inputs(map, physical: [small, small]))
            #expect(plan.path == .direct && plan.transient && plan.buildRequest == nil)
        }
        plan = pool.frame(Self.inputs(map, physical: [small, small]))
        #expect(plan.path == .spatial && plan.transient && plan.pathChanged)
        plan = pool.frame(Self.inputs(map, physical: [small, small]))
        #expect(plan.path == .spatial && !plan.transient && !plan.pathChanged)
        #expect(pool.builds == 1)

        // P jumps above the entry: bilinear through the old entry with a
        // squeezed k, transient, and no build until the size has held.
        let first = Self.key(Size(width: 1024, height: 896))
        for frame in 0..<FoveatedUpscale.debounceFrames {
            plan = pool.frame(Self.inputs(map, physical: [large, large]))
            #expect(plan.path == .basic && plan.entry == first && plan.transient)
            #expect(plan.pathChanged == (frame == 0))
            #expect(plan.factorNumerator == large)
            #expect(plan.buildRequest == nil)
            #expect(plan.wantedEntry == Self.key(Size(width: 1536, height: 1408)))
        }
        plan = pool.frame(Self.inputs(map, physical: [large, large]))
        #expect(plan.buildRequest == Self.key(Size(width: 1536, height: 1408)))
        #expect(plan.path == .basic && plan.evictions.isEmpty)
        for _ in 1..<pool.buildFrames {
            plan = pool.frame(Self.inputs(map, physical: [large, large]))
            #expect(plan.path == .basic && plan.transient && plan.buildRequest == nil)
        }
        plan = pool.frame(Self.inputs(map, physical: [large, large]))
        #expect(plan.path == .spatial && plan.transient && plan.pathChanged)
        #expect(plan.entry == Self.key(Size(width: 1536, height: 1408)))
        plan = pool.frame(Self.inputs(map, physical: [large, large]))
        #expect(!plan.transient)
        #expect(pool.ready.count == 2 && pool.builds == 2)

        // Back down: the kept small entry serves again without a build.
        plan = pool.frame(Self.inputs(map, physical: [small, small]))
        #expect(plan.path == .spatial && plan.entry == first && plan.transient && !plan.pathChanged)
        plan = pool.frame(Self.inputs(map, physical: [small, small]))
        #expect(!plan.transient && plan.buildRequest == nil)

        // An entry built without scalers is steady bilinear, not transient.
        var basicOnly = SimulatedPool()
        basicOnly.ready = [Self.ready(first, scalers: false)]
        _ = basicOnly.frame(Self.inputs(map, physical: [small, small]))
        plan = basicOnly.frame(Self.inputs(map, physical: [small, small]))
        #expect(plan.path == .basic && !plan.transient && plan.buildRequest == nil)

        // Turning the setting off drops everything and is reported once.
        plan = pool.frame(Self.inputs(map, physical: [small, small], scale: 1))
        #expect(plan.path == .direct && plan.ineligibility == .scaleOff && plan.transient && plan.pathChanged)
        #expect(pool.ready.isEmpty)
        plan = pool.frame(Self.inputs(map, physical: [small, small], scale: 1))
        #expect(!plan.transient && !plan.pathChanged && plan.buildRequest == nil)
    }

    @Test("Budget: the other entry goes first, and an entry that cannot fit alone is shrunk and runs bilinear")
    func budget() throws {
        let map = try Self.layeredMap(Self.device())
        let full = Self.texture
        let fullKey = Self.key(full)
        let smaller = Self.key(Size(width: 1664, height: 1536))
        // Two near-full-size entries do not fit together at 0.75.
        #expect(fullKey.estimatedBytes + smaller.estimatedBytes > FoveatedUpscale.memoryBudgetBytes)

        var pool = SimulatedPool()
        pool.ready = [Self.ready(smaller)]
        pool.state.wantedOutputSize = full
        pool.state.stableFrames = FoveatedUpscale.debounceFrames
        // Building the wanted entry keeps the one in use; no direct frame.
        var plan = pool.frame(Self.inputs(map, physical: [full, full]))
        #expect(plan.buildRequest == fullKey && plan.evictions.isEmpty && plan.path == .basic)
        while pool.building != nil {
            plan = pool.frame(Self.inputs(map, physical: [full, full]))
            #expect(plan.path == .basic)
        }
        // Ready: the old entry is dropped in the same plan that switches.
        plan = pool.frame(Self.inputs(map, physical: [full, full]))
        #expect(plan.path == .spatial && plan.entry == fullKey)
        #expect(plan.evictions == [smaller])
        #expect(pool.ready.map(\.key) == [fullKey])
        #expect(pool.readyBytes <= FoveatedUpscale.memoryBudgetBytes)

        // A budget below one full entry: the wanted entry is a smaller
        // output, the frame is steady bilinear with k = P / I, never direct.
        let tight = 48 * 1024 * 1024
        var tightPool = SimulatedPool()
        var last: FoveatedUpscale.FramePlan?
        for frame in 0..<40 {
            let plan = tightPool.frame(Self.inputs(map, physical: [full, full]), budget: tight)
            if frame >= tightPool.buildFrames { #expect(plan.path == .basic) }
            last = plan
        }
        let settled = try #require(last)
        let entry = try #require(settled.entry)
        #expect(entry.estimatedBytes <= tight)
        #expect(!entry.outputSize.covers(full))
        #expect(settled.factorNumerator == full && settled.factorDenominator == entry.contentSize)
        #expect(!settled.transient)
        #expect(tightPool.builds == 1)
    }

    @Test("Entries of another drawable are dropped; a scale change keeps frames off the direct path")
    func staleEntries() throws {
        let map = try Self.layeredMap(Self.device())
        let size = Size(width: 900, height: 800)
        let output = Size(width: 1024, height: 896)

        // Another colour format, view count, or an output larger than the texture.
        let sdr = FoveatedUpscale.entryKey(outputSize: output, scale: 0.75, colorFormat: .bgra8Unorm_srgb,
                                           depthFormat: .depth32Float, viewCount: 2)
        let mono = Self.key(output, views: 1)
        let oversized = Self.key(Size(width: 2048, height: 2048))
        var state = FoveatedUpscale.PlannerState()
        var plan = FoveatedUpscale.planFrame(
            inputs: Self.inputs(map, physical: [size, size]),
            ready: [Self.ready(sdr), Self.ready(mono), Self.ready(oversized)], building: nil, state: &state)
        #expect(plan.path == .direct)
        #expect(Set(plan.evictions) == [sdr, mono, oversized])
        #expect(plan.buildRequest == Self.key(output))

        // 0.75 → 0.5: the old entry serves as bilinear while the new one builds.
        var pool = SimulatedPool()
        pool.ready = [Self.ready(Self.key(output))]
        for _ in 0..<3 { _ = pool.frame(Self.inputs(map, physical: [size, size])) }
        var direct = 0
        for _ in 0..<30 {
            plan = pool.frame(Self.inputs(map, physical: [size, size], scale: 0.5))
            if plan.path == .direct { direct += 1 }
        }
        #expect(direct == 0)
        #expect(plan.path == .spatial && plan.entry == Self.key(output, scale: 0.5))
    }

    // MARK: - Eligibility

    @Test("Eligibility: off above 0.985, and every malformed input is refused without trapping")
    func eligibility() throws {
        let device = try Self.device()
        let map = try Self.layeredMap(device)
        let size = Size(width: 900, height: 800)
        let good = Self.inputs(map, physical: [size, size])
        #expect(FoveatedUpscale.ineligibility(good) == nil)

        func reason(_ change: (inout FoveatedUpscale.Inputs) -> Void) -> FoveatedUpscale.Ineligibility? {
            var inputs = good
            change(&inputs)
            // The planner must survive the same inputs.
            var state = FoveatedUpscale.PlannerState()
            let plan = FoveatedUpscale.planFrame(inputs: inputs, ready: [], building: nil, state: &state)
            let reason = FoveatedUpscale.ineligibility(inputs)
            #expect(plan.ineligibility == reason)
            if reason != nil {
                #expect(plan.path == .direct && plan.buildRequest == nil && plan.eyes.isEmpty)
            }
            return reason
        }

        for scale: Float in [1, 0.985, 0.99, 2, .nan, .infinity, -.infinity, 0, -0.5] {
            #expect(reason { $0.scale = scale } == .scaleOff, "scale \(scale)")
        }
        #expect(reason { $0.scale = 0.98 } == nil)
        #expect(reason { $0.scale = 0.5 } == nil)
        // Below the supported range the scale is held at 0.5, not refused.
        #expect(reason { $0.scale = 0.2 } == nil)

        #expect(reason { $0.layered = false } == .notLayered)
        #expect(reason { $0.eyes = [] } == .unsupportedViewCount)
        #expect(reason { $0.eyes.append($0.eyes[0]) } == .unsupportedViewCount)
        #expect(reason { $0.eyes.removeLast() } == nil)
        #expect(reason { $0.colorFormat = .invalid } == .invalidFormat)
        #expect(reason { $0.depthFormat = .invalid } == .invalidFormat)
        #expect(reason { $0.textureSize = Size(width: 0, height: 1792) } == .invalidTextureSize)
        #expect(reason { $0.textureSize = Size(width: -4, height: -4) } == .invalidTextureSize)
        #expect(reason { $0.eyes[1].physicalSize = Size(width: 0, height: 800) } == .invalidPhysicalSize)
        #expect(reason { $0.eyes[0].physicalSize = Size(width: -1, height: 800) } == .invalidPhysicalSize)
        // P larger than the texture cannot be a region of it.
        #expect(reason { $0.eyes[0].physicalSize = Size(width: 1889, height: 800) } == .invalidPhysicalSize)
        #expect(reason { $0.eyes[0].physicalSize = Self.texture } == nil)
        for value in [Double.nan, .infinity, -.infinity] {
            #expect(reason { $0.eyes[0].viewport.originX = value } == .invalidViewport)
            #expect(reason { $0.eyes[1].viewport.originY = value } == .invalidViewport)
            #expect(reason { $0.eyes[0].viewport.width = value } == .invalidViewport)
            #expect(reason { $0.eyes[1].viewport.height = value } == .invalidViewport)
        }
        #expect(reason { $0.eyes[0].viewport.width = 0 } == .invalidViewport)
        #expect(reason { $0.eyes[0].viewport.height = -10 } == .invalidViewport)
        #expect(reason { $0.eyes[1].rateMap = nil } == .missingRateMap)
        #expect(reason { $0.eyes[1].layer = 2 } == .invalidRateMapLayer)
        #expect(reason { $0.eyes[0].layer = -1 } == .invalidRateMapLayer)

        // P read from the map; a layer the map does not have gives no size.
        let fromMap = FoveatedUpscale.Eye(viewport: Self.viewport, sliceIndex: 1, rateMap: map, layer: 1)
        #expect(fromMap.physicalSize == Size(map.physicalSize(layer: 1)))
        let missing = FoveatedUpscale.Eye(viewport: Self.viewport, sliceIndex: 1, rateMap: map, layer: 2)
        #expect(missing.physicalSize == Size(width: 0, height: 0))

        // A transient reason keeps the pool; only "off" empties it.
        var state = FoveatedUpscale.PlannerState()
        var broken = good
        broken.eyes[1].rateMap = nil
        let entry = Self.ready(Self.key(Size(width: 1024, height: 896)))
        #expect(FoveatedUpscale.planFrame(inputs: broken, ready: [entry], building: nil, state: &state)
            .evictions.isEmpty)
    }

    // MARK: - Rate map selection

    @Test("One layered map gives (map, eye); one map per eye gives (map[eye], 0); missing layers give nil")
    func rateMapSelection() throws {
        let device = try Self.device()
        let layered = try Self.layeredMap(device)
        let left = try Self.singleLayerMap(device, horizontal: [0.4, 1, 0.8])
        let right = try Self.singleLayerMap(device, horizontal: [0.8, 1, 0.4])

        for eye in 0..<2 {
            let selection = try #require(FoveatedUpscale.rateMapSelection(rateMaps: [layered], viewCount: 2, eye: eye))
            #expect(selection.map === layered && selection.layer == eye)
        }
        let perEye = [left, right]
        for eye in 0..<2 {
            let selection = try #require(FoveatedUpscale.rateMapSelection(rateMaps: perEye, viewCount: 2, eye: eye))
            #expect(selection.map === perEye[eye] && selection.layer == 0)
        }
        // The two layouts decode differently, which is what the selection is for.
        let leftLUT = try #require(FoveatedUpscale.makeLUT(map: left, layer: 0,
                                                           physicalSize: Size(left.physicalSize(layer: 0))))
        let rightLUT = try #require(FoveatedUpscale.makeLUT(map: right, layer: 0,
                                                            physicalSize: Size(right.physicalSize(layer: 0))))
        #expect(leftLUT.floats != rightLUT.floats)

        let mono = try #require(FoveatedUpscale.rateMapSelection(rateMaps: [left], viewCount: 1, eye: 0))
        #expect(mono.map === left && mono.layer == 0)
        // One single-layer map cannot describe a second view.
        #expect(FoveatedUpscale.rateMapSelection(rateMaps: [left], viewCount: 2, eye: 1) == nil)
        #expect(FoveatedUpscale.rateMapSelection(rateMaps: [left], viewCount: 2, eye: 0) != nil)
        #expect(FoveatedUpscale.rateMapSelection(rateMaps: [], viewCount: 2, eye: 0) == nil)
        #expect(FoveatedUpscale.rateMapSelection(rateMaps: [layered], viewCount: 2, eye: 2) == nil)
        #expect(FoveatedUpscale.rateMapSelection(rateMaps: [layered], viewCount: 2, eye: -1) == nil)
    }

    // MARK: - Tables

    @Test("Table step is the largest of 8, 4, 2, 1 dividing the granularity; knots reach P")
    func tableLayout() throws {
        #expect(FoveatedUpscale.lutStep(granularity: 32) == 8)
        #expect(FoveatedUpscale.lutStep(granularity: 8) == 8)
        #expect(FoveatedUpscale.lutStep(granularity: 12) == 4)
        #expect(FoveatedUpscale.lutStep(granularity: 6) == 2)
        #expect(FoveatedUpscale.lutStep(granularity: 5) == 1)
        #expect(FoveatedUpscale.lutStep(granularity: 0) == 1)
        #expect(FoveatedUpscale.lutKnotCount(physical: 1000, step: 8) == 126)
        #expect(FoveatedUpscale.lutKnotCount(physical: 1001, step: 8) == 127)
        #expect(FoveatedUpscale.lutKnotCount(physical: 1, step: 8) == 2)

        let map = try Self.layeredMap(Self.device())
        let physical = Size(map.physicalSize(layer: 0))
        let layout = FoveatedUpscale.lutLayout(map: map, physicalSize: physical, baseOffset: 40)
        #expect(Int(layout.step.x) == FoveatedUpscale.lutStep(granularity: map.physicalGranularity.width))
        #expect(layout.offset.x == 40)
        #expect(layout.offset.y == 40 + layout.count.x)
        #expect(Float(layout.count.x - 1) * layout.step.x >= Float(physical.width))
        #expect(Float(layout.count.y - 1) * layout.step.y >= Float(physical.height))
        #expect(layout.floatCount == Int(layout.count.x + layout.count.y))
    }

    @Test("Table lerp equals the map at every low-res pixel centre, per layer, with P smaller than the texture",
          arguments: [Float(0.5), 0.67, 0.75])
    func tableMatchesMap(scale: Float) throws {
        let map = try Self.layeredMap(Self.device())
        let sizes = (0..<2).map { Size(map.physicalSize(layer: $0)) }
        // The layers really are different maps of different sizes.
        #expect(sizes[0] != sizes[1])
        let texture = Size(width: max(sizes[0].width, sizes[1].width) + 160,
                           height: max(sizes[0].height, sizes[1].height) + 96)
        let screen = map.screenSize
        let viewport = MTLViewport(originX: 0, originY: 0, width: Double(screen.width),
                                   height: Double(screen.height), znear: 0, zfar: 1)
        let inputs = FoveatedUpscale.Inputs(
            textureSize: texture,
            eyes: (0..<2).map { FoveatedUpscale.Eye(viewport: viewport, sliceIndex: $0, rateMap: map, layer: $0) },
            scale: scale, layered: true, colorFormat: .rgba16Float, depthFormat: .depth32Float)
        #expect(inputs.eyes.map(\.physicalSize) == sizes)

        let output = FoveatedUpscale.wantedOutputSize(maximumPhysicalSize: inputs.maximumPhysicalSize,
                                                      textureSize: texture)
        var state = FoveatedUpscale.PlannerState()
        let plan = FoveatedUpscale.planFrame(inputs: inputs, ready: [Self.ready(Self.key(output, scale: scale))],
                                             building: nil, state: &state)
        #expect(plan.path == .spatial)

        // Both eyes' tables in one buffer, as the renderer packs them.
        var layouts: [FoveatedUpscale.LUTLayout] = []
        var total = 3
        for eye in 0..<2 {
            let layout = FoveatedUpscale.lutLayout(map: map, physicalSize: sizes[eye], baseOffset: total)
            layouts.append(layout)
            total += layout.floatCount
        }
        var floats = [Float](repeating: .nan, count: total)
        floats.withUnsafeMutableBufferPointer { buffer in
            for eye in 0..<2 {
                FoveatedUpscale.fillLUT(map: map, layer: eye, physicalSize: sizes[eye], layout: layouts[eye],
                                        into: buffer)
            }
        }
        // The fill starts at its base offset and leaves no knot unwritten.
        let untouched = floats[0..<3].filter { $0.isNaN }.count
        let unwritten = floats[3...].filter { !$0.isFinite }.count
        #expect(untouched == 3)
        #expect(unwritten == 0)

        let projection = RenderPrecompute.makePerspectiveProjection(fovyRadians: .pi / 3, aspect: 1.2, nearZ: 0.01,
                                                                    farZ: 500)
        for eye in 0..<2 {
            let params = try #require(FoveatedUpscale.eyeParams(
                plan: plan, inputs: inputs, eye: eye, lut: layouts[eye], projection: projection,
                modelView: matrix_identity_float4x4))
            #expect(params.enabled == 1)
            #expect(params.physicalSize == SIMD2(Float(sizes[eye].width), Float(sizes[eye].height)))
            #expect(params.factor == SIMD2(Float(plan.factor.x), Float(plan.factor.y)))
            #expect(params.lutOffset == layouts[eye].offset && params.lutCount == layouts[eye].count)

            let shaded = plan.eyes[eye].scissor
            var worst = SIMD2<Float>.zero
            var worstOther: Float = 0
            var outside = 0
            floats.withUnsafeBufferPointer { lut in
                // Every fragment the low-res pass shades, margin included.
                for y in 0..<shaded.height {
                    for x in 0..<shaded.width {
                        let sample = FoveatedUpscale.shaderSample(
                            params, lut: lut, position: SIMD2(Float(x) + 0.5, Float(y) + 0.5))
                        let expected = map.screenCoordinates(
                            physicalCoordinates: MTLCoordinate2D(x: sample.physical.x, y: sample.physical.y),
                            layer: eye)
                        worst = simd_max(worst, simd_abs(sample.screen - SIMD2(Float(expected.x), Float(expected.y))))
                        if y == shaded.height / 2, sample.physical.x < Float(sizes[1 - eye].width) {
                            let other = map.screenCoordinates(
                                physicalCoordinates: MTLCoordinate2D(x: sample.physical.x, y: 4), layer: 1 - eye)
                            worstOther = max(worstOther, abs(sample.screen.x - Float(other.x)))
                        }
                        if sample.outside { outside += 1 }
                    }
                }
            }
            #expect(worst.x < 0.01 && worst.y < 0.01, "eye \(eye) scale \(scale): \(worst) px")
            // The other layer's table would be far off: the per-layer choice matters.
            #expect(worstOther > 20, "eye \(eye): other layer differs by only \(worstOther) px")
            // The viewport is the whole screen: nothing is discarded, the
            // replicated margin on the far edge included.
            let content = plan.eyes[eye].contentSize
            #expect(outside == 0)

            // Texel centres land where the design says: (i + 0.5) · k, clamped to P.
            floats.withUnsafeBufferPointer { lut in
                let last = FoveatedUpscale.shaderSample(
                    params, lut: lut,
                    position: SIMD2(Float(content.width) + 1.5, Float(content.height) + 1.5))
                #expect(last.physical == params.physicalSize)
                let first = FoveatedUpscale.shaderSample(params, lut: lut, position: SIMD2(0.5, 0.5))
                #expect(first.physical == params.factor * 0.5)
                #expect(!first.outside)
                #expect(abs(simd_length(first.direction) - 1) < 1e-5)
            }
        }
    }

    @Test("The map is separable and linear between knots, also when P is not a multiple of the step")
    func tableAssumptions() throws {
        let map = try Self.layeredMap(Self.device())
        for layer in 0..<2 {
            let full = Size(map.physicalSize(layer: layer))
            // Separable: x does not depend on y, nor y on x.
            for x in stride(from: 0.5, to: Float(full.width), by: 37) {
                let reference = map.screenCoordinates(physicalCoordinates: MTLCoordinate2D(x: x, y: 0.5), layer: layer).x
                for y in stride(from: 0.5, to: Float(full.height), by: 53) {
                    let value = map.screenCoordinates(physicalCoordinates: MTLCoordinate2D(x: x, y: y), layer: layer)
                    #expect(abs(Float(value.x) - Float(reference)) < 1e-3)
                }
            }
            for y in stride(from: 0.5, to: Float(full.height), by: 37) {
                let reference = map.screenCoordinates(physicalCoordinates: MTLCoordinate2D(x: 0.5, y: y), layer: layer).y
                for x in stride(from: 0.5, to: Float(full.width), by: 53) {
                    let value = map.screenCoordinates(physicalCoordinates: MTLCoordinate2D(x: x, y: y), layer: layer)
                    #expect(abs(Float(value.y) - Float(reference)) < 1e-3)
                }
            }

            // A region that ends between knots: the last knot is extrapolated
            // and the lerp stays exact up to the region's edge.
            let odd = Size(width: full.width - 13, height: full.height - 3)
            let table = try #require(FoveatedUpscale.makeLUT(map: map, layer: layer, physicalSize: odd))
            #expect(odd.width % Int(table.layout.step.x) != 0 || odd.height % Int(table.layout.step.y) != 0
                || table.layout.step == SIMD2<Float>(1, 1))
            var worst: Float = 0
            table.floats.withUnsafeBufferPointer { lut in
                for index in 0...(odd.width * 4) {
                    let x = Float(index) * 0.25
                    let expected = map.screenCoordinates(
                        physicalCoordinates: MTLCoordinate2D(x: x, y: Float(odd.height) * 0.5), layer: layer).x
                    let value = FoveatedUpscale.lutLerp(lut, offset: table.layout.offset.x,
                                                        count: table.layout.count.x, step: table.layout.step.x,
                                                        position: x)
                    worst = max(worst, abs(value - Float(expected)))
                }
                for index in 0...(odd.height * 4) {
                    let y = Float(index) * 0.25
                    let expected = map.screenCoordinates(
                        physicalCoordinates: MTLCoordinate2D(x: Float(odd.width) * 0.5, y: y), layer: layer).y
                    let value = FoveatedUpscale.lutLerp(lut, offset: table.layout.offset.y,
                                                        count: table.layout.count.y, step: table.layout.step.y,
                                                        position: y)
                    worst = max(worst, abs(value - Float(expected)))
                }
                // Hostile positions do not trap.
                for position in [Float.nan, .infinity, -.infinity, -5, 1e30] {
                    _ = FoveatedUpscale.lutLerp(lut, offset: table.layout.offset.x, count: table.layout.count.x,
                                                step: table.layout.step.x, position: position)
                }
            }
            #expect(worst < 0.01, "layer \(layer): \(worst) px")
        }
        #expect(FoveatedUpscale.makeLUT(map: map, layer: 2, physicalSize: Size(width: 64, height: 64)) == nil)
        #expect(FoveatedUpscale.makeLUT(map: map, layer: 0, physicalSize: Size(width: 0, height: 64)) == nil)
    }

    @Test("Viewport test: top-left fill rule inside P, replicated edge kept when the viewport reaches it")
    func outsideViewport() throws {
        // An identity table over 64 physical pixels: screen == physical.
        let layout = FoveatedUpscale.LUTLayout(offset: SIMD2(0, 9), count: SIMD2(9, 9), step: SIMD2(8, 8))
        let floats = (0..<18).map { Float($0 % 9) * 8 }
        var params = FoveatedUpscale.EyeParams.disabled
        params.enabled = 1
        params.physicalSize = SIMD2(64, 64)
        params.viewportOrigin = SIMD2(8, 16)
        params.viewportSize = SIMD2(40, 32)
        params.lutOffset = layout.offset
        params.lutCount = layout.count
        params.lutStep = layout.step
        floats.withUnsafeBufferPointer { lut in
            func sample(_ x: Float, _ y: Float) -> FoveatedUpscale.ShaderSample {
                FoveatedUpscale.shaderSample(params, lut: lut, position: SIMD2(x, y))
            }
            #expect(!sample(8, 16).outside)
            #expect(sample(7.99, 16).outside)
            #expect(sample(8, 15.99).outside)
            #expect(!sample(47.99, 47.99).outside)
            #expect(sample(48, 30).outside)
            #expect(sample(30, 48).outside)
            // NDC: the viewport's corners are (-1, 1) and (1, -1).
            #expect(sample(8, 16).ndc == SIMD2(-1, 1))
            #expect(simd_distance(sample(48, 48).ndc, SIMD2(1, -1)) < 1e-6)
            #expect(simd_distance(sample(28, 32).ndc, SIMD2(0, 0)) < 1e-6)
            // Clamped to P (screen 64), beyond this viewport's far edge.
            #expect(sample(64, 30).outside)
            #expect(sample(70, 30).outside)
        }
        // A viewport that reaches the screen's edge: fragments clamped to P
        // replicate the edge ray and are shaded.
        params.viewportOrigin = SIMD2(0, 0)
        params.viewportSize = SIMD2(64, 64)
        floats.withUnsafeBufferPointer { lut in
            func sample(_ x: Float, _ y: Float) -> FoveatedUpscale.ShaderSample {
                FoveatedUpscale.shaderSample(params, lut: lut, position: SIMD2(x, y))
            }
            #expect(!sample(0, 0).outside)
            #expect(!sample(63.99, 63.99).outside)
            #expect(!sample(64, 10).outside)
            #expect(!sample(65.5, 65.5).outside)
            #expect(sample(65.5, 65.5).physical == SIMD2(64, 64))
            #expect(sample(65.5, 65.5).ndc == SIMD2(1, -1))
        }
        #expect(FoveatedUpscale.EyeParams.disabled.enabled == 0)
    }

    // MARK: - Direction basis

    /// Off-axis perspective with clip w = -z (the form CompositorServices and
    /// RenderPrecompute produce); tangents of the four frustum sides.
    static func offAxisProjection(left: Double, right: Double, bottom: Double, top: Double,
                                  near: Double, far: Double) -> simd_double4x4 {
        simd_double4x4(SIMD4(2 / (right - left), 0, 0, 0),
                       SIMD4(0, 2 / (top - bottom), 0, 0),
                       SIMD4((right + left) / (right - left), (top + bottom) / (top - bottom), far / (near - far), -1),
                       SIMD4(0, 0, near * far / (near - far), 0))
    }

    static func float(_ matrix: simd_double4x4) -> simd_float4x4 {
        simd_float4x4(SIMD4<Float>(matrix.columns.0), SIMD4<Float>(matrix.columns.1),
                      SIMD4<Float>(matrix.columns.2), SIMD4<Float>(matrix.columns.3))
    }

    static func double(_ matrix: simd_float4x4) -> simd_double4x4 {
        simd_double4x4(SIMD4<Double>(matrix.columns.0), SIMD4<Double>(matrix.columns.1),
                       SIMD4<Double>(matrix.columns.2), SIMD4<Double>(matrix.columns.3))
    }

    static func angle(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> Double {
        atan2(simd_length(simd_cross(a, b)), simd_dot(a, b))
    }

    @Test("Basis directions equal per-pixel unprojection for an off-axis eye far from the origin")
    func directionBasis() throws {
        let projection = Self.float(Self.offAxisProjection(left: -1.25, right: 0.85, bottom: -0.8, top: 1.05,
                                                           near: 0.01, far: 500))
        // Camera thousands of units from the model origin, rotated, with a model scale.
        let camera = SIMD3<Double>(3200, -1900, 4100)
        let rotation = simd_double4x4(simd_quatd(angle: 0.7, axis: simd_normalize(SIMD3(0.3, 1, -0.2))))
        var modelFromView = rotation * simd_double4x4(diagonal: SIMD4(0.35, 0.35, 0.35, 1))
        modelFromView.columns.3 = SIMD4(camera, 1)
        let modelView = Self.float(modelFromView.inverse)

        let basis = try #require(FoveatedUpscale.directionBasis(projection: projection, modelView: modelView))

        // Reference in double from the same single-precision matrices the
        // shader gets: the line through two unprojected depths of one pixel.
        let clipToModel = (Self.double(projection) * Self.double(modelView)).inverse
        let forward = Self.double(modelView).inverse * SIMD4<Double>(0, 0, -1, 0)
        func reference(_ ndc: SIMD2<Double>) -> SIMD3<Double> {
            func point(_ depth: Double) -> SIMD3<Double> {
                let h = clipToModel * SIMD4(ndc.x, ndc.y, depth, 1)
                return SIMD3(h.x, h.y, h.z) / h.w
            }
            let direction = simd_normalize(point(0.8) - point(0.2))
            return simd_dot(direction, SIMD3(forward.x, forward.y, forward.z)) < 0 ? -direction : direction
        }

        // What a shader without the basis would do: unproject a point at the
        // basis depth and subtract the camera, in single precision.
        let clipToModelFloat = (projection * modelView).inverse
        let cameraFloat = modelView.inverse.columns.3
        func naive(_ ndc: SIMD2<Float>) -> SIMD3<Float> {
            let h = clipToModelFloat * SIMD4<Float>(ndc.x, ndc.y, Float(FoveatedUpscale.basisClipDepth), 1)
            return simd_normalize(SIMD3(h.x, h.y, h.z) / h.w - SIMD3(cameraFloat.x, cameraFloat.y, cameraFloat.z))
        }

        var worstBasis = 0.0
        var worstNaive = 0.0
        for row in 0...40 {
            for column in 0...40 {
                let ndc = SIMD2<Double>(Double(column) / 20 - 1, Double(row) / 20 - 1)
                let expected = reference(ndc)
                let direction = simd_normalize(basis * SIMD3<Float>(Float(ndc.x), Float(ndc.y), 1))
                worstBasis = max(worstBasis, Self.angle(SIMD3<Double>(direction), expected))
                let naiveDirection = naive(SIMD2<Float>(Float(ndc.x), Float(ndc.y)))
                if naiveDirection.x.isFinite, naiveDirection.y.isFinite, naiveDirection.z.isFinite {
                    worstNaive = max(worstNaive, Self.angle(SIMD3<Double>(naiveDirection), expected))
                } else {
                    worstNaive = .infinity
                }
            }
        }
        #expect(worstBasis < 1e-5, "basis worst \(worstBasis) rad")
        // A foveal pixel is about 4e-4 rad; the naive route is off by more
        // than that here, which is why the basis exists.
        #expect(worstNaive > 1e-4, "naive worst \(worstNaive) rad")
        #expect(worstNaive > 100 * worstBasis, "naive \(worstNaive) rad, basis \(worstBasis) rad")

        // The centre ray is unit length and looks forward.
        #expect(abs(simd_length(basis.columns.2) - 1) < 1e-5)
        #expect(simd_dot(SIMD3<Double>(basis.columns.2), SIMD3(forward.x, forward.y, forward.z)) > 0)

        // A projection with the opposite clip sign gives the same NDC and the
        // opposite unprojection; the basis must not flip the rays.
        var negated = projection
        negated.columns.0 = -negated.columns.0
        negated.columns.1 = -negated.columns.1
        negated.columns.2 = -negated.columns.2
        negated.columns.3 = -negated.columns.3
        let flipped = try #require(FoveatedUpscale.directionBasis(projection: negated, modelView: modelView))
        for column in 0..<3 {
            #expect(simd_distance(flipped[column], basis[column]) < 1e-5)
        }
    }

    @Test("Matrices that describe no camera give no basis, and no parameters")
    func degenerateBasis() throws {
        let projection = RenderPrecompute.makePerspectiveProjection(fovyRadians: 1, aspect: 1, nearZ: 0.01, farZ: 100)
        #expect(FoveatedUpscale.directionBasis(projection: projection, modelView: matrix_identity_float4x4) != nil)
        #expect(FoveatedUpscale.directionBasis(projection: simd_float4x4(), modelView: matrix_identity_float4x4) == nil)
        #expect(FoveatedUpscale.directionBasis(projection: projection, modelView: simd_float4x4()) == nil)
        var broken = projection
        broken.columns.1.y = .nan
        #expect(FoveatedUpscale.directionBasis(projection: broken, modelView: matrix_identity_float4x4) == nil)
        broken.columns.1.y = .infinity
        #expect(FoveatedUpscale.directionBasis(projection: broken, modelView: matrix_identity_float4x4) == nil)

        let map = try Self.layeredMap(Self.device())
        let size = Size(width: 900, height: 800)
        let inputs = Self.inputs(map, physical: [size, size])
        var state = FoveatedUpscale.PlannerState()
        let plan = FoveatedUpscale.planFrame(inputs: inputs,
                                             ready: [Self.ready(Self.key(Size(width: 1024, height: 896)))],
                                             building: nil, state: &state)
        let layout = FoveatedUpscale.lutLayout(map: map, physicalSize: size)
        #expect(FoveatedUpscale.eyeParams(plan: plan, inputs: inputs, eye: 0, lut: layout, projection: projection,
                                          modelView: matrix_identity_float4x4) != nil)
        #expect(FoveatedUpscale.eyeParams(plan: plan, inputs: inputs, eye: 0, lut: layout, projection: broken,
                                          modelView: matrix_identity_float4x4) == nil)
        #expect(FoveatedUpscale.eyeParams(plan: plan, inputs: inputs, eye: 2, lut: layout, projection: projection,
                                          modelView: matrix_identity_float4x4) == nil)
        // A direct plan has no parameters.
        var empty = FoveatedUpscale.PlannerState()
        let direct = FoveatedUpscale.planFrame(inputs: inputs, ready: [], building: nil, state: &empty)
        #expect(FoveatedUpscale.eyeParams(plan: direct, inputs: inputs, eye: 0, lut: layout, projection: projection,
                                          modelView: matrix_identity_float4x4) == nil)
    }

    // MARK: - March guide

    @Test("The guide's grid is coarsened by the smallest power of two that keeps a fragment within the splat limit")
    func marchGuideCoarsening() throws {
        #expect(FoveatedUpscale.marchGuideSplatLimit == 4)
        let limit = FoveatedUpscale.marchGuideSplatLimit * FoveatedUpscale.marchGuideSplatMargin

        func cells(_ spacing: SIMD2<Double>, viewport: SIMD2<Double>, width: Int, height: Int) -> Double {
            let side = MarchGuide.stereoGridSide(viewportWidth: width, viewportHeight: height)
            return max(spacing.x * Double(side.x) / viewport.x, spacing.y * Double(side.y) / viewport.y)
        }
        // Fragment spacing in logical pixels (k / rate). 2048 logical pixels
        // make 512 cells of exactly 4 pixels, so the limit is just under 16.
        for (spacing, expected) in [(2.0, 1), (15.6, 1), (16.0, 2), (31.0, 2), (32.0, 4), (40.0, 4), (70.0, 8)] {
            let viewport = SIMD2<Double>(2048, 2048)
            let result = FoveatedUpscale.marchGuideSize(
                spacings: [(SIMD2(spacing, spacing * 0.5), viewport), (SIMD2(spacing * 0.9, spacing), viewport)],
                width: 2048, height: 2048)
            #expect(result.divisor == expected, "spacing \(spacing)")
            #expect(result.width == 2048 / expected && result.height == 2048 / expected)
            #expect(cells(SIMD2(spacing, spacing), viewport: viewport, width: result.width, height: result.height)
                <= limit)
            if result.divisor > 1 {
                #expect(cells(SIMD2(spacing, spacing), viewport: viewport, width: result.width * 2,
                              height: result.height * 2) > limit)
            }
        }
        // A view just above a power of two has cells of little over 2 pixels:
        // about half the spacing trips it.
        var result = FoveatedUpscale.marchGuideSize(spacings: [(SIMD2(8.3, 2), SIMD2(1100, 1100))],
                                                    width: 1100, height: 1100)
        #expect(result.divisor == 1 && result.width == 1100)
        result = FoveatedUpscale.marchGuideSize(spacings: [(SIMD2(8.6, 2), SIMD2(1100, 1100))],
                                                width: 1100, height: 1100)
        #expect(result.divisor == 2 && result.width == 550 && result.height == 550)
        // Non-finite spacing ends at a one-cell grid instead of looping.
        result = FoveatedUpscale.marchGuideSize(spacings: [(SIMD2(.nan, 1), SIMD2(1024, 1024))],
                                                width: 1024, height: 1024)
        let side = MarchGuide.stereoGridSide(viewportWidth: result.width, viewportHeight: result.height)
        #expect(side.x == 1 && side.y == 1)
        result = FoveatedUpscale.marchGuideSize(spacings: [], width: 0, height: -3)
        #expect(result.divisor == 1 && result.width == 1 && result.height == 1)

        // On a real map the bound from the table covers every pair of
        // neighbouring low-res fragments, and is not loose.
        let map = try Self.layeredMap(Self.device())
        let physical = Size(map.physicalSize(layer: 0))
        let table = try #require(FoveatedUpscale.makeLUT(map: map, layer: 0, physicalSize: physical))
        let factor = SIMD2<Double>(2, 1.49)
        table.floats.withUnsafeBufferPointer { lut in
            let bound = FoveatedUpscale.worstFragmentSpacing(lut: lut, layout: table.layout, factor: factor)
            var measured = SIMD2<Double>.zero
            func screen(_ x: Double, _ y: Double) -> SIMD2<Double> {
                let value = map.screenCoordinates(
                    physicalCoordinates: MTLCoordinate2D(x: Float(min(x, Double(physical.width))),
                                                         y: Float(min(y, Double(physical.height)))), layer: 0)
                return SIMD2(Double(value.x), Double(value.y))
            }
            var index = 0.5
            while (index + 1) * factor.x <= Double(physical.width) {
                measured.x = max(measured.x, screen((index + 1) * factor.x, 8).x - screen(index * factor.x, 8).x)
                index += 1
            }
            index = 0.5
            while (index + 1) * factor.y <= Double(physical.height) {
                measured.y = max(measured.y, screen(8, (index + 1) * factor.y).y - screen(8, index * factor.y).y)
                index += 1
            }
            #expect(measured.x <= bound.x + 0.01 && measured.y <= bound.y + 0.01)
            #expect(measured.x > bound.x * 0.9 && measured.y > bound.y * 0.9,
                    "measured \(measured), bound \(bound)")
            // Foveated: the periphery is more than twice as coarse as k alone.
            #expect(bound.x > 2 * factor.x, "bound \(bound)")

            let screenSize = SIMD2<Double>(Double(map.screenSize.width), Double(map.screenSize.height))
            let size = FoveatedUpscale.marchGuideSize(spacings: [(bound, screenSize)], width: map.screenSize.width,
                                                      height: map.screenSize.height)
            #expect(cells(bound, viewport: screenSize, width: size.width, height: size.height) <= limit)
        }
    }
}

/// A repeatable generator (SplitMix64) for the simulated traces.
private struct FoveatedUpscaleTraceRandom: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9e37_79b9_7f4a_7c15
        var z = state
        z = (z ^ (z >> 30)) &* 0xbf58_476d_1ce4_e5b9
        z = (z ^ (z >> 27)) &* 0x94d0_49bb_1331_11eb
        return z ^ (z >> 31)
    }
}
