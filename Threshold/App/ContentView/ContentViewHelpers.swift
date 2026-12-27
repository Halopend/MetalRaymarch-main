//
//  ContentViewHelpers.swift
//  Threshold
//
//  Helper views and types extracted from ContentView.swift.
//

import SwiftUI

enum DisplayFormat {
    static func minutesSeconds(_ seconds: Double) -> String {
        LocaleFormat.clock(seconds: seconds)
    }
}

// MARK: - Menu Adjustment Environment

enum VisionSliderFocusSettings {
    static let defaultsKey = "VisionSliderFocus.fadeWindowWhileAdjusting"
    /// On by default: on Vision Pro the window covers the scene, so hiding it
    /// while a slider moves lets you watch the change.
    static let defaultValue = true
}

/// Observable handle on the slider-fade setting for the Shortcut tile.
/// Writes go to UserDefaults, which the views' `@AppStorage` copies observe.
@Observable
final class VisionSliderFocusSwitch {
    @MainActor static let shared = VisionSliderFocusSwitch()

    var enabled: Bool = UserDefaults.standard.object(forKey: VisionSliderFocusSettings.defaultsKey) as? Bool
        ?? VisionSliderFocusSettings.defaultValue {
        didSet { UserDefaults.standard.set(enabled, forKey: VisionSliderFocusSettings.defaultsKey) }
    }
}

/// Lightweight environment value carrying only the begin/end slider-editing
/// callbacks so EffectSliderRow doesn't subscribe to the full AppModel.
struct MenuAdjustmentActions: Sendable {
    var begin: @Sendable @MainActor () -> Void = {}
    var end: @Sendable @MainActor () -> Void = {}
}

extension MenuAdjustmentActions: Equatable {
    static func == (lhs: Self, rhs: Self) -> Bool { true }
}

private struct MenuAdjustmentActionsKey: EnvironmentKey {
    static let defaultValue = MenuAdjustmentActions()
}

extension EnvironmentValues {
    var menuAdjustmentActions: MenuAdjustmentActions {
        get { self[MenuAdjustmentActionsKey.self] }
        set { self[MenuAdjustmentActionsKey.self] = newValue }
    }
}

/// A dominant hand selects a physical edge, regardless of reading direction.
struct HandedControlPlacement: DynamicProperty {
    @AppStorage("leftHandedMode") private(set) var leftHanded = false
    @Environment(\.layoutDirection) private var direction

    var isLeading: Bool { leftHanded == (direction == .leftToRight) }
    var edge: Edge { isLeading ? .leading : .trailing }
    var edges: Edge.Set { isLeading ? .leading : .trailing }
}

/// Swap only the columns. Preserve text direction and drag coordinates inside them.
struct HandedControlRow<Control: View, Details: View>: View {
    var placement = HandedControlPlacement()
    var alignment: VerticalAlignment = .center
    var spacing: CGFloat = 16
    @ViewBuilder let control: Control
    @ViewBuilder let details: Details

    var body: some View {
        HStack(alignment: alignment, spacing: spacing) {
            if placement.isLeading { control }
            details
            if !placement.isLeading { control }
        }
    }
}

/// Whether the window is phone-sized, so the controls use the phone
/// presentation (bottom sheet, scrolling navigation, stacked rows).
///
/// The iOS root sets this from the window's size, not the device idiom: a
/// foldable iPhone reports `.phone` on both its screens, yet its unfolded
/// inner screen has room for the iPad side panel. `ThresholdiOSRootView`
/// sets it for the whole window, full-screen covers included.
private struct UsesPhoneLayoutKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var usesPhoneLayout: Bool {
        get { self[UsesPhoneLayoutKey.self] }
        set { self[UsesPhoneLayoutKey.self] = newValue }
    }
}

/// Whether the controls are shown as a pop-out beside the hierarchy side bar
/// (`HierarchyRail`), which already supplies the first navigation level.
private struct UsesPopoutControlsKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var usesPopoutControls: Bool {
        get { self[UsesPopoutControlsKey.self] }
        set { self[UsesPopoutControlsKey.self] = newValue }
    }
}

#if os(iOS)
/// The iPhone Duo presents the controls as a side bar with pop-outs on both
/// of its screens. It reports the phone idiom like every iPhone; what sets it
/// apart is a squat window (about 1.45:1 folded and unfolded), where other
/// iPhones are 1.78:1 or taller.
enum SidebarPopoutLayout {
    static let maximumAspectRatio: CGFloat = 1.6

    /// `size` is the whole window, safe-area insets included.
    @MainActor
    static func applies(to size: CGSize) -> Bool {
        guard UIDevice.current.userInterfaceIdiom == .phone else { return false }
        let short = min(size.width, size.height)
        guard short > 0 else { return false }
        return max(size.width, size.height) / short < maximumAspectRatio
    }
}

enum PhoneLayout {
    /// Shortest window side below which the controls use the phone layout.
    /// The largest non-folding iPhones are about 440 pt across, an unfolded
    /// iPhone Duo about 670 pt, and the smallest iPad 744 pt.
    static let maximumShortSide: CGFloat = 600

    @MainActor
    static func applies(to size: CGSize) -> Bool {
        guard UIDevice.current.userInterfaceIdiom == .phone else { return false }
        // Before the first layout pass the size is zero; fall back to idiom.
        guard size.width > 0, size.height > 0 else { return true }
        return min(size.width, size.height) < maximumShortSide
    }
}
#endif

private struct ParameterSliderInteractionKey: EnvironmentKey {
    static let defaultValue: @Sendable @MainActor () -> Void = {}
}

extension EnvironmentValues {
    @Entry var sliderSensitivityEnabled: Bool = true
    @Entry var sliderMinimum: Float? = nil

    var onParameterSliderInteraction: @Sendable @MainActor () -> Void {
        get { self[ParameterSliderInteractionKey.self] }
        set { self[ParameterSliderInteractionKey.self] = newValue }
    }
}

