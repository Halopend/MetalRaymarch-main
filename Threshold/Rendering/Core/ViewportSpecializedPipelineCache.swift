#if os(macOS) || os(iOS)
import Foundation
import Dispatch
import Metal
import Synchronization

/// `Mutex`-protected cache of function-constant–specialized `fragmentShaderMono`
/// pipelines for the macOS/iOS renderer. Specializing on iteration/ray-step/fractal
/// counts lets the Metal compiler fully unroll the `Map()` and `Scene()` loops
/// and devirtualize the DE dispatch — the same optimization the visionOS
/// `Renderer` already performs. Builds run asynchronously off the render thread;
/// the generic pipeline is used until the specialized variant is ready.
///
/// The render thread reads the cache *synchronously* every frame (see
/// `resolveActivePipeline`) and must return a pipeline for the current frame, so
/// an `actor` is the wrong tool — it would force the hot-path read to be `async`.
/// `Mutex` keeps the access synchronous while giving compiler-checked `Sendable`
/// isolation, so the async `makeRenderPipelineState` completion handler can safely
/// store results without manual lock management.
/// Tickets identify an individual build, including a rebuild of an evicted key.
struct PipelineBuildTicket: Equatable, Sendable {
    let key: String
    let generation: UInt64
}

/// Bounded cache shared by the viewport and pure cache-policy tests.
final class SpecializationCache<Value: Sendable>: Sendable {
    struct Statistics: Sendable {
        var hits = 0
        var builds = 0
        var failures = 0
        var evictions = 0
        var staleCompletions = 0
    }
    private struct Failure {
        var count: Int
        var retryAfter: TimeInterval
    }
    private struct State {
        var cache: [String: Value] = [:]
        var recency: [String] = []
        var pending: [String: PipelineBuildTicket] = [:]
        var failures: [String: Failure] = [:]
        var generation: UInt64 = 0
        var statistics = Statistics()
    }
    private let state = Mutex(State())
    private let capacity: Int
    init(capacity: Int = 64) { self.capacity = max(1, capacity) }

    func pipeline(for key: String) -> Value? {
        state.withLock { current in
            guard let value = current.cache[key] else { return nil }
            current.recency.removeAll { $0 == key }
            current.recency.append(key)
            current.statistics.hits += 1
            return value
        }
    }

    /// A built variant that differs from `key` only by a superset warp-type
    /// mask (see `WarpMaskPipelineFallback`); used while `key` compiles.
    func warpMaskSuperset(for key: String) -> Value? {
        state.withLock { current in
            WarpMaskPipelineFallback.supersetKey(of: key, in: current.cache.keys).flatMap { current.cache[$0] }
        }
    }

