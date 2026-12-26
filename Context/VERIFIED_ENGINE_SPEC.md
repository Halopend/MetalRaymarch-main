# Verified engine: specification

> Status: draft, 2026-12-25, branch `lean-verified-refactor`. Written from first principles. It takes nothing from the existing engine or its notes, and how old scenes open is decided later.
>
> **Every law in section 7 is checked by Lean** (`Scripts/check_proofs.sh`). The items under "To prove next" are not. A first engine exists in `Engine/`; section 8 holds what has been measured.

## 0. Goals

1. **Speed.** Render fractals with the least work possible.
2. **Generality.** One small engine for any shape, any map and any dimension.

Correctness is a condition, not a third goal: a fast wrong picture does not count. **Proofs serve speed.** A proven law lets the engine skip work it would otherwise do to be careful.

**Keep it small.** A law, block or number stays only if it removes work or widens what the engine can draw.

### Where the time goes

`cost = rays × steps per ray × levels per step × work per level`

| Factor | How theory lowers it | Law | Works for iterated fractals? |
|---|---|---|---|
| **Rays** | One measurement clears a whole group of nearby rays, the other eye, or the next frame | `Clear.of_neighbour` | Yes, with a distance bound |
| **Steps** | Solve instead of march | `quadric_hit` | No |
| | Skip everything inside a missed container | `Clear.mono` | Yes, where a container is known |
| | Take long steps while the end balls overlap | `Clear.of_overlap` | Yes, with a distance bound |
| **Levels** | Far away, a few levels already prove the ray is clear | `Clear.of_shallower`, `staysIn_antitone` | Yes, with a distance bound |
| | Stop when a copy is smaller than a pixel | `infDist_le_of_container` | Self-similar shapes; iterated ones to be proven |
| **Work per level** | Mirrors on the original point, one matrix at the end | `normal_form` | The parts between iterations |
| | Drop folds the shape already has | `drop_fold` | Where symmetry is known |

The factors multiply, so modest gains in several of them add up to more than a large gain in one.

**The most valuable missing proof is a distance bound for iterated fractals that is also fast.** The rows marked "with a distance bound" depend on it. A true bound is now proven, and needs about 1.1 to 2.7 times the steps of the usual estimate (section 8).

## 1. The question

A pixel asks one thing:

> Along the ray `r(t) = o + t·d`, what is the first `t` where `r(t)` is in the shape `S`?

A method may be fast or slow, but it must never pass over the shape. So the basic object is a **clear stretch**: a piece of the ray known to be empty.

`Clear S r a b` means `r(t) ∉ S` for `a ≤ t < b`.

Distance is not part of the question. It is one way to find a clear stretch.

## 2. What follows

Each line is a law in section 7.

- **Clear stretches join.** Any mix of methods is sound if each step is.
- **Clear up to a point of the shape means that point is the answer.**
- **Moving the shape is moving the ray.** This holds for *any* map, with no condition on scale, metric or dimension.
- **Union** advances by the smaller answer, **intersection** by the larger.
- **A container that is clear clears its contents.**
- **Repetition is symmetry.** A repeated shape is unchanged by a group. Fold the ray by the group, and the copies are never listed.

## 3. Ways to find a clear stretch

| Source | Clears | Needs |
|---|---|---|
| **Equation** | Everything up to the hit, at once | The shape is polynomial along the ray |
| **Container** | Everything up to the container | A simple shape around a complicated one |
| **Distance** | A ball around one point | A proven lower bound on distance |
| **Estimate** | Nothing, provably | Nothing; labelled as an estimate |

Marching is the third row repeated. It is needed only when no equation exists.

## 4. Dimension disappears along a ray

A ray is two vectors, in any number of dimensions. What it can learn of a shape is small:

| Shape | As a tensor | What a ray sees |
|---|---|---|
| Flat face | Covector | 2 numbers |
| Ball, ellipsoid, cylinder, cone | Symmetric matrix | 3 numbers |
| Degree `r` surface | Symmetric `r`-tensor | `r + 1` numbers |

The counts do not contain `n`. Placing, turning, scaling and slicing from `n` dimensions to 3 are all one matrix, absorbed into the tensor beforehand. A 5D ellipsoid then costs the GPU the same as a 3D one.

Convex solids give one interval of `t`, so solids combine as intervals.

## 5. Where a number lives

**Each number lives at the slowest rate at which it changes.**

| Changes per | Examples | Lives in |
|---|---|---|
| **Structure** | Which shapes, which group, how many levels | Compiled code |
| **Frame** | Matrices, mirrors, tensors, bounds | CPU writes; shared `constant` memory |
| **Ray** | Polynomial coefficients, folded ray pieces | GPU registers |
| **Step** | `t`, and a stretch only for curved maps | GPU registers |

- A number that is the same for every pixel is never computed on the GPU.
- Locking a scene moves its fixed numbers from Frame to Structure. Nothing else changes.
- A solved shape has no Step row at all: it carries no running point.
- A chain of moves, turns, uniform scales and mirrors reduces to mirrors on the original point, then one matrix (`normal_form`). The matrix goes into the tensor. A marched point then carries only its position.
- Shape numbers and appearance numbers are separate blocks, because appearance is not part of the question.

## 6. What a scene is

```
Scene  =  Shape
        | Map(Scene)                 // seen through a map
        | Union, Intersect, Subtract (Scene, Scene)
        | Symmetric(Group, Scene)    // repetition
        | Similar(Maps, Scene)       // smaller versions of itself, to a depth
        | Formula(file)              // a custom distance estimate, from a .threshfx file
```

- Every node states its dimension and has a permanent identity. Nothing has a slot number.
- Every map states its law: affine, mirror, dimension-reducing, conformal, or curved.
- Every node ends with a label: **exact**, **safe** or **estimated**. A scene takes the weakest of its parts.
- A simplification must name its law. The user sees it. Anything that changes the picture is opt-in.

**Self-similar shapes** are a union of smaller copies of themselves. Each copy sits in a container, so a ray that clears the container skips everything inside it, at every depth.

**Shapes defined by iteration** (does an orbit escape?) are different. Each iteration raises the polynomial degree or adds a branch, so they have no practical equation. They need a distance bound, and without a proven one they are estimates. The equation method does not speed them up. Sharing rays, using fewer levels and longer steps can (section 0).

### Two homes: the engine and formula files

**The engine holds only what is both proven and fast.** Anything that must give up one for the other moves out, into a custom distance formula in a `.threshfx` file.

| | Engine | `.threshfx` formula |
|---|---|---|
| Holds | Shapes, maps, mirrors, repeats, combinations | Iterated fractals, curved and torn maps, shortcuts tuned for one look |
| Step | Exact or proven safe, always | The author's choice: fast, or accurate |
| Label | Exact or safe | Estimated, unless it names a proof |
| Dimension | Any | Whatever its author wrote |
| Speed comes from | Solving, containers, sharing rays | Its own shortcuts, and sharing rays where its distance allows |

- **The test for a feature:** if its proven rule costs little, it belongs in the engine. If the rule makes scenes slower with nothing to show for it, it belongs in a formula file.
- The engine never needs a switch between fast and exact, and never carries a check for a formula's sake.
- A formula states its label and its step limit. It may use the proven rules (`formula_step` and the growth laws) as a library, so an accurate version is easy to write.
- **What a scene gives up:** a formula is compiled when it loads, and folds inside it are parameters of the formula, not transforms that can be reordered.
- In a plain union, a formula's wrong estimate can only leave holes in its own shape, because each part is stepped by its own rule (`Clear.union`). Intersecting, subtracting or blending with a formula spreads its label to the result.

First candidates to move: Mandelbox, Mandelbulb and Kleinian; the Mandelbox, Mandelbulb and Julia Steps; Vortex, Bend and Ring Wrap if their rules prove slow. The *Noise Series* idea in section 8 is the same rule applied to one scene.

## 7. Laws

`Scripts/check_proofs.sh` fails if a name below does not exist or its proof is unfinished.

### The question

| Law | Statement | Lean |
|---|---|---|
| Join | Clear stretches join | `Clear.trans` |
| Walk | Any number of clear steps misses nothing | `Clear.walk` |
| First hit | Clear up to a point of the shape: that is the answer | `Clear.isLeast` |
| Pullback | Moving the shape is moving the ray, for any map | `clear_pullback` |
| Container | What clears a container clears its contents | `Clear.mono` |
| Union | The smaller answer | `Clear.union` |
| Intersect | The larger answer | `Clear.inter` |
| Subtract | Inside the removed shape is also clear | `Clear.diff_of_inside` |
| Symmetry | A symmetric shape is its own pullback through the fold | `preimage_eq_of_symmetric` |

### Speed

| Law | Statement | Lean |
|---|---|---|
| Share between rays | One measurement clears every nearby ray, less the gap | `Clear.of_neighbour` |
| Shallow clears deep | Clear at few levels means clear at more | `Clear.of_shallower` |
| Iteration nests | Every shape defined by iteration only loses material with depth | `staysIn_antitone` |
| Pixel stop | A container narrower than a pixel needs no more levels | `infDist_le_of_container` |

### Iterated fractals

An operation states one thing: how much it grows a ball. The rest follows.

| Law | Statement | Lean |
|---|---|---|
| Any formula | If the ball around the orbit escapes, the proposed step is a true bound, at this depth and deeper | `formula_step` |
| Step certificate | The same for any family of orbits, however they use the point | `step_certificate` |
| In a row | Growth rules compose | `Grows.comp` |
| Rigid or folding | Mirrors, turns and moves do not grow the ball | `grows_of_dist_le` |
| Box fold | Does not grow the ball | `growth_box` |
| Scale | Grows it by the scale | `grows_scale` |
| Radial fold, two points | Stretches by at most `√(c(x)·c(y))`, the geometric mean of its factors | `radial_pair` |
| Radial fold, a ball | Use the factors at the centre and at the ball's innermost point | `grows_radial` |
| Sphere fold | Is a radial fold | `sphereFold_isRadial` |
| Power | In complex numbers, quaternions or any normed algebra, `ρ` becomes `(r + ρ)ⁿ − rⁿ` | `grows_pow` |
| Around an axis | Any map of the half-plane part and of the direction; climbs one dimension at a time | `dist_polar_le` |
| Mandelbox | Three rules in a row, in any dimension | `mandelbox_grows` |
| Mandelbulb, angle from the axis | Its growth rule, any whole power | `bulbPower_grows` |
| Mandelbulb, angle from the flat plane | Its growth rule, for a ball that does not reach the axis | `bulbPowerFlat_grows` |

