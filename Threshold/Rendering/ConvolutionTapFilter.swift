import Foundation
import Metal
import Synchronization

/// Mirrors ConvolutionTapParams in Shaders/Post/MetalFXResolve.h.
struct ConvolutionTapParams: Equatable {
    var blend: Float = 0
    var count: UInt32 = 0
    /// 0 = weighted sum, 1 = brightest weighted tap, 2 = darkest tap,
    /// 3 = folded sum with four anti-aliasing subsamples (see
    /// `ConvolutionTapProgram.foldedSum`), 4 = Difference of Gaussians.
    /// 5-7: `ConvolutionTapProgram.aligned` only (see the shader).
    var combine: UInt32 = 0
    var sampleSpacing: Float = 1
    /// Difference of Gaussians: how much of the narrow blur is blended in
    /// near the outline.
    var smoothing: Float = 0
    var antiAliasing: Float = 0
    // Difference of Gaussians only.
    var threshold: Float = 0
    var softness: Float = 0
    var lineWidth: Float = 0
    var ratio: Float = 0
    /// 0 = ink (darken edges over colour), 1 = blackout (coloured edges over black).
    var style: UInt32 = 0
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
    /// xy = offset from the centre in pixels, z = weight. A folded sum with
    /// anti-aliasing (combine 3) holds two entries per texel:
    /// (x, y, w0, w1) then (w2, w3, 0, 0), one weight per subsample.
    var taps: [SIMD4<Float>]
    /// The same kernel for a pass whose kernel centre is a texel centre of
    /// its source (Vision Pro's physical pixels; the Mac when the source is
    /// the size of the target): the folded taps then each land on a texel
    /// centre, so they are read exactly rather than filtered (combine 5;
    /// the same values, without the sampler's cost), or Smoothing's merged
    /// reads (`AlignedFetch.merged`, combine 7). `taps` nil: the same list as
    /// `taps`. Nil when there is no such form.
    var aligned: (params: ConvolutionTapParams, taps: [SIMD4<Float>]?)?

    /// How a texel-centred pass reads a summed kernel with Smoothing, for
    /// A/B measurement (THRESHOLD_CONVOLUTION_TAP_FETCH): `exact` (default)
    /// reads the folded texels without filtering; `merged` reads Smoothing's
    /// bilinear positions once each when there are fewer of them (combine 7:
    /// a rounding-level difference, as the sums are formed in another order
    /// and partly in the sampler); `filtered` keeps the folded bilinear reads
    /// every pass used before.
    enum AlignedFetch: String {
        case exact, merged, filtered
        static let current = ProcessInfo.processInfo.environment["THRESHOLD_CONVOLUTION_TAP_FETCH"]
            .flatMap(AlignedFetch.init(rawValue:)) ?? .exact
    }

