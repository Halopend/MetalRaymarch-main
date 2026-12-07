import Metal
import Testing
@testable import Threshold

@Suite("Vision Pro stereo convolution")
struct StereoConvolutionFilterTests {
    @Test("Compact HDR attachments preserve both eyes and initialize the destination outside the filter region")
    func compactSource() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let queue = try #require(device.makeCommandQueue())
        let command = try #require(queue.makeCommandBuffer())
        let filter = StereoConvolutionFilter()
        let pipeline = try StereoConvolutionFilter.buildPipeline(device: device, format: .rgba16Float)
        let fullSize = MTLSize(width: 128, height: 128, depth: 1)
        var map: MTLRasterizationRateMap?
        if device.supportsRasterizationRateMap(layerCount: 2) {
            let layer = MTLRasterizationRateLayerDescriptor(sampleCount: MTLSize(width: 2, height: 2, depth: 1))
            for index in 0..<2 {
                layer.horizontal[index] = 0.5
                layer.vertical[index] = 0.5
            }
            let descriptor = MTLRasterizationRateMapDescriptor(screenSize: fullSize, layers: [layer, layer])
            map = try #require(device.makeRasterizationRateMap(descriptor: descriptor))
        }
        let compact = map?.physicalSize(layer: 0) ?? MTLSize(width: 64, height: 64, depth: 1)
        try #require(compact.width < fullSize.width && compact.height < fullSize.height)
        func texture(_ format: MTLPixelFormat, _ size: MTLSize, storage: MTLStorageMode) throws -> MTLTexture {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: format, width: size.width, height: size.height, mipmapped: false
            )
            descriptor.textureType = .type2DArray
            descriptor.arrayLength = 2
            descriptor.storageMode = storage
            descriptor.usage = [.renderTarget, .shaderRead]
            return try #require(device.makeTexture(descriptor: descriptor))
        }
        let source = try texture(.rgba16Float, compact, storage: .private)
        let depth = try texture(.depth32Float, fullSize, storage: .private)
        let output = try texture(.rgba16Float, fullSize, storage: .shared)
        let pass = MTLRenderPassDescriptor()
        // No renderTargetWidth/Height, as in configureDirectRenderTargets: with a
        // rate map Metal reads them in screen space and would clip the pass.
        pass.renderTargetArrayLength = 2
        pass.rasterizationRateMap = map
        pass.colorAttachments[0].texture = source
        let sourceColor = MTLClearColor(red: 2, green: 1, blue: 0.5, alpha: 0.25)
        try #require(StereoConvolutionFilter.initializeSource(commandBuffer: command, source: source, color: sourceColor))
        pass.colorAttachments[0].loadAction = .load
        pass.colorAttachments[0].storeAction = .store
        pass.depthAttachment.texture = depth
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.storeAction = .store
        let encoder = try #require(command.makeRenderCommandEncoder(descriptor: pass))
        encoder.endEncoding()

        let effect = ConvolutionEffect(enabled: true, strength: 1, kernelSize: 3,
                                       kernelText: "0 -1 0 -1 5 -1 0 -1 0")
        let region = MTLRegionMake2D(0, 0, compact.width, compact.height)
        let prepared = try #require(filter.prepare(effect))
        for eye in 0..<2 {
            try #require(StereoConvolutionFilter.encode(commandBuffer: command, source: source, sourceSlice: eye,
                                       destination: output, destinationSlice: eye, region: region,
                                       effect: prepared, pipeline: pipeline, clearAlpha: Double(eye)))
        }
        command.commit()
        await command.completed()
        try #require(command.status == .completed)
        func read(_ x: Int, _ y: Int, eye: Int) -> [Float16] {
            var pixel = Array(repeating: Float16(-1), count: 4)
            pixel.withUnsafeMutableBytes {
                output.getBytes($0.baseAddress!, bytesPerRow: 8, bytesPerImage: 8,
                                from: MTLRegionMake2D(x, y, 1, 1), mipmapLevel: 0, slice: eye)
            }
            return pixel
        }
        for eye in 0..<2 {
            #expect(read(0, 0, eye: eye) == [2, 1, 0.5, 0.25])
            #expect(read(compact.width - 1, compact.height - 1, eye: eye) == [2, 1, 0.5, 0.25])
            #expect(read(fullSize.width - 1, fullSize.height - 1, eye: eye) == [0, 0, 0, Float16(eye)])
        }
    }

    @Test
    func preservesSRGBInDedicatedDestination() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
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
        #expect(StereoConvolutionFilter.encode(commandBuffer: command, source: source, sourceSlice: 1,
                              destination: output, destinationSlice: 0, region: region, effect: prepared, pipeline: pipeline, clearAlpha: nil))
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

    @Test("With no kernel the pass draws the edge outline alone", arguments: [1, 2])
    func outlinesWithoutAKernel(windowRadius: Int) async throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let queue = try #require(device.makeCommandQueue())
        let command = try #require(queue.makeCommandBuffer())
        let filter = StereoConvolutionFilter()
        let pipeline = try StereoConvolutionFilter.buildPipeline(device: device, format: .rgba16Float)
        let width = 8, height = 4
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
        let region = MTLRegionMake2D(0, 0, width, height)
        // Black up to x = 2, white from x = 3: the step sits inside a 2×2 quad.
        var pixels: [Float16] = []
        for _ in 0..<height {
            for x in 0..<width {
                let value: Float16 = x >= 3 ? 1 : 0
                pixels += [value, value, value, 0.5]
            }
        }
        let rowBytes = width * 4 * MemoryLayout<Float16>.stride
        pixels.withUnsafeBytes {
            source.replace(region: region, mipmapLevel: 0, slice: 0, withBytes: $0.baseAddress!,
                           bytesPerRow: rowBytes, bytesPerImage: rowBytes * height)
        }
        #expect(filter.prepare(ConvolutionEffect()) == nil)
        let edge = SIMD4<Float>(Float(windowRadius), 1, 0.1, 0.05)
        let prepared = try #require(filter.prepare(ConvolutionEffect(), edge: edge))
        try #require(StereoConvolutionFilter.encode(commandBuffer: command, source: source, sourceSlice: 0,
                                   destination: output, destinationSlice: 0, region: region,
                                   effect: prepared, pipeline: pipeline, clearAlpha: nil))
        command.commit()
        await command.completed()
        try #require(command.status == .completed)
        func read(_ x: Int) -> [Float16] {
            var pixel = Array(repeating: Float16(-1), count: 4)
            pixel.withUnsafeMutableBytes {
                output.getBytes($0.baseAddress!, bytesPerRow: 8, bytesPerImage: 8,
                                from: MTLRegionMake2D(x, 1, 1, 1), mipmapLevel: 0, slice: 0)
            }
            return pixel
        }
        #expect(read(0) == [0, 0, 0, 0.5])
        #expect(read(3) == [0, 0, 0, 0.5])  // on the step: outlined
        #expect(read(6) == [1, 1, 1, 0.5])  // flat: untouched
        #expect(read(7) == [1, 1, 1, 0.5])  // the window stays inside the region
    }

    enum BakeMode: CaseIterable { case live, partial, complete }

    @Test(arguments: [1, 3, 5], BakeMode.allCases)
    func filtersEachEyeWithinTheWrittenRegion(kernelSize: Int, mode: BakeMode) async throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let queue = try #require(device.makeCommandQueue())
        let command = try #require(queue.makeCommandBuffer())
        let filter = StereoConvolutionFilter()
        let compiled = try StereoConvolutionFilter.buildPipeline(device: device, format: .rgba16Float)
        filter.installPipeline(compiled, for: .rgba16Float)
        var pipeline = try #require(filter.preparedPipeline(for: .rgba16Float))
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
        var weights = Array(repeating: "0", count: kernelSize * kernelSize)
        weights[weights.count - 1] = "2" // exercises coefficient 24 for 5×5
        let effect = ConvolutionEffect(enabled: true, strength: 0.5,
                                       kernelSize: kernelSize, kernelText: weights.joined(separator: " "))
        let prepared = try #require(filter.prepare(effect))
        if mode != .live {
            var words = [UInt32?](repeating: nil, count: BlitParameterSpecializer.wordCount)
            prepared.params.capture(for: .stereo, into: &words)
            if mode == .partial { words[8 + weights.count - 1] = nil }
            var tracker = ShaderParameterBakeTracker()
            _ = tracker.update(words, at: 0)
            let settled = tracker.update(words, at: 2)
            let plan = try #require(settled)
            pipeline = try BlitParameterSpecializer.build(device: device, format: .rgba16Float,
                                                           pass: .stereo, plan: plan)
        }
        for eye in 0..<2 {
            var drawEffect = prepared
            if mode == .partial && eye == 1 {
                // Reuse exactly the same PSO with a new value in its sole live slot.
                var params = prepared.params
                var updatedWeights = Array(repeating: Float.zero, count: weights.count)
                updatedWeights[weights.count - 1] = 3
                params.setKernel(updatedWeights)
                drawEffect = .init(params: params)
            }
            #expect(StereoConvolutionFilter.encode(commandBuffer: command, source: source, sourceSlice: eye,
                                  destination: output, destinationSlice: 1 - eye,
                                  region: active, effect: drawEffect, pipeline: pipeline,
                                  readsParameters: mode != .complete, clearAlpha: nil))
        }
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
            for y in 0..<height {
                for x in 0..<width {
                    let offset = (y * width + x) * 4
                    for channel in 0..<4 {
                        var expected: Float = -1
                        if (1...3).contains(x), (1...3).contains(y) {
                            let center = Float(inputs[eye][offset + channel])
                            let radius = (kernelSize - 1) / 2
                            let neighbor = (min(y + radius, 3) * width + min(x + radius, 3)) * 4
                            let gain: Float = mode == .partial && eye == 1 ? 1.5 : 1
                            expected = channel == 3 ? center
                                : center * 0.5 + gain * Float(inputs[eye][neighbor + channel])
                        }
                        #expect(abs(Float(actual[offset + channel]) - expected) < 0.002)
                    }
                }
            }
        }
    }
}
