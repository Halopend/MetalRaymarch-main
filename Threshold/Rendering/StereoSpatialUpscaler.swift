//
//  StereoSpatialUpscaler.swift
//  Threshold
//
//  GPU resources of the visionOS foveated upscale: the low-resolution arrays
//  the scene is raymarched into, the reconstruction output, and the MetalFX
//  spatial scalers between them. `FoveatedUpscale.planFrame` decides which
//  entry a frame uses and which to build or drop; this class only carries
//  those decisions out.
//
//  Where MetalFX does not exist (the simulators, iOS) the class is the same
//  minus the scalers: entries are built without them and the frame lands with
//  the bilinear filter.
//
//  Thread shape, as in `ViewportSpatialUpscaler`: every public method is a
//  render-thread call and none blocks. Entries are built on ONE private
//  serial queue, never on the Swift cooperative pool: `makeSpatialScaler`
//  blocks its thread (the first scaler of a format compiles shaders: 262 ms
//  measured on an M1 Pro, about a millisecond afterwards), and blocked
//  cooperative threads can wedge the app under Metal diagnostics.
//  AUDIT — @unchecked Sendable: all state shared with the build queue is
//  inside one Mutex.
//

import Dispatch
import Foundation
import Metal
import os
import Synchronization
#if canImport(MetalFX) && (os(visionOS) || os(macOS))
import MetalFX
#endif

final class StereoSpatialUpscaler: @unchecked Sendable {
    typealias EntryKey = FoveatedUpscale.EntryKey

    /// MetalFX has rejected very small inputs on some systems; below this
    /// short edge an entry is built without scalers.
    static let minimumInputShortEdge = 128

    enum BuildError: Error {
        case invalidKey
        case textureAllocationFailed(String)
    }

    /// One set of resources: everything a frame needs to render at
    /// `key.contentSize` and reconstruct `key.outputSize`.
    /// AUDIT — @unchecked Sendable: immutable references to Metal objects.
    /// The scalers' per-encode properties are set only by the render thread,
    /// inside `encode`.
    final class Entry: @unchecked Sendable {
        let key: EntryKey
        /// Arrays of `key.lowResolutionSize`, one slice per view.
        let lowColor: MTLTexture
        let lowDepth: MTLTexture
        /// Array of `key.outputSize` the scalers write; nil without scalers,
        /// when nothing would ever read it.
        let output: MTLTexture?
        fileprivate let lowColorViews: [MTLTexture]
        fileprivate let outputViews: [MTLTexture]
        fileprivate let scalers: ScalerSet?

        fileprivate init(key: EntryKey, lowColor: MTLTexture, lowDepth: MTLTexture, output: MTLTexture?,
                         lowColorViews: [MTLTexture], outputViews: [MTLTexture], scalers: ScalerSet?) {
            self.key = key
            self.lowColor = lowColor
            self.lowDepth = lowDepth
            self.output = output
            self.lowColorViews = lowColorViews
            self.outputViews = outputViews
            self.scalers = scalers
        }

        var hasScalers: Bool { scalers != nil }
        var readyEntry: FoveatedUpscale.ReadyEntry { .init(key: key, hasScalers: hasScalers) }
        var sceneTargets: FoveatedUpscale.SceneTargets { .init(color: lowColor, depth: lowDepth) }

        /// Bytes of the textures actually allocated.
        var textureBytes: Int {
            let low = key.lowResolutionSize.pixels
                * (FoveatedUpscale.bytesPerPixel(key.colorFormat) + FoveatedUpscale.bytesPerPixel(key.depthFormat))
            let reconstructed = output == nil ? 0 : key.outputSize.pixels * FoveatedUpscale.bytesPerPixel(key.colorFormat)
            return key.viewCount * (low + reconstructed)
        }
    }

    private struct State: Sendable {
        /// Usable entries, oldest first.
        var entries: [Entry] = []
        /// Entry the last applied plan rendered through; never dropped to
        /// make room.
        var serving: EntryKey?
        /// The newest key asked for and not started (latest wins: a quality
        /// ramp's intermediate sizes overwrite each other here).
        var wanted: EntryKey?
        /// The key the build queue is working on.
        var building: EntryKey?
        /// The build in progress was called off (the feature was turned off
        /// under it) and must not be published. A flag beside `building`
        /// rather than a bump of `generation`: asking for the same key again
        /// before the build ends takes it back, and a failed allocation is
        /// still remembered.
        var buildingCancelled = false
        var draining = false
        /// Keys whose build failed (in practice: a texture could not be
        /// allocated), with the uptime of the failure. A key here is refused
        /// until `failureRetryNanoseconds` have passed, so a failure is not
        /// repeated every frame, and then tried again, so one failure under
        /// passing memory pressure does not end the upscale for the session.
        var failedKeys: [EntryKey: UInt64] = [:]
        /// Keys whose scaler could not be created; rebuilt without one.
        var scalerFailures: Set<EntryKey> = []
        /// Bumped by `removeAll`; a build that started before it is dropped.
        var generation = 0
    }

