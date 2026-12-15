import Foundation
import Metal
import Testing
@testable import Threshold

@Suite("Convolution kernel editing")
struct ConvolutionEffectTests {
    @Test("Changing the size loads a kernel of that size", arguments: ConvolutionEffect.supportedKernelSizes)
    func sizeSwitchLoadsMatchingDefault(size: Int) {
        var effect = ConvolutionEffect.sharpen
        effect.setKernelSize(size)
        let kernel = effect.parsedKernel
        #expect(kernel.isValid)
        #expect(kernel.size == size)
        #expect(kernel.values.count == size * size)
        // Every default is a sharpen: it leaves a flat image unchanged.
        #expect(kernel.values.reduce(0, +) == 1)
        if size == 3 { #expect(kernel.values == [0, -1, 0, -1, 5, -1, 0, -1, 0]) }
        if size == 5 { #expect(kernel.values[12] == 17 && kernel.values[2] == -1 && kernel.values[7] == -2) }
    }

    @Test("A typed kernel survives a size change: padded with zeros, cropped about its centre")
    func typedKernelIsResized() {
        var effect = ConvolutionEffect(enabled: true, strength: 1, kernelSize: 3, kernelText: "1 2 3 4 5 6 7 8 9")
        effect.setKernelSize(5)
        let padded: [Float] = [0, 0, 0, 0, 0,
                               0, 1, 2, 3, 0,
                               0, 4, 5, 6, 0,
                               0, 7, 8, 9, 0,
                               0, 0, 0, 0, 0]
        #expect(effect.parsedKernel.values == padded)
        effect.setKernelSize(3)
        #expect(effect.parsedKernel.values == [1, 2, 3, 4, 5, 6, 7, 8, 9])
        effect.setKernelSize(1)
        #expect(effect.parsedKernel.values == [5])
        // A kernel that does not parse is replaced by the new size's default.
        effect.kernelText = "1 2"
        effect.setKernelSize(5)
        #expect(effect.parsedKernel.values == ConvolutionEffect.defaultKernel(size: 5))
    }

    @Test("A symmetric kernel is typed as its top-left corner and mirrored")
    func symmetricCorner() {
        var effect = ConvolutionEffect(enabled: true, strength: 1, kernelSize: 5,
                                       kernelText: "1 2 3\n4 5 6\n7 8 9", symmetric: true)
        #expect(effect.entryDimension == 3)
        let mirrored: [Float] = [1, 2, 3, 2, 1,
                                 4, 5, 6, 5, 4,
                                 7, 8, 9, 8, 7,
                                 4, 5, 6, 5, 4,
                                 1, 2, 3, 2, 1]
        #expect(effect.parsedKernel.values == mirrored)
        // A full 5x5 no longer fits, and the message names the corner.
        effect.kernelText = Array(repeating: "1", count: 25).joined(separator: " ")
        #expect(effect.parsedKernel.error?.contains("3×3 corner") == true)

        // Turning the toggle on and off keeps a mirrored kernel as it is.
        var sharpen = ConvolutionEffect.sharpen
        sharpen.setKernelSize(7)
        let full = sharpen.parsedKernel.values
        sharpen.setSymmetric(true)
        #expect(sharpen.kernelText.split(whereSeparator: \.isWhitespace).count == 16)
        #expect(sharpen.parsedKernel.values == full)
        sharpen.setKernelSize(9)
        #expect(sharpen.symmetric && sharpen.parsedKernel.values == ConvolutionEffect.defaultKernel(size: 9))
        sharpen.setSymmetric(false)
        #expect(sharpen.parsedKernel.values == ConvolutionEffect.defaultKernel(size: 9))

        // A kernel that is not mirrored becomes its mirrored average.
        var lopsided = ConvolutionEffect(enabled: true, strength: 1, kernelSize: 3, kernelText: "4 0 0 0 1 0 0 0 0")
        lopsided.setSymmetric(true)
        #expect(lopsided.parsedKernel.values == [1, 0, 1, 0, 1, 0, 1, 0, 1])
    }

    @Test("Presets fill the selected size and say whether they are normalized")
    func presets() {
        for size in ConvolutionEffect.supportedKernelSizes where size > 1 {
            for preset in ConvolutionEffect.KernelPreset.allCases {
                var effect = ConvolutionEffect(enabled: true, strength: 1, kernelSize: size, symmetric: true)
                effect.applyPreset(preset, seed: 7)
                #expect(effect.parsedKernel.isValid, "\(preset) at \(size)")
                #expect(effect.symmetric == preset.isMirrorSymmetric)
                #expect(effect.kernelText.count <= ConvolutionEffect.maxKernelTextLength)
                if preset.normalizes {
                    #expect(abs(effect.resolvedWeights.reduce(0, +) - 1) < 1e-4)
                }
            }
        }
        var outline = ConvolutionEffect(enabled: true, strength: 1, kernelSize: 5)
        outline.applyPreset(.outline)
        #expect(outline.resolvedWeights.reduce(0, +) == 0)
    }

    @Test("Large kernels and the brightest/darkest combines are drawn from their contributing taps")
    func taps() {
        var effect = ConvolutionEffect(enabled: true, strength: 1, kernelSize: 3, kernelText: "0 2 0 2 4 2 0 2 0")
        #expect(!effect.usesTapList)
        effect.normalizeWeights = true
        let sixth: Float = 1.0 / 6
        let third: Float = 1.0 / 3
        let normalized: [Float] = [0, sixth, 0, sixth, third, sixth, 0, sixth, 0]
        #expect(effect.resolvedWeights == normalized)
        effect.setKernelSize(7)
        #expect(effect.usesTapList)
        #expect(effect.taps.count == 5)
        #expect(effect.taps.first == ConvolutionEffect.Tap(x: 0, y: -1, weight: sixth))
        effect.setKernelSize(3)
        effect.combine = .brightest
        #expect(effect.usesTapList)
        // The total is not applied to a brightest kernel; negative weights do not count.
        effect.kernelText = "0 1 0 1 1 1 0 -1 0"
        let ones: [Float] = [1, 1, 1, 1]
        #expect(effect.taps.map(\.weight) == ones)
        effect.kernelText = "0 2 0 1 4 1 0 0 0"
        let scaled: [Float] = [0.5, 0.25, 1, 0.25]
        #expect(effect.taps.map(\.weight) == scaled)
        let program = ConvolutionTapProgram(effect)
        #expect(program?.params == ConvolutionTapParams(blend: 1, count: 4, combine: 1))
        #expect(MemoryLayout<ConvolutionTapParams>.stride == 24)
    }

    @Test("Scenes saved before the new fields load unchanged, and unused fields are not written")
    func codable() throws {
        let old = #"{"enabled":true,"kernelSize":3,"kernelText":"0 -1 0\n-1 5 -1\n0 -1 0","strength":0.8}"#
        let decoded = try JSONDecoder().decode(ConvolutionEffect.self, from: Data(old.utf8))
        #expect(decoded == ConvolutionEffect.sharpen)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        #expect(String(decoding: try encoder.encode(decoded), as: UTF8.self) == old)

        var modern = decoded
        modern.setKernelSize(9)
        modern.setSymmetric(true)
        modern.normalizeWeights = true
        modern.combine = .brightest
        modern.sampleSpacing = 1.5
        modern.smoothing = 0.35
        modern.antiAliasing = 0.8
        #expect(try JSONDecoder().decode(ConvolutionEffect.self, from: encoder.encode(modern)) == modern)
        let future = #"{"enabled":true,"kernelSize":3,"kernelText":"1","strength":1,"combine":"median"}"#
        #expect(try JSONDecoder().decode(ConvolutionEffect.self, from: Data(future.utf8)).combine == .sum)
    }

    @Test("A saved \"space\" key is ignored on load and not written")
    func savedSpaceKeyIsIgnored() throws {
        let plain = #"{"combine":"brightest","enabled":true,"kernelSize":1,"kernelText":"1","strength":1}"#
        let withSpace = #"{"combine":"brightest","enabled":true,"kernelSize":1,"kernelText":"1","space":"rendered","strength":1}"#
        let decoded = try JSONDecoder().decode(ConvolutionEffect.self, from: Data(withSpace.utf8))
        #expect(decoded == (try JSONDecoder().decode(ConvolutionEffect.self, from: Data(plain.utf8))))
        #expect(decoded.combine == .brightest && decoded.isActive)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        #expect(String(decoding: try encoder.encode(decoded), as: UTF8.self) == plain)
    }

    @Test("The stereo tap list matches the fixed-parameter kernel")
    func stereoTapListMatchesCompactKernel() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let queue = try #require(device.makeCommandQueue())
        let size = 16
        func texture(storage: MTLStorageMode) throws -> MTLTexture {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .rgba16Float, width: size, height: size, mipmapped: false)
            descriptor.textureType = .type2DArray
            descriptor.arrayLength = 2
            descriptor.storageMode = storage
            descriptor.usage = [.renderTarget, .shaderRead]
            return try #require(device.makeTexture(descriptor: descriptor))
        }
        let source = try texture(storage: .shared)
        for eye in 0..<2 {
            var pixels = [Float16](repeating: 0, count: size * size * 4)
            for index in 0..<size * size {
                let x = index % size, y = index / size
                pixels[index * 4] = Float16((x * 7 + y * 3 + eye * 5) % 11) / 8
                pixels[index * 4 + 1] = Float16((x * 5 + y * 11) % 7) / 4
                pixels[index * 4 + 2] = Float16(x == y ? 2 : 0)
                pixels[index * 4 + 3] = 0.5
            }
            pixels.withUnsafeBytes {
                source.replace(region: MTLRegionMake2D(0, 0, size, size), mipmapLevel: 0, slice: eye,
                               withBytes: $0.baseAddress!, bytesPerRow: size * 8, bytesPerImage: size * size * 8)
            }
        }
        let compact = ConvolutionEffect(enabled: true, strength: 0.75, kernelSize: 3,
                                        kernelText: "0.5 -1 0.25 -1 3.5 -1 0 -1 0.75")
        var padded = compact
        padded.setKernelSize(7)
        #expect(padded.usesTapList && padded.taps.count == 8)
        let filter = StereoConvolutionFilter()
        let compactPipeline = try StereoConvolutionFilter.buildPipeline(device: device, format: .rgba16Float)
        let tapPipeline = try ConvolutionTapFilter.buildPipeline(device: device, format: .rgba16Float, layout: .stereo)
        func tapEffect(_ effect: ConvolutionEffect) throws -> StereoConvolutionFilter.PreparedEffect {
            let program = try #require(ConvolutionTapProgram(effect))
            let buffer = try #require(program.taps.withUnsafeBytes {
                device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared)
            })
            return .init(params: ViewportBlitParams(),
                         taps: .init(params: program.params, taps: buffer, pipeline: tapPipeline))
        }
        let region = MTLRegionMake2D(0, 0, size, size)
        func render(_ effect: StereoConvolutionFilter.PreparedEffect) async throws -> [[Float16]] {
            let output = try texture(storage: .shared)
            let command = try #require(queue.makeCommandBuffer())
            for eye in 0..<2 {
                try #require(StereoConvolutionFilter.encode(
                    commandBuffer: command, source: source, sourceSlice: eye, destination: output,
                    destinationSlice: eye, region: region, effect: effect, pipeline: compactPipeline, clearAlpha: 0))
            }
            command.commit()
            await command.completed()
            try #require(command.status == .completed)
            return (0..<2).map { eye in
                var pixels = [Float16](repeating: -1, count: size * size * 4)
                pixels.withUnsafeMutableBytes {
                    output.getBytes($0.baseAddress!, bytesPerRow: size * 8, bytesPerImage: size * size * 8,
                                    from: region, mipmapLevel: 0, slice: eye)
                }
                return pixels
            }
        }
        let reference = try await render(try #require(filter.prepare(compact)))
        let fromTaps = try await render(try tapEffect(padded))
        for eye in 0..<2 {
            let worst = zip(reference[eye], fromTaps[eye]).map { abs(Float($0) - Float($1)) }.max() ?? 1
            #expect(worst < 1e-2, "eye \(eye)")
            #expect(reference[eye].contains { $0 > 0.5 })
        }
    }

    @Test("Text typed for the other size or mode is kept when switching to it")
    func switchingKeepsTextWrittenForTheTarget() {
        let five = (0..<25).map { String($0 + 1) }.joined(separator: " ")
        var effect = ConvolutionEffect(enabled: true, strength: 1, kernelSize: 3, kernelText: five)
        #expect(!effect.parsedKernel.isValid)
        effect.setKernelSize(5)
        #expect(effect.kernelText == five && effect.parsedKernel.isValid)

        // A full kernel pasted while Symmetric expects a corner.
        effect.symmetric = true
        #expect(!effect.parsedKernel.isValid)
        effect.setSymmetric(false)
        #expect(effect.kernelText == five && effect.parsedKernel.isValid)
        #expect(!effect.isMirrorSymmetric)
        #expect(ConvolutionEffect.sharpen.isMirrorSymmetric)
    }

    @Test("Rewritten kernel text parses back to the same values")
    func rewrittenTextRoundTrips() {
        var typed = ConvolutionEffect(enabled: true, strength: 1, kernelSize: 3,
                                      kernelText: "0.1234567 0 0 0 0.003663004 0 0 0 -2.5")
        let original = typed.parsedKernel.values
        typed.setKernelSize(5)
        typed.setKernelSize(3)
        #expect(typed.parsedKernel.values == original)
        for preset in ConvolutionEffect.KernelPreset.allCases {
            for size in ConvolutionEffect.supportedKernelSizes where size > 1 {
                var effect = ConvolutionEffect.sharpen
                effect.setKernelSize(size)
                effect.symmetric = false
                effect.applyPreset(preset, seed: 7)
                let expected = ConvolutionEffect.presetKernel(preset, size: size, seed: 7)
                #expect(effect.parsedKernel.values == expected, "\(preset) at \(size)")
                // Cells stay short enough to read as a grid.
                #expect(expected.allSatisfy { abs($0) < 10_000 }, "\(preset) at \(size)")
            }
        }
    }

    @Test("Brightest and darkest count only positive weights")
    func nonSumCombinesIgnoreNegativeKernels() {
        var effect = ConvolutionEffect(enabled: true, strength: 1, kernelSize: 3,
                                       kernelText: "-1 -2 -1 -2 -4 -2 -1 -2 -1")
        effect.combine = .brightest
        #expect(effect.taps.isEmpty)
        effect.combine = .darkest
        #expect(effect.taps.isEmpty)
        effect.kernelText = "0 2 0 2 4 2 0 -3 0"
        let weights: [Float] = effect.taps.map(\.weight)
        let expected: [Float] = [0.5, 0.5, 1, 0.5]
        #expect(weights == expected)
    }

    @Test("The mono tap list matches a CPU convolution, brightest dilates, and an empty sum is black")
    func monoTapListMatchesReference() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let size = 16
        var pixels = [Float](repeating: 0, count: size * size)
        for index in 0..<size * size {
            let x = index % size, y = index / size
            pixels[index] = Float((x * 7 + y * 3) % 11) / 8
        }
        let source = try PostPassHarness.texture(device: device, size: size) { x, y in pixels[y * size + x] }
        let pipeline = try ConvolutionTapFilter.buildPipeline(device: device, format: .rgba16Float, layout: .mono)
        func render(_ effect: ConvolutionEffect) async throws -> [Float] {
            let program = try #require(ConvolutionTapProgram(effect))
            let contents = program.taps.isEmpty ? [SIMD4<Float>.zero] : program.taps
            let buffer = try #require(contents.withUnsafeBytes {
                device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared)
            })
            let prepared = ConvolutionTapFilter.Prepared(params: program.params, taps: buffer, pipeline: pipeline)
            return try await PostPassHarness.render(device: device, source: source, size: size) {
                ConvolutionTapFilter.bind(prepared, to: $0)
            }
        }
        func at(_ x: Int, _ y: Int) -> Float {
            pixels[min(max(y, 0), size - 1) * size + min(max(x, 0), size - 1)]
        }

        // An asymmetric compact kernel must move by a fractional texel.
        var shift = ConvolutionEffect(enabled: true, strength: 1, kernelSize: 3,
                                      kernelText: "0 0 0 0 0 1 0 0 0")
        shift.sampleSpacing = 1.5
        let shifted = try await render(shift)
        #expect(abs(shifted[0] - (at(1, 0) + at(2, 0)) / 2) < 0.002)

        // For a single unit tap at the corner, clamp-to-edge makes the
        // expected bilinear weights separable for both sampling controls.
        var identity = ConvolutionEffect(enabled: true, strength: 1, kernelSize: 1, kernelText: "1")
        for smoothing in [true, false] {
            identity.smoothing = smoothing ? 1 : 0
            identity.antiAliasing = smoothing ? 0 : 1
            let image = try await render(identity)
            let t: Float = smoothing ? 0.25 : 0.125
            let cross = at(1, 0) + at(0, 1)
            let expected = cross * t * (1 - t) + at(1, 1) * t * t
            #expect(abs(image[0] - expected) < 0.002)
        }

        var sharpen = ConvolutionEffect.sharpen
        sharpen.strength = 1
        for mode in [ConvolutionEffect.Combine.brightest, .darkest] {
            sharpen.combine = mode
            #expect(sharpen.taps.count == 5)
            let image = try await render(sharpen)
            let neighbors = [at(1, 1), at(0, 1), at(2, 1), at(1, 0), at(1, 2)]
            let expected = mode == .brightest ? neighbors.max()! : neighbors.min()!
            #expect(abs(image[size + 1] - expected) < 0.002)
        }
        sharpen.combine = .sum
        #expect(sharpen.resolvedWeights == [0, -1, 0, -1, 5, -1, 0, -1, 0])

        var sum = ConvolutionEffect(enabled: true, strength: 0.75, kernelSize: 3,
                                    kernelText: "0.5 -1 0.25 -1 3.5 -1 0 -1 0.75")
        sum.setKernelSize(7)
        let drawn = try await render(sum)
        var worst: Float = 0
        for y in 0..<size {
            for x in 0..<size {
                var filtered: Float = 0
                for tap in sum.taps { filtered += tap.weight * at(x + tap.x, y + tap.y) }
                let expected = at(x, y) + (max(filtered, 0) - at(x, y)) * 0.75
                worst = max(worst, abs(drawn[y * size + x] - expected))
            }
        }
        #expect(worst < 1e-2)

        var brightest = ConvolutionEffect(enabled: true, strength: 1, kernelSize: 3, kernelText: "1 1 1 1 1 1 1 1 1")
        brightest.combine = .brightest
        var darkest = brightest
        darkest.combine = .darkest
        let dilated = try await render(brightest)
        let eroded = try await render(darkest)
        for (x, y) in [(0, 0), (5, 9), (15, 15), (8, 3)] {
            var highest: Float = 0, lowest = Float.greatestFiniteMagnitude
            for dy in -1...1 {
                for dx in -1...1 {
                    highest = max(highest, at(x + dx, y + dy))
                    lowest = min(lowest, at(x + dx, y + dy))
                }
            }
            #expect(abs(dilated[y * size + x] - highest) < 1e-2)
            #expect(abs(eroded[y * size + x] - lowest) < 1e-2)
        }

        // A kernel with nothing in it draws black at any size.
        let empty = ConvolutionEffect(enabled: true, strength: 1, kernelSize: 7,
                                      kernelText: Array(repeating: "0", count: 49).joined(separator: " "))
        #expect(empty.usesTapList && empty.taps.isEmpty)
        #expect(try await render(empty).allSatisfy { $0 == 0 })
    }

    @Test("Edge antialiasing grades a stair-stepped black-and-white edge and leaves flat areas alone")
    func edgeAntialiasSmoothsHighContrastSteps() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let size = 32
        // A shallow diagonal: one step every four pixels.
        func lit(_ x: Int, _ y: Int) -> Bool { y > x / 4 + 10 }
        let source = try PostPassHarness.texture(device: device, size: size) { x, y in lit(x, y) ? 1 : 0 }
        let pipeline = try PostPassPipeline.build(device: device, format: .rgba16Float, fragment: "edgeAntialiasFragment")
        var params = EdgeAntialiasParams()
        let drawn = try await PostPassHarness.render(device: device, source: source, size: size) {
            $0.setRenderPipelineState(pipeline)
            $0.setFragmentBytes(&params, length: MemoryLayout<EdgeAntialiasParams>.stride, index: 0)
        }
        var graded = 0
        for y in 0..<size {
            for x in 4..<size - 4 {
                let value = drawn[y * size + x]
                let nearEdge = abs(y - (x / 4 + 10)) <= 1
                if !nearEdge { #expect(value == (lit(x, y) ? 1 : 0), "(\(x), \(y))") }
                if value > 0.15 && value < 0.85 { graded += 1 }
            }
        }
        // Each four-pixel step has pixels partly covered on both sides of it.
        #expect(graded >= 12, "only \(graded) graded pixels")
    }
}

