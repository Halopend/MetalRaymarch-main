# Normals through the transform stack

Code: `Threshold/Rendering/Shaders/Common/SpaceWarpJacobian.h`. Tests: `ThresholdTests/Transforms/SpaceWarpJacobianTests.swift`.

## What is computed

The scene's field is d(x) = raw(T(x)) / D(x), where T is the transform stack, raw the formula's distance and D the safe-step divisor (curve term included). Then

    ∇d = (dT/dx)ᵀ · ∇raw / D  +  raw · ∇(1/D).

At a hit raw is within the hit threshold of 0, so the second term is negligible and the direction of ∇d is that of (dT/dx)ᵀ · ∇raw. A formula with an analytic normal supplies J with ∇raw ∝ Jᵀ·ẑ (ẑ is the direction of the final orbit point), so the scene's normal is the direction of (J · dT/dx)ᵀ · ẑ.

By the chain rule dT/dx is the product of the steps' derivatives, each taken at that step's own input. Two rules add to it:

- Mandelbox feedback: p' = f(p) + p₀ gives J' = M·J + J₀, with p₀ and J₀ taken at the group's input.
- A lone Mandelbox Step uses the stack's input, so J₀ = I.

Only the direction is used, so dT/dx is divided by its largest entry to keep the product in Float range.

The analytic path does not apply, and the hit keeps its distance probes, when:

- a step has no derivative here: Bend, Compression Shells, Vortex, Julia Step, Pinch & Bulge, Mandelbulb Step, Ring Wrap, 4D Rotate, or a custom warp;
- a world field (bubble, hand, scene primitive) shapes the surface at the hit;
- sphere projection is on;
- the hit is on a cut face of Scale Repeat, where the surface is the ring's edge and not raw = 0;
- the formula is a custom one, whose Jacobian may be approximate;
- the formula has no Jacobian. Primitives and Menger keep their pixel-wide probes on purpose: they filter folds smaller than a pixel.

## The steps

M is the derivative of the step at full strength, a·bᵀ an outer product. A step blended by t, mix(p, f(p), t), has derivative (1 − t)·I + t·M.

| Step | M |
|---|---|
| Move, Tiling | I |
| Mirror, Offset Fold, Box Fold, Mirror Cells | diagonal of ±1, the slope of each axis's fold |
| Menger Fold | the sort's permutation times the signs of p |
| Plane Fold | I − 2n·nᵀ behind the plane, else I |
| Rotate, Helical Repeat | the rotation |
| Scale, Scale Repeat, Spiral Repeat | s·Rot; the octave is constant between edges |
| Kaleidoscope | inside a wedge the angle maps to ±angle + constant: a rotation or a reflection of the plane |
| Coxeter | product of its reflections and sphere inversions |
| Sphere Fold, Tube Fold, Sphere Inversion | see below |
| Shells | p·B(r) with B = ρ(r)/r: B·I + p·pᵀ·(ρ' − B)/r², ρ' = ±1 |
| Ripple | I + A·f·cos(f·p·a + φ)·a·aᵀ |
| Twist | Rot(θ) + k·(a × Rot(θ)p)·aᵀ, with θ = k·(p·a), since d/dθ Rot(θ)p = a × Rot(θ)p |

**Radial scaling.** x ↦ x·K/r² has derivative (K/r²)·(I − 2·x·xᵀ/r²). Where the factor sits at one of its limits it is constant and the second term is absent. Tube Fold applies this across its axis n and adds n·nᵀ.

**The Mandelbox formula.** d = (|p| − a)/w − c, with a = |s − 1|, c = |s|^(1−n) and w the running derivative. Hence

    w·∇d = Jᵀp̂ − ((|p| − a)/w)·∇w.

On the surface (|p| − a)/w = c, which is not 0, so ∇w does not drop out. Each pass gives, with t the sphere fold's scale and ∇t = −(2t/r²)·pᵀJ in the shell and 0 elsewhere,

    J ← s·(t·J + p·∇tᵀ) + I,    ∇w ← |s|·(t·∇w + w·∇t).

`exactJacobian` includes both slope terms and returns J − p̂·((|p| − a)/w·∇w)ᵀ, so that Jᵀp̂ is the whole gradient. Both are needed: with only the first, 43–79% of hits had a normal within 11° of the field's slope at real scene parameters; with both, 100% (double precision, 400 hits at each of 5 settings with c > 0). The formula's own Jacobian has neither (18–94%). It still lights scenes with no stack, whose look is unchanged. Under a stack the exact one is used, because those scenes were lit by probes before.

**Mandelbox Step.** Box fold, then radial scaling at the folded point, then scale: M = s·(B·I − 2B/r²·q·qᵀ·[in the shell])·diag(±1).

**Möbius, Shift form.** After the twist, y' = N/|m|² with N = k(1 + 2k·n·y + |y|²)·n + (1 − k²)·y and m = n + k·y. The quotient rule gives

    M = [ (1 − k²)·I + 2k·n·(k·n + y)ᵀ − 2k·y'·mᵀ ] / |m|² · Twist.

**Möbius, general form.** t + g·A(x) with A linear and x = p − c. Without the inversion M = g·A. With it g = ±R²/|x|² and M = A·(g·I − 2g/|x|²·x·xᵀ), or g·A where Limit Stretch holds g.

At a crease the derivative has two values and the code takes one side, as probes do at random.

## The hit threshold's floor

A sample p = o + t·v is rounded to Float. The distance there is uncertain by about one ulp of |p|, whatever the zoom. The threshold's constant part is therefore at least 2ε·max|oᵢ| (ε = 2⁻²³). The origin is enough: |pᵢ| ≤ |oᵢ| + t, and the slope term 0.0008·t is already far above 2ε·t. The zoom's own floor is 0.0005 / zoom, so the new one takes over at zoom ≈ 2100 / max|oᵢ|. Below that nothing changes. `marchGuideBand` uses the same function, so a warm start stays outside the band.
