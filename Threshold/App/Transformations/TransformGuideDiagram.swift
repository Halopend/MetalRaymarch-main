//
//  TransformGuideDiagram.swift
//  Threshold
//
//  Live point comparisons and shape previews for the Transformations cards.
//

import SwiftUI
import simd
#if os(iOS)
import UIKit
#endif

/// Only the diagram for the slider being edited reads this state. Capture
/// the initial values once so a comparison can use the same scale throughout.
@MainActor @Observable
final class TransformGuideFocus {
    private(set) var initial: SpaceWarpOpValue?
    private(set) var field: SpaceWarpField?
    private(set) var beganAt: Date?

    func edit(_ editing: Bool, op: SpaceWarpOpValue, field: SpaceWarpField) {
        if editing {
            initial = op
            self.field = field
            beganAt = Date()
        } else if initial?.id == op.id && self.field == field {
            initial = nil
            self.field = nil
            beganAt = nil
        }
    }
}

/// The diagram for one transformation. The stack's values aren't observed for
/// slider edits, so the diagram re-reads its op on every animation frame.
struct TransformGuideDiagram: View {
    let kind: SpaceWarpKind
    let read: () -> SpaceWarpOpValue?
    let focus: TransformGuideFocus
    var coxeterUpdate: CoxeterEditor.Update? = nil

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    #if os(macOS)
    @Environment(\.menuAdjustmentActions) private var menuActions
    @State private var holdingMenu = false
    #endif
    @State private var turn = 0.0
    @State private var sample: SIMD3<Double>?
    @State private var framing = CoxeterCamera.Framing()
    #if !os(iOS)
    private enum DragOrigin {
        case point(GuideHandle)
        case orbit(Double)
    }
    @State private var origin: DragOrigin?
    @GestureState private var dragging = false
    #endif

    private var autoRotates: Bool {
        switch kind {
        case .twist, .bend, .ripple, .translate, .sphereFold, .circle, .kaleidoscope: true
        default: false
        }
    }

    private var canTurn: Bool {
        switch kind {
        case .inversion, .pinchBulge, .juliaStep, .shells, .scaleRepeat, .compressionShells: false
        default: !autoRotates
        }
    }

    var body: some View {
        geometricContent.environment(\.layoutDirection, .leftToRight)
    }

    /// Geometry and drag coordinates here are physical, so they stay
    /// left-to-right in right-to-left languages while the layout around
    /// them mirrors.
    @ViewBuilder
    private var geometricContent: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30)) { timeline in
            if let op = read() {
                // A fixed pose lets the user compare points while editing a value.
                let frozen = (kind == .bend || kind == .translate) && focus.initial?.id == op.id
                let date = frozen ? (focus.beganAt ?? timeline.date) : timeline.date
                let time = autoRotates && !reduceMotion
                    ? date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 3600)
                    : 2.2
                // Only the lattice moves. The point always shows the current
                // shader result. Slider edits take over the deformation directly.
                let animateGrid = kind == .coxeter || kind == .icosahedralCut || kind == .mandelboxStep
                    || kind == .vortex || kind == .pinchBulge || kind == .spiralRepeat || kind == .helicalRepeat
                    || kind == .rotate4D || kind == .mobius
                let warp = animateGrid && !reduceMotion && sample == nil && turn == 0 && focus.initial?.id != op.id
                    ? TransformGuideArt.gridProgress(at: timeline.date.timeIntervalSinceReferenceDate) : 1
                content(op, time: time, warp: warp, date: timeline.date)
            }
        }
        .modifier(SliderCompanion())
        #if !os(iOS)
        .onChange(of: dragging) { _, active in
            if !active { origin = nil }
            #if os(macOS)
            holdMenu(active)
            #endif
        }
        .onDisappear {
            origin = nil
            #if os(macOS)
            holdMenu(false)
            #endif
        }
        #endif
    }

    #if os(macOS)
    /// Keep an unpinned panel open if a turn takes the cursor beyond its edge.
    private func holdMenu(_ active: Bool) {
        guard holdingMenu != active else { return }
        holdingMenu = active
        if active { menuActions.begin() } else { menuActions.end() }
    }
    #endif

    #if os(iOS)
    /// A point can move in either direction. A drag on the background only
    /// turns the view if it starts horizontally, leaving vertical swipes to scroll.
    private struct GuidePan: UIGestureRecognizerRepresentable {
        let handle: GuideHandle?
        let canTurn: Bool
        let onMove: (SIMD3<Double>) -> Void
        let onTurn: (Double) -> Void

        final class Coordinator: NSObject, UIGestureRecognizerDelegate {
            let converter: CoordinateSpaceConverter
            var handle: GuideHandle?
            var canTurn = false
            var grabbed: GuideHandle?
            var start = CGPoint.zero
            var previousX: CGFloat = 0

            init(converter: CoordinateSpaceConverter) { self.converter = converter }

            func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
                guard gesture.numberOfTouches == 0 else { return false }
                // Capture the original point before the pan crosses its threshold.
                // The live canvas redraws its handle throughout the drag.
                start = converter.convert(globalPoint: touch.location(in: nil), to: .local)
                previousX = start.x
                grabbed = handle?.hitTest(start, tolerance: 22) == true ? handle : nil
                return grabbed != nil || canTurn
            }

            func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
                if grabbed != nil { return true }
                guard canTurn, let velocity = converter.localVelocity else { return false }
                return abs(velocity.x) > abs(velocity.y)
            }
        }

        func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator {
            Coordinator(converter: converter)
        }

        func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
            let pan = UIPanGestureRecognizer()
            pan.maximumNumberOfTouches = 1
            pan.delegate = context.coordinator
            updateUIGestureRecognizer(pan, context: context)
            return pan
        }

        func updateUIGestureRecognizer(_ pan: UIPanGestureRecognizer, context: Context) {
            context.coordinator.handle = handle
            context.coordinator.canTurn = canTurn
        }

        func handleUIGestureRecognizerAction(_ pan: UIPanGestureRecognizer, context: Context) {
            guard pan.state == .began || pan.state == .changed || pan.state == .ended else { return }
            let state = context.coordinator
            let point = context.converter.localLocation
            if let handle = state.grabbed {
                let delta = CGSize(width: point.x - state.start.x, height: point.y - state.start.y)
                onMove(handle.moved(by: delta))
            } else {
                onTurn(Double(point.x - state.previousX) * 0.015)
                state.previousX = point.x
            }
        }
    }
    #else
    /// Freeze the hit test and the point's depth at mouse-down. Translations
    /// always refer to that original point, even after the cursor passes it.
    private func manipulation(_ handle: GuideHandle?) -> some Gesture {
        func move(_ value: DragGesture.Value) {
            if origin == nil {
                if let handle, handle.hitTest(value.startLocation, tolerance: 13) {
                    origin = .point(handle)
                } else if canTurn {
                    origin = .orbit(turn)
                }
            }
            switch origin {
            case let .point(start): sample = start.moved(by: value.translation)
            case let .orbit(angle): turn = angle + Double(value.translation.width) * 0.015
            case nil: break
            }
        }

        // SwiftUI can reset GestureState before onEnded. Commit each move
        // immediately and use the transient flag only for cancellation.
        return DragGesture(minimumDistance: 2)
            .updating($dragging) { _, active, _ in active = true }
            .onChanged(move)
            .onEnded { value in
                if origin != nil { move(value) }
                origin = nil
            }
    }
    #endif

    private func panel(_ heading: String, @ViewBuilder plot: () -> some View) -> some View {
        VStack(spacing: 0) {
            Text(heading).font(.caption2.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.75)
                .frame(height: 22)
            plot().clipped()
        }
        .frame(minWidth: 0, maxWidth: .infinity)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.04)))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    private func angleControls(_ op: SpaceWarpOpValue) -> CoxeterEditor.Guide {
        CoxeterEditor.Guide(
            selected: framing.highlight,
            facing: turn == 0 ? framing.facing : nil,
            edit: { angle in
                framing.edit(angle, op: op, turn: turn, at: .now)
            },
            view: { angle in
                framing.view(angle, op: op, turn: &turn, at: .now, animated: !reduceMotion)
            })
    }

    private func content(_ op: SpaceWarpOpValue, time: Double, warp: Double = 1, date: Date) -> some View {
        let initial = focus.initial?.id == op.id ? focus.initial : nil
        let field = initial == nil ? nil : focus.field
        let comparison = TransformGuideArt.comparison(op, field: field, initial: initial, point: sample)
        let highlight = kind == .coxeter ? framing.highlight : nil
        let caption = comparison?.caption ?? TransformGuideArt.caption(op, point: sample, highlight: highlight)
        let interactive = !autoRotates && kind != .compressionShells
        let needsLegendSpace = !interactive && comparison != nil
        let angle = turn
        let selected = sample
        let view = kind == .coxeter ? framing.camera(initial ?? op, turn: turn, at: date) : nil
        let paired = coxeterUpdate != nil || (comparison != nil && (kind == .mandelboxStep || kind == .mengerFold))
        let tiles: CoxeterFoldPreviewCache.Images? = kind == .coxeter && !TransformGuideArt.coxeterIsSpherical(op)
            ? CoxeterFoldPreviewCache.images(p: TransformGuideArt.coxeterOrders(op).p,
                                             q: TransformGuideArt.coxeterOrders(op).q)
            : nil
        return VStack(spacing: 4) {
            HStack(spacing: 6) {
                if let initial, let field, let comparison {
                    // Both panes use this same frame's op and slider baseline.
                    // A fixed footprint keeps the slider under the pointer.
                    HStack(spacing: 6) {
                        panel(comparison.overview) {
                            Canvas { context, size in
                                if kind == .compressionShells {
                                    TransformGuideArt.drawCompressionComparison(op, initial: initial, field: field,
                                                                                 ctx: context, size: size, detail: false)
                                    return
                                }
                                let handle = TransformGuideArt.comparisonHandle(op, initial: initial, field: field,
                                                                               turn: angle, size: size, point: selected,
                                                                               coxeterCamera: view)
                                TransformGuideArt.draw(op, time: time, turn: angle, tiling: tiles?.tiling, chamber: tiles?.chamber,
                                                       in: context, size: size, handle: handle, field: field,
                                                       initial: initial, highlight: highlight)
                            }
                        }
                        panel(comparison.title) {
                            Canvas { context, size in
                                TransformGuideArt.drawComparison(op, initial: initial, field: field, detail: comparison.detail,
                                                                 point: selected, ctx: context, size: size)
                            }
                        }
                        if kind == .mengerFold {
                            panel(String(localized: "Result")) {
                                Canvas { context, size in
                                    TransformGuideArt.drawMengerValues(op, initial: initial, point: selected,
                                                                       ctx: context, size: size)
                                }
                            }
                        }
                    }
                    .allowsHitTesting(false)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(kind.displayName) diagram")
                    .accessibilityValue(comparison.caption)
                } else {
                    GeometryReader { geometry in
                        let handle = TransformGuideArt.handle(op, time: time, turn: angle,
                                                              size: geometry.size, point: selected, coxeterCamera: view)
                        Canvas { context, size in
                            TransformGuideArt.draw(op, time: time, turn: angle, tiling: tiles?.tiling,
                                                   chamber: tiles?.chamber, in: context, size: size, handle: handle,
                                                   warp: warp, highlight: highlight)
                        }
                        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.04)))
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        .contentShape(Rectangle())
                        #if os(iOS)
                        .gesture(GuidePan(handle: handle, canTurn: canTurn,
                                          onMove: { sample = $0 }, onTurn: { turn += $0 }))
                        #else
                        .simultaneousGesture(manipulation(handle), isEnabled: handle != nil)
                        #endif
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(kind.displayName) diagram")
                    .accessibilityValue(interactive ? "Hollow circle shows the starting point. Filled dot shows the result." : "")
                    if let coxeterUpdate {
                        CoxeterEditor(op: op, guide: angleControls(op), update: coxeterUpdate)
                            .frame(minWidth: 108, maxWidth: .infinity)
                            .disabled(!op.isEnabled)
                    }
                }
            }
            .frame(maxWidth: paired ? 400 : 260)
            .frame(height: needsLegendSpace ? 130 : 156)
            if interactive || comparison != nil {
                HStack(spacing: 4) {
                    if let initial, let field, let comparison {
                        Path { path in
                            path.move(to: CGPoint(x: 0, y: 5))
                            path.addLine(to: CGPoint(x: 15, y: 5))
                        }
                        .stroke(style: StrokeStyle(lineWidth: 1.2, dash: [3, 2]))
                        .frame(width: 15, height: 10)
                        Text("Was \(comparison.value(initial, field))")
                        Image(systemName: "arrow.right").foregroundStyle(.secondary)
                        Rectangle().fill(Color.accentColor).frame(width: 15, height: 2)
                        Text("Now \(comparison.value(op, field))")
                    } else {
                        Circle().strokeBorder(lineWidth: 1.5).frame(width: 10, height: 10)
                        Text("Drag start").fixedSize()
                        Image(systemName: "arrow.right").foregroundStyle(.secondary)
                        Circle().fill(Color.accentColor).frame(width: 8, height: 8)
                        Text("Result").fixedSize()
                        if canTurn {
                            ViewThatFits(in: .horizontal) {
                                Text("Drag to turn").foregroundStyle(.secondary).fixedSize().padding(.leading, 4)
                                Image(systemName: "rotate.3d").foregroundStyle(.secondary)
                                    .accessibilityLabel("Drag the background to turn")
                            }
                        }
                        Button {
                            sample = nil
                            turn = 0
                            framing = CoxeterCamera.Framing()
                        } label: {
                            Image(systemName: "arrow.counterclockwise").frame(width: 22, height: 22)
                        }
                        .buttonStyle(.plain)
                        .disabled(sample == nil && turn == 0 && !framing.canReset)
                        .help("Reset point and view")
                        .accessibilityLabel("Reset point and view")
                    }
                }
                .font(.caption2.weight(.medium).monospacedDigit())
                .frame(minHeight: 22)
            }
            Text(caption)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .lineLimit((interactive || kind == .bend || kind == .translate || kind == .compressionShells ? 2 : 1)...)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
        .opacity(op.isEnabled ? 1 : 0.4)
    }
}

// MARK: - Interaction

struct CoxeterCamera: Equatable {
    var yaw: Double
    let tilt: Double
    var roll: Double = 0

    /// Highlighting a live order and looking straight at its wedge are independent.
    /// Store the actual pose so even changing the chamber type leaves the view still.
    struct Framing {
        private(set) var highlight: CoxeterAngle?
        private(set) var facing: CoxeterAngle?
        private var pose: CoxeterCamera?
        private var move: Move?
        private var overviewTurn: Double?

        var canReset: Bool { pose != nil || highlight != nil }

        func camera(_ op: SpaceWarpOpValue, turn: Double, at date: Date) -> CoxeterCamera {
            var target = pose ?? TransformGuideArt.coxeterCamera(op, highlight: nil, turn: 0)
            target.yaw += turn
            return move?.view(to: target, at: date) ?? target
        }

        mutating func edit(_ angle: CoxeterAngle?, op: SpaceWarpOpValue, turn: Double, at date: Date) {
            // Capture before writing the order, including a turn still in progress.
            var current = camera(op, turn: turn, at: date)
            current.yaw -= turn
            pose = current
            move = nil
            facing = nil
            highlight = angle
        }

        mutating func view(_ angle: CoxeterAngle, op: SpaceWarpOpValue, turn: inout Double,
                           at date: Date, animated: Bool) {
            let current = camera(op, turn: turn, at: date)
            if facing == angle && turn == 0 {
                turn = overviewTurn ?? 0
                overviewTurn = nil
                pose = nil
                facing = nil
            } else {
                if overviewTurn == nil { overviewTurn = turn }
                pose = TransformGuideArt.coxeterCamera(op, highlight: angle, turn: 0, overviewTurn: overviewTurn ?? 0)
                turn = 0
                facing = angle
            }
            highlight = facing
            move = animated ? Move(from: current, began: date) : nil
        }
    }

    /// Use the diagram's existing timeline so picking and drawing see the
    /// same orientation, including when another angle is picked mid-turn.
    struct Move {
        let from: CoxeterCamera
        let began: Date

        func view(to target: CoxeterCamera, at date: Date) -> CoxeterCamera {
            let t = date.timeIntervalSince(began) / 0.42
            guard t > 0 else { return from }
            guard t < 1 else { return target }
            let blend = t * t * (3 - 2 * t)
            func turn(_ a: Double, _ b: Double) -> Double {
                a + blend * atan2(sin(b - a), cos(b - a))
            }
            return CoxeterCamera(yaw: turn(from.yaw, target.yaw),
                                 tilt: from.tilt + blend * (target.tilt - from.tilt),
                                 roll: turn(from.roll, target.roll))
        }
    }
}

/// The same orthographic camera drives drawing, picking and dragging.
struct GuideProjection {
    typealias V = SIMD3<Double>
    let size: CGSize
    var extent: Double = 1
    var yaw: Double = 0
    var tilt: Double = 0.45
    var roll: Double = 0

    var scale: Double { min(size.width, size.height) / 2 / max(extent, 1e-6) }

    func view(_ v: V) -> V {
        let c = cos(yaw), s = sin(yaw)
        let x = c * v.x + s * v.z, z = -s * v.x + c * v.z
        let ct = cos(tilt), st = sin(tilt)
        let y = ct * v.y - st * z, depth = st * v.y + ct * z
        guard roll != 0 else { return V(x, y, depth) }
        let cr = cos(roll), sr = sin(roll)
        return V(cr * x - sr * y, sr * x + cr * y, depth)
    }

    func pt(_ v: V) -> CGPoint {
        let r = view(v)
        return CGPoint(x: size.width / 2 + r.x * scale, y: size.height / 2 - r.y * scale)
    }
}

struct GuideHandle {
    typealias V = SIMD3<Double>
    enum Plane { case screen, horizontal }
    let projection: GuideProjection
    let point: V
    let plane: Plane
    let radius: Double?

    init(projection: GuideProjection, point: V, plane: Plane = .screen, radius: Double? = nil) {
        self.projection = projection
        self.plane = plane
        self.radius = radius
        var p = point
        if plane == .horizontal { p.y = 0 }
        if let radius, simd_length(p) > radius {
            p = simd_normalize(p) * radius
        }
        self.point = p
    }

    func hitTest(_ location: CGPoint, tolerance: CGFloat) -> Bool {
        let start = projection.pt(point)
        return hypot(location.x - start.x, location.y - start.y) <= tolerance
    }

    func moved(by translation: CGSize) -> V {
        let scale = projection.scale
        guard scale > 0 else { return point }
        // Undo screen roll before unprojecting onto the drag plane.
        let x = translation.width / scale, yUp = -translation.height / scale
        let cr = cos(projection.roll), sr = sin(projection.roll)
        let dx = cr * x + sr * yUp, dy = -sr * x + cr * yUp
        let c = cos(projection.yaw), s = sin(projection.yaw)
        let sine = sin(projection.tilt)
        // An ordinary point keeps its camera depth. The disk and flat tilings
        // instead stay on their horizontal plate even under foreshortening.
        let y = plane == .horizontal ? 0 : dy * cos(projection.tilt)
        let z = plane == .horizontal ? -dy / max(1e-6, sine) : -dy * sine
        var result = point + V(c * dx - s * z, y, s * dx + c * z)
        if let radius, simd_length(result) > radius {
            result = simd_normalize(result) * radius
        }
        return result
    }
}

// MARK: - Pen

/// World-space drawing helpers over a `GraphicsContext`: an orthographic view
/// of 3D space, origin at the centre, y up, turned by `yaw` about the vertical
/// and tipped by `tilt`. `extent` is the world distance from the centre to the
/// nearer canvas edge. Anything behind the origin plane draws fainter.
private struct GuidePen {
    typealias V = SIMD3<Double>

    let ctx: GraphicsContext
    let size: CGSize
    var projection: GuideProjection
    let start: V?

    init(ctx: GraphicsContext, projection: GuideProjection, canvasSize: CGSize? = nil, start: V? = nil) {
        self.ctx = ctx
        self.size = canvasSize ?? projection.size
        self.projection = projection
        self.start = start
    }

    var extent: Double {
        get { projection.extent }
        set { projection.extent = newValue }
    }

    static var ink: Color { Color.primary.opacity(0.6) }
    static var faint: Color { Color.primary.opacity(0.22) }
    static var tint: Color { Color.accentColor }
    static var wash: Color { Color.accentColor.opacity(0.16) }
    static var fill: Color { Color.accentColor.opacity(0.34) }

    var scale: Double { projection.scale }
    func view(_ v: V) -> V { projection.view(v) }
    func pt(_ v: V) -> CGPoint { projection.pt(v) }

    /// A fixed world grid gives the position and scale of the moving point.
    func grid(step: Double, flat: Bool = false) {
        let x = V(1, 0, 0), across = flat ? V(0, 1, 0) : V(0, 0, 1)
        let columns = flat ? Int(ceil(5 * size.width / max(1, size.height))) : 4
        let rows = flat ? 5 : 4
        for index in -columns...columns {
            let mid = x * (Double(index) * step)
            let span = across * (Double(rows) * step)
            line(mid - span, mid + span, Color.primary.opacity(index == 0 ? 0.22 : 0.11), width: 0.8)
        }
        for index in -rows...rows {
            let mid = across * (Double(index) * step)
            let span = x * (Double(columns) * step)
            line(mid - span, mid + span, Color.primary.opacity(index == 0 ? 0.22 : 0.11), width: 0.8)
        }
    }

    /// Draw a slice and its image from identical samples. Stroke the curves
    /// together so many lines folding onto one another don't form a solid blob.
    func warpedGrid(step: Double, radius: Double? = nil, disk: Bool = false,
                    origin: V = .zero, x: V = V(1, 0, 0), y: V = V(0, 1, 0),
                    samples: Int = 24, opacity: Double = 0.62, mapped: (V) -> V) {
        guard scale > 0, step > 0 else { return }
        let halfWidth = radius ?? (size.width / (2 * scale))
        let halfHeight = radius ?? (size.height / (2 * scale))
        var original = Path(), warped = Path()
        func lines(_ along: V, _ across: V, span: Double, reach: Double) {
            let count = min(24, Int((reach / step + 1e-6).rounded(.down)))
            let intervals = min(480, max(24, Int(ceil(span / step)) * samples))
            for i in -count...count {
                let offset = Double(i) * step
                let anchor = origin + across * offset
                let span = disk ? sqrt(max(0, span * span - offset * offset)) : span
                original.move(to: pt(anchor - along * span))
                original.addLine(to: pt(anchor + along * span))
                for j in 0...intervals {
                    let t = 2 * Double(j) / Double(intervals) - 1
                    let source = anchor + along * (span * t)
                    let destination = pt(mapped(source))
                    if j == 0 { warped.move(to: destination) }
                    else { warped.addLine(to: destination) }
                }
            }
        }
        lines(x, y, span: halfWidth, reach: halfHeight)
        lines(y, x, span: halfHeight, reach: halfWidth)
        ctx.stroke(original, with: .color(.primary.opacity(0.16)), lineWidth: 0.8)
        ctx.stroke(warped, with: .color(GuidePen.tint.opacity(opacity)),
                   style: StrokeStyle(lineWidth: 1, lineJoin: .round))
    }

