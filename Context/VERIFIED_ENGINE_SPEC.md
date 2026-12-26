# Verified engine: specification

> Status: 2026-12-26, branch `lean-verified-refactor`. This says what the engine is and which rules it follows. What was measured, and when, is in [the findings](VERIFIED_ENGINE_FINDINGS.md).
>
> **Every law in section 7 is checked by Lean** (`Scripts/check_proofs.sh`). Sections 1 to 6 are the design, section 8 is the engine in `Engine/` as it stands, and section 9 is where the two differ.
>
> The design was reasoned from first principles. Three things have since come from the app, and are named where they are used: how scenes are coloured, its soft shadows, and shorter ways to fold.

## 0. Goals

1. **Speed.** Render fractals with the least work possible.
2. **Generality.** One small engine for any shape, any map and any dimension.

**The target is 90 frames a second on Vision Pro:** about 11 ms for both eyes together, with the scene's colours and shadows, at the headset's default quality. A scene that takes longer is not fast enough yet.

Correctness is a condition, not a third goal: a fast wrong picture does not count. **Proofs serve speed.** A proven law lets the engine skip work it would otherwise do to be careful.

**The engine stays lightweight and simple.** This is a rule, not a wish:

- A law, block or number stays only if it removes work or widens what the engine can draw.
- The engine is `Engine/Sources/VerifiedEngine`, and nothing else. The Mac and headset viewers are temporary, for trying it out. Their controls stay in them, and nothing is added to the engine only for a viewer.

### Where the time goes

`cost = rays × steps per ray × levels per step × work per level`

| Factor | How theory lowers it | Law | Works for iterated fractals? | In the engine? |
|---|---|---|---|---|
| **Rays** | One measurement clears a whole group of nearby rays | `Clear.of_neighbour` | Yes, with a distance bound | Yes |
| | The same for rays from the light | `light_block` | Yes, with a distance bound | Yes |
| | The other eye | `both_eyes_step` | Yes, with a distance bound | No: slower |
| | The next frame | `Clear.of_neighbour` | Yes, with a distance bound | Only while nothing changes |
| **Steps** | Solve instead of march | `quadric_hit`, `ray_mem_faces` | No | Yes |
| | Skip everything inside a missed container | `Clear.mono` | Yes, where a container is known | Yes |
| | Take long steps while the end balls overlap | `Clear.of_overlap` | Yes, with a distance bound | No: no gain, on a Mandelbox or on repeats |
| **Levels** | Far away, a few levels already prove the ray is clear | `Clear.of_shallower`, `staysIn_antitone` | Yes, with a distance bound | No: on polytope repeats, looking for a reason to stop cost more than it saved |
| | Stop when a copy is smaller than a pixel | `infDist_le_of_container` | Self-similar shapes; iterated ones to be proven | No: not timed |
| | Stop once the orbit is far outside | `far_stop` | The Mandelbox | Yes |
| **Work per level** | Fold by the shortest way into the chamber | `any_route` | The parts between iterations | Yes |
| | Mirrors on the original point, one matrix at the end | `normal_form` | The parts between iterations | Yes, on the CPU. Folds with fixed axes let a scale and a move through, not a turn. The matrix is not merged into the shape yet |
| | Drop folds the shape already has | `drop_fold` | Where symmetry is known | No: not timed |

The factors multiply, so modest gains in several of them add up to more than a large gain in one.

**A lever that is proven but not faster is left out.** The findings record those too, so that they are not tried twice.

