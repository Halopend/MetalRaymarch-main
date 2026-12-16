import Foundation
import Metal
import Synchronization

/// Mirrors ConvolutionTapParams in Shaders/Post/MetalFXResolve.h.
struct ConvolutionTapParams: Equatable {
    var blend: Float = 0
    var count: UInt32 = 0
    /// 0 = weighted sum, 1 = brightest weighted tap, 2 = darkest tap.
    var combine: UInt32 = 0
    var sampleSpacing: Float = 1
    var smoothing: Float = 0
    var antiAliasing: Float = 0
}

/// Mirrors EdgeAntialiasParams in Shaders/Post/MetalFXResolve.h.
struct EdgeAntialiasParams: Equatable {
    /// 0...1: how much of the computed shift is applied.
    var strength: Float = 1
    var relativeThreshold: Float = 0.125
    var absoluteThreshold: Float = 0.03
    /// 0...1: how strongly single-pixel specks are softened.
    var subpixel: Float = 0.75
}

/// A kernel as the list of taps that contribute to it, for kernels the fixed
/// blit parameters cannot hold (see ConvolutionEffect.usesTapList).
struct ConvolutionTapProgram {
    var params: ConvolutionTapParams
    /// xy = offset from the centre in pixels, z = weight.
    var taps: [SIMD4<Float>]

    init?(_ effect: ConvolutionEffect) {
        guard effect.isActive, effect.usesTapList else { return nil }
        taps = effect.taps.map { SIMD4(Float($0.x), Float($0.y), $0.weight, 0) }
        let combine: UInt32 = switch effect.combine {
        case .sum: 0
        case .brightest: 1
        case .darkest: 2
        }
        params = ConvolutionTapParams(blend: effect.strength, count: UInt32(taps.count), combine: combine,
                                      sampleSpacing: effect.sampleSpacing, smoothing: effect.smoothing,
                                      antiAliasing: effect.antiAliasing)
    }
}

/// One full-screen post pass (macBlitVertex plus a named fragment), compiled
/// on a utility queue the first time a colour format asks for it. Until then
/// `pipeline` returns nil and the caller draws the frame without the pass.
final class PostPassPipeline: Sendable {
    private struct Builds {
        var ready: [MTLPixelFormat: MTLRenderPipelineState] = [:]
        var building: Set<MTLPixelFormat> = []
        var retryAfter: [MTLPixelFormat: TimeInterval] = [:]
    }

    let fragment: String
    private let builds = Mutex(Builds())

    init(fragment: String) { self.fragment = fragment }

    static func build(device: MTLDevice, format: MTLPixelFormat, fragment name: String,
                      archive: PipelineBinaryArchive? = nil) throws -> MTLRenderPipelineState {
        try ShaderCompilationGate.checkAdmission()
        guard let library = MetalLibraryCache.bundledDefaultLibrary(device: device),
              let vertex = library.makeFunction(name: "macBlitVertex"),
              let fragment = library.makeFunction(name: name) else {
            throw NSError(domain: "Threshold.Blit", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "Post shader \(name) unavailable"])
        }
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.label = name
        descriptor.vertexFunction = vertex
        descriptor.fragmentFunction = fragment
        descriptor.colorAttachments[0].pixelFormat = format
        if let archive { return try archive.makeRenderPipeline(device: device, descriptor: descriptor) }
        try ShaderCompilationGate.checkAdmission()
        return try device.makeRenderPipelineState(descriptor: descriptor)
    }

    /// The pipeline for `format`, or nil while it compiles in the background.
    /// With `archive`, the compile reads from and is recorded in it.
    func pipeline(device: MTLDevice, format: MTLPixelFormat,
                  archive: Task<PipelineBinaryArchive?, Never>? = nil) -> MTLRenderPipelineState? {
        let now = ProcessInfo.processInfo.systemUptime
        var shouldBuild = false
        let ready = builds.withLock { state -> MTLRenderPipelineState? in
            if let pipeline = state.ready[format] { return pipeline }
            if !state.building.contains(format), now >= state.retryAfter[format, default: 0],
               ShaderCompilationGate.canCompile {
                state.building.insert(format)
                shouldBuild = true
            }
            return nil
        }
        if shouldBuild {
            Task.detached(priority: .utility) { [self] in
                let pipeline: MTLRenderPipelineState?
                do {
                    pipeline = try Self.build(device: device, format: format, fragment: fragment,
                                              archive: await archive?.value)
                } catch is ShaderCompilationGate.Deferred {
                    builds.withLock { state in _ = state.building.remove(format) }
                    return
                } catch {
                    pipeline = nil
                }
                builds.withLock { state in
                    state.building.remove(format)
                    if let pipeline {
                        state.ready[format] = pipeline
                    } else {
                        state.retryAfter[format] = ProcessInfo.processInfo.systemUptime + 2
                    }
                }
            }
        }
        return ready
    }
}

