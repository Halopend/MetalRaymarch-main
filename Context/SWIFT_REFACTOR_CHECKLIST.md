# Swift refactor implementation checklist

Plan: [SWIFT_ARCHITECTURE_REFACTOR.md](SWIFT_ARCHITECTURE_REFACTOR.md)
Branch: `codex/swift-architecture-refactor`

Check an implementation item only after its callers are migrated and its
superseded code is removed. Track compile/test evidence separately. Phase line
budgets are targets; completed checkboxes do not imply the reduction goal is met.

## Measured progress

| Metric | Baseline | Current implementation |
| --- | ---: | ---: |
| Production Swift lines | 96,406 | 90,084 |
| Net production reduction | — | 6,322 (6.56%) |
| Remaining lines to remove for 40% | 38,563 | 32,241 |

| Phase | Implementation status | Net reduction target | Measured removal |
| --- | --- | ---: | ---: |
| 1 | Value-based parameter/type metadata and coherent formula definitions implemented; 175-line budget shortfall open | 1,500 | 1,325 |
| 2 | Canonical backing, ownership partition, snapshots, and typed compatibility edits implemented; acceptance/budget open | 6,000 | 1,437 |
| 3 | Catalog-native controls and unreachable presentation/backend retirement implemented; broader navigation/acceptance open | 14,000 | 2,615 |
| 4 | Shared scene/animation filesystem repository implemented; browser/formula/acceptance work open | 6,500 | 469 |
| 5 | Shared typed capture/interpolation/application channels implemented; broader playback/provider work open | 4,500 | 286 |
| 6 | Shared custom-shader activation and viewport lifecycle implemented; broader frame policy/acceptance open | 6,500 | 190 |
| Total | In progress | 39,000 (40.45%) | 6,322 (6.56%) |

Run `python3 Scripts/swift_refactor_metrics.py` after each implementation batch.
Test-source reductions remain separate. Update this table, the checkpoint log,
and applicable checkboxes before saving each checkpoint.

## Phase 0 — baseline

- [x] Create refactor branch and capture the production manifest.
- [x] Preserve the pre-existing renderer work as the baseline.
- [x] Add repeatable source measurement and feature-preservation obligations.
- [x] Establish a successful macOS baseline compile.

## Phase 1 — typed parameter model (1,500-line target)

Implementation:

- [x] Share scalar catalog access through typed key paths (55 presentation controls).
- [x] Resolve routed engine facets once and share cached UI bindings.
- [x] Replace scene-module inheritance with immutable Sendable values.
- [x] Replace float/bool node inheritance and downcasts with one typed value model.
- [x] Remove formula-node construction through inert catalog descriptors.
- [x] Encapsulate mutable formula-batch caching in compiler-checked synchronized state.
- [x] Consolidate remaining engine/UI binding declarations around the typed model.
- [x] Remove superseded node/module facades and obsolete structural tests.
- [x] Replace the fractal metadata base class and 12 concrete subclasses with Sendable value definitions.
- [x] Retire FractalTypeRegistry and publish parameters, capabilities, defaults, and revision together through FormulaCatalog.
- [x] Build custom controls/triplets from the same captured definition; retain built-in batches as immutable values.
- [x] Preserve the scene-local selected-shader metadata copy; registry edits cannot mutate a captured scene.
- [x] Checkpoint 1C/2D validation: three platform builds, clean serial 71 tests in six suites, concurrent registration regression, and metadata contract comparison.
- [ ] Resolve the remaining phase reduction budget: 1,325 lines removed against 1,500 targeted (175 short).

Validation:

- [x] Checkpoint 1A: macOS, iOS, visionOS Debug compile.
- [x] Checkpoint 1A: clean serial catalog/composition/module suites (27 tests).
- [x] Checkpoint 1B/2A: macOS Debug compile, including Quick Look targets.
- [x] Checkpoint 1B/2A: iOS and visionOS Debug compile.
- [x] Checkpoint 1B/2A: clean serial focused run — 122 tests across 13 suites, including catalog/composition/module/formula invalidation.

## Phase 2 — canonical scene state (6,000-line target)

- [x] Foundation: store the existing nine config domains directly, retiring 133 individual backing fields.
- [x] Remove duplicate domain capture and plain-value apply mappings; preserve specialized display/shader side effects.
- [x] Share effect-setter persistence/preset policy without changing normalization.
- [x] Capture all canonical domains in one scene transaction and resolve surface appearance from that captured state.
- [x] Define 86 legacy wire-field policies once for decoding, encoding, and canonical export projection.
- [x] Define preset defaults once and reuse them for required-field decode fallback.
- [x] Preserve distinct sparse legacy fallback rules, including AO/tone-map defaults versus canonical color inheritance.
- [x] Replace 51 ordinary accessor proxies with typed domain forwarding; retain 29 scalar range policies and all specialized setters.
- [x] Checkpoint 2B: macOS (including Quick Look), iOS, and visionOS Debug compile.
- [x] Checkpoint 2B: one clean serial focused run — 126 tests across 13 suites passed.