    /// - Parameter upscaleFactor: display pixels per rendered pixel of the
    ///   image the pass reads (1 when nothing upscaled it). Only Difference
    ///   of Gaussians uses it.
    init?(_ effect: ConvolutionEffect, upscaleFactor: Float = 1) {
        guard effect.isActive, effect.usesTapList else { return nil }
        if effect.mode == .differenceOfGaussians {
            taps = Self.differenceOfGaussiansTaps
            let factor = effect.dogFollowsUpscaling && upscaleFactor.isFinite ? max(1, upscaleFactor) : 1
            params = ConvolutionTapParams(blend: effect.strength, count: UInt32(taps.count), combine: 4,
                                          sampleSpacing: effect.dogSize * factor, smoothing: effect.dogSmoothing,
                                          antiAliasing: 0, threshold: effect.dogThreshold,
                                          softness: effect.dogSoftness, lineWidth: effect.dogLineWidth,
                                          ratio: ConvolutionEffect.dogRatio,
                                          style: effect.dogStyle == .blackout ? 1 : 0)
            return
        }
        let fetch = AlignedFetch.current
        let merged = effect.combine == .sum && fetch == .merged ? Self.mergedReads(effect.taps, effect: effect) : nil
        if effect.combine == .sum, let folded = Self.foldedSum(effect.taps, effect: effect) {
            taps = folded.taps
            params = ConvolutionTapParams(blend: effect.strength, count: folded.texels,
                                          combine: folded.subsamples > 1 ? 3 : 0)
            if let merged, merged.count < folded.texels {
                aligned = (ConvolutionTapParams(blend: effect.strength, count: UInt32(merged.count), combine: 7),
                           merged)
            } else if fetch != .filtered, folded.subsamples == 1 {
                // Exact reads only for the plain folded sum (combine 5). With
                // Anti-Aliasing (combine 3 → 6) the per-subsample loop measured
                // slower with exact reads than with the filtered ones
                // (M1 Pro, 3024x1840, 5x5 Outline AA 0.5: resolve 4.59 → 5.10 ms),
                // so that form keeps the filtered reads.
                var exact = params
                exact.combine = 5
                aligned = (exact, nil)
            }
            return
        }
        taps = effect.taps.map { SIMD4(Float($0.x), Float($0.y), $0.weight, 0) }
        let combine: UInt32 = switch effect.combine {
        case .sum: 0
        case .brightest: 1
        case .darkest: 2
        }
        params = ConvolutionTapParams(blend: effect.strength, count: UInt32(taps.count), combine: combine,
                                      sampleSpacing: effect.sampleSpacing, smoothing: effect.smoothing,
                                      antiAliasing: effect.antiAliasing)
        if combine == 0, let merged, merged.count < taps.count * 4 {
            aligned = (ConvolutionTapParams(blend: effect.strength, count: UInt32(merged.count), combine: 7),
                       merged)
        }
    }

    /// A summed kernel with Smoothing and no Anti-Aliasing as the shader
    /// reads it (four bilinear reads per tap, each a quarter of its weight),
    /// with reads at the same position merged: at Smoothing 1 and a whole
    /// Sample Spacing, neighbouring taps share corners, so the 5×5 Outline
    /// reads 24 positions instead of 52 (or the 37 texels foldedSum reads).
    /// Offsets are relative to the kernel centre; the shader reads them
    /// bilinearly (combine 7). Nil without Smoothing or with Anti-Aliasing.
    static func mergedReads(_ kernel: [ConvolutionEffect.Tap], effect: ConvolutionEffect) -> [SIMD4<Float>]? {
        guard !kernel.isEmpty, effect.smoothing > 0, effect.antiAliasing == 0 else { return nil }
        // The offsets convolutionResult (Post/MetalFXResolve.h) samples at,
        // in Float as the shader forms them.
        let a = 0.5 * effect.smoothing
        let smoothing: [SIMD2<Float>] = [SIMD2(-a, -a), SIMD2(a, a), SIMD2(-a, a), SIMD2(a, -a)]
        var weights: [SIMD2<Float>: Double] = [:]
        for tap in kernel {
            let p = SIMD2(Float(tap.x), Float(tap.y)) * effect.sampleSpacing
            for offset in smoothing {
                weights[p + offset, default: 0] += Double(tap.weight) / Double(smoothing.count)
            }
        }
        let largest = weights.values.map { abs($0) }.max() ?? 0
        let kept = weights
            .filter { abs($0.value) > largest * 1e-6 }
            .sorted { ($0.key.y, $0.key.x) < ($1.key.y, $1.key.x) }
        guard !kept.isEmpty else { return nil }
        return kept.map { SIMD4($0.key.x, $0.key.y, Float($0.value), 0) }
    }

