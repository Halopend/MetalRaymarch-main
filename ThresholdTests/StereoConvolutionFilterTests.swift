import Metal
import Testing
@testable import Threshold

@Suite("Vision Pro stereo convolution")
struct StereoConvolutionFilterTests {
    @Test(arguments: [false, true])
    func preservesSRGBInDedicatedDestination(prepared: Bool) async throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let queue = try #require(device.makeCommandQueue())
        let command = try #require(queue.makeCommandBuffer())
        let filter = StereoConvolutionFilter(device: device)
        if prepared {
            let pipeline = try await Task.detached {
                try StereoConvolutionFilter.buildPipeline(device: device, format: .bgra8Unorm_srgb)
            }.value
            filter.installPipeline(pipeline, for: .bgra8Unorm_srgb)
        }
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
        #expect(filter.encode(commandBuffer: command, source: source, sourceSlice: 1,
                              destination: output, destinationSlice: 0, region: region, effect: effect))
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

    @Test(arguments: [1, 3, 5], [false, true])
    func filtersEachEyeWithinTheWrittenRegion(kernelSize: Int, prepared: Bool) async throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let queue = try #require(device.makeCommandQueue())
        let command = try #require(queue.makeCommandBuffer())
        let filter = StereoConvolutionFilter(device: device)
        if prepared {
            let pipeline = try await Task.detached {
                try StereoConvolutionFilter.buildPipeline(device: device, format: .rgba16Float)
            }.value
            filter.installPipeline(pipeline, for: .rgba16Float)
        }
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
        for eye in 0..<2 {
            #expect(filter.encode(commandBuffer: command, source: source, sourceSlice: eye,
                                  destination: output, destinationSlice: 1 - eye,
                                  region: active, effect: effect))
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
                            expected = channel == 3 ? center
                                : center * 0.5 + Float(inputs[eye][neighbor + channel])
                        }
                        #expect(abs(Float(actual[offset + channel]) - expected) < 0.002)
                    }
                }
            }
        }
    }
}
