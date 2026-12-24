//
//  AdaptiveSliderSensitivity.swift
//  Threshold
//
//  Slider zoom for continuous, open-ended `ParameterSlider`. While a slider is held, moving up
//  zooms its track in around the thumb for fine control, and moving down
//  widens creative tracks up to four times their normal span. The thumb
//  always stays under the pointer; what changes is how much of the value
//  line the track covers. The zoom stays after release.
//

import SwiftUI

// MARK: - Drag model

/// One slider drag, from touch-down to release. Pure state: feed it the drag
/// location and read back the value and the part of the range the track shows.
///
/// - The thumb follows the pointer 1:1 across the track. A grab on the thumb
///   keeps its offset; a grab elsewhere jumps the value to it.
/// - Lifting past `zoomBand` doubles the zoom every `doublingDistance` points;
///   lowering halves it until the track spans 4× its range or hits its limits.
///   Within `snapRadius` doublings
///   of 1x the zoom snaps to exactly 1x and the track to the slider's range.
///   The zoom is relative to what the slider had when the drag began, so it
///   carries between drags.
/// - Zooming pivots on the thumb, so the value holds still while the track
///   rescales under it.
/// - Nothing moves until the drag has travelled `deadZone` points sideways,
///   and sideways drift during a mostly vertical move is ignored, so the zoom
///   can be set without nudging the value.
/// - Pushing past either end of the track pans it, within `limit`.
struct SliderZoomDrag: Equatable {
    /// The gesture and its indicator share the same eligibility rules.
    static func supportsZoom(enabled: Bool, span: Double, step: Double?, canExtend: Bool) -> Bool {
        enabled && canExtend && span > 0 && step == nil
    }

    struct Tuning: Equatable {
        /// Horizontal points absorbed before the value starts to follow.
        var deadZone: CGFloat = 8
        /// Vertical distance from the start that leaves the zoom alone.
        var zoomBand: CGFloat = 24
        /// Extra vertical distance that doubles (up) or halves (down) the zoom.
        var doublingDistance: CGFloat = 48
        /// Ten doublings either way. Sliders stop sooner when their value type
        /// can no longer tell the ends of the track apart.
        var maximumZoom: Double = 1024
        /// Fixed controls supply their own range as the limit and stop at 1×.
        var minimumZoom: Double = 0.25
        /// Within this many doublings of 1x, the zoom is exactly 1x.
        var snapRadius: Double = 0.4
        /// A stepped slider never zooms past this many steps across the track.
        var minimumSteps: Double = 8
        /// A grab within this distance of the thumb's centre holds the thumb
        /// rather than jumping the value.
        var grabRadius: CGFloat = 14
        /// Movement counts as vertical when it is this many times steeper
        /// than it is wide.
        var verticalRejectionRatio: CGFloat = 2
        /// Smoothed vertical travel per sample below which movement is
        /// treated as hand jitter rather than a deliberate vertical move.
        var verticalRejectionFloor: CGFloat = 0.75

        static let standard = Tuning()
    }

    /// The slider's range: what the track spans at 1x.
    let full: ClosedRange<Double>
    /// Where the value and the track may go. `full` for a slider whose range
    /// is a hard limit; wider for one that can zoom out past its range.
    let limit: ClosedRange<Double>
    let minimumZoom: Double
    let maximumZoom: Double
    let allowsZoom: Bool
    let tuning: Tuning
    /// The part of the value line the track currently spans.
    private(set) var window: ClosedRange<Double>
    /// The value under the thumb, before any step snapping.
    private(set) var value: Double
    /// False until the dead zone has been crossed.
    private(set) var isTracking = false

    /// log2 of the zoom when the drag began.
    private let startLevel: Double
    private let anchorY: CGFloat
    private var last: CGPoint
    /// Distance from the thumb's centre to the pointer, kept through the drag.
    private var offset: CGFloat
    private var pendingX: CGFloat = 0
    /// Low-passed movement per sample, used to tell a vertical move from a
    /// horizontal one without reacting to single noisy samples.
    private var trendX: CGFloat = 0
    private var trendY: CGFloat = 0

    private var fullSpan: Double { full.upperBound - full.lowerBound }
    private var windowSpan: Double { window.upperBound - window.lowerBound }

