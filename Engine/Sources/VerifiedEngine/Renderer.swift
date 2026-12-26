import Metal
import simd

public struct Frame {
    var eye = SIMD4<Float>(), right = SIMD4<Float>(), up = SIMD4<Float>(), forward = SIMD4<Float>(), light = SIMD4<Float>()
    var lightRight = SIMD4<Float>(), lightUp = SIMD4<Float>(), marched = SIMD4<Float>()
    /// The clearing: radius, squareness, fade, strength.
    var clearing = SIMD4<Float>()
    var pixel: Float = 0, far: Float = 200, size = SIMD2<UInt32>()
    var lightCells: UInt32 = 0
    /// The shortest step any formula asks for. Hits are as near as with full steps.
    var step: Float = 1
    var shadows: UInt32 = 1, hitSize: Float = 0.5
    var steps: UInt32 = 1000, pad = (UInt32(0), UInt32(0), UInt32(0))
}

/// What the geometry pass leaves for the look pass, one per pixel.
public struct Record: Sendable {
    public var t: Float, normal: UInt32
    /// The node's place in the scene, with the level of a repeat above it.
    var hit: UInt32
    public var light: Float
    public var owner: UInt32 { hit == Self.nothing ? hit : hit & 0xff_ffff }
    /// 0 is the shape a repeat starts from, 1 its first copies.
    public var level: Int { hit == Self.nothing ? 0 : Int(hit >> 24) }
    public static let nothing: UInt32 = 0xffff_ffff
}

public final class Renderer {
    public struct Options: Sendable {
        public var strategy = Strategy.solved, sharesRays = true, sharesShadows = true, castsShadows = true
        /// How near counts as a hit, in pixels.
        public var hitSize: Float
        /// The most steps a ray may take. One that runs out draws nothing.
        public var steps: Int
        /// Compiles the scene's values into the program: for one that is finished.
        public var isLocked: Bool
        /// Solves solid repeats behind folds instead of marching them: exact edges, for about twice the time.
        public var solvesFolds: Bool
        public init(strategy: Strategy = .solved, solvesFolds: Bool = false, sharesRays: Bool = true, sharesShadows: Bool = true, castsShadows: Bool = true, hitSize: Float = 0.5, steps: Int = 1000, isLocked: Bool = false) {
            self.isLocked = isLocked; self.solvesFolds = solvesFolds
            self.hitSize = hitSize; self.steps = steps; self.castsShadows = castsShadows; self.strategy = strategy; self.sharesRays = sharesRays; self.sharesShadows = sharesShadows
        }
    }
    public struct Timing: Sendable { public var light = 0.0, geometry = 0.0, look = 0.0; public var total: Double { light + geometry + look } }

    public let device: MTLDevice
    /// Geometry programs built so far. A value or look edit must not raise it.
    public private(set) var geometryCompiles = 0
    public private(set) var lastCompileSeconds = 0.0
    private let queue: MTLCommandQueue, lookPipeline: MTLComputePipelineState, showPipeline: MTLComputePipelineState
    private struct Program { let blocks, lightBlocks, geometry: MTLComputePipelineState, nearby: MTLComputePipelineState? }
    private var programs: [String: Program] = [:]
    /// Source that did not compile, so a window asking 60 times a second is told, not kept waiting.
    private var failures: [String: any Error] = [:]
    /// What the light's map was made for. The camera is not in it.
    private struct LightKey: Equatable { let source: String, arena: [Float], light: SIMD3<Float> }
    private var lightKey: LightKey?, lightBuffers: [MTLBuffer] = [], lightCells: UInt32 = 0
    private static let lightSizes: [UInt32] = [16, 4, 1]
    /// A quick map while the scene or the light changes, a finer one once they hold still.
    private static let quickCells: UInt32 = 512, fineCells: UInt32 = 1024
    /// Maps made so far. Moving the camera must not raise it.
    public private(set) var lightMaps = 0
    /// Everything the hit record depends on. While it stays the same, the record is kept and only the look runs.
    private struct FrameKey: Equatable { let source: String, arena: [Float], frame: [UInt8], sharesRays: Bool, sharesShadows: Bool }
    private var frameKey: FrameKey?
    /// Turn off to time frames, or to compare them.
    public var keepsFrames = true
    /// Hit records made so far. A still scene seen from a still camera must not raise it.
    public private(set) var frames = 0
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

