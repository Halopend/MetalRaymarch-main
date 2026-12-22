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
        // A sharpen stays a sharpen: it leaves a flat image unchanged.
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
        #expect(sharpen.symmetric && sharpen.parsedKernel.values == ConvolutionEffect.presetKernel(.sharpen, size: 9))
        sharpen.setSymmetric(false)
        #expect(sharpen.parsedKernel.values == ConvolutionEffect.presetKernel(.sharpen, size: 9))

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
        #expect(MemoryLayout<ConvolutionTapParams>.stride == 44)
    }

    @Test("Scenes saved before the new fields keep Smoothing at 0, and unused fields are not written")
    func codable() throws {
        let old = #"{"enabled":true,"kernelSize":3,"kernelText":"0 -1 0\n-1 5 -1\n0 -1 0","strength":0.8}"#
        let decoded = try JSONDecoder().decode(ConvolutionEffect.self, from: Data(old.utf8))
        #expect(decoded == ConvolutionEffect.sharpen && decoded.smoothing == 0)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let written = String(decoding: try encoder.encode(decoded), as: UTF8.self)
        #expect(written.contains(#""smoothing":0"#))
        // A saved Smoothing is kept.
        let saved = #"{"enabled":true,"kernelSize":3,"kernelText":"0 -1 0\n-1 5 -1\n0 -1 0","strength":0.8,"smoothing":1}"#
        #expect(try JSONDecoder().decode(ConvolutionEffect.self, from: Data(saved.utf8)).smoothing == 1)
        // A new effect still starts at the maximum.
        #expect(ConvolutionEffect.off.smoothing == ConvolutionEffect.defaultSmoothing)
        #expect(!written.contains("symmetric") && !written.contains("combine") && !written.contains("dogSize"))
        // A Smoothing of 0 is written, so it is not read back as the maximum.
        var none = decoded
        none.smoothing = 0
        #expect(try JSONDecoder().decode(ConvolutionEffect.self, from: encoder.encode(none)).smoothing == 0)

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
        let written = String(decoding: try encoder.encode(decoded), as: UTF8.self)
        #expect(!written.contains("space"))
        #expect(written == String(decoding: try encoder.encode(
            try JSONDecoder().decode(ConvolutionEffect.self, from: Data(plain.utf8))), as: UTF8.self))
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

    @Test("Edge antialiasing ramps the whole of a near-horizontal edge's 64-pixel steps")
    func edgeAntialiasRampsLongSteps() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let size = 256
        // One row per 64 pixels: steps longer than the search used to reach.
        func lit(_ x: Int, _ y: Int) -> Bool { y > x / 64 + 100 }
        let source = try PostPassHarness.texture(device: device, size: size) { x, y in lit(x, y) ? 1 : 0 }
        let pipeline = try PostPassPipeline.build(device: device, format: .rgba16Float, fragment: "edgeAntialiasFragment")
        var params = EdgeAntialiasParams()
        let drawn = try await PostPassHarness.render(device: device, source: source, size: size) {
            $0.setRenderPipelineState(pipeline)
            $0.setFragmentBytes(&params, length: MemoryLayout<EdgeAntialiasParams>.stride, index: 0)
        }
        var graded = 0
        for y in 96..<108 {
            for x in 8..<size - 8 {
                let value = drawn[y * size + x]
                if value > 0.15 && value < 0.85 { graded += 1 }
            }
        }
        // A CPU model of the pass grades 141 of these pixels with the
        // 51.5-pixel search and 69 with the earlier 23.5-pixel one.
        #expect(graded >= 110, "only \(graded) graded pixels")
    }
    @Test("Difference of Gaussians is its own mode: active without a kernel, drawn from its taps, saved only when changed")
    func differenceOfGaussiansMode() throws {
        var effect = ConvolutionEffect.off
        effect.mode = .differenceOfGaussians
        effect.kernelText = "not a kernel"
        effect.setStrength(0.8)
        #expect(effect.isActive && effect.usesTapList)

        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let json = String(decoding: try encoder.encode(effect), as: UTF8.self)
        #expect(json.contains(#""mode":"differenceOfGaussians""#))
        #expect(!json.contains("dogSize") && !json.contains("dogFollowsUpscaling"))
        var tuned = effect
        tuned.dogSize = 1.5
        tuned.dogLineWidth = 2.5
        tuned.dogThreshold = 0.03
        tuned.dogSoftness = 0.05
        tuned.dogSmoothing = 0.2
        tuned.dogFollowsUpscaling = false
        tuned.dogStyle = .blackout
        #expect(try JSONDecoder().decode(ConvolutionEffect.self, from: encoder.encode(tuned)) == tuned)
        // A mode written by a later version reads as the kernel.
        let future = #"{"enabled":true,"kernelSize":3,"kernelText":"1 1 1 1 1 1 1 1 1","strength":1,"mode":"bilateral"}"#
        #expect(try JSONDecoder().decode(ConvolutionEffect.self, from: Data(future.utf8)).mode == .kernel)
        // An off Difference of Gaussians is never mistaken for an untouched old default.
        var off = ConvolutionEffect()
        off.mode = .differenceOfGaussians
        #expect(!off.isUntouchedLegacyDefault)

        var wild = tuned
        wild.dogSize = 99
        wild.dogLineWidth = .nan
        wild.dogThreshold = -1
        wild.normalize()
        #expect(wild.dogSize == ConvolutionEffect.dogSizeRange.upperBound)
        #expect(wild.dogLineWidth == ConvolutionEffect.defaultDogLineWidth)
        #expect(wild.dogThreshold == ConvolutionEffect.dogThresholdRange.lowerBound)
    }

    @Test("The Difference of Gaussians program: two normalized Gaussians, spaced by Size times the upscale")
    func differenceOfGaussiansProgram() throws {
        var effect = ConvolutionEffect.off
        effect.mode = .differenceOfGaussians
        effect.setStrength(0.8)
        let taps = ConvolutionTapProgram.differenceOfGaussiansTaps
        #expect(taps.count == 49)
        #expect(abs(taps.map(\.z).reduce(0, +) - 1) < 1e-5)
        #expect(abs(taps.map(\.w).reduce(0, +) - 1) < 1e-5)
        #expect(taps.contains { $0.x == 0 && $0.y == 0 && $0.z > $0.w })

        let program = try #require(ConvolutionTapProgram(effect, upscaleFactor: 3))
        #expect(program.params.combine == 4 && program.params.count == 49 && program.params.blend == 0.8)
        #expect(program.params.sampleSpacing == 3 && program.params.ratio == ConvolutionEffect.dogRatio)
        #expect(program.params.lineWidth == ConvolutionEffect.defaultDogLineWidth && program.params.style == 0)
        var blackout = effect
        blackout.dogStyle = .blackout
        #expect(try #require(ConvolutionTapProgram(blackout, upscaleFactor: 3)).params.style == 1)
        effect.dogSize = 0.5
        #expect(try #require(ConvolutionTapProgram(effect, upscaleFactor: 2)).params.sampleSpacing == 1)
        effect.dogFollowsUpscaling = false
        #expect(try #require(ConvolutionTapProgram(effect, upscaleFactor: 2)).params.sampleSpacing == 0.5)
        // Nothing upscaled (or a nonsense factor): Size alone.
        effect.dogFollowsUpscaling = true
        #expect(try #require(ConvolutionTapProgram(effect, upscaleFactor: .nan)).params.sampleSpacing == 0.5)
        #expect(try #require(ConvolutionTapProgram(effect, upscaleFactor: 0.5)).params.sampleSpacing == 0.5)
    }

    @Test("Difference of Gaussians darkens a line along an edge and leaves flat colour as it was")
    func differenceOfGaussiansDrawsAnOutline() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let size = 32
        // A bright disc on black, blocky as if upscaled 2x.
        let source = try PostPassHarness.texture(device: device, size: size) { x, y in
            let bx = Float(x / 2 * 2) + 1, by = Float(y / 2 * 2) + 1
            return (bx - 16) * (bx - 16) + (by - 16) * (by - 16) < 81 ? 0.8 : 0
        }
        var effect = ConvolutionEffect.off
        effect.mode = .differenceOfGaussians
        effect.setStrength(1)
        effect.dogSmoothing = 0
        let program = try #require(ConvolutionTapProgram(effect, upscaleFactor: 2))
        let buffer = try #require(program.taps.withUnsafeBytes {
            device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared)
        })
        let pipeline = try ConvolutionTapFilter.buildPipeline(device: device, format: .rgba16Float, layout: .mono)
        let prepared = ConvolutionTapFilter.Prepared(params: program.params, taps: buffer, pipeline: pipeline)
        let image = try await PostPassHarness.render(device: device, source: source, size: size) {
            ConvolutionTapFilter.bind(prepared, to: $0)
        }
        // Flat inside and outside: unchanged.
        #expect(abs(image[16 * size + 16] - 0.8) < 0.01)
        #expect(abs(image[2 * size + 2]) < 0.01)
        // Along the rim, inside the disc: darker than the disc, never brighter.
        let rim = (0..<size * size).filter { index in
            let x = Float(index % size) + 0.5, y = Float(index / size) + 0.5
            let r = ((x - 16) * (x - 16) + (y - 16) * (y - 16)).squareRoot()
            return r > 7.5 && r < 9
        }
        #expect(rim.contains { image[$0] < 0.4 })
        #expect(image.allSatisfy { $0 <= 0.8 + 1e-3 })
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

