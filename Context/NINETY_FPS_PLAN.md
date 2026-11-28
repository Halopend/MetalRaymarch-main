# Threshold 90 fps implementation plan (synthesised from the verified candidates)

## Guide band and moving-camera lookup (2026-11-27, night)

Four changes to the march guide, all in the shared shader code, so they apply to the Mac/iPad viewport and to the visionOS compositor. Measured on the Mac only: "Bulatov Limit Set", 1920x1080, Debug, accel-on. **Not run on a headset.**

A new harness counter made this measurable: `THRESHOLD_BENCHMARK_ALL_STEPS=1` logs primary-march distance evaluations per ray over all 2.07 M pixels. It showed that with the guide reading, hit rays were only about 40% of the remaining march; the rest was 413,000 sky rays near the object marching 18 evaluations each, plus 1.35 M pure-sky rays paying one evaluation each for nothing.

| Bulatov, accel-on | Evaluations per ray, before | after | Fastest frame, before | after |
|---|---|---|---|---|
| Still camera | 7.10 | 4.19 | 5.45 ms | 4.24 ms |
| Orbit 0.02 deg per frame | 8.57 | 4.81 | 6.10 ms | 4.52 ms |
| Orbit 0.2 deg per frame | 12.01 | 8.62 | 6.52 ms | 5.54 ms |
| Orbit 1 deg per frame | 16.9 | 16.9 | 8.4 ms | 8.4 ms |
| Guide never read (cold) | 18.81 | 18.81 | 10.15 ms | 10.14 ms |

Steps per hit ray, still camera: 16.3 to 13.7. Evaluation counts are exact and repeat across launches; the times are single launches on a machine that was not quiet, good to about 3%.

- **Narrower band** (most of the still-camera gain; `MARCH GUIDE BAND` in `SceneRaymarch.h`). The band was the glow floor plus twice the larger of the cone-march and footprint terms: 0.123 at Bulatov's object, 17 pixels of dilation. It is now max(glow floor if glow is on, 1.25 hit thresholds) plus two footprints: about 0.066. The hit threshold already contains the cone-march term, so that term is no longer added a second time. With glow off the floor is zero; a frame recorded with glow off is not read once glow comes on (`MarchGuide.bandCovers`).
- **No march for rays known open to the far limit.** A warm ray whose start is already past the limit returns a miss before the loop.
- **Per-ray lookup size under motion.** The shift a camera move causes on screen was taken at the frustum corner for every ray (2.4 x the centre value on the Mac, about 4 x on a headset view). It is now computed from the ray's own position in the view, padded for the cells the lookup covers, falling back to the corner value near the edge of a wide view.
- **3 x 3 read once the camera has moved**, 2 x 2 for a still camera as before. A whole cell either side instead of half lets the walk use cells three times finer for the same parallax.

**Image.** The gate's cold captures are byte-identical for accel-on and accel-off. Warm against cold on Bulatov: 23,769 pixels differ by more than 8/255, against 24,757 before, so the narrower band did not add differences. The compositor test (`MarchGuideCompositorTests`, stereo entry point through a rate map): moved head 30.0 to 23.0 steps per hit ray, still head 23.3 to 18.8, Repel hands 33.3 to 30.8, with lost and gained pixels still balanced and inside the shifted-start floor.

**Gate.** `Baselines/mac-bulatov-1080p-accel-on-guide.json` was re-taken (fastest frame 5.61 to 4.30 ms, steps 16.3 to 13.7): the old one failed on step drift by design. The two cold baselines and both reference PNGs are unchanged. `Scripts/build.sh vision`, `ios` and `test` (645 tests) pass.

**Tried and not kept**

- Finer guide cells: 2-pixel cells save 3% of evaluations with a still camera and 1-pixel cells 6%, nothing under motion, for 4 x and 16 x the memory. The band, not the cell size, was the limit.
- Stopping the march when a sample's empty sphere already reaches the far limit: cold evaluations 18.81 to 18.01 (about 2% of the frame), fast orbit 5% fewer, but 206 pixels of the cold capture change by up to 13/255 (rays no longer register a hit just past the far limit). Reverted; it needs a decision and a new reference PNG.
- A threshold margin of 1.0 instead of 1.25: 1% more, no image difference seen; 1.25 kept as slack.

**Looked at by a read-only review, not built** (27 agents: six finders, a merge, two sceptics per candidate)

- Walking the lookup along the exact screen segment a moved ray traces in the previous frame: refuted as written. It over-claims when the camera retreats and around non-spherical safety bubbles, where today's uniform 3 x parallax pull-back is doing more than its comment says. The per-ray size and 3 x 3 read above are the safe part of it.
- Splitting the 3 x parallax pull-back into exact terms: refuted. The gain is below what can be measured, and the review found that a wall thinner than the per-frame motion, just inside the safety bubble, can already be skipped when leaning back. That is on the headset checklist below.
- Mandelbox escape early-out for far samples: plausible 5 to 12% on the cold and moving paths, but the test as proposed can return a too-small distance in open space; needs a term in the sample's distance from the origin. Not attempted.
- Skipping the Jacobian in the hit re-evaluation when a warp is active, and a guide-free pipeline while geometry animates: both real, both under 3%, neither helps a static scene on a headset.