    func beginBuildIfNeeded(_ key: String,
                            now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> PipelineBuildTicket? {
        state.withLock { current in
            guard current.cache[key] == nil, current.pending[key] == nil,
                  now >= (current.failures[key]?.retryAfter ?? 0) else { return nil }
            current.generation &+= 1
            let ticket = PipelineBuildTicket(key: key, generation: current.generation)
            current.pending[key] = ticket
            current.statistics.builds += 1
            return ticket
        }
    }

    /// Queued or being built. False after a failure, while it waits to retry.
    func isBuilding(_ key: String) -> Bool {
        state.withLock { $0.pending[key] != nil }
    }

    func store(_ pipeline: Value, ticket: PipelineBuildTicket) {
        state.withLock { current in
            guard current.pending[ticket.key] == ticket else {
                current.statistics.staleCompletions += 1
                return
            }
            current.pending.removeValue(forKey: ticket.key)
            current.failures.removeValue(forKey: ticket.key)
            current.cache[ticket.key] = pipeline
            current.recency.removeAll { $0 == ticket.key }
            current.recency.append(ticket.key)
            while current.recency.count > capacity {
                current.cache.removeValue(forKey: current.recency.removeFirst())
                current.statistics.evictions += 1
            }
        }
    }

    /// Superseded requests release their ticket without recording a compiler failure.
    func cancelBuild(_ ticket: PipelineBuildTicket) {
        state.withLock { current in
            if current.pending[ticket.key] == ticket {
                current.pending.removeValue(forKey: ticket.key)
            }
        }
    }

    func failBuild(_ ticket: PipelineBuildTicket,
                   now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        state.withLock { current in
            guard current.pending[ticket.key] == ticket else { return }
            current.pending.removeValue(forKey: ticket.key)
            let count = min(5, (current.failures[ticket.key]?.count ?? 0) + 1)
            // Bound failure metadata as well as completed GPU resources.
            if current.failures[ticket.key] == nil, current.failures.count >= capacity,
               let oldest = current.failures.min(by: { $0.value.retryAfter < $1.value.retryAfter })?.key {
                current.failures.removeValue(forKey: oldest)
            }
            current.failures[ticket.key] = Failure(count: count,
                retryAfter: now + min(4, 0.25 * pow(2, Double(count - 1))))
            current.statistics.failures += 1
        }
    }

    func evict(prefix: String) {
        state.withLock { current in
            let removed = current.cache.keys.filter { $0.hasPrefix(prefix) }
            for key in removed { current.cache.removeValue(forKey: key) }
            current.statistics.evictions += removed.count
            current.recency.removeAll { $0.hasPrefix(prefix) }
            current.pending = current.pending.filter { !$0.key.hasPrefix(prefix) }
            current.failures = current.failures.filter { !$0.key.hasPrefix(prefix) }
        }
    }

    var statistics: Statistics { state.withLock { $0.statistics } }
    var count: Int { state.withLock { $0.cache.count } }
}

typealias ViewportSpecializedPipelineCache = SpecializationCache<MTLRenderPipelineState>

/// Builds viewport specializations completely away from the render thread.
///
/// `MTLDevice.makeRenderPipelineState` has an asynchronous overload, but creating
/// a function with constant values can itself perform substantial synchronous
/// compiler work. Doing that first half from `draw(in:)` produced visible pauses
/// that Xcode's main-thread hang detector could not see. This builder keeps both
/// halves on one utility queue and coalesces rapid key changes latest-wins, so a
/// slider drag cannot fan out into a concurrent Metal compile storm.
final class ViewportSpecializedPipelineBuilder: @unchecked Sendable {
    struct Request: @unchecked Sendable {
        let ticket: PipelineBuildTicket
        var key: String { ticket.key }
        /// Nil: read per frame (FC_LIVE_ITERATIONS).
        let iterations: Int32?
        let fractalType: Int32
        let power: Int32?
        let safetyBubbleEnabled: Bool
        let shadowsEnabled: Bool
        let sphereProjectionEnabled: Bool
        let hasSpaceWarp: Bool
        let hasHandField: Bool
        let warpTypeMask: Int32?
        let hasScenePrimitives: Bool?
        let bubbleSphere: Bool
        let smartAdvance: Bool?
        let coneCoverageAA: Bool?
        /// FC_FOLD_SEAMS, baked only when true.
        var foldSeams = false
        /// Benchmark device-parity anchor only (nil in every shipped launch).
        var deviceShadowIterations: Int32? = nil
        var deviceQualityMode: Int32? = nil
        let customLibrary: MTLLibrary?
        let variant: ScenePipelineVariant
        /// Every other kind is kept in the structural cache and archived.
        var isParameterBake: Bool { variant.kind == .parameters }
    }

    private struct State: @unchecked Sendable {
        var wanted: Request?
        var draining = false
        /// The request being built now.
        var buildStage: ShaderCompileStage?
    }

    private let device: MTLDevice
    private let colorPixelFormat: MTLPixelFormat
    private let depthPixelFormat: MTLPixelFormat
    private let vertexDescriptor: MTLVertexDescriptor
    private let cache: ViewportSpecializedPipelineCache
    let literalCache = ViewportSpecializedPipelineCache(
        // A bake benchmark keeps every arm of a scene compiled at once.
        capacity: BakeArmControl.isActive ? 64 : ShaderParameterBakeTracker.planHistoryLimit)
    /// Confined to `buildQueue`: set by the first block enqueued in `init`,
    /// read only by later blocks on the same serial queue (FIFO), so every
    /// build sees the loaded archive and none races the assignment.
    private var archive: PipelineBinaryArchive?
    private let state = Mutex(State())
    private let buildQueue = DispatchQueue(
        label: "com.polinate.threshold.viewport-specialized-pipeline",
        qos: .utility
    )

    init(
        device: MTLDevice,
        colorPixelFormat: MTLPixelFormat,
        depthPixelFormat: MTLPixelFormat,
        vertexDescriptor: MTLVertexDescriptor,
        cache: ViewportSpecializedPipelineCache
    ) {
        self.device = device
        self.colorPixelFormat = colorPixelFormat
        self.depthPixelFormat = depthPixelFormat
        self.vertexDescriptor = vertexDescriptor.copy() as! MTLVertexDescriptor
        self.cache = cache
        // Opening the ~15 MB archive parses it and makes Metal record usage
        // with an F_FULLFSYNC (~21 ms). Do it on the build queue rather than
        // in ViewportRenderer.init on the main thread: only this queue's
        // builds use the archive (the generic launch pipeline does not), and
        // being first in FIFO order means no build can run before it lands.
        buildQueue.async { [self, device] in
            let load = RenderTrace.begin("Pipeline Archive Load")
            // One archive per process, not one per builder: a viewport that
            // is torn down and rebuilt makes a new builder, two archive
            // instances on one file drop each other's captures when they
            // serialize, and Metal leaves a `gpuarchiver-*` working folder in
            // the app's cache for every archive object that captures a new
            // pipeline (never removed, not even on a clean quit).
            let purpose = "viewport-render"
            let shared = PipelineBinaryArchive.shared(device: device, purpose: purpose)
            // Binaries belong to one MTLDevice object; see
            // Renderer.pipelineArchiveTask for the same takeover.
            if let shared, shared.device !== device {
                archive = PipelineBinaryArchive.replaceShared(device: device, purpose: purpose)
            } else {
                archive = shared
            }
            RenderTrace.end("Pipeline Archive Load", load)
        }
    }

