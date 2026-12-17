import SwiftUI
import simd

/// A stationary drag still moves the view. The renderer consumes the held
/// direction each frame, independently of how often the pointer reports.
struct ViewMovementPad: View {
    @Environment(AppModel.self) private var appModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var held: ViewMovement?
    @AppStorage("View.padTopSpeed") private var topSpeed = ViewMovement.defaultMultiplier

    private let side = ViewControlDrag.side
    private let thumbSize: CGFloat = 36
    private var travel: CGFloat { (side - thumbSize) / 2 - 3 }
    private var movement: ViewMovement { held ?? .centered }
    private var speed: Float { movement.speedMultiplier }

    var body: some View {
        geometricContent.environment(\.layoutDirection, .leftToRight)
    }

    /// Geometry and drag coordinates here are physical, so they stay
    /// left-to-right in right-to-left languages while the layout around
    /// them mirrors.
    @ViewBuilder
    private var geometricContent: some View {
        FocusedViewControl(isDragging: held != nil) {
            pad
        } details: {
            VStack(alignment: .leading, spacing: 7) {
                Text("Move").font(.headline)
                VStack(alignment: .leading, spacing: 3) {
                    Label("Forward / back", systemImage: "arrow.up.and.down")
                    Label("Strafe", systemImage: "arrow.left.and.right")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 6) {
                        Text("Top speed")
                        speedPicker
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Top speed")
                        speedPicker
                    }
                }
                .font(.caption.weight(.medium))
                Text("Drag farther to move faster. Release to stop.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } readout: {
            VStack(spacing: 3) {
                Text("Speed").font(.caption).foregroundStyle(.secondary)
                Text("\(speed, format: .number.precision(.fractionLength(speed < 0.1 ? 2 : 1)))×")
                    .font(.headline.monospacedDigit())
                GeometryReader { proxy in
                    Capsule().fill(.secondary.opacity(0.15))
                        .overlay(alignment: .leading) {
                            Capsule().fill(.teal)
                                .frame(width: proxy.size.width * CGFloat(speed / Float(max(1, topSpeed))))
                        }
                }
                .frame(height: 5)
                .accessibilityHidden(true)
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10).fill(.teal.opacity(0.07)))
    }

    private var speedPicker: some View {
        Picker("Top speed", selection: $topSpeed) {
            ForEach(ViewMovement.speedOptions, id: \.self) { multiplier in
                Text("\(multiplier)×").tag(multiplier)
            }
        }
        .labelsHidden()
        .pickerStyle(.menu)
        .controlSize(.small)
        .fixedSize()
        .help("Maximum travel speed at the rim. 1× is the original speed.")
    }

    private var pad: some View {
        let dx = CGFloat(movement.offset.x) * travel
        let dy = CGFloat(movement.offset.y) * travel
        return ZStack {
            Circle().fill(.teal.opacity(0.08))
                .overlay(Circle().strokeBorder(.teal.opacity(0.4)))
            Circle().strokeBorder(.teal.opacity(0.25), style: StrokeStyle(lineWidth: 1, dash: [2, 4]))
                .padding(side / 2 - travel)
            ForEach(0..<4, id: \.self) { index in
                Image(systemName: "chevron.up")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.secondary)
                    .offset(y: 11 - side / 2)
                    .rotationEffect(.degrees(Double(index) * 90))
            }
            Capsule().fill(.teal.opacity(0.5))
                .frame(width: hypot(dx, dy) + 5, height: 5)
                .rotationEffect(.radians(atan2(dy, dx)))
                .offset(x: dx / 2, y: dy / 2)
            Circle().fill(.teal.gradient)
                .frame(width: thumbSize, height: thumbSize)
                .overlay(Image(systemName: "arrow.up.and.down.and.arrow.left.and.right")
                    .font(.system(size: 16, weight: .semibold)).foregroundStyle(.white))
                .shadow(color: .black.opacity(0.16), radius: 3, y: 2)
                .offset(x: dx, y: dy)
        }
        .frame(width: side, height: side)
        .contentShape(Circle())
        .animation(held == nil && !reduceMotion ? .snappy(duration: 0.2) : nil, value: held == nil)
        .modifier(ViewControlDrag(changed: { value in
            let offset = SIMD2(Float((value.location.x - side / 2) / travel),
                               Float((value.location.y - side / 2) / travel))
            let input = ViewMovement(offset, topSpeed: topSpeed)
            held = input
            appModel.renderSettings.setViewMovement(input)
        }, ended: {
            appModel.renderSettings.setViewMovement(.centered)
            held = nil
        }))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Move view")
        .accessibilityHint("Drag up to move forward, down to move back, or sideways to strafe.")
    }
}

/// Keep the original layout and gesture in place. The preview mask follows
/// just the circle and a compact reading on its inward side.
struct FocusedViewControl<Control: View, Details: View, Readout: View>: View {
    @Environment(\.parameterSliderPreview) private var preview
    @State private var controlID = UUID()
    var placement = HandedControlPlacement()
    #if os(visionOS)
    @AppStorage(VisionSliderFocusSettings.defaultsKey) private var fadeEnabled = VisionSliderFocusSettings.defaultValue
    #else
    private let fadeEnabled = true
    #endif
    let isDragging: Bool
    @ViewBuilder let control: Control
    @ViewBuilder let details: Details
    @ViewBuilder let readout: Readout

    var body: some View {
        let focused = isDragging && fadeEnabled && preview != nil
        HandedControlRow {
            control
        } details: {
            details
                .frame(maxWidth: .infinity, alignment: .leading)
                .opacity(focused ? 0 : 1)
        }
        .overlay(alignment: placement.isLeading ? .leading : .trailing) {
            if focused {
                readout
                    // Keep the mask steady as the number of digits changes.
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .frame(width: 52)
                    .padding(placement.edges, ViewControlDrag.side + 12)
                    .frame(height: ViewControlDrag.side)
                    .anchorPreference(key: ParameterSliderBoundsKey.self, value: .bounds) {
                        [controlID: $0]
                    }
                    .allowsHitTesting(false)
            }
        }
        .onChange(of: focused) { _, value in preview?.setEditing(value, for: controlID) }
        .onDisappear { preview?.setEditing(false, for: controlID) }
    }
}

/// Keep a drag inside its control even when the panel scrolls. GestureState
/// also resets on cancellation, when DragGesture.onEnded is not called.
struct ViewControlDrag: ViewModifier {
    static let side: CGFloat = 128

    @Environment(AppModel.self) private var appModel
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.menuAdjustmentActions) private var menuActions
    @GestureState private var dragging = false
    @State private var active = false
    let changed: (DragGesture.Value) -> Void
    let ended: () -> Void

    func body(content: Content) -> some View {
        content
            #if os(macOS)
            // Accept the first drag when focus moves from the render window.
            .allowsWindowActivationEvents()
            #endif
            .highPriorityGesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .local)
                    .updating($dragging) { _, dragging, _ in dragging = true }
                    .onChanged { value in
                        guard scenePhase == .active else { return }
                        if !active {
                            active = true
                            menuActions.begin()
                        }
                        changed(value)
                    }
                    .onEnded { _ in stop() }
            )
            .onChange(of: dragging) { _, dragging in if !dragging { stop() } }
            .onChange(of: scenePhase) { _, phase in if phase != .active { stop() } }
            #if !os(macOS)
            .onChange(of: appModel.isMenuWindowVisible) { _, visible in if !visible { stop() } }
            #endif
            .onDisappear(perform: stop)
    }

    private func stop() {
        guard active else { return }
        active = false
        ended()
        menuActions.end()
    }
}
