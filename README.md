# Threshold:

## Origins

Threshold began with a question: **Could we render a fractal in real time?** The question led beyond speed and pixels to a deeper curiosity: what can it feel like to encounter mathematics as a place—to move through a shape made by a rule, and to change that rule while it unfolds?

Fractals are built through iteration. Apply a rule again and again, and simple operations can reveal intricate structure. Repetition gives the image its order; small changes that compound across iterations open onto chaos. Each rendered view is a finite calculation, yet the patterns invite us to look toward something without end. Threshold is an ongoing attempt to make that relationship tangible: a search for connection to the infinite through iteration, form, light, motion, and sound.

That is where Threshold’s language of **chaos and order** comes from. They are not separate themes added to the imagery; they emerge together from the iterative mathematics that shapes it. The work continues—as a renderer, a creative instrument, and an exploration whose next step is still being discovered.

Threshold is a continuous sensory space for exploring mathematical forms through light, motion, sound, and interaction.

![Threshold real-time Metal ray marching demo](Context/Media/metal-raymarch-demo.gif)

With a focus on control, expanding toolsets, realtime visualizations and standardization, the hope is to reduce the barrier to entry
for people to be able to supply their own contributions while being able to cross pollinate their efforts with others in a community output,
both self organizing through shared files and internally through code contributions. 

Under the hood threshold is a real-time Metal ray marcher for **macOS, iPhone, iPadOS, and visionOS**.
Other platform support not planned at this time, though a library is in development. DE written in metal may 
have webgpu compatibility but that has not yet been explored and would likely be subject to limitations.

