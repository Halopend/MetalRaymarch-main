import ThresholdProofs.Iterated
import Mathlib.Analysis.Normed.Lp.ProdLp
import Mathlib.Analysis.Complex.Norm

/-!
# Powers: Mandelbrot, quaternion Julia and Mandelbulb shapes

A power in any normed algebra (complex numbers, quaternions) takes a ball of radius
`ρ` at size `r` to one of radius `(r + ρ)^n - r^n`. The Mandelbulb's power is not of that kind:
it also turns the point around an axis, and near that axis it stretches up to `n` times
more. The usual derivative leaves that factor out.
-/

namespace Threshold

open scoped RealInnerProductSpace

section Algebra
variable {A : Type*} [NormedRing A] [NormOneClass A]

/-- `r^n + r^(n-1)·M + … + M^n`: how steep the power `n + 1` is between radii `r` and `M`. -/
def powSlope (r M : ℝ) : ℕ → ℝ
  | 0 => 1
  | n + 1 => r ^ (n + 1) + powSlope r M n * M

theorem powSlope_nonneg {r M : ℝ} (hr : 0 ≤ r) (hM : 0 ≤ M) (n : ℕ) : 0 ≤ powSlope r M n := by
  induction n with
  | zero => exact zero_le_one
  | succ n ih => exact add_nonneg (pow_nonneg hr _) (mul_nonneg ih hM)

/-- The slope in closed form: `slope · ρ = (r + ρ)^(n+1) - r^(n+1)`. -/
theorem powSlope_mul (r ρ : ℝ) (n : ℕ) :
    powSlope r (r + ρ) n * ρ = (r + ρ) ^ (n + 1) - r ^ (n + 1) := by
  induction n with
  | zero => simp [powSlope]
  | succ n ih =>
    have : powSlope r (r + ρ) (n + 1) * ρ
        = r ^ (n + 1) * ρ + powSlope r (r + ρ) n * ρ * (r + ρ) := by simp only [powSlope]; ring
    rw [this, ih]; ring

/-- LAW `power_pair`. The difference of two powers. -/
theorem norm_pow_sub_pow_le {a b : A} {r M : ℝ} (ha : ‖a‖ ≤ r) (hb : ‖b‖ ≤ M) (n : ℕ) :
    ‖a ^ (n + 1) - b ^ (n + 1)‖ ≤ powSlope r M n * ‖a - b‖ := by
  have hr : 0 ≤ r := (norm_nonneg a).trans ha
  have hM : 0 ≤ M := (norm_nonneg b).trans hb
  induction n with
  | zero => simp [powSlope]
  | succ n ih =>
    have e : a ^ (n + 1 + 1) - b ^ (n + 1 + 1)
        = a ^ (n + 1) * (a - b) + (a ^ (n + 1) - b ^ (n + 1)) * b := by
      rw [pow_succ a (n + 1), pow_succ b (n + 1)]; noncomm_ring
    have h₁ : ‖a ^ (n + 1) * (a - b)‖ ≤ r ^ (n + 1) * ‖a - b‖ :=
      (norm_mul_le _ _).trans (mul_le_mul_of_nonneg_right
        ((norm_pow_le a _).trans (pow_le_pow_left₀ (norm_nonneg _) ha _)) (norm_nonneg _))
    have h₂ : ‖(a ^ (n + 1) - b ^ (n + 1)) * b‖ ≤ powSlope r M n * ‖a - b‖ * M :=
      (norm_mul_le _ _).trans (mul_le_mul ih hb (norm_nonneg _)
        (mul_nonneg (powSlope_nonneg hr hM n) (norm_nonneg _)))
    rw [e]
    refine (norm_add_le _ _).trans ((add_le_add h₁ h₂).trans (le_of_eq ?_))
    simp only [powSlope]; ring

/-- LAW `grows_power`. Powers in the complex numbers, the quaternions, or any other
normed algebra: the ball grows to exactly the difference of the powers of its radii. -/
theorem grows_pow (n : ℕ) : Grows (fun a : A => a ^ (n + 1)) fun a ρ =>
    (‖a‖ + ρ) ^ (n + 1) - ‖a‖ ^ (n + 1) := by
  intro a b ρ h
  rw [dist_eq_norm] at h ⊢
  have hρ : 0 ≤ ρ := (norm_nonneg _).trans h
  have hb : ‖b‖ ≤ ‖a‖ + ρ := by linarith [norm_sub_norm_le b a, norm_sub_rev a b]
  beta_reduce
  rw [← powSlope_mul]
  exact (norm_pow_sub_pow_le le_rfl hb n).trans (mul_le_mul_of_nonneg_left h
    (powSlope_nonneg (norm_nonneg _) (by positivity) n))
