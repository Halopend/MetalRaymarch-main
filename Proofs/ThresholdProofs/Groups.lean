import ThresholdProofs.Ray

/-!
# Repeats made of mirrors

Folding by the walls of a chamber, over and over, always ends inside the chamber, because
every fold that does anything brings the point nearer to a point inside it. This needs no
table of groups, so it covers every polytope in every dimension.
-/

namespace Threshold

open Metric Set
open scoped RealInnerProductSpace

variable {E : Type*} [NormedAddCommGroup E] [InnerProductSpace ℝ E]

/-- LAW `fold_approaches`. A fold never moves away from a point inside the chamber. -/
theorem mirrorFold_dist_center_le {n c : E} (hn : ‖n‖ = 1) (hc : 0 ≤ ⟪c, n⟫) (x : E) :
    dist (mirrorFold n x) c ≤ dist x c := by
  simpa [mirrorFold_of_nonneg hc] using mirrorFold_dist_le hn x c

/-- ... and moves strictly nearer when it does anything. -/
theorem mirrorFold_dist_center_lt {n c x : E} (hn : ‖n‖ = 1) (hc : 0 < ⟪c, n⟫)
    (hx : ⟪x, n⟫ < 0) : dist (mirrorFold n x) c < dist x c := by
  rw [mirrorFold_of_nonpos hx.le, dist_eq_norm, dist_eq_norm]
  refine lt_of_pow_lt_pow_left₀ 2 (norm_nonneg _) ?_
  have e : mirror n x - c = (x - c) - (2 * ⟪x, n⟫) • n := by simp only [mirror]; module
  rw [e, norm_sub_sq_real, real_inner_smul_right, norm_smul, hn, mul_one, Real.norm_eq_abs,
    sq_abs, inner_sub_left]
  nlinarith [mul_pos_of_neg_of_neg hx (neg_lt_zero.2 hc)]

theorem foldAll_dist_center_le {mirrors : List E} {c : E} (hn : ∀ n ∈ mirrors, ‖n‖ = 1)
    (hc : ∀ n ∈ mirrors, 0 < ⟪c, n⟫) (x : E) : dist (foldAll mirrors x) c ≤ dist x c := by
  induction mirrors generalizing x with
  | nil => simp [foldAll]
  | cons n rest ih =>
    exact (ih (fun m hm => hn m (List.mem_cons_of_mem _ hm))
      (fun m hm => hc m (List.mem_cons_of_mem _ hm)) (mirrorFold n x)).trans
      (mirrorFold_dist_center_le (hn n List.mem_cons_self) (hc n List.mem_cons_self).le x)

/-- One pass over the mirrors strictly approaches the centre, unless the point is inside. -/
theorem foldAll_dist_center_lt {mirrors : List E} {c x : E} (hn : ∀ n ∈ mirrors, ‖n‖ = 1)
    (hc : ∀ n ∈ mirrors, 0 < ⟪c, n⟫) (hx : ∃ n ∈ mirrors, ⟪x, n⟫ < 0) :
    dist (foldAll mirrors x) c < dist x c := by
  induction mirrors generalizing x with
  | nil => obtain ⟨n, hm, -⟩ := hx; exact absurd hm List.not_mem_nil
  | cons n rest ih =>
    have hn' := fun m hm => hn m (List.mem_cons_of_mem n hm)
    have hc' := fun m hm => hc m (List.mem_cons_of_mem n hm)
    change dist (foldAll rest (mirrorFold n x)) c < dist x c
    rcases lt_or_ge ⟪x, n⟫ 0 with h | h
    · exact (foldAll_dist_center_le hn' hc' _).trans_lt
        (mirrorFold_dist_center_lt (hn n List.mem_cons_self) (hc n List.mem_cons_self) h)
    · rw [mirrorFold_of_nonneg h]
      obtain ⟨m, hm, hmx⟩ := hx
      rcases List.mem_cons.1 hm with rfl | hm
      · exact absurd hmx (not_lt.2 h)
      · exact ih hn' hc' ⟨m, hm, hmx⟩

