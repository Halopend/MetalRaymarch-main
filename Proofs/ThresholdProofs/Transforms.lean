import ThresholdProofs.Power
import ThresholdProofs.Chain
import Mathlib.Analysis.SpecialFunctions.Trigonometric.Bounds

/-!
# Growth rules for the transform families

Each law bounds how far apart two points can end up, over the whole step and not only at
its start. A family needs one law; its members are choices of a function or a constant.
-/

namespace Threshold

open scoped RealInnerProductSpace

section Blend
variable {E : Type*} [SeminormedAddCommGroup E] [NormedSpace ℝ E]

/-- LAW `amount_slider`. A transform at partial strength `t` grows by the same mixture. -/
theorem Grows.blend {F : E → E} {G : E → ℝ → ℝ} (hF : Grows F G) {t : ℝ} (h₀ : 0 ≤ t)
    (h₁ : t ≤ 1) : Grows (fun x => (1 - t) • x + t • F x) fun x ρ => (1 - t) * ρ + t * G x ρ := by
  intro x y ρ h
  refine (dist_add_add_le _ _ _ _).trans (add_le_add ?_ ?_)
  · rw [dist_smul₀, Real.norm_of_nonneg (sub_nonneg.2 h₁)]
    exact mul_le_mul_of_nonneg_left h (sub_nonneg.2 h₁)
  · rw [dist_smul₀, Real.norm_of_nonneg h₀]
    exact mul_le_mul_of_nonneg_left (hF x y ρ h) h₀
end Blend

section Mirrors
variable {E : Type*} [NormedAddCommGroup E] [InnerProductSpace ℝ E]

/-- LAW `offset_mirror`. A mirror anywhere in space never increases a distance. -/
theorem planeFold_dist_le {n : E} (hn : ‖n‖ = 1) (c : ℝ) (x y : E) :
    dist (planeFold n c x) (planeFold n c y) ≤ dist x y := by
  have e : ∀ z, planeFold n c z = mirrorFold n (z - c • n) + c • n := fun z => by
    simp only [planeFold, mirrorFold, inner_sub_left, real_inner_smul_left,
      real_inner_self_eq_norm_sq, hn, one_pow, mul_one]
    module
  rw [e, e, dist_add_right]
  simpa using mirrorFold_dist_le hn (x - c • n) (y - c • n)
end Mirrors

section Axes

/-- LAW `per_axis`. If each axis has its own map that never increases a distance, neither
does the whole. -/
theorem axes_dist_le {ι : Type*} [Fintype ι] {f : ι → ℝ → ℝ}
    (hf : ∀ i a b, |f i a - f i b| ≤ |a - b|) (x y : EuclideanSpace ℝ ι) :
    dist (WithLp.toLp 2 fun i => f i (x i) : EuclideanSpace ℝ ι)
      (WithLp.toLp 2 fun i => f i (y i)) ≤ dist x y := by
  rw [EuclideanSpace.dist_eq, EuclideanSpace.dist_eq]
  exact Real.sqrt_le_sqrt (Finset.sum_le_sum fun i _ =>
    pow_le_pow_left₀ dist_nonneg (by simpa only [Real.dist_eq] using hf i (x i) (y i)) 2)

