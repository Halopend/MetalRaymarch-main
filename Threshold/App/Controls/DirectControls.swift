import SwiftUI

// Direct-manipulation controls that show a value as what it is, used in place
// of a plain slider where that reads better:
// - `AngleRing`: an angle, dragged around a ring that snaps to 15° steps.
// - `RangeBar`: a minimum and maximum on one track; min never passes max.
// - `SpinSpeedDial`: a speed, as a turntable you flick; the centre ramps it.

// MARK: - Sizes

/// Dial diameters. On Vision Pro a control is picked by looking at it, which
/// needs at least 60 points; the small dials that suit a pointer are missed.
enum DirectControlSize {
    #if os(visionOS)
    static let angleRing: CGFloat = 92
    static let axisRing: CGFloat = 80
    static let speedDial: CGFloat = 96
    static let mixDial: CGFloat = 88
    /// How far past its edge a dial can still be picked.
    static let targetOutset: CGFloat = 6
    #else
    static let angleRing: CGFloat = 52
    static let axisRing: CGFloat = 44
    static let speedDial: CGFloat = 56
    static let mixDial: CGFloat = 56
    static let targetOutset: CGFloat = 0
    #endif

    /// The area of a dial that takes input and highlights when looked at.
    static var target: some InsettableShape { Circle().inset(by: -targetOutset) }
}

extension View {
    /// The compact switch in dense rows. Vision Pro keeps the regular size,
    /// since the mini one is too small to pick by looking.
    @ViewBuilder
    func compactSwitchSize() -> some View {
        #if os(visionOS)
        controlSize(.regular)
        #else
        controlSize(.mini)
        #endif
    }

    /// Makes a dial's whole disc, and a margin around it, pickable.
    @ViewBuilder
    func dialTarget() -> some View {
        #if os(visionOS)
        contentShape(DirectControlSize.target)
            .contentShape(.hoverEffect, DirectControlSize.target)
            .hoverEffect(.highlight)
        #else
        contentShape(Circle())
        #endif
    }
}

// MARK: - Shared row chrome

/// Icon + fixed-width label, matching `EffectSliderRow`'s leading column so
/// these rows line up with the sliders around them.
private struct DirectControlLabel: View {
    let icon: String
    let label: String
    var enabled = true

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.caption)
                .foregroundStyle(enabled ? .primary : .secondary)
                .frame(width: 16)
            Text(label.localizedDisplay)
                .font(.subheadline)
                .foregroundStyle(enabled ? .primary : .secondary)
                .lineLimit(1)
                .frame(width: 135, alignment: .leading)
        }
        .accessibilityHidden(true)
    }
}

private func formatDegrees(_ value: Float) -> String {
    String(format: "%.0f°", locale: .current, value)
}

// MARK: - Panel fade while dragging

/// Joins a direct control to the panel's fade-while-adjusting effect, as a
/// `ParameterSlider` does: while `isEditing`, it reports its bounds so the
/// rest of the panel fades away and the fractal shows, and it begins and ends
/// the menu adjustment like a slider drag.
private struct DirectControlFocus: ViewModifier {
    let isEditing: Bool
    @Environment(\.parameterSliderPreview) private var preview
    @Environment(\.sliderCompanionID) private var companionID
    @Environment(\.menuAdjustmentActions) private var menuActions
    @Environment(\.onParameterSliderInteraction) private var onSliderInteraction
    @State private var controlID = UUID()
    @State private var isReported = false

    func body(content: Content) -> some View {
        content
            .anchorPreference(key: ParameterSliderBoundsKey.self, value: .bounds) { bounds in
                preview != nil && isEditing ? [controlID: bounds] : [:]
            }
            .onChange(of: isEditing) { _, editing in report(editing) }
            .onDisappear { report(false) }
    }

    private func report(_ editing: Bool) {
        guard editing != isReported else { return }
        isReported = editing
        preview?.setEditing(editing, for: controlID, companion: companionID)
        if editing {
            onSliderInteraction()
            menuActions.begin()
        } else {
            menuActions.end()
        }
    }
}

extension View {
    func directControlFocus(isEditing: Bool) -> some View {
        modifier(DirectControlFocus(isEditing: isEditing))
    }
}

// MARK: - Angle ring

/// An angle in degrees, set by dragging around a ring. Movement is relative,
/// so touching the ring never makes the value jump. The value is pulled onto
/// 15° steps when it comes within 3°, so 0, 45 and 90 are easy to hit while
/// everything in between stays reachable. Ranges wider than one turn work: the
/// drag accumulates turns, and the arc shows the first turn. On visionOS the
/// ring turns with sideways hand travel instead, like a slider.
struct AngleRing: View {
    @Binding var degrees: Float
    let range: ClosedRange<Float>
    var snapStep: Float = 15
    /// How far either side of a step the value is held on it: 5° of a 15°
    /// step, so the steps catch firmly and 5° of free travel remains between.
    var snapDistance: Float = 5
    var size: CGFloat = DirectControlSize.angleRing
    var tint: Color = .purple
    /// Wrap past the ends of a one-turn range (-180…180) instead of stopping.
    var wraps = false
    var onEditingChanged: (Bool) -> Void = { _ in }