    private func program(_ compiled: CompiledScene) throws -> Program {
        if let known = programs[compiled.geometrySource] { return known }
        if let failure = failures[compiled.geometrySource] { throw failure }
        let start = ContinuousClock.now
        let library: MTLLibrary
        do { library = try device.makeLibrary(source: compiled.geometrySource, options: nil) } catch { failures[compiled.geometrySource] = error; throw error }
        func pipeline(_ name: String) throws -> MTLComputePipelineState { try device.makeComputePipelineState(function: library.makeFunction(name: name)!) }
        let built = Program(blocks: try pipeline("blocks"), lightBlocks: try pipeline("lightBlocks"), geometry: try pipeline("geometry"), nearby: compiled.marchesNearby ? try pipeline("nearby") : nil)
        geometryCompiles += 1
        lastCompileSeconds = (ContinuousClock.now - start) / .seconds(1)
        programs[compiled.geometrySource] = built
        return built
    }

    private func resize(_ w: Int, _ h: Int) {
        guard w != width || h != height else { return }
        (width, height) = (w, h); frameKey = nil
        records = device.makeBuffer(length: w * h * MemoryLayout<Record>.stride, options: .storageModeShared)
        picture = device.makeBuffer(length: w * h * 4, options: .storageModeShared)
        blockBuffers = Self.blockSizes.map { device.makeBuffer(length: ((w + Int($0) - 1) / Int($0)) * ((h + Int($0) - 1) / Int($0)) * 4, options: .storageModePrivate)! }
    }

    /// Forgets the light's map, so the next frame makes it again. For timing.
    public func forgetLight() { lightKey = nil }

