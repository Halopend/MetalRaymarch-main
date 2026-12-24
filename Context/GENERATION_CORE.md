# Threshold generation core: audit verdict and recommendation

> Status: recommendation, 2026-12-24. Produced by a read-only multi-agent audit (9 subsystem audits, 3 independent designs, 3 adversarial reviews, 1 synthesis). Nothing was built or run to produce it. Line numbers refer to commit `1e4a9fa0`. The reviewers' numeric checks are CPU re-implementations, not runs of the app. The evidence behind each statement is in [GENERATION_CORE_AUDIT.md](GENERATION_CORE_AUDIT.md).
>
> Owner's direction this answers: primitives, repetitions within a polytope (in any dimension, including above 3-D), levels that can be skipped, coloured and combined, then transformations, with music driving any parameter and distance estimates in closed form. Generation comes first, transformations after.

Read-only: nothing was built, run or edited. Paths are relative to `/Users/jeanfradet/Documents/Threshold-DEV/MetalRaymarch-main`. I re-read every line cited in section 1 and hand-computed the pyramid value. The critics' numeric checks (fold pass counts, the exactness threshold) are CPU re-implementations that I did not rerun.

The three critics each ranked a different design first. I take the renderer-first Level Program as the base, because its GPU architecture is the one the repo's measurements support. Chamber Calculus supplies the mathematics and the migration-first design supplies the file-format rules.

## 1. Audit verdict

1. **The repeat already is the owner's model in miniature.** Each level is one fold, one similarity, one primitive and a running min (`Threshold/Rendering/Shaders/Common/FractalCommon.h:1935-1978`). Its scale is a plain product (`:1945-1953`), with no running derivative and no bailout.
2. **It is hard-wired to one record, rank 3, 3-D and union.** `kMaxPrimitiveRepeats` is 1 with three mirrors and a 3x3 step (`Threshold/Rendering/ShaderTypes.h:387-397`); the shader reads index 0 (`FractalCommon.h:2388`).
3. **It draws chamber-clipped, mirrored copies, not rigid copies.** Tests assert equality only for one level of spheres; deeper levels are one-sided (`ThresholdTests/PrimitiveRepeatTests.swift:167-209`).
4. **It sits outside the transform stack.** The stack wraps the whole repeat (`FractalCommon.h:2385-2392`), stack-pass colouring is switched off (`Threshold/Rendering/Shaders/Common/Color.h:608`), and the hit evaluates the field twice (`Color.h:570-582`). The reported repeat-with-transforms fault is undiagnosed, because the scene file is unreadable from the tooling.
5. **There are three primitive models, and one seed is unsafe.** The pyramid flips sign at its base without passing through zero (`Threshold/Formulas/FractalFormulas.h:70-71`). By hand, it returns +0.4517 at a true distance of 0.01 below the base, so it is not a lower bound even for union.
6. **Most content is not a level tree.** 58 of 68 bundled scenes use Kleinian, Theli, Mandelbox or Mandelbulb (65 with custom formulas), and none uses a repeat. The knowledge base rejects "stack group = formula" (`Context/SIMPLIFICATION_KNOWLEDGE_BASE.md:286`).
7. **Music cannot reach the repeat, and the saved enums are strict.** Driving a primitive dimension un-bakes the whole record (`Threshold/Rendering/Core/ShaderParameterBakeTracker.swift:283`). `MusicReactiveMapping.target` decodes without a fallback (`Threshold/Audio/MusicReactiveTypes.swift:606`), so a new raw value makes a scene unopenable in older builds.
8. **The performance evidence is stale.** The 7-10x Menger table (`Benchmarks/TransformPairs/README.md:288-292`) comes from runs made before commit `046a8517`, whose message records 1.22x. No later run is saved and no repeat scene is gated. A walk the compiler cannot unroll measured 9x slower (`FractalCommon.h:1352-1360`), and a non-inlined call cost 0.6 ms on a 1.77 ms frame (`:1378-1382`).
9. **The format can still be frozen.** The repeat commit is only on `claude/zoom-scaled-lighting`, and the one uncommitted change bumps the build from 59 to 60.

## 2. Is the premise right?

It is right as a generation core and wrong as "an abstraction over everything". It subsumes primitives, scene objects, polytope repeats and kaleidoscopic IFS shapes (Menger, Sierpinski). Escape-time formulas, the Jacobian paths and the stack walkers stay outside it permanently, so this is an additive engine.

| Concept | Verdict |
|---|---|
| Primitive | Holds as one contract with traits, not one formula. Gyroid, Schwarz P and the seed kinds stay legacy. |
| Polytope repeat in N-D | Holds. The fold lemma is dimension-free; above 4-D only simplex, cube and cross-polytope exist, and all three fold by sorting. |
| Levels | Holds, but depth is a sequential loop. Only the copy count within a level is free. |
| Skipping | Holds in two forms: hidden (folded, not drawn; no new proof) and bypass (removed; a different picture). |
| Colouring | Holds. The winning level is already known at the hit. |
| Combining | Holds as a safe bound, never as an exact distance. |
| Transformations | Similarities keep exactness; folds and conformal maps keep only a bound; sawtooth and escape-time steps fall outside. |
| Music | Every continuous value, yes. Structure (group, dimension, operator, seed kind) selects compiled code, so no. |

