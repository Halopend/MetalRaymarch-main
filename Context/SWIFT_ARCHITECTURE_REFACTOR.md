# Swift architecture refactor

Branch: `codex/swift-architecture-refactor`

Baseline: 2026-11-22 working tree, including the staged renderer work.

Objective: preserve all features and platforms while removing at least 40% of
production Swift. Continue beyond that where it improves the architecture.

## Measurement and scope

The baseline is **96,406 physical lines in 223 production Swift files**:
95,437 application lines and 969 Quick Look runtime lines. Tests (17,286 lines)
and scripts (980 lines) are measured separately. The 40% threshold is **57,843
remaining production lines**, requiring **38,563 net lines removed**. The
original 30% minimum is 67,484 remaining lines.

Run `python3 Scripts/swift_refactor_metrics.py` to compare the current tree with
the checked-in baseline. New production files count against savings. Also track
nonblank lines and source bytes; no credit for minification, removing useful
comments, moving implementation into another language/resources, or hiding
handwritten logic behind generated output. Test deletions do not count toward
the production target. If code generation becomes necessary, account for its
generated Swift separately before claiming the target.

Existing staged changes are prior work: use this working-tree baseline for
attribution and keep refactor changes separate. During this work the prior
staged patch was committed externally as `6b483dd2`; its production files match
the captured baseline exactly. Do not rewrite that commit. A local copy of the staged patch and source baseline is retained under
`.build/swift-refactor-baseline/`.

## Phases and reduction budgets

These are allocated engineering targets, not achieved savings or guaranteed
forecasts. Each phase must remove its old implementation. Shared deletions are
credited to the phase that makes them, once. A missed budget requires a revised
plan; it does not authorize cutting a feature or weakening a data contract.

| Phase | Replacement and deletion boundary | Net line target | Cumulative removal | Remaining budget |
| --- | --- | ---: | ---: | ---: |
| 0 | Capture baseline, branch, feature contracts, and compile baseline | 0 | 0 | 96,406 |
| 1 | Typed parameter bindings and metadata projections; retire duplicated catalog wiring and redundant node/module facades | 1,500 | 1,500 | 94,906 |
| 2 | Domain structs as scene backing state; separate authored, device, and transient state; translate legacy formats at the boundary | 6,000 | 7,500 | 88,906 |
| 3 | Catalog-driven standard controls and shared navigation/presentation policy; retire handwritten repeated sections and commit wiring | 14,000 | 21,500 | 74,906 |
| 4 | Shared library repository and browser/editor composition; retire parallel scan, reload, hydration, file-operation, and list/grid plumbing | 6,500 | 28,000 | 68,406 |
| 5 | Typed animation channels and shared music mapping/presentation; retire repeated capture, interpolation, application, and provider UI handling | 4,500 | 32,500 | 63,906 |
| 6 | Shared frame preparation and application lifecycle with thin platform adapters; retire residual common orchestration and superseded adapters | 6,500 | **39,000 (40.45%)** | **57,406** |

Phases 3 and 4 contain the most aggressive budgets and need early reassessment
after the first complete migrated screen and library flow. Further savings are
an explicit stretch objective, rather than a reason to retain unnecessary code
once the 40% threshold is reached.

## Implementation sequence and phase validation

### Phase 0 — baseline

Record the source manifest and initial staged patch. Establish a successful
macOS build before changing runtime code. Keep all current test coverage until
its protected behavior and successor are identified.

### Phase 1 — parameter model

Start with key-path-backed scalar declarations and one engine-binding lookup
per routed descriptor. Preserve custom commits, integer rounding, capability
filters, placement/order, persistence flags, and playback offset semantics.
Then consolidate descriptor/node/module projections around the typed model;
keep engine metadata free of SwiftUI and usable by Quick Look.

Compile macOS, iOS, and visionOS at the phase boundary. Run the catalog and
parameter-composition suites once against a clean build. Confirm controls still
cover the same IDs and preserve out-of-range normalization, UI edits during
animation, and manual + audio composition. A first binding migration is a
checkpoint inside this phase, not completion of its full reduction budget.

### Phase 2 — scene state and compatibility

Make focused domain values authoritative behind the existing transaction
boundary. Retain an observable UI projection and immutable render snapshots.
Separate smoothing, audio/manual offsets, shader preparation, and device
preferences from authored scene data. Decode flat legacy fields and module
overrides into canonical state with the existing precedence; keep supported
wire-format exports and older-scene behavior.

