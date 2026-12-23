//
//  PopoverColorPicker.swift
//  Threshold
//
//  The app's own color picker: a swatch that opens a popover with a
//  saturation/brightness field, a hue strip, a hex field, and quick swatches.
//

import SwiftUI

/// A color swatch that edits an RGB color in a popover.
///
/// Used in place of SwiftUI's `ColorPicker`, whose system panel is a separate
/// window that the auto-hiding sidebar cannot reliably keep alive. The popover
/// is anchored to the swatch and holds the sidebar open while it is up.
struct PopoverColorPicker: View {
    let title: String
    @Binding var color: SIMD3<Float>
    var swatchSize = CGSize(width: 28, height: 18)
    /// Adds a Transparency slider (0 is the full color) under the hue strip.
    var transparency: Binding<Double>? = nil
    var onChanged: () -> Void = {}

    @Environment(\.menuAdjustmentActions) private var menuActions
    @State private var isPresented = false
    @State private var isHolding = false

    var body: some View {
        Button {
            isPresented.toggle()
        } label: {
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(Color(rgb: color))
                .overlay(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .strokeBorder(.primary.opacity(0.35), lineWidth: 1)
                )
                .frame(width: swatchSize.width, height: swatchSize.height)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(title)
        .accessibilityLabel(title)
        .accessibilityValue(ColorHex.string(from: color))
        .popover(isPresented: $isPresented) {
            ColorPickerPanel(title: title, color: $color, transparency: transparency, onChanged: onChanged)
                .presentationCompactAdaptation(.popover)
        }
        .onChange(of: isPresented) { _, presented in setHolding(presented) }
        .onDisappear { setHolding(false) }
    }

    /// Keeps the transient sidebar open while the popover is up, the same way
    /// an active slider drag does.
    private func setHolding(_ holding: Bool) {
        guard holding != isHolding else { return }
        isHolding = holding
        if holding { menuActions.begin() } else { menuActions.end() }
    }
}

// MARK: - Panel

private struct ColorPickerPanel: View {
    let title: String
    @Binding var color: SIMD3<Float>
    let transparency: Binding<Double>?
    let onChanged: () -> Void

    /// Hue, saturation, and brightness are kept here rather than derived from
    /// `color` so the hue survives a trip through grey or black.
    @State private var hsv: HSV
    @State private var hexText: String
    /// The last hex this panel wrote into the field itself. Text is only
    /// committed when it differs, so Enter or a focus change can never apply
    /// a hex the user did not type.
    @State private var syncedHex: String
    @FocusState private var hexFocused: Bool

    private static let presets: [SIMD3<Float>] = [
        SIMD3(1, 1, 1), SIMD3(0.5, 0.5, 0.5), SIMD3(0, 0, 0),
        SIMD3(1, 0.23, 0.19), SIMD3(1, 0.58, 0), SIMD3(1, 0.8, 0),
        SIMD3(0.2, 0.78, 0.35), SIMD3(0.35, 0.78, 0.98), SIMD3(0, 0.48, 1),
        SIMD3(0.69, 0.32, 0.87)
    ]

    init(title: String, color: Binding<SIMD3<Float>>, transparency: Binding<Double>?,
         onChanged: @escaping () -> Void) {
        self.title = title
        self._color = color
        self.transparency = transparency
        self.onChanged = onChanged
        self._hsv = State(initialValue: HSV(rgb: color.wrappedValue))
        let hex = ColorHex.string(from: color.wrappedValue)
        self._hexText = State(initialValue: hex)
        self._syncedHex = State(initialValue: hex)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title.localizedDisplay)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)

            SaturationBrightnessField(hsv: $hsv, onEdit: commitHSV)
                .frame(height: 140)

            HueStrip(hue: $hsv.h, onEdit: commitHSV)
                .frame(height: 16)

            if let transparency { transparencySlider(transparency) }

