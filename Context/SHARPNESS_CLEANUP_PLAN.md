# Threshold plan: sharpness per GPU ms, simplification, architecture

Spot-checks I ran myself:
- `MacBenchmarkHarness.swift:352-354` (path `Threshold/Analytics/`) defaults to bgra8 sRGB. It uses rgba16Float only when `THRESHOLD_BENCHMARK_FORMAT=f16` is set.
- `FractalCommon.h` `MapDistOnlyUnified`: the Mandelbox branch ignores `FC_SHADOW_ITERATIONS` and the other formulas use it.
- `AppModel.swift:498` has `spatialRadialMenuEnabled = false`.
- `Mandelbox_Twillight.thresh`, `Embedded_Mandelbulb_3F4AF708.thresh`, `Start.thresh` and `Start_E8203424.thresh` all exist in `Threshold/Examples/Scenes`.
- `PERF_PUSH.md:33` already refutes on Bulatov: the secondary-ray step cap, transcendental hoisting, the MaxReflections cap and the shadow toggle alone.

---

## Phase 0: Measurement baseline (do first; blocks every perf or look claim)

**Goal:** a reproducible reference on scenes that are in the catalog, measured on the shipping colour format.

**Scenes** (not Stress test, not Bulatov):
- **A** "Twilight Mandelbox" (`Mandelbox_Twillight.thresh`): Mandelbox with the Jacobian normal path. Use it as the byte-identity control.
- **B** "Pseudo Knightyan" (`Pseudo_Knightyan_F2F53E77.thresh`): custom formula, finite-difference normals. Not `Embedded_Mandelbulb_3F4AF708.thresh`: it renders black from its start camera (mean 1/255), and before the 2026-11-29 harness fix it was never applied at all, so its captures were the previous scene's.
- **C** a scene with `aoStrength > 0` (needed for P3b). Find it by decoding the scenes and checking `colorScheme.aoStrength`.
- **D** a Custom formula scene (for normals and GetNormal).

Before the first scene run, confirm which of the two `Start` scenes the harness resolves. It takes the first exact name match (`MacBenchmarkHarness.swift:925-926`).

**Captures** (serial `xcodebuild`, no runs in the first minute after a build, per `PERF_PUSH.md` caveats):
1. Quality reference: `THRESHOLD_BENCHMARK=1 THRESHOLD_BENCHMARK_FORMAT=f16 THRESHOLD_BENCHMARK_SCENES="<A,B,C,D>" THRESHOLD_BENCHMARK_UPSCALE=temporal@1.0,temporal@0.34,spatial@0.25,spatial@0.5,basic@0.25,basic@0.5,basic@0.10`
   - Always pass f16. Without it MetalFX runs `.perceptual` on sRGB, which is not the shipping path.
   - Do not request temporal@0.25: capture skips `temporalFitsRequestedScale` and silently marches at about 1/3 (`RaymarchRenderView.swift:944-946`). Check the input-size log line.
2. Evaluation counts: the same set with `THRESHOLD_BENCHMARK_ALL_STEPS=1` (word 4/5 miss counts). Do not take timings from this run.
3. Timing: a separate run without ALL_STEPS. Record `gpuMsMin` (the march-guide frames) and `gpuMsAvg`/`gpuMsP95`, with `THRESHOLD_BENCHMARK_MARCH_GUIDE=capture` and with `=0`.
4. Metrics: compute PSNR and SSIM against temporal@1.0 for every PNG with an external script in the scratchpad. Also save frame-to-frame diffs from a 2-frame unfrozen capture once P2c exists.
5. visionOS: in-app Performance Sweep with the governor OFF, at renderQuality 0.33 and 0.7. Append results to `PERF_LOG.jsonl` (keep that file; docs name it as the device log).

**Deliverable:** baseline table (scene × mode → PSNR, SSIM, gpuMsMin, evaluations per ray), checked in as a dated JSON under `Baselines/`.

**Parallel:** none. Everything else depends on it.

---

## Phase 1: Zero-risk exact wins and dead code (byte-identical PNGs)

**Goal:** remove dead code and get free exact-output speed before any look work. Every item must give a byte-identical temporal@1.0 PNG on scenes A and B.