    @State private var lastPointerAngle: Double?
    @State private var rawValue: Float = 0
    @State private var snapTick = 0
    /// Eases `degrees` toward where the drag has turned the ring.
    @State private var smoother = DragSmoother()
    /// Whole turns the drag has wrapped through, so the eased value follows
    /// the ring round the same way instead of doubling back across the range.
    /// Only meaningful while a value is in flight: see `current` in the drag.
    @State private var turns = 0
    #if os(visionOS)
    /// Sideways travel still inside the dead zone; nil once the ring follows.
    @State private var pendingTravel: CGFloat? = 0
    /// Degrees per point of sideways hand travel. Circling a ring this small
    /// by hand turns tremor into large angle swings, so on visionOS the ring
    /// turns like a slider: right is clockwise, a full turn in 360 points.
    private static let degreesPerPoint: Float = 1
    /// The same dead zone as `ParameterSlider` before the value moves.
    private static let deadZone = SliderZoomDrag.Tuning.standard.deadZone
    #endif

    private var lineWidth: CGFloat { max(4, size * 0.11) }

    private var isWrapping: Bool {
        wraps || abs((range.upperBound - range.lowerBound) - 360) < 0.001
    }

    /// An eased or target angle brought back into `range`.
    private func ranged(_ angle: Double) -> Float {
        var result = angle
        if isWrapping {
            let span = Double(range.upperBound - range.lowerBound)
            guard span > 0, result.isFinite else { return degrees }
            while result > Double(range.upperBound) { result -= span }
            while result < Double(range.lowerBound) { result += span }
        }
        return min(range.upperBound, max(range.lowerBound, Float(result)))
    }

    var body: some View {
        // The ring draws where the drag has put it; `degrees` eases behind.
        let degrees = smoother.target.map(ranged) ?? self.degrees
        let fraction = Double(min(abs(degrees) / 360, 1))
        let knobRadius = size / 2 - lineWidth / 2
        let radians = Double(degrees) * .pi / 180
        let onStep = snapStep > 0 && abs(degrees / snapStep - (degrees / snapStep).rounded()) < 0.001
        ZStack {
            Circle()
                .stroke(Color.secondary.opacity(0.18), lineWidth: lineWidth)
            Canvas { context, canvasSize in
                let centre = CGPoint(x: canvasSize.width / 2, y: canvasSize.height / 2)
                let outer = canvasSize.width / 2 - 1
                for index in 0..<24 {
                    let angle = Double(index) * 15 * .pi / 180
                    let major = index % 6 == 0
                    let inner = outer - (major ? lineWidth + 3 : lineWidth * 0.6)
                    var path = Path()
                    path.move(to: CGPoint(x: centre.x + sin(angle) * outer, y: centre.y - cos(angle) * outer))
                    path.addLine(to: CGPoint(x: centre.x + sin(angle) * inner, y: centre.y - cos(angle) * inner))
                    context.stroke(path, with: .color(.secondary.opacity(major ? 0.6 : 0.3)), lineWidth: major ? 1.5 : 1)
                }
            }
            Circle()
                .trim(from: degrees < 0 ? 1 - fraction : 0, to: degrees < 0 ? 1 : fraction)
                .stroke(tint.opacity(0.7), style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
            // The knob fills with the tint while the value sits on a step.
            Circle()
                .fill(onStep ? tint : Color.white)
                .overlay(Circle().stroke(onStep ? Color.white : tint, lineWidth: 2))
                .frame(width: lineWidth + (onStep ? 8 : 6), height: lineWidth + (onStep ? 8 : 6))
                .offset(x: sin(radians) * knobRadius, y: -cos(radians) * knobRadius)
                .shadow(color: .black.opacity(0.25), radius: 1.5, y: 1)
        }
        .frame(width: size, height: size)
        .dialTarget()
        .gesture(dragGesture)
        .directControlFocus(isEditing: lastPointerAngle != nil)
        #if os(macOS)
        .sensoryFeedback(.alignment, trigger: snapTick)
        #else
        .sensoryFeedback(.selection, trigger: snapTick)
        #endif
        .animation(.snappy(duration: 0.12), value: onStep)
        .accessibilityElement(children: .ignore)
        .accessibilityValue(Text("\(Int(degrees.rounded())) degrees"))
        .accessibilityAdjustableAction { direction in
            smoother.settle()
            let step = snapStep > 0 ? snapStep : 5
            let current = self.degrees
            let next = direction == .increment ? current + step : current - step
            self.degrees = min(range.upperBound, max(range.lowerBound, (next / step).rounded() * step))
        }
        .onDisappear { smoother.settle() }
        #if os(macOS)
        .help("Drag around the ring. It catches on every \(Int(snapStep))° step; the knob fills while it is on one.")
        #endif
    }

    private var dragGesture: some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { gesture in
                #if os(visionOS)
                // Here `lastPointerAngle` holds the last sideways position.
                let x = Double(gesture.location.x)
                guard let last = lastPointerAngle else {
                    lastPointerAngle = x
                    pendingTravel = 0
                    beginDrag()
                    return
                }
                var travel = CGFloat(x - last)
                lastPointerAngle = x
                if let pending = pendingTravel {
                    let total = pending + travel
                    guard abs(total) >= Self.deadZone else { pendingTravel = total; return }
                    travel = total - (total < 0 ? -Self.deadZone : Self.deadZone)
                    pendingTravel = nil
                }
                let delta = Float(travel) * Self.degreesPerPoint
                #else
                let dx = gesture.location.x - size / 2
                let dy = gesture.location.y - size / 2
                // The angle is meaningless right at the centre.
                guard hypot(dx, dy) > 6 else { return }
                let pointer = atan2(dx, -dy) * 180 / .pi
                guard let last = lastPointerAngle else {
                    lastPointerAngle = pointer
                    beginDrag()
                    return
                }
                var delta = pointer - last
                if delta > 180 { delta -= 360 }
                if delta < -180 { delta += 360 }
                lastPointerAngle = pointer
                #endif
                let span = range.upperBound - range.lowerBound
                if isWrapping, span > 0 {
                    var next = rawValue + Float(delta)
                    while next > range.upperBound { next -= span; turns += 1 }
                    while next < range.lowerBound { next += span; turns -= 1 }
                    rawValue = next
                } else {
                    rawValue = min(range.upperBound, max(range.lowerBound, rawValue + Float(delta)))
                }
                let next = snapped(rawValue)
                let goal = Double(next) + Double(turns) * Double(span)
                // The value may have landed mid-drag, back in range, while the
                // turn count ran on. Easing restarts from whichever turn of it
                // lies nearest the goal, never a whole turn away.
                let current = isWrapping && span > 0
                    ? Double(degrees) + ((goal - Double(degrees)) / Double(span)).rounded() * Double(span)
                    : Double(degrees)
                if goal != smoother.target ?? current {
                    // The catch is felt as the ring reaches a step, not as the value does.
                    if snapStep > 0, abs(next / snapStep - (next / snapStep).rounded()) < 0.001 { snapTick &+= 1 }
                    smoother.setTarget(goal, from: current, span: 360) { eased in
                        let eased = ranged(eased)
                        if eased != degrees { degrees = eased }
                    }
                }
            }
            .onEnded { _ in
                if lastPointerAngle != nil { smoother.release { onEditingChanged(false) } }
                lastPointerAngle = nil
            }
    }

