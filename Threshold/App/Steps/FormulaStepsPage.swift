import SwiftUI
import simd

extension FormulaStepKind {
    /// The same colours as on the website's step by step page.
    var tint: Color {
        switch self {
        case .box, .mirror, .turn: Color(red: 1, green: 0.82, blue: 0.4)
        case .ball, .power: Color(red: 0.44, green: 0.69, blue: 1)
        case .grow, .shift, .add: Color(red: 0.79, green: 0.63, blue: 1)
        case .press: Color(red: 1, green: 0.62, blue: 0.36)
        }
    }
    static let startTint = Color(red: 1, green: 0.54, blue: 0.67)
    static let pointTint = Color(red: 0.27, green: 0.84, blue: 0.71)
}

extension ControlStateStore {
    /// The open scene's formula as steps, with the values its sliders show. Nil when it is not one that can be taken apart.
    func steppedFormula(_ settings: RenderSettingsSnapshot) -> SteppedFormula? {
        guard fractalType == settings.fractalType, var steps = SteppedFormula(settings) else { return nil }
        for (i, node) in ParameterNodeRegistry.shared.formulaBatch(for: fractalType).nodeByFormulaIndex where steps.p.indices.contains(i) {
            steps.p[i] = Double(node.readValue(self))
        }
        if fractalType == .mandelbox { steps.p[3] = Double(fractalScale) }
        // Some values decide which steps there are.
        return SteppedFormula(type: steps.type, values: steps.p.map(Float.init), turn: steps.turn.map { m in simd_float3x3(SIMD3<Float>(m[0]), SIMD3<Float>(m[1]), SIMD3<Float>(m[2])) }, passes: steps.passes)
    }

    func setFormulaValue(_ i: Int, _ value: Double) {
        guard value.isFinite else { return }
        if fractalType == .mandelbox, i == 3 {
            let range = ControlCatalog.fractalScale.range
            fractalScale = min(max(Float(value), range.lowerBound), range.upperBound); commitFractalScale(); return
        }
        guard let node = ParameterNodeRegistry.shared.formulaBatch(for: fractalType).nodeByFormulaIndex[i] else { return }
        dispatchParameterOperation(ParameterOperation(targetID: node.id, source: .slider, value: min(max(Float(value), node.range.lowerBound), node.range.upperBound),
                                                      frameIndex: UInt64(Date().timeIntervalSince1970 * 1000)))
    }
}

/// Shape > Step by Step: what the open scene's formula does, one step at a time.
struct FormulaStepsPage: View {
    @Environment(AppModel.self) private var appModel
    @Bindable var cache: ControlStateStore
    private var mode: FormulaStepsMode { .shared }

    var body: some View {
        let steps = cache.steppedFormula(appModel.renderSettings.snapshot())
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label(cache.fractalType.displayName, systemImage: cache.fractalType.icon).font(.headline)
                Spacer()
                if mode.isOn { Button("Done") { mode.stop() }.buttonStyle(.bordered).controlSize(.small) }
            }
            if let steps {
                if mode.isOn { FormulaStepsControls(cache: cache, steps: steps) } else { intro(steps) }
            } else {
                Text("This works with the app’s own formulas: \(names). Open a scene that uses one of them.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onChange(of: steps?.count) { old, new in if let old, let new { mode.recount(from: old, to: new) } }
    }

    private var names: String { FractalModelType.allCases.filter { SteppedFormula.types.contains($0) }.map(\.displayName).formatted(.list(type: .and)) }

    private func intro(_ steps: SteppedFormula) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("See how this scene is built. It starts as one simple shape, and the formula folds the space around it again and again. The scene itself is not changed.")
                .font(.callout).foregroundStyle(.secondary)
            Text(steps.start).font(.callout)
            Button {
                let settings = appModel.renderSettings
                mode.start { SteppedFormula(settings.snapshot()) }
                mode.play()
            } label: { Label("Play Step by Step", systemImage: "play.fill") }
                .buttonStyle(.borderedProminent)
        }
    }
}

