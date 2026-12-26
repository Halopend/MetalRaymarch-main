import ThresholdProofs.Chain
import ThresholdProofs.Clear
import ThresholdProofs.Ray
import ThresholdProofs.Turn

/-!
# Solving through folds

A solid seen through mirrors, moves and scales needs no marching. Between two crossings of a
mirror the whole chain is one affine map, so the ray arrives at the solid as a straight ray, and
the solid's own equation answers for that piece. Pieces join. A fold may also be made in part, by
an amount: the piece is then no longer rigid, but still affine, which is all that a ray needs.
-/

namespace Threshold

open Set Metric
open scoped RealInnerProductSpace

variable {E : Type*} [NormedAddCommGroup E] [InnerProductSpace ℝ E]

/-- A fold made by the amount `a`: 0 leaves space alone, 1 is the whole fold. -/
def partFold (a : ℝ) (n : E) (c : ℝ) (x : E) : E := x - (a * (2 * min (⟪x, n⟫ - c) 0)) • n

/-- One step of a chain that rays go through. -/
inductive RayStep (E : Type*) [NormedAddCommGroup E] [InnerProductSpace ℝ E]
  | fold (a : ℝ) (n : E) (c : ℝ)
  | move (R : E ≃ₗᵢ[ℝ] E) (s : ℝ) (b : E)

def RayStep.apply : RayStep E → E → E
  | .fold a n c => partFold a n c
  | .move R s b => similarity R s b

def RayStep.run (steps : List (RayStep E)) (x : E) : E := steps.foldl (fun p t => t.apply p) x

open Classical in
/-- What a step does to a ray, `(origin, direction)`, given the place `t` that decides the side. -/
noncomputable def RayStep.along (t : ℝ) : RayStep E → E × E → E × E
  | .fold a n c, (o, d) =>
      if 0 ≤ ⟪o, n⟫ - c + t * ⟪d, n⟫ then (o, d)
      else (o - (a * (2 * (⟪o, n⟫ - c))) • n, d - (a * (2 * ⟪d, n⟫)) • n)
  | .move R s b, (o, d) => (s • R o + b, s • R d)

/-- The ray does not cross this step's mirror between `t` and `τ`. -/
def RayStep.Keeps (t τ : ℝ) : RayStep E → E × E → Prop
  | .fold _ n c, (o, d) => 0 ≤ ⟪o, n⟫ - c + t * ⟪d, n⟫ ↔ 0 ≤ ⟪o, n⟫ - c + τ * ⟪d, n⟫
  | .move _ _ _, _ => True

/-- The same for a whole chain: each step is asked about the ray as it arrives there. -/
def RayStep.KeepsAll (t τ : ℝ) : List (RayStep E) → E × E → Prop
  | [], _ => True
  | s :: rest, r => s.Keeps t τ r ∧ RayStep.KeepsAll t τ rest (s.along t r)

noncomputable def RayStep.runAlong (t : ℝ) (steps : List (RayStep E)) (r : E × E) : E × E :=
  steps.foldl (fun q s => s.along t q) r

theorem RayStep.apply_ray {t τ : ℝ} (s : RayStep E) (r : E × E) (h : s.Keeps t τ r) :
    s.apply (ray r.1 r.2 τ) = ray (s.along t r).1 (s.along t r).2 τ := by
  obtain ⟨o, d⟩ := r
  cases s with
  | move R s b => simp only [apply, along, similarity, ray, map_add, map_smul]; module
  | fold a n c =>
    have hi : ⟪ray o d τ, n⟫ - c = ⟪o, n⟫ - c + τ * ⟪d, n⟫ := by
      simp only [ray, inner_add_left, real_inner_smul_left]; ring
    simp only [apply, partFold, hi, along]
    simp only [Keeps] at h
    split_ifs with hs
    · rw [min_eq_right (h.1 hs)]; simp
    · rw [min_eq_left (not_le.1 (fun h' => hs (h.2 h'))).le]
      simp only [ray]; module

/-- LAW `folded_piece`. Until the ray crosses a mirror, a whole chain of folds, in full or in part,
moves and scales turns it into one straight ray, with the same `t`. -/
theorem folded_piece {t τ : ℝ} (steps : List (RayStep E)) (r : E × E)
    (h : RayStep.KeepsAll t τ steps r) :
    RayStep.run steps (ray r.1 r.2 τ) =
      ray (RayStep.runAlong t steps r).1 (RayStep.runAlong t steps r).2 τ := by
  induction steps generalizing r with
  | nil => rfl
  | cons s rest ih =>
    change RayStep.run rest (s.apply (ray r.1 r.2 τ)) = _
    rw [s.apply_ray r h.1]
    exact ih _ h.2

