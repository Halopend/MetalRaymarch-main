import ThresholdProofs.Speed
import ThresholdProofs.Mirror
import Mathlib.Analysis.InnerProductSpace.PiL2

/-!
# A distance bound for iterated fractals

Do not estimate the distance: check it. Propose a step `δ`. Beside the orbit of `p`,
carry a radius `ρ` that holds the orbit of every point within `δ` of `p`. If at some
iteration the whole ball has left the bailout region, no point within `δ` is in the
shape, so the step is safe. The cost is one extra number per iteration.
-/

namespace Threshold

open Metric Set
open scoped RealInnerProductSpace

section Certificate
variable {P X : Type*} [PseudoMetricSpace P] [PseudoMetricSpace X]

/-- The points whose whole orbit `x 0 p, x 1 p, …` stays in `B` up to iteration `n`.
`x i p` may use `p` at every iteration, as Mandelbrot and Mandelbox shapes do. -/
def survives (x : ℕ → P → X) (B : Set X) (n : ℕ) : Set P := {p | ∀ i ≤ n, x i p ∈ B}

omit [PseudoMetricSpace P] in
/-- LAW `orbit_ball`. If each iteration carries the ball of radius `ρ i` into the next
one, the ball holds the neighbour's orbit for good. -/
theorem orbit_ball {x : ℕ → P → X} {ρ : ℕ → ℝ} {p q : P} (h₀ : dist (x 0 p) (x 0 q) ≤ ρ 0)
    (hstep : ∀ i, dist (x i p) (x i q) ≤ ρ i → dist (x (i + 1) p) (x (i + 1) q) ≤ ρ (i + 1))
    (k : ℕ) : dist (x k p) (x k q) ≤ ρ k := by
  induction k with
  | zero => exact h₀
  | succ k ih => exact hstep k ih

/-- LAW `step_certificate`. A proposed step that passes the check is a true lower bound
on the distance, for this depth `k` and for every greater depth `n`. -/
theorem step_certificate {x : ℕ → P → X} {ρ : ℕ → ℝ} {B : Set X} {p : P} {δ : ℝ} {k n : ℕ}
    (hkn : k ≤ n) (h₀ : ∀ q, dist p q ≤ δ → dist (x 0 p) (x 0 q) ≤ ρ 0)
    (hstep : ∀ q, dist p q ≤ δ → ∀ i,
      dist (x i p) (x i q) ≤ ρ i → dist (x (i + 1) p) (x (i + 1) q) ≤ ρ (i + 1))
    (hout : ∀ y, dist (x k p) y ≤ ρ k → y ∉ B) (hne : (survives x B n).Nonempty) :
    δ ≤ infDist p (survives x B n) :=
  (le_infDist hne).2 fun q hq => le_of_not_ge fun hpq =>
    hout _ (orbit_ball (h₀ q hpq) (hstep q hpq) k) (hq k hkn)
end Certificate

section Grows
variable {X Y Z : Type*} [PseudoMetricSpace X] [PseudoMetricSpace Y] [PseudoMetricSpace Z]

/-- What an operation has to state: a ball of radius `ρ` around `x` lands inside the ball
of radius `G x ρ` around `F x`. -/
def Grows (F : X → Y) (G : X → ℝ → ℝ) : Prop :=
  ∀ x y ρ, dist x y ≤ ρ → dist (F x) (F y) ≤ G x ρ

/-- LAW `grows_comp`. Operations in a row: feed the grown radius into the next rule. -/
theorem Grows.comp {F : X → Y} {G : X → ℝ → ℝ} {H : Y → Z} {K : Y → ℝ → ℝ}
    (hF : Grows F G) (hH : Grows H K) : Grows (H ∘ F) fun x ρ => K (F x) (G x ρ) :=
  fun x y ρ h => hH _ _ _ (hF x y ρ h)

/-- LAW `grows_rigid`. Mirrors, turns, moves and anything else that never increases a
distance leave the radius alone. -/
theorem grows_of_dist_le {F : X → Y} (h : ∀ x y, dist (F x) (F y) ≤ dist x y) :
    Grows F fun _ ρ => ρ := fun x y _ hρ => (h x y).trans hρ
end Grows

section AnyFormula
variable {E : Type*} [SeminormedAddCommGroup E]

/-- The orbit of `p` under "apply `F`, then add `p`". -/
def orbit (F : E → E) : ℕ → E → E
  | 0, p => p
  | i + 1, p => F (orbit F i p) + p

