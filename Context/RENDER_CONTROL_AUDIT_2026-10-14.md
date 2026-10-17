# Rendering control audit — 2026-10-14

The color mapping fixes were committed separately as `05ce43a7`. The initial audit traced UI bindings, settings snapshots, renderer dispatch, pipeline specialization, and shader consumers. Follow-up GPU probes now test the production stepping helpers and temporal acceptance branch against analytic distance fields. These are isolated algorithm probes, not whole-app image or headset benchmarks. No production rendering behavior was changed by this audit.

## How the renderer works

Each pixel sends a ray into the scene. The distance estimator tells the ray how far it can advance before sampling again. The march ends when a sample is close enough to a surface, or when its distance/step budget runs out. Color and lighting are then calculated at the hit. Shadows involve additional distance samples toward the lights.

The Mac/iOS viewport (`RaymarchRenderView.swift`, `ViewportRenderer.draw`) uses the fragment path. It does not read `tileSize` to select the adaptive compute kernel. The Vision Pro compositor renderer (`Renderer.swift`) can dispatch the adaptive 8×8 compute kernel, with a fragment fallback if its resources or pipeline are unavailable. Transparent passthrough also forces the fragment path.

## Controls and actual behavior

| Control | Actual operation | Availability and reasons for little/no effect |
| --- | --- | --- |
| Renderer Mode | `tileSize` chooses fragment versus adaptive 8×8 compute in the Vision Pro compositor renderer. | The picker is exposed on Mac/iOS too, but their viewport does not switch renderer based on it. The Performance dashboard also derives its mode label from the requested setting rather than verifying that dispatch occurred. |
| Over-Relaxation | Raises the normal step multiplier after geometry settles; an overstep check can retreat and switch to conservative tracing. | Used in fragment and compute. The shader clamps it by formula: 1.6 for box/fold families, 1.1 for bulb/Julia families, 1.2 for other/custom types. Slider values above the applicable cap have no additional effect. Smart Advance replaces this stepping rule and does not use the multiplier. |
| Smart Advance | Estimates how the distance changes along a ray and takes larger steps when the ray grazes or recedes from a surface. Retreats after detected oversteps. | Connected in fragment and compute. Can change step cost with little visible image change. Formula-specific caps apply. It is an alternative stepping algorithm, not an independent boost added to Over-Relaxation. |
| Cone Marching | Widens the surface acceptance threshold with ray distance and projected pixel size. | Connected in fragment and compute. Can reduce work at the cost of enlarged/softened silhouettes. Small values can be hidden by the existing baseline acceptance threshold. |
| Distance Falloff | Calculates fewer geometry iterations for more distant samples. | Partially bypassed: `MapUnified` and Mandelbox `Map` prefer `FC_FRACTAL_ITERATIONS` over the calculated runtime count. Both normal renderers specialize that constant. Runtime counts can still affect some hit-cache/color calculations, so it is not a dependable geometry-cost control and can make sampling inconsistent. Generic unspecialized pipelines can honor the runtime count. |
| Self-Shadows | Enables additional samples toward the sun and spotlight. Disabling returns the fixed 0.35 shadow floor. | Connected in fragment and compute. No visible change on surfaces with no relevant lit/shadowed regions. The Vision Pro specialized fragment low tier (`qualityMode >= 2`, selected at geometry iterations ≤7) skips shadows even if the toggle is on. The adaptive compute pipeline does not bake that quality constant, so its default shadow tier differs. It is a short approximate shadow march, not a full physically accurate visibility test. |
| Cone Coverage AA | Tracks near-miss geometry inside the pixel footprint and composites partial silhouette coverage. | Implemented on the fragment path only. Compute copies the flag into uniforms but does not pass it to the march or composite its coverage. Its effect is concentrated at silhouette edges; it does not recover all thin features or fully correct large Cone Marching inflation. It can work with Cone Marching off because its footprint is calculated independently. |
| Temporal Reproject | Samples previous compute depth, checks compatibility, probes the predicted surface, and starts the new march near an accepted prediction. | Vision Pro adaptive compute only. Rejected predictions or incompatible history use a full march. It aims to reduce work, so an unchanged image is expected. Does not control Mac MetalFX temporal reconstruction. |
| Coherent Packet | Enables an additional normal/position coherence test before accepting a tile-shared shadow, plus a colored acceptance overlay. | Vision Pro adaptive compute only. The temporal surface-validation probe is already independent of this toggle. The name/help still imply that the toggle enables the entire predict/validate optimization. Shadow checks matter only when sharing is enabled and an anchor hit exists; they can add work by requiring per-pixel shadows. It is currently a diagnostic experiment, not a clean general acceleration toggle. |
| Foveation | Reduces the maximum ray-step budget for peripheral compute tiles, reaching half the center budget at full strength. | Vision Pro adaptive compute only. Has no effect on rays already finishing below the reduced budget. This custom centered budget reduction is separate from compositor foveation/rasterization rate maps; it does not use eye tracking. |

