import ThresholdProofs.Cut

/-!
# Turned levels

A level may turn its copies by `Q`. Three cases, from cheapest to most general:

1. `Q` carries the child onto itself: nothing changes.
2. `Q` respects the site: each site still has one region and one copy, and the copy at a site
   is the first one carried there by any symmetry that reaches it.
3. Any `Q`, and any child at all: the shape is what folding draws, and the regions are where
   the fold acts as one rigid motion.
-/

namespace Threshold

open Set Metric
open scoped RealInnerProductSpace

variable {E : Type*} [NormedAddCommGroup E] [InnerProductSpace ℝ E]

/-- LAW `turn_keeps_container`. Turning a child does not change its container. -/
theorem turned_subset_ball (Q : E ≃ₗᵢ[ℝ] E) {D : Set E} {B : ℝ} (hD : D ⊆ closedBall 0 B) :
    Q '' D ⊆ closedBall 0 B := by
  rw [← image_closedBall Q B]; exact image_mono hD

/-- LAW `free_turn`. A turn that carries the child onto itself is free. -/
theorem free_turn {Q : E ≃ₗᵢ[ℝ] E} {D : Set E} (hQ : Q '' D = D) (s : ℝ) (c : E) :
    (fun x => s • Q x + c) '' D = (fun x => s • x + c) '' D := by
  conv_rhs => rw [← hQ]
  rw [image_image]

/-! ### Turns that respect the site -/

section Family

/-- A level whose copy at the site `c` is `K c`, cut to its region. -/
def cutFamily (P : Set E) (K : E → Set E) (sites : Set E) : Set E :=
  P ∪ ⋃ c ∈ sites, K c ∩ region sites c

/-- LAW `family_region`. One copy per region, for turned copies: it is enough that the mirror
between two sites carries one copy onto the other. -/
theorem cutFamily_inter_region {P : Set E} {K : E → Set E} {sites : Set E} {c : E}
    (hc : c ∈ sites) (hK : ∀ e ∈ sites, swap c e '' K c = K e) :
    cutFamily P K sites ∩ region sites c ⊆ P ∪ K c := by
  rintro x ⟨hx | hx, hreg⟩
  · exact Or.inl hx
  obtain ⟨e, he, hxe, hxr⟩ := mem_iUnion₂.1 hx
  have h₁ := hreg e he
  have h₂ := hxr c hc
  have h₃ : ⟪x, c - e⟫ = 0 := by
    have : ⟪x, e - c⟫ = -⟪x, c - e⟫ := by rw [← inner_neg_right, neg_sub]
    linarith
  rw [← hK e he] at hxe
  obtain ⟨y, hy, hyx⟩ := hxe
  have : y = x := (swap c e).injective (hyx.trans (swap_of_inner_eq_zero h₃).symm)
  exact Or.inr (this ▸ hy)

/-- The copy at `c`: the first copy, carried there by a symmetry in `G`. -/
def carriedCopy (G : Subgroup (E ≃ₗᵢ[ℝ] E)) (c₀ : E) (K₀ : Set E) (c : E) : Set E :=
  {x | ∃ g ∈ G, g c₀ = c ∧ x ∈ g '' K₀}

/-- LAW `carried_copy`. If the symmetries that keep the first site keep its copy, it does not
matter which symmetry carries the copy to another site. -/
theorem carriedCopy_eq {G : Subgroup (E ≃ₗᵢ[ℝ] E)} {c₀ : E} {K₀ : Set E}
    (hstab : ∀ h ∈ G, h c₀ = c₀ → h '' K₀ = K₀) {g : E ≃ₗᵢ[ℝ] E} (hg : g ∈ G) :
    carriedCopy G c₀ K₀ (g c₀) = g '' K₀ := by
  ext x
  constructor
  · rintro ⟨h, hh, hc, hx⟩
    have hs := hstab (g⁻¹ * h) (G.mul_mem (G.inv_mem hg) hh) (by
      change g.symm (h c₀) = c₀
      rw [hc, g.symm_apply_apply])
    have e : h '' K₀ = g '' ((g⁻¹ * h) '' K₀) := by
      rw [image_image]
      exact image_congr fun y _ => (g.apply_symm_apply (h y)).symm
    rw [e, hs] at hx; exact hx
  · exact fun hx => ⟨g, hg, rfl, hx⟩

/-- LAW `carried_moves`. Every symmetry carries copies to copies. -/
theorem image_carriedCopy {G : Subgroup (E ≃ₗᵢ[ℝ] E)} {c₀ : E} {K₀ : Set E} {h : E ≃ₗᵢ[ℝ] E}
    (hh : h ∈ G) (c : E) : h '' carriedCopy G c₀ K₀ c = carriedCopy G c₀ K₀ (h c) := by
  ext x
  constructor
  · rintro ⟨_, ⟨g, hg, rfl, y, hy, rfl⟩, rfl⟩
    exact ⟨h * g, G.mul_mem hh hg, rfl, y, hy, rfl⟩
  · rintro ⟨g, hg, hc, y, hy, rfl⟩
    refine ⟨h.symm (g y), ⟨h⁻¹ * g, G.mul_mem (G.inv_mem hh) hg, ?_, y, hy, rfl⟩,
      h.apply_symm_apply _⟩
    change h.symm (g c₀) = c
    rw [hc, h.symm_apply_apply]