            HStack(spacing: 8) {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(Color(rgb: color))
                    .overlay(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .strokeBorder(.primary.opacity(0.35), lineWidth: 1)
                    )
                    .frame(width: 28, height: 22)
                    .accessibilityHidden(true)
                TextField("Hex", text: $hexText)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.callout, design: .monospaced))
                    .autocorrectionDisabled()
                    #if !os(macOS)
                    .textInputAutocapitalization(.characters)
                    #endif
                    .focused($hexFocused)
                    .onSubmit(commitHex)
                    .onChange(of: hexFocused) { _, focused in
                        if !focused { commitHex() }
                    }
                    .accessibilityLabel("Hex color")
            }

            HStack(spacing: 0) {
                ForEach(Array(Self.presets.enumerated()), id: \.offset) { index, preset in
                    if index > 0 { Spacer(minLength: 2) }
                    Button {
                        setColor(preset)
                    } label: {
                        Circle()
                            .fill(Color(rgb: preset))
                            .overlay(Circle().strokeBorder(.primary.opacity(0.35), lineWidth: 1))
                            .frame(width: 18, height: 18)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Preset \(ColorHex.string(from: preset))")
                }
            }
        }
        .padding(12)
        .frame(width: 232)
    }

    private func transparencySlider(_ value: Binding<Double>) -> some View {
        let percent = Text(value.wrappedValue, format: .percent.precision(.fractionLength(0)))
        return VStack(spacing: 2) {
            HStack {
                Text("Transparency")
                Spacer(minLength: 4)
                percent.monospacedDigit().foregroundStyle(.secondary)
            }
            .font(.caption)
            .accessibilityHidden(true)
            Slider(value: value, in: 0...1)
                .accessibilityLabel(Text("Transparency"))
                .accessibilityValue(percent)
        }
    }

    private func commitHSV() {
        let rgb = hsv.rgb
        guard rgb != color else { return }
        color = rgb
        // A drag supersedes anything half-typed in the hex field.
        syncHex(rgb)
        onChanged()
    }

    private func commitHex() {
        guard hexText != syncedHex else { return }
        guard let rgb = ColorHex.rgb(from: hexText) else {
            syncHex(color)
            return
        }
        setColor(rgb)
    }

    private func setColor(_ rgb: SIMD3<Float>) {
        let previousHue = hsv.h
        hsv = HSV(rgb: rgb)
        // A grey has no hue of its own; keep the strip where it was.
        if hsv.s == 0 { hsv.h = previousHue }
        syncHex(rgb)
        guard rgb != color else { return }
        color = rgb
        onChanged()
    }

    private func syncHex(_ rgb: SIMD3<Float>) {
        let hex = ColorHex.string(from: rgb)
        hexText = hex
        syncedHex = hex
    }
}

// MARK: - Saturation / brightness field

private struct SaturationBrightnessField: View {
    @Binding var hsv: HSV
    let onEdit: () -> Void

    var body: some View {
        geometricContent.environment(\.layoutDirection, .leftToRight)
    }

    /// Geometry and drag coordinates here are physical, so they stay
    /// left-to-right in right-to-left languages while the layout around
    /// them mirrors.
    @ViewBuilder
    private var geometricContent: some View {
        GeometryReader { proxy in
            let size = proxy.size
            ZStack(alignment: .topLeading) {
                Rectangle().fill(Color(rgb: HSV(h: hsv.h, s: 1, v: 1).rgb))
                LinearGradient(colors: [.white, .white.opacity(0)],
                               startPoint: .leading, endPoint: .trailing)
                LinearGradient(colors: [.black.opacity(0), .black],
                               startPoint: .top, endPoint: .bottom)
                Circle()
                    .fill(Color(rgb: hsv.rgb))
                    .overlay(Circle().strokeBorder(.white, lineWidth: 2))
                    .shadow(color: .black.opacity(0.5), radius: 1.5)
                    .frame(width: 14, height: 14)
                    .position(x: CGFloat(hsv.s) * size.width,
                              y: CGFloat(1 - hsv.v) * size.height)
            }
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { drag in
                        guard size.width > 0, size.height > 0 else { return }
                        hsv.s = Float(min(1, max(0, drag.location.x / size.width)))
                        hsv.v = Float(1 - min(1, max(0, drag.location.y / size.height)))
                        onEdit()
                    }
            )
        }
        .accessibilityElement()
        .accessibilityLabel("Saturation and brightness")
        .accessibilityValue("Saturation \(Int((hsv.s * 100).rounded())) percent, brightness \(Int((hsv.v * 100).rounded())) percent")
    }
}

// MARK: - Hue strip

private struct HueStrip: View {
    @Binding var hue: Float
    let onEdit: () -> Void

    private static let colors: [Color] = stride(from: 0, through: 6, by: 1).map {
        Color(rgb: HSV(h: Float($0) / 6, s: 1, v: 1).rgb)
    }

