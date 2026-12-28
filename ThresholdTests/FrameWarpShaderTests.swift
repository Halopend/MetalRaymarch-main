#if os(macOS)
import Metal
import Testing
@testable import Threshold

/// Runs the real frameWarpFragment (FrameWarp.h) on images whose in-between
/// frame is known exactly.
@Suite("Frame interpolation by reprojection")
struct FrameWarpShaderTests {
    private static let size = 256
    /// The surface at a current pixel was 16 pixels to the right a frame ago.
    private static let motion = Float(16) / Float(size)

    private static func pattern(_ u: Float) -> Float { 0.5 + 0.4 * sin(2 * .pi * 3 * u) }

    private struct Rig {
        let device: MTLDevice
        let queue: MTLCommandQueue
        let pipeline: MTLRenderPipelineState
        let tilePipeline: MTLRenderPipelineState

        init?() {
            guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue(),
                  let pipeline = try? PostPassPipeline.build(device: device, format: .rgba16Float,
                                                             fragment: "frameWarpFragment"),
                  let tilePipeline = try? PostPassPipeline.build(
                    device: device, format: ViewportFrameInterpolator.Engine.tileFormat,
                    fragment: "frameWarpTileFragment") else { return nil }
            self.device = device
            self.queue = queue
            self.pipeline = pipeline
            self.tilePipeline = tilePipeline
        }

        func texture(_ format: MTLPixelFormat, width: Int, height: Int, usage: MTLTextureUsage = .shaderRead) -> MTLTexture {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width,
                                                                      height: height, mipmapped: false)
            descriptor.usage = usage
            descriptor.storageMode = .shared
            return device.makeTexture(descriptor: descriptor)!
        }