- [x] Back authored state directly with typed domain values.
- [x] Separate device preferences and transient/smoothing/modulation state.
- [x] Retain observable UI projections and immutable render snapshots.
- [x] Normalize legacy flat fields and module overrides at the file boundary.
- [x] Retire duplicate runtime capture/apply mappings while preserving exports.
- [x] Focused legacy/current round trips, session restore, comfort policy, and UI synchronization: clean run passed.
- [ ] Complete end-to-end external-preview cancel and device acceptance checks.
- [x] Storage foundation: compile all apps and Quick Look; run focused persistence/preparation checks.
- [x] Checkpoint 2C: macOS/Quick Look, iOS, and visionOS Debug compile; clean serial 154 tests in 18 suites passed.
- [ ] Phase exit: external-preview cancellation/device acceptance and reduction-budget reconciliation.
- [ ] Close phase after the remaining canonical-state and compatibility work (current reduction: 1,437 of 6,000 lines; 4,563 short).

## Phase 3 — controls and navigation (14,000-line target)

- [x] Migrate complete post-processing Lighting and Atmosphere pages; reassess the budget below.
- [x] Project 49 native rows through catalog bindings, including two Pulse rows; remove the retired module-only renderer.
- [x] Preserve native stage/onChange commit timing and command-surface atomic writes.
- [x] Compare 47 migrated handwritten row contracts against the previous source; retain Pulse flags/spacing/dividers.
- [x] Checkpoint 3A: macOS/Quick Look, iOS, visionOS compile; one clean focused run of 31 tests in four suites passed.
- [ ] Derive standard scalar/toggle/picker/action sections from descriptors.
- [ ] Use one edit-command path across panels, radials, finder, gestures, and music.
- [ ] Move screen-local state out of ContentView.
- [ ] Share navigation/selection/presentation policy across platform shells.
- [ ] Preserve specialized editors, accessibility, and native input interactions.
- [x] Retire the superseded module-only row renderer and migrated handwritten scalar wiring.
- [x] Retire unreachable private smart-view grids and the already-unreachable equation workbench, plus unused route projections.
- [x] Retire workbench-only answer text, parser, hint/check history backend, and 12 obsolete tests; retain progress, drafts, and runtime policy.
- [x] Retire two unused transform prototypes and their obsolete cases; retain actual recurrence/GPU packing coverage.
- [x] Checkpoint 3C: macOS/Quick Look, iOS, visionOS Debug compile; clean serial 15 retained progress/migration/access-policy tests passed.
- [ ] Retire the remaining handwritten standard sections as their callers migrate.
- [x] Checkpoint 3B: macOS, iOS, and visionOS compile after presentation retirement; no additional intermediate test run.
- [ ] Validate routes, saved state, input ownership, and before/after UI on each platform.
- [ ] Compile affected targets; record actual reduction and close phase.

## Phase 4 — libraries and editors (6,500-line target)

- [ ] Migrate one complete repository/browser flow and reassess the budget.
- [x] Share scene/animation enumeration, signatures, hydration, and cancellation; retain owner generation/root publication guards.
- [x] Checkpoint 4A: three platform Debug builds; one clean serial run of 44 tests in six storage suites passed.
- [x] Share scene/animation atomic writes, decoding/export, attributed cleanup, and local backups through typed document adapters.
- [x] Share metadata watchers/root-observer lifetime; retain owner debounce, generation checks, pending edits, and publication.
- [x] Remove superseded private storage facades after migrating both managers.
- [x] Keep cached-category writes within the selected root, including whole-library saves.
- [x] Checkpoint 4B: macOS/Quick Look, iOS, visionOS Debug compile; clean serial 46-test storage batch and final three-test repository suite passed.
- [ ] Complete shared import/collection composition for formula/browser flows.
- [ ] Compose scene/animation/formula collection behavior without merging playback into storage.
- [ ] Delete parallel repository and browser plumbing.
- [ ] Validate root changes, unknown files, placeholders, corruption, nested folders, and relaunch.
- [ ] Validate local storage and signed iCloud behavior; run focused storage checks.
- [ ] Compile affected targets; record actual reduction and close phase.

## Phase 5 — animation and music (4,500-line target)

- [x] Describe continuous/discrete/optional interpolation and capture lanes once; retain explicit normalized quaternion sampling.
- [x] Share atomic capture and linear/spline field evaluation through typed channels.
- [x] Share optional keyframe application while retaining live/raw-input write gates, order, nil policy, and per-frame batch composition.
- [x] Checkpoint 5B/6A: macOS/Quick Look, iOS, visionOS Debug compiles; one combined clean serial batch of 35 animation/shader tests in six suites passed.
- [x] Checkpoint 5A: three platform Debug builds; one clean serial run of 28 tests in four animation/fixture suites passed.
- [ ] Preserve recording, seeking, sequencing, attachment timing/fades, and manual/audio composition.
- [x] Share compact song/playlist/album row rendering without changing provider playback actions.
- [x] Share ordinary/Bezier easing canvases while retaining Bezier handles and native metrics.
- [ ] Consolidate remaining provider and mapping presentation through the existing provider abstraction.
- [ ] Delete superseded animation/channel/provider UI paths.
- [ ] Validate playback endpoints, isolation, fallback, backgrounding, cancellation, and restore.
- [ ] Compile affected targets; run focused checks and record actual reduction.

