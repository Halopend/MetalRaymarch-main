//
//  Kleinian.h
//  Threshold
//
//  Distance estimator based on Knighty's Pseudo Kleinian fractal.
//  Box fold + sphere inversion with a cylindrical cross-section DE.
//
//  Reference license: GPLv3 (Mandelbulber reference implementation)
//  Authors: Theli-at (original hybrid); Knighty (standalone formulation)
//  Found: https://github.com/buddhi1980/mandelbulber2/blob/master/mandelbulber2/formula/definition/fractal_pseudo_kleinian.cpp
//
//  params[0-2]=Mins.xyz, [3]=SphFold, [4-6]=Maxs.xyz, [7]=CrossR,
//  params[8]=ColorOfs, [9]=ColorScale (legacy), [13]=Skip Hole Guard (0/1),
//  [14]=retired per-scene guard switch (ignored)
//
//
//  Optimizations:
//    • float4 packing: p.xyz = position, p.w = accumulated scale
//    • fma box fold: fma(min(max(...)), 2.0, -p.xyz)
//    • Merged orbit / non-orbit loops with uniform branch
//
//  Requires: FractalFormulaCommon.h
//

#ifndef DE_Kleinian_h
#define DE_Kleinian_h

// Empirical step cap for reversed box limits. In the Space Ring Odyssey
// rotation sweep, 0.52 started opening holes in secondary rings.
constant float kKleinianFoldStepFactor = 0.5f;

// ---------------------------------------------------------------------------
// Full orbit-tracking version (coloring + normals)
// ---------------------------------------------------------------------------
FORCE_INLINE float DE_Kleinian(float3 pos, FormulaParams fp, float3x3 rot,
                               int iterations, int colorIterations,
                               thread OrbitData& orbit) {
    float3 mins   = float3(fp.params[0], fp.params[1], fp.params[2]);
    float sphFold = fp.params[3];
    float3 maxs   = float3(fp.params[4], fp.params[5], fp.params[6]);
    float crossR  = fp.params[7];
    bool hasRotation = hasRot1Precomputed(fp);

    // float4 packing: q.xyz = position, q.w = accumulated scale — the sphere
    // fold's ×k hits all four lanes in one SIMD multiply.
    float4 q = float4(pos, 1.0f);
    // With reversed limits the fold can jump between separated centres.
    // The terminal cylinder alone then overstates clearance near an earlier
    // inversion. Track its approach in input units, before applying k.
    // The closest approach is min over folds of |q| / w. It is kept squared,
    // as r2 · (1/w)², with 1/w updated by 1/k = min(r2 / sphFold, 1), so each
    // fold costs multiplies only; one sqrt at the end (same value as taking
    // sqrt(r2) / w per fold; 1/w stays finite as long as w does).
    // On for every scene with reversed limits, so older files, personal copies
    // and new scenes are all covered. A scene checked to look right without it
    // can opt out (Skip Hole Guard, params[13]); the slot is baked, so its
    // pipeline then drops the guard entirely.
    const bool guardFolds = fp.params[13] < 0.5f && any(mins > maxs) && sphFold > 0.0f;
    const float invSphFold = guardFolds ? 1.0f / sphFold : 0.0f;
    float invW = 1.0f;
    float nearestFold2 = 1e20f;

    float trap = 1e20f;
    int trapIter = 0;
    float3 trapPos = pos;
    int trapIterations = min(max(colorIterations, 0), iterations);

    int i = 0;
    if (hasRotation) {
        for (; i < iterations; ++i) {
            q.xyz = rot * q.xyz;

            // Box fold: 2 * clamp(p, mins, maxs) - p, written as min(max())
            // because scenes reverse the limits on purpose and Metal leaves
            // clamp undefined there.
            q.xyz = fma(min(max(q.xyz, mins), maxs), float3(2.0f), -q.xyz);

            // Sphere fold
            float r2 = dot(q.xyz, q.xyz);
            if (guardFolds) {
                nearestFold2 = min(nearestFold2, (r2 * invW) * invW);
                invW *= min(max(r2, 1e-6f) * invSphFold, 1.0f);
            }
            float k = max(sphFold / max(r2, 1e-6f), 1.0f);
            q *= k;

            // Orbit trap
            if (i < trapIterations) {
                float r2Trap = dot(q.xyz, q.xyz);
                if (r2Trap < trap) {
                    trap = r2Trap;
                    trapIter = i;
                    trapPos = q.xyz;
                }
            }
        }
    } else {
        for (; i < iterations; ++i) {
            q.xyz = fma(min(max(q.xyz, mins), maxs), float3(2.0f), -q.xyz);

            float r2 = dot(q.xyz, q.xyz);
            if (guardFolds) {
                nearestFold2 = min(nearestFold2, (r2 * invW) * invW);
                invW *= min(max(r2, 1e-6f) * invSphFold, 1.0f);
            }
            float k = max(sphFold / max(r2, 1e-6f), 1.0f);
            q *= k;

            if (i < trapIterations) {
                float r2Trap = dot(q.xyz, q.xyz);
                if (r2Trap < trap) {
                    trap = r2Trap;
                    trapIter = i;
                    trapPos = q.xyz;
                }
            }
        }
    }

    // Cylindrical cross-section DE
    float rxy2 = dot(q.xy, q.xy);
    float rxy = sqrt(rxy2);
    float invLen = rsqrt(max(fma(q.z, q.z, rxy2), 1e-12f));
    float invScale = 1.0f / max(q.w, 1e-6f);
    float de = 0.7f * max(rxy - crossR, rxy * q.z * invLen) * invScale;

    orbit.trap = trap;
    orbit.trapIteration = trapIter;
    orbit.trapPosition = trapPos;
    orbit.finalP = q.xyz;
    orbit.iterationsUsed = i;

    return guardFolds ? min(de, kKleinianFoldStepFactor * sqrt(nearestFold2)) : de;
}