## Duplicate and misleading exposure

`ContentView+FractalTab.swift` exposes the controls in Performance → Acceleration. `ContentView+SettingsTab.swift` repeats Smart Advance, Coherent Packet, and Foveation in Settings → Advanced → Raymarcher. These are the same backing settings, not separate effects. The cached Performance UI periodically resynchronizes from `RenderSettings`, so the duplication can briefly display stale values.

The Performance tab uses `cache.quality.tileSize == 8` to decide which controls to disable. On Mac/iOS that requested setting does not describe the actual renderer: selecting Adaptive Compute enables inert compute controls and disables the working fragment-only Cone Coverage AA. The Advanced duplicates do not enforce even that requested-mode gating.

The Advanced card also describes all its options as trading detail for speed. That does not describe temporal validation or the Coherent Packet shadow-coherence check accurately.

The Mac viewport's Direct/Spatial/Temporal indicator reports its presentation/upscaling path. At reduced resolution, Mac can use MetalFX temporal reconstruction, then spatial/basic fallbacks if needed. iOS explicitly disables MetalFX temporal and uses spatial/basic paths. These presentation choices are separate from adaptive compute depth warm starts.

## Recommended order of cleanup

1. Make platform/path availability truthful: expose Renderer Mode and compute-only controls only where compute dispatch exists; keep Cone Coverage AA available on the actual fragment path. Distinguish requested versus active paths where Vision Pro can fall back.
2. Give the rendering options one home in Performance; replace the Advanced duplicates with navigation to it. Keep diagnostics in Advanced.
3. Make Over-Relaxation visibly unavailable while Smart Advance owns the stepping rule, and explain formula caps.
4. Remove Distance Falloff from normal controls until dynamic iteration counts are honored consistently by marching, hit caching, and normals. Repairing it requires reviewing specialization and measuring geometry/visual changes.
5. Move Coherent Packet into diagnostics, rename it to describe shadow coherence/validation visualization, and separate its overlay from any production optimization before considering general exposure.
6. Rename Temporal Reproject to Depth Warm Start and distinguish it from temporal upscaling. Explain why scene motion/history compatibility can temporarily suspend it.
7. Keep Self-Shadows, Cone Marching, and Cone Coverage AA, with contextual availability and accurate help; identify when the fragment quality tier bypasses shadows.

## Source evidence

- UI locations: `Threshold/App/ContentView+FractalTab.swift` (`fractalAccelerationSection`, Renderer Mode card), `Threshold/App/ContentView+SettingsTab.swift` (`raymarcherSection`).
- Cached UI synchronization: `Threshold/App/ControlStateStore.swift` (`refreshLiveStats`, `settings.qualityConfig`).
- Desktop/mobile draw and upscalers: `Threshold/Rendering/RaymarchRenderView.swift` (`ViewportRenderer.draw`, `temporalUpscalingEnabled`).
- Vision Pro compute selection/history: `Threshold/Rendering/Renderer.swift` (`useAdaptiveCompute`, `encodeAdaptiveCompute`, `tileTemporalReprojectionEnabled`).
- Specialized iteration counts: `Threshold/Rendering/Core/ViewportSpecializedPipelineCache.swift` (`build`) and `Threshold/Rendering/Core/RendererPipelineCache.swift` (`getPipeline`, quality-mode selection).
- Step algorithms, caps, distance falloff and cone threshold: `Threshold/Rendering/Shaders/Rendering/SceneRaymarch.h`.
- Fixed-count distance evaluators: `Threshold/Rendering/Shaders/Common/FractalCommon.h` (`Map`, `MapUnified`).
- Shadow bypass: `Threshold/Rendering/Shaders/Rendering/Lighting.h` (`Shadow`).
- Fragment coverage/compositing: `Threshold/Rendering/Shaders/Rendering/FragmentRaymarch.h`.
- Compute dispatch, sharing and overlay: `Threshold/Rendering/Shaders/Rendering/AdaptiveRaymarch.h`, `AdaptiveShading.h`, `AdaptiveMarch.h`, `AdaptiveRay.h`.
- Temporal validation independent of packet toggle: `Threshold/Rendering/Shaders/Temporal/AdaptiveReprojection.h`.
- Projected cone footprint: `Threshold/Rendering/Core/RenderPrecompute.swift` (`coneMarchScale`, `pixelFootprintPerDist`).

