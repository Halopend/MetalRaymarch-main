//
//  FoveatedUpscaleFrame.swift
//  Threshold
//
//  One frame of the foveated upscale as the visionOS renderer drives it:
//  from the drawable's description to a planned frame, its encoding, and the
//  report the governor and the diagnostics read.
//
//  Nothing here names a compositor type, so the Mac tests run this exact
//  sequence against plain textures and rate maps. `Renderer` only translates
//  its `LayerRenderer.Drawable` into the values below and supplies the scene
//  bindings; every decision about sizes, destinations, fallbacks and what the
//  governor is told is made in this file.
//

import Foundation
import Metal
import os
import simd

extension FoveatedUpscale {
    /// Whether a resolved scale turns the feature on at all. The renderer
    /// asks before it builds `Inputs`, so a frame with the setting off does
    /// no upscale work beyond this comparison.
    static func engages(_ scale: Float) -> Bool {
        scale.isFinite && scale > 0 && scale < engageBelowScale
    }

    /// The fraction of an eye's rows and columns that is drawn when the
    /// Verified Engine traces edges at an Upscaling step.
    ///
    /// It traces every second pixel of that grid, then real rays wherever
    /// neighbours differ, and interpolates the rest, so a finer grid takes
    /// about the time the step took with one ray for every pixel.
    static func engineGrid(_ step: Float) -> Float { engages(step) ? min(1.24 * step, 1) : step }

    /// One compositor view as its drawable describes it.
    struct ViewTarget {
        /// `textureMap.viewport`: screen space of the view's rate map.
        var viewport: MTLViewport
        var textureIndex: Int
        var sliceIndex: Int
    }

    /// The frame's inputs from what a drawable exposes.
    ///
    /// Each eye's physical size comes from its rate map layer, never from the
    /// texture. A view without a usable map keeps its place in `eyes` (with
    /// the viewport's size standing in for the region) so that `ineligibility`
    /// names the missing map instead of a view count.
    static func inputs(textureSize: Size, colorFormat: MTLPixelFormat, depthFormat: MTLPixelFormat,
                       layered: Bool, views: [ViewTarget], rateMaps: [MTLRasterizationRateMap],
                       scale: Float, qualityPinned: Bool = false) -> Inputs {
        let eyes = views.enumerated().map { index, view -> Eye in
            if let selection = rateMapSelection(rateMaps: rateMaps, viewCount: views.count, eye: index) {
                return Eye(viewport: view.viewport, textureIndex: view.textureIndex, sliceIndex: view.sliceIndex,
                           rateMap: selection.map, layer: selection.layer)
            }
            func extent(_ value: Double) -> Int {
                value.isFinite ? Int(min(max(value.rounded(), 0), 1_000_000)) : 0
            }
            return Eye(physicalSize: Size(width: extent(view.viewport.width), height: extent(view.viewport.height)),
                       viewport: view.viewport, textureIndex: view.textureIndex, sliceIndex: view.sliceIndex,
                       rateMap: nil, layer: 0)
        }
        return Inputs(textureSize: textureSize, eyes: eyes, scale: scale, layered: layered,
                      colorFormat: colorFormat, depthFormat: depthFormat, qualityPinned: qualityPinned)
    }

