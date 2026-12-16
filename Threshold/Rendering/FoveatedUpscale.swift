//
//  FoveatedUpscale.swift
//  Threshold
//
//  Geometry and policy of the visionOS foveated spatial upscale: everything
//  that can be decided without a GPU, so the Mac tests run the same code the
//  headset does.
//
//  The scene is raymarched into a low-resolution target with NO rasterization
//  rate map attached, each low-res pixel standing for a point of the system
//  map's PHYSICAL space, then reconstructed and landed in the drawable at the
//  same physical pixels a direct render would have written.
//
//  The rule this file exists to enforce: the rendered region is NOT the
//  drawable texture. Per frame and per eye it is the top-left
//  `physicalSize(layer:)` (P) of the slice, which shrinks with Render Quality
//  while the texture (T) keeps its maximum size. Every size here derives from
//  P; T only caps the reconstruction target.
//
//  An entry holds an output of size O and capacity for round(maxScale · O)
//  input pixels plus padding. Auto Quality varies the input region I within
//  that capacity. The exact per-axis factor for the frame is k = O / I.
//

import Foundation
import Metal
import simd

enum FoveatedUpscale {
    // MARK: - Constants

    /// Texels of low-res target beyond the content size. The spatial scaler
    /// reads 2 texels past its input content; the rest is slack so the
    /// replicated margin never touches the texture edge.
    static let pad = 4
    /// Low-res texels shaded beyond an eye's content, with edge-replicated
    /// rays: what the scaler's kernel reads past the content region.
    static let scissorMargin = 2
    /// Output sizes are multiples of this, so a governor step of a few
    /// percent usually stays inside the current entry.
    static let bucketRounding = 128
    /// A new entry is sized 12% above the physical size that asked for it,
    /// leaving room for quality to recover before the next rebuild. A
    /// percentage, so sizes are computed in integers: 800 · 1.12 in floating
    /// point is just above 896 and would round up a whole bucket.
    static let bucketHeadroomPercent = 112
    /// The wanted output size is kept while it is at most this many pixels
    /// above a freshly computed one (and still covers the physical size).
    static let bucketHysteresis = 256
    /// With Render Quality pinned (Auto Quality off) there is no ramp to leave
    /// room for, and the scalers fill the whole output every frame whatever
    /// part of it is landed. The output is then the physical size plus this
    /// margin, rounded up to this step: room for foveation to move the
    /// physical size a little without a rebuild, and nothing more.
    static let pinnedMargin = 16
    static let pinnedRounding = 64
    static let pinnedHysteresis = 64
    /// Frames the wanted output size must hold before an entry is built for
    /// it; a quality ramp crosses several sizes and only the last is worth
    /// building.
    static let debounceFrames = 6
    /// Bytes allowed for the entries kept between frames: the steady-state
    /// pool, and the most a single entry may take. It does not bound the
    /// peak. While an entry is being built the one serving frames stays (no
    /// frame may fall back to direct), and each was fitted to this figure on
    /// its own, so from the start of a build until the first plan after it is
    /// published up to twice this much is allocated, a little longer while
    /// command buffers in flight still hold the old entry. Fitting the new
    /// entry into what the serving one leaves was rejected: its size would
    /// change again once the old entry goes, costing a second build.
    static let memoryBudgetBytes = 160 * 1024 * 1024
    static let maximumPooledEntries = 2
    /// Scales at or above this are "off": the saving would not pay for the
    /// extra passes.
    static let engageBelowScale: Float = 0.985
    /// Smallest scale the planner uses whatever it is handed.
    static let minimumScale: Float = QualityConfig.visionAutoUpscaleRange.lowerBound
    /// The shader parameters hold one element per eye.
    static let maximumViewCount = 2
    /// Clip-space depth the direction basis is built at. Directions do not
    /// depend on it; it only has to lie inside the clip volume.
    static let basisClipDepth = 0.5

    // MARK: - Inputs

    struct Size: Hashable, Sendable {
        var width: Int
        var height: Int

        init(width: Int, height: Int) {
            self.width = width
            self.height = height
        }

        init(_ size: MTLSize) {
            self.init(width: size.width, height: size.height)
        }

        var isPositive: Bool { width > 0 && height > 0 }
        var pixels: Int { width * height }

        func fits(in other: Size) -> Bool { width <= other.width && height <= other.height }
        func covers(_ other: Size) -> Bool { other.fits(in: self) }
    }

    struct Eye {
        /// P: the region of the drawable slice the system map renders into.
        var physicalSize: Size
        /// The view's screen-space viewport (logical pixels of the rate map).
        var viewport: MTLViewport
        /// Where the eye lands in the drawable. The private low-res arrays are
        /// indexed by eye instead.
        var textureIndex: Int
        var sliceIndex: Int
        var rateMap: MTLRasterizationRateMap?
        var layer: Int

        init(physicalSize: Size, viewport: MTLViewport, textureIndex: Int = 0, sliceIndex: Int,
             rateMap: MTLRasterizationRateMap?, layer: Int) {
            self.physicalSize = physicalSize
            self.viewport = viewport
            self.textureIndex = textureIndex
            self.sliceIndex = sliceIndex
            self.rateMap = rateMap
            self.layer = layer
        }

        /// Reads P from the map, the only place it may come from.
        init(viewport: MTLViewport, textureIndex: Int = 0, sliceIndex: Int,
             rateMap: MTLRasterizationRateMap, layer: Int) {
            let valid = layer >= 0 && layer < rateMap.layerCount
            self.init(physicalSize: valid ? Size(rateMap.physicalSize(layer: layer)) : Size(width: 0, height: 0),
                      viewport: viewport, textureIndex: textureIndex, sliceIndex: sliceIndex,
                      rateMap: rateMap, layer: layer)
        }
    }