### Transform families

| Law | Statement | Lean |
|---|---|---|
| Partial strength | An Amount slider mixes the growth the same way it mixes the point | `Grows.blend` |
| Mirror anywhere | An offset mirror never increases distance | `planeFold_dist_le` |
| Per axis | Separate maps per axis are safe together if each is safe | `axes_dist_le` |
| Mirror wave | Endless parallel mirrors: hall of mirrors, mirrored tiles, shells | `wave_le` |
| Across an axis | A map of some coordinates stretches by its own stretch, at least 1 | `across_dist_le` |
| Radial profile | Any map that only changes distance from the centre | `radial_core` |
| Twist | `(X + √(X² + 4)) / 2`, true for steps of any length | `twist_dist_le` |
| Any turn | `1 + a ·` distance from the axis, for an angle that varies by `a` per unit | `turn_dist_le` |
| Smooth falloff | Smoothstep changes at most 1.5 per unit | `smoothstep_le` |
| Ripple | `1 + abs(height · frequency)` | `ripple_dist_le` |
| Bend | `√(1 + (1 + k·abs(a))²)` | `bend_dist_le` |
| Inversion | `R² / (r·(r − ρ))`, for a ball that does not reach the centre | `inversion_dist_le` |
| Vortex | `1 + 1.5·abs(turn)/R ·` the smaller of the distance from the axis and `R` | `vortex_dist_le` |

### Tears

A tear is where a repeat jumps to its next copy, or an iteration stops.

| Law | Statement | Lean |
|---|---|---|
| Tear | Trust a torn map only up to its nearest tear | `step_to_cut` |
| Same side | A tear is the zero of some safe field `g`; closer than `abs(g)`, nothing has crossed it. Covers walls, rings, layers, escape radii and axes | `IsSafe.same_side` |
| Same cell | A wall is half a cell, less the distance to the cell's centre, away | `same_cell` |
| Same ring | A ring edge is the nearer of `r − inner` and `outer − r` away | `same_ring` |
| Look across | One look at the next piece lets a ray cross an empty tear in one step | `look_across` |

### Carrying the step in a shader

| Law | Statement | Lean |
|---|---|---|
| Step form | A stretch `S` and a bend `C` give the step `d / (S + C·d)`, which grows to exactly `d` | `carried_step` |
| Bend of a radial fold | `S' = S·factor`, `C' = C + S / r` | `radial_growth_le`, `carried_radial` |
| Partial strength | A radial fold mixed with leaving space alone is a radial fold, so it needs no rule of its own | `IsRadialFold.partial` |
| The shader's inversion | With its factor held between two limits, at any strength, is a radial fold. It is defined at the centre too | `limitedInversion_isRadial` |
| Tear after a chain | A step of `g / (S + C·g)` does not reach a tear at distance `g` | `carried_to_cut` |
| Bend and feedback | Adding the starting point adds the starting `S` and keeps `C` | `carried_feedback` |
| Free reach | Outside a fold, a step that does not reach it needs no bend | `radial_free` |

### How many iterations a step needs

For a formula that expands: at `x` it multiplies sizes by at most `a(x)`, never less than some `A > 1`. With `w` the usual derivative and `K = abs(p) / (A − 1)`, the **ceiling** after `k` iterations is `(size + K) / w`.

| Law | Statement | Lean |
|---|---|---|
| The ceiling only falls | More iterations never raise it | `ceiling_antitone` |
| It bounds the estimate | The usual estimate at any later iteration is below the ceiling now | `estimate_le_ceiling` |
| **Near stop** | Once the ceiling is below the size of a hit, no later iteration can undo the hit | `near_stop` |
| **Far stop** | Once the orbit is past `R + (R + K) / η`, later iterations add at most the share `η` | `far_stop` |
| The proven step obeys it too | A step above the ceiling will never be proven, however many iterations | `step_hopeless` |
| Iterations for a step | After `k` with `(M + K) / Aᵏ ≤ δ`, an orbit still within `M` cannot prove the step `δ` | `iterations_needed` |
| Detail per iteration | The derivative is at least `Aᵏ` | `pow_le_orbitSlope` |
| Mandelbox | Expands for any scale beyond ±1, in any dimension | `mandelbox_expands` |
| Its proven growth fits | It is at least the slope at the point | `mandelbox_growth_ge` |

### Equations

| Law | Statement | Lean |
|---|---|---|
| Ray through affine | Still a ray, same `t` | `ray_affine` |
| Hits pull back | Same hits at the same `t` | `ray_hits_pullback` |
| Convex | One interval of `t` | `ray_convex_interval` |
| Plane pullback | `l·A` | `plane_pullback` |
| Quadric pullback | `Aᵀ·Q·A` | `quadric_pullback` |
| Degree `r` pullback | One `A` per slot | `tensor_pullback` |
| Quadric on a ray | A quadratic in `t` | `quadric_on_ray` |
| Quadric hits | Exactly the two roots | `quadric_hit` |
| Quadric miss | Negative discriminant means no hit | `quadric_miss` |

### Mirrors

| Law | Statement | Lean |
|---|---|---|
| Crossing | A ray crosses a mirror at most once | `mirror_crossed_once` |
| Folded ray | Straight on each side of a mirror | `folded_ray` |
| Any mirrors | Any list of mirrors never increases distance | `foldAll_dist_le` |
| Folding finishes | Repeating the folds of a finite group always ends inside the chamber, in any dimension | `foldAll_reaches_chamber` |
| Unturned copies | A copy of a child that has the group's symmetry is moved, not turned | `image_copy_unturned` |
| Ray pieces | A ray is cut into at most (mirrors + 1) straight pieces, however many copies there are | `crossings_le` |
| Drop a fold | Symmetric shapes do not need it | `drop_fold` |
| Fold past a map | A fold after a similarity equals another before it | `planeFold_similarity` |
| Merge | Two similarities are one | `similarity_comp` |
| Normal form | Any chain is folds, then one similarity | `normal_form` |

### Distance

| Law | Statement | Lean |
|---|---|---|
| Distance clears | A lower bound clears that much of the ray | `Clear.of_dist` |
| Long steps | Any step length is safe if the balls at its ends overlap | `Clear.of_overlap` |
| Safe map | A map that never increases distance keeps a lower bound | `lipschitz_safe` |
| Quotient | Exact, when the content is inside the fold's region | `IsQuotientOnto.exact` |
| Symmetric content | Exact, when folding the content does not leave it | `IsQuotientOnto.exact_of_mapsTo` |
| Chain | Two folds are exact if the second one's drawing stays in the first one's region | `IsQuotientOnto.chain_exact` |
| Group | One point per orbit of rigid motions is a quotient | `IsQuotientOnto.of_group` |
| One mirror | Is a quotient onto its positive side | `mirrorFold_isQuotient` |
| Similarity | Scale by `r` divides distance by `r` | `similarity_exact` |
| Extrusion | Forgetting coordinates is exact | `extrusion_isQuotient` |
| Revolution | Keeping only a length is exact | `revolve_isQuotient` |
| Slice | A slice keeps only a lower bound | `slice_safe` |
| Constant stretch | Constant stretches multiply into one number | `StretchesBy.comp` |
| One division | Dividing once, at the end, is safe | `StretchesBy.safe` |
| Safe step | No surface point is nearer than the field's value | `IsSafe.step` |
| After a fold | Folding first keeps a field safe | `IsSafe.comp` |
| Blend | An increasing, shift-compatible combination is safe | `IsSafe.blend` |
| Smooth union | Is such a combination | `smin_isBlend` |
| Room cleared around the viewer | Is such a combination, at any strength and softness | `cleared_isBlend` |
| Clearing only adds room | What was clear before stays clear, so the light's map holds as the viewer moves | `le_cleared` |

### The engine, step by step

What `Engine/` does to a ray, and the theorem that allows it.

| Step in the engine | Statement | Lean |
|---|---|---|
| `inBall`: enter and leave a ball | The ray is inside exactly while `(t + b)² ≤ h` | `ball_interval` |
| A negative `h` skips the ball | The ray never enters | `ball_missed` |
| `around`: containers, from the last level back | A copy of size `s` at `c` fits in a ball of radius `abs(c) + s·B` | `copy_in_container` |
| The container of a whole level | `max(1, site + ratio·B)` holds the parent and every copy | `level_subset` |
| Copies are moved, not turned, at every depth | A level built on symmetric parts is symmetric | `level_symmetric` |
| Look at one child at a time | In a site's own region only its copy and the parent can be hit. Any sites at equal distance, any dimension | `level_inter_nearest` |
| Advance to the next region | Clear of the parent and that copy is clear of everything | `Clear.of_child` |
| Restrict to where the ray is | Only what reaches into a region can be hit while in it | `Clear.of_region` |
| Is a copy cut by a mirror? | Not if its container is no larger than the distance to the mirror | `ball_clears_mirror` |
| That distance for the cube family | `site / √2` | `cube_mirror_distance` |
| Cube copies that are never cut | Size at most `1 / (1 + √2)`, about 0.414, at any depth and in any dimension | `cube_uncut` |
| Block width from pixel positions | Making two rays unit length brings them no further apart | `normalize_dist_le` |
| `gap = spread·t` | Rays from one eye are `t·abs(d − d')` apart | `ray_spread` |
| One step of a block | Clears `δ − t·w` for every ray in it | `block_step` |

### For the next features

Proven before any code used them. The engine now uses all of them.

