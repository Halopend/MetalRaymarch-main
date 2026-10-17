# Scene activation and pipeline benchmark — 2026-10-17

Measured on an Apple M1 Pro, macOS 27.0.1 (26A434), with Metal's default
compile options and production-synthesized fragment-profile sources. Each row
is the median of three source salts per formula.

| Formula | Cold library | Generic fallback PSO | Scene-specialized PSO | Cold through specialized PSO | Repeated warm path |
|---|---:|---:|---:|---:|---:|
| Box Fold Mandelbulb | 11.17 s | 4.37 s | 0.32 s | 17.35 s | 7.5 ms |
| Quaternion Julia | 10.87 s | 3.95 s | 0.29 s | 16.72 s | 7.3 ms |
| Theli Pseudo Kleinian | 11.52 s | 4.36 s | 0.33 s | 17.91 s | 7.4 ms |
| Sphere | 10.78 s | 4.20 s | 0.24 s | 16.54 s | 7.5 ms |

The cold path shows two dominant costs: Metal library compilation and creation
of the generic fallback render pipeline. The browse prewarm previously compiled
the library but deferred that fallback pipeline until scene activation. It now
warms both under the exact combined formula and warp-stack hash used by
activation. This keeps prewarm from publishing scene state while moving the
measured library and generic-PSO work out of selection. The scene-specific
pipeline still depends on active scene constants and is requested after scene
activation; pipeline-cache/archive reuse handles later revisits.

## Method and limits

Each fixture is exported by `CustomShaderCompiler.synthesizeSource` with the
fragment profile. The timing separates source synthesis, library compilation,
generic fallback function and PSO creation, and specialized function and PSO
creation. The generic path matches the production viewport builder's disabled
environment/hand-field constants. The specialized path uses production
function constants and render formats. The benchmark creates real render PSOs
but does not present a drawable or measure GPU execution. No binary archive is
attached, so cold timings isolate a pipeline-cache miss. Warm samples compile
the same source immediately again and still construct both PSOs; they measure
Metal driver reuse rather than a separate process-cold install. Results apply
to this host and these fixtures, not every device or first-run disk state.

[Raw stage timings and source hashes](benchmarks/scene-activation-2026-10-17.json).
Reproduce after the test exporter exits:

```sh
TEST_RUNNER_THRESHOLD_SHADER_BENCHMARK_SOURCE_DIR=/tmp/threshold-activation-sources Scripts/build.sh test
swift Scripts/benchmark_scene_activation.swift /tmp/threshold-activation-sources box-fold-mandelbulb 3
swift Scripts/benchmark_scene_activation.swift /tmp/threshold-activation-sources quaternion-julia 3
swift Scripts/benchmark_scene_activation.swift /tmp/threshold-activation-sources theli-pseudo-kleinian 3
swift Scripts/benchmark_scene_activation.swift /tmp/threshold-activation-sources sphere 3
```