    private func beginDrag() {
        if smoother.isReleased {
            // Caught again before the last turn landed: the same edit carries on.
            smoother.resume()
        } else {
            rawValue = degrees
            turns = 0
            onEditingChanged(true)
        }
    }

    private func snapped(_ value: Float) -> Float {
        guard snapStep > 0 else { return value }
        let nearest = (value / snapStep).rounded() * snapStep
        guard abs(value - nearest) <= snapDistance, range.contains(nearest) else { return value }
        return nearest
    }
}

/// A labelled `AngleRing` row with a typed-value readout.
struct AngleRingRow: View {
    let icon: String
    let label: String
    @Binding var degrees: Float
    let range: ClosedRange<Float>
    var tint: Color = .purple
    var onEditingChanged: (Bool) -> Void = { _ in }

    var body: some View {
        HStack(spacing: 8) {
            DirectControlLabel(icon: icon, label: label)
            AngleRing(degrees: $degrees, range: range, tint: tint, onEditingChanged: onEditingChanged)
                .accessibilityLabel(Text(label.localizedDisplay))
            ParameterValueField(
                value: Binding(get: { Double(degrees) }, set: { degrees = Float($0) }),
                range: Double(range.lowerBound)...Double(range.upperBound),
                display: formatDegrees(degrees),
                entry: .inferred(format: { formatDegrees(Float($0)) },
                                 range: Double(range.lowerBound)...Double(range.upperBound)),
                onEditingChanged: onEditingChanged
            )
            .frame(width: 52, alignment: .leading)
            Spacer(minLength: 0)
        }
        .frame(minHeight: DirectControlSize.angleRing + 4)
        // The row's label and readout stay visible while the panel fades.
        .parameterSliderPreviewRegion()
    }
}

// MARK: - Axis rotation rings

