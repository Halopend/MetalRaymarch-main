import SwiftUI

/// Lays an effect's controls out by its `EffectControlLayout`: controls
/// declared before any section on top, then the sections, as tabs when there
/// are two or more. `row` draws one plain parameter; pads and colours are
/// drawn here from `value`.
struct EffectControlLayoutView<Row: View>: View {
    let effect: EmbeddedFormula
    let value: (Int) -> Binding<Float>
    /// The key a parameter's slider keeps its range override under, when it
    /// has one, so a pad's value fields take the same extended values.
    var rangeKey: (FormulaParamDescriptor) -> String? = { _ in nil }
    /// The effect's Use Scene Colors switch, for a colour group that offers it.
    var sceneColors: Binding<Bool>? = nil
    @ViewBuilder let row: (FormulaParamDescriptor) -> Row
    @State private var selectedSection: [String: String] = [:]

    var body: some View {
        let layout = effect.controlLayout
        let named = layout.named
        items(layout.leading)
        if layout.usesTabs {
            let current = named.first { $0.id == selectedSection[effect.id] } ?? named[0]
            LayoutSectionPicker(titles: named.map(\.id),
                                selection: Binding(get: { current.id }, set: { selectedSection[effect.id] = $0 }))
            items(current.items)
        } else {
            ForEach(named) { section in
                Text((section.title ?? "").localizedDisplay)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.top, 4)
                items(section.items)
            }
        }
    }

    private func parameter(_ index: Int) -> FormulaParamDescriptor? {
        effect.params.first { $0.index == index }
    }

    @ViewBuilder private func items(_ items: [EffectControlLayout.Item]) -> some View {
        ForEach(items) { item in
            switch item {
            case .parameter(let index):
                if let descriptor = parameter(index) {
                    if let choices = descriptor.choices {
                        EffectChoiceRow(name: descriptor.name, choices: choices, value: value(index))
                    } else {
                        row(descriptor)
                    }
                }
            case .pad(let pad):
                if let x = parameter(pad.x), let y = parameter(pad.y) {
                    EffectPadControl(title: pad.title, gradient: pad.gradient, flipY: pad.flipY,
                                     x: x.onPad(spanning: pad.xRange), y: y.onPad(spanning: pad.yRange),
                                     xValue: value(pad.x), yValue: value(pad.y),
                                     xRangeKey: rangeKey(x), yRangeKey: rangeKey(y))
                }
            case .color(let color):
                if parameter(color.red) != nil, parameter(color.green) != nil, parameter(color.blue) != nil {
                    EffectColorControl(title: color.title, red: value(color.red), green: value(color.green),
                                       blue: value(color.blue),
                                       sceneColors: color.offersSceneColors ? sceneColors : nil)
                }
            case .range(let range):
                if let lower = parameter(range.lower), let upper = parameter(range.upper) {
                    EffectRangeControl(title: range.title, lower: value(range.lower), upper: value(range.upper),
                                       bounds: min(lower.min, upper.min)...max(lower.max, upper.max))
                }
            }
        }
    }
}

/// Two parameters as the ends of one bar, under its name: the panel can be
/// too narrow for the name beside it.
struct EffectRangeControl: View {
    let title: String
    @Binding var lower: Float
    @Binding var upper: Float
    let bounds: ClosedRange<Float>

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title.localizedDisplay).font(.subheadline).accessibilityHidden(true)
            RangeBarRow(label: title, lower: $lower, upper: $upper, bounds: bounds, labelWidth: 0)
        }
    }
}

/// The sections of a layout as tabs where they fit; in a narrow panel (Metal
/// Studio's side panel) the same choice as a menu, so the panel keeps its width.
struct LayoutSectionPicker: View {
    let titles: [String]
    @Binding var selection: String
    /// The width the tabs have to fit in; wide until measured.
    @State private var width: CGFloat = 400
    /// The room the tab titles need side by side.
    @State private var tabsWidth: CGFloat = 0

