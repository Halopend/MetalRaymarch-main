import SwiftUI

/// A local appearance preference shared by attached and detached controls.
/// Keep the last custom swatch when switching back to the system appearance.
struct ControlPanelBackground: DynamicProperty {
    enum Mode: String {
        /// Follow the system appearance.
        case system
        /// A colour fill, optionally see-through.
        case custom
        /// Liquid Glass, optionally tinted. Not on visionOS, whose windows
        /// are glass already.
        case glass
    }

    @AppStorage("ControlPanel.backgroundMode") private var storedMode: Mode = .system
    private static let defaultRGB = SIMD3<Float>(36, 40, 48) / 255
    @AppStorage("ControlPanel.backgroundHex") private var hex = ColorHex.string(from: defaultRGB)
    /// Alpha of the Custom fill: 1 is solid; lower lets the fractal show through.
    @AppStorage("ControlPanel.backgroundOpacity") var opacity: Double = 1
    /// How strongly the colour tints Glass: 0 is clear glass.
    @AppStorage("ControlPanel.glassTint") var glassTint: Double = 0.25

    static let opacityRange: ClosedRange<Double> = 0.15...1
    static var supportsGlass: Bool {
        #if os(visionOS)
        false
        #else
        true
        #endif
    }

    var mode: Mode {
        get { storedMode == .glass && !Self.supportsGlass ? .system : storedMode }
        nonmutating set { storedMode = newValue }
    }

    var modeBinding: Binding<Mode> {
        Binding(get: { mode }, set: { mode = $0 })
    }

    var rgb: SIMD3<Float> {
        get { ColorHex.rgb(from: hex) ?? Self.defaultRGB }
        nonmutating set { hex = ColorHex.string(from: newValue) }
    }

    /// The Custom fill, alpha included; nil in the other modes.
    var customColor: Color? {
        mode == .custom ? Color(rgb: rgb).opacity(min(max(opacity, Self.opacityRange.lowerBound), 1)) : nil
    }

    /// True when the app paints the panel itself (Custom or Glass) instead of
    /// the host's system surface.
    var replacesSystemSurface: Bool { mode != .system }

    /// Fill for small chrome (the top dock bar) that sits on the panel: the
    /// Custom colour, clear over Glass, or nil to keep the system look.
    var chromeFill: Color? {
        switch mode {
        case .system: return nil
        case .custom: return customColor
        case .glass: return .clear
        }
    }

    /// The foreground scheme to force, if any. A colour fill picks black or
    /// white text by contrast; glass only does once its tint dominates.
    var forcedScheme: SwiftUI.ColorScheme? {
        switch mode {
        case .system: return nil
        case .custom: return opacity >= 0.5 ? Self.scheme(for: rgb) : nil
        case .glass: return glassTint >= 0.5 ? Self.scheme(for: rgb) : nil
        }
    }

    /// Pick the higher-contrast foreground (black or white) using linear sRGB.
    static func scheme(for rgb: SIMD3<Float>) -> SwiftUI.ColorScheme {
        func linear(_ channel: Float) -> Float {
            channel <= 0.04045 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
        }
        let luminance = 0.2126 * linear(rgb.x) + 0.7152 * linear(rgb.y) + 0.0722 * linear(rgb.z)
        return (luminance + 0.05) / 0.05 >= 1.05 / (luminance + 0.05) ? .light : .dark
    }
}

private struct ControlPanelSurface<Plate: Shape>: ViewModifier {
    var background = ControlPanelBackground()
    let plate: Plate
    let system: AnyShapeStyle
    let systemOpacity: Double
    let extendsUnder: Edge.Set

    func body(content: Content) -> some View {
        content
            .background {
                surface.ignoresSafeArea(.container, edges: extendsUnder)
            }
            .transformEnvironment(\.colorScheme) { current in
                if let scheme = background.forcedScheme { current = scheme }
            }
    }

    @ViewBuilder
    private var surface: some View {
        switch background.mode {
        case .system:
            plate.fill(system).opacity(systemOpacity)
        case .custom:
            plate.fill(background.customColor ?? .clear)
        case .glass:
            #if os(visionOS)
            plate.fill(system).opacity(systemOpacity)
            #else
            let tint = background.glassTint > 0.01
                ? Color(rgb: background.rgb).opacity(background.glassTint) : nil
            Color.clear.glassEffect(DS.resolveGlass(tint: tint, interactive: false), in: plate)
            #endif
        }
    }
}

extension View {
    /// Apply inside the existing focus mask so only the active control's
    /// portion of the background remains visible during a drag.
    func controlPanelSurface(in plate: some Shape, system: some ShapeStyle,
                             systemOpacity: Double = 1, extendsUnder: Edge.Set = []) -> some View {
        modifier(ControlPanelSurface(plate: plate, system: AnyShapeStyle(system),
                                     systemOpacity: systemOpacity, extendsUnder: extendsUnder))
    }
}

struct ControlPanelBackgroundSection: View {
    private var background = ControlPanelBackground()

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Panel Background", systemImage: "rectangle.inset.filled")
                .font(.headline)
            Picker("Panel background", selection: background.modeBinding) {
                Text("System").tag(ControlPanelBackground.Mode.system)
                Text("Custom").tag(ControlPanelBackground.Mode.custom)
                if ControlPanelBackground.supportsGlass {
                    Text("Glass").tag(ControlPanelBackground.Mode.glass)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            switch background.mode {
            case .system:
                note("Controls and settings follow your system appearance.")
            case .custom:
                colorRow(title: "Background color")
                percentRow(title: "Opacity", value: background.$opacity,
                           range: ControlPanelBackground.opacityRange)
                note("Lower the opacity to see the fractal through the panel.")
            case .glass:
                colorRow(title: "Tint color")
                percentRow(title: "Tint", value: background.$glassTint, range: 0...1)
                note("Liquid Glass blurs and refracts what is behind the panel. At 0% tint the glass is clear.")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
    }

    private func colorRow(title: LocalizedStringKey) -> some View {
        HStack(spacing: 10) {
            Text(title)
            Spacer(minLength: 4)
            Text(ColorHex.string(from: background.rgb))
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
            PopoverColorPicker(title: "Panel background color",
                               color: Binding(get: { background.rgb }, set: { background.rgb = $0 }),
                               swatchSize: CGSize(width: 48, height: 32))
                .overlay {
                    Image(systemName: "paintbrush.fill")
                        .foregroundStyle(.primary)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
        }
        .font(.callout)
    }

    private func percentRow(title: LocalizedStringKey, value: Binding<Double>,
                            range: ClosedRange<Double>) -> some View {
        HStack(spacing: 10) {
            Text(title)
                .frame(width: 64, alignment: .leading)
            Slider(value: value, in: range)
                .accessibilityLabel(Text(title))
                .accessibilityValue(Text(value.wrappedValue, format: .percent.precision(.fractionLength(0))))
            Text(value.wrappedValue, format: .percent.precision(.fractionLength(0)))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 40, alignment: .trailing)
        }
        .font(.callout)
    }

    private func note(_ text: LocalizedStringKey) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}
