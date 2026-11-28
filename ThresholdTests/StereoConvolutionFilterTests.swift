import Metal
import Testing
@testable import Threshold

/// Runs the Vision Pro output convolution (`stereoConvolutionVertex` /
/// `stereoConvolutionFragment`) offscreen on the Mac GPU through a synthetic,
/// non-uniform two-layer rasterization rate map, laid out as the compositor's
/// layered drawable: both eyes in one 2D array at the drawable's full size, the
/// scene's foveated physical pixels in the top-left of each slice.
@Suite("Vision Pro stereo convolution", .serialized)
struct StereoConvolutionFilterTests {
    private static let screen = 256
    /// Physical texels per screen pixel across the outer zones.
    private static let edgeRate: Float = 0.25
    private static let poison: Float = 1000
    private static let sentinel: Float = -1
    private static let sharpen = ConvolutionEffect(enabled: true, strength: 1, kernelSize: 3,
                                                   kernelText: ConvolutionEffect.defaultKernelText)

    private final class Fixture {
        let device: MTLDevice
        let queue: MTLCommandQueue
        let rateMap: MTLRasterizationRateMap
        let format: MTLPixelFormat
        let pipeline: MTLRenderPipelineState
        let filter = StereoConvolutionFilter()
        let source: MTLTexture
        let destination: MTLTexture
        let eyes: [StereoConvolutionFilter.Eye]

        /// nil when this GPU cannot run the compositor path (no rate maps or
        /// layered viewports), as on Intel Macs.
        init?(format: MTLPixelFormat = .rgba16Float) throws {
            guard let device = MTLCreateSystemDefaultDevice(),
                  device.supportsRasterizationRateMap(layerCount: 2),
                  device.supportsFamily(.apple5),
                  format != .rgba32Float || device.supports32BitFloatFiltering,
                  let queue = device.makeCommandQueue() else { return nil }
            self.device = device
            self.queue = queue
            self.format = format
            pipeline = try StereoConvolutionFilter.buildPipeline(device: device, format: format)

            // Layer 0: full rate in the middle, `edgeRate` across the outer
            // quarters. Layer 1: the fovea on the left, so a decoder that
            // ignored the layer index would place the right eye's taps wrongly.
            let edge = StereoConvolutionFilterTests.edgeRate
            let mid = (edge + 1) / 2
            let centred: [Float] = [edge, edge, mid, 1, 1, mid, edge, edge]
            let left: [Float] = [1, 1, mid, edge, edge, edge, edge, edge]
            let layers = [MTLRasterizationRateLayerDescriptor(horizontal: centred, vertical: centred),
                          MTLRasterizationRateLayerDescriptor(horizontal: left, vertical: centred)]
            let size = StereoConvolutionFilterTests.screen
            let descriptor = MTLRasterizationRateMapDescriptor(
                screenSize: MTLSize(width: size, height: size, depth: 0), layers: layers)
            guard let rateMap = device.makeRasterizationRateMap(descriptor: descriptor) else { return nil }
            self.rateMap = rateMap

            // Drawable-sized (screen-sized) like the renderer's source, so the
            // physical region is a corner of each slice with an unwritten tail.
            let texture = MTLTextureDescriptor()
            texture.textureType = .type2DArray
            texture.pixelFormat = format
            texture.width = size
            texture.height = size
            texture.arrayLength = 2
            texture.storageMode = .shared
            texture.usage = [.shaderRead, .renderTarget]
            guard let source = device.makeTexture(descriptor: texture),
                  let destination = device.makeTexture(descriptor: texture) else { return nil }
            self.source = source
            self.destination = destination

            let viewport = MTLViewport(originX: 0, originY: 0, width: Double(size), height: Double(size),
                                       znear: 0, zfar: 1)
            var eyes: [StereoConvolutionFilter.Eye] = []
            for eye in 0..<2 {
                guard let regions = StereoConvolutionFilter.regions(
                    viewport: viewport, rateMap: rateMap, layer: eye,
                    textureSize: MTLSize(width: size, height: size, depth: 1)) else { return nil }
                eyes.append(.init(sourceSlice: eye, destinationSlice: eye, written: regions.written,
                                  output: regions.output, rateMap: rateMap, rateMapLayer: eye))
            }
            self.eyes = eyes
        }

