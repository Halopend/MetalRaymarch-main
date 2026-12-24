# Transform pairs: formula against primitive + transforms

An internal benchmark. It is not part of the app: nothing in this folder
ships. The app code it relies on is inside the benchmark harness
(`MacBenchmarkHarness.swift`), which only runs when the app is started with
`THRESHOLD_BENCHMARK=1`. The picture comparison and the private scene store
are compiled only into Debug builds. The activity assertion (see Known limits)
is compiled into every configuration, and runs only inside a harness run.

## What it is for

Some shapes can be made two ways:

- **A**, one condensed distance-estimator formula (the Menger, Mandelbox and
  Mandelbulb fractal types);
- **B**, a primitive plus a group in the transform stack that repeats the same
  steps (Sphere + Menger Fold / Scale / Translate / Plane Fold, and so on).

B is the form people can open up and learn from. A is faster. This benchmark
measures how much faster, per shape, for two uses:

- a performance target for the transform system: B/A is how far the stack is
  from the formula on the same shape;
- a rule for when a scene can switch to primitives: the ratio says what the
  switch would cost.

For each pair it reports GPU time for A and B, the ratio B/A, march steps for
each, and how far apart the two pictures are.

It does not measure a formula against a stack in isolation. The renderer
treats the two forms differently in several places (march tuning, normals,
shadows), and those differences are inside every ratio. They are listed per
pair under [Renderer differences](#renderer-differences) and printed in every
report.

## Run it

Build the Debug Mac app, then:

    Scripts/perf_pairs.py run --label <name>

That runs every pair in `pairs.json` at 1920x1080, five launches per pair, and
writes `REPORT.md`, `summary.json`, the per-launch results, logs and captures
to `Baselines/perf-matrix/runs/pairs-<name>/` (local, not tracked). It takes
about 14 minutes.

Useful options:

    --launches 3              launches per pair
    --only menger-6,mandelbulb-8
    --set shadows=false       time both sides without shadow marches
    --set frames=60           any harness job field, as KEY=JSON
    --env THRESHOLD_BENCHMARK_MARCH_GUIDE=0   any harness environment switch
    --app /path/Threshold.app another Debug build
    --launch-timeout 300      seconds before a hung launch is stopped (it then counts as failed)
    Scripts/perf_pairs.py report <run directory>     check a run and rebuild its report

It must be a Debug build. The launches read scenes from a private temporary
store, and that override exists only in Debug; a Release app would ignore it.
Do not use the machine while it runs, and do not run it straight after a build
(`--cooldown 60` waits first).

`--set` applies to every job. A pair can also carry its own job settings (the
`job` entry in `pairs.json`); those win, key by key inside `qc`. So
`--set 'qc={"smartAdvanceEnabled":0}'` adds to a pair's bubble pin and does not
replace it.

Exit code 0 means every launch of every pair passed its checks. 2 means a
launch failed a check or timed out, a pair has no figures for any other
reason, the app failed, or an input was wrong; the report then has a Failed
launches section and no figures for the pairs concerned. `report` works out
which launches there should be from the number of launches and the pairs in
`run.json`, so a run directory with anything missing exits 2 as well.

### How a run is laid out

One app launch times one pair and nothing else. Even launches run A then B,
odd launches B then A. A launch is one sample of the pair.

- Each launch starts with a priming job: the scene of the side that runs
  second, drawn briefly (60 warm-up frames, 8 timed) and not measured. Without it the first measured
  job was the first thing the app drew, and its capture was not reproducible:
  it differed from the same scene captured second, and now and then between
  two launches of the same order. With it, every measured job follows its
  partner's scene, and each side's capture has been byte-identical in every
  launch, whichever side ran first (see Known limits for what was tested).
- A job only ever follows its own partner. Scene state survives a scene load,
  so a job that followed another shape was not comparable.
- The safety bubble is pinned per pair to what its scene files author
  (`"qc": {"safetyBubbleEnabled": 0 or 1}` in the pair's `job` entry, written
  by `make_fixtures.py`). Loading a scene applies its bubble only when the
  scene switches it on; a scene that authors it off leaves the app's own
  bubble in place, and the app starts with one enabled. Unpinned, the
  Mandelbox and Mandelbulb fixtures were measured with a bubble they do not
  have, which changed A's picture and both ratios (Mandelbox 1.13 with it,
  1.07 without; Mandelbulb 1.91 and 2.01).