## TestFlight
Try Threshold on Apple platforms through TestFlight:
[Join the Threshold beta](https://testflight.apple.com/join/M2h3z8JU)


## Scene file storage

New `.thresh` and `.threshanim` files are gzip-compressed JSON when that reduces
size. Readers detect the format by contents, so existing plain JSON files and
legacy extensions remain supported. Existing files are converted when saved; the
scene editor continues to display readable JSON.

A compressed file is a standard gzip member (RFC 1952) with nothing else around
it, so any gzip tool reads it without this app:

```sh
gzip -dc < "My Scene.thresh" | python3 -m json.tool
```

Decoding is capped at 64 MiB and checks each gzip member's length and CRC-32.
Multi-member gzip and trailing zero padding are accepted, as `gzip` itself does.
Files saved by development builds in the earlier private `THRSCN01` envelope
(LZFSE with a SHA-256 digest) still open and become gzip when saved again; app
builds from before the switch to gzip cannot open gzip scenes.
Formula files, internal JSON backups and checkpoints remain plain JSON.

To convert existing files in a folder from the command line (macOS with Xcode):

```sh
Scripts/scenes.sh compress "/path/to/Scenes" --recursive --dry-run
Scripts/scenes.sh compress "/path/to/Scenes" --recursive
```

Omit `--recursive` to process only the folder itself. Conversion keeps filenames
and exact JSON contents, verifies lossless decoding, and replaces each file
atomically. Gzip files are verified and skipped; files in the earlier `THRSCN01`
envelope are rewritten as gzip. Invalid files
remain untouched; other files continue processing. Exit codes: `0` success,
`1` file/traversal failures, `2` invalid arguments or folder. CLI regression checks:
`python3 Scripts/test_scene_cli.py`.

## Custom scenes are the core workflow
Write or import a portable DE, tune it live, then export a self-contained scene.

```mermaid
flowchart LR
    source["Metal DE body + parameter metadata"] --> formula["Standalone .threshfx"]
    formula --> validate["Validate the embedded-DE contract"]
    scene[".thresh with camera, lighting, and embeddedFormula"] --> validate
    validate --> compile["Compile a runtime Metal library"]
    compile --> render["Render, preview, and edit live"]
    render --> export["Export a portable .thresh or .threshfx"]
```
- **Custom scenes that travel:** A `.thresh` can embed its distance
  estimator, so a recipient gets the scene's geometry and its authored
  presentation together.
- **A real Metal DE contract:** Threshold injects a validated formula body into
  its renderer and calls a distance-only function for marching plus an
  orbit-aware function for coloring.
- **Live authoring:** On macOS and iPadOS, **Metal DE Studio** provides a source-first
  edit/compile loop. On every platform, `.threshfx` and `.thresh` files can
  be previewed, imported, shared, and reopened.
- **Designed for the rest of the app:** Custom geometry works at runtime with
  Threshold's camera, lighting, color, animation, music-reactive controls, and
  spatial interaction.


Start with the [custom-scene authoring guide](Context/CUSTOM_SCENES.md), then open
[Sphere Fold (Sample)](Threshold/Examples/Formulas/SampleSphereFold.threshfx),
[Accidental Sphere Projection](Threshold/Examples/Scenes/Accidental%20Sphere%20Projection.thresh),
or [Polychora 24-Cell](<Threshold/Examples/Custom%20Scene%20Example/Polychora%2024-Cell.thresh>).

> **Runtime safety:** Custom scenes are available by default. User-authored Metal source is validated before local compilation; malformed or expensive formulas can still fail to compile or render poorly.

## What is a fractal type?

A fractal type selects the rule Threshold uses to estimate the distance from a sample point to a surface. A type can be a simple seed shape, such as a sphere, or an optimized formula that combines a seed with an ordered sequence of transformations. A scene also stores the chosen parameters, any additional transformations, the camera and the appearance settings.

To build a variation, choose a primitive, add a mirror fold and a scale, then group the steps. Increase the group’s **Iterations** to feed each result into the next pass. **Add group input after each pass** adds the point that entered the group back to each result. This feedback changes the rule itself. Changing the seed leaves the editable steps in place.

### Explore a fractal

Open **Mandelbrot and Julia sets** in the shape encyclopedia to explore the maps independently. In **Transformations → Julia Step**, open the diagram to edit the scene's real and imaginary offsets by dragging the Mandelbrot marker. Drag the Julia marker to change the starting point for the example. Pick one of the first five iterations to locate it on the orbit. A star marks a value calculated beyond the escape cutoff. The 16- and 96-step map settings leave the scene's iteration slider unchanged.

In **Menger cross-sections**, switch between a horizontal and a diagonal cut and slide the plane through the sponge. Both views use the same finite construction.

Vision Pro uses 2D previews for scenes, transformations and the Julia guide. The immersive renderer stays stereoscopic.

### Keeping Vision Pro responsive

Vision Pro starts with fixed scaling. **Auto Quality** starts from your saved Render Quality, clamped to 60–80%. It adjusts the upscaler input between 30% and 80% of each eye’s output width and height. If the GPU stays over budget at 30% input, the renderer can lower Render Quality in small steps down to **60%**. The same floor applies when upscaling is unavailable. The renderer waits until you stop interacting before raising either setting. Manual settings are preserved.

The renderer keeps the most specialized compatible shader during input. When a change invalidates the **settled** shader, the **balanced** shader can keep numbers live and the **interactive** shader can also handle changing features. The five most recently edited controls stay live for up to 20 seconds. The renderer can reuse up to eight cached combinations.

During interaction the app uses compatible cached pipelines and defers new compilation requests. A new custom formula may have to wait for idle time before it can appear. Metal can still finish work submitted before input began.

If a scene takes longer than a quarter of a second to load, a **Loading scene…** indicator appears in the immersive space even when the controls are closed. It tells you when shader preparation is waiting for input to stop. It closes after the GPU finishes the first frame of the new scene.

### How a sequence becomes a cheaper calculation

A ray can sample the same formula many times. Even a small saving per sample adds up.

- **Specialize a formula.** A dedicated implementation can combine the steps in one loop, reuse intermediate values and precompute constants such as rotation coefficients. When the type and iteration count are known at compile time, Metal can remove unused branches and unroll loops.
- **Simplify the live stack.** Threshold omits disabled steps and can skip operations such as a scale of 1. Two adjacent full-strength mirror folds on all axes in the same group collapse to one because taking an absolute value twice gives the same result. The GPU receives the shorter sequence while the editor retains both steps.
- **Preserve the distance estimate.** Matching the final point alone is insufficient. Combining two twists can change the distance bound used to advance the ray. A seemingly idle step can also carry group feedback. Threshold keeps those steps when removing them would change the calculation.

Selecting a built-in type uses its dedicated formula. Simplifying an editable stack does not automatically convert it into a named type.

## What Threshold does around the scene
- **Performance:** Threshold is built for responsive, real-time fractal rendering. Rendering quality and performance work are measured on the target device rather than inferred from a simulator.
- **Scene data that travels:** Manage scenes, animations, music presets, and formulas on-device or in **iCloud Drive**. Exported files use the native share sheet, including **AirDrop** wherever it is available.
- **Assignable spatial interaction:** On visionOS, assign scalar controls or linked **X/Y/Z** parameter triplets to individual fingers for direct, multi-axis scene interaction.
- **Platform reach:** Threshold supports macOS, iPhone, iPadOS, and visionOS. The Apple TV viewer plays bundled scenes with a Siri Remote.
- **MIDI (planned):** MIDI control and integration are planned for a future release; they are not supported in the current build.
- **Interaction shaping (planned):** A future control-mapping layer will let you insert a function between an input and its target, tuning the response and feel of an interaction.

> **Vision Pro warning:** Performance is heavily dependent on the active scene, quality settings, and device conditions. Threshold is experimental and is not guaranteed to be a comfortable experience. Stop using it if it feels uncomfortable or switch to a more comfortable experience.

## Why Threshold is open

Threshold is a place to explore real-time fractal art, and it will be better with
more eyes, experiments, and ideas. We would love to build it with you. You do
not need to know every part of the renderer to help: trying the app, reporting a
rough edge, suggesting an interaction, sharing a scene, or improving a sentence
in the documentation all make a difference.

The original application code is released under the GNU General Public License,
version 3 or later. The practical terms are summarized below; the complete GPL
text is the authoritative agreement.


## GPL licensing agreement

Unless a source file or imported asset includes a more specific notice, the
Threshold application code is licensed as **GPL-3.0-or-later**. You may use,
study, copy, modify, and share that covered code, provided you follow the GPL
terms when you redistribute it or distribute a work based on it. In particular:

- Keep the copyright and license notices with the covered code.
- Make the corresponding source available when the GPL requires it.
- License covered modifications and larger combined works under GPL-compatible
  terms, as required by the GPL.
- Include the GPL notice and warranty disclaimer with distributions.

If you submit application-code changes through a pull request, please submit
only work you have the right to share and understand that accepted changes will
be distributed under the project's GPL-3.0-or-later terms. This is a friendly
summary, not a replacement for the license: read the
[full GNU GPL v3 text](https://www.gnu.org/licenses/gpl-3.0.html) before
redistributing the project.

The GPL notice applies to Threshold's original application code. Imported
formulas, shaders, artwork, and other third-party material keep their own
attribution and license notes; those notices remain part of the terms for that
material and must be checked before redistribution.

## Contributing

The easiest way to start is to use Threshold, find something that could be
clearer or more enjoyable, and tell us about it. Improvement feedback, bug
reports, design ideas, testing help, new scenes, and pull requests are all
welcome. A small, focused change is just as valuable as a large feature.

If you would like to contribute code to `main`:

1. Create your own branch and make the change there.
2. Open a pull request targeting `main`; please do not push directly to `main`.
3. Explain what changed, why it helps, and how someone else can try it.
4. Add clear test notes, including the platform, build, scene or preset, steps,
   and result. Mention anything you could not test locally.
5. For interface changes, include before-and-after images labeled with the
   platform, window size or device, and relevant scene/settings.

You do not need a perfect proposal before reaching out. Questions, early ideas,
and anything you would like to share are welcome at
[jean.fradet@me.com](mailto:jean.fradet@me.com). The goal is to make Threshold the
best, most expressive, and most enjoyable thing we can build together.

## Acknowledgements

Threshold has been shaped by many generous communities. Thank you to the
fractal-art community for the images, experiments, and continued investment in 
the space of inspiring math and expression. Maintainers of these projects have
ensured the awe the inspiring works with built with patience and dedication purely 
for the enjoyment of the math. Their imaginations and explorations spark many an 
interest and provide an example of the dedication many artist have to their craft in
the creation of art to explore. Human expression where sweating the details on combining 
the intensity of 3 channels over a grid has led to, in some capacity, all you see in the 
digital world. 

To the educators, I thank you for contributions to my knowledge with deeply back research 
underpinning the collective mindsets we agree to share in service to a process of independent 
evaluated perfection. 

The ideas in this codebase are guided by published techniques, listening to the thoughts of 
people I respect, my own desires, the ability to see something that doesn't exists before it exist
and the drive to get there. If you're works was in some capacity feaured in the project and you 
wish to remove them, please reach out and we would be happy to exclude them from wider release. 
For all licensing considerations, the provenance of the original source was either attempted to be 
logged to the best of abilities or judged under a prior works framework, as is the case from the mandlebox
and mandlebulb family appearing in several films.

If you feel we have missed a credit or you would like to add your own work to this project, please let us know at
[jean.fradet@me.com](mailto:jean.fradet@me.com) so we can evaluate. 

This file is the fast orientation for a fresh clone. Deeper docs:
[`Context/CUSTOM_SCENES.md`](Context/CUSTOM_SCENES.md) (custom-scene and embedded-DE guide) ·
[`PRIVACY_POLICY.md`](PRIVACY_POLICY.md) (current data practices) ·
[`Context/CLEANUP_AUDIT.md`](Context/CLEANUP_AUDIT.md) (cleanup audit) ·
[`Context/PERF_PUSH.md`](Context/PERF_PUSH.md) (perf backlog) · [`Context/`](Context/) (architecture).

## Requirements
- **Xcode 26 or newer with the macOS/iOS/visionOS or tvOS 26 SDK for your destination** (Swift 6). All app targets set `*_DEPLOYMENT_TARGET = 26.0`.
- The build scripts prefer `/Applications/Xcode-beta.app`, then use the active full Xcode selected by `xcode-select`. Override explicitly when needed:
  ```sh
  DEVELOPER_DIR="/path/to/Xcode.app/Contents/Developer" Scripts/build.sh mac
  ```

## Build & run

```sh
Scripts/build.sh mac       # ThresholdMac (fastest iteration; fragment render path)
Scripts/build.sh vision    # Threshold (visionOS; compute render path)
Scripts/build.sh ios       # ThresholdiOS
Scripts/build.sh tv        # ThresholdTV (Apple TV, tvOS 26+)
Scripts/build.sh test      # clean test — the ONLY trustworthy test run (see below)
Scripts/build.sh embeds    # generate an inspection copy of the embedded Metal sources
```
Local builds run with `CODE_SIGNING_ALLOWED=NO` (no provisioning needed).

### Apple TV viewer

Select the **ThresholdTV** scheme and a tvOS 26+ destination in Xcode. The viewer uses the shared Metal renderer and the scenes in `Threshold/Examples/Scenes`. It targets 720p at 30 fps. Choose **Hold** to pause the orbit. In full screen, swipe left or right to change scenes and press Back for controls. Scene editing stays on the other platforms.

- **Apple Music** requires the [MusicKit App Service](https://developer.apple.com/documentation/musickit/using-automatic-token-generation-for-apple-music-api) on the signed app ID and a subscription for catalog playback. Open Music, search, grant access and select a song. The results form the playback queue.
- **Spotify** plays independently. Choose external playback to stop the in-app player. Use the [Spotify TV app or Spotify Connect](https://support.spotify.com/us/article/spotify-on-tv/) to start and control music. If the TV stops playback when switching apps, use a separate Connect speaker. Threshold does not sign into Spotify or read its tracks.
- Orbit speed is independent of both services. No streaming audio is captured or analyzed.

# Experimental focus and current boundaries

Threshold is very experimental and intentionally still in motion. The project
is exploring how fractal rendering can keep following the medium's visual
traditions while moving toward a real-time workflow where the distance field,
lighting, and scene state can be computed every frame. It is a research surface
as much as it is an application, so behavior, file formats, performance, and UI
will continue to change.

The rendering methods explored so far include frame-to-frame caching and
upscaling through Apple's native upscaling tools. On visionOS, the current
upscaling path does not provide temporal support. It should therefore not be
read as a finished temporal-reconstruction solution; it is one of the practical
experiments helping us learn where the real-time tradeoffs are.

Ideas under consideration include domain transfers, manual input-function driven
scaling, and other ways to spend the per-frame compute budget more intelligently.

That is to say: ways to customize how user input maps to fractal input.
These are areas for exploration, not promises about the current release. 

# Portable scenes and formulas

Threshold is built around exchangeable files. The formats below are the current
supported surface:

| Format | What it contains | How it is used |
| --- | --- | --- |
| `.thresh` | A fractal scene, including optional audio mappings and embedded formula data | Load, save, share, and preview a scene |
| `.threshanim` | An animation scene and keyframe sequence, optionally with attached music | Share an animation |
| `.threshfx` | A standalone custom Metal formula or effect payload | Add a reusable formula to the library |

Music mappings and attached songs are traits inside a file, not separate file
types. Files with the older `.threshscene` and `.threshmp` (scenes) and
`.threshanimv` (animations) extensions still open, and Threshold writes only the
three extensions above.

### What makes a scene custom

For an embedded formula with `kind: "fractal"`, a custom `.thresh` is an
ordinary Threshold scene with an `embeddedFormula` payload. That payload holds
the Metal DE body, a stable identity, author-facing metadata, and up to 16
exposed parameters. On load, Threshold validates the payload, grafts it into
the renderer's known Metal interface, compiles a runtime library, and dispatches
it as the active custom fractal. A standalone `.threshfx` carries the same
payload in a small `{ "version": 1, "formula": ... }` wrapper. The separate
`kind: "spaceWarp"` payload changes the space feeding a built-in DE instead of
replacing that DE.

Each embedded fractal defines these two Metal entry points, named from its
`functionStem`:

```metal
FORCE_INLINE float DE_<Stem>_Dist(float3 pos, FormulaParams fp,
                                  float3x3 rot, int iterations);

FORCE_INLINE float DE_<Stem>(float3 pos, FormulaParams fp, float3x3 rot,
                             int iterations, int colorIterations,
                             thread OrbitData& orbit);
```

The lean `_Dist` form drives ray marching; the second form returns the matching
field and supplies orbit data for coloring.

This is deliberately **not** arbitrary `.metal` loading: the source must obey
the embedded-DE contract. The full
function signatures, JSON shape, parameter pragmas, and validation limits are
in [CUSTOM_SCENES.md](Context/CUSTOM_SCENES.md).

### Try a custom scene

1. Build and launch Threshold. Custom scenes are available immediately.
2. Open or import
   [Sphere Fold (Sample)](Threshold/Examples/Formulas/SampleSphereFold.threshfx).
   It is a standalone, editable DE with three parameters.
3. Load [Accidental Sphere Projection](Threshold/Examples/Scenes/Accidental%20Sphere%20Projection.thresh)
   for a complete scene whose DE is embedded, or [Polychora 24-Cell](<Threshold/Examples/Custom%20Scene%20Example/Polychora%2024-Cell.thresh>)
   for a 4D stereographic-projection example.
4. On macOS or iPadOS, open **Shape → Fractal Formula → Metal DE Studio** to create or
   edit a formula. Export the active result as either a self-contained
   `.thresh` or a reusable `.threshfx`.

Standalone `.threshfx` files placed in the selected library's `Formulas/` folder
are discovered automatically and can be exchanged through Files or the normal
share flow, including AirDrop where it is available. Scenes (music-reactive
ones included), animations, and formulas live under the selected storage root in
`Scenes/`, `Animations/`, and `Formulas/`, respectively; a `Music Presets/`
folder from older versions is still scanned for scenes. This keeps a
formula or scene portable without requiring it to be added to the Xcode
project.

### Sharing files with a performance report

MetricKit collects performance diagnostics automatically; no performance-report
file needs to be created or exported. If you have a file that helps reproduce a
problem, share the original supported Threshold file unchanged—for example a
`.threshfx` formula or `.thresh` scene—through Files, AirDrop, or the normal
feedback channel. Include the device, macOS version, active formula, and steps
to reproduce the slowdown.

### iCloud status

Threshold supports two storage modes: **On This Device** and **iCloud Drive**.
The selected root is the source of truth for managing scene data, and the app
watches it for changes. An always-local `Backups/` folder provides a safety net
and is not synced to iCloud. iCloud availability still depends on the user's
account, entitlements, network, and the build being used. Local command-line
builds are intentionally unsigned (`CODE_SIGNING_ALLOWED=NO`) and do not have
the iCloud entitlement, so iCloud behavior should be validated with a signed
device or TestFlight build. When iCloud is unavailable, local storage remains
the reliable fallback.

### Categories are intentionally limited

The formula and scene categories are deliberately small at this stage. They are
useful starting points rather than a complete taxonomy, and custom formulas may
still appear under a general custom category. Better grouping, discovery, and
community-oriented categories are welcome areas for feedback and contribution.

## Custom-scene examples

For a quick tour of the custom render path, launch `ThresholdMac` and load these
bundled scenes:

- [`Accidental Sphere Projection`](Threshold/Examples/Scenes/Accidental%20Sphere%20Projection.thresh)
  — a custom Mandelbox reconstruction with five exposed controls.
- [`Polychora 24-Cell`](<Threshold/Examples/Custom%20Scene%20Example/Polychora%2024-Cell.thresh>)
  — a 4D polychoron DE rendered through stereographic projection.
- [`Sphere Fold (Sample)`](Threshold/Examples/Formulas/SampleSphereFold.threshfx)
  — a standalone formula to import and edit first.

## Gotchas that will bite you (keep these in muscle memory)

1. **Shader embeds are automatic.** Each app and Quick Look target generates `EmbeddedMetalSources.swift` into its own Derived Sources directory before Swift compilation. Editing `Shaders.metal`, `ShaderTypes.h`, or a built-in formula header therefore updates both the static Metal build and runtime `.threshfx` compiler input in the same build. `Scripts/build.sh embeds` remains available only to inspect the generated Swift under `.build/Generated`.

2. **Edited a shader? Also clear the pipeline cache.** Dev builds reuse a stale PSO archive across shader changes:
   ```sh
   rm -rf "$HOME/Library/Application Support/ThresholdPipelineArchive"
   ```

3. **Only `clean test` is trustworthy.** Incremental builds can link a stale `Threshold.swiftmodule` and report a false "TEST SUCCEEDED"; parallel MTLDevice test hosts also crash into phantom failures. `Scripts/build.sh test` forces `clean` + `-parallel-testing-enabled NO`. `testfast` is the incremental (untrustworthy-pass) variant.

4. **Unsigned build + signed into iCloud = a CloudKit trap.** With `CODE_SIGNING_ALLOWED=NO` the app has no iCloud entitlement, but if you're signed into iCloud the analytics uploader used to throw an *uncaught* ObjC exception and **freeze the app in a crash-reporter modal** (looks like "the app hangs"). Guarded since 2026-07-07 by `UsageAnalytics.hasCloudKitEntitlement` (`SecTaskCopyValueForEntitlement`). If a freeze-on-launch ever returns, look there first — `sample <pid>` the process to confirm.

5. **CI protects every push and pull request.** It runs repository hygiene, clean serial tests, iPadOS/visionOS builds, and the Quick Look render gate. Performance timing remains local/on-device because hosted-runner GPU numbers are not stable evidence.

## Metrics and diagnostics

MetricKit is registered once during app-model startup for the macOS, iPadOS, and
visionOS app targets. Threshold receives both Apple's daily aggregate metrics and
diagnostic reports, including crash, hang, CPU-exception, and disk-write
diagnostics when the operating system provides them.

Threshold retains a bounded local set of the payloads so that a performance
report can include them when the user explicitly submits that report through
the existing sharing control. Background usage snapshots contain only counts
and aggregate settings; they do not include raw MetricKit payloads or call
stacks. This system diagnostic path is separate from the existing optional
usage-sharing analytics. MetricKit delivery is scheduled by the operating
system, so a local run cannot force an immediate report; use a TestFlight/device
build and inspect the app's MetricKit log category when validating delivery.

## What to test before opening a pull request

Always run the clean serial suite and the fastest relevant platform build:

```sh
Scripts/build.sh test
Scripts/build.sh mac
```

Add the following checks when the change touches the corresponding area:

- **Shared Swift, persistence, or navigation:** run the relevant unit tests and
  confirm a fresh launch, restore, edit, save, and relaunch. Note the exact test
  command and manual path in the pull request.
- **Metal, shaders, formulas, or rendering:** run `Scripts/build.sh embeds`,
  `Scripts/build.sh mac`, `Scripts/build.sh vision`, and
  `Scripts/ql_render_check.sh` when bundled scenes or Quick Look can be affected.
  Check at least one built-in formula, one custom formula, a scene load, and a
  screenshot or render-path change.
- **iPadOS or shared platform code:** run `Scripts/build.sh ios` and test the
  changed interaction on an iPad or simulator as appropriate.
- **Audio, gestures, animation, or external files:** exercise the happy path,
  cancellation/backgrounding, and relaunch/restore behavior on the target
  device. Include the exact gesture or file sequence tested.
- **Performance-sensitive work:** run `Scripts/perf-gate.sh` only with real
  on-device evidence, and record the device, scene, settings, and before/after
  measurements. Do not infer a performance claim from a simulator.
- **MetricKit changes:** verify that the app starts without delay, that the
  reporter is registered once, that background snapshots remain aggregate, and
  that raw payload inclusion is limited to an explicit performance-report
  submission. Because delivery is OS-scheduled, record whether this was
  validated with a device/TestFlight build or with the unit-level summary tests.

For interface adjustments, attach before-and-after images to the pull request.
Label each image with the platform, window size or device, and the relevant
scene/settings so reviewers can compare the same state. If the change has no
visual effect, say so explicitly in the test notes.

## Local commit guard (opt-in)

A pre-commit hook rejects accidental Finder/Xcode "Duplicate" files (`Foo 2.swift`, `Bar copy.metal` — this repo has been bitten by exactly that). Enable it once per clone:
```sh
git config core.hooksPath .githooks
```
Bypass a single commit with `git commit --no-verify`.