/// A direction set by three snapping rings: turn it about X, about Y or about Z.
/// Each ring shows the direction's angle in the plane that ring turns, so the
/// X ring reads atan2(z, y), the Y ring atan2(x, z) and the Z ring atan2(y, x).
/// Turning one ring keeps the component along its own axis and the vector's
/// length. A ring whose axis the direction points straight along has nothing
/// to turn, so it dims.
struct AxisRotationRings: View {
    let icon: String
    let label: String
    @Binding var axis: SIMD3<Float>
    /// Called with the component index (0 X, 1 Y, 2 Z) a ring is editing.
    var onEditingChanged: (Int, Bool) -> Void = { _, _ in }

    private static let tints: [Color] = [.red, .green, .blue]
    private static let names = ["X", "Y", "Z"]
    /// For ring `i`, the two components it turns, in right-handed order.
    private static let planes = [(1, 2), (2, 0), (0, 1)]

    /// Three rings of the Vision Pro size do not fit beside the label.
    private var layout: AnyLayout {
        #if os(visionOS)
        AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
        #else
        AnyLayout(HStackLayout(alignment: .top, spacing: 8))
        #endif
    }

    var body: some View {
        layout {
            VStack(alignment: .leading, spacing: 4) {
                DirectControlLabel(icon: icon, label: label)
                Text(String(format: "%.2f  %.2f  %.2f", locale: .current, axis.x, axis.y, axis.z))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .padding(.leading, 24)
                    .accessibilityHidden(true)
            }
            HStack(spacing: 10 + 2 * DirectControlSize.targetOutset) {
                ForEach(0..<3, id: \.self) { index in
                    ringColumn(index)
                }
            }
            #if !os(visionOS)
            Spacer(minLength: 0)
            #endif
        }
        .frame(maxWidth: .infinity, minHeight: 66, alignment: .leading)
        // The row's label and readout stay visible while the panel fades.
        .parameterSliderPreviewRegion()
    }

    private func ringColumn(_ index: Int) -> some View {
        let (a, b) = Self.planes[index]
        let radius = hypot(axis[a], axis[b])
        let turnable = radius > 1e-4
        return VStack(spacing: 2) {
            AngleRing(
                degrees: Binding(
                    get: { Self.angle(of: axis, ring: index) },
                    set: { axis = Self.turn(axis, ring: index, to: $0) }),
                range: -180...180, size: DirectControlSize.axisRing, tint: Self.tints[index], wraps: true,
                onEditingChanged: { onEditingChanged(index, $0) })
                .opacity(turnable ? 1 : 0.35)
                .disabled(!turnable)
                .accessibilityLabel(Text("\(label.localizedDisplay), turn about \(Self.names[index])"))
            Text("\(Self.names[index]) \(formatDegrees(Self.angle(of: axis, ring: index)))")
                .font(.caption2.monospacedDigit())
                .foregroundStyle(Self.tints[index])
                .lineLimit(1)
                .fixedSize()
                .accessibilityHidden(true)
        }
        #if os(macOS)
        .help("Turn the \(label.localizedDisplay.lowercased()) about \(Self.names[index]). Snaps to 15° steps.")
        #endif
    }

    static func angle(of axis: SIMD3<Float>, ring: Int) -> Float {
        let (a, b) = planes[ring]
        guard hypot(axis[a], axis[b]) > 1e-4 else { return 0 }
        return atan2(axis[b], axis[a]) * 180 / .pi
    }

    static func turn(_ axis: SIMD3<Float>, ring: Int, to degrees: Float) -> SIMD3<Float> {
        let (a, b) = planes[ring]
        let radius = hypot(axis[a], axis[b])
        guard radius > 1e-4 else { return axis }
        let radians = degrees * .pi / 180
        var next = axis
        next[a] = radius * cos(radians)
        next[b] = radius * sin(radians)
        // Exact zeros at the snapped quarter turns, not 1e-8 noise.
        for i in 0..<3 where abs(next[i]) < 1e-5 { next[i] = 0 }
        return next
    }
}

// MARK: - Range bar

/// A minimum and a maximum on one track. Drag an end to move it, the filled
/// middle to slide both, or press anywhere else to bring the nearer end there.
/// The minimum can never pass the maximum.
struct RangeBar: View {
    @Binding var lower: Float
    @Binding var upper: Float
    let bounds: ClosedRange<Float>
    var tint: Color = .accentColor
    var onEditingChanged: (Bool) -> Void = { _ in }

    private enum Part { case lower, upper, both }
    private struct DragState {
        let part: Part
        let lower: Float
        let upper: Float
        /// The scale is fixed for the whole drag, so a caller whose bounds
        /// follow the values can't rescale the track under the pointer.
        let bounds: ClosedRange<Float>
        /// The same drag model as `ParameterSlider`: 1:1 under the pointer,
        /// a dead zone before the value moves, hand drift during vertical
        /// movement ignored, and the ends pinned once the pointer is past them.
        var model: SliderZoomDrag
        /// For `.both`, the press's distance from the lower handle, so the
        /// model tracks the lower end without the range jumping to the press.
        let shift: CGFloat
        /// What the handles show during the drag, so they never wait on the
        /// bindings' owner to read the new values back.
        var shownLower: Float
        var shownUpper: Float
    }

