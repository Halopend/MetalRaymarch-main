import SwiftUI
import simd

extension String {
    /// ⟨ and ⟩ of `StepMath` as raised text.
    var raised: AttributedString {
        var all = AttributedString(), level = 0
        for part in pieces {
            if part == "⟨" { level += 1; continue }
            if part == "⟩" { level -= 1; continue }
            var run = AttributedString(part); if level > 0 { run.baselineOffset = 4; run.font = .caption2 }
            all += run
        }
        return all
    }
    private var pieces: [String] {
        reduce(into: [""]) { all, c in if c == "⟨" || c == "⟩" { all += [String(c), ""] } else { all[all.count - 1].append(c) } }.filter { !$0.isEmpty }
    }
}

/// One step's graph, sliders and math.
struct StepCardView: View {
    @Bindable var cache: ControlStateStore
    let card: StepCard, point: SteppedFormula.Point
    private var tint: Color { card.kind?.tint ?? FormulaStepKind.startTint }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(card.title).font(.subheadline.weight(.semibold)).foregroundStyle(tint)
            StepGraph(graph: card.graph, tint: tint) { for (i, value) in $0 { cache.setFormulaValue(i, value) } }
                .frame(maxWidth: 300).frame(maxWidth: .infinity)
            if let note = card.note { Text(note).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            sliders
            math
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(tint.opacity(0.07)))
    }

    @ViewBuilder private var sliders: some View {
        let nodes = ParameterNodeRegistry.shared.formulaBatch(for: cache.fractalType).nodeByFormulaIndex
        ForEach(card.numbers, id: \.self) { i in
            if cache.fractalType == .mandelbox, i == 3 {
                slider(ControlCatalog.fractalScale.range, title: "Scale", step: nil, value: cache.fractalScale, i)
            } else if let node = nodes[i], node.kind == .scalar {
                slider(node.range, title: node.name, step: node.countStep, value: node.readValue(cache), i)
            }
        }
    }
    private func slider(_ range: ClosedRange<Float>, title: String, step: Float?, value: Float, _ i: Int) -> some View {
        CompactValueSlider(title: title, value: Binding(get: { value }, set: { cache.setFormulaValue(i, Double($0)) }), range: range, step: step,
                           display: value.formatted(.number.precision(.fractionLength(step == nil ? 2 : 0))), tint: tint)
    }

    @ViewBuilder private var math: some View {
        let lines = card.sums.lines(point)
        if !lines.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(lines) { line in
                    VStack(alignment: .leading, spacing: 1) {
                        Text("\(line.name) = \(line.letters)".raised)
                        Text((line.numbers == line.value ? "= \(line.value)" : "= \(line.numbers) = \(line.value)").raised).foregroundStyle(.secondary)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
            .font(.system(.caption, design: .serif).monospacedDigit())
            .textSelection(.enabled)
            if let note = card.sums.note { Text(note).font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
        }
    }
}

/// A small graph with handles that can be dragged.
struct StepGraph: View {
    let graph: StepCard.Graph, tint: Color
    let write: ([Int: Double]) -> Void
    /// The handle that is held.
    @State private var held: Int?

    private var knobs: [StepCard.Knob] {
        switch graph {
        case .curve(_, _, _, let knobs, _): knobs
        case .arrow(_, _, _, let knob), .cut(_, _, let knob, _): knob.map { [$0] } ?? []
        case .dial: []
        }
    }
    /// From the graph's own lengths to the view's, and back.
    private struct Frame {
        let size: CGSize, x: ClosedRange<Double>, y: ClosedRange<Double>
        init(_ graph: StepCard.Graph, _ size: CGSize) {
            self.size = size
            switch graph {
            case .curve(let r, let isHalf, _, _, _): x = isHalf ? 0...r : -r...r; y = x
            case .arrow(let r, _, _, _), .cut(let r, _, _, _): x = -r...r; y = x
            case .dial: x = -1.25...1.25; y = x
            }
        }
        func at(_ v: SIMD2<Double>) -> CGPoint {
            CGPoint(x: (v.x - x.lowerBound) / (x.upperBound - x.lowerBound) * size.width, y: (1 - (v.y - y.lowerBound) / (y.upperBound - y.lowerBound)) * size.height)
        }
        func from(_ p: CGPoint) -> SIMD2<Double> {
            SIMD2(x.lowerBound + p.x / size.width * (x.upperBound - x.lowerBound), y.lowerBound + (1 - p.y / size.height) * (y.upperBound - y.lowerBound))
        }
    }

    var body: some View {
        GeometryReader { box in
            let frame = Frame(graph, box.size)
            Canvas { context, _ in draw(&context, frame) }
                .contentShape(Rectangle())
                // A page scrolls from anywhere but a handle.
                .overlay {
                    ForEach(Array(knobs.enumerated()), id: \.offset) { i, knob in
                        let p = frame.at(knob.at), inside = CGPoint(x: min(max(p.x, 8), box.size.width - 8), y: min(max(p.y, 8), box.size.height - 8))
                        Circle().fill(tint).stroke(.background, lineWidth: 2).frame(width: held == i ? 20 : 16, height: held == i ? 20 : 16)
                            .frame(width: 44, height: 44).contentShape(Circle())
                            .position(inside)
                            .highPriorityGesture(DragGesture(minimumDistance: 1, coordinateSpace: .named("graph")).onChanged { held = i; write(knob.write(frame.from($0.location))) }.onEnded { _ in held = nil })
                            .accessibilityHidden(true)   // the sliders below do the same
                    }
                }
                .coordinateSpace(.named("graph"))
        }
        .aspectRatio(1, contentMode: .fit)
        .background(RoundedRectangle(cornerRadius: 8).fill(.black.opacity(0.25)))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .environment(\.layoutDirection, .leftToRight)
    }

    private func draw(_ context: inout GraphicsContext, _ f: Frame) {
        func line(_ points: [SIMD2<Double>]) -> Path { Path { path in path.addLines(points.map(f.at)) } }
        func dot(_ v: SIMD2<Double>, _ color: Color, _ r: CGFloat = 4) { let p = f.at(v); context.fill(Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r)), with: .color(color)) }
        func arrow(_ a: SIMD2<Double>, _ b: SIMD2<Double>, _ color: Color) {
            context.stroke(line([a, b]), with: .color(color), lineWidth: 2); let p = f.at(a), q = f.at(b), l = hypot(q.x - p.x, q.y - p.y)
            guard l > 6 else { return }
            let d = CGPoint(x: (q.x - p.x) / l * 8, y: (q.y - p.y) / l * 8)
            context.fill(Path { $0.move(to: q); $0.addLine(to: CGPoint(x: q.x - d.x - d.y / 2, y: q.y - d.y + d.x / 2)); $0.addLine(to: CGPoint(x: q.x - d.x + d.y / 2, y: q.y - d.y - d.x / 2)); $0.closeSubpath() }, with: .color(color))
        }
        let faint = Color.primary.opacity(0.18), point = FormulaStepKind.pointTint, (low, high) = (f.x.lowerBound, f.x.upperBound)
        if case .dial = graph {} else {
            context.stroke(line([SIMD2(low, 0), SIMD2(high, 0)]), with: .color(faint)); context.stroke(line([SIMD2(0, f.y.lowerBound), SIMD2(0, f.y.upperBound)]), with: .color(faint))
        }
        switch graph {
        case .curve(_, _, let input, _, let to):
            context.stroke(line([SIMD2(low, low), SIMD2(high, high)]), with: .color(faint), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
            // A jump is a gap, not a steep line.
            let n = 240, step = (high - low) / Double(n); var run: [SIMD2<Double>] = []
            for i in 0...n {
                let x = low + Double(i) * step, y = to(x), next = to(x + step * 0.5)
                run.append(SIMD2(x, min(max(y, -1e4), 1e4)))
                if abs(next - y) > 0.25 * (high - low) { context.stroke(line(run), with: .color(tint), lineWidth: 2.5); run = [] }
            }
            context.stroke(line(run), with: .color(tint), lineWidth: 2.5)
            let y = to(input)
            context.stroke(line([SIMD2(input, 0), SIMD2(input, y), SIMD2(0, y)]), with: .color(point.opacity(0.7)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
            dot(SIMD2(input, 0), point.opacity(0.6)); dot(SIMD2(input, y), point, 5)
        case .arrow(_, let from, let by, let knob):
            if knob != nil { arrow(.zero, by, tint) }
            arrow(from, from + by, point); dot(from, point.opacity(0.6)); dot(from + by, point, 5)
        case .dial(let before, let after):
            let c = f.at(.zero), r = f.size.width / 2.5
            context.stroke(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)), with: .color(faint), lineWidth: 1.5)
            func ray(_ a: Double) -> SIMD2<Double> { SIMD2(cos(a), sin(a)) }
            // The way round is drawn as it goes, more than once round where it does.
            let turns = min(abs(after - before) / (2 * .pi), 6), n = max(Int(turns * 90), 2)
            context.stroke(line((0...n).map { let t = Double($0) / Double(n); return ray(before + t * (after - before)) * (0.3 + 0.5 * t) }), with: .color(tint), lineWidth: 2)
            context.stroke(line([.zero, ray(before)]), with: .color(point.opacity(0.6)), style: StrokeStyle(lineWidth: 2, dash: [4, 3])); context.stroke(line([.zero, ray(after)]), with: .color(point), lineWidth: 2.5)
            dot(ray(after), point, 5)
        case .cut(_, let at, _, let distance):
            // Little squares of what is inside.
            let n = 72, w = f.size.width / Double(n), h = f.size.height / Double(n)
            let inside = Path { path in
                for j in 0..<n { for i in 0..<n {
                    let p = CGPoint(x: (Double(i) + 0.5) * w, y: (Double(j) + 0.5) * h)
                    if distance(f.from(p)) < 0 { path.addRect(CGRect(x: Double(i) * w, y: Double(j) * h, width: w + 0.5, height: h + 0.5)) }
                } }
            }
            context.fill(inside, with: .color(tint.opacity(0.55))); dot(at, point, 5)
        }
    }
}