extension ConvolutionEffectTests {
    @Test("A new convolution is off and starts from a 5×5 Outline with full Smoothing and 50% Anti-Aliasing")
    func newEffectDefaults() throws {
        let effect = ConvolutionEffect.off
        #expect(!effect.enabled && effect.strength == 0 && !effect.isActive)
        #expect(effect.kernelSize == 5)
        #expect(effect.parsedKernel.values == ConvolutionEffect.presetKernel(.outline, size: 5))
        #expect(effect.resolvedWeights.reduce(0, +) == 0)
        #expect(effect.smoothing == 1 && effect.antiAliasing == 0.5)
        #expect(LightingConfig().convolutionEffect == .off)
        // Raising Amount turns the default on.
        var raised = effect
        raised.setStrength(0.8)
        #expect(raised.isActive && raised.usesTapList)
        // Survives a save and load.
        #expect(try JSONDecoder().decode(ConvolutionEffect.self, from: JSONEncoder().encode(raised)) == raised)
        #expect(try JSONDecoder().decode(ConvolutionEffect.self, from: JSONEncoder().encode(effect)) == effect)
    }

    @Test("An untouched convolution from an older scene loads as the new default; a used one is kept")
    func legacyUntouchedDefaultMigrates() throws {
        let untouched = #"{"enabled":false,"kernelSize":3,"kernelText":"0 -1 0\n-1 5 -1\n0 -1 0","strength":0}"#
        #expect(try JSONDecoder().decode(ConvolutionEffect.self, from: Data(untouched.utf8)) == .off)
        let used = #"{"enabled":true,"kernelSize":3,"kernelText":"0 -1 0\n-1 5 -1\n0 -1 0","strength":0.8}"#
        #expect(try JSONDecoder().decode(ConvolutionEffect.self, from: Data(used.utf8)) == ConvolutionEffect.sharpen)
        let edited = #"{"enabled":false,"kernelSize":3,"kernelText":"0 1 0\n1 1 1\n0 1 0","strength":0}"#
        let kept = try JSONDecoder().decode(ConvolutionEffect.self, from: Data(edited.utf8))
        // No saved Smoothing: 0, as it was saved.
        #expect(kept.kernelSize == 3 && kept.smoothing == 0 && kept.antiAliasing == 0)
    }