    /// The two Gaussians of Difference of Gaussians on a unit grid, out to
    /// 2.5 σ of the wide one: (x, y, narrow weight, wide weight), each set of
    /// weights summing to 1. 49 taps at the 1.6 ratio; the shader scales the
    /// offsets by the sample spacing, so the cost does not grow with Size or
    /// the upscale factor.
    static let differenceOfGaussiansTaps: [SIMD4<Float>] = {
        let narrow = 1.0, wide = Double(ConvolutionEffect.dogRatio)
        let reach = 2.5 * wide
        let radius = Int(reach.rounded(.down))
        var taps: [(x: Int, y: Int, narrow: Double, wide: Double)] = []
        for y in -radius...radius {
            for x in -radius...radius {
                let d2 = Double(x * x + y * y)
                guard d2 <= reach * reach else { continue }
                taps.append((x, y, exp(-d2 / (2 * narrow * narrow)), exp(-d2 / (2 * wide * wide))))
            }
        }
        let narrowTotal = taps.reduce(0) { $0 + $1.narrow }
        let wideTotal = taps.reduce(0) { $0 + $1.wide }
        return taps.map {
            SIMD4(Float($0.x), Float($0.y), Float($0.narrow / narrowTotal), Float($0.wide / wideTotal))
        }
    }()

