import ThresholdProofs.FoldLists

/-!
# Any route into a chamber will do

Folding by the walls over and over is one way into the chamber. Dropping signs and sorting is another, and
shorter. The distance does not depend on the way.
-/

namespace Threshold
open Metric
variable {E : Type*} [NormedAddCommGroup E] [InnerProductSpace ℝ E]

/-- LAW `any_route`. Reflect a point in any mirrors of a shape, in any order, chosen as one likes from where the
point is. Its distance to the shape stays the same. So the shape may be measured wherever that ends, and only
ending in the chamber matters, not how. -/
theorem any_route {S : Set E} {route : List E} (hn : ∀ n ∈ route, ‖n‖ = 1)
    (hS : ∀ n ∈ route, ∀ x, mirror n x ∈ S ↔ x ∈ S) (x : E) :
    infDist (route.foldl (fun y n => mirror n y) x) S = infDist x S := by
  induction route generalizing x with
  | nil => rfl
  | cons n rest ih =>
    rw [List.foldl_cons, ih (fun m hm => hn m (List.mem_cons_of_mem _ hm)) (fun m hm => hS m (List.mem_cons_of_mem _ hm))]
    have h1 := hn n List.mem_cons_self
    have h2 := hS n List.mem_cons_self
    have isom : Isometry (mirror n : E → E) := by
      refine Isometry.of_dist_eq fun a b => ?_
      have hsub : mirror n a - mirror n b = mirror n (a - b) := by
        simp only [mirror, inner_sub_left]; module
      rw [dist_eq_norm, dist_eq_norm, hsub]
      have hsq : ‖mirror n (a - b)‖ ^ 2 = ‖a - b‖ ^ 2 := by
        rw [← real_inner_self_eq_norm_sq, inner_mirror_left, mirror_mirror h1, real_inner_self_eq_norm_sq]
      exact (sq_eq_sq₀ (norm_nonneg _) (norm_nonneg _)).1 hsq
    have image : mirror n '' S = S := by
      ext y; constructor
      · rintro ⟨z, hz, rfl⟩; exact (h2 z).2 hz
      · intro hy; exact ⟨mirror n y, (h2 y).2 hy, mirror_mirror h1 y⟩
    calc infDist (mirror n x) S = infDist (mirror n x) (mirror n '' S) := by rw [image]
      _ = infDist x S := infDist_image isom

end Threshold