    struct Inputs {
        /// T: the drawable colour texture's size.
        var textureSize: Size
        var eyes: [Eye]
        /// The user's scale after the environment override.
        var scale: Float
        /// The drawable is one array texture with a slice per view.
        var layered: Bool
        var colorFormat: MTLPixelFormat
        var depthFormat: MTLPixelFormat
        /// Stable compositor resolution allows tighter output sizing.
        var qualityPinned = false
        /// Reserve capacity once at the automatic ceiling. All automatic
        /// steps then reuse the same textures and MetalFX objects.
        var automaticScale = false

        var viewCount: Int { eyes.count }

        /// Pmax: the per-axis largest physical size over the eyes.
        var maximumPhysicalSize: Size {
            Size(width: eyes.map(\.physicalSize.width).max() ?? 0,
                 height: eyes.map(\.physicalSize.height).max() ?? 0)
        }
    }

    /// The map and layer that describe eye `eye`. The compositor hands out
    /// either one map with a layer per view or one single-layer map per view.
    /// Nil when there is none, or the layer does not exist: an out-of-range
    /// layer is not diagnosed by Metal and decodes to garbage.
    static func rateMapSelection(rateMaps: [MTLRasterizationRateMap], viewCount: Int,
                                 eye: Int) -> (map: MTLRasterizationRateMap, layer: Int)? {
        guard eye >= 0, eye < viewCount, !rateMaps.isEmpty else { return nil }
        let perEye = rateMaps.count == viewCount
        let map = perEye ? rateMaps[eye] : rateMaps[0]
        let layer = perEye ? 0 : eye
        guard layer < map.layerCount else { return nil }
        return (map, layer)
    }

    // MARK: - Eligibility

    enum Ineligibility: Equatable, Sendable {
        /// The setting is off (or not a usable number).
        case scaleOff
        case notLayered
        case unsupportedViewCount
        case invalidFormat
        case invalidTextureSize
        case invalidPhysicalSize
        case invalidViewport
        case missingRateMap
        case invalidRateMapLayer
    }

    /// Nil when the frame may take the upscale path. Never traps, whatever
    /// the inputs hold.
    static func ineligibility(_ inputs: Inputs) -> Ineligibility? {
        guard inputs.scale.isFinite, inputs.scale > 0, inputs.scale < engageBelowScale else { return .scaleOff }
        guard inputs.layered else { return .notLayered }
        guard (1...maximumViewCount).contains(inputs.viewCount) else { return .unsupportedViewCount }
        guard inputs.colorFormat != .invalid, inputs.depthFormat != .invalid else { return .invalidFormat }
        guard inputs.textureSize.isPositive else { return .invalidTextureSize }
        for eye in inputs.eyes {
            guard eye.physicalSize.isPositive, eye.physicalSize.fits(in: inputs.textureSize) else {
                return .invalidPhysicalSize
            }
            let viewport = eye.viewport
            guard viewport.originX.isFinite, viewport.originY.isFinite,
                  viewport.width.isFinite, viewport.height.isFinite,
                  viewport.width > 0, viewport.height > 0 else { return .invalidViewport }
            guard let map = eye.rateMap else { return .missingRateMap }
            guard eye.layer >= 0, eye.layer < map.layerCount else { return .invalidRateMapLayer }
        }
        return nil
    }

    // MARK: - Colour encoding

    /// How the low-resolution pass stores colour, so that the spatial scaler
    /// reads perceptually spaced values whatever the drawable's format. The
    /// scene fragment encodes, the landing fragment decodes; see
    /// `foveatedUpscaleEncodeColor` in ShaderTypes.h for why.
    enum ColorEncoding: UInt32, Sendable {
        /// As shaded: the format's own storage is perceptual (sRGB), or is
        /// what the scaler has always been given (plain 8-bit).
        case none = 0
        /// sign(c) · √|c|: for formats that hold linear light.
        case squareRoot = 1
    }

    /// The encoding for a drawable colour format. One rule for the scene
    /// pass, the scalers and the landing: all three ask here.
    ///
    /// Float and linear extended-range formats hold linear light (EDR on the
    /// headset) and get the square root. Measured on rgba16Float against the
    /// direct render, in display (sRGB-encoded) terms: Spatial is 0.51 to
    /// 0.65 dB closer than bilinear this way, the same gain as on
    /// bgra8Unorm_srgb; fed linear values the scaler's perceptual mode gains
    /// nothing (-0.02 to -0.08 dB).
    static func colorEncoding(for format: MTLPixelFormat) -> ColorEncoding {
        switch format {
        case .rgba16Float, .rgba32Float, .rg11b10Float, .bgra10_xr, .bgr10_xr:
            return .squareRoot
        default:
            return .none
        }
    }

    /// `foveatedUpscaleEncodeColor` on the CPU.
    static func encoded(_ value: Float, _ encoding: ColorEncoding) -> Float {
        switch encoding {
        case .none: return value
        case .squareRoot: return value < 0 ? -(-value).squareRoot() : value.squareRoot()
        }
    }

    /// `foveatedUpscaleDecodeColor` on the CPU.
    static func decoded(_ stored: Float, _ encoding: ColorEncoding) -> Float {
        switch encoding {
        case .none: return stored
        case .squareRoot: return stored * abs(stored)
        }
    }

    /// A clear colour as the low-resolution pass must clear to, so that
    /// texels no fragment writes decode to the colour a direct pass clears to.
    static func encoded(_ color: MTLClearColor, _ encoding: ColorEncoding) -> MTLClearColor {
        func component(_ value: Double) -> Double {
            switch encoding {
            case .none: return value
            case .squareRoot: return value < 0 ? -(-value).squareRoot() : value.squareRoot()
            }
        }
        return MTLClearColor(red: component(color.red), green: component(color.green), blue: component(color.blue),
                             alpha: color.alpha)
    }