    private static let log = Logger(subsystem: "com.puppypower.Threshold", category: "StereoSpatialUpscaler")

    private let device: MTLDevice
    private let state = Mutex<State>(State())
    private let buildQueue: DispatchQueue
    private let memoryBudgetBytes: Int
    private let failureRetryNanoseconds: UInt64
    private let uptimeNanoseconds: @Sendable () -> UInt64

    /// How long a key whose build failed is refused before it is built again.
    static let defaultFailureRetrySeconds: Double = 5

    /// - Parameters:
    ///   - buildQueue: the serial queue entries are built on. Tests pass
    ///     their own to hold builds back while they line requests up.
    ///   - memoryBudgetBytes: what the entries kept between frames may add up
    ///     to; the same figure the planner is given.
    ///   - failureRetrySeconds: how long a key whose build failed is refused.
    ///   - uptimeNanoseconds: the clock failures are timed by; tests pass
    ///     their own.
    init(device: MTLDevice,
         buildQueue: DispatchQueue = DispatchQueue(label: "com.polinate.threshold.stereo-mfx-spatial-build",
                                                   qos: .userInitiated),
         memoryBudgetBytes: Int = FoveatedUpscale.memoryBudgetBytes,
         failureRetrySeconds: Double = StereoSpatialUpscaler.defaultFailureRetrySeconds,
         uptimeNanoseconds: @escaping @Sendable () -> UInt64 = { DispatchTime.now().uptimeNanoseconds }) {
        self.device = device
        self.buildQueue = buildQueue
        self.memoryBudgetBytes = memoryBudgetBytes
        failureRetryNanoseconds = UInt64(max(0, min(failureRetrySeconds, 86_400)) * 1e9)
        self.uptimeNanoseconds = uptimeNanoseconds
    }

    /// Whether this device can build spatial scalers at all.
    static func supportsSpatialScaling(device: MTLDevice) -> Bool {
        ScalerSet.isSupported(device: device)
    }

    // MARK: - Pool

    /// What `FoveatedUpscale.planFrame` takes as `ready`.
    var readyEntries: [FoveatedUpscale.ReadyEntry] {
        state.withLock { $0.entries.map(\.readyEntry) }
    }

    /// What `FoveatedUpscale.planFrame` takes as `building`: the newest key
    /// on its way, queued or in progress. A build that was called off is not
    /// on its way: the planner asks again if it wants that key after all.
    var building: EntryKey? {
        state.withLock { $0.wanted ?? ($0.buildingCancelled ? nil : $0.building) }
    }

    func entry(for key: EntryKey) -> Entry? {
        state.withLock { state in state.entries.first { $0.key == key } }
    }

    struct Applied {
        /// The entry the plan renders through. The caller holds it for the
        /// frame; evicting it later does not free it under the frame.
        var entry: Entry?
        /// The plan asked for a build that is not being made (it failed a
        /// moment ago and is not retried yet). The frame is then not a
        /// stand-in for anything and its cost is steady state.
        var buildRefused: Bool
    }

    /// Carries out a frame plan: takes the frame's entry, drops the evicted
    /// ones and queues the requested build. Call once per frame, right after
    /// planning.
    ///
    /// A plan made with the setting off also calls off the build on its way,
    /// so nothing is published into a pool the planner has emptied. The
    /// caller still has to apply that plan: either keep planning and applying
    /// every frame while the setting is off, or apply one off plan (or call
    /// `removeAll`) when it turns off. An entry published between the read of
    /// `readyEntries` and this call is only evicted by the next plan.
    func apply(_ plan: FoveatedUpscale.FramePlan) -> Applied {
        let now = uptimeNanoseconds(), retryAfter = failureRetryNanoseconds
        let (applied, startDrain) = state.withLock { state -> (Applied, Bool) in
            let entry = plan.entry.flatMap { key in state.entries.first { $0.key == key } }
            state.serving = entry?.key
            if !plan.evictions.isEmpty {
                state.entries.removeAll { plan.evictions.contains($0.key) }
            }
            // Only "off" empties the pool; every other reason for a direct
            // frame can clear on the next one, and its build is still wanted.
            if plan.ineligibility == .scaleOff {
                state.wanted = nil
                state.buildingCancelled = state.building != nil
            }
            guard let key = plan.buildRequest else { return (Applied(entry: entry, buildRefused: false), false) }
            let (accepted, startDrain) = Self.request(key, in: &state, now: now, retryAfter: retryAfter)
            return (Applied(entry: entry, buildRefused: !accepted), startDrain)
        }
        if startDrain {
            buildQueue.async { [self] in drainBuilds() }
        }
        return applied
    }

