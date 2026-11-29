#if (os(macOS) || os(iOS)) && canImport(MetalFX)
import Dispatch
import Metal
import MetalFX
import Synchronization
import simd
#if os(iOS)
import os
#endif

/// Mac/iOS MetalFX *temporal* upscaler. Rather than resolving a single frame,
/// the temporal scaler accumulates sub-pixel-jittered history using a depth buffer
/// and per-pixel motion vectors, giving markedly better stability/detail at low
/// render scales.
///
/// The color format is the drawable's (`bgra8Unorm_srgb`, or `rgba16Float` on
/// an EDR drawable), so the raymarch pipelines need no separate variant. If a
/// given driver/format combination is rejected, `prepare` returns `false` and
/// the caller falls back to the basic Catmull-Rom upscale (or direct render).
///
/// ONE scaler serves every Definition at a given output size. It is created
/// with MetalFX dynamic resolution (`inputContentPropertiesEnabled`): the input
/// textures are allocated at the largest input the platform allows
/// (`maxInputScale` × output) and each frame renders into, and tells MetalFX to
/// read, only the top-left `inputSize` region of them. A Render Quality drag
/// therefore never rebuilds the scaler or drops temporal history; only a new
/// OUTPUT size (window resize) does.
///
/// Scaler construction is EXPENSIVE — `makeTemporalScaler` blocks its thread
/// for a measured 0.2–2 s — so builds run on ONE private serial queue,
/// coalesced latest-wins: until the scaler for the current output lands,
/// `prepare` returns `false` and the caller uses the exact-size basic fallback.
///
/// Builds must NOT run on the Swift cooperative pool: the compile blocks its
/// thread, sizes arrive faster than builds finish, and under Xcode's Metal
/// diagnostics (GPU capture / HUD / API validation) `makeTemporalScaler` can
/// wedge in dispatch_group_wait indefinitely — enough concurrent blocked
/// builds would strand every cooperative thread in the app. A wedged build on
/// the private queue strands only that queue; `prepare` keeps using the exact-
/// size basic fallback and logs the stall once instead of freezing.
///
/// Thread shape: `prepare`/`encode`/`requestReset` are render-thread calls;
/// the exposed texture properties are render-thread-only mirrors of the
/// built entry. All cross-thread state lives under one Mutex.
/// AUDIT — @unchecked Sendable: the Mutex guards everything the build queue
/// touches; the exposed `MTLTexture` vars are written in `prepare` and read
/// by the render thread within the same frame.
final class ViewportTemporalUpscaler: @unchecked Sendable {
    typealias Size = ViewportPixelSize

    static let minimumInputShortEdge = ViewportTextureSupport.minimumInputShortEdge
    static let motionFormat: MTLPixelFormat = .rg16Float
    /// MetalFX temporal scaling supports at most 3× per dimension. Inputs below
    /// `output / maxScaleFactor` are rejected (caller falls back to basic).
    /// (`supportedInputContentMaxScale` reports 3.0 on Apple silicon; a device
    /// reporting less narrows the range in `prepare`.)
    static let maxScaleFactor = 3.0

    /// One ready configuration: the scaler plus every texture it owns.
    /// AUDIT — @unchecked: immutable references to Metal objects (documented
    /// thread-safe); the scaler's mutable per-encode properties are only
    /// touched by the render thread (encode).
    private struct Pass: @unchecked Sendable {
        let colorTexture: MTLTexture
        let depthTexture: MTLTexture
        let motionTexture: MTLTexture
        let outputTexture: MTLTexture
        let scaler: MTLFXTemporalScaler
    }

    /// One scaler configuration: the output size plus the allocated (largest)
    /// input size. The per-frame content size is not part of it.
    private struct Key: Hashable, Sendable {
        let inW: Int, inH: Int, outW: Int, outH: Int
    }

    private struct Entry: Sendable {
        let key: Key
        let pass: Pass
        /// Set on build and when temporal re-engages after frames on another
        /// path: the accumulated history is stale — reset, don't ghost.
        var needsReset: Bool
    }