/-- LAW `site_turn_region`. A level of turned copies, one region per site: the mirrors between
sites have to be symmetries of the repeat, and nothing is asked about size. -/
theorem carried_inter_region {G : Subgroup (E ≃ₗᵢ[ℝ] E)} {P K₀ : Set E} {c₀ c : E}
    {sites : Set E} (hc : c ∈ sites) (hnorm : ∀ e ∈ sites, ‖c‖ = ‖e‖)
    (hG : ∀ e ∈ sites, swap c e ∈ G) :
    cutFamily P (carriedCopy G c₀ K₀) sites ∩ region sites c ⊆ P ∪ carriedCopy G c₀ K₀ c :=
  cutFamily_inter_region hc fun e he => by
    rw [image_carriedCopy (hG e he), swap_left (hnorm e he)]

/-- LAW `site_turn_test`. When a turn `Q` respects the site: every symmetry `h` that keeps the
site, seen from the turned child, has to be a symmetry of the child. -/
theorem turned_copy_stable {D : Set E} {Q h : E ≃ₗᵢ[ℝ] E} {s : ℝ} {c₀ : E} (hh : h c₀ = c₀)
    (hD : (Q⁻¹ * h * Q) '' D = D) :
    h '' ((fun x => s • Q x + c₀) '' D) = (fun x => s • Q x + c₀) '' D := by
  conv_rhs => rw [← hD]
  rw [image_image, image_image]
  refine image_congr fun x _ => ?_
  have : Q ((Q⁻¹ * h * Q) x) = h (Q x) := Q.apply_symm_apply (h (Q x))
  simp only [map_add, map_smul, hh, this]

/-- LAW `site_turn_symmetric`. Such a level has all the symmetry of an unturned one, so turned
levels can be stacked. -/
theorem cutFamily_symmetric {G : Subgroup (E ≃ₗᵢ[ℝ] E)} {P K₀ : Set E} {c₀ : E} {sites : Set E}
    {g : E ≃ₗᵢ[ℝ] E} (hg : g ∈ G) (hP : g '' P = P) (hsites : g '' sites = sites) :
    g '' cutFamily P (carriedCopy G c₀ K₀) sites = cutFamily P (carriedCopy G c₀ K₀) sites := by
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
  rw [cutFamily, image_union, hP, image_iUnion₂]
  congr 1
  simp_rw [image_inter g.injective, image_carriedCopy hg, hregion]
  have h := biUnion_image (s := sites) (f := g)
    (g := fun c => carriedCopy G c₀ K₀ c ∩ region sites c)
  rw [hsites] at h
  exact h.symm
end Family

/-! ### Any turn, and any child -/

section Fold

/-- Which mirrors a point is behind, in the order the folds are made. -/
noncomputable def foldSides : List E → E → List Bool
  | [], _ => []
  | n :: rest, x => decide (0 ≤ ⟪x, n⟫) :: foldSides rest (mirrorFold n x)

/-- A mirror as a rigid motion. -/
noncomputable def mirrorMotion (n : E) : E ≃ₗᵢ[ℝ] E := (ℝ ∙ n)ᗮ.reflection

theorem mirrorMotion_apply {n : E} (hn : ‖n‖ = 1) (x : E) : mirrorMotion n x = mirror n x := by
  rw [mirrorMotion, Submodule.reflection_orthogonal_apply, Submodule.reflection_singleton_apply]
  simp only [hn, mirror, real_inner_comm n x]
  norm_num
  module

/-- The rigid motion that a list of folds amounts to, for points on the given sides. -/
noncomputable def foldMotion : List E → List Bool → E ≃ₗᵢ[ℝ] E
  | n :: rest, side :: sides =>
      (if side then LinearIsometryEquiv.refl ℝ E else mirrorMotion n).trans (foldMotion rest sides)
  | _, _ => LinearIsometryEquiv.refl ℝ E

/-- LAW `fold_is_rigid`. Folding a point moves it by one rigid motion, which depends only on the
sides it is on. So while a ray stays on the same sides, the folded ray is one straight ray. -/
theorem foldAll_eq_motion {mirrors : List E} (hn : ∀ n ∈ mirrors, ‖n‖ = 1) (x : E) :
    foldAll mirrors x = foldMotion mirrors (foldSides mirrors x) x := by
  induction mirrors generalizing x with
  | nil => rfl
  | cons n rest ih =>
    have hrest := ih (fun m hm => hn m (List.mem_cons_of_mem _ hm)) (mirrorFold n x)
    change foldAll rest (mirrorFold n x) = _
    rw [hrest]
    simp only [foldSides, foldMotion, LinearIsometryEquiv.trans_apply]
    congr 1
    by_cases h : 0 ≤ ⟪x, n⟫
    · simp [h, mirrorFold_of_nonneg h]
    · simp [h, mirrorFold_of_nonpos (not_le.1 h).le, mirrorMotion_apply (hn n List.mem_cons_self)]

