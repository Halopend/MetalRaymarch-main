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

/// Step by Step on the Formula page: what starts it, and the steps the open formula repeats, each with its graph, math and numbers.
/// Nothing where the formula can't be taken apart.
struct FormulaStackSection: View {
    let cache: ControlStateStore, renderSettings: RenderSettings
    /// By step of a pass. -1 is the starting shape.
    @State private var opened: Set<Int> = []
    /// Folded at first, so that the formulas to choose from stay close.
    @State private var showsSteps = false
    private var mode: FormulaStepsMode { .shared }

    var body: some View {
        if let steps = cache.steppedFormula(renderSettings.snapshot()) {
            let n = steps.kinds.count, position = mode.isOn ? min(mode.position, Double(steps.count)) : Double(steps.count), shown = mode.isOn ? steps.shown(at: position) : nil
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label("Step by Step", systemImage: "square.stack.3d.down.right").font(.subheadline.weight(.semibold))
                    Spacer()
                    if !mode.isOn {
                        Button("Start") { play() }.buttonStyle(.borderedProminent).controlSize(.small)
                    }
                }
                Text(steps.solid != nil ? "See how the scene’s transformations make the shape, one step at a time."
                    : steps.lead > 0 ? "See how the shape is made, one step at a time: the scene’s transformations first, then the formula, which repeats its steps \(steps.passes) times."
                    : "See how the shape is made, one step at a time. The formula repeats its steps \(steps.passes) times.")
                    .font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                #if os(visionOS)
                // Elsewhere these are over the scene.
                if mode.isOn {
                    StepBar(steps: steps)
                    StepTransport(steps: steps)
                    HStack {
                        Button("From Outside") { mode.isOutside = true }
                        Button("Done") { mode.stop() }
                    }
                }
                #endif
                DisclosureGroup(isExpanded: $showsSteps) {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(0..<n, id: \.self) { k in
                            let kind = steps.kinds[k], words = steps.words(kind, again: false)
                            row(k, words.title, words.text, kind.icon, kind.tint, isOn: steps.inPass(shown) == k)
                            if opened.contains(k) {
                                let before = steps.point(mode.point, before: k, shown: shown)
                                ForEach(steps.cards(kind, before: before)) { StepCardView(cache: cache, card: $0, point: before, isOn: false) }
                            }
                        }
                        row(-1, String(localized: "The Starting Shape"), steps.start, "cube.transparent", FormulaStepKind.startTint, isOn: mode.isOn && shown == nil)
                        if opened.contains(-1) {
                            let now = steps.point(mode.point, after: position)
                            StepCardView(cache: cache, card: steps.startCard(now, after: position, seed: mode.seed), point: now, isOn: false, says: steps.landing(now, after: position, seed: mode.seed))
                        }
                    }
                    .padding(.top, 8)
                } label: { Text(steps.solid == nil ? "Formula: \(steps.title)" : "Shape: \(steps.title)").font(.caption.weight(.semibold)) }
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.05)))
            // Another formula has other steps.
            .onChange(of: steps.type) { opened = [] }
        }
    }

    private func play() {
        let settings = renderSettings
        mode.start { SteppedFormula(settings.snapshot()) }
        mode.go(to: 0); mode.play()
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