    private struct State: Sendable {
        /// The built scaler for the current output size, if any. Only one is
        /// kept: it pins full-resolution output + MetalFX history textures.
        var entry: Entry?
        /// Descriptor/allocation failures are negative-cached for this output
        /// size so an unsupported configuration is not rebuilt every frame.
        var failedKeys: Set<Key> = []
        /// Keys refused for lack of memory headroom (iOS) and the uptime after
        /// which they may be tried again. Headroom is transient (launch
        /// prewarm, a background spike), so it must not become a permanent
        /// `failedKeys` entry that turns temporal off for the session.
        var headroomRetryAfter: [Key: TimeInterval] = [:]
        /// Whether `prepare` returned the entry this frame — `encode` requires it.
        var isActive = false
        /// The most recent requested output size; a completed build for a
        /// stale output (mid-resize) is discarded on arrival.
        var currentOutput = SIMD2<Int>(0, 0)
        /// The newest missing key (latest-wins: a resize's intermediate sizes
        /// overwrite each other here; only what's still wanted gets built).
        var wanted: Key?
        /// Whether the builder loop is live on `buildQueue`.
        var draining = false
        /// The key the builder is compiling right now — `prepare` skips
        /// re-requesting it, and ages it to detect a wedged build.
        var inFlight: Key?
        /// Consecutive `prepare` calls (≈ frames) the SAME key has been in
        /// flight; past `stalledBuildFrameLimit` it logs once.
        var inFlightAge = 0
        var reportedStall = false
        /// `requestReset` latches here; `encode` folds it into the entry's reset.
        var resetRequested = true
    }

    private let device: MTLDevice
    private let colorFormat: MTLPixelFormat
    private let depthFormat: MTLPixelFormat
    /// The MetalFX output is written via compute, which sRGB pixel formats do
    /// not support on Apple Silicon. Use the non-sRGB twin (same bit layout);
    /// the blit samples it without sRGB decode and writes to the sRGB drawable,
    /// so the linear round-trip matches the basic path.
    private let outputFormat: MTLPixelFormat
    private let state = Mutex<State>(State())
    /// Largest input, as a fraction of the output, the platform's Render
    /// Quality range can request. Sizes the input textures and sets the
    /// scaler's smallest upscale factor.
    private let maxInputScale: Float
    /// Largest upscale factor this device's scaler accepts.
    private let deviceMaxScaleFactor: Double
    /// The one thread scaler builds may occupy (see header).
    private let buildQueue = DispatchQueue(
        label: "com.polinate.threshold.mac-mfx-build", qos: .userInitiated)
    /// ~5–10 s at 60–120 fps before an in-flight build is reported stalled.
    private static let stalledBuildFrameLimit = 600

    // Render-thread mirrors of the built entry (what `prepare` chose this
    // frame). The color/depth/motion textures are allocated at the LARGEST
    // input size; only their top-left `inputSize` region is this frame's content.
    /// This frame's content size within the input textures.
    private(set) var inputSize = Size(width: 0, height: 0)
    private(set) var outputSize = Size(width: 0, height: 0)
    /// Low-resolution color target the raymarch renders into.
    private(set) var colorTexture: MTLTexture?
    /// Low-resolution depth (sampled by the motion pass and read by the scaler).
    private(set) var depthTexture: MTLTexture?
    /// Screen-space motion vectors produced by the motion pass.
    private(set) var motionTexture: MTLTexture?
    /// Full-resolution upscaled output, sampled by the blit pass.
    private(set) var outputTexture: MTLTexture?

    init(device: MTLDevice, colorFormat: MTLPixelFormat, depthFormat: MTLPixelFormat,
         maxInputScale: Float) {
        self.device = device
        self.colorFormat = colorFormat
        self.depthFormat = depthFormat
        self.outputFormat = Self.writableTwin(of: colorFormat)
        self.maxInputScale = min(1, max(maxInputScale, Float(1.0 / Self.maxScaleFactor)))
        self.deviceMaxScaleFactor = MTLFXTemporalScalerDescriptor.supportsDevice(device)
            ? min(Self.maxScaleFactor,
                  Double(MTLFXTemporalScalerDescriptor.supportedInputContentMaxScale(device: device)))
            : Self.maxScaleFactor
    }

    /// The input texture size allocated for an output size: the largest content
    /// the platform can request (never smaller than MetalFX's minimum edge).
    private func allocatedInputSize(outputWidth: Int, outputHeight: Int) -> (Int, Int) {
        let scale = Double(maxInputScale)
        let w = min(outputWidth, Int((Double(outputWidth) * scale).rounded(.up)))
        let h = min(outputHeight, Int((Double(outputHeight) * scale).rounded(.up)))
        return (max(w, 1), max(h, 1))
    }

    /// Maps an sRGB pixel format to its writable non-sRGB equivalent (same bit
    /// layout). Non-sRGB formats are returned unchanged.
    private static func writableTwin(of format: MTLPixelFormat) -> MTLPixelFormat {
        switch format {
        case .bgra8Unorm_srgb: return .bgra8Unorm
        case .rgba8Unorm_srgb: return .rgba8Unorm
        default: return format
        }
    }