    #if os(visionOS)
    /// Matches the native slider's thumb and hit height on visionOS, so the
    /// ends are as easy to look at and pinch as any other slider's thumb.
    private static let handleSize = CGSize(width: 22, height: 22)
    private static let barHeight: CGFloat = 44
    #else
    private static let handleSize = CGSize(width: 8, height: 24)
    private static let barHeight: CGFloat = 26
    #endif
    /// Handle centres stop this far inside the track's ends, so a handle at
    /// either end sits wholly inside the bar and its hit area.
    private static var inset: CGFloat { handleSize.width / 2 }

    @State private var width: CGFloat = 200
    @State private var drag: DragState?
    /// The drag just released, kept while its values finish easing so the
    /// handles stay where they were let go.
    @State private var tail: DragState?
    /// Eases the dragged end, or both ends together, toward the pointer.
    @State private var smoother = DragSmoother()

    /// Never narrower than the values themselves, so a value set past the
    /// default range (typed, or from a widened slider) is shown where it is
    /// and is not pulled back in the moment the bar is touched.
    private var track: ClosedRange<Float> {
        if let held = drag ?? tail { return held.bounds }
        return min(bounds.lowerBound, lower, upper)...max(bounds.upperBound, lower, upper)
    }

    private var span: Float { max(track.upperBound - track.lowerBound, .ulpOfOne) }
    private var travel: CGFloat { max(width - Self.inset * 2, 1) }

    private func x(_ value: Float) -> CGFloat {
        Self.inset + CGFloat((min(max(value, track.lowerBound), track.upperBound) - track.lowerBound) / span) * travel
    }

    private var shownLower: Float { (drag ?? tail)?.shownLower ?? lower }
    private var shownUpper: Float { (drag ?? tail)?.shownUpper ?? upper }