    /// Draws the scene and waits. The picture is in `picture`, 8-bit RGBA; the hit record in `records`.
    @discardableResult
    public func render(_ scene: Scene, camera: Camera, width: Int, height: Int, options: Options = Options()) throws -> Timing {
        resize(width, height)
        let compiled = SceneCompiler.compile(scene, strategy: options.strategy, solvesFolds: options.solvesFolds, isLocked: options.isLocked), program = try program(compiled)
        let arena = SceneCompiler.pack(scene)
        precondition(arena.count == compiled.wordCount, "program and arena layout must match")
        let forward = simd_normalize(camera.target - camera.eye), right = simd_normalize(simd_cross(forward, SIMD3(0, 1, 0)))
        var frame = Frame(eye: SIMD4(camera.eye, 0), right: SIMD4(right, 0), up: SIMD4(simd_cross(right, forward), 0), forward: SIMD4(forward, 0), light: SIMD4(scene.light, 0))
        frame.pixel = 2 * tan(camera.fieldOfView / 2) / Float(height); frame.size = SIMD2(UInt32(width), UInt32(height))
        let sideways = abs(scene.light.y) < 0.9 ? SIMD3<Float>(0, 1, 0) : SIMD3(1, 0, 0), lightRight = simd_normalize(simd_cross(sideways, scene.light))
        frame.lightRight = SIMD4(lightRight, 0); frame.lightUp = SIMD4(simd_cross(scene.light, lightRight), 0)
        frame.marched = SceneCompiler.marchedBounds(scene, strategy: options.strategy)
        frame.far = camera.far; frame.shadows = options.castsShadows ? 1 : 0; frame.hitSize = options.hitSize; frame.steps = UInt32(options.steps)
        if let c = scene.clearing { frame.clearing = SIMD4(c.radius, min(max(c.squareness, 0), 1), max(c.fade, 1e-4), min(max(c.strength, 0), 1)) }
        for case .formula(let f) in scene.nodes.map(\.content) { frame.step = min(frame.step, f.step) }
        // The light's map is not in it: it changes how fast shadows are found, not where they are.
        let key = FrameKey(source: compiled.geometrySource, arena: arena, frame: withUnsafeBytes(of: frame) { Array($0) }, sharesRays: options.sharesRays, sharesShadows: options.sharesShadows)
        let isKept = keepsFrames && key == frameKey
        var timing = Timing()
        if lightBuffers.isEmpty { lightBuffers = Self.lightSizes.map { let n = Int(Self.fineCells / $0); return device.makeBuffer(length: n * n * 4, options: .storageModePrivate)! } }
        if !isKept && options.castsShadows && options.sharesShadows && compiled.hasMarchedNodes {
            let lightWanted = LightKey(source: compiled.geometrySource, arena: arena, light: scene.light)
            let wanted = lightWanted == lightKey ? Self.fineCells : Self.quickCells
            frame.lightCells = wanted
            if lightWanted != lightKey || lightCells != wanted {
                timing.light = run { encoder in
                    encoder.setComputePipelineState(program.lightBlocks)
                    encoder.setBytes(&frame, length: MemoryLayout<Frame>.stride, index: 0); bind(arena, to: encoder)
                    var parent: UInt32 = 0
                    for (i, block) in Self.lightSizes.enumerated() {
                        var pass = SIMD2<UInt32>(block, parent)
                        encoder.setBytes(&pass, length: 8, index: 2)
                        encoder.setBuffer(lightBuffers[max(i - 1, 0)], offset: 0, index: 3); encoder.setBuffer(lightBuffers[i], offset: 0, index: 4)
                        dispatch(encoder, Int(wanted / block), Int(wanted / block))
                        parent = block
                    }
                }
                lightKey = lightWanted; lightCells = wanted; lightMaps += 1
            }
        }

        if !isKept { frames += 1; frameKey = key; timing.geometry = run { encoder in
            encoder.setBytes(&frame, length: MemoryLayout<Frame>.stride, index: 0)
            bind(arena, to: encoder)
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
            encoder.setBytes(&pass, length: 8, index: 2); encoder.setBuffer(records, offset: 0, index: 4); encoder.setBuffer(lightBuffers.last!, offset: 0, index: 5)
            if let nearby = program.nearby { encoder.setComputePipelineState(nearby); dispatch(encoder, width, height) }
            encoder.setComputePipelineState(program.geometry)
            dispatch(encoder, width, height)
        } }
        struct Look { var sky: SIMD4<Float>, ambient: Float, count: UInt32, pad = SIMD2<Float>() }
        var look = Look(sky: SIMD4(scene.sky, 0), ambient: scene.ambient, count: UInt32(scene.nodes.count))
        // Each node's colour, and in `w` where its levels' own colours start. 0 is none.
        var colors = scene.nodes.map { SIMD4($0.color, 0) } + [SIMD4<Float>()]
        for (i, node) in scene.nodes.enumerated() where !node.levelColors.isEmpty || !node.levelPulses.isEmpty {
            colors[i].w = Float(colors.count)
            colors += (0...node.levels).map { SIMD4(node.color(ofLevel: $0, at: scene.time), 0) }
        }
        timing.look = run { encoder in
            encoder.setComputePipelineState(lookPipeline)
            encoder.setBytes(&frame, length: MemoryLayout<Frame>.stride, index: 0); encoder.setBytes(&look, length: MemoryLayout<Look>.stride, index: 1)
            bind(colors, at: 2, to: encoder); encoder.setBuffer(records, offset: 0, index: 3); encoder.setBuffer(picture, offset: 0, index: 4)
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

    /// Small arenas travel with the commands; a large one, from many-faced solids, gets a buffer.
    private func bind<T: BitwiseCopyable>(_ values: [T], at index: Int = 1, to encoder: MTLComputeCommandEncoder) {
        let length = values.count * MemoryLayout<T>.stride
        if length <= 4096 { encoder.setBytes(values, length: length, index: index) } else { encoder.setBuffer(device.makeBuffer(bytes: values, length: length, options: .storageModeShared), offset: 0, index: index) }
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
