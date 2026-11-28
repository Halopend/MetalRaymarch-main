//
//  AdaptiveRenderQualityController.swift
//  Threshold
//
//  Vision Pro adaptive render-quality governor.
//
//  Closed-loop controller that lowers the compositor Render Quality (shaded
//  pixels) when the app's GPU frame time exceeds the display's frame budget and
//  raises it back toward the user's ceiling when there is measured headroom.
//  The user's Render Quality slider is the CEILING (max sharpness); the
//  controller renders at or below it and never below
//  `QualityConfig.visionMinRenderQuality`.
//
//  Signal: GPU time of the app's command buffer (`gpuEndTime - gpuStartTime`),
//  filtered over a short window, against a budget derived from the display's
//  frame interval. Presentation FPS is vsync-capped, so it cannot show headroom
//  and only reports a miss after it happened; it is kept as a second shed
//  trigger (CPU stalls, drawable starvation, thermal throttling) and as the
//  whole signal when GPU timing is unavailable.
//
//  Cost model: GPU time is modelled against the MEASURED physical pixel count
//  of the drawable (`rasterizationRateMaps[*].physicalSize(layer:)`, summed over
//  the eyes), not against the quality value. `layerRenderer.renderQuality` is an
//  opaque, device-relative index (0 = device minimum, 1 = device maximum —
//  CompositorServices layer_renderer.h, `cp_layer_renderer_set_render_quality`),
//  so "pixels ~ quality^2" is a guess. Two things are learned online:
//  - `QualityPixelMap`: quality -> physical pixels, one point per quality once
//    the drawable has stopped resizing there. Until it has two points the
//    controller falls back to the quality^2 law.
//  - The cost slope (GPU ms per physical pixel) and fixed cost, fitted through
//    the operating points the governor has visited on the current scene.
//
//  Settling: the compositor ramps the drawable to a new quality "over a set
//  duration" (layer_renderer.h) that it does not publish. Rather than guess that
//  duration, `DrawableSettleTracker` watches the physical size frame by frame
//  and GPU samples are only accepted once the size has moved since the change
//  and then held still for `settleStableFrames` frames (with a bounded fallback
//  so a size that never moves or never settles cannot blind the governor). A
//  late resize at the same quality withdraws the settle and purges samples
//  drawn at the stale size.
//
//  Why it stays smooth and quiet:
//  - Shedding is proportional to the overshoot with a per-step cap; recovery is
//    predictive (it moves to the quality whose PREDICTED load is
//    `recoverPredictedLoad`, below the shed trigger), so there is a dead band
//    between the two and a correct model never oscillates.
//  - A user raising the ceiling jumps straight to the predicted-safe quality
//    instead of crawling up from the old value.
//  - GPU samples taken while the compositor is still ramping to a new quality
//    are discarded, so one adjustment is never judged by the previous quality's
//    cost.
//
//  Levers: the governor plans in shaded pixels and hands the plan to an ordered
//  list of levers (`AdaptiveQualityLever`). Only the compositor render quality
//  exists today; see that type for where an instant app-side shading scale
//  would slot in.
//
//  Every threshold lives in `AdaptiveRenderQualityTuning`. They are FIRST GUESSES
//  that have not been tuned on a headset.
//

import QuartzCore

/// The one place for the governor's thresholds. UNTUNED: first guesses from
/// code reading, to be calibrated on a Vision Pro.
struct AdaptiveRenderQualityTuning: Sendable {
    // --- GPU-time path ---

    /// Share of the display frame interval the app's own command buffer may
    /// use. The compositor shares the GPU and the frame has CPU work before the
    /// deadline, so the usable budget is below the full interval
    /// (0.90 x 11.1 ms = 10.0 ms at 90 Hz).
    var gpuBudgetFraction: Double = 0.90
    /// Shed when filtered GPU time exceeds this multiple of the budget.
    var shedLoad: Double = 1.0
    /// Above this multiple of the budget, shed on the short cooldown with the
    /// large step cap.
    var criticalLoad: Double = 1.4
    /// A shed aims for this multiple of the budget, not the budget itself, so
    /// the result lands inside the dead band.
    var shedAimLoad: Double = 0.92
    /// A recovery moves to the quality whose predicted load is this. Below
    /// `shedAimLoad`, so a recovery never lands where a shed would aim and the
    /// two cannot chase each other.
    var recoverPredictedLoad: Double = 0.85
    /// Smallest recovery worth a compositor ramp (except a final move onto the
    /// ceiling), and the size of a probe step taken to measure the cost slope.
    var recoverStep: Float = 0.02
    /// Smallest GPU-path shed step.
    var minShedStep: Float = 0.02
    /// Minimum spacing before a GPU-path recovery. Waived for the climb that
    /// follows the user raising the ceiling.
    var gpuRecoverInterval: CFTimeInterval = 1.0
    /// One recovery may at most multiply the shaded pixels by this. The cost
    /// prediction is a straight line through measured points; this bounds how
    /// far one move trusts its extrapolation (a scene whose cost grows faster
    /// than its pixel count, like Mandelbox's resolution-tied epsilon, then
    /// overshoots by a bounded amount and sheds once).
    var maxRecoverPixelRatio: Double = 3.0
    /// Time-based settle, used only for GPU samples that carry no physical
    /// pixel count (no drawable observations): samples are ignored for this
    /// long after a quality change while the compositor ramps.
    var settleTime: CFTimeInterval = 0.35
    /// The physical size must hold still for this many consecutive frames
    /// before GPU samples at a new quality are accepted. At 90 Hz, 10 frames is
    /// 0.11 s; long enough that a ramp which updates the size every few frames
    /// is not mistaken for settled (UNVERIFIED: the compositor ramp cadence is
    /// undocumented; the probe log's `rampMs` measures it).
    var settleStableFrames: Int = 10
    /// Upper bound on waiting for the size to settle. Samples are accepted
    /// after this long, each tagged with the size it was drawn at, if the size
    /// never holds still (for example gaze-dependent foveation resizing every
    /// frame) or never moves (the new quality maps to the same size). A size
    /// that has not moved is NOT taken as settled any sooner: the compositor's
    /// ramp start delay is undocumented, and old-size samples judged as the
    /// new quality's cost are exactly the error the settle exists to prevent.
    /// A ramp that starts even later than this is caught when the size moves:
    /// the settle is withdrawn and samples at the stale size are purged.
    var maxSettleWait: CFTimeInterval = 1.0
    /// Samples kept by the filter, and how many it needs before it reports.
    var filterWindow: Int = 30
    var filterMinimumSamples: Int = 12
    /// The filter reports this percentile of its window. Above the median so a
    /// scene that misses on a quarter of its frames counts as over budget;
    /// below the maximum so isolated hitches (pipeline compiles) are ignored.
    var filterPercentile: Double = 0.75
    /// Without a measured cost slope, a probe step is predicted with the pixel
    /// ratio capped here. Uncapped, +0.02 at quality 0.05 is a 1.96x pixel jump
    /// and the prediction vetoes recovery for any scene with a
    /// resolution-independent cost; capped, one probe step is allowed and the
    /// two measured points then give the real slope.
    var unmeasuredPixelRatioCap: Double = 1.15
    /// The cost slope is only fitted once the visited operating points span at
    /// least this fraction of the current pixel count. Two points a few percent
    /// apart turn filter noise into a meaningless slope.
    var slopeMinPixelSpan: Double = 0.1
    /// A recovery is sized by the fitted line (instead of the all-per-pixel
    /// bound) only with at least this many operating points...
    var recoverFitMinPoints: Int = 3
    /// ...spanning this fraction of the current pixel count...
    var recoverSlopeMinPixelSpan: Double = 0.25
    /// ...lying within this RMS fraction of the current GPU time of the line...
    var recoverFitMaxResidual: Double = 0.05
    /// ...and with at least this share of the current GPU time per-pixel. A
    /// near-zero slope is where filter noise or a scene change does the most
    /// damage (the line then allows any resolution), and where the bound costs
    /// least (a near-fixed cost climbs geometrically under it anyway).
    var recoverMinPerPixelShare: Double = 0.15
    /// Operating points (pixels, GPU ms) kept for the cost fit.
    var costPointCapacity: Int = 6
    /// If the cost at the current quality moves by more than this fraction
    /// after arriving there, the scene has changed and the cost points
    /// measured on the previous scene are discarded.
    var slopeDriftTolerance: Double = 0.2
    /// With GPU timing live, an FPS-path shed needs the FPS deficit to have
    /// lasted this long, so one slow frame (hitch, pipeline swap) cannot cut
    /// quality while the GPU shows headroom. The smoothed FPS recovers from a
    /// single 200 ms frame in about 0.15 s.
    var fpsDeficitHold: CFTimeInterval = 0.5
    /// A gap this long between `update` calls means the render loop was paused
    /// (headset doffed, layer paused): stale samples are dropped and the
    /// cooldowns restart.
    var presentationGap: CFTimeInterval = 0.5

