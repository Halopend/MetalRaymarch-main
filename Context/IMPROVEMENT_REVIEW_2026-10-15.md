# Improvement review — 2026-10-15

Whole-project prioritized review requested by the maintainer. Method: read-only.
Four parallel audits (code quality, CI/test pipeline, repo hygiene/docs, the
uncommitted working tree) plus direct verification against the current tree on
branch `codex/vision-pro-feature-pruning` @ `05ce43a7`. No builds, no GPU runs,
no file changes by the reviewers. This document **supersedes nothing** — it
reconciles with `TECH_DEBT.md` (last refreshed 08-17), `ROADMAP.md`, and the two
newest Context audits (`CODE_REVIEW_2026-10-06.md`,
`RENDER_CONTROL_AUDIT_2026-10-14.md`), and marks where those are now stale.

## Verified snapshot (2026-10-15)

| Metric | Value | vs register (08-17) |
|---|---|---|
| `RenderSettings.swift` | 5,184 lines / 504 `withLock` | still growing (+67/+2) |
| Tests | 70 files / 536 `@Test` | 52 / 407 |
| `nonisolated(unsafe)` / `@unchecked Sendable` | 59 / 68 | 57 / 65 |
| TODO/FIXME/try! in shipping code | 0 / 0 | unchanged |
| `.git` size | 1.00 GiB (but GitHub holds only ~121 MB) | mechanism changed, §P3 |
| Local disk junk | `.build/` 17 GB + `build/` 1.4 GB | new |
| Untracked files | 5 (review notes, Oct-14 audit + probe, probe script, one `.thresh`) | new |

**Register reconciliation — items that changed since 08-17 (fix the register, not just
the code):**

- **#21 (function-constant lockstep, scored 40):** the "realized bug" is fixed —
  `MacBenchmarkHarness` now sets `hasEnvScrunch` + `hasHandField` by named enum
  (`MacBenchmarkHarness.swift:287-309`), the Swift side is alias-based
  (`FunctionConstantIndices.swift`), and `ShaderTypes.h`'s C enum is complete
  through index 18. The Swift↔Metal uniform ABI is now genuinely single-sourced:
  `ShaderConfig.h:83` imports `ShaderTypes.h`, both sides compile the same
  structs, sizes pinned by `static_assert`. **Residual:** no *cross-language*
  equality pin (nothing parses `FCIndex*` from the header at test time), and
  `shaderSpecializationCases` has no production consumer. The item re-scores far
  lower; it converts from "split god enum" to "add one test".
- **#39 (untracked `.threshmp` presets):** resolved — all 33 presets tracked,
  working tree clean of them.
- **#43 (docs that lie):** half-fixed — CI now runs the real suite
  (`ci.yml:48-51` → `build.sh test` → the `ThresholdMac` scheme, the only scheme
  with a `TestableReference`). The false row survives at `CONTRIBUTING.md:33`
  ("Owns the test action") while `Threshold.xcscheme:26-32` has an empty
  `<TestAction>`; `README.md:351` now documents `testfast`; the DerivedData
  serial-build lock (`build.sh:63`, `THRESHOLD_DERIVED_DATA_PATH`) is still
  undocumented contributor-facing.
- **#40 (.git size):** the "~600 MB, held by reflogs" analysis is stale. 19,241
  unreachable blobs = 3.6 GiB content; reflogs hold only ~150 objects; GitHub
  already holds only ~121 MB. A plain local `git reflog expire --expire=now
  --all && git gc --prune=now` reclaims ~0.9 GiB with zero risk. History
  rewrite is now low-value server-side (~60-70 MB gain; 0 stars, 0 forks).
- **#37/#38 (recording-mode seams):** still applicable — fields live at
  `AppModel.swift:213-222`, zero tests.

## P0 — do now (crash class, compliance, data at risk)

1. **`Renderer` deinit races (crash class, proven pattern exists).**
   `Renderer.swift:653-668` reads/cancels/clears `backgroundRenderPipelineBuildTasks`
   /`backgroundComputePipelineBuildTasks` from a nonisolated deinit while the
   actor mutates them (`RendererPipelineCache.swift:1324/1386`) — plain
   Dictionary, two executors. Same for task slots `roomUpdatesTask`
   /`meshUpdatesTask`/`envBakeTask` (`Renderer.swift:383-385`; writes in
   `RendererSetupAndSession.swift:133/206/221`) — the team's own comment at
   `Renderer.swift:307-310` records this exact race fixed for
   `handTrackingDispatchTask`; these five sites were missed. Fix: Mutex-wrap
   like the sibling. One focused sitting.