    /// A summed kernel with Smoothing or Anti-Aliasing, rewritten as whole-
    /// pixel taps that are each read once. Every input the shader would take
    /// (tap × Sample Spacing, the four smoothing reads, the bilinear weights
    /// of each read) is linear up to the per-subsample clip, so it folds into
    /// one weight per texel and subsample; the shader still clips each
    /// subsample before averaging them, so the result is the same image.
    /// The 5×5 Outline at 50%/50% reads 37 texels instead of 208.
    ///
    /// Exact where the kernel's centre is a texel centre (Vision Pro's
    /// physical pixels, the Mac at native size and after a scaler). Under the
    /// Mac's Basic upscale the folded taps are read bilinearly as well, a
    /// slight extra softening. Nil when folding would not read fewer texels.
    static func foldedSum(_ kernel: [ConvolutionEffect.Tap], effect: ConvolutionEffect)
        -> (taps: [SIMD4<Float>], texels: UInt32, subsamples: Int)? {
        guard !kernel.isEmpty, effect.smoothing > 0 || effect.antiAliasing > 0 else { return nil }
        // The offsets convolutionResult (Post/MetalFXResolve.h) samples at.
        let h = 0.25 * Double(effect.antiAliasing)
        let subsamples: [SIMD2<Double>] = effect.antiAliasing > 0
            ? (0..<4).map { j in SIMD2((j & 1) != 0 ? h : -h, (j & 2) != 0 ? h : -h) }
            : [.zero]
        let a = 0.5 * Double(effect.smoothing)
        let smoothing: [SIMD2<Double>] = effect.smoothing > 0
            ? [SIMD2(-a, -a), SIMD2(a, a), SIMD2(-a, a), SIMD2(a, -a)]
            : [.zero]
        let spacing = Double(effect.sampleSpacing)

        struct Texel: Hashable { var x: Int; var y: Int }
        var weights: [Texel: [Double]] = [:]
        for (j, subsample) in subsamples.enumerated() {
            for tap in kernel {
                let share = Double(tap.weight) / Double(smoothing.count)
                for offset in smoothing {
                    let p = subsample + SIMD2(Double(tap.x), Double(tap.y)) * spacing + offset
                    let bx = p.x.rounded(.down), by = p.y.rounded(.down)
                    let fx = p.x - bx, fy = p.y - by
                    let corners = [(0, 0, (1 - fx) * (1 - fy)), (1, 0, fx * (1 - fy)),
                                   (0, 1, (1 - fx) * fy), (1, 1, fx * fy)]
                    for (dx, dy, bilinear) in corners where bilinear != 0 {
                        let texel = Texel(x: Int(bx) + dx, y: Int(by) + dy)
                        weights[texel, default: Array(repeating: 0, count: subsamples.count)][j] += share * bilinear
                    }
                }
            }
        }
        let largest = weights.values.flatMap { $0 }.map { abs($0) }.max() ?? 0
        let kept = weights
            .filter { $0.value.contains { abs($0) > largest * 1e-6 } }
            .sorted { ($0.key.y, $0.key.x) < ($1.key.y, $1.key.x) }
        let fetches = kernel.count * smoothing.count * subsamples.count
        guard !kept.isEmpty, kept.count < fetches else { return nil }

        var taps: [SIMD4<Float>] = []
        taps.reserveCapacity(kept.count * (subsamples.count > 1 ? 2 : 1))
        for (texel, w) in kept {
            let x = Float(texel.x), y = Float(texel.y)
            if subsamples.count > 1 {
                taps.append(SIMD4(x, y, Float(w[0]), Float(w[1])))
                taps.append(SIMD4(Float(w[2]), Float(w[3]), 0, 0))
            } else {
                taps.append(SIMD4(x, y, Float(w[0]), 0))
            }
        }
        return (taps, UInt32(kept.count), subsamples.count)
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
            if !state.building.contains(format), now >= state.retryAfter[format, default: 0] {
                state.building.insert(format)
                shouldBuild = true
            }
            return nil
        }
        if shouldBuild {
            Task.detached(priority: .utility) { [self] in
                let pipeline = try? Self.build(device: device, format: format, fragment: fragment,
                                               archive: await archive?.value)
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
        /// `ConvolutionTapProgram.aligned`, for `bind(_:to:aligned:)`.
        var aligned: (params: ConvolutionTapParams, taps: MTLBuffer)?
    }

    private let pipelines: PostPassPipeline
    private var lastEffect: ConvolutionEffect?
    private var lastUpscaleFactor: Float = 1
    private var lastProgram: ConvolutionTapProgram?
    private var lastBuffer: MTLBuffer?
    private var lastAligned: (params: ConvolutionTapParams, taps: MTLBuffer)?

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
    /// `upscaleFactor`: display pixels per rendered pixel of the source
    /// (see `ConvolutionTapProgram.init`).
    func prepare(_ effect: ConvolutionEffect, device: MTLDevice,
                 format: MTLPixelFormat,
                 archive: Task<PipelineBinaryArchive?, Never>? = nil,
                 upscaleFactor: Float = 1) -> Prepared? {
        if lastEffect != effect || lastUpscaleFactor != upscaleFactor {
            lastEffect = effect
            lastUpscaleFactor = upscaleFactor
            lastProgram = ConvolutionTapProgram(effect, upscaleFactor: upscaleFactor)
            lastBuffer = nil
            lastAligned = nil
            func makeBuffer(_ taps: [SIMD4<Float>]) -> MTLBuffer? {
                // Never empty: the shader's argument must be bound.
                let contents = taps.isEmpty ? [SIMD4<Float>.zero] : taps
                let buffer = contents.withUnsafeBytes {
                    device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared)
                }
                buffer?.label = "Convolution Taps"
                return buffer
            }
            if let program = lastProgram {
                lastBuffer = makeBuffer(program.taps)
                // A list of its own that fails to allocate leaves the pass on
                // the general form, never these parameters with other taps.
                if let aligned = program.aligned {
                    let buffer = if let own = aligned.taps { makeBuffer(own) } else { lastBuffer }
                    if let buffer { lastAligned = (aligned.params, buffer) }
                }
            }
        }
        guard let program = lastProgram, let buffer = lastBuffer,
              let pipeline = pipeline(device: device, format: format, archive: archive) else { return nil }
        return Prepared(params: program.params, taps: buffer, pipeline: pipeline, aligned: lastAligned)
    }

    /// Binds what both tap fragments read; the caller binds the source texture
    /// (and, for the stereo fragment, the region and eye) and draws.
    /// `aligned`: each pixel the pass draws is centred on a texel of its
    /// source (always for the stereo fragment; for the mono one, when the
    /// source is the size of the target), which lets the kernel read whole
    /// texels exactly (`ConvolutionTapProgram.aligned`).
    static func bind(_ prepared: Prepared, to encoder: MTLRenderCommandEncoder, aligned: Bool = false) {
        var chosen = (params: prepared.params, taps: prepared.taps)
        if aligned, let alignedForm = prepared.aligned { chosen = alignedForm }
        var params = chosen.params
        encoder.setRenderPipelineState(prepared.pipeline)
        encoder.setFragmentBytes(&params, length: MemoryLayout<ConvolutionTapParams>.stride, index: 0)
        encoder.setFragmentBuffer(chosen.taps, offset: 0, index: 3)
    }
}