    // --- FPS path (second shed trigger, and the fallback without GPU timing) ---
    // Authored for a 90 Hz display and scaled by the measured refresh rate.

    /// Display rate the FPS thresholds below were authored against.
    var referenceDisplayHz: Double = 90
    /// Drop quality when smoothed FPS falls below this.
    var lowFPS: Double = 72
    /// Without GPU timing, recover only above this. With GPU timing it is a
    /// required condition for recovery, not a sufficient one.
    var recoverFPS: Double = 84
    /// Below this cadence the app is badly bound, so shed resolution faster.
    var criticalFPS: Double = 50

    // --- Shared ---

    /// Ordinary shed step, and the FPS-path recovery step.
    var step: Float = 0.05
    /// Step (FPS path) or step cap (GPU path) while critically over budget, or
    /// when the shed target comes from a fitted cost slope.
    var criticalStep: Float = 0.10
    /// Minimum spacing between ordinary sheds.
    var adjustInterval: CFTimeInterval = 0.75
    /// Critical sheds react promptly, but still let the compositor's smoothed
    /// transition begin.
    var criticalAdjustInterval: CFTimeInterval = 0.5
    /// FPS-path recovery spacing; deliberately slower than shedding.
    var recoverInterval: CFTimeInterval = 1.5

    /// Frame interval assumed until the display's cadence has been observed.
    var fallbackFrameInterval: CFTimeInterval = 1.0 / 90.0
}

// MARK: - Quality -> physical pixels

/// The compositor's quality -> physical pixel relation, learned online from
/// settled drawables. Points are kept sorted by quality with strictly
/// increasing pixels; a new measurement that contradicts older points replaces
/// them (the newest measurement of the device's mapping wins).
struct QualityPixelMap: Equatable, Sendable {
    struct Point: Equatable, Sendable {
        var quality: Float
        var pixels: Double
        fileprivate var stamp: UInt64
    }

    /// Bounded so the map cannot grow with a long session; the oldest point goes.
    static let capacity = 12
    /// Qualities this close are the same point (the compositor boundary clamp
    /// and the governor's own arithmetic differ by rounding).
    static let sameQuality: Float = 0.002

    private(set) var points: [Point] = []
    private var nextStamp: UInt64 = 0

    /// Two points (necessarily with distinct pixel counts) define the relation.
    var isUsable: Bool { points.count >= 2 }

    /// Adds the point only if it keeps every existing point (no point at the
    /// same quality, pixels strictly between its neighbours). For pairs that
    /// may be stale (`DrawableSettleTracker.Settled.measured == false`).
    mutating func recordIfConsistent(quality: Float, pixels: Double) {
        guard quality.isFinite, quality > 0, pixels.isFinite, pixels > 0 else { return }
        let consistent = points.allSatisfy {
            abs($0.quality - quality) >= Self.sameQuality
                && ($0.quality < quality ? $0.pixels < pixels : $0.pixels > pixels)
        }
        if consistent { record(quality: quality, pixels: pixels) }
    }

    mutating func record(quality: Float, pixels: Double) {
        guard quality.isFinite, quality > 0, pixels.isFinite, pixels > 0 else { return }
        points.removeAll {
            abs($0.quality - quality) < Self.sameQuality
                || ($0.quality < quality && $0.pixels >= pixels)
                || ($0.quality > quality && $0.pixels <= pixels)
        }
        let index = points.firstIndex { $0.quality > quality } ?? points.count
        points.insert(Point(quality: quality, pixels: pixels, stamp: nextStamp), at: index)
        nextStamp &+= 1
        if points.count > Self.capacity,
           let oldest = points.indices.min(by: { points[$0].stamp < points[$1].stamp }) {
            points.remove(at: oldest)
        }
    }

    /// Physical pixels at `quality`. Inside the measured range: linear
    /// interpolation. Outside it the shape is unknown, so the larger of the
    /// straight-line extension and a quality^2 curve through the end point is
    /// used. Over-estimating pixels is the safe side in both directions: a
    /// recovery then stops short and a shed goes slightly further.
    func pixels(at quality: Float) -> Double {
        guard isUsable else { return 0 }
        let q = Double(max(0, quality))
        let first = points[0], second = points[1]
        let last = points[points.count - 1], beforeLast = points[points.count - 2]
        if q <= Double(first.quality) {
            let slope = (second.pixels - first.pixels) / Double(second.quality - first.quality)
            let linear = max(0, first.pixels - slope * (Double(first.quality) - q))
            let quadratic = first.pixels * (q / Double(first.quality)) * (q / Double(first.quality))
            return max(linear, quadratic)
        }
        if q >= Double(last.quality) {
            let slope = (last.pixels - beforeLast.pixels) / Double(last.quality - beforeLast.quality)
            let linear = last.pixels + slope * (q - Double(last.quality))
            let quadratic = last.pixels * (q / Double(last.quality)) * (q / Double(last.quality))
            return max(linear, quadratic)
        }
        let upper = points.firstIndex { Double($0.quality) >= q }!
        let a = points[upper - 1], b = points[upper]
        let t = (q - Double(a.quality)) / Double(b.quality - a.quality)
        return a.pixels + (b.pixels - a.pixels) * t
    }