**For the headset, on top of the list in the next section**

- Lean back from a thin-walled surface that the safety bubble is carving and watch for the wall failing to reappear.
- Orbit at 1 degree per frame still gets nothing from the guide on the Mac: the camera-clearance ball is smaller than the pull-back at that speed. That is about 7 m/s at Bulatov's scale, so it should not matter for a head, but fast locomotion will run cold.

## March guide on the visionOS compositor (2026-11-27, evening)

The guide of the next section now also runs in the visionOS renderer (`fragmentShader`, `Renderer.renderFrame`). **Nothing here has run on a Vision Pro: no headset was attached. There is no device frame time, and no device image has been looked at.** It is wired on by default; the checks at the end of this section are what the owner has to run before trusting it.

**What was built**

- One guide per eye, both in the same pair of buffers (`MarchGuide(device:eyeCount: 2)`, `beginStereoFrame`). Each eye is the viewport scheme unchanged: its rays leave its own position and its safety bubble is centred there. A guide shared by both eyes was rejected: the eye separation would sit in the parallax term every frame, and at 64 mm the finest level would only be trusted beyond tens of metres.
- Cells are indexed by ray direction through the eye's own view-projection, on a power-of-two grid over the logical view (cells of 2 to 4 logical pixels; 512 x 512 for an 1888 x 1792 view, about 5.6 MB for both eyes and both buffers). The grid does not follow gaze and only reallocates when the view crosses a power of two, so the render-quality governor does not reset it.
- Foveation. Each fragment measures the spacing to its neighbours from screen derivatives of its cell coordinate. A fragment wider than 3/8 of a cell writes every cell within 3/4 of its spacing (up to 8 x 8 cells), and the guide band of its own march is widened to two of its spacings (`guideFootprintPerDist`), so the fragments that record still vouch for the gap between them. A fragment too wide for 8 x 8 raises an overflow word and that eye's whole pyramid is ignored the next frame.
- Coverage holes. With the writes above a cell is unwritten only where nothing was rendered. On the compositor an unwritten cell is not "no data, ignore" as in the viewport: it poisons the pyramid reduction above it and any lookup that touches it (`holesPoison`), so nothing is ever claimed for a direction no ray covered.
- Hands. `MarchGuide.sameGeometry` compares `handField`, and tracked palms differ every frame, so the viewport comparison would have left the guide permanently cold with Hands on. The compositor leaves `handField` out of the comparison (`ignoringHands`) and bounds each ray in the shader instead (`marchGuideHandLimits`): nothing is recorded past where a ray enters a zone a hand may have carved open (Repel ball, pocket, forearm capsule), and no warm start passes a zone where a hand may have added surface (Attract ball). What is stored is therefore true of the scene without hands, and each frame adds its own hands back.
  - Cost of that, at the default hand settings (radius 0.36 m, shape 0.35 / 1.0): Attract stops warm starts at a ball of about 0.4 m around each tracked palm (strength 1; about 0.3 m at strength 0.3). A palm within that distance of an eye leaves that eye with no warm start at all, and a hand raised at arm's length covers a large part of the view. Repel does not restrict warm starts; it only stops recording inside about 0.26 m of a palm (strength 1) and, for a forearm, 1.05 x (capsule radius + blend) plus a sixth of its length, which the next frame sees as shorter starts in those directions.
  - So: Hands off, or hands down, the guide reads normally. Attract with hands raised in view, expect most of the gain to go. This is by construction, not measured.
- Safety bubble: nothing new. It is centred on each eye and each eye has its own guide, so it is covered by the same 3 x parallax pull-back as on the Mac. On a headset the head is never still, so the guide will always be on the moving-camera path (coarse levels near the eye, finer ones farther out). The orbit rows of the Mac table below are the nearest thing measured to that, and they are Mac numbers.
- Every main-pass pipeline bakes the guide (`Renderer.mainPassConstants`): generic, specialized and custom-formula. The screenshot pipeline does not. If the frame's command buffer is dropped after the pass was encoded, the guide is invalidated.
- `THRESHOLD_BENCHMARK_MARCH_GUIDE` works on device when set in the Xcode scheme's environment: `0` records but never reads; `off` builds the compositor pipelines without the guide at all (the shader as it was before). Unset is the shipped behaviour.

**Verified on this Mac**