| # | Change | Files | Lines | Impact |
|---|---|---|---|---|
| 1a | Shadow early-out: loop `while res > kShadowFloor (0.2)` and share the constant with the return clamp. This is an exact early-out, not the refuted step cap. | `Lighting.h:24,39,49,58` | ~±3 | Small, scene-dependent fraction of the shadow slice (estimate) |
| 1b | Delete `quality` (always 1.0) from SceneWithCache, Shadow and marchGuideBand. Delete `kMinQualityForShadows`, `kMaxRayDistanceDefault`, `kSpecularPower` and the `(1-quality)` terms. | `FragmentRaymarch.h:20,70,179`; `SceneRaymarch.h:146-153,220,278,345`; `Lighting.h:22,31-33`; `ShaderMath.h:10,13,18`; `FragmentShaders.h:28` | -25..-35 | None (already constant-folded) |
| 1c | Hoist the duplicated hit epilogue after the unswitched loops, behind a single `if (hit)`. Do not share the loop body: that was measured 2% slower (`SceneRaymarch.h:245-247`). | `SceneRaymarch.h:309-328 / 385-404` | -20 | None |
| 1d | Delete the 4 unread Uniforms fields (`fractalScale`, `sphereRadius`, `lightingSoftness`, `animTime`) and their MarchGuide comparisons. Check ColorSchemeParams padding. | `ShaderTypes.h:177,365,371,383,555`; `UniformsBuilder.swift:178,186,197`; `RenderSettings.swift:2576`; `RaymarchRenderView.swift:748`; `MarchGuide.swift:412,415` | -15 | None |
| 1e | Stop baking `FC_COLOR_ITERATIONS` and drop it from both keys. Keep the shader declaration for user formulas and retire slot 9. | `RenderSettingsSnapshot.swift:200,273,305`; `RaymarchRenderView.swift:1581,1640`; `ViewportSpecializedPipelineCache.swift:304-305`; `ShaderTypes.h:70`; tests | -15 | No recompile or fallback window on Color Iterations edits |
| 1f | Delete the governor soft-floor path (`sceneFloor`, `preferredFloor`, both half-speed branches). | `AdaptiveRenderQualityController.swift:197-227,385-408`; `Renderer.swift:780-782`; tests | -20 | None |
| 1g | Delete the dead visionOS preset-prewarm chain: `preparePipelineHandler` (AppModel), `getPipeline(forPreset:)`, `init(preset:)`, `prewarmed`, `FractalPreset.pipelineCacheKey`/`deriveFunctionConstants`, and the two prewarmed tiers. Move the tests onto `FragmentPipelineIdentity(settings:)`. Fix `forIterations` to apply `deIterationMismatch`. | `AppModel.swift:532`; `Renderer.swift:504-506`; `AppModel+RendererActivation.swift:90`; `RendererPipelineCache.swift:63-115,200-211`; `RenderSettingsSnapshot.swift:259-270`; `FractalPreset.swift:848-857` | -110..-140 | None |
| 1h | Delete `SpatialRadialMenuModel`, which is entirely inert, and its environment plumbing. | `SpatialRadialMenuView.swift` (223, whole file); `MetalProjectApp.swift:106,124`; `ContentView.swift:42,468-485` | -240 | None |
| 1i | Delete zero-reference symbols: `LiveSessionRecordingControl`, `makePrettySceneEncoder`, `savePerFingerTapActions`, `inwardSign`, `shouldShowContent`, `headerPosition`, `railOrientation`, `handRelativeOffset`, `anchorToFacingOrientation`, `headerHalfSize`. `warmCustomFormulaLibrary` is excluded; it is a user decision. | `AnimationViews.swift:1832` and others | about -100 | None |
| 1j | Delete `FramePhaseBreakdown.snapshotMs`. | `FramePath.swift:6`; `RendererRenderSupport.swift:402` | -3 | None |
| 1k | Fix stale comments: cone "MetalFX dynamic resolution" (`RaymarchRenderView.swift:2242-2243`), `ShaderConfig.h:2`, the `ShaderConfig.h:127-136` FC_HAS_SPACEWARP note, upscaler headers (`ViewportTemporalUpscaler.swift:17-21`, `ViewportSpatialUpscaler.swift:7,17-24`), RCAS/MetalFXManager rows in `PERF_TECHNIQUES.md:165-172`, and `PERF_LOG.md` links pointed at `PERF_LOG.jsonl`. Rename the shader `epsilonScale` to `zoomEpsilonScale`. | docs and comments | ~0 | Stops misdirected work |

- **Risk:** 1d changes Swift/Metal layout in lockstep. 1e changes keys once (one archive miss per variant).
- **Look change:** none.
- **Verify:**
  - byte-identical f16 temporal@1.0 PNGs on A and B
  - a same-launch `gpuMsMin` A/B for 1a, on a shadow-heavy scene
  - MarchGuideTests, AdaptiveRenderQualityControllerTests, FunctionConstantHeaderPinTests, SpatialRadialNavigationTests
  - `grep` shows zero hits for the deleted names
- **Parallel:** 1f, 1g, 1h and 1i touch disjoint Swift files and can be written in parallel. The shader group (1a-1c) and 1d share headers, so make them sequential commits. All builds are serial.

---

## Phase 2: Upscale sharpness (largest perceived gain per ms)

**Goal:** stop the nearest-neighbour stretch, add sharpening after upscaling, and make the harness measure the shipping path.

| # | Change | Files | Est. impact | Look change |
|---|---|---|---|---|
| 2a | **Harness first:** make f16 the default for UPSCALE captures. In capture, apply `temporalFitsRequestedScale`, or log and refuse when it raises the scale. | `MacBenchmarkHarness.swift:352-354`; `RaymarchRenderView.swift:944-946` | Measurement correctness | No (harness only; perf-gate baselines must be re-taken) |
| 2b | **Catmull-Rom on basic:** in `macBlitFragment`, when source < destination, use a linear sampler plus 5-tap Catmull-Rom; keep nearest at 1:1. Express the user kernel and edge taps in OUTPUT texel units so Sharpen/Edge look the same on every path. | `Shaders/Post/MetalFXResolve.h:58-104` | <0.2 ms at 1440p (estimate) | **Yes**: basic path, plus convolution and edge width on basic |
| 2c | **RCAS restore:** port the deleted RCAS (6b483dd2) to `texture2d` in the same blit pass. Normalize for HDR (linear EDR) and keep the texel-centre clamp workaround. Strength comes from `ViewportBlitParams.convolution.w` (`ViewportBlitParams.swift:11`), ramped by upscale ratio or exposed as a Sharpen control. | `MetalFXResolve.h`; `ViewportBlitParams.swift`; `RaymarchRenderView.swift` blit params | 0.1-0.3 ms at 5K (estimate) | **Yes**: default strength |
| 2d | **Animated-ghosting probe:** add an unfrozen-animation upscale capture mode (skip `benchFreezeAnimationPhases`, `MacBenchmarkHarness.swift:905`). A/B temporal auto-exposure on an EDR-bright scene. Fix only if ghosting is seen. | `MacBenchmarkHarness.swift` | Measurement only | Only if a fix follows |

