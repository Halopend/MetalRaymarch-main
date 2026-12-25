//
//  Shaders.metal
//
// === DEPTH BUFFER NOTES (CRITICAL FOR REPROJECTION/ASW) ===
// Depth encoding is projection-native z/w in [0, 1]. visionOS uses reverse-Z
// (far ~= 0), while the Mac/iPad projection and MetalFX temporal scaler use
// standard depth (far ~= 1). fragmentShader and fragmentShaderMono therefore
// pass their own miss-depth convention into the shared fragment body.
//
// === COMPILER OPTIMIZATION HINTS ===
// Force aggressive inlining for hot path functions. `inline` matters as much
// as the attribute: it gives the helper internal linkage, so once every call
// is inlined the standalone copy is dropped. Without it Metal keeps all ~270
// helpers as external functions and optimizes each one a second time, which
// was a third of the runtime compile of a custom-formula shader.
#define FORCE_INLINE inline __attribute__((always_inline))
// Hint that a branch is likely/unlikely (helps branch predictor)
#define LIKELY(x)   __builtin_expect(!!(x), 1)
#define UNLIKELY(x) __builtin_expect(!!(x), 0)

// === LOOP UNROLLING STRATEGY ===
// Metal's compiler automatically unrolls loops when bounds are compile-time constants.
// With function constants (FC_*), the compiler specializes each pipeline variant
// and makes optimal unrolling decisions per iteration count. We avoid hardcoded
// unroll hints to let the compiler choose based on:
//   - Register pressure at each iteration count
//   - Loop body complexity
//   - Target GPU architecture
// This gives better results than one-size-fits-all unroll factors.

// === LOOP BODY MACROS ===
// Inline the iteration body for Map functions. Enables the compiler to see
// the full loop body for optimization regardless of loop structure.

// License: N/A (method attribution; no external code license asserted here)
// Author: Tom Lowe
// Found: https://sites.google.com/site/mandelbox/what-is-a-mandelbox

// The folds below spell clamp as min(max(x, lo), hi): a Sphere Radius above 1 or a
// negative Folding Limit reverses the limits, and Metal leaves clamp undefined there.
// Basic Map iteration (no tracking) - used by Map()
// The sphere-fold factor t is folded into the scale before the fma; scale.xyz is
// uniform (RenderPrecompute), so (t * scale.xw).xxxy is t * scale.
#define MAP_ITERATION_BASIC(p, p0, foldingLimit, params, invSphereRadiusSq) \
    p.xyz = fma(min(max(p.xyz, -foldingLimit), foldingLimit), float3(2.0), -p.xyz); \
    { float r2 = dot(p.xyz, p.xyz); \
      float t = min(max(1.0f / max(r2, params.sphereRadiusSq), 1.0f), invSphereRadiusSq); \
      float2 ts = t * params.scale.xw; \
      p = fma(p, ts.xxxy, p0); }

// Half-precision Map iteration; throughput depends on device and workload.
// Numerically stable for coarse marching and shadow rays where
// the hit threshold is >0.02 (well within half's ~3 decimal digits)
#define MAP_ITERATION_HALF(p, p0, foldingLimit, scale, sphereRadiusSq, invSphereRadiusSq) \
    p.xyz = fma(min(max(p.xyz, -foldingLimit), foldingLimit), half3(2.0h), -p.xyz); \
    { half r2 = dot(p.xyz, p.xyz); \
      half t = min(max(1.0h / max(r2, sphereRadiusSq), 1.0h), invSphereRadiusSq); \
      p *= t; } \
    p = fma(p, scale, p0)

// Sphere-projection variants: identical to the basic/half iterations, but after
// the sphere fold each point is radially blended toward a fixed-radius sphere.
// The Space-tab Sphere Projection control adds an optional layer to the
// standard Mandelbox fast path. The blend/radius come
// from FractalParams so the decision
// is hoisted OUTSIDE the loop by the caller — the no-projection path is byte-for
// -byte identical to before (zero cost when the option is off).
#define MAP_ITERATION_PROJ(p, p0, foldingLimit, params, invSphereRadiusSq, projBlend, projRadius) \
    p.xyz = fma(min(max(p.xyz, -foldingLimit), foldingLimit), float3(2.0), -p.xyz); \
    { float r2 = dot(p.xyz, p.xyz); \
      float t = min(max(1.0f / max(r2, params.sphereRadiusSq), 1.0f), invSphereRadiusSq); \
      p *= t; } \
    p.xyz = mix(p.xyz, mapProjectToSphere(p.xyz, projRadius), projBlend); \
    p = fma(p, params.scale, p0)

