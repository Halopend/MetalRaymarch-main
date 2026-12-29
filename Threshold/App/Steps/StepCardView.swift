import SwiftUI
import simd

extension String {
    /// A line of `StepMath` with raised text, and the colours of the point and of the scene's numbers.
    func math(_ tint: Color) -> AttributedString {
        var all = AttributedString(), level = 0, color: Color?, part = ""
        func close() {
            guard !part.isEmpty else { return }
            var run = AttributedString(part); part = ""; if level > 0 { run.baselineOffset = 4; run.font = .caption2 }; if let color { run.foregroundColor = color }
            all += run
        }
        for c in self {
            switch String(c) {
            case "⟨": close(); level += 1
            case "⟩": close(); level -= 1
            case StepMath.point: close(); color = FormulaStepKind.pointTint
            case StepMath.scene: close(); color = tint
            case StepMath.plain: close(); color = nil
            default: part.append(c)
            }
        }
        close(); return all
    }
}

/// The scene's own transformations, every step of a pass, and the starting shape, each with the followed point as it last went through it.
struct StepCards: View {
    let cache: ControlStateStore, steps: SteppedFormula
    private var mode: FormulaStepsMode { .shared }

    var body: some View {
        let position = min(mode.position, Double(steps.count)), n = steps.kinds.count, shown = steps.shown(at: position), now = steps.point(mode.point, after: position)
        VStack(alignment: .leading, spacing: 12) {
            Text("Each card has the math of its step, first in letters, then with the numbers of now. p is the followed point, p₀ is where it began, and w is how much the space around it has been magnified. A dash means after the step. d is the distance to the shape: below 0 is solid.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ForEach(Array(steps.before.ops.enumerated()), id: \.element.id) { k, op in
                let before = steps.point(mode.point, beforeOwn: k, shown: shown), isOn = steps.transformation(shown)?.id == op.id
                TransformMathCards(op: op, arriving: before.place, start: before.start, isOn: isOn, isAlone: true) { fields in
                    _ = cache.updateSpaceWarpOp(id: op.id) { step in for (field, value) in fields { step[field] = value } }
                }
            }
            ForEach(0..<n, id: \.self) { k in
                let before = steps.point(mode.point, before: k, shown: shown)
                ForEach(steps.cards(steps.kinds[k], before: before)) { StepCardView(cache: cache, card: $0, point: before, isOn: steps.inPass(shown) == k) }
            }
            StepCardView(cache: cache, card: steps.startCard(now, after: position, seed: mode.seed), point: now, isOn: shown == nil, says: steps.landing(now, after: position, seed: mode.seed))
        }
    }
}

extension SteppedFormula {
    /// The followed point as it last went into step `k` of a pass, or first will.
    func point(_ from: SIMD3<Double>, before k: Int, shown: Int?) -> Point {
        let n = kinds.count, last = shown.map { $0 - lead }.map { $0 - ($0 - k + n) % n } ?? k
        return point(from, after: Double(lead + (last >= 0 ? last : k)))
    }
    /// The same for one of the scene's own transformations, with the point that one would add.
    func point(_ from: SIMD3<Double>, beforeOwn k: Int, shown: Int?) -> (place: SIMD3<Double>, start: SIMD3<Double>) {
        let all = before.steps.indices.filter { before.steps[$0].op == k }; guard let first = all.first else { return (from, from) }
        let i = all.last { $0 <= shown ?? -1 } ?? first, z = point(from, after: Double(i))
        return (z.place, before.begun(i, z).place)
    }
    func landing(_ z: Point, after position: Double, seed: FormulaSeed) -> String {
        distance(z, after: position, seed: seed) < 0 ? String(localized: "The followed point has landed inside: solid.") : z.isDone ? String(localized: "The followed point got away: empty.") : String(localized: "The followed point has landed outside: empty.")
    }
}

/// The graphs and math of one transformation, for the values it has now, with the point as it comes from the ones before.
struct TransformMathCards: View {
    let op: SpaceWarpOpValue, arriving: SIMD3<Double>, start: SIMD3<Double>
    var isOn = false
    /// Whether nothing else beside this says what the transformation is, also when it has no graph.
    var isAlone = false
    let write: ([SpaceWarpField: Float]) -> Void

