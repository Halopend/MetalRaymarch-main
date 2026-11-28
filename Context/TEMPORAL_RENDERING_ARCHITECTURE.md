# Temporal rendering architecture proposal

> **Status (2026-11-28): PROPOSED, nothing built.** No go/no-go decision recorded.
> Every number below is quoted from [`PERF_PUSH.md`](../PERF_PUSH.md) or
> [`NINETY_FPS_PLAN.md`](NINETY_FPS_PLAN.md) (Mac harness). There are still no
> Vision Pro measurements in [`PERF_LOG.jsonl`](../PERF_LOG.jsonl). Expected
> gains in this document are hypotheses to be measured, not claims.

## Summary

Stop treating each frame as a finished image. Today every frame recomputes every
pixel's march and lighting from scratch, at whatever resolution the GPU can
afford, so lowering resolution is the only way to raise frame rate. This proposal
makes each frame add a little to an image that keeps sharpening over time. Image
clarity comes from accumulating samples over many frames; frame rate comes from
computing fewer *new* samples per frame, without showing fewer pixels.

It builds on machinery that already exists — the march guide, Mac motion vectors
and jitter, the adaptive governor, the perf gate — rather than replacing it.

## 1. Why lowering quality is the only lever today

- **The whole frame is one shader.** `fragmentMain` (`Shaders/Rendering/FragmentRaymarch.h`)
  marches the ray, estimates the normal (`GetNormal`), traces the shadow ray and
  shades (`ShadeSurface`, `Shaders/Rendering/Lighting.h`) in a single pass.
  PERF_PUSH measured both heavy scenes as about 70% arithmetic-bound and limited
  by register pressure. Cost scales with pixel count, so pixel count is the only
  control left.
- **Lighting is a large, repeated share of the frame.** Stress test, accel-on
  1080p (`Baselines/mac-ablation-2026-07-25.json`): the shading tail was 12.0 of
  29.1 ms (41%) — shadows 6.2 ms, normals 4.9 ms, colour 0.7 ms. The N·L shadow
  skip later cut shadows to 4.3 ms. On Bulatov the tail is about 2.9 ms. Every
  pixel pays it every frame, even when nothing changed.
- **On Vision Pro, nothing builds detail up over time.** The governor
  (`AdaptiveRenderQualityController`) lowers `layerRenderer.renderQuality` from the
  user's ceiling (max 0.7, default 0.33) down to a floor of 0.05
  (`QualityConfig.visionMinRenderQuality`). Fewer pixels are shaded and the
  compositor scales them up. There is no history buffer, so lost detail is lost.
- **On the Mac, the temporal upscaler gets a weak input.** The viewport already
  jitters and builds motion vectors (`Shaders/Temporal/MotionVectors.h`) for
  `MTLFXTemporalScaler`, but feeds it 8-bit sRGB colour
  (`ViewportTemporalUpscaler.swift`). Lighting is still recomputed in full every
  frame; only the final colour is reused.
- **Reuse across frames already works where it is applied.** The march guide
  (`MarchGuide.swift`, `Shaders/Temporal/MarchGuide.h`) cuts Bulatov from
  10.15 ms cold to 4.24 ms with a still camera (Mac, fastest frame), and to
  5.54 ms when orbiting at 0.2°/frame. It is the strongest evidence for this
  direction, but it only covers the march, not lighting or the image.

## 2. Target pipeline

```
 ┌─ Visibility pass ───┐   ┌─ Shading pass ─────┐   ┌─ Temporal resolve ───┐
 │ jittered rays,      │ → │ normal, shadow,    │ → │ reproject history,   │ → display
 │ warm-started march  │   │ AO at their own    │   │ accumulate, clamp,   │
 │ → G-buffer          │   │ rate (1/N px/frame)│   │ upscale (HDR)        │
 │ (t, iter, ID, mv)   │   │ + lighting history │   │                      │
 └─────────────────────┘   └────────────────────┘   └──────────────────────┘
```

### 2.1 Split visibility from shading (PERF_PUSH item 9 / Phase 2)

Split the single pass into a march pass that writes a small G-buffer and a
separate shading pass.

- G-buffer, first cut: hit distance `t`, iteration count, material/orbit-trap
  value, motion vector. Whether to store the normal or recompute it in the
  shading pass is a measured choice (PERF_PUSH already lists both).
- Why it helps by itself: the march loop no longer carries the shading state's
  registers, which is the lever PERF_PUSH identifies for the 70% arithmetic share.
- Why everything else needs it: shading can only run at its own rate (2.3) once it
  is a separate pass.
- Acceptance: PNGs identical to today's (the split changes only where work runs,
  not its maths).

### 2.2 HDR end to end