## Phase 6 — engine/platform adapters (6,500-line target)

- [x] Share shader compile/prepare/publication, prewarm, cancellation, and stale-activation guards across flat and spatial renderers.
- [x] Retire ViewportCustomShaderBox and Renderer.CustomShaderState in favor of the shared session.
- [x] Share Mac/iOS viewport construction, handler installation, and owner-guarded teardown; guard late warmup callbacks.
- [x] Checkpoint 6B: macOS/Quick Look, iOS, visionOS Debug compiles; one clean serial run of five tests in two lifecycle/input suites passed.
- [ ] Consolidate remaining common frame preparation and lifecycle policy.
- [ ] Retain native encoding, stereo/compositor, input, and upscaler requirements.
- [ ] Delete superseded common orchestration and platform adapters.
- [ ] Compile Debug and Release across supported targets and Quick Look.
- [ ] Run the final clean serial retained suite, shader embeds, and Quick Look render gate.
- [ ] Complete the plan's feature matrix and required device/signed-service checks.
- [ ] Confirm production source is at most 57,843 lines without relocating complexity.
- [ ] Audit further worthwhile reductions beyond 40%.

## Checkpoint log

| Checkpoint | Implementation | Reduction from baseline | Evidence |
| --- | --- | ---: | --- |
| 1A — `40655525` | Shared scalar bindings; value-typed scene modules | 361 lines (0.37%) | Three platform builds; 27 tests in three focused suites |
| 1B/2A | Value-typed nodes, synchronized formula cache, typed playback bindings, nine domain backing values, unused code retirement | 1,294 lines (1.34%) cumulative | Three platform builds; clean serial 122 tests in 13 focused suites |
| 2B | Atomic scene capture, typed legacy wire schema, shared defaults and domain accessors | 1,884 lines (1.95%) cumulative | Three platform builds; one clean serial run of 126 tests in 13 focused suites |
| 2C — `1d861004` | Canonical runtime backing; separate device/playback state; shared domain snapshots; resolved compatibility edits | 2,336 lines (2.42%) cumulative | Three platform builds; one clean serial run of 154 tests in 18 suites |
| 3A — `995153e2` | Catalog-native standard pages and 49 control rows; staged edit/commit facets | 2,649 lines (2.75%) cumulative | Three platform builds; one clean serial run of 31 tests in four suites; 47-row source audit |
| 3B — `5cb1bea0` | Retired unreachable private presentation trees and unused panel route shims | 3,759 lines (3.90%) cumulative | Three platform builds passed; retained-entry-point source audit; no extra test run |
| 4A — `a71b5a30` | Shared typed file scanner for scene and animation libraries; checked Sendable transfer values | 3,955 lines (4.10%) cumulative | Three platform builds; clean serial 44 tests in six suites |
| 5A — `267c3753` | Shared typed keyframe capture and interpolation; synthesized compatible flat encoding | 4,092 lines (4.24%) cumulative | Three platform builds; clean serial 28 tests in four suites; 36-lane and 43-key source audit |
| 3C — `0052e2d1` | Removed unreachable equation backend and 12 obsolete tests; retained progress/drafts/runtime policy | 5,106 lines (5.30%) cumulative | Three platform builds; clean serial 15 retained tests; baseline reachability and retained-body audit |
| 5B/6A — `78a32672` | Channel-owned playback writes; shared custom-shader activation with native builders | 5,326 lines (5.52%) cumulative | Three platform builds; clean serial 35 tests in six suites; ordered-write audit |
| 3D/5C — `f1c38b1d` | Unused transform prototypes retired; shared easing canvas and compact music rows | 5,583 lines (5.79%) cumulative | Three platform builds; clean serial 25 retained persistence/packing tests; presentation audit |
| 6B — `dfad4eae` | Shared native viewport setup and owner-guarded readiness/teardown | 5,623 lines (5.83%) cumulative | Three platform builds; clean serial five tests in two suites; 20-method native source audit |
| 4B — `12e39c73` | Shared scene/animation filesystem repository; root-scoped category writes | 5,896 lines (6.12%) cumulative | Three platform builds; clean serial 46 storage tests plus final three repository tests; retained-method audit |
| 1C/2D | One formula-definition owner; value metadata; coherent derived controls | 6,322 lines (6.56%) cumulative | Three platform builds; clean serial 71 tests in six suites; 15-definition metadata comparison |

Checkpoint 1B/2A separates implementation from validation. The source
changes above are implemented; final platform compiles and the focused clean
behavioral run passed. Phase 1 remains open on its reduction-budget item;
Phase 2 is a storage foundation, not completion of authored/device/transient
state separation or legacy-format normalization. At that checkpoint Phases 3–6 were not started. Current status is in the table above.

