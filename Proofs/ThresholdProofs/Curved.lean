import ThresholdProofs.StepForm
import ThresholdProofs.Mirror

/-!
# Steps through a curved honeycomb

The honeycomb's mirrors, flat ones through the centre and spheres that meet the ball's edge squarely, are the
mirrors of curved space inside the ball. However many of them a point goes through, one stretch and one
bend are enough, and both depend only on where the point starts and ends.

The ball has radius 1 here. Another size is a similarity.
-/

namespace Threshold
variable {E : Type*} [NormedAddCommGroup E] [InnerProductSpace ℝ E]
local notation "⟪" x ", " y "⟫" => @inner ℝ E _ x y

/-- How far apart two points are in curved space, as `sinh²` of half the distance. -/
noncomputable def curvedGap (x y : E) : ℝ := ‖x - y‖ ^ 2 / ((1 - ‖x‖ ^ 2) * (1 - ‖y‖ ^ 2))

/-- Stays in the ball, and brings no two points further apart in curved space. -/
structure KeepsCurved (F : E → E) : Prop where
  inside : ∀ x, ‖x‖ < 1 → ‖F x‖ < 1
  gap_le : ∀ x y, ‖x‖ < 1 → ‖y‖ < 1 → curvedGap (F x) (F y) ≤ curvedGap x y

/-- LAW `curved_chain`. Any number of such maps, one after another, is one. -/
theorem KeepsCurved.comp {F G : E → E} (hG : KeepsCurved G) (hF : KeepsCurved F) : KeepsCurved (G ∘ F) where
  inside x hx := hG.inside _ (hF.inside x hx)
  gap_le x y hx hy := (hG.gap_le _ _ (hF.inside x hx) (hF.inside y hy)).trans (hF.gap_le x y hx hy)

theorem room_pos {x : E} (hx : ‖x‖ < 1) : 0 < 1 - ‖x‖ ^ 2 := by nlinarith [norm_nonneg x]

theorem norm_mirrorFold {n : E} (hn : ‖n‖ = 1) (x : E) : ‖mirrorFold n x‖ = ‖x‖ := by
  have h : ‖mirrorFold n x‖ ^ 2 = ‖x‖ ^ 2 := by
    rw [mirrorFold, norm_sub_sq_real, real_inner_smul_right, norm_smul, hn, mul_one, Real.norm_eq_abs, sq_abs]
    rcases min_choice ⟪x, n⟫ 0 with h | h <;> rw [h] <;> ring
  exact (sq_eq_sq₀ (norm_nonneg _) (norm_nonneg _)).1 h

/-- LAW `curved_flat`. A flat mirror through the centre is one. -/
theorem mirrorFold_keepsCurved {n : E} (hn : ‖n‖ = 1) : KeepsCurved (mirrorFold n) where
  inside x hx := by rwa [norm_mirrorFold hn]
  gap_le x y hx hy := by
    unfold curvedGap; rw [norm_mirrorFold hn, norm_mirrorFold hn]
    refine div_le_div_of_nonneg_right ?_ (mul_pos (room_pos hx) (room_pos hy)).le
    have h := mirrorFold_dist_le hn x y
    rw [dist_eq_norm, dist_eq_norm] at h; exact pow_le_pow_left₀ (norm_nonneg _) h 2

/-- Inside out through the sphere about `c` that meets the unit ball's edge squarely. -/
noncomputable def invertAt (c x : E) : E := c + ((‖c‖ ^ 2 - 1) / ‖x - c‖ ^ 2) • (x - c)

open Classical in
/-- The honeycomb's curved mirror: what is inside the sphere comes out, the rest stays. -/
noncomputable def sphereMirror (c x : E) : E := if ‖x - c‖ ^ 2 < ‖c‖ ^ 2 - 1 then invertAt c x else x

theorem away_pos {c x : E} (hc : 1 < ‖c‖) (hx : ‖x‖ < 1) : 0 < ‖x - c‖ ^ 2 := by
  have : x - c ≠ 0 := fun h => by rw [sub_eq_zero] at h; rw [h] at hx; linarith
  positivity

theorem room_invertAt {c x : E} (hc : 1 < ‖c‖) (hx : ‖x‖ < 1) :
    1 - ‖invertAt c x‖ ^ 2 = (‖c‖ ^ 2 - 1) / ‖x - c‖ ^ 2 * (1 - ‖x‖ ^ 2) := by
  have hU := away_pos hc hx
  have e : ‖x‖ ^ 2 = ‖c‖ ^ 2 + 2 * ⟪c, x - c⟫ + ‖x - c‖ ^ 2 := by
    rw [← norm_add_sq_real, add_sub_cancel]
  rw [invertAt, norm_add_sq_real, real_inner_smul_right, norm_smul, mul_pow, Real.norm_eq_abs, sq_abs, e]
  generalize ‖x - c‖ ^ 2 = U at hU ⊢
  have := hU.ne'
  field_simp; ring

