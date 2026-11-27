# State core performance plan

Started 2026-11-26 on `codex/swift-architecture-refactor`. Goal: the state that
feeds every frame should be cheap to produce, fresh, and independent of the main
actor. Near parity is acceptable. Approved removals: the Buddhabrot renderer,
legacy/compatibility paths, SharePlay, the room-mesh environment SDF and the
Benchy SDF. Convolution stays. The earlier line-count refactor plan
(`SWIFT_ARCHITECTURE_REFACTOR.md`, its checklist, baseline and metrics script)
was removed in favour of this one.

## Measured cost

`ThresholdTests/StateCoreCostTests` prints the cost of one frame of state
evaluation (`STATE_CORE_COST`, `STATE_CORE_PARTS`). Debug build, Apple-silicon
Mac, 2026-11-26; Release is lower. A 90 Hz frame is 11,100 µs.

| | Before stage 3 | After stages 3, 5a, 6 |
|---|---:|---:|
| Frame, no modulation | 22 µs | 7 µs |
| Frame, audio-reactive | 40 µs | 32 µs |
| `snapshot()` | 2.9 µs | 2.6 µs |
| Smoothing pass | — | 1.4 µs |
| Phase/transition pass | — | 0.4 µs |

State evaluation is under 0.3% of a frame. The gain that matters from this plan
is freshness (stages 1 and 4: no frame waits for the main actor), not CPU time.
Frame time itself lives in the shaders.

## Where the cost was at the start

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

## Target shape (original; 5b not adopted)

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
| 1 | Evaluate frames on the render thread | Done; mac/iOS/visionOS build, mac tests pass |
| 2 | Remove the dormant Buddhabrot renderer | Done; mac/iOS/visionOS build, mac tests pass |
| 3 | Transient frame state lives in a `FrameDynamics` value behind the scene transaction | Done; mac tests pass |
| 4 | Keyframes sampled on the render thread from an immutable `AnimationTimeline`; main-actor evaluation deleted | Done; mac/iOS/visionOS build, mac tests pass |
| 5a | Recursive `os_unfair_lock` (cheaper, donates priority) replaces `NSRecursiveLock` | Done; mac tests pass |
| 5b | Command writes plus a per-frame UI mirror | Not done — see below |
| 6 | Skip per-frame work when nothing changed | Idle music reset skipped; section caches not built — see below |
| 7 | Remove approved extras: SharePlay, environment SDF, Benchy, legacy migration shims | See stage 7 section |

Nothing here has been run on a headset or a phone. Device checks still owed:
pinch-to-modulate and music response with the control window busy; start, pause,
stop and scene switch during playback; a non-looping animation reaching its end;
background/foreground.

### Stage 1 — render-thread evaluation

`SceneFrameCoordinator.frame` evaluates on the calling thread. The main actor
only services audio sources and transport follow-up through a coalesced task.
Evaluator state is guarded by the settings scene transaction. Requests less than
1 ms apart share one evaluation (several views). On macOS/iOS, if the viewport
draws on the main thread, evaluation is synchronous in the draw call.

### Stage 2 — Buddhabrot removal

Deleted `Threshold/Formulas/Buddhabrot/`, its `AppModel` settings and
persistence domain, the `ContentView` branch and its tests. A stale persisted
`"buddhabrot"` view mode falls back to raymarch.

### Stage 3 — `FrameDynamics`

Smoothing targets and velocities, cycle phases, kill-switch, orbit motion,
scene-transition easing, geometry-stability state, spring state and audio levels
moved from ~60 loose `_private` fields into one `FrameDynamics` value owned by
`RenderSettings` (`dynamics`). The smoothing code itself still lives in
`RenderSettings` because it writes authored and playback state in the same pass.

### Stage 4 — render-thread keyframes

`Animation/AnimationTransport.swift`:

- `AnimationTimeline` is an immutable value (keyframes, mode, looping, global
  easing). `advance` and `sample` are pure functions of it and a playhead; the
  previous two copies of the segment/easing logic in `AnimationManager` are gone.
- `AnimationTransport` holds the timeline, playhead, velocity and the
  change-gate baseline behind a `Mutex`. The evaluator advances it between music
  deposit and smoothing, on the render thread.