    /// Prepares the scaler for the output size and selects `inputWidth` ×
    /// `inputHeight` as this frame's content region. Returns `true` when the
    /// scaler is READY and can serve exactly that content size. Returns `false`
    /// (caller falls back to exact-size basic/direct rendering) while the
    /// scaler for this output builds in the background, or when the size is
    /// outside what MetalFX supports. Never blocks.
    func prepare(inputWidth: Int, inputHeight: Int, outputWidth: Int, outputHeight: Int) -> Bool {
        let (allocW, allocH) = allocatedInputSize(outputWidth: outputWidth, outputHeight: outputHeight)
        guard MTLFXTemporalScalerDescriptor.supportsDevice(device),
              min(inputWidth, inputHeight) >= Self.minimumInputShortEdge,
              inputWidth <= allocW,
              inputHeight <= allocH,
              Double(outputWidth) <= Double(inputWidth) * deviceMaxScaleFactor,
              Double(outputHeight) <= Double(inputHeight) * deviceMaxScaleFactor else {
            state.withLock { $0.isActive = false }
            clearActiveMirrors()
            return false
        }

        let key = Key(inW: allocW, inH: allocH, outW: outputWidth, outH: outputHeight)
        let (pass, startDrain, reportStall): (Pass?, Bool, Bool) = state.withLock { s in
            // A changed output size (window resize) strands the entry's
            // full-resolution textures — drop it.
            let out = SIMD2(outputWidth, outputHeight)
            if s.currentOutput != out {
                s.currentOutput = out
                s.entry = nil
                s.failedKeys.removeAll()
                s.headroomRetryAfter.removeAll()
            }

            // Age the in-flight build; report a wedge exactly once per build.
            var reportStall = false
            if s.inFlight != nil {
                s.inFlightAge += 1
                if s.inFlightAge == Self.stalledBuildFrameLimit, !s.reportedStall {
                    s.reportedStall = true
                    reportStall = true
                }
            }

            if var entry = s.entry, entry.key == key {
                // Re-engaged after frames on another path: its history is
                // frames old — reset, don't ghost.
                entry.needsReset = entry.needsReset || !s.isActive
                s.entry = entry
                s.isActive = true
                s.wanted = nil
                return (entry.pass, false, reportStall)
            }
            s.isActive = false

            if s.failedKeys.contains(key) {
                s.wanted = nil
                return (nil, false, reportStall)
            }
            if let retryAt = s.headroomRetryAfter[key] {
                guard ProcessInfo.processInfo.systemUptime >= retryAt else {
                    s.wanted = nil
                    return (nil, false, reportStall)
                }
                s.headroomRetryAfter[key] = nil
            }

            // Miss: latest-wins — overwrite whatever stale size a live resize
            // left here. If the builder is ALREADY on this exact key, clear any
            // older queued size; the in-flight result is what is wanted again.
            var startDrain = false
            if s.inFlight == key {
                s.wanted = nil
            } else {
                s.wanted = key
                if !s.draining {
                    s.draining = true
                    startDrain = true
                }
            }
            return (nil, startDrain, reportStall)
        }

        if reportStall {
            print("""
                ⚠️ Mac temporal scaler build stalled (>\(Self.stalledBuildFrameLimit) \
                frames in makeTemporalScaler) — Xcode Metal diagnostics (GPU \
                capture / HUD / API validation) can wedge it; rendering \
                continues through the basic/full-resolution fallback
                """)
        }
        if startDrain {
            buildQueue.async { [self] in drainBuilds() }
        }
        guard let pass else {
            clearActiveMirrors()
            return false
        }
        inputSize = Size(width: inputWidth, height: inputHeight)
        outputSize = Size(width: pass.outputTexture.width, height: pass.outputTexture.height)
        colorTexture = pass.colorTexture
        depthTexture = pass.depthTexture
        motionTexture = pass.motionTexture
        outputTexture = pass.outputTexture
        return true
    }

    private func clearActiveMirrors() {
        colorTexture = nil
        depthTexture = nil
        motionTexture = nil
        outputTexture = nil
        inputSize = Size(width: 0, height: 0)
        outputSize = Size(width: 0, height: 0)
    }

    /// Forces the next encode to reset accumulated history (e.g. view reset).
    func requestReset() {
        state.withLock { $0.resetRequested = true }
    }