Compile all three apps and Quick Look. Run scene-state/preset persistence,
quality decoding, scene preparation, and cancellation/restore coverage at the
boundary. Exercise load → edit → save → reload, legacy/current files, preview
cancel, custom formula activation, and scene-versus-session comfort rules.

### Phase 3 — controls and navigation

Build standard scalar, toggle, picker, and action sections from descriptors.
Use one edit command path across full controls, radial controls, control
finder, gestures, and music. Retain specialized formula, gradient, transform,
and spatial editors. Move presentation-local state into the owning feature so
ContentView no longer coordinates every screen. Share route/selection policy
across platform shells while retaining native input and accessibility.

Compile macOS during migration batches; compile iOS and visionOS after each
complete feature. At the phase boundary run navigation, input ownership, and
parameter composition coverage once. Compare before/after screenshots on each
platform and exercise pointer, touch, keyboard, gaze/hand input, accessibility,
restore, and all routes. Preserve control names, ranges, enablement, and order.

### Phase 4 — libraries and editors

Use a shared typed repository for enumeration, change signatures, hydration,
cancellation, generation checks, atomic writes, import/export, and backups.
Keep per-format codecs and content policy explicit. Compose the scene,
animation, and formula browsers from common collection behavior with typed
content adapters. Keep animation playback out of storage infrastructure.

Compile after each repository/browser migration. At the boundary run storage
containment, stale-root/reload, iCloud deletion, codec, and attachment persistence
coverage once. Exercise local and signed iCloud libraries, unavailable roots,
placeholder downloads, nested folders, unknown files, corrupt files, import,
rename, overwrite, delete, and relaunch. Unknown or undownloaded files must
survive routine edits.

### Phase 5 — animation and music

Describe typed continuous, discrete, optional, and quaternion animation channels
once and reuse capture/interpolation/application. Preserve interpolation math,
keyframe identity, optional override behavior, recording, scene sequencing,
attached song timing/fades, manual offsets, and music isolation. Share provider
presentation through the existing provider abstraction; keep platform service
capabilities and audio ingest/DSP behavior explicit.

Compile each changed platform. Run animation, composition, song attachment,
scene-switch gate, isolation, and audio lifecycle checks at the boundary. Exercise
record/play/pause/stop/seek, interpolation endpoints, scene changes during
playback, provider fallback, backgrounding, cancellation, and relaunch.

### Phase 6 — engine/platform adapters and final acceptance

Build on the existing SceneFrameEvaluator and UniformsBuilder; do not count
their existing sharing as new savings. Consolidate remaining shared frame
preparation, resource/lifecycle policy, and platform-shell commands. Retain
platform-specific Metal encoding, stereo/compositor behavior, hand tracking,
upscaler requirements, and Quick Look isolation.

Compile all targets including Release and Quick Look. Run one final clean serial
retained test suite, shader embed and Quick Look render gates, then exercise
built-in/custom scenes, screenshot/export, scene switching, audio, and each
platform's lifecycle. Device checks are required for visionOS rendering/input
and signed iCloud behavior. Use real-device evidence for performance claims.
Confirm the production source metric reaches the 40% threshold and audit the
feature matrix before declaring the refactor complete.

## Testing cadence and test reduction

During implementation, use incremental compile checks after coherent batches;
do not run the full suite after individual edits. Use focused behavioral suites
at phase boundaries and the clean serial retained suite at final acceptance.
The repository's incremental test mode can link stale modules, so only clean
test runs are cited as verification. Reuse one build process at a time.

Delete tests that solely pin retired implementation structure, duplicate a
retained behavioral contract, or exercise a removed internal facade whose
behavior is covered at its successor boundary. Consolidate repeated cases into
parameterized coverage where this reduces maintenance. For each deletion,
record the surviving behavior check in the change notes. Keep regression tests
for data loss, format compatibility, concurrency/lifecycle, composition, shader
contracts, and platform-specific behavior unless equivalent coverage replaces
them. Tests are not deleted merely to make a refactor compile or pass.

## Feature preservation matrix

These are acceptance obligations, not claims that manual checks have run. Each
phase that changes a row must record its compile/test/device evidence before
closing that row. Target-platform input and signed services need device checks.

