import ThresholdProofs.Mirror
import Mathlib.Analysis.Convex.Topology

/-!
# Rays instead of marching

A ray stays a ray through any affine map, so placing, scaling and slicing cost a ray
nothing: the hit is at the same `t` in every space. A mirror bends it at most once.
-/

namespace Threshold

open Metric Set
open scoped RealInnerProductSpace

section Affine
variable {V W : Type*} [AddCommGroup V] [Module ℝ V] [AddCommGroup W] [Module ℝ W]

def ray (o d : V) (t : ℝ) : V := o + t • d

/-- LAW `ray_affine`. The image of a ray is a ray with the same parameter `t`. With
`A : ℝ³ → ℝⁿ` this is the slice, so a 5D scene is hit exactly, with no slicing loss. -/
theorem ray_affine (A : V →ᵃ[ℝ] W) (o d : V) (t : ℝ) :
    A (ray o d t) = ray (A o) (A.linear d) t := by
  have h := A.map_vadd o (t • d)
  simpa [ray, add_comm] using h

/-- LAW `ray_hits_pullback`. Hitting the drawn set and hitting the source set are the
same event at the same `t`. -/
theorem ray_hits_pullback (A : V →ᵃ[ℝ] W) (o d : V) (S : Set W) :
    {t | ray o d t ∈ A ⁻¹' S} = {t | ray (A o) (A.linear d) t ∈ S} := by
  ext t; simp [ray_affine]

/-- LAW `ray_convex_interval`. A ray is inside a convex solid for one interval of `t`,
so union, subtract and intersect of convex solids are operations on intervals. -/
theorem ray_convex_interval (o d : V) {S : Set V} (hS : Convex ℝ S) :
    {t | ray o d t ∈ S}.OrdConnected := by
  have h : Convex ℝ ((AffineMap.lineMap o (o + d) : ℝ →ᵃ[ℝ] V) ⁻¹' S) := hS.affine_preimage _
  have e : {t | ray o d t ∈ S} = (AffineMap.lineMap o (o + d) : ℝ →ᵃ[ℝ] V) ⁻¹' S := by
    ext t; simp [ray, AffineMap.lineMap_apply, add_comm]
  rw [e]
  exact h.ordConnected
end Affine

section Mirrors
variable {E : Type*} [NormedAddCommGroup E] [InnerProductSpace ℝ E]

/-- LAW `mirror_crossed_once`. A ray not parallel to a wall meets it at most once. -/
theorem mirror_crossed_once {n d : E} (h : ⟪d, n⟫ ≠ 0) (o : E) (c : ℝ) :
    {t | ⟪ray o d t, n⟫ = c}.Subsingleton := by
  intro s hs t ht
  simp only [ray, mem_ofPred_eq, inner_add_left, real_inner_smul_left] at hs ht
  exact mul_right_cancel₀ h (by linarith)

theorem mirror_ray (n o d : E) (t : ℝ) :
    mirror n (ray o d t) = ray (mirror n o) (mirror n d) t := by
  simp only [mirror, ray, inner_add_left, real_inner_smul_left]; module

/-- LAW `folded_ray`. On each side of a mirror the folded ray is a straight ray. -/
theorem folded_ray (n o d : E) (t : ℝ) :
    mirrorFold n (ray o d t) =
      if 0 ≤ ⟪ray o d t, n⟫ then ray o d t else ray (mirror n o) (mirror n d) t := by
  split_ifs with h
  · exact mirrorFold_of_nonneg h
  · rw [mirrorFold_of_nonpos (not_le.1 h).le, mirror_ray]
end Mirrors

/-- LAW `slice_safe`. For marching, a slice is only a lower bound on the distance. -/
theorem slice_safe {X Y : Type*} [PseudoMetricSpace X] [PseudoMetricSpace Y] {i : X → Y}
    (hi : Isometry i) {S : Set Y} (hne : (i ⁻¹' S).Nonempty) (x : X) :
    infDist (i x) S ≤ infDist x (i ⁻¹' S) :=
  lipschitz_safe (fun a b => (hi.dist_eq a b).le) hne x

end Threshold
