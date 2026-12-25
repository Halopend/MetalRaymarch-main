import ThresholdProofs.Groups
import Mathlib.NumberTheory.Real.Irrational
import Mathlib.Analysis.InnerProductSpace.PiL2

/-!
# How many folds a polytope needs

Count the mirrors of the group that a point is on the wrong side of. A fold at a wall of the
chamber lowers the count whenever it moves the point, so the number of passes is at most the
number of mirrors.
-/

namespace Threshold

open scoped RealInnerProductSpace

section Limit
variable {E : Type*} [NormedAddCommGroup E] [InnerProductSpace ℝ E]

theorem inner_mirror_left (n x y : E) : ⟪mirror n x, y⟫ = ⟪x, mirror n y⟫ := by
  simp only [mirror, inner_sub_left, inner_sub_right, real_inner_smul_left, real_inner_smul_right,
    real_inner_comm n y]
  ring

theorem mirror_mirror {n : E} (hn : ‖n‖ = 1) (x : E) : mirror n (mirror n x) = x := by
  have h := inner_mirror hn x
  simp only [mirror] at h ⊢
  rw [h]; module

/-- `n` is a wall of the chamber whose mirrors are `roots`: its own mirror is among them, facing
one way only, and reflecting in it only shuffles the others. -/
structure IsWall (roots : Finset E) (n : E) : Prop where
  unit : ‖n‖ = 1
  root : ∃ l : ℝ, 0 < l ∧ l • n ∈ roots ∧ -(l • n) ∉ roots ∧
    ∀ β ∈ roots, β = l • n ∨ mirror n β ∈ roots

/-- How many mirrors `x` is behind. -/
noncomputable def behind (roots : Finset E) (x : E) : ℕ := by
  classical exact (roots.filter fun β => ⟪x, β⟫ < 0).card

/-- LAW `fold_counts_down`. A fold that moves the point leaves it behind fewer mirrors. -/
theorem behind_mirrorFold_lt {roots : Finset E} {n x : E} (hn : IsWall roots n)
    (hx : ⟪x, n⟫ < 0) : behind roots (mirrorFold n x) < behind roots x := by
  classical
  obtain ⟨l, hl, hroot, hneg, hperm⟩ := hn.root
  rw [mirrorFold_of_nonpos hx.le, behind, behind]
  have hα : l • n ∈ roots.filter fun β => ⟪x, β⟫ < 0 :=
    Finset.mem_filter.2 ⟨hroot, by rw [real_inner_smul_right]; exact mul_neg_of_pos_of_neg hl hx⟩
  refine (Finset.card_le_card_of_injOn (mirror n) (t := (roots.filter fun β => ⟪x, β⟫ < 0).erase (l • n))
    ?_ ?_).trans_lt (Finset.card_erase_lt_of_mem hα)
  · intro β hβ
    obtain ⟨hβr, hβx⟩ := Finset.mem_filter.1 (Finset.mem_coe.1 hβ)
    have hne : β ≠ l • n := by
      rintro rfl
      rw [real_inner_smul_right, inner_mirror hn.unit] at hβx
      nlinarith
    refine Finset.mem_coe.2 (Finset.mem_erase.2 ⟨fun h => hneg ?_, Finset.mem_filter.2
      ⟨(hperm β hβr).resolve_left hne, by rwa [← inner_mirror_left]⟩⟩)
    have : β = -(l • n) := by
      rw [← mirror_mirror hn.unit β, h]
      simp only [mirror, real_inner_smul_left, real_inner_self_eq_norm_sq, hn.unit]
      module
    exact this ▸ hβr
  · intro β _ γ _ h
    rw [← mirror_mirror hn.unit β, ← mirror_mirror hn.unit γ, h]

theorem behind_foldAll_le {roots : Finset E} {walls : List E} (h : ∀ n ∈ walls, IsWall roots n)
    (x : E) : behind roots (foldAll walls x) ≤ behind roots x := by
  induction walls generalizing x with
  | nil => exact le_rfl
  | cons n rest ih =>
    refine (ih (fun m hm => h m (List.mem_cons_of_mem _ hm)) (mirrorFold n x)).trans ?_
    rcases lt_or_ge ⟪x, n⟫ 0 with hx | hx
    · exact (behind_mirrorFold_lt (h n List.mem_cons_self) hx).le
    · rw [mirrorFold_of_nonneg hx]