    var body: some View {
        // A segmented control draws its labels over each other rather
        // than report that it doesn't fit, so the titles are measured.
        // The width on offer is read from an empty row: the tabs' own
        // row grows past it when they overflow, and would never switch.
        VStack(alignment: .leading, spacing: 0) {
            Color.clear.frame(maxWidth: .infinity).frame(height: 0)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            Group {
                if width >= tabsWidth {
                    picker.pickerStyle(.segmented)
                } else {
                    picker.pickerStyle(.menu)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(alignment: .leading) {
                HStack(spacing: 0) {
                    ForEach(titles, id: \.self) { title in
                        Text(title.localizedDisplay).padding(.horizontal, 12)
                    }
                }
                .fixedSize()
                .hidden()
                .accessibilityHidden(true)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { tabsWidth = $0 }
            }
        }
    }

    private var picker: some View {
        Picker("Section", selection: $selection) {
            ForEach(titles, id: \.self) { title in
                Text(title.localizedDisplay).tag(title)
            }
        }
        .labelsHidden()
    }
}

/// A parameter that is a pick from named values, as a menu.
struct EffectChoiceRow: View {
    let name: String
    let choices: [FormulaParamChoice]
    @Binding var value: Float

    var body: some View {
        HStack(spacing: 8) {
            Text(name.localizedDisplay).font(.subheadline).lineLimit(1)
            Spacer(minLength: 8)
            // A value between two choices (an older scene) shows as the nearest.
            Picker(name.localizedDisplay, selection: Binding(
                get: { choices.min { abs($0.value - value) < abs($1.value - value) }?.value ?? value },
                set: { value = $0 })) {
                ForEach(choices, id: \.value) { choice in
                    Text(choice.label.localizedDisplay).tag(choice.value)
                }
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .fixedSize()
        }
        .frame(minHeight: 32)
    }
}

/// Two parameters on one square: across is `x`, up is `y`. Double-click
/// returns both to their defaults; the fields beside it take exact values.
struct EffectPadControl: View {
    let title: String
    let gradient: EffectControlLayout.PadGradient
    var flipY = false
    let x: FormulaParamDescriptor
    let y: FormulaParamDescriptor
    @Binding var xValue: Float
    @Binding var yValue: Float
    var xRangeKey: String? = nil
    var yRangeKey: String? = nil
    /// Off where the rows around the pad already name and edit both values.
    var showsTitle = true
    var showsFields = true
    private let side: CGFloat = 132
    /// Falls back to false when the system cancels the drag.
    @GestureState private var isDragging = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if showsTitle {
                Text(title.localizedDisplay).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            }
            if showsFields { padWithFields } else { pad }
        }
        .padding(showsFields ? 8 : 0)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(showsFields ? 0.06 : 0)))
        .directControlFocus(isEditing: isDragging)
    }

    /// Fields beside the pad, or under it in a narrow panel.
    private var padWithFields: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 12) {
                pad
                VStack(alignment: .leading, spacing: 8) {
                    field(x, $xValue, xRangeKey)
                    field(y, $yValue, yRangeKey)
                }
                Spacer(minLength: 0)
            }
            VStack(alignment: .leading, spacing: 8) {
                pad
                field(x, $xValue, xRangeKey)
                field(y, $yValue, yRangeKey)
            }
        }
    }

    private func fraction(_ value: Float, _ parameter: FormulaParamDescriptor) -> CGFloat {
        CGFloat(min(max((value - parameter.min) / (parameter.max - parameter.min), 0), 1))
    }

    private func snapped(_ fraction: CGFloat, _ parameter: FormulaParamDescriptor) -> Float {
        let raw = parameter.min + Float(min(max(fraction, 0), 1)) * (parameter.max - parameter.min)
        guard parameter.step > 0 else { return raw }
        let stepped = parameter.min + ((raw - parameter.min) / parameter.step).rounded() * parameter.step
        return min(max(stepped, parameter.min), parameter.max)
    }

    /// On touch screens the pad sits in a scrolling panel: a drag has to
    /// travel before it counts, so a swipe that starts on the pad still
    /// scrolls; a tap jumps the knob.
    #if os(macOS)
    private static let dragDistance: CGFloat = 0
    #else
    private static let dragDistance: CGFloat = 8
    #endif

    /// A value typed past the pad's range stays put until the pointer
    /// actually travels along its axis, so touching the pad to change one
    /// value does not pull the other back into range.
    /// The knob stays whole at the edges: values span the pad less this margin.
    private static let inset: CGFloat = 10
    private var travel: CGFloat { side - 2 * Self.inset }
    private func across(_ point: CGPoint) -> CGFloat { (point.x - Self.inset) / travel }
    private func down(_ point: CGPoint) -> CGFloat { (point.y - Self.inset) / travel }

    private func move(to point: CGPoint, moved: CGSize) {
        func inRange(_ value: Float, _ parameter: FormulaParamDescriptor) -> Bool {
            value >= parameter.min && value <= parameter.max
        }
        if inRange(xValue, x) || abs(moved.width) > 2 {
            xValue = snapped(across(point), x)
        }
        if inRange(yValue, y) || abs(moved.height) > 2 {
            yValue = snapped(flipY ? down(point) : 1 - down(point), y)
        }
    }

    /// How far up the pad `y` sits, 0 at the bottom.
    private var height: CGFloat { flipY ? 1 - fraction(yValue, y) : fraction(yValue, y) }

    private var pad: some View {
        let shape = RoundedRectangle(cornerRadius: 8)
        return ZStack(alignment: .topLeading) {
            EffectPadBackground(gradient: gradient)
            Circle()
                .fill(Color.white)
                .overlay(Circle().strokeBorder(Color.black.opacity(0.7), lineWidth: 1.5))
                .frame(width: 16, height: 16)
                .offset(x: Self.inset + fraction(xValue, x) * travel - 8, y: Self.inset + (1 - height) * travel - 8)
                .allowsHitTesting(false)
        }
        .frame(width: side, height: side)
        .clipShape(shape)
        .overlay(shape.strokeBorder(Color.secondary.opacity(0.35), lineWidth: 1))
        .contentShape(shape)
        .gesture(DragGesture(minimumDistance: Self.dragDistance)
            .updating($isDragging) { _, dragging, _ in dragging = true }
            .onChanged { drag in
                move(to: drag.location, moved: drag.translation)
            })
        .simultaneousGesture(SpatialTapGesture().onEnded { tap in
            move(to: tap.location, moved: CGSize(width: side, height: side))
        })
        .simultaneousGesture(TapGesture(count: 2).onEnded {
            xValue = x.default
            yValue = y.default
        })
        // Read and set as the two sliders the pad stands for, so each value
        // can be reached with VoiceOver, Switch Control and the keyboard.
        .accessibilityRepresentation {
            Slider(value: $xValue, in: x.min...x.max) { Text(x.name.localizedDisplay) }
            Slider(value: $yValue, in: y.min...y.max) { Text(y.name.localizedDisplay) }
        }
        .help("Drag to set both values. Double-click to reset.")
    }

    private func field(_ parameter: FormulaParamDescriptor, _ binding: Binding<Float>, _ key: String?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(parameter.name.localizedDisplay).font(.caption).foregroundStyle(.secondary)
            ParameterValueField(binding, in: parameter.min...parameter.max, step: nil,
                                rangeKey: key, allowsExtendedValues: key != nil)
                .font(.caption)
                .monospacedDigit()
        }
    }
}