    /// The quality whose predicted pixel count is `pixels` (inverse of
    /// `pixels(at:)`, which is monotonic). Bisection: this runs only when the
    /// governor decides, a few times a second at most.
    func quality(forPixels pixels: Double) -> Float {
        guard isUsable, pixels.isFinite else { return pixels.isFinite ? 0 : .infinity }
        guard pixels > self.pixels(at: 0) else { return 0 }
        var low: Float = 0
        var high: Float = 1
        while self.pixels(at: high) < pixels, high < 64 { high *= 2 }
        for _ in 0..<40 {
            let mid = (low + high) * 0.5
            if self.pixels(at: mid) < pixels { low = mid } else { high = mid }
        }
        return (low + high) * 0.5
    }
}

// MARK: - Drawable settle detection

/// Watches the physical size of each frame's drawable to tell when the
/// compositor has finished ramping to the requested quality.
///
/// "Settled by stability" needs evidence: the size must have MOVED since the
/// quality change and then held still for `settleStableFrames`. A size that
/// has not moved proves nothing (the compositor may not have started its
/// ramp yet; its start delay is undocumented), so such a change is accepted
/// only through the `maxSettleWait` bound, it never sets the measured ramp
/// time, and its (quality, old size) pair is reported as unmeasured: the map
/// may add it only where it contradicts no measured point. If the size moves again
/// after a settle was reported at the same quality (a ramp that started after
/// `maxSettleWait`, or a second ramp phase), the settle is withdrawn and the
/// new settled size is reported, so the map and the GPU filter end up
/// describing the size the quality really produces.
struct DrawableSettleTracker: Sendable {
    /// Quality applied to the layer for the frames being observed.
    private(set) var quality: Float?
    /// Physical pixels of the most recent frame.
    private(set) var pixels: Int?
    /// Consecutive frames the physical size has held at `pixels`.
    private(set) var stableFrames = 0
    /// Seconds from the last quality change until the size settled (the
    /// measured compositor ramp), or nil until one has been measured. Only
    /// set by a settle where the size actually moved.
    private(set) var lastRampSeconds: CFTimeInterval?
    private var qualityChangedAt: CFTimeInterval = 0
    /// Start of the `maxSettleWait` bound: the quality change, restarted when
    /// a settle is withdrawn or a ramp starts after the bound had run out, so
    /// a late ramp is not accepted mid-way through by the expired bound.
    private var settleWaitStart: CFTimeInterval = 0
    private var lastPixelChangeAt: CFTimeInterval = 0
    /// The size has changed since the last quality change. Every such change
    /// also resets `stableFrames`, so the stable run this gates always starts
    /// after the quality change: a long run at the old size never counts.
    private var sizeMovedSinceChange = false
    private var reportedSettled = false

    /// A settled drawable: the quality and the physical pixels it settled at.
    struct Settled: Equatable, Sendable {
        var quality: Float
        var pixels: Int
        /// True when the size moved after the quality change and then held
        /// (settled by stability). False when the `maxSettleWait` bound ran
        /// out with the size unmoved: either the quality maps to the same size
        /// or the compositor has not started its ramp yet.
        var measured: Bool
    }

    /// Records one frame. Returns the settled drawable the first frame the
    /// size is known to have settled at this quality (or the bound ran out
    /// with it unmoved), and again if it later settles at a different size
    /// for the same quality.
    mutating func observe(quality: Float, pixels: Int, now: CFTimeInterval,
                          tuning: AdaptiveRenderQualityTuning) -> Settled? {
        if self.quality.map({ abs($0 - quality) > 0.0005 }) ?? true {
            self.quality = quality
            qualityChangedAt = now
            settleWaitStart = now
            sizeMovedSinceChange = false
            reportedSettled = false
        }
        if pixels != self.pixels {
            // The very first frame is not a move: there is no earlier size.
            if self.pixels != nil {
                let lateRampStart = !sizeMovedSinceChange && now - settleWaitStart >= tuning.maxSettleWait
                if reportedSettled || lateRampStart { settleWaitStart = now }
                sizeMovedSinceChange = true
                // A settle already reported at this quality described another
                // size: withdraw it so the size it settles at now is reported.
                reportedSettled = false
            }
            self.pixels = pixels
            stableFrames = 0
            lastPixelChangeAt = now
        } else {
            stableFrames += 1
        }
        guard !reportedSettled else { return nil }
        if settledByStability(tuning: tuning) {
            reportedSettled = true
            lastRampSeconds = lastPixelChangeAt - qualityChangedAt
            return Settled(quality: quality, pixels: pixels, measured: true)
        }
        if !sizeMovedSinceChange, now - settleWaitStart >= tuning.maxSettleWait {
            // Reported (so a later move withdraws it and restarts the bound),
            // but not as a measurement.
            reportedSettled = true
            return Settled(quality: quality, pixels: pixels, measured: false)
        }
        return nil
    }

    /// The size moved after the quality change and then held still.
    func settledByStability(tuning: AdaptiveRenderQualityTuning) -> Bool {
        sizeMovedSinceChange && stableFrames >= max(1, tuning.settleStableFrames)
    }

    func isSettled(now: CFTimeInterval, tuning: AdaptiveRenderQualityTuning) -> Bool {
        guard quality != nil else { return false }
        return settledByStability(tuning: tuning) || now - settleWaitStart >= tuning.maxSettleWait
    }

    /// Whether a GPU sample drawn at `samplePixels` describes the settled
    /// drawable. Once settled by stability only frames at the settled size
    /// count (frames from before the ramp, delivered late, are dropped).
    func accepts(samplePixels: Int, now: CFTimeInterval, tuning: AdaptiveRenderQualityTuning) -> Bool {
        guard isSettled(now: now, tuning: tuning) else { return false }
        return settledByStability(tuning: tuning) ? samplePixels == pixels : true
    }
}

// MARK: - Levers

/// A control the governor can move to trade shaded pixels for GPU time. The
/// law plans in pixels (`PixelRequest`); levers turn the plan into settings.
/// `AdaptiveQualityLever.order` is the order they move when shedding; recovery
/// walks it backwards, so the first lever to give up pixels is the last to get
/// them back.
///
/// Only the compositor render quality exists today. An app-side shading scale
/// (the input scale of an in-app upscaler) would be inserted FIRST: it applies
/// on the next frame with no compositor ramp and no settle wait, so it can
/// absorb an overload at once while render quality follows on its slower ramp.
/// Adding it means a case here, a pixel factor (scale^2), and its own state in
/// the controller; the law and the tests of the pixel plan do not change.
enum AdaptiveQualityLever: CaseIterable, Sendable {
    /// `layerRenderer.renderQuality`: ramped by the compositor, so moves are
    /// step-capped and judged only after `DrawableSettleTracker` settles.
    case renderQuality

