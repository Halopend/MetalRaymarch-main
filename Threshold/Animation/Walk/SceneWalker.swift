import Foundation
import Observation

/// Makes an animation that walks from the open scene's shape to another scene's, or through an animation's keyframes, by the
/// way along which the picture changes least. Only the formula's numbers take that way: the view, the transforms and the
/// colors stay the open scene's, or go as the keyframes say.
@MainActor @Observable
final class SceneWalker {
    /// Where a walk can go.
    struct Goal: Identifiable, Equatable {
        enum Way: Equatable { case scene([Float]), keyframes }
        let id: UUID, name: String, way: Way
        static func == (a: Goal, b: Goal) -> Bool { a.id == b.id && a.name == b.name }
    }
    enum Phase: Equatable {
        case idle, preparing, feeling(steps: Int), bending(tried: Int, kept: Int), done, failed(String)
        var isBusy: Bool { switch self { case .idle, .done, .failed: false; default: true } }
    }
    /// What was found: one path for each pair of keyframes.
    struct Outcome: Equatable, Sendable {
        var legs: [PathWalker.Result]
        var isStraight: Bool { legs.allSatisfy(\.isStraight) }
        func sum(_ path: KeyPath<PathWalker.Result, PathWalker.Path>) -> PathWalker.Path {
            let all = legs.map { $0[keyPath: path] }, changes = all.reduce(0) { $0 + $1.changes }
            let blank = all.reduce(0) { $0 + $1.blank * $1.changes } / max(changes, 1e-6)
            return PathWalker.Path(places: [], changes: changes, jump: all.map(\.jump).max() ?? 0, blank: blank)
        }
    }
    /// What a walk starts from: an animation that holds the whole scene, with the keyframes to pass through.
    private struct Subject { var scene: AnimationScene, space: WalkSpace, stops: [[Float]], isLive: Bool }

    private(set) var goals: [Goal] = []
    var goalID: UUID?
    private(set) var phase = Phase.idle
    private(set) var outcome: Outcome?
    private(set) var isWalked = true
    private(set) var isSaved = false
    /// How long a walk from scene to scene takes, one way.
    var seconds: Double = 20 { didSet { if seconds != oldValue, outcome != nil, subject?.isLive == true { show(walked: isWalked) } } }
    var canSetSeconds: Bool { goals.first { $0.id == goalID }?.way != .keyframes }

    @ObservationIgnored private unowned let app: AppModel
    @ObservationIgnored private var search: Task<Void, Never>?
    @ObservationIgnored private var subject: Subject?
    @ObservationIgnored private var shownID: UUID?
    /// Another try goes by other chances, so that walking again may find another way.
    @ObservationIgnored private var tries: UInt64 = 0
    init(app: AppModel) { self.app = app }

    /// Whether the animation that is selected is one this made and nobody saved.
    private var showsOwn: Bool { shownID != nil && app.animationManager?.currentScene?.id == shownID }

    // MARK: Goals

    /// Finds the scenes with the open scene's formula and other numbers, and the selected animation if it can be walked through.
    func refreshGoals() {
        // While its own walk is shown, goals are still those of the scene it began in.
        guard !phase.isBusy, !showsOwn else { return }
        let settings = app.renderSettings, formula = app.activeEmbeddedFormula
        var found: [Goal] = []
        if let animation = app.animationManager?.currentScene, Self.subject(of: animation) != nil {
            found.append(Goal(id: animation.id, name: animation.name, way: .keyframes))
        }
        if !settings.isAnimationPlaying, let space = WalkSpace(settings.fractalType, formula) {
            let here = AnimationKeyframe(from: settings, name: "", duration: 0), catalog = app.effectCatalog
            if let start = space.values(of: here) {
                for preset in app.presetManager.sceneCatalogPresets where preset.fractalType == space.kind.type && preset.name != "__lastState__" {
                    let opened = preset.fractalType == .custom ? preset.resolved(in: catalog).scene : preset
                    guard WalkSpace.Kind(opened.fractalType, opened.embeddedFormula) == space.kind else { continue }
                    let values = space.values(of: opened)
                    if space.reaches(values, from: start), !space.isSame(values, start) { found.append(Goal(id: preset.id, name: preset.name, way: .scene(values))) }
                }
            }
        }
        found.sort { a, b in a.way == .keyframes ? b.way != .keyframes : b.way != .keyframes && a.name.localizedStandardCompare(b.name) == .orderedAscending }
        if found != goals { goals = found }
        if !goals.contains(where: { $0.id == goalID }) { goalID = goals.first?.id }
    }

