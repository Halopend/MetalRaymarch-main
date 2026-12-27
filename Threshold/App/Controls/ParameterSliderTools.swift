//
//  ParameterSliderTools.swift
//  Threshold
//
//  Shared tooling for every `ParameterSlider`: a value readout that can be
//  double-clicked to type a value, and an opt-in mode for overriding a
//  slider's minimum and maximum.
//

import SwiftUI
#if os(macOS)
import AppKit
#endif

// MARK: - Range editing state

/// UI state for the slider tools: whether range editing is showing, and the
/// persisted overrides keyed by slider.
@Observable
@MainActor
final class ParameterSliderTools {
    static let shared = ParameterSliderTools(defaults: .standard, publishesToPipeline: true)

    enum Bound { case lower, upper }

    /// Session-only: range fields stay out of the way until asked for.
    var isEditingRanges = false
    /// True while the Option key is held (macOS): range fields show
    /// temporarily without turning range editing on.
    private(set) var isOptionHeld = false
    /// Holding Option for `optionLockDelay` pins the range fields open;
    /// a quick tap of Option unpins them.
    private(set) var isOptionLocked = false
    static let optionLockDelay: Duration = .seconds(1.5)
    /// Range fields being typed into; they stay visible after Option is released.
    /// Tracked by field identity so a field that vanishes can never leave a stale count.
    private(set) var focusedBoundFields: Set<UUID> = []
    /// Bumped per slider when its range is reset, so open fields drop their typed text.
    private(set) var resetGenerations: [String: Int] = [:]
    /// Bumped to make every range field give up keyboard focus, which is
    /// what otherwise keeps the fields on screen.
    private(set) var focusDismissals = 0
    @ObservationIgnored private var refusesFieldFocusUntil = Date.distantPast

    /// Takes keyboard focus out of the range fields, so they can hide.
    ///
    /// Clears the record directly rather than waiting for each field to
    /// report that it lost focus, and for a moment refuses new focus: when a
    /// field gives focus up, the system can hand it straight to the next
    /// field along (the other end of the same slider), which would keep the
    /// fields on screen with no way to dismiss them.
    func dismissFieldFocus() {
        refusesFieldFocusUntil = Date().addingTimeInterval(0.4)
        focusedBoundFields.removeAll()
        focusDismissals += 1
    }

    /// True just after `dismissFieldFocus()`. A field that gains focus now
    /// was handed it by the system, not chosen by the user.
    var isRefusingFieldFocus: Bool { Date() < refusesFieldFocusUntil }

    var hasFocusedField: Bool { !focusedBoundFields.isEmpty }

    /// Whether sliders currently show their minimum and maximum fields.
    var showsRanges: Bool { isEditingRanges || isOptionHeld || isOptionLocked || !focusedBoundFields.isEmpty }

    func boundFieldFocusChanged(_ id: UUID, focused: Bool) {
        if focused { focusedBoundFields.insert(id) } else { focusedBoundFields.remove(id) }
    }

    #if os(macOS)
    @ObservationIgnored private var flagsMonitor: Any?
    @ObservationIgnored private var lockTask: Task<Void, Never>?
    @ObservationIgnored private var pressWasLockedAtStart = false
    @ObservationIgnored private var pressBeganWithFieldFocused = false