theorem gap_invertAt_both {c x y : E} (hc : 1 < ‖c‖) (hx : ‖x‖ < 1) (hy : ‖y‖ < 1) :
    ‖invertAt c x - invertAt c y‖ ^ 2 =
      (‖c‖ ^ 2 - 1) / ‖x - c‖ ^ 2 * ((‖c‖ ^ 2 - 1) / ‖y - c‖ ^ 2) * ‖x - y‖ ^ 2 := by
  have hU := away_pos hc hx
  have hV := away_pos hc hy
  have e : x - y = (x - c) - (y - c) := by abel
  have e' : invertAt c x - invertAt c y = ((‖c‖ ^ 2 - 1) / ‖x - c‖ ^ 2) • (x - c) - ((‖c‖ ^ 2 - 1) / ‖y - c‖ ^ 2) • (y - c) := by
    simp only [invertAt]; abel
  rw [e', e, norm_sub_sq_real, norm_sub_sq_real (x - c), real_inner_smul_left, real_inner_smul_right, norm_smul, norm_smul,
    mul_pow, mul_pow, Real.norm_eq_abs, Real.norm_eq_abs, sq_abs, sq_abs]
  generalize ‖x - c‖ ^ 2 = U at hU ⊢
  generalize ‖y - c‖ ^ 2 = V at hV ⊢
  have := hU.ne'
  have := hV.ne'
  field_simp; ring