private struct FormulaStepsControls: View {
    @Bindable var cache: ControlStateStore
    let steps: SteppedFormula
    @Bindable private var mode = FormulaStepsMode.shared

    init(cache: ControlStateStore, steps: SteppedFormula) { self.cache = cache; self.steps = steps }

    var body: some View {
        let position = min(mode.position, Double(steps.count)), shown = steps.shown(at: position)
        VStack(alignment: .leading, spacing: 14) {
            VStack(spacing: 8) {
                StepBar(steps: steps)
                StepTransport(steps: steps)
            }
            if case .failed = EngineTrialSwitch.shared.status { notice }
            if case .unavailable = EngineTrialSwitch.shared.status { notice }
            options
            StepWords(steps: steps, shown: shown)
            if let shown {
                let before = steps.point(mode.point, after: Double(shown))
                ForEach(steps.cards(steps.kinds[shown % steps.kinds.count], before: before)) { StepCardView(cache: cache, card: $0, point: before) }
            }
            let now = steps.point(mode.point, after: position)
            StepCardView(cache: cache, card: steps.startCard(now, after: position, seed: mode.seed), point: now)
            followed(now)
        }
    }

    private var notice: some View {
        Label("Only the Verified Engine can show the steps, and it cannot draw this scene.", systemImage: "exclamationmark.triangle")
            .font(.caption).foregroundStyle(.orange)
    }

    private var options: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Picker("Look", selection: $mode.isOutside) {
                    Text("In the Scene").tag(false)
                    Text("From Outside").tag(true)
                }
                .pickerStyle(.segmented).labelsHidden()
                if mode.isOutside {
                    Button { mode.bringInFront() } label: { Image(systemName: "scope") }
                        .buttonStyle(.bordered).accessibilityLabel("Bring in Front").help("Bring in Front")
                }
            }
            HStack {
                Text("Start From").font(.callout)
                Spacer()
                Picker("Start From", selection: $mode.seed) { ForEach(FormulaSeed.allCases) { Text($0.name).tag($0) } }
                    .pickerStyle(.menu).labelsHidden()
            }
        }
    }

    /// The point whose way the graphs and numbers show.
    private func followed(_ now: SteppedFormula.Point) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Followed Point", systemImage: "circle.fill").font(.subheadline.weight(.semibold)).foregroundStyle(FormulaStepKind.pointTint)
            Text("The dot in every graph. This is where it begins.").font(.caption).foregroundStyle(.secondary)
            ForEach(0..<3) { k in
                CompactValueSlider(title: ["X", "Y", "Z"][k], value: Binding(get: { Float(mode.point[k]) }, set: { mode.point[k] = Double($0) }), range: -2.5...2.5,
                                   display: mode.point[k].formatted(.number.precision(.fractionLength(2))), tint: FormulaStepKind.pointTint)
            }
            Text("Now at \(StepMath.written(.init(now.place)).raised)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
        }
    }
}

extension SteppedFormula {
    /// The step a place belongs to: the one that is under way, or the last one done. Nil at the start.
    func shown(at position: Double) -> Int? { position <= 0 ? nil : min(Int(position.rounded(.up)) - 1, count - 1) }
}

/// Which step this is, and what it does.
struct StepWords: View {
    let steps: SteppedFormula, shown: Int?
    var isShort = false

    var body: some View {
        let n = steps.kinds.count, words = shown.map { steps.words(steps.kinds[$0 % n], again: $0 >= n) }
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline) {
                Text(words?.title ?? String(localized: "The Starting Shape")).font(isShort ? .callout.weight(.semibold) : .title3.weight(.semibold))
                    .foregroundStyle(shown.map { steps.kinds[$0 % n].tint } ?? FormulaStepKind.startTint)
                Spacer()
                if let shown { Text("Round \(shown / n + 1) of \(steps.passes)").font(.caption.monospacedDigit()).foregroundStyle(.secondary) }
            }
            Text(words?.text ?? steps.start).font(isShort ? .caption : .callout).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Every step as a coloured piece of one bar. A tap or a drag goes there.
struct StepBar: View {
    let steps: SteppedFormula
    private var mode: FormulaStepsMode { .shared }

