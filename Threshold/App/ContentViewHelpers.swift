//
//  ContentViewHelpers.swift
//  Threshold
//
//  Helper views and types extracted from ContentView.swift.
//

import SwiftUI

enum DisplayFormat {
    static func minutesSeconds(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds > 0 else { return "0:00" }
        let total = Int(seconds)
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

// MARK: - Menu Adjustment Environment

enum VisionSliderFocusSettings {
    static let defaultsKey = "VisionSliderFocus.fadeWindowWhileAdjusting"
    /// On by default: on Vision Pro the window covers the scene, so hiding it
    /// while a slider moves lets you watch the change.
    static let defaultValue = true
}

/// Observable handle on the slider-fade setting for the Quick Toggles tile.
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
    private var activeControls: Set<UUID> = []
    var isAdjusting: Bool { !activeControls.isEmpty }

    func isEditing(_ control: UUID) -> Bool { activeControls.contains(control) }

    func setEditing(_ editing: Bool, for control: UUID) {
        if editing { activeControls.insert(control) }
        else { activeControls.remove(control) }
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

/// Shares editing ownership between the mobile scrub field and native sliders.
///
/// Every slider also carries the shared tools from `ParameterSliderTools`: a
/// value readout that can be double-clicked to type a number, and, while range
/// editing is on, fields for overriding its minimum and maximum.
struct ParameterSlider<Value: BinaryFloatingPoint>: View where Value.Stride: BinaryFloatingPoint {
    @Environment(\.parameterSliderPreview) private var preview
    @Environment(\.menuAdjustmentActions) private var menuActions
    @Environment(\.onParameterSliderInteraction) private var onSliderInteraction
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var controlID = UUID()
    @State private var isEditing = false
    @State private var isEnteringValue = false
    @State private var entryText = ""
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

    init(value: Binding<Value>, in range: ClosedRange<Value>, step: Value.Stride? = nil,
         title: String? = nil, display: String? = nil, icon: String? = nil,
         musicTargetID: String? = nil, showsFlashingWarning: Bool = false,
         rangeKey: String? = nil, entry: ParameterValueEntry? = nil,
         showsValue: Bool = true, valueWidth: CGFloat? = 44,
         allowsRangeOverride: Bool = true,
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
        self.allowsRangeOverride = allowsRangeOverride
    }

    private var tools: ParameterSliderTools { .shared }

    private var defaultRange: ClosedRange<Double> {
        Double(range.lowerBound)...Double(range.upperBound)
    }

    /// Nil when this slider cannot be identified, or opts out of overrides.
    private var resolvedRangeKey: String? {
        guard allowsRangeOverride, entry?.allowsRangeOverride ?? true else { return nil }
        if let rangeKey { return rangeKey }
        if let musicTargetID { return musicTargetID }
        guard let title else { return nil }
        return "\(title)|\(defaultRange.lowerBound)...\(defaultRange.upperBound)"
    }

    private var effectiveDoubleRange: ClosedRange<Double> {
        tools.effectiveRange(for: resolvedRangeKey, default: defaultRange)
    }

    private var effectiveRange: ClosedRange<Value> {
        let effective = effectiveDoubleRange
        return Value(effective.lowerBound)...Value(effective.upperBound)
    }

    private var doubleValue: Binding<Double> {
        Binding(get: { Double(value) }, set: { value = Value($0) })
    }

    private var resolvedEntry: ParameterValueEntry {
        entry ?? .inferred(display: display, value: Double(value))
    }

    private var valueText: String {
        display ?? ParameterValueText.string(
            Double(value),
            decimals: ParameterValueText.decimals(for: effectiveDoubleRange, step: step.map { Double($0) })
        )
    }

    var body: some View {
        Group {
            #if os(iOS)
            VStack(spacing: 4) {
                scrubField
                rangeBoundsRow
            }
            #else
            HStack(spacing: 8) {
                VStack(spacing: 2) {
                    nativeSlider
                    rangeBoundsRow
                }
                if showsValue {
                    ParameterValueField(
                        value: doubleValue, range: effectiveDoubleRange,
                        step: step.map { Double($0) }, display: display, entry: entry,
                        rangeKey: resolvedRangeKey, isEntering: $isEnteringValue,
                        onEditingChanged: onEditingChanged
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
        .onDisappear { editingChanged(false) }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { editingChanged(false) }
        }
    }

    @ViewBuilder
    private var rangeBoundsRow: some View {
        if tools.showsRanges, let key = resolvedRangeKey {
            ParameterRangeBoundsRow(rangeKey: key, defaultRange: defaultRange, entry: resolvedEntry)
        }
    }

    #if !os(iOS)
    private var nativeSlider: some View {
        Group {
            if let step {
                Slider(value: $value, in: effectiveRange, step: step, onEditingChanged: editingChanged)
            } else {
                Slider(value: $value, in: effectiveRange, onEditingChanged: editingChanged)
            }
        }
        .overlay {
            if let musicTargetID {
                DerivedValueGhost(targetID: musicTargetID,
                                  range: Float(effectiveRange.lowerBound)...Float(effectiveRange.upperBound))
            }
        }
        .accessibilityAction(named: Text("Enter Value")) {
            if showsValue { isEnteringValue = true }
        }
    }
    #endif

    #if os(iOS)
    private var scrubField: some View {
        let range = effectiveRange
        let fraction = CGFloat(min(1, max(0, (value - range.lowerBound) /
            max(Value.leastNonzeroMagnitude, range.upperBound - range.lowerBound))))
        return HStack(spacing: 6) {
            if let icon {
                Image(systemName: icon).font(.caption).foregroundStyle(.secondary)
            }
            if let title {
                Text(title)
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
            }
        }
        .overlay {
            if let musicTargetID {
                DerivedValueGhost(targetID: musicTargetID,
                                  range: Float(range.lowerBound)...Float(range.upperBound),
                                  isScrubField: true)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 9))
        .opacity(isEnabled ? 1 : 0.45)
        .accessibilityHidden(true)
        .overlay {
            ParameterScrubInput(
                value: Binding(get: { Double(value) }, set: { value = Value($0) }),
                range: Double(range.lowerBound)...Double(range.upperBound),
                step: step.map { Double($0) },
                title: title ?? "Value",
                display: valueText,
                onEditingChanged: editingChanged,
                onDoubleTap: beginValueEntry,
                isSceneActive: scenePhase == .active
            )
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
            entry.toEntry(Double(value)),
            decimals: ParameterValueText.decimals(for: min(lower, upper)...max(lower, upper))
        )
        isEnteringValue = true
    }

    private func commitValueEntry() {
        guard let resolved = ParameterValueText.resolve(
            entryText, entry: resolvedEntry, range: effectiveDoubleRange, step: step.map { Double($0) }
        ) else { return }
        onEditingChanged(true)
        value = Value(resolved)
        onEditingChanged(false)
    }
    #endif

    private func editingChanged(_ editing: Bool) {
        guard editing != isEditing else { return }
        isEditing = editing
        preview?.setEditing(editing, for: controlID)
        if editing {
            onSliderInteraction()
            menuActions.begin()
        } else { menuActions.end() }
        onEditingChanged(editing)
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

/// Condensed effect row: icon + label | slider | on/off toggle.
/// Reflows to a two-line layout at accessibility Dynamic Type sizes.
struct EffectSliderRow: View {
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
                ParameterSlider(value: $value, in: range, title: label,
                                display: formattedValue, icon: icon, musicTargetID: musicTargetID,
                                rangeKey: rangeKey, entry: entry,
                                allowsRangeOverride: allowsRangeOverride)
                    .disabled(!enabled)
                    .onChange(of: value) { _, _ in onChanged() }
                pairedColorWell
                if showToggle { trailingAccessory(reservesEmptySpace: false) }
            }
            #else
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        visualLabel(condensed: false)
                        Spacer(minLength: 8)
                        trailingAccessory(reservesEmptySpace: false)
                    }
                    sliderControl
                }
                .padding(.vertical, 4)
            } else {
                HStack(spacing: 8) {
                    visualLabel(condensed: true)
                    sliderControl
                    trailingAccessory(reservesEmptySpace: reservesTrailingSpace)
                }
                .frame(minHeight: 32)
            }
            #endif
        }
        .parameterSliderPreviewRegion()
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
                    Text(label)
                        .font(.subheadline)
                        .foregroundStyle(enabled ? .primary : .secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .lineLimit(1)
                        .accessibilityHidden(true)
                    pairedColorWell
                }
                .frame(width: compactLabelWidth)
            } else {
                Text(label)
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
        ParameterSlider(value: $value, in: range, title: label,
                        display: valueFormat.map { $0(value) },
                        musicTargetID: musicTargetID, rangeKey: rangeKey, entry: entry,
                        valueWidth: reservesTrailingSpace ? 44 : nil,
                        allowsRangeOverride: allowsRangeOverride)
        .disabled(!enabled)
        .onChange(of: value) { _, _ in onChanged() }
        .accessibilityLabel(label)
        .accessibilityValue(formattedValue)
    }

    private var formattedValue: String {
        valueFormat?(value) ?? String(format: "%.2f", value)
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
    var onEditingChanged: (Bool) -> Void = { _ in }

    /// Shared by the slider and the readout above it so both see one override.
    private var rangeKey: String { "\(title)|\(Double(range.lowerBound))...\(Double(range.upperBound))" }

    var body: some View {
        #if os(iOS)
        ParameterSlider(value: $value, in: range, step: step, title: title, display: display,
                        onEditingChanged: onEditingChanged)
            .tint(tint)
            .help(helpText ?? "")
        #else
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Text(title)
                    .font(.caption)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                Spacer(minLength: 4)
                ParameterValueField($value, in: range, step: step, display: display,
                                    rangeKey: rangeKey, onEditingChanged: onEditingChanged)
                    .font(.caption.weight(.bold))
                    .monospacedDigit()
                    .foregroundStyle(display == "Off" ? Color.secondary : tint)
            }

            ParameterSlider(value: $value, in: range, step: step, title: title, display: display,
                            rangeKey: rangeKey, showsValue: false, onEditingChanged: onEditingChanged)
            .tint(tint)
            .controlSize(.small)
            .accessibilityLabel(title)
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
            Text(label)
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

    private var focusedFrames: [CGRect] {
        frames.keys.sorted { $0.uuidString < $1.uuidString }
            .filter { preview.isEditing($0) }
            .compactMap { frames[$0] }
    }

    func body(content: Content) -> some View {
        let activeFrames = focusedFrames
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
    }
}