end Algebra

/-- The height above the axis of `u ^ n` grows at most `n` times faster than `u`'s own. -/
theorem abs_im_pow_le (u : ℂ) (n : ℕ) :
    |(u ^ (n + 1)).im| ≤ (n + 1) * ‖u‖ ^ n * |u.im| := by
  induction n with
  | zero => simp
  | succ n ih =>
    rw [pow_succ, Complex.mul_im]
    have h₁ : |(u ^ (n + 1)).re * u.im| ≤ ‖u‖ ^ (n + 1) * |u.im| := by
      rw [abs_mul, ← norm_pow]
      exact mul_le_mul_of_nonneg_right (Complex.abs_re_le_norm _) (abs_nonneg _)
    have h₂ : |(u ^ (n + 1)).im * u.re| ≤ (n + 1) * ‖u‖ ^ n * |u.im| * ‖u‖ := by
      rw [abs_mul]
      exact mul_le_mul ih (Complex.abs_re_le_norm _) (abs_nonneg _) (by positivity)
    refine (abs_add_le _ _).trans ((add_le_add h₁ h₂).trans (le_of_eq ?_))
    push_cast; ring

section Polar
variable {V : Type*} [NormedAddCommGroup V] [InnerProductSpace ℝ V]

/-- A point given by its position `u` in the half-plane through the axis (along the axis,
distance from it) and its direction `e` around the axis. -/
noncomputable def polar (u : ℂ) (e : V) : WithLp 2 (ℝ × V) := WithLp.toLp 2 (u.re, u.im • e)

theorem dist_polar_sq {u v : ℂ} {e f : V} (he : ‖e‖ = 1) (hf : ‖f‖ = 1) :
    dist (polar u e) (polar v f) ^ 2 = ‖u - v‖ ^ 2 + u.im * v.im * ‖e - f‖ ^ 2 := by
  have h₁ : ‖u.im • e - v.im • f‖ ^ 2 = u.im ^ 2 + v.im ^ 2 - 2 * (u.im * v.im) * ⟪e, f⟫ := by
    rw [norm_sub_sq_real, norm_smul, norm_smul, he, hf, real_inner_smul_left,
      real_inner_smul_right, Real.norm_eq_abs, Real.norm_eq_abs, mul_one, mul_one, sq_abs, sq_abs]
    ring
  have h₂ : ‖e - f‖ ^ 2 = 2 - 2 * ⟪e, f⟫ := by rw [norm_sub_sq_real, he, hf]; ring
  have h₃ : ‖u - v‖ ^ 2 = (u.re - v.re) ^ 2 + (u.im - v.im) ^ 2 := by
    rw [Complex.sq_norm, Complex.normSq_apply, Complex.sub_re, Complex.sub_im]; ring
  have h₄ : dist (polar u e) (polar v f) ^ 2 = (u.re - v.re) ^ 2 + ‖u.im • e - v.im • f‖ ^ 2 := by
    rw [WithLp.prod_dist_eq_of_L2, Real.sq_sqrt (by positivity), dist_eq_norm, dist_eq_norm,
      Real.norm_eq_abs, sq_abs]
    rfl
  rw [h₄, h₁, h₂, h₃]; ring

