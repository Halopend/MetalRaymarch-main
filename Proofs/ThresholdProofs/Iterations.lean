import ThresholdProofs.Iterated

/-!
# How many iterations a step needs

For a formula that expands, such as the Mandelbox, each iteration gives not only an estimate
but a ceiling: no later iteration can give more than it. So the loop may stop as soon as the
ceiling says the rest does not matter, far from the shape or right next to it.
-/

namespace Threshold

open Metric Set

section Expanding
variable {E : Type*} [SeminormedAddCommGroup E]

/-- `F` expands: at `x` it multiplies sizes by at most `a x`, and `a` is at least `A > 1`. -/
structure Expands (F : E → E) (a : E → ℝ) (A : ℝ) : Prop where
  one_lt : 1 < A
  le : ∀ x, A ≤ a x
  norm_le : ∀ x, ‖F x‖ ≤ a x * ‖x‖

/-- The usual running derivative: `w' = a·w + 1`. -/
def orbitSlope (F : E → E) (a : E → ℝ) (p : E) : ℕ → ℝ
  | 0 => 1
  | i + 1 => a (orbit F i p) * orbitSlope F a p i + 1

theorem orbitSlope_pos {F : E → E} {a : E → ℝ} {A : ℝ} (h : Expands F a A) (p : E) (k : ℕ) :
    0 < orbitSlope F a p k := by
  induction k with
  | zero => exact one_pos
  | succ k ih =>
    have := h.le (orbit F k p)
    have := h.one_lt
    simp only [orbitSlope]; nlinarith

/-- LAW `slope_grows`. The derivative grows at least as fast as `A^k`: every iteration resolves
detail `A` times finer. -/
theorem pow_le_orbitSlope {F : E → E} {a : E → ℝ} {A : ℝ} (h : Expands F a A) (p : E) (k : ℕ) :
    A ^ k ≤ orbitSlope F a p k := by
  induction k with
  | zero => simp [orbitSlope]
  | succ k ih =>
    have hA : 0 < A := one_pos.trans h.one_lt
    have h₁ : A ^ k * A ≤ orbitSlope F a p k * a (orbit F k p) :=
      mul_le_mul ih (h.le _) hA.le (orbitSlope_pos h p k).le
    simp only [orbitSlope, pow_succ]; linarith

/-- The part of the ceiling that comes from adding the point back every time. -/
noncomputable def feedback (A : ℝ) (p : E) : ℝ := ‖p‖ / (A - 1)

/-- The ceiling after `k` iterations. -/
noncomputable def ceiling (F : E → E) (a : E → ℝ) (A : ℝ) (p : E) (k : ℕ) : ℝ :=
  (‖orbit F k p‖ + feedback A p) / orbitSlope F a p k

/-- LAW `ceiling_falls`. More iterations never raise the ceiling. -/
theorem ceiling_antitone {F : E → E} {a : E → ℝ} {A : ℝ} (h : Expands F a A) (p : E) :
    Antitone (ceiling F a A p) := by
  refine antitone_nat_of_succ_le fun k => ?_
  have hA := h.one_lt
  have hA1 : 0 < A - 1 := sub_pos.2 hA
  have ha := h.le (orbit F k p)
  have ha0 : 0 < a (orbit F k p) := by linarith
  have hw := orbitSlope_pos h p k
  have hK : 0 ≤ feedback A p := div_nonneg (norm_nonneg _) hA1.le
  have hfeed : ‖p‖ + feedback A p ≤ a (orbit F k p) * feedback A p := by
    have h₁ : feedback A p * (A - 1) = ‖p‖ := div_mul_cancel₀ _ hA1.ne'
    nlinarith [mul_le_mul_of_nonneg_right ha hK]
  have hnum : ‖orbit F (k + 1) p‖ + feedback A p ≤
      a (orbit F k p) * (‖orbit F k p‖ + feedback A p) := by
    have h₁ : ‖orbit F (k + 1) p‖ ≤ a (orbit F k p) * ‖orbit F k p‖ + ‖p‖ :=
      (norm_add_le _ _).trans (add_le_add (h.norm_le _) le_rfl)
    linarith
  have hden : a (orbit F k p) * orbitSlope F a p k ≤ orbitSlope F a p (k + 1) := by
    simp only [orbitSlope]; linarith
  calc ceiling F a A p (k + 1)
      ≤ a (orbit F k p) * (‖orbit F k p‖ + feedback A p) /
          (a (orbit F k p) * orbitSlope F a p k) :=
        div_le_div₀ (mul_nonneg ha0.le (add_nonneg (norm_nonneg _) hK)) hnum (mul_pos ha0 hw) hden
    _ = ceiling F a A p k := mul_div_mul_left _ _ ha0.ne'