/-- LAW `fold_finishes`. If the mirrors only ever send `x` to finitely many places, which is
true of every polytope group, enough passes end inside the chamber: on the positive side of
every mirror. -/
theorem foldAll_reaches_chamber {mirrors : List E} {c x : E} (hn : ∀ n ∈ mirrors, ‖n‖ = 1)
    (hc : ∀ n ∈ mirrors, 0 < ⟪c, n⟫) {O : Set E} (hO : O.Finite) (hx : x ∈ O)
    (hclosed : ∀ y ∈ O, foldAll mirrors y ∈ O) :
    ∃ k, ∀ n ∈ mirrors, 0 ≤ ⟪(foldAll mirrors)^[k] x, n⟫ := by
  by_contra hcon
  push Not at hcon
  have hmem : ∀ k, (foldAll mirrors)^[k] x ∈ O := fun k => by
    induction k with
    | zero => exact hx
    | succ k ih => rw [Function.iterate_succ_apply']; exact hclosed _ ih
  have hanti : StrictAnti fun k => dist ((foldAll mirrors)^[k] x) c :=
    strictAnti_nat_of_succ_lt fun k => by
      rw [Function.iterate_succ_apply']
      exact foldAll_dist_center_lt hn hc (hcon k)
  have hinj : Function.Injective fun k => (foldAll mirrors)^[k] x := fun a b hab =>
    hanti.injective (congrArg (fun z => dist z c) hab)
  exact Set.infinite_of_injective_forall_mem hinj hmem hO

/-- LAW `ray_pieces`. A ray meets the mirrors of a repeat at most once each, so it is cut
into at most (number of mirrors + 1) straight pieces, however many copies there are. -/
theorem crossings_le (N : Finset E) (o d : E) (h : ∀ n ∈ N, ⟪d, n⟫ ≠ 0) :
    {t | ∃ n ∈ N, ⟪ray o d t, n⟫ = 0}.encard ≤ N.card := by
  classical
  induction N using Finset.induction_on with
  | empty => simp
  | insert n N hnN ih =>
    have e : {t | ∃ m ∈ insert n N, ⟪ray o d t, m⟫ = 0}
        = {t | ⟪ray o d t, n⟫ = 0} ∪ {t | ∃ m ∈ N, ⟪ray o d t, m⟫ = 0} := by
      ext t; simp
    rw [e, Finset.card_insert_of_notMem hnN]
    refine (Set.encard_union_le _ _).trans ?_
    have h₁ : {t | ⟪ray o d t, n⟫ = 0}.encard ≤ 1 := Set.encard_le_one_iff_subsingleton.2
      (mirror_crossed_once (h n (Finset.mem_insert_self _ _)) o 0)
    have h₂ := ih fun m hm => h m (Finset.mem_insert_of_mem hm)
    calc _ ≤ 1 + (N.card : ℕ∞) := add_le_add h₁ h₂
      _ = ((N.card + 1 : ℕ) : ℕ∞) := by push_cast; exact add_comm _ _

/-- LAW `unturned_copy`. When the child `D` already has the symmetry `g`, the copy that `g`
makes of "`D` scaled by `s` and moved to `c`" is `D` scaled by `s` and moved to `g c`: moved,
and not turned. So a ray can step between copies and levels by adding a vector. -/
theorem image_copy_unturned (g : E ≃ₗᵢ[ℝ] E) {D : Set E} (hD : g '' D = D) (s : ℝ) (c : E) :
    g '' ((fun x => s • x + c) '' D) = (fun x => s • x + g c) '' D := by
  conv_rhs => rw [← hD]
  rw [Set.image_image, Set.image_image]
  exact Set.image_congr fun x _ => by simp

end Threshold