    var body: some View {
        geometricContent.environment(\.layoutDirection, .leftToRight)
    }

    /// Geometry and drag coordinates here are physical, so they stay
    /// left-to-right in right-to-left languages while the layout around
    /// them mirrors.
    @ViewBuilder
    private var geometricContent: some View {
        GeometryReader { proxy in
            let size = proxy.size
            ZStack(alignment: .topLeading) {
                LinearGradient(colors: Self.colors, startPoint: .leading, endPoint: .trailing)
                    .clipShape(Capsule())
                Circle()
                    .fill(Color(rgb: HSV(h: hue, s: 1, v: 1).rgb))
                    .overlay(Circle().strokeBorder(.white, lineWidth: 2))
                    .shadow(color: .black.opacity(0.5), radius: 1.5)
                    .frame(width: size.height, height: size.height)
                    .position(x: thumbX(in: size), y: size.height / 2)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { drag in
                        let travel = size.width - size.height
                        guard travel > 0 else { return }
                        let x = drag.location.x - size.height / 2
                        hue = Float(min(1, max(0, x / travel)))
                        onEdit()
                    }
            )
        }
        .accessibilityElement()
        .accessibilityLabel("Hue")
        .accessibilityValue("\(Int((hue * 360).rounded())) degrees")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: hue = min(1, hue + 1.0 / 36)
            case .decrement: hue = max(0, hue - 1.0 / 36)
            @unknown default: return
            }
            onEdit()
        }
    }

    private func thumbX(in size: CGSize) -> CGFloat {
        size.height / 2 + CGFloat(hue) * max(0, size.width - size.height)
    }
}

// MARK: - Color math

private struct HSV: Equatable {
    var h: Float
    var s: Float
    var v: Float

    init(h: Float, s: Float, v: Float) {
        self.h = h
        self.s = s
        self.v = v
    }

    init(rgb: SIMD3<Float>) {
        let c = simd_clamp(rgb, SIMD3(repeating: 0), SIMD3(repeating: 1))
        let maxC = c.max()
        let delta = maxC - c.min()
        var hue: Float = 0
        if delta > 0 {
            if maxC == c.x {
                hue = ((c.y - c.z) / delta).truncatingRemainder(dividingBy: 6)
            } else if maxC == c.y {
                hue = (c.z - c.x) / delta + 2
            } else {
                hue = (c.x - c.y) / delta + 4
            }
            hue /= 6
            if hue < 0 { hue += 1 }
        }
        h = hue
        s = maxC > 0 ? delta / maxC : 0
        v = maxC
    }

    var rgb: SIMD3<Float> {
        let scaled = (h >= 1 ? 0 : h) * 6
        let sector = Int(scaled)
        let f = scaled - Float(sector)
        let p = v * (1 - s)
        let q = v * (1 - s * f)
        let t = v * (1 - s * (1 - f))
        switch sector {
        case 0: return SIMD3(v, t, p)
        case 1: return SIMD3(q, v, p)
        case 2: return SIMD3(p, v, t)
        case 3: return SIMD3(p, q, v)
        case 4: return SIMD3(t, p, v)
        default: return SIMD3(v, p, q)
        }
    }
}

enum ColorHex {
    static func string(from rgb: SIMD3<Float>) -> String {
        let c = simd_clamp(rgb, SIMD3(repeating: 0), SIMD3(repeating: 1))
        return String(format: "#%02X%02X%02X",
                      Int((c.x * 255).rounded()), Int((c.y * 255).rounded()), Int((c.z * 255).rounded()))
    }

    /// Accepts `RGB` or `RRGGBB`, with or without a leading `#`.
    static func rgb(from text: String) -> SIMD3<Float>? {
        var hex = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if hex.hasPrefix("#") { hex.removeFirst() }
        if hex.count == 3 { hex = hex.map { "\($0)\($0)" }.joined() }
        guard hex.count == 6, hex.allSatisfy(\.isHexDigit), let value = UInt32(hex, radix: 16) else { return nil }
        return SIMD3(Float((value >> 16) & 0xFF), Float((value >> 8) & 0xFF), Float(value & 0xFF)) / 255
    }
}

extension Color {
    init(rgb: SIMD3<Float>) {
        let c = simd_clamp(rgb, SIMD3(repeating: 0), SIMD3(repeating: 1))
        self.init(red: Double(c.x), green: Double(c.y), blue: Double(c.z))
    }
}