    /// The builder loop (buildQueue only): take the newest wanted key, build
    /// it, publish, repeat until nothing is wanted. A key whose OUTPUT went
    /// stale mid-compile (resize) is dropped.
    private func drainBuilds() {
        while true {
            let next: Key? = state.withLock { s in
                guard let key = s.wanted,
                      s.currentOutput == SIMD2(key.outW, key.outH) else {
                    s.wanted = nil
                    s.draining = false
                    s.inFlight = nil
                    s.inFlightAge = 0
                    return nil
                }
                s.wanted = nil
                s.inFlight = key
                s.inFlightAge = 0
                s.reportedStall = false
                return key
            }
            guard let key = next else { return }

            let started = ProcessInfo.processInfo.systemUptime
            let outcome = build(key: key)
            let seconds = ProcessInfo.processInfo.systemUptime - started
            if seconds > 5 {
                print("""
                    ⚠️ Mac temporal scaler build took \(Int(seconds))s \
                    (\(key.inW)x\(key.inH)→\(key.outW)x\(key.outH)) — expected \
                    0.2–2s; Metal diagnostics slow this dramatically
                    """)
            }

            state.withLock { s in
                s.inFlight = nil
                s.inFlightAge = 0
                // Discard a build that raced a resize (stale output).
                guard s.currentOutput == SIMD2(key.outW, key.outH) else { return }
                let built: Pass
                switch outcome {
                case .built(let pass):
                    built = pass
                case .noHeadroom:
                    s.headroomRetryAfter[key] = ProcessInfo.processInfo.systemUptime
                        + Self.headroomRetryInterval
                    return
                case .unsupported:
                    s.failedKeys.insert(key)
                    return
                }
                s.failedKeys.remove(key)
                s.entry = Entry(key: key, pass: built, needsReset: true)
            }
        }
    }

    /// Rough upper bound of what one configuration allocates: our four textures
    /// plus MetalFX's private history (assumed ~3 more output-sized float
    /// surfaces; Apple does not publish the figure).
    static func estimatedBytes(inputWidth: Int, inputHeight: Int,
                               outputWidth: Int, outputHeight: Int,
                               colorFormat: MTLPixelFormat) -> Int {
        let colorBytes = colorFormat == .rgba16Float ? 8 : 4
        let inputPixels = inputWidth * inputHeight
        let outputPixels = outputWidth * outputHeight
        // Input color + depth32 + motion rg16F, then output + history.
        return inputPixels * (colorBytes + 4 + 4) + outputPixels * colorBytes * 4
    }

    /// iOS only: refuse a build that would leave the process near its memory
    /// limit; the caller then stays on the basic upscale. `os_proc_available_memory`
    /// is what remains before the jetsam limit; require twice the estimate as
    /// margin (Apple does not publish MetalFX's history size).
    private func hasMemoryHeadroom(for key: Key) -> Bool {
        #if os(iOS)
        let needed = Self.estimatedBytes(inputWidth: key.inW, inputHeight: key.inH,
                                         outputWidth: key.outW, outputHeight: key.outH,
                                         colorFormat: colorFormat)
        let available = Int(os_proc_available_memory())
        guard available >= needed * 2 else {
            print("⚠️ iOS temporal scaler skipped: needs ~\(needed >> 20) MB, "
                  + "\(available >> 20) MB available; basic until a retry in \(Int(Self.headroomRetryInterval)) s")
            return false
        }
        #endif
        return true
    }

    private enum BuildOutcome {
        case built(Pass)
        /// Transient: retried after `headroomRetryInterval`.
        case noHeadroom
        /// Deterministic descriptor/allocation failure: negative-cached.
        case unsupported
    }

    private static let headroomRetryInterval: TimeInterval = 3

    private func build(key: Key) -> BuildOutcome {
        guard hasMemoryHeadroom(for: key) else { return .noHeadroom }
        guard let pass = makePass(key: key) else { return .unsupported }
        return .built(pass)
    }