/// Tracks individual touches so overlapping drags and disappearing controls
/// cannot leave the full controls panel stuck in its preview appearance.
@Observable
@MainActor
final class ParameterSliderPreview {
    private struct Adjustment {
        let companion: UUID?
    }

    private var activeControls: [UUID: Adjustment] = [:]
    var isAdjusting: Bool { !activeControls.isEmpty }

    func setEditing(_ editing: Bool, for control: UUID, companion: UUID? = nil) {
        if editing {
            activeControls[control] = Adjustment(companion: companion)
        } else {
            activeControls.removeValue(forKey: control)
            setZoomCue(nil, for: control)
        }
    }

    func isCompanion(_ id: UUID) -> Bool {
        activeControls.values.contains { $0.companion == id }
    }

    /// A companion can only join its own slider in this panel. Missing
    /// slider bounds (during removal or scrolling) cannot leave a preview alone.
    func focusedFrames(in frames: [UUID: CGRect]) -> [CGRect] {
        var ids = Set<UUID>()
        for (control, adjustment) in activeControls where frames[control] != nil {
            ids.insert(control)
            if let companion = adjustment.companion { ids.insert(companion) }
        }
        return ids.sorted { $0.uuidString < $1.uuidString }.compactMap { frames[$0] }
    }

    /// Use the slider's own row only when its companion has no visible frame.
    /// Two fingers on one transform still share a single grid.
    func fallbackRows(in frames: [UUID: CGRect]) -> [UUID: CGRect] {
        var rows = [UUID: CGRect]()
        for (control, adjustment) in activeControls {
            guard let id = adjustment.companion, frames[id] == nil,
                  let row = frames[control] else { continue }
            if let earlier = rows[id], earlier.minY <= row.minY { continue }
            rows[id] = row
        }
        return rows
    }

    /// A zoomed slider being dragged, and where the pointer or finger doing
    /// it is, in global coordinates.
    struct ZoomCue: Equatable {
        var zoom: Double
        var location: CGPoint
    }

    private(set) var zoomCues: [UUID: ZoomCue] = [:]

    func setZoomCue(_ cue: ZoomCue?, for control: UUID) {
        guard zoomCues[control] != cue else { return }
        zoomCues[control] = cue
    }
}

/// Bounds travel with the original slider, so previewing never replaces the
/// native control or interrupts the touch that owns its drag.
struct ParameterSliderBoundsKey: PreferenceKey {
    static let defaultValue: [UUID: Anchor<CGRect>] = [:]

    static func reduce(value: inout [UUID: Anchor<CGRect>],
                       nextValue: () -> [UUID: Anchor<CGRect>]) {
        value.merge(nextValue(), uniquingKeysWith: { _, next in next })
    }
}

extension View {
    /// Keep a slider's label and value visible along with its track.
    func parameterSliderPreviewRegion() -> some View {
        transformAnchorPreference(key: ParameterSliderBoundsKey.self, value: .bounds) { bounds, region in
            for id in Array(bounds.keys) { bounds[id] = region }
        }
    }
}

private struct ParameterSliderPreviewKey: EnvironmentKey {
    static let defaultValue: ParameterSliderPreview? = nil
}

extension EnvironmentValues {
    var parameterSliderPreview: ParameterSliderPreview? {
        get { self[ParameterSliderPreviewKey.self] }
        set { self[ParameterSliderPreviewKey.self] = newValue }
    }
}

extension EnvironmentValues {
    @Entry var sliderCompanionID: UUID? = nil
}

/// Each mounted card has its own identity, even when the same operation
/// is also visible in a second inspector.
struct SliderCompanionScope: ViewModifier {
    @State private var id = UUID()

    func body(content: Content) -> some View {
        content.environment(\.sliderCompanionID, id)
    }
}

struct SliderCompanion: ViewModifier {
    var isEnabled = true
    @Environment(\.sliderCompanionID) private var id
    @Environment(\.parameterSliderPreview) private var preview

    func body(content: Content) -> some View {
        let activeID = id.flatMap { isEnabled && preview?.isCompanion($0) == true ? $0 : nil }
        content.overlay {
            if let activeID {
                GeometryReader { geometry in
                    let rect = CGRect(origin: .zero, size: geometry.size)
                    let viewport = geometry.bounds(of: .scrollView) ?? rect
                    // A clipped guide should not leave a sliver in the fade mask.
                    if viewport.contains(rect.insetBy(dx: 0.5, dy: 0.5)) {
                        Color.clear.anchorPreference(key: ParameterSliderBoundsKey.self,
                                                     value: .bounds) { [activeID: $0] }
                    }
                }
                .allowsHitTesting(false)
            }
        }
    }
}

/// Shares editing ownership between the mobile scrub field and native sliders.
///
/// Every slider also carries the shared tools from `ParameterSliderTools`: a
/// value readout that can be double-clicked to type a number, and, while range
/// editing is on, fields for overriding its minimum and maximum.
struct ParameterSlider<Value: BinaryFloatingPoint>: View where Value.Stride: BinaryFloatingPoint {
    @Environment(\.sliderCompanionID) private var companionID
    @Environment(\.parameterSliderPreview) private var preview
    @Environment(\.sliderMinimum) private var sliderMinimum
    @Environment(\.sliderSensitivityEnabled) private var sensitivityEnabled
    @Environment(\.menuAdjustmentActions) private var menuActions
    @Environment(\.onParameterSliderInteraction) private var onSliderInteraction
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var controlID = UUID()
    @State private var isEditing = false
    @State private var isEnteringValue = false
    @State private var entryText = ""
    /// Eases the bound value toward where a drag has put it.
    @State private var smoother = DragSmoother()
    /// The part of the range the track spans while zoomed in; nil at full
    /// range. See `SliderZoomDrag`.
    @State private var zoomWindow: ClosedRange<Double>?
    #if !os(iOS)
    @State private var zoomDrag: SliderZoomDrag?
    /// Falls back to false when the system cancels the drag, which never
    /// reaches `onEnded`.
    @GestureState private var isZoomDragActive = false
    #endif
    @Binding var value: Value
    /// The built-in range. The range actually travelled is `effectiveRange`.
    let range: ClosedRange<Value>
    let step: Value.Stride?
    let onEditingChanged: (Bool) -> Void
    var title: String?
    var display: String?
    var icon: String?
    var musicTargetID: String?
    var showsFlashingWarning = false
    /// Stable identity for this slider's range override. Use the parameter's
    /// target id where it has one, so the override also reaches the parameter
    /// pipeline; otherwise the title and built-in range identify it.
    var rangeKey: String?
    /// How typed numbers map to the stored value. Inferred from `display`
    /// when nil.
    var entry: ParameterValueEntry?
    /// Desktop only: draw the value beside the track. Rows that place their
    /// own `ParameterValueField` turn this off.
    var showsValue = true
    var valueWidth: CGFloat? = 44
    /// Off for sliders whose travel is a fixed position scale rather than a
    /// parameter range.
    var allowsRangeOverride = true
    private let notch: Value?
    /// Only ordinary drags snap. Zoom, typed values and accessibility adjustments stay precise.
    private let dragSnap: ((Value) -> Value)?

