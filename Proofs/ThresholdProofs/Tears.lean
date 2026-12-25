import ThresholdProofs.Transforms

/-!
# Transforms that tear space

A tear is where a repeat jumps from one copy to the next, or an iteration stops. Every one
of them is the zero set of some field that changes no faster than distance: a cell wall, a
ring edge, a layer, an escape radius, an axis. So one law locates them all.
-/

namespace Threshold

open Metric Set
open scoped RealInnerProductSpace

section Side
variable {X : Type*} [PseudoMetricSpace X]

/-- LAW `same_side`. Closer than `|g x|`, a point is on the same side of the tear `g = 0`. -/
theorem IsSafe.same_side {g : X → ℝ} (hg : IsSafe g) {x y : X} (h : dist x y < |g x|) :
    0 < g x * g y := by
  have h₁ := abs_le.1 (hg x y)
  rcases lt_or_ge 0 (g x) with hx | hx
  · rw [abs_of_pos hx] at h
    exact mul_pos hx (by linarith [h₁.2])
  · rw [abs_of_nonpos hx] at h
    have hx' : g x < 0 := lt_of_le_of_ne hx fun h0 => by
      rw [h0, neg_zero] at h; exact absurd h (not_lt.2 dist_nonneg)
    exact mul_pos_of_neg_of_neg hx' (by linarith [h₁.1])

/-- LAW `look_across`. The step past a tear. `d` clears this side, `g` is the distance to
the tear, `e` its nearest point, `v` clears the next piece around `e`, and nothing beyond
that piece is nearer than `far`. Then the step below misses nothing, and where the next
piece is empty at the tear the ray crosses in one step. -/
theorem look_across {S : Set X} {p e : X} {d g v far : ℝ} (he : dist p e = g)
    (h : ∀ x ∈ S, d ≤ dist p x ∨ (g ≤ dist p x ∧ v ≤ dist e x) ∨ far ≤ dist p x)
    {x : X} (hx : x ∈ S) : min d (min (max g (v - g)) far) ≤ dist p x := by
  rcases h x hx with h | ⟨h₁, h₂⟩ | h
  · exact (min_le_left _ _).trans h
  · refine (min_le_right _ _).trans ((min_le_left _ _).trans (max_le h₁ ?_))
    have := dist_triangle e p x
    rw [dist_comm e p, he] at this; linarith
  · exact (min_le_right _ _).trans ((min_le_right _ _).trans h)
end Side

/-- LAW `same_cell`. For Tiling, Helical Repeat and Ring Wrap: the distance to the nearest
cell wall is half a cell less the distance to the cell's centre. -/
theorem same_cell {p : ℝ} (hp : 0 < p) {a b : ℝ}
    (h : |a - b| < p / 2 - |a - p * round (a / p)|) : round (b / p) = round (a / p) := by
  have h₁ : |b - p * round (a / p)| < p / 2 := by
    have : b - p * round (a / p) = (a - p * round (a / p)) - (a - b) := by ring
    rw [this]; linarith [abs_sub (a - p * round (a / p)) (a - b)]
  have h₂ : |b / p - round (a / p)| < 1 / 2 := by
    have e : b - p * round (a / p) = p * (b / p - round (a / p)) := by field_simp
    rw [e, abs_mul, abs_of_pos hp] at h₁
    have : p * |b / p - round (a / p)| < p * (1 / 2) := by linarith
    exact lt_of_mul_lt_mul_left this hp.le
  rw [abs_lt] at h₂
  rw [round_eq, Int.floor_eq_iff]
  constructor <;> linarith [h₂.1, h₂.2]

/-- LAW `same_ring`. For Scale Repeat and Spiral Repeat: the nearest ring edge is the nearer
of `r - inner` and `outer - r`. -/
theorem same_ring {E : Type*} [SeminormedAddCommGroup E] {x y : E} {inner outer : ℝ}
    (h : dist x y < min (‖x‖ - inner) (outer - ‖x‖)) : inner < ‖y‖ ∧ ‖y‖ < outer := by
  have h₁ := abs_le.1 (abs_norm_sub_norm_le x y)
  rw [← dist_eq_norm] at h₁
  have h₂ := lt_min_iff.1 h
  constructor <;> linarith [h₁.1, h₁.2, h₂.1, h₂.2]