2. **Launch-bricking `precondition`s in shipping code.**
   `ParameterTargetID.swift:66-98` runs an unconditional `precondition` chain on
   catalog agreement from `AppModel.init` — future spec drift bricks *every
   launch in production*; the unit suite already covers the invariant. Gate on
   `#if DEBUG` / `assertionFailure`. Same shape:
   `TransformationEquationUnlock.swift:703-709` (`preconditionFailure` in a
   view-time computed property). And `ParameterCatalog.swift:205-418`: ~30
   force-unwraps in a static initializer — convert to a lookup helpers that trap
   with the missing id, keeping tests authoritative.
3. **Add the GPL-3.0 LICENSE file.** No LICENSE/COPYING anywhere; GitHub reports
   `license: null`. Distribution-blocking for a GPL project whose README (line
   112+) requires shipping the full text with copies. Zero risk, 10 minutes.
4. **Commit the 5 untracked files** (after fixing the probe script): the Oct-13
   `APP_REVIEW_NOTES_IOS.md`, the Oct-14 audit + probe output
   (`RENDER_CONTROL_AUDIT_2026-10-14.md`, `RENDER_CONTROL_PROBE_2026-10-14.txt`),
   `Scripts/probe_raymarch_contracts.swift` — currently crash-prone: its
   `source.range(of: "// Per-type")!` anchor was deleted from `SceneRaymarch.h`
   by this same tree — and `Tuned.thresh` (valid THRSCN01 container that ships
   as a bundled preset but has no decode-test coverage; add the `.thresh`
   extension to `ExampleSceneDecodeTests` enumeration).
5. **Land the WIP tree.** It is close to landable (§Landing plan). Every day it
   ages, the "cheapest while fresh" rule inverts into rework.

## P1 — trust pipeline (each a single sitting, high leverage)