- A launch is short. The app has no window during a benchmark, and without the
  activity assertion the harness now holds (see Known limits) the system
  slowed it down about 30 s in.
- Each job warms up for 800 frames before 240 measured ones. A formula draws
  a frame in about 2 ms; with the earlier 40-frame warmup a job could run its
  whole measurement before the CPU and GPU were back up to speed after the
  scene load's idle wait, and read 40 to 100% slow at random.

Every launch is checked before its numbers count: all three jobs present, the
planned number of frames measured, every measured frame on the
parameter-literal pipeline, a picture comparison on the pair, both captures
written, each side run with the bubble state its scene file authors (read
from the launch log), and no `WARN`, `FATAL` or `FAILED` line in the launch
log. `report` runs the same checks on the files it finds.

## Read the report

There is one table per kind of group: the general group path (the stack
walker that runs any group) and the hand-written fast path (Mandelbox). They
are not averaged together, and there is no overall figure: the pairs measure
different things.

- **A med / B med**: each launch's fastest frame, median over launches.
- **B/A**: `B med` / `A med`, what the transform form costs relative to the
  formula. 1.00 is parity. This is the headline.
- **per launch**: the lowest and highest B/A found inside single launches.
- **A best / B best, B/A best**: the fastest frame of any launch, and the
  ratio on those. It should agree with B/A; when it does not, the launches
  were not steady.
- **spread A / B**: the range of a side's launch figures as a share of their
  median. Under a few percent is a clean run.
- The verdict says "slower" or "faster" only when every launch of one side
  beats every launch of the other.
- **steps A / steps B**: march steps per ray that hit, median over launches.
  They differ within every pair; see Known limits.
- **shape**: A's capture against B's from the same launch, after each is
  averaged over 8x8-pixel blocks. The figure is the blocks whose mean is off
  by more than 16 of 255 in a channel, as a share of the *shape blocks*: the
  blocks that are not background in at least one capture. Background is a block
  within 4 of 255 of one of the four corner blocks of its own capture. The
  empty part of the frame is not in the denominator, so a small shape is
  judged as strictly as a large one; the cell also says how much of the frame
  the shape covers. At most 2% is called the same shape, at most 30% "close
  shape, visible differences", more than that DIFFERENT. The comparisons
  behind those two numbers are under Known limits. The worst launch is shown.
- **Picture detail** has the rest: shape blocks off by more than 8, the share
  of the whole frame off by more than 16, the largest block difference, and
  the raw per-pixel figures. The per-pixel figures mostly count texture
  smaller than a pixel, which two correct renderings of one shape sample
  differently: the Menger pairs match in outline and in every hole and still
  have 4 to 11% of pixels off by more than 16. Do not judge a pair on them.
  The last column says only what the run's own launches show: the comparison
  was the same in all of them, the same inside each order but not between the
  two orders, or different between launches of one order.
- **Renderer differences** lists, per pair, what the renderer does
  differently for the two sides.