| Feature surface | Preserve and check |
| --- | --- |
| Built-in/custom geometry | All built-in types, bundled scenes, embedded DE compilation, formula editor/import/export, live parameter edits, activation/cancellation |
| Scene construction | Primitives, warp stacks, ordering/groups, equation lessons/unlock progress, mappings and stable instance IDs |
| Visual presentation | Color/gradient editing and libraries, lighting/effects, surface effects, containment, device quality controls, screenshots |
| Animation | Keyframes, curves/easing, recording, playback/seek/loop, scene sequencing, manual/audio offsets, attachments and fades |
| Audio/music | Every existing provider, microphone/capture, authorization/fallback, library browsing, presets/mapping/isolation, background/recovery |
| Controls/navigation | Full panel, 2-D/spatial radial, finder, quick toggles, keyboard/shortcuts, pointer/touch, accessibility, saved routes |
| Spatial features | Immersive/mixed modes, tracking/status, hands/fingers, gesture assignment/sensitivity, safety bubble, environment reconstruction |
| Persistence/library | Current and supported legacy formats, local/iCloud roots, folders/categories/tags, edits/import/export/delete, hydration, backups, relaunch/session/preview restoration |
| Platform/runtime | macOS, iPhone/iPad, visionOS, Quick Look thumbnails/previews, stereo rendering, upscalers, lifecycle/resource recovery |
| Integrations | App Intents/Siri, sharing/SharePlay, external file opening, first launch, usage/ratings/MetricKit opt-ins and reports, benchmark tooling |

## Progress

Implementation and validation are tracked separately in the
[implementation checklist](SWIFT_REFACTOR_CHECKLIST.md).

- Phase 0: branch and baseline captured; original macOS source builds successfully.
- Phase 1, checkpoint 1A: shared key-path bindings for 55 presentation scalars
  and 11 routed UI bindings; routed descriptors obtain their engine facets once.
  Scene modules are immutable, compiler-checked Sendable values instead of a
  base class and two unchecked-Sendable subclasses. All 16 routed IDs, 58
  presentation IDs, and 50 module parameter names retain declaration order.
- Measured checkpoint 1A: **96,045 production lines**, **361 net lines removed
  (0.37%)**. At that checkpoint 1,139 lines remained in the phase allocation.
  See the checklist for current counts and remaining work.
- Validation: macOS, iOS, and visionOS Debug builds passed. One clean serial
  focused run passed **27 tests in 3 suites**: ParameterCatalogTests,
  ParameterCompositionTests, and SpaceModuleTests. The added parameterized
  behavioral check exercises UI-versus-engine writes for all 58 presentation
  controls. No tests were deleted at this checkpoint.
- Validation limits: the full suite, Release builds, Quick Look render gate,
  manual/device behavior, signed iCloud, and performance checks have not run for
  this checkpoint. They remain phase/final acceptance obligations above.
- Checkpoint 1B/2A: node/binding consolidation is implemented and domain-backed
  storage has started. Phase 1 budget reconciliation and Phase 2 canonical-state
  work remain open; Phases 3–6 have not started. Current status is in the checklist.
- Checkpoint 2B: atomic canonical capture, a typed legacy wire schema, shared
  preset defaults, and ordinary domain forwarding are implemented. See the
  checklist for measured reduction and validation evidence.

The focused run used the selected developer directory and headless host
environment from `Scripts/build.sh`, with `xcodebuild clean test`, the macOS
destination, `-parallel-testing-enabled NO`, and these filters:

```text
-only-testing:ThresholdTests/ParameterCatalogTests
-only-testing:ThresholdTests/ParameterCompositionTests
-only-testing:ThresholdTests/SpaceModuleTests
```

Local build/test logs are under `.build/swift-refactor-baseline/`.


- Checkpoint 2C implements canonical runtime backing and the authored/device/
  transient ownership boundary. Render snapshots reuse typed domains; legacy
  fields and keyed modules resolve to typed edits before the scene transaction.
  All platform Debug builds and a clean focused run of 154 tests passed.
- Budget evidence: Phase 2 has removed 1,437 lines against 6,000 allocated. Its
  4,563-line shortfall remains explicit in the checklist. The 40% target is
  unchanged; broad UI/library/runtime consolidation must supply the remaining
  savings, with early reassessment after complete migrations.