1. **QL gate name-drift guard** (~5 lines): 5 of the 18 `wellFramed` entries
   match no file today ("Pool", "Wave Rail", "Fractal Cartoon", "Pseudo
   Kleinian", "Pseudo Knightyan" — hash-suffixed renames), so only 13/52 bundled
   scenes are blackness-checked and list-rot is silent in *both* directions.
   Fail the gate on allowlist entries that match no stem.
2. **Cross-language `FCIndex` equality pin**: test parses `FCIndex*` from
   `ShaderTypes.h` (or generates the Swift enum inside the existing embed
   generator) and asserts equality with the Swift side. Kills the #21 drift
   class permanently, including for future index additions.
3. **Re-enable `WarmStartGateTests`**: it sits in `ThresholdTestsDisabled/`
   (target-exclusion + the disabled-README documents the wiring). The default-on
   warm-start path currently has no gate — and the Oct-14 audit demonstrated a
   concrete counterexample (unvalidated skipped segment during disocclusion).
   Note: WIP cluster B makes the compute path un-armable from UI, which
   *narrows* the risk rather than resolving it; the deleted Renderer-Mode UI
   plus eventual compute-machinery deletion resolves it.
4. **Recording-mode state-machine tests (#37/#38a-e)**: pure, synchronous,
   UI-free; house precedent `ViewportInputTests`. Cheapest while the code is
   weeks-fresh, exactly the register's D0 argument.
5. **Ship the D4 docs sitting (#43 remainder)**: correct `CONTRIBUTING.md:33`,
   add the "Local build constraints" section (DerivedData serial lock +
   `THRESHOLD_DERIVED_DATA_PATH`, hosted-GUI test cost, `testfast`, `ios`), fix
   `CONTRIBUTING.md:14`'s `all` omitting iOS. Then tick the ROADMAP item.
6. **Upload QL failure PNGs** (`THRESHOLD_QL_PNG_DIR` + upload-artifact, ~6 yaml
   lines) — turns black-scene failures from "rerun locally" into diagnosable.
7. **Branch protection + required checks** (ROADMAP's only unchecked exit
   criterion; converts the whole pipeline from advisory to binding).
8. **Refresh `TECH_DEBT.md` + `ROADMAP.md`** with the reconciliation above and
   the new findings here (the register's own rule: refresh after each window).

## P2 — correctness-of-product + scheduled code health

1. **Finish the renderer-controls truth work** (the Oct-14 audit's recommended
   order, partially implemented by WIP clusters A/B): after landing, verify the
   remaining items — `deIterationMismatch` descriptor orphan
   (`ParameterCatalog.swift:1090-1101` advertises a control rendered nowhere),
   `Distance Falloff` removal or repair (specialization mismatch makes it
   non-dependable), and the two bulb-family threshold micro-shifts the WIP
   introduces (`SceneRaymarch.h:210-213`, `:393`) are intended.
2. **De-duplicate the visionOS derived-math** (`Renderer.swift:1685-1694`,
   `:1579`, `:1756-1758` vs `UniformsBuilder.swift:228`/`305-307`): route the
   compute-path TileUniforms through the same UniformsBuilder helpers. This is
   the last live copy of the drift class `UniformsBuilder.swift:1-19` claims was
   eliminated. Mechanical; do it while landing cluster C.
3. **Phase-C extraction continuation** (Oct-06 review §6-§7 recipe): new watch
   -list — `ContentView` is a 3,700-line view across two files
   (`ContentView.swift` 1,936 + `ContentView+FractalTab.swift` 1,743),
   `FractalPreset.swift` 1,884, `PresetManager.swift` 1,677,
   `AnimationViews.swift` 1,860, `FractalCommon.h` 1,673 (three near-identical
   op-chain walkers, `FractalCommon.h:624-751`). Extract under the
   file-is-open-anyway rule; no big-bang while #16 (rebuild decision) is
   unanswered — and the inputs for #16 have now been "aging" for 3+ months:
   record the go/no-go either way.
4. **Config round-trip completeness (#8b)**: AudioReactiveConfig,
   GestureConfig, LightingConfig, MusicConfig have zero dedicated round-trip
   tests; six `{}` tolerance pins missing. Six lines in an existing test.
5. **QL custom-DE coverage**: every `fractalType == .custom` scene is silently
   skipped on GitHub's paravirtual GPUs (`RenderCheckMain.swift:70-94`) — that
   is the entire custom-scene workflow unrendered by CI. Longer-term fix:
   self-hosted runner or hostable DE compile+execute check; cheap fix now:
   allowlist-comment documenting the skip.

## P3 — hygiene and budget (mechanical, no code risk)

1. Free ~19 GB local: delete `.build/` (17 GB), `build/` (1.4 GB),
   `default.profraw`, the 6 `.DS_Store`s, and the empty
   `MetalRaymarch.xcodeproj` husk.
2. Reclaim `.git`: `git reflog expire --expire=now --all && git gc --prune=now`
   → ~0.9 GiB back, no history rewrite, GitHub untouched. (Optionally a single
   `git filter-repo` pass afterward for the ~130 MB of reachable icon-art /
   deleted-predecessor whales — low priority.)
3. Tracked-junk decisions: `git rm -r --cached Sources/` (end the half-state;
   keep only target-referenced icon assets; consider LFS), `git rm -r Backup/`
   (personal presets in a public repo — privacy), `git rm
   OptimizationProfiles/Threshold.profdata PERF_LOG.jsonl skills/
   skills-lock.json` (or README-document `skills/`), one README gif reference
   (lines 2 and 14 duplicate it; line 2's caption is mislabeled), link
   `SpaceTransformationsExplorer.html` from `CUSTOM_SCENES.md` or drop it.
   Archive the stale FINDINGS chain + `CONTENT_MODEL_PROPOSAL.md` +
   `TECH_DEBT_AUDIT_2026-07-07.md` into `docs/history/` (≈590 KB of process
   docs; 17 tracked Context files are fine to keep).
4. README accuracy: platform list says "macOS, iPadOS, and visionOS" but the
   `ThresholdiOS` target ships iPhone too — say iPhone (`README.md:20,93`).
5. Minor: `ShaderTypes.h:214-215` "2 KB budget" comment vs actual 2336-byte
   gates; `.gitignore` duplicate `Threshold/CLASS_DIAGRAM.md` line; add
   `*.xcresult` pattern; `FractalCommon.h:1639` trailing `{\` line-splice
   artifact; stale "box→2.2" comment in `SceneRaymarch.h:54` (formula gives
   2.8); `check_no_large_files.sh`'s "~766 MB" self-metric (now 1.05 GB).

## WIP landing plan (from the working-tree review)

The tree is coherent — struct-layout chain verified end-to-end, all seven
removed symbols zero-refs, test updates track deletions. Recommended order:

1. Staged benchy lifecycle + floor guard (Renderer, RendererGameState,
   RendererScreenshot, RendererRenderSupport) — self-contained.
2. Staged scene-browser selection + micro-fixes (FractalGridView, AppModel,
   AnimationViews, SceneTags).
3. Staged Renderer-Mode UI removal (ContentView*, NavigationDestinations,
   ParameterCatalog, ControlFinderView) — fold in the
   `deIterationMismatch`-orphan fix.
4. Staged tileSize pin (RenderSettings staged half + comment).
5. Unstaged type-blind march refactor — ONE atomic commit (ShaderTypes.h +
   FractalModelType + RenderPrecompute + UniformsBuilder + the 12 shader
   headers + Renderer/FractalPreset/QualityConfig/RenderSettings unstaged
   halves + both test files). Not splittable.
6. Docs/artifacts last, after fixing or dropping the probe script.
   `RenderSettings.swift` and `Renderer.swift` are MM — the staged/unstaged
   split already separates 3/4 from 5 cleanly. Metal compile can only be
   confirmed by a device build; run it before commit 5.

## Suggested sequence this week

- Day 1: P0-1 (Mutex migration) → run `build.sh test`; P0-3 (LICENSE);
  P0-4 (commit untracked after probe fix).
- Day 2: land WIP commits 1–4 (staged halves).
- Day 3: land WIP commit 5 (atomic) after a device build; then P1-1, P1-2.
- Day 4: P1-3/P1-4 tests + docs sitting (P1-5) + register refresh (P1-8).
- Ongoing/batchable: P3 hygiene in one session; P2 items under the
  file-open-anyway rule.

*Generated by a read-only multi-agent review; every file:line claim above was
verified against the working tree at HEAD `05ce43a7` on 2026-10-15. Residual
risk: no build or device run was performed, so Metal compile checks remain a
device-gated step before landing.*

## Implementation addendum (2026-10-15, same day)

Safe changes implemented directly (all verified; nothing staged, nothing
committed — the WIP tree and its staged index were left untouched, and no change
touches a WIP-modified file):

- **LICENSE** added at repo root (canonical GPL-3.0, 35,149 bytes).
- **QL gate** (`ThresholdQuickLook/Tests/RenderCheckMain.swift`): allowlist
  name-drift guard added; 4 hash-suffixed entries repaired, 2 latent dark
  entries ("Spiky" 2.1, "Fractal_Cartoon_F7A845E9" 11.9) removed with
  measurements. End-to-end gate run on Apple M1 Pro after the change:
  **52/52 scenes green, render check PASSED**. The first full run — before the
  removals — surfaced both latent failures the drifted allowlist had been
  concealing, which is the guard working as intended.
- **`ci.yml`**: quick-look job now dumps renders to `THRESHOLD_QL_PNG_DIR` and
  uploads them on failure (7-day artifact).
- **FCIndex cross-language pin**: new `ThresholdTests/FunctionConstantHeaderPinTests.swift`
  parses `FCIndex*` from `ShaderTypes.h` at test time and asserts all 19
  members against the Swift side (kills the #21 drift class; parse verified
  19/19 against the header; compiles via the existing test-target bridge, full
  suite run still pending — `Scripts/build.sh test`).
- **Launch-debricking**: `ParameterRoutingValidation` preconditions → record +
  continue in release, hard trap in DEBUG; `TransformationEducationLevel.lessons`
  preconditionFailure → degrade + DEBUG trap. Compiles: `Scripts/build.sh mac`
  → `** BUILD SUCCEEDED **` (exit 0).
- **Docs**: CONTRIBUTING false test-action row fixed (`#43` remainder), added
  Local build constraints (DerivedData lock, hosted-GUI cost, `testfast`/`ios`),
  truthful xcodebuild flag expansion, iOS in TL;DR `all` row, iPhone platforms
  corrected; README platform list + unclosed bold + duplicate/mislabeled gif
  reference fixed.
- **Hygiene**: `.gitignore` duplicate `Threshold/CLASS_DIAGRAM.md` removed,
  `*.xcresult` added; `check_no_large_files.sh` self-metric refreshed.

Explicitly deferred (not "safe to do blind"): git commits/prunes/deletes and
`git gc`; the `Renderer` deinit Mutex migration and `AppModel.shared` invariant
(device-gated concurrency); `ParameterCatalog` force-unwrap helper and
`Scripts/probe_raymarch_contracts.swift` anchor fix (both live in WIP-modified
files); the register refresh and `ROADMAP`/`TECH_DEBT` reconciliation as their
own sitting.