import Foundation
import Synchronization
/// Platform input is a value, never a view, tracking session, or application model.
struct SceneFrameInput: Sendable {
    let timestamp: TimeInterval
    var mixedImmersion = false
    /// nil means this renderer has no hand-input capability, rather than six
    /// tracked fingers which happen to be released.
    var fingers: BandLevels? = nil
}

/// The settings, playback flag and clock travel together to every render backend.
struct EvaluatedSceneFrame: Sendable {
    let settings: RenderSettingsSnapshot
    let sceneGeneration: UInt64
    let timestamp: TimeInterval
    let deltaTime: TimeInterval
    let animationPlaying: Bool

    static func capture(_ settings: RenderSettings, at timestamp: TimeInterval,
                        deltaTime: TimeInterval = 0) -> Self {
        settings.withSceneTransaction {
            Self(settings: settings.snapshot(), sceneGeneration: settings.sceneLoadGeneration,
                 timestamp: timestamp, deltaTime: deltaTime,
                 animationPlaying: settings.isAnimationPlaying)
        }
    }
}

/// One evaluator per scene session. The evaluator itself has no dependency on
/// AppModel, SwiftUI, Metal or a device.
///
/// `evaluate` runs on the CALLING (render) thread: music modulation, keyframe
/// sampling, smoothing and the snapshot are computed for the frame being
/// encoded, so nothing a frame displays waits for the main actor.
///
/// Evaluation state (`previousTime`, `music`, `generation`) is guarded by the
/// settings scene transaction: it is only touched inside
/// `settings.withSceneTransaction`. Publication state uses Mutex.
final class SceneFrameEvaluator: @unchecked Sendable {
    private struct Published {
        var completed: EvaluatedSceneFrame?
        var serviceScheduled = false
        var clockReset = false
    }
    nonisolated init() {}

    private let requests = Mutex(Published())
    // Guarded by the settings scene transaction (see the type comment).
    private var previousTime: TimeInterval?
    private lazy var music = MusicReactiveEngine()
    private var generation: UInt64?

    /// Requests closer together than this share one evaluation (several views
    /// of one session in the same display refresh).
    private static let minimumInterval: TimeInterval = 0.001

    /// The clock itself is reset by the next evaluation, inside its settings
    /// transaction, so this never races a render-thread evaluation.
    func resetClock() {
        requests.withLock { state in
            state.completed = nil
            state.clockReset = true
        }
    }

