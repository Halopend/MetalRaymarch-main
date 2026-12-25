import Mathlib.Topology.MetricSpace.Basic
import Mathlib.Basic.Real.Basic
import Mathlib.Tactic

/-!
# When marching is still needed

A field that changes no faster than distance (1-Lipschitz) can be marched without
stepping through its surface, and combining such fields keeps that property.
-/

namespace Threshold

variable {X : Type*} [PseudoMetricSpace X]

/-- Changes no faster than distance. -/
def IsSafe (f : X → ℝ) : Prop := ∀ x y, |f x - f y| ≤ dist x y

/-- LAW `safe_step`. No surface point is nearer than the value of the field. -/
theorem IsSafe.step {f : X → ℝ} (h : IsSafe f) {x z : X} (hz : f z = 0) : |f x| ≤ dist x z := by
  simpa [hz] using h x z

/-- LAW `safe_after_fold`. -/
theorem IsSafe.comp {Y : Type*} [PseudoMetricSpace Y] {f : Y → ℝ} (h : IsSafe f) {T : X → Y}
    (hT : ∀ x x', dist (T x) (T x') ≤ dist x x') : IsSafe (f ∘ T) :=
  fun x y => (h _ _).trans (hT x y)

theorem IsSafe.neg {f : X → ℝ} (h : IsSafe f) : IsSafe fun x => -f x := fun x y => by
  rw [neg_sub_neg, abs_sub_comm]; exact h x y

/-- A way of combining two values that is increasing in both and moves with a common offset. -/
structure IsBlend (c : ℝ → ℝ → ℝ) : Prop where
  mono : ∀ {a a' b b'}, a ≤ a' → b ≤ b' → c a b ≤ c a' b'
  shift : ∀ a b s, c (a + s) (b + s) = c a b + s

/-- LAW `safe_blend`. Every such combination of safe fields is safe. -/
theorem IsSafe.blend {c : ℝ → ℝ → ℝ} (hc : IsBlend c) {f g : X → ℝ} (hf : IsSafe f)
    (hg : IsSafe g) : IsSafe fun x => c (f x) (g x) := by
  have key : ∀ x y, c (f x) (g x) ≤ c (f y) (g y) + dist x y := fun x y => by
    rw [← hc.shift]
    exact hc.mono (by linarith [(abs_le.1 (hf x y)).2]) (by linarith [(abs_le.1 (hg x y)).2])
  intro x y
  rw [abs_le]
  constructor
  · have := key y x; rw [dist_comm y x] at this; linarith
  · linarith [key x y]

/-- The shader's smooth union of width `w`. -/
noncomputable def smin (w a b : ℝ) : ℝ := min a b - (max (w - |a - b|) 0) ^ 2 / (4 * w)

private theorem smin_mono_left {w : ℝ} (hw : 0 < w) {a a' : ℝ} (b : ℝ) (h : a ≤ a') :
    smin w a b ≤ smin w a' b := by
  have hw4 : 0 < 4 * w := by linarith
  have key : ∀ x, smin w x b =
      if x - b ≤ -w then x else if x - b ≤ w then b - (w - (x - b)) ^ 2 / (4 * w) else b := by
    intro x
    unfold smin
    split_ifs with h₁ h₂
    · rw [min_eq_left (by linarith), abs_of_nonpos (by linarith), max_eq_right (by linarith)]
      simp
    · rcases le_total x b with hxb | hxb
      · rw [min_eq_left hxb, abs_of_nonpos (by linarith), max_eq_left (by linarith)]
        field_simp; ring
      · rw [min_eq_right hxb, abs_of_nonneg (by linarith), max_eq_left (by linarith)]
    · rw [min_eq_right (by linarith), abs_of_nonneg (by linarith), max_eq_right (by linarith)]
      simp
  rw [key a, key a']
  split_ifs with h₁ h₂ h₃ h₄ h₅ h₆
  · exact h
  · rw [le_sub_iff_add_le, ← le_sub_iff_add_le', div_le_iff₀ hw4]
    nlinarith [sq_nonneg (w + (a' - b))]
  · linarith
  · linarith
  · have : (w - (a' - b)) ^ 2 / (4 * w) ≤ (w - (a - b)) ^ 2 / (4 * w) :=
      div_le_div_of_nonneg_right (pow_le_pow_left₀ (by linarith) (by linarith) 2) hw4.le
    linarith
  · have : 0 ≤ (w - (a - b)) ^ 2 / (4 * w) := by positivity
    linarith
  all_goals linarith

/-- LAW `smin_blend`. The smooth union is such a combination, so it is safe. -/
theorem smin_isBlend {w : ℝ} (hw : 0 < w) : IsBlend (smin w) where
  mono {a a' b b'} ha hb := by
    have comm : ∀ x y, smin w x y = smin w y x := fun x y => by
      simp only [smin, min_comm x y, abs_sub_comm x y]
    calc smin w a b ≤ smin w a' b := smin_mono_left hw b ha
      _ = smin w b a' := comm _ _
      _ ≤ smin w b' a' := smin_mono_left hw a' hb
      _ = smin w a' b' := comm _ _
  shift a b s := by
    simp only [smin, add_sub_add_right_eq_sub, min_add_add_right]; ring

/-- Space cleared around the viewer. `d` is the scene, `b` how far inside the cleared shape, `w` the
width of the soft edge, and `s` how strongly it is cleared. -/
noncomputable def cleared (w s d b : ℝ) : ℝ := (1 - s) * d + s * -smin w (-d) (-b)

/-- LAW `clearing_safe`. The scene can still be marched: this is one more such combination. -/
theorem cleared_isBlend {w s : ℝ} (hw : 0 < w) (hs₀ : 0 ≤ s) (hs₁ : s ≤ 1) :
    IsBlend (cleared w s) where
  mono {a a' b b'} ha hb := by
    have h := (smin_isBlend hw).mono (neg_le_neg ha) (neg_le_neg hb)
    have h₁ := mul_le_mul_of_nonneg_left ha (sub_nonneg.2 hs₁)
    have h₂ := mul_le_mul_of_nonneg_left (neg_le_neg h) hs₀
    exact add_le_add h₁ h₂
  shift a b t := by
    have h := (smin_isBlend hw).shift (-a) (-b) (-t)
    rw [← neg_add, ← neg_add] at h
    simp only [cleared, h]; ring

/-- LAW `clearing_adds`. Clearing only ever adds room. So a stretch known to be clear in the scene as
it was, such as one in the light's map, stays clear wherever the viewer goes. -/
theorem le_cleared {w s : ℝ} (hw : 0 < w) (hs : 0 ≤ s) (d b : ℝ) : d ≤ cleared w s d b := by
  have h : smin w (-d) (-b) ≤ -d := by
    unfold smin
    have : 0 ≤ (max (w - |(-d) - (-b)|) 0) ^ 2 / (4 * w) := by positivity
    linarith [min_le_left (-d) (-b)]
  unfold cleared
  nlinarith

theorem min_isBlend : IsBlend min := ⟨min_le_min, fun a b s => min_add_add_right a b s⟩
theorem max_isBlend : IsBlend max := ⟨max_le_max, fun a b s => max_add_add_right a b s⟩

end Threshold