    // MARK: - Entries

    struct EntryKey: Hashable, Sendable {
        /// O.
        var outputSize: Size
        /// Maximum input content size. A frame may use a smaller region.
        var contentSize: Size
        var colorFormat: MTLPixelFormat
        var depthFormat: MTLPixelFormat
        var viewCount: Int

        var pad: Int { FoveatedUpscale.pad }

        /// Size of the low-res colour and depth textures.
        var lowResolutionSize: Size {
            Size(width: contentSize.width + pad, height: contentSize.height + pad)
        }

        /// The exact per-axis factor from low-res content to output.
        var factor: SIMD2<Double> {
            SIMD2(Double(outputSize.width) / Double(contentSize.width),
                  Double(outputSize.height) / Double(contentSize.height))
        }

        /// A spatial scaler is only built as a true upscale of the whole
        /// low-res texture; otherwise the entry is bilinear-only.
        var isTrueUpscale: Bool {
            outputSize.width > lowResolutionSize.width && outputSize.height > lowResolutionSize.height
        }

        /// Texture bytes of the entry: low-res colour and depth plus the
        /// reconstruction output, for every view.
        var estimatedBytes: Int {
            let low = lowResolutionSize.pixels
                * (FoveatedUpscale.bytesPerPixel(colorFormat) + FoveatedUpscale.bytesPerPixel(depthFormat))
            let output = outputSize.pixels * FoveatedUpscale.bytesPerPixel(colorFormat)
            return viewCount * (low + output)
        }
    }

    /// What the planner needs to know about an entry that can be used now.
    struct ReadyEntry: Hashable, Sendable {
        var key: EntryKey
        /// False when the entry was built without spatial scalers.
        var hasScalers: Bool
    }

    /// Unknown formats count as the widest the drawable can be, so the budget
    /// errs towards smaller entries.
    static func bytesPerPixel(_ format: MTLPixelFormat) -> Int {
        switch format {
        case .depth16Unorm:
            return 2
        case .bgra8Unorm, .bgra8Unorm_srgb, .rgba8Unorm, .rgba8Unorm_srgb, .bgr10a2Unorm, .rgb10a2Unorm,
             .depth32Float:
            return 4
        default:
            return 8
        }
    }

    static func contentSize(outputSize: Size, scale: Float) -> Size {
        let scale = Double(effectiveScale(scale))
        return Size(width: max(1, Int((scale * Double(outputSize.width)).rounded())),
                    height: max(1, Int((scale * Double(outputSize.height)).rounded())))
    }

    static func entryKey(outputSize: Size, scale: Float, colorFormat: MTLPixelFormat,
                         depthFormat: MTLPixelFormat, viewCount: Int) -> EntryKey {
        EntryKey(outputSize: outputSize, contentSize: contentSize(outputSize: outputSize, scale: scale),
                 colorFormat: colorFormat, depthFormat: depthFormat, viewCount: viewCount)
    }

    /// The scale the planner really uses: non-finite values would trap in the
    /// integer rounding, and below `minimumScale` the low-res image is too
    /// small to reconstruct from.
    static func effectiveScale(_ scale: Float) -> Float {
        guard scale.isFinite else { return 1 }
        return min(1, max(minimumScale, scale))
    }

    // MARK: - Bucket policy

    /// `physical` plus headroom, rounded up to the bucket size; with quality
    /// pinned, plus the pinned margin and rounded up to the pinned step.
    static func uncappedBucket(_ physical: Int, pinned: Bool = false) -> Int {
        if pinned {
            return (max(0, physical) + pinnedMargin + pinnedRounding - 1) / pinnedRounding * pinnedRounding
        }
        let divisor = 100 * bucketRounding
        return (max(0, physical) * bucketHeadroomPercent + divisor - 1) / divisor * bucketRounding
    }

    /// The output size a fresh entry would get for `maximumPhysicalSize`.
    static func wantedOutputSize(maximumPhysicalSize: Size, textureSize: Size, pinned: Bool = false) -> Size {
        Size(width: min(textureSize.width, uncappedBucket(maximumPhysicalSize.width, pinned: pinned)),
             height: min(textureSize.height, uncappedBucket(maximumPhysicalSize.height, pinned: pinned)))
    }

    /// True while `current` still serves `maximumPhysicalSize`: it covers it
    /// and is not more than the hysteresis band above a fresh bucket.
    static func keepsWantedOutputSize(_ current: Size, maximumPhysicalSize: Size, textureSize: Size,
                                      pinned: Bool = false) -> Bool {
        let band = pinned ? pinnedHysteresis : bucketHysteresis
        func keeps(_ output: Int, _ physical: Int, _ texture: Int) -> Bool {
            physical <= output && output <= texture && output <= uncappedBucket(physical, pinned: pinned) + band
        }
        return keeps(current.width, maximumPhysicalSize.width, textureSize.width)
            && keeps(current.height, maximumPhysicalSize.height, textureSize.height)
    }

    /// `wanted` reduced, keeping its aspect, until an entry of that size fits
    /// the budget on its own (see `memoryBudgetBytes` for what that leaves
    /// unbounded during a build). The result may no longer cover the physical
    /// size; the frame then runs bilinear with a larger factor.
    static func fittedOutputSize(_ wanted: Size, scale: Float, colorFormat: MTLPixelFormat,
                                 depthFormat: MTLPixelFormat, viewCount: Int,
                                 budgetBytes: Int = memoryBudgetBytes) -> Size {
        func bytes(_ size: Size) -> Int {
            entryKey(outputSize: size, scale: scale, colorFormat: colorFormat, depthFormat: depthFormat,
                     viewCount: viewCount).estimatedBytes
        }
        guard wanted.isPositive else { return wanted }
        let floorSize = Size(width: min(wanted.width, bucketRounding), height: min(wanted.height, bucketRounding))
        var size = wanted
        while bytes(size) > budgetBytes, size != floorSize {
            let shrink = (Double(max(budgetBytes, 1)) / Double(bytes(size))).squareRoot()
            func reduced(_ value: Int, floor: Int) -> Int {
                let target = Int((Double(value) * shrink / Double(bucketRounding)).rounded(.down)) * bucketRounding
                // Always at least one step down, so the loop ends.
                return max(floor, min(target, value - bucketRounding))
            }
            size = Size(width: reduced(size.width, floor: floorSize.width),
                        height: reduced(size.height, floor: floorSize.height))
        }
        return size
    }

