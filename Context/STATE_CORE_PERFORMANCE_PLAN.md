# State core performance plan

Started 2026-11-26 on `codex/swift-architecture-refactor`. This sits alongside
[`SWIFT_ARCHITECTURE_REFACTOR.md`](SWIFT_ARCHITECTURE_REFACTOR.md), whose goal is
line reduction with full parity. This plan has a different goal: the state that
feeds every frame should be cheap to produce, fresh, and independent of the main
actor. Near parity is acceptable. Approved removals: the Buddhabrot renderer,
legacy/compatibility paths, SharePlay, the room-mesh environment SDF and the
Benchy SDF. Convolution stays.

**Nothing in this plan has been compiled or run.** The edits were made without
access to Xcode. Each stage below lists what to build and which tests to run
before trusting it.

## Where the cost is today

1. **Frames wait for the main actor.** `SceneFrameEvaluator.request` scheduled a
   main-actor task and returned the previous completed frame. Every parameter a
   frame used was at least one frame old, and older whenever SwiftUI was busy.
   Hand pinch, music modulation and smoothing all took that path.
2. **One recursive lock guards everything.** `RenderSettings` is 4,300 lines
   with about 360 `withLock` sites. Authored scene state, device preferences,
   smoothing state, modulation offsets, shader selection and gesture flags share
   one lock, so a UI read, a gesture write and a frame snapshot all contend.
3. **The snapshot is rebuilt from scratch each frame** under that lock, including
   formula-parameter composition and colour-scheme parameter packing, whether or
   not anything changed.
4. **Evaluation state is spread across types.** Smoothing lives in
   `RenderSettings`, layer stacks in `ParameterPipeline`, envelopes in
   `MusicReactiveEngine`, keyframes in `AnimationManager` (main actor).

## Target shape

```
UI / gestures / audio / animation  --commands-->  FrameState (render-owned)
                                                     |  evaluate (render thread)
                                                     v
                                              immutable snapshot --> encoders
                                                     |
                                                     v
                                    UI mirror (main actor, display cadence)
```

- Authored scene state is a value (`SceneState` already exists). The render side
  owns the live copy plus all transient state (smoothing, offsets, phases).
- Writers send commands; they do not take the frame lock.
- The UI reads a mirror published once per frame instead of locking live state.
- Animation keyframes are sampled as a pure function of time on the render
  thread; the main-actor `AnimationManager` keeps transport and editing only.

## Stages

| # | Stage | Status |
|---|---|---|
| 1 | Evaluate frames on the render thread when keyframe playback is not running | Done, unverified |
| 2 | Remove the dormant Buddhabrot renderer | Done, unverified |
| 3 | Move transient frame state (smoothing targets/velocities, phases, orbit, transitions, audio levels) out of `RenderSettings` into a render-owned `FrameDynamics` value behind the same transaction | Not started |
| 4 | Sample keyframes on the render thread from an immutable `AnimationTimeline` value; playback then uses the live path too and `request`/main-actor evaluation is deleted | Not started |
| 5 | Replace per-property locked accessors with command writes plus a per-frame UI mirror; the recursive lock shrinks to scene replacement | Not started |
| 6 | Cache snapshot sections by dirty generation (formula params, colour-scheme params, warp stack already cached) | Not started |
| 7 | Remove approved extras: SharePlay, environment SDF, Benchy, legacy migration shims | Not started |

### Stage 1 — render-thread evaluation (done, unverified)

`SceneFrameCoordinator.frame` now calls `SceneFrameEvaluator.evaluateLive` on the
calling thread unless `settings.isAnimationPlaying`. Music modulation, smoothing,
limit flash, colour transitions and the snapshot are computed for the frame being
encoded. The main actor only services audio sources (`AudioHub.updateFrame`)
through a coalesced task. Keyframe playback keeps the previous main-actor path,
because the transport must run between music deposit and smoothing.

- Evaluator state (`previousTime`, `music`, `generation`) is now guarded by the
  settings scene transaction instead of main-actor isolation.
- `resetClock` sets a flag consumed by the next evaluation.
- Requests less than 1 ms apart share one evaluation (several views).
- `THRESHOLD_MAIN_ACTOR_EVALUATION=1` restores the old behaviour for A/B.
- `AppModel.audioHub` became `nonisolated let`.

Verify: `Scripts/build.sh mac`, `vision`, `ios`; then
`SceneFrameEvaluatorTests`, `AnimationKeyframeBatchTests`,
`ParameterCompositionTests`, `MusicReactiveIsolationTests`, `AudioHubTests`.
On device: pinch-to-modulate and music response with the control window busy;
start/stop animation playback mid-gesture; background/foreground.

Known behaviour change: on macOS/iOS, if the viewport draws on the main thread,
evaluation is now synchronous in the draw call rather than one task later.

### Stage 2 — Buddhabrot removal (done, unverified)

Deleted `Threshold/Formulas/Buddhabrot/` (renderer, controls, shaders, types),
its `AppModel` settings and persistence domain, the `ContentView` branch, the
`ShaderTypes.h` include, two embed-input entries and two persistence tests. The
renderer was already never constructed. A stale persisted `"buddhabrot"` view
mode still falls back to raymarch. The stored `cfg.buddhabrot` defaults blob is
left in place, unread.

Verify: all three platform builds, `Scripts/build.sh embeds`,
`EmbedFreshnessTests`, `SceneStatePersistenceTests`.
`Context/SwiftRefactorBaseline.json` still lists the deleted files as baseline.