/-- LAW `folded_solve`. So the shape seen through the chain is clear on that piece exactly when the
straight ray is clear of the shape itself. This is what lets an equation answer. -/
theorem folded_solve {a b : ℝ} (steps : List (RayStep E)) (r : E × E) (S : Set E)
    (h : ∀ τ, a ≤ τ → τ < b → RayStep.KeepsAll a τ steps r) :
    Clear (RayStep.run steps ⁻¹' S) (ray r.1 r.2) a b ↔
      Clear S (ray (RayStep.runAlong a steps r).1 (RayStep.runAlong a steps r).2) a b := by
  refine forall_congr' fun τ => forall_congr' fun h₁ => forall_congr' fun h₂ => ?_
  rw [mem_preimage, folded_piece steps r (h τ h₁ h₂)]

/-- LAW `side_kept`. A ray stays on its side of a mirror until the one place where it meets it. -/
theorem side_kept {A B t τ : ℝ} (hτ : t ≤ τ) (hB : B ≠ 0 → t ≤ -A / B → τ < -A / B) (_ : A + t * B ≠ 0) :
    0 ≤ A + t * B ↔ 0 ≤ A + τ * B := by
  rcases lt_trichotomy B 0 with h | h | h
  · constructor
    · intro h0
      have := hB h.ne ((le_div_iff_of_neg h).2 (by linarith))
      have := (lt_div_iff_of_neg h).1 this
      linarith
    · intro h0; nlinarith
  · simp [h]
  · constructor
    · intro h0; nlinarith
    · intro h0
      by_contra hn
      have := hB h.ne' ((le_div_iff₀ h).2 (by linarith [not_le.1 hn]))
      have := (lt_div_iff₀ h).1 this
      linarith

omit [InnerProductSpace ℝ E] in
/-- LAW `folded_skip`. Pieces that cannot matter are passed together: a chain that stretches by at
most `s` brings a ray no nearer to the shape's container than its distance from it over `s`. -/
theorem folded_skip {T : E → E} {s R a δ : ℝ} (hs : 0 < s) (hT : StretchesBy s T) {S : Set E}
    (hS : S ⊆ closedBall 0 R) {r : ℝ → E} (hr : ∀ x y, dist (r x) (r y) ≤ |x - y|)
    (hδ : δ * s ≤ ‖T (r a)‖ - R) : Clear (T ⁻¹' S) r a (a + δ) := fun τ h₁ h₂ hτ => by
  have hin := mem_closedBall_zero_iff.1 (hS hτ)
  have h := (hT (r a) (r τ)).trans (mul_le_mul_of_nonneg_left (hr a τ) hs.le)
  rw [abs_sub_comm, abs_of_nonneg (by linarith)] at h
  have hn : ‖T (r a)‖ - ‖T (r τ)‖ ≤ dist (T (r a)) (T (r τ)) := by
    rw [dist_eq_norm]; exact norm_sub_norm_le _ _
  nlinarith

omit [InnerProductSpace ℝ E] in
/-- LAW `folded_not_inside`. A chain is continuous, so a clear ray never starts its next piece deep
inside the shape. -/
theorem folded_not_inside {T : E → E} (hT : Continuous T) {A : Set E} {r : ℝ → E}
    (hr : Continuous r) {a t : ℝ} (hat : a < t) (h : Clear (T ⁻¹' A) r a t) :
    T (r t) ∉ interior A := by
  intro hin
  obtain ⟨δ, hδ, hball⟩ := Metric.isOpen_iff.1 (isOpen_interior.preimage (hT.comp hr)) t hin
  have hlt : max a (t - δ / 2) < t := max_lt hat (by linarith)
  have hτ : max a (t - δ / 2) ∈ Metric.ball t δ := by
    rw [Metric.mem_ball, Real.dist_eq, abs_sub_comm, abs_of_pos (sub_pos.2 hlt)]
    linarith [le_max_right a (t - δ / 2)]
  exact h _ (le_max_left _ _) hlt (interior_subset (s := A) (hball hτ))

/-- LAW `fold_container`. A mirror at height `c` spreads a shape by at most `2·abs(c)`: what it folds
into a ball of radius `R` lies within `R + 2·abs(c)`. -/
theorem fold_container {n : E} (hn : ‖n‖ = 1) (c : ℝ) {R : ℝ} {x : E} (h : ‖planeFold n c x‖ ≤ R) :
    ‖x‖ ≤ R + 2 * |c| := by
  rcases le_total 0 (⟪x, n⟫ - c) with hc | hc
  · rw [planeFold, min_eq_right hc] at h
    simp only [mul_zero, zero_smul, sub_zero] at h
    linarith [abs_nonneg c]
  · rw [planeFold, min_eq_left hc] at h
    have e : x - (2 * (⟪x, n⟫ - c)) • n = mirror n x + (2 * c) • n := by simp only [mirror]; module
    rw [e] at h
    have hm : ‖mirror n x‖ = ‖x‖ := by rw [← mirrorMotion_apply hn, LinearIsometryEquiv.norm_map]
    have hc' : ‖(2 * c) • n‖ = 2 * |c| := by rw [norm_smul, hn, mul_one, Real.norm_eq_abs, abs_mul, abs_two]
    have := norm_sub_le (mirror n x + (2 * c) • n) ((2 * c) • n)
    rw [add_sub_cancel_right, hm, hc'] at this
    linarith

/-- LAW `similarity_container`. What a similarity brings into a ball of radius `R` lies within
`(R + ‖b‖) / s`. -/
theorem similarity_container (Q : E ≃ₗᵢ[ℝ] E) {s : ℝ} (hs : 0 < s) (b : E) {R : ℝ} {x : E}
    (h : ‖similarity Q s b x‖ ≤ R) : ‖x‖ ≤ (R + ‖b‖) / s := by
  rw [le_div_iff₀ hs]
  have := norm_sub_le (similarity Q s b x) b
  rw [similarity, add_sub_cancel_right, norm_smul, Q.norm_map, Real.norm_eq_abs, abs_of_pos hs] at this
  rw [similarity] at h
  linarith

end Threshold
