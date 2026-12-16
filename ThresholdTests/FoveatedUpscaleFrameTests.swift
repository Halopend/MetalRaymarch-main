#if os(macOS)
import Foundation
import Metal
import simd
import Testing
@testable import Threshold

/// The part of the visionOS renderer's upscale frame that is not compositor
/// code: translating a drawable's description into inputs, choosing where
/// each eye lands, what the governor is told, and the driver that strings a
/// frame together. The headset's `Renderer` calls exactly these.
@Suite("Foveated upscale, frame glue", .serialized)
struct FoveatedUpscaleFrameTests {
    typealias Size = FoveatedUpscale.Size
    typealias Rig = FoveatedUpscaleTests.Rig

    static let textureSize = FoveatedUpscaleTests.textureSize

    static func views(_ rig: Rig, slices: [Int] = [0, 1]) -> [FoveatedUpscale.ViewTarget] {
        slices.map { .init(viewport: rig.scene.screenViewport, textureIndex: 0, sliceIndex: $0) }
    }

    static func inputs(_ rig: Rig, maps: [MTLRasterizationRateMap], scale: Float,
                       format: MTLPixelFormat? = nil) -> FoveatedUpscale.Inputs {
        FoveatedUpscale.inputs(textureSize: textureSize, colorFormat: format ?? rig.format,
                               depthFormat: .depth32Float, layered: true, views: views(rig), rateMaps: maps,
                               scale: scale)
    }

    static func matrices(_ eyes: UniformsArray) -> [(projection: simd_float4x4, modelView: simd_float4x4)] {
        [(eyes.uniforms.0.projectionMatrix, eyes.uniforms.0.modelViewMatrix),
         (eyes.uniforms.1.projectionMatrix, eyes.uniforms.1.modelViewMatrix)]
    }

    // MARK: - Inputs

    @Test("Inputs take each eye's physical size and layer from the rate maps, for one layered map and for a map per view")
    func inputsFromRateMaps() async throws {
        guard let rig = try await FoveatedUpscaleTests.rig(.rgba16Float) else { return }
        let layers = FoveatedUpscaleTests.layers(quality: 1)
        let layered = try rig.scene.rateMap(layers: layers)
        let one = Self.inputs(rig, maps: [layered], scale: 0.75)
        #expect(FoveatedUpscale.ineligibility(one) == nil)
        #expect(one.eyes.map(\.layer) == [0, 1])
        #expect(one.eyes.map(\.sliceIndex) == [0, 1])
        for eye in 0..<2 {
            #expect(one.eyes[eye].physicalSize == Size(layered.physicalSize(layer: eye)))
            #expect(one.eyes[eye].rateMap === layered)
            // The region is the map's, not the texture's.
            #expect(one.eyes[eye].physicalSize != Self.textureSize)
        }
        #expect(one.textureSize == Self.textureSize)

        // One single-layer map per view: layer 0 of the eye's own map.
        let perEye = try layers.map { try rig.scene.rateMap(layers: [$0]) }
        let two = Self.inputs(rig, maps: perEye, scale: 0.75)
        #expect(FoveatedUpscale.ineligibility(two) == nil)
        #expect(two.eyes.map(\.layer) == [0, 0])
        for eye in 0..<2 {
            #expect(two.eyes[eye].rateMap === perEye[eye])
            #expect(two.eyes[eye].physicalSize == Size(perEye[eye].physicalSize(layer: 0)))
        }

        // Slices follow the views, whatever order the drawable lists them in.
        let swapped = FoveatedUpscale.inputs(textureSize: Self.textureSize, colorFormat: rig.format,
                                             depthFormat: .depth32Float, layered: true,
                                             views: Self.views(rig, slices: [1, 0]), rateMaps: [layered], scale: 0.75)
        #expect(swapped.eyes.map(\.sliceIndex) == [1, 0])
        #expect(swapped.eyes.map(\.layer) == [0, 1])
    }