    /// Polyline; segments in front stroke fully, those behind at 30%.
    func path(_ points: [V], _ color: Color = GuidePen.ink, width: CGFloat = 1,
              closed: Bool = false, dash: [CGFloat] = []) {
        guard points.count > 1 else { return }
        let viewed = points.map(view)
        var front = Path(), back = Path()
        let count = closed ? viewed.count : viewed.count - 1
        for i in 0..<count {
            let a = viewed[i], b = viewed[(i + 1) % viewed.count]
            let pa = CGPoint(x: Double(size.width) / 2 + a.x * scale, y: Double(size.height) / 2 - a.y * scale)
            let pb = CGPoint(x: Double(size.width) / 2 + b.x * scale, y: Double(size.height) / 2 - b.y * scale)
            if a.z + b.z >= 0 {
                front.move(to: pa); front.addLine(to: pb)
            } else {
                back.move(to: pa); back.addLine(to: pb)
            }
        }
        let style = StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round, dash: dash)
        ctx.stroke(back, with: .color(color.opacity(0.3)), style: style)
        ctx.stroke(front, with: .color(color), style: style)
    }

    func line(_ a: V, _ b: V, _ color: Color = GuidePen.ink, width: CGFloat = 1, dash: [CGFloat] = []) {
        path([a, b], color, width: width, dash: dash)
    }

    func area(_ points: [V], _ color: Color) {
        guard points.count > 2 else { return }
        var shape = Path()
        shape.move(to: pt(points[0]))
        for point in points.dropFirst() { shape.addLine(to: pt(point)) }
        shape.closeSubpath()
        ctx.fill(shape, with: .color(color))
    }

    func dot(_ v: V, _ color: Color = GuidePen.ink, radius: CGFloat = 2.5) {
        let c = pt(v)
        let shown = view(v).z >= 0 ? color : color.opacity(0.4)
        ctx.fill(Path(ellipseIn: CGRect(x: c.x - radius, y: c.y - radius, width: radius * 2, height: radius * 2)),
                 with: .color(shown))
    }

    /// Circle of radius `r` about `centre` in the plane spanned by unit `u`, `v`.
    func ring(_ centre: V, _ u: V, _ v: V, _ r: Double, _ color: Color = GuidePen.ink,
              width: CGFloat = 1, dash: [CGFloat] = []) {
        guard r > 0 else { return }
        let points: [V] = (0..<48).map {
            let a = Double($0) / 48 * 2 * .pi
            return centre + (u * cos(a) + v * sin(a)) * r
        }
        path(points, color, width: width, closed: true, dash: dash)
    }

    /// A sphere as its outline plus an equator and one meridian.
    func sphere(_ centre: V = .zero, _ r: Double, _ color: Color = GuidePen.ink, width: CGFloat = 1) {
        guard r > 0 else { return }
        let c = pt(centre)
        let radius = r * scale
        ctx.stroke(Path(ellipseIn: CGRect(x: Double(c.x) - radius, y: Double(c.y) - radius,
                                          width: radius * 2, height: radius * 2)),
                   with: .color(color.opacity(0.45)), lineWidth: width)
        ring(centre, V(1, 0, 0), V(0, 0, 1), r, color, width: width)
        ring(centre, V(1, 0, 0), V(0, 1, 0), r, color, width: width * 0.8)
    }

    func box(_ lo: V, _ hi: V, _ color: Color = GuidePen.ink, width: CGFloat = 1, dash: [CGFloat] = []) {
        func corner(_ i: Int) -> V {
            V(i & 1 == 0 ? lo.x : hi.x, i & 2 == 0 ? lo.y : hi.y, i & 4 == 0 ? lo.z : hi.z)
        }
        for i in 0..<8 {
            for bit in [1, 2, 4] where i & bit == 0 {
                line(corner(i), corner(i | bit), color, width: width, dash: dash)
            }
        }
    }

    /// Line with a head at `b`.
    func arrow(_ a: V, _ b: V, _ color: Color = GuidePen.tint) {
        arrow(from: pt(a), to: pt(b), color)
    }

    private func arrow(from pa: CGPoint, to pb: CGPoint, _ color: Color) {
        let dx = Double(pb.x - pa.x), dy = Double(pb.y - pa.y)
        let length = (dx * dx + dy * dy).squareRoot()
        guard length > 3 else { return }
        var shaft = Path()
        shaft.move(to: pa)
        shaft.addLine(to: pb)
        ctx.stroke(shaft, with: .color(color), style: StrokeStyle(lineWidth: 1.3, lineCap: .round))
        let ux = dx / length, uy = dy / length, h = min(5.0, length / 2)
        var head = Path()
        head.move(to: pb)
        head.addLine(to: CGPoint(x: Double(pb.x) - h * ux + h * 0.5 * uy, y: Double(pb.y) - h * uy - h * 0.5 * ux))
        head.addLine(to: CGPoint(x: Double(pb.x) - h * ux - h * 0.5 * uy, y: Double(pb.y) - h * uy + h * 0.5 * ux))
        head.closeSubpath()
        ctx.fill(head, with: .color(color))
    }

    func label(_ text: String, at v: V) {
        ctx.draw(Text(text).font(.system(size: 9, weight: .medium)).foregroundColor(.secondary), at: pt(v))
    }

    /// Faint x / y / z axes with letters at their positive ends.
    func axes(_ reach: Double? = nil) {
        let r = reach ?? extent * 0.92
        for (axis, name) in [(V(1, 0, 0), "x"), (V(0, 1, 0), "y"), (V(0, 0, 1), "z")] {
            line(axis * -r, axis * r, GuidePen.faint, width: 0.75)
            label(name, at: axis * (r * 1.08))
        }
    }

    /// The orbiting sample and its image in the kaleidoscope wedge.
    func probe(_ from: V, _ to: V) {
        line(from, to, GuidePen.tint, width: 1, dash: [3, 3])
        dot(from, GuidePen.ink, radius: 3)
        dot(to, GuidePen.tint, radius: 3.5)
    }

    /// Put a chevron at the edge when a large displacement leaves the plot.
    func indicator(for point: V, color: Color) {
        let c = pt(.zero), p = pt(point)
        let x = p.x - c.x, y = p.y - c.y
        let t = min((c.x - 6) / max(abs(x), 1e-6), (c.y - 6) / max(abs(y), 1e-6))
        let u = t - 11 / max(hypot(x, y), 1)
        arrow(from: CGPoint(x: c.x + x * u, y: c.y + y * u),
              to: CGPoint(x: c.x + x * t, y: c.y + y * t), color)
    }

    /// Hollow input, filled output. Keep the arrowhead clear of both markers
    /// and their contrast constant as they travel behind the origin.
    func mappedPoint(_ from: V, _ to: V, halo: Bool = false, tint: Color = GuidePen.tint,
                     marksStart: Bool = true) {
        let a = pt(from), b = pt(to)
        let length = hypot(b.x - a.x, b.y - a.y)
        let bounds = CGRect(origin: .zero, size: projection.size).insetBy(dx: 5, dy: 5)
        let visible = bounds.contains(b)
        if length > 12 {
            let dx = (b.x - a.x) * 5.5 / length, dy = (b.y - a.y) * 5.5 / length
            let start = CGPoint(x: a.x + dx, y: a.y + dy)
            var end = CGPoint(x: b.x - dx, y: b.y - dy)
            if !visible {
                // Clip the arrow at its intersection with the plot boundary.
                // A filled result marker always means the true projected point.
                let x = b.x - a.x, y = b.y - a.y
                let tx = x == 0 ? 1 : ((x > 0 ? bounds.maxX : bounds.minX) - a.x) / x
                let ty = y == 0 ? 1 : ((y > 0 ? bounds.maxY : bounds.minY) - a.y) / y
                end = CGPoint(x: a.x + x * min(tx, ty), y: a.y + y * min(tx, ty))
            }
            arrow(from: start, to: end, tint)
        }
        if marksStart {
            ctx.stroke(Path(ellipseIn: CGRect(x: a.x - 5, y: a.y - 5, width: 10, height: 10)),
                       with: .color(.primary.opacity(0.8)), lineWidth: 1.5)
        }
        guard visible else { return }
        if halo {
            let background: Color = ctx.environment.colorScheme == .dark ? .black : .white
            ctx.fill(Path(ellipseIn: CGRect(x: b.x - 4.5, y: b.y - 4.5, width: 9, height: 9)), with: .color(background))
        }
        ctx.fill(Path(ellipseIn: CGRect(x: b.x - 3.5, y: b.y - 3.5, width: 7, height: 7)),
                 with: .color(tint))
    }

    /// One hop per repeated step: hollow start, small waypoints, filled end.
    /// The first hop to leave the plot ends the trail with an arrow at the edge.
    func trail(_ points: [V], tint: Color = GuidePen.tint, marksStart: Bool = true) {
        guard let first = points.first, let end = points.last else { return }
        guard points.count > 2 else {
            mappedPoint(first, end, halo: true, tint: tint, marksStart: marksStart)
            return
        }
        let bounds = CGRect(origin: .zero, size: projection.size).insetBy(dx: 5, dy: 5)
        let exit = points.indices.dropFirst().first(where: { !bounds.contains(pt(points[$0])) })
        let last = exit ?? (points.count - 1)
        for i in 1..<last {
            line(points[i - 1], points[i], tint.opacity(0.55))
            dot(points[i], tint, radius: 2)
        }
        if marksStart {
            let a = pt(first)
            ctx.stroke(Path(ellipseIn: CGRect(x: a.x - 5, y: a.y - 5, width: 10, height: 10)),
                       with: .color(.primary.opacity(0.8)), lineWidth: 1.5)
        }
        mappedPoint(points[last - 1], points[last], halo: true, tint: tint, marksStart: false)
    }
}

// MARK: - Art

/// One drawing and one caption per transformation kind. Values are the op's
/// authored ones, clamped the way the GPU packer clamps them, and each probe
/// image is computed with the same formula as the shader's warp function.
enum TransformGuideArt {
    private typealias V = SIMD3<Double>

    private static func fmt(_ value: Double) -> String { String(format: "%.2f", locale: .current, value) }
    private static func fraction(_ value: Double) -> Double { value - value.rounded(.down) }
    private static func mix(_ a: V, _ b: V, _ t: Double) -> V { a + (b - a) * t }

    /// Ease the reference lattice into the result, hold it there, then
    /// return smoothly to the unwarped view.
    static func gridProgress(at time: Double) -> Double {
        let phase = time.truncatingRemainder(dividingBy: 8)
        let t = min(1, max(0, min(phase - 0.4, 7.6 - phase) / 2.5))
        return t * t * (3 - 2 * t)
    }

    private static func axisVector(_ op: SpaceWarpOpValue) -> V {
        V(Double(op.axis.x), Double(op.axis.y), Double(op.axis.z))
    }

    private static func mirrorShares(_ op: SpaceWarpOpValue) -> V {
        let axes = op.kind == .offsetFold ? V.one : simd_clamp(axisVector(op), .zero, .one)
        return axes * min(max(Double(op.strength), 0), 1)
    }

    /// The op's unit axis and two unit vectors across it.
    private static func frame(_ op: SpaceWarpOpValue) -> (n: V, u: V, v: V) {
        let n = V(spaceWarpUnitAxis(op.axis, for: op.kind))
        let u = simd_normalize(simd_cross(abs(n.y) < 0.9 ? V(0, 1, 0) : V(1, 0, 0), n))
        return (n, u, simd_cross(n, u))
    }

    private static func sphereFoldRadii(_ op: SpaceWarpOpValue) -> (min: Double, max: Double) {
        let floor = op.kind == .sphereFold ? 0.01 : 0.05
        let minR = max(Double(op.p1), floor)
        return (minR, max(Double(op.p2), minR + floor))
    }

    private static func tilingEdges(_ op: SpaceWarpOpValue) -> V {
        let size = max(Double(op.p1), 0.05)
        func edge(_ proportion: Float) -> Double {
            proportion < 0.05 ? 0 : max(size * Double(proportion), 0.05)
        }
        return V(edge(op.axis.x), edge(op.axis.y), edge(op.axis.z))
    }

    private static func boxLimits(_ op: SpaceWarpOpValue) -> V {
        let limit = max(Double(op.p1), 0.01)
        let a = axisVector(op) * limit
        return V(max(a.x, 0.01), max(a.y, 0.01), max(a.z, 0.01))
    }

    static func coxeterOrders(_ op: SpaceWarpOpValue) -> (p: Int, q: Int) {
        op.kind == .icosahedralCut ? (5, 3) : (max(Int(op.p1.rounded()), 2), max(Int(op.p2.rounded()), 2))
    }

    static func coxeterIsSpherical(_ op: SpaceWarpOpValue) -> Bool {
        let orders = coxeterOrders(op)
        return 1.0 / Double(orders.p) + 1.0 / Double(orders.q) > 0.5 + 1e-9
    }

    // MARK: Captions

    static func caption(_ op: SpaceWarpOpValue, point: SIMD3<Double>? = nil, highlight: CoxeterAngle? = nil) -> String {
        if op.kind == .coxeter, let highlight {
            let angle = CoxeterDynkinDiagram.mirrorAngleRadians(order: highlight.order(in: op))
            return String(localized: "\(highlight.letter) · \(highlight.pairName) meet at \(String(format: "%.2f", locale: .current, angle)) radians.")
        }
        let s = Double(op.strength)
        if s <= 0 && op.kind != .inversion && op.kind != .scale && op.kind != .rotate && op.kind != .mandelboxStep
            && op.kind != .vortex && op.kind != .spiralRepeat && op.kind != .helicalRepeat && op.kind != .pinchBulge
            && op.kind != .rotate4D && op.kind != .mobius {
            return String(localized: "Every point stays in place at this setting")
        }
        // A partial fold can stop short of the mirror or target chamber.
        func blend(_ description: String) -> String {
            s < 1 ? String(localized: "\(description) · \(String(format: "%.1f", locale: .current, 100 * s))% blend") : description
        }
        switch op.kind {
        case .twist:
            return String(localized: "The column turns farther as you move along the axis")
                + (op.p2 > 0.5 ? " (reversed)" : "")
        case .bend:
            return String(localized: "The farther a line is from the shared axis, the more it tilts")
        case .ripple:
            return String(localized: "The wave bunches and spreads evenly spaced sheets along the axis")
        case .rotate:
            return String(localized: "The dashed cube turns \(fmt(s))° about the axis")
        case .vortex:
            return s == 0 ? String(localized: "At zero turn the grid stays straight")
                : String(localized: "The turn fades from \(String(format: "%.0f°", locale: .current, s)) at the centre to zero at the circle")
        case .spiralRepeat:
            return String(localized: "Each smaller copy turns \(String(format: "%.0f°", locale: .current, s)). The arrow maps a point back to the original.")
        case .helicalRepeat:
            return String(localized: "Each layer rises \(fmt(max(0.05, Double(op.p1)))) and turns \(String(format: "%.0f°", locale: .current, s)) about Y. The arrow returns to the original.")
        case .ringWrap:
            let copies = max(Int(op.p1.rounded()), 1)
            return copies == 1
                ? String(localized: "One long copy bends around the whole ring. The arrow maps a point back to the original.")
                : String(localized: "\(copies) copies bend around the ring. The arrow maps a point back to the original.")
        case .rotate4D:
            return s == 0 ? String(localized: "At zero turn the grid stays straight")
                : String(localized: "The ring stays still while the grid flows through it. A half turn swaps inside and outside.")
        case .mobius:
            if let general = op.general {
                if SpaceWarpStackSimplifier.isSkipped(op) { return String(localized: "Every point stays in place at this setting") }
                return general.inverts
                    ? String(localized: "Space turns inside out through the sphere, then turns, scales and moves.")
                    : String(localized: "The grid turns, scales and moves as one piece.")
            }
            if s == 0 && op.p2 == 0 { return String(localized: "At zero shift and twist the grid stays straight") }
            return s == 0 ? String(localized: "The grid turns about the axis while the sphere stays in place.")
                : String(localized: "The sphere keeps its shape while the grid slides along the axis, from one pole toward the other.")
        case .juliaStep:
            let count = juliaCount(op)
            if count == 0 { return String(localized: "At zero iterations every point stays in place") }
            let orbit = juliaOrbit(point ?? juliaExample, op: op)
            if orbit.escaped {
                return String(localized: "The point passed radius 4 after \(orbit.points.count - 1) of \(count) steps and stops there.")
            }
            return String(localized: "X + Yi is one complex number. Each step squares its radius, doubles its angle and adds the offset. The dotted twin lands on the same point.")
        case .pinchBulge:
            if s == 0 { return String(localized: "At zero the grid stays straight") }
            return s > 0 ? String(localized: "Pulling sample points inward makes the shape bulge outward")
                : String(localized: "Pushing sample points outward pinches the shape inward")
        case .translate:
            return op.axis == .zero ? String(localized: "Zero offset leaves the cube in place") : String(localized: "The arrow shows how far the dashed cube moves")
        case .scale:
            if s == 0 { return String(localized: "Every corner of the dashed cube collapses to the centre") }
            return s < 0 ? String(localized: "The cube scales by ×\(fmt(abs(s))) and flips through the centre")
                : String(localized: "The cube scales by ×\(fmt(abs(s)))")
        case .mirror:
            let share = mirrorShares(op)
            if share == .zero { return String(localized: "All mirror planes are off. The point stays in place") }
            if share == .one { return String(localized: "Each mirror flips a negative coordinate to positive") }
            func percent(_ value: Double) -> String { value.formatted(.percent.precision(.fractionLength(1))) }
            return String(localized: "Mirror amount by axis · X \(percent(Double(share.x)))  Y \(percent(Double(share.y)))  Z \(percent(Double(share.z)))")
        case .offsetFold:
            return blend(String(localized: "Add the offset to each coordinate, then drop the minus signs"))
        case .planeFold:
            return blend(String(localized: "Only points behind the plane move toward their reflections"))
        case .mengerFold:
            return blend(String(localized: "Drop the signs, then sort the coordinates from largest (X) to smallest (Z)"))
        case .kaleidoscope:
            let segments = max(Double(op.p1).rounded(), 2)
            let count = String(format: "%.0f", locale: .current, segments)
            let detail = segments > Double(maxKaleidoscopeSpokes)
                ? String(localized: "selected edges shown")
                : String(localized: "\(String(format: "%.4g", locale: .current, 360 / segments))° each")
            return blend(String(localized: "\(count) wedges fold toward the tinted wedge · \(detail)"))
        case .boxFold:
            return op.p2 > 0.5
                ? blend(String(localized: "Each neighbouring box reflects into the middle one"))
                : blend(String(localized: "Outside points reflect once at each wall they cross"))
        case .tiling:
            let edges = tilingEdges(op)
            if edges.x == 0 && edges.y == 0 && edges.z == 0 { return String(localized: "No repeat along any axis") }
            let axis = edges.x >= max(edges.y, edges.z) ? "X" : edges.y >= edges.z ? "Y" : "Z"
            let rule = op.p2 > 0.5 ? String(localized: "Alternate cells flip the point") : String(localized: "The point keeps its place in each cell")
            return blend(String(localized: "\(rule) · \(axis) row"))
        case .sphereFold:
            let r = sphereFoldRadii(op)
            return blend(String(localized: "Points inside \(fmt(r.max)) move outward. The core inside \(fmt(r.min)) scales uniformly"))
        case .circle:
            let r = sphereFoldRadii(op)
            return blend(String(localized: "Tube radii \(fmt(r.min)) and \(fmt(r.max)). The fold preserves height along the axis"))
        case .inversion:
            let r = max(Double(op.p1), 0.05)
            let p = inversionStart(point, radius: r)
            let out = inversion(axisVector(op) + p, op: op) - axisVector(op)
            let d = simd_length(p), end = simd_length(out)
            let distances = String(localized: "Distance from centre  \(fmt(d)) → \(fmt(end))")
            if s <= 0 { return distances + String(localized: "\nIncrease Amount to bend the grid") }
            if d < 1e-6 { return distances + String(localized: "\nThe centre stays fixed") }
            if abs(d - r) < r * 0.01 { return distances + String(localized: "\nPoints on the circle stay fixed") }
            let change = d < r ? String(localized: "Inside points move out") : String(localized: "Outside points move in")
            return distances + "\n" + change
        case .shells:
            return s >= 1 ? String(localized: "The distance to the nearest ring becomes the new radius") : blend(String(localized: "Move toward the distance to the nearest ring"))
        case .scaleRepeat:
            let factor = fmt(max(Double(op.p1), 1.1))
            let inner = initialRadius(op), outer = fmt(inner * max(Double(op.p1), 1.1))
            return blend(String(localized: "Dashed: the part of the shape that is kept, between radius \(fmt(inner)) and \(outer). Coloured: where it appears, ×\(factor) bigger in each ring."))
        case .compressionShells:
            let core = min(max(Double(op.axis.x), 0.05), 0.95)
            return String(localized: "Adjacent shells push in opposite directions. The middle \(String(format: "%.0f", locale: .current, 100 * core))% of each shell shifts evenly.")
        case .mandelboxStep:
            if s == 0 { return String(localized: "At zero scale, adding the start puts the point back where it began.") }
            return String(localized: "The grid shows the full warp. The arrows trace one point.")
        case .mandelbulbStep:
            return op.p2 > 0.5
                ? String(localized: "Each arrow raises a point to the power \(fmt(s)), then adds the constant C.")
                : String(localized: "Each arrow raises a point to the power \(fmt(s)), then adds the point's own start.")
        case .coxeter, .icosahedralCut:
            let guide = CoxeterGuide(op)
            let orders = coxeterOrders(op)
            let third = guide.fold.honeycomb ? ",\(Int(op.axis.x.rounded()))" : ""
            let symbol = "{\(orders.p),\(orders.q)\(third)}"
            let start = coxeterHandle(op, time: 2.2, turn: 0, size: .zero, point: point).point
            let sample = guide.sample(time: 2.2, point: start)
            if !sample.finished { return String(localized: "\(symbol) reached the fold limit before settling.") }
            if sample.count == 0 { return String(localized: "\(symbol) · The point is already in the orange chamber.") }
            if s < 1 {
                return String(localized: "\(symbol) · \(String(format: "%.1f", locale: .current, 100 * s))% of the way to the folded point in orange.")
            }
            // The catalog supplies the singular and plural forms.
            return String(localized: "\(symbol) · \(sample.count) folds take the point into the orange chamber.")
        }
    }

    // MARK: Slider comparisons

    struct Comparison {
        enum Detail {
            case bounds, angle, components, signedScale, fold, bend, sort, compression
            case mandelbox(MandelboxDetail)
            case coxeterSize, chamberBlend, juliaSquare, juliaRadius, pinchImage, helixSpacing
        }
        let detail: Detail
        let overview: String
        let title: String
        let caption: String

        func value(_ op: SpaceWarpOpValue, _ field: SpaceWarpField) -> String {
            if field == .strength, let format = op.kind.strengthFormat { return format(op.strength) }
            if op.kind == .juliaStep { return String(format: "%.3f", locale: .current, op[field]) }
            // Source Angle is stored in radians but edited in degrees. Rotate
            // already stores degrees. Display the same units as the slider.
            if case .angle = detail {
                let source = op.kind == .coxeter || op.kind == .icosahedralCut
                return String(format: source ? "%.0f°" : "%.2f°", locale: .current, source ? op.axis.z * 180 / .pi : op.strength)
            }
            return fmt(Double(op[field]))
        }
    }