| Feature | Statement | Lean |
|---|---|---|
| Shadow rays from the light | A stretch cleared from the light is clear for the shadow ray too | `Clear.from_light` |
| Stop a shadow ray early | It may stop where the light has already cleared the rest | `Clear.meets_light` |
| Blocks of light rays | Parallel rays keep one width at every depth | `light_block` |
| Enter, leave or follow a flat face | One division each | `face_enter`, `face_leave`, `face_beside` |
| Flat-faced solids | Inside exactly between the latest entry and the earliest exit; any number of faces | `ray_mem_faces` |
| Jump to a face | A ray outside a face is clear until it meets that face's plane | `Clear.to_face` |
| Give up on a face | Outside a face and not heading in, it never meets the solid | `Clear.of_face_away` |
| At most one jump per face | Past its plane, a face heading in is never outside again | `face_once` |
| Containers that fit | The container rule holds for any measure of size, so an octahedron repeat can use octahedra | `level_subset_seminorm` |
| Repeating a flat-faced solid | A symmetry that only swaps faces leaves it unchanged, so copies need no turning | `faces_symmetric` |

### Copies of any size

Copies too large for their region are cut at the mirrors between them. The shape is then the parent, and in each site's region the part of its copy that lies there. That is what folding draws, what marching draws, and what the walk draws.

| Law | Statement | Lean |
|---|---|---|
| No seam | On the mirror between two sites, a point is in one copy exactly when it is in the other | `copy_iff_of_mirror` |
| **One copy per region, any size** | In a site's region, mirrors included, only its own copy and the parent are drawn | `cutLevel_inter_region` |
| When nothing is cut | If every copy fits in its region, the picture is the whole copies | `cutLevel_eq_level` |
| Cutting keeps the symmetry | So the shape can be repeated at every depth | `cutLevel_symmetric`, `cutRepeat_symmetric` |
| Containers still hold | The cut shape is part of the whole one | `cutLevel_subset_level` |
| What going down needs | Once the parent is seen, only that copy is new | `cut_piece` |
| What moving on needs | If that copy is missed, the level has nothing to add there | `cut_skip` |
| Never already inside | A stretch cannot start deep inside a ball that was not seen, because its mirror image was drawn just before | `not_mem_interior_of_clear` |
| The cube family qualifies | The mirror between any two sites carries the sites to themselves, in any dimension | `swap_cubeSites` |
| **The engine's shape, whole** | Balls with cube symmetry, any number of levels, any copy size, any dimension | `cube_cut_piece` |

- These replace `level_inter_nearest`, `Clear.of_child`, `repeat_piece` and `repeat_skip` as the grounds for the engine. Those asked for uncut copies, and for a ray strictly inside a region, while a stretch of the loop starts exactly on a mirror. The new laws include the mirror.
- **Size is now a matter of looks.** Up to `1 / (1 + √2)`, about 0.414, cube copies are whole at every depth (`cube_uncut`). Above it they are cut, cleanly, and the solver is still exact.
- **Checked against a list of every ball,** each clipped to its regions with plain arithmetic: 41,244 hit pixels at ratios 0.42, 0.5 and 0.55, three levels, and not one wrong.

### Turned levels

A level may turn its copies. There are three kinds of turn, from cheapest to most general. The engine uses the third kind for every polytope repeat, and the first for its cube repeats.

| Kind | When | Regions | Going down a level |
|---|---|---|---|
| **Free** | The turn carries the child onto itself | One per site | Unchanged: add one vector |
| **Respects the site** | Every symmetry that keeps the site, seen from the turned child, is one of the child's | One per site | Turn the ray as well |
| **Any turn, any child** | Always | One per mirror chamber | Fold the ray, then turn it |

For the cube family in 3D, by calculation (`Proofs/Experiments/cube_turns.py`, every 5°):

| Copies on | Turned about | Free | Respects the site | Every other angle |
|---|---|---|---|---|
| Faces | Their own axis | 0°, 90°, 180°, 270° | 45°, 135°, 225°, 315° | Any turn |
| Corners | Their own axis | 0°, 120°, 240° | 60°, 180°, 300° | Any turn |
| Edges | Their own axis | 0°, 180° | 90°, 270° | Any turn |
| Faces | A tilt off their axis | 0°, 90°, 180°, 270° | None | Any turn |

So a slider for the angle has to use the third kind, with 48 chambers for the cube instead of 6 regions. A slider that stops at the special angles can use the first two.

| Law | Statement | Lean |
|---|---|---|
| Same container | Turning a child does not change its container | `turned_subset_ball` |
| Free turn | A turn that carries the child onto itself changes nothing | `free_turn` |
| One turned copy per region | It is enough that the mirror between two sites carries one copy onto the other | `cutFamily_inter_region` |
| It does not matter how it got there | If the symmetries that keep the first site keep its copy, any symmetry may carry it on | `carriedCopy_eq`, `image_carriedCopy` |
| Test for the second kind | See the turned child from each symmetry that keeps the site | `turned_copy_stable` |
| Its regions | One copy and the parent, at any size | `carried_inter_region` |
| Such levels stack | The turned level has all the symmetry of an unturned one | `cutFamily_symmetric` |
| **A fold is one rigid motion** | While a ray stays on the same side of each mirror, the folded ray is one straight ray | `foldAll_eq_motion` |
| Any turn, going down | While the fold acts as one motion, only the copy, carried back by it, is new | `fold_piece` |
| Any turn, moving on | If the folded and turned ray misses the copy, the level has nothing to add | `fold_skip` |
| No seam, for any turn | The fold is continuous, so nothing appears at a mirror | `fold_not_already_inside` |
| The ray in a turned child | Moved, turned back and scaled, with the same `t` | `turned_ray_mem` |

- **The third kind asks nothing of the child.** It may be turned, cut, or another shape altogether. So the same laws cover a different polytope on every level.
- `fold_piece` and `fold_skip` are what the loop needs, so its proof holds for turned levels as it is.

### Solving through folds

A solid behind a chain of mirrors, moves and scales needs no marching. Between two mirrors the chain is one affine map, so the solid's own equation answers.

| Law | Statement | Lean |
|---|---|---|
| **One straight piece** | Until the ray crosses a mirror, a whole chain turns it into one straight ray with the same `t`. An amount below 1 is allowed: the piece is still affine | `folded_piece` |
| An equation may answer | The shape seen through the chain is clear on that piece exactly when the straight ray is clear of the shape itself | `folded_solve` |
| Where a piece ends | A ray stays on its side of a mirror until the one place where it meets it | `side_kept` |
| Skip pieces together | The distance to the shape's container, over the chain's stretch, clears the ray, however many mirrors it crosses | `folded_skip` |
| No seam | A clear ray never starts its next piece deep inside the shape | `folded_not_inside` |
| How far folds spread a shape | What a mirror at height `c` folds into a ball of radius `R` lies within `R + 2·abs(c)` | `fold_container` |
| | What a similarity brings there lies within `(R + abs(b)) / s` | `similarity_container` |

### Two eyes and uneven pixels

A headset's pixels grow away from where the wearer looks, and its two eyes see one shape from a little apart.

| Law | Statement | Lean |
|---|---|---|
| **Blocks of uneven pixels** | A block `2a` wide and `2b` high has a middle ray within `√(a² + b²)` of all its rays, wherever it lies in the view | `uneven_block` |
| One march for both eyes | From between them, a clear ball `δ` clears `δ − e − t·w` for an eye at distance `e`. Not used | `both_eyes_step` |
| What the other eye saw through is empty | A point inside one of its clear blocks, nearer than the block is clear to, is not in the shape. Proven, slower, left out | `Clear.from_other_eye` |

### Steps through a curved honeycomb

Proven, and not used: see section 8.

| Law | Statement | Lean |
|---|---|---|
| Its mirrors | Flat mirrors through the centre, and spheres that meet the ball's edge squarely, bring no two points further apart in curved space | `mirrorFold_keepsCurved`, `sphereMirror_keepsCurved` |
| Any number of them | One after another is one such map | `KeepsCurved.comp` |
| **One step for all** | With the start `P` and its image `Q` from the centre: stretch `(1 − Q²) / (1 − P²)`, bend `(P + Q) / (1 − P²)`, up to the ball's edge | `KeepsCurved.step` |
| In a chain | Stretches multiply and bends add, scaled by the stretch before | `carried_chain` |
| Partial strength | The stretch is mixed, the bend stays | `carried_partial` |

### How many folds a polytope needs

Fold by the walls of a chamber, over and over. Count the mirrors of the group that the point is behind: each fold that moves it lowers the count. So as many passes as there are mirrors always end in the chamber, from any point.

| Law | Statement | Lean |
|---|---|---|
| A fold counts down | A fold that moves the point leaves it behind fewer mirrors | `behind_mirrorFold_lt` |
| **The limit** | As many passes as the group has mirrors, or more, end in the chamber. Any group, any dimension | `foldAll_iterate_chamber` |
| Folding a direction | Never makes it look away from a point in the chamber | `inner_le_inner_foldAll` |
| **One plane** | A solid whose faces all fold to one direction, such as a dodecahedron's twelve, is one plane inside the chamber | `mem_faces_iff_one_plane` |
| A list can be checked | Reflecting any mirror of the list in a wall gives a mirror of the list. Exact arithmetic with the golden ratio | `MirrorList.Closed.isWall` |
| A checked list has the limit | For every point of space | `MirrorList.Closed.chamber` |
| **The groups** | All nine lists below check | `groups_closed` |
| **Any route will do** | Reflect a point in the shape's own mirrors, in any order: its distance stays the same. So a shorter way into the chamber is as good as folding by the walls | `any_route` |

| Group | Shape | Walls | Mirrors, the proven limit | Chambers | Fewest passes, by trying every chamber |
|---|---|---|---|---|---|
| A3 | Tetrahedron | 3 | 6 | 24 | 2 |
| B3 | Cube | 3 | 9 | 48 | 3 |
| H3 | Icosahedron | 3 | 15 | 120 | 5 |
| A4 | 5-cell | 4 | 10 | 120 | 3 |
| B4 | Tesseract | 4 | 16 | 384 | 4 |
| D4 | Demitesseract | 4 | 12 | 192 | 3 |
| F4 | 24-cell | 4 | 24 | 1,152 | 6 |
| H4 | 120-cell | 4 | 60 | 14,400 | 15 |
| B5 | 5-cube | 5 | 25 | 3,840 | 5 |

