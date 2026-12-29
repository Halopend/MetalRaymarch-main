import SwiftUI
import simd

/// What the two kinds of pictures share: the followed point, and the lines drawn over them.
struct StepInk {
    var context: GraphicsContext
    static let box = FormulaStepKind.box.tint, ball = FormulaStepKind.ball.tint, point = FormulaStepKind.pointTint, edge = Color(red: 0.05, green: 0.05, blue: 0.06)

    /// How much a place was magnified, as in FormulaStepsShader.pictures.
    static func tint(_ w: Double) -> Color {
        let k = log2(max(w, 1)), e = exp(-1.2 * k)
        func part(_ turn: Double, _ still: Double) -> Double { let x = 0.5 + 0.5 * cos(6.2832 * (0.085 * k + turn) + 0.6); return pow(max(x + (still - x) * e, 0), 1 / 1.5) }
        return Color(red: part(0.02, 0.80), green: part(0.17, 0.72), blue: part(0.36, 0.62))
    }

    func line(_ points: [CGPoint?], _ color: Color, _ width: CGFloat, closed: Bool = false, dash: [CGFloat] = []) {
        let all = points.compactMap { $0 }; guard all.count == points.count, all.count > 1 else { return }
        context.stroke(Path { $0.addLines(all); if closed { $0.closeSubpath() } }, with: .color(color), style: StrokeStyle(lineWidth: width, lineJoin: .round, dash: dash))
    }
    func dot(_ p: CGPoint, _ r: CGFloat, _ color: Color) {
        let ring = Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r)); context.fill(ring, with: .color(color)); context.stroke(ring, with: .color(Self.edge), lineWidth: 1.5)
    }
    func circle(_ p: CGPoint, _ r: CGFloat, _ color: Color, _ width: CGFloat) { context.stroke(Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r)), with: .color(color), lineWidth: width) }
    func text(_ s: String, _ p: CGPoint, _ color: Color, anchor: UnitPoint = .leading) {
        // A dark rim all round, so that it reads on any colour.
        let rim = context.resolve(Text(s).font(.caption).foregroundStyle(Self.edge))
        for k in 0..<8 { let a = Double(k) / 4 * .pi; context.draw(rim, at: CGPoint(x: p.x + 1.4 * cos(a), y: p.y + 1.4 * sin(a)), anchor: anchor) }
        context.draw(Text(s).font(.caption).foregroundStyle(color), at: p, anchor: anchor)
    }
    /// The followed point: where it began, the last few places it went through, and how much the space around it was magnified.
    func trail(_ steps: SteppedFormula, _ from: SIMD3<Double>, _ position: Double, _ at: (SIMD3<Double>) -> CGPoint?) {
        let now = steps.point(from, after: position), whole = Int(position.rounded(.up)) - 1, before = (max(0, whole - 2)...max(whole, 0)).map { at(steps.point(from, after: Double($0)).place) }
        line((before + [at(now.place)]).filter { $0 != nil }, Self.point.opacity(0.7), 1.5, dash: [4, 4])
        if let p = at(from) { circle(p, 5, Self.point, 2) }
        guard let p = at(now.place) else { return }
        dot(p, 6, Self.point); if now.magnified > 1.05 { let w = now.magnified; text("×\(w < 1e4 ? w.formatted(.number.precision(.fractionLength(w < 100 ? 1 : 0))) : w.formatted(.number.notation(.scientific).precision(.fractionLength(0))))", CGPoint(x: p.x + 11, y: p.y), Self.point) }
    }
}

/// What is held or could be: walls of the box, by axis and side, or the sphere.
enum StepGrip: Equatable {
    struct Wall: Equatable { let axis: Int, isHigh: Bool }
    case walls([Wall]), ball
    func holds(_ axis: Int, _ isHigh: Bool) -> Bool { if case .walls(let w) = self { w.contains(Wall(axis: axis, isHigh: isHigh)) } else { false } }
}