/-- LAW `axis_map`. Move the half-plane part (`u` to `u'`) and map the direction by `T`.
`T` may be any map of directions with stretch `m`, so the law climbs one dimension at a time. -/
theorem dist_polar_le {T : V → V} {m K κ₁ κ₂ : ℝ} {u v u' v' : ℂ} {e f : V}
    (he : ‖e‖ = 1) (hf : ‖f‖ = 1) (hTe : ‖T e‖ = 1) (hTf : ‖T f‖ = 1)
    (hT : ‖T e - T f‖ ≤ m * ‖e - f‖) (hu : 0 ≤ u.im) (hv : 0 ≤ v.im)
    (hκu : |u'.im| ≤ κ₁ * u.im) (hκv : |v'.im| ≤ κ₂ * v.im)
    (hκ₁ : 0 ≤ κ₁) (hκ₂ : 0 ≤ κ₂) (hK : 0 ≤ K)
    (h₁ : ‖u' - v'‖ ≤ K * ‖u - v‖) (h₂ : m ^ 2 * (κ₁ * κ₂) ≤ K ^ 2) :
    dist (polar u' (T e)) (polar v' (T f)) ≤ K * dist (polar u e) (polar v f) := by
  refine le_of_sq_le_sq ?_ (mul_nonneg hK dist_nonneg)
  rw [mul_pow, dist_polar_sq hTe hTf, dist_polar_sq he hf, mul_add]
  refine add_le_add ?_ ?_
  · rw [← mul_pow]; exact pow_le_pow_left₀ (norm_nonneg _) h₁ 2
  · have a₁ : u'.im * v'.im ≤ κ₁ * κ₂ * (u.im * v.im) := by
      refine (le_abs_self _).trans ?_
      rw [abs_mul]
      exact (mul_le_mul hκu hκv (abs_nonneg _) (mul_nonneg hκ₁ hu)).trans (le_of_eq (by ring))
    have a₂ : ‖T e - T f‖ ^ 2 ≤ m ^ 2 * ‖e - f‖ ^ 2 := by
      rw [← mul_pow]; exact pow_le_pow_left₀ (norm_nonneg _) hT 2
    calc _ ≤ κ₁ * κ₂ * (u.im * v.im) * (m ^ 2 * ‖e - f‖ ^ 2) :=
          mul_le_mul a₁ a₂ (sq_nonneg _) (by positivity)
      _ = m ^ 2 * (κ₁ * κ₂) * (u.im * v.im * ‖e - f‖ ^ 2) := by ring
      _ ≤ K ^ 2 * (u.im * v.im * ‖e - f‖ ^ 2) := mul_le_mul_of_nonneg_right h₂ (by positivity)
end Polar

section Mandelbulb

/-- Direction around the axis; on the axis itself any choice gives the same picture. -/
noncomputable def dirOf (h : ℂ) : ℂ := if h = 0 then 1 else (‖h‖⁻¹ : ℝ) • h

theorem norm_dirOf (h : ℂ) : ‖dirOf h‖ = 1 := by
  unfold dirOf
  split_ifs with h0
  · simp
  · rw [norm_smul, norm_inv, norm_norm, inv_mul_cancel₀ (norm_ne_zero_iff.2 h0)]

/-- Position in the half-plane through the axis. -/
noncomputable def halfPlane (x : WithLp 2 (ℝ × ℂ)) : ℂ := ⟨x.fst, ‖x.snd‖⟩

theorem polar_halfPlane (x : WithLp 2 (ℝ × ℂ)) : polar (halfPlane x) (dirOf x.snd) = x := by
  have : ‖x.snd‖ • dirOf x.snd = x.snd := by
    unfold dirOf
    split_ifs with h
    · simp [h]
    · rw [smul_smul, mul_inv_cancel₀ (norm_ne_zero_iff.2 h), one_smul]
  simp only [polar, halfPlane, this]
  rfl

theorem norm_halfPlane (x : WithLp 2 (ℝ × ℂ)) : ‖halfPlane x‖ = ‖x‖ := by
  rw [← sq_eq_sq₀ (norm_nonneg _) (norm_nonneg _), Complex.sq_norm, Complex.normSq_apply,
    WithLp.prod_norm_sq_eq_of_L2, Real.norm_eq_abs, sq_abs]
  simp only [halfPlane]; ring

/-- The Mandelbulb's power: multiply both angles by `n + 1`, raise the radius to it. -/
noncomputable def bulbPower (n : ℕ) (x : WithLp 2 (ℝ × ℂ)) : WithLp 2 (ℝ × ℂ) :=
  polar (halfPlane x ^ (n + 1)) (dirOf x.snd ^ (n + 1))

/-- The extra stretch near the axis, for a point of size at most `M` and at least `h` from
the axis: `1` far from it, up to `n + 1` on it. -/
noncomputable def axisFactor (n : ℕ) (M h : ℝ) : ℝ := if 0 < h then min (n + 1) (M / h) else n + 1