    /// Where each eye lands.
    ///
    /// Depth always goes to the drawable's own slice, where the compositor
    /// reads it for reprojection. Colour goes there too, unless an output
    /// filter is active: then it goes to `colorOverride`, the array the
    /// filter resolves into the drawable afterwards, which is indexed by EYE
    /// (the direct pass fills it through vertex amplification), not by the
    /// drawable's slice.
    ///
    /// Nil when any eye has no valid destination: a texture or slice index
    /// out of range, a format other than the entry will have, or a physical
    /// region that does not fit.
    static func landingDestinations(inputs: Inputs, colorTextures: [MTLTexture], depthTextures: [MTLTexture],
                                    colorOverride: MTLTexture?) -> [FoveatedUpscaleLanding.Destination]? {
        var destinations: [FoveatedUpscaleLanding.Destination] = []
        for (index, eye) in inputs.eyes.enumerated() {
            guard depthTextures.indices.contains(eye.textureIndex) else { return nil }
            let depth = depthTextures[eye.textureIndex]
            let color: MTLTexture
            let colorSlice: Int
            if let colorOverride {
                color = colorOverride
                colorSlice = index
            } else {
                guard colorTextures.indices.contains(eye.textureIndex) else { return nil }
                color = colorTextures[eye.textureIndex]
                colorSlice = eye.sliceIndex
            }
            let region = eye.physicalSize
            guard color.pixelFormat == inputs.colorFormat, depth.pixelFormat == inputs.depthFormat,
                  colorSlice >= 0, colorSlice < color.arrayLength,
                  eye.sliceIndex >= 0, eye.sliceIndex < depth.arrayLength,
                  region.isPositive,
                  region.fits(in: Size(width: color.width, height: color.height)),
                  region.fits(in: Size(width: depth.width, height: depth.height)) else { return nil }
            destinations.append(.init(color: color, colorSlice: colorSlice, depth: depth, depthSlice: eye.sliceIndex))
        }
        return destinations.isEmpty ? nil : destinations
    }

    /// What the frame-budget governor is told about each frame, from the path
    /// the frame was really drawn by.
    ///
    /// The governor models GPU cost as a function of Render Quality alone.
    /// The upscale changes what a frame costs at a given quality, so a change
    /// of drawn path or of scale resets that model, and frames that stand in
    /// for the steady path (the first frames before an entry exists, bilinear
    /// frames while the wanted entry builds, a direct frame drawn because the
    /// upscale could not be) are kept out of it.
    struct PathTracker {
        /// A frame drawn direct although an upscale was planned counts as a
        /// stand-in for this many frames in a row. After that it is what the
        /// renderer does, and the governor must see its cost: a landing
        /// pipeline that never builds must not blind it for good.
        static let fallbackTransientFrames = 180

        struct Signal: Equatable {
            /// Keep this frame's GPU time out of the governor's samples.
            var transient: Bool
            /// The cost model describes another renderer from this frame on.
            var resetCostModel: Bool
            var pathChanged: Bool
        }

        private(set) var path: Path?
        private(set) var scale: Float?
        private var fallbackFrames = 0

        init() {}

        /// - Parameters:
        ///   - drawn: the path the frame was encoded with.
        ///   - scale: the resolved scale in effect (1 when off).
        ///   - planned: `FramePlan.path` (`.direct` when off).
        ///   - planTransient: `FramePlan.transient`.
        ///   - buildRefused: `StereoSpatialUpscaler.Applied.buildRefused`: the
        ///     plan waits for a build that will not happen, so the frame is
        ///     not a stand-in for anything.
        mutating func record(drawn: Path, scale: Float, planned: Path, planTransient: Bool,
                             buildRefused: Bool) -> Signal {
            let pathChanged = path != nil && path != drawn
            let scaleChanged = self.scale != nil && self.scale != scale
            fallbackFrames = planned != drawn ? fallbackFrames + 1 : 0
            let standIn = fallbackFrames > 0 && fallbackFrames <= Self.fallbackTransientFrames
            path = drawn
            self.scale = scale
            let changed = pathChanged || scaleChanged
            return Signal(transient: changed || standIn || (planTransient && !buildRefused),
                          resetCostModel: changed, pathChanged: pathChanged)
        }
    }
}