/-- LAW `mirror_wave`. Distance to the nearest multiple of `p`: parallel mirrors for ever.
Hall of mirrors, mirrored tiles, shells and kaleidoscope angles are all this wave. -/
theorem wave_le {p : ℝ} (hp : 0 < p) (a b : ℝ) :
    |(|a - p * round (a / p)|) - (|b - p * round (b / p)|)| ≤ |a - b| := by
  have key : ∀ u v : ℝ, |u - p * round (u / p)| ≤ |v - p * round (v / p)| + |u - v| := by
    intro u v
    have h := round_le (u / p) (round (v / p))
    have e : ∀ k : ℤ, |u - p * k| = p * |u / p - k| := fun k => by
      rw [← abs_of_pos hp, ← abs_mul, abs_of_pos hp, mul_sub, mul_div_cancel₀ _ hp.ne']
    have h₁ : |u - p * round (u / p)| ≤ |u - p * round (v / p)| := by
      rw [e, e]; exact mul_le_mul_of_nonneg_left h hp.le
    refine h₁.trans ?_
    calc |u - p * round (v / p)| = |(v - p * round (v / p)) + (u - v)| := by congr 1; ring
      _ ≤ _ := abs_add_le _ _
  rw [abs_le]
  constructor
  · have := key b a; rw [abs_sub_comm b a] at this; linarith
  · linarith [key a b]
end Axes

section Across
variable {A V : Type*} [NormedAddCommGroup A] [NormedAddCommGroup V]

/-- LAW `across_axis`. A map of only some of the coordinates stretches by its own stretch,
or by 1 if that is less. -/
theorem across_dist_le {F : V → V} {K : ℝ} {x y : WithLp 2 (A × V)}
    (h : dist (F x.snd) (F y.snd) ≤ K * dist x.snd y.snd) :
    dist (WithLp.toLp 2 (x.fst, F x.snd) : WithLp 2 (A × V)) (WithLp.toLp 2 (y.fst, F y.snd)) ≤
      max 1 K * dist x y := by
  refine le_of_sq_le_sq ?_ (by positivity)
  rw [mul_pow, WithLp.prod_dist_eq_of_L2, WithLp.prod_dist_eq_of_L2,
    Real.sq_sqrt (by positivity), Real.sq_sqrt (by positivity), mul_add]
  have h₁ : (1 : ℝ) ≤ max 1 K ^ 2 := one_le_pow₀ (le_max_left _ _)
  refine add_le_add (le_mul_of_one_le_left (sq_nonneg _) h₁) ?_
  rw [← mul_pow]
  exact pow_le_pow_left₀ dist_nonneg
    (h.trans (mul_le_mul_of_nonneg_right (le_max_right _ _) dist_nonneg)) 2
end Across

section Turns

theorem norm_exp_sub_exp_le (a b : ℝ) :
    ‖Complex.exp (Complex.I * a) - Complex.exp (Complex.I * b)‖ ≤ |a - b| := by
  have e : Complex.exp (Complex.I * a) - Complex.exp (Complex.I * b)
      = Complex.exp (Complex.I * b) * (Complex.exp (Complex.I * ((a - b : ℝ) : ℂ)) - 1) := by
    rw [mul_sub, ← Complex.exp_add, mul_one]
    congr 2; push_cast; ring
  rw [e, norm_mul, mul_comm Complex.I (b : ℂ), Complex.norm_exp_ofReal_mul_I, one_mul]
  exact (Real.norm_exp_I_mul_ofReal_sub_one_le).trans (le_of_eq (Real.norm_eq_abs _))

/-- Turn the plane part of `x` by the angle `α`. -/
noncomputable def turnBy (α : ℝ) (x : WithLp 2 (ℝ × ℂ)) : WithLp 2 (ℝ × ℂ) :=
  WithLp.toLp 2 (x.fst, Complex.exp (Complex.I * α) * x.snd)

theorem turn_plane_le (α β : ℝ) (h g : ℂ) :
    ‖Complex.exp (Complex.I * α) * h - Complex.exp (Complex.I * β) * g‖ ≤
      ‖h - g‖ + |α - β| * ‖h‖ := by
  have e : Complex.exp (Complex.I * α) * h - Complex.exp (Complex.I * β) * g
      = Complex.exp (Complex.I * β) * (h - g)
        + (Complex.exp (Complex.I * α) - Complex.exp (Complex.I * β)) * h := by ring
  rw [e]
  refine (norm_add_le _ _).trans (add_le_add (le_of_eq ?_) ?_)
  · rw [norm_mul, mul_comm Complex.I (β : ℂ), Complex.norm_exp_ofReal_mul_I, one_mul]
  · rw [norm_mul]; exact mul_le_mul_of_nonneg_right (norm_exp_sub_exp_le α β) (norm_nonneg _)

/-- LAW `twist`. A turn that grows along the axis at rate `k` stretches by at most
`(X + √(X² + 4)) / 2`, `X = |k| ·` (distance from the axis), measured at the start point
alone. It is a true bound for steps of any length. -/
theorem twist_dist_le (k : ℝ) (x y : WithLp 2 (ℝ × ℂ)) :
    dist (turnBy (k * x.fst) x) (turnBy (k * y.fst) y) ≤
      ((|k| * ‖x.snd‖ + √((|k| * ‖x.snd‖) ^ 2 + 4)) / 2) * dist x y := by
  set X := |k| * ‖x.snd‖ with hX
  have hX0 : 0 ≤ X := by positivity
  set σ := (X + √(X ^ 2 + 4)) / 2 with hσ
  have hroot := Real.sq_sqrt (show 0 ≤ X ^ 2 + 4 by positivity)
  have hσ0 : 0 < σ := by
    have : 0 < √(X ^ 2 + 4) := Real.sqrt_pos.2 (by positivity)
    positivity
  have hσ2 : σ ^ 2 = 1 + X * σ := by rw [hσ]; nlinarith
  refine le_of_sq_le_sq ?_ (mul_nonneg hσ0.le dist_nonneg)
  rw [mul_pow, WithLp.prod_dist_eq_of_L2, WithLp.prod_dist_eq_of_L2,
    Real.sq_sqrt (by positivity), Real.sq_sqrt (by positivity)]
  have h₁ := turn_plane_le (k * x.fst) (k * y.fst) x.snd y.snd
  rw [← mul_sub, abs_mul] at h₁
  have h₂ : dist (turnBy (k * x.fst) x).snd (turnBy (k * y.fst) y).snd ≤
      dist x.snd y.snd + X * dist x.fst y.fst := by
    rw [dist_eq_norm, dist_eq_norm, Real.dist_eq]
    refine h₁.trans (le_of_eq ?_); rw [hX]; ring
  have h₃ : dist (turnBy (k * x.fst) x).fst (turnBy (k * y.fst) y).fst = dist x.fst y.fst := rfl
  rw [h₃]
  set z := dist x.fst y.fst
  set w := dist x.snd y.snd
  have h₄ := pow_le_pow_left₀ dist_nonneg h₂ 2
  have key : σ * (σ ^ 2 * (z ^ 2 + w ^ 2) - z ^ 2 - (w + X * z) ^ 2) = X * (z - σ * w) ^ 2 := by
    linear_combination (σ * (z ^ 2 + w ^ 2) + X * z ^ 2) * hσ2
  have : 0 ≤ σ ^ 2 * (z ^ 2 + w ^ 2) - z ^ 2 - (w + X * z) ^ 2 := by
    refine nonneg_of_mul_nonneg_right (a := σ) ?_ hσ0
    rw [key]; positivity
  linarith

/-- LAW `any_turn`. A turn by any angle that varies by at most `a` per unit of distance. -/
theorem turn_dist_le {α β a : ℝ} (ha : 0 ≤ a) {x y : WithLp 2 (ℝ × ℂ)}
    (hα : |α - β| ≤ a * dist x y) :
    dist (turnBy α x) (turnBy β y) ≤ (1 + a * ‖x.snd‖) * dist x y := by
  have h₁ := (turn_plane_le α β x.snd y.snd).trans
    (add_le_add le_rfl (mul_le_mul_of_nonneg_right hα (norm_nonneg x.snd)))
  have hd : dist x y ^ 2 = dist x.fst y.fst ^ 2 + ‖x.snd - y.snd‖ ^ 2 := by
    rw [WithLp.prod_dist_eq_of_L2, Real.sq_sqrt (by positivity), dist_eq_norm x.snd]
  have hT : dist (turnBy α x) (turnBy β y) ^ 2 = dist x.fst y.fst ^ 2 +
      ‖Complex.exp (Complex.I * α) * x.snd - Complex.exp (Complex.I * β) * y.snd‖ ^ 2 := by
    rw [WithLp.prod_dist_eq_of_L2, Real.sq_sqrt (by positivity), dist_eq_norm (turnBy α x).snd]
    rfl
  have hD : 0 ≤ dist x y := dist_nonneg
  have hw : ‖x.snd - y.snd‖ ≤ dist x y := by
    refine le_of_sq_le_sq ?_ hD
    rw [hd]; exact le_add_of_nonneg_left (sq_nonneg _)
  have hE : 0 ≤ a * dist x y * ‖x.snd‖ := by positivity
  refine le_of_sq_le_sq ?_ (by positivity)
  have h₂ := pow_le_pow_left₀ (norm_nonneg _) h₁ 2
  rw [hT]
  generalize dist x y = D at *
  generalize ‖x.snd - y.snd‖ = w at *
  have : (1 + a * ‖x.snd‖) * D = D + a * D * ‖x.snd‖ := by ring
  rw [this]
  generalize a * D * ‖x.snd‖ = e at *
  nlinarith [mul_le_mul_of_nonneg_right hw hE]

/-- The smooth step used by Vortex and other falloffs changes at most 1.5 per unit. -/
theorem smoothstep_le {s t : ℝ} (hs₀ : 0 ≤ s) (hs₁ : s ≤ 1) (ht₀ : 0 ≤ t) (ht₁ : t ≤ 1) :
    |(3 * s ^ 2 - 2 * s ^ 3) - (3 * t ^ 2 - 2 * t ^ 3)| ≤ 3 / 2 * |s - t| := by
  have e : (3 * s ^ 2 - 2 * s ^ 3) - (3 * t ^ 2 - 2 * t ^ 3)
      = (3 * (s + t) - 2 * (s ^ 2 + s * t + t ^ 2)) * (s - t) := by ring
  rw [e, abs_mul]
  refine mul_le_mul_of_nonneg_right ?_ (abs_nonneg _)
  rw [abs_le]
  constructor
  · nlinarith [mul_nonneg hs₀ (sub_nonneg.2 hs₁), mul_nonneg ht₀ (sub_nonneg.2 ht₁),
      mul_nonneg hs₀ (sub_nonneg.2 ht₁), mul_nonneg ht₀ (sub_nonneg.2 hs₁)]
  · nlinarith [sq_nonneg (s + t - 1), sq_nonneg (s - t)]
end Turns

section Ripple
variable {E : Type*} [NormedAddCommGroup E] [InnerProductSpace ℝ E]

/-- LAW `ripple`. A sine wave of height `s` and frequency `f` stretches by at most `1 + |s·f|`. -/
theorem ripple_dist_le {n : E} (hn : ‖n‖ = 1) (s f φ : ℝ) (x y : E) :
    dist (x + (s * Real.sin (f * ⟪x, n⟫ + φ)) • n) (y + (s * Real.sin (f * ⟪y, n⟫ + φ)) • n) ≤
      (1 + |s * f|) * dist x y := by
  refine (dist_add_add_le _ _ _ _).trans ?_
  rw [add_mul, one_mul]
  refine add_le_add le_rfl ?_
  rw [dist_eq_norm, ← sub_smul, norm_smul, hn, mul_one, ← mul_sub, norm_mul]
  have h₁ : |Real.sin (f * ⟪x, n⟫ + φ) - Real.sin (f * ⟪y, n⟫ + φ)| ≤ |f| * dist x y := by
    have h := Real.abs_sin_sub_sin_le (f * ⟪x, n⟫ + φ) (f * ⟪y, n⟫ + φ)
    refine h.trans ?_
    have e : f * ⟪x, n⟫ + φ - (f * ⟪y, n⟫ + φ) = f * ⟪x - y, n⟫ := by rw [inner_sub_left]; ring
    rw [e, abs_mul, dist_eq_norm]
    refine mul_le_mul_of_nonneg_left ?_ (abs_nonneg _)
    simpa [hn] using abs_real_inner_le_norm (x - y) n
  rw [abs_mul, mul_assoc]
  exact mul_le_mul_of_nonneg_left h₁ (abs_nonneg _)
end Ripple

section Bend
variable {V : Type*} [NormedAddCommGroup V] [InnerProductSpace ℝ V]

/-- LAW `bend`. The point at height `a` along the axis is carried round by the angle
`k · r`. With `r e` its position across the axis, the stretch is at most
`√(1 + (1 + k·|a|)²)`, again measured at the start point alone. -/
theorem bend_dist_le {k : ℝ} (hk : 0 ≤ k) {a b r s : ℝ} (hr : 0 ≤ r) (hs : 0 ≤ s) {e f : V}
    (he : ‖e‖ = 1) (hf : ‖f‖ = 1) :
    dist (WithLp.toLp 2 (a * Real.cos (k * r), (r + a * Real.sin (k * r)) • e) : WithLp 2 (ℝ × V))
      (WithLp.toLp 2 (b * Real.cos (k * s), (s + b * Real.sin (k * s)) • f)) ≤
      √(1 + (1 + k * |a|) ^ 2) * dist (polar ⟨a, r⟩ e) (polar ⟨b, s⟩ f) := by
  -- the turning direction, as a point of the unit sphere
  let w : ℝ → V → WithLp 2 (ℝ × V) := fun t g => polar ⟨Real.cos (k * t), Real.sin (k * t)⟩ g
  let q : ℝ → V → WithLp 2 (ℝ × V) := fun t g => WithLp.toLp 2 (0, t • g)
  have hw1 : ‖w s f‖ = 1 := by
    have : ‖w s f‖ ^ 2 = 1 := by
      rw [WithLp.prod_norm_sq_eq_of_L2]
      change ‖Real.cos (k * s)‖ ^ 2 + ‖Real.sin (k * s) • f‖ ^ 2 = 1
      rw [norm_smul, hf, mul_one, Real.norm_eq_abs, Real.norm_eq_abs, sq_abs, sq_abs]
      exact Real.cos_sq_add_sin_sq _
    nlinarith [norm_nonneg (w s f)]
  have hq : ‖q r e - q s f‖ = ‖r • e - s • f‖ := by
    have : ‖q r e - q s f‖ ^ 2 = ‖r • e - s • f‖ ^ 2 := by
      rw [WithLp.prod_norm_sq_eq_of_L2]; simp [q]
    exact (sq_eq_sq₀ (norm_nonneg _) (norm_nonneg _)).1 this
  have hrs : ‖r • e - s • f‖ ^ 2 = (r - s) ^ 2 + r * s * ‖e - f‖ ^ 2 := by
    rw [norm_sub_sq_real, norm_sub_sq_real, norm_smul, norm_smul, he, hf, real_inner_smul_left,
      real_inner_smul_right, Real.norm_of_nonneg hr, Real.norm_of_nonneg hs]
    ring
  have hww : ‖w r e - w s f‖ ≤ k * ‖r • e - s • f‖ := by
    refine le_of_sq_le_sq ?_ (mul_nonneg hk (norm_nonneg _))
    rw [← dist_eq_norm, dist_polar_sq he hf, mul_pow, hrs, mul_add]
    refine add_le_add ?_ ?_
    · have h := norm_exp_sub_exp_le (k * r) (k * s)
      have ex : ∀ t : ℝ, Complex.exp (Complex.I * t) = ⟨Real.cos t, Real.sin t⟩ := fun t => by
        rw [mul_comm]; apply Complex.ext <;> simp [Complex.exp_ofReal_mul_I_re, Complex.exp_ofReal_mul_I_im]
      rw [ex, ex, ← mul_sub, abs_mul, abs_of_nonneg hk] at h
      have := pow_le_pow_left₀ (norm_nonneg _) h 2
      rwa [mul_pow, sq_abs] at this
    · have hsin : ∀ t : ℝ, 0 ≤ t → |Real.sin (k * t)| ≤ k * t := fun t ht =>
        (Real.abs_sin_le_abs).trans (le_of_eq (abs_of_nonneg (mul_nonneg hk ht)))
      have h₁ : Real.sin (k * r) * Real.sin (k * s) ≤ (k * r) * (k * s) := by
        refine (le_abs_self _).trans ?_
        rw [abs_mul]
        exact mul_le_mul (hsin r hr) (hsin s hs) (abs_nonneg _) (mul_nonneg hk hr)
      calc _ ≤ (k * r) * (k * s) * ‖e - f‖ ^ 2 := mul_le_mul_of_nonneg_right h₁ (sq_nonneg _)
        _ = _ := by ring
  have hdist : dist (polar ⟨a, r⟩ e) (polar ⟨b, s⟩ f) ^ 2 = (a - b) ^ 2 + ‖r • e - s • f‖ ^ 2 := by
    rw [WithLp.prod_dist_eq_of_L2, Real.sq_sqrt (by positivity), Real.dist_eq, sq_abs, dist_eq_norm]
    rfl
  have split : (WithLp.toLp 2 (a * Real.cos (k * r), (r + a * Real.sin (k * r)) • e) :
      WithLp 2 (ℝ × V)) - WithLp.toLp 2 (b * Real.cos (k * s), (s + b * Real.sin (k * s)) • f)
      = (q r e - q s f) + ((a - b) • w s f + a • (w r e - w s f)) := by
    apply (WithLp.equiv 2 (ℝ × V)).injective
    refine Prod.ext ?_ ?_
    · show a * Real.cos (k * r) - b * Real.cos (k * s) = (0 - 0) + ((a - b) * Real.cos (k * s)
        + a * (Real.cos (k * r) - Real.cos (k * s)))
      ring
    · show (r + a * Real.sin (k * r)) • e - (s + b * Real.sin (k * s)) • f = (r • e - s • f)
        + ((a - b) • (Real.sin (k * s) • f) + a • (Real.sin (k * r) • e - Real.sin (k * s) • f))
      module
  set D := ‖r • e - s • f‖ with hD
  have hbound : ‖(q r e - q s f) + ((a - b) • w s f + a • (w r e - w s f))‖ ≤
      |a - b| + (1 + k * |a|) * D := by
    refine (norm_add_le _ _).trans ?_
    rw [hq]
    have h₁ : ‖(a - b) • w s f + a • (w r e - w s f)‖ ≤ |a - b| + |a| * (k * D) := by
      refine (norm_add_le _ _).trans (add_le_add ?_ ?_)
      · rw [norm_smul, hw1, mul_one, Real.norm_eq_abs]
      · rw [norm_smul, Real.norm_eq_abs]; exact mul_le_mul_of_nonneg_left hww (abs_nonneg _)
    linarith
  rw [dist_eq_norm, split]
  refine hbound.trans (le_of_sq_le_sq ?_ (by positivity))
  rw [mul_pow, Real.sq_sqrt (by positivity), hdist, ← sq_abs (a - b)]
  nlinarith [sq_nonneg (|a - b| * (1 + k * |a|) - D)]
end Bend

section Inversion
variable {E : Type*} [NormedAddCommGroup E] [InnerProductSpace ℝ E]

/-- LAW `inversion`. Inversion in a sphere of radius `R`, for a ball that does not reach the
centre. Every Möbius map is this between two similarities, so it covers them all. -/
theorem inversion_dist_le (R : ℝ) {x y : E} {ρ : ℝ} (h : dist x y ≤ ρ) (hr : ρ < ‖x‖) :
    dist ((R / ‖x‖) ^ 2 • x) ((R / ‖y‖) ^ 2 • y) ≤ R ^ 2 / (‖x‖ * (‖x‖ - ρ)) * ρ := by
  have hρ : 0 ≤ ρ := dist_nonneg.trans h
  have hx : 0 < ‖x‖ := hρ.trans_lt hr
  have hd := sub_pos.2 hr
  have hy : ‖x‖ - ρ ≤ ‖y‖ := by
    have := norm_sub_norm_le x y
    rw [← dist_eq_norm] at this; linarith
  rw [dist_div_norm_sq_smul (norm_pos_iff.1 hx) (norm_pos_iff.1 (hd.trans_le hy))]
  exact mul_le_mul (div_le_div_of_nonneg_left (sq_nonneg _) (mul_pos hx hd)
    (mul_le_mul_of_nonneg_left hy hx.le)) h dist_nonneg (by positivity)
end Inversion

/-- LAW `cut`. A transform that tears space is only trusted up to its nearest tear: a step no
longer than the distance to it is safe if it is safe on this side. -/
theorem step_to_cut {X Y : Type*} [PseudoMetricSpace X] {F : X → Y} {U : Set X} {S : Set Y}
    {x : X} {δ g : ℝ} (hU : ∀ y, dist x y < g → y ∈ U)
    (hδ : ∀ y ∈ U, dist x y < δ → F y ∉ S) (y : X) (hy : dist x y < min δ g) : F y ∉ S :=
  hδ y (hU y (hy.trans_le (min_le_right _ _))) (hy.trans_le (min_le_left _ _))

end Threshold