    private func makePass(key: Key) -> Pass? {
        let descriptor = MTLFXTemporalScalerDescriptor()
        descriptor.inputWidth = key.inW
        descriptor.inputHeight = key.inH
        descriptor.outputWidth = key.outW
        descriptor.outputHeight = key.outH
        descriptor.colorTextureFormat = colorFormat
        descriptor.depthTextureFormat = depthFormat
        descriptor.motionTextureFormat = Self.motionFormat
        descriptor.outputTextureFormat = outputFormat
        // Dynamic resolution: the scale factors are output ÷ content. The
        // smallest is the allocated input itself; the largest is the device cap.
        descriptor.isInputContentPropertiesEnabled = true
        descriptor.inputContentMinScale = max(
            MTLFXTemporalScalerDescriptor.supportedInputContentMinScale(device: device),
            min(Float(key.outW) / Float(key.inW), Float(key.outH) / Float(key.inH)))
        descriptor.inputContentMaxScale = Float(deviceMaxScaleFactor)

        guard let made = descriptor.makeTemporalScaler(device: device) else {
            print("❌ Mac MetalFX makeTemporalScaler failed: input=\(key.inW)x\(key.inH) output=\(key.outW)x\(key.outH)")
            return nil
        }

        // These are minimum requirements reported by the scaler implementation
        // for this device/OS. Combine them with the render/read roles Threshold
        // itself needs; hardcoded flags can become invalid as MetalFX changes its
        // internal encoder path.
        var colorUsage = made.colorTextureUsage
        colorUsage.formUnion([.renderTarget, .shaderRead])
        var depthUsage = made.depthTextureUsage
        depthUsage.formUnion([.renderTarget, .shaderRead])
        var motionUsage = made.motionTextureUsage
        motionUsage.formUnion([.renderTarget, .shaderRead])
        var outputUsage = made.outputTextureUsage
        outputUsage.formUnion([.shaderRead, .renderTarget])

        guard
            let color = makeTexture(width: key.inW, height: key.inH,
                                    format: colorFormat,
                                    usage: colorUsage,
                                    label: "Mac Temporal Color"),
            let depth = makeTexture(width: key.inW, height: key.inH,
                                    format: depthFormat,
                                    usage: depthUsage,
                                    label: "Mac Temporal Depth"),
            let motion = makeTexture(width: key.inW, height: key.inH,
                                     format: Self.motionFormat,
                                     usage: motionUsage,
                                     label: "Mac Temporal Motion"),
            let output = makeTexture(width: key.outW, height: key.outH,
                                     format: outputFormat,
                                     usage: outputUsage,
                                     label: "Mac Temporal Output")
        else { return nil }
        // Raymarch depth is standard 0 (near) … 1 (far) — not reversed.
        made.isDepthReversed = false
        return Pass(colorTexture: color, depthTexture: depth,
                    motionTexture: motion, outputTexture: output, scaler: made)
    }

    /// Encodes the temporal upscale for the content region `prepare` just
    /// selected (render thread, same frame). `jitterPixels` is the sub-pixel
    /// offset that was applied to the projection this frame (input-pixel
    /// units); `forceReset` discards history (camera cut / view reset).
    func encode(commandBuffer: MTLCommandBuffer,
                jitterPixels: SIMD2<Float>,
                forceReset: Bool) {
        let ready: (Pass, Bool)? = state.withLock { s in
            guard s.isActive, var entry = s.entry else { return nil }
            let reset = entry.needsReset || s.resetRequested || forceReset
            entry.needsReset = false
            s.resetRequested = false
            s.entry = entry
            return (entry.pass, reset)
        }
        guard let (pass, reset) = ready else { return }

        // Set reset BEFORE textures: newer MetalFX SDK versions clear tracked
        // texture state when reset=true, so textures must be (re-)assigned after.
        pass.scaler.reset = reset

        pass.scaler.colorTexture = pass.colorTexture
        pass.scaler.depthTexture = pass.depthTexture
        pass.scaler.motionTexture = pass.motionTexture
        pass.scaler.outputTexture = pass.outputTexture
        pass.scaler.inputContentWidth = inputSize.width
        pass.scaler.inputContentHeight = inputSize.height
        // MetalFX expects the jitter offset that shifts samples relative to the
        // pixel center, in input pixels.
        pass.scaler.jitterOffsetX = jitterPixels.x
        pass.scaler.jitterOffsetY = jitterPixels.y
        // Motion vectors are stored as UV-space deltas over the content region;
        // scale to input pixels.
        pass.scaler.motionVectorScaleX = Float(inputSize.width)
        pass.scaler.motionVectorScaleY = Float(inputSize.height)

        pass.scaler.encode(commandBuffer: commandBuffer)
    }

    private func makeTexture(width: Int,
                             height: Int,
                             format: MTLPixelFormat,
                             usage: MTLTextureUsage,
                             label: String) -> MTLTexture? {
        ViewportTextureSupport.makeTexture(device: device,
                                          width: width,
                                          height: height,
                                          format: format,
                                          usage: usage,
                                          depthFormat: depthFormat,
                                          label: label)
    }
}
#endif
