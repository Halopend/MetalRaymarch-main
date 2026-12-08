# Perf matrix

Repeated-launch benchmark of the Mac/iOS viewport renderer, driven by
`Scripts/perf_matrix.py` over the plans in this folder. `runs/` holds the
report and summary of each recorded run.

## Why launches, not frames

One harness launch gives very repeatable frames, and a different answer from
the next launch: GPU clock scaling, background GPU load and which pipeline
variant landed first all move a whole launch. So a launch is one sample, a run
is several launches per build, and two builds are compared launch against
launch, alternating which goes first.

A row is called FASTER or SLOWER only when every launch of one build beats
every launch of the other on its fastest frame and the medians differ by at
least 1%. With five launches a side that happens by chance 2 times in 252.
Step counts and captures are deterministic, so a difference there is a
behaviour change and is reported as one.

## Running it

    Scripts/build.sh mac
    cp -R .build/DerivedData/Build/Products/Debug/Threshold.app /some/dir/base/   # the build to compare against
    # ...change code, build again...
    Scripts/perf_matrix.py run \
        --app base=/some/dir/base/Threshold.app \
        --app cand=.build/DerivedData/Build/Products/Debug/Threshold.app \
        --plan Baselines/perf-matrix/plan-mac.json --launches 5 --cooldown 60 \
        --env THRESHOLD_BENCHMARK_FORMAT=f16 --out /some/dir/runs/my-change

- `--cooldown 60`: a run started within a minute of a build reads 20 to 40% slow.
- `THRESHOLD_BENCHMARK_FORMAT=f16`: draw into rgba16Float as the shipping view
  does. Without it the harness uses an 8-bit target the app never presents.
- Do not build, or run anything GPU-heavy, while a run is in progress.
- A harness switch can be A/B'd inside one build: give the same app under two
  labels and `--app-env cand:THRESHOLD_BENCHMARK_FC_BAKE=coneCoverageAA`.
- Pixel differences between builds are counted when the Python running the
  script has Pillow and numpy; otherwise the report says the captures differ.

## What the plans cover

`plan-mac.json`

| jobs | what |
|---|---|
| `mac1080/<scene>` | seven scenes at 1920x1080: native, the Mac default (`temporal@0.33`) and `spatial@0.33` |
| `macPanel/<scene>` | the same at 3024x1964, the M1 Pro panel |
| `aa-off/…`, `aa-cone/…` | the pre-upscale antialiasing pass off; cone-coverage antialiasing on |
| `scale/Start` | render scale 0.5 and 0.67, and `resolve@1` (native through the resolve pass) |
| `conv3/…`, `conv15/…` | a 3x3 and a 15x15 output convolution, native and upscaled |
| `iosProxy/…` | a 1320x2868 portrait target with the iOS default (`spatial@0.25`), antialiasing on and off |

`plan-vision-proxy.json` (run with `--env THRESHOLD_BENCHMARK_DEVICE_PARITY=1`):
one eye at 1888x1792 with the visionOS shadow/AO tier and the headset's default
`spatial@0.5`.

Every job orbits the camera 0.1° a frame with the march guide reading, the
shipped behaviour while something moves.

## What a Mac run does not tell you

The iOS and Vision Pro jobs run on this Mac's GPU. They rank a change; they are
not device frame times. Device numbers come from Settings ▸ Run Benchmark Sweep
on the device, which writes `Documents/PerfLog/perf-log.jsonl` (Files app);
append those rows to `PERF_LOG.jsonl`.

## Charts

    Scripts/perf_charts.py <run dir> [--metric min|avg|p95] [--match TEXT]

writes `times.png` (frame time per job and build, whiskers spanning the
launches) and `delta.png` (percent against the first build; hatched bars are
within launch-to-launch noise). Needs matplotlib.

## Recorded results

- `runs/2026-12-07-threadgroup`: the march-guide reduction (the renderer's only
  compute kernel) at its default group, 8x8, 16x16, 32x8 and 64x16
  (`THRESHOLD_BENCHMARK_GUIDE_GROUP=WxH`, `plan-threadgroup.json`). One of 64
  comparisons separated, by 1.5%, which is what chance gives. The default
  group stays.

## Harness pitfalls this run design guards against

- A scene whose formula or surface effect was still compiling used to be timed
  as the scene loaded before it. A job now waits for the load and is skipped
  with a FATAL line if its scene is not the one in effect.
- The parameter-literal pipeline lands after the first frames and roughly
  halves some scenes' frame time. Jobs wait for it (`waitLiterals`), and
  `literalFrames` in the results says how many measured frames used it.