- Checkpoint 3A begins the controls migration: two complete standard control
  pages and 49 row presentations now use catalog-backed native rows. Specialized
  controls and conditional presentation remain explicit. All platform Debug builds and a clean focused run of 31 tests passed. See the
  checklist for actual savings and the first-screen budget reassessment.

- Checkpoint 3B retires unreachable private presentation trees: legacy smart-view
  grids, the already-disconnected equation workbench, and unused panel route
  projections. Live folder browsing, direct transform editing, and retained
  migration/runtime policies are unchanged. See the checklist for compile and
  reachability evidence; broader presentation work and the reduction goal remain.

- Checkpoint 4A shares scene/animation file scanning while retaining typed format
  adapters and owner generation/root publication guards. All platform Debug
  builds and a clean serial run of 44 storage tests passed. This removes 196
  production lines; full repository/browser and write-policy consolidation remain.

- Checkpoint 5A shares typed keyframe capture, linear/spline evaluation, and
  endpoint extrapolation, preserving the distinct interpolation and flat-wire
  policies. Three platform Debug builds and 28 focused tests passed; 137 net
  production lines removed. Application/provider consolidation remains open.

- Checkpoint 3C removes the unreachable equation workbench's remaining backend
  after checking it has no production callers. Stable catalog identities,
  curriculum/progress state, legacy drafts, and runtime access rules remain.
  All platform Debug builds and 15 retained tests passed. Measured reductions
  and remaining acceptance work are tracked in the checklist.

### Budget reassessment after the first migrations

The original 39,000-line allocation is an aspiration, not a supported forecast.
Completed migrations have delivered much less than their allocated budgets:
Phase 1 removed 899 lines; canonical-state work removed 1,437; 49 native control
rows removed 313; the scanner pilot removed 196; typed animation channels removed
137. Unreachable presentation/backend retirement is tracked separately in the
checklist and does not establish savings for live UI or renderer consolidation.

Keep 40% as the requested outcome and require measured deletion at every boundary.
Do not extrapolate the 14,000/6,500/4,500/6,500 remaining phase allocations into a
completion promise: much navigation, music-provider presentation, frame
preparation, and native renderer sharing already existed in the baseline.
Remaining active paths need complete migrations with explicit feature parity;
new adapters count against savings. None of the remaining budgets is achieved.

- Checkpoint 5B/6A shares optional animation write policy and custom-shader
  activation across renderer adapters. Native pipeline construction and
  per-frame composition remain explicit. Three platform Debug builds and one
  combined focused clean test batch passed; net reduction: 220 further lines.

- Checkpoint 3D/5C retires two unused transform prototypes and shares easing/compact
  music row presentation. Runtime recurrence/GPU contracts, song attachment,
  provider actions, and native drill-down remain. All platform Debug builds
  and 25 retained persistence tests passed; 257 additional production lines removed.

- Checkpoint 6B shares native viewport setup and handler teardown while retaining
  per-platform input/drawable behavior. Late readiness now observes the same owner
  boundary. All platform Debug builds and five lifecycle/input tests passed;
  40 additional production lines removed. Device acceptance remains open.


- Checkpoint 4B replaces parallel scene/animation filesystem backends with one
  typed repository, including atomic saves, attributed cleanup, codec/export,
  backups, and watcher lifetime. Managers keep domain/publication/playback policy.
  Root-scoped category reuse also prevents edits from returning to an old library.
  Net removal is 273 further lines after counting the new backend; Phase 4 has
  removed 469 against 6,500 allocated. The remaining 6,031-line phase budget is
  unsupported by the completed storage migration and must be reassessed against
  complete browser/editor migrations. Current cumulative reduction is 5,896
  production lines (6.12%); 32,667 more are required for 40%. See the checklist for
  three-platform compile evidence, the 46-test clean storage batch, and final
  three-test clean repository suite. Signed/device acceptance remains open.


- Checkpoint 1C/2D replaces the fractal descriptor inheritance tree and parallel
  runtime registry with one value-based FormulaDefinition publication. Custom
  controls retain their source definition; type-switch defaults and gesture
  validation share one capture. All platform Debug builds, including Quick Look,
  and a clean serial run of 71 tests in six suites passed. Net production removal:
  426 further lines; cumulative 6,322 (6.56%). Phase 1 has removed 1,325/1,500 lines;
  its remaining 175-line allocation and the broader 40% target stay open. The
  audit did not substantiate thousands more removable lines in a single remaining
  subsystem; the original aggregate forecast remains unsupported.