The cumulative reduction includes 306 lines of compile-disabled App Intents draft
code. Active App Intents remain in `Threshold/App/AppIntents.swift`. The unused
sphere-projection/space-warp section factories were removed after their callers
had already moved to the live transformation cards.

### Test maintenance in checkpoint 1B/2A

| Removed case | Retained behavioral protection |
| --- | --- |
| `byIDComplete` (dictionary construction mirror) | `settingsBindingResolves`, `semanticIDsAreUnique`, startup routing validation |
| `clampHonorsRange` (retired descriptor forwarding method) | `genericAudioModulateClampsToSpec`, `settingsWriteClampMatchesSpec`, UI-to-engine write checks |

The formula hot-edit regression now also checks hidden controls and a toggle
becoming a scalar after re-registration. Data-loss, compatibility, composition,
and formula-invalidation coverage is retained.


### Validation evidence for checkpoint 1B/2A

- macOS build (including Quick Look targets): passed.
- iOS generic-device Debug build: passed.
- visionOS generic-device Debug build: passed.
- Clean serial macOS test run: 122 tests in 13 suites passed. Filters:
  ParameterCatalogTests, ParameterCompositionTests, FormulaBatchInvalidationTests,
  SceneStatePersistenceTests, FractalPresetPersistenceTests,
  QualityConfigCodableTests, MusicReactiveIsolationTests, SceneFrameEvaluatorTests,
  AnimationKeyframeBatchTests, AnimationSceneStateTests, SpaceModuleTests,
  SurfaceEffectTests, ScenePreparationTests.
- Local logs: `.build/swift-refactor-baseline/` (`*-checkpoint-final.log`).
- Full-suite, Release, visual/device, signed iCloud, performance, and Quick Look
  render-gate acceptance remain unchecked for final completion.


## Checkpoint 2B — codec/accessor batch implemented and validated

This batch removes 590 further production Swift lines: 198 in the preset codec/
projection and 392 in settings accessors. Phase 2 now accounts for 985 net lines
against its 6,000-line target; 5,015 remain in that allocation. Total reduction
is 1,884 lines (1.95%), leaving 36,679 lines to remove for the 40% threshold.

- The wire schema retains every previously emitted key and captured export field.
- Optional fields retain absence semantics; core defaults retain canonical
  fallback, while AO and tone-map omissions retain their legacy zero defaults.
- Alias, primitive, audio, warp-group, visibility-tag, and module migrations remain
  explicit. Runtime legacy/canonical override precedence is unchanged.
- Ordinary domain forwarding retains writable key-path syntax, scalar clamping,
  locking, persistence suppression, and effect preset behavior. Geometry targets,
  animation composition, shader selection, and exceptional setters stay explicit.
- New focused coverage: sparse legacy fallback precedence and the 29 forwarded
  scalar range contracts.
- macOS Debug compile, including Quick Look targets: passed.
- iOS and visionOS generic-device Debug compiles: passed.
- Single clean serial focused run: 126 tests across 13 suites passed.
- Focused suites: ParameterCatalogTests, ParameterCompositionTests,
  SceneStatePersistenceTests, FractalPresetPersistenceTests,
  QualityConfigCodableTests, SpaceModuleTests, RetiredEffectCompatibilityTests,
  SurfaceEffectTests, ScenePreparationTests, SceneFrameEvaluatorTests,
  AnimationKeyframeBatchTests, AnimationSceneStateTests, PresetCatalogVisibilityTests.
- Logs: `.build/swift-refactor-baseline/` (`mac-phase-2b.log`,
  `ios-phase-2b.log`, `vision-phase-2b.log`, `tests-phase-2b.log`).
- Full-suite, Release, visual/device, signed iCloud, performance, and Quick Look
  render-gate acceptance remain open.

At checkpoint 2B, authored/device/transient partitioning and restore normalization
were still open. Checkpoint 2C below implements those boundaries; acceptance and
reduction-budget reconciliation remain open.


## Checkpoint 2C — canonical ownership and typed restoration

Implemented:

- `RenderSettings` stores all scene domains directly in one `SceneState` value.
  Capture copies that value under the existing lock and adds only supported
  compatibility hints. Device quality preferences, gestures, application chrome,
  smoothing targets, shader resources, and modulation history remain outside it.
- Runtime and scene-file quality share 21 authored values; display shares its
  scene value while retaining device/application chrome separately. Their JSON
  stays flat, including the different historical bounding-enable spellings,
  missing-key defaults, native-resolution fallback, and fog-toggle migration.
- Forty-two playback fields now have one typed, non-persisted owner. Existing
  writable-keypath APIs, quaternion normalization, manual/music composition,
  formula-slot bounds, and reset behavior remain intact.
- Render snapshots carry immutable domain values instead of repeating 76 scalar
  capture mappings. Evaluated formula slots, rail translation, packed warp
  stacks, fog attenuation, and GPU resources remain explicit frame inputs.
