import Metal
import simd

public struct Frame {
    var eye = SIMD4<Float>(), right = SIMD4<Float>(), up = SIMD4<Float>(), forward = SIMD4<Float>(), light = SIMD4<Float>()
    var pixel: Float = 0, far: Float = 200, size = SIMD2<UInt32>()
}

/// What the geometry pass leaves for the look pass, one per pixel.
public struct Record: Sendable {
    public var t: Float, normal: UInt32, owner: UInt32, light: Float
    public static let nothing: UInt32 = 0xffff_ffff
}

public final class Renderer {
    public struct Options: Sendable {
        public var strategy = Strategy.solved, sharesRays = true
        public init(strategy: Strategy = .solved, sharesRays: Bool = true) { self.strategy = strategy; self.sharesRays = sharesRays }
    }
    public struct Timing: Sendable { public var geometry = 0.0, look = 0.0; public var total: Double { geometry + look } }

    public let device: MTLDevice
    /// Geometry programs built so far. A value or look edit must not raise it.
    public private(set) var geometryCompiles = 0
    public private(set) var lastCompileSeconds = 0.0
    private let queue: MTLCommandQueue, lookPipeline: MTLComputePipelineState, showPipeline: MTLComputePipelineState
    private var programs: [String: (blocks: MTLComputePipelineState, geometry: MTLComputePipelineState)] = [:]
    private var width = 0, height = 0, blockBuffers: [MTLBuffer] = []
    public private(set) var records: MTLBuffer!, picture: MTLBuffer!
    private static let blockSizes: [UInt32] = [16, 4, 2]

    public init(device: MTLDevice) throws {
        self.device = device
        queue = device.makeCommandQueue()!
        let library = try device.makeLibrary(source: ShaderLibrary.look, options: nil)
        lookPipeline = try device.makeComputePipelineState(function: library.makeFunction(name: "look")!)
        showPipeline = try device.makeComputePipelineState(function: library.makeFunction(name: "show")!)
    }

    private func program(_ compiled: CompiledScene) throws -> (blocks: MTLComputePipelineState, geometry: MTLComputePipelineState) {
        if let known = programs[compiled.geometrySource] { return known }
        let start = ContinuousClock.now
        let library = try device.makeLibrary(source: compiled.geometrySource, options: nil)
        let built = (blocks: try device.makeComputePipelineState(function: library.makeFunction(name: "blocks")!),
                     geometry: try device.makeComputePipelineState(function: library.makeFunction(name: "geometry")!))
        geometryCompiles += 1
        lastCompileSeconds = (ContinuousClock.now - start) / .seconds(1)
        programs[compiled.geometrySource] = built
        return built
    }

    private func resize(_ w: Int, _ h: Int) {
        guard w != width || h != height else { return }
        (width, height) = (w, h)
        records = device.makeBuffer(length: w * h * MemoryLayout<Record>.stride, options: .storageModeShared)
        picture = device.makeBuffer(length: w * h * 4, options: .storageModeShared)
        blockBuffers = Self.blockSizes.map { device.makeBuffer(length: ((w + Int($0) - 1) / Int($0)) * ((h + Int($0) - 1) / Int($0)) * 4, options: .storageModePrivate)! }
    }

