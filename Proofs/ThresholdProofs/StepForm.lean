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

/-- Radial folds can be built from parts: a constant, an inversion that stops growing near its centre,
the larger or smaller of two, and any mixture with leaving space alone. -/
theorem IsRadialFold.const {a : ℝ} (ha : 0 ≤ a) : IsRadialFold fun _ => a where
  nonneg _ := ha
  anti _ _ := le_rfl
  mono hr hrs := mul_le_mul_of_nonneg_right (pow_le_pow_left₀ hr hrs 2) ha

theorem IsRadialFold.inversion {R m : ℝ} (hm : 0 < m) :
    IsRadialFold fun r => R ^ 2 / max (r ^ 2) m where
  nonneg r := div_nonneg (sq_nonneg _) (hm.le.trans (le_max_right _ _))
  anti {r s} hr hrs := div_le_div_of_nonneg_left (sq_nonneg _) (lt_max_of_lt_right hm)
    (max_le_max (pow_le_pow_left₀ hr hrs 2) le_rfl)
  mono {r s} hr hrs := by
    have h := pow_le_pow_left₀ hr hrs 2
    have hr' : 0 < max (r ^ 2) m := lt_max_of_lt_right hm
    have hs' : 0 < max (s ^ 2) m := lt_max_of_lt_right hm
    rw [← mul_div_assoc, ← mul_div_assoc, div_le_div_iff₀ hr' hs']
    have key : r ^ 2 * max (s ^ 2) m ≤ s ^ 2 * max (r ^ 2) m := by
      rw [mul_max_of_nonneg _ _ (sq_nonneg r), mul_max_of_nonneg _ _ (sq_nonneg s)]
      exact max_le (le_max_of_le_left (by rw [mul_comm]))
        (le_max_of_le_right (mul_le_mul_of_nonneg_right h hm.le))
    nlinarith [mul_le_mul_of_nonneg_left key (sq_nonneg R)]

theorem IsRadialFold.sup {c d : ℝ → ℝ} (hc : IsRadialFold c) (hd : IsRadialFold d) :
    IsRadialFold fun r => max (c r) (d r) where
  nonneg r := (hc.nonneg r).trans (le_max_left _ _)
  anti hr hrs := max_le_max (hc.anti hr hrs) (hd.anti hr hrs)
  mono {r s} hr hrs := by
    rw [mul_max_of_nonneg _ _ (sq_nonneg r), mul_max_of_nonneg _ _ (sq_nonneg s)]
    exact max_le_max (hc.mono hr hrs) (hd.mono hr hrs)

theorem IsRadialFold.inf {c d : ℝ → ℝ} (hc : IsRadialFold c) (hd : IsRadialFold d) :
    IsRadialFold fun r => min (c r) (d r) where
  nonneg r := le_min (hc.nonneg r) (hd.nonneg r)
  anti hr hrs := min_le_min (hc.anti hr hrs) (hd.anti hr hrs)
  mono {r s} hr hrs := by
    rw [mul_min_of_nonneg _ _ (sq_nonneg r), mul_min_of_nonneg _ _ (sq_nonneg s)]
    exact min_le_min (hc.mono hr hrs) (hd.mono hr hrs)

/-- LAW `partial_radial`. A radial fold at partial strength is a radial fold, so it needs no rule of
its own. -/
theorem IsRadialFold.partial {c : ℝ → ℝ} (hc : IsRadialFold c) {t : ℝ} (h₀ : 0 ≤ t) (h₁ : t ≤ 1) :
    IsRadialFold fun r => (1 - t) + t * c r where
  nonneg r := add_nonneg (sub_nonneg.2 h₁) (mul_nonneg h₀ (hc.nonneg r))
  anti hr hrs := by linarith [mul_le_mul_of_nonneg_left (hc.anti hr hrs) h₀]
  mono {r s} hr hrs := by
    have h₂ := mul_le_mul_of_nonneg_left (hc.mono hr hrs) h₀
    have h₃ := mul_le_mul_of_nonneg_right (pow_le_pow_left₀ hr hrs 2) (sub_nonneg.2 h₁)
    linarith

/-- LAW `limited_inversion`. The inversion the shader uses, at any strength: its factor never leaves
`lo … hi`, so it is defined everywhere, the centre included. -/
theorem limitedInversion_isRadial {R m lo hi t : ℝ} (hm : 0 < m) (hlo : 0 ≤ lo) (hhi : 0 ≤ hi)
    (h₀ : 0 ≤ t) (h₁ : t ≤ 1) :
    IsRadialFold fun r => (1 - t) + t * min (max (R ^ 2 / max (r ^ 2) m) lo) hi :=
  (((IsRadialFold.inversion hm).sup (.const hlo)).inf (.const hhi)).partial h₀ h₁

/-- LAW `carried_to_cut`. A tear at distance `g`, seen after a chain that carries `S` and `C`, is not
reached by a step of `g / (S + C·g)` or less. -/
theorem carried_to_cut {S C g δ : ℝ} (hS : 0 < S) (hC : 0 ≤ C) (hg : 0 ≤ g) (hδ : 0 ≤ δ)
    (h : δ ≤ g / (S + C * g)) : carried S C δ ≤ g := by
  have hp : 0 < S + C * g := by positivity
  rw [le_div_iff₀ hp] at h
  have h₁ : 0 < 1 - C * δ := by
    by_contra hn
    push Not at hn
    rcases hδ.eq_or_lt with rfl | hδ'
    · linarith
    · nlinarith [mul_pos hδ' hS]
  rw [carried, div_le_iff₀ h₁]
  nlinarith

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