/// The shape from outside. A drag turns it, or moves a wall of the box or the sphere. A tap picks the point to follow.
struct StepSolidView: View {
    let steps: SteppedFormula, room: Double, showsFolds: Bool, write: ([Int: Double]) -> Void
    @Bindable private var mode = FormulaStepsMode.shared
    @State private var camera = StepCamera()
    @State private var grip: StepGrip?
    @State private var start: (camera: StepCamera, wall: Double)?
    @State private var zoomFrom: Double?
    #if os(macOS)
    @State private var wheel: Any?
    #endif

    init(steps: SteppedFormula, room: Double, showsFolds: Bool, write: @escaping ([Int: Double]) -> Void) { self.steps = steps; self.room = room; self.showsFolds = showsFolds; self.write = write }

    /// Puts a place in the formula's space onto the picture.
    private struct Lens {
        let eye: (at: SIMD3<Double>, right: SIMD3<Double>, up: SIMD3<Double>, back: SIMD3<Double>), size: CGSize, room: Double
        var focus: Double { size.height / 2 / StepCamera.lens }
        func depth(_ v: SIMD3<Double>) -> Double { -simd_dot(v - eye.at, eye.back) }
        func at(_ v: SIMD3<Double>) -> CGPoint? {
            let d = depth(v); guard d > 0.03 * room, d.isFinite else { return nil }
            let e = v - eye.at; return CGPoint(x: size.width / 2 + simd_dot(e, eye.right) * focus / d, y: size.height / 2 - simd_dot(e, eye.up) * focus / d)
        }
        func ray(_ p: CGPoint) -> SIMD3<Double> { simd_normalize((p.x - size.width / 2) / focus * eye.right - (p.y - size.height / 2) / focus * eye.up - eye.back) }
        /// The outline of a sphere around the middle, and the sphere of an outline.
        func outline(_ r: Double) -> Double? { let d = simd_length(eye.at); return d > 1.02 * r ? focus * r / (d * d - r * r).squareRoot() : nil }
        func radius(_ outline: Double) -> Double { simd_length(eye.at) * outline / (focus * focus + outline * outline).squareRoot() }
    }
    private func handles() -> [(wall: StepGrip.Wall, at: SIMD3<Double>)] {
        guard steps.ballInSight != nil else { return [] }
        let middle = SIMD3((0..<3).map { (steps.wall($0, false) + steps.wall($0, true)) / 2 })
        return (0..<3).flatMap { k in [false, true].map { high in var v = middle; v[k] = steps.wall(k, high); return (StepGrip.Wall(axis: k, isHigh: high), v) } }
    }