    /// Prepare the correctness fallback before publishing a custom library.
    /// It leaves scene-dependent constants unset so slider changes never need
    /// an approximate pipeline or the unrelated bundled formula dispatch.
    func prepareGeneric(library: MTLLibrary, hash: String) async throws -> MTLRenderPipelineState {
        try await withCheckedThrowingContinuation { continuation in
            buildQueue.async { [self] in
                let key = "CX\(hash)_GENERIC"
                if let cached = cache.pipeline(for: key) {
                    continuation.resume(returning: cached)
                    return
                }
                let ticket = cache.beginBuildIfNeeded(key)
                do {
                    let constants = MTLFunctionConstantValues()
                    var disabled = false
                    constants.setConstantValue(&disabled, type: .bool, index: FunctionConstantIndex.hasHandField.rawValue)
                    MarchGuide.bake(into: constants)
                    let descriptor = MTLRenderPipelineDescriptor()
                    descriptor.vertexFunction = library.makeFunction(name: "screenshotVertexShader")
                    descriptor.fragmentFunction = try library.makeFunction(name: "fragmentShaderMono", constantValues: constants)
                    descriptor.vertexDescriptor = vertexDescriptor
                    descriptor.colorAttachments[0].pixelFormat = colorPixelFormat
                    descriptor.depthAttachmentPixelFormat = depthPixelFormat
                    descriptor.rasterSampleCount = 1
                    let pipeline: MTLRenderPipelineState
                    if let archive {
                        pipeline = try archive.makeRenderPipeline(device: device, descriptor: descriptor)
                    } else {
                        pipeline = try device.makeRenderPipelineState(descriptor: descriptor)
                    }
                    if let ticket { cache.store(pipeline, ticket: ticket) }
                    archive?.serializeIfDirty()
                    continuation.resume(returning: pipeline)
                } catch {
                    if let ticket { cache.failBuild(ticket) }
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// `urgent`: the user is waiting on this build behind a loading screen.
    func request(_ request: Request, urgent: Bool = false) {
        let (superseded, shouldStart): (Request?, Bool) = state.withLock { current in
            let superseded = current.wanted?.ticket == request.ticket ? nil : current.wanted
            current.wanted = request
            guard !current.draining else { return (superseded, false) }
            current.draining = true
            return (superseded, true)
        }

        // The renderer marked this key pending before handing it to us. If a
        // newer request replaced it before work began, release that pending mark
        // so revisiting the configuration can schedule it again.
        if let superseded {
            (superseded.isParameterBake ? literalCache : cache).cancelBuild(superseded.ticket)
        }

        if shouldStart {
            // Without enforceQoS the queue's own utility QoS wins.
            buildQueue.async(qos: urgent ? .userInitiated : .unspecified,
                             flags: urgent ? .enforceQoS : []) { [self] in
                drainBuilds()
            }
        }
    }

    /// The variant being built, or nil when the queue is idle. A failed build
    /// ends it, unlike the frame's own state, which stays unspecialized.
    var buildStage: ShaderCompileStage? { state.withLock { $0.buildStage } }

    private func drainBuilds() {
        while true {
            let request: Request? = state.withLock { current in
                guard let request = current.wanted else {
                    current.draining = false
                    current.buildStage = nil
                    return nil
                }
                current.wanted = nil
                current.buildStage = request.isParameterBake ? .baking : .optimizing
                return request
            }
            guard let request else {
                // Persist after draining a burst, off the render thread. Warm
                // archive hits do not dirty the archive or rewrite the file.
                archive?.serializeIfDirty()
                return
            }

            let destination = request.isParameterBake ? literalCache : cache
            if let pipeline = autoreleasepool(invoking: { build(request) }) {
                destination.store(pipeline, ticket: request.ticket)
            } else {
                destination.failBuild(request.ticket)
            }
        }
    }

    private func build(_ request: Request) -> MTLRenderPipelineState? {
        guard let library = request.customLibrary
                ?? MetalLibraryCache.bundledDefaultLibrary(device: device),
              let vertexFunction = library.makeFunction(name: "screenshotVertexShader")
        else { return nil }

        let constants = MTLFunctionConstantValues()
        if let plan = request.variant.plan {
            ShaderParameterLayout.apply(plan.words, to: constants)
        }
        if var iterations = request.iterations {
            constants.setConstantValue(&iterations, type: .int, index: FunctionConstantIndex.fractalIterations.rawValue)
        } else {
            var live = true
            constants.setConstantValue(&live, type: .bool, index: FunctionConstantIndex.liveIterations.rawValue)
        }
        var fractalType = request.fractalType
        constants.setConstantValue(&fractalType, type: .int, index: FunctionConstantIndex.fractalType.rawValue)
        if var power = request.power {
            constants.setConstantValue(&power, type: .int, index: FunctionConstantIndex.mandelbulbPower.rawValue)
        }
        var safetyBubble = request.safetyBubbleEnabled
        constants.setConstantValue(&safetyBubble, type: .bool, index: FunctionConstantIndex.safetyBubbleEnabled.rawValue)
        var shadows = request.shadowsEnabled
        constants.setConstantValue(&shadows, type: .bool, index: FunctionConstantIndex.shadowsEnabled.rawValue)
        var sphereProjection = request.sphereProjectionEnabled
        constants.setConstantValue(&sphereProjection, type: .bool, index: FunctionConstantIndex.sphereProjectionEnabled.rawValue)
        var spaceWarp = request.hasSpaceWarp
        constants.setConstantValue(&spaceWarp, type: .bool, index: FunctionConstantIndex.hasSpaceWarp.rawValue)
        var handField = request.hasHandField
        constants.setConstantValue(&handField, type: .bool, index: FunctionConstantIndex.hasHandField.rawValue)
        MarchGuide.bake(into: constants)
        if var warpTypeMask = request.warpTypeMask {
            constants.setConstantValue(&warpTypeMask, type: .int, index: FunctionConstantIndex.warpTypeMask.rawValue)
        }
        if var scenePrimitives = request.hasScenePrimitives {
            constants.setConstantValue(&scenePrimitives, type: .bool, index: FunctionConstantIndex.hasScenePrimitives.rawValue)
        }
        if request.bubbleSphere {
            var bubbleSphere = true
            constants.setConstantValue(&bubbleSphere, type: .bool, index: FunctionConstantIndex.bubbleSphere.rawValue)
        }
        if request.foldSeams {
            var foldSeams = true
            constants.setConstantValue(&foldSeams, type: .bool, index: FunctionConstantIndex.foldSeams.rawValue)
        }
        if var smartAdvance = request.smartAdvance {
            constants.setConstantValue(&smartAdvance, type: .bool, index: FunctionConstantIndex.smartAdvance.rawValue)
        }
        if var coneCoverageAA = request.coneCoverageAA {
            constants.setConstantValue(&coneCoverageAA, type: .bool, index: FunctionConstantIndex.coneCoverageAA.rawValue)
        }
        if var shadowIterations = request.deviceShadowIterations {
            constants.setConstantValue(&shadowIterations, type: .int, index: FunctionConstantIndex.shadowIterations.rawValue)
        }
        if var qualityMode = request.deviceQualityMode {
            constants.setConstantValue(&qualityMode, type: .int, index: FunctionConstantIndex.qualityMode.rawValue)
        }

        let buildStart = ProcessInfo.processInfo.systemUptime
        guard let fragmentFunction = try? library.makeFunction(
            name: "fragmentShaderMono",
            constantValues: constants
        ) else { return nil }
        let functionDone = ProcessInfo.processInfo.systemUptime

        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.label = "Threshold Viewport Specialized [\(request.key)]"
        descriptor.vertexFunction = vertexFunction
        descriptor.fragmentFunction = fragmentFunction
        descriptor.vertexDescriptor = vertexDescriptor
        descriptor.rasterSampleCount = 1
        descriptor.colorAttachments[0].pixelFormat = colorPixelFormat
        descriptor.depthAttachmentPixelFormat = depthPixelFormat

        // Intentionally synchronous on this private serial queue: this keeps
        // Metal from compiling several stale variants concurrently while the
        // generic pipeline continues rendering frames.
        let pipeline: MTLRenderPipelineState?
        if !request.isParameterBake, let archive {
            pipeline = try? archive.makeRenderPipeline(device: device, descriptor: descriptor)
        } else {
            pipeline = try? device.makeRenderPipelineState(descriptor: descriptor)
        }
        if BakeArmControl.isActive {
            BakeArmControl.note(.init(key: request.key, literal: request.isParameterBake,
                                      functionMs: (functionDone - buildStart) * 1000,
                                      pipelineMs: (ProcessInfo.processInfo.systemUptime - functionDone) * 1000,
                                      succeeded: pipeline != nil))
        }
        return pipeline
    }
}
#endif
