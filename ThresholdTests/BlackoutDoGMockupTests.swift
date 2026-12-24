#if os(macOS)
import CoreGraphics
import Foundation
import ImageIO
import Metal
import simd
import Testing
import UniformTypeIdentifiers
@testable import Threshold

/// Mockups for comparing the Blackout scene's filter with Difference of
/// Gaussians, on the scene's own geometry.
///
/// The Blackout scene file is drawn by the compositor's scene shader (through
/// `StereoSceneFixture`, eye 0) from one camera: once at full size and once at
/// 1/2, 1/3 and 1/4 of it, each enlarged back with a bilinear upscale. Every
/// image is then run through the real output pass (`macTapConvolutionFragment`,
/// the same `convolutionResult` the Vision Pro pass runs):
///
///   columns: input · the scene's own kernel · DoG Blackout · DoG Ink
///   rows:    full size · 2× · 3× · 4×
///
/// The PNGs are attached to the test (Xcode: Report navigator → the test →
/// Attachments) and written to `THRESHOLD_MOCKUP_DIR`, or the temporary
/// folder, whose path is printed. `THRESHOLD_MOCKUP_HEAD` ("x,y,z") and
/// `THRESHOLD_MOCKUP_YAW` (radians) move the camera.
///
/// The bilinear upscale stands in for MetalFX, which reconstructs edges more
/// sharply, so the stair steps here are a worst case.
@Suite("Mockups: Blackout and Difference of Gaussians", .serialized)
struct BlackoutDoGMockupTests {
    static let outputSize = 480
    static let factors = [2, 3, 4]
    static let sceneName = "Blackout_1FA4018F"

    @Test("Blackout scene at full size, 2×, 3× and 4×: its kernel, DoG Blackout and DoG Ink")
    func blackoutMockups() async throws {
        let preset = try Self.loadScene()
        let device = try #require(MTLCreateSystemDefaultDevice())
        let pipeline = try ConvolutionTapFilter.buildPipeline(device: device, format: .rgba16Float, layout: .mono)

        // The scene's own filter, padded to 7×7 so it draws through the same
        // tap pass (a padded kernel draws what the compact pass draws; see
        // ConvolutionEffectTests.stereoTapListMatchesCompactKernel).
        var sceneKernel = try #require(preset.sceneState?.lighting.convolutionEffect ?? preset.convolutionEffect)
        try #require(sceneKernel.isActive && sceneKernel.mode == .kernel, "The Blackout scene's convolution is not on")
        if !sceneKernel.usesTapList { sceneKernel.setKernelSize(7) }

        var dogBlackout = ConvolutionEffect.off
        dogBlackout.mode = .differenceOfGaussians
        dogBlackout.dogStyle = .blackout
        dogBlackout.setStrength(1)
        var dogInk = ConvolutionEffect.off
        dogInk.mode = .differenceOfGaussians
        dogInk.dogLineWidth = 2
        dogInk.setStrength(0.8)

        let full = try await Self.render(preset, size: Self.outputSize)
        var rows: [[Image]] = []
        for factor in [1] + Self.factors {
            let input = factor == 1 ? full
                : Self.bilinearUpscale(try await Self.render(preset, size: Self.outputSize / factor), by: factor)
            let filtered = try [sceneKernel, dogBlackout, dogInk].map {
                try Self.filter(input, with: $0, upscaleFactor: Float(factor), device: device, pipeline: pipeline)
            }
            rows.append([input] + filtered)
        }
        #expect(full.pixels.contains { $0.x + $0.y + $0.z > 0.05 }, "The camera sees no geometry; set THRESHOLD_MOCKUP_HEAD")

        let folder = Self.outputFolder()
        let names = ["input", "scene-kernel", "dog-blackout", "dog-ink"]
        for (rowIndex, row) in rows.enumerated() {
            let label = rowIndex == 0 ? "full" : "\(Self.factors[rowIndex - 1])x"
            for (column, image) in row.enumerated() {
                try Self.save(image, named: "blackout-\(label)-\(names[column]).png", in: folder)
            }
        }
        try Self.save(Image.grid(rows), named: "blackout-sheet.png", in: folder)
        // A 3× enlargement of the same central crop from every image.
        let crop = Self.outputSize / 4
        let origin = SIMD2(Self.outputSize / 2 - crop / 2, Self.outputSize / 2 - crop / 2)
        try Self.save(Image.grid(rows.map { $0.map { $0.cropped(origin: origin, size: crop).enlarged(by: 3) } }),
                      named: "blackout-sheet-zoom.png", in: folder)
        print("Blackout mockups: \(folder.path)")
    }

