import ThresholdProofs.Loop
import Mathlib.Analysis.InnerProductSpace.Projection.Reflection

/-!
# Copies of any size

When copies are too large for their region, folding cuts them at the mirrors. The picture is
then the parent, and in each site's region the part of its copy that lies there. The mirror
between two sites carries one copy onto the other, so the cut halves meet without a seam, and
the walk is right for copies of every size.
-/

namespace Threshold

open Set Metric
open scoped RealInnerProductSpace

variable {E : Type*} [NormedAddCommGroup E] [InnerProductSpace ℝ E]

/-- The points at least as near to the site `c` as to any other, mirrors included. The stretches
of the loop start on a mirror, so this is the region they need. -/
def region (sites : Set E) (c : E) : Set E := {x | ∀ e ∈ sites, 0 ≤ ⟪x, c - e⟫}

/-- The mirror between two sites. -/
noncomputable def swap (c e : E) : E ≃ₗᵢ[ℝ] E := (ℝ ∙ (c - e))ᗮ.reflection

theorem swap_left {c e : E} (h : ‖c‖ = ‖e‖) : swap c e c = e := Submodule.reflection_sub h

theorem swap_right {c e : E} (h : ‖c‖ = ‖e‖) : swap c e e = c := by
  have := congrArg (swap c e) (swap_left h)
  rw [← this]; exact Submodule.reflection_reflection _ c

theorem swap_of_inner_eq_zero {c e x : E} (h : ⟪x, c - e⟫ = 0) : swap c e x = x :=
  Submodule.reflection_mem_subspace_eq_self
    (Submodule.mem_orthogonal_singleton_iff_inner_left.2 h)

/-- One level of a repeat as it is drawn: the parent, and every copy inside its own region. -/
def cutLevel (P D : Set E) (s : ℝ) (sites : Set E) : Set E :=
  P ∪ ⋃ c ∈ sites, (fun x => s • x + c) '' D ∩ region sites c

/-- LAW `no_seam`. On the mirror between two sites, a point is in one copy exactly when it is
in the other. -/
theorem copy_iff_of_mirror {D : Set E} {s : ℝ} {c e x : E} (hnorm : ‖c‖ = ‖e‖)
    (hD : swap c e '' D = D) (hx : ⟪x, c - e⟫ = 0) :
    x ∈ (fun y => s • y + c) '' D ↔ x ∈ (fun y => s • y + e) '' D := by
  have h := image_copy_unturned (swap c e) hD s c
  rw [swap_left hnorm] at h
  rw [← h]
  constructor
  · intro hxc; exact ⟨x, hxc, swap_of_inner_eq_zero hx⟩
  · rintro ⟨y, hy, hyx⟩
    have : y = x := (swap c e).injective (hyx.trans (swap_of_inner_eq_zero hx).symm)
    exact this ▸ hy

/-- LAW `one_copy_any_size`. In a site's region, mirrors included, only its own copy and the
parent are drawn. No condition on the size of the copies. -/
theorem cutLevel_inter_region {P D : Set E} {s : ℝ} {sites : Set E} {c : E} (hc : c ∈ sites)
    (hnorm : ∀ e ∈ sites, ‖c‖ = ‖e‖) (hD : ∀ e ∈ sites, swap c e '' D = D) :
    cutLevel P D s sites ∩ region sites c ⊆ P ∪ (fun x => s • x + c) '' D := by
  rintro x ⟨hx | hx, hreg⟩
  · exact Or.inl hx
  obtain ⟨e, he, hxe, hxr⟩ := mem_iUnion₂.1 hx
  have h₁ := hreg e he
  have h₂ := hxr c hc
  have h₃ : ⟪x, c - e⟫ = 0 := by
    have : ⟪x, e - c⟫ = -⟪x, c - e⟫ := by rw [← inner_neg_right, neg_sub]
    linarith
  exact Or.inr ((copy_iff_of_mirror (hnorm e he) (hD e he) h₃).2 hxe)

