# Proofs

Lean 4 proofs of the laws the verified engine relies on. The laws, and what each is for, are listed in [the specification](../Context/VERIFIED_ENGINE_SPEC.md). Nothing here ships in the app, and app builds do not need Lean.

## Set up

1. Install [elan](https://github.com/leanprover/elan), Lean's toolchain manager. The version is pinned in `lean-toolchain`.
2. In this folder, run `lake exe cache get $(grep -h '^import Mathlib' ThresholdProofs/*.lean | cut -d' ' -f2 | sort -u)` to download only the prebuilt mathlib files the proofs use.
3. Run `Scripts/check_proofs.sh` from the repository root.

## Files

| File | Proves |
|---|---|
| `Clear.lean` | The foundation: which stretches of a ray are known to be empty |
| `Speed.lean` | Sharing work between rays, and using fewer levels |
| `Iterated.lean` | A true distance bound for any formula with growth rules; the Mandelbox |
| `Power.lean` | Growth of powers: Mandelbrot, quaternions and the Mandelbulb |
| `Transforms.lean` | Growth rules for the transform families: turns, waves, bends, inversions, tears |
| `StepForm.lean` | The two numbers a shader carries to take a safe step through folds |
| `Tears.lean` | Where repeats jump from copy to copy, and how to step past |
| `Groups.lean` | Mirror folds always finish, and how often they cut a ray |
| `Engine.lean` | One law for each step `Engine/` takes, and for its next features |
| `Loop.lean` | The engine's loop: it misses nothing, finds the first hit, and ends |
| `Cut.lean` | Copies too large to fit are cut without a seam, and the walk is right for them |
| `Turn.lean` | Turned levels: free turns, turns that respect the site, and any turn of any child |
| `Folded.lean` | Solving through folds, and how far folds spread a shape |
| `Routes.lean` | Any route into a chamber gives the same distance |
| `Curved.lean` | One step through a curved honeycomb, however many mirrors |
| `Views.lean` | Two eyes, and blocks of uneven pixels |
| `FoldLists.lean` | How many folds a polytope needs, and the mirror lists of nine groups, checked exactly |
| `Iterations.lean` | When a Mandelbox-style loop can stop early, near the shape and far from it |
| `Quotient.lean` | When a fold gives the exact distance, and when only a safe one |
| `Mirror.lean` | Mirror folds, in any dimension |
| `Chain.lean` | Any chain is folds on the original point, then one similarity |
| `Reduction.lean` | Extrusion and revolution lower the dimension exactly |
| `Ray.lean` | Rays through affine maps and mirrors |
| `Tensor.lean` | Shapes as tensors, and closed-form hits |
| `Safe.lean` | Fields that are safe to march, and safe ways to combine them |

`Experiments/` holds small programs that test whether a proven law is also useful. They prove nothing.

## Adding a law

1. State it for any dimension if it is true in any dimension.
2. Prove it without `sorry` or new axioms.
3. Add it to the table in section 7 of the specification.
4. Run `Scripts/check_proofs.sh`.

A proof covers the ideal math. It does not cover the Metal code or `Float` rounding, which need their own tests.