    /// Pair a control only when the extra view can expose something hidden by
    /// projection, automatic framing, or another stage of the transformation.
    static func comparison(_ op: SpaceWarpOpValue, field: SpaceWarpField?,
                           initial: SpaceWarpOpValue? = nil, point: SIMD3<Double>? = nil) -> Comparison? {
        guard let field else { return nil }
        let axis = field == .axisX ? "X" : field == .axisY ? "Y" : "Z"
        func pair(_ detail: Comparison.Detail, _ text: String, overview: String? = nil, title: String? = nil) -> Comparison {
            Comparison(detail: detail, overview: overview ?? op.kind.displayName,
                       title: title ?? op.kind.musicFieldLabel(field), caption: text)
        }
        switch (op.kind, field) {
        case (.vortex, .strength):
            return pair(.angle, String(localized: "The dial shows the full turn near the centre. The outer rim stays fixed."),
                        overview: String(localized: "Warped grid"), title: String(localized: "Centre turn"))
        case (.vortex, .param1), (.pinchBulge, .param1):
            return pair(.bounds, String(localized: "Only points inside the circle can move"), overview: String(localized: "Warped grid"))
        case (.rotate4D, .strength):
            return pair(.angle, String(localized: "At 180° the inside and outside have traded places"),
                        overview: String(localized: "Warped grid"))
        case (.rotate4D, .param1):
            return pair(.bounds, String(localized: "Points on the ring of this radius stay fixed"), overview: String(localized: "Warped grid"))
        case (.mobius, .param1):
            return pair(.bounds, String(localized: "The sphere of this radius maps onto itself"), overview: String(localized: "Warped grid"))
        case (.pinchBulge, .strength):
            return pair(.pinchImage, String(localized: "The same circle grows when sample points move inward and shrinks when they move out."),
                        overview: String(localized: "Sample grid"), title: String(localized: "Visible shape"))
        case (.spiralRepeat, .strength):
            return pair(.angle, String(localized: "The angle adds up with each smaller copy"), overview: String(localized: "Nested copies"), title: String(localized: "One turn"))
        case (.helicalRepeat, .strength):
            return pair(.angle, String(localized: "Look down the Y axis to see the turn from one layer to the next"),
                        overview: String(localized: "Layers"), title: String(localized: "Turn from above"))
        case (.helicalRepeat, .param1), (.helicalRepeat, .param2):
            let rise = field == .param1
            return pair(.helixSpacing, rise ? String(localized: "Rise sets the vertical gap between adjacent layers")
                        : String(localized: "Orbit Radius sets the distance from each copy to the vertical axis"),
                        overview: String(localized: "Layers"), title: rise ? String(localized: "Side view") : String(localized: "Top view"))
        case (.juliaStep, .strength):
            return pair(.juliaRadius, String(localized: "The graph follows the point's distance from the centre. Past 4 it takes no more steps."),
                        overview: String(localized: "Mapped circle"), title: String(localized: "Radius by step"))
        case (.juliaStep, .param1), (.juliaStep, .param2):
            let offset = field == .param1 ? String(localized: "Teal squares the point and doubles its angle. Real then slides it along X.")
                : String(localized: "Teal squares the point and doubles its angle. Imaginary then slides it along Y.")
            return pair(.juliaSquare, offset,
                        overview: String(localized: "Mapped circle"), title: String(localized: "One step"))
        case (.inversion, .param1):
            return pair(.bounds, String(localized: "The circle marks the radius where points stay fixed"), overview: String(localized: "Warped grid"))
        case (.inversion, .axisX), (.inversion, .axisY), (.inversion, .axisZ),
             (.pinchBulge, .axisX), (.pinchBulge, .axisY), (.pinchBulge, .axisZ):
            return pair(.bounds, String(localized: "Centre \(axis) shifts the sphere along the \(axis) axis"), overview: String(localized: "Warped grid"))
        case (.shells, .param1):
            return pair(.bounds, String(localized: "Spacing changes the distance between every pair of rings"))
        case (.shells, .param2):
            return pair(.bounds, String(localized: "Offset slides the rings together, keeping the gaps equal"))
        case (.scaleRepeat, .param1), (.spiralRepeat, .param1):
            return pair(.bounds, String(localized: "Each radius is \(fmt(max(Double(op.p1), 1.1))) times the previous radius"))
        case (.scaleRepeat, .param2), (.spiralRepeat, .param2):
            return pair(.bounds, op.kind == .scaleRepeat
                        ? String(localized: "Zoom Phase grows every copy toward the next. At 1, each copy has taken the next one's place.")
                        : String(localized: "Zoom Phase moves the rings through one cycle"))
        case (.scaleRepeat, .axisX), (.spiralRepeat, .param3):
            return pair(.bounds, String(localized: "Initial Radius moves every ring edge, and changes which part of the shape is kept"))
        case (.boxFold, .param1), (.tiling, .param1):
            if op.kind == .tiling && tilingEdges(op) == .zero { return nil }
            return pair(.bounds, op.kind == .boxFold ? String(localized: "Fold Limit moves all six walls") : String(localized: "Cell Size scales all repeating directions"))
        case (.boxFold, .axisX), (.boxFold, .axisY), (.boxFold, .axisZ):
            return pair(.bounds, String(localized: "Limit \(axis) moves only the two \(axis) walls"))
        case (.tiling, .axisX), (.tiling, .axisY), (.tiling, .axisZ):
            return pair(.bounds, op[field] < 0.05 ? String(localized: "Repeating along \(axis) is off") : String(localized: "Cell \(axis) changes the spacing along \(axis)"))
        case (.rotate, .strength):
            return pair(.angle, String(localized: "Look along the axis to see the angle of the turn"), title: String(localized: "Angle"))
        case (.coxeter, .strength), (.icosahedralCut, .strength):
            return pair(.chamberBlend, String(localized: "\(op.kind.amountLabel.localizedDisplay) blends the start with the fully folded point"),
                        overview: String(localized: "Result"), title: String(localized: "Blend"))
        case (.coxeter, .axisZ), (.icosahedralCut, .axisZ):
            return pair(.angle, String(localized: "The mirrors turn around the vertical axis"), overview: String(localized: "Mirrors"))
        case (.coxeter, .axisY):
            let fold = CoxeterGuide(op).fold
            guard fold.honeycomb || fold.plate else { return nil }
            if !fold.flat { return pair(.coxeterSize, String(localized: "Ball Radius sets the outer boundary of the grid"), title: String(localized: "Ball Radius")) }
            return fold.honeycomb
                ? pair(.coxeterSize, String(localized: "Cell Size measures from the centre to a face"), title: String(localized: "Cell Size"))
                : pair(.coxeterSize, String(localized: "Tile Size sets the distance to the outer mirror"), title: String(localized: "Tile Size"))
        case (.scale, .strength):
            let caption = op.strength == 0 ? String(localized: "At zero, every point lands at the centre")
                : op.strength < 0 ? String(localized: "Negative scale flips the point through the centre") : String(localized: "Positive scale keeps the point on the same side")
            return pair(.signedScale, caption, title: String(localized: "Signed scale"))
        case (.mandelboxStep, _):
            guard let stage = MandelboxStage(field) else { return nil }
            let start = mandelboxHandle(initial ?? op, turn: 0, size: .zero, point: point).point
            let detail = MandelboxDetail(stage, start: start, op: op)
            return pair(.mandelbox(detail), detail.caption(op, field: field), overview: String(localized: "All steps"), title: stage.title)
        case (.mengerFold, .strength):
            return pair(.sort, op.strength >= 1 ? String(localized: "At 1 and above, X gets the largest magnitude and Z the smallest")
                        : String(localized: "Drop the signs, sort, then blend toward those values"), overview: String(localized: "In 3D"), title: String(localized: "Full fold"))
        case (.compressionShells, .param1):
            return pair(.compression, String(localized: "All four shells grow in proportion"), overview: String(localized: "Shells"))
        case (.compressionShells, _):
            let text: String
            switch field {
            case .strength: text = String(localized: "The dip shows how far the outer shell moves inward")
            case .param2: text = String(localized: "Wider regions move more points farther inward")
            case .axisX: text = String(localized: "A wider flat core reduces the peak shift")
            default: return nil
            }
            return pair(.compression, text, overview: String(localized: "Shells"), title: String(localized: "Outer shell"))
        case (.translate, _):
            return pair(.components, String(localized: "Amount multiplies each offset to give the actual move"), title: String(localized: "Displacement"))
        case (.bend, .strength):
            return pair(.bend, String(localized: "The side view shows how a straight row bends"), title: String(localized: "Side view"))
        case (.rotate, _), (.vortex, _), (.spiralRepeat, _), (.rotate4D, _),
             (.ringWrap, .axisX), (.ringWrap, .axisY), (.ringWrap, .axisZ),
             (.planeFold, .axisX), (.planeFold, .axisY), (.planeFold, .axisZ),
             (.bend, .axisX), (.bend, .axisY), (.bend, .axisZ):
            let plane = op.kind == .planeFold
            let text = op.axis == .zero ? String(localized: "A zero axis defaults to positive Y")
                : plane ? String(localized: "The normal points straight out of the plane") : String(localized: "Only the direction of the axis matters")
            return pair(.components, text, title: plane ? String(localized: "Unit normal") : String(localized: "Unit axis"))
        case (.mirror, .axisX), (.mirror, .axisY), (.mirror, .axisZ):
            return pair(.fold, String(localized: "Only negative \(axis) values move when you change Fold \(axis)"))
        case (.offsetFold, .axisX), (.offsetFold, .axisY), (.offsetFold, .axisZ):
            return pair(.fold, String(localized: "The crease moves opposite to Offset \(axis)"))
        case (.planeFold, .param1), (.planeFold, .strength):
            return pair(.fold, field == .param1 ? String(localized: "The corner of the graph marks the plane")
                        : String(localized: "At half fold, points behind the plane land on it"), title: String(localized: "Across plane"))
        default:
            return nil
        }
    }

    /// Keep the picked point, viewing angle and grid origin throughout the
    /// edit. For growing solids, leave room for the larger of the two shapes.
    static func comparisonHandle(_ op: SpaceWarpOpValue, initial: SpaceWarpOpValue,
                                 field: SpaceWarpField, turn: Double, size: CGSize,
                                 point: SIMD3<Double>?, coxeterCamera: CoxeterCamera? = nil) -> GuideHandle? {
        if op.kind == .coxeter || op.kind == .icosahedralCut {
            // Show the source rotation relative to the initial camera, even
            // when the selected angle is normally kept facing the viewer.
            var view = coxeterCamera
            if field == .axisZ { view?.yaw += Double(op.axis.z - initial.axis.z) }
            let start = coxeterHandle(initial, time: 2.2, turn: turn, size: size, point: point)
            return coxeterHandle(op, time: 2.2, turn: turn, size: size, point: start.point, camera: view)
        }
        if op.kind == .mandelboxStep {
            let base = mandelboxHandle(initial, turn: turn, size: size, point: point, paired: true)
            var camera = base.projection
            let map = MandelboxMap(op)
            camera.extent = max(camera.extent, 2 * map.limit, 1.1 * map.fixed)
            let steps = map.stages(base.point)
            let farthest = max(simd_length(steps.sphere), simd_length(steps.scaled), simd_length(steps.result))
            // Fit moderate excursions, but keep a legible box and an edge
            // arrow when the sphere step magnifies a point many times over.
            camera.extent = max(camera.extent, min(1.15 * farthest, 2 * camera.extent))
            return GuideHandle(projection: camera, point: base.point)
        }
        guard let base = handle(initial, time: 2.2, turn: turn, size: size, point: point) else { return nil }
        var camera = base.projection
        if op.kind == .inversion {
            let r = max(Double(initial.p1), 0.05)
            let travel = Double(op.kind.range(for: field).upperBound)
            let reach = field == .param1 ? travel : r + abs(Double(initial[field])) + travel
            camera.extent = max(camera.extent, 1.1 * reach)
        } else if op.kind == .pinchBulge && (field == .axisX || field == .axisY || field == .axisZ) {
            let reach = max(Double(op.p1), 0.05) + abs(Double(op[field] - initial[field]))
            camera.extent = max(camera.extent, 1.1 * reach)
        } else if op.kind == .spiralRepeat && field == .param2 {
            // Hold the camera through a complete zoom so the copies grow
            // relative to the grid rather than zooming the camera with them.
            let factor = max(Double(op.p1), 1.1)
            camera.extent = 1.1 * initialRadius(op) * factor * factor
        } else if let live = handle(op, time: 2.2, turn: turn, size: size, point: base.point) {
            camera.extent = max(camera.extent, live.projection.extent)
        }
        if op.kind == .planeFold {
            let n = frame(op).n, h = simd_dot(base.point, n)
            let end = base.point + n * (foldedHeight(h, op: op) - h)
            camera.extent = max(camera.extent, 1.15 * simd_length(end))
        }
        return GuideHandle(projection: camera, point: base.point)
    }

    static func drawComparison(_ op: SpaceWarpOpValue, initial: SpaceWarpOpValue,
                               field: SpaceWarpField, detail: Comparison.Detail, point: SIMD3<Double>?,
                               ctx: GraphicsContext, size: CGSize) {
        switch detail {
        case .angle: drawAngle(op, initial: initial, ctx: ctx, size: size)
        case .components: drawComponents(op, initial: initial, ctx: ctx, size: size)
        case .signedScale: drawSignedScale(op, initial: initial, ctx: ctx, size: size)
        case .fold:
            // The input is in world coordinates and independent of the camera angle.
            if let start = handle(initial, time: 2.2, turn: 0, size: size, point: point)?.point {
                drawFoldProfile(op, initial: initial, field: field, start: start, ctx: ctx, size: size)
            }
        case .sort:
            if let start = handle(initial, time: 2.2, turn: 0, size: size, point: point)?.point {
                drawSort(start, ctx: ctx, size: size)
            }
        case .bend: drawBendProfile(op, initial: initial, ctx: ctx, size: size)
        case .mandelbox(let step):
            drawMandelboxComparison(step, initial: initial, field: field, ctx: ctx, size: size)
        case .compression: drawCompressionComparison(op, initial: initial, field: field, ctx: ctx, size: size, detail: true)
        case .coxeterSize: drawCoxeterSize(op, initial: initial, ctx: ctx, size: size)
        case .chamberBlend: drawChamberBlend(op, initial: initial, ctx: ctx, size: size)
        case .bounds: drawBounds(op, initial: initial, field: field, ctx: ctx, size: size)
        case .juliaSquare:
            if let start = handle(initial, time: 2.2, turn: 0, size: size, point: point)?.point {
                drawJuliaSquare(op, initial: initial, start: start, ctx: ctx, size: size)
            }
        case .juliaRadius:
            if let start = handle(initial, time: 2.2, turn: 0, size: size, point: point)?.point {
                drawJuliaRadius(op, initial: initial, start: start, ctx: ctx, size: size)
            }
        case .pinchImage: drawPinchImage(op, initial: initial, ctx: ctx, size: size)
        case .helixSpacing: drawHelixSpacing(op, initial: initial, field: field, ctx: ctx, size: size)
        }
    }

    // The dial looks down the positive rotation axis. For Source Angle,
    // screen right/up correspond to world +X/−Z, as in CoxeterGuide.world.
    static func guideAngle(_ op: SpaceWarpOpValue) -> Double {
        switch op.kind {
        case .rotate, .vortex, .spiralRepeat, .helicalRepeat, .rotate4D: Double(op.strength) * .pi / 180
        default: Double(op.axis.z)
        }
    }

    private static func drawAngle(_ op: SpaceWarpOpValue, initial: SpaceWarpOpValue,
                                  ctx: GraphicsContext, size: CGSize) {
        let view = GuidePen(ctx: ctx, projection: GuideProjection(size: size, extent: 1.38, tilt: 0))
        func ray(_ a: Double) -> V { V(cos(a), sin(a), 0) }
        view.ring(.zero, V(1, 0, 0), V(0, 1, 0), 1, GuidePen.faint)
        for i in 0..<24 {
            let unit = ray(Double(i) * .pi / 12)
            view.line(unit * (i.isMultiple(of: 6) ? 0.83 : 0.93), unit, GuidePen.ink)
        }
        view.label("0°", at: V(1.18, 0, 0))
        view.label("+90°", at: V(0, 1.19, 0))
        view.label("−90°", at: V(0, -1.19, 0))
        let angle = guideAngle(op)
        let arc = (0...48).map { ray(angle * Double($0) / 48) }
        view.area([.zero] + arc, GuidePen.wash)
        view.line(.zero, ray(guideAngle(initial)), GuidePen.ink, width: 1.4, dash: [4, 3])
        view.path(arc, GuidePen.tint, width: 1.6)
        view.arrow(.zero, ray(angle))
    }

    static func components(_ op: SpaceWarpOpValue) -> SIMD3<Double> {
        if op.kind == .translate { return axisVector(op) * min(max(Double(op.strength), 0), 1) }
        return V(spaceWarpUnitAxis(op.axis, for: op.kind))
    }

    /// Comparing the effective components reveals when a slider changes only
    /// the length of an axis, which is discarded during GPU packing.
    private static func drawComponents(_ op: SpaceWarpOpValue, initial: SpaceWarpOpValue,
                                       ctx: GraphicsContext, size: CGSize) {
        drawComponentBars(was: components(initial), now: components(op), limit: op.kind == .translate ? 2 : 1,
                          ctx: ctx, size: size)
    }

    private static func drawComponentBars(was: V, now: V, limit: Double, ctx: GraphicsContext, size: CGSize) {
        let centre = size.width / 2
        let unit = (centre - 9) / limit
        let font = Font.system(size: 10, weight: .medium).monospacedDigit()
        for (i, name) in ["X", "Y", "Z"].enumerated() {
            let top = size.height / 3 * (Double(i) + 0.5) - 8
            ctx.draw(Text(name).font(font), at: CGPoint(x: 7, y: top), anchor: .leading)
            ctx.draw(Text(fmt(now[i])).font(font).foregroundColor(GuidePen.tint),
                     at: CGPoint(x: size.width - 7, y: top), anchor: .trailing)
            let y = top + 13
            ctx.fill(Path(CGRect(x: 9, y: y, width: size.width - 18, height: 1)), with: .color(GuidePen.faint))
            ctx.fill(Path(CGRect(x: centre, y: y - 5, width: 1, height: 13)), with: .color(GuidePen.ink))
            for before in [true, false] {
                var track = Path()
                let dy = before ? y - 2 : y + 3
                let value = before ? was[i] : now[i]
                track.move(to: CGPoint(x: centre, y: dy))
                track.addLine(to: CGPoint(x: centre + value * unit, y: dy))
                ctx.stroke(track, with: .color(before ? GuidePen.ink : GuidePen.tint),
                           style: StrokeStyle(lineWidth: before ? 1.5 : 3, lineCap: .round, dash: before ? [3, 3] : []))
            }
        }
    }

    private static func drawSignedScale(_ op: SpaceWarpOpValue, initial: SpaceWarpOpValue,
                                        ctx: GraphicsContext, size: CGSize) {
        let view = GuidePen(ctx: ctx, projection: GuideProjection(size: size, extent: 3.8, tilt: 0))
        let x = V(1, 0, 0)
        view.grid(step: 1, flat: true)
        for i in -3...3 {
            let mark = x * Double(i)
            view.line(mark, mark - V(0, 0.3, 0), GuidePen.ink)
            if i == 0 || abs(i) == 3 { view.label(String(i), at: mark - V(0, 3.1, 0)) }
        }
        // A cube has the same silhouette at opposite scales. An asymmetric
        // triangle keeps its anchor at zero and makes the flip unambiguous.
        for before in [true, false] {
            let factor = Double(before ? initial.strength : op.strength)
            let triangle = [V.zero, x * factor, V(0.75, 0.88, 0) * factor]
            if !before { view.area(triangle, GuidePen.wash) }
            view.path(triangle, before ? GuidePen.ink : GuidePen.tint, width: before ? 1.3 : 1.8,
                      closed: true, dash: before ? [4, 3] : [])
        }
        view.dot(.zero, GuidePen.ink, radius: 2)
        if op.strength == 0 { view.dot(.zero, GuidePen.tint) }
    }

    /// Along a plane normal only the signed height changes. The other two
    /// coordinate folds are separable, so each profile has just one corner.
    static func foldedHeight(_ h: Double, op: SpaceWarpOpValue) -> Double {
        h + 2 * max(0, Double(op.p1) - h) * min(max(Double(op.strength), 0), 1)
    }

    private static func drawFoldProfile(_ op: SpaceWarpOpValue, initial: SpaceWarpOpValue,
                                        field: SpaceWarpField, start: V, ctx: GraphicsContext, size: CGSize) {
        let plane = op.kind == .planeFold
        let axis = field == .axisY ? 1 : field == .axisZ ? 2 : 0
        let input = plane ? simd_dot(start, frame(op).n) : start[axis]
        func output(_ x: Double, _ value: SpaceWarpOpValue) -> Double {
            plane ? foldedHeight(x, op: value) : coordinateFold(V(repeating: x), op: value)[axis]
        }
        let result = output(input, op)
        let extent = max(abs(input) * 1.1, plane ? 3 : op.kind == .offsetFold ? 2 : 1)
        let upper = extent + (plane ? 4 : op.kind == .offsetFold ? 1 : 0)
        func point(_ x: Double, _ y: Double) -> CGPoint {
            CGPoint(x: size.width / 2 + (size.width / 2 - 7) * x / extent,
                    y: 19 + (size.height - 38) * (upper - y) / (upper + extent))
        }
        let font = Font.system(size: 10, weight: .medium).monospacedDigit()
        ctx.draw(Text("Result ↑ \(fmt(result))").font(font).foregroundColor(GuidePen.tint),
                 at: CGPoint(x: 7, y: 9), anchor: .leading)
        ctx.draw(Text("Start → \(fmt(input))").font(font).foregroundColor(.secondary),
                 at: CGPoint(x: size.width - 7, y: size.height - 9), anchor: .trailing)
        var axes = Path()
        axes.move(to: point(-extent, 0))
        axes.addLine(to: point(extent, 0))
        axes.move(to: point(0, upper))
        axes.addLine(to: point(0, -extent))
        ctx.stroke(axes, with: .color(GuidePen.faint), lineWidth: 1)
        for before in [true, false] {
            let value = before ? initial : op
            let crease = plane ? Double(value.p1) : op.kind == .offsetFold ? -Double(value.axis[axis]) : 0
            var curve = Path()
            for x in [-extent, crease, extent] {
                let y = output(x, value)
                if curve.isEmpty { curve.move(to: point(x, y)) } else { curve.addLine(to: point(x, y)) }
            }
            ctx.stroke(curve, with: .color(before ? GuidePen.ink : GuidePen.tint),
                       style: StrokeStyle(lineWidth: before ? 1.4 : 2, lineJoin: .round, dash: before ? [4, 3] : []))
        }
        let sample = point(input, result)
        var guide = Path()
        guide.move(to: point(input, -extent))
        guide.addLine(to: sample)
        guide.addLine(to: point(-extent, result))
        ctx.stroke(guide, with: .color(GuidePen.ink), style: StrokeStyle(lineWidth: 0.9, dash: [1, 2]))
        ctx.fill(Path(ellipseIn: CGRect(x: sample.x - 3, y: sample.y - 3, width: 6, height: 6)), with: .color(GuidePen.tint))
    }

    static func bendSlice(_ x: Double, along: Double, strength: Double) -> SIMD2<Double> {
        let theta = 1.5 * max(strength, 0) * abs(x)
        return SIMD2(x + (x < 0 ? -along : along) * sin(theta), along * cos(theta))
    }

    private static func drawBendProfile(_ op: SpaceWarpOpValue, initial: SpaceWarpOpValue,
                                        ctx: GraphicsContext, size: CGSize) {
        let view = GuidePen(ctx: ctx, projection: GuideProjection(size: size, extent: 2.46, tilt: 0))
        view.grid(step: 0.6, flat: true)
        for before in [true, false] {
            let strength = Double(before ? initial.strength : op.strength)
            var row = Path()
            for i in -32...32 {
                let p = bendSlice(Double(i) * 1.2 / 32, along: 1.2, strength: strength)
                let screen = view.pt(V(p.x, p.y, 0))
                if row.isEmpty { row.move(to: screen) } else { row.addLine(to: screen) }
            }
            ctx.stroke(row, with: .color(before ? GuidePen.ink : GuidePen.tint),
                       style: StrokeStyle(lineWidth: before ? 1.3 : 2, dash: before ? [4, 3] : []))
        }
    }