/// Carries the foveated upscale from frame to frame for one renderer: the
/// entry pool, the planner's memory, the per-slot parameter buffers and the
/// landing pipeline.
///
/// Every method is a render-loop call. One frame is:
/// `prepare` (or `turnOff`), then `encode` if `prepare` returned a frame,
/// then `finishFrame` with the path the frame was really drawn by. A nil
/// from `prepare`, or anything but `.landed` from `encode`, means the caller
/// draws its ordinary direct pass in the same command buffer.
final class FoveatedUpscaleDriver {
    typealias Path = FoveatedUpscale.Path
    typealias Size = FoveatedUpscale.Size

    /// The pass that writes a frame back into the drawable.
    struct Landing {
        var pipeline: MTLRenderPipelineState
        var depthState: MTLDepthStencilState
        var colorFormat: MTLPixelFormat
        var depthFormat: MTLPixelFormat
    }

    /// An upscale frame, checked and ready to encode.
    struct Frame {
        let inputs: FoveatedUpscale.Inputs
        let plan: FoveatedUpscale.FramePlan
        let entry: StereoSpatialUpscaler.Entry
        let bindings: FoveatedUpscale.FrameBindings
        let destinations: [FoveatedUpscaleLanding.Destination]
        let landing: Landing
    }

    enum Encoded: Equatable {
        /// The whole frame is in the command buffer: scene, scalers, landing.
        case landed
        /// Nothing was encoded except, possibly, the march guide's clear.
        case nothing
        /// The low-resolution scene (and the guide's reduce) was encoded but a
        /// landing was not. The drawable is not complete: draw it direct.
        case sceneOnly
    }

    /// What one finished frame tells the renderer.
    struct Report {
        var path: Path
        var transient: Bool
        var resetCostModel: Bool
        var pathChanged: Bool
        /// Eye 0's shaded low-resolution content size; nil on a direct frame.
        var inputSize: Size?
    }

    private static let log = Logger(subsystem: "com.puppypower.Threshold", category: "FoveatedUpscale")

    let upscaler: StereoSpatialUpscaler
    private let ring: FoveatedUpscale.ParameterRing
    private var planner = FoveatedUpscale.PlannerState()
    private var tracker = FoveatedUpscale.PathTracker()
    private var landing: Landing?

    /// The last landing pipeline build failed and none has been installed
    /// since. No frame can land, so nothing is built or held for one.
    private var landingUnavailable = false

    /// The pool may hold entries or a build: something to drop when the
    /// setting turns off.
    private var poolActive = false

    private struct DrawableKind: Equatable {
        var colorFormat: MTLPixelFormat
        var depthFormat: MTLPixelFormat
        var viewCount: Int
        var layered: Bool
    }
    private var drawableKind: DrawableKind?

    /// The frame being assembled, for `finishFrame`.
    private struct Pending {
        var scale: Float = 1
        var plan: FoveatedUpscale.FramePlan?
        var inputs: FoveatedUpscale.Inputs?
        var buildRefused = false
        var fallbackReason: String?
    }
    private var pending = Pending()
    private var lastLoggedFallback: String?

    /// - Parameter slotCount: the renderer's in-flight frame count; `slot`
    ///   in `prepare` is its frame slot.
    init(device: MTLDevice, slotCount: Int, upscaler: StereoSpatialUpscaler? = nil) {
        self.upscaler = upscaler ?? StereoSpatialUpscaler(device: device)
        ring = FoveatedUpscale.ParameterRing(device: device, slotCount: slotCount)
    }

    // MARK: - Landing pipeline

    func hasLanding(colorFormat: MTLPixelFormat, depthFormat: MTLPixelFormat) -> Bool {
        landing.map { $0.colorFormat == colorFormat && $0.depthFormat == depthFormat } ?? false
    }

    func installLanding(_ landing: Landing) {
        self.landing = landing
        landingUnavailable = false
    }

    /// The landing pipeline could not be built. Until one is installed every
    /// frame is drawn direct, so the entries (up to the pool's whole budget)
    /// would be built, held and rebuilt on every size change for nothing:
    /// drop them and stop planning. The renderer keeps retrying the pipeline;
    /// `installLanding` starts the pool again.
    ///
    /// While the first pipeline build is merely in progress the pool does
    /// build, so the entry and the pipeline are made side by side.
    func landingFailed() {
        landingUnavailable = true
        dropPool()
    }