**Iterated fractals keep the usual estimate.** A true distance bound for them is proven, but it takes 1.1 to 2.7 times the steps ([Mandelbox](VERIFIED_ENGINE_FINDINGS.md#a-proven-mandelbox-bound-close-to-the-usual-estimate-2026-12-25), [Mandelbulb](VERIFIED_ENGINE_FINDINGS.md#the-usual-mandelbulb-estimate-can-be-far-too-long-2026-12-25)). So they are labelled as estimates.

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

Marching is the third row repeated. It is needed when no equation exists, and it is used when its steps are cheaper than the equation's (section 8).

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
- The CPU does this once a frame, for every pixel. A fold whose mirrors keep fixed axes through the origin (Menger, Offset and Box Fold, Kaleidoscope, the mirrors of a solid, mirrored Tiling) is not a list of planes in the shader. So it lets a scale pass and keeps a move before it, and a turn stops there.
- Shape numbers and appearance numbers are separate blocks, because appearance is not part of the question.
## 6. What a scene is

The design, as a grammar:

```
Scene  =  Shape
        | Map(Scene)                 // seen through a map
        | Union, Intersect, Subtract (Scene, Scene)
        | Symmetric(Group, Scene)    // repetition
        | Similar(Maps, Scene)       // smaller versions of itself, to a depth
        | Formula(file)              // a custom distance estimate, from a .threshfx file
```

**What the engine has so far is a flat list:** a scene is the union of its nodes. A node is one of four contents, with a placement and an ordered list of space transforms.

| Content | What it is | Dimension |
|---|---|---|
| **Cube repeat** | A ball, cube, octahedron or rhombic solid, with smaller copies on the sides of a cube at every level | 3 to 5 |
| **Polytope repeat** | The same on any regular polytope, chosen for each level, with its own site, size, distance, turn and shape. A level can be placed and not drawn | 3 or 4 |
| **Solid** | Any convex solid from its faces | 3 or more |
| **Formula** | A distance estimate, from a `.threshfx` file or from code | 3 |

Above 3 dimensions the picture is a flat slice.

- Every node has a permanent identity. Nothing has a slot number, and nothing is limited to a fixed count.
- Every map states its law: affine, mirror, dimension-reducing, conformal, or curved.
- Every node ends with a label: **exact**, **safe** or **estimated**. A scene takes the weakest of its parts.
- A simplification must name its law. The user sees it. Anything that changes the picture is opt-in.

**Self-similar shapes** are a union of smaller copies of themselves. Each copy sits in a container, so a ray that clears the container skips everything inside it, at every depth.

**Shapes defined by iteration** (does an orbit escape?) are different. Each iteration raises the polynomial degree or adds a branch, so they have no practical equation and must be marched.

### Space transforms

There are sixteen kinds. They change a node's own space before its shape, in order, each at an amount from 0 to 1 where that has a meaning.

| Made of | Kinds | Stretch |
|---|---|---|
| **Mirrors** | Box Fold, Menger Fold, Offset Fold, Plane Fold, Kaleidoscope, the mirrors of a solid, mirrored Tiling | None. A ray stays straight between mirrors, so these can be solved through |
| **Similarities** | Scale, Similarity | One constant. Can be solved through |
| **Radial maps** | Shells, Sphere Inversion, Sphere Fold, the mirrors of a curved honeycomb, the Mandelbox step | None for Shells; the others carry a stretch and a bend |
| **Tears** | Tiling, Scale Repeat, Spiral Repeat | A step stops at the tear, or looks across it |

A node with transforms is cut to a ball: the tightest one that provably holds the shape, or a chosen reach where copies go on for ever.

### Two homes: the engine and formula files

**The engine holds only what is both proven and fast.** Anything that must give up one for the other moves out, into a custom distance formula in a `.threshfx` file.

| | Engine | `.threshfx` formula |
|---|---|---|
| Holds | Shapes, maps, mirrors, repeats, combinations | Iterated fractals, curved and torn maps, shortcuts tuned for one look |
| Step | Exact or proven safe | The author's choice: fast, or accurate |
| Label | Exact or safe | Estimated, unless it names a proof |
| Dimension | Any | Whatever its author wrote |
| Speed comes from | Solving, containers, sharing rays | Its own shortcuts, and sharing rays where its distance allows |

- **The test for a feature:** if its proven rule costs little, it belongs in the engine. If the rule makes scenes slower with nothing to show for it, it belongs in a formula file.
- The engine never needs a switch between fast and exact, and never carries a check for a formula's sake.
- A formula states its label and its step limit. It may use the proven rules (`formula_step` and the growth laws) as a library, so an accurate version is easy to write.
- **What a scene gives up:** a formula is compiled when it loads, and folds inside it are parameters of the formula, not transforms that can be reordered.
- In a plain union, a formula's wrong estimate can only leave holes in its own shape, because each part is stepped by its own rule (`Clear.union`). Intersecting, subtracting or blending with a formula spreads its label to the result.

**Where things have landed.** Mandelbulb, Kleinian and most of the app's other fractals are formula files in `Engine/Formulas`. The Mandelbox is a formula in code, and its single step is an engine transform. Twist, Bend, Ripple, Vortex and Ring Wrap are in neither yet.

## 7. Laws

`Scripts/check_proofs.sh` fails if a name below does not exist or its proof is unfinished. It reads the tables between this heading and section 8. Being listed here means a law is proven, not that the engine uses it: section 8 says what it uses.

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

### Shared shadows and flat faces

The engine uses all of these.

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

### Turned levels

A level may turn its copies. There are three kinds of turn, from cheapest to most general. The engine uses the first for cube repeats and for unturned cubes on the corners of cubes. Every other polytope repeat uses the third when it is solved.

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

A headset's pixels grow away from where the wearer looks, and its two eyes see one shape from a little apart. Only the first law is used.

| Law | Statement | Lean |
|---|---|---|
| **Blocks of uneven pixels** | A block `2a` wide and `2b` high has a middle ray within `√(a² + b²)` of all its rays, wherever it lies in the view | `uneven_block` |
| One march for both eyes | From between them, a clear ball `δ` clears `δ − e − t·w` for an eye at distance `e`. Not used | `both_eyes_step` |
| What the other eye saw through is empty | A point inside one of its clear blocks, nearer than the block is clear to, is not in the shape. Proven, slower, left out | `Clear.from_other_eye` |

### Steps through a curved honeycomb

Proven, and not used: [the gain was about the noise](VERIFIED_ENGINE_FINDINGS.md#the-honeycomb-and-the-mirrors-of-a-solid-2026-12-26).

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

The step cap of 512 is not part of the proof.

**What the proof asks of the scene:** the eye is outside the shape. Copies may have any size (see "Copies of any size").

**Not proven about the engine:** that the Metal text is this machine, which was compared by hand, and rounding. The shader looks a hair ahead of `t` to choose a region and allows `1e-5` when it accepts a hit. Tests cover both.

## 8. How the engine draws

### What is solved, and what is marched

Solving gives exact edges. Marching stops within half a pixel. The engine picks the faster one, and `isExact` asks for solving wherever it is possible.

| Content | Without transforms | Behind mirrors and similarities only | Behind any other transform |
|---|---|---|---|
| Cube repeat | Solved | Marched | Marched |
| Solid | Solved | Marched | Marched |
| Unturned cubes on the corners of cubes | Solved | Marched, or solved if `isExact` | Marched |
| Other polytope repeats | Marched, or solved if `isExact` | Marched, or solved if `isExact` | Marched |
| Formula | Marched | Marched | Marched |

Why: [solving won for cubes, balls and single solids](VERIFIED_ENGINE_FINDINGS.md#flat-faces-in-the-engine-2026-12-25), and [marching won for the rest](VERIFIED_ENGINE_FINDINGS.md#shorter-ways-to-fold-2026-12-26) once folding got shorter.

### One frame

1. **On the CPU:** write each node's numbers, with its slice and placement merged. Compile only if the structure is new.
2. **The light's map:** blocks of rays march from the light and record how deep it is clear. It is made only when a marched shape or the light changes, and both eyes share it. 512 cells wide while things change, 1024 once they hold still. Not made when a scene uses the app's soft shadows.
3. **Blocks of pixels,** for each eye: 16, then 4, then 2 pixels wide, each starting where the last one stopped.
4. **Each pixel:** solve what can be solved, then march the rest no further than that hit. Work out the normal and the shadow. This leaves a 16-byte hit record: depth, normal, which node and level, and light.
5. **What the colour needs,** for a scene with a palette: orbit values and how open the place is.
6. **The look:** colour every pixel from the record. It has its own library and cannot touch geometry.

While nothing that geometry depends on changes, steps 2 to 5 are skipped and the record is kept.

### What compiles

| Change | Compiles? |
|---|---|
| Moving, turning, sizing, colouring, lighting, the camera, a formula's parameters, a transform's amount | No |
| Adding, removing or reordering nodes or transforms | Yes |
| A shape's dimension, number of levels or number of faces | Yes |
| Another polytope for a level of a marched repeat | Yes |
| The first turn or tilt of a level that had none, or its return to none | Yes. Turning it further does not |
| A scale, turn or move in a chain becoming none, or no longer none | Yes: the collapsed chain has other steps |
| Another solid for a mirror transform | Only if it folds in another number of rounds |
| Any value the shape depends on, in a **locked** scene | Yes. Locking compiles those in, for a finished scene. Colours stay free |

### Colour and shadow

- **A scene without a palette** has one colour for each node, or for each level of a repeat, which can pulse. Shadows are hard, and found by a ray to the light.
- **A scene from the app** has a palette and is coloured the app's way: gradient, sun and spotlight, soft shadows, dark corners, fog, bloom, moving hues and grade. Settings that an older file leaves out take the app's defaults.
- **The app's soft shadow is a look, not a law:** three distances for each light.

### Eyes and headsets

An `EyeView` is an eye and the directions of the edges of its columns and rows of pixels. A flat camera spaces them evenly, and a headset's come from its own rate map, so the engine draws exactly the pixels the display stores. `Standing` says how a room stands in a scene, and how hands move it.

### Limits the proofs do not cover

Each loop has a cap: 512 turns for a cube repeat's walk, 400 pieces through folds, 1,000 steps for a marched ray, 300 for a block and 160 for a shadow ray. A marched ray that runs out draws nothing, and a shadow ray that runs out counts as lit.

## 9. What is missing or wrong

**Where the engine falls short of this spec**

1. **Labels.** `Scene.guarantee` calls every repeat and solid *exact*, also when it is marched or behind transforms, where it is only *safe*. Nothing shows the label yet either.
2. **Combining.** Only union. Intersect and Subtract have laws and no code, and nodes cannot be nested.
3. **Transforms.** Twist, Bend, Ripple, Vortex, Möbius with an unlimited inversion, Shells with an offset, Ring Wrap and Helical Repeat are not there.
4. **The app's scenes.** 43 of the 68 bundled scenes opened whole when last counted, before plain solids could be read. The largest group left out is the Mandelbox, 18 scenes.
5. **The look.** No glow, vignette, neon schemes or surface effects, and lights do not follow music.
6. **Foveation.** `EyeView.foveated` casts fewer rays away from the gaze, on top of the display's own spacing. The app's Peripheral Detail also thinned its rays there, and was removed because shapes changed at the edge of vision. Expect the same here, until it is filtered or taken out.
7. **Viewer code in the engine.** `FrameMeter`, which counts frames a second, is only used by the viewers and belongs with them.

**Speed, in the order to work on it**

1. **Time it on the headset,** with colours and foveation. The [first rough figures](VERIFIED_ENGINE_FINDINGS.md#first-frames-on-a-headset-2026-12-26) were 11 to 62 frames a second, and the target is 90.
2. **Fewer last steps near a surface.** That is [where the time goes](VERIFIED_ENGINE_FINDINGS.md#two-eyes-and-a-headsets-pixels-2026-12-26).
3. **Syncope with its colours.** The app is [still ahead there](VERIFIED_ENGINE_FINDINGS.md#the-apps-scenes-again-from-the-right-view-2026-12-26). It is the kind of scene the engine is meant for.
4. **Reuse rays while turning.** The app [saves about 30%](VERIFIED_ENGINE_FINDINGS.md#reusing-the-last-frame-2026-12-25) that way, with a margin that is not proven.
5. **The levers in section 0 that were never timed:** stopping at copies smaller than a pixel, and dropping folds a shape already has.

**To prove next, by expected speed**

1. **Sharing rays, exactly:** when to split a block, and a limit on the total work.
2. **Iterations before escape:** what can be known about an orbit that is still inside. That is where a Mandelbox spends its time.
3. **The tight fold count:** mirrors divided by walls.
4. **Self-similar depth:** containers at every level, and a limit on the work per ray.
5. **Ring Wrap's stretch,** the last transform with no growth rule.
6. **Escape-time tears:** the distance to the escape radius after several iterations.
7. Later, for generality: infinite groups, and conformal maps as matrices.

**Undecided**

1. **What happens to scenes whose look depends on the app's mistakes?** *Red Right Hand* and *Crash Course* show what lies behind a surface the app steps through. [Drawn correctly, they look different](VERIFIED_ENGINE_FINDINGS.md#space-transforms-in-the-engine-2026-12-25).
2. How are edges smoothed when there are no steps to show how near a ray came?
3. Can exact soft shadows be asked as ray questions, without distance?

## 10. How work is done

1. **Prove** the law first, for any dimension if it is true in any dimension.
2. **Time the lever alone,** in the smallest program that shows it. This is the gate: proven but not faster is left out.
3. **Build** it into the engine, and check pictures against plain arithmetic that shares nothing with the engine's math.
4. **Record** what was measured in the findings, with its date, also when it lost. Change this spec only where the engine or a rule changed.

**What proofs do not cover**

- That the Metal code matches the law. Tested against the CPU reference.
- `Float` rounding. Tested, not bounded.
- Speed. Measured.
