# Vision Pro performance architecture review

Reviewed 2026-11-21 at commit `073dd68ffe6128b80538dcdad64e533e8ba7c916`.
Work branch: `codex/vision-pro-performance-architecture`.

## Immersive-entry crash investigation

### Loading-frame and drawable backpressure correction

The follow-up symptom is a brief flicker before termination, only on Vision Pro.
Read-only inspection of the headset's saved scene confirmed a restored
Theli Pseudo Kleinian scene with seven enabled warp operations, shadows, hand
attraction, audio modulation, and an active 3×3 convolution filter. This is
evidence of meaningful startup work, not proof of the termination's cause.

The renderer previously acquired the compositor drawable before waiting up to
100 ms for a GPU slot. On timeout it presented without initializing scene color
or depth; the portal pass used `.load` on those attachments. The first active
convolution pipeline also compiled synchronously on the frame path. Both paths
are now corrected:

- Acquire a frame slot before `queryNextFrame`, prediction, or drawable
  acquisition. A timeout requests and presents no compositor frame. Early
  returns release the slot; committed loading and scene frames release it on
  GPU completion.
- Prepare each newly loaded scene's exact fragment pipeline (and exact compute
  pipeline when that path is selected), plus active convolution, asynchronously.
  Keep one coherent startup snapshot so audio-driven specialization changes
  cannot continually move the compile target. A replacement scene or newly
  available shader binding supersedes the pending request.
- Until ready, clear all drawable color/depth targets, including both array
  slices. Loading is opaque black in full immersion and transparent in mixed
  immersion, with far reverse-Z depth. Attach the drawable's rate map, device
  anchor, and required compositor render context. Finish the portal pass before
  presenting. If an encoder or required portal pass cannot be created, do not
  present uninitialized attachments.
- Loading clears allocate no offscreen scene textures and compile no shaders.
  Nonessential renderer warm-up starts after the first scene submission. Clear
  frames are excluded from scene FPS/benchmark samples. Within an already
  visible scene, effect preparation retains the previous complete snapshot.

