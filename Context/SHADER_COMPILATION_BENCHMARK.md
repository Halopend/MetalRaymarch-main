# Shader compilation benchmark — 2026-10-17

Measured on **Apple M1 Pro**, macOS 27.0.1 (26A434), using production-generated
source from the current working tree and the default Metal compile options.

| Compilation path | Median library compilation | Metal entry points |
|---|---:|---:|
| Full renderer, implicit legacy dependencies | 28.59 s | 17 |
| Full renderer, explicit dependencies | 19.46 s | 17 |
| Fragment renderer, explicit dependencies | 8.78 s | 5 |

Explicit dependencies reduced median library compilation by
**32.0%**. Combining explicit dependencies
with the fragment profile reduced it by **69.3%**
(**3.26× faster**) versus the full legacy path.
Warm library recompilation medians were 0.23–0.32 ms.

## Method and limits

Three samples per variant in one standalone process, with rotating order. Each
round used a new numerical salt in a sphere equation; all variants within that
round used the identical equation. Sources came directly from
`CustomShaderCompiler.synthesizeSource`, exported by
`ShaderCompilationBenchmarkTests`. Driver caches were not purged. The salt
avoids identical source/IR across rounds, but this is not a disk-cold benchmark.

This isolates renderer/dependency compilation overhead using one representative
small equation. It does not establish the same percentage for every formula,
pipeline creation, total scene activation, or frame rate. Function-specialization
timings are included separately in the raw data; cross-variant driver reuse can
affect those measurements. Raw source strings still contain preprocessor-excluded
modules, so their byte counts do not measure effective compilation-unit size.

[Raw samples and source hashes](benchmarks/shader-compilation-2026-10-17.json).
Reproduce using the commands in `CUSTOM_SCENES.md` and
`Scripts/benchmark_formula_compilation.swift` after the test host exits.

## Complex-formula follow-up

The speedup holds across all three complex equations tested on the same M1 Pro.
These are **medians of three samples per variant**, 36 samples total including
a fresh sphere baseline. No builds or test hosts ran concurrently with timing.

| Formula | Full, legacy dependencies | Full, explicit dependencies | Fragment, explicit dependencies | Reduction vs legacy |
|---|---:|---:|---:|---:|
| Box Fold Mandelbulb | 27.15 s | 20.22 s | 9.20 s | 66.1% |
| Quaternion Julia | 29.93 s | 19.62 s | 9.42 s | 68.5% |
| Sphere (baseline rerun) | 29.74 s | 20.36 s | 9.36 s | 68.5% |
| Theli Pseudo Kleinian | 31.09 s | 21.69 s | 9.35 s | 69.9% |

The complex equations show **66.1–69.9% lower library compilation time**.
Explicit dependencies alone account for roughly 25.5–34.5%; the smaller fragment
unit provides a further reduction. Full libraries expose 17 Metal entry points;
fragment libraries expose 5.

The complex fixture bodies are the production Studio exports, with a small
numerical offset inserted into the input of both distance/orbit entry points.
Each fixture is namespaced with identical inline entry-point forwarding in all
three variants: the legacy module set already contains built-ins with the same
names. This fixture isolation does not alter the production compiler or equation
body. The sphere uses the original distance-offset fixture. Formula order is
fixed; variant order rotates by round. Every variant in a round uses the same
salt, and each round receives a fresh salt. Source hashes and salts are saved in
the raw samples. Metal's default math mode was checked on this host and is
`fast`, matching the production compiler's explicit setting (default language
version raw value 262144).

Function-specialization medians were approximately 2.49–3.01 s for full variants
and 2.0–2.5 ms for fragment variants. These are recorded separately and are **not
an independent cold-cache comparison**: driver reuse across variants can affect
them. Warm library compilations are sub-millisecond. Driver caches were not
purged, so neither the salts nor these results establish disk-cold compilation.

This supports the reduction for the tested equations and device, not a universal
percentage. It still excludes render-pipeline creation, whole scene activation,
and frame rate. The few samples do not establish statistical confidence bounds.

[Complex-formula raw samples, options, salts and source hashes](benchmarks/shader-compilation-complex-2026-10-17.json).