        /// An image that varies along x only: grey level `level(u)` at texel centre u.
        func image(width: Int = FrameWarpShaderTests.size, height: Int = FrameWarpShaderTests.size,
                   _ level: (Float) -> Float) -> MTLTexture {
            let target = texture(.rgba16Float, width: width, height: height)
            var row = [Float16](repeating: 1, count: width * 4)
            for x in 0..<width {
                let value = Float16(level((Float(x) + 0.5) / Float(width)))
                row[x * 4] = value; row[x * 4 + 1] = value; row[x * 4 + 2] = value
            }
            var pixels: [Float16] = []
            for _ in 0..<height { pixels += row }
            target.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0,
                           withBytes: pixels, bytesPerRow: width * 8)
            return target
        }

        func uniformMotion(_ motion: SIMD2<Float>, width: Int = FrameWarpShaderTests.size,
                           height: Int = FrameWarpShaderTests.size) -> (motion: MTLTexture, depth: MTLTexture) {
            let motionTexture = texture(.rg16Float, width: width, height: height)
            var vectors = [Float16](repeating: 0, count: width * height * 2)
            for index in 0..<(width * height) {
                vectors[index * 2] = Float16(motion.x); vectors[index * 2 + 1] = Float16(motion.y)
            }
            motionTexture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0,
                                  withBytes: vectors, bytesPerRow: width * 4)
            let depthTexture = texture(.depth32Float, width: width, height: height)
            let depths = [Float](repeating: 0.5, count: width * height)
            depthTexture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0,
                                 withBytes: depths, bytesPerRow: width * 4)
            return (motionTexture, depthTexture)
        }

        /// Two surfaces: `foreground(u)` says where the nearer one is in the
        /// current frame. It moves by `motion`; the ground behind is still.
        func layeredMotion(width: Int, height: Int, motion: SIMD2<Float>,
                           foreground: (Float) -> Bool) -> (motion: MTLTexture, depth: MTLTexture) {
            let motionTexture = texture(.rg16Float, width: width, height: height)
            let depthTexture = texture(.depth32Float, width: width, height: height)
            var vectors = [Float16](repeating: 0, count: width * height * 2)
            var depths = [Float](repeating: 0.9, count: width * height)
            for y in 0..<height {
                for x in 0..<width where foreground((Float(x) + 0.5) / Float(width)) {
                    vectors[(y * width + x) * 2] = Float16(motion.x)
                    vectors[(y * width + x) * 2 + 1] = Float16(motion.y)
                    depths[y * width + x] = 0.2
                }
            }
            motionTexture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0,
                                  withBytes: vectors, bytesPerRow: width * 4)
            depthTexture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0,
                                 withBytes: depths, bytesPerRow: width * 4)
            return (motionTexture, depthTexture)
        }

        /// Encodes both passes as the renderer does and returns the command
        /// buffer, committed and finished.
        @discardableResult
        func warp(current: MTLTexture, previous: MTLTexture, motion: MTLTexture, depth: MTLTexture,
                  into output: MTLTexture, back: Float = 0.5) -> MTLCommandBuffer {
            let buffer = queue.makeCommandBuffer()!
            let tiles = ViewportFrameInterpolator.makeTileTexture(device: device, motionWidth: motion.width,
                                                                  motionHeight: motion.height)!
            let encoded = ViewportFrameInterpolator.encodeReprojection(
                commandBuffer: buffer, tilePipeline: tilePipeline, warpPipeline: pipeline,
                current: current, previous: previous, motion: motion, depth: depth,
                tiles: tiles, output: output, jitterPixels: .zero, back: back)
            precondition(encoded)
            buffer.commit()
            buffer.waitUntilCompleted()
            return buffer
        }

        /// The red channel of the middle row.
        func middleRow(_ output: MTLTexture) -> [Float] {
            var row = [Float16](repeating: 0, count: output.width * 4)
            output.getBytes(&row, bytesPerRow: output.width * 8,
                            from: MTLRegionMake2D(0, output.height / 2, output.width, 1), mipmapLevel: 0)
            return (0..<output.width).map { Float(row[$0 * 4]) }
        }
    }

    /// Largest error against `expected(u)` away from the left and right edges.
    private static func worstError(_ row: [Float], expected: (Float) -> Float) -> Float {
        (32..<(row.count - 32)).map { abs(row[$0] - expected((Float($0) + 0.5) / Float(row.count))) }.max() ?? 1
    }

    @Test("A pan lands halfway: each surface is shown half its motion from where it is now")
    func panLandsHalfway() throws {
        let rig = try #require(Rig())
        let current = rig.image(Self.pattern)
        // The surface at current u was at u + motion, so previous(u) = current(u - motion).
        let previous = rig.image { Self.pattern($0 - Self.motion) }
        let (motion, depth) = rig.uniformMotion(SIMD2(Self.motion, 0))
        let output = rig.texture(.rgba16Float, width: Self.size, height: Self.size, usage: [.renderTarget, .shaderRead])
        rig.warp(current: current, previous: previous, motion: motion, depth: depth, into: output)
        let row = rig.middleRow(output)
        // Halfway the surface from current q sits at q + motion/2: mid(u) = current(u - motion/2).
        #expect(Self.worstError(row) { Self.pattern($0 - Self.motion / 2) } < 0.01)
        // Not the current frame, and not the midpoint on the wrong side.
        #expect(Self.worstError(row, expected: Self.pattern) > 0.1)
        #expect(Self.worstError(row) { Self.pattern($0 + Self.motion / 2) } > 0.1)
    }

    @Test("A surface crossing still ground lands halfway, covering what it reaches and uncovering what it left")
    func nearerSurfaceCoversAndUncovers() throws {
        let rig = try #require(Rig())
        // A bright block over dark ground. It was 16 pixels further right a
        // frame ago, so it moves left: current [102.4, 153.6), previous
        // [118.4, 169.6), halfway [110.4, 161.6). Motion at half the size.
        let inBlock: (Float) -> Bool = { $0 >= 0.4 && $0 < 0.6 }
        let current = rig.image { inBlock($0) ? 0.8 : 0.2 }
        let previous = rig.image { inBlock($0 - Self.motion) ? 0.8 : 0.2 }
        let (motion, depth) = rig.layeredMotion(width: Self.size / 2, height: Self.size / 2,
                                                motion: SIMD2(Self.motion, 0), foreground: inBlock)
        let output = rig.texture(.rgba16Float, width: Self.size, height: Self.size, usage: [.renderTarget, .shaderRead])
        rig.warp(current: current, previous: previous, motion: motion, depth: depth, into: output)
        let row = rig.middleRow(output)
        func worst(_ range: ClosedRange<Int>, _ level: Float) -> Float { range.map { abs(row[$0] - level) }.max() ?? 1 }
        // The block's inside, wherever it is.
        #expect(worst(122...150, 0.8) < 0.02)
        // Ground the block covers now and did not halfway: only the previous frame shows it.
        #expect(worst(103...107, 0.2) < 0.02)
        // Ground now, block halfway: the nearer surface covers it.
        #expect(worst(155...158, 0.8) < 0.02)
        // Ground in both the current frame and halfway; the previous frame's block is not ghosted in.
        #expect(worst(165...168, 0.2) < 0.02)
        #expect(worst(90...99, 0.2) < 0.02)
    }

    @Test("Motion at a quarter and a tenth of the image size (iPhone and iPad render scales) still lands a pan halfway",
          arguments: [4, 10])
    func coarseMotionLandsHalfway(divisor: Int) throws {
        let rig = try #require(Rig())
        let current = rig.image(Self.pattern)
        let previous = rig.image { Self.pattern($0 - Self.motion) }
        let (motion, depth) = rig.uniformMotion(SIMD2(Self.motion, 0), width: Self.size / divisor, height: Self.size / divisor)
        let output = rig.texture(.rgba16Float, width: Self.size, height: Self.size, usage: [.renderTarget, .shaderRead])
        rig.warp(current: current, previous: previous, motion: motion, depth: depth, into: output)
        #expect(Self.worstError(rig.middleRow(output)) { Self.pattern($0 - Self.motion / 2) } < 0.01)
    }

    @Test("A frame shown a third of the time before the rendered one is drawn a third of the way back")
    func unevenPairLandsWhereItIsShown() throws {
        let rig = try #require(Rig())
        let current = rig.image(Self.pattern)
        let previous = rig.image { Self.pattern($0 - Self.motion) }
        let (motion, depth) = rig.uniformMotion(SIMD2(Self.motion, 0))
        let output = rig.texture(.rgba16Float, width: Self.size, height: Self.size, usage: [.renderTarget, .shaderRead])
        rig.warp(current: current, previous: previous, motion: motion, depth: depth, into: output, back: 1.0 / 3.0)
        #expect(Self.worstError(rig.middleRow(output)) { Self.pattern($0 - Self.motion / 3) } < 0.01)
    }

    @Test("What stays put on screen while the surface under it moves is not dragged along")
    func screenFixedOutlineStaysPut() throws {
        let rig = try #require(Rig())
        // The motion says the surface slid; the picture did not (a cut or a
        // reflection that follows the eye).
        let block: (Float) -> Float = { $0 >= 0.4 && $0 < 0.6 ? 0.8 : 0.2 }
        let image = rig.image(block)
        let (motion, depth) = rig.uniformMotion(SIMD2(Self.motion, 0))
        let output = rig.texture(.rgba16Float, width: Self.size, height: Self.size, usage: [.renderTarget, .shaderRead])
        rig.warp(current: image, previous: image, motion: motion, depth: depth, into: output)
        let row = rig.middleRow(output)
        // Dragged, its left edge (102) would move to 110 and its right (154) to 162.
        #expect((104...108).allSatisfy { abs(row[$0] - 0.8) < 0.02 })
        #expect((156...160).allSatisfy { abs(row[$0] - 0.2) < 0.02 })
    }

    @Test("With no motion and equal frames the image passes through")
    func stillImagePassesThrough() throws {
        let rig = try #require(Rig())
        let current = rig.image(Self.pattern)
        let (motion, depth) = rig.uniformMotion(.zero)
        let output = rig.texture(.rgba16Float, width: Self.size, height: Self.size, usage: [.renderTarget, .shaderRead])
        rig.warp(current: current, previous: current, motion: motion, depth: depth, into: output)
        #expect(Self.worstError(rig.middleRow(output), expected: Self.pattern) < 0.005)
    }

    @Test("A half-pixel slide keeps a one-pixel line's contrast: generated frames are not softer")
    func fractionalShiftStaysSharp() throws {
        let rig = try #require(Rig())
        // A smooth wave with a 6-pixel period, slid by one pixel: the frame
        // halfway is read half a pixel off the grid. Bilinear would return
        // 0.87 of the wave's amplitude; Catmull-Rom keeps about 0.98.
        let wave: (Float) -> Float = { 0.5 + 0.3 * sin(2 * .pi * $0 * Float(Self.size) / 6) }
        let shift = Float(1) / Float(Self.size)
        let current = rig.image(wave)
        let previous = rig.image { wave($0 - shift) }
        let (motion, depth) = rig.uniformMotion(SIMD2(shift, 0))
        let output = rig.texture(.rgba16Float, width: Self.size, height: Self.size, usage: [.renderTarget, .shaderRead])
        rig.warp(current: current, previous: previous, motion: motion, depth: depth, into: output)
        #expect(Self.worstError(rig.middleRow(output)) { wave($0 - shift / 2) } < 0.015)
    }

    @Test("Nothing moved but the picture changed: the two frames are cross-faded")
    func stillCameraCrossFades() throws {
        let rig = try #require(Rig())
        let current = rig.image { _ in 0.8 }
        let previous = rig.image { _ in 0.2 }
        let (motion, depth) = rig.uniformMotion(.zero)
        let output = rig.texture(.rgba16Float, width: Self.size, height: Self.size, usage: [.renderTarget, .shaderRead])
        rig.warp(current: current, previous: previous, motion: motion, depth: depth, into: output)
        #expect(Self.worstError(rig.middleRow(output)) { _ in 0.5 } < 0.01)
    }

    @Test("Where the previous frame shows something else it is left out, not ghosted in")
    func mismatchUsesCurrentOnly() throws {
        let rig = try #require(Rig())
        let current = rig.image(Self.pattern)
        let previous = rig.image { _ in 0 }
        let (motion, depth) = rig.uniformMotion(SIMD2(Self.motion, 0))
        let output = rig.texture(.rgba16Float, width: Self.size, height: Self.size, usage: [.renderTarget, .shaderRead])
        rig.warp(current: current, previous: previous, motion: motion, depth: depth, into: output)
        // A 50/50 blend with black would be off by up to 0.45.
        #expect(Self.worstError(rig.middleRow(output)) { Self.pattern($0 - Self.motion / 2) } < 0.01)
    }

    @Test("A full Retina frame costs a few milliseconds at most, also where every block borders another motion")
    func costAtDisplaySize() throws {
        let rig = try #require(Rig())
        let (width, height) = (3024, 1964)
        let current = rig.image(width: width, height: height, Self.pattern)
        let previous = rig.image(width: width, height: height) { Self.pattern($0 - Self.motion) }
        let output = rig.texture(.rgba16Float, width: width, height: height, usage: [.renderTarget, .shaderRead])
        // The fastest of many: whatever else uses the GPU only adds time.
        func cost(_ fields: (motion: MTLTexture, depth: MTLTexture)) -> Double {
            (0..<40).map { _ in
                let buffer = rig.warp(current: current, previous: previous, motion: fields.motion, depth: fields.depth, into: output)
                return (buffer.gpuEndTime - buffer.gpuStartTime) * 1000
            }.min()!
        }
        let smooth = cost(rig.uniformMotion(SIMD2(Self.motion, 0), width: width / 2, height: height / 2))
        // Stripes 12 texels wide: edges in reach of every pixel.
        let busy = cost(rig.layeredMotion(width: width / 2, height: height / 2, motion: SIMD2(Self.motion, 0)) {
            Int($0 * Float(width / 2)) / 12 % 2 == 0
        })
        print(String(format: "🧪 frameWarp %dx%d: GPU %.2f ms smooth, %.2f ms all edges on ", width, height, smooth, busy) + rig.device.name)
        // MTLFXFrameInterpolator took 15 ms at this size on an M1 Pro.
        // The limits are for a real Mac: 2.4 and 3.0 ms on an M1 Pro. GitHub's
        // virtual GPU takes twice as long, 4.9 to 5.2 and 5.9 to 6.9 ms.
        let slowdown = rig.device.name.localizedCaseInsensitiveContains("paravirtual") ? 2.0 : 1.0
        #expect(smooth < 5 * slowdown)
        #expect(busy < 10 * slowdown)
    }
}
#endif