    /// Draws the scene and waits. The picture is in `picture`, 8-bit RGBA; the hit record in `records`.
    @discardableResult
    public func render(_ scene: Scene, camera: Camera, width: Int, height: Int, options: Options = Options()) throws -> Timing {
        resize(width, height)
        let compiled = SceneCompiler.compile(scene, strategy: options.strategy), program = try program(compiled)
        let arena = SceneCompiler.pack(scene)
        precondition(arena.count == compiled.wordCount, "program and arena layout must match")
        let forward = simd_normalize(camera.target - camera.eye), right = simd_normalize(simd_cross(forward, SIMD3(0, 1, 0)))
        var frame = Frame(eye: SIMD4(camera.eye, 0), right: SIMD4(right, 0), up: SIMD4(simd_cross(right, forward), 0), forward: SIMD4(forward, 0), light: SIMD4(scene.light, 0))
        frame.pixel = 2 * tan(camera.fieldOfView / 2) / Float(height); frame.size = SIMD2(UInt32(width), UInt32(height))
        var timing = Timing()

        timing.geometry = run { encoder in
            encoder.setBytes(&frame, length: MemoryLayout<Frame>.stride, index: 0)
            encoder.setBytes(arena, length: arena.count * 4, index: 1)
            var parent: UInt32 = 0
            encoder.setBuffer(blockBuffers[0], offset: 0, index: 3)
            if options.sharesRays && compiled.hasMarchedNodes {
                for (i, block) in Self.blockSizes.enumerated() {
                    var pass = SIMD2<UInt32>(block, parent)
                    encoder.setComputePipelineState(program.blocks)
                    encoder.setBytes(&pass, length: 8, index: 2)
                    encoder.setBuffer(blockBuffers[max(i - 1, 0)], offset: 0, index: 3); encoder.setBuffer(blockBuffers[i], offset: 0, index: 4)
                    dispatch(encoder, (width + Int(block) - 1) / Int(block), (height + Int(block) - 1) / Int(block))
                    parent = block
                }
                encoder.setBuffer(blockBuffers.last!, offset: 0, index: 3)
            }
            var pass = SIMD2<UInt32>(1, parent)
            encoder.setComputePipelineState(program.geometry)
            encoder.setBytes(&pass, length: 8, index: 2); encoder.setBuffer(records, offset: 0, index: 4)
            dispatch(encoder, width, height)
        }
        struct Look { var sky: SIMD4<Float>, ambient: Float, count: UInt32, pad = SIMD2<Float>() }
        var look = Look(sky: SIMD4(scene.sky, 0), ambient: scene.ambient, count: UInt32(scene.nodes.count))
        let colors = scene.nodes.map { SIMD4($0.color, 1) } + [SIMD4<Float>()]
        timing.look = run { encoder in
            encoder.setComputePipelineState(lookPipeline)
            encoder.setBytes(&frame, length: MemoryLayout<Frame>.stride, index: 0); encoder.setBytes(&look, length: MemoryLayout<Look>.stride, index: 1)
            encoder.setBytes(colors, length: colors.count * 16, index: 2); encoder.setBuffer(records, offset: 0, index: 3); encoder.setBuffer(picture, offset: 0, index: 4)
            dispatch(encoder, width, height)
        }
        return timing
    }

    /// Copies the last picture to a texture of the same size and shows it. Returns nil when the sizes differ.
    @discardableResult
    public func show(on drawable: MTLDrawable?, texture: MTLTexture) -> MTLCommandBuffer? {
        guard let picture, texture.width == width, texture.height == height else { return nil }
        let command = queue.makeCommandBuffer()!, encoder = command.makeComputeCommandEncoder()!
        encoder.setComputePipelineState(showPipeline)
        encoder.setBuffer(picture, offset: 0, index: 0); encoder.setTexture(texture, index: 0)
        dispatch(encoder, width, height)
        encoder.endEncoding()
        if let drawable { command.present(drawable) }
        command.commit()
        return command
    }

    private func dispatch(_ encoder: MTLComputeCommandEncoder, _ w: Int, _ h: Int) {
        encoder.dispatchThreads(MTLSize(width: w, height: h, depth: 1), threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
    }
    private func run(_ body: (MTLComputeCommandEncoder) -> Void) -> Double {
        let command = queue.makeCommandBuffer()!, encoder = command.makeComputeCommandEncoder()!
        body(encoder); encoder.endEncoding(); command.commit(); command.waitUntilCompleted()
        precondition(command.status == .completed, "\(String(describing: command.error))")
        return (command.gpuEndTime - command.gpuStartTime) * 1000
    }
}