- **Lines:** +60..+90 (shader), +20 (harness).
- **Risk:** blit cost at 5K; ringing from Catmull-Rom on HDR highlights (clamp to the neighbourhood min/max). Mac and iOS.
- **Verify:** f16 PSNR/SSIM against temporal@1.0 for basic@0.10/0.25/0.5 and spatial@0.25/0.5 before and after; blit-pass time in a GPU trace; side-by-side PNGs for the user.
- **Parallel:** with Phase 1 Swift-only items (no shared files). Not with 3b or 3c (they touch `RaymarchRenderView.swift`).

---

## Phase 3: March and shading correctness under upscaling (Mac/iOS footprint)

**Goal:** make the march guide's guarantee and the footprint terms refer to the pixels actually rendered, without changing the default look.

- **3a Guide footprint:** add `guideFootprintPerDist = pixelFootprintPerDist * drawableHeight / renderTargetHeight`, as a new uniform or `MarchGuideParams` field. Use the input height of the path chosen that frame (temporal sizes are rounded up by `temporalInputSize`, 1086-1087). Pass it from `fragmentShaderMono` (`FragmentShaders.h:75-76`) and add it to the `sameGeometry` key (`MarchGuide.swift:399`).
  - Do not change `pixelFootprintPerDist` itself (it drives cone AA).
  - Files: `RaymarchRenderView.swift:2244-2250` (around 1216), `FragmentShaders.h`, `MarchGuide.swift`, `ShaderTypes.h`.
  - Lines: +15.
  - Impact: restores warm-equals-cold at the defaults. Expect a small loss in evaluations per ray (estimate).
  - Look: none intended (guided output should match unguided).
- **3b Exhausted-ray counter (measurement):** count misses where `steps == maxSteps` in the ALL_STEPS bench words (`FragmentRaymarch.h:104-112`). +5 lines. This decides whether P5c is worth doing.
- **3c Move the guide band helpers and types into the guide header; move the `MAP_ITERATION_*` macros into `Mandelbox.h`.** Pure moves of about 80 lines. Bundle with 3a. Check include order on all 4 targets (including Quick Look).
- **3d `SceneWithCache` signature:** pass `constant Uniforms&` or a small struct instead of 18 copied fields. -20..-30 lines. Watch for extra per-step loads (`gpuMsMin` A/B).

- **Verify:**
  - `THRESHOLD_BENCHMARK_MARCH_GUIDE=capture` vs `=0` at temporal@0.34 and spatial@0.25 with `coneMarchStrength=0` on scene B. ALL_STEPS counts must match and PNGs must be identical guided vs unguided.
  - Byte-identical output at Definition ≥ 0.985 and on visionOS.
- **Parallel:** no, shares shader headers with Phase 1 shader items and `RaymarchRenderView.swift` with Phase 2. Run after them.

---

## Phase 4: Viewport presentation and pipeline identity refactor (Mac/iOS architecture)

**Goal:** one presentation plan and one pipeline identity; take about 250-300 lines out of `RaymarchRenderView.swift` (2944 lines).

- **4a `ViewportPresentation` enum:** shared resolve and encode for `draw()` (1075-1121, 1271-1357) and `captureUpscaledBenchmarkBytes` (937-1014). Basic stops being encoded as a fake spatialPass. Every early return must still commit (in-flight semaphore). About -100 lines.
- **4b Spatial-as-stand-in tri-state:** `prepare()` returns `.ready / .building / .refused`. Use spatial only on `.refused` (iOS headroom, failed keys), not while temporal builds. Files: `ViewportTemporalUpscaler.swift:176-186,253-258`; `RaymarchRenderView.swift:1091-1111`. +15/-5.
- **4c `FragmentPipelineIdentity.viewport(for:)`:**
  - Make neon, qualityMode and shadowIterations optional (nil = unbaked), and add coneCoverageAA. Shrink `Request` to `{ticket, identity, customLibrary}`. Add one descriptor helper (replaces three copies: `RaymarchRenderView.swift:2282-2311`; `ViewportSpecializedPipelineCache.swift:216-230,353-360`).
  - Must preserve: sphereProjection `enabled && blend > 0`, no neon or qualityMode unless DEVICE_PARITY, and the bench knobs.
  - About -120..-170 lines.
- **4d `ViewDistancePolicy` value type:** shared by `RendererGameState.swift:192-235` and `RaymarchRenderView.swift:2130-2163`. About -25 lines.
- **4e Launch pipelines through the archive:** get `PipelineBinaryArchive.shared(device:purpose:"viewport-render")` off the main thread. Route the generic, blit and motion PSOs through it (`RaymarchRenderView.swift:2282-2349`; `ViewportSpecializedPipelineCache.swift:204`). +10/-5.
- **4f Cone-coverage AA bake:** run the lever once on A and B. Unless `gpuMsMin` wins, delete the env var, `_CA`, the Request field, `setConstantValue` and FC index 23. About -15..-20 lines. (Fold into 4c.)

