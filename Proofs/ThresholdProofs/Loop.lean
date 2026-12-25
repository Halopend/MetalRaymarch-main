import ThresholdProofs.Engine

/-!
# The engine's loop

`walk` in `Engine/Sources/VerifiedEngine/ShaderLibrary.swift`, as a machine. Its state is what
the shader keeps: how far the ray is, the nearest hit seen so far, and a stack of levels, each
with the part of the shape it is about and the end of the stretch it speaks for.

A step carries the facts the geometry must supply; `Engine.lean` proves those for a repeat.
What is proven here is the bookkeeping: whatever order the steps come in, nothing is skipped,
the answer is the first hit, and the loop ends.
-/

namespace Threshold

open Set

variable {X : Type*}

/-- One entry of the stack: until `stop`, the shape is `part`, or something already seen. -/
structure Frame (X : Type*) where
  part : Set X
  stop : ℝ

/-- `best` is the nearest hit seen so far, `⊤` when there is none. The top frame comes first. -/
structure LoopState (X : Type*) where
  t : ℝ
  best : WithTop ℝ
  stack : List (Frame X)

/-- On the stretch from `t` to `e`, everything `D` can add is already in `best`. -/
def Seen (r : ℝ → X) (t e : ℝ) (D : Set X) (best : WithTop ℝ) : Prop :=
  ∀ τ, t ≤ τ → τ < e → r τ ∈ D → best ≤ τ