    /// Coalesced main-actor servicing for work that cannot leave the main actor
    /// (audio source envelopes, transport follow-up).
    func scheduleService(_ body: @escaping @MainActor @Sendable () -> Void) {
        let shouldSchedule = requests.withLock { state -> Bool in
            guard !state.serviceScheduled else { return false }
            state.serviceScheduled = true
            return true
        }
        guard shouldSchedule else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.requests.withLock { $0.serviceScheduled = false }
            body()
        }
    }

    /// Evaluate this frame on the calling thread and publish it; safe from any
    /// thread. `advanceAnimation` receives actual elapsed time AFTER music
    /// offsets are deposited, so a keyframe batch composes this frame's
    /// base + manual + audio values, and BEFORE smoothing.
    func evaluate(_ input: SceneFrameInput, settings: RenderSettings,
                  pipeline: ParameterPipeline, audio: AudioFeatureSnapshot,
                  advanceAnimation: (TimeInterval) -> Void = { _ in }) -> EvaluatedSceneFrame {
        let published = requests.withLock { $0.completed }
        let frame: EvaluatedSceneFrame = settings.withSceneTransaction {
            if let published, let previousTime = self.previousTime,
               published.sceneGeneration == settings.sceneLoadGeneration,
               input.timestamp.isFinite,
               input.timestamp - previousTime < Self.minimumInterval {
                return published
            }
            return evaluateLocked(input, settings: settings, pipeline: pipeline,
                                  audio: audio, advanceAnimation: advanceAnimation)
        }
        requests.withLock { $0.completed = frame }
        return frame
    }

    func latestCompletedFrame() -> EvaluatedSceneFrame? {
        requests.withLock { $0.completed }
    }

    /// Call only inside `settings.withSceneTransaction`.
    private func evaluateLocked(_ input: SceneFrameInput, settings: RenderSettings,
                                pipeline: ParameterPipeline, audio: AudioFeatureSnapshot,
                                advanceAnimation: (TimeInterval) -> Void) -> EvaluatedSceneFrame {
        let clockReset = requests.withLock { state -> Bool in
            let reset = state.clockReset
            state.clockReset = false
            return reset
        }
        if clockReset { previousTime = nil }
        let requestedTime = input.timestamp.isFinite ? input.timestamp : (previousTime ?? 0)
        let now = max(previousTime ?? requestedTime, requestedTime)
        let elapsed = previousTime.map { max(0, now - $0) } ?? 0
        previousTime = max(previousTime ?? now, now)
        // Bound integrators after suspension; the animation transport still
        // receives actual elapsed time, so a slow UI cannot slow down a song.
        let integrationDelta = Float(min(elapsed, 1.0 / 15.0))
        if generation != settings.sceneLoadGeneration {
            // The new scene is already authoritative. Discard old layer
            // history WITHOUT writing outgoing values over the new scene.
            pipeline.prepareForScene(settings.sceneLoadGeneration)
            music.discardState()
            generation = settings.sceneLoadGeneration
        }
        updateMusic(input: input, settings: settings, pipeline: pipeline,
                    audio: audio, deltaTime: integrationDelta, timestamp: now)
        advanceAnimation(elapsed)
        #if os(visionOS)
        pipeline.advancePowerSmoothing(at: now, settings: settings)
        #endif
        // The keyframe batch establishes animated targets before smoothing
        // folds manual offsets into them. Reversing these steps erases a
        // manual geometry adjustment every frame during playback.
        settings.interpolateToTargets(deltaTime: integrationDelta)
        settings.updateLimitFlash(deltaTime: integrationDelta)
        settings.updateColorSchemeTransition(deltaTime: integrationDelta,
                                              mixedImmersionActive: input.mixedImmersion)
        return EvaluatedSceneFrame.capture(settings, at: now, deltaTime: elapsed)
    }

    private func updateMusic(input: SceneFrameInput, settings: RenderSettings,
                             pipeline: ParameterPipeline, audio: AudioFeatureSnapshot,
                             deltaTime: Float, timestamp: TimeInterval) {
        let isAudioMode = settings.lightingMode == .audioReactive
            || settings.lightingMode == .visualizer || settings.fractalAudioReactiveEnabled
            || (settings.orbitEnabled && settings.orbitBeatReactive)
        let hasAudio = isAudioMode && audio.isActive && audio.mixed.isFinite
        var bands = input.fingers ?? BandLevels()
        func pinch(_ value: Float) -> Float { value.isFinite ? min(1, max(0, value)) : 0 }
        bands.leftIndexPinch = pinch(bands.leftIndexPinch)
        bands.leftMiddlePinch = pinch(bands.leftMiddlePinch)
        bands.leftRingPinch = pinch(bands.leftRingPinch)
        bands.rightIndexPinch = pinch(bands.rightIndexPinch)
        bands.rightMiddlePinch = pinch(bands.rightMiddlePinch)
        bands.rightRingPinch = pinch(bands.rightRingPinch)
        let features = audio.mixed
        bands.bass = hasAudio ? AudioBandMapping.scaledLevel(features.bass, sensitivity: settings.bassSensitivity) : 0
        bands.mid = hasAudio ? AudioBandMapping.scaledLevel(features.mid, sensitivity: settings.midSensitivity) : 0
        bands.treble = hasAudio ? AudioBandMapping.scaledLevel(features.treble, sensitivity: settings.trebleSensitivity) : 0
        bands.beat = hasAudio ? AudioBandMapping.scaledLevel(features.onset, sensitivity: settings.beatSensitivity) : 0
        bands.overall = hasAudio ? AudioBandMapping.scaledLevel(features.overall, sensitivity: 1) : 0
        settings.bassLevel = bands.bass
        settings.midLevel = bands.mid
        settings.trebleLevel = bands.treble
        settings.beatIntensity = bands.beat
        settings.audioLevel = bands.overall
        let hasFingers = input.fingers != nil && settings.hasEnabledFingerInputMapping
        if settings.fractalAudioReactiveEnabled && (hasAudio || hasFingers) {
            music.process(bandLevels: bands, settings: settings, deltaTime: deltaTime,
                          pipeline: pipeline, timestamp: timestamp)
        } else {
            music.reset(settings: settings, pipeline: pipeline)
        }
    }
}