    // MARK: - Frame plan

    enum Path: String, Sendable {
        /// Low-res march, spatial scaler, landing.
        case spatial = "Spatial"
        /// Low-res march, bilinear landing.
        case basic = "Basic"
        /// Today's frame: the scene pass renders into the drawable.
        case direct = "Direct"
    }

    /// Carried from frame to frame by whoever plans them.
    struct PlannerState: Sendable {
        /// Output size wanted before the budget is applied.
        var wantedOutputSize: Size?
        /// Frames since `wantedOutputSize` last changed.
        var stableFrames = 0
        var lastPath: Path?
        var lastKey: EntryKey?

        init() {}
    }

    struct EyePlan: Equatable {
        /// P of this eye.
        var physicalSize: Size
        /// Low-res texels that stand for this eye's physical region: ⌈P / k⌉.
        var contentSize: Size
        /// Low-res texels shaded: the content plus the replicated margin,
        /// held inside the low-res texture.
        var shadedSize: Size

        /// The low-res pass scissor; like the regions below it starts at the
        /// texture's origin, where the system map puts the physical region.
        var scissor: MTLScissorRect {
            MTLScissorRect(x: 0, y: 0, width: shadedSize.width, height: shadedSize.height)
        }

        /// Physical pixels the landing writes: (0, 0, P).
        var landingRegion: MTLScissorRect {
            MTLScissorRect(x: 0, y: 0, width: physicalSize.width, height: physicalSize.height)
        }
    }

    struct FramePlan {
        var path: Path
        /// Why the frame is direct although the setting is on, if it is.
        var ineligibility: Ineligibility?
        /// The entry the frame renders through; nil on the direct path.
        var entry: EntryKey?
        /// Physical pixels per low-res texel, as a ratio per axis: the entry's
        /// own k, or larger when the entry's output cannot cover the physical
        /// size. Kept as integers so content sizes are exact.
        var factorNumerator: Size
        var factorDenominator: Size
        var eyes: [EyePlan]
        /// The frame's cost is not what this quality will cost once builds
        /// settle: the path or entry just changed, or it is a bilinear or
        /// direct frame standing in for an entry that is not ready.
        var transient: Bool
        /// The path differs from the previous frame's: the governor's cost
        /// model describes the other path.
        var pathChanged: Bool
        /// The entry this frame's sizes ask for.
        var wantedEntry: EntryKey?
        /// Entry to build now (replacing any queued build), if any.
        var buildRequest: EntryKey?
        /// Ready entries the pool should drop.
        var evictions: [EntryKey]

        var factor: SIMD2<Double> {
            SIMD2(Double(factorNumerator.width) / Double(max(1, factorDenominator.width)),
                  Double(factorNumerator.height) / Double(max(1, factorDenominator.height)))
        }

        /// The low-res pass viewport, the same for every eye: the whole texture.
        var lowResolutionViewport: MTLViewport {
            let size = entry?.lowResolutionSize ?? Size(width: 0, height: 0)
            return MTLViewport(originX: 0, originY: 0, width: Double(size.width), height: Double(size.height),
                               znear: 0, zfar: 1)
        }
    }

    /// Which ready entry serves a frame whose largest physical size is
    /// `maximumPhysicalSize`, and how.
    ///
    /// a) the smallest entry that covers it, has scalers and was built for
    ///    this scale: spatial at the entry's own factor;
    /// b) otherwise any entry (one that covers it if there is one, else the
    ///    largest): bilinear, with the factor raised until the entry's content
    ///    covers the physical size, which a low-res target can do for any P;
    /// c) no entry: direct.
    static func select(ready: [ReadyEntry], maximumPhysicalSize: Size,
                       scale: Float) -> (path: Path, entry: EntryKey?, numerator: Size, denominator: Size) {
        func ordered(_ a: EntryKey, _ b: EntryKey) -> Bool {
            (a.outputSize.pixels, a.outputSize.width, a.contentSize.pixels)
                < (b.outputSize.pixels, b.outputSize.width, b.contentSize.pixels)
        }
        let covering = ready.filter { $0.key.outputSize.covers(maximumPhysicalSize) }
        let spatial = covering
            .filter { entry in
                entry.hasScalers && entry.key.isTrueUpscale
                    && entry.key.contentSize == contentSize(outputSize: entry.key.outputSize, scale: scale)
            }
            .map(\.key).min(by: ordered)
        if let spatial {
            return (.spatial, spatial, spatial.outputSize, spatial.contentSize)
        }
        guard let basic = covering.map(\.key).min(by: ordered) ?? ready.map(\.key).max(by: ordered) else {
            return (.direct, nil, Size(width: 1, height: 1), Size(width: 1, height: 1))
        }
        let numerator = Size(width: max(basic.outputSize.width, maximumPhysicalSize.width),
                             height: max(basic.outputSize.height, maximumPhysicalSize.height))
        return (.basic, basic, numerator, basic.contentSize)
    }