    var body: some View {
        let lowX = x(shownLower)
        let highX = x(max(shownLower, shownUpper))
        ZStack(alignment: .leading) {
            RoundedRectangle(cornerRadius: 6)
                .fill(Color.secondary.opacity(0.14))
                .frame(height: 26)
            if bounds.lowerBound < 0, bounds.upperBound > 0 {
                Rectangle()
                    .fill(Color.secondary.opacity(0.35))
                    .frame(width: 1, height: 16)
                    .offset(x: x(0))
            }
            RoundedRectangle(cornerRadius: 4)
                .fill(tint.opacity(0.45))
                .frame(width: max(highX - lowX, 2), height: 14)
                .offset(x: lowX)
            handle.offset(x: lowX - Self.inset)
            handle.offset(x: highX - Self.inset)
        }
        .frame(height: Self.barHeight)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = max($0, 1) }
        .contentShape(Rectangle())
        .modifier(SliderZoomHitTarget())
        .gesture(dragGesture)
        .directControlFocus(isEditing: drag != nil)
        .accessibilityElement(children: .ignore)
        .accessibilityValue(Text("\(format(lower)) to \(format(upper))"))
        .accessibilityAdjustableAction { direction in
            // VoiceOver slides the whole range; type values to change one end.
            smoother.settle()
            let step = span * 0.02
            let shift = direction == .increment
                ? min(step, bounds.upperBound - upper) : -min(step, lower - bounds.lowerBound)
            lower += shift
            upper += shift
        }
        .onDisappear { smoother.settle() }
    }

    private var handle: some View {
        #if os(visionOS)
        Circle()
            .fill(Color.white)
            .frame(width: Self.handleSize.width, height: Self.handleSize.height)
            .shadow(color: .black.opacity(0.3), radius: 1.5, y: 1)
        #else
        Capsule()
            .fill(Color.white)
            .frame(width: Self.handleSize.width, height: Self.handleSize.height)
            .shadow(color: .black.opacity(0.3), radius: 1.5, y: 1)
        #endif
    }

    private func format(_ value: Float) -> String {
        String(format: "%.2f", locale: .current, value)
    }

    private func begin(at start: CGPoint) -> DragState {
        let limits = track
        let lowX = x(lower), highX = x(max(lower, upper))
        let toLow = abs(start.x - lowX), toHigh = abs(start.x - highX)
        let grab = SliderZoomDrag.Tuning.standard.grabRadius
        let part: Part
        if min(toLow, toHigh) <= max(grab, Self.handleSize.width / 2 + 4) {
            // Coincident ends: the side you press on picks the end.
            part = toLow < toHigh || (toLow == toHigh && start.x < lowX) ? .lower : .upper
        } else if start.x > lowX, start.x < highX {
            part = .both
        } else {
            // Bring the nearer end to the press, then keep dragging it.
            part = start.x < lowX ? .lower : .upper
        }
        // A press on a handle holds it where it is; elsewhere the end jumps
        // to the press, as on the native slider.
        let onHandle = part != .both && min(toLow, toHigh) <= max(grab, Self.handleSize.width / 2 + 4)
        let handleX = part == .upper ? highX : lowX
        let shift: CGFloat = part == .both ? start.x - lowX : 0
        let grabbed = onHandle ? CGPoint(x: handleX, y: start.y) : CGPoint(x: start.x - shift, y: start.y)
        let model = SliderZoomDrag(
            value: Double(part == .upper ? upper : lower),
            full: Double(limits.lowerBound)...Double(limits.upperBound),
            allowsZoom: false,
            grabbedAt: grabbed, trackWidth: width, inset: Self.inset)
        var state = DragState(part: part, lower: lower, upper: upper, bounds: limits,
                              model: model, shift: shift + (onHandle ? start.x - handleX : 0),
                              shownLower: lower, shownUpper: upper)
        apply(&state)
        return state
    }

    /// Where the two ends sit when the dragged end, or the lower end of a
    /// range being slid, is at `value`.
    private static func ends(for value: Float, in state: DragState) -> (lower: Float, upper: Float) {
        let limits = state.bounds
        switch state.part {
        case .lower:
            // Against the upper value from the drag's start, not the live
            // one, so the clamp can't feed back between the ends.
            return (min(max(value, limits.lowerBound), state.upper), state.upper)
        case .upper:
            return (state.lower, max(min(value, limits.upperBound), state.lower))
        case .both:
            // Both ends move by exactly the same amount: the width of the
            // range never changes while sliding it.
            let delta = min(max(value - state.lower, limits.lowerBound - state.lower),
                            limits.upperBound - state.upper)
            return (state.lower + delta, state.upper + delta)
        }
    }

    /// Shows the handles at the model's value and sends the bindings easing
    /// toward it. One number is eased and both ends follow from it, so the
    /// ends keep their order, and a slid range its width, all the way there.
    private func apply(_ state: inout DragState) {
        let goal = Float(state.model.value)
        let shown = Self.ends(for: goal, in: state)
        state.shownLower = shown.lower
        state.shownUpper = shown.upper
        guard shown.lower != lower || shown.upper != upper || smoother.target != nil else { return }
        let held = state
        smoother.setTarget(Double(goal), from: Double(state.part == .upper ? upper : lower),
                           span: Double(state.bounds.upperBound - state.bounds.lowerBound)) { eased in
            let ends = Self.ends(for: Float(eased), in: held)
            if ends.lower != lower { lower = ends.lower }
            if ends.upper != upper { upper = ends.upper }
        }
    }

    private var dragGesture: some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { gesture in
                guard var state = drag else {
                    // A new press may take the other end: land the last drag first.
                    smoother.settle()
                    onEditingChanged(true)
                    drag = begin(at: gesture.startLocation)
                    return
                }
                let point = CGPoint(x: gesture.location.x - state.shift, y: gesture.location.y)
                state.model.update(to: point, trackWidth: width, inset: Self.inset)
                apply(&state)
                drag = state
            }
            .onEnded { _ in
                guard let ended = drag else { return }
                tail = ended
                drag = nil
                smoother.release {
                    tail = nil
                    onEditingChanged(false)
                }
            }
    }
}

/// One `RangeBar` with its axis or name label and typed min/max readouts.
struct RangeBarRow: View {
    let label: String
    var labelColor: Color = .primary
    @Binding var lower: Float
    @Binding var upper: Float
    let bounds: ClosedRange<Float>
    var tint: Color = .accentColor
    var labelWidth: CGFloat = 16
    var onEditingChanged: (Bool) -> Void = { _ in }

    var body: some View {
        HStack(spacing: 8) {
            if labelWidth > 0 {
                Text(label.localizedDisplay)
                    .font(.subheadline.weight(labelWidth <= 20 ? .bold : .regular))
                    .foregroundStyle(labelColor)
                    .lineLimit(1)
                    .frame(width: labelWidth, alignment: .leading)
                    .accessibilityHidden(true)
            }
            RangeBar(lower: $lower, upper: $upper, bounds: bounds, tint: tint, onEditingChanged: onEditingChanged)
                .accessibilityLabel(Text(label.localizedDisplay))
            HStack(spacing: 2) {
                valueField($lower, range: bounds.lowerBound...max(bounds.lowerBound, upper), name: "minimum")
                Text("…").font(.caption).foregroundStyle(.secondary).accessibilityHidden(true)
                valueField($upper, range: min(lower, bounds.upperBound)...bounds.upperBound, name: "maximum")
            }
            .frame(width: 104)
        }
        .frame(minHeight: 32)
        // The row's label and readout stay visible while the panel fades.
        .parameterSliderPreviewRegion()
    }