/-- The usual estimate after `k` iterations, with bailout radius `R`. -/
noncomputable def estimate (F : E → E) (a : E → ℝ) (R : ℝ) (p : E) (k : ℕ) : ℝ :=
  (‖orbit F k p‖ - R) / orbitSlope F a p k

/-- LAW `estimate_ceiling`. The usual estimate at any later iteration is below the ceiling now. -/
theorem estimate_le_ceiling {F : E → E} {a : E → ℝ} {A R : ℝ} (h : Expands F a A) (hR : 0 ≤ R)
    (p : E) {k n : ℕ} (hkn : k ≤ n) : estimate F a R p n ≤ ceiling F a A p k := by
  refine le_trans ?_ (ceiling_antitone h p hkn)
  refine div_le_div_of_nonneg_right ?_ (orbitSlope_pos h p n).le
  have : 0 ≤ feedback A p := div_nonneg (norm_nonneg _) (sub_pos.2 h.one_lt).le
  linarith

/-- LAW `near_stop`. Next to the shape: once the ceiling is below the size that counts as a hit,
no later iteration can say otherwise. -/
theorem near_stop {F : E → E} {a : E → ℝ} {A R ε : ℝ} (h : Expands F a A) (hR : 0 ≤ R) (p : E)
    {k : ℕ} (hk : ceiling F a A p k < ε) : ∀ n, k ≤ n → estimate F a R p n < ε :=
  fun _ hkn => (estimate_le_ceiling h hR p hkn).trans_lt hk

/-- LAW `far_stop`. Far from the shape: once the orbit is past `R + (R + K) / η`, later iterations
can raise the estimate by at most the share `η`. -/
theorem far_stop {F : E → E} {a : E → ℝ} {A R η : ℝ} (h : Expands F a A) (hR : 0 ≤ R)
    (hη : 0 < η) (p : E) {k : ℕ} (hk : R + (R + feedback A p) / η ≤ ‖orbit F k p‖) :
    ∀ n, k ≤ n → estimate F a R p n ≤ (1 + η) * estimate F a R p k := by
  intro n hkn
  refine (estimate_le_ceiling h hR p hkn).trans ?_
  rw [estimate, ceiling, ← mul_div_assoc]
  refine div_le_div_of_nonneg_right ?_ (orbitSlope_pos h p k).le
  have h₁ : (R + feedback A p) / η ≤ ‖orbit F k p‖ - R := by linarith
  rw [div_le_iff₀ hη] at h₁
  linarith

/-! ### The same for the proven step -/

variable {G : E → ℝ → ℝ}

/-- LAW `radius_beats_slope`. The proven radius is never less than step × usual derivative. -/
theorem slope_mul_le_orbitRadius {F : E → E} {a : E → ℝ} {A δ : ℝ} (h : Expands F a A)
    (hG : ∀ x ρ, 0 ≤ ρ → a x * ρ ≤ G x ρ) (hδ : 0 ≤ δ) (p : E) (k : ℕ) :
    δ * orbitSlope F a p k ≤ orbitRadius F G δ p k := by
  induction k with
  | zero => simp [orbitSlope, orbitRadius]
  | succ k ih =>
    have ha0 : 0 ≤ a (orbit F k p) := by linarith [h.le (orbit F k p), h.one_lt]
    have h0 : 0 ≤ orbitRadius F G δ p k :=
      (mul_nonneg hδ (orbitSlope_pos h p k).le).trans ih
    have h₁ := hG (orbit F k p) _ h0
    have h₂ := mul_le_mul_of_nonneg_left ih ha0
    simp only [orbitSlope, orbitRadius]
    linarith [mul_add δ (a (orbit F k p) * orbitSlope F a p k) 1,
      mul_left_comm δ (a (orbit F k p)) (orbitSlope F a p k)]

/-- LAW `give_up`. A step above the ceiling will not be proven at this or any later iteration, so
the check can stop with "no" as early as it stops with "yes". -/
theorem step_hopeless {F : E → E} {a : E → ℝ} {A R δ : ℝ} (h : Expands F a A) (hR : 0 ≤ R)
    (hG : ∀ x ρ, 0 ≤ ρ → a x * ρ ≤ G x ρ) (p : E) {k : ℕ} (hk : ceiling F a A p k ≤ δ) :
    ∀ n, k ≤ n → ¬ R < ‖orbit F n p‖ - orbitRadius F G δ p n := by
  intro n hkn hlt
  have hw := orbitSlope_pos h p n
  have hK : 0 ≤ feedback A p := div_nonneg (norm_nonneg _) (sub_pos.2 h.one_lt).le
  have h₁ : ceiling F a A p n ≤ δ := (ceiling_antitone h p hkn).trans hk
  have hδ : 0 ≤ δ := le_trans (div_nonneg (add_nonneg (norm_nonneg _) hK) hw.le) h₁
  rw [ceiling, div_le_iff₀ hw] at h₁
  linarith [slope_mul_le_orbitRadius h hG hδ p n]