    var body: some View {
        let cards = op.mathCards(arriving, start: start)
        ForEach(cards) { math in
            StepCardView(cache: nil, card: math.card, point: math.point, isOn: isOn, write: { values in
                write(Dictionary(uniqueKeysWithValues: values.compactMap { i, x -> (SpaceWarpField, Float)? in
                    guard let field = math.fields[i], x.isFinite else { return nil }
                    // A value that was typed past its range stays reachable.
                    let range = op.kind.range(for: field), now = op[field]
                    return (field, min(max(Float(x), min(range.lowerBound, now)), max(range.upperBound, now)))
                }))
            })
        }
        if cards.isEmpty, isAlone { plain }
    }

    /// For those that fit no small graph: where the point goes.
    private var plain: some View {
        let tint = SteppedFormula.ownTint, to = op.moved(arriving, start: start)
        func text(_ p: SIMD3<Double>) -> String { "(" + (0..<3).map { p[$0].formatted(.number.precision(.fractionLength(2))) }.joined(separator: ", ") + ")" }
        return VStack(alignment: .leading, spacing: 8) {
            Label(op.kind.displayName, systemImage: op.kind.icon).font(.headline)
            Text(op.displayTagline).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Text(verbatim: "p = \(text(arriving))\np′ = \(text(to))").font(.callout.monospacedDigit()).foregroundStyle(FormulaStepKind.pointTint)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white.opacity(isOn ? 0.05 : 0))
        .overlay(alignment: .top) { tint.frame(height: 3) }
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(isOn ? tint : Color.white.opacity(0.14)))
    }
}

/// One step: its graph, and beside it the math, the numbers and what it does.
struct StepCardView: View {
    let cache: ControlStateStore?, card: StepCard, point: SteppedFormula.Point, isOn: Bool
    var says: String?
    /// For a card whose numbers are not the formula's. Their sliders are elsewhere, so it has no fields.
    var write: (([Int: Double]) -> Void)?
    /// Too narrow for the math beside the graph, as on a phone. It goes below it.
    @State private var isNarrow = false
    private var tint: Color { card.kind?.tint ?? FormulaStepKind.startTint }

    var body: some View {
        let layout = isNarrow ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10)) : AnyLayout(HStackLayout(alignment: .top, spacing: 14))
        VStack(alignment: .leading, spacing: 8) {
            Text(card.title).font(.headline)
            layout {
                StepGraph(graph: card.graph, tint: tint) { values in if let write { write(values) } else if let cache { for (i, value) in values { cache.setFormulaValue(i, value) } } }.frame(width: 150, height: 150)
                VStack(alignment: .leading, spacing: 8) {
                    math
                    if let cache, write == nil { ForEach(card.numbers, id: \.self) { StepField(cache: cache, index: $0) } }
                    ForEach([card.note, card.sums.note, says].compactMap { $0 }, id: \.self) { Text($0).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(12)
        .onGeometryChange(for: Bool.self) { $0.size.width < 370 } action: { isNarrow = $0 }
        .background(Color.white.opacity(isOn ? 0.05 : 0))
        .background(Color(red: 0.047, green: 0.05, blue: 0.063))
        .overlay(alignment: .top) { tint.frame(height: 3) }
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(isOn ? tint : Color.white.opacity(0.14)))
        // The graphs are drawn in light ink, wherever the card stands.
        .environment(\.colorScheme, .dark)
    }

    private var math: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 6, verticalSpacing: 3) {
            ForEach(card.sums.lines(point)) { line in
                let isKnown = StepMath.unmarked(line.numbers) != line.value
                row(line.name.pointed, line.letters)
                if isKnown { row("", line.numbers) }
                row("", line.value.pointed).padding(.bottom, 5)
            }
        }
        .font(.callout.monospacedDigit())
        .foregroundStyle(.secondary)
    }
    private func row(_ name: String, _ text: String) -> some View {
        GridRow { Text(name.math(tint)); Text(verbatim: "="); Text(text.math(tint)).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading) }
    }
}
private extension String { var pointed: String { isEmpty ? "" : StepMath.point + self + StepMath.plain } }

/// One of the scene's numbers, to type.
private struct StepField: View {
    let cache: ControlStateStore, index: Int
    private var node: ParameterNode? { ParameterNodeRegistry.shared.formulaBatch(for: cache.fractalType).nodeByFormulaIndex[index] }
    private var isScale: Bool { cache.fractalType == .mandelbox && index == 3 }

