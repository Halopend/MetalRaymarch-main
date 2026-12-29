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

/// Shape > Steps: starts the mode, and while the scene shows the steps, has the cards.
struct FormulaStepsPage: View {
    @Environment(AppModel.self) private var appModel
    @Bindable var cache: ControlStateStore
    private var mode: FormulaStepsMode { .shared }

    var body: some View {
        let steps = cache.steppedFormula(appModel.renderSettings.snapshot())
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("Step by Step", systemImage: "forward.frame").font(.headline)
                Spacer()
                StepSceneMenu()
            }
            if let steps {
                if mode.isOn {
                    HStack {
                        Button("From Outside") { mode.isOutside = true }.buttonStyle(.borderedProminent)
                        Button("Done") { mode.stop() }.buttonStyle(.bordered)
                    }
                    StepCards(cache: cache, steps: mode.limited(steps))
                } else { intro(steps) }
            } else { StepUnsupported() }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func intro(_ steps: SteppedFormula) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("A fractal is one plain starting shape and a few steps, repeated. Play the steps of this scene’s formula, stop anywhere, and drag the box, the sphere and the graphs. The shape follows.")
                .font(.callout).foregroundStyle(.secondary)
            Text(steps.start).font(.callout)
            Button {
                let settings = appModel.renderSettings
                mode.start { SteppedFormula(settings.snapshot()) }
                mode.go(to: 0); mode.play()
            } label: { Label("Play Step by Step", systemImage: "play.fill") }
                .buttonStyle(.borderedProminent)
        }
    }
}

private struct StepUnsupported: View {
    var body: some View {
        let names = FractalModelType.allCases.filter { SteppedFormula.types.contains($0) }.map(\.displayName).formatted(.list(type: .and))
        Text("This works with the app’s own formulas: \(names). Open a scene that uses one of them.").foregroundStyle(.secondary)
    }
}

/// The scenes that can be shown step by step, by formula.
struct StepSceneMenu: View {
    @Environment(AppModel.self) private var appModel

    var body: some View {
        Menu {
            ForEach(FractalModelType.allCases.filter { SteppedFormula.types.contains($0) }, id: \.self) { type in
                let scenes = appModel.presetManager.presets.filter { $0.fractalType == type }
                if !scenes.isEmpty { Menu(type.displayName) { ForEach(scenes) { scene in Button(scene.name) { _ = appModel.openLibraryScene(scene) } } } }
            }
        } label: { Label("Open a Scene", systemImage: "square.grid.2x2") }
            .fixedSize()
    }
}

/// The formula at work: the shape from outside, flat cuts through it and the steps, with every step's graph and math beside them.
struct FormulaStepsWorkspace: View {
    @Environment(AppModel.self) private var appModel
    @Bindable private var mode = FormulaStepsMode.shared
    @State private var room = 2.8
    @State private var showsFolds = false
    @State private var cut = 1
    @State private var hasCopied = false

    private var cache: ControlStateStore { appModel.controlStateStore }

