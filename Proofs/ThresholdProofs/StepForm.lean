import ThresholdProofs.Iterated

/-!
# A step the shader can carry

A shader cannot search for the largest step. It carries two numbers through the chain, a
stretch `S` and a bend `C`, and takes the step `d / (S + C·d)`. These laws say which `S`
and `C` keep that step safe through a radial fold, and through "add the starting point".
-/

namespace Threshold

/-- The radius a ball of radius `δ` has reached, for a chain that carries `S` and `C`. -/
noncomputable def carried (S C δ : ℝ) : ℝ := S * δ / (1 - C * δ)

/-- LAW `step_form`. The step `d / (S + C·d)` grows to exactly `d`. -/
theorem carried_step {S C d : ℝ} (hS : 0 < S) (hC : 0 ≤ C) (hd : 0 ≤ d) :
    carried S C (d / (S + C * d)) = d := by
  have h : 0 < S + C * d := by positivity
  have h₁ : 1 - C * (d / (S + C * d)) = S / (S + C * d) := by field_simp; ring
  rw [carried, h₁]; field_simp

/-- A radial fold's growth, with the ball's innermost point worked out: factor at the
centre times `r / (r - ρ)`. -/
theorem radial_growth_le {c : ℝ → ℝ} (hc : IsRadialFold c) {r ρ : ℝ} (hρ : 0 ≤ ρ) (hr : ρ < r) :
    √(c r * c (max (r - ρ) 0)) ≤ c r * (r / (r - ρ)) := by
  have hd := sub_pos.2 hr
  have hcr := hc.nonneg r
  rw [max_eq_left hd.le]
  refine Real.sqrt_le_iff.2 ⟨mul_nonneg hcr (div_nonneg (hρ.trans hr.le) hd.le), ?_⟩
  have h : c (r - ρ) ≤ c r * (r / (r - ρ)) ^ 2 := by
    rw [div_pow, mul_div_assoc', le_div_iff₀ (by positivity)]
    linarith [hc.mono hd.le (show r - ρ ≤ r by linarith)]
  calc c r * c (r - ρ) ≤ c r * (c r * (r / (r - ρ)) ^ 2) := mul_le_mul_of_nonneg_left h hcr
    _ = _ := by ring

/-- LAW `fold_bend`. A radial fold at radius `r`: multiply `S` by the factor, add `S / r` to `C`. -/
theorem carried_radial {B S C δ r : ℝ} (hr : 0 < r) (h₁ : C * δ < 1)
    (h₂ : carried S C δ < r) :
    B * (r / (r - carried S C δ)) * carried S C δ = carried (S * B) (C + S / r) δ := by
  have hp : 0 < 1 - C * δ := by linarith
  have h₃ : S * δ < r * (1 - C * δ) := by rwa [carried, div_lt_iff₀ hp] at h₂
  have h₄ : r * (1 - C * δ) - S * δ ≠ 0 := by linarith
  have h₅ : 1 - (C + S / r) * δ = (r * (1 - C * δ) - S * δ) / r := by field_simp; ring
  have h₆ : r - carried S C δ = (r * (1 - C * δ) - S * δ) / (1 - C * δ) := by
    rw [carried, eq_div_iff hp.ne', sub_mul, div_mul_cancel₀ _ hp.ne']
  rw [h₆, carried, carried, h₅]
  field_simp

/-- LAW `feedback_bend`. "Add the starting point" adds the starting `S` and keeps `C`. -/
theorem carried_feedback {S C S₀ C₀ δ : ℝ} (hδ : 0 ≤ δ) (hS₀ : 0 ≤ S₀) (hC : C₀ ≤ C)
    (h : C * δ < 1) : carried S C δ + carried S₀ C₀ δ ≤ carried (S + S₀) C δ := by
  have h₁ : 0 < 1 - C * δ := by linarith
  have h₂ : 1 - C * δ ≤ 1 - C₀ * δ := by linarith [mul_le_mul_of_nonneg_right hC hδ]
  have h₃ : carried S₀ C₀ δ ≤ S₀ * δ / (1 - C * δ) :=
    div_le_div_of_nonneg_left (by positivity) h₁ h₂
  calc _ ≤ carried S C δ + S₀ * δ / (1 - C * δ) := by linarith
    _ = _ := by rw [carried, carried]; ring

/-- LAW `free_reach`. Outside the fold, a ball that does not reach it is not stretched at
all, so no bend is needed for steps that short. -/
theorem radial_free {c : ℝ → ℝ} {R r ρ : ℝ} (hc : ∀ s, R ≤ s → c s = 1) (hR : 0 ≤ R)
    (hρ : 0 ≤ ρ) (h : ρ ≤ r - R) : √(c r * c (max (r - ρ) 0)) = 1 := by
  rw [max_eq_left (by linarith), hc r (by linarith), hc (r - ρ) (by linarith)]; simp

end Threshold