- The compatibility schema resolves 68 ordinary flat writes before a scene
  commit. Module keys, loose values, and final-formula capability gates resolve
  to typed edits at the same boundary. Explicit migrations and comfort/shader
  policy remain; canonical → flat → modules precedence and post-decode edits
  continue to work.

Measured: 452 further production Swift lines removed; 2,336 cumulative (2.42%).
Phase 2 accounts for 1,437 lines against 6,000 targeted, leaving a **4,563-line
budget shortfall**. The original phase estimate overstates the savings from
state ownership alone. This shortfall is an open planning item; neither reduced
coverage nor feature removal is a way to close it. Overall 40% acceptance still
requires 36,227 further lines removed. Test lines are tracked separately and do
not count toward the target.

Validation:

- macOS Debug including both Quick Look extensions: passed; final documentation/
  layout tidy compile recorded separately in `mac-phase-2c-final.log`.
- iOS and visionOS generic-device Debug: passed.
- One clean serial focused run: **154 tests in 18 suites passed**. Includes
  catalog/composition, canonical and legacy persistence, quality coding, module
  gates, retired effects, surface effects, preparation/evaluation, atomic scene
  capture, animation/keyframe state, visibility, UI synchronization, bundled
  example-file decoding, music isolation, and formula-cache invalidation.
- New checks preserve flat domain wire layouts, snapshot copy isolation,
  post-decode compatibility edits, final-formula module gates, offset reset,
  and one generation increment per complete scene replacement.
- No test cases removed in this batch.
- Logs: `.build/swift-refactor-baseline/` (`mac-phase-2c.log`,
  `mac-phase-2c-final.log`, `ios-phase-2c.log`, `vision-phase-2c.log`,
  `tests-phase-2c.log`). Full-suite, Release, external-preview UI cancellation,
  visual/device, signed services, performance, and Quick Look render-gate
  acceptance remain open.


## Checkpoint 3A — standard controls implemented and validated

The complete post-processing Lighting and Atmosphere pages now render standard
rows from the catalog. Thirty-two additional matching rows across color mapping,
effects, hand interaction, safety, and platform controls use the same path. The
Pulse-only module renderer/model is retired; the two pulse rows reuse the shared
native renderer. There are 49 migrated row presentations in total.

`UIBinding` exposes staging and commit facets for native controls, while existing
`write` calls retain synchronous command semantics. This preserves the existing
onChange timing for sliders, toggles, external cache refresh, and paired color
wells. Composite Cell Shading and Gradient Offset keep explicit commit policies.
Ranges and cached-value paths come from the existing catalog. Specialized
formula/filter/gradient editors, pickers, conditional visibility, platform gates,
and input widgets stay in their owning screens.

Source comparison matched all 47 previous handwritten row contracts: labels,
icons, ranges, enable bindings, toggle visibility, colors, value formats, music
indicators, and commit policies. The pulse migration preserves shared enabling,
4-point spacing, and no dividers. Device/visual interaction acceptance is still
open; this source audit does not stand in for it.

Measured: 313 further production lines removed; cumulative 2,649 (2.75%). Phase 3
has 13,687 lines left in its original allocation. **Budget reassessment:** standard
row projection alone will not deliver the original 14,000-line allocation. The
remaining navigation/presentation and larger feature consolidation must be
measured before projecting that saving. Phase 1/2 shortfalls stay explicit; the
40% target is unchanged and still requires 35,914 further lines removed. No
features or retained data-compatibility coverage are removed to meet the metric.

Validation:

- macOS Debug including Quick Look, iOS, and visionOS: passed. The clean macOS
  test build includes the renamed `CatalogControls.swift`.
- One clean serial focused run: **31 tests in four suites passed** —
  ParameterCatalogTests, ParameterCompositionTests, ControlStateStoreTests,
  MusicReactiveIsolationTests.
- Existing presentation-write coverage now also verifies the staged path. One
  targeted case checks deferred effect commit, tint/toggle preservation, and
  manual offset composition during animation. No tests removed.
- Logs: `.build/swift-refactor-baseline/` (`mac-phase-3a.log`,
  `ios-phase-3a.log`, `vision-phase-3a.log`, `tests-phase-3a.log`).


## Checkpoint 3B — unreachable presentation retirement

Removed 1,110 further production lines after tracing private declaration callers:
three old smart-view grids and their private helpers; the unreferenced equation
workbench and its private presentation/check/assistance helpers; unused local
view state; an unconstructed private equation-typography view; and unused panel
route projections/activation shims. The baseline Transformations body was already
direct-edit/parameter-only and never referenced that workbench.

The live scene/animation folder grids and selection handlers are unchanged.
Transformations' body, parameter/management views, runtime access synchronization,
lesson-progress migration, focused-lesson initialization, draft migration, and
progress reconciliation were compared with the previous checkpoint and are
unchanged apart from whitespace. Lesson catalogs, unlock logic, stored progress,
drafts, check history data, and legacy route decoding remain. The current
browser still supports ratings, tags, music traits, Mixed visibility, category
selection, import/export, edit, delete/hide, and reveal actions.