private struct EffectPadBackground: View {
    let gradient: EffectControlLayout.PadGradient

    var body: some View {
        switch gradient {
        case .none:
            Color.secondary.opacity(0.14)
        case .metal:
            // Across: mirror-sharp to rough. Up: plastic to metal.
            ZStack {
                LinearGradient(colors: [Color(white: 0.95), Color(white: 0.4)], startPoint: .leading, endPoint: .trailing)
                LinearGradient(colors: [Color(red: 0.75, green: 0.8, blue: 0.9).opacity(0.55), .clear],
                               startPoint: .top, endPoint: .bottom)
            }
        case .warmCool:
            ZStack {
                LinearGradient(colors: [Color(red: 0.62, green: 0.76, blue: 1), Color(red: 1, green: 0.85, blue: 0.63)],
                               startPoint: .leading, endPoint: .trailing)
                LinearGradient(colors: [.clear, Color.black.opacity(0.35)], startPoint: .top, endPoint: .bottom)
            }
        case .darkLight:
            LinearGradient(colors: [Color(white: 0.12), Color(white: 0.95)], startPoint: .bottomLeading, endPoint: .topTrailing)
        case .hue:
            ZStack {
                LinearGradient(colors: stride(from: 0.0, through: 1.0, by: 1.0 / 6).map { Color(hue: $0, saturation: 1, brightness: 1) },
                               startPoint: .leading, endPoint: .trailing)
                LinearGradient(colors: [.clear, .white], startPoint: .top, endPoint: .bottom)
            }
        }
    }
}