#define MAP_ITERATION_HALF_PROJ(p, p0, foldingLimit, scale, sphereRadiusSq, invSphereRadiusSq, projBlend, projRadius) \
    p.xyz = fma(min(max(p.xyz, -foldingLimit), foldingLimit), half3(2.0h), -p.xyz); \
    { half r2 = dot(p.xyz, p.xyz); \
      half t = min(max(1.0h / max(r2, sphereRadiusSq), 1.0h), invSphereRadiusSq); \
      p *= t; } \
    p.xyz = mix(p.xyz, half3(mapProjectToSphere(float3(p.xyz), projRadius)), half(projBlend)); \
    p = fma(p, scale, p0)


// File for Metal kernel and shader functions
#include <metal_stdlib>
#include <simd/simd.h>

// Including header shared between this Metal shader code and Swift/C code executing Metal API commands
#import "../../ShaderTypes.h"

using namespace metal;

// === FUNCTION CONSTANTS ===
// These allow the Metal compiler to specialize shaders at pipeline creation time,
// eliminating branches and enabling dead code elimination for significant performance gains.
// The compiler can fully unroll loops with known bounds and remove unused code paths.
//
// Use is_function_constant_defined(FC_*) to check if a constant was provided at pipeline creation.

// Fractal iteration counts - controls loop unrolling in hot Map() function
constant int FC_FRACTAL_ITERATIONS [[function_constant(FCIndexFractalIterations)]];

// Baked true instead of FC_FRACTAL_ITERATIONS for a scene whose iteration count
// music drives: a pipeline per count would recompile as it moves. The count is
// the frame's uniform, and every depth is the one a baked count would use.
constant bool FC_LIVE_ITERATIONS [[function_constant(FCIndexLiveIterations)]];
constant bool FC_LIVE_ITERATIONS_ON = is_function_constant_defined(FC_LIVE_ITERATIONS) ? FC_LIVE_ITERATIONS : false;
// The specialized pipelines evaluate MapUnified at the hit's full depth whatever
// depth a caller asks for; the generic one honors the caller.
constant bool FC_FULL_DEPTH_PROBES = is_function_constant_defined(FC_FRACTAL_ITERATIONS) || FC_LIVE_ITERATIONS_ON;

// Shadow iteration counts (typically fractalIterations - 2)
constant int FC_SHADOW_ITERATIONS [[function_constant(FCIndexShadowIterations)]];

// Feature toggles - allows compiler to eliminate entire code paths
constant bool FC_SAFETY_BUBBLE_ENABLED [[function_constant(FCIndexSafetyBubbleEnabled)]];

// Quality mode - enables aggressive optimizations for lower quality settings
constant int FC_QUALITY_MODE [[function_constant(FCIndexQualityMode)]]; // 0=high, 1=medium, 2=low

// Devirtualize fractal type dispatch to eliminate unused formulas
constant int FC_FRACTAL_TYPE [[function_constant(FCIndexFractalType)]];

// Neon color mode toggle - eliminates neon orbit trap computation when disabled
// (neon mode requires extra orbit tracking in ColourWithScheme)
constant bool FC_NEON_MODE_ENABLED [[function_constant(FCIndexNeonModeEnabled)]];

// Shadow enable toggle - eliminates entire shadow computation when disabled
constant bool FC_SHADOWS_ENABLED [[function_constant(FCIndexShadowsEnabled)]];

// Mandelbulb power - when baked in, the compiler dead-code-eliminates all wrong
// branches in fastPowR and constant-folds power multiplications in the inner loop.
constant int FC_MANDELBULB_POWER [[function_constant(FCIndexMandelbulbPower)]];


// Sphere-projection presence gate. Undefined pipelines retain the runtime blend
// check; exact scene pipelines bake false for the common unprojected case so the
// projection loop and its extra normalization/mix work disappear from the DE.
constant bool FC_SPHERE_PROJECTION_ENABLED [[function_constant(FCIndexSphereProjection)]];
constant bool FC_SPHERE_PROJECTION_ON = is_function_constant_defined(FC_SPHERE_PROJECTION_ENABLED)
    ? FC_SPHERE_PROJECTION_ENABLED : true;

// Space-warp (Transformations) presence gate (index 3 was free). When baked FALSE
// on a scene that has NO transforms (empty stack, no custom warp), the whole
// space-warp seam — the applyWarpOp switch, the per-op loop, the SpaceWarpOp array
// reads, and the DE-divisor threading (deScale collapses to a compile-time 1.0) —
// is dead-code-eliminated from the hot DE path, freeing registers / raising
// occupancy for the common no-transform case. DEFAULTS TRUE when unset (generic
// fallback, visionOS, screenshot, custom-warp pipelines), so those paths run the
// full stack exactly as before — only the Mac specialized `_SW0` variant bakes it
// off, and only for scenes provably without any warp.
constant bool FC_HAS_SPACEWARP [[function_constant(FCIndexHasSpaceWarp)]];
constant bool FC_HAS_SPACEWARP_ON = is_function_constant_defined(FC_HAS_SPACEWARP) ? FC_HAS_SPACEWARP : true;