## Follow-up: generic marcher contract and GPU evidence

The intended API should make a renderer control mean the same thing regardless of scene or formula. Different geometry can legitimately produce different savings, but it should not silently change a control's meaning, availability, or relationship to another control. Current implementation does not meet this contract.

A generic marcher still needs a distance-estimator contract: consistent units, a documented surface threshold/error bound, and a conservative safe step or equivalent Lipschitz bound. Many fractal estimators are approximations rather than exact signed distance fields. Hardcoded formula names in `relaxedOmegaCap`, `smartOmegaCap`, hit thresholds, and depth probe thresholds are ad hoc accommodations; they are not proofs of safe stepping. Those differences belong in an estimator adapter/capability contract, not in UI promises that every accelerator preserves detail.

`Scripts/probe_raymarch_contracts.swift` extracts the actual production helper bodies and temporal acceptance branch. It ran on Apple M1 Pro. Full results are in `Context/RENDER_CONTROL_PROBE_2026-10-14.txt`.

### Stepping probes

The probe uses 4,096 fixed rays per configuration, three independent analytic shapes (sphere, box, two small spheres), four stepping policies, and exact/conservative/overestimating distance estimates: 147,456 ray runs total. Camera, threshold, geometry, and maximum steps remain fixed. The 10% overestimate is deliberately outside a conservative-bound contract; it is not a characterization of any shipped formula.

On exact and conservative half-distance fields, the tested accelerated policies preserved all baseline hit/miss classifications. Maximum depth differences were below 0.000011 model units. This finite sample demonstrates that the actual stepping helpers do work on those inputs; it does not prove arbitrary fractal/transform correctness.

With exact fields, mean iterations per ray were:

| Shape | Conservative baseline | Over-relaxation 1.6 | Smart Advance, cap 1.6 |
| --- | ---: | ---: | ---: |
| Sphere | 10.96 | 12.58 | 8.89 |
| Box | 8.17 | 9.78 | 6.65 |
| Two small spheres | 6.42 | 6.05 | 5.33 |

Over-relaxation is not an unconditional speedup: retreat overhead made it slower on the sphere and box in this probe. Smart Advance reduced iterations on all three tested exact shapes. Iteration count is not GPU frame time; branch/helper costs and the rest of rendering remain unmeasured.

On the deliberately overestimating field, the relaxed 1.6 policy produced hit-depth differences up to 0.192 and missed 8 of the 100 baseline-hit rays in the small-sphere case. This demonstrates why estimator guarantees matter. Formula-specific caps cannot establish those guarantees for every parameter combination or transformed field.

### Temporal safety counterexample

The production probe branch was tested with an exact union-of-spheres SDF. Previous depth predicts a far surface at distance 3.6; a nearer surface on the current ray is at 1.8. The probe finds the far surface, accepts history, and produces start=3.57972, beyond the nearer surface. The control case without the nearer object correctly starts before the far surface.

This establishes that validating a predicted surface does not validate the skipped segment from the camera. The test assumes a valid history prediction; it does not reproduce the full compositor frame. Geometry compatibility checks do not prove visibility compatibility: camera disocclusion can expose nearer surfaces without changing the underlying distance field. A successful hit in the warm-start window also prevents a simple miss-triggered fallback from detecting that nearer geometry was skipped.

Temporal reuse should therefore be classified as an unproven approximation until skipped space is validated conservatively. Coherent Packet does not repair this, because its toggle only tags this probe's decisions and gates shared-shadow coherence. The earlier descriptions of temporal validation as safe/conservative must not be treated as correctness guarantees.

### Architectural decisions supported by the evidence