    @Test("A preset keeps its shape when the size changes")
    func presetFollowsSize() {
        var effect = ConvolutionEffect.off
        for size in [3, 7, 1, 5] where size > 1 {
            effect.setKernelSize(size)
            #expect(effect.parsedKernel.values == ConvolutionEffect.presetKernel(.outline, size: size), "\(size)")
        }
    }

    /// The tap fragment's sum, on the CPU: bilinear reads in pixel
    /// coordinates (texel centres at i + 0.5), clamped to the edge.
    private static func bilinear(_ image: [Double], _ size: Int, _ x: Double, _ y: Double) -> Double {
        let px = x - 0.5, py = y - 0.5
        let x0 = px.rounded(.down), y0 = py.rounded(.down)
        let fx = px - x0, fy = py - y0
        func at(_ i: Int, _ j: Int) -> Double {
            image[min(max(j, 0), size - 1) * size + min(max(i, 0), size - 1)]
        }
        let i = Int(x0), j = Int(y0)
        return (1 - fx) * (1 - fy) * at(i, j) + fx * (1 - fy) * at(i + 1, j)
            + (1 - fx) * fy * at(i, j + 1) + fx * fy * at(i + 1, j + 1)
    }

    /// convolutionResult as written for combine 0 (spacing, smoothing, AA).
    private static func unfolded(_ effect: ConvolutionEffect, _ image: [Double], _ size: Int,
                                 _ cx: Double, _ cy: Double) -> Double {
        let samples = effect.antiAliasing > 0 ? 4 : 1
        var total = 0.0
        for j in 0..<samples {
            let o = 0.25 * Double(effect.antiAliasing)
            let ox = samples == 1 ? 0 : ((j & 1) != 0 ? o : -o)
            let oy = samples == 1 ? 0 : ((j & 2) != 0 ? o : -o)
            var result = 0.0
            for tap in effect.taps {
                let px = cx + ox + Double(tap.x) * Double(effect.sampleSpacing)
                let py = cy + oy + Double(tap.y) * Double(effect.sampleSpacing)
                let color: Double
                if effect.smoothing > 0 {
                    let a = 0.5 * Double(effect.smoothing)
                    color = 0.25 * (bilinear(image, size, px - a, py - a) + bilinear(image, size, px + a, py + a)
                                  + bilinear(image, size, px - a, py + a) + bilinear(image, size, px + a, py - a))
                } else {
                    color = bilinear(image, size, px, py)
                }
                result += color * Double(tap.weight)
            }
            total += max(result, 0)
        }
        return total / Double(samples)
    }