- **The proven limit is safe but not tight.** The last column is a calculation in ordinary floating point (`Proofs/Experiments/fold_lists.py`), over one point per chamber. For F4, H4 and B5 only one order of the walls was tried.
- **It follows a pattern:** mirrors divided by walls, rounded up, in all nine. That is not proven here.
- A shader can stop early when a pass moves nothing, so the limit only sets the length of the loop.

### The engine's loop

`walk`, as a machine with the shader's own state: the place on the ray, the nearest hit so far, and a stack of levels.

| Law | Statement | Lean |
|---|---|---|
| Every turn is sound | Going down a level, moving on and dropping finished levels all keep the state true | `LoopStep.preserves` |
| Any number of turns | So does any run | `LoopInv.run` |
| The start is sound | The state the shader starts in is true | `LoopInv.initial` |
| **The answer is right** | When it stops with a hit, that is the first point of the ray in the shape | `LoopInv.first_hit` |
| **A miss is a miss** | When the stack runs out, the ray misses the whole shape | `LoopInv.miss` |
| **It ends** | Every turn leaves less to do | `LoopStep.workLeft_lt` |
| How long it can take | At most (places a stretch can end + 1) × (levels + 1) turns | `loop_length` |
| What going down needs | In a site's region, once the parent is seen, only that copy is new | `repeat_piece` |
| What moving on needs | If that copy is missed, the level has nothing to add there | `repeat_skip` |
| A ball is seen once its entry is known | Nothing of it comes before | `seen_of_entry` |
| A missed part is seen | A missed container, or one already left | `seen_of_clear` |

The step cap of 512 is not part of the proof. The longest walk measured was 96 steps: seven levels, ratio 0.55, whole frames in 3D, 4D and 5D.

**What the proof asks of the scene:** the eye is outside the shape. Copies may have any size (see "Copies of any size").

**Not proven about the engine:** that the Metal text is this machine, which was compared by hand, and rounding. The shader looks a hair ahead of `t` to choose a region and allows `1e-5` when it accepts a hit. Tests cover both.

### To prove next, by expected speed

1. **Sharing rays, exactly:** when to split a block, and a limit on the total work.
2. **Iterations before escape:** what can be known about an orbit that is still inside. That is where a Mandelbox spends its time.
3. **The tight fold count:** mirrors divided by walls.
4. **Self-similar depth:** containers at every level, and a limit on the work per ray.
5. **Ring Wrap's stretch,** the last transform with no growth rule.
6. **Escape-time tears:** the distance to the escape radius after several iterations.
7. Later, for generality: infinite groups, and conformal maps as matrices.

## 8. Findings

### A proven Mandelbox bound close to the usual estimate (2026-12-25)

Counted on the CPU in double precision, 12 iterations. **These are step counts, not times.** "Went past" compares against points sampled every 0.0004 along each ray.

| Settings | Usual estimate | Proven, best step | Proven, 4 tries |
|---|---|---|---|
| 3D, scale 2 | 29 | 40 | 47 |
| 3D, scale 2, small inner radius | 32 | 43 | 51 |
| 3D, scale 3 | 52 | 60 | 71 |
| 3D, scale −1.5 | 5 | 11 | 16 |
| 4D, scale 2 | 24 | 33 | 40 |
| 5D, scale 3 | 56 | 60 | 72 |

None of these went past the surface. "4 tries" checks ¼, ½, ¾ and all of the estimate together and takes the largest that passes, which suits a GPU. One always passed.

- **The law that made it work** is `radial_pair`. The first version of the bound used a cruder rule and needed 2 to 8 times the steps of the estimate.
- **The usual estimate, `(size − bailout) / derivative`, is not a true bound.** A search of about 26,000 starts found 7 points where it exceeds the distance to a known point of the shape, by up to 8.6%. Three were confirmed by an independent calculation. Any proof of it as it stands must fail.
- **Leaving out the bailout radius is worse:** `size / derivative` went past the surface on up to 98% of rays, by a small amount.
- **On its own, the proven bound is not faster.** It takes more steps, and checking it costs extra work per step. It pays only if it unlocks the levers that need a true bound: shared rays, long steps and shallow levels.

### The usual Mandelbulb estimate can be far too long (2026-12-25)

Same method, about 390 rays per row, steps counted on the CPU. This is the version with the angle measured from the axis. The version measured from the flat plane was not timed; for even powers it tears along the axis, so it is worse there.

| Settings | Linear estimate | Log formula | Proven |
|---|---|---|---|
| Power 8, 8 iterations, bailout 1.3 | 36 steps, 1.0% went past | 33 steps, 3.3% | 67 steps, none |
| Power 8, 8 iterations, bailout 2 | 54 steps, 0.8% | 33 steps, 4.1% | 102 steps, none |
| Power 4, 10 iterations, bailout 2 | 57 steps, 0.8% | 40 steps, 6.1% | 126 steps, none |
| Power 2, 12 iterations, bailout 2 | 65 steps, 2.0% | 49 steps, 50.8% | 173 steps, none |

- **Near the axis the linear estimate is up to 16 times too long** (power 8). The usual derivative, `n·rⁿ⁻¹`, leaves out the turn around the axis, which stretches up to `n` times more. A quarter of the log formula still went past in three of the four settings.
- **The proven bound knows where the axis is,** so it slows down only there.
- **A small bailout radius matters:** 1.3 instead of 2 saves a third of the proven steps.
- **More dimensions make this worse.** Each extra angle can multiply the stretch near its axis by `n` again (`dist_polar_le`), so a fixed safety factor cannot generalise.

### All 31 transforms, by proof (2026-12-25)

Each transform's own shader code was run on the GPU, searching for a step that moves a point further than the distance it was sized for. "Worst" is that ratio: 1.00 is exactly safe. One typical setting per row, distances up to 1. A bad ratio means a surface *can* be missed; it does not say how often a scene shows it.

**Safe as built, and proven**

| Transform | Worst | Law |
|---|---|---|
| Move, Rotate | 1.00 | `grows_of_dist_le` |
| Scale | 1.00 | `grows_scale` |
| Mirror, Offset Fold, Plane Fold | 1.00 | `planeFold_dist_le`, `Grows.blend` |
| Menger Fold, Kaleidoscope, Coxeter and Icosahedral Space Cut with flat mirrors | 1.00 | `planeFold_dist_le`, repeated |
| Box Fold, Hall of Mirrors, mirrored Tiling | 1.00 | `axes_dist_le`, `wave_le` |
| Shells without offset | 1.00 | `radial_core`, `wave_le` |
| Twist | 1.00 | `twist_dist_le` |
| Ripple | 1.00 | `ripple_dist_le` |
| Sphere Inversion | 1.00 | `grows_radial` |
| Compression Shells | 1.00 | `radial_core`; its slope limit is still a comment, not a proof |

The Icosahedral Space Cut runs the Coxeter code and was not searched separately.

**Can overshoot, and a proven rule fixes it**

The current step uses the stretch at the starting point. The stretch grows along the way.

**Sphere Fold and Tube Fold are now fixed in the current engine** (`transformRadialWarpOp`, `warpedDistance`), and both read 1.00. Mandelbox feedback groups keep their old step: their distance is the formula's own estimate. "Worst before" is the engine as it was. **It costs time:** *Noise Series* went from 12.2 to 15.1 ms per frame (five launches each, 1080p) and looks the same apart from fine edges and speckle. The other bundled scene that uses a fold, *Add Rotation*, did not change measurably.

| Transform | Worst before | With the proven rule | Typical step, against before | Law |
|---|---|---|---|---|
| Sphere Fold | 2.00 | 1.00 | 1.00 | `grows_radial` |
| Tube Fold | 2.00 | 1.00 | 1.00 | `grows_radial`, `across_dist_le` |
| Bend | 1.28 | 1.00 | 0.78 | `bend_dist_le` |
| Pinch | 1.20 | 1.00 | 0.79 | `radial_core` |
| Bulge | 1.04 | 1.00 | 0.56 | `radial_core` |
| Vortex | 2.39 | 1.00 | 1.00 | `vortex_dist_le`, with the full step up to the vortex's edge |
| Mandelbox Step | 2.00 | Not searched | | `mandelbox_grows` |
| Coxeter with sphere mirrors | 1,192 | Not searched | | `inversion_dist_le`, once per mirror |

**Tears space, so a step must stop at the tear**

| Transform | Worst now | Where it tears |
|---|---|---|
| Tiling, not mirrored | 153 | Every cell wall, unless the content matches across it |
| Scale Repeat | 50 | Every ring edge; the march already has a separate rule for this |
| Spiral Repeat | 63 | Every ring edge |
| Helical Repeat | 143 | Every layer |
| Ring Wrap | 79 | Every cell wall; its stretch also needs a law |
| Shells with offset | 2.8 | The centre |
| Julia Step, Mandelbulb Step | 993 and more | The escape radius, and the axis for even bulb powers |

`step_to_cut` is the rule for all of them, and the distance to the nearest tear comes from `same_cell`, `same_ring` or `IsSafe.same_side`. `look_across` lets a ray cross an empty tear without creeping up to it. Mirroring the cells removes the tear altogether, and the need for it.

**Conformal**

| Transform | Worst now | Status |
|---|---|---|
| Möbius | 4.4, only where a point is sent to infinity | The formula is right (`inversion_dist_le` between two similarities); the excess is most likely `Float` rounding at that point |
| 4D Rotate | 833 | Its step assumes all content lies within 12 radii. The exact Möbius rule applies and needs no such assumption |

**Idea, not done: a fast or an accurate *Noise Series*.** The scene is a built-in Kleinian behind a Sphere Fold and a Menger Fold, with no formula of its own. Its slowdown comes from the Sphere Fold's safe step, not from the Kleinian. It could carry its own `.threshfx` formula inside the scene file, with the folds and the Kleinian in one distance estimate, and so choose its step: the old one (12.2 ms) or the accurate one (15.1 ms). To weigh first: a custom formula is compiled when the scene loads, and the folds would no longer be editable as transforms.

