#if os(macOS)
import Foundation
import Metal
import MetalFX
import simd
import Synchronization
import Testing
@testable import Threshold

/// The visionOS foveated upscale end to end on the Mac GPU, through the
/// production plan, scene-pass encode, scaler entries and landing.
///
/// The reference in every case is the direct path: the real stereo shaders
/// drawing through an attached rasterization rate map into textures LARGER
/// than the map's physical size, with two different layers, so that a size
/// taken from the texture, or one eye's layer used for the other, cannot pass.
///
/// What a Mac cannot show is listed in the design: the compositor's own map,
/// real sizes and memory, MetalFX on the headset.
@Suite("Foveated upscale, GPU path", .serialized)
struct FoveatedUpscaleTests {
    typealias Size = FoveatedUpscale.Size
    typealias Entry = StereoSpatialUpscaler.Entry

    /// T: larger than every physical size used, and not a bucket size.
    static let textureSize = Size(width: 960, height: 896)
    static let head = SIMD3<Float>(0.2, 0.3, 7)
    /// The head is turned and tilted so that the Mandelbox's straight edges
    /// cross the pixel grid at an angle. Seen square on they run along pixel
    /// columns, and stay so through a rate map (its layers are separable):
    /// a whole edge then has ONE sampling phase, and where a point-sampled
    /// image puts it is rounded to the sample spacing, which reads as a
    /// shift that is not there. A slanted edge averages over every phase.
    static let yaw: Float = 0.12
    static let roll: Float = 0.35
    static let formats: [MTLPixelFormat] = [.rgba16Float, .bgra8Unorm_srgb]
    static let scales: [Float] = [0.75, 0.67, 0.5]
    /// Registration limit, physical pixels per eye per axis.
    static let registrationLimit = 0.15
    /// Per tile of a 3 × 3 grid, where a warp shows that the whole-image
    /// figure averages away. Looser: a ninth of the pixels each (0.24 px is
    /// the worst measured on a correct frame, 2.5 px the least on a frame
    /// mapped by texture size).
    static let tileRegistrationLimit = 0.4

    /// Two non-uniform layers, roughly mirrored (the fovea sits towards the
    /// nose in each eye) but with different physical sizes. `quality` scales
    /// every rate, as Render Quality does to the system map: the physical
    /// size shrinks inside the same texture.
    static func layers(quality: Float) -> [(horizontal: [Float], vertical: [Float])] {
        func scaled(_ rates: [Float]) -> [Float] { rates.map { min(1, $0 * quality) } }
        return [
            (scaled([0.30, 0.40, 0.60, 0.90, 1.00, 1.00, 0.70, 0.45]), scaled([0.35, 0.60, 1.00, 1.00, 0.80, 0.50, 0.30, 0.30])),
            (scaled([0.45, 0.70, 1.00, 1.00, 0.90, 0.60, 0.40, 0.50]), scaled([0.40, 0.60, 1.00, 1.00, 0.80, 0.55, 0.35, 0.30])),
        ]
    }

    static let fullQuality: Float = 1
    static let reducedQuality: Float = 0.72

    // MARK: - Rig

    struct Drawable {
        var color: MTLTexture
        var depth: MTLTexture
    }

    /// One eye's images, cropped to its physical region.
    struct EyeImage {
        var color: StereoSceneImage
        var depth: [Float]
    }

    final class Rig {
        let scene: StereoSceneFixture
        let sceneDepth: MTLDepthStencilState
        let landingPipeline: MTLRenderPipelineState
        let landingDepth: MTLDepthStencilState
        let ring: FoveatedUpscale.ParameterRing
        private var entries: [FoveatedUpscale.EntryKey: Entry] = [:]

        var device: MTLDevice { scene.device }
        var format: MTLPixelFormat { scene.colorFormat }

        init?(format: MTLPixelFormat, configure: ((RenderSettings) -> Void)? = nil) async throws {
            guard let scene = try await StereoSceneFixture.make(colorFormat: format, configure: configure) else { return nil }
            self.scene = scene
            // The scene pass's own state: `.less` against a clear of 1.
            sceneDepth = try scene.depthState(.less)
            landingPipeline = try FoveatedUpscaleLanding.buildPipeline(device: scene.device, colorFormat: format)
            landingDepth = try #require(FoveatedUpscaleLanding.makeDepthState(device: scene.device))
            ring = FoveatedUpscale.ParameterRing(device: scene.device, slotCount: 2)
        }

        func map(quality: Float) throws -> MTLRasterizationRateMap {
            let map = try scene.rateMap(layers: FoveatedUpscaleTests.layers(quality: quality))
            for layer in 0..<2 {
                let physical = Size(map.physicalSize(layer: layer))
                try #require(physical.fits(in: FoveatedUpscaleTests.textureSize))
                try #require(physical != FoveatedUpscaleTests.textureSize)
            }
            try #require(map.physicalSize(layer: 0).width != map.physicalSize(layer: 1).width)
            return map
        }

        func drawable(colorSize: Size = FoveatedUpscaleTests.textureSize) throws -> Drawable {
            Drawable(color: try scene.arrayTexture(format, width: colorSize.width, height: colorSize.height),
                     depth: try scene.arrayTexture(.depth32Float, width: FoveatedUpscaleTests.textureSize.width,
                                                   height: FoveatedUpscaleTests.textureSize.height))
        }

        /// What the renderer builds from its drawable: per eye the viewport,
        /// the slice and the map layer that describes it.
        func inputs(map: MTLRasterizationRateMap, scale: Float,
                    viewports: [MTLViewport]? = nil) throws -> FoveatedUpscale.Inputs {
            let eyes = try (0..<2).map { eye in
                let selection = try #require(FoveatedUpscale.rateMapSelection(rateMaps: [map], viewCount: 2, eye: eye))
                return FoveatedUpscale.Eye(viewport: viewports?[eye] ?? scene.screenViewport, sliceIndex: eye,
                                           rateMap: selection.map, layer: selection.layer)
            }
            return FoveatedUpscale.Inputs(textureSize: FoveatedUpscaleTests.textureSize, eyes: eyes, scale: scale,
                                          layered: true, colorFormat: format, depthFormat: .depth32Float)
        }

        func entry(_ key: FoveatedUpscale.EntryKey) throws -> Entry {
            if let entry = entries[key] { return entry }
            let entry = try StereoSpatialUpscaler.makeEntry(device: device, key: key)
            entries[key] = entry
            return entry
        }

        /// Plans a frame the way the renderer does: the first plan asks for an
        /// entry, the entry is built, the second plan renders through it.
        /// `outputSize` replaces the bucket the planner would choose;
        /// `spatial: false` presents the entry as one without scalers.
        func plan(_ inputs: FoveatedUpscale.Inputs, outputSize: Size? = nil,
                  spatial: Bool = true) throws -> (plan: FoveatedUpscale.FramePlan, entry: Entry) {
            var state = FoveatedUpscale.PlannerState()
            let first = FoveatedUpscale.planFrame(inputs: inputs, ready: [], building: nil, state: &state)
            try #require(first.ineligibility == nil)
            #expect(first.path == .direct)
            var key = try #require(first.buildRequest)
            if let outputSize {
                key = FoveatedUpscale.entryKey(outputSize: outputSize, scale: inputs.scale, colorFormat: format,
                                               depthFormat: .depth32Float, viewCount: 2)
            }
            let entry = try entry(key)
            if !entry.hasScalers {
                #if arch(arm64)
                Issue.record("No spatial scalers for \(key.contentSize) -> \(key.outputSize) on an Apple-silicon Mac")
                #endif
            }
            let ready = FoveatedUpscale.ReadyEntry(key: key, hasScalers: entry.hasScalers && spatial)
            let plan = FoveatedUpscale.planFrame(inputs: inputs, ready: [ready], building: nil, state: &state)
            try #require(plan.entry == key)
            return (plan, entry)
        }

        func eyes(passthrough: Bool = false) -> UniformsArray {
            scene.eyes(head: FoveatedUpscaleTests.head, yaw: FoveatedUpscaleTests.yaw, roll: FoveatedUpscaleTests.roll,
                       passthrough: passthrough)
        }

        func clear(passthrough: Bool) -> MTLClearColor {
            MTLClearColor(red: 0, green: 0, blue: 0, alpha: passthrough ? 0 : 1)
        }

        func fill(_ drawable: Drawable, color: MTLClearColor, depth: Double) async throws {
            try await scene.run { command in
                let pass = MTLRenderPassDescriptor()
                pass.colorAttachments[0].texture = drawable.color
                pass.colorAttachments[0].loadAction = .clear
                pass.colorAttachments[0].storeAction = .store
                pass.colorAttachments[0].clearColor = color
                pass.renderTargetArrayLength = 2
                try #require(command.makeRenderCommandEncoder(descriptor: pass)).endEncoding()
                let depthPass = MTLRenderPassDescriptor()
                depthPass.depthAttachment.texture = drawable.depth
                depthPass.depthAttachment.loadAction = .clear
                depthPass.depthAttachment.storeAction = .store
                depthPass.depthAttachment.clearDepth = depth
                depthPass.renderTargetArrayLength = 2
                try #require(command.makeRenderCommandEncoder(descriptor: depthPass)).endEncoding()
            }
        }

        /// The direct path: the proxy drawn through the attached rate map
        /// into the drawable, as `configureDirectRenderTargets` sets it up.
        func renderReference(map: MTLRasterizationRateMap, eyes: UniformsArray, viewports: [MTLViewport]? = nil,
                             into drawable: Drawable, clearColor: MTLClearColor) async throws {
            let uniforms = try scene.uniformsBuffer(eyes)
            let guide = MarchGuide(device: device, eyeCount: 2)
            try await scene.run { command in
                let params = guide.beginStereoFrame(eyes: eyes, eyeCount: 2, viewportWidth: scene.screenSize,
                                                    viewportHeight: scene.screenSize)
                guide.encodeClear(commandBuffer: command)
                let pass = MTLRenderPassDescriptor()
                pass.colorAttachments[0].texture = drawable.color
                pass.colorAttachments[0].loadAction = .clear
                pass.colorAttachments[0].storeAction = .store
                pass.colorAttachments[0].clearColor = clearColor
                pass.depthAttachment.texture = drawable.depth
                pass.depthAttachment.loadAction = .clear
                pass.depthAttachment.storeAction = .store
                pass.depthAttachment.clearDepth = 1
                pass.rasterizationRateMap = map
                pass.renderTargetArrayLength = 2
                let encoder = try #require(command.makeRenderCommandEncoder(descriptor: pass))
                scene.bindScene(to: encoder, uniforms: uniforms, guide: guide, guideParams: params)
                FoveatedUpscale.bindDisabled(to: encoder)
                encoder.setDepthStencilState(sceneDepth)
                encoder.setCullMode(.none)
                encoder.setViewports(viewports ?? [scene.screenViewport, scene.screenViewport])
                var mappings = (0..<2).map {
                    MTLVertexAmplificationViewMapping(viewportArrayIndexOffset: UInt32($0),
                                                      renderTargetArrayIndexOffset: UInt32($0))
                }
                encoder.setVertexAmplificationCount(2, viewMappings: &mappings)
                encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: StereoSceneFixture.wallVertexCount)
                encoder.endEncoding()
                guide.encodeReduce(commandBuffer: command)
            }
        }

        /// One landing of a frame. The plan decides how colour is landed
        /// (spatial or bilinear); it must be a plan for the frame's entry and
        /// physical sizes, like the one the scene pass was drawn with.
        struct Landing {
            var plan: FoveatedUpscale.FramePlan
            var drawable: Drawable
            var clearColor: MTLClearColor
        }