    private func installOptionMonitor() {
        flagsMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            let held = event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .option
            self?.optionChanged(held: held)
            return event
        }
    }

    private func optionChanged(held: Bool) {
        guard held != isOptionHeld else { return }
        isOptionHeld = held
        lockTask?.cancel()
        if held {
            pressWasLockedAtStart = isOptionLocked
            pressBeganWithFieldFocused = !focusedBoundFields.isEmpty
            guard !isOptionLocked else { return }
            lockTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: Self.optionLockDelay)
                guard !Task.isCancelled, let self, self.isOptionHeld else { return }
                self.isOptionLocked = true
            }
        } else if pressWasLockedAtStart {
            // A press that began while pinned unpins on release, and takes
            // focus out of any field so the fields actually go away.
            isOptionLocked = false
            pressWasLockedAtStart = false
            dismissFieldFocus()
        } else if pressBeganWithFieldFocused, !isOptionLocked {
            // A tap of Option while typing in a field dismisses it. A press
            // that began before the field was clicked does not: that is the
            // hold-Option, click, release, type flow.
            dismissFieldFocus()
        }
    }
    #endif
    private(set) var overrides: [String: ParameterRangeOverride]

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let publishesToPipeline: Bool

    init(defaults: UserDefaults, publishesToPipeline: Bool = false) {
        self.defaults = defaults
        self.publishesToPipeline = publishesToPipeline
        self.overrides = ParameterRangeOverrides.load(from: defaults)
        #if os(macOS)
        if publishesToPipeline { installOptionMonitor() }
        #endif
    }

    var hasOverrides: Bool { !overrides.isEmpty }

    func isOverridden(_ key: String) -> Bool { overrides[key] != nil }

    func effectiveRange(for key: String?, default base: ClosedRange<Double>,
                        minimum: Float? = nil) -> ClosedRange<Double> {
        guard let key, let override = overrides[key] else { return base }
        if ParameterRangeOverrides.isHardLimited(key) {
            return ParameterRangeOverrides.raisedRange(for: key, default: base, override: override)
        }
        let range = override.applied(to: base)
        guard let minimum else { return range }
        let lower = max(range.lowerBound, Double(minimum))
        return lower < range.upperBound ? lower...range.upperBound : base
    }

    /// Sets one end of a slider's range. Passing `nil`, or the built-in bound,
    /// removes the override on that side. Returns `false` and changes nothing
    /// if the result would not be a valid range. A safety-limited control
    /// accepts only a raised maximum, held to its ceiling.
    @discardableResult
    func setBound(_ bound: Bound, to value: Double?, for key: String,
                  default base: ClosedRange<Double>) -> Bool {
        var override = overrides[key] ?? ParameterRangeOverride()
        var proposed = value
        if ParameterRangeOverrides.isHardLimited(key) {
            guard bound == .upper, ParameterRangeOverrides.raisableMaximum(for: key) != nil,
                  value?.isFinite ?? true else { return false }
            override.lower = nil
            proposed = value.map {
                ParameterRangeOverrides.raisedRange(for: key, default: base,
                                                    override: .init(lower: nil, upper: $0)).upperBound
            }
        }
        if let candidate = proposed {
            guard candidate.isFinite else { return false }
            let builtIn = bound == .lower ? base.lowerBound : base.upperBound
            if candidate == builtIn { proposed = nil }
        }
        switch bound {
        case .lower: override.lower = proposed
        case .upper: override.upper = proposed
        }
        let lower = override.lower ?? base.lowerBound
        let upper = override.upper ?? base.upperBound
        guard lower < upper else { return false }
        overrides[key] = override.isEmpty ? nil : override
        persist()
        return true
    }

    func reset(_ key: String) {
        resetGenerations[key, default: 0] += 1
        guard overrides[key] != nil else { return }
        overrides[key] = nil
        persist()
    }

    func resetAll() {
        for key in overrides.keys { resetGenerations[key, default: 0] += 1 }
        guard !overrides.isEmpty else { return }
        overrides.removeAll()
        persist()
    }

    private func persist() {
        ParameterRangeOverrides.save(overrides, to: defaults)
        if publishesToPipeline { ParameterRangeOverrides.publish(overrides) }
    }
}

// MARK: - Value text

/// Maps between a slider's stored value and the number a person reads and
/// types. Most sliders are `.raw`; a slider shown as "35%" over a 0...1 value
/// is `.percent`.
struct ParameterValueEntry: Sendable {
    var toEntry: @Sendable (Double) -> Double
    var fromEntry: @Sendable (Double) -> Double
    /// False for curved mappings that may fold back on themselves, where
    /// min/max overrides have no clear meaning. A monotonic curve keeps it:
    /// its bounds are typed in entry units and stored as slider positions.
    var allowsRangeOverride = true

    static let raw = ParameterValueEntry(toEntry: { $0 }, fromEntry: { $0 })
    static let percent = scaled(by: 100)