Render the visibility and shading output to `rgba16Float`, resolve and upscale in
linear space, and tonemap once at the end. Temporal blending is only correct in
linear light; it also removes banding that accumulation would otherwise lock in.
On the Mac this replaces the sRGB 8-bit input to MetalFX.

### 2.3 Lighting at its own rate

Normals and shadows are the largest repeated cost. Recompute them for a rotating
subset of pixels each frame (start with 1 in 4) and reproject the rest from a
lighting history buffer.

- Shadow rays can additionally be shared across 2×2 pixel groups and upsampled
  with a depth-aware filter.
- When something invalidates lighting — geometry change, light move, hand
  interaction — raise the refresh rate locally. Use the same tests the march
  guide already applies: `MarchGuide.sameGeometry`, `bandCovers`, and the hand
  bounds (`marchGuideHandLimits`).
- Expected effect: most of the shading cost moves off the steady-state frame for
  still or slowly moving views. To be measured with the existing ablation modes.

### 2.4 Temporal accumulation as the main source of clarity

Shift each frame's rays by a different sub-pixel offset, reproject the previous
result using hit depth, and blend, with neighbourhood colour clamping and
disocclusion rejection to prevent ghosting.

- Fractal geometry is mostly static between frames, so reprojecting from depth is
  exact everywhere except disocclusions.
- A still view converges to a supersampled image. A slowly moving head — the
  normal case on Vision Pro — keeps most of its history.
- This replaces "show fewer pixels" with "compute fewer new samples per frame".

### 2.5 Reprojected hit start (extending the march guide)

The guide stores how far each cell's rays travelled through open space. Add a
per-pixel step: reproject last frame's hit distance and start a short refinement
march just before it.

- With a still camera, most hit rays would need a few steps instead of the 13.7
  steps per hit ray measured on Bulatov with the guide today.
- The guide's band logic, safety bubble and 3× parallax pull-back already handle
  the hard correctness cases; this reuses them.
- Watch the cases the guide notes already flag: thin walls inside the safety
  bubble, and fast locomotion (1°/frame orbit gets nothing from the guide today).

### 2.6 Spend effort by screen region on Vision Pro

Keep `renderQuality` high and change what the governor controls: per-region step
budget, shading rate and accumulation rate. The periphery tolerates fewer steps
and more reuse, and already gets fewer pixels from the compositor's rasterization
rate map. Resolution becomes the last thing to drop, not the first.

## 3. Phases

Each phase lands behind a toggle, is measured on its own (one lever per
measurement), and is then promoted or deleted, per PERF_PUSH's standing rules.

| Phase | Work | Success looks like |
|---|---|---|
| 0 | First Vision Pro baseline in `PERF_LOG.jsonl` (PERF_PUSH item 1) | Device numbers exist to compare against |
| 1 | Split visibility and shading (2.1) | `perf-gate.sh` PNGs unchanged; `gpuMsAvg` down on Bulatov |
| 2 | HDR + temporal resolve on the Mac (2.2, 2.4), replacing the sRGB MetalFX input | Same frame time, visibly sharper at the same render scale |
| 3 | Lighting at its own rate (2.3) + reprojected hit start (2.5) | Shading and march cost well below today's share with a still or slow camera |
| 4 | Port the resolve to the visionOS rate-map path; governor steers budgets instead of resolution (2.6) | Heavy scenes hold 90 fps (`gpuMsP95` ≤ 11.1 ms) at a higher Render Quality |

## 4. Risks and open questions

- **Changing geometry defeats reprojection.** Music-driven parameters, animated
  warps and hands change the geometry itself, not just the camera. Those regions
  need per-pixel rejection, and a scene that animates constantly gains little
  from history. It still gets the Phase 1 speedup.
- **Stereo.** Each eye needs its own history, as the march guide already has.
  Both eyes must use matching jitter so they don't shimmer differently.
- **visionOS resolve in rate-map space.** Not yet checked: whether
  `MTLFXTemporalScaler` accepts the compositor's rasterization rate maps. Plan
  for a custom resolve on that path.
- **Perf-gate references.** Converged temporal output will not be byte-identical
  to today's PNGs. Keep a cold capture mode with accumulation off for the gate,
  as `THRESHOLD_BENCHMARK_MARCH_GUIDE` does for the guide.
- **Harness noise.** Compare warm, history-dependent configs on `gpuMsMin` and
  evaluation counts, not averages (PERF_PUSH, harness caveats 2026-11-27).
- **Interaction with the rebuild decision.** [`REBUILD_ARCHITECTURE.md`](REBUILD_ARCHITECTURE.md)
  uses "does deferred shading land acceptably in the current tree" as a go/no-go
  input. Phase 1 answers that question.