    /// The folded program, read the way the fragment reads it.
    private static func folded(_ program: ConvolutionTapProgram, _ image: [Double], _ size: Int,
                               _ cx: Double, _ cy: Double) -> Double {
        let subsamples = program.params.combine == 3 ? 4 : 1
        var results = [Double](repeating: 0, count: subsamples)
        for i in 0..<Int(program.params.count) {
            let a = program.taps[i * (subsamples == 4 ? 2 : 1)]
            let color = bilinear(image, size, cx + Double(a.x), cy + Double(a.y))
            if subsamples == 4 {
                let b = program.taps[i * 2 + 1]
                for (j, w) in [a.z, a.w, b.x, b.y].enumerated() { results[j] += color * Double(w) }
            } else {
                results[0] += color * Double(a.z)
            }
        }
        return results.map { max($0, 0) }.reduce(0, +) / Double(subsamples)
    }

    @Test("Smoothing and Anti-Aliasing fold into whole-pixel taps that draw the same image")
    func foldedSumMatchesUnfolded() throws {
        let size = 24
        let image = (0..<size * size).map { Double((($0 % size) * 7 + ($0 / size) * 3) % 11) / 8 }
        var cases: [ConvolutionEffect] = []
        var outline = ConvolutionEffect.off
        outline.setStrength(1)
        cases.append(outline)
        var wide = outline
        wide.sampleSpacing = 1.5
        wide.smoothing = 0.35
        wide.antiAliasing = 0.8
        cases.append(wide)
        var aaOnly = outline
        aaOnly.smoothing = 0
        cases.append(aaOnly)
        var large = outline
        large.setKernelSize(7)
        large.sampleSpacing = 0.75
        large.smoothing = 1
        large.antiAliasing = 1
        cases.append(large)
        for effect in cases {
            let program = try #require(ConvolutionTapProgram(effect))
            #expect(program.params.smoothing == 0 && program.params.antiAliasing == 0)
            #expect(program.params.combine == (effect.antiAliasing > 0 ? 3 : 0))
            var worst = 0.0
            for y in 6..<18 {
                for x in 6..<18 {
                    let cx = Double(x) + 0.5, cy = Double(y) + 0.5
                    worst = max(worst, abs(Self.unfolded(effect, image, size, cx, cy)
                                         - Self.folded(program, image, size, cx, cy)))
                }
            }
            #expect(worst < 1e-4, "\(effect.kernelSize) spacing \(effect.sampleSpacing)")
        }
        // The default reads 37 texels where the unfolded kernel read 208.
        let program = try #require(ConvolutionTapProgram(outline))
        #expect(program.params.count == 37 && program.taps.count == 74)
        // Folding that would read more is skipped: 3×3 sharpen with smoothing only.
        var small = ConvolutionEffect.sharpen
        small.smoothing = 0.5
        let unfoldedProgram = try #require(ConvolutionTapProgram(small))
        #expect(unfoldedProgram.params.smoothing == 0.5 && unfoldedProgram.params.count == 5)
        // Brightest and darkest are never folded.
        var brightest = outline
        brightest.applyPreset(.box)
        brightest.combine = .brightest
        #expect(try #require(ConvolutionTapProgram(brightest)).params.combine == 1)
    }