    static func scaled(by scale: Double) -> ParameterValueEntry {
        ParameterValueEntry(toEntry: { $0 * scale }, fromEntry: { $0 / scale })
    }

    /// `monotonic`: the mapping only ever rises (or only falls), so a min/max
    /// in entry units maps to one slider position each.
    static func custom(toEntry: @escaping @Sendable (Double) -> Double,
                       fromEntry: @escaping @Sendable (Double) -> Double,
                       monotonic: Bool = false) -> ParameterValueEntry {
        ParameterValueEntry(toEntry: toEntry, fromEntry: fromEntry, allowsRangeOverride: monotonic)
    }

    /// Display scales this app's readouts use: plain, percent / centimetres,
    /// milliseconds.
    private static let knownScales: [Double] = [1, 100, 1000]

    /// Works out the scale a readout applies by comparing a formatted sample
    /// with the value it was made from, so typing matches what is shown.
    static func inferred(display: String?, value: Double) -> ParameterValueEntry {
        guard let display else { return .raw }
        if let shown = ParameterValueText.parse(display), abs(shown) >= 3, value != 0 {
            let ratio = shown / value
            if let scale = knownScales.first(where: { abs(ratio / $0 - 1) < 0.15 }) {
                return scale == 1 ? .raw : .scaled(by: scale)
            }
            return .raw
        }
        return display.contains("%") ? .percent : .raw
    }

    /// Same, sampling the formatter at the end of the range so the answer does
    /// not depend on the current value.
    static func inferred(format: (Double) -> String, range: ClosedRange<Double>) -> ParameterValueEntry {
        let probe = abs(range.upperBound) >= abs(range.lowerBound) ? range.upperBound : range.lowerBound
        return inferred(display: format(probe), value: probe)
    }
}

enum ParameterValueText {
    /// Decimal places that keep roughly three significant steps across `range`.
    static func decimals(for range: ClosedRange<Double>, step: Double? = nil) -> Int {
        if let step, step > 0, step == step.rounded() { return 0 }
        let span = range.upperBound - range.lowerBound
        guard span.isFinite, span > 0 else { return 2 }
        if span >= 1000 { return 0 }
        if span >= 100 { return 1 }
        return min(5, max(2, Int((2 - log10(span)).rounded(.up))))
    }

    /// The readout in the reader's region: "0.25" in Toronto, "0,25" in Montréal.
    static func string(_ value: Double, decimals: Int, locale: Locale = .current) -> String {
        value.formatted(.number.precision(.fractionLength(decimals)).grouping(.never).locale(locale))
    }

    /// Text placed in the field when editing starts: enough precision to
    /// round-trip, without trailing zeros.
    static func entryString(_ value: Double, decimals: Int, locale: Locale = .current) -> String {
        let text = value.formatted(.number.precision(.fractionLength(0...entryDecimals(decimals)))
            .grouping(.never).locale(locale))
        return text == "-0" || text == "\u{2212}0" ? "0" : text
    }

    /// Decimal places offered while typing: two past the readout, within what
    /// a `Float` parameter can hold.
    static func entryDecimals(_ decimals: Int) -> Int { min(6, decimals + 2) }

    /// The widest text a value in `range` can take at full entry precision,
    /// as zeros. Sizes a field to the digits it supports, in whatever font it
    /// is drawn with. `extraIntegerDigits` leaves room for a range bound that
    /// is being widened past the built-in one.
    static func entryTemplate(for range: ClosedRange<Double>, decimals: Int,
                              extraIntegerDigits: Int = 0) -> String {
        let places = entryDecimals(decimals)
        let largest = max(abs(range.lowerBound), abs(range.upperBound))
        let integerDigits = max(1, String(format: "%.0f", largest.rounded(.down)).count) + extraIntegerDigits
        let signed = range.lowerBound < 0 || extraIntegerDigits > 0
        return (signed ? "-" : "") + String(repeating: "0", count: integerDigits)
            + (places > 0 ? (Locale.current.decimalSeparator ?? ".") + String(repeating: "0", count: places) : "")
    }

