import Foundation
import Synchronization

/// What playback samples: an immutable value published by the main-actor
/// `AnimationManager` whenever the scene, its keyframes or the global easing
/// change. Sampling is a pure function of this value and a playhead.
struct AnimationTimeline: Sendable {
    static let defaultSegmentDuration: TimeInterval = 2.0

    var keyframes: [AnimationKeyframe]
    var mode: AnimationPlaybackMode = .forward
    var isLooping = false
    var globalEasing: EasingFunction = .smooth
    /// Legacy "mandelboxSphereProjection" scenes drive projection from formula
    /// params[4]/[5] every frame.
    var legacyMandelboxSphereProjection = false

    init(scene: AnimationScene, globalEasing: EasingFunction) {
        keyframes = scene.keyframes
        mode = scene.playbackMode
        isLooping = scene.isLooping
        self.globalEasing = globalEasing
        legacyMandelboxSphereProjection = scene.legacyMandelboxSphereProjection
    }

    /// The segment is keyed to the later keyframe regardless of direction, so
    /// forward and reverse legs take the same time.
    func segmentDuration(from: Int, to: Int) -> TimeInterval {
        let duration = keyframes[max(from, to)].duration
        return duration > 0 ? duration : Self.defaultSegmentDuration
    }

    /// Next target keyframe from `fromIndex`, handling loop and ping-pong
    /// bounce. nil when a non-looping animation runs off the end.
    func nextIndex(from fromIndex: Int, goingForward: Bool) -> (to: Int, goingForward: Bool)? {
        let count = keyframes.count
        if goingForward {
            let next = fromIndex + 1
            if next < count { return (next, true) }
            switch mode {
            case .forward: return isLooping ? (0, true) : nil
            case .pingPong: return fromIndex >= 1 ? (fromIndex - 1, false) : nil
            case .reverse: return (next, true)
            }
        }
        let next = fromIndex - 1
        if next >= 0 { return (next, false) }
        switch mode {
        case .reverse: return isLooping ? (count - 1, false) : nil
        case .pingPong: return fromIndex + 1 < count ? (fromIndex + 1, true) : nil
        case .forward: return (next, false)
        }
    }

    private func direction(_ playhead: AnimationPlayhead) -> Bool {
        mode == .forward ? true : (mode == .reverse ? false : playhead.isGoingForward)
    }

    private func interpolate(from: Int, to: Int, progress: Float) -> AnimationKeyframe {
        let target = keyframes[to]
        // Easing is always the destination keyframe's; the global easing can only
        // promote a .bezier keyframe to spline interpolation.
        let easing = target.easingType
        if easing.usesSplineInterpolation || (globalEasing.usesSplineInterpolation && easing == .bezier) {
            return CatmullRomSpline.interpolateKeyframes(keyframes, fromIndex: from, toIndex: to,
                                                         t: progress, isLooping: isLooping)
        }
        let eased = easing.usesBezierHandles
            ? CubicBezier.evaluate(progress, handle: target.bezierHandle) : easing.apply(progress)
        return keyframes[from].interpolated(to: target, t: eased)
    }

    /// The keyframe at `playhead`, without moving it.
    func sample(at playhead: AnimationPlayhead) -> AnimationKeyframe? {
        guard keyframes.count >= 2 else { return keyframes.first }
        let from = min(max(playhead.currentKeyframeIndex, 0), keyframes.count - 1)
        guard let next = nextIndex(from: from, goingForward: direction(playhead)) else { return keyframes[from] }
        let duration = segmentDuration(from: from, to: next.to)
        return interpolate(from: from, to: next.to,
                           progress: Float(min(max(playhead.elapsedInSegment / duration, 0), 1)))
    }

    /// Advance `playhead` by `delta` seconds of timeline time, carrying excess
    /// time across segments. nil when playback ran off the end.
    func advance(_ playhead: inout AnimationPlayhead, by delta: TimeInterval) -> AnimationKeyframe? {
        guard keyframes.count >= 2 else { return nil }
        playhead.elapsedInSegment += delta
        // The stored index can point past the end after a keyframe delete while
        // playing: restart at the clamped keyframe instead of carrying stale time.
        var from = min(max(playhead.currentKeyframeIndex, 0), keyframes.count - 1)
        if from != playhead.currentKeyframeIndex {
            playhead.currentKeyframeIndex = from
            playhead.elapsedInSegment = 0
        }
        guard var next = nextIndex(from: from, goingForward: direction(playhead)) else { return nil }
        playhead.isGoingForward = next.goingForward
        var duration = segmentDuration(from: from, to: next.to)
        while playhead.elapsedInSegment >= duration {
            playhead.elapsedInSegment -= duration
            playhead.currentKeyframeIndex = next.to
            from = next.to
            guard let following = nextIndex(from: from, goingForward: next.goingForward) else { return nil }
            next = following
            playhead.isGoingForward = next.goingForward
            duration = segmentDuration(from: from, to: next.to)
        }
        return interpolate(from: from, to: next.to, progress: Float(playhead.elapsedInSegment / duration))
    }
}