    static let order: [AdaptiveQualityLever] = [.renderQuality]
}

/// What the control law asks for, in shaded pixels (the model's unit), so it
/// does not depend on which lever delivers it.
struct PixelRequest: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        /// Cost-model shed. `critical` or `measured` (the target came from a
        /// fitted cost slope): larger step cap.
        case shed(critical: Bool, measured: Bool)
        /// Cost-model recovery.
        case recover
        /// FPS-path step (no cost model), already sized by the law; levers
        /// deliver it without their own caps.
        case exact
    }
    var kind: Kind
    var pixels: Double
}

/// Converts between quality and pixels relative to the current measured point.
/// With a usable `QualityPixelMap` the map's shape is used; otherwise the
/// quality^2 law. Unmeasured pixels are proxied by quality^2.
struct QualityPixelModel {
    let quality: Float
    /// Physical pixels at `quality` (measured), or quality^2 (proxy).
    let pixels: Double
    let measured: Bool
    let map: QualityPixelMap

    init(quality: Float, pixels: Double?, map: QualityPixelMap) {
        self.quality = quality
        if let pixels, pixels.isFinite, pixels > 0 {
            self.pixels = pixels
            measured = true
            self.map = map
        } else {
            self.pixels = Double(quality) * Double(quality)
            measured = false
            // The map is in physical pixels; it cannot shape a proxy.
            self.map = QualityPixelMap()
        }
    }

    private var mapAnchor: Double? {
        guard map.isUsable else { return nil }
        let anchor = map.pixels(at: quality)
        return anchor > 0 ? anchor : nil
    }

    func pixels(at target: Float) -> Double {
        if let anchor = mapAnchor { return pixels * map.pixels(at: target) / anchor }
        let ratio = Double(target) / Double(quality)
        return pixels * ratio * ratio
    }

    func quality(forPixels target: Double) -> Float {
        let target = max(0, target)
        if let anchor = mapAnchor { return map.quality(forPixels: target * anchor / pixels) }
        return quality * Float((target / pixels).squareRoot())
    }

    /// A cost point's pixels in this model's unit, or nil if it was measured
    /// in the other unit.
    func pixels(of point: AdaptiveRenderQualityLaw.CostPoint) -> Double? {
        if measured { return point.pixels }
        return point.pixels == nil ? Double(point.quality) * Double(point.quality) : nil
    }
}

extension AdaptiveQualityLever {
    /// The render quality that delivers `request`, or nil to hold.
    static func renderQuality(for request: PixelRequest, model: QualityPixelModel,
                              input: AdaptiveRenderQualityLaw.Input,
                              tuning: AdaptiveRenderQualityTuning) -> Float? {
        let quality = input.quality
        let wanted = model.quality(forPixels: request.pixels)
        guard wanted.isFinite || request.kind == .recover else { return nil }
        switch request.kind {
        case .exact:
            let next = min(input.ceiling, max(input.hardFloor, wanted))
            return abs(next - quality) > 1e-6 ? next : nil
        case .shed(let critical, let measured):
            // Proportional, but capped per step: the compositor ramp makes a
            // large cut visible, and a wrong model must not take the image to
            // the floor in one move. A target from a fitted slope has been
            // checked against real costs, so it may take the larger step.
            let cap = critical || measured ? tuning.criticalStep : tuning.step
            var down = min(max(quality - wanted, tuning.minShedStep), cap)
            if !critical, quality <= input.preferredFloor { down *= 0.5 }
            let next = max(input.hardFloor, quality - down)
            return next < quality ? next : nil
        case .recover:
            let next = min(input.ceiling, wanted.isFinite ? wanted : input.ceiling)
            // Tiny moves are not worth a ramp, except the final one onto the ceiling.
            let reachesCeiling = next >= input.ceiling - 1e-5
            guard reachesCeiling || next - quality >= tuning.recoverStep - 1e-4 else { return nil }
            return next > quality + 1e-6 ? next : nil
        }
    }
}

// MARK: - Control law

/// The governor's control law: a pure function of its inputs.
enum AdaptiveRenderQualityLaw {
    struct Input {
        /// Quality currently applied, already clamped into `hardFloor...ceiling`.
        var quality: Float
        var ceiling: Float
        var hardFloor: Float
        /// Soft floor: at or below it, ordinary sheds run at half speed.
        var preferredFloor: Float
        /// Filtered GPU frame time at `quality`, or nil when there is none yet.
        var gpuMs: Double?
        /// True once this device has delivered GPU timing, even if `gpuMs` is
        /// nil (filter refilling after a change, loading frames, a pause).
        /// Blocks the blind FPS recovery.
        var gpuTimingLive: Bool
        /// Display frame interval in seconds.
        var frameInterval: CFTimeInterval
        var smoothedFPS: Double
        /// Seconds since the last adjustment.
        var elapsed: CFTimeInterval
        /// How long smoothed FPS has been continuously below the low-FPS
        /// threshold. Only consulted while `gpuTimingLive`.
        var fpsDeficitDuration: CFTimeInterval = .infinity
        /// Filtered GPU times measured at other qualities on this scene, used
        /// to separate fixed cost from per-pixel cost.
        var costPoints: [CostPoint] = []
        /// Physical pixels (all eyes) of the frames behind `gpuMs`; nil when
        /// unmeasured (then quality^2 stands in for pixels).
        var pixels: Double? = nil
        /// Learned quality -> physical pixel relation.
        var pixelMap = QualityPixelMap()
        /// The user raised the ceiling and the climb toward it is still under
        /// way: recovery skips its cooldown.
        var recoverCooldownWaived = false
    }

    /// One visited operating point: the filtered GPU time at a quality.
    struct CostPoint: Equatable, Sendable {
        var quality: Float
        /// Physical pixels, or nil if they were not measured.
        var pixels: Double?
        var gpuMs: Double
    }

    /// GPU budget in milliseconds for a display frame interval.
    static func gpuBudgetMs(frameInterval: CFTimeInterval, tuning: AdaptiveRenderQualityTuning) -> Double {
        let interval = frameInterval.isFinite && frameInterval > 0 ? frameInterval : tuning.fallbackFrameInterval
        return interval * 1000.0 * tuning.gpuBudgetFraction
    }

    /// Least-squares line through the current point and `points` (model unit).
    struct CostFit {
        /// Unclamped fitted GPU ms per pixel.
        var slope: Double
        /// Points behind the fit, the current one included.
        var count: Int
        /// Pixel span of the points as a fraction of the current pixel count.
        var span: Double
        /// RMS distance of the points from the line, as a fraction of `gpuMs`.
        var residual: Double
    }