    /// ⌈physical / k⌉ with k = numerator / denominator, in integers: in
    /// floating point P == O gives I + 1 as often as I.
    static func contentExtent(physical: Int, numerator: Int, denominator: Int) -> Int {
        guard physical > 0, numerator > 0, denominator > 0 else { return 0 }
        return (physical * denominator + numerator - 1) / numerator
    }

    /// Plans one frame: the path, the entry and factor, each eye's rectangles,
    /// and what the pool should build or drop.
    ///
    /// - Parameters:
    ///   - ready: entries usable this frame, oldest first.
    ///   - building: the entry being built, if any.
    static func planFrame(inputs: Inputs, ready: [ReadyEntry], building: EntryKey?,
                          state: inout PlannerState, budgetBytes: Int = memoryBudgetBytes) -> FramePlan {
        let previousPath = state.lastPath
        let previousKey = state.lastKey

        if let reason = ineligibility(inputs) {
            // Turned off: nothing is kept. Any other reason can clear on the
            // next frame, so the pool stays.
            let off = reason == .scaleOff
            if off { state.wantedOutputSize = nil; state.stableFrames = 0 }
            state.lastPath = .direct
            state.lastKey = nil
            let changed = previousPath != nil && previousPath != .direct
            return FramePlan(path: .direct, ineligibility: reason, entry: nil,
                             factorNumerator: Size(width: 1, height: 1), factorDenominator: Size(width: 1, height: 1),
                             eyes: [], transient: changed, pathChanged: changed, wantedEntry: nil,
                             buildRequest: nil, evictions: off ? ready.map(\.key) : [])
        }

        let scale = effectiveScale(inputs.scale)
        let capacity = inputs.automaticScale ? QualityConfig.visionAutoUpscaleRange.upperBound : scale
        let maximumPhysicalSize = inputs.maximumPhysicalSize

        if let wanted = state.wantedOutputSize,
           keepsWantedOutputSize(wanted, maximumPhysicalSize: maximumPhysicalSize, textureSize: inputs.textureSize,
                                 pinned: inputs.qualityPinned) {
            state.stableFrames = min(state.stableFrames + 1, debounceFrames)
        } else {
            state.wantedOutputSize = wantedOutputSize(maximumPhysicalSize: maximumPhysicalSize,
                                                      textureSize: inputs.textureSize, pinned: inputs.qualityPinned)
            state.stableFrames = 0
        }
        let wantedSize = state.wantedOutputSize ?? inputs.textureSize
        let fitted = fittedOutputSize(wantedSize, scale: capacity, colorFormat: inputs.colorFormat,
                                      depthFormat: inputs.depthFormat, viewCount: inputs.viewCount,
                                      budgetBytes: budgetBytes)
        let wantedKey = entryKey(outputSize: fitted, scale: capacity, colorFormat: inputs.colorFormat,
                                 depthFormat: inputs.depthFormat, viewCount: inputs.viewCount)

        // Entries of another drawable (format, view count, or larger than the
        // texture) can never serve again.
        func usable(_ key: EntryKey) -> Bool {
            key.colorFormat == inputs.colorFormat && key.depthFormat == inputs.depthFormat
                && key.viewCount == inputs.viewCount && key.outputSize.fits(in: inputs.textureSize)
                && key.outputSize.isPositive && key.contentSize.isPositive
        }
        var usableEntries = ready.filter { usable($0.key) }
        var evictions = ready.map(\.key).filter { !usable($0) }

        let wantedIsReady = usableEntries.contains { $0.key == wantedKey }
        if wantedIsReady {
            // Keep the other entries (a ramp that turns round reuses them)
            // while the pool stays within its count and budget; oldest go
            // first, and before selection so the frame never renders through
            // an entry it has just given up.
            func overLimits() -> Bool {
                usableEntries.count > maximumPooledEntries
                    || usableEntries.reduce(0) { $0 + $1.key.estimatedBytes } > budgetBytes
            }
            while overLimits(), let index = usableEntries.firstIndex(where: { $0.key != wantedKey }) {
                evictions.append(usableEntries.remove(at: index).key)
            }
        }

        var selection = select(ready: usableEntries, maximumPhysicalSize: maximumPhysicalSize, scale: capacity)
        if inputs.automaticScale, let entry = selection.entry {
            // MetalFX stretches this region to the whole output. Apply the
            // same ratio to the ray mapping, depth and alpha. A smaller
            // bilinear stand-in cannot take more than its actual capacity.
            let content = contentSize(outputSize: selection.numerator, scale: scale)
            selection.denominator = Size(width: min(content.width, entry.contentSize.width),
                                         height: min(content.height, entry.contentSize.height))
        }

        var buildRequest: EntryKey?
        if !wantedIsReady, building != wantedKey, usableEntries.isEmpty || state.stableFrames >= debounceFrames {
            buildRequest = wantedKey
            // The entry serving this frame stays until the new one is ready,
            // so no frame falls back to direct; everything else makes room.
            evictions.append(contentsOf: usableEntries.map(\.key).filter { $0 != selection.entry })
        }

        let eyes: [EyePlan] = selection.entry.map { entry in
            inputs.eyes.map { eye in
                let content = Size(
                    width: contentExtent(physical: eye.physicalSize.width, numerator: selection.numerator.width,
                                         denominator: selection.denominator.width),
                    height: contentExtent(physical: eye.physicalSize.height, numerator: selection.numerator.height,
                                          denominator: selection.denominator.height))
                let low = entry.lowResolutionSize
                return EyePlan(
                    physicalSize: eye.physicalSize,
                    contentSize: content,
                    shadedSize: Size(width: min(low.width, content.width + scissorMargin),
                                     height: min(low.height, content.height + scissorMargin)))
            }
        } ?? []

        let pathChanged = previousPath != nil && previousPath != selection.path
        let entryChanged = previousPath != nil && previousKey != selection.entry
        let standIn = selection.path == .direct || (selection.path == .basic && selection.entry != wantedKey)
        state.lastPath = selection.path
        state.lastKey = selection.entry
        return FramePlan(path: selection.path, ineligibility: nil, entry: selection.entry,
                         factorNumerator: selection.numerator, factorDenominator: selection.denominator,
                         eyes: eyes, transient: pathChanged || entryChanged || standIn, pathChanged: pathChanged,
                         wantedEntry: wantedKey, buildRequest: buildRequest, evictions: evictions)
    }