        /// Screen position of a physical texel centre.
        func screen(_ x: Int, _ y: Int, eye: Int) -> SIMD2<Float> {
            let point = rateMap.screenCoordinates(
                physicalCoordinates: MTLCoordinate2D(x: Float(x) + 0.5, y: Float(y) + 0.5), layer: eye)
            return SIMD2(point.x, point.y)
        }

        /// Fills each slice: `value(screen position, eye)` inside the eye's
        /// written region, `poison` everywhere else. The destination starts as
        /// `sentinel`.
        func fill(_ value: (SIMD2<Float>, Int) -> Float) {
            let size = source.width
            for eye in 0..<2 {
                let written = eyes[eye].written
                var pixels = [Float](repeating: StereoConvolutionFilterTests.poison, count: size * size * 4)
                for y in written.origin.y..<(written.origin.y + written.size.height) {
                    for x in written.origin.x..<(written.origin.x + written.size.width) {
                        let v = value(screen(x, y, eye: eye), eye)
                        let i = (y * size + x) * 4
                        pixels[i] = v
                        pixels[i + 1] = v * 0.5
                        pixels[i + 2] = 0.25
                        // Passthrough coverage varies so a filtered alpha shows.
                        pixels[i + 3] = Float((x + y) % 2)
                    }
                }
                write(pixels, to: source, slice: eye)
                write([Float](repeating: StereoConvolutionFilterTests.sentinel, count: size * size * 4),
                      to: destination, slice: eye)
            }
        }

        private func write(_ pixels: [Float], to texture: MTLTexture, slice: Int) {
            let size = texture.width
            let region = MTLRegionMake2D(0, 0, size, size)
            if texture.pixelFormat == .rgba32Float {
                pixels.withUnsafeBytes {
                    texture.replace(region: region, mipmapLevel: 0, slice: slice, withBytes: $0.baseAddress!,
                                    bytesPerRow: size * 16, bytesPerImage: size * size * 16)
                }
            } else {
                let half = pixels.map { Float16($0) }
                half.withUnsafeBytes {
                    texture.replace(region: region, mipmapLevel: 0, slice: slice, withBytes: $0.baseAddress!,
                                    bytesPerRow: size * 8, bytesPerImage: size * size * 8)
                }
            }
        }

        func read(_ texture: MTLTexture, slice: Int) -> [Float] {
            let size = texture.width
            let region = MTLRegionMake2D(0, 0, size, size)
            if texture.pixelFormat == .rgba32Float {
                var pixels = [Float](repeating: 0, count: size * size * 4)
                pixels.withUnsafeMutableBytes {
                    texture.getBytes($0.baseAddress!, bytesPerRow: size * 16, bytesPerImage: size * size * 16,
                                     from: region, mipmapLevel: 0, slice: slice)
                }
                return pixels
            }
            var half = [Float16](repeating: 0, count: size * size * 4)
            half.withUnsafeMutableBytes {
                texture.getBytes($0.baseAddress!, bytesPerRow: size * 8, bytesPerImage: size * size * 8,
                                 from: region, mipmapLevel: 0, slice: slice)
            }
            return half.map { Float($0) }
        }