- `Scripts/build.sh vision` and `Scripts/build.sh ios` build; `Scripts/build.sh test` (clean, serial) passes, 644 tests in 100 suites.
- `Scripts/perf-gate.sh` passes against the unchanged baselines, PNGs byte-identical: accel-on 10.23 ms (baseline 10.47), accel-off 12.79 (13.16), accel-on-guide fastest frame 5.45 (5.61); steps 21.9 / 27.4 / 16.3 as before. The Mac viewport path is unchanged apart from one extra word per guide buffer.
- `MarchGuideCompositorTests` runs the real `vertexShader` / `fragmentShader` pair on the Mac GPU: two eyes by vertex amplification into a layered target, through a rasterization rate map, with `MarchGuide` driving the buffers the way `renderFrame` does. Scene: a Mandelbox filling 70% of a 1024 x 1024 logical view, 596 x 596 physical pixels per eye, widest fragment spacing 5 logical pixels. Steps are fine-march steps per hit ray; "lost" is a pixel that hits cold and misses or lands more than 3% farther warm; the floor is the same frame rendered cold with every ray started 0.4 farther along, which is safe by construction.

| Case | Steps cold | Steps warm | Lost / gained, warm vs cold | Lost / gained, floor |
|---|---|---|---|---|
| Head moved 1.9 cm and 0.23 degrees | 34.58 | 30.01 | 1893 / 1867 | 1185 / 1235 |
| Still head, 2-pixel cells | 34.58 | 23.30 | 920 / 1016 | 1115 / 1221 |
| Moving hands, Repel, hands filling the view | 34.58 | 33.25 | 655 / 665 | 1181 / 1235 |
| Moving hands, Attract with pocket, same | 32.64 | 31.82 | 1482 / 1592 | 1101 / 1186 |
| Overflow forced (1-pixel cells) | 34.58 | 34.58 | 0 / 0, image identical to cold | |

  Of 497,000 hit pixels, the guide changes which marginal rays hit on about 0.4%, evenly in both directions, which is the size of what moving the start of every ray does with no guide involved.

**What that test does not show**

- It is not a headset: synthetic rate map, synthetic poses, one scene, Debug shader on a Mac GPU. Its step counts are not frame times.
- It does not prove the foveation handling is needed. A deliberately naive port (each fragment writes one cell, band not widened, unwritten cells ignored) was run through the same cases and scored the same or slightly better (lost 1856 moving, 665 still; 21.6 steps still against 23.3). On this scene the conservative handling costs about 7% of the still-head saving and prevents nothing visible. It is kept because the argument for it does not depend on the scene (peripheral rays are up to 5 pixels apart against a 2-pixel band), not because a failure was observed.
- Metal on this Mac would not thin a rate map past about 6 logical pixels per physical pixel whatever rate was asked for (0.03 asked, 5.8 px got). If the headset is the same, the overflow path never fires there; that is unknown.

**Assumptions only a headset can settle**

- `drawable.views[0].textureMap.viewport` is taken as the logical (pre-foveation) size. If it is the physical size the grid is merely finer than intended; the scheme does not depend on it.
- Derivative-based spacing assumes neighbouring 2 x 2 quads differ in pixel size by less than 3 x.
- Per fragment the shader adds one matrix-vector product, two derivatives, one to four atomic writes in the fovea-to-mid range (up to 64 at the far edge), the pyramid lookups, and eight ball tests while Hands is on. On the Mac viewport the bookkeeping cost 3 to 4% when the guide could not be read; the device figure is unknown.
- Frames in flight: two command buffers can be queued. The guide relies on them executing in commit order on one queue, as on the Mac.

**On-device checks for the owner** (in-app Performance Sweep, governor pinned off, same scene and render quality for each pair)

1. GPU ms with the scheme environment unset, then `THRESHOLD_BENCHMARK_MARCH_GUIDE=off`, then `=0`. Unset against `off` is the net gain; `0` against `off` is the bookkeeping cost. If unset is not faster than `off`, the guide should not ship on the headset.
2. Holes at silhouettes while moving the head: slow and fast translation, rotation, and leaning in until the safety bubble starts carving. Look for flicker or missing slivers at object edges, in the periphery as well as at the gaze point. Compare against `=0`.
3. Both eyes: close one eye at a time. A defect in one eye only points at the per-eye offsets or the second view's projection.
4. Hands off, then Hands on with Attract, with Repel, with the pocket, and with forearms: sweep a hand through the view and hold it near a surface. Watch for surface popping in where the hand was a frame ago, and note GPU ms with a hand raised (expected: most of the gain gone under Attract).
5. Mixed and Full immersion, Bound to Space on, and a scene change mid-run (the first frames after any geometry change run cold).
6. A scene that fills the view and one that is mostly sky. Bulatov on the Mac is 96% sky, where the guide gains most.
7. Render quality changing under the governor: the image must not pop when the drawable size steps.

## Frame-to-frame march guide (2026-11-27, later the same day)