    /// An animation whose keyframes can be walked through: it holds its whole scene, and its keyframes differ in numbers.
    private static func subject(of animation: AnimationScene) -> Subject? {
        guard animation.keyframes.count > 1, let type = animation.baseline?.geometry.fractalType ?? animation.fractalType, animation.baseline != nil,
              var space = WalkSpace(type, animation.embeddedFormula) else { return nil }
        let stops = animation.keyframes.compactMap { space.values(of: $0) }
        guard stops.count == animation.keyframes.count else { return nil }
        space.cover(stops)
        guard zip(stops, stops.dropFirst()).contains(where: { !space.isSame($0, $1) }) else { return nil }
        return Subject(scene: animation, space: space, stops: stops, isLive: false)
    }
    private func subject(to values: [Float], name: String) -> Subject? {
        // From where the last walk began, if that is what is on screen.
        let kept = showsOwn && subject?.isLive == true ? subject?.scene : nil
        guard var scene = kept ?? app.animationManager?.captureScene(name: ""), var start = scene.keyframes.first,
              var space = WalkSpace(scene.baseline?.geometry.fractalType ?? app.renderSettings.fractalType, scene.embeddedFormula),
              let from = space.values(of: start) else { return nil }
        space.cover([from, values])
        start.name = String(localized: "Start"); start.duration = 0
        var end = start; end.id = UUID(); end.name = name
        space.write(values, to: &end)
        scene.keyframes = [start, end]; scene.isLooping = true; scene.playbackMode = .pingPong
        scene.name = String(localized: "Walk to \(name)")
        return Subject(scene: scene, space: space, stops: [from, values], isLive: true)
    }

    // MARK: The search

    func walk() {
        guard !phase.isBusy, let goal = goals.first(where: { $0.id == goalID }), let manager = app.animationManager else { return }
        guard !manager.refusesCaptureForMissingContent() else { return }
        let found: Subject? = switch goal.way {
        case .scene(let values): subject(to: values, name: goal.name)
        case .keyframes: (subject?.scene.id == goal.id ? subject?.scene : manager.scenes.first { $0.id == goal.id } ?? manager.currentScene).flatMap(Self.subject(of:))
        }
        guard let found else { phase = .failed(String(localized: "This scene has no formula numbers to walk through.")); return }
        if manager.isPlaying { manager.stop() }
        subject = found; outcome = nil; isSaved = false; phase = .preparing
        let views = found.scene.keyframes.dropLast().map { Self.settings(of: found.scene, at: $0) }
        let eye = app.renderSettings.viewPosition, space = found.space, stops = found.stops, chance = tries
        tries += 1
        search = Task { [weak self] in
            let told: @Sendable (Phase) async -> Void = { [weak self] phase in await self?.tell(phase) }
            do {
                let legs = try await Self.search(views, eye: eye, space: space, stops: stops, chance: chance, tell: told)
                try Task.checkCancellation()
                self?.finish(Outcome(legs: legs))
            } catch is CancellationError {} catch WalkPictures.Problem.cannotDraw {
                self?.phase = .failed(String(localized: "The walker can't read this scene's shape."))
            } catch {
                self?.phase = .failed(String(localized: "The walk didn't work: \(error.localizedDescription)"))
            }
        }
    }
    func stop() { search?.cancel(); search = nil; phase = .idle }

    private func tell(_ now: Phase) { if phase.isBusy, !Task.isCancelled { phase = now } }
    private func finish(_ found: Outcome) { search = nil; outcome = found; phase = .done; show(walked: true) }