    init(value: Binding<Value>, in range: ClosedRange<Value>, step: Value.Stride? = nil,
         title: String? = nil, display: String? = nil, icon: String? = nil,
         musicTargetID: String? = nil, showsFlashingWarning: Bool = false,
         rangeKey: String? = nil, entry: ParameterValueEntry? = nil,
         showsValue: Bool = true, valueWidth: CGFloat? = 44,
         allowsRangeOverride: Bool = false,
         notch: Value? = nil,
         dragSnap: ((Value) -> Value)? = nil,
         onEditingChanged: @escaping (Bool) -> Void = { _ in }) {
        self._value = value
        self.range = range
        self.step = step
        self.onEditingChanged = onEditingChanged
        self.title = title
        self.display = display
        self.icon = icon
        self.musicTargetID = musicTargetID
        self.showsFlashingWarning = showsFlashingWarning
        self.rangeKey = rangeKey
        self.entry = entry
        self.showsValue = showsValue
        self.valueWidth = valueWidth
        self.notch = notch
        self.dragSnap = dragSnap
        self.allowsRangeOverride = allowsRangeOverride
    }

    private var tools: ParameterSliderTools { .shared }

    private var defaultRange: ClosedRange<Double> {
        Double(range.lowerBound)...Double(range.upperBound)
    }

    /// Fixed scales can remember precision even though their limits cannot change.
    private var zoomKey: String? {
        if let rangeKey { return rangeKey }
        if let musicTargetID { return musicTargetID }
        guard let title else { return nil }
        return "\(title)|\(defaultRange.lowerBound)...\(defaultRange.upperBound)"
    }

    private var resolvedRangeKey: String? {
        extendsBeyondRange || canRaiseMaximum ? zoomKey : nil
    }

    private var effectiveDoubleRange: ClosedRange<Double> {
        tools.effectiveRange(for: resolvedRangeKey, default: defaultRange, minimum: sliderMinimum)
    }

    private var effectiveRange: ClosedRange<Value> {
        let effective = effectiveDoubleRange
        return Value(effective.lowerBound)...Value(effective.upperBound)
    }

    /// What the slider draws: where a drag has put the value, which the
    /// bound value is still easing toward, or the bound value itself.
    private var shownValue: Double { smoother.target ?? Double(value) }

    /// For writes that are not drags: typed, keyboard and accessibility
    /// changes apply at once, replacing any value still in flight.
    private var doubleValue: Binding<Double> {
        Binding(get: { shownValue }, set: {
            smoother.cancel()
            value = Value($0)
        })
    }

    private var immediateValue: Binding<Value> {
        Binding(get: { Value(shownValue) }, set: {
            smoother.cancel()
            value = $0
        })
    }

    // MARK: Zoom

    /// Half-thumb inset of the native slider's track.
    private static var thumbInset: CGFloat {
        #if os(iOS)
        return 0
        #else
        return 11
        #endif
    }

    /// Zoom is set aside while the minimum and maximum fields are showing:
    /// those edit the slider's whole range, so the track shows all of it.
    private var allowsZoom: Bool {
        guard resolvedRangeKey == nil || !tools.showsRanges else { return false }
        let full = effectiveDoubleRange
        return SliderZoomDrag.supportsZoom(enabled: sensitivityEnabled,
                                           span: full.upperBound - full.lowerBound,
                                           step: step.map { Double($0) }, canExtend: extendsBeyondRange)
    }

    private var sensitivityHint: Text {
        Text("Drag up for finer adjustments or down for coarser adjustments.")
    }

    @ViewBuilder private var sensitivityIndicator: some View {
        if allowsZoom {
            Image(systemName: "arrow.up.and.down")
                .font(.caption2.weight(.medium))
                .foregroundStyle(isEditing ? Color.accentColor : Color.secondary)
                .help(sensitivityHint)
                .accessibilityHidden(true)
        }
    }

    /// False for sliders whose range is a hard limit: safety-limited
    /// controls, whole-number counts, and fixed position scales. The rest can
    /// zoom out past their range and take values beyond it.
    private var extendsBeyondRange: Bool {
        guard sensitivityEnabled, step == nil, allowsRangeOverride, entry?.allowsRangeOverride ?? true else { return false }
        return !ParameterRangeOverrides.isHardLimited(rangeKey ?? musicTargetID)
    }

    /// A safety-limited slider whose maximum can still be raised on Mac.
    private var canRaiseMaximum: Bool {
        ParameterRangeOverrides.raisableMaximum(for: rangeKey ?? musicTargetID) != nil
    }

    /// Where this slider's value may go.
    private var zoomLimit: ClosedRange<Double> {
        let full = effectiveDoubleRange
        guard extendsBeyondRange else { return full }
        let wide = ParameterRangeOverrides.extendedRange(including: full)
        guard let sliderMinimum else { return wide }
        return max(Double(sliderMinimum), wide.lowerBound)...wide.upperBound
    }