    private func valueField(_ value: Binding<Float>, range: ClosedRange<Float>, name: String) -> some View {
        ParameterValueField(
            value: Binding(get: { Double(value.wrappedValue) }, set: { value.wrappedValue = Float($0) }),
            range: Double(range.lowerBound)...Double(range.upperBound),
            display: String(format: "%.2f", locale: .current, value.wrappedValue),
            onEditingChanged: onEditingChanged
        )
        .frame(maxWidth: .infinity)
        .accessibilityLabel(Text("\(label.localizedDisplay) \(name)"))
    }
}

// MARK: - Spin speed dial

/// A speed as a turntable that spins at the speed it sets. Flick the ring and
/// the speed it is spinning at when you let go becomes the value; press and
/// hold the ring to stop it. Drag the centre up or down to ramp the speed
/// smoothly. Speeds here are magnitudes: direction has its own control.
struct SpinSpeedDial: View {
    @Binding var value: Float
    let range: ClosedRange<Float>
    var enabled = true
    var tint: Color = .teal
    var size: CGFloat = DirectControlSize.speedDial
    var onEditingChanged: (Bool) -> Void = { _ in }

    /// The ring's on-screen speed at the top of the range.
    private static let maxDegreesPerSecond = 540.0

    private enum Mode {
        case spin(lastAngle: Double, lastTime: Date, velocity: Double, ringAngle: Double)
        case ramp(start: Float)
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var anchorAngle: Double = 0
    @State private var anchorDate = Date()
    @State private var mode: Mode?
    /// Eases the speed while the centre is dragged. A flick sets it outright.
    @State private var smoother = DragSmoother()

    private var span: Float { max(range.upperBound - range.lowerBound, .ulpOfOne) }

    private func normalized(_ v: Float) -> Double {
        Double(min(max((v - range.lowerBound) / span, 0), 1))
    }

    private var isSpinning: Bool {
        if case .spin = mode { return true }
        return false
    }

    private var animates: Bool { enabled && !reduceMotion }

    private func ringAngle(at date: Date) -> Double {
        if case .spin(_, _, _, let angle) = mode { return angle }
        guard animates else { return anchorAngle }
        return anchorAngle + normalized(value) * Self.maxDegreesPerSecond * date.timeIntervalSince(anchorDate)
    }

    var body: some View {
        TimelineView(.animation(paused: !animates || isSpinning || normalized(value) == 0)) { context in
            dialFace(angle: ringAngle(at: context.date))
        }
        .frame(width: size, height: size)
        .dialTarget()
        .gesture(dragGesture)
        .directControlFocus(isEditing: mode != nil)
        .onChange(of: value) { oldValue, _ in
            // Keep the ring where it is when the speed changes.
            let now = Date()
            if animates, !isSpinning {
                anchorAngle += normalized(oldValue) * Self.maxDegreesPerSecond * now.timeIntervalSince(anchorDate)
            }
            anchorDate = now
        }
        .opacity(enabled ? 1 : 0.5)
        .accessibilityElement(children: .ignore)
        .accessibilityValue(Text("\(Int((normalized(value) * 100).rounded())) percent"))
        .accessibilityHint(Text("Flick the ring to set a speed, or drag the centre up or down."))
        .onDisappear { smoother.settle() }
        .accessibilityAdjustableAction { direction in
            smoother.settle()
            let step = span * 0.05
            value = min(range.upperBound, max(range.lowerBound, value + (direction == .increment ? step : -step)))
        }
        #if os(macOS)
        .help("Flick the ring to set the speed; hold it to stop. Drag the centre up or down to ramp.")
        #endif
    }