- **Checks** states the pass-count check for each pair (A's iteration count
  against the passes of B's main group, read from the scene files) and lists
  what did not hold: a side whose fastest frame moved more than 10% between
  launches, step counts or captures that changed between launches, a job
  whose CPU encode time was above 0.5 ms (the sign of a launch that was not
  quiet; a clean job reads about 0.1), a job whose average frame was more
  than 8% above its fastest (the sign that something else was using the
  machine; 1 to 5% is quiet), and scene fields outside the geometry that
  differ within a pair.
- The header's commit is the repository's when the run started, read by the
  script, with `+dirty` when there were uncommitted changes. It is not proof
  of what the app was built from.

Look at the captures (`png-<launch>/<pair>_A.png`, `_B.png`) before trusting a
row. The block figure says how much differs, not why.

## Renderer differences

`pairs.json` carries these as a `caveats` list per pair (written by
`make_fixtures.py`), and the report prints them. Each was checked against the
code it names. No pair is like for like in the renderer.

All pairs:

- **March tuning** is per fractal type (`FractalModelType.deMarchProfile`). A
  marches with its formula's profile, B with the construction primitive's:

  | | over-relaxation cap | Smart Advance lead, up to | hit threshold scale | start distance |
  |---|---|---|---|---|
  | Menger, Mandelbox (A) | 1.6 | 2.8 | 1.0 | 0.05 |
  | Mandelbulb (A) | 1.1 | 1.3 | 0.25 | 0.005 |
  | construction primitive (B) | 1.2 | 1.6 | 1.0 | 0.05 |

  The Mandelbulb formula has to march four times closer to the surface than
  its stack twin before a hit counts.
- **Hit position.** A hit on a warped primitive is interpolated along the ray
  (`refineHit`); a formula's hit is taken where the march stopped.

Mandelbox and Mandelbulb also:

- **Normals.** A reads its normal from the formula's analytic Jacobian, with
  no extra distance evaluations. `GetNormal` leaves that path wherever a world
  field (safety bubble, scene primitive, hand) reaches the hit. These two
  pairs run with the bubble off, as authored, and have none of the others, so
  the Jacobian path holds for every hit; that is read from the code, not
  measured. B takes three finite-difference probes, each a full walk of the
  stack. (`NormalProbeIterations` would reduce the Mandelbox probes to 4 of 10
  iterations, but it does not apply to these runs: the Jacobian path comes
  first, and on a specialised pipeline the probe count is the baked full
  count anyway.)
- **Shadows.** A's shadow marches evaluate the formula at fewer iterations
  (`ReducedSecondaryIterations`: 4 of 10 for Mandelbox, 3 of 8 for
  Mandelbulb). B's run every pass of the stack. So B does more work per
  shadow sample for a reason that is not the cost of a transform, and the
  shadows fall a little differently. `--set shadows=false` takes shadow
  marches out of both sides; the normals difference stays. That run shows how
  much of a ratio sits in shadow marching (Mandelbox went to parity in the v2
  run), not how much of it is the reduced iteration count as opposed to the
  stack's cost per shadow sample.
- **Shadow tiers.** The renderer has shadow tiers by iteration count
  (`FC_QUALITY_MODE`: no shadow march at 7 iterations or fewer, two short
  steps at 8 or 9, three at 10 or more). They are baked only when a launch
  sets `THRESHOLD_BENCHMARK_DEVICE_PARITY=1`, which this driver does not. Here
  every pair runs the full tier and the reduced shadow iteration count is
  applied at run time. With device parity set, Mandelbulb 8 and Mandelbox 10
  would sit on different tiers, Menger 4 and 6 would march no shadows whatever
  their surface effect, and the harness would force the bubble on after the
  pair's pin (the launch check then fails the Mandelbox and Mandelbulb pairs).

Menger: normals and shadows are the same on both sides (three probes at full
depth; the fixtures' Simple surface effect marches no shadows). Its ratio is
march and normals through the general walker, with only the march-tuning and
hit-position differences above.

Mandelbox takes a hand-written fast path in the stack walker
(`transformBoxSphereScaleGroupFast`). Its ratio says what a specialised group
costs, not what a general group costs.

## Add a pair

1. Add a recipe to `make_fixtures.py`: a base scene in `fixtures/bases/`, the
   formula side (fractal type and formula parameters), the transform side
   (primitive selector and ops), which group path the stack takes (`path`),
   and the renderer differences that apply (`caveats`; read the code, do not
   copy another pair's). Both files are made from the same base, so camera,
   lighting, colour, quality, ray steps and shadows are equal by construction.
   Give the formula N iterations and the group N passes. The pair's bubble
   pin is written from what the base scene authors.
2. Run `python3 Benchmarks/TransformPairs/make_fixtures.py`. It rewrites the
   fixtures and `pairs.json`.
3. Run the benchmark with `--only <pair>` and open both captures. They must
   show the same shape from the same view. If they cannot be made to, keep the
   pair and add `"equivalent": false, "reason": "..."` to its entry in
   `pairs.json` (in the recipe, so regeneration keeps it); the report then
   marks the row.

A pair can also be two hand-made scene files: add `{"name", "a", "b", "note",
"path", "caveats"}` to `pairs.json` with paths relative to this folder, and
`"job": {"qc": {"safetyBubbleEnabled": 0}}` (or 1) to match what the two
files author. Plain JSON and gzip both work. The two files need different `name` and `id`. The
driver lists every field outside the geometry that differs between them under
Checks.

Fixtures must be still: no animation, music mappings, moving lights or colour
cycling. `make_fixtures.py` switches all of those off. Measured frames are not
pinned to a fixed time (only the capture is), so a scene that moves with time
would cost a different amount on each side of a launch.

Things that have to match for the shape to be the same:

- **Menger**: N Scale ops divide the distance by 3^N; the formula divides by
  (3^(N+1) - 1) / 2. The fifth op in the fixture (a one-pass recurrence group
  with one Scale) and the sphere radius correct for that. Without it the stack
  reports distances 1.5 times larger and takes fewer, longer steps.
- **Mandelbox**: the sphere radius is |scale - 1|. The formula's Min Distance
  parameter divides its scale, and its catalog default is 0.8; the fixture
  sets it to 1. The formula also subtracts |scale|^(1 - N) at the end, which
  the stack cannot express: 0.00009 at scale 2.8 and 10 passes, but 0.026 at
  scale -1.5, which is why the pair does not use the scale of the bundled
  Mandelbox scenes.
- **Mandelbulb**: Bulb Seed radius 1, Mandelbulb Step power and bailout equal
  to the formula's.

## Known limits

- **B marches fewer steps than A in every pair, and the cause is A's own
  march profile.** At shipped settings the formula takes more steps per hit
  ray than its stack twin (Menger 6: 11.27 against 9.21). The two distance
  fields are not the reason. With Smart Advance off and over-relaxation pinned
  to 1.2 on both sides
  (`--set 'qc={"smartAdvanceEnabled":0,"overRelaxationMax":1.2}'`), the step
  counts are equal:

  | pair | steps A / B, shipped | steps A / B, pinned | B/A shipped | B/A pinned |
  |---|---|---|---|---|
  | menger-4 | 12.39 / 10.51 | 9.75 / 9.76 | 6.86 | 7.80 |
  | menger-6 | 11.27 / 9.21 | 8.93 / 8.93 | 7.90 | 9.23 |
  | menger-8 | 11.13 / 9.11 | 8.84 / 8.84 | 9.05 | 10.73 |
  | mandelbox-10 | 7.68 / 6.11 | 5.81 / 5.81 | 1.07 | 1.17 |
  | mandelbulb-8 | 4.41 / 4.30 | 4.35 / 4.12 | 2.01 | 2.03 |

  (Runs `pairs-2026-12-23-baseline-v3`, 5 launches, and
  `pairs-2026-12-23-baseline-v3-equalmarch`, 3 launches.)

  With the march guide off as well, plain sphere tracing gives the same count
  on both sides of every pair to within 0.01 (measured in the v2 runs). So in
  these views the Menger and Mandelbox profile (cap 1.6, Smart Advance lead up
  to 2.8) costs the formula steps, compared with the construction primitive's
  (1.2, 1.6): its longer leads are rejected and retraced more often than they
  pay off. Two consequences. The shipped B/A is flattered by a tuning
  difference: at equal march settings the general walker costs more against
  the Menger formula than the shipped ratio says. And the pinned ratio is the
  cleaner target for the transform system, because it compares cost per step.
  The Mandelbulb's remaining difference is its finer hit threshold and nearer
  start. Nothing here changes shipped tuning; there is no override for the
  profile itself, only the two quality settings above.
- **Average frames ran high in the v3 runs, cause not established.**
  In a quiet launch a job's average frame is 1 to 5% above its fastest (the
  v2 runs). In the v3 runs it was 3 to 37% above, in every pair. A side with
  frames of about 2 ms still finds undisturbed frames, so its fastest frame
  holds: A of every pair, and both sides of Mandelbox and Mandelbulb, repeat
  to about 0.02 ms. A Menger B frame is 15 to 22 ms, longer than one display
  refresh, and has few or no undisturbed frames. The v3 baseline was run
  twice on the same scenes with byte-identical captures. The first attempt
  (kept as `pairs-2026-12-23-baseline-v3-noisy`) read Menger B at 16.48,
  20.05 and 24.54 ms, 8 to 12% above v2. The second, the baseline, reads
  15.30, 17.85 and 22.35 ms, 0.4 to 2.0% above v2 (15.19, 17.78, 21.92). So
  the Menger ratios may read about 2% high, and the report flags the
  launches under Checks. The excess starts with the build made at 17:34 that
  day. Whether that build or the machine (a screen capture and other builds
  were running) causes it was not told apart.
- **Step counts are per ray that hit.** Rays that miss also march and are in
  the frame time, not in the step figure. `THRESHOLD_BENCHMARK_ALL_STEPS=1`
  counts them, at a cost that makes its frame times unusable.
- **The activity assertion.** A benchmark launch has no window. Without help,
  the system slows such a process down about 30 s after launch: CPU encode
  time goes from 0.1 to about 0.8 ms and a formula's median frame doubles, for
  the rest of the launch. The harness holds a
  `ProcessInfo.beginActivity(.userInitiated, .latencyCritical)` assertion for
  the whole run, and 100 s launches stay clean with it.
  `THRESHOLD_BENCHMARK_ACTIVITY=0` leaves it out. It is in every build
  configuration, and only inside a harness run. This driver does not depend
  on it (its launches are short), but other harness plans are long.
- **Captures: what was tested.** Before the priming job, a scene captured
  first in a launch was not byte-identical to the same scene captured after
  its partner, and three first captures differed between two runs of the same
  order. The cause was not found. With the priming job, each side's capture
  was byte-identical in every launch of three runs (6, 5 and 5 launches per
  pair, 16 in all, both orders, spread over two hours and two builds of the
  app), and so was the picture comparison. One launch pair without the
  priming job, run between them, again gave a different first capture
  (Menger 4 A) and the same second one. That is the evidence; another
  machine has not been tried. The report says "same in all N launches" only when its own launches
  show it, and lists any side whose capture changed under Checks.
- **Colour.** Orbit-based colour mappings read data the two forms produce
  differently, and Normal mapping uses the surface normal for a primitive and
  for Menger but the orbit trap direction for other formulas. The Mandelbox
  and Mandelbulb fixtures use Z-Depth mapping, which is one flat colour on
  both sides, so their pictures compare geometry, lighting and shadow only.
  The Menger fixtures keep Normal mapping. The cost of orbit colouring is
  therefore not in these numbers.
- **The shape figure is a threshold on block means**, in sRGB steps, not a
  geometric comparison. Its denominator is the shape blocks: blocks that are
  not background in at least one capture, where background means within 4 of 255 of
  one of the capture's own four corner blocks. A scene whose corners do not
  show the background, or whose background is not flat, gets a denominator
  that is too large or too small; the report prints the coverage so that this
  can be seen. The two cut-offs, 2% and 30%, were set from these comparisons
  (blocks off by more than 16, as a share of shape blocks; captures of the
  1920x1080 runs of 2026-12-23):

  | comparison | off by >16 |
  |---|---|
  | one scene, two launches (Menger 6 A, Mandelbulb B, Mandelbox A) | 0.00% |
  | Menger 4, 6, 8: A against B | 0.01%, 1.00%, 0.00% |
  | Menger 6 A against Menger 8 A | 0.90% |
  | Mandelbox A or B: bubble on against off | 1.20%, 0.51% |
  | Mandelbulb A: bubble on against off (B: 0.00%) | 10.98% |
  | Mandelbox 10: A against B | 12.28% |
  | Mandelbulb 8: A against B | 16.59% |
  | Menger 4 against Menger 6 (A, B, and A against B) | 54.60%, 55.77%, 55.84% |
  | Mandelbulb against Mandelbox (A, B) | 74.34%, 76.22% |

  "Same shape" (at most 2%) is twice the largest figure among the pairs that
  match in outline and in every hole when looked at. "DIFFERENT" (more than
  30%) sits in the gap between the largest pair that shows the same object
  with visible differences in lighting and fine structure (16.59%) and the
  smallest comparison of two different objects (54.60%). Three things the
  figure cannot do. It does not see a difference finer than a block: Menger 6
  against Menger 8 scores lower than Menger 6 against its own stack twin, and
  only the pass-count check under Checks catches a pair with unequal passes.
  It cannot tell a shape difference from a lighting difference; the captures
  can. And the cut-offs come from five pairs at one resolution.
- **One view per shape**, 1920x1080, native resolution, no upscaling or
  antialiasing pass. The Mandelbox and Mandelbulb are whole in the frame; the
  Menger cube's lowest corner is cut off by the bottom edge. Close-up views
  march differently.
- **Debug build.** GPU time is the shader's and should not depend on the Swift
  optimisation level, but that has not been measured here.
- The picture comparison needs the `compareTo` job field in
  `MacBenchmarkHarness.swift`, which is Debug-only.
