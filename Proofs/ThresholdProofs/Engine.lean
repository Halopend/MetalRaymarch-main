import ThresholdProofs.Speed
import ThresholdProofs.Groups

/-!
# The steps the engine takes

One law for each thing `Engine/` does to a ray that the general laws do not already cover.
-/

namespace Threshold

open Metric Set
open scoped RealInnerProductSpace

variable {E : Type*} [NormedAddCommGroup E] [InnerProductSpace ℝ E]

section Balls

/-- LAW `ball_interval`. The shader's `inBall`: with a unit direction the ray is inside the
ball exactly while `(t + b)² ≤ h`, so between `-b - √h` and `-b + √h`. -/
theorem ball_interval (p : E) {d : E} (hd : ‖d‖ = 1) {r : ℝ} (hr : 0 ≤ r) (t : ℝ) :
    ray p d t ∈ closedBall (0 : E) r ↔
      (t + ⟪p, d⟫) ^ 2 ≤ r ^ 2 - ‖p - ⟪p, d⟫ • d‖ ^ 2 := by
  have h₁ : ‖ray p d t‖ ^ 2 = (t + ⟪p, d⟫) ^ 2 + ‖p - ⟪p, d⟫ • d‖ ^ 2 := by
    rw [ray, norm_add_sq_real, norm_sub_sq_real, real_inner_smul_right, real_inner_smul_right,
      norm_smul, norm_smul, hd, mul_one, mul_one, Real.norm_eq_abs, Real.norm_eq_abs, sq_abs, sq_abs]
    ring
  rw [mem_closedBall, dist_zero_right, ← sq_le_sq₀ (norm_nonneg _) hr, h₁]
  constructor <;> intro h <;> linarith

/-- LAW `ball_missed`. A negative `h` means the ray never enters. -/
theorem ball_missed (p : E) {d : E} (hd : ‖d‖ = 1) {r : ℝ} (hr : 0 ≤ r)
    (h : r ^ 2 - ‖p - ⟪p, d⟫ • d‖ ^ 2 < 0) (a b : ℝ) : Clear (closedBall (0 : E) r) (ray p d) a b :=
  fun t _ _ ht => absurd ((ball_interval p hd hr t).1 ht) (not_le.2 (h.trans_le (sq_nonneg _)))
end Balls

section Containers

/-- LAW `container_grows`. The CPU's rule for containers, last level first: a ball of radius
`s·B + |c|` holds a child of size `s` at `c` whose own container has radius `B`. -/
theorem copy_in_container {D : Set E} {B s : ℝ} (hs : 0 ≤ s) (hD : D ⊆ closedBall 0 B) (c : E) :
    (fun x => s • x + c) '' D ⊆ closedBall 0 (‖c‖ + s * B) := by
  rintro _ ⟨x, hx, rfl⟩
  have hx := hD hx
  rw [mem_closedBall, dist_zero_right] at hx ⊢
  refine (norm_add_le _ _).trans ?_
  rw [norm_smul, Real.norm_of_nonneg hs]
  linarith [mul_le_mul_of_nonneg_left hx hs]

/-- One level of a repeat: the parent `P` and a copy of `D` at every site. -/
def level (P D : Set E) (s : ℝ) (sites : Set E) : Set E :=
  P ∪ ⋃ c ∈ sites, (fun x => s • x + c) '' D

/-- LAW `level_container`. The container of a whole level, `max 1 (site + ratio · B)` in the
engine, holds the parent and every copy with all they carry. -/
theorem level_subset {P D : Set E} {A B s a : ℝ} (hs : 0 ≤ s) (hP : P ⊆ closedBall 0 A)
    (hD : D ⊆ closedBall 0 B) {sites : Set E} (hsites : ∀ c ∈ sites, ‖c‖ ≤ a) :
    level P D s sites ⊆ closedBall 0 (max A (a + s * B)) := by
  refine union_subset (hP.trans (closedBall_subset_closedBall (le_max_left _ _))) ?_
  refine iUnion₂_subset fun c hc => (copy_in_container hs hD c).trans
    (closedBall_subset_closedBall ?_)
  exact le_trans (by linarith [hsites c hc]) (le_max_right _ _)