    var body: some View {
        let steps = cache.steppedFormula(appModel.renderSettings.snapshot()).map { mode.limited($0) }
        VStack(spacing: 12) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(cache.fractalType.displayName).font(.title2.weight(.semibold)).lineLimit(1)
                    if let scene = appModel.activeResetPreset?.name, !scene.hasPrefix("__") { Text(scene).font(.callout).foregroundStyle(.secondary).lineLimit(1) }
                }
                Spacer()
                StepSceneMenu()
                Button("Done") { mode.stop() }.buttonStyle(.borderedProminent).keyboardShortcut(.cancelAction)
            }
            if let steps { content(steps) } else { StepUnsupported().frame(maxWidth: .infinity, maxHeight: .infinity) }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(red: 0.047, green: 0.05, blue: 0.063).ignoresSafeArea())
        .contentShape(Rectangle())
        .environment(\.colorScheme, .dark)
        .buttonStyle(.bordered)
        .onChange(of: steps?.count) { old, new in if let old, let new { mode.recount(from: old, to: new) } }
        // Another scene has another size and other numbers of its own. Changing a number keeps both.
        .task(id: "\(cache.fractalType.rawValue) \(appModel.activeResetPreset?.id.uuidString ?? "")") {
            guard let steps else { return }
            mode.original = steps.p; room = await Task.detached { steps.room(seed: .own) }.value; mode.point = SIMD3(0.447, 0.214, -0.321) * room
        }
    }

    private func content(_ steps: SteppedFormula) -> some View {
        GeometryReader { box in
            if box.size.width >= 860 {
                HStack(alignment: .top, spacing: 20) {
                    let width = (box.size.width - 20) * 0.58
                    VStack(alignment: .leading, spacing: 10) {
                        let cuts = ForEach(0..<3, id: \.self) { StepCutView(steps: steps, room: room, cut: $0, write: write) }
                        // In a low window the cuts stand beside the shape, which keeps it tall.
                        if box.size.height < 760 {
                            HStack(spacing: 10) { solid(steps); VStack(spacing: 6) { cuts }.frame(width: 0.17 * box.size.height) }
                        } else {
                            solid(steps)
                            HStack(spacing: 10) { cuts }.frame(maxHeight: min((width - 20) / 3, 0.27 * box.size.height)).frame(maxWidth: .infinity)
                        }
                        controls(steps, isWide: true)
                    }
                    .frame(width: width)
                    ScrollView { StepCards(cache: cache, steps: steps).padding(.trailing, 6) }
                }
            } else {
                VStack(spacing: 10) {
                    // The shape stays in sight above what changes it.
                    solid(steps).frame(height: 0.4 * box.size.height)
                    ScrollView {
                        VStack(alignment: .leading, spacing: 12) {
                            controls(steps, isWide: false)
                            Picker("Cut", selection: $cut) { ForEach(0..<3, id: \.self) { Text(StepCutView.name($0)).tag($0) } }.pickerStyle(.menu).labelsHidden()
                            StepCutView(steps: steps, room: room, cut: cut, write: write)
                            StepCards(cache: cache, steps: steps)
                        }
                    }
                }
            }
        }
    }

    private func solid(_ steps: SteppedFormula) -> some View { StepSolidView(steps: steps, room: room, showsFolds: showsFolds, write: write).frame(maxWidth: .infinity, maxHeight: .infinity) }
    private func write(_ values: [Int: Double]) { for (i, value) in values { cache.setFormulaValue(i, value) } }

    @ViewBuilder private func controls(_ steps: SteppedFormula, isWide: Bool) -> some View {
        Text(steps.ball == nil ? "This formula has no box to drag. Its numbers are in the graphs." : "Drag the walls of the yellow box and the blue sphere, here or in the flat cuts.").font(.caption).foregroundStyle(.secondary)
        StepBar(steps: steps)
        StepTransport(steps: steps, showsSeeds: true)
        StepWords(steps: steps, shown: steps.shown(at: min(mode.position, Double(steps.count)))).frame(minHeight: isWide ? 66 : nil, alignment: .top)
        let layout = isWide ? AnyLayout(HStackLayout(spacing: 8)) : AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
        layout {
            Button("The Scene’s Own View") { mode.isOutside = false }
            Toggle("Only the Folds", isOn: $showsFolds).toggleStyle(.button)
            Button("Scene’s Numbers") { write(Dictionary(uniqueKeysWithValues: mode.original.enumerated().map { ($0, $1) })) }
            Button(hasCopied ? "Copied" : "Copy Numbers") { copy(steps) }
        }
    }

    private func copy(_ steps: SteppedFormula) {
        let nodes = ParameterNodeRegistry.shared.formulaBatch(for: steps.type).nodeByFormulaIndex
        let text = steps.p.enumerated().compactMap { i, x in (nodes[i]?.name ?? (steps.type == .mandelbox && i == 3 ? "Scale" : nil)).map { "\($0.localizedDisplay): \(x.formatted(.number.precision(.fractionLength(4))))" } }.joined(separator: "\n")
        #if os(macOS)
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(text, forType: .string)
        #else
        UIPasteboard.general.string = text
        #endif
        hasCopied = true; Task { try? await Task.sleep(for: .seconds(1.5)); hasCopied = false }
    }
}

extension SteppedFormula {
    /// The step a place belongs to: the one that is under way, or the last one done. Nil at the start.
    func shown(at position: Double) -> Int? { position <= 0 ? nil : min(Int(position.rounded(.up)) - 1, count - 1) }
}

/// Which step this is, and what it does.
struct StepWords: View {
    let steps: SteppedFormula, shown: Int?