/-- LAW `uncut_is_whole`. When every copy fits in its region, nothing is cut: the picture is the
parent and all the copies, whole. -/
theorem cutLevel_eq_level {P D : Set E} {s B : ℝ} (hs : 0 ≤ s) (hD : D ⊆ closedBall 0 B)
    {sites : Set E} (hnorm : ∀ c ∈ sites, ∀ e ∈ sites, ‖c‖ = ‖e‖)
    (hgap : ∀ c ∈ sites, ∀ e ∈ sites, e ≠ c → s * B ≤ ‖e - c‖ / 2) :
    cutLevel P D s sites = level P D s sites := by
  refine congrArg (P ∪ ·) (iUnion₂_congr fun c hc => inter_eq_left.2 ?_)
  rintro _ ⟨y, hy, rfl⟩ e he
  have hy := hD hy
  rw [mem_closedBall, dist_zero_right] at hy
  rcases eq_or_ne e c with rfl | hec
  · simp
  have h₁ : -(s * B * ‖c - e‖) ≤ ⟪s • y, c - e⟫ := by
    have h := abs_real_inner_le_norm (s • y) (c - e)
    rw [norm_smul, Real.norm_of_nonneg hs] at h
    have h' : s * ‖y‖ * ‖c - e‖ ≤ s * B * ‖c - e‖ :=
      mul_le_mul_of_nonneg_right (mul_le_mul_of_nonneg_left hy hs) (norm_nonneg _)
    linarith [(abs_le.1 h).1]
  have h₂ : ⟪c, c - e⟫ = ‖c - e‖ ^ 2 / 2 := by
    rw [norm_sub_sq_real, hnorm e he c hc, inner_sub_right, real_inner_self_eq_norm_sq]; ring
  have h₃ := hgap c hc e he hec
  rw [norm_sub_rev] at h₃
  simp only
  rw [inner_add_left, h₂]
  nlinarith [mul_le_mul_of_nonneg_right h₃ (norm_nonneg (c - e))]

/-- LAW `cut_symmetric`. Cutting keeps the symmetry, so it can be repeated at every depth. -/
theorem cutLevel_symmetric (g : E ≃ₗᵢ[ℝ] E) {P D : Set E} (hP : g '' P = P) (hD : g '' D = D)
    (s : ℝ) {sites : Set E} (hsites : g '' sites = sites) :
    g '' cutLevel P D s sites = cutLevel P D s sites := by
  have hregion : ∀ c, g '' region sites c = region sites (g c) := by
    intro c
    ext x
    constructor
    · rintro ⟨y, hy, rfl⟩ e he
      rw [← hsites] at he
      obtain ⟨e', he', rfl⟩ := he
      rw [← map_sub, g.inner_map_map]; exact hy e' he'
    · intro hx
      refine ⟨g.symm x, fun e he => ?_, g.apply_symm_apply x⟩
      rw [← g.inner_map_map, g.apply_symm_apply, map_sub]
      exact hx (g e) (hsites ▸ mem_image_of_mem g he)
  rw [cutLevel, image_union, hP, image_iUnion₂]
  congr 1
  simp_rw [image_inter g.injective, image_copy_unturned g hD, hregion]
  have h := biUnion_image (s := sites) (f := g)
    (g := fun c => (fun x => s • x + c) '' D ∩ region sites c)
  rw [hsites] at h
  exact h.symm

/-- The whole shape: `P` with `k` levels of copies, cut where they do not fit. -/
def cutRepeat (P : Set E) (s : ℝ) (sites : Set E) : ℕ → Set E
  | 0 => P
  | k + 1 => cutLevel P (cutRepeat P s sites k) s sites

/-- LAW `cut_symmetric_all`. A symmetry of the parent and the sites is one of the shape, at
every depth. -/
theorem cutRepeat_symmetric (g : E ≃ₗᵢ[ℝ] E) {P : Set E} (hP : g '' P = P) (s : ℝ)
    {sites : Set E} (hsites : g '' sites = sites) (k : ℕ) :
    g '' cutRepeat P s sites k = cutRepeat P s sites k := by
  induction k with
  | zero => exact hP
  | succ k ih => exact cutLevel_symmetric g hP ih s hsites

/-- LAW `cut_container`. The engine's containers hold the cut shape too. -/
theorem cutLevel_subset_level (P D : Set E) (s : ℝ) (sites : Set E) :
    cutLevel P D s sites ⊆ level P D s sites :=
  union_subset_union_right _ (iUnion₂_mono fun _ _ => inter_subset_left)