    var body: some View {
        let count = steps.count, position = min(mode.position, Double(count)), kinds = steps.kinds
        GeometryReader { box in
            Canvas { context, size in
                let one = size.width / CGFloat(count), gap: CGFloat = one > 5 ? 1.5 : 0
                for i in 0..<count {
                    let piece = CGRect(x: CGFloat(i) * one, y: 6, width: max(one - gap, 0.5), height: size.height - 12), tint = kinds[i % kinds.count].tint
                    context.fill(Path(roundedRect: piece, cornerRadius: gap), with: .color(tint.opacity(0.25)))
                    let done = min(max(position - Double(i), 0), 1)
                    if done > 0 { context.fill(Path(roundedRect: CGRect(x: piece.minX, y: piece.minY, width: piece.width * done, height: piece.height), cornerRadius: gap), with: .color(tint)) }
                }
                let x = min(max(CGFloat(position) * one, 1.5), size.width - 1.5)
                context.fill(Path(roundedRect: CGRect(x: x - 1.5, y: 0, width: 3, height: size.height), cornerRadius: 1.5), with: .color(.primary))
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                let share = Double(drag.location.x / max(box.size.width, 1)), place = min(max(share, 0), 1) * Double(count)
                // Near the end of a step is the end of it.
                let whole = place.rounded(); mode.go(to: abs(place - whole) * box.size.width / Double(count) < 4 ? whole : place)
            })
        }
        .frame(height: 30)
        // Canvas and drag both count from the left, so the bar does too in every language.
        .environment(\.layoutDirection, .leftToRight)
        .accessibilityElement()
        .accessibilityLabel("Step")
        .accessibilityValue("\(Int(position.rounded(.up))) of \(count)")
        .accessibilityAdjustableAction { $0 == .increment ? mode.next() : mode.back() }
    }
}

struct StepTransport: View {
    let steps: SteppedFormula
    @Bindable private var mode = FormulaStepsMode.shared
    init(steps: SteppedFormula) { self.steps = steps }

    var body: some View {
        HStack(spacing: 10) {
            Button { mode.back() } label: { Image(systemName: "backward.frame.fill").frame(width: 24, height: 20) }
                .accessibilityLabel("Back One Step").help("Back One Step").disabled(mode.position <= 0)
            Button { mode.isPlaying ? mode.pause() : mode.play() } label: { Image(systemName: mode.isPlaying ? "pause.fill" : "play.fill").frame(width: 28, height: 20) }
                .accessibilityLabel(mode.isPlaying ? "Pause" : "Play").help(mode.isPlaying ? "Pause" : "Play")
            Button { mode.next() } label: { Image(systemName: "forward.frame.fill").frame(width: 24, height: 20) }
                .accessibilityLabel("Next Step").help("Next Step").disabled(mode.position >= Double(steps.count))
            Spacer(minLength: 0)
            Picker("Speed", selection: $mode.speed) { ForEach(FormulaStepsMode.Speed.allCases) { Text($0.name).tag($0) } }
                .pickerStyle(.menu).labelsHidden().fixedSize()
        }
        .buttonStyle(.bordered)
    }
}

/// The same controls over the picture, for when the page is closed or covers little of it.
struct FormulaStepsBar: View {
    @Environment(AppModel.self) private var appModel
    private var mode: FormulaStepsMode { .shared }

    var body: some View {
        if mode.isOn, let steps = appModel.controlStateStore.steppedFormula(appModel.renderSettings.snapshot()) {
            VStack(spacing: 6) {
                HStack(alignment: .top) {
                    StepWords(steps: steps, shown: steps.shown(at: min(mode.position, Double(steps.count))), isShort: true)
                    Button { mode.stop() } label: { Image(systemName: "xmark.circle.fill").font(.title3).foregroundStyle(.secondary) }
                        .buttonStyle(.plain).accessibilityLabel("Done").help("Done")
                }
                StepBar(steps: steps)
                StepTransport(steps: steps)
            }
            .padding(12)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
            .frame(maxWidth: 460)
            .padding(.horizontal, 12)
        }
    }
}