    // MARK: - Physical → screen tables

    /// Where one eye's two tables sit in a buffer of floats.
    struct LUTLayout: Equatable, Sendable {
        /// Index of the first knot of the X table, then of the Y table.
        var offset: SIMD2<UInt32>
        /// Knots per table.
        var count: SIMD2<UInt32>
        /// Physical pixels between knots.
        var step: SIMD2<Float>

        /// Floats used, starting at `offset.x`.
        var floatCount: Int { Int(count.x) + Int(count.y) }
    }

    /// Largest knot spacing that still puts a knot on every multiple of the
    /// map's granularity, where the rate may change.
    static func lutStep(granularity: Int) -> Int {
        guard granularity > 0 else { return 1 }
        return [8, 4, 2, 1].first { granularity % $0 == 0 } ?? 1
    }

    static func lutKnotCount(physical: Int, step: Int) -> Int {
        (max(1, physical) + step - 1) / step + 1
    }

    /// Layout of the tables for `physicalSize` on `map`, the X table starting
    /// at float `baseOffset` and the Y table following it.
    static func lutLayout(map: MTLRasterizationRateMap, physicalSize: Size, baseOffset: Int = 0) -> LUTLayout {
        let granularity = map.physicalGranularity
        let stepX = lutStep(granularity: granularity.width)
        let stepY = lutStep(granularity: granularity.height)
        let countX = lutKnotCount(physical: physicalSize.width, step: stepX)
        let countY = lutKnotCount(physical: physicalSize.height, step: stepY)
        return LUTLayout(offset: SIMD2(UInt32(baseOffset), UInt32(baseOffset + countX)),
                         count: SIMD2(UInt32(countX), UInt32(countY)),
                         step: SIMD2(Float(stepX), Float(stepY)))
    }

    /// Writes one eye's tables: knot i holds the screen coordinate of physical
    /// coordinate i · step, along the middle of the other axis (the map is
    /// separable, so any row or column gives the same table).
    ///
    /// A rate layer is piecewise linear between multiples of the granularity,
    /// so interpolating linearly between knots reproduces the map. When P is
    /// not a multiple of the step the last knot would fall outside the map;
    /// it is extrapolated along the last segment instead, which keeps a plain
    /// lerp exact up to P without a special case in the shader.
    ///
    /// `floats` must hold `layout.offset.x + layout.floatCount` elements.
    static func fillLUT(map: MTLRasterizationRateMap, layer: Int, physicalSize: Size, layout: LUTLayout,
                        into floats: UnsafeMutableBufferPointer<Float>) {
        guard layer >= 0, layer < map.layerCount, physicalSize.isPositive,
              floats.count >= Int(layout.offset.x) + layout.floatCount else { return }
        func fill(offset: Int, count: Int, step: Int, extent: Int, screen: (Float) -> Float) {
            for index in 0..<count {
                let position = index * step
                if position <= extent {
                    floats[offset + index] = screen(Float(position))
                } else {
                    let start = (index - 1) * step
                    let from = Double(floats[offset + index - 1])
                    let slope = (Double(screen(Float(extent))) - from) / Double(extent - start)
                    floats[offset + index] = Float(from + slope * Double(step))
                }
            }
        }
        let middle = SIMD2<Float>(Float(physicalSize.width), Float(physicalSize.height)) * 0.5
        fill(offset: Int(layout.offset.x), count: Int(layout.count.x), step: Int(layout.step.x),
             extent: physicalSize.width) { x in
            Float(map.screenCoordinates(physicalCoordinates: MTLCoordinate2D(x: x, y: middle.y), layer: layer).x)
        }
        fill(offset: Int(layout.offset.y), count: Int(layout.count.y), step: Int(layout.step.y),
             extent: physicalSize.height) { y in
            Float(map.screenCoordinates(physicalCoordinates: MTLCoordinate2D(x: middle.x, y: y), layer: layer).y)
        }
    }

    /// One eye's tables on their own (tests, diagnostics).
    static func makeLUT(map: MTLRasterizationRateMap, layer: Int,
                        physicalSize: Size) -> (layout: LUTLayout, floats: [Float])? {
        guard layer >= 0, layer < map.layerCount, physicalSize.isPositive else { return nil }
        let layout = lutLayout(map: map, physicalSize: physicalSize)
        var floats = [Float](repeating: 0, count: layout.floatCount)
        floats.withUnsafeMutableBufferPointer {
            fillLUT(map: map, layer: layer, physicalSize: physicalSize, layout: layout, into: $0)
        }
        return (layout, floats)
    }

    /// The shader's table lookup, operation for operation: `position` is a
    /// physical coordinate already clamped to [0, P].
    static func lutLerp(_ floats: UnsafeBufferPointer<Float>, offset: UInt32, count: UInt32, step: Float,
                        position: Float) -> Float {
        guard count >= 2, floats.count >= Int(offset + count) else { return 0 }
        let scaled = position / step
        // The shader's uint conversion saturates; Swift's traps on NaN.
        let index = scaled.isFinite ? UInt32(min(max(scaled, 0), Float(count - 2))) : 0
        let fraction = scaled - Float(index)
        let from = floats[Int(offset + index)]
        let to = floats[Int(offset + index + 1)]
        return from + (to - from) * fraction
    }

