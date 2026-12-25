import ThresholdProofs.Mirror
import ThresholdProofs.Safe

/-!
# What a point has to carry

A chain of moves, turns, uniform scales and mirror folds can be rearranged so that all
the folds come first and one single similarity comes last. The folds act on the original
point, the similarity is absorbed into the shape on the CPU, and the stretch is one
number known before drawing. So a point carries its position and nothing else.
-/

namespace Threshold

open scoped RealInnerProductSpace

section Stretch
variable {X Y Z : Type*} [PseudoMetricSpace X] [PseudoMetricSpace Y] [PseudoMetricSpace Z]

/-- `T` stretches distances by at most the constant `r`, everywhere. -/
def StretchesBy (r : ℝ) (T : X → Y) : Prop := ∀ x y, dist (T x) (T y) ≤ r * dist x y

/-- LAW `stretch_const`. Constant stretches multiply, so a chain has one stretch that
does not depend on the point. -/
theorem StretchesBy.comp {r s : ℝ} (hs : 0 ≤ s) {T : X → Y} {U : Y → Z}
    (hU : StretchesBy s U) (hT : StretchesBy r T) : StretchesBy (s * r) (U ∘ T) := fun x y =>
  (hU _ _).trans (by rw [mul_assoc]; exact mul_le_mul_of_nonneg_left (hT x y) hs)

/-- LAW `one_division`. Dividing once, at the end, by that number gives a safe field. -/
theorem StretchesBy.safe {r : ℝ} (hr : 0 < r) {T : X → Y} (hT : StretchesBy r T)
    {f : Y → ℝ} (hf : IsSafe f) : IsSafe fun x => f (T x) / r := fun x y => by
  rw [← sub_div, abs_div, abs_of_pos hr, div_le_iff₀ hr, mul_comm]
  exact (hf _ _).trans (hT x y)
end Stretch

section Normal
variable {E : Type*} [NormedAddCommGroup E] [InnerProductSpace ℝ E]

/-- A fold across a mirror anywhere in space: unit normal `n`, height `c`. -/
def planeFold (n : E) (c : ℝ) (x : E) : E := x - (2 * min (⟪x, n⟫ - c) 0) • n

/-- Turn by `R`, scale by `s`, move by `b`. -/
def similarity (R : E ≃ₗᵢ[ℝ] E) (s : ℝ) (b x : E) : E := s • R x + b

/-- LAW `fold_past_similarity`. A fold after a similarity equals another fold before it. -/
theorem planeFold_similarity (R : E ≃ₗᵢ[ℝ] E) {s : ℝ} (hs : 0 < s) (b n : E) (c : ℝ) (x : E) :
    planeFold n c (similarity R s b x) =
      similarity R s b (planeFold (R.symm n) ((c - ⟪b, n⟫) / s) x) := by
  have hin : ⟪x, R.symm n⟫ = ⟪R x, n⟫ := by
    rw [← R.inner_map_map x (R.symm n), R.apply_symm_apply]
  have hmin : s * min (⟪R x, n⟫ - (c - ⟪b, n⟫) / s) 0 = min (s * ⟪R x, n⟫ + ⟪b, n⟫ - c) 0 := by
    rw [mul_min_of_nonneg _ _ hs.le, mul_zero]
    congr 1
    field_simp
    ring
  simp only [planeFold, similarity, inner_add_left, real_inner_smul_left, hin, map_sub, map_smul,
    R.apply_symm_apply, ← hmin]
  module

/-- LAW `similarity_merge`. Two similarities are one. -/
theorem similarity_comp (R Q : E ≃ₗᵢ[ℝ] E) (s r : ℝ) (b a x : E) :
    similarity Q r a (similarity R s b x) = similarity (R.trans Q) (r * s) (r • Q b + a) x := by
  simp only [similarity, map_add, map_smul, LinearIsometryEquiv.trans_apply]
  module

/-- One step of a chain. -/
inductive Step (E : Type*) [NormedAddCommGroup E] [InnerProductSpace ℝ E]
  | fold (n : E) (c : ℝ)
  | move (R : E ≃ₗᵢ[ℝ] E) (s : ℝ) (hs : 0 < s) (b : E)

def Step.apply : Step E → E → E
  | .fold n c => planeFold n c
  | .move R s _ b => similarity R s b

def runSteps (steps : List (Step E)) (x : E) : E := steps.foldl (fun p t => t.apply p) x

def runFolds (folds : List (E × ℝ)) (x : E) : E := folds.foldl (fun p m => planeFold m.1 m.2 p) x

/-- LAW `normal_form`. Any chain, of any length, in any order and any dimension, equals
the same number of folds or fewer acting on the point itself, then one similarity. -/
theorem normal_form (steps : List (Step E)) :
    ∃ (folds : List (E × ℝ)) (R : E ≃ₗᵢ[ℝ] E) (s : ℝ) (b : E),
      0 < s ∧ folds.length ≤ steps.length ∧
      ∀ x, runSteps steps x = similarity R s b (runFolds folds x) := by
  induction steps using List.reverseRecOn with
  | nil =>
    exact ⟨[], LinearIsometryEquiv.refl ℝ E, 1, 0, one_pos, le_rfl, fun x => by
      simp [runSteps, runFolds, similarity]⟩
  | append_singleton rest t ih =>
    obtain ⟨folds, R, s, b, hs, hlen, h⟩ := ih
    have hrun : ∀ x, runSteps (rest ++ [t]) x = t.apply (runSteps rest x) := fun x => by
      simp [runSteps, List.foldl_append]
    cases t with
    | fold n c =>
      refine ⟨folds ++ [(R.symm n, (c - ⟪b, n⟫) / s)], R, s, b, hs, by simpa using hlen, fun x => ?_⟩
      rw [hrun, h, Step.apply, planeFold_similarity R hs]
      simp [runFolds, List.foldl_append]
    | move Q r hr a =>
      refine ⟨folds, R.trans Q, r * s, r • Q b + a, mul_pos hr hs,
        hlen.trans (by simp), fun x => ?_⟩
      rw [hrun, h, Step.apply, similarity_comp]
end Normal

end Threshold