Measured on the Mac/iPad viewport only (`fragmentShaderMono`). The visionOS port is the section above; it is unmeasured. Same harness and scene as the status below; fastest frame of 240 unless marked, because the guide's frames are short enough that GPU clock scaling moves the average between launches (5.4 to 9.3 ms across launches at a constant 16.3 steps per hit ray).

| Bulatov, 1080p, Debug | accel-on | accel-off (raw) |
|---|---|---|
| Start of the day (`5f8a2814` baselines, gpuMsAvg) | 12.38 | 15.13 |
| March loop and colour-path restructure, no guide | 9.77 | 12.30 |
| Guide compiled in but not readable (geometry changing every frame) | 10.15 | 12.70 |
| Guide reading, still camera | 5.5 | 5.7 |
| Guide reading, orbit 0.02° per frame | 5.81 (cold 10.34) | |
| Guide reading, orbit 0.2° per frame | 6.94 (cold 8.63) | |
| Orbit 1° per frame (guide cannot engage) | 8.70 (cold 8.67) | |

- What it is: `Shaders/Temporal/MarchGuide.h` + `Core/MarchGuide.swift`. Each frame records, per 4x4-pixel cell, how far its rays ran through open space; the next frame starts its rays there. A min pyramid plus a sampled distance at the camera keep it conservative when the camera moves.
- It only reads when every uniform that shapes the distance field equals the previous frame's (`MarchGuide.sameGeometry`, with `MarchGuideTests` failing on an unclassified `Uniforms` field). Audio-reactive or keyframed geometry therefore runs cold and pays the 3 to 4% bookkeeping in row three.
- Image: with the guide reading, about 3.4% of Bulatov pixels differ from the cold image (26,000 by more than 8/255), all on 1 to 2 px edges and grooves of the distant object; about 3,100 pixels gain a hit and 2,500 lose one (accel-on). That is the same size as the existing difference between accel-on and accel-off. A still view is stable frame to frame (two consecutive captures identical); the cold image has per-frame dither shimmer on about 1% of pixels (379 by more than 8/255).
- Bulatov is 96% sky, which is where most of the still-camera gain comes from. A scene that fills the frame will gain less; none has been measured.
- `Scripts/perf-gate.sh` now runs three configs: the two cold ones (guide pinned off, so the march itself stays gated) and `accel-on-guide`. Captures always start cold, so the reference PNG does not depend on frame history. `THRESHOLD_BENCHMARK_ORBIT_DEG` adds camera motion to any harness run.
- visionOS: ported the same evening (section above). A headset measurement is still open.

## Status (2026-11-27)

Measured only on the bundled "Bulatov Limit Set" scene, Mac benchmark harness, Debug build, 1920x1080. The Stress test was not run. Nothing has been run on a Vision Pro.

**Measured, Bulatov, gpuMsAvg (fastest frame in brackets):**

| | accel-on | accel-off (raw) |
|---|---|---|
| Before (base tree + harness fix, 3 launches) | 18.09 18.13 18.13 (17.3) | 22.23 21.55 21.48 (20.8) |
| After the speed items (2 and 1 launches, quiet machine) | 12.38 12.38 (12.31) | 15.14 (15.05) |
| Final tree after the review fixes (3 launches; the first two with the machine busy, load average above 20, the third quiet) | 12.88 13.39 12.38 (12.33) | 17.56 15.62 15.13 (15.08) |

That is -32% accel-on and -30% raw, still above 11.1 ms on this Debug Mac proxy. Steps (21.9 / 27.4) and the PNGs are unchanged from the base tree in every launch; the harness now has one mode.

**Landed**
- Harness: scene settles on a fixed clock, no window in benchmark launches, waits for the specialized pipeline. `THRESHOLD_BENCHMARK_DEVICE_PARITY=1` bakes the visionOS tier.
- Item 4 warp type mask (FC index 19): -25%. A mask-only cache miss now falls back to an already-built superset-mask variant before the generic shader (`WarpMaskPipelineFallback`); adding a new warp kind to a non-empty stack still renders generic while its variant compiles.
- Item 2 scene primitives (20), 2b sphere bubble (21), item 9 smart-advance bake (22), item 10 ray steps out of the key (index 6 is a gap), item 12 GetNormal centre reuse, item 11 convolution loop bounds, item 6 rotation gate.
- Item 3 position-aware hand-field gate: -12% with a tracked hand and no warp (synthetic palm on Mac).
- Item 7 Mandelbulb power for Julia / Box-Fold: bakes only an exactly integer power (plain Mandelbulb keeps its 0.01 snap).
- Item 15 governor on GPU time (`AdaptiveRenderQualityController.swift`), with the review fixes: recovery predicts from a measured fixed + per-pixel cost so it cannot stick at the floor; fallback-pipeline frames are not sampled; GPU timing is latched and loading frames / pauses hold the controller; FPS sheds need a 0.5 s deficit while GPU timing is live; the display-interval estimator ignores anything slower than 85 Hz and needs 4 steady frames.
- `Scripts/perf-gate.sh` gates on Bulatov (`Baselines/mac-bulatov-1080p-accel-{on,off}.json`).