/-- One pass over the walls counts down, unless the point is already in the chamber. -/
theorem behind_foldAll_lt {roots : Finset E} {walls : List E} (h : ∀ n ∈ walls, IsWall roots n)
    {x : E} (hx : ∃ n ∈ walls, ⟪x, n⟫ < 0) : behind roots (foldAll walls x) < behind roots x := by
  induction walls generalizing x with
  | nil => obtain ⟨n, hn, -⟩ := hx; exact absurd hn List.not_mem_nil
  | cons n rest ih =>
    have h' := fun m hm => h m (List.mem_cons_of_mem n hm)
    change behind roots (foldAll rest (mirrorFold n x)) < _
    rcases lt_or_ge ⟪x, n⟫ 0 with hn | hn
    · exact (behind_foldAll_le h' _).trans_lt (behind_mirrorFold_lt (h n List.mem_cons_self) hn)
    · rw [mirrorFold_of_nonneg hn]
      obtain ⟨m, hm, hmx⟩ := hx
      rcases List.mem_cons.1 hm with rfl | hm
      · exact absurd hmx (not_lt.2 hn)
      · exact ih h' ⟨m, hm, hmx⟩

/-- LAW `fold_limit`. As many passes as the group has mirrors, or more, always end in the chamber,
from any point, in any dimension. A shader can use a fixed count. -/
theorem foldAll_iterate_chamber {roots : Finset E} {walls : List E}
    (h : ∀ n ∈ walls, IsWall roots n) {passes : ℕ} (hp : roots.card ≤ passes) (x : E) :
    ∀ n ∈ walls, 0 ≤ ⟪(foldAll walls)^[passes] x, n⟫ := by
  classical
  have hfix : ∀ (l : List E) (y : E), (∀ n ∈ l, 0 ≤ ⟪y, n⟫) → foldAll l y = y := by
    intro l
    induction l with
    | nil => exact fun _ _ => rfl
    | cons n rest ih' =>
      intro y hy
      change foldAll rest (mirrorFold n y) = y
      rw [mirrorFold_of_nonneg (hy n List.mem_cons_self)]
      exact ih' y fun m hm => hy m (List.mem_cons_of_mem _ hm)
  -- after `k` passes the point is in the chamber or `k` fewer mirrors are left
  have key : ∀ k, (∀ n ∈ walls, 0 ≤ ⟪(foldAll walls)^[k] x, n⟫) ∨
      behind roots ((foldAll walls)^[k] x) + k ≤ behind roots x := by
    intro k
    induction k with
    | zero => exact Or.inr le_rfl
    | succ k ih =>
      rw [Function.iterate_succ_apply']
      rcases ih with hin | hle
      · left
        rwa [hfix walls _ hin]
      · by_cases hout : ∃ n ∈ walls, ⟪(foldAll walls)^[k] x, n⟫ < 0
        · right; have := behind_foldAll_lt h hout; omega
        · left
          have hin : ∀ n ∈ walls, 0 ≤ ⟪(foldAll walls)^[k] x, n⟫ := fun n hn =>
            not_lt.1 fun hlt => hout ⟨n, hn, hlt⟩
          rwa [hfix walls _ hin]
  rcases key passes with hin | hle
  · exact hin
  · have hcard : behind roots x ≤ roots.card := by
      rw [behind]; exact Finset.card_filter_le _ _
    have hzero : behind roots ((foldAll walls)^[passes] x) = 0 := by omega
    intro n hn
    obtain ⟨l, hl, hroot, -, -⟩ := (h n hn).root
    rw [behind, Finset.card_eq_zero, Finset.filter_eq_empty_iff] at hzero
    have := hzero hroot
    rw [real_inner_smul_right, not_lt] at this
    exact nonneg_of_mul_nonneg_right this hl
/-- LAW `fold_faces`. Folding a direction `z` never makes it look away from a point in the chamber. -/
theorem inner_le_inner_foldAll {walls : List E} {x : E} (hx : ∀ n ∈ walls, 0 ≤ ⟪x, n⟫) (z : E) :
    ⟪x, z⟫ ≤ ⟪x, foldAll walls z⟫ := by
  induction walls generalizing z with
  | nil => exact le_rfl
  | cons n rest ih =>
    refine le_trans ?_ (ih (fun m hm => hx m (List.mem_cons_of_mem _ hm)) (mirrorFold n z))
    have h₁ := hx n List.mem_cons_self
    simp only [mirrorFold, inner_sub_right, real_inner_smul_right]
    nlinarith [mul_nonneg h₁ (neg_nonneg.2 (min_le_right ⟪z, n⟫ 0))]

theorem inner_le_inner_iterate {walls : List E} {x : E} (hx : ∀ n ∈ walls, 0 ≤ ⟪x, n⟫) (k : ℕ)
    (z : E) : ⟪x, z⟫ ≤ ⟪x, (foldAll walls)^[k] z⟫ := by
  induction k with
  | zero => exact le_rfl
  | succ k ih =>
    rw [Function.iterate_succ_apply']
    exact ih.trans (inner_le_inner_foldAll hx _)

/-- LAW `one_plane`. A solid whose faces all fold to the one direction `u`, such as the twelve of a
dodecahedron, is a single plane inside the chamber. So one test replaces them all, however many
faces it has. -/
theorem mem_faces_iff_one_plane {ι : Type*} {walls : List E} {x : E}
    (hx : ∀ n ∈ walls, 0 ≤ ⟪x, n⟫) {n : ι → E} {u : E} {k : ℕ}
    (hfold : ∀ i, (foldAll walls)^[k] (n i) = u) {i₀ : ι} (hu : n i₀ = u) (h : ℝ) :
    (∀ i, ⟪x, n i⟫ ≤ h) ↔ ⟪x, u⟫ ≤ h :=
  ⟨fun H => hu ▸ H i₀, fun H i => ((inner_le_inner_iterate hx k (n i)).trans (by rw [hfold i])).trans H⟩
end Limit

/-! ### The groups themselves, exactly -/

/-- `a + b φ`, with `φ` the golden ratio. -/
structure Gold where
  a : ℤ
  b : ℤ
deriving DecidableEq

namespace Gold

noncomputable def phi : ℝ := (1 + √5) / 2

theorem phi_sq : phi * phi = phi + 1 := by
  have h : √5 * √5 = 5 := Real.mul_self_sqrt (by norm_num)
  simp only [phi]; nlinarith

noncomputable def real (x : Gold) : ℝ := x.a + x.b * phi

def mul (x y : Gold) : Gold := ⟨x.a * y.a + x.b * y.b, x.a * y.b + x.b * y.a + x.b * y.b⟩
def sub (x y : Gold) : Gold := ⟨x.a - y.a, x.b - y.b⟩
def neg (x : Gold) : Gold := ⟨-x.a, -x.b⟩

theorem real_mul (x y : Gold) : (mul x y).real = x.real * y.real := by
  simp only [real, mul]; push_cast
  linear_combination (-(x.b : ℝ) * y.b) * phi_sq
theorem real_sub (x y : Gold) : (sub x y).real = x.real - y.real := by
  simp only [real, sub]; push_cast; ring
theorem real_neg (x : Gold) : (neg x).real = -x.real := by
  simp only [real, neg]; push_cast; ring

theorem real_injective : Function.Injective real := by
  intro x y h
  have hirr : Irrational (√5) := by
    have := Nat.Prime.irrational_sqrt (p := 5) (by norm_num)
    exact_mod_cast this
  have h₁ : ((x.b - y.b : ℤ) : ℝ) * √5 = ((2 * (y.a - x.a) + (y.b - x.b) : ℤ) : ℝ) := by
    simp only [real, phi] at h; push_cast; linarith
  have hb : x.b - y.b = 0 := by
    by_contra hne
    refine hirr ⟨((2 * (y.a - x.a) + (y.b - x.b) : ℤ) : ℚ) / ((x.b - y.b : ℤ) : ℚ), ?_⟩
    have hne' : ((x.b - y.b : ℤ) : ℝ) ≠ 0 := by exact_mod_cast hne
    push_cast at h₁ hne' ⊢
    rw [div_eq_iff hne']; linarith
  have hb' : x.b = y.b := sub_eq_zero.1 hb
  have ha : (x.a : ℝ) = y.a := by
    simp only [real, hb'] at h; linarith
  cases x; cases y
  simp only [mk.injEq]
  exact ⟨by exact_mod_cast ha, hb'⟩
end Gold

/-- The walls of a chamber and all the mirrors of its group, as exact vectors of any length. -/
structure MirrorList (d : ℕ) where
  walls : List (Fin d → Gold)
  roots : List (Fin d → Gold)

namespace MirrorList
variable {d : ℕ}

def dot (u v : Fin d → Gold) : Gold :=
  ⟨∑ i, (Gold.mul (u i) (v i)).a, ∑ i, (Gold.mul (u i) (v i)).b⟩

/-- What a computer can check: each wall is a mirror facing one way, and reflecting in it sends
every other mirror to one on the list. Lengths are cleared, so no division is needed. -/
def Closed (m : MirrorList d) : Prop :=
  ∀ s ∈ m.walls, s ∈ m.roots ∧ (fun i => (s i).neg) ∉ m.roots ∧ ∀ β ∈ m.roots, β = s ∨
    ∃ γ ∈ m.roots, ∀ i, Gold.mul (dot s s) (γ i) =
      Gold.sub (Gold.mul (dot s s) (β i)) (Gold.mul (Gold.mul ⟨2, 0⟩ (dot β s)) (s i))

instance (m : MirrorList d) : Decidable m.Closed := by unfold Closed; infer_instance

/-- The real vector. -/
noncomputable def vec (u : Fin d → Gold) : EuclideanSpace ℝ (Fin d) :=
  WithLp.toLp 2 fun i => (u i).real

theorem vec_injective : Function.Injective (vec : (Fin d → Gold) → _) := by
  intro u v h
  funext i
  exact Gold.real_injective (congrFun (congrArg (fun x : EuclideanSpace ℝ (Fin d) => x.ofLp) h) i)

theorem inner_vec (u v : Fin d → Gold) : ⟪vec u, vec v⟫ = (dot u v).real := by
  have h : ∀ i, (Gold.mul (u i) (v i)).real = (u i).real * (v i).real := fun i => Gold.real_mul _ _
  simp only [PiLp.inner_apply, vec, dot, Gold.real]
  push_cast
  rw [Finset.sum_mul, ← Finset.sum_add_distrib]
  refine Finset.sum_congr rfl fun i _ => ?_
  have := h i
  simp only [Gold.real] at this
  rw [this]
  simp [mul_comm]

/-- The mirrors as unit normals, in the order the shader folds. -/
noncomputable def normals (m : MirrorList d) : List (EuclideanSpace ℝ (Fin d)) :=
  m.walls.map fun s => ‖vec s‖⁻¹ • vec s

open Classical in
/-- LAW `list_checks`. A closed list really is a mirror group's, so the limit applies to it. -/
theorem Closed.isWall {m : MirrorList d} (h : m.Closed) :
    ∀ n ∈ m.normals, IsWall (m.roots.map vec).toFinset n := by
  intro n hn
  obtain ⟨s, hs, rfl⟩ := List.mem_map.1 hn
  obtain ⟨hroot, hneg, hperm⟩ := h s hs
  have hvneg : vec (fun i => (s i).neg) = -vec s := by
    ext i; simp [vec, Gold.real_neg]
  have h0 : vec s ≠ 0 := by
    intro h0
    refine hneg ?_
    have : (fun i => (s i).neg) = s := vec_injective (by rw [hvneg, h0, neg_zero])
    rw [this]; exact hroot
  have hpos : 0 < ‖vec s‖ := norm_pos_iff.2 h0
  have hback : ‖vec s‖ • (‖vec s‖⁻¹ • vec s) = vec s := by
    rw [smul_smul, mul_inv_cancel₀ hpos.ne', one_smul]
  have hmem : ∀ x : EuclideanSpace ℝ (Fin d), x ∈ (m.roots.map vec).toFinset ↔
      ∃ u ∈ m.roots, vec u = x := by simp
  refine ⟨by rw [norm_smul, norm_inv, norm_norm, inv_mul_cancel₀ hpos.ne'], ‖vec s‖, hpos, ?_, ?_, ?_⟩
  · rw [hback, hmem]; exact ⟨s, hroot, rfl⟩
  · rw [hback, hmem]
    rintro ⟨u, hu, hus⟩
    exact hneg (vec_injective (hus.trans hvneg.symm) ▸ hu)
  · intro β hβ
    obtain ⟨u, hu, rfl⟩ := (hmem β).1 hβ
    rw [hback]
    rcases hperm u hu with rfl | ⟨γ, hγ, heq⟩
    · exact Or.inl rfl
    refine Or.inr ((hmem _).2 ⟨γ, hγ, ?_⟩)
    have hss : ⟪vec s, vec s⟫ = ‖vec s‖ ^ 2 := real_inner_self_eq_norm_sq _
    have hreal : ‖vec s‖ ^ 2 • vec γ = ‖vec s‖ ^ 2 • vec u - (2 * ⟪vec u, vec s⟫) • vec s := by
      ext i
      have := congrArg Gold.real (heq i)
      rw [Gold.real_sub, Gold.real_mul, Gold.real_mul, Gold.real_mul, Gold.real_mul, ← inner_vec,
        ← inner_vec, hss] at this
      have two : (⟨2, 0⟩ : Gold).real = 2 := by simp [Gold.real]
      rw [two] at this
      simpa [vec] using this
    have hne : ‖vec s‖ ^ 2 ≠ 0 := pow_ne_zero 2 hpos.ne'
    apply smul_right_injective _ hne
    simp only
    rw [hreal, mirror, real_inner_smul_right, smul_sub, smul_smul, smul_smul]
    congr 2
    field_simp

open Classical in
/-- LAW `list_limit`. For a list that checks, as many passes as it has mirrors are enough. -/
theorem Closed.chamber {m : MirrorList d} (h : m.Closed) (x : EuclideanSpace ℝ (Fin d)) :
    ∀ n ∈ m.normals, 0 ≤ ⟪(foldAll m.normals)^[m.roots.length] x, n⟫ :=
  foldAll_iterate_chamber h.isWall
    ((List.toFinset_card_le _).trans (by rw [List.length_map])) x
end MirrorList

/-- The tetrahedron group A3: 3 walls, 6 mirrors. -/
def groupA3 : MirrorList 3 where
  walls := [![⟨0, 0⟩, ⟨1, 0⟩, ⟨-1, 0⟩], ![⟨1, 0⟩, ⟨-1, 0⟩, ⟨0, 0⟩], ![⟨0, 0⟩, ⟨1, 0⟩, ⟨1, 0⟩]]
  roots := [![⟨0, 0⟩, ⟨1, 0⟩, ⟨-1, 0⟩], ![⟨1, 0⟩, ⟨-1, 0⟩, ⟨0, 0⟩], ![⟨0, 0⟩, ⟨1, 0⟩, ⟨1, 0⟩],
    ![⟨1, 0⟩, ⟨0, 0⟩, ⟨-1, 0⟩], ![⟨1, 0⟩, ⟨0, 0⟩, ⟨1, 0⟩], ![⟨1, 0⟩, ⟨1, 0⟩, ⟨0, 0⟩]]

/-- The cube group B3: 3 walls, 9 mirrors. -/
def groupB3 : MirrorList 3 where
  walls := [![⟨0, 0⟩, ⟨0, 0⟩, ⟨1, 0⟩], ![⟨0, 0⟩, ⟨1, 0⟩, ⟨-1, 0⟩], ![⟨1, 0⟩, ⟨-1, 0⟩, ⟨0, 0⟩]]
  roots := [![⟨0, 0⟩, ⟨0, 0⟩, ⟨1, 0⟩], ![⟨0, 0⟩, ⟨1, 0⟩, ⟨-1, 0⟩], ![⟨0, 0⟩, ⟨1, 0⟩, ⟨0, 0⟩],
    ![⟨1, 0⟩, ⟨-1, 0⟩, ⟨0, 0⟩], ![⟨0, 0⟩, ⟨1, 0⟩, ⟨1, 0⟩], ![⟨1, 0⟩, ⟨0, 0⟩, ⟨-1, 0⟩],
    ![⟨1, 0⟩, ⟨0, 0⟩, ⟨0, 0⟩], ![⟨1, 0⟩, ⟨0, 0⟩, ⟨1, 0⟩], ![⟨1, 0⟩, ⟨1, 0⟩, ⟨0, 0⟩]]

/-- The icosahedron group H3: 3 walls, 15 mirrors. -/
def groupH3 : MirrorList 3 where
  walls := [![⟨-1, 1⟩, ⟨0, -1⟩, ⟨1, 0⟩], ![⟨1, -1⟩, ⟨0, 1⟩, ⟨1, 0⟩], ![⟨1, 0⟩, ⟨1, -1⟩, ⟨0, -1⟩]]
  roots := [![⟨-1, 1⟩, ⟨0, -1⟩, ⟨1, 0⟩], ![⟨1, -1⟩, ⟨0, 1⟩, ⟨1, 0⟩], ![⟨0, 0⟩, ⟨0, 0⟩, ⟨2, 0⟩],
    ![⟨1, 0⟩, ⟨1, -1⟩, ⟨0, -1⟩], ![⟨0, 0⟩, ⟨2, 0⟩, ⟨0, 0⟩], ![⟨1, 0⟩, ⟨-1, 1⟩, ⟨0, -1⟩],
    ![⟨1, 0⟩, ⟨1, -1⟩, ⟨0, 1⟩], ![⟨0, 1⟩, ⟨-1, 0⟩, ⟨1, -1⟩], ![⟨-1, 1⟩, ⟨0, 1⟩, ⟨-1, 0⟩],
    ![⟨0, 1⟩, ⟨-1, 0⟩, ⟨-1, 1⟩], ![⟨-1, 1⟩, ⟨0, 1⟩, ⟨1, 0⟩], ![⟨1, 0⟩, ⟨-1, 1⟩, ⟨0, 1⟩],
    ![⟨0, 1⟩, ⟨1, 0⟩, ⟨1, -1⟩], ![⟨2, 0⟩, ⟨0, 0⟩, ⟨0, 0⟩], ![⟨0, 1⟩, ⟨1, 0⟩, ⟨-1, 1⟩]]

/-- The 5-cell group A4: 4 walls, 10 mirrors. -/
def groupA4 : MirrorList 5 where
  walls := [![⟨0, 0⟩, ⟨0, 0⟩, ⟨0, 0⟩, ⟨1, 0⟩, ⟨-1, 0⟩], ![⟨0, 0⟩, ⟨0, 0⟩, ⟨1, 0⟩, ⟨-1, 0⟩, ⟨0, 0⟩], ![⟨0, 0⟩, ⟨1, 0⟩, ⟨-1, 0⟩, ⟨0, 0⟩, ⟨0, 0⟩], ![⟨1, 0⟩, ⟨-1, 0⟩, ⟨0, 0⟩, ⟨0, 0⟩, ⟨0, 0⟩]]
  roots := [![⟨0, 0⟩, ⟨0, 0⟩, ⟨0, 0⟩, ⟨1, 0⟩, ⟨-1, 0⟩], ![⟨0, 0⟩, ⟨0, 0⟩, ⟨1, 0⟩, ⟨-1, 0⟩, ⟨0, 0⟩], ![⟨0, 0⟩, ⟨0, 0⟩, ⟨1, 0⟩, ⟨0, 0⟩, ⟨-1, 0⟩],
    ![⟨0, 0⟩, ⟨1, 0⟩, ⟨-1, 0⟩, ⟨0, 0⟩, ⟨0, 0⟩], ![⟨0, 0⟩, ⟨1, 0⟩, ⟨0, 0⟩, ⟨-1, 0⟩, ⟨0, 0⟩], ![⟨0, 0⟩, ⟨1, 0⟩, ⟨0, 0⟩, ⟨0, 0⟩, ⟨-1, 0⟩],
    ![⟨1, 0⟩, ⟨-1, 0⟩, ⟨0, 0⟩, ⟨0, 0⟩, ⟨0, 0⟩], ![⟨1, 0⟩, ⟨0, 0⟩, ⟨-1, 0⟩, ⟨0, 0⟩, ⟨0, 0⟩], ![⟨1, 0⟩, ⟨0, 0⟩, ⟨0, 0⟩, ⟨-1, 0⟩, ⟨0, 0⟩],
    ![⟨1, 0⟩, ⟨0, 0⟩, ⟨0, 0⟩, ⟨0, 0⟩, ⟨-1, 0⟩]]

/-- The tesseract group B4: 4 walls, 16 mirrors. -/
def groupB4 : MirrorList 4 where
  walls := [![⟨0, 0⟩, ⟨0, 0⟩, ⟨0, 0⟩, ⟨1, 0⟩], ![⟨0, 0⟩, ⟨0, 0⟩, ⟨1, 0⟩, ⟨-1, 0⟩], ![⟨0, 0⟩, ⟨1, 0⟩, ⟨-1, 0⟩, ⟨0, 0⟩], ![⟨1, 0⟩, ⟨-1, 0⟩, ⟨0, 0⟩, ⟨0, 0⟩]]
  roots := [![⟨0, 0⟩, ⟨0, 0⟩, ⟨0, 0⟩, ⟨1, 0⟩], ![⟨0, 0⟩, ⟨0, 0⟩, ⟨1, 0⟩, ⟨-1, 0⟩], ![⟨0, 0⟩, ⟨0, 0⟩, ⟨1, 0⟩, ⟨0, 0⟩],
    ![⟨0, 0⟩, ⟨1, 0⟩, ⟨-1, 0⟩, ⟨0, 0⟩], ![⟨0, 0⟩, ⟨0, 0⟩, ⟨1, 0⟩, ⟨1, 0⟩], ![⟨0, 0⟩, ⟨1, 0⟩, ⟨0, 0⟩, ⟨-1, 0⟩],
    ![⟨0, 0⟩, ⟨1, 0⟩, ⟨0, 0⟩, ⟨0, 0⟩], ![⟨0, 0⟩, ⟨1, 0⟩, ⟨0, 0⟩, ⟨1, 0⟩], ![⟨1, 0⟩, ⟨-1, 0⟩, ⟨0, 0⟩, ⟨0, 0⟩],
    ![⟨0, 0⟩, ⟨1, 0⟩, ⟨1, 0⟩, ⟨0, 0⟩], ![⟨1, 0⟩, ⟨0, 0⟩, ⟨-1, 0⟩, ⟨0, 0⟩], ![⟨1, 0⟩, ⟨0, 0⟩, ⟨0, 0⟩, ⟨-1, 0⟩],
    ![⟨1, 0⟩, ⟨0, 0⟩, ⟨0, 0⟩, ⟨0, 0⟩], ![⟨1, 0⟩, ⟨0, 0⟩, ⟨0, 0⟩, ⟨1, 0⟩], ![⟨1, 0⟩, ⟨0, 0⟩, ⟨1, 0⟩, ⟨0, 0⟩],
    ![⟨1, 0⟩, ⟨1, 0⟩, ⟨0, 0⟩, ⟨0, 0⟩]]

/-- The demitesseract group D4: 4 walls, 12 mirrors. -/
def groupD4 : MirrorList 4 where
  walls := [![⟨0, 0⟩, ⟨0, 0⟩, ⟨1, 0⟩, ⟨-1, 0⟩], ![⟨0, 0⟩, ⟨1, 0⟩, ⟨-1, 0⟩, ⟨0, 0⟩], ![⟨0, 0⟩, ⟨0, 0⟩, ⟨1, 0⟩, ⟨1, 0⟩], ![⟨1, 0⟩, ⟨-1, 0⟩, ⟨0, 0⟩, ⟨0, 0⟩]]
  roots := [![⟨0, 0⟩, ⟨0, 0⟩, ⟨1, 0⟩, ⟨-1, 0⟩], ![⟨0, 0⟩, ⟨1, 0⟩, ⟨-1, 0⟩, ⟨0, 0⟩], ![⟨0, 0⟩, ⟨0, 0⟩, ⟨1, 0⟩, ⟨1, 0⟩],
    ![⟨0, 0⟩, ⟨1, 0⟩, ⟨0, 0⟩, ⟨-1, 0⟩], ![⟨0, 0⟩, ⟨1, 0⟩, ⟨0, 0⟩, ⟨1, 0⟩], ![⟨1, 0⟩, ⟨-1, 0⟩, ⟨0, 0⟩, ⟨0, 0⟩],
    ![⟨0, 0⟩, ⟨1, 0⟩, ⟨1, 0⟩, ⟨0, 0⟩], ![⟨1, 0⟩, ⟨0, 0⟩, ⟨-1, 0⟩, ⟨0, 0⟩], ![⟨1, 0⟩, ⟨0, 0⟩, ⟨0, 0⟩, ⟨-1, 0⟩],
    ![⟨1, 0⟩, ⟨0, 0⟩, ⟨0, 0⟩, ⟨1, 0⟩], ![⟨1, 0⟩, ⟨0, 0⟩, ⟨1, 0⟩, ⟨0, 0⟩], ![⟨1, 0⟩, ⟨1, 0⟩, ⟨0, 0⟩, ⟨0, 0⟩]]

/-- The 24-cell group F4: 4 walls, 24 mirrors. -/
def groupF4 : MirrorList 4 where
  walls := [![⟨0, 0⟩, ⟨0, 0⟩, ⟨0, 0⟩, ⟨2, 0⟩], ![⟨0, 0⟩, ⟨0, 0⟩, ⟨2, 0⟩, ⟨-2, 0⟩], ![⟨1, 0⟩, ⟨-1, 0⟩, ⟨-1, 0⟩, ⟨-1, 0⟩], ![⟨0, 0⟩, ⟨2, 0⟩, ⟨-2, 0⟩, ⟨0, 0⟩]]
  roots := [![⟨0, 0⟩, ⟨0, 0⟩, ⟨0, 0⟩, ⟨2, 0⟩], ![⟨0, 0⟩, ⟨0, 0⟩, ⟨2, 0⟩, ⟨-2, 0⟩], ![⟨1, 0⟩, ⟨-1, 0⟩, ⟨-1, 0⟩, ⟨-1, 0⟩],
    ![⟨0, 0⟩, ⟨0, 0⟩, ⟨2, 0⟩, ⟨0, 0⟩], ![⟨1, 0⟩, ⟨-1, 0⟩, ⟨-1, 0⟩, ⟨1, 0⟩], ![⟨0, 0⟩, ⟨2, 0⟩, ⟨-2, 0⟩, ⟨0, 0⟩],
    ![⟨0, 0⟩, ⟨0, 0⟩, ⟨2, 0⟩, ⟨2, 0⟩], ![⟨1, 0⟩, ⟨-1, 0⟩, ⟨1, 0⟩, ⟨-1, 0⟩], ![⟨0, 0⟩, ⟨2, 0⟩, ⟨0, 0⟩, ⟨-2, 0⟩],
    ![⟨1, 0⟩, ⟨-1, 0⟩, ⟨1, 0⟩, ⟨1, 0⟩], ![⟨0, 0⟩, ⟨2, 0⟩, ⟨0, 0⟩, ⟨0, 0⟩], ![⟨0, 0⟩, ⟨2, 0⟩, ⟨0, 0⟩, ⟨2, 0⟩],
    ![⟨2, 0⟩, ⟨-2, 0⟩, ⟨0, 0⟩, ⟨0, 0⟩], ![⟨1, 0⟩, ⟨1, 0⟩, ⟨-1, 0⟩, ⟨-1, 0⟩], ![⟨0, 0⟩, ⟨2, 0⟩, ⟨2, 0⟩, ⟨0, 0⟩],
    ![⟨1, 0⟩, ⟨1, 0⟩, ⟨-1, 0⟩, ⟨1, 0⟩], ![⟨1, 0⟩, ⟨1, 0⟩, ⟨1, 0⟩, ⟨-1, 0⟩], ![⟨2, 0⟩, ⟨0, 0⟩, ⟨-2, 0⟩, ⟨0, 0⟩],
    ![⟨1, 0⟩, ⟨1, 0⟩, ⟨1, 0⟩, ⟨1, 0⟩], ![⟨2, 0⟩, ⟨0, 0⟩, ⟨0, 0⟩, ⟨-2, 0⟩], ![⟨2, 0⟩, ⟨0, 0⟩, ⟨0, 0⟩, ⟨0, 0⟩],
    ![⟨2, 0⟩, ⟨0, 0⟩, ⟨0, 0⟩, ⟨2, 0⟩], ![⟨2, 0⟩, ⟨0, 0⟩, ⟨2, 0⟩, ⟨0, 0⟩], ![⟨2, 0⟩, ⟨2, 0⟩, ⟨0, 0⟩, ⟨0, 0⟩]]

/-- The 120-cell group H4: 4 walls, 60 mirrors. -/
def groupH4 : MirrorList 4 where
  walls := [![⟨0, 0⟩, ⟨1, -1⟩, ⟨1, 0⟩, ⟨0, 1⟩], ![⟨-1, 1⟩, ⟨-1, 0⟩, ⟨0, 0⟩, ⟨0, -1⟩], ![⟨0, 0⟩, ⟨1, 0⟩, ⟨0, -1⟩, ⟨1, -1⟩], ![⟨1, -1⟩, ⟨0, 1⟩, ⟨1, 0⟩, ⟨0, 0⟩]]
  roots := [![⟨0, 0⟩, ⟨1, -1⟩, ⟨1, 0⟩, ⟨0, 1⟩], ![⟨-1, 1⟩, ⟨-1, 0⟩, ⟨0, 0⟩, ⟨0, -1⟩], ![⟨0, 0⟩, ⟨1, 0⟩, ⟨0, -1⟩, ⟨1, -1⟩],
    ![⟨-1, 1⟩, ⟨0, -1⟩, ⟨1, 0⟩, ⟨0, 0⟩], ![⟨0, 0⟩, ⟨0, 0⟩, ⟨0, 0⟩, ⟨2, 0⟩], ![⟨0, 0⟩, ⟨1, 0⟩, ⟨0, -1⟩, ⟨-1, 1⟩],
    ![⟨0, 0⟩, ⟨-1, 1⟩, ⟨-1, 0⟩, ⟨0, 1⟩], ![⟨-1, 1⟩, ⟨0, 0⟩, ⟨0, -1⟩, ⟨-1, 0⟩], ![⟨1, -1⟩, ⟨0, 1⟩, ⟨1, 0⟩, ⟨0, 0⟩],
    ![⟨1, 0⟩, ⟨0, -1⟩, ⟨0, 0⟩, ⟨1, -1⟩], ![⟨-1, 1⟩, ⟨-1, 0⟩, ⟨0, 0⟩, ⟨0, 1⟩], ![⟨1, 0⟩, ⟨-1, 0⟩, ⟨-1, 0⟩, ⟨-1, 0⟩],
    ![⟨0, 0⟩, ⟨-1, 1⟩, ⟨1, 0⟩, ⟨0, -1⟩], ![⟨1, 0⟩, ⟨0, -1⟩, ⟨0, 0⟩, ⟨-1, 1⟩], ![⟨0, 0⟩, ⟨0, 0⟩, ⟨2, 0⟩, ⟨0, 0⟩],
    ![⟨-1, 1⟩, ⟨0, 0⟩, ⟨0, -1⟩, ⟨1, 0⟩], ![⟨1, 0⟩, ⟨1, -1⟩, ⟨0, -1⟩, ⟨0, 0⟩], ![⟨1, 0⟩, ⟨-1, 0⟩, ⟨-1, 0⟩, ⟨1, 0⟩],
    ![⟨0, 0⟩, ⟨0, 1⟩, ⟨1, -1⟩, ⟨-1, 0⟩], ![⟨0, 0⟩, ⟨-1, 1⟩, ⟨1, 0⟩, ⟨0, 1⟩], ![⟨0, 0⟩, ⟨0, 1⟩, ⟨1, -1⟩, ⟨1, 0⟩],
    ![⟨0, 0⟩, ⟨1, 0⟩, ⟨0, 1⟩, ⟨1, -1⟩], ![⟨1, 0⟩, ⟨-1, 0⟩, ⟨1, 0⟩, ⟨-1, 0⟩], ![⟨0, 0⟩, ⟨0, 1⟩, ⟨-1, 1⟩, ⟨-1, 0⟩],
    ![⟨1, 0⟩, ⟨0, 0⟩, ⟨1, -1⟩, ⟨0, -1⟩], ![⟨0, 0⟩, ⟨1, 0⟩, ⟨0, 1⟩, ⟨-1, 1⟩], ![⟨1, 0⟩, ⟨-1, 0⟩, ⟨1, 0⟩, ⟨1, 0⟩],
    ![⟨-1, 1⟩, ⟨0, 0⟩, ⟨0, 1⟩, ⟨-1, 0⟩], ![⟨0, 0⟩, ⟨2, 0⟩, ⟨0, 0⟩, ⟨0, 0⟩], ![⟨0, 0⟩, ⟨0, 1⟩, ⟨-1, 1⟩, ⟨1, 0⟩],
    ![⟨-1, 1⟩, ⟨1, 0⟩, ⟨0, 0⟩, ⟨0, -1⟩], ![⟨1, 0⟩, ⟨-1, 1⟩, ⟨0, -1⟩, ⟨0, 0⟩], ![⟨-1, 1⟩, ⟨0, 0⟩, ⟨0, 1⟩, ⟨1, 0⟩],
    ![⟨1, 0⟩, ⟨0, 0⟩, ⟨-1, 1⟩, ⟨0, -1⟩], ![⟨1, 0⟩, ⟨0, 0⟩, ⟨1, -1⟩, ⟨0, 1⟩], ![⟨1, 0⟩, ⟨1, -1⟩, ⟨0, 1⟩, ⟨0, 0⟩],
    ![⟨0, 1⟩, ⟨-1, 0⟩, ⟨1, -1⟩, ⟨0, 0⟩], ![⟨-1, 1⟩, ⟨0, 1⟩, ⟨-1, 0⟩, ⟨0, 0⟩], ![⟨-1, 1⟩, ⟨1, 0⟩, ⟨0, 0⟩, ⟨0, 1⟩],
    ![⟨1, 0⟩, ⟨1, 0⟩, ⟨-1, 0⟩, ⟨-1, 0⟩], ![⟨1, 0⟩, ⟨0, 0⟩, ⟨-1, 1⟩, ⟨0, 1⟩], ![⟨0, 1⟩, ⟨1, -1⟩, ⟨0, 0⟩, ⟨-1, 0⟩],
    ![⟨0, 1⟩, ⟨-1, 0⟩, ⟨-1, 1⟩, ⟨0, 0⟩], ![⟨1, 0⟩, ⟨1, 0⟩, ⟨-1, 0⟩, ⟨1, 0⟩], ![⟨0, 1⟩, ⟨0, 0⟩, ⟨-1, 0⟩, ⟨1, -1⟩],
    ![⟨0, 1⟩, ⟨1, -1⟩, ⟨0, 0⟩, ⟨1, 0⟩], ![⟨0, 1⟩, ⟨0, 0⟩, ⟨-1, 0⟩, ⟨-1, 1⟩], ![⟨-1, 1⟩, ⟨0, 1⟩, ⟨1, 0⟩, ⟨0, 0⟩],
    ![⟨1, 0⟩, ⟨1, 0⟩, ⟨1, 0⟩, ⟨-1, 0⟩], ![⟨1, 0⟩, ⟨-1, 1⟩, ⟨0, 1⟩, ⟨0, 0⟩], ![⟨1, 0⟩, ⟨0, 1⟩, ⟨0, 0⟩, ⟨1, -1⟩],
    ![⟨1, 0⟩, ⟨1, 0⟩, ⟨1, 0⟩, ⟨1, 0⟩], ![⟨1, 0⟩, ⟨0, 1⟩, ⟨0, 0⟩, ⟨-1, 1⟩], ![⟨0, 1⟩, ⟨0, 0⟩, ⟨1, 0⟩, ⟨1, -1⟩],
    ![⟨0, 1⟩, ⟨-1, 1⟩, ⟨0, 0⟩, ⟨-1, 0⟩], ![⟨0, 1⟩, ⟨0, 0⟩, ⟨1, 0⟩, ⟨-1, 1⟩], ![⟨0, 1⟩, ⟨1, 0⟩, ⟨1, -1⟩, ⟨0, 0⟩],
    ![⟨0, 1⟩, ⟨-1, 1⟩, ⟨0, 0⟩, ⟨1, 0⟩], ![⟨2, 0⟩, ⟨0, 0⟩, ⟨0, 0⟩, ⟨0, 0⟩], ![⟨0, 1⟩, ⟨1, 0⟩, ⟨-1, 1⟩, ⟨0, 0⟩]]

/-- The 5-cube group B5: 5 walls, 25 mirrors. -/
def groupB5 : MirrorList 5 where
  walls := [![⟨0, 0⟩, ⟨0, 0⟩, ⟨0, 0⟩, ⟨0, 0⟩, ⟨1, 0⟩], ![⟨0, 0⟩, ⟨0, 0⟩, ⟨0, 0⟩, ⟨1, 0⟩, ⟨-1, 0⟩], ![⟨0, 0⟩, ⟨0, 0⟩, ⟨1, 0⟩, ⟨-1, 0⟩, ⟨0, 0⟩], ![⟨0, 0⟩, ⟨1, 0⟩, ⟨-1, 0⟩, ⟨0, 0⟩, ⟨0, 0⟩], ![⟨1, 0⟩, ⟨-1, 0⟩, ⟨0, 0⟩, ⟨0, 0⟩, ⟨0, 0⟩]]
  roots := [![⟨0, 0⟩, ⟨0, 0⟩, ⟨0, 0⟩, ⟨0, 0⟩, ⟨1, 0⟩], ![⟨0, 0⟩, ⟨0, 0⟩, ⟨0, 0⟩, ⟨1, 0⟩, ⟨-1, 0⟩], ![⟨0, 0⟩, ⟨0, 0⟩, ⟨0, 0⟩, ⟨1, 0⟩, ⟨0, 0⟩],
    ![⟨0, 0⟩, ⟨0, 0⟩, ⟨0, 0⟩, ⟨1, 0⟩, ⟨1, 0⟩], ![⟨0, 0⟩, ⟨0, 0⟩, ⟨1, 0⟩, ⟨-1, 0⟩, ⟨0, 0⟩], ![⟨0, 0⟩, ⟨0, 0⟩, ⟨1, 0⟩, ⟨0, 0⟩, ⟨-1, 0⟩],
    ![⟨0, 0⟩, ⟨0, 0⟩, ⟨1, 0⟩, ⟨0, 0⟩, ⟨0, 0⟩], ![⟨0, 0⟩, ⟨0, 0⟩, ⟨1, 0⟩, ⟨0, 0⟩, ⟨1, 0⟩], ![⟨0, 0⟩, ⟨1, 0⟩, ⟨-1, 0⟩, ⟨0, 0⟩, ⟨0, 0⟩],
    ![⟨0, 0⟩, ⟨0, 0⟩, ⟨1, 0⟩, ⟨1, 0⟩, ⟨0, 0⟩], ![⟨0, 0⟩, ⟨1, 0⟩, ⟨0, 0⟩, ⟨-1, 0⟩, ⟨0, 0⟩], ![⟨0, 0⟩, ⟨1, 0⟩, ⟨0, 0⟩, ⟨0, 0⟩, ⟨-1, 0⟩],
    ![⟨0, 0⟩, ⟨1, 0⟩, ⟨0, 0⟩, ⟨0, 0⟩, ⟨0, 0⟩], ![⟨0, 0⟩, ⟨1, 0⟩, ⟨0, 0⟩, ⟨0, 0⟩, ⟨1, 0⟩], ![⟨0, 0⟩, ⟨1, 0⟩, ⟨0, 0⟩, ⟨1, 0⟩, ⟨0, 0⟩],
    ![⟨1, 0⟩, ⟨-1, 0⟩, ⟨0, 0⟩, ⟨0, 0⟩, ⟨0, 0⟩], ![⟨0, 0⟩, ⟨1, 0⟩, ⟨1, 0⟩, ⟨0, 0⟩, ⟨0, 0⟩], ![⟨1, 0⟩, ⟨0, 0⟩, ⟨-1, 0⟩, ⟨0, 0⟩, ⟨0, 0⟩],
    ![⟨1, 0⟩, ⟨0, 0⟩, ⟨0, 0⟩, ⟨-1, 0⟩, ⟨0, 0⟩], ![⟨1, 0⟩, ⟨0, 0⟩, ⟨0, 0⟩, ⟨0, 0⟩, ⟨-1, 0⟩], ![⟨1, 0⟩, ⟨0, 0⟩, ⟨0, 0⟩, ⟨0, 0⟩, ⟨0, 0⟩],
    ![⟨1, 0⟩, ⟨0, 0⟩, ⟨0, 0⟩, ⟨0, 0⟩, ⟨1, 0⟩], ![⟨1, 0⟩, ⟨0, 0⟩, ⟨0, 0⟩, ⟨1, 0⟩, ⟨0, 0⟩], ![⟨1, 0⟩, ⟨0, 0⟩, ⟨1, 0⟩, ⟨0, 0⟩, ⟨0, 0⟩],
    ![⟨1, 0⟩, ⟨1, 0⟩, ⟨0, 0⟩, ⟨0, 0⟩, ⟨0, 0⟩]]

/-- LAW `the_groups`. Every list above checks: tetrahedron, cube and icosahedron, their relatives in
four dimensions, and the cube in five. So `MirrorList.Closed.chamber` holds for each. -/
theorem groups_closed : groupA3.Closed ∧ groupB3.Closed ∧ groupH3.Closed ∧ groupA4.Closed ∧
    groupB4.Closed ∧ groupD4.Closed ∧ groupF4.Closed ∧ groupH4.Closed ∧ groupB5.Closed := by
  refine ⟨?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_⟩ <;> decide +kernel

end Threshold
