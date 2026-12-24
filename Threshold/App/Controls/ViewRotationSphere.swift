import SwiftUI
import simd
#if os(macOS)
import AppKit
#endif

/// Coordinates are in sphere radii, with +Y up and +Z toward the viewer.
/// Lock the gesture to its starting surface so crossing the rim never changes modes.
struct ViewRotationDrag {
    let rolling: Bool
    var mode: RenderSettings.OrbitMode = .origin
    /// Unsnapped turn so far. Snapping rounds this, so small drags add up to a step.
    var free: simd_quatf?
    private var previous: SIMD2<Float>

    init(start: SIMD2<Float>) {
        rolling = simd_length_squared(start) > 1
        previous = start
    }

    mutating func delta(to point: SIMD2<Float>) -> simd_quatf {
        defer { previous = point }
        if rolling {
            // The signed angle between samples wraps cleanly across ±180°.
            guard simd_length_squared(previous) > 0.04, simd_length_squared(point) > 0.04 else {
                return simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)
            }
            let cross = previous.x * point.y - previous.y * point.x
            return simd_quatf(angle: atan2(cross, simd_dot(previous, point)), axis: SIMD3(0, 0, 1))
        }
        return simd_quatf(from: Self.surface(previous), to: Self.surface(point))
    }

    private static func surface(_ xy: SIMD2<Float>) -> SIMD3<Float> {
        let r2 = simd_length_squared(xy)
        return r2 > 1 ? SIMD3(simd_normalize(xy), 0) : SIMD3(xy, sqrt(1 - r2))
    }

    /// Display only. Decompose Rz(roll) Rx(pitch) Ry(yaw), keeping the
    /// combined turn in roll when pitch puts the yaw and roll axes in line.
    static func degrees(_ rotation: simd_quatf) -> SIMD3<Float> {
        let (x, y, z) = simd_float3x3(rotation).columns
        let vertical = hypot(y.x, y.y)
        let pitch = atan2(y.z, vertical)
        let yaw = vertical > 1e-5 ? atan2(-x.z, z.z) : 0
        let roll = vertical > 1e-5 ? atan2(-y.x, y.y) : atan2(x.y, x.x)
        return SIMD3(pitch, yaw, roll) * (180 / .pi)
    }

    /// Nearest orientation whose pitch, yaw and roll are multiples of `step` degrees.
    static func snapped(_ rotation: simd_quatf, step: Float) -> simd_quatf {
        let angles = (degrees(rotation) / step).rounded(.toNearestOrAwayFromZero) * step * (.pi / 180)
        let snapped = simd_quatf(angle: angles.z, axis: SIMD3(0, 0, 1))
            * simd_quatf(angle: angles.x, axis: SIMD3(1, 0, 0))
            * simd_quatf(angle: angles.y, axis: SIMD3(0, 1, 0))
        return simd_dot(snapped.vector, rotation.vector) < 0 ? -snapped : snapped
    }
}

struct ViewRotationSphere: View {
    @Environment(AppModel.self) private var appModel
    @State private var drag: ViewRotationDrag?
    @AppStorage("View.rotationSnapEnabled") private var snaps = false
    @AppStorage("View.rotationSnapDegrees") private var snapDegrees = 15

    private let side = ViewControlDrag.side
    private let radius: CGFloat = 46
    #if os(macOS)
    private let instructions: LocalizedStringKey = "Drag the sphere to turn or the ring to roll. Hold Option to rotate in place."
    #else
    private let instructions: LocalizedStringKey = "Drag the sphere to turn or the ring to roll."
    #endif

    var body: some View {
        geometricContent.environment(\.layoutDirection, .leftToRight)
    }

    /// Geometry and drag coordinates here are physical, so they stay
    /// left-to-right in right-to-left languages while the layout around
    /// them mirrors.
    @ViewBuilder
    private var geometricContent: some View {
        let rotation = appModel.controlStateStore.liveWorldRotation
        let angles = ViewRotationDrag.degrees(rotation)
        FocusedViewControl(isDragging: drag != nil) {
            ZStack {
                rollRing(roll: angles.z)
                RotationGlobe(rotation: rotation)
                    .frame(width: radius * 2, height: radius * 2)
            }
            .frame(width: side, height: side)
            .contentShape(Circle())
            .modifier(ViewControlDrag(changed: turn, ended: {
                drag = nil
                appModel.renderSettings.endViewRotation()
            }))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Rotate view")
            .accessibilityHint(instructions)
        } details: {
            VStack(alignment: .leading, spacing: 6) {
                Text("Rotate").font(.headline)
                ForEach(RotationAxis.allCases, id: \.self) { axis in
                    HStack(spacing: 5) {
                        Text(axis.letter)
                            .font(.system(size: 9, weight: .bold, design: .rounded))
                            .foregroundStyle(.white)
                            .frame(width: 14, height: 14)
                            .background(axis.color, in: Circle())
                        Text(axis.label)
                        Spacer(minLength: 2)
                        Text("\(Int(angles[axis.rawValue].rounded()))°")
                            .monospacedDigit()
                    }
                    .font(.caption)
                    .accessibilityElement(children: .combine)
                }
                Text(instructions)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } readout: {
            VStack(alignment: .leading, spacing: 5) {
                if drag?.mode == .inPlace {
                    Text("In place").font(.caption2.weight(.semibold))
                }
                ForEach(RotationAxis.allCases, id: \.self) { axis in
                    if drag?.rolling != true || axis == .roll {
                        VStack(alignment: .leading, spacing: 0) {
                            Text(axis.label).font(.caption2).foregroundStyle(.secondary)
                            Text("\(Int(angles[axis.rawValue].rounded()))°")
                                .font(.callout.monospacedDigit().weight(.semibold))
                        }
                    }
                }
            }
        }
    }

    private func rollRing(roll: Float) -> some View {
        ZStack {
            Circle()
                .strokeBorder(.indigo.opacity(drag?.rolling == true ? 0.28 : 0.1), lineWidth: 15)
            Circle()
                .strokeBorder(.indigo.opacity(0.4))
            ForEach(0..<24, id: \.self) { tick in
                if tick % 12 == 0 {
                    Image(systemName: "arrow.left.and.right")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.indigo)
                        .offset(y: tick == 0 ? -56 : 56)
                } else {
                    Capsule().fill(.indigo.opacity(0.5))
                        .frame(width: 1, height: tick % 3 == 0 ? 7 : 3)
                        .offset(y: -56)
                        .rotationEffect(.degrees(Double(tick) * 15))
                }
            }
            Capsule().fill(.indigo)
                .frame(width: 4, height: 10)
                .offset(x: 62)
                .rotationEffect(.degrees(-Double(roll)))
        }
    }