This batch changes no reachable feature behavior. It uses compile checks and
source reachability/retained-handler audits, with no additional intermediate test
run and no test deletions. The earlier clean 154-test state check and 31-test
control check remain separate evidence for their respective changes.

Measured: 1,110 lines in this batch, 1,423 for Phase 3 so far, 3,759 cumulative
(3.90%). At this checkpoint the 40% target required 34,804 further lines removed. Phase 3's
original allocation still has 12,577 lines remaining; this checkpoint does not
close navigation/presentation or final acceptance.

- macOS Debug including Quick Look: passed before the final unused seven-line
  private filter helper was retired.
- iOS Debug: passed with the final source.
- visionOS Debug: passed.
- Logs: `.build/swift-refactor-baseline/` (`mac-phase-3b.log`,
  `ios-phase-3b.log`, `vision-phase-3b.log`,
  `retired-presentations-phase3b.json`).

### Checkpoint 4A — library scanning

The scanner owns recursive extension filtering, cache signatures, hydration
probing, cancellation, last-good-record retention, and UUID deduplication.
Typed adapters retain scene versus animation roots, probe-size limits, metadata
URL policy, format decoding, sorting, category stamping, and built-in exclusions.
Owner generation/root checks and publication methods retain their prior bodies
apart from generic result-member names. Unknown files and placeholders remain
untouched; scan code does not prune the store.

One new regression case checks unchanged-cache reuse, uppercase/nested files,
corrupt replacement recovery, and unknown-file survival. The clean serial run
passed 44 tests in LibraryFileScannerTests, ICloudStoreDeletionTests,
LibraryStoreLifecycleTests, LibraryIndexTests, LibrarySidebarTests, and
ExampleSceneDecodeTests. Logs: `*-phase-4a.log` under the baseline log directory.

This removes 196 production lines; the full repository/browser migration,
shared write/export policy, signed iCloud checks, and 6,500-line budget remain open.

### Checkpoint 5A — animation channels

Typed channel definitions now share capture, linear evaluation, spline geometry,
and endpoint extrapolation. Capture reads a single canonical scene snapshot.
Quaternion sampling stays normalized slerp, optional/effect fields remain linear
with the existing midpoint/nil policy, and formula arrays retain their equal-size
rule. Sampled keyframe metadata keeps the previous identity/name/duration and
default easing behavior. Raw capture rotation components and legacy decoding
remain unchanged. Synthesized encoding keeps all 43 flat keys and omits absent
optional values. The source audit matches all 36 ordinary domain capture lanes.

Two regression tests cover spline versus linear geometry, midpoint/nil switching,
formula arrays, rotations, sample metadata, and captured flat round trips.
AnimationSceneStateTests, AnimationKeyframeBatchTests, MusicReactiveIsolationTests,
and ExampleSceneDecodeTests passed together: 28 tests in four suites from one
clean serial run. All platform Debug builds passed (`*-phase-5a.log`).

Net removal: 137 production lines. Keyframe application, recording/attachment
acceptance, music presentation, and the phase's remaining 4,363-line budget are open.

### Checkpoint 3C — unreachable equation backend

The baseline Transformations screen hard-codes direct-edit mode; its private
`equationWorkbench` had no callers. After 3B retired that unreachable view tree,
this batch removes the backend used only by it: authored answer text, strict
Metal pattern lexer/matcher, vocabulary, hint progression, and check history.
None has an external production caller. The catalog retains the same ordered
20 stable lesson IDs/kinds. Runtime access policy, curriculum progression,
progress reconciliation, unknown future IDs, and draft migration retain their
previous bodies. Stored history keys are not cleared or rewritten.

Twelve tests for the removed workbench-only APIs were deleted. The identity
coverage test keeps its ID/kind assertions; progress, migration, runtime music
gating, recipe authorization, and actual shader source checks remain.
Source audit: `retired-equation-backend-phase3c.json` in the baseline log directory.

Net removal: 1,014 production lines; cumulative 5,106 (5.30%). All platform Debug
builds passed, including Quick Look in the macOS build. One clean serial run of
TransformationEquationUnlockTests passed: 15 retained tests covering identity,
progression, draft/progress migration, future IDs, runtime music gates, recipe
authorization, and actual shader source. Logs: `*-phase-3c.log`. This does not
close the broader presentation phase or its remaining 11,563-line allocation.

### Checkpoint 5B/6A — application channels and shader activation

The animation channel schema now owns all 21 optional presentation writes in
their prior order. Policies distinguish always-write, compare-live, and
compare-raw-keyframe lanes. One previous input replaces five independent caches;
nil lanes clear their comparison on the next input, saturation still normalizes,
gradient presets precede overrides, and absent music config resets to defaults.
The existing batched geometry/audio/manual-offset path stays explicit.
Source audit: `channel-writes-phase5b.json`. Phase 5 reduction: 70 further lines.