// ---------------------------------------------------------------------------
// Lean distance-only (shadows, normals via finite differences)
// ---------------------------------------------------------------------------
FORCE_INLINE float DE_Kleinian_Dist(float3 pos, FormulaParams fp, float3x3 rot, int iterations) {
    float3 mins   = float3(fp.params[0], fp.params[1], fp.params[2]);
    float sphFold = fp.params[3];
    float3 maxs   = float3(fp.params[4], fp.params[5], fp.params[6]);
    float crossR  = fp.params[7];
    bool hasRotation = hasRot1Precomputed(fp);

    float4 q = float4(pos, 1.0f);
    // With reversed limits the fold can jump between separated centres.
    // The terminal cylinder alone then overstates clearance near an earlier
    // inversion. Track its approach in input units, before applying k.
    // The closest approach is min over folds of |q| / w. It is kept squared,
    // as r2 · (1/w)², with 1/w updated by 1/k = min(r2 / sphFold, 1), so each
    // fold costs multiplies only; one sqrt at the end (same value as taking
    // sqrt(r2) / w per fold; 1/w stays finite as long as w does).
    // On for every scene with reversed limits, so older files, personal copies
    // and new scenes are all covered. A scene checked to look right without it
    // can opt out (Skip Hole Guard, params[13]); the slot is baked, so its
    // pipeline then drops the guard entirely.
    const bool guardFolds = fp.params[13] < 0.5f && any(mins > maxs) && sphFold > 0.0f;
    const float invSphFold = guardFolds ? 1.0f / sphFold : 0.0f;
    float invW = 1.0f;
    float nearestFold2 = 1e20f;

    if (hasRotation) {
        for (int i = 0; i < iterations; ++i) {
            q.xyz = rot * q.xyz;
            q.xyz = fma(min(max(q.xyz, mins), maxs), float3(2.0f), -q.xyz);
            float r2 = dot(q.xyz, q.xyz);
            if (guardFolds) {
                nearestFold2 = min(nearestFold2, (r2 * invW) * invW);
                invW *= min(max(r2, 1e-6f) * invSphFold, 1.0f);
            }
            float k = max(sphFold / max(r2, 1e-6f), 1.0f);
            q *= k;
        }
    } else {
        for (int i = 0; i < iterations; ++i) {
            q.xyz = fma(min(max(q.xyz, mins), maxs), float3(2.0f), -q.xyz);
            float r2 = dot(q.xyz, q.xyz);
            if (guardFolds) {
                nearestFold2 = min(nearestFold2, (r2 * invW) * invW);
                invW *= min(max(r2, 1e-6f) * invSphFold, 1.0f);
            }
            float k = max(sphFold / max(r2, 1e-6f), 1.0f);
            q *= k;
        }
    }

    float rxy2 = dot(q.xy, q.xy);
    float rxy = sqrt(rxy2);
    float invLen = rsqrt(max(fma(q.z, q.z, rxy2), 1e-12f));
    float invScale = 1.0f / max(q.w, 1e-6f);
    float de = 0.7f * max(rxy - crossR, rxy * q.z * invLen) * invScale;
    return guardFolds ? min(de, kKleinianFoldStepFactor * sqrt(nearestFold2)) : de;
}

#endif /* DE_Kleinian_h */