**Reverted / not shipped**
- Item 1 bubble early-out: slower (13.6 -> 14.1-14.6 ms parity), reverted.
- Item 9 cone-coverage AA bake: a further -9% (11.58 ms accel-on) but 124 pixels change (max channel delta 11). Constant exists (index 23); only `THRESHOLD_BENCHMARK_FC_BAKE=coneCoverageAA` sets it. Needs an owner decision. (2026-11-28: now baked in every scene pipeline, visionOS and Mac/iPad, `_CA` in the keys; `THRESHOLD_BENCHMARK_FC_SKIP=coneCoverageAA` restores the runtime read for A/Bs. Re-baseline the perf gate.)
- Item 8 (shadow iterations on Mac): within noise, skipped. Items 5, 13, 14, 16: not attempted.

**Needs a headset**
- A real frame time. Every number above is a Mac Debug proxy.
- Item 3 look: with Hands on, pixels outside hand reach now get the same normals as with Hands off (analytic / lean path) instead of finite differences, with a boundary at about 4.5x the influence radius around each hand. If the boundary shows, restore the `handField->enabled != 0` term in `worldFieldsMayAlterDistance` (FractalCommon.h) for the normal decision.
- Governor tuning: every threshold in `AdaptiveRenderQualityTuning` is a first guess (budget fraction 0.90, settle 0.35 s, recover +0.02 / 2 s, FPS hold 0.5 s). Log `renderQuality`, GPU ms and fps per scene and watch for hunting, especially near the 0.05 floor. Convergence is shown only against a simulated fixed + k*q^2 plant.
- Whether any supported headset mode is 120 Hz, and that presentation deltas are vsync-quantized (the interval estimator assumes it).
- Items 6, 7, 11 have no measurement or capture (Bulatov exercises none of them).

---

The plan below was written before any of this was built; its figures are reviewer estimates unless a baseline file is named. Paths are relative to `/Users/jeanfradet/Documents/Threshold/MetalRaymarch-main`.

**Bottom line:** the shader candidates do not plausibly reach 11.1 ms on the Stress test on their own. Realistic image-preserving gain is about 1-2.5 ms of a 27 ms Mac frame; the rest has to come from resolution on device (section 5).

## 0. Do first: fix the proxy and get a device number

- **Mac measures shadows the device never runs.** visionOS bakes `qualityMode = 2` for scenes with 7 or fewer iterations (`Threshold/Parameters/RenderSettingsSnapshot.swift:273`), so the 6-iteration Stress test has no shadow march there. The Mac viewport path bakes neither constant, so about 4.3 ms of its 27.0-27.3 ms is a Mac-only cost (`Baselines/mac-ablation-2026-07-26-shadow-nl-skip.json`: 22.86 ms without shadows).
- **Add a benchmark-only device-parity anchor** (the verified "Option A": an env override, or `THRESHOLD_BENCHMARK_SHADOWS=0` as an approximate proxy). Record it beside the existing baselines. No shipped image changes.
- **Take one Vision Pro baseline.** None exists in the perf log, and items 3, 9, 13 and 15 below can only be measured on device.
- **Check the bubble state in the Mac Stress run.** The verified candidates disagree: one says the scene file has `safetyBubbleEnabled true`, another says the bubble is off on the Mac Stress test. Items 1 and 2b cannot be interpreted until this is settled.

## 1. Ranked speed table (Vision Pro ms per unit of risk; image-preserving first)