    var body: some View {
        if isScale || node?.kind == .scalar {
            let value = Binding(get: { Double(isScale ? cache.fractalScale : node?.readValue(cache) ?? 0) }, set: { cache.setFormulaValue(index, $0) }), name = (isScale ? "Scale" : node?.name ?? "").localizedDisplay
            HStack {
                Text(name).foregroundStyle(.secondary)
                Spacer(minLength: 8)
                TextField(name, value: value, format: .number.precision(.fractionLength(0...3)).grouping(.never))
                    .textFieldStyle(.plain).multilineTextAlignment(.trailing).monospacedDigit().frame(width: 76).labelsHidden()
                    .padding(.bottom, 2).overlay(alignment: .bottom) { Rectangle().fill(.white.opacity(0.3)).frame(height: 1) }
                    #if !os(macOS)
                    .keyboardType(.numbersAndPunctuation)
                    #endif
            }
            .font(.callout)
        }
    }
}

/// A small graph with handles that can be dragged.
struct StepGraph: View {
    let graph: StepCard.Graph, tint: Color
    let write: ([Int: Double]) -> Void
    /// The handle that is held, and how large the graph was then: it must not grow away under the hand.
    @State private var held: (knob: Int, range: Double)?

    private var knobs: [StepCard.Knob] {
        switch graph {
        case .curve(_, _, _, let knobs, _): knobs
        case .arrow(_, _, _, let knob), .cut(_, _, let knob, _): knob.map { [$0] } ?? []
        case .dial: []
        }
    }
    /// From the graph's own lengths to the view's, and back.
    private struct Frame {
        let size: CGSize, range: Double, low: Double
        init(_ graph: StepCard.Graph, _ size: CGSize, held: Double?) {
            self.size = size
            var isHalf = false, r = 1.0
            switch graph {
            case .curve(let range, let half, _, _, _): r = range; isHalf = half
            case .arrow(let range, _, _, _), .cut(let range, _, _, _): r = range
            case .dial: r = 1.25
            }
            range = held ?? r; low = isHalf ? 0 : -range
        }
        func at(_ v: SIMD2<Double>) -> CGPoint { CGPoint(x: (v.x - low) / (range - low) * size.width, y: (1 - (v.y - low) / (range - low)) * size.height) }
        func from(_ p: CGPoint) -> SIMD2<Double> { SIMD2(low + p.x / size.width * (range - low), low + (1 - p.y / size.height) * (range - low)) }
        /// Kept in sight at the edge.
        func inside(_ v: SIMD2<Double>, _ r: CGFloat) -> CGPoint { let p = at(v); func keep(_ x: CGFloat, _ end: CGFloat) -> CGFloat { x.isFinite ? min(max(x, r), end - r) : end - r }; return CGPoint(x: keep(p.x, size.width), y: keep(p.y, size.height)) }
    }

    var body: some View {
        GeometryReader { box in
            let frame = Frame(graph, box.size, held: held?.range)
            Canvas { context, _ in draw(StepInk(context: context), frame) }
                .contentShape(Rectangle())
                // A page scrolls from anywhere but a handle.
                .overlay {
                    ForEach(Array(knobs.enumerated()), id: \.offset) { i, knob in
                        Circle().fill(tint).stroke(StepInk.edge, lineWidth: 2).frame(width: held?.knob == i ? 19 : 15, height: held?.knob == i ? 19 : 15)
                            .frame(width: 36, height: 36).contentShape(Circle())
                            .position(frame.inside(knob.at, 9))
                            .highPriorityGesture(DragGesture(minimumDistance: 1, coordinateSpace: .named("graph")).onChanged { held = held ?? (i, frame.range); write(knob.write(frame.from($0.location))) }.onEnded { _ in held = nil })
                            .accessibilityHidden(true)   // the fields beside it do the same
                    }
                }
                .coordinateSpace(.named("graph"))
        }
        .background(Color(red: 0.08, green: 0.086, blue: 0.1))
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .environment(\.layoutDirection, .leftToRight)
    }