    private static func drawBounds(_ op: SpaceWarpOpValue, initial: SpaceWarpOpValue,
                                   field: SpaceWarpField, ctx: GraphicsContext, size: CGSize) {
        let x = V(1, 0, 0), y = V(0, 1, 0)
        let axis = field == .axisY ? 1 : field == .axisZ ? 2 : 0
        let changingAxis = field == .axisX || field == .axisY || field == .axisZ
        let aspect = size.width / max(size.height, 1)
        let old: [CGFloat] = [4, 3]
        let upper = Double(op.kind.range(for: field).upperBound)
        let extent: Double
        switch op.kind {
        case .inversion, .vortex, .pinchBulge, .rotate4D, .mobius:
            extent = changingAxis ? 1.12 * (max(Double(initial.p1), 0.05) + upper)
                : 1.1 * max(upper, Double(initial.p1))
        case .shells:
            extent = max(upper * 1.1, Double(initial.p1) * 3.25)
        case .scaleRepeat, .spiralRepeat:
            extent = max(4.25, Double(initial.p1) * initialRadius(initial) * 1.15)
        default:
            var maximum = initial
            maximum[field] = max(initial[field], Float(upper))
            let edges = op.kind == .boxFold ? boxLimits(maximum) : tilingEdges(maximum) / 2
            extent = max(0.1, edges.max()) * 1.2
        }
        let view = GuidePen(ctx: ctx, projection: GuideProjection(size: size, extent: extent, tilt: 0))
        view.grid(step: extent / 4, flat: true)
        for before in [true, false] {
            let value = before ? initial : op
            let color = before ? GuidePen.ink : GuidePen.tint
            let dash = before ? old : []
            let weight = before ? 1.1 : 1.7
            // Use a continuous path so even a small circle shows its dashes.
            func ring(_ centre: V, _ radius: Double) {
                let p = view.pt(centre), r = radius * view.scale
                let bounds = CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r)
                ctx.stroke(Path(ellipseIn: bounds), with: .color(color), style: StrokeStyle(lineWidth: weight, dash: dash))
            }
            switch op.kind {
            case .inversion, .vortex, .pinchBulge, .rotate4D, .mobius:
                // Take a slice along the edited axis through the other two
                // centre components so the outline is always a great circle.
                let direction = axis == 1 ? y : x
                let centre = changingAxis ? direction * Double(value.axis[axis]) : V.zero
                let r = max(Double(value.p1), 0.05)
                ring(centre, r)
                view.dot(centre, color, radius: 2.5)
                if !before {
                    if changingAxis {
                        view.arrow(.zero, centre)
                        view.label(["X", "Y", "Z"][axis], at: axis == 1 ? V(0.15, 0.86, 0) * extent : V(aspect * 0.9, 0.13, 0) * extent)
                    } else {
                        view.line(.zero, x * r, GuidePen.tint, width: 1.5)
                    }
                }
            case .shells, .scaleRepeat, .spiralRepeat:
                for r in repeatRings(value, extent: extent, scale: view.scale) {
                    ring(.zero, r)
                }
            default:
                let edges = op.kind == .boxFold ? boxLimits(value) : tilingEdges(value) / 2
                // For a global edit include Z when X is disabled. With all
                // repeats off, only the old walls and reference grid remain.
                guard edges != .zero else { continue }
                let across = axis == 2 || (field != .axisX && edges.x == 0 && edges.z > 0) ? 2 : 0
                let other = across == 0 ? 2 : 0
                let vertical = axis != 1 && edges.y == 0 && edges[other] > 0 ? other : 1
                let w = edges[across] > 0 ? edges[across] : extent * (aspect + 1)
                let h = edges[vertical] > 0 ? edges[vertical] : extent * 2
                let box = [V(-w, -h, 0), V(w, -h, 0), V(w, h, 0), V(-w, h, 0)]
                if !before { view.area(box, GuidePen.wash) }
                view.path(box, color, width: weight, closed: true, dash: dash)
                if !before {
                    view.label(across == 0 ? "X" : "Z", at: V(extent * aspect * 0.9, extent * 0.12, 0))
                    view.label(["X", "Y", "Z"][vertical], at: V(-extent * 0.12, extent * 0.85, 0))
                }
            }
        }
    }

    // MARK: Point placement

    private static func dominantAxis(_ v: V) -> Int {
        v.x >= max(v.y, v.z) ? 0 : v.y >= v.z ? 1 : 2
    }

    private static let inversionGridDivisions = 6.0

    private static func inversionStart(_ point: V?, radius: Double) -> V {
        // Start at the first grid crossing so the arrow connects the same
        // intersection in the straight and inverted grids.
        let p = point ?? V(1, 1, 0) * (2.5 * radius / inversionGridDivisions)
        return simd_length(p) > radius * 2.25 ? simd_normalize(p) * (radius * 2.25) : p
    }

    /// A nil point means the authored example. The framing depends on the
    /// controls, never on the current location of the cursor or result.
    static func handle(_ op: SpaceWarpOpValue, time: Double, turn: Double, size: CGSize,
                       point: SIMD3<Double>?, coxeterCamera: CoxeterCamera? = nil) -> GuideHandle? {
        let yaw = time * 0.4 + turn
        var camera = GuideProjection(size: size, yaw: yaw)
        let example: V
        switch op.kind {
        case .mirror, .offsetFold, .mengerFold:
            let c = op.kind == .offsetFold ? axisVector(op) : .zero
            let plot = CGSize(width: size.width >= 170 ? size.width - 96 : size.width, height: size.height)
            camera = GuideProjection(size: plot, extent: max(1.8, simd_length(c) + 1.1), yaw: yaw)
            example = V(-0.4, -0.85, -0.2)
        case .planeFold:
            let d = Double(op.p1), f = frame(op)
            camera = GuideProjection(size: size, extent: max(1.7, abs(d) + 1.4), yaw: 0.22 + turn, tilt: 0.25)
            example = f.n * (d - 0.95) + f.u * 0.35 + f.v * 0.32
        case .boxFold, .tiling:
            let box = op.kind == .boxFold
            let edges = box ? boxLimits(op) : tilingEdges(op)
            let axis = dominantAxis(edges)
            let largest = edges[axis]
            guard largest > 0 else {
                return GuideHandle(projection: camera, point: point ?? V(0.5, 0.3, 0), radius: 0.85)
            }
            let hall = op.p2 > 0.5
            camera.extent = largest * (box ? (hall ? 3.5 : 2.25) : 1.8)
            camera.yaw = (axis == 2 ? 1.23 : 0.34) + turn
            camera.tilt = box ? 0.45 : 0.32
            var p = edges * (box ? 0.18 : 0.2)
            p[axis] = largest * (box ? (hall ? 2.6 : 1.8) : 1.2)
            example = p
        case .rotate:
            camera.extent = 1.5
            example = V(0.5, 0.5, -0.5)
        case .scale:
            let factor = abs(Double(op.strength))
            camera.extent = max(1.3, factor * 0.8)
            return GuideHandle(projection: camera, point: point ?? V(repeating: 0.4),
                               radius: camera.extent * 0.9 / max(1, factor))
        case .inversion:
            let r = max(Double(op.p1), 0.05)
            camera = GuideProjection(size: size, extent: r * 2.5, tilt: 0)
            example = inversionStart(point, radius: r)
        case .vortex, .pinchBulge:
            let r = max(Double(op.p1), 0.05)
            camera = GuideProjection(size: size, extent: r * 1.2, yaw: op.kind == .vortex ? turn : 0, tilt: 0)
            example = V(0.4, 0.2, 0) * r
        case .rotate4D, .mobius:
            let r = max(Double(op.p1), 0.05)
            camera = GuideProjection(size: size, extent: r * 2.2, yaw: turn, tilt: 0)
            example = V(0.6, -0.5, 0) * r
        case .ringWrap:
            let r = max(Double(op.strength), 0.05)
            let basis = kaleidoscopeFrame(op)
            camera = GuideProjection(size: size, extent: r * 1.45, yaw: turn - 0.28, tilt: 0.85)
            example = (basis.u * cos(2.3) + basis.v * sin(2.3)) * (r * 1.1)
        case .spiralRepeat:
            let factor = max(Double(op.p1), 1.1)
            let inner = initialRadius(op)
            let outer = inner * factor * pow(factor, fraction(Double(op.p2)))
            camera = GuideProjection(size: size, extent: outer * 1.1, yaw: turn, tilt: 0)
            example = V(0.8, 0.6, 0) * inner / sqrt(factor)
        case .juliaStep:
            // Every preimage of the unit circle lies inside R² − |c| = R.
            let bound = 0.5 + sqrt(0.25 + hypot(Double(op.p1), Double(op.p2)))
            let plot = CGSize(width: size.width >= 200 ? size.width - 104 : size.width, height: size.height)
            camera = GuideProjection(size: plot, extent: max(1.85, bound * 1.1), tilt: 0)
            example = juliaExample
        case .helicalRepeat:
            let rise = max(Double(op.p1), 0.05), orbit = max(Double(op.p2), 0)
            camera = GuideProjection(size: size, extent: max(1.2 * orbit, 2.6 * rise) + 0.4,
                                     yaw: turn - 0.28, tilt: 0.48)
            example = rotated(V(orbit + 0.18, rise, 0), about: V(0, 1, 0), angle: guideAngle(op))
        case .shells, .scaleRepeat:
            let shells = op.kind == .shells
            let step = max(Double(op.p1), shells ? 0.1 : 1.1)
            let plot = CGSize(width: size.width >= 170 ? size.width - 86 : size.width, height: size.height)
            // Scale Repeat shows the kept band and one ring of copies around it.
            let inner = initialRadius(op)
            let extent = shells ? step * 3.25 : inner * max(step * step * 0.8, step * 1.25)
            camera = GuideProjection(size: plot, extent: extent, tilt: 0)
            // Scale Repeat: start one ring out, so the point has a band to shrink into.
            example = V(0.8, 0.6, 0) * (shells ? 2.35 * step : inner * step * step.squareRoot())
        case .mandelboxStep:
            return mandelboxHandle(op, turn: turn, size: size, point: point)
        case .coxeter, .icosahedralCut:
            return coxeterHandle(op, time: time, turn: turn, size: size, point: point, camera: coxeterCamera)
        default:
            return nil
        }
        return GuideHandle(projection: camera, point: point ?? example, radius: camera.extent * 0.9)
    }

    // MARK: Drawing

    /// Fit all fifteen displaced sheets, including their corners, at every
    /// camera angle. The half diagonal of a 1.2 × 1.2 sheet is √0.72.
    static func rippleProfile(_ op: SpaceWarpOpValue) -> (heights: [Double], extent: Double) {
        let frequency = max(Double(op.p1), 0.01)
        let phase = Double(op.p2) * .pi / 180
        let amount = max(Double(op.strength), 0)
        let heights = (-7...7).map { i in
            let x = Double(i) * 0.2
            return x + amount * sin(x * frequency + phase)
        }
        let peak = heights.reduce(0) { max($0, abs($1)) }
        return (heights, max(1.9, sqrt(peak * peak + 0.72) * 1.05))
    }

    static func draw(_ op: SpaceWarpOpValue, time: Double, turn: Double, tiling: CGImage?, chamber: CGImage?,
                     in ctx: GraphicsContext, size: CGSize, handle: GuideHandle?,
                     field: SpaceWarpField? = nil, initial: SpaceWarpOpValue? = nil, warp: Double = 1,
                     highlight: CoxeterAngle? = nil) {
        let camera = handle?.projection ?? GuideProjection(size: size, yaw: time * 0.4 + turn)
        var pen = GuidePen(ctx: ctx, projection: camera, canvasSize: size, start: handle?.point)
        switch op.kind {
        case .planeFold, .boxFold, .tiling, .rotate, .scale, .translate:
            pen.grid(step: (op.kind == .translate ? 1.5 : camera.extent) * 0.2)
        default: break
        }
        let s = Double(op.strength)
        let t = min(max(s, 0), 1)
        let f = frame(op)

        switch op.kind {
        case .twist:
            pen.extent = 1.9
            let k = 1.5 * max(s, 0) * (op.p2 > 0.5 ? -1 : 1)
            pen.line(f.n * -1.8, f.n * 1.8, GuidePen.faint, dash: [3, 3])
            let levels = 28
            func corner(_ level: Int, _ index: Int) -> V {
                let h = -1.4 + 2.8 * Double(level) / Double(levels)
                let a = k * h + Double(index) * .pi / 2 + .pi / 4
                return f.n * h + (f.u * cos(a) + f.v * sin(a)) * 0.62
            }
            for level in stride(from: 0, through: levels, by: 4) {
                pen.path((0..<4).map { corner(level, $0) }, GuidePen.faint, closed: true)
            }
            for index in 0..<4 {
                pen.path((0...levels).map { corner($0, index) },
                         index % 2 == 0 ? GuidePen.tint : GuidePen.ink, width: 1.6)
            }

        case .bend:
            // At maximum bend the axial and transverse spans can line up.
            let reach = 1.2
            pen.extent = reach * 2.05
            func bent(_ across: V, _ x: Double, _ a: Double) -> V {
                let slice = bendSlice(x, along: a, strength: s)
                return across * slice.x + f.n * slice.y
            }
            for (sheet, across) in [f.v, f.u].enumerated() {
                let color = sheet == 0 ? GuidePen.faint : GuidePen.ink
                for i in -3...3 {
                    let c = Double(i) * 0.4
                    let highlighted = i == (field == .strength ? 3 : 0) && sheet == 1
                    pen.path((0...32).map { bent(across, -reach + 2 * reach * Double($0) / 32, c) },
                             highlighted ? GuidePen.tint : color, width: highlighted ? 1.4 : 1)
                    pen.path((0...32).map { bent(across, c, -reach + 2 * reach * Double($0) / 32) }, color)
                }
            }
            pen.line(f.n * -1.8, f.n * 1.8, GuidePen.faint, dash: [3, 3])

        case .ripple:
            let profile = rippleProfile(op)
            pen.extent = profile.extent
            let axis = f.n * (pen.extent * 0.95)
            pen.line(-axis, axis, GuidePen.faint, dash: [3, 3])
            for (index, moved) in profile.heights.enumerated() {
                let middle = index == profile.heights.count / 2
                let centre = f.n * moved
                pen.path([centre + (f.u + f.v) * 0.6, centre + (f.u - f.v) * 0.6,
                          centre - (f.u + f.v) * 0.6, centre - (f.u - f.v) * 0.6],
                         middle ? GuidePen.tint : GuidePen.ink, width: middle ? 1.5 : 0.9, closed: true)
            }

        case .rotate:
            let theta = guideAngle(op)
            func turned(_ p: V) -> V {
                p * cos(theta) + simd_cross(f.n, p) * sin(theta) + f.n * (simd_dot(f.n, p) * (1 - cos(theta)))
            }
            pen.line(f.n * -1.4, f.n * 1.4, GuidePen.faint, dash: [3, 3])
            pen.box(V(repeating: -0.5), V(repeating: 0.5), GuidePen.ink, dash: [3, 3])
            for i in 0..<8 {
                let a = V(i & 1 == 0 ? -0.5 : 0.5, i & 2 == 0 ? -0.5 : 0.5, i & 4 == 0 ? -0.5 : 0.5)
                for bit in [1, 2, 4] where i & bit == 0 {
                    let j = i | bit
                    let b = V(j & 1 == 0 ? -0.5 : 0.5, j & 2 == 0 ? -0.5 : 0.5, j & 4 == 0 ? -0.5 : 0.5)
                    pen.line(turned(a), turned(b), GuidePen.tint, width: 1.5)
                }
            }
            if let p = pen.start { pen.mappedPoint(p, turned(p)) }

        case .translate:
            let shift = components(op)
            pen.extent = max(1.5, simd_length(shift) + 1)
            pen.axes()
            pen.box(V(repeating: -0.4), V(repeating: 0.4), GuidePen.ink, dash: [3, 3])
            pen.box(shift - V(repeating: 0.4), shift + V(repeating: 0.4), GuidePen.tint, width: 1.5)
            pen.arrow(.zero, shift)

        case .scale:
            let half = 0.4 * abs(s)
            pen.axes()
            pen.box(V(repeating: -half), V(repeating: half), GuidePen.tint, width: 1.5)
            pen.box(V(repeating: -0.4), V(repeating: 0.4), GuidePen.ink, dash: [3, 3])
            if let p = pen.start { pen.mappedPoint(p, p * s) }

        case .mirror, .offsetFold, .mengerFold:
            drawCoordinateFold(op, pen: pen)

        case .planeFold:
            let d = Double(op.p1)
            pen.axes(1.3)
            let centre = f.n * d
            let corners = [centre + (f.u + f.v) * 1.1, centre + (f.u - f.v) * 1.1,
                           centre - (f.u + f.v) * 1.1, centre - (f.u - f.v) * 1.1]
            pen.area(corners, GuidePen.wash)
            pen.path(corners, GuidePen.tint, width: 1.5, closed: true)
            guard let p = pen.start else { return }
            let height = simd_dot(p, f.n)
            pen.mappedPoint(p, p + f.n * (foldedHeight(height, op: op) - height))

        case .kaleidoscope:
            pen.extent = 1.5
            let basis = kaleidoscopeFrame(op)
            let segments = max(Double(op.p1).rounded(), 2)
            let half = Double.pi / segments
            let rotation = Double(op.p2 * (.pi / 180))
            func spoke(_ a: Double) -> V { basis.u * cos(a) + basis.v * sin(a) }
            pen.line(basis.n * -1.2, basis.n * 1.2, GuidePen.faint, dash: [3, 3])
            // The angular fold preserves height. Draw its highlighted slice
            // at the probe's height so the endpoint sits on the wedge.
            let slice = basis.n * (0.3 * sin(time * 0.9))
            let wedge: [V] = (0...16).map { slice + spoke(rotation - half + 2 * half * Double($0) / 16) * 1.1 }
            pen.area([slice] + wedge, GuidePen.fill.opacity(t))
            pen.ring(slice, basis.u, basis.v, 1.1, GuidePen.faint)
            // Sample real boundaries, always including both edges of the destination
            // wedge. Typing a large count must not generate millions of paths.
            let count = Int(min(segments, Double(maxKaleidoscopeSpokes)))
            let top = basis.n * 0.5
            for i in 0..<count {
                let index = (Double(i) * (segments - 1) / Double(count - 1)).rounded()
                let out = spoke(rotation + half * (2 * index + 1)) * 1.1
                pen.path([-top, out - top, out + top, top], GuidePen.ink, width: 0.9)
                pen.line(slice, slice + out, GuidePen.ink)
            }
            pen.line(slice, slice + spoke(rotation) * 1.1, GuidePen.tint, dash: [3, 3])
            let orbit = time * 0.8
            let p = spoke(orbit) * (0.55 + 0.3 * sin(time * 0.6)) + slice
            pen.probe(p, kaleidoscope(p, op: op))

        case .boxFold:
            let limit = boxLimits(op)
            let largest = max(limit.x, limit.y, limit.z)
            let hall = op.p2 > 0.5
            let axis = dominantAxis(limit)
            guard let p = pen.start else { return }
            if hall {
                for side in [-2.0, 2.0] {
                    var centre = V.zero
                    centre[axis] = largest * side
                    pen.box(centre - limit, centre + limit, GuidePen.ink.opacity(0.6))
                }
            }
            pen.box(-limit, limit, GuidePen.ink, width: 1.2)
            for i in 0..<3 where abs(p[i]) > limit[i] {
                let wall = [(-1.0, -1.0), (-1, 1), (1, 1), (1, -1)].map { a, b in
                    var v = limit
                    if p[i] < 0 { v[i] *= -1 }
                    v[(i + 1) % 3] *= a
                    v[(i + 2) % 3] *= b
                    return v
                }
                pen.area(wall, GuidePen.wash)
                pen.path(wall, GuidePen.tint, width: 1.5, closed: true)
            }
            func fold(_ c: Double, _ l: Double) -> Double {
                if hall {
                    let period = 4 * l, u = c + l
                    let m = u - period * (u / period).rounded(.down)
                    return l - abs(m - 2 * l)
                }
                return min(max(c, -l), l) * 2 - c
            }
            pen.mappedPoint(p, mix(p, V(fold(p.x, limit.x), fold(p.y, limit.y), fold(p.z, limit.z)), t))

        case .tiling:
            let edges = tilingEdges(op)
            let largest = max(edges.x, edges.y, edges.z)
            guard let p = pen.start else { return }
            guard largest > 0 else {
                pen.axes()
                pen.mappedPoint(p, p)
                return
            }
            // One row keeps the two corresponding positions legible. Show
            // the remaining dimensions in the cross section of each cell.
            let axis = dominantAxis(edges)
            var half = edges / 2
            for i in 0..<3 where edges[i] == 0 { half[i] = largest * 0.65 }
            var shift = V.zero
            shift[axis] = largest
            for centre in [-shift, shift] {
                pen.box(centre - half, centre + half, GuidePen.ink.opacity(0.65))
            }
            pen.box(-half, half, GuidePen.tint, width: 1.6)
            func wrap(_ c: Double, _ edge: Double) -> Double {
                guard edge > 0 else { return c }
                let cell = (c / edge).rounded()
                let q = c - edge * cell
                return op.p2 > 0.5 && abs(cell).truncatingRemainder(dividingBy: 2) > 0.5 ? -q : q
            }
            pen.mappedPoint(p, mix(p, V(wrap(p.x, edges.x), wrap(p.y, edges.y), wrap(p.z, edges.z)), t))

        case .sphereFold, .circle:
            let r = sphereFoldRadii(op)
            let isTube = op.kind == .circle
            let rings = (1...10).map { index in
                let radius = Double(index) * 0.16 * r.max
                let factor = radius < r.max ? r.max * r.max / max(radius * radius, r.min * r.min) : 1
                return (radius: radius, moved: radius * (1 + (factor - 1) * t))
            }
            pen.extent = rings.reduce(r.max * 2) { max($0, $1.moved * 1.05) }
            if isTube {
                pen.line(f.n * (-r.max * 1.6), f.n * (r.max * 1.6), GuidePen.faint, dash: [3, 3])
                for h in [-1.2, 0, 1.2] {
                    pen.ring(f.n * (h * r.max), f.u, f.v, r.max, GuidePen.tint, width: h == 0 ? 1.5 : 1)
                    pen.ring(f.n * (h * r.max), f.u, f.v, r.min, GuidePen.ink, width: 0.9)
                }
                for i in 0..<4 {
                    let a = Double(i) * .pi / 2
                    let side = (f.u * cos(a) + f.v * sin(a)) * r.max
                    pen.line(side - f.n * (1.2 * r.max), side + f.n * (1.2 * r.max), GuidePen.tint.opacity(0.6))
                }
            } else {
                pen.sphere(.zero, r.max, GuidePen.tint, width: 1.4)
                pen.sphere(.zero, r.min, GuidePen.ink, width: 0.9)
            }
            // A disc of points across the axis (the equator for Sphere Fold).
            let (a, b) = isTube ? (f.u, f.v) : (V(1, 0, 0), V(0, 0, 1))
            for (index, ring) in rings.enumerated() {
                let (radius, moved) = ring
                let count = max(8, (index + 1) * 5)
                let color = radius < r.min ? GuidePen.ink : (radius < r.max ? GuidePen.tint : GuidePen.faint)
                for i in 0..<count {
                    let angle = Double(i) / Double(count) * 2 * .pi
                    pen.dot((a * cos(angle) + b * sin(angle)) * moved, color, radius: radius < r.max ? 1.8 : 1.3)
                }
            }

        case .inversion:
            drawInversion(op, initial: initial, field: field, pen: pen)

        case .vortex, .pinchBulge:
            drawLocalWarp(op, initial: initial, field: field, warp: warp, pen: pen)
        case .rotate4D:
            guard let p = pen.start else { return }
            let r = max(0.05, Double(op.p1))
            var animated = op
            animated.strength *= Float(warp)
            pen.warpedGrid(step: r / 4) { rotate4D($0, op: animated) }
            pen.line(f.n * -pen.extent, f.n * pen.extent, GuidePen.ink, dash: [3, 3])
            pen.ring(.zero, f.u, f.v, r, GuidePen.ink, width: 1.6)
            pen.mappedPoint(p, rotate4D(p, op: op), halo: true)
        case .mobius:
            guard let p = pen.start else { return }
            let r = max(0.05, Double(op.p1))
            var animated = op
            animated.strength *= Float(warp)
            animated.p2 *= Float(warp)
            pen.warpedGrid(step: r / 4) { mobius($0, op: animated) }
            pen.line(f.n * -pen.extent, f.n * pen.extent, GuidePen.ink, dash: [3, 3])
            pen.ring(.zero, f.u, f.v, r, GuidePen.ink, width: 1.6)
            pen.mappedPoint(p, mobius(p, op: op), halo: true)
        case .ringWrap:
            drawRingWrap(op, pen: pen)
        case .spiralRepeat:
            drawSpiral(op, warp: warp, zooming: field == .param2, pen: pen)
        case .juliaStep:
            drawJulia(op, pen: pen)
        case .helicalRepeat:
            drawHelix(op, warp: warp, pen: pen)

        case .shells:
            drawRepeats(op, pen: pen)
        case .scaleRepeat:
            drawScaleRepeat(op, pen: pen)

        case .compressionShells:
            drawCompressionShells(op, pen: pen)

        case .mandelboxStep:
            drawMandelboxStep(op, field: field, warp: warp, pen: pen)

        case .mandelbulbStep:
            // A ring of starts in the XY plane and where one step sends each.
            pen.extent = 1.7
            for index in 0..<12 {
                let angle = Double(index) / 12 * 2 * .pi
                let start = V(cos(angle), sin(angle), 0) * 0.85
                pen.mappedPoint(start, mandelbulbStep(start, origin: start, op: op))
            }

        case .coxeter, .icosahedralCut:
            drawCoxeter(op, time: time, tiling: tiling, chamber: chamber, warp: warp, highlight: highlight, pen: &pen)
        }
    }

    // MARK: Local distortions and repeated patterns

    private static func rotated(_ p: V, about axis: V, angle: Double) -> V {
        let c = cos(angle)
        return p * c + simd_cross(axis, p) * sin(angle) + axis * (simd_dot(axis, p) * (1 - c))
    }

    static func vortex(_ p: SIMD3<Double>, op: SpaceWarpOpValue) -> SIMD3<Double> {
        let t = simd_length(p) / max(0.05, Double(op.p1))
        guard t < 1 else { return p }
        let angle = guideAngle(op) * (1 - t * t * (3 - 2 * t))
        return rotated(p, about: V(spaceWarpUnitAxis(op.axis, for: .vortex)), angle: angle)
    }

    static func pinchBulge(_ p: SIMD3<Double>, op: SpaceWarpOpValue) -> SIMD3<Double> {
        let q = p - axisVector(op)
        let t = max(0, 1 - simd_length(q) / max(0.05, Double(op.p1)))
        return p - q * (Double(op.strength) * t * t)
    }

    static func spiralRepeat(_ p: SIMD3<Double>, op: SpaceWarpOpValue) -> SIMD3<Double> {
        let r = simd_length(p)
        guard r >= 1e-10 else { return p }
        let phase = fraction(Double(op.p2))
        let logScale = log(max(1.1, Double(op.p1)))
        let k = floor(log(r / initialRadius(op)) / logScale - phase) + phase
        let axis = V(spaceWarpUnitAxis(op.axis, for: .spiralRepeat))
        return rotated(p, about: axis, angle: k * guideAngle(op)) * exp(-k * logScale)
    }

    static func helicalRepeat(_ p: SIMD3<Double>, op: SpaceWarpOpValue) -> SIMD3<Double> {
        let rise = max(0.05, Double(op.p1))
        let layer = floor(p.y / rise + 0.5)
        let turned = rotated(p, about: V(0, 1, 0), angle: -layer * guideAngle(op))
        return turned - V(max(0, Double(op.p2)), layer * rise, 0)
    }

    /// CPU twin of `warpRingWrap`.
    static func ringWrap(_ p: SIMD3<Double>, op: SpaceWarpOpValue) -> SIMD3<Double> {
        let r = Double(op.strength)
        guard r > 0 else { return p }
        let basis = kaleidoscopeFrame(op)
        let x = simd_dot(p, basis.u), z = simd_dot(p, basis.v)
        let cell = 2 * .pi / max(Double(op.p1).rounded(), 1)
        var angle = atan2(z, x)
        angle -= cell * floor(angle / cell + 0.5)
        return basis.u * (hypot(x, z) - r) + basis.n * simd_dot(p, basis.n) + basis.v * (r * angle)
    }

    /// CPU twin of `warpRotate4D`.
    static func rotate4D(_ p: SIMD3<Double>, op: SpaceWarpOpValue) -> SIMD3<Double> {
        let r = max(0.05, Double(op.p1)), half = guideAngle(op) / 2
        let c = cos(half), s = sin(half)
        let axis = V(spaceWarpUnitAxis(op.axis, for: .rotate4D))
        let y = p / r
        let pole = axis * c - y * s
        let along = 2 * simd_dot(y, axis) * s * s + (simd_dot(y, y) - 1) * s * c
        let pole2 = simd_dot(pole, pole)
        return pole2 < 1e-8 ? axis * (1e4 * r) : (y - axis * along) * (r / pole2)
    }

    /// CPU twin of `warpMobius`.
    static func mobius(_ p: SIMD3<Double>, op: SpaceWarpOpValue) -> SIMD3<Double> {
        if let general = op.general { return general.apply(p) }
        let r = max(0.05, Double(op.p1)), k = min(max(Double(op.strength), -0.95), 0.95)
        let half = min(max(Double(op.p2), -180), 180) * .pi / 360
        // Renormalised in Double: the Float unit axis is off by rounding, which
        // would keep the sphere from mapping exactly onto itself.
        let n = simd_normalize(V(spaceWarpUnitAxis(op.axis, for: .mobius)))
        var y = p / r
        let side = simd_cross(n, y)
        // Typed steps: Xcode 26 cannot type-check these sums in one expression.
        let sideTurn: Double = 2 * sin(half) * cos(half)
        let backTurn: Double = 2 * sin(half) * sin(half)
        let back: V = simd_cross(n, side) * backTurn
        y += side * sideTurn + back
        let along = simd_dot(n, y), y2 = simd_dot(y, y)
        let pole2 = 1 + 2 * k * along + k * k * y2
        if pole2 < 1e-8 { return n * ((k < 0 ? 1e4 : -1e4) * r) }
        let alongAxis: Double = k * (1 + 2 * k * along + y2)
        let kept: Double = 1 - k * k
        let moved: V = n * alongAxis + y * kept
        return moved * (r / pole2)
    }

    /// One straight tile, dashed, and its bent copies around the ring.
    private static func drawRingWrap(_ op: SpaceWarpOpValue, pen: GuidePen) {
        guard let p = pen.start else { return }
        let r = max(0.05, Double(op.strength))
        let copies = max(Int(op.p1.rounded()), 1)
        let cell = 2 * .pi / Double(copies)
        let basis = kaleidoscopeFrame(op)
        func spoke(_ a: Double) -> V { basis.u * cos(a) + basis.v * sin(a) }
        pen.line(basis.n * -r, basis.n * r, GuidePen.faint, dash: [3, 3])
        pen.ring(.zero, basis.u, basis.v, r, GuidePen.faint)
        let width = 0.16 * r, reach = 0.4 * cell
        let straight = min(reach, 0.42) * r
        pen.path([basis.u * -width - basis.v * straight, basis.u * width - basis.v * straight,
                  basis.u * width + basis.v * straight, basis.u * -width + basis.v * straight],
                 GuidePen.ink, closed: true, dash: [3, 3])
        let steps = max(4, 48 / copies)
        for i in 0..<copies {
            let middle = Double(i) * cell
            let angles = (0...steps).map { middle + reach * (2 * Double($0) / Double(steps) - 1) }
            let tile = angles.map { spoke($0) * (r + width) } + angles.reversed().map { spoke($0) * (r - width) }
            pen.area(tile, GuidePen.fill)
            pen.path(tile, GuidePen.tint, width: 1.5, closed: true)
        }
        pen.mappedPoint(p, ringWrap(p, op: op), halo: true)
    }

    /// CPU twin of `warpMandelbulbStep`: one step from `p`, adding `origin`
    /// (or the Julia constant). A point past the bailout stays where it is.
    static func mandelbulbStep(_ p: SIMD3<Double>, origin: SIMD3<Double>, op: SpaceWarpOpValue) -> SIMD3<Double> {
        let bailout = max(Double(op.p1), 1.5)
        let radius = simd_length(p)
        guard radius <= bailout else { return p }
        let power = Double(op.strength)
        let theta = asin(min(max(p.z / max(radius, 1e-12), -1), 1)) * power
        let phi = atan2(p.y, p.x) * power
        let scaled = pow(radius, power)
        let c = op.p2 > 0.5 ? SIMD3<Double>(Double(op.axis.x), Double(op.axis.y), Double(op.axis.z)) : origin
        return SIMD3<Double>(cos(theta) * cos(phi), cos(theta) * sin(phi), sin(theta)) * scaled + c
    }

    /// The shader's clamp on Iterations.
    static let juliaMaxSteps = 16

    private static func juliaCount(_ op: SpaceWarpOpValue) -> Int {
        Int(min(Float(juliaMaxSteps), max(0, op.strength.rounded())))
    }

    static func juliaStep(_ p: SIMD3<Double>, op: SpaceWarpOpValue) -> SIMD3<Double> {
        var z = p
        for _ in 0..<juliaCount(op) {
            if z.x * z.x + z.y * z.y > 16 { break }
            z = V(z.x * z.x - z.y * z.y + Double(op.p1), 2 * z.x * z.y + Double(op.p2), z.z)
        }
        return z
    }

    static let juliaExample = SIMD3<Double>(0.55, 0.2, 0)

    /// The start followed by the point after each completed step, ending at
    /// `juliaStep`. A point past radius 4 takes no further steps.
    static func juliaOrbit(_ p: SIMD3<Double>, op: SpaceWarpOpValue) -> (points: [SIMD3<Double>], escaped: Bool) {
        var points = [p]
        var z = p
        for _ in 0..<juliaCount(op) {
            if z.x * z.x + z.y * z.y > 16 { return (points, true) }
            z = V(z.x * z.x - z.y * z.y + Double(op.p1), 2 * z.x * z.y + Double(op.p2), z.z)
            points.append(z)
        }
        return (points, false)
    }

    private static func drawLocalWarp(_ op: SpaceWarpOpValue, initial: SpaceWarpOpValue?,
                                      field: SpaceWarpField?, warp: Double, pen: GuidePen) {
        guard let p = pen.start else { return }
        let swirl = op.kind == .vortex
        let radius = max(0.05, Double(op.p1))
        // Use the same centre-relative section and Z control as inversion.
        let slice = InversionSlice(op, initial: initial, field: field)
        let centre = swirl ? V.zero : slice.centre
        func map(_ start: V, _ value: SpaceWarpOpValue) -> V {
            swirl ? vortex(start, op: value) : slice.local(pinchBulge(slice.world(start), op: value))
        }
        // Vary the turn itself so a 180° swirl never flattens into a line.
        var animated = op
        animated.strength *= Float(warp)
        // Both distortions use the same spacing. Hold the original grid
        // through a radius edit until the lines would become subpixel.
        let spacing = max(0.05, Double(initial?.p1 ?? op.p1)) / 5
        pen.warpedGrid(step: max(spacing, pen.extent / 12), samples: 12) { map($0, animated) }
        pen.ring(centre, V(1, 0, 0), V(0, 1, 0), radius, GuidePen.ink, width: 1.4)
        if swirl {
            let axis = V(spaceWarpUnitAxis(op.axis, for: .vortex))
            pen.line(-axis * radius, axis * radius, GuidePen.ink, dash: [3, 3])
        }
        pen.dot(centre, GuidePen.ink, radius: 2)
        pen.mappedPoint(p, map(p, op), halo: true)
    }

    /// Solve the sample warp in reverse for the visible edge of a circle.
    /// The radial map is monotone throughout the signed slider range.
    private static func drawPinchImage(_ op: SpaceWarpOpValue, initial: SpaceWarpOpValue,
                                       ctx: GraphicsContext, size: CGSize) {
        let view = GuidePen(ctx: ctx, projection: GuideProjection(size: size, extent: 0.6, tilt: 0))
        view.grid(step: 0.12, flat: true)
        for before in [true, false] {
            let amount = Double(before ? initial.strength : op.strength)
            var lo = 0.0, hi = 1.0
            for _ in 0..<16 {
                let r = (lo + hi) / 2
                if r * (1 - amount * (1 - r) * (1 - r)) < 0.3 { lo = r } else { hi = r }
            }
            let r = hi * view.scale
            let circle = Path(ellipseIn: CGRect(x: size.width / 2 - r, y: size.height / 2 - r,
                                                width: 2 * r, height: 2 * r))
            if !before { ctx.fill(circle, with: .color(GuidePen.wash)) }
            ctx.stroke(circle, with: .color(before ? GuidePen.ink : GuidePen.tint),
                       style: StrokeStyle(lineWidth: 1.6, dash: before ? [3, 3] : []))
        }
    }

    /// Show the actual inverse copies of a rounded square within the base
    /// band. Each copy maps back to the same outline with no seam chords.
    private static func drawSpiral(_ op: SpaceWarpOpValue, warp: Double, zooming: Bool, pen: GuidePen) {
        guard let p = pen.start else { return }
        let factor = max(1.1, Double(op.p1)), phase = fraction(Double(op.p2))
        let n = V(spaceWarpUnitAxis(op.axis, for: .spiralRepeat))
        // Keep even the corners inside one band. Narrow bands need a
        // rounder outline, while wide ones can hold a full superellipse.
        let start = initialRadius(op)
        let innerRadius = start * max(1 + 0.06 * (factor - 1), 0.74 * factor)
        let squareness = min(1.0, (factor - 1) * 3.2)
        let outline: [V] = (0..<64).map { index in
            let theta = Double(index) * .pi / 32
            let x = cos(theta), y = sin(theta)
            let square = pow(pow(x, 6) + pow(y, 6), -1.0 / 6)
            let r = innerRadius * (1 + squareness * (square - 1))
            return V(x, y, 0) * r
        }
        pen.grid(step: pen.extent / 5, flat: true)
        pen.path(outline, GuidePen.ink, width: 1.4, closed: true, dash: [3, 3])
        // Keep the preceding copy as it expands out of the fixed zoom
        // frame. At the cycle boundary it replaces the first copy.
        let first = zooming ? -1 : 0
        for i in first...32 {
            let k = Double(i) - phase
            let scale = pow(factor, -k)
            if start * scale * factor * pen.scale < 3 { break }
            let a = k * guideAngle(op) * warp
            let copy = outline.map { rotated($0, about: n, angle: a) * scale }
            let color = i < 0 ? GuidePen.tint.opacity(1 - phase) : GuidePen.tint
            pen.path(copy, color, width: i < 3 ? 1.5 : 1, closed: true)
        }
        pen.mappedPoint(p, spiralRepeat(p, op: op), halo: true)
    }

    private static func drawHelix(_ op: SpaceWarpOpValue, warp: Double, pen: GuidePen) {
        guard let p = pen.start else { return }
        let rise = max(0.05, Double(op.p1)), orbit = max(0, Double(op.p2))
        let axis = V(0, 1, 0)
        let angle = guideAngle(op) * warp
        func layer(_ i: Double, _ local: V = .zero) -> V {
            rotated(local + V(orbit, i * rise, 0), about: axis, angle: i * angle)
        }
        pen.line(-axis * pen.extent, axis * pen.extent, GuidePen.ink, dash: [3, 3])
        let count = min(10, max(2, Int(pen.extent / rise)))
        let trail = (-count*20...count*20).map { layer(Double($0) / 20) }
        pen.path(trail, GuidePen.ink)
        // The short edge points around the orbit, showing each layer's turn
        // even when the orbit radius is zero.
        let tile = [V(-0.42, 0, -0.23), V(0.42, 0, -0.23), V(0.42, 0, 0.23), V(-0.42, 0, 0.23)]
        pen.path(tile, GuidePen.ink, closed: true, dash: [3, 3])
        for i in -count...count {
            let copy = tile.map { layer(Double(i), $0) }
            pen.area(copy, GuidePen.fill)
            pen.path(copy, GuidePen.tint, width: 1.5, closed: true)
        }
        pen.mappedPoint(p, helicalRepeat(p, op: op), halo: true)
    }

    private static func drawHelixSpacing(_ op: SpaceWarpOpValue, initial: SpaceWarpOpValue,
                                         field: SpaceWarpField, ctx: GraphicsContext, size: CGSize) {
        let side = field == .param1
        let extent = 1.25 * max(0.5, Double(initial[field]), Double(op[field]))
        let pen = GuidePen(ctx: ctx, projection: GuideProjection(size: size, extent: extent, tilt: 0))
        pen.grid(step: extent / 4, flat: true)
        for before in [true, false] {
            let span = Double(before ? initial[field] : op[field])
            let color = before ? GuidePen.ink : GuidePen.tint
            let dash: [CGFloat] = before ? [3, 3] : []
            if side {
                let edge = V(extent * 0.7, 0, 0)
                for i in -1...1 {
                    let y = V(0, span * Double(i), 0)
                    pen.line(y - edge, y + edge, color, width: 1.5, dash: dash)
                }
                if !before { pen.arrow(.zero, V(0, span, 0)) }
            } else {
                pen.ring(.zero, V(1, 0, 0), V(0, 1, 0), span, color, width: 1.5, dash: dash)
                if !before { pen.arrow(.zero, V(span, 0, 0)) }
            }
        }
    }

    /// One step in two moves: square the start, which doubles its angle, then
    /// add the offset. The dashed line keeps the offset from before the edit.
    private static func drawJuliaSquare(_ op: SpaceWarpOpValue, initial: SpaceWarpOpValue, start: V,
                                        ctx: GraphicsContext, size: CGSize) {
        let p = V(start.x, start.y, 0)
        let radius = simd_length(p), angle = atan2(p.y, p.x)
        let squared = V(p.x * p.x - p.y * p.y, 2 * p.x * p.y, 0)
        let was = squared + V(Double(initial.p1), Double(initial.p2), 0)
        let now = squared + V(Double(op.p1), Double(op.p2), 0)
        // Frame the step as it was before the edit. A result dragged beyond
        // the plot ends in an arrow at the edge.
        let extent = 1.2 * max(1, radius, simd_length(squared), simd_length(was))
        let pen = GuidePen(ctx: ctx, projection: GuideProjection(size: size, extent: extent, tilt: 0))
        pen.grid(step: extent / 4, flat: true)
        pen.ring(.zero, V(1, 0, 0), V(0, 1, 0), 1, GuidePen.faint, dash: [3, 3])
        pen.line(.zero, p, GuidePen.faint, width: 0.8)
        pen.line(.zero, squared, GuidePen.faint, width: 0.8)
        // Squaring doubles both the angle and the exponent of the radius.
        let arc: [V] = (0...20).map { index in
            let t = 1 + Double(index) / 24
            return V(cos(angle * t), sin(angle * t), 0) * pow(radius, t)
        }
        pen.path(arc, .teal, width: 1.3)
        pen.arrow(arc[20], squared, .teal)
        pen.line(squared, was, GuidePen.ink, width: 1.4, dash: [3, 3])
        pen.mappedPoint(squared, now, marksStart: false)
        pen.dot(squared, .teal, radius: 3)
        let a = pen.pt(p)
        ctx.stroke(Path(ellipseIn: CGRect(x: a.x - 5, y: a.y - 5, width: 10, height: 10)),
                   with: .color(.primary.opacity(0.8)), lineWidth: 1.5)
    }

    /// The distance from the centre after each step. More iterations only
    /// extend the same path, so a dashed line marks the count before the edit.
    private static func drawJuliaRadius(_ op: SpaceWarpOpValue, initial: SpaceWarpOpValue, start: V,
                                        ctx: GraphicsContext, size: CGSize) {
        let orbit = juliaOrbit(start, op: op).points
        let left = 20.0, right = Double(size.width) - 9
        let top = 12.0, bottom = Double(size.height) - 18
        let ceiling = 4.6
        func column(_ step: Int) -> Double { left + (right - left) * Double(step) / Double(juliaMaxSteps) }
        func height(_ radius: Double) -> Double { bottom - (bottom - top) * min(radius, ceiling) / ceiling }
        func rule(_ from: CGPoint, _ to: CGPoint, _ color: Color, width: CGFloat = 1, dash: [CGFloat] = []) {
            var path = Path()
            path.move(to: from)
            path.addLine(to: to)
            ctx.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: width, dash: dash))
        }
        let font = Font.system(size: 9, weight: .medium).monospacedDigit()
        rule(CGPoint(x: left, y: bottom), CGPoint(x: right, y: bottom), GuidePen.faint)
        for step in 0...juliaMaxSteps {
            rule(CGPoint(x: column(step), y: bottom), CGPoint(x: column(step), y: bottom + (step % 4 == 0 ? 4 : 2)),
                 GuidePen.ink)
        }
        for step in [0, juliaMaxSteps] {
            ctx.draw(Text(String(step)).font(font).foregroundColor(.secondary),
                     at: CGPoint(x: column(step), y: Double(size.height) - 7))
        }
        // The dashed circle has radius 1. A point past 4 takes no more steps.
        func level(_ radius: Double, dash: [CGFloat]) {
            let y = height(radius)
            rule(CGPoint(x: left, y: y), CGPoint(x: right, y: y), GuidePen.ink, dash: dash)
            ctx.draw(Text(String(Int(radius))).font(font).foregroundColor(.secondary),
                     at: CGPoint(x: left - 4, y: y), anchor: .trailing)
        }
        level(1, dash: [3, 3])
        level(4, dash: [])
        let before = column(juliaCount(initial))
        rule(CGPoint(x: before, y: top), CGPoint(x: before, y: bottom), GuidePen.ink, width: 1.2, dash: [4, 3])
        let marks = orbit.enumerated().map { step, point in
            CGPoint(x: column(step), y: height(hypot(point.x, point.y)))
        }
        var graph = Path()
        graph.addLines(marks)
        ctx.stroke(graph, with: .color(GuidePen.tint), style: StrokeStyle(lineWidth: 1.8, lineJoin: .round))
        for (step, mark) in marks.enumerated() {
            let r: CGFloat = step == marks.count - 1 ? 3.5 : 2
            ctx.fill(Path(ellipseIn: CGRect(x: mark.x - r, y: mark.y - r, width: 2 * r, height: 2 * r)),
                     with: .color(GuidePen.tint))
        }
        if let first = marks.first {
            ctx.stroke(Path(ellipseIn: CGRect(x: first.x - 5, y: first.y - 5, width: 10, height: 10)),
                       with: .color(.primary.opacity(0.8)), lineWidth: 1.5)
        }
    }

    /// Pull an XY unit circle back through both square-root branches. Choose
    /// the root nearest the previous endpoint to avoid a false line across
    /// the branch cut, including when a loop splits into disconnected lobes.
    private static func drawJulia(_ op: SpaceWarpOpValue, pen canvas: GuidePen) {
        guard let p = canvas.start, canvas.scale > 0 else { return }
        var clipped = canvas.ctx
        clipped.clip(to: Path(CGRect(origin: .zero, size: canvas.projection.size)))
        let pen = GuidePen(ctx: clipped, projection: canvas.projection)
        // Shade every start that ends inside the dashed circle. Scanning rows
        // of small cells also fills lobes that have split from the main shape.
        let width = Double(pen.projection.size.width), height = Double(pen.projection.size.height)
        let cell = 2.0
        let columns = Int((width / cell).rounded(.up)), rows = Int((height / cell).rounded(.up))
        var region = Path()
        for row in 0..<rows {
            let y = (height / 2 - (Double(row) + 0.5) * cell) / pen.scale
            var run: Int?
            for column in 0...columns {
                var inside = false
                if column < columns {
                    let x = ((Double(column) + 0.5) * cell - width / 2) / pen.scale
                    let end = juliaStep(V(x, y, 0), op: op)
                    inside = end.x * end.x + end.y * end.y < 1
                }
                if inside {
                    if run == nil { run = column }
                } else if let first = run {
                    region.addRect(CGRect(x: Double(first) * cell, y: Double(row) * cell,
                                          width: Double(column - first) * cell, height: cell))
                    run = nil
                }
            }
        }
        let count = juliaCount(op)
        // Each step doubles the segments of the outline below. Past eight
        // steps its lobes are finer than a cell, so a darker region replaces it.
        let outlined = count <= 8
        pen.ctx.fill(region, with: .color(outlined ? GuidePen.wash : GuidePen.fill))
        pen.grid(step: 0.4, flat: true)
        // The plane of the two offset sliders: Real runs across, Imaginary up.
        pen.label(String(localized: "Real"), at: V((width / 2 - 16) / pen.scale, -9 / pen.scale, 0))
        pen.label(String(localized: "Imaginary"), at: V(28 / pen.scale, (height / 2 - 8) / pen.scale, 0))
        pen.ring(.zero, V(1, 0, 0), V(0, 1, 0), 1, GuidePen.ink, dash: [3, 3])
        var contour = Path()
        func root(_ z: V) -> V {
            let x = z.x - Double(op.p1), y = z.y - Double(op.p2)
            let r = hypot(x, y)
            return V(sqrt(max(0, (r + x) / 2)), (y < 0 ? -1 : 1) * sqrt(max(0, (r - x) / 2)), 0)
        }
        func edge(_ a: V, _ b: V, _ remaining: Int) {
            guard remaining > 0 else {
                contour.move(to: pen.pt(a))
                contour.addLine(to: pen.pt(b))
                return
            }
            let u = root(a), v = root(b)
            let end = simd_dot(u, v) < 0 ? -v : v
            edge(u, end, remaining - 1)
            edge(-u, -end, remaining - 1)
        }
        var last = V(1, 0, 0)
        let segments = count == 8 ? 24 : 48
        for i in stride(from: 1, through: outlined ? segments : 0, by: 1) {
            let theta = 2 * Double(i) * .pi / Double(segments)
            let next = V(cos(theta), sin(theta), 0)
            edge(last, next, count)
            last = next
        }
        pen.ctx.stroke(contour, with: .color(GuidePen.tint), style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
        // Squaring drops the sign, so the opposite start shares every later position.
        if count > 0 {
            let a = pen.pt(p), b = pen.pt(V(-p.x, -p.y, p.z))
            if hypot(a.x - b.x, a.y - b.y) > 14 {
                pen.ctx.stroke(Path(ellipseIn: CGRect(x: b.x - 5, y: b.y - 5, width: 10, height: 10)),
                               with: .color(.primary.opacity(0.45)), style: StrokeStyle(lineWidth: 1.2, dash: [2, 2]))
            }
        }
        let orbit = juliaOrbit(p, op: op).points
        guard orbit.count > 1 else {
            pen.trail(orbit)
            return
        }
        // Split the first step in two. Squaring a complex number doubles its
        // angle from the Real axis and squares its radius. The offset follows.
        let angle = atan2(p.y, p.x), radius = hypot(p.x, p.y)
        let squared = V(p.x * p.x - p.y * p.y, 2 * p.x * p.y, p.z)
        func sweep(_ angle: Double, _ r: Double) -> [V] {
            (0...16).map { V(cos(angle * Double($0) / 16), sin(angle * Double($0) / 16), 0) * r }
        }
        pen.line(.zero, V(p.x, p.y, 0), GuidePen.faint, width: 0.8)
        pen.line(.zero, V(squared.x, squared.y, 0), Color.teal.opacity(0.5), width: 0.8)
        pen.path(sweep(angle, 0.22), GuidePen.ink)
        pen.path(sweep(2 * angle, 0.32), .teal)
        let arc: [V] = (0...20).map { index in
            let t = 1 + Double(index) / 24
            return V(cos(angle * t), sin(angle * t), 0) * pow(radius, t)
        }
        pen.path(arc, .teal, width: 1.3)
        pen.arrow(arc[20], V(squared.x, squared.y, 0), .teal)
        let a = pen.pt(p)
        pen.ctx.stroke(Path(ellipseIn: CGRect(x: a.x - 5, y: a.y - 5, width: 10, height: 10)),
                       with: .color(.primary.opacity(0.8)), lineWidth: 1.5)
        pen.trail([squared] + orbit.dropFirst(), marksStart: false)
        pen.dot(squared, .teal, radius: 3)

        // Beside a wide plot, give the same step as radius and angle.
        let left = Double(canvas.projection.size.width)
        guard left < Double(canvas.size.width) else { return }
        let ctx = canvas.ctx
        let font = Font.system(size: 10, weight: .medium)
        func polar(_ v: V, _ angle: Double) -> String {
            String(format: "%.2f ∠ %.0f°", locale: .current, hypot(v.x, v.y), angle * 180 / .pi)
        }
        let offset = "\(fmt(Double(op.p1))) \(op.p2 < 0 ? "−" : "+") \(fmt(abs(Double(op.p2))))i"
        var steps: [(color: Color?, title: String, value: String)] = [
            (nil, String(localized: "Start"), polar(p, angle)),
            (Color.teal, String(localized: "Squared"), polar(squared, 2 * angle)),
            (GuidePen.tint, String(localized: "Add offset"), offset),
        ]
        // Later steps repeat the same two moves from the new point.
        if orbit.count > 2, let end = orbit.last {
            steps.append((GuidePen.tint, String(localized: "Result"), polar(end, atan2(end.y, end.x))))
        }
        ctx.draw(Text("Radius ∠ angle").font(.system(size: 9, weight: .medium)).foregroundColor(.secondary),
                 at: CGPoint(x: left + 6, y: 11), anchor: .leading)
        for (i, row) in steps.enumerated() {
            let y = 31 + Double(i) * 31
            let r: Double = i == 0 ? 4 : i == 2 && steps.count > 3 ? 2 : 3.3
            let mark = Path(ellipseIn: CGRect(x: left + 10 - r, y: y - r, width: 2 * r, height: 2 * r))
            if let color = row.color {
                ctx.fill(mark, with: .color(color))
            } else {
                ctx.stroke(mark, with: .color(.primary.opacity(0.8)), lineWidth: 1.4)
            }
            ctx.draw(Text(row.title).font(font), at: CGPoint(x: left + 19, y: y), anchor: .leading)
            ctx.draw(Text(row.value).font(font.monospacedDigit()).foregroundColor(.secondary),
                     at: CGPoint(x: left + 19, y: y + 13), anchor: .leading)
        }
    }

    // MARK: Coordinate folds

    /// Follow each absolute component to its destination. Equal magnitudes
    /// stay in input order so their connecting lines do not swap needlessly.
    static func mengerOrder(_ p: SIMD3<Double>) -> [Int] {
        [0, 1, 2].sorted { abs(p[$0]) > abs(p[$1]) }
    }

    static func coordinateFold(_ p: SIMD3<Double>, op: SpaceWarpOpValue) -> SIMD3<Double> {
        if op.kind == .mengerFold {
            let order = mengerOrder(p)
            let q = simd_abs(V(p[order[0]], p[order[1]], p[order[2]]))
            return mix(p, q, min(max(Double(op.strength), 0), 1))
        }
        let offset = op.kind == .offsetFold ? axisVector(op) : .zero
        return p + (simd_abs(p + offset) - p) * mirrorShares(op)
    }

    private static func drawSort(_ start: V, ctx: GraphicsContext, size: CGSize) {
        let axes = ["X", "Y", "Z"]
        let font = Font.system(size: 10, weight: .medium).monospacedDigit()
        let compact = size.width < 82
        func row(_ i: Int) -> CGFloat { size.height * (Double(i) + 0.5) / 3 }
        for (output, input) in mengerOrder(start).enumerated() {
            let left = CGPoint(x: 6, y: row(input))
            let right = CGPoint(x: size.width - 6, y: row(output))
            ctx.draw(Text("|\(axes[input])|").font(font), at: left, anchor: .leading)
            var link = Path()
            link.move(to: CGPoint(x: 24, y: left.y))
            link.addLine(to: CGPoint(x: right.x - (compact ? 12 : 40), y: right.y))
            ctx.stroke(link, with: .color(GuidePen.ink), lineWidth: 1)
            let value = fmt(abs(start[input]))
            ctx.draw(Text(compact ? axes[output] : "\(axes[output]) \(value)").font(font).foregroundColor(GuidePen.tint),
                     at: right, anchor: .trailing)
        }
    }

    static func drawMengerValues(_ op: SpaceWarpOpValue, initial: SpaceWarpOpValue, point: SIMD3<Double>?,
                                 ctx: GraphicsContext, size: CGSize) {
        guard let p = handle(initial, time: 2.2, turn: 0, size: size, point: point)?.point else { return }
        drawComponentBars(was: coordinateFold(p, op: initial), now: coordinateFold(p, op: op),
                          limit: max(simd_abs(p).max(), 1e-6), ctx: ctx, size: size)
    }

    /// Compare the same negative coordinates across all three folds. The
    /// column values stay visible even when the geometry overlaps edge-on.
    private static func drawCoordinateFold(_ op: SpaceWarpOpValue, pen canvas: GuidePen) {
        guard let p = canvas.start else { return }
        let q = coordinateFold(p, op: op)
        let w = canvas.size.width
        var clipped = canvas.ctx
        clipped.clip(to: Path(CGRect(origin: .zero, size: canvas.projection.size)))
        let pen = GuidePen(ctx: clipped, projection: canvas.projection)
        pen.grid(step: 0.4)
        if op.kind == .mengerFold {
            pen.axes(1.25)
            pen.box(V(repeating: -1), V(repeating: 1), GuidePen.faint)
            let a = V(1, 0, 0), b = V(1, 1, 0), c = V(1, 1, 1)
            pen.area([V.zero, a, b], GuidePen.wash)
            pen.area([V.zero, b, c], GuidePen.wash)
            pen.area([V.zero, a, c], GuidePen.wash)
            pen.area([a, b, c], GuidePen.fill)
            for corner in [a, b, c] { pen.line(.zero, corner, GuidePen.tint, width: 1.4) }
            pen.path([a, b, c], GuidePen.tint, width: 1.4, closed: true)
        } else {
            let c = op.kind == .offsetFold ? axisVector(op) : V.zero
            let share = mirrorShares(op)
            pen.axes(1.25)
            // One square per mirror plane, at the crease.
            let planes: [(V, V, V, Double)] = [
                (V(-c.x, 0, 0), V(0, 1, 0), V(0, 0, 1), share.x),
                (V(0, -c.y, 0), V(1, 0, 0), V(0, 0, 1), share.y),
                (V(0, 0, -c.z), V(1, 0, 0), V(0, 1, 0), share.z),
            ]
            for (centre, a, b, strength) in planes where strength > 0 {
                let corners = [centre + (a + b), centre + (a - b),
                               centre - (a + b), centre - (a - b)]
                pen.area(corners, GuidePen.tint.opacity(0.07 * strength))
                pen.path(corners, GuidePen.tint.opacity(0.35 + 0.65 * strength), width: 1.3, closed: true)
            }
        }
        pen.mappedPoint(p, q)
        guard w >= 170 else { return }
        let font = Font.system(size: 11, weight: .medium).monospacedDigit()
        func cell(_ text: String, _ x: Double, _ y: Double, _ color: Color = .primary) {
            canvas.ctx.draw(Text(text).font(font).foregroundColor(color),
                            at: CGPoint(x: x, y: y), anchor: .trailing)
        }
        cell(String(localized: "Start"), w - 50, 33, .secondary)
        cell(String(localized: "Result"), w - 9, 33, .secondary)
        for (i, axis) in ["X", "Y", "Z"].enumerated() {
            let y = 63.0 + Double(i) * 30
            cell(axis, w - 85, y, .secondary)
            cell(fmt(p[i]), w - 50, y)
            cell(fmt(q[i]), w - 9, y, GuidePen.tint)
        }
    }

    // MARK: Radial transforms

    static func inversion(_ p: SIMD3<Double>, op: SpaceWarpOpValue) -> SIMD3<Double> {
        let radius = max(Double(op.p1), 0.05)
        let centre = axisVector(op)
        let rel = p - centre
        let factor = min(max(radius * radius / max(simd_dot(rel, rel), 1e-6), 0.05), 20)
        let t = min(max(Double(op.strength), 0), 1)
        return centre + rel * (1 + (factor - 1) * t)
    }

    /// A slice through the sphere centre. When changing Centre Z, show the
    /// ZY plane so the translation is visible. Each grid vertex and the
    /// draggable example go through the same world-space inversion.
    struct InversionSlice {
        typealias Point = SIMD3<Double>
        let op: SpaceWarpOpValue
        let origin: Point
        let alongZ: Bool

        init(_ op: SpaceWarpOpValue, initial: SpaceWarpOpValue? = nil, field: SpaceWarpField? = nil) {
            self.op = op
            origin = axisVector(initial ?? op)
            alongZ = field == .axisZ
        }

        func world(_ p: Point) -> Point {
            origin + (alongZ ? Point(0, p.y, p.x) : p)
        }

        func local(_ p: Point) -> Point {
            let v = p - origin
            return Point(alongZ ? v.z : v.x, v.y, 0)
        }

        func mapped(_ p: Point) -> Point {
            local(inversion(world(p), op: op))
        }

        var centre: Point { local(axisVector(op)) }
    }

    private static func drawInversion(_ op: SpaceWarpOpValue, initial: SpaceWarpOpValue?,
                                      field: SpaceWarpField?, pen: GuidePen) {
        guard let p = pen.start, pen.scale > 0 else { return }
        let slice = InversionSlice(op, initial: initial, field: field)
        let radius = max(Double(op.p1), 0.05)
        let centre = slice.centre
        let x = V(1, 0, 0), y = V(0, 1, 0)
        let compact = initial != nil
        pen.warpedGrid(step: pen.extent / (compact ? 5 : inversionGridDivisions), mapped: slice.mapped)
        pen.ring(centre, x, y, radius, GuidePen.ink, width: 1.6)
        pen.dot(centre, GuidePen.ink, radius: 2)
        pen.line(centre, p, GuidePen.ink, dash: [2, 3])
        let result = slice.mapped(p)
        pen.mappedPoint(p, result)
        guard !compact else { return }
        let inside = CGRect(origin: .zero, size: pen.size).insetBy(dx: 5, dy: 5).contains(pen.pt(result))
        let detail = inside ? String(localized: "Radius \(fmt(radius))") : String(localized: "Result beyond grid")
        let gridKey = Text("\(Text("Grid").foregroundStyle(.secondary)) → \(Text("Warped grid").foregroundStyle(GuidePen.tint))")
        let font = Font.system(size: 10, weight: .medium)
        let background: Color = pen.ctx.environment.colorScheme == .dark ? .black : .white
        // Leave both point markers exposed, including on narrow cards.
        var occupied = CGRect.null
        for (text, trailing) in [(Text(detail), false), (gridKey, true)] {
            let label = pen.ctx.resolve(text.font(font))
            let width = label.measure(in: pen.size).width + 8
            let left = trailing ? pen.size.width - width - 4 : 4
            for top in [4, pen.size.height - 20] {
                let bounds = CGRect(x: left, y: top, width: width, height: 16)
                let clearance = bounds.insetBy(dx: -6, dy: -6)
                guard !clearance.intersects(occupied), !clearance.contains(pen.pt(p)),
                      !clearance.contains(pen.pt(result)) else { continue }
                pen.ctx.fill(Path(roundedRect: bounds, cornerRadius: 4), with: .color(background.opacity(0.85)))
                pen.ctx.draw(label, at: CGPoint(x: bounds.midX, y: bounds.midY))
                occupied = bounds
                break
            }
        }
    }

    /// Where the band a radial repeat keeps begins. Every other step starts at 1.
    static func initialRadius(_ op: SpaceWarpOpValue) -> Double {
        switch op.kind {
        case .scaleRepeat: max(Double(op.axis.x), 0.05)
        case .spiralRepeat: max(Double(op.p3), 0.05)
        default: 1
        }
    }

    /// The two radial repeats preserve direction. At full strength Shells
    /// returns a distance, while Scale Repeat wraps the log of the radius.
    static func repeatRadius(_ r: Double, op: SpaceWarpOpValue) -> Double {
        guard r >= (op.kind == .shells ? 1e-5 : 1e-10) else { return r }
        let phase = fraction(Double(op.p2))
        let target: Double
        if op.kind == .shells {
            let spacing = max(Double(op.p1), 0.1)
            let shifted = r - phase * spacing
            target = abs(shifted - spacing * (shifted / spacing).rounded())
        } else {
            let logS = log(max(Double(op.p1), 1.1))
            let octave = (log(r / initialRadius(op)) / logS - phase).rounded(.down)
            target = r * exp(-(octave + phase) * logS)
        }
        return r + (target - r) * min(max(Double(op.strength), 0), 1)
    }

    /// The starting sample can be dozens of shells from the origin after
    /// a spacing edit. Span the visible radius, skipping subpixel repeats.
    static func repeatRings(_ op: SpaceWarpOpValue, extent: Double, scale: Double) -> [Double] {
        guard scale > 0 else { return [] }
        let linear = op.kind == .shells
        let step = max(Double(op.p1), linear ? 0.1 : 1.1)
        let phase = fraction(Double(op.p2))
        let base = initialRadius(op)
        let gap = 3 / scale
        var next = gap
        var radii = [Double]()
        while next <= extent && radii.count < 64 {
            let index = linear ? next / step : log(next / base) / log(step)
            let power = ceil(index - phase) + phase
            let radius = linear ? step * power : base * pow(step, power)
            guard radius <= extent else { break }
            radii.append(radius)
            next = radius + gap
        }
        return radii
    }

    /// What Scale Repeat looks like, not just where one point goes. Only the
    /// part of the shape between the initial radius R and R·s is ever sampled (dashed), and it
    /// reappears in every ring, scaled by s^(k + phase) (coloured). The sample
    /// point shows the mechanism: the shader shrinks it into that band.
    private static func drawScaleRepeat(_ op: SpaceWarpOpValue, pen: GuidePen) {
        let s = max(Double(op.p1), 1.1)
        let inner = initialRadius(op)
        let phase = fraction(Double(op.p2))
        guard let p = pen.start else { return }
        let width = pen.projection.size.width
        let view = GuidePen(ctx: pen.ctx, projection: pen.projection)
        let centre = view.pt(.zero)
        func circle(_ radius: Double) -> Path {
            let r = radius * view.scale
            return Path(ellipseIn: CGRect(x: centre.x - r, y: centre.y - r, width: 2 * r, height: 2 * r))
        }
        // The kept band never moves: it is where every sample lands.
        var band = circle(inner * s)
        band.addPath(circle(inner))
        pen.ctx.fill(band, with: .color(GuidePen.wash), style: FillStyle(eoFill: true))

        // A lopsided flag, so each copy reads as the same shape, scaled and
        // facing the same way. (fraction across the band, angle offset) about
        // a direction along the plot's long axis, away from the sample point.
        let direction = Double.pi
        let motif: [(Double, Double)] = [(0.1, 0), (0.92, 0.5), (0.62, 0.05), (0.85, -0.22)]
        func shape(_ scale: Double) -> [V] {
            motif.map { across, turn in
                let r = inner * (1 + across * (s - 1)) * scale
                return V(cos(direction + turn), sin(direction + turn), 0) * r
            }
        }
        // Copies from the outermost visible ring inward, until they are
        // smaller than a few pixels.
        let logS = log(s)
        var k = Int(ceil(log(view.extent * 1.5 / inner) / logS - phase))
        while k > -64 {
            let scale = exp((Double(k) + phase) * logS)
            if inner * s * scale * view.scale < 4 { break }
            if inner * scale <= view.extent * 1.5 {
                pen.ctx.stroke(circle(inner * scale), with: .color(GuidePen.faint), lineWidth: 0.7)
                let copy = shape(scale)
                view.area(copy, GuidePen.fill)
                view.path(copy, GuidePen.tint, width: 1.2, closed: true)
            }
            k -= 1
        }
        view.path(shape(1), GuidePen.ink, width: 1.3, closed: true, dash: [3, 3])
        view.label(String(localized: "Kept"),
                   at: V(0, -1, 0) * inner * (1 + 0.5 * (s - 1)))

        // The mechanism for one point: shrink it by the scale of its ring.
        let start = simd_length(p)
        let result = repeatRadius(start, op: op)
        let ray = start > 0 ? p / start : .zero
        view.line(.zero, p, GuidePen.ink, dash: [2, 3])
        view.dot(.zero, GuidePen.ink, radius: 1.8)
        view.mappedPoint(p, ray * result)
        guard width < pen.size.width else { return }
        let shrink = result > 0 ? start / result : 1
        let rows = [(String(localized: "Start radius"), fmt(start)),
                    (String(localized: "Shrunk by"), "÷\(fmt(shrink))"),
                    (String(localized: "Result radius"), fmt(result))]
        for (i, row) in rows.enumerated() {
            let y = centre.y + 46 * Double(i - 1)
            let font = Font.system(size: 11, weight: .medium)
            pen.ctx.draw(Text(row.0).font(font).foregroundColor(.secondary),
                         at: CGPoint(x: width + 4, y: y - 8), anchor: .leading)
            pen.ctx.draw(Text(row.1).font(font.monospacedDigit()).foregroundColor(i == 2 ? GuidePen.tint : .primary),
                         at: CGPoint(x: width + 4, y: y + 8), anchor: .leading)
        }
    }

    private static func drawRepeats(_ op: SpaceWarpOpValue, pen: GuidePen) {
        let shells = op.kind == .shells
        let step = max(Double(op.p1), shells ? 0.1 : 1.1)
        let phase = fraction(Double(op.p2))
        guard let p = pen.start else { return }
        let width = pen.projection.size.width
        let view = GuidePen(ctx: pen.ctx, projection: pen.projection)
        let centre = view.pt(.zero)
        func ring(_ radius: Double) -> Path {
            let r = radius * view.scale
            return Path(ellipseIn: CGRect(x: centre.x - r, y: centre.y - r, width: 2 * r, height: 2 * r))
        }
        let start = simd_length(p)
        let result = repeatRadius(start, op: op)
        let reference: (String, String)
        for radius in repeatRings(op, extent: view.extent, scale: view.scale) {
            pen.ctx.stroke(ring(radius), with: .color(GuidePen.ink), lineWidth: 0.8)
        }
        if shells {
            let nearest = ((start / step - phase).rounded() + phase) * step
            reference = nearest < 0 ? (String(localized: "Shell gap"), fmt(abs(start - nearest))) : (String(localized: "Nearest shell"), fmt(nearest))
            if nearest > 0 {
                pen.ctx.stroke(ring(nearest), with: .color(GuidePen.tint), lineWidth: 1.6)
            }
        } else {
            reference = (String(localized: "Target band"), "1 – \(fmt(step))")
            var band = ring(step)
            band.addPath(ring(1))
            pen.ctx.fill(band, with: .color(GuidePen.wash), style: FillStyle(eoFill: true))
            pen.ctx.stroke(band, with: .color(GuidePen.tint), lineWidth: 1.2)
        }
        let ray = start > 0 ? p / start : .zero
        view.line(.zero, p, GuidePen.ink, dash: [2, 3])
        view.dot(.zero, GuidePen.ink, radius: 1.8)
        view.mappedPoint(p, ray * result)
        guard width < pen.size.width else { return }
        let rows = [(String(localized: "Start radius"), fmt(start)), reference, (String(localized: "Result radius"), fmt(result))]
        for (i, row) in rows.enumerated() {
            let y = centre.y + 46 * Double(i - 1)
            let font = Font.system(size: 11, weight: .medium)
            pen.ctx.draw(Text(row.0).font(font).foregroundColor(.secondary),
                         at: CGPoint(x: width + 4, y: y - 8), anchor: .leading)
            pen.ctx.draw(Text(row.1).font(font.monospacedDigit()).foregroundColor(i == 2 ? GuidePen.tint : .primary),
                         at: CGPoint(x: width + 4, y: y + 8), anchor: .leading)
        }
    }

    // MARK: Probe transforms

    static let maxKaleidoscopeSpokes = 48

    /// The inverse of Metal's shortest-arc alignment, applied to X, Y and Z.
    /// Preserve the packer's Float precision and its treatment of the −Y pole.
    private static func kaleidoscopeFrame(_ op: SpaceWarpOpValue) -> (n: V, u: V, v: V) {
        let n = spaceWarpUnitAxis(op.axis, for: op.kind)
        let axis = SIMD3<Float>(n.z, 0, -n.x)
        func unalign(_ p: SIMD3<Float>) -> V {
            guard n.y < 0.999999 else { return V(p) }
            let cross = simd_cross(axis, p)
            return V(p + cross + simd_cross(axis, cross) / (1 + n.y))
        }
        return (unalign(.init(0, 1, 0)), unalign(.init(1, 0, 0)), unalign(.init(0, 0, 1)))
    }

    static func kaleidoscope(_ p: SIMD3<Double>, op: SpaceWarpOpValue) -> SIMD3<Double> {
        let basis = kaleidoscopeFrame(op)
        let x = simd_dot(p, basis.u), z = simd_dot(p, basis.v)
        let half = Double(Float.pi / max(op.p1.rounded(), 2))
        let rotation = Double(op.p2 * (.pi / 180))
        var angle = atan2(z, x) - rotation
        angle -= 2 * .pi * (angle / (2 * .pi)).rounded()
        // Mirror alternate wedges just as warpKaleido does in Metal.
        let phase = (abs(angle) + half).truncatingRemainder(dividingBy: 4 * half)
        let folded = half - abs(phase - 2 * half) + rotation
        let spoke = basis.u * cos(folded) + basis.v * sin(folded)
        let q = spoke * hypot(x, z) + basis.n * simd_dot(p, basis.n)
        return mix(p, q, min(max(Double(op.strength), 0), 1))
    }

    // MARK: Mandelbox

    /// The same three operations drive the 3D path and each slice of the grid.
    /// In this first iteration the original stack input p₀ is the start itself.
    struct MandelboxMap {
        typealias Point = SIMD3<Double>
        let limit, inner, fixed, scale: Double

        init(_ op: SpaceWarpOpValue) {
            limit = max(Double(op.p1), 0.01)
            fixed = max(Double(op.axis.x), 0.05)
            inner = min(max(Double(op.p2), 0.01), 0.99 * fixed)
            scale = Double(op.strength)
        }

        func apply(_ stage: MandelboxStage, to p: Point) -> Point {
            switch stage {
            case .box:
                let wall = Point(repeating: limit)
                return simd_clamp(p, -wall, wall) * 2 - p
            case .sphere:
                let fixed2 = fixed * fixed
                return p * (fixed2 / min(max(simd_length_squared(p), inner * inner), fixed2))
            case .scale:
                return p * scale
            }
        }

        func stages(_ p: Point) -> (box: Point, sphere: Point, scaled: Point, result: Point) {
            let box = apply(.box, to: p)
            let sphere = apply(.sphere, to: box)
            let scaled = apply(.scale, to: sphere)
            return (box, sphere, scaled, scaled + p)
        }
    }

    static func mandelboxStep(_ p: SIMD3<Double>, op: SpaceWarpOpValue) -> SIMD3<Double> {
        MandelboxMap(op).stages(p).result
    }

    enum MandelboxStage: Int {
        case box = 1, sphere, scale

        init?(_ field: SpaceWarpField) {
            switch field {
            case .param1: self = .box
            case .param2, .axisX: self = .sphere
            case .strength: self = .scale
            default: return nil
            }
        }

        var title: String {
            switch self {
            case .box: String(localized: "Box fold")
            case .sphere: String(localized: "Sphere fold")
            case .scale: String(localized: "Scale")
            }
        }
    }

    struct MandelboxDetail {
        let stage: MandelboxStage
        let input, output: SIMD3<Double>
        let map: MandelboxMap

        init(_ stage: MandelboxStage, start: SIMD3<Double>, op: SpaceWarpOpValue) {
            self.stage = stage
            map = MandelboxMap(op)
            let points = map.stages(start)
            switch stage {
            case .box: (input, output) = (start, points.box)
            case .sphere: (input, output) = (points.box, points.sphere)
            case .scale: (input, output) = (points.sphere, points.scaled)
            }
        }

        func caption(_ op: SpaceWarpOpValue, field: SpaceWarpField) -> String {
            switch stage {
            case .box:
                let names = ["X", "Y", "Z"]
                let moved = names.indices.filter { abs(input[$0]) > map.limit }.map { names[$0] }
                if moved.isEmpty { return String(localized: "The point stays put. Only the grid beyond a wall folds back.") }
                // One whole sentence per case, so a translation can order it freely.
                if moved.count == 1 { return String(localized: "\(moved[0]) reflects across the box wall.") }
                if moved.count == 2 { return String(localized: "\(moved[0]) and \(moved[1]) reflect across the box walls.") }
                return String(localized: "X, Y and Z reflect across the box walls.")
            case .sphere:
                if Double(op.p2) > map.inner { return String(localized: "Min Radius stops at \(String(format: "%.3f", locale: .current, map.inner)), 99% of Fixed Radius.") }
                let radius = simd_length(input)
                if radius >= map.fixed { return String(localized: "The sphere leaves radii of \(fmt(map.fixed)) and above unchanged.") }
                if radius <= map.inner {
                    let factor = map.fixed / map.inner
                    return String(localized: "Inside radius \(fmt(map.inner)), distances grow by ×\(fmt(factor * factor)).")
                }
                if field == .param2 { return String(localized: "Min Radius changes the core. This point lies outside it.") }
                return String(localized: "Between the rings, points closer to the centre move farther out.")
            case .scale:
                if map.scale == 0 { return String(localized: "The grid collapses to zero. Adding the start restores the point.") }
                return map.scale < 0 ? String(localized: "Negative scale flips the grid through the centre.")
                    : String(localized: "Scale multiplies distances from the centre and keeps each direction.")
            }
        }
    }

    static func mandelboxHandle(_ op: SpaceWarpOpValue, turn: Double, size: CGSize,
                                point: SIMD3<Double>?, paired: Bool = false) -> GuideHandle {
        let map = MandelboxMap(op)
        let left = paired ? size.width : max(1, size.width - (size.width >= 210 ? 119 : 81))
        // Frame the original example, never the moving point. For extreme
        // scales retain a usable box and mark distant stages at the edge.
        let example = V(1.7, 0.46, 0.1) * map.limit
        let demo = map.stages(example)
        let reach = max(simd_length(demo.sphere), simd_length(demo.scaled), simd_length(demo.result))
        let extent = max(2 * map.limit, map.fixed, min(reach, 3.5 * max(map.limit, map.fixed))) * 1.17
        let projection = GuideProjection(size: CGSize(width: left, height: size.height),
                                         extent: extent, yaw: 0.38 + turn, tilt: 0.32)
        return GuideHandle(projection: projection, point: point ?? example, radius: extent * 0.84)
    }

    private static func drawMandelboxStep(_ op: SpaceWarpOpValue, field: SpaceWarpField?, warp: Double,
                                          pen: GuidePen) {
        guard let p = pen.start else { return }
        let map = MandelboxMap(op)
        let stages = map.stages(p)
        let points = [p, stages.box, stages.sphere, stages.scaled, stages.result]
        let colors: [Color] = [.primary, .orange, .teal, .purple, GuidePen.tint]
        let ctx = pen.ctx
        let compact = pen.size.width < 210
        let bounds = CGRect(origin: .zero, size: pen.projection.size)
        let left = bounds.width
        var clipped = ctx
        clipped.clip(to: Path(bounds))
        let view = GuidePen(ctx: clipped, projection: pen.projection)
        let active = field.flatMap(MandelboxStage.init)?.rawValue
        if active == nil {
            // Keep the full path legible in front of the net deformation.
            // Each lattice point adds its own original coordinate.
            let reach = min(view.extent * 0.8, 1.9 * map.limit)
            view.warpedGrid(step: reach / 2.5, radius: reach, origin: V(0, 0, p.z),
                            samples: 32, opacity: 0.2) { source in
                mix(source, map.stages(source).result, warp)
            }
        }
        view.box(V(repeating: -map.limit), V(repeating: map.limit), colors[1].opacity(0.65), dash: [4, 2])
        view.sphere(.zero, map.fixed, colors[2].opacity(0.7))
        view.sphere(.zero, map.inner, GuidePen.faint, width: 0.8)
        // A negative scale retraces the sphere fold. Put the shorter move
        // on top, unless a slider has selected an operation to highlight.
        var order = [3, 1, 2, 4]
        if let active {
            order.removeAll { $0 == active }
            order.append(active)
        }
        for i in order {
            let from = points[i - 1], to = points[i]
            let a = view.pt(from), b = view.pt(to)
            let length = hypot(b.x - a.x, b.y - a.y)
            if length > 11 {
                let inset = (to - from) * (4 / length)
                view.arrow(from + inset, to - inset, colors[i].opacity(active == nil || active == i ? 1 : 0.48))
            }
        }
        func marker(_ i: Int, at point: CGPoint) {
            let r = i == 0 ? 5.0 : 3.3
            let bounds = CGRect(x: point.x - r, y: point.y - r, width: 2 * r, height: 2 * r)
            var mark = Path(ellipseIn: bounds)
            if i == 1 { mark = Path(bounds) }
            if i == 3 {
                mark = Path()
                mark.move(to: CGPoint(x: point.x - 4, y: point.y))
                mark.addLine(to: CGPoint(x: point.x, y: point.y - 4))
                mark.addLine(to: CGPoint(x: point.x + 4, y: point.y))
                mark.addLine(to: CGPoint(x: point.x, y: point.y + 4))
                mark.closeSubpath()
            }
            if i == 0 {
                ctx.stroke(mark, with: .color(.primary.opacity(0.8)), lineWidth: 1.4)
            } else {
                ctx.fill(mark, with: .color(colors[i]))
            }
        }
        for i in points.indices {
            let screen = view.pt(points[i])
            if bounds.insetBy(dx: 5, dy: 5).contains(screen) {
                marker(i, at: screen)
            } else {
                view.indicator(for: points[i], color: colors[i])
            }
        }
        guard left < pen.size.width else { return }
        let labels = [String(localized: "Start"), String(localized: "Box fold"), String(localized: "Sphere fold"), String(localized: "Scale"), String(localized: "Add start")]
        let font = Font.system(size: 10, weight: .medium)
        ctx.draw(Text(compact ? String(localized: "Step · radius") : String(localized: "Step")).font(font).foregroundColor(.secondary),
                 at: CGPoint(x: left, y: 16), anchor: .leading)
        let right = pen.size.width - 9
        if !compact {
            ctx.draw(Text("Radius").font(font).foregroundColor(.secondary), at: CGPoint(x: right, y: 16), anchor: .trailing)
        }
        for i in points.indices {
            let y = 40 + Double(i) * 24
            let titleY = compact ? y - 5 : y
            marker(i, at: CGPoint(x: left + 4, y: titleY))
            ctx.draw(Text(labels[i]).font(font), at: CGPoint(x: left + 14, y: titleY), anchor: .leading)
            let radius = simd_length(points[i])
            let value = radius == 0 || (0.01..<100).contains(radius) ? fmt(radius) : String(format: "%.2g", locale: .current, radius)
            let position = compact ? CGPoint(x: left + 14, y: y + 6) : CGPoint(x: right, y: y)
            ctx.draw(Text(value).font(font.monospacedDigit()).foregroundColor(compact ? .secondary : .primary),
                     at: position, anchor: compact ? .leading : .trailing)
        }
    }

    /// For a box, show the two largest components. For a radial operation
    /// cut through the centre and the incoming point, keeping its true radius.
    private static func drawMandelboxComparison(_ step: MandelboxDetail, initial: SpaceWarpOpValue,
                                                 field: SpaceWarpField, ctx: GraphicsContext, size: CGSize) {
        let map = step.map, old = MandelboxMap(initial)
        let box = step.stage == .box
        let axes = mengerOrder(step.input)
        let ray = V(0.8, 0.6, 0)
        let direction = step.input == .zero ? V.zero : simd_normalize(step.input)
        func project(_ p: V) -> V {
            box ? V(p[axes[0]], p[axes[1]], 0) : ray * simd_dot(p, direction)
        }
        let input = project(step.input), output = project(step.output)
        // Keep the reference grid fixed throughout the edit. A magnified
        // point outside the slice retains its true value below the plot.
        let upper = Double(SpaceWarpKind.mandelboxStep.range(for: field).upperBound)
        let reach: Double
        let measure: String
        switch step.stage {
        case .box:
            reach = max(abs(input.x), old.limit, upper)
            measure = String(localized: "\(["X", "Y", "Z"][axes[0]]) coordinate")
        case .sphere:
            reach = max(old.fixed * 1.9, simd_length(input), field == .axisX ? 1.6 * upper : 0)
            measure = String(localized: "Radius")
        case .scale:
            reach = max(simd_length(input), old.fixed * 0.5) * max(abs(old.scale), upper)
            measure = String(localized: "Signed distance")
        }

        let plot = CGSize(width: size.width, height: max(1, size.height - 34))
        var slice = ctx
        slice.translateBy(x: 0, y: 17)
        slice.clip(to: Path(CGRect(origin: .zero, size: plot)))
        let view = GuidePen(ctx: slice, projection: GuideProjection(size: plot, extent: 1.2 * reach, tilt: 0))
        let spacing = reach / (step.stage == .scale ? 4 : 5.5)
        view.warpedGrid(step: spacing, radius: reach, samples: 18, opacity: 0.48) { map.apply(step.stage, to: $0) }
        let x = V(1, 0, 0), y = V(0, 1, 0)
        // Dashed outlines use the same slice and scale as the live boundary.
        for before in [true, false] {
            let value = before ? old : map
            let color = before ? GuidePen.ink : GuidePen.tint
            let width = before ? 1.2 : 1.8
            let dash: [CGFloat] = before ? [3, 2] : []
            switch step.stage {
            case .box:
                let square = [x + y, y - x, -x - y, x - y].map { $0 * value.limit }
                if !before { view.area(square, GuidePen.wash) }
                view.path(square, color, width: width, closed: true, dash: dash)
            case .sphere:
                let core = field == .param2
                if !before {
                    view.ring(.zero, x, y, core ? value.fixed : value.inner, GuidePen.ink, width: 1.2)
                    view.line(.zero, input, GuidePen.ink)
                }
                view.ring(.zero, x, y, core ? value.inner : value.fixed, color, width: width, dash: dash)
            case .scale:
                // Give a symmetric grid a recognizable corner so a negative
                // scale visibly moves it to the opposite side of the origin.
                let corner = [V.zero, x, x + y, y].map { $0 * (spacing * value.scale) }
                if !before { view.area(corner, GuidePen.wash) }
                view.path(corner, color, width: width, closed: true, dash: dash)
            }
        }
        view.dot(.zero, GuidePen.ink, radius: 2)
        view.mappedPoint(input, output, halo: true)

        func number(_ v: V) -> String {
            let n = box ? v.x : simd_dot(v, ray)
            return abs(n) >= 100 ? String(format: "%.2g", locale: .current, n) : fmt(n)
        }
        let font = Font.system(size: 10, weight: .medium).monospacedDigit()
        let onGrid = CGRect(origin: .zero, size: plot).insetBy(dx: 5, dy: 5).contains(view.pt(output))
        let label = onGrid ? measure : String(localized: "Off grid · \(measure.lowercased())")
        ctx.draw(Text(label).font(font).foregroundColor(.secondary), at: CGPoint(x: size.width / 2, y: 7))
        let values = Text("\(number(input)) → \(Text(number(output)).foregroundStyle(GuidePen.tint))")
        ctx.draw(values.font(font), at: CGPoint(x: size.width / 2, y: size.height - 9))
    }

    private static let compressionRatios = [0.29289321881, 0.38196601125, 0.61803398875, 1.0]

    /// At guide scale the actual displacement can be a fraction of one pixel.
    /// Keep the radial cutaway to scale and plot the signed change separately.
    private static func drawCompressionShells(_ op: SpaceWarpOpValue, pen: GuidePen) {
        let ctx = pen.ctx
        let outer = max(Double(op.p1), 0.1)
        let width = min(max(Double(op.p2), 0.02), 0.12)
        let core = min(max(Double(op.axis.x), 0.05), 0.95)
        let radii = compressionRatios.map { outer * $0 }
        func shift(_ radius: Double) -> Double {
            compressionShells(V(radius, 0, 0), op: op).x - radius
        }
        let peak = radii.map(shift)
        let up = peak.max() ?? 0, down = peak.min() ?? 0
        let left = pen.size.width >= 180 ? pen.size.width * 0.40 : 10
        let right = pen.size.width - 10
        let baseline = pen.size.height / 2
        let horizontal = (right - left) / (outer * 1.15)
        // Use one linear scale for both signs. The signed peak labels show
        // the true amounts even when we zoom in to see very small shifts.
        let magnitude = max(up, -down)
        let span = (baseline - 31) * min(1, 0.5 + magnitude / (0.05 * outer))
        let vertical = magnitude > 0 ? span / magnitude : 0
        let centre = CGPoint(x: left / 2, y: baseline)
        let ringScale = (centre.x - 6) / (outer * 1.15)
        let zero = Path(CGRect(x: left, y: baseline - 0.5, width: right - left, height: 1))
        ctx.fill(zero, with: .color(GuidePen.ink))
        for (index, radius) in radii.enumerated() {
            let color = index.isMultiple(of: 2) ? GuidePen.tint : Color.orange
            let halfWidth = radius * width
            if ringScale > 0 {
                let r = radius * ringScale
                let circle = Path(ellipseIn: CGRect(x: centre.x - r, y: centre.y - r, width: 2 * r, height: 2 * r))
                ctx.stroke(circle, with: .color(color.opacity(0.25)), lineWidth: 2 * r * width)
                ctx.stroke(circle, with: .color(color), lineWidth: max(0.8, 2 * r * width * core))
            }
            // Sample both smooth shoulders, including the exact boundaries
            // of the plateau even when the region is very narrow.
            var curve = Path()
            for side in [-1.0, 1.0] {
                for i in 0...8 {
                    let t = Double(side < 0 ? 8 - i : i) / 8
                    let r = radius + side * halfWidth * (core + (1 - core) * t)
                    let point = CGPoint(x: left + r * horizontal, y: baseline - shift(r) * vertical)
                    if curve.isEmpty { curve.move(to: point) } else { curve.addLine(to: point) }
                }
            }
            ctx.fill(curve, with: .color(color.opacity(0.22)))
            ctx.stroke(curve, with: .color(color), style: StrokeStyle(lineWidth: 1.6, lineJoin: .round))
        }
        let font = Font.system(size: 10, weight: .medium)
        for (title, value, y) in [("Outward", up, 16.0), ("Inward", down, 140.0)] {
            ctx.draw(Text(title).font(font), at: CGPoint(x: left, y: y), anchor: .leading)
            let amount = value == 0 ? "0" : String(format: "%+.3g", locale: .current, value)
            ctx.draw(Text(amount).font(font.monospacedDigit()), at: CGPoint(x: right, y: y), anchor: .trailing)
        }
        if ringScale > 0 {
            ctx.draw(Text("Radius →").font(font).foregroundColor(.secondary), at: CGPoint(x: centre.x, y: 140))
        }
    }

    static func drawCompressionComparison(_ op: SpaceWarpOpValue, initial: SpaceWarpOpValue,
                                                  field: SpaceWarpField, ctx: GraphicsContext,
                                                  size: CGSize, detail: Bool) {
        let centre = CGPoint(x: size.width / 2, y: size.height / 2)
        let font = Font.system(size: 10, weight: .medium).monospacedDigit()
        func circle(_ r: Double) -> Path {
            Path(ellipseIn: CGRect(x: centre.x - r, y: centre.y - r, width: 2 * r, height: 2 * r))
        }
        if !detail {
            let width = min(max(Double(op.p2), 0.02), 0.12)
            let core = min(max(Double(op.axis.x), 0.05), 0.95)
            let scale = max(0, min(centre.x - 4, centre.y - 17)) / 1.12
            for (index, ratio) in compressionRatios.enumerated() {
                let color = index.isMultiple(of: 2) ? GuidePen.tint : Color.orange
                let r = scale * ratio
                ctx.stroke(circle(r), with: .color(color.opacity(0.25)), lineWidth: 2 * r * width)
                ctx.stroke(circle(r), with: .color(color), lineWidth: max(0.8, 2 * r * width * core))
            }
            ctx.draw(Text("Outward").font(font).foregroundColor(GuidePen.tint), at: CGPoint(x: centre.x, y: 9))
            ctx.draw(Text("Inward").font(font).foregroundColor(.orange), at: CGPoint(x: centre.x, y: size.height - 9))
            return
        }

        let range = op.kind.range(for: field)
        let was = StrokeStyle(lineWidth: 1.3, dash: [4, 3])
        if field == .param1 {
            let extent = 1.1 * Double(max(initial.p1, range.upperBound))
            let view = GuidePen(ctx: ctx, projection: GuideProjection(size: size, extent: extent, tilt: 0))
            view.grid(step: extent / 4, flat: true)
            let radius = max(Double(op.p1), 0.1)
            ctx.stroke(circle(max(Double(initial.p1), 0.1) * view.scale), with: .color(GuidePen.ink), style: was)
            ctx.stroke(circle(radius * view.scale), with: .color(GuidePen.tint), lineWidth: 1.8)
            view.arrow(.zero, V(radius, 0, 0))
            return
        }

        // The outer shell moves inward. Its deepest shift occurs at maximum
        // width or strength, but at minimum flat core. Keep both axes fixed.
        var deepest = initial
        deepest[field] = field == .axisX ? min(initial[field], range.lowerBound) : max(initial[field], range.upperBound)
        let outer = max(Double(initial.p1), 0.1)
        let span = outer * min(max(Double(deepest.p2), 0.02), 0.12)
        func shift(_ r: Double, _ value: SpaceWarpOpValue) -> Double {
            compressionShells(V(r, 0, 0), op: value).x - r
        }
        let baseline = 22.0
        let vertical = (size.height - 48) / max(-shift(outer, deepest), 1e-9)
        ctx.draw(Text("Radius →").font(font).foregroundColor(.secondary), at: CGPoint(x: centre.x, y: 9))
        ctx.fill(Path(CGRect(x: 4, y: baseline - 0.5, width: size.width - 8, height: 1)), with: .color(GuidePen.faint))
        for before in [true, false] {
            let value = before ? initial : op
            var curve = Path()
            for i in -64...64 {
                let t = Double(i) / 64
                let point = CGPoint(x: centre.x + t * (centre.x - 6), y: baseline - shift(outer + t * span, value) * vertical)
                if curve.isEmpty { curve.move(to: point) } else { curve.addLine(to: point) }
            }
            if !before { ctx.fill(curve, with: .color(GuidePen.wash)) }
            ctx.stroke(curve, with: .color(before ? GuidePen.ink : GuidePen.tint),
                       style: before ? was : StrokeStyle(lineWidth: 1.8, lineJoin: .round))
        }
        let amount = String(format: "%+.3g", locale: .current, shift(outer, op))
        ctx.draw(Text(amount).font(font).foregroundColor(GuidePen.tint), at: CGPoint(x: centre.x, y: size.height - 11))
    }

    static func compressionShells(_ p: SIMD3<Double>, op: SpaceWarpOpValue) -> SIMD3<Double> {
        let r = simd_length(p)
        guard op.strength > 0, r >= 1e-5 else { return p }
        let outer = max(Double(op.p1), 0.1)
        let width = min(max(Double(op.p2), 0.02), 0.12)
        let core = min(max(Double(op.axis.x), 0.05), 0.95)
        let divisor = 1.5 / (1 - core)
        // The four regions cannot overlap at the packer's maximum width.
        for (index, ratio) in compressionRatios.enumerated() {
            let centre = outer * ratio
            let halfWidth = centre * width
            let x = abs(r - centre) / halfWidth
            guard x < 1 else { continue }
            let t = max(0, (x - core) / (1 - core))
            let weight = 1 - t * t * (3 - 2 * t)
            let shift = Double(op.strength) * halfWidth * weight / divisor
            let moved = r + (index.isMultiple(of: 2) ? shift : -shift)
            return p * (max(moved, 1e-5) / r)
        }
        return p
    }

    // MARK: Coxeter

    static func coxeterSize(_ op: SpaceWarpOpValue) -> Double {
        Double(max(op.axis.y > 0 ? op.axis.y : 1, 0.01))
    }

    private static func drawChamberBlend(_ op: SpaceWarpOpValue, initial: SpaceWarpOpValue,
                                         ctx: GraphicsContext, size: CGSize) {
        let amount = min(max(Double(op.strength), 0), 1)
        let left = 12.0, right = size.width - 12, mid = size.height / 2
        let x = left + amount * (right - left)
        let old = left + min(max(Double(initial.strength), 0), 1) * (right - left)
        let font = Font.system(size: 10, weight: .medium)
        ctx.draw(Text("Start").font(font), at: CGPoint(x: 5, y: mid - 29), anchor: .leading)
        ctx.draw(Text("Full fold").font(font), at: CGPoint(x: size.width - 5, y: mid - 29), anchor: .trailing)
        ctx.fill(Path(CGRect(x: left, y: mid - 1, width: right - left, height: 2)), with: .color(GuidePen.faint))
        ctx.fill(Path(CGRect(x: left, y: mid - 1, width: x - left, height: 2)), with: .color(GuidePen.tint))
        var marker = Path()
        marker.move(to: CGPoint(x: old, y: mid - 14))
        marker.addLine(to: CGPoint(x: old, y: mid + 14))
        ctx.stroke(marker, with: .color(GuidePen.ink), style: StrokeStyle(lineWidth: 1.4, dash: [3, 2]))
        ctx.stroke(Path(ellipseIn: CGRect(x: left - 5, y: mid - 5, width: 10, height: 10)),
                   with: .color(GuidePen.ink), lineWidth: 1.4)
        ctx.fill(Path(ellipseIn: CGRect(x: x - 3.5, y: mid - 3.5, width: 7, height: 7)), with: .color(GuidePen.tint))
        ctx.draw(Text("\(Int((amount * 100).rounded()))%").font(font).foregroundColor(GuidePen.tint),
                 at: CGPoint(x: size.width / 2, y: mid + 28))
    }

    /// A slice from the origin to the flat mirror (local +Y or +Z) or
    /// the Poincaré boundary. Keep one ruler for the whole slider range.
    private static func drawCoxeterSize(_ op: SpaceWarpOpValue, initial: SpaceWarpOpValue,
                                        ctx: GraphicsContext, size: CGSize) {
        guard size.width > 28, size.height > 24 else { return }
        let flat = CoxeterGuide(op).fold.flat
        let limit = max(Double(op.kind.range(for: .axisY).upperBound), coxeterSize(initial))
        let scale = (size.height - 24) / limit
        let left = 21.0, right = size.width - 7
        let origin = CGPoint(x: (left + right) / 2, y: size.height - 12)
        func across(_ y: Double) -> Path {
            Path { path in
                path.move(to: CGPoint(x: left, y: y))
                path.addLine(to: CGPoint(x: right, y: y))
            }
        }
        for tick in 0...10 {
            let y = origin.y - Double(tick) * scale
            let major = tick.isMultiple(of: 5)
            ctx.stroke(across(y), with: .color(.primary.opacity(major ? 0.22 : 0.09)), lineWidth: 0.8)
            if major {
                ctx.draw(Text("\(tick)").font(.system(size: 9)).foregroundColor(.secondary),
                         at: CGPoint(x: left - 4, y: y), anchor: .trailing)
            }
        }
        var slice = ctx
        slice.clip(to: Path(CGRect(x: left, y: 0, width: right - left, height: origin.y + 1)))
        for before in [true, false] {
            let distance = coxeterSize(before ? initial : op) * scale
            let tip = CGPoint(x: origin.x, y: origin.y - distance)
            let edge = flat ? across(tip.y) : Path { path in
                path.addArc(center: origin, radius: distance, startAngle: .degrees(180),
                            endAngle: .degrees(360), clockwise: false)
            }
            if !before {
                let area = flat ? Path(CGRect(x: left, y: tip.y, width: right - left, height: distance)) : edge
                slice.fill(area, with: .color(GuidePen.wash))
                var radius = Path()
                radius.move(to: origin)
                radius.addLine(to: tip)
                ctx.stroke(radius, with: .color(GuidePen.tint), lineWidth: 1.5)
                ctx.fill(Path(ellipseIn: CGRect(x: tip.x - 2.5, y: tip.y - 2.5, width: 5, height: 5)),
                         with: .color(GuidePen.tint))
            }
            slice.stroke(edge, with: .color(before ? GuidePen.ink : GuidePen.tint),
                         style: StrokeStyle(lineWidth: before ? 1.2 : 2, dash: before ? [4, 3] : []))
        }
    }

    /// Unpack the same mirrors as warpCoxeterFold. The cached tile image only
    /// counts reflections, while the live probe keeps the final position.
    struct CoxeterFold {
        let m: CoxeterMirrorData
        let n1, n2: SIMD3<Float>
        var honeycomb: Bool { m.p2 < 0 }
        var plate: Bool { !honeycomb && m.axisY <= 0 }
        var flat: Bool { m.axisY == 0 }

        init(_ m: CoxeterMirrorData) {
            self.m = m
            if m.p2 < 0 {
                n1 = SIMD3(m.p1, sqrt(max(1 - m.p1 * m.p1, 0)), 0)
                n2 = SIMD3(0, m.p2, sqrt(max(1 - m.p2 * m.p2, 0)))
            } else {
                n1 = SIMD3(m.p1, m.p2, 0)
                n2 = SIMD3(0, m.axisX, m.axisY)
            }
        }

        /// Returns false if we exhausted the shader's pass budget at the rim.
        func trace(_ start: SIMD3<Float>, visit: (SIMD3<Float>) -> Void) -> Bool {
            var v = start
            let last = honeycomb ? 2 : 1
            var centre = SIMD3<Float>.zero
            centre[last] = m.axisX
            let radius2 = m.axisY * m.axisY
            let passes = honeycomb || flat ? 64 : (plate ? 48 : 16)
            for _ in 0..<passes {
                var folded = false
                if v.x < 0 { v.x = -v.x; folded = true; visit(v) }
                let d1 = simd_dot(v, n1)
                if d1 < 0 { v -= 2 * d1 * n1; folded = true; visit(v) }
                if !plate {
                    let d2 = simd_dot(v, n2)
                    if d2 < 0 { v -= 2 * d2 * n2; folded = true; visit(v) }
                }
                // The last mirror of a tiling (y) or honeycomb (z) is offset.
                if flat {
                    if v[last] > m.axisX {
                        v[last] = 2 * m.axisX - v[last]
                        folded = true
                        visit(v)
                    }
                } else if plate || honeycomb {
                    let rel = v - centre
                    let dist2 = simd_dot(rel, rel)
                    if dist2 < radius2 {
                        v = centre + rel * (radius2 / max(dist2, 1e-12))
                        folded = true
                        visit(v)
                    }
                }
                if !folded { return true }
            }
            return false
        }
    }

    static func coxeterFoldCount(_ start: SIMD3<Float>, _ m: CoxeterMirrorData) -> Int? {
        var count = 0
        let finished = CoxeterFold(m).trace(start) { _ in count += 1 }
        return finished ? count : nil
    }

    private struct CoxeterGuide {
        let fold: CoxeterFold
        let size, source, amount: Double

        init(_ op: SpaceWarpOpValue) {
            let orders = coxeterOrders(op)
            let p = Float(orders.p), q = Float(orders.q)
            let r = op.kind == .coxeter ? op.axis.x.rounded() : 0
            size = coxeterSize(op)
            source = abs(op.axis.z) > 1e-6 ? Double(op.axis.z) : 0
            amount = min(max(Double(op.strength), 0), 1)
            let m = coxeterHoneycombMirrors(p: p, q: q, r: r, size: Float(size))
                ?? coxeterMirrors(p: p, q: q, size: Float(size))
            fold = CoxeterFold(m)
        }

        // The cached flat tiling spans ±2.6 units. Spherical groups are
        // scale-free, whereas the disk, ball and cube use the authored Size.
        var reach: Double {
            if fold.plate { return fold.flat ? 2.6 * size : size }
            return fold.honeycomb ? size : 1
        }

        var dragRadius: Double {
            if fold.plate { return fold.flat ? reach : 0.96 * size }
            return fold.honeycomb ? size * (fold.flat ? 1.95 : 0.96) : 1
        }

        func camera(highlight: CoxeterAngle?, turn: Double, time: Double = 2.2, overviewTurn: Double = 0) -> CoxeterCamera {
            let overview = (fold.plate ? time * 0.4 - 0.65 : -.pi / 5) + source
            guard let highlight, let wedge = CoxeterChamber(fold, size: size).wedge(highlight) else {
                return CoxeterCamera(yaw: overview + turn, tilt: fold.plate ? 1 : 0.45)
            }
            // Look along the normal, then roll the view so the last ray
            // points right and the first opens upward, just like the fan.
            // At the pole, preserve the plate's heading during the tilt.
            let n = simd_cross(wedge.last, wedge.first)
            let yaw = fold.plate ? overview + overviewTurn : atan2(-n.x, n.z)
            let tilt = atan2(n.y, hypot(n.x, n.z))
            let base = GuideProjection(size: .zero, yaw: yaw, tilt: tilt).view(wedge.last)
            return CoxeterCamera(yaw: yaw + turn, tilt: tilt, roll: -atan2(base.y, base.x))
        }

        /// Lay the local (x,y) slice on a horizontal plate for 2D groups.
        func displayed(_ v: V) -> V { fold.plate ? V(v.x, 0, -v.y) : v }

        func defaultPoint(time: Double) -> V {
            // The teaching pose starts left of the first mirror, so even a
            // wide chamber such as {2,2} demonstrates a reflection.
            let x = -sin(time * 0.7) * cos(time * 0.23), y = sin(time * 0.41)
            if fold.plate {
                // Keep every pose inside the plate's draggable region.
                let limit = fold.flat ? reach : 0.92 * size
                let roam = min((fold.flat ? 2.2 : 0.8) * size, limit / max(hypot(x, y), 1e-6))
                return displayed(V(x, y, 0) * roam)
            }
            let z = cos(time * 0.7) * cos(time * 0.23) + 1e-3
            let radius = fold.honeycomb ? size * (fold.flat ? 1.95 : 0.8) : 1
            return simd_normalize(V(x, y, z)) * radius
        }

        /// Undo the plate tilt before evaluating the local mirror equations.
        /// Source Angle rotates the point and the mirrors together.
        func sample(time: Double, point: V?) -> (input: V, folded: V, output: V, count: Int, finished: Bool) {
            let v = point ?? defaultPoint(time: time)
            var folded = SIMD3<Float>(fold.plate ? V(v.x, -v.z, 0) : v)
            let input = V(folded)
            guard amount > 0 else { return (input, input, input, 0, true) }
            var count = 0
            let finished = fold.trace(folded) {
                folded = $0
                count += 1
            }
            return (input, V(folded), mix(input, V(folded), amount), count, finished)
        }

        func world(_ point: V) -> V {
            let c = cos(source), s = sin(source)
            return V(c * point.x + s * point.z, point.y, -s * point.x + c * point.z)
        }
    }

    static func coxeterCamera(_ op: SpaceWarpOpValue, highlight: CoxeterAngle?, turn: Double,
                              overviewTurn: Double = 0) -> CoxeterCamera {
        CoxeterGuide(op).camera(highlight: highlight, turn: turn, overviewTurn: overviewTurn)
    }

    static func coxeterHandle(_ op: SpaceWarpOpValue, time: Double, turn: Double, size: CGSize,
                              point: SIMD3<Double>?, camera: CoxeterCamera? = nil) -> GuideHandle {
        let guide = CoxeterGuide(op)
        let fold = guide.fold
        let view = camera ?? (op.kind == .coxeter
            ? guide.camera(highlight: nil, turn: turn, time: time)
            : CoxeterCamera(yaw: time * 0.4 - 0.65 + guide.source + turn, tilt: 0.45))
        let margin = fold.flat ? (fold.plate ? 1.48 : 2.15) : 1.15
        let projection = GuideProjection(size: size, extent: guide.reach * margin,
                                         yaw: view.yaw, tilt: view.tilt, roll: view.roll)
        let start = point ?? guide.defaultPoint(time: time)
        // Keep every inversion strictly inside its Poincaré disk or ball.
        return GuideHandle(projection: projection, point: start, plane: fold.plate ? .horizontal : .screen,
                           radius: guide.dragRadius)
    }

    /// Pass the displayed handle point to get both endpoints in shader space.
    static func coxeterProbe(_ op: SpaceWarpOpValue, time: Double, point: SIMD3<Double>? = nil)
        -> (input: SIMD3<Double>, output: SIMD3<Double>) {
        let guide = CoxeterGuide(op)
        let sample = guide.sample(time: time, point: point)
        return (guide.world(sample.input), guide.world(sample.output))
    }

    private static func slerp(_ a: V, _ b: V, _ t: Double) -> V {
        let angle = acos(min(1, max(-1, simd_dot(a, b))))
        let denominator = sin(angle)
        guard denominator > 1e-4 else { return mix(a, b, t) }
        return (a * sin((1 - t) * angle) + b * sin(t * angle)) / denominator
    }

    private static func drawCoxeter(_ op: SpaceWarpOpValue, time: Double, tiling: CGImage?, chamber: CGImage?,
                                    warp: Double, highlight: CoxeterAngle?, pen: inout GuidePen) {
        let guide = CoxeterGuide(op)
        let sample = guide.sample(time: time, point: pen.start)
        // Use the horizontal plate for planar groups and a cross-section at
        // the selected point's depth for the 3D ball. Sample strictly inside
        // each hyperbolic boundary, just as we do when dragging the point.
        let plate = guide.fold.plate
        let depth = plate ? 0 : sample.input.z
        let reach = guide.dragRadius
        let radius = sqrt(max(0, reach * reach - depth * depth))
        let planeY = plate ? V(0, 0, -1) : V(0, 1, 0)
        pen.warpedGrid(step: reach / 4, radius: radius, disk: !(plate && guide.fold.flat),
                       origin: V(0, 0, depth), y: planeY, samples: 10, opacity: 0.44) { source in
            let end = guide.sample(time: time, point: source).output
            return mix(source, guide.displayed(end), warp)
        }
        let geometry = CoxeterChamber(guide.fold, size: guide.size)
        if guide.fold.plate {
            drawCoxeterPlane(guide.fold, reach: guide.reach, tiling: tiling, chamber: chamber, pen: &pen)
            drawPlateMirrors(geometry, reach: guide.reach, highlight: highlight, pen: pen)
        } else {
            drawCoxeterChamber(geometry, highlight: highlight, pen: pen)
        }

        // One arrow shows the net displacement after all mirrors and blending.
        let end = guide.displayed(sample.output)
        if guide.amount > 0 && guide.amount < 1 {
            pen.line(end, guide.displayed(sample.folded), GuidePen.ink, width: 1.3, dash: [3, 2])
        }
        let start = guide.displayed(sample.input)
        if op.kind == .coxeter {
            drawAngleLabels(geometry, highlight: highlight, start: start, end: end, pen: pen)
        }
        // In the head-on view the result can land directly on the vertex.
        // Keep both edges visible through the marker.
        pen.mappedPoint(start, end, halo: highlight == nil,
                        tint: highlight == nil ? GuidePen.tint : GuidePen.tint.opacity(0.58))
    }

    /// Local mirror geometry, shared by the shaded chamber and its angle labels.
    /// p and q lie on intersections 0–1 and 1–2. In a honeycomb, r is on
    /// the intersection of plane 2 with the offset mirror, not the third ray.
    struct CoxeterChamber {
        typealias Point = SIMD3<Double>
        let fold: CoxeterFold
        let size: Double
        let generators: [Point]
        let corners: [Point]

        init(_ fold: CoxeterFold, size: Double) {
            self.fold = fold
            self.size = size
            let normals = [Point(1, 0, 0), Point(fold.n1), Point(fold.n2)]
            generators = normals
            corners = fold.plate ? [] : [(0, 1, 2), (1, 2, 0), (2, 0, 1)].map { i, j, k in
                let v = simd_normalize(simd_cross(normals[i], normals[j]))
                return simd_dot(v, normals[k]) < 0 ? -v : v
            }
        }

        // A ray can miss the inversion sphere. In that case the chamber
        // continues all the way to the boundary of the Poincaré ball.
        func boundary(_ v: Point) -> Point {
            guard fold.honeycomb else { return v }
            if fold.flat { return v * (size / v.z) }
            let a = Double(fold.m.axisX) * v.z
            return v * (a > size ? a - sqrt(a * a - size * size) : size)
        }

        /// Mirror 1 runs along (sin π/p, cos π/p) on a plate. Local +Y
        /// points along −Z in the drawing.
        var plateRay: Point { simd_normalize(Point(generators[1].y, 0, generators[1].x)) }

        func junction(_ angle: CoxeterAngle) -> Point? {
            if fold.plate {
                switch angle {
                case .p: return .zero
                case .q:
                    let d = Double(fold.m.axisX), ray = plateRay
                    if fold.flat { return ray * (d / -ray.z) }
                    let a = -d * ray.z
                    return ray * (a - sqrt(max(0, a * a - size * size)))
                case .r: return nil
                }
            }
            if angle != .r { return boundary(corners[angle.rawValue]) }
            guard fold.honeycomb else { return nil }
            // Only part of the curved outer edge may touch the fourth mirror.
            // Start at the end closest to +Z and pick a point on that part.
            var ray = slerp(corners[2], corners[1], 0.5)
            if !fold.flat && Double(fold.m.axisX) * ray.z < size { ray = corners[2] }
            return boundary(ray)
        }

        struct Wedge {
            let vertex, first, last: Point

            var radians: Double { acos(min(1, max(-1, simd_dot(first, last)))) }
        }

        /// Cut perpendicular to the mirrors' common edge. The chamber is on
        /// the positive side of each plane and outside an inversion sphere.
        func wedge(_ angle: CoxeterAngle) -> Wedge? {
            guard let vertex = junction(angle) else { return nil }
            func inwardNormal(_ i: Int) -> Point {
                if i == 3 || (i == 2 && fold.plate) {
                    let axis = Point(0, 0, fold.plate ? -1 : 1)
                    if fold.flat { return -axis }
                    // The sphere's radial normal gives its tangent plane here.
                    return simd_normalize(vertex - axis * Double(fold.m.axisX))
                }
                let n = generators[i]
                return simd_normalize(fold.plate ? Point(n.x, 0, -n.y) : n)
            }
            let a = inwardNormal(angle.mirrors.lowerBound)
            let b = inwardNormal(angle.mirrors.upperBound)
            let edge = simd_cross(a, b)
            guard simd_length_squared(edge) > 1e-12 else { return nil }
            // Each ray lies in one mirror and points into the other half-space.
            return Wedge(vertex: vertex, first: simd_normalize(simd_cross(edge, a)),
                          last: simd_normalize(simd_cross(b, edge)))
        }
    }

    private static func drawCoxeterChamber(_ geometry: CoxeterChamber, highlight: CoxeterAngle?, pen: GuidePen) {
        let fold = geometry.fold, size = geometry.size
        let color = highlight?.color(in: pen.ctx.environment.colorScheme) ?? GuidePen.ink
        let fourth = highlight == .r
        if fold.flat {
            pen.box(V(repeating: -size), V(repeating: size), GuidePen.ink.opacity(0.6))
            let face = [V(-size, -size, size), V(size, -size, size), V(size, size, size), V(-size, size, size)]
            pen.area(face, fourth ? color.opacity(0.12) : Color.primary.opacity(0.05))
            pen.path(face, fourth ? color : GuidePen.ink, width: fourth ? 2 : 1, closed: true)
        } else {
            let r = size * pen.scale
            let centre = pen.pt(.zero)
            let globe = Path(ellipseIn: CGRect(x: centre.x - r, y: centre.y - r, width: r * 2, height: r * 2))
            pen.ctx.stroke(globe, with: .color(.primary.opacity(0.32)), lineWidth: 1)
            if fold.honeycomb {
                // Draw the cap of the fourth mirror inside the Poincaré ball.
                let d = Double(fold.m.axisX), r = Double(fold.m.axisY)
                let rim = V(0, 0, size * size / d)
                let ink = fourth ? color : GuidePen.ink
                pen.ring(rim, V(1, 0, 0), V(0, 1, 0), size * r / d, ink, width: fourth ? 2 : 1)
                let angle = acos(min(1, r / d))
                for axis in [V(1, 0, 0), V(0, 1, 0)] {
                    pen.path((-16...16).map {
                        let a = angle * Double($0) / 16
                        return axis * (r * sin(a)) + V(0, 0, d - r * cos(a))
                    }, ink.opacity(fourth ? 1 : 0.65), width: fourth ? 1.8 : 1)
                }
            }
        }
        for (index, normal) in geometry.generators.enumerated() {
            let active = highlight?.mirrors.contains(index) == true
            let u = simd_normalize(simd_cross(normal, abs(normal.y) < 0.9 ? V(0, 1, 0) : V(1, 0, 0)))
            let v = simd_cross(normal, u)
            if fold.flat {
                guard active else { continue }
                // The three planes of {4,3,4} are x = 0, x = y, and y = z.
                let a = u * (size / simd_abs(u).max()), b = v * (size / simd_abs(v).max())
                let rect = [a + b, a - b, -a - b, b - a]
                pen.area(rect, color.opacity(0.08))
                pen.path(rect, color, width: 1.8, closed: true)
            } else {
                let ink = fold.honeycomb || highlight != nil ? GuidePen.faint : GuidePen.ink.opacity(0.7)
                pen.ring(.zero, u, v, size, active ? color : ink, width: active ? 2 : 1)
            }
        }

        var outline: [V] = []
        for edge in 0..<3 {
            let a = geometry.corners[edge], b = geometry.corners[(edge + 1) % 3]
            let side = (0...16).map { geometry.boundary(slerp(a, b, Double($0) / 16)) }
            pen.area([.zero] + side, .orange.opacity(0.12))
            pen.line(.zero, geometry.boundary(a), .orange.opacity(0.8))
            outline.append(contentsOf: side.dropLast())
        }
        pen.area(outline, .orange.opacity(0.38))
        pen.path(outline, .orange, width: 1.5, closed: true)
    }

    private static func drawPlateMirrors(_ geometry: CoxeterChamber, reach: Double, highlight: CoxeterAngle?, pen: GuidePen) {
        guard let highlight else { return }
        let fold = geometry.fold
        let color = highlight.color(in: pen.ctx.environment.colorScheme)
        for index in highlight.mirrors {
            if index < 2 {
                let ray = index == 0 ? V(0, 0, -1) : geometry.plateRay
                let end = ray * (fold.flat ? reach / simd_abs(ray).max() : reach)
                pen.line(-end, end, color, width: 2)
            } else if fold.flat {
                pen.line(V(-reach, 0, -Double(fold.m.axisX)), V(reach, 0, -Double(fold.m.axisX)), color, width: 2)
            } else {
                let d = Double(fold.m.axisX), r = abs(Double(fold.m.axisY))
                let angle = acos(min(1, r / d))
                pen.path((-24...24).map {
                    let a = angle * Double($0) / 24
                    return V(r * sin(a), 0, r * cos(a) - d)
                }, color, width: 2)
            }
        }
    }

    /// Project a circular sector in the normal section. Its apparent width
    /// changes with the camera, while the measured dihedral angle stays fixed.
    private static func drawAngleWedge(_ wedge: CoxeterChamber.Wedge, color: Color, pen: GuidePen) -> [CGPoint] {
        guard pen.scale > 0 else { return [] }
        let radius = min(29, pen.size.width * 0.2) / pen.scale
        let rim = (0...24).map { i in
            pen.pt(wedge.vertex + slerp(wedge.first, wedge.last, Double(i) / 24) * radius)
        }
        var sector = Path()
        sector.move(to: pen.pt(wedge.vertex))
        for point in rim { sector.addLine(to: point) }
        sector.closeSubpath()
        let background: Color = pen.ctx.environment.colorScheme == .dark ? .black : .white
        pen.ctx.fill(sector, with: .color(background.opacity(0.82)))
        pen.ctx.fill(sector, with: .color(color.opacity(0.46)))
        pen.ctx.stroke(sector, with: .color(background.opacity(0.9)), style: StrokeStyle(lineWidth: 4, lineJoin: .round))
        pen.ctx.stroke(sector, with: .color(color), style: StrokeStyle(lineWidth: 1.8, lineJoin: .round))
        return rim
    }

    /// Attach labels to the projected intersections, clear of the wedge
    /// and the arrow between the two point markers as the camera turns.
    private static func drawAngleLabels(_ geometry: CoxeterChamber, highlight: CoxeterAngle?,
                                        start: V, end: V, pen: GuidePen) {
        let ctx = pen.ctx
        let bounds = CGRect(origin: .zero, size: pen.size).insetBy(dx: 2, dy: 2)
        let anchors = CoxeterAngle.allCases.compactMap { link in
            geometry.junction(link).map { (link, pen.pt($0)) }
        }
        let centre = pen.pt(.zero)
        var occupied = (0...12).map { pen.pt(mix(start, end, Double($0) / 12)) }
        for (link, anchor) in anchors where highlight == nil || highlight == link {
            let color = link.color(in: ctx.environment.colorScheme)
            var label = link.letter
            if highlight == link, let wedge = geometry.wedge(link) {
                occupied += drawAngleWedge(wedge, color: color, pen: pen)
                if pen.size.width >= 150 {
                    let degrees = wedge.radians * 180 / .pi
                    label += " " + degrees.formatted(.number.precision(.fractionLength(0...1))) + "°"
                }
            }
            let text = ctx.resolve(Text(label).font(.system(size: 11, weight: .bold)).foregroundColor(color))
            let halfWidth = max(8, text.measure(in: pen.size).width / 2 + 4)
            let angle = atan2(anchor.y - centre.y, anchor.x - centre.x)
            let outward = anchor == centre ? Double.pi * 0.7 : angle
            func placement(gap: CGFloat) -> CGRect? {
                for offset in [0.0, 0.7, -0.7, 1.4, -1.4, 2.1, -2.1, Double.pi] {
                    let x = anchor.x + (gap + halfWidth) * cos(outward + offset)
                    let y = anchor.y + (gap + 8) * sin(outward + offset)
                    let rect = CGRect(x: x - halfWidth, y: y - 8, width: 2 * halfWidth, height: 16)
                    let clearance = rect.insetBy(dx: -9, dy: -9)
                    guard bounds.contains(rect), occupied.allSatisfy({ !clearance.contains($0) }),
                          anchors.allSatisfy({ !clearance.contains($0.1) }) else { continue }
                    return rect
                }
                return nil
            }
            // A wider degree label may need a longer leader to clear the rim.
            guard let rect = placement(gap: highlight == link ? 24 : 16) ?? placement(gap: 40) else { continue }
            let point = CGPoint(x: rect.midX, y: rect.midY)
            occupied.append(point)
            var leader = Path()
            leader.move(to: anchor)
            leader.addLine(to: point)
            ctx.stroke(leader, with: .color(color), lineWidth: 1.2)
            let badge = Path(roundedRect: rect, cornerRadius: 8)
            ctx.fill(badge, with: .color(ctx.environment.colorScheme == .dark ? .black : .white))
            ctx.fill(badge, with: .color(color.opacity(0.12)))
            ctx.stroke(badge, with: .color(color), lineWidth: 1.2)
            ctx.draw(text, at: point)
        }
    }

    /// The cached tiling is normalized to unit Size. Both the image and probe
    /// use the same world scale, even as the plate turns.
    private static func drawCoxeterPlane(_ fold: CoxeterFold, reach: Double, tiling: CGImage?, chamber: CGImage?,
                                         pen: inout GuidePen) {
        let origin = pen.pt(.zero)
        let ex = pen.pt(V(1, 0, 0)), ey = pen.pt(V(0, 0, 1))
        var layer = pen.ctx
        // Image rows run downwards, opposite the local y axis.
        layer.concatenate(CGAffineTransform(a: ex.x - origin.x, b: ex.y - origin.y,
                                            c: ey.x - origin.x, d: ey.y - origin.y,
                                            tx: origin.x, ty: origin.y))
        let rect = CGRect(x: -reach, y: -reach, width: reach * 2, height: reach * 2)
        if let tiling {
            var image = layer.resolve(Image(decorative: tiling, scale: 1).renderingMode(.template))
            image.shading = .color(.primary.opacity(0.32))
            layer.draw(image, in: rect)
        }
        if let chamber {
            var image = layer.resolve(Image(decorative: chamber, scale: 1).renderingMode(.template))
            image.shading = .color(.orange.opacity(0.9))
            layer.draw(image, in: rect)
        }
        if fold.flat {
            pen.path([V(-reach, 0, reach), V(reach, 0, reach), V(reach, 0, -reach), V(-reach, 0, -reach)],
                     GuidePen.ink, closed: true)
        } else {
            pen.ring(.zero, V(1, 0, 0), V(0, 0, 1), reach, GuidePen.ink)
        }
    }
}