    static func costFit(model: QualityPixelModel, gpuMs: Double, points: [CostPoint]) -> CostFit? {
        var xs = [model.pixels]
        var ys = [gpuMs]
        for point in points where point.gpuMs.isFinite && point.gpuMs > 0 {
            guard let x = model.pixels(of: point), x.isFinite, x > 0 else { continue }
            xs.append(x)
            ys.append(point.gpuMs)
        }
        guard xs.count >= 2, let lo = xs.min(), let hi = xs.max(), model.pixels > 0, gpuMs > 0 else { return nil }
        let meanX = xs.reduce(0, +) / Double(xs.count)
        let meanY = ys.reduce(0, +) / Double(ys.count)
        var covariance = 0.0
        var variance = 0.0
        for (x, y) in zip(xs, ys) {
            covariance += (x - meanX) * (y - meanY)
            variance += (x - meanX) * (x - meanX)
        }
        guard variance > 0 else { return nil }
        let slope = covariance / variance
        var squares = 0.0
        for (x, y) in zip(xs, ys) {
            let error = y - (meanY + slope * (x - meanX))
            squares += error * error
        }
        return CostFit(slope: slope, count: xs.count, span: (hi - lo) / model.pixels,
                       residual: (squares / Double(xs.count)).squareRoot() / gpuMs)
    }

    /// GPU ms per pixel (model unit), least-squares fitted through the current
    /// point and `points`, clamped between 0 (all fixed cost) and
    /// `gpuMs / pixels` (no fixed cost). Nil until the points span
    /// `slopeMinPixelSpan` of the current pixel count. Good enough to shape a
    /// shed (an under-estimated slope only sheds further) and to stop probing,
    /// not to size a recovery: see `recoverySlope`.
    static func costSlope(model: QualityPixelModel, gpuMs: Double, points: [CostPoint],
                          tuning: AdaptiveRenderQualityTuning) -> Double? {
        guard let fit = costFit(model: model, gpuMs: gpuMs, points: points),
              fit.span >= tuning.slopeMinPixelSpan else { return nil }
        return min(max(fit.slope, 0), gpuMs / model.pixels)
    }

    /// The fitted slope, only when it is trustworthy enough to size a
    /// recovery past the all-per-pixel bound; nil otherwise. A recovery sized
    /// by the line moves to `pixels + (aim - gpuMs) / slope`, so an
    /// UNDER-estimated slope overshoots, and a slope near 0 (two noisy points,
    /// or cost points from a different scene) would allow the full
    /// `maxRecoverPixelRatio` with no cost check at all. Trusted only with
    /// `recoverFitMinPoints` points spanning `recoverSlopeMinPixelSpan`, lying
    /// within `recoverFitMaxResidual` of the line, and with a per-pixel share
    /// of the current cost of at least `recoverMinPerPixelShare`.
    static func recoverySlope(model: QualityPixelModel, gpuMs: Double, points: [CostPoint],
                              tuning: AdaptiveRenderQualityTuning) -> Double? {
        guard let fit = costFit(model: model, gpuMs: gpuMs, points: points),
              fit.count >= tuning.recoverFitMinPoints,
              fit.span >= tuning.recoverSlopeMinPixelSpan,
              fit.residual <= tuning.recoverFitMaxResidual else { return nil }
        let slope = min(fit.slope, gpuMs / model.pixels)
        guard slope * model.pixels >= tuning.recoverMinPerPixelShare * gpuMs else { return nil }
        return slope
    }

    /// Predicted GPU time at `target` pixels from the cost measured at the
    /// model's current point. With a fitted slope: a line through the current
    /// point. Without one: all per-pixel with the ratio capped at
    /// `unmeasuredPixelRatioCap` (used only to decide a probe step).
    static func predictedGPUMs(atPixels target: Double, model: QualityPixelModel, gpuMs: Double,
                               slope: Double?, tuning: AdaptiveRenderQualityTuning) -> Double {
        if let slope { return gpuMs + slope * (target - model.pixels) }
        return gpuMs * min(target / model.pixels, max(1, tuning.unmeasuredPixelRatioCap))
    }

    /// The pixel-space plan for this frame, or nil to hold.
    static func request(_ input: Input, tuning: AdaptiveRenderQualityTuning) -> PixelRequest? {
        let quality = input.quality
        guard quality > 0, input.elapsed.isFinite else { return nil }
        let model = QualityPixelModel(quality: quality, pixels: input.pixels, map: input.pixelMap)
        let interval = input.frameInterval.isFinite && input.frameInterval > 0
            ? input.frameInterval : tuning.fallbackFrameInterval
        let fpsScale = (1.0 / interval) / tuning.referenceDisplayHz
        let fps: Double? = input.smoothedFPS.isFinite && input.smoothedFPS > 1 ? input.smoothedFPS : nil
        let budget = gpuBudgetMs(frameInterval: interval, tuning: tuning)
        let gpuMs: Double? = input.gpuMs.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        let load = gpuMs.map { $0 / budget }
        let slope = gpuMs.flatMap { costSlope(model: model, gpuMs: $0, points: input.costPoints, tuning: tuning) }
        let elapsed = max(0, input.elapsed)

        if quality > input.hardFloor {
            if let gpuMs, let load, load > tuning.shedLoad {
                let critical = load > tuning.criticalLoad
                guard elapsed >= (critical ? tuning.criticalAdjustInterval : tuning.adjustInterval) else { return nil }
                let aim = tuning.shedAimLoad * budget
                // Through the measured point along the fitted line; without a
                // slope, every ms is taken as per-pixel. A fixed cost makes
                // the latter under-correct, which the next shed picks up.
                let fitted = slope.flatMap { $0 > 0 ? model.pixels - (gpuMs - aim) / $0 : nil }
                let target = fitted ?? model.pixels * aim / gpuMs
                return PixelRequest(kind: .shed(critical: critical, measured: fitted != nil), pixels: max(0, target))
            }
            // With GPU timing live the FPS triggers must persist: a single slow
            // frame drags the smoothed FPS under both thresholds for a moment.
            let fpsDeficitHeld = !input.gpuTimingLive || input.fpsDeficitDuration >= tuning.fpsDeficitHold
            if let fps, fpsDeficitHeld, fps < tuning.criticalFPS * fpsScale {
                guard elapsed >= tuning.criticalAdjustInterval else { return nil }
                let next = max(input.hardFloor, quality - tuning.criticalStep)
                return PixelRequest(kind: .exact, pixels: model.pixels(at: next))
            }
            if let fps, fpsDeficitHeld, fps < tuning.lowFPS * fpsScale {
                guard elapsed >= tuning.adjustInterval else { return nil }
                // Below an authored quality preference, continue shedding load at
                // half speed. Smoothness wins, but the hint still has weight.
                let down = quality <= input.preferredFloor ? tuning.step * 0.5 : tuning.step
                return PixelRequest(kind: .exact, pixels: model.pixels(at: max(input.hardFloor, quality - down)))
            }
        }

        guard quality < input.ceiling, let fps, fps > tuning.recoverFPS * fpsScale else { return nil }
        if let load {
            guard load <= tuning.shedLoad,
                  input.recoverCooldownWaived || elapsed >= tuning.gpuRecoverInterval,
                  let gpuMs else { return nil }
            let aim = tuning.recoverPredictedLoad * budget
            // Treating every ms as per-pixel is an upper bound on how fast cost
            // grows (a fixed cost only slows it), so this target is safe for
            // any cost that is linear in pixels, whatever its split. A mostly
            // fixed-cost scene still climbs geometrically (x aim/gpuMs per
            // recovery) under it.
            var target = model.pixels * aim / gpuMs
            if let trusted = gpuMs < aim
                ? recoverySlope(model: model, gpuMs: gpuMs, points: input.costPoints, tuning: tuning) : nil {
                // A well-measured line through the current point goes further.
                target = max(target, model.pixels + (aim - gpuMs) / trusted)
            }
            target = min(target, model.pixels * max(1, tuning.maxRecoverPixelRatio))
            let request = PixelRequest(kind: .recover, pixels: target)
            if AdaptiveQualityLever.renderQuality(for: request, model: model, input: input, tuning: tuning) != nil {
                return request
            }
            // Too small a move to be worth a ramp. Without a measured slope, one
            // probe step (predicted with the capped ratio) measures it. Any
            // fitted slope stops probing, trusted for recovery or not: once two
            // points show the cost, re-probing them would hunt.
            guard slope == nil else { return nil }
            let probe = min(input.ceiling, quality + tuning.recoverStep)
            let probePixels = model.pixels(at: probe)
            let predicted = predictedGPUMs(atPixels: probePixels, model: model, gpuMs: gpuMs,
                                           slope: nil, tuning: tuning)
            return predicted < aim ? PixelRequest(kind: .exact, pixels: probePixels) : nil
        }
        // This device has never delivered GPU timing: the original FPS-only recovery.
        guard !input.gpuTimingLive, input.recoverCooldownWaived || elapsed >= tuning.recoverInterval else { return nil }
        return PixelRequest(kind: .exact, pixels: model.pixels(at: min(input.ceiling, quality + tuning.step)))
    }