    private func dropPool() {
        if poolActive {
            upscaler.removeAll()
            planner = FoveatedUpscale.PlannerState()
            poolActive = false
        }
    }

    // MARK: - Frame

    /// The frame has the setting off. The first such frame after an upscale
    /// frame empties the pool and calls off any build; later ones do nothing.
    func turnOff() {
        dropPool()
        pending = Pending()
    }

    /// Drops everything built for the drawable: the renderer stopped, or the
    /// drawable's formats, view count or layout changed.
    func reset() {
        upscaler.removeAll()
        planner = FoveatedUpscale.PlannerState()
        poolActive = false
        drawableKind = nil
        landingUnavailable = false
        pending = Pending()
    }

    /// Plans the frame and readies its buffers.
    ///
    /// Nil means the frame is drawn direct: the setting is off, the drawable
    /// is not eligible, no entry is ready yet, the landing pipeline is not
    /// installed, or a destination or buffer is unusable. The pool is still
    /// planned and applied in each of those cases, so builds keep moving,
    /// except after `landingFailed`: then the pool stays empty.
    ///
    /// - Parameters:
    ///   - slot: the frame's in-flight slot; not reused until its command
    ///     buffer completes.
    ///   - matrices: per eye, the projection and model-view in the frame's
    ///     scene uniforms.
    ///   - destinations: `FoveatedUpscale.landingDestinations` for this
    ///     frame's drawable.
    func prepare(inputs: FoveatedUpscale.Inputs, slot: Int,
                 matrices: [(projection: simd_float4x4, modelView: simd_float4x4)],
                 destinations: [FoveatedUpscaleLanding.Destination]?) -> Frame? {
        guard FoveatedUpscale.engages(inputs.scale) else {
            turnOff()
            return nil
        }
        // Entries of another format or view count can never serve again, and
        // a remembered build failure belongs to the old drawable. A change of
        // texture size alone is the planner's business: it drops what no
        // longer fits and keeps the rest, which is what lets a Render Quality
        // ramp reuse its entries.
        let kind = DrawableKind(colorFormat: inputs.colorFormat, depthFormat: inputs.depthFormat,
                                viewCount: inputs.viewCount, layered: inputs.layered)
        if let drawableKind, drawableKind != kind {
            upscaler.removeAll()
            planner = FoveatedUpscale.PlannerState()
            // The failed pipeline was the old formats'; the renderer builds
            // one for these, and reports again if that fails too.
            landingUnavailable = false
        }
        drawableKind = kind

        // Planned direct, so the frame is steady-state cost for the governor
        // from the start, not a stand-in for an upscale that cannot happen.
        if landingUnavailable {
            pending = Pending(scale: FoveatedUpscale.effectiveScale(inputs.scale), plan: nil, inputs: inputs,
                              buildRefused: false, fallbackReason: "landing pipeline failed")
            return nil
        }

        let plan = FoveatedUpscale.planFrame(inputs: inputs, ready: upscaler.readyEntries,
                                             building: upscaler.building, state: &planner)
        // `apply` hands back the frame's entry before it drops the evicted
        // ones, and the frame keeps it alive from here.
        let applied = upscaler.apply(plan)
        poolActive = true
        pending = Pending(scale: FoveatedUpscale.effectiveScale(inputs.scale), plan: plan, inputs: inputs,
                          buildRefused: applied.buildRefused, fallbackReason: nil)

        guard plan.path != .direct else { return nil }
        func fallBack(_ reason: String) -> Frame? {
            pending.fallbackReason = reason
            return nil
        }
        guard let entry = applied.entry else { return fallBack("entry gone") }
        guard let landing, landing.colorFormat == inputs.colorFormat,
              landing.depthFormat == inputs.depthFormat else { return fallBack("landing pipeline not ready") }
        guard let destinations, destinations.count == plan.eyes.count else { return fallBack("no destination") }
        for eye in plan.eyes.indices {
            guard FoveatedUpscaleLanding.canEncode(plan: plan, entry: entry, eye: eye,
                                                   destination: destinations[eye]) else {
                return fallBack("destination does not fit eye \(eye)")
            }
        }
        guard let bindings = ring.write(slot: slot, plan: plan, inputs: inputs, matrices: matrices) else {
            return fallBack("no parameters")
        }
        return Frame(inputs: inputs, plan: plan, entry: entry, bindings: bindings, destinations: destinations,
                     landing: landing)
    }

