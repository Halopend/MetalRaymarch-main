# Jacobian work: phased todo

Taking the transform stack's derivative further into the engine. The math and what is already covered: [TRANSFORM_JACOBIAN.md](TRANSFORM_JACOBIAN.md).

Rules for every phase:

- Each phase lands on its own and starts with the cheapest check that could rule it out.
- A shortcut that changes the picture is opt-in and named in the interface, with its `fr-CA` text in the same change.
- Every new derivative gets its derivation in TRANSFORM_JACOBIAN.md and a test against finite differences. Past about 3 formula iterations, use a double-precision reference: a Float probe's step straddles folds.

## Done (1bc4edf8)

- [x] Derivative of the transform stack, for every step but the eight in Phase 2, tested alone and in stacks
- [x] Analytic normals for Mandelbox and Mandelbulb under a stack
- [x] Exact Mandelbox gradient (both slope terms), used under a stack
- [x] Hit threshold floor at float spacing

## Phase 1: Finish the normals

Close out what shipped before building on it.

- [ ] **Decide:** exact normals for plain Mandelbox scenes. One line in `formulaContext`. Of the bundled scenes rendered, Start and Spiky change slightly.
- [ ] Measure frame time, analytic against probed normals, with one and with several transforms
- [ ] Look at real scenes near and past 2,000× zoom, with and without the floor
- [ ] Check Mandelbulb under a stack at its real iteration counts against a double-precision reference (so far only 3 iterations)

**Done when:** the frame time is known and no slower than probes, and deep-zoom images show whether noise dropped.

## Phase 2: Cover the remaining transforms

These still fall back to probes. One unsupported step sends the whole stack back to them.

- [ ] Vortex, Bend: a rotation whose angle varies with position, like Twist
- [ ] Julia Step: product of 2·z rotations and scales in the plane
- [ ] Compression Shells, Pinch & Bulge: radial maps, same form as Shells
- [ ] Ring Wrap
- [ ] 4D Rotate
- [ ] Mandelbulb Step: needs the group's input derivative, like Mandelbox feedback

Order them by how often scenes use them. The custom warp stays on probes, because its source is unknown.

**Done when:** each passes the derivative test, and `probed` in SpaceWarpJacobianTests is empty or lists a reason for each entry.

## Phase 3: Bigger ray steps (measure first)

The march divides the distance by D, the product of each step's own stretch. The stack's true stretch is the largest singular value of dT/dx, which is never larger than that product.

They are equal for rotations, mirrors, scales, sphere folds, inversions and Möbius, because those stretch every direction alike. **Only stacks with two or more uneven stretches can gain:** Twist, Ripple, Bend, Vortex, Tube Fold, Shells, Julia Step.

- [ ] CPU script: ratio of D to the true stretch along real rays, over bundled scenes and typical stacks
- [ ] **Gate:** continue only if the median ratio is above about 1.3 on stacks people use. Otherwise record the numbers here and stop.
- [ ] Find a safe bound over a whole step. The derivative at a point says nothing about the stretch further along the ray, so using it directly can step through a surface.
- [ ] Prototype behind a function constant, and count steps as well as time: a 3×3 product per sample may cost more than the steps it saves
- [ ] Cheaper variant: multiply out only the uneven neighbours when the stack is packed

**Done when:** faster on the target stacks, with no new holes in the visibility tests. Otherwise dropped.

## Phase 4: Detail matched to the pixel

dT/dx says how large a pixel becomes in the formula's space, so detail too small to see can be skipped. This reduces shimmer, and may save iterations.

- [ ] Carry the pixel's footprint through the stack at the hit
- [ ] Choose the color and normal detail from it
- [ ] Try it on iteration count, which changes the silhouette
- [ ] Opt-in control, translated, with before-and-after images

**Done when:** less shimmer in motion at equal or better frame time, and it is off by default.

## Phase 5: Distances for formulas without one

Distance ≈ value ÷ |slope|, with no probes, where the author's formula provides a derivative.

- [ ] Let a custom formula declare an exact Jacobian, and allow analytic normals under a stack for those that do
- [ ] Prototype value ÷ slope on one formula. It is an estimate, so it needs a safety factor
- [ ] Consider automatic derivatives (dual numbers), so authors write none

**Done when:** one custom formula renders correctly from its derivative alone.

## Parked

- **Slope-based hit refinement.** Hits are already refined by interpolation (`interpolateMarchHit`). Revisit only if Phase 1 shows banding that remains.
- **Going past Float's zoom limit.** The Jacobian makes normals cleaner near the limit but does not move it. That needs higher-precision positions, a separate project.
