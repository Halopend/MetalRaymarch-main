import ThresholdProofs.Quotient
import Mathlib.Analysis.InnerProductSpace.LinearMap

/-!
# Mirrors, in any dimension

`E` is any real inner product space, so one proof covers 3D, 4D, 5D and beyond.
-/

namespace Threshold

open Metric Set
open scoped RealInnerProductSpace

variable {E : Type*} [NormedAddCommGroup E] [InnerProductSpace ℝ E]

/-- Reflect `x` across the mirror with unit normal `n`. -/
def mirror (n x : E) : E := x - (2 * ⟪x, n⟫) • n

/-- The shader's fold: `p -= 2 * min(dot(p, n), 0) * n`. -/
def mirrorFold (n x : E) : E := x - (2 * min ⟪x, n⟫ 0) • n

theorem mirrorFold_of_nonneg {n x : E} (h : 0 ≤ ⟪x, n⟫) : mirrorFold n x = x := by
  simp [mirrorFold, min_eq_right h]

theorem mirrorFold_of_nonpos {n x : E} (h : ⟪x, n⟫ ≤ 0) : mirrorFold n x = mirror n x := by
  simp [mirrorFold, mirror, min_eq_left h]

theorem inner_mirror {n : E} (hn : ‖n‖ = 1) (x : E) : ⟪mirror n x, n⟫ = -⟪x, n⟫ := by
  simp only [mirror, inner_sub_left, real_inner_smul_left, real_inner_self_eq_norm_sq, hn]
  ring

private theorem norm_sub_smul_sq {n : E} (hn : ‖n‖ = 1) (v : E) (c : ℝ) :
    ‖v - c • n‖ ^ 2 = ‖v‖ ^ 2 - 2 * c * ⟪v, n⟫ + c ^ 2 := by
  rw [norm_sub_sq_real, real_inner_smul_right, norm_smul, hn, mul_one, Real.norm_eq_abs, sq_abs]
  ring

/-- LAW `mirrorFold_lipschitz`. One mirror fold never increases a distance. -/
theorem mirrorFold_dist_le {n : E} (hn : ‖n‖ = 1) (x y : E) :
    dist (mirrorFold n x) (mirrorFold n y) ≤ dist x y := by
  rw [dist_eq_norm, dist_eq_norm]
  refine le_of_sq_le_sq ?_ (norm_nonneg _)
  have e : mirrorFold n x - mirrorFold n y
      = (x - y) - (2 * (min ⟪x, n⟫ 0 - min ⟪y, n⟫ 0)) • n := by
    simp only [mirrorFold]; module
  rw [e, norm_sub_smul_sq hn, inner_sub_left]
  rcases le_total ⟪x, n⟫ 0 with hx | hx <;> rcases le_total ⟪y, n⟫ 0 with hy | hy <;>
    simp only [min_eq_left, min_eq_right, hx, hy] <;> nlinarith

/-- LAW `mirror_quotient`. One mirror is a quotient onto its positive side. -/
theorem mirrorFold_isQuotient {n : E} (hn : ‖n‖ = 1) :
    IsQuotientOnto (mirrorFold n) {y : E | 0 ≤ ⟪y, n⟫} where
  dist_le := mirrorFold_dist_le hn
  mem x := by
    rcases le_total 0 ⟪x, n⟫ with h | h
    · simpa [mirrorFold_of_nonneg h] using h
    · simpa [mirrorFold_of_nonpos h, inner_mirror hn] using h
  lift x y hy := by
    have hy : 0 ≤ ⟪y, n⟫ := hy
    rcases le_total 0 ⟪x, n⟫ with h | h
    · exact ⟨y, mirrorFold_of_nonneg hy, by rw [mirrorFold_of_nonneg h]⟩
    · refine ⟨mirror n y, ?_, ?_⟩
      · rw [mirrorFold_of_nonpos (by rw [inner_mirror hn]; linarith)]
        simp only [mirror, inner_sub_left, real_inner_smul_left, real_inner_self_eq_norm_sq, hn]
        module
      · rw [mirrorFold_of_nonpos h, dist_eq_norm, dist_eq_norm,
          ← sq_eq_sq₀ (norm_nonneg _) (norm_nonneg _)]
        have e₁ : x - mirror n y = (x - y) - (-(2 * ⟪y, n⟫)) • n := by simp only [mirror]; module
        have e₂ : mirror n x - y = (x - y) - (2 * ⟪x, n⟫) • n := by simp only [mirror]; module
        rw [e₁, e₂, norm_sub_smul_sq hn, norm_sub_smul_sq hn, inner_sub_left]
        ring

/-- Any fixed list of mirrors, applied in order, as the shader's fold passes do. -/
def foldAll (mirrors : List E) (x : E) : E := mirrors.foldl (fun p n => mirrorFold n p) x

/-- LAW `foldAll_lipschitz`. Any number of mirrors, in any order and any dimension,
is safe to march. This needs no knowledge of the group they generate. -/
theorem foldAll_dist_le (mirrors : List E) (hn : ∀ n ∈ mirrors, ‖n‖ = 1) (x y : E) :
    dist (foldAll mirrors x) (foldAll mirrors y) ≤ dist x y := by
  induction mirrors generalizing x y with
  | nil => simp [foldAll]
  | cons n rest ih =>
    simp only [foldAll, List.foldl_cons]
    exact (ih (fun m hm => hn m (List.mem_cons_of_mem _ hm)) _ _).trans
      (mirrorFold_dist_le (hn n List.mem_cons_self) x y)

/-- LAW `drop_fold`. A primitive that already has a mirror's symmetry does not need
the fold: the two pictures are the same function. -/
theorem drop_fold {α : Type*} {n : E} (f : E → α) (hf : ∀ x, f (mirror n x) = f x) (x : E) :
    f (mirrorFold n x) = f x := by
  rcases le_total 0 ⟪x, n⟫ with h | h
  · rw [mirrorFold_of_nonneg h]
  · rw [mirrorFold_of_nonpos h, hf]

end Threshold