    /// How many times narrower than the slider's range the track's span is;
    /// below 1 when zoomed out past it.
    var zoom: Double { windowSpan > 0 && fullSpan > 0 ? fullSpan / windowSpan : 1 }
    /// True whenever the track spans anything other than the slider's range.
    var isZoomed: Bool { Self.isZoomed(window, in: full) }

    /// - Parameters:
    ///   - window: the zoom left by an earlier drag, if any.
    ///   - limit: where the value may go; `full` when nil.
    ///   - allowsZoom: false while the slider must show its whole range, as
    ///     it does while its minimum and maximum are being edited.
    ///   - inset: gap between the track's edges and the thumb's centre at
    ///     either end of its travel.
    init(value: Double, full: ClosedRange<Double>, window: ClosedRange<Double>? = nil,
         limit: ClosedRange<Double>? = nil, step: Double? = nil, allowsZoom: Bool = true,
         grabbedAt point: CGPoint, trackWidth: CGFloat, inset: CGFloat = 0,
         tuning: Tuning = .standard) {
        self.full = full
        self.tuning = tuning
        self.allowsZoom = allowsZoom
        // A fixed track cannot pan beyond its endpoints during a drag.
        let limit = (allowsZoom ? limit : nil).map { min($0.lowerBound, full.lowerBound)...max($0.upperBound, full.upperBound) } ?? full
        self.limit = limit
        let fitted = Self.fittedWindow(allowsZoom ? window : nil, in: full, limit: limit, containing: value)
        self.window = fitted
        let fullSpan = full.upperBound - full.lowerBound
        let span = fitted.upperBound - fitted.lowerBound
        let limitSpan = limit.upperBound - limit.lowerBound

        var most = allowsZoom ? tuning.maximumZoom : 1
        if let step, step > 0, fullSpan > 0 {
            most = min(most, fullSpan / (step * tuning.minimumSteps))
        }
        maximumZoom = max(1, most)
        minimumZoom = allowsZoom && limitSpan > 0 ? min(1, max(tuning.minimumZoom, fullSpan / limitSpan)) : 1
        startLevel = span > 0 && fullSpan > 0 ? log2(fullSpan / span) : 0

        let held = value.isFinite ? min(fitted.upperBound, max(fitted.lowerBound, value)) : fitted.lowerBound
        let travel = max(1, trackWidth - inset * 2)
        let thumbX = inset + CGFloat(span > 0 ? (held - fitted.lowerBound) / span : 0) * travel
        if abs(point.x - thumbX) <= tuning.grabRadius {
            offset = point.x - thumbX
            self.value = held
        } else {
            offset = 0
            let fraction = min(1, max(0, Double((point.x - inset) / travel)))
            self.value = fitted.lowerBound + fraction * span
        }
        anchorY = point.y
        last = point
    }

    /// Advances the drag to `point`.
    mutating func update(to point: CGPoint, trackWidth: CGFloat, inset: CGFloat = 0) {
        let dx = point.x - last.x
        let dy = point.y - last.y
        last = point
        guard fullSpan > 0 else { return }
        let travel = max(1, trackWidth - inset * 2)

        trendX = trendX * 0.6 + dx * 0.4
        trendY = trendY * 0.6 + dy * 0.4
        let movingVertically = abs(trendY) > tuning.verticalRejectionFloor
            && abs(trendY) > tuning.verticalRejectionRatio * abs(trendX)

        if allowsZoom {
            let level = targetLevel(lift: anchorY - point.y)
            if abs(level - log2(zoom)) > 1e-9 {
                rescale(toLevel: level)
                // Keep the pointer's grip on the thumb wherever the track went,
                // so the next sideways move cannot make the value jump.
                offset = point.x - inset - thumbFraction * travel
            }
        }

        // Consume exactly the dead zone even if one event crosses it.
        // Keep the track still until a horizontal drag actually starts.
        var horizontalTravel = dx
        if !isTracking && !movingVertically {
            pendingX += dx
            if abs(pendingX) < tuning.deadZone {
                offset += dx
                return
            }
            let overshoot = pendingX - (pendingX < 0 ? -tuning.deadZone : tuning.deadZone)
            horizontalTravel = overshoot
            offset += dx - overshoot
            isTracking = true
        }

        let pointer = Double((point.x - offset - inset) / travel)
        if movingVertically {
            pendingX = 0
            hold(pointer: pointer, travel: travel)
        } else {
            follow(pointer: pointer, dx: horizontalTravel, travel: travel)
        }
    }