    private func turn(_ value: DragGesture.Value) {
        func position(_ location: CGPoint) -> SIMD2<Float> {
            SIMD2(Float((location.x - side / 2) / radius), Float((side / 2 - location.y) / radius))
        }
        var state = drag ?? ViewRotationDrag(start: position(value.startLocation))
        #if os(macOS)
        // Apply Option to just this increment. Changing the pivot during a
        // drag must not replay the turn already made or change Auto Rotation.
        let flags = NSApp.currentEvent?.modifierFlags ?? NSEvent.modifierFlags
        state.mode = flags.contains(.option) ? .inPlace : .origin
        #endif
        var delta = state.delta(to: position(value.location))
        if snaps, snapDegrees > 0 {
            let current = appModel.controlStateStore.liveWorldRotation
            let free = (delta * (state.free ?? current)).normalized
            state.free = free
            delta = (ViewRotationDrag.snapped(free, step: Float(snapDegrees)) * current.inverse).normalized
        }
        drag = state
        appModel.controlStateStore.liveWorldRotation = appModel.renderSettings.rotateView(by: delta, mode: state.mode)
    }
}

private enum RotationAxis: Int, CaseIterable {
    case pitch, yaw, roll

    var letter: String { ["X", "Y", "Z"][rawValue] }
    var label: LocalizedStringKey { ["Pitch", "Yaw", "Roll"][rawValue] }
    var color: Color {
        switch self {
        case .pitch: Color(red: 0.82, green: 0.23, blue: 0.32)
        case .yaw: Color(red: 0.03, green: 0.53, blue: 0.39)
        case .roll: Color(red: 0.2, green: 0.4, blue: 0.88)
        }
    }
}

private struct RotationGlobe: View {
    let rotation: simd_quatf

    /// Sample in object space once. Rotate in 3D before projecting, hiding
    /// the rear hemisphere so the grid follows the surface under the pointer.
    private static let grid: [[SIMD3<Float>]] = {
        let circle = (0...72).map { Float($0) * .pi / 36 }
        var lines: [[SIMD3<Float>]] = []
        for index in 0..<6 {
            let a = Float(index) * .pi / 6
            lines.append(circle.map { SIMD3(sin(a) * cos($0), sin($0), cos(a) * cos($0)) })
        }
        for index in -2...2 {
            let a = Float(index) * .pi / 6
            lines.append(circle.map { SIMD3(cos(a) * cos($0), sin(a), cos(a) * sin($0)) })
        }
        return lines
    }()

    var body: some View {
        Canvas { context, size in
            let r = size.width / 2
            let center = CGPoint(x: r, y: r)
            let disk = Path(ellipseIn: CGRect(origin: .zero, size: size))
            context.fill(disk, with: .radialGradient(
                Gradient(colors: [Color(red: 0.65, green: 0.7, blue: 0.96), .indigo, Color(red: 0.12, green: 0.12, blue: 0.34)]),
                center: CGPoint(x: r * 0.62, y: r * 0.5), startRadius: 0, endRadius: r * 1.56))
            let matrix = simd_float3x3(rotation)
            func project(_ v: SIMD3<Float>) -> CGPoint {
                CGPoint(x: r + CGFloat(v.x) * r, y: r - CGFloat(v.y) * r)
            }

            var grid = Path()
            for line in Self.grid {
                var drawing = false
                for sample in line {
                    let v = matrix * sample
                    if v.z >= 0 {
                        if drawing { grid.addLine(to: project(v)) }
                        else { grid.move(to: project(v)) }
                    }
                    drawing = v.z >= 0
                }
            }
            context.stroke(grid, with: .color(.white.opacity(0.45)), lineWidth: 0.7)
            context.stroke(disk, with: .color(.indigo.opacity(0.6)), lineWidth: 1)

            let axes = RotationAxis.allCases.sorted { matrix[$0.rawValue].z < matrix[$1.rawValue].z }
            for axis in axes {
                let v = matrix[axis.rawValue]
                let tip = project(v * 0.82)
                context.opacity = Double(1 + 0.55 * min(0, v.z))
                var line = Path()
                line.move(to: center)
                line.addLine(to: tip)
                context.stroke(line, with: .color(axis.color), lineWidth: 2)
                let marker = Path(ellipseIn: CGRect(x: tip.x - 7, y: tip.y - 7, width: 14, height: 14))
                context.fill(marker, with: .color(axis.color))
                context.stroke(marker, with: .color(.white.opacity(0.9)), lineWidth: 1)
                context.draw(Text(axis.letter).font(.system(size: 9, weight: .bold, design: .rounded))
                    .foregroundColor(.white), at: tip)
            }
        }
    }
}