CustomShaderSession shares effect splitting/hashing, compiler ownership, cached
activation, compile/prepare/publish, cancellation/generation guards, and prewarm.
A complete SceneShaderBinding replaces parallel library/hash/pipeline storage.
Each renderer keeps its native pipeline builder, cache/retention policy, force
recompile actions, and ownership (per viewport versus process-wide spatial).
The spatial actor retains its reentrancy guard around local cache publication.
Phase 6 reduction: 150 lines. No shader or render-pass code changed.

Validation: all platform Debug compiles passed, including Quick Look. One clean
serial batch passed 35 tests in six suites: animation scene state, keyframe composition, music isolation,
prepared formula activation, surface effects, and scene preparation. Existing
stale-activation coverage now exercises supersession during compilation and
pipeline construction. Prewarm isolation, unchanged-cache reuse, forced prepare,
failure retention, and raw/live/nil animation gates are covered. Logs:
`mac-phase-5b.log`, `mac-phase-6a.log`, and `*-phase-5b-6a.log`.

Cumulative production reduction: 5,326 lines (5.52%); 33,237 more required for 40%.
Native device rendering/performance and the broader phase exit gates remain open.

### Checkpoint 3D/5C — remaining prototypes and presentation reuse

Removed the unused affine-group metadata parser and MandelboxConstructionStage
demo catalog after checking they have no external production references. Coxeter
shader behavior and recurrence construction/packing are retained.
Two obsolete prototype tests were removed; the GPU recurrence assertions use the
same explicit three-op fixture and remain in the retained suite. Phase 3 removes
178 more lines. Audit: `unused-prototypes-phase3d.json`.

A single canvas now draws ordinary easing and Bezier curves; the Bezier wrapper
keeps the optional handle lines/dots, while evaluation functions remain separate.
Compact song/playlist/album rows share artwork/text/chrome rendering; each owner
retains its original playback action, optional owner/duration rules, and data.
The attachment song picker and native library/drill-down flow are unchanged.
Source audit retains the exact Bezier overlay, plot metrics, and compact row
geometry (`presentations-phase5c.json`). Phase 5 removes 79 more lines.

All three Debug platform builds passed, including Quick Look. One clean serial
FractalPresetPersistenceTests run passed 25 retained tests. No extra UI tests
were added. Logs: `*-phase-3d-5c.log`. Device/visual acceptance remains open.
Cumulative production reduction: 5,583 lines (5.79%); 32,980 more required for 40%.

### Checkpoint 6B — viewport lifecycle

Mac and iOS coordinators now call the same viewport constructor/handler installer.
The helper retains device/layer validation, failable renderer replacement,
drawable-size and EDR configuration, startup observation, handler order, and weak
input capture. iOS keeps its native layer color-space assignment. Native gestures,
input release, drawable acquisition, and per-frame display headroom stay local.
Twenty other native methods match the prior source; audit:
`viewport-lifecycle-phase6b.json`.

Queued teardown keeps the original captured owner ID and MainActor hop; one
AppModel method owns its guard and clearing policy. Warmup completion now checks
that owner too, so an old pipeline callback cannot ready its replacement. A
regression test checks stale readiness, stale teardown, current readiness, and
current teardown while preserving the hosted model's prior state.

Net removal: 40 further production lines; cumulative 5,623 (5.83%). All platform
Debug builds passed, including Quick Look. One clean serial run passed five tests
in RendererLifecycleTests and InputOwnershipTests (`*-phase-6b.log`). Native
device/input acceptance and broader frame-policy work remain open.


### Checkpoint 4B — shared scene-document filesystem repository

Both managers now use `SceneDocumentStore<Document>` for typed scanning/cache,
filename policy, atomic per-file saves, batch saves, export/decoding, attributed
deletion, timestamped local backups, root observers, and metadata query lifetime.
The old implementations and private forwarding facades are removed. Their
observable collections, generation/root publication gates, pending-root edits,
preset seeding/migrations, default animation overlays, and playback stay with
the managers. All 30 preset and 46 animation public method names are retained.
Source audit also found 33 preset and 67 animation retained method bodies
unchanged after cache/codec field renames; changed storage callers were reviewed
separately. Local audit: `repository-phase4b.json`.

Format policies remain distinct: preset created-date ordering versus animation
natural-name ordering; placeholder probe sizes and metadata URL policy; preset
asynchronous token-guarded deletion versus synchronous animation deletion;
legacy visibility tags; and backup intervals, retention, paths, and filenames.
Replacement cleanup runs only after a successful write and targets decoded IDs.
Unknown/corrupt files and unrelated records survive routine edits. Animation
batch saves retain one cleanup scan rather than one per record.

The migration also fixes a cached-location boundary: after switching libraries,
a cached category URL from the old root cannot redirect single or batch saves.
The repository checks the existing component/symlink-aware containment policy
before reusing a cached directory. Regression coverage exercises both formats.