    /// What the track spans right now: the zoom, moved along if the value has
    /// left it, or the whole range, grown to take in a value beyond it.
    private var displayWindow: ClosedRange<Double> {
        let full = effectiveDoubleRange
        let window = SliderZoomDrag.fittedWindow(allowsZoom ? zoomWindow : nil, in: full,
                                                 limit: zoomLimit, containing: shownValue)
        // Too fine for this slider's value type to tell the ends apart.
        guard Value(window.upperBound) > Value(window.lowerBound) else { return full }
        return window
    }

    private func isZoomed(_ window: ClosedRange<Double>) -> Bool {
        SliderZoomDrag.isZoomed(window, in: effectiveDoubleRange)
    }

    /// On Mac and iOS the zoom also follows the pointer or finger during a
    /// drag, drawn by the panel that owns `preview`.
    private var floatsZoomBadge: Bool {
        #if os(visionOS)
        return false
        #else
        return preview != nil
        #endif
    }

    private func makeZoomDrag(grabbedAt point: CGPoint, trackWidth: CGFloat) -> SliderZoomDrag {
        SliderZoomDrag(value: shownValue, full: effectiveDoubleRange, window: zoomWindow,
                       limit: zoomLimit, step: step.map { Double($0) }, allowsZoom: allowsZoom,
                       grabbedAt: point, trackWidth: trackWidth, inset: Self.thumbInset)
    }

    private func apply(_ drag: SliderZoomDrag, at globalLocation: CGPoint) {
        if allowsZoom {
            let window: ClosedRange<Double>? = drag.isZoomed ? drag.window : nil
            if window != zoomWindow { zoomWindow = window }
        }
        // A grab on the thumb reports the value it found; leave that alone.
        if drag.value != shownValue {
            var goal = drag.value
            if let dragSnap, !drag.isZoomed { goal = Double(dragSnap(Value(goal))) }
            if step == nil {
                // Snapping and limits shape the target; the eased values
                // between are written as they come.
                let window = displayWindow
                smoother.setTarget(Double(resolved(goal)), from: Double(value),
                                   span: window.upperBound - window.lowerBound) { eased in
                    let eased = Value(eased)
                    if eased != value { value = eased }
                }
            } else {
                // A count has no values between its steps to ease through.
                setValue(goal)
            }
        }
        guard floatsZoomBadge else { return }
        preview?.setZoomCue(
            drag.isZoomed ? .init(zoom: drag.zoom, location: globalLocation) : nil, for: controlID
        )
    }

    /// Writes a value at once, snapped to `step` and kept within `zoomLimit`.
    private func setValue(_ proposed: Double) {
        smoother.cancel()
        let resolved = resolved(proposed)
        if resolved != value { value = resolved }
    }

    private func resolved(_ proposed: Double) -> Value {
        let range = zoomLimit
        var result = proposed
        if let step, Double(step) > 0 {
            // Steps count from the built-in minimum, as the native slider's do.
            let size = Double(step), origin = effectiveDoubleRange.lowerBound
            result = origin + ((result - origin) / size).rounded() * size
        }
        return Value(min(range.upperBound, max(range.lowerBound, result)))
    }

    private func resetZoom() {
        withAnimation(.easeOut(duration: 0.25)) { zoomWindow = nil }
        SliderZoomStore.shared.setWindow(nil, for: zoomKey)
    }

    @ViewBuilder
    private var zoomRow: some View {
        let window = displayWindow
        if isZoomed(window) {
            let entry = resolvedEntry
            let lower = entry.toEntry(window.lowerBound), upper = entry.toEntry(window.upperBound)
            let decimals = ParameterValueText.decimals(for: min(lower, upper)...max(lower, upper))
            let full = effectiveDoubleRange
            SliderZoomRow(
                lower: ParameterValueText.string(lower, decimals: decimals),
                upper: ParameterValueText.string(upper, decimals: decimals),
                zoom: (full.upperBound - full.lowerBound) / (window.upperBound - window.lowerBound),
                onReset: resetZoom
            )
        }
    }

