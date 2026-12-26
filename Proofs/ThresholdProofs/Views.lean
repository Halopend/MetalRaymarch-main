import ThresholdProofs.Engine

/-!
# Two eyes and uneven pixels

What a headset asks of the engine: pixels that grow away from where the wearer looks, and two eyes that
see the same shape from a little apart.
-/

namespace Threshold
open Metric
variable {E : Type*} [NormedAddCommGroup E] [InnerProductSpace ℝ E]
local notation "⟪" x ", " y "⟫" => @inner ℝ E _ x y

/-- Where a pixel looks before its ray is made unit length: `x` sideways and `y` up, one unit ahead. -/
def looks (f r u : E) (x y : ℝ) : E := f + x • r + y • u

/-- Every such vector is at least one long, so making it unit length brings rays no further apart. -/
theorem one_le_looks {f r u : E} (hf : ‖f‖ = 1) (hr : ‖r‖ = 1) (hu : ‖u‖ = 1)
    (hfr : ⟪f, r⟫ = 0) (hfu : ⟪f, u⟫ = 0) (hru : ⟪r, u⟫ = 0) (x y : ℝ) : 1 ≤ ‖looks f r u x y‖ := by
  have h : ‖looks f r u x y‖ ^ 2 = 1 + x ^ 2 + y ^ 2 := by
    rw [looks, norm_add_sq_real, norm_add_sq_real, inner_add_left, norm_smul, norm_smul, hf, hr, hu]
    simp only [real_inner_smul_left, real_inner_smul_right, hfr, hfu, hru, Real.norm_eq_abs, mul_one, sq_abs]
    ring
  nlinarith [norm_nonneg (looks f r u x y), sq_nonneg x, sq_nonneg y]

/-- LAW `uneven_block`. A block of pixels of any widths and heights is a rectangle `2a` wide and `2b` high.
Its middle ray is within `√(a² + b²)` of every ray in it. -/
theorem uneven_block {f r u : E} (hf : ‖f‖ = 1) (hr : ‖r‖ = 1) (hu : ‖u‖ = 1)
    (hfr : ⟪f, r⟫ = 0) (hfu : ⟪f, u⟫ = 0) (hru : ⟪r, u⟫ = 0) {x y x' y' a b : ℝ}
    (hx : |x - x'| ≤ a) (hy : |y - y'| ≤ b) :
    ‖(‖looks f r u x y‖⁻¹ • looks f r u x y) - (‖looks f r u x' y'‖⁻¹ • looks f r u x' y')‖ ≤ √(a ^ 2 + b ^ 2) := by
  refine (normalize_dist_le (one_le_looks hf hr hu hfr hfu hru x y) (one_le_looks hf hr hu hfr hfu hru x' y')).trans ?_
  refine Real.le_sqrt_of_sq_le ?_
  have e : looks f r u x y - looks f r u x' y' = (x - x') • r + (y - y') • u := by simp only [looks]; module
  rw [e, norm_add_sq_real, norm_smul, norm_smul, hr, hu, real_inner_smul_left, real_inner_smul_right, hru]
  simp only [Real.norm_eq_abs, mul_one, mul_zero, add_zero]
  exact add_le_add (pow_le_pow_left₀ (abs_nonneg _) hx 2) (pow_le_pow_left₀ (abs_nonneg _) hy 2)

/-- LAW `both_eyes_step`. One march for both eyes, from between them. A clear ball of radius `δ` around its ray
clears `δ - e - t·w` of a ray from an eye at distance `e`, whose direction is within `w`. The eyes add the
same width at every depth. -/
theorem both_eyes_step {S : Set E} {o o' d d' : E} (hd' : ‖d'‖ = 1) {t δ w e : ℝ} (ht : 0 ≤ t)
    (hδ : δ ≤ infDist (ray o d t) S) (hw : ‖d - d'‖ ≤ w) (he : dist o o' ≤ e) :
    Clear S (ray o' d') t (t + (δ - (e + t * w))) := by
  refine Clear.of_neighbour (fun a b => ?_) hδ ?_
  · rw [ray, ray, dist_add_left, dist_eq_norm, ← sub_smul, norm_smul, hd', mul_one, Real.norm_eq_abs]
  · refine (dist_triangle _ (ray o d' t) _).trans ?_
    have h₁ : dist (ray o d t) (ray o d' t) ≤ t * w := by
      rw [ray_spread o d d' ht]; exact mul_le_mul_of_nonneg_left hw ht
    have h₂ : dist (ray o d' t) (ray o' d' t) = dist o o' := by rw [ray, ray, dist_add_right]
    linarith

/-- LAW `seen_by_other_eye`. A point that the other eye has looked through is empty. If every ray of one of its
blocks is clear up to `T`, so is every point of space in that block nearer than `T`. Being in a block is a
question about the point alone, so a ray from this eye may cross any number of them. -/
theorem Clear.from_other_eye {S : Set E} {o p : E} {C : Set E} {T : ℝ} (h : ∀ d ∈ C, Clear S (ray o d) 0 T)
    {d : E} (hd : d ∈ C) {t : ℝ} (hp : p = ray o d t) (h₀ : 0 ≤ t) (h₁ : t < T) : p ∉ S :=
  hp ▸ h d hd t h₀ h₁

end Threshold
