# Custom scenes and embedded distance estimators

Threshold's custom-scene format makes the distance estimator part of the
artwork. Instead of sending a scene that depends on a separately installed
shader, you can embed a small Metal source body in the scene itself. The app
validates it, compiles it into the existing renderer at runtime, and keeps all
the normal scene controls around it.

This guide is for a `kind: "fractal"` payload: a custom distance estimator.
`kind: "spaceWarp"` uses the same container but is a different extension point;
it changes the space feeding a built-in DE rather than defining the DE itself.
Older payloads may omit `kind`; Threshold treats those as fractal DEs for
backward compatibility.

For a visual introduction to domain transformations, open the
[Space Transformations Explorer](../SpaceTransformationsExplorer.html) in a browser.
It is a standalone reference alongside the shader contracts below.

## The portable workflow

```mermaid
flowchart LR
    author["Author a Metal DE body"] --> fx[".threshfx: reusable formula"]
    fx --> import["Preview / import"]
    author --> scene[".thresh: scene state + embeddedFormula"]
    scene --> import
    import --> validate["Validate source and parameter metadata"]
    validate --> compile["Synthesize and compile an MTLLibrary"]
    compile --> live["Live renderer"]
    live --> quicklook["Live Quick Look preview for embedded-DE scene and music-preset documents on macOS"]
    live --> share["Export, share, reopen"]
```

Choose the packaging that matches the thing you want to share:

