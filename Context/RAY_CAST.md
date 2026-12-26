# Ray cast mode

A second way to find where a ray meets the scene, next to sphere tracing. Sphere tracing asks the distance field how far it is safe to step. Ray casting carries the ray itself through the transforms and solves for the surface in closed form.

Code: `Threshold/Rendering/Shaders/Rendering/RayCast.h`. Check: `python3 Scripts/check_ray_cast.py`.

**Status (2026-12-25).** The shader code is written and checked in float32 on a CPU against the engine's own transform and shape functions. It is not yet included by any shader, has not been compiled by Metal, and has no setting or UI. Section 6 lists what is measured and what is not.

## 1. Ray-cast equivalents of transforms

A transform has a ray-cast equivalent when it is **affine on each of its cells**: space divides into cells, and on each cell the transform is `p ↦ M p + b`. Then for a ray `p(t) = o + t d`:

```
M (o + t d) + b = (M o + b) + t (M d)
```

The image is again a line, **with the same parameter `t`**. So the first `t` at which the image line enters the primitive is the first `t` at which the original ray enters the drawn solid. Nothing has to be a unit vector and `M` does not have to preserve lengths, so a fold at partial strength qualifies too.

| Step | Ray form | Cells end at |
|---|---|---|
| Mirror Fold (2) | yes | the three coordinate planes |
| Box Fold (3), single and Hall of Mirrors | yes | planes at ±L, or every 2L |
| Kaleidoscope (6) | mirror form only (no spin, at most 9 segments) | the wedge edges |
| Coxeter (11, 18), spherical and Euclidean | yes | the mirrors |
| Coxeter, hyperbolic | no: it inverts in a sphere | |
| Plane Fold (12) | yes | its plane |
| Menger Fold (13) | yes | coordinate planes and the three diagonal planes |
| Tiling (14), plain and Mirror Cells | yes | the cell walls |
| Scale (15), Rotate (20), Move (21) | yes, one cell | never |
| Offset Fold (16) | yes | the shifted coordinate planes |
| Repeat groups, with or without `+ original point` | yes | |
| Twist, Bend, Ripple, Shells, Vortex, Spiral, Pinch, Helical, Ring Wrap, 4D Rotate, Julia and Mandelbulb Steps | no: a ray becomes a curve with no closed form | |
| Sphere Fold, Sphere Inversion, Circle, Möbius, Mandelbox Step | not yet: a ray becomes a circle (section 7) | |

A scene whose stack holds any step marked "no" or "not yet" is drawn by sphere tracing, as now.

## 2. The walk

**Elementary step.** A conditional reflection "where `⟨p, n⟩ < h`, reflect in that plane". Carrying the ray `(o, d)` through it:

```
s = ⟨o, n⟩ − h + t·⟨d, n⟩          the side, taken at the walk's parameter t
if s < 0:  o ← o − 2(⟨o, n⟩ − h) n,   d ← d − 2⟨d, n⟩ n
crease:    the root of s in t, if it lies ahead
```

Mirror, Plane, Menger, Kaleidoscope and Coxeter folds are sequences of exactly this step, so their ray forms are the shader's point code with `p` replaced by `(o, d)`. Box Fold, Tiling and Offset Fold are per-axis versions.

**Theorem 1 (no decision changes before the nearest crease).** Let a walk take every decision at parameter `t₀` and let `e` be the smallest crease root past `t₀` over all decisions. Then for every `t` in `[t₀, e)` the stack applied to `p(t)` equals the walk's affine image `o' + t d'`.

*Proof.* By induction over the decisions in the order the stack takes them. Suppose the first `k` decisions come out the same at `t` as at `t₀`. Then the input to decision `k+1` is the same affine function of the parameter at both, and the decision is the sign of an affine function `s(t)` of it. `s` has at most one root, and by the choice of `e` that root is not in `(t₀, e)`. An affine function with no root in an interval keeps its sign there, so decision `k+1` agrees too. Loops with an early exit (the Euclidean Coxeter folds) are covered: the exit is itself a function of the decisions. ∎

The walk: start at `t₀`, carry the ray through the stack, intersect the image line with the primitive, accept a hit before `e`, otherwise restart just past `e`. Each walk re-centres the ray on `p(t₀)`, so a decision is the sign of a number computed without cancellation.

**Corollary 2 (what is drawn).** The hit is the first point of the ray in `{ p : shape(stack(p)) ≤ 0 }`, the same solid whose boundary sphere tracing approaches, up to the restart step: `1.5·10⁻⁵ · max(1, t)` along the ray. Solid thinner than that along the ray, lying exactly at a crease, can be skipped.

## 3. Bounding balls

A deep repeat group has cells far smaller than the gaps between its pieces, and walking every cell would cost more than sphere tracing does. Before each stack position the walk holds a ball that contains every solid point in that position's space. If the image ray misses the ball before the nearest crease found so far, nothing further down can be hit and the walk stops there. If it enters the ball later, the walk jumps to the entry.