    var body: some View {
        let n = steps.kinds.count, words = shown.map { steps.words(steps.kinds[$0 % n], again: $0 >= n) }
        VStack(alignment: .leading, spacing: 3) {
            Text(words?.title ?? String(localized: "The Starting Shape")).font(.title3.weight(.semibold)).foregroundStyle(shown.map { steps.kinds[$0 % n].tint } ?? FormulaStepKind.startTint)
            Text(words?.text ?? steps.start).fixedSize(horizontal: false, vertical: true)
            if let shown { Text("Round \(shown / n + 1) of \(steps.passes)").font(.callout.monospacedDigit()).foregroundStyle(.secondary) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// The starting shape and every step, numbered and coloured. A click goes to the end of a step, the slider anywhere between.
struct StepBar: View {
    let steps: SteppedFormula
    private var mode: FormulaStepsMode { .shared }

    var body: some View {
        let count = steps.count, position = min(mode.position, Double(count)), shown = steps.shown(at: position)
        VStack(spacing: 4) {
            GeometryReader { box in
                let one = box.size.width / Double(count + 1), gap = one > 8 ? 3.0 : one > 4 ? 1 : 0
                Canvas { context, size in
                    for i in 0...count {
                        let tint = i == 0 ? FormulaStepKind.startTint : steps.kinds[(i - 1) % steps.kinds.count].tint, isNow = i == (shown.map { $0 + 1 } ?? 0)
                        let piece = CGRect(x: Double(i) * one, y: 0, width: max(one - gap, 0.5), height: size.height)
                        context.fill(Path(roundedRect: piece, cornerRadius: min(5, gap * 2)), with: .color(tint.opacity(isNow ? 1 : Double(i) < position ? 0.6 : 0.25)))
                        if one > 20 { context.draw(Text(i == 0 ? "·" : "\(i)").font(.callout.weight(isNow ? .bold : .regular)).foregroundStyle(isNow ? Color.black : .white), at: CGPoint(x: piece.midX, y: piece.midY)) }
                    }
                }
                .contentShape(Rectangle())
                .gesture(SpatialTapGesture().onEnded { mode.go(to: Double(min(max(Int($0.location.x / one), 0), count))) })
            }
            .frame(height: 32)
            Slider(value: Binding(get: { position }, set: { mode.go(to: $0) }), in: 0...Double(max(count, 1))) { Text("Step") }
                .labelsHidden()
                .accessibilityValue("\(Int(position.rounded(.up))) of \(count)")
        }
        // The canvas counts from the left, so the slider does too in every language.
        .environment(\.layoutDirection, .leftToRight)
    }
}

struct StepTransport: View {
    let steps: SteppedFormula
    var showsSeeds = false
    @Bindable private var mode = FormulaStepsMode.shared
    init(steps: SteppedFormula, showsSeeds: Bool = false) { self.steps = steps; self.showsSeeds = showsSeeds }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { buttons; menus; Spacer(minLength: 0) }
            VStack(alignment: .leading, spacing: 8) { HStack(spacing: 8) { buttons }; HStack(spacing: 8) { menus } }
        }
    }
    @ViewBuilder private var buttons: some View {
        Button { mode.isPlaying ? mode.pause() : mode.play() } label: { Label(mode.isPlaying ? "Pause" : "Play", systemImage: mode.isPlaying ? "pause.fill" : "play.fill").frame(minWidth: 64) }
        Button { mode.back() } label: { Label("Back", systemImage: "backward.frame.fill") }.disabled(mode.position <= 0)
        Button { mode.next() } label: { Label("Next", systemImage: "forward.frame.fill") }.disabled(mode.position >= Double(steps.count))
    }
    @ViewBuilder private var menus: some View {
        Picker("Speed", selection: $mode.speed) { ForEach(FormulaStepsMode.Speed.allCases) { Text($0.name).tag($0) } }.pickerStyle(.menu).labelsHidden().fixedSize()
        if showsSeeds { Picker("Start From", selection: $mode.seed) { ForEach(FormulaSeed.allCases) { Text("Start from: \($0.name)").tag($0) } }.pickerStyle(.menu).labelsHidden().fixedSize() }
    }
}

/// Over the scene while it shows the steps itself.
struct FormulaStepsBar: View {
    @Environment(AppModel.self) private var appModel
    private var mode: FormulaStepsMode { .shared }

    var body: some View {
        if let steps = appModel.controlStateStore.steppedFormula(appModel.renderSettings.snapshot()) {
            VStack(spacing: 10) {
                HStack(alignment: .top) {
                    StepWords(steps: steps, shown: steps.shown(at: min(mode.position, Double(steps.count))))
                    Button("From Outside") { mode.isOutside = true }
                    Button("Done") { mode.stop() }
                }
                StepBar(steps: steps)
                StepTransport(steps: steps)
                if EngineTrialSwitch.shared.status == .failed || EngineTrialSwitch.shared.status == .unavailable {
                    Label("Only the Verified Engine can show the steps in the scene, and it is not drawing now.", systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
                }
            }
            .buttonStyle(.bordered)
            .padding(14)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
            .frame(maxWidth: 640)
            .padding(.horizontal, 12)
            .onChange(of: steps.count) { old, new in mode.recount(from: old, to: new) }
        }
    }
}
