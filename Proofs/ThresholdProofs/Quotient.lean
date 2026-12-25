import Mathlib.Analysis.InnerProductSpace.Basic
import Mathlib.Topology.MetricSpace.HausdorffDistance
import Mathlib.Topology.MetricSpace.IsometricSMul
import Mathlib.Tactic

/-!
# Exact distances through quotients

`T` folds space onto a region `C` (a chamber, a half-plane, a line). It is a
*quotient onto `C`* when it never increases a distance and every distance inside
`C` is achieved by a real point upstairs. Then measuring after `T` gives the true
distance, in any metric space and so in any dimension.
-/

namespace Threshold

open Metric Set

variable {X Y : Type*} [PseudoMetricSpace X] [PseudoMetricSpace Y]

structure IsQuotientOnto (T : X → Y) (C : Set Y) : Prop where
  dist_le : ∀ x x', dist (T x) (T x') ≤ dist x x'
  mem : ∀ x, T x ∈ C
  lift : ∀ x, ∀ y ∈ C, ∃ x', T x' = y ∧ dist x x' = dist (T x) y

/-- LAW `lipschitz_safe`. A map that never increases a distance gives a safe march
step: the measured distance never exceeds the true one. -/
theorem lipschitz_safe {T : X → Y} (h : ∀ x x', dist (T x) (T x') ≤ dist x x')
    {S : Set Y} (hne : (T ⁻¹' S).Nonempty) (x : X) :
    infDist (T x) S ≤ infDist x (T ⁻¹' S) :=
  (le_infDist hne).2 fun x' hx' =>
    (infDist_le_dist_of_mem (show T x' ∈ S from hx')).trans (h x x')

/-- LAW `quotient_exact`. Content inside the region: the distance is exact. -/
theorem IsQuotientOnto.exact {T : X → Y} {C : Set Y} (h : IsQuotientOnto T C)
    {S : Set Y} (hS : S ⊆ C) (x : X) :
    infDist x (T ⁻¹' S) = infDist (T x) S := by
  rcases S.eq_empty_or_nonempty with rfl | hne
  · simp
  have hpre : (T ⁻¹' S).Nonempty := by
    obtain ⟨y, hy⟩ := hne
    obtain ⟨x', hx', -⟩ := h.lift x y (hS hy)
    exact ⟨x', by simpa [hx'] using hy⟩
  refine le_antisymm ((le_infDist hne).2 fun y hy => ?_) (lipschitz_safe h.dist_le hpre x)
  obtain ⟨x', hx', hd⟩ := h.lift x y (hS hy)
  rw [← hd]
  exact infDist_le_dist_of_mem (by simpa [hx'] using hy)

/-- LAW `fold_exact`. A fold of a space into itself is also exact for content that
crosses its mirrors, provided folding the content does not leave it. Content with
the symmetry of the mirrors it touches is the usual case. -/
theorem IsQuotientOnto.exact_of_mapsTo {T : X → X} {C : Set X} (h : IsQuotientOnto T C)
    (hfix : ∀ y ∈ C, T y = y) {S : Set X} (hS : MapsTo T S S) (x : X) :
    infDist x (T ⁻¹' S) = infDist (T x) S := by
  rcases S.eq_empty_or_nonempty with rfl | hne
  · simp
  have hpre : (T ⁻¹' S).Nonempty := hne.mono hS
  refine le_antisymm ((le_infDist hne).2 fun y hy => ?_) (lipschitz_safe h.dist_le hpre x)
  obtain ⟨x', hx', hd⟩ := h.lift x (T y) (h.mem y)
  calc infDist x (T ⁻¹' S) ≤ dist x x' :=
        infDist_le_dist_of_mem (by simpa [hx'] using hS hy)
    _ = dist (T (T x)) (T y) := by rw [hd, hfix _ (h.mem x)]
    _ ≤ dist (T x) y := h.dist_le _ _

/-- LAW `chain_exact`. Two folds in a row are exact when what the second one draws
stays inside the region of the first. Without that condition the chain is only safe. -/
theorem IsQuotientOnto.chain_exact {Z : Type*} [PseudoMetricSpace Z]
    {T : X → Y} {U : Y → Z} {C : Set Y} {D : Set Z}
    (hT : IsQuotientOnto T C) (hU : IsQuotientOnto U D)
    {S : Set Z} (hS : S ⊆ D) (clear : U ⁻¹' S ⊆ C) (x : X) :
    infDist x (U ∘ T ⁻¹' S) = infDist (U (T x)) S := by
  rw [preimage_comp, hT.exact clear, hU.exact hS]

/-- LAW `group_quotient`. Choosing one point per orbit of a group of rigid motions is
a quotient as soon as the choice never increases a distance. Polytope folds, tilings
and revolution are all of this form. -/
theorem IsQuotientOnto.of_group {G : Type*} [Group G] [MulAction G X] [IsIsometricSMul G X]
    {T : X → X} {C : Set X} (hlip : ∀ x x', dist (T x) (T x') ≤ dist x x')
    (hmem : ∀ x, T x ∈ C) (hfix : ∀ y ∈ C, T y = y)
    (horbit : ∀ x, ∃ g : G, T x = g • x) (hinv : ∀ (g : G) x, T (g • x) = T x) :
    IsQuotientOnto T C where
  dist_le := hlip
  mem := hmem
  lift x y hy := by
    obtain ⟨g, hg⟩ := horbit x
    refine ⟨g⁻¹ • y, by rw [hinv, hfix y hy], ?_⟩
    rw [hg, ← dist_smul g x (g⁻¹ • y), smul_inv_smul]

/-- LAW `similarity_exact`. A uniform scale by `r` divides every distance by `r`, exactly. -/
theorem similarity_exact {T : X → Y} {r : ℝ} (hr : 0 < r) (hsurj : Function.Surjective T)
    (h : ∀ x x', dist (T x) (T x') = r * dist x x') (S : Set Y) (x : X) :
    infDist x (T ⁻¹' S) = infDist (T x) S / r := by
  rcases S.eq_empty_or_nonempty with rfl | hne
  · simp
  rw [eq_div_iff hr.ne', mul_comm]
  refine le_antisymm ((le_infDist hne).2 fun y hy => ?_) ?_
  · obtain ⟨x', rfl⟩ := hsurj y
    rw [h]
    exact mul_le_mul_of_nonneg_left (infDist_le_dist_of_mem hy) hr.le
  · rw [← div_le_iff₀' hr]
    refine (le_infDist (hne.preimage hsurj)).2 fun x' hx' => ?_
    rw [div_le_iff₀' hr, ← h]
    exact infDist_le_dist_of_mem hx'

end Threshold