- **Risk:** Mac/iOS keys change once. Harness PNGs must be byte-identical (default and `DEVICE_PARITY=1`).
- **Verify:** byte-identical PNGs, a unit test comparing old and new constant sets for several snapshots, `wc -l`, and RenderTrace "Pipeline Archive Hit" on a second launch.
- **Parallel:** 4d and 4e can run alongside Phase 5 visionOS items. 4a-4c and 4f are serial with each other (same file).

---

## Phase 5: Approval-gated look and perf options (each needs a user yes; measure against the Phase 0 baseline)

| # | Option | Files | Est. impact | Platforms |
|---|---|---|---|---|
| 5a | AO at reduced iterations: `secondaryIterations = ReducedSecondaryIterations(lodIterations, type, true)` passed to both Shadow and computeAO. Also make the Mandelbox branch of `MapDistOnlyUnified` follow the same rule. | `FragmentRaymarch.h:167,191-194`; `Lighting.h:75-78,122`; `FractalCommon.h:1538-1544` | About 60% less AO DE work on AO>0 scenes (estimate) | Mac/iOS look moves to the visionOS look |
| 5b | Shadow/AO tier unification: one Swift function for (steps, range, secondaryIterations, aoEnabled). Delete the duplicate in `FractalPreset.swift:855-857`. Report any visionOS cutoff in the UI. Also decide disabled-shadow 0.35 vs floor 0.2 (`Lighting.h:17,21,58`). | `RenderSettingsSnapshot.swift:233-237`; `RaymarchRenderView.swift:1635-1639` | Consistency | User picks the target platform |
| 5c | Exhausted-ray fill: accept a hit when `h < k*inputFootprint*t` on exhaustion. Only if 3b shows a material count. | `SceneRaymarch.h:266-269,426-429` | Fewer silhouette pinholes at Low (68 steps) (estimate) | All |
| 5d | Cone-march LOD on the input height (rescale `coneMarchMaxPixels` about 1.98 so Mac 0.33 is unchanged). `PERF_PUSH` item 5 is open. | `RenderPrecompute.swift:59,75-85`; `RaymarchRenderView.swift:2244-2247`; `QualityConfigCodableTests.swift:259-266` | Fewer steps at low Definition, fatter silhouettes (estimate) | Mac/iOS |
| 5e | Normal epsilon from the render footprint: `e = d*max(0.0005, 0.5*renderFootprint)`. Land only if PSNR and shimmer improve. | `Color.h:385,432,462` | Stability hypothesis | All (visionOS needs its own value) |
| 5f | GetNormal fallback: probe via `applySpaceTransforms`, use the cached divisor, and delete `applySpaceWarp`, `applySpaceWarpDEScale`, `applySphereProjectionDomain`, `sphereProjectionDEScale`, `spaceWarpStackApply` and `spaceWarpStackDEScale`. Resolves `PERF_PUSH` #10. Also PSNR-check the full-iteration centre against reduced probes (`Color.h:508` vs `516-518`). | `Color.h:500-518`; `FractalCommon.h:648-796`; `ShaderMath.h:159,172` | About -100 lines, rounding-level only (allowed) | All. Must keep `CustomShaderCompiler.swift:351-364` compiling |
| 5g | Specialized-pipeline normal probe iterations: `MapUnified` ignores `normalIters` when `FC_FRACTAL_ITERATIONS` is baked (`FractalCommon.h:1529`). Add a dist-only reduced variant. | `Color.h:388-389,430-484`; `FractalCommon.h` | Part of the GetNormal slice (estimate). Removes the shading pop on specialize | All |
| 5h | Bounding sphere far root: `maxRayDistance = min(…, tExit)`. | `ShaderMath.h:241-250`; `SceneRaymarch.h:183-198`; `FractalCommon.h:958-999` | Saves the outside tail, Bounding on only (estimate) | All. Previously black pixels show background |
| 5i | iOS Minimum tier: per-device floor `max(0.10, 128/shortEdge)`, shown to the user. | `QualityConfig.swift:114,153-159`; `ControlSpec.swift:261`; tests | Large sharpness gain on that tier for about +21% pixels | iOS |
| 5j | iOS default 0.25 (spatial 4x) vs temporal@0.34 vs basic+CR+RCAS@0.25: present the Phase 0/2 numbers and the user picks the default. Probing a MetalFX max scale above 3x is a probe only; check the SDK headers first. | `QualityConfig.swift:143-149` | TBD | iOS |

- **Verify each:** PSNR/SSIM against temporal@1.0 (f16), `gpuMsMin` A/B in the same launch, ALL_STEPS counts.
- **Parallel:**
  - 5a/5b share `Lighting.h` and `FragmentRaymarch.h`; 5e/5f/5g share `Color.h`. Keep each group serial within itself.
  - The two groups can be prototyped in parallel worktrees, but build serially.

---

## Phase 6: visionOS renderer (device-gated)