    private func zoomTicks(for window: ClosedRange<Double>) -> some View {
        SliderZoomTicks(full: effectiveDoubleRange, window: window, inset: Self.thumbInset,
                        notch: notch.map { Double($0) })
            .fill(Color.primary.opacity(0.55))
            // Showing the range fields zooms out: the marks draw together.
            .animation(.easeOut(duration: 0.25), value: allowsZoom)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private var resolvedEntry: ParameterValueEntry {
        entry ?? .inferred(display: display, value: shownValue)
    }

    private var valueText: String {
        // Zoomed in, the readout gains decimals so fine changes show.
        display ?? ParameterValueText.string(
            shownValue,
            decimals: ParameterValueText.decimals(for: displayWindow, step: step.map { Double($0) })
        )
    }

    var body: some View {
        Group {
            #if os(iOS)
            VStack(spacing: 4) {
                scrubField
                zoomRow
                rangeBoundsRow
            }
            #else
            HStack(spacing: 8) {
                sensitivityIndicator
                VStack(spacing: 2) {
                    nativeSlider
                        .environment(\.layoutDirection, .leftToRight)
                        .accessibilityHint(allowsZoom ? sensitivityHint : Text(""))
                    zoomRow
                    rangeBoundsRow
                }
                if showsValue {
                    ParameterValueField(
                        value: doubleValue, range: effectiveDoubleRange,
                        step: step.map { Double($0) }, display: display, entry: entry,
                        rangeKey: resolvedRangeKey, isEntering: $isEnteringValue,
                        onEditingChanged: onEditingChanged, readoutRange: displayWindow,
                        typedRange: zoomLimit
                    )
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.trailing)
                    .frame(width: valueWidth, alignment: .trailing)
                }
            }
            #endif
        }
        .anchorPreference(key: ParameterSliderBoundsKey.self, value: .bounds) { bounds in
            // Only the slider being dragged reports its bounds. Reporting every
            // slider re-resolved the whole panel's frames on each scroll or
            // layout change, more than once per frame when rows resize.
            preview != nil && isEditing ? [controlID: bounds] : [:]
        }
        .onAppear {
            if extendsBeyondRange, zoomWindow == nil { zoomWindow = SliderZoomStore.shared.window(for: zoomKey) }
        }
        .onChange(of: effectiveDoubleRange.upperBound) { _, upper in
            // A lowered or reset maximum takes the value down with it.
            guard canRaiseMaximum, shownValue > upper else { return }
            onEditingChanged(true)
            setValue(upper)
            onEditingChanged(false)
        }
        .onDisappear { endEditingNow() }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { endEditingNow() }
        }
    }

    @ViewBuilder
    private var rangeBoundsRow: some View {
        if tools.showsRanges, let key = resolvedRangeKey {
            ParameterRangeBoundsRow(rangeKey: key, defaultRange: defaultRange, entry: resolvedEntry)
        }
    }

    #if !os(iOS)
    /// The native slider draws the track and thumb and keeps keyboard and
    /// accessibility adjustment; pointer drags go to the layer above it,
    /// which adds zoom (`SliderZoomDrag`).
    private var nativeSlider: some View {
        let window = displayWindow
        let zoomed = isZoomed(window)
        return Group {
            if zoomed {
                // The track spans the zoom. Steps are applied in the binding,
                // since the zoom's ends need not fall on one.
                Slider(value: Binding(get: { Value(shownValue) }, set: { setValue(Double($0)) }),
                       in: Value(window.lowerBound)...Value(window.upperBound),
                       onEditingChanged: editingChanged)
            } else if let step {
                Slider(value: $value, in: effectiveRange, step: step, onEditingChanged: editingChanged)
            } else {
                Slider(value: immediateValue, in: effectiveRange, onEditingChanged: editingChanged)
            }
        }
        .overlay {
            if let musicTargetID {
                DerivedValueGhost(targetID: musicTargetID,
                                  range: Float(window.lowerBound)...Float(window.upperBound))
            }
        }
        .overlay { zoomTicks(for: window) }
        .overlay {
            if isEnabled {
                GeometryReader { geometry in
                    Color.clear
                        .contentShape(Rectangle())
                        .modifier(SliderZoomHitTarget())
                        .gesture(zoomDragGesture(trackWidth: geometry.size.width,
                                                 origin: geometry.frame(in: .global).origin))
                }
                .accessibilityHidden(true)
            }
        }
        .onChange(of: isZoomDragActive) { _, active in
            if !active { endZoomDrag() }
        }
        .accessibilityAction(named: Text("Enter Value")) {
            if showsValue { isEnteringValue = true }
        }
    }

    /// `origin` is the track's position in global coordinates.
    private func zoomDragGesture(trackWidth: CGFloat, origin: CGPoint) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .local)
            .updating($isZoomDragActive) { _, active, _ in active = true }
            .onChanged { gesture in
                var drag: SliderZoomDrag
                if let current = zoomDrag {
                    drag = current
                } else {
                    editingChanged(true)
                    drag = makeZoomDrag(grabbedAt: gesture.startLocation, trackWidth: trackWidth)
                }
                drag.update(to: gesture.location, trackWidth: trackWidth, inset: Self.thumbInset)
                zoomDrag = drag
                apply(drag, at: CGPoint(x: origin.x + gesture.location.x,
                                        y: origin.y + gesture.location.y))
            }
            .onEnded { _ in endZoomDrag() }
    }

    private func endZoomDrag() {
        guard zoomDrag != nil else { return }
        editingChanged(false)
    }
    #endif

    #if os(iOS)
    private var scrubField: some View {
        // The field fills across what the track spans: the zoom, if any.
        let window = displayWindow
        let fraction = CGFloat(min(1, max(0, (shownValue - window.lowerBound) /
            max(Double.leastNonzeroMagnitude, window.upperBound - window.lowerBound))))
        return HStack(spacing: 6) {
            sensitivityIndicator
            if let icon {
                Image(systemName: icon).font(.caption).foregroundStyle(.secondary)
            }
            if let title {
                Text(title.localizedDisplay)
                    .font(.subheadline)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
            }
            if showsFlashingWarning { FlashingLightIndicator() }
            Spacer(minLength: 4)
            Text(valueText)
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: true, vertical: false)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(minHeight: 44)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Color.secondary.opacity(0.09)
                    Rectangle()
                        .fill(.tint.opacity(0.16))
                        .frame(width: geometry.size.width * fraction)
                    Rectangle()
                        .fill(.tint.opacity(0.65))
                        .frame(width: 2)
                        .offset(x: max(0, (geometry.size.width - 2) * fraction))
                }
                .environment(\.layoutDirection, .leftToRight)
            }
        }
        .overlay {
            if let musicTargetID {
                DerivedValueGhost(targetID: musicTargetID,
                                  range: Float(window.lowerBound)...Float(window.upperBound),
                                  isScrubField: true)
            }
        }
        .overlay { zoomTicks(for: window) }
        .clipShape(RoundedRectangle(cornerRadius: 9))
        .opacity(isEnabled ? 1 : 0.45)
        .accessibilityHidden(true)
        .overlay {
            ParameterScrubInput(
                value: doubleValue,
                range: effectiveDoubleRange,
                step: step.map { Double($0) },
                title: title ?? "Value",
                display: valueText,
                onEditingChanged: editingChanged,
                onDoubleTap: beginValueEntry,
                isSceneActive: scenePhase == .active,
                makeDrag: { point, width in makeZoomDrag(grabbedAt: point, trackWidth: width) },
                onDragChanged: { drag, location in apply(drag, at: location) }
            )
            .accessibilityHint(allowsZoom ? sensitivityHint : Text(""))
        }
        .alert(title ?? "Value", isPresented: $isEnteringValue) {
            TextField("Value", text: $entryText)
                .keyboardType(.decimalPad)
            Button("Cancel", role: .cancel) {}
            Button("Set") { commitValueEntry() }
        }
    }

    private func beginValueEntry() {
        let entry = resolvedEntry
        let range = effectiveDoubleRange
        let lower = entry.toEntry(range.lowerBound), upper = entry.toEntry(range.upperBound)
        entryText = ParameterValueText.entryString(
            entry.toEntry(shownValue),
            decimals: ParameterValueText.decimals(for: min(lower, upper)...max(lower, upper))
        )
        isEnteringValue = true
    }

    private func commitValueEntry() {
        guard let resolved = ParameterValueText.resolve(
            entryText, entry: resolvedEntry, range: zoomLimit, step: step.map { Double($0) }
        ) else { return }
        smoother.cancel()
        onEditingChanged(true)
        value = Value(resolved)
        onEditingChanged(false)
    }
    #endif

    /// The drag's start and end. Editing ends when the value arrives rather
    /// than when the pointer lifts, so whoever is told reads the final value.
    private func editingChanged(_ editing: Bool) {
        if editing {
            // Picked up again while still easing: the same edit carries on.
            smoother.resume()
            guard !isEditing else { return }
            isEditing = true
            preview?.setEditing(true, for: controlID, companion: companionID)
            // Picking a slider up ends any typing in a min/max field.
            if tools.hasFocusedField { tools.dismissFieldFocus() }
            onSliderInteraction()
            menuActions.begin()
            onEditingChanged(true)
        } else {
            guard isEditing else { return }
            #if !os(iOS)
            zoomDrag = nil
            #endif
            preview?.setZoomCue(nil, for: controlID)
            smoother.release { finishEditing() }
        }
    }

    /// For when the slider goes away or the scene stops: nothing is left to
    /// ease on screen, so the value lands and editing ends in the same pass.
    private func endEditingNow() {
        editingChanged(false)
        smoother.settle()
    }

    private func finishEditing() {
        guard isEditing else { return }
        isEditing = false
        // The zoom outlives the drag, and this view.
        if allowsZoom { SliderZoomStore.shared.setWindow(zoomWindow, for: zoomKey) }
        preview?.setEditing(false, for: controlID, companion: companionID)
        menuActions.end()
        onEditingChanged(false)
    }
}