// Scene-primitive union tail (up to 8 placed SDF objects, 12 kinds). Scene
// pipelines bake FALSE when the scene has no primitives, which removes the loop
// and every kind's SDF from each DE call site. Defaults TRUE when unset.
constant bool FC_HAS_SCENE_PRIMITIVES [[function_constant(FCIndexHasScenePrimitives)]];
constant bool FC_HAS_SCENE_PRIMITIVES_ON = is_function_constant_defined(FC_HAS_SCENE_PRIMITIVES)
    ? FC_HAS_SCENE_PRIMITIVES : true;

// Safety-bubble shape. Baked TRUE only when the authored bubble is the pure
// sphere (shape == 0): the DE tail then evaluates length - radius directly and
// the cube morph and the five solids drop out. Never baked false; unset keeps
// the runtime shape dispatch (morphs, solids, animated shape).
constant bool FC_BUBBLE_SPHERE [[function_constant(FCIndexBubbleSphere)]];
constant bool FC_BUBBLE_SPHERE_ON = is_function_constant_defined(FC_BUBBLE_SPHERE) ? FC_BUBBLE_SPHERE : false;

// March-loop toggles: frame-uniform settings read inside the hottest loop.
// Scene pipelines bake smart-advance so the unused step update is compiled
// out. FC_CONE_COVERAGE_AA is only set by the Mac benchmark opt-in: baking it
// is exact in source terms but shifts float rounding in the generated code.
// Unset keeps the uniform.
constant bool FC_SMART_ADVANCE [[function_constant(FCIndexSmartAdvance)]];
constant bool FC_CONE_COVERAGE_AA [[function_constant(FCIndexConeCoverageAA)]];

// March guide (frame-to-frame warm start). Baked TRUE only by the viewport
// renderer, which owns the guide buffers; the entry-point arguments do not
// exist on any other pipeline (visionOS, screenshot, Quick Look).
constant bool FC_MARCH_GUIDE [[function_constant(FCIndexMarchGuide)]];
constant bool FC_MARCH_GUIDE_ON = is_function_constant_defined(FC_MARCH_GUIDE) ? FC_MARCH_GUIDE : false;

// Glowing fold seams (Coloring > Mapping). Baked TRUE only when the scene's
// seam toggle is on; every other pipeline (generic, prewarm, screenshot,
// Quick Look) leaves it undefined and compiles exactly as before. The toggle
// alone decides the variant: no slider value changes what is compiled.
constant bool FC_FOLD_SEAMS [[function_constant(FCIndexFoldSeams)]];
constant bool FC_FOLD_SEAMS_ON = is_function_constant_defined(FC_FOLD_SEAMS) ? FC_FOLD_SEAMS : false;

// Space-warp op-type mask. Bit `t` is set when an op of type `t` can be in the
// packed stack; bit kWarpTypeMaskGroupBit when any op carries a repeat group.
// Scene pipelines bake the mask of the AUTHORED, enabled stack (a superset of
// what the simplifier packs, see spaceWarpTypeMask in Swift), so every absent
// kernel and the group walker are dead-code-eliminated from each DE call site.
// Unset (generic, screenshot, Quick Look, custom-warp) = every type present.
constant int FC_WARP_TYPE_MASK [[function_constant(FCIndexWarpTypeMask)]];
constant int FC_WARP_TYPE_MASK_V = is_function_constant_defined(FC_WARP_TYPE_MASK) ? FC_WARP_TYPE_MASK : ~0;
#define kWarpTypeMaskGroupBit 31
#define WARP_HAS(t) (((FC_WARP_TYPE_MASK_V >> (t)) & 1) != 0)
#define WARP_HAS_GROUPS WARP_HAS(kWarpTypeMaskGroupBit)

// Compiles out the hand-field sculpting tail (hand balls + forearm carves).
// macOS has no hand tracking and always bakes this off; visionOS keys it off
// the Hands toggle. Same defaults-true contract (measured ~20% GPU on Mac).
constant bool FC_HAS_HANDFIELD [[function_constant(FCIndexHasHandField)]];
constant bool FC_HAS_HANDFIELD_ON = is_function_constant_defined(FC_HAS_HANDFIELD) ? FC_HAS_HANDFIELD : true;