- **6a Governor settle gate:** pass `physicalWidth*physicalHeight` to `recordGPUFrame` and accept samples once the physical size has been stable for N frames (`AdaptiveRenderQualityController.swift:63-65,349-354`; `RendererRenderSupport.swift:305-310`; `Renderer.swift:883-885`). Also, when foveation is off, report and feed the quality actually in force (`RendererRenderSupport.swift:191-192`). S-M effort. Test with a synthetic lagging ramp.
- **6b Pipeline cache unification:** move `SpecializationCache` out of the `#if os(macOS)||os(iOS)` file. Add keep-slot ticket invalidation. Use it for `Renderer.pipelineCache` with capacity 128. Delete `BoundedPipelineCache` (keep `WarpMaskPipelineFallback`), `PipelineBuildRegistry` and `PipelineBuildRetryState`. About -60..-90 net lines. Port `PipelineCacheLifecycleTests`. Sim formula-switch run with RENDERER_DEBUG.
- **6c `Renderer.swift` split:** handler wiring out; convolution (about 1250-1396) into `StereoConvolutionFilter`; a `HandAttractionMirror` struct; a shared nonisolated cancel helper (actor deinit caveat). Target 700-800 lines.
- **6d (approval) Foveation-aware cone footprint:** move the `dfdx`/`dfdy` computation above the `FC_MARCH_GUIDE_ON` early return (`FragmentShaders.h:15-28`). Scale `coneMarchScale` and `pixelFootprintPerDist` by `clamp(ratio, 1, 4)`. First confirm on device that `viewport.height` is the screen size.
- **6e (approval) Fresh-install ceiling** 0.33 vs `visionMaxRenderQuality` 0.7 while Auto is on, or fix the comment (`QualityConfig.swift:228-234`).
- **6f Spike only:** portal stencil rejection. Prove with a GPU trace (crown at 0.28) that early stencil survives `[[depth(any)]]` before merging encoders.

- **Parallel:** 6a-6c are visionOS-only files and can run alongside Phases 4 and 5. 6b conflicts with 1g (`RendererPipelineCache.swift`), so do it after 1g.

---

## Phase 7: Settings plumbing and large-file splits (pure refactor, L effort)

- **7a Retire tileSize and distanceLODStrength** (84 refs, 14 files). Keep decode-and-ignore in the Codable paths. Covers `PerfLog.swift:99-187`, `BenchmarkSweepPolicy.swift:6-30`, `MacBenchmarkHarness.swift:114,225,380,504,1039`, `RenderSettings.swift:474,515,1495-1522,4102-4103`, `QualityConfig.swift:297-299`, `ParameterCatalog.swift:805-806`, `perf-gate.sh:50`. About -80..-100 lines.
- **7b Delete post-clamp re-clamps** in the RenderSettings setters (`4097-4123,4173-4174,4202-4205`) and add `DisplayConfig.clamp()`. Fixes the ParameterRangeOverride re-narrowing bug, a small behaviour change for users with overrides. About -30..-50 lines.
- **7c Split `RenderSettings.swift`:**
  1. Move the lock and value types out (S).
  2. Move the integrator (2735-3727) into a value type.
  3. Move persistence and device prefs into extensions.
  4. Then migrate the hand-written accessors to keypath subscripts. ParameterCatalog and keyframe keypaths need equivalents. About -150..-300 lines.
- **7d AppCommand dispatch:** one `AppModel.perform(_:)` grown from `AppModel.swift:1265-1285`, plus a host protocol. Merge the two ContentView switches. Keep `.toggleAnimationPlayback`. About -40..-60 lines.
- **7e File moves:**
  - `FractalPrimitiveKind` out of `EmbeddedFormula.swift` (469-945), checking Quick Look membership.
  - RadialMenu, MusicTabView, AnimationManager, ContentView and ThresholdMacApp along their existing seams.
- **7f PGO:** both schemes' ProfileAction to Release. Delete the 7 PGO configs, the profdata reference, `PGOProfile.swift` (59 lines), `PGOProfileShim.c` (19 lines) and the 3 call sites.
- **7g Tooling:** delete `delete_mac_state.sh` (132 lines). Move the unreferenced `Context/` docs into `Context/history/`.

- **Verify:** full unit suite, byte-identical PNGs with frozen animation, `wc -l`, `grep` for retired names.
- **Parallel:** 7a/7b/7c share `RenderSettings.swift`, so they are serial. 7d, 7e and 7f are independent of each other.

---

## Phase 8 (gated on Phase 2 data): MetalFX structure

- **8a** If basic+CR+RCAS PSNR is at least spatial's at 0.25 and 0.5 (f16): delete `ViewportSpatialUpscaler` (about 318 lines plus a 19-line stub) and its draw and capture branches.
- **8b** One temporal scaler per OUTPUT size using `inputContentWidth/Height` (already set per frame, `ViewportTemporalUpscaler.swift:498-499`). Allocate max-content textures with a per-platform cap. The raymarch, motion and guide passes and jitter take the content viewport, reusing the 3a footprint. Removes the per-input LRU (4 entries on Mac, about 1.9 GB estimated) and Definition-drag fallback frames. L effort, medium risk.

---

## Simplification ledger