## 3. The proposed core model

```swift
struct LevelProgram {              // grows PrimitiveRepeat in place; new fields optional
  var minReader: Int               // an older build draws the plain primitive and says so
  var dimension = 3; var slice: SliceFrame?
  var depth: Float                 // fractional, as today's `levels`
  var levels: [Level]              // level 0 is the root
}
struct Level: Identifiable {       // nil = inherit from the level above
  var id: UUID                     // music and keyframe address
  var mode: Mode                   // .draw | .hidden | .bypass  (structure)
  var amount: Float?               // 0...1, the live form of skip and grow
  var group: CoxeterGroup?         // family, rank, mirror order -> fold program
  var site: WythoffSite?           // corners/edges/faces are unit weights
  var wall: AffineWall?            // a second site, only as a bisector reflection
  var size, gap: Float?; var orientation: Rotor?   // default: align to site
  var seed: SeedSpec?; var op: CombineOp?; var blend: Float?
  var colour: LevelColour?
  var between: [SpaceWarpOpValue]? // phase 6
}
struct SeedTraits { lipschitzBothSides, signCorrect, exactOutside, bounded,
                    boundingRadius, farField, support(u), contact(u) }
enum Exactness { case exact, bound(reason), estimate }   // three classes, shown per program
```

```metal
// Structure words are function constants 26+ (the last used is 25), archived like the warp mask.
float       levelDistance(float3 p, constant LevelProgramGPU* g);  // march, shadows, normals
LevelSample levelSample  (float3 p, constant LevelProgramGPU* g);  // hit: winner, weight, point
// per literal level k:
if (tailMayBreak_k && farField * sigma * (length(q) - reach_k) >= abs(acc) + band) break;
q = rot_k * (fold_k(q) - centre_k) * invSize_k;   // abs+sort, sort, or mirror passes
if (drawn_k && amount > 1e-3) acc = combine_k(acc, sigma_k * amount * seed_k(q / amount));
```

The critics' findings are fixed as follows:

- **Two evaluators.** One non-inlined walker would return hit data on every march step.
- **Program by constant pointer.** Passing it by value breaks the 160-byte `FractalParams` gate.
- **Rotation and 1/size packed separately,** so a driven ratio does not make every level's matrix live.
- **Colour in an always-live shading block,** with no new `ColorMappingMode` value.
- **A ring step in the seed,** so the torus and chain link are representable.
- **The rotor sized for 4-D now.** One quaternion cannot hold a 4-D rotation.
- **`showFrom` becomes amount 0,** so the slider never recompiles.

## 4. The closed-form DE

| Case | Result |
|---|---|
| Fold + similarity + hard union, with an exact seed, a cluster symmetric under its site's mirrors, and clear of every other wall | **Exact** |
| Any subset of levels hidden | Same class |
| A copy crosses a mirror it is not symmetric in (Turn, Tilt, large Size) | Bound for the clipped picture; it overestimates rigid copies (critic: up to 0.31 at size 0.7) |
| p-norm, plane and Wythoff seeds, ellipsoid | Bound with a known constant (down to 0.577 of the distance in 3-D, 0.5 in 4-D) |
| Smooth union | Bound, low by at most width/4 per join |
| Subtract, intersect | Bound with the exact zero set; the carver must be 1-Lipschitz on both sides and sign-correct |
| Flat slice from N-D | Bound with divisor 1; step count grows as 1/eps where the slice grazes a copy |
| Similarity between levels | Keeps its class |
| Fold between levels, or partial strength | Bound |
| Sphere Inversion, Möbius, 4D Rotate, stereographic view | Bound through `deScale` + `curve`; carving first needs a signed form, because `warpedDistance` drops the curve term for d < 0 (`FractalCommon.h:1278-1280`) |
| Sawtooth repeats, Ring Wrap, Twist, escape-time feedback, the current pyramid, Bulb Seed, nearest-centre site selection | **Fails** or unproven |