    /// Queues `key` for building, replacing any key queued before it.
    /// False when the key's build failed less than the retry delay ago.
    @discardableResult
    func request(_ key: EntryKey) -> Bool {
        let now = uptimeNanoseconds(), retryAfter = failureRetryNanoseconds
        let (accepted, startDrain) = state.withLock {
            Self.request(key, in: &$0, now: now, retryAfter: retryAfter)
        }
        if startDrain {
            buildQueue.async { [self] in drainBuilds() }
        }
        return accepted
    }

    private static func request(_ key: EntryKey, in state: inout State, now: UInt64,
                                retryAfter: UInt64) -> (accepted: Bool, startDrain: Bool) {
        if let failedAt = state.failedKeys[key] {
            // A clock that went backwards counts as no time passed.
            guard now >= failedAt, now - failedAt >= retryAfter else { return (false, false) }
            state.failedKeys[key] = nil
        }
        if state.entries.contains(where: { $0.key == key }) || state.building == key {
            // Already here or on its way: nothing older should follow it, and
            // a build called off earlier is wanted again.
            state.wanted = nil
            state.buildingCancelled = false
            return (true, false)
        }
        // The planner asks again on the next frame. Leave an existing
        // serving entry in place while the user is interacting.
        guard ShaderCompilationGate.canCompile else { return (false, false) }
        state.wanted = key
        guard !state.draining else { return (true, false) }
        state.draining = true
        return (true, true)
    }

    /// Drops every entry, queued build and remembered failure: the drawable
    /// changed, or the renderer stopped. Frames in flight keep their entry.
    func removeAll() {
        state.withLock { state in
            state.entries.removeAll()
            state.serving = nil
            state.wanted = nil
            state.buildingCancelled = false
            state.failedKeys.removeAll()
            state.scalerFailures.removeAll()
            state.generation += 1
        }
    }

    // MARK: - Building

    /// The builder loop (build queue only): build the newest wanted key,
    /// publish it, repeat until nothing is wanted.
    private func drainBuilds() {
        while true {
            let next = state.withLock { state -> (key: EntryKey, allowScalers: Bool, generation: Int)? in
                guard let key = state.wanted else {
                    state.building = nil
                    state.draining = false
                    return nil
                }
                state.wanted = nil
                state.building = key
                state.buildingCancelled = false
                return (key, !state.scalerFailures.contains(key), state.generation)
            }
            guard let next else { return }
            let key = next.key
            let started = DispatchTime.now().uptimeNanoseconds
            let result = Result { try Self.build(device: device, key: key, allowScalers: next.allowScalers) }
            let milliseconds = Double(DispatchTime.now().uptimeNanoseconds - started) / 1e6
            let description = Self.describe(key)

            switch result {
            case .success(let built):
                let budget = memoryBudgetBytes
                let published = state.withLock { state -> Bool in
                    let cancelled = state.buildingCancelled
                    state.building = nil
                    state.buildingCancelled = false
                    guard state.generation == next.generation else { return false }
                    if built.scalerCreationFailed { state.scalerFailures.insert(key) }
                    // Latest wins: a newer request means nobody is waiting
                    // for this one, and keeping it would hold a third entry.
                    guard state.wanted == nil, !cancelled else { return false }
                    state.entries.removeAll { $0.key == key }
                    state.entries.append(built.entry)
                    // Oldest first, as the planner will on its next frame. The
                    // entry a frame is rendering through stays whatever the
                    // total: it and the new one coexist until that plan.
                    func overLimits() -> Bool {
                        state.entries.count > FoveatedUpscale.maximumPooledEntries
                            || state.entries.reduce(0) { $0 + $1.key.estimatedBytes } > budget
                    }
                    while overLimits(),
                          let index = state.entries.firstIndex(where: { $0.key != key && $0.key != state.serving }) {
                        state.entries.remove(at: index)
                    }
                    return true
                }
                let megabytes = Double(built.entry.textureBytes) / 1_048_576
                let hasScalers = built.entry.hasScalers
                let scalerFailed = built.scalerCreationFailed
                Self.log.info("""
                    Upscale entry \(description, privacy: .public) built in \(milliseconds, format: .fixed(precision: 1)) ms, \
                    \(megabytes, format: .fixed(precision: 1)) MB, scalers \(hasScalers), \
                    scaler creation failed \(scalerFailed), published \(published)
                    """)
            case .failure(let error):
                if error is ShaderCompilationGate.Deferred {
                    state.withLock { state in
                        state.building = nil
                        state.buildingCancelled = false
                    }
                    continue
                }
                state.withLock { state in
                    state.building = nil
                    state.buildingCancelled = false
                    guard state.generation == next.generation else { return }
                    state.failedKeys[key] = uptimeNanoseconds()
                }
                Self.log.error("""
                    Upscale entry \(description, privacy: .public) failed after \
                    \(milliseconds, format: .fixed(precision: 1)) ms: \(String(describing: error), privacy: .public)
                    """)
            }
        }
    }