Measured net removal: **273 additional production lines**, including the new
342-line shared backend. Phase 4 now removes **469 of 6,500 targeted lines**;
**6,031 remain unsubstantiated in that allocation**. Cumulative production:
**90,510 lines**, **5,896 removed (6.12%)**, **32,667 more required for 40%**.
Nonblank reduction is 5,545 (6.35%); byte reduction is 272,594 (6.35%).
Tests remain separate at 17,413 lines. No tests were deleted in this batch.

Validation before the final root guard: all three Debug platform builds,
including Quick Look, passed. One clean serial run passed 46 tests in eight
suites: SceneDocumentStoreTests, ICloudStoreDeletionTests,
LibraryStoreLifecycleTests, LibraryFileScannerTests, SceneFileCodecTests,
StorageLocationContainmentTests, PresetCatalogVisibilityTests, and
SongAttachmentPersistenceTests. Logs: `*-phase-4b.log`.
Final root-guard code: all three platform Debug builds passed, including Quick
Look (`*-phase-4b-final.log`). A clean serial containment run passed three tests;
its method-level filter skipped the root regression, so that run is not cited
as root-regression evidence. The subsequent clean suite-level run passed all
three SceneDocumentStoreTests, explicitly including the old-root single/batch
save regression for both document formats (`tests-phase-4b-root-suite.log`).

The complete filesystem migration confirms that the original repository budget
was too optimistic. This layer is now shared; its remaining 6,031 lines cannot
be claimed from further wrapper extraction. Remaining Phase 4 work is browser/
editor collection composition, formula-specific identity/provenance policy, and
local/signed-iCloud/device acceptance. Phase 4 and the 40% goal remain open.


### Checkpoint 1C/2D — coherent formula definitions

FormulaCatalog now owns a single immutable FormulaDefinition per custom
registration: parameter schema, type/capability metadata, defaults, and revision
are published together under a Mutex. Built-in catalog entries and control
batches are immutable. The parallel FractalTypeRegistry, its independently
published custom overlay, and the metadata base class plus 12 subclasses are
removed; every production caller is migrated. FormulaCatalog is compiler-checked
Sendable rather than unchecked Sendable with several mutable dictionaries.

ParameterNodeRegistry caches a custom batch by its captured definition's token.
The batch retains that definition, so triplets, ranges, geometry-driven motion,
and UI metadata cannot come from different live edits. RenderSettings also
captures one definition for type-switch defaults and gesture validation. Its
selected shader metadata remains a scene-local value, preserving prepared-scene
isolation from later catalog edits. Same-ID re-registration still invalidates;
unregistering restores the placeholder and empty custom control batch.

The value table retains all 11 built-ins plus the custom placeholder: raw/wire
identities, names/icons/categories, picker visibility, fallback slots, quality
tiers, equations, supported effects/transforms, camera/shape defaults, gesture
assignments/ranges, and grab clamps. Custom sparse-slot defaults, declared
geometry/polar/march contracts, and reserved capability gates remain explicit.
No file-format or shader ABI change is intended.

Net removal: **426 additional production lines**, credited once to Phase 1.
Phase 1 now removes **1,325/1,500** lines, with **175** still open. Cumulative:
**6,322 lines (6.56%)**; **90,084** production lines remain and **32,241** further
lines must be removed for 40%. Nonblank reduction: 5,920 (6.78%); byte reduction:
289,057 (6.74%). Tests remain separate; no retained behavior tests were removed.
The two custom-descriptor tests now use the value factory; two focused tests
cover immutable captures and concurrent publication/control coherence.

Validation:

- macOS Debug build, including Quick Look: passed (`mac-phase-2d-final.log`).
- iOS and visionOS Debug builds: passed (`ios-phase-2d.log`, `vision-phase-2d.log`).
- One clean serial run: **71 tests in six suites passed** (`tests-phase-2d.log`):
  FormulaBatchInvalidationTests, BuiltInFormulaStudioDraftTests,
  ParameterCatalogTests, FractalPresetPersistenceTests, SceneStatePersistenceTests,
  and PreparedFormulaActivationTests. The new concurrent case publishes 256
  replacements while checking each captured definition and derived control batch.
- A standalone source comparison compiled the old and new metadata against the
  same external-type stand-ins. All **19 metadata policy groups** matched for
  **12 built-in/placeholder definitions and three custom contract variants**,
  including sparse, duplicate, and invalid parameter indices. This compares
  metadata policy; platform builds and retained tests check integration. Audit:
  `formula-metadata-comparison/{before,after}.json` and
  `metadata-comparison-phase-2d.log`.
- Full-suite, Release, target-device input/rendering, and performance acceptance
  remain open. This batch introduces no rendering or format implementation changes.

The audit of the largest files and exact repeated blocks did not establish a
safe thousands-line deletion. Rendering, navigation, animation lists, formula
controls, and library cards already share substantial behavior in the baseline.
This checkpoint removes a complete duplicate ownership mechanism, but its net
savings are hundreds, not thousands. The original 39,000-line allocation remains
unsupported; no feature removal, generated implementation relocation, or source
minification is authorized to close that gap.