    private func draw(_ ink: StepInk, _ f: Frame) {
        let grey = Color.white.opacity(0.35), point = FormulaStepKind.pointTint, low = f.low, high = f.range
        func line(_ points: [SIMD2<Double>], _ color: Color, _ width: CGFloat = 1, dash: [CGFloat] = []) { ink.line(points.map(f.at), color, width, dash: dash) }
        func names(_ up: String, _ over: String) { ink.text(up, CGPoint(x: 6, y: 11), .secondary); ink.text(over, CGPoint(x: f.size.width - 6, y: f.size.height - 11), .secondary, anchor: .trailing) }
        func arrow(_ a: SIMD2<Double>, _ b: SIMD2<Double>, _ color: Color) { line([a, b], color, 2.5) }
        if case .dial = graph {} else {
            var step = 1.0; while high / step > 6 { step *= 2 }
            for i in Int((low / step).rounded(.up))...Int(high / step) { let v = Double(i) * step; for ends in [[SIMD2(v, low), SIMD2(v, high)], [SIMD2(low, v), SIMD2(high, v)]] { line(ends, .white.opacity(i == 0 ? 0.25 : 0.07)) } }
        }
        switch graph {
        case .curve(_, let isHalf, let input, let knobs, let to):
            if knobs.count == 2 { let a = f.at(knobs[0].at).x, b = f.at(knobs[1].at).x; ink.context.fill(Path(CGRect(x: min(a, b), y: 0, width: abs(b - a), height: f.size.height)), with: .color(tint.opacity(0.08))) }
            line([SIMD2(low, low), SIMD2(high, high)], grey, dash: [4, 4])
            // A jump is a gap, not a steep line.
            let n = 240, step = (high - low) / Double(n); var run: [SIMD2<Double>] = []
            for i in 0...n {
                let x = low + Double(i) * step, y = to(x)
                run.append(SIMD2(x, min(max(y, -1e4), 1e4)))
                if abs(to(x + 1e-6) - y) > 0.01 || abs(to(x + step) - y) > 0.4 * (high - low) { line(run, tint, 2.5); run = [] }
            }
            line(run, tint, 2.5)
            ink.line([f.inside(SIMD2(input, input), 6), f.inside(SIMD2(input, to(input)), 6)], point, 2)
            ink.dot(f.inside(SIMD2(input, to(input)), 6), 5.5, point)
            isHalf ? names(String(localized: "distance after"), String(localized: "distance before")) : names(String(localized: "goes to"), String(localized: "is at"))
        case .arrow(_, let from, let by, let knob):
            if knob != nil { arrow(.zero, by, tint) }
            ink.line([f.inside(from, 6), f.inside(from + by, 6)], point, 2); ink.dot(f.inside(from + by, 6), 5.5, point); names("↑ Y", "X →")
        case .dial(let before, let after):
            func ray(_ a: Double, _ r: Double = 1) -> SIMD2<Double> { SIMD2(cos(a), sin(a)) * r }
            line((0...72).map { ray(Double($0) / 36 * .pi) }, grey, 1.5)
            // The way round is drawn as it goes, more than once round where it does.
            let turns = min(abs(after - before) / (2 * .pi), 6), n = max(Int(turns * 90), 2)
            line((0...n).map { let t = Double($0) / Double(n); return ray(before + t * (after - before), 0.3 + 0.4 * t) }, tint, 2)
            line([.zero, ray(before)], grey, 1.5, dash: [4, 4]); line([.zero, ray(after)], point, 2); ink.dot(f.at(ray(after)), 5.5, point); ink.text(String(localized: "before"), f.inside(ray(before, 1.1), 22), .secondary, anchor: .center)
        case .cut(_, let at, _, let distance):
            // Soft at the edge, by how much of each little square is inside.
            let n = 75, w = f.size.width / Double(n), one = (high - low) / Double(n)
            var filled = Path()
            for j in 0..<n { for i in 0..<n {
                let d = distance(SIMD2(low + (Double(i) + 0.5) * one, high - (Double(j) + 0.5) * one)), share = min(max(0.5 - d / one, 0), 1)
                let square = CGRect(x: Double(i) * w, y: Double(j) * w, width: w, height: w)
                if share == 1 { filled.addRect(square) } else if share > 0 { ink.context.fill(Path(square), with: .color(tint.opacity(0.6 * share))) }
            } }
            ink.context.fill(filled, with: .color(tint.opacity(0.6)), style: FillStyle(antialiased: false))
            ink.dot(f.inside(at, 6), 5.5, point)
        }
        for knob in knobs { if let name = knob.name { let p = f.inside(knob.at, 9), isRight = p.x > 0.62 * f.size.width; ink.text(name.localizedDisplay, CGPoint(x: p.x + (isRight ? -13 : 13), y: max(p.y + (name == "Min" ? 11 : -9), 9)), tint, anchor: isRight ? .trailing : .leading) } }
    }
}