/-- LAW `turn_piece`. What `descend` needs for any turn and any child. The shape is what the
fold `T` draws from a parent `P` and a copy `K`; `K` may be turned, cut or of another kind.
While the fold acts as the motion `g`, only `K`, carried back by `g`, is new. -/
theorem fold_piece {T : E → E} {g : E ≃ₗᵢ[ℝ] E} {P K : Set E} {r : ℝ → E} {t e : ℝ}
    {best : WithTop ℝ} (hregion : ∀ τ, t ≤ τ → τ < e → T (r τ) = g (r τ))
    (hparent : Seen r t e (g ⁻¹' P) best) :
    ∀ τ, t ≤ τ → τ < e → r τ ∈ T ⁻¹' (P ∪ K) → best ≤ τ ∨ r τ ∈ g ⁻¹' K := by
  intro τ h₁ h₂ hτ
  rw [mem_preimage, hregion τ h₁ h₂] at hτ
  exact hτ.imp_left (hparent τ h₁ h₂)

/-- LAW `turn_skip`. What `advance` needs: if the ray, folded and turned, misses the copy, the
level has nothing to add on this stretch. -/
theorem fold_skip {T : E → E} {g : E ≃ₗᵢ[ℝ] E} {P K : Set E} {r : ℝ → E} {t e : ℝ}
    {best : WithTop ℝ} (hregion : ∀ τ, t ≤ τ → τ < e → T (r τ) = g (r τ))
    (hparent : Seen r t e (g ⁻¹' P) best) (hcopy : Clear K (g ∘ r) t e) :
    Seen r t e (T ⁻¹' (P ∪ K)) best := fun τ h₁ h₂ hτ =>
  (fold_piece hregion hparent τ h₁ h₂ hτ).resolve_right (hcopy τ h₁ h₂)

omit [InnerProductSpace ℝ E] in
/-- LAW `turn_no_seam`. The fold is continuous, so nothing appears at a mirror: a ray that has
been clear does not start its next stretch deep inside the shape. -/
theorem fold_not_already_inside {T : E → E} (hT : ∀ x y, dist (T x) (T y) ≤ dist x y) {A : Set E}
    {r : ℝ → E} (hr : Continuous r) {a t : ℝ} (hat : a < t) (h : Clear (T ⁻¹' A) r a t) :
    T (r t) ∉ interior A := by
  intro hin
  have hcont : Continuous (T ∘ r) :=
    (LipschitzWith.of_dist_le_mul (K := 1) (by simpa using hT)).continuous.comp hr
  obtain ⟨δ, hδ, hball⟩ := Metric.isOpen_iff.1 (isOpen_interior.preimage hcont) t hin
  have hlt : max a (t - δ / 2) < t := max_lt hat (by linarith)
  have hτ : max a (t - δ / 2) ∈ Metric.ball t δ := by
    rw [Metric.mem_ball, Real.dist_eq, abs_sub_comm, abs_of_pos (sub_pos.2 hlt)]
    linarith [le_max_right a (t - δ / 2)]
  have hA : T (r (max a (t - δ / 2))) ∈ A := interior_subset (s := A) (hball hτ)
  exact h _ (le_max_left _ _) hlt hA

/-- LAW `turned_ray`. Going down a turned level: the ray in the child's own frame is the ray
moved back by the site, turned back by `Q` and scaled, with the same `t`. -/
theorem turned_ray_mem (Q : E ≃ₗᵢ[ℝ] E) {D : Set E} {s : ℝ} (hs : s ≠ 0) (c o d : E) (t : ℝ) :
    ray o d t ∈ (fun x => s • Q x + c) '' D ↔
      ray (s⁻¹ • Q.symm (o - c)) (s⁻¹ • Q.symm d) t ∈ D := by
  have key : s • Q (ray (s⁻¹ • Q.symm (o - c)) (s⁻¹ • Q.symm d) t) + c = ray o d t := by
    simp only [ray, map_add, map_smul, Q.apply_symm_apply, smul_add, smul_smul,
      mul_inv_cancel₀ hs, one_smul]
    rw [mul_left_comm, mul_inv_cancel₀ hs, mul_one]; abel
  constructor
  · rintro ⟨x, hx, hxr⟩
    have : x = ray (s⁻¹ • Q.symm (o - c)) (s⁻¹ • Q.symm d) t := by
      apply Q.injective
      apply smul_right_injective E hs
      exact add_right_cancel (hxr.trans key.symm)
    exact this ▸ hx
  · exact fun h => ⟨_, h, key⟩
end Fold

end Threshold
