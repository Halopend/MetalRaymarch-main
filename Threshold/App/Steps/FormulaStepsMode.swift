import Foundation
import Observation
import QuartzCore

/// Step by Step: the mode in which the open scene's formula is drawn partway through its steps. It is not saved, and changes
/// nothing in the scene.
@MainActor @Observable
final class FormulaStepsMode {
    static let shared = FormulaStepsMode()

    enum Speed: Double, CaseIterable, Identifiable {
        case slow = 3, normal = 1.6, fast = 0.8
        var id: Double { rawValue }
        var name: String {
            switch self {
            case .slow: String(localized: "Slow")
            case .normal: String(localized: "Normal")
            case .fast: String(localized: "Fast")
            }
        }
    }

    private(set) var isOn = false
    private(set) var isPlaying = false
    /// Where the controls say the picture is. While it plays this follows a few times a second; the picture has a clock of its own.
    private(set) var position = 0.0
    var speed = Speed.normal { didSet { if isPlaying { run() } } }
    var seed = FormulaSeed.own { didSet { publish() } }
    /// Looked at from outside, in a picture of its own beside the graphs. Otherwise the scene itself shows the steps.
    var isOutside = true {
        didSet {
            guard isOn, oldValue != isOutside, let all = steps() else { return }
            if isPlaying { follow(); following?.cancel(); following = nil; isPlaying = false }
            // A whole shape stays whole, although the two do not show as many passes.
            if position >= Double(limited(all, oldValue).count) { position = Double(limited(all).count) } else { position = min(position, Double(limited(all).count)) }
            publish()
        }
    }
    /// From outside a few passes show it all, and more would only be finer than the picture. The scene shows its own number.
    func limited(_ steps: SteppedFormula, _ isOutside: Bool? = nil) -> SteppedFormula {
        var s = steps; if isOutside ?? self.isOutside { s.passes = min(s.passes, 8, 18 / max(s.kinds.count, 1)) }; return s
    }
    private var current: SteppedFormula? { steps().map { limited($0) } }
    /// The numbers the scene had when it was opened here, to go back to.
    @ObservationIgnored var original: [Double] = []
    /// A headset shows its page and the scene at once. On other screens the page covers the scene, which then can rest.
    #if os(visionOS)
    static let coversScene = false
    #else
    static let coversScene = true
    #endif
    var isInScene: Bool { isOn && !(isOutside && Self.coversScene) }
    /// The point that is followed through the steps, in the space the scene is drawn in.
    var point = FormulaStepsMode.home
    /// Where it fits the small graphs beside the transformations.
    private static let home = SIMD3<Double>(1.25, 0.6, -0.9)

    @ObservationIgnored private var following: Task<Void, Never>?
    /// The formula of the open scene. Asked again and again, since the scene can change while it plays.
    @ObservationIgnored private var steps: () -> SteppedFormula? = { nil }

    func start(_ steps: @escaping () -> SteppedFormula?) {
        guard let now = steps() else { return }
        self.steps = steps; isOutside = true; isOn = true; seed = .own; position = Double(limited(now).count); publish()
    }
    func stop() {
        following?.cancel(); following = nil; isPlaying = false; isOn = false; point = Self.home; FormulaStepping.publish(nil)
    }

    /// From the start again, if it is at the end.
    func play() {
        guard isOn, let now = current else { return }
        if position >= Double(now.count) { position = 0 }
        run()
    }
    func pause() {
        guard isPlaying else { return }
        follow(); following?.cancel(); following = nil; isPlaying = false; publish()
    }
    func go(to place: Double) {
        following?.cancel(); following = nil; isPlaying = false
        position = min(max(place, 0), Double(current?.count ?? 0)); publish()
    }
    /// The formula has more or fewer steps than before. A picture that was whole stays whole.
    func recount(from old: Int, to new: Int) {
        guard isOn, !isPlaying else { return }
        if position >= Double(old) || position > Double(new) { go(to: Double(new)) }
    }
    func next() { go(to: position.rounded(.down) + 1) }
    func back() { go(to: position.rounded(.up) - 1) }
    /// The place at this moment, for a picture that is drawn anew for every frame.
    var livePosition: Double { isPlaying ? min(playing.position(), Double(current?.count ?? 0)) : position }

    @ObservationIgnored private var startedAt = 0.0
    @ObservationIgnored private var startedFrom = 0.0
    private func run() {
        if isPlaying { follow() }
        startedAt = CACurrentMediaTime(); startedFrom = position; isPlaying = true; publish()
        following?.cancel()
        following = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(50))
                guard !Task.isCancelled, let self, self.isPlaying else { return }
                self.follow()
                if self.position >= Double(self.current?.count ?? 0) { self.go(to: self.position); return }
            }
        }
    }
    /// Reads the clock with the speed it started with.
    private func follow() { position = min(playing.position(), Double(current?.count ?? 0)) }
    @ObservationIgnored private var playing = FormulaStepping()

    private func publish() {
        guard isOn else { return }
        playing = FormulaStepping(place: isPlaying ? startedFrom : position >= Double(current?.count ?? 0) ? .infinity : position, startedAt: isPlaying ? startedAt : nil, secondsPerStep: speed.rawValue, seed: seed)
        FormulaStepping.publish(isInScene ? playing : nil)
    }
}
