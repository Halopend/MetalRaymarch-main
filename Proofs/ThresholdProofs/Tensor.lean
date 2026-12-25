import ThresholdProofs.Ray
import Mathlib.Algebra.QuadraticDiscriminant
import Mathlib.LinearAlgebra.Matrix.DotProduct
import Mathlib.LinearAlgebra.Multilinear.Basic

/-!
# Shapes as tensors

A flat face is a covector, a ball, ellipsoid, cylinder or cone is a symmetric matrix,
and a degree-`k` surface is a `k`-tensor. Points carry an extra coordinate equal to 1.
Any chain of affine maps, including a slice from `n` dimensions, is one matrix `A`,
and it can be absorbed into the shape before a pixel is drawn.
-/

namespace Threshold

open Matrix

variable {m k : Type*} [Fintype m] [Fintype k]

/-- The value of the quadric `Q` at `x`. -/
def quadric (Q : Matrix m m ℝ) (x : m → ℝ) : ℝ := x ⬝ᵥ Q *ᵥ x

/-- LAW `quadric_pullback`. `Q` seen through `A` is the quadric `Aᵀ Q A`. If `x` has 4
entries the result is 4×4, whatever the dimension `Q` came from. -/
theorem quadric_pullback (Q : Matrix m m ℝ) (A : Matrix m k ℝ) (x : k → ℝ) :
    quadric Q (A *ᵥ x) = quadric (Aᵀ * Q * A) x := by
  simp only [quadric, ← mulVec_mulVec, dotProduct_mulVec, vecMul_transpose]

/-- LAW `plane_pullback`. A flat face seen through `A` is a flat face. -/
theorem plane_pullback (l : m → ℝ) (A : Matrix m k ℝ) (x : k → ℝ) :
    l ⬝ᵥ A *ᵥ x = (l ᵥ* A) ⬝ᵥ x := dotProduct_mulVec l A x

/-- LAW `tensor_pullback`. The same for a surface of any degree `r`. -/
theorem tensor_pullback {V W : Type*} [AddCommGroup V] [Module ℝ V] [AddCommGroup W] [Module ℝ W]
    {r : ℕ} (F : MultilinearMap (RingHom.id ℝ) (fun _ : Fin r => W) ℝ) (A : V →ₗ[ℝ] W) (x : V) :
    F.compLinearMap (fun _ => A) (fun _ => x) = F (fun _ => A x) := rfl

/-- LAW `quadric_on_ray`. Along a ray a quadric is a quadratic in `t`. -/
theorem quadric_on_ray (Q : Matrix m m ℝ) (hQ : Q.IsSymm) (o d : m → ℝ) (t : ℝ) :
    quadric Q (ray o d t) =
      quadric Q d * (t * t) + (2 * (o ⬝ᵥ Q *ᵥ d)) * t + quadric Q o := by
  have h : d ⬝ᵥ Q *ᵥ o = o ⬝ᵥ Q *ᵥ d := by
    rw [dotProduct_mulVec, ← mulVec_transpose, hQ.eq, dotProduct_comm]
  simp only [quadric, ray, mulVec_add, mulVec_smul, add_dotProduct, dotProduct_add,
    smul_dotProduct, dotProduct_smul, smul_eq_mul, h]
  ring

/-- LAW `quadric_hit`. The hits are the two roots, with no marching. -/
theorem quadric_hit (Q : Matrix m m ℝ) (hQ : Q.IsSymm) (o d : m → ℝ) (ha : quadric Q d ≠ 0)
    {s : ℝ} (hs : discrim (quadric Q d) (2 * (o ⬝ᵥ Q *ᵥ d)) (quadric Q o) = s * s) (t : ℝ) :
    quadric Q (ray o d t) = 0 ↔
      t = (-(2 * (o ⬝ᵥ Q *ᵥ d)) + s) / (2 * quadric Q d) ∨
      t = (-(2 * (o ⬝ᵥ Q *ᵥ d)) - s) / (2 * quadric Q d) := by
  rw [quadric_on_ray Q hQ]
  exact quadratic_eq_zero_iff ha hs t

/-- LAW `quadric_miss`. A negative discriminant proves the ray misses. -/
theorem quadric_miss (Q : Matrix m m ℝ) (hQ : Q.IsSymm) (o d : m → ℝ)
    (h : discrim (quadric Q d) (2 * (o ⬝ᵥ Q *ᵥ d)) (quadric Q o) < 0) (t : ℝ) :
    quadric Q (ray o d t) ≠ 0 := by
  rw [quadric_on_ray Q hQ]
  exact quadratic_ne_zero_of_discrim_ne_sq (fun s hs => by nlinarith [sq_nonneg s]) t

end Threshold