The loading-depth and portal setup follow Apple's
[reverse-Z depth contract](https://developer.apple.com/documentation/compositorservices/layerrenderer/drawable/depthrange)
and [render-context attachment requirements](https://developer.apple.com/documentation/compositorservices/layerrenderer/drawable/rendercontext/endencoding(commandencoder:)).
No scene shader math, render-quality setting, ray-step count, resolution, HDR
format, or convolution parameters are reduced. Live animation and normal
pipeline fallback behavior resume after startup preparation.

Local regression coverage includes GPU readback of poisoned stereo HDR/depth
targets for layered and dedicated layouts in opaque and transparent modes,
loading-command slot release, startup readiness, moving audio targets, scene
replacement, and retaining a complete scene during effect compilation.
The clean, serial macOS suite passed all 634 tests in 95 suites
(`/tmp/threshold-loading-tests-final.log`), including all four stereo-clear
cases. Fragment specialization parity again measured zero color and depth
differences. The visionOS Debug build passed
(`/tmp/threshold-loading-vision-debug.log`), and the final optimized visionOS
Release build passed (`/tmp/threshold-loading-vision-release.log`).
`git diff --check` passed. Existing staged work was left intact.
Headset crash resolution remains unconfirmed; validation for this change is
local only, as requested.

### Follow-up: crash persisted after the ordering correction

The headset's 22:01:24 and 22:01:44 reports have a different binary UUID from
the initial reports but the same Wakeboard termination and drawable wait.
The last report contains three concurrent environment mesh bakes and two
background fragment builds. This disproves treating the ordering correction
as a sufficient fix. The reports still omit the compositor's termination reason;
targeted unified-log collection has been requested locally because macOS
requires administrator authentication to retrieve it.

The follow-up review found a concrete renderer-lifetime defect: environment
tasks hold the renderer across suspension, but their cancellation previously
depended on `deinit`. A replaced loop could therefore leave its AR session and
CPU bakes running. The loop now explicitly stops owned tasks and ARKit on exit,
rejects new pipeline work after shutdown, and interrupts cancelled mesh bakes
without publishing partial grids. Registration IDs now guard queued immersive
state and startup-completion callbacks so an old renderer cannot close or mark
its replacement ready. Cancellation is rechecked after each render-loop yield.
Repeated setup callbacks for the same live compositor layer now reuse its
existing registration instead of creating another renderer; a different layer
still replaces and cancels the previous loop. Completion publishes the closed
state before clearing the matching registration, in one MainActor operation.
These changes preserve all active-scene shading and mesh-distance calculations.

Regression coverage exercises renderer replacement/stale callbacks and both
pre-start and mid-bake cancellation. This lifecycle defect is addressed, but
the repeated headset termination remains unconfirmed pending compositor logs
and a subsequent device run. No device installation or launch was performed.

The first full local test run crashed in MetricKit's asynchronous subscriber
removal after the new fixture disposed a second AppModel. That Mac-only test
host report has `EXC_BAD_ACCESS`, unlike the headset Wakeboard reports. The
fixture now uses the existing hosted model and restores its transient state.
Final local validation passed: visionOS Debug build
(`/tmp/threshold-crash2-vision-final.log`) and clean, serial macOS tests
(628 tests in 93 suites, `/tmp/threshold-crash2-tests-final.log`). The final
run includes the duplicate-layer guard, stale callbacks, cancelled bakes, and
legacy effect compatibility. Fragment parity again measured zero color/depth
differences. `git diff --check` passed. No performance or crash-resolution
claim is inferred from these local results.

### Initial report and submission correction

Read-only retrieval from the connected headset found repeated November 21
crashes in build 29 (visionOS 27.2.1). The 21:45:29 and 21:46:23 reports show
`EXC_CRASH / SIGKILL`, termination namespace `0x28`, code 0. Apple's
[XNU reason definitions](https://github.com/apple-oss-distributions/xnu/blob/main/bsd/sys/reason.h)
identify namespace 40 as `OS_REASON_WAKEBOARD`. Both render threads are waiting
in `cp_frame_query_drawables`; background fragment specialization is compiling.
These reports establish system termination, but do not contain the underlying
compositor reason or prove that shader compilation caused it. They are distinct
from earlier local Mac test-host reports.

The frame loop now calls `startSubmission()` before drawable acquisition,
matching [Apple's compositor sample](https://developer.apple.com/documentation/compositorservices/rendering_hover_effects_in_metal_immersive_apps).
Successful acquisition installs one `endSubmission()` cleanup shared by all
present paths. Empty/cancelled queries return without accessing the invalid
frame again. GPU command-buffer errors now enter unified logging even when the
app runs outside Xcode. Neither change modifies image quality or shader math.

This is a lifecycle correction and diagnostic improvement, **not a confirmed
resolution of the headset crash**. Validation remains local; no replacement app
has been installed or launched on the headset. Collecting the broader headset
unified-log archive required administrator authentication, which was unavailable.
A subsequent headset run is still needed to confirm the outcome.

Both local visionOS builds passed with the lifecycle correction and GPU logging:
Debug (`/tmp/threshold-crash-vision-debug.log`) and optimized Release
(`/tmp/threshold-crash-vision-release.log`).

## Current state: fluid feature removed

At the user's explicit request, the entire Navier Strokes feature has now been
removed. This supersedes the fluid-related implementation notes and validation
history below. The solver, Metal kernels and composite shaders, GPU parameter
types, texture/pipeline ownership, renderer integration on all platforms, eleven
controls, settings/preset fields, and dedicated fluid test are deleted.

Older scene and lighting files may still contain `navierStrokesEffect`; ordinary
unknown-key decoding ignores it, and subsequent saves omit it. No simulation
code or migration-only effect type is retained. Convolution, edge detection,
raymarch quality settings, and the other performance improvements remain.

Removal validation: clean, serial macOS tests passed (626 tests in 92 suites;
`/tmp/threshold-no-fluid-tests.log`). This includes legacy scene/lighting
compatibility and fragment parity, whose maximum measured color and depth
differences were both zero. The suite completed against the removal changes;
the later frame-lifecycle correction is visionOS-only, and GPU-error logging
is checked by the subsequent platform builds. Production-source searches found
no remaining fluid implementation or control references. Embedded shader
generation and `git diff --check` also passed.
The shared removal and diagnostics also compile successfully for iOS
(`/tmp/threshold-no-fluid-ios.log`).

The first implementation phase should establish trustworthy measurements and
remove compilation from active frame encoding. The renderer already makes
reasonable shared/private memory choices. Its larger architectural risks are
ownership across asynchronous work, scene-update latency, and inconsistent
pipeline preparation. Changing memory flags alone will not resolve these.

The findings describe the baseline before implementation, with Apple
documentation used for Metal contracts. Implementation progress is recorded
below. No device speedup is claimed: the repository's `PERF_LOG.jsonl` was empty
at the reviewed revision.

## Implementation progress

The first implementation batch addresses resource ownership and preparation
without changing raymarch/shading math, precision, sample counts, resolution, or
lighting. It also adds the missing fluid-field initialization kernel described below.

- Frame completion copies counter results before releasing the slot, including
  an explicit no-readback release for compute and encoder-failure submissions.
  A slot pool recycles the specific completed slot, including when CPU readbacks
  finish out of order. Counter allocation is all-or-nothing and both eyes share
  one collection flag.
- Screenshot requests have bounded single-capture ownership, use isolated
  counters with instrumentation disabled, and encode PNGs on a worker after GPU
  completion. An overlapping request returns nil instead of losing a continuation.
- Benchmark gates use atomic flags. Sweeps wait for scene activation, disable
  adaptive quality temporarily, reapply the fixed policy after each scene, and
  restore it without persisting overrides. Measurements reject old scene
  generations and flag changed quality, physical extent, or render configuration.
  Logs include commanded compositor quality, physical dimensions, snapshot age,
  slot wait, and CPU p95. Physical dimensions also expose compositor scaling that
  has not yet settled to the command.
- After the first complete frame, new convolution and fluid pipelines build on
  a worker using the binary archives. The renderer retains the previous complete
  snapshot until the requested effects are ready. Compilation failure retains
  that snapshot and retries with a delay. The first frame still uses the existing
  synchronous preparation path because it has no previous image to display.
- Pipeline invalidation uses individual build tickets and retains capacity until
  invalidated compiler work finishes. Old successes and failures cannot alter
  replacement builds. Neon scenes no longer use neon-disabled cache fallbacks.
- Diagnostic pipeline creation now uses Metal's async API on the profiler worker.
- GPU validation exposed an existing missing `strokesClear` shader, which made
  fluid pipeline preparation fail. The new kernel zeroes private r/rg/rgba fields
  per eye before their first use or after resizing. This restores the authored
  Navier effect where it previously silently bypassed rendering; that is an
  intentional visible bug fix, not a claim of pixel parity with the broken bypass.

Added regression coverage for release ordering, cache invalidation and capacity,
fixed benchmark quality and restoration, late scene samples, prepared stereo
convolution output, and byte parity of prepared/lazy stereo fluid simulations.

Pending device validation: first-use scene transitions, captures under GPU load,
long-running memory behavior, and fixed-quality timing/input-age measurements.
Evaluator ownership changes, pose-query scheduling, and memory cache-mode
experiments remain dependent on device traces. The next local implementation
phase is described below.

## Second implementation phase

- Fragment specialization now has one typed identity for frame comparison,
  cache keys, preset preparation, and function constants. Exact Vision Pro
  variants bake environment, hand-field, sphere-projection, and shadow toggles
  from the same immutable snapshot as uniforms. Tracking loss, missing room
  grids, and animated strength/blend values do not create variants.
- Presets prewarm compatible variants with unknown device feature gates left
  runtime-controlled. Live selection probes that same identity while an exact
  variant compiles. Shared quality variants with potentially conflicting
  lighting/secondary-iteration bakes are no longer fallbacks for exact requests.
  Fallback selections expire periodically so a failed or capacity-limited build
  is retried instead of remaining cached indefinitely.
- Sweeps default to frame timing without iteration atomics. An explicit March
  steps mode remains available. The runner restores prior counter settings,
  records the measurement mode/build configuration, and flags windows containing
  a mismatched counter mode, changed shader identity, or pipeline-variant
  transition (generic/preset/exact). Timing-only logs display an unavailable step count
  instead of suggesting that zero steps were measured.
- Sweeps sample `MTLDevice.currentAllocatedSize` and retain the maximum observed
  allocation size. This is a sampled Metal allocation peak, not total process
  memory or a guarantee of observing brief between-frame allocation spikes.
- Binary archive filenames include a generated SHA-256 fingerprint of shader
  and generation inputs, including standalone effects, plus Debug/Release
  identity. Hashing happens at build time. Archive lock waits, builds, hits,
  misses, and serialization have separate signposts for future traces.
- The build wrapper accepts `THRESHOLD_BUILD_CONFIGURATION=Release`, retaining
  the project's existing optimization flags and numerical settings. Debug
  remains the default.

No shader math, precision, resolution, iteration budget, or memory storage/cache
mode was changed in this phase. The new GPU test compares the actual shared
fragment body with and without the four new baked gates, keeping pre-existing
quality constants identical, for stereo built-in and custom formula inputs.
These are local correctness checks, not a Vision Pro speedup measurement.

## Local validation results — first phase

Validated on 2026-11-21 with Xcode 27.2 and the installed Metal toolchain.
The user requested local validation only; no headset deployment or timing run
was performed.

- `Scripts/build.sh test`: clean, serial macOS build and test run passed —
  621 tests across 91 suites. This includes actual Metal completion/readback
  ownership tests, invalidated pipeline capacity tests, fixed-quality benchmark
  restoration and legacy log decoding.
- Prepared and lazy fluid pipelines produced byte-identical stereo velocity
  and dye fields over three simulation frames, with nonzero dye confirming the
  effect executed. Convolution tests passed for prepared and lazy pipelines,
  covering sRGB output, transparency, HDR values, stereo, and viewport bounds.
  These checks cover the changed preparation paths, not whole-scene headset
  pixel parity.
- `Scripts/build.sh vision`: generic visionOS device build passed.
- `Scripts/build.sh ios`: generic iOS device build passed.
- `Scripts/build.sh embeds`: embedded Metal source generation passed.
- `git diff --check`: passed.

Builds used the repository's Debug configuration without signing. Release
profiling, peak memory, thermal behavior, and sustained frame/input latency
remain unmeasured. No numerical performance improvement is asserted from
compile or correctness tests.

## Local validation results — second phase

- Final clean, serial `Scripts/build.sh test`: **626 tests in 92 suites passed**.
  Coverage includes feature/cache identity, preset fallback identity, benchmark
  counter isolation, allocation-peak accumulation, shader-variant transitions,
  legacy log decoding, and build-fingerprint freshness.
- The offscreen raster test compared 16 feature combinations for both built-in
  Mandelbox and its exported custom formula, in both eyes. Maximum observed
  color and depth differences were both **zero**. The fixture checks that each
  toggle actually changes an image and that rays hit geometry. Existing quality
  and iteration constants are held identical on both sides of the comparison.
- `Scripts/build.sh vision`: generic visionOS Debug build passed.
- `THRESHOLD_BUILD_CONFIGURATION=Release Scripts/build.sh vision`: generic
  visionOS Release build passed. Compiler invocation confirmed whole-module
  Swift optimization and Metal `-O3`, retaining existing fast-math settings.
- `Scripts/build.sh ios`: generic iOS Debug build passed.
- Embed generation, shell syntax checks for the changed scripts, and
  `git diff --check` passed.

All validation remains local. Raster tests cover the shared fragment body;
compositor behavior, real hand/room tracking, first-frame effect preparation,
sustained headset performance, thermals, and total memory behavior still need
device validation. Evaluator ownership, pose-query scheduling, and memory-mode
experiments remain deferred until those traces support a concrete change.

## Scope and quality contract

Reviewed the visionOS compositor loop, scene evaluation and hand-input handoffs,
uniform and readback buffers, bindless environment resources, rendering and
post-processing targets, shader preparation, pipeline caches, build settings,
and the on-device sweep. Mac/iOS code and existing tests were consulted where
they expose shared contracts or an implementation to reuse.

Preserve authored resolution, compositor render quality, foveation, HDR format,
march precision, iteration and step limits, lighting, effects, and scene timing.
Do not introduce lower precision, different normals, fewer shadow samples,
reduced simulation resolution, or a different rendering path as performance
fixes in this work. Existing adaptive behavior must be held fixed during A/B
measurements so quality changes cannot masquerade as optimizations.

## Architecture and ownership

```mermaid
flowchart TD
    Input[ARKit pose and hand input] --> Render[Renderer actor on render executor]
    UI[UI and scene edits] --> Settings[Transactional RenderSettings]
    Audio[Audio snapshot and animation] --> Eval[MainActor scene evaluator]
    Settings --> Eval
    Render --> Request[Coalesced evaluation request]
    Request --> Eval
    Eval --> Snapshot[Immutable evaluated scene snapshot]
    Snapshot --> Render
    Compile[Background library and pipeline preparation] --> Cache[Pipeline caches]
    Cache --> Render
    Render --> Slot[Acquire one of two frame slots]
    Slot --> Encode[Write shared uniforms and encode Metal passes]
    Encode --> GPU[Single Metal command queue]
    GPU --> Present[Compositor presentation]
    GPU --> Completion[Readback and slot release]
    Completion --> Slot
```

`Renderer.renderFrame` waits for the compositor's optimal input time, queries
tracking and a drawable, waits for an in-flight slot, consumes a completed scene
snapshot, assembles uniforms, encodes, and presents. The fragment path uses
vertex amplification for stereo; the adaptive compute path writes per-eye
textures and then resolves them to the drawable. Mixed passthrough uses the
fragment path. Progressive immersion adds a required drawable render-context
pass before presentation.

Two slots protect dynamic uniforms, tile uniforms, rate-map data, and spatial
menu instances. GPU-only intermediate textures are private, tracked resources
used on the same command queue. They need pass dependencies and retained
lifetimes; duplicating every large texture per CPU frame would unnecessarily
increase the working set. The residency set deliberately holds only stable
buffers, avoiding retention of every obsolete texture size.

Scene evaluation is separate from frame encoding. `SceneFrameEvaluator.request`
returns the last completed snapshot while scheduling MainActor work. Scene
generation checks prevent showing the previous scene after a committed switch,
but ordinary animation and parameter updates can remain stale while MainActor
is busy. A nonblocking renderer therefore does not imply fresh input.

Relevant sources: `Renderer.swift`, `RendererTaskExecutor.swift`,
`Core/RendererFrameLoopHelpers.swift`, `Core/RendererSetupAndSession.swift`,
`Core/SceneFrameEvaluator.swift`, and `App/SceneFrameCoordinator.swift`.

## Findings in implementation order

### 1 Frame slots are released before benchmark readback

**Confirmed synchronization defect, high priority.** In `Renderer.swift:1165`,
a completion handler signals the in-flight semaphore. The fragment handler at
`:1461` subsequently reads the shared benchmark buffer. Once the semaphore is
signaled, the CPU can acquire that slot again and clear its counters at `:1378`.
GPU completion alone does not protect the subsequent CPU read from another CPU
write. Registering separate handlers provides no ownership boundary covering
both operations.

Copy the counters into a value before releasing the slot, in one completion
operation. Publish that copied value asynchronously afterward. Cover every
submitted branch and keep the existing release on an unsubmitted early return;
release exactly once. Do not make slot release wait for actor scheduling or UI
publication. Also make counter allocation all-or-nothing: the current
`compactMap` can leave one counter buffer shared by two slots if one allocation
fails.

Validation: a deterministic lifecycle test should hold readback pending and
prove the slot cannot be recycled, then exercise error and early-return paths.
Metal validation and an on-device sweep must confirm correct counters under GPU
backlog. [Apple's completion-handler contract](https://developer.apple.com/documentation/metal/mtlcommandbuffer/addcompletedhandler(_:))
places these callbacks after GPU execution; CPU ownership still belongs to the app.

### 2 The sweep does not enforce constant compositor quality

**Confirmed measurement gap, high priority.** `Analytics/PerfSweepRunner.swift`
sets `tileSize = 0` and `resolutionScale = 1` once before loading scenes. It does
not disable `adaptiveRenderQualityEnabled` or pin compositor `renderQuality`.
`Renderer.renderFrame` continues running the adaptive quality controller.
Vision Pro's compositor quality is distinct from the MetalFX resolution scale,
and MetalFX spatial upscaling is currently disabled on this platform.

Capture and restore the complete measurement policy, enforce it after every
scene activation, and record actual per-scene quality and physical render
extent. A scene load must not silently undo the benchmark mode. The run-level
`PerfRaymarchConfig` is currently captured before scene loads; record the
effective per-scene settings as well. Reject or flag a sample window when its
quality or render path changes.

Add CPU and GPU percentiles, slot-wait duration, snapshot age, compile/cache
events, and memory high-water marks. Keep an uninstrumented timing run separate
from iteration-count runs because the latter perform per-hit GPU atomics.
The existing sweep primarily covers fragment steady state; it cannot validate
compute latency, first-use compilation, or scene-switch hitches by itself.

### 3 Effect activation still compiles on the render actor

**Confirmed blocking work, high priority.**
`Renderer.postProcessFragmentSourceTextureIfActive` calls
`NavierStrokesRenderer.isReady`, which reaches `ensurePipelines`. That method
synchronously constructs ten compute pipelines. The same frame path calls
`StereoConvolutionFilter.pipeline`, which synchronously builds a render pipeline
on its first use. These builds bypass the main renderer's binary archive.
`profilePipelineComponents` also creates its diagnostic pipeline before entering
its detached task.

Prepare immutable effect pipeline bundles off the render actor, deduplicate
requests, and attach them to scene preparation. Publish a bundle only when all
required pipelines are ready. Preserve the active scene until a requested scene
and its effects can activate together; silently omitting the effect would violate
the quality requirement. Separate immutable pipelines from mutable fluid state.
Archive descriptor-based builds and retain bounded retry/backoff on failure.

Validation: cold and warm activation of convolution and Navier scenes, repeated
toggles, cancellation during preparation, compiler failure, and a Metal System
Trace confirming no synchronous compilation inside frame encoding.

### 4 Scene updates depend on MainActor availability

**Confirmed dependency; practical latency needs measurement.**
`Core/SceneFrameEvaluator.swift:50` coalesces requests and publishes a completed
snapshot. Its evaluation method and the audio/animation adapters are MainActor
isolated. `request` also enters the settings transaction before returning, so it
can contend with evaluation holding the same recursive lock.

Measure snapshot age at consumption, request-to-publication latency, and lock
wait before changing ownership. If UI load measurably delays updates, move the
pure evaluation state to a dedicated serial owner, with immutable audio,
animation, and manual-input messages. Keep scene generation and shader binding
atomic with their parameters. The hand-gesture dispatch already coalesces
pending work; preserve its elapsed-time accounting during any refactor.

Validation: replay identical input timestamps and compare evaluated settings,
animation timing, audio offsets, scene switches, and gesture output. Stress the
control window while measuring in-headset response. Higher FPS with old scene
snapshots is not an acceptable result.

### 5 Fragment specialization leaves disabled features compiled in

**Confirmed opportunity; speedup unmeasured.**
`Core/RendererPipelineCache.swift:464` leaves environment and hand-field constants
undefined on visionOS fragment pipelines. The shader defaults those constants
to enabled. `FunctionConstantConfig` has no sphere-projection field, and the
exact fragment configuration does not supply its existing `shadowsEnabled`
field. Compute selection already specializes the environment and hand gates.

Derive feature constants from the same immutable frame used for uniforms.
Use one typed specialization identity for exact lookup, fast-path comparison,
preset prewarming, and configuration construction. Include every baked feature
in that identity. Keep runtime-controlled generic pipelines available while an
exact variant compiles, and avoid specializing transient tracking loss.

Audit fallback compatibility first: the selector explicitly allows neon-off
fallbacks for a neon request. A pipeline with a conflicting baked feature must
not substitute for an authored scene merely because it is cached. Generic
fallbacks should preserve all requested features.

Validation: generic/exact image comparisons for built-in and custom formulas,
all affected feature combinations, rapid changes while compiling, and preset
prewarm-key parity. Do not combine this change with new math or sample counts.

### 6 Vision pipeline invalidation lacks build generations

**Confirmed lifecycle gap.** Vision render/compute builds are tracked by string
key. `forceRecompileShaders` clears caches but does not invalidate pending build
identities. Insertion removes pending bookkeeping before testing whether a
custom key matches the active formula. A pre-clear completion can repopulate the
cache; hash matching cannot distinguish an old and a new build of the same key.

Use generation-tagged build tickets for success, failure, and cancellation,
following the existing viewport `SpecializationCache` model. Invalidate tickets
when clearing or evicting the corresponding cache. Separate whether a completed
pipeline is retained from whether it is selected for the active frame; otherwise
rapid formula switching discards potentially reusable work.

`PipelineCacheLifecycleTests` tests ticket semantics in `SpecializationCache`
and bounded storage in `BoundedPipelineCache`; it does not exercise the visionOS
renderer methods above. Add lifecycle coverage at their shared policy boundary.

### 7 Screenshots share mutable resources across capture requests

**Confirmed missing exclusion; overlap requires concurrent requests.**
`Core/RendererScreenshot.swift` owns one continuation, one uniform buffer, and
one output texture. Two requests before processing can replace a continuation;
a request while capture is executing can rewrite its shared uniform buffer.
PNG conversion runs inside the Metal completion handler. The copied uniforms
also retain `benchCollectSteps`, while capture binds a live frame's counter
buffer as a supposed dummy. A screenshot during a sweep can therefore write
benchmark counters.

Give capture explicit single-flight or bounded queue ownership and resume every
request exactly once. Disable benchmark writes in the capture's uniform copy
and use dedicated counter storage. Copy readback bytes after GPU completion,
then encode PNG off the Metal callback, retaining each resource until its final
consumer finishes. Preserve shader identity with the captured snapshot as part
of a broader capture-correctness pass; the current screenshot pipeline is bundled.

### 8 Pose queries precede a potentially long slot wait

**Confirmed ordering; impact unmeasured.** `Renderer.swift:1032` queries the device
anchor before the semaphore wait at `:1104`, which allows a 100 ms timeout.
Hands are queried after that wait, using the predicted frame timestamps.
The result can be an old device-anchor prediction accompanying later hand data
when the GPU is backed up. Increasing the number of slots would add memory and
latency without addressing this ordering.

Trace the wait relative to compositor input and submission deadlines. Evaluate
acquiring capacity earlier and querying the device anchor as late as the
compositor contract permits. Preserve the separate trackable-anchor and device
presentation timestamps. Keep the current two-slot policy until a device trace
demonstrates a better latency/throughput tradeoff. Reprojection should not be
treated as eliminating application input latency.

## Memory policy

| Resource | Current ownership and storage | Recommendation |
| --- | --- | --- |
| Fragment uniform ring | CPU writes, GPU reads, shared | Keep shared and CPU cacheable. Screenshot capture reads it on CPU. |
| Tile uniform and rate-map rings | CPU populates per slot and eye, GPU reads, shared | Keep shared. Benchmark write-combined only after proving CPU cache pollution and no CPU readback. |
| Benchmark counters | CPU clears and reads, GPU writes, shared | Keep cached shared storage; fix ownership and allocation failure handling. |
| Environment SDF grid | CPU builds a new shared grid, frame holds exact snapshot | Preserve immutable publication and explicit bindless resource declarations. |
| Compute outputs and fluid fields | GPU produces and consumes, private | Keep private and tracked; avoid unnecessary per-frame duplication. |
| Post-process source | GPU render target sampled by later passes, private | Keep private; measure aggregate allocation peaks during resizing and effect switches. |
| Spatial label atlas | CPU uploads and GPU samples, shared | Lower-priority candidate for staged private upload, only with measured benefit. |
| Screenshot depth | GPU attachment, private, discarded after pass | Candidate for memoryless storage on supported hardware; low priority because captures are occasional. |
| Compositor depth and progressive stencil | Compositor contract and later consumers | Preserve ownership and required stores; do not blindly replace with memoryless resources. |

Apple recommends storage modes according to actual CPU/GPU access, including
shared storage for CPU-populated resources and private storage for GPU-owned
intermediates. Memoryless textures suit temporary render attachments whose
contents do not need to survive the pass. [Apple GPU storage guidance](https://developer.apple.com/documentation/metal/choosing-a-resource-storage-mode-for-apple-gpus).

Write-combined memory is specifically for CPU writes without CPU reads, and
Apple cautions against enabling it without evidence of cache pollution.
It is not a universal faster form of unified memory.
[Apple CPU cache guidance](https://developer.apple.com/documentation/metal/mtlcpucachemode/writecombined).

Keep automatic hazard tracking initially. Heap aliasing and untracked resources
would add synchronization obligations; consider them only after a resource
lifetime trace shows a meaningful memory or driver cost. Track the aggregate
working set, including in-flight replaced resources, rather than relying only
on individual texture size limits.

## Compilation and cache policy

Keep the existing asynchronous runtime `makeLibrary` path and its coalesced
requests. Main render/compute specialization is already dispatched off actor,
bounded to three pending builds per kind, and has retry backoff. The archive's
lock protects lookup, capture, and serialization together; removing that lock
without an alternative ownership model would introduce races.

Remaining improvements should distinguish source synthesis, library compilation,
function specialization, pipeline compilation, archive lock wait, and archive
I/O. Detached synchronous builds still occupy cooperative-pool threads, and
archive serialization can delay other builders under the shared lock. Measure
these separately before introducing a dedicated compilation executor or changing
archive ownership. Prefer visible-scene preparation over speculative prewarming.

The archive filename includes GPU, OS, and bundle version. A local shader rebuild
does not necessarily change the bundle version, despite the comment claiming it
does. Metal validates pipeline identity, so this is not proof of stale pixels.
Use a shader-build fingerprint for predictable invalidation and diagnostic
reproducibility; measure any startup hashing cost. Keep runtime source identity
separate from bundled shader identity.

The project Release configuration specifies whole-module Swift compilation and
Metal `-O3`, while `Scripts/build.sh` selects Debug, with Swift `-Onone` inherited
from the project. Use Release builds for device performance conclusions and
record resolved settings, toolchain, SDK, build identity, and validation status.
Do not turn on additional fast-math assumptions or change numerical precision as
part of this optimization effort.

## Implementation sequence and acceptance criteria

1. **Measurement and ownership:** fix completion/readback ordering, isolate
   screenshot counters, enforce fixed sweep quality, and add snapshot-age and
   compile-event telemetry. Capture the first repeatable Vision Pro baseline.
2. **Compilation outside frame encoding:** prepare effect bundles asynchronously
   with scene activation and archive them. Add ticket-based invalidation for
   vision caches. Measure cold launch, first use, and warm scene switching.
3. **Equivalent shader specialization:** unify feature identity, audit generic
   fallback parity, then add missing visionOS constants one feature at a time.
4. **Input freshness:** use traces to decide whether scene evaluation ownership
   or frame-slot acquisition ordering needs restructuring. Preserve deterministic
   scene transactions and elapsed-time behavior.
5. **Targeted memory experiments:** compare cache policies on eligible upload
   buffers and temporary attachment storage individually. Retain only measured
   wins with stable output and bounded memory under repeated transitions.

For implementation, run the repository's clean serial `Scripts/build.sh test`
and the visionOS compile check `Scripts/build.sh vision`; run builds sequentially
because they share DerivedData. Changes to shared rendering code also need the
affected platform compile checks. These checks establish correctness and API
compatibility, not Vision Pro performance.

On device, collect fixed-quality A/B GPU average and p95, CPU encoding and slot
wait percentiles, input/snapshot age, missed frames, allocations, and memory peaks.
Include built-in and custom scenes; fragment and compute; full, mixed, and
progressive immersion; hand/environment interaction; convolution and Navier;
scene switching during compilation; captures; and prolonged use with UI activity.
Record device/OS, thermal state, quality, foveation, dimensions, scene identity,
and cold/warm cache state. Use identical captured inputs for image parity where
live head and hand tracking would otherwise confound comparisons.

Land one independently measured lever at a time. Acceptance requires preserved
output, no increased input age or memory growth, and repeatable target-device
evidence for the cost that change addresses. A universal maximum-performance
claim cannot be established by static review or a simulator run.