    /// The zoom level, log2, that a vertical distance from the start asks for.
    private func targetLevel(lift: CGFloat) -> Double {
        var level = startLevel
        let beyond = abs(lift) - tuning.zoomBand
        if beyond > 0, tuning.doublingDistance > 0 {
            level += Double(beyond / tuning.doublingDistance) * (lift > 0 ? 1 : -1)
        }
        if abs(level) < tuning.snapRadius { level = 0 }
        // Never forced past the limits, nor pulled in from beyond them.
        let lowest = min(log2(minimumZoom), startLevel)
        let highest = max(log2(maximumZoom), startLevel)
        return min(highest, max(lowest, level))
    }

    private var thumbFraction: CGFloat {
        let span = windowSpan
        return span > 0 ? CGFloat((value - window.lowerBound) / span) : 0
    }

    /// Changes the zoom, keeping the value where it sits on the track. At
    /// exactly 1x the track returns to the slider's range if the value is in it.
    private mutating func rescale(toLevel level: Double) {
        if level == 0, full.contains(value) {
            window = full
            return
        }
        let span = windowSpan
        let position = span > 0 ? (value - window.lowerBound) / span : 0.5
        let newSpan = fullSpan / pow(2, level)
        setWindow(lower: value - position * newSpan, span: newSpan)
    }

    /// Keeps the value fixed. The track slides so the thumb can stay under
    /// the pointer; whatever it cannot slide is taken up by the grab offset.
    private mutating func hold(pointer: Double, travel: CGFloat) {
        let span = windowSpan
        guard span > 0 else { return }
        // At exactly 1x the track stays on the slider's range rather than
        // drifting off it while the zoom is being set.
        if window != full {
            setWindow(lower: value - min(1, max(0, pointer)) * span, span: span)
        }
        let actual = (value - window.lowerBound) / span
        offset += CGFloat(pointer - actual) * travel
    }

    /// Puts the value under the pointer. Past either end the thumb rests on
    /// the edge and further outward movement pans the track.
    private mutating func follow(pointer: Double, dx: CGFloat, travel: CGFloat) {
        let span = windowSpan
        if pointer > 1 {
            if dx > 0 { setWindow(lower: window.lowerBound + Double(dx / travel) * span, span: span) }
            value = window.upperBound
        } else if pointer < 0 {
            if dx < 0 { setWindow(lower: window.lowerBound + Double(dx / travel) * span, span: span) }
            value = window.lowerBound
        } else {
            value = window.lowerBound + pointer * span
        }
    }

    private mutating func setWindow(lower: Double, span: Double) {
        let room = limit.upperBound - limit.lowerBound
        let span = min(span, room)
        let clamped = min(limit.upperBound - span, max(limit.lowerBound, lower))
        window = clamped...min(limit.upperBound, clamped + span)
    }

    // MARK: Shared helpers

    static func isZoomed(_ window: ClosedRange<Double>, in full: ClosedRange<Double>) -> Bool {
        let tolerance = (full.upperBound - full.lowerBound) * 1e-6
        return abs(window.lowerBound - full.lowerBound) > tolerance
            || abs(window.upperBound - full.upperBound) > tolerance
    }

    /// A stored zoom made valid for the slider as it is now: no wider than
    /// `limit`, inside it, and moved along if needed so it contains `value`
    /// (which may have been typed, animated, or reset since). With no zoom,
    /// the slider's range, grown to take in a value beyond it.
    static func fittedWindow(_ window: ClosedRange<Double>?, in full: ClosedRange<Double>,
                             limit: ClosedRange<Double>? = nil,
                             containing value: Double) -> ClosedRange<Double> {
        let fullSpan = full.upperBound - full.lowerBound
        guard fullSpan > 0, fullSpan.isFinite else { return full }
        let limit = limit.map { min($0.lowerBound, full.lowerBound)...max($0.upperBound, full.upperBound) } ?? full
        let held = value.isFinite ? min(limit.upperBound, max(limit.lowerBound, value)) : full.lowerBound
        // A distant typed or animated value pans the track once it reaches
        // maximum width, so the next drag still has useful precision.
        let proposed: ClosedRange<Double>
        if let window, window.upperBound > window.lowerBound,
           (window.upperBound - window.lowerBound).isFinite, isZoomed(window, in: full) {
            proposed = window
        } else {
            proposed = min(full.lowerBound, held)...max(full.upperBound, held)
        }
        let span = min(proposed.upperBound - proposed.lowerBound,
                       limit.upperBound - limit.lowerBound, fullSpan / Tuning.standard.minimumZoom)
        var lower = proposed.lowerBound
        if held < lower { lower = held } else if held > lower + span { lower = held - span }
        lower = min(limit.upperBound - span, max(limit.lowerBound, lower))
        return lower...min(limit.upperBound, lower + span)
    }