| # | Change | Main files | Expected gain (unmeasured) | Image | Risk |
|---|---|---|---|---|---|
| 1 | Safety-bubble squared-distance early-out in `applySafetyBubble`. Morph (shape 0..1) and Negative Cube only; skip shapes 2, 4, 5, 6; add the 1.001 + 1e-4 margin. | `Shaders/Common/FractalCommon.h:1033-1064` | 0.3-1.5 ms of the 27 ms Mac Stress frame; applies on visionOS where the bubble is on by default. Zero if the compiler if-converts. | Same | Low. One file. Revert if the A/B is null. |
| 2 | `FC_HAS_SCENE_PRIMITIVES` gate. Run the 10-minute stub A/B first; plumb only if it shows 2% or more. | `FractalCommon.h:996,1034,1357`, `ShaderConfig.h`, `ShaderTypes.h`, pipeline identity | 0-1 ms (0-5%) on scenes without primitives, all platforms | Same | Low for rendering; adds one pipeline-key axis. |
| 2b | `FC_BUBBLE_SPHERE` wrapper, baked true only for authored shape == 0 and not animated. Drop the fade constant. | Same as 2 | About 1-2% on visionOS with the bubble on; zero on Stress (shape 0.5) | Same | Low. Must not edit the shared `safetyBubbleDistance` (Bounding Shape uses it). |
| 3 | Position-aware hand-field term in `worldFieldsMayAlterDistance` (new `handFieldMayAlterDistance` helper mirroring the two cull predicates). | `FractalCommon.h:1341-1366` | Device only: 0.5-1.5 ms Mac-equivalent on Mandelbox scenes, 0.3-0.5 ms on 3-probe formulas, while a hand is tracked. Only pixels beyond about 1.5-2 m benefit. | **Mac same. Device: far pixels switch from finite-difference to analytic normals, with a moving seam at hand reach.** | Low. Keep the helper separate so `ShaderWorldFieldGateTests` still passes. |
| 4 | Warp-stack type mask `FC_WARP_TYPE_MASK`, computed from the authored stack. | `FractalCommon.h:420-762`, five constant-building paths | 0-2 ms (0-8%) on scenes with a warp stack, probably low single digits; zero otherwise | Expected same; verify generic vs specialised PNG | Medium. One async compile per distinct type set; a wrong mask silently drops an op, so add the pack-time assert and test. Revert under 2%. |
| 5 | Fold the visionOS 26 portal pass into the scene pass (common path only; keep the fallback pass). | `Core/RendererRenderSupport.swift:97-296`, `Renderer.swift:992-1143` | 0.1-0.5 ms on device. The stencil cull is a separate experiment and may not cull because the fragment writes depth. | Same in principle; check portal rim on device | Medium. Compositor contract; render context must end exactly once per frame. |
| 6 | Gate the identity rotation in Menger, MengerSphere and Octahedron with `hasRot1Precomputed`. | `Threshold/Formulas/Menger/Menger.h`, `MengerSphere/MengerSphere.h`, `Octahedron/Octahedron.h` | 5-15% of frame on those three formula types; zero on both benchmark scenes | Same | Low. |
| 7 | Bake Mandelbulb power for Julia and BoxFold (part 2 only). | `App/FormulaCatalog.swift:116`, `Parameters/FractalPreset.swift:888-892` | 1-3% on those scenes | Same | Low. Both guards must change together. |
| 8 | Bake secondary-ray iteration count (reuse `FC_SHADOW_ITERATIONS` in `ReducedSecondaryIterations`; add `_SI` to the Mac key). | `Shaders/Common/Color.h:401-409`, `Core/ViewportSpecializedPipelineCache.swift` | 0-0.2 ms, likely noise | Same only with the unbiased count; visionOS normals change when `deIterationMismatch` is non-zero | Low. Optional. |
| 9 | Bake smart-advance and cone-coverage-AA toggles. Only as a rider on another key change. | `Shaders/Rendering/SceneRaymarch.h:183-370` | 0-0.2 ms | Same | Low. Must be wired on visionOS or the device sees nothing. |
| 10 | Stop keying pipelines on `FC_MAX_RAY_STEPS`. | `RenderSettingsSnapshot.swift`, `SceneRaymarch.h:164-167`, Mac viewport cache | 0 ms steady state; removes 50-500 ms generic-fallback windows on slider drags and preset clicks | Same | Low. One before/after pair to confirm no regression. |
| 11 | Convolution loop bounds. | `Shaders/Post/MetalFXResolve.h:33-77` | 0.02-0.08 ms, only with the filter on | Same | Low. Cleanup only. |
| — | **Image-changing from here** | | | | |
| 12 | `GetNormal`: reuse `cache.distance` as the centre sample, gated on `is_function_constant_defined(FC_FRACTAL_ITERATIONS)` and not Custom. | `Color.h:474-518` | 0.2-0.8 ms Mac Stress; 0.2-0.4 ms on Bulatov-class scenes; on device with hands tracked, 25% of normal cost frame-wide (less if item 3 lands first) | **Changes, rounding-level, in the bubble band** | Low. |
| 13 | Foveation-aware cone threshold from `dfdx/dfdy(rd)`, gated by a visionOS-only uniform. Log the rate map first; drop it if physical is within about 1.5x of logical. | `Shaders/Rendering/FragmentRaymarch.h:12-57`, `ShaderTypes.h` | 1-5% of device frame; zero on Mac | **Changes on visionOS periphery; gaze-dependent** | Medium. Keep only at 3% or more with no visible breathing. |
| 14 | Trig-free Mandelbulb iteration for baked integer powers (part 1). | `Formulas/Mandelbulb/Mandelbulb.h`, `Formulas/FractalFormulaCommon.h` | 20-35% of frame on bulb scenes; zero on both benchmark scenes | **Changes, LSB-level plus possible pole differences** | Medium. |
| 15 | Retarget the visionOS quality governor to GPU time. | `Core/AdaptiveRenderQualityController.swift`, `Renderer.swift:786-794` | 0 ms of shader time. Holds 90 on scenes now parked at 72-84 fps by shedding about 10-35% of pixels. | **Softer image on heavy scenes** | Medium. Thresholds are guesses; needs on-device tuning. |
| 16 | Drop the sun shadow march (use a constant, not `shaSun = shaSpot`). Add ablation 14 first. | `FragmentRaymarch.h:144-147` | Mac Stress 1.3-2.0 ms. **Vision Pro: zero on scenes with 7 or fewer iterations, including Stress.** | **Changes, up to about 0.12 x albedo** | Needs your sign-off; the architecture note rules out "fewer shadow samples". |