- `AnimationManager` keeps transport controls and editing. Its `playhead` is a
  view onto the transport; it republishes the timeline when the scene or easing
  changes. `serviceTransport()` (coalesced main-actor task) performs the stop
  when a non-looping timeline ends and refreshes `uiPlayhead` at ~15 Hz.
- `SceneFrameEvaluator.request`, main-actor `evaluate` and
  `THRESHOLD_MAIN_ACTOR_EVALUATION` are deleted.

Lock order: settings scene transaction, then the transport mutex.

Behaviour changes: a non-looping animation's stop lands one main-actor turn
after its last frame (the last keyframe holds meanwhile); a main-thread playhead
edit racing a render-thread advance can drop that one frame's advance.

### Stage 5 — locking

5a: `RecursiveUnfairLock` replaces `NSRecursiveLock`. Frame evaluation nests
hundreds of acquisitions; this and stage 6 cut the idle frame from 22 µs to
7 µs, and a waiting render thread now donates priority to a main-thread holder.

5b (commands + UI mirror) was not built. The frame transaction holds the lock
for about 7–32 µs per 11,100 µs frame, so a UI read can wait at most that long
and rarely does. Making writes asynchronous would break read-after-write on the
main thread at ~360 accessor sites and in the 637 tests that assume it, for no
measurable frame-time or responsiveness gain. What does block the render thread
for a visible time is a whole scene replacement, which stays a transaction by
design. Revisit only with a device trace showing settings-lock waits.

### Stage 6 — skip unchanged work

`MusicReactiveEngine.reset` now runs once after activity instead of every idle
frame. Section caches for formula and colour-scheme parameters were not built:
`snapshot()` is 2.6 µs in Debug, the colour block changes every frame anyway
(animation clock and phases), and the warp stack — the one expensive section —
was already cached.

### Stage 7 — approved removals

Removed:

- **SharePlay** — `Threshold/Collaboration/`, the `AppModel` session hooks,
  `ThresholdError.collaboration`, the `usedSharePlay` analytics field and the
  `com.apple.developer.group-session` entitlement.
- **Room-mesh environment SDF** — `EnvironmentSDFGrid` and its bake, and with it
  the whole Environment Scrunch / Surroundings feature that was its only
  consumer: the `envScrunch*` settings and preset fields, the Surroundings card,
  containment modes and controls, the `FC_HAS_ENVSCRUNCH` shader tail
  (function-constant slot 16 is left unused) and the `_ES` pipeline-key
  segment. `EnvScrunchParams` became `SceneFieldParams` and now carries only the
  scene-primitive records.
- **Benchy** — the primitive kind, shader sampler, GPU asset,
  `Resources/Benchy.sdfbin` and `Scripts/generate_benchy_sdf.cpp`. A saved scene
  that references Benchy still decodes; the unknown primitive is dropped.
- **One-time migrations** — the flagged `SettingsPersistence` config and legacy
  music-key migrations, the two `AppModel` gesture migrations, the Mac launcher
  preference migration, the `NavigationStore` legacy-key import, the V1
  transformation-unlock store, the `presets.json` / `animation_scenes.json`
  blob migrations, the one-off `w`-scene edge-detection fix and the legacy
  `boundingShapeFogEnabled` Bool key.

Kept:

- `SceneReconstructionProvider` and its mesh task, because the mesh also feeds
  the `meshRoomBounds` fallback that Bound to Space uses until room tracking
  converges. `EnvironmentRoomBounds` moved to its own file.
- Every legacy scene-format branch the bundled examples need: the flat preset
  fields (most `.threshscene` files have no `sceneState`), the
  `mandelboxSphereProjection` type, the reserved "Screen only" / "Mac only"
  tags, the mappings-only `musicReactiveMappings` path, the legacy file
  extensions and the "Music Presets" root.
- Kept as unsure: `AnimationScene` backward-compatible decode, the legacy
  bundled-catalog marker prefix, the decode-only navigation routes and the
  `RenderSettings` init that seeds the quality domain.

Behaviour change: four bundled scenes were authored with Environment Scrunch on
(`Mixed/Goop`, `Mixed/Jelly bulb`, `Mixed/Inverted jelly bulb`,
`Scenes/Goop_again_66E632EF`). They still load, and decode to the same values
apart from the dropped `envScrunch*` keys, but on visionOS they no longer
conform to the scanned room. They are also no longer hidden outright on
Mac/iOS; they now follow only the Mixed-scenes opt-in.