/-- LAW `cut_piece`. What `descend` needs, for copies of any size and with the mirrors
included: in a site's region, once the parent is seen, only its copy is new. -/
theorem cut_piece {φ : E → E} (hφ : Function.Injective φ) {P D : Set E} {s : ℝ} {sites : Set E}
    {c : E} (hc : c ∈ sites) (hnorm : ∀ e ∈ sites, ‖c‖ = ‖e‖)
    (hD : ∀ e ∈ sites, swap c e '' D = D) {r : ℝ → E} {t e : ℝ} {best : WithTop ℝ}
    (hregion : ∀ τ, t ≤ τ → τ < e → r τ ∈ φ '' region sites c)
    (hparent : Seen r t e (φ '' P) best) :
    ∀ τ, t ≤ τ → τ < e → r τ ∈ φ '' cutLevel P D s sites →
      best ≤ τ ∨ r τ ∈ φ '' ((fun x => s • x + c) '' D ∩ region sites c) := by
  intro τ h₁ h₂ hτ
  have hboth : r τ ∈ φ '' (cutLevel P D s sites ∩ region sites c) := by
    rw [image_inter hφ]; exact ⟨hτ, hregion τ h₁ h₂⟩
  obtain ⟨y, hy, hyr⟩ := hboth
  rcases cutLevel_inter_region hc hnorm hD hy with hP | hC
  · exact Or.inl (hparent τ h₁ h₂ ⟨y, hP, hyr⟩)
  · exact Or.inr ⟨y, ⟨hC, hy.2⟩, hyr⟩

/-- LAW `cut_skip`. What `advance` needs: with the parent seen and the copy missed, the level
has nothing to add in this region. -/
theorem cut_skip {φ : E → E} (hφ : Function.Injective φ) {P D : Set E} {s : ℝ} {sites : Set E}
    {c : E} (hc : c ∈ sites) (hnorm : ∀ e ∈ sites, ‖c‖ = ‖e‖)
    (hD : ∀ e ∈ sites, swap c e '' D = D) {r : ℝ → E} {t e : ℝ} {best : WithTop ℝ}
    (hregion : ∀ τ, t ≤ τ → τ < e → r τ ∈ φ '' region sites c)
    (hparent : Seen r t e (φ '' P) best)
    (hcopy : Clear (φ '' ((fun x => s • x + c) '' D)) r t e) :
    Seen r t e (φ '' cutLevel P D s sites) best := fun τ h₁ h₂ hτ =>
  (cut_piece hφ hc hnorm hD hregion hparent τ h₁ h₂ hτ).resolve_right fun h =>
    hcopy τ h₁ h₂ (image_mono inter_subset_left h)

