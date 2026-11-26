# Building & testing Threshold

This project builds for **macOS, iPhone, iPadOS, and visionOS**. Most local
iteration happens against the **macOS** target — it compiles all of the Swift and
Metal in seconds and is the fastest way to catch breakage.

## TL;DR

```sh
Scripts/build.sh mac       # build ThresholdMac (full Swift + Metal compile check)
Scripts/build.sh test      # trustworthy unit suite (ThresholdTests) on macOS
Scripts/build.sh testfast  # incremental variant — ⚠️ can run STALE; never cite as green
Scripts/build.sh ios       # build the iOS scheme (generic device)
Scripts/build.sh vision    # build the visionOS scheme (generic device)
Scripts/build.sh embeds    # regenerate EmbeddedMetalSources.swift after a shader/header edit
Scripts/build.sh all       # embeds + mac + ios + vision + test
```

For an optimized local compile check, keep the same wrapper and select Release:

```sh
THRESHOLD_BUILD_CONFIGURATION=Release Scripts/build.sh vision
```

The default remains Debug. Release retains the project's existing whole-module
Swift optimization and Metal `-O3`; the wrapper does not change floating-point
math settings. Build success is not a headset performance measurement.

## The toolchain trap (read this first)

The command-line `xcodebuild` default toolchain can point at an older SDK and
fail or silently misbehave. Threshold requires Xcode 26+ with the macOS/iOS/
visionOS 26 SDKs. `Scripts/build.sh` prefers `/Applications/Xcode-beta.app`,
then uses the active full Xcode selected by `xcode-select`, and rejects an SDK
older than 26. Override it when Xcode lives elsewhere:

```sh
DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer" Scripts/build.sh mac
```

## Schemes & targets

| Scheme        | Target        | Platform   | Notes                                  |
|---------------|---------------|------------|----------------------------------------|
| `Threshold`   | `Threshold`   | visionOS   | The primary app. Compile-only: no test action. |
| `ThresholdMac`| `ThresholdMac`| macOS      | Fastest full compile; owns the test action and runs the suite. |
| `ThresholdiOS`| `ThresholdiOS`| iPhone+iPad| Compile-only: no test action.                 |
| —             | `ThresholdTests` | macOS   | Swift Testing unit suite, run on the macOS host. |

Builds pass `CODE_SIGNING_ALLOWED=NO` to avoid provisioning friction locally.

## Repository layout and local tooling

`Threshold/` contains the application, `ThresholdQuickLook/` its Finder extensions,
`ThresholdTests/` the unit suite, and `Scripts/` the development utilities.
[`Sources/`](Sources/README.md) holds shared reference shaders and icon artwork;
loose local media there is ignored. Design notes and historical audits live in
`Context/`. Build output belongs in the ignored `.build/` or `build/` directories.

Agent skills are optional, local tooling. Their `skills/` aliases,
`skills-lock.json`, and agent installation directories are ignored; builds and
tests do not require them. `Scripts/trace_summary.py` is a standalone Instruments
trace utility; run `python3 -B Scripts/trace_summary.py --help` for its options.

Enable the lightweight commit checks with `git config core.hooksPath .githooks`.
They reject duplicate artifacts and oversized files; CI also checks shell syntax,
scene metadata, and version consistency.

## Continuous integration

Every push and pull request runs the same repository-owned commands used
locally:

- clean, serial `ThresholdTests` on macOS;
- generic-device iPadOS and visionOS builds;
- the Quick Look all-scenes render gate;
- shell/resource hygiene checks.

Failed test jobs upload a seven-day `.xcresult` artifact. CI deliberately does
not judge GPU performance: use `Scripts/perf-gate.sh` locally and Vision Pro
measurements for performance-sensitive work. See [`ROADMAP.md`](ROADMAP.md) for
the active progression and completion rules.

## Running the tests

```sh
Scripts/build.sh test
# == xcodebuild clean test -scheme ThresholdMac -configuration Debug \
#       -destination 'platform=macOS' -parallel-testing-enabled NO \
#       -derivedDataPath .build/DerivedData CODE_SIGNING_ALLOWED=NO
```

The clean + serial flags are deliberate: `clean` re-links the test bundle
against the CURRENT module (incremental runs have produced false-green runs
against stale `.swiftmodule`s), and `-parallel-testing-enabled NO` avoids
parallel test hosts crashing under load and sweeping up phantom failures.
`testfast` skips `clean` for tight iteration only — re-confirm with `test`
before calling anything green.

### Local build constraints

- **One `xcodebuild` at a time.** Every `build.sh` subcommand shares the repo's
  `-derivedDataPath .build/DerivedData`, so concurrent invocations contend over
  build state and can corrupt it. To build in parallel (e.g. mac + ios in two
  terminals), give one of them its own directory:
  `THRESHOLD_DERIVED_DATA_PATH=.build/DerivedData-ios Scripts/build.sh ios`.
- **The suite boots the full macOS app.** `ThresholdTests` uses the app as its
  test host, so a trustworthy run includes the app build and costs several
  minutes cold — budget for it instead of killing the timer. `Scripts/build.sh ios`
  and `Scripts/build.sh vision` are compile-only by design (both schemes' test
  actions are empty); the tests run on the macOS host via `ThresholdMac`.

