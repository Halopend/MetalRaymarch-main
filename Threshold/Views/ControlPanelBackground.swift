import SwiftUI

/// A local appearance preference shared by attached and detached controls.
/// Keep the last custom swatch when switching back to the system appearance.
struct ControlPanelBackground: DynamicProperty {
    enum Mode: String {
        case system, custom
    }

    @AppStorage("ControlPanel.backgroundMode") var mode: Mode = .system
    private static let defaultRGB = SIMD3<Float>(36, 40, 48) / 255
    @AppStorage("ControlPanel.backgroundHex") private var hex = ColorHex.string(from: defaultRGB)

    var rgb: SIMD3<Float> {
        get { ColorHex.rgb(from: hex) ?? Self.defaultRGB }
        nonmutating set { hex = ColorHex.string(from: newValue) }
    }

    var customColor: Color? { mode == .custom ? Color(rgb: rgb) : nil }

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
    private var background = ControlPanelBackground()
    let plate: Plate
    let system: AnyShapeStyle
    let systemOpacity: Double
    let extendsUnder: Edge.Set

    func body(content: Content) -> some View {
        let custom = background.customColor
        let scheme = custom == nil ? nil : ControlPanelBackground.scheme(for: background.rgb)
        content
            .background {
                plate.fill(custom.map(AnyShapeStyle.init) ?? system)
                    .opacity(custom == nil ? systemOpacity : 1)
                    .ignoresSafeArea(.container, edges: extendsUnder)
            }
            .transformEnvironment(\.colorScheme) { current in
                if let scheme { current = scheme }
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
            Picker("Panel background", selection: background.$mode) {
                Text("System").tag(ControlPanelBackground.Mode.system)
                Text("Custom").tag(ControlPanelBackground.Mode.custom)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            if background.mode == .custom {
                HStack(spacing: 10) {
                    Text("Background color")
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
            } else {
                Text("Controls and settings follow your system appearance.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
    }
}