    private static func describe(_ key: EntryKey) -> String {
        "\(key.contentSize.width)x\(key.contentSize.height)+\(key.pad) -> "
            + "\(key.outputSize.width)x\(key.outputSize.height) x\(key.viewCount) format \(key.colorFormat.rawValue)"
    }

    /// Builds an entry on the calling thread. Blocks while MetalFX creates
    /// its scalers; the pool calls it on its build queue, tests directly.
    /// An entry whose scalers cannot be created is still returned, without
    /// them.
    static func makeEntry(device: MTLDevice, key: EntryKey) throws -> Entry {
        try build(device: device, key: key, allowScalers: true).entry
    }

    private static func build(device: MTLDevice, key: EntryKey,
                              allowScalers: Bool) throws -> (entry: Entry, scalerCreationFailed: Bool) {
        guard key.outputSize.isPositive, key.contentSize.isPositive, key.viewCount >= 1,
              key.colorFormat != .invalid, key.depthFormat != .invalid else { throw BuildError.invalidKey }

        // The scaler stretches the content over the whole output, so it is
        // only built as a true upscale of the low-res texture.
        let scalable = allowScalers && key.isTrueUpscale
            && min(key.contentSize.width, key.contentSize.height) >= minimumInputShortEdge
            && ScalerSet.isSupported(device: device)
        let scalers = scalable ? try ScalerSet.make(device: device, key: key) : nil

        func array(_ size: FoveatedUpscale.Size, _ format: MTLPixelFormat, _ usage: MTLTextureUsage,
                   _ label: String) throws -> MTLTexture {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: size.width,
                                                                      height: size.height, mipmapped: false)
            descriptor.textureType = .type2DArray
            descriptor.arrayLength = key.viewCount
            descriptor.storageMode = .private
            descriptor.usage = usage
            guard let texture = device.makeTexture(descriptor: descriptor) else {
                throw BuildError.textureAllocationFailed(label)
            }
            texture.label = label
            return texture
        }
        // MetalFX takes one 2D texture per call, so each eye gets a view of
        // its slice, made once here rather than every frame.
        func sliceViews(_ texture: MTLTexture, _ label: String) throws -> [MTLTexture] {
            try (0..<key.viewCount).map { eye in
                guard let view = texture.makeTextureView(pixelFormat: texture.pixelFormat, textureType: .type2D,
                                                         levels: 0..<1, slices: eye..<(eye + 1)) else {
                    throw BuildError.textureAllocationFailed(label)
                }
                view.label = "\(label) \(eye)"
                return view
            }
        }

        // The usages MetalFX needs are only known from a created scaler;
        // they are added to the app's own roles for each texture.
        let ownUsage: MTLTextureUsage = [.renderTarget, .shaderRead]
        let lowColor = try array(key.lowResolutionSize, key.colorFormat,
                                 ownUsage.union(scalers?.colorUsage ?? []), "Foveated Upscale Low Color")
        let lowDepth = try array(key.lowResolutionSize, key.depthFormat, ownUsage, "Foveated Upscale Low Depth")
        guard let scalers else {
            let entry = Entry(key: key, lowColor: lowColor, lowDepth: lowDepth, output: nil, lowColorViews: [],
                              outputViews: [], scalers: nil)
            return (entry, scalable)
        }
        let output = try array(key.outputSize, key.colorFormat, ownUsage.union(scalers.outputUsage),
                               "Foveated Upscale Output")
        let entry = Entry(key: key, lowColor: lowColor, lowDepth: lowDepth, output: output,
                          lowColorViews: try sliceViews(lowColor, "Foveated Upscale Low Color View"),
                          outputViews: try sliceViews(output, "Foveated Upscale Output View"), scalers: scalers)
        return (entry, false)
    }

    // MARK: - Encoding

    /// Encodes the spatial reconstruction of every eye: `entry.lowColor`'s
    /// content region to `entry.output`. False, having encoded nothing, when
    /// the entry has no scalers; the frame then lands bilinear.
    static func encode(commandBuffer: MTLCommandBuffer, entry: Entry,
                       contentSize: FoveatedUpscale.Size? = nil) -> Bool {
        let input = contentSize ?? entry.key.contentSize
        guard let scalers = entry.scalers, input.isPositive, input.fits(in: entry.key.contentSize) else { return false }
        scalers.encode(commandBuffer: commandBuffer, colorViews: entry.lowColorViews,
                       outputViews: entry.outputViews, contentSize: input)
        retain(entry, until: commandBuffer)
        return true
    }

    /// Keeps `entry` alive until `commandBuffer` has run. The pool may drop
    /// its reference on any later frame; nothing else ties a scaler's
    /// lifetime to a command buffer it was encoded into.
    static func retain(_ entry: Entry, until commandBuffer: MTLCommandBuffer) {
        commandBuffer.addCompletedHandler { _ in
            withExtendedLifetime(entry) {}
        }
    }
}