**A true rotation in 4D is rigid** and stretches nothing. 4D Rotate stretches only because it stays in 3D and projects.

Program: `Proofs/Experiments/transform_steps.swift`.

### Do the levers pay? (2026-12-25)

Mandelbox iterations per pixel, counted on the CPU over six 128 × 128 crops at the pixel density of a 1080p image. Each ray starts at the camera. This counts work, not time.

| Rule | Scale 2 | Scale 3 | Scale −1.5 |
|---|---|---|---|
| Usual estimate, every ray alone | 257 | 600 | 108 |
| ... stop iterating once far outside | 231 | 393 | 97 |
| ... and share rays | **139** | **302** | **26** |
| ... and long steps (1.6) instead | 242 | 400 | 106 |
| Proven bound, every ray alone | 498 | 789 | 229 |
| Proven bound, share rays | 308 | 611 | 82 |

- **Sharing rays is the lever that pays.** Blocks of 16 × 16 pixels march as one ray, then split into four when the clear ball gets close to the block's width. At scale 2 it saves 1.85 times the work and 0.01% of pixels change.
- **Pictures at scales 3 and −1.5 were not shown to be preserved.** Those shapes are thin, and any change of step size moves many of their pixels, so this test cannot tell.
- **Stopping once far outside is free:** 1.1 to 1.5 times less work.
- **Long steps gave nothing here.**
- **The proven bound does not pay as a replacement for the estimate.** Even with sharing it costs 2 to 3 times the work of the estimate with sharing.

**Decision:** iterated fractals keep the usual estimate, labelled as an estimate, and gain from sharing rays and stopping early. The proven bound is for checking an estimate and for shapes where it is exact.

The current engine already shares work between frames when the scene and camera hold still. How much of this saving is left on top of that is not known.

Program: `Proofs/Experiments/levers.c`.

Programs: `Proofs/Experiments/`.

### First picture: solving against marching (2026-12-25)

A ball with smaller balls on it, repeated with the symmetry of the n-cube and cut to 3D. Milliseconds per 1920 × 1080 frame on the development Mac's GPU, fastest of 30, primary rays only. All start at the same container.

- **March:** sphere tracing on the exact distance.
- **Solve:** fold the ray and compute every hit, starting again from the top level at each step.
- **Walk:** the same hits without folding. A copy is moved and not turned (`image_copy_unturned`), so going down or up a level adds one number.

| View | Levels | 3D march | 3D solve | 3D walk | 5D march | 5D solve | 5D walk |
|---|---|---|---|---|---|---|---|
| Whole shape | 3 | 0.78 | 0.63 | **0.47** | 0.60 | 0.60 | **0.44** |
| Whole shape | 5 | 1.30 | 1.31 | **0.76** | 0.85 | 0.80 | **0.54** |
| Close-up | 1 | 0.86 | **0.41** | 0.42 | 0.74 | 0.54 | **0.52** |
| Close-up | 3 | 1.53 | 1.11 | **0.81** | 1.39 | 1.24 | **0.90** |
| Close-up | 5 | 2.35 | 2.17 | **1.25** | 1.77 | 1.58 | **1.06** |

- **The walk beats marching everywhere it was tried:** 1.3 to 2.1 times faster, and 1.6 to 1.9 times at five levels. 4D falls in the same range (1.4 to 1.8).
- **The lead no longer fades with depth.** Solve took as many steps as the walk; the walk's steps are cheaper.
- **The walk and the solver agree on every pixel,** to 0.001 in depth. Neither drew a pixel that marching did not. Marching drew up to 0.24% more, as expected from its hit threshold.
- **The surface is exact.** Marching leaves faint contour rings.
- **More dimensions did not cost more** here: each extra dimension also leaves less of the shape in the slice.
- **Limits.** Balls favour marching, because their distance is exact and cheap. The walk needs children that share the parent's symmetry, so a level that is turned, or has another polytope, still folds the ray. Flat faces, shadows and shading are not tested yet.

**Next:** flat-faced shapes and shadow rays, then turned levels.

Program: `Proofs/Experiments/first_picture.swift`.

### Shared rays on the GPU (2026-12-25)

The Mandelbox with its usual estimate, 12 iterations, primary rays only, no shading. Milliseconds per 1920 × 1080 frame on the development Mac's GPU, fastest of 10. A block of pixels marches as one ray until the shape is near, then smaller blocks go on from there, then single pixels.

| View | Each ray alone | Blocks 16, 4 | Blocks 16, 4, 2 | Gain (16, 4, 2) | Pixels changed |
|---|---|---|---|---|---|
| Scale 2, whole | 15.27 | 8.74 | **8.04** | 1.90 | 0.02% |
| Scale 2, close-up | 18.41 | 12.94 | **12.19** | 1.51 | 0.06% |
| Scale 3, whole | 19.18 | 14.33 | **13.96** | 1.37 | 0.22% |
| Scale 3, close-up | 30.01 | 21.83 | **21.19** | 1.42 | 0.39% |
| Scale −1.5, whole | 2.82 | **0.71** | 0.74 | 3.79 | 0.00% |
| Scale −1.5, close-up | 4.81 | **2.80** | 2.85 | 1.69 | 0.00% |

- **It is faster everywhere it was tried,** by 1.4 to 4 times. The largest gain is a view that is mostly empty.
- **It makes no holes here.** Changed means more than 1% in depth. At most 0.01% of pixels vanished and 0.01% appeared; the rest split evenly between nearer and further, on fine edges.
- **Three small passes are enough.** Blocks of 32 or five passes add nothing.
- **Time falls less than work.** Iterations drop to about half in the close-ups, time to about 60 or 70%.
- **It is not a proof for this shape.** `Clear.of_neighbour` needs a true bound, and the usual estimate is only nearly one. For a proven distance the same passes are exact.

**Decision:** shared rays are part of the engine, for every shape that is marched, `.threshfx` formulas included.

**Not known yet:** the gain with a moving camera against the current engine's own sharing between frames, and on Vision Pro. There the block passes would run first and the final pixels stay a fragment pass, so that foveation still applies.

Program: `Proofs/Experiments/shared_rays.swift`.

### Stopping a Mandelbox loop early (2026-12-25)

`near_stop` and `far_stop` (with `η` = 0.1) on the GPU, with shared rays, in the same six views as above. Milliseconds per 1920 × 1080 frame, fastest of 4. "Before" stops at 50 times the bailout radius.

| View | 12 iterations: before | near | near + far | 24 iterations: before | near | near + far |
|---|---|---|---|---|---|---|
| Scale 2, whole | 9.7 | 9.7 | 9.6 | 11.3 | 11.2 | **10.3** |
| Scale 2, close-up | 14.6 | 14.6 | 14.7 | 20.1 | 19.9 | **18.3** |
| Scale 3, whole | 16.8 | 16.6 | **14.8** | 16.8 | 16.6 | **14.8** |
| Scale 3, close-up | 25.5 | 25.7 | **24.2** | 27.0 | 27.4 | **24.4** |
| Scale −1.5, whole | 0.85 | 0.85 | 0.84 | 1.21 | 1.16 | **1.05** |
| Scale −1.5, close-up | 3.39 | 3.38 | 3.38 | 5.41 | 5.11 | **4.84** |

- **The near stop saves almost nothing.** It changes no pixel, as proven, but a ray is that close only on its last sample or two.
- **The far stop saves 0 to 12% at 12 iterations and 9 to 13% at 24.** It takes slightly shorter steps, which moves the depth of up to 0.6% of pixels, mostly nearer.
- **So iterations are not where the big saving is.** Most of a loop is spent before the orbit escapes, and no law here shortens that part.

**Decision:** use the far stop in place of the arbitrary 50. Leave the near stop out of the engine.

### The first version of the engine (2026-12-25)

[`Engine/`](../Engine/README.md) puts the parts together: a scene of nodes with permanent IDs, a compiler that writes the source for exactly those nodes, values packed on the CPU with the slice and placement merged, shared rays, solved repeats, a hit record, and a look pass in its own library. It shares no code with the app.

Milliseconds per 1920 × 1080 frame on the development Mac's GPU, fastest of 8, with shading and hard shadows. "March everything" is the same engine with solving and sharing turned off.

| Scene | March everything | Solve only | Share only | Both | Gain |
|---|---|---|---|---|---|
| Two repeats and a Mandelbox, wide | 10.6 | 6.2 | 7.2 | **5.0** | 2.1 |
| The same, close-up | 27.4 | 17.6 | 22.9 | **15.1** | 1.8 |
| Two repeats, wide | 3.6 | 1.7 | 1.8 | **1.7** | 2.1 |
| Two repeats, close-up | 4.6 | 1.9 | 2.9 | **1.8** | 2.6 |
| Mandelbox, wide | 5.0 | 5.0 | 3.9 | **3.9** | 1.3 |
| Mandelbox, close-up | 16.2 | 16.2 | 13.4 | **13.4 to 14.1** | 1.2 |

- **Solving pays more with shadows,** because a shadow ray is solved too.
- **Sharing pays less with shadows** (1.2 to 1.3 times for the Mandelbox, against 1.4 to 4 without). Shadow rays and the four samples of a normal are not shared yet. That is where the time now goes.
- **Compiling is quick:** 0.08 to 0.17 s for the whole scene from source, where nothing could be cached.
- **Only structure compiles.** Moving, resizing, recolouring and relighting reuse the program. A look edit cannot reach geometry: the look pass has its own library and sees only the hit record.
- **Solved hits were checked against a list of every ball,** up to three levels, with nothing from the engine's math. They agree. That test found a real fault first: a ball that is its own container lost hits to rounding.
- **The pictures agree** on over 98.5% of pixels. The differences are at outlines and shadow edges.

**What the design got right:** no slots, no fixed counts, addresses that survive reordering, and a look pass that is cheap (0.3 ms) and separate.

**Not in it yet:** other shapes and symmetries, turned levels, intersect and subtract, curved maps, `.threshfx` files, locking, foveation and stereo.

### Shared shadow rays in the engine (2026-12-25)