/-- The one extra number carried beside the orbit, for a proposed step `δ`. -/
def orbitRadius (F : E → E) (G : E → ℝ → ℝ) (δ : ℝ) (p : E) : ℕ → ℝ
  | 0 => δ
  | i + 1 => G (orbit F i p) (orbitRadius F G δ p i) + δ

/-- LAW `any_formula`. For every formula with a growth rule: if after `k` iterations the
ball is wholly past the bailout radius `R`, then `δ` is a true lower bound on the distance
to the fractal, at that depth and every greater depth. -/
theorem formula_step {F : E → E} {G : E → ℝ → ℝ} (hF : Grows F G) {δ R : ℝ} {p : E} {k n : ℕ}
    (hkn : k ≤ n) (hout : R < ‖orbit F k p‖ - orbitRadius F G δ p k)
    (hne : (survives (orbit F) (closedBall (0 : E) R) n).Nonempty) :
    δ ≤ infDist p (survives (orbit F) (closedBall (0 : E) R) n) := by
  refine step_certificate (ρ := orbitRadius F G δ p) (k := k) hkn (fun q hq => hq) ?_ ?_ hne
  · exact fun q hq i hi => (dist_add_add_le _ _ _ _).trans (add_le_add (hF _ _ _ hi) hq)
  · intro y hy hB
    rw [mem_closedBall, dist_zero_right] at hB
    rw [dist_eq_norm] at hy
    linarith [norm_sub_norm_le (orbit F k p) y]
end AnyFormula

section Growth
variable {E : Type*} [NormedAddCommGroup E] [InnerProductSpace ℝ E]

/-- LAW `box_fold`. The box fold, on any number of axes, does not grow the ball. -/
theorem growth_box {ι : Type*} [Fintype ι] (L : ℝ) (x y : EuclideanSpace ℝ ι) :
    dist (WithLp.toLp 2 fun i => 2 * max (-L) (min (x i) L) - x i : EuclideanSpace ℝ ι)
      (WithLp.toLp 2 fun i => 2 * max (-L) (min (y i) L) - y i) ≤ dist x y := by
  rw [EuclideanSpace.dist_eq, EuclideanSpace.dist_eq]
  refine Real.sqrt_le_sqrt (Finset.sum_le_sum fun i _ => ?_)
  refine pow_le_pow_left₀ dist_nonneg ?_ 2
  simp only [Real.dist_eq]
  have h₁ : |max (-L) (min (x i) L) - max (-L) (min (y i) L)| ≤ |x i - y i| := by
    have h := abs_min_sub_min_le_max (x i) L (y i) L
    rw [max_comm (-L), max_comm (-L)]
    exact (abs_max_sub_max_le_abs _ _ _).trans (by simpa using h)
  have h₂ : 0 ≤ (max (-L) (min (x i) L) - max (-L) (min (y i) L)) * (x i - y i) := by
    rcases le_total (x i) (y i) with h | h
    · exact mul_nonneg_of_nonpos_of_nonpos
        (sub_nonpos.2 (max_le_max le_rfl (min_le_min h le_rfl))) (sub_nonpos.2 h)
    · exact mul_nonneg
        (sub_nonneg.2 (max_le_max le_rfl (min_le_min h le_rfl))) (sub_nonneg.2 h)
  rw [← sq_le_sq] at h₁ ⊢
  nlinarith

/-- LAW `radial_profile`. Any map that only changes the distance from the centre. It stretches
by at most `M` when `M` bounds both its slope and the geometric mean of its two factors. -/
theorem radial_core {x y : E} {u v M : ℝ} (hM : 0 ≤ M)
    (h₁ : |u * ‖x‖ - v * ‖y‖| ≤ M * |‖x‖ - ‖y‖|) (h₂ : u * v ≤ M ^ 2) :
    ‖u • x - v • y‖ ≤ M * ‖x - y‖ := by
  refine le_of_sq_le_sq ?_ (mul_nonneg hM (norm_nonneg _))
  have hi : 0 ≤ ‖x‖ * ‖y‖ - ⟪x, y⟫ := sub_nonneg.2 (real_inner_le_norm x y)
  have e₁ : ‖u • x - v • y‖ ^ 2
      = (u * ‖x‖ - v * ‖y‖) ^ 2 + 2 * (u * v) * (‖x‖ * ‖y‖ - ⟪x, y⟫) := by
    rw [norm_sub_sq_real, real_inner_smul_left, real_inner_smul_right, norm_smul, norm_smul,
      Real.norm_eq_abs, Real.norm_eq_abs, mul_pow, mul_pow, sq_abs, sq_abs]
    ring
  have e₂ : ‖x - y‖ ^ 2 = (‖x‖ - ‖y‖) ^ 2 + 2 * (‖x‖ * ‖y‖ - ⟪x, y⟫) := by
    rw [norm_sub_sq_real]; ring
  have h₁' : (u * ‖x‖ - v * ‖y‖) ^ 2 ≤ M ^ 2 * (‖x‖ - ‖y‖) ^ 2 := by
    have := pow_le_pow_left₀ (abs_nonneg _) h₁ 2
    rwa [mul_pow, sq_abs, sq_abs] at this
  rw [e₁, mul_pow, e₂]
  nlinarith [mul_le_mul_of_nonneg_right h₂ hi]

