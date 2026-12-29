import SwiftUI

extension FormulaStepKind {
    /// The icons of the transformations that do the same.
    var icon: String {
        switch self {
        case .turn: SpaceWarpKind.rotate.icon
        case .box: SpaceWarpKind.boxFold.icon
        case .ball: SpaceWarpKind.sphereFold.icon
        case .mirror: SpaceWarpKind.mengerFold.icon
        case .grow: SpaceWarpKind.scale.icon
        case .press: SpaceWarpKind.inversion.icon
        case .shift, .add: SpaceWarpKind.translate.icon
        case .power: SpaceWarpKind.mandelbulbStep.icon
        }
    }
}

/// What starts Step by Step, at the top of the Formula page. Nothing where the formula can't be taken apart, or once it has started.
struct StepByStepButton: View {
    let cache: ControlStateStore, renderSettings: RenderSettings
    private var mode: FormulaStepsMode { .shared }

    var body: some View {
        if !mode.isOn, cache.steppedFormula(renderSettings.snapshot()) != nil {
            Button(action: play) { Label(String(localized: "How Step by Step", defaultValue: "How"), systemImage: "questionmark.circle").lineLimit(1) }
                .controlSize(.small)
                .fixedSize()
                .layoutPriority(1)
                .help("Step by Step")
                .accessibilityHint("Step by Step")
        }
    }

    private func play() {
        let settings = renderSettings
        mode.start { SteppedFormula(settings.snapshot()) }
        mode.go(to: 0); mode.play()
    }
}

/// On the Formula page while Step by Step is on: the steps the open formula repeats, each with its graph, math and numbers.
struct FormulaStackSection: View {
    let cache: ControlStateStore, renderSettings: RenderSettings
    /// By step of a pass. -1 is the starting shape.
    @State private var opened: Set<Int> = []
    private var mode: FormulaStepsMode { .shared }

    var body: some View {
        if mode.isOn, let steps = cache.steppedFormula(renderSettings.snapshot()) {
            let n = steps.kinds.count, position = min(mode.position, Double(steps.count)), shown = steps.shown(at: position)
            VStack(alignment: .leading, spacing: 10) {
                Label(steps.solid == nil ? "Formula: \(steps.title)" : "Shape: \(steps.title)", systemImage: steps.solid?.icon ?? steps.type.icon).font(.subheadline.weight(.semibold))
                #if os(visionOS)
                // Elsewhere these are over the scene.
                StepBar(steps: steps)
                StepTransport(steps: steps)
                HStack {
                    Button("From Outside") { mode.isOutside = true }
                    Button("Done") { mode.stop() }
                }
                #endif
                ForEach(0..<n, id: \.self) { k in
                    let kind = steps.kinds[k], words = steps.words(kind, again: false)
                    row(k, words.title, words.text, kind.icon, kind.tint, isOn: steps.inPass(shown) == k)
                    if opened.contains(k) {
                        let before = steps.point(mode.point, before: k, shown: shown)
                        ForEach(steps.cards(kind, before: before)) { StepCardView(cache: cache, card: $0, point: before, isOn: false) }
                    }
                }
                row(-1, String(localized: "The Starting Shape"), steps.start, "cube.transparent", FormulaStepKind.startTint, isOn: shown == nil)
                if opened.contains(-1) {
                    let now = steps.point(mode.point, after: position)
                    StepCardView(cache: cache, card: steps.startCard(now, after: position, seed: mode.seed), point: now, isOn: false, says: steps.landing(now, after: position, seed: mode.seed))
                }
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.05)))
            // Another formula has other steps.
            .onChange(of: steps.type) { opened = [] }
        }
    }

    private func row(_ k: Int, _ title: String, _ text: String, _ icon: String, _ tint: Color, isOn: Bool) -> some View {
        let isOpen = opened.contains(k)
        return HStack(spacing: 10) {
            Image(systemName: icon).font(.title3).frame(width: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline.weight(.semibold))
                Text(text).font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            Button { withAnimation(.easeInOut(duration: 0.2)) { if isOpen { opened.remove(k) } else { opened.insert(k) } } } label: {
                Image(systemName: "function").foregroundStyle(isOpen ? Color.accentColor : .secondary)
            }
            .buttonStyle(.borderless)
            .transformationActionHitTarget()
            .help(isOpen ? "Hide graph and math" : "Show graph and math")
            .accessibilityLabel("\(title), graph and math")
            .accessibilityValue(isOpen ? "Shown" : "Hidden")
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.05)))
        .overlay(alignment: .leading) { UnevenRoundedRectangle(topLeadingRadius: 8, bottomLeadingRadius: 8).fill(tint).frame(width: 3) }
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(isOn ? tint : .clear, lineWidth: 1.5))
    }
}