theorem axisFactor_nonneg (n : ℕ) {M h : ℝ} (hM : 0 ≤ M) : 0 ≤ axisFactor n M h := by
  unfold axisFactor
  split_ifs with h0
  · exact le_min (by positivity) (div_nonneg hM h0.le)
  · positivity

theorem abs_im_pow_le_axis (n : ℕ) {u : ℂ} {M h : ℝ} (hu : 0 ≤ u.im) (huM : ‖u‖ ≤ M)
    (hh : h ≤ u.im) : |(u ^ (n + 1)).im| ≤ M ^ n * axisFactor n M h * u.im := by
  have hM : 0 ≤ M := (norm_nonneg _).trans huM
  have g₁ : |(u ^ (n + 1)).im| ≤ M ^ n * (n + 1) * u.im := by
    refine (abs_im_pow_le u n).trans ?_
    rw [abs_of_nonneg hu, mul_comm (M ^ n)]
    exact mul_le_mul_of_nonneg_right (mul_le_mul_of_nonneg_left
      (pow_le_pow_left₀ (norm_nonneg _) huM n) (by positivity)) hu
  unfold axisFactor
  split_ifs with h0
  · rcases min_choice ((n : ℝ) + 1) (M / h) with hc | hc <;> rw [hc]
    · exact g₁
    · refine (Complex.abs_im_le_norm _).trans ?_
      rw [norm_pow]
      calc ‖u‖ ^ (n + 1) ≤ M ^ (n + 1) := pow_le_pow_left₀ (norm_nonneg _) huM _
        _ = M ^ n * (M / h) * h := by rw [mul_assoc, div_mul_cancel₀ _ h0.ne', pow_succ]
        _ ≤ _ := mul_le_mul_of_nonneg_left hh (by positivity)
  · exact g₁

/-- The Mandelbulb's stretch over a ball: the steeper of "outwards" and "around the axis". -/
noncomputable def bulbStretch (n : ℕ) (x : WithLp 2 (ℝ × ℂ)) (ρ : ℝ) : ℝ :=
  max (powSlope ‖x‖ (‖x‖ + ρ) n) ((n + 1) * √(‖x‖ ^ n * axisFactor n ‖x‖ ‖x.snd‖ *
    ((‖x‖ + ρ) ^ n * axisFactor n (‖x‖ + ρ) (‖x.snd‖ - ρ))))

/-- LAW `bulb_grows`. With `formula_step` this is a proven step for the Mandelbulb. -/
theorem bulbPower_grows (n : ℕ) : Grows (bulbPower n) fun x ρ => bulbStretch n x ρ * ρ := by
  intro x y ρ h
  have hρ : 0 ≤ ρ := dist_nonneg.trans h
  have hx0 := norm_nonneg x
  have hy : ‖y‖ ≤ ‖x‖ + ρ := by
    have := norm_sub_norm_le y x
    rw [← dist_eq_norm, dist_comm] at this; linarith
  have hsnd : ‖x.snd‖ - ρ ≤ ‖y.snd‖ := by
    have h₁ : ‖(x - y).snd‖ ≤ ‖x - y‖ := WithLp.norm_snd_le _ _
    have h₂ := norm_sub_norm_le x.snd y.snd
    have h₃ : (x - y).snd = x.snd - y.snd := rfl
    rw [dist_eq_norm] at h
    rw [h₃] at h₁; linarith
  have hslope := powSlope_nonneg hx0 (show 0 ≤ ‖x‖ + ρ by positivity) n
  have hK : 0 ≤ bulbStretch n x ρ := hslope.trans (le_max_left _ _)
  have hκ₁ : 0 ≤ ‖x‖ ^ n * axisFactor n ‖x‖ ‖x.snd‖ :=
    mul_nonneg (by positivity) (axisFactor_nonneg n hx0)
  have hκ₂ : 0 ≤ (‖x‖ + ρ) ^ n * axisFactor n (‖x‖ + ρ) (‖x.snd‖ - ρ) :=
    mul_nonneg (by positivity) (axisFactor_nonneg n (by positivity))
  have hpow : ∀ z : ℂ, ‖dirOf z ^ (n + 1)‖ = 1 := fun z => by rw [norm_pow, norm_dirOf, one_pow]
  have hone : powSlope 1 1 n = n + 1 := by
    clear * -
    induction n with
    | zero => simp [powSlope]
    | succ n ih => simp only [powSlope, ih]; push_cast; ring
  have hdir := norm_pow_sub_pow_le (norm_dirOf x.snd).le (norm_dirOf y.snd).le n
  rw [hone] at hdir
  have key := dist_polar_le (T := fun e : ℂ => e ^ (n + 1)) (m := n + 1)
    (u' := halfPlane x ^ (n + 1)) (v' := halfPlane y ^ (n + 1))
    (K := bulbStretch n x ρ) (u := halfPlane x) (v := halfPlane y)
    (norm_dirOf x.snd) (norm_dirOf y.snd) (hpow _) (hpow _) hdir
    (norm_nonneg x.snd) (norm_nonneg y.snd)
    (abs_im_pow_le_axis n (norm_nonneg x.snd) (norm_halfPlane x).le le_rfl)
    (abs_im_pow_le_axis n (norm_nonneg y.snd) ((norm_halfPlane y).trans_le hy) hsnd)
    hκ₁ hκ₂ hK
    ((norm_pow_sub_pow_le (norm_halfPlane x).le ((norm_halfPlane y).trans_le hy) n).trans
      (mul_le_mul_of_nonneg_right (le_max_left _ _) (norm_nonneg _)))
    (by
      have him : (halfPlane x).im = ‖x.snd‖ := rfl
      rw [him, ← Real.sq_sqrt (mul_nonneg hκ₁ hκ₂), ← mul_pow]
      exact pow_le_pow_left₀ (by positivity) (le_max_right _ _) 2)
  rw [polar_halfPlane, polar_halfPlane] at key
  exact key.trans (mul_le_mul_of_nonneg_left h hK)

/-- The other common Mandelbulb: the angle is measured up from the flat plane instead of down
from the axis. For an even power it tears along the axis, so no rule can reach across it. -/
noncomputable def bulbPowerFlat (n : ℕ) (x : WithLp 2 (ℝ × ℂ)) : WithLp 2 (ℝ × ℂ) :=
  let w : ℂ := ⟨‖x.snd‖, x.fst⟩
  polar ⟨(w ^ (n + 1)).im, (w ^ (n + 1)).re⟩ (dirOf x.snd ^ (n + 1))

/-- LAW `flat_bulb_grows`. A proven step for that Mandelbulb, for a ball that does not reach
the axis. The factor `1 / distance from the axis` is what the usual derivative leaves out. -/
theorem bulbPowerFlat_grows (n : ℕ) {x y : WithLp 2 (ℝ × ℂ)} {ρ : ℝ} (h : dist x y ≤ ρ)
    (haxis : ρ < ‖x.snd‖) :
    dist (bulbPowerFlat n x) (bulbPowerFlat n y) ≤
      max (powSlope ‖x‖ (‖x‖ + ρ) n) ((n + 1) * √(‖x‖ ^ (n + 1) / ‖x.snd‖ *
        ((‖x‖ + ρ) ^ (n + 1) / (‖x.snd‖ - ρ)))) * ρ := by
  have hρ : 0 ≤ ρ := dist_nonneg.trans h
  have hx0 := norm_nonneg x
  have hhx : 0 < ‖x.snd‖ := hρ.trans_lt haxis
  have hd := sub_pos.2 haxis
  have hy : ‖y‖ ≤ ‖x‖ + ρ := by
    have := norm_sub_norm_le y x
    rw [← dist_eq_norm, dist_comm] at this; linarith
  have hsnd : ‖x.snd‖ - ρ ≤ ‖y.snd‖ := by
    have h₁ : ‖(x - y).snd‖ ≤ ‖x - y‖ := WithLp.norm_snd_le _ _
    have h₂ := norm_sub_norm_le x.snd y.snd
    have h₃ : (x - y).snd = x.snd - y.snd := rfl
    rw [dist_eq_norm] at h
    rw [h₃] at h₁; linarith
  set K := max (powSlope ‖x‖ (‖x‖ + ρ) n) ((n + 1) * √(‖x‖ ^ (n + 1) / ‖x.snd‖ *
        ((‖x‖ + ρ) ^ (n + 1) / (‖x.snd‖ - ρ)))) with hKdef
  have hslope := powSlope_nonneg hx0 (show 0 ≤ ‖x‖ + ρ by positivity) n
  have hK : 0 ≤ K := hslope.trans (le_max_left _ _)
  have hκ₁ : 0 ≤ ‖x‖ ^ (n + 1) / ‖x.snd‖ := by positivity
  have hκ₂ : 0 ≤ (‖x‖ + ρ) ^ (n + 1) / (‖x.snd‖ - ρ) := div_nonneg (by positivity) hd.le
  let w : WithLp 2 (ℝ × ℂ) → ℂ := fun z => ⟨‖z.snd‖, z.fst⟩
  have hw : ∀ z, ‖w z‖ = ‖z‖ := fun z => by
    rw [← norm_halfPlane z, ← sq_eq_sq₀ (norm_nonneg _) (norm_nonneg _), Complex.sq_norm,
      Complex.sq_norm, Complex.normSq_apply, Complex.normSq_apply]
    simp only [w, halfPlane]; ring
  have flip : ∀ a b : ℂ, ‖(⟨a.im, a.re⟩ : ℂ) - ⟨b.im, b.re⟩‖ = ‖a - b‖ := fun a b => by
    rw [← sq_eq_sq₀ (norm_nonneg _) (norm_nonneg _), Complex.sq_norm, Complex.sq_norm,
      Complex.normSq_apply, Complex.normSq_apply]
    simp only [Complex.sub_re, Complex.sub_im]; ring
  have him : ∀ (z : WithLp 2 (ℝ × ℂ)) (M g : ℝ), ‖z‖ ≤ M → 0 < g → g ≤ ‖z.snd‖ →
      |(w z ^ (n + 1)).re| ≤ M ^ (n + 1) / g * ‖z.snd‖ := fun z M g hM hg hgz => by
    refine (Complex.abs_re_le_norm _).trans ?_
    rw [norm_pow, hw]
    have hM0 : 0 ≤ M := (norm_nonneg z).trans hM
    calc ‖z‖ ^ (n + 1) ≤ M ^ (n + 1) := pow_le_pow_left₀ (norm_nonneg _) hM _
      _ = M ^ (n + 1) / g * g := (div_mul_cancel₀ _ hg.ne').symm
      _ ≤ _ := mul_le_mul_of_nonneg_left hgz (by positivity)
  have hpow : ∀ z : ℂ, ‖dirOf z ^ (n + 1)‖ = 1 := fun z => by rw [norm_pow, norm_dirOf, one_pow]
  have hone : powSlope 1 1 n = n + 1 := by
    clear * -
    induction n with
    | zero => simp [powSlope]
    | succ n ih => simp only [powSlope, ih]; push_cast; ring
  have hdir := norm_pow_sub_pow_le (norm_dirOf x.snd).le (norm_dirOf y.snd).le n
  rw [hone] at hdir
  have key := dist_polar_le (T := fun e : ℂ => e ^ (n + 1)) (m := n + 1) (K := K)
    (u := halfPlane x) (v := halfPlane y)
    (u' := ⟨(w x ^ (n + 1)).im, (w x ^ (n + 1)).re⟩) (v' := ⟨(w y ^ (n + 1)).im, (w y ^ (n + 1)).re⟩)
    (norm_dirOf x.snd) (norm_dirOf y.snd) (hpow _) (hpow _) hdir
    (norm_nonneg x.snd) (norm_nonneg y.snd)
    (him x _ _ le_rfl hhx le_rfl) (him y _ _ hy hd hsnd) hκ₁ hκ₂ hK
    (by
      have e : ‖halfPlane x - halfPlane y‖ = ‖w x - w y‖ := flip (w x) (w y)
      rw [flip, e]
      exact (norm_pow_sub_pow_le (hw x).le ((hw y).trans_le hy) n).trans
        (mul_le_mul_of_nonneg_right (le_max_left _ _) (norm_nonneg _)))
    (by
      rw [← Real.sq_sqrt (mul_nonneg hκ₁ hκ₂), ← mul_pow]
      exact pow_le_pow_left₀ (by positivity) (le_max_right _ _) 2)
  rw [polar_halfPlane, polar_halfPlane] at key
  exact key.trans (mul_le_mul_of_nonneg_left h hK)
end Mandelbulb

end Threshold