    /// Reads the first number in `text`, ignoring units ("35%", "1.5s",
    /// "12 cm") and accepting a decimal comma. Also reads digits from other
    /// scripts (Arabic-Indic, Devanagari…), the Arabic decimal and grouping
    /// signs, spaces that group digits ("1 234,5"), and, where the region
    /// writes "1.234,5", points that group digits.
    static func parse(_ text: String, locale: Locale = .current) -> Double? {
        var normalized = String(text.map { character -> Character in
            guard !character.isASCII, let scalar = character.unicodeScalars.first,
                  character.unicodeScalars.count == 1,
                  scalar.properties.numericType == .decimal,
                  let digit = character.wholeNumberValue else { return character }
            return Character(String(digit))
        })
        normalized = normalized
            .replacingOccurrences(of: "\u{2212}", with: "-")
            .replacingOccurrences(of: "\u{066B}", with: ".")
            .replacingOccurrences(of: "\u{066C}", with: "")
            .replacingOccurrences(of: #"(?<=\d)[\x{00A0}\x{202F}\x{2009} ](?=\d{3}(?!\d))"#,
                                  with: "", options: .regularExpression)
        if locale.decimalSeparator == ",", normalized.contains(",") {
            normalized = normalized.replacingOccurrences(of: #"(?<=\d)\.(?=\d{3}(?!\d))"#,
                                                         with: "", options: .regularExpression)
        }
        if locale.decimalSeparator != ",", normalized.contains("."), normalized.contains(",") {
            normalized = normalized.replacingOccurrences(of: #"(?<=\d),(?=\d{3}(?!\d))"#,
                                                         with: "", options: .regularExpression)
        }
        normalized = normalized.replacingOccurrences(of: ",", with: ".")
        guard let match = normalized.range(
            of: #"[-+]?(?:[0-9]+\.?[0-9]*|\.[0-9]+)(?:[eE][-+]?[0-9]+)?"#,
            options: .regularExpression
        ) else { return nil }
        guard let value = Double(normalized[match]), value.isFinite else { return nil }
        return value
    }

    /// The stored value for typed text: converted, clamped to `range`, and
    /// snapped to `step`.
    static func resolve(_ text: String, entry: ParameterValueEntry,
                        range: ClosedRange<Double>, step: Double?) -> Double? {
        guard let typed = parse(text) else { return nil }
        var value = entry.fromEntry(typed)
        guard value.isFinite else { return nil }
        if let step, step > 0 {
            value = range.lowerBound + ((value - range.lowerBound) / step).rounded() * step
        }
        return min(range.upperBound, max(range.lowerBound, value))
    }
}

// MARK: - Menu hold

/// Keeps a transient control surface open while one of the tool text fields
/// has keyboard focus, the same way an active slider drag does.
private struct MenuHoldWhileActive: ViewModifier {
    @Environment(\.menuAdjustmentActions) private var menuActions
    let isActive: Bool
    @State private var isHolding = false

    func body(content: Content) -> some View {
        content
            .onChange(of: isActive, initial: true) { _, active in setHolding(active) }
            .onDisappear { setHolding(false) }
    }

    private func setHolding(_ holding: Bool) {
        guard holding != isHolding else { return }
        isHolding = holding
        if holding { menuActions.begin() } else { menuActions.end() }
    }
}

// MARK: - Value field

/// A value readout that turns into a text field when double-clicked (or
/// double-tapped). Text styling comes from the surrounding view.
struct ParameterValueField: View {
    @Binding var value: Double
    /// The range typed values are clamped to.
    let range: ClosedRange<Double>
    var step: Double?
    var display: String?
    var entry: ParameterValueEntry?
    /// Set to let the context menu reset this slider's range override.
    var rangeKey: String?
    var isEntering: Binding<Bool>?
    var onEditingChanged: (Bool) -> Void = { _ in }
    /// The span the slider's track currently shows, when it is zoomed in.
    /// The default readout gains decimals to match, so fine changes show.
    var readoutRange: ClosedRange<Double>?
    /// What typed values are clamped to, when wider than `range`: the reach
    /// of a slider that can zoom out past its range.
    var typedRange: ClosedRange<Double>?

    @State private var localIsEntering = false
    @State private var text = ""
    @State private var fieldID = UUID()
    @FocusState private var isFocused: Bool