| Delete or merge | Lines |
|---|---|
| `SpatialRadialMenuView.swift` (SpatialRadialMenuModel) | 223 (+~20 plumbing) |
| Spatial radial menu feature, if the user chooses: `SpatialRadialMenuRenderer.swift` 758, `SpatialRadialNavigation.swift` 781, `SpatialRadialMenu.h` 100, `SpatialRadialNavigationTests.swift` 601 | ~2240 |
| `ViewportSpatialUpscaler` + stub (if 8a) | ~337 + draw/capture branches |
| `BoundedPipelineCache` LRU + `PipelineBuildRegistry` (33) + retry state | ~60-90 net |
| Preset-prewarm chain (visionOS) | ~110-140 |
| Viewport pipeline key/Request/descriptor duplication | ~120-170 |
| Presentation duplication (`draw` vs capture) | ~100 |
| Warp-walk helpers for GetNormal (5f) | ~100 |
| tileSize / distanceLODStrength | ~80-100 |
| Zero-reference symbols | ~100 |
| `PGOProfile.swift` + `PGOProfileShim.c` + 7 configs | 78 + pbxproj |
| `quality` param + dead constants + epilogue dup | ~45-55 |
| Uniforms dead fields, `FC_COLOR_ITERATIONS`, cone-AA bake, governor soft floor, `snapshotMs` | ~70 |
| RenderSettings re-clamps + accessor migration | ~180-350 |
| `ViewDistancePolicy` dedupe, AppCommand dispatch | ~65-85 |
| `delete_mac_state.sh` | 132 |
| `Backup/` (10 files, 5.7 MB), `Baselines/scenes/Stress_test.thresh` | data |
| Moves only (no net loss): `FractalPrimitiveKind` (~480), Renderer convolution (~145), guide band and Mandelbox macros (~80), RenderSettings split |  |

**Code total:** about 1.3-1.8k lines, excluding the spatial radial menu and spatial MetalFX.

---

## Decisions for the user

1. **Look: basic path Catmull-Rom**, with the user kernel and edge measured in output texels (2b).
2. **Look: RCAS default strength**, and whether to show it as a Sharpen control or ramp it by upscale ratio (2c).
3. **Delete MetalFX spatial** if the Phase 2 PSNR supports it (8a).
4. **iOS default Definition:** stay at 0.25 spatial, or move to temporal@0.34 or basic+CR+RCAS (5j). Also raise the iOS Minimum floor to max(0.10, 128/shortEdge) (5i), which changes a preset value.
5. **Mac AO at reduced iterations** (5a). **Which platform's shadow/AO tiers are canonical**, and 0.35 vs 0.2 for disabled shadows (5b).
6. **Cone-march LOD follows Definition** (5d). Normal epsilon footprint (5e). Exhausted-ray fill (5c). Bounding-sphere exit clamp (5h).
7. **visionOS:** fresh-install governor ceiling 0.7 vs 0.33 (6e), foveation-aware cone (6d).
8. **`Backup/` in git:** personal presets, possibly the only copy. Confirm before `git rm -r`.
9. **Perf gate:** retarget `Scripts/perf-gate.sh:46-47,86-87` from Bulatov to a bundled scene (proposed: Twilight Mandelbox), make it fail on "WARN scene not found", and rebaseline. New numbers are not comparable to history. Then delete the Bulatov baselines.
10. **Duplicate "Start" scene** (same id E8203424): pick which file to keep (possible crash at `PresetManager.swift:354`).
11. **Spatial radial menu feature:** delete (~2.2k lines) or keep as WIP.
12. **`warmCustomFormulaLibrary`:** re-wire prewarm-on-browse (`AppModel+EmbeddedFormula.swift:204` has no caller) or delete the chain.
13. **`ShadeSimpleSurface` deletion** conflicts with `Context/NINETY_FPS_PLAN.md:202`.
14. **Override-clamp fix** (7b) changes restore behaviour for users with range overrides.
15. **iOS Definition label:** optionally show the true render scale alongside the percent of max.

---

## Dropped ideas

- **Skip the 1:1 blit after MetalFX:** conflicts with RCAS and Catmull-Rom, drawable writability is unverified, and the alpha=1 forcing would be lost. Revisit only if RCAS is rejected.
- **Delete sRGB-era upscaler branches:** they are live in the default (bgra8) harness. Revisit after 2a makes f16 the default.
- **Fuse spot-attenuation powr / skip unlit specular:** the colour slice is about 0.7 ms and transcendental hoisting is already refuted (`PERF_PUSH.md:33`).
- **Tetrahedral 4-tap normals:** lasting benefit only on Custom formulas, a look change with no measured gain. Fold into 5f if anything.
- **Mac shadows at full iterations:** refuted. `FragmentRaymarch.h:167` already passes reduced iterations to Shadow. Only AO remains (5a).
- **Linear-recency LRU on every hit:** CPU only, trivial at 64-128 entries. Optional micro-fix during 6b.
- **Merging portal encoders without stencil rejection:** about 0.1 ms of bandwidth for invalidating every pipeline key. Covered only inside the 6f spike.
- **Keyframe prebuilds from the current snapshot** (`RendererPipelineCache.swift:102-115`): wasted compile slots. Note it during 1g but do not plan separately.

---

# Completeness critique (folded corrections apply over the plan above)

COMPLETENESS CRITIC: corrections to the plan (everything below was read in code; nothing was built or run)

A. Phase 0 and the Phase 3 checks can't be run with the harness as it is

1. **The upscale PNGs need `THRESHOLD_BENCHMARK_PNG_DIR`, which the Phase 0 command leaves out.** `captureUpscaleVariants` only runs inside `if let dir = pngDir` (MacBenchmarkHarness.swift:846-866; pngDir is read at :282). As written, the step-1 command writes no PNGs at all.