    var body: some View {
        GeometryReader { box in
            let lens = Lens(eye: camera.eye(room), size: box.size, room: room)
            TimelineView(.animation(paused: !mode.isPlaying)) { _ in
                let position = min(mode.livePosition, Double(steps.count))
                ZStack {
                    if showsFolds { Color(red: 0.08, green: 0.086, blue: 0.11) } else {
                        StepPicture(look: StepLook(steps: steps, position: position, seed: mode.seed, room: room, view: .solid(camera), size: .zero), isMoving: mode.isPlaying || start != nil || zoomFrom != nil)
                    }
                    Canvas { context, _ in draw(StepInk(context: context), lens, position) }
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 2).onChanged { drag(lens, $0) }.onEnded { _ in start = nil; grip = nil })
            .simultaneousGesture(SpatialTapGesture().onEnded { pick(lens, $0.location) })
            .simultaneousGesture(MagnifyGesture().onChanged { zoom(to: (zoomFrom ?? camera.far) / $0.magnification, from: zoomFrom ?? camera.far) }.onEnded { _ in zoomFrom = nil })
            #if os(macOS)
            .onHover { isOver in
                if let wheel { NSEvent.removeMonitor(wheel) }
                wheel = isOver ? NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in
                    // As fast as in a browser. A wheel counts lines, a trackpad points.
                    let speed = event.hasPreciseScrollingDeltas ? 0.0012 : 0.048
                    camera.far = min(max(camera.far * exp(-speed * event.scrollingDeltaY), 1.5), 40); return nil
                } : nil
            }
            .onDisappear { if let wheel { NSEvent.removeMonitor(wheel) }; wheel = nil }
            #endif
        }
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .environment(\.layoutDirection, .leftToRight)
        .accessibilityElement()
        .accessibilityLabel("The Shape so Far")
        .accessibilityHint("Drag to turn it, pinch or scroll to come closer, tap to pick a point to follow.")
    }

    private func zoom(to far: Double, from: Double) { zoomFrom = from; camera.far = min(max(far, 1.5), 40) }

    private func drag(_ lens: Lens, _ drag: DragGesture.Value) {
        if start == nil {
            grip = grip(lens, drag.startLocation)
            var wall = 0.0; if case .walls(let w)? = grip { wall = steps.wall(w[0].axis, w[0].isHigh) }
            start = (camera, wall)
        }
        guard let start else { return }
        switch grip {
        case .ball?: write(steps.moved(ball: lens.radius(hypot(drag.location.x - lens.size.width / 2, drag.location.y - lens.size.height / 2))))
        case .walls(let w)?:
            // As far along its axis as the pointer went along that axis in the picture.
            guard var from = handles().first(where: { $0.wall == w[0] })?.at else { return }
            let k = w[0].axis; from[k] = start.wall; var next = from; next[k] += 0.05 * room
            guard let a = lens.at(from), let b = lens.at(next) else { return }
            let x = (b.x - a.x) / (0.05 * room), y = (b.y - a.y) / (0.05 * room), l = x * x + y * y; guard l > 1 else { return }
            write(steps.moved(wall: k, w[0].isHigh, to: start.wall + (drag.translation.width * x + drag.translation.height * y) / l))
        case nil:
            camera.yaw = start.camera.yaw - 0.008 * drag.translation.width; camera.pitch = min(max(start.camera.pitch + 0.008 * drag.translation.height, -1.5), 1.5)
        }
    }
    private func grip(_ lens: Lens, _ p: CGPoint) -> StepGrip? {
        #if os(macOS)
        let near = 12.0
        #else
        let near = 24.0
        #endif
        let walls = handles().compactMap { h in lens.at(h.at).map { (h.wall, hypot($0.x - p.x, $0.y - p.y)) } }
        if let best = walls.min(by: { $0.1 < $1.1 }), best.1 < near { return .walls([best.0]) }
        if let r = steps.ballInSight, let o = lens.outline(r), abs(hypot(p.x - lens.size.width / 2, p.y - lens.size.height / 2) - o) < near * 0.7 { return .ball }
        return nil
    }
    /// Follows a ray to the shape, on this side.
    private func pick(_ lens: Lens, _ p: CGPoint) {
        guard grip(lens, p) == nil else { return }
        let ray = lens.ray(p), position = mode.position, i = 1 / (ray + SIMD3(repeating: 1e-9)), a = (-room - lens.eye.at) * i, b = (room - lens.eye.at) * i
        var t = max(simd_min(a, b).max(), 0.01 * room); let end = simd_max(a, b).min()
        for _ in 0..<300 where t < end {
            let v = lens.eye.at + t * ray, d = steps.distance(steps.point(v, after: position), after: position, seed: mode.seed)
            if d < 0.003 * room { mode.point = v; return }
            t += 0.6 * d
        }
    }

    private func draw(_ ink: StepInk, _ lens: Lens, _ position: Double) {
        let kind = steps.kind(steps.shown(at: position)), isLoud = showsFolds || grip != nil
        if showsFolds { folds(ink, lens, position) }
        if steps.ballInSight != nil {
            let (low, high) = steps.walls, isLit = kind == .box || isLoud, color = StepInk.box.opacity(isLit ? 0.95 : 0.45)
            for k in 0..<3 {
                let i = (k + 1) % 3, j = (k + 2) % 3
                for a in [low[i], high[i]] { for b in [low[j], high[j]] { var v = low, w = high; v[i] = a; w[i] = a; v[j] = b; w[j] = b; ink.line([lens.at(v), lens.at(w)], color, isLit ? 2 : 1) } }
            }
        }
        let isBall = kind == .ball || kind == .power || isLoud
        for r in steps.ballsInSight {
            for (i, j) in [(0, 1), (0, 2), (1, 2)] { ink.line((0..<72).map { let a = Double($0) / 36 * .pi; var v = SIMD3<Double>.zero; v[i] = r * cos(a); v[j] = r * sin(a); return lens.at(v) }, StepInk.ball.opacity(isBall ? 0.7 : 0.3), 1, closed: true) }
        }
        if let r = steps.ballInSight, let o = lens.outline(r) {
            let c = CGPoint(x: lens.size.width / 2, y: lens.size.height / 2), isHeld = grip == .ball
            ink.circle(c, o, StepInk.ball, isHeld ? 4 : 2); ink.dot(CGPoint(x: c.x + o * 0.7071, y: c.y - o * 0.7071), isHeld ? 8 : 6, StepInk.ball)
        }
        ink.trail(steps, mode.point, position, lens.at)
        for h in handles() { if let p = lens.at(h.at) { ink.dot(p, grip?.holds(h.wall.axis, h.wall.isHigh) == true ? 8 : 6, StepInk.box) } }
    }
    /// No shape, only an even grid of points on their way through the steps.
    private func folds(_ ink: StepInk, _ lens: Lens, _ position: Double) {
        let n = 11, half = 0.85 * room, middle = simd_length(lens.eye.at); var all: [(at: CGPoint, far: Double, w: Double)] = []
        for i in 0..<n * n * n {
            let cell = SIMD3<Double>(Double(i % n), Double(i / n % n), Double(i / n / n)), v: SIMD3<Double> = cell / Double(n - 1) * 2 - 1
            let to = steps.point(v * half, after: position)
            if let p = lens.at(to.place), p.x > -9, p.y > -9, p.x < lens.size.width + 9, p.y < lens.size.height + 9 { all.append((p, lens.depth(to.place), to.magnified)) }
        }
        for (p, d, w) in all.sorted(by: { $0.far > $1.far }) {
            let s = middle / d, r = min(max(2.2 * s, 0.8), 6); ink.context.fill(Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r)), with: .color(StepInk.tint(w).opacity(min(max(0.75 * s * s, 0.12), 1))))
        }
    }
}