/-- LAW `fitted_container`. The container rule for any measure of size `N`, not only the round one.
Where `N` is 1 at the unit sites, as for the octahedron and the rhombic solids, the numbers are the
same as for balls and the container has the shape of the solid, so it fits far more closely. -/
theorem level_subset_seminorm (N : Seminorm ℝ E) {P D : Set E} {A B s a : ℝ} (hs : 0 ≤ s)
    (hP : ∀ x ∈ P, N x ≤ A) (hD : ∀ x ∈ D, N x ≤ B) {sites : Set E} (hsites : ∀ c ∈ sites, N c ≤ a) :
    ∀ x ∈ level P D s sites, N x ≤ max A (a + s * B) := by
  rintro x (hx | hx)
  · exact (hP x hx).trans (le_max_left _ _)
  · obtain ⟨c, hc, y, hy, rfl⟩ := mem_iUnion₂.1 hx
    refine le_trans ?_ (le_max_right _ _)
    refine (map_add_le_add N _ _).trans ?_
    rw [map_smul_eq_mul, Real.norm_of_nonneg hs]
    linarith [mul_le_mul_of_nonneg_left (hD y hy) hs, hsites c hc]

/-- LAW `level_symmetric`. A level built on symmetric parts is symmetric, so by induction
every level of the repeat is, and `image_copy_unturned` applies at every depth. -/
theorem level_symmetric (g : E ≃ₗᵢ[ℝ] E) {P D : Set E} (hP : g '' P = P) (hD : g '' D = D)
    (s : ℝ) {sites : Set E} (hsites : g '' sites = sites) :
    g '' level P D s sites = level P D s sites := by
  rw [level, image_union, hP, image_iUnion₂]
  congr 1
  simp_rw [image_copy_unturned g hD]
  conv_rhs => rw [← hsites]
  rw [biUnion_image]
end Containers

section Pieces

/-- LAW `clear_by_region`. While the ray stays in a region `R`, only what lies in `R` can be
hit: clearing the parts of the shape that reach into `R` clears the shape. -/
theorem Clear.of_region {X : Type*} {S A R : Set X} (hS : S ∩ R ⊆ A) {r : ℝ → X} {a b : ℝ}
    (hR : ∀ t, a ≤ t → t < b → r t ∈ R) (hA : Clear A r a b) : Clear S r a b :=
  fun t ha hb h => hA t ha hb (hS ⟨h, hR t ha hb⟩)

/-- LAW `clears_mirror`. A copy inside a ball of radius `ρ` at `c` stays on its own side of a
mirror when the mirror is at least `ρ` away. This is the test for "no copy is cut". -/
theorem ball_clears_mirror {n c : E} (hn : ‖n‖ = 1) {ρ : ℝ} (h : ρ ≤ ⟪c, n⟫) {x : E}
    (hx : x ∈ closedBall c ρ) : 0 ≤ ⟪x, n⟫ := by
  have h₁ : ⟪c - x, n⟫ ≤ ρ := by
    refine (real_inner_le_norm _ _).trans ?_
    rw [hn, mul_one, ← dist_eq_norm, dist_comm]; exact mem_closedBall.1 hx
  rw [inner_sub_left] at h₁; linarith

/-- LAW `mirror_distance`. For two sites at right angles and equal distance `a`, as in the
cube family, the mirror between them is `a / √2` away: a copy is uncut when its container
is no larger than that. -/
theorem cube_mirror_distance {e f : E} (he : ‖e‖ = 1) (hf : ‖f‖ = 1) (hef : ⟪e, f⟫ = 0) (a : ℝ) :
    ‖(√2)⁻¹ • (e - f)‖ = 1 ∧ ⟪a • e, (√2)⁻¹ • (e - f)⟫ = a / √2 := by
  have h2 : (0 : ℝ) < √2 := Real.sqrt_pos.2 two_pos
  constructor
  · have h : ‖e - f‖ ^ 2 = 2 := by rw [norm_sub_sq_real, he, hf, hef]; norm_num
    have h' : ‖e - f‖ = √2 := by rw [← h, Real.sqrt_sq (norm_nonneg _)]
    rw [norm_smul, h', Real.norm_of_nonneg (inv_nonneg.2 h2.le), inv_mul_cancel₀ h2.ne']
  · rw [real_inner_smul_left, real_inner_smul_right, inner_sub_right, hef,
      real_inner_self_eq_norm_sq, he]
    field_simp; ring

