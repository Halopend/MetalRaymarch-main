import ThresholdProofs.Quotient

/-!
# The one question

A pixel asks: along this ray, what is the first `t` that lands in the shape?
The only thing a method must never do is pass over the shape. So the basic object is
not a distance but a stretch of the ray known to be empty. Solving an equation,
measuring a distance and testing a bounding ball are three ways to get one.
-/

namespace Threshold

open Metric Set

variable {X Y : Type*}

/-- The path `r` does not meet `S` from `a` up to, but not including, `b`. -/
def Clear (S : Set X) (r : ℝ → X) (a b : ℝ) : Prop := ∀ t, a ≤ t → t < b → r t ∉ S

/-- LAW `walk`, one step. Clear stretches join. -/
theorem Clear.trans {S : Set X} {r : ℝ → X} {a b c : ℝ} (h₁ : Clear S r a b)
    (h₂ : Clear S r b c) : Clear S r a c := fun t ha hc =>
  (lt_or_ge t b).elim (h₁ t ha) fun hb => h₂ t hb hc

/-- LAW `walk`. Any number of clear steps, however each was found, misses nothing. -/
theorem Clear.walk {S : Set X} {r : ℝ → X} (τ : ℕ → ℝ)
    (h : ∀ k, Clear S r (τ k) (τ (k + 1))) (n : ℕ) : Clear S r (τ 0) (τ n) := by
  induction n with
  | zero => exact fun t ha hb => absurd hb (not_lt.2 ha)
  | succ n ih => exact ih.trans (h n)

/-- LAW `first_hit`. Clear up to a point of the shape: that point is the answer. -/
theorem Clear.isLeast {S : Set X} {r : ℝ → X} {a t : ℝ} (h : Clear S r a t) (hat : a ≤ t)
    (ht : r t ∈ S) : IsLeast {s | a ≤ s ∧ r s ∈ S} t :=
  ⟨⟨hat, ht⟩, fun s hs => not_lt.1 fun hst => h s hs.1 hst hs.2⟩

/-- LAW `pullback`. Moving the shape by any map whatever is the same as moving the ray
the other way. Nothing is assumed of the map: no scale, no metric, no dimension. -/
theorem clear_pullback (T : X → Y) (S : Set Y) (r : ℝ → X) (a b : ℝ) :
    Clear (T ⁻¹' S) r a b ↔ Clear S (T ∘ r) a b := Iff.rfl

/-- LAW `bound`. What clears a container clears its contents. -/
theorem Clear.mono {S B : Set X} (hSB : S ⊆ B) {r : ℝ → X} {a b : ℝ} (h : Clear B r a b) :
    Clear S r a b := fun t ha hb hS => h t ha hb (hSB hS)

/-- LAW `union`. Advance by the smaller of the two answers. -/
theorem Clear.union {A B : Set X} {r : ℝ → X} {a b c : ℝ} (hA : Clear A r a b)
    (hB : Clear B r a c) : Clear (A ∪ B) r a (min b c) := fun t ha ht h =>
  h.elim (hA t ha (lt_of_lt_of_le ht (min_le_left _ _)))
    (hB t ha (lt_of_lt_of_le ht (min_le_right _ _)))

/-- LAW `intersect`. Advance by the larger of the two answers. -/
theorem Clear.inter {A B : Set X} {r : ℝ → X} {a b c : ℝ} (hA : Clear A r a b)
    (hB : Clear B r a c) : Clear (A ∩ B) r a (max b c) := fun t ha ht h =>
  (lt_max_iff.1 ht).elim (fun hb => hA t ha hb h.1) fun hc => hB t ha hc h.2

/-- LAW `subtract`. Being inside the removed shape is also being clear. -/
theorem Clear.diff_of_inside {A B : Set X} {r : ℝ → X} {a b : ℝ}
    (h : ∀ t, a ≤ t → t < b → r t ∈ B) : Clear (A \ B) r a b := fun t ha hb hAB =>
  hAB.2 (h t ha hb)

/-- LAW `symmetry`. A shape unchanged by a group is its own pullback through any choice
of one point per orbit. Repetition is symmetry, not copying: the copies are never listed. -/
theorem preimage_eq_of_symmetric {G : Type*} [Group G] [MulAction G X] {T : X → X}
    (hT : ∀ x, ∃ g : G, T x = g • x) {S : Set X} (hS : ∀ (g : G) x, g • x ∈ S ↔ x ∈ S) :
    T ⁻¹' S = S := by
  ext x
  obtain ⟨g, hg⟩ := hT x
  rw [mem_preimage, hg, hS]

section Distance
variable [PseudoMetricSpace X]

/-- LAW `distance_clears`. A lower bound on the distance clears that much of the ray,
in both directions. This is the whole justification of ray marching. -/
theorem not_mem_of_dist {S : Set X} {r : ℝ → X} (hr : ∀ s t, dist (r s) (r t) ≤ |s - t|)
    {a δ : ℝ} (hδ : δ ≤ infDist (r a) S) {t : ℝ} (ht : |a - t| < δ) : r t ∉ S := fun h =>
  absurd (hδ.trans ((infDist_le_dist_of_mem h).trans (hr a t))) (not_le.2 ht)

theorem Clear.of_dist {S : Set X} {r : ℝ → X} (hr : ∀ s t, dist (r s) (r t) ≤ |s - t|)
    {a δ : ℝ} (hδ : δ ≤ infDist (r a) S) : Clear S r a (a + δ) := fun t ha ht =>
  not_mem_of_dist hr hδ (by rw [abs_sub_comm, abs_of_nonneg (by linarith)]; linarith)

/-- LAW `long_step`. A step of any length is safe if the clear balls at its two ends
overlap. No limit on the step multiplier is needed; without the overlap, go back. -/
theorem Clear.of_overlap {S : Set X} {r : ℝ → X} (hr : ∀ s t, dist (r s) (r t) ≤ |s - t|)
    {a b δ ε : ℝ} (hδ : δ ≤ infDist (r a) S) (hε : ε ≤ infDist (r b) S) (h : b - a < δ + ε) :
    Clear S r a b := fun t ha hb => by
  rcases lt_or_ge (t - a) δ with h' | h'
  · exact not_mem_of_dist hr hδ (by rw [abs_sub_comm, abs_of_nonneg (by linarith)]; exact h')
  · exact not_mem_of_dist hr hε (by rw [abs_of_pos (by linarith)]; linarith)
end Distance

end Threshold