    private func dialFace(angle: Double) -> some View {
        let ringWidth = size * 0.16
        return ZStack {
            Circle().fill(Color.secondary.opacity(0.12))
            Group {
                Circle().trim(from: 0, to: 0.25)
                    .stroke(tint.opacity(0.75), lineWidth: ringWidth)
                Circle().trim(from: 0.5, to: 0.75)
                    .stroke(tint.opacity(0.35), lineWidth: ringWidth)
                Circle()
                    .fill(Color.white)
                    .frame(width: ringWidth * 0.55, height: ringWidth * 0.55)
                    .offset(y: -(size / 2 - ringWidth))
            }
            .padding(ringWidth / 2)
            .rotationEffect(.degrees(angle))
            Circle()
                .fill(.background)
                .frame(width: size * 0.5, height: size * 0.5)
                .overlay(
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: size * 0.16, weight: .semibold))
                        .foregroundStyle(.secondary)
                )
        }
    }

    private var dragGesture: some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { gesture in
                let centre = CGPoint(x: size / 2, y: size / 2)
                if mode == nil {
                    // Picked up again while still ramping: the same edit carries on.
                    if smoother.isReleased { smoother.resume() } else { onEditingChanged(true) }
                    let distance = hypot(gesture.startLocation.x - centre.x, gesture.startLocation.y - centre.y)
                    if distance < size * 0.28 {
                        mode = .ramp(start: smoother.target.map { Float($0) } ?? value)
                    } else {
                        let now = Date()
                        mode = .spin(lastAngle: pointerAngle(gesture.location, centre: centre), lastTime: now,
                                     velocity: 0, ringAngle: ringAngle(at: now))
                    }
                }
                switch mode {
                case .ramp(let start):
                    // 120 pt of travel covers the whole range.
                    let next = start + Float(-gesture.translation.height / 120) * span
                    let goal = min(range.upperBound, max(range.lowerBound, next))
                    if Double(goal) != smoother.target ?? Double(value) {
                        smoother.setTarget(Double(goal), from: Double(value), span: Double(span)) { eased in
                            let eased = Float(eased)
                            if eased != value { value = eased }
                        }
                    }
                case .spin(let lastAngle, let lastTime, let velocity, let ringAngle):
                    let angle = pointerAngle(gesture.location, centre: centre)
                    var delta = angle - lastAngle
                    if delta > 180 { delta -= 360 }
                    if delta < -180 { delta += 360 }
                    let now = Date()
                    let elapsed = max(now.timeIntervalSince(lastTime), 1.0 / 240)
                    let smoothed = velocity * 0.6 + (delta / elapsed) * 0.4
                    mode = .spin(lastAngle: angle, lastTime: now, velocity: smoothed, ringAngle: ringAngle + delta)
                case nil:
                    break
                }
            }
            .onEnded { _ in
                if case .spin(_, let lastTime, let velocity, let ringAngle) = mode {
                    // A finger that rested before letting go has stopped the ring.
                    let released = Date().timeIntervalSince(lastTime) > 0.12 ? 0 : abs(velocity)
                    let fraction = min(released / Self.maxDegreesPerSecond, 1)
                    anchorAngle = ringAngle
                    anchorDate = Date()
                    mode = nil
                    // The flick's speed replaces any ramp still in flight.
                    smoother.cancel()
                    value = range.lowerBound + Float(fraction) * span
                } else {
                    mode = nil
                }
                smoother.release { onEditingChanged(false) }
            }
    }

    private func pointerAngle(_ point: CGPoint, centre: CGPoint) -> Double {
        atan2(point.x - centre.x, -(point.y - centre.y)) * 180 / .pi
    }
}

/// A labelled `SpinSpeedDial` row with a typed-value readout and an optional
/// enable switch, laid out like `EffectSliderRow`.
struct SpinDialRow: View {
    let icon: String
    let label: String
    @Binding var value: Float
    let range: ClosedRange<Float>
    var enabled: Binding<Bool> = .constant(true)
    var showToggle = false
    var tint: Color = .teal
    var onChanged: () -> Void = {}
    var onEditingChanged: (Bool) -> Void = { _ in }

    var body: some View {
        HStack(spacing: 8) {
            DirectControlLabel(icon: icon, label: label, enabled: enabled.wrappedValue)
            SpinSpeedDial(value: $value, range: range, enabled: enabled.wrappedValue, tint: tint,
                          onEditingChanged: onEditingChanged)
                .accessibilityLabel(Text(label.localizedDisplay))
                .disabled(!enabled.wrappedValue)
            ParameterValueField(
                value: Binding(get: { Double(value) }, set: { value = Float($0) }),
                range: Double(range.lowerBound)...Double(range.upperBound),
                display: String(format: "%.2f", locale: .current, value),
                onEditingChanged: onEditingChanged
            )
            .frame(width: 44, alignment: .leading)
            .disabled(!enabled.wrappedValue)
            Spacer(minLength: 0)
            if showToggle {
                Toggle("Enable \(label)", isOn: enabled)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .compactSwitchSize()
                    .onChange(of: enabled.wrappedValue) { _, _ in onChanged() }
            }
        }
        .frame(minHeight: DirectControlSize.speedDial + 4)
        // The row's label and readout stay visible while the panel fades.
        .parameterSliderPreviewRegion()
        .onChange(of: value) { _, _ in onChanged() }
    }
}

/// `SpinDialRow` bound to a catalog control, like `CatalogSliderRow`.
struct CatalogSpinDialRow: View {
    let spec: ControlSpec
    let cache: ControlStateStore
    var label: String? = nil
    var icon: String? = nil
    var enabled: Binding<Bool> = .constant(true)
    var showToggle = false
    var tint: Color = .teal

    private var binding: UIBinding {
        guard let descriptor = ParameterCatalog.allByID[spec.id] else {
            preconditionFailure("Missing standard control: \(spec.id)")
        }
        return descriptor.ui
    }

    var body: some View {
        SpinDialRow(
            icon: icon ?? spec.icon, label: label ?? spec.name,
            value: Binding(get: { binding.read(cache) }, set: { binding.stage(cache, $0) }),
            range: spec.range, enabled: enabled, showToggle: showToggle, tint: tint,
            onChanged: { binding.commit(cache) }
        )
    }
}