/-- The points nearer to the site `c` than to any other. -/
def nearest (sites : Set E) (c : E) : Set E := {x | ∀ e ∈ sites, e ≠ c → 0 < ⟪x, c - e⟫}

/-- LAW `one_copy_per_region`. Sites at equal distance from the centre, in any arrangement and
any dimension. If a copy's container is no larger than half the way to the next site, then
inside a site's region only its own copy, and the parent, can be hit. This is why the engine
looks at one child at a time. -/
theorem level_inter_nearest {P D : Set E} {s B : ℝ} (hs : 0 ≤ s) (hD : D ⊆ closedBall 0 B)
    {sites : Set E} {c : E} (hnorm : ∀ e ∈ sites, ‖e‖ = ‖c‖)
    (hgap : ∀ e ∈ sites, e ≠ c → s * B ≤ ‖e - c‖ / 2) :
    level P D s sites ∩ nearest sites c ⊆ P ∪ (fun x => s • x + c) '' D := by
  rintro x ⟨hx | hx, hnear⟩
  · exact Or.inl hx
  obtain ⟨e, he, hxe⟩ := mem_iUnion₂.1 hx
  by_cases hec : e = c
  · exact Or.inr (hec ▸ hxe)
  exfalso
  obtain ⟨y, hy, rfl⟩ := hxe
  have hy := hD hy
  rw [mem_closedBall, dist_zero_right] at hy
  have hpos : 0 < ‖e - c‖ := norm_pos_iff.2 (sub_ne_zero.2 hec)
  -- the copy lies on its own side of the mirror between the two sites
  have h₁ : -(s * B * ‖e - c‖) ≤ ⟪s • y, e - c⟫ := by
    have h := abs_real_inner_le_norm (s • y) (e - c)
    rw [norm_smul, Real.norm_of_nonneg hs] at h
    have h' : s * ‖y‖ * ‖e - c‖ ≤ s * B * ‖e - c‖ :=
      mul_le_mul_of_nonneg_right (mul_le_mul_of_nonneg_left hy hs) hpos.le
    linarith [(abs_le.1 h).1]
  have h₂ : ⟪e, e - c⟫ = ‖e - c‖ ^ 2 / 2 := by
    rw [norm_sub_sq_real, hnorm e he, inner_sub_right, real_inner_self_eq_norm_sq, hnorm e he]; ring
  have h₃ : s * B * ‖e - c‖ ≤ ‖e - c‖ ^ 2 / 2 := by
    calc _ ≤ ‖e - c‖ / 2 * ‖e - c‖ := mul_le_mul_of_nonneg_right (hgap e he hec) hpos.le
      _ = _ := by ring
  have h₄ := hnear e he hec
  have h₅ : ⟪s • y + e, c - e⟫ = -(⟪s • y, e - c⟫ + ⟪e, e - c⟫) := by
    rw [← neg_sub e c, inner_neg_right, inner_add_left]
  simp only at h₄
  rw [h₅] at h₄; linarith