/-- A radial fold multiplies `x` by `c ‖x‖`. Both the sphere fold and an inversion have a
factor that never rises with the radius, while radius² × factor never falls. -/
structure IsRadialFold (c : ℝ → ℝ) : Prop where
  nonneg : ∀ r, 0 ≤ c r
  anti : ∀ {r s}, 0 ≤ r → r ≤ s → c s ≤ c r
  mono : ∀ {r s}, 0 ≤ r → r ≤ s → r ^ 2 * c r ≤ s ^ 2 * c s

private theorem slope_geometric {a b α β : ℝ} (ha : 0 ≤ a) (hab : a ≤ b) (hβ : 0 ≤ β)
    (hαβ : β ≤ α) (h : a * α ≤ b * β) : |α ^ 2 * a - β ^ 2 * b| ≤ α * β * (b - a) := by
  have hα : 0 ≤ α := hβ.trans hαβ
  rw [abs_le]
  constructor
  · nlinarith [mul_nonneg (add_nonneg (mul_nonneg ha hα) (mul_nonneg (ha.trans hab) hβ))
      (sub_nonneg.2 hαβ)]
  · nlinarith [mul_le_mul_of_nonneg_right h (add_nonneg hα hβ)]

/-- LAW `radial_pair`. A radial fold stretches the distance between two points by at most
the geometric mean of its factors at the two points. An inversion attains it. -/
theorem radial_pair {c : ℝ → ℝ} (hc : IsRadialFold c) (x y : E) :
    ‖c ‖x‖ • x - c ‖y‖ • y‖ ≤ √(c ‖x‖ * c ‖y‖) * ‖x - y‖ := by
  have key : ∀ a b, 0 ≤ a → a ≤ b → |c a * a - c b * b| ≤ √(c a * c b) * (b - a) :=
      fun a b ha hab => by
    have h₂ : a * √(c a) ≤ b * √(c b) := by
      have := Real.sqrt_le_sqrt (hc.mono ha hab)
      rwa [Real.sqrt_mul (sq_nonneg _), Real.sqrt_mul (sq_nonneg _), Real.sqrt_sq ha,
        Real.sqrt_sq (ha.trans hab)] at this
    have := slope_geometric ha hab (Real.sqrt_nonneg _) (Real.sqrt_le_sqrt (hc.anti ha hab)) h₂
    rwa [Real.sq_sqrt (hc.nonneg _), Real.sq_sqrt (hc.nonneg _),
      ← Real.sqrt_mul (hc.nonneg _)] at this
  refine radial_core (Real.sqrt_nonneg _) ?_
    (Real.sq_sqrt (mul_nonneg (hc.nonneg _) (hc.nonneg _))).ge
  rcases le_total ‖x‖ ‖y‖ with h | h
  · rw [abs_sub_comm ‖x‖, abs_of_nonneg (sub_nonneg.2 h)]
    exact key _ _ (norm_nonneg _) h
  · rw [abs_sub_comm, abs_of_nonneg (sub_nonneg.2 h), mul_comm (c ‖x‖) (c ‖y‖)]
    exact key _ _ (norm_nonneg _) h