    // MARK: - Direction basis

    /// Maps (ndc.x, ndc.y, 1) to an eye ray direction in model space (not
    /// normalised). Nil when the matrices do not describe a usable camera.
    ///
    /// The obvious route, unprojecting a point and subtracting the camera
    /// position, is done in single precision in the shader, where the point
    /// lies about two near-plane distances from the eye: with the camera
    /// thousands of units from the model origin the two agree in their
    /// leading bits and the difference is noise. Here the subtraction is done
    /// once, in double: with h(x, y) = M · (x, y, z₀, 1) = A·x + B·y + C and
    /// M = (projection · modelView)⁻¹, the direction is h.xyz − h.w · camera,
    /// which is linear in (x, y, 1).
    static func directionBasis(projection: simd_float4x4, modelView: simd_float4x4) -> simd_float3x3? {
        func double(_ matrix: simd_float4x4) -> simd_double4x4 {
            simd_double4x4(SIMD4<Double>(matrix.columns.0), SIMD4<Double>(matrix.columns.1),
                           SIMD4<Double>(matrix.columns.2), SIMD4<Double>(matrix.columns.3))
        }
        func xyz(_ vector: SIMD4<Double>) -> SIMD3<Double> { SIMD3(vector.x, vector.y, vector.z) }
        func finite(_ vector: SIMD3<Double>) -> Bool { vector.x.isFinite && vector.y.isFinite && vector.z.isFinite }

        let view = double(modelView)
        let viewProjection = double(projection) * view
        guard abs(viewProjection.determinant) > 0, abs(view.determinant) > 0 else { return nil }
        let clipToModel = viewProjection.inverse
        let modelFromView = view.inverse
        let camera = xyz(modelFromView.columns.3) / modelFromView.columns.3.w
        let a = clipToModel.columns.0
        let b = clipToModel.columns.1
        let c = clipToModel.columns.2 * basisClipDepth + clipToModel.columns.3
        var columns = [xyz(a) - a.w * camera, xyz(b) - b.w * camera, xyz(c) - c.w * camera]
        guard columns.allSatisfy(finite), finite(camera) else { return nil }

        // A projection whose clip w is negative in front of the camera yields
        // the opposite ray; the view looks down its own -z.
        let forward = xyz(modelFromView * SIMD4<Double>(0, 0, -1, 0))
        let centre = simd_dot(columns[2], forward)
        guard centre.isFinite, centre != 0 else { return nil }
        // Only the direction matters: scale the centre ray to unit length so
        // the single-precision columns are well inside float range.
        let scale = (centre < 0 ? -1 : 1) / simd_length(columns[2])
        guard scale.isFinite else { return nil }
        columns = columns.map { $0 * scale }
        return simd_float3x3(SIMD3<Float>(columns[0]), SIMD3<Float>(columns[1]), SIMD3<Float>(columns[2]))
    }

    // MARK: - Shader parameters

    /// One eye's shader parameters as plain values; the C struct the shader
    /// reads is filled from this field for field.
    struct EyeParams: Equatable {
        var enabled: UInt32 = 0
        /// Physical pixels per low-res texel.
        var factor: SIMD2<Float> = .init(1, 1)
        /// P.
        var physicalSize: SIMD2<Float> = .zero
        /// The view's screen-space viewport.
        var viewportOrigin: SIMD2<Float> = .zero
        var viewportSize: SIMD2<Float> = .init(1, 1)
        var basis: simd_float3x3 = matrix_identity_float3x3
        var lutOffset: SIMD2<UInt32> = .zero
        var lutCount: SIMD2<UInt32> = .init(2, 2)
        var lutStep: SIMD2<Float> = .init(1, 1)
        /// How the pass stores rgb; `ColorEncoding` raw value.
        var colorEncoding: UInt32 = ColorEncoding.none.rawValue

        /// What the direct path binds: the shader takes its usual route.
        static let disabled = EyeParams()
    }

    /// Parameters for eye `eye` of a planned upscale frame. Nil on the direct
    /// path, for an eye the plan does not have, or when the eye's matrices
    /// give no direction basis; the frame must then be drawn direct.
    static func eyeParams(plan: FramePlan, inputs: Inputs, eye: Int, lut: LUTLayout,
                          projection: simd_float4x4, modelView: simd_float4x4) -> EyeParams? {
        guard plan.path != .direct, let entry = plan.entry, eye >= 0, eye < plan.eyes.count, eye < inputs.eyes.count,
              lut.count.x >= 2, lut.count.y >= 2,
              let basis = directionBasis(projection: projection, modelView: modelView) else { return nil }
        let viewport = inputs.eyes[eye].viewport
        let physical = plan.eyes[eye].physicalSize
        let factor = plan.factor
        return EyeParams(enabled: 1,
                         factor: SIMD2(Float(factor.x), Float(factor.y)),
                         physicalSize: SIMD2(Float(physical.width), Float(physical.height)),
                         viewportOrigin: SIMD2(Float(viewport.originX), Float(viewport.originY)),
                         viewportSize: SIMD2(Float(viewport.width), Float(viewport.height)),
                         basis: basis,
                         lutOffset: lut.offset, lutCount: lut.count, lutStep: lut.step,
                         colorEncoding: colorEncoding(for: entry.colorFormat).rawValue)
    }

    /// What the fragment shader derives for one low-res fragment.
    struct ShaderSample: Equatable {
        /// Physical coordinate the fragment stands for.
        var physical: SIMD2<Float>
        /// The same point in the map's screen space.
        var screen: SIMD2<Float>
        var ndc: SIMD2<Float>
        /// Outside the view's viewport: the fragment is discarded.
        var outside: Bool
        /// Unit eye ray direction in model space.
        var direction: SIMD3<Float>
    }