    // MARK: - Scene

    static func loadScene() throws -> FractalPreset {
        let bundled = Bundle.main.url(forResource: sceneName, withExtension: "thresh")
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Threshold/Examples/Scenes/\(sceneName).thresh")
        let url = try #require(bundled ?? (FileManager.default.fileExists(atPath: source.path) ? source : nil),
                               "\(sceneName).thresh is neither in the app bundle nor next to the tests")
        // A bundled scene names its effects; the app supplies them on opening.
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try SceneFileCodec.decode(FractalPreset.self, from: Data(contentsOf: url), decoder: decoder)
            .resolved(in: .shipped).scene
    }

    static var head: SIMD3<Float> {
        let parts = ProcessInfo.processInfo.environment["THRESHOLD_MOCKUP_HEAD"]?
            .split(separator: ",").compactMap { Float($0.trimmingCharacters(in: .whitespaces)) } ?? []
        return parts.count == 3 ? SIMD3(parts[0], parts[1], parts[2]) : FoveatedUpscaleTests.head
    }

    static var yaw: Float {
        ProcessInfo.processInfo.environment["THRESHOLD_MOCKUP_YAW"].flatMap { Float($0) } ?? FoveatedUpscaleTests.yaw
    }

    /// Eye 0 of the scene drawn at `size` × `size` with a uniform rate map:
    /// the same camera and field of view at every size, so only the pixel
    /// count changes.
    static func render(_ preset: FractalPreset, size: Int) async throws -> Image {
        let scene = try #require(try await StereoSceneFixture.make(colorFormat: .rgba16Float, screenSize: size) {
            preset.apply(to: $0)
        })
        let device = scene.device
        let map = try scene.rateMap(layers: [([1, 1], [1, 1]), ([1, 1], [1, 1])])
        // A uniform map renders the logical size 1:1 from the top-left; the
        // physical size may be rounded up past it.
        let physical = map.physicalSize(layer: 0)
        try #require(physical.width >= size && physical.height >= size)
        let color = try scene.arrayTexture(.rgba16Float, width: physical.width, height: physical.height)
        let depth = try scene.arrayTexture(.depth32Float, width: physical.width, height: physical.height)
        let eyes = scene.eyes(head: head, yaw: yaw)
        let uniforms = try scene.uniformsBuffer(eyes)
        let guide = MarchGuide(device: device, eyeCount: 2)
        let sceneDepth = try scene.depthState(.less)
        try await scene.run { command in
            let params = guide.beginStereoFrame(eyes: eyes, eyeCount: 2, viewportWidth: size, viewportHeight: size)
            guide.encodeClear(commandBuffer: command)
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = color
            pass.colorAttachments[0].loadAction = .clear
            pass.colorAttachments[0].storeAction = .store
            pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
            pass.depthAttachment.texture = depth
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
            encoder.setViewports([scene.screenViewport, scene.screenViewport])
            var mappings = (0..<2).map {
                MTLVertexAmplificationViewMapping(viewportArrayIndexOffset: UInt32($0),
                                                  renderTargetArrayIndexOffset: UInt32($0))
            }
            encoder.setVertexAmplificationCount(2, viewMappings: &mappings)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: StereoSceneFixture.wallVertexCount)
            encoder.endEncoding()
            guide.encodeReduce(commandBuffer: command)
        }
        let read = try await scene.readColor(color, slice: 0, width: size, height: size)
        return Image(width: size, height: size, pixels: read.pixels.map { SIMD3($0.x, $0.y, $0.z) })
    }

    // MARK: - Filtering

    /// Pixel centres of the output map to (x + 0.5) / factor − 0.5 in the
    /// source, clamped to its edge: a plain bilinear enlargement.
    static func bilinearUpscale(_ image: Image, by factor: Int) -> Image {
        let size = image.width * factor
        var pixels = [SIMD3<Float>](repeating: .zero, count: size * size)
        func at(_ x: Int, _ y: Int) -> SIMD3<Float> {
            image.pixels[min(max(y, 0), image.height - 1) * image.width + min(max(x, 0), image.width - 1)]
        }
        for y in 0..<size {
            let sy = (Float(y) + 0.5) / Float(factor) - 0.5
            let y0 = Int(sy.rounded(.down)), fy = sy - sy.rounded(.down)
            for x in 0..<size {
                let sx = (Float(x) + 0.5) / Float(factor) - 0.5
                let x0 = Int(sx.rounded(.down)), fx = sx - sx.rounded(.down)
                let top = at(x0, y0) * (1 - fx) + at(x0 + 1, y0) * fx
                let bottom = at(x0, y0 + 1) * (1 - fx) + at(x0 + 1, y0 + 1) * fx
                pixels[y * size + x] = top * (1 - fy) + bottom * fy
            }
        }
        return Image(width: size, height: size, pixels: pixels)
    }

    static func filter(_ image: Image, with effect: ConvolutionEffect, upscaleFactor: Float,
                       device: MTLDevice, pipeline: MTLRenderPipelineState) throws -> Image {
        let program = try #require(ConvolutionTapProgram(effect, upscaleFactor: upscaleFactor))
        let taps = program.taps.isEmpty ? [SIMD4<Float>.zero] : program.taps
        let buffer = try #require(taps.withUnsafeBytes {
            device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared)
        })
        let prepared = ConvolutionTapFilter.Prepared(params: program.params, taps: buffer, pipeline: pipeline)

        func texture() throws -> MTLTexture {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .rgba16Float, width: image.width, height: image.height, mipmapped: false)
            descriptor.storageMode = .shared
            descriptor.usage = [.renderTarget, .shaderRead]
            return try #require(device.makeTexture(descriptor: descriptor))
        }
        let source = try texture()
        var upload = [Float16](repeating: 1, count: image.pixels.count * 4)
        for (index, pixel) in image.pixels.enumerated() {
            upload[index * 4] = Float16(pixel.x)
            upload[index * 4 + 1] = Float16(pixel.y)
            upload[index * 4 + 2] = Float16(pixel.z)
        }
        upload.withUnsafeBytes {
            source.replace(region: MTLRegionMake2D(0, 0, image.width, image.height), mipmapLevel: 0,
                           withBytes: $0.baseAddress!, bytesPerRow: image.width * 8)
        }
        let output = try texture()
        let queue = try #require(device.makeCommandQueue())
        let command = try #require(queue.makeCommandBuffer())
        let descriptor = MTLRenderPassDescriptor()
        descriptor.colorAttachments[0].texture = output
        descriptor.colorAttachments[0].loadAction = .dontCare
        descriptor.colorAttachments[0].storeAction = .store
        let encoder = try #require(command.makeRenderCommandEncoder(descriptor: descriptor))
        ConvolutionTapFilter.bind(prepared, to: encoder)
        encoder.setFragmentTexture(source, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        command.commit()
        command.waitUntilCompleted()
        try #require(command.status == .completed, "\(String(describing: command.error))")
        var readback = [Float16](repeating: 0, count: image.pixels.count * 4)
        readback.withUnsafeMutableBytes {
            output.getBytes($0.baseAddress!, bytesPerRow: image.width * 8,
                            from: MTLRegionMake2D(0, 0, image.width, image.height), mipmapLevel: 0)
        }
        let pixels: [SIMD3<Float>] = (0..<image.pixels.count).map { (index: Int) -> SIMD3<Float> in
            let offset = index * 4
            let r = Float(readback[offset])
            let g = Float(readback[offset + 1])
            let b = Float(readback[offset + 2])
            return SIMD3<Float>(r, g, b)
        }
        return Image(width: image.width, height: image.height, pixels: pixels)
    }

    // MARK: - Output

    static func outputFolder() -> URL {
        let base = ProcessInfo.processInfo.environment["THRESHOLD_MOCKUP_DIR"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.temporaryDirectory.appendingPathComponent("ThresholdMockups")
        let folder = base.appendingPathComponent("Blackout")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    static func save(_ image: Image, named name: String, in folder: URL) throws {
        let png = try image.pngData()
        Attachment.record(png, named: name)
        try? png.write(to: folder.appendingPathComponent(name))
    }

    /// Linear-light RGB, row-major.
    struct Image {
        var width: Int
        var height: Int
        var pixels: [SIMD3<Float>]

        static func grid(_ rows: [[Image]]) -> Image {
            let cellWidth = rows.flatMap { $0 }.map(\.width).max() ?? 0
            let cellHeight = rows.flatMap { $0 }.map(\.height).max() ?? 0
            let columns = rows.map(\.count).max() ?? 0
            let gap = 4
            let width = columns * cellWidth + (columns - 1) * gap
            let height = rows.count * cellHeight + (rows.count - 1) * gap
            var pixels = [SIMD3<Float>](repeating: SIMD3(0.25, 0.25, 0.25), count: width * height)
            for (r, row) in rows.enumerated() {
                for (c, cell) in row.enumerated() {
                    let ox = c * (cellWidth + gap), oy = r * (cellHeight + gap)
                    for y in 0..<cell.height {
                        for x in 0..<cell.width {
                            pixels[(oy + y) * width + ox + x] = cell.pixels[y * cell.width + x]
                        }
                    }
                }
            }
            return Image(width: width, height: height, pixels: pixels)
        }

        func cropped(origin: SIMD2<Int>, size: Int) -> Image {
            var out = [SIMD3<Float>]()
            out.reserveCapacity(size * size)
            for y in 0..<size {
                for x in 0..<size {
                    out.append(pixels[min(origin.y + y, height - 1) * width + min(origin.x + x, width - 1)])
                }
            }
            return Image(width: size, height: size, pixels: out)
        }

        /// Nearest-neighbour, so the pixels stay visible.
        func enlarged(by factor: Int) -> Image {
            let w = width * factor, h = height * factor
            var out = [SIMD3<Float>](repeating: .zero, count: w * h)
            for y in 0..<h {
                for x in 0..<w { out[y * w + x] = pixels[(y / factor) * width + x / factor] }
            }
            return Image(width: w, height: h, pixels: out)
        }

        /// sRGB-encoded 8-bit PNG.
        func pngData() throws -> Data {
            func encode(_ linear: Float) -> UInt8 {
                let v = min(max(linear.isFinite ? linear : 0, 0), 1)
                let s = v <= 0.0031308 ? v * 12.92 : 1.055 * pow(v, 1 / 2.4) - 0.055
                return UInt8((s * 255).rounded())
            }
            var bytes = [UInt8](repeating: 255, count: width * height * 4)
            for (index, pixel) in pixels.enumerated() {
                bytes[index * 4] = encode(pixel.x)
                bytes[index * 4 + 1] = encode(pixel.y)
                bytes[index * 4 + 2] = encode(pixel.z)
            }
            let provider = try #require(CGDataProvider(data: Data(bytes) as CFData))
            let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
            let image = try #require(CGImage(
                width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
            let data = NSMutableData()
            let destination = try #require(CGImageDestinationCreateWithData(
                data as CFMutableData, UTType.png.identifier as CFString, 1, nil))
            CGImageDestinationAddImage(destination, image, nil)
            try #require(CGImageDestinationFinalize(destination))
            return data as Data
        }
    }
}
#endif
