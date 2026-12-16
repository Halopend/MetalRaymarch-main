import Foundation
import Metal
import Synchronization

/// Each renderer owns one instance and calls select on its render thread.
/// Compilation holds at most one pending PSO and one completed specialization.
final class BlitParameterSpecializer: @unchecked Sendable {
    static let wordCount = MemoryLayout<ViewportBlitParams>.stride / 4
    private static let constantBase = 768  // Matches Post/MetalFXResolve.h.

    enum Pass: String {
        case mono = "macBlitFragment"
        case stereo = "stereoConvolutionFragment"

        // Mono also reads smoothing (7) and edge anti-aliasing (33).
        func uses(_ slot: Int) -> Bool {
            (0..<7).contains(slot) || (8..<33).contains(slot)
                || (self == .mono && (slot == 7 || slot == 33))
        }
    }

    struct Selection {
        let pipeline: MTLRenderPipelineState
        let readsParameters: Bool
    }

    private struct Key: Equatable {
        let format: MTLPixelFormat
        let plan: String
    }
    private struct State {
        var ready: (Key, Selection)?
        var building = false
        var failed: Key?
        var retryAfter: TimeInterval = 0
    }

    private let pass: Pass
    private var tracker = ShaderParameterBakeTracker()
    private var words = [UInt32?](repeating: nil, count: BlitParameterSpecializer.wordCount)
    private let state = Mutex(State())
    private let queue = DispatchQueue(label: "Threshold.blit-specialization", qos: .utility)

    init(_ pass: Pass) { self.pass = pass }

    func select(params: ViewportBlitParams, fallback: MTLRenderPipelineState,
                format: MTLPixelFormat, now: TimeInterval, bakingEnabled: Bool = true) -> Selection {
        let generic = Selection(pipeline: fallback, readsParameters: true)
        guard bakingEnabled else { return generic }
        params.capture(for: pass, into: &words)
        guard let plan = tracker.update(words, at: now) else { return generic }
        let key = Key(format: format, plan: plan.cacheKey)
        var shouldBuild = false
        let ready = state.withLock { s -> Selection? in
            if let (cachedKey, cached) = s.ready, cachedKey == key { return cached }
            if !s.building && (s.failed != key || now >= s.retryAfter) && ShaderCompilationGate.canCompile {
                s.building = true
                shouldBuild = true
            }
            return nil
        }
        if let ready { return ready }
        if shouldBuild {
            let device = fallback.device
            queue.async { [self] in
                let pipeline: MTLRenderPipelineState?
                do {
                    pipeline = try Self.build(device: device, format: format, pass: pass, plan: plan)
                } catch is ShaderCompilationGate.Deferred {
                    // A drag may have replaced this plan. Let select choose
                    // the newest eligible values on a later frame.
                    state.withLock { $0.building = false }
                    return
                } catch {
                    pipeline = nil
                }
                let complete = plan.words.indices.allSatisfy { !pass.uses($0) || plan.words[$0] != nil }
                state.withLock { s in
                    s.building = false
                    if let pipeline {
                        s.ready = (key, Selection(pipeline: pipeline, readsParameters: !complete))
                        s.failed = nil
                    } else {
                        s.failed = key
                        s.retryAfter = ProcessInfo.processInfo.systemUptime + 2
                    }
                }
            }
        }
        return generic
    }

    static func build(device: MTLDevice, format: MTLPixelFormat, pass: Pass,
                      plan: ShaderParameterBakePlan? = nil,
                      archive: PipelineBinaryArchive? = nil) throws -> MTLRenderPipelineState {
        let descriptor = try makeDescriptor(device: device, format: format, pass: pass, plan: plan)
        if let archive { return try archive.makeRenderPipeline(device: device, descriptor: descriptor) }
        try ShaderCompilationGate.checkAdmission()
        return try device.makeRenderPipelineState(descriptor: descriptor)
    }

    static func makeDescriptor(device: MTLDevice, format: MTLPixelFormat, pass: Pass,
                               plan: ShaderParameterBakePlan?) throws -> MTLRenderPipelineDescriptor {
        try ShaderCompilationGate.checkAdmission()
        guard let library = MetalLibraryCache.bundledDefaultLibrary(device: device),
              let vertex = library.makeFunction(name: "macBlitVertex") else {
            throw NSError(domain: "Threshold.Blit", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "Blit shader unavailable"])
        }
        let constants = MTLFunctionConstantValues()
        if let plan {
            for (slot, word) in plan.words.enumerated() {
                if var bits = word {
                    constants.setConstantValue(&bits, type: .uint, index: constantBase + slot)
                }
            }
        }
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.label = pass.rawValue
        descriptor.vertexFunction = vertex
        try ShaderCompilationGate.checkAdmission()
        descriptor.fragmentFunction = try library.makeFunction(name: pass.rawValue, constantValues: constants)
        descriptor.colorAttachments[0].pixelFormat = format
        return descriptor
    }
}

extension ViewportBlitParams {
    func capture(for pass: BlitParameterSpecializer.Pass, into words: inout [UInt32?]) {
        precondition(words.count == BlitParameterSpecializer.wordCount && MemoryLayout<Self>.stride == 144)
        withUnsafeBytes(of: self) { bytes in
            for slot in words.indices {
                words[slot] = pass.uses(slot)
                    ? bytes.load(fromByteOffset: slot * 4, as: UInt32.self) : nil
            }
        }
    }
}
