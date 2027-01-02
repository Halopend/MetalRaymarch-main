import SwiftUI

/// Walks from the open scene to another with the same formula, on the Animate page.
struct SceneWalkControls: View {
    @Bindable var walker: SceneWalker
    let animationManager: AnimationManager?
    /// Goes up with each scene that opens: its formula decides where a walk can go.
    let sceneLoads: UInt64

    private struct Shown: Equatable { var animation: UUID?, isPlaying: Bool, sceneLoads: UInt64 }
    private var shown: Shown {
        Shown(animation: animationManager?.currentScene?.id, isPlaying: animationManager?.isPlaying == true, sceneLoads: sceneLoads)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Walk Between Scenes", systemImage: "figure.walk").font(.headline)
            if walker.goals.isEmpty {
                Text("No other scene has this formula with other numbers.")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { goal; Spacer(minLength: 4); walkButton }
                    VStack(alignment: .leading, spacing: 8) { goal; walkButton }
                }
                status
                if walker.phase == .done { result }
            }
        }
        .tint(.blue)
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.blue.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
        .onAppear { walker.forgetIfGone(); walker.refreshGoals() }
        .onChange(of: shown) { walker.forgetIfGone(); walker.refreshGoals() }
    }

    private var goal: some View {
        Picker("Walk to", selection: $walker.goalID) {
            ForEach(walker.goals) { goal in
                Group {
                    if goal.way == .keyframes { Text("Through the keyframes of \(goal.name)") } else { Text(verbatim: goal.name) }
                }
                .tag(Optional(goal.id))
            }
        }
        .pickerStyle(.menu)
        .disabled(walker.phase.isBusy)
    }

    private var walkButton: some View {
        Button {
            if walker.phase.isBusy { walker.stop() } else { walker.walk() }
        } label: {
            if walker.phase.isBusy { Text("Stop") } else if walker.phase == .done { Text("Walk Again") } else { Text("Walk There") }
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.small)
        .fixedSize()
        .help("Look for a way to the other scene's shape along which the picture changes as little as possible. The view, colors and transforms stay as they are.")
    }

    @ViewBuilder private var status: some View {
        Group {
            switch walker.phase {
            case .idle: Text("Only the formula's numbers change. The view, colors and transforms stay.")
            case .preparing: Text("Getting the shape ready…")
            case .feeling(let steps): Text("Feeling the way: \(steps) steps")
            case .bending(let tried, let kept): Text("Bending the path: \(tried) bends tried, \(kept) kept")
            case .done: summary
            case .failed(let why): Text(verbatim: why)
            }
        }
        .font(.caption)
        .monospacedDigit()
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var summary: some View {
        if let found = walker.outcome {
            let walked = Self.times(found.sum(\.walked)), straight = Self.times(found.sum(\.straight))
            if found.isStraight {
                Text("The straight line was as good as anything the walker found. The whole picture changes \(straight) times over.")
            } else {
                Text("The whole picture changes \(walked) times over on the walked path, and \(straight) times on the straight line.")
            }
        }
    }
    private static func times(_ path: PathWalker.Path) -> String { Double(path.changes).formatted(.number.precision(.fractionLength(1))) }

    @ViewBuilder private var result: some View {
        if walker.outcome?.isStraight == false {
            Picker("Path", selection: Binding(get: { walker.isWalked }, set: { walker.show(walked: $0) })) {
                Text("Walked Path").tag(true)
                Text("Straight Line").tag(false)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
        }
        HStack(spacing: 8) {
            if walker.canSetSeconds {
                Picker("Duration", selection: $walker.seconds) {
                    ForEach([10.0, 20, 40, 90], id: \.self) { Text("\(Int($0)) seconds").tag($0) }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .accessibilityLabel("Duration")
            }
            Spacer(minLength: 4)
            Button { walker.save() } label: {
                if walker.isSaved { Label("Saved", systemImage: "checkmark") } else { Text("Save Animation") }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(walker.isSaved)
        }
    }
}