    private var tools: ParameterSliderTools { .shared }
    private var entering: Bool { isEntering?.wrappedValue ?? localIsEntering }

    private var resolvedEntry: ParameterValueEntry {
        entry ?? .inferred(display: display, value: value)
    }

    /// The slider's range in the units that are typed.
    private var entryRange: ClosedRange<Double> {
        let entry = resolvedEntry
        let lower = entry.toEntry(range.lowerBound), upper = entry.toEntry(range.upperBound)
        return min(lower, upper)...max(lower, upper)
    }

    private var entryDecimals: Int {
        let entry = resolvedEntry
        return ParameterValueText.decimals(for: entryRange,
                                           step: step.map { abs(entry.toEntry($0) - entry.toEntry(0)) })
    }

    private var readout: String {
        display ?? ParameterValueText.string(
            value, decimals: ParameterValueText.decimals(for: readoutRange ?? range, step: step)
        )
    }

    var body: some View {
        // The readout keeps its place while editing so the row does not reflow.
        Text(readout)
            .opacity(entering ? 0 : 1)
            .overlay(alignment: .trailing) {
                if entering { editor }
            }
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { setEntering(true) }
        .contextMenu { toolsMenu }
        .modifier(MenuHoldWhileActive(isActive: entering))
        .help("Double-click to type a value")
        .accessibilityHidden(!entering)
    }

    /// Sized to the digits this slider accepts rather than to the readout, so
    /// it may extend left over the end of the track while open.
    private var editor: some View {
        Text(ParameterValueText.entryTemplate(for: entryRange, decimals: entryDecimals))
            .hidden()
            .overlay {
                TextField("Value", text: $text)
                    .textFieldStyle(.plain)
                    .multilineTextAlignment(.trailing)
                    .labelsHidden()
                    .focused($isFocused)
                    .modifier(NumericEntryKeyboard(text: $text, isFocused: $isFocused))
            }
            .fixedSize()
            .padding(.horizontal, 4)
            .padding(.vertical, 1)
            .background(.background, in: RoundedRectangle(cornerRadius: 4))
            .overlay(RoundedRectangle(cornerRadius: 4).stroke(.tint, lineWidth: 1))
            .foregroundStyle(.primary)
            .onSubmit { commit() }
            #if os(macOS)
            .onExitCommand { cancel() }
            #endif
            .onAppear {
                text = ParameterValueText.entryString(resolvedEntry.toEntry(value), decimals: entryDecimals)
                isFocused = true
            }
            .onChange(of: isFocused) { _, focused in
                if !focused { commit() }
            }
    }

    @ViewBuilder
    private var toolsMenu: some View {
        Button("Enter Value…") { setEntering(true) }
        Divider()
        Toggle("Edit Slider Ranges", isOn: Binding(
            get: { tools.isEditingRanges },
            set: { tools.isEditingRanges = $0 }
        ))
        if let rangeKey, tools.isOverridden(rangeKey) {
            Button("Reset This Slider's Range") { tools.reset(rangeKey) }
        }
    }

    private func setEntering(_ entering: Bool) {
        if let isEntering { isEntering.wrappedValue = entering } else { localIsEntering = entering }
    }

    private func commit() {
        guard entering else { return }
        if let resolved = ParameterValueText.resolve(text, entry: resolvedEntry,
                                                     range: typedRange ?? range, step: step),
           resolved != value {
            // Mirror a slider drag so controls that commit on release still do.
            onEditingChanged(true)
            value = resolved
            onEditingChanged(false)
        }
        setEntering(false)
    }

    private func cancel() {
        guard entering else { return }
        setEntering(false)
    }
}