Blocks of rays march from the light once and record how deep each cell is clear. A shadow ray then stops as soon as it reaches cleared depth (`light_block`, `Clear.meets_light`). The engine also uses `far_stop`. Milliseconds per 1920 × 1080 frame, fastest of 8, scene at rest.

| Scene | March everything | Solve, share rays | And share shadows | Gain |
|---|---|---|---|---|
| Two repeats and a Mandelbox, wide | 10.1 | 4.9 | **4.2** | 2.4 |
| The same, close-up | 26.1 | 14.5 | **11.9** | 2.2 |
| Mandelbox, wide | 4.7 | 3.7 | **2.9** | 1.6 |
| Mandelbox, close-up | 15.4 | 12.8 | **10.1** | 1.5 |

- **Shadows do not change.** Against marching each shadow ray alone, under 0.1% of pixels differ, for three lights (a test).
- **The map does not depend on the camera.** Orbiting reuses it. A moved node or light remakes it.
- **Two sizes.** While something changes: 512 × 512 cells, 0.4 ms, and frames of 3.1 and 10.8 ms for the Mandelbox, so it still pays when it is made every frame. Once nothing changes: 1024 × 1024, 1.45 ms once, and the frames in the table.
- **`far_stop` saved 3 to 6% here.**

Solved shapes do not use the map: their shadow rays are solved.

### Flat faces in the engine (2026-12-25)

Repeats of balls, cubes, octahedra and rhombic solids, and any convex solid from its list of faces, in any dimension: the CPU takes the slice, so the GPU sees flat faces in 3D. Milliseconds per 1920 × 1080 frame with shading and hard shadows, fastest of 8.

| Shape | 3D: march | 3D: solve | Gain | 4D: march | 4D: solve | Gain |
|---|---|---|---|---|---|---|
| Ball repeat, 4 levels | 2.3 | **1.6** | 1.5 | 2.1 | **1.3** | 1.7 |
| Cube repeat | 2.7 | **1.3** | 2.0 | 2.5 | **0.8** | 3.0 |
| Octahedron repeat | 2.4 | 2.2 | 1.1 | 1.9 | **1.3** | 1.5 |
| Rhombic repeat | 3.2 | **2.5** | 1.3 | 2.7 | **1.6** | 1.6 |

| Solid alone | March | Solve | Gain |
|---|---|---|---|
| Dodecahedron, 12 faces | 1.6 | **0.8** | 2.1 |
| Icosahedron, 20 | 2.2 | **0.9** | 2.6 |
| 24-cell, 24 | 2.7 | **0.8** | 3.4 |
| 120-cell, 120 | 23.3 | **15.8** | 1.5 |

- **Solving wins everywhere, but the 3D octahedron barely.** Its distance is a very cheap formula, and its repeat was the hardest for the solver. The first version lost to marching; jumping from face to face and fitted containers made up the difference.
- **Many faces are expensive.** The solver looks at all 120 faces of the 120-cell for every ray that enters its ball. A tree over the faces would help; it is not built.
- **Checked against plain arithmetic,** in double precision and in the solid's own dimension: all ten regular solids, and all four repeats with every copy listed, whole (ratio 0.35) and cut (0.55).
- **Repeats still have only the cube's symmetry.** A dodecahedron or a tetrahedron can be drawn but not yet repeated on its own sites.

### Polytope repeats in the engine (2026-12-25)

Every level picks its own polytope (three in 3D, four in 4D), which of its sites the copies sit on, their size, distance, turn and shape. All of these are values. Only the dimension, the number of levels, and whether all levels share one polytope are compiled: a shared one has its mirrors compiled in.

Milliseconds per 1920 × 1080 frame with shading and hard shadows, fastest of 8.

| Shape | March, every ray alone | March, rays and shadows shared | Solve |
|---|---|---|---|
| Tetrahedra, 4 levels | 7.2 | **2.9** | 3.1 |
| Dodecahedra, 3 levels | 11.6 | **6.0** | 7.0 |
| Icosahedra turned 20°, 3 levels | 14.1 | **7.1** | 9.3 |
| Cubes turned 30°, 4 levels | 7.1 | **3.3** | 4.1 |
| Icosahedron, cube and tetrahedron, 3 levels | 17.5 | 7.5 | **6.9** |
| 24-cell, tesseract and 120-cell, 3 levels | 48.0 | 25.1 | **20.2** |

- **Solving does not clearly win here.** Marching with shared rays is 8 to 24% faster on four of the six, and slower on the two that mix polytopes. A ray crosses many chambers, and each asks for a plane, a container and the next wall.
- **Both are sound.** This distance is proven never to overstep (`foldAll_dist_le`, `IsSafe.comp`), so marching it is safe too. Solving stays the default because its edges are exact: marching adds up to a pixel to every outline, which shows on shapes this full of edges.
- **What made the solver fast enough:** keeping the current level in registers and only the levels above it on a stack. That alone halved its time.
- **Checked** against every chamber listed one by one (24, 48 and 120), and, for three mixed and turned levels in 3D and 4D, point by point along each ray: nothing solid before a hit, solid just after.
- **An assumption.** After crossing a mirror the solver folds the ray it had already folded, not the first one. That gives the same chamber because a point has only one place in it, which is a standard fact about mirror groups but not one of the laws here.

### Formula files in the engine (2026-12-25)

The engine reads `.threshfx` distance formulas, both versions of the format. Eleven are in the repository: the two that ship as files, two that lived inside scenes, and seven of the app's built-in fractals, written out by `Scripts/export_builtin_formulas.py`. Every parameter is a value, so only opening a new file compiles.

**What the bundled scenes use.** Of 68, 7 use a custom formula, 42 a built-in that is now a file (Kleinian 23, Theli Pseudo Kleinian 15, Mandelbulb 2, Menger Sponge 2), 18 the Mandelbox (6 of them with its sphere projection, which the engine does not have), and 1 a plain solid. Opening the scenes themselves also needs their transforms, colours and lights.

Milliseconds per 1920 × 1080 frame with shading and hard shadows, fastest of 8, default values, cut to a ball of radius 1.6, the camera close enough to fill the view.

| Formula | Every ray alone | Share rays | And shadows | Gain |
|---|---|---|---|---|
| Kleinian | 18.9 | 14.8 | 11.9 | 1.6× |
| Theli Pseudo Kleinian | 14.9 | 12.7 | 11.3 | 1.3× |
| Pseudo Knightyan | 14.1 | 11.2 | 8.8 | 1.6× |
| Mandelbulb | 37.3 | 35.2 | 32.7 | 1.1× |
| Menger Sponge | 20.5 | 19.1 | 14.7 | 1.4× |
| Menger Sphere | 17.4 | 16.7 | 13.0 | 1.3× |
| Octahedron | 8.0 | 4.4 | 3.7 | 2.2× |
| Quaternion Julia | 8.4 | 5.9 | 5.1 | 1.6× |
| Uniform Polychora | 42.6 | 35.4 | 29.7 | 1.4× |
| Clowning Around | 5.4 | 5.0 | 4.0 | 1.3× |

- **Cut to a ball.** Many of these go on forever, so each is intersected with its container (`Clear.inter`).
- **The author's distance is only an estimate.** Against steps a quarter as long, ten of the eleven go past at most 1.1% of what they should hit (Pseudo Knightyan 1.1%, Kleinian and Theli 0.5%, the rest under 0.1%). A step length below 1 trades speed for that.
- **Sharing moves some shadows.** Up to 2.2% of pixels for Kleinian and Pseudo Knightyan, 1% for the Mandelbulb. Which hit is right was not checked.
- **Clowning Around is not drawn faithfully.** Its distance jumps at every scale step, and it asks the marcher to stop there, which the engine does not do. It goes past 16% of what it should hit. Shared rays treat it as its container only, and the file carries a warning.
- **Checked** on every pixel against exact truth for two files: a sphere in a ring, and the Menger sponge listed ball by ball at 1 and 2 levels. No hit is more than half a pixel from the surface, and no ray goes past one.
- **A file is refused** when it is not a distance formula, uses signature 2, includes other files, or declares its own passes.

### The app's own scenes, in both engines (2026-12-25)

Of the 23 Kleinian scenes, 12 use no space transform. The engine opens ten of them (the ones in `Scenes/`) from their `.thresh` files: fractal, placement, safety bubble, viewing distance. Colours, lights and music are not read.

**Same shape.** The depth of every pixel was compared with the depth today's app writes, at 1024 × 1024, with the app allowed 1000 steps and its Cone Marching off.

- Where both hit, 88 to 99% of pixels agree within 0.3%, and 94 to 100% within 2%.
- At most 0.6% of the picture is hit by the app only, and none by the new engine only.
- With its saved settings the app misses 2.6% of *Blooming Blue*: it runs out of steps. Cone Marching makes *Flowers* and *Kettle* stop up to a few percent early.
- In *Ladybug Two* 1.8% of hits are nearer here. The cause was not looked for.

**Speed.** GPU milliseconds per frame at 1024 × 1024, shadows off in both, each engine's fastest frame, nothing else running. App: a Debug build, whose shaders are the shipping ones, with the scene's values compiled in, 120 frames, one launch. New engine: 12 frames, values live.

| Scene | App, starting fresh | App, reusing the last frame | New engine, rays alone | New engine | Against fresh |
|---|---|---|---|---|---|
| Crystal Palace | 5.8 | 4.4 | 7.3 | 4.5 | 1.3× |
| Blooming Blue | 6.9 | 4.9 | 6.0 | 3.2 | 2.1× |
| Wings | 6.5 | 5.4 | 7.4 | 5.0 | 1.3× |
| Pace Yourself | 6.6 | 4.9 | 6.8 | 3.6 | 1.8× |
| Skeleton Accordian | 5.4 | 3.2 | 6.1 | 3.3 | 1.6× |
| Ladybug Two | 4.1 | 2.1 | 5.1 | 3.3 | 1.3× |
| A Space Ring Odyssey | 4.0 | 1.4 | 3.1 | 0.7 | 5.5× |