**Lemma 3 (the ball before a step).** If everything solid after a step lies in `B(c, R)`, everything solid before it lies in:

| Step | Ball before |
|---|---|
| Scale by `s` | `B(c/s, R/|s|)` |
| Rotate | `B(rot⁻¹ c, R)` |
| Move by `v` | `B(c − v, R)` |
| A whole-strength fold whose mirrors all pass through the origin (Mirror, Menger, Kaleidoscope, spherical Coxeter) | `B(0, |c| + R)`: each piece is an isometry fixing the origin, so `|p| = |fold(p)| ≤ |c| + R` |
| Offset Fold `|p + v|` | `B(−v, |c| + R)` |
| Plane Fold | `B(c, R + 2·dist(c, plane))`: the ball and its mirror image |
| Box Fold, single | `B(0, |c| + R + 2|L|)`: each coordinate obeys `|p_i| ≤ |fold(p)_i| + 2L_i` |
| Tiling, Hall of Mirrors, Euclidean Coxeter, partial strength, `+ original point` | unbounded: the walk does not stop early here |

A repeat group's slot gets one ball holding its ball at every pass.

## 4. Primitives

Each closed form returns the stretch of the line inside the solid, for any direction vector.

- **Convex polyhedra** (box, octahedron, tetrahedron, icosahedron, dodecahedron, pyramid, hexagonal prism, cuboctahedron, rhombic dodecahedron): an intersection of half-spaces, so the stretch is the intersection of one interval per face.
- **Sphere, cylinder, capsule**: one quadratic, or a union of overlapping convex pieces.
- Not yet: rounded box, torus (a quartic), cone, the hollow option, and the non-convex seeds.

## 5. What Mathlib already proves, and what it does not

Treated as verified, not re-derived: reflections are isometries; affine maps send lines to lines and keep the parameter; compositions, `min` and `max` of Lipschitz maps; the roots of a quadratic; half-spaces and intersections of convex sets are convex and a line meets a convex set in an interval.

Ours to prove: Theorem 1, Lemma 3, and the chamber facts about Coxeter folds that `GENERATION_CORE_DERIVATIONS.md` already derives. None has been machine-checked yet. No Lean toolchain was reachable where this was written.

Outside any Lean proof: float32 and the Metal compiler. That gap is what `Scripts/check_ray_cast.py` covers.

## 6. What has been measured

`Scripts/check_ray_cast.py` compiles `RayCast.h` as C++ beside the transforms and shapes cut from `FractalCommon.h` and `FractalFormulas.h` when it runs. Run of 2026-12-25, `--scenes 2500`:

| Check | Size | Failures |
|---|---|---|
| Each shape's stretch against its own field, and its bounding radius | 48,000 lines, 9.6 million samples | 0 |
| Random stacks (0 to 6 steps, repeat groups, partial strengths, every supported step and shape): the hit is on the solid | 150,000 rays, 66,341 hits | 0 |
| Nothing solid before the hit | 180 million samples | 0 |
| With and without bounding balls, same answer | 150,000 rays | 0 |

Removing one mirror of the Menger sort, the Box Fold term of Lemma 3, the Hall of Mirrors flip, or shrinking a bounding radius each made the check fail thousands of times, so the check does detect those errors.

**Cost, honestly.** A Menger sponge built as a repeat group (Menger Fold, Scale 3, Move, Plane Fold) on a box, 720 × 720, one CPU core:

| Passes | Ray cast: walks per pixel | Sphere trace: distance samples per pixel |
|---|---|---|
| 3 | 14.9 | 10.9 |
| 5 | 20.2 | 10.9 |
| 7 | 24.7 | 10.9 |

A walk is also heavier than a distance sample: it carries two vectors and solves a crease per decision. So as it stands ray casting is **exact but not faster**. The sphere trace count stays flat because its hit threshold grows with distance and stops resolving the deeper passes; the ray cast resolves all of them, which at 7 passes is detail smaller than a pixel and shows as noise at one sample per pixel. No GPU timing exists.

## 7. Next

1. **Stop at the pixel.** End a walk when the bounding ball at the current stack position is smaller than the pixel's footprint, and report the ball as the hit. This is the level-of-detail rule sphere tracing gets from its threshold, with a known bound in place of a tuned constant, and it should cut both the walk count and the sub-pixel noise.
2. **Wire it in**: a render setting, the fragment path calling `rayCast` when `rayCastSupported`, the bounds computed once on the CPU instead of per pixel, fr-CA text.
3. **Circles.** Sphere Inversion and Sphere Fold send a ray to a circle, and circles to circles. Carrying a circle through the stack and intersecting it with spheres and planes brings the Mandelbox family and the hyperbolic Coxeter folds in.
4. **Primitive Repeat**: one intersection per level, with the level walk's folds as creases.
5. **Lean**: Theorem 1 and Lemma 3 on top of Mathlib.
