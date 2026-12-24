//
//  PipelineBinaryArchive.swift
//  Threshold
//
//  Cross-launch cache for compiled GPU pipeline binaries (MTLBinaryArchive).
//
//  WHAT THIS FIXES
//  ---------------
//  Building an MTLComputePipelineState/MTLRenderPipelineState runs the Metal
//  *back-end* compiler: it lowers the function's AIR (the bytecode inside
//  `default.metallib`) to GPU machine code (ISA) for this specific device, with
//  this specific set of function constants baked in. That result lives only in
//  the process — at exit it is thrown away, so every cold launch pays the same
//  deterministic compile hitch on the perf-critical first frames, and re-pays it
//  for every function-constant permutation the user touches.
//
//  An `MTLBinaryArchive` is the supported way to persist that back-end result.
//  The flow has two halves, and BOTH are required:
//    1. Lookup — attach the archive to a pipeline descriptor *before* the
//       `makeComputePipelineState` call. If the archive already holds a binary
//       for that exact (function + constants) identity, Metal loads it instead
//       of recompiling.
//    2. Capture — after a successful build, add the descriptor's functions back
//       into the archive, then `serialize(to:)` it to disk so the *next* launch
//       can find them.
//
//  NOTE on the other half of "shader compilation": a binary archive does NOT
//  cache `device.makeLibrary(source:)` (the *front-end* compile of a runtime
//  `.threshfx` string → AIR). There is no `MTLLibrary.write(to:)` API; the only
//  way to persist a runtime-compiled library is `MTLDynamicLibrary.serialize`,
//  which requires restructuring the splice into linked visible-functions. So
//  this type covers the pipeline-state compile (built-ins + presets + the
//  custom path's PSO half), not the custom source compile. See
//  CACHE_AND_MEMORY_DESIGN.md §2.1/§2.2.
//
//  WHY IT IS SAFE
//  --------------
//  An archive miss is transparent: the make* helpers probe with
//  `.failOnBinaryArchiveMiss` ONLY to detect a hit (so a warm launch skips the
//  recompile and the re-serialize), and on a miss fall back to a normal compile
//  and capture the result. A missing, corrupt, stale, or wrong-GPU file that Metal
//  rejects with an error therefore falls back to a normal compile.
//  Simulator builds skip archives entirely: serialization can abort inside
//  MTLLoader when the simulated device has no target GPU architecture. That
//  assertion is not a Swift error and cannot be handled by do/catch.
//
//  INVALIDATION
//  ------------
//  A serialized archive is specific to the GPU and the exact shader binaries it
//  was built from. The on-disk filename is keyed by `device.registryID` (per-GPU),
//  the OS version+build string, app version, Debug/Release configuration, and a
//  generated fingerprint of shader sources. On a key change we prune
//  the stale same-purpose file, so a version bump costs exactly one cold compile
//  and then steady-state cache. Metal additionally validates archive
//  compatibility internally on load — the key only reduces rejection churn.
//
//  THREADING
//  ---------
//  Lazy pipeline builds run on concurrent `Task.detached` executors. The archive
//  is read *inside* `makeRenderPipelineState` (the binary lookup) as well as
//  mutated by capture and `serialize`, so ALL THREE — build, capture, serialize —
//  are serialized under `lock` (see `makeRenderPipeline`). A lock that guarded
//  only the writers would still leave the in-Metal read racing a concurrent
//  capture. `@unchecked Sendable` is sound for that reason. `serialize` is
//  blocking disk I/O and must be called off the render loop (a background task).
//

import Foundation
@preconcurrency import Metal
import os
import Synchronization

final class PipelineBinaryArchive: @unchecked Sendable {
    private static let log = Logger(subsystem: "Threshold", category: "PipelineArchive")

    private let lock = NSLock()
    /// The device this archive's binaries belong to. Lookups and captures are
    /// only valid for pipelines built on this exact MTLDevice object.
    let device: MTLDevice
    private let fileURL: URL
    private let archive: MTLBinaryArchive?
    private var dirty = false