- Keep a formula-independent baseline marcher and evaluate accelerators against it. Use analytic fields plus varied shipped/custom formulas and transforms; check nearest-hit depth and coverage, not merely non-black images or FPS.
- Give estimators explicit guarantees/normalization. The marcher should consume a safe bound/capability, not infer one from a formula name. Disabling unsafe acceleration for an unsupported estimator should be visible.
- Present conservative stepping, ordinary over-relaxation, and Smart Advance as alternative stepping policies. Their settings should not silently compete.
- Treat Cone Marching as a screen-space approximation with a stated error/quality budget. Cone Coverage is an edge filter, not proof of recovered detail.
- Treat Distance Falloff as a geometry approximation: changing formula iterations changes the surface. Its current specialization mismatch makes it unsuitable as a dependable generic marcher control.
- Treat Self-Shadows as lighting quality. Avoid tying hidden shadow bypasses to the main formula's iteration count.
- Keep compute-only history/shadow experiments out of ordinary controls until availability and correctness claims are supported. Separate production optimization from diagnostic overlays.


## Cleanup follow-up — 2026-10-16

The working tree consolidates normal rendering onto the fragment path. Restoring
legacy `tileSize: 8` settings cannot re-enable adaptive compute. The retired
compute controls and duplicate Advanced controls have been removed from the UI.
Formula-specific march tuning now travels in precomputed parameters; these
values remain heuristics and do not establish a conservative estimator bound.

Distance Falloff is removed from Performance and control search. Live settings
ignore both restored values and direct writes, keeping snapshot falloff at zero.
Its legacy Codable key remains readable. This prevents specialized geometry and
runtime hit-cache iteration counts from silently disagreeing. Reintroducing it
requires consistent geometry, orbit-cache, and normal evaluation plus render
comparison evidence.

Smart Advance and Cone Coverage help now describe their limitations, and
Self-Shadows explains the Vision Pro low-tier bypass. Claims of identical hits
and proven-safe formula caps have been removed from the touched UI/profile docs.
The GPU probe was updated for the new production helper boundaries and
`MapUnified` signature. Its temporal case still demonstrates skipped nearer
geometry; this remains an unresolved issue in the inactive compute experiment.

Regression coverage: `QualityConfigCodableTests.retiredAccelerationRestoration`
checks legacy config restoration, direct writes, live snapshots, and removal of
the retired control from search while preserving active acceleration settings.


### Validation completed — 2026-10-16

- macOS: `Scripts/build.sh mac` passed; the final clean test pass also rebuilt
  the macOS app and Quick Look extensions from source.
- iOS and visionOS: final `Scripts/build.sh ios` and `Scripts/build.sh vision`
  passed using `.build/DerivedDataIOS` as an isolated build directory.
- Clean serial tests: 531 tests in 76 suites passed after the catalog fix.
  Command: `xcodebuild clean test -project Threshold.xcodeproj -scheme ThresholdMac
  -configuration Debug -derivedDataPath .build/DerivedData -destination
  'platform=macOS' -parallel-testing-enabled NO
  -skip-testing:ThresholdTests/EmbeddedFormulaCompileTests CODE_SIGNING_ALLOWED=NO`.
- The excluded embedded-formula suite's seven tests passed in the preceding
  clean run, including production Metal compilation across 92 bundled file
  cases. That suite and the shader/compiler sources did not change afterward.
  The preceding 538-test run exposed one registry-completeness failure; the
  final run confirms its fix. Retained over-relaxation, foveation, and distance
  LOD specs now have explicit `.internalOnly` descriptors, preserving complete
  metadata without presenting destinations for retired controls.
- Initial embedded-formula test failures were caused by directly decoding
  compressed scene envelopes as JSON. Both preset-loading sites now use
  `SceneFileCodec.decode`; the production compilation cases passed afterward.
- `Scripts/ql_render_check.sh`: 52 scenes rendered, 52 passed, zero skipped,
  zero failures on the native GPU.
- Updated `Scripts/probe_raymarch_contracts.swift` ran successfully. It still
  reproduces the documented temporal visibility counterexample; this probe
  is diagnostic evidence, not a claim that the legacy algorithm is correct.
- `Scripts/check_no_duplicate_suffix.sh` and `git diff --check` passed.

Existing compiler warnings remain, including Quick Look actor-isolation
warnings and unused/non-optional-value warnings in rendering code. Device
interaction and headset performance were not measured by these checks.