theorem gap_invertAt_one {c x y : E} (hc : 1 < ‖c‖) (hx : ‖x‖ < 1) (hin : ‖x - c‖ ^ 2 < ‖c‖ ^ 2 - 1)
    (hout : ‖c‖ ^ 2 - 1 ≤ ‖y - c‖ ^ 2) :
    ‖invertAt c x - y‖ ^ 2 ≤ (‖c‖ ^ 2 - 1) / ‖x - c‖ ^ 2 * ‖x - y‖ ^ 2 := by
  have hU := away_pos hc hx
  have e : x - y = (x - c) - (y - c) := by abel
  have e' : invertAt c x - y = ((‖c‖ ^ 2 - 1) / ‖x - c‖ ^ 2) • (x - c) - (y - c) := by simp only [invertAt]; abel
  have hk : 1 ≤ (‖c‖ ^ 2 - 1) / ‖x - c‖ ^ 2 := (one_le_div hU).2 hin.le
  have hkU : (‖c‖ ^ 2 - 1) / ‖x - c‖ ^ 2 * ‖x - c‖ ^ 2 = ‖c‖ ^ 2 - 1 := div_mul_cancel₀ _ hU.ne'
  rw [e', e, norm_sub_sq_real, norm_sub_sq_real (x - c), real_inner_smul_left, norm_smul, mul_pow, Real.norm_eq_abs, sq_abs]
  set k := (‖c‖ ^ 2 - 1) / ‖x - c‖ ^ 2
  nlinarith [mul_nonneg (sub_nonneg.2 hk) (sub_nonneg.2 hout)]

/-- LAW `curved_sphere`. The honeycomb's curved mirror is one. -/
theorem sphereMirror_keepsCurved {c : E} (hc : 1 < ‖c‖) : KeepsCurved (sphereMirror c) := by
  have scale : ∀ x : E, ‖x‖ < 1 → 0 < (‖c‖ ^ 2 - 1) / ‖x - c‖ ^ 2 := fun x hx =>
    div_pos (by nlinarith) (away_pos hc hx)
  have one : ∀ x y : E, ‖x‖ < 1 → ‖y‖ < 1 → ‖x - c‖ ^ 2 < ‖c‖ ^ 2 - 1 → ¬ ‖y - c‖ ^ 2 < ‖c‖ ^ 2 - 1 →
      curvedGap (invertAt c x) y ≤ curvedGap x y := fun x y hx hy hin hout => by
    have hk := scale x hx
    have hX := room_pos hx
    have hY := room_pos hy
    unfold curvedGap; rw [room_invertAt hc hx, div_le_div_iff₀ (by positivity) (by positivity)]
    calc _ ≤ ((‖c‖ ^ 2 - 1) / ‖x - c‖ ^ 2 * ‖x - y‖ ^ 2) * ((1 - ‖x‖ ^ 2) * (1 - ‖y‖ ^ 2)) :=
          mul_le_mul_of_nonneg_right (gap_invertAt_one hc hx hin (not_lt.1 hout)) (by positivity)
      _ = _ := by ring
  have comm : ∀ x y : E, curvedGap x y = curvedGap y x := fun x y => by
    unfold curvedGap; rw [norm_sub_rev, mul_comm (1 - ‖x‖ ^ 2)]
  refine ⟨fun x hx => ?_, fun x y hx hy => ?_⟩
  · unfold sphereMirror; split_ifs
    · have := room_invertAt hc hx
      have h2 : 0 < 1 - ‖invertAt c x‖ ^ 2 := by rw [this]; exact mul_pos (scale x hx) (room_pos hx)
      nlinarith [norm_nonneg (invertAt c x)]
    · exact hx
  · unfold sphereMirror; split_ifs with h₁ h₂ h₂
    · have hX := room_pos hx
      have hY := room_pos hy
      have hk := scale x hx
      have hl := scale y hy
      unfold curvedGap; rw [room_invertAt hc hx, room_invertAt hc hy, gap_invertAt_both hc hx hy]
      refine le_of_eq ?_
      set k := (‖c‖ ^ 2 - 1) / ‖x - c‖ ^ 2
      set l := (‖c‖ ^ 2 - 1) / ‖y - c‖ ^ 2
      field_simp
    · exact one x y hx hy h₁ h₂
    · rw [comm x, comm x]; exact one y x hy hx h₂ h₁
    · exact le_rfl

/-- The scalar heart of it: with the start at `P` and its image at `Q` from the centre, a move of `a` becomes one of `D`. -/
theorem curved_scalar {P Q a D : ℝ} (hP : 0 ≤ P) (hQ : 0 ≤ Q) (hQ1 : Q < 1) (ha : 0 ≤ a) (hPa : P + a < 1)
    (hD : 0 ≤ D)
    (h : D ^ 2 * ((1 - (P + a) ^ 2) * (1 - P ^ 2)) ≤ a ^ 2 * ((1 - (Q - D) ^ 2) * (1 - Q ^ 2))) :
    D * (1 - P ^ 2 - (P + Q) * a) ≤ (1 - Q ^ 2) * a := by
  have h₁ : 0 < 1 - P ^ 2 - P * a := by nlinarith
  have h₂ : 0 < 1 - Q ^ 2 + Q * D := by nlinarith
  -- Both sides are squares once the same amount is added.
  have key : (D * (1 - P ^ 2 - P * a)) ^ 2 ≤ (a * (1 - Q ^ 2 + Q * D)) ^ 2 := by
    have e₁ : (1 - P ^ 2 - P * a) ^ 2 = (1 - (P + a) ^ 2) * (1 - P ^ 2) + a ^ 2 := by ring
    have e₂ : (1 - Q ^ 2 + Q * D) ^ 2 = (1 - (Q - D) ^ 2) * (1 - Q ^ 2) + D ^ 2 := by ring
    rw [mul_pow, mul_pow, e₁, e₂]; nlinarith
  have := (pow_le_pow_iff_left₀ (by positivity) (by positivity) two_ne_zero).1 key
  nlinarith

/-- LAW `curved_step`. A move of at most `ρ` from `p`, which stays inside the ball, becomes one of at most
`S·ρ / (1 - C·ρ)`, with `S = (1 - Q²) / (1 - P²)` and `C = (P + Q) / (1 - P²)`. `P` and `Q` are how far `p` and its image
are from the centre. How many mirrors it took plays no part. -/
theorem KeepsCurved.step {F : E → E} (hF : KeepsCurved F) {p x : E} {ρ : ℝ} (hp : ‖p‖ < 1) (hx : dist p x ≤ ρ)
    (hρ : ‖p‖ + ρ < 1) (hC : (‖p‖ + ‖F p‖) / (1 - ‖p‖ ^ 2) * ρ < 1) :
    dist (F p) (F x) ≤ carried ((1 - ‖F p‖ ^ 2) / (1 - ‖p‖ ^ 2)) ((‖p‖ + ‖F p‖) / (1 - ‖p‖ ^ 2)) ρ := by
  have hρ0 : 0 ≤ ρ := dist_nonneg.trans hx
  have hP := norm_nonneg p
  have hQ := norm_nonneg (F p)
  have hQ1 := hF.inside p hp
  have hxn : ‖x‖ ≤ ‖p‖ + ρ := by
    have := norm_sub_norm_le x p
    rw [← dist_eq_norm, dist_comm] at this; linarith
  have hx1 : ‖x‖ < 1 := hxn.trans_lt hρ
  have hy1 := hF.inside x hx1
  have hrp := room_pos hp
  have hrq := room_pos hQ1
  have hrx := room_pos hx1
  have hry := room_pos hy1
  have hD0 : 0 ≤ dist (F p) (F x) := dist_nonneg
  have hDle : dist (F p) (F x) ≤ ‖F p‖ + ‖F x‖ := by rw [dist_eq_norm]; exact norm_sub_le _ _
  have hyn : (‖F p‖ - dist (F p) (F x)) ^ 2 ≤ ‖F x‖ ^ 2 := by
    refine sq_le_sq' ?_ ?_
    · linarith
    · have := norm_sub_norm_le (F p) (F x)
      rw [← dist_eq_norm] at this; linarith
  have hg := hF.gap_le p x hp hx1
  unfold curvedGap at hg
  rw [← dist_eq_norm, ← dist_eq_norm, div_le_div_iff₀ (by positivity) (by positivity)] at hg
  have hsx : 1 - (‖p‖ + ρ) ^ 2 ≤ 1 - ‖x‖ ^ 2 := by nlinarith [norm_nonneg x]
  have hsρ : 0 ≤ 1 - (‖p‖ + ρ) ^ 2 := by nlinarith
  have main : dist (F p) (F x) ^ 2 * ((1 - (‖p‖ + ρ) ^ 2) * (1 - ‖p‖ ^ 2)) ≤
      ρ ^ 2 * ((1 - (‖F p‖ - dist (F p) (F x)) ^ 2) * (1 - ‖F p‖ ^ 2)) := by
    calc _ ≤ dist (F p) (F x) ^ 2 * ((1 - ‖p‖ ^ 2) * (1 - ‖x‖ ^ 2)) := by
          refine mul_le_mul_of_nonneg_left ?_ (sq_nonneg _)
          rw [mul_comm]; exact mul_le_mul_of_nonneg_left hsx hrp.le
      _ ≤ dist p x ^ 2 * ((1 - ‖F p‖ ^ 2) * (1 - ‖F x‖ ^ 2)) := hg
      _ ≤ ρ ^ 2 * ((1 - ‖F p‖ ^ 2) * (1 - ‖F x‖ ^ 2)) :=
          mul_le_mul_of_nonneg_right (pow_le_pow_left₀ dist_nonneg hx 2) (by positivity)
      _ ≤ _ := by
          refine mul_le_mul_of_nonneg_left ?_ (sq_nonneg _)
          rw [mul_comm]; exact mul_le_mul_of_nonneg_right (by linarith) hrq.le
  have := curved_scalar hP hQ hQ1 hρ0 hρ hD0 main
  rw [carried, le_div_iff₀ (sub_pos.2 hC)]
  have e : dist (F p) (F x) * (1 - (‖p‖ + ‖F p‖) / (1 - ‖p‖ ^ 2) * ρ) =
      dist (F p) (F x) * (1 - ‖p‖ ^ 2 - (‖p‖ + ‖F p‖) * ρ) / (1 - ‖p‖ ^ 2) := by field_simp
  rw [e, div_mul_eq_mul_div]; exact div_le_div_of_nonneg_right this hrp.le

/-- LAW `carried_chain`. After moves that grew by `S` and `C`, a map with `s` and `c` of its own leaves `S·s` and `C + S·c`. -/
theorem carried_chain {S C s c δ : ℝ} (h : C * δ < 1) : carried s c (carried S C δ) = carried (S * s) (C + S * c) δ := by
  have h' : 1 - C * δ ≠ 0 := (sub_pos.2 h).ne'
  unfold carried
  have e : 1 - c * (S * δ / (1 - C * δ)) = (1 - (C + S * c) * δ) / (1 - C * δ) := by
    rw [eq_div_iff h', sub_mul, one_mul, mul_assoc, div_mul_cancel₀ _ h']; ring
  rw [e, mul_div_assoc', div_div_div_cancel_right₀ h']; ring

/-- LAW `carried_partial`. At partial strength `t` the stretch is the same mixture, and the bend can stay. -/
theorem carried_partial {s c ρ t : ℝ} (hc : 0 ≤ c) (hρ : 0 ≤ ρ) (h : c * ρ < 1) (ht : t ≤ 1) :
    (1 - t) * ρ + t * carried s c ρ ≤ carried (1 - t + t * s) c ρ := by
  have h' := sub_pos.2 h
  unfold carried; rw [le_div_iff₀ h', add_mul, mul_assoc t, div_mul_cancel₀ _ h'.ne']
  nlinarith [mul_nonneg (mul_nonneg (sub_nonneg.2 ht) hρ) (mul_nonneg hc hρ)]

end Threshold