/// Owns the tap-list pipeline and the tap buffer of the current kernel. Used
/// from one render thread; the frame is drawn without the filter until its
/// pipeline is ready.
final class ConvolutionTapFilter: @unchecked Sendable {
    enum Layout: String {
        case mono = "macTapConvolutionFragment"
        case stereo = "stereoTapConvolutionFragment"
    }

    struct Prepared {
        let params: ConvolutionTapParams
        let taps: MTLBuffer
        let pipeline: MTLRenderPipelineState
    }

    private let pipelines: PostPassPipeline
    private var lastEffect: ConvolutionEffect?
    private var lastProgram: ConvolutionTapProgram?
    private var lastBuffer: MTLBuffer?

    init(_ layout: Layout) { pipelines = PostPassPipeline(fragment: layout.rawValue) }

    static func buildPipeline(device: MTLDevice, format: MTLPixelFormat, layout: Layout,
                              archive: PipelineBinaryArchive? = nil) throws -> MTLRenderPipelineState {
        try PostPassPipeline.build(device: device, format: format, fragment: layout.rawValue, archive: archive)
    }

    func pipeline(device: MTLDevice, format: MTLPixelFormat,
                  archive: Task<PipelineBinaryArchive?, Never>? = nil) -> MTLRenderPipelineState? {
        pipelines.pipeline(device: device, format: format, archive: archive)
    }

    /// Nil when the effect does not use the tap list, or until its pipeline
    /// is ready. The tap buffer is rebuilt only when the effect changes;
    /// frames already encoded keep the buffer they were given.
    func prepare(_ effect: ConvolutionEffect, device: MTLDevice,
                 format: MTLPixelFormat,
                 archive: Task<PipelineBinaryArchive?, Never>? = nil) -> Prepared? {
        if lastEffect != effect {
            lastEffect = effect
            lastProgram = ConvolutionTapProgram(effect)
            lastBuffer = nil
            if let taps = lastProgram?.taps {
                // Never empty: the shader's argument must be bound.
                let contents = taps.isEmpty ? [SIMD4<Float>.zero] : taps
                lastBuffer = contents.withUnsafeBytes {
                    device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared)
                }
                lastBuffer?.label = "Convolution Taps"
            }
        }
        guard let program = lastProgram, let buffer = lastBuffer,
              let pipeline = pipeline(device: device, format: format, archive: archive) else { return nil }
        return Prepared(params: program.params, taps: buffer, pipeline: pipeline)
    }

    /// Binds what both tap fragments read; the caller binds the source texture
    /// (and, for the stereo fragment, the region and eye) and draws.
    static func bind(_ prepared: Prepared, to encoder: MTLRenderCommandEncoder) {
        var params = prepared.params
        encoder.setRenderPipelineState(prepared.pipeline)
        encoder.setFragmentBytes(&params, length: MemoryLayout<ConvolutionTapParams>.stride, index: 0)
        encoder.setFragmentBuffer(prepared.taps, offset: 0, index: 3)
    }
}