    /// Returns the new render quality, or nil to hold. The pixel plan from
    /// `request`, delivered by the levers in `AdaptiveQualityLever.order`.
    static func nextQuality(_ input: Input, tuning: AdaptiveRenderQualityTuning) -> Float? {
        guard let request = request(input, tuning: tuning) else { return nil }
        let model = QualityPixelModel(quality: input.quality, pixels: input.pixels, map: input.pixelMap)
        var next: Float?
        let levers = request.kind == .recover ? AdaptiveQualityLever.order.reversed() : AdaptiveQualityLever.order
        for lever in levers {
            switch lever {
            case .renderQuality:
                next = AdaptiveQualityLever.renderQuality(for: request, model: model, input: input, tuning: tuning)
            }
        }
        return next
    }

    /// The `percentile` (0...1) of `samples`, or nil when empty.
    static func percentile(_ samples: [Double], _ percentile: Double) -> Double? {
        guard !samples.isEmpty else { return nil }
        let sorted = samples.sorted()
        let position = min(1, max(0, percentile)) * Double(sorted.count - 1)
        return sorted[Int(position.rounded())]
    }
}

/// Estimates the display's frame interval from compositor presentation-time
/// deltas (CompositorServices reports no refresh rate). Presented frames land
/// on whole multiples of the interval, so the shortest steady delta is it.
struct DisplayFrameIntervalEstimator {
    /// Plausible display intervals (144 Hz ... 85 Hz); anything else is a
    /// repeated or dropped frame. The slow end stops at 85 Hz so that missing
    /// every other vsync on a 120 Hz display (a steady 1/60 s) is never read
    /// as a 60 Hz display; visionOS displays run at 90, 96, 100 or 120 Hz.
    static let plausible: ClosedRange<CFTimeInterval> = (1.0 / 144.0)...(1.0 / 85.0)
    /// The first estimate needs this many consecutive deltas at one cadence.
    static let initialConfirmFrames = 4
    /// Deltas within this ratio of the estimate are the same cadence.
    static let tolerance = 0.03
    /// A slower cadence is adopted only after this many consecutive frames at
    /// it, and only if it is under 1.3x the estimate, so missing every other
    /// vsync (2x) is never mistaken for a slower display.
    static let slowerConfirmFrames = 120
    static let slowerMaxRatio = 1.3

    private(set) var interval: CFTimeInterval?
    private var candidate: CFTimeInterval?
    private var candidateCount = 0
    private var slowerCount = 0
    private var slowerMin = CFTimeInterval.infinity

    mutating func observe(delta: CFTimeInterval) {
        guard delta.isFinite, Self.plausible.contains(delta) else {
            if interval == nil { candidate = nil; candidateCount = 0 }
            return
        }
        guard let current = interval else {
            if let seen = candidate, abs(delta - seen) <= seen * Self.tolerance {
                candidate = min(seen, delta)
                candidateCount += 1
            } else {
                candidate = delta
                candidateCount = 1
            }
            if candidateCount >= Self.initialConfirmFrames {
                interval = candidate
                candidate = nil
                candidateCount = 0
            }
            return
        }
        if delta < current * (1 - Self.tolerance) {
            interval = delta
            slowerCount = 0
            slowerMin = .infinity
        } else if delta > current * (1 + Self.tolerance), delta < current * Self.slowerMaxRatio {
            slowerCount += 1
            slowerMin = min(slowerMin, delta)
            if slowerCount >= Self.slowerConfirmFrames {
                interval = slowerMin
                slowerCount = 0
                slowerMin = .infinity
            }
        } else {
            slowerCount = 0
            slowerMin = .infinity
        }
    }
}

/// Governor state worth logging (probe records, perf log).
struct AdaptiveRenderQualityDiagnostics: Codable, Equatable, Sendable {
    /// Filtered GPU frame time at the current quality.
    var filteredGPUMs: Double?
    /// Physical pixels behind `filteredGPUMs`.
    var filteredPixels: Double?
    /// Fitted marginal cost, GPU ms per physical megapixel.
    var gpuMsPerMegapixel: Double?
    /// GPU samples are currently accepted (drawable settled).
    var settled: Bool
    /// Last measured compositor ramp: quality change -> size settled, start
    /// delay included. Only from a change where the size actually moved.
    var lastRampMs: Double?
    /// Points in the learned quality -> pixels map.
    var pixelMapPoints: Int
}

/// Stateful — store one instance per renderer and call `update` once per frame.
/// Not thread-safe on its own; the visionOS `Renderer` actor serializes access.
struct AdaptiveRenderQualityController {
    var tuning = AdaptiveRenderQualityTuning()

    private struct GPUSample {
        var ms: Double
        var pixels: Int?
    }