2. **There is no per-mode `gpuMsMin` and no per-mode evaluations per ray.** That makes the "scene × mode → gpuMsMin, evals/ray" table impossible.
   - Measured frames always render at native output size through `renderBenchmarkFrame` (RaymarchRenderView.swift:803-822). They never go through an upscaler.
   - `gpuMsMin` is the minimum of those native frames (MacBenchmarkHarness.swift:1030). The ALL_STEPS words are only read and logged for them (:820-842).
   - `captureUpscaledBenchmarkBytes` binds `benchCounterBuffers` but never reads them back. It returns only the average of the second-half frames, each one serialized by `waitUntilCompleted` (RaymarchRenderView.swift:1000-1024).
   - Fix: add a harness step (call it 0a) before Phase 0. It should read the counter words in the upscale capture, report min/avg GPU time per mode, and fold in 2a (refuse or log when temporal raises the scale; RaymarchRenderView.swift:944-946, 1385-1388). 2a is a measurement prerequisite, not Phase 2 work.

3. **The 3a footprint bug only exists in upscale captures, so its checks need step 0a.**
   - In native measured frames the drawable size equals the render-target size. The bug only appears in upscale captures: `drawableSize` = output (RaymarchRenderView.swift:932) while the raymarch target is the input size.
   - So Phase 3's "ALL_STEPS counts must match at temporal@0.34 / spatial@0.25" can't be checked until step 0a exists.
   - The PNG half of the check can run today: `MARCH_GUIDE=0` vs unset.
   - `MARCH_GUIDE=capture` does nothing in upscale captures. The guide is invalidated unconditionally (RaymarchRenderView.swift:933), then warms across the 32 frames via `encodeRaymarchPass` (:1497-1508). `warmCaptures` only affects the native capture (:837).
   - Add a step that reproduces the bug on current code (`=0` vs unset PNG diff at temporal@0.34) before writing 3a. "Restores warm-equals-cold at the defaults" is currently an unverified claim.

4. **For timing, `MARCH_GUIDE=capture` behaves the same as unset.** It only changes whether the native PNG capture is warm (MarchGuide.swift:29-31). The real A/B is `=0` vs unset.
   - Without `THRESHOLD_BENCHMARK_ORBIT_DEG` the camera is still (MacBenchmarkHarness.swift:57-61), which is the guide's best case. Set an orbit for realistic guide timings.
   - Pin `THRESHOLD_BENCHMARK_SHADOWS=1`, as the protocol requires (PERF_PUSH.md protocol section; perf-gate.sh:97).

5. **Phase 0 needs a hermetic store.** perf-gate stages scenes through `THRESHOLD_BENCHMARK_STORE_ROOT`, because an unsigned debug build can't resolve an iCloud-mode store (perf-gate.sh:82-86, 94). Phase 0 should do the same.

6. **Scene selection fixes (checked by decoding the .thresh files):**
   - `THRESHOLD_BENCHMARK_SCENES` matches preset *names* (MacBenchmarkHarness.swift:925). Use "Twilight Mandelbox" and "Embedded Mandelbulb", not file names.
   - Twilight Mandelbox already has aoStrength 0.38, so A already covers C's AO>0 need.
   - Embedded Mandelbulb is `fractalType custom` with ao 0, so B already is a "Custom formula" scene and duplicates D.
   - Pick C/D from "Great Sphere" or "Highlighter" (custom, ao 0.67), or drop them.
   - Both Start files are named "Start" with id E8203424. Which one `first(where:)` returns depends on catalog order.

7. **2d (unfrozen capture) needs more than a harness edit.**
   - `captureUpscaledBenchmarkBytes` pins `benchFixedTime = 5.0` for every frame (RaymarchRenderView.swift:922). Skipping `benchFreezeAnimationPhases` in the harness won't unfreeze anything. Add RaymarchRenderView.swift to 2d's files.
   - Only the last frame is read back (:1023), so "frame-to-frame diffs" also needs a per-frame readback.
   - Phase 0 step 4 says "once P2c exists"; that should be P2d.

8. **The visionOS sweep doesn't match Phase 0 as written.**
   - `BenchmarkSweepPolicy.apply` turns the governor off and keeps the *current* renderQuality (BenchmarkSweepPolicy.swift:19-25). Setting 0.33 and 0.7 means two manual runs.
   - The sweep picks the first preset per fractal type, up to 10 (PerfSweepRunner.swift:165-177), not scenes A–D.
   - It is device-only, and `PERF_LOG.jsonl` is empty (PERF_PUSH.md:31-32).
   - Gate only Phase 6 on it. Phase 1 (byte-identity only) doesn't need any Phase 0 numbers and can start as soon as the reference PNGs exist.

9. **Mac PNGs don't settle iOS decisions.** spatial@0.25 in the harness is Mac MetalFX on a Mac GPU, and the harness is macOS-only. 5j and 8a (iOS default, deleting spatial) still need iOS device verification. Mark them that way.

B. Ordering and parallel-file conflicts

10. **Phase 2 is not file-disjoint from Phase 1's Swift items.**
    - 2a and 2c edit RaymarchRenderView.swift (944-946; blit params).
    - Phase 1 also edits that file: 1d (:748), 1e (:1581, 1640) and 1k (:2242).
    - So Phase 2 can't run in parallel with them.