    /// Encodes an upscale frame: the march guide's clear, the low-resolution
    /// scene pass, the guide's reduce, the spatial scalers when the plan is
    /// spatial, and each eye's landing.
    ///
    /// - Parameters:
    ///   - clearColor: what the direct scene pass clears colour to.
    ///   - sceneDepthState: the direct scene pass's depth state.
    ///   - marchGuide: nil when the compositor guide is disabled; the caller
    ///     then binds nothing for it, as on the direct pass.
    ///   - eyeUniforms: the frame's scene uniforms, for the guide.
    ///   - guideWidth, guideHeight: one eye's logical viewport size, what the
    ///     direct pass gives `beginStereoFrame`. The frame may coarsen it.
    ///   - bindScene: sets what the direct scene pass sets apart from the
    ///     march guide: pipeline state, mesh vertex buffers, uniforms and
    ///     bench counters.
    ///   - edge: the scene's edge outline when the landing draws it (see
    ///     FoveatedUpscaleLanding.encode).
    ///
    /// On any result but `.landed` the caller draws the direct pass, starting
    /// from `beginStereoFrame` again. That is sound in both cases: after
    /// `.nothing` the guide has only been cleared, and after `.sceneOnly` it
    /// holds this frame's own rays from the same cameras.
    func encode(_ frame: Frame, commandBuffer: MTLCommandBuffer, clearColor: MTLClearColor,
                sceneDepthState: MTLDepthStencilState, marchGuide: MarchGuide?, eyeUniforms: UniformsArray,
                guideWidth: Int, guideHeight: Int, edge: SIMD4<Float> = .zero,
                bindScene: (MTLRenderCommandEncoder) -> Void) -> Encoded {
        let plan = frame.plan
        var guideParams: MarchGuideStereoParams?
        if let marchGuide {
            let size = frame.bindings.marchGuideSize(width: guideWidth, height: guideHeight)
            guideParams = marchGuide.beginStereoFrame(eyes: eyeUniforms, eyeCount: plan.eyes.count,
                                                      viewportWidth: size.width, viewportHeight: size.height)
            marchGuide.encodeClear(commandBuffer: commandBuffer)
        }
        let sceneEncoded = FoveatedUpscale.encodeScenePass(
            commandBuffer: commandBuffer, plan: plan, targets: frame.entry.sceneTargets, bindings: frame.bindings,
            clearColor: clearColor, clearDepth: 1.0, depthState: sceneDepthState) { encoder in
                bindScene(encoder)
                if let marchGuide, let guideParams { marchGuide.bind(to: encoder, params: guideParams) }
            }
        guard sceneEncoded else {
            pending.fallbackReason = "scene pass not encoded"
            return .nothing
        }
        if let marchGuide, guideParams != nil { marchGuide.encodeReduce(commandBuffer: commandBuffer) }
        return land(frame, commandBuffer: commandBuffer, clearColor: clearColor, edge: edge)
    }