    /// Effective quality currently applied; `nil` until the first frame seeds it
    /// from the ceiling.
    private var effective: Float?
    private var lastAdjust: CFTimeInterval = 0
    private var lastCeiling: Float?
    /// Set when the user raises the ceiling; recoveries skip their cooldown
    /// until the climb ends (see `update`).
    private var recoverCooldownWaived = false
    private var gpuSamples: [GPUSample] = []
    private var gpuSampleCursor = 0
    /// Latched by the first GPU sample: this device reports GPU timing.
    private var hasGPUTiming = false
    private var lastUpdateTime: CFTimeInterval?
    private var fpsDeficitSince: CFTimeInterval?
    /// Operating points visited on the current scene (for the cost fit).
    private var costPoints: [AdaptiveRenderQualityLaw.CostPoint] = []
    /// First filtered GPU time seen at the current quality.
    private var arrivalGPUMs: Double?
    /// Scene-load generation of the most recent GPU sample.
    private var lastSceneGeneration: UInt64?
    /// Physical-size settle detection, fed by `observeDrawable`.
    private(set) var settle = DrawableSettleTracker()
    /// Learned quality -> physical pixels relation, fed by `observeDrawable`.
    private(set) var pixelMap = QualityPixelMap()

    /// Filtered GPU frame time the next decision will use (diagnostics/tests).
    var filteredGPUMs: Double? {
        guard gpuSamples.count >= max(1, tuning.filterMinimumSamples) else { return nil }
        return AdaptiveRenderQualityLaw.percentile(gpuSamples.map(\.ms), tuning.filterPercentile)
    }

    /// Median physical pixel count of the filtered window, or nil when the
    /// samples carry none.
    var filteredPixels: Double? {
        let pixels = gpuSamples.compactMap(\.pixels)
        guard !pixels.isEmpty, pixels.count == gpuSamples.count else { return nil }
        return AdaptiveRenderQualityLaw.percentile(pixels.map(Double.init), 0.5)
    }

    func diagnostics(now: CFTimeInterval) -> AdaptiveRenderQualityDiagnostics {
        let measured = filteredGPUMs
        let pixels = filteredPixels
        var perMegapixel: Double?
        if let measured, let pixels, let effective {
            let model = QualityPixelModel(quality: effective, pixels: pixels, map: pixelMap)
            perMegapixel = AdaptiveRenderQualityLaw.costSlope(
                model: model, gpuMs: measured, points: costPoints, tuning: tuning).map { $0 * 1_000_000 }
        }
        return AdaptiveRenderQualityDiagnostics(
            filteredGPUMs: measured,
            filteredPixels: pixels,
            gpuMsPerMegapixel: perMegapixel,
            settled: settle.isSettled(now: now, tuning: tuning),
            lastRampMs: settle.lastRampSeconds.map { $0 * 1000 },
            pixelMapPoints: pixelMap.points.count
        )
    }

    /// Feed each frame's drawable as it is acquired: the quality applied to
    /// the layer for that frame and its physical pixel count (all eyes). Drives
    /// the settle detection and teaches the quality -> pixels map. Runs whether
    /// or not the governor is enabled, so manual slider moves teach it too.
    mutating func observeDrawable(physicalPixels: Int, renderQuality: Float, now: CFTimeInterval) {
        guard physicalPixels > 0, renderQuality.isFinite, now.isFinite else { return }
        if let point = settle.observe(quality: renderQuality, pixels: physicalPixels, now: now, tuning: tuning) {
            if point.measured {
                pixelMap.record(quality: point.quality, pixels: Double(point.pixels))
            } else {
                // Possibly the previous quality's size: it may fill a gap (the
                // first quality of a session, which never resizes) but must not
                // displace a measured point.
                pixelMap.recordIfConsistent(quality: point.quality, pixels: Double(point.pixels))
            }
            discardGPUSamples(drawnAt: { $0 != point.pixels })
        } else if !gpuSamples.isEmpty, !settle.isSettled(now: now, tuning: tuning) {
            // Normally the filter is empty while unsettled (it restarts on every
            // quality change and accepts nothing until the settle). Samples here
            // were accepted at a size the compositor has since moved away from
            // at the same quality (a ramp that started after `maxSettleWait`, or
            // a second phase): they are not this quality's cost.
            discardGPUSamples(drawnAt: { _ in true })
        }
    }

    /// Drops the pixel-tagged GPU samples matching `stale`. If any go, the
    /// cost at the current quality is being re-measured, so its arrival
    /// reference (the scene-change detector's baseline) restarts too.
    private mutating func discardGPUSamples(drawnAt stale: (Int) -> Bool) {
        let before = gpuSamples.count
        gpuSamples.removeAll { $0.pixels.map(stale) ?? false }
        guard gpuSamples.count != before else { return }
        // Back to append mode (count < window); ring order is irrelevant to
        // the percentile filter.
        gpuSampleCursor = 0
        arrivalGPUMs = nil
    }

    /// Feed one completed frame's GPU time.
    /// - Parameters:
    ///   - ms: `gpuEndTime - gpuStartTime` in milliseconds; nil/invalid is ignored.
    ///   - renderQuality: the quality requested when that frame was encoded.
    ///     Frames encoded at another quality than the current one are dropped.
    ///   - physicalPixels: the frame's physical pixel count (all eyes). With
    ///     drawable observations the sample must match the settled size; without
    ///     either, the time-based `settleTime` applies.
    ///   - now: the same monotonic clock `update` receives.
    ///   - transient: the frame was drawn by a fallback pipeline while the exact
    ///     one compiles. It proves GPU timing exists but is not steady-state cost.
    ///   - sceneGeneration: the scene-load generation the frame was drawn for
    ///     (`RenderSettings.sceneLoadGeneration`). A new generation forgets
    ///     everything measured on the previous scene (`forgetSceneCosts`).
    mutating func recordGPUFrame(ms: Double?, renderQuality: Float?, physicalPixels: Int? = nil,
                                 now: CFTimeInterval, transient: Bool = false,
                                 sceneGeneration: UInt64? = nil) {
        guard let ms, ms.isFinite, ms > 0, now.isFinite else { return }
        hasGPUTiming = true
        // Frames complete in submission order, so the first frame of a new
        // scene arrives after every frame of the old one. Checked before the
        // transient/quality guards: a fallback-pipeline frame of the new scene
        // already proves the old scene's costs are stale.
        if let sceneGeneration {
            if let seen = lastSceneGeneration, seen != sceneGeneration { forgetSceneCosts() }
            lastSceneGeneration = sceneGeneration
        }
        guard !transient, let effective, let renderQuality, abs(renderQuality - effective) < 0.0005 else { return }
        let pixels = physicalPixels.flatMap { $0 > 0 ? $0 : nil }
        if let pixels, settle.quality != nil {
            guard settle.accepts(samplePixels: pixels, now: now, tuning: tuning) else { return }
        } else {
            guard now - lastAdjust >= tuning.settleTime else { return }
        }
        let sample = GPUSample(ms: ms, pixels: pixels)
        let window = max(1, tuning.filterWindow)
        if gpuSamples.count < window {
            gpuSamples.append(sample)
        } else {
            gpuSampleCursor %= window
            gpuSamples[gpuSampleCursor] = sample
            gpuSampleCursor += 1
        }
    }

    /// Forget collected GPU samples (scene load / loading frames), so a stale or
    /// hitch-polluted window never drives a decision.
    mutating func resetGPUSamples() {
        gpuSamples.removeAll(keepingCapacity: true)
        gpuSampleCursor = 0
    }