/-- LAW `not_already_inside`. The ray never starts a stretch deep inside a ball it has not seen.
`g` is the mirror it stands on; just before, it was where `g '' B` is drawn. If it stood inside
`B` it would have been inside `g '' B`, and so inside the shape, already. -/
theorem not_mem_interior_of_clear {S B : Set E} {r : ℝ → E} (hr : Continuous r) {a t : ℝ}
    (hat : a < t) (hclear : Clear S r a t) (g : E ≃ₗᵢ[ℝ] E) (hg : g (r t) = r t)
    (hdrawn : ∀ τ, a ≤ τ → τ < t → r τ ∈ g '' B → r τ ∈ S) : r t ∉ interior B := by
  intro hin
  have hopen : IsOpen (r ⁻¹' (g '' interior B)) :=
    (g.toHomeomorph.isOpenMap _ isOpen_interior).preimage hr
  have hmem : t ∈ r ⁻¹' (g '' interior B) := ⟨r t, hin, hg⟩
  obtain ⟨δ, hδ, hball⟩ := Metric.isOpen_iff.1 hopen t hmem
  have hlt : max a (t - δ / 2) < t := max_lt hat (by linarith)
  have hτ : max a (t - δ / 2) ∈ Metric.ball t δ := by
    rw [Metric.mem_ball, Real.dist_eq, abs_sub_comm, abs_of_pos (sub_pos.2 hlt)]
    linarith [le_max_right a (t - δ / 2)]
  exact hclear _ (le_max_left _ _) hlt
    (hdrawn _ (le_max_left _ _) hlt (image_mono interior_subset (hball hτ)))

section Cube
variable {ι : Type*}

/-- The sites of the cube family: both ways along every axis, at distance `a`. -/
def cubeSites (b : ι → E) (a : ℝ) : Set E := {x | ∃ i, x = a • b i ∨ x = -(a • b i)}

theorem norm_of_mem_cubeSites {b : ι → E} (hb : Orthonormal ℝ b) {a : ℝ} {x : E}
    (hx : x ∈ cubeSites b a) : ‖x‖ = |a| := by
  obtain ⟨i, rfl | rfl⟩ := hx <;> simp [norm_smul, hb.1 i]

/-- LAW `cube_qualifies`. The mirror between any two cube sites carries the sites to themselves,
so every law above holds for the cube family, in any dimension. -/
theorem swap_cubeSites {b : ι → E} (hb : Orthonormal ℝ b) {a : ℝ} {c e : E}
    (hc : c ∈ cubeSites b a) (he : e ∈ cubeSites b a) :
    swap c e '' cubeSites b a = cubeSites b a := by
  have hnorm : ‖c‖ = ‖e‖ := (norm_of_mem_cubeSites hb hc).trans (norm_of_mem_cubeSites hb he).symm
  have hneg : ∀ x ∈ cubeSites b a, -x ∈ cubeSites b a := by
    rintro x ⟨i, rfl | rfl⟩
    · exact ⟨i, Or.inr rfl⟩
    · exact ⟨i, Or.inl (neg_neg _)⟩
  -- a site is `c` or `e`, up to sign, or at right angles to both
  have hcase : ∀ x ∈ cubeSites b a, ∀ y ∈ cubeSites b a, x = y ∨ x = -y ∨ ⟪x, y⟫ = 0 := by
    rintro x ⟨i, hx⟩ y ⟨j, hy⟩
    rcases eq_or_ne i j with rfl | hij
    · rcases hx with rfl | rfl <;> rcases hy with rfl | rfl <;> simp
    · have h0 : ⟪b i, b j⟫ = 0 := hb.2 hij
      refine Or.inr (Or.inr ?_)
      rcases hx with rfl | rfl <;> rcases hy with rfl | rfl <;>
        simp [inner_neg_left, inner_neg_right, real_inner_smul_left, real_inner_smul_right, h0]
  have hmaps : ∀ x ∈ cubeSites b a, swap c e x ∈ cubeSites b a := by
    intro x hx
    rcases hcase x hx c hc with rfl | rfl | h₁
    · rw [swap_left hnorm]; exact he
    · rw [map_neg, swap_left hnorm]; exact hneg e he
    rcases hcase x hx e he with rfl | rfl | h₂
    · rw [swap_right hnorm]; exact hc
    · rw [map_neg, swap_right hnorm]; exact hneg c hc
    · rw [swap_of_inner_eq_zero (by rw [inner_sub_right, h₁, h₂, sub_zero])]; exact hx
  refine Subset.antisymm (image_subset_iff.2 hmaps) fun x hx =>
    ⟨swap c e x, hmaps x hx, Submodule.reflection_reflection _ x⟩

/-- The parent ball has every symmetry. -/
theorem image_closedBall (g : E ≃ₗᵢ[ℝ] E) (R : ℝ) : g '' closedBall 0 R = closedBall 0 R := by
  rw [g.image_closedBall, map_zero]

/-- LAW `cube_any_size`. The engine's shape, whole: balls on balls with cube symmetry, `k` levels,
any copy size, any dimension. In a site's region only that site's copy is new. -/
theorem cube_cut_piece {b : ι → E} (hb : Orthonormal ℝ b) (a s : ℝ) (k : ℕ) {c : E}
    (hc : c ∈ cubeSites b a) {φ : E → E} (hφ : Function.Injective φ) {r : ℝ → E} {t e : ℝ}
    {best : WithTop ℝ}
    (hregion : ∀ τ, t ≤ τ → τ < e → r τ ∈ φ '' region (cubeSites b a) c)
    (hparent : Seen r t e (φ '' closedBall 0 1) best) :
    ∀ τ, t ≤ τ → τ < e → r τ ∈ φ '' cutRepeat (closedBall 0 1) s (cubeSites b a) (k + 1) →
      best ≤ τ ∨ r τ ∈ φ '' ((fun x => s • x + c) ''
        cutRepeat (closedBall 0 1) s (cubeSites b a) k ∩ region (cubeSites b a) c) :=
  cut_piece hφ hc
    (fun _ he => (norm_of_mem_cubeSites hb hc).trans (norm_of_mem_cubeSites hb he).symm)
    (fun _ he => cutRepeat_symmetric _ (image_closedBall _ _) s (swap_cubeSites hb hc he) k)
    hregion hparent
end Cube

end Threshold