/// Three parameters (red, green, blue, each 0 to 1) as one colour well.
struct EffectColorControl: View {
    let title: String
    @Binding var red: Float
    @Binding var green: Float
    @Binding var blue: Float
    var sceneColors: Binding<Bool>? = nil

    var body: some View {
        if let sceneColors {
            let toggle = Toggle("Use Scene Colors", isOn: sceneColors).font(.caption).fixedSize()
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    well.disabled(sceneColors.wrappedValue).fixedSize()
                    Spacer(minLength: 12)
                    toggle
                }
                // The last resort has to wrap: nothing narrower follows it.
                VStack(alignment: .leading, spacing: 6) {
                    well.disabled(sceneColors.wrappedValue).fixedSize()
                    Toggle("Use Scene Colors", isOn: sceneColors).font(.caption)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .help("Uses the palette and Mapping Mode from Coloring. Turn off to let the effect supply its own colors.")
            #if !os(macOS)
            // No hover on touch screens: the explanation stays in view.
            Text("Uses the palette and Mapping Mode from Coloring. Turn off to let the effect supply its own colors.")
                .font(.caption2).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            #endif
        } else {
            well.frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// The numbers are sRGB-encoded, as the sliders and the popover both have them.
    private var color: Binding<SIMD3<Float>> {
        Binding(get: {
            SIMD3(red, green, blue)
        }, set: { color in
            red = color.x
            green = color.y
            blue = color.z
        })
    }

    private var well: some View {
        HStack(spacing: 8) {
            Text(title.localizedDisplay)
                .font(.caption)
                // The swatch carries the same name.
                .accessibilityHidden(true)
            PopoverColorPicker(title: title.localizedDisplay, color: color)
        }
    }
}

/// Says what the open scene names that this device does not have. The scene
/// still opens: a stand-in is drawn (a plain shape for a formula, the default
/// for an effect) and the scene keeps its reference, so it is whole again
/// once the formula or effect is back in the library.
struct MissingContentNotice: View {
    let missing: [FormulaReference]

    var body: some View {
        if !missing.isEmpty {
            Label {
                Text(message).fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "questionmark.diamond")
            }
            .font(.caption)
            .foregroundStyle(.orange)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
        }
    }

    private var message: String {
        if missing.count == 1, let only = missing.first {
            return String(localized: "“\(only.name.localizedDisplay)” is not on this device. A stand-in is shown until it is back; the scene keeps its link.")
        }
        return String(localized: "\(missing.count) items this scene uses are not on this device. Stand-ins are shown until they are back; the scene keeps its links.")
    }
}

/// Says that the effects library or the app has another version of an effect
/// than the one the open scene carries, and offers to switch to it. A linked
/// scene takes the latest version when it opens, so this shows for a scene
/// that embeds its effects, or when an effect changed while the scene was open.
struct EffectUpdateNotice: View {
    let appModel: AppModel
    let effect: EmbeddedFormula
    @State private var isWorking = false
    @State private var errorMessage: String?

    var body: some View {
        if appModel.effectCatalog.newerVersion(of: effect) != nil {
            VStack(alignment: .leading, spacing: 4) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { message.fixedSize(); Spacer(minLength: 8); button }
                    VStack(alignment: .leading, spacing: 4) { message; button }
                }
                if let errorMessage {
                    Text(errorMessage).font(.caption).foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var message: some View {
        Label("A different version of this effect is available.", systemImage: "arrow.triangle.2.circlepath")
            .font(.caption).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var button: some View {
        Button("Use Latest") {
            isWorking = true
            errorMessage = nil
            Task { @MainActor in
                defer { isWorking = false }
                switch await appModel.useLatestVersion(of: effect) {
                case .ready: break
                case .compileFailed(let error) where error is CancellationError: break
                case .invalid(let error), .compileFailed(let error): errorMessage = error.localizedDescription
                default: errorMessage = String(localized: "Open the renderer to apply this effect.")
                }
            }
        }
        .controlSize(.small)
        .disabled(isWorking)
        .help("Switches this scene to the version in the app or your effects library, keeping the values of controls both versions have.")
    }
}