/-- LAW `walk_step`. The engine's step inside one region, whole: clear of the parent and clear
of the region's own copy means clear of everything. -/
theorem Clear.of_child {P D : Set E} {s B : ℝ} (hs : 0 ≤ s) (hD : D ⊆ closedBall 0 B)
    {sites : Set E} {c : E} (hnorm : ∀ e ∈ sites, ‖e‖ = ‖c‖)
    (hgap : ∀ e ∈ sites, e ≠ c → s * B ≤ ‖e - c‖ / 2) {r : ℝ → E} {a b b' : ℝ}
    (hR : ∀ t, a ≤ t → t < min b b' → r t ∈ nearest sites c) (hP : Clear P r a b)
    (hC : Clear ((fun x => s • x + c) '' D) r a b') :
    Clear (level P D s sites) r a (min b b') :=
  Clear.of_region (level_inter_nearest hs hD hnorm hgap) hR (hP.union hC)
/-- The engine's container of the levels below a site: `levels` more of them. -/
noncomputable def around (a s : ℝ) : ℕ → ℝ
  | 0 => 1
  | k + 1 => max 1 (a + s * around a s k)

/-- LAW `cube_uncut`. In the cube family, copies at distance `a ≥ 1` and of size at most
`1 / (1 + √2) ≈ 0.414` are never cut, however many levels there are and in any dimension. -/
theorem cube_uncut {a s : ℝ} (ha : 1 ≤ a) (hs : 0 ≤ s) (h : s * (1 + √2) ≤ 1) (k : ℕ) :
    s * around a s k ≤ a / √2 := by
  have h2 : (1 : ℝ) < √2 := by
    rw [← Real.sqrt_one]; exact Real.sqrt_lt_sqrt zero_le_one one_lt_two
  have h20 : 0 < √2 := one_pos.trans h2
  have hbound : ∀ k, around a s k * (1 - s) ≤ a := fun k => by
    have hs1 : 0 ≤ 1 - s := by nlinarith
    induction k with
    | zero => simp only [around]; linarith
    | succ k ih =>
      simp only [around]
      rw [max_mul_of_nonneg _ _ hs1]
      refine max_le (by linarith) ?_
      nlinarith [mul_le_mul_of_nonneg_left ih hs]
  have hpos : 0 ≤ around a s k := by
    cases k with
    | zero => exact zero_le_one
    | succ k => exact zero_le_one.trans (le_max_left _ _)
  rw [le_div_iff₀ h20]
  have h₁ : s * √2 ≤ 1 - s := by linarith
  calc s * around a s k * √2 = around a s k * (s * √2) := by ring
    _ ≤ around a s k * (1 - s) := mul_le_mul_of_nonneg_left h₁ hpos
    _ ≤ a := hbound k
end Pieces

section Blocks

/-- LAW `normalize_contracts`. Making two vectors unit length brings them no further apart,
when both are at least that long. Every camera ray before normalising is. -/
theorem normalize_dist_le {u v : E} (hu : 1 ≤ ‖u‖) (hv : 1 ≤ ‖v‖) :
    ‖(‖u‖⁻¹ • u) - (‖v‖⁻¹ • v)‖ ≤ ‖u - v‖ := by
  have hu0 : 0 < ‖u‖ := one_pos.trans_le hu
  have hv0 : 0 < ‖v‖ := one_pos.trans_le hv
  refine le_of_sq_le_sq ?_ (norm_nonneg _)
  have h₁ : ‖(‖u‖⁻¹ • u) - (‖v‖⁻¹ • v)‖ ^ 2 = 2 - 2 * (⟪u, v⟫ / (‖u‖ * ‖v‖)) := by
    have unit : ∀ x : E, 0 < ‖x‖ → ‖‖x‖⁻¹ • x‖ = 1 := fun x hx => by
      rw [norm_smul, norm_inv, norm_norm, inv_mul_cancel₀ hx.ne']
    rw [norm_sub_sq_real, unit u hu0, unit v hv0, real_inner_smul_left, real_inner_smul_right]
    field_simp; ring
  have hc : ⟪u, v⟫ / (‖u‖ * ‖v‖) ≤ 1 :=
    (div_le_one (mul_pos hu0 hv0)).2 (real_inner_le_norm u v)
  have hi : ⟪u, v⟫ = ⟪u, v⟫ / (‖u‖ * ‖v‖) * (‖u‖ * ‖v‖) := by field_simp
  rw [h₁, norm_sub_sq_real]
  set k := ⟪u, v⟫ / (‖u‖ * ‖v‖)
  rw [hi]
  have huv : 1 ≤ ‖u‖ * ‖v‖ := one_le_mul_of_one_le_of_one_le hu hv
  nlinarith [sq_nonneg (‖u‖ - ‖v‖), mul_nonneg (sub_nonneg.2 huv) (sub_nonneg.2 hc)]

/-- LAW `block_spread`. Two rays from one eye are `t · |d - d'|` apart at distance `t`. This is
the `gap` that the engine takes off each step of a block. -/
theorem ray_spread (o d d' : E) {t : ℝ} (ht : 0 ≤ t) :
    dist (ray o d t) (ray o d' t) = t * ‖d - d'‖ := by
  rw [ray, ray, dist_add_left, dist_eq_norm, ← smul_sub, norm_smul, Real.norm_of_nonneg ht]

/-- LAW `block_step`. One step of a block: a clear ball of radius `δ` around the block's ray
clears `δ - t·w` of every ray in the block, `w` being the block's half-diagonal. -/
theorem block_step {S : Set E} {o d d' : E} (hd' : ‖d'‖ = 1) {t δ w : ℝ} (ht : 0 ≤ t)
    (hδ : δ ≤ infDist (ray o d t) S) (hw : ‖d - d'‖ ≤ w) :
    Clear S (ray o d') t (t + (δ - t * w)) := by
  refine Clear.of_neighbour (fun a b => ?_) hδ ?_
  · rw [ray, ray, dist_add_left, dist_eq_norm, ← sub_smul, norm_smul, hd', mul_one, Real.norm_eq_abs]
  · rw [ray_spread o d d' ht]; exact mul_le_mul_of_nonneg_left hw ht
end Blocks

section Shadows

/-- LAW `shadow_from_light`. The same line walked from the light. If the light's ray is clear
from `a` to `b`, the shadow ray is clear on the matching stretch, counted from the surface. -/
theorem Clear.from_light {S : Set E} {p l : E} {c a b : ℝ} (h : Clear S (ray (p + c • l) (-l)) a b)
    {t : ℝ} (h₁ : c - b < t) (h₂ : t ≤ c - a) : ray p l t ∉ S := by
  have := h (c - t) (by linarith) (by linarith)
  have e : ray (p + c • l) (-l) (c - t) = ray p l t := by simp only [ray]; module
  rwa [e] at this

/-- LAW `shadow_meets`. A shadow ray may stop as soon as it reaches depth the light has already
cleared: the two clear stretches join into the whole way to the light. -/
theorem Clear.meets_light {S : Set E} {p l : E} {c a b s : ℝ} (hp : Clear S (ray p l) 0 s)
    (hl : Clear S (ray (p + c • l) (-l)) a b) (hs : c - b < s) : Clear S (ray p l) 0 (c - a) :=
  fun t h₀ h₁ => (lt_or_ge t s).elim (hp t h₀) fun h => hl.from_light (hs.trans_le h) h₁.le

/-- LAW `light_block`. Rays from a far light run side by side, so one block of them keeps the
same width `w` at every depth. -/
theorem light_block {S : Set E} {o o' l : E} (hl : ‖l‖ = 1) {t δ w : ℝ}
    (hδ : δ ≤ infDist (ray o l t) S) (hw : dist o o' ≤ w) :
    Clear S (ray o' l) t (t + (δ - w)) := by
  refine Clear.of_neighbour (fun a b => ?_) hδ (by rw [ray, ray, dist_add_right]; exact hw)
  rw [ray, ray, dist_add_left, dist_eq_norm, ← sub_smul, norm_smul, hl, mul_one, Real.norm_eq_abs]
end Shadows

section Faces

/-- The solid whose faces have normals `n i` and heights `h i`. -/
def faces {ι : Type*} (n : ι → E) (h : ι → ℝ) : Set E := {x | ∀ i, ⟪x, n i⟫ ≤ h i}

/-- LAW `face_enter`. A ray heading into a face is behind it from one `t` on. -/
theorem face_enter {n o d : E} {h : ℝ} (hd : ⟪d, n⟫ < 0) (t : ℝ) :
    ⟪ray o d t, n⟫ ≤ h ↔ (h - ⟪o, n⟫) / ⟪d, n⟫ ≤ t := by
  rw [ray, inner_add_left, real_inner_smul_left, div_le_iff_of_neg hd]
  constructor <;> intro H <;> linarith

/-- LAW `face_leave`. A ray heading out of a face is behind it until one `t`. -/
theorem face_leave {n o d : E} {h : ℝ} (hd : 0 < ⟪d, n⟫) (t : ℝ) :
    ⟪ray o d t, n⟫ ≤ h ↔ t ≤ (h - ⟪o, n⟫) / ⟪d, n⟫ := by
  rw [ray, inner_add_left, real_inner_smul_left, le_div_iff₀ hd]
  constructor <;> intro H <;> linarith

/-- LAW `face_beside`. A ray along a face is always behind it or never. -/
theorem face_beside {n o d : E} {h : ℝ} (hd : ⟪d, n⟫ = 0) (t : ℝ) :
    ⟪ray o d t, n⟫ ≤ h ↔ ⟪o, n⟫ ≤ h := by
  rw [ray, inner_add_left, real_inner_smul_left, hd, mul_zero, add_zero]

/-- LAW `faces_solved`. A ray is inside a flat-faced solid exactly between its latest entry
and its earliest exit, over the faces it meets. Any number of faces, any dimension. -/
theorem ray_mem_faces {ι : Type*} (n : ι → E) (h : ι → ℝ) (o d : E) (t : ℝ) :
    ray o d t ∈ faces n h ↔
      (∀ i, ⟪d, n i⟫ < 0 → (h i - ⟪o, n i⟫) / ⟪d, n i⟫ ≤ t) ∧
      (∀ i, 0 < ⟪d, n i⟫ → t ≤ (h i - ⟪o, n i⟫) / ⟪d, n i⟫) ∧
      ∀ i, ⟪d, n i⟫ = 0 → ⟪o, n i⟫ ≤ h i := by
  constructor
  · exact fun H => ⟨fun i hi => (face_enter hi t).1 (H i), fun i hi => (face_leave hi t).1 (H i),
      fun i hi => (face_beside hi t).1 (H i)⟩
  · rintro ⟨h₁, h₂, h₃⟩ i
    rcases lt_trichotomy ⟪d, n i⟫ 0 with hi | hi | hi
    · exact (face_enter hi t).2 (h₁ i hi)
    · exact (face_beside hi t).2 (h₃ i hi)
    · exact (face_leave hi t).2 (h₂ i hi)

/-- LAW `face_step`. A ray that is outside one face and heading in is clear of the whole solid until
it meets the plane of that face. So the solver may jump from face to face. -/
theorem Clear.to_face {ι : Type*} (n : ι → E) (h : ι → ℝ) (o d : E) {i : ι} (hi : ⟪d, n i⟫ < 0)
    (a : ℝ) : Clear (faces n h) (ray o d) a ((h i - ⟪o, n i⟫) / ⟪d, n i⟫) := fun t _ ht hin =>
  absurd ((face_enter hi t).1 (hin i)) (not_le.2 ht)

/-- LAW `face_away`. A ray that is outside a face and not heading in never meets the solid. -/
theorem Clear.of_face_away {ι : Type*} (n : ι → E) (h : ι → ℝ) (o d : E) {i : ι} {a : ℝ}
    (hi : 0 ≤ ⟪d, n i⟫) (hout : h i < ⟪ray o d a, n i⟫) (b : ℝ) :
    Clear (faces n h) (ray o d) a b := fun t ht _ hin => by
  have h₁ := hin i
  rw [ray, inner_add_left, real_inner_smul_left] at h₁ hout
  nlinarith [mul_le_mul_of_nonneg_right ht hi]

/-- LAW `face_once`. Past its plane, a face heading in is never outside again, so each face is
jumped to at most once and the solver ends within as many jumps as there are faces. -/
theorem face_once {n o d : E} {h : ℝ} (hd : ⟪d, n⟫ < 0) {t t' : ℝ}
    (ht : (h - ⟪o, n⟫) / ⟪d, n⟫ ≤ t) (htt : t ≤ t') : ⟪ray o d t', n⟫ ≤ h :=
  (face_enter hd t').2 (ht.trans htt)

/-- LAW `faces_symmetric`. A solid whose faces a symmetry only swaps is unchanged by it, so it
can be repeated by the same group without turning the copies. -/
theorem faces_symmetric {ι : Type*} (g : E ≃ₗᵢ[ℝ] E) {n : ι → E} {h : ι → ℝ} (σ : Equiv.Perm ι)
    (hn : ∀ i, g (n i) = n (σ i)) (hh : ∀ i, h (σ i) = h i) : g '' faces n h = faces n h := by
  ext x
  constructor
  · rintro ⟨y, hy, rfl⟩ i
    obtain ⟨j, rfl⟩ := σ.surjective i
    rw [← hn, g.inner_map_map, hh]; exact hy j
  · intro hx
    refine ⟨g.symm x, fun i => ?_, g.apply_symm_apply x⟩
    rw [← g.inner_map_map, g.apply_symm_apply, hn, ← hh]; exact hx (σ i)
end Faces

end Threshold