The suite uses **Swift Testing** (`import Testing`, `@Suite`/`@Test`/`#expect`),
not XCTest. Test files live in `ThresholdTests/` and are picked up automatically
(the target uses an Xcode file-system-synchronized group — no manual pbxproj
membership needed; just drop a `.swift` file in the folder).

### Note on the test target (history)

The `ThresholdTests` target was previously **not runnable from the command line**:
its `buildPhases` were empty (so `xcodebuild` compiled no sources and produced an
executable-less `.xctest` bundle), and its `MACOSX_DEPLOYMENT_TARGET` (15.0) was
below the app module's minimum (26.0). Both are now fixed in `project.pbxproj`, so
`Scripts/build.sh test` works in CI and locally. If you add a *new* test target,
make sure it has explicit `Sources`/`Frameworks` build phases and a matching
deployment target.

## After editing shaders

Each app and Quick Look target automatically regenerates its embedded Metal
sources when `Threshold/Rendering/Shaders.metal`, any module under
`Threshold/Rendering/Shaders/`, `ShaderTypes.h`, or a built-in
formula header changes. To generate an inspection copy manually, run:

```sh
Scripts/build.sh embeds   # generates an inspection copy under .build/Generated
```

The assembly keeps shader modules as headers in a single Metal translation unit.
The embed generator expands those modules in assembly order while retaining the
formula insertion marker used by the runtime compiler. Add new module paths to
`Scripts/metal_embed_inputs.xcfilelist` so Xcode rebuilds the embeds when they change.

The target-local generated file lets the runtime shader compiler build
self-contained `.threshfx` formulas while staying in sync with the static build.

## Known quirks

- The iOS simulator target is finicky; prefer the macOS target for quick checks
  and a real device / visionOS for behavioral and performance validation.
- Simulator builds skip persistent Metal pipeline archives. On iOS 26.5,
  serializing an archive can abort in `MTLLoader` with
  `Target device architecture is nil`; `do/catch` cannot intercept it. Pipelines
  compile normally in the simulator, with in-memory caching still available.
- visionOS-only code paths only compile under the `Threshold` scheme — build that
  scheme (`Scripts/build.sh vision`) before assuming a visionOS-only change is sound.
- Performance-sensitive changes (the per-frame render/audio paths) must be
  validated on Vision Pro — the device is GPU-bound and the simulator/Mac will not
  surface frame-time regressions.

## Performance claims

Do **not** cite a performance number (an `N×` speedup, a `<1 ms`, an fps, a
"saves N evaluations") unless it came from a real on-device measurement.

- The **only** citable source of perf numbers is [`PERF_LOG.md`](PERF_LOG.md) /
  `PERF_LOG.jsonl`, captured by the in-app Vision Pro benchmark sweep.
- The magnitudes in `Threshold/Rendering/PERF_TECHNIQUES.md` are **unverified
  estimates inferred from reading the code** — useful for locating *where* cost
  lives, never as proof of *how much* a change saves. That document's `STATUS:`
  markers and `file:line` references are code-grounded and fine to rely on; its
  numbers are not.
- When a PR or commit message needs to justify a perf change, measure it on
  device and quote the `PERF_LOG` figure. "Should be faster" with no number is
  better than an invented one.

## Curating built-in scenes

In Explore, open a scene’s editor, choose a rating, and use **Use Current Tweaks**
to capture live settings (including Cone Marching). **Save** updates that scene
without changing its ID. Built-in edits live in the user library.

Choose **Prepare Scene Export**, then **Share Exported Snapshot** to save the draft
as a `.threshscene` file. Add it to `Threshold/Examples/Scenes` to ship it with
the app; synchronized resources are discovered automatically. When replacing a
bundled scene, replace its existing file and retain its ID rather than adding a
second file with the same ID. Rebuild with `Scripts/build.sh mac`.

Explore labels bundled IDs **Built-in**, including locally edited copies;
other scenes show **External / Personal**. Existing user copies are preserved
when a new app build ships, so verify revised defaults in a fresh library.
Older scene files without cone strength preserve the destination’s setting.

## Collecting built-in scene ratings

Users can enable **Settings → Sharing → Share built-in scene ratings** separately
from usage analytics. Future successful rating edits to bundled scenes queue a
`SceneRating` event in the CloudKit public database. Personal scene IDs, names,
and contents are excluded. A rating of 0 means the user cleared the stars.
Events represent changes, not unique-user votes; do not interpret their counts
as a count of people. Failed uploads retry on the next rating edit, launch, or
session end; the local queue is limited to the most recent 100 events.

Before shipping, create the `SceneRating` record type in CloudKit Console with
optional fields `sceneID` (String), `rating` (Int64), and `timestamp` (Date/Time).
Configure the public database roles to let signed-in users create records,
with read access restricted to the creator/administrators, and deploy the schema
to Production. Inspect or export events through CloudKit Console. Unsigned local
builds cannot upload; verify delivery with a signed build and an iCloud account.