// MARK: - Derived Value (music-reactive) Environment

/// Carries a resolver for a parameter's live (base, resolved) value plus whether
/// music-reactive modulation is currently active. Injected once at the ContentView
/// root so any EffectSliderRow can draw a derived-value ghost indicator just by
/// passing its `musicTargetID`.
struct DerivedValueProvider: Sendable {
    var resolve: @Sendable @MainActor (String) -> ParameterPipeline.LiveValue? = { _ in nil }
    var musicActive: Bool = false
}

extension DerivedValueProvider: Equatable {
    // Identity hinges on the active flag; the resolver closure is stable per session.
    static func == (lhs: Self, rhs: Self) -> Bool { lhs.musicActive == rhs.musicActive }
}

private struct DerivedValueProviderKey: EnvironmentKey {
    static let defaultValue = DerivedValueProvider()
}

extension EnvironmentValues {
    var derivedValueProvider: DerivedValueProvider {
        get { self[DerivedValueProviderKey.self] }
        set { self[DerivedValueProviderKey.self] = newValue }
    }
}

/// Non-interactive ghost marker overlaid on a slider track showing the live
/// music-modulated ("derived") value. Repaints via TimelineView only while music
/// is active, so idle UI pays nothing.
struct DerivedValueGhost: View {
    let targetID: String
    let range: ClosedRange<Float>
    var isScrubField = false
    @Environment(\.derivedValueProvider) private var provider

    /// Approximate half-thumb inset so the marker lines up with the slider track.
    private let thumbInset: CGFloat = 11

