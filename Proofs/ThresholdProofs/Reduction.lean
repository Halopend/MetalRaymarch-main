import ThresholdProofs.Quotient
import Mathlib.Analysis.Normed.Lp.ProdLp

/-!
# Fewer coordinates

Space split as `A × V`. Extrusion forgets `V`; revolution keeps only the length of
the `V` part. Both lower the dimension and stay exact.
-/

namespace Threshold

open Metric Set

variable {A V : Type*} [NormedAddCommGroup A] [NormedAddCommGroup V] [NormedSpace ℝ V]

omit [NormedSpace ℝ V] in
/-- LAW `extrusion_quotient`. Content that does not depend on `V`. -/
theorem extrusion_isQuotient :
    IsQuotientOnto (fun x : WithLp 2 (A × V) => x.fst) univ where
  dist_le x x' := by
    rw [WithLp.prod_dist_eq_of_L2]
    exact Real.le_sqrt_of_sq_le (le_add_of_nonneg_right (sq_nonneg _))
  mem _ := mem_univ _
  lift x y _ := ⟨WithLp.toLp 2 (y, x.snd), rfl, by simp [WithLp.prod_dist_eq_of_L2]⟩

/-- Replace the `V` part by its length. -/
noncomputable def revolve (x : WithLp 2 (A × V)) : WithLp 2 (A × ℝ) :=
  WithLp.toLp 2 (x.fst, ‖x.snd‖)

/-- LAW `revolution_quotient`. Content that depends on `V` only through its length:
`n` coordinates become `n - dim V + 1`. -/
theorem revolve_isQuotient [Nontrivial V] :
    IsQuotientOnto (revolve : WithLp 2 (A × V) → WithLp 2 (A × ℝ)) {y | 0 ≤ y.snd} where
  dist_le x x' := by
    rw [WithLp.prod_dist_eq_of_L2, WithLp.prod_dist_eq_of_L2]
    refine Real.sqrt_le_sqrt (add_le_add le_rfl (pow_le_pow_left₀ dist_nonneg ?_ 2))
    simpa [revolve, Real.dist_eq, dist_eq_norm] using abs_norm_sub_norm_le x.snd x'.snd
  mem x := norm_nonneg x.snd
  lift x y hy := by
    have hy : 0 ≤ y.snd := hy
    obtain ⟨u, hu, hx⟩ : ∃ u : V, ‖u‖ = 1 ∧ x.snd = ‖x.snd‖ • u := by
      by_cases h : x.snd = 0
      · obtain ⟨u, hu⟩ := exists_norm_eq V zero_le_one
        exact ⟨u, hu, by simp [h]⟩
      · exact ⟨‖x.snd‖⁻¹ • x.snd, by rw [norm_smul, norm_inv, norm_norm, inv_mul_cancel₀ (norm_ne_zero_iff.2 h)],
          by rw [smul_smul, mul_inv_cancel₀ (norm_ne_zero_iff.2 h), one_smul]⟩
    refine ⟨WithLp.toLp 2 (y.fst, y.snd • u), ?_, ?_⟩
    · have : ‖y.snd • u‖ = y.snd := by rw [norm_smul, hu, mul_one, Real.norm_of_nonneg hy]
      simp only [revolve, WithLp.toLp_fst, WithLp.toLp_snd, this]
      rfl
    · rw [WithLp.prod_dist_eq_of_L2, WithLp.prod_dist_eq_of_L2]
      have : dist x.snd (y.snd • u) = dist ‖x.snd‖ y.snd := by
        conv_lhs => rw [hx]
        rw [dist_eq_norm, ← sub_smul, norm_smul, hu, mul_one, Real.dist_eq, Real.norm_eq_abs]
      simp [revolve, this]

end Threshold