Not in the table: the post/overlay audit found no idle pass costing GPU time, so there is nothing to do there.

## 2. Prunes ranked by lines removed (all 0 ms)

| # | Prune | Lines | Notes |
|---|---|---|---|
| P1 | Spatial radial menu (gate is a hard-coded `false`) | about 3,150 | **Product decision**: unfinished feature, not legacy. Fallback: delete only `struct SpatialRadialMenuView` (about 485 lines, zero callers). Keep `PlatformCapabilities.spatialMenu`, the gesture-side fields and `NavigationHierarchy`. |
| P2 | Fractal distance cache (`FractalDistanceCache.swift`, two `Shaders/Cache` headers, march-loop block, `DistanceCacheParams`) | about 1,150-1,200 | **Decision**: drops an unmeasured Mac-only Mandelbox experiment. Optionally one `THRESHOLD_DIST_CACHE=1` A/B first to satisfy promote-or-delete. |
| P3 | Retired adaptive 8x8 kernel: 8 headers, `TileUniforms`, occupancy probe, `FC_SHARE_SHADOWS` / `FC_DEBUG_HIERARCHICAL`, `foveationStrength`, `distanceLODFalloff` parameter | about 730-900 | **Decision**: loses the occupancy probe (`PERF_PUSH.md:94` cites it). Leave `tileSize`, `MapContinuous*` (pinned by `MandelboxParityTests`), `ShadeSimpleSurface` and the `MapDistOnly` fold alone. |
| P4 | Unreachable profiler and `ProgressiveShaders.metal` | about 455 | No decision needed. Remove `Scripts/metal_embed_inputs.xcfilelist:42` in the same commit. |
| P5 | Zero-reference Swift sweep (`TwistShapingSection.swift`, `SystemAudioTapCapture.swift`, kill switch, external-capture trio, one-liners) | about 300 | After the in-flight state-core work lands. `recenterBase` needs owner sign-off. |
| P6 | SpringBlob overlay | about 175-185 | Remove `xcfilelist:25` in the same commit. Uniforms shrink 32 bytes. |
| P7 | `FunctionConstantConfig` collapse to `FragmentPipelineIdentity?` | about 70 | visionOS-only files; needs a visionOS build. |
| P8 | Notes shipped in the app bundle (4 `.md`, `figma/`, `Shaders/README.md`) | 372 if the stale Figma/UI-audit files are deleted; otherwise a move | Removes about 90 KB from each bundle. `PERF_TECHNIQUES.md` has uncommitted edits; do last. |
| P9 | `raySteps` key removal (item 10) | 15-100 | |

## 3. Sequencing: who must own what

One owner in sequence per group; groups can run in parallel except where noted.

- **Group A — DE tail in `FractalCommon.h`:** items 1, 2, 2b, 3, 4. Start after the Benchy and Environment Scrunch removals land (they touch `scenePrimitivesDistance` and `EnvScrunchParams`). Order: 1, 3 (no plumbing), then 2 / 2b, then 4.
- **Group B — pipeline identity and function constants:** items 2, 2b, 4, 7, 8, 9, 10, P3's constant removal, P7. Files: `ShaderTypes.h` FCIndex enum, `ShaderConfig.h`, `Core/FunctionConstantIndices.swift`, `RenderSettingsSnapshot.swift`, `Core/ViewportSpecializedPipelineCache.swift`, `RaymarchRenderView.swift:1377-1441`, `Core/RendererPipelineHelpers.swift`, `FunctionConstantHeaderPinTests`, `FragmentSpecializationTests`. Groups A and B overlap, so one person should own both. The candidates propose the same free indices twice (13/14 and 19/20); allocate them once. Do P7 before adding new constants, and batch key changes so the binary archive is invalidated once.
- **Group C — march loop and fragment entry (`SceneRaymarch.h`, `FragmentRaymarch.h`):** P2, P3 (`distanceLODFalloff`), P6, items 9, 10, 13, 16. Order: P3, then P2, then P6, then speed items. Both P2 and P3 edit the positional `SceneWithCache` call at `FragmentRaymarch.h:57`.
- **Group D — `Uniforms` layout in `ShaderTypes.h`:** P3 (delete `TileUniforms`), P2 (-48 bytes), P6 (-32 bytes), item 13 (+1 float). Same owner as Group C; doing P3 first means P6 no longer edits `TileUniforms`. Rebuild every target including Quick Look after each.
- **Group E — shading (`Color.h`, `Lighting.h`):** items 8, 12, 16. One owner; item 12 and item 3 interact on device gain but not on code.
- **Group F — visionOS renderer and app model (`Renderer.swift`, `AppModel.swift`, `RendererFrameLoopHelpers.swift`):** P4, P1, items 5, 15. `AppModel.swift` is dirty and adjacent to the SharePlay removal. Order: P4, P1, then 5, then 15.
- **Shared touch points:** `Scripts/metal_embed_inputs.xcfilelist` (P1, P2, P3, P4, P6) and `MacBenchmarkHarness.swift` (P2, P3, step 0, item 4). Conflicts are trivial but each list change invalidates the shader fingerprint once.
- **Independent:** item 6, item 14 (same file family as 7, so do 7 first), item 11, P5 (wait for state-core), P8 (last).