    /// - Parameters:
    ///   - device: the Metal device whose pipelines are cached. Its `registryID`
    ///     scopes the on-disk key — a serialized archive is GPU-specific.
    ///   - purpose: short tag distinguishing archives (e.g. `"compute"`), so the
    ///     compute and render paths keep separate files under one directory.
    init?(device: MTLDevice, purpose: String) {
        #if targetEnvironment(simulator)
        // iOS 26.5 Simulator can build pipelines but aborts during archive
        // serialization with "Target device architecture is nil". Return before
        // any archive or disk access; callers already compile normally when nil.
        return nil
        #else
        guard let dir = Self.cacheDirectory() else { return nil }
        MetalArchiveWorkingFolders.pruneOncePerProcess()
        self.device = device
        let key = Self.invalidationKey(device: device)
        let url = dir.appendingPathComponent("\(purpose)-\(key).metallib")
        self.fileURL = url

        // Drop stale archives for this purpose (different OS/app/GPU key) so a
        // version bump pays exactly one cold compile, then steady-state cache.
        Self.pruneStaleArchives(in: dir, purpose: purpose, keep: url)

        self.archive = Self.loadArchive(device: device, fileURL: url)
        if archive == nil {
            Self.log.debug("Pipeline archive unavailable; falling back to per-launch compile.")
        }
        #endif
    }

    // MARK: - Process-wide instances

    private static let sharedArchives = Mutex<[String: PipelineBinaryArchive]>([:])

    /// One archive per (purpose, GPU) for the whole process. Every instance
    /// loads the file once and `serialize(to:)` writes its whole in-memory
    /// archive, so two instances on one file drop each other's captures (last
    /// writer wins). Sharing also deduplicates work: a build that waits on
    /// `lock` behind an identical build hits the freshly captured binary.
    /// The first call does disk I/O; call it off the main thread.
    static func shared(device: MTLDevice, purpose: String) -> PipelineBinaryArchive? {
        let key = "\(purpose)-\(device.registryID)"
        return sharedArchives.withLock { archives in
            if let existing = archives[key] { return existing }
            guard let created = PipelineBinaryArchive(device: device, purpose: purpose) else { return nil }
            archives[key] = created
            return created
        }
    }

    /// Replace the shared instance with one bound to `device`. For a renderer
    /// whose device is a different MTLDevice object than the one that opened
    /// the shared archive: binaries are per device object, so it needs its own
    /// instance, and replacing (not adding) keeps one live writer per file.
    /// Call only after the launch prewarm has stopped starting work.
    static func replaceShared(device: MTLDevice, purpose: String) -> PipelineBinaryArchive? {
        let key = "\(purpose)-\(device.registryID)"
        return sharedArchives.withLock { archives in
            if let existing = archives[key], existing.device === device { return existing }
            let created = PipelineBinaryArchive(device: device, purpose: purpose)
            archives[key] = created
            return created
        }
    }

    // MARK: - Pipeline integration

    /// Build a render pipeline with the archive
    /// attached for binary lookup, then capture the freshly-built functions — all
    /// under `lock`, so the archive read inside `makeRenderPipelineState` cannot
    /// race a concurrent capture/serialize on another build task. When the on-disk
    /// archive failed to load (`archive == nil`) this degrades to a plain build.
    func makeRenderPipeline(device: MTLDevice,
                            descriptor: MTLRenderPipelineDescriptor) throws -> MTLRenderPipelineState {
        guard let archive else {
            return try device.makeRenderPipelineState(descriptor: descriptor)
        }
        let wait = RenderTrace.begin("Pipeline Archive Wait")
        lock.lock()
        RenderTrace.end("Pipeline Archive Wait", wait)
        defer { lock.unlock() }
        let build = RenderTrace.begin("Archived Pipeline Build")
        defer { RenderTrace.end("Archived Pipeline Build", build) }
        descriptor.binaryArchives = [archive]
        // Hit: load the persisted binary — no recompile, no dirtying,
        // so a warm launch doesn't re-serialize unchanged.
        if let cached = try? device.makeRenderPipelineState(descriptor: descriptor,
                                                            options: .failOnBinaryArchiveMiss,
                                                            reflection: nil) {
            RenderTrace.event("Pipeline Archive Hit")
            return cached
        }
        RenderTrace.event("Pipeline Archive Miss")
        // Miss: compile, capture for the next launch, and mark dirty.
        let pipeline = try device.makeRenderPipelineState(descriptor: descriptor)
        do {
            try archive.addRenderPipelineFunctions(descriptor: descriptor)
            dirty = true
        } catch {
            Self.log.debug("addRenderPipelineFunctions failed: \(error.localizedDescription, privacy: .public)")
        }
        return pipeline
    }