    @Test("A drawable the upscale cannot serve is named ineligible, never trapped on: no map, a missing layer, a dedicated layout, the setting off")
    func ineligibleInputs() async throws {
        guard let rig = try await FoveatedUpscaleTests.rig(.rgba16Float) else { return }
        let layers = FoveatedUpscaleTests.layers(quality: 1)
        // The simulator: no rate maps at all, and a viewport over the texture.
        let texture = Self.textureSize
        let unmapped = (0..<2).map {
            FoveatedUpscale.ViewTarget(viewport: MTLViewport(originX: 0, originY: 0, width: Double(texture.width),
                                                             height: Double(texture.height), znear: 0, zfar: 1),
                                       textureIndex: 0, sliceIndex: $0)
        }
        func unmappedInputs(_ maps: [MTLRasterizationRateMap]) -> FoveatedUpscale.Inputs {
            FoveatedUpscale.inputs(textureSize: texture, colorFormat: rig.format, depthFormat: .depth32Float,
                                   layered: true, views: unmapped, rateMaps: maps, scale: 0.75)
        }
        let none = unmappedInputs([])
        #expect(none.eyes.count == 2 && none.eyes.allSatisfy { $0.rateMap == nil && $0.physicalSize == texture })
        #expect(FoveatedUpscale.ineligibility(none) == .missingRateMap)
        // A viewport larger than the texture with no map to say what is
        // rendered: still ineligible, whatever the reason given.
        #expect(FoveatedUpscale.ineligibility(Self.inputs(rig, maps: [], scale: 0.75)) != nil)
        // One map with a single layer for two views: the second eye has none.
        let single = try rig.scene.rateMap(layers: [layers[0]])
        let short = unmappedInputs([single])
        #expect(short.eyes[0].rateMap === single && short.eyes[1].rateMap == nil)
        #expect(FoveatedUpscale.ineligibility(short) == .missingRateMap)
        let layered = try rig.scene.rateMap(layers: layers)
        var dedicated = Self.inputs(rig, maps: [layered], scale: 0.75)
        dedicated.layered = false
        #expect(FoveatedUpscale.ineligibility(dedicated) == .notLayered)
        #expect(FoveatedUpscale.ineligibility(Self.inputs(rig, maps: [layered], scale: 1)) == .scaleOff)
        // A viewport that is not finite stands in as an empty region.
        let broken = FoveatedUpscale.inputs(
            textureSize: Self.textureSize, colorFormat: rig.format, depthFormat: .depth32Float, layered: true,
            views: [.init(viewport: MTLViewport(originX: 0, originY: 0, width: .nan, height: .infinity,
                                                znear: 0, zfar: 1), textureIndex: 0, sliceIndex: 0)],
            rateMaps: [], scale: 0.75)
        #expect(FoveatedUpscale.ineligibility(broken) != nil)

        #expect(FoveatedUpscale.engages(0.75) && FoveatedUpscale.engages(0.5))
        #expect(!FoveatedUpscale.engages(1) && !FoveatedUpscale.engages(0.99) && !FoveatedUpscale.engages(.nan)
                && !FoveatedUpscale.engages(0))
        // The picker's options either engage or are Off.
        for option in QualityConfig.visionUpscaleScaleOptions {
            #expect(FoveatedUpscale.engages(option) == (option != QualityConfig.visionUpscaleScaleOff))
        }
    }

    // MARK: - Destinations

    @Test("Colour lands in the drawable's slice, or in the filter source's slice for the eye; depth always in the drawable")
    func destinations() async throws {
        guard let rig = try await FoveatedUpscaleTests.rig(.rgba16Float) else { return }
        let map = try rig.map(quality: FoveatedUpscaleTests.reducedQuality)
        // The drawable lists its views in the other order.
        let inputs = FoveatedUpscale.inputs(textureSize: Self.textureSize, colorFormat: rig.format,
                                            depthFormat: .depth32Float, layered: true,
                                            views: Self.views(rig, slices: [1, 0]), rateMaps: [map], scale: 0.67)
        let drawable = try rig.drawable()
        let direct = try #require(FoveatedUpscale.landingDestinations(
            inputs: inputs, colorTextures: [drawable.color], depthTextures: [drawable.depth], colorOverride: nil))
        #expect(direct.count == 2)
        for eye in 0..<2 {
            #expect(direct[eye].color === drawable.color && direct[eye].depth === drawable.depth)
            #expect(direct[eye].colorSlice == inputs.eyes[eye].sliceIndex)
            #expect(direct[eye].depthSlice == inputs.eyes[eye].sliceIndex)
        }

        // The filter source is filled by eye index, as the direct pass's
        // vertex amplification fills it, and may be smaller than the drawable.
        let maximum = inputs.maximumPhysicalSize
        let compact = Size(width: (maximum.width + 63) / 64 * 64, height: (maximum.height + 63) / 64 * 64)
        let source = try rig.scene.arrayTexture(rig.format, width: compact.width, height: compact.height)
        let filtered = try #require(FoveatedUpscale.landingDestinations(
            inputs: inputs, colorTextures: [drawable.color], depthTextures: [drawable.depth], colorOverride: source))
        for eye in 0..<2 {
            #expect(filtered[eye].color === source && filtered[eye].colorSlice == eye)
            #expect(filtered[eye].depth === drawable.depth)
            #expect(filtered[eye].depthSlice == inputs.eyes[eye].sliceIndex)
        }

        // Refused rather than encoded wrong.
        let small = try rig.scene.arrayTexture(rig.format, width: maximum.width - 1, height: maximum.height)
        #expect(FoveatedUpscale.landingDestinations(inputs: inputs, colorTextures: [drawable.color],
                                                    depthTextures: [drawable.depth], colorOverride: small) == nil)
        let otherFormat = try rig.scene.arrayTexture(.bgra8Unorm_srgb, width: compact.width, height: compact.height)
        #expect(FoveatedUpscale.landingDestinations(inputs: inputs, colorTextures: [drawable.color],
                                                    depthTextures: [drawable.depth], colorOverride: otherFormat) == nil)
        #expect(FoveatedUpscale.landingDestinations(inputs: inputs, colorTextures: [], depthTextures: [drawable.depth],
                                                    colorOverride: nil) == nil)
        #expect(FoveatedUpscale.landingDestinations(inputs: inputs, colorTextures: [drawable.color], depthTextures: [],
                                                    colorOverride: nil) == nil)
        var beyond = inputs
        beyond.eyes[1].sliceIndex = 2
        #expect(FoveatedUpscale.landingDestinations(inputs: beyond, colorTextures: [drawable.color],
                                                    depthTextures: [drawable.depth], colorOverride: nil) == nil)
        beyond.eyes[1].sliceIndex = 0
        beyond.eyes[1].textureIndex = 1
        #expect(FoveatedUpscale.landingDestinations(inputs: beyond, colorTextures: [drawable.color],
                                                    depthTextures: [drawable.depth], colorOverride: nil) == nil)
    }

    // MARK: - Governor

    @Test("The governor's cost model is reset when the drawn path or the scale changes, and stand-in frames stay out of it")
    func pathTracker() {
        typealias Signal = FoveatedUpscale.PathTracker.Signal
        var tracker = FoveatedUpscale.PathTracker()
        // Off from the start: nothing to say, ever.
        #expect(tracker.record(drawn: .direct, scale: 1, planned: .direct, planTransient: false, buildRefused: false)
                == Signal(transient: false, resetCostModel: false, pathChanged: false))
        #expect(tracker.record(drawn: .direct, scale: 1, planned: .direct, planTransient: false, buildRefused: false)
                == Signal(transient: false, resetCostModel: false, pathChanged: false))
        // Turned on: direct frames while the first entry builds cost what a
        // direct frame costs but stand in for the upscale, and the scale
        // changed, so the model goes.
        #expect(tracker.record(drawn: .direct, scale: 0.75, planned: .direct, planTransient: true, buildRefused: false)
                == Signal(transient: true, resetCostModel: true, pathChanged: false))
        #expect(tracker.record(drawn: .direct, scale: 0.75, planned: .direct, planTransient: true, buildRefused: false)
                == Signal(transient: true, resetCostModel: false, pathChanged: false))
        // The entry arrives.
        #expect(tracker.record(drawn: .spatial, scale: 0.75, planned: .spatial, planTransient: true, buildRefused: false)
                == Signal(transient: true, resetCostModel: true, pathChanged: true))
        #expect(tracker.record(drawn: .spatial, scale: 0.75, planned: .spatial, planTransient: false, buildRefused: false)
                == Signal(transient: false, resetCostModel: false, pathChanged: false))
        // A rebuild: bilinear through the old entry, then back.
        #expect(tracker.record(drawn: .basic, scale: 0.75, planned: .basic, planTransient: true, buildRefused: false)
                == Signal(transient: true, resetCostModel: true, pathChanged: true))
        #expect(tracker.record(drawn: .basic, scale: 0.75, planned: .basic, planTransient: true, buildRefused: false)
                == Signal(transient: true, resetCostModel: false, pathChanged: false))
        #expect(tracker.record(drawn: .spatial, scale: 0.75, planned: .spatial, planTransient: true, buildRefused: false)
                == Signal(transient: true, resetCostModel: true, pathChanged: true))
        // Another scale on the same path is another renderer too.
        #expect(tracker.record(drawn: .spatial, scale: 0.5, planned: .spatial, planTransient: false, buildRefused: false)
                == Signal(transient: true, resetCostModel: true, pathChanged: false))
        // A build that will never happen: the bilinear frames are what the
        // renderer does now, and the governor must see them.
        #expect(tracker.record(drawn: .basic, scale: 0.5, planned: .basic, planTransient: true, buildRefused: true)
                == Signal(transient: true, resetCostModel: true, pathChanged: true))
        #expect(tracker.record(drawn: .basic, scale: 0.5, planned: .basic, planTransient: true, buildRefused: true)
                == Signal(transient: false, resetCostModel: false, pathChanged: false))
        // Turned off.
        #expect(tracker.record(drawn: .direct, scale: 1, planned: .direct, planTransient: false, buildRefused: false)
                == Signal(transient: true, resetCostModel: true, pathChanged: true))
        #expect(tracker.record(drawn: .direct, scale: 1, planned: .direct, planTransient: false, buildRefused: false)
                == Signal(transient: false, resetCostModel: false, pathChanged: false))
    }

    @Test("An upscale that keeps being drawn direct stops counting as a stand-in, so the governor is not blinded for good")
    func fallbackIsBounded() {
        var tracker = FoveatedUpscale.PathTracker()
        let limit = FoveatedUpscale.PathTracker.fallbackTransientFrames
        var transientFrames = 0
        for frame in 0..<(limit + 50) {
            let signal = tracker.record(drawn: .direct, scale: 0.75, planned: .spatial, planTransient: false,
                                        buildRefused: false)
            if signal.transient { transientFrames += 1 }
            #expect(!signal.pathChanged)
            #expect(signal.transient == (frame < limit), "frame \(frame)")
        }
        #expect(transientFrames == limit)
        // The upscale works again, then fails again: a fresh allowance.
        #expect(tracker.record(drawn: .spatial, scale: 0.75, planned: .spatial, planTransient: false,
                               buildRefused: false).resetCostModel)
        #expect(tracker.record(drawn: .direct, scale: 0.75, planned: .spatial, planTransient: false,
                               buildRefused: false).transient)
        #expect(tracker.record(drawn: .direct, scale: 0.75, planned: .spatial, planTransient: false,
                               buildRefused: false).transient)
    }

    @Test("Auto falls back on persistent direct draws, including plans with no usable rate map")
    func automaticDirectFallback() {
        for plan in [FoveatedUpscale.Path.direct, .spatial] {
            var tracker = FoveatedUpscale.PathTracker()
            for _ in 0..<FoveatedUpscale.PathTracker.automaticFallbackFrames {
                #expect(!tracker.needsCompositorFallback)
                _ = tracker.record(drawn: .direct, scale: 0.5, planned: plan, planTransient: true,
                                   buildRefused: false, automaticScale: true)
            }
            #expect(tracker.needsCompositorFallback)
            let steady = tracker.record(drawn: .direct, scale: 0.5, planned: plan, planTransient: true,
                                        buildRefused: false, automaticScale: true)
            #expect(!steady.transient)
            let landed = tracker.record(drawn: .spatial, scale: 0.5, planned: .spatial, planTransient: false,
                                        buildRefused: false, automaticScale: true)
            #expect(!tracker.needsCompositorFallback && landed.resetCostModel)
        }
    }

    @Test("Upscale stand-in frames reach the governor as transient, and a reset really empties its cost model")
    func governorWiring() {
        var breakdown = FramePhaseBreakdown()
        #expect(!breakdown.governorTransient)
        #expect(breakdown.upscaleDescription == "n/a")
        breakdown.upscaleTransient = true
        #expect(breakdown.governorTransient)
        breakdown.upscaleTransient = false
        breakdown.fallbackPipeline = true
        #expect(breakdown.governorTransient)
        breakdown.upscalePath = FoveatedUpscale.Path.direct.rawValue
        #expect(breakdown.upscaleDescription == "Direct")
        breakdown.upscalePath = FoveatedUpscale.Path.spatial.rawValue
        breakdown.upscaleInputWidth = 512
        breakdown.upscaleInputHeight = 480
        #expect(breakdown.upscaleDescription == "Spatial(512x480)")
        // The diagnostics strings the headset publishes.
        #expect(FoveatedUpscale.Path.spatial.rawValue == "Spatial" && FoveatedUpscale.Path.basic.rawValue == "Basic"
                && FoveatedUpscale.Path.direct.rawValue == "Direct")

        // Transient samples never enter the window; steady ones do, and a
        // reset drops them. Read through the controller's own decision: with
        // samples far over budget it lowers quality, without them it cannot.
        func controller(transient: Bool, reset: Bool) -> Float {
            var governor = AdaptiveRenderQualityController()
            var now: CFTimeInterval = 100
            var quality = governor.update(smoothedFPS: 90, ceiling: 0.7, sceneFloor: 0.05, now: now, enabled: true,
                                          frameInterval: 1.0 / 90.0)
            for _ in 0..<600 {
                now += 1.0 / 90.0
                governor.recordGPUFrame(ms: 40, renderQuality: quality, now: now, transient: transient)
                if reset { governor.resetCostModel() }
                quality = governor.update(smoothedFPS: 90, ceiling: 0.7, sceneFloor: 0.05, now: now, enabled: true,
                                          frameInterval: 1.0 / 90.0)
            }
            return quality
        }
        let steady = controller(transient: false, reset: false)
        let standIn = controller(transient: true, reset: false)
        let resetEveryFrame = controller(transient: false, reset: true)
        #expect(steady < 0.7, "40 ms GPU frames at 90 Hz must lower quality: \(steady)")
        #expect(standIn == 0.7, "transient frames must not: \(standIn)")
        #expect(resetEveryFrame == 0.7, "nor a model that is reset before it can be read: \(resetEveryFrame)")
    }

    // MARK: - Driver

    /// One frame through the driver, as `Renderer.renderFrame` runs it.
    @discardableResult
    static func frame(_ rig: Rig, driver: FoveatedUpscaleDriver, inputs: FoveatedUpscale.Inputs,
                      eyes: UniformsArray, drawable: FoveatedUpscaleTests.Drawable, colorOverride: MTLTexture? = nil,
                      withDestinations: Bool = true, slot: Int = 0,
                      guide: MarchGuide? = nil) async throws -> (report: FoveatedUpscaleDriver.Report,
                                                                 frame: FoveatedUpscaleDriver.Frame?,
                                                                 encoded: FoveatedUpscaleDriver.Encoded?) {
        guard FoveatedUpscale.engages(inputs.scale) else {
            driver.turnOff()
            return (driver.finishFrame(drawn: .direct), nil, nil)
        }
        let destinations = withDestinations
            ? FoveatedUpscale.landingDestinations(inputs: inputs, colorTextures: [drawable.color],
                                                  depthTextures: [drawable.depth], colorOverride: colorOverride)
            : nil
        guard let frame = driver.prepare(inputs: inputs, slot: slot, matrices: matrices(eyes),
                                         destinations: destinations) else {
            return (driver.finishFrame(drawn: .direct), nil, nil)
        }
        let uniforms = try rig.scene.uniformsBuffer(eyes)
        let guide = guide ?? MarchGuide(device: rig.device, eyeCount: 2)
        var encoded = FoveatedUpscaleDriver.Encoded.nothing
        try await rig.scene.run { command in
            encoded = driver.encode(
                frame, commandBuffer: command, clearColor: rig.clear(passthrough: false),
                sceneDepthState: rig.sceneDepth, marchGuide: guide, eyeUniforms: eyes,
                guideWidth: rig.scene.screenSize, guideHeight: rig.scene.screenSize) { encoder in
                    encoder.setRenderPipelineState(rig.scene.pipeline)
                    encoder.setVertexBuffer(rig.scene.mesh, offset: 0, index: BufferIndex.meshPositions.rawValue)
                    encoder.setVertexBuffer(uniforms, offset: 0, index: BufferIndex.uniforms.rawValue)
                    encoder.setFragmentBuffer(uniforms, offset: 0, index: BufferIndex.uniforms.rawValue)
                    encoder.setFragmentBuffer(rig.scene.counters, offset: 0, index: BufferIndex.benchCounters.rawValue)
                }
        }
        let drawn = encoded == .landed ? frame.plan.path : .direct
        return (driver.finishFrame(drawn: drawn), frame, encoded)
    }

    static func waitForEntry(_ driver: FoveatedUpscaleDriver) async throws {
        let deadline = Date().addingTimeInterval(20)
        while driver.upscaler.readyEntries.isEmpty {
            try #require(Date() < deadline, "no entry was built within 20 s")
            try await Task.sleep(nanoseconds: 5_000_000)
        }
    }

    static func installLanding(_ rig: Rig, on driver: FoveatedUpscaleDriver) {
        driver.installLanding(.init(pipeline: rig.landingPipeline, depthState: rig.landingDepth,
                                    colorFormat: rig.format, depthFormat: .depth32Float))
    }

    @Test("The stereo scene pass clears the padded scaler input at 30% inside an 80% allocation")
    func adaptiveScenePassSize() throws {
        let output = Size(width: 1000, height: 800)
        let entry = FoveatedUpscale.entryKey(outputSize: output, scale: 0.8, colorFormat: .rgba16Float,
                                             depthFormat: .depth32Float, viewCount: 2)
        let eyes = [Size(width: 990, height: 750), Size(width: 960, height: 800)].map { physical in
            let content = FoveatedUpscale.contentSize(outputSize: physical, scale: 0.3)
            return FoveatedUpscale.EyePlan(physicalSize: physical, contentSize: content,
                shadedSize: Size(width: content.width + FoveatedUpscale.scissorMargin,
                                 height: content.height + FoveatedUpscale.scissorMargin))
        }
        var plan = FoveatedUpscale.FramePlan(path: .spatial, ineligibility: nil, entry: entry,
            factorNumerator: output, factorDenominator: Size(width: 300, height: 240), eyes: eyes,
            transient: false, pathChanged: false, wantedEntry: entry, buildRequest: nil, evictions: [])
        let size = try #require(FoveatedUpscale.scenePassSize(for: plan))
        #expect(size == Size(width: 300 + entry.pad, height: 240 + entry.pad))
        #expect(size.pixels < entry.lowResolutionSize.pixels)
        #expect(eyes.allSatisfy { $0.shadedSize.fits(in: size) })
        plan.eyes[1].shadedSize.height = size.height + 1
        #expect(FoveatedUpscale.scenePassSize(for: plan) == nil)
        plan.factorDenominator = entry.contentSize
        #expect(FoveatedUpscale.scenePassSize(for: plan) == entry.lowResolutionSize)
    }

    @Test("One MetalFX scaler pair matches separately sized stereo colour and depth at 30–80%")
    func adaptiveInputRegion() async throws {
        guard let rig = try await FoveatedUpscaleTests.rig(.bgra8Unorm_srgb) else { return }
        let map = try rig.map(quality: 1)
        var inputs = Self.inputs(rig, maps: [map], scale: 0.5)
        inputs.qualityPinned = true
        inputs.automaticScale = true
        let eyes = rig.eyes()
        let driver = FoveatedUpscaleDriver(device: rig.device, slotCount: 2)
        Self.installLanding(rig, on: driver)
        let drawable = try rig.drawable()
        let reference = try rig.drawable()
        _ = try await Self.frame(rig, driver: driver, inputs: inputs, eyes: eyes, drawable: drawable)
        try await Self.waitForEntry(driver)
        let key = try #require(driver.upscaler.readyEntries.first?.key)
        let entry = try #require(driver.upscaler.entry(for: key))
        for scale in [Float(0.8), 0.3, 0.4, 0.57] {
            inputs.scale = scale
            let result = try await Self.frame(rig, driver: driver, inputs: inputs, eyes: eyes, drawable: drawable)
            let frame = try #require(result.frame)
            #expect(result.encoded == .landed && frame.entry === entry)
            #expect(frame.plan.buildRequest == nil)
            var fixed = inputs
            fixed.automaticScale = false
            let expected = try rig.plan(fixed, outputSize: key.outputSize)
            #expect(frame.plan.path == expected.plan.path && frame.plan.factor == expected.plan.factor)
            let clear = rig.clear(passthrough: false)
            try await rig.renderUpscaled(plan: expected.plan, entry: expected.entry, inputs: fixed,
                eyes: eyes, sceneClear: clear,
                landings: [.init(plan: expected.plan, drawable: reference, clearColor: clear)])
            let actual = try await rig.read(drawable, inputs: inputs)
            let target = try await rig.read(reference, inputs: fixed)
            for eye in 0..<2 {
                #expect(actual[eye].depth == target[eye].depth)
                #expect(FoveatedUpscaleTests.psnr(actual[eye].color, target[eye].color) > 40)
            }
        }
    }

    @Test("The driver's frame is the production chain's frame, pixel for pixel, from a cold start through the build to a steady path",
          arguments: FoveatedUpscaleTests.formats)
    func driverFrame(format: MTLPixelFormat) async throws {
        guard let rig = try await FoveatedUpscaleTests.rig(format) else { return }
        let map = try rig.map(quality: FoveatedUpscaleTests.reducedQuality)
        let inputs = Self.inputs(rig, maps: [map], scale: 0.67)
        let eyes = rig.eyes()
        let driver = FoveatedUpscaleDriver(device: rig.device, slotCount: 2)
        let drawable = try rig.drawable()
        let poison = MTLClearColor(red: 0.9, green: 0.1, blue: 0.9, alpha: 0.3)
        try await rig.fill(drawable, color: poison, depth: 0.25)

        // Frame 1: nothing is built yet. Direct, a build is on its way, and
        // the frame is not steady-state cost.
        let first = try await Self.frame(rig, driver: driver, inputs: inputs, eyes: eyes, drawable: drawable)
        #expect(first.frame == nil && first.report.path == .direct)
        #expect(first.report.transient && !first.report.pathChanged && first.report.inputSize == nil)
        try await Self.waitForEntry(driver)

        // The entry is ready but the landing pipeline is not: still direct,
        // nothing encoded, and the frame counts as a stand-in.
        #expect(!driver.hasLanding(colorFormat: format, depthFormat: .depth32Float))
        let unlanded = try await Self.frame(rig, driver: driver, inputs: inputs, eyes: eyes, drawable: drawable)
        #expect(unlanded.frame == nil && unlanded.report.path == .direct && unlanded.report.transient)
        #expect(!unlanded.report.resetCostModel)
        Self.installLanding(rig, on: driver)
        #expect(driver.hasLanding(colorFormat: format, depthFormat: .depth32Float))
        #expect(!driver.hasLanding(colorFormat: .bgra8Unorm, depthFormat: .depth32Float))

        // No destination (a drawable the frame cannot land in): direct.
        let nowhere = try await Self.frame(rig, driver: driver, inputs: inputs, eyes: eyes, drawable: drawable,
                                           withDestinations: false)
        #expect(nowhere.frame == nil && nowhere.report.path == .direct)

        // The first upscale frame.
        let landed = try await Self.frame(rig, driver: driver, inputs: inputs, eyes: eyes, drawable: drawable)
        let frame = try #require(landed.frame)
        #expect(landed.encoded == .landed)
        #if arch(arm64)
        #expect(frame.plan.path == .spatial, "Apple silicon builds spatial scalers")
        #endif
        #expect(landed.report.path == frame.plan.path)
        #expect(landed.report.pathChanged && landed.report.resetCostModel && landed.report.transient)
        #expect(landed.report.inputSize == frame.plan.eyes[0].contentSize)
        #expect(frame.destinations.count == 2)
        let driven = try await rig.read(drawable, inputs: inputs)

        // The same plan and entry through the calls the other suite measures
        // against the direct render.
        let expectedDrawable = try rig.drawable()
        try await rig.fill(expectedDrawable, color: poison, depth: 0.25)
        try await rig.renderUpscaled(plan: frame.plan, entry: frame.entry, inputs: inputs, eyes: eyes,
                                     sceneClear: rig.clear(passthrough: false),
                                     landings: [.init(plan: frame.plan, drawable: expectedDrawable,
                                                      clearColor: rig.clear(passthrough: false))])
        let expected = try await rig.read(expectedDrawable, inputs: inputs)
        // And the direct render itself.
        let referenceDrawable = try rig.drawable()
        try await rig.renderReference(map: map, eyes: eyes, into: referenceDrawable,
                                      clearColor: rig.clear(passthrough: false))
        let reference = try await rig.read(referenceDrawable, inputs: inputs)
        for eye in 0..<2 {
            #expect(driven[eye].color.pixels == expected[eye].color.pixels, "eye \(eye): colour")
            #expect(driven[eye].depth == expected[eye].depth, "eye \(eye): depth")
            let psnr = FoveatedUpscaleTests.psnr(driven[eye].color, reference[eye].color)
            let shift = FoveatedUpscaleTests.registration(driven[eye], reference[eye])
            print("Foveated upscale driver [\(FoveatedUpscaleTests.name(format)), eye \(eye)]: path "
                + "\(frame.plan.path.rawValue), PSNR vs direct \(FoveatedUpscaleTests.format(psnr)) dB, shift "
                + "\(FoveatedUpscaleTests.format(shift.x)), \(FoveatedUpscaleTests.format(shift.y)) px")
            #expect(psnr >= FoveatedUpscaleTests.psnrFloor(format), "eye \(eye): \(psnr) dB against the direct render")
            FoveatedUpscaleTests.expectRegistered(shift, "driver, eye \(eye)")
            // Outside the physical region the slice is the clear, not the poison.
            let texture = Self.textureSize, physical = inputs.eyes[eye].physicalSize
            let whole = try await rig.scene.readDepth(drawable.depth, slice: eye, width: texture.width,
                                                      height: texture.height)
            var uncleared = 0
            for y in 0..<texture.height {
                for x in 0..<texture.width where x >= physical.width || y >= physical.height {
                    if whole[y * texture.width + x] != 1 { uncleared += 1 }
                }
            }
            #expect(uncleared == 0, "eye \(eye): \(uncleared) depth texels outside P not cleared")
        }

        // Steady from the second upscale frame on, in the other slot.
        let steady = try await Self.frame(rig, driver: driver, inputs: inputs, eyes: eyes, drawable: drawable, slot: 1)
        #expect(steady.encoded == .landed && steady.report.path == frame.plan.path)
        #expect(!steady.report.transient && !steady.report.resetCostModel && !steady.report.pathChanged)
        let again = try await rig.read(drawable, inputs: inputs)
        for eye in 0..<2 {
            #expect(again[eye].color.pixels == driven[eye].color.pixels, "eye \(eye): slot 1 differs from slot 0")
        }

        // With an output filter active colour lands in the filter's source
        // (by eye), depth still in the drawable.
        let maximum = inputs.maximumPhysicalSize
        let compact = Size(width: (maximum.width + 63) / 64 * 64, height: (maximum.height + 63) / 64 * 64)
        let source = try rig.scene.arrayTexture(format, width: compact.width, height: compact.height)
        try await rig.fill(drawable, color: poison, depth: 0.25)
        let filtered = try await Self.frame(rig, driver: driver, inputs: inputs, eyes: eyes, drawable: drawable,
                                            colorOverride: source)
        #expect(filtered.encoded == .landed && !filtered.report.transient)
        for eye in 0..<2 {
            let physical = inputs.eyes[eye].physicalSize
            let color = try await rig.scene.readColor(source, slice: eye, width: physical.width, height: physical.height)
            #expect(color.pixels == driven[eye].color.pixels, "eye \(eye): filter source colour")
            let depth = try await rig.scene.readDepth(drawable.depth, slice: eye, width: physical.width,
                                                      height: physical.height)
            #expect(depth == driven[eye].depth, "eye \(eye): drawable depth with a filter source")
            // The drawable's own colour was not touched.
            let untouched = try await rig.scene.readColor(drawable.color, slice: eye, width: 8, height: 8)
            #expect(untouched.pixels.allSatisfy { abs($0.w - 0.3) < 0.01 }, "eye \(eye): drawable colour was written")
        }

        // Turned off: the pool is emptied at once, the path change resets the
        // model, and from then on a frame does nothing.
        var off = inputs
        off.scale = 1
        let turnedOff = try await Self.frame(rig, driver: driver, inputs: off, eyes: eyes, drawable: drawable)
        #expect(turnedOff.report.path == .direct && turnedOff.report.pathChanged && turnedOff.report.resetCostModel)
        #expect(driver.upscaler.readyEntries.isEmpty && driver.upscaler.building == nil)
        let stillOff = try await Self.frame(rig, driver: driver, inputs: off, eyes: eyes, drawable: drawable)
        #expect(!stillOff.report.transient && !stillOff.report.resetCostModel && !stillOff.report.pathChanged)
        #expect(driver.upscaler.readyEntries.isEmpty)
    }

    @Test("A landing pipeline that failed to build holds no entries: the pool is dropped and not refilled until a pipeline is installed")
    func landingFailureDropsThePool() async throws {
        guard let rig = try await FoveatedUpscaleTests.rig(.rgba16Float) else { return }
        let map = try rig.map(quality: FoveatedUpscaleTests.reducedQuality)
        let inputs = Self.inputs(rig, maps: [map], scale: 0.67)
        let eyes = rig.eyes()
        let driver = FoveatedUpscaleDriver(device: rig.device, slotCount: 2)
        let drawable = try rig.drawable()

        // While the first pipeline build is in progress the entry is built
        // beside it: nothing has failed yet.
        let first = try await Self.frame(rig, driver: driver, inputs: inputs, eyes: eyes, drawable: drawable)
        #expect(first.report.path == .direct && first.report.transient)
        #expect(driver.upscaler.building != nil || !driver.upscaler.readyEntries.isEmpty)
        try await Self.waitForEntry(driver)
        #expect(!driver.upscaler.readyEntries.isEmpty)

        // The pipeline build fails. The entries go, and the frames that
        // follow build nothing: before, they kept up to the whole budget
        // alive (and rebuilt it on every size change) for frames that could
        // never land.
        driver.landingFailed()
        #expect(driver.upscaler.readyEntries.isEmpty && driver.upscaler.building == nil)
        for index in 0..<5 {
            let failed = try await Self.frame(rig, driver: driver, inputs: inputs, eyes: eyes, drawable: drawable)
            #expect(failed.frame == nil && failed.report.path == .direct)
            #expect(driver.upscaler.readyEntries.isEmpty && driver.upscaler.building == nil, "frame \(index)")
            // Direct is what the renderer does now: the governor sees its
            // cost at once instead of 180 stand-in frames.
            #expect(!failed.report.transient && !failed.report.resetCostModel, "frame \(index)")
        }
        // Another physical size (a Render Quality step) builds nothing either.
        let smaller = Self.inputs(rig, maps: [try rig.map(quality: 0.5)], scale: 0.67)
        try await Self.frame(rig, driver: driver, inputs: smaller, eyes: eyes, drawable: drawable)
        #expect(driver.upscaler.readyEntries.isEmpty && driver.upscaler.building == nil)
        // A repeated failure (the renderer retries) changes nothing.
        driver.landingFailed()
        #expect(driver.upscaler.readyEntries.isEmpty && driver.upscaler.building == nil)

        // A later attempt succeeds: the pool starts again and frames land.
        Self.installLanding(rig, on: driver)
        let restarted = try await Self.frame(rig, driver: driver, inputs: inputs, eyes: eyes, drawable: drawable)
        #expect(restarted.frame == nil && restarted.report.transient)
        try await Self.waitForEntry(driver)
        let landed = try await Self.frame(rig, driver: driver, inputs: inputs, eyes: eyes, drawable: drawable)
        #expect(landed.encoded == .landed && landed.report.path != .direct)

        // A failure for a drawable of other formats is the old drawable's:
        // the new one plans again while its own pipeline is built.
        driver.landingFailed()
        #expect(driver.upscaler.readyEntries.isEmpty)
        let other = Self.inputs(rig, maps: [map], scale: 0.67, format: .bgra8Unorm_srgb)
        #expect(driver.prepare(inputs: other, slot: 0, matrices: Self.matrices(eyes), destinations: nil) == nil)
        #expect(driver.upscaler.building != nil || !driver.upscaler.readyEntries.isEmpty)
        _ = driver.finishFrame(drawn: .direct)

        // Stopping clears the failure with everything else.
        driver.landingFailed()
        driver.reset()
        try await Self.frame(rig, driver: driver, inputs: inputs, eyes: eyes, drawable: drawable)
        #expect(driver.upscaler.building != nil || !driver.upscaler.readyEntries.isEmpty)
        driver.reset()
    }

    @Test("A drawable of another format empties the pool; a stopped renderer leaves nothing behind")
    func driverLifetime() async throws {
        guard let rig = try await FoveatedUpscaleTests.rig(.rgba16Float) else { return }
        let map = try rig.map(quality: FoveatedUpscaleTests.reducedQuality)
        let inputs = Self.inputs(rig, maps: [map], scale: 0.5)
        let eyes = rig.eyes()
        let driver = FoveatedUpscaleDriver(device: rig.device, slotCount: 2)
        Self.installLanding(rig, on: driver)
        let drawable = try rig.drawable()
        try await Self.frame(rig, driver: driver, inputs: inputs, eyes: eyes, drawable: drawable)
        try await Self.waitForEntry(driver)
        let landed = try await Self.frame(rig, driver: driver, inputs: inputs, eyes: eyes, drawable: drawable)
        #expect(landed.encoded == .landed)
        let built = driver.upscaler.readyEntries
        #expect(built.count == 1 && built[0].key.colorFormat == .rgba16Float)

        // The layer comes back in the 8-bit format: no entry of the old one
        // may serve, and the landing pipeline no longer matches.
        let other = Self.inputs(rig, maps: [map], scale: 0.5, format: .bgra8Unorm_srgb)
        let changed = driver.prepare(inputs: other, slot: 0, matrices: Self.matrices(eyes), destinations: nil)
        #expect(changed == nil)
        #expect(!driver.upscaler.readyEntries.contains { $0.key.colorFormat == .rgba16Float })
        #expect(driver.finishFrame(drawn: .direct).path == .direct)

        // Back to the first format: the 8-bit build on its way is dropped too.
        let back = try await Self.frame(rig, driver: driver, inputs: inputs, eyes: eyes, drawable: drawable)
        #expect(back.report.path == .direct)
        try await Self.waitForEntry(driver)
        // Stopped.
        driver.reset()
        #expect(driver.upscaler.readyEntries.isEmpty && driver.upscaler.building == nil)
        // And usable again afterwards (the immersive space reopened).
        let restarted = try await Self.frame(rig, driver: driver, inputs: inputs, eyes: eyes, drawable: drawable)
        #expect(restarted.report.path == .direct && restarted.frame == nil)
        try await Self.waitForEntry(driver)
        let relanded = try await Self.frame(rig, driver: driver, inputs: inputs, eyes: eyes, drawable: drawable)
        #expect(relanded.encoded == .landed)
    }
}
#endif