/-- LAW `radial_ball`. For a ball of radius `ρ` around `x`, use the factor at `x` and the
factor at the ball's innermost point. -/
theorem grows_radial {c : ℝ → ℝ} (hc : IsRadialFold c) :
    Grows (fun x : E => c ‖x‖ • x) fun x ρ => √(c ‖x‖ * c (max (‖x‖ - ρ) 0)) * ρ := by
  intro x y ρ h
  rw [dist_eq_norm] at h ⊢
  have hy : max (‖x‖ - ρ) 0 ≤ ‖y‖ :=
    max_le (by linarith [norm_sub_norm_le x y]) (norm_nonneg y)
  exact (radial_pair hc x y).trans (mul_le_mul
    (Real.sqrt_le_sqrt (mul_le_mul_of_nonneg_left (hc.anti (le_max_right _ _) hy) (hc.nonneg _)))
    h (norm_nonneg _) (Real.sqrt_nonneg _))

/-- LAW `grows_scale`. A uniform scale. -/
theorem grows_scale (s : ℝ) : Grows (fun x : E => s • x) fun _ ρ => |s| * ρ := by
  intro x y ρ h
  rw [dist_smul₀, Real.norm_eq_abs]
  exact mul_le_mul_of_nonneg_left h (abs_nonneg s)

/-- LAW `sphere_fold`. The sphere fold with inner radius² `m` and outer radius² `1` is
such a fold. -/
theorem sphereFold_isRadial {m : ℝ} (hm : 0 < m) :
    IsRadialFold fun r => max 1 (1 / max (r ^ 2) m) where
  nonneg r := zero_le_one.trans (le_max_left _ _)
  anti {r s} hr hrs := max_le_max le_rfl
    (one_div_le_one_div_of_le (lt_max_of_lt_right hm)
      (max_le_max (pow_le_pow_left₀ hr hrs 2) le_rfl))
  mono {r s} hr hrs := by
    rcases hr.eq_or_lt with rfl | hr
    · simp only [ne_eq, OfNat.ofNat_ne_zero, not_false_eq_true, zero_pow, zero_mul]
      exact mul_nonneg (sq_nonneg _) (zero_le_one.trans (le_max_left _ _))
    have hrs2 := pow_le_pow_left₀ hr.le hrs 2
    have hr2 : 0 < r ^ 2 := by positivity
    have key : ∀ t : ℝ, 0 < t → t * max 1 (1 / max t m) = max t (min 1 (t / m)) := fun t ht => by
      rw [mul_max_of_nonneg _ _ ht.le, mul_one]
      congr 1
      rcases le_total t m with h | h
      · rw [max_eq_right h, min_eq_right ((div_le_one hm).2 h), mul_one_div]
      · rw [max_eq_left h, min_eq_left ((one_le_div hm).2 h), mul_one_div_cancel ht.ne']
    rw [key _ hr2, key _ (hr2.trans_le hrs2)]
    exact max_le_max hrs2 (min_le_min le_rfl (div_le_div_of_nonneg_right hrs2 hm.le))
end Growth

section Mandelbox
variable {ι : Type*} [Fintype ι]

/-- `EuclideanSpace ℝ (Fin n)`, with `n` = 3, 4, 5 or any other dimension. -/
local notation "V" => EuclideanSpace ℝ ι

/-- The box fold with limit `L` on every axis. -/
noncomputable def boxFold (L : ℝ) (x : V) : V :=
  WithLp.toLp 2 fun i => 2 * max (-L) (min (x i) L) - x i

/-- The sphere fold's factor, for inner radius² `m` and outer radius² 1. -/
noncomputable def sphereFactor (m r : ℝ) : ℝ := max 1 (1 / max (r ^ 2) m)

noncomputable def sphereFold (m : ℝ) (x : V) : V := sphereFactor m ‖x‖ • x

/-- One Mandelbox iteration, before adding the point: box fold, sphere fold, scale. -/
noncomputable def mandelbox (L m s : ℝ) : V → V := (fun x => s • x) ∘ sphereFold m ∘ boxFold L

/-- LAW `mandelbox_grows`. The Mandelbox is three growth rules in a row. With
`formula_step` this is its proven step, in every dimension. -/
theorem mandelbox_grows (L s : ℝ) {m : ℝ} (hm : 0 < m) :
    Grows (mandelbox L m s : V → V) fun x ρ =>
      |s| * (√(sphereFactor m ‖boxFold L x‖ * sphereFactor m (max (‖boxFold L x‖ - ρ) 0)) * ρ) :=
  ((grows_of_dist_le (growth_box L)).comp (grows_radial (sphereFold_isRadial hm))).comp
    (grows_scale s)
end Mandelbox

end Threshold
