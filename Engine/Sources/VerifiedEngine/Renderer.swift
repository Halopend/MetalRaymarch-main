import Metal
import simd

public struct Frame {
    var eye = SIMD4<Float>(), viewer = SIMD4<Float>(), right = SIMD4<Float>(), up = SIMD4<Float>(), forward = SIMD4<Float>(), light = SIMD4<Float>()
    var lightRight = SIMD4<Float>(), lightUp = SIMD4<Float>(), marched = SIMD4<Float>()
    /// The clearing: radius, squareness, fade, strength.
    var clearing = SIMD4<Float>()
    var unused: Float = 0, far: Float = 200, size = SIMD2<UInt32>()
    var lightCells: UInt32 = 0
    /// The shortest step any formula asks for. Hits are as near as with full steps.
    var step: Float = 1
    var shadows: UInt32 = 1, hitSize: Float = 0.5
    /// For a palette: how many passes may colour, whether corners darken, and the scene's units in one of the shape's.
    var steps: UInt32 = 1000, passes: UInt32 = 0, corners: Float = 0, unit: Float = 1
    /// Where a palette's spotlight is. Then 1 for the app's soft shadows, 2 for its even shade when shadows are off, 0 for exact ones.
    var spot = SIMD4<Float>()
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
        /// Solves every repeat that can be, for exact edges. Marching the others is two to four times faster.
        public var isExact: Bool
        /// Builds each picture on the ones before it, for smooth, steady edges.
        public var smoothsFrames: Bool
        public init(strategy: Strategy = .solved, isExact: Bool = false, sharesRays: Bool = true, sharesShadows: Bool = true, castsShadows: Bool = true, hitSize: Float = 0.5, steps: Int = 1000, isLocked: Bool = false, smoothsFrames: Bool = false) {
            self.smoothsFrames = smoothsFrames
            self.isLocked = isLocked; self.isExact = isExact
            self.hitSize = hitSize; self.steps = steps; self.castsShadows = castsShadows; self.strategy = strategy; self.sharesRays = sharesRays; self.sharesShadows = sharesShadows
        }
    }
    public struct Timing: Sendable { public var light = 0.0, geometry = 0.0, look = 0.0; public var total: Double { light + geometry + look } }

    public let device: MTLDevice
    /// Geometry programs built so far. A value or look edit must not raise it.
    public private(set) var geometryCompiles = 0
    public private(set) var lastCompileSeconds = 0.0
    private let queue: MTLCommandQueue, lookPipeline: MTLComputePipelineState, showPipeline: MTLComputePipelineState, smoothPipeline: MTLComputePipelineState
    private let lookLibrary: MTLLibrary, writesDepth: MTLDepthStencilState
    private var shownPipelines: [[UInt]: MTLRenderPipelineState] = [:]
    private struct Program { let blocks, lightBlocks, geometry: MTLComputePipelineState, nearby, orbits: MTLComputePipelineState? }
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
    private struct FrameKey: Equatable { let source: String, arena: [Float], frame: [UInt8], columns: [Float], rows: [Float], sharesRays: Bool, sharesShadows: Bool }
    /// What is kept for each eye.
    private struct Eye {
        var width = 0, height = 0, key: FrameKey?, columns: [Float] = [], rows: [Float] = []
        var records: MTLBuffer!, picture: MTLBuffer!, edges: MTLBuffer!, blocks: [MTLBuffer] = [], orbits: MTLBuffer!
        var smoothing: FrameSmoothing?
        /// What is shown.
        var finished: MTLBuffer! { smoothing?.picture ?? picture }
    }
    private var eyes = [Eye()]
    /// Turn off to time frames, or to compare them.
    public var keepsFrames = true
    /// Hit records made so far, one for each eye. A still scene seen from a still camera must not raise it.
    public private(set) var frames = 0
    /// The first eye's.
    public var records: MTLBuffer! { eyes[0].records }
    public var picture: MTLBuffer! { eyes[0].finished }
    public func records(eye: Int) -> MTLBuffer { eyes[eye].records }
    public func picture(eye: Int) -> MTLBuffer { eyes[eye].finished }
    private static let blockSizes: [UInt32] = [16, 4, 2]

    public init(device: MTLDevice) throws {
        self.device = device
        queue = device.makeCommandQueue()!
        let library = try device.makeLibrary(source: ShaderLibrary.look + "\n" + FrameSmoothing.source, options: nil)
        lookPipeline = try device.makeComputePipelineState(function: library.makeFunction(name: "look")!)
        showPipeline = try device.makeComputePipelineState(function: library.makeFunction(name: "show")!)
        smoothPipeline = try device.makeComputePipelineState(function: library.makeFunction(name: "smoothFrame")!)
        lookLibrary = library
        let depth = MTLDepthStencilDescriptor(); depth.depthCompareFunction = .always; depth.isDepthWriteEnabled = true; writesDepth = device.makeDepthStencilState(descriptor: depth)!
    }

    private func program(_ compiled: CompiledScene) throws -> Program {
        if let known = programs[compiled.geometrySource] { return known }
        if let failure = failures[compiled.geometrySource] { throw failure }
        let start = ContinuousClock.now
        let library: MTLLibrary
        do { library = try device.makeLibrary(source: compiled.geometrySource, options: nil) } catch { failures[compiled.geometrySource] = error; throw error }
        func pipeline(_ name: String) throws -> MTLComputePipelineState { try device.makeComputePipelineState(function: library.makeFunction(name: name)!) }
        let built = Program(blocks: try pipeline("blocks"), lightBlocks: try pipeline("lightBlocks"), geometry: try pipeline("geometry"), nearby: compiled.marchesNearby ? try pipeline("nearby") : nil, orbits: compiled.gathers ? try pipeline("orbits") : nil)
        geometryCompiles += 1
        lastCompileSeconds = (ContinuousClock.now - start) / .seconds(1)
        programs[compiled.geometrySource] = built
        return built
    }

    private func fit(_ i: Int, to view: EyeView) {
        let w = view.width, h = view.height
        if eyes[i].width != w || eyes[i].height != h {
            let smoothing = eyes[i].smoothing
            eyes[i] = Eye(width: w, height: h, records: device.makeBuffer(length: w * h * MemoryLayout<Record>.stride, options: .storageModeShared), picture: device.makeBuffer(length: w * h * 4, options: .storageModeShared),
                          blocks: Self.blockSizes.map { device.makeBuffer(length: ((w + Int($0) - 1) / Int($0)) * ((h + Int($0) - 1) / Int($0)) * 4, options: .storageModePrivate)! }, orbits: device.makeBuffer(length: w * h * 16, options: .storageModeShared), smoothing: smoothing)
        }
        if eyes[i].columns != view.columns || eyes[i].rows != view.rows {   // a new buffer: the GPU may still read the last one
            let edges = view.columns + view.rows
            eyes[i].edges = device.makeBuffer(bytes: edges, length: edges.count * 4, options: .storageModeShared); eyes[i].columns = view.columns; eyes[i].rows = view.rows
        }
    }

    /// Forgets the light's map, so the next frame makes it again. For timing.
    public func forgetLight() { lightKey = nil }

    /// Draws the scene and waits. The picture is in `picture`, 8-bit RGBA; the hit record in `records`.
    @discardableResult
    public func render(_ scene: Scene, camera: Camera, width: Int, height: Int, options: Options = Options()) throws -> Timing {
        try render(scene, views: [EyeView(camera, width: width, height: height)], options: options)
    }
    /// The same for any number of eyes. Each has its own picture and record; what does not depend on the eye is made once.
    @discardableResult
    public func render(_ scene: Scene, views: [EyeView], options: Options = Options()) throws -> Timing {
        var timing = Timing()
        try encode(scene, views: views, options: options) { part, body in timing[keyPath: part] += run(body) }
        return timing
    }
    /// The same, for a frame that is on its way to a display: adds the work to `command` and does not wait.
    public func encode(_ scene: Scene, views: [EyeView], options: Options = Options(), to command: MTLCommandBuffer) throws {
        try encode(scene, views: views, options: options) { _, body in
            let encoder = command.makeComputeCommandEncoder()!; body(encoder); encoder.endEncoding()
        }
    }

    private func encode(_ scene: Scene, views: [EyeView], options: Options, pass: (WritableKeyPath<Timing, Double>, (MTLComputeCommandEncoder) -> Void) -> Void) throws {
        while eyes.count < views.count { eyes.append(Eye()) }
        let compiled = SceneCompiler.compile(scene, strategy: options.strategy, isExact: options.isExact, isLocked: options.isLocked), program = try program(compiled)
        let arena = SceneCompiler.pack(scene)
        precondition(arena.count == compiled.wordCount, "program and arena layout must match")
        struct Look { var sky: SIMD4<Float>, ambient: Float, count: UInt32, pad = SIMD2<Float>() }
        var look = Look(sky: SIMD4(scene.sky, 0), ambient: scene.ambient, count: UInt32(scene.nodes.count))
        // Each node's colour, and in `w` where its levels' own colours start. 0 is none.
        var colors = scene.nodes.map { SIMD4($0.color, 0) } + [SIMD4<Float>()]
        for (i, node) in scene.nodes.enumerated() where !node.levelColors.isEmpty || !node.levelPulses.isEmpty {
            colors[i].w = Float(colors.count)
            colors += (0...node.levels).map { SIMD4(node.color(ofLevel: $0, at: scene.time), 0) }
        }
        let palette = scene.palette.flatMap { $0.stops.isEmpty ? nil : $0.packed(at: scene.time) } ?? [.zero]
        // With smoothing, each frame looks through another part of every pixel.
        let asked = views; var views = views, plainEdges: [MTLBuffer] = []
        for i in views.indices {
            fit(i, to: asked[i]); plainEdges.append(eyes[i].edges)
            guard options.smoothsFrames else { eyes[i].smoothing = nil; continue }
            if eyes[i].smoothing == nil { eyes[i].smoothing = FrameSmoothing() }
            let c = scene.clearing, about = [look.sky, SIMD4(scene.light, look.ambient), SIMD4(c?.radius ?? 0, c?.squareness ?? 0, c?.fade ?? 0, c?.strength ?? 0)] + colors + palette
            views[i] = eyes[i].smoothing!.aim(.init(source: compiled.geometrySource, arena: arena, look: about, options: [options.hitSize, Float(options.steps), options.castsShadows ? 1 : 0], view: asked[i]))
            fit(i, to: views[i])
        }
        var shared = Frame(light: SIMD4(scene.light, 0))
        let sideways = abs(scene.light.y) < 0.9 ? SIMD3<Float>(0, 1, 0) : SIMD3(1, 0, 0), lightRight = simd_normalize(simd_cross(sideways, scene.light))
        shared.lightRight = SIMD4(lightRight, 0); shared.lightUp = SIMD4(simd_cross(scene.light, lightRight), 0)
        shared.marched = SceneCompiler.marchedBounds(scene, strategy: options.strategy, isExact: options.isExact)
        shared.shadows = options.castsShadows ? 1 : 0; shared.hitSize = options.hitSize; shared.steps = UInt32(options.steps)
        if let p = scene.palette { shared.passes = p.gathers ? UInt32(max(p.passes, 1)) : 0; shared.corners = p.corners > 0 ? 1 : 0; shared.unit = p.unit; if p.softShadows { shared.shadows = 0; shared.spot = SIMD4(p.spot, options.castsShadows ? 1 : 2) } }
        if let c = scene.clearing { shared.clearing = SIMD4(c.radius, min(max(c.squareness, 0), 1), max(c.fade, 1e-4), min(max(c.strength, 0), 1)) }
        for case .formula(let f) in scene.nodes.map(\.content) { shared.step = min(shared.step, f.step) }
        var frames = views.map { view in
            var frame = shared; frame.eye = SIMD4(view.eye, 0); frame.viewer = SIMD4(view.viewer, simd_distance(view.eye, view.viewer)); frame.right = SIMD4(view.right, 0); frame.up = SIMD4(view.up, 0); frame.forward = SIMD4(view.forward, 0)
            frame.far = view.far; frame.size = SIMD2(UInt32(view.width), UInt32(view.height)); return frame
        }
        // The light's map is not in it: it changes how fast shadows are found, not where they are.
        let keys = zip(views, frames).map { view, frame in FrameKey(source: compiled.geometrySource, arena: arena, frame: withUnsafeBytes(of: frame) { Array($0) }, columns: view.columns, rows: view.rows, sharesRays: options.sharesRays, sharesShadows: options.sharesShadows) }
        let drawn = views.indices.filter { !(keepsFrames && keys[$0] == eyes[$0].key) }
        if lightBuffers.isEmpty { lightBuffers = Self.lightSizes.map { let n = Int(Self.fineCells / $0); return device.makeBuffer(length: n * n * 4, options: .storageModePrivate)! } }
        if !drawn.isEmpty && shared.shadows != 0 && options.sharesShadows && compiled.hasMarchedNodes {
            let lightWanted = LightKey(source: compiled.geometrySource, arena: arena, light: scene.light)
            let wanted = lightWanted == lightKey ? Self.fineCells : Self.quickCells
            shared.lightCells = wanted; for i in frames.indices { frames[i].lightCells = wanted }
            if lightWanted != lightKey || lightCells != wanted {
                pass(\.light) { encoder in
                    encoder.setComputePipelineState(program.lightBlocks)
                    encoder.setBytes(&shared, length: MemoryLayout<Frame>.stride, index: 0); bind(arena, to: encoder)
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

        if !drawn.isEmpty { pass(\.geometry) { encoder in
            bind(arena, to: encoder); encoder.setBuffer(lightBuffers.last!, offset: 0, index: 5)
            for i in drawn {
                let eye = eyes[i]; var parent: UInt32 = 0
                encoder.setBytes(&frames[i], length: MemoryLayout<Frame>.stride, index: 0); encoder.setBuffer(eye.edges, offset: 0, index: 6)
                encoder.setBuffer(eye.blocks[0], offset: 0, index: 3)
                if options.sharesRays && compiled.hasMarchedNodes {
                    encoder.setComputePipelineState(program.blocks)
                    for (k, block) in Self.blockSizes.enumerated() {
                        var pass = SIMD2<UInt32>(block, parent)
                        encoder.setBytes(&pass, length: 8, index: 2)
                        encoder.setBuffer(eye.blocks[max(k - 1, 0)], offset: 0, index: 3); encoder.setBuffer(eye.blocks[k], offset: 0, index: 4)
                        dispatch(encoder, (eye.width + Int(block) - 1) / Int(block), (eye.height + Int(block) - 1) / Int(block))
                        parent = block
                    }
                    encoder.setBuffer(eye.blocks.last!, offset: 0, index: 3)
                }
                var pass = SIMD2<UInt32>(1, parent)
                encoder.setBytes(&pass, length: 8, index: 2); encoder.setBuffer(eye.records, offset: 0, index: 4)
                if let nearby = program.nearby { encoder.setComputePipelineState(nearby); dispatch(encoder, eye.width, eye.height) }
                encoder.setComputePipelineState(program.geometry)
                dispatch(encoder, eye.width, eye.height)
                if let orbits = program.orbits {
                    // How many levels share the gradient. 0 for a shape without any.
                    bind(scene.nodes.map { UInt32($0.levels > 0 ? $0.levels + 1 : 0) } + [0], at: 8, to: encoder)
                    encoder.setBuffer(eye.orbits, offset: 0, index: 7); encoder.setComputePipelineState(orbits); dispatch(encoder, eye.width, eye.height)
                }
            }
        } }
        for i in drawn { eyes[i].key = keys[i] }; self.frames += drawn.count
        pass(\.look) { encoder in
            encoder.setComputePipelineState(lookPipeline)
            encoder.setBytes(&look, length: MemoryLayout<Look>.stride, index: 1); bind(colors, at: 2, to: encoder); bind(palette, at: 5, to: encoder)
            for i in views.indices {
                encoder.setBytes(&frames[i], length: MemoryLayout<Frame>.stride, index: 0); encoder.setBuffer(eyes[i].edges, offset: 0, index: 6)
                encoder.setBuffer(eyes[i].records, offset: 0, index: 3); encoder.setBuffer(eyes[i].picture, offset: 0, index: 4); encoder.setBuffer(eyes[i].orbits, offset: 0, index: 7)
                dispatch(encoder, eyes[i].width, eyes[i].height)
            }
            guard options.smoothsFrames else { return }
            for i in views.indices { eyes[i].smoothing!.add(eyes[i].picture, records: eyes[i].records, edges: plainEdges[i], frame: &frames[i], pipeline: smoothPipeline, device: device, to: encoder) }
        }
    }

    /// Copies the last picture to a texture of the same size and shows it. Returns nil when the sizes differ.
    @discardableResult
    public func show(on drawable: MTLDrawable?, texture: MTLTexture) -> MTLCommandBuffer? {
        let (width, height) = (eyes[0].width, eyes[0].height)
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

    /// Adds the last picture of one eye to a render pass that has a depth attachment, at `corner` of its target and in `layer`.
    /// The pass must not have a rate map: the picture already has the display's own pixels, so each goes to its place as it is.
    public func show(eye i: Int, view: EyeView, corner: SIMD2<Float> = .zero, layer: Int = 0, color: MTLPixelFormat, depth: MTLPixelFormat, in encoder: MTLRenderCommandEncoder) throws {
        let format = [color.rawValue, depth.rawValue]
        if shownPipelines[format] == nil {
            let about = MTLRenderPipelineDescriptor(); about.vertexFunction = lookLibrary.makeFunction(name: "corner"); about.fragmentFunction = lookLibrary.makeFunction(name: "shown")
            about.colorAttachments[0].pixelFormat = color; about.depthAttachmentPixelFormat = depth; about.inputPrimitiveTopology = .triangle
            shownPipelines[format] = try device.makeRenderPipelineState(descriptor: about)
        }
        var frame = Frame(), layer = UInt32(layer), corner = corner, depths = SIMD2(view.depths.x, view.depths.y * view.unit)
        frame.size = SIMD2(UInt32(view.width), UInt32(view.height)); frame.right = SIMD4(view.right, 0); frame.up = SIMD4(view.up, 0); frame.forward = SIMD4(view.forward, 0)
        // A target that encodes sRGB itself, or keeps linear light, wants the colours back in linear light.
        var decodes: UInt32 = [.bgra8Unorm_srgb, .rgba8Unorm_srgb, .rgba16Float].contains(color) ? 1 : 0
        let isMerged = !view.shownColumns.isEmpty, shown = isMerged ? SIMD2(view.shownColumns.count, view.shownRows.count) : SIMD2(view.width, view.height)
        var merged = isMerged ? SIMD2(UInt32(shown.x), UInt32(shown.y)) : .zero; let places = isMerged ? view.shownColumns + view.shownRows : [0]
        encoder.setFragmentBuffer(device.makeBuffer(bytes: places, length: places.count * 4, options: .storageModeShared), offset: 0, index: 9); encoder.setFragmentBytes(&merged, length: 8, index: 10)
        encoder.setRenderPipelineState(shownPipelines[format]!); encoder.setDepthStencilState(writesDepth)
        encoder.setViewport(MTLViewport(originX: Double(corner.x), originY: Double(corner.y), width: Double(shown.x), height: Double(shown.y), znear: 0, zfar: 1))
        encoder.setVertexBytes(&layer, length: 4, index: 0)
        encoder.setFragmentBytes(&frame, length: MemoryLayout<Frame>.stride, index: 0); encoder.setFragmentBytes(&depths, length: 8, index: 1)
        encoder.setFragmentBuffer(eyes[i].finished, offset: 0, index: 2); encoder.setFragmentBuffer(eyes[i].records, offset: 0, index: 3); encoder.setFragmentBuffer(eyes[i].edges, offset: 0, index: 6)
        encoder.setFragmentBytes(&corner, length: 8, index: 7); encoder.setFragmentBytes(&decodes, length: 4, index: 8)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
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
