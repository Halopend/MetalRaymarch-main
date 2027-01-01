# Simplification knowledge base

File: `Context/SIMPLIFICATION_KNOWLEDGE_BASE.md`. Last compiled 2026-12-24.

This is the project's record of ways to make a transform stack, or the march through it, cheaper without changing the shape. It covers rules that are built, rules that are proven but not built, ideas that still need a proof, and ideas that were examined and thrown out. Add to it; do not delete rejected entries, because the reason for rejection is the useful part.

Inputs to this edition: the built rules in `Threshold/Parameters/SpaceWarpStackSimplifier.swift`; the internal survey journal (63 candidate entries in five areas, each with a challenger's verdict, plus 69 "false friend" identities; the brief called it 54, the file holds 63, several of them duplicates); and five research passes with an independent check of each entry (conformal algebra, fold algebra, tracing acceleration, repetition and symmetry, compile-time methods). Where the checker corrected the researcher, the corrected statement is the one written here.

## 1. Purpose and standards

A scene is a distance estimate seen through up to 8 transform steps. Each step maps the sample point and multiplies a divisor that keeps sphere tracing safe. A simplification replaces steps with a cheaper form that gives the same picture.

Three standards apply to every entry.

1. **Proof before tests.** A rule is accepted only when it is derived from the shader text (`Threshold/Rendering/Shaders/Common/FractalCommon.h`) for all points and all parameters inside its stated conditions. The build tests cannot cover every permutation, and two different maps can agree on every sampled point. A test can refute a rule; it cannot establish one.
2. **Never silent.** The renderer runs the authored steps. Every rewrite is a proposal in the simplification review that the user confirms. The only exceptions are the bit-exact index rules that already run while packing (identity removal, all-axis Mirror after all-axis Mirror).
3. **Shape must not change; colour may.** Same zero set and a divisor that is still a valid bound. Iteration colouring, glowing fold seams, orbit-trap colour and step-count effects (glow, AO) may change, and the review must say so when they do.

Every rule states one exactness class. The classes are not interchangeable:

| Class | Meaning | How it may be offered |
|---|---|---|
| A. Bit-exact | The removed step returns its input bits and divisor 1 | May join the automatic skip set. Note: a rebuilt specialised pipeline is not guaranteed bit-stable under fast math (section 4) |
| B. Exact in reals | Same point map and same divisor as real-number maps; float rounding differs | Confirmed rewrite |
| C. Same shape, different marching | Same point map; divisor or curve term differs but is proven valid | Confirmed rewrite, labelled; check with the review's preview |
| D. Same shape, colour changes | A, B or C for the distance, but seams, iteration colour or orbit position change | Confirmed rewrite, with the colour change named |

Three families of step decide which class a rule can reach (checker's correction to a two-family split):

- **Globally Möbius**: Rotate, Scale, Move, general Möbius with Limit Stretch off, one-slot Möbius, 4D Rotate (point map). Exact stretch, exact curve term, closed under composition. By Liouville's theorem there are no other smooth conformal maps of 3D space, so no further conformal step kinds remain to be found [Liouville][WikiMobius].
- **Piecewise isometric or piecewise Möbius folds**: Mirror, Box, Plane, Offset, Menger folds, Kaleidoscope, Tiling, spherical and Euclidean Coxeter (divisor exactly 1); Sphere Fold, Tube Fold, hyperbolic Coxeter, the clamped Sphere Inversion (exact stretch on each piece). Never fusable into one Möbius step. These are the home of absorbed and moves-past rules.
- **Non-conformal**: Twist, Bend, Ripple, Vortex, Pinch & Bulge, Ring Wrap, Shells with offset. The divisor is a bound, not a stretch. Two stacks with the same point map can carry different divisors, so point-map equality proves nothing about the divisor [Hart96].

## 2. How a rule gets in

Status vocabulary:

- **Built**: in the simplifier, with its proof in the source, a test and a sample scene.
- **Derived**: the proof is written (here, in the survey or in the source) and was independently re-checked; not built.
- **Candidate**: plausible, conditions listed, proof not complete or not re-derived line by line.
- **Rejected**: false in this shader, or not worth doing. The reason is recorded. "Rejected as stated" means a corrected form survives under another entry.

Steps from candidate to shipped:

1. **Derive from the shader text.** Write the point map and the full per-step state update, not only "divisor factor": four kinds (Mandelbox Step, Mandelbulb Step, 4D Rotate, Möbius) do not update the divisor by a plain product, Möbius also carries a curve term, and a +p0 group adds its input each pass. The obligation is equality of the map on (point, deScale, curve, group origin).
2. **State exact conditions**: strengths (authored value against the shader clamp), axis shares, packer floors before and after the rewrite, group mode, adjacency, music pinning, which of classes A to D applies.
3. **Check the traps** in section 4.
4. **Proof by finite enumeration where possible.** For reflection groups, one point per chamber is a complete proof (F5). For comparator networks, the 6 orderings of three values.
5. **Shader-versus-CPU test.** A test in `ThresholdTests/Transforms/SpaceWarpFusionTests.swift` that measures the rewritten stack against the authored one in the shader, with boundary samples (fold planes, cell walls, inversion centres, |scale| near 1e-3). `Scripts/check_transform_evaluation.swift` runs parity in safe math mode. This guards the transcription; it is not the proof.
6. **Review entry.** A `SimplificationKind`, proposal text that names any colour or marching change, and translations (`Localizable.xcstrings`, fr-CA, `Scripts/collect_display_keys.py`).
7. **Hint, if value-dependent.** A `PotentialHint` only when acting on it saves at least `potentialMinimumSaving` (2) steps per sample. No hints for trivial cases.
8. **Sample scene** under `SampleScenes/Combine/`.
9. **Record it here** with status Built.

## 3. Catalogue

Entry format: what it is; conditions; why; where; gain; class and status; sources (keys resolve in section 6; survey numbers S1 to S63 resolve in section 3.11).

### 3.1 Closure: runs that are one map

**K1. Run of Rotate, Scale, Move, Sphere Inversion, general Möbius becomes one step.** Built (`fusingSimilarityRuns`, `MobiusRun`, `fuse`, `combiningRuns`; kind `closure`).
- Conditions: |Scale| in 1e-2...1e2; Sphere Inversion at strength >= 1 (it is always the clamped inversion, added with `limited: true`; one limited inversion can join a run, two cannot); Möbius only in its general two-slot form; same group, not a +p0 group, not pinned by music, not kept separate; result inside `MobiusRun.isValid`.
- Why: similarities and inversions generate the Möbius group; the Jacobian of each is a scalar times an orthogonal matrix, so stretches multiply pointwise and the divisor of the run depends only on the composite map (chain rule). Proof case by case in the source.
- Class B. Two true inversions merge only at Step Safety 1, because the merged curve term is the tight one (K5).
- Sources: [Liouville][Hart96][Kim17].

**K2. Adjacent all-axis Mirror Folds merge to the union of axes.** Derived (S54). Today only the all-axes pair is built (`canDropAfter`).
- Conditions: every strength x share exactly 0 or 1 on both steps; same group; not pinned.
- Why: with weight 1 the step is abs on an axis set; abs on A after abs on B is abs on the union; divisor 1. Fails for fractional weights, where the negative side maps to p(1 - 2t) and is not idempotent.
- Class A per step, but it rewrites one step's shares, so it belongs in the review. Seams change only on axes both steps fold at partial weight (excluded).

**K3. One-slot Möbius steps on a common axis.** Candidate (S15, S16, S21, S30, S40).
- What: the one-slot step is Möbius addition on the ball of radius R: with a = k n the shader's formula is term for term a (+) y of the Poincaré ball [Gyro]. Parallel axes: k' = (k1 + k2)/(1 + k1 k2), twists add. N passes: k' = tanh(N atanh k), twist N tau. A Rotate about the step's axis becomes Twist. Shift exactly 0 with a non-zero Twist is a Rotate. Rotate and Scale cross it with the radius restated; Move cannot (the step has no centre).
- Conditions: same R (>= 0.05 packer floor, before and after), both centred at the origin, parallel or antiparallel axes, combined |k| <= 0.95 (shader clamp), combined Twist wrapped to -180...180, Step Safety equal, not pinned.
- Why this route: converting the one-slot step to the general form is deliberately closed in the simplifier, because the general form is badly conditioned at small Shift (pole at R/k). The gyro form stays well conditioned for all k.
- Class C: point and stretch are exact, the curve term becomes the tight one (K5). Non-parallel axes give Rotate + Möbius (two for two, no gain) and need a derived gyration formula first; that part is unverified.
- Sources: [Gyro].

**K4. 4D Rotate as a general Möbius step.** Candidate, class C at best; not an "exactly equivalent" rule.
- What: with x = y - (c/s) n, c = cos(theta/2), s = sin(theta/2), the shader formula gives y' = -(c/s) n + (1/s^2) Mirror_n(x)/|x|^2. So: centre R cot(theta/2) n, inversion radius R/|s|, scale -1 with a half turn about n, move -R cot(theta/2) n. In code: `appendInversion(c, R/|s|, limited: false)` then `appendSimilarity(-1, halfTurn(n), 0)` (tau is 0, not -c: the checker corrected the researcher here).
- Conditions: sin(theta/2) != 0; centre and radius inside `isValid` (small angles put the pole far away and must be refused).
- Why it is not exact: `warpRotate4D` uses a scene heuristic for its safe step (remaining distance assumed at most |y'| + 1, `kRotate4DContent` = 12, a "clear" branch that drops far copies near the pole). The general step has none of that. The picture can differ near the pole in both directions and for unbounded scenes. A lone 4D Rotate (1 slot) becomes 2 slots, so it only pays when it fuses with neighbours.
- Related rejections: two 4D Rotates do not add as a full state update; Scale does not cross a 4D Rotate (margin term uses originDE).
- Sources: [Kim17] (isometric-sphere decomposition), [WikiMobius]. The algebra above is the checker's own derivation from the shader.

**K5. The exact safe step through a Möbius map (background law, already in the code).** Built as comments and behaviour in `warpMobius`, `warpMobiusGeneral`, `MobiusRun.appendInversion`.
- For any Möbius f with pole P, |f(x) - f(z)| = sqrt(lambda(x) lambda(z)) |x - z|, so the largest centred safe step for a distance d is d/(lambda + d/r), r = |x - P|. The one-slot curve |k|/(R|n + k y|) and the general step's 1/r are the same quantity.
- A chain accumulates C' = C + S c, which is valid but larger than the merged step's 1/r (triangle inequality r1 <= r + |P - P1|). So a merged step takes longer, still safe, steps than the chain. Survey measurement: chain/merged ratio median 1.04, 90th percentile 1.40, max 17.6, never below 1.
- Consequence for review wording: merges of true Möbius steps are "same shape; the merged step is the tightest safe step". Holds only at Step Safety 1 and without a clamped inversion.
- Sources: [Kim17] confirms the conformal factor and isometric sphere, not the two-point identity; [Ahlfors85] is the usual citation and was not opened. The identity stands on the derivation.

### 3.2 Closed form of repetition

**C1. Repeat group whose body is Rotate, Scale, Move: N passes are one step.** Built (`closedFormGroups`; kind `closedForm`; S38). repeatOutput mode, iterations > 1, every running member a fusion member. Class D: the group's passes vanish, so iteration colouring and seam depth change.

**C2. Repeat group with a general Möbius body.** Derived for integer N by N-fold composition; not built.
- Conditions: repeatOutput; every member a true Möbius step (Limit Stretch off, Step Safety 1) or similarity; result inside `MobiusRun` guards (32x bounds, `isValid`), which will refuse some bodies.
- Why: `MobiusRun.append` already composes two true inversions; composing N times in Double is exact in reals and independent of the map's class. Repeated squaring of a Vahlen matrix (R2) is the O(log N) version.
- Classification matters only for fractional powers: loxodromic maps are conjugate to x -> r T x, parabolic to T x + a, elliptic to T x one dimension up [Cao96][Kim17]. Checker's correction: there is a fourth case in 3D, non-boundary elliptic maps (no fixed point in space or at infinity; a 4D Rotate followed by a Rotate about the same axis is one), whose powers are rotations of the 3-sphere. `mobiusFixedPoints(of:)` returns nil for them, which is right.
- Class C + D (tight curve term, group passes gone).

**C3. [full chamber fold, Scale s, optional Move t in the chamber] x N = the fold once, then one similarity.** Derived (S19, S37, S60 and the research extension to a Move).
- Conditions: repeatOutput; fold at strength >= 1 and one of all-axis Mirror (chamber: all coordinates >= 0), Menger (x >= y >= z >= 0), full Offset Fold output, spherical Coxeter (test in the Source Angle frame), Plane Fold (needs s d + n.t >= d); s > 0, or s < 0 when the point reflection is in the fold's group (A3); a Move must satisfy the chamber inequalities (Menger: tx >= ty >= tz >= 0); only chamber-preserving Rotates in the body (for example 120 degrees about (1,1,1) for all-axis Mirror); s^N inside 1e-2...1e2.
- Why: the fold F is the identity on its closed chamber C; C is an intersection of half-spaces n_i.p >= 0, so p in C, t in C, s > 0 give s p + t in C. With A(p) = s p + t: F(A(F(p))) = A(F(p)), so (A F)^N = A^N F. A^N has scale s^N and offset t (s^N - 1)/(s - 1). Divisor s^N both sides.
- Not applicable to real kaleidoscopic IFS bodies: their offset is -Offset (Scale - 1), out of the chamber on purpose [FragMenger].
- Class D (passes vanish). Gain: 3N evaluations become 2.

**C4. Group whose body is idempotent: passes after the first do nothing.** Candidate (S11, S36, S60).
- Bodies: full Mirror (0/1 shares), Menger, Plane Fold, Hall-of-Mirrors Box Fold, Tiling, Shells with Offset 0, Scale/Spiral Repeat with phase 0, spherical Coxeter. Euclidean and hyperbolic Coxeter only where the pass cap is not hit.
- Keep it as a group with Repeat 1 rather than ungrouping (S43 lists what ungrouping changes). Class D; radial repeats are class B at their float seams.

**C5. Kaleidoscope group with N >= 3 passes equals 2 passes.** Candidate (S41). The Kaleidoscope is not idempotent (rejected list), but its second pass lands in a fixed region. Class D.

**C6. [Scale, Move] x N in +p0 mode.** Candidate (S39). Body only Scale and Move, s > 0; a Rotate breaks it. Target: one general Möbius step. Class B + D.

**C7. Deconstructed Mandelbox group = Mandelbox Step group.** Candidate (S42, S61). [Box Fold, Sphere Fold, Scale] x N in +p0 against one Mandelbox Step x N. Box Fold single, proportions (1,1,1), strength >= 1; Sphere Fold strength >= 1, maxR >= 0.05, minR <= 0.99 maxR; |s| >= 1e-3. Note the classic "+1" running derivative is an upper bound, not the true derivative [HvidMbox], so compare the actual recurrences before claiming class B.

**C8. A 1-pass repeatOutput group is its steps ungrouped.** Candidate (S43). Not when the body holds a Mandelbox Step, Mandelbulb Step or 4D Rotate unless the group is first in the stack (they read the group input). Seam depth budget changes.

**C9. Same-kind repeats in a row.** Candidate.
- Two Scale Repeats (S2): merge only when packed log factors are in an exact integer ratio (exact for 2 and 4, not 1.5 and 2.25); or drop the second when its phase is exactly 0 and s2 >= s1.
- Spiral Repeat pairs (S3), two Shells with Offset 0 (S7).
- Two Tilings (S4): rejected as stated. Corrected: drop the second only when it is dead on every axis; merge only per the verdict's stricter per-axis test. Mirror Cells has period 2s, so only even multiples absorb.
- All class B at seams.

### 3.3 Idempotence and dead steps

**I1. Full all-axis Mirror after full all-axis Mirror.** Built (`canDropAfter`; kind `repeated`). Class A; runs automatically.

**I2. Mirror Fold after a full Menger Fold, full Offset Fold or full all-axis Mirror.** Built (kind `absorbed`). The earlier fold leaves every coordinate >= 0, where |q| = q, so the Mirror returns its input at any strength and shares. Class A for the distance; its seams go.

**I3. Dead-step rule in general: a step that is the identity on the closed image of the step before it.** Derived as a proof shape; individual pairs are Candidates (S6, S24, S51).
- Proof shape: if g(x) = x and g's divisor factor is 1 on a set S containing image(h), then g after h equals h.
- The image must be the exact shape (orthant, wedge, chamber), including its boundary, in float as well as in reals. Sign folds are safe (abs of a non-negative float is the same float). Wedge, chamber and cell images are class B.
- Confirmed pairs: Kaleidoscope with 2, 3 or 4 segments, axis +Y, rotation 0, after a full Menger Fold (S20, S23, S52; bit-identical for 2 and 3, one ulp on the diagonal for 4); Vortex or origin-centred Pinch & Bulge after a repeat whose image misses their sphere; Sphere Fold with outer radius <= 1 after a radial repeat (seam lines go).
- Not valid: "after a Tiling the point is inside one cell" for plain Tiling, because round() sends p = s/2 to -s/2 and back, so the walls swap on a second pass. Compression Shells and Ripple are never dead: they charge a global divisor.

**I4. Later fold dead because the earlier fold's chamber lies inside its own.** Derived. F_W' after F_W equals F_W when W's chamber lies in W''s chamber: Menger Fold then Coxeter {4,3} at Source Angle 0 is dead as a Menger... no: the later one wins when the earlier is a subgroup fold (A1); the earlier one wins when its chamber is nested. Test each pair by enumeration (F5).

**I5. Mirror Cells flag is dead in front of a step that discards the sign.** Derived (fold case).
- Tiling at strength 1 with Mirror Cells, followed in the same group by a full Mirror covering every tiled axis, a full Menger Fold, or a full Offset Fold with zero offset on the tiled axes: clear the flag.
- Why: q_mirror = D q_plain with D a diagonal of +-1; the next step ignores D; both variants have divisor 1.
- Gain: one fmod, compare and select per sample. Class A for the point after the fold.
- The same fact certifies a plain Tiling in that position as seam-safe (T10).
- Formula case (Tiling last before an even formula): Candidate, needs Folding Limit >= 0 for Mandelbox and non-reversed limits for Kleinian (V3).
- Sources: [IQrep][hg_sdf].

### 3.4 Absorption

**A0. Move into a fold.** Built (S14, S55). Move then full all-axis Mirror = Offset Fold with offset t; Move then full Offset Fold with offset c = Offset Fold with c + t. t is offset x clamp(amount, 0, 1). Class B. Extension, Candidate: a full fold then an Offset Fold with c >= 0 per axis is that fold then a Move.

**A1. Orbit rule: a full group fold absorbs anything before it that only moves points within the group's orbits.** Derived (S17, S32, S53); one proof for many pairs.
- Theorem: for a reflection group the orbit of any point meets the closed chamber in exactly one point [Weyl]. Let F send p to that point. If h(p) is in the orbit of p for every p, then F(h(p)) = F(p).
- Absorbers (true chamber folds at strength >= 1): Mirror (strength x share = 1 on the folded axes), Menger Fold (group B3, order 48), Plane Fold, spherical Coxeter, Hall-of-Mirrors Box Fold, Mirror-Cells Tiling. Not: single Box Fold, Sphere Fold, Offset Fold with non-zero offset, Kaleidoscope (not a chamber fold), Euclidean and hyperbolic Coxeter (64/48-pass cap, so far points are not fully folded).
- Absorbed steps, adjacent, same pass, not pinned: a Rotate or reflection in the group; a full fold of a subgroup; conditional reflections in the group's own mirrors. Examples before Menger: Rotate by multiples of 90 degrees about X, Y, Z or 120 degrees about a (1,1,1) diagonal; Mirror with strength x share in {0,1}; full Plane Fold with distance 0 and an axis or (1,+-1,0)-type normal; Coxeter {4,3} at Source Angle 0; Kaleidoscope with 2 or 4 segments about a coordinate axis with rotation a multiple of 45 degrees (the 45-degree condition applies to 2 segments as well; axis exactly +-X, +Y or +-Z, since -Y is nudged on the CPU). Before spherical Coxeter {p,q} at Source Angle 0: Rotate about Z by multiples of 360/p.
- Fails at partial strength: mix(h(p), F(p), t) != mix(p, F(p), t).
- A Rotate packs cos and sin as floats (sinf(pi) = -8.7e-8), so "90 degrees" is a tolerance match and the rewrite is class B. Scale by -1 is class A. Removing a fold removes its seams (class D). This is the natural home of "only when these numbers align" hints.
- Mirror before Kaleidoscope (+Y, rotation 0): only the Z share always, the X share only for 2, 6, 10, 14 segments.
- Sources: [Weyl][Coxeter][Reflection][Hvid3][Mb2-abs_sym3]. Coxeter orientation claims were recomputed from `coxeterMirrors` by the checker: {4,3} packs to (1,0,0), (-0.7071, 0.7071, 0), (0, -0.7071, 0.7071); {3,4} and {3,3} are tilted and do not qualify.

**A2. Hall-of-Mirrors Box Fold and Mirror-Cells Tiling are one family.** Derived (S5, corrected).
- Hall with limit L equals Mirror-Cells Tiling with edge 2L, at any common strength (both are mix(p, q, t) with the same q), divisor 1. Checked to 1e-14.
- A single Box Fold with limit (2k+1)L directly before either is absorbed (its walls are mirrors of the group). The reverse fails: the single Box Fold is not idempotent.
- Conditions: Tiling repeats every axis the Box Fold folds; edge = 2L >= 0.05 on every axis (Box Fold limit floor 0.01, Tiling edge floor 0.05, off below proportion 0.05).
- Class D: `foldSeamBoundary` in Color.h has a Box Fold case and no Tiling case, so swapping kinds or dropping the Hall step removes seam glow.
- A Mirror Fold is not in this group (its mirror is at 0; Hall mirrors are at odd multiples of L).
- Sources: [IQrep][HvidMbox][Mb2-boxfold][WikiMandelbox].

**A3. Negative Scale before a fold: the sign can be dropped when the point reflection is in the fold's group.** Derived.
- "Scale(-s), full fold" = "fold, Scale(|s|)" for all-axis Mirror, Menger, spherical Coxeter {3,4}, {4,3}, {3,5}, {5,3}, and {2,m}/{m,2} with m even. Not for {3,3}, m odd, a Mirror that leaves an axis unfolded, a single Plane Fold, Kaleidoscope, Euclidean or hyperbolic Coxeter.
- One direction only: Scale before the fold. Fold then Scale(-s) gives -s F(p), which nothing absorbs.
- Why: the longest element of a finite Coxeter group is -1 except for A_n (n >= 2), D_n odd, E6, I2(p) with p odd [Longest]; then A1 applies. Confirmed by orbit enumeration on the packed mirrors.
- Where: `restated(_:crossedBy:outward:)`, where Mirror and Menger return nil for s < 0 today. Saves no step itself; unblocks moves-past and fusion. The `positiveScale` hint already covers the user-edit route.

**A4. Similarity absorbed by the repeat after it.** Candidate.
- Scale c > 0 directly before a full-strength Scale Repeat: restate Zoom Phase to frac(phi - log_s c) (S1). Scale after a Scale Repeat is not absorbed.
- Move by whole cells directly before a full-strength Tiling (even multiples with Mirror Cells; zero on unrepeated axes), measured against the packed edge (S8, S18).
- Rotate about the ring axis by a whole number of cells before Ring Wrap: compare the packed ring axis; Copies >= 2 (S8, corrected).
- Class B at seams.

**A5. Rotate about Z absorbed into the Mandelbulb's Polar Rotation.** Candidate (S49). Axis exactly +-Z, formula rotation identity, not Julia. Class D.

**A6. Last Scale or Rotate before a construction primitive absorbed into its size or rotation.** Candidate (S50). s > 0 (s < 0 only for point-symmetric primitives), rescaled size inside slider ranges.

### 3.5 Commutation (moves past)

**M0. Scale past Mirror, Menger, Offset, Plane and Box folds.** Built (`restated`, kind `movesPast`; S13 in part). Mirror and Menger unchanged (s > 0); Offset Fold c/s (s > 0); Plane Fold d/s (s > 0); Box Fold L/|s| either sign, limits above the 0.01 floor before and after. Offered only when a lone Scale then meets a combinable step. Class B.

**M1. Any Rotate, Move or Scale past a Plane Fold.** Derived (S12; fold-algebra research, checker re-substituted into `warpPlaneFold`). Highest-value unbuilt rule.
- Identities, at any intensity 0...1:
  - PF_{n,d}(R p) = R PF_{R^-1 n, d}(p)
  - PF_{n,d}(p + m) = PF_{n, d - n.m}(p) + m
  - PF_{n,d}(s p) = s PF_{n, d/s}(p) for s > 0; s PF_{-n, d/|s|}(p) for s < 0 (the strict test maps to the same strict test)
- Why: dot(n, R p) = dot(R^-1 n, p); the correction term is linear. The fold's divisor is 1 on both sides.
- Conditions: restated normal passes `warpAxisNorm` (guard a zero axis); Move's applied offset is axis x clamp(strength, 0, 1); fold not pinned; same group.
- Gain: Rotate, Plane Fold, Rotate back = one Plane Fold (3 steps to 1); lets similarity runs on both sides meet and fuse. Kaleidoscopic IFS recipes are rotate / folds / scale / rotate [Hvid3][Hvid2][FragOcta].
- Seams: |dot(p,n) - d| over the running divisor is covariant, so seam glow does not move. Class B.
- The sources name the building blocks only; the identities are our algebra.

**M2. Scale past Sphere Fold by restating both radii.** Derived (S63 in part).
- SF_{m,M}(s p) = s SF_{m/|s|, M/|s|}(p), either sign, any strength, same divisor factor. From the shader: factor M^2/max(|p|^2, m^2) inside M, and both the test and the factor are homogeneous.
- Conditions: restated radii clear the packer floors (minR >= 0.01, maxR >= minR + 0.01, shader floor 1e-6 on minR^2) before and after; not pinned. Seams are covariant (traced in Color.h).
- Tube Fold: same radial form expected; not derived from `warpCircle`. Unverified.
- Mandelbox Step cannot be crossed: it adds the stack origin each pass.
- Sources: [HvidMbox][Mb2-sphfold][Mb2-mandelbox].

**M3. Which rotations cross fixed-mirror folds.** Derived as a law, Candidate per pair. For an isometry A and a fold F with group G and chamber C, A F A^-1 is the fold for A G A^-1 and A C. A fixed-mirror step can represent the result only when A preserves G and C (commutes) or A is in G (absorbed, A1). Full all-axis Mirror: 180 degrees about a coordinate axis is absorbed; 120 degrees about (1,1,1) commutes when all three shares are equal; 90 degrees leaves an axis swap, which has no step, so it cannot move past. A generic Rotate never crosses abs. Kaleidoscope crossing by rotating its axis is possible in principle but switches to the atan2 path; not worthwhile.

**M4. Similarity past other parametrised steps.** Candidate, class B.
- Pinch & Bulge in a Rotate/Scale/Move run (S26): centre c/s with the sign of s, radius R/|s| >= 0.05.
- Ripple in a run (S27): frequency |s| f >= 0.01 before and after, phase wrapped.
- Rotate and Scale, not Move, past Twist, Bend, Vortex (S28): accumulated Move at the step exactly zero; Twist restates strength S|s| and toggles Reverse for s < 0; Bend flips its axis; keep Bend out of repeat groups (contraction sensitivity noted in the shader).
- Rotate, Scale, Move past repeats (S9): Shells, Compression Shells, Tiling with restated values; same group; packed edges above floors.
- Sandwich forms (S56): Rotate about Y, Coxeter, Rotate back = Coxeter with Source Angle shifted (verify the UI sign); Move, fold, opposite Move.
- Scale s > 0 or Sphere Fold past a full origin-centred cone fold (S63): spherical Coxeter only.

### 3.6 Value cases

**V0. Identity values.** Built (`isIdentity`, kind `doesNothing`): Scale 1, zero-angle Rotate/Vortex/Pinch/4D Rotate, identity general Möbius, one-slot Möbius with Shift 0 and Twist 0, Julia Step below 0.5, strength <= 0 elsewhere. Spiral and Helical Repeat are never identities (copies still repeat). Missed today, Candidate (S25, S10): Move with offset (0,0,0) at any amount; Mirror with all shares 0; Tiling with every cell off (mirror the packer's test exactly; not in +p0 groups).

**V1. Values that make a step a cheaper kind.** Candidate (S31, S57, S10). Spiral Repeat with Turn 0 = Scale Repeat at strength 1 (saves sincos and a Rodrigues rotation); Helical Repeat with Turn 0 and Orbit Radius 0 = Tiling on Y (rise within 0.2...6.0, Mirror Cells off); Offset Fold with zero offset = all-axis Mirror; Kaleidoscope with 2 segments, +Y, rotation 0 = Mirror (1,0,1), seams change; one-slot Möbius with Shift 0 = Rotate (K3).

**V2. Fold runs that equal one group fold.** Derived for Menger; guard for the rest.
- Mirror (all axes), Plane Fold (1,-1,0), Plane Fold (1,0,-1), Plane Fold (0,1,-1), all full, distance 0 = one Menger Fold (S58). The order x/y, x/z, y/z sorts; x/y, y/z, x/z does not (input (1,2,3) ends as (2,3,1)). Check a proposed order on the 6 orderings. Class B (0.7071 normals against min/max). Seam distance matches (traced). [FragMenger][Mb2-menger]
- Coxeter {4,3} at Source Angle 0 is abs plus ascending sort: Menger followed by an x/z swap, not Menger. {3,4} is not a coordinate sort.
- **Counting guard (proof):** each conditional reflection keeps a half-space, so k folds leave an image of measure at least 2^-k; a chamber has measure 1/|G|; so k >= log2 |G|. Any "run of Plane Folds equals Menger/Coxeter" proposal must send one point per chamber of the target group to the target chamber.
- Rejected by this guard: the three Sierpinski folds (1,1,0), (1,0,1), (0,1,1) leave 6 images of 24 however often repeated, so they are not Coxeter {3,3}; Octahedron.frag's four folds leave 4 of 24; Dodecahedron.frag's leave 6 of 120; Icosahedron.frag's prefold leaves 4. [FragTetra][FragOcta][FragDodeca][FragIcosa]

**V3. Last step before a formula that has the step's symmetry.** Candidate; class D (the point handed to the formula differs by a symmetry, so orbit colour can change). The survey's false-friend list rejected these as point-map identities; under the colour-may-change standard they are admissible. The simplifier does not see formula parameters today, so these suit the potential-hint indicator.
- Mirror before abs-first formulas: Menger, Octahedron, Menger Sphere (S45); Menger Fold or Coxeter {4,3} before cube-symmetric formulas (S46).
- Built-in Mandelbox (S47, extended): invariant under all 48 signed axis permutations, so any full Mirror, Menger Fold, Coxeter {4,3} at angle 0, Kaleidoscope 2 or 4 about a coordinate axis (rotation a multiple of 45 degrees), Rotate by 90 degrees about an axis, or Scale -1 as the last step is dead. **Only with Folding Limit >= 0**: the fold is written min(max(p,-L),L)*2 - p and a negative limit collapses it to 2L - p, which is not odd. The symmetry statement is our derivation; no source states it. [HvidMbox][Coxeter]
- Mandelbulb (S48 corrected, S49): for integer power n, Rotate about Z by multiples of 360/(n-1); Kaleidoscope about Z whose segment count divides n-1 and whose wedge centre sits on a bulb mirror plane (azimuth (k pi - polarRot)/(n-1)); Mirror on Z in the default latitude form for any n, in the cosine form only for odd n. Not Julia unless the constant is on the Z axis (and zero in z for the Z mirror); formula rotation identity. No opened source states the 3D symmetry ([WikiMandelbulb] gives the formula, [Bourke] the 2D analogue); needs a line-by-line proof before building.
- Kleinian: X and/or Y mirror when mins = -maxs **and maxs >= 0** (scenes reverse the limits on purpose, and then the fold is not odd); X/Y swap when the limits are equal; never Z. Theli variant: c_i = 0 and offset_i = 0 on the mirrored axis; only partly read. [Mb2-pk]
- Spiral or Helical turn that is a symmetry of what follows degenerates to Scale Repeat (plus a constant Rotate by phase x turn) or Tiling on Y (Orbit Radius 0). Valid for solids of revolution and for the formula symmetries above. **Rejected:** the Kaleidoscope version ("turn a multiple of 720/N"). The Kaleidoscope takes |angle| first and is not rotation-invariant; it holds only for N = 2 mod 4 with a 180-degree turn, or when the content after the Kaleidoscope is mirror-symmetric about the wedge centre.

**V4. Kaleidoscope seeing part of a turn.** Candidate (S59). A second Kaleidoscope with M <= N segments after one with N on the same axis and rotation; the 5...12-segment Plane Fold equivalence. Seams change.

**V5. Mirror touching a group boundary.** Rejected as stated (S44). Corrected, Candidate: all cases need repeatOutput; after-group drop is class A; before-group only when the body has no Mandelbox Step, Mandelbulb Step or 4D Rotate.

### 3.7 Cost-only

**X1. Cost model for ranking proposals.** Derived (design fact; S33 in part). Fewer steps is the wrong cost:
- a general Möbius step is one step but two GPU slots (`packedMobiusGeneral`), so two cheap steps to one Möbius saves no slots;
- when the baked warp mask names exactly one kind, `warpOpType` is a constant and the dispatch switch folds away; a collapse that introduces a second kind loses that (recorded: removing mask or literal specialisation made single scenes 2.2x slower, and one 14% faster);
- introducing a Möbius step into a stack that had none adds the curve term and the special divisor branches to every sample;
- every rewrite changes the structural key, so it costs a pipeline compile and a bake-judge trial (0.75 s settle plus compile, `Context/SPECIALIZATION_FINDINGS.md`).
Rank by (GPU slots x group passes, single-kind mask kept, per-kind cost) and let the review's preview give the measured answer. The preview should be explicit, not continuous. [AppleSpec] says specialising is expensive; it does not state dead-branch elimination, which rests on the shader comment and the repo's own numbers.

**X2. A skipped step still keeps its kind in the type mask.** Candidate (S33). Disabling a step that `isSkipped` reports can drop a mask bit. Not for +p0 groups or music-driven steps. Gain unmeasured.

**X3. Shorter exact fold programs for spherical Coxeter.** Derived (enumeration); shader change, not a review rewrite.
- 5 reflections for {3,3}, 6 for {3,4} and {4,3}, 8 for {3,5} and {5,3}, against 9, 9, 15 today. Same output point, divisor 1. Lower bound ceil(log2 |G|) = 5, 6, 7; search found no 7-fold icosahedral program among the group's own mirrors.
- {4,3} at Source Angle 0 specifically: abs plus an ascending min/max sort (S62).
- Normals must be derived in closed form, not pasted as decimals. The sequences are our own exhaustive computation; no published minimal counts were found. Gain unmeasured; the op carries only p1, p2, axisX, axisY, so extra normals must be baked.
- Sources for the program style: [Mb2-menger][FragIcosa][FragDodeca].

**X4. Closed-form Euclidean Coxeter for {4,4} and {4,3,4}.** Derived (numeric agreement to 1e-13 inside 20 units); shader branch offered through the review because it changes the far field.
- u = |p - 2a round(p/(2a))| per repeating axis, then ascending sort (two axes for {4,4}, three for {4,3,4}); replaces a 64-pass loop. [hg_sdf] ships the 2D form as pModGrid2.
- The loop and the closed form first disagree at about 64 cells from the origin (pass cap). The truncated loop is still continuous and 1-Lipschitz, so today's far field is safe, just not fully folded.
- Only p = q = 4. {4,4} has no rewrite to existing steps (nothing sorts two axes only). {4,3,4} = Mirror-Cells Tiling (cell 2a) + Menger Fold only when what follows is symmetric under swapping x and z. {3,6}/{6,3}: not derived. The affine uniqueness theorem was not confirmed in an opened source.

**X5. Kaleidoscope after a full Menger Fold with 5 or more segments needs at most 2 reflections.** Candidate (S34). Bit-identical for 5...9; real-equal for 10...16.

**X6. Rejected as rules:** a step confined to a region the samples never reach (S35; informational hint at most); a new one-step kind for Rotate + Scale + Move (S22; a similarity needs 7 numbers and the op carries 6 floats; the non-inverting general Möbius already serves); "collapsing cheap folds into one Coxeter step is cheaper" (step count is not cost).

### 3.8 Rejected identities (false in this shader)

Do not re-propose these without a new argument. Reasons are from the survey's evidence and the checks above.

| Claim | Why it fails here |
|---|---|
| Two Twists (or Vortices) on one axis add; Twist then Reverse Twist is nothing; two Bends add (S29) | True for the point, false for the divisor: each step multiplies by sigma(x) = (x + sqrt(x^2+4))/2, and the product is not the bound of the sum. At most a class C rewrite needing its own valid-bound proof |
| Kaleidoscope applied twice equals once; Kaleidoscope is the dihedral group fold | It takes |angle| first and lands in a double-width wedge; a second pass mirrors half of it |
| Rotate by 360/N or 720/N about the axis is absorbed by an N-segment Kaleidoscope | Even in the angle but not rotation-invariant |
| Box Fold twice equals once; N passes equal Hall of Mirrors | A single fold reflects once: 3.5L goes to -1.5L then -0.5L. Equal only inside |x| <= (2N+1)L |
| Sphere Fold, Tube Fold, Offset Fold are idempotent | Inner core is a magnification; Offset Fold has no fixed region when c != 0 |
| Two Sphere Inversions with one centre cancel or make a Scale; inversion twice is the identity | Factor clamped to 0.05...20, r^2 floored at 1e-6 |
| Two 4D Rotates add; N passes are one; Scale crosses 4D Rotate | Divisor is not a pure stretch (reach margin, originDE) |
| Negative Scale passes folds like a positive one | abs(s p) = |s| abs(p); see A3 for the correct rule |
| Any absorption rule at partial strength | mix(p, F(p), t) keeps the unabsorbed p |
| Move commutes past Tiling or any repeat; Move crosses Twist, Bend, Vortex | No centre operand to restate |
| Fusing across a group boundary or inside a +p0 group | Steps inside run N times; recurrence adds the input each pass |
| Shells or Scale Repeat always idempotent | Only with Offset 0 / phase 0 |
| Compression Shells or Ripple dead where the point map is the identity | Global divisor 1 + strength, 1 + strength x freq everywhere |
| Julia Step(n) x N = Julia Step(nN) | Point is identical, divisor is not |
| Mandelbox Step group over a sphere = built-in Mandelbox; Mandelbulb Step group = built-in Mandelbulb; kIFS group = Menger/Octahedron formula | Different terminal constants, derivative bias and distance accumulation |
| Trailing Scale absorbed into a formula's own scale | No built-in formula is homogeneous |
| Twist or Vortex before a Sphere primitive is dead | Divisor above 1 remains |
| Spherical Inversion space mode is a leading inversion step | It is not a point map |
| Vortex at 360 degrees is the identity; Kaleidoscope with 1 segment is the identity; tilted Kaleidoscope 2 is a Mirror; Ripple at zero frequency is a Move | See survey evidence: only the centre turns; packer clamps to 2 segments; alignment fixes the quadrant; frequency floors at 0.01 |
| Plane Fold with normal -X is a Mirror on X; two Plane Folds make a rotation | It yields -|x|; these are conditional reflections |
| Three Sierpinski Plane Folds are Coxeter {3,3}; Coxeter {3,4} is a Menger Fold | Counting guard (V2) |
| Rotate 180 degrees is byte-identical to a sign flip | sinf(pi) = -8.7e-8 |
| Removing a redundant fold never changes the picture | Glowing Fold Seams and Iterations colouring read the step list |

### 3.9 Tracing acceleration

These are about the march, not the stack. None is a review rule. Several are correctness findings that every "same divisor" claim depends on.

**T1. Acceptance tests for a divisor.** Derived.
- Sufficient (path length): a step s from p along w is safe if the integral over [0, s] of |J_T(p + u w) w| du <= d. A divisor constant on the step ball satisfies it (Rotate, Move, Scale, isometric folds).
- Exact criterion (chord): no q within the step has |T(q) - T(p)| >= d. A chord can be shorter than the path, so a pointwise divisor that fails the path test is "unproven", not "unsafe".
- Sources: [Hart96] (composition bound, twist not Lipschitz on all of space), [Seyb19] (global constants force small steps).

**T2. Sphere Inversion (kind 5) carries a 1/r curve term.** Built 2026-12-24 (`transformRadialWarpOp`; the Limit Stretch branch of `warpMobiusGeneral` has the same term, so K1 keeps "same divisor").
- Was: the step divided by the stretch at p only, B = mix(1, factor, t). The stretch grows toward the centre, so an inward step could pass a surface. Now: step = d/(B + d/r), with r the distance to the centre.
- Proof: in the comment above `transformRadialWarpOp`. It uses only that the clamped factor f(r) is non-increasing and r^2 f(r) is non-decreasing, so it covers all three clamp zones and any strength.
- No term is added where the factor is at its cap of 20, the largest stretch anywhere. The outer clamp zone does need it: a step inward leaves that zone.
- Measured on the GPU (`InversionStepSafetyTests`), largest step as a multiple of the true gap: 16.3 at strength 1, 3.7 at 0.7, 1.9 at 0.3, 18.8 off centre with radius 1.6. After the fix, at most 1.0000002 in every stack tested.
- Shape unchanged; steps are shorter, so GPU time and step-count effects (glow) can change. Frame time not measured.
- Not carried: `foldSeamDistance` and the divisor-only walk drop the curve term. Check there before using either for marching.

**T3. Twist, Bend, Vortex, Pinch & Bulge use a pointwise stretch.** Twist: unproven, no counterexample (30M-pair chord search, worst ratio 1.0000 as the lever goes to 0). A provable fallback exists: step = d/(sigma0 + k d), k = 1.5 strength, composing as curve += deScale k. Recommended: try to prove the chord inequality for the existing rule and record it; do not shorten steps to buy a proof that may not be needed. Bend, Vortex, Pinch: not derived; run the same search first. Ring Wrap already uses a non-pointwise bound.

**T4. Second-order step 2d/(S + sqrt(S^2 + 4 C d)).** Rejected for now. The algebra is right, but `SpaceTransform.curve` stores C in distance form (C += S_before k) and the quadratic needs it per unit of world step; feeding the existing curve in is unsafe when S_before x S_after > 2. A second accumulator and a sqrt per sample for a few percent. [AZ23] reports gains on density blobs only.

**T5. Ball-local bound for Ripple.** Candidate. Divide by 1 + c max(Cmax, 0), Cmax the largest cosine over a phase window of freq x d / S_after (S_after = divisor of the steps after Ripple; checker's correction), instead of the global 1 + strength x freq. Needs d inside the divisor, so it lives in `warpedDistance`. Gain unmeasured. Compression Shells version not derived. Technique from segment tracing: [ParisCode] read; the paper [Galin20] was not.

**T6. Directional divisor |J w|.** Rejected (parked). Valid for hit-finding on one ray, but the step is no longer an empty sphere, which breaks cone marching, the March Guide band, glow, AO, soft shadows and the overlap test. [ParisCode][Zanni23]

**T7. Over-relaxation.** Built (`relaxedStepUpdate`, `smartStepUpdate`). Proven part: if consecutive empty spheres overlap (h0 + h1 >= t1 - t0), nothing was skipped. Depends on h being a true empty-sphere radius, so T2 voids it for inversion stacks, and it is meaningless across a cell wall. Log-DE cap 1.1 is a heuristic. Slope-based refinements (Bálint & Valasek 2018, Bán & Valasek 2023) are unverified: the papers were not read. Secondary confirmation only: [Barbier25][ParisCode].

**T8. Convex primitives: plane-distance step and instant miss.** Candidate, narrow. For an exact SDF of a convex set under a similarity-only stack, step = f/(-w.grad f), and w.grad f >= 0 means no hit. Only the miss test is free; the longer step is ray-only and breaks the same consumers as T6. Hart reports 31% from convexity alone. [Hart96, Theorem 4, Corollary 4.1]

**T9. Bounding-volume lower bound inside the distance function.** Candidate; blocked on proven per-formula bounding radii. If the surface lies in a ball B, return dist(x, B) for points outside B by more than a margin (above hit threshold and glow floor). Works after folds and repeats, unlike the ray-level skip. Does not apply when the formula is built from stack steps. Step counts change. Valid by Hart's ordering argument [Hart96]; [IQbound] shows the skip-contents variant and reports 8x on one character scene.

**T10. Seam types and the cell-wall gap.** Derived classification; real gap confirmed.
- Continuous (safe at any strength, since a blend of two 1-Lipschitz maps is 1-Lipschitz): Mirror-Cells Tiling, Hall Box Fold, Shells with Offset 0, Kaleidoscope, Mirror, Menger, Coxeter (including capped Euclidean and hyperbolic loops, which stay continuous).
- Sawtooth cuts: plain Tiling, Scale Repeat, Spiral Repeat, Helical Repeat, the angular fold in Ring Wrap. A sawtooth repeat keeps a valid bound exactly when the following field takes equal values on opposite cell walls; mirror symmetry is the easy sufficient case. For Scale Repeat the condition is f(s u) = s f(u) on the unit sphere. No divisor repairs a seam.
- Gap: the only wall clamp is `nextRepeatCrossing`/`advanceMarch`, enabled only when Scale or Spiral Repeat is the first step with no sphere projection in front. Unmirrored Tiling, Helical Repeat and Ring Wrap's cells have none. A Tiling clamp is cheap when Tiling is first or follows only similarities.
- Rules: no rewrite may move content relative to a sawtooth seam; Mirror Cells on and off are not interchangeable (except I5); a rule that moves a repeat out of slot 0 loses the clamp.
- A mirrored Scale Repeat (alternate octaves inverted) is a possible new step, never a simplification; its divisor varies inside an octave and needs its own safe-step derivation.
- Limited repetition, if ever added: clamp the cell index, do not clip with a box. Only rules acting after the step carry over.
- Sources: [IQrep][IQdist][Hart96][osar][hg_sdf].

**T11. Lipschitz pruning of conditional steps.** Rejected as a review rule; possible per-frame specialisation. One centre sample decides a fold's branch for a ball when |c(p)| > L R, but march samples (shadows, AO, normals) leave the visible region, and L inherits T2. The paper's gains (up to 629x) are for scenes with thousands of CSG nodes. [Barbier25]

**T12. Cone prepass and March Guide.** Built. Recorded dependency: both need every accepted sample to clear a sphere of the reported radius with no cell wall inside it. Sphere Inversion meets it since T2 was built; it still fails for unmirrored Tiling/Helical/Ring Wrap walls (T10); Twist showed no violation. A rewrite keeps them valid when both sides have ball-valid divisors. External attribution unverified (Fulcrum slides unreadable).

**T13. Direction-aware step through a leading Möbius step.** Candidate, low priority. The empty ball pulls back through a Möbius map to a ball-like region; step to where the ray leaves it. Gain is unbounded away from the pole, none toward it; unmeasured. Needs the ray direction in `warpedDistance` and a specialised march path. [Seyb19] is related work only.

**T14. Koebe and the log distance estimate (background).** 0.5 r ln(r)/dr is b/4 of the 2D exterior estimate; it is a lower bound only in the limit of small potential and overestimates farther out (for c = 0, beyond r of about 4.9). No theorem covers the triplex Mandelbulb. This is why the 1.1 cap and 0.25 hit scale exist; it does not justify raising them. No 3D analogue helps: conformal maps in 3D are Möbius and their distortion is known exactly. [WikiPlot][HvidBulb][Koebe][IQde]

**T15. Non-linear sphere tracing.** Rejected. Needs a foldover-free forward deformation and an ODE integrator; Threshold applies the inverse map directly and is dominated by folds. [Seyb19]

**T16. Push a leading similarity into the ray.** Candidate, low value. S(o + t d) = S(o) + (s t) R d, so a leading Rotate/Move/Scale could be applied once per pixel. Needs |s| >= 1e-3, sign handling, and every world-space consumer remapped (hit epsilon, view distance, shadows, AO, glow, fog, primitives, bubble, hand field, stackOrigin). Saves one cheap step that usually fuses anyway. Our own derivation.

**T17. Per-tile pruning of the scene union (Fidget/MPR).** Rejected for the stack (no min/max to prune in a chain of folds; intervals widen through stacked transforms). Possible for the union of fractal, primitives, bubble and hand field, but the Lipschitz premise is unproven for the fractal term. [Fidget][KeeterGrad]

### 3.10 Representation and compile-time ideas

**R1. Rule table with machine-checkable obligations.** Candidate (process). Each rule as pattern + precondition + replacement + obligation, the obligation being equality of the full state update. Machine-checked where operators are piecewise polynomial (isometries, similarities, sign folds, constant-angle rotations carried as (c, s) with c^2 + s^2 = 1); hand-proved with a recorded derivation elsewhere (sincos of the point, atan2, round, powers are outside what a real-arithmetic solver decides). Motivation: Alive found 8 wrong rules in 334 ported LLVM peepholes; Halide's audit found 4 incorrect and 8 possibly non-terminating rules. [Alive][Halide]. The two primary PDFs were not opened.

**R2. Vahlen (Clifford) matrices as a second composition algebra, CPU only.** Candidate (test oracle). x -> (a x + b)(c x + d)^-1 with quaternion entries; composition is a 2x2 product; quotient by +-I is the orientation-preserving Möbius group. The star in the conditions is reversion, not quaternion conjugation. Cannot replace `MobiusRun` (clamped inversion is outside the group; negative scale needs a flag; packing guards remain). Use as an independent implementation in tests and for repeated squaring (C2). Comparison is a tolerance check, not a proof. [Cao96][Kim17]; [Krausshar19] read by the researcher only.

**R3. 5x5 null-vector (O(4,1)) matrices as a test oracle.** Candidate. Lift x to n_o + x + (|x|^2/2) n_inf; every Möbius map, including mirror images (determinant -1), is a matrix preserving the (4,1) form; the stretch is 1/|w| for the read-back weight w. Compare normalised matrices. Not a shader form (cancellation in Float32, 25 multiplies). This is the correct divisor oracle. [CGA][WikiMobius]

**R4. Canonical form of the general step.** Candidate. The map depends on scale and radius only through s R^2 (11 map numbers for a 10-parameter group; Step Safety is not a map parameter; the sign of Q is a discrete ambiguity already fixed by real part >= 0). Normalising |s| = 1 in `MobiusRun.value` gives stable review output and Hashable equality. It changes rounding, so it is a re-bake. The "inverse pair" rule already exists (concentric case in `appendInversion`). [Kim17]

**R5. Rotor logarithm: an Amount for the general step and fractional powers.** Candidate feature, not a rule. Orientation-preserving maps only (a negative-scale step has no path to the identity); the rotor's sign and branch make fractional powers a chosen convention; the R(4,1) logarithm needs its own derivation. Integer powers do not need it. [DKR22]; [DV11] abstract only.

**R6. Rejected: Poincaré-extension divisor oracle.** The height of (p, 1) under the extended map is 1/(|p|^2 + 1) for the unit inversion, not the stretch 1/|p|^2. Only the limit h -> 0 gives the stretch. Use R3.

**R7. Hyperbolic Coxeter stretch in closed form.** Derived; test oracle only. The loop's product of stretches equals (|q_end|^2 - S^2)/(|p|^2 - S^2), with S^2 = axisX^2 - axisY^2 from the packed mirror, on both sides of the ball and for capped loops (it telescopes: |q|^2 - S^2 = k (|p|^2 - S^2) per inversion, using c^2 = r^2 + S^2). Checked to 2.4e-12. Do not put it in the shader: it cancels badly near |p| = S where the product does not, and the main path already gets point and stretch from one fold call. A hyperboloid rewrite [KnightyHyp] is a shader experiment at most.

**R8. Chamber enumeration as the proof harness.** Derived; test not yet rewritten. For a finite reflection group the path through a fixed fold program depends only on the starting chamber, so one interior point per group element (24, 48, 120, 4m) is a complete proof. Confirms `coxeterSphericalPasses`: 3 for {3,3}, {3,4}, {4,3}; 5 for {3,5}, {5,3}; ceil(m/2) for {2,m}. {3,3} needs 3, not the lower bound 2 (the longest element is not the square of a Coxeter element in S4). Rewrite `ThresholdTests/Transforms/CoxeterFoldPassTests.swift` to build the orbit and assert the count and "not one fewer". This harness also proves A1, A3, V2, X3. [Weyl][Longest][FragFoldCut]

**R9. Search instead of adjacent-only rewriting.** Candidate. The contract "order-preserving, adjacent-only" cannot find a collapse that needs a step moved first. A capped breadth-first search over rewritten stacks is enough for 8 slots. Requirements: carry symbolic derivations or canonicalised parameters (each conjugation rounds, so a float-keyed visited set never closes); prefer the shortest derivation; return the best stack found at the cap. Count hits over bundled scenes before building. [egg][Szalinski]

**R10. Termination and order-independence.** Candidate (do before adding more moves-past rules). Orient every commutation one way; measure = (running steps, GPU slots, per-kind cost, inversions of a fixed kind order), steps first because a general Möbius is one step but two slots; prove joinability of each rule overlap for all parameters satisfying both preconditions; when two proposals claim the same step, show both. [KB]

**R11. Derivations returned with the result, replayed by a checker.** Candidate. `StepReview` gains the list of rule applications; a small checker that shares no code with the search re-evaluates each precondition and recomputes replacement parameters. It proves rule application, not rule truth or float equality. Gives the review its explanation text (needs fr-CA). [Flatt22]

**R12. Fingerprint enumeration to refute false identities.** Candidate (offline script). Enumerate short step sequences over a parameter grid, compare (point, divisor) vectors. A mismatch larger than the rounding bound, confirmed on the shader, is a disproof with a concrete counterexample; agreement proves nothing. [Ruler]

**R13. Interval or affine arithmetic as an offline proof engine.** Candidate. Proves statements over a whole box of points and parameters for the CPU twin of a formula (not for the Metal float code). Cost: an interval twin per shader function, case splits for floor/round/clamp. Start with rules whose preconditions are inequalities over slider ranges, and with formula bounding radii (T9). Not a runtime marcher (2.4x to 4.7x per evaluation). [SJ22]; [KeeterMPR] landing page only.

### 3.11 Survey cross-reference

S numbers follow the journal's order (repeats 1-11, isometries and conformal 12-22, distortions and values 23-35, groups and formula 36-50, folds 51-63). "Holds" is the challenger's verdict.

| S | Candidate | Holds | Status | Entry |
|---|---|---|---|---|
| 1 | Scale before Scale Repeat | yes | Candidate | A4 |
| 2 | Two Scale Repeats | yes | Candidate | C9 |
| 3 | Spiral Repeat family | yes | Candidate | C9, V1 |
| 4 | Two Tilings | no | Rejected as stated; corrected Candidate | C9 |
| 5 | Mirror-Cells Tiling = Hall Box Fold | no (seams, floors) | Derived with corrections | A2 |
| 6 | Step dead on the repeat's image | yes | Candidate | I3 |
| 7 | Two Shells, Offset 0 | yes | Candidate | C9 |
| 8 | Similarity that is a symmetry of the next repeat | no | Rejected as stated; corrected Candidate | A4 |
| 9 | Similarity past a repeat | yes | Candidate | M4 |
| 10 | Degenerate repeat values | yes | Candidate | V0, V1 |
| 11 | Group of one idempotent repeat | yes | Candidate | C4 |
| 12 | Plane Fold in a similarity run | yes | Derived | M1 |
| 13 | Similarities past other steps | yes | Built in part; rest Candidate | M0, M4 |
| 14 | Move before Offset Fold or full Mirror | yes | Built | A0 |
| 15 | Rotate about the Möbius axis | yes | Candidate | K3 |
| 16 | Rotate, Scale beside one-slot Möbius | yes | Candidate | K3 |
| 17 | Rotate in the fold's group before the fold | yes | Derived | A1 |
| 18 | Lattice Move before Tiling | yes | Candidate | A4 |
| 19 | [fold, Scale] x N | no (colour) | Derived, class D | C3 |
| 20 | Menger then Kaleidoscope 2-4 | yes | Candidate | I3 |
| 21 | Two Möbius, same axis and radius | yes | Candidate, class C | K3, K5 |
| 22 | New cheaper target kind | no | Rejected | X6 |
| 23 | Kaleidoscope after Menger (duplicate) | yes | Candidate | I3 |
| 24 | Sign and range propagation | yes | Built (a); Candidate (b, c) | I2, I3 |
| 25 | Uncaught identity values | yes | Candidate | V0 |
| 26 | Pinch & Bulge in a run | yes | Candidate | M4 |
| 27 | Ripple in a run | yes | Candidate | M4 |
| 28 | Rotate, Scale past Twist, Bend, Vortex | yes | Candidate | M4 |
| 29 | Twists and Vortices add or cancel | no | Rejected | 3.8 |
| 30 | Möbius Shift 0 with Twist | yes | Candidate | K3, V1 |
| 31 | Values that are another kind | yes | Candidate | V1 |
| 32 | Symmetry similarity before a fold | yes | Derived | A1 |
| 33 | Skipped step keeps a mask bit | yes | Candidate | X2 |
| 34 | Kaleidoscope after Menger, 5+ segments | yes | Candidate | X5 |
| 35 | Step confined to an unreached region | yes (hint only) | Rejected as a rule | X6 |
| 36 | Group of one idempotent fold | yes | Candidate | C4 |
| 37 | [idempotent fold, Scale] x N | no | Derived with corrected sign condition | C3, A3 |
| 38 | Similarity group x N | yes | Built | C1 |
| 39 | [Scale, Move] x N in +p0 | yes | Candidate | C6 |
| 40 | One-slot Möbius group x N | yes | Candidate | K3 |
| 41 | Kaleidoscope group N >= 3 | yes | Candidate | C5 |
| 42 | Deconstructed Mandelbox group | yes | Candidate | C7 |
| 43 | 1-pass group | yes | Candidate | C8 |
| 44 | Mirror at a group boundary | no | Rejected as stated; corrected Candidate | V5 |
| 45 | Mirror before abs-first formula | yes | Candidate | V3 |
| 46 | Menger or {4,3} before cube-symmetric formula | yes | Candidate | V3 |
| 47 | Mirror before Mandelbox | yes | Candidate (add Folding Limit >= 0) | V3 |
| 48 | One-axis Mirror before Mandelbulb or Theli | no | Rejected as stated; corrected Candidate | V3 |
| 49 | Rotate about Z before Mandelbulb | yes | Candidate | A5 |
| 50 | Scale or Rotate before a primitive | yes | Candidate | A6 |
| 51 | No-op after | yes | Built in part; Candidate | I2, I3 |
| 52 | Kaleidoscope after Menger (duplicate) | yes | Candidate | I3 |
| 53 | Absorbed before | yes | Derived | A1 |
| 54 | Mirrors with different shares | yes | Derived | K2 |
| 55 | Move + Mirror = Offset Fold | yes | Built; second form Candidate | A0 |
| 56 | Sandwich | yes | Derived for Plane Fold; Candidate otherwise | M1, M4 |
| 57 | Value makes it another kind | yes | Candidate | V1 |
| 58 | Mirror + three Plane Folds = Menger | yes | Derived | V2 |
| 59 | Kaleidoscope seeing part of a turn | yes | Candidate | V4 |
| 60 | Idempotent-body group | yes | Candidate | C4 |
| 61 | Mandelbox group (duplicate) | yes | Candidate | C7 |
| 62 | Coxeter closed forms | yes | Derived (shader branch) | X3, X4 |
| 63 | Commuting pairs as enablers | yes | Derived for Sphere Fold/Scale; Candidate otherwise | M2, M4 |

## 4. Known traps

**Clamps and blends.** Every fold is mix(p, F(p), t) with t = clamp(strength, 0, 1). Compare the authored strength with >= 1 (bundled scenes store values such as 2). At t < 1 no absorption rule holds, and only Mirror has a closed composition law. Sphere Inversion always clamps its factor to 0.05...20, so it is never a true inversion; a true one exists only as a general Möbius with Limit Stretch off. The one-slot Möbius clamps k to 0.95. Move applies offset x clamp(amount, 0, 1). Scale's strength is unclamped and signed.

**The distance divisor.** It is part of the rule, not a by-product. For Möbius steps it follows from the point map (chain rule) inside the guards; for non-conformal steps it does not. It is not always a product: Mandelbox Step, Mandelbulb Step, 4D Rotate and Möbius have their own updates, and Möbius carries a curve term. Compression Shells and Ripple charge a global divisor even where the point does not move. Scale's divisor is max(|s|, 1e-3), so below 1e-3 it is not the stretch. Several current divisors are pointwise and not proven ball-valid (T2 is a measured failure; T3 is unproven).

**Single precision and fast math.** The Metal library builds with `MTL_FAST_MATH = YES`, and runtime shaders with `mathMode = .fast` (`CustomShaderCompiler.swift`, `CustomFilterPipelines.swift`). Real-number proofs are not float proofs. A pure removal is bit-identical per step, but the rebuilt specialised pipeline may contract neighbouring arithmetic differently (the Bend case in the shader records this sensitivity). Any re-expressed form (fusion, moves-past, restated centre) rounds differently; compare the rounding difference with the hit epsilon at the scene's zoom. Large Move offsets and near-singular inversions are where it shows. Float seams exist at octave, shell and cell boundaries (floor/round of a rounded quotient). sinf(pi) is not 0.

**Things that read intermediate steps.** Glowing Fold Seams measures a seam per fold step and charges a depth budget per group pass; Tiling has no seam case, Box Fold does. Iterations colouring on construction primitives counts group passes. Orbit-trap colour reads the point handed to the formula. Mandelbox Step, Mandelbulb Step and 4D Rotate read the group input as their origin. The music-reactive mappings target step ids (pinned steps are never rewritten). The wall clamp works only for a repeat in slot 0. Normals switch to the analytic path when the stack becomes empty. World-space fields (bubble, primitives, hand field) use the unwarped point.

**Negative scale.** A point reflection times a positive scale. It is orientation-reversing: outside the Vahlen form, outside the rotor logarithm, inside the 5x5 form. Before a fold it is absorbed only when -1 is in the fold's group (A3), and only in that order. Box Fold and Sphere Fold are odd and cross either sign. Twist toggles Reverse; Bend flips its axis.

**Packer floors.** A restated value must clear the floor before and after, or the packer changes the map: Box Fold per-axis limit 0.01; Tiling edge 0.05 and off below proportion 0.05; Sphere Fold minR >= 0.01, maxR >= minR + 0.01; Möbius radius 0.05; Ripple frequency 0.01; Shells spacing 0.1; Scale Repeat factor packed as log(max(scale, 1.1)); Kaleidoscope segments rounded, minimum 2, axis -Y nudged; fusion window |s| in 1e-2...1e2; `MobiusRun.isValid` 1e3. Slider ranges can also clamp a restated value on the next edit.

**Coxeter specifics.** Orientation claims need Source Angle 0 (the fold is conjugated by a Y rotation). Euclidean and hyperbolic loops stop at 64/48 passes, so they are not complete folds far out. {4,3} lands in ascending order, Menger in descending.

**Groups.** Nothing crosses a group boundary. In a +p0 group even an identity child carries feedback. Inside a group the step before the first child on pass 2 is the last child.

## 5. Suggested order of integration

Ranked by value over proof effort. All are review proposals.

1. **M1 Plane Fold crossed by Rotate, Move and either-sign Scale.** Derived; small change to `restated`; unlocks the most fusion (3 steps to 1 in sandwiches).
2. **A1 orbit-rule absorption** for Mirror, Menger and spherical Coxeter absorbers, driven by one predicate, with R8's enumeration test as its proof. Hints for near-90-degree Rotates only where they save 2 or more steps.
3. **A3 negative Scale before a fold.** Derived; a few lines in `restated`; unblocks 1 and M0 for Mandelbox-style stacks.
4. **K2 Mirror union of axis shares.** Derived, bit-exact per step; generalises `canDropAfter`.
5. **M2 Scale past Sphere Fold.** Derived; one case in `restated` with floor checks.
6. **C3 [fold, Scale, in-chamber Move] x N.** Derived; extends `closedFormGroups`; large per-sample saving when it applies, likely rare.
7. **C2 general Möbius group bodies.** Derived by N-fold composition; the code path exists; label the tight curve term.
8. **V0 and V1 value cases** (zero Move, zero-share Mirror, all-off Tiling; Spiral Turn 0 to Scale Repeat, Helical to Tiling). Simple derivations; finish each from the shader lines.
9. **I5 and A2 Mirror-Cells flag and the Hall/Tiling family.** Derived; state the seam change.
10. **A4 Scale into Scale Repeat phase and lattice Move into Tiling.** Candidate; needs the float-seam statement written, then class B.

Do alongside, outside the rule list:

- **T2 Sphere Inversion curve term.** Built, see T2.
- **R8 chamber-enumeration test**, before item 2.
- **R10 oriented commutations and the measure**, before more moves-past rules; **X1 cost model** in the proposal ranking.
- **T10 wall clamp for unmirrored Tiling** when it is first or follows only similarities.
- **V3 formula-symmetry hints** once formula parameters reach the simplifier; each needs its written proof and the sign conditions.

## 6. Sources

Verification state: **both** = opened by the researcher and confirmed by the independent checker; **researcher** = opened by the researcher only; **not read** = could not be opened, cited for attribution only. Claims marked as "our derivation" in the catalogue are not in any source.

Conformal and Möbius
- [Liouville] https://en.wikipedia.org/wiki/Liouville%27s_theorem_(conformal_mappings) (both). Form b + alpha A (x - a)/|x - a|^eps for smooth conformal maps, n > 2. Says nothing about piecewise maps.
- [WikiMobius] https://en.wikipedia.org/wiki/M%C3%B6bius_transformation (both). Möb(n) and SO+(1, n+1) for orientation-preserving maps; fixed points and multipliers in the planar case.
- [Kim17] https://koreascience.kr/article/JAKO201711437355041.pdf (both). Clifford matrices for quaternions, isometric-sphere decomposition, classification table in dimension 3 including non-boundary elliptic maps. Does not state the two-point identity.
- [Cao96] https://afm.journal.fi/article/download/134867/83438/294071 (both). Vahlen's theorem, conjugate normal forms.
- [Krausshar19] https://ar5iv.labs.arxiv.org/html/1912.09109 (researcher).
- [Gyro] https://en.wikipedia.org/wiki/Gyrovector_space (both). Möbius addition, gyroassociative law, tanh scalar multiplication. No closed-form gyration.
- [CGA] https://en.wikipedia.org/wiki/Conformal_geometric_algebra (both). Null-vector embedding and g(a).g(b) = -|a - b|^2/2. Does not mention 5x5 matrices or the stretch.
- [DKR22] https://ar5iv.labs.arxiv.org/html/2206.07496 (both). Bivector split, exp, R^t; only normalisation and square root listed for R(4,1).
- [DV11] https://dare.uva.nl/id/eb412e6e-e614-440c-ab74-9d42f8d52596 (researcher, abstract only).
- [Ahlfors85] https://link.springer.com/doi/10.1007/978-3-642-69828-6_5 (not read).
- [Koebe] https://en.wikipedia.org/wiki/Koebe_quarter_theorem (both).
- https://en.wikipedia.org/wiki/Lorentz_group, https://en.wikipedia.org/wiki/Inversive_geometry, https://en.wikipedia.org/wiki/Poincar%C3%A9_disk_model (researcher; the checker did not open them).

Sphere tracing
- [Hart96] https://graphics.stanford.edu/courses/cs348b-20-spring-content/uploads/hart.pdf (same paper at http://graphics.stanford.edu/courses/cs348b-18-spring-content/uploads/hart.pdf) (both). Lipschitz distance bounds, Appendix E, Theorem 4, results (31% convexity; 60% with the triangle-inequality enhancement).
- [Seyb19] https://wojtek.cs.dartmouth.edu/publications/seyb19nonlinear.pdf and https://wojtek.cs.dartmouth.edu/publications/seyb19nonlinear.html (both).
- [AZ23] https://melikea.github.io/Preprint.pdf and https://melikea.github.io/forwardinclusion (both).
- [Zanni23] https://arxiv.org/pdf/2304.09673 (both).
- [ParisCode] https://raw.githubusercontent.com/aparis69/Segment-Tracing/master/Code/Source/main.cpp and .../blobtree.cpp (both).
- [Galin20] https://diglib7.eg.org/bitstream/handle/10.1111/cgf13951/v39i2pp545-554.pdf (not read, HTTP 403).
- [Barbier25] https://wbrbr.org/publications/LipschitzPruning/documents/LipschitzPruning_submitted_to_EG25_lowres.pdf and https://wbrbr.org/publications/LipschitzPruning/ (both).
- [SJ22] https://ar5iv.labs.arxiv.org/html/2202.02444 (both).
- Keinert et al. 2014 https://erleuchtet.org/~cupe/permanent/enhanced_sphere_tracing.pdf; Bálint & Valasek 2018 https://diglib.eg.org/bitstream/handle/10.2312/egs20181037/029-032.pdf; Bán & Valasek 2023 https://diglib.eg.org/bitstream/handle/10.2312/egs20231014/057-060.pdf (not read).
- Fulcrum cone marching slides http://www.fulcrum-demo.org/wp-content/uploads/2012/04/Cone_Marching_Mandelbox_by_Seven_Fulcrum_LongVersion.pdf (not read; no text layer).
- [IQbound] https://iquilezles.org/articles/sdfbounding/ (both). [IQde] https://iquilezles.org/articles/distance/ (researcher).
- [WikiPlot] https://en.wikipedia.org/wiki/Plotting_algorithms_for_the_Mandelbrot_set (both).

Folds, groups, repetition
- [Weyl] https://en.wikipedia.org/wiki/Weyl_group, [Coxeter] https://en.wikipedia.org/wiki/Coxeter_group, [Longest] https://en.wikipedia.org/wiki/Longest_element_of_a_Coxeter_group, [Reflection] https://en.wikipedia.org/wiki/Reflection_group (both).
- [Hvid3] https://blog.hvidtfeldts.net/index.php/2011/08/distance-estimated-3d-fractals-iii-folding-space/ (both). [Hvid2] https://blog.hvidtfeldts.net/index.php/2010/06/folding-space-ii-kaleidoscopic-fractals/ (researcher). [HvidMbox] https://blog.hvidtfeldts.net/index.php/2011/11/distance-estimated-3d-fractals-vi-the-mandelbox/ (both). [HvidBulb] http://blog.hvidtfeldts.net/index.php/2011/09/distance-estimated-3d-fractals-v-the-mandelbulb-different-de-approximations/ (both).
- Fragmentarium examples under https://raw.githubusercontent.com/Syntopia/Fragmentarium/master/Fragmentarium-Source/Examples/ (both): [FragMenger] Kaleidoscopic IFS/Menger.frag; [FragTetra] .../Tetrahedron.frag; [FragOcta] .../Octahedron.frag; [FragDodeca] .../Dodecahedron.frag; [FragIcosa] .../Icosahedron.frag; [FragFoldCut] Knighty Collection/Fold and Cut Polyhedra - Original.frag; [KnightyHyp] Knighty Collection/Hyperbolic-tesselations-named/hyperbolic-tesselation-5-3-n-colored-named-00.frag and Knighty Collection/hyperbolic-tesselation-2Din3D-colored-02.frag.
- Mandelbulber OpenCL formulas under https://raw.githubusercontent.com/buddhi1980/mandelbulber2/master/mandelbulber2/formula/opencl/ (both): [Mb2-menger] menger_sponge.cl; [Mb2-boxfold] transf_box_fold.cl; [Mb2-sphfold] transf_spherical_fold.cl; [Mb2-mandelbox] mandelbox.cl; [Mb2-abs_sym3] transf_abs_sym3.cl; [Mb2-pk] pseudo_kleinian.cl (supports the iteration only, not Threshold's distance line).
- [IQrep] https://iquilezles.org/articles/sdfrepetition/, [IQdist] https://iquilezles.org/articles/distfunctions/ (both).
- [hg_sdf] https://mercury.sexy/hg_sdf/hg_sdf.glsl (both) and https://mercury.sexy/hg_sdf/ (researcher).
- [osar] https://www.osar.fr/notes/logspherical/ (both).
- [Bourke] https://paulbourke.net/fractals/mandelpower/ (both; 2D only). [WikiMandelbulb] https://en.wikipedia.org/wiki/Mandelbulb (both; does not state the symmetry). [WikiMandelbox] https://en.wikipedia.org/wiki/Mandelbox (both).
- Knighty's kaleidoscopic IFS thread https://www.fractalforums.com/sierpinski-gasket/kaleidoscopic-(escape-time-ifs)/ (not read; server error). Rrrola's Mandelbox post (not read).

Rewriting and verification
- [Alive] https://www.cs.cornell.edu/courses/cs6120/2019fa/blog/alive/ (both; course write-up). Primary PDF https://users.cs.utah.edu/~regehr/papers/pldi15.pdf (not read).
- [Halide] https://2020.splashcon.org/details/splash-2020-oopsla/42/Verifying-and-Improving-Halide-s-Term-Rewriting-System-with-Program-Synthesis (both; abstract). Full PDF https://inst.eecs.berkeley.edu/~cs294-260/sp24/papers/verifying-halide-trs.pdf (not read).
- [Herbie] https://herbie.uwplse.org/ (both). [egg] https://ar5iv.labs.arxiv.org/html/2004.03082 (both). [Szalinski] https://ar5iv.labs.arxiv.org/html/1909.12252 (both). [Flatt22] https://ar5iv.labs.arxiv.org/html/2209.03398 (both). [Ruler] https://ar5iv.labs.arxiv.org/html/2108.10436 (both).
- [KB] https://en.wikipedia.org/wiki/Knuth%E2%80%93Bendix_completion_algorithm (both).
- [KeeterAffine] https://mattkeeter.com/blog/2016-03-20-affine (both). [Fidget] https://www.mattkeeter.com/projects/fidget/ (both). [KeeterGrad] https://www.mattkeeter.com/blog/2025-05-14-gradients/ (both). [KeeterMPR] https://www.mattkeeter.com/research/mpr/ (landing page only; PDF not read).
- [AppleSpec] https://sosumi.ai/documentation/metal/using-function-specialization-to-build-pipeline-variants and https://sosumi.ai/documentation/metal/mtlfunctionconstantvalues (both).

Project files
- `Threshold/Parameters/SpaceWarpStackSimplifier.swift` (built rules and their proofs), `Threshold/Parameters/SpaceWarpStackModel.swift` (packer floors, `coxeterMirrors`), `Threshold/Rendering/Shaders/Common/FractalCommon.h` (step formulas), `Threshold/Rendering/Shaders/Rendering/SceneRaymarch.h`, `Threshold/Rendering/Shaders/Temporal/MarchGuide.h`, `ThresholdTests/Transforms/SpaceWarpFusionTests.swift`, `ThresholdTests/Transforms/CoxeterFoldPassTests.swift`, `Scripts/check_transform_evaluation.swift`, `SampleScenes/Combine/`, `Context/PERF_TECHNIQUES.md`, `Context/PERF_PUSH.md`, `Context/SPECIALIZATION_FINDINGS.md`.
- Survey journal: `~/.claude/projects/-Users-jeanfradet-Documents-Threshold-DEV-MetalRaymarch-main/1b270f63-2860-4484-a992-bcd78cd26b60/subagents/workflows/wf_6da268d3-096/journal.jsonl`.
- Numeric checks quoted above were run by the researchers and checkers in Python double precision on transcribed formulas, not on Metal. Their scripts lived in a session scratchpad and are not kept; re-create them as unit tests when a rule is built.

## 7. Open corrections to this file

- Entry I4 is stated loosely. The two directions are separate tests: a later fold wins when the earlier step keeps points in its orbits (A1); a later fold is dead when the earlier fold's chamber lies inside its own (I2 is the built instance). Rewrite I4 with one worked pair per direction when the first such rule is built.
- The survey's line-number references into `FractalCommon.h` predate recent edits; re-locate each formula before relying on a cited line.