- **The app does more in that time:** fog, glow, gradients and orbit colours. How much was not measured, so some of the gain is not the engine's.
- **A still view is close to even,** and *Ladybug Two* is slower here. The app skips what the last frame found empty. The new engine works every frame out afresh, so it could do the same on top.
- **Ray for ray the new engine is no faster** on a Kleinian. All of the gain is shared rays. The formula is the same, and the app has its values compiled in.
- **Shadows were not compared.** They cost the new engine 0.1 to 7.7 ms here, and the two light the scenes differently.

### Space transforms in the engine (2026-12-25)

Fourteen kinds, which cover all 13 that the bundled scenes use: Sphere Inversion, Sphere Fold, Box Fold, Menger Fold, Offset Fold, Kaleidoscope, Shells, Scale Repeat, Spiral Repeat, the mirrors of a solid, the mirrors of a curved honeycomb, Tiling, Scale, and the Mandelbox step. A node takes any list of them, whatever its shape. Kinds and their order compile. Amounts, sizes and turns are values. A node with transforms is marched, never solved, and is cut to a ball.

**How each stays safe.** The chain carries a point, a stretch, a bend, a free reach and the nearest tear.

- Mirrors never stretch, so they carry nothing.
- Inversion, Sphere Fold and the honeycomb's curved mirror are one rule: a radial fold about a centre.
- Tiling, Scale Repeat and Spiral Repeat tear space. The step stops at the first tear only if one look across it finds something there (`look_across`). Later tears in the same chain always stop it.

**Checked** against each transform worked out again on the CPU in double precision, 17 chains: no ray passes the shape, and no hit is away from it.

**What each engine steps past.** The same scene at 1024 × 1024 with steps a tenth as long and a budget of 6000 is taken as true. This counts the pixels where an engine lands more than 2% further, or misses. The app had 3000 steps, no Cone Marching, and a fine hit distance.

| Scene | App | New engine | Scene | App | New engine |
|---|---|---|---|---|---|
| Red Right Hand | **53.7%** | 0.0% | Pastel | 9.0% | **12.7%** |
| Crash Course | **18.3%** | 0.0% | Rock Steady | 6.4% | **9.8%** |
| Add Rotation | **10.4%** | 0.7% | Forward | 0.0% | 0.6% |
| Highlighter | 0.0% | 0.4% | Balanced, Dancing Math, Tuned | 0.0% | 0.2% |
| Mandala | 0.0% | 0.1% | The other 10 | 0.0 to 0.6% | 0.0 to 0.1% |
| Adrift | 1.3% | 0.0% | | | |

- **Corrected the same day:** Highlighter and Mandala first read 4.3% and 3.4% for the app. The engine was looking too far there: it used the Kleinian family's viewing distance for every fractal.
- **The honeycomb scenes are where the app fails.** It uses the curved mirror's stretch at the sample only, which grows on the way. A separate program with no step rule walked 1500 of *Crash Course*'s disputed rays in tiny steps: there was surface where the new engine stops on all 1500.
- **Pastel and Rock Steady** are the fractal's own estimate, which is too long in places. A shorter step length is the remedy. Shared rays may add to it; that was not separated.

**Speed.** As in the last section: GPU milliseconds at 1024 × 1024, no shadows, fastest frame, app from scratch and with Cone Marching off.

| Scene | App, from scratch | App, reusing | New engine | Against scratch |
|---|---|---|---|---|
| Box | 29.6 | 28.2 | 6.5 | 4.6× |
| Cross Stem | 11.2 | 11.0 | 3.9 | 2.9× |
| Forward | 48.5 | 48.7 | 17.5 | 2.8× |
| Crash Course | 19.3 | 13.5 | 7.1 | 2.7× |
| Noise Series | 8.3 | 7.0 | 2.4 to 3.2 | 2.6 to 3.5× |
| Blackout | 7.1 | 4.3 | 5.5 | 1.3× |
| Dancing Math | 6.7 | 6.6 | 6.3 | 1.1× |
| Lost in the woods | 21.3 | 20.8 | **44.4** | **0.5×** |

- The app also computes fog, glow and colours in that time, as before.
- **Lost in the woods is twice as slow.** Its honeycomb is followed by a Tiling. Stopping at every wall took 87 ms and looking across takes 44. Ignoring the walls, as the app does, takes 33, and here it would have been nearly right: the app passes 0.2%.

- **Being right changes the look.** *Red Right Hand* and *Crash Course* were made in an engine that steps through their outer surface, and what shows today is partly what lies behind it. Drawn correctly, that surface hides it. Such a scene needs its values adjusted, or its own `.threshfx` formula with the old step, as section 6's rule for shortcuts says. Not decided.

**Scenes that open whole:** 43 of 68. **Not yet:** the Mandelbox scenes (18), Sphere Projection or the Bounding Shape (6), and one plain solid. Flat and other curved tilings are not here either, and no bundled scene uses them. The Linear Rail, which moves a scene as it plays, is noted but not played.

### Reusing the last frame (2026-12-25)

**Kept: the whole frame, while nothing changes.** The hit record is made again only when something it depends on does. A still view costs the look step alone, about 0.3 ms. Colours, sky and ambient light are drawn over the kept record.

**Not built: starting rays where the last frame found nothing.** Shared blocks are only 10 to 20% of a frame, so reuse has to help single pixels. A stretch stays clear for a moved ray only if it was clear with room to spare: the distance moved, twice inside a clearing, and the change of direction times the depth. Geometry in milliseconds at 1024 × 1024, no shadows, still camera, by the room kept:

| Scene | Now | None | 0.7 pixel | And 1 mm | And 5 mm | 3 pixels |
|---|---|---|---|---|---|---|
| Crystal Palace | 4.7 | 1.9 | 3.8 | 3.9 | 4.2 | 4.4 |
| Blackout | 5.4 | 2.4 | 4.7 | 5.0 | 5.4 | 5.8 |
| Forward | 18.1 | 3.0 | 11.5 | 17.8 | 18.4 | 17.9 |
| Skeleton Accordian | 3.2 | 1.3 | 2.6 | 2.7 | 3.0 | 3.2 |

- A little over half a pixel is the least a turned view needs, since its rays fall between the old ones. That is worth 13 to 36% here. Moving takes most of it away.
- **The app does better while turning.** At 0.2° a frame it saves 28% on *Crystal Palace*, 30% on *Blackout* and 29% on *Skeleton Accordian*, and takes half the steps. Its margin is not proven, and whether it misses anything was not checked. So this is open, for turning, not closed.

### A colour for each level (2026-12-25)

The hit record says which level of a repeat was hit, in spare bits of the node's number, so it stays 16 bytes. Any level can take its own colour, and the rest follow the shape's. Colours are look only: nothing compiles, and a still frame is kept. Checked against a list of every ball, solved and marched, and pixel by pixel for each level alone.

A level can also pulse: its colour swells to a second one and back, at its own speed and from its own start. The CPU works out each level's colour for the moment, so the shader knows nothing of time and the kept frame stays kept. A pulsing scene seen from a still camera costs the look step, about 0.3 ms in a full window.

### Syncope: solids through folds (2026-12-25)

A scene of the author's own, and the kind the engine is meant for: one cube, repeated on a cube's corners over 4 levels with two of them hidden, then a Menger Fold, a Plane Fold and a similarity, run three times over. It needed levels that are placed but not drawn, groups of transforms that repeat, the Plane Fold, and the Möbius step without its inversion, which is a similarity. All are in the engine now, and plain balls, cubes and octahedra open from scenes with their copies.

**Same shape:** 98.3% of depths within 0.3% of the app's and 99.3% within 2%, at a fine hit distance. Nothing missed.

**Slower than the app.** GPU milliseconds at 1024 × 1024, fastest frame:

| | App, from scratch | App, reusing | New engine | Locked |
|---|---|---|---|---|
| No shadows | 5.0 | 4.5 | 7.5 | **6.6** |
| With shadows | 8.0 | 7.5 | 12.2 | **11.2** |

The two light the scene differently, and the app also shades more. More than half of the pixels that hit are there within 8 steps. The rest creep between cubes, almost parallel to a wall, where every step is short. The app averages under 7 steps. **No longer slower:** see the next section.

**Locking.** The scene's values can be compiled into its program, for a scene that is finished. It takes 0.2 to 0.3 s, and any change of the shape compiles again. Milliseconds without shadows, live then locked: Kettle 1.6 and 1.1, Blackout 5.4 and 4.0, Crystal Palace 4.5 and 3.7, Syncope 7.6 and 6.6, Box 6.4 and 5.9, Forward 17.4 and 16.4, Cross Stem 3.9 and 3.8, tesr 28.2 and 27.7, Lost in the woods 44.8 and 47.2. So it is worth 0 to 28%, and once it lost 5%.

### Solving through folds, and what beat it (2026-12-26)

**Built:** a solid repeat behind any chain of mirrors and similarities, solved one straight piece at a time (`folded_solve`). It covers Menger, Offset, Plane and Box Fold, Kaleidoscope, mirrored Tiling, the mirrors of a solid, Scale and Similarity, at any amount. *Syncope* needs 1.4 pieces for a ray that hits.

Two things made for it helped marching more:

- **A tight outer ball.** What folds can spread a shape to is worked out on the CPU (`fold_container`, `similarity_container`). *Syncope* was treated as filling a ball of radius 59, and fits one of about 3. So the light's map is about 20 times finer.
- **Cubes on the corners of cubes** have their own walk and distance. Nothing turns, so every question is one of slabs. The distance has no early exit: leaving it out made it faster. Plain cube repeats, 4 levels, 1024 × 1024 with shadows: solved in 1.6 to 1.8 ms, against 9.1 to 9.2 through the general walk.

*Syncope*, geometry in GPU milliseconds at 1024 × 1024, fastest frame. The app's figures are those of the section above.

| | Before | March, now | Solve | March, locked | App, from scratch |
|---|---|---|---|---|---|
| No shadows | 7.0 | **2.9** | 5.8 | **1.7** | 5.0 |
| With shadows | 11.6 | **4.2** | 8.3 | **2.5** | 8.0 |