    /// Call for frames that present no scene (loading frames): drops the
    /// samples and what was measured on the scene, and restarts the cooldowns,
    /// so nothing is decided from a smoothed FPS that is not being updated or
    /// from costs of a scene (or pipeline) that is being replaced.
    mutating func holdForNonSceneFrame(now: CFTimeInterval) {
        forgetSceneCosts()
        fpsDeficitSince = nil
        if now.isFinite { lastAdjust = now }
    }

    /// Forgets everything measured on the current scene: the filter, the cost
    /// points behind the fitted slope, and the arrival reference. The cost
    /// points describe one scene's fixed vs per-pixel split; carried into a
    /// scene with another split they fit a wrong (often flat or negative)
    /// slope, and the drift check against `arrivalGPUMs` cannot catch a new
    /// scene whose cost at this quality happens to be similar. The quality ->
    /// pixels map is kept: it describes the compositor, not the scene.
    private mutating func forgetSceneCosts() {
        resetGPUSamples()
        costPoints.removeAll()
        arrivalGPUMs = nil
    }

    /// Bookkeeping for any change of the applied quality (governor move or a
    /// ceiling cut): remember the cost where it was, restart the filter and
    /// the cooldowns.
    private mutating func noteQualityChange(from quality: Float, now: CFTimeInterval) {
        if let measured = filteredGPUMs {
            let point = AdaptiveRenderQualityLaw.CostPoint(quality: quality, pixels: filteredPixels, gpuMs: measured)
            costPoints.removeAll { abs($0.quality - quality) < QualityPixelMap.sameQuality }
            costPoints.append(point)
            if costPoints.count > max(1, tuning.costPointCapacity) { costPoints.removeFirst() }
        }
        arrivalGPUMs = nil
        resetGPUSamples()
        if now.isFinite { lastAdjust = now }
    }

    /// Returns the render quality to apply this frame.
    /// - Parameters:
    ///   - smoothedFPS: the renderer's smoothed frame rate (prior-frame value is fine).
    ///   - ceiling: the user's Render Quality slider (the maximum allowed).
    ///   - sceneFloor: the loaded scene's preferred quality floor (a high/ultra
    ///     scene lifts this so it resists downscaling). Sustained load may move
    ///     below it; only the global minimum is hard.
    ///   - now: a monotonic timestamp (`CACurrentMediaTime()`).
    ///   - enabled: the user's auto-adjust toggle.
    ///   - frameInterval: the display's frame interval in seconds; nil uses
    ///     `tuning.fallbackFrameInterval`.
    mutating func update(
        smoothedFPS: Double,
        ceiling: Float,
        sceneFloor: Float,
        now: CFTimeInterval,
        enabled: Bool,
        frameInterval: CFTimeInterval? = nil
    ) -> Float {
        let ceiling = QualityConfig.clampedVisionRenderQuality(ceiling)
        let hardFloor = QualityConfig.visionMinRenderQuality
        // A scene's authored target is a soft preference. It slows further
        // downscaling once reached, but must never trap a heavy scene at a
        // visibly stuttering cadence.
        let preferredFloor = min(
            ceiling,
            QualityConfig.clampedVisionRenderQuality(sceneFloor, fallback: hardFloor)
        )
        defer { lastCeiling = ceiling }

        // Disabled → pass the ceiling through and re-seed, so re-enabling starts
        // from the user's current setting rather than a stale effective value.
        guard enabled else {
            if effective != ceiling { resetGPUSamples() }
            effective = ceiling
            return ceiling
        }

        // A raised ceiling skips the recovery cooldown, so the governor jumps to
        // the predicted-safe quality as soon as its window is valid.
        if let lastCeiling, ceiling > lastCeiling + 0.0005 { recoverCooldownWaived = true }

        // Seed from the ceiling, then clamp into [hardFloor, ceiling] every frame so a
        // slider move is honored immediately (the user can always cap quality).
        var quality = min(effective ?? ceiling, ceiling)
        quality = max(quality.isFinite ? quality : ceiling, hardFloor)
        if quality != effective {
            // A ceiling cut is an adjustment like any other: the ramp it starts
            // must not be judged by samples from before it, and the cooldowns
            // restart from it.
            if let effective { noteQualityChange(from: effective, now: now) } else { resetGPUSamples() }
        }

        if now.isFinite {
            // First frame after a pause: the samples and the smoothed FPS
            // describe the time before it. (Without GPU timing the original
            // FPS-only law is left exactly as it was.)
            if hasGPUTiming, let last = lastUpdateTime, now - last > tuning.presentationGap {
                holdForNonSceneFrame(now: now)
            }
            lastUpdateTime = now
            let fpsScale = (1.0 / (frameInterval ?? tuning.fallbackFrameInterval)) / tuning.referenceDisplayHz
            if smoothedFPS.isFinite, smoothedFPS > 1, fpsScale.isFinite,
               smoothedFPS < tuning.lowFPS * fpsScale {
                if fpsDeficitSince == nil { fpsDeficitSince = now }
            } else {
                fpsDeficitSince = nil
            }
            let measured = filteredGPUMs
            if let measured {
                if let arrival = arrivalGPUMs {
                    if abs(measured - arrival) > arrival * tuning.slopeDriftTolerance {
                        costPoints.removeAll()
                        arrivalGPUMs = measured
                    }
                } else {
                    arrivalGPUMs = measured
                }
            }
            let input = AdaptiveRenderQualityLaw.Input(
                quality: quality,
                ceiling: ceiling,
                hardFloor: hardFloor,
                preferredFloor: preferredFloor,
                gpuMs: measured,
                gpuTimingLive: hasGPUTiming,
                frameInterval: frameInterval ?? tuning.fallbackFrameInterval,
                smoothedFPS: smoothedFPS,
                elapsed: now - lastAdjust,
                fpsDeficitDuration: fpsDeficitSince.map { now - $0 } ?? 0,
                costPoints: costPoints,
                pixels: filteredPixels,
                pixelMap: pixelMap,
                recoverCooldownWaived: recoverCooldownWaived
            )
            if let next = AdaptiveRenderQualityLaw.nextQuality(input, tuning: tuning), next != quality {
                noteQualityChange(from: quality, now: now)
                // The waiver lasts for the whole climb toward a raised ceiling,
                // not just its first move: a conservative model (the
                // all-per-pixel bound, the map's quality^2 extrapolation) may
                // take several predicted-safe moves to get there, and each one
                // already waits for the drawable to settle and the filter to
                // refill, so the cooldown would only add a second per move.
                // It cannot oscillate: it ends on any shed and on the first
                // considered hold below.
                recoverCooldownWaived = recoverCooldownWaived && next > quality && next < ceiling
                quality = next
            } else if recoverCooldownWaived, measured != nil {
                // A valid window and no move: the climb is over (dead band,
                // too small a step, or a shed is pending its cooldown).
                recoverCooldownWaived = false
            }
        }

        effective = quality
        return quality
    }
}