    /// "4.0×" style readout of a zoom; "1/4.0×" when zoomed out.
    static func label(for zoom: Double, locale: Locale = .current) -> String {
        if zoom >= 0.995 { return String(format: zoom >= 9.95 ? "%.0f\u{00D7}" : "%.1f\u{00D7}", locale: locale, zoom) }
        let inverse = 1 / zoom
        return String(format: inverse >= 9.95 ? "1/%.0f\u{00D7}" : "1/%.1f\u{00D7}", locale: locale, inverse)
    }
}

// MARK: - Session store

/// Remembers each slider's zoom for the session, so it survives its row
/// scrolling away or its tab being switched. Deliberately not observable:
/// sliders read it once when they appear and keep their own copy, so a zoom
/// drag redraws one slider rather than every slider on the panel.
@MainActor
final class SliderZoomStore {
    static let shared = SliderZoomStore()
    private var windows: [String: ClosedRange<Double>] = [:]

    func window(for key: String?) -> ClosedRange<Double>? {
        key.flatMap { windows[$0] }
    }

    func setWindow(_ window: ClosedRange<Double>?, for key: String?) {
        guard let key else { return }
        windows[key] = window
    }
}

// MARK: - Ticks

/// Ruler marks along a zoomed slider's bottom edge. Marks sit at fixed values,
/// so they spread apart as the track zooms in, draw together as it zooms out,
/// and slide as it pans. Zoomed in, shorter marks fill in between to keep the
/// ruler readable; zoomed out, marks thin out. The slider's own range ends get
/// tall marks, so it is clear where 1x was.
struct SliderZoomTicks: Shape {
    /// Distance between marks when the track shows the whole range.
    static let spacing: CGFloat = 10

    var full: ClosedRange<Double>
    /// The part of the value line the track spans, as two values so a zoom
    /// change can animate: the marks draw together as the track zooms out.
    var lower: Double
    var upper: Double
    /// Gap between the track's edges and the thumb's centre at either end.
    var inset: CGFloat = 0

    let notch: Double?

    init(full: ClosedRange<Double>, window: ClosedRange<Double>, inset: CGFloat = 0,
         notch: Double? = nil) {
        self.notch = notch
        self.full = full
        self.lower = window.lowerBound
        self.upper = window.upperBound
        self.inset = inset
    }

    var animatableData: AnimatablePair<Double, Double> {
        get { AnimatablePair(lower, upper) }
        set {
            lower = newValue.first
            upper = newValue.second
        }
    }

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let fullSpan = full.upperBound - full.lowerBound
        let span = upper - lower
        let travel = rect.width - inset * 2
        guard fullSpan > 0, span > 0, fullSpan.isFinite, span.isFinite,
              travel > 0 else { return path }

        func x(for value: Double) -> CGFloat {
            rect.minX + inset + CGFloat((value - lower) / span) * travel
        }

        // Keep the snap point visible at normal scale and pan it with the ruler.
        if let notch, (lower...upper).contains(notch) {
            let center = x(for: notch)
            path.move(to: CGPoint(x: center - 4, y: rect.maxY))
            path.addLine(to: CGPoint(x: center, y: rect.maxY - 7))
            path.addLine(to: CGPoint(x: center + 4, y: rect.maxY))
            path.closeSubpath()
        }
        guard travel > Self.spacing * 2,
              SliderZoomDrag.isZoomed(lower...upper, in: full) else { return path }