extension ParameterValueField {
    /// For rows that place their own readout apart from the slider. Pass the
    /// slider's `rangeKey` so typed values honour its range override.
    init<V: BinaryFloatingPoint>(_ value: Binding<V>, in range: ClosedRange<V>, step: V? = nil,
                                 display: String? = nil, entry: ParameterValueEntry? = nil,
                                 rangeKey: String? = nil, allowsExtendedValues: Bool = false,
                                 onEditingChanged: @escaping (Bool) -> Void = { _ in }) {
        let base = Double(range.lowerBound)...Double(range.upperBound)
        self.init(
            value: Binding(get: { Double(value.wrappedValue) }, set: { value.wrappedValue = V($0) }),
            range: ParameterSliderTools.shared.effectiveRange(for: rangeKey, default: base),
            step: step.map { Double($0) }, display: display, entry: entry,
            rangeKey: rangeKey, onEditingChanged: onEditingChanged,
            typedRange: allowsExtendedValues ? ParameterRangeOverrides.extendedRange(including: base) : nil
        )
    }
}

// MARK: - Range fields

/// Minimum and maximum fields shown under a slider while range editing is on.
struct ParameterRangeBoundsRow: View {
    let rangeKey: String
    let defaultRange: ClosedRange<Double>
    var entry: ParameterValueEntry = .raw

    private var tools: ParameterSliderTools { .shared }

    var body: some View {
        let override = tools.overrides[rangeKey]
        HStack(spacing: 6) {
            // A safety-limited control can only have its maximum raised.
            if !ParameterRangeOverrides.isHardLimited(rangeKey) {
                ParameterRangeBoundField(rangeKey: rangeKey, bound: .lower, defaultRange: defaultRange,
                                         entry: entry, isOverridden: override?.lower != nil)
            }
            Spacer(minLength: 4)
            if override != nil {
                Button {
                    tools.reset(rangeKey)
                } label: {
                    // Spelled out where there is room between the two fields.
                    ViewThatFits(in: .horizontal) {
                        Label("Reset min/max", systemImage: "arrow.counterclockwise")
                            .labelStyle(.titleAndIcon)
                            .lineLimit(1)
                            .fixedSize()
                        Image(systemName: "arrow.counterclockwise")
                    }
                }
                .buttonStyle(.borderless)
                .help("Reset this slider's minimum and maximum to the built-in range")
                .accessibilityLabel("Reset minimum and maximum")
            }
            Spacer(minLength: 4)
            ParameterRangeBoundField(rangeKey: rangeKey, bound: .upper, defaultRange: defaultRange,
                                     entry: entry, isOverridden: override?.upper != nil)
        }
        .font(.caption2.monospacedDigit())
    }
}

private struct ParameterRangeBoundField: View {
    @Environment(\.sliderMinimum) private var sliderMinimum
    let rangeKey: String
    let bound: ParameterSliderTools.Bound
    let defaultRange: ClosedRange<Double>
    let entry: ParameterValueEntry
    let isOverridden: Bool

    @State private var text = ""
    @State private var selection: TextSelection?
    @State private var fieldID = UUID()
    @FocusState private var isFocused: Bool

    private var tools: ParameterSliderTools { .shared }

    private var current: Double {
        let range = tools.effectiveRange(for: rangeKey, default: defaultRange, minimum: sliderMinimum)
        return bound == .lower ? range.lowerBound : range.upperBound
    }

    private var entryRange: ClosedRange<Double> {
        let lower = entry.toEntry(defaultRange.lowerBound), upper = entry.toEntry(defaultRange.upperBound)
        return min(lower, upper)...max(lower, upper)
    }

    private var decimals: Int { ParameterValueText.decimals(for: entryRange) }

    private var helpText: Text {
        if bound == .lower { return Text("Slider minimum") }
        if let raisable = ParameterRangeOverrides.raisableMaximum(for: rangeKey) {
            let ceiling = ParameterValueText.entryString(entry.toEntry(raisable.ceiling), decimals: decimals)
            return Text("Slider maximum, up to \(ceiling)")
        }
        return Text("Slider maximum")
    }

    private var currentText: String {
        ParameterValueText.entryString(entry.toEntry(current), decimals: decimals)
    }

    /// Two integer digits and a sign beyond the built-in range: room to widen
    /// a hundredfold in either direction.
    private var template: String {
        ParameterValueText.entryTemplate(for: entryRange, decimals: decimals, extraIntegerDigits: 2)
    }