        /// One upscale frame in one command buffer, in production order: the
        /// low-resolution scene pass, the scalers when a landing's plan is
        /// spatial, then each landing for both eyes. `mutate` may rewrite the
        /// frame's tables before the pass, and `coarsenGuide: false` gives the
        /// march guide the direct path's grid whatever the fragment spacing
        /// (negative controls only).
        @discardableResult
        func renderUpscaled(plan: FoveatedUpscale.FramePlan, entry: Entry, inputs: FoveatedUpscale.Inputs,
                            eyes: UniformsArray, sceneClear: MTLClearColor, landings: [Landing] = [],
                            guide: MarchGuide? = nil, coarsenGuide: Bool = true,
                            mutate: ((FoveatedUpscale.FrameBindings) -> Void)? = nil) async throws
            -> FoveatedUpscale.FrameBindings {
            let matrices = [(projection: eyes.uniforms.0.projectionMatrix, modelView: eyes.uniforms.0.modelViewMatrix),
                            (projection: eyes.uniforms.1.projectionMatrix, modelView: eyes.uniforms.1.modelViewMatrix)]
            let bindings = try #require(ring.write(slot: 0, plan: plan, inputs: inputs, matrices: matrices))
            mutate?(bindings)
            let uniforms = try scene.uniformsBuffer(eyes)
            // A fresh guide has nothing to read: every ray starts cold.
            let guide = guide ?? MarchGuide(device: device, eyeCount: 2)
            memset(scene.counters.contents(), 0, scene.counters.length)
            var guideReadable = false
            let coarsened = bindings.marchGuideSize(width: scene.screenSize, height: scene.screenSize)
            let grid = coarsenGuide ? coarsened : (divisor: 1, width: scene.screenSize, height: scene.screenSize)
            try await scene.run { command in
                let params = guide.beginStereoFrame(eyes: eyes, eyeCount: 2, viewportWidth: grid.width,
                                                    viewportHeight: grid.height)
                guideReadable = params.eyes.0.guide.readEnabled != 0 && params.eyes.1.guide.readEnabled != 0
                guide.encodeClear(commandBuffer: command)
                try #require(FoveatedUpscale.encodeScenePass(
                    commandBuffer: command, plan: plan, targets: entry.sceneTargets, bindings: bindings,
                    clearColor: sceneClear, clearDepth: 1, depthState: sceneDepth) { encoder in
                        scene.bindScene(to: encoder, uniforms: uniforms, guide: guide, guideParams: params)
                    })
                guide.encodeReduce(commandBuffer: command)
                if landings.contains(where: { $0.plan.path == .spatial }) {
                    try #require(StereoSpatialUpscaler.encode(commandBuffer: command, entry: entry))
                }
                for landing in landings {
                    for eye in 0..<2 {
                        let destination = FoveatedUpscaleLanding.Destination(
                            color: landing.drawable.color, colorSlice: inputs.eyes[eye].sliceIndex,
                            depth: landing.drawable.depth, depthSlice: inputs.eyes[eye].sliceIndex)
                        try #require(FoveatedUpscaleLanding.encode(
                            commandBuffer: command, pipeline: landingPipeline, depthState: landingDepth,
                            plan: landing.plan, entry: entry, eye: eye, destination: destination,
                            clearColor: landing.clearColor))
                    }
                }
            }
            let counts = scene.counters.contents().bindMemory(to: UInt32.self, capacity: 2)
            lastMarch = March(guideReadable: guideReadable,
                              stepsPerHit: counts[1] > 0 ? Double(counts[0]) / Double(counts[1]) : 0,
                              guideDivisor: coarsened.divisor)
            return bindings
        }

        struct March {
            /// The CPU side let the frame's rays read the guide. A frame whose
            /// fragments overflowed is only found out by the shader, on the
            /// next frame, which then marches cold whatever this says.
            var guideReadable = false
            /// March steps per ray that hit.
            var stepsPerHit = 0.0
            /// What the frame's fragment spacing asks the guide's grid to be divided by.
            var guideDivisor = 1
        }

        /// Of the last upscale frame.
        private(set) var lastMarch = March()

        /// Each eye's physical region of a drawable.
        func read(_ drawable: Drawable, inputs: FoveatedUpscale.Inputs) async throws -> [EyeImage] {
            var images: [EyeImage] = []
            for eye in inputs.eyes {
                let size = eye.physicalSize
                images.append(EyeImage(
                    color: try await scene.readColor(drawable.color, slice: eye.sliceIndex, width: size.width,
                                                     height: size.height),
                    depth: try await scene.readDepth(drawable.depth, slice: eye.sliceIndex, width: size.width,
                                                     height: size.height)))
            }
            return images
        }

        /// A region of one of an entry's own textures (the low-resolution
        /// image or the scalers' output) in linear light: what the landing
        /// shader has after its read and decode. Alpha as stored.
        func readEntryColor(_ texture: MTLTexture, slice: Int, size: Size) async throws -> StereoSceneImage {
            var image = try await scene.readColor(texture, slice: slice, width: size.width,
                                                  height: size.height).linearPixels
            let encoding = FoveatedUpscale.colorEncoding(for: texture.pixelFormat)
            image.pixels = image.pixels.map {
                SIMD4(FoveatedUpscale.decoded($0.x, encoding), FoveatedUpscale.decoded($0.y, encoding),
                      FoveatedUpscale.decoded($0.z, encoding), $0.w)
            }
            return image
        }

        /// View distance for a depth the scene wrote; 0 for a miss.
        func distance(_ depth: Float) -> Float {
            depth < 1e-5 ? 0 : scene.projection.columns.3.z / (depth + scene.projection.columns.2.z)
        }
    }

    static func rig(_ format: MTLPixelFormat) async throws -> Rig? {
        try await Rig(format: format)
    }

    // MARK: - Image measures

    /// Three box blurs of radius 2 per axis, edges clamped: within a few
    /// percent of a Gaussian of sigma 2.45, at a cost that does not depend on
    /// the radius (the suite blurs a few hundred megapixels).
    static func blurred(_ image: [Float], width: Int, height: Int) -> [Float] {
        let radius = 2
        let scale = 1 / Float(2 * radius + 1)
        var current = image
        var next = [Float](repeating: 0, count: image.count)
        func pass(count: Int, lines: Int, stride: Int, lineStride: Int) {
            current.withUnsafeBufferPointer { source in
                next.withUnsafeMutableBufferPointer { destination in
                    for line in 0..<lines {
                        let base = line * lineStride
                        var sum: Float = 0
                        for tap in -radius...radius { sum += source[base + min(max(tap, 0), count - 1) * stride] }
                        for index in 0..<count {
                            destination[base + index * stride] = sum * scale
                            sum += source[base + min(index + radius + 1, count - 1) * stride]
                                - source[base + max(index - radius, 0) * stride]
                        }
                    }
                }
            }
            swap(&current, &next)
        }
        for _ in 0..<3 {
            pass(count: width, lines: height, stride: 1, lineStride: width)
            pass(count: height, lines: width, stride: width, lineStride: 1)
        }
        return current
    }

    /// Sub-pixel translation of a test image relative to a reference, in
    /// pixels: positive x means the test image's content sits further right.
    ///
    /// Least-squares optical flow over every pixel of a rectangle (both
    /// gradients), after a blur that removes the aliasing a point-sampled
    /// fractal is full of. Iterated: each round resamples the test image by
    /// the estimate so far, which keeps it exact for shifts of a pixel or so.
    struct Registration {
        private let reference: [Float]
        private let test: [Float]
        let width: Int
        let height: Int
        static let margin = 12

        init(reference: [Float], test: [Float], width: Int, height: Int) {
            self.reference = FoveatedUpscaleTests.blurred(reference, width: width, height: height)
            self.test = FoveatedUpscaleTests.blurred(test, width: width, height: height)
            self.width = width
            self.height = height
        }

        init(reference: StereoSceneImage, test: StereoSceneImage) {
            self.init(reference: reference.luma, test: test.luma, width: reference.width, height: reference.height)
        }

        /// The shift over the whole image, or over the part of it inside `x` and `y`.
        ///
        /// NaN on both axes when the rectangle cannot say: no gradient in one
        /// direction (a flat image has a shift of anything, not of zero), or
        /// sums that are not finite. Every limit is checked with `<=`, which
        /// a NaN fails.
        func shift(x: Range<Int>? = nil, y: Range<Int>? = nil) -> SIMD2<Double> {
            let columns = max(x?.lowerBound ?? 0, Self.margin)..<min(x?.upperBound ?? width, width - Self.margin)
            let rows = max(y?.lowerBound ?? 0, Self.margin)..<min(y?.upperBound ?? height, height - Self.margin)
            let width = width, height = height
            var estimate = SIMD2<Double>(0, 0)
            func sample(_ image: UnsafeBufferPointer<Float>, _ x: Double, _ y: Double) -> Double {
                let fx = min(max(x, 0), Double(width - 1)), fy = min(max(y, 0), Double(height - 1))
                let x0 = min(Int(fx), width - 2), y0 = min(Int(fy), height - 2)
                let tx = fx - Double(x0), ty = fy - Double(y0)
                let top = Double(image[y0 * width + x0]) * (1 - tx) + Double(image[y0 * width + x0 + 1]) * tx
                let bottom = Double(image[(y0 + 1) * width + x0]) * (1 - tx)
                    + Double(image[(y0 + 1) * width + x0 + 1]) * tx
                return top * (1 - ty) + bottom * ty
            }
            reference.withUnsafeBufferPointer { a in
                test.withUnsafeBufferPointer { b in
                    for _ in 0..<3 {
                        var gxx = 0.0, gxy = 0.0, gyy = 0.0, bx = 0.0, by = 0.0
                        for y in rows {
                            for x in columns {
                                // The test image pulled back by the estimate.
                                let moved = sample(b, Double(x) + estimate.x, Double(y) + estimate.y)
                                let gradientX = Double(a[y * width + x + 1] - a[y * width + x - 1]) * 0.5
                                let gradientY = Double(a[(y + 1) * width + x] - a[(y - 1) * width + x]) * 0.5
                                let difference = moved - Double(a[y * width + x])
                                gxx += gradientX * gradientX
                                gxy += gradientX * gradientY
                                gyy += gradientY * gradientY
                                bx += gradientX * difference
                                by += gradientY * difference
                            }
                        }
                        let determinant = gxx * gyy - gxy * gxy
                        guard determinant > 0, determinant.isFinite else {
                            estimate = SIMD2(.nan, .nan)
                            return
                        }
                        // moved(x) = a(x - residual): difference ≈ -residual · gradient.
                        estimate.x -= (gyy * bx - gxy * by) / determinant
                        estimate.y -= (gxx * by - gxy * bx) / determinant
                        guard estimate.x.isFinite, estimate.y.isFinite else {
                            estimate = SIMD2(.nan, .nan)
                            return
                        }
                    }
                }
            }
            return estimate
        }

        /// The largest shift, per axis, over a 3 × 3 grid of tiles. A warp
        /// (the wrong layer's map, a region stretched over the wrong size)
        /// moves the tiles apart even where it averages to nothing overall.
        /// NaN when any tile has no answer: a maximum would drop it.
        func worstTile() -> SIMD2<Double> {
            var worst = SIMD2<Double>(0, 0)
            for row in 0..<3 {
                for column in 0..<3 {
                    let tile = shift(x: (column * width / 3)..<((column + 1) * width / 3),
                                     y: (row * height / 3)..<((row + 1) * height / 3))
                    guard !tile.x.isNaN, !tile.y.isNaN else { return SIMD2(.nan, .nan) }
                    worst = simd_max(worst, simd_abs(tile))
                }
            }
            return worst
        }
    }

    static func shift(reference: [Float], test: [Float], width: Int, height: Int) -> SIMD2<Double> {
        Registration(reference: reference, test: test, width: width, height: height).shift()
    }

    /// PSNR of the RGB channels over a rectangle, peak 1. Infinite only for
    /// identical pixels; NaN (which no floor or comparison accepts) when
    /// nothing was compared or the difference is not finite.
    static func psnr(_ a: StereoSceneImage, _ b: StereoSceneImage, x: Range<Int>? = nil, y: Range<Int>? = nil) -> Double {
        var sum = 0.0
        var count = 0
        for row in y ?? 0..<a.height {
            for column in x ?? 0..<a.width {
                let difference = a[column, row] - b[column, row]
                sum += Double(difference.x * difference.x + difference.y * difference.y + difference.z * difference.z)
                count += 3
            }
        }
        guard count > 0, sum.isFinite else { return .nan }
        return sum == 0 ? .infinity : -10 * log10(sum / Double(count))
    }

    /// `image` sampled bilinearly at pixel-centre coordinates (x + 0.5 is the
    /// centre of pixel x).
    static func resampled(_ image: [Float], width: Int, height: Int, toWidth: Int, toHeight: Int,
                          position: (Int, Int) -> SIMD2<Double>) -> [Float] {
        var result = [Float](repeating: 0, count: toWidth * toHeight)
        for y in 0..<toHeight {
            for x in 0..<toWidth {
                let p = position(x, y)
                let fx = min(max(p.x - 0.5, 0), Double(width - 1)), fy = min(max(p.y - 0.5, 0), Double(height - 1))
                let x0 = min(Int(fx), max(0, width - 2)), y0 = min(Int(fy), max(0, height - 2))
                let x1 = min(x0 + 1, width - 1), y1 = min(y0 + 1, height - 1)
                let tx = Float(fx - Double(x0)), ty = Float(fy - Double(y0))
                let top = image[y0 * width + x0] * (1 - tx) + image[y0 * width + x1] * tx
                let bottom = image[y1 * width + x0] * (1 - tx) + image[y1 * width + x1] * tx
                result[y * toWidth + x] = top * (1 - ty) + bottom * ty
            }
        }
        return result
    }

    static func srgbEncoded(_ linear: Float) -> Float {
        linear <= 0.0031308 ? linear * 12.92 : 1.055 * pow(linear, 1 / 2.4) - 0.055
    }

    static func format(_ value: Double) -> String { String(format: "%.3f", value) }
    static func name(_ format: MTLPixelFormat) -> String { format == .rgba16Float ? "rgba16Float" : "bgra8Unorm_srgb" }

    /// Registration of a landed eye against its reference, physical pixels.
    static func registration(_ landed: EyeImage, _ reference: EyeImage) -> SIMD2<Double> {
        Registration(reference: reference.color, test: landed.color).shift()
    }

    static func expectRegistered(_ shift: SIMD2<Double>, _ label: String) {
        #expect(abs(shift.x) <= registrationLimit && abs(shift.y) <= registrationLimit,
                "\(label): shift \(format(shift.x)), \(format(shift.y)) px")
    }

    /// `worstTile` figures within the tile limit; false for NaN.
    static func tilesRegistered(_ worst: SIMD2<Double>) -> Bool {
        worst.x <= tileRegistrationLimit && worst.y <= tileRegistrationLimit
    }

    // MARK: - Layout and estimator

    @Test("Foveation View is reddest where the map is densest, drawn direct or upscaled")
    func foveationView() async throws {
        guard let rig = try await Self.rig(.bgra8Unorm_srgb) else { return }
        let map = try rig.map(quality: 1)
        var eyes = rig.eyes()
        eyes.uniforms.0.marchHeatmapEnabled = 2
        eyes.uniforms.1.marchHeatmapEnabled = 2
        let clear = rig.clear(passthrough: false)
        let inputs = try rig.inputs(map: map, scale: 0.5)
        let direct = try rig.drawable(), upscaled = try rig.drawable()
        try await rig.renderReference(map: map, eyes: eyes, into: direct, clearColor: clear)
        let (plan, entry) = try rig.plan(inputs)
        try await rig.renderUpscaled(plan: plan, entry: entry, inputs: inputs, eyes: eyes, sceneClear: clear,
                                     landings: [.init(plan: plan, drawable: upscaled, clearColor: clear)])
        for drawable in [direct, upscaled] {
            let image = try await rig.read(drawable, inputs: inputs)[0].color
            // Share of red in the light around a point of the screen.
            func red(_ x: Float, _ y: Float) -> Float {
                let size = Float(rig.scene.screenSize)
                let p = map.physicalCoordinates(screenCoordinates: MTLCoordinate2D(x: x * size, y: y * size), layer: 0)
                var sum = SIMD4<Float>.zero
                for dy in -8...8 { for dx in -8...8 { sum += image[Int(p.x) + dx, Int(p.y) + dy] } }
                return (sum.x - sum.z) / (sum.x + sum.y + sum.z)
            }
            // Eye 0's map is densest near (0.65, 0.35) of the screen.
            #expect(red(0.65, 0.35) > red(0.08, 0.35) + 0.1)
            #expect(red(0.65, 0.35) > red(0.65, 0.92) + 0.1)
        }
    }

    @Test("The Swift parameter blocks have the layout the shaders assert")
    func parameterLayout() {
        #expect(MemoryLayout<FoveatedUpscaleParams>.stride == 224)
        #expect(MemoryLayout<FoveatedUpscaleEyeParams>.stride == 112)
        #expect(MemoryLayout<FoveatedUpscaleLandingParams>.stride == 48)
        var eye = FoveatedUpscale.EyeParams.disabled
        eye.enabled = 1
        eye.lutOffset = SIMD2(7, 11)
        eye.factor = SIMD2(1.5, 2)
        let block = FoveatedUpscale.shaderParams([.disabled, eye])
        #expect(block.eyes.0.enabled == 0)
        #expect(block.eyes.1.enabled == 1)
        #expect(block.eyes.1.lutOffset == SIMD2(7, 11))
        #expect(block.eyes.1.factor == SIMD2(1.5, 2))
        #expect(block.eyes.1.colorEncoding == 0)
        eye.colorEncoding = FoveatedUpscale.ColorEncoding.squareRoot.rawValue
        #expect(FoveatedUpscale.shaderParams([eye]).eyes.0.colorEncoding == UInt32(kFoveatedUpscaleEncodingSquareRoot))
        #expect(FoveatedUpscale.ColorEncoding.none.rawValue == UInt32(kFoveatedUpscaleEncodingNone))
        #expect(FoveatedUpscale.shaderParams([]).eyes.1.enabled == 0)
    }

    @Test("Frame buffers: one per slot, holding the plan's parameters and the map's tables, regrown when they no longer fit")
    func parameterRing() async throws {
        guard let rig = try await Self.rig(.rgba16Float) else { return }
        let map = try rig.map(quality: Self.reducedQuality)
        let inputs = try rig.inputs(map: map, scale: 0.67)
        let (plan, entry) = try rig.plan(inputs)
        let eyes = rig.eyes()
        let matrices = [(projection: eyes.uniforms.0.projectionMatrix, modelView: eyes.uniforms.0.modelViewMatrix),
                        (projection: eyes.uniforms.1.projectionMatrix, modelView: eyes.uniforms.1.modelViewMatrix)]
        let ring = FoveatedUpscale.ParameterRing(device: rig.device, slotCount: 2)
        let first = try #require(ring.write(slot: 0, plan: plan, inputs: inputs, matrices: matrices))
        let second = try #require(ring.write(slot: 1, plan: plan, inputs: inputs, matrices: matrices))
        let again = try #require(ring.write(slot: 0, plan: plan, inputs: inputs, matrices: matrices))
        #expect(first.buffer !== second.buffer, "Frames in flight must not share a buffer")
        #expect(first.buffer === again.buffer)
        #expect(ring.write(slot: 2, plan: plan, inputs: inputs, matrices: matrices) == nil)

        // The block the shaders read is the plan's parameters, eye by eye…
        let block = first.buffer.contents().load(as: FoveatedUpscaleParams.self)
        for (eye, stored) in [block.eyes.0, block.eyes.1].enumerated() {
            let expected = try #require(FoveatedUpscale.eyeParams(
                plan: plan, inputs: inputs, eye: eye, lut: first.layouts[eye], projection: matrices[eye].projection,
                modelView: matrices[eye].modelView))
            #expect(first.eyes[eye] == expected)
            #expect(stored.enabled == 1 && stored.factor == expected.factor && stored.physicalSize == expected.physicalSize)
            #expect(stored.viewportOrigin == expected.viewportOrigin && stored.viewportSize == expected.viewportSize)
            #expect(stored.lutOffset == expected.lutOffset && stored.lutCount == expected.lutCount
                    && stored.lutStep == expected.lutStep)
            #expect(stored.basis == expected.basis)
            // …and each eye's tables are its own layer's, one after the other.
            let own = try #require(FoveatedUpscale.makeLUT(map: map, layer: eye, physicalSize: inputs.eyes[eye].physicalSize))
            let start = Int(first.layouts[eye].offset.x)
            #expect(Array(first.tables[start..<(start + own.floats.count)]) == own.floats)
        }
        #expect(first.layouts[1].offset.x == UInt32(first.layouts[0].floatCount))

        // A direct plan has nothing to bind, and nothing is encoded for it or for another entry's textures.
        var state = FoveatedUpscale.PlannerState()
        let direct = FoveatedUpscale.planFrame(inputs: inputs, ready: [], building: nil, state: &state)
        #expect(ring.write(slot: 0, plan: direct, inputs: inputs, matrices: matrices) == nil)
        let otherKey = FoveatedUpscale.entryKey(outputSize: Size(width: 640, height: 512), scale: 0.5, colorFormat: rig.format,
                                                depthFormat: .depth32Float, viewCount: 2)
        let other = try rig.entry(otherKey)
        try await rig.scene.run { command in
            for (plan, targets) in [(direct, entry.sceneTargets), (plan, other.sceneTargets)] {
                #expect(!FoveatedUpscale.encodeScenePass(
                    commandBuffer: command, plan: plan, targets: targets, bindings: first,
                    clearColor: rig.clear(passthrough: false), clearDepth: 1, depthState: rig.sceneDepth) { _ in
                        Issue.record("A refused pass must not reach the scene bindings")
                    })
            }
        }

        // A map with far more knots than the slot holds: the slot gets a larger buffer.
        let side = 8192
        let large = try #require(rig.device.makeRasterizationRateMap(descriptor: MTLRasterizationRateMapDescriptor(
            screenSize: MTLSize(width: side, height: side, depth: 0),
            layers: [MTLRasterizationRateLayerDescriptor(horizontal: [1, 1], vertical: [1, 1]),
                     MTLRasterizationRateLayerDescriptor(horizontal: [1, 1], vertical: [1, 1])])))
        let viewport = MTLViewport(originX: 0, originY: 0, width: Double(side), height: Double(side), znear: 0, zfar: 1)
        let largeInputs = FoveatedUpscale.Inputs(
            textureSize: Size(width: side, height: side),
            eyes: (0..<2).map { FoveatedUpscale.Eye(viewport: viewport, sliceIndex: $0, rateMap: large, layer: $0) },
            scale: 0.5, layered: true, colorFormat: rig.format, depthFormat: .depth32Float)
        let largeKey = FoveatedUpscale.entryKey(outputSize: largeInputs.maximumPhysicalSize, scale: 0.5,
                                                colorFormat: rig.format, depthFormat: .depth32Float, viewCount: 2)
        state = FoveatedUpscale.PlannerState()
        let largePlan = FoveatedUpscale.planFrame(inputs: largeInputs, ready: [.init(key: largeKey, hasScalers: false)],
                                                  building: nil, state: &state)
        try #require(largePlan.entry == largeKey)
        let grown = try #require(ring.write(slot: 0, plan: largePlan, inputs: largeInputs, matrices: matrices))
        let needed = grown.tableOffset + grown.layouts.reduce(0) { $0 + $1.floatCount } * MemoryLayout<Float>.stride
        #expect(needed > first.buffer.length, "The large map should not fit the first buffer")
        #expect(grown.buffer !== first.buffer && grown.buffer.length >= needed)
        #expect(grown.tables[Int(grown.layouts[1].offset.y) + Int(grown.layouts[1].count.y) - 1] > Float(side) - 9)
    }

    @Test("The shift estimator recovers known sub-pixel translations and reads zero for none")
    func shiftEstimator() {
        let width = 220, height = 180
        func scene(_ dx: Double, _ dy: Double) -> [Float] {
            var image = [Float](repeating: 0, count: width * height)
            for y in 0..<height {
                for x in 0..<width {
                    let u = Double(x) - dx, v = Double(y) - dy
                    // Edges two pixels wide: the estimator is checked on an image
                    // that sampling can represent, apart from what aliasing adds.
                    func edge(_ distance: Double) -> Double { min(max(distance / 2 + 0.5, 0), 1) }
                    let edges = 0.5 * edge(u * 0.8 + v * 0.6 - 150) + 0.4 * edge(47.3 - hypot(u - 90, v - 80))
                    image[y * width + x] = Float(edges + 0.1 * sin(u * 0.21) * cos(v * 0.17))
                }
            }
            return image
        }
        let reference = scene(0, 0)
        for (dx, dy) in [(0.0, 0.0), (0.3, -0.2), (-0.12, 0.08), (0.75, 0.5)] {
            let measured = Self.shift(reference: reference, test: scene(dx, dy), width: width, height: height)
            print("Foveated upscale estimator: true (\(dx), \(dy)) measured (\(Self.format(measured.x)), \(Self.format(measured.y)))")
            #expect(abs(measured.x - dx) < 0.03 && abs(measured.y - dy) < 0.03,
                    "(\(dx), \(dy)) measured as (\(Self.format(measured.x)), \(Self.format(measured.y)))")
        }
    }

    @Test("The measures refuse input they cannot judge: a flat or non-finite image is not a perfect match")
    func degenerateMeasures() {
        let width = 96, height = 80
        var ramp = [Float](repeating: 0, count: width * height)
        for y in 0..<height {
            for x in 0..<width { ramp[y * width + x] = 0.1 * sin(Float(x) * 0.3) * cos(Float(y) * 0.23) }
        }
        let flat = [Float](repeating: 0.25, count: width * height)
        var poisoned = ramp
        poisoned[30 * width + 40] = .nan

        // No gradient: the shift is undetermined, not zero.
        let noGradient = Self.shift(reference: flat, test: flat, width: width, height: height)
        #expect(noGradient.x.isNaN && noGradient.y.isNaN)
        // One NaN texel spreads through the blur's running sums.
        for (reference, test) in [(poisoned, ramp), (ramp, poisoned)] {
            let registration = Registration(reference: reference, test: test, width: width, height: height)
            let whole = registration.shift(), tiles = registration.worstTile()
            #expect(whole.x.isNaN && whole.y.isNaN)
            #expect(tiles.x.isNaN && tiles.y.isNaN && !Self.tilesRegistered(tiles))
        }
        // A sound pair still measures, also tile by tile.
        let sound = Registration(reference: ramp, test: ramp, width: width, height: height)
        #expect(sound.shift() == SIMD2(0, 0) && Self.tilesRegistered(sound.worstTile()))

        func image(_ values: [Float]) -> StereoSceneImage {
            StereoSceneImage(width: width, height: height, pixels: values.map { SIMD4($0, $0, $0, 1) })
        }
        #expect(Self.psnr(image(ramp), image(ramp)) == .infinity)
        #expect(Self.psnr(image(ramp), image(poisoned)).isNaN)
        #expect(Self.psnr(image(ramp), image(flat), x: 0..<0).isNaN, "Nothing compared is not a match")
        let finite = Self.psnr(image(ramp), image(flat))
        #expect(finite.isFinite && finite > 0)
        // What the floors and comparisons in this suite do with a NaN.
        let nan = Double.nan
        #expect(!(nan >= Self.psnrFloor(.rgba16Float)) && !(nan > nan + 3) && !(abs(nan) <= Self.registrationLimit))
    }

    // MARK: - Decode alignment (no MetalFX)

    /// The low-res image against the reference sampled at the physical points
    /// its texels stand for; shift returned in physical pixels.
    private static func decodeShift(low: StereoSceneImage, reference: StereoSceneImage,
                                    factor: SIMD2<Double>) -> SIMD2<Double> {
        let expected = resampled(reference.luma, width: reference.width, height: reference.height,
                                 toWidth: low.width, toHeight: low.height) { x, y in
            SIMD2((Double(x) + 0.5) * factor.x, (Double(y) + 0.5) * factor.y)
        }
        return shift(reference: expected, test: low.luma, width: low.width, height: low.height) * factor
    }

    private func decode(_ rig: Rig, quality: Float, scale: Float,
                        mutate: ((FoveatedUpscale.FrameBindings, FoveatedUpscale.FramePlan) -> Void)? = nil)
        async throws -> [SIMD2<Double>] {
        let map = try rig.map(quality: quality)
        let inputs = try rig.inputs(map: map, scale: scale)
        let eyes = rig.eyes()
        let reference = try rig.drawable()
        try await rig.renderReference(map: map, eyes: eyes, into: reference, clearColor: rig.clear(passthrough: false))
        let (plan, entry) = try rig.plan(inputs, spatial: false)
        #expect(plan.path == .basic)
        try await rig.renderUpscaled(plan: plan, entry: entry, inputs: inputs, eyes: eyes,
                                     sceneClear: rig.clear(passthrough: false)) { mutate?($0, plan) }
        let referenceImages = try await rig.read(reference, inputs: inputs)
        var shifts: [SIMD2<Double>] = []
        for eye in 0..<2 {
            let content = plan.eyes[eye].contentSize
            let low = try await rig.readEntryColor(entry.lowColor, slice: eye, size: content)
            shifts.append(Self.decodeShift(low: low, reference: referenceImages[eye].color, factor: plan.factor))
        }
        return shifts
    }

    @Test("Low-res decode lands on the reference's physical pixels, at every scale and physical size",
          arguments: scales)
    func decodeAlignment(scale: Float) async throws {
        guard let rig = try await Self.rig(.rgba16Float) else { return }
        for quality in [Self.fullQuality, Self.reducedQuality] {
            let shifts = try await decode(rig, quality: quality, scale: scale)
            for (eye, shift) in shifts.enumerated() {
                print("Foveated upscale decode [scale \(scale), map quality \(quality), eye \(eye)]: "
                    + "shift \(Self.format(shift.x)), \(Self.format(shift.y)) physical px")
                Self.expectRegistered(shift, "decode, scale \(scale), quality \(quality), eye \(eye)")
            }
        }
    }

    /// Rewrites the frame's tables as if each fragment decoded the physical
    /// point half a low-res texel before its own: the half-pixel convention
    /// error the registration limit exists to catch.
    private static func shiftTablesByHalfTexel(_ bindings: FoveatedUpscale.FrameBindings,
                                               _ plan: FoveatedUpscale.FramePlan) {
        let tables = bindings.tables
        let original = Array(tables)
        original.withUnsafeBufferPointer { source in
            for layout in bindings.layouts {
                for axis in 0..<2 {
                    let step = layout.step[axis]
                    for knot in 0..<Int(layout.count[axis]) {
                        let position = max(0, Float(knot) * step - 0.5 * Float(plan.factor[axis]))
                        tables[Int(layout.offset[axis]) + knot] = FoveatedUpscale.lutLerp(
                            source, offset: layout.offset[axis], count: layout.count[axis], step: step,
                            position: position)
                    }
                }
            }
        }
    }

    @Test("Negative control: a half-texel decode error is measured as one", arguments: scales)
    func decodeNegativeControl(scale: Float) async throws {
        guard let rig = try await Self.rig(.rgba16Float) else { return }
        let shifts = try await decode(rig, quality: Self.fullQuality, scale: scale, mutate: Self.shiftTablesByHalfTexel)
        let entryFactor = 1 / Double(scale)
        for (eye, shift) in shifts.enumerated() {
            print("Foveated upscale decode, half-texel error [scale \(scale), eye \(eye)]: "
                + "shift \(Self.format(shift.x)), \(Self.format(shift.y)) physical px, expected about "
                + Self.format(0.5 * entryFactor))
            // The scene moves by +k/2 physical pixels on both axes: far outside the limit.
            #expect(shift.x > 2 * Self.registrationLimit && shift.y > 2 * Self.registrationLimit)
            #expect(abs(shift.x - 0.5 * entryFactor) < 0.2 && abs(shift.y - 0.5 * entryFactor) < 0.2)
        }
    }

    // MARK: - Full chain

    struct ChainResult {
        var inputs: FoveatedUpscale.Inputs
        var plan: FoveatedUpscale.FramePlan
        var entry: Entry
        var reference: [EyeImage]
        var spatial: [EyeImage]
        var basic: [EyeImage]
    }

    /// Reference, then one upscale frame landed twice from the same low-res
    /// image: by the spatial plan, and by the bilinear plan the planner makes
    /// for the same entry when it has no scalers.
    private func chain(_ rig: Rig, quality: Float, scale: Float, passthrough: Bool = false,
                       outputSize: Size? = nil, viewports: [MTLViewport]? = nil,
                       adjust: ((inout Uniforms) -> Void)? = nil) async throws -> ChainResult {
        let map = try rig.map(quality: quality)
        let inputs = try rig.inputs(map: map, scale: scale, viewports: viewports)
        var eyes = rig.eyes(passthrough: passthrough)
        adjust?(&eyes.uniforms.0)
        adjust?(&eyes.uniforms.1)
        let clear = rig.clear(passthrough: passthrough)
        let reference = try rig.drawable(), spatial = try rig.drawable(), basic = try rig.drawable()
        try await rig.renderReference(map: map, eyes: eyes, viewports: viewports, into: reference, clearColor: clear)
        let (plan, entry) = try rig.plan(inputs, outputSize: outputSize)
        try #require(plan.path == .spatial, "The entry should have scalers and cover the physical size")
        let (basicPlan, basicEntry) = try rig.plan(inputs, outputSize: outputSize, spatial: false)
        try #require(basicPlan.path == .basic && basicEntry === entry && basicPlan.eyes == plan.eyes
                     && basicPlan.factor == plan.factor)
        try await rig.renderUpscaled(plan: plan, entry: entry, inputs: inputs, eyes: eyes, sceneClear: clear,
                                     landings: [.init(plan: plan, drawable: spatial, clearColor: clear),
                                                .init(plan: basicPlan, drawable: basic, clearColor: clear)])
        return ChainResult(inputs: inputs, plan: plan, entry: entry,
                           reference: try await rig.read(reference, inputs: inputs),
                           spatial: try await rig.read(spatial, inputs: inputs),
                           basic: try await rig.read(basic, inputs: inputs))
    }

    /// An image as a display shows it: colour clamped to SDR and sRGB-encoded,
    /// whatever the storage. The space in which equal steps look equal, so the
    /// one a PSNR should be read in; and the same for every format, so their
    /// figures can be compared.
    static func displayEncoded(_ image: StereoSceneImage) -> StereoSceneImage {
        let linear = image.linearPixels
        func encoded(_ value: Float) -> Float { srgbEncoded(min(max(value, 0), 1)) }
        return StereoSceneImage(width: linear.width, height: linear.height, pixels: linear.pixels.map {
            SIMD4(encoded($0.x), encoded($0.y), encoded($0.z), $0.w)
        })
    }

    /// PSNR floors against the direct reference, about 2 dB under the lowest
    /// value measured on an M1 Pro at scale 0.5 (see the printed numbers):
    /// 17.5 dB in display terms, 21.9 dB in linear light, either format. The
    /// reference is a point-sampled fractal, so most of the difference is its
    /// own aliasing.
    static let displayPSNRFloor = 15.5
    /// For figures taken on the values as stored: linear on rgba16Float,
    /// encoded on bgra8Unorm_srgb.
    static func psnrFloor(_ format: MTLPixelFormat) -> Double {
        format == .rgba16Float ? linearPSNRFloor : displayPSNRFloor
    }
    static let linearPSNRFloor = 19.5
    /// What the spatial scaler must be worth over bilinear, in display terms,
    /// on every format. Measured 0.51 to 0.65 dB on rgba16Float and 0.56 to
    /// 0.71 dB on bgra8Unorm_srgb over these cases.
    static let spatialGainFloor = 0.35
    /// In linear light the same frames read 0.56 to 0.65 dB WORSE than
    /// bilinear on both formats: a squared error there is dominated by the
    /// brightest edges, which the scaler steepens against a reference that is
    /// itself aliased. No scaler mode or encoding tried does better (the least
    /// bad is this one). Bounded so that a real loss of fidelity, such as the
    /// overshoot of the scaler's HDR mode without the range clamp (-1.5 to
    /// -2.3 dB), does not pass.
    static let spatialLinearDeficitLimit = -0.9
    /// Spatial registration in display terms. In linear light a Spatial frame
    /// reads up to 0.07 px off, towards whichever side the scene's edges are
    /// bright on (it turns with the scene): the scaler steepens edges in
    /// perceptual space, and an edge moved towards its bright side there has
    /// more energy in linear light. Measured where the scaler works, the same
    /// frames are within 0.031 px with no preferred direction, like bilinear:
    /// there is no offset in the geometry.
    static let displayRegistrationLimit = 0.08

    @Test("Spatial and bilinear frames land registered on the direct render and close to it; Spatial is closer than bilinear in display terms on every format",
          arguments: formats)
    func fullChain(format: MTLPixelFormat) async throws {
        guard let rig = try await Self.rig(format) else { return }
        var cases: [(quality: Float, scale: Float)] = Self.scales.map { (Self.fullQuality, $0) }
        cases.append((Self.reducedQuality, 0.67))
        cases.append((Self.reducedQuality, 0.5))
        for (quality, scale) in cases {
            let result = try await chain(rig, quality: quality, scale: scale)
            for eye in 0..<2 {
                let reference = result.reference[eye]
                let physical = result.inputs.eyes[eye].physicalSize
                let spatialRegistration = Registration(reference: reference.color, test: result.spatial[eye].color)
                let basicRegistration = Registration(reference: reference.color, test: result.basic[eye].color)
                let spatialShift = spatialRegistration.shift(), basicShift = basicRegistration.shift()
                let spatialTile = spatialRegistration.worstTile(), basicTile = basicRegistration.worstTile()
                let referenceDisplay = Self.displayEncoded(reference.color)
                let spatialDisplay = Self.displayEncoded(result.spatial[eye].color)
                let basicDisplay = Self.displayEncoded(result.basic[eye].color)
                // `luma` of an image not marked sRGB is taken as it is: the encoded values.
                let displayShift = Registration(reference: referenceDisplay.luma, test: spatialDisplay.luma,
                                                width: physical.width, height: physical.height).shift()
                let spatialPSNR = Self.psnr(spatialDisplay, referenceDisplay)
                let basicPSNR = Self.psnr(basicDisplay, referenceDisplay)
                let referenceLinear = reference.color.linearPixels
                let spatialLinear = Self.psnr(result.spatial[eye].color.linearPixels, referenceLinear)
                let basicLinear = Self.psnr(result.basic[eye].color.linearPixels, referenceLinear)
                print("Foveated upscale chain [\(Self.name(format)), scale \(scale), map quality \(quality), eye \(eye), "
                    + "P \(physical.width)x\(physical.height), O \(result.plan.entry!.outputSize.width)x"
                    + "\(result.plan.entry!.outputSize.height)]: display PSNR Spatial \(Self.format(spatialPSNR)) dB, "
                    + "Basic \(Self.format(basicPSNR)) dB, Spatial - Basic \(Self.format(spatialPSNR - basicPSNR)) dB; "
                    + "linear PSNR Spatial \(Self.format(spatialLinear)) dB, Basic \(Self.format(basicLinear)) dB, "
                    + "Spatial - Basic \(Self.format(spatialLinear - basicLinear)) dB; shift in linear light: Spatial "
                    + "\(Self.format(spatialShift.x)), \(Self.format(spatialShift.y)) px, Basic "
                    + "\(Self.format(basicShift.x)), \(Self.format(basicShift.y)) px; Spatial shift in display terms "
                    + "\(Self.format(displayShift.x)), \(Self.format(displayShift.y)) px; worst of 9 tiles: Spatial "
                    + "\(Self.format(spatialTile.x)), \(Self.format(spatialTile.y)) px, Basic "
                    + "\(Self.format(basicTile.x)), \(Self.format(basicTile.y)) px")
                let label = "\(Self.name(format)), scale \(scale), quality \(quality), eye \(eye)"
                Self.expectRegistered(spatialShift, "Spatial, \(label)")
                Self.expectRegistered(basicShift, "Basic, \(label)")
                #expect(abs(displayShift.x) <= Self.displayRegistrationLimit
                        && abs(displayShift.y) <= Self.displayRegistrationLimit, "Spatial in display terms, \(label)")
                #expect(Self.tilesRegistered(spatialTile) && Self.tilesRegistered(basicTile), "Tiles, \(label)")
                #expect(spatialPSNR >= Self.displayPSNRFloor && spatialLinear >= Self.linearPSNRFloor, "Spatial, \(label)")
                #expect(basicPSNR >= Self.displayPSNRFloor && basicLinear >= Self.linearPSNRFloor, "Basic, \(label)")
                #expect(spatialPSNR - basicPSNR >= Self.spatialGainFloor,
                        "Spatial must be worth its pass over bilinear, \(label)")
                #expect(spatialLinear - basicLinear >= Self.spatialLinearDeficitLimit, "Spatial in linear light, \(label)")
                // Each eye is its own image, not the other's.
                let other = result.reference[1 - eye]
                let width = min(physical.width, other.color.width), height = min(physical.height, other.color.height)
                let own = Self.psnr(result.spatial[eye].color, reference.color, x: 0..<width, y: 0..<height)
                let cross = Self.psnr(result.spatial[eye].color, other.color, x: 0..<width, y: 0..<height)
                #expect(own > cross + 3, "\(label): own \(Self.format(own)) dB, other eye \(Self.format(cross)) dB")
            }
        }
    }

    // MARK: - Colour encoding and HDR

    @Test("Colour encoding: linear-light formats store the square root, which inverts exactly enough at every level, keeps the sign and has no ceiling")
    func colorEncoding() {
        #expect(FoveatedUpscale.colorEncoding(for: .rgba16Float) == .squareRoot)
        #expect(FoveatedUpscale.colorEncoding(for: .bgra10_xr) == .squareRoot)
        #expect(FoveatedUpscale.colorEncoding(for: .bgra8Unorm_srgb) == .none)
        #expect(FoveatedUpscale.colorEncoding(for: .bgra10_xr_srgb) == .none)
        #expect(FoveatedUpscale.colorEncoding(for: .bgra8Unorm) == .none)
        #expect(FoveatedUpscale.encoded(0.37, .none) == 0.37 && FoveatedUpscale.decoded(-2.5, .none) == -2.5)
        #expect(FoveatedUpscale.encoded(0, .squareRoot) == 0 && FoveatedUpscale.decoded(0, .squareRoot) == 0)
        #expect(FoveatedUpscale.encoded(16, .squareRoot) == 4 && FoveatedUpscale.encoded(-16, .squareRoot) == -4)
        // Through the half-float texel the value is stored in. Storing the
        // linear value directly is good to 2^-11 (0.05%); the square root
        // doubles that on the way back.
        var worst: Float = 0
        for value: Float in [1e-4, 0.001, 0.02, 0.18, 0.5, 1, 1.5, 4, 8, 16, 100, 1000, 60000, -0.25, -3] {
            let stored = Float(Float16(FoveatedUpscale.encoded(value, .squareRoot)))
            let back = FoveatedUpscale.decoded(stored, .squareRoot)
            worst = max(worst, abs(back - value) / abs(value))
            #expect(back.sign == value.sign && back.isFinite)
        }
        print("Foveated upscale colour encoding: worst relative round-trip error through a half float \(worst)")
        #expect(worst <= 1e-3)
        let clear = FoveatedUpscale.encoded(MTLClearColor(red: 4, green: 0.25, blue: 0, alpha: 0.5), .squareRoot)
        #expect(clear.red == 2 && clear.green == 0.5 && clear.blue == 0 && clear.alpha == 0.5)
    }

    /// The fixture's scene graded into EDR: the display mapping lets
    /// highlights run up to `peak` times SDR white.
    private static func gradedIntoEDR(peak: Float) -> (inout Uniforms) -> Void {
        { uniforms in
            uniforms.colorScheme.edrHeadroom = peak
            uniforms.colorScheme.highlights = 3
        }
    }

    @Test("HDR on rgba16Float: values above SDR white pass the low-resolution image, the scaler and the landing as they are, and Spatial still beats bilinear")
    func hdrRoundTrip() async throws {
        guard let rig = try await Self.rig(.rgba16Float) else { return }
        let peak: Float = 8
        let result = try await chain(rig, quality: Self.fullQuality, scale: 0.5, adjust: Self.gradedIntoEDR(peak: peak))
        let factor = SIMD2<Float>(Float(result.plan.factor.x), Float(result.plan.factor.y))
        /// Brightest channel, share of pixels above SDR white and above 2, mean of the colour channels.
        func levels(_ image: StereoSceneImage) -> (brightest: Float, aboveOne: Double, aboveTwo: Double, mean: Double) {
            var brightest: Float = 0, one = 0, two = 0, sum = 0.0
            for pixel in image.pixels {
                let top = max(pixel.x, pixel.y, pixel.z)
                brightest = max(brightest, top)
                if top > 1 { one += 1 }
                if top > 2 { two += 1 }
                sum += Double(pixel.x + pixel.y + pixel.z)
            }
            let count = Double(max(image.pixels.count, 1))
            return (brightest, Double(one) / count, Double(two) / count, sum / (3 * count))
        }
        func describe(_ value: (brightest: Float, aboveOne: Double, aboveTwo: Double, mean: Double)) -> String {
            "brightest \(value.brightest), \(Self.format(100 * value.aboveOne))% above 1, "
                + "\(Self.format(100 * value.aboveTwo))% above 2, mean \(Self.format(value.mean))"
        }
        /// PSNR of the log of the colour: relative error, the same weight at every level.
        func logPSNR(_ a: StereoSceneImage, _ b: StereoSceneImage) -> Double {
            func mapped(_ image: StereoSceneImage) -> StereoSceneImage {
                StereoSceneImage(width: image.width, height: image.height, pixels: image.pixels.map {
                    SIMD4(log2(max($0.x, 0) + 0.01), log2(max($0.y, 0) + 0.01), log2(max($0.z, 0) + 0.01), $0.w)
                })
            }
            return Self.psnr(mapped(a), mapped(b))
        }
        for eye in 0..<2 {
            let physical = result.inputs.eyes[eye].physicalSize
            let content = result.plan.eyes[eye].contentSize
            let reference = result.reference[eye].color, spatial = result.spatial[eye].color
            let basic = result.basic[eye].color
            let low = try await rig.readEntryColor(result.entry.lowColor, slice: eye, size: content)
            let scaled = try await rig.readEntryColor(try #require(result.entry.output), slice: eye, size: physical)
            let stored = try await rig.scene.readColor(result.entry.lowColor, slice: eye, width: content.width,
                                                       height: content.height)
            let referenceLevels = levels(reference), lowLevels = levels(low), storedLevels = levels(stored)
            let spatialLevels = levels(spatial), basicLevels = levels(basic)

            // Every landed pixel against the landing's arithmetic on the
            // decoded texels, at HDR levels.
            let model = LandingModel(low: low, factor: factor)
            var compared = 0, basicWrong = 0, spatialWrong = 0, bright = 0, brightSharpened = 0
            for y in 0..<physical.height {
                for x in 0..<physical.width {
                    let pixel = model.pixel(x, y)
                    if pixel.onTexelBoundary { continue }
                    compared += 1
                    let expected = model.spatial(pixel, reconstructed: scaled[x, y])
                    // A half float holds 11 bits, and the stored square root doubles the step.
                    // Relative to the brightest texel involved: next to a highlight a
                    // dark result carries the highlight's rounding.
                    let limit = 2e-3 * max(1, simd_reduce_max(pixel.highest))
                    if !(Self.largestComponent(basic[x, y], pixel.bilinear) <= limit) { basicWrong += 1 }
                    if !(Self.largestComponent(spatial[x, y], expected) <= limit) { spatialWrong += 1 }
                    guard simd_reduce_max(pixel.bilinear) > 1 else { continue }
                    bright += 1
                    if Self.largestComponent(spatial[x, y], basic[x, y], colorOnly: true) > limit { brightSharpened += 1 }
                }
            }
            let spatialLog = logPSNR(spatial, reference), basicLog = logPSNR(basic, reference)
            let spatialDisplay = Self.psnr(Self.displayEncoded(spatial), Self.displayEncoded(reference))
            let basicDisplay = Self.psnr(Self.displayEncoded(basic), Self.displayEncoded(reference))
            print("Foveated upscale HDR [eye \(eye), peak \(peak)]: reference \(describe(referenceLevels)); low-res decoded "
                + "\(describe(lowLevels)), as stored brightest \(storedLevels.brightest); Spatial \(describe(spatialLevels)); "
                + "Basic \(describe(basicLevels)); \(compared) px compared with the landing model: Basic \(basicWrong) wrong, "
                + "Spatial \(spatialWrong) wrong; \(bright) px above 1, Spatial differs from Basic on \(brightSharpened); "
                + "log-colour PSNR Spatial \(Self.format(spatialLog)) dB, Basic \(Self.format(basicLog)) dB; display PSNR "
                + "Spatial \(Self.format(spatialDisplay)) dB, Basic \(Self.format(basicDisplay)) dB")
            // The scene really is HDR, and the low-resolution image (encoded by
            // the scene shader, decoded here) holds the same levels: both are
            // point samples of one scene, at different densities.
            // (Measured: brightest 7.97 of a peak of 8, 24% of pixels above SDR
            // white, 0.05% above 2: the highlights are small.)
            #expect(referenceLevels.brightest > 4 && referenceLevels.aboveOne > 0.1 && referenceLevels.aboveTwo > 0.0002,
                    "The graded scene should reach well above SDR white")
            #expect(storedLevels.brightest < 0.75 * lowLevels.brightest, "The stored image should be the encoded one")
            #expect(abs(lowLevels.brightest - referenceLevels.brightest) <= 0.03 * referenceLevels.brightest)
            #expect(abs(lowLevels.aboveOne - referenceLevels.aboveOne) <= 0.01)
            #expect(abs(lowLevels.aboveTwo - referenceLevels.aboveTwo) <= 0.01)
            #expect(abs(lowLevels.mean - referenceLevels.mean) <= 0.02 * referenceLevels.mean)
            // Neither landing pulls the highlights down or lets them grow.
            for (name, value) in [("Spatial", spatialLevels), ("Basic", basicLevels)] {
                #expect(value.brightest <= lowLevels.brightest * 1.002, "\(name) brightest")
                // Bilinear averages a one-texel highlight with its neighbours
                // (measured 7.57 of 7.93 at worst); a loss from the storage or
                // from the scaler's processing would be far larger.
                #expect(value.brightest >= 0.85 * lowLevels.brightest, "\(name) brightest")
            }
            #expect(basicWrong == 0 && spatialWrong == 0)
            #expect(bright > physical.pixels / 50)
            #expect(brightSharpened > bright / 4, "The scaler must still reconstruct above SDR white")
            // Measured: log-colour -1.8 dB against -3.2 dB, display 15.5 dB
            // against 14.7 dB (the graded scene is mostly aliasing).
            #expect(spatialLog >= basicLog + 0.5, "Spatial should be closer than bilinear in relative terms")
            #expect(spatialDisplay >= basicDisplay + 0.35)
        }
    }

    // MARK: - Landing region, depth, alpha

    @Test("Landing clears the whole slice, writes every pixel of the physical region and nothing else",
          arguments: formats)
    func landingRegion(format: MTLPixelFormat) async throws {
        guard let rig = try await Self.rig(format) else { return }
        let map = try rig.map(quality: Self.reducedQuality)
        let inputs = try rig.inputs(map: map, scale: 0.67)
        let eyes = rig.eyes()
        // A clear colour no scene pixel has, so "written" can be told from "cleared".
        let landingClear = MTLClearColor(red: 0.25, green: 0.5, blue: 0.75, alpha: 1)
        let texture = Self.textureSize
        for mode in [FoveatedUpscale.Path.spatial, .basic] {
            let (plan, entry) = try rig.plan(inputs, spatial: mode == .spatial)
            try #require(plan.path == mode)
            let drawable = try rig.drawable()
            try await rig.fill(drawable, color: MTLClearColor(red: 0.9, green: 0.1, blue: 0.9, alpha: 0.3), depth: 0.25)
            try await rig.renderUpscaled(plan: plan, entry: entry, inputs: inputs, eyes: eyes,
                                         sceneClear: rig.clear(passthrough: false),
                                         landings: [.init(plan: plan, drawable: drawable, clearColor: landingClear)])
            for eye in 0..<2 {
                let physical = inputs.eyes[eye].physicalSize
                let color = try await rig.scene.readColor(drawable.color, slice: eye, width: texture.width,
                                                          height: texture.height)
                let depth = try await rig.scene.readDepth(drawable.depth, slice: eye, width: texture.width,
                                                          height: texture.height)
                let cleared = color[texture.width - 1, texture.height - 1]
                // Read back as stored: the 8-bit format holds the clear colour sRGB-encoded.
                let stored = format == .rgba16Float ? SIMD4<Float>(0.25, 0.5, 0.75, 1)
                    : SIMD4<Float>(Self.srgbEncoded(0.25), Self.srgbEncoded(0.5), Self.srgbEncoded(0.75), 1)
                #expect(simd_distance(cleared, stored) < 0.01)
                var outsideWrong = 0, insideUnwritten = 0
                for y in 0..<texture.height {
                    for x in 0..<texture.width {
                        let isClear = color[x, y] == cleared
                        if x < physical.width && y < physical.height {
                            if isClear { insideUnwritten += 1 }
                        } else if !isClear || depth[y * texture.width + x] != 1 {
                            outsideWrong += 1
                        }
                    }
                }
                #expect(outsideWrong == 0, "\(mode), eye \(eye): pixels outside P that are not the clear values")
                #expect(insideUnwritten == 0, "\(mode), eye \(eye): pixels inside P left at the clear colour")
            }
        }
    }

    @Test("Colour may land in another array (the convolution source) while depth lands in the drawable")
    func separateColorDestination() async throws {
        guard let rig = try await Self.rig(.rgba16Float) else { return }
        let map = try rig.map(quality: Self.reducedQuality)
        let inputs = try rig.inputs(map: map, scale: 0.67)
        let eyes = rig.eyes()
        let (plan, entry) = try rig.plan(inputs)
        // Sized like the convolution source: the physical size rounded up to 64.
        let maximum = inputs.maximumPhysicalSize
        let compact = Size(width: (maximum.width + 63) / 64 * 64, height: (maximum.height + 63) / 64 * 64)
        try #require(compact != Self.textureSize)
        let split = try rig.drawable(colorSize: compact), whole = try rig.drawable()
        for drawable in [split, whole] {
            try await rig.fill(drawable, color: MTLClearColor(red: 0.9, green: 0.1, blue: 0.9, alpha: 0.3), depth: 0.25)
        }
        let clear = MTLClearColor(red: 0.25, green: 0.5, blue: 0.75, alpha: 1)
        try await rig.renderUpscaled(plan: plan, entry: entry, inputs: inputs, eyes: eyes,
                                     sceneClear: rig.clear(passthrough: false),
                                     landings: [.init(plan: plan, drawable: split, clearColor: clear),
                                                .init(plan: plan, drawable: whole, clearColor: clear)])
        let texture = Self.textureSize
        for eye in 0..<2 {
            let physical = inputs.eyes[eye].physicalSize
            let splitColor = try await rig.scene.readColor(split.color, slice: eye, width: compact.width, height: compact.height)
            let wholeColor = try await rig.scene.readColor(whole.color, slice: eye, width: compact.width, height: compact.height)
            #expect(splitColor.pixels == wholeColor.pixels, "eye \(eye): colour differs from a drawable-sized destination")
            let splitDepth = try await rig.scene.readDepth(split.depth, slice: eye, width: texture.width, height: texture.height)
            let wholeDepth = try await rig.scene.readDepth(whole.depth, slice: eye, width: texture.width, height: texture.height)
            var differing = 0, uncleared = 0
            for y in 0..<texture.height {
                for x in 0..<texture.width {
                    let index = y * texture.width + x
                    if splitDepth[index] != wholeDepth[index] { differing += 1 }
                    if (x >= physical.width || y >= physical.height) && splitDepth[index] != 1 { uncleared += 1 }
                }
            }
            #expect(differing == 0, "eye \(eye): depth differs from a drawable-sized colour destination")
            #expect(uncleared == 0, "eye \(eye): drawable depth outside P not cleared to 1")
        }
    }

    /// The low-res texel the landing reads depth from for physical pixel
    /// `pixel`, plus the neighbour it may pick instead when the position is
    /// an exact texel boundary (the GPU may divide by multiplying).
    private static func nearestTexels(pixel: Int, factor: Float, content: Int) -> (Int, Int) {
        let u = min(max((Float(pixel) + 0.5) / factor, 0.5), Float(content) - 0.5)
        let index = Int(u)
        let fraction = u - Float(index)
        if fraction < 1e-3 { return (index, max(index - 1, 0)) }
        if fraction > 1 - 1e-3 { return (index, min(index + 1, content - 1)) }
        return (index, index)
    }

    @Test("Landed depth is the nearest low-res depth and agrees with the direct render", arguments: formats)
    func landedDepth(format: MTLPixelFormat) async throws {
        guard let rig = try await Self.rig(format) else { return }
        for scale in Self.scales {
            let result = try await chain(rig, quality: Self.fullQuality, scale: scale)
            let factor = SIMD2<Float>(Float(result.plan.factor.x), Float(result.plan.factor.y))
            for eye in 0..<2 {
                let physical = result.inputs.eyes[eye].physicalSize
                let content = result.plan.eyes[eye].contentSize
                let low = try await rig.scene.readDepth(result.entry.lowDepth, slice: eye, width: content.width,
                                                        height: content.height)
                let landed = result.spatial[eye].depth, reference = result.reference[eye].depth
                #expect(landed == result.basic[eye].depth, "Depth must not depend on the colour path")
                var notNearest = 0, classDiffers = 0, bothHit = 0, far = 0
                var relative: [Float] = []
                for y in 0..<physical.height {
                    let rows = Self.nearestTexels(pixel: y, factor: factor.y, content: content.height)
                    for x in 0..<physical.width {
                        let columns = Self.nearestTexels(pixel: x, factor: factor.x, content: content.width)
                        let value = landed[y * physical.width + x]
                        let candidates = [low[rows.0 * content.width + columns.0], low[rows.0 * content.width + columns.1],
                                          low[rows.1 * content.width + columns.0], low[rows.1 * content.width + columns.1]]
                        if !candidates.contains(value) { notNearest += 1 }
                        let a = rig.distance(value), b = rig.distance(reference[y * physical.width + x])
                        if (a > 0) != (b > 0) {
                            classDiffers += 1
                        } else if a > 0 {
                            bothHit += 1
                            let error = abs(a - b) / b
                            relative.append(error)
                            if error > 0.05 { far += 1 }
                        }
                    }
                }
                relative.sort()
                let median = relative.isEmpty ? 0 : relative[relative.count / 2]
                let pixels = physical.pixels
                print("Foveated upscale depth [\(Self.name(format)), scale \(scale), eye \(eye)]: not nearest \(notNearest); "
                    + "hit/miss differs on \(Self.format(100 * Double(classDiffers) / Double(pixels)))% of \(pixels) px; "
                    + "of \(bothHit) common hits, median distance error \(Self.format(Double(median) * 100))%, "
                    + "\(Self.format(100 * Double(far) / Double(max(bothHit, 1))))% over 5%")
                #expect(notNearest == 0)
                #expect(bothHit > pixels / 10, "The scene should show a surface")
                #expect(Double(classDiffers) / Double(pixels) < 0.05)
                #expect(median < 0.01)
                #expect(Double(far) / Double(max(bothHit, 1)) < 0.12)
            }
        }
    }

    @Test("Over passthrough, landed alpha is the bilinear low-res alpha: misses stay 0 and nothing is forced to 1",
          arguments: formats)
    func passthroughAlpha(format: MTLPixelFormat) async throws {
        guard let rig = try await Self.rig(format) else { return }
        let result = try await chain(rig, quality: Self.fullQuality, scale: 0.5, passthrough: true)
        let factor = SIMD2<Float>(Float(result.plan.factor.x), Float(result.plan.factor.y))
        // Half-float and 8-bit storage of a value interpolated in single precision.
        let tolerance: Float = format == .rgba16Float ? 2e-3 : 1.5 / 255
        for eye in 0..<2 {
            let physical = result.inputs.eyes[eye].physicalSize
            let content = result.plan.eyes[eye].contentSize
            let low = try await rig.scene.readColor(result.entry.lowColor, slice: eye, width: content.width,
                                                    height: content.height)
            let contentSize = SIMD2<Float>(Float(content.width), Float(content.height))
            var worst: Float = 0, transparent = 0, partial = 0, emptyNotZero = 0, referenceTransparent = 0
            for y in 0..<physical.height {
                for x in 0..<physical.width {
                    let u = simd_clamp(SIMD2<Float>(Float(x) + 0.5, Float(y) + 0.5) / factor, SIMD2<Float>(0.5, 0.5),
                                       contentSize - 0.5)
                    let corner = u - 0.5
                    let lo = SIMD2<Int>(Int(corner.x), Int(corner.y))
                    let weight = corner - SIMD2<Float>(Float(lo.x), Float(lo.y))
                    let hi = SIMD2<Int>(min(lo.x + 1, content.width - 1), min(lo.y + 1, content.height - 1))
                    let texels = [low[lo.x, lo.y], low[hi.x, lo.y], low[lo.x, hi.y], low[hi.x, hi.y]]
                    let top = simd_mix(texels[0], texels[1], SIMD4<Float>(repeating: weight.x))
                    let bottom = simd_mix(texels[2], texels[3], SIMD4<Float>(repeating: weight.x))
                    let expected = simd_mix(top, bottom, SIMD4<Float>(repeating: weight.y)).w
                    for image in [result.spatial[eye], result.basic[eye]] {
                        worst = max(worst, abs(image.color[x, y].w - expected))
                    }
                    let alpha = result.spatial[eye].color[x, y].w
                    if alpha == 0 { transparent += 1 } else if alpha < 1 { partial += 1 }
                    if result.reference[eye].color[x, y].w == 0 { referenceTransparent += 1 }
                    // Nothing in the low-res image here: nothing may appear.
                    if texels.allSatisfy({ $0 == .zero }),
                       result.spatial[eye].color[x, y] != .zero || result.basic[eye].color[x, y] != .zero {
                        emptyNotZero += 1
                    }
                }
            }
            let pixels = physical.pixels
            print("Foveated upscale alpha [\(Self.name(format)), eye \(eye)]: worst |alpha - bilinear| \(worst); "
                + "alpha 0 on \(transparent) px (direct render: \(referenceTransparent)), fractional on \(partial), "
                + "of \(pixels)")
            #expect(worst <= tolerance)
            #expect(emptyNotZero == 0, "Pixels with no scene in the low-res image must land exactly zero")
            #expect(transparent > pixels / 50, "The scaler writes alpha 1; passthrough must survive it")
            // The direct render's silhouette runs through the band where the
            // interpolated alpha is fractional.
            let slack = pixels / 200
            #expect(transparent <= referenceTransparent + slack
                    && referenceTransparent <= transparent + partial + slack)
            #expect(partial > 0 && partial < pixels / 4)
        }
    }

    // MARK: - Landed colour

    /// `foveatedUpscaleLandingFragment` on the CPU, operation for operation in
    /// single precision, from the low-resolution texels as the shader has
    /// them after its read and decode (linear colour: `Rig.readEntryColor`).
    struct LandingModel {
        let low: StereoSceneImage
        let factor: SIMD2<Float>

        struct Pixel {
            /// The four texels around the sample position: (lo, lo), (hi, lo), (lo, hi), (hi, hi).
            var texels: (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>)
            /// The Basic result, colour and alpha.
            var bilinear: SIMD4<Float>
            var lowest: SIMD4<Float>
            var highest: SIMD4<Float>
            /// The sample position is so close to a texel boundary that the
            /// GPU's division may choose the neighbouring four texels.
            var onTexelBoundary: Bool

            /// Largest minus smallest alpha of the four texels.
            var coverageRange: Float { highest.w - lowest.w }
        }

        func pixel(_ x: Int, _ y: Int) -> Pixel {
            let contentSize = SIMD2<Float>(Float(low.width), Float(low.height))
            let u = simd_clamp(SIMD2<Float>(Float(x) + 0.5, Float(y) + 0.5) / factor, SIMD2<Float>(0.5, 0.5),
                               contentSize - 0.5)
            let corner = u - 0.5
            let lo = SIMD2<Int>(Int(corner.x), Int(corner.y))
            let weight = corner - SIMD2<Float>(Float(lo.x), Float(lo.y))
            let hi = SIMD2<Int>(min(lo.x + 1, low.width - 1), min(lo.y + 1, low.height - 1))
            let texels = (low[lo.x, lo.y], low[hi.x, lo.y], low[lo.x, hi.y], low[hi.x, hi.y])
            let top = simd_mix(texels.0, texels.1, SIMD4<Float>(repeating: weight.x))
            let bottom = simd_mix(texels.2, texels.3, SIMD4<Float>(repeating: weight.x))
            // A position clamped to the content's first or last texel centre
            // is that value exactly, on the GPU too.
            func nearInteger(_ value: Float, _ position: Float, _ extent: Float) -> Bool {
                position != 0.5 && position != extent - 0.5 && (value < 1e-3 || value > 1 - 1e-3)
            }
            return Pixel(texels: texels, bilinear: simd_mix(top, bottom, SIMD4<Float>(repeating: weight.y)),
                         lowest: simd_min(simd_min(texels.0, texels.1), simd_min(texels.2, texels.3)),
                         highest: simd_max(simd_max(texels.0, texels.1), simd_max(texels.2, texels.3)),
                         onTexelBoundary: nearInteger(weight.x, u.x, contentSize.x)
                             || nearInteger(weight.y, u.y, contentSize.y))
        }

        /// The Spatial result for a pixel whose scaler output is `reconstructed`.
        func spatial(_ pixel: Pixel, reconstructed: SIMD4<Float>) -> SIMD4<Float> {
            let held = simd_clamp(reconstructed, pixel.lowest, pixel.highest)
            let towardsBilinear = min(max(pixel.coverageRange * 4, 0), 1)
            let color = simd_mix(held, pixel.bilinear, SIMD4<Float>(repeating: towardsBilinear))
            return SIMD4(color.x, color.y, color.z, pixel.bilinear.w)
        }
    }

    /// A linear value as `readColor` returns it from a texture of `format`.
    private static func stored(_ linear: SIMD4<Float>, _ format: MTLPixelFormat) -> SIMD4<Float> {
        guard format != .rgba16Float else { return linear }
        let unit = simd_clamp(linear, SIMD4<Float>(repeating: 0), SIMD4<Float>(repeating: 1))
        return SIMD4(srgbEncoded(unit.x), srgbEncoded(unit.y), srgbEncoded(unit.z), unit.w)
    }

    private static func largestComponent(_ a: SIMD4<Float>, _ b: SIMD4<Float>, colorOnly: Bool = false) -> Float {
        let delta = simd_abs(a - b)
        return colorOnly ? max(delta.x, delta.y, delta.z) : simd_reduce_max(delta)
    }

    /// Ties what is landed to what was computed for it. Every other check of
    /// a Spatial frame (registration, PSNR floors, depth, alpha) is one a
    /// bilinear frame passes too, and the range the scaler's output is held
    /// to turns a wrong read (the other eye's slice, a neighbouring pixel)
    /// back into a plausible image of this eye; so the landed pixels are
    /// compared with the scaler's own output, pixel by pixel.
    @Test("Landed colour: Spatial is this eye's scaler output held to the low-res range, Basic the bilinear read; over passthrough colour stays premultiplied by the landed alpha",
          arguments: formats, [false, true])
    func landedColor(format: MTLPixelFormat, passthrough: Bool) async throws {
        guard let rig = try await Self.rig(format) else { return }
        let result = try await chain(rig, quality: Self.fullQuality, scale: 0.5, passthrough: passthrough)
        let factor = SIMD2<Float>(Float(result.plan.factor.x), Float(result.plan.factor.y))
        let float = format == .rgba16Float
        // Storage of a value computed in single precision: half floats to
        // 11 bits, 8-bit sRGB to a level and a half.
        func tolerance(_ expected: SIMD4<Float>) -> Float {
            float ? 1e-3 * max(1, simd_reduce_max(simd_abs(expected))) : 1.5 / 255
        }
        // In linear light, where an 8-bit level near white is 2.4 times as wide.
        let linearTolerance: Float = float ? 2e-3 : 0.02
        // The brightest room the compositor could show behind the scene.
        let room = SIMD3<Float>(repeating: 1)
        for eye in 0..<2 {
            let physical = result.inputs.eyes[eye].physicalSize
            let content = result.plan.eyes[eye].contentSize
            let output = try #require(result.entry.output)
            let low = try await rig.readEntryColor(result.entry.lowColor, slice: eye, size: content)
            let own = try await rig.readEntryColor(output, slice: eye, size: physical)
            let other = try await rig.readEntryColor(output, slice: 1 - eye, size: physical)
            let spatial = result.spatial[eye].color, basic = result.basic[eye].color
            let spatialLinear = spatial.linearPixels
            let model = LandingModel(low: low, factor: factor)
            var compared = 0, boundary = 0, spatialWrong = 0, basicWrong = 0, otherEyeWrong = 0, differsFromBasic = 0
            var worstSpatial: Float = 0, worstBasic: Float = 0
            var silhouette = 0, silhouetteOff = 0, compositeOutside = 0
            var worstSilhouette: Float = 0
            for y in 0..<physical.height {
                for x in 0..<physical.width {
                    let pixel = model.pixel(x, y)
                    if pixel.onTexelBoundary { boundary += 1; continue }
                    compared += 1
                    let expected = Self.stored(model.spatial(pixel, reconstructed: own[x, y]), format)
                    let limit = tolerance(expected)
                    let spatialError = Self.largestComponent(spatial[x, y], expected)
                    let basicError = Self.largestComponent(basic[x, y], Self.stored(pixel.bilinear, format))
                    worstSpatial = max(worstSpatial, spatialError)
                    worstBasic = max(worstBasic, basicError)
                    if !(spatialError <= limit) { spatialWrong += 1 }
                    if !(basicError <= limit) { basicWrong += 1 }
                    // Negative controls: the other eye's slice, and a landing that ignores the scaler.
                    let fromOther = Self.stored(model.spatial(pixel, reconstructed: other[x, y]), format)
                    if Self.largestComponent(spatial[x, y], fromOther) > limit { otherEyeWrong += 1 }
                    if Self.largestComponent(spatial[x, y], basic[x, y], colorOnly: true) > limit { differsFromBasic += 1 }

                    // A silhouette: coverage differs over the four texels by
                    // at least the quarter at which colour is fully bilinear.
                    guard pixel.coverageRange >= 0.25 else { continue }
                    silhouette += 1
                    let landed = spatialLinear[x, y]
                    let offBilinear = Self.largestComponent(landed, pixel.bilinear, colorOnly: true)
                    worstSilhouette = max(worstSilhouette, offBilinear)
                    if !(offBilinear <= linearTolerance) { silhouetteOff += 1 }
                    // Shown over the room, the pixel must lie between what its
                    // four texels would show: no fringe brighter than the
                    // surface inside the edge or darker than the room outside.
                    func shown(_ color: SIMD4<Float>) -> SIMD3<Float> {
                        SIMD3(color.x, color.y, color.z) + (1 - color.w) * room
                    }
                    let texels = [pixel.texels.0, pixel.texels.1, pixel.texels.2, pixel.texels.3].map(shown)
                    let darkest = texels.reduce(texels[0]) { simd_min($0, $1) } - linearTolerance
                    let brightest = texels.reduce(texels[0]) { simd_max($0, $1) } + linearTolerance
                    let value = shown(landed)
                    if !(simd_reduce_min(value - darkest) >= 0 && simd_reduce_min(brightest - value) >= 0) {
                        compositeOutside += 1
                    }
                }
            }
            func percent(_ count: Int) -> String { Self.format(100 * Double(count) / Double(max(compared, 1))) + "%" }
            print("Foveated upscale landed colour [\(Self.name(format)), passthrough \(passthrough), eye \(eye)]: "
                + "\(compared) px compared (\(boundary) on a texel boundary left out); worst difference from the model: "
                + "Spatial \(worstSpatial) (\(spatialWrong) px over tolerance), Basic \(worstBasic) (\(basicWrong) px); "
                + "Spatial differs from Basic on \(percent(differsFromBasic)), from the model fed the other eye's scaler "
                + "output on \(percent(otherEyeWrong)); \(silhouette) silhouette px, worst colour distance from bilinear "
                + "\(worstSilhouette) (\(silhouetteOff) px over), \(compositeOutside) px outside their texels' range "
                + "when shown over a white room")
            #expect(boundary < physical.pixels / 1000)
            #expect(spatialWrong == 0, "Spatial pixels that are not the scaler's output for this eye and pixel")
            #expect(basicWrong == 0, "Basic pixels that are not the bilinear read")
            // Measured on an M1 Pro: Spatial differs from Basic on 60 to 76%
            // of the pixels, from the other eye's output on 61 to 74%.
            #expect(differsFromBasic > compared / 4, "A Spatial frame must not be the bilinear one")
            #expect(otherEyeWrong > compared / 4, "The other eye's scaler output must not pass for this eye's")
            if passthrough {
                #expect(silhouette > 500, "The scene should have an edge against the room")
                #expect(silhouetteOff == 0, "Across a coverage edge colour must follow the bilinear alpha")
                #expect(compositeOutside == 0)
            } else {
                #expect(silhouette == 0, "An opaque frame has no coverage edge to soften")
            }
        }
    }

    // MARK: - Edge outline

    @Test("The landing draws the scene's edge outline when given one: darker along a luminance step, flat areas, alpha and depth as without it",
          arguments: formats, [1, 3])
    func landedEdgeOutline(format: MTLPixelFormat, windowRadius: Int) async throws {
        guard let rig = try await Self.rig(format) else { return }
        let inputs = try rig.inputs(map: try rig.map(quality: Self.fullQuality), scale: 0.5)
        let (plan, entry) = try rig.plan(inputs, spatial: false)
        try #require(plan.path == .basic)
        // The low-resolution image: black left of `step`, grey from it on, opaque, at one depth.
        let lowSize = entry.key.lowResolutionSize
        let step = try #require(plan.eyes.map(\.contentSize.width).min()) / 2
        let level: Float = 0.64
        let grey = FoveatedUpscale.encoded(MTLClearColor(red: Double(level), green: Double(level), blue: Double(level),
                                                         alpha: 1),
                                           FoveatedUpscale.colorEncoding(for: format))
        let right = try rig.scene.arrayTexture(format, width: lowSize.width, height: lowSize.height)
        try await rig.fill(Drawable(color: right, depth: entry.lowDepth), color: grey, depth: 0.5)
        try await rig.fill(Drawable(color: entry.lowColor, depth: entry.lowDepth),
                           color: MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1), depth: 0.5)
        let plain = try rig.drawable(), outlined = try rig.drawable()
        try await rig.scene.run { command in
            let blit = try #require(command.makeBlitCommandEncoder())
            for slice in 0..<2 {
                blit.copy(from: right, sourceSlice: slice, sourceLevel: 0,
                          sourceOrigin: MTLOrigin(x: step, y: 0, z: 0),
                          sourceSize: MTLSize(width: lowSize.width - step, height: lowSize.height, depth: 1),
                          to: entry.lowColor, destinationSlice: slice, destinationLevel: 0,
                          destinationOrigin: MTLOrigin(x: step, y: 0, z: 0))
            }
            blit.endEncoding()
            for (drawable, edge) in [(plain, SIMD4<Float>.zero), (outlined, SIMD4<Float>(Float(windowRadius), 1, 0.05, 0.02))] {
                for eye in 0..<2 {
                    let destination = FoveatedUpscaleLanding.Destination(
                        color: drawable.color, colorSlice: inputs.eyes[eye].sliceIndex,
                        depth: drawable.depth, depthSlice: inputs.eyes[eye].sliceIndex)
                    try #require(FoveatedUpscaleLanding.encode(
                        commandBuffer: command, pipeline: rig.landingPipeline, depthState: rig.landingDepth,
                        plan: plan, entry: entry, eye: eye, destination: destination,
                        clearColor: rig.clear(passthrough: false), edge: edge))
                }
            }
        }
        let off = try await rig.read(plain, inputs: inputs), on = try await rig.read(outlined, inputs: inputs)
        let expected = (left: SIMD4<Float>(0, 0, 0, 1), right: Self.stored(SIMD4(level, level, level, 1), format))
        let tolerance: Float = format == .rgba16Float ? 1e-3 : 1.5 / 255
        for eye in 0..<2 {
            let physical = inputs.eyes[eye].physicalSize
            let factor = Float(plan.factor.x)
            // The bilinear ramp is one texel wide around the step; a derivative
            // reaches one pixel further (fragments are differenced in 2 × 2 quads),
            // a wider window its radius.
            let stepX = Float(step) * factor, reach = factor / 2 + Float(windowRadius) + 1
            var flatWrong = 0, flatChanged = 0, darker = 0, brighter = 0, alphaChanged = 0, darkerRows = 0
            for y in 0..<physical.height {
                var rowDarker = false
                for x in 0..<physical.width {
                    let a = off[eye].color[x, y], b = on[eye].color[x, y]
                    if a.w != b.w { alphaChanged += 1 }
                    if simd_reduce_max(b - a) > 0 { brighter += 1 }
                    if abs(Float(x) + 0.5 - stepX) > reach {
                        let flat = Float(x) < stepX ? expected.left : expected.right
                        if !(Self.largestComponent(a, flat) <= tolerance) { flatWrong += 1 }
                        if a != b { flatChanged += 1 }
                    } else if simd_reduce_max(a - b) > 0.1 {
                        darker += 1
                        rowDarker = true
                    }
                }
                if rowDarker { darkerRows += 1 }
            }
            print("Foveated upscale edge outline [\(Self.name(format)), window \(windowRadius), eye \(eye)]: step at x = \(stepX) of "
                + "\(physical.width) × \(physical.height), factor \(factor); without the outline \(flatWrong) flat px "
                + "off the image; with it \(darker) px darker on \(darkerRows) rows, \(brighter) brighter, "
                + "\(flatChanged) flat px changed, alpha changed on \(alphaChanged)")
            #expect(stepX + reach < Float(physical.width), "The step should lie inside the physical region")
            #expect(flatWrong == 0, "Without the outline the landing is the bilinear read")
            #expect(flatChanged == 0, "The outline must leave flat areas alone")
            #expect(darkerRows == physical.height, "Every row crosses the step and should carry the line")
            #expect(brighter == 0 && alphaChanged == 0)
            #expect(off[eye].depth == on[eye].depth && on[eye].depth.allSatisfy { $0 == 0.5 })
        }
    }

    // MARK: - Edges of the physical region

    @Test("The last columns and rows are reconstructed from shaded texels, also when P equals the output size",
          arguments: formats)
    func padEdges(format: MTLPixelFormat) async throws {
        guard let rig = try await Self.rig(format) else { return }
        let map = try rig.map(quality: Self.fullQuality)
        let maximum = Size(width: max(map.physicalSize(layer: 0).width, map.physicalSize(layer: 1).width),
                           height: max(map.physicalSize(layer: 0).height, map.physicalSize(layer: 1).height))
        for scale in Self.scales {
            for outputSize in [nil, maximum] as [Size?] {
                let result = try await chain(rig, quality: Self.fullQuality, scale: scale, outputSize: outputSize)
                let output = try #require(result.plan.entry).outputSize
                for eye in 0..<2 {
                    let physical = result.inputs.eyes[eye].physicalSize
                    let low = result.entry.key.lowResolutionSize
                    let content = result.plan.eyes[eye].contentSize
                    // The two texels the scaler reads past the content are inside the texture and shaded.
                    #expect(result.plan.eyes[eye].shadedSize == Size(width: content.width + 2, height: content.height + 2))
                    #expect(content.width + 2 <= low.width && content.height + 2 <= low.height)
                    let reference = result.reference[eye].color, spatial = result.spatial[eye].color
                    let basic = result.basic[eye].color
                    let columns = (physical.width - 2)..<physical.width, rows = (physical.height - 2)..<physical.height
                    // The same strips two pixels further in: what the edge should look like.
                    let innerColumns = (physical.width - 6)..<(physical.width - 4)
                    let innerRows = (physical.height - 6)..<(physical.height - 4)
                    let right = Self.psnr(spatial, reference, x: columns), bottom = Self.psnr(spatial, reference, y: rows)
                    let rightInner = Self.psnr(spatial, reference, x: innerColumns)
                    let bottomInner = Self.psnr(spatial, reference, y: innerRows)
                    let rightBasic = Self.psnr(basic, reference, x: columns), bottomBasic = Self.psnr(basic, reference, y: rows)
                    print("Foveated upscale edges [\(Self.name(format)), scale \(scale), P \(physical.width)x\(physical.height), "
                        + "O \(output.width)x\(output.height), eye \(eye)]: Spatial last 2 columns \(Self.format(right)) dB "
                        + "(2 px further in \(Self.format(rightInner)), Basic \(Self.format(rightBasic))), last 2 rows "
                        + "\(Self.format(bottom)) dB (further in \(Self.format(bottomInner)), Basic \(Self.format(bottomBasic)))")
                    // Lowest measured: 24.0 dB (rgba16Float), 18.7 dB (bgra8Unorm_srgb).
                    #expect(right >= Self.psnrFloor(format) && bottom >= Self.psnrFloor(format))
                    #expect(right >= rightInner - 6 && bottom >= bottomInner - 6,
                            "The edge strips must not be worse than their neighbours")
                }
            }
        }
    }

    struct GuideFrames {
        var warm: Rig.March
        /// The frame after the warm one, same pose: warm again only if the
        /// warm frame's own fragments fitted the grid.
        var following: Rig.March
        var cold: Rig.March
        /// Fraction of low-res texels whose warm depth is not the cold one.
        var differing: Double
        /// Widest fragment spacing in cells of the grid the direct path would use.
        var uncoarsenedCells: Double
    }

    /// Primes a guide with one pose, then renders a second pose warm, the
    /// same again, and once more on a fresh guide for the cold reference.
    private func guideFrames(_ rig: Rig, map: MTLRasterizationRateMap, coarsenGuide: Bool = true) async throws -> GuideFrames {
        let inputs = try rig.inputs(map: map, scale: 0.5)
        let (plan, entry) = try rig.plan(inputs)
        let clear = rig.clear(passthrough: false)
        let first = rig.eyes()
        let second = rig.scene.eyes(head: Self.head + SIMD3<Float>(0.012, 0.005, -0.015), yaw: Self.yaw + 0.004,
                                    roll: Self.roll)
        func depths() async throws -> [[Float]] {
            var result: [[Float]] = []
            for eye in 0..<2 {
                let content = plan.eyes[eye].contentSize
                result.append(try await rig.scene.readDepth(entry.lowDepth, slice: eye, width: content.width,
                                                            height: content.height))
            }
            return result
        }
        @discardableResult
        func render(_ eyes: UniformsArray, _ guide: MarchGuide?) async throws -> FoveatedUpscale.FrameBindings {
            try await rig.renderUpscaled(plan: plan, entry: entry, inputs: inputs, eyes: eyes, sceneClear: clear,
                                         guide: guide, coarsenGuide: coarsenGuide)
        }
        // The guide's reduce pipeline compiles in the background.
        let guide = MarchGuide(device: rig.device, eyeCount: 2)
        var primed = false
        for _ in 0..<400 where !primed {
            try await render(first, guide)
            // Readable on the NEXT frame once this one's pyramid was reduced.
            try await render(first, guide)
            primed = rig.lastMarch.guideReadable
            if !primed { try await Task.sleep(for: .milliseconds(25)) }
        }
        try #require(primed, "The guide never became readable")
        let bindings = try await render(second, guide)
        let warm = rig.lastMarch
        let warmDepth = try await depths()
        try await render(second, guide)
        let following = rig.lastMarch
        try await render(second, nil)
        let cold = rig.lastMarch
        let coldDepth = try await depths()
        var differs = 0, total = 0
        for eye in 0..<2 {
            for index in coldDepth[eye].indices {
                total += 1
                let a = rig.distance(warmDepth[eye][index]), b = rig.distance(coldDepth[eye][index])
                if (a > 0) != (b > 0) || abs(a - b) > b * 0.03 + 0.02 { differs += 1 }
            }
        }
        let side = MarchGuide.stereoGridSide(viewportWidth: rig.scene.screenSize, viewportHeight: rig.scene.screenSize)
        let cells = bindings.spacings.map {
            max($0.spacing.x * Double(side.x) / $0.viewportSize.x, $0.spacing.y * Double(side.y) / $0.viewportSize.y)
        }.max() ?? 0
        return GuideFrames(warm: warm, following: following, cold: cold, differing: Double(differs) / Double(total),
                           uncoarsenedCells: cells)
    }

    private static func describe(_ frames: GuideFrames) -> String {
        "widest fragment \(format(frames.uncoarsenedCells)) cells of the uncoarsened grid, grid divided by "
            + "\(frames.warm.guideDivisor); steps per hit cold \(format(frames.cold.stepsPerHit)), warm "
            + "\(format(frames.warm.stepsPerHit)), following frame \(format(frames.following.stepsPerHit)); "
            + "\(format(100 * frames.differing))% of low-res texels differ"
    }

    @Test("Low-resolution frames feed and read the march guide: a warm frame marches less and shows the same surface")
    func marchGuideWarmStart() async throws {
        guard let rig = try await Self.rig(.rgba16Float) else { return }
        let frames = try await guideFrames(rig, map: try rig.map(quality: Self.fullQuality))
        print("Foveated upscale march guide [scale 0.5]: \(Self.describe(frames))")
        // This map's fragments fit the direct path's grid as it is; the
        // coarsened grid is `marchGuideCoarsenedGrid`.
        #expect(frames.warm.guideDivisor == 1)
        #expect(frames.warm.guideReadable && !frames.cold.guideReadable)
        #expect(frames.warm.stepsPerHit < frames.cold.stepsPerHit * 0.9)
        #expect(frames.following.stepsPerHit < frames.cold.stepsPerHit * 0.9)
        #expect(frames.differing < 0.02)
    }

    /// A map on which low-res fragments are wider than the direct path's
    /// grid can take: 15.7 logical pixels (3.92 cells of 4). How far Metal
    /// thins a map depends on its shape as well as its rates; with three of
    /// eight samples at 0.05 on each side it reaches about 17 logical pixels
    /// per physical pixel on an M1 Pro, 35 per fragment at scale 0.5.
    static let steepLayers: [(horizontal: [Float], vertical: [Float])] = [
        ([0.05, 0.05, 0.05, 1.00, 1.00, 0.05, 0.05, 0.05], [0.05, 0.05, 0.05, 1.00, 1.00, 0.05, 0.05, 0.05]),
        ([0.05, 0.05, 0.07, 1.00, 1.00, 0.07, 0.05, 0.05], [0.05, 0.05, 0.05, 1.00, 1.00, 0.07, 0.05, 0.05]),
    ]

    @Test("Fragments too wide for the guide's grid: the coarsened grid keeps the warm start, and the grid the CPU limit rejects is the one the shader gives up on")
    func marchGuideCoarsenedGrid() async throws {
        guard let rig = try await Self.rig(.rgba16Float) else { return }
        let map = try rig.scene.rateMap(layers: Self.steepLayers)
        let frames = try await guideFrames(rig, map: map)
        print("Foveated upscale march guide, coarsened [scale 0.5]: \(Self.describe(frames))")
        // Clear of the shader's own limit of 4, so the control below cannot
        // depend on how a derivative rounds.
        try #require(frames.uncoarsenedCells > 4.4, "The map is not steep enough to need a coarser grid")
        try #require(frames.warm.guideDivisor >= 2)
        #expect(frames.warm.guideReadable && !frames.cold.guideReadable)
        // One overflowing fragment turns the whole eye's warm start off for
        // the next frame: the warm frame shows the priming frames fitted,
        // the following one that the warm frame did.
        // A grid four times coarser saves less than the direct path's:
        // measured 14% and 19% fewer steps on an M1 Pro, against 29% and 39%.
        #expect(frames.warm.stepsPerHit < frames.cold.stepsPerHit * 0.95)
        #expect(frames.following.stepsPerHit < frames.cold.stepsPerHit * 0.95)
        #expect(frames.differing < 0.02)

        // Negative control: the same frames on the grid the direct path
        // would use. The CPU cannot see the overflow and still enables
        // reads; the shader finds the overflow word and marches cold.
        let overflowing = try await guideFrames(rig, map: map, coarsenGuide: false)
        print("Foveated upscale march guide, not coarsened: \(Self.describe(overflowing))")
        #expect(overflowing.warm.guideReadable)
        #expect(overflowing.warm.stepsPerHit == overflowing.cold.stepsPerHit)
        #expect(overflowing.following.stepsPerHit == overflowing.cold.stepsPerHit)
        #expect(overflowing.differing == 0)
    }

    @Test("A viewport smaller than the screen: pixels outside it stay clear, as in the direct render")
    func viewportInsideScreen() async throws {
        guard let rig = try await Self.rig(.rgba16Float) else { return }
        let viewports = [MTLViewport(originX: 40, originY: 24, width: 900, height: 940, znear: 0, zfar: 1),
                         MTLViewport(originX: 64, originY: 48, width: 920, height: 900, znear: 0, zfar: 1)]
        let result = try await chain(rig, quality: Self.fullQuality, scale: 0.5, viewports: viewports)
        for eye in 0..<2 {
            let physical = result.inputs.eyes[eye].physicalSize
            let reference = result.reference[eye], landed = result.basic[eye]
            // Depth 1 is the clear: nothing was drawn there.
            var referenceEmpty = 0, differs = 0
            for index in 0..<physical.pixels {
                let a = reference.depth[index] == 1, b = landed.depth[index] == 1
                if a { referenceEmpty += 1 }
                if a != b { differs += 1 }
            }
            // The boundary is resolved to one low-res texel: at most that many
            // physical pixels along the viewport's outline may differ.
            let outline = 2 * (physical.width + physical.height)
            let allowed = outline * Int(result.plan.factor.max().rounded(.up))
            print("Foveated upscale viewport [eye \(eye)]: \(referenceEmpty) px outside the viewport in the direct render, "
                + "coverage differs on \(differs) (allowed \(allowed))")
            #expect(referenceEmpty > physical.pixels / 100, "The viewport should leave part of the region empty")
            #expect(differs <= allowed)
            Self.expectRegistered(Self.registration(landed, reference), "viewport inside screen, eye \(eye)")
        }
    }

    /// Renders one low-resolution frame and compares, for every texel shaded
    /// for each eye (margin included), whether the Metal code discarded it
    /// with `FoveatedUpscale.shaderSample`, the CPU statement of the same rule.
    ///
    /// A discarded fragment leaves the depth clear of 1; a kept one writes
    /// its hit, or about 0 for a miss.
    ///
    /// `exactTables`: the frame's tables are replaced by screen = 2 · physical,
    /// which a float lerp reproduces without rounding, so GPU and CPU must
    /// agree on every texel, including one whose screen coordinate EQUALS a
    /// viewport edge. (No Metal map gives such a table: a uniform half-rate
    /// one has a slope of 1.9688.) With the map's own tables a texel within
    /// a thousandth of a pixel of an edge may go either way (the GPU may fuse
    /// the multiply and add) and is left out.
    private func fillRule(_ rig: Rig, map: MTLRasterizationRateMap, exactTables: Bool, label: String,
                          viewports: (FoveatedUpscale.Size) -> MTLViewport) async throws
        -> [(mismatches: Int, kept: Int, discarded: Int, onEdge: Int, shaded: FoveatedUpscale.Size)] {
        let physical = (0..<2).map { Size(map.physicalSize(layer: $0)) }
        let inputs = try rig.inputs(map: map, scale: 0.5, viewports: physical.map(viewports))
        let (plan, entry) = try rig.plan(inputs, spatial: false)
        try #require(plan.factor == SIMD2(2, 2))
        let bindings = try await rig.renderUpscaled(plan: plan, entry: entry, inputs: inputs, eyes: rig.eyes(),
                                                    sceneClear: rig.clear(passthrough: false)) { bindings in
            guard exactTables else { return }
            for layout in bindings.layouts {
                for axis in 0..<2 {
                    for knot in 0..<Int(layout.count[axis]) {
                        bindings.tables[Int(layout.offset[axis]) + knot] = Float(knot) * layout.step[axis] * 2
                    }
                }
            }
        }
        let tables = UnsafeBufferPointer(bindings.tables)
        var result: [(mismatches: Int, kept: Int, discarded: Int, onEdge: Int, shaded: FoveatedUpscale.Size)] = []
        for eye in 0..<2 {
            let shaded = plan.eyes[eye].shadedSize
            let depth = try await rig.scene.readDepth(entry.lowDepth, slice: eye, width: shaded.width,
                                                      height: shaded.height)
            let params = bindings.eyes[eye]
            let limit = params.viewportOrigin + params.viewportSize
            var mismatches = 0, kept = 0, discarded = 0, onEdge = 0, skipped = 0
            for y in 0..<shaded.height {
                for x in 0..<shaded.width {
                    let sample = FoveatedUpscale.shaderSample(params, lut: tables,
                                                              position: SIMD2(Float(x) + 0.5, Float(y) + 0.5))
                    let toEdge = simd_reduce_min(simd_min(simd_abs(sample.screen - params.viewportOrigin),
                                                          simd_abs(sample.screen - limit)))
                    if toEdge == 0 { onEdge += 1 }
                    if !exactTables, toEdge < 1e-3 { skipped += 1; continue }
                    let wasDiscarded = depth[y * shaded.width + x] == 1
                    if wasDiscarded { discarded += 1 } else { kept += 1 }
                    if wasDiscarded != sample.outside { mismatches += 1 }
                }
            }
            print("Foveated upscale fill rule [\(label), eye \(eye)]: \(shaded.width)x\(shaded.height) texels shaded, "
                + "\(kept) kept, \(discarded) discarded, \(onEdge) exactly on a viewport edge, \(skipped) left out, "
                + "\(mismatches) differ from the CPU rule")
            result.append((mismatches, kept, discarded, onEdge, shaded))
        }
        return result
    }

    /// The Swift tests of the viewport rule (`outsideViewport`) exercise
    /// `shaderSample`; this pins the Metal function to it. Landed coverage
    /// (`viewportInsideScreen`) allows thousands of pixels along the outline
    /// and cannot tell `>=` from `>`, which is one whole column or row.
    @Test("The shader discards exactly the texels the CPU rule puts outside the viewport: edges on a sample, the screen's far edge, a foveated map")
    func viewportFillRule() async throws {
        guard let rig = try await Self.rig(.rgba16Float) else { return }
        // With the exact tables, texel i decodes to physical 2i + 1 and
        // screen 4i + 2, and a texel clamped to P to screen 2P.
        let half = [Float](repeating: 0.5, count: 2)
        let uniform = try rig.scene.rateMap(layers: [(half, half), (half, half)])

        // Every viewport edge on a decoded sample (4i + 2). The near edges
        // include their texel, the far edges exclude theirs, and the margin
        // (clamped to 2P, beyond the viewport) is discarded.
        let edges = try await fillRule(rig, map: uniform, exactTables: true, label: "viewport edges on samples") { _ in
            MTLViewport(originX: 42, originY: 26, width: 760, height: 736, znear: 0, zfar: 1)
        }
        for eye in edges {
            #expect(eye.mismatches == 0)
            #expect(eye.kept == (760 / 4) * (736 / 4), "Texels 10...199 by 6...189: the near edges' texels and not the far edges'")
            #expect(eye.discarded == eye.shaded.pixels - eye.kept)
            // The near and far column and the near and far row.
            #expect(eye.onEdge == 2 * eye.shaded.width + 2 * eye.shaded.height - 4)
        }

        // The viewport ends where the tables do: the margin texels, clamped
        // to that edge, belong to the frame and nothing is discarded.
        let whole = try await fillRule(rig, map: uniform, exactTables: true, label: "viewport to the last sample") {
            MTLViewport(originX: 0, originY: 0, width: Double(2 * $0.width), height: Double(2 * $0.height), znear: 0, zfar: 1)
        }
        for eye in whole {
            #expect(eye.mismatches == 0 && eye.discarded == 0)
            #expect(eye.kept == eye.shaded.pixels)
            // Two columns and two rows of margin map exactly onto the far edge.
            #expect(eye.onEdge == 2 * eye.shaded.width + 2 * eye.shaded.height - 4)
        }

        // The suite's foveated map with its own tables, viewports inside the screen.
        let foveated = try await fillRule(rig, map: try rig.map(quality: Self.fullQuality), exactTables: false,
                                          label: "foveated map") { _ in
            MTLViewport(originX: 40, originY: 24, width: 900, height: 940, znear: 0, zfar: 1)
        }
        for eye in foveated {
            #expect(eye.mismatches == 0)
            #expect(eye.kept > 10_000 && eye.discarded > 1_000)
        }
    }

    // MARK: - Entries

    /// The scalers' output for one frame, cropped to each eye's physical
    /// region, next to the output of a scaler whose input texture is exactly
    /// the content size and holds the same texels (so it clamps at the
    /// content's edge where the entry's scaler reads on into the margin).
    ///
    /// `margin` replaces the number of texels shaded beyond each eye's content.
    private func scalerOutputs(_ rig: Rig, outputSize: Size?, margin: Int? = nil) async throws
        -> (entry: [StereoSceneImage], exactSize: [StereoSceneImage]) {
        let format = rig.format
        let map = try rig.map(quality: Self.fullQuality)
        let inputs = try rig.inputs(map: map, scale: 0.67)
        var (plan, entry) = try rig.plan(inputs, outputSize: outputSize)
        try #require(plan.path == .spatial)
        let key = entry.key
        let content = key.contentSize, output = key.outputSize, low = key.lowResolutionSize
        if let margin {
            for eye in plan.eyes.indices {
                let shaded = plan.eyes[eye].contentSize
                plan.eyes[eye].shadedSize = Size(width: min(low.width, shaded.width + margin),
                                                 height: min(low.height, shaded.height + margin))
            }
        }

        let descriptor = MTLFXSpatialScalerDescriptor()
        descriptor.inputWidth = content.width
        descriptor.inputHeight = content.height
        descriptor.outputWidth = output.width
        descriptor.outputHeight = output.height
        descriptor.colorTextureFormat = format
        descriptor.outputTextureFormat = format
        // As the entry's own scalers: perceptual on every format (the image is stored encoded).
        descriptor.colorProcessingMode = .perceptual
        let exact = try #require(descriptor.makeSpatialScaler(device: rig.device))
        func texture(_ size: Size, _ usage: MTLTextureUsage) throws -> MTLTexture {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: size.width,
                                                                      height: size.height, mipmapped: false)
            descriptor.storageMode = .private
            descriptor.usage = usage
            return try #require(rig.device.makeTexture(descriptor: descriptor))
        }
        let exactInput = try texture(content, exact.colorTextureUsage.union([.shaderRead, .renderTarget]))
        let exactOutput = try texture(output, exact.outputTextureUsage.union([.shaderRead, .renderTarget]))

        try await rig.renderUpscaled(plan: plan, entry: entry, inputs: inputs, eyes: rig.eyes(),
                                     sceneClear: rig.clear(passthrough: false))
        var pooled: [StereoSceneImage] = [], reference: [StereoSceneImage] = []
        for eye in 0..<2 {
            try await rig.scene.run { command in
                try #require(StereoSpatialUpscaler.encode(commandBuffer: command, entry: entry))
                let blit = try #require(command.makeBlitCommandEncoder())
                blit.copy(from: entry.lowColor, sourceSlice: eye, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                          sourceSize: MTLSize(width: content.width, height: content.height, depth: 1), to: exactInput,
                          destinationSlice: 0, destinationLevel: 0, destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0))
                blit.endEncoding()
                exact.colorTexture = exactInput
                exact.inputContentWidth = content.width
                exact.inputContentHeight = content.height
                exact.outputTexture = exactOutput
                exact.encode(commandBuffer: command)
            }
            let physical = inputs.eyes[eye].physicalSize
            pooled.append(try await rig.scene.readColor(try #require(entry.output), slice: eye, width: physical.width,
                                                        height: physical.height))
            reference.append(try await rig.scene.readColor(exactOutput, slice: 0, width: physical.width,
                                                           height: physical.height))
        }
        return (pooled, reference)
    }

    /// Largest colour difference per eye, leaving out `band` pixels at the
    /// right and bottom of each image.
    private static func largestDifference(_ a: [StereoSceneImage], _ b: [StereoSceneImage], band: Int = 0) -> [Float] {
        zip(a, b).map { a, b in
            var worst: Float = 0
            for y in 0..<(a.height - band) {
                for x in 0..<(a.width - band) {
                    let delta = simd_abs(a[x, y] - b[x, y])
                    worst = max(worst, delta.x, delta.y, delta.z)
                }
            }
            return worst
        }
    }

    @Test("The entry's content-region scaler equals an exact-size scaler, and reads exactly two texels of margin",
          arguments: formats)
    func contentRegionScaler(format: MTLPixelFormat) async throws {
        guard let rig = try await Self.rig(format) else { return }
        try #require(MTLFXSpatialScalerDescriptor.supportsDevice(rig.device),
                     "MetalFX spatial scaling is unavailable on this Mac")
        let tolerance: Float = format == .rgba16Float ? 1e-3 : 1.0 / 255

        // The planner's own bucket: the physical region ends well inside the
        // output, and the two scalers agree over all of it.
        let bucket = try await scalerOutputs(rig, outputSize: nil)
        let inBucket = Self.largestDifference(bucket.entry, bucket.exactSize)
        print("Foveated upscale scaler [\(Self.name(format)), bucket output]: max difference from an exact-size "
            + "scaler inside P, per eye: \(inBucket)")
        #expect(inBucket.allSatisfy { $0 <= tolerance })

        // The largest physical size as the output size: that eye ends exactly
        // at the content's edge, where the scaler's kernel reaches the margin.
        let map = try rig.map(quality: Self.fullQuality)
        let maximum = Size(width: max(map.physicalSize(layer: 0).width, map.physicalSize(layer: 1).width),
                           height: max(map.physicalSize(layer: 0).height, map.physicalSize(layer: 1).height))
        let edge = try await scalerOutputs(rig, outputSize: maximum)
        // Away from the edge the scalers still agree. At it they need not:
        // the exact-size scaler repeats the last texel, the margin holds the
        // scene at the region's very edge, half a texel further out.
        let interior = Self.largestDifference(edge.entry, edge.exactSize, band: 8)
        // Shading the whole pad changes nothing: two texels is all the scaler reads.
        let whole = try await scalerOutputs(rig, outputSize: maximum, margin: FoveatedUpscale.pad)
        let wholeDifference = Self.largestDifference(edge.entry, whole.entry)
        // Negative controls: one texel, or none, is not enough.
        let one = try await scalerOutputs(rig, outputSize: maximum, margin: 1)
        let none = try await scalerOutputs(rig, outputSize: maximum, margin: 0)
        let oneDifference = Self.largestDifference(one.entry, whole.entry)
        let noneDifference = Self.largestDifference(none.entry, whole.entry)
        print("Foveated upscale scaler [\(Self.name(format)), output \(maximum.width)x\(maximum.height) = largest P]: "
            + "max difference per eye, from an exact-size scaler 8 px inside the far edges \(interior); margin 2 vs 4 "
            + "texels \(wholeDifference); margin 1 vs 4 \(oneDifference); margin 0 vs 4 \(noneDifference)")
        #expect(interior.allSatisfy { $0 <= tolerance })
        #expect(wholeDifference.allSatisfy { $0 <= tolerance })
        #expect(oneDifference.allSatisfy { $0 > 10 * tolerance })
        #expect(noneDifference.allSatisfy { $0 > 10 * tolerance })
    }

    @Test("The pool builds a requested entry off the calling thread and reports it ready before a deadline")
    func asyncPrepare() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let queue = DispatchQueue(label: "com.polinate.threshold.tests.upscale-build")
        let upscaler = StereoSpatialUpscaler(device: device, buildQueue: queue)
        let key = Self.poolKey, superseded = Self.otherPoolKey
        #expect(upscaler.readyEntries.isEmpty)
        #expect(upscaler.building == nil)
        // Latest wins: a key superseded before its build started never enters
        // the pool. The build queue is held until both requests are in, so
        // that is the order on every run; a superseded build that has already
        // started is discarded when it finishes, which this does not reach.
        queue.suspend()
        #expect(upscaler.request(superseded))
        #expect(upscaler.request(key))
        #expect(upscaler.building == key)
        queue.resume()
        let deadline = ContinuousClock.now + .seconds(20)
        while upscaler.entry(for: key) == nil || upscaler.building != nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        let entry = try #require(upscaler.entry(for: key), "The entry was not ready within 20 s")
        #expect(upscaler.building == nil)
        #expect(upscaler.readyEntries == [entry.readyEntry])
        #expect(Size(width: entry.lowColor.width, height: entry.lowColor.height) == key.lowResolutionSize)
        #expect(entry.lowColor.arrayLength == 2 && entry.lowDepth.arrayLength == 2)
        #expect(entry.lowColor.storageMode == .private)
        if StereoSpatialUpscaler.supportsSpatialScaling(device: device) {
            #expect(entry.hasScalers)
            let output = try #require(entry.output)
            #expect(Size(width: output.width, height: output.height) == key.outputSize)
            #expect(output.storageMode == .private)
        } else {
            #if arch(arm64)
            Issue.record("MetalFX spatial scaling is unavailable on an Apple-silicon Mac")
            #endif
        }

        // The planner's instructions are carried out: the frame keeps its
        // entry, evictions leave the pool, a ready key is not rebuilt.
        var plan = FoveatedUpscale.FramePlan(path: .basic, ineligibility: nil, entry: key,
                                             factorNumerator: key.outputSize, factorDenominator: key.contentSize,
                                             eyes: [], transient: false, pathChanged: false, wantedEntry: key,
                                             buildRequest: key, evictions: [])
        var applied = upscaler.apply(plan)
        #expect(applied.entry === entry && !applied.buildRefused)
        #expect(upscaler.building == nil)
        plan.buildRequest = nil
        plan.evictions = [key]
        applied = upscaler.apply(plan)
        #expect(applied.entry === entry, "The frame that evicts an entry still renders through it")
        #expect(upscaler.readyEntries.isEmpty)

        // A key too small for a scaler still gives a usable, bilinear-only entry.
        let small = FoveatedUpscale.entryKey(outputSize: Size(width: 128, height: 128), scale: 0.5,
                                             colorFormat: .bgra8Unorm_srgb, depthFormat: .depth32Float, viewCount: 2)
        let basicOnly = try StereoSpatialUpscaler.makeEntry(device: device, key: small)
        #expect(!basicOnly.hasScalers && basicOnly.output == nil)
        let commandQueue = try #require(device.makeCommandQueue())
        let command = try #require(commandQueue.makeCommandBuffer())
        #expect(!StereoSpatialUpscaler.encode(commandBuffer: command, entry: basicOnly))
    }

    static let poolKey = FoveatedUpscale.entryKey(outputSize: Size(width: 768, height: 640), scale: 0.67,
                                                  colorFormat: .rgba16Float, depthFormat: .depth32Float, viewCount: 2)
    static let otherPoolKey = FoveatedUpscale.entryKey(outputSize: Size(width: 896, height: 768), scale: 0.67,
                                                       colorFormat: .rgba16Float, depthFormat: .depth32Float,
                                                       viewCount: 2)

    /// Returns once everything submitted to the pool's build queue so far has run.
    private static func drained(_ queue: DispatchQueue) async {
        await withCheckedContinuation { continuation in queue.async { continuation.resume() } }
    }

    /// The plan of a frame with the setting off, made by the planner from what the pool reports.
    private static func offPlan(_ upscaler: StereoSpatialUpscaler) -> FoveatedUpscale.FramePlan {
        var state = FoveatedUpscale.PlannerState()
        let inputs = FoveatedUpscale.Inputs(textureSize: textureSize, eyes: [], scale: 1, layered: true,
                                            colorFormat: .rgba16Float, depthFormat: .depth32Float)
        let plan = FoveatedUpscale.planFrame(inputs: inputs, ready: upscaler.readyEntries, building: upscaler.building,
                                             state: &state)
        #expect(plan.ineligibility == .scaleOff)
        return plan
    }

    @Test("A key whose build failed is refused for the retry delay, then built again; it is not refused for the session")
    func failedBuildIsRetried() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let queue = DispatchQueue(label: "com.polinate.threshold.tests.upscale-retry")
        let clock = Mutex<UInt64>(1_000_000_000)
        let upscaler = StereoSpatialUpscaler(device: device, buildQueue: queue, failureRetrySeconds: 5,
                                             uptimeNanoseconds: { clock.withLock { $0 } })
        // A key no texture can be made for stands in for an allocation that
        // fails: both leave `build` by throwing.
        var failing = Self.poolKey
        failing.colorFormat = .invalid
        func plan(_ key: FoveatedUpscale.EntryKey) -> FoveatedUpscale.FramePlan {
            .init(path: .direct, ineligibility: nil, entry: nil, factorNumerator: key.outputSize,
                  factorDenominator: key.contentSize, eyes: [], transient: true, pathChanged: false,
                  wantedEntry: key, buildRequest: key, evictions: [])
        }
        func settle() async throws {
            let deadline = ContinuousClock.now + .seconds(20)
            while upscaler.building != nil {
                try #require(ContinuousClock.now < deadline, "the build did not end within 20 s")
                try await Task.sleep(for: .milliseconds(5))
            }
            queue.sync {}
        }
        // The first request is taken and fails.
        #expect(!upscaler.apply(plan(failing)).buildRefused)
        try await settle()
        #expect(upscaler.readyEntries.isEmpty)
        // Asked again every frame, as the planner does: refused, nothing queued.
        for _ in 0..<3 {
            #expect(upscaler.apply(plan(failing)).buildRefused)
            #expect(upscaler.building == nil)
        }
        #expect(!upscaler.request(failing))
        clock.withLock { $0 += 4_999_999_999 }
        #expect(upscaler.apply(plan(failing)).buildRefused, "one nanosecond short of the delay")
        // The delay has passed: the same request is taken again...
        clock.withLock { $0 += 1 }
        #expect(!upscaler.apply(plan(failing)).buildRefused)
        try await settle()
        // ...and, failing again, is refused for a full delay from that failure.
        #expect(upscaler.apply(plan(failing)).buildRefused)
        clock.withLock { $0 += 4_999_999_999 }
        #expect(upscaler.apply(plan(failing)).buildRefused)
        // A clock that steps backwards never reads as time passed.
        clock.withLock { $0 = 0 }
        #expect(upscaler.apply(plan(failing)).buildRefused)

        // A failed key holds no other key back, and stays remembered beside
        // the entry that was built; `removeAll` forgets it.
        let key = Self.poolKey
        #expect(!upscaler.apply(plan(key)).buildRefused)
        let deadline = ContinuousClock.now + .seconds(20)
        while upscaler.entry(for: key) == nil {
            try #require(ContinuousClock.now < deadline, "the entry was not built within 20 s")
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(!upscaler.request(failing))
        upscaler.removeAll()
        #expect(upscaler.request(failing))
        try await settle()
    }

    @Test("Turning the setting off calls off the build on its way; nothing is published into the emptied pool")
    func offCancelsBuild() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let key = Self.poolKey
        func pool() -> (StereoSpatialUpscaler, DispatchQueue) {
            let queue = DispatchQueue(label: "com.polinate.threshold.tests.upscale-build")
            return (StereoSpatialUpscaler(device: device, buildQueue: queue), queue)
        }

        // Queued, not started: the off plan has nothing to evict, the pool is
        // empty as far as the planner knows, and must stay so.
        var (upscaler, queue) = pool()
        queue.suspend()
        #expect(upscaler.request(key))
        var plan = Self.offPlan(upscaler)
        #expect(plan.evictions.isEmpty)
        _ = upscaler.apply(plan)
        #expect(upscaler.building == nil)
        queue.resume()
        await Self.drained(queue)
        #expect(upscaler.readyEntries.isEmpty && upscaler.building == nil)
        // Asked for again, it is built as usual.
        #expect(upscaler.request(key))
        await Self.drained(queue)
        #expect(upscaler.readyEntries.map(\.key) == [key])

        // Any other reason for a direct frame can clear on the next one: the build goes on.
        (upscaler, queue) = pool()
        queue.suspend()
        #expect(upscaler.request(key))
        plan.ineligibility = .missingRateMap
        _ = upscaler.apply(plan)
        #expect(upscaler.building == key)
        queue.resume()
        await Self.drained(queue)
        #expect(upscaler.readyEntries.map(\.key) == [key])

        // In progress: the off plan arrives at some point of the build. Two
        // frames are planned and applied, as a renderer that keeps planning
        // does; an entry published just before the first is evicted by the
        // second, one still being built is dropped when it finishes. Which
        // of the two a given delay meets is up to the scheduler; the pool
        // must end empty either way.
        for microseconds in [0, 50, 200, 500, 1_000, 3_000, 10_000] {
            (upscaler, queue) = pool()
            #expect(upscaler.request(key))
            let start = ContinuousClock.now
            while ContinuousClock.now - start < .microseconds(microseconds) {}
            for _ in 0..<2 { _ = upscaler.apply(Self.offPlan(upscaler)) }
            await Self.drained(queue)
            #expect(upscaler.readyEntries.isEmpty && upscaler.building == nil,
                    "An entry was left in the pool by an off plan \(microseconds) µs into its build")
        }
    }

    @Test("Publishing a build keeps the pool within its byte budget, except for the entry frames are rendering through")
    func publishBudget() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let first = Self.poolKey, second = Self.otherPoolKey
        let both = first.estimatedBytes + second.estimatedBytes
        func pool(budget: Int) -> (StereoSpatialUpscaler, DispatchQueue) {
            let queue = DispatchQueue(label: "com.polinate.threshold.tests.upscale-build")
            return (StereoSpatialUpscaler(device: device, buildQueue: queue, memoryBudgetBytes: budget), queue)
        }
        func build(_ upscaler: StereoSpatialUpscaler, _ queue: DispatchQueue, serveFirst: Bool) async -> [FoveatedUpscale.EntryKey] {
            #expect(upscaler.request(first))
            await Self.drained(queue)
            if serveFirst {
                let plan = FoveatedUpscale.FramePlan(path: .basic, ineligibility: nil, entry: first,
                                                     factorNumerator: first.outputSize, factorDenominator: first.contentSize,
                                                     eyes: [], transient: false, pathChanged: false, wantedEntry: second,
                                                     buildRequest: nil, evictions: [])
                #expect(upscaler.apply(plan).entry?.key == first)
            }
            #expect(upscaler.request(second))
            await Self.drained(queue)
            return upscaler.readyEntries.map(\.key)
        }
        // Room for both: both stay.
        var (upscaler, queue) = pool(budget: both)
        #expect(await build(upscaler, queue, serveFirst: false) == [first, second])
        // One byte short: the older entry, which no frame is using, goes.
        (upscaler, queue) = pool(budget: both - 1)
        #expect(await build(upscaler, queue, serveFirst: false) == [second])
        // …unless frames are rendering through it: it stays until the next
        // plan selects the new entry, and the two exceed the budget meanwhile.
        (upscaler, queue) = pool(budget: both - 1)
        #expect(await build(upscaler, queue, serveFirst: true) == [first, second])
    }

    // MARK: - The old bug

    /// Rewrites the frame's tables as the old upscaler saw the world: the
    /// rendered region is the whole texture, mapped evenly onto the screen.
    private static func tablesFromTextureSize(screen: Int) -> (FoveatedUpscale.FrameBindings, FoveatedUpscale.FramePlan) -> Void {
        { bindings, _ in
            let tables = bindings.tables
            for layout in bindings.layouts {
                for axis in 0..<2 {
                    let extent = Float(axis == 0 ? textureSize.width : textureSize.height)
                    for knot in 0..<Int(layout.count[axis]) {
                        tables[Int(layout.offset[axis]) + knot] = Float(knot) * layout.step[axis] / extent * Float(screen)
                    }
                }
            }
        }
    }

    @Test("Old-bug guard: mapping by texture size instead of the rate map's physical size fails registration")
    func textureSizedMappingFails() async throws {
        guard let rig = try await Self.rig(.bgra8Unorm_srgb) else { return }
        let map = try rig.map(quality: Self.reducedQuality)
        let inputs = try rig.inputs(map: map, scale: 0.67)
        let eyes = rig.eyes()
        let clear = rig.clear(passthrough: false)
        let reference = try rig.drawable(), right = try rig.drawable(), wrong = try rig.drawable()
        try await rig.renderReference(map: map, eyes: eyes, into: reference, clearColor: clear)
        let (plan, entry) = try rig.plan(inputs, spatial: false)
        try await rig.renderUpscaled(plan: plan, entry: entry, inputs: inputs, eyes: eyes, sceneClear: clear,
                                     landings: [.init(plan: plan, drawable: right, clearColor: clear)])
        let mutate = Self.tablesFromTextureSize(screen: rig.scene.screenSize)
        try await rig.renderUpscaled(plan: plan, entry: entry, inputs: inputs, eyes: eyes, sceneClear: clear,
                                     landings: [.init(plan: plan, drawable: wrong, clearColor: clear)]) {
            mutate($0, plan)
        }
        let referenceImages = try await rig.read(reference, inputs: inputs)
        let rightImages = try await rig.read(right, inputs: inputs)
        let wrongImages = try await rig.read(wrong, inputs: inputs)
        for eye in 0..<2 {
            let good = Self.registration(rightImages[eye], referenceImages[eye])
            // The wrong mapping is a stretch, not a translation: judged tile by tile.
            let bad = Registration(reference: referenceImages[eye].color, test: wrongImages[eye].color).worstTile()
            let goodPSNR = Self.psnr(rightImages[eye].color, referenceImages[eye].color)
            let badPSNR = Self.psnr(wrongImages[eye].color, referenceImages[eye].color)
            print("Foveated upscale old-bug guard [eye \(eye)]: rate-map mapping shift \(Self.format(good.x)), "
                + "\(Self.format(good.y)) px, \(Self.format(goodPSNR)) dB; texture-size mapping worst tile shift "
                + "\(Self.format(bad.x)), \(Self.format(bad.y)) px, \(Self.format(badPSNR)) dB")
            Self.expectRegistered(good, "rate-map mapping, eye \(eye)")
            #expect(bad.x > Self.tileRegistrationLimit || bad.y > Self.tileRegistrationLimit,
                    "The mapping the old upscaler used must not pass")
            #expect(badPSNR < goodPSNR - 3)
        }
    }
}
#endif