11. **Phase 2's parallel note names the wrong items.** It says "Not with 3b or 3c (RaymarchRenderView.swift)", but 3b is FragmentRaymarch.h and 3c moves shader headers. The RaymarchRenderView conflict is with 3a. 3b/3c conflict with Phase 1's shader items instead.

12. **1h preempts Decision 11.** 1h deletes `SpatialRadialMenuModel` (App/Navigation/SpatialRadialMenuView.swift, 223 lines; used at MetalProjectApp.swift:106 and ContentView.swift:42). It is part of the radial-menu feature that Decision 11 leaves to the user. Renderer.swift:547 still branches on `AppModel.spatialRadialMenuEnabled`. Gate 1h on Decision 11, or say explicitly that the model is deleted even if the feature is kept.

13. **Decision 9 (perf gate) should come before Phase 1, not sit in the decision list.**
    - perf-gate.sh:46-47 and :86 stage `Bulatov_Limit_Set.thresh`, so the regression tool is broken today.
    - Phase 1's "byte-identical" check is therefore ad-hoc harness runs only.
    - Retarget and rebaseline first, or state that perf-gate is unavailable during Phases 1-4.

C. Items in the "zero-risk" Phase 1 that are not zero-risk

14. **1c and 1e can change speed, so they need `gpuMsMin` A/B runs.**
    - 1c (hoisting the epilogue) restructures code the compiler is known to be sensitive to: a shared helper was measured 2% slower, and in-loop work 7% slower (SceneRaymarch.h:243-249).
    - 1e turns a baked loop bound (`colorIterations` into `MapWithOrbitCacheUnified`, SceneRaymarch.h:315/391) into a runtime value.
    - Both can keep byte-identical output and still change speed. Today only 1a gets an A/B.

15. **1g's "fix `forIterations` to apply `deIterationMismatch`" is a behaviour and key change.** It doesn't belong in a dead-code item. Make it a separate commit with its own visionOS check.

16. **Shader items need `DEVICE_PARITY=1` PNGs too.**
    - The Mac default doesn't bake `FC_QUALITY_MODE`/`FC_SHADOW_ITERATIONS` (MacBenchmarkHarness.swift:48-51).
    - So the qualityMode≥1 branches in Shadow/AO (Lighting.h:19-38, 68-69), which 1a and 1b touch, are only exercised with DEVICE_PARITY=1.
    - Add DEVICE_PARITY=1 byte-identity checks for 1a-1c.
    - Phase 1 also touches visionOS files (1d `UniformsBuilder`, 1f, 1g). Add a visionOS simulator build and unit tests; the harness can't cover those.

17. **1d's citation list for MarchGuide is incomplete.**
    - `fractalScale` and `sphereRadius` are in `MarchGuide.geometryFields` (MarchGuide.swift:382). `lightingSoftness` is in `nonGeometryFields` (:398).
    - MarchGuideTests fails on any field that is in neither set (comment at :392-394).
    - Update both sets as well as the comparisons at :412/415.
    - Confirmed: none of the four fields is read in Shaders/. Their only occurrences are ShaderTypes.h:176, 365, 371, 395. The plan's :177 and :383 are slightly off.

18. **1f deletes tests, it doesn't just keep them passing.** Its claim is plausible, since the only caller passes `sceneFloor: visionMinRenderQuality` = hardFloor (Renderer.swift:782; AdaptiveRenderQualityController.swift:401-408). But `AdaptiveRenderQualityControllerTests.preferredFloorCanBeOverridden` (:39) and QualityConfigCodableTests `sceneFloorAndManualOverride` (:330) test the soft floor directly and must be deleted. Prove neutrality with a downstep test at the floor.

D. Estimates and look changes

19. **1a is exact as claimed.** Once res ≤ 0.2 the result is clamped to 0.2 and `min` can't raise it (Lighting.h:39-58), so stopping there changes nothing. Its impact is not measured, which the plan already says.

20. **5i's "+21% pixels" depends on the device.** (128/shortEdge ÷ 0.10)² is about 1.18 for a 1179-pt edge. Label it as an estimate per device.

21. **2b also changes the default edge outline on the basic path.** The radius-1 edge path uses `dfdx/dfdy` of the nearest-sampled colour (MetalFXResolve.h:83-85), so gradients currently land only on source-texel boundaries. Catmull-Rom changes the default outline look, not just the user kernel. The flag should say so.

22. **Measure 2b/2c cost with the harness, not only a GPU trace.** Diff `cap.gpuMs` for basic@s with and without the filter. Use `THRESHOLD_BENCHMARK_SIZE=5120x2880` for the "at 5K" numbers; the default is 1920x1080 (MacBenchmarkHarness.swift:271).

23. **2a: the colour format is global** (MacBenchmarkHarness.swift:352-354). If f16 becomes the default only when UPSCALE is set, perf-gate baselines don't move. If it becomes the default for everything, the native PNG baselines change too. Say which.

24. **No constraint violations found.**
    - Definition stays exact everywhere, and 8b keeps an exact content size.
    - Every look change is flagged: 2b, 2c, 5a-5e, 5h, 5i, 6d, 6e, 7b.
    - No item uses or loads the Stress test scene.

Verdict: plan needs rework. The rework is confined to measurement: add harness step 0a (per-mode counters and timing, temporal scale refusal, PNG_DIR and STORE_ROOT in the commands) and redo the Phase 0 table and the Phase 3 checks on top of it. Phases 1, 2 and 4-8 are OK with corrections 10-23.