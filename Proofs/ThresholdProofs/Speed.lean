import ThresholdProofs.Clear

/-!
# Laws that remove work

Cost = rays × steps per ray × levels per step. Each law here lowers one factor and
holds for iterated fractals as well as for shapes with an equation.
-/

namespace Threshold

open Metric Set

section Rays
variable {X : Type*} [PseudoMetricSpace X]

/-- LAW `share_rays`. One measurement on ray `r` clears every ray `q` that passes within
`ρ` of it, less `ρ`. Neighbouring pixels, the other eye and the next frame can share it. -/
theorem Clear.of_neighbour {S : Set X} {r q : ℝ → X} (hq : ∀ s t, dist (q s) (q t) ≤ |s - t|)
    {a δ ρ : ℝ} (hδ : δ ≤ infDist (r a) S) (hρ : dist (r a) (q a) ≤ ρ) :
    Clear S q a (a + (δ - ρ)) :=
  Clear.of_dist hq (by
    have := infDist_le_infDist_add_dist (s := S) (x := r a) (y := q a)
    linarith)
end Rays

section Levels
variable {X : Type*}

/-- LAW `shallow_clears`. If deeper levels only remove material, whatever is clear at a
shallow level is clear at every deeper one. Far away, few levels are enough. -/
theorem Clear.of_shallower {S : ℕ → Set X} (hS : Antitone S) {j k : ℕ} (hjk : j ≤ k)
    {r : ℝ → X} {a b : ℝ} (h : Clear (S j) r a b) : Clear (S k) r a b :=
  h.mono (hS hjk)

/-- The points whose orbit under `f` stays in `B` for `k` iterations. -/
def staysIn (f : X → X) (B : Set X) (k : ℕ) : Set X := {p | ∀ i ≤ k, f^[i] p ∈ B}

/-- LAW `iterated_nested`. Every shape defined by iteration is of that kind, whatever
the formula. -/
theorem staysIn_antitone (f : X → X) (B : Set X) : Antitone (staysIn f B) :=
  fun _ _ hjk _ hp i hi => hp i (hi.trans hjk)

/-- LAW `pixel_stop`. Once a copy's container is no wider than `ε`, any point of the
container is within `ε` of the true shape, so deeper levels cannot be seen. -/
theorem infDist_le_of_container [PseudoMetricSpace X] {S B : Set X} {ε : ℝ}
    (hB : ∀ u ∈ B, ∀ v ∈ B, dist u v ≤ ε) (hne : (S ∩ B).Nonempty) {p : X} (hp : p ∈ B) :
    infDist p S ≤ ε := by
  obtain ⟨y, hyS, hyB⟩ := hne
  exact (infDist_le_dist_of_mem hyS).trans (hB p hp y hyB)
end Levels

end Threshold