    var body: some View {
        Text(template)
            .hidden()
            .overlay {
                TextField(bound == .lower ? "Min" : "Max", text: $text, selection: $selection)
                    .textFieldStyle(.plain)
                    .multilineTextAlignment(bound == .lower ? .leading : .trailing)
                    .labelsHidden()
                    .focused($isFocused)
                    .modifier(NumericEntryKeyboard(text: $text, isFocused: $isFocused))
            }
            .fixedSize()
            .padding(.horizontal, 4)
            .padding(.vertical, 2)
            .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 4))
            .overlay(
                RoundedRectangle(cornerRadius: 4)
                    .stroke(isOverridden ? Color.orange.opacity(0.8) : Color.clear, lineWidth: 1)
            )
            .foregroundStyle(isOverridden ? Color.orange : Color.secondary)
            .onSubmit {
                // Return applies the bound and leaves the field, so the range
                // fields can hide again.
                commit()
                isFocused = false
                tools.dismissFieldFocus()
            }
            #if os(macOS)
            .onExitCommand {
                text = currentText
                isFocused = false
                tools.dismissFieldFocus()
            }
            #endif
            .onChange(of: tools.focusDismissals) { _, _ in
                if isFocused { isFocused = false }
            }
            .onAppear { text = currentText }
            .onChange(of: currentText) { _, updated in
                if !isFocused { text = updated }
            }
            .onChange(of: isFocused) { _, focused in
                if focused, tools.isRefusingFieldFocus {
                    // Handed on by the system after a dismissal; give it back.
                    isFocused = false
                    return
                }
                tools.boundFieldFocusChanged(fieldID, focused: focused)
                if focused {
                    // Caret at the end so Backspace edits without moving it first.
                    // Deferred a turn so it lands after the system places the
                    // caret where the click or tap was.
                    DispatchQueue.main.async {
                        selection = TextSelection(insertionPoint: text.endIndex)
                    }
                } else {
                    commit()
                }
            }
            .onChange(of: tools.resetGenerations[rangeKey] ?? 0) { _, _ in
                // Discard typed text first so losing focus doesn't re-apply it.
                text = currentText
                isFocused = false
            }
            .onDisappear { tools.boundFieldFocusChanged(fieldID, focused: false) }
            .modifier(MenuHoldWhileActive(isActive: isFocused))
            .help(helpText)
            .accessibilityLabel(bound == .lower ? "Slider minimum" : "Slider maximum")
    }

    private func commit() {
        defer { text = currentText }
        guard text != currentText else { return }
        // An emptied field means "back to the built-in bound".
        if text.trimmingCharacters(in: .whitespaces).isEmpty {
            tools.setBound(bound, to: nil, for: rangeKey, default: defaultRange)
            return
        }
        guard let typed = ParameterValueText.parse(text) else { return }
        let value = entry.fromEntry(typed)
        if let sliderMinimum, value < Double(sliderMinimum) { return }
        tools.setBound(bound, to: value, for: rangeKey, default: defaultRange)
    }
}

// MARK: - Numeric keyboard

/// Decimal keypad on iOS. The keypad has no minus or return key, so a
/// keyboard toolbar adds a sign toggle and Done (which commits by ending focus).
struct NumericEntryKeyboard: ViewModifier {
    @Binding var text: String
    var isFocused: FocusState<Bool>.Binding

    func body(content: Content) -> some View {
        #if os(macOS)
        content
        #elseif os(visionOS)
        // visionOS has no keyboard toolbar placement; its system keyboard
        // carries its own minus and return keys.
        content
            .keyboardType(.numbersAndPunctuation)
        #else
        content
            .keyboardType(.decimalPad)
            .toolbar {
                if isFocused.wrappedValue {
                    ToolbarItemGroup(placement: .keyboard) {
                        Button("\u{00B1}") { toggleSign() }
                            .accessibilityLabel("Toggle sign")
                        Spacer()
                        Button("Done") { isFocused.wrappedValue = false }
                    }
                }
            }
        #endif
    }

    private func toggleSign() {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("-") { text = String(trimmed.dropFirst()) }
        else if trimmed.hasPrefix("\u{2212}") { text = String(trimmed.dropFirst()) }
        else { text = "-" + trimmed }
    }
}