## 4. How to measure

Run builds, tests and `Scripts/perf-gate.sh` serially, only when the other engineer is not building. One lever per measurement; accel-on is bimodal across launches, so use several launches.

- **Must stay byte-identical against `Baselines/png-accel-on` and `png-accel-off` (a diff is a bug, not a rebaseline):** items 1, 2, 2b, 3, 4, 6, 7, 8, 9, 10, 11 and all prunes.
- **Legitimately change the PNG and need a rebaseline:**
  - Item 12 — Stress test bubble-band pixels; rebaseline both PNGs after a visual diff.
  - Item 16 — both PNGs and both `mac-stress-1080p-accel-*.json`.
  - Full Mac quality-mode parity (the non-benchmark option) — Stress PNGs lose shadows and the JSON improves about 16%. Not recommended; use the step 0 anchor.
- **No Mac PNG change, but the Mac gate cannot see the effect:**
  - Items 3, 5, 13, 15 — device only. Compare GPU ms at fixed `renderQuality` with the governor off (sweeps already pin it off). Item 3: hands in view, default Mandelbox, attraction on vs off. Item 5: `.immersive`, `.window`, `.mixed`, with convolution, radial menu and a scene load. Item 15 is not a fixed-quality gain; log it as policy only.
  - Items 6, 7, 14 — no bulb or Menger baseline scene exists. Add scenes to `Baselines/scenes` first; item 14 then needs new PNGs by definition.
- **Per-item checks:**
  - Item 1: the baseline only covers shape 0.5; check shape 3 with a temporary scene.
  - Item 2b: capture one bubble-on scene at shape 0 and one at shape 0.5 or 4.
  - Item 4: add the mask as its own harness toggle; measure Stress (Coxeter) and Bulatov (Twist).
  - Item 16: add `benchAblate == 14` first; its delta is the exact ceiling.
- **Prunes:** expect gpuMs within noise. Run `EmbedFreshnessTests`, `FunctionConstantHeaderPinTests`, `MandelboxParityTests`, `ShaderWorldFieldGateTests`, and `Scripts/ql_render_check.sh` after P2, P3, P6. Do not take a perf reading on the first launch after a fingerprint or cache-key change.

## 5. Does the sum reach 11.1 ms?

No, not from shader work on the canonical scene.

- **Mac Stress today:** about 27 ms at 1080p accel-on (19-29 ms across launches).
- **Device-equivalent start:** about 22.9 ms, because the device does not run the shadow march on this scene.
- **Image-preserving items (1, 2, 4, 8, 9):** nominal sum 0.3-4.9 ms. Items 1, 2, 4 and 9 all claim the same register and code-size relief, so they will not add. Realistic: 1-2.5 ms, with zero possible for any of them.
- **Image-changing shader items:** item 12 adds 0.2-0.8 ms; item 13 adds 1-5% on device. Item 16 adds nothing on device for this scene.
- **Realistic result:** about 19-21 ms Mac-equivalent on Stress, against an 11.1 ms target.
- **This is a Mac 1080p proxy.** The device runs at `renderQuality` 0.33 with compositor foveation and no device measurement exists, so the real gap is unknown.

What closes the rest is resolution, and only one such lever is in the candidate set:

- **Governor retarget (item 15).** If cost scales with pixels, going from about 20 ms to 11.1 ms needs roughly 0.55x the pixels (about 0.74x per axis). Scenes far over budget will sit at the 0.05 floor and look soft.
- **Foveation-aware threshold (item 13)** helps a little on top.
- **Not available on visionOS today and not among the candidates:** an upscaler (MetalFX is Mac/iOS only), second-eye reprojection, a coarse prepass, temporal warm start. Reaching 90 fps on Stress-class scenes at today's sharpness would need something of that class.

Decisions for you: P1 (radial menu), P2 (distance cache), P3 (occupancy probe), item 16 (sun shadow), item 15 (softer image for 90 fps), and whether Mac should adopt the device shadow policy or just gain a parity benchmark anchor.