    nonisolated private static func search(_ views: [RenderSettingsSnapshot], eye: SIMD3<Float>, space: WalkSpace, stops: [[Float]], chance: UInt64,
                                           tell: @escaping @Sendable (Phase) async -> Void) async throws -> [PathWalker.Result] {
        var legs: [PathWalker.Result] = []
        for (i, view) in views.enumerated() {
            try Task.checkCancellation()
            let pictures = try await WalkPictures(view, eye: eye, space: space, base: stops[i])
            var walker = PathWalker(extent: space.numbers.map(\.extent), unlike: pictures.unlike) { try await pictures.look($0) }
            walker.random.state &+= chance
            walker.time = views.count > 1 ? .seconds(max(5, 30 / Double(views.count))) : .seconds(15)
            walker.report = { progress in
                switch progress {
                case .feeling(let steps): await tell(.feeling(steps: steps))
                case .bending(let tried, let kept): await tell(.bending(tried: tried, kept: kept))
                }
            }
            legs.append(try await walker.walk(from: space.place(stops[i]), to: space.place(stops[i + 1])))
        }
        return legs
    }

    /// The settings an animation shows at one of its keyframes, made aside: what is on screen does not change.
    static func settings(of scene: AnimationScene, at keyframe: AnimationKeyframe) -> RenderSettingsSnapshot {
        let settings = RenderSettings()
        settings.withPersistenceSuppressed {
            scene.baseline?.apply(to: settings, includePerformance: false, scope: .scene)
            settings.selectFormulaShader(scene.embeddedFormula)
            settings.isAnimationPlaying = true
            AnimationTransport().apply(keyframe, to: settings)
        }
        return settings.snapshot()
    }

    // MARK: The result

    /// Plays one of the two paths from its start. It is not in the library until it is saved.
    func show(walked: Bool) {
        guard let subject, let outcome, let manager = app.animationManager else { return }
        isWalked = walked
        let scene = Self.animation(subject.scene, space: subject.space, stops: subject.stops, outcome: outcome, walked: walked, seconds: subject.isLive ? seconds : nil)
        if manager.currentScene?.id == shownID { manager.stop() }
        shownID = scene.id; isSaved = false
        manager.currentScene = scene
        manager.play()
    }
    func save() {
        guard showsOwn, !isSaved, let manager = app.animationManager, let scene = manager.currentScene else { return }
        manager.importScene(scene); isSaved = true
    }
    /// Forgets a walk once something else is on screen.
    func forgetIfGone() {
        guard phase == .done, !showsOwn else { return }
        phase = .idle; outcome = nil; subject = nil; shownID = nil; refreshGoals()
    }

    /// `scene` with more keyframes between its own, which follow the paths. Everything else goes straight from one of its
    /// keyframes to the next. `seconds` is how long the whole takes, if not as long as its keyframes say.
    nonisolated static func animation(_ scene: AnimationScene, space: WalkSpace, stops: [[Float]], outcome: Outcome, walked: Bool, seconds: Double?) -> AnimationScene {
        var first = scene.keyframes[0]; first.id = UUID()
        var made = scene.copied(with: [first])
        for (i, leg) in outcome.legs.enumerated() {
            let from = scene.keyframes[i], to = scene.keyframes[i + 1], path = walked ? leg.walked : leg.straight
            let length = seconds ?? (to.duration > 0 ? to.duration : AnimationTimeline.defaultSegmentDuration)
            let isStill = path.places.first == path.places.last, steps = isStill ? 1 : outcome.legs.count > 1 ? 16 : 32
            for k in 1...steps {
                let t = Float(k) / Float(steps)
                var keyframe = k == steps ? to : from.interpolated(to: to, t: t)
                keyframe.id = UUID(); keyframe.duration = length / Double(steps)
                if !isStill { keyframe.easingType = .linear; keyframe.bezierHandle = .linear }
                if k < steps {
                    keyframe.name = String(localized: "Step \(k)")
                    let at = t * Float(path.places.count - 1), j = min(Int(at), path.places.count - 2)
                    space.write(space.values(PathWalker.mix(path.places[j], path.places[j + 1], at - Float(j)), over: stops[i]), to: &keyframe)
                }
                made.keyframes.append(keyframe)
            }
        }
        return made
    }
}