/// A flat cut through the followed point, with the full size of the box and the sphere.
struct StepCutView: View {
    let steps: SteppedFormula, room: Double, cut: Int, write: ([Int: Double]) -> Void
    @Bindable private var mode = FormulaStepsMode.shared
    @State private var grip: StepGrip?
    @State private var isDragging = false

    init(steps: SteppedFormula, room: Double, cut: Int, write: @escaping ([Int: Double]) -> Void) { self.steps = steps; self.room = room; self.cut = cut; self.write = write }

    private var axes: (Int, Int) { (StepLook.cuts[cut].x, StepLook.cuts[cut].y) }

    var body: some View {
        GeometryReader { box in
            let side = box.size.width, unit = side / 2 / (StepLook.wide * room)
            TimelineView(.animation(paused: !mode.isPlaying)) { _ in
                let position = min(mode.livePosition, Double(steps.count))
                ZStack {
                    StepPicture(look: StepLook(steps: steps, position: position, seed: mode.seed, room: room, view: .cut(cut, through: mode.point), size: .zero), isMoving: mode.isPlaying)
                    Canvas { context, size in draw(StepInk(context: context), size, unit, position) }
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                func at(_ p: CGPoint) -> SIMD2<Double> { SIMD2((p.x - side / 2) / unit, (box.size.height / 2 - p.y) / unit) }
                let v = at(drag.location)
                if !isDragging { isDragging = true; grip = grip(v, unit) }
                switch grip {
                case .ball?: write(steps.moved(ball: simd_length(v)))
                case .walls(let walls)?: for w in walls { write(steps.moved(wall: w.axis, w.isHigh, to: w.axis == axes.0 ? v.x : v.y)) }
                case nil: mode.point[axes.0] = v.x; mode.point[axes.1] = v.y
                }
            }.onEnded { _ in isDragging = false; grip = nil })
        }
        .aspectRatio(1, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .environment(\.layoutDirection, .leftToRight)
        .accessibilityElement()
        .accessibilityLabel(Self.name(cut))
        .accessibilityHint("Drag the edges of the box and the sphere, or tap to pick a point to follow.")
    }
    static func name(_ cut: Int) -> String { [String(localized: "Cut across X and Y"), String(localized: "Cut across X and Z"), String(localized: "Cut across Y and Z")][cut] }

    private func grip(_ v: SIMD2<Double>, _ unit: Double) -> StepGrip? {
        guard let r = steps.ballInSight else { return nil }
        #if os(macOS)
        let near = 9 / unit
        #else
        let near = 20 / unit
        #endif
        let (a, b) = axes, A = [steps.wall(a, false), steps.wall(a, true)], B = [steps.wall(b, false), steps.wall(b, true)]
        func side(_ x: Double, _ w: [Double], _ y: Double, _ other: [Double], _ axis: Int) -> StepGrip.Wall? {
            guard y > other.min()! - near, y < other.max()! + near else { return nil }
            let isHigh = abs(x - w[1]) <= abs(x - w[0]); return abs(x - w[isHigh ? 1 : 0]) < near ? .init(axis: axis, isHigh: isHigh) : nil
        }
        let walls = [side(v.x, A, v.y, B, a), side(v.y, B, v.x, A, b)].compactMap { $0 }
        if walls.count == 2 { return .walls(walls) }
        // Where a wall and the sphere are both within reach, the nearer one.
        let toBall = abs(simd_length(v) - r), toWall = walls.map { abs((($0.axis == a) ? v.x : v.y) - steps.wall($0.axis, $0.isHigh)) }.min() ?? .infinity
        if toBall < min(near, toWall) { return .ball }
        return walls.isEmpty ? nil : .walls(walls)
    }

    private func draw(_ ink: StepInk, _ size: CGSize, _ unit: Double, _ position: Double) {
        let (a, b) = axes, middle = CGPoint(x: size.width / 2, y: size.height / 2), kind = steps.kind(steps.shown(at: position))
        func at(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: middle.x + x * unit, y: middle.y - y * unit) }
        if steps.ballInSight != nil {
            let (low, high) = steps.walls, l = low[a], r = high[a], d = low[b], u = high[b], far = 4 * room
            ink.line([at(l, d), at(r, d), at(r, u), at(l, u)], StepInk.box, 2, closed: true)
            // The mirrors go on past the corners of the box.
            if kind == .box { for x in [l, r] { ink.line([at(x, -far), at(x, far)], StepInk.box.opacity(0.45), 1, dash: [5, 5]) }; for y in [d, u] { ink.line([at(-far, y), at(far, y)], StepInk.box.opacity(0.45), 1, dash: [5, 5]) } }
            for x in [false, true] { for y in [false, true] {
                let p = at(steps.wall(a, x), steps.wall(b, y)), s = grip?.holds(a, x) == true && grip?.holds(b, y) == true ? 6.0 : 4, square = Path(CGRect(x: p.x - s, y: p.y - s, width: 2 * s, height: 2 * s))
                ink.context.fill(square, with: .color(StepInk.box)); ink.context.stroke(square, with: .color(StepInk.edge), lineWidth: 1.5)
            } }
        }
        if kind == .mirror, steps.lead == 0 { for (x, y) in [(0, room), (room, 0), (room, room), (room, -room)] as [(Double, Double)] { ink.line([at(-2 * x, -2 * y), at(2 * x, 2 * y)], StepInk.box.opacity(0.6), 1, dash: [5, 5]) } }
        for r in steps.ballsInSight { ink.circle(middle, r * unit, StepInk.ball.opacity(r == steps.ball || kind == .power ? 1 : 0.45), r == steps.ball ? (grip == .ball ? 4 : 2) : 1.2) }
        ink.trail(steps, mode.point, position) { at($0[a], $0[b]) }
        ink.text("XYZ".map(String.init)[a] + " →", CGPoint(x: size.width - 8, y: size.height - 12), .white.opacity(0.85), anchor: .trailing); ink.text("↑ " + "XYZ".map(String.init)[b], CGPoint(x: 8, y: 12), .white.opacity(0.85))
    }
}