/-- LAW `iterations_needed`. After `k` iterations with `(M + K) / A^k ≤ δ`, an orbit still within
`M` can never prove the step `δ`. Halving the step costs one more iteration when `A = 2`. -/
theorem iterations_needed {F : E → E} {a : E → ℝ} {A R M δ : ℝ} (h : Expands F a A) (hR : 0 ≤ R)
    (hG : ∀ x ρ, 0 ≤ ρ → a x * ρ ≤ G x ρ) (p : E) {k : ℕ} (hM : ‖orbit F k p‖ ≤ M)
    (hk : (M + feedback A p) / A ^ k ≤ δ) :
    ∀ n, k ≤ n → ¬ R < ‖orbit F n p‖ - orbitRadius F G δ p n := by
  refine step_hopeless h hR hG p (le_trans ?_ hk)
  have hK : 0 ≤ feedback A p := div_nonneg (norm_nonneg _) (sub_pos.2 h.one_lt).le
  exact div_le_div₀ (add_nonneg ((norm_nonneg _).trans hM) hK) (by linarith)
    (pow_pos (one_pos.trans h.one_lt) k) (pow_le_orbitSlope h p k)
end Expanding

section Mandelbox
variable {ι : Type*} [Fintype ι]

local notation "V" => EuclideanSpace ℝ ι

/-- The box fold never makes a point larger. -/
theorem norm_boxFold_le {L : ℝ} (hL : 0 ≤ L) (x : V) : ‖boxFold L x‖ ≤ ‖x‖ := by
  have h := growth_box L x (0 : V)
  have h0 : (WithLp.toLp 2 fun i => 2 * max (-L) (min ((0 : V) i) L) - (0 : V) i : V) = 0 := by
    ext i; simp [hL]
  rw [h0, dist_zero_right, dist_zero_right] at h
  exact h

theorem one_le_sphereFactor (m r : ℝ) : 1 ≤ sphereFactor m r := le_max_left _ _

/-- The factor the usual derivative uses. -/
noncomputable def mandelboxSlope (L m s : ℝ) (x : V) : ℝ := |s| * sphereFactor m ‖boxFold L x‖

/-- LAW `mandelbox_expands`. For any scale beyond ±1 and in any dimension. -/
theorem mandelbox_expands {L s : ℝ} (hL : 0 ≤ L) (hs : 1 < |s|) (m : ℝ) :
    Expands (mandelbox L m s : V → V) (mandelboxSlope L m s) |s| where
  one_lt := hs
  le x := le_mul_of_one_le_right (abs_nonneg s) (one_le_sphereFactor m _)
  norm_le x := by
    have hc : 0 ≤ sphereFactor m ‖boxFold L x‖ := zero_le_one.trans (one_le_sphereFactor m _)
    simp only [mandelbox, sphereFold, Function.comp_apply, norm_smul, Real.norm_eq_abs,
      abs_of_nonneg hc, mandelboxSlope, mul_assoc]
    exact mul_le_mul_of_nonneg_left
      (mul_le_mul_of_nonneg_left (norm_boxFold_le hL x) hc) (abs_nonneg s)

/-- The proven growth of the Mandelbox is at least its slope at the point. -/
theorem mandelbox_growth_ge {L m s : ℝ} (hm : 0 < m) (x : V) {ρ : ℝ} (hρ : 0 ≤ ρ) :
    mandelboxSlope L m s x * ρ ≤ |s| * (√(sphereFactor m ‖boxFold L x‖ *
      sphereFactor m (max (‖boxFold L x‖ - ρ) 0)) * ρ) := by
  rw [mandelboxSlope, mul_assoc]
  refine mul_le_mul_of_nonneg_left (mul_le_mul_of_nonneg_right ?_ hρ) (abs_nonneg s)
  set r := ‖boxFold L x‖
  have hc : 0 ≤ sphereFactor m r := zero_le_one.trans (one_le_sphereFactor m _)
  have hanti : sphereFactor m r ≤ sphereFactor m (max (r - ρ) 0) :=
    (sphereFold_isRadial hm).anti (le_max_right _ _)
      (max_le (by linarith) (norm_nonneg _))
  exact Real.le_sqrt_of_sq_le (by rw [sq]; exact mul_le_mul_of_nonneg_left hanti hc)
end Mandelbox

end Threshold