- **The owner's wording needs two corrections.** The fold is a 1-Lipschitz piecewise isometry, not an isometry. No corner, edge or face site lies inside the chamber, so the real condition is symmetry plus clearance.
- **Level selection is closed form only in special cases:** cubic lattices with an integer ratio (direct digit read), a single fixed point (a log, today's Scale Repeat) and corner-site cube groups (per-axis tent maps). Otherwise the cost is drawn levels x (fold + affine + seed). The stopping depth is a log.
- **Nothing escape-time gets deleted.** The repeat path never had that machinery and the formulas stay. The gain for a Menger twin is step length: `dr = dr*s + 1` wastes a factor of s/(s-1).

Math that must be written down before code relies on it:

- **Fold lemma** for finite and affine groups.
- **Clearance by support function,** not bounding ball. The ball test mislabels the default preset (cube faces, size 0.45; critic: exact up to about 0.6).
- **Reach recurrence** for unequal levels, replacing `distance / (1 - size)`.
- **Fold programs.** A program is complete if it folds one point of the opposite chamber, and the mirror order is recorded. Critic counts: A3 3, B3 3, H3 5, A4 3, B4 4, D4 3, F4 6, H4 15.
- **Per-operator early-out,** with no break across an intersect.
- **A float32 depth cap** (about 9-10 levels at ratio 1/3).

## 5. Music controls everything

- **Registry:** one descriptor per field (address, range, localized name, bake policy). Addresses use ids: `gen.<program>.level.<level>.<field>`.
- **Storage:** a new optional `modulations` array. No raw value is ever added to a persisted enum.
- **Application:** offsets fold into a copy of the scene at snapshot time, as transform fields do today, so saving needs no un-mixing.
- **Bake policy:** structure is compiled and archived; values never select code. The depth cap comes from the authored value plus the mapping range, never the live value.
- **Operands:** they stay out of literal baking until a judged trial shows a win. Driven words come from a pack-and-diff footprint, with the per-draw byte check as the net.
- **Visibility:** a binding says how many values it keeps live, and the exactness class is decided over the whole mapping range.
- **Limits:** deltas cap at 0.15 x range, and there is no tempo or beat phase.

## 6. Phased plan

| Phase | Delivers | Done when | Deleted |
|---|---|---|---|
| 0. Baselines and proofs | Rerun `Scripts/perf_pairs.py` at HEAD; add cube and icosahedron repeat scenes plus a live-operand arm to `Scripts/perf-gate.sh`; reproduce the reported scene from a copy in the repo; `Context/GENERATION_CORE.md`; a CPU oracle and fold-program tests; reclassify the pyramid | Numbers are saved, the fault is written up, derivations are reviewed | Nothing |
| 1. Level type (3-D, union) | `PrimitiveRepeat.swift`, `ShaderTypes.h`, `FractalCommon.h`, both pipeline-key builders, `PrimitiveRepeatPanel.swift`, `Localizable.xcstrings`; per-level size, site, amount and mode; exactness badge | The six presets match stored images; generic and specialised walkers agree in safe math; a slider drag builds no pipeline | `Primitive3DRepeatGPU`, the second hit evaluation, the constant-ratio reach |
| 2. Colour and combine | Per-level colour table; union, subtract, intersect with the carver gate | Each operator is derived and stays under the oracle's distance; Orbit Trap colours of existing scenes are unchanged | The `showFrom` Sierpinski trick |
| 3. Music | Registry, `modulations`, overlay, footprint | A bound scene plays with no pipeline build; saves are unmodulated | The whole-record rule at `ShaderParameterBakeTracker.swift:283` |
| 4. Seed contract and fold kernels | `SeedSpec`, Wythoff plane seeds, abs+sort kernels, the wall; Menger and Sierpinski as new scenes with a benchmark arm | Copy centres match for every legacy kind; the Menger ratio is recorded | `foldPasses`, the `PolytopeFrame` literals, the old pyramid formula |
| 5. Four dimensions by slice | A float4 path chosen structurally; A4, B4, D4 first; F4 and H4 after proof and budget | A sliced level tree, not one tesseract, renders within a stated step cap | Nothing |
| 6. Transformations | Classify all 31 kinds with derivations; similarities between levels; signed curve term; fix the stack fault | Every kind has a class or an "unproven" mark | Duplicate Coxeter pass tables |

- Every phase that adds text lists the panel and the catalog and runs `python3 Scripts/collect_display_keys.py --check`.
- The Coxeter warp fold and the bubble and hand blends stay untouched until phase 6.
- Formulas are never auto-converted. "Open as Levels" is a user action that states the picture and cost change.

## 7. Risks and owner decisions

Risks:

- Parity with formulas is a prediction until phase 0 measures it.
- H4 costs about 30 reflections per level.
- Grazing 4-D slices will show halos without a visible treatment.
- Many recipes with Turn, Tilt or negative Gap will read "Safe bound".
- The proof and fr-CA workload is large.

Decisions:

1. Has any build with the repeat shipped? If not, do we freeze the Level format before build 60 and skip dual-writing?
2. When a copy crosses a mirror, do you accept the clipped, mirrored picture with a visible label, or pay several evaluations per level for rigid copies?
3. Do you accept this as an additive engine beside the formulas, and lift the parking rule at `Context/CONSOLIDATION_REVIEW_2026-07-11.md:23-24` for it?
4. What B/A ratio against the Menger formula, and what reflections-per-sample budget per device, decide whether deep H3 and H4 programs ship?
5. Is a flat slice the first meaning of "higher dimensions", with stereographic views deferred to phase 6, and is music limited to continuous values?