        /// Runs the filter; returns (source, output) per eye.
        func run(_ effect: ConvolutionEffect,
                 sampling: StereoConvolutionFilter.Sampling = .screen) async throws -> [(input: [Float], output: [Float])] {
            let prepared = try #require(filter.prepare(effect, sampling: sampling))
            let command = try #require(queue.makeCommandBuffer())
            try #require(filter.encode(commandBuffer: command, source: source,
                                       outputs: [.init(destination: destination, eyes: eyes)],
                                       effect: prepared, pipeline: pipeline, frameSlot: 1, frameSlotCount: 2,
                                       clearColor: MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)))
            command.commit()
            await command.completed()
            try #require(command.status == .completed)
            #expect(command.error == nil)
            return (0..<2).map { (read(source, slice: $0), read(destination, slice: $0)) }
        }

        func contains(_ region: MTLRegion, _ x: Int, _ y: Int) -> Bool {
            x >= region.origin.x && x < region.origin.x + region.size.width
                && y >= region.origin.y && y < region.origin.y + region.size.height
        }

        /// Every texel of each eye's output region, with its index into the readback.
        func forEachOutputTexel(_ body: (_ eye: Int, _ x: Int, _ y: Int, _ index: Int) -> Void) {
            let size = source.width
            for eye in 0..<2 {
                let output = eyes[eye].output
                for y in output.origin.y..<(output.origin.y + output.size.height) {
                    for x in output.origin.x..<(output.origin.x + output.size.width) {
                        body(eye, x, y, (y * size + x) * 4)
                    }
                }
            }
        }
    }

    @Test("Regions: written is the rate map's image of the viewport, output covers the layer's physical size")
    func regionsFollowTheRateMap() throws {
        guard let fixture = try Fixture() else { return }
        for eye in 0..<2 {
            let physical = fixture.rateMap.physicalSize(layer: eye)
            let extent = fixture.rateMap.physicalCoordinates(
                screenCoordinates: MTLCoordinate2D(x: Float(Self.screen), y: Float(Self.screen)), layer: eye)
            let written = fixture.eyes[eye].written
            let output = fixture.eyes[eye].output
            #expect(written.origin.x == 0 && written.origin.y == 0)
            #expect(written.size.width == Int(extent.x.rounded(.down)))
            #expect(written.size.height == Int(extent.y.rounded(.down)))
            #expect(output.origin.x == 0 && output.origin.y == 0)
            #expect(output.size.width == physical.width && output.size.height == physical.height)
            // Foveation really is non-uniform: far fewer texels than pixels.
            #expect(written.size.width < Self.screen * 3 / 4)
        }
        // Unfoveated: the viewport is already physical.
        let flat = try #require(StereoConvolutionFilter.regions(
            viewport: MTLViewport(originX: 4, originY: 2, width: 30, height: 20, znear: 0, zfar: 1),
            rateMap: nil, layer: 0, textureSize: MTLSize(width: 32, height: 64, depth: 1)))
        #expect(flat.written.origin.x == 4 && flat.written.size.width == 28)
        #expect(flat.written.origin.y == 2 && flat.written.size.height == 20)
        #expect(flat.output.size.width == flat.written.size.width)
    }

    @Test("Sharpen kernels are bounded; other kernels and the physical A/B mode keep their response")
    func boundSelection() {
        let filter = StereoConvolutionFilter()
        func bounded(_ text: String, size: Int = 3, sampling: StereoConvolutionFilter.Sampling = .screen) -> Bool? {
            let effect = ConvolutionEffect(enabled: true, strength: 1, kernelSize: size, kernelText: text)
            return filter.prepare(effect, sampling: sampling)?.isBounded
        }
        #expect(bounded(ConvolutionEffect.defaultKernelText) == true)
        #expect(bounded(ConvolutionEffect.defaultKernelText, sampling: .physical) == false)
        #expect(bounded("0 0 0 0 0 0 -1 -1 -1 0 0 -1 9 -1 0 0 -1 -1 -1 0 0 0 0 0 0", size: 5) == true)
        #expect(bounded("-1 -1 -1 -1 8 -1 -1 -1 -1") == false)   // edge detect: sums to 0
        #expect(bounded("-2 -1 0 -1 1 1 0 1 2") == false)        // emboss: positive off-centre lobe
        #expect(bounded("0.0625 0.125 0.0625 0.125 0.25 0.125 0.0625 0.125 0.0625") == false) // blur
        #expect(bounded("2", size: 1) == false)                   // gain
    }

    @Test("A constant image stays constant and nothing outside the written region is sampled",
          arguments: [
            ConvolutionEffect.defaultKernelText,
            "1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1",
            "-1 -1 -1 -1 -1 -1 1 1 1 -1 -1 1 9 1 -1 -1 1 1 1 -1 -1 -1 -1 -1 -1",
          ])
    func constantImageNeverReadsUnwrittenTexels(kernelText: String) async throws {
        guard let fixture = try Fixture() else { return }
        let weights = kernelText.split(whereSeparator: \.isWhitespace).compactMap { Float($0) }
        let size = weights.count == 25 ? 5 : 3
        let sum = weights.reduce(0, +)
        // Normalised so a constant maps to itself; the 5×5 cases reach the
        // poisoned tail from every edge texel if a tap is not clamped.
        let text = weights.map { String($0 / sum) }.joined(separator: " ")
        fixture.fill { _, _ in 0.5 }
        let results = try await fixture.run(ConvolutionEffect(enabled: true, strength: 1, kernelSize: size,
                                                              kernelText: text))
        var worst: Float = 0
        fixture.forEachOutputTexel { eye, _, _, i in
            let output = results[eye].output
            worst = max(worst, abs(output[i] - 0.5), abs(output[i + 1] - 0.25), abs(output[i + 2] - 0.25))
        }
        #expect(worst < 0.002, "largest deviation from the constant: \(worst)")
    }

    @Test("An identity kernel is the identity, and the padding repeats the written edge")
    func identityKernel() async throws {
        guard let fixture = try Fixture() else { return }
        fixture.fill { screen, eye in sin(screen.x * 0.37) * cos(screen.y * 0.21) + 1.5 + Float(eye) }
        let results = try await fixture.run(ConvolutionEffect(enabled: true, strength: 1, kernelSize: 3,
                                                              kernelText: "0 0 0 0 1 0 0 0 0"))
        var mismatches = 0
        fixture.forEachOutputTexel { eye, x, y, i in
            let written = fixture.eyes[eye].written
            let sx = min(max(x, written.origin.x), written.origin.x + written.size.width - 1)
            let sy = min(max(y, written.origin.y), written.origin.y + written.size.height - 1)
            let j = (sy * fixture.source.width + sx) * 4
            if results[eye].output[i..<(i + 4)] != results[eye].input[j..<(j + 4)] { mismatches += 1 }
        }
        #expect(mismatches == 0)
    }

    @Test("A sharpen across an EDR step edge stays within the neighbourhood bound")
    func sharpenStepEdgeIsBounded() async throws {
        guard let fixture = try Fixture() else { return }
        let low: Float = 0.1, high: Float = 4
        // A vertical edge in screen space, crossing both fovea and periphery
        // of the left eye's map and the periphery of the right eye's.
        fixture.fill { screen, _ in screen.x < 100 ? low : high }
        let margin = (high - low) * StereoConvolutionFilter.neighbourhoodBoundExpansion
        let bounded = try await fixture.run(Self.sharpen)
        var range = (Float.infinity, -Float.infinity)
        var alphaChanged = 0
        fixture.forEachOutputTexel { eye, _, _, i in
            range = (min(range.0, bounded[eye].output[i]), max(range.1, bounded[eye].output[i]))
            if bounded[eye].output[i + 3] != bounded[eye].input[i + 3]
                && fixture.contains(fixture.eyes[eye].written, (i / 4) % fixture.source.width,
                                    (i / 4) / fixture.source.width) { alphaChanged += 1 }
        }
        #expect(range.0 >= low - margin - 0.01 && range.1 <= high + margin + 0.01,
                "bounded range \(range) against [\(low - margin), \(high + margin)]")
        #expect(alphaChanged == 0, "alpha must pass through from the centre")
        // The legacy physical response overshoots: the bound is what prevents it.
        let unbounded = try await fixture.run(Self.sharpen, sampling: .physical)
        var peak: Float = 0
        fixture.forEachOutputTexel { eye, _, _, i in peak = max(peak, unbounded[eye].output[i]) }
        #expect(peak > high + margin * 4, "physical sharpen peak \(peak)")
    }

    @Test("The kernel's footprint is constant in screen pixels across fovea and periphery")
    func footprintIsConstantInScreenPixels() async throws {
        guard let fixture = try Fixture(format: .rgba32Float) else { return }
        // A ramp in SCREEN x and a kernel that is a pure one-tap shift right:
        // the output minus the input is the tap's screen-space reach.
        let slope: Float = 1.0 / 64
        fixture.fill { screen, _ in screen.x * slope }
        let shift = ConvolutionEffect(enabled: true, strength: 1, kernelSize: 3, kernelText: "0 0 0 0 0 1 0 0 0")

        /// Measured reach, the screen spacing of one physical texel there, and
        /// whether that spacing is the same for the neighbouring texels (Metal
        /// adjusts the requested rates, so zones are read from the map itself).
        typealias Sample = (pixels: Float, texelSpacing: Float, widest: Float, uniform: Bool, screenX: Float, eye: Int)
        func reach(_ sampling: StereoConvolutionFilter.Sampling) async throws -> [Sample] {
            let results = try await fixture.run(shift, sampling: sampling)
            var samples: [Sample] = []
            for eye in 0..<2 {
                let written = fixture.eyes[eye].written
                let y = written.size.height / 2
                func spacing(_ x: Int) -> Float { fixture.screen(x + 1, y, eye: eye).x - fixture.screen(x, y, eye: eye).x }
                // Stop short of the right edge, where the tap is clamped.
                for x in (written.origin.x + 1)..<(written.origin.x + written.size.width - 6) {
                    let i = (y * fixture.source.width + x) * 4
                    let around = [spacing(x - 1), spacing(x), spacing(x + 1), spacing(x + 2)]
                    samples.append(((results[eye].output[i] - results[eye].input[i]) / slope, around[1], around.max()!,
                                    around.max()! - around.min()! < 0.01, fixture.screen(x, y, eye: eye).x, eye))
                }
            }
            return samples
        }

        let screen = try await reach(.screen)
        let fovea = screen.filter { $0.uniform && abs($0.texelSpacing - 1) < 0.01 }
        let periphery = screen.filter { $0.uniform && $0.texelSpacing > 1.5 }
        // The measured row really crosses full-rate and coarse zones.
        try #require(!fovea.isEmpty && !periphery.isEmpty)
        #expect(periphery.contains { $0.texelSpacing > 1.9 })
        for sample in fovea + periphery {
            #expect(abs(sample.pixels - 1) < 0.02, "screen-space tap: \(sample)")
        }
        // Where a tap straddles a rate change, the bilinear blend of two
        // texels a different screen distance apart is only approximately one
        // pixel away: the error is a fraction of the change in texel size,
        // never the whole coarse texel the physical footprint reaches.
        for sample in screen {
            #expect(abs(sample.pixels - 1) < 0.5 * (sample.widest - 1) + 0.02,
                    "screen-space tap at a rate change: \(sample)")
        }
        // The original footprint: one physical texel, so several screen pixels
        // in the periphery. That growth is what produced the blocky halos.
        for sample in try await reach(.physical) {
            #expect(abs(sample.pixels - sample.texelSpacing) < 0.02, "physical tap: \(sample)")
        }
    }

    @Test("Each frame slot keeps its own rate-map data")
    func frameSlotsDoNotAlias() async throws {
        guard let fixture = try Fixture(format: .rgba32Float) else { return }
        fixture.fill { screen, _ in screen.x / 64 }
        let shift = ConvolutionEffect(enabled: true, strength: 1, kernelSize: 3, kernelText: "0 0 0 0 0 1 0 0 0")
        let reference = try await fixture.run(shift)
        let prepared = try #require(fixture.filter.prepare(shift))
        // Slot 0 encodes the real map; slot 1, in the same command buffer
        // before the GPU runs either, a uniform half-rate map (smaller data, so
        // the same ring is reused). If the slots aliased, slot 0's pass would
        // decode the second map.
        let half = MTLRasterizationRateLayerDescriptor(horizontal: [0.5], vertical: [0.5])
        let other = try #require(fixture.device.makeRasterizationRateMap(descriptor: MTLRasterizationRateMapDescriptor(
            screenSize: MTLSize(width: Self.screen, height: Self.screen, depth: 0), layers: [half, half])))
        let scratchDescriptor = MTLTextureDescriptor()
        scratchDescriptor.textureType = .type2DArray
        scratchDescriptor.pixelFormat = fixture.format
        scratchDescriptor.width = Self.screen
        scratchDescriptor.height = Self.screen
        scratchDescriptor.arrayLength = 2
        scratchDescriptor.usage = [.renderTarget, .shaderRead]
        scratchDescriptor.storageMode = .private
        let scratch = try #require(fixture.device.makeTexture(descriptor: scratchDescriptor))
        let otherEyes = fixture.eyes.map { eye -> StereoConvolutionFilter.Eye in
            var eye = eye
            eye.rateMap = other
            return eye
        }
        fixture.fill { screen, _ in screen.x / 64 }
        let command = try #require(fixture.queue.makeCommandBuffer())
        let clear = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        try #require(fixture.filter.encode(commandBuffer: command, source: fixture.source,
                                           outputs: [.init(destination: fixture.destination, eyes: fixture.eyes)],
                                           effect: prepared, pipeline: fixture.pipeline,
                                           frameSlot: 0, frameSlotCount: 2, clearColor: clear))
        try #require(fixture.filter.encode(commandBuffer: command, source: fixture.source,
                                           outputs: [.init(destination: scratch, eyes: otherEyes)],
                                           effect: prepared, pipeline: fixture.pipeline,
                                           frameSlot: 1, frameSlotCount: 2, clearColor: clear))
        command.commit()
        await command.completed()
        try #require(command.status == .completed)
        var mismatches = 0
        for eye in 0..<2 {
            let output = fixture.read(fixture.destination, slice: eye)
            fixture.forEachOutputTexel { outputEye, _, _, i in
                if outputEye == eye, output[i..<(i + 4)] != reference[eye].output[i..<(i + 4)] { mismatches += 1 }
            }
        }
        #expect(mismatches == 0)
    }

    /// CustomShaderCompiler's full profile compiles MetalFXResolve.h from
    /// source at runtime (Shaders.metal), so the rate-map decoder must build
    /// with its options, not just with the offline compiler's.
    @Test("The convolution shaders compile with the runtime custom-formula options")
    func compilesAtRuntime() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let header = try String(contentsOf: root.appendingPathComponent("Threshold/Rendering/Shaders/Post/MetalFXResolve.h"),
                                encoding: .utf8)
        let options = MTLCompileOptions()
        options.mathMode = .fast
        let library = try await device.makeLibrary(source: "#include <metal_stdlib>\nusing namespace metal;\n" + header,
                                                   options: options)
        #expect(library.makeFunction(name: "stereoConvolutionVertex") != nil)
        #expect(library.makeFunction(name: "stereoConvolutionFragment") != nil)
    }

    @Test("An unfoveated eye filters into a dedicated sRGB destination")
    func preservesSRGBInDedicatedDestination() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        guard device.supportsFamily(.apple5) else { return }
        let queue = try #require(device.makeCommandQueue())
        let command = try #require(queue.makeCommandBuffer())
        let filter = StereoConvolutionFilter()
        let compiled = try StereoConvolutionFilter.buildPipeline(device: device, format: .bgra8Unorm_srgb)
        filter.installPipeline(compiled, for: .bgra8Unorm_srgb)
        let pipeline = try #require(filter.preparedPipeline(for: .bgra8Unorm_srgb))
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm_srgb,
                                                                 width: 2, height: 2, mipmapped: false)
        descriptor.storageMode = .shared
        descriptor.usage = [.shaderRead, .renderTarget]
        let output = try #require(device.makeTexture(descriptor: descriptor))
        descriptor.textureType = .type2DArray
        descriptor.arrayLength = 2
        let source = try #require(device.makeTexture(descriptor: descriptor))
        let pixels: [UInt8] = Array(repeating: [64, 128, 192, 64], count: 4).flatMap { $0 }
        let region = MTLRegionMake2D(0, 0, 2, 2)
        pixels.withUnsafeBytes {
            source.replace(region: region, mipmapLevel: 0, slice: 1, withBytes: $0.baseAddress!,
                           bytesPerRow: 8, bytesPerImage: 16)
        }
        let effect = ConvolutionEffect(enabled: true, strength: 1, kernelSize: 1, kernelText: "1")
        let prepared = try #require(filter.prepare(effect))
        let eye = StereoConvolutionFilter.Eye(sourceSlice: 1, destinationSlice: 0, written: region, output: region,
                                              rateMap: nil, rateMapLayer: 0)
        #expect(filter.encode(commandBuffer: command, source: source,
                              outputs: [.init(destination: output, eyes: [eye])], effect: prepared,
                              pipeline: pipeline, frameSlot: 0, frameSlotCount: 1,
                              clearColor: MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)))
        command.commit()
        await command.completed()
        #expect(command.status == .completed)
        var actual = Array(repeating: UInt8(0), count: 16)
        actual.withUnsafeMutableBytes {
            output.getBytes($0.baseAddress!, bytesPerRow: 8, from: region, mipmapLevel: 0)
        }
        for (value, expected) in zip(actual, pixels) {
            #expect(abs(Int(value) - Int(expected)) <= 1)
        }
    }

    @Test(arguments: [1, 3, 5])
    func filtersUnfoveatedEyesWithinTheWrittenRegion(kernelSize: Int) async throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        guard device.supportsFamily(.apple5) else { return }
        let queue = try #require(device.makeCommandQueue())
        let command = try #require(queue.makeCommandBuffer())
        let filter = StereoConvolutionFilter()
        let pipeline = try StereoConvolutionFilter.buildPipeline(device: device, format: .rgba16Float)
        let width = 7, height = 6
        let descriptor = MTLTextureDescriptor()
        descriptor.textureType = .type2DArray
        descriptor.pixelFormat = .rgba16Float
        descriptor.width = width
        descriptor.height = height
        descriptor.arrayLength = 2
        descriptor.storageMode = .shared
        descriptor.usage = [.shaderRead, .renderTarget]
        let source = try #require(device.makeTexture(descriptor: descriptor))
        let output = try #require(device.makeTexture(descriptor: descriptor))
        let full = MTLRegionMake2D(0, 0, width, height)
        let active = MTLRegionMake2D(1, 1, 3, 3)
        let rowBytes = width * 4 * MemoryLayout<Float16>.stride
        var inputs: [[Float16]] = []
        let sentinel = Array(repeating: Float16(-1), count: width * height * 4)
        for eye in 0..<2 {
            // Poison the unwritten tail so sampling beyond the active region
            // fails conspicuously. Values above one also exercise EDR retention.
            var pixels = Array(repeating: Float16(99), count: width * height * 4)
            for y in 1...3 {
                for x in 1...3 {
                    let offset = (y * width + x) * 4
                    pixels[offset] = Float16(x) * 0.25
                    pixels[offset + 1] = Float16(y) * 0.125
                    pixels[offset + 2] = Float16(eye + 1)
                    pixels[offset + 3] = Float16(x - 1) * 0.25
                }
            }
            inputs.append(pixels)
            pixels.withUnsafeBytes {
                source.replace(region: full, mipmapLevel: 0, slice: eye,
                               withBytes: $0.baseAddress!, bytesPerRow: rowBytes,
                               bytesPerImage: rowBytes * height)
            }
            sentinel.withUnsafeBytes {
                output.replace(region: full, mipmapLevel: 0, slice: eye,
                               withBytes: $0.baseAddress!, bytesPerRow: rowBytes,
                               bytesPerImage: rowBytes * height)
            }
        }
        // A gain kernel (unbounded) on the last coefficient: exercises
        // coefficient 24 for 5×5 and the exact arithmetic of the blend.
        var weights = Array(repeating: "0", count: kernelSize * kernelSize)
        weights[weights.count - 1] = "2"
        let effect = ConvolutionEffect(enabled: true, strength: 0.5,
                                       kernelSize: kernelSize, kernelText: weights.joined(separator: " "))
        let prepared = try #require(filter.prepare(effect))
        #expect(!prepared.isBounded)
        // Eyes swap slices; one layered pass writes both.
        let eyes = (0..<2).map {
            StereoConvolutionFilter.Eye(sourceSlice: $0, destinationSlice: 1 - $0, written: active, output: active,
                                        rateMap: nil, rateMapLayer: 0)
        }
        #expect(filter.encode(commandBuffer: command, source: source,
                              outputs: [.init(destination: output, eyes: eyes)], effect: prepared,
                              pipeline: pipeline, frameSlot: 0, frameSlotCount: 1,
                              clearColor: MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)))
        command.commit()
        await command.completed()
        #expect(command.status == .completed)
        #expect(command.error == nil)
        for eye in 0..<2 {
            var actual = sentinel
            actual.withUnsafeMutableBytes {
                output.getBytes($0.baseAddress!, bytesPerRow: rowBytes, bytesPerImage: rowBytes * height,
                                from: full, mipmapLevel: 0, slice: 1 - eye)
            }
            for y in 1...3 {
                for x in 1...3 {
                    let offset = (y * width + x) * 4
                    for channel in 0..<4 {
                        let center = Float(inputs[eye][offset + channel])
                        let radius = (kernelSize - 1) / 2
                        let neighbor = (min(y + radius, 3) * width + min(x + radius, 3)) * 4
                        let expected = channel == 3 ? center
                            : center * 0.5 + Float(inputs[eye][neighbor + channel])
                        #expect(abs(Float(actual[offset + channel]) - expected) < 0.002)
                    }
                }
            }
        }
    }
}