/-- One turn of the shader's loop. `events` holds every place where a stretch can end. -/
inductive LoopStep (r : ℝ → X) (events : Set ℝ) (depth : ℕ) : LoopState X → LoopState X → Prop
  /-- Go down a level: until `e` only the child `D'` is new, and the ray enters it at `x`. -/
  | descend {t x e : ℝ} {best hit : WithTop ℝ} {f : Frame X} {rest : List (Frame X)} {D' : Set X}
      (htx : t ≤ x) (hxe : x ≤ e) (he : e ≤ f.stop) (hroom : rest.length + 1 < depth)
      (hchild : D' ⊆ f.part)
      (hpiece : ∀ τ, t ≤ τ → τ < e → r τ ∈ f.part → best ≤ τ ∨ r τ ∈ D')
      (hentry : ∀ τ, t ≤ τ → τ < x → r τ ∉ D')
      (hopen : (x : WithTop ℝ) < best)
      (hhit : ∀ b : ℝ, hit = b → x ≤ b ∧ r b ∈ D') :
      LoopStep r events depth ⟨t, best, f :: rest⟩ ⟨x, min best hit, ⟨D', e⟩ :: f :: rest⟩
  /-- Move on: nothing new until `e`. Then drop every level whose stretch is over. -/
  | advance {t e : ℝ} {best : WithTop ℝ} {f : Frame X} {rest : List (Frame X)}
      (hte : t < e) (hev : e ∈ events) (he : e ≤ f.stop) (hseen : Seen r t e f.part best)
      (hopen : (e : WithTop ℝ) < best) :
      LoopStep r events depth ⟨t, best, f :: rest⟩
        ⟨e, best, (f :: rest).dropWhile fun g => decide (g.stop ≤ e)⟩

/-- What is true at every turn, for the whole shape `S`, a ray from `a`, and `last`, the end of
the outermost container. -/
structure LoopInv (S : Set X) (r : ℝ → X) (a last : ℝ) (σ : LoopState X) : Prop where
  start : a ≤ σ.t
  clear : Clear S r a σ.t
  isHit : ∀ b : ℝ, σ.best = b → a ≤ b ∧ r b ∈ S
  inside : ∀ f ∈ σ.stack, f.part ⊆ S
  covers : ∀ f ∈ σ.stack, ∀ τ, σ.t ≤ τ → τ < f.stop → r τ ∈ S → σ.best ≤ τ ∨ r τ ∈ f.part
  root : (∃ f ∈ σ.stack, f.stop = last) ∨ last ≤ σ.t

/-- The state the shader starts in. -/
theorem LoopInv.initial {S : Set X} {r : ℝ → X} {a t last : ℝ} {best : WithTop ℝ} (hat : a ≤ t)
    (h : Clear S r a t) (hbest : ∀ b : ℝ, best = b → a ≤ b ∧ r b ∈ S) :
    LoopInv S r a last ⟨t, best, [⟨S, last⟩]⟩ where
  start := hat
  clear := h
  isHit := hbest
  inside f hf := by rw [List.mem_singleton.1 hf]
  covers f hf τ _ _ hS := by rw [List.mem_singleton.1 hf]; exact Or.inr hS
  root := Or.inl ⟨_, List.mem_singleton.2 rfl, rfl⟩

private theorem absurd_open {x τ : ℝ} {best : WithTop ℝ} (h₁ : (x : WithTop ℝ) < best)
    (h₂ : best ≤ (τ : WithTop ℝ)) (h₃ : τ < x) : False :=
  absurd (h₁.trans_le h₂) (not_lt.2 (WithTop.coe_le_coe.2 h₃.le))

/-- LAW `loop_step`. Every turn keeps all of it true. -/
theorem LoopStep.preserves {S : Set X} {r : ℝ → X} {events : Set ℝ} {depth : ℕ} {a last : ℝ}
    {σ σ' : LoopState X} (hs : LoopStep r events depth σ σ') (h : LoopInv S r a last σ) :
    LoopInv S r a last σ' := by
  cases hs with
  | @descend t x e best hit f rest D' htx hxe he hroom hchild hpiece hentry hopen hhit =>
    have hf : f ∈ f :: rest := List.mem_cons_self
    refine ⟨h.start.trans htx, h.clear.trans ?_, ?_, ?_, ?_, ?_⟩
    · intro τ h₁ h₂ hS
      rcases h.covers f hf τ h₁ (h₂.trans_le (hxe.trans he)) hS with hb | hD
      · exact absurd_open hopen hb h₂
      rcases hpiece τ h₁ (h₂.trans_le hxe) hD with hb | hD'
      · exact absurd_open hopen hb h₂
      · exact hentry τ h₁ h₂ hD'
    · intro b hb
      rcases min_choice best hit with hm | hm
      · exact h.isHit b (hm ▸ hb)
      · obtain ⟨h₁, h₂⟩ := hhit b (hm ▸ hb)
        exact ⟨(h.start.trans htx).trans h₁, h.inside f hf (hchild h₂)⟩
    · intro g hg
      rcases List.mem_cons.1 hg with rfl | hg
      · exact hchild.trans (h.inside f hf)
      · exact h.inside g hg
    · intro g hg τ h₁ h₂ hS
      rcases List.mem_cons.1 hg with rfl | hg
      · rcases h.covers f hf τ (htx.trans h₁) (h₂.trans_le he) hS with hb | hD
        · exact Or.inl ((min_le_left _ _).trans hb)
        · exact (hpiece τ (htx.trans h₁) h₂ hD).imp_left (min_le_left _ _).trans
      · exact (h.covers g hg τ (htx.trans h₁) h₂ hS).imp_left (min_le_left _ _).trans
    · rcases h.root with ⟨g, hg, hgl⟩ | hl
      · exact Or.inl ⟨g, List.mem_cons_of_mem _ hg, hgl⟩
      · exact Or.inr (hl.trans htx)
  | @advance t e best f rest hte hev he hseen hopen =>
    have hf : f ∈ f :: rest := List.mem_cons_self
    have hsub : ∀ g ∈ (f :: rest).dropWhile (fun g => decide (g.stop ≤ e)), g ∈ f :: rest :=
      fun g hg => (List.dropWhile_sublist _).subset hg
    refine ⟨h.start.trans hte.le, h.clear.trans ?_, h.isHit, fun g hg => h.inside g (hsub g hg),
      fun g hg τ h₁ h₂ hS => h.covers g (hsub g hg) τ (hte.le.trans h₁) h₂ hS, ?_⟩
    · intro τ h₁ h₂ hS
      rcases h.covers f hf τ h₁ (h₂.trans_le he) hS with hb | hD
      · exact absurd_open hopen hb h₂
      · exact absurd_open hopen (hseen τ h₁ h₂ hD) h₂
    · rcases h.root with ⟨g, hg, hgl⟩ | hl
      · rw [← List.takeWhile_append_dropWhile (p := fun g : Frame X => decide (g.stop ≤ e))
          (l := f :: rest), List.mem_append] at hg
        rcases hg with hg | hg
        · have := List.all_eq_true.1 (List.all_takeWhile (l := f :: rest)) g hg
          exact Or.inr (hgl ▸ of_decide_eq_true this)
        · exact Or.inl ⟨g, hg, hgl⟩
      · exact Or.inr (hl.trans hte.le)

/-- Any number of turns. -/
theorem LoopInv.run {S : Set X} {r : ℝ → X} {events : Set ℝ} {depth : ℕ} {a last : ℝ}
    {σ σ' : LoopState X} (hs : Relation.ReflTransGen (LoopStep r events depth) σ σ')
    (h : LoopInv S r a last σ) : LoopInv S r a last σ' := by
  induction hs with
  | refl => exact h
  | tail _ hstep ih => exact hstep.preserves ih

/-- LAW `loop_first_hit`. When the shader stops with a hit, because nothing new can come before
it, that hit is the first point of the ray in the shape. -/
theorem LoopInv.first_hit {S : Set X} {r : ℝ → X} {a last t e b : ℝ} {f : Frame X}
    {rest : List (Frame X)} (h : LoopInv S r a last ⟨t, (b : WithTop ℝ), f :: rest⟩)
    (he : e ≤ f.stop) (hseen : Seen r t e f.part (b : WithTop ℝ)) (hbe : b ≤ e) :
    IsLeast {τ | a ≤ τ ∧ r τ ∈ S} b := by
  refine ⟨h.isHit b rfl, fun τ ⟨hτ, hS⟩ => not_lt.1 fun hlt => ?_⟩
  have ht : t ≤ τ := not_lt.1 fun hlt' => h.clear τ hτ hlt' hS
  have hτe := hlt.trans_le hbe
  rcases h.covers f List.mem_cons_self τ ht (hτe.trans_le he) hS with hb | hD
  · exact absurd (WithTop.coe_le_coe.1 hb) (not_le.2 hlt)
  · exact absurd (WithTop.coe_le_coe.1 (hseen τ ht hτe hD)) (not_le.2 hlt)

/-- LAW `loop_miss`. When the stack runs out, the ray misses the whole shape. -/
theorem LoopInv.miss {S : Set X} {r : ℝ → X} {a last t : ℝ} {best : WithTop ℝ}
    (h : LoopInv S r a last ⟨t, best, []⟩) (hlast : ∀ τ, last ≤ τ → r τ ∉ S) :
    ∀ τ, a ≤ τ → r τ ∉ S := by
  intro τ hτ hS
  rcases h.root with ⟨f, hf, -⟩ | hl
  · exact absurd hf List.not_mem_nil
  · rcases lt_or_ge τ t with hlt | hge
    · exact h.clear τ hτ hlt hS
    · exact hlast τ (hl.trans hge) hS

open Classical in
/-- What is left to do: the places still ahead, then the levels still free. -/
noncomputable def workLeft (events : Finset ℝ) (depth : ℕ) (σ : LoopState X) : ℕ :=
  (events.filter fun e => σ.t < e).card * (depth + 1) + (depth - σ.stack.length)

/-- LAW `loop_ends`. Every turn leaves less to do, so the loop ends. -/
theorem LoopStep.workLeft_lt {r : ℝ → X} {events : Finset ℝ} {depth : ℕ} {σ σ' : LoopState X}
    (hs : LoopStep r events depth σ σ') : workLeft events depth σ' < workLeft events depth σ := by
  classical
  cases hs with
  | @descend t x e best hit f rest D' htx _ _ hroom _ _ _ _ _ =>
    have h₁ : (events.filter fun e => x < e).card ≤ (events.filter fun e => t < e).card :=
      Finset.card_le_card fun y hy => by
        rw [Finset.mem_filter] at hy ⊢; exact ⟨hy.1, htx.trans_lt hy.2⟩
    have h₂ := Nat.mul_le_mul_right (depth + 1) h₁
    simp only [workLeft, List.length_cons]
    omega
  | @advance t e best f rest hte hev _ _ _ =>
    have h₁ : (events.filter fun y => e < y).card < (events.filter fun y => t < y).card :=
      Finset.card_lt_card ⟨fun y hy => by
        rw [Finset.mem_filter] at hy ⊢; exact ⟨hy.1, hte.trans hy.2⟩, fun hsub => by
        have := hsub (Finset.mem_filter.2 ⟨Finset.mem_coe.1 hev, hte⟩)
        exact absurd (Finset.mem_filter.1 this).2 (lt_irrefl e)⟩
    have h₂ := Nat.mul_le_mul_right (depth + 1) (Nat.succ_le_of_lt h₁)
    simp only [workLeft]
    rw [Nat.succ_mul] at h₂
    omega

/-- LAW `loop_length`. At most (places a stretch can end + 1) × (levels + 1) turns, whatever
the ray. -/
theorem loop_length {r : ℝ → X} {events : Finset ℝ} {depth : ℕ} (σ : ℕ → LoopState X) (n : ℕ)
    (h : ∀ i < n, LoopStep r events depth (σ i) (σ (i + 1))) :
    n ≤ (events.card + 1) * (depth + 1) := by
  classical
  have key : ∀ i ≤ n, workLeft events depth (σ i) + i ≤ workLeft events depth (σ 0) := by
    intro i hi
    induction i with
    | zero => simp
    | succ i ih =>
      have h₁ := (h i (by omega)).workLeft_lt
      have h₂ := ih (by omega)
      omega
  have h₁ := key n le_rfl
  have h₂ : (events.filter fun e => (σ 0).t < e).card ≤ events.card := Finset.card_filter_le _ _
  have h₃ := Nat.mul_le_mul_right (depth + 1) h₂
  simp only [workLeft] at h₁
  rw [Nat.succ_mul]
  omega

/-! ### The facts a repeat supplies -/

/-- LAW `ball_seen`. Once a ball's entry point is in `best`, the ball has nothing to add: the ray
is not in it before that point. -/
theorem seen_of_entry {r : ℝ → X} {t e x : ℝ} {D : Set X} {best : WithTop ℝ}
    (h : ∀ τ, t ≤ τ → τ < x → r τ ∉ D) (hx : best ≤ (x : WithTop ℝ)) : Seen r t e D best :=
  fun τ h₁ _ hD => hx.trans (WithTop.coe_le_coe.2 (not_lt.1 fun hlt => h τ h₁ hlt hD))

/-- A part the ray does not meet before `e` has nothing to add either: a missed container, one
already left, or a mirror reached first. -/
theorem seen_of_clear {r : ℝ → X} {t e : ℝ} {D : Set X} {best : WithTop ℝ} (h : Clear D r t e) :
    Seen r t e D best := fun τ h₁ h₂ hD => absurd hD (h τ h₁ h₂)

section Repeat
variable {E : Type*} [NormedAddCommGroup E] [InnerProductSpace ℝ E]

/-- LAW `repeat_piece`. The fact `descend` asks for, from the geometry. `φ` places this level in
the scene. In the region of the site `c`, once the parent has been seen, only the copy at `c`
is new. -/
theorem repeat_piece {φ : E → E} (hφ : Function.Injective φ) {P D : Set E} {s B : ℝ}
    (hs : 0 ≤ s) (hD : D ⊆ Metric.closedBall 0 B) {sites : Set E} {c : E}
    (hnorm : ∀ e ∈ sites, ‖e‖ = ‖c‖) (hgap : ∀ e ∈ sites, e ≠ c → s * B ≤ ‖e - c‖ / 2)
    {r : ℝ → E} {t e : ℝ} {best : WithTop ℝ}
    (hregion : ∀ τ, t ≤ τ → τ < e → r τ ∈ φ '' nearest sites c)
    (hparent : Seen r t e (φ '' P) best) :
    ∀ τ, t ≤ τ → τ < e → r τ ∈ φ '' level P D s sites →
      best ≤ τ ∨ r τ ∈ φ '' ((fun x => s • x + c) '' D) := by
  intro τ h₁ h₂ hτ
  have hboth : r τ ∈ φ '' (level P D s sites ∩ nearest sites c) := by
    rw [image_inter hφ]; exact ⟨hτ, hregion τ h₁ h₂⟩
  obtain ⟨y, hy, hyr⟩ := hboth
  rcases level_inter_nearest hs hD hnorm hgap hy with hP | hC
  · exact Or.inl (hparent τ h₁ h₂ ⟨y, hP, hyr⟩)
  · exact Or.inr ⟨y, hC, hyr⟩

/-- LAW `repeat_skip`. The fact `advance` asks for: with the parent seen and the copy missed,
the whole level has nothing to add in this region. -/
theorem repeat_skip {φ : E → E} (hφ : Function.Injective φ) {P D : Set E} {s B : ℝ}
    (hs : 0 ≤ s) (hD : D ⊆ Metric.closedBall 0 B) {sites : Set E} {c : E}
    (hnorm : ∀ e ∈ sites, ‖e‖ = ‖c‖) (hgap : ∀ e ∈ sites, e ≠ c → s * B ≤ ‖e - c‖ / 2)
    {r : ℝ → E} {t e : ℝ} {best : WithTop ℝ}
    (hregion : ∀ τ, t ≤ τ → τ < e → r τ ∈ φ '' nearest sites c)
    (hparent : Seen r t e (φ '' P) best)
    (hcopy : Clear (φ '' ((fun x => s • x + c) '' D)) r t e) :
    Seen r t e (φ '' level P D s sites) best := fun τ h₁ h₂ hτ =>
  (repeat_piece hφ hs hD hnorm hgap hregion hparent τ h₁ h₂ hτ).resolve_right (hcopy τ h₁ h₂)

/-- The copy is part of its level, as `descend` asks. -/
theorem copy_subset_level {φ : E → E} {P D : Set E} {s : ℝ} {sites : Set E} {c : E}
    (hc : c ∈ sites) : φ '' ((fun x => s • x + c) '' D) ⊆ φ '' level P D s sites :=
  image_mono fun _ hx => Or.inr (mem_iUnion₂.2 ⟨c, hc, hx⟩)
end Repeat

end Threshold