    @Test("A texel-centred pass reads the folded taps exactly, or Smoothing's merged reads")
    func alignedFormsMatchUnfolded() throws {
        var outline = ConvolutionEffect.off
        outline.setStrength(1)
        // Folded with anti-aliasing keeps the filtered reads (no aligned form):
        // exact reads measured slower for the per-subsample loop.
        let program = try #require(ConvolutionTapProgram(outline))
        #expect(program.params.combine == 3)
        if ConvolutionTapProgram.AlignedFetch.current == .exact {
            #expect(program.aligned == nil)
            // Without anti-aliasing: the same list, read exactly (combine 5).
            var plain = outline
            plain.antiAliasing = 0
            let plainProgram = try #require(ConvolutionTapProgram(plain))
            let aligned = try #require(plainProgram.aligned)
            #expect(plainProgram.params.combine == 0)
            #expect(aligned.params.combine == 5 && aligned.params.count == plainProgram.params.count)
            #expect(aligned.taps == nil)
        }

        // Smoothing 1 without anti-aliasing: Smoothing's 52 bilinear reads
        // of the 5×5 Outline land on 24 positions.
        outline.antiAliasing = 0
        let merged = try #require(ConvolutionTapProgram.mergedReads(outline.taps, effect: outline))
        #expect(merged.count == 24)
        let size = 24
        let image = (0..<size * size).map { Double((($0 % size) * 7 + ($0 / size) * 3) % 11) / 8 }
        var worst = 0.0
        for y in 6..<18 {
            for x in 6..<18 {
                let cx = Double(x) + 0.5, cy = Double(y) + 0.5
                let sum = merged.reduce(0.0) {
                    $0 + Self.bilinear(image, size, cx + Double($1.x), cy + Double($1.y)) * Double($1.z)
                }
                worst = max(worst, abs(Self.unfolded(outline, image, size, cx, cy) - max(sum, 0)))
            }
        }
        #expect(worst < 1e-4)
        // Anti-aliasing has no merged form.
        outline.antiAliasing = 0.5
        #expect(ConvolutionTapProgram.mergedReads(outline.taps, effect: outline) == nil)
    }
}