**Decision:** marching stays the default, and solving through folds is an option (`isExact`) for exact edges. Shadows are marched in both.

**How exact.** Against a march to within a hundredth of a pixel, of 816,574 hits:

| | Within 0.3% | More than 2% too near | Too far, or missed |
|---|---|---|---|
| March to half a pixel, the default | 80.2% | 7.5% | 0 |
| March to a twentieth, 5.9 ms | 98.0% | 0.8% | 0 |
| Solve, 5.8 ms | **99.4%** | 0 | 0.26% |

Of those last 0.26%, nine in ten go when the reference is made ten times finer again, so there it is the reference that stops early. In the middle of a face the solver's direction was right on all 3,167 pixels compared, and the march's wrong on 99.

**Checked** against every cube listed, cut or whole (66,118 hits, none wrong), and against 18 chains worked out again on the CPU.

**A trap.** The march loop of the geometry pass has to stay written out there. Moved into a function shared with another pass, it made marched shapes a third to a half slower.

### Two eyes and a headset's pixels (2026-12-26)

**Built:** a view is now an eye and the directions of the edges of its columns and rows of pixels (`EyeView`). A flat camera spaces them evenly. For a headset they come from the display's own rate map and projection, so the engine draws exactly the pixels the display stores. Blocks take their width from the edges (`uneven_block`). The final pass stays a compute pass: it does not need a fragment pass for foveation, as expected earlier.

- **Shared by both eyes:** the light's map, the compiled scene, and the room kept clear, which is centred on the head so that both eyes see the same edge.
- **Not waiting:** a frame can be added to a command buffer, and shown with the depth a headset's display asks for.

Geometry in GPU milliseconds on the development Mac, fastest frame, both eyes. The view is made up: each eye covers 1920 × 1920, and a rate map stores that as 1393 × 1393, about half the pixels. The last column is one ordinary 1024 × 1024 view.

| Scene | Even pixels | Uneven pixels | Uneven, with shadows | One flat view |
|---|---|---|---|---|
| Syncope | 5.7 | 4.8 | 6.8 | 2.9 |
| Kettle | 9.0 | 5.2 | 7.5 | 2.0 |
| Blackout | 37 | 22 | 46 | 5.4 |
| Lost in the woods | 353 | 182 | 451 | 46 |

**Sharing rays between the eyes does not pay.** The second eye walked through what the first had cleared, pixel by pixel. On all eight scenes tried, both eyes together took 7 to 18% longer without shadows. The time goes to the last steps, less than about a pixel from the surface, and there no whole pixel is known to be clear. Starting from the answer itself would make an eye 1.6 to 6 times faster without shadows, so the last steps are where to look next.

**Checked:** against a list of every ball, through the display's own map and an inverted projection; shared against unshared rays; both eyes together against each alone; colours and depths read back from a display-like target.

**`Engine/Sources/engine-viewer/Vision/`** is a small app for the headset, for development. It runs in the simulator, which has one eye and even pixels. It is as temporary as the viewer it sits beside. First run on a headset, before colours and foveation: *Syncope* with shadows at about 43 frames a second, 2048 × 1984 for each eye. Those rates are rough.

### Shorter ways to fold (2026-12-26)

The app found shorter ways into a chamber for its own repeats. The engine now uses the same idea for every group (`any_route`):

| Group | Way |
|---|---|
| Cube, tesseract | Drop the signs and sort |
| Tetrahedron, demitesseract | The same, and the smallest keeps the sign of the product |
| 24-cell | Drop the signs and sort, one more mirror, and again |
| Icosahedron | In a chamber whose walls stand along the axes: drop the signs, then three rounds of one mirror. One of the group's own motions brings it back |
| 120-cell | The same with two mirrors, seven rounds |

Three more things helped:

- **Each level's polytope is compiled in,** also when they differ.
- **Every level is measured.** Looking for a reason to stop cost more than it saved.
- **Four numbers are sorted without a loop.** That alone took the 4D mix from about 26 to 5 ms. A loop that picks numbers by place is slow on this GPU.

Milliseconds per 1920 × 1080 frame with shading and hard shadows, fastest of 8, same Mac, same hour.

| Shape | March, before | Solve, the default before | March, now the default |
|---|---|---|---|
| Tetrahedra, 4 levels | 3.0 | 3.1 | **1.6** |
| Dodecahedra, 3 levels | 6.7 | 6.7 | **2.4** |
| Icosahedra turned 20°, 3 levels | 7.7 | 9.2 | **2.6** |
| Cubes turned 30°, 4 levels | 3.3 | 4.0 | **1.7** |
| Icosahedron, cube and tetrahedron, 3 levels | 7.8 | 6.8 | **2.2** |
| 24-cell, tesseract and 120-cell, 3 levels | 26 | 20 | **4.9** |

**Decision:** repeats on polytopes are marched, and solved when exact edges are asked for (`isExact`). Unturned cubes on the corners of cubes are still solved, and so are single solids and the cube family, where solving wins.

**The cost:** choosing another polytope for a level compiles, 0.1 to 0.3 s. Turning, resizing and reshaping still do not.

**Checked:** one point in every chamber of every group, 14,400 for the 120-cell, lands where folding by the walls brings it. Against the solver, for every group, turned and not: nothing missed and nothing gone past. Up to 5% of pixels, at outlines, stop early.

### The honeycomb and the mirrors of a solid (2026-12-26)

The honeycomb took most of *Lost in the woods*: 46 ms with it, 7 without. Its flat mirrors now fold the short way too: turned so that two of them stand on axes, where dropping signs is folding, then a fixed number of rounds of the one that is left. The CPU finds that number for any {p, q} by trying one point of every chamber. Stopping early when nothing moves was slower.

Geometry and look in GPU milliseconds at 1024 × 1024, fastest frame.

| Scene | No shadows, before | Now | With shadows, before | Now | Locked, no shadows |
|---|---|---|---|---|---|
| Lost in the woods | 47.7 | **31.4** | 104 | **70** | 29.4 |
| tesr | 29.4 | **22.4** | 58 | **47** | 21.4 |
| Crash Course | 7.2 | **5.9** | 18.8 | **14.5** | 4.9 |
| Red Right Hand | 11.1 | **6.9** | 42 | **28** | 6.8 |

**Same picture:** at least 99.98% of depths within 0.3%, and one pixel of four million hit in one and not the other.

**Lost in the woods is still about 1.5 times the app's 21.3 ms.** Its Tiling costs more than half of what is left. The app steps over the tiles' walls without looking.

**The cost:** mirrors of another solid can compile, when they take another number of rounds.

**Proven, no clear gain, left out:** one step rule for the whole honeycomb. Its mirrors are those of curved space inside the ball, so one stretch and one bend serve however many mirrors a point crosses (`KeepsCurved.step`). Against a bend for each mirror it won 0 to 12%, about the noise.

### The app's colours, and a quarter turn (2026-12-26)

**Built:** a scene's own colours (`Palette`): its gradient by orbit trap, iterations, depth, angle, normal or a blend, the sun and the spotlight, the app's quick soft shadows and dark corners, fog, bloom, moving hues, and the grade. A pass after the geometry gathers what the colour depends on at each hit, so a colour edit neither compiles nor makes a new hit record. Not drawn: glow, which needs the march's steps, the parts of bloom that need glow, vignette, neon schemes and surface effects. Lights that follow music stand as in silence.

**The app's shadow is three distances for each light,** never darker than a fifth. The engine's own is exact and costs far more. So the shadow timings above compare two different things. With a palette the engine uses the app's.

**A mistake found by comparing pictures:** the app turns every scene a quarter about its vertical axis before the scene's own turn. The engine did not, so it opened scenes from another side. Fixed. **The scene timings above were taken from that other side.** *Syncope* looks the same from both, so it is hardly touched. The others have to be timed again before they are compared with the app.

**Compared** with the app's benchmark pictures at 1024 × 1024, a build of December 24, the moving colours held still. Pixels within 24 of 255, and the same for those the app lights: *Kettle* 90% and 91%, *Wings* 76% and 68%, *Crystal Palace* 65% and 35%. In the last, colours and mean brightness are close by eye and the fine detail is not in the same place. Older files leave values out, and those must take the app's defaults: dark corners off, a warm bloom, a faint blue fog. Taking them as none made *Crystal Palace* far too dark. Still missing: glow, and the app's thicker thin parts where Cone Marching is on, such as *Kettle*'s rod.

### Fewer pixels away from the gaze, and hands (2026-12-26)

`EyeView.foveated` draws neighbouring columns and rows as one away from the gaze, on top of the display's own spacing. The finest pixels say where the gaze is. Blocks and hits take the new widths as they are (`uneven_block`), and the finished picture is spread smoothly over the display's pixels. Not timed on a headset yet.

`Standing` says how a room stands in a scene. One hand drags the scene, two resize it, and what was between them stays between them.

## 9. Order of work

1. **Check** section 7. Done, and repeated on every change.
2. **Prove** items 1 to 4, in that order.
3. **Re-read this spec** against the proofs, and drop what does not remove work.
4. **Time each lever alone,** in the smallest program that shows it. Done: solving and shared rays won, long steps did not.
5. **Build** the engine from the levers that won. Started: `Engine/`.
6. **Next in the engine:** timings on a headset, fewer last steps near a surface, reusing rays while turning, intersect and subtract. Done: two eyes and uneven pixels, shared shadow rays, the far stop, flat faces, turned levels and other polytopes, `.threshfx` files, opening the app's scenes, the space transforms they use, keeping still frames, a colour for each level, locking, solving through mirrors and similarities, tight bounds for folded shapes.

Step 4 is the gate. A lever that is proven but not faster is left out.

## 10. What proofs do not cover

- That the Metal code matches the law. Tested against the CPU reference.
- `Float` rounding. Roots are sensitive, so each solver states its error at deep zoom.
- Speed. Measured.

## 11. Open questions

1. How are edges smoothed when there are no steps to show how near a ray came?
2. Do soft shadows need distance, or can they be asked as ray questions too?
3. How much memory do nested ray pieces need, and does it stay in registers?
4. When is solving a deep repetition slower than marching it?
