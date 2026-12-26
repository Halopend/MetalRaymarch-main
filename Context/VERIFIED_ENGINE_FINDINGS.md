# Verified engine: findings

What was measured while building the engine in `Engine/`, in the order it was found. [The specification](VERIFIED_ENGINE_SPEC.md) says what the engine is and which rules it follows. It links here for the evidence.

- **Each entry was true on its date.** A note under a heading says where a later entry replaced it, or why a table should not be used.
- **Timings are from the development Mac's GPU** unless an entry says otherwise. Compare figures within a table, not between tables.
- **A comparison with the app** is reliable only from [the right view](#the-apps-scenes-again-from-the-right-view-2026-12-26). Earlier ones drew the scene from another side.
- **Programs** are in `Proofs/Experiments/`.

## Contents

- [A proven Mandelbox bound close to the usual estimate (2026-12-25)](#a-proven-mandelbox-bound-close-to-the-usual-estimate-2026-12-25)
- [The usual Mandelbulb estimate can be far too long (2026-12-25)](#the-usual-mandelbulb-estimate-can-be-far-too-long-2026-12-25)
- [All 31 transforms, by proof (2026-12-25)](#all-31-transforms-by-proof-2026-12-25)
- [Do the levers pay? (2026-12-25)](#do-the-levers-pay-2026-12-25)
- [First picture: solving against marching (2026-12-25)](#first-picture-solving-against-marching-2026-12-25)
- [Shared rays on the GPU (2026-12-25)](#shared-rays-on-the-gpu-2026-12-25)
- [Stopping a Mandelbox loop early (2026-12-25)](#stopping-a-mandelbox-loop-early-2026-12-25)
- [The first version of the engine (2026-12-25)](#the-first-version-of-the-engine-2026-12-25)
- [Shared shadow rays in the engine (2026-12-25)](#shared-shadow-rays-in-the-engine-2026-12-25)
- [Flat faces in the engine (2026-12-25)](#flat-faces-in-the-engine-2026-12-25)
- [Polytope repeats in the engine (2026-12-25)](#polytope-repeats-in-the-engine-2026-12-25)
- [Formula files in the engine (2026-12-25)](#formula-files-in-the-engine-2026-12-25)
- [The app's own scenes, in both engines (2026-12-25)](#the-apps-own-scenes-in-both-engines-2026-12-25)
- [Space transforms in the engine (2026-12-25)](#space-transforms-in-the-engine-2026-12-25)
- [Reusing the last frame (2026-12-25)](#reusing-the-last-frame-2026-12-25)
- [A colour for each level (2026-12-25)](#a-colour-for-each-level-2026-12-25)
- [Syncope: solids through folds (2026-12-25)](#syncope-solids-through-folds-2026-12-25)
- [Solving through folds, and what beat it (2026-12-26)](#solving-through-folds-and-what-beat-it-2026-12-26)
- [Two eyes and a headset's pixels (2026-12-26)](#two-eyes-and-a-headsets-pixels-2026-12-26)
- [Shorter ways to fold (2026-12-26)](#shorter-ways-to-fold-2026-12-26)
- [The honeycomb and the mirrors of a solid (2026-12-26)](#the-honeycomb-and-the-mirrors-of-a-solid-2026-12-26)
- [The app's colours, and a quarter turn (2026-12-26)](#the-apps-colours-and-a-quarter-turn-2026-12-26)
- [Fewer pixels away from the gaze, and hands (2026-12-26)](#fewer-pixels-away-from-the-gaze-and-hands-2026-12-26)
- [The app's scenes again, from the right view (2026-12-26)](#the-apps-scenes-again-from-the-right-view-2026-12-26)
- [First frames on a headset (2026-12-26)](#first-frames-on-a-headset-2026-12-26)
- [Checks of the walk (2026-12-25)](#checks-of-the-walk-2026-12-25)
- [What a frame costs while editing (2026-12-26)](#what-a-frame-costs-while-editing-2026-12-26)
- [Where a marched repeat's frame goes (2026-12-26)](#where-a-marched-repeats-frame-goes-2026-12-26)
- [Collapsing a chain on the CPU (2026-12-26)](#collapsing-a-chain-on-the-cpu-2026-12-26)

## Entries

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

> **The first version only.** Most of what "Not in it yet" lists has been built since. [The specification](VERIFIED_ENGINE_SPEC.md#8-how-the-engine-draws) says what the engine does now.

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

> **Timings and default replaced** by [Shorter ways to fold](#shorter-ways-to-fold-2026-12-26). These repeats are now marched unless exact edges are asked for. The checks still stand.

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

> **Do not use the speed table.** The engine drew these scenes from another side than the app. See [the timings from the right view](#the-apps-scenes-again-from-the-right-view-2026-12-26).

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

> **Do not use the speed table.** The engine drew these scenes from another side than the app. See [the timings from the right view](#the-apps-scenes-again-from-the-right-view-2026-12-26). What is said about each transform's safety still stands.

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

- **Being right changes the look.** *Red Right Hand* and *Crash Course* were made in an engine that steps through their outer surface, and what shows today is partly what lies behind it. Drawn correctly, that surface hides it. Such a scene needs its values adjusted, or its own `.threshfx` formula with the old step, as [the specification's rule for shortcuts](VERIFIED_ENGINE_SPEC.md#two-homes-the-engine-and-formula-files) says. Not decided.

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

> **Timings replaced,** first by the next section and then by [the timings with colours](#the-apps-scenes-again-from-the-right-view-2026-12-26). There the app is ahead again.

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

> **The app's column is not like for like:** it includes drawing the scene's colours, and the engine's does not. With them in both, the app is ahead on *Syncope*: see [the timings from the right view](#the-apps-scenes-again-from-the-right-view-2026-12-26). The gains over the engine's own earlier figures stand.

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

> **Taken from the wrong side of these scenes.** The gains over the engine's own earlier figures stand. The comparison with the app does not.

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

**Compared** with the app's benchmark pictures at 1024 × 1024, a build of December 26, the moving colours held still. Pixels within 24 of 255, and the same for those the app lights: *Kettle* 90% and 91%, *Wings* 76% and 68%, *Crystal Palace* 65% and 35%. In the last, colours and mean brightness are close by eye and the fine detail is not in the same place. Older files leave values out, and those must take the app's defaults: dark corners off, a warm bloom, a faint blue fog. Taking them as none made *Crystal Palace* far too dark. Still missing: glow, and the app's thicker thin parts where Cone Marching is on, such as *Kettle*'s rod.

### Fewer pixels away from the gaze, and hands (2026-12-26)

> **In doubt.** The app had a setting that worked much the same way, Peripheral Detail. It changed shapes at the edge of vision on the headset and was removed the same day. See [the specification](VERIFIED_ENGINE_SPEC.md#9-what-is-missing-or-wrong).

`EyeView.foveated` draws neighbouring columns and rows as one away from the gaze, on top of the display's own spacing. The finest pixels say where the gaze is. Blocks and hits take the new widths as they are (`uneven_block`), and the finished picture is spread smoothly over the display's pixels. Not timed on a headset yet.

`Standing` says how a room stands in a scene. One hand drags the scene, two resize it, and what was between them stays between them.

### The app's scenes again, from the right view (2026-12-26)

GPU milliseconds at 1024 × 1024 on the development Mac, both with the scene's colours and the app's soft shadows. App: a Debug build of December 26, values compiled in, not reusing the last frame, average of 60 frames. Engine: fastest of 12 frames.

| Scene | App | Engine, editable | Engine, locked | App ÷ engine, locked |
|---|---|---|---|---|
| Syncope | **2.5** | 4.6 | 2.9 | 0.9 |
| Crystal Palace | 6.8 | 5.9 | **4.9** | 1.4 |
| Wings | 7.4 | 5.6 | **4.1** | 1.8 |
| Kettle | 2.9 | 1.9 | **1.5** | 1.9 |
| Red Right Hand | 19.8 | 11.7 | **11.1** | 1.8 |

- **Locked is the like-for-like column,** because the app's values are compiled in too.
- **It favours the engine a little:** an average is set against a fastest frame, and the engine draws no glow.
- **The app is ahead on _Syncope_,** by a little when the engine is locked and nearly twice when it is editable.
- **App only, the engine not timed again yet:** Crash Course 13.5, Lost in the woods 21.2, tesr 22.1, Forward 41.3, Blackout 7.0, Cross Stem 16.0.

### First frames on a headset (2026-12-26)

Vision Pro, 2048 × 1984 for each eye, before scenes had their colours, foveation or the app's soft shadows. **Rough, and probably a little high.** The app that measured them has been corrected since, and has not been run again.

| Scene | Shadows | Frames a second |
|---|---|---|
| Syncope | On | 43 to 44 |
| Skeleton Accordian | Off | About 62 |
| Wings | Off | 25 to 37 |
| Press Play | Off | 23 to 31 |
| Press Play | On | About 13 |
| Pseudo Knightyan | On | About 11 |

### Checks of the walk (2026-12-25)

- **Copies of any size,** against a list of every ball, each clipped to its regions with plain arithmetic: 41,244 hit pixels at ratios 0.42, 0.5 and 0.55, three levels, and not one wrong.
- **The longest walk measured** was 96 steps: seven levels, ratio 0.55, whole frames in 3D, 4D and 5D.

### What a frame costs while editing (2026-12-26)

Repeats as the viewer sets them up, copies touching, size 0.45. GPU milliseconds at 2560 × 1600 with hard shadows, median of 30 frames. `engine-demo editing` prints these.

| Repeat | Still | Camera turning | Size being dragged | Turning, no shadows |
|---|---|---|---|---|
| Balls on a cube's faces, 5 levels | 0.5 | 8.0 | 6.8 | 5.4 |
| Cubes on a cube's corners, 5 levels, solved | 0.5 | 10.1 | 8.9 | 4.0 |
| The same turned 10°, marched | 0.5 | 20.8 | 18.5 | 13.2 |
| Balls on an icosahedron's corners, 4 levels | 0.5 | 7.6 | 6.9 | 5.7 |
| Dodecahedra on an icosahedron's corners, 4 levels | 0.5 | 4.3 | 4.2 | 3.6 |

- **A still frame is a kept one.** Any edit, like any move of the camera, draws the shape again, at 8 to 40 times the cost. That is the drop seen while editing.
- **Editing costs no more than moving the camera.** The light's quick map is 0.2 to 0.5 ms, and the CPU's own work about 1 ms a frame.
- **No compile on a turn.** Turning cubes on corners away from 0 changes the program, to one that any repeat on a cube with as many levels already uses.
- **The smallest turn doubles the cost of cubes on corners:** they leave the short solved walk for the general march. Marched by their own distance they take 8.0 ms without shadows, and by the general one 13.2.
- **Hard shadows are a third to a half of a frame,** and most for the solved cubes: 6 of 10 ms. Marched with the light's map, the same shadows take 4.
- **Exact edges cost two to three times as much** on all but the unturned cubes.

### Where a marched repeat's frame goes (2026-12-26)

The same repeats, camera turning, 2560 × 1600, no shadows. The Mac was busy, so these are good to about a tenth.

**Cubes on a cube's corners, turned 10°, 13.3 ms:**

| Part | Milliseconds |
|---|---|
| Blocks of pixels, and everything but marching | 2.9 |
| Each pixel's first 4 steps, and its normal | 2.7 |
| Steps 5 to 16 | 3.0 |
| Steps past 16 | 5.0 |

- **Time follows steps.** A pixel takes 6.5 on average, 9.2 where it hits. Rays that take more than 16 are few, and take 60% of all steps: they graze a surface, or pass close by an outline and miss.
- **Normals are a tenth** of a frame.
- **The general distance costs twice the cubes' own** for the same shape: 15.6 ms against 8.0, for cubes turned too little to see.

**Tried**

| Lever | Result |
|---|---|
| Long steps while the balls at both ends overlap (`Clear.of_overlap`), 1.2 to 1.8 times as long, going back to plain steps for good after a failure or not | Nothing, at any length. Grazing rays run into wedges, where the next ball is smaller and the long step fails |
| Other sizes of blocks: 16 and 4; 8 and 2; 16 and 2; 32, 8 and 2; 16, 8, 4 and 2; 4; 2 | All within a tenth of 16, 4 and 2 |
| Not undoing a level's turn when it has none | **Kept.** It was a fifth of each step |

**Kept: which levels turn is compiled in.** With hard shadows, before and after:

| Repeat | Before | After |
|---|---|---|
| Balls on a cube's faces, 5 levels | 8.4 | 6.9 |
| Balls on an icosahedron's corners, 4 levels | 7.6 | 6.8 |
| Dodecahedra on an icosahedron's corners, 4 levels | 4.2 | 4.0 |
| Cubes turned 10° | 23 | 22, the same |

**The cost:** the first turn or tilt of a level compiles, about 0.2 s, once.

**Left to try:** the rays that graze. Solving them is exact but costs a whole ray about 30 steps' worth, so it does not pay as it is.

### Collapsing a chain on the CPU (2026-12-26)

**Built:** before a frame, a node's transforms are rewritten so that scales, turns and moves gather towards the end (`normal_form`). A Plane Fold takes any similarity through, at any amount (`planeFold_similarity`). Menger, Offset and Box Fold, Kaleidoscope, the mirrors of a solid and mirrored Tiling take a scale through and keep a move, which is one addition where there was a matrix.

*Syncope* is a Menger Fold, a Plane Fold and a similarity without a turn, three times over: three matrices at every step became two additions and one matrix. GPU milliseconds at 1024 × 1024, fastest of 12 frames, the engine's own colours:

| | Before | After | Locked, before | Locked, after |
|---|---|---|---|---|
| No shadows | 3.85 | **3.54** | 2.46 | 2.42 |
| With shadows | 4.60 | **4.21** | 2.88 | 2.84 |

- **8% for an editable scene, nothing for a locked one,** where the compiler had the matrices' numbers already.
- **Same picture:** of 820,260 hits, none gained or lost and one more than 0.3% away in depth.
- **Which scenes:** of those in the repository, only the *Syncope* family collapses this far. *Strong Colors* turns by 30° in each similarity, so only its Plane Folds pass, and the engine does not draw its solid yet.
- **Checked** against each transform worked out again on the CPU, for a chain with every fold that lets a scale through, marched and solved through folds.
- **Not done:** merging the matrix that is left into the shape's own. Solving through folds measures its container without one.