    var body: some View {
        if provider.musicActive {
            GeometryReader { geo in
                // 20 Hz, not display-rate: this ghost overlays EVERY music-targeted
                // effect slider, so a full-rate (~90 Hz) TimelineView per slider piles
                // up SwiftUI redraws that compete with the immersive raymarch while the
                // window is open. The marker tracks a damped value — 20 Hz reads smooth.
                TimelineView(.periodic(from: .now, by: 1.0 / 20.0)) { _ in
                    let live = provider.resolve(targetID)
                    if let live, live.isModulated {
                        let span = max(0.0001, range.upperBound - range.lowerBound)
                        let frac = CGFloat(min(1, max(0, (live.resolved - range.lowerBound) / span)))
                        let inset: CGFloat = isScrubField ? 3 : thumbInset
                        let trackWidth = max(0, geo.size.width - inset * 2)
                        let x = inset + frac * trackWidth
                        Capsule()
                            .fill(isScrubField ? Color.pink : Color.accentColor)
                            .frame(width: 2.5, height: isScrubField ? 10 : geo.size.height * 0.62)
                            .position(x: x, y: isScrubField ? geo.size.height - 6 : geo.size.height / 2)
                            .shadow(color: (isScrubField ? Color.pink : Color.accentColor).opacity(0.7), radius: 3)
                            .allowsHitTesting(false)
                            .transition(.opacity)
                    }
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

// MARK: - Condensed Effect Slider Row

extension EnvironmentValues {
    /// Narrow inspectors can move the label above the slider to preserve
    /// enough space for the track and its numeric readout.
    @Entry var minimumEffectSliderWidth: CGFloat? = nil
}

/// Condensed effect row: icon + label | slider | on/off toggle.
/// Reflows to a two-line layout at accessibility Dynamic Type sizes.
struct EffectSliderRow: View {
    @Environment(\.minimumEffectSliderWidth) private var minimumSliderWidth
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let icon: String
    let label: String
    @Binding var value: Float
    let range: ClosedRange<Float>
    @Binding var enabled: Bool
    let onChanged: () -> Void
    var showToggle: Bool = true
    /// When set (and `showToggle` is false), the trailing slot shows the live numeric
    /// value formatted by this closure instead of an empty spacer. Opt-in so existing
    /// rows are unchanged.
    var valueFormat: ((Float) -> String)? = nil
    /// Width reserved for the label beside desktop sliders. Dense formula
    /// inspectors can reduce this so the interactive track gets more travel.
    var compactLabelWidth: CGFloat = 135
    /// Preserve the usual trailing alignment unless a dense row opts out.
    var reservesTrailingSpace: Bool = true
    /// When set, the slider shows a live "derived value" ghost marker while
    /// music-reactive modulation is driving this parameter.
    var musicTargetID: String? = nil
    /// Optional color paired with this effect. The color well is placed beside
    /// the effect name so amount and color read as one compound control.
    var pairedColor: Binding<SIMD3<Float>>? = nil
    /// Identity for this row's range override; defaults to `musicTargetID`,
    /// then to the label and built-in range.
    var rangeKey: String? = nil
    /// Off for rows whose slider travels a fixed position scale.
    var allowsRangeOverride: Bool = true
    var step: Float? = nil
    var onEditingChanged: (Bool) -> Void = { _ in }

    /// Typed numbers follow the row's own formatter ("35%" accepts 35).
    private var entry: ParameterValueEntry? {
        guard let valueFormat else { return nil }
        return .inferred(format: { valueFormat(Float($0)) },
                         range: Double(range.lowerBound)...Double(range.upperBound))
    }

    var body: some View {
        Group {
            #if os(iOS)
            HStack(spacing: 6) {
                ParameterSlider(value: $value, in: range, step: step, title: label,
                                display: formattedValue, icon: icon, musicTargetID: musicTargetID,
                                rangeKey: rangeKey, entry: entry,
                                allowsRangeOverride: allowsRangeOverride,
                                onEditingChanged: onEditingChanged)
                    .disabled(!enabled)
                    .onChange(of: value) { _, _ in onChanged() }
                pairedColorWell
                if showToggle { trailingAccessory(reservesEmptySpace: false) }
            }
            #else
            if dynamicTypeSize.isAccessibilitySize {
                stackedRow
            } else if let minimumSliderWidth {
                ViewThatFits(in: .horizontal) {
                    horizontalRow(minimumWidth: minimumSliderWidth)
                    stackedRow
                }
            } else {
                horizontalRow(minimumWidth: nil)
            }
            #endif
        }
        .parameterSliderPreviewRegion()
    }

    private func horizontalRow(minimumWidth: CGFloat?) -> some View {
        HStack(spacing: 8) {
            visualLabel(condensed: true)
            sliderControl.frame(minWidth: minimumWidth, idealWidth: minimumWidth)
            trailingAccessory(reservesEmptySpace: reservesTrailingSpace)
        }
        .frame(minHeight: 32)
    }

    private var stackedRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                visualLabel(condensed: false)
                Spacer(minLength: 8)
                trailingAccessory(reservesEmptySpace: false)
            }
            sliderControl
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private func visualLabel(condensed: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.caption)
                .foregroundStyle(enabled ? .primary : .secondary)
                .frame(width: 16)
                .accessibilityHidden(true)
            if condensed {
                HStack(spacing: 6) {
                    Text(label.localizedDisplay)
                        .font(.subheadline)
                        .foregroundStyle(enabled ? .primary : .secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .lineLimit(1)
                        .accessibilityHidden(true)
                    pairedColorWell
                }
                .frame(width: compactLabelWidth)
            } else {
                Text(label.localizedDisplay)
                    .font(.subheadline)
                    .foregroundStyle(enabled ? .primary : .secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityHidden(true)
                if pairedColor != nil {
                    Spacer(minLength: 8)
                    pairedColorWell
                }
            }
        }
    }

    @ViewBuilder
    private var pairedColorWell: some View {
        if let pairedColor {
            EffectColorWell(
                effectName: label,
                color: pairedColor,
                onChanged: onChanged
            )
        }
    }

    private var sliderControl: some View {
        ParameterSlider(value: $value, in: range, step: step, title: label,
                        display: valueFormat.map { $0(value) },
                        musicTargetID: musicTargetID, rangeKey: rangeKey, entry: entry,
                        valueWidth: reservesTrailingSpace ? 44 : nil,
                        allowsRangeOverride: allowsRangeOverride,
                        onEditingChanged: onEditingChanged)
        .disabled(!enabled)
        .onChange(of: value) { _, _ in onChanged() }
        .accessibilityLabel(Text(label.localizedDisplay))
        .accessibilityValue(formattedValue)
    }

    private var formattedValue: String {
        valueFormat?(value) ?? String(format: "%.2f", locale: .current, value)
    }

    @ViewBuilder
    private func trailingAccessory(reservesEmptySpace: Bool) -> some View {
        if showToggle {
            Toggle("Enable \(label)", isOn: $enabled)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(dynamicTypeSize.isAccessibilitySize ? .regular : .mini)
                .onChange(of: enabled) { _, _ in onChanged() }
                .accessibilityLabel("Enable \(label)")
                .accessibilityValue(enabled ? "On" : "Off")
        }
        // Without a toggle the slider's own value readout fills this slot.
    }
}

/// Compact label/value slider used in dense settings grids.
struct CompactValueSlider: View {
    let title: String
    @Binding var value: Float
    let range: ClosedRange<Float>
    var step: Float?
    let display: String
    var tint: Color = .accentColor
    var helpText: String?
    /// Dims the readout. Set from the value, never by comparing `display`.
    var valueIsOff = false
    /// Keep existing range and zoom preferences when the visible label changes.
    var rangeTitle: String?
    var allowsRangeOverride = false
    /// The catalog control this edits, where its maximum can be raised on Mac.
    var spec: ControlSpec?
    var onEditingChanged: (Bool) -> Void = { _ in }

    /// Shared by the slider and the readout above it so both see one override.
    /// Built from the English title, which is why `title` is never translated
    /// in place: the readout shows `title.localizedDisplay`.
    private var rangeKey: String? {
        if let spec, ParameterRangeOverrides.raisableMaximum(for: spec.id) != nil { return spec.id }
        guard allowsRangeOverride, step == nil else { return nil }
        return "\(rangeTitle ?? title)|\(Double(range.lowerBound))...\(Double(range.upperBound))"
    }

    var body: some View {
        #if os(iOS)
        ParameterSlider(value: $value, in: range, step: step, title: title, display: display,
                        rangeKey: rangeKey, allowsRangeOverride: allowsRangeOverride,
                        onEditingChanged: onEditingChanged)
            .tint(tint)
            .help(helpText ?? "")
        #else
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Text(title.localizedDisplay)
                    .font(.caption)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .layoutPriority(1)
                Spacer(minLength: 4)
                ParameterValueField($value, in: range, step: step, display: display,
                                    rangeKey: rangeKey, onEditingChanged: onEditingChanged)
                    .font(.caption.weight(.bold))
                    .monospacedDigit()
                    .foregroundStyle(valueIsOff ? Color.secondary : tint)
            }

            ParameterSlider(value: $value, in: range, step: step, title: title, display: display,
                            rangeKey: rangeKey, showsValue: false, allowsRangeOverride: allowsRangeOverride,
                            onEditingChanged: onEditingChanged)
            .tint(tint)
            .controlSize(.small)
            .accessibilityLabel(Text(title.localizedDisplay))
            .accessibilityValue(display)
        }
        .parameterSliderPreviewRegion()
        .help(helpText ?? "")
        #endif
    }
}

struct FlashingLightIndicator: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isLit = false

    private var visualIsLit: Bool { reduceMotion || isLit }

    var body: some View {
        ZStack {
            // No animated `.shadow` here: a repeating shadow-blur animation is
            // re-rasterized every frame, and several of these indicators live inside
            // scrollable control panels (Music/Transform), so the continuous blur
            // work stole the frame budget and made those lists scroll laggily. The
            // opacity + ring-scale pulse reads the same "flashing warning" without it.
            Circle()
                .fill(visualIsLit ? Color.orange : Color.orange.opacity(0.28))
                .frame(width: 8, height: 8)

            Circle()
                .stroke(Color.orange.opacity(visualIsLit ? 0.72 : 0.18), lineWidth: 1)
                .frame(width: visualIsLit ? 14 : 10, height: visualIsLit ? 14 : 10)
        }
        .frame(width: 16, height: 16)
        .transaction { transaction in
            if reduceMotion {
                transaction.animation = nil
                transaction.disablesAnimations = true
            }
        }
        .onAppear {
            updatePulse(reduceMotion: reduceMotion)
        }
        .onChange(of: reduceMotion) { _, shouldReduceMotion in
            updatePulse(reduceMotion: shouldReduceMotion)
        }
        .accessibilityHidden(true)
    }

    private func updatePulse(reduceMotion: Bool) {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            isLit = reduceMotion
        }

        guard !reduceMotion else { return }
        withAnimation(.easeInOut(duration: 0.42).repeatForever(autoreverses: true)) {
            isLit = true
        }
    }
}