/// Playback state shared between the main-actor `AnimationManager` (transport
/// controls, editing) and the render thread (per-frame sampling).
///
/// Lock order: settings scene transaction, then this mutex. `advance` and
/// `apply` are called inside the settings transaction; every other member
/// touches only this mutex and never calls into settings.
final class AnimationTransport: Sendable {
    private struct State {
        var timeline: AnimationTimeline?
        var playhead = AnimationPlayhead()
        var velocity = 1.0
        var iterationBudgetOverridden = false
        /// Raw input for change-gated effect writes; live settings include
        /// gesture/music modulation and cannot serve as the comparison baseline.
        var lastApplied: AnimationKeyframe?
        var reachedEnd = false
    }
    private let state = Mutex(State())

    var playhead: AnimationPlayhead {
        get { state.withLock { $0.playhead } }
        set { state.withLock { $0.playhead = newValue; $0.reachedEnd = false } }
    }
    var timeline: AnimationTimeline? {
        get { state.withLock { $0.timeline } }
        set { state.withLock { $0.timeline = newValue } }
    }
    /// Playback speed × attached-song fade.
    var velocity: Double {
        get { state.withLock { $0.velocity } }
        set { state.withLock { $0.velocity = newValue } }
    }
    var iterationBudgetOverridden: Bool {
        get { state.withLock { $0.iterationBudgetOverridden } }
        set { state.withLock { $0.iterationBudgetOverridden = newValue } }
    }

    /// Force the next keyframe to re-assert every change-gated effect.
    func resetEffectCache() { state.withLock { $0.lastApplied = nil } }

    /// True once after playback ran off the end of a non-looping timeline; the
    /// main actor then performs the actual stop.
    func consumeReachedEnd() -> Bool {
        state.withLock { state in
            defer { state.reachedEnd = false }
            return state.reachedEnd
        }
    }

    /// Advance by `deltaTime` and write the sampled keyframe. Call inside the
    /// settings scene transaction, after music offsets are deposited and before
    /// smoothing.
    func advance(by deltaTime: TimeInterval, settings: RenderSettings) {
        let activity = Double(settings.animationActivityFactor)
        let sampled = state.withLock { state -> (AnimationKeyframe, AnimationKeyframe?, Bool, Bool)? in
            guard state.playhead.state == .playing, !state.reachedEnd, let timeline = state.timeline,
                  timeline.keyframes.count >= 2 else { return nil }
            guard let keyframe = timeline.advance(&state.playhead, by: deltaTime * state.velocity * activity) else {
                state.reachedEnd = true
                return nil
            }
            defer { state.lastApplied = keyframe }
            return (keyframe, state.lastApplied, state.iterationBudgetOverridden,
                    timeline.legacyMandelboxSphereProjection)
        }
        guard let (keyframe, previous, budgetOverridden, legacyProjection) = sampled else { return }
        Self.write(keyframe, previous: previous, budgetOverridden: budgetOverridden,
                   legacyProjection: legacyProjection, to: settings)
    }

    /// Write `keyframe` immediately (jump, first frame of playback).
    func apply(_ keyframe: AnimationKeyframe, to settings: RenderSettings) {
        let (previous, budgetOverridden, legacyProjection) = state.withLock { state in
            defer { state.lastApplied = keyframe }
            return (state.lastApplied, state.iterationBudgetOverridden,
                    state.timeline?.legacyMandelboxSphereProjection ?? false)
        }
        Self.write(keyframe, previous: previous, budgetOverridden: budgetOverridden,
                   legacyProjection: legacyProjection, to: settings)
    }

    /// Change-gated effect writes run first as ordinary setters (they fire once
    /// per keyframe change); the unconditional per-frame values then land on top
    /// through one batched write.
    private static func write(_ keyframe: AnimationKeyframe, previous: AnimationKeyframe?,
                              budgetOverridden: Bool, legacyProjection: Bool, to settings: RenderSettings) {
        settings.withPersistenceSuppressed {
            keyframe.applyVisualOverrides(to: settings, previous: previous)
            let projection: (blend: Float, radius: Float)? = {
                guard legacyProjection, let values = keyframe.formulaParamValues, values.count > 5 else { return nil }
                return (values[4], values[5])
            }()
            settings.applyAnimationKeyframeBatch(.init(
                minDistance: keyframe.minDistance,
                foldingLimit: keyframe.foldingLimit,
                sphereRadius: keyframe.sphereRadius,
                fractalScale: keyframe.fractalScale,
                scale: keyframe.scale,
                position: keyframe.position,
                detailScale: keyframe.detailScale,
                worldRotation: keyframe.worldRotation,
                // A manual iteration-budget edit wins until the next scene switch.
                baseFractalIterations: budgetOverridden ? nil : keyframe.baseFractalIterations,
                baseMaxRaySteps: budgetOverridden ? nil : keyframe.baseMaxRaySteps,
                formulaParamValues: keyframe.formulaParamValues,
                legacyProjectionBlend: projection?.blend,
                legacyProjectionRadius: projection?.radius,
                hueSpeedBase: keyframe.hueRotationEffect?.speed,
                glowIntensityBase: keyframe.glowEffect?.intensity,
                bloomStrengthBase: keyframe.bloomEffect?.strength,
                fogIntensityBase: keyframe.fogEffect?.intensity,
                saturationBase: keyframe.colorSchemeSaturation
            ))
        }
    }
}