section Vortex

/-- The vortex's angle: the full turn at the centre, none from radius `R` outwards. -/
noncomputable def vortexAngle (turn R : ℝ) (x : WithLp 2 (ℝ × ℂ)) : ℝ :=
  turn * (1 - (3 * (min (‖x‖ / R) 1) ^ 2 - 2 * (min (‖x‖ / R) 1) ^ 3))

theorem vortexAngle_le (turn : ℝ) {R : ℝ} (hR : 0 < R) (x y : WithLp 2 (ℝ × ℂ)) :
    |vortexAngle turn R x - vortexAngle turn R y| ≤ 3 / 2 * |turn| / R * dist x y := by
  have hs : ∀ z : WithLp 2 (ℝ × ℂ), 0 ≤ min (‖z‖ / R) 1 := fun z =>
    le_min (by positivity) zero_le_one
  have h₁ := smoothstep_le (hs x) (min_le_right _ _) (hs y) (min_le_right _ _)
  have h₂ : |min (‖x‖ / R) 1 - min (‖y‖ / R) 1| ≤ dist x y / R := by
    refine (abs_min_sub_min_le_max _ _ _ _).trans ?_
    rw [sub_self, abs_zero, ← sub_div, abs_div, abs_of_pos hR, dist_eq_norm]
    exact max_le (div_le_div_of_nonneg_right (abs_norm_sub_norm_le x y) hR.le) (by positivity)
  have e : vortexAngle turn R x - vortexAngle turn R y = -turn *
      ((3 * (min (‖x‖ / R) 1) ^ 2 - 2 * (min (‖x‖ / R) 1) ^ 3)
        - (3 * (min (‖y‖ / R) 1) ^ 2 - 2 * (min (‖y‖ / R) 1) ^ 3)) := by
    simp only [vortexAngle]; ring
  rw [e, abs_mul, abs_neg]
  calc _ ≤ |turn| * (3 / 2 * (dist x y / R)) := mul_le_mul_of_nonneg_left
        (h₁.trans (mul_le_mul_of_nonneg_left h₂ (by norm_num))) (abs_nonneg _)
    _ = _ := by ring

/-- LAW `vortex`. The distance from the axis never counts for more than the vortex's own
radius, however far away the ray starts. -/
theorem vortex_dist_le (turn : ℝ) {R : ℝ} (hR : 0 < R) (x y : WithLp 2 (ℝ × ℂ)) :
    dist (turnBy (vortexAngle turn R x) x) (turnBy (vortexAngle turn R y) y) ≤
      (1 + 3 / 2 * |turn| / R * min ‖x.snd‖ R) * dist x y := by
  have ha : 0 ≤ 3 / 2 * |turn| / R := by positivity
  have h := vortexAngle_le turn hR x y
  rcases le_total ‖x.snd‖ R with hx | hx
  · rw [min_eq_left hx]; exact turn_dist_le ha h
  rw [min_eq_right hx]
  have h0 : ∀ z : WithLp 2 (ℝ × ℂ), R ≤ ‖z‖ → vortexAngle turn R z = 0 := fun z hz => by
    rw [vortexAngle, min_eq_right ((one_le_div hR).2 hz)]; ring
  have hx0 := h0 x (hx.trans (WithLp.norm_snd_le _ x))
  rcases le_total R ‖y‖ with hy | hy
  · have := turn_dist_le (α := 0) (β := 0) le_rfl (x := x) (y := y) (by simp)
    rw [hx0, h0 y hy]
    refine this.trans (mul_le_mul_of_nonneg_right ?_ dist_nonneg)
    rw [zero_mul]; linarith [mul_nonneg ha hR.le]
  · rw [abs_sub_comm, dist_comm x y] at h
    rw [dist_comm, dist_comm x y]
    refine (turn_dist_le ha h).trans (mul_le_mul_of_nonneg_right ?_ dist_nonneg)
    have : ‖y.snd‖ ≤ R := (WithLp.norm_snd_le _ y).trans hy
    linarith [mul_le_mul_of_nonneg_left this ha]
end Vortex

end Threshold