// MARK: - StatBox

struct StatBox: View {
    let label: String
    let value: String
    let color: Color
    
    var body: some View {
        VStack(spacing: 2) {
            Text(value)
                .font(.title3.monospacedDigit())
                .fontWeight(.semibold)
                .foregroundStyle(color)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
            Text(label.localizedDisplay)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, DS.Spacing.sm)
        .background(color.opacity(0.1), in: RoundedRectangle(cornerRadius: DS.Radius.inset))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(label): \(value)")
    }
}

private struct ParameterSliderFramesKey: PreferenceKey {
    static let defaultValue: [UUID: CGRect] = [:]

    static func reduce(value: inout [UUID: CGRect], nextValue: () -> [UUID: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, next in next })
    }
}

/// Cut away the panel's chrome and other rows while keeping the original
/// active control in place. A mask changes drawing only, preserving layout,
/// scroll position, and native slider touch ownership through release.
struct ThresholdSliderFocusPresentation: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let preview: ParameterSliderPreview
    var isEnabled = true
    @State private var frames: [UUID: CGRect] = [:]
    @State private var lastFocusedFrames: [CGRect] = []

    func body(content: Content) -> some View {
        let activeFrames = preview.focusedFrames(in: frames)
        // Fail open until this control's current, scroll-resolved bounds arrive.
        let isFocused = isEnabled && !activeFrames.isEmpty
        content
            .overlayPreferenceValue(ParameterSliderBoundsKey.self) { bounds in
                GeometryReader { geometry in
                    Color.clear
                        .preference(key: ParameterSliderFramesKey.self,
                                    value: bounds.mapValues { geometry[$0] })
                }
                .allowsHitTesting(false)
            }
            .onPreferenceChange(ParameterSliderFramesKey.self) { frames = $0 }
            .onChange(of: activeFrames, initial: true) { _, updated in
                // Retain the last row during fade-in so it never blinks away
                // when the native slider reports the release edge.
                if !updated.isEmpty { lastFocusedFrames = updated }
            }
            .compositingGroup()
            .mask {
                ZStack(alignment: .topLeading) {
                    Rectangle().fill(.white).opacity(isFocused ? 0 : 1)
                    Path { path in
                        for frame in activeFrames.isEmpty ? lastFocusedFrames : activeFrames {
                            path.addRoundedRect(in: frame.insetBy(dx: -8, dy: -6),
                                                cornerSize: CGSize(width: 12, height: 12))
                        }
                    }
                    .fill(.white)
                }
            }
            // The transparent panel continues to own its hit targets; never
            // replace or disable the slider in the middle of a native drag.
            .allowsHitTesting(true)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: isFocused)
            .overlayPreferenceValue(TransformSliderGridKey.self) { grids in
                if !grids.isEmpty {
                    FloatingTransformGrids(grids: grids, rows: preview.fallbackRows(in: frames),
                                           occupied: activeFrames)
                }
            }
            #if !os(visionOS)
            // Above the mask: the zoom follows the pointer or finger.
            .overlay { SliderZoomPointerBadges(preview: preview) }
            #endif
    }
}