/// Draws one full-screen post pass over a single-channel pattern and reads
/// the red channel back.
private enum PostPassHarness {
    static func texture(device: MTLDevice, size: Int, value: ((Int, Int) -> Float)? = nil) throws -> MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float, width: size, height: size, mipmapped: false)
        descriptor.storageMode = .shared
        descriptor.usage = [.renderTarget, .shaderRead]
        let texture = try #require(device.makeTexture(descriptor: descriptor))
        if let value {
            var pixels = [Float16](repeating: 1, count: size * size * 4)
            for index in 0..<size * size {
                let shade = Float16(value(index % size, index / size))
                pixels[index * 4] = shade
                pixels[index * 4 + 1] = shade
                pixels[index * 4 + 2] = shade
            }
            pixels.withUnsafeBytes {
                texture.replace(region: MTLRegionMake2D(0, 0, size, size), mipmapLevel: 0,
                                withBytes: $0.baseAddress!, bytesPerRow: size * 8)
            }
        }
        return texture
    }

    static func render(device: MTLDevice, source: MTLTexture, size: Int,
                       bind: (MTLRenderCommandEncoder) -> Void) async throws -> [Float] {
        let output = try texture(device: device, size: size)
        let queue = try #require(device.makeCommandQueue())
        let command = try #require(queue.makeCommandBuffer())
        let descriptor = MTLRenderPassDescriptor()
        descriptor.colorAttachments[0].texture = output
        descriptor.colorAttachments[0].loadAction = .dontCare
        descriptor.colorAttachments[0].storeAction = .store
        let encoder = try #require(command.makeRenderCommandEncoder(descriptor: descriptor))
        bind(encoder)
        encoder.setFragmentTexture(source, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        command.commit()
        await command.completed()
        try #require(command.status == .completed)
        var pixels = [Float16](repeating: -1, count: size * size * 4)
        pixels.withUnsafeMutableBytes {
            output.getBytes($0.baseAddress!, bytesPerRow: size * 8,
                            from: MTLRegionMake2D(0, 0, size, size), mipmapLevel: 0)
        }
        return (0..<size * size).map { Float(pixels[$0 * 4]) }
    }
}