    // MARK: - Persistence

    /// Write the archive to disk if anything new was added since the last write.
    /// Blocking disk I/O — call from a low-priority/background context, never the
    /// render loop.
    func serializeIfDirty() {
        let wait = RenderTrace.begin("Pipeline Archive Wait")
        lock.lock()
        RenderTrace.end("Pipeline Archive Wait", wait)
        defer { lock.unlock() }
        guard dirty, let archive else { return }
        let write = RenderTrace.begin("Pipeline Archive Write")
        defer { RenderTrace.end("Pipeline Archive Write", write) }
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try archive.serialize(to: fileURL)
            dirty = false
            Self.log.debug("Serialized pipeline archive → \(self.fileURL.lastPathComponent, privacy: .public)")
        } catch {
            Self.log.debug("serialize failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: - Disk helpers

    private static func loadArchive(device: MTLDevice, fileURL: URL) -> MTLBinaryArchive? {
        let descriptor = MTLBinaryArchiveDescriptor()
        if FileManager.default.fileExists(atPath: fileURL.path) {
            descriptor.url = fileURL   // load existing; Metal validates compatibility
        }
        if let existing = try? device.makeBinaryArchive(descriptor: descriptor) {
            return existing
        }
        // The on-disk file was rejected (incompatible/corrupt). Start fresh so new
        // builds can still be captured for the next launch.
        return try? device.makeBinaryArchive(descriptor: MTLBinaryArchiveDescriptor())
    }

    private static func cacheDirectory() -> URL? {
        guard let base = try? FileManager.default.url(for: .applicationSupportDirectory,
                                                      in: .userDomainMask,
                                                      appropriateFor: nil,
                                                      create: true) else { return nil }
        return base.appendingPathComponent("ThresholdPipelineArchive", isDirectory: true)
    }

    /// Composite of per-GPU id + OS version/build + app build. `CFBundleVersion`
    /// identifies releases; the generated source fingerprint identifies local
    /// shader rebuilds too. The OS string captures driver/OS
    /// revisions that change ISA. Uses a stable manual hash — `Hasher` is salted
    /// per process and would never match across launches.
    private static func invalidationKey(device: MTLDevice) -> String {
        let os = ProcessInfo.processInfo.operatingSystemVersionString
        let bundle = (Bundle.main.infoDictionary?["CFBundleVersion"] as? String) ?? "0"
        #if DEBUG
        let configuration = "debug"
        #else
        let configuration = "release"
        #endif
        return "r\(device.registryID)-\(sanitize(os))-v\(sanitize(bundle))-\(configuration)-\(EmbeddedMetalSources.shaderBuildFingerprint)"
    }

    private static func sanitize(_ s: String) -> String {
        String(s.map { ($0.isLetter || $0.isNumber) ? $0 : "_" })
    }

    private static func pruneStaleArchives(in dir: URL, purpose: String, keep: URL) {
        guard let items = try? FileManager.default.contentsOfDirectory(at: dir,
                                                                       includingPropertiesForKeys: nil) else { return }
        let prefix = "\(purpose)-"
        for item in items where item.lastPathComponent.hasPrefix(prefix)
            && item.lastPathComponent != keep.lastPathComponent {
            try? FileManager.default.removeItem(at: item)
        }
    }
}

/// Removes the working folders Metal leaves behind for binary archives.
///
/// Metal creates a `gpuarchiver-*` folder in the app's cache the first time an
/// `MTLBinaryArchive` object captures a pipeline it did not load from disk
/// (tens of MB each) and never removes it: not when the archive is released,
/// not after `serialize(to:)`, not when the app quits. Left alone they grow by
/// about one per launch (this Mac reached 100 GB).
///
/// A folder is still needed while its archive object is alive: with it gone,
/// further captures and `serialize(to:)` throw. Nothing on disk says which
/// process owns a folder, so only folders that cannot be, or are very unlikely
/// to be, in use are removed: those last written before this machine booted,
/// and those untouched for `idleLimit`. A process that has captured nothing
/// for that long and loses its folder falls back to compiling without
/// persisting, which `PipelineBinaryArchive` already handles.
enum MetalArchiveWorkingFolders {
    private static let log = Logger(subsystem: "Threshold", category: "PipelineArchive")
    static let idleLimit: TimeInterval = 3 * 24 * 60 * 60
    private static let folderPrefix = "gpuarchiver-"

    private static let pruneOnce: Void = {
        // Unit tests must not clear the developer's caches.
        let environment = ProcessInfo.processInfo.environment
        guard environment["XCTestConfigurationFilePath"] == nil,
              environment["THRESHOLD_HEADLESS_TEST_HOST"] != "1",
              let directory = directory() else { return }
        // A backlog can hold thousands of folders; never on a caller's queue.
        DispatchQueue.global(qos: .background).async {
            let removed = prune(directory: directory, now: Date(), bootTime: bootTime())
            if removed > 0 {
                log.info("Removed \(removed, privacy: .public) leftover Metal archive working folders.")
            }
        }
    }()

    static func pruneOncePerProcess() { _ = pruneOnce }

    /// Removes the stale `gpuarchiver-*` folders in `directory`; returns how many.
    @discardableResult
    static func prune(directory: URL, now: Date, bootTime: Date?) -> Int {
        let fileManager = FileManager.default
        let keys: [URLResourceKey] = [.isDirectoryKey, .contentModificationDateKey]
        guard let folders = try? fileManager.contentsOfDirectory(at: directory,
                                                                 includingPropertiesForKeys: keys) else { return 0 }
        var removed = 0
        for folder in folders where folder.lastPathComponent.hasPrefix(folderPrefix) {
            guard (try? folder.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true,
                  let lastWrite = lastWrite(of: folder, keys: keys) else { continue }
            let predatesBoot = bootTime.map { lastWrite < $0 } ?? false
            guard predatesBoot || now.timeIntervalSince(lastWrite) > idleLimit else { continue }
            if (try? fileManager.removeItem(at: folder)) != nil { removed += 1 }
        }
        return removed
    }

    /// Newest modification date of the folder and its direct children (Metal
    /// rewrites `PersistentState` in place, which leaves the folder's own date).
    private static func lastWrite(of folder: URL, keys: [URLResourceKey]) -> Date? {
        var newest = (try? folder.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        let children = (try? FileManager.default.contentsOfDirectory(at: folder,
                                                                    includingPropertiesForKeys: keys)) ?? []
        for child in children {
            guard let date = (try? child.resourceValues(forKeys: [.contentModificationDateKey]))?
                .contentModificationDate else { continue }
            newest = max(newest ?? date, date)
        }
        return newest
    }

    /// `<per-user cache dir>/<bundle id>/com.apple.gpuarchiver`. In a sandboxed
    /// build the per-user cache dir is already the container's.
    private static func directory() -> URL? {
        guard let bundleID = Bundle.main.bundleIdentifier else { return nil }
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        guard confstr(_CS_DARWIN_USER_CACHE_DIR, &buffer, buffer.count) > 0 else { return nil }
        let length = buffer.firstIndex(of: 0) ?? buffer.count
        let cache = String(decoding: buffer[..<length].map { UInt8(bitPattern: $0) }, as: UTF8.self)
        guard !cache.isEmpty else { return nil }
        return URL(fileURLWithPath: cache, isDirectory: true)
            .appendingPathComponent(bundleID, isDirectory: true)
            .appendingPathComponent("com.apple.gpuarchiver", isDirectory: true)
    }

    private static func bootTime() -> Date? {
        var time = timeval()
        var size = MemoryLayout<timeval>.stride
        guard sysctlbyname("kern.boottime", &time, &size, nil, 0) == 0, time.tv_sec > 0 else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(time.tv_sec) + TimeInterval(time.tv_usec) / 1_000_000)
    }
}