    /// Slack on the viewport's far edge for fragments clamped to P; see `shaderSample`.
    static let edgeTolerance: Float = 0.01

    /// The fragment shader's decode in single precision, operation for
    /// operation. `position` is the fragment's window position in the
    /// low-res target (pixel centre = index + 0.5).
    ///
    /// Viewport test: a fragment inside P follows the rasteriser's top-left
    /// rule (min inclusive, max exclusive), so coverage matches a direct
    /// render. A fragment clamped to P (the replicated margin, and a last
    /// content texel whose centre lies past P) maps to the screen's far edge,
    /// which the exclusive rule would always reject, leaving the margin the
    /// scaler reads unshaded; it is inside when that edge is within the
    /// viewport, with a tolerance because the table reproduces the edge only
    /// to rounding.
    static func shaderSample(_ params: EyeParams, lut: UnsafeBufferPointer<Float>,
                             position: SIMD2<Float>) -> ShaderSample {
        let physical = simd_clamp(position * params.factor, SIMD2<Float>.zero, params.physicalSize)
        let screen = SIMD2<Float>(
            lutLerp(lut, offset: params.lutOffset.x, count: params.lutCount.x, step: params.lutStep.x,
                    position: physical.x),
            lutLerp(lut, offset: params.lutOffset.y, count: params.lutCount.y, step: params.lutStep.y,
                    position: physical.y))
        let ndc = ((screen - params.viewportOrigin) / params.viewportSize) * SIMD2<Float>(2, -2)
            + SIMD2<Float>(-1, 1)
        let limit = params.viewportOrigin + params.viewportSize
        func beyond(_ screen: Float, _ limit: Float, _ physical: Float, _ extent: Float) -> Bool {
            physical >= extent ? screen > limit + edgeTolerance : screen >= limit
        }
        let outside = screen.x < params.viewportOrigin.x || screen.y < params.viewportOrigin.y
            || beyond(screen.x, limit.x, physical.x, params.physicalSize.x)
            || beyond(screen.y, limit.y, physical.y, params.physicalSize.y)
        let direction = simd_normalize(params.basis * SIMD3<Float>(ndc.x, ndc.y, 1))
        return ShaderSample(physical: physical, screen: screen, ndc: ndc, outside: outside, direction: direction)
    }

    // MARK: - March guide

    /// Level-0 cells one fragment may span before the guide gives up on the
    /// whole eye (`marchGuideRecordFoveated`): (kMarchGuideMaxSplat − 2) / 1.5.
    static let marchGuideSplatLimit = Double(kMarchGuideMaxSplat - 2) / 1.5
    /// The shader measures spacing from single-precision screen derivatives;
    /// stay this far inside the limit so rounding cannot trip it.
    static let marchGuideSplatMargin = 0.98

    /// Largest screen-space distance between neighbouring low-res fragments of
    /// one eye, in logical pixels per axis: the steepest table segment times
    /// the factor. An upper bound, since the map is linear within a segment.
    static func worstFragmentSpacing(lut floats: UnsafeBufferPointer<Float>, layout: LUTLayout,
                                     factor: SIMD2<Double>) -> SIMD2<Double> {
        func steepest(offset: UInt32, count: UInt32, step: Float) -> Double {
            guard count >= 2, step > 0, floats.count >= Int(offset + count) else { return 0 }
            var worst = 0.0
            for index in Int(offset)..<Int(offset + count - 1) {
                worst = max(worst, Double(floats[index + 1] - floats[index]))
            }
            return worst / Double(step)
        }
        return SIMD2(steepest(offset: layout.offset.x, count: layout.count.x, step: layout.step.x) * factor.x,
                     steepest(offset: layout.offset.y, count: layout.count.y, step: layout.step.y) * factor.y)
    }

    /// The logical size to hand `MarchGuide.beginStereoFrame` so that no
    /// low-res fragment spans more cells than one fragment may write.
    ///
    /// The guide's grid is a power-of-two number of cells laid over the eye's
    /// whole view and indexed by ray direction, never by pixel; the size only
    /// chooses how many cells there are. Low-res fragments are k times further
    /// apart than the direct path's, and a single fragment over the limit
    /// turns the eye's warm start off for the next frame, so the grid is made
    /// coarser instead: the size is divided by the smallest power of two that
    /// brings the worst spacing under the limit.
    ///
    /// - Parameters:
    ///   - spacings: per eye, `worstFragmentSpacing` and that eye's viewport
    ///     size in logical pixels.
    ///   - width, height: the logical size the direct path passes.
    static func marchGuideSize(spacings: [(spacing: SIMD2<Double>, viewportSize: SIMD2<Double>)],
                               width: Int, height: Int) -> (divisor: Int, width: Int, height: Int) {
        let width = max(1, width), height = max(1, height)
        let limit = marchGuideSplatLimit * marchGuideSplatMargin
        var divisor = 1
        while true {
            let reducedWidth = max(1, (width + divisor - 1) / divisor)
            let reducedHeight = max(1, (height + divisor - 1) / divisor)
            let side = MarchGuide.stereoGridSide(viewportWidth: reducedWidth, viewportHeight: reducedHeight)
            let fits = spacings.allSatisfy { eye in
                guard eye.viewportSize.x > 0, eye.viewportSize.y > 0,
                      eye.spacing.x.isFinite, eye.spacing.y.isFinite else { return false }
                return eye.spacing.x * Double(side.x) / eye.viewportSize.x <= limit
                    && eye.spacing.y * Double(side.y) / eye.viewportSize.y <= limit
            }
            // A one-cell grid cannot be made coarser; non-finite spacing never fits.
            if fits || (side.x == 1 && side.y == 1) { return (divisor, reducedWidth, reducedHeight) }
            divisor *= 2
        }
    }
}