| File | Use it when | Formula placement |
| --- | --- | --- |
| `.threshfx` | You want to share a formula or effect for reuse in several scenes. | `{ "threshfx": 2, "effect": { ... } }` (see [The `.threshfx` file](#the-threshfx-file)) |
| `.thresh` | You want to share a finished composition. | The normal scene data has an `embeddedFormula` property. |

A scene with an embedded formula retains its portable scene state—camera,
palette, lighting, environment, audio-reactive, space, and motion settings.
Gesture preferences remain local to a device; use a `.threshanim` document for a
keyframed timeline. Exporting the active custom scene keeps that formula
attached; exporting the formula creates a standalone `.threshfx` file.

On macOS, an embedded-DE `.thresh` can also receive a live Quick Look
preview. A standalone `.threshfx` receives formula metadata in Quick Look; load
it in Threshold to render and edit it.

## Try the supplied examples

1. Build and run Threshold.
2. Custom scenes are available immediately; no beta or opt-in setting is required.
3. Open or import
   [`SampleSphereFold.threshfx`](../Threshold/Examples/Formulas/SampleSphereFold.threshfx).
   It is the most approachable standalone example.
4. Then open a fully authored scene:

   - [`Accidental Sphere Projection.thresh`](../Threshold/Examples/Scenes/Accidental%20Sphere%20Projection.thresh)
     — an embedded Mandelbox reconstruction with five controls.
   - [`Polychora 24-Cell.thresh`](<../Threshold/Examples/Custom%20Scene%20Example/Polychora%2024-Cell.thresh>)
     — a richer 4D, stereographic-projection DE.

On macOS or iPadOS, open **Shape → Fractal Formula → Metal DE Studio** to create
a formula or edit the active one. The editor parses parameter
comments immediately and compiles on a short debounce; if a new compile fails,
the last good shader remains rendered.

## The `.threshfx` file

Every save writes format 2. One number versions the file, and nothing is left
for the reader to infer:

```jsonc
{
  "threshfx": 2,
  "effect": {
    "kind": "surface",            // required: fractal, spaceWarp, surface, atmosphere or filter
    "id": "user.surface.matte",
    "name": "Matte",
    "entry": "Surface_Matte",     // the function the renderer calls
    "source": "// @param 0 \"Ambient Fill\" default=0.16 min=0 max=1 step=0.01\n…"
  }
}
```

- `entry` is the function's whole name: `DE_<stem>` for a fractal (its lean
  twin `DE_<stem>_Dist` is implied), `sceneDE` for a scene function,
  `Surface_<stem>` for a surface, `Filter_<stem>` for a filter, `Atmosphere_<stem>` for an atmosphere, `customSpaceWarp` for a space warp (whose
  stem, part of the effect's identity, is stored as `stem`).
- Parameters are written once. A source that declares them with `// @param`
  lines has no `params` array; a source without those lines keeps the array.
- `abi` is the entry points' signature (1, 2, or 3 for a scene function) and
  sits beside `dependencies`, `polarRotation`, `marchProfile`,
  `geometryBindings` and `sceneFunction`. `implicitHelpers: true` marks a
  formula written before dependencies were declared; it still sees every
  bundled helper.

Version-1 files (`{ "version": 1, "formula": { "schemaVersion": …,
"functionStem": …, "metalSource": … } }`) still open, and a formula's source
hash is the same whichever version it was read from. App versions before
format 2 cannot open format-2 files. Scenes (`.thresh`) still embed the
version-1 `embeddedFormula` object.

## What an embedded formula looks like

The following is the relevant fragment inside a `.thresh`; it is not a
complete scene document. A standalone `.threshfx` file uses the shorter
version-2 layout described in [The `.threshfx` file](#the-threshfx-file).

```jsonc
{
  "fractalType": "custom",
  "embeddedFormula": {
    "schemaVersion": 1,
    "kind": "fractal",
    "id": "org.example.threshold.starter-sphere",
    "name": "Starter Sphere",
    "category": "Custom",
    "author": "Your Name",
    "description": "A minimal embedded-DE example.",
    "functionStem": "StarterSphere",
    "metalSource": "...the Metal source below...",
    "params": [
      {
        "index": 0,
        "name": "Radius",
        "default": 1.0,
        "min": 0.05,
        "max": 4.0,
        "step": 0.01
      }
    ],
    "defaultIterations": 1,
    "defaultColorIterations": 1
  }
}
```

`functionStem` is used to form the two required functions. A simple analytic
sphere demonstrates the complete embedded-DE body:

```metal
// @param 0 "Radius" default=1 min=0.05 max=4 step=0.01

// Called for every ray-march step. Keep this version lean.
FORCE_INLINE float DE_StarterSphere_Dist(float3 pos, FormulaParams fp,
                                         float3x3 rot, int iterations) {
    (void)rot;
    (void)iterations;
    return length(pos) - max(fp.params[0], 0.001f);
}

// Called where Threshold needs orbit data for coloring. Keep its geometry
// equivalent to DE_StarterSphere_Dist and populate every OrbitData field.
FORCE_INLINE float DE_StarterSphere(float3 pos, FormulaParams fp,
                                    float3x3 rot, int iterations,
                                    int colorIterations,
                                    thread OrbitData& orbit) {
    (void)colorIterations;
    float d = DE_StarterSphere_Dist(pos, fp, rot, iterations);
    orbit.trap = dot(pos, pos);
    orbit.trapIteration = 0;
    orbit.trapPosition = pos;
    orbit.finalP = pos;
    orbit.iterationsUsed = 1;
    return d;
}
```

Threshold provides `FormulaParams`, `OrbitData`, `FORCE_INLINE`, the rotation
matrix passed as `rot`, and shared helpers such as `hasRot1Precomputed(fp)`.
Do not redeclare them. Formula parameters read from `fp.params[0]` through
`fp.params[15]`; the `params` metadata turns those slots into named controls.

The `// @param` comments are the live editor's source-of-truth for control
declarations. They are ordinary Metal comments, so they are safe to keep in the
source. When hand-authoring a `.threshfx`, keep the JSON `params` array aligned
with those comments; saving through Metal DE Studio writes the matching metadata
for you.

## Contract and limits

The runtime compiler is deliberately narrow. It compiles a formula body inside
Threshold's renderer rather than accepting a general Metal project.

- Use a nonempty, stable `id`; choose a `functionStem` matching
  `[A-Za-z_][A-Za-z0-9_]*`.
- Provide both `DE_<Stem>_Dist(float3, FormulaParams, float3x3, int)` and
  `DE_<Stem>(float3, FormulaParams, float3x3, int, int, thread OrbitData&)`.
  Both must return the same underlying distance field. The orbit-aware function
  must set `trap`, `trapIteration`, `trapPosition`, `finalP`, and
  `iterationsUsed`.
- Keep `metalSource` at or below 64 KiB. `#include`, `#import`, and `@import`
  are rejected, so put the formula body directly in the payload.
- Use unique parameter indexes from `0` through `15`. The renderer passes these
  values every frame, so changing a value does not require recompiling the DE.
- Runtime compilation is asynchronous and cached in memory for the current
  renderer session. The first activation of a formula compiles the full
  synthesized renderer source (~400 KB), which takes tens of seconds on
  current Apple Silicon; after that, the compiled library is reused for the
  session. Browsing the Custom Scenes tab starts compiling its formulas in
  the background, so a tap often lands on an already-compiled library.
- Keep work bounded: the DE runs repeatedly while ray marching. Guard divisions,
  avoid undefined values, and begin with modest iteration counts.

The host applies its domain transforms and DE scale around the custom formula.
The formula should therefore describe its own object or fractal field—not try to
recreate the app's complete renderer or include external shader files.

## Test an authored formula

Before sharing a custom scene, import it on the target device and test a save,
reopen, and export cycle. For repository changes, run:

```sh
Scripts/build.sh test
Scripts/build.sh mac
```

The clean test suite decodes every shipped example and compiles every bundled
formula and embedded DE in the scene/preset example directories through the
production runtime compiler. For Metal or Quick Look changes, also run
`Scripts/build.sh embeds`, `Scripts/build.sh vision`, and
`Scripts/ql_render_check.sh` as described in [CONTRIBUTING.md](../CONTRIBUTING.md).

## Common failures

| Symptom | Check |
| --- | --- |
| The scene refuses to load. | Make sure the payload is a fractal DE (`kind: "fractal"` or legacy omitted `kind`), not `kind: "spaceWarp"`, and check the validation/compiler error. |
| The compiler says a DE is missing. | The function stem and both required names must match exactly. |
| The formula compiles but coloring looks wrong. | Ensure the full DE writes every `OrbitData` field and uses the same geometry as the `_Dist` variant. |
| A file works locally but not after sharing. | Export the `.thresh` with its active formula embedded, or share the `.threshfx` alongside the scene. |

## Optional combined evaluation for custom space warps

Existing space-warp sources continue to provide `customSpaceWarp` and
`customSpaceWarpDEScale`. Authors can additionally define
`THRESHOLD_CUSTOM_SPACE_WARP_COMBINED` and implement this optional Metal hook:

```metal
#define THRESHOLD_CUSTOM_SPACE_WARP_COMBINED
float3 customSpaceWarpCombined(float3 p, float strength,
                              float param1, float param2, float param3,
                              thread float& deScale) {
    // Example: uniform expansion, computing the factor once for both outputs.
    float factor = 1.0f + strength;
    deScale = factor;
    return p * factor;
}
```

The renderer calls the combined hook for distance samples, including the hot
raymarch path. `deScale` is the local distance-estimator divisor, not an accumulated
stack derivative: assign a finite, positive conservative stretch bound consistent
with `customSpaceWarpDEScale`. The returned point must agree with `customSpaceWarp`.
Keep both original functions: point-only and divisor-only probes still use them.
The example's corresponding original functions return `p * (1.0f + strength)`
and `1.0f + strength`, respectively. As before, non-positive strength bypasses
custom evaluation in the combined path.

Compute shared geometry in local variables inside the hook. Its lifetime is one
sample; do not reuse it after another transform changes the point. This contract
does not require built-in operation IDs, CPU-side parsing of custom mathematics,
or a shared-memory cache. It optimizes the existing custom-warp override; it does
not yet add user-defined entries to the editable built-in transform stack.

Built-in operations use the same point-plus-divisor pattern internally, with an
adapter for operations that retain separate functions. Their uniform layout and
live stack ordering remain unchanged. Run the GPU numerical regression from the
repository root with `swift Scripts/check_transform_evaluation.swift`.
Add `--benchmark` to compare the legacy and combined evaluators with GPU timings.
This isolates transform evaluation; it does not predict full-scene frame rate.


### Portable shader contract (formula schema 2)

New Studio drafts use `schemaVersion: 2` and carry a `shaderContract` with
`version: 1`, an explicit `dependencies` array, and optional `polarRotation`
parameter motion and `marchProfile` (`omegaCap`, `hitThresholdScale`, `startDistance`).
These marching values follow the native equation when exported. Studio drafts of the standard formula headers preserve their original
entry-point names and shader bodies. For example, BoxFold Mandelbulb declares
`dependencies: ["mandelbulb"]`; standalone equations declare `dependencies: []`.
The compiler includes the transitive module dependencies and selects the
embedded equation's dispatch without compiling unrelated built-in equations.
Supported module names are the cases of `FormulaSourceModule` in
`Threshold/Formulas/EmbeddedFormula.swift`.

Polar motion is shared with native descriptors: an angle parameter uses
`{"angle":{"index":4}}`, and rotation of two parameters uses
`{"plane":{"x":0,"y":1}}`. The editor preserves the contract, capabilities,
author attribution and default iteration counts through edits and saves.
Formula source identity includes the contract version and resolved dependency
set; metadata-only motion changes do not require recompiling GPU code.

Schema-1 files retain their original implicit access to bundled helpers. They
continue to load without source rewriting. Older readers reject schema-2
formulas rather than silently dropping dependencies. The container version is
independent of the formula schema version.

macOS/iOS and Quick Look compile the same shared fragment renderer without
adaptive compute, temporal compute, and distance-cache bake entry points.
visionOS retains the complete shader profile. Custom activation prepares a
correct generic pipeline before publishing the library; exact specialization
runs afterward, with the generic pipeline retaining runtime parameter values.

### Context-aware equation ABI (contract version 2)

Mandelbox now uses one source file, `Threshold/Formulas/Mandelbox/Mandelbox.h`,
for native rendering and Studio exports. Native symbols live in the
`BundledFormulas` namespace; exported source retains its original function names
and is editable without renaming helpers. There is no separate Studio equation.

Contract version 2 adds a final `FormulaEvaluationContext` argument to both
entry points. It carries precomputed geometry, sphere projection, and fractional
iteration requests. Equations using this ABI own projection inside their
recurrence; the renderer does not also project their input domain. `OrbitData`
can supply derivative scale and a Jacobian, so external equations can use the
same normal path as native equations. Version-1 equations keep their existing
signatures and domain-projection behavior.

Optional `geometryBindings` maps declared numeric parameter indices to
`minDistance`, `foldingLimit`, `sphereRadius`, and `fractalScale`. Each mapping is
optional; indices must be distinct. Built-in descriptors and external contracts
use the same bindings for gesture capabilities, spring smoothing, core-control
aliases, animation bases, and manual/audio offsets. Formula slots hold authored
targets; frame snapshots expose the smoothed values in both the slots and shared
geometry uniforms. Explicit formula keyframe values take precedence for bound
channels; otherwise the shared geometry keyframe fields drive them. Mandelbox's
exported scale range comes from the same control specification as the internal
scale control. Animation documents mark this canonical slot convention with
`geometryParameterVersion: 1`. Older built-in animations normalize their
historically authoritative geometry fields into bound slots once during decoding;
new captures write matching aliases. This preserves existing authored motion
without a separate playback path.

### Frame-level shader ownership

Compilation prepares immutable library/hash/generic-pipeline bindings. Preparing
an unrelated formula does not alter visible rendering. Preset application and
animation scene setup select the formula binding in the same transaction as
scene parameters. Each `RenderSettingsSnapshot` retains that binding and formula
metadata; rendering, pipeline keys, and background builds use that snapshot's
resources. An older captured frame remains valid through later switches,
detaches, and cache eviction. Rebinding after renderer startup changes the scene
generation so evaluation cannot reuse a snapshot from the previous renderer.

### Reproducible compilation benchmark

Export production-generated sources with:

```sh
TEST_RUNNER_THRESHOLD_SHADER_BENCHMARK_SOURCE_DIR=/tmp/threshold-compilation-sources Scripts/build.sh test
swift Scripts/benchmark_formula_compilation.swift /tmp/threshold-compilation-sources 3
```

The export includes sphere, Quaternion Julia, Theli Pseudo Kleinian, and Box Fold
Mandelbulb fixtures in separate directories. The standalone benchmark rotates variant order and uses a fresh numerical salt
per round, shared by all variants. It compares full legacy dependencies, full
explicit dependencies, and fragment-only explicit dependencies. It reports
library compilation, function specialization, and warm recompilation separately.
It does not purge driver caches or measure frame rate or end-to-end activation.


### Reproducible end-to-end activation benchmark

After exporting source fixtures as above, measure library compilation and both
generic fallback and scene-specialized render-pipeline creation:

```sh
swift Scripts/benchmark_scene_activation.swift /tmp/threshold-compilation-sources box-fold-mandelbulb 3
```

Pass `quaternion-julia`, `theli-pseudo-kleinian`, or `sphere` as the fixture
name to measure another formula. The output reports source synthesis, library,
function, and PSO stages separately. The measured host results and limits are
in [`Context/SCENE_ACTIVATION_BENCHMARK.md`](SCENE_ACTIVATION_BENCHMARK.md).

## Surface effects (`kind: "surface"`)

Open **Look → Surface Effects** to choose Standard or the bundled Simple effect,
import a `.threshfx`, or open **Surface Effect Studio** with New/Edit on macOS
and iOS. Save in the Studio to add the effect to the reusable library. Prepare
an export and use Share to write a standalone `.threshfx`.

Surface effects have their own sixteen parameter slots. They coexist with a
custom fractal or space warp without changing its equation or parameters.
**Mapping** still selects the scene's gradient coordinates; **Light Animation**
controls the scene's spotlight movement and audio response. A surface shader
receives those light values and chooses how to shade the surface.

The required entry point is:

```metal
// @param 0 "Ambient Fill" default=0.16 min=0 max=1 step=0.01
FORCE_INLINE float3 Surface_Matte(SurfaceInput input, FormulaParams fp) {
    float diffuse = max(dot(input.normal, input.lighting.sunDir), 0.0f);
    return input.baseColor * (fp.params[0] + diffuse);
}
```

Package it using the existing `.threshfx` container, with `kind: "surface"`,
`functionStem: "Matte"`, the source above in `metalSource`, and matching `params`
metadata. No distance-estimator functions are required.

`SurfaceInput` supplies model-space `position`, `normal`, `viewDirection`, the
mapped `baseColor`, `lighting` (`PrecomputedLighting`), `time`, and
`useSceneColors`. With **Use Scene Colors** enabled, `baseColor` comes from the
scene's palette and Mapping Mode. When disabled, `baseColor` is zero and the
shader should supply its own palette. The return value replaces surface shading;
fog, glow, grading, and other downstream processing still apply. The custom path
does not run the standard renderer's shadow or ambient-occlusion marches.

[`Simple Surface.threshfx`](<../Threshold/Examples/Formulas/Simple Surface.threshfx>)
preserves the original Simple equation: its height palette, fixed directional
light, ambient fill, and square-root brightness curve. It defaults to its own
colors; enable Use Scene Colors to combine its shading with any Mapping Mode.
Its light is deliberately fixed, so Light Animation does not move it. Old scenes
with `lightingMode: "simple"` resolve to this effect with their saved ambient fill.

Scenes store the complete definition and instance parameters in `surfaceEffect`
(and the canonical display domain), so reopening does not require installing the
library file. Parameter edits use uniforms; source edits compile a new combined
shader. A failed compile keeps the previous working effect and scene visible.

## Filters (`kind: "filter"`)

A filter is a Post Processing layer written in Metal. It runs on the finished
image in display pixels, after upscaling, reading the result of the layer
above it. Add one from **Look → Post Processing → Add Layer → Written in
Metal**: the bundled Posterize, Chromatic Aberration and Film Grain, the
filters in your library, **Import .threshfx…**, or **New Filter…**, which
opens Filter Studio on macOS and iOS.

```metal
// @param 0 "Levels" default=5 min=2 max=16 step=1
float3 Filter_Posterize(FilterInput input, FormulaParams fp) {
    float levels = fp.params[0] - 1.0f;
    return floor(input.color * levels + 0.5f) / levels;
}
```

`FilterInput` supplies this pixel's `color`, its `position` in display
pixels, the image's `resolution`, `time` in seconds, and `read(offset)` and
`luma(offset)` for the pixel `offset` pixels away (clamped to the image).
The layer's Amount blends the result over the input. Each filter compiles
into its own small library (CustomFilterPipelines), so it never recompiles
the scene; until it is ready, or if it fails to compile, the layer passes the
image through. Scenes store the filter's definition and values in the layer.

## Atmospheres (`kind: "atmosphere"`)

An atmosphere runs once per pixel after fog and glow, knowing the ray: pick
one under **Effects › Atmosphere › Custom Atmosphere** (bundled Height Fog and
Depth Tint, your library, or **New Atmosphere…** for Atmosphere Studio).

```metal
// @param 0 "Density" default=0.5 min=0 max=2 step=0.01
float3 Atmosphere_Haze(AtmosphereInput input, FormulaParams fp) {
    float haze = 1.0f - exp(-input.distance * fp.params[0] * 0.2f);
    return mix(input.color, input.fogColor * 4.0f, haze);
}
```

`AtmosphereInput` holds the pixel's `color` (after fog and glow), the ray's
`rayOrigin` and `rayDirection` in model space, `distance` to the hit (or the
miss distance), `hit`, the march's `glow`, `time`, and the scene's
`fogColor` and `fogIntensity`, and `steps`, the march's distance
evaluations over its step budget (0...1, high where rays crept along or
grazed a surface). It compiles into the scene's shader beside the
surface effect (`SurfaceEffectConfig.atmosphere`), with its own sixteen
parameter slots (`Uniforms.atmosphereEffect`); parameter edits need no
recompile. Scene functions drawn by the tiled raymarcher don't run it.