#if canImport(MetalFX) && (os(visionOS) || os(macOS))
/// The spatial scalers of one entry, one per eye.
/// AUDIT — @unchecked Sendable: see `StereoSpatialUpscaler.Entry`.
private struct ScalerSet: @unchecked Sendable {
    let scalers: [MTLFXSpatialScaler]

    static func isSupported(device: MTLDevice) -> Bool {
        MTLFXSpatialScalerDescriptor.supportsDevice(device)
    }

    static func make(device: MTLDevice, key: FoveatedUpscale.EntryKey) throws -> ScalerSet? {
        let descriptor = MTLFXSpatialScalerDescriptor()
        // The whole low-res texture, margin included: the scaler reads two
        // texels past the content region it is given per frame.
        descriptor.inputWidth = key.lowResolutionSize.width
        descriptor.inputHeight = key.lowResolutionSize.height
        descriptor.outputWidth = key.outputSize.width
        descriptor.outputHeight = key.outputSize.height
        descriptor.colorTextureFormat = key.colorFormat
        descriptor.outputTextureFormat = key.colorFormat
        // Always perceptual: the low-resolution image is perceptually spaced
        // in every format, by its own storage (sRGB) or by
        // `FoveatedUpscale.colorEncoding(for:)` (square root on float and
        // linear extended-range formats). Measured on this path, rgba16Float:
        //  - .hdr on linear values overshoots hard at edges and compresses
        //    flat highlights (16 → 15.5, 100 → 84);
        //  - .linear on linear values gives the same image as this to the
        //    last digit, but turns any negative input into NaN;
        //  - .perceptual on linear values hardly reconstructs at all.
        // Perceptual mode passes values above 1 and below 0 through.
        descriptor.colorProcessingMode = .perceptual
        var scalers: [MTLFXSpatialScaler] = []
        for _ in 0..<key.viewCount {
            try ShaderCompilationGate.checkAdmission()
            guard let scaler = descriptor.makeSpatialScaler(device: device) else { return nil }
            scalers.append(scaler)
        }
        return ScalerSet(scalers: scalers)
    }

    var colorUsage: MTLTextureUsage { scalers.reduce(into: []) { $0.formUnion($1.colorTextureUsage) } }
    var outputUsage: MTLTextureUsage { scalers.reduce(into: []) { $0.formUnion($1.outputTextureUsage) } }

    func encode(commandBuffer: MTLCommandBuffer, colorViews: [MTLTexture], outputViews: [MTLTexture],
                contentSize: FoveatedUpscale.Size) {
        for (eye, scaler) in scalers.enumerated() {
            scaler.colorTexture = colorViews[eye]
            // Anchored at the texture's origin and stretched over the whole
            // output: output pixel x is physical pixel x.
            scaler.inputContentWidth = contentSize.width
            scaler.inputContentHeight = contentSize.height
            scaler.outputTexture = outputViews[eye]
            scaler.encode(commandBuffer: commandBuffer)
        }
    }
}
#else
/// No MetalFX on this platform: no entry ever has scalers.
private struct ScalerSet: Sendable {
    static func isSupported(device: MTLDevice) -> Bool { false }
    static func make(device: MTLDevice, key: FoveatedUpscale.EntryKey) throws -> ScalerSet? { nil }

    var colorUsage: MTLTextureUsage { [] }
    var outputUsage: MTLTextureUsage { [] }

    func encode(commandBuffer: MTLCommandBuffer, colorViews: [MTLTexture], outputViews: [MTLTexture],
                contentSize: FoveatedUpscale.Size) {}
}
#endif