        // Each doubling in adds a mark between every pair; each doubling out
        // drops every other one. Neighbours stay 10 to 20 points apart.
        let level = min(10, max(-30, Int(log2(fullSpan / span).rounded(.down))))
        let base = fullSpan * Double(Self.spacing / travel)
        let majorEvery = level > 0 ? 1 << level : 1
        let interval = level >= 0 ? base / Double(majorEvery) : base * pow(2, Double(-level))
        guard interval > 0, interval.isFinite else { return path }
        let first = ((lower - full.lowerBound) / interval).rounded(.up)
        let last = ((upper - full.lowerBound) / interval).rounded(.down)
        if first.isFinite, last.isFinite, first <= last, last - first < 400 {
            guard let start = Int(exactly: first), let end = Int(exactly: last) else { return path }
            for index in start...end {
                let mark = x(for: full.lowerBound + Double(index) * interval)
                let height: CGFloat = level > 0 && index % majorEvery == 0 ? 6 : (level > 0 ? 3 : 4)
                path.addRect(CGRect(x: mark - 0.5, y: rect.maxY - height, width: 1, height: height))
            }
        }
        for bound in [full.lowerBound, full.upperBound] where bound >= lower && bound <= upper {
            path.addRect(CGRect(x: x(for: bound) - 1, y: rect.maxY - 10, width: 2, height: 10))
        }
        return path
    }
}

// MARK: - Zoom readout

/// The zoom readout, "4.0\u{00D7}".
struct SliderZoomBadge: View {
    let zoom: Double

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: zoom < 1 ? "minus.magnifyingglass" : "plus.magnifyingglass")
            Text(SliderZoomDrag.label(for: zoom))
        }
        .font(.caption2.weight(.semibold).monospacedDigit())
        .foregroundStyle(.white)
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(.tint, in: Capsule())
        .fixedSize()
    }
}

/// Shown under a slider while it is zoomed: the values at the two ends of
/// the track, and between them the zoom, which resets it when pressed.
struct SliderZoomRow: View {
    let lower: String
    let upper: String
    let zoom: Double
    let onReset: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Text(lower)
            Spacer(minLength: 4)
            Button(action: onReset) {
                HStack(spacing: 3) {
                    Image(systemName: "arrow.counterclockwise")
                    Text(SliderZoomDrag.label(for: zoom))
                }
                .fontWeight(.semibold)
            }
            .buttonStyle(.borderless)
            .help("Click to return to the slider's own range (1\u{00D7}).")
            .accessibilityLabel("Reset slider zoom")
            .accessibilityValue(SliderZoomDrag.label(for: zoom))
            Spacer(minLength: 4)
            Text(upper)
        }
        .font(.caption2.monospacedDigit())
        .foregroundStyle(.secondary)
    }
}

/// The zoom floating beside the pointer or finger for each zoomed slider
/// being dragged. Drawn by the panel, above its slider-focus mask and outside
/// any row's clipping, so it can follow the input as far from the slider as
/// the drag goes. Reads the cue itself so pointer movement redraws only this
/// view.
struct SliderZoomPointerBadges: View {
    let preview: ParameterSliderPreview

    #if os(macOS)
    /// Just above the cursor.
    private let lift: CGFloat = 24
    #else
    /// Clear of the fingertip.
    private let lift: CGFloat = 48
    #endif

    var body: some View {
        GeometryReader { geometry in
            let origin = geometry.frame(in: .global).origin
            let cues = preview.zoomCues
            ForEach(cues.keys.sorted { $0.uuidString < $1.uuidString }, id: \.self) { control in
                if let cue = cues[control] {
                    SliderZoomBadge(zoom: cue.zoom)
                        .shadow(color: .black.opacity(0.3), radius: 3, y: 1)
                        .position(position(for: cue, origin: origin, in: geometry.size))
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func position(for cue: ParameterSliderPreview.ZoomCue,
                          origin: CGPoint, in size: CGSize) -> CGPoint {
        let x = cue.location.x - origin.x
        let y = cue.location.y - origin.y
        // Keep the whole badge on the panel; flip below the input at the top edge.
        let margin: CGFloat = 34
        let clampedX = size.width > margin * 2 ? min(size.width - margin, max(margin, x)) : x
        return CGPoint(x: clampedX, y: y - lift < 12 ? y + lift : y - lift)
    }
}

/// Transparent hit target laid over a native slider so the zoom drag can own
/// the touch. Keeps the gaze highlight on visionOS.
struct SliderZoomHitTarget: ViewModifier {
    func body(content: Content) -> some View {
        #if os(visionOS)
        content
            .contentShape(.hoverEffect, Capsule())
            .hoverEffect(.highlight)
        #else
        content
        #endif
    }
}