    /// The second half of `encode`, for a scene that is already in the
    /// entry's low-resolution textures: the spatial scalers when the plan is
    /// spatial, and each eye's landing.
    func land(_ frame: Frame, commandBuffer: MTLCommandBuffer, clearColor: MTLClearColor, clearDepth: Double = 1.0,
              edge: SIMD4<Float> = .zero, tracedEdges: Bool = false) -> Encoded {
        let plan = frame.plan
        // The pool may drop the entry on any later frame.
        StereoSpatialUpscaler.retain(frame.entry, until: commandBuffer)
        if plan.path == .spatial, !tracedEdges {
            // False only for an entry without scalers, which a spatial plan
            // never names; the landing then reads bilinear by itself.
            _ = StereoSpatialUpscaler.encode(commandBuffer: commandBuffer, entry: frame.entry)
        }
        for eye in plan.eyes.indices {
            guard FoveatedUpscaleLanding.encode(
                commandBuffer: commandBuffer, pipeline: frame.landing.pipeline,
                depthState: frame.landing.depthState, plan: plan, entry: frame.entry, eye: eye,
                destination: frame.destinations[eye], clearColor: clearColor, clearDepth: clearDepth, edge: edge,
                tracedEdges: tracedEdges) else {
                pending.fallbackReason = "landing not encoded for eye \(eye)"
                return .sceneOnly
            }
        }
        return .landed
    }

    /// Closes the frame: `drawn` is `frame.plan.path` after `.landed`, and
    /// `.direct` in every other case.
    func finishFrame(drawn: Path) -> Report {
        let previous = tracker.path
        let plan = pending.plan
        let signal = tracker.record(drawn: drawn, scale: pending.scale, planned: plan?.path ?? .direct,
                                    planTransient: plan?.transient ?? false, buildRefused: pending.buildRefused)
        if signal.pathChanged || (previous == nil && drawn != .direct) {
            Self.log.info("""
                path \(previous?.rawValue ?? "none", privacy: .public) -> \(drawn.rawValue, privacy: .public) \
                \(self.describePending(drawn: drawn), privacy: .public)
                """)
        }
        // A planned upscale that keeps being drawn direct changes no path, so
        // it would never be logged: say why once per reason.
        if pending.fallbackReason != lastLoggedFallback {
            lastLoggedFallback = pending.fallbackReason
            if pending.fallbackReason != nil {
                Self.log.error("drawn direct: \(self.describePending(drawn: drawn), privacy: .public)")
            }
        }
        let inputSize = drawn == .direct ? nil : plan?.eyes.first?.contentSize
        pending = Pending()
        return Report(path: drawn, transient: signal.transient, resetCostModel: signal.resetCostModel,
                      pathChanged: signal.pathChanged, inputSize: inputSize)
    }

    /// T, P, I, O and k of the frame being closed, for the path-change log.
    private func describePending(drawn: Path) -> String {
        func text(_ size: Size) -> String { "\(size.width)x\(size.height)" }
        var parts = ["scale=\(String(format: "%.3f", pending.scale))"]
        if let inputs = pending.inputs {
            parts.append("T=\(text(inputs.textureSize))")
            parts.append("P=" + inputs.eyes.map { text($0.physicalSize) }.joined(separator: ","))
        }
        if let plan = pending.plan {
            if let entry = plan.entry {
                let factor = plan.factor
                parts.append("I=\(text(entry.contentSize))")
                parts.append("O=\(text(entry.outputSize))")
                parts.append("k=\(String(format: "%.4f", factor.x)),\(String(format: "%.4f", factor.y))")
                if !plan.eyes.isEmpty {
                    parts.append("content=" + plan.eyes.map { text($0.contentSize) }.joined(separator: ","))
                }
            }
            if let reason = plan.ineligibility { parts.append("ineligible=\(reason)") }
            if plan.path != drawn { parts.append("planned=\(plan.path.rawValue)") }
        }
        if let reason = pending.fallbackReason { parts.append("fallback=\(reason)") }
        return parts.joined(separator: " ")
    }
}